#!/usr/bin/env python3
"""End-to-end tests for `gdblood check-tests` (no Godot)."""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import threading
import time
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
GDBLOOD = ROOT / "gdblood"


def run_cmd(cwd: Path, *args: str, timeout: int = 120) -> tuple[int, str, str]:
    proc = subprocess.run([str(GDBLOOD), "check-tests", *args], cwd=cwd, capture_output=True, text=True, timeout=timeout)
    return proc.returncode, proc.stdout, proc.stderr


def make_rules_workspace(work: Path) -> Path:
    project = work / "rules_project"
    if project.exists():
        shutil.rmtree(project)
    (project / "rules").mkdir(parents=True)
    shutil.copytree(ROOT / "pkg/gdblood_state", project / "gdblood_state", ignore=shutil.ignore_patterns(".blood", ".gdblood"))
    (project / "workspace.blood").write_text(
        'Workspace {\n    toolchain: "0.0.26"\n    members: [\n        "gdblood_state"\n        "rules"\n    ]\n}\n'
    )
    (project / "rules/package.blood").write_text(
        'Package {\n    name: "rules"\n    deps: [Dep { name: "gdblood_state" }]\n}\n'
    )
    (project / "rules/pricing.blood").write_text(
        """namespace rules

pub fn total_price(count: i64, unit: i64) -> i64 {
    let base = count * unit
    if count <= 10 { base } else { base - 5 }
}

pub fn max_i32() -> i32 {
    // 2147483647i32 -> 2147483648i32 fails `[check]` (out of range for i32); must not count toward `--max`.
    2147483647i32
}

pub fn never_tested(x: i64) -> i64 {
    let a = x + 1
    let b = a * 2
    b - 3
}

test "total price misses boundary 10" {
    assert total_price(3, 10) == 30
    assert total_price(20, 10) == 195
    assert max_i32() > 0i32
}
"""
    )
    return project


def expect(cond: bool, msg: str, detail: object = "") -> None:
    if not cond:
        raise AssertionError(f"{msg}\n{detail}")


