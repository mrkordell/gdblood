#!/usr/bin/env python3
"""End-to-end tests for v0.4.0 Track 1 Unified Session Core (`play_handles.gd`):
  - Stable `@N` session handles across commands, freed-node errors, and duplicate-label targeting
  - `@N` targeting in `click`, `press`, `hover`, `type`, `drag`, `get`, `tree`, `say --at`
  - Composite Panel-as-Button `words_of` (excluding hidden/active children) and `is_active`
  - Masked `LineEdit.secret` in `look`, `words_of`, and `changed`
  - Smart settle (`moving`/`known`/`by_itself`) not stalling on ambient clocks + `only_by_itself` note
  - Strict GDScript `treat_warnings_as_errors=true` immunity across all injected `godot_tools/*.gd`

Usage: python3 scripts/play_handles_test.py WORK_FOLDER
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORK = Path(sys.argv[1]).resolve()
GDBLOOD = ROOT / "gdblood"

STRICT_PROJECT_GODOT = """config_version=5

[application]
config/name="HandlesFixture"
run/main_scene="res://handles_scene.tscn"

[display]
window/size/viewport_width=1152
window/size/viewport_height=648

[debug]
gdscript/warnings/enable=true
gdscript/warnings/treat_warnings_as_errors=true
gdscript/warnings/untyped_declaration=2
gdscript/warnings/inferred_declaration=2
gdscript/warnings/unsafe_property_access=2
gdscript/warnings/unsafe_method_access=2
gdscript/warnings/unsafe_cast=2
gdscript/warnings/unsafe_call_argument=2
gdscript/warnings/return_value_discarded=2
gdscript/warnings/integer_division=2
gdscript/warnings/narrowing_conversion=2
gdscript/warnings/unused_parameter=2
gdscript/warnings/unused_variable=2
gdscript/warnings/unused_signal=2
gdscript/warnings/unused_private_class_variable=2
gdscript/warnings/redundant_await=2
gdscript/warnings/standalone_ternary=2
gdscript/warnings/shadowed_variable=2
gdscript/warnings/shadowed_variable_base_class=2
gdscript/warnings/shadowed_global_identifier=2
gdscript/warnings/int_as_enum_without_cast=2
gdscript/warnings/int_as_enum_without_match=2
gdscript/warnings/incompatible_ternary=2
gdscript/warnings/confusable_local_declaration=2
gdscript/warnings/confusable_local_usage=2
"""

MAIN_SCRIPT = """extends Control

var last_clicked: String = ""
var card_clicks: int = 0
var dropped: String = ""
var _ticks: int = 0
var settle_result: Dictionary = {}
var _detached: Node = null


func _ready() -> void:
	var btn_a: Button = $RowA/Buy
	var btn_b: Button = $RowB/Buy
	var composite: Button = $CompositeBtn
	var noop: Button = $NoOp
	var temp_btn: Button = $TempBtn
	var card: PanelContainer = $CustomCard
	var _e1: int = btn_a.pressed.connect(func() -> void:
		last_clicked = "RowA"
		($Status as Label).text = "Bought RowA"
	)
	var _e2: int = btn_b.pressed.connect(func() -> void:
		last_clicked = "RowB"
		($Status as Label).text = "Bought RowB"
	)
	var _e3: int = composite.pressed.connect(func() -> void:
		last_clicked = "Composite"
		($Status as Label).text = "Forged Sword"
	)
	var _e4: int = noop.pressed.connect(func() -> void:
		pass
	)
	var _e5: int = temp_btn.pressed.connect(func() -> void:
		temp_btn.queue_free()
	)
	var _e6: Error = card.connect("card_pressed", func() -> void:
		card_clicks += 1
		($Status as Label).text = "Card Clicked"
	)
	var _e7: Error = ($DragDst as ColorRect).connect("item_dropped", func(item: String) -> void:
		dropped = item
	)


func _process(_delta: float) -> void:
	_ticks += 1
	($ClockLabel as Label).text = "Tick %d" % _ticks


func remove_temp() -> void:
	if has_node("TempBtn"):
		get_node("TempBtn").free()


func detach_node() -> void:
	if has_node("DetachBtn"):
		_detached = get_node("DetachBtn")
		remove_child(_detached)


func _exit_tree() -> void:
	if _detached != null and is_instance_valid(_detached):
		_detached.free()
		_detached = null


func check_invalid_handles() -> Array[bool]:
	var tree_ref: SceneTree = get_tree()
	var handles_val: Variant = tree_ref.get("handles")
	var out: Array[bool] = []
	if handles_val is Object:
		var h: Object = handles_val
		for tok: String in ["@", "@0", "@-1", "@abc", "@1foo"]:
			var res: Variant = h.call("is_handle", tok)
			out.append(res is bool and res == true)
	return out


