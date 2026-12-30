"""The code in the guides, each block as a file of a game, so that `gdblood check` can compile what a reader copies.

A block that is not a whole file takes something for granted: classes, structs and variables that the text around it speaks of.
SETTINGS has that for each such block. A block of steps, which stand in a function, also has the head of one there.
"""

import re

CODE = re.compile(r"^( *)```(\w+)\n(.*?)^ *```$", re.S | re.M)
# Of `package.blood` and `workspace.blood`.
MANIFEST = re.compile(r"\s*(Package|Workspace|Dep|deps:)")
CLASS = re.compile(r"^@derive\(gdblood\.Class\)\n(?:///.*\n|@.*\n)*pub struct (\w+)\.State", re.M)

BARREL = """
@derive(gdblood.Class)
pub struct Barrel.State { pub node: gdblood.Node2D, pub strength: i64 = 2 }
"""

MAIN = """
@derive(gdblood.Class)
pub struct Main.State { pub node: gdblood.Control, pub clicks: i64 = 0, @gdblood.Class(node: "Label") pub label: gdblood.Label }
fn click_text(clicks: i64) -> str { "$clicks" }
"""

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

DOOR = """
@derive(gdblood.Class)
pub struct Door.State { pub node: gdblood.Node2D, @gdblood.Class(node: "Player") pub player: gdblood.AnimationPlayer }
"""

ROSTER = """
pub struct Player { pub name: str, pub number: i64 }

@derive(gdblood.Class)
pub struct Roster.State { pub node: gdblood.VBoxContainer, pub players: Vec<Player> = [] }
"""

WALK = """
@derive(std.Json)
pub struct Walk { pub times: Vec<f64> = [] }
pub fn Walk.person_at(_walk: Walk, index: u64) -> u64 { index / 4 }
"""

STEPS = "fn example({}) needs {{ gdblood.Godot }} {{"

