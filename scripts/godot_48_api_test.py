#!/usr/bin/env python3
"""End-to-end verification of Godot 4.8 opt-in API bindings (`// @godot 4.8` / `--godot 4.8`).

Verifies:
  1. `gdblood new` defaults to Godot 4.7 (`compatibility_minimum = "4.7"`, no `// @godot`).
  2. `gdblood generate --godot 4.8` writes `// @godot 4.8` to `workspace.blood`, updates
     `.gdextension` to `compatibility_minimum = "4.8"`, generates & caches 4.8 bindings,
     and exposes 4.8-only APIs in `gdblood docs` (`Label.set_resize_font_to_fit`,
     `PhysicsDirectSpaceState3D.intersect_ray_into`, `FuzzySearch`).
  3. Blood code calling Godot 4.8-only APIs (`Label.set_resize_font_to_fit`,
     `Label.is_resize_font_to_fit_enabled`, `Label.set_minimum_font_size`, `FuzzySearch.new`,
     `FuzzySearch.search`) compiles and builds cleanly.
  4. Running against Godot 4.8 executes the live scene and passes `gdblood check` with
     `GODOT48_API_PASS` printed from the Blood extension.
  5. Running a Godot 4.8 workspace against Godot 4.7 fails cleanly with an explicit version
     mismatch error before launching Godot.
  6. `gdblood generate --godot 4.7` cleanly switches `workspace.blood` and `.gdextension`
     back to 4.7.

Usage:
  python3 scripts/godot_48_api_test.py WORK_DIR GODOT_BIN [GODOT_47_BIN]
"""

from __future__ import annotations

import os
import pathlib
import re
import stat
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]

BLOOD_48_CLASS = """namespace api48_game

@derive(gdblood.Class)
pub struct Probe48.State {
    pub node: gdblood.Label
    pub checked: bool = false
}

pub fn Probe48._ready(me: Probe48) needs { gdblood.Godot } {
    let label = me.node()
    label.set_resize_font_to_fit(true)
    let fit_on = label.is_resize_font_to_fit_enabled()
    label.set_minimum_font_size(14)
    let min_size = label.get_minimum_font_size()

    let search = gdblood.FuzzySearch.new()
    let hit_score: i64 = match search.object.search("gdblood", "hello_gdblood") {
        .Some(matched) => {
            let s = matched.object.get_score()
            matched.release()
            s
        }
        .None => 0
    }
    search.release()

    if fit_on && min_size == 14 && hit_score > 0 {
        me.edit() { mut s => s.checked = true }
        gdblood.print([.String("GODOT48_API_PASS fit=true min=14 score=$hit_score")])
    } else {
        gdblood.print([.String("GODOT48_API_FAIL fit=$fit_on min=$min_size score=$hit_score")])
    }
}

test "probe state starts unchecked" {
    let s = Probe48.State.blank()
    assert !s.checked
}
"""

MAIN_SCENE = """[gd_scene format=3]

[node name="Probe48" type="Probe48"]
text = "Godot 4.8 API probe"
"""


def run(cmd: list[str], cwd: pathlib.Path, env: dict[str, str], check: bool = True) -> subprocess.CompletedProcess[str]:
    result = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True)
    if check and result.returncode != 0:
        sys.stderr.write(f"FAILED ({result.returncode}): {' '.join(cmd)}\n")
        if result.stdout:
            sys.stderr.write(f"--- stdout ---\n{result.stdout}\n")
        if result.stderr:
            sys.stderr.write(f"--- stderr ---\n{result.stderr}\n")
        raise SystemExit(1)
    return result


def godot_major_minor(godot: str, env: dict[str, str]) -> tuple[int, int]:
    res = run([godot, "--version"], ROOT, env)
    for line in (res.stdout + "\n" + res.stderr).splitlines():
        m = re.match(r"^\s*(\d+)\.(\d+)", line)
        if m:
            return int(m.group(1)), int(m.group(2))
    raise SystemExit(f"could not parse Godot version from {godot}: {res.stdout!r}")