func run_smart_settle() -> void:
	settle_result = {}
	var tree_ref: SceneTree = get_tree()
	var handles_val: Variant = tree_ref.get("handles")
	if handles_val is Object:
		var handles_obj: Object = handles_val
		var res: Variant = await handles_obj.call("settle", 8, 2)
		if res is Dictionary:
			settle_result = res
"""

CARD_SCRIPT = """extends PanelContainer

signal card_pressed


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and (event as InputEventMouseButton).pressed:
		card_pressed.emit()
"""

DRAG_SRC_SCRIPT = """extends ColorRect


func _get_drag_data(_at_position: Vector2) -> Variant:
	return "gem"
"""

DRAG_DST_SCRIPT = """extends ColorRect

signal item_dropped(item: String)


func _can_drop_data(_at_position: Vector2, data: Variant) -> bool:
	return data is String


func _drop_data(_at_position: Vector2, data: Variant) -> void:
	item_dropped.emit(str(data))
"""

SCENE_TSCN = """[gd_scene format=3]

[ext_resource type="Script" path="res://main.gd" id="1"]
[ext_resource type="Script" path="res://card.gd" id="2"]
[ext_resource type="Script" path="res://drag_src.gd" id="3"]
[ext_resource type="Script" path="res://drag_dst.gd" id="4"]

[node name="Main" type="Control"]
anchors_preset = 15
anchor_right = 1.0
anchor_bottom = 1.0
script = ExtResource("1")

[node name="Status" type="Label" parent="."]
offset_left = 20.0
offset_top = 10.0
offset_right = 260.0
offset_bottom = 36.0
text = "Ready"

[node name="ClockLabel" type="Label" parent="."]
offset_left = 300.0
offset_top = 10.0
offset_right = 460.0
offset_bottom = 36.0
text = "Tick 0"

[node name="RowA" type="HBoxContainer" parent="."]
offset_left = 20.0
offset_top = 50.0
offset_right = 180.0
offset_bottom = 90.0

[node name="Buy" type="Button" parent="RowA"]
custom_minimum_size = Vector2(120, 40)
layout_mode = 2
tooltip_text = "First buy button"
text = "Buy"

[node name="RowB" type="HBoxContainer" parent="."]
offset_left = 200.0
offset_top = 50.0
offset_right = 360.0
offset_bottom = 90.0

[node name="Buy" type="Button" parent="RowB"]
custom_minimum_size = Vector2(120, 40)
layout_mode = 2
tooltip_text = "Second buy button"
text = "Buy"

[node name="CompositeBtn" type="Button" parent="."]
offset_left = 20.0
offset_top = 110.0
offset_right = 200.0
offset_bottom = 170.0

[node name="Frame" type="PanelContainer" parent="CompositeBtn"]
layout_mode = 1
anchors_preset = 15
anchor_right = 1.0
anchor_bottom = 1.0
mouse_filter = 2

[node name="Stack" type="VBoxContainer" parent="CompositeBtn/Frame"]
layout_mode = 2
mouse_filter = 2

[node name="Title" type="Label" parent="CompositeBtn/Frame/Stack"]
layout_mode = 2
text = "Forge Sword"

[node name="Cost" type="Label" parent="CompositeBtn/Frame/Stack"]
layout_mode = 2
text = "50g"

[node name="HiddenNote" type="Label" parent="CompositeBtn/Frame/Stack"]
visible = false
layout_mode = 2
text = "Secret"

[node name="CustomCard" type="PanelContainer" parent="."]
offset_left = 220.0
offset_top = 110.0
offset_right = 380.0
offset_bottom = 170.0
script = ExtResource("2")

[node name="CardLabel" type="Label" parent="CustomCard"]
layout_mode = 2
text = "Custom Card"

[node name="NameField" type="LineEdit" parent="."]
offset_left = 20.0
offset_top = 200.0
offset_right = 220.0
offset_bottom = 236.0
placeholder_text = "Player name"

[node name="PasswordField" type="LineEdit" parent="."]
offset_left = 240.0
offset_top = 200.0
offset_right = 440.0
offset_bottom = 236.0
placeholder_text = "Password"
secret = true

[node name="NoOp" type="Button" parent="."]
offset_left = 20.0
offset_top = 260.0
offset_right = 140.0
offset_bottom = 300.0
text = "NoOp"

[node name="TempBtn" type="Button" parent="."]
offset_left = 160.0
offset_top = 260.0
offset_right = 280.0
offset_bottom = 300.0
text = "Vanish"

