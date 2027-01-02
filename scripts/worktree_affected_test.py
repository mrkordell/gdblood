#!/usr/bin/env python3
"""End-to-end verification of Track 4:
  1. Cross-worktree content-addressed `.godot/imported` cache (dest_files + `.md5` sidecars,
     0 asset re-imports in worktree 2, `[rendering]` cache invalidation, multi-file `.gltf`
     exclusion, and `GDBLOOD_NO_IMPORT_CACHE=1` opt-out).
  2. `gdblood check --affected[=BASE]` and `gdblood test --affected[=BASE]` (non-git & invalid
     BASE exit 2, unborn HEAD fallback, 0-affected `.Packages([])` skipping `blood test` while
     still running `scenes`/`run`, `test_dependencies` reverse closure, folder boundary matching,
     cross-package git renames, and subdirectory workspaces).

Usage:
  python3 scripts/worktree_affected_test.py WORK_DIR GODOT_BIN
"""

from __future__ import annotations

import base64
import json
import os
import pathlib
import shutil
import struct
import subprocess
import sys
import time
import zlib

ROOT = pathlib.Path(__file__).resolve().parents[1]
GDBLOOD = str(ROOT / "gdblood")


def run(
    cmd: list[str],
    cwd: pathlib.Path,
    env: dict[str, str],
    expect_rc: int | None = 0,
    timeout: int = 300,
) -> subprocess.CompletedProcess[str]:
    proc = subprocess.run(
        cmd,
        cwd=str(cwd),
        env=env,
        capture_output=True,
        text=True,
        timeout=timeout,
    )
    if expect_rc is not None and proc.returncode != expect_rc:
        raise AssertionError(
            f"command {cmd!r} in {cwd} exited {proc.returncode} (expected {expect_rc})\n"
            f"--- stdout ---\n{proc.stdout}\n--- stderr ---\n{proc.stderr}"
        )
    return proc


def git(cwd: pathlib.Path, env: dict[str, str], *args: str) -> str:
    return run(["git", *args], cwd, env).stdout


def make_png(width: int, height: int, seed: int) -> bytes:
    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    rows = []
    for y in range(height):
        row = bytearray(1 + width * 4)
        row[0] = 0
        for x in range(width):
            off = 1 + x * 4
            row[off] = (x * 7 + seed * 31) & 0xFF
            row[off + 1] = (y * 11 + seed * 17) & 0xFF
            row[off + 2] = ((x ^ y) + seed * 53) & 0xFF
            row[off + 3] = 255
        rows.append(bytes(row))
    raw = b"".join(rows)
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(raw, level=1))
        + chunk(b"IEND", b"")
    )


def write_minimal_gltf(assets_dir: pathlib.Path) -> None:
    """Writes a valid multi-file glTF 2.0 (box.gltf + box.bin) to verify multi-file exclusion."""
    # Single triangle: 3 float32 positions (36 bytes) + 3 uint16 indices (6 bytes, padded to 8).
    positions = struct.pack("<9f", 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0)
    indices = struct.pack("<3H2x", 0, 1, 2)
    bin_bytes = positions + indices
    (assets_dir / "tri.bin").write_bytes(bin_bytes)
    gltf = {
        "asset": {"version": "2.0"},
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"mesh": 0}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "indices": 1}]}],
        "buffers": [{"uri": "tri.bin", "byteLength": len(bin_bytes)}],
        "bufferViews": [
            {"buffer": 0, "byteOffset": 0, "byteLength": 36, "target": 34962},
            {"buffer": 0, "byteOffset": 36, "byteLength": 6, "target": 34963},
        ],
        "accessors": [
            {"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [0, 0, 0], "max": [1, 1, 0]},
            {"bufferView": 1, "componentType": 5123, "count": 3, "type": "SCALAR", "min": [0], "max": [2]},
        ],
    }
    (assets_dir / "tri.gltf").write_text(json.dumps(gltf, indent=2) + "\n", encoding="utf-8")


def write_godot_spy(path: pathlib.Path, real_godot: str, log_path: pathlib.Path) -> None:
    script = f"""#!/usr/bin/env bash
set -euo pipefail
for arg in "$@"; do
  if [[ "$arg" == "--import" ]]; then
    echo "=== IMPORT_INVOCATION ===" >> "{log_path}"
    exec "{real_godot}" "$@" 2>&1 | tee -a "{log_path}"
  fi
done
exec "{real_godot}" "$@"
"""
    path.write_text(script, encoding="utf-8")
    path.chmod(0o755)


