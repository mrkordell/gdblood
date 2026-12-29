#!/usr/bin/env python3
"""Asks `gdblood docs` for every name in Godot's description, and compiles the examples it shows, with those for every
habit from another language.

Then does what the guides tell a reader to do: their names, links, tests, and how to play.

Usage: check_docs_test.py GAME_FOLDER [all|page]

GAME_FOLDER is a game that `gdblood new` made and that has one package. Without `all`, only the examples about some
classes are compiled, picked so that each kind of example is among them. All of them take minutes.
With `page`, only the length of the game's AGENTS.md is checked, at once.
"""

import json
import os
import re
import shlex
import subprocess
import sys
from pathlib import Path

CLASSES = """Object Node Node2D CanvasItem Control BaseButton Button Label Range Tree TreeItem ItemList Timer Tween Input
InputEvent ResourceLoader PackedScene Image Texture2D TileMapLayer Area2D CharacterBody2D PhysicsServer2D RigidBody3D
AnimationMixer AudioStreamPlayer FileAccess HTTPRequest SceneTree Window GraphEdit RichTextLabel CodeEdit""".split()


# gdblood cannot build a game with 257 classes, or a class with 257 methods. Every override has a class of its own here,
# and some engine classes have a hundred overrides.
AT_ONCE = 100
MOST_CLASSES = 200


# How many names one command gets.
NAMES_AT_ONCE = 1500


# What the guides' code about a season and about a barrel takes for granted.
SEASON = """
pub struct Season { pub games: Vec<i64> = [3, 5] }
pub struct Score { pub points: i64 }
pub struct Table { pub scores: Vec<Score> = [] }
pub struct Teams { pub names: Vec<str> }
pub fn Score.none() -> Score { Score { points: 0 } }
fn play(game: i64) -> Score { Score { points: game } }
fn make_table(move results: Vec<Score>) -> Table { Table { scores: move results } }

@derive(gdblood.Class)
pub struct League.State {
    pub node: gdblood.Control
    pub season: Season = Season {}
    pub table: Table = Table {}
    pub run: gdblood.Run = gdblood.Run.none()
    pub teams: gdblood.Frozen<Teams> = gdblood.Frozen.none()
    pub paths: gdblood.GodotValue<Vec<Vec<gdblood.Vector2i>>> = gdblood.GodotValue.none()
    @gdblood.Class(node: "Bar") pub bar: gdblood.ProgressBar
}
"""


# An agent reads the page of a new game whole. What not every game needs belongs in a guide, a section of which is `gdblood docs`.
MOST_OF_THE_PAGE = 6000


BARREL = """
@derive(gdblood.Class)
pub struct Barrel.State {
    pub node: gdblood.Node2D
    pub strength: i64 = 2
}
pub fn Barrel.State._process(mut s: Barrel.State, delta: f64) { if delta > 1.0 { s.strength += 1 } }
fn show_damage(node: gdblood.Node2D, whole: f32) needs { gdblood.Godot } { node.set_modulate(gdblood.Color.rgb(1.0, whole, whole)) }
"""


def names_of(api: dict) -> list[str]:
    """Every name in what `godot --dump-extension-api` writes."""
    names = [found["name"] for kind in ("global_enums", "utility_functions", "singletons") for found in api[kind]]
    names += [value["name"] for found in api["global_enums"] for value in found["values"]]
    for owner in api["classes"] + api["builtin_classes"]:
        names.append(owner["name"])
        for kind in ("methods", "signals", "properties", "members", "constants", "enums"):
            names += [f"{owner['name']}.{found['name']}" for found in owner.get(kind, [])]
        names += [f"{owner['name']}.{value['name']}" for found in owner.get("enums", []) for value in found["values"]]
    return names


