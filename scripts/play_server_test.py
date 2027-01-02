#!/usr/bin/env python3
"""Speaks to a game of `gdblood play` over its socket, as the command does: every command, what each of them refuses, and
what no command would send.

Usage: play_server_test.py GAME_FOLDER

GAME_FOLDER is the game `ball` that `check_command_test.py` made. `play_command_test.py` tests the command itself.
"""

import json
import os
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
    run = play("start", "--max-fps", os.environ.get("MAX_FPS", "10"), "--size", "1152x648", *options, "--scene", "res://stage.tscn")
    if run.returncode:
        sys.exit(f"the game does not start:\n{run.stdout}\n{run.stderr}")
    folder = Path(json.loads((GAME / ".gdblood/play/session.json").read_text())["folder"])


def endpoint() -> dict:
    return json.loads((folder / "play").read_text())


def connect() -> socket.socket:
    ep = endpoint()
    line = socket.create_connection((ep.get("host", "127.0.0.1"), int(ep["port"])), timeout=400)
    return line


def answer_on(line: socket.socket) -> dict:
    received = b""
    while part := line.recv(1 << 20):
        received += part
    line.close()
    return json.loads(received) if received else {}


def fails(what: str) -> None:
    """Remembers a failure, with the line of the check outside of the functions that all of them use."""
    frame = sys._getframe(2)
    failures.append(f"scripts/play_server_test.py:{frame.f_lineno}: failed: {what}")


def send(raw: bytes) -> dict:
    line = connect()
    line.sendall(raw)
    return answer_on(line)


def ask(*words: str, frames: int = 0) -> dict:
    return send(json.dumps({"words": words, "frames": frames, "token": endpoint().get("token", "")}).encode() + b"\n")


def value(expression: str) -> object:
    """What a `get` finds. A word about it if it fails, which equals nothing."""
    answer = ask("get", expression)
    return answer["value"] if "value" in answer else f"no value: {answer}"


def expect(what: str, got: object, wanted: object) -> None:
    if got != wanted:
        fails(f"{what}: {got!r} instead of {wanted!r}")


def refuses(part: str, *words: str, frames: int = 0) -> None:
    answer = ask(*words, frames=frames)
    if part not in answer.get("error", ""):
        fails(f"`{' '.join(words)}` does not say `{part}`: {answer}")


def frames_of(*words: str, frames: int = 0) -> int:
    """How many frames pass during a command."""
    before = ask("status")["frame"]
    return ask(*words, frames=frames)["frame"] - before


def says(what: str, *words: str, text: str = "", changed: list[str] | None = None) -> None:
    """A command that works: how its text begins, and what it says has changed."""
    answer = ask(*words)
    if "error" in answer or not answer.get("text", "").startswith(text) or (changed is not None and answer.get("changed") != changed):
        fails(f"{what}: {answer}")


def check_time() -> None:
    expect("frames of `status`", frames_of("status"), 0)
    expect("frames of `step`", frames_of("step"), 1)
    expect("frames of `step 7`", frames_of("step", "7"), 7)
    expect("frames of `tree`", frames_of("tree"), 0)
    expect("frames of a `get` that only looks", frames_of("get", "$Buy.position.length()"), 0)
    expect("frames of a `get` that asks a const method", frames_of("get", "$Buy.get_index()"), 0)
    expect("frames of a `get` that asks a mutating method", frames_of("get", "$Stage.buy(0)"), 1)
    expect("frames of a `get` that asks the scene", frames_of("get", "buy(0)"), 1)
    expect("frames of `wait` for what is true", frames_of("wait", "$Stage.bought == 0"), 0)
    before = ask("status")["frame"]
    waited = ask("wait", f"$Stage.get_tree().get_frame() >= {value('$Stage.get_tree().get_frame()') + 5}")
    expect("frames that a `wait` counts", waited.get("frames"), waited["frame"] - before)
    refuses("takes a number of frames, and `abc` is none", "step", "abc")
    exactly = ask("wait", f"$Stage.get_tree().get_frame() >= {value('$Stage.get_tree().get_frame()') + 5}", frames=waited["frames"])
    expect("a `wait` for what comes true in its last frame", exactly.get("frames"), waited["frames"])
    refuses("after 3 frames `$Stage.bought > 5` is still not true. Now: $Stage.bought is 0", "wait", "$Stage.bought > 5", frames=3)


def check_shows_what_changed() -> None:
    """A game puts off much of what it shows until the end of a frame. No answer may come before that."""
    ask("set", "Stage.total = 5")
    expect("the label after `set`", value("$Total.text"), "5")
    expect("what a method returns", value("$Stage.buy(3)"), 3)
    expect("the label after a method", value("$Total.text"), "3")
    expect("a hint after the first press", "step 30" in ask("press", "Buy one").get("hint", ""), True)
    expect("the label after `press`", value("$Total.text"), "4")
    ask("click", "60,70")
    expect("the label after `click`", value("$Total.text"), "5")


