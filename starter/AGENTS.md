# My Game: how to work here

Godot runs the project in `godot/`. The game's classes are Blood, in `my_game/`; GDScript and C# work beside them.
**This page is enough to start.** Copy from the two examples, write code, and run `check`. Do not read `gdblood/` or
`blood guide` first. Blood is not Rust and gdblood is not godot-rust, so look a name up instead of guessing.

| | |
|---|---|
| `gdblood/gdblood check` | **After every change.** Types, tests, build, scenes and a short run, and what to change. Exit code 0 is good. `--quick` stops after the tests |
| `gdblood/gdblood docs Button.pressed std.json.decode` | Signature and example of any name of Godot, gdblood, Blood or this game, in a second. `docs Button` and `docs std.text` list all, `docs --find WORD` searches, `docs guides` lists the sections of the guides |
| `gdblood/gdblood play start "tree" "press Start" "step 60" "get Player" "shot a.png"` | Plays the game unseen. It stands still between commands. `get` shows all fields of a Blood object. `press` says what changed meanwhile, or why the button did not fire. Later: `play "click 320,200"`, `"drag Crate 500,300"`, `"wheel Rows down 3"`, `play again` after a change, `play stop`. `play help` lists all |
| `gdblood/gdblood rename Hero.health Hero.life` | Renames an exported field, or a class with `rename Hero Knight`, in code, scenes and scripts at once. By hand, the values in scenes are lost. Commit first |

With `--json`, `check` and `play` answer in JSON: state in `value`, errors in `problems`. You need no test driver of your own.

`godot/main.tscn` has one node, of the class `Main` in `my_game/main.blood`. **Put your game in place of what is in that
file.** Nodes can be made in `_ready`, as below, or stand in scenes: `@gdblood.Class(node: "Panel/Coins") pub coins: gdblood.Label`
finds one, and `my_game/main.blood` does that.

**Three kinds of functions.** A rule, `Harbour.State.sail(mut s: Harbour.State, ..)`, changes the state and has no engine.
`Harbour.changed(me: Harbour, s: Harbour.State)` shows the state: you never call it, it runs after `_ready` and then before the next
frame is drawn whenever a field has changed. Everything else has `me`: `_ready`, input, files, starting things.

## A class: child nodes, a timer, input, movement, a signal, a test

```blood
namespace my_game

/// Boats come in and sail to the right. The arrow keys move a tug.
@derive(gdblood.Class)
pub struct Harbour.State {
    pub node: gdblood.Node2D
    @gdblood.Class(export) pub speed: f64 = 120.0
    pub tug: gdblood.ColorRect = gdblood.ColorRect.none()
    pub label: gdblood.Label = gdblood.Label.none()
    pub boats: Vec<Boat> = []
    pub passed: i64 = 0
}

@derive(Copy)
pub struct Boat { pub shape: gdblood.ColorRect, pub x: f64 = 0.0 }

priv const WIDTH: f64 = 1152.0

@derive(gdblood.Signal)
pub struct Harbour.Left { pub passed: i64 }

pub fn Harbour._ready(me: Harbour) needs { gdblood.Godot } {
    let tug = gdblood.ColorRect.new()
    tug.set_size(gdblood.Vector2.new(40.0, 20.0))
    tug.set_color(gdblood.Color.rgb(1.0, 0.8, 0.2))
    me.node().add_child(tug)
    me.set_tug(tug)
    let label = gdblood.Label.new()
    me.node().add_child(label)
    me.set_label(label)
    let timer = gdblood.Timer.new()
    timer.on_timeout(me, Harbour.BOAT_COMES)
    me.node().add_child(timer)
    timer.start(0.8)
}

/// @handler
pub fn Harbour.boat_comes(me: Harbour) needs { gdblood.Godot } {
    let shape = gdblood.ColorRect.new()
    shape.set_size(gdblood.Vector2.new(60.0, 24.0))
    me.node().add_child(shape)
    me.push_boats(Boat { shape })
}

pub fn Harbour._physics_process(me: Harbour, delta: f64) needs { gdblood.Godot } {
    let way = gdblood.Input.singleton().get_axis("ui_left", "ui_right")
    let tug = me.tug()
    let x = gdblood.clampf(tug.get_position().x.to_f64() + way * 300.0 * delta, 0.0, WIDTH - 40.0)
    tug.set_position(gdblood.Vector2.new(x.to_f32(), 400.0))
    let gone = me.edit() { mut s => s.sail(s.speed * delta) }
    for boat in gone { boat.shape.queue_free() }
    if !gone.is_empty() { me.emit(Harbour.Left { passed: me.passed() }) }
}

/// Shows the state. It has no `if`: what is set again unchanged does no harm.
pub fn Harbour.changed(_me: Harbour, s: Harbour.State) needs { gdblood.Godot } {
    s.label.set_text("${s.passed} boats passed")
    for boat in s.boats { boat.shape.set_position(gdblood.Vector2.new(boat.x.to_f32(), 200.0)) }
}

/// A rule: no `needs`, so tests run it without Godot. Returns the boats that left.
pub fn Harbour.State.sail(mut s: Harbour.State, step: f64) -> Vec<Boat> {
    for i in 0..s.boats.len() { s.boats[i].x += step }
    let gone = s.boats.filter() { boat => boat.x > WIDTH }
    s.boats.retain() { boat => boat.x <= WIDTH }
    s.passed += gone.len().to_i64()
    gone
}

test "a boat past the edge leaves" {
    let harbour = Harbour.State.blank()
    harbour.boats.push(Boat { shape: gdblood.ColorRect.none(), x: 1150.0 })
    harbour.boats.push(Boat { shape: gdblood.ColorRect.none() })
    assert harbour.sail(5.0).len() == 1
    assert harbour.boats.len() == 1
    assert harbour.passed == 1
}
```

