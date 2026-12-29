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
HUD, SCENE = "godot/hud.gd", "godot/main.tscn"
GOOD = {WALKER: "walker.blood", COUNTER: "click_counter.blood", HUD: "hud.gd", SCENE: "main.tscn"}
MOVE = "me.node().set_position(position)"
COUNT = "    me.set_clicks(me.clicks() + 1)\n"
KEEP_LABEL = "is .Some(label) { me.set_label(label) }"
FIND_LABEL = '    if me.node().get_node("Label")'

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
    "operator between vectors": ([(WALKER, "get_position().add(step)", "get_position() + step")],
        "types", WALKER, "+ step", "a.add(b)"),
    "no prefix": ([(WALKER, "label: gdblood.Label = gdblood.Label.none()", "label: Label = Label.none()")],
        "types", WALKER, "label: Label", "`gdblood.Label`"),
    "misspelled class": ([(COUNTER, "gdblood.Button.new()", "gdblood.Buton.new()")],
        "types", COUNTER, "gdblood.Buton", "`gdblood.Button`"),
    "print of another language": ([(COUNTER, COUNT, COUNT + '    print("hi")\n')], "types", COUNTER, 'print("hi")', "`gdblood.print_godot("),
    "function of Godot's without prefix": ([(COUNTER, COUNT, COUNT + '    let _ = clampf(1.0, 0.0, 2.0)\n')], "types", COUNTER, "clampf(", "`gdblood.clampf(value: f64"),
    "no needs": ([(COUNTER, "clicked(me: ClickCounter) needs { gdblood.Godot }",
        "clicked(me: ClickCounter)")], "types", COUNTER, None, "`needs { gdblood.Godot }`"),
    "engine in a rule": ([(COUNTER, "/// @handler\n", RULE.format('s.button.set_text("a")'))], "types", COUNTER, "s.button.set_text", "only has the state `s`"),
    "object in a rule": ([(COUNTER, "/// @handler\n", RULE.format("me.add_clicks(1)"))], "types", COUNTER, "me.add_clicks(1)", "is a rule and has no `me`"),
    "method of the object in a rule": ([(COUNTER, "/// @handler\n", RULE.format("s.add_clicks(1)"))], "types", COUNTER, "s.add_clicks(1)", "`s.clicks += ..`"),
    "let mut": ([(WALKER, "let step", "let mut step")], "types", WALKER, "let mut", "`let`"),
    "assigned field": ([(COUNTER, COUNT, "    me.clicks += 1\n")], "types", COUNTER, "me.clicks +=", "`me.add_clicks(1)`"),
    "misspelled field": ([(COUNTER, COUNT, "    me.set_click(1)\n")], "types", COUNTER, "me.set_click(", "`set_clicks`"),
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
        "types", COUNTER, "gdblood.GodotType.to_variant(pick())", "`T: gdblood.GodotType + std.Storable` or `U: std.Storable`"),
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
    "handler with u64": ([(COUNTER, "/// @handler\n", "/// @method\npub fn ClickCounter.pick(me: ClickCounter, at: u64) needs { gdblood.Godot } { me.set_clicks(at.to_i64()) }\n\n/// @handler\n")],
        "types", COUNTER, "", "`i64`"),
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
    "linear struct": "pub linear struct Ticket { pub id: i64 }\npub fn lose() { let t = Ticket { id: 1 } }",
    "minus of a whole number": "pub fn low_bit(i: u64) -> u64 { i & -i }",
    "method of an own struct": "pub struct Pair { pub a: i64 }\npub fn first(p: Pair) -> i64 { p.get() }",
    "field of an own struct": "pub struct Pair { pub a: i64 }\npub fn change(p: Pair) { p.a = 3 }",
    "variant of an own enum": "pub enum Side { Left, Right }\npub fn up() -> Side { .Up }",
    "unknown name": "pub fn unknown() -> i64 { mising(1) }",
    "closure in an if": "pub fn any(a: Vec<i64>) -> bool { if a.filter() { x => x > 1 }.is_empty() { false } else { true } }",
    "borrowed result": 'pub fn first_part(a: str) -> view str { let b = "$a!"; b[0..1] }',
    "print in plain code": 'pub fn shout(a: i64) { print("$a") }',
    "function of Godot's in plain code": "pub fn limit(a: i64) -> i64 { clamp(a, 0, 10) }",
    "lent value kept": "pub fn keep(mut a: Vec<str>, b: str) { a.push(b) }",
}