def check_pictures(path: str) -> None:
    if not HAS_SCREEN:
        refuses("draws nothing", "shot", path)
        return
    shot_ans = ask("shot", path)
    expect("the picture", shot_ans.get("text", "").startswith(f"{path}, 1152x648 ["), True)
    expect("the picture renderer field", bool(shot_ans.get("value", {}).get("renderer")), True)
    expect("a viewport's texture in the first picture", value(f"pixel('{path}', 1050, 350)"), "00ff00")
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
    refuses('no button, menu item, tab or row is called or says "Sell". Visible buttons: Buy "Buy one", ', "press", "Sell")
    refuses('2 buttons match "More". Use a path: Left/More, Right/More', "press", "More")
    refuses("the button Secret is hidden", "press", "Secret")
    refuses("the button Locked is disabled", "press", "Locked")
    refuses("a player cannot click Under: it is covered by Cover (ColorRect)", "press", "Under")
    refuses("outside the window", "press", "Far")
    refuses("there is no node 60", "click", "60")
    refuses("there is no node abc,3", "click", "abc,3")
    expect("a button in a dialog", ask("press", "OK").get("text"), "pressed Dialog/Ok")
    expect("a button in a viewport on the screen", (ask("press", "Deep").get("text"), value("$Stage.deep")), ("pressed Shown/View/Deep", 1))
    expect("a button in a viewport for a texture", (ask("press", "Apart").get("text"), value("$Stage.deep")), ("pressed Canvas/Apart, in a viewport of its own", 11))
    expect("the dialog after that", value("$Dialog.visible"), False)
    expect("what the others bought", value("$Stage.bought"), before)


def check_what_a_click_did() -> None:
    """`pressed` is what the button says, and never what `play` tried."""
    says("a change", "press", "Buy", text="pressed Buy", changed=[f"Total says \"{value('$Stage.bought') + 1}\", and said \"{value('$Stage.bought')}\""])
    says("no change, beside a clock", "press", "Nothing", text="pressed Nothing", changed=[])
    grown = ask("press", "Grow").get("changed", [])
    expect("other changes", sorted(line for line in grown if " new" not in line), ["Locked is enabled", "Sound is hidden"])
    grown = ask("press", "Grow").get("changed", [])
    expect("new nodes", [line.split(" (")[-1] for line in grown], ["Label) is new, and 2 more like it"])
    ask("set", "Sound.visible = true")
    says("a check box", "press", "Sound", text="pressed Sound", changed=["Sound is on"])
    says("a half covered button", "press", "Half", text="pressed Half")
    says("a button for the right mouse button", "press", "Other", text="pressed Other, with the right mouse button")
    says("the left one there", "click", "760,70", text="clicked (760.0, 70.0), on Other (Button), but it did not fire: it does not take this mouse button")
    says("the right one there", "click", "760,70 right", text="right-clicked (760.0, 70.0), on Other (Button): pressed")
    refuses("but it did not fire: it was disabled when the mouse button went down", "press", "Fading")
    refuses("it is covered by Canvas/CanvasLid (ColorRect)", "press", "Buried")
    ask("set", "Shown/View.gui_disable_input = true")
    refuses("Shown (SubViewportContainer) gets the mouse, and passes nothing on to it: its viewport has gui_disable_input", "press", "Deep")
    ask("set", "Shown/View.gui_disable_input = false")
    expect("what fired so far", value("$Stage.done"), ["Nothing", "Grow", "Grow", "Half", "Other", "Other"])
    ask("get", "$Stage.halt(true)")
    refuses("it did not fire: the tree is paused", "press", "Down")
    says("a click in a paused tree", "click", "980,70")
    expect("it does not claim a press", "pressed" in ask("click", "980,70").get("text", "pressed"), False)
    refuses("it did not fire: the tree is paused", "press", "Sound")
    ask("get", "$Stage.halt(false)")
    says("a press after the pause", "press", "Down", text="pressed Down")
    says("a dialog that opens", "press", "Ask", text="pressed Ask", changed=['Sure is shown, with "Cancel", "OK"'])
    refuses("a player cannot click Buy: Sure is open and takes all input", "press", "Buy")
    says("a click behind it", "click", "60,70", text="clicked (60.0, 70.0), but Sure is open and takes all input")
    expect("a dialog is in the window", value("$Sure.is_embedded()"), True)
    says("its button", "press", "OK", text="pressed", changed=["Sure is hidden"])
    expect("what it did", value("$Stage.done[-1]"), "sure")


def check_menus_and_scrolling() -> None:
    says("an item of a menu", "press", "Hard", text="chose Hard in Level", changed=['Level says "Hard", and said "Easy"'])
    says("the menu itself", "press", "Level", text="pressed Level. Its menu is open")
    says("an item by its path", "press", "Level/Normal", text="chose Normal in Level")
    expect("what they did", value("$Stage.done.slice(-2)"), [2, 1])
    says("a row out of sight", "press", "Row 15", text="pressed Scroll/Rows/Row 15, after scrolling Scroll")
    expect("it fired", value("$Stage.done[-1]"), "Row 15")
    ask("set", "Scroll.scroll_vertical = 0")
    says("the wheel", "wheel", "Scroll down 2", text="turned the wheel at (665.0, 200.0), on Scroll")
    expect("it scrolled", value("$Scroll.scroll_vertical > 0"), True)
    says("the wheel at the end", "wheel", "Scroll up 50", text="turned the wheel")
    expect("it is back", value("$Scroll.scroll_vertical"), 0)
    expect("no further", "did not scroll" in ask("wheel", "Scroll up").get("text", ""), True)
    refuses("write it as: wheel Rows down 3", "wheel", "Scroll sideways")


