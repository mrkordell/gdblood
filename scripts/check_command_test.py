#!/usr/bin/env python3
"""Makes one mistake after the other in a small game, and looks at what `gdblood check` says about it.

Blood's own text always has to be there. What gdblood adds needs its words, which have no promise to stay. If a new
Blood changes them, this fails and names the mistake. Then change `pkg/gdblood_cli/blood_errors.blood`.

Usage: check_command_test.py EMPTY_FOLDER ["PART OF A NAME|ANOTHER"] [--slice 2/6] [--[no-]without-godot] [--only-make] [--list]

CASES can name the mistakes too, and AT_ONCE says how many games are checked beside each other. With MAX_FPS the games run faster than they should beside somebody's work.
"""

import argparse
import concurrent.futures
import json
import os
import queue
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WALKER, COUNTER = "ball/walker.blood", "ball/click_counter.blood"
HUD, SCENE, SKIN, LAMP, WARES = "godot/hud.gd", "godot/main.tscn", "godot/skin.tres", "godot/lamp.tres", "godot/wares.gd"
GOOD = {WALKER: "walker.blood", COUNTER: "click_counter.blood", HUD: "hud.gd", SCENE: "main.tscn", SKIN: "skin.tres", LAMP: "lamp.tres", WARES: "wares.gd"}
MOVE = "me.node().set_position(position)"
COUNT = "    me.set_clicks(me.clicks() + 1)\n"
KEEP_LABEL = "is .Some(label) { me.set_label(label) }"
FIND_LABEL = '    if me.node().get_node("Label")'

METHOD = "pub fn ClickCounter._exit_tree(me: ClickCounter) needs {{ gdblood.Godot }} {{\n    me.add_clicks(1)\n    {}\n}}\n\n/// @handler\n"
HELPER = "pub fn helper(a: bool) {{ {} }}\n\n/// @handler\n"

LENT_JOB = """pub struct Map { pub tiles: Vec<i64> }
pub struct Plan { pub rows: Vec<i64> }
pub struct Ask { pub map: gdblood.Frozen<Map>, pub plan: gdblood.Frozen<Plan> }

/// @background
pub fn walk(map: Map, plan: Plan, steps: i64) -> i64 { 1 }

/// @handler
pub fn ClickCounter.walked(me: ClickCounter, result: gdblood.JobResult<i64>) needs { gdblood.Godot } {}

"""
RULE = "pub fn ClickCounter.State.count(mut s: ClickCounter.State) {{ {} }}\n\n/// @handler\n"

