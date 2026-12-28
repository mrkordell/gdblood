#!/usr/bin/env python3
"""Makes one mistake after the other in a small game, and looks at what `gdblood check` says about it.

Blood's own text always has to be there. What gdblood adds needs its words, which have no promise to stay. If a new
Blood changes them, this fails and names the mistake. Then change `pkg/gdblood_cli/blood_errors.blood`.

Usage: check_command_test.py EMPTY_FOLDER ["PART OF A NAME|ANOTHER"]
"""

import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WALKER, COUNTER = "ball/walker.blood", "ball/click_counter.blood"
HUD, SCENE = "godot/hud.gd", "godot/main.tscn"
MOVE = "me.node().set_position(position)"
COUNT = "    me.set_clicks(me.clicks() + 1)\n"
KEEP_LABEL = "is .Some(label) { me.set_label(label) }"
FIND_LABEL = '    if me.node().get_node("Label")'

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
    "whole number for a float": ([(WALKER, MOVE, "me.node().set_rotation(1)")], "types", WALKER, "set_rotation", "`.to_f64()`"),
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
    "arguments of a scene's handler": ([(HUD, "_on_walker_moved(steps: int)", "_on_walker_moved(steps: int, more: int)")],
        "scenes", SCENE, "_on_walker_moved", "takes 2"),
    "property that the class lacks": ([(SCENE, 'text = "', 'texxt = "')], "scenes", SCENE, "texxt", "Did you mean `text`?"),
    "property with another type": ([(SCENE, 'text = "', 'visible = Vector2(1, 2)\ntext = "')], "scenes", SCENE, "visible", "is a bool, and the scene gives it a Vector2"),
    "mistake in a script": ([(HUD, "(steps: int)", "()")], "scenes", HUD, "text = ", "steps"),
    "class of a scene": ([(SCENE, 'type="Walker"', 'type="Waker"')], "scenes", SCENE, 'type="Waker"', "ClickCounter, Walker"),
    "misspelled node": ([(WALKER, 'get_node("Label")', 'get_node("Lable")')],
        "run", WALKER, 'get_node("Lable")', "it has: Label"),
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

TAKES_MANA = '\n\nfunc _set(property: StringName, _value: Variant) -> bool:\n\treturn property == &"mana"\n'

# Name: what to append to which file, the header in the scene below which `mana = 3` stands, and why nobody can be sure
# that it is a mistake.
UNSURE = {
    "`_set` in a script": (HUD, TAKES_MANA, '[node name="Hud" type="Label" parent="."]', "its script has a `_set`"),
    "`_set` in a Blood class": (WALKER, "\npub fn Walker._set(me: Walker, property: str, value: gdblood.Variant) -> bool { property == \"mana\" }\n",
        '[node name="Walker" type="Walker" parent="."]', "`Walker` has a `_set`"),
}


def check(game: Path, *arguments: str, programs: str = os.environ["PATH"]) -> tuple[int, dict]:
    run = subprocess.run([game / "gdblood/gdblood", "check", "--json", *arguments], cwd=game, env={**os.environ, "PATH": programs}, capture_output=True, text=True, timeout=1800)
    try:
        return run.returncode, json.loads(run.stdout)
    except json.JSONDecodeError:
        sys.exit(f"`gdblood check --json` answered with {run.returncode}:\n{run.stdout}\n{run.stderr}")


def repeated(game: Path) -> str:
    """A problem that is told twice to somebody who reads the text."""
    run = subprocess.run([game / "gdblood/gdblood", "check"], cwd=game, capture_output=True, text=True, timeout=1800)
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


