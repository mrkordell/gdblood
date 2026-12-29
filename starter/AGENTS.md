# My Game: how to work here

This page is enough to begin: copy its forms, and look names up, don't guess. Read no guide first.
The game is Blood in `my_game/`. Its Godot project is `godot/`, whose `main.tscn` has a node of the class `Main` in
`my_game/main.blood`: put your game in place of both. GDScript and C# work beside it.

| | |
|---|---|
| `gdblood/gdblood check --quick` | **After every change:** all mistakes in the code at once, with what to write instead, and the tests. In between `blood test -k NAME` runs one test; if that says `run_gdblood_generate`, run this |
| `gdblood/gdblood check` | **Before you are done.** Also opens every scene and runs the game |
| `gdblood/gdblood docs Button.pressed Vec.sort_by` | Signature and example of any name of Godot, Blood or this game. `docs Button` lists, `docs --find WORD` searches. `docs save`, `await`, `random`, `load`, `input` show whole answers, `docs guides` the longer ones |
| `gdblood/gdblood play start "press Start" "step 60" "get Main" "shot a.png"` | Plays the game unseen, which waits between commands; `step 60` is one second. Then `play "tree"`, `play again` after a change, `play stop` |
| `blood show --callers Harbour.State.send` | Who uses a function |

`check` and `play` build it. Don't edit `gdblood/`, `gdblood_generated/`.

## A whole class

```blood
namespace my_game

/// Ships come in, and a click sends one off.
@derive(gdblood.Class)
pub struct Harbour.State {
    pub node: gdblood.Node2D
    @gdblood.Class(node: "Tug") pub tug: gdblood.ColorRect
    @gdblood.Class(node: "Rows") pub rows: gdblood.VBoxContainer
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
    let way = gdblood.Input.singleton().get_axis("ui_left", "ui_right") * me.speed() * delta
    let tug = me.tug()
    tug.set_position(tug.get_position().add(gdblood.Vector2.new(way.to_f32(), 0.0)))
}

/// @handler
pub fn Harbour.State.ship_comes(mut s: Harbour.State) {
    s.ships.push(Ship { id: s.sent + s.ships.len().to_i64() })
}

/// @handler with id
pub fn Harbour.State.send(mut s: Harbour.State, id: i64) {
    s.ships.retain() { ship => ship.id != id }
    s.sent += 1
}

pub fn Harbour.changed(me: Harbour, s: Harbour.State) needs { gdblood.Godot } {
    // A row for each ship: its key, how to make one, and what it shows.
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

- **A rule, `mut s: Harbour.State`,** changes the fields. It has no engine, so tests can call it. Write most of the game so.
  With many, make them a package without Godot: `docs rules-in-a-package`. Slow work: `docs heavy-work-on-other-threads`.
  Your own `Harbour.State.set_sent(mut s, sent: i64)` runs for `me.set_sent(5)`: mark it `/// @method`.
- **`changed`** shows them. It runs after `_ready`, and before a frame whenever a field changed. Never call it.
  What a player types is shown with `line.show_text(s.name)`: `set_text` moves the caret. One `show_rows` for each container.
- **`me: Harbour` is the object,** for input, files and nodes: `me.speed()`, `me.set_speed(1.0)`, `me.add_sent(1)`,
  `me.edit() { mut s => s.send(3) }`. An engine call inside `edit` is wrong: return what it needs, and call after.
- `/// @handler` is for signals, `/// @method` for GDScript, C# and scenes. `_ready`, `_draw`, `_input` need nothing.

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
    let names: Vec<str> = []                                    // `let` can change. An empty list needs its type
    for i in 0..cranes.len() { names.push(cranes[i].name.clone()) }
    for c in mut cranes { wreck(mut c) }                        // `mut` for a function, none for a method
    if (cranes.any() { c => c.load == .Empty }) || cranes[0].load == (Cargo.Coal(3)) { names.sort() }
    let number: Option<i64> = try std.num.parse_i64(text)       // `.None` if it fails
    let twice = cranes[0].lift(number ?? 1) catch { Broken { why } => 0 }
    let .Some(first) = names.get_cloned(0) else { return .None }
    if (number ?? 0) == twice { return .Some("$twice") }
    let order = if first == text { Ordering.Equal } else { first.cmp(text) }
    if order is .Less { .Some(text[0..1].clone()) } else { .None }
}
```

Places and `len()` are `u64`, which handlers and methods take too, but no export. Godot's calls have `i64`: `xs[i.to_u64()]`, `xs.len().to_i64()`.
`Vector2` holds `f32`: `x.to_f32()`. Vectors have `a.add(b)`, `a.scale(2.0)`, `get_x()`, `set_x(v)`. A missing node is
`gdblood.Label.none()`, asked with `is_alive()`. Your own signal is `@derive(gdblood.Signal) pub struct Harbour.Left { pub id: i64 }`,
sent with `me.emit(Harbour.Left { id })`. A mistake at run time ends one call: look with `play`.
