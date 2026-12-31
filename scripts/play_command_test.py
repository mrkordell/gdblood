#!/usr/bin/env python3
"""Plays a small game with `gdblood play`: looks, clicks, waits, and meets an error, a changed file and a game that hangs.

Usage: play_command_test.py GAME_FOLDER

GAME_FOLDER is the game `ball` that `check_command_test.py` made.
"""

import json
import os
import shlex
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

GAME = Path(sys.argv[1]).resolve()
WALKER = GAME / "ball/walker.blood"
STEP = "    me.add_steps(1)\n"
# Draws itself and overrides `_gui_input`, of which Godot tells nobody.
SLATE = """namespace ball

pub struct SlateMark {
    pub label: str = "top"
    pub rank: i64 = 7
}

@derive(gdblood.Class)
pub struct Slate.State {
    pub node: gdblood.Control
    pub touches: i64 = 0
    pub mark: SlateMark = SlateMark {}
    pub empty: gdblood.Variant = .Nil
    pub ledger: Vec<i64> = []
}

pub fn Slate._ready(me: Slate) needs { gdblood.Godot } {
    me.edit_in_place() { mut s =>
        for i in 0i64..500i64 { s.ledger.push(i) }
    }
}

pub fn Slate._gui_input(me: Slate, event: gdblood.InputEvent) needs { gdblood.Godot } {
    if event.is_pressed() {
        let next = me.touches() + 1
        me.set_touches(next)
        gdblood.trace("input", 7, "slate touched")
        gdblood.trace_decision("slate", 7, "increment", "touches=$next")
    }
}

/// @pointed
pub fn Slate.pointed(me: Slate, at: gdblood.Vector2) -> gdblood.Pointed needs { gdblood.Godot } {
    if at.x < 25.0 { return gdblood.Pointed { text: "left half", kind: "half" } }
    gdblood.Pointed { text: "right half", kind: "half", key: "1", does: "marks the slate" }
}

/// @places
pub fn Slate.places(me: Slate) -> Vec<gdblood.Place> needs { gdblood.Godot } {
    [gdblood.Place { text: "right half", kind: "half", key: "1", at: gdblood.Vector3.new(40.0, 20.0, 0.0) }, gdblood.Place { text: "back", kind: "half", key: "2", at: gdblood.Vector3.new(400.0, 20.0, 0.0), first: "press Turn" }]
}

/// @load_save
pub fn Slate.load_save(me: Slate, path: str) -> Result<str, str> needs { gdblood.Godot } {
    let text = gdblood.FileAccess.get_file_as_string(path)
    if !text.starts_with("touches ") { return .Err("this is no save") }
    me.set_touches(text["touches ".len()..text.len()].trim().len().to_i64())
    .Ok("made by an old version")
}

/// @method
pub fn Slate.State.is_worn(state: Slate.State, after: i64) -> bool { state.touches > after }

/// @method
pub fn Slate.wipe(me: Slate) -> bool needs { gdblood.Godot } {
    me.set_touches(0)
    true
}
"""
# Its clock changes all the time, which must not look like the work of an input.
SLATE_SCENE = """[gd_scene format=3]

[sub_resource type="GDScript" id="1"]
script/source = "extends Label
func _process(_delta):
	text = str(Engine.get_process_frames())
"

[sub_resource type="GDScript" id="2"]
script/source = "extends Label
func _process(_delta):
	text = 'Time ' + str(Engine.get_process_frames() / 60)
"

[sub_resource type="GDScript" id="3"]
script/source = "extends ColorRect
func _gui_input(_event):
	pass
"

[sub_resource type="GDScript" id="4"]
script/source = "extends Label
func _ready():
	$'../Spot'.mouse_entered.connect(func(): text = 'over it')
func _unhandled_key_input(event):
	if event.is_pressed() and event.keycode == KEY_L:
		get_tree().create_timer(0.3).timeout.connect(func(): text = 'late')
	if event.is_pressed() and event.keycode == KEY_T:
		for i in 5:
			await get_tree().create_timer(0.1).timeout
			text = str(i)
"

[node name="Main" type="Node"]

[node name="Hint" type="Label" parent="."]
offset_top = 240.0
offset_right = 100.0
offset_bottom = 270.0
script = SubResource("4")

[node name="Spot" type="ColorRect" parent="."]
offset_right = 199.0
offset_bottom = 190.0

[node name="Deaf" type="ColorRect" parent="."]
offset_left = 300.0
offset_top = 100.0
offset_right = 350.0
offset_bottom = 140.0
script = SubResource("3")

[node name="Field" type="LineEdit" parent="."]
offset_left = 400.0
offset_top = 100.0
offset_right = 500.0
offset_bottom = 140.0

[node name="Clock" type="Label" parent="."]
offset_left = 200.0
offset_right = 300.0
offset_bottom = 30.0
script = SubResource("1")

[node name="Seconds" type="Label" parent="."]
offset_top = 200.0
offset_right = 100.0
offset_bottom = 230.0
text = "Time 0"
script = SubResource("2")

[node name="Slate" type="Slate" parent="."]
offset_right = 50.0
offset_bottom = 40.0
"""
RUN_START = "start res://slate.tscn"
RIGHT = """click "right half"\n"""
# Lines of a session, and what is said of it. One that starts with "ok" passes.
SESSIONS = [
    (f"""{RUN_START} --save old.save  # three touches
keep before = $Slate.touches
{RIGHT}expect $Slate.touches == before + 1
expect $Slate.is_worn(3)
expect still $Slate.mark.label == "top"
expect still $Slate.empty == null
key F9 quiet
expect still $Slate.touches == 4
wait $Clock.text.to_int() > 20 "the clock has run"
""", "ok 5 checks, 3 of them `still`, 2 inputs, 1 of them quiet"),
    (f"{RUN_START}\nkey F9\nexpect $Slate.touches == 0\n", ":2 `key F9` did nothing"),
    # Another clock moves only once a second, for the first time during this key.
    (f"{RUN_START}\nkey F9 --frames 70\nexpect still $Slate.touches == 0\n", ":2 it moves by itself too"),
    (f"{RUN_START}\nclick 400,300 anywhere\nstep 20\nexpect still $Slate.touches == 0\n", ":2 `click 400,300` did nothing"),
    (f"{RUN_START}\n{RIGHT}expect $Slate.touches >= 0\n", ":3 was true before"),
    (f"{RUN_START}\n{RIGHT}expect still $Slate.touches == 1\n", ":3 leave out `still`"),
    (f"{RUN_START}\n{RIGHT}expect $Slate.touches == 2\n", ":3 $Slate.touches is 1"),
    (f"{RUN_START}\n{RIGHT}expect $Slate.wipe()\n", ":3 pub fn Slate.State.wipe(state: Slate.State) -> bool {"),
    (f"{RUN_START}\n{RIGHT}expect $Slade.touches == 1\n", ":3 there is no node Slade"),
    (f"{RUN_START}\nexpect $Slate.touches == 0\n", ":2 no input came before it"),
    (f"{RUN_START}\nwait $Slate.touches == 9 \"nine touches\" --frames 20\n{RIGHT}expect $Slate.touches == 1\n", ":2 not yet: nine touches"),
    (f"{RUN_START}\nkey T\nstep 40\nexpect $Hint.text == \"4\"\n", "ok 1 check, 1 input, all did something"),
    (f"{RUN_START}\n{RIGHT}keep look = $Slate.wipe()\nexpect $Slate.touches == 0\n", ":3 `wipe` may change the game"),
    # A Control that ignores the click gets it all the same.
    (f"{RUN_START}\nclick Deaf\nexpect still $Slate.touches == 0\n", ":2 `click Deaf` did nothing"),
    (f"{RUN_START}\nhover Spot\nexpect $Hint.text == \"over it\"\nkey L\nstep 30\nexpect $Hint.text == \"late\"\n", "ok 2 checks, 2 inputs, all did something"),
    (f"{RUN_START}\nclick Field quiet\ntype abc\nexpect $Field.visible\n", ":4 was true before"),
    (f"{RUN_START}\n{RIGHT}keep touches = $Slate.touches\nexpect $Slate.touches >= 0\n", ":4 was true before"),
    (f"{RUN_START}\n{RIGHT}get $Slate.wipe()\nexpect $Slate.touches == 0\n", ":3 `wipe` may change the game"),
    (f"{RUN_START}\nclick \"20,20\"\nexpect $Slate.touches == 1\n", ":2 End the line with `anywhere`"),
    (f"{RUN_START} --save none.save\n{RIGHT}expect $Slate.touches == 1\n", ":1 this is no save"),
]