# Calls inside `edit` that are right, though they look like calls into the engine. The first is wrong, and gets a warning.
CALLS_IN_EDIT = """
pub fn ClickCounter.slip(me: ClickCounter) needs { gdblood.Godot } {
    me.edit() { mut s => s.clicks += 1; s.button.set_text("x") }
}

pub struct Tin { pub clicks: i64 = 0 }
pub fn Tin.edit_all(mut t: Tin, body: |mut Tin|) { body(mut t) }
pub trait Titled { fn title(x: Self) -> i64 }
impl Titled for ClickCounter { fn title(_x: ClickCounter) -> i64 { 4 } }
pub service Dice { fn roll() -> i64 }
pub layer Dice.Six: Dice { fn roll() -> i64 { 6 } }
pub fn ClickCounter.double(_me: ClickCounter, a: i64) -> i64 { a * 2 }
pub fn ClickCounter.rolled(_me: ClickCounter) -> i64 needs { Dice } { Dice.roll() }
pub fn ClickCounter.handle(me: ClickCounter) -> gdblood.Control needs { gdblood.Godot } { gdblood.Control.from_id(me.node().id) }

pub fn ClickCounter.fine(me: ClickCounter) needs { gdblood.Godot } {
    let it = me
    it.edit() { mut s => s.clicks = it.double(3) }
    me.edit() { mut s => s.clicks = me.title() }
    provide { Dice.Six } { me.edit() { mut s => s.clicks = me.rolled() } }
    let _ = me.edit() { mut s => s.clicks += 1; me.handle() }
    let _ = me.edit() { mut s => s.clicks += 1; me.to_node() }
    let _ = me.edit() { mut s => s.button.to_node() }
    let _ = me.edit() { mut s => s.clicks += 1; gdblood.Engine.singleton() }
    let tin = Tin {}
    tin.edit_all() { mut t => t.clicks = me.clicks() }
}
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

# Name: what to append to which file, the header in the scene below which `mana = 3` stands, and why nobody can be sure
# that it is a mistake. Empty where Godot says that the value was taken.
UNSURE = {
    "`_set` that takes it": (HUD, TAKES_MANA % 'property == &"mana"', '[node name="Hud" type="Label" parent="."]', ""),
    "`_set` in a script": (HUD, TAKES_MANA % "false", '[node name="Hud" type="Label" parent="."]', "its script has a `_set`"),
    "`_set` in a Blood class": (WALKER, "\npub fn Walker._set(me: Walker, property: str, value: gdblood.Variant) -> bool { property == \"mana\" }\n",
        '[node name="Walker" type="Walker" parent="."]', "`Walker` has a `_set`"),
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
    if stage == "types" and "] rejected " not in first["message"]:
        return "Blood's own text is gone"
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

def try_mistake(game: Path, name: str) -> str:
    for path, old, new in MISTAKES[name][0]:
        replace(game, path, old, new)
    # Nothing else is slow enough for the limit to matter, and these two only wait for it.
    status, answer = check(game, *(["--patience", "3"] if name.startswith("loop without an end") else []))
    wrong = judge(game, MISTAKES[name], status, answer)
    if name == "value of a short enum" and answer["problems"][0]["fix"]:
        wrong = "Blood names every value, and gdblood repeats them"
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
    path, code, header, reason = UNSURE[name]
    append(game, path, code)
    replace(game, SCENE, header, header + "\nmana = 3")
    status, answer = check(game)
    said = [found for found in answer["warnings"] if "no property `mana`" in found["message"]]
    if status != 0 or len(said) != (1 if reason else 0) or reason and (said[0]["file"] != SCENE or reason not in said[0]["message"]):
        return f"not {'a warning with its reason' if reason else 'silent'}\n{json.dumps(answer, indent=2)}"
    if not reason:
        return ""
    told = repeated(game)
    return f"not told once\n{told}" if told else ""


def try_calls_in_edit(game: Path, _name: str) -> str:
    append(game, COUNTER, CALLS_IN_EDIT)
    status, answer = check(game)
    about = [found for found in answer["warnings"] if "runs inside `edit`" in found["message"]]
    if status != 0 or len(about) != 1 or "`s.button.set_text(..)`" not in about[0]["message"]:
        return f"not one warning, for the first call\n{json.dumps(answer, indent=2)}"
    for command in ("build", "test"):
        said = subprocess.run([game / "gdblood/gdblood", command], cwd=game, capture_output=True, text=True, timeout=1800)
        if said.returncode != 0 or (said.stdout + said.stderr).count("runs inside `edit`") != 1:
            return f"`{command}` says something else than `check`\n{said.stdout}\n{said.stderr}"
    return ""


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


CASES = {
    **{name: try_mistake for name in MISTAKES}, **{name: try_not_ours for name in NOT_OURS}, **{name: try_unsure for name in UNSURE},
    "calls in edit": try_calls_in_edit, "unmarked setter": try_unmarked_setter, "only a scene names a class": try_class_of_a_scene, "renamed field": try_renamed_field, "odd values": try_odd_values,
    "hang without binutils": try_hang_without_binutils,
    "killed check": try_killed, "deleted class": try_deleted_class, "rule that nobody calls": try_uncalled_rule,
}


# These end before Godot starts, so which Godot there is changes nothing. They run with a program in its place that fails.
WITHOUT_GODOT = {name for name, (_, stage, *_) in MISTAKES.items() if stage in ("markers", "rules", "types", "tests", "build")} | set(NOT_OURS)


def make_game(work: Path) -> Path:
    game = work / "ball"
    work.mkdir(exist_ok=True)
    subprocess.run([ROOT / "gdblood", "new", game], check=True, capture_output=True)
    (game / "ball/main.blood").unlink()
    set_back(game)
    return game


def line_of(name: str) -> int:
    """Where this file has the mistake."""
    lines = Path(__file__).read_text().split("\n")
    return next((i for i, line in enumerate(lines, 1) if line.startswith(f'    "{name}":') or f'"{name}": try_' in line), 0)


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
        if status != 0 or not answer["ok"] or answer["tests_passed"] != 3 or answer["frames"] != 120:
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