def check_choices() -> None:
    says("the first word of a text", "press", "Quit", text='pressed Quit (Esc), which said "Quit (Esc)"')
    refuses('one text that a player can press. Name one of these: Save Game (F5) "Save Game (F5)" (hidden)', "press", "Save Game")
    refuses('Load Game (F9) "Load Game (F9)" (disabled)', "press", "Load Game")
    refuses('no button, menu item, tab or row is called or says "Game"', "press", "Game")
    refuses('is called or says "Don"', "press", "Don")
    refuses('Items "Item 1", Items "Item 2"', "press", "Item")
    refuses(", .. 30 in all", "press", "Item")
    expect("none of these pressed anything", value("$Stage.done[-1]"), "Quit (Esc)")
    says("a tab", "press", "Armour", text="pressed Armour in Tabs: ", changed=["Tabs/Weapons is hidden", "Tabs/Armour is shown"])
    says("a row in sight", "press", "Item 1", text="pressed Item 1 in Items: ")
    says("a row out of sight", "press", "Items/Item 25", text="pressed Item 25 in Items: ")
    expect("what they did", value("$Stage.done.slice(-2)"), [1, 25])
    says("a radio button", "press", "Right hand", text="pressed Right hand", changed=["Left hand is off", "Right hand is on"])
    says("pausing", "press", "Pause", text="pressed Pause", changed=["the game is paused"])
    refuses("it did not fire: the tree is paused", "press", "Weapons")
    says("going on", "press", "Pause", text="pressed Pause", changed=["the game is not paused any more"])
    says("a control that frees itself", "click", "Slot", text="clicked (1100.0, 540.0), on Slot (ColorRect)", changed=["Slot (ColorRect) is gone"])


def check_meanwhile() -> None:
    """What ticks on its own is never laid to a press, however slowly it ticks."""
    ask("step", "14")
    seen = [ask("press", "Nothing") for _ in range(8)]
    expect("no change is laid to the presses", [answer["changed"] for answer in seen], [[]] * 8)
    expect("every press has the fast clock", all(any(line.startswith("Ticks says") for line in answer["meanwhile"]) for answer in seen), True)
    slow = [line for answer in seen for line in answer["meanwhile"] if line.startswith("Slow says")]
    expect("the slow clock is told apart", (len(slow) >= 2, all("without input before)" in line for line in slow)), (True, True))
    expect("the hint is told once", [answer.get("hint") for answer in seen], [None] * 8)


def check_dragging() -> None:
    says("a node to a place", "drag", "Crate 900,220", text="dragged from (820.0, 170.0), on Crate (ColorRect), to (900.0, 220.0). Crate is at (880.0, 200.0) now")
    says("something to drop", "drag", "Token Purse", text="dragged from (920.0, 170.0), on Token (ColorRect), to (1020.0, 170.0). Purse took what was dropped")
    expect("it was dropped", value("$Stage.done[-1]"), "coin")
    expect("a wrong place to drop", ask("drag", 'Token "Buy"').get("text", "").endswith("Buy did not take what was dropped"), True)
    ask("set", "Stage.mouse_filter = 2")
    expect("no place to drop", ask("drag", "Token 1100,600").get("text", "").endswith("There is no Control to drop it on"), True)
    ask("set", "Stage.mouse_filter = 0")
    refuses("write it as: drag Crate 500,300", "drag", "Crate")
    refuses("there is no node Nobody", "drag", "Crate Nobody")


def check_drawn_buttons() -> None:
    """A button without a text goes by what the game says of it elsewhere, in what is asked and in what is answered."""
    says("its name for screen readers", "press", "Lemons", text="pressed @Button@")
    expect("the answer names it", ask("press", "lemons").get("text", "").endswith(' "Lemons"'), True)
    says("its tooltip", "press", "Undo Ctrl+Z", text="pressed @Button@")
    says("the first word of its tooltip", "press", "Undo", text="pressed @Button@")
    says("the labels in it", "press", "Lamp 40 watts", text="pressed @Button@")
    says("one of them", "press", "40 watts", text="pressed @Button@")
    says("a name that ends like an option", "click", "Turn right", text="clicked (")
    says("in quotes, with an option", "click", '"Turn right" right', text="right-clicked (")
    expect("what they did", value("$Stage.done.slice(-7)"), ["Lemons", "Lemons", "Undo   Ctrl+Z", "Undo   Ctrl+Z", "card", "card", "Turn right"])
    refuses('2 buttons match "Twice". Use a path: @Button@', "press", "Twice")
    refuses('"Lemons", "Undo Ctrl+Z", "Turn right", "Twice", "Twice", "Lamp 40 watts"', "press", "Sell")
    refuses('This has it as a part: @Control@', "press", "noon")
    refuses("from 500,590 to 600,630, which the game draws", "press", "noon")
    says("what is no button", "press", "The day: morning, noon", text="clicked (550.0, 610.0), on @Control@")
    says("the same place by its words", "click", "The day: morning, noon shift", text="clicked (550.0, 610.0) with Shift, on @Control@")
    expect("the key counts", value("$Stage.done[-1]").startswith("Shift+Left Mouse Button"), True)
    says("what is no button and ends like an option", "press", "Lane right", text="clicked (515.0, 560.0), on @ColorRect@")
    refuses('2 things are called "Lane". Use a path: @ColorRect@', "press", "Lane")
    refuses("it is covered by Tarp (ColorRect)", "press", "Roof")
    says("a place, though something hidden is called that", "click", "300,300", text="clicked (300.0, 300.0)")
    says("the right button, though something hidden is called that", "click", "Pad right", text="right-clicked (670.0, 610.0)")
    refuses('"Cost: 1,000"', "click", "Cost: 1,0")
    says("a label with a number", "click", "Cost: 1,000", text="clicked (")
    says("a visible button beside a hidden one with the exact name", "press", "Open", text="pressed OPEN")
    expect("the tree names it", 'called "Lemons"' in ask("tree", "Stage")["text"], True)
    refuses("Did you mean @Button@", "get", "Lemons")


