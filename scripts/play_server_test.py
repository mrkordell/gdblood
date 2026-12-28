#!/usr/bin/env python3
"""Speaks to a game of `gdblood play` over its socket, as the command does: every command, what each of them refuses, and
what no command would send.

Usage: play_server_test.py GAME_FOLDER

GAME_FOLDER is the game `ball` that `check_command_test.py` made. `play_command_test.py` tests the command itself.
"""

import json
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path

GAME = Path(sys.argv[1]).resolve()
STAGE = Path(__file__).resolve().parent / "play_server"
HAS_SCREEN = shutil.which("Xvfb") is not None
FILES = ["stage.gd", "stage.tscn"]

failures: list[str] = []
folder = Path()


def play(*words: str) -> subprocess.CompletedProcess:
    return subprocess.run([GAME / "gdblood/gdblood", "play", *words], cwd=GAME, capture_output=True, text=True, timeout=1500)


def start(*options: str) -> None:
    global folder
    run = play("start", *options, "--scene", "res://stage.tscn")
    if run.returncode:
        sys.exit(f"the game does not start:\n{run.stdout}\n{run.stderr}")
    folder = Path(json.loads((GAME / ".gdblood/play/session.json").read_text())["folder"])


def connect() -> socket.socket:
    line = socket.socket(socket.AF_UNIX)
    line.settimeout(60)
    line.connect(str(folder / "play"))
    return line


def answer_on(line: socket.socket) -> dict:
    received = b""
    while part := line.recv(1 << 20):
        received += part
    line.close()
    return json.loads(received) if received else {}


def send(raw: bytes) -> dict:
    line = connect()
    line.sendall(raw)
    return answer_on(line)


def ask(*words: str, frames: int = 0) -> dict:
    return send(json.dumps({"words": words, "frames": frames}).encode() + b"\n")


def value(expression: str) -> object:
    """What a `get` finds. A word about it if it fails, which equals nothing."""
    answer = ask("get", expression)
    return answer["value"] if "value" in answer else f"no value: {answer}"


def expect(what: str, got: object, wanted: object) -> None:
    if got != wanted:
        failures.append(f"{what}: {got!r} instead of {wanted!r}")


def refuses(part: str, *words: str, frames: int = 0) -> None:
    answer = ask(*words, frames=frames)
    if part not in answer.get("error", ""):
        failures.append(f"`{' '.join(words)}` does not say `{part}`: {answer}")


def frames_of(*words: str, frames: int = 0) -> int:
    """How many frames pass during a command."""
    before = ask("status")["frame"]
    return ask(*words, frames=frames)["frame"] - before


def check_time() -> None:
    expect("frames of `status`", frames_of("status"), 0)
    expect("frames of `step`", frames_of("step"), 1)
    expect("frames of `step 7`", frames_of("step", "7"), 7)
    expect("frames of `tree`", frames_of("tree"), 0)
    expect("frames of a `get` that only looks", frames_of("get", "$Buy.position.length()"), 0)
    expect("frames of a `get` that asks a method", frames_of("get", "$Buy.get_index()"), 1)
    expect("frames of a `get` that asks the scene", frames_of("get", "buy(0)"), 1)
    expect("frames of `wait` for what is true", frames_of("wait", "$Stage.bought == 0"), 0)
    before = ask("status")["frame"]
    waited = ask("wait", f"$Stage.get_tree().get_frame() >= {value('$Stage.get_tree().get_frame()') + 5}")
    expect("frames that a `wait` counts", waited.get("frames"), waited["frame"] - before - 1)
    refuses("after 3 frames `$Stage.bought > 5` is still not true. Now: $Stage.bought is 0", "wait", "$Stage.bought > 5", frames=3)


def check_shows_what_changed() -> None:
    """A game puts off much of what it shows until the end of a frame. No answer may come before that."""
    ask("set", "Stage.total = 5")
    expect("the label after `set`", value("$Total.text"), "5")
    expect("what a method returns", value("$Stage.buy(3)"), 3)
    expect("the label after a method", value("$Total.text"), "3")
    ask("press", "Buy one")
    expect("the label after `press`", value("$Total.text"), "4")
    ask("click", "60,70")
    expect("the label after `click`", value("$Total.text"), "5")


