#!/usr/bin/env python3
"""Live Godot E2E test for Native Human-to-Agent Pins (`pin.json` v1):

  1. C runtime `GDExtensionMainLoopCallbacks.startup_func` auto-attaches
     `res://addons/gdblood/runtime/playtest_pins.gd` as `/root/_GdBloodPlaytestPins`
     with ZERO edits to `project.godot`, and always sets `Engine.get_meta("gdblood_build")`.
  2. Opening the overlay pauses the game, captures a clean frame after
     `RenderingServer.frame_post_draw`, supports Cancel (writes 0 files & unpauses),
     and on Submit writes clean `.png`, stroke-rasterized `.annotated.png` (differing from
     clean `.png`), `_play_save_state` `.save`, and atomically committed `<pin_id>.json` v1
     with zero `.json.tmp` leftovers.
  3. Feeding `<outbox>/<pin_id>.json` directly into `gdblood play pins --from-file <pin.json>
     tests/repro.play` produces a valid `.play` script + sibling `.save` that passes
     `gdblood play run --headless tests/repro.play`.
  4. `GDBLOOD_PINS=0` and `--headless` do NOT attach `_GdBloodPlaytestPins`.

Usage: python3 scripts/playtest_pins_test.py WORK_FOLDER [GODOT]
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORK = Path(sys.argv[1]).resolve()
GODOT = sys.argv[2] if len(sys.argv) > 2 else os.environ.get("GODOT", shutil.which("godot") or "")
GDBLOOD = ROOT / "gdblood"


def run_cmd(
    args: list[str],
    cwd: Path,
    env: dict[str, str] | None = None,
    check: bool = True,
    timeout: int = 180,
) -> subprocess.CompletedProcess[str]:
    merged = os.environ.copy()
    if env:
        for k, v in env.items():
            if v is None:
                merged.pop(k, None)
            else:
                merged[k] = v
    proc = subprocess.run(args, cwd=cwd, capture_output=True, text=True, env=merged, timeout=timeout)
    if check and proc.returncode != 0:
        raise AssertionError(
            f"Command failed ({proc.returncode}): {' '.join(args)}\n"
            f"--- stdout ---\n{proc.stdout}\n--- stderr ---\n{proc.stderr}"
        )
    return proc


def godot_graphical_cmd(godot: str, extra_args: list[str]) -> list[str]:
    base = [godot, "--rendering-method", "gl_compatibility", *extra_args]
    if sys.platform.startswith("linux") and os.environ.get("GDBLOOD_PLAY_DISPLAY") != "inherit":
        xvfb_run = shutil.which("xvfb-run")
        if xvfb_run:
            return [xvfb_run, "-a", "-s", "-screen 0 1280x720x24", *base]
    return base


MAIN_BLOOD = """namespace pins_game

@derive(gdblood.Class)
pub struct Main.State {
    pub node: gdblood.CenterContainer
    pub clicks: i64 = 0
    pub label: gdblood.Label
    pub button: gdblood.Button
}

/// @handler
pub fn Main.State.clicked(mut s: Main.State) { s.clicks += 1 }

pub fn Main.changed(_me: Main, s: Main.State) needs { gdblood.Godot } {
    s.label.set_text(click_text(s.clicks))
}

pub fn Main._ready(me: Main) needs { gdblood.Godot } {
    me.button().on_pressed(me, Main.CLICKED)
}

/// @save_state
pub fn Main.save_moment(me: Main, path: str) -> Result<str, str> needs { gdblood.Godot, std.sys.Fs } {
    let text = "${me.clicks()}\\n"
    std.sys.Fs.write(path, std.bytes.of_str(text)) catch {
        std.sys.IoError { .. } => return .Err("write failed")
    }
    .Ok("saved clicks=${me.clicks()}")
}

/// @load_save
pub fn Main.load_moment(me: Main, path: str) -> Result<str, str> needs { gdblood.Godot, std.sys.Fs } {
    let text = std.sys.Fs.read_text(path) catch {
        std.sys.IoError { .. } => return .Err("read failed")
        std.Malformed { .. } => return .Err("bad utf8")
    }
    let val = std.num.parse_i64(text.trim()) catch {
        _ => return .Err("bad int")
    }
    me.edit { mut s => s.clicks = val }
    .Ok("loaded clicks=$val")
}

