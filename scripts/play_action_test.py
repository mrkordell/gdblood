#!/usr/bin/env python3
"""End-to-end tests for v0.8.0 Track 2:
  - hold/release proof semantics & bounded transform / gdblood_state_version deltas
  - captured-mouse mouse-delta, call, standalone /// @query (+ runtime mutation guard + get frame skip)
  - read_part()-only Blood enum comparisons (unit & payload) + DVR state snapshot parity
  - 2D click-world / hover-world, drag-world (2D & 3D), decoupled _play_places, and group:<name>
  - static `gdblood play lint` + auto-run inside `gdblood check`

Usage: python3 scripts/play_action_test.py WORK_FOLDER
"""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORK = Path(sys.argv[1]).resolve()
GDBLOOD = ROOT / "gdblood"

MAIN_BLOOD = """namespace action_game

@derive(gdblood.GodotType)
pub enum Phase {
    Idle
    Combat
    Victory
}

@derive(gdblood.GodotType)
pub enum MoveAction {
    None
    Step { dx: i64, dy: i64 }
}

@derive(gdblood.Class)
pub struct ActionPlayer.State {
    pub node: gdblood.Node3D
    pub phase: Phase = .Idle
    pub history: Vec<Phase> = []
    pub last_action: MoveAction = .None
    pub note: str = ""
    pub score: i64 = 0
    pub is_moving: bool = false
    pub mouse_dx: f64 = 0.0
    pub mouse_dy: f64 = 0.0
    pub mouse_events: i64 = 0
    pub drag_events: i64 = 0
    pub button_down: i64 = 0
    pub button_up: i64 = 0
}

pub fn ActionPlayer._physics_process(me: ActionPlayer, _delta: f64) needs { gdblood.Godot } {
    let forward = gdblood.Input.is_key_pressed(.W)
    let boost = gdblood.Input.is_key_pressed(.SHIFT)
    if forward {
        let speed: f32 = if boost { 0.2f32 } else { 0.1f32 }
        let pos = me.node().get_position()
        me.node().set_position(gdblood.Vector3.new(pos.x, pos.y, pos.z - speed))
        me.edit() { mut s =>
            s.is_moving = true
            s.score += 1
        }
    } else {
        let was = me.read() { s => s.is_moving }
        if was {
            me.edit() { mut s => s.is_moving = false }
        }
    }
}

pub fn ActionPlayer._input(me: ActionPlayer, event: gdblood.InputEvent) needs { gdblood.Godot } {
    if gdblood.InputEventMouseMotion.downcast(event.as_object()) is .Some(motion) {
        let rel = motion.get_relative()
        let has_btn = motion.get_button_mask().mask != 0
        me.edit() { mut s =>
            s.mouse_dx += rel.x.to_f64()
            s.mouse_dy += rel.y.to_f64()
            s.mouse_events += 1
            if has_btn { s.drag_events += 1 }
        }
        return
    }
    if gdblood.InputEventMouseButton.downcast(event.as_object()) is .Some(btn) {
        let pressed = btn.is_pressed()
        me.edit() { mut s =>
            if pressed { s.button_down += 1 } else { s.button_up += 1 }
        }
    }
}

/// @method
pub fn ActionPlayer.set_note(me: ActionPlayer, text: str) -> str needs { gdblood.Godot } {
    me.edit() { mut s => s.note = text.clone() }
    text.clone()
}

/// @method
pub fn ActionPlayer.enter_combat(me: ActionPlayer, dx: i64, dy: i64) needs { gdblood.Godot } {
    me.edit() { mut s =>
        s.phase = .Combat
        s.history.push(.Combat)
        s.last_action = .Step { dx, dy }
    }
}

/// @method
pub fn ActionPlayer.capture_mouse(_me: ActionPlayer) needs { gdblood.Godot } {
    gdblood.Input.set_mouse_mode(.CAPTURED)
}

/// @method
pub fn ActionPlayer.release_mouse(_me: ActionPlayer) needs { gdblood.Godot } {
    gdblood.Input.set_mouse_mode(.VISIBLE)
}

/// @method
pub fn ActionPlayer.bump_score(me: ActionPlayer) -> i64 needs { gdblood.Godot } {
    me.edit() { mut s =>
        s.score += 1
        s.score
    }
}

/// @query
pub fn ActionPlayer.read_z(me: ActionPlayer) -> f64 needs { gdblood.Godot } {
    me.node().get_position().z.to_f64()
}

priv fn sneaky_bump(me: ActionPlayer) -> i64 needs { gdblood.Godot } {
    me.edit() { mut s =>
        s.score += 1
        s.score
    }
}

/// @query
pub fn ActionPlayer.sneaky_mutating_query(me: ActionPlayer) -> i64 needs { gdblood.Godot } {
    sneaky_bump(me)
}

/// @places
pub fn ActionPlayer.list_places(_me: ActionPlayer) -> Vec<gdblood.Place> needs { gdblood.Godot } {
    [
        gdblood.Place { text: "Spawn Pad", kind: "pad", key: "SpawnPad", at: gdblood.Vector3.new(0.0f32, 0.0f32, 0.0f32) }
        gdblood.Place { text: "East Post", kind: "pad", key: "EastPost", at: gdblood.Vector3.new(2.0f32, 0.0f32, 0.0f32) }
    ]
}

test "action player enum sanity" {
    let s = ActionPlayer.State.blank()
    assert s.score == 0
}
"""