def check_pictures(path: str) -> None:
    if not HAS_SCREEN:
        refuses("draws nothing", "shot", path)
        return
    expect("the picture", ask("shot", path).get("text"), f"{path}, 1152x648")
    expect("the patch at first", value(f"pixel('{path}', 20, 310)"), "ffffff")
    ask("press", "Paint")
    ask("shot", path)
    expect("the patch in a picture right after `press`", value(f"pixel('{path}', 20, 310)"), "0000ff")
    ask("step", "30")
    ask("shot", path)
    expect("what a shader draws after half a second", value(f"pixel('{path}', 80, 310)"), "ff0000")
    refuses("cannot write /none/a.png", "shot", "/none/a.png")


def check_buttons() -> None:
    before = value("$Stage.bought")
    expect("a button by its path", ask("press", "Left/More").get("text"), "pressed Left/More")
    refuses('no button is called or says "Sell". Visible buttons: Buy "Buy one", ', "press", "Sell")
    refuses('2 buttons match "More". Use a path: Left/More, Right/More', "press", "More")
    refuses("the button Secret is hidden", "press", "Secret")
    refuses("the button Locked is disabled", "press", "Locked")
    refuses("Cover (ColorRect), which takes the mouse", "press", "Under")
    refuses("outside the window", "press", "Far")
    refuses("write the place as x,y", "click", "60")
    expect("a button in a dialog", ask("press", "OK").get("text"), "pressed Dialog/Ok")
    expect("a button in a viewport on the screen", (ask("press", "Deep").get("text"), value("$Stage.deep")), ("pressed Shown/View/Deep", 1))
    expect("a button in a viewport for a texture", (ask("press", "Apart").get("text"), value("$Stage.deep")), ("pressed Canvas/Apart, in a viewport of its own", 11))
    expect("the dialog after that", value("$Dialog.visible"), False)
    expect("what the others bought", value("$Stage.bought"), before)


def check_keys() -> None:
    expect("a click beside all Controls", "on Name (LineEdit)" in ask("click", "100,220").get("text", ""), True)
    ask("type", "Ann B. 3")
    expect("typed text", value("$Name.text"), "Ann B. 3")
    ask("get", "$Name.release_focus()")
    ask("key", "Ctrl+K", frames=4)
    pressed = value("$Stage.presses")
    expect("a key", [part[1:] for part in pressed], [["Ctrl+K", True, True], ["Ctrl+K", True, False]])
    expect("how long it is held", pressed[1][0] - pressed[0][0], 4)
    refuses('Godot has no key "Hop"', "key", "Hop")
    refuses('has no action "hop"', "action", "hop")
    ask("action", "ui_accept", frames=2)
    expect("an action afterwards", value("Input.is_action_pressed('ui_accept')"), False)


def check_looking() -> None:
    expect("numbers, a place and nothing", value("$Stage.odd"), {"place": {"x": 1, "y": 2}, "color": {"r": 1, "g": 0, "b": 0, "a": 1},
        "none": None, "nan": "nan", "box": {"position": {"x": 1, "y": 2}, "size": {"x": 3, "y": 4}}, "bytes": [1, 2]})
    expect("a long list", len(value("$Stage.many")), 1000)
    expect("a freed object", value("$Stage.gone"), {"freed": True})
    expect("a node", value("$Left/More.get_parent()"), {"node": "Left", "class": "VBoxContainer"})
    expect("a name with a dot and no $", value("Buy.text"), "Buy one")
    expect("a large answer", len(value("$Stage.big_text()")), 900)
    node = value("Buy")
    expect("a whole node", (node["path"], node["class"], node["properties"]["text"]), ("Buy", "Button", "Buy one"))
    tree = ask("tree", "Left")
    expect("a part of the tree", (tree["value"]["name"], [child["name"] for child in tree["value"]["children"]]), ("Left", ["More"]))
    refuses("2 nodes are called More: Left/More, Right/More", "get", "More")
    refuses("there is no node Totla. Did you mean Total?", "get", "Totla")
    refuses("Total has no `txt`", "get", "$Total.txt")
    refuses("cannot read `$Total.text +`", "get", "$Total.text +")
    refuses("A node needs a $ before its name", "get", "missing(1)")
    refuses("Stage has no property `mana` that can be set", "set", "Stage.mana = 1")
    refuses("write it as: set Player.position", "set", "Stage 1")
    before = value("$Stage.total")
    refuses("there is no node Nobody", "set", "Stage.total = $Nobody.total")
    expect("a property after a `set` that failed", value("$Stage.total"), before)
    refuses("there is no command `dance`", "dance")