pub fn click_text(clicks: i64) -> str {
    match clicks {
        0 => "No clicks yet"
        1 => "Clicked once"
        _ => "Clicked $clicks times"
    }
}
"""

E2E_DRIVER_GD = """extends Node

func _ready() -> void:
\tcall_deferred("_run")

func _run() -> void:
\tawait get_tree().process_frame
\tawait get_tree().process_frame

\tvar mode := OS.get_environment("PINS_E2E_MODE")
\tif mode == "expect_absent":
\t\tvar has_meta := Engine.has_meta("gdblood_playtest_pins_attached")
\t\tvar has_node := get_tree().root.has_node("_GdBloodPlaytestPins")
\t\tvar build_meta := str(Engine.get_meta("gdblood_build", ""))
\t\tif has_meta or has_node:
\t\t\tprinterr("PINS_E2E_FAIL: overlay unexpectedly attached (meta=%s node=%s)" % [str(has_meta), str(has_node)])
\t\t\tget_tree().quit(1)
\t\t\treturn
\t\tif build_meta != "debug":
\t\t\tprinterr("PINS_E2E_FAIL: expected gdblood_build=debug, got '%s'" % build_meta)
\t\t\tget_tree().quit(1)
\t\t\treturn
\t\tprint("PINS_E2E_ABSENT_OK")
\t\tget_tree().quit(0)
\t\treturn

\tif mode == "noop":
\t\treturn

\t# Default: capture mode.
\tvar build_meta := str(Engine.get_meta("gdblood_build", ""))
\tif build_meta != "debug":
\t\tprinterr("PINS_E2E_FAIL: expected gdblood_build=debug, got '%s'" % build_meta)
\t\tget_tree().quit(1)
\t\treturn
\tif not Engine.has_meta("gdblood_playtest_pins_attached"):
\t\tprinterr("PINS_E2E_FAIL: missing Engine meta gdblood_playtest_pins_attached")
\t\tget_tree().quit(1)
\t\treturn
\tvar overlay := get_tree().root.get_node_or_null("_GdBloodPlaytestPins")
\tif overlay == null:
\t\tprinterr("PINS_E2E_FAIL: missing /root/_GdBloodPlaytestPins node")
\t\tget_tree().quit(1)
\t\treturn

\t# Click the button so Blood state + Label text are non-default.
\tvar btn: Button = get_node("Main/Box/Button")
\tbtn.pressed.emit()
\tawait get_tree().process_frame
\tawait get_tree().process_frame

\tvar rect: Rect2 = btn.get_global_transform_with_canvas() * Rect2(Vector2.ZERO, btn.size)
\tvar center := rect.position + rect.size * 0.5

\t# 1. Open and Cancel must pause, then resume cleanly without writing any files.
\tawait overlay.open_overlay(center)
\tif not overlay.is_overlay_open() or not get_tree().paused:
\t\tprinterr("PINS_E2E_FAIL: overlay did not open and pause game")
\t\tget_tree().quit(1)
\t\treturn
\toverlay.cancel_overlay()
\tif overlay.is_overlay_open() or get_tree().paused:
\t\tprinterr("PINS_E2E_FAIL: cancel_overlay did not close and resume game")
\t\tget_tree().quit(1)
\t\treturn