def play(*words: str, game: Path = GAME) -> tuple[int, list[dict], str]:
    """Returns the exit status, the answers and what else was said."""
    if words[0] == "start":
        words = ("start", "--max-fps", os.environ.get("MAX_FPS", "10"), *words[1:])
    run = subprocess.run([game / "gdblood/gdblood", "play", "--json", *words], cwd=game, capture_output=True, text=True, timeout=1500)
    return run.returncode, [json.loads(line) for line in run.stdout.splitlines()], run.stderr


def expect(is_right: bool, what: str, got: object) -> None:
    if not is_right:
        play("stop")
        sys.exit(f"scripts/play_command_test.py:{sys._getframe(1).f_lineno}: `gdblood play`: {what}\n{got}")


def node_in(tree: dict, name: str) -> dict:
    """The node called `name` below the scene's root, in the answer to `tree`."""
    return next(node for node in tree["value"]["children"][-1]["children"] if node["name"] == name)


def folder(game: Path = GAME) -> Path:
    return Path(json.loads((game / ".gdblood/play/session.json").read_text())["folder"])


def is_gone(session: Path) -> bool:
    """`play` waits for the list in a session's folder, which goes just before the folder."""
    for _ in range(50):
        if not session.exists():
            return True
        time.sleep(0.1)
    return False


def games() -> dict[str, list[str]]:
    """The games that `play` runs here: the socket of each session, with its processes. A launcher in GODOT is one or more
    processes beside the game, and they all have that socket in their environment."""
    found: dict[str, list[str]] = {}
    for folder in Path("/proc").glob("[0-9]*"):
        try:
            words = (folder / "cmdline").read_bytes().split(b"\0")
            settings = (folder / "environ").read_bytes().split(b"\0")
        except OSError:
            continue
        socket = next((one.partition(b"=")[2].decode() for one in settings if one.startswith(b"GDBLOOD_PLAY_SOCKET=")), "")
        if socket and str(GAME / "godot").encode() in words:
            found.setdefault(socket, []).append(f"{folder.name} {Path(words[0].decode()).name}")
    return found


def games_left(count: int) -> dict[str, list[str]]:
    """The games once there are so many, or after a minute. A launcher may still tidy up after a game that has ended."""
    until = time.monotonic() + 60
    while len(games()) != count and time.monotonic() < until:
        time.sleep(0.5)
    return games()


PLAIN = {
    "project.godot": 'config_version=5\n\n[application]\n\nconfig/name="Plain"\nrun/main_scene="res://main.tscn"\n\n[debug]\n\n'
    + "".join(f"gdscript/warnings/{name}=2\n" for name in (
        "untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access", "unsafe_cast",
        "unsafe_call_argument", "return_value_discarded", "missing_await", "shadowed_variable_base_class")),
    "thing.gd": "class_name Thing extends Node\nvar count: int = 7\n",
    "main.gd": "extends Control\nvar thing: Thing = Thing.new()\nvar none: Node = null\n\nfunc _on_go() -> void:\n\tthing.count += 1\n\tnone.queue_free()\n",
    "main.tscn": '[gd_scene load_steps=2 format=3]\n\n[ext_resource type="Script" path="res://main.gd" id="1"]\n\n'
    '[node name="Main" type="Control"]\nscript = ExtResource("1")\n\n[node name="Go" type="Button" parent="."]\n'
    'offset_right = 100.0\noffset_bottom = 40.0\ntext = "Go"\n\n[connection signal="pressed" from="Go" to="." method="_on_go"]\n',
}


def check_plain() -> None:
    """A project without Blood, never opened before, whose warnings are errors: that must not count for `play`'s scripts."""
    project = GAME.parent / "plain"
    (project / "deeper").mkdir(parents=True)
    for name, text in PLAIN.items():
        (project / name).write_text(text)
    # Of something else in Blood, above the project. And the build of C# leaves a `.godot` before the first import.
    (project / "workspace.blood").write_text('Workspace { members: ["tools/*"] }\n')
    (project / ".godot/mono").mkdir(parents=True)

    def plain(*words: str) -> tuple[int, list[dict], str]:
        run = subprocess.run([GAME / "gdblood/gdblood", "play", *words], cwd=GAME, capture_output=True, text=True, timeout=1500)
        return run.returncode, [json.loads(line) for line in run.stdout.splitlines()], run.stderr

    try:
        here = ("--in", str(project / "deeper"), "--json")
        status, answers, said = plain(*here, "start", "--headless", "--max-fps", "60", "press Go", "get $Main.thing.count")
        expect(status == 0 and answers[-1]["value"] == 8, "does not play a project without Blood", (answers, said))
        problem = answers[1]["problems"][0]
        expect((problem["file"], problem["line"]) == ("main.gd", 7), "names another line than the error's", problem)
        expect("changed" not in answers[1], "says that something changed", answers[1])
        plain(*here, "step 40")
        expect(json.loads((project / ".gdblood/play/session.json").read_text())["frame_us"] > 0, "forgets how long a frame took", "")
        expect((project / ".gdblood/.gitignore").read_text() == "*\n", "Git would see its folder", "")
        # P3 honesty check: a non-zero `godot --import` in `prepare_plain` must fail instead of proceeding.
        plain(*here, "stop")
        uid_cache = project / ".godot/uid_cache.bin"
        if uid_cache.exists():
            uid_cache.unlink()
        bad_godot = project / "bad_import_godot.sh"
        bad_godot.write_text("#!/usr/bin/env bash\necho 'synthetic import crash' >&2\nexit 17\n")
        bad_godot.chmod(0o755)
        bad_run = subprocess.run(
            [GAME / "gdblood/gdblood", "play", *here, "start", "--headless", "status"],
            cwd=GAME,
            env={**os.environ, "GODOT": str(bad_godot)},
            capture_output=True,
            text=True,
            timeout=120,
        )
        expect(bad_run.returncode != 0 and "did not finish importing" in bad_run.stderr and "with code 17" in bad_run.stderr,
               "`prepare_plain` ignored non-zero `godot --import` exit", (bad_run.returncode, bad_run.stdout, bad_run.stderr))
    finally:
        plain(*here, "stop")
        shutil.rmtree(project)