def check_errors() -> None:
    answer = ask("get", "$Stage.complain(3)")
    found = {error["message"]: (error["kind"], error["count"]) for error in answer["errors"]}
    expect("what went wrong during a command", found, {"too much": ("error", 3), "nearly": ("warning", 1)})
    expect("where", answer["errors"][0]["scripts"][0]["function"] if answer["errors"] and answer["errors"][0]["scripts"] else answer, "complain")
    expect("what was printed", answer["printed"], ["one\ntwo"])
    after = ask("status")
    expect("errors told once", (after["errors"], after["printed"]), ([], []))


def check_bad_company() -> None:
    """Whoever does not keep to the form must not end the game, nor keep it from others."""
    for raw in (b"\n", b"hello\n", b"[1]\n", b"{}\n", b'{"words":[]}\n', b'{"words":"tree"}\n', b"\xff\xfe\n"):
        expect(f"the answer to {raw!r}", "this is no command" in send(raw).get("error", ""), True)
    connect().close()
    line = connect()
    line.sendall(b'{"words":["st')
    line.close()
    # One that says nothing, and one that asks a long time and does not stay for the answer.
    silent = connect()
    begin = time.monotonic()
    expect("a command after a silent one", "frame" in ask("status"), True)
    expect("it waits no longer than needed", time.monotonic() - begin < 30, True)
    silent.close()
    line = connect()
    line.sendall(b'{"words":["get","$Stage.big_text()"]}\n')
    line.close()
    line = connect()
    line.sendall(b'{"words":["step","5"]}\n')
    line.close()
    expect("a command after one whose sender left", "frame" in ask("status"), True)
    # Two at once are answered in turn, each with its own answer.
    first, second = connect(), connect()
    first.sendall(b'{"words":["step","5"]}\n')
    second.sendall(b'{"words":["get","$Total.text"]}\n')
    ends = answer_on(first)["frame"], answer_on(second)
    expect("the second of two at once", (ends[1].get("frame"), "value" in ends[1]), (ends[0], True))
    # A command in two pieces, as a busy machine may deliver it.
    line = connect()
    line.sendall(b'{"words":["get",')
    time.sleep(0.5)
    line.sendall(b'"$Buy.text"]}\n')
    expect("a command in two pieces", answer_on(line).get("value"), "Buy one")


def check_end() -> None:
    answer = ask("press", "Leave")
    expect("a game that ends itself", (answer.get("ended"), "error" in answer), (True, False))
    for _ in range(100):
        if not folder.exists():
            break
        time.sleep(0.1)
    expect("its folder is gone", folder.exists(), False)
    start("--headless")
    run = play("get $Stage.stop_answering()")
    expect("a crash", (run.returncode, "the game ended without an answer" in run.stdout), (1, True))


def main() -> int:
    for name in FILES:
        shutil.copy(STAGE / name, GAME / "godot" / name)
    picture = GAME / "seen.png"
    try:
        start(*([] if HAS_SCREEN else ["--headless"]))
        frames = value("$Stage.drawn"), ask("step", "4"), value("$Stage.drawn")
        expect("frames drawn for a game that waits for them", frames[2] - frames[0], 4)
        for part in (check_time, check_shows_what_changed, lambda: check_pictures(str(picture)), check_buttons, check_keys, check_looking,
                     check_errors, check_bad_company, check_end):
            part()
    finally:
        play("stop")
        picture.unlink(missing_ok=True)
        for name in FILES + ["stage.gd.uid"]:
            (GAME / "godot" / name).unlink(missing_ok=True)
    if failures:
        print("\n".join(f"FAILED {failure}" for failure in failures))
        return 1
    print("ok: the game answers `gdblood play`" + ("" if HAS_SCREEN else ", without pictures, because Xvfb is missing"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