# Name: what to change, the step that finds it, the file and a part of the line it is about, and what the answer has to
# contain. An empty part means that no line is known.
MISTAKES = {
    "no namespace": ([(WALKER, "namespace ball\n\n", "")], "markers", WALKER, "/// Moves", "`namespace ball`"),
    "handler without marker": ([(COUNTER, "/// @handler\n", "")], "markers", COUNTER, "", "`/// @handler`"),
    "misspelled override": ([(WALKER, "Walker._ready", "Walker._raedy")],
        "markers", WALKER, "Walker._raedy", "`_ready`"),
    "override with other arguments": ([(WALKER, "delta: f64", "delta: f32")],
        "markers", WALKER, "delta: f32", "pub fn Walker._process(me: Walker, delta: f64)"),
    "value of a short enum": ([(COUNTER, COUNT, COUNT + "    let place: gdblood.BoxContainer.AlignmentMode = .MIDDLE\n")],
        "types", COUNTER, ".MIDDLE", "CENTER"),
    "misspelled method": ([(WALKER, MOVE, "me.node().set_pos(position)")], "types", WALKER, "set_pos(", "`set_position`"),
    "method of a class below": ([(WALKER, KEEP_LABEL, "is .Some(label) { me.set_label(label); found.set_text(\"a\") }")],
        "types", WALKER, "found.set_text", "`if gdblood.Label.downcast("),
    "method of every object": ([(WALKER, MOVE, "let _ = me.node().emit_signal(\"moved\")")], "types", WALKER, "emit_signal(", "`x.as_object().emit_signal(..)`"),
    "assigned property": ([(WALKER, MOVE, "me.node().position = position")],
        "types", WALKER, "me.node().position", "`me.node().set_position(position)`"),
    "part of a property": ([(WALKER, MOVE, "me.node().position.x -= 5.0")], "types", WALKER, "me.node().position.x", "`me.node().add_position_x(-5.0)`"),
    "part of a property that is called": ([(WALKER, MOVE, "me.node().position().x += 5.0")], "types", WALKER, "me.node().position().x", "`me.node().add_position_x(5.0)`"),
    "vector that is multiplied": ([(WALKER, MOVE, "me.node().scale *= 2.0")], "types", WALKER, "me.node().scale", "`me.node().set_scale(me.node().get_scale().scale(2.0))`"),
    "part of a property of a variable": ([(WALKER, MOVE, "let node = me.node(); node.position.y = 5.0")], "types", WALKER, "node.position.y", "`node.set_position_y(5.0)`"),
    "property that is read": ([(WALKER, MOVE, "let x = me.node().position.x")], "types", WALKER, "me.node().position.x", "`me.node().get_position_x()`"),
    "part that is f32": ([(WALKER, MOVE, "let x: f64 = me.node().get_position().x")], "types", WALKER, "me.node().get_position().x", "`me.node().get_position_x()`"),
    "result as the last line": ([(COUNTER, "/// @handler\n", METHOD.format("me.node().is_visible()"))], "types", COUNTER, "me.node().is_visible()", "`let _ = me.node().is_visible()`"),
    "result to give back as the last line": ([(COUNTER, "/// @handler\n", METHOD.format("me.node().create_tween()"))], "types", COUNTER, "create_tween()", ".release()"),
    "number without a type": ([(COUNTER, "/// @handler\n", METHOD.format("let goal = if me.clicks() > 1 { 0.0 } else { 1.0 }"))], "types", COUNTER, "let goal", "`let goal: f64 = if me.clicks() > 1 { 0.0 } else { 1.0 }`"),
    "result over several lines": ([(COUNTER, "/// @handler\n", METHOD.format("me.node()\n        .create_tween()"))], "types", COUNTER, "    me.node()", "`release()` it"),
    "result in a last if": ([(COUNTER, "/// @handler\n", HELPER.format("if a { 1i64 }"))], "types", COUNTER, "if a { 1i64 }", "`let _ = 1i64`"),
    "large number without a type": ([(COUNTER, "/// @handler\n", HELPER.format("let big = 1e5"))], "types", COUNTER, "let big", "`let big: f64 = 1e5`"),
    "number that is no value": ([(COUNTER, "/// @handler\n", HELPER.format('let label = if a {\n        0.0\n        "a"\n    } else { "b" }'))], "types", COUNTER, "        0.0", "`0.0f64`"),
    "operator between vectors": ([(WALKER, "get_position().add(step)", "get_position() + step")],
        "types", WALKER, "+ step", "a.add(b)"),
    "no prefix": ([(WALKER, "label: gdblood.Label = gdblood.Label.none()", "label: Label = Label.none()")],
        "types", WALKER, "label: Label", "`gdblood.Label`"),
    "signal of a singleton": ([(WALKER, MOVE, 'let _ = gdblood.Input.connect("joy", gdblood.Callable.none())')], "types", WALKER, "gdblood.Input.connect", "`gdblood.Input.singleton().as_object().connect(..)`"),
    "method of every object on a singleton": ([(WALKER, MOVE, 'let _ = gdblood.Input.singleton().has_meta("a")')], "types", WALKER, "has_meta", "write `x.as_object().has_meta(..)`"),
    "less of a singleton's property": ([(WALKER, MOVE, "let engine = gdblood.Engine.singleton()\n    engine.max_fps -= 10")], "types", WALKER, "engine.max_fps", "write `gdblood.Engine.add_max_fps(-10)`"),
    "times a singleton's property": ([(WALKER, MOVE, "let engine = gdblood.Engine.singleton()\n    engine.time_scale *= 2.0")], "types", WALKER, "engine.time_scale", "`gdblood.Engine.set_time_scale(gdblood.Engine.get_time_scale() * 2.0)`"),
    "a singleton's property": ([(WALKER, MOVE, "let engine = gdblood.Engine.singleton()\n    engine.max_fps = 60")], "types", WALKER, "engine.max_fps", "write `gdblood.Engine.set_max_fps(60)`"),
    "read of a singleton's property": ([(WALKER, MOVE, "let fps: i64 = gdblood.Engine.singleton().max_fps")], "types", WALKER, "max_fps", "write `gdblood.Engine.get_max_fps()`"),
    "singleton as an object": ([(WALKER, "gdblood.Input.get_vector", "gdblood.Input.singleton().get_vector")], "types", WALKER, "singleton()", "`let input = gdblood.Input.get_vector(\"ui_left\", "),
    "misspelled class": ([(COUNTER, "gdblood.Button.new()", "gdblood.Buton.new()")],
        "types", COUNTER, "gdblood.Buton", "Here: `let button = gdblood.Button.new()`"),
    "print of another language": ([(COUNTER, COUNT, COUNT + '    print("hi")\n')], "types", COUNTER, 'print("hi")', "`gdblood.print_godot("),
    "function of Godot's without prefix": ([(COUNTER, COUNT, COUNT + '    let _ = clampf(1.0, 0.0, 2.0)\n')], "types", COUNTER, "clampf(", "`gdblood.clampf(value: f64"),
    "no needs": ([(COUNTER, "clicked(me: ClickCounter) needs { gdblood.Godot }",
        "clicked(me: ClickCounter)")], "types", COUNTER, None, "`needs { gdblood.Godot }`"),
    "sine in a function without needs": ([(COUNTER, "/// @handler\n", "fn height(angle: f64) -> f64 { gdblood_state.Libm.sin(angle) }\n\n/// @handler\n")],
        "types", COUNTER, "Libm.sin(", "`needs { gdblood_state.Libm }`"),
    "hash of a float": ([(COUNTER, "/// @handler\n", "fn mark(size: f32) -> i64 { gdblood_state.hash_of(size) }\n\n/// @handler\n")],
        "types", COUNTER, "hash_of(", "`x.to_f64()`"),
    "hash of a list": ([(COUNTER, "/// @handler\n", "fn mark(size: i64) -> i64 { gdblood_state.hash_of([size, size]) }\n\n/// @handler\n")],
        "types", COUNTER, "hash_of(", "`gdblood_state.hash_of_list((a, b))`"),
    "hash of plain numbers": ([(COUNTER, "/// @handler\n", "fn mark() -> i64 { gdblood_state.hash_of((1, 2)) }\n\n/// @handler\n")],
        "types", COUNTER, "1, 2", "not the list `[1, 2]`"),
    "engine in a rule": ([(COUNTER, "/// @handler\n", RULE.format('s.button.set_text("a")'))], "types", COUNTER, "s.button.set_text", "only has the state `s`"),
    "object in a rule": ([(COUNTER, "/// @handler\n", RULE.format("me.add_clicks(1)"))], "types", COUNTER, "me.add_clicks(1)", "is a rule and has no `me`"),
    "method of the object in a rule": ([(COUNTER, "/// @handler\n", RULE.format("s.add_clicks(1)"))], "types", COUNTER, "s.add_clicks(1)", "`s.clicks += ..`"),
    "let mut": ([(WALKER, "let step", "let mut step")], "types", WALKER, "let mut", "`let`"),
    "assigned field": ([(COUNTER, COUNT, "    me.clicks += 1\n")], "types", COUNTER, "me.clicks +=", "`me.add_clicks(1)`"),
    "misspelled field": ([(COUNTER, COUNT, "    me.set_click(1)\n")], "types", COUNTER, "me.set_click(", "`set_clicks`"),
    "misspelled field of the class": ([(COUNTER, COUNT, "    ClickCounter.keep_clicks(me, 1)\n")], "types", COUNTER, "ClickCounter.keep_clicks(", "`me.set_clicks(..)`"),
    "field that is not copied": ([(COUNTER, "    pub clicks: i64 = 0\n", "    pub clicks: i64 = 0\n    pub names: Vec<str> = []\n"),
        (COUNTER, COUNT, COUNT + "    let all = me.names()\n")], "types", COUNTER, "me.names()", "`read`"),
    "color as in Godot": ([(COUNTER, COUNT, COUNT + "    me.node().set_modulate(gdblood.Color.new(1.0, 0.0, 0.0, 1.0))\n")],
        "types", COUNTER, "gdblood.Color.new", "`gdblood.Color.rgba`"),
    "field without default": ([(COUNTER, "clicks: i64 = 0", "clicks: i64")], "markers", COUNTER, "pub clicks", "needs a default value"),
    "handler with other arguments": ([(COUNTER, "clicked(me: ClickCounter)",
        "clicked(me: ClickCounter, times: i64)")],
        "types", COUNTER, "button.on_pressed", "`pub fn ClickCounter.clicked(me: ClickCounter)`"),
    "node that may be missing": ([(WALKER, FIND_LABEL,
        '    let label = me.node().get_node("Label")\n    label.set_name("a")\n' + FIND_LABEL)],
        "types", WALKER, "label.set_name", "`let .Some(found) = "),
    "whole number for a float": ([(WALKER, MOVE, "me.node().set_rotation(1)")], "types", WALKER, "set_rotation", "`1.0`"),
    "result of a call in a generic function": ([(COUNTER, "/// @handler\n", "pub fn show_picked<T: gdblood.GodotType, U>(pick: || -> T, _other: U) -> gdblood.Variant { gdblood.GodotType.to_variant(pick()) }\n\n/// @handler\n")],
        "types", COUNTER, "gdblood.GodotType.to_variant(pick())", "own: `T: gdblood.GodotType + std.Storable`"),
    "queue_free by Godot's other name": ([(WALKER, KEEP_LABEL, "is .Some(label) { label.free() }")],
        "types", WALKER, "label.free", "`queue_free()`"),
    "reference not given back": ([(COUNTER, COUNT, COUNT + "    let style = gdblood.StyleBoxFlat.new()\n")],
        "types", COUNTER, "let style", "until_return()"),
    "constant with a dot": ([(COUNTER, COUNT, COUNT + '    let file = gdblood.FileAccess.open("user://a", gdblood.FileAccess.READ)\n    if file is .Some(it) { it.release() }\n')],
        "markers", COUNTER, "FileAccess.READ", "`gdblood.FileAccess.ModeFlags.READ`"),
    "constant with a dot, inherited": ([(COUNTER, "    me.set_button(button)\n", "    button.set_focus_mode(gdblood.Button.FOCUS_NONE)\n    me.set_button(button)\n")],
        "markers", COUNTER, "Button.FOCUS_NONE", "`gdblood.Control.FocusMode.NONE`"),
    "short constant": ([(COUNTER, "    me.set_button(button)\n", "    button.set_focus_mode(.FOCUS_NONE)\n    me.set_button(button)\n")],
        "types", COUNTER, ".FOCUS_NONE", "`.NONE`"),
    "flag that is no list": ([(COUNTER, "    me.set_button(button)\n", "    button.set_h_size_flags(.EXPAND)\n    me.set_button(button)\n")],
        "types", COUNTER, "set_h_size_flags", "`[.EXPAND]`"),
    "get on a reference": ([(COUNTER, COUNT, COUNT + '    let .Some(file) = gdblood.FileAccess.open("user://a", .READ) else { return }\n    file.get().close()\n    file.release()\n')],
        "types", COUNTER, "file.get()", "`.object`"),
    "method of a field in an edit": ([(COUNTER, "    me.set_clicks(me.clicks() + 1)\n", "    me.edit() { mut s => s.set_clicks(1) }\n")],
        "types", COUNTER, "s.set_clicks(1)", "`s.clicks = ..`"),
    "engine in a job": ([(COUNTER, 'test "one', "/// @background\npub fn count(move n: i64) -> i64 {\n    gdblood.push_warning([.Int(n)])\n    n\n}\n\ntest \"one")],
        "types", COUNTER, "push_warning", "do not add `needs`"),
    "frozen values lent in another order": ([(COUNTER, "    pub clicks: i64 = 0\n", "    pub clicks: i64 = 0\n    pub map: gdblood.Frozen<Map> = gdblood.Frozen.none()\n    pub plan: gdblood.Frozen<Plan> = gdblood.Frozen.none()\n"),
        (COUNTER, "/// @handler\n", LENT_JOB + "/// @handler\n"), (COUNTER, COUNT, COUNT + "    let _ = me.start_job_sharing(WALK, (me.plan(), me.map()), 1, ClickCounter.WALKED)\n")],
        "types", COUNTER, "(me.plan(), me.map())", "`me.start_job_sharing(WALK, (map, plan), steps, HANDLER)`"),
    "frozen values in the input of a job": ([(COUNTER, 'test "one', LENT_JOB.replace("map: Map, plan: Plan, steps: i64", "ask: Ask") + 'test "one')],
        "markers", COUNTER, "pub fn walk", "`pub fn walk(map: Map, plan: Plan, nothing: ()) -> i64`"),
    "exported u64": ([(COUNTER, "    pub clicks: i64 = 0\n", "    pub clicks: i64 = 0\n    @gdblood.Class(export) pub places: Vec<u64> = []\n")],
        "types", COUNTER, "", "Export an `i64`, or keep the field without `export`"),
    "derived GodotType with Frozen": ([(COUNTER, 'test "one', '@derive(gdblood.GodotType)\npub struct WrapFrozen { pub snap: gdblood.Frozen<i64> }\n\ntest "one')],
        "types", COUNTER, "", "cannot be packed into a `@derive(gdblood.GodotType)` struct"),
    "derived GodotType enum with Frozen": ([(COUNTER, 'test "one', '@derive(gdblood.GodotType)\npub enum WrapFrozenEnum { Empty, Hold(gdblood.Frozen<i64>) }\n\ntest "one')],
        "types", COUNTER, "", "cannot be packed into a `@derive(gdblood.GodotType)` enum"),
    "exported manual GodotType wrapping Frozen": ([(COUNTER, "    pub clicks: i64 = 0\n", "    pub clicks: i64 = 0\n    @gdblood.Class(export) pub wrapped: ManualFrozen = ManualFrozen {}\n"),
        (COUNTER, 'test "one', 'pub struct ManualFrozen { pub snap: gdblood.Frozen<i64> = gdblood.Frozen.none() }\n'
         'impl gdblood.GodotType for ManualFrozen {\n'
         '    fn variant_type() -> Option<gdblood.VariantType> { .Some(.Int) }\n'
         '    fn to_variant(move x: ManualFrozen) -> gdblood.Variant { gdblood.GodotType.to_variant(x.snap) }\n'
         '    fn from_variant(move value: gdblood.Variant) -> Option<ManualFrozen> { .None }\n'
         '}\n\ntest "one')],
        "types", COUNTER, "", "lives only in Blood memory, so neither a scene nor the inspector can set it"),
    "frozen bound in handler with": ([(COUNTER, 'test "one', '/// @handler with snap\npub fn ClickCounter.bound_snap(me: ClickCounter, snap: gdblood.Frozen<i64>) needs { gdblood.Godot } {}\n\ntest "one')],
        "markers", COUNTER, "pub fn ClickCounter.bound_snap", "cannot be bound with `Handler.with`"),
    "linear Ref in state": ([(COUNTER, "    pub clicks: i64 = 0\n", "    pub clicks: i64 = 0\n    pub tex: Option<gdblood.Ref<gdblood.ImageTexture>> = .None\n")],
        "markers", COUNTER, "pub tex:", "gdblood.Keep<T>"),
    "Keep on non-RefCounted node": ([(COUNTER, "    pub clicks: i64 = 0\n", "    pub clicks: i64 = 0\n    pub child: gdblood.Keep<gdblood.Node2D> = gdblood.Keep.none()\n")],
        "markers", COUNTER, "pub child:", "only for `RefCounted` resources"),
    "wider class first": ([(COUNTER, 'test "one', '@derive(Copy, gdblood.OneOf)\npub enum Found {\n    Any(gdblood.Node)\n    Label(gdblood.Label)\n}\n\ntest "one')],
        "markers", COUNTER, "Label(gdblood.Label)", "Put the narrower class first"),
    "enum of objects used like an object": ([(COUNTER, 'test "one', '@derive(Copy, gdblood.OneOf)\npub enum Found { Label(gdblood.Label) }\n\n'
        'pub fn wrong(it: Found) needs { gdblood.Godot } { it.hide() }\n\ntest "one')],
        "types", COUNTER, "it.hide()", "`match` it"),
    "test without an end": ([(COUNTER, 'test "one', 'pub fn deeper(n: i64) -> i64 { deeper(n + 1) + 1 }\n\ntest "goes too deep" { assert deeper(1) == 0 }\n\ntest "one')],
        "tests", COUNTER, 'test "goes too deep"', "stack overflow"),
    "marker with a letter missing": ([(COUNTER, "/// @handler\n", "/// @hander\n")], "markers", COUNTER, "/// @hander", "`/// @handler`"),
    "loop without an end": ([(COUNTER, "    me.set_button(button)\n", "    me.set_button(button)\n    while me.clicks() == 0 { me.set_clicks(0) }\n")],
        "run", COUNTER, "while me.clicks()", "--patience"),
    "loop without an end in a script": ([(HUD, "func _on_walker", "func _ready():\n\twhile true:\n\t\tpass\n\nfunc _on_walker")],
        "run", HUD, "", "--patience"),
    "wrong rule": ([(COUNTER, "if clicks == 1 {", "if clicks == 0 {")],
        "tests", COUNTER, "assert click_text(1)", '"Clicked 1 times"'),
    "handler of a scene": ([(SCENE, 'method="_on_walker_moved"', 'method="_on_moved"')],
        "scenes", SCENE, 'method="_on_moved"', "no such method"),
    "renamed handler of a scene": ([(HUD, "_on_walker_moved", "_on_walker_move")], "scenes", SCENE, "_on_walker_moved", 'write `method="_on_walker_move"`'),
    "renamed signal of a scene": ([(WALKER, "Walker.Moved", "Walker.Shifted"), (WALKER, "Walker.Moved", "Walker.Shifted")],
        "scenes", SCENE, 'signal="moved"', "`Walker` has `shifted`"),
    "arguments of a scene's handler": ([(HUD, "_on_walker_moved(steps: int)", "_on_walker_moved(steps: int, more: int)")],
        "scenes", SCENE, "_on_walker_moved", "takes 2"),
    "property that the class lacks": ([(SCENE, 'text = "', 'texxt = "')], "scenes", SCENE, "texxt", "Did you mean `text`?"),
    "property with another type": ([(SCENE, 'text = "', 'visible = Vector2(1, 2)\ntext = "')], "scenes", SCENE, "visible", "is a bool, and the scene gives it a Vector2"),
    "property that a resource lacks": ([(SKIN, "bg_color", "bg_colour")], "scenes", SKIN, "bg_colour", "Did you mean `bg_color`?"),
    "property of a resource with another type": ([(SKIN, "top_left = 4", 'top_left = "4px"')], "scenes", SKIN, "4px", "is a int, and the file gives it a String"),
    "resource of another class": ([(SKIN, 'gradient = SubResource("dusk")', 'gradient = SubResource("panel")')],
        "scenes", SKIN, "gradient = ", "is a Gradient, and the file gives it a StyleBoxFlat"),
    "name in a theme": ([(SKIN, "Panel/styles/", "Panel/style/")], "scenes", SKIN, "Panel/style/", "has no property `Panel/style/panel`"),
    "name for a resource that nothing else has": ([(SKIN, 'gradient = Sub', 'gradiant = Sub')], "scenes", SKIN, "gradiant", "Did you mean `gradient`?"),
    "resource in a scene": ([(SCENE, "[node ", '[sub_resource type="LabelSettings" id="big"]\nfont_sise = 30\n\n[node ')],
        "scenes", SCENE, "font_sise", "Did you mean `font_size`?"),
    "property that a resource's script lacks": ([(LAMP, "price", "cost")], "scenes", LAMP, "cost", "has no property `cost`"),
    "value above the script": ([(LAMP, 'script = ExtResource("1")\nresource_name = "Brass Lamp"\nprice = 12\n', 'price = 12\nscript = ExtResource("1")\nresource_name = "Brass Lamp"\n')],
        "scenes", LAMP, "price", "Move `script` to the top"),
    "mistake in a script": ([(HUD, "(steps: int)", "()")], "scenes", HUD, "text = ", "steps"),
    "class of a scene": ([(SCENE, 'type="Walker"', 'type="Waker"')], "scenes", SCENE, 'type="Waker"', "ClickCounter, Walker"),
    "misspelled node": ([(WALKER, 'get_node("Label")', 'get_node("Lable")')],
        "run", WALKER, 'get_node("Lable")', "it has: Label"),
    "misspelled unique name": ([(WALKER, "pub label: gdblood.Label = gdblood.Label.none()", '@gdblood.Class(node: "%Lable") pub label: gdblood.Label')],
        "run", WALKER, "%Lable", "no node has the unique name `%Lable`"),
    "freed object": ([(WALKER, KEEP_LABEL, KEEP_LABEL.replace(" }", "; label.queue_free() }")),
        (WALKER, "    let input", '    me.label().set_text("a")\n    let input')],
        "run", WALKER, 'me.label().set_text("a")', "is_alive()"),
    "index out of range": ([(WALKER, FIND_LABEL, "    let names: Vec<str> = []\n    gdblood.print_godot(names[me.steps().to_u64()])\n" + FIND_LABEL)],
        "run", WALKER, "names[me", "out of bounds"),
}


# Mistakes that have nothing to do with gdblood. Blood explains them, and a cure of ours would be a guess.
NOT_OURS = {
    "early return with a value": "pub fn early(a: bool) {\n    if a { return 0i64 }\n    let _ = 1i64\n}",
    "return with a value as the last line": "pub fn early() { return 42i64 }",
    "linear struct": "pub linear struct Ticket { pub id: i64 }\npub fn lose() { let t = Ticket { id: 1 } }",
    "minus of a whole number": "pub fn low_bit(i: u64) -> u64 { i & -i }",
    "method of an own struct": "pub struct Pair { pub a: i64 }\npub fn first(p: Pair) -> i64 { p.get() }",
    "field of an own struct": "pub struct Pair { pub a: i64 }\npub fn change(p: Pair) { p.a = 3 }",
    "variant of an own enum": "pub enum Side { Left, Right }\npub fn up() -> Side { .Up }",
    "unknown name": "pub fn unknown() -> i64 { mising(1) }",
    "closure in an if": "pub fn any(a: Vec<i64>) -> bool { if a.filter() { x => x > 1 }.is_empty() { false } else { true } }",
    "borrowed result": 'pub fn first_part(a: str) -> view str { let b = "$a!"; b[0..1] }',
    "print in plain code": 'pub fn shout(a: i64) { print("$a") }',
    "minus one in a list": "pub fn bytes() -> u64 { let a: Vec<u8> = [-1]; a.len() }",
    "own enum with Less": "pub enum Size { Less, More }\npub fn f() -> bool { let size = .Less; size is .More }",
    "lent value kept": "pub fn keep(mut a: Vec<str>, b: str) { a.push(b) }",
}


