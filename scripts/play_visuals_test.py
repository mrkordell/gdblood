#!/usr/bin/env python3
"""End-to-end tests for v0.7.0 Track 3: camera2d, zero-code overlays, named shots,
`play run --sheet`, and `play diff-shots BASE..HEAD`.

Usage: python3 scripts/play_visuals_test.py WORK_FOLDER
"""

from __future__ import annotations

import json
import os
import struct
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORK = Path(sys.argv[1]).resolve()
GDBLOOD = ROOT / "gdblood"

SCENE_2D = """[gd_scene format=3]

[sub_resource type="GDScript" id="1"]
script/source = "extends Node2D

var lock_camera := false
var locked_pos := Vector2(320.0, 180.0)
var overlay_events: Array = []

func _ready():
	add_to_group('gdblood_overlay_provider')

func _process(_delta):
	if lock_camera:
		$Camera2D.global_position = locked_pos

func set_camera_lock(on: bool):
	lock_camera = on

func gdblood_overlay(overlay_name: String, enabled: bool) -> bool:
	overlay_events.append('%s:%s' % [overlay_name, str(enabled)])
	if overlay_name == 'grid':
		$CustomGrid.visible = enabled
		return true
	return false
"

[sub_resource type="RectangleShape2D" id="2"]
size = Vector2(120, 80)

[sub_resource type="CircleShape2D" id="3"]
radius = 40.0

[node name="Stage2D" type="Node2D"]
script = SubResource("1")

[node name="Backdrop" type="Polygon2D" parent="."]
color = Color(0.12, 0.14, 0.20, 1)
polygon = PackedVector2Array(-400, -300, 1600, -300, 1600, 1000, -400, 1000)

[node name="Camera2D" type="Camera2D" parent="."]
position = Vector2(320, 180)
enabled = true

[node name="HeroBox" type="StaticBody2D" parent="."]
position = Vector2(320, 180)

[node name="Visual" type="Polygon2D" parent="HeroBox"]
color = Color(0.20, 0.55, 0.85, 1)
polygon = PackedVector2Array(-60, -40, 60, -40, 60, 40, -60, 40)

[node name="BoxShape" type="CollisionShape2D" parent="HeroBox"]
shape = SubResource("2")

[node name="Orb" type="StaticBody2D" parent="."]
position = Vector2(500, 200)

[node name="OrbShape" type="CollisionShape2D" parent="Orb"]
shape = SubResource("3")

[node name="CustomGrid" type="Polygon2D" parent="."]
visible = false
position = Vector2(320, 180)
color = Color(0.95, 0.85, 0.15, 0.9)
polygon = PackedVector2Array(-180, -10, 180, -10, 180, 10, -180, 10)

[node name="Hud" type="CanvasLayer" parent="."]

[node name="PlayBtn" type="Button" parent="Hud"]
offset_left = 20.0
offset_top = 20.0
offset_right = 150.0
offset_bottom = 60.0
text = "Play"

[node name="StatusLabel" type="Label" parent="Hud"]
offset_left = 20.0
offset_top = 74.0
offset_right = 240.0
offset_bottom = 104.0
text = "Ready"
"""

NO_CAM_2D_SCENE = """[gd_scene format=3]

[node name="Plain2D" type="Node2D"]
"""

