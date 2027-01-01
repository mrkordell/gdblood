# My Game: how to work here

This page is enough to begin: copy its forms, and look names up. Read no guide first.
The game is Blood in `my_game/`, and its Godot project is `godot/`. Your game replaces `my_game/main.blood` and
`godot/main.tscn`.

| | |
|---|---|
| `gdblood/gdblood check --quick` | **After every change:** all it can find, with the cure, and tests. `blood test -k NAME` runs one test. |
| `gdblood/gdblood check` | **Before you are done.** Also opens every scene and runs the game |
| `gdblood/gdblood docs Button.pressed Vec.sort_by` | Signature and example of any name of Godot, Blood or this game. `docs Button` lists, `docs --find WORD` searches. `docs save`, `await`, `random`, `load`, `input` show whole answers, `docs small-game` a whole game to start from, `docs guides` the rest |
| `gdblood/gdblood play run tests/smoke.play` | Runs starter smoke test (`expect`, `audit --fail-on error`, `shot`). Interactive: `play start "press Click me"`, `play again`, `play stop` |
| `gdblood/gdblood game compare CMD cases.jsonl --stats` | Diffs `/// @command` rules vs `HEAD` across seeds (mean/median/std, `delta_in_sds`, `--top K` movers) |

`check` and `play` build it and start Godot. Don't edit `gdblood/` or `gdblood_generated/`. The engine's classes: `docs`, no search.

## A whole class

```blood
namespace my_game

@derive(gdblood.Class)
pub struct Harbour.State {
    pub node: gdblood.Node2D
    // Nodes of the scene; by path: `@gdblood.Class(node: "Box/Tug")`
    pub tug: gdblood.ColorRect
    pub rows: gdblood.VBoxContainer
    @gdblood.Class(export) pub speed: f64 = 300.0
    pub ships: Vec<Ship> = []
    pub sent: i64 = 0
}

@derive(std.Json, Eq)
pub struct Ship { pub id: i64, pub crates: i64 = 0 }

pub fn Harbour._ready(me: Harbour) needs { gdblood.Godot } {
    let timer = gdblood.Timer.new()
    timer.on_timeout(me, Harbour.SHIP_COMES)
    me.node().add_child(timer)
    timer.start(2.0)
}

pub fn Harbour._process(me: Harbour, delta: f64) needs { gdblood.Godot } {
    let way = gdblood.Input.get_axis("ui_left", "ui_right") * me.speed() * delta
    me.tug().add_position_x(way)
}

/// @handler
pub fn Harbour.State.ship_comes(mut s: Harbour.State) {
    s.ships.push(Ship { id: s.sent + s.ships.len().to_i64() })
}

/// @handler with id
pub fn Harbour.State.send(mut s: Harbour.State, id: i64) {
    s.ships.retain { ship => ship.id != id }
    s.sent += 1
}

pub fn Harbour.changed(me: Harbour, s: Harbour.State) needs { gdblood.Godot } {
    // For each ship: its key, how to make a row, what it shows.
    gdblood.show_rows(s.rows, s.ships, { ship => ship.id },
        { id => let row = gdblood.Button.new(); row.on_pressed(me, Harbour.SEND.with(id)); row },
        { row, ship => row.set_text("Ship ${ship.id}, ${ship.crates} crates") })
}

test "a ship is sent" {
    let s = Harbour.State.blank()
    s.ship_comes()
    s.send(0)
    assert s.ships.is_empty() && s.sent == 1
}
```

- **A rule, `mut s: Harbour.State`,** changes fields without Godot; also `Harbour.State._process(mut s, delta: f64)`.
  Separate package: `docs rules-in-a-package`. Tracing: `needs { gdblood_state.Trace }` + `Trace.record_with() { ... }`
  (`Trace.Off` zero-cost, `Trace.Buffer` in tests, `gdblood.GodotTrace` in Godot). Jobs: `docs heavy-work-on-other-threads`.
- **`changed`** shows them. It runs after `_ready` and each change. Don't call it.
  Show what a player types with `line.show_text(s.name)`: `set_text` moves the caret. One `show_rows` per container.
- **`me: Harbour` is the object,** for input, files and nodes: `me.speed()`, `me.set_speed(1.0)`, `me.add_sent(1)`,
  `me.edit { mut s => s.send(3) }`. Inside `edit` call no engine: return what it needs, call after.
- `/// @handler` is for signals, `/// @method` for GDScript, C# and scenes. `_ready`, `_input` need nothing.

## How Blood writes it

```blood
namespace my_game

// A note about a file. `///` stands only right above what it describes.
@derive(Copy, Eq, Show)
pub enum Cargo { Empty, Coal(i64) }

pub struct Crane { pub name: str, pub load: Cargo = .Empty, pub log: Vec<str> = [] }
pub struct Broken { pub why: str }

pub fn Crane.lift(mut c: Crane, tons: i64) -> i64 fails { Broken } {
    if tons > 9 { fail Broken { why: "$tons t on ${c.name}" } }
    c.load = .Coal(tons)
    c.log.push("$tons t")
    match c.load { .Coal(n) => n * 2, _ => 0 }
}

pub fn wreck(mut c: Crane) { c.load = .Empty }

/// You borrow `text` and `cranes`. To keep or return a part, clone it.
pub fn forms(text: str, mut cranes: Vec<Crane>) -> Option<str> {
    let names: Vec<str> = []  // An empty list needs its type
    for i in 0..cranes.len() { names.push(cranes[i].name.clone()) }
    for c in mut cranes { wreck(mut c) }  // `mut` for a function, none for a method
    if (cranes.any { c => c.load == .Empty }) || cranes[0].load == (Cargo.Coal(3)) { names.sort() }
    let number: Option<i64> = try std.num.parse_i64(text)  // `.None` if it fails
    let twice = cranes[0].lift(number ?? 1) catch { Broken { why } => 0 }
    let .Some(first) = names.get_cloned(0) else { return .None }
    if (number ?? 0) == twice { return .Some("$twice") }
    let order = if first == text { Ordering.Equal } else { first.cmp(text) }
    if order is .Less { .Some(text[0..1].clone()) } else { .None }
}
```

Places and `len()` are `u64`, in handlers too, but in no export. Godot's calls have `i64`: `xs[i.to_u64()]`, `xs.len().to_i64()`.
Each property of Godot, and each part of it in `f64`, has `get_`, `set_` and `add_`: `bar.add_size_x(5.0)`, `lamp.get_modulate_a()`.
Its enums are in capitals: `gdblood.Key.SPACE`. `Vector2` holds `f32`: `x.to_f32()`. Vectors: `a.add(b)`, `a.scale(2.0)`. A missing node
is `gdblood.Label.none()`: ask `is_alive()`. Your own signal: `@derive(gdblood.Signal) pub struct Harbour.Left { pub id: i64 }`,
then `me.emit(Harbour.Left { id })`.