def main() -> int:
    work = Path(sys.argv[1]).resolve()
    game = work / "ball"
    subprocess.run([ROOT / "gdblood", "new", game], check=True)
    source = ROOT / "scripts/check_command"
    good = {WALKER: "walker.blood", COUNTER: "click_counter.blood", HUD: "hud.gd", SCENE: "main.tscn"}
    (game / "ball/main.blood").unlink()
    for path, name in good.items():
        shutil.copy(source / name, game / path)
    status, answer = check(game)
    if status != 0 or not answer["ok"] or answer["tests_passed"] != 3 or answer["frames"] != 120:
        print(f"the game without a mistake is not good: {answer}")
        return 1
    if not any("Godot did not call ClickCounter.clicked" in line for line in answer["not_checked"]):
        print(f"does not say that nobody pressed the button: {answer['not_checked']}")
        return 1
    failures = 0
    wanted = sys.argv[2] if len(sys.argv) > 2 else ""
    for name, mistake in MISTAKES.items():
        if not any(part in name for part in wanted.split("|")):
            continue
        for path, old, new in mistake[0]:
            text = (game / path).read_text()
            assert old in text, f"{name}: {path} has no `{old}`"
            (game / path).write_text(text.replace(old, new, 1))
        status, answer = check(game)
        wrong = judge(game, mistake, status, answer)
        if name == "value of a short enum" and answer["problems"][0]["fix"]:
            wrong = "Blood names every value, and gdblood repeats them"
        if wrong:
            failures += 1
            print(f"FAILED {name}: {wrong}\n{json.dumps(answer, indent=2)}")
        for path, name in good.items():
            shutil.copy(source / name, game / path)
    for name, code in NOT_OURS.items():
        if not any(part in name for part in wanted.split("|")):
            continue
        with (game / COUNTER).open("a") as file:
            file.write(f"\n{code}\n")
        status, answer = check(game)
        own = subprocess.run([os.environ.get("BLOOD", "blood"), "check", "ball"], cwd=game, capture_output=True, text=True, timeout=600)
        said = own.stdout + own.stderr
        if status != 1 or not all("] rejected " in found["message"] and found["message"] in said for found in answer["problems"]) or any(found["fix"] for found in answer["problems"]):
            failures += 1
            print(f"FAILED {name}: not Blood's words alone\n{json.dumps(answer, indent=2)}\n{said}")
        shutil.copy(source / good[COUNTER], game / COUNTER)
    for name, (path, code, header, reason) in UNSURE.items():
        if not any(part in name for part in wanted.split("|")):
            continue
        with (game / path).open("a") as file:
            file.write(code)
        scene = (game / SCENE).read_text()
        (game / SCENE).write_text(scene.replace(header, header + "\nmana = 3"))
        status, answer = check(game)
        said = [found for found in answer["warnings"] if "no property `mana`" in found["message"]]
        if status != 0 or len(said) != 1 or said[0]["file"] != SCENE or reason not in said[0]["message"]:
            failures += 1
            print(f"FAILED {name}: not a warning with its reason\n{json.dumps(answer, indent=2)}")
        if told := repeated(game):
            failures += 1
            print(f"FAILED {name}: not told once\n{told}")
        for changed, original in good.items():
            shutil.copy(source / original, game / changed)
    if not wanted or wanted in "calls in edit":
        with (game / COUNTER).open("a") as file:
            file.write(CALLS_IN_EDIT)
        status, answer = check(game)
        about = [found for found in answer["warnings"] if "runs inside `edit`" in found["message"]]
        if status != 0 or len(about) != 1 or "`s.button.set_text(..)`" not in about[0]["message"]:
            failures += 1
            print(f"FAILED calls in edit: not one warning, for the first call\n{json.dumps(answer, indent=2)}")
        for command in ("build", "test"):
            said = subprocess.run([game / "gdblood/gdblood", command], cwd=game, capture_output=True, text=True, timeout=1800)
            if said.returncode != 0 or (said.stdout + said.stderr).count("runs inside `edit`") != 1:
                failures += 1
                print(f"FAILED calls in edit: `{command}` says something else than `check`\n{said.stdout}\n{said.stderr}")
        shutil.copy(source / good[COUNTER], game / COUNTER)
    # The game has no binding for a class, a property or a signal that only a scene names, and needs none.
    if not wanted or "only a scene" in wanted:
        with (game / WALKER).open("a") as file:
            file.write('\n/// @method\npub fn Walker.bell(_me: Walker) needs { gdblood.Godot } { gdblood.push_warning([.String("the bell rang")]) }\n')
        with (game / SCENE).open("a") as file:
            file.write('\n[node name="Bell" type="Timer" parent="."]\nwait_time = 0.1\none_shot = true\nautostart = true\n'
                '\n[connection signal="timeout" from="Bell" to="Walker" method="bell"]\n')
        status, answer = check(game)
        engine = game / ".gdblood/engine/gdblood/generated/classes"
        if status != 0 or [found["message"] for found in answer["warnings"]] != ["the bell rang"] or (engine / "timer.blood").exists():
            failures += 1
            print(f"FAILED a class that only a scene names: {json.dumps(answer, indent=2)}")
        for changed, original in good.items():
            shutil.copy(source / original, game / changed)
    # What the build finds in the files and what Godot finds when it opens them are one problem, with the cure.
    if not wanted or "renamed field" in wanted:
        for path, old, new in [(WALKER, "pub steps", "@gdblood.Class(export) pub steps"), (SCENE, "position = Vector2(100, 100)", "position = Vector2(100, 100)\nsteps = 3")]:
            text = (game / path).read_text()
            assert old in text, f"{path} has no `{old}`"
            (game / path).write_text(text.replace(old, new, 1))
        status, answer = check(game)
        if status != 0 or answer["warnings"]:
            failures += 1
            print(f"FAILED an exported field with a value: {json.dumps(answer, indent=2)}")
        (game / WALKER).write_text(re.sub(r"\b(set_|add_)?steps\b", r"\1paces", (game / WALKER).read_text()))
        status, answer = check(game)
        about = [found for found in answer.get("problems", []) + answer["warnings"] if "steps" in found["message"]]
        if status != 1 or len(about) != 1 or about[0]["line"] == 0 or "gdblood rename Walker.steps Walker.paces" not in about[0]["fix"]:
            failures += 1
            print(f"FAILED renamed field: {json.dumps(answer, indent=2)}")
        for changed, original in good.items():
            shutil.copy(source / original, game / changed)
    # Godot's crash handler then fails with an error of its own, which is not the game's.
    if not wanted or "hang without binutils" in wanted:
        hang = MISTAKES["loop without an end in a script"]
        for path, old, new in hang[0]:
            (game / path).write_text((game / path).read_text().replace(old, new, 1))
        status, answer = check(game, "--patience", "3", programs=without_binutils(work / "programs"))
        if wrong := judge(game, hang, status, answer) or len(answer["problems"]) != 1:
            failures += 1
            print(f"FAILED hang without binutils: {wrong}\n{json.dumps(answer, indent=2)}")
        shutil.copy(source / good[HUD], game / HUD)
    if leaves_godot(game):
        failures += 1
        print("FAILED killed `check`: Godot goes on")
    # What was generated for a class that is gone must not be the error: the scene is.
    (game / WALKER).unlink()
    status, answer = check(game)
    if status != 1 or answer["problems"][0]["file"] != SCENE or "`Walker`, and that class is gone" not in answer["problems"][0]["message"]:
        failures += 1
        print(f"FAILED deleted class: {json.dumps(answer, indent=2)}")
    shutil.copy(source / good[WALKER], game / WALKER)
    if failures:
        print(f"{failures} mistakes are not explained as they should be")
        return 1
    print(f"ok: `gdblood check` explains {len(MISTAKES) + len(NOT_OURS) + len(UNSURE) if not wanted else 'the chosen'} mistakes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