SCENE_3D = """[gd_scene format=3]

[sub_resource type="StandardMaterial3D" id="1"]
albedo_color = Color(0.25, 0.55, 0.85, 1)

[sub_resource type="BoxMesh" id="2"]
material = SubResource("1")
size = Vector3(1.6, 1.6, 1.6)

[sub_resource type="BoxShape3D" id="3"]
size = Vector3(1.6, 1.6, 1.6)

[sub_resource type="Curve3D" id="4"]
_data = {
"points": PackedVector3Array(0, 0, 0, 0, 0, 0, -2.5, 0, 0, 0, 0, 0, 0, 0, 0, 2.5, 0, 0),
"tilts": PackedFloat32Array(0, 0)
}
point_count = 2

[node name="Stage3D" type="Node3D"]

[node name="Camera3D" type="Camera3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 0.94, 0.34, 0, -0.34, 0.94, 0, 2.4, 6.5)
current = true

[node name="DirectionalLight3D" type="DirectionalLight3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 0.707107, 0.707107, 0, -0.707107, 0.707107, 0, 6, 6)

[node name="Crate" type="StaticBody3D" parent="."]

[node name="Mesh" type="MeshInstance3D" parent="Crate"]
mesh = SubResource("2")

[node name="Shape" type="CollisionShape3D" parent="Crate"]
shape = SubResource("3")

[node name="ClearancePath" type="Path3D" parent="." groups=["gdblood_clearance_path"]]
curve = SubResource("4")

[node name="HudBtn" type="Button" parent="."]
offset_left = 20.0
offset_top = 20.0
offset_right = 150.0
offset_bottom = 60.0
text = "Inspect"
"""


def make_diff_scene(color_rgb: str, badge_x: int) -> str:
    return f"""[gd_scene format=3]

[node name="DiffStage" type="Node2D"]

[node name="Camera2D" type="Camera2D" parent="."]
position = Vector2(320, 180)
enabled = true

[node name="Bg" type="Polygon2D" parent="."]
color = Color(0.10, 0.12, 0.16, 1)
polygon = PackedVector2Array(-400, -400, 2000, -400, 2000, 1600, -400, 1600)

[node name="Banner" type="Polygon2D" parent="."]
position = Vector2({badge_x}, 180)
color = Color({color_rgb}, 1)
polygon = PackedVector2Array(-120, -70, 120, -70, 120, 70, -120, 70)

[node name="StaticCorner" type="Polygon2D" parent="."]
position = Vector2(1400, 1000)
color = Color(0.25, 0.70, 0.45, 1)
polygon = PackedVector2Array(-80, -80, 80, -80, 80, 80, -80, 80)
"""


def png_dimensions(path: Path) -> tuple[int, int]:
    data = path.read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", f"{path} is not a valid PNG"
    w, h = struct.unpack(">II", data[16:24])
    assert w > 0 and h > 0, f"{path} has empty PNG dimensions {w}x{h}"
    return w, h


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


def git_run(cwd: Path, *args: str) -> str:
    env = {
        k: v
        for k, v in os.environ.items()
        if k not in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_PREFIX")
    }
    env["GIT_AUTHOR_NAME"] = "Test Author"
    env["GIT_AUTHOR_EMAIL"] = "test@example.com"
    env["GIT_COMMITTER_NAME"] = "Test Author"
    env["GIT_COMMITTER_EMAIL"] = "test@example.com"
    proc = subprocess.run(
        ["git", *args],
        cwd=cwd,
        env=env,
        capture_output=True,
        text=True,
        timeout=60,
    )
    assert proc.returncode == 0, f"git {' '.join(args)} failed:\n{proc.stdout}\n{proc.stderr}"
    return proc.stdout


def setup_project(project: Path) -> None:
    project.mkdir(parents=True, exist_ok=True)
    (project / "project.godot").write_text(
        'config_version=5\n\n[application]\nconfig/name="VisualsFixture"\nrun/main_scene="res://scene_2d.tscn"\n'
        "[display]\nwindow/size/viewport_width=640\nwindow/size/viewport_height=360\n",
        encoding="utf-8",
    )
    (project / "scene_2d.tscn").write_text(SCENE_2D, encoding="utf-8")
    (project / "no_cam_2d.tscn").write_text(NO_CAM_2D_SCENE, encoding="utf-8")
    (project / "scene_3d.tscn").write_text(SCENE_3D, encoding="utf-8")


