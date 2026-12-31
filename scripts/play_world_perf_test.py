#!/usr/bin/env python3
"""End-to-end tests for Track B: 3D world clicking, camera aiming, frame-time gates, and 1-line audit.

Usage: python3 scripts/play_world_perf_test.py WORK_FOLDER
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORK = Path(sys.argv[1]).resolve()
GDBLOOD = ROOT / "gdblood"

WORLD_SCENE = """[gd_scene format=3]

[sub_resource type="GDScript" id="1"]
script/source = "extends Node3D

var clicks := 0
var last_button := 0
var last_shift := false
var last_hit_name := ''
var hovers := 0
var lock_camera := false
var locked_pos := Vector3(0.0, 2.0, 8.0)
var process_hitch_delay := -1

func _ready():
	$IgnoredNoMat.set_meta('gdblood_audit_ignore', ['missing_material'])
	$InactiveViewport/BadHiddenBtn.size = Vector2.ZERO
	$InactiveViewport/BadHiddenNan.position = Vector3(NAN, 0.0, 0.0)
	$HitchBtn.pressed.connect(_on_hitch_pressed)
	$TriggerProcessHitchBtn.pressed.connect(_on_trigger_process_hitch)

func _process(_delta):
	if lock_camera:
		$Camera3D.global_position = locked_pos
		$Camera3D.look_at(Vector3.ZERO, Vector3.UP)
	if process_hitch_delay > 0:
		process_hitch_delay -= 1
	elif process_hitch_delay == 0:
		process_hitch_delay = -1
		OS.delay_msec(45)

func _on_hitch_pressed():
	OS.delay_msec(45)
	clicks += 1

func _on_trigger_process_hitch():
	process_hitch_delay = 2
	clicks += 1

func trigger_process_hitch():
	process_hitch_delay = 2

func set_camera_lock(on: bool):
	lock_camera = on

func set_hud_blocker(on: bool):
	$HudBlocker.visible = on

func set_overlay(on: bool):
	$OverlayPanel.visible = on

func break_nan():
	$NanTarget.position = Vector3(NAN, 0.0, 0.0)

func break_overlap():
	$RealCollideB.position = Vector2(35.0, 525.0)

func _play_places():
	return [
		['North Gate', 'gate', 'Gate', Vector3(2.5, 0.0, 0.0)],
		['Rear Beacon', 'beacon', 'Rear', Vector3(0.0, 0.0, 18.0)],
	]

func _unhandled_input(event):
	if event is InputEventMouseButton and event.pressed:
		clicks += 1
		last_button = event.button_index
		last_shift = event.shift_pressed
		var cam := get_viewport().get_camera_3d()
		if cam != null:
			var origin := cam.project_ray_origin(event.position)
			var dir := cam.project_ray_normal(event.position)
			var query := PhysicsRayQueryParameters3D.create(origin, origin + dir * 100.0)
			var hit := get_world_3d().direct_space_state.intersect_ray(query)
			if hit.has('collider') and hit['collider'] != null:
				last_hit_name = str(hit['collider'].name)
			else:
				last_hit_name = 'world'
	elif event is InputEventMouseMotion:
		hovers += 1
"

[sub_resource type="StandardMaterial3D" id="2"]
albedo_color = Color(0.25, 0.65, 0.9, 1)

[sub_resource type="BoxMesh" id="3"]
material = SubResource("2")
size = Vector3(1.2, 1.2, 1.2)

[sub_resource type="BoxShape3D" id="4"]
size = Vector3(1.2, 1.2, 1.2)

[sub_resource type="BoxMesh" id="5"]
material = SubResource("2")
size = Vector3(4.0, 4.0, 0.4)

[sub_resource type="BoxMesh" id="6"]
material = SubResource("2")
size = Vector3(20.0, 6.0, 20.0)

[sub_resource type="BoxMesh" id="7"]
size = Vector3(1.0, 1.0, 1.0)

[node name="World" type="Node3D"]
script = SubResource("1")