# Some text of the block: what it needs before it, and the head of the function it stands in.
SETTINGS = {
    "pub struct Shop.State": ("""
@derive(Copy, Eq)
pub struct Stock { pub coins: i64 = 0 }
pub fn Stock.sell(mut stock: Stock, item: i64) { stock.coins += item }
""", ""),
    "pub fn Main._ready(me: Main) needs { gdblood.Godot } { .. }": (MAIN, ""),
    "pub const Main.MOST": (MAIN, ""),
    "pub struct Main.Counted": (MAIN, ""),
    "pub fn Main.State.reset": (MAIN + "@derive(gdblood.Signal)\npub struct Main.Counted { pub count: i64 }\n", ""),
    "let angle = gdblood.deg_to_rad": ("", STEPS.format("from: gdblood.Vector2, to: gdblood.Vector2")),
    "let roof = blocks.contains": ("", STEPS.format("blocks: Set<gdblood.Vector3i>, mut free: Set<gdblood.Vector3i>, tile: gdblood.Vector3i, corner: gdblood.Vector3i")),
    "pub const PRICES: Vec<Price>": ("""
pub struct Price { pub item: i64, pub coins: i64 }
pub fn Price.new(item: i64, coins: i64) -> Price { Price { item, coins } }
""", ""),
    "label.set_focus_mode(.NONE)": ("fn fire() {}\n", STEPS.format("label: gdblood.Label, event: gdblood.InputEventMouseButton")),
    # Stands for the package of that name, which the game would list.
    "pub fn make_waves(": ("""
pub struct my_game_rules {}
pub fn my_game_rules.height_at(angle: f64) -> f64 needs { gdblood_state.Libm } { gdblood_state.Libm.sin(angle) * 3.0 }
""", ""),
    "pub fn Walker._notification": ("@derive(gdblood.Class)\npub struct Walker.State { pub node: gdblood.Node2D, pub speed: f64 = 200.0 }\n", ""),
    "let best = me.read()": ("""
@derive(gdblood.Class)
pub struct Team.State { pub node: gdblood.Node, pub players: Vec<i64> = [], pub cuts: i64 = 0 }
pub fn Team.State.best_player(s: Team.State) -> i64 { s.players[0] }
pub fn Team.State.cut_player(mut s: Team.State, number: i64) { s.players.retain() { player => player != number } }
""", STEPS.format("me: Team, number: i64")),
    "pub fn Backpack._get_property_list": ("@derive(gdblood.Class)\npub struct Backpack.State { pub node: gdblood.Node, pub slots: i64 = 3 }\n", ""),
    "pub fn Roster.State.cut_named": (ROSTER, ""),
    "pub fn Roster.State.name_typed": (ROSTER, ""),
    "pub fn play_season(": (SEASON, ""),
    "pub fn League.play_pressed(": (SEASON + "/// @background\npub fn play_season(season: Season) -> Table { Table {} }\n", ""),
    "pub fn tell_game(": (SEASON, ""),
    "pub fn tell_length(": (SEASON + """
pub struct Rules { pub minutes: i64 }

@derive(gdblood.Class)
pub struct Office.State { pub node: gdblood.Node, pub rules: gdblood.Frozen<Rules> = gdblood.Frozen.none() }

/// @handler
pub fn League.game_told(_me: League, _result: gdblood.JobResult<str>) {}
""", ""),
    "me.after(1.5, Door.CLOSE)": (DOOR + "/// @handler\npub fn Door.close(me: Door) {}\n", STEPS.format("me: Door")),
    "pub fn Door.cycle": (DOOR, ""),
    "pub fn Roster.count(": (ROSTER, ""),
    "pub fn Board.pointed(": ("""
@derive(gdblood.Class)
pub struct Board.State { pub node: gdblood.Node2D }
fn Board.cell_at(_me: Board, at: gdblood.Vector2) -> Option<gdblood.Vector2i> { if at.x < 0.0 { .None } else { .Some(gdblood.Vector2i { x: 3, y: 1 }) } }
""", ""),
    "pub fn Shop.load_save(": ("""
@derive(gdblood.Class)
pub struct Shop.State { pub node: gdblood.Node, pub stock: i64 = 0 }
fn read_save(path: str) -> Option<i64> { if path.is_empty() { .None } else { .Some(1) } }
fn Shop.open(me: Shop, stock: i64) needs { gdblood.Godot } { me.set_stock(stock) }
""", ""),
    "pub fn walk(town: Town": (WALK + """
@derive(std.Json)
pub struct Town { pub homes: Vec<f64> = [] }
@derive(std.Json)
pub struct Tuning { pub gap: f64 = 1.0 }
pub struct NoTown {}
fn walk_home(town: Town, tuning: Tuning, at: Vec<f64>) -> Walk fails { NoTown } {
    if town.homes.is_empty() { fail NoTown {} }
    Walk { times: [tuning.gap * home for home in at] }
}
""", ""),
    "impl gdblood_state.CasePlaces for Walk": (WALK, ""),
    "pub struct Plan { pub add": ("""
@derive(Eq, gdblood_state.Difference)
pub struct House { pub width: i64 = 4 }
fn town() -> i64 { 2 }
fn plan_street(houses: i64) -> Plan { Plan { add: [House {} for i in 0..houses] } }
fn recorded() -> Plan { Plan { add: [House {}, House { width: 4 }] } }
""", ""),
    "pub struct Loot {": (BARREL, ""),
    "pub fn Barrel.count_gates(": (BARREL, ""),
    "pub fn find_paths(": (SEASON, ""),
    "pub enum Target": (BARREL + """
/// @method
pub fn Barrel.hit(me: Barrel, power: i64) needs { gdblood.Godot } { me.add_strength(-power) }

@derive(gdblood.Class)
pub struct Gate.State { pub node: gdblood.Node2D }

/// @method
pub fn Gate.hit(_me: Gate, _power: i64) {}
""", ""),
    "pub trait Hittable": (BARREL + "fn show_damage(node: gdblood.Node2D, whole: f32) needs { gdblood.Godot } { node.set_modulate(gdblood.Color.rgb(1.0, whole, whole)) }\n", ""),
    "priv const SAVE_FILE": ("""
@derive(std.Json)
pub struct Save { pub coins: i64 = 0 }

@derive(gdblood.Class)
pub struct Game.State { pub node: gdblood.Node, pub save: Save = Save {}, @gdblood.Class(node: "Notice") pub notice: gdblood.Label }
""", ""),
    "pub fn Hero.restore(": ("@derive(gdblood.Class)\npub struct Hero.State { pub node: gdblood.Node2D, pub name: str = \"\", pub hp: i64 = 10, pub spells: Vec<str> = [] }\n", ""),
    'let stock = shop.get_meta("stock")': ("", STEPS.format("shop: gdblood.Object")),
    "pub fn NameList.State.add_line": ("""
@derive(gdblood.Class)
pub struct NameList.State { pub node: gdblood.Node, pub names: Vec<str> = [], pub focused: Option<u64> = .None }
""", ""),
    "if s.focused == .Some(i)": ("@derive(gdblood.Class)\npub struct NameList.State { pub node: gdblood.Node, pub focused: Option<u64> = .None }\n",
        STEPS.format("s: NameList.State, i: u64, line: gdblood.LineEdit")),
    "pub fn Table.changed(": ("@derive(gdblood.Class)\npub struct Table.State { pub node: gdblood.Node, pub rows: Vec<str> = [] }\n", ""),
    "let (button, clicks) = me.edit()": ("""
@derive(gdblood.Class)
pub struct Counter.State { pub node: gdblood.Node, pub clicks: i64 = 0, @gdblood.Class(node: "Button") pub button: gdblood.Button }
""", STEPS.format("me: Counter")),
}