\t# 2. Open, draw a real mouse pen stroke (press -> motion -> release) and verify
\t# the note LineEdit IMMEDIATELY regains keyboard focus after drawing (plus Ctrl+Z stroke undo when empty).
\t# Note: E2EDriver has a full-screen MOUSE_FILTER_IGNORE PostFxOverlay ColorRect in a deeper CanvasLayer;
\t# hit-testing MUST skip it and still pick Main/Box/Button!
\tawait overlay.open_overlay(center)
\tvar press := InputEventMouseButton.new()
\tpress.button_index = MOUSE_BUTTON_LEFT
\tpress.pressed = true
\tpress.position = Vector2(40.0, 40.0)
\tInput.parse_input_event(press)
\tvar move := InputEventMouseMotion.new()
\tmove.position = Vector2(120.0, 80.0)
\tInput.parse_input_event(move)
\tvar rel := InputEventMouseButton.new()
\trel.button_index = MOUSE_BUTTON_LEFT
\trel.pressed = false
\trel.position = Vector2(140.0, 90.0)
\tInput.parse_input_event(rel)
\tawait get_tree().process_frame
\tvar note_edit: LineEdit = overlay._note_edit
\tif note_edit == null or not note_edit.has_focus():
\t\tprinterr("PINS_E2E_FAIL: note LineEdit lost focus after mouse pen stroke")
\t\tget_tree().quit(1)
\t\treturn
\tif overlay._strokes.size() != 1:
\t\tprinterr("PINS_E2E_FAIL: expected 1 mouse stroke, got %d" % overlay._strokes.size())
\t\tget_tree().quit(1)
\t\treturn
\t# Ctrl+Z while note is empty must undo the stroke and keep focus on note_edit.
\tvar undo_ev := InputEventKey.new()
\tundo_ev.keycode = KEY_Z
\tundo_ev.ctrl_pressed = true
\tundo_ev.pressed = true
\tInput.parse_input_event(undo_ev)
\tawait get_tree().process_frame
\tif overlay._strokes.size() != 0 or not note_edit.has_focus():
\t\tprinterr("PINS_E2E_FAIL: Ctrl+Z did not undo stroke or lost note focus (strokes=%d focus=%s)" % [overlay._strokes.size(), str(note_edit.has_focus())])
\t\tget_tree().quit(1)
\t\treturn
\t# Real typing immediately after a stroke must reach _note_edit without clicking it.
\tInput.parse_input_event(press)
\tInput.parse_input_event(move)
\tInput.parse_input_event(rel)
\tawait get_tree().process_frame
\tvar key_ev := InputEventKey.new()
\tkey_ev.keycode = KEY_A
\tkey_ev.unicode = 65
\tkey_ev.pressed = true
\tInput.parse_input_event(key_ev)
\tawait get_tree().process_frame
\tif note_edit.text != "A":
\t\tprinterr("PINS_E2E_FAIL: typing after pen stroke did not reach note_edit (got '%s')" % note_edit.text)
\t\tget_tree().quit(1)
\t\treturn
\tnote_edit.text = ""
\toverlay.add_stroke("arrow", [[100.0, 120.0], [220.0, 160.0]])
\toverlay.add_stroke("box", [[60.0, 80.0], [240.0, 200.0]])
\tvar saved: Dictionary = await overlay.submit_pin("Button misaligned on click")
\tif saved.has("error"):
\t\tprinterr("PINS_E2E_FAIL: submit_pin error: %s" % str(saved["error"]))
\t\tget_tree().quit(1)
\t\treturn
\tif overlay.is_overlay_open() or get_tree().paused:
\t\tprinterr("PINS_E2E_FAIL: submit_pin did not close overlay and resume game")
\t\tget_tree().quit(1)
\t\treturn
\tif mode == "no_inspect":
\t\tvar toast_text := str(overlay._toast_label.text) if overlay._toast_label != null else ""
\t\tif not toast_text.contains("GDBLOOD_INSPECT=1"):
\t\t\tprinterr("PINS_E2E_FAIL: expected GDBLOOD_INSPECT=1 hint in toast, got '%s'" % toast_text)
\t\t\tget_tree().quit(1)
\t\t\treturn
\t\tprint("PINS_E2E_NO_INSPECT_OK:" + str(saved.get("id", "")))
\t\tget_tree().quit(0)
\t\treturn

