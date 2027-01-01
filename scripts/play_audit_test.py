#!/usr/bin/env python3
"""End-to-end tests for `gdblood play` visual/UI audits, filmstrip contact sheets, and diff-shot.

Usage: python3 scripts/play_audit_test.py WORK_FOLDER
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

UI_SCENE = """[gd_scene format=3]

[sub_resource type="GDScript" id="1"]
script/source = "extends Control
var _ticks := 0
func _ready():
	$ActiveModal.popup(Rect2i(860, 20, 160, 80))
	$CustomDrawCanvas.set_meta('gdblood_text_boxes', [
		{'rect': Rect2(0, 0, 200, 32), 'text': 'Fits cleanly', 'font_size': 14},
		{'rect': Rect2(0, 40, 42, 18), 'text': 'Custom _draw text that overflows its tiny box', 'font_size': 18},
	])
	$IgnoredDrawCanvas.set_meta('gdblood_text_boxes', [
		{'rect': Rect2(0, 0, 20, 14), 'text': 'Ignored custom overflow text', 'font_size': 20},
	])
	$IgnoredDrawCanvas.set_meta('gdblood_audit_ignore', ['text_clipped'])
func trigger_error():
	push_error('audit test runtime error')
func _process(_delta):
	_ticks += 1
	$Mover.position.x = 20.0 + float((_ticks * 10) % 600)
"

[sub_resource type="LabelSettings" id="2"]
font_size = 48

[sub_resource type="LabelSettings" id="3"]
font_size = 8

[sub_resource type="PlaceholderTexture2D" id="4"]
size = Vector2(48, 48)

[node name="UiStage" type="Control"]
anchors_preset = 15
anchor_right = 1.0
anchor_bottom = 1.0
script = SubResource("1")

[node name="Bg" type="ColorRect" parent="."]
anchors_preset = 15
anchor_right = 1.0
anchor_bottom = 1.0
color = Color(0.14, 0.16, 0.2, 1)

[node name="GoodButton" type="Button" parent="."]
offset_left = 20.0
offset_top = 20.0
offset_right = 140.0
offset_bottom = 60.0
text = "Play"

[node name="GoodLabel" type="Label" parent="."]
offset_left = 20.0
offset_top = 70.0
offset_right = 180.0
offset_bottom = 100.0
text = "Score: 0"

[node name="OverlapA" type="Button" parent="."]
offset_left = 200.0
offset_top = 20.0
offset_right = 320.0
offset_bottom = 60.0
text = "Accept"

[node name="OverlapB" type="LineEdit" parent="."]
offset_left = 260.0
offset_top = 30.0
offset_right = 380.0
offset_bottom = 70.0
text = "Hero"

[node name="ClippedLabel" type="Label" parent="."]
offset_left = 20.0
offset_top = 120.0
offset_right = 80.0
offset_bottom = 140.0
text = "This label text is definitely far too wide for its tiny box"
clip_text = true

[node name="ClippedButton" type="Button" parent="."]
offset_left = 20.0
offset_top = 160.0
offset_right = 65.0
offset_bottom = 184.0
text = "Super Long Action Button Name"
clip_text = true

[node name="ClippedRich" type="RichTextLabel" parent="."]
offset_left = 20.0
offset_top = 200.0
offset_right = 140.0
offset_bottom = 225.0
text = "Line 1\\nLine 2\\nLine 3\\nLine 4\\nLine 5\\nLine 6\\nLine 7"
scroll_active = false

[node name="ScrollableRich" type="RichTextLabel" parent="."]
offset_left = 200.0
offset_top = 200.0
offset_right = 320.0
offset_bottom = 225.0
text = "Line 1\\nLine 2\\nLine 3\\nLine 4\\nLine 5\\nLine 6\\nLine 7"
scroll_active = true

[node name="OffscreenBtn" type="Button" parent="."]
offset_left = 2000.0
offset_top = 50.0
offset_right = 2100.0
offset_bottom = 90.0
text = "Far"

[node name="PartialBtn" type="Button" parent="."]
offset_left = 1100.0
offset_top = 620.0
offset_right = 1200.0
offset_bottom = 660.0
text = "Edge"

[node name="ZeroPanel" type="ColorRect" parent="."]
offset_left = 420.0
offset_top = 20.0
offset_right = 420.0
offset_bottom = 20.0

[node name="BadFocusBtn" type="Button" parent="."]
offset_left = 440.0
offset_top = 20.0
offset_right = 560.0
offset_bottom = 60.0
focus_neighbor_right = NodePath("../DoesNotExist")
focus_neighbor_bottom = NodePath("../GoodLabel")
text = "Focus"

[node name="Scroll" type="ScrollContainer" parent="."]
offset_left = 440.0
offset_top = 120.0
offset_right = 640.0
offset_bottom = 220.0

[node name="Rows" type="VBoxContainer" parent="Scroll"]
layout_mode = 2

[node name="Row1" type="Button" parent="Scroll/Rows"]
custom_minimum_size = Vector2(120, 40)
layout_mode = 2
text = "Row 1"

[node name="Spacer" type="Control" parent="Scroll/Rows"]
custom_minimum_size = Vector2(120, 800)
layout_mode = 2

[node name="OffscreenRow" type="Button" parent="Scroll/Rows"]
custom_minimum_size = Vector2(120, 40)
layout_mode = 2
text = "Row Far"

[node name="OffscreenRowTex" type="TextureRect" parent="Scroll/Rows"]
custom_minimum_size = Vector2(64, 64)
layout_mode = 2

[node name="ClipPanel" type="Panel" parent="."]
clip_contents = true
offset_left = 440.0
offset_top = 260.0
offset_right = 600.0
offset_bottom = 340.0

[node name="ClippedOutLabel" type="Label" parent="ClipPanel"]
offset_left = 0.0
offset_top = 240.0
offset_right = 40.0
offset_bottom = 260.0
text = "This label is scrolled way outside ClipPanel and must not false-positive"
clip_text = true

[node name="ClippedOutTex" type="TextureRect" parent="ClipPanel"]
offset_left = 0.0
offset_top = 280.0
offset_right = 64.0
offset_bottom = 344.0

[node name="ClippedOutOverlapA" type="Button" parent="ClipPanel"]
offset_left = 0.0
offset_top = 360.0
offset_right = 120.0
offset_bottom = 400.0
text = "Hidden Overlap A"

[node name="ClippedOutOverlapB" type="Button" parent="ClipPanel"]
offset_left = 20.0
offset_top = 370.0
offset_right = 140.0
offset_bottom = 410.0
text = "Hidden Overlap B"

[node name="FadedScreen" type="Control" parent="."]
modulate = Color(1, 1, 1, 0)
offset_left = 640.0
offset_top = 260.0
offset_right = 840.0
offset_bottom = 420.0

[node name="FadedClippedLabel" type="Label" parent="FadedScreen"]
offset_left = 0.0
offset_top = 0.0
offset_right = 40.0
offset_bottom = 20.0
text = "This faded-out label must not false-positive for clipping"
clip_text = true

[node name="FadedEmptyTex" type="TextureRect" parent="FadedScreen"]
offset_left = 0.0
offset_top = 30.0
offset_right = 64.0
offset_bottom = 94.0

[node name="FadedOverlapA" type="Button" parent="FadedScreen"]
offset_left = 0.0
offset_top = 100.0
offset_right = 100.0
offset_bottom = 140.0
text = "Faded A"

[node name="FadedOverlapB" type="Button" parent="FadedScreen"]
offset_left = 20.0
offset_top = 110.0
offset_right = 120.0
offset_bottom = 150.0
text = "Faded B"

[node name="EmptyTex" type="TextureRect" parent="."]
offset_left = 860.0
offset_top = 260.0
offset_right = 908.0
offset_bottom = 308.0

[node name="TinyEmptyTex" type="TextureRect" parent="."]
offset_left = 920.0
offset_top = 260.0
offset_right = 924.0
offset_bottom = 264.0

[node name="SelfFadedTex" type="TextureRect" parent="."]
self_modulate = Color(1, 1, 1, 0)
offset_left = 940.0
offset_top = 260.0
offset_right = 988.0
offset_bottom = 308.0