def check_sessions() -> None:
    """A session in a file passes only if it shows something, and says at which line it does not."""
    place = GAME.parent / "sessions"
    place.mkdir()
    (GAME / "godot/slate.tscn").write_text(SLATE_SCENE)
    (place / "old.save").write_text("touches xxx")
    (place / "none.save").write_text("something else")
    files = []
    for i, (text, _) in enumerate(SESSIONS):
        files.append(place / f"{i}.play")
        files[-1].write_text(text)
    passing = sum(wanted.startswith("ok") for _, wanted in SESSIONS)
    status, answers, said = play("run", "--max-fps", os.environ.get("MAX_FPS", "10"), *map(str, files))
    expect(status == 1 and len(answers) == len(files) and f"{len(files) - passing} of {len(files)} sessions failed" in said, "`run` does not play every session", (answers, said))
    for (text, wanted), answer in zip(SESSIONS, answers):
        at, words = wanted.split(" ", 1)
        is_right = answer["is_passed"] if at == "ok" else not answer["is_passed"] and f":{answer['line']}" == at
        expect(is_right and words in answer["text"], f"`run` does not say `{wanted}` of\n{text}", answer)
    notes = answers[0]["notes"]
    expect("made by an old version" in notes[0] and "10: the clock has run" in notes[1], "`run` hides what the game says of a save, or a `wait`", notes)
    (place / "old.play").write_text(f"{RUN_START}\n{RIGHT}")
    status, _, said = play("run", str(place / "old.play"))
    expect(status != 0 and "has no `expect`" in said, "`run` plays a session that checks nothing", said)
    shutil.rmtree(place)
    (GAME / "godot/slate.tscn").unlink()