def test_cross_worktree_import_cache(work: pathlib.Path, godot: str, base_env: dict[str, str]) -> None:
    print("== Suite A: Cross-worktree .godot/imported CoW cache (Godot 4.7) ==", flush=True)
    cache_dir = work / "shared_import_cache"
    wt1 = work / "cache_wt1"
    run([GDBLOOD, "new", str(wt1)], ROOT, base_env)

    # Add 8 distinct PNGs, 1 SVG, and 1 multi-file glTF (.gltf + .bin) into wt1/godot/assets/.
    assets = wt1 / "godot/assets"
    assets.mkdir(parents=True, exist_ok=True)
    for i in range(8):
        (assets / f"tex_{i}.png").write_bytes(make_png(128, 128, i + 1))
    (assets / "badge.svg").write_text(
        '<svg xmlns="http://www.w3.org/2000/svg" width="32" height="32"><circle cx="16" cy="16" r="14" fill="#3a86ff"/></svg>\n',
        encoding="utf-8",
    )
    write_minimal_gltf(assets)

    git(wt1, base_env, "init", "-q")
    git(wt1, base_env, "config", "user.name", "test")
    git(wt1, base_env, "config", "user.email", "test@example.com")

    env_wt1 = base_env | {
        "GODOT": godot,
        "GDBLOOD_IMPORT_CACHE": str(cache_dir),
        "GDBLOOD_NO_IMPORT_CACHE": "0",
    }
    t0 = time.monotonic()
    r1 = run([str(wt1 / "gdblood/gdblood"), "setup"], wt1, env_wt1)
    cold_sec = time.monotonic() - t0
    out1 = r1.stdout + r1.stderr
    assert "gdblood: imported: 0 cached," in out1, f"expected 0 cached in WT1:\n{out1}"

    # Verify cache populated for all 9 single-file assets and excluded multi-file tri.gltf.
    manifests = list(cache_dir.glob("*/manifest.txt"))
    assert len(manifests) == 9, f"expected 9 cached entries (8 PNG + 1 SVG), got {len(manifests)}"
    for m in manifests:
        text = m.read_text(encoding="utf-8")
        assert "tri.gltf" not in text, f"multi-file .gltf must NOT be cached: {text}"
        assert ".md5" in text, f"expected sibling .md5 sidecar in cache manifest:\n{text}"

    # Commit the repo INCLUDING generated .import files (standard Godot workflow; .godot/ is gitignored).
    git(wt1, base_env, "add", ".")
    git(wt1, base_env, "commit", "-qm", "initial with assets and imports")

    # Worktree 2 (with multi-file tri.gltf still present): 9 cached, 1 fresh (only tri.gltf).
    wt2 = work / "cache_wt2"
    git(wt1, base_env, "worktree", "add", "-q", str(wt2))
    assert not (wt2 / "godot/.godot").exists(), "fresh worktree should not have .godot/"
    spy2_log = work / "spy2.log"
    spy2 = work / "godot_spy2.sh"
    write_godot_spy(spy2, godot, spy2_log)
    env_wt2 = base_env | {
        "GODOT": str(spy2),
        "GDBLOOD_IMPORT_CACHE": str(cache_dir),
        "GDBLOOD_NO_IMPORT_CACHE": "0",
    }
    r2 = run([str(wt2 / "gdblood/gdblood"), "setup"], wt2, env_wt2)
    out2 = r2.stdout + r2.stderr
    assert "gdblood: imported: 9 cached, 1 fresh" in out2, f"expected '9 cached, 1 fresh' in WT2:\n{out2}"
    assert (wt2 / "godot/.godot/uid_cache.bin").is_file(), "WT2 must still regenerate per-worktree uid_cache.bin"
    imported2 = sorted(p.name for p in (wt2 / "godot/.godot/imported").iterdir())
    md5_files2 = [n for n in imported2 if n.endswith(".md5")]
    assert len(md5_files2) >= 9, f"expected >=9 .md5 sidecars hydrated in WT2, got {md5_files2}"

    # Worktree 2b (pure self-contained assets only — remove tri.gltf/.bin/.import):
    # MUST perform 0 asset re-imports in Godot 4.7!
    wt2b = work / "cache_wt2b"
    git(wt1, base_env, "worktree", "add", "-q", str(wt2b))
    for fname in ("tri.gltf", "tri.gltf.import", "tri.bin"):
        (wt2b / "godot/assets" / fname).unlink()
    spy2b_log = work / "spy2b.log"
    spy2b = work / "godot_spy2b.sh"
    write_godot_spy(spy2b, godot, spy2b_log)
    env_wt2b = base_env | {
        "GODOT": str(spy2b),
        "GDBLOOD_IMPORT_CACHE": str(cache_dir),
        "GDBLOOD_NO_IMPORT_CACHE": "0",
    }
    t1 = time.monotonic()
    r2b = run([str(wt2b / "gdblood/gdblood"), "setup"], wt2b, env_wt2b)
    warm_sec = time.monotonic() - t1
    out2b = r2b.stdout + r2b.stderr
    assert "gdblood: imported: 9 cached, 0 fresh" in out2b, f"expected '9 cached, 0 fresh' in WT2b:\n{out2b}"
    spy2b_text = spy2b_log.read_text(encoding="utf-8") if spy2b_log.exists() else ""
    assert "Started (Re)Importing Assets" not in spy2b_text, (
        f"Godot 4.7 re-imported assets in WT2b despite .md5 hydration!\n{spy2b_text}"
    )
    assert (wt2b / "godot/.godot/uid_cache.bin").is_file(), "WT2b must have uid_cache.bin"
    print(f"  OK: WT2b hydrated 9 assets + .md5 sidecars with 0 Godot re-imports (cold={cold_sec:.2f}s, warm={warm_sec:.2f}s)", flush=True)

    # Worktree 3: change project.godot [rendering] -> cache MUST invalidate (0 cached).
    wt3 = work / "cache_wt3"
    git(wt1, base_env, "worktree", "add", "-q", str(wt3))
    proj_path = wt3 / "godot/project.godot"
    proj_text = proj_path.read_text(encoding="utf-8")
    if "[rendering]" in proj_text:
        proj_text += "\ntextures/vram_compression/import_etc2_astc=true\n"
    else:
        proj_text += "\n[rendering]\ntextures/vram_compression/import_etc2_astc=true\n"
    proj_path.write_text(proj_text, encoding="utf-8")
    r3 = run([str(wt3 / "gdblood/gdblood"), "setup"], wt3, env_wt1)
    out3 = r3.stdout + r3.stderr
    assert "gdblood: imported: 0 cached," in out3, f"expected 0 cached after [rendering] change in WT3:\n{out3}"
    print("  OK: [rendering] change in project.godot invalidated cache cleanly", flush=True)

    # Worktree 4: GDBLOOD_NO_IMPORT_CACHE=1 opts out cleanly (0 cached).
    wt4 = work / "cache_wt4"
    git(wt1, base_env, "worktree", "add", "-q", str(wt4))
    env_no_cache = env_wt1 | {"GDBLOOD_NO_IMPORT_CACHE": "1"}
    r4 = run([str(wt4 / "gdblood/gdblood"), "setup"], wt4, env_no_cache)
    out4 = r4.stdout + r4.stderr
    assert "gdblood: imported: 0 cached," in out4, f"expected 0 cached with GDBLOOD_NO_IMPORT_CACHE=1:\n{out4}"
    print("  OK: GDBLOOD_NO_IMPORT_CACHE=1 bypassed import cache", flush=True)