\t# 3. Captured-mouse 3D target picking: add a 3D Camera + Wall + center crosshair Label under MOUSE_MODE_CAPTURED;
\t# open_overlay() with default pos must snap to center and prefer 3D world_hit collider over crosshair/ColorRect!
\tvar cam := Camera3D.new()
\tcam.name = "TestCam3D"
\tcam.position = Vector3(0.0, 0.0, 5.0)
\tadd_child(cam)
\tcam.make_current()
\tvar wall := StaticBody3D.new()
\twall.name = "WorldWall"
\tvar shape := CollisionShape3D.new()
\tvar box := BoxShape3D.new()
\tbox.size = Vector3(6.0, 6.0, 1.0)
\tshape.shape = box
\twall.add_child(shape)
\tadd_child(wall)
\tvar crosshair := Label.new()
\tcrosshair.name = "Crosshair"
\tcrosshair.text = "+"
\tcrosshair.mouse_filter = Control.MOUSE_FILTER_IGNORE
\tcrosshair.set_anchors_preset(Control.PRESET_CENTER)
\tadd_child(crosshair)
\tawait get_tree().physics_frame
\tawait get_tree().physics_frame
\tawait get_tree().process_frame
\tInput.mouse_mode = Input.MOUSE_MODE_CAPTURED
\tawait overlay.open_overlay()
\tvar saved3d: Dictionary = await overlay.submit_pin("Wall seam gap")
\tInput.mouse_mode = Input.MOUSE_MODE_VISIBLE
\tif saved3d.has("error"):
\t\tprinterr("PINS_E2E_FAIL: 3D submit_pin error: %s" % str(saved3d["error"]))
\t\tget_tree().quit(1)
\t\treturn

\tprint("PINS_E2E_CAPTURE_OK:" + str(saved.get("id", "")) + "," + str(saved3d.get("id", "")))
\tget_tree().quit(0)
"""

E2E_DRIVER_TSCN = """[gd_scene format=3]

[ext_resource type="PackedScene" path="res://main.tscn" id="1"]
[ext_resource type="Script" path="res://e2e_driver.gd" id="2"]

[node name="E2EDriver" type="Control"]
layout_mode = 3
anchors_preset = 15
anchor_right = 1.0
anchor_bottom = 1.0
script = ExtResource("2")

[node name="Main" parent="." instance=ExtResource("1")]
layout_mode = 1

[node name="PostFxLayer" type="CanvasLayer" parent="."]
layer = 10

[node name="PostFxWrapper" type="Control" parent="PostFxLayer"]
layout_mode = 3
anchors_preset = 15
anchor_right = 1.0
anchor_bottom = 1.0
mouse_filter = 2