def check_mouse_buttons() -> None:
    says("the right one", "drag", "Pad 700,600 right shift", text="right-dragged with Shift from (670.0, 610.0), on Pad (ColorRect), to (700.0, 600.0)")
    expect("what the game got", value("$Stage.done[-1]"), [2, True, True])
    says("the middle one", "drag", "630,600 Pad middle", text="middle-dragged from (630.0, 600.0)")
    expect("what the game got then", value("$Stage.done[-1]"), [4, False, False])
    expect("nothing is held afterwards", value("[Input.is_key_pressed(4194325), Input.get_mouse_button_mask()]"), [False, 0])
    refuses("After that may come right or middle", "drag", "Pad 700,600 sideways")
    says("a row by its words", "drag", "'Item 1' Pad", text="dragged from (")


def check_what_it_did_not_do() -> None:
    """An answer must not let an agent believe that something worked."""
    expect("a node of the world behind a panel", ask("click", "Shed")["text"].split("on Stage")[-1], " (Control, stage.gd). But Stage lies over Shed: hide it, or turn the camera")
    ask("set", "Stage.mouse_filter = 2")
    says("a node of the world", "click", "Shed", text="clicked (")
    expect("it aims at what is drawn", 700 < float(ask("click", "Shed")["text"].split("(")[1].split(",")[0]) < 1100, True)
    expect("it says that it is there", "where Shed is in front" in ask("click", "Shed")["text"], True)
    expect("it knows a body", "where Rock is in front" in ask("click", "Rock")["text"], True)
    spot = ask("click", "Shed")["text"].split("(")[1].split(")")[0]
    expect("a place in the world has a name", ask("hover", spot.replace(" ", ""))["text"].split("In the 3D world, ")[-1].partition(" ")[2], "(MeshInstance3D) in Shed is there")
    refuses("Beyond is outside the window", "click", "Beyond")
    ask("set", "Stage.mouse_filter = 0")
    expect("a click that does nothing", ask("press", "Nothing").get("nothing"), True)
    expect("the keys of the wheel", "with Shift at" in ask("wheel", "Scroll up shift")["text"], True)
    built = ask("press", "Build")["changed"]
    expect("words first, and the world in numbers", (built[0], built[-1]), ('Sign says "6 stones", and said ""', "in the 3D world: 12 nodes new, 2 nodes hidden"))
    ask("get", "$Stage.start_clock()")
    ask("step", "10")
    answer = ask("press", "Build")
    expect("a clock that a press sets to other words", any(line.startswith('Sign says "6 stones"') for line in answer["changed"]), True)


