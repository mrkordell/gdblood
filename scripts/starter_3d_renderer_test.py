#!/usr/bin/env python3
"""End-to-end verification for v0.8.0 Track 1:
  - `gdblood new --template 3d` (and `--template 3d --rules` exit 2)
  - `gdblood check` on the generated 3D Forward+ starter
  - `gdblood play run tests/smoke.play` (Forward+ / renderer honesty & mismatch reporting)
  - `--headless` + explicit `--renderer` exit 2
  - `--renderer auto` loud fallback vs explicit `--renderer forward_plus` exit 2
  - `gdblood docs --find as_node` and `gdblood docs Node3D` synthesized helpers summary

Usage: starter_3d_renderer_test.py WORK_DIR GODOT
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def run(cmd: list[str], cwd: Path, env: dict[str, str] | None = None, timeout: int = 600) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)


def main() -> int:
    work = Path(sys.argv[1]).resolve()
    godot = str(Path(shutil.which(sys.argv[2]) or sys.argv[2]).resolve())
    work.mkdir(parents=True, exist_ok=True)
    base_env = {**os.environ, "GODOT": godot}

    # 1. `--template 3d --rules` must reject with exit 2.
    bad_rules = run([str(ROOT / "gdblood"), "new", "--template", "3d", "--rules", str(work / "bad-rules")], ROOT, base_env)
    if bad_rules.returncode != 2:
        sys.exit(f"expected exit 2 for `new --template 3d --rules`, got {bad_rules.returncode}:\n{bad_rules.stderr}")

    # 2. Scaffold a 3D starter project.
    game = work / "orbit-3d"
    if game.exists():
        shutil.rmtree(game)
    made = run([str(ROOT / "gdblood"), "new", "--template", "3d", str(game)], ROOT, base_env)
    if made.returncode != 0:
        sys.exit(f"`gdblood new --template 3d` failed ({made.returncode}):\n{made.stdout}\n{made.stderr}")
    if (game / "templates").exists():
        sys.exit("starter `templates/` directory leaked into generated 3D project")
    proj_text = (game / "godot/project.godot").read_text(encoding="utf-8")
    if 'renderer/rendering_method="forward_plus"' not in proj_text:
        sys.exit(f"3D starter project.godot missing forward_plus:\n{proj_text}")

    cli = str(game / "gdblood/gdblood")

    # 3. `gdblood check` compiles, runs pure unit tests, validates 3D scene, and runs 120 frames.
    checked = run([cli, "check"], game, base_env)
    if checked.returncode != 0:
        sys.exit(f"3D starter `gdblood check` failed ({checked.returncode}):\n{checked.stdout}\n{checked.stderr}")

    # 4. `gdblood docs --find as_node`, `docs as_node`, and `docs Node3D`.
    docs_env = {**base_env, "GODOT": "/bin/false"}
    find_as = run([cli, "docs", "--find", "as_node"], game, docs_env)
    if find_as.returncode != 0 or find_as.stdout.splitlines()[:1] != ["as_node"]:
        sys.exit(f"`docs --find as_node` did not rank `as_node` first:\n{find_as.stdout}\n{find_as.stderr}")
    doc_as = run([cli, "docs", "as_node"], game, docs_env)
    if doc_as.returncode != 0 or "downcast" not in doc_as.stdout:
        sys.exit(f"`docs as_node` missing downcast guidance:\n{doc_as.stdout}\n{doc_as.stderr}")
    doc_n3d = run([cli, "docs", "Node3D"], game, docs_env)
    if doc_n3d.returncode != 0 or "gdblood helpers:" not in doc_n3d.stdout or "as_node" not in doc_n3d.stdout:
        sys.exit(f"`docs Node3D` missing synthesized helpers summary:\n{doc_n3d.stdout}\n{doc_n3d.stderr}")

    # 5. `--headless` + explicit `--renderer` must fail up front with exit 2.
    bad_start = run([cli, "play", "start", "--headless", "--renderer", "forward_plus", "--close", "status"], game, base_env)
    if bad_start.returncode != 2:
        sys.exit(f"expected exit 2 for `play start --headless --renderer forward_plus`, got {bad_start.returncode}:\n{bad_start.stdout}\n{bad_start.stderr}")
    bad_run = run([cli, "play", "run", "--headless", "--renderer", "forward_plus", "tests/smoke.play"], game, base_env)
    if bad_run.returncode != 2:
        sys.exit(f"expected exit 2 for `play run --headless --renderer forward_plus`, got {bad_run.returncode}:\n{bad_run.stdout}\n{bad_run.stderr}")

    # 6. Headless status never flags mismatch and reports `"dummy"`.
    hl = run([cli, "play", "--json", "start", "--headless", "--close", "status"], game, base_env)
    if hl.returncode != 0:
        sys.exit(f"headless `play start --close` failed:\n{hl.stdout}\n{hl.stderr}")
    hl_json = json.loads(hl.stdout.splitlines()[0])
    if hl_json.get("renderer") != "dummy" or hl_json.get("renderer_mismatch") is not False:
        sys.exit(f"unexpected headless status renderer info: {hl_json}")

    has_screen = shutil.which("Xvfb") is not None or os.environ.get("GDBLOOD_PLAY_DISPLAY") == "inherit"
    if not has_screen:
        print("ok: 3D starter check + docs + headless renderer checks passed (no Xvfb for rendered shots)")
        return 0

    # 7. Run `tests/smoke.play` end-to-end and verify renderer telemetry in JSON output.
    smoke = run([cli, "play", "--json", "run", "tests/smoke.play"], game, base_env)
    if smoke.returncode != 0:
        sys.exit(f"3D starter `tests/smoke.play` failed ({smoke.returncode}):\n{smoke.stdout}\n{smoke.stderr}")
    smoke_json = json.loads(smoke.stdout.strip().splitlines()[-1])
    if not smoke_json.get("is_passed") or not smoke_json.get("renderer") or smoke_json.get("requested_renderer") != "forward_plus":
        sys.exit(f"unexpected `play run --json` renderer report: {smoke_json}")
    smoke_png = game / ".gdblood/smoke.png"
    if not smoke_png.is_file() or not smoke_png.read_bytes().startswith(b"\x89PNG"):
        sys.exit(f"3D starter smoke screenshot missing or invalid PNG: {smoke_png}")

    # 8. Renderer mismatch & strict exit-2 verification:
    #    - On direct Linux Godot ELF binaries (CI / local binary), simulate a Vulkan-less container via
    #      `VK_ICD_FILENAMES=/nonexistent/...` + `GDBLOOD_PLAY_DISPLAY=xvfb`:
    #        * `--renderer auto` falls back loudly (`renderer_mismatch: true`, stderr warning, shot suffix)
    #        * explicit `--renderer forward_plus` fails loudly with exit 2
    #        * explicit `--renderer gl_compatibility` succeeds with `renderer_mismatch: false`
    #    - On managed GPU launchers (wrapper scripts that strip `--rendering-method` / manage the display
    #      externally), verify Forward+ Vulkan telemetry + shot text suffix directly, AND verify Stage 2
    #      post-startup strict mismatch (exit 2) when requesting `--renderer gl_compatibility` on a Forward+ project.
    is_direct_linux_elf = sys.platform.startswith("linux") and Path(godot).read_bytes()[:4] == b"\x7fELF"
    no_vk_env = {**base_env, "VK_ICD_FILENAMES": "/nonexistent/gdblood_no_vk_icd.json", "GDBLOOD_PLAY_DISPLAY": "xvfb"}
    auto_fb = run([cli, "play", "--json", "start", "--close", "--renderer", "auto", "shot fallback.png"], game, no_vk_env)
    if auto_fb.returncode != 0:
        sys.exit(f"`--renderer auto` run failed ({auto_fb.returncode}):\n{auto_fb.stdout}\n{auto_fb.stderr}")
    fb_lines = [json.loads(line) for line in auto_fb.stdout.splitlines() if line.strip().startswith("{")]
    if len(fb_lines) < 2:
        sys.exit(f"expected status + shot JSON lines:\n{auto_fb.stdout}")
    st_json, shot_json = fb_lines[0], fb_lines[1]
    shot_val = shot_json.get("value", {})

    if is_direct_linux_elf:
        if st_json.get("renderer") != "gl_compatibility" or st_json.get("requested_renderer") != "forward_plus" or st_json.get("renderer_mismatch") is not True:
            sys.exit(f"auto fallback status missing loud mismatch: {st_json}")
        if "WARNING: renderer fallback [gl_compatibility != project forward_plus!]" not in auto_fb.stderr:
            sys.exit(f"auto fallback missing stderr warning:\n{auto_fb.stderr}")
        if shot_val.get("renderer") != "gl_compatibility" or shot_val.get("requested_renderer") != "forward_plus" or shot_val.get("renderer_mismatch") is not True:
            sys.exit(f"auto fallback shot missing renderer mismatch in value: {shot_json}")

        # Text mode `shot` must show the prominent mismatch banner.
        auto_fb_txt = run([cli, "play", "start", "--close", "--renderer", "auto", "shot fallback_txt.png"], game, no_vk_env)
        if auto_fb_txt.returncode != 0 or "[gl_compatibility != project forward_plus!]" not in auto_fb_txt.stdout:
            sys.exit(f"auto fallback text output missing mismatch suffix:\n{auto_fb_txt.stdout}\n{auto_fb_txt.stderr}")

        strict_fail = run([cli, "play", "start", "--close", "--renderer", "forward_plus", "status"], game, no_vk_env)
        if strict_fail.returncode != 2:
            sys.exit(f"expected exit 2 for explicit `--renderer forward_plus` without Vulkan ICD, got {strict_fail.returncode}:\n{strict_fail.stdout}\n{strict_fail.stderr}")

        explicit_gl = run([cli, "play", "--json", "start", "--close", "--renderer", "gl_compatibility", "shot gl.png"], game, no_vk_env)
        if explicit_gl.returncode != 0:
            sys.exit(f"explicit `--renderer gl_compatibility` failed:\n{explicit_gl.stdout}\n{explicit_gl.stderr}")
        gl_lines = [json.loads(line) for line in explicit_gl.stdout.splitlines() if line.strip().startswith("{")]
        if gl_lines[0].get("renderer") != "gl_compatibility" or gl_lines[0].get("renderer_mismatch") is not False:
            sys.exit(f"explicit gl_compatibility should not report mismatch: {gl_lines[0]}")
    else:
        # Managed GPU launcher or non-Linux platform.
        if st_json.get("renderer") != "forward_plus" or st_json.get("renderer_mismatch") is not False:
            sys.exit(f"managed launcher status unexpected: {st_json}")
        if shot_val.get("renderer") != "forward_plus" or shot_val.get("renderer_mismatch") is not False:
            sys.exit(f"managed launcher shot value unexpected: {shot_json}")

        txt_run = run([cli, "play", "start", "--close", "--renderer", "auto", "shot managed_txt.png"], game, no_vk_env)
        if txt_run.returncode != 0 or "[forward_plus / " not in txt_run.stdout:
            sys.exit(f"managed launcher text shot missing renderer suffix:\n{txt_run.stdout}\n{txt_run.stderr}")

        gl_try = run([cli, "play", "--json", "start", "--close", "--renderer", "gl_compatibility", "shot gl.png"], game, no_vk_env)
        gl_lines = [json.loads(line) for line in gl_try.stdout.splitlines() if line.strip().startswith("{")]
        if gl_try.returncode == 2:
            # Launcher stripped `--rendering-method` and launched Forward+ -> Stage 2 strict mismatch caught with exit 2!
            if not gl_lines or gl_lines[0].get("renderer") != "forward_plus" or gl_lines[0].get("requested_renderer") != "gl_compatibility" or gl_lines[0].get("renderer_mismatch") is not True:
                sys.exit(f"managed launcher strict mismatch JSON unexpected: {gl_lines}\n{gl_try.stderr}")
        elif gl_try.returncode == 0:
            if not gl_lines or gl_lines[0].get("renderer") != "gl_compatibility" or gl_lines[0].get("renderer_mismatch") is not False:
                sys.exit(f"explicit gl_compatibility should not report mismatch: {gl_lines}")
        else:
            sys.exit(f"unexpected exit code {gl_try.returncode} for explicit `--renderer gl_compatibility`:\n{gl_try.stdout}\n{gl_try.stderr}")

    print("ok: 3D starter, docs discoverability, and Forward+/renderer honesty checks passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