def play_the_small_game(game: Path, package: Path, guide: str, run) -> str:
    """Puts the files of SMALL_GAME.md into the game, checks it, and plays as the page says. Returns what goes wrong, or nothing."""
    files = re.findall(r"`((?:my_game|godot)/[^`]+)`[^`]*\n\n```\w*\n(.*?)```", guide, re.S)
    if len(files) != 3:
        return f"SMALL_GAME.md names {len(files)} files with their text, and not three"
    written = {game / name.replace("my_game", package.name): text.replace("my_game", package.name) for name, text in files}
    before = {path: path.read_text() if path.exists() else None for path in written}
    line = re.search(r"^gdblood/gdblood (play start .*)$", guide, re.M)[1]
    try:
        for path, text in written.items():
            path.write_text(text)
        for words in (["check"], shlex.split(line)):
            said = run(*words)
            if said.returncode != 0:
                return f"the small game fails in `{shlex.join(words)}`:\n{said.stdout[-4000:]}\n{said.stderr[-2000:]}"
    finally:
        run("play", "stop")
        for path, text in before.items():
            path.unlink() if text is None else path.write_text(text)
    return ""


def fault_of_page(page: str) -> str:
    """Returns that the page is too long, or nothing."""
    if len(page) <= MOST_OF_THE_PAGE:
        return ""
    return f"starter/AGENTS.md has {len(page)} characters in a game, and more than {MOST_OF_THE_PAGE} are too many to read before the first line of it: say it in the guides"


def follow_the_guides(game: Path, package: Path, guides: dict[str, str], run) -> str:
    """Returns what a reader would stumble over, or nothing."""
    start = guides["GETTING_STARTED.md"]
    page = (game / "AGENTS.md").read_text()
    if fault := fault_of_page(page):
        return fault
    # Not `gdblood.Tree.on_*`, which is for `blood map`.
    names = {name for text in [page, *guides.values()] for name in re.findall(r"\bgdblood\.(?:[A-Z]\w*(?:\.\w+)*\b(?!\*)|[a-z]\w*(?=\())", text)}
    denied = [answer["name"] for answer in map(json.loads, run("docs", "--json", *sorted(names)).stdout.splitlines()) if "error" in answer]
    if len(names) < 50 or denied:
        said = [f"{file}:{number}: error: `gdblood docs` does not know `{name}`" for name in denied for file, text in {"starter/AGENTS.md": page, **guides}.items()
                for number, line in enumerate(text.split("\n"), 1) if name in line]
        return "\n".join([*said, f"`gdblood docs` denies names from the guides: {denied}, of {len(names)}"])
    for name, text in guides.items():
        for link in re.findall(r"\]\((\.\./[^)#]+)", text):
            if not (game / "gdblood/docs" / link).exists():
                return f"{name} links to {link}, which a game does not have"

    def block(part: str) -> str:
        return next(found for found in re.findall(r"```blood\n(.*?)```", start, re.S) if part in found)

    call = re.search(r"`(provide \{[^`]*play_season\(season\) \})`", start)
    if not call:
        return "the guide does not say how to test a job"
    season = f'{SEASON}\n{block("fn play_season(")}\n{block("fn find_paths(")}\n{block("fn League.play_pressed(")}\n{block("fn tell_game(")}\ntest "a season" {{\n    let season = Season {{}}\n    let table = {call[1]}\n    assert table.scores.len() == 2\n}}\n'
    pages = re.findall(r"```blood\n(.*?)```", page, re.S)
    examples = {"season": f"namespace {package.name}\n{season}", "barrel": f"namespace {package.name}\n{BARREL}\n{block('fn Barrel.State.hit(')}\n{block('pub struct Loot')}"}
    city = re.search(r"`(assert pass_days\([^`]*)`", start)
    if not city:
        return "the guide does not say how to test a change of a large state"
    examples["city"] = f'namespace {package.name}\n{block("pub struct CityDesk.State")}\ntest "days pass" {{ {city[1]} }}\n'
    examples |= {f"page{index}": text for index, text in enumerate(pages)}
    before = json.loads(run("check", "--json", "--quick").stdout)
    try:
        for name, text in examples.items():
            (package / f"guide_{name}.blood").write_text(text)
        said = run("check", "--json", "--quick")
    finally:
        for name in examples:
            (package / f"guide_{name}.blood").unlink(missing_ok=True)
    answer = json.loads(said.stdout)
    wanted = before["tests_passed"] + sum(len(re.findall(r'^test "', text, re.M)) for text in examples.values())
    if not answer["ok"] or answer["tests_passed"] != wanted:
        return f"`gdblood check` refuses the guides' own code, or runs other tests than their {wanted}:\n{said.stdout[-4000:]}"
    # The first line of the section about playing is for the starter.
    line = re.search(r"^gdblood/gdblood (play start .*)$", start, re.M)[1]
    try:
        played = run(*shlex.split(line))
    finally:
        run("play", "stop")
    if played.returncode != 0:
        return f"`{line}` fails in a new game:\n{played.stdout}\n{played.stderr}"
    return play_the_small_game(game, package, guides["SMALL_GAME.md"], run)