def check_things() -> None:
    """What has no node of its own, by the names that the game gives it."""
    says("a part of a Control", "click", "evening", text="clicked (")
    expect("it was that part", value("$Stage.done[-1]"), "Evening")
    says("the same with press", "press", "Morning", text="clicked (")
    expect("it was the other part", value("$Stage.done[-1]"), "Morning")
    refuses('Night is behind "Evening". First: press Later', "click", "Night")
    ask("set", "Stage.mouse_filter = 2")
    # A container hands on what it does not take.
    ask("get", "$Stage.cover_all()")
    says("a tile below a container", "click", "tile -5,3", text="clicked (")
    expect("it was that tile", value("$Stage.done[-1]"), "tile -5,3")
    refuses("is not true", "expect", '"tile -5,3" gone')
    ask("get", "$Column.free()")
    ask("set", "Nothing.visible = false")
    for wanted, meant in (("tile -5,3", "tile -5,3"), ("key=-4,4", "tile -4,4"), ("nothing", "")):
        says("a tile", "click", wanted, text="clicked (")
        expect("it was that tile", value("$Stage.done[-1]"), meant)
    ask("set", "Nothing.visible = true")
    refuses("The game itself names, with the tool in hand: ", "click", "tile 9,9")
    says("from tile to tile", "drag", '"tile -6,3" "tile -4,3"', text="dragged from (")
    says("so far from a tile", "drag", '"tile -6,3" +40,-10 right', text="right-dragged from (")
    seen = ask("look")["value"]
    expect("the kinds", [line.split(",")[0] for line in seen if line.startswith(("tile: ", "time: "))], ["tile: 6", "time: 3 and 2 of them in sight"])
    expect("all of a kind", len(ask("look", "tile")["value"]), 6)
    expect("one that is not in sight", ask("look", "time")["value"][2], '"Night" key=Night is behind "Evening". First: press Later')
    seen = ask("places", "24x16")
    tiles = [point for point in seen["value"] if point.get("what") == "tile"]
    expect("tiles on the map", {point["name"] for point in tiles} <= {f"tile {x},{y}" for x in (-6, -5, -4) for y in (3, 4)} and len(tiles) > 3, True)
    expect("what a click does", ". A click: takes the tile" in seen["text"], True)
    expect("a mesh and a button", ["Rock" in seen["text"], "a button" in seen["text"]], [True, True])
    expect("what is not in sight", ["Beyond is outside the window, right" in seen["text"] or '"Night" is behind' in seen["text"], "First: press Later" in seen["text"]], [True, True])
    says("a tile by a place of the map", "click", f"{tiles[0]['at']['x']:.0f},{tiles[0]['at']['y']:.0f}", text="clicked (")
    expect("it is the one that the map named", value("$Stage.done[-1]"), tiles[0]["name"])
    # A button that hands the click on is pressed all the same, also over a tile.
    spot = f"{tiles[0]['at']['x']:.0f},{tiles[0]['at']['y']:.0f}"
    ask("set", "Nothing.mouse_filter = 1")
    ask("set", f"Nothing.position = Vector2({spot}) - Vector2(50, 20)")
    over = [point for point in ask("places", "24x16")["value"] if point["at"] == tiles[0]["at"]]
    expect("a button over a tile", [point.get("what") for point in over], ["Nothing, a button"])
    ask("click", spot)
    expect("it is pressed", value("$Stage.done.slice(-2).has('Nothing')"), True)
    ask("set", "Nothing.position = Vector2(340, 400)")
    ask("set", "Nothing.mouse_filter = 0")
    ask("set", "Ground.tells = true")
    heard = ask("places", "24x16 hover")
    expect("what the game says under the mouse", '"Free: tile ' in heard["text"] and 'the game says "Point at a tile"' in heard["text"], True)
    expect("where its two answers differ", "on the screen, and by `_play_pointed` that a click takes the tile" in heard["text"], True)
    # A game that leaves out movements for a while after a slow frame.
    ask("set", "Ground.is_lazy = true")
    ask("hover", "20,20")
    heard = ask("places", "24x16 hover")
    late = [point for point in heard["value"] if point.get("what") == "tile" and point["name"] not in point.get("says", "")]
    expect("no answer of the point before", late, [])
    ask("set", "Ground.is_lazy = false")
    ask("set", "Ground.tells = false")
    ask("set", "Sign.text = ''")
    refuses("write it as: places", "places", "many")
    ask("set", "Stage.mouse_filter = 0")


def check_hold() -> None:
    """What stays down over several commands."""
    says("a button stays down", "hold", "700,30 right", text="holds right at 700,30")
    ask("hover", "720,40")
    answer = ask("get", "[Input.is_mouse_button_pressed(2), Input.is_mouse_button_pressed(1)]")
    expect("over the next commands", [answer["value"], answer["held"]], [[True, False], "right at 720,40"])
    refuses("right is held already, so `click` cannot press it", "click", "700,30 right")
    expect("a refusal lets nothing go", value("Input.is_mouse_button_pressed(2)"), True)
    says("a key with it", "hold", "W", text="holds W")
    ask("hold", "shift")
    expect("two keys", value("[Input.is_key_pressed(87), Input.is_key_pressed(4194325)]"), [True, True])
    says("a key alone", "release", "W", text="released W")
    expect("only that one", value("[Input.is_key_pressed(87), Input.is_key_pressed(4194325), Input.is_mouse_button_pressed(2)]"), [False, True, True])
    says("all", "release", text="released right at 720,40 and shift")
    refuses("nothing is held", "release")
    ask("hold", "500,300")
    refuses("Left is held, and the mouse would drag over all points", "places", "400,200 600,400 hover")
    expect("the mouse stays", ask("status").get("held"), "left at 500,300")
    ask("hold", "Left")
    refuses("Say `release mouse left` or `release key Left`", "release", "Left")
    expect("both stay down", value("[Input.is_mouse_button_pressed(1), Input.is_key_pressed(4194319)]"), [True, True])
    says("the arrow", "release", "key Left", text="released key Left")
    says("the only one that is left", "release", "Left", text="released left at 500,300")
    ask("hold", "Left")
    says("the arrow alone", "release", "Left", text="released key Left")
    says("two keys at once", "hold", "Ctrl+W", text="holds ctrl and W")
    refuses("W is held already", "key", "W")
    refuses("W is held already", "key", "Ctrl+W")
    refuses("W is held already", "hold", "W")
    expect("the game sees both", value("[Input.is_key_pressed(87), Input.is_key_pressed(4194326)]"), [True, True])
    says("both again", "release", "Ctrl+W", text="released W and ctrl")
    ask("hold", "700,30")
    expect("a failed command lets nothing go", ask("click", "No such thing").get("held"), "left at 700,30")
    expect("so it is still down", value("Input.is_mouse_button_pressed(1)"), True)
    ask("release")


