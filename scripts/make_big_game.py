#!/usr/bin/env python3
"""Fills a game made by `gdblood new` with as much code as a large game has.

    make_big_game.py GAME_FOLDER [--units 500] [--screens 300] [--unit-packages 4] [--acts 6]
                     [--marks 0] [--methods 300] [--leagues 10]

The classes are in several packages and share the names of their fields, as those of a real game do. The state of
one class is structs in structs in structs. Marks are classes with nothing in them, which count and cost little.
`godot/check_big_game.gd` then asks every class for its answers.
"""

from __future__ import annotations

import argparse
import pathlib
import sys

ROWS = 8  # in each screen


def numbers(prefix: str, count: int) -> str:
    return "".join(f"    pub {prefix}{i}: i64 = {i}\n" for i in range(count))


def model() -> str:
    return f"""namespace model

pub struct Contract {{
    pub title: str = ""
    priv score: i64 = 0
{numbers("clause", 10)}}}

pub struct Stats {{
{numbers("stat", 30)}}}

pub struct Item {{
    pub name: str = ""
    pub title: str = ""
    pub score: i64 = 0
    pub tags: Vec<str> = []
}}

pub enum Mood {{
    Calm
    Hurt {{ by: str, weeks: i64 }}
    Signed(Contract)
}}

pub struct Player {{
    pub name: str = ""
    pub title: str = ""
    pub score: i64 = 0
    pub items: Vec<Item> = []
    pub best: Option<Item> = .None
    pub mood: Mood = .Calm
    pub contract: Contract = Contract {{}}
    pub season: Stats = Stats {{}}
    pub career: Vec<Stats> = []
{numbers("skill", 20)}}}

pub struct Team {{
    pub name: str = ""
    pub score: i64 = 0
    pub roster: Vec<Player> = []
    pub injured: Vec<Player> = []
    pub captain: Option<Player> = .None
    pub legends: Map<str, Player> = Map.new()
}}

pub struct League {{
    pub name: str = ""
    pub teams: Vec<Team> = []
    pub old_teams: Map<i64, Team> = Map.new()
    pub free_agents: Vec<Player> = []
}}

pub fn League.sample(number: i64) -> League {{
    let player = Player {{ name: "Kim $number", mood: .Hurt {{ by: "Lee", weeks: number }}, contract: Contract {{ score: number }} }}
    player.items.push(Item {{ name: "gloves", score: number }})
    let team = Team {{ name: "Team $number", captain: .Some(player.clone()) }}
    team.roster.push(player)
    let league = League {{ name: "League $number" }}
    league.teams.push(team)
    league
}}

pub fn League.points(league: League) -> i64 {{
    let points: i64 = 0
    for team in league.teams {{ for player in team.roster {{
        points += player.contract.score
        for item in player.items {{ points += item.score }}
    }} }}
    points
}}
"""


def world(package: str, leagues: int) -> str:
    fields = "".join(f"    pub league{i}: model.League = model.League {{}}\n" for i in range(leagues))
    fill = "".join(f"        s.league{i} = model.League.sample({i + 1})\n" for i in range(leagues))
    points = " + ".join(f"world.league{i}.points()" for i in range(leagues))
    return f"""namespace {package}

@derive(gdblood.Class)
pub struct World.State {{
    pub node: gdblood.Node
    pub name: str = ""
    pub score: i64 = 0
{fields}}}

/// @method
pub fn World.fill(me: World) needs {{ gdblood.Godot }} {{
    me.edit() {{ mut s =>
{fill}    }}
    me.set_name("filled")
}}

/// @method
pub fn World.points(me: World) -> i64 needs {{ gdblood.Godot }} {{ me.read() {{ s => count_points(s) }} }}

/// The same in what a reload of the extension saves.
/// @method
pub fn World.saved_points(me: World) -> i64 needs {{ gdblood.Godot }} {{
    me.read() {{ s =>
        let entries: Vec<gdblood.DictionaryEntry> = []
        gdblood.ClassState.save<World.State>(s, mut entries, "")
        find_points(.Dictionary(entries))
    }}
}}

fn count_points(world: World.State) -> i64 {{ {points} }}

fn find_points(saved: gdblood.Variant) -> i64 {{
    let points: i64 = 0
    match saved {{
        .Array(items) => {{ for item in items {{ points += find_points(item) }} }}
        .Dictionary(entries) => {{
            for entry in entries {{
                points += find_points(entry.value)
                if entry.key is .String(name) && name == "score" && entry.value is .Int(score) {{ points += score }}
            }}
        }}
        _ => {{}}
    }}
    points
}}
"""