[node name="GoodTex" type="TextureRect" parent="."]
offset_left = 1000.0
offset_top = 260.0
offset_right = 1048.0
offset_bottom = 308.0
texture = SubResource("4")

[node name="ActiveModal" type="PopupPanel" parent="."]
size = Vector2i(160, 80)

[node name="ModalLabel" type="Label" parent="ActiveModal"]
text = "Confirm?"

[node name="HiddenModal" type="PopupPanel" parent="."]
visible = false
size = Vector2i(160, 80)

[node name="Mover" type="ColorRect" parent="."]
offset_left = 20.0
offset_top = 420.0
offset_right = 100.0
offset_bottom = 500.0
color = Color(0.95, 0.35, 0.2, 1)

[node name="BigSettingsLabel" type="Label" parent="."]
offset_left = 700.0
offset_top = 120.0
offset_right = 820.0
offset_bottom = 150.0
text = "BIG TITLE"
label_settings = SubResource("2")
clip_text = true

[node name="TinySettingsLabel" type="Label" parent="."]
offset_left = 700.0
offset_top = 170.0
offset_right = 820.0
offset_bottom = 194.0
text = "Small fine text"
label_settings = SubResource("3")

[node name="HudLayer" type="CanvasLayer" parent="."]
layer = 0

[node name="HudBtn" type="Button" parent="HudLayer"]
offset_left = 700.0
offset_top = 20.0
offset_right = 820.0
offset_bottom = 60.0
text = "HUD"

[node name="ModalLayer" type="CanvasLayer" parent="."]
layer = 10

[node name="ModalBtn" type="Button" parent="ModalLayer"]
offset_left = 700.0
offset_top = 20.0
offset_right = 820.0
offset_bottom = 60.0
text = "Modal"

[node name="OverflowLineEdit" type="LineEdit" parent="."]
offset_left = 20.0
offset_top = 250.0
offset_right = 90.0
offset_bottom = 282.0
text = "VeryLongUsernameThatOverflowsTheInputBox"

[node name="OverflowPlaceholderEdit" type="LineEdit" parent="."]
offset_left = 20.0
offset_top = 290.0
offset_right = 100.0
offset_bottom = 322.0
placeholder_text = "Enter your complete full street address here"

[node name="GoodLineEdit" type="LineEdit" parent="."]
offset_left = 20.0
offset_top = 330.0
offset_right = 200.0
offset_bottom = 362.0
text = "OK"

[node name="EllipsisClipLabel" type="Label" parent="."]
offset_left = 220.0
offset_top = 330.0
offset_right = 290.0
offset_bottom = 360.0
text = "Intentionally ellipsized clipped label text"
clip_text = true
text_overrun_behavior = 3

[node name="AutowrapClipLabel" type="Label" parent="."]
offset_left = 220.0
offset_top = 368.0
offset_right = 270.0
offset_bottom = 410.0
text = "SUPERLONGUNBREAKABLETOKENFORAUTOWRAPCLIPPING"
autowrap_mode = 2
clip_text = true

[node name="CustomDrawCanvas" type="Node2D" parent="."]
position = Vector2(300, 330)

[node name="IgnoredDrawCanvas" type="Node2D" parent="."]
position = Vector2(300, 410)
"""

SCENE_3D = """[gd_scene format=3]

[sub_resource type="GDScript" id="1"]
script/source = "extends Node3D
func _ready():
	$NanNode3D.position = Vector3(NAN, 0.0, 0.0)
	$FlatNode3D.scale = Vector3(1.0, 0.0, 1.0)
	$InfNode2D.position = Vector2(INF, 0.0)
"

[sub_resource type="StandardMaterial3D" id="2"]
albedo_color = Color(0.2, 0.6, 0.9, 1)

[sub_resource type="BoxMesh" id="3"]
material = SubResource("2")

[sub_resource type="BoxMesh" id="4"]

[sub_resource type="PlaneMesh" id="5"]
material = SubResource("2")
size = Vector2(2, 2)

[node name="WorldStage" type="Node3D"]
script = SubResource("1")

[node name="Camera3D" type="Camera3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 1.5, 6)

[node name="DirectionalLight3D" type="DirectionalLight3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 0.707107, 0.707107, 0, -0.707107, 0.707107, 0, 4, 4)

[node name="GoodBox" type="MeshInstance3D" parent="."]
mesh = SubResource("3")

[node name="AdjacentBox" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 1, 0, 0)
mesh = SubResource("3")

[node name="NoMesh" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, -2, 0, 0)

[node name="NoMat" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 5, 0, 0)
mesh = SubResource("4")

[node name="DecalA" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 2, 0)
mesh = SubResource("5")

[node name="DecalB" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 2.001, 0)
mesh = SubResource("5")

[node name="NanNode3D" type="Node3D" parent="."]

[node name="FlatNode3D" type="Node3D" parent="."]

[node name="InfNode2D" type="Node2D" parent="."]

[node name="My Props" type="Node3D" parent="."]

[node name="PropNoMesh" type="MeshInstance3D" parent="My Props"]
"""

BLANK_SCENE = """[gd_scene format=3]

[node name="Blank" type="ColorRect"]
anchors_preset = 15
anchor_right = 1.0
anchor_bottom = 1.0
color = Color(0, 0, 0, 1)
"""

GEOMETRY_SCENE = """[gd_scene format=3]

[sub_resource type="GDScript" id="1"]
script/source = "extends Node3D
func _ready():
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	var box := BoxMesh.new()
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.4, 0.7, 0.4, 1.0)
	box.material = mat
	box.size = Vector3(0.5, 0.5, 0.5)
	mm.mesh = box
	mm.instance_count = 2500
	# Instances 0 and 1 are stacked exact duplicates; remaining instances are spaced cleanly.
	mm.set_instance_transform(0, Transform3D(Basis.IDENTITY, Vector3(0, 0.25, 20)))
	mm.set_instance_transform(1, Transform3D(Basis.IDENTITY, Vector3(0, 0.25, 20)))
	for i in range(2, 2500):
		var gx := (i % 50) * 3.0
		var gz := 24.0 + float(i / 50) * 3.0
		mm.set_instance_transform(i, Transform3D(Basis.IDENTITY, Vector3(gx, 0.25, gz)))
	$BulkProps.multimesh = mm
	$IgnoredDupB.set_meta('gdblood_audit_ignore', ['duplicate_mesh'])

func spawn_ten_thousand():
	var box := BoxMesh.new()
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.5, 0.5, 0.8, 1.0)
	box.material = mat
	box.size = Vector3(0.5, 0.5, 0.5)
	for g in range(5):
		var mmi := MultiMeshInstance3D.new()
		mmi.name = 'ScaleBatch_%d' % g
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = box
		mm.instance_count = 2000
		for i in range(2000):
			var gx := float((i % 50)) * 3.0
			var gz := 200.0 + float(g) * 140.0 + float(i / 50) * 3.0
			mm.set_instance_transform(i, Transform3D(Basis.IDENTITY, Vector3(gx, 0.25, gz)))
		mmi.multimesh = mm
		add_child(mmi)
"

[sub_resource type="StandardMaterial3D" id="2"]
albedo_color = Color(0.3, 0.55, 0.85, 1)

[sub_resource type="StandardMaterial3D" id="3"]
transparency = 1
albedo_color = Color(0.2, 0.8, 0.9, 0.5)

[sub_resource type="StandardMaterial3D" id="4"]
render_priority = 1
transparency = 1
albedo_color = Color(0.9, 0.8, 0.2, 0.5)

[sub_resource type="StandardMaterial3D" id="5"]
transparency = 1
albedo_color = Color(0.9, 0.3, 0.9, 0.5)
no_depth_test = true

[sub_resource type="StandardMaterial3D" id="6"]
cull_mode = 2
albedo_color = Color(0.7, 0.7, 0.7, 1)

[sub_resource type="BoxMesh" id="7"]
material = SubResource("2")
size = Vector3(1, 1, 1)