# What somebody who knows another language writes, where Blood names no cure: the mistake, what `check` says to it, and the
# same with the cure in it, which has to compile. In groups, because Blood says nothing of types while there is a text that
# it cannot read, and so on.
FORMS = {"forms that Blood cannot read": {
    "marker as an attribute": ("@gdblood.handler\npub fn f() { }", "`/// @handler`", "/// Nothing.\npub fn f() { }"),
    "mut alone": ("fn grow(mut a: Vec<i64>) { a.push(1) }\npub fn f() { let a: Vec<i64> = []; grow(mut) }", "`grow(mut items)`",
        "fn grow(mut a: Vec<i64>) { a.push(1) }\npub fn f() { let a: Vec<i64> = []; grow(mut a) }"),
    "mut alone in a method": ("pub struct Row { pub a: i64 }\npub fn Row.up(mut r: Row) { r.a += 1 }\npub fn f(mut r: Row) { r.up(mut) }", "`items.grow()`",
        "pub struct Row { pub a: i64 }\npub fn Row.up(mut r: Row) { r.a += 1 }\npub fn f(mut r: Row) { r.up() }"),
    "overflow in a function": ("pub fn f(a: u64) -> u64 {\n    @overflow(wrap) {\n        a * 3\n    }\n}", "above a `fn`", "@overflow(wrap)\npub fn f(a: u64) -> u64 { a * 3 }"),
    "note about a file": ("/// The rules.\n\n/// A step.\npub const STEP: f64 = 0.1", "begins with `//`", "// The rules.\n\n/// A step.\npub const STEP: f64 = 0.1"),
    "note at the end": ("pub const STEP: f64 = 0.1\n/// The end.", "begins with `//`", "pub const STEP: f64 = 0.1\n// The end."),
    "constant without a type": ("pub const MOST = 3", "`const LIMIT: i64 = 3`", "pub const MOST: i64 = 3"),
    "Self as a value": ("pub struct Row { pub a: i64 }\npub fn Row.make(a: i64) -> Row { Self { a } }", "write `Row`", "pub struct Row { pub a: i64 }\npub fn Row.make(a: i64) -> Row { Row { a } }"),
    "Self as a type": ("pub struct Row { pub a: i64 }\npub fn Row.twice(r: Self) -> i64 { r.a * 2 }", "write `Row`", "pub struct Row { pub a: i64 }\npub fn Row.twice(r: Row) -> i64 { r.a * 2 }"),
}, "forms with other names": {
    "Some": ("pub fn f() -> Option<i64> { Some(3) }", "`.Some(value)`", "pub fn f() -> Option<i64> { .Some(3) }"),
    "None": ("pub fn f() -> Option<i64> { None }", "`.None`", "pub fn f() -> Option<i64> { .None }"),
    "null": ("pub fn f(a: Option<i64>) -> bool { a == null }", "`if x is .Some(value) { .. }`", "pub fn f(a: Option<i64>) -> bool { a is .Some(_) }"),
    "void": ("pub fn f() -> void { }", "has no `->`", "pub fn f() { }"),
    "number of a text": ("pub fn f(a: str) -> i64 { int(a) }", "std.num.parse_i64(text)", "pub fn f(a: str) -> i64 { let n: Option<i64> = try std.num.parse_i64(a); n ?? 0 }"),
}, "forms that keep what is borrowed": {
    "part that is borrowed": ("pub fn f(a: str) -> Option<str> { .Some(a[0..1]) }", "`text[a..b].clone()`", "pub fn f(a: str) -> Option<str> { .Some(a[0..1].clone()) }"),
    "part of a list that is borrowed": ("pub fn f(a: Vec<str>) -> str { a[0] }", "`x.clone()`", "pub fn f(a: Vec<str>) -> str { a[0].clone() }"),
}, "forms with other types": {
    "Equal without its enum": ("pub fn f(a: i64) -> bool { let o = if a > 1 { a.cmp(3) } else { .Equal }; o is .Less }", "`Ordering.Equal`",
        "pub fn f(a: i64) -> bool { let o = if a > 1 { a.cmp(3) } else { Ordering.Equal }; o is .Less }"),
    "own variant without its enum": ("pub enum Side { Left, Right }\npub fn f() -> bool { let side = .Left; side is .Right }", "`Side.Left`", "pub enum Side { Left, Right }\npub fn f() -> bool { let side = Side.Left; side is .Right }"),
    "view_of a list in brackets": ("pub fn f() -> u64 { [1u8, 2].view_of().len() }", "`let bytes: Vec<u8> = [1, 2]`", "pub fn f() -> u64 { let bytes: Vec<u8> = [1, 2]; bytes.view_of().len() }"),
    "contains of a list in brackets": ('pub fn f(a: str) -> bool { ["a", "b"].contains(a) }', "`let xs: Vec<str> =", 'pub fn f(a: str) -> bool { let xs: Vec<str> = ["a", "b"]; xs.contains(a) }'),
    "list without a type": ("pub fn f() -> u64 { let xs = []; xs.push(1); xs.len() }", "`let xs: Vec<i64> = []`", "pub fn f() -> u64 { let xs: Vec<i64> = []; xs.push(1); xs.len() }"),
    "to_owned": ("pub fn f(a: str) -> str { a.to_owned() }", "`text.clone()`", "pub fn f(a: str) -> str { a.clone() }"),
    "to_string of a number": ("pub fn f(a: i64) -> str { a.to_string() }", '`"$n"`', 'pub fn f(a: i64) -> str { "$a" }'),
    "substr": ("pub fn f(a: str) -> str { a.substr(0, 1) }", "`text[from..to].clone()`", "pub fn f(a: str) -> str { a[0..1].clone() }"),
    "to_upper": ("pub fn f(a: str) -> str { a.to_upper() }", "`text.upper()`", "pub fn f(a: str) -> str { a.upper() }"),
    "parse": ("pub fn f(a: str) -> i64 { a.to_i64() }", "std.num.parse_i64(text)", "pub fn f(a: str) -> i64 { let n: Option<i64> = try std.num.parse_i64(a); n ?? 0 }"),
    "strip_edges": ("pub fn f(a: str) -> str { a.strip_edges() }", "`text.trim()`", "pub fn f(a: str) -> str { a.trim() }"),
    "push_str": ("pub fn f(mut a: str) { a.push_str(\"b\") }", "`text.push(other)`", "pub fn f(mut a: str) { a.push(\"b\") }"),
    "to_usize": ("pub fn f(a: Vec<i64>, i: i64) -> i64 { a[i.to_usize()] }", "`i.to_u64()`", "pub fn f(a: Vec<i64>, i: i64) -> u64 { a[i.to_u64()].cast_unsigned() }"),
    "another ending": ("pub struct Pot { pub n: i64 }\npub fn Pot.fill(mut p: Pot) { p.n = 1 }\npub fn f(mut p: Pot) { p.filled() }", "did you mean `fill`?", "pub struct Pot { pub n: i64 }\npub fn Pot.fill(mut p: Pot) { p.n = 1 }\npub fn f(mut p: Pot) { p.fill() }"),
    "another ending of Blood's": ("pub fn f(mut a: Vec<i64>) { a.sorted() }", "did you mean `sort`", "pub fn f(mut a: Vec<i64>) { a.sort() }"),
    "function of a slice": ("pub fn f(mut a: Vec<i64>) { a.fill(3) }", "`std.slice.fill(mut list[..], ..)`", "pub fn f(mut a: Vec<i64>) { std.slice.fill(mut a[..], 3) }"),
    "Vec.fill": ("pub fn f() -> Vec<i64> { Vec.fill(3, 0) }", "`std.Vec.filled`", "pub fn f() -> Vec<i64> { Vec.filled(3, 0) }"),
    "smaller of two": ("pub fn f(a: i64) -> i64 { a.min(3) }", "`std.num.min(a, b)`", "pub fn f(a: i64) -> i64 { std.num.clamp(std.num.min(a, 3), 0, std.num.max(a, 1)) }"),
    "iter": ("pub fn f(a: Vec<i64>) -> i64 { let n: i64 = 0; for x in a.iter() { n += x }; n }", "`for x in xs { .. }`", "pub fn f(a: Vec<i64>) -> i64 { let n: i64 = 0; for x in a { n += x }; n }"),
    "enumerate": ("pub fn f(a: Vec<i64>) { for (i, x) in a.enumerate() { } }", "`for i in 0..xs.len() {", "pub fn f(a: Vec<i64>) -> i64 { let n: i64 = 0; for i in 0..a.len() { n += a[i] }; n }"),
    "join": ('pub fn f(a: Vec<str>) -> str { a.join(", ") }', '`std.text.join(xs, ", ")`', 'pub fn f(a: Vec<str>) -> str { std.text.join(a, ", ") }'),
    "first": ("pub fn f(a: Vec<i64>) -> i64 { a.first() ?? 0 }", "`xs.get_cloned(0)`", "pub fn f(a: Vec<i64>) -> i64 { a.get_cloned(0) ?? a[0] }"),
    "last": ("pub fn f(a: Vec<i64>) -> i64 { a.last() ?? 0 }", "`xs[xs.len() - 1]`", "pub fn f(a: Vec<i64>) -> i64 { if a.is_empty() { 0 } else { a[a.len() - 1] } }"),
    "append": ("pub fn f(mut a: Vec<i64>, b: Vec<i64>) { a.append(b) }", "`xs.append_cloned(other)`", "pub fn f(mut a: Vec<i64>, b: Vec<i64>) { a.push(1); a.append_cloned(b) }"),
    "position": ("pub fn f(a: Vec<i64>) -> u64 { a.position() { x => x > 1 } ?? 0 }", "`xs.find_index() { x => x > 1 }`", "pub fn f(a: Vec<i64>) -> u64 { a.find_index() { x => x > 1 } ?? a.index_of(3) ?? 0 }"),
    "remove_at": ("pub fn f(mut a: Vec<i64>) { a.remove_at(1) }", "`let _ = try xs.remove(i)`", "pub fn f(mut a: Vec<i64>) { let _ = try a.remove(1); a.retain() { x => x != 3 } }"),
    "sum": ("pub fn f(a: Vec<i64>) -> i64 { a.sum() }", "`xs.fold(0) { sum, x => sum + x }`", "pub fn f(a: Vec<i64>) -> i64 { a.fold(0) { sum, x => sum + x } }"),
    "size": ("pub fn f(a: Vec<i64>) -> i64 { a.size() }", "`.len().to_i64()`", "pub fn f(a: Vec<i64>) -> i64 { a.len().to_i64() }"),
    "contains_key": ('pub fn f(a: Map<str, i64>) -> bool { a.contains_key("x") }', "`.contains(..)`", 'pub fn f(a: Map<str, i64>) -> bool { a.contains("x") }'),
    "pairs of a map": ("pub fn f(a: Map<str, i64>) -> i64 { let n: i64 = 0; for (k, x) in a { n += x }; n }", "`for key in m.keys() { .. }`",
        "pub fn f(a: Map<str, i64>) -> i64 { let n: i64 = 0; for k in a.keys() { n += a.get_cloned(k) ?? 0 }; a.for_each() { k, x => n += x }; n }"),
    "unwrap": ("pub fn f(a: Option<i64>) -> i64 { a.unwrap() }", "`found ?? other`", "pub fn f(a: Option<i64>) -> i64 { let .Some(n) = a else { return a ?? 0 }; n }"),
    "place that is an i64": ("pub fn f(a: Vec<i64>, i: i64) -> i64 { a[i] }", "`xs[i.to_u64()]`", "pub fn f(a: Vec<i64>, i: i64) -> i64 { a[i.to_u64()] }"),
    "count that is a u64": ("pub fn f(a: i32) -> i32 { let n: i32 = a; for i in 0..4 { n += i }; n }", "`0i32..`", "pub fn f(a: i32) -> i32 { let n: i32 = a; for i in 0i32..4 { n += i }; n }"),
    "place that is an i32": ("pub fn f(a: Vec<i64>, i: i32) -> i64 { a[i] }", "`xs.get_cloned(i.to_u64())`", "pub fn f(a: Vec<i64>, i: i32) -> i64 { a.get_cloned(i.to_u64()) ?? 0 }"),
    "place from the end": ("pub fn f(a: Vec<i64>) -> i64 { a[-1] }", "`xs[xs.len() - 1]`", "pub fn f(a: Vec<i64>) -> i64 { a[a.len() - 1] }"),
    "element that is changed": ("pub struct Foe { pub hp: i64 }\npub fn f(mut a: Vec<Foe>) { for foe in a { foe.hp -= 1 } }", "`for foe in mut xs`", "pub struct Foe { pub hp: i64 }\npub fn f(mut a: Vec<Foe>) { for foe in mut a { foe.hp -= 1 } }"),
    "default before a comparison": ("pub fn f(a: Option<u64>) -> bool { a ?? 0 == 1 }", "`(x ?? 0) == y`", "pub fn f(a: Option<u64>) -> bool { (a ?? 0) == 1 }"),
    "try and catch": ("pub fn f(a: str) -> i64 { try std.num.parse_i64(a) catch { _ => 0 } }", "`f(..) catch { _ => .. }`", "pub fn f(a: str) -> i64 { std.num.parse_i64(a) catch { _ => 0 } }"),
    "remove for nothing": ("pub fn f(mut a: Vec<i64>) { a.remove(0) }", "`let _ = try xs.remove(i)`", "pub fn f(mut a: Vec<i64>) { let _ = try a.remove(0) }"),
    "enum in a text": ('pub enum Side { Left, Right }\npub fn f(a: Side) -> str { "$a" }', "`@derive(Show)`", '@derive(Show)\npub enum Side { Left, Right }\npub fn f(a: Side) -> str { "$a" }'),
    "enum that is compared": ("@derive(Show)\npub enum Side { Left, Right }\npub fn f(a: Side) -> bool { a == .Left }", "`@derive(Show, Eq)`", "@derive(Show, Eq)\npub enum Side { Left, Right }\npub fn f(a: Side) -> bool { a == .Left }"),
    "struct that is sorted": ("pub struct Spot { pub x: i64 }\npub fn f(mut a: Vec<Spot>) { a.sort() }", "`@derive(Eq, Ord)`", "@derive(Eq, Ord)\npub struct Spot { pub x: i64 }\npub fn f(mut a: Vec<Spot>) { a.sort() }"),
    "struct that is saved": ("pub struct Spot { pub x: i64 }\npub fn f(a: Spot) -> str { std.json.encode(a) }", "`@derive(std.Json)`", "@derive(std.Json)\npub struct Spot { pub x: i64 }\npub fn f(a: Spot) -> str { std.json.encode(a) }"),
}, "names of other languages": {
    # The whole line is given.
    "length of a list": ("pub fn f(a: Vec<i64>) -> u64 { a.size() }", "Here: `pub fn f(a: Vec<i64>) -> u64 { a.len() }`",
        "pub fn f(a: Vec<i64>) -> u64 { a.len() }"),
    "one of two lengths": ("pub struct Boat { pub speed: f64 = 0.0, pub cargo: Vec<str> = [] }\npub fn f(b: Boat, a: str) -> u64 { b.cargo.size() + a.len() }", "Here: `pub fn f(b: Boat, a: str) -> u64 { b.cargo.len() + a.len() }`",
        "pub struct Boat { pub speed: f64 = 0.0, pub cargo: Vec<str> = [] }\npub fn f(b: Boat, a: str) -> u64 { b.cargo.len() + a.len() }"),
    "number as a text": ("pub struct Boat { pub speed: f64 = 0.0, pub cargo: Vec<str> = [] }\npub fn f(b: Boat) -> str { b.speed.to_string() }", 'Here: `pub fn f(b: Boat) -> str { "${b.speed}" }`',
        'pub struct Boat { pub speed: f64 = 0.0, pub cargo: Vec<str> = [] }\npub fn f(b: Boat) -> str { "${b.speed}" }'),
    "list as a text": ('pub fn f(a: Vec<str>) -> str { a.join(", ") }', 'Here: `pub fn f(a: Vec<str>) -> str { std.text.join(a, ", ") }`',
        'pub fn f(a: Vec<str>) -> str { std.text.join(a, ", ") }'),
    "collect": ("pub fn f(a: Vec<i64>) -> Vec<i64> { a.map({ x => x + 1 }).collect() }", "Here: `pub fn f(a: Vec<i64>) -> Vec<i64> { a.map({ x => x + 1 }) }`",
        "pub fn f(a: Vec<i64>) -> Vec<i64> { a.map({ x => x + 1 }) }"),
    "set in a map": ('pub fn f(mut a: Map<str, i64>) { a.set("a", 1) }', 'Here: `pub fn f(mut a: Map<str, i64>) { a.insert("a", 1) }`',
        'pub fn f(mut a: Map<str, i64>) { a.insert("a", 1) }'),
    "misspelled field": ("pub struct Boat { pub speed: f64 = 0.0, pub cargo: Vec<str> = [] }\npub fn f(b: Boat) -> f64 { b.sped }", "Here: `pub fn f(b: Boat) -> f64 { b.speed }`",
        "pub struct Boat { pub speed: f64 = 0.0, pub cargo: Vec<str> = [] }\npub fn f(b: Boat) -> f64 { b.speed }"),
    "misspelled type": ("pub struct Ship {}\npub fn f() -> Shpi { Ship {} }", "Here: `pub fn f() -> Ship { Ship {} }`",
        "pub struct Ship {}\npub fn f() -> Ship { Ship {} }"),
    "clamp in a rule": ("pub fn f(a: i64) -> i64 { clamp(a, 0, 10) }", "Here: `pub fn f(a: i64) -> i64 { gdblood.clamp(a, 0, 10) }`",
        "pub fn f(a: i64) -> i64 { gdblood.clamp(a, 0, 10) }"),
    "len as a function": ("pub fn f(a: Vec<i64>) -> u64 { len(a) }", "Here: `pub fn f(a: Vec<i64>) -> u64 { a.len() }`",
        "pub fn f(a: Vec<i64>) -> u64 { a.len() }"),
    "range": ("pub fn f(a: i64) -> i64 { let n: i64 = 0; for i in range(a) { n += i }; n }", "Here: `pub fn f(a: i64) -> i64 { let n: i64 = 0; for i in 0..a { n += i }; n }`",
        "pub fn f(a: i64) -> i64 { let n: i64 = 0; for i in 0..a { n += i }; n }"),
    "float as a function": ("pub fn f(a: i64) -> f64 { float(a) }", "Here: `pub fn f(a: i64) -> f64 { a.to_f64() }`",
        "pub fn f(a: i64) -> f64 { a.to_f64() }"),
    "float of a text": ("pub fn f(a: str) -> f64 { float(a) }", "or `parse_f64`", "pub fn f(a: str) -> f64 { let n: Option<f64> = try std.num.parse_f64(a); n ?? 0.0 }"),
    "abs in a rule": ("pub fn f(a: f64) -> f64 { abs(a) }", "Here: `pub fn f(a: f64) -> f64 { gdblood.abs(a) }`",
        "pub fn f(a: f64) -> f64 { gdblood.abs(a) }"),
    "sine in a rule": ("pub fn f(a: f64) -> f64 { sin(a) }", "Here: `pub fn f(a: f64) -> f64 { std.f64.sin(a) }`",
        "pub fn f(a: f64) -> f64 { std.f64.sin(a) }"),
    "print with Godot": ("pub fn f(a: i64) needs { gdblood.Godot } { print(a) }", 'Here: `pub fn f(a: i64) needs { gdblood.Godot } { gdblood.print_godot("$a") }`',
        'pub fn f(a: i64) needs { gdblood.Godot } { gdblood.print_godot("$a") }'),
    "Input by its class": ('pub fn f() -> bool needs { gdblood.Godot } { Input.is_action_pressed("a") }', 'Here: `pub fn f() -> bool needs { gdblood.Godot } { gdblood.Input.is_action_pressed("a") }`',
        'pub fn f() -> bool needs { gdblood.Godot } { gdblood.Input.is_action_pressed("a") }'),
    "Input itself by its class": ("pub fn f() -> gdblood.Object needs { gdblood.Godot } { Input.as_object() }", "Here: `pub fn f() -> gdblood.Object needs { gdblood.Godot } { gdblood.Input.singleton().as_object() }`",
        "pub fn f() -> gdblood.Object needs { gdblood.Godot } { gdblood.Input.singleton().as_object() }"),
    "connect by its class": ('pub fn f() needs { gdblood.Godot } { let _ = Input.connect("joy", gdblood.Callable.none()) }', 'Here: `pub fn f() needs { gdblood.Godot } { let _ = gdblood.Input.singleton().as_object().connect("joy", gdblood.Callable.none()) }`',
        'pub fn f() needs { gdblood.Godot } { let _ = gdblood.Input.singleton().as_object().connect("joy", gdblood.Callable.none()) }'),
    "text that looks like a form": ('pub fn f(a: str) -> bool { a.begins_with("@r@a") }', 'Here: `pub fn f(a: str) -> bool { a.starts_with("@r@a") }`',
        'pub fn f(a: str) -> bool { a.starts_with("@r@a") }'),
    "number in a comparison": ("pub fn f() -> bool { -1 < 0 }", "Here: `pub fn f() -> bool { -1i64 < 0 }`",
        "pub fn f() -> bool { -1i64 < 0 }"),
    "fraction in a call": ("pub fn f() -> f64 { std.num.max(1.5, 2.0) * 2.0 }\npub fn g() -> bool { std.num.max(1.5, 2.0) == 2.0 }", "Here: `pub fn g() -> bool { std.num.max(1.5f64, 2.0) == 2.0 }`",
        "pub fn g() -> bool { std.num.max(1.5f64, 2.0) == 2.0 }"),
    "map of nothing known": ("pub fn f() { let m = Map.new() }", "`let m: Map<str, i64> = Map.new()`", "pub fn f() { let m: Map<str, i64> = Map.new() }"),
    "list of nothing known": ("pub fn f() { let xs = [] }", "`let xs: Vec<i64> = []`", "pub fn f() { let xs: Vec<i64> = [] }"),
    "numbers in a pair": ("pub fn f() { let p = (1, 2.0) }", "`(1i64, 2.0f64)`", "pub fn f() { let p = (1i64, 2.0f64) }"),
    "misspelled derive": ("@derive(gdblood.Class)\npub struct Boat.State { pub node: gdblood.Node }\n@derive(gdblood.Signl)\npub struct Boat.Sunk { pub depth: f64 }", "Here: `@derive(gdblood.Signal)`", "pub struct Sunk { pub depth: f64 }"),
}}