def test_affected_git_workflows(work: pathlib.Path, godot: str, base_env: dict[str, str]) -> None:
    print("== Suite B: check/test --affected[=BASE] live git & Godot E2E ==", flush=True)
    repo = work / "affected_repo"
    ws = repo / "apps/demo"
    ws.parent.mkdir(parents=True, exist_ok=True)
    run([GDBLOOD, "new", str(ws)], ROOT, base_env)

    # Add sibling packages `rules`, `rules_v2`, and `test_kit` (rules -> test_deps: test_kit; my_game -> deps: rules, rules_v2).
    (ws / "rules").mkdir()
    (ws / "rules/package.blood").write_text(
        'Package {\n    name: "rules"\n    deps: [\n        Dep { name: "gdblood_state" }\n    ]\n    test_deps: [\n        Dep { name: "test_kit" }\n    ]\n}\n',
        encoding="utf-8",
    )
    (ws / "rules/core.blood").write_text(
        'namespace rules\n\npub fn score(x: i64) -> i64 { x + 1 }\n',
        encoding="utf-8",
    )
    (ws / "rules/core_tests.blood").write_text(
        'namespace rules\n\ntest "rules score adds one" {\n    assert score(test_kit.base_value()) == 11\n}\n',
        encoding="utf-8",
    )

    (ws / "rules_v2").mkdir()
    (ws / "rules_v2/package.blood").write_text('Package {\n    name: "rules_v2"\n}\n', encoding="utf-8")
    (ws / "rules_v2/v2.blood").write_text(
        'namespace rules_v2\n\npub fn bonus(x: i64) -> i64 { x * 2 }\n\ntest "rules_v2 bonus doubles" {\n    assert bonus(4) == 8\n}\n',
        encoding="utf-8",
    )

    (ws / "test_kit").mkdir()
    (ws / "test_kit/package.blood").write_text('Package {\n    name: "test_kit"\n}\n', encoding="utf-8")
    (ws / "test_kit/kit.blood").write_text(
        'namespace test_kit\n\npub fn base_value() -> i64 { 10 }\n\ntest "test_kit base value" {\n    assert base_value() == 10\n}\n',
        encoding="utf-8",
    )

    # Wire members into workspace.blood and deps into demo/package.blood.
    ws_manifest = (ws / "workspace.blood").read_text(encoding="utf-8")
    ws_manifest = ws_manifest.replace(
        '"demo"',
        '"demo"\n        "rules"\n        "rules_v2"\n        "test_kit"',
    )
    (ws / "workspace.blood").write_text(ws_manifest, encoding="utf-8")

    (ws / "demo/package.blood").write_text(
        'Package {\n'
        '    name: "demo"\n'
        '    deps: [\n'
        '        Dep {\n'
        '            name: "gdblood"\n'
        '            allow_ffi: true\n'
        '        }\n'
        '        Dep { name: "rules" }\n'
        '        Dep { name: "rules_v2" }\n'
        '    ]\n'
        '    ffi: Ffi {\n'
        '        symbols: ["gdblood_*"]\n'
        '    }\n'
        '}\n',
        encoding="utf-8",
    )

    cli = str(ws / "gdblood/gdblood")
    env = base_env | {"GODOT": godot, "GDBLOOD_NO_IMPORT_CACHE": "1"}

    # 1. Non-git workspace -> exit 2 for both check and test.
    run([cli, "check", "--quick", "--affected", "--json"], ws, env, expect_rc=2)
    run([cli, "test", "--affected"], ws, env, expect_rc=2)
    print("  OK: non-git workspace exits 2", flush=True)

    # 2. Brand-new git repo at repo root (workspace is in subdir `apps/demo/`), unborn HEAD -> falls back to .All.
    git(repo, env, "init", "-q")
    git(repo, env, "config", "user.name", "test")
    git(repo, env, "config", "user.email", "test@example.com")
    unborn = run([cli, "check", "--quick", "--affected", "--json"], ws, env)
    unborn_json = json.loads(unborn.stdout)
    assert unborn_json["ok"] is True
    assert unborn_json["tests_passed"] >= 3, f"expected full test suite on unborn HEAD, got {unborn_json}"
    print("  OK: unborn HEAD falls back cleanly to .All", flush=True)

    # Initial commit.
    git(repo, env, "add", ".")
    git(repo, env, "commit", "-qm", "initial subdir workspace")

    # 3. Invalid BASE and leading-`-` BASE -> exit 2 for both check and test.
    for bad in ("--affected=no-such-ref-xyz", "--affected=-evil", "--affected="):
        run([cli, "check", "--quick", bad, "--json"], ws, env, expect_rc=2)
        run([cli, "test", bad], ws, env, expect_rc=2)
    print("  OK: invalid BASE and leading-`-` BASE exit 2", flush=True)

    # 4. 0-affected Blood packages (edit only README.md):
    #    Full `check --affected` MUST skip `blood test`, record all game packages in `skipped_packages` +
    #    `NOT CHECKED`, and STILL run `scenes` and `run` in Godot!
    (ws / "README.md").write_text("# docs edit only\n", encoding="utf-8")
    zero_check = run([cli, "check", "--affected", "--frames", "10", "--max-fps", "60", "--json"], ws, env)
    zero_json = json.loads(zero_check.stdout)
    assert zero_json["ok"] is True
    assert zero_json["tests_passed"] == 0, f"expected 0 tests ran on README edit: {zero_json}"
    assert set(zero_json["skipped_packages"]) == {"demo", "rules", "rules_v2"}, f"unexpected skipped_packages: {zero_json}"
    assert any("unaffected packages skipped by --affected" in line for line in zero_json["not_checked"]), zero_json
    assert "scenes" in zero_json["checked"] and "run" in zero_json["checked"], f"scenes/run must still execute: {zero_json}"

    zero_test = run([cli, "test", "--affected"], ws, env)
    assert "0 affected packages" in (zero_test.stdout + zero_test.stderr)
    (ws / "README.md").unlink()
    print("  OK: 0-affected skips blood test while check still runs scenes + run", flush=True)

    # 5. test_dependencies reverse closure: editing `test_kit/kit.blood` reaches `rules` and `demo`,
    #    skipping sibling `rules_v2`.
    (ws / "test_kit/kit.blood").write_text(
        'namespace test_kit\n\n// comment tweak\npub fn base_value() -> i64 { 10 }\n\ntest "test_kit base value" {\n    assert base_value() == 10\n}\n',
        encoding="utf-8",
    )
    td_check = run([cli, "check", "--quick", "--affected", "--json"], ws, env)
    td_json = json.loads(td_check.stdout)
    assert td_json["ok"] is True
    assert td_json["skipped_packages"] == ["rules_v2"], f"expected only rules_v2 skipped: {td_json}"
    td_test = run([cli, "test", "--affected"], ws, env)
    assert "skipped: rules_v2" in (td_test.stdout + td_test.stderr), td_test.stdout + td_test.stderr
    git(repo, env, "checkout", "--", "apps/demo/test_kit/kit.blood")
    print("  OK: test_dependencies reverse closure scopes to demo + rules", flush=True)

    # 6. Folder boundary: editing `rules_v2/v2.blood` must NOT mark `rules` affected.
    (ws / "rules_v2/v2.blood").write_text(
        'namespace rules_v2\n\n// tweak\npub fn bonus(x: i64) -> i64 { x * 2 }\n\ntest "rules_v2 bonus doubles" {\n    assert bonus(4) == 8\n}\n',
        encoding="utf-8",
    )
    v2_check = run([cli, "check", "--quick", "--affected", "--json"], ws, env)
    v2_json = json.loads(v2_check.stdout)
    assert v2_json["ok"] is True
    assert v2_json["skipped_packages"] == ["rules"], f"rules must not be swallowed by rules_v2: {v2_json}"
    git(repo, env, "checkout", "--", "apps/demo/rules_v2/v2.blood")
    print("  OK: exact folder boundary keeps rules separate from rules_v2", flush=True)

    # 7. Rename across packages + `--affected=HEAD~1`: both old (`rules`) and new (`rules_v2`) affected.
    (ws / "rules/extra.blood").write_text("namespace rules\n\npub fn extra() -> i64 { 1 }\n", encoding="utf-8")
    git(repo, env, "add", "apps/demo/rules/extra.blood")
    git(repo, env, "commit", "-qm", "add rules/extra.blood")
    git(repo, env, "mv", "apps/demo/rules/extra.blood", "apps/demo/rules_v2/extra.blood")
    (ws / "rules_v2/extra.blood").write_text("namespace rules_v2\n\npub fn extra() -> i64 { 1 }\n", encoding="utf-8")
    git(repo, env, "add", "-A")
    git(repo, env, "commit", "-qm", "rename extra.blood from rules to rules_v2")
    ren_check = run([cli, "check", "--quick", "--affected=HEAD~1", "--json"], ws, env)
    ren_json = json.loads(ren_check.stdout)
    assert ren_json["ok"] is True
    assert ren_json["skipped_packages"] == [], f"rename across rules->rules_v2 must affect all 3 game packages: {ren_json}"
    print("  OK: cross-package git rename with --affected=HEAD~1 affects both packages", flush=True)


def main() -> int:
    if len(sys.argv) < 3:
        sys.exit("Usage: python3 scripts/worktree_affected_test.py WORK_DIR GODOT_BIN")
    work = pathlib.Path(sys.argv[1]).resolve()
    work.mkdir(parents=True, exist_ok=True)
    godot = shutil.which(sys.argv[2]) or sys.argv[2]
    godot = str(pathlib.Path(godot).resolve())

    base_env = os.environ.copy()
    test_cross_worktree_import_cache(work, godot, base_env)
    test_affected_git_workflows(work, godot, base_env)
    print("ok: worktree import cache and --affected E2E passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