def toolbox(package: str, methods: int) -> str:
    text = f"""namespace {package}

@derive(gdblood.Class)
pub struct Toolbox.State {{
    pub node: gdblood.Node
    pub score: i64 = 0
}}
"""
    for i in range(methods):
        text += f"""
/// @method
pub fn Toolbox.tool{i}(me: Toolbox) -> i64 needs {{ gdblood.Godot }} {{ me.score() + {i} }}
"""
    return text


def unit(namespace: str, i: int, acts: int) -> str:
    name = f"Unit{i}"
    text = f"""namespace {namespace}

@derive(gdblood.Signal)
pub struct {name}.Scored {{
    pub score: i64 = 0
    pub by: str = ""
}}

@derive(gdblood.Class)
pub struct {name}.State {{
    pub node: gdblood.Node2D
    @gdblood.Class(export: true, range: "0,100,1") pub health: i64 = 100
    @gdblood.Class(export: true) pub speed: f64 = {i % 90}.5
    pub name: str = "unit {i}"
    pub title: str = ""
    pub items: Vec<str> = []
    pub score: i64 = 0
    pub label: gdblood.Label = gdblood.Label.none()
    pub season: model.Stats = model.Stats {{}}
    pub carried: Vec<model.Item> = []
    pub trait{i % 40}: i64 = {i}
}}

pub fn {name}._ready(me: {name}) needs {{ gdblood.Godot }} {{
    let label = gdblood.Label.new()
    label.set_text("${{me.name()}} ${{me.title()}}")
    me.set_label(label)
    me.node().add_child(label)
}}

pub fn {name}._process(me: {name}, delta: f64) needs {{ gdblood.Godot }} {{
    let node = me.node()
    let at = node.get_position()
    node.set_position(gdblood.Vector2 {{ x: at.x + (me.speed() * delta).to_f32(), y: at.y }})
}}

/// @method
pub fn {name}.number(me: {name}) -> i64 needs {{ gdblood.Godot }} {{ me.trait{i % 40}() }}
"""
    for k in range(acts):
        text += f"""
/// @method
pub fn {name}.act{k}(me: {name}, amount: i64) -> i64 needs {{ gdblood.Godot }} {{
    let total = me.season_copy().stat{k}
    for j in 0..amount {{ if j % {k + 2} == {i % 2} {{ total += j }} }}
    me.push_items("act {k}")
    me.edit() {{ mut s => s.season.stat{k} += total; s.carried.push(model.Item {{ name: "$total" }}) }}
    me.add_score(total)
    if me.score() > {1000 + i} {{ me.emit({name}.Scored {{ score: me.score(), by: me.name() }}) }}
    me.score()
}}
"""
    return text


def mark(namespace: str, i: int) -> str:
    return f"""namespace {namespace}

@derive(gdblood.Class)
pub struct Mark{i}.State {{
    pub node: gdblood.Node
}}

/// @method
pub fn Mark{i}.number(_me: Mark{i}) -> i64 {{ {i} }}
"""