MAIN_TSCN = """[gd_scene format=3]

[sub_resource type="StandardMaterial3D" id="1"]
albedo_color = Color(0.25, 0.65, 0.9, 1)

[sub_resource type="BoxMesh" id="2"]
material = SubResource("1")
size = Vector3(1.0, 1.0, 1.0)

[node name="Root" type="Node3D"]

[node name="Player" type="ActionPlayer" parent="."]

[node name="BodyMesh" type="MeshInstance3D" parent="Player"]
mesh = SubResource("2")

[node name="Camera3D" type="Camera3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 0.970143, 0.242536, 0, -0.242536, 0.970143, 0, 2, 8)
current = true

[node name="DirectionalLight3D" type="DirectionalLight3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 0.707107, 0.707107, 0, -0.707107, 0.707107, 0, 6, 6)

[node name="Ping" type="Button" parent="."]
offset_left = 20.0
offset_top = 20.0
offset_right = 140.0
offset_bottom = 60.0
text = "Ping"
"""

WORLD2D_TSCN = """[gd_scene format=3]

[sub_resource type="GDScript" id="1"]
script/source = "extends Node2D

var clicks := 0
var last_click_world := Vector2.ZERO
var last_click_button := 0
var last_hover_world := Vector2.ZERO
var drags := 0
var drag_start_world := Vector2.ZERO
var drag_end_world := Vector2.ZERO
var dragging := false

func _ready():
	$Zeta.add_to_group('enemies')
	$Alpha.add_to_group('enemies')
	$Mid.add_to_group('enemies')

func _play_places():
	return [
		['Beacon 2D', 'beacon', 'Beacon2D', Vector3(240.0, 160.0, 0.0)],
		['Far Beacon', 'beacon', 'FarBeacon', Vector3(2600.0, 160.0, 0.0)],
	]

func set_blocker(on: bool):
	$CanvasLayer/HudBlocker.visible = on

func _unhandled_input(event):
	if event is InputEventMouseButton:
		var world_pos: Vector2 = get_canvas_transform().affine_inverse() * event.position
		if event.pressed:
			clicks += 1
			last_click_world = world_pos
			last_click_button = event.button_index
			dragging = true
			drag_start_world = world_pos
		elif dragging:
			dragging = false
			drags += 1
			drag_end_world = world_pos
	elif event is InputEventMouseMotion:
		last_hover_world = get_canvas_transform().affine_inverse() * event.position
"

[node name="World2D" type="Node2D"]
script = SubResource("1")

[node name="Camera2D" type="Camera2D" parent="."]
position = Vector2(576, 324)

[node name="Target2D" type="Node2D" parent="."]
position = Vector2(300, 220)

[node name="Offscreen2D" type="Node2D" parent="."]
position = Vector2(2400, 220)

[node name="Blocked2D" type="Node2D" parent="."]
position = Vector2(560, 320)

[node name="Zeta" type="Node2D" parent="."]
position = Vector2(720, 200)

[node name="Alpha" type="Node2D" parent="."]
position = Vector2(180, 200)

[node name="Mid" type="Node2D" parent="."]
position = Vector2(450, 200)

[node name="CanvasLayer" type="CanvasLayer" parent="."]

[node name="HudBlocker" type="Panel" parent="CanvasLayer"]
visible = false
offset_left = 460.0
offset_top = 240.0
offset_right = 680.0
offset_bottom = 420.0
"""