def check_v05_parallel_and_cli() -> None:
    """Tests parallel `play run`, direct `.play` forwarding, `play start --close`, unified CLI parser, and slim help."""
    # 1. Slim `play --help` + `play help more`.
    help_run = subprocess.run([GAME / "gdblood/gdblood", "play", "--help"], cwd=GAME, capture_output=True, text=True, timeout=60)
    help_lines = help_run.stdout.strip().splitlines()
    expect(help_run.returncode == 0 and help_lines and help_lines[0].startswith("Usage: gdblood play start") and len(help_lines) <= 30,
           "`play --help` is not slim or lost Usage line", (help_run.returncode, len(help_lines), help_run.stdout))
    more_run = subprocess.run([GAME / "gdblood/gdblood", "play", "help", "more"], cwd=GAME, capture_output=True, text=True, timeout=60)
    expect(more_run.returncode == 0 and "filmstrip" in more_run.stdout and "replay" in more_run.stdout and "pins" in more_run.stdout,
           "`play help more` missing advanced commands", (more_run.returncode, more_run.stdout))

    # 2. Keep an interactive session running so we prove `play start --close` and parallel `play run` never disturb it.
    status, answers, said = play("start", "--headless", "press Click me", "get Counter.clicks")
    expect(status == 0 and answers[-1]["value"] == 1, "setup interactive session failed", (answers, said))
    interactive_folder = folder()
    interactive_frame = answers[-1]["frame"]

    # 3. `play start --close` (and `--close start`): isolated, zero extra `stop` JSON, shuts down on pass & mid-chain fail.
    status, answers, said = play("start", "--close", "--headless", "look", "press Click me", "get Counter.clicks")
    expect(status == 0 and len(answers) == 4 and answers[-1]["value"] == 1 and all(a["command"] != "stop" for a in answers),
           "`play start --close` failed or emitted extra `stop` JSON", (status, answers, said))
    status, answers, said = play("--close", "start", "--headless", "look", "get Nobody", "get Counter.clicks")
    expect(status == 1 and len(answers) == 3 and answers[-1].get("error", "") != "" and all(a["command"] != "stop" for a in answers),
           "`play --close start` mid-chain failure returned wrong answers", (status, answers, said))
    oneshot_left = [p for p in (GAME / ".gdblood/play").glob("oneshot-*")]
    expect(not oneshot_left, "`play start --close` left oneshot dirs behind", oneshot_left)
    expect(len(games_left(1)) == 1 and folder() == interactive_folder and play("status")[1][0]["frame"] == interactive_frame,
           "`play start --close` leaked a process or disturbed the interactive session", (games(), interactive_folder))

    # 4. Unified CLI parser: `anywhere`, `quiet`, and `# comment` work identically on CLI.
    status, answers, said = play("click 20,20 right anywhere", "key F9 quiet", "press Clicked once # comment", "get Counter.clicks")
    expect(status == 0 and len(answers) == 4 and answers[-1]["value"] == 2,
           "unified CLI parser failed on `anywhere`, `quiet`, or `# comment`", (status, answers, said))

    # Stop the interactive session so we can assert `games_left(0)` cleanly around parallel runs.
    play("stop")
    expect(not games_left(0), "failed to stop interactive session before parallel checks", games())

    # 5. Parallel `play run` (`--jobs 2`, `--jobs 1`, `GDBLOOD_PLAY_JOBS`, direct `gdblood play FILE.play`) + SIGTERM teardown.
    place = GAME.parent / "v05_parallel"
    shutil.rmtree(place, ignore_errors=True)
    place.mkdir()
    try:
        fps = os.environ.get("MAX_FPS", "10")
        s_slow = place / "0_slow.play"
        s_fast1 = place / "1_fast.play"
        s_fast2 = place / "2_fast.play"
        s_slow.write_text('start --headless\npress "Click me"\nstep 15\nexpect $Counter.clicks == 1\n')
        s_fast1.write_text('start --headless\npress "Click me"\nexpect $Counter.clicks == 1\n')
        s_fast2.write_text('start --headless\naction ui_right --frames 4\nexpect $Walker.steps == 4\n')

        # Direct `gdblood play path/to/test.play` forwarding.
        status, answers, said = play(str(s_fast1), "--max-fps", fps)
        expect(status == 0 and len(answers) == 1 and answers[0]["is_passed"] and answers[0]["file"] == str(s_fast1),
               "`gdblood play FILE.play` did not forward cleanly to `run_scripts`", (status, answers, said))

        # Parallel `--jobs 2` streams exact CLI argument order even when script 0 finishes after scripts 1 & 2.
        status, answers, said = play("run", "--jobs", "2", "--max-fps", fps, str(s_slow), str(s_fast1), str(s_fast2))
        expect(status == 0 and [a["file"] for a in answers] == [str(s_slow), str(s_fast1), str(s_fast2)]
               and all(a["is_passed"] for a in answers),
               "`play run --jobs 2` did not pass or preserve CLI order", (status, answers, said))
        expect(not games_left(0), "`play run --jobs 2` left stray Godot processes", games())

        # Env override `GDBLOOD_PLAY_JOBS=2` + serial `--jobs 1`.
        env_proc = subprocess.run(
            [GAME / "gdblood/gdblood", "play", "--json", "run", "--max-fps", fps, str(s_fast1), str(s_fast2)],
            cwd=GAME,
            env={**os.environ, "GDBLOOD_PLAY_JOBS": "2"},
            capture_output=True,
            text=True,
            timeout=1500,
        )
        env_answers = [json.loads(line) for line in env_proc.stdout.splitlines() if line.strip()]
        expect(env_proc.returncode == 0 and [a["file"] for a in env_answers] == [str(s_fast1), str(s_fast2)],
               "`GDBLOOD_PLAY_JOBS=2` failed", (env_proc.returncode, env_answers, env_proc.stderr))

        status, answers, said = play("run", "--jobs", "1", "--max-fps", fps, str(s_fast1), str(s_fast2))
        expect(status == 0 and [a["file"] for a in answers] == [str(s_fast1), str(s_fast2)],
               "`play run --jobs 1` serial mode failed", (status, answers, said))
        expect(not games_left(0), "`play run --jobs 1` left stray Godot processes", games())

        # SIGTERM teardown mid-parallel-run leaves ZERO stray Godot processes and cleans `.gdblood/play/runs`.
        s_long1 = place / "long1.play"
        s_long2 = place / "long2.play"
        s_long1.write_text('start --headless\npress "Click me"\nstep 600\nexpect $Counter.clicks == 1\n')
        s_long2.write_text('start --headless\npress "Click me"\nstep 600\nexpect $Counter.clicks == 1\n')
        proc = subprocess.Popen(
            [GAME / "gdblood/gdblood", "play", "--json", "run", "--jobs", "2", "--max-fps", "10", str(s_long1), str(s_long2)],
            cwd=GAME,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            deadline = time.monotonic() + 30
            while time.monotonic() < deadline and not games():
                if proc.poll() is not None:
                    break
                time.sleep(0.2)
            proc.send_signal(signal.SIGTERM)
            proc.wait(timeout=60)
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait(timeout=30)
        expect(not games_left(0), "SIGTERM during parallel `play run` left stray Godot processes", games())
        runs_left = list((GAME / ".gdblood/play/runs").glob("r-*")) if (GAME / ".gdblood/play/runs").exists() else []
        expect(not runs_left, "SIGTERM during parallel `play run` left run dirs behind", runs_left)
    finally:
        shutil.rmtree(place, ignore_errors=True)


def try_launcher() -> None:
    """GODOT is a script that waits for its turn, and says so."""
    launcher, godot = GAME.parent / "launcher", os.environ.get("GODOT", "godot")
    launcher.write_text(f"""#!/usr/bin/env bash\nsleep 2\nprintf 'number 4\\033[2J in line\\n' >"$GDBLOOD_WAITING.new"\nmv "$GDBLOOD_WAITING.new" "$GDBLOOD_WAITING"\nsleep 4\nrm "$GDBLOOD_WAITING"\nexec {shlex.quote(godot)} "$@"\n""")
    launcher.chmod(0o755)
    # What waits for gdblood itself has a file of its own, and that must not be taken for the launcher's.
    other = GAME.parent / "other_waiting"
    os.environ |= {"GODOT": str(launcher), "GDBLOOD_WAITING": str(other)}
    try:
        status, answers, said = play("start", "--headless", "step 1")
        expect(status == 0 and "waits for its turn: number 4[2J in line." in said and "seconds in line" in said, "does not wait for a launcher", said)
        expect(answers[0]["waits"][0]["seconds"] >= 3, "does not say in JSON how long it waited", answers)
        play("stop")
        run = subprocess.run([GAME / "gdblood/gdblood", "check", "--json", "--frames", "2"], cwd=GAME, capture_output=True, text=True, timeout=1500)
        expect(run.returncode == 0 and "seconds in line" in run.stderr, "`check` does not wait for a launcher", run.stdout + run.stderr)
        # GODOT itself may be a launcher with other words, which come last.
        expect("number 4[2J in line" in run.stderr and json.loads(run.stdout)["waits"][0].get("said"), "`check` does not say in JSON whom it waited for", run.stdout)
        # One that ends in the line has started nothing, and the answer has the wait all the same.
        works = launcher.read_text()
        launcher.write_text("""#!/usr/bin/env bash\necho "number 4 in line" >"$GDBLOOD_WAITING"\nsleep 4\necho "the line is closed" >&2\nexit 1\n""")
        run = subprocess.run([GAME / "gdblood/gdblood", "check", "--json", "--frames", "2"], cwd=GAME, capture_output=True, text=True, timeout=1500)
        expect("Godot did not start: the launcher in GODOT gave up with code 1" in run.stderr and "It last said: number 4" in run.stderr, "`check` takes a launcher that gave up for a start", run.stderr)
        expect("Godot did not start" in json.loads(run.stdout)["problems"][0]["message"], "`check --json` takes a launcher that gave up for a Godot that ended", run.stdout)
        expect(json.loads(run.stdout)["waits"][0]["said"] == "number 4 in line" and "the line is closed" in run.stdout, "`check` hides why the launcher ended", run.stdout)
        status, answers, said = play("start", "--headless", "step 1")
        expect(status != 0 and answers[0]["error"] and answers[0]["waits"][0]["said"] == "number 4 in line", "a `play start` that failed does not say in JSON whom it waited for", [answers, said])
        # It may put its file away well before it ends.
        launcher.write_text("""#!/usr/bin/env bash\necho "number 4 in line" >"$GDBLOOD_WAITING"\nsleep 4\nrm "$GDBLOOD_WAITING"\nsleep 1.5\nexit 75\n""")
        run = subprocess.run([GAME / "gdblood/gdblood", "check", "--json", "--frames", "2"], cwd=GAME, capture_output=True, text=True, timeout=1500)
        expect("Godot did not start" in json.loads(run.stdout)["problems"][0]["message"], "`check` does not know that code 75 means a launcher that gave up", run.stdout + run.stderr)
        launcher.write_text(works)
        # Two at once do not take each other's files.
        both = [subprocess.Popen([GAME / "gdblood/gdblood", "check", "--json", "--frames", "2"], cwd=GAME, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) for _ in range(2)]
        said = [one.communicate(timeout=1500) for one in both]
        expect(all(one.returncode == 0 and "seconds in line" in text[1] for one, text in zip(both, said)), "two checks at once disturb each other", said)
        expect(not other.exists() and not list((GAME / ".gdblood").glob("godot-*")), "leaves files", os.listdir(GAME / ".gdblood"))
    finally:
        os.environ["GODOT"] = godot
        del os.environ["GDBLOOD_WAITING"]


def check_dvr_and_loop(has_screen: bool) -> None:
    """Tests live state/diff, take record/replay-diff, in-game `say` callout overlay, and `gdblood.trace`."""
    takes_dir = GAME / ".gdblood/takes"
    shutil.rmtree(takes_dir, ignore_errors=True)
    start = ["start"] if has_screen else ["start", "--headless"]
    try:
        # 1. Start fresh, inspect Blood state & save baseline snapshot.
        status, answers, said = play(*start, "state", "state Walker.steps", "diff --save baseline")
        expect(status == 0 and len(answers) == 4, "DVR start/state/diff --save failed", (answers, said))
        expect(answers[1]["value"]["Counter"]["clicks"] == 0 and answers[1]["value"]["Walker"]["steps"] == 0,
               "`play state` did not return all Blood node fields", answers[1])
        expect(answers[2]["value"] == {"node": "Walker", "field": "steps", "value": 0},
               "`play state Walker.steps` did not return targeted field", answers[2])
        expect(answers[3]["value"]["label"] == "baseline", "`play diff --save` did not save snapshot", answers[3])

        # 2. Record a take with inputs, stop recording, and check diff against baseline.
        status, answers, said = play("record smoke_take", "press Click me", "action ui_right --frames 5", "record-stop", "diff --since baseline")
        expect(status == 0 and len(answers) == 5, "DVR record/inputs/record-stop/diff failed", (answers, said))
        rec_info = answers[3]["value"]
        expect(rec_info["name"] == "smoke_take" and rec_info["steps"] == 2, "`record-stop` did not save 2 steps", rec_info)
        take_dir = GAME / ".gdblood/takes/smoke_take"
        expect((take_dir / "take.json").is_file() and (take_dir / "take.play").is_file(),
               "`record-stop` did not create take.json and take.play", list(take_dir.glob("*")) if take_dir.exists() else "missing")
        changes = {(c["node"], c["field"]): (c["before"], c["after"]) for c in answers[4]["value"]["changes"] if c["kind"] == "changed"}
        expect(changes.get(("Counter", "clicks")) == (0, 1) and changes.get(("Walker", "steps")) == (0, 5),
               "`play diff --since baseline` did not report exact before -> after changes", answers[4])

        # Incremental diff reports changes once, then empty on second call.
        status, answers, _ = play("diff", "diff")
        expect(status == 0 and len(answers[0]["value"]["changes"]) >= 2 and answers[1]["value"]["changes"] == [],
               "incremental `play diff` did not advance baseline", answers)

        # 3. Exported `.play` script passes `gdblood play run`!
        status, answers, said = play("run", "--max-fps", os.environ.get("MAX_FPS", "10"), str(take_dir / "take.play"))
        expect(status == 0 and answers and answers[0]["is_passed"],
               "exported take.play failed `gdblood play run`", (answers, said))

        # 4. Headless `play replay` matches exact take (exit code 0) and pinpoints divergence (exit code 1).
        status, answers, said = play("replay", str(take_dir), "--max-fps", os.environ.get("MAX_FPS", "10"))
        expect(status == 0 and answers and answers[0]["is_matched"] and answers[0]["steps_replayed"] == 2,
               "`play replay` did not match recorded take", (answers, said))

        bad_dir = takes_dir / "smoke_bad"
        bad_dir.mkdir(parents=True, exist_ok=True)
        bad_take = json.loads((take_dir / "take.json").read_text())
        bad_take["name"] = "smoke_bad"
        bad_take["steps"][1]["state"]["Walker"]["steps"] = 999
        (bad_dir / "take.json").write_text(json.dumps(bad_take, indent=2) + "\n")
        status, answers, said = play("replay", str(bad_dir), "--diff", "--max-fps", os.environ.get("MAX_FPS", "10"))
        expect(status == 1 and answers and not answers[0]["is_matched"]
               and answers[0]["diverged_step"] == 2
               and answers[0]["first_node"] == "Walker"
               and answers[0]["first_field"] == "steps"
               and answers[0]["expected"] == "999"
               and answers[0]["actual"] == "5",
               "`play replay --diff` did not pinpoint exact step 2 Walker.steps divergence", (status, answers, said))

        # 5. In-game `say` callout overlay (with arrow, shot if screen available, and --clear).
        status, answers, said = play("say", "Check HUD alignment", "--at", "80,60", "--arrow", "80,60,300,200")
        expect(status == 0 and answers[0]["value"]["active"] is True
               and answers[0]["value"]["message"] == "Check HUD alignment"
               and answers[0]["value"]["arrow"]["to"] == {"x": 300, "y": 200},
               "`play say` did not activate overlay with arrow", (answers, said))
        status, answers, _ = play("get /root/_GdBloodPlayOverlay.layer", "get $/root/_GdBloodPlayOverlay.get_meta('message')")
        expect(status == 0 and answers[0]["value"] == 128 and answers[1]["value"] == "Check HUD alignment",
               "callout overlay CanvasLayer missing or wrong metadata", answers)
        if has_screen:
            shot_path = GAME / "say_overlay.png"
            status, answers, _ = play(f"shot {shot_path.name}")
            expect(status == 0 and shot_path.read_bytes().startswith(b"\x89PNG"), "shot with `say` overlay failed", answers)
            shot_path.unlink()
        status, answers, _ = play("say", "--clear")
        expect(status == 0 and answers[0]["value"]["active"] is False, "`play say --clear` did not clear overlay", answers)
        status, answers, _ = play("get /root/_GdBloodPlayOverlay")
        expect(status == 1, "overlay node still present after `say --clear`", answers)

        # 5b. Target-aware `say`: `--at TARGET` and `--arrow TARGET` resolve live control rect center (by text & node path).
        status, answers, said = play("say", "Button note", "--at", "Clicked once")
        expect(status == 0 and answers[0]["value"]["active"] is True
               and answers[0]["value"].get("target", "") != ""
               and isinstance(answers[0]["value"].get("rect"), list)
               and len(answers[0]["value"]["rect"]) == 4,
               "`play say --at TARGET` did not resolve control target", (answers, said))
        btn_rect = answers[0]["value"]["rect"]
        expected_cx = round(btn_rect[0] + btn_rect[2] / 2.0, 1)
        expected_cy = round(btn_rect[1] + btn_rect[3] / 2.0, 1)
        expect(abs(answers[0]["value"]["at"]["x"] - expected_cx) <= 1.0
               and abs(answers[0]["value"]["at"]["y"] - expected_cy) <= 1.0,
               "`play say --at TARGET` did not center on target rect", answers[0]["value"])
        status, answers, said = play("say", "Point here", "--arrow", "Clicked once")
        expect(status == 0 and answers[0]["value"]["active"] is True
               and answers[0]["value"].get("arrow_target", "") != ""
               and abs(answers[0]["value"]["arrow"]["to"]["x"] - expected_cx) <= 1.0
               and abs(answers[0]["value"]["arrow"]["to"]["y"] - expected_cy) <= 1.0,
               "`play say --arrow TARGET` did not aim arrow at target center", (answers, said))
        status, answers, said = play("say", "HUD path note", "--at", "Hud")
        expect(status == 0 and answers[0]["value"]["active"] is True
               and answers[0]["value"].get("target", "") == "Hud",
               "`play say --at NodePath` did not resolve node path target", (answers, said))
        # Hidden controls must be rejected cleanly by `say --at`.
        status, _, _ = play("set Hud.visible = false")
        expect(status == 0, "could not hide Hud for visibility test", "")
        status, hidden_ans, _ = play("say", "Hidden note", "--at", "Hud")
        expect(status == 1 and "hidden" in hidden_ans[0].get("error", "").lower(),
               "`play say --at` should reject hidden control", hidden_ans)
        status, _, _ = play("set Hud.visible = true")
        expect(status == 0, "could not restore Hud visibility", "")
        status, answers, _ = play("say", "--clear")
        expect(status == 0 and answers[0]["value"]["active"] is False, "`play say --clear` failed after target say", answers)
        status, answers, _ = play("get /root/_GdBloodPlayOverlay")
        expect(status == 1, "overlay node still present after target `say --clear`", answers)

        # 6. Debug-only structured `gdblood.trace` & `gdblood.trace_decision` ring buffer.
        slate_node = "$Counter.get_child(-1)"
        status, answers, said = play(
            "trace --clear",
            "get $Counter.add_child(ClassDB.instantiate('Slate'))",
            f"get {slate_node}.set('name', 'SlateTrace')",
            f"get {slate_node}.set('accessibility_name', 'TracePad')",
            f"get {slate_node}.set('custom_minimum_size', Vector2(50, 50))",
            "step",
            "press TracePad",
            "trace",
            "trace --tag slate",
            "trace --actor 7",
            "trace --actor 999",
            "state SlateTrace.mark.label",
            "trace --clear",
            "trace",
        )
        expect(status == 0 and len(answers) == 14, "DVR trace sequence failed", (answers, said))
        all_entries = answers[7]["value"]["entries"]
        slate_entries = answers[8]["value"]["entries"]
        actor7_entries = answers[9]["value"]["entries"]
        actor999_entries = answers[10]["value"]["entries"]
        expect(len(all_entries) >= 2
               and any(e["tag"] == "input" and e["actor"] == 7 and e["msg"] == "slate touched" for e in all_entries)
               and any(e["tag"] == "slate" and e.get("decision") == "increment" and e["msg"] == "touches=1" for e in all_entries),
               "`play trace` did not return Blood trace and trace_decision entries", all_entries)
        expect(len(slate_entries) == 1 and slate_entries[0]["decision"] == "increment",
               "`play trace --tag slate` did not filter correctly", slate_entries)
        expect(len(actor7_entries) >= 2 and actor999_entries == [],
               "`play trace --actor` did not filter correctly", (actor7_entries, actor999_entries))
        expect(answers[11]["value"] == {"node": "Counter/SlateTrace", "field": "mark.label", "value": "top"},
               "`play state SlateTrace.mark.label` did not read nested struct field", answers[11])
        expect(answers[13]["value"]["entries"] == [], "`play trace --clear` did not clear trace buffer", answers[13])
        play(f"get {slate_node}.free()")

        # 7. Bidirectional Human-to-Agent Pins (`pin`, `pins --json`, `pins --clear`) + overlay invisibility.
        pins_dir = GAME / ".gdblood/pins"
        shutil.rmtree(pins_dir, ignore_errors=True)
        try:
            status, look_before, _ = play("look")
            expect(status == 0, "`look` before pin failed", look_before)
            status, answers, said = play("pin", "Button padding looks tight", "--at", "Clicked once")
            expect(status == 0 and answers and answers[0]["value"]["note"] == "Button padding looks tight"
                   and answers[0]["value"]["node_type"] == "Button"
                   and answers[0]["value"]["node_text"] == "Clicked once"
                   and answers[0]["value"].get("handle", "").startswith("@")
                   and "Counter" in answers[0]["value"]["state_snapshot"],
                   "`play pin` did not save pin record with node info, @N handle, and state snapshot", (answers, said))
            pin_handle = answers[0]["value"]["handle"]
            status, handle_say, said = play("say", "Point via handle", "--arrow", pin_handle)
            expect(status == 0 and handle_say[0]["value"]["active"] is True
                   and handle_say[0]["value"].get("arrow_target", "") != "",
                   "`play say --arrow @N` did not resolve live session handle", (handle_say, said))
            play("say", "--clear")
            pin_id = answers[0]["value"]["id"]
            expect((pins_dir / f"{pin_id}.json").is_file(), "pin JSON file missing on disk", os.listdir(pins_dir) if pins_dir.exists() else "missing")
            if has_screen:
                expect(answers[0]["value"]["shot_path"].endswith(f"{pin_id}.png")
                       and (pins_dir / f"{pin_id}.png").read_bytes().startswith(b"\x89PNG"),
                       "pin screenshot missing or invalid PNG", answers[0]["value"])

            # Overlay pin markers must NOT pollute `look`, `changed`, or `ui-audit`.
            status, after_pin, said = play("look", "step 1", "ui-audit")
            expect(status == 0 and len(after_pin) == 3, "look/step/ui-audit after pin failed", (after_pin, said))
            expect(not any("_GdBloodPlayOverlay" in line or "PinsCanvas" in line for line in after_pin[0]["value"]),
                   "pin overlay leaked into `look`", after_pin[0])
            expect(not any("_GdBloodPlayOverlay" in line or "PinsCanvas" in line for line in after_pin[1].get("changed", [])),
                   "pin overlay leaked into `changed`", after_pin[1])
            audit_findings = after_pin[2]["value"].get("findings", [])
            expect(not any("_GdBloodPlayOverlay" in str(f) or "PinsCanvas" in str(f) for f in audit_findings),
                   "pin overlay leaked into `ui-audit`", audit_findings)

            # Standalone CLI `gdblood play pins --json` and `pins --clear --json`.
            status, listed, said = play("pins")
            expect(status == 0 and listed and listed[0]["count"] == 1
                   and listed[0]["pins"][0]["id"] == pin_id
                   and listed[0]["pins"][0]["note"] == "Button padding looks tight",
                   "`play pins --json` did not list saved pin", (listed, said))
            status, cleared, said = play("pins", "--clear")
            expect(status == 0 and cleared and cleared[0]["cleared"] is True and cleared[0]["removed"] == 1,
                   "`play pins --clear` did not remove pin", (cleared, said))
            expect(not (pins_dir / f"{pin_id}.json").exists(), "pin JSON still exists after `pins --clear`", pin_id)
            status, overlay_gone, _ = play("get /root/_GdBloodPlayOverlay")
            expect(status == 1, "overlay node still present after `pins --clear`", overlay_gone)
            status, empty_pins, _ = play("pins")
            expect(status == 0 and empty_pins and empty_pins[0]["count"] == 0, "`play pins` not empty after clear", empty_pins)
        finally:
            shutil.rmtree(pins_dir, ignore_errors=True)

        # 8. Visual checkpoints in Takes (`record NAME --shots` + `replay --diff` pass & visual-only regression).
        if has_screen:
            status, answers, said = play("start", "record visual_take --shots", "press Click me", "step 2", "record-stop")
            expect(status == 0 and len(answers) == 5, "`record --shots` sequence failed", (answers, said))
            vrec = answers[4]["value"]
            expect(vrec["name"] == "visual_take" and vrec["steps"] == 2 and vrec["shots"] == 2,
                   "`record --shots` did not record 2 visual checkpoints", vrec)
            visual_dir = takes_dir / "visual_take"
            expect((visual_dir / "shots/step_000.png").read_bytes().startswith(b"\x89PNG")
                   and (visual_dir / "shots/step_001.png").read_bytes().startswith(b"\x89PNG"),
                   "`record --shots` did not save baseline PNGs", list((visual_dir / "shots").glob("*")))
            vtake_json = json.loads((visual_dir / "take.json").read_text())
            expect(vtake_json["steps"][0]["shot"] == "shots/step_000.png"
                   and vtake_json["steps"][1]["shot"] == "shots/step_001.png",
                   "take.json missing relative shot checkpoint paths", vtake_json)

            # Unchanged game: visual + logic replay passes (automatically boots non-headless).
            status, answers, said = play("replay", str(visual_dir), "--diff", "--max-fps", os.environ.get("MAX_FPS", "10"))
            expect(status == 0 and answers and answers[0]["is_matched"] is True
                   and answers[0]["steps_replayed"] == 2 and answers[0]["shots_checked"] == 2,
                   "visual checkpoint `play replay` failed when unchanged", (status, answers, said))

            # Visual-only regression: change UI label text & Counter tint while keeping Blood state 100% identical.
            main_tscn = GAME / "godot/main.tscn"
            orig_tscn = main_tscn.read_text()
            try:
                expect('[node name="Counter" type="ClickCounter" parent="."]' in orig_tscn, "expected Counter node in main.tscn", orig_tscn)
                mutated = orig_tscn.replace(
                    '[node name="Counter" type="ClickCounter" parent="."]',
                    '[node name="Counter" type="ClickCounter" parent="."]\nmodulate = Color(1, 0.15, 0.15, 1)',
                    1,
                ).replace('text = "?"', 'text = "VISUAL_REGRESSION"', 1)
                main_tscn.write_text(mutated)
                status, answers, said = play("replay", str(visual_dir), "--diff", "--max-fps", os.environ.get("MAX_FPS", "10"))
                expect(status == 1 and answers and not answers[0]["is_matched"]
                       and answers[0].get("first_node", "") == ""
                       and answers[0].get("visual_diverged_step") == 1
                       and answers[0]["visual_mismatch"]["changed_pixels"] > 0
                       and answers[0]["visual_mismatch"]["changed_percent"] > 0.0
                       and isinstance(answers[0]["visual_mismatch"].get("bbox"), dict)
                       and answers[0]["visual_mismatch"]["bbox"].get("width", 0) > 0
                       and answers[0]["visual_mismatch"]["bbox"].get("height", 0) > 0,
                       "`play replay --diff` did not catch visual-only regression", (status, answers, said))
                diff_png = visual_dir / "replay-diff-step-000.png"
                expect(diff_png.is_file() and diff_png.read_bytes().startswith(b"\x89PNG"),
                       "`play replay` did not save replay-diff-step-000.png", answers[0])
            finally:
                main_tscn.write_text(orig_tscn)
    finally:
        shutil.rmtree(takes_dir, ignore_errors=True)


def main() -> int:
    has_screen = shutil.which("Xvfb") is not None
    start = ["start"] if has_screen else ["start", "--headless"]
    good = WALKER.read_text()
    slate = GAME / "ball/slate.blood"
    slate.write_text(SLATE)
    try:
        try_launcher()
        # Of two at once, the later one keeps its game, and the other ends.
        both = [subprocess.Popen([GAME / "gdblood/gdblood", "play", "start", "--headless"], cwd=GAME, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) for _ in range(2)]
        for one in both:
            one.wait(timeout=600)
        running = games_left(1)
        expect(len(running) == 1, "two at once leave another number of games than one", running)
        expect(play("status")[0] == 0, "the game of two at once does not answer", "")
        _, answers, said = play("stop")
        expect("closed the game" in answers[0]["text"], "`stop` does not say what it closed", (answers, said))
        left = games_left(0)
        expect(not left, "`stop` leaves a game", left)

        # Without a window a player can still reach every button.
        status, answers, said = play("start", "--headless", "tree", "press Click me", "get Counter.clicks")
        expect(status == 0 and answers[3]["value"] == 1, "does not play without a window", (answers, said))
        expect(node_in(answers[1], "Counter")["size"] == {"x": 1280.0, "y": 720.0}, "lays out nothing without a window", answers[1])

        counter = node_in(answers[1], "Counter")["children"][0]
        place = counter["position"]["x"] + counter["size"]["x"] / 2, counter["position"]["y"] + counter["size"]["y"] / 2
        status, answers, _ = play(f"click {place[0]:.0f},{place[1]:.0f}", "get Counter.clicks")
        expect(answers[1]["value"] == 2, "`click` misses without a window", answers)

        status, answers, said = play(*start, "tree", "press Click me", "get Counter.clicks", "action ui_right --frames 10", "get $Walker.steps")
        expect(status == 0 and len(answers) == 6, "does not play", (answers, said))
        expect(answers[3]["value"] == 1, "the button was not pressed, or its field cannot be read", answers[3])
        walker = node_in(answers[1], "Walker")
        expect(walker["fields"]["steps"] == 0 and walker["position"]["y"] >= 0, "`tree --json` lacks the state", walker)
        expect(walker["fields"]["run"] == {"is_running": False, "progress": 0.0}, "does not show a job", walker)
        expect(answers[5]["value"] == 10, "a held action does not last its frames", answers[5])
        status, answers, _ = play("wait $Walker.steps > 10 --frames 5")
        expect(status == 1 and "$Walker.steps is 10" in answers[0]["error"], "`wait` does not fail", answers)
        frame = answers[0]["frame"]
        status, answers, said = play("status", "log 3", "log", "status")
        expect(answers[0]["build"] == "debug", "`status` names another build than runs", answers[0])
        expect(status == 0 and len(answers) == 4 and 0 < len(answers[1]["text"].splitlines()) <= 3, "`log` does not stand among other commands", (answers, said))
        time.sleep(0.3)
        expect(play("status")[1][0]["frame"] == frame, "the game goes on while nobody asks", "")
        slate_node = "$Counter.get_child(-1)"
        status, answers, said = play("get $Counter.add_child(ClassDB.instantiate('Slate'))", f"get {slate_node}.set('name', 'SlateTest')",
                                     f"get {slate_node}.set('accessibility_name', 'Tablet')",
                                     f"get {slate_node}.set('custom_minimum_size', Vector2(50, 50))", "step", "press Tablet", "press right half", "press left half",
                                     f"get {slate_node}.gdblood_fields", "places 600,340 680,380",
                                     "get $SlateTest.touches", "get $SlateTest.mark.label", "get $SlateTest.empty", "get $SlateTest.position.x",
                                     f"get {slate_node}.get('gdblood_field:touches')", f"get {slate_node}.get('gdblood_field:no_such')",
                                     f"get {slate_node}.get('gdblood_field_names')", f"get {slate_node}.get('gdblood_state_version')",
                                     "get $SlateTest.touches", f"get {slate_node}.get('gdblood_state_version')",
                                     "press right half", f"get {slate_node}.get('gdblood_state_version')")
        expect(status == 0 and answers[8]["value"]["touches"] == 3, "does not press a control in Blood that draws itself", (answers, said))
        expect(any(point.get("does") == "marks the slate" for point in answers[9]["value"]), "`places` does not say what a click does", (answers, said))
        expect(answers[10]["value"] == 3 and answers[11]["value"] == "top" and answers[12]["value"] is None and isinstance(answers[13]["value"], (int, float)),
               "targeted field read fails for scalar, nested struct, Nil field, or engine property", answers[10:14])
        expect(answers[14]["value"] == {"touches": 3}, "`gdblood_field:<name>` serialized extra fields", answers[14])
        expect(answers[15]["value"] == {}, "`gdblood_field:<missing>` did not return empty dictionary", answers[15])
        expect(answers[16]["value"] == {"touches": None, "mark": None, "empty": None, "ledger": None}, "`gdblood_field_names` did not return field names alone", answers[16])
        v0, v1, v2 = answers[17]["value"], answers[19]["value"], answers[21]["value"]
        expect(isinstance(v0, int) and v1 == v0 and v2 > v1, "`gdblood_state_version` did not stay flat on read and increment on write", (v0, v1, v2))
        status_err, answers_err, _ = play("get $SlateTest.no_such")
        expect(status_err == 1 and "Its fields: touches, mark, empty, ledger" in answers_err[0].get("error", ""), "missing field error does not list Blood fields", answers_err)
        status_set, answers_set, _ = play("set SlateTest.touches = 9")
        expect(status_set == 1 and "field of the Blood struct" in answers_set[0].get("error", ""), "setting non-exported Blood field does not explain why", answers_set)
        play(f"get {slate_node}.free()")
        frame = play("status")[1][0]["frame"]
        # Whoever copies the game's folder gets a game of their own.
        copy = GAME.parent / "ball copied"
        shutil.copytree(GAME, copy, symlinks=True)
        original = folder()
        status, _, said = play("stop", game=copy)
        expect(status == 0 and "no game is running here" in said and original.exists(), "`stop` in a copy ends the original's game", said)
        expect(play("log", game=copy)[0] == 1 and play("again", game=copy)[0] == 1, "a copy goes on with the original's session", "")
        status, answers, said = play("start", "--headless", "step 5", game=copy)
        expect(status == 0 and folder(copy) != original and folder(copy).exists(), "a copy has no game of its own", said)
        play("step 5", game=copy)
        expect(play("status")[1][0]["frame"] == frame, "a copy steers the original's game", "")
        play("stop", game=copy)
        expect(play("status")[1][0]["frame"] == frame and folder() == original, "a copy ended the original's game", "")
        shutil.rmtree(copy)
        if has_screen:
            status, answers, _ = play("shot seen.png")
            expect(status == 0 and (GAME / "seen.png").read_bytes().startswith(b"\x89PNG"), "takes no picture", answers)
            (GAME / "seen.png").unlink()

        check_plain()
        frame = play("status")[1][0]["frame"]
        check_sessions()
        expect(play("status")[1][0]["frame"] == frame, "`run` disturbs the game that somebody plays", "")

        WALKER.write_text(good.replace(STEP, STEP + "    let none: Vec<str> = []\n    gdblood.print_godot(none[0])\n"))
        expect("files changed" in play("status")[2], "does not notice a changed file", "")
        status, answers, said = play("again", "get (7)", "get Nobody")
        expect(any("still not true" in answer.get("error", "") for answer in answers) and answers[-2].get("value") == 7
               and "3 of the " in said, "`again` does not go on after a command that failed", (answers, said))
        found = [problem for answer in answers for problem in answer["problems"]]
        line = 1 + WALKER.read_text().split("\n").index("    gdblood.print_godot(none[0])")
        expect(status == 1 and found and found[0]["line"] == line and found[0]["file"] == "ball/walker.blood", "`again` does not name the line of an error", answers)

        WALKER.write_text(good.replace(STEP, STEP + "    while me.steps() > 0 { me.set_steps(1) }\n"))
        before = folder()
        status, answers, said = play(*start)
        expect(status == 0 and is_gone(before), "leaves the game before running", said)
        # Nobody waits for an answer that never comes.
        with subprocess.Popen([GAME / "gdblood/gdblood", "play", "action ui_right"], cwd=GAME, stdout=subprocess.DEVNULL) as asking:
            time.sleep(1.5)
            hung = folder()
            status, _, said = play("stop")
            expect(status == 0 and is_gone(hung), "`stop` does not end a game that hangs", (said, os.listdir(hung.parent)))
            asking.wait(timeout=60)

        expect(json.loads((GAME / ".gdblood/play/session.json").read_text())["is_stopped"], "forgets that `stop` ended the game", "")
        # And without a `stop`, it says itself where it was.
        status, answers, _ = play(*start, "--patience", "3", "action ui_right")
        hang = answers[-1]["problems"]
        line = 1 + next(i for i, text in enumerate(WALKER.read_text().split("\n")) if "while me.steps()" in text)
        expect(status == 1 and hang and hang[0]["kind"] == "hang" and hang[0]["line"] == line, "does not say where a game hangs", answers)

        WALKER.write_text(good)
        check_dvr_and_loop(has_screen)
        check_v05_parallel_and_cli()
    finally:
        WALKER.write_text(good)
        slate.unlink(missing_ok=True)
        play("stop")
    if not has_screen:
        print("Skipped: pictures of `gdblood play`, because Xvfb is missing")
    print("ok: `gdblood play`")
    return 0


if __name__ == "__main__":
    sys.exit(main())