def check_large_world() -> None:
    """Thousands of nodes with a name, and nothing in the game that says what is where."""
    for node in ("Day", "Ground", "Yard"):
        ask("set", f"{node}.visible = false")
    ask("get", "$Stage.put_boxes(6000)")
    seen = ask("places")
    expect("an answer in time", "may be behind something: to ask for all takes too long" in seen.get("text", ""), True)
    expect("the game goes on", ask("step", "2").get("error"), None)
    ask("get", "$Stage.put_boxes(0)")
    for node in ("Day", "Ground", "Yard"):
        ask("set", f"{node}.visible = true")


def check_crates() -> None:
    """Things without a key of their own, in a layer that lies elsewhere."""
    ask("set", "Stage.mouse_filter = 2")
    ask("get", "$Stage.put_crates(false)")
    moves = value("$Yard/Crates.moves")
    expect("`expect` sees it", ask("expect", 'look "barrel"').get("error"), None)
    expect("without moving the mouse", value("$Yard/Crates.moves"), moves)
    expect("`wait` sees it too", ask("wait", 'look "barrel"', frames=30).get("error"), None)
    says("the name as `look` prints it", "click", '"the \\"old\\" crate"', text="clicked (")
    expect("it was that one, in its layer", 'the "old"  crate' in value("$Stage.done.slice(-2)"), True)
    expect("two of one name", "gives the name \"barrel\" to another place too" in ask("click", "barrel")["text"], True)
    ask("get", "$Stage.put_crates(true)")
    refuses('"barrel" went away from', "click", "barrel")
    ask("get", "$Stage.put_crates(false, true)")
    expect("a slow rule", any("so slow that the search stopped" in line for line in ask("look")["value"]), True)
    refuses("so slow that the search stopped", "click", "tub")
    ask("get", "$Yard/Crates.crates.clear()")
    ask("set", "Yard/Crates.is_slow = false")
    ask("set", "Stage.mouse_filter = 0")


def check_seeing() -> None:
    says("a tooltip", "hover", "Build", text="the mouse is at (1045.0, 610.0), on Build (Button), whose tooltip says \"Puts six stones there\"")
    says("a tooltip that is drawn", "hover", "Build", text="the mouse is")
    seen = ask("look")
    expect("a button that the game draws", any(line.startswith('"Lemons" @Button@') for line in seen["value"]), True)
    expect("nothing hidden", any("Spoons" in line or "Secret" in line for line in seen["value"]), False)
    expect("a tick", any(line.startswith('"Left hand" Left hand o') for line in seen["value"]), True)
    expect("what is scrolled away", any("more are out of sight" in line for line in seen["value"]), True)
    expect("a part of it", ask("look", "Left")["value"][0], '"More" Left/More at ' + ask("look", "Left")["value"][0].split(" at ")[1])
    ask("set", "Sign.text = 'Fans come in here. '.repeat(20) + 'It leads nowhere yet.'")
    line = next(line for line in ask("look")["value"] if " Sign at " in line)
    expect("a long text says how to get the rest", "(401 letters, and `look Sign` has them all)" in line, True)
    expect("which has the rest", "leads nowhere yet." in ask("look", "Sign")["value"][0], True)
    ask("set", "Sign.text = ''")
    ask("set", "Name.text = ''")
    ask("press", "Nothing")
    expect("nothing is new after some time", ask("step", "310").get("error") or any("s of the game" in line for line in ask("look")["value"]), False)
    ask("get", "$Stage.say('Ground floor only')")
    ask("step", "30")
    line = next(line for line in ask("look")["value"] if "Ground floor only" in line)
    expect("how long a text has been there", 0.3 <= float(line.split("new for ")[1].split(" ")[0]) <= 0.6, True)
    ask("get", "$Stage.say('')")
    ask("set", "Locked.tooltip_text = 'Choose a stand first'")
    ask("set", "Locked.disabled = true")
    expect("why it is disabled", any('Locked DISABLED: "Choose a stand first"' in line for line in ask("look")["value"]), True)
    refuses('is disabled. Its tooltip: "Choose a stand first"', "click", "Locked")
    ask("set", "Locked.disabled = false")
    expect("a hidden part is one line", any("Drawer" in line and "HIDDEN" in line and "with 1 inside" in line for line in ask("tree", "Stage")["text"].splitlines()), True)
    expect("it can be asked for", "Spoons" in ask("tree", "Drawer")["text"], True)


