#!/usr/bin/env python3
"""Tests the Guided Local Install & Setup Dialog (`addons/gdblood/setup_dialog.gd` + `export_plugin.gd`):

Part 1: Standalone GDScript unit tests (`scripts/guided_setup_unit_test.gd`) covering
`probe_toolchain()`, `discovered_env()`, `find_command()`, wrong Blood version detection,
freshly installed tools in `GDBLOOD_TOOLS` / `XDG_DATA_HOME` without touching `PATH`,
simulated Windows/macOS layouts, and `SetupDialog` UI/signals.

Part 2: Live Godot editor end-to-end test proving the zero-restart local-install workflow:
open a fresh project with ZERO prebuilt `.so` and ZERO tools on `PATH` -> Play fails with honest
setup guidance -> install `gdblood` + `blood` into `XDG_DATA_HOME/gdblood/tools` WHILE GODOT STAYS OPEN ->
trigger `Check Again & Build` -> builds native library locally, loads the GDExtension without restarting
Godot, and Play immediately runs the newly built Blood code!

Usage:
    python3 scripts/guided_setup_test.py WORK_DIR GODOT
"""

from __future__ import annotations

import json
import os
import pathlib
import re
import shutil
import stat
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent


def fail(msg: str, log: str = "") -> None:
    print(f"scripts/guided_setup_test.py: FAIL: {msg}", file=sys.stderr)
    if log:
        print(log, file=sys.stderr)
    raise SystemExit(1)