# What the code to write in a fix stands for. It is put there and compiled.
REPLACED = {
    "part of a property": "me.node().position.x -= 5.0",
    "part of a property that is called": "me.node().position().x += 5.0",
    "part of a property of a variable": "node.position.y = 5.0",
    "vector that is multiplied": "me.node().scale *= 2.0",
    "assigned property": "me.node().position = position",
    "property that is read": "me.node().position.x",
    "assigned field": "me.clicks += 1",
    "flag that is no list": ".EXPAND",
    "queue_free by Godot's other name": "free()",
    "handler with other arguments": "pub fn ClickCounter.clicked(me: ClickCounter, times: i64)",
    "result as the last line": "me.node().is_visible()",
    "result to give back as the last line": "me.node().create_tween()",
    "result in a last if": "1i64",
    "number without a type": "let goal = if me.clicks() > 1 { 0.0 } else { 1.0 }",
    "large number without a type": "let big = 1e5",
    "less of a singleton's property": "engine.max_fps -= 10",
    "times a singleton's property": "engine.time_scale *= 2.0",
    "a singleton's property": "engine.max_fps = 60",
    "read of a singleton's property": "gdblood.Engine.singleton().max_fps",
}
# These show a form with other names than the author's, or a line to add.
ONLY_FORMS = ["operator between vectors", "hash of a float", "reference not given back"]

# Closures of `edit`, and what `check` advises. Those without advice are right, which the running game says too: "calls in edit when they run"
# compares the two. `other` is a second object. That it may be the same one cannot be seen in the code.
IN_EDIT = [
    ('me.edit() { mut s => s.clicks += 1; s.button.set_text("x") }', 's.button.set_text("x")', "then `button.set_text(\"x\")`"),
    ("me.edit_in_place() { mut s => s.clicks += 1; tell_twice(s.button) }", "tell_twice(s.button)", "then `tell_twice(button)`"),
    ('me.edit_in_place() { mut s => gdblood.Frozen.new([1i64]).read_with(mut s) { _list, mut s => s.button.set_text("x") } }', 's.button.set_text("x")', "only when it is made here"),
    ("me.edit() { mut s => s.clicks += 1; other.tell_all() }", "other.tell_all()", "`other.tell_all()` after the `edit`"),
    ("me.edit() { mut s => s.clicks += other.node().get_child_count(false) }", "other.node().get_child_count(false)", "before the `edit`"),
    ('me.edit() { mut s => s.clicks += 1; other.edit() { mut o => o.clicks += 1; o.button.set_text("y") } }', 'o.button.set_text("y")', "after the outermost `edit`"),
    ('me.edit() { mut s => s.clicks += 1; other.read() { o => o.button.set_text("z") } }', 'o.button.set_text("z")', "only when it is made here"),
    ('me.edit() { mut s => if s.clicks < 9 { s.button.set_text("x") } }', 's.button.set_text("x")', "only when it is made here"),
    ('me.edit() { mut s => let n = s.clicks + 1; other.button().set_text("$n"); s.clicks = n }', 'other.button().set_text("$n")', "return what the call needs, and call after it"),
    # Inside a text.
    ('me.edit() { mut s => s.clicks = "${other.node().get_name()}".len().to_i64() }', "other.node().get_name()", "write `let name = other.node().get_name()` before the `edit`"),
    ("me.edit() { mut s => s.clicks += 1; world_tell(other) }", "world_tell(other)", "`world_tell(other)` after the `edit`"),
    ('me.edit() { mut s => gdblood.print_godot("${s.clicks}") }', "gdblood.print_godot(", "then `gdblood.print_godot("),
    ('me.edit() { mut s => s.clicks += 1; each_click(2) { _n => () } }', "each_click(2) { .. }", "after the `edit`"),
    ('me.edit() { mut s => s.clicks += 1; with_filling() { flag => if flag { gdblood.print_godot("fill") } } }', 'gdblood.print_godot("fill")', "only when it is made here"),
    ("me.edit() { mut s => s.clicks += 1; [other][0].tell_all() }", "[other][0].tell_all()", "before or after the `edit`"),
    # Through helpers in two files.
    ("me.edit() { mut s => s.clicks += 1; tell_from_afar(other) }", "tell_from_afar(other)", "`tell_from_afar(other)` after the `edit`"),
    *((code, "", "") for code in (
        "me.edit() { mut s => s.clicks += score_from_afar(other) }",
        "me.edit() { mut s => s.clicks += other.clicks() }",
        "me.edit() { mut s => s.clicks += 1; other.set_clicks(s.clicks) }",
        "me.edit() { mut s => s.clicks += 1; other.add_clicks(2) }",
        "me.edit() { mut s => s.clicks += 1; other.edit() { mut o => o.clicks += 1 } }",
        "me.edit_in_place() { mut s => s.clicks += other.read() { o => o.clicks } }",
        # Functions that name the engine in their `needs`, and only reach the fields.
        "me.edit() { mut s => s.clicks += other.score() }",
        "me.edit() { mut s => s.clicks += other.best_score() }",
        "me.edit() { mut s => s.clicks += 1; other.raise() }",
        "me.edit() { mut s => s.clicks += world_score(other) }",
        # On something that has no plain name.
        "let all = [other]; me.edit() { mut s => s.clicks += all[0].score() }",
        "let none: Option<ClickCounter> = .None; me.edit() { mut s => s.clicks += (none ?? other).best_score() }",
        # Neither runs a script.
        "me.edit() { mut s => s.clicks += if gdblood.Engine.singleton().is_null() { 0 } else { 1 } }",
        "let style = gdblood.StyleBoxFlat.new(); me.edit() { mut s => s.clicks += 1; let _ = style.until_return() }",
        # Blood lets an inlined closure give away a value from around it.
        'let parts = ["a"]; me.edit() { mut s => let mine = parts; s.clicks += mine.len().to_i64() }',
        "let _ = me.edit() { mut s => s.clicks += 1; me.handle() }",
        "let it = me; it.edit() { mut s => s.clicks = it.double(3) }",
        "me.edit() { mut s => s.clicks = me.title() }",
        "provide { Dice.Six } { me.edit() { mut s => s.clicks = me.rolled() } }",
        "let _ = me.edit() { mut s => s.clicks += 1; me.to_node() }",
        "let _ = me.edit() { mut s => s.button.to_node() }",
        'each_click(2) { n => gdblood.print_godot("$n") }',
        'with_filling() { flag => if flag { gdblood.print_godot("fill") } }',
        "me.edit() { mut s => for n in 0..2 { s.clicks += n.to_i64() } }",
        "me.edit() { mut s => s.clicks += (gdblood_state.Libm.sin(1.0) + gdblood.sin(1.0) + gdblood.Vector2.ONE.angle().to_f64()).to_i64() + gdblood.randi() }",
        "let rows = me.edit() { mut s => s.clicks += 1; gdblood.Frozen.new([s.clicks]) }; me.edit() { mut s => s.clicks = rows.read() { list => list[0] } }",
        "let rows = gdblood.Frozen.new([1i64]); me.edit_in_place() { mut s => rows.read_with(mut s) { list, mut s => s.clicks += list[0] } }",
        "let rows = gdblood.Frozen.new([1i64]); me.edit() { mut s => rows.read_with(mut s) { list, mut s => s.clicks += list[0] } }",
        "let run = gdblood.Run.none(); me.edit() { mut s => if run.is_running() { run.cancel(); s.clicks = 0 } }",
        "let target = me.node().as_object(); me.edit() { mut s => if target.is_alive() && s.button.is_alive() && ClickCounter.downcast(target) is .Some(_) { s.clicks = 0 } }",
        "me.edit() { mut s => s.clicks += (gdblood.Variant.Int(2).to<i64>() ?? 0) + gdblood.str([.Int(4)]).len().to_i64() }",
        "let tin = Tin {}; tin.edit_all() { mut t => t.clicks = me.clicks() }",
    )),
]