## JSON, saving, and a list on the screen

```blood
namespace my_game

priv const SAVE_FILE: str = "user://logbook.json"

/// What is in the file: `{"trips":[{"number":1,"ship":"Ada","crates":7}]}`.
@derive(std.Json, Eq)
pub struct Trips { pub trips: Vec<Trip> = [] }

@derive(std.Json, Eq)
pub struct Trip { pub number: i64 = 0, pub ship: str, pub crates: i64 = 0 }

pub fn Trips.add(mut book: Trips, ship: str) {
    let last = if book.trips.is_empty() { 0 } else { book.trips[book.trips.len() - 1].number }
    book.trips.push(Trip { number: last + 1, ship: ship.clone() })
}

/// JSON checks only the types, so the rules of the game are checked here.
pub fn read_trips(text: str) -> Trips fails { BadSave } {
    let read = try { std.json.decode<Trips>(text)? } catch {
        std.json.Bad { at, .. } => fail BadSave { reason: "it is damaged at byte $at" }
    }
    for trip in read.trips { if trip.crates < 0 { fail BadSave { reason: "${trip.ship} has ${trip.crates} crates" } } }
    read
}

pub struct BadSave { pub reason: str }

/// A line to write a ship's name in, and below it a row with a button for each trip.
@derive(gdblood.Class)
pub struct Logbook.State {
    pub node: gdblood.VBoxContainer
    pub rows: gdblood.VBoxContainer = gdblood.VBoxContainer.none()
    pub notice: gdblood.Label = gdblood.Label.none()
    pub book: Trips = Trips {}
}

pub fn Logbook._ready(me: Logbook) needs { gdblood.Godot } {
    let line = gdblood.LineEdit.new()
    line.on_text_submitted(me, Logbook.SHIP_ENTERED)
    me.node().add_child(line)
    let rows = gdblood.VBoxContainer.new()
    me.node().add_child(rows)
    me.set_rows(rows)
    let notice = gdblood.Label.new()
    me.node().add_child(notice)
    me.set_notice(notice)
    let problem = match gdblood.read_text(SAVE_FILE) {
        .Missing => ""                                  // a new player
        .Unreadable(reason) => reason
        .Text(text) => try { me.set_book(read_trips(text)?); "" } catch { BadSave { reason } => reason }
    }
    if problem != "" {
        // Out of the way, or the next save would replace what the player still has.
        let _ = gdblood.DirAccess.rename_absolute(SAVE_FILE, "$SAVE_FILE.damaged")
        me.notice().set_text("The logbook could not be read: $problem. It is now $SAVE_FILE.damaged")
    }
}

/// @handler
pub fn Logbook.ship_entered(me: Logbook, ship: str) needs { gdblood.Godot } {
    me.edit() { mut s => s.book.add(ship) }
    me.save()
}

/// `number` is what `with(number)` gave when the button was connected. It comes after the signal's own values.
/// @handler with number
pub fn Logbook.remove_pressed(me: Logbook, number: i64) needs { gdblood.Godot } {
    me.edit() { mut s => s.book.trips.retain() { trip => trip.number != number } }
    me.save()
}

/// Not in `changed`, which is for the screen: nothing is shown any more when the game quits.
pub fn Logbook.save(me: Logbook) needs { gdblood.Godot } {
    // Replaces the old file only when the new one is complete, also on a full disk.
    if !gdblood.write_text(SAVE_FILE, std.json.encode(me.book_copy())) { me.notice().set_text("The logbook could not be saved") }
}

/// One button for each trip. The three functions after the list: what tells trips apart, how a new row is made, and what it shows.
pub fn Logbook.changed(me: Logbook, s: Logbook.State) needs { gdblood.Godot } {
    gdblood.show_rows(s.rows, s.book.trips, { trip => trip.number },
        { number => let button = gdblood.Button.new(); button.on_pressed(me, Logbook.REMOVE_PRESSED.with(number)); button },
        { button, trip => button.set_text("Remove ${trip.ship}, ${trip.crates} crates") })
}

test "trips survive saving, and bad files are refused" {
    let trips = Trips {}
    trips.add("Ada")
    trips.add("Bo")
    assert trips.trips[1].number == 2
    let text = std.json.encode(trips)
    assert read_trips(text)? == trips
    for bad in ["", "{\"trips\":[{\"ship\":\"Ada\",\"crates\":-1}]}"] {
        assert (try read_trips(bad)).ok() is .None
    }
}
```