[sub_resource type="PlaneMesh" id="8"]
material = SubResource("2")
size = Vector2(2, 2)

[sub_resource type="PlaneMesh" id="9"]
material = SubResource("3")
size = Vector2(2, 2)

[sub_resource type="PlaneMesh" id="10"]
material = SubResource("4")
size = Vector2(2, 2)

[sub_resource type="PlaneMesh" id="11"]
material = SubResource("5")
size = Vector2(2, 2)

[sub_resource type="PlaneMesh" id="12"]
material = SubResource("6")
size = Vector2(3, 3)

[sub_resource type="BoxMesh" id="13"]
material = SubResource("2")
size = Vector3(500, 0.2, 500)

[node name="GeoStage" type="Node3D"]
script = SubResource("1")

[node name="Camera3D" type="Camera3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 4, 12)

[node name="TerrainFloor" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, -0.1, 0)
mesh = SubResource("13")

[node name="DupPropA" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, -6, 0.5, 0)
mesh = SubResource("7")

[node name="DupPropB" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, -6, 0.5, 0)
mesh = SubResource("7")

[node name="IgnoredDupA" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, -10, 0.5, 0)
mesh = SubResource("7")

[node name="IgnoredDupB" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, -10, 0.5, 0)
mesh = SubResource("7")

[node name="ZFightA" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 2.0, 0)
mesh = SubResource("8")

[node name="ZFightB" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 2.001, 0)
mesh = SubResource("8")

[node name="MirroredProp" type="MeshInstance3D" parent="."]
transform = Transform3D(-1, 0, 0, 0, 1, 0, 0, 0, 1, 6, 0.5, 0)
mesh = SubResource("7")

[node name="AlphaClashQuad" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 10, 0.0, 0)
mesh = SubResource("9")

[node name="AlphaSortedQuad" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 14, 0.0, 0)
mesh = SubResource("10")

[node name="NoDepthQuad" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 18, 0.0, 0)
mesh = SubResource("11")

[node name="OpenCullDisabledWall" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 0, -1, 0, 1, 0, -14, 2.0, -4)
mesh = SubResource("12")

[node name="BulkProps" type="MultiMeshInstance3D" parent="."]
"""

CLEARANCE_SCENE = """[gd_scene format=3]

[sub_resource type="GDScript" id="1"]
script/source = "extends Node3D
func _ready():
	$BlockedPath.add_to_group('gdblood_clearance_path')
	$BlockedPath.set_meta('gdblood_clearance_radius', 0.35)
	$BlockedPath.set_meta('gdblood_clearance_height', 2.0)

	$VisualBlockedPath.add_to_group('gdblood_clearance_path')
	$VisualBlockedPath.set_meta('gdblood_clearance_radius', 0.35)
	$VisualBlockedPath.set_meta('gdblood_clearance_height', 2.0)

	$ClearPath.add_to_group('gdblood_clearance_path')
	$ClearPath.set_meta('gdblood_clearance_radius', 0.35)
	$ClearPath.set_meta('gdblood_clearance_height', 2.0)

	set_meta('gdblood_clearance_paths', [
		{'name': 'MetaClear', 'points': PackedVector3Array([Vector3(0, 0, -6), Vector3(10, 0, -6)]), 'radius': 0.35, 'height': 2.0},
		{'name': 'MetaBlocked', 'points': PackedVector3Array([Vector3(0, 0, 0), Vector3(10, 0, 0)]), 'radius': 0.35, 'height': 2.0},
	])

func move_pillar_clear():
	$ColliderPillar.position = Vector3(5, 1, 30)

func clearance_debug_summary() -> Dictionary:
	var dbg: Dictionary = get_tree().audit.collect_clearance_debug()
	var path_names: Array[String] = []
	for p in dbg['paths']:
		path_names.append(str(p['name']))
	var hit_nodes: Array[String] = []
	for h in dbg['hits']:
		hit_nodes.append(str(h['node']))
	return {
		'path_count': dbg['paths'].size(),
		'hit_count': dbg['hits'].size(),
		'path_names': path_names,
		'hit_nodes': hit_nodes,
	}
"

[sub_resource type="StandardMaterial3D" id="2"]
albedo_color = Color(0.5, 0.5, 0.55, 1)

[sub_resource type="BoxMesh" id="3"]
material = SubResource("2")
size = Vector3(30, 0.5, 30)

[sub_resource type="BoxShape3D" id="4"]
size = Vector3(30, 0.5, 30)

[sub_resource type="BoxMesh" id="5"]
material = SubResource("2")
size = Vector3(24, 6, 24)

[sub_resource type="BoxMesh" id="6"]
material = SubResource("2")
size = Vector3(0.8, 2.2, 0.8)

[sub_resource type="BoxShape3D" id="7"]
size = Vector3(0.8, 2.2, 0.8)

[sub_resource type="Curve3D" id="8"]
_data = {
"points": PackedVector3Array(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 10, 0, 0),
"tilts": PackedFloat32Array(0, 0)
}
point_count = 2

[sub_resource type="Curve3D" id="9"]
_data = {
"points": PackedVector3Array(0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 10, 0, 4),
"tilts": PackedFloat32Array(0, 0)
}
point_count = 2

[sub_resource type="Curve3D" id="10"]
_data = {
"points": PackedVector3Array(0, 0, 0, 0, 0, 0, 0, 0, -4, 0, 0, 0, 0, 0, 0, 10, 0, -4),
"tilts": PackedFloat32Array(0, 0)
}
point_count = 2

[node name="ClearanceStage" type="Node3D"]
script = SubResource("1")

[node name="Camera3D" type="Camera3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 5, 4, 14)

[node name="Floor" type="StaticBody3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 5, -0.25, 0)

[node name="Mesh" type="MeshInstance3D" parent="Floor"]
mesh = SubResource("3")

[node name="Shape" type="CollisionShape3D" parent="Floor"]
shape = SubResource("4")

[node name="EnclosingRoom" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 5, 3, 0)
mesh = SubResource("5")

[node name="ColliderPillar" type="StaticBody3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 5, 1.1, 0)

[node name="Mesh" type="MeshInstance3D" parent="ColliderPillar"]
mesh = SubResource("6")

[node name="Shape" type="CollisionShape3D" parent="ColliderPillar"]
shape = SubResource("7")

[node name="VisualPillar" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 6, 1.1, 4)
mesh = SubResource("6")

[node name="BlockedPath" type="Path3D" parent="."]
curve = SubResource("8")

[node name="VisualBlockedPath" type="Path3D" parent="."]
curve = SubResource("9")

[node name="ClearPath" type="Path3D" parent="."]
curve = SubResource("10")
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


def png_size(path: Path) -> tuple[int, int]:
    data = path.read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", f"{path} is not a valid PNG"
    w, h = struct.unpack(">II", data[16:24])
    return w, h


def setup_project(project: Path) -> None:
    project.mkdir(parents=True, exist_ok=True)
    (project / "project.godot").write_text(
        'config_version=5\n\n[application]\nconfig/name="AuditFixture"\nrun/main_scene="res://ui_audit_scene.tscn"\n'
        '[display]\nwindow/size/viewport_width=1152\nwindow/size/viewport_height=648\n',
        encoding="utf-8",
    )
    (project / "ui_audit_scene.tscn").write_text(UI_SCENE, encoding="utf-8")
    (project / "scene_audit_scene.tscn").write_text(SCENE_3D, encoding="utf-8")
    (project / "blank_scene.tscn").write_text(BLANK_SCENE, encoding="utf-8")
    (project / "geometry_audit_scene.tscn").write_text(GEOMETRY_SCENE, encoding="utf-8")
    (project / "clearance_audit_scene.tscn").write_text(CLEARANCE_SCENE, encoding="utf-8")


def main() -> int:
    project = WORK / "audit-fixture"
    setup_project(project)

    try:
        # ------------------------------------------------------------------
        # 1. UI audit + Filmstrip + Live-session Diff-shot
        # ------------------------------------------------------------------
        start = run_play(project, "start", "--max-fps", "30", "--size", "1152x648", "--scene", "res://ui_audit_scene.tscn")
        assert start.returncode == 0, f"play start failed:\n{start.stdout}\n{start.stderr}"

        # 1a. Plain text `ui-audit`
        ui_plain = run_play(project, "ui-audit")
        assert ui_plain.returncode == 0, f"ui-audit failed:\n{ui_plain.stdout}\n{ui_plain.stderr}"
        assert "overlapping_interactive" in ui_plain.stdout, ui_plain.stdout
        assert "text_clipped" in ui_plain.stdout, ui_plain.stdout
        assert "outside_viewport" in ui_plain.stdout, ui_plain.stdout
        assert "zero_size" in ui_plain.stdout, ui_plain.stdout
        assert "broken_focus_neighbor" in ui_plain.stdout, ui_plain.stdout

        # 1b. Structured JSON `ui-audit --json`
        ui_json_proc = run_play(project, "ui-audit", "--json")
        assert ui_json_proc.returncode == 0, ui_json_proc.stderr
        ui_ans = parse_last_json(ui_json_proc)
        ui_val = ui_ans["value"]
        findings = ui_val["findings"]
        assert ui_val["ok"] is False
        assert ui_val["viewport"] == [1152, 648]

        def has_finding(kind: str, node: str, **extra: object) -> bool:
            for f in findings:
                if f.get("kind") != kind or f.get("node") != node:
                    continue
                if all(f.get(k) == v for k, v in extra.items()):
                    return True
            return False

        assert has_finding("overlapping_interactive", "OverlapA", other="OverlapB") or has_finding("overlapping_interactive", "OverlapB", other="OverlapA"), findings
        assert has_finding("text_clipped", "ClippedLabel", clip_text=True), findings
        assert has_finding("text_clipped", "ClippedButton", clip_text=True), findings
        assert has_finding("text_clipped", "ClippedRich"), findings
        assert has_finding("text_clipped", "OverflowLineEdit", source="text"), f"LineEdit text overflow must trigger text_clipped: {findings}"
        assert has_finding("text_clipped", "OverflowPlaceholderEdit", source="placeholder"), f"LineEdit placeholder overflow must trigger text_clipped: {findings}"
        assert not has_finding("text_clipped", "GoodLineEdit"), f"fitting LineEdit must not false-positive: {findings}"
        assert not has_finding("text_clipped", "EllipsisClipLabel"), f"Label with clip_text + OVERRUN_TRIM_ELLIPSIS must not false-positive: {findings}"
        assert has_finding("text_clipped", "AutowrapClipLabel", clip_text=True), f"autowrap Label with unbreakable overflowing word and clip_text must trigger text_clipped: {findings}"
        assert has_finding("text_clipped", "CustomDrawCanvas", source="gdblood_text_boxes", box_index=1), f"gdblood_text_boxes overflow on Node2D must trigger text_clipped: {findings}"
        assert not has_finding("text_clipped", "CustomDrawCanvas", box_index=0), f"fitting gdblood_text_boxes entry must not false-positive: {findings}"
        assert not has_finding("text_clipped", "IgnoredDrawCanvas"), f"gdblood_audit_ignore must suppress gdblood_text_boxes: {findings}"
        assert has_finding("text_clipped", "BigSettingsLabel"), f"LabelSettings font_size=48 must trigger text_clipped: {findings}"
        assert not has_finding("text_clipped", "TinySettingsLabel"), f"LabelSettings font_size=8 must not false-positive: {findings}"
        assert not has_finding("text_clipped", "ScrollableRich"), "ScrollableRich must not be flagged as clipped"
        assert not any(
            f.get("kind") == "overlapping_interactive" and {f.get("node"), f.get("other")} == {"HudLayer/HudBtn", "ModalLayer/ModalBtn"}
            for f in findings
        ), f"overlapping buttons on separate CanvasLayers must not false-positive: {findings}"
        assert has_finding("outside_viewport", "OffscreenBtn", completely=True, severity="error"), findings
        assert has_finding("outside_viewport", "PartialBtn", completely=False, severity="warning"), findings
        assert not any(f.get("node", "").endswith("OffscreenRow") for f in findings), "ScrollContainer child must not trigger outside_viewport"
        assert has_finding("zero_size", "ZeroPanel"), findings
        assert has_finding("broken_focus_neighbor", "BadFocusBtn", property="focus_neighbor_right", severity="error"), findings
        assert has_finding("broken_focus_neighbor", "BadFocusBtn", property="focus_neighbor_bottom", severity="warning"), findings
        assert has_finding("empty_textures", "EmptyTex", severity="warning"), f"visible null TextureRect >4x4 must trigger empty_textures: {findings}"
        assert not has_finding("empty_textures", "TinyEmptyTex"), f"4x4 TextureRect must not trigger empty_textures: {findings}"
        assert not has_finding("empty_textures", "GoodTex"), f"assigned TextureRect must not trigger empty_textures: {findings}"
        assert not has_finding("empty_textures", "SelfFadedTex"), f"self_modulate.a=0 TextureRect must not trigger empty_textures: {findings}"
        assert not any("ClippedOut" in f.get("node", "") or "ClippedOut" in f.get("other", "") for f in findings), f"clipped-out controls under ClipPanel must not false-positive: {findings}"
        assert not any("OffscreenRowTex" in f.get("node", "") for f in findings), f"scrolled-off TextureRect inside ScrollContainer must not false-positive: {findings}"
        assert not any("Faded" in f.get("node", "") or "Faded" in f.get("other", "") for f in findings), f"modulate.a=0 subtree must not false-positive: {findings}"
        modals = ui_val.get("visible_modals", [])
        assert any(m.get("node") == "ActiveModal" for m in modals), f"expected ActiveModal in visible_modals: {modals}"
        assert not any(m.get("node") == "HiddenModal" for m in modals), f"HiddenModal must not appear in visible_modals: {modals}"
        assert not any(f.get("node") == "GoodButton" for f in findings), f"GoodButton false positive: {findings}"
        assert not any(f.get("node") == "GoodLabel" for f in findings), f"GoodLabel false positive: {findings}"
        print("ok: ui-audit (clip-rect propagation, modulate.a=0 exclusion, empty_textures, visible_modals, overlaps, clipped text, out-of-bounds, zero-size, focus neighbors)")

        # 1b2. Unified `gdblood play audit` (--ui, --scene, --errors, --fail-on error|warning, --json)
        # Emit a real runtime error first so the `errors` section captures it.
        err_call = run_play(project, "get $UiStage.trigger_error()")
        assert err_call.returncode == 0, err_call.stderr
        unified_proc = run_play(project, "audit", "--json")
        assert unified_proc.returncode == 0, f"unified audit failed:\n{unified_proc.stdout}\n{unified_proc.stderr}"
        unified_val = parse_last_json(unified_proc)["value"]
        assert unified_val["sections"] == ["ui", "scene", "errors"], unified_val
        assert "ui" in unified_val and "scene" in unified_val and "errors" in unified_val, unified_val
        assert any(f.get("section") == "ui" and f.get("kind") == "empty_textures" for f in unified_val["findings"]), unified_val["findings"]
        assert any(f.get("section") == "errors" and "audit test runtime error" in f.get("message", "") for f in unified_val["findings"]), unified_val["findings"]
        assert any(m.get("node") == "ActiveModal" for m in unified_val.get("visible_modals", [])), unified_val

        # `--fail-on error --json` must exit 1 AND still print full valid JSON!
        fail_err_proc = run_play(project, "audit", "--ui", "--fail-on", "error", "--json")
        assert fail_err_proc.returncode == 1, f"expected exit 1 from audit --fail-on error: {fail_err_proc.stdout}"
        fail_err_ans = parse_last_json(fail_err_proc)
        assert "audit failed" in fail_err_ans.get("error", ""), fail_err_ans
        assert fail_err_ans["value"]["counts"]["errors"] > 0, fail_err_ans

        # Clean node passes `--fail-on warning`, warning-only node passes `--fail-on error` and fails `--fail-on warning`.
        clean_audit = run_play(project, "audit", "GoodButton", "--ui", "--fail-on", "warning", "--json")
        assert clean_audit.returncode == 0, f"clean node audit failed:\n{clean_audit.stdout}\n{clean_audit.stderr}"
        assert parse_last_json(clean_audit)["value"]["ok"] is True

        warn_only_err = run_play(project, "audit", "EmptyTex", "--ui", "--fail-on", "error", "--json")
        assert warn_only_err.returncode == 0, f"warning-only node must pass --fail-on error:\n{warn_only_err.stdout}"
        warn_only_fail = run_play(project, "audit", "EmptyTex", "--ui", "--fail-on", "warning", "--json")
        assert warn_only_fail.returncode == 1, f"warning-only node must fail --fail-on warning:\n{warn_only_fail.stdout}"
        assert parse_last_json(warn_only_fail)["value"]["counts"]["warnings"] == 1
        print("ok: unified audit (--ui/--scene/--errors, --fail-on error|warning + valid JSON)")

        # 1b3. Filtered `look` and `tree` (--interactive, --filter, --max-depth; default unchanged)
        look_default = run_play(project, "look", "--json")
        assert look_default.returncode == 0, look_default.stderr
        look_def_lines = parse_last_json(look_default)["value"]
        assert any("GoodButton" in ln for ln in look_def_lines) and any("GoodLabel" in ln for ln in look_def_lines), look_def_lines

        look_inter = run_play(project, "look", "--interactive", "--json")
        assert look_inter.returncode == 0, look_inter.stderr
        look_inter_lines = parse_last_json(look_inter)["value"]
        assert any("GoodButton" in ln for ln in look_inter_lines), look_inter_lines
        assert not any("GoodLabel" in ln for ln in look_inter_lines), f"--interactive must exclude Label: {look_inter_lines}"

        look_filt = run_play(project, "look", "--filter", "score", "--json")
        assert look_filt.returncode == 0, look_filt.stderr
        look_filt_lines = parse_last_json(look_filt)["value"]
        assert any("GoodLabel" in ln for ln in look_filt_lines), look_filt_lines
        assert not any("GoodButton" in ln for ln in look_filt_lines), f"--filter score must exclude GoodButton: {look_filt_lines}"

        look_combo = run_play(project, "look", "--interactive", "--filter", "play", "--json")
        assert look_combo.returncode == 0, look_combo.stderr
        look_combo_lines = parse_last_json(look_combo)["value"]
        assert any("GoodButton" in ln for ln in look_combo_lines), look_combo_lines
        assert not any("OverlapA" in ln or "GoodLabel" in ln for ln in look_combo_lines), look_combo_lines

        look_depth = run_play(project, "look", "--max-depth", "1", "--json")
        assert look_depth.returncode == 0, look_depth.stderr
        look_depth_lines = parse_last_json(look_depth)["value"]
        assert any("GoodButton" in ln for ln in look_depth_lines), look_depth_lines
        assert not any("Row1" in ln for ln in look_depth_lines), f"--max-depth 1 must exclude deep Scroll/Rows/Row1: {look_depth_lines}"

        tree_depth = run_play(project, "tree", "UiStage", "--max-depth", "1")
        assert tree_depth.returncode == 0, tree_depth.stderr
        assert "GoodButton" in tree_depth.stdout and "Scroll" in tree_depth.stdout, tree_depth.stdout
        assert "Row1" not in tree_depth.stdout, f"tree --max-depth 1 must exclude grandchildren:\n{tree_depth.stdout}"

        tree_filt = run_play(project, "tree", "UiStage", "--interactive", "--filter", "play", "--json")
        assert tree_filt.returncode == 0, tree_filt.stderr
        tree_filt_str = json.dumps(parse_last_json(tree_filt)["value"])
        assert "GoodButton" in tree_filt_str, tree_filt_str
        assert "GoodLabel" not in tree_filt_str and "OverlapA" not in tree_filt_str, tree_filt_str
        print("ok: filtered look and tree (--interactive, --filter, --max-depth)")

        # 1c. Filmstrip contact sheet (3x2 grid for 6 shots over 30 frames)
        strip6 = project / "strip6.png"
        fs_proc = run_play(project, "filmstrip", "strip6.png", "--frames", "30", "--shots", "6", "--json")
        assert fs_proc.returncode == 0, f"filmstrip failed:\n{fs_proc.stdout}\n{fs_proc.stderr}"
        fs_val = parse_last_json(fs_proc)["value"]
        assert strip6.is_file() and strip6.stat().st_size > 1000
        sw, sh = png_size(strip6)
        assert sw == fs_val["width"] and sh == fs_val["height"]
        assert fs_val["cols"] == 3 and fs_val["rows"] == 2
        assert fs_val["frames_stepped"] == 30
        assert len(fs_val["shots"]) == 6
        assert fs_val["shots"][0]["offset_frames"] == 0 and fs_val["shots"][-1]["offset_frames"] == 30

        # Filmstrip 2x2 grid for 4 shots
        strip4 = project / "strip4.png"
        fs4_proc = run_play(project, "filmstrip", "strip4.png", "--frames", "12", "--shots", "4", "--json")
        assert fs4_proc.returncode == 0, fs4_proc.stderr
        fs4_val = parse_last_json(fs4_proc)["value"]
        assert strip4.is_file()
        assert fs4_val["cols"] == 2 and fs4_val["rows"] == 2
        assert fs4_val["frames_stepped"] == 12
        print(f"ok: filmstrip ({sw}x{sh} 3x2 sheet + 2x2 sheet)")

        # 1d. Live-session diff-shot (identical + moved + --out + --expect-same)
        shot_a = project / "shot_a.png"
        shot_a2 = project / "shot_a2.png"
        shot_b = project / "shot_b.png"
        diff_live = project / "diff_live.png"
        assert run_play(project, "shot shot_a.png", "shot shot_a2.png", "step 15", "shot shot_b.png").returncode == 0
        assert shot_a.is_file() and shot_a2.is_file() and shot_b.is_file()

        same_proc = run_play(project, "diff-shot", "shot_a.png", "shot_a2.png", "--expect-same", "--json")
        assert same_proc.returncode == 0, f"identical diff-shot failed:\n{same_proc.stdout}\n{same_proc.stderr}"
        same_val = parse_last_json(same_proc)["value"]
        assert same_val["same"] is True and same_val["changed_pixels"] == 0 and same_val["bbox"] is None

        diff_proc = run_play(project, "diff-shot", "shot_a.png", "shot_b.png", "--out", "diff_live.png", "--json")
        assert diff_proc.returncode == 0, f"diff-shot failed:\n{diff_proc.stdout}\n{diff_proc.stderr}"
        diff_val = parse_last_json(diff_proc)["value"]
        assert diff_val["same"] is False
        assert diff_val["changed_pixels"] > 500, diff_val
        assert diff_val["changed_percent"] > 0.0
        assert isinstance(diff_val["bbox"], dict) and diff_val["bbox"]["width"] > 0 and diff_val["bbox"]["height"] > 0
        assert diff_live.is_file() and png_size(diff_live) == (1152, 648)

        expect_fail = run_play(project, "diff-shot", "shot_a.png", "shot_b.png", "--expect-same", "--json")
        assert expect_fail.returncode == 1, f"expected exit 1 with --expect-same on different PNGs: {expect_fail.stdout}"
        fail_ans = parse_last_json(expect_fail)
        assert "images differ" in fail_ans.get("error", ""), fail_ans
        assert fail_ans["value"]["changed_pixels"] == diff_val["changed_pixels"]
        print(f"ok: live diff-shot ({diff_val['changed_pixels']} changed px, bbox={diff_val['bbox']})")

        # 1e. Live-session `gdblood play zoom` (crop, clamped crop, --from-diff changed, --from-diff identical)
        zoom_live = project / "zoom_live.png"
        zl_proc = run_play(project, "zoom", "shot_a.png", "60x40+20+20", "--scale", "3", "--out", "zoom_live.png", "--json")
        assert zl_proc.returncode == 0, f"live zoom failed:\n{zl_proc.stdout}\n{zl_proc.stderr}"
        zl_val = parse_last_json(zl_proc)["value"]
        assert zl_val["mode"] == "crop" and zl_val["clamped"] is False and zl_val["scale"] == 3
        assert zoom_live.is_file() and png_size(zoom_live) == (180, 120)

        zoom_clamped = project / "zoom_clamped.png"
        zc_proc = run_play(project, "zoom", "shot_a.png", "200x200+1100+600", "--scale", "2", "--out", "zoom_clamped.png", "--json")
        assert zc_proc.returncode == 0, f"clamped zoom failed:\n{zc_proc.stdout}\n{zc_proc.stderr}"
        zc_val = parse_last_json(zc_proc)["value"]
        assert zc_val["clamped"] is True and zc_val["crop"] == {"x": 1100, "y": 600, "width": 52, "height": 48}, zc_val
        assert zoom_clamped.is_file() and png_size(zoom_clamped) == (104, 96)

        zoom_diff_live = project / "zoom_diff_live.png"
        zdl_proc = run_play(project, "zoom", "--from-diff", "shot_a.png", "shot_b.png", "--pad", "8", "--scale", "2", "--out", "zoom_diff_live.png", "--json")
        assert zdl_proc.returncode == 0, f"live zoom --from-diff failed:\n{zdl_proc.stdout}\n{zdl_proc.stderr}"
        zdl_val = parse_last_json(zdl_proc)["value"]
        assert zdl_val["mode"] == "from_diff" and zdl_val["same"] is False and zdl_val["written"] is True
        assert zdl_val["layout"] == "side_by_side" and zdl_val["bbox"] == diff_val["bbox"], zdl_val
        assert zoom_diff_live.is_file() and png_size(zoom_diff_live) == (zdl_val["width"], zdl_val["height"])

        zoom_same = project / "zoom_same.png"
        zs_proc = run_play(project, "zoom", "--from-diff", "shot_a.png", "shot_a2.png", "--out", "zoom_same.png", "--json")
        assert zs_proc.returncode == 0, f"identical zoom --from-diff failed:\n{zs_proc.stdout}\n{zs_proc.stderr}"
        zs_val = parse_last_json(zs_proc)["value"]
        assert zs_val["same"] is True and zs_val["written"] is False and not zoom_same.exists(), zs_val
        print(f"ok: live zoom (crop 180x120, clamped 104x96, from-diff {zdl_val['width']}x{zdl_val['height']}, identical same=true)")

        # Stop game so standalone diff-shot & zoom exercise the no-session headless Godot path!
        assert run_play(project, "stop").returncode == 0

        # ------------------------------------------------------------------
        # 2. Standalone diff-shot (no running game, works outside project too)
        # ------------------------------------------------------------------
        outside_dir = WORK / "outside-project"
        outside_dir.mkdir(parents=True, exist_ok=True)
        diff_standalone = outside_dir / "diff_standalone.png"

        st_diff = run_play(outside_dir, "diff-shot", str(shot_a), str(shot_b), "--out", str(diff_standalone), "--json")
        assert st_diff.returncode == 0, f"standalone diff-shot failed:\n{st_diff.stdout}\n{st_diff.stderr}"
        st_val = parse_last_json(st_diff)["value"]
        assert st_val["changed_pixels"] == diff_val["changed_pixels"]
        assert st_val["bbox"] == diff_val["bbox"]
        assert diff_standalone.is_file() and png_size(diff_standalone) == (1152, 648)

        st_expect_fail = run_play(outside_dir, "diff-shot", str(shot_a), str(shot_b), "--expect-same", "--json")
        assert st_expect_fail.returncode == 1
        assert "images differ" in parse_last_json(st_expect_fail).get("error", "")

        st_expect_ok = run_play(outside_dir, "diff-shot", str(shot_a), str(shot_a2), "--expect-same", "--json")
        assert st_expect_ok.returncode == 0
        assert parse_last_json(st_expect_ok)["value"]["same"] is True

        # Quoted single-arg `"diff-shot ..."` outside a project must also work without booting a game!
        st_quoted = run_play(outside_dir, f'diff-shot "{shot_a}" "{shot_b}" --expect-same', "--json")
        assert st_quoted.returncode == 1, f"quoted diff-shot failed unexpectedly: {st_quoted.stdout}\n{st_quoted.stderr}"
        assert "images differ" in parse_last_json(st_quoted).get("error", "")

        # Standalone `zoom` (no running game, outside project; crop + --from-diff + quoted)
        zoom_st = outside_dir / "zoom_st.png"
        zst = run_play(outside_dir, "zoom", str(shot_a), "60x40+20+20", "--scale", "3", "--out", str(zoom_st), "--json")
        assert zst.returncode == 0, f"standalone zoom failed:\n{zst.stdout}\n{zst.stderr}"
        assert zoom_st.is_file() and png_size(zoom_st) == (180, 120)

        zoom_st_diff = outside_dir / "zoom_st_diff.png"
        zstd = run_play(outside_dir, "zoom", "--from-diff", str(shot_a), str(shot_b), "--pad", "8", "--scale", "2", "--out", str(zoom_st_diff), "--json")
        assert zstd.returncode == 0, f"standalone zoom --from-diff failed:\n{zstd.stdout}\n{zstd.stderr}"
        zstd_val = parse_last_json(zstd)["value"]
        assert zstd_val["width"] == zdl_val["width"] and zstd_val["height"] == zdl_val["height"]
        assert zoom_st_diff.is_file() and png_size(zoom_st_diff) == (zstd_val["width"], zstd_val["height"])

        zoom_st_quoted = outside_dir / "zoom_st_quoted.png"
        zstq = run_play(outside_dir, f'zoom "{shot_a}" 30x20+10+10 --scale 2 --out "{zoom_st_quoted}"', "--json")
        assert zstq.returncode == 0, f"quoted standalone zoom failed:\n{zstq.stdout}\n{zstq.stderr}"
        assert zoom_st_quoted.is_file() and png_size(zoom_st_quoted) == (60, 40)

        # Isolated standalone binary (no repo checkout, GDBLOOD_FOLDER unset) exercises embedded fallback scripts!
        cli_bin = ROOT / "pkg/gdblood_cli/.gdblood/gdblood"
        if cli_bin.is_file():
            import shutil
            iso_dir = WORK / "isolated-release-bin"
            iso_dir.mkdir(parents=True, exist_ok=True)
            iso_bin = iso_dir / "gdblood"
            shutil.copy2(cli_bin, iso_bin)
            iso_env = {k: v for k, v in os.environ.items() if k != "GDBLOOD_FOLDER"}
            iso_diff_png = iso_dir / "iso_diff.png"
            iso_run = subprocess.run(
                [str(iso_bin), "play", "diff-shot", str(shot_a), str(shot_b), "--out", str(iso_diff_png), "--json"],
                cwd=outside_dir,
                env=iso_env,
                capture_output=True,
                text=True,
                timeout=120,
            )
            assert iso_run.returncode == 0, f"isolated binary diff-shot failed:\n{iso_run.stdout}\n{iso_run.stderr}"
            iso_val = parse_last_json(iso_run)["value"]
            assert iso_val["changed_pixels"] == diff_val["changed_pixels"]
            assert iso_val["bbox"] == diff_val["bbox"]
            assert iso_diff_png.is_file() and png_size(iso_diff_png) == (1152, 648)

            iso_quoted = subprocess.run(
                [str(iso_bin), "play", f'diff-shot "{shot_a}" "{shot_a2}" --expect-same', "--json"],
                cwd=outside_dir,
                env=iso_env,
                capture_output=True,
                text=True,
                timeout=120,
            )
            assert iso_quoted.returncode == 0, f"isolated binary quoted diff-shot failed:\n{iso_quoted.stdout}\n{iso_quoted.stderr}"
            assert parse_last_json(iso_quoted)["value"]["same"] is True

            iso_zoom_crop = iso_dir / "iso_zoom_crop.png"
            iso_zc = subprocess.run(
                [str(iso_bin), "play", "zoom", str(shot_a), "60x40+20+20", "--scale", "3", "--out", str(iso_zoom_crop), "--json"],
                cwd=outside_dir,
                env=iso_env,
                capture_output=True,
                text=True,
                timeout=120,
            )
            assert iso_zc.returncode == 0, f"isolated binary zoom crop failed:\n{iso_zc.stdout}\n{iso_zc.stderr}"
            assert iso_zoom_crop.is_file() and png_size(iso_zoom_crop) == (180, 120)

            iso_zoom_diff = iso_dir / "iso_zoom_diff.png"
            iso_zd = subprocess.run(
                [str(iso_bin), "play", "zoom", "--from-diff", str(shot_a), str(shot_b), "--pad", "8", "--scale", "2", "--out", str(iso_zoom_diff), "--json"],
                cwd=outside_dir,
                env=iso_env,
                capture_output=True,
                text=True,
                timeout=120,
            )
            assert iso_zd.returncode == 0, f"isolated binary zoom --from-diff failed:\n{iso_zd.stdout}\n{iso_zd.stderr}"
            iso_zd_val = parse_last_json(iso_zd)["value"]
            assert iso_zd_val["width"] == zdl_val["width"] and iso_zd_val["height"] == zdl_val["height"]
            assert iso_zoom_diff.is_file() and png_size(iso_zoom_diff) == (iso_zd_val["width"], iso_zd_val["height"])

            iso_zoom_same = iso_dir / "iso_zoom_same.png"
            iso_zs = subprocess.run(
                [str(iso_bin), "play", "zoom", "--from-diff", str(shot_a), str(shot_a2), "--out", str(iso_zoom_same), "--json"],
                cwd=outside_dir,
                env=iso_env,
                capture_output=True,
                text=True,
                timeout=120,
            )
            assert iso_zs.returncode == 0, f"isolated binary zoom --from-diff same failed:\n{iso_zs.stdout}\n{iso_zs.stderr}"
            assert parse_last_json(iso_zs)["value"]["same"] is True and not iso_zoom_same.exists()
        print("ok: standalone + quoted + isolated-binary diff-shot & zoom (crop, --from-diff, identical)")

        # ------------------------------------------------------------------
        # 3. Scene audit (3D/2D transforms, missing mesh/material, z-fighting, runaway count)
        # ------------------------------------------------------------------
        start3d = run_play(project, "start", "--max-fps", "30", "--size", "1152x648", "--scene", "res://scene_audit_scene.tscn")
        assert start3d.returncode == 0, f"3D play start failed:\n{start3d.stdout}\n{start3d.stderr}"

        sa_proc = run_play(project, "scene-audit --max-nodes 5", "--json")
        assert sa_proc.returncode == 0, f"scene-audit failed:\n{sa_proc.stdout}\n{sa_proc.stderr}"
        sa_val = parse_last_json(sa_proc)["value"]
        sfindings = sa_val["findings"]

        def has_sfinding(kind: str, node: str | None = None, **extra: object) -> bool:
            for f in sfindings:
                if f.get("kind") != kind:
                    continue
                if node is not None and f.get("node") != node:
                    continue
                if all(f.get(k) == v for k, v in extra.items()):
                    return True
            return False

        assert has_sfinding("invalid_transform", "NanNode3D", severity="error"), sfindings
        assert has_sfinding("invalid_transform", "InfNode2D", severity="error"), sfindings
        assert has_sfinding("invalid_transform", "FlatNode3D", severity="warning"), sfindings
        assert has_sfinding("missing_mesh", "NoMesh", severity="warning"), sfindings
        assert has_sfinding("missing_material", "NoMat", severity="warning"), sfindings
        assert has_sfinding("z_fighting", "DecalA", other="DecalB") or has_sfinding("z_fighting", "DecalB", other="DecalA"), sfindings
        assert not (has_sfinding("z_fighting", "GoodBox", other="AdjacentBox") or has_sfinding("z_fighting", "AdjacentBox", other="GoodBox")), "adjacent cubes must not false-positive as z-fighting"
        assert has_sfinding("runaway_node_count"), sfindings
        assert not has_sfinding("blank_viewport"), f"lit 3D scene must not trigger blank_viewport: {sfindings}"

        # Backwards-compatible `--ignore z_fighting_candidate` alias suppresses `z_fighting` too.
        ign_zf_proc = run_play(project, "scene-audit --ignore z_fighting_candidate --max-nodes 50", "--json")
        assert ign_zf_proc.returncode == 0, ign_zf_proc.stderr
        ign_zf_findings = parse_last_json(ign_zf_proc)["value"]["findings"]
        assert not any(f.get("kind") == "z_fighting" for f in ign_zf_findings), ign_zf_findings

        # Node name with space in `scene-audit`
        space_proc = run_play(project, 'scene-audit "My Props" --max-nodes 50', "--json")
        assert space_proc.returncode == 0, f"scene-audit with spaced node name failed:\n{space_proc.stdout}\n{space_proc.stderr}"
        space_val = parse_last_json(space_proc)["value"]
        assert any(f.get("kind") == "missing_mesh" and f.get("node") == "My Props/PropNoMesh" for f in space_val["findings"]), space_val
        print("ok: scene-audit (NaN/Inf 3D+2D, zero scale, missing mesh/material, z-fighting, runaway node count, spaced node name)")

        # ------------------------------------------------------------------
        # 3b. Spatial-hash 3D geometry hygiene (`audit --geometry`) + 10k-mesh scale test
        # ------------------------------------------------------------------
        start_geo = run_play(project, "start", "--headless", "--max-fps", "30", "--scene", "res://geometry_audit_scene.tscn")
        assert start_geo.returncode == 0, f"geometry play start failed:\n{start_geo.stdout}\n{start_geo.stderr}"

        geo_proc = run_play(project, "audit --geometry --fail-on error", "--json")
        assert geo_proc.returncode == 0, f"mirrored_scale/warnings must NEVER fail --fail-on error:\n{geo_proc.stdout}\n{geo_proc.stderr}"
        geo_val = parse_last_json(geo_proc)["value"]
        assert geo_val["sections"] == ["geometry"], geo_val
        gfindings = geo_val["findings"]
        geo_sec = geo_val["geometry"]
        assert geo_sec["large_mesh_count"] >= 1, f"500m TerrainFloor must route to large_meshes: {geo_sec}"
        assert geo_sec["multimesh_instances"] == 2000, f"BulkProps must cap at 2000 audited instances: {geo_sec}"

        def has_gfinding(kind: str, node: str | None = None, **extra: object) -> bool:
            for f in gfindings:
                if f.get("kind") != kind:
                    continue
                if node is not None and f.get("node") != node:
                    continue
                if all(f.get(k) == v for k, v in extra.items()):
                    return True
            return False

        assert has_gfinding("duplicate_mesh", "DupPropA", other="DupPropB", severity="warning") or has_gfinding("duplicate_mesh", "DupPropB", other="DupPropA", severity="warning"), gfindings
        assert not any(f.get("kind") == "z_fighting" and {f.get("node"), f.get("other")} == {"DupPropA", "DupPropB"} for f in gfindings), "exact duplicate must not double-report z_fighting"
        assert not any(f.get("node") in ("IgnoredDupA", "IgnoredDupB") or f.get("other") in ("IgnoredDupA", "IgnoredDupB") for f in gfindings), f"gdblood_audit_ignore must suppress IgnoredDupB: {gfindings}"
        assert has_gfinding("z_fighting", "ZFightA", other="ZFightB", severity="warning") or has_gfinding("z_fighting", "ZFightB", other="ZFightA", severity="warning"), gfindings
        assert has_gfinding("mirrored_scale", "MirroredProp"), gfindings
        for f in gfindings:
            if f.get("kind") == "mirrored_scale":
                assert f.get("severity") != "error", f"mirrored_scale must NEVER be severity=error: {f}"
        assert has_gfinding("alpha_opaque_clash", "AlphaClashQuad", other="TerrainFloor", severity="warning"), gfindings
        assert not any(f.get("node") == "AlphaSortedQuad" or f.get("other") == "AlphaSortedQuad" for f in gfindings), f"render_priority!=0 must skip alpha_opaque_clash/z_fighting: {gfindings}"
        assert not any(f.get("node") == "NoDepthQuad" or f.get("other") == "NoDepthQuad" for f in gfindings), f"NO_DEPTH_TEST must skip alpha_opaque_clash/z_fighting: {gfindings}"
        assert not any(f.get("node") == "OpenCullDisabledWall" or f.get("other") == "OpenCullDisabledWall" for f in gfindings), f"open CULL_DISABLED mesh must not false-positive: {gfindings}"
        assert has_gfinding("multimesh_capped", "BulkProps", severity="info"), gfindings
        assert has_gfinding("duplicate_mesh", "BulkProps[0]", other="BulkProps[1]") or has_gfinding("duplicate_mesh", "BulkProps[1]", other="BulkProps[0]"), gfindings

        # Default `audit` (no `--geometry` flag) runs the spatial-hash geometry checks under `scene` too!
        def_geo_proc = run_play(project, "audit --fail-on error", "--json")
        assert def_geo_proc.returncode == 0, f"default audit on geometry scene must pass --fail-on error:\n{def_geo_proc.stdout}"
        def_geo_val = parse_last_json(def_geo_proc)["value"]
        assert def_geo_val["sections"] == ["ui", "scene", "errors"], def_geo_val
        def_geo_kinds = {f.get("kind") for f in def_geo_val["findings"]}
        assert {"duplicate_mesh", "z_fighting", "mirrored_scale", "alpha_opaque_clash", "multimesh_capped"}.issubset(def_geo_kinds), def_geo_val["findings"]

        # Ignoring all warning kinds leaves only the `info` note, which must PASS `--fail-on warning`!
        geo_ign = run_play(project, "audit --geometry --ignore duplicate_mesh,z_fighting,mirrored_scale,alpha_opaque_clash --fail-on warning", "--json")
        assert geo_ign.returncode == 0, f"info-only multimesh_capped must not fail --fail-on warning:\n{geo_ign.stdout}"
        geo_ign_val = parse_last_json(geo_ign)["value"]
        assert geo_ign_val["ok"] is True and geo_ign_val["counts"]["infos"] == 1 and geo_ign_val["counts"]["warnings"] == 0, geo_ign_val

        # Scale benchmark: add 10,000 more MultiMesh instances (total >12,000 audited entries + 500m terrain).
        assert run_play(project, "get $GeoStage.spawn_ten_thousand()").returncode == 0
        geo_10k = run_play(project, "audit --geometry", "--json")
        assert geo_10k.returncode == 0, geo_10k.stderr
        geo_10k_sec = parse_last_json(geo_10k)["value"]["geometry"]
        assert geo_10k_sec["mesh_count"] >= 12000, geo_10k_sec
        assert geo_10k_sec["elapsed_ms"] < 500.0, f"12k spatial-hash audit exceeded budget: {geo_10k_sec}"
        print(f"ok: audit --geometry (duplicate_mesh, z_fighting, mirrored_scale!=error, alpha_opaque_clash + render_priority/no_depth_test skips, 500m terrain large_meshes, MultiMesh cap, {geo_10k_sec['mesh_count']} meshes in {geo_10k_sec['elapsed_ms']} ms)")

        # ------------------------------------------------------------------
        # 3c. Generic 3D shape-sweep clearance (`audit --clearance` + `collect_clearance_debug`)
        # ------------------------------------------------------------------
        start_clr = run_play(project, "start", "--headless", "--max-fps", "30", "--scene", "res://clearance_audit_scene.tscn")
        assert start_clr.returncode == 0, f"clearance play start failed:\n{start_clr.stdout}\n{start_clr.stderr}"

        clr_proc = run_play(project, "audit --clearance", "--json")
        assert clr_proc.returncode == 0, f"audit --clearance failed:\n{clr_proc.stdout}\n{clr_proc.stderr}"
        clr_val = parse_last_json(clr_proc)["value"]
        assert clr_val["sections"] == ["clearance"], clr_val
        assert clr_val["clearance"]["path_count"] == 5, clr_val["clearance"]
        cfindings = clr_val["findings"]

        def has_cfinding(path_name: str, node: str, **extra: object) -> bool:
            for f in cfindings:
                if f.get("kind") != "clearance_blocked" or f.get("path") != path_name or f.get("node") != node:
                    continue
                if all(f.get(k) == v for k, v in extra.items()):
                    return True
            return False

        assert has_cfinding("BlockedPath", "ColliderPillar", source="physics", severity="error"), cfindings
        assert has_cfinding("VisualBlockedPath", "VisualPillar", source="mesh_aabb", severity="error"), cfindings
        assert has_cfinding("MetaBlocked", "ColliderPillar", source="physics", severity="error"), cfindings
        assert not any(f.get("path") in ("ClearPath", "MetaClear") for f in cfindings), f"clear paths inside EnclosingRoom must not false-hit: {cfindings}"
        assert not any(f.get("node") == "EnclosingRoom" for f in cfindings), f"enclosing room mesh must never trigger clearance hit: {cfindings}"
        assert not any(f.get("node") == "Floor" for f in cfindings), f"floor below capsule must never trigger clearance hit: {cfindings}"
        for f in cfindings:
            assert "x" in f and "y" in f and "z" in f and "distance" in f and "path" in f and "node" in f, f
            if f.get("path") == "BlockedPath":
                assert 3.8 <= float(f["distance"]) <= 4.7, f"unexpected hit distance on BlockedPath: {f}"

        # `--fail-on error` fails while blocked, and `--ignore clearance_blocked` passes.
        clr_fail = run_play(project, "audit --clearance --fail-on error", "--json")
        assert clr_fail.returncode == 1, f"blocked clearance must fail --fail-on error: {clr_fail.stdout}"
        clr_ign = run_play(project, "audit --clearance --ignore clearance_blocked --fail-on error", "--json")
        assert clr_ign.returncode == 0, f"ignored clearance must pass: {clr_ign.stdout}"

        # `collect_clearance_debug()` exposes `{paths, hits}` cleanly for Track 3 `overlay clearance`.
        dbg_proc = run_play(project, "get $ClearanceStage.clearance_debug_summary()", "--json")
        assert dbg_proc.returncode == 0, dbg_proc.stderr
        dbg_val = parse_last_json(dbg_proc)["value"]
        assert dbg_val["path_count"] == 5 and dbg_val["hit_count"] == 3, dbg_val
        assert "ColliderPillar" in dbg_val["hit_nodes"] and "VisualPillar" in dbg_val["hit_nodes"], dbg_val

        # Moving ColliderPillar out of the way syncs immediately before sweep!
        assert run_play(project, "get $ClearanceStage.move_pillar_clear()").returncode == 0
        clr_after = parse_last_json(run_play(project, "audit --clearance", "--json"))["value"]
        assert not any(f.get("node") == "ColliderPillar" for f in clr_after["findings"]), clr_after["findings"]
        assert any(f.get("path") == "VisualBlockedPath" and f.get("node") == "VisualPillar" for f in clr_after["findings"]), clr_after["findings"]
        print("ok: audit --clearance (Path3D + gdblood_clearance_paths, physics CapsuleShape3D sweep, mesh-AABB fallback, enclosing-room skip, same-frame sync, collect_clearance_debug)")

        # ------------------------------------------------------------------
        # 4. Scene audit blank/all-black viewport detection
        # ------------------------------------------------------------------
        start_blank = run_play(project, "start", "--max-fps", "30", "--size", "640x360", "--scene", "res://blank_scene.tscn")
        assert start_blank.returncode == 0, f"blank play start failed:\n{start_blank.stdout}\n{start_blank.stderr}"

        blank_proc = run_play(project, "scene-audit", "--json")
        assert blank_proc.returncode == 0, blank_proc.stderr
        blank_val = parse_last_json(blank_proc)["value"]
        assert any(f.get("kind") == "blank_viewport" for f in blank_val["findings"]), blank_val
        print("ok: scene-audit blank_viewport detection")
    finally:
        run_play(project, "stop")

    print("ok: play visual audit, filmstrip, and diff-shot")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