def screen(namespace: str, i: int, unit_name: str) -> str:
    name = f"Screen{i}"
    fields = "".join(
        f"    pub label{k}: gdblood.Label = gdblood.Label.none()\n    pub button{k}: gdblood.Button = gdblood.Button.none()\n"
        for k in range(ROWS)
    )
    rows = "".join(f"    {name}.build_row{k}(me)\n" for k in range(ROWS))
    text = f"""namespace {namespace}

@derive(gdblood.Class)
pub struct {name}.State {{
    pub node: gdblood.VBoxContainer
    pub name: str = "screen {i}"
    pub title: str = ""
    pub items: Vec<str> = []
    pub score: i64 = 0
    pub unit: {unit_name} = {unit_name}.none()
{fields}}}

pub fn {name}._ready(me: {name}) needs {{ gdblood.Godot }} {{
    let unit = {unit_name}.new()
    unit.set_title("of ${{me.name()}}")
    me.set_unit(unit)
    me.node().add_child(unit.node())
    me.set_title(unit.title())
{rows}}}

/// @method
pub fn {name}.heading(me: {name}) -> str needs {{ gdblood.Godot }} {{ "${{me.title()}} ${{me.score()}} ${{me.items_len()}}" }}
"""
    for k in range(ROWS):
        text += f"""
pub fn {name}.build_row{k}(me: {name}) needs {{ gdblood.Godot }} {{
    let row = gdblood.HBoxContainer.new()
    row.add_theme_constant_override("separation", {k + i % 9})
    let label = gdblood.Label.new()
    label.set_text("Row {k} of ${{me.name()}}")
    let button = gdblood.Button.new()
    button.set_name("Press{k}")
    button.on_pressed(me, {name}.PRESSED{k})
    row.add_child(label)
    row.add_child(button)
    me.node().add_child(row)
    me.set_label{k}(label)
    me.set_button{k}(button)
}}

/// @handler
pub fn {name}.pressed{k}(me: {name}) needs {{ gdblood.Godot }} {{
    me.add_score({k + 1})
    me.push_items("row {k}")
    me.label{k}().set_text("Pressed for ${{me.score()}}")
}}
"""
    return text


def check(units: int, acts: int, marks: int, screens: int, methods: int, leagues: int) -> str:
    return f"""extends SceneTree

var _failures := 0

func _expect(is_right: bool, what: String) -> void:
	if not is_right:
		_failures += 1
		printerr("GDBLOOD_BIG_GAME: wrong: ", what)

func _init() -> void:
	for i in {units}:
		var unit: Node = ClassDB.instantiate("Unit%d" % i)
		var total := 0
		for k in {acts}:
			for j in 9:
				if j % (k + 2) == i % 2:
					total += j
			var answer: int = unit.call("act%d" % k, 9)
			_expect(answer == total + k * (k + 1) / 2, "act%d of unit %d: %d" % [k, i, answer])
		_expect(unit.call("number") == i, "number of unit %d" % i)
		unit.free()
	for i in {marks}:
		var mark: Node = ClassDB.instantiate("Mark%d" % i)
		_expect(mark.call("number") == i, "number of mark %d" % i)
		mark.free()
	for i in {screens}:
		var screen: Node = ClassDB.instantiate("Screen%d" % i)
		root.add_child(screen)
		await process_frame if i == 0 else null
		for k in {ROWS}:
			screen.find_child("Press%d" % k, true, false).pressed.emit()
		var heading: String = screen.call("heading")
		_expect(heading == "of screen %d {ROWS * (ROWS + 1) // 2} {ROWS}" % i, "heading of screen %d: %s" % [i, heading])
		screen.free()
	var toolbox: Node = ClassDB.instantiate("Toolbox")
	for i in {methods}:
		_expect(toolbox.call("tool%d" % i) == i, "tool %d" % i)
	toolbox.free()
	var world: Node = ClassDB.instantiate("World")
	world.call("fill")
	_expect(world.call("points") == {leagues * (leagues + 1)}, "points of the world")
	# The captain of each team is saved too.
	_expect(world.call("saved_points") == {2 * leagues * (leagues + 1)}, "points in what a reload saves")
	world.free()
	if _failures == 0:
		print("GDBLOOD_BIG_GAME_OK: {units} units, {marks} marks, {screens} screens, {methods} methods")
	quit(0 if _failures == 0 else 1)
"""