def main() -> int:
    work = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path("/tmp/gdblood_check_tests")
    work.mkdir(parents=True, exist_ok=True)
    project = make_rules_workspace(work)
    pricing = project / "rules/pricing.blood"
    original_text = pricing.read_text()

    # 1. Cold run: finds boundary bugs, skips compile-error mutant without counting toward --max,
    #    groups unreached function once, and leaves author files untouched.
    t0 = time.monotonic()
    code, out, err = run_cmd(project, "--max", "20", "--seconds", "60", "--json")
    cold_ms = int((time.monotonic() - t0) * 1000)
    expect(code == 1, f"expected exit 1 on unnoticed mistakes, got {code}", (out, err))
    cold = json.loads(out)
    expect(pricing.read_text() == original_text, "author file was modified")
    expect(not (project / ".blood").exists(), "should not create root .blood/")
    expect((project / ".gdblood/check-tests/.blood").exists(), "warm copy should keep its own .blood/ store")
    expect(cold["skipped_compile"] >= 1, "expected string `+ -> -` compile error to be skipped", cold)
    expect(len(cold["unreached_functions"]) == 1 and cold["unreached_functions"][0]["function"] == "never_tested",
           "expected unreached function grouped once", cold)
    unnoticed_pairs = {(m["before"], m["after"]) for m in cold["unnoticed"]}
    expect(("<=", "<") in unnoticed_pairs and ("10", "11") in unnoticed_pairs,
           "expected boundary mistakes to be unnoticed", cold)
    for m in cold["unnoticed"]:
        expect(m["tests_ran"] == 1, "expected tests_ran == 1 for noticed cone", m)

    # 2. Second (warm) run must produce identical unnoticed/unreached answers (not misclassify cached passes as unreached).
    t1 = time.monotonic()
    code2, out2, err2 = run_cmd(project, "--max", "20", "--seconds", "60", "--json")
    warm_ms = int((time.monotonic() - t1) * 1000)
    expect(code2 == 1, f"warm run expected exit 1, got {code2}", (out2, err2))
    warm = json.loads(out2)
    expect(warm["unnoticed"] == cold["unnoticed"], "warm run differed from cold run", (cold, warm))
    expect(warm["unreached_functions"] == cold["unreached_functions"], "warm run unreached differed", (cold, warm))
    print(f"check-tests cold={cold_ms}ms warm={warm_ms}ms")

    # 3. Compile errors must not count toward `--max 2`.
    code_max, out_max, err_max = run_cmd(project, "--max", "2", "--seconds", "60", "--json")
    expect(code_max in (0, 1), f"--max 2 failed with {code_max}", (out_max, err_max))
    capped = json.loads(out_max)
    expect(capped["checked"] == 2, "expected exactly 2 runnable checks despite compile errors", capped)

    # 4. Adding boundary test + testing never_tested -> exit 0 (ok: true).
    pricing.write_text(
        """namespace rules

pub fn total_price(count: i64, unit: i64) -> i64 {
    let base = count * unit
    if count <= 10 { base } else { base - 5 }
}

test "all boundaries covered" {
    assert total_price(3, 10) == 30
    assert total_price(10, 10) == 100
    assert total_price(11, 10) == 105
    assert total_price(20, 10) == 195
}
"""
    )
    code_ok, out_ok, err_ok = run_cmd(project, "--max", "20", "--seconds", "60", "--json")
    expect(code_ok == 0, f"expected exit 0 when all mutants noticed, got {code_ok}", (out_ok, err_ok))
    ok_data = json.loads(out_ok)
    expect(ok_data["ok"] is True and ok_data["checked"] == 5 and ok_data["noticed"] == 5, "expected all 5 noticed", ok_data)

    # 5. Infinite-loop mutant caught by --timeout and counted separately in timed_out.
    pricing.write_text(
        """namespace rules

pub fn count_down(n: i64) -> i64 {
    let i = n
    while i > 0 { i -= 1 }
    i
}

test "count down reaches zero" {
    assert count_down(3) == 0
}
"""
    )
    code_to, out_to, err_to = run_cmd(project, "--max", "10", "--timeout", "2", "--seconds", "60", "--json")
    expect(code_to in (0, 1), f"timeout test failed with {code_to}", (out_to, err_to))
    to_data = json.loads(out_to)
    expect(to_data["timed_out"] >= 1 and to_data["noticed"] >= to_data["timed_out"],
           "expected infinite-loop mutant to count as timed_out and noticed", to_data)

    # 6. Author edit mid-run stops cleanly with exit 2.
    pricing.write_text(
        """namespace rules

pub fn multi(x: i64) -> i64 {
    let a = x + 1
    let b = a + 2
    let c = b + 3
    let d = c + 4
    let e = d + 5
    e + 6
}

test "multi adds up" { assert multi(1) == 22 }
"""
    )
    proc = subprocess.Popen([str(GDBLOOD), "check-tests", "--max", "20", "--seconds", "60", "--json"],
                            cwd=project, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

    def mutate_source_during_run() -> None:
        time.sleep(0.35)
        pricing.write_text(pricing.read_text() + "\n// edited mid-run\n")

    t = threading.Thread(target=mutate_source_during_run)
    t.start()
    out_ed, err_ed = proc.communicate(timeout=60)
    t.join()
    expect(proc.returncode == 2 and "source files changed" in out_ed + err_ed,
           f"expected exit 2 when author edits mid-run, got {proc.returncode}", (out_ed, err_ed))

    # 7. Unbounded allocation mutant caught by --memory limit and counted in out_of_memory.
    pricing.write_text(
        """namespace rules

pub fn fill_few(n: i64) -> u64 {
    let items: Vec<Vec<i64>> = []
    let i = n
    while i > 0 {
        items.push(Vec.filled(131072, i))
        i -= 1
    }
    items.len()
}

test "fill few stops at zero" { assert fill_few(3) == 3 }
"""
    )
    code_oom, out_oom, err_oom = run_cmd(project, "--max", "10", "--memory", "2048", "--timeout", "10", "--seconds", "60", "--json")
    expect(code_oom in (0, 1), f"oom test failed with {code_oom}", (out_oom, err_oom))
    oom_data = json.loads(out_oom)
    expect(oom_data["out_of_memory"] >= 1,
           "expected unbounded allocation mutant to hit memory limit and count in out_of_memory", oom_data)
    print(f"check-tests limits: timed_out={oom_data['timed_out']} out_of_memory={oom_data['out_of_memory']}")

    print("ok: check-tests command tests passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