# What the closures call.
FOR_EDIT = """
pub fn tell(button: gdblood.Button) needs { gdblood.Godot } { button.set_text("x") }
pub fn tell_twice(button: gdblood.Button) needs { gdblood.Godot } { tell(button) }
pub fn ClickCounter.tell_all(me: ClickCounter) needs { gdblood.Godot } { tell_twice(me.button()) }
pub fn ClickCounter.score(me: ClickCounter) -> i64 needs { gdblood.Godot } { me.clicks() * 2 }
pub fn ClickCounter.best_score(me: ClickCounter) -> i64 needs { gdblood.Godot } { me.score() + 1 }
pub fn ClickCounter.raise(me: ClickCounter) needs { gdblood.Godot } { me.edit() { mut s => s.clicks += 1 } }
/// The engine under a name of the author's.
pub bundle World = { gdblood.Godot }
pub bundle Worlds = { World }
pub fn world_score(counter: ClickCounter) -> i64 needs { Worlds } { counter.clicks() + 1 }
pub fn world_tell(counter: ClickCounter) needs { World } { counter.tell_all() }
pub struct Tin { pub clicks: i64 = 0 }
pub fn Tin.edit_all(mut t: Tin, body: |mut Tin|) { body(mut t) }
pub trait Titled { fn title(x: Self) -> i64 }
impl Titled for ClickCounter { fn title(_x: ClickCounter) -> i64 { 4 } }
pub service Dice { fn roll() -> i64 }
pub layer Dice.Six: Dice { fn roll() -> i64 { 6 } }
pub fn ClickCounter.double(_me: ClickCounter, a: i64) -> i64 { a * 2 }
pub fn ClickCounter.rolled(_me: ClickCounter) -> i64 needs { Dice } { Dice.roll() }
pub fn ClickCounter.handle(me: ClickCounter) -> gdblood.Control needs { gdblood.Godot } { gdblood.Control.from_id(me.node().id) }

/// A closure of the author's own may call the engine.
pub fn each_click(count: u64, body: |u64| -> ()) needs { gdblood.Godot } {
    gdblood.print_godot("clicks")
    for n in 0..count { body(n) }
}
/// Standard parenthesized closure syntax must also be recognized.
pub fn with_filling(set_filling: (bool) -> ()) needs { gdblood.Godot } {
    set_filling(true)
}
""" + "".join(f"\n/// @method\npub fn ClickCounter.case_{i}(me: ClickCounter, other: ClickCounter) needs {{ gdblood.Godot }} {{\n    " + code.replace("; me.edit", "\n    me.edit").replace("; it.edit", "\n    it.edit").replace("; tin.", "\n    tin.")
    + "\n}\n" for i, (code, _, _) in enumerate(IN_EDIT))

# In the other file. They call back into the first.
FAR_FOR_EDIT = """
pub fn tell_from_afar(counter: ClickCounter) needs { gdblood.Godot } { counter.tell_all() }
pub fn score_from_afar(counter: ClickCounter) -> i64 needs { gdblood.Godot } { counter.best_score() }
"""

# Beside this one, an `edit` counts only where the type of its object is known.
OWN_EDIT = """
/// Its `edit` has nothing to do with the one of a class. Blood inlines neither.
pub struct Pad { pub lines: i64 = 0 }
pub fn Pad.edit(mut p: Pad, body: |mut Pad| -> ()) needs { gdblood.Godot } { if p.lines > 3 { p.lines = 0; p.edit(body) } else { body(mut p) } }
@cold pub fn Pad.edit_in_place(mut p: Pad, body: |mut Pad| -> ()) needs { gdblood.Godot } { body(mut p) }

pub fn Pad.fill(mut pad: Pad) needs { gdblood.Godot } {
    pad.edit() { mut p => gdblood.print_godot("${p.lines}"); p.lines += 1 }
    pad.edit_in_place() { mut p => gdblood.print_godot("${p.lines}"); p.lines += 1 }
}
"""

# Calls each `case_..` and prints the numbers of those that the game reports, and what it says when both objects are the same.
RUN_IN_EDIT = """extends SceneTree

class ErrorLog extends Logger:
	var text := ""

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, _error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		text += (rationale if rationale else code) + "\\n"

func _initialize() -> void:
	var errors := ErrorLog.new()
	OS.add_logger(errors)
	var counters: Array[Node] = [ClassDB.instantiate("ClickCounter"), ClassDB.instantiate("ClickCounter")]
	for counter in counters:
		root.add_child(counter)
	await process_frame
	errors.text = ""
	var reported := []
	for i in %d:
		counters[0].call("case_%%d" %% i, counters[1])
		if errors.text != "":
			reported.append(i)
			if not errors.text.contains("engine call inside `edit`"):
				print("CASE %%d SAYS %%s" %% [i, errors.text])
		errors.text = ""
	print("REPORTED ", reported)
	counters[0].call("case_%d", counters[0])
	print("SAME ", errors.text.contains("`edit` closure is still running"))
	quit()
"""

# Values that Godot takes though they look wrong: an enum that converts itself, the names of Godot 3 on Blood classes and
# on Godot's own, and a field of the script that an object of a Blood class has.
ODD_CODE = """
pub enum Element { Fire, Water }
impl gdblood.GodotType for Element {
    fn variant_type() -> Option<gdblood.VariantType> { .Some(.String) }
    fn to_variant(move e: Element) -> gdblood.Variant { .String(match e { .Fire => "fire", .Water => "water" }) }
    fn from_variant(move v: gdblood.Variant) -> Option<Element> {
        match v { .String(text) => if text == "water" { .Some(.Water) } else { .Some(.Fire) }, _ => .None }
    }
}

@derive(gdblood.Class)
pub struct Spell.State { pub node: gdblood.AnimatedSprite2D, @gdblood.Class(export) pub element: Element = .Fire }

@derive(gdblood.Class)
pub struct Scout.State { pub node: gdblood.NavigationAgent2D }
"""
ODD_SCENE = """
[node name="Spell" type="Spell" parent="."]
element = "water"
frames = SubResource("frames")

[node name="Walker2" type="Walker" parent="."]
script = ExtResource("2")
mana = 3

[node name="Label" type="Label" parent="Walker2"]

[node name="Scout" type="Scout" parent="."]
time_horizon = 2.0

[node name="Sprite" type="AnimatedSprite2D" parent="."]
frames = SubResource("frames")
"""

TAKES_MANA = '\n\nfunc _set(property: StringName, _value: Variant) -> bool:\n\treturn %s\n'

# Name: what to append to which file, which scene/resource file and line `mana = 3` stands below, and why nobody can be sure
# that it is a mistake. Empty where Godot says that the value was taken.
UNSURE = {
    "`_set` that takes it": (HUD, TAKES_MANA % 'property == &"mana"', SCENE, '[node name="Hud" type="Label" parent="."]', ""),
    "`_set` in a script": (HUD, TAKES_MANA % "false", SCENE, '[node name="Hud" type="Label" parent="."]', "its script has a `_set`"),
    "`_set` in a Blood class": (WALKER, "\npub fn Walker._set(me: Walker, property: str, value: gdblood.Variant) -> bool { property == \"mana\" }\n",
        SCENE, '[node name="Walker" type="Walker" parent="."]', "`Walker` has a `_set`"),
    "`_set` on a resource that takes it": (WARES, TAKES_MANA % 'property == &"mana"', LAMP, "price = 12", ""),
    "`_set` on a resource script": (WARES, TAKES_MANA % "false", LAMP, "price = 12", "its script has a `_set`"),
}


def check(game: Path, *options: str, programs: str = os.environ["PATH"]) -> tuple[int, dict]:
    run = subprocess.run([game / "gdblood/gdblood", "check", "--json", *options, "--max-fps", os.environ.get("MAX_FPS", "10")], cwd=game, env={**os.environ, "PATH": programs}, capture_output=True, text=True, timeout=1800)
    try:
        return run.returncode, json.loads(run.stdout)
    except json.JSONDecodeError:
        sys.exit(f"`gdblood check --json` answered with {run.returncode}:\n{run.stdout}\n{run.stderr}")


def repeated(game: Path) -> str:
    """A problem that is told twice to somebody who reads the text."""
    run = subprocess.run([game / "gdblood/gdblood", "check", "--max-fps", os.environ.get("MAX_FPS", "10")], cwd=game, capture_output=True, text=True, timeout=1800)
    said = run.stdout + run.stderr
    for found in check(game)[1]["warnings"]:
        if said.count(found["message"]) != 1:
            return said
    return ""


def judge(game: Path, mistake: tuple, status: int, answer: dict) -> str:
    """Returns what is wrong with the answer, or nothing."""
    _, stage, file, part, contains = mistake
    if status != 1 or answer["ok"]:
        return f"exit status {status}, where 1 was expected"
    first = answer["problems"][0]
    if answer["stopped_at"] != stage:
        return f"found by `{answer['stopped_at']}` and not by `{stage}`"
    if first["file"] != file:
        return f"said to be in `{first['file']}` and not in `{file}`"
    lines = (game / file).read_text().split("\n")
    if first["line"] == 0 or part and part not in lines[first["line"] - 1]:
        return f"said to be in line {first['line']}, which does not contain `{part}`"
    if stage == "types" and "] rejected " not in first.get("blood_says", first["message"]):
        return "Blood's own text is gone"
    if "blood_says" in first:
        call = re.sub(r"^let _ = |^if | is \.Some\(it\).*|\.release\(\)$", "", first["fix"].split("`")[1])
        if not lines[first["line"] - 1][first["column"] - 1:].startswith(call):
            return f"said to be in column {first['column']}, where `{call}` does not begin"
    if contains not in first["message"] + first["fix"]:
        return f"the answer does not contain {contains}"
    return ""


def without_binutils(folder: Path) -> str:
    """A PATH for a computer without the programs of binutils, made in `folder`."""
    folder.mkdir()
    for place in os.environ["PATH"].split(":"):
        for program in Path(place).glob("*"):
            if not program.name.endswith(("addr2line", "objdump", "strip", "objcopy", "readelf")) and not (folder / program.name).is_symlink():
                (folder / program.name).symlink_to(program)
    return str(folder)


def godots(game: Path) -> list[str]:
    """The processes that run a game for `check`."""
    found = []
    for process in Path("/proc").glob("[0-9]*/cmdline"):
        try:
            words = process.read_bytes()
        except OSError:
            continue
        if str(game / "godot").encode() in words and b"check_scenes.gd" in words:
            found.append(process.parent.name)
    return found