[node name="VignetteRect" type="ColorRect" parent="PostFxLayer/PostFxWrapper"]
layout_mode = 1
anchors_preset = 15
anchor_right = 1.0
anchor_bottom = 1.0
mouse_filter = 2
color = Color(0, 0, 0, 0.05)
"""


def main() -> int:
    if not GODOT:
        print("Skipped: playtest pins E2E test (no GODOT)")
        return 0
    has_screen = (
        not sys.platform.startswith("linux")
        or os.environ.get("GDBLOOD_PLAY_DISPLAY") == "inherit"
        or shutil.which("xvfb-run") is not None
    )
    if not has_screen:
        print("Skipped: playtest pins E2E test (no xvfb-run / display)")
        return 0

    game_dir = WORK / "pins_game"
    if game_dir.exists():
        shutil.rmtree(game_dir)
    run_cmd([str(GDBLOOD), "new", str(game_dir)], cwd=ROOT)

    # Confirm runtime overlay was installed by `gdblood new` with zero `project.godot` autoload edits.
    overlay_path = game_dir / "godot/addons/gdblood/runtime/playtest_pins.gd"
    assert overlay_path.is_file(), f"missing {overlay_path}"
    proj_text = (game_dir / "godot/project.godot").read_text()
    assert "playtest_pins.gd" not in proj_text, "project.godot should not need autoload edits for playtest pins"

    # Add @save_state / @load_save to Main and build debug library.
    (game_dir / "pins_game/main.blood").write_text(MAIN_BLOOD)
    (game_dir / "godot/e2e_driver.gd").write_text(E2E_DRIVER_GD)
    (game_dir / "godot/e2e_driver.tscn").write_text(E2E_DRIVER_TSCN)
    run_cmd([str(GDBLOOD), "build"], cwd=game_dir)
    run_cmd([GODOT, "--headless", "--import", "--path", str(game_dir / "godot")], cwd=game_dir)

    # 1. Live graphical run: C startup_func auto-attaches overlay, captures clean + annotated PNG + .save + pin.json v1.
    outbox = WORK / "pin_outbox"
    if outbox.exists():
        shutil.rmtree(outbox)
    outbox.mkdir(parents=True)

    capture_env = {
        "GDBLOOD_PIN_OUTBOX": str(outbox),
        "GDBLOOD_INSPECT": "1",
        "GDBLOOD_PIN_GAME": "pins_demo",
        "GDBLOOD_PIN_CHANNEL": "playtest",
        "GDBLOOD_PIN_BUILD_ID": "bld_e2e_01",
        "GDBLOOD_PIN_VERSION": "0.8.4",
        "GDBLOOD_PIN_COMMIT": "deadbeef",
        "PINS_E2E_MODE": "capture",
        "GDBLOOD_SAY_BUILD": None,
        "GDBLOOD_PINS": None,
        "GDBLOOD_PLAY_SOCKET": None,
        "GDBLOOD_CHECK_REPORT": None,
    }
    cap_proc = run_cmd(
        godot_graphical_cmd(GODOT, ["--path", str(game_dir / "godot"), "res://e2e_driver.tscn"]),
        cwd=game_dir,
        env=capture_env,
    )
    combined = cap_proc.stdout + "\n" + cap_proc.stderr
    assert "PINS_E2E_CAPTURE_OK:" in combined, f"missing capture marker:\n{combined}"
    assert "SCRIPT ERROR:" not in combined, f"unexpected SCRIPT ERROR:\n{combined}"
    assert "ObjectDB instances leaked" not in combined, f"leaked Godot objects:\n{combined}"

    # Verify atomic outbox contents (2 pin.json files, zero .tmp leftovers).
    tmp_files = list(outbox.glob("*.tmp"))
    assert not tmp_files, f"leftover temp files in outbox: {tmp_files}"
    pin_files = sorted(outbox.glob("pin_*.json"))
    assert len(pin_files) == 2, f"expected 2 pin JSON files, found {pin_files}"
    pins_by_note = {}
    for pf in pin_files:
        data = json.loads(pf.read_text())
        pins_by_note[data["note"]] = (pf, data)
    assert "Button misaligned on click" in pins_by_note and "Wall seam gap" in pins_by_note, pins_by_note.keys()
    pin_json_path, pin = pins_by_note["Button misaligned on click"]
    _pin3d_path, pin3d = pins_by_note["Wall seam gap"]

    assert pin["schema_version"] == 1, pin
    assert pin["source"] == "playtest", pin
    assert pin["id"].startswith("pin_"), pin
    assert pin["note"] == "Button misaligned on click", pin
    assert pin["node_type"] == "Button", pin
    assert pin["node_text"] == "Click me", pin
    assert pin["node_visible"] is True, pin
    assert isinstance(pin["viewport_size"], list) and len(pin["viewport_size"]) == 2 and pin["viewport_size"][0] > 0, pin
    assert len(pin["strokes"]) == 3, pin
    assert pin["build"]["gdblood_build"] == "debug", pin
    assert pin["build"]["game"] == "pins_demo", pin
    assert pin["build"]["channel"] == "playtest", pin
    assert pin["build"]["build_id"] == "bld_e2e_01", pin
    assert pin["build"]["version"] == "0.8.4", pin
    assert pin["build"]["git_commit"] == "deadbeef", pin
    assert pin["renderer"]["method"], pin

    # Captured-mouse 3D pin must prefer StaticBody3D WorldWall over crosshair / full-screen ColorRect!
    assert pin3d["node_type"] == "StaticBody3D", pin3d
    assert pin3d["node_path"].endswith("WorldWall"), pin3d
    assert isinstance(pin3d.get("world_hit"), dict) and pin3d["world_hit"]["node_path"].endswith("WorldWall"), pin3d
    assert abs(pin3d["screen_pos"]["x"] - pin3d["viewport_size"][0] * 0.5) <= 1.0, pin3d
    assert abs(pin3d["screen_pos"]["y"] - pin3d["viewport_size"][1] * 0.5) <= 1.0, pin3d

    # Bare relative filenames only.
    shot_name = pin["shot_path"]
    ann_name = pin["annotated_shot_path"]
    save_name = pin["save_path"]
    for field, val in [("shot_path", shot_name), ("annotated_shot_path", ann_name), ("save_path", save_name)]:
        assert val and "/" not in val and "\\" not in val and not val.startswith("."), f"{field} must be bare filename: {val}"

    clean_bytes = (outbox / shot_name).read_bytes()
    ann_bytes = (outbox / ann_name).read_bytes()
    assert clean_bytes.startswith(b"\x89PNG"), "clean screenshot invalid PNG"
    assert ann_bytes.startswith(b"\x89PNG"), "annotated screenshot invalid PNG"
    assert clean_bytes != ann_bytes, "annotated screenshot must differ from clean screenshot after stroke rasterization"
    assert (outbox / save_name).read_text().strip() == "1", f"unexpected save contents: {(outbox / save_name).read_text()!r}"

    # Verify Blood state snapshot captured clicks == 1.
    found_clicks = any(
        isinstance(fields, dict) and fields.get("clicks") == 1
        for fields in pin.get("state_snapshot", {}).values()
    )
    assert found_clicks, f"expected clicks=1 in state_snapshot: {pin.get('state_snapshot')}"

    # 2. Convert outbox pin.json -> tests/repro.play and execute with `gdblood play run --headless`!
    repro_play = game_dir / "tests/repro.play"
    run_cmd(
        [str(GDBLOOD), "play", "pins", "--from-file", str(pin_json_path), str(repro_play)],
        cwd=game_dir,
    )
    repro_text = repro_play.read_text()
    assert "--save repro.save" in repro_text, repro_text
    assert (game_dir / "tests/repro.save").read_text().strip() == "1"
    run_cmd(
        [str(GDBLOOD), "play", "run", "--headless", str(repro_play)],
        cwd=game_dir,
        env={"GODOT": GODOT, "PINS_E2E_MODE": "noop"},
    )

    # 3. Verify `GDBLOOD_PINS=0` disables auto-attachment in a graphical run.
    no_pins_env = {
        **capture_env,
        "GDBLOOD_PINS": "0",
        "PINS_E2E_MODE": "expect_absent",
    }
    np_proc = run_cmd(
        godot_graphical_cmd(GODOT, ["--path", str(game_dir / "godot"), "res://e2e_driver.tscn"]),
        cwd=game_dir,
        env=no_pins_env,
    )
    assert "PINS_E2E_ABSENT_OK" in (np_proc.stdout + np_proc.stderr), np_proc.stdout + np_proc.stderr

    # 4. Verify `--headless` does NOT attach `_GdBloodPlaytestPins` (zero GDScript compile cost).
    hl_env = {
        **capture_env,
        "GDBLOOD_PINS": None,
        "PINS_E2E_MODE": "expect_absent",
    }
    hl_proc = run_cmd(
        [GODOT, "--headless", "--path", str(game_dir / "godot"), "res://e2e_driver.tscn"],
        cwd=game_dir,
        env=hl_env,
    )
    assert "PINS_E2E_ABSENT_OK" in (hl_proc.stdout + hl_proc.stderr), hl_proc.stdout + hl_proc.stderr

    # 5. Verify plain debug run WITHOUT GDBLOOD_INSPECT=1 explains missing @save_state in pin.json + toast.
    no_inspect_outbox = WORK / "pin_outbox_no_inspect"
    if no_inspect_outbox.exists():
        shutil.rmtree(no_inspect_outbox)
    no_inspect_outbox.mkdir(parents=True)
    ni_env = {
        **capture_env,
        "GDBLOOD_PIN_OUTBOX": str(no_inspect_outbox),
        "GDBLOOD_INSPECT": None,
        "PINS_E2E_MODE": "no_inspect",
    }
    ni_proc = run_cmd(
        godot_graphical_cmd(GODOT, ["--path", str(game_dir / "godot"), "res://e2e_driver.tscn"]),
        cwd=game_dir,
        env=ni_env,
    )
    assert "PINS_E2E_NO_INSPECT_OK:" in (ni_proc.stdout + ni_proc.stderr), ni_proc.stdout + ni_proc.stderr
    ni_pins = sorted(no_inspect_outbox.glob("pin_*.json"))
    assert len(ni_pins) == 1, ni_pins
    ni_data = json.loads(ni_pins[0].read_text())
    assert not ni_data.get("save_path"), ni_data
    assert "GDBLOOD_INSPECT=1" in ni_data.get("save_state_note", ""), ni_data

    print("ok: playtest pins live E2E test passed (auto-attach, post-stroke focus + Ctrl+Z, clean+annotated PNG, @save_state, no-inspect hint, pin.json v1, --from-file -> play run, GDBLOOD_PINS=0 & headless guards)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