[node name="DetachBtn" type="Button" parent="."]
offset_left = 300.0
offset_top = 260.0
offset_right = 420.0
offset_bottom = 300.0
text = "Detach"

[node name="DragSrc" type="ColorRect" parent="."]
offset_left = 20.0
offset_top = 330.0
offset_right = 100.0
offset_bottom = 410.0
color = Color(0.9, 0.3, 0.3, 1)
script = ExtResource("3")

[node name="DragDst" type="ColorRect" parent="."]
offset_left = 160.0
offset_top = 330.0
offset_right = 240.0
offset_bottom = 410.0
color = Color(0.3, 0.8, 0.3, 1)
script = ExtResource("4")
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


def find_handle(handles: dict, path: str) -> str:
    for h, info in handles.items():
        if info.get("path") == path:
            return h
    raise AssertionError(f"handle for path {path!r} not found in {handles}")


def setup_project(project: Path) -> None:
    project.mkdir(parents=True, exist_ok=True)
    (project / "project.godot").write_text(STRICT_PROJECT_GODOT, encoding="utf-8")
    (project / "main.gd").write_text(MAIN_SCRIPT, encoding="utf-8")
    (project / "card.gd").write_text(CARD_SCRIPT, encoding="utf-8")
    (project / "drag_src.gd").write_text(DRAG_SRC_SCRIPT, encoding="utf-8")
    (project / "drag_dst.gd").write_text(DRAG_DST_SCRIPT, encoding="utf-8")
    (project / "handles_scene.tscn").write_text(SCENE_TSCN, encoding="utf-8")