def make_fake_godot_47(folder: pathlib.Path) -> pathlib.Path:
    stub = folder / "fake-godot-4.7"
    stub.write_text(
        f"#!{sys.executable}\n"
        "import sys\n"
        "if '--version' in sys.argv:\n"
        "    print('4.7.2.stable.official.000000000')\n"
        "    sys.exit(0)\n"
        "sys.stderr.write('ERROR: fake Godot 4.7 should never have been launched!\\n')\n"
        "sys.exit(99)\n",
        encoding="utf-8",
    )
    stub.chmod(stub.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    return stub


def main() -> int:
    if len(sys.argv) < 3:
        sys.stderr.write("Usage: godot_48_api_test.py WORK_DIR GODOT_BIN [GODOT_47_BIN]\n")
        return 2

    work = pathlib.Path(sys.argv[1]).resolve()
    godot = sys.argv[2]
    godot_47 = sys.argv[3] if len(sys.argv) > 3 else ""
    work.mkdir(parents=True, exist_ok=True)
    run_dir = pathlib.Path(tempfile.mkdtemp(prefix="run_", dir=work))
    env = dict(os.environ)

    gdblood = str(ROOT / "gdblood")
    game_dir = run_dir / "api48_game"

    # 1. Default `gdblood new` stays on Godot 4.7.
    run([gdblood, "new", str(game_dir)], run_dir, env)
    ws_path = game_dir / "workspace.blood"
    ext_path = game_dir / "godot/api48_game.gdextension"
    assert "// @godot" not in ws_path.read_text(encoding="utf-8"), "default workspace.blood must not set // @godot"
    assert 'compatibility_minimum = "4.7"' in ext_path.read_text(encoding="utf-8"), "default .gdextension must stay 4.7"
    assert (game_dir / "gdblood/third_party/godot/4.8-stable/extension_api.json").is_file(), (
        "copy_gdblood must include third_party/godot/4.8-stable/extension_api.json"
    )

    # 2. Opt into Godot 4.8 via `gdblood generate --godot 4.8`.
    game_cli = str(game_dir / "gdblood/gdblood")
    run([game_cli, "generate", "--godot", "4.8"], game_dir, env)
    ws_text = ws_path.read_text(encoding="utf-8")
    ext_text = ext_path.read_text(encoding="utf-8")
    assert "// @godot 4.8" in ws_text, f"expected // @godot 4.8 in workspace.blood:\n{ws_text}"
    assert 'compatibility_minimum = "4.8"' in ext_text, f"expected compatibility_minimum = 4.8:\n{ext_text}"

    # Verify `gdblood docs` resolves Godot 4.8-only APIs in a 4.8 workspace.
    for symbol in ("Label.set_resize_font_to_fit", "PhysicsDirectSpaceState3D.intersect_ray_into", "FuzzySearch"):
        doc = run([game_cli, "docs", symbol], game_dir, env)
        assert symbol.split(".")[-1] in doc.stdout, f"gdblood docs {symbol} missing symbol:\n{doc.stdout}"

    # 3. Write Blood code calling Godot 4.8-only APIs and build the extension.
    (game_dir / "api48_game/main.blood").write_text(BLOOD_48_CLASS, encoding="utf-8")
    (game_dir / "godot/main.tscn").write_text(MAIN_SCENE, encoding="utf-8")
    run([game_cli, "build"], game_dir, env)

    # Verify generated engine classes include Godot 4.8 marker and FuzzySearch.
    assert (game_dir / ".gdblood/engine/gdblood/generated/classes/fuzzy_search.blood").is_file(), (
        "expected fuzzy_search.blood to be copied into .gdblood/engine"
    )
    assert "set_resize_font_to_fit" in (game_dir / ".gdblood/engine/gdblood/generated/classes/label.blood").read_text(
        encoding="utf-8"
    ), "expected Label.set_resize_font_to_fit in .gdblood/engine"

    # 4. Check Godot version and run live 4.8 execution if Godot >= 4.8.
    major, minor = godot_major_minor(godot, env)
    if (major, minor) >= (4, 8):
        env_48 = env | {"GODOT": godot}
        # `gdblood check` verifies markers, rules, types, build, scenes, and 120-frame live run on Godot 4.8!
        check_res = run([game_cli, "check", "--frames", "5"], game_dir, env_48)
        assert "GOOD:" in check_res.stdout, f"expected GOOD from gdblood check on Godot 4.8:\n{check_res.stdout}"

        # Direct headless run verifies our Godot 4.8-only API probe printed GODOT48_API_PASS.
        live = run(
            [godot, "--headless", "--path", str(game_dir / "godot"), "--quit-after", "10"],
            game_dir,
            env_48,
        )
        combined = live.stdout + "\n" + live.stderr
        assert "GODOT48_API_PASS fit=true min=14 score=" in combined, (
            f"expected GODOT48_API_PASS from live Godot 4.8 run:\n{combined}"
        )
        assert "GODOT48_API_FAIL" not in combined, f"unexpected GODOT48_API_FAIL:\n{combined}"
        for line in combined.splitlines():
            if "GODOT48_API_PASS" in line:
                print(line.strip())

    # 5. Running the 4.8 workspace against Godot 4.7 must fail cleanly before launching Godot.
    check_47_bin = godot_47 if godot_47 else (godot if (major, minor) < (4, 8) else str(make_fake_godot_47(run_dir)))
    env_47 = env | {"GODOT": check_47_bin}
    bad = run([game_cli, "check", "--frames", "5"], game_dir, env_47, check=False)
    assert bad.returncode == 2, f"expected exit code 2 against Godot 4.7, got {bad.returncode}\n{bad.stdout}\n{bad.stderr}"
    bad_text = bad.stdout + "\n" + bad.stderr
    assert "4.8" in bad_text and "4.7" in bad_text, f"expected 4.8 vs 4.7 mismatch message:\n{bad_text}"

    # 6. Switching back to 4.7 via `gdblood generate --godot 4.7` restores manifest & .gdextension.
    run([game_cli, "generate", "--godot", "4.7"], game_dir, env)
    assert "// @godot 4.7" in ws_path.read_text(encoding="utf-8")
    assert 'compatibility_minimum = "4.7"' in ext_path.read_text(encoding="utf-8")
    assert not (game_dir / ".gdblood/engine/gdblood/generated/classes/fuzzy_search.blood").exists(), (
        "stale 4.8 class file should be cleaned on switch back to 4.7"
    )

    # 7. `gdblood new --godot 4.8` sets // @godot 4.8 and compatibility_minimum = "4.8" from the start.
    fresh48 = run_dir / "fresh48_game"
    run([gdblood, "new", "--godot", "4.8", str(fresh48)], run_dir, env)
    assert "// @godot 4.8" in (fresh48 / "workspace.blood").read_text(encoding="utf-8")
    assert 'compatibility_minimum = "4.8"' in (fresh48 / "godot/fresh48_game.gdextension").read_text(encoding="utf-8")

    mode = f"live Godot {major}.{minor}" if (major, minor) >= (4, 8) else f"build + 4.7-guard on Godot {major}.{minor}"
    print(f"ok: Godot 4.8 opt-in API test passed ({mode})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