## What you would guess wrong

| You want | Write |
|---|---|
| Godot to call it | Godot's own names work as they are: `pub fn Harbour._process(me: Harbour, delta: f64)`. For a signal `/// @handler`, for GDScript, C# and scenes `/// @method`, on the line above `pub fn` |
| an engine call | in a function with `needs { gdblood.Godot }` |
| `node.position = p` | `node.set_position(p)`. Every property is `get_x()` / `set_x(v)`, some `is_x()` |
| `a + b * 2` on vectors | `a.add(b.scale(2.0))`. `Vector2` holds `f32`, `delta` is `f64`: `x.to_f32()`, `x.to_f64()` |
| `me.passed += 1` | `me.add_passed(1)`, `me.set_passed(5)`, or several at once: `me.edit() { mut s => s.passed += 1 }` |
| `me.boats()` on a list | `me.boats_len()`, `me.boats_at(i)`, `me.push_boats(x)`, `me.set_boats(xs)`, `me.boats_copy()`, or `me.read() { s => .. }` |
| to update a label after a change | nothing: set it in `changed`, from `s`. What must happen at once or be saved goes in the function that decides |
| to show text that the player types | `line.show_text(s.name)` in `changed`, for a `LineEdit`, `TextEdit` or `CodeEdit`. `set_text` moves the caret to the start |
| an engine call in `edit` or a rule | never. Return what you need from it, and call after it, like `gone` above. Or set it in `changed` |
| the fields in a rule or a test | `Harbour.State` has them, and `Harbour` is the object: `me.edit() { mut s => s.sail(1.0) }`. In a test `Harbour.State.blank()` makes one |
| `$Label`, `as Label` | `let .Some(found) = me.node().get_node("Label") else { return }`, then `gdblood.Label.downcast(found.as_object())`, an `Option` too |
| an object from `new()` or `open` that is a `Ref` | its object is `.object`; end with `.release()`. Or `gdblood.StyleBoxFlat.new().until_return()`. A `Held` has `.value` and `.release()` |
| `FileAccess.READ`, `Control.FOCUS_NONE` | `.READ`, `.NONE` where the enum is expected, and in full `gdblood.FileAccess.ModeFlags.READ`. Flags are a list: `[.EXPAND, .FILL]`. A `match` needs an arm `_`. `docs Control.FOCUS_NONE` finds any of them |
| `var n = 3`, `[]` | `let n: i64 = 3`, `let names: Vec<str> = []`. Every `let` can change. `1.0` is a float, `1` is not |
| `"a" + b` | `"a$b ${c.d}"` |
| `null` | `Option<T>`: `if x is .Some(value) { .. }`, `x ?? other`. For a node field `gdblood.Label.none()` |
| a node that may be gone | `if enemy.is_alive() { .. }`; remove with `queue_free()` |
| to read or save a file | `gdblood.read_text`, `gdblood.write_text`, as above. Start anew only on `.Missing`: any other file is the player's |
| `await`, `load`, `input`, `sort`, `random`, `call`, `tuning` | `gdblood docs await` and so on |

## Errors, and their cures

| Wrong | Right |
|---|---|
| `me.edit() { mut s => s.name = name }` | `s.name = name.clone()`. A closure cannot give away what is outside it |
| "takes by `move`, but this argument is `view`" | `x.clone()`, or `move x` if you need it no more. The other way round: leave out `move` |
| `for x in move s.enemies` to drop some | `s.enemies.retain() { x => x.hp > 0 }` |
| "borrowed view escapes" | return `x.clone()` or `text[a..b].clone()`, or the position |
| `list.remove(i)`, `list[i]` that may fail | `let _ = try list.remove(i)`; `let x: Option<T> = try list.get(i)` |
| `try f()` where `f` fails in two ways | `let x: Option<T> = try f()`, or `try { f()? } catch { A { .. } => .., B { .. } => .. }`. No `catch` around what cannot fail |
| "no method" or "not bound" from a plain `blood check` or an editor, for a name that `docs` has | your code is right. Godot's names come into the game when a command of `gdblood` first sees them in your code: run `gdblood/gdblood check` |
| "expected an unescaped identifier" | a name is missing: `f(mut)` is `f(mut items)`. `@overflow(wrap)` stands above a `fn`, not before `{` |

Mistakes at run time (a bad index, a freed node) end that one call and are logged, and the game goes on. A silent game is
not yet a right one: look with `play`. Do not edit `my_game/gdblood_generated/` or `gdblood/`.