[node name="Camera3D" type="Camera3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 0.970143, 0.242536, 0, -0.242536, 0.970143, 0, 2, 8)
current = true

[node name="DirectionalLight3D" type="DirectionalLight3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 0.707107, 0.707107, 0, -0.707107, 0.707107, 0, 6, 6)

[node name="TargetCube" type="StaticBody3D" parent="."]

[node name="Mesh" type="MeshInstance3D" parent="TargetCube"]
mesh = SubResource("3")

[node name="Shape" type="CollisionShape3D" parent="TargetCube"]
shape = SubResource("4")

[node name="OffscreenCube" type="StaticBody3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 24, 0, 0)

[node name="Mesh" type="MeshInstance3D" parent="OffscreenCube"]
mesh = SubResource("3")

[node name="Shape" type="CollisionShape3D" parent="OffscreenCube"]
shape = SubResource("4")

[node name="BehindCube" type="StaticBody3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 18)

[node name="Mesh" type="MeshInstance3D" parent="BehindCube"]
mesh = SubResource("3")

[node name="Shape" type="CollisionShape3D" parent="BehindCube"]
shape = SubResource("4")

[node name="WallMesh" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, -3, 0.8, 2)
mesh = SubResource("5")

[node name="HiddenCube" type="StaticBody3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, -4, 0, -2)

[node name="Mesh" type="MeshInstance3D" parent="HiddenCube"]
mesh = SubResource("3")

[node name="Shape" type="CollisionShape3D" parent="HiddenCube"]
shape = SubResource("4")

[node name="EnclosingRoom" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 40, 3, 0)
mesh = SubResource("6")

[node name="InteriorCrate" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 40, 0.6, 0)
mesh = SubResource("3")

[node name="NanTarget" type="Node3D" parent="."]

[node name="CutawayWall" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 4, 0, -4)

[node name="IgnoredNoMat" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 8, 0, -6)
mesh = SubResource("7")

[node name="InactiveViewport" type="SubViewport" parent="."]
size = Vector2i(128, 128)
render_target_update_mode = 0

[node name="BadHiddenBtn" type="Button" parent="InactiveViewport"]
text = "Hidden"

[node name="BadHiddenNan" type="Node3D" parent="InactiveViewport"]

[node name="HudBtn" type="Button" parent="."]
offset_left = 20.0
offset_top = 20.0
offset_right = 140.0
offset_bottom = 60.0
text = "HUD Action"

[node name="OverlayPanel" type="Panel" parent="."]
offset_left = 10.0
offset_top = 10.0
offset_right = 240.0
offset_bottom = 140.0

[node name="OverlayBtn" type="Button" parent="OverlayPanel"]
offset_left = 10.0
offset_top = 10.0
offset_right = 130.0
offset_bottom = 50.0
text = "Overlay Confirm"

[node name="TinyAdjA" type="Button" parent="."]
offset_left = 260.0
offset_top = 20.0
offset_right = 360.0
offset_bottom = 60.0
text = "Tab A"

[node name="TinyAdjB" type="Button" parent="."]
offset_left = 358.0
offset_top = 20.0
offset_right = 458.0
offset_bottom = 60.0
text = "Tab B"

[node name="EmptyLabel" type="Label" parent="."]
offset_left = 20.0
offset_top = 160.0
offset_right = 20.0
offset_bottom = 160.0
text = ""

[node name="EmptyRich" type="RichTextLabel" parent="."]
offset_left = 20.0
offset_top = 180.0
offset_right = 20.0
offset_bottom = 180.0
text = ""

[node name="EmptyPanelContainer" type="PanelContainer" parent="."]
offset_left = 20.0
offset_top = 200.0
offset_right = 20.0
offset_bottom = 200.0

[node name="EmptyIconRect" type="TextureRect" parent="."]
offset_left = 20.0
offset_top = 220.0
offset_right = 20.0
offset_bottom = 220.0

[node name="EllipsisLabel" type="Label" parent="."]
offset_left = 20.0
offset_top = 240.0
offset_right = 100.0
offset_bottom = 270.0
text = "Very long intentionally ellipsized label text"
text_overrun_behavior = 3

[node name="HitchBtn" type="Button" parent="."]
offset_left = 20.0
offset_top = 300.0
offset_right = 140.0
offset_bottom = 340.0
text = "Hitch"

[node name="TriggerProcessHitchBtn" type="Button" parent="."]
offset_left = 20.0
offset_top = 360.0
offset_right = 180.0
offset_bottom = 400.0
text = "Slow Frame"

[node name="RealCollideA" type="Button" parent="."]
offset_left = 20.0
offset_top = 520.0
offset_right = 140.0
offset_bottom = 560.0
text = "LeftBtn"

[node name="RealCollideB" type="Button" parent="."]
offset_left = 160.0
offset_top = 520.0
offset_right = 280.0
offset_bottom = 560.0
text = "RightBtn"

[node name="HudBlocker" type="Panel" parent="."]
visible = false
offset_left = 400.0
offset_top = 200.0
offset_right = 760.0
offset_bottom = 500.0
"""

NO_CAMERA_SCENE = """[gd_scene format=3]

[node name="NoCam" type="Node3D"]
"""


def run_play(cwd: Path, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [str(GDBLOOD), "play", *args],
        cwd=cwd,
        capture_output=True,
        text=True,
        timeout=300,
    )


def parse_last_json(proc: subprocess.CompletedProcess[str]) -> dict:
    lines = [ln for ln in proc.stdout.splitlines() if ln.strip()]
    assert lines, f"expected JSON stdout, got empty output; stderr={proc.stderr!r}"
    return json.loads(lines[-1])


def setup_project(project: Path) -> None:
    project.mkdir(parents=True, exist_ok=True)
    (project / "project.godot").write_text(
        'config_version=5\n\n[application]\nconfig/name="WorldPerfFixture"\nrun/main_scene="res://world.tscn"\n'
        '[display]\nwindow/size/viewport_width=1152\nwindow/size/viewport_height=648\n',
        encoding="utf-8",
    )
    (project / "world.tscn").write_text(WORLD_SCENE, encoding="utf-8")
    (project / "no_cam.tscn").write_text(NO_CAMERA_SCENE, encoding="utf-8")


def main() -> int:
    project = WORK / "world-perf-fixture"
    setup_project(project)

    try:
        # ------------------------------------------------------------------
        # 1. Interactive 3D click-world, hover-world, errors & camera aiming
        # ------------------------------------------------------------------
        start = run_play(project, "start", "--headless", "--max-fps", "30", "--size", "1152x648")
        assert start.returncode == 0, f"start failed:\n{start.stdout}\n{start.stderr}"

        # 1a. `camera` inspect
        cam_info = run_play(project, "camera", "--json")
        assert cam_info.returncode == 0, cam_info.stderr
        cam_val = parse_last_json(cam_info)["value"]
        assert cam_val["node"] == "Camera3D", cam_val
        assert abs(cam_val["position"]["z"] - 8.0) < 0.05, cam_val

        # 1b. `click-world` by x,y,z with right button + shift modifier
        cw_xyz = run_play(project, "click-world 0,0,0 right shift", "--json")
        assert cw_xyz.returncode == 0, f"click-world x,y,z failed:\n{cw_xyz.stdout}\n{cw_xyz.stderr}"
        cw_xyz_val = parse_last_json(cw_xyz)["value"]
        assert cw_xyz_val["world_point"] == {"x": 0, "y": 0, "z": 0}, cw_xyz_val
        assert parse_last_json(run_play(project, "get $World.clicks", "--json"))["value"] == 1
        assert parse_last_json(run_play(project, "get $World.last_button", "--json"))["value"] == 2  # MOUSE_BUTTON_RIGHT
        assert parse_last_json(run_play(project, "get $World.last_shift", "--json"))["value"] is True
        assert parse_last_json(run_play(project, "get $World.last_hit_name", "--json"))["value"] == "TargetCube"

        # 1c. `click-world` by Node3D name
        cw_node = run_play(project, "click-world TargetCube", "--json")
        assert cw_node.returncode == 0, f"click-world Node3D failed:\n{cw_node.stdout}\n{cw_node.stderr}"
        assert parse_last_json(cw_node)["value"]["node"] == "TargetCube"
        assert parse_last_json(run_play(project, "get $World.clicks", "--json"))["value"] == 2

        # 1d. `click-world` and `hover-world` via `@places` Vector3 lookup
        cw_place = run_play(project, "click-world @Gate", "--json")
        assert cw_place.returncode == 0, f"click-world @Gate failed:\n{cw_place.stdout}\n{cw_place.stderr}"
        assert abs(parse_last_json(cw_place)["value"]["world_point"]["x"] - 2.5) < 0.01
        assert parse_last_json(run_play(project, "get $World.clicks", "--json"))["value"] == 3

        hw_place = run_play(project, "hover-world @Gate", "--json")
        assert hw_place.returncode == 0, f"hover-world @Gate failed:\n{hw_place.stdout}\n{hw_place.stderr}"
        assert abs(parse_last_json(hw_place)["value"]["world_point"]["x"] - 2.5) < 0.01

        # 1e. Honest error: `behind_camera` with `camera look-at` cure
        behind = run_play(project, "click-world BehindCube", "--json")
        assert behind.returncode == 1, f"expected behind_camera failure: {behind.stdout}"
        behind_ans = parse_last_json(behind)
        assert behind_ans["error_kind"] == "behind_camera", behind_ans
        assert "camera look-at" in behind_ans["error"], behind_ans

        behind_place = run_play(project, "click-world @Rear", "--json")
        assert behind_place.returncode == 1
        assert parse_last_json(behind_place)["error_kind"] == "behind_camera"

        # 1f. Honest error: `off_screen` with `camera look-at` cure -> then `camera look-at` fixes it!
        off = run_play(project, "click-world OffscreenCube", "--json")
        assert off.returncode == 1, f"expected off_screen failure: {off.stdout}"
        off_ans = parse_last_json(off)
        assert off_ans["error_kind"] == "off_screen", off_ans
        assert "camera look-at OffscreenCube" in off_ans["error"], off_ans

        aim_off = run_play(project, "camera look-at OffscreenCube", "--json")
        assert aim_off.returncode == 0, f"camera look-at failed:\n{aim_off.stdout}\n{aim_off.stderr}"
        cw_off = run_play(project, "click-world OffscreenCube", "--json")
        assert cw_off.returncode == 0, f"click-world after camera look-at failed:\n{cw_off.stdout}"
        assert parse_last_json(run_play(project, "get $World.last_hit_name", "--json"))["value"] == "OffscreenCube"

        # Reset camera back to origin view.
        assert run_play(project, "camera set 0,2,8 look-at 0,0,0").returncode == 0

        # 1g. Honest error: 3D `blocked` by WallMesh -> then `camera set ... look-at` fixes it!
        blk3d = run_play(project, "click-world HiddenCube", "--json")
        assert blk3d.returncode == 1, f"expected 3D blocked failure: {blk3d.stdout}"
        blk3d_ans = parse_last_json(blk3d)
        assert blk3d_ans["error_kind"] == "blocked", blk3d_ans
        assert "WallMesh" in blk3d_ans["error"], blk3d_ans

        reaim = run_play(project, "camera set -4,2,-8 look-at HiddenCube", "--json")
        assert reaim.returncode == 0, f"camera set look-at failed:\n{reaim.stdout}"
        cw_hidden = run_play(project, "click-world HiddenCube", "--json")
        assert cw_hidden.returncode == 0, f"click-world HiddenCube after camera set failed:\n{cw_hidden.stdout}"

        # 1h. Honest error: UI `blocked` by HudBlocker
        assert run_play(project, "camera set 0,2,8 look-at 0,0,0").returncode == 0
        assert run_play(project, "get $World.set_hud_blocker(true)").returncode == 0
        blk_ui = run_play(project, "click-world 0,0,0", "--json")
        assert blk_ui.returncode == 1, f"expected UI blocked failure: {blk_ui.stdout}"
        blk_ui_ans = parse_last_json(blk_ui)
        assert blk_ui_ans["error_kind"] == "blocked", blk_ui_ans
        assert "HudBlocker" in blk_ui_ans["error"], blk_ui_ans
        assert run_play(project, "get $World.set_hud_blocker(false)").returncode == 0

        # 1i. Collinear top-down up-vector guard (zero Godot errors!) + `camera turn`
        top_down = run_play(project, "camera set 0,10,0 look-at 0,0,0", "--json")
        assert top_down.returncode == 0, f"top-down camera set failed:\n{top_down.stdout}\n{top_down.stderr}"
        top_down_ans = parse_last_json(top_down)
        assert not top_down_ans.get("problems"), f"top-down look-at must produce 0 Godot errors: {top_down_ans}"

        turned = run_play(project, "camera turn 30,-10", "--json")
        assert turned.returncode == 0, f"camera turn failed:\n{turned.stdout}"

        # 1j. Honest `camera_overridden` detection when game script snaps camera back in `_process`
        assert run_play(project, "get $World.set_camera_lock(true)").returncode == 0
        overridden = run_play(project, "camera set 5,5,5 look-at 0,0,0", "--json")
        assert overridden.returncode == 1, f"expected camera_overridden failure: {overridden.stdout}"
        ovr_ans = parse_last_json(overridden)
        assert ovr_ans["error_kind"] == "camera_overridden", ovr_ans
        assert "World" in ovr_ans["error"], f"expected scripted ancestor name in error: {ovr_ans}"
        assert run_play(project, "get $World.set_camera_lock(false)").returncode == 0
        print("ok: 3D click-world, hover-world, @places, behind_camera/off_screen/blocked, camera look-at/set/turn/overridden")

        # 1k. Honest `no_camera` error on camera-less scene
        assert run_play(project, "start", "--headless", "--max-fps", "30", "--scene", "res://no_cam.tscn").returncode == 0
        no_cam = run_play(project, "click-world 0,0,0", "--json")
        assert no_cam.returncode == 1
        assert parse_last_json(no_cam)["error_kind"] == "no_camera"
        assert run_play(project, "stop").returncode == 0
        print("ok: no_camera error")

        # ------------------------------------------------------------------
        # 2. Frame-time / hitch gates + `--perf`
        # ------------------------------------------------------------------
        # 2a. 0-frame honesty guard (no frames stepped before checking max_frame_ms)
        zero_play = project / "zero_frames.play"
        zero_play.write_text("start --headless\nexpect max_frame_ms < 25\n", encoding="utf-8")
        zero_res = run_play(project, "run", str(zero_play))
        assert zero_res.returncode == 1, f"0-frame guard must fail: {zero_res.stdout}"
        assert "no frames have been measured yet" in zero_res.stdout, zero_res.stdout

        # 2b. `--max-fps 10` light pass (100ms wall-clock pacing excluded!) + `--perf` plain & JSON
        light_play = project / "light_perf.play"
        light_play.write_text(
            "start --headless --max-fps 10\n"
            "camera set 0,2,8 look-at 0,0,0\n"
            "click-world TargetCube\n"
            "step 12\n"
            "expect max_frame_ms < 25\n"
            "expect p95_frame_ms < 25\n"
            "expect step_max_frame_ms < 25\n"
            "expect step_p95_frame_ms < 25\n"
            "expect step_avg_frame_ms < 25\n"
            "expect frame_count >= 12\n",
            encoding="utf-8",
        )
        light_plain = run_play(project, "run", "--perf", str(light_play))
        assert light_plain.returncode == 0, f"light --max-fps 10 perf script failed:\n{light_plain.stdout}\n{light_plain.stderr}"
        assert "[cpu-work, headless]" in light_plain.stdout, f"missing [cpu-work, headless] label:\n{light_plain.stdout}"
        assert "perf:" in light_plain.stdout and "p95=" in light_plain.stdout and "max=" in light_plain.stdout, light_plain.stdout

        light_json = run_play(project, "run", "--perf", "--json", str(light_play))
        assert light_json.returncode == 0, f"light --perf --json failed:\n{light_json.stdout}\n{light_json.stderr}"
        lj = parse_last_json(light_json)
        assert lj["is_passed"] is True, lj
        assert lj["perf"]["mode"] == "cpu-work, headless", lj["perf"]
        assert lj["perf"]["frames"] >= 12, lj["perf"]
        assert lj["perf"]["max_ms"] < 25.0, lj["perf"]

        # 2b2. Parallel `play run --jobs 2 --perf` + direct `gdblood play --perf` across 2 scripts!
        light_play_b = project / "light_perf_b.play"
        light_play_b.write_text(
            "start --headless --max-fps 30\n"
            "step 6\n"
            "expect max_frame_ms < 25\n"
            "expect frame_count >= 6\n",
            encoding="utf-8",
        )
        par_plain = run_play(project, "run", "--jobs", "2", "--perf", str(light_play), str(light_play_b))
        assert par_plain.returncode == 0, f"parallel --jobs 2 --perf failed:\n{par_plain.stdout}\n{par_plain.stderr}"
        assert par_plain.stdout.count("[cpu-work, headless]") == 2, f"expected 2 perf lines in parallel output:\n{par_plain.stdout}"

        par_json = run_play(project, "--jobs", "2", "--perf", "--json", str(light_play), str(light_play_b))
        assert par_json.returncode == 0, f"direct parallel --jobs 2 --perf --json failed:\n{par_json.stdout}\n{par_json.stderr}"
        par_lines = [json.loads(ln) for ln in par_json.stdout.splitlines() if ln.strip()]
        assert len(par_lines) == 2, par_lines
        assert par_lines[0]["file"] == str(light_play) and par_lines[0]["is_passed"] is True and par_lines[0]["perf"]["frames"] >= 12, par_lines[0]
        assert par_lines[1]["file"] == str(light_play_b) and par_lines[1]["is_passed"] is True and par_lines[1]["perf"]["frames"] >= 6, par_lines[1]

        # 2c. 45ms `_process` hitch caught by `step_max_frame_ms` with `worst_frame` + `step 5`
        proc_hitch_play = project / "process_hitch.play"
        proc_hitch_play.write_text(
            "start --headless --max-fps 30\n"
            "press \"Slow Frame\"\n"
            "step 5\n"
            "expect step_max_frame_ms < 25\n",
            encoding="utf-8",
        )
        ph_res = run_play(project, "run", "--perf", str(proc_hitch_play))
        assert ph_res.returncode == 1, f"45ms _process hitch must fail gate:\n{ph_res.stdout}"
        assert "worst_frame=#" in ph_res.stdout and "step 5" in ph_res.stdout, ph_res.stdout

        # 2d. 45ms `_on_pressed` synchronous input-callback hitch caught by `max_frame_ms`!
        input_hitch_play = project / "input_hitch.play"
        input_hitch_play.write_text(
            "start --headless --max-fps 30\n"
            "press \"Hitch\"\n"
            "expect max_frame_ms < 25\n",
            encoding="utf-8",
        )
        ih_res = run_play(project, "run", "--perf", str(input_hitch_play))
        assert ih_res.returncode == 1, f"45ms _on_pressed hitch must fail gate:\n{ih_res.stdout}"
        assert "worst_frame=#" in ih_res.stdout and "press" in ih_res.stdout, ih_res.stdout
        print("ok: perf gates (0-frame guard, --max-fps 10 light pass, 45ms _process & _on_pressed hitch catch, --perf)")

        # ------------------------------------------------------------------
        # 3. 1-line `audit` inside `.play` + 6 false-positive fixes + real catches
        # ------------------------------------------------------------------
        # 3a. Clean 1-line `audit` in `.play` (0 `expect` lines, preserves `start --headless`, 0 false positives on all 6 cases!)
        clean_audit_play = project / "clean_audit.play"
        clean_audit_play.write_text(
            "start --headless\n"
            "step 3\n"
            "audit\n",
            encoding="utf-8",
        )
        ca_res = run_play(project, "run", "--perf", str(clean_audit_play))
        assert ca_res.returncode == 0, f"1-line audit in .play had false positives:\n{ca_res.stdout}\n{ca_res.stderr}"
        assert "1 check" in ca_res.stdout, ca_res.stdout
        # Verify explicit `start --headless` was preserved even with bare `audit`!
        assert "[cpu-work, headless]" in ca_res.stdout, f"explicit start --headless was not preserved:\n{ca_res.stdout}"

        # 3b. Verify `--ignore` and `gdblood_audit_ignore` in interactive session
        assert run_play(project, "start", "--headless", "--max-fps", "30").returncode == 0
        raw_audit = parse_last_json(run_play(project, "audit", "--json"))["value"]
        raw_kinds = {f["kind"] for f in raw_audit["findings"]}
        # Only `missing_mesh` warning on CutawayWall should remain; all 6 false positives & IgnoredNoMat must be absent!
        assert raw_audit["counts"]["errors"] == 0, f"expected 0 errors on clean fixture: {raw_audit['findings']}"
        assert raw_kinds == {"missing_mesh"}, f"unexpected findings (false positive leaked!): {raw_audit['findings']}"
        ign_audit = parse_last_json(run_play(project, "audit --ignore missing_mesh --fail-on warning", "--json"))["value"]
        assert ign_audit["ok"] is True and ign_audit["counts"]["total"] == 0, ign_audit
        assert run_play(project, "stop").returncode == 0

        # 3c. Real NaN transform caught by 1-line `audit` in `.play`
        nan_play = project / "nan_audit.play"
        nan_play.write_text(
            "start --headless\n"
            "get $World.break_nan()\n"
            "audit\n",
            encoding="utf-8",
        )
        nan_res = run_play(project, "run", str(nan_play))
        assert nan_res.returncode == 1, f"real NaN transform must fail 1-line audit:\n{nan_res.stdout}"
        assert "invalid_transform" in nan_res.stdout, nan_res.stdout

        # 3d. Real colliding buttons caught by 1-line `audit` in `.play`
        ov_play = project / "overlap_audit.play"
        ov_play.write_text(
            "start --headless\n"
            "get $World.break_overlap()\n"
            "audit --ui\n",
            encoding="utf-8",
        )
        ov_res = run_play(project, "run", str(ov_play))
        assert ov_res.returncode == 1, f"real colliding buttons must fail 1-line audit:\n{ov_res.stdout}"
        assert "overlapping_interactive" in ov_res.stdout, ov_res.stdout
        print("ok: 1-line .play audit (0 false positives on all 6 cases + gdblood_audit_ignore + --ignore; catches real NaN & colliding buttons)")
    finally:
        run_play(project, "stop")

    print("ok: play 3D world, camera, perf gates, and 1-line audit")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