def leaves_godot(game: Path) -> bool:
    """Whether Godot goes on when `check` is killed."""
    with subprocess.Popen([game / "gdblood/gdblood", "check", "--frames", "600"], cwd=game, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as run:
        while not godots(game):
            assert run.poll() is None, "`check` ended before it ran the game"
            time.sleep(0.2)
        run.kill()
    time.sleep(2)
    return bool(godots(game))


def set_back(game: Path) -> None:
    for path, name in GOOD.items():
        shutil.copy(ROOT / "scripts/check_command" / name, game / path)


def replace(game: Path, path: str, old: str, new: str) -> None:
    text = (game / path).read_text()
    assert old in text, f"{path} has no `{old}`"
    (game / path).write_text(text.replace(old, new, 1))


def append(game: Path, path: str, text: str) -> None:
    with (game / path).open("a") as file:
        file.write(text)


# Each of these makes one mistake and returns what is wrong with the answer, or nothing.

def try_line(game: Path, name: str, problem: dict) -> str:
    """Puts the code that a fix says to write in the place of the wrong one, and returns why Blood refuses it, or nothing."""
    written = re.search(r"[Ww]rite `([^`]*)`", problem["fix"])
    if problem["stage"] != "types" or name in ONLY_FORMS or not written or ".." in written[1]:
        return f"no line to write, and REPLACED has it: {problem['fix']}" if name in REPLACED else ""
    if name not in REPLACED:
        return f"REPLACED does not say what `{written[1]}` stands for"
    replace(game, problem["file"], REPLACED[name], written[1])
    status, answer = check(game, "--quick")
    return "" if status == 0 or answer["stopped_at"] == "tests" else f"`{written[1]}` does not compile\n{json.dumps(answer, indent=2)}"


def try_mistake(game: Path, name: str) -> str:
    for path, old, new in MISTAKES[name][0]:
        replace(game, path, old, new)
    # Nothing else is slow enough for the limit to matter, and these two only wait for it.
    status, answer = check(game, *(["--patience", "3"] if name.startswith("loop without an end") else []))
    wrong = judge(game, MISTAKES[name], status, answer)
    if name == "value of a short enum" and answer["problems"][0]["fix"]:
        wrong = "Blood names every value, and gdblood repeats them"
    wrong = wrong or try_line(game, name, answer["problems"][0])
    return f"{wrong}\n{json.dumps(answer, indent=2)}" if wrong else ""


def try_not_ours(game: Path, name: str) -> str:
    append(game, COUNTER, f"\n{NOT_OURS[name]}\n")
    status, answer = check(game)
    own = subprocess.run([os.environ.get("BLOOD", "blood"), "check", "ball"], cwd=game, capture_output=True, text=True, timeout=600)
    said = own.stdout + own.stderr
    if status != 1 or not all("] rejected " in found["message"] and found["message"] in said for found in answer["problems"]) or any(found["fix"] for found in answer["problems"]):
        return f"not Blood's words alone\n{json.dumps(answer, indent=2)}\n{said}"
    return ""


def try_unsure(game: Path, name: str) -> str:
    path, code, target, header, reason = UNSURE[name]
    append(game, path, code)
    replace(game, target, header, header + "\nmana = 3")
    status, answer = check(game)
    said = [found for found in answer["warnings"] if "no property `mana`" in found["message"]]
    if status != 0 or len(said) != (1 if reason else 0) or reason and (said[0]["file"] != target or reason not in said[0]["message"]):
        return f"not {'a warning with its reason' if reason else 'silent'}\n{json.dumps(answer, indent=2)}"
    if not reason:
        return ""
    told = repeated(game)
    return f"not told once\n{told}" if told else ""


def try_calls_in_edit(game: Path, _name: str) -> str:
    def compare(wrong_elsewhere: int = 0) -> str:
        status, answer = check(game)
        said = [found for found in answer.get("problems", []) if found["file"] == COUNTER]
        lines = (game / COUNTER).read_text().split("\n")
        refused = [(code, call, cure) for code, call, cure in IN_EDIT if call]
        if status != 1 or len(answer["problems"]) != len(refused) + wrong_elsewhere or any("inside `edit`" in found["message"] or "same object's `edit`" in found["message"] for found in answer["warnings"]) or any(
                lines[found["line"] - 1].strip() != code or call not in found["message"] or cure not in found["fix"] for found, (code, call, cure) in zip(said, refused)):
            return f"not one error for each wrong call\n{json.dumps(answer, indent=2)}"
        return ""

    append(game, COUNTER, FOR_EDIT)
    append(game, WALKER, FAR_FOR_EDIT)
    if wrong := compare():
        return wrong
    counter = (game / COUNTER).read_text()
    append(game, COUNTER, "\npub fn ClickCounter.twice(me: ClickCounter) needs { gdblood.Godot } { me.edit() { mut s => s.clicks += me.clicks() } }\n")
    _, answer = check(game)
    if not any("`me.clicks(..)`" in found["message"] and "not `me`" in found["fix"] for found in answer.get("problems", [])):
        return f"no error for the object that the `edit` locked\n{json.dumps(answer, indent=2)}"
    (game / COUNTER).write_text(counter)
    for command in ("build", "test"):
        told = subprocess.run([game / "gdblood/gdblood", command], cwd=game, capture_output=True, text=True, timeout=1800)
        if told.returncode != 0 or 's.button.set_text(..)` runs inside `edit`' not in told.stdout + told.stderr:
            return f"`{command}` does not warn\n{told.stdout}\n{told.stderr}"
    append(game, COUNTER, OWN_EDIT)
    if wrong := compare():
        return f"beside an `edit` of the author's: {wrong}"
    append(game, WALKER, "\npub fn half(clicks: i64) -> bool { clicks / 2 }\n")
    if wrong := compare(1):
        return f"beside a mistake in another file: {wrong}"
    append(game, WALKER, "\n/// @handlr\npub fn third(clicks: i64) -> i64 { clicks / 3 }\n")
    # That function belongs to no class either, which is told too.
    wrong = compare(3)
    return f"beside a mistake in a marker: {wrong}" if wrong else ""


def try_running_edits(game: Path, _name: str) -> str:
    """The running game reports just the calls that `check` refuses."""
    append(game, COUNTER, FOR_EDIT)
    append(game, WALKER, FAR_FOR_EDIT)
    built = subprocess.run([game / "gdblood/gdblood", "build"], cwd=game, capture_output=True, text=True, timeout=1800)
    same = next(i for i, (code, _, _) in enumerate(IN_EDIT) if "other.clicks()" in code)
    (game / "godot/run_edits.gd").write_text(RUN_IN_EDIT % (len(IN_EDIT), same))
    godot = os.environ["GODOT"].split(":")[0]
    subprocess.run([godot, "--headless", "--path", "godot", "--import"], cwd=game, capture_output=True, timeout=1800)
    ran = subprocess.run([godot, "--headless", "--path", "godot", "--script", "res://run_edits.gd"], cwd=game, capture_output=True, text=True, timeout=1800)
    (game / "godot/run_edits.gd").unlink()
    wanted = [i for i, (_, call, _) in enumerate(IN_EDIT) if call]
    if f"REPORTED {wanted}\n" not in ran.stdout or "SAME true" not in ran.stdout or " SAYS " in ran.stdout:
        return f"not just {wanted}\n{built.stdout}\n{built.stderr}\n{ran.stdout}\n{ran.stderr}"
    return ""


def try_named_nodes(game: Path, _name: str) -> str:
    """The name of a field says which node it is. `check --quick` compares it with the scenes."""
    replace(game, WALKER, "pub label: gdblood.Label = gdblood.Label.none()", "pub label: gdblood.Label")
    wrong = []

    def expect(what: str, *said: str) -> None:
        status, answer = check(game, "--quick")
        found = " ".join(one["file"] + " " + one["message"] + " " + one["fix"] for one in answer.get("problems", []))
        if status != (1 if said else 0) or any(word not in found for word in said) or said and answer["not_checked"] != ["build", "run"]:
            wrong.append(f"{what}: {json.dumps(answer, indent=2)}")

    node = '[node name="Label" type="Label" parent="Walker"]\n'
    expect("a node that is there")
    replace(game, SCENE, node, node.replace('"Label" type', '"Place" type'))
    expect("a renamed node", WALKER, "there is none, only `Place`")
    replace(game, SCENE, node.replace('"Label" type', '"Place" type'), node.replace('type="Label"', 'type="Button"'))
    expect("another class", WALKER, "is a Button")
    replace(game, SCENE, node.replace('type="Label"', 'type="Button"'), node + "\n" + node.replace("Walker", "Walker/Label"))
    expect("two nodes", "`Label`, `Label/Label`", '`@gdblood.Class(node: "Label")`')
    replace(game, WALKER, "pub label: gdblood.Label", '@gdblood.Class(node: "Label") pub label: gdblood.Label')
    expect("the fix for two nodes")
    return "\n".join(wrong)


def try_unmarked_setter(game: Path, _name: str) -> str:
    """A rule that is named like gdblood's setter runs in its place."""
    append(game, COUNTER, "\npub fn ClickCounter.State.set_clicks(mut s: ClickCounter.State, clicks: i64) { s.clicks = clicks * 2 }\n")
    replace(game, COUNTER, "    me.set_button(button)\n", '    me.set_button(button)\n    me.set_clicks(2)\n    gdblood.push_warning([.String("now ${me.clicks()}")])\n')
    status, answer = check(game)
    said = [found["message"] for found in answer["warnings"]]
    if status != 0 or len(said) != 2 or "now 4" not in said or not any("runs your rule `ClickCounter.State.set_clicks`" in text for text in said):
        return json.dumps(answer, indent=2)
    return ""


def try_class_of_a_scene(game: Path, _name: str) -> str:
    """The game has no binding for a class, a property or a signal that only a scene names, and needs none."""
    append(game, WALKER, '\n/// @method\npub fn Walker.bell(_me: Walker) needs { gdblood.Godot } { gdblood.push_warning([.String("the bell rang")]) }\n')
    append(game, SCENE, '\n[node name="Bell" type="Timer" parent="."]\nwait_time = 0.1\none_shot = true\nautostart = true\n'
        '\n[connection signal="timeout" from="Bell" to="Walker" method="bell"]\n')
    status, answer = check(game)
    # Other mistakes may have brought the binding already, and a class stays while the author works.
    if status != 0 or [found["message"] for found in answer["warnings"]] != ["the bell rang"] or (game / ".gdblood/engine/gdblood/generated/classes/timer.blood").exists():
        return json.dumps(answer, indent=2)
    return ""


def try_renamed_field(game: Path, _name: str) -> str:
    """What the build finds in the files and what Godot finds when it opens them are one problem, with the cure."""
    replace(game, WALKER, "pub steps", "@gdblood.Class(export) pub steps")
    replace(game, SCENE, "position = Vector2(100, 100)", "position = Vector2(100, 100)\nsteps = 3")
    status, answer = check(game)
    if status != 0 or answer["warnings"]:
        return f"an exported field with a value: {json.dumps(answer, indent=2)}"
    (game / WALKER).write_text(re.sub(r"\b(set_|add_)?steps\b", r"\1paces", (game / WALKER).read_text()))
    status, answer = check(game)
    about = [found for found in answer.get("problems", []) + answer["warnings"] if "steps" in found["message"]]
    if status != 1 or len(about) != 1 or about[0]["line"] == 0 or "gdblood rename Walker.steps Walker.paces" not in about[0]["fix"]:
        return json.dumps(answer, indent=2)
    built = subprocess.run([game / "gdblood/gdblood", "build"], cwd=game, capture_output=True, text=True, timeout=1800)
    said = built.stdout + built.stderr
    if built.returncode != 0 or said.count("warning: ") != 1 or "gdblood rename Walker.steps Walker.paces" not in said:
        return f"`build` does not warn once\n{said}"
    return ""


def try_odd_values(game: Path, _name: str) -> str:
    append(game, WALKER, ODD_CODE)
    # As a field of the class first, so that gdblood remembers the name.
    code = (game / WALKER).read_text()
    replace(game, WALKER, "    pub steps", "    @gdblood.Class(export) pub mana: i64 = 1\n    pub steps")
    subprocess.run([game / "gdblood/gdblood", "build"], cwd=game, check=True, capture_output=True, timeout=1800)
    (game / WALKER).write_text(code)
    script = game / "godot/moth.gd"
    script.write_text("extends Walker\n@export var mana := 2\n")
    replace(game, SCENE, "[node ", '[ext_resource type="Script" path="res://moth.gd" id="2"]\n\n[sub_resource type="SpriteFrames" id="frames"]\n\n[node ')
    replace(game, SCENE, "\n[connection ", ODD_SCENE + "\n[connection ")
    try:
        status, answer = check(game)
        built = subprocess.run([game / "gdblood/gdblood", "build"], cwd=game, capture_output=True, text=True, timeout=1800)
    finally:
        script.unlink()
    if status != 0 or answer["warnings"] or "warning" in built.stderr + built.stdout:
        return f"{json.dumps(answer, indent=2)}\n{built.stdout}{built.stderr}"
    return ""


def try_hang_without_binutils(game: Path, _name: str) -> str:
    """Godot's crash handler then fails with an error of its own, which is not the game's."""
    hang = MISTAKES["loop without an end in a script"]
    for path, old, new in hang[0]:
        replace(game, path, old, new)
    status, answer = check(game, "--patience", "3", programs=without_binutils(game.parent / "programs"))
    wrong = judge(game, hang, status, answer)
    if wrong or len(answer["problems"]) != 1:
        return f"{wrong}\n{json.dumps(answer, indent=2)}"
    return ""


def try_other_languages(game: Path, name: str) -> str:
    """Each mistake is a file with a namespace of its own, so that one run finds all of them."""
    forms = FORMS[name]

    def write(which: int) -> dict[str, str]:
        files = {}
        for number, (form, said) in enumerate(forms.items()):
            files[f"ball/form{number}.blood"] = form
            (game / f"ball/form{number}.blood").write_text(f"namespace ball.form{number}\n\n{said[which]}\n")
        return files

    files = write(0)
    _, answer = check(game, "--quick")
    fixes = {}
    given = {}
    for found in answer.get("problems", []):
        fixes[found["file"]] = fixes.get(found["file"], "") + found["fix"]
        if line := re.search("Here: `(.*?)`", found["fix"]):
            given.setdefault(found["file"], {})[found["line"]] = line[1]
    wrong = [f"{form}: {fixes.get(file, 'no error')!r} does not contain {forms[form][1]}" for file, form in files.items() if forms[form][1] not in fixes.get(file, "")]
    write(2)
    status, answer = check(game, "--quick")
    if status != 0:
        wrong.append(f"what is advised does not compile: {json.dumps(answer, indent=2)}")
    # Whoever copies a whole line needs that very line to compile.
    for file, form in files.items():
        lines = f"namespace {file[:-6].replace('/', '.')}\n\n{forms[form][0]}".splitlines()
        for number, line in given.get(file, {}).items():
            lines[number - 1] = line
        (game / file).write_text("\n".join(lines) + "\n" if file in given else f"namespace {file[:-6].replace('/', '.')}\n")
    status, answer = check(game, "--quick")
    if status != 0:
        wrong.append(f"a line to copy does not compile: {json.dumps(answer, indent=2)}")
    for file in files:
        (game / file).unlink()
    return "\n".join(wrong)


def try_silent_copies(game: Path, _name: str) -> str:
    """What gets the warning does copy, and the line that `check` advises in its place compiles and copies nothing. Blood counts."""
    pile = "ball/pile.blood"
    # A line that copies, and what reads the value after it. Where the value has no name, the advised line comes before it.
    lines = [("let from = if asked { p.rows } else { p.rough }", "from.len()"), ("let from = if asked { p.rows } else { [] }", "weigh(from)"),
        ("let from: Vec<Row> = match asked { true => p.rows, false => p.rough }", "from[0].marks.len() - 1"),
        ("let from = { let a = asked; if a { p.rows } else { [] } }", "from.len()"), ("let from = match p.kept { .Some(rows) => rows, .None => p.rough }", "weigh(from)"),
        ("let from = match p.best { .Some(row) => row.marks, .None => [] }", "from.len() - 1"), ("let from = if p.best is .Some(row) { row.marks } else { [] }", "from.len() - 1"),
        ("let from = match p.pile { .Heap(rows) => rows, .Gone => [] }", "from.len()"), ("let from: Option<Vec<Row>> = if asked { p.kept } else { .None }", "if from is .Some(rows) { rows.len() } else { 0 }"),
        ("let from = p.kept ?? p.rough", "from.len()"), ("let from: view Vec<Row> = p.kept ?? []", "from.len()"), ("let from = p.kept ?? return 0", "from.len()"), ("let from = p.best ?? Row {}", "from.marks.len() - 1"),
        ("let from = load(asked) catch { NotFound => p.rows }", "from.len()"), ("let from = try { load(asked)? } catch { _ => p.rows }", "weigh(from)"),
        ("let from = loop { if asked { break p.rows }; break [] }", "from.len()"), ("let from = loop (i: u64 = 0) { if i == 3 { break p.rows }; continue(i + 1) }", "weigh(from)"),
        ("weigh(if asked { p.rows } else { p.rough })", ""), ("(match asked { true => p.rows, false => p.rough }).len()", ""), ("weigh(p.kept ?? p.rough)", ""), ("weigh(load(asked) catch { _ => p.rows })", ""), ("weigh(loop { break p.rows })", ""),
        ("count(if asked { p.rows } else { p.rough })", "")]
    # These copy too, and no line in their place is certain to lend.
    unsolved = [("let from = match made() { .Some(rows) => rows, .None => p.rows }", "from.len()"), ("let from = made() ?? p.rows", "from.len()"), ("weigh(made() ?? p.rows)", "")]
    # Blood ends a view of what such a line takes out of a `view` parameter.
    unsolved += [(line, after, "view ") for line, after in lines if "is .Some" in line or "{ .Some" in line or "{ .Heap" in line or "p.kept ??" in line and "return" not in line or "p.best ??" in line]
    # Here the copy is needed, or there is none.
    quiet = """
pub fn name_of(p: Pile, asked: bool) -> str {
    let row = if asked { p.first } else { Row { name: "x" } }
    row.name
}

pub fn label_of(p: Pile, asked: bool) -> Label {
    let row = if asked { p.first } else { Row {} }
    row.label
}

pub fn names(p: Pile, asked: bool) -> Vec<str> {
    let out: Vec<str> = []
    let row = if asked { p.first } else { Row { name: "x" } }
    out.push(row.name)
    out
}

pub fn stow(move name: str) -> u64 { name.len() }
pub fn stowed(p: Pile, asked: bool) -> u64 {
    let row = if asked { p.first } else { Row { name: "x" } }
    stow(row.name)
}

pub fn sorted(p: Pile, asked: bool) -> u64 {
    let from = if asked { p.rows } else { [] }
    from.sort_by_key() { row => row.marks.len() }
    from.dedup_by() { a, b => a.name == b.name }
    from.retain { row => row.name != "" }
    from.sort_unstable_by() { a, b => a.name.cmp(b.name) }
    from.len()
}

pub fn put(p: Pile, asked: bool) -> u64 {
    let ways = if asked { p.ways } else { Map.new() }
    ways.put("k", [1])
    let few = ways.filter() { k, _ => k != "" }
    few.len()
}

pub fn joined(p: Pile, asked: bool) -> u64 {
    let tags = if asked { p.tags } else { Set.new() }
    let both = tags.union(Set.new())
    both.len()
}

pub fn moved(asked: bool) -> u64 {
    let mine: Vec<Row> = [Row {}]
    let kept: Option<Vec<Row>> = .None
    let from = if asked { mine } else { [] }
    from.len() + (kept ?? []).len()
}
"""

    def write(bodies: list[tuple], is_counted: bool, more: str = "") -> None:
        text = ("namespace ball\n\npub struct Row { pub marks: Vec<i64> = [], pub name: str = \"\", pub label: Label = Label {} }\npub struct Label { pub text: str = \"\" }\n"
            "pub struct Pile { pub rows: Vec<Row> = [], pub rough: Vec<Row> = [], pub kept: Option<Vec<Row>> = .None, pub best: Option<Row> = .None, pub pile: Heap = .Gone, pub first: Row = Row {}, pub ways: Map<str, Vec<i64>> = Map.new(), pub tags: Set<str> = Set.new() }\npub enum Heap { Gone, Heap(Vec<Row>) }\n"
            "pub fn weigh(rows: Vec<Row>) -> u64 { rows.len() }\npub fn count(rows: [Row]) -> u64 { rows.len() }\npub fn made() -> Option<Vec<Row>> { .None }\n"
            "pub fn load(is_gone: bool) -> Vec<Row> fails { NotFound } { if is_gone { fail NotFound {} }; [] }\n")
        for number, (*body, lending) in enumerate(body if len(body) == 3 else (*body, "") for body in bodies):
            text += f"\npub fn look_{number}(p: {lending}Pile, asked: bool) -> u64 {{\n    " + "\n    ".join(line for line in body if line) + "\n}\n"
            if is_counted:
                text += (f"\n@budget(max_heap_allocs: 0)\npriv fn counted_{number}(p: Pile) -> u64 {{ look_{number}(p, true) }}\n\ntest \"look {number}\" {{\n"
                    "    let rows: Vec<Row> = [Row { marks: [1, 2] }]\n    let p = Pile { rows: rows.clone(), rough: rows.clone(), best: .Some(rows[0].clone()), pile: .Heap(rows.clone()), kept: .Some(rows) }\n"
                    f"    assert counted_{number}(p) == 1\n}}\n")
        (game / pile).write_text(text + more)

    write(lines + unsolved, True)
    status, answer = check(game, "--quick")
    failed = [found for found in answer.get("problems", []) if "heap_budget_exceeded" in found["message"]]
    if status != 1 or len(failed) != len(lines + unsolved):
        return f"not every line copies: {json.dumps(answer, indent=2)}"
    write(lines + unsolved, False, quiet)
    status, answer = check(game, "--quick")
    said = [found for found in answer.get("warnings", []) if found["file"] == pile]
    written = (game / pile).read_text().split("\n")
    if status != 0 or [written[found["line"] - 1].strip() for found in said] != [body[0] for body in lines + unsolved]:
        return f"not one warning for each line: {json.dumps(answer, indent=2)}"
    if any("`let " in found["fix"] for found in said[len(lines):]):
        return f"advises a line that does not lend: {json.dumps(said[len(lines):], indent=2)}"
    advised = []
    for (line, after), found in zip(lines, said):
        new = re.search("`(let .*?)`", found["fix"])[1]
        slices = re.search(r"or `: (\[.*?\])`", found["fix"])
        if after:
            advised.append((new, after))
        elif line.startswith("count("):
            advised.append((re.sub("view .*? =", f"{slices[1]} =", new, count=1), "count(lent)"))
        else:
            advised.append((new, "lent.len()" if line.startswith("(") else "weigh(lent)"))
    write(advised, True)
    status, answer = check(game, "--quick")
    (game / pile).unlink()
    if status != 0 or answer["warnings"]:
        return f"what is advised does not lend: {json.dumps(answer, indent=2)}"
    return ""


def try_all_at_once(game: Path, _name: str) -> str:
    """Mistakes that Blood finds at different moments, in three files, and one of gdblood's own."""
    box = "ball/box.blood"
    (game / box).write_text("namespace ball\n\npub struct Box { pub size: i64 = 1 }\npriv fn Box.twice(b: Box) -> i64 { b.size * 2 }\n"
        "pub fn Box.name(_b: Box) -> i64 { \"a box\" }\npub fn first_of(names: Vec<str>) -> str { names[0] }\n")
    replace(game, WALKER, MOVE, "me.node().set_pos(position)")
    append(game, WALKER, "\npub fn half(b: Box) -> i64 { b.twice() / 4 }\n")
    append(game, COUNTER, "\npub fn unknown() -> i64 {\n    let a: i64 = mising(1)\n    let b: i64 = \"in the same function\"\n    a + b\n}\n\n"
        "pub fn fits(_b: Bocks, _t: Traiz, n: i64) -> bool { n }\n\npub fn low(clicks: i64) -> bool { clicks }\n")
    wanted = [(box, "a box", ""), (box, "names[0]", "`x.clone()`"), (WALKER, "set_pos(", "`set_position`"), (WALKER, "b.twice()", f"in {box}:4"),
        (COUNTER, "mising(1)", ""), (COUNTER, "in the same function", ""), (COUNTER, "_b: Bocks", "Bocks"), (COUNTER, "_b: Bocks", "Traiz"), (COUNTER, "_b: Bocks", "expected `bool`"), (COUNTER, "{ clicks }", "")]
    wrong = []

    def compare() -> None:
        status, answer = check(game, "--quick")
        found = answer.get("problems", [])
        said = [(one["file"], (game / one["file"]).read_text().split("\n")[one["line"] - 1], one["message"] + one["fix"]) for one in found]
        missing = [one for one in wanted if not any(one[0] == file and one[1] in line and one[2] in text for file, line, text in said)]
        # Blood shows the line itself, with its number.
        changed = [text for _, line, text in said if "\n" in text and line not in text or "definition(s)" in text]
        if status != 1 or missing or changed or len(said) != len(wanted) or not answer["may_be_more"]:
            wrong.append(f"missing: {missing}, not as the author wrote it: {changed}\n{json.dumps(answer, indent=2)}")

    compare()
    replace(game, COUNTER, "/// @handler\n", "/// @hander\n")
    wanted.append((COUNTER, "/// @hander", "`/// @handler`"))
    compare()
    append(game, COUNTER, "pub const = 3\n")
    _, answer = check(game, "--quick")
    if not answer.get("may_be_more"):
        wrong.append(f"does not say that there may be more: {json.dumps(answer, indent=2)}")
    if left := list(game.glob("**/stand_ins.blood")):
        wrong.append(f"leaves {left}")
    (game / box).unlink()
    return "\n".join(wrong)


def try_blood_beside_check(game: Path, _name: str) -> str:
    """Whoever runs plain Blood while `check` looks further, or after it was killed there, must not hear that all is well."""
    append(game, COUNTER, "\npub fn rarely(n: i64) -> i64 { if n > 5 { mising(n) } else { 1 } }\ntest \"is rare\" { assert rarely(1) == 1 }\n"
        "pub fn never(n: i64, _all: Vec<Bocks>) -> i64 { n }\ntest \"is never\" { assert never(1, []) == 1 }\n")
    stand_ins = game / "ball/gdblood_generated/stand_ins.blood"
    looking = subprocess.Popen([game / "gdblood/gdblood", "check", "--quick"], cwd=game, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        while not stand_ins.exists():
            if looking.poll() is not None:
                return "`check` made no stand-ins"
            time.sleep(0.002)
    finally:
        looking.kill()
        looking.wait()
    # From here on it is as if `check` were still looking.
    for words in (["check"], ["test"], ["test", "ball"], ["test", "-k", "is rare"]):
        said = subprocess.run(["blood", *words], cwd=game, capture_output=True, text=True)
        if said.returncode == 0 or "`gdblood check` is looking" not in said.stdout + said.stderr:
            return f"`blood {' '.join(words)}` says {said.returncode} beside stand-ins:\n{said.stdout}{said.stderr}"
    status, answer = check(game, "--quick")
    if status != 1 or not any("mising" in problem["message"] for problem in answer.get("problems", [])) or stand_ins.exists():
        return f"after a killed check: {json.dumps(answer, indent=2)}"
    return ""


def try_killed(game: Path, _name: str) -> str:
    return "Godot goes on" if leaves_godot(game) else ""


def try_uncalled_rule(game: Path, _name: str) -> str:
    """A rule is called by the name that the object has for it."""
    replace(game, COUNTER, "    me.set_button(button)\n", "    me.set_button(button)\n    me.node().on_ready(me, ClickCounter.ENTERED)\n")
    append(game, COUNTER, "".join(f"/// @handler\npub fn ClickCounter.State.{name}(mut s: ClickCounter.State) {{ s.clicks += 1 }}\n" for name in ("entered", "left_out")))
    _, answer = check(game)
    left = " ".join(answer.get("not_checked", []))
    if "ClickCounter.left_out" not in left or "ClickCounter.entered" in left:
        return json.dumps(answer, indent=2)
    return ""


def try_deleted_class(game: Path, _name: str) -> str:
    """What was generated for a class that is gone must not be the error: the scene is."""
    (game / WALKER).unlink()
    status, answer = check(game)
    if status != 1 or len(answer["problems"]) != 1 or answer["problems"][0]["file"] != SCENE or "`Walker`, and that class is gone" not in answer["problems"][0]["message"]:
        return json.dumps(answer, indent=2)
    return ""


def try_edit_check_could_not_check(game: Path, _name: str) -> str:
    """When edit_check cannot verify `edit` closures, `check` and `check --quick` fail non-zero and never print GOOD."""
    # Plain `move items` inside `edit_in_place` is rewritten and verified directly; moving a field of a captured struct
    # (`move b.items`) still hits `[check] unsupported closure` in the non-inlined copy and must exit 2 (`could_not_check`).
    append(game, COUNTER, """
pub struct Boxed { pub items: Vec<i64> }

pub fn ClickCounter.move_field_in_edit(me: ClickCounter) needs { gdblood.Godot } {
    let b = Boxed { items: [1, 2] }
    me.edit_in_place() { mut s =>
        let taken: Vec<i64> = move b.items
        s.clicks += taken.len().to_i64()
    }
}
""")
    for flags in (["check", "--quick"], ["check", "--quick", "--json"], ["check"]):
        run = subprocess.run([game / "gdblood/gdblood", *flags], cwd=game, capture_output=True, text=True, timeout=1800)
        both = run.stdout + run.stderr
        if run.returncode != 2:
            return f"`gdblood {' '.join(flags)}` exited {run.returncode}, expected 2:\n{both}"
        if "GOOD:" in both:
            return f"`gdblood {' '.join(flags)}` printed GOOD:\n{both}"
        if "--json" in flags:
            answer = json.loads(run.stdout)
            if answer["ok"] or not answer["problems"] or answer["problems"][0]["kind"] != "could_not_check":
                return f"unexpected json:\n{run.stdout}"
        elif "could not check" not in both:
            return f"missing 'could not check':\n{both}"
    return ""


def try_ref_to_variant_refused(game: Path, _name: str) -> str:
    """Passing `Ref<T>` to `GodotType.to_variant` must fail to compile rather than leaking a reference,
    and a game's own `struct Ref<T>` must not be wrapped as `gdblood.Ref<T>`."""
    append(game, COUNTER, """
@derive(gdblood.GodotType)
pub struct Ref<T> { pub val: T }

/// @method
pub fn ClickCounter.own_ref(_me: ClickCounter) -> Ref<i64> { Ref { val: 1 } }
""")
    status, answer = check(game, "--quick")
    if status != 0 or not answer["ok"]:
        return f"game's own `struct Ref<T>` failed check:\n{json.dumps(answer, indent=2)}"
    append(game, COUNTER, """
pub fn ClickCounter.leaking_variant(_me: ClickCounter) needs { gdblood.Godot } {
    let style = gdblood.StyleBoxFlat.new()
    let _ = gdblood.GodotType.to_variant(move style)
}
""")
    status, answer = check(game, "--quick")
    if status != 1 or answer["ok"] or answer["stopped_at"] != "types":
        return f"expected compile error in types, got {status}:\n{json.dumps(answer, indent=2)}"
    if not any(".to_variant()" in problem.get("fix", "") for problem in answer.get("problems", [])):
        return f"missing `.to_variant()` hint:\n{json.dumps(answer, indent=2)}"
    return ""


def try_test_timeout(game: Path, _name: str) -> str:
    """`--test-timeout` and `GDBLOOD_TEST_TIMEOUT` override Blood's per-test timeout, and invalid values exit 2."""
    append(game, COUNTER, """
test "slow check test" {
    provide { std.sys.Clock.Live } {
        std.time.sleep(std.time.Duration { ns: 2000000000 })
    }
    assert true
}
""")
    status, answer = check(game, "--quick", "--test-timeout", "1")
    if status != 1 or answer["ok"] or answer["stopped_at"] != "tests":
        return f"expected timeout failure with --test-timeout 1, got {status}:\n{json.dumps(answer, indent=2)}"
    status, answer = check(game, "--quick", "--test-timeout", "10")
    if status != 0 or not answer["ok"]:
        return f"expected pass with --test-timeout 10, got {status}:\n{json.dumps(answer, indent=2)}"
    env = {**os.environ, "GDBLOOD_TEST_TIMEOUT": "10"}
    run = subprocess.run([game / "gdblood/gdblood", "check", "--quick", "--json"], cwd=game, env=env, capture_output=True, text=True, timeout=1800)
    if run.returncode != 0 or not json.loads(run.stdout)["ok"]:
        return f"expected pass with GDBLOOD_TEST_TIMEOUT=10, got {run.returncode}:\n{run.stdout}{run.stderr}"
    status, answer = check(game, "--quick", "--test-timeout", "0")
    if status != 2 or answer["ok"]:
        return f"expected exit 2 for --test-timeout 0, got {status}:\n{json.dumps(answer, indent=2)}"
    return ""


def try_pointing_aliases(game: Path, _name: str) -> str:
    """Refined type aliases and qualified `std.` types work in `@pointed`, `@places`, and `@load_save` signatures."""
    append(game, COUNTER, """
pub type SavePath = str where self.len() >= 0
impl gdblood.GodotType for SavePath {
    fn variant_type() -> Option<gdblood.VariantType> { .Some(.String) }
    fn to_variant(move x: SavePath) -> gdblood.Variant { .String(x.clone()) }
    fn from_variant(move v: gdblood.Variant) -> Option<SavePath> {
        match move v {
            .String(s) => .Some(SavePath(s))
            _ => .None
        }
    }
}

/// @pointed
pub fn ClickCounter.pointed_alias(_me: ClickCounter, at: gdblood.Vector2) -> gdblood.Pointed {
    let _ = at
    gdblood.Pointed {}
}

/// @places
pub fn ClickCounter.places_alias(_me: ClickCounter) -> std.Vec<gdblood.Place> { [] }

/// @load_save
pub fn ClickCounter.load_alias(_me: ClickCounter, path: SavePath) -> std.Result<str, str> { .Ok(path.clone()) }
""")
    status, answer = check(game, "--quick")
    if status != 0 or not answer["ok"]:
        return f"type aliases in @pointed/@places/@load_save failed check:\n{json.dumps(answer, indent=2)}"
    return ""


def try_ungenerated_class_hint(game: Path, _name: str) -> str:
    """Plain `blood check` on a newly referenced Godot class points to `gdblood generate`."""
    # Earlier cases in the shared workspace (such as `linear Ref in state`) may have generated `ImageTexture`.
    subprocess.run([game / "gdblood/gdblood", "generate", "--clean"], cwd=game, check=True, capture_output=True)
    append(game, COUNTER, """
pub fn ClickCounter.make_tex(_me: ClickCounter, img: gdblood.Image) -> Option<gdblood.Ref<gdblood.ImageTexture>> needs { gdblood.Godot } {
    gdblood.ImageTexture.create_from_image(img)
}
""")
    blood = os.environ.get("BLOOD", "blood")
    run = subprocess.run([blood, "check"], cwd=game, capture_output=True, text=True, timeout=600)
    both = run.stdout + run.stderr
    if run.returncode == 0 or "run_gdblood_generate.ImageTexture" not in both:
        return f"expected run_gdblood_generate.ImageTexture hint from plain blood check, got {run.returncode}:\n{both}"
    status, answer = check(game, "--quick")
    if status != 0 or not answer["ok"]:
        return f"after gdblood check generates ImageTexture, expected pass, got {status}:\n{json.dumps(answer, indent=2)}"
    return ""


def try_doctor_command(game: Path, _name: str) -> str:
    """`gdblood doctor --json` reports healthy inside/outside a project and fails on unimported assets."""
    # Ensure project is healthy & imported first.
    status, answer = check(game)
    if status != 0 or not answer["ok"]:
        return f"baseline check before doctor failed:\n{json.dumps(answer, indent=2)}"

    # Inside workspace: healthy -> exit 0, in_workspace=true, all required checks present.
    run = subprocess.run([game / "gdblood/gdblood", "doctor", "--json"], cwd=game, capture_output=True, text=True, timeout=120)
    try:
        report = json.loads(run.stdout)
    except json.JSONDecodeError:
        return f"doctor --json invalid JSON ({run.returncode}):\n{run.stdout}\n{run.stderr}"
    if run.returncode != 0 or not report.get("ok") or not report.get("in_workspace"):
        return f"expected healthy doctor inside workspace, got {run.returncode}:\n{json.dumps(report, indent=2)}"
    names = {c["name"] for c in report.get("checks", [])}
    needed = {"gdblood", "blood", "compiler", "godot", "blood_host", "imports", "cross_windows", "cross_macos"}
    if not needed <= names:
        return f"doctor missing expected checks {sorted(needed - names)}:\n{json.dumps(report, indent=2)}"

    # Outside workspace: still works and exits 0 with in_workspace=false.
    outside = game.parent / "doctor_outside"
    outside.mkdir(exist_ok=True)
    out_run = subprocess.run([game / "gdblood/gdblood", "doctor", "--json", "--in", str(outside)], cwd=outside, capture_output=True, text=True, timeout=120)
    try:
        out_report = json.loads(out_run.stdout)
    except json.JSONDecodeError:
        return f"doctor --json outside workspace invalid JSON ({out_run.returncode}):\n{out_run.stdout}\n{out_run.stderr}"
    if out_run.returncode != 0 or not out_report.get("ok") or out_report.get("in_workspace"):
        return f"expected healthy doctor outside workspace, got {out_run.returncode}:\n{json.dumps(out_report, indent=2)}"

    # Unimported asset triggers imports fail + exit 1 + copy-paste fix.
    unimported = game / "godot/doctor_unimported.png"
    unimported.write_bytes(b"png")
    try:
        bad_run = subprocess.run([game / "gdblood/gdblood", "doctor", "--json"], cwd=game, capture_output=True, text=True, timeout=120)
        bad_report = json.loads(bad_run.stdout)
        imports_check = next((c for c in bad_report.get("checks", []) if c["name"] == "imports"), None)
        if bad_run.returncode != 1 or bad_report.get("ok") or not imports_check or imports_check["status"] != "fail" or "gdblood setup" not in imports_check.get("fix", ""):
            return f"expected imports fail from doctor, got {bad_run.returncode}:\n{json.dumps(bad_report, indent=2)}"
    finally:
        unimported.unlink(missing_ok=True)
    return ""


CASES = {
    **{name: try_mistake for name in MISTAKES}, **{name: try_not_ours for name in NOT_OURS}, **{name: try_unsure for name in UNSURE},
    "doctor command": try_doctor_command,
    "calls in edit": try_calls_in_edit, "calls in edit when they run": try_running_edits, "edit check blocked": try_edit_check_could_not_check, "ref to_variant refused": try_ref_to_variant_refused, "test timeout": try_test_timeout, "pointing aliases": try_pointing_aliases, "ungenerated class hint": try_ungenerated_class_hint, "nodes by name": try_named_nodes, "unmarked setter": try_unmarked_setter, "only a scene names a class": try_class_of_a_scene, "renamed field": try_renamed_field, "odd values": try_odd_values, "silent copies": try_silent_copies,
    "hang without binutils": try_hang_without_binutils,
    **{name: try_other_languages for name in FORMS},
    "all mistakes at once": try_all_at_once, "Blood beside check": try_blood_beside_check,
    "killed check": try_killed, "deleted class": try_deleted_class, "rule that nobody calls": try_uncalled_rule,
}


# These end before Godot starts, so which Godot there is changes nothing. They run with a program in its place that fails.
WITHOUT_GODOT = {name for name, (_, stage, *_) in MISTAKES.items() if stage in ("markers", "rules", "types", "tests", "build")} | set(NOT_OURS) | set(FORMS) | {"calls in edit", "edit check blocked", "ref to_variant refused", "test timeout", "pointing aliases", "ungenerated class hint", "all mistakes at once", "Blood beside check", "nodes by name", "silent copies"}


def make_game(work: Path) -> Path:
    game = work / "ball"
    work.mkdir(exist_ok=True)
    subprocess.run([ROOT / "gdblood", "new", game], check=True, capture_output=True)
    (game / "ball/main.blood").unlink()
    # For the mistakes with its functions.
    replace(game, "ball/package.blood", "    deps: [\n", '    deps: [\n        Dep { name: "gdblood_state" }\n')
    set_back(game)
    return game


def line_of(name: str) -> int:
    """Where this file has the mistake."""
    lines = Path(__file__).read_text().split("\n")
    return next((i for i, line in enumerate(lines, 1) if line.startswith(f'    "{name}":') or f'"{name}": {{' in line or f'"{name}": try_' in line), 0)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("folder", nargs="?")
    parser.add_argument("names", nargs="?", default=os.environ.get("CASES", ""))
    parser.add_argument("--slice", default="1/1")
    parser.add_argument("--without-godot", action=argparse.BooleanOptionalAction, help="only the mistakes that need no Godot, or only the others")
    parser.add_argument("--only-make", action="store_true")
    parser.add_argument("--list", action="store_true")
    options = parser.parse_args()
    number, count = map(int, options.slice.split("/"))
    names = [name for name in CASES if any(part in name for part in options.names.split("|")) and options.without_godot in (None, name in WITHOUT_GODOT)]
    names = names[number - 1::count]
    if options.list:
        print("\n".join(names))
        return 0
    if not names:
        sys.exit(f"no mistake is called {options.names}")
    game = make_game(Path(options.folder).resolve())
    if options.only_make:
        return 0
    if options.without_godot:
        os.environ["GODOT"] = "/bin/false"
    else:
        status, answer = check(game)
        if status != 0 or not answer["ok"] or answer["tests_passed"] != 2 or answer["frames"] != 120 or answer["build"] != "debug":
            print(f"the game without a mistake is not good: {json.dumps(answer, indent=2)}")
            return 1
        if not any("Godot did not call ClickCounter.clicked" in line for line in answer["not_checked"]):
            print(f"does not say that nobody pressed the button: {answer['not_checked']}")
            return 1
    failures = []
    games = queue.SimpleQueue()
    games.put(game)
    at_once = min(int(os.environ.get("AT_ONCE", "1")), len(names))
    for number in range(1, at_once):
        games.put(make_game(game.parent / f"beside{number}"))

    def attempt(name: str) -> None:
        game = games.get()
        begin = time.monotonic()
        try:
            wrong = CASES[name](game, name)
        except Exception as error:  # Whatever a test asserts belongs to its mistake.
            wrong = f"{type(error).__name__}: {error}"
        set_back(game)
        games.put(game)
        if wrong:
            failures.append(name)
            print(f"FAILED {name}: {wrong}\nscripts/check_command_test.py:{line_of(name)}: failed: {name}", flush=True)
        else:
            print(f"ok {time.monotonic() - begin:5.1f} s  {name}", flush=True)

    with concurrent.futures.ThreadPoolExecutor(at_once) as pool:
        list(pool.map(attempt, names))
    if failures:
        print("\n".join(f"scripts/check_command_test.py:{line_of(name)}: failed: {name}" for name in failures))
        return 1
    print(f"ok: `gdblood check` explains {len(names)} of {len(CASES)} mistakes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