def main() -> int:
    project = WORK / "handles-fixture"
    setup_project(project)

    try:
        # 1. Start strict warnings-as-errors project cleanly (proves warning immunity across all godot_tools/*.gd)
        start = run_play(project, "start", "--headless", "--max-fps", "30", "--size", "1152x648")
        assert start.returncode == 0, f"strict-warnings project failed to start:\n{start.stdout}\n{start.stderr}"
        print("ok: strict warnings-as-errors project started cleanly with all godot_tools/*.gd")

        # 2. `look --json` assigns stable `@N` handles and gathers composite words_of
        look1 = parse_last_json(run_play(project, "look", "--json"))
        assert not look1.get("error"), look1
        assert not look1.get("problems"), f"unexpected warnings/errors in strict project: {look1['problems']}"
        handles1 = look1["handles"]
        assert handles1, f"expected handles in look reply: {look1}"

        h_buy_a = find_handle(handles1, "RowA/Buy")
        h_buy_b = find_handle(handles1, "RowB/Buy")
        h_composite = find_handle(handles1, "CompositeBtn")
        h_card = find_handle(handles1, "CustomCard")
        h_name = find_handle(handles1, "NameField")
        h_pass = find_handle(handles1, "PasswordField")
        h_temp = find_handle(handles1, "TempBtn")
        h_detach = find_handle(handles1, "DetachBtn")
        h_status = find_handle(handles1, "Status")

        assert h_buy_a != h_buy_b
        assert any(f"[{h_buy_a}]" in line for line in look1["value"]), look1["value"]
        assert handles1[h_composite]["words"] == "Forge Sword 50g", handles1[h_composite]
        assert "Secret" not in handles1[h_composite]["words"], handles1[h_composite]
        assert handles1[h_composite]["active"] is True
        assert handles1[h_card]["words"] == "Custom Card", handles1[h_card]
        assert handles1[h_card]["active"] is True
        print("ok: composite Panel-as-Button words_of (excludes hidden child) and is_active")

        # Verify `tree --json` also exposes stable `@N` handles
        tree_ans = parse_last_json(run_play(project, "tree", "RowA", "--json"))
        assert tree_ans["value"]["children"][0]["handle"] == h_buy_a, tree_ans

        # Verify handle stability across frames
        run_play(project, "step 10")
        look2 = parse_last_json(run_play(project, "look", "--json"))
        handles2 = look2["handles"]
        assert find_handle(handles2, "RowA/Buy") == h_buy_a
        assert find_handle(handles2, "RowB/Buy") == h_buy_b
        assert find_handle(handles2, "CompositeBtn") == h_composite
        print(f"ok: stable @N handles across frames ({h_buy_a}, {h_buy_b}, {h_composite})")

        # 3. Duplicate-labeled buttons targeted unambiguously via `@N` (`click`, `press`, `hover`, `say --at`)
        ambiguous = run_play(project, "press Buy", "--json")
        assert ambiguous.returncode == 1 and "2 buttons match" in parse_last_json(ambiguous).get("error", "")

        click_b = parse_last_json(run_play(project, f"click {h_buy_b}", "--json"))
        assert not click_b.get("error"), click_b
        assert parse_last_json(run_play(project, "get $Main.last_clicked", "--json"))["value"] == "RowB"
        assert click_b.get("changed_handles"), f"expected changed_handles on click: {click_b}"
        assert any(ch["handle"] == h_status for ch in click_b["changed_handles"]), click_b["changed_handles"]

        press_a = parse_last_json(run_play(project, f"press {h_buy_a}", "--json"))
        assert not press_a.get("error"), press_a
        assert parse_last_json(run_play(project, "get $Main.last_clicked", "--json"))["value"] == "RowA"

        hover_a = parse_last_json(run_play(project, f"hover {h_buy_a}", "--json"))
        assert not hover_a.get("error") and "First buy button" in hover_a.get("text", ""), hover_a

        click_comp = parse_last_json(run_play(project, f"click {h_composite}", "--json"))
        assert not click_comp.get("error"), click_comp
        assert parse_last_json(run_play(project, "get $Main.last_clicked", "--json"))["value"] == "Composite"

        click_card = parse_last_json(run_play(project, f"click {h_card}", "--json"))
        assert not click_card.get("error"), click_card
        assert parse_last_json(run_play(project, "get $Main.card_clicks", "--json"))["value"] == 1

        say_at = parse_last_json(run_play(project, f'say "Look here" --at {h_buy_a}', "--json"))
        assert not say_at.get("error") and say_at["value"]["active"] is True, say_at
        run_play(project, "say --clear")
        print("ok: @N targeting in click, press, hover, say --at, and changed_handles")

        # 4. `type @N "..."`, literal `@123 Main St`, empty quotes, non-text guard, and masked `LineEdit.secret`
        type_name = parse_last_json(run_play(project, f'type {h_name} "Aria"', "--json"))
        assert not type_name.get("error"), type_name
        assert parse_last_json(run_play(project, "get $NameField.text", "--json"))["value"] == "Aria"

        # Typing literal text starting with `@<digits> ` into an already-focused field must NOT be hijacked as a handle!
        run_play(project, "set NameField.text = ''")
        lit_type = parse_last_json(run_play(project, "type @123 Main St", "--json"))
        assert not lit_type.get("error"), f"literal '@123 Main St' was wrongly hijacked: {lit_type}"
        assert parse_last_json(run_play(project, "get $NameField.text", "--json"))["value"] == "@123 Main St"

        # Empty quotes `type @N ""` must not type literal `""` characters.
        run_play(project, "set NameField.text = ''")
        empty_type = parse_last_json(run_play(project, f'type {h_name} ""', "--json"))
        assert not empty_type.get("error"), empty_type
        assert parse_last_json(run_play(project, "get $NameField.text", "--json"))["value"] == ""

        # Targeting a non-text BaseButton with `type @Btn "..."` must be refused instead of clicking the button.
        bad_type = run_play(project, f'type {h_buy_a} "nope"', "--json")
        assert bad_type.returncode == 1
        assert "not a text input" in parse_last_json(bad_type).get("error", ""), bad_type.stdout

        type_secret = parse_last_json(run_play(project, f'type {h_pass} "s3cr3t!"', "--json"))
        assert not type_secret.get("error"), type_secret
        type_secret_out = {k: v for k, v in type_secret.items() if k != "command"}
        assert "s3cr3t!" not in json.dumps(type_secret_out), f"secret leaked in type response: {type_secret_out}"
        assert "*******" in type_secret.get("text", ""), type_secret
        look_after_pass = parse_last_json(run_play(project, "look", "--json"))
        assert "s3cr3t!" not in json.dumps(look_after_pass), f"secret leaked in look: {look_after_pass}"
        assert look_after_pass["handles"][h_pass]["words"] == "*******", look_after_pass["handles"][h_pass]
        tree_plain = run_play(project, "tree")
        assert "s3cr3t!" not in tree_plain.stdout and "*******" in tree_plain.stdout, tree_plain.stdout
        tree_json = parse_last_json(run_play(project, "tree", "--json"))
        assert "s3cr3t!" not in json.dumps(tree_json), f"secret leaked in tree --json: {tree_json}"
        get_plain = run_play(project, "get PasswordField")
        assert "s3cr3t!" not in get_plain.stdout and "*******" in get_plain.stdout, get_plain.stdout
        get_json = parse_last_json(run_play(project, "get PasswordField", "--json"))
        assert "s3cr3t!" not in json.dumps(get_json), f"secret leaked in get PasswordField --json: {get_json}"
        print("ok: type @N, literal @123 Main St, empty quotes, non-text guard, and masked LineEdit.secret across look/tree/get/type")

        # 5. `drag @Src @Dst` using handles obtained from `tree --json`
        tree_root = parse_last_json(run_play(project, "tree", "Main", "--json"))["value"]["children"]
        h_src = next(c["handle"] for c in tree_root if c["name"] == "DragSrc")
        h_dst = next(c["handle"] for c in tree_root if c["name"] == "DragDst")
        drag_ans = parse_last_json(run_play(project, f"drag {h_src} {h_dst}", "--json"))
        assert not drag_ans.get("error"), drag_ans
        assert parse_last_json(run_play(project, "get $Main.dropped", "--json"))["value"] == "gem"
        print(f"ok: drag {h_src} {h_dst}")

        # 6. Smart settle + `only_by_itself` on continuously ticking clock
        # Step enough frames for ClockLabel to be observed ticking autonomously without input.
        run_play(project, "step 12")
        noop_ans = parse_last_json(run_play(project, "press NoOp", "--json"))
        assert not noop_ans.get("error"), noop_ans
        assert noop_ans.get("changed", []) == [], noop_ans
        assert noop_ans.get("only_by_itself") is True, f"expected only_by_itself=true on ambient-only turn: {noop_ans}"
        assert noop_ans.get("ambient_note") == "All that changed has also changed without input before", noop_ans
        assert any("ClockLabel" in line for line in noop_ans.get("meanwhile", [])), noop_ans

        # Also check plain text prints the honest ambient note.
        noop_plain = run_play(project, "press NoOp")
        assert noop_plain.returncode == 0
        assert "All that changed has also changed without input before" in noop_plain.stdout, noop_plain.stdout

        # When a real change accompanies the ambient ticking clock, `only_by_itself` must NOT be true!
        real_with_clock = parse_last_json(run_play(project, f"press {h_buy_b}", "--json"))
        assert not real_with_clock.get("error"), real_with_clock
        assert real_with_clock.get("changed"), real_with_clock
        assert not real_with_clock.get("only_by_itself"), f"expected only_by_itself absent/false on real change: {real_with_clock}"

        # Smart settle: ClockLabel ticks every single frame, yet is already known ambient, so
        # `handles.settle(8, 2)` finishes immediately in 2 quiet frames instead of stalling to 8!
        run_play(project, "get $Main.run_smart_settle()")
        run_play(project, "step 3")
        sr = parse_last_json(run_play(project, "get $Main.settle_result", "--json"))["value"]
        assert sr.get("settled") is True, f"smart settle should settle despite ambient clock: {sr}"
        assert int(sr.get("frames", 99)) == 2, f"smart settle stalled instead of finishing in 2 quiet frames: {sr}"
        print(f"ok: smart settle finished in {sr['frames']} frames despite continuously ticking clock + only_by_itself true/false")

        # 7. Freed handle error, detached handle error, unknown handle error, and invalid `@` tokens
        run_play(project, "get $Main.remove_temp()")
        freed_click = run_play(project, f"click {h_temp}", "--json")
        assert freed_click.returncode == 1
        assert "is gone (the node was freed)" in parse_last_json(freed_click).get("error", ""), freed_click.stdout

        run_play(project, "get $Main.detach_node()")
        detached_click = run_play(project, f"click {h_detach}", "--json")
        assert detached_click.returncode == 1
        assert "is detached (no longer in the scene tree)" in parse_last_json(detached_click).get("error", ""), detached_click.stdout

        unknown_click = run_play(project, "click @99999", "--json")
        assert unknown_click.returncode == 1
        assert "no handle @99999" in parse_last_json(unknown_click).get("error", ""), unknown_click.stdout

        invalid_checks = parse_last_json(run_play(project, "get $Main.check_invalid_handles()", "--json"))["value"]
        assert invalid_checks == [False, False, False, False, False], f"invalid @ tokens must not match is_handle: {invalid_checks}"

        # 8. Also verify `ui-audit` and `scene-audit` run cleanly inside strict warnings-as-errors project
        ua = parse_last_json(run_play(project, "ui-audit", "--json"))
        assert not ua.get("error") and not ua.get("problems"), ua
        sa = parse_last_json(run_play(project, "scene-audit", "--json"))
        assert not sa.get("error") and not sa.get("problems"), sa
        print("ok: freed/unknown @N errors + ui-audit/scene-audit under strict warnings-as-errors")
    finally:
        run_play(project, "stop")

    print("ok: play unified session core (@N handles, composite text, secret masking, ambient tracking, strict warnings)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