def write_package(game: pathlib.Path, name: str, uses: list[str], files: dict[str, str], binding: str = 'name: "gdblood", allow_ffi: true') -> None:
    folder = game / name
    folder.mkdir(exist_ok=True)
    deps = "".join(f'        Dep {{ name: "{used}" }}\n' for used in uses)
    if not (folder / "package.blood").exists():
        (folder / "package.blood").write_text(
            f'Package {{\n    name: "{name}"\n    deps: [\n        Dep {{ {binding} }}\n{deps}    ]\n}}\n',
            encoding="utf-8",
        )
    for file_name, text in files.items():
        (folder / file_name).write_text(text, encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("game", type=pathlib.Path)
    parser.add_argument("--units", type=int, default=500)
    parser.add_argument("--screens", type=int, default=300)
    parser.add_argument("--unit-packages", type=int, default=4)
    parser.add_argument("--acts", type=int, default=6)
    parser.add_argument("--marks", type=int, default=0)
    parser.add_argument("--methods", type=int, default=300)
    parser.add_argument("--leagues", type=int, default=10)
    options = parser.parse_args()
    game: pathlib.Path = options.game
    own = next(path.parent for path in game.glob("*/package.blood") if "ffi: Ffi" in path.read_text(encoding="utf-8"))
    # What follows deletes the code of the game, so it has to be a new one or one of ours.
    note = game / ".big_game"
    if not note.exists() and ({file.name for file in own.glob("*.blood")} != {"main.blood", "package.blood"} or (game / "model").exists()):
        sys.exit(f"{game} is somebody's game. Give a folder that `gdblood new` has just made.")
    note.touch()
    for old in own.glob("*.blood"):
        if old.name != "package.blood":
            old.unlink()

    packages = [f"units{p}" for p in range(options.unit_packages)]
    # As the rules of a game should be: without the engine.
    write_package(game, "model", [], {"model.blood": model()}, 'name: "gdblood_state"')
    home = {i: packages[i % len(packages)] for i in range(options.units)}
    for package in packages:
        files = {f"unit{i}.blood": unit(package, i, options.acts) for i in home if home[i] == package}
        write_package(game, package, ["model"], files)
    marks = {f"mark{i}.blood": mark(own.name, i) for i in range(options.marks)}
    screens = {f"screen{i}.blood": screen("screens", i, f"{home[i % options.units]}.Unit{i % options.units}") for i in range(options.screens)}
    write_package(game, "screens", ["model", *packages], screens)
    write_package(game, own.name, [], {"world.blood": world(own.name, options.leagues), "toolbox.blood": toolbox(own.name, options.methods), **marks})

    added = ["model", *packages, "screens"]
    manifest = own / "package.blood"
    text = manifest.read_text(encoding="utf-8")
    if '"screens"' not in text:
        deps = "".join(f'        Dep {{ name: "{name}" }}\n' for name in added)
        manifest.write_text(text.replace("    deps: [\n", f"    deps: [\n{deps}", 1), encoding="utf-8")
        workspace = game / "workspace.blood"
        members = "".join(f'        "{name}"\n' for name in added)
        workspace.write_text(workspace.read_text(encoding="utf-8").replace(f'        "{own.name}"\n', f'{members}        "{own.name}"\n', 1), encoding="utf-8")
    # The first scene had a class of the new game that is gone now.
    (game / "godot/main.tscn").write_text('[gd_scene format=3]\n\n[node name="World" type="World"]\n', encoding="utf-8")
    (game / "godot/check_big_game.gd").write_text(check(options.units, options.acts, options.marks, options.screens, options.methods, options.leagues), encoding="utf-8")


if __name__ == "__main__":
    main()