def check_only_looks() -> None:
    """`expect` calls nothing that may change the game, however it is written."""
    ask("keep", "stage = $Stage")
    before = value("$Stage.bought"), value("$Stage.many.size()")
    for condition in ("($Stage).buy(1) == 1", "$.buy(1) == 1", "stage.buy(1) == 1", "[$Stage][0].buy(1) == 1", "$Buy.get_parent().buy(1) == 1", "$Stage.many.pop_back() == 1999",
                      "$Stage.many.slice(0, $Stage.buy(1)).size() == 1", "Input.action_press('ui_left') == null", "$Stage.buy.call(1) == 1", "randi() >= 0", '{"a": $Stage}["a"].buy(1) == 1',
                      "[$Stage] [0] . buy (1) == 1", "$Stage.many.map(stage.buy) == []", "Callable($Stage, 'buy').call(1) == 1", "print(1) == null"):
        refuses("`expect` only looks", "expect", condition)
    expect("nothing happened", (value("$Stage.bought"), value("$Stage.many.size()")), before)
    for condition in ("$Buy.get_parent().get_index() == stage.get_index()", "'buy(1)' != str($Stage.many[0])", "'$5' in 'costs $5'",
                      "(1 + 2) == 3 and not ($Stage.many.size() == 0)", "max(1, $Stage.many.slice(0, 2).size()) == 2", '{"a": $Stage}["a"].get_index() >= 0', "Vector2(3, 4).length() == 5.0"):
        expect(f"`expect {condition}`", ask("expect", condition).get("error"), None)
    says("a button whose words are Labels", "expect", '"40 watts" enabled')


def check_keys() -> None:
    ask("get", "$Stage.get_viewport().gui_release_focus()")
    answer = ask("type", "lost")
    expect("keys after a menu", any(part[1] == "Enter" for part in value("$Stage.presses")), False)
    expect("typing without focus", "no focus" in answer.get("text", "") + answer.get("error", ""), True)
    expect("a click beside all Controls", "on Name (LineEdit)" in ask("click", "100,220").get("text", ""), True)
    ask("type", "Ann B. 3")
    expect("typed text", value("$Name.text"), "Ann B. 3")
    ask("set", "Name.editable = false")
    refuses("Name did not change: it is not editable", "type", "x")
    ask("get", "$Name.release_focus()")
    ask("key", "Ctrl+K", frames=4)
    pressed = value("$Stage.presses.slice(-2)")
    expect("what a key changed", ask("key", "K").get("changed"), ['Key says "K", and said "Ctrl+K"'])
    expect("a key", [part[1:] for part in pressed], [["Ctrl+K", True, True], ["Ctrl+K", True, False]])
    expect("how long it is held", pressed[1][0] - pressed[0][0], 4)
    refuses('Godot has no key "Hop"', "key", "Hop")
    refuses("Did you mean PageUp", "key", "PageUpp")
    for sign, known in (("-", "Minus"), ("Ctrl+-", "Ctrl+Minus"), ("Ctrl++", "Ctrl+Plus")):
        ask("key", sign)
        expect(f"the key {sign}", value("$Stage.presses[-1]")[1], known)
    refuses('has no action "hop"', "action", "hop")
    ask("action", "ui_accept", frames=2)
    expect("an action afterwards", value("Input.is_action_pressed('ui_accept')"), False)


def check_looking() -> None:
    expect("numbers, a place and nothing", value("$Stage.odd"), {"place": {"x": 1, "y": 2}, "color": {"r": 1, "g": 0, "b": 0, "a": 1},
        "none": None, "nan": "nan", "box": {"position": {"x": 1, "y": 2}, "size": {"x": 3, "y": 4}}, "bytes": [1, 2]})
    expect("a long list", len(value("$Stage.many")), 1000)
    expect("a freed object", value("$Stage.gone"), {"freed": True})
    expect("a node", value("$Left/More.get_parent()"), {"node": "Left", "class": "VBoxContainer"})
    expect("scene root shorthand `$.field`", value("$.total"), value("$Stage.total"))
    expect("scene root nested shorthand `$.odd.place.x`", value("$.odd.place.x"), 1)
    expect("scene root shorthand in `expect`", ask("expect", "$.total == $Stage.total").get("error"), None)
    expect("scene root shorthand in `wait`", ask("wait", "$.total == $Stage.total", frames=2).get("error"), None)
    refuses("Stage has no `missing`", "get", "$.missing")
    prev_total = value("$.total")
    ask("set", "$.total = 42")
    expect("scene root shorthand in `set`", value("$.total"), 42)
    ask("set", f"$.total = {prev_total}")
    expect("a name with a dot and no $", value("Buy.text"), "Buy one")
    expect("a list of places", value("[$Buy.position.x, $Paint.position.x]"), [10, 120])
    expect("a sum without a $ in front", value("1 + $Buy.position.x"), 11)
    expect("siblings after the twelfth", "All of them: `tree Scroll/Rows`" in ask("tree", "Scroll")["text"], True)
    expect("all siblings", "Row 19" in ask("tree", "Scroll/Rows")["text"], True)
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
    expect("a command without the session token", "unauthorized" in send(b'{"words":["status"]}\n').get("error", ""), True)
    big = connect()
    rejected = False
    try:
        big.sendall(b"x" * (2 * 1024 * 1024 + 64))
        rejected = "maximum size" in answer_on(big).get("error", "")
    except (BrokenPipeError, ConnectionResetError):
        # Closing a socket with unread excess bytes triggers TCP RST on Linux — server rejected it without OOM.
        big.close()
        rejected = True
    expect("an oversized unauthenticated request is rejected", rejected, True)
    expect("server stays healthy after oversized request", "frame" in ask("status"), True)
    tok = endpoint().get("token", "")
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
    line.sendall(json.dumps({"words": ["get", "$Stage.big_text()"], "token": tok}).encode() + b"\n")
    line.close()
    line = connect()
    line.sendall(json.dumps({"words": ["step", "5"], "token": tok}).encode() + b"\n")
    line.close()
    expect("a command after one whose sender left", "frame" in ask("status"), True)
    # Two at once are answered in turn, each with its own answer.
    first, second = connect(), connect()
    first.sendall(json.dumps({"words": ["step", "5"], "token": tok}).encode() + b"\n")
    second.sendall(json.dumps({"words": ["get", "$Total.text"], "token": tok}).encode() + b"\n")
    ends = answer_on(first)["frame"], answer_on(second)
    expect("the second of two at once", (ends[1].get("frame"), "value" in ends[1]), (ends[0], True))
    # A command in two pieces, as a busy machine may deliver it.
    line = connect()
    payload = json.dumps({"words": ["get", "$Buy.text"], "token": tok}).encode() + b"\n"
    line.sendall(payload[:15])
    time.sleep(0.5)
    line.sendall(payload[15:])
    expect("a command in two pieces", answer_on(line).get("value"), "Buy one")