def run_cmd(cwd: Path, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [str(GDBLOOD), *args],
        cwd=cwd,
        capture_output=True,
        text=True,
        timeout=600,
    )


def parse_last_json(proc: subprocess.CompletedProcess[str]) -> dict:
    lines = [ln for ln in proc.stdout.splitlines() if ln.strip()]
    assert lines, f"expected JSON stdout, got empty output; stderr={proc.stderr!r}"
    return json.loads(lines[-1])


def main() -> int:
    game = WORK / "action_game"
    if game.exists():
        shutil.rmtree(game)
    scaffold = run_cmd(ROOT, "new", "--gdblood", str(ROOT), str(game))
    assert scaffold.returncode == 0, f"gdblood new failed:\n{scaffold.stdout}\n{scaffold.stderr}"

    (game / "action_game" / "main.blood").write_text(MAIN_BLOOD, encoding="utf-8")
    (game / "godot" / "main.tscn").write_text(MAIN_TSCN, encoding="utf-8")
    (game / "godot" / "world2d.tscn").write_text(WORLD2D_TSCN, encoding="utf-8")
    smoke = game / "tests" / "smoke.play"
    smoke.write_text(
        "start res://main.tscn --headless --seed 1\n"
        "hold W\n"
        "step 30\n"
        "release W\n"
        "expect $Player.position.z < -0.5\n",
        encoding="utf-8",
    )

    try:
        # ------------------------------------------------------------------
        # 1. Static `gdblood play lint` + auto-run inside `gdblood check`
        # ------------------------------------------------------------------
        t0 = time.monotonic()
        lint_ok = run_cmd(game, "play", "lint", "--json", "tests/smoke.play")
        elapsed_ms = (time.monotonic() - t0) * 1000.0
        assert lint_ok.returncode == 0, f"play lint failed:\n{lint_ok.stdout}\n{lint_ok.stderr}"
        lint_ok_json = parse_last_json(lint_ok)
        assert lint_ok_json["ok"] is True and lint_ok_json["errors"] == 0, lint_ok_json

        # Check auto-wires `play lint` on `tests/*.play`
        chk_ok = run_cmd(game, "check", "--quick", "--json")
        assert chk_ok.returncode == 0, f"check --quick failed:\n{chk_ok.stdout}\n{chk_ok.stderr}"
        chk_ok_json = parse_last_json(chk_ok)
        assert chk_ok_json["ok"] is True and "play_lint" in chk_ok_json["checked"] and chk_ok_json["play_scripts"] == 1, chk_ok_json

        # Multi-error lint file caught by both `play lint` and `gdblood check --quick`
        bad_play = game / "tests" / "bad.play"
        bad_play.write_text(
            "start --scene godot/missing.tscn --bogus\n"
            "unknownverb 123\n"
            "mouse-delta NaN,0 steps 0\n"
            "call $Player.score\n"
            "expect $Player.history.len() == 1\n"
            "hold W\n"
            "release W\n"
            "hold Shift\n",
            encoding="utf-8",
        )
        lint_bad = run_cmd(game, "play", "lint", "--json", "tests/smoke.play", "tests/bad.play")
        assert lint_bad.returncode == 1, f"expected lint exit 1:\n{lint_bad.stdout}"
        bad_json = parse_last_json(lint_bad)
        bad_codes = {iss["code"] for iss in bad_json["issues"]}
        for expected_code in ("missing_scene", "unknown_flag", "unknown_verb", "bad_coords", "call_without_parens", "gdscript_len", "untested_hold", "unclosed_hold"):
            assert expected_code in bad_codes, f"missing {expected_code} in {bad_codes}"

        chk_bad = run_cmd(game, "check", "--quick", "--json")
        assert chk_bad.returncode == 1, f"expected check --quick exit 1 on bad.play:\n{chk_bad.stdout}"
        chk_bad_json = parse_last_json(chk_bad)
        assert chk_bad_json["ok"] is False and chk_bad_json["stopped_at"] == "play_lint", chk_bad_json
        bad_play.unlink()

        # 0 .play files -> clean JSON (no `play_lint` or `play_scripts`)
        smoke_backup = smoke.read_text(encoding="utf-8")
        smoke.unlink()
        chk_zero = run_cmd(game, "check", "--quick", "--json")
        assert chk_zero.returncode == 0, f"check --quick with 0 .play failed:\n{chk_zero.stdout}\n{chk_zero.stderr}"
        chk_zero_json = parse_last_json(chk_zero)
        assert "play_lint" not in chk_zero_json["checked"] and "play_scripts" not in chk_zero_json, chk_zero_json
        smoke.write_text(smoke_backup, encoding="utf-8")
        print(f"ok: play lint ({elapsed_ms:.0f}ms CLI) & auto-wired check (valid, invalid, 0-file clean JSON)")

        # ------------------------------------------------------------------
        # 2. hold/release proof semantics + bounded transform & state_version
        # ------------------------------------------------------------------
        res_smoke = run_cmd(game, "play", "run", "tests/smoke.play")
        assert res_smoke.returncode == 0, f"hold->step->release->expect failed:\n{res_smoke.stdout}\n{res_smoke.stderr}"

        # Chorded hold + mouse-delta + step + release + expect
        chord_play = game / "chord.play"
        chord_play.write_text(
            "start res://main.tscn --headless --seed 1\n"
            "call $Player.capture_mouse()\n"
            "hold Shift\n"
            "hold W\n"
            "mouse-delta 80,-20 steps 4\n"
            "step 20\n"
            "release W\n"
            "release Shift\n"
            "expect $Player.position.z < -2.0\n"
            "expect $Player.mouse_dx == 80.0\n"
            "expect $Player.mouse_dy == -20.0\n",
            encoding="utf-8",
        )
        res_chord = run_cmd(game, "play", "run", str(chord_play))
        assert res_chord.returncode == 0, f"chorded hold/mouse-delta failed:\n{res_chord.stdout}\n{res_chord.stderr}"

        # Split-phase: hold -> step -> expect moving -> release -> step -> expect stopped
        split_play = game / "split_hold.play"
        split_play.write_text(
            "start res://main.tscn --headless --seed 1\n"
            "hold W\n"
            "step 15\n"
            "expect $Player.is_moving\n"
            "release W\n"
            "step 5\n"
            "expect not $Player.is_moving\n",
            encoding="utf-8",
        )
        res_split = run_cmd(game, "play", "run", str(split_play))
        assert res_split.returncode == 0, f"split-phase hold/release failed:\n{res_split.stdout}\n{res_split.stderr}"

        # No-op hold MUST still fail "did nothing"!
        noop_hold = game / "noop_hold.play"
        noop_hold.write_text(
            "start res://main.tscn --headless --seed 1\n"
            "hold F12\n"
            "step 15\n"
            "release F12\n"
            "expect still $Player.position.z == 0.0\n",
            encoding="utf-8",
        )
        res_noop = run_cmd(game, "play", "run", str(noop_hold))
        assert res_noop.returncode == 1 and "did nothing" in res_noop.stdout, f"noop hold should fail did nothing:\n{res_noop.stdout}"
        print("ok: hold/release proof semantics (chord, split-phase, and no-op failure)")

        # ------------------------------------------------------------------
        # 3. mouse-delta, call, standalone /// @query (+ runtime guard), enums + DVR parity
        # ------------------------------------------------------------------
        action_play = game / "action_features.play"
        action_play.write_text(
            "start res://main.tscn --headless --seed 1\n"
            "call $Player.capture_mouse()\n"
            "mouse-delta 120,-30 steps 4\n"
            "expect $Player.mouse_dx == 120.0\n"
            "expect $Player.mouse_dy == -30.0\n"
            "expect $Player.mouse_events == 4\n"
            "call $Player.set_note(\"stay quiet #42\")\n"
            "expect $Player.note == \"stay quiet #42\"\n"
            "call $Player.enter_combat(3, -2)\n"
            "expect $Player.phase == \"Combat\"\n"
            "expect $Player.phase._variant == \"Combat\"\n"
            "expect $Player.history[0] == \"Combat\"\n"
            "expect $Player.last_action._variant == \"Step\"\n"
            "expect $Player.last_action.dx == 3\n"
            "expect $Player.last_action.dy == -2\n"
            "hold W\n"
            "step 20\n"
            "release W\n"
            "expect $Player.read_z() < -0.5\n"
            "call $Player.release_mouse()\n"
            "drag-world 0,0,0 2,0,0 steps 4\n"
            "expect $Player.drag_events >= 4\n",
            encoding="utf-8",
        )
        res_action = run_cmd(game, "play", "run", str(action_play))
        assert res_action.returncode == 0, f"action features script failed:\n{res_action.stdout}\n{res_action.stderr}"

        # Runtime mutation guard on sneaky /// @query in `expect` AND `wait`
        sneaky_expect = game / "sneaky_expect.play"
        sneaky_expect.write_text(
            "start res://main.tscn --headless --seed 1\n"
            "call $Player.enter_combat(1, 1)\n"
            "expect $Player.sneaky_mutating_query() > 0\n",
            encoding="utf-8",
        )
        res_sneaky_exp = run_cmd(game, "play", "run", str(sneaky_expect))
        assert res_sneaky_exp.returncode == 1 and "mutated Blood state" in res_sneaky_exp.stdout, (
            f"sneaky @query in expect must fail loudly:\n{res_sneaky_exp.stdout}"
        )

        sneaky_wait = game / "sneaky_wait.play"
        sneaky_wait.write_text(
            "start res://main.tscn --headless --seed 1\n"
            "call $Player.enter_combat(1, 1)\n"
            "wait $Player.sneaky_mutating_query() > 0 --frames 5\n"
            "expect still true\n",
            encoding="utf-8",
        )
        res_sneaky_wait = run_cmd(game, "play", "run", str(sneaky_wait))
        assert res_sneaky_wait.returncode == 1 and "mutated Blood state" in res_sneaky_wait.stdout, (
            f"sneaky @query in wait must fail loudly:\n{res_sneaky_wait.stdout}"
        )

        # Interactive checks: mouse-delta clamping under MOUSE_MODE_CAPTURED, invalid args, bare call rejection,
        # `get` frame-skip for @query, DVR `state` enum parity, and decoupled 3D _play_places without _play_pointed.
        assert run_cmd(game, "play", "start", "--headless", "--max-fps", "30").returncode == 0
        assert run_cmd(game, "play", "call $Player.capture_mouse()").returncode == 0
        md_clamp = run_cmd(game, "play", "mouse-delta -5000,0", "--json")
        assert md_clamp.returncode == 0, md_clamp.stdout
        md_val = parse_last_json(md_clamp)["value"]
        assert 0.0 <= md_val["mouse"]["x"] <= 1152.0 and 0.0 <= md_val["mouse"]["y"] <= 648.0, md_val

        for bad_md in ("mouse-delta NaN,0", "mouse-delta Inf,0", "mouse-delta 10,0 steps 0", "mouse-delta 10,0 steps 601"):
            bad_res = run_cmd(game, "play", bad_md, "--json")
            assert bad_res.returncode == 1, f"{bad_md} should have failed: {bad_res.stdout}"

        bare_call = run_cmd(game, "play", "call $Player.score", "--json")
        assert bare_call.returncode == 1 and "requires a method call" in parse_last_json(bare_call)["error"]

        # `get` on @query skips extra await frames(1)
        f_before = parse_last_json(run_cmd(game, "play", "status", "--json"))["frame"]
        q_ans = parse_last_json(run_cmd(game, "play", "get $Player.read_z()", "--json"))
        assert q_ans["frame"] == f_before, f"@query `get` should skip extra await frames(1): before={f_before}, after={q_ans['frame']}"
        # Mutating `get` still awaits 1 frame
        m_ans = parse_last_json(run_cmd(game, "play", "get $Player.bump_score()", "--json"))
        assert m_ans["frame"] == f_before + 1, f"mutating `get` should await 1 frame: before={f_before}, after={m_ans['frame']}"

        # DVR `state` keeps raw `{"<null>": "Combat"}` representation (shown_fields/plain untouched!)
        assert run_cmd(game, "play", "call $Player.enter_combat(5, 7)").returncode == 0
        st_phase = parse_last_json(run_cmd(game, "play", "state Player.phase", "--json"))["value"]
        assert st_phase["value"] == {"<null>": "Combat"}, f"DVR state enum format changed: {st_phase}"
        # Meanwhile `get $Player.phase` unwraps via read_part()!
        assert parse_last_json(run_cmd(game, "play", "get $Player.phase", "--json"))["value"] == "Combat"
        assert parse_last_json(run_cmd(game, "play", "get $Player.phase._variant", "--json"))["value"] == "Combat"

        # Decoupled 3D `_play_places` without `_play_pointed` works in `look` and `click-world @SpawnPad`
        assert run_cmd(game, "play", "call $Player.release_mouse()").returncode == 0
        look_3d = parse_last_json(run_cmd(game, "play", "look", "--json"))
        assert any("Spawn Pad" in ln for ln in look_3d.get("value", [])), look_3d
        cw_3d_place = run_cmd(game, "play", "click-world @SpawnPad", "--json")
        assert cw_3d_place.returncode == 0, cw_3d_place.stdout
        assert run_cmd(game, "play", "stop").returncode == 0
        print("ok: mouse-delta, call, @query (+ runtime guard & get frame skip), Blood enums + DVR parity, decoupled 3D @places")

        # ------------------------------------------------------------------
        # 4. 2D click-world, hover-world, drag-world, decoupled 2D _play_places, group:<name>
        # ------------------------------------------------------------------
        assert run_cmd(game, "play", "start", "--headless", "--max-fps", "30", "--size", "1152x648", "--scene", "res://world2d.tscn").returncode == 0

        # 4a. 2D click-world by coords and Node2D + hover-world
        cw2_xy = run_cmd(game, "play", "click-world 120,80 right", "--json")
        assert cw2_xy.returncode == 0, cw2_xy.stdout
        assert parse_last_json(run_cmd(game, "play", "get $World2D.last_click_button", "--json"))["value"] == 2
        click_pt = parse_last_json(run_cmd(game, "play", "get $World2D.last_click_world", "--json"))["value"]
        assert abs(click_pt["x"] - 120.0) < 1.5 and abs(click_pt["y"] - 80.0) < 1.5, click_pt

        cw2_node = run_cmd(game, "play", "click-world Target2D", "--json")
        assert cw2_node.returncode == 0, cw2_node.stdout
        assert parse_last_json(cw2_node)["value"]["node"] == "Target2D"
        click_pt2 = parse_last_json(run_cmd(game, "play", "get $World2D.last_click_world", "--json"))["value"]
        assert abs(click_pt2["x"] - 300.0) < 1.5 and abs(click_pt2["y"] - 220.0) < 1.5, click_pt2

        hw2_node = run_cmd(game, "play", "hover-world Target2D", "--json")
        assert hw2_node.returncode == 0, hw2_node.stdout
        hover_pt = parse_last_json(run_cmd(game, "play", "get $World2D.last_hover_world", "--json"))["value"]
        assert abs(hover_pt["x"] - 300.0) < 1.5 and abs(hover_pt["y"] - 220.0) < 1.5, hover_pt

        # 4b. 2D off_screen structured error + camera2d cure hint -> pan -> click succeeds!
        off2 = run_cmd(game, "play", "click-world Offscreen2D", "--json")
        assert off2.returncode == 1, off2.stdout
        off2_ans = parse_last_json(off2)
        assert off2_ans["error_kind"] == "off_screen" and "camera2d set" in off2_ans["error"], off2_ans

        assert run_cmd(game, "play", "camera2d set 2400,220").returncode == 0
        cw2_off = run_cmd(game, "play", "click-world Offscreen2D", "--json")
        assert cw2_off.returncode == 0, cw2_off.stdout
        click_off = parse_last_json(run_cmd(game, "play", "get $World2D.last_click_world", "--json"))["value"]
        assert abs(click_off["x"] - 2400.0) < 1.5 and abs(click_off["y"] - 220.0) < 1.5, click_off

        # Pan back to default
        assert run_cmd(game, "play", "camera2d set 576,324").returncode == 0

        # 4c. 2D UI blocked structured error
        assert run_cmd(game, "play", "call $World2D.set_blocker(true)").returncode == 0
        blk2 = run_cmd(game, "play", "click-world Blocked2D", "--json")
        assert blk2.returncode == 1, blk2.stdout
        blk2_ans = parse_last_json(blk2)
        assert blk2_ans["error_kind"] == "blocked" and "HudBlocker" in blk2_ans["error"], blk2_ans
        assert run_cmd(game, "play", "call $World2D.set_blocker(false)").returncode == 0

        # 4d. Decoupled 2D `_play_places` without `_play_pointed`
        cw2_place = run_cmd(game, "play", "click-world @Beacon2D", "--json")
        assert cw2_place.returncode == 0, cw2_place.stdout
        click_b = parse_last_json(run_cmd(game, "play", "get $World2D.last_click_world", "--json"))["value"]
        assert abs(click_b["x"] - 240.0) < 1.5 and abs(click_b["y"] - 160.0) < 1.5, click_b

        # 4e. 2D `drag-world` with coords and `steps N`
        dw2 = run_cmd(game, "play", "drag-world 100,100 260,180 steps 5", "--json")
        assert dw2.returncode == 0, dw2.stdout
        d_start = parse_last_json(run_cmd(game, "play", "get $World2D.drag_start_world", "--json"))["value"]
        d_end = parse_last_json(run_cmd(game, "play", "get $World2D.drag_end_world", "--json"))["value"]
        assert abs(d_start["x"] - 100.0) < 1.5 and abs(d_start["y"] - 100.0) < 1.5, d_start
        assert abs(d_end["x"] - 260.0) < 1.5 and abs(d_end["y"] - 180.0) < 1.5, d_end

        # 4f. `group:<name>` deterministic sorting by node path + structured ambiguity error + `--index N`
        amb = run_cmd(game, "play", "click-world group:enemies", "--json")
        assert amb.returncode == 1, amb.stdout
        amb_ans = parse_last_json(amb)
        assert amb_ans["error_kind"] == "ambiguous", amb_ans
        cand_names = [c["name"] for c in amb_ans["candidates"]]
        assert cand_names == ["Alpha", "Mid", "Zeta"], f"expected path-sorted [Alpha, Mid, Zeta], got {cand_names}"

        pick0 = run_cmd(game, "play", "click-world group:enemies --index 0", "--json")
        assert pick0.returncode == 0 and parse_last_json(pick0)["value"]["node"] == "Alpha"
        pick2 = run_cmd(game, "play", "click-world group:enemies --index 2", "--json")
        assert pick2.returncode == 0 and parse_last_json(pick2)["value"]["node"] == "Zeta"
        assert run_cmd(game, "play", "stop").returncode == 0
        print("ok: 2D click-world/hover-world/drag-world, decoupled 2D _play_places, and group:<name> deterministic selectors")
    finally:
        run_cmd(game, "play", "stop")

    print("ok: all v0.8.0 Track 2 action .play tests passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