def main() -> int:
    project = WORK / "visuals-fixture"
    setup_project(project)

    try:
        # ------------------------------------------------------------------
        # 1. Camera2D inspect / set / overridden + Overlays in 2D (live GUI)
        # ------------------------------------------------------------------
        start = run_play(project, "start", "--max-fps", "30", "--size", "640x360")
        assert start.returncode == 0, f"start 2D failed:\n{start.stdout}\n{start.stderr}"

        # 1a. `camera2d inspect` + `camera2d set X,Y zoom Z`
        c2d_info = run_play(project, "camera2d inspect", "--json")
        assert c2d_info.returncode == 0, f"camera2d inspect failed:\n{c2d_info.stdout}\n{c2d_info.stderr}"
        c2d_val = parse_last_json(c2d_info)["value"]
        assert c2d_val["node"] == "Camera2D", c2d_val
        assert abs(c2d_val["position"]["x"] - 320.0) < 0.5, c2d_val

        c2d_set = run_play(project, "camera2d set 360,200 zoom 1.5", "--json")
        assert c2d_set.returncode == 0, f"camera2d set failed:\n{c2d_set.stdout}\n{c2d_set.stderr}"
        c2d_after = parse_last_json(c2d_set)["value"]
        assert abs(c2d_after["position"]["x"] - 360.0) < 0.5, c2d_after
        assert abs(c2d_after["position"]["y"] - 200.0) < 0.5, c2d_after
        assert abs(c2d_after["zoom"]["x"] - 1.5) < 0.01, c2d_after

        # Reset camera2d back for baseline shot.
        assert run_play(project, "camera2d set 320,180 zoom 1").returncode == 0

        # 1b. Honest `camera2d_overridden` when script locks Camera2D in `_process`
        assert run_play(project, "get $Stage2D.set_camera_lock(true)").returncode == 0
        c2d_ovr = run_play(project, "camera2d set 100,100", "--json")
        assert c2d_ovr.returncode == 1, f"expected camera2d_overridden:\n{c2d_ovr.stdout}"
        assert parse_last_json(c2d_ovr)["error_kind"] == "camera2d_overridden"
        assert run_play(project, "get $Stage2D.set_camera_lock(false)").returncode == 0

        # 1c. Baseline shot, then `overlay ui-boxes,bounds,collisions` + invisibility to `look`/`audit`
        base_2d = project / "base_2d.png"
        ov_2d = project / "ov_2d.png"
        after_off_2d = project / "after_off_2d.png"
        assert run_play(project, f"shot {base_2d}").returncode == 0
        png_dimensions(base_2d)

        look_before = parse_last_json(run_play(project, "look", "--json"))["value"]

        ov_on = run_play(project, "overlay ui-boxes,bounds,collisions", "--json")
        assert ov_on.returncode == 0, f"overlay 2D failed:\n{ov_on.stdout}\n{ov_on.stderr}"
        ov_val = parse_last_json(ov_on)["value"]
        assert set(ov_val["active"]) == {"ui-boxes", "bounds", "collisions"}, ov_val
        assert ov_val["stats"]["ui_boxes"] >= 2, ov_val
        assert ov_val["stats"]["bounds_2d"] >= 1, ov_val
        assert ov_val["stats"]["collisions_2d"] >= 2, ov_val

        # Verify `_GdBloodPlayOverlay` does NOT leak into `look` or `audit --ui`.
        look_during = parse_last_json(run_play(project, "look", "--json"))["value"]
        assert look_during == look_before, f"overlay leaked into look: {look_during} vs {look_before}"
        audit_during = parse_last_json(run_play(project, "audit --ui", "--json"))["value"]
        assert audit_during["counts"]["errors"] == 0, f"overlay caused UI audit errors: {audit_during}"

        assert run_play(project, f"shot {ov_2d}").returncode == 0
        diff_2d = parse_last_json(run_play(project, f"diff-shot {base_2d} {ov_2d}", "--json"))["value"]
        assert not diff_2d["same"] and diff_2d["changed_pixels"] > 200, f"2D overlay was not drawn: {diff_2d}"

        # 1d. Custom `gdblood_overlay_provider` hook + honest unknown-overlay error
        ov_custom = run_play(project, "overlay grid", "--json")
        assert ov_custom.returncode == 0, f"custom overlay failed:\n{ov_custom.stdout}\n{ov_custom.stderr}"
        assert parse_last_json(ov_custom)["value"]["custom"] == ["grid"]
        grid_shot = project / "grid_2d.png"
        assert run_play(project, f"shot {grid_shot}").returncode == 0
        diff_grid = parse_last_json(run_play(project, f"diff-shot {base_2d} {grid_shot}", "--json"))["value"]
        assert not diff_grid["same"] and diff_grid["changed_pixels"] > 200, f"custom overlay did not draw: {diff_grid}"

        ov_bad = run_play(project, "overlay bogus_unknown_layer", "--json")
        assert ov_bad.returncode == 1, f"unknown overlay must fail honestly:\n{ov_bad.stdout}"
        assert "unknown overlay" in parse_last_json(ov_bad)["error"]

        # 1e. `overlay off` restores clean viewport and notifies provider with `enabled=false`
        ov_off = run_play(project, "overlay off", "--json")
        assert ov_off.returncode == 0, f"overlay off failed:\n{ov_off.stdout}"
        assert parse_last_json(ov_off)["value"]["active"] == []
        events = parse_last_json(run_play(project, "get $Stage2D.overlay_events", "--json"))["value"]
        assert "grid:true" in events and "grid:false" in events, f"provider did not get toggle events: {events}"

        assert run_play(project, f"shot {after_off_2d}").returncode == 0
        diff_restored = parse_last_json(run_play(project, f"diff-shot {base_2d} {after_off_2d}", "--json"))["value"]
        assert diff_restored["same"], f"overlay off did not restore clean frame: {diff_restored}"

        # 1f. Honest `no_camera2d` error on scene without Camera2D
        assert run_play(project, "start", "--headless", "--scene", "res://no_cam_2d.tscn").returncode == 0
        no_c2d = run_play(project, "camera2d inspect", "--json")
        assert no_c2d.returncode == 1, f"expected no_camera2d:\n{no_c2d.stdout}"
        assert parse_last_json(no_c2d)["error_kind"] == "no_camera2d"
        print("ok: camera2d inspect/set/overridden/no_camera2d + 2D overlays + gdblood_overlay_provider + overlay off")

        # ------------------------------------------------------------------
        # 2. 3D overlays (bounds, collisions, clearance, wireframe, overdraw)
        # ------------------------------------------------------------------
        start_3d = run_play(project, "start", "--max-fps", "30", "--size", "640x360", "--scene", "res://scene_3d.tscn")
        assert start_3d.returncode == 0, f"start 3D failed:\n{start_3d.stdout}\n{start_3d.stderr}"

        base_3d = project / "base_3d.png"
        ov_3d = project / "ov_3d.png"
        wire_3d = project / "wire_3d.png"
        restored_3d = project / "restored_3d.png"
        assert run_play(project, f"shot {base_3d}").returncode == 0
        look_3d_before = parse_last_json(run_play(project, "look", "--json"))["value"]

        ov3_on = run_play(project, "overlay bounds,collisions,clearance", "--json")
        assert ov3_on.returncode == 0, f"3D overlay failed:\n{ov3_on.stdout}\n{ov3_on.stderr}"
        ov3_val = parse_last_json(ov3_on)["value"]
        assert ov3_val["stats"]["bounds_3d"] >= 1, ov3_val
        assert ov3_val["stats"]["collisions_3d"] >= 1, ov3_val
        assert ov3_val["stats"]["clearance_paths"] == 1, ov3_val

        # Full audit and `look` must stay clean with 3D overlays active (no overlay nodes leak).
        look_3d_during = parse_last_json(run_play(project, "look", "--json"))["value"]
        assert look_3d_during == look_3d_before, f"3D overlay leaked into look: {look_3d_during} vs {look_3d_before}"
        audit_3d = parse_last_json(run_play(project, "audit", "--json"))["value"]
        assert audit_3d["counts"]["errors"] == 0, f"3D overlay leaked into audit: {audit_3d}"

        assert run_play(project, f"shot {ov_3d}").returncode == 0
        diff_3d = parse_last_json(run_play(project, f"diff-shot {base_3d} {ov_3d}", "--json"))["value"]
        assert not diff_3d["same"] and diff_3d["changed_pixels"] > 200, f"3D overlays did not render visibly: {diff_3d}"

        ov_wire = run_play(project, "overlay wireframe", "--json")
        assert ov_wire.returncode == 0, ov_wire.stderr
        assert parse_last_json(ov_wire)["value"]["stats"]["debug_draw"] == "wireframe"
        assert run_play(project, f"shot {wire_3d}").returncode == 0
        diff_wire = parse_last_json(run_play(project, f"diff-shot {base_3d} {wire_3d}", "--json"))["value"]
        assert not diff_wire["same"] and diff_wire["changed_pixels"] > 100, f"wireframe overlay did not change frame: {diff_wire}"

        assert run_play(project, "overlay off").returncode == 0
        assert run_play(project, f"shot {restored_3d}").returncode == 0
        diff_3d_off = parse_last_json(run_play(project, f"diff-shot {base_3d} {restored_3d}", "--json"))["value"]
        assert diff_3d_off["same"], f"3D overlay off did not restore clean frame: {diff_3d_off}"
        assert run_play(project, "stop").returncode == 0
        print("ok: 3D overlays (bounds, collisions, clearance, ui-boxes, wireframe, overlay off)")

        # ------------------------------------------------------------------
        # 3. Named `shot <name>` + `gdblood play run --sheet OUT.png`
        # ------------------------------------------------------------------
        rig_play = project / "visual_rig.play"
        rig_play.write_text(
            "start --max-fps 30 --size 640x360\n"
            "camera2d set 320,180 zoom 1\n"
            "shot overview\n"
            "overlay ui-boxes,bounds,collisions\n"
            "shot annotated\n"
            "overlay off\n"
            "camera2d set 360,200 zoom 1.5\n"
            "shot zoomed\n",
            encoding="utf-8",
        )
        sheet_out = project / "out" / "contact_sheet.png"
        run_sheet = run_play(project, "run", "--sheet", str(sheet_out), "--json", str(rig_play))
        assert run_sheet.returncode == 0, f"play run --sheet failed:\n{run_sheet.stdout}\n{run_sheet.stderr}"
        rs_json = parse_last_json(run_sheet)
        assert rs_json["is_passed"] is True, rs_json
        assert rs_json["sheet"] == str(sheet_out), rs_json
        shot_names = [s["name"] for s in rs_json["captured_shots"]]
        assert shot_names == ["overview", "annotated", "zoomed"], rs_json
        sw, sh = png_dimensions(sheet_out)
        assert sw > 600 and sh > 200, f"unexpected contact sheet size: {sw}x{sh}"

        # Also test direct `gdblood play --sheet PATH FILE.play`
        sheet_direct = project / "out" / "contact_direct.png"
        run_direct = run_play(project, "--sheet", str(sheet_direct), str(rig_play))
        assert run_direct.returncode == 0, f"direct play --sheet failed:\n{run_direct.stdout}\n{run_direct.stderr}"
        png_dimensions(sheet_direct)
        print(f"ok: named shot + play run --sheet ({sw}x{sh}, 3 shots)")

        # ------------------------------------------------------------------
        # 4. End-to-end `gdblood play diff-shots HEAD~1..HEAD` on a temp git repo
        # ------------------------------------------------------------------
        git_repo = WORK / "diff-shots-git-repo"
        git_repo.mkdir(parents=True, exist_ok=True)
        git_run(git_repo, "init")
        (git_repo / "project.godot").write_text(
            'config_version=5\n\n[application]\nconfig/name="DiffShotsFixture"\nrun/main_scene="res://main.tscn"\n'
            "[display]\nwindow/size/viewport_width=640\nwindow/size/viewport_height=360\n",
            encoding="utf-8",
        )
        (git_repo / ".gitignore").write_text(".gdblood/\n.godot/\n", encoding="utf-8")
        # Commit 1 (BASE / HEAD~1): red banner at x=240
        (git_repo / "main.tscn").write_text(make_diff_scene("0.92, 0.22, 0.22", 240), encoding="utf-8")
        git_run(git_repo, "add", ".")
        git_run(git_repo, "commit", "-m", "base: red banner")

        # Commit 2 (HEAD): blue banner moved to x=400; static corner at (1400, 1000) untouched
        (git_repo / "main.tscn").write_text(make_diff_scene("0.18, 0.55, 0.96", 400), encoding="utf-8")
        diff_rig = git_repo / "rig.play"
        diff_rig.write_text(
            "start --max-fps 30 --size 640x360\n"
            "camera2d set 1400,1000 zoom 1\n"
            "shot static_corner\n"
            "camera2d set 320,180 zoom 1\n"
            "shot overview\n",
            encoding="utf-8",
        )
        git_run(git_repo, "add", ".")
        git_run(git_repo, "commit", "-m", "head: blue shifted banner")

        # Seed a stale dead-PID diff-shots directory to verify automatic stale sweep.
        stale_dir = git_repo / ".gdblood" / "diff-shots-999999-stale"
        stale_dir.mkdir(parents=True, exist_ok=True)
        (stale_dir / "marker.txt").write_text("stale\n", encoding="utf-8")

        diff_sheet_png = WORK / "diff_shots_sheet.png"
        ds_proc = run_play(git_repo, "diff-shots", "HEAD~1..HEAD", str(diff_rig), "--sheet", str(diff_sheet_png), "--json")
        assert ds_proc.returncode == 0, f"diff-shots failed:\n{ds_proc.stdout}\n{ds_proc.stderr}"
        ds_json = parse_last_json(ds_proc)
        assert ds_json["base"] == "HEAD~1" and ds_json["head"] == "HEAD", ds_json
        assert ds_json["matched"] == 2 and ds_json["changed"] == 1 and ds_json["unmatched"] == 0, ds_json
        assert ds_json["exceeded_threshold"] is False, ds_json
        assert ds_json["max_changed_percent"] > 5.0, ds_json
        # Sorted by largest changed_percent descending (`overview` first, `static_corner` second).
        assert ds_json["shots"][0]["name"] == "overview" and ds_json["shots"][0]["changed_percent"] > 5.0, ds_json
        assert ds_json["shots"][1]["name"] == "static_corner" and ds_json["shots"][1]["same"] is True, ds_json
        dw, dh = png_dimensions(diff_sheet_png)
        assert dw > 900 and dh > 400, f"unexpected Before/After/Diff sheet dimensions: {dw}x{dh}"
        assert ds_json["sheet_width"] == dw and ds_json["sheet_height"] == dh, ds_json

        # Verify stale sweep + defer cleanup left zero `diff-shots-*` directories or temp worktrees.
        leftover = list((git_repo / ".gdblood").glob("diff-shots-*"))
        assert not leftover, f"diff-shots left temp directories behind: {leftover}"
        wt_list = git_run(git_repo, "worktree", "list", "--porcelain")
        assert wt_list.count("worktree ") == 1, f"temp git worktree leaked:\n{wt_list}"

        # Threshold gating: `--threshold 0` fails (exit 1), `--base HEAD~1 --threshold 99` passes (exit 0).
        ds_fail = run_play(git_repo, "diff-shots", "HEAD~1..HEAD", str(diff_rig), "--threshold", "0", "--json")
        assert ds_fail.returncode == 1, f"diff-shots --threshold 0 must exit 1 on change:\n{ds_fail.stdout}"
        assert parse_last_json(ds_fail)["exceeded_threshold"] is True

        ds_pass = run_play(git_repo, "diff-shots", "--base", "HEAD~1", str(diff_rig), "--threshold", "99", "--json")
        assert ds_pass.returncode == 0, f"diff-shots --base HEAD~1 --threshold 99 failed:\n{ds_pass.stdout}\n{ds_pass.stderr}"
        assert parse_last_json(ds_pass)["exceeded_threshold"] is False
        print(f"ok: diff-shots HEAD~1..HEAD (Before/After/Diff sheet {dw}x{dh}, delta={ds_json['max_changed_percent']}%, threshold gating & worktree cleanup)")
    finally:
        run_play(project, "stop")

    print("ok: Track 3 visual rigs, overlays, contact sheets, and diff-shots")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