def main() -> int:
    game = Path(sys.argv[1]).resolve()
    if sys.argv[2:] == ["page"]:
        sys.exit(fault_of_page((game / "AGENTS.md").read_text()) or 0)
    package = next(path.parent for path in game.glob("*/main.blood"))
    command = game / "gdblood/gdblood"

    def run(*words: str) -> subprocess.CompletedProcess:
        # Nobody needs a Godot to look something up, and starting one takes long on a busy machine.
        environment = {**os.environ, "GODOT": "/bin/false"} if words[0] == "docs" else None
        return subprocess.run([command, *words], cwd=game, env=environment, capture_output=True, text=True, timeout=3600)

    # A shown example has to be the one that is compiled here.
    shown = run("docs", "Button.pressed").stdout
    if "button.on_pressed(me, Game.BUTTON_PRESSED)" not in shown or "Emitted when the button" not in shown:
        sys.exit(f"`gdblood docs Button.pressed` lacks its example or Godot's description:\n{shown}")
    if run("docs", "Button.pressd").returncode != 1:
        sys.exit("`gdblood docs` knows a name that does not exist")
    played = run("docs", "play").stdout
    if not played.startswith("Usage: gdblood play start") or "AudioStreamPlayer" not in played:
        sys.exit(f"`gdblood docs play` does not say how to use the command first, and then what else is called so:\n{played}")
    if "gdblood watch [GAME]" not in run("docs", "watch").stdout:
        sys.exit("`gdblood docs watch` does not know the command")
    if "BaseButton.pressed\n" not in run("docs", "--find", "pressed").stdout:
        sys.exit("`gdblood docs --find` does not find a signal")
    if "fails { std.json.Bad }" not in run("docs", "std.json.decode").stdout or "keep" not in run("docs", "Vec.retain").stdout:
        sys.exit("`gdblood docs` does not know Blood's standard library")
    for name in ("FileAccess.READ", "FILE_ACCESS_READ", "FileAccess.ModeFlags.READ"):
        if "gdblood.FileAccess.ModeFlags.READ = 1" not in run("docs", name).stdout:
            sys.exit(f"`gdblood docs {name}` does not know the constant")
    # Whoever hears that a name does not exist believes it, so none of Godot's may be denied.
    for dump in sorted((Path(__file__).resolve().parents[1] / "third_party/godot").glob("*-stable/extension_api.json")):
        names = names_of(json.loads(dump.read_text()))
        for start in range(0, len(names), NAMES_AT_ONCE):
            answers = [json.loads(line) for line in run("docs", "--json", *names[start:start + NAMES_AT_ONCE]).stdout.splitlines()]
            denied = [answer["name"] for answer in answers if "error" in answer]
            if denied or len(answers) != len(names[start:start + NAMES_AT_ONCE]):
                sys.exit(f"`gdblood docs` denies names of Godot {dump.parent.name}: {denied[:40]}")
        print(f"{len(names)} names of Godot {dump.parent.name} are known", flush=True)
    for name, part in {"AcceptDialog.dialog_text": "set_text(text: str)", "Control.offset_left": "`gdblood.Side.LEFT`", "Vector2.x": "f32",
                       "Engine.max_fps": "Engine.set_max_fps(max_fps: i64)\nEngine.get_max_fps() -> i64\nEngine.add_max_fps(step: i64)", "Engine.add_max_fps": "Engine.add_max_fps(step: i64)",
                       "KEY_MASK_SHIFT": "33554432", "Color.WHITE": "gdblood.Color.WHITE", "Side": "gdblood.Side.TOP = 1", "Control.set_h_size_flags": "flags: .SHRINK_BEGIN, .FILL",
                       "tuning": '`tuning = ExtResource("1")`'}.items():
        said = run("docs", name).stdout
        if part not in said:
            sys.exit(f"`gdblood docs {name}` does not say `{part}`:\n{said}")
    # A game has the guides, and an agent reads them by section. Each link in them is a name that `docs` answers.
    guides = {path.name: path.read_text() for path in (game / "gdblood/docs").glob("*.md")}
    links = {link for text in guides.values() for link in re.findall(r"\]\(((?:[A-Z_]+\.md)?#[^)]+|[A-Z_]+\.md)\)", text)}
    links = {link for link in links if not link.startswith("ARCHITECTURE.md")}
    if len(links) < 5 or run("docs", *links).returncode != 0:
        sys.exit(f"`gdblood docs` does not answer the guides' links {sorted(links)}:\n{run('docs', *links).stdout[-2000:]}")
    listed = run("docs", "guides").stdout
    if "building-a-list" not in listed or "queue_free" not in run("docs", "building-a-list").stdout:
        sys.exit(f"`gdblood docs building-a-list` does not show the section:\n{listed}")
    # The author's own classes are answered too, from the code as it is now.
    own = run("docs", "Main").stdout
    if "Main extends " not in own or f"{package.name}/main.blood:" not in own:
        sys.exit(f"`gdblood docs Main` does not describe the game's class:\n{own}")
    if "from gdblood: " not in own or "body: |mut Main.State| -> R" not in run("docs", "Main.edit_in_place").stdout or run("docs", "Main.set_clicks", "start_job").returncode != 0:
        sys.exit(f"`gdblood docs` does not know what gdblood adds to a class:\n{own}")
    if "me.after(" not in run("docs", "await").stdout or "gdblood.Handler<Main" not in run("docs", "Main.CLICKED").stdout:
        sys.exit("`gdblood docs` does not know `me.after`, or the constant of a handler")
    # Whoever meets a name that is in no file asks where it comes from.
    signals = package / "asked_signals.blood"
    signals.write_text(f"namespace {package.name}\n\n@derive(gdblood.Signal)\npub struct Main.CountGrown {{ pub count: i64 }}\n")
    main_lines = (package / "main.blood").read_text().split("\n")
    places = {"Main.CLICKED": "pub fn Main.State.clicked(", "CLICKED": "pub fn Main.State.clicked(", "Main.set_clicks": "pub clicks:", "add_clicks": "pub clicks:"}
    wanted = {name: f"{package.name}/main.blood:{next(i for i, line in enumerate(main_lines, 1) if text in line)}" for name, text in places.items()}
    wanted |= {name: f"{package.name}/asked_signals.blood:4" for name in ("Main.CountGrown", "count_grown")}
    for name, place in wanted.items():
        if not (said := run("docs", name).stdout).endswith(f"\n{place}\n"):
            sys.exit(f"`gdblood docs {name}` does not say that it comes from {place}:\n{said}")
    signals.unlink()
    if failure := follow_the_guides(game, package, guides, run):
        sys.exit(failure)
    classes = CLASSES
    if sys.argv[2:] == ["all"]:
        overrides = (game / "gdblood/pkg/gdblood/generated/overrides.tsv").read_text()
        classes = [line.split("\t")[1] for line in overrides.splitlines() if line.startswith("class\t")]
    count = 0
    file = package / "examples.blood"
    groups = [classes[start:start + AT_ONCE] for start in range(0, len(classes), AT_ONCE)]
    while groups:
        some = groups.pop()
        made = run("docs", "--examples", *some)
        if made.returncode != 0:
            sys.exit(f"`gdblood docs --examples` failed: {made.stderr}")
        if made.stdout.count("@derive(gdblood.Class)") > MOST_CLASSES and len(some) > 1:
            groups += [some[:len(some) // 2], some[len(some) // 2:]]
            continue
        file.write_text(f"namespace {package.name}\n\n{made.stdout}")
        try:
            checked = run("test")
        finally:
            file.unlink()
        if checked.returncode != 0:
            sys.exit(f"some examples do not compile:\n{checked.stdout[-6000:]}\n{checked.stderr[-3000:]}")
        print(f"{len(some)} classes checked, {len(groups)} groups left", flush=True)
        count += made.stdout.count("pub fn example_") + len(re.findall(r"^pub fn \w+\._", made.stdout, re.M))
    if count < 10 * len(classes):
        sys.exit(f"only {count} examples were made")
    print(f"ok: {count} examples of `gdblood docs` compile")
    return 0


if __name__ == "__main__":
    sys.exit(main())