def write_exec(path: pathlib.Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")
    path.chmod(path.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


def read_wanted_blood() -> str:
    text = (ROOT / "pkg/gdblood_cli/library_source.blood").read_text(encoding="utf-8")
    m = re.search(r'^pub const WANTED_BLOOD: str = "([^"]+)"$', text, re.MULTILINE)
    if not m:
        fail("could not parse WANTED_BLOOD from library_source.blood")
    return m.group(1)


def run_part1_unit_tests(work: pathlib.Path, godot: str, wanted_blood: str) -> None:
    print("=== Part 1: probe_toolchain(), discovered_env(), and SetupDialog unit tests ===")
    fix = work / "fixtures"
    if fix.exists():
        shutil.rmtree(fix)
    fix.mkdir(parents=True)

    # A gdblood asset dir WITHOUT the bash launcher `gdblood/gdblood`, so probe_toolchain must use installed tools.
    no_launcher = fix / "gdblood_assets"
    (no_launcher / "pkg/gdblood_cli").mkdir(parents=True)
    shutil.copy2(ROOT / "pkg/gdblood_cli/library_source.blood", no_launcher / "pkg/gdblood_cli/library_source.blood")

    empty_tools = fix / "empty_tools"
    empty_tools.mkdir()

    fake_clang = fix / "fake_clang"
    write_exec(fake_clang, "#!/bin/sh\necho 'clang version 18.0.0'\n")

    # Old Blood (0.0.26) in GDBLOOD_TOOLS.
    old_tools = fix / "old_blood_tools"
    write_exec(old_tools / "gdblood", "#!/bin/sh\nexit 0\n")
    write_exec(old_tools / "blood/bin/blood", "#!/bin/sh\necho 'blood 0.0.26 (#old)'\n")

    # Newer mismatched Blood (0.0.31) in GDBLOOD_TOOLS.
    newer_tools = fix / "newer_blood_tools"
    write_exec(newer_tools / "gdblood", "#!/bin/sh\nexit 0\n")
    write_exec(newer_tools / "blood/bin/blood", "#!/bin/sh\necho 'blood 0.0.31 (#newer)'\n")

    # Good tools (wanted_blood) in GDBLOOD_TOOLS.
    good_tools = fix / "good_tools"
    write_exec(good_tools / "gdblood", "#!/bin/sh\nexit 0\n")
    write_exec(good_tools / "blood/bin/blood", f"#!/bin/sh\necho 'blood {wanted_blood} (#good)'\n")

    # Good tools in XDG_DATA_HOME/gdblood/tools (default install.sh layout).
    xdg_data = fix / "xdg_data"
    write_exec(xdg_data / "gdblood/tools/gdblood", "#!/bin/sh\nexit 0\n")
    write_exec(xdg_data / "gdblood/tools/blood/bin/blood", f"#!/bin/sh\necho 'blood {wanted_blood} (#xdg)'\n")

    # Simulated Windows %LOCALAPPDATA%\gdblood\tools (install.ps1 layout).
    win_local = fix / "win_localappdata"
    (win_local / "gdblood/tools/blood/bin").mkdir(parents=True)
    (win_local / "gdblood/tools/llvm-mingw/bin").mkdir(parents=True)
    (win_local / "gdblood/tools/gdblood.exe").write_text("MZ", encoding="utf-8")
    (win_local / "gdblood/tools/blood/bin/blood.exe").write_text("MZ", encoding="utf-8")
    (win_local / "gdblood/tools/blood/.gdblood-installed").write_text(f"blood-{wanted_blood}\n", encoding="utf-8")
    (win_local / "gdblood/tools/llvm-mingw/bin/clang.exe").write_text("MZ", encoding="utf-8")

    # Simulated macOS HOME with ~/Library/Caches/gdblood/tools.
    mac_home = fix / "mac_home"
    (mac_home / "Library/Caches/gdblood/tools/blood/bin").mkdir(parents=True)
    (mac_home / "Library/Caches/gdblood/tools/gdblood").write_text("#!/bin/sh\n", encoding="utf-8")
    (mac_home / "Library/Caches/gdblood/tools/blood/bin/blood").write_text("#!/bin/sh\n", encoding="utf-8")
    (mac_home / "Library/Caches/gdblood/tools/blood/.gdblood-installed").write_text(f"blood-{wanted_blood}\n", encoding="utf-8")

    fixtures_json = fix / "fixtures.json"
    fixtures_json.write_text(json.dumps({
        "wanted_blood": wanted_blood,
        "no_launcher_gdblood": str(no_launcher),
        "empty_tools": str(empty_tools),
        "fake_clang": str(fake_clang),
        "old_blood_tools": str(old_tools),
        "newer_blood_tools": str(newer_tools),
        "good_tools": str(good_tools),
        "xdg_data_home": str(xdg_data),
        "win_localappdata": str(win_local),
        "mac_home": str(mac_home),
    }), encoding="utf-8")

    proc = subprocess.run(
        [godot, "--headless", "--script", str(ROOT / "scripts/guided_setup_unit_test.gd"), "--", str(ROOT), str(fixtures_json)],
        capture_output=True,
        text=True,
        timeout=120,
    )
    combined = proc.stdout + proc.stderr
    print(combined, end="")
    if proc.returncode != 0 or "GUIDED_SETUP_UNIT_PASS:" not in combined:
        fail(f"guided_setup_unit_test.gd failed (exit {proc.returncode})", combined)


def run_part2_live_no_restart_build(work: pathlib.Path, godot: str) -> None:
    print("=== Part 2: Live Godot editor zero-restart install -> Check Again & Build -> Play ===")
    # Ensure compiled gdblood CLI exists.
    ver = subprocess.run([str(ROOT / "gdblood"), "--version"], capture_output=True, text=True, check=True)
    print(ver.stdout.strip())
    compiled_gdblood = ROOT / "pkg/gdblood_cli/.gdblood/gdblood"
    if not compiled_gdblood.is_file():
        fail(f"expected compiled gdblood binary at {compiled_gdblood}")

    blood_bin = os.environ.get("BLOOD") or shutil.which("blood")
    if not blood_bin or not pathlib.Path(blood_bin).is_file():
        remembered = ROOT / "pkg/gdblood_cli/.gdblood/blood_path"
        if remembered.is_file():
            blood_bin = remembered.read_text(encoding="utf-8").strip()
    if not blood_bin or not pathlib.Path(blood_bin).is_file():
        fail("could not find real Blood binary for live no-restart test")
    blood_real = str(pathlib.Path(blood_bin).resolve())

    game = work / "guided-game"
    if game.exists():
        shutil.rmtree(game)
    subprocess.run([str(ROOT / "gdblood"), "new", str(game)], check=True, capture_output=True, text=True)

    # Verify `gdblood new` installed setup_dialog.gd into addons/gdblood/.
    if not (game / "godot/addons/gdblood/setup_dialog.gd").is_file():
        fail("gdblood new did not install addons/gdblood/setup_dialog.gd")

    # Add a clear print marker in Blood code so we prove the freshly compiled library actually ran.
    main_blood = game / "guided_game/main.blood"
    main_src = main_blood.read_text(encoding="utf-8")
    main_blood.write_text(
        main_src.replace(
            'me.button().on_pressed(',
            'gdblood.print([.String("guided-live-ok")])\n    me.button().on_pressed(',
            1,
        ),
        encoding="utf-8",
    )

    # Remove bash launcher & any prebuilt bin/ so Godot starts with ZERO library and ZERO tools on PATH!
    (game / "gdblood/gdblood").unlink(missing_ok=True)
    shutil.rmtree(game / "godot/bin", ignore_errors=True)
    shutil.rmtree(game / "godot/.godot", ignore_errors=True)

    # Prepare an isolated XDG_DATA_HOME (initially EMPTY) and a staging folder holding the "installer payload".
    fake_home = work / "fake_home"
    fake_xdg = work / "fake_xdg"
    fake_cache = work / "fake_cache"
    for d in (fake_home, fake_xdg, fake_cache):
        if d.exists():
            shutil.rmtree(d)
        d.mkdir(parents=True)

    # Install play_test helper plugin extended with `install_fake_tools` (simulates completing the one-step installer while Godot stays open).
    pt_dir = game / "godot/addons/play_test"
    pt_dir.mkdir(parents=True, exist_ok=True)
    base_pt = (ROOT / "scripts/play_test_plugin.gd").read_text(encoding="utf-8")
    extra_case = '''\t\t"install_fake_tools":
\t\t\tvar tools_dir := OS.get_environment("XDG_DATA_HOME").path_join("gdblood/tools")
\t\t\tDirAccess.make_dir_recursive_absolute(tools_dir.path_join("blood/bin"))
\t\t\tDirAccess.copy_absolute(step[1], tools_dir.path_join("gdblood"))
\t\t\tOS.execute("/bin/chmod", ["+x", tools_dir.path_join("gdblood")])
\t\t\tOS.execute("/bin/ln", ["-sf", step[2], tools_dir.path_join("blood/bin/blood")])
\t\t\tprint("PLAY_TEST installed tools into ", tools_dir)
\t\t"check_open_scene":
\t\t\tvar opened := EditorInterface.get_edited_scene_root()
\t\t\tvar cls := opened.get_class() if opened != null else "<none>"
\t\t\tvar has_missing := false
\t\t\tif opened != null:
\t\t\t\tvar stack: Array[Node] = [opened]
\t\t\t\twhile not stack.is_empty():
\t\t\t\t\tvar cur: Node = stack.pop_back()
\t\t\t\t\tif cur.get_class() == "MissingNode":
\t\t\t\t\t\thas_missing = true
\t\t\t\t\tfor ch in cur.get_children():
\t\t\t\t\t\tstack.append(ch)
\t\t\tprint("PLAY_TEST open_scene: class=", cls, " missing=", has_missing)
\t\t"hot_reload_nil":
\t\t\tvar found_plugin: Node = null
\t\t\tfor node in get_tree().root.find_children("*", "", true, false):
\t\t\t\tvar scr = node.get_script()
\t\t\t\tif scr != null and str(scr.resource_path).ends_with("addons/gdblood/export_plugin.gd"):
\t\t\t\t\tfound_plugin = node
\t\t\t\t\tbreak
\t\t\tif found_plugin != null:
\t\t\t\tfound_plugin.set("_last_setup_context", null)
\t\t\t\tfound_plugin.set("_missing_blood_status", null)
\t\t\t\tfound_plugin.set("_unowned_library_path", null)
\t\t\t\tfound_plugin.set("_setup_from_play", null)
\t\t\t\tfound_plugin.set("_using_prebuilt", null)
\t\t\t\tfound_plugin.set("_probe_cancelled", null)
\t\t\t\tfound_plugin.set("_probe_done", null)
\t\t\t\tfound_plugin.set("_probe_result", null)
\t\t\t\tfound_plugin.set("_first_launch_started_msec", null)
\t\t\t\tfound_plugin._builder.set("discovered_env_cache", null)
\t\t\t\tfound_plugin._builder.set("_libraries", null)
\t\t\t\tprint("PLAY_TEST hot_reload_nil_armed=true")
\t\t\telse:
\t\t\t\tprint("PLAY_TEST hot_reload_nil_armed=false")
'''
    if '\t\t"change":' not in base_pt:
        fail("could not extend play_test_plugin.gd")
    (pt_dir / "plugin.gd").write_text(base_pt.replace('\t\t"change":', extra_case + '\t\t"change":', 1), encoding="utf-8")
    (pt_dir / "plugin.cfg").write_text(
        '[plugin]\nname="play_test"\ndescription=""\nauthor=""\nversion="1"\nscript="plugin.gd"\n',
        encoding="utf-8",
    )

    project_godot = game / "godot/project.godot"
    pg = project_godot.read_text(encoding="utf-8")
    pg = re.sub(
        r'^enabled=.*$',
        'enabled=PackedStringArray("res://addons/gdblood/plugin.cfg", "res://addons/play_test/plugin.cfg")',
        pg,
        flags=re.MULTILINE,
    )
    pg += '\n[editor]\n\nrun/main_run_args="--headless --quit-after 5"\n'
    project_godot.write_text(pg, encoding="utf-8")

    # Launch Godot editor with NO blood/gdblood on PATH, NO GDBLOOD_TOOLS, NO BLOOD, and EMPTY XDG_DATA_HOME.
    # Step 1: Play fails (no library, no tools) while main.tscn is open with a MissingNode placeholder.
    # Step 2: Check panel shows Open Setup Guide + Check Again & Build and NO "Play with prebuilt library".
    # Step 3: While Godot stays open (NO restart!), install gdblood + blood into XDG_DATA_HOME/gdblood/tools.
    # Step 4: Trigger `gdblood:check-and-build` -> discovers tools live, builds locally, loads GDExtension,
    #         AND reloads the open scene so MissingNode placeholders become real Blood nodes!
    # Step 5: Verify open scene has class=Main and missing=false, then press Play immediately!
    steps = "\n".join([
        "play",
        "choose gdblood:noop",
        "check_open_scene",
        f"install_fake_tools {compiled_gdblood} {blood_real}",
        "choose gdblood:check-and-build",
        "check_open_scene",
        "play",
        "hot_reload_nil",
        "play",
    ])
    env = os.environ.copy()
    env.pop("GDBLOOD_TOOLS", None)
    env.pop("BLOOD", None)
    env.pop("BLOOD_DB", None)
    env["HOME"] = str(fake_home)
    env["XDG_DATA_HOME"] = str(fake_xdg)
    env["XDG_CACHE_HOME"] = str(fake_cache)
    env["BLOOD_CACHE_DIR"] = str(work / "blood_cache")
    env["BLOOD_TOOLCHAIN"] = "local"
    env["BLOOD_JOBS"] = os.environ.get("BLOOD_JOBS", "2")
    # Restrict PATH to standard system bins (clang/binutils) plus any `godot-stage` shim if GODOT uses it,
    # so neither `blood` nor `gdblood` is anywhere on Godot's inherited PATH!
    shim_bin = work / "shim_bin"
    if shim_bin.exists():
        shutil.rmtree(shim_bin)
    shim_bin.mkdir(parents=True)
    for helper in ("godot-stage", "godot", "dotnet"):
        found = shutil.which(helper)
        if found:
            (shim_bin / helper).symlink_to(found)
            if helper == "dotnet" and not env.get("DOTNET_ROOT"):
                env["DOTNET_ROOT"] = str(pathlib.Path(found).resolve().parent)
    env["PATH"] = f"{shim_bin}:/usr/bin:/bin"
    env["PLAY_TEST"] = steps

    proc = subprocess.run(
        [godot, "--headless", "--path", str(game / "godot"), "--editor"],
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        timeout=300,
    )
    log = proc.stdout
    if proc.returncode != 0:
        fail(f"Godot editor exited with {proc.returncode}", log)

    plays_false = len(re.findall(r"^PLAY_TEST plays: false$", log, re.MULTILINE))
    plays_true = len(re.findall(r"^PLAY_TEST plays: true$", log, re.MULTILINE))
    if plays_false != 1 or plays_true != 2:
        fail(f"expected 1 failed Play then 2 successful Plays (normal + post hot-reload Nil) (got false={plays_false}, true={plays_true})", log)
    if "PLAY_TEST hot_reload_nil_armed=true" not in log:
        fail("failed to locate live export_plugin.gd instance for hot-reload Nil regression check", log)
    if "Cannot convert argument" in log or "SCRIPT ERROR" in log or log.count("An EditorPlugin build callback failed") > 1:
        fail("plugin hot-reload Nil regression triggered build callback error", log)
    if "Play with prebuilt library" in log:
        fail("must not show 'Play with prebuilt library' when no binary exists", log)
    if "Open Setup Guide" not in log or "Check Again & Build" not in log:
        fail("Blood panel missing 'Open Setup Guide' or 'Check Again & Build' links", log)
    if "Your code is built. Press Play." not in log:
        fail("Check Again & Build did not report 'Your code is built. Press Play.'", log)
    if "Open the project again" in log:
        fail("should NOT ask to reopen project after fresh local build loaded cleanly", log)
    if "guided-live-ok" not in log:
        fail("freshly built Blood library did not run on Play after Check Again & Build", log)
    if "PLAY_TEST open_scene: class=Main missing=false" not in log:
        fail("open scene was not reloaded into live Blood nodes after Check Again & Build", log)
    if "MissingNode" in (game / "godot/main.tscn").read_text(encoding="utf-8"):
        fail("main.tscn on disk was damaged with MissingNode after Check Again & Build", log)

    # Part 3: Fresh prebuilt library (just built above!) with WRONG Blood version (0.0.26) and no installed gdblood ->
    # Play MUST start immediately with ZERO modal interruption and show the quiet prebuilt info line in the Blood panel!
    print("=== Part 3: Matching prebuilt library + wrong Blood version (0.0.26) plays immediately ===")
    old_blood = work / "old_blood_026"
    write_exec(old_blood, "#!/bin/sh\necho 'blood 0.0.26 (#old)'\n")
    empty_xdg = work / "empty_xdg_part3"
    if empty_xdg.exists():
        shutil.rmtree(empty_xdg)
    empty_xdg.mkdir(parents=True)
    env_wrong = env.copy()
    env_wrong["XDG_DATA_HOME"] = str(empty_xdg)
    env_wrong["BLOOD"] = str(old_blood)
    env_wrong["PLAY_TEST"] = "play\nchoose gdblood:noop"
    proc_wrong = subprocess.run(
        [godot, "--headless", "--path", str(game / "godot"), "--editor"],
        env=env_wrong,
        capture_output=True,
        text=True,
        timeout=120,
    )
    log_wrong = proc_wrong.stdout + proc_wrong.stderr
    if proc_wrong.returncode != 0:
        fail(f"Godot editor failed in wrong-Blood matching-prebuilt test (exit {proc_wrong.returncode})", log_wrong)
    if len(re.findall(r"^PLAY_TEST plays: true$", log_wrong, re.MULTILINE)) != 1:
        fail("matching prebuilt library with wrong-version Blood did not start Play immediately", log_wrong)
    if "guided-live-ok" not in log_wrong:
        fail("prebuilt library did not execute in wrong-Blood matching-prebuilt test", log_wrong)
    if "Using prebuilt library" not in log_wrong or "Open Setup Guide" not in log_wrong:
        fail("Blood panel missing quiet prebuilt info + Open Setup Guide link", log_wrong)
    if "Open the project again" in log_wrong:
        fail("unexpected reopen banner with matching prebuilt library", log_wrong)

    # Part 4: Windows CRLF `.made-from` compatibility in `scripts/library_source.sh` + in-Godot
    # "Replace existing library and rebuild" recovery when an unrecognized library sits in `bin/`.
    print("=== Part 4: CRLF .made-from shell compatibility & in-Godot Replace & Rebuild ===")
    so_path = game / "godot/bin/libguided_game.debug.so"
    notes_path = pathlib.Path(str(so_path) + ".made-from")
    orig_notes = notes_path.read_bytes()
    crlf_notes = orig_notes.replace(b"\r\n", b"\n").replace(b"\n", b"\r\n")
    notes_path.write_bytes(crlf_notes)
    sh_own = subprocess.run(
        [str(ROOT / "scripts/library_source.sh"), "own", str(so_path)],
        capture_output=True,
        text=True,
    )
    if sh_own.returncode != 0:
        fail(f"library_source.sh own rejected CRLF .made-from (exit {sh_own.returncode})", sh_own.stdout + sh_own.stderr)
    sh_check = subprocess.run(
        [str(ROOT / "scripts/library_source.sh"), "check", str(game), str(so_path), "any"],
        capture_output=True,
        text=True,
        env={**os.environ, "BLOOD": blood_real},
    )
    if sh_check.returncode != 0:
        fail(f"library_source.sh check rejected CRLF .made-from (exit {sh_check.returncode})", sh_check.stdout + sh_check.stderr)

    # Tamper with the binary so `gdblood` refuses to overwrite it -> Godot shows "Replace existing library and rebuild".
    so_path.write_bytes(b"not-a-gdblood-binary")
    part4_tools = work / "part4_tools"
    if part4_tools.exists():
        shutil.rmtree(part4_tools)
    (part4_tools / "blood/bin").mkdir(parents=True)
    shutil.copy2(compiled_gdblood, part4_tools / "gdblood")
    (part4_tools / "gdblood").chmod(0o755)
    (part4_tools / "blood/bin/blood").symlink_to(blood_real)
    env_replace = env.copy()
    env_replace["GDBLOOD_TOOLS"] = str(part4_tools)
    env_replace["BLOOD"] = str(part4_tools / "blood/bin/blood")
    env_replace["PLAY_TEST"] = "\n".join([
        "play",
        "choose gdblood:replace-and-rebuild",
        "play",
    ])
    proc_replace = subprocess.run(
        [godot, "--headless", "--path", str(game / "godot"), "--editor"],
        env=env_replace,
        capture_output=True,
        text=True,
        timeout=300,
    )
    log_replace = proc_replace.stdout + proc_replace.stderr
    if proc_replace.returncode != 0:
        fail(f"Godot editor failed in Replace & Rebuild test (exit {proc_replace.returncode})", log_replace)
    if "Replace existing library and rebuild" not in log_replace:
        fail("Blood panel missing 'Replace existing library and rebuild' action on unrecognized library", log_replace)
    rep_false = len(re.findall(r"^PLAY_TEST plays: false$", log_replace, re.MULTILINE))
    rep_true = len(re.findall(r"^PLAY_TEST plays: true$", log_replace, re.MULTILINE))
    if rep_false != 1 or rep_true != 1:
        fail(f"expected 1 failed Play then 1 successful Play after Replace & Rebuild (got false={rep_false}, true={rep_true})", log_replace)
    if "guided-live-ok" not in log_replace:
        fail("rebuilt library did not execute after Replace & Rebuild", log_replace)

    print("ok: Guided local install, CRLF .made-from, and Replace & Rebuild verified")


def main() -> int:
    if len(sys.argv) < 3:
        sys.exit("Usage: python3 scripts/guided_setup_test.py WORK_DIR GODOT")
    work = pathlib.Path(sys.argv[1]).resolve()
    work.mkdir(parents=True, exist_ok=True)
    godot = shutil.which(sys.argv[2])
    if not godot:
        fail(f"cannot find godot binary: {sys.argv[2]}")
    godot = str(pathlib.Path(godot).resolve())
    wanted = read_wanted_blood()
    run_part1_unit_tests(work, godot, wanted)
    run_part2_live_no_restart_build(work, godot)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