def files_of(guides: dict[str, str], package: str) -> list[tuple[str, str]]:
    """Where each block of code is, and the file that compiles it."""
    files, used = [], set()
    for name, text in guides.items():
        for found in CODE.finditer(text):
            indent, language, code = found.groups()
            if language != "blood" or MANIFEST.match(code):
                continue
            code = "\n".join(line.removeprefix(indent) for line in code.split("\n"))
            # `..` is what the reader writes there.
            code = re.sub(r"\{ \.\. \}$", "{}", re.sub(r"^ *\.\.$", "", code, flags=re.M), flags=re.M)
            code = re.sub(r"^namespace .*\n", "", code)
            settings = [part for part in SETTINGS if part.replace("{ .. }", "{}") in code]
            if len(settings) > 1:
                raise SystemExit(f"scripts/guide_examples.py has several settings for one block of {name}: {settings}")
            used.update(settings)
            before, head = SETTINGS[settings[0]] if settings else ("", "")
            whole = f"{before}\n{head}\n{code}\n}}\n" if head else f"{before}\n{code}"
            place = f"{name}:{text[:found.start()].count(chr(10)) + 1}"
            files.append((place, f"namespace {package}.guide_{len(files)}\n{whole}"))
    unused = SETTINGS.keys() - used
    if unused:
        raise SystemExit(f"scripts/guide_examples.py has settings for blocks that no guide has: {sorted(unused)}")
    return files


def batches_of(files: list[tuple[str, str]]) -> list[list[tuple[str, str]]]:
    """Several guides have a `Hero`, and a game can have one class of a name."""
    batches: list[tuple[set[str], list[tuple[str, str]]]] = []
    for file in files:
        classes = set(CLASS.findall(file[1]))
        batch = next((batch for batch in batches if not batch[0] & classes), None)
        if batch is None:
            batches.append(batch := (set(), []))
        batch[0].update(classes)
        batch[1].append(file)
    return [files for _, files in batches]