def check_dvr_overlay() -> None:
    """Verifies `play_dvr.gd` callout overlay, state/diff/trace safety on non-Blood scenes, and path validation."""
    shown = ask("say", '"Point here" --at 60,40 --arrow 60,40,200,150')
    expect("`say` activates overlay", (shown.get("error"), shown["value"]["active"], shown["value"]["message"]), (None, True, "Point here"))
    expect("overlay does not leak into `look`", any("Point here" in line for line in ask("look")["value"]), False)
    cleared = ask("say", "--clear")
    expect("`say --clear` removes overlay", (cleared.get("error"), cleared["value"]["active"]), (None, False))
    refuses("has no option `--pos`", "say", "--pos 10,20 hi")
    refuses("no snapshot named `--5`", "diff", "--since --5")
    refuses("no snapshot named `-+5`", "diff", "--since -+5")
    refuses("write it as: state Node.field", "state", "Stage..")
    for bad_name in ("../escape", "CON", "nul.txt", "lpt1", "foo.", ".hidden", "a..b"):
        refuses("take name", "record", bad_name)
    refuses("no recording is active", "record-stop")
    expect("`state` on non-Blood scene returns empty dict", ask("state")["value"], {})
    expect("`diff` on non-Blood scene returns no changes", ask("diff")["value"]["changes"], [])
    expect("`trace` on non-Blood scene returns empty entries", ask("trace")["value"]["entries"], [])


def check_end() -> None:
    broken = ask("drag", "Shaky Canvas/Apart right shift")
    expect("a drag whose viewport went away breaks off", len(broken["errors"]) > 0 and "text" not in broken, True)
    ask("drag", "630,600 Pad middle")
    expect("nothing is held after it", (value("$Stage.done[-1]"), value("Input.is_key_pressed(4194325)")), ([4, False, False], False))
    says("a new scene", "press", "Again", text="pressed Again", changed=["the scene is Stage now, and was Stage"])
    expect("a clock is known after that too", ask("press", "Nothing").get("changed"), [])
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
    settings = GAME / "godot/project.godot"
    own_settings = settings.read_text()
    # The stage is laid out for this size. Dialogs in windows of their own would be in no picture.
    settings.write_text(own_settings + "\n[display]\n\nwindow/size/viewport_width=1152\nwindow/size/viewport_height=648\nwindow/subwindows/embed_subwindows=false\n")
    try:
        start(*([] if HAS_SCREEN else ["--headless"]))
        frames = value("$Stage.drawn"), ask("step", "4"), value("$Stage.drawn")
        expect("frames drawn for a game that waits for them", frames[2] - frames[0], 4)
        for part in (check_time, check_shows_what_changed, lambda: check_pictures(str(picture)), check_buttons, check_what_a_click_did, check_menus_and_scrolling, check_choices, check_meanwhile, check_dragging, check_drawn_buttons, check_mouse_buttons, check_what_it_did_not_do, check_things, check_hold, check_large_world, check_crates, check_seeing, check_only_looks, check_keys, check_looking,
                     check_errors, check_bad_company, check_dvr_overlay, check_end):
            part()
    finally:
        play("stop")
        settings.write_text(own_settings)
        picture.unlink(missing_ok=True)
        for name in FILES + ["stage.gd.uid"]:
            (GAME / "godot" / name).unlink(missing_ok=True)
    if failures:
        print("\n".join(failures))
        return 1
    if not HAS_SCREEN:
        print("Skipped: pictures of the game, because Xvfb is missing")
    print("ok: the game answers `gdblood play`")
    return 0


if __name__ == "__main__":
    sys.exit(main())
