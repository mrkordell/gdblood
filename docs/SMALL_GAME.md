# A small game, whole

A game to start from: apples fall, the arrow keys move a basket, three missed ones end the round, and the best rounds are kept.
These are all its files. They replace `my_game/main.blood` and `godot/main.tscn` of a new game. Change them into yours, look names
up with `gdblood docs NAME`, and read a guide only for what is not here: `docs guides` lists them.

**The rules**, `my_game/round.blood`. They know no engine, so tests play whole rounds in no time:

```blood
namespace my_game

@derive(Eq)
pub struct Apple { pub id: i64, pub x: f64, pub y: f64 = 0.0, pub is_golden: bool = false }

pub struct Round {
    /// The middle of the basket.
    pub basket: f64 = 300.0
    pub apples: Vec<Apple> = []
    pub score: i64 = 0
    pub lives: i64 = 3
    /// Seconds until the next apple.
    pub pause: f64 = 0.0
    pub fallen: i64 = 0
}

pub const Round.WIDTH: f64 = 600.0
pub const Round.HEIGHT: f64 = 400.0
priv const REACH: f64 = 50.0

pub fn Round.is_over(r: Round) -> bool { r.lives <= 0 }

/// One frame. `way` is from -1 to 1. `roll` is a random number from 0 to 1, which the caller rolls, so that a test can choose it.
pub fn Round.step(mut r: Round, way: f64, roll: f64, delta: f64) {
    if r.is_over() { return }
    r.basket = (r.basket + way * 500.0 * delta).clamp(REACH, Round.WIDTH - REACH)
    r.pause -= delta
    if r.pause <= 0.0 {
        r.fallen += 1
        r.apples.push(Apple { id: r.fallen, x: REACH + roll * (Round.WIDTH - 2.0 * REACH), is_golden: r.fallen % 5 == 0 })
        r.pause = 1.2
    }
    // A loop with `mut` changes the items themselves.
    for apple in mut r.apples { apple.y += (150.0 + 5.0 * r.fallen.to_f64()) * delta }
    for apple in r.apples {
        if apple.y < Round.HEIGHT { continue }
        let is_caught = (apple.x - r.basket).abs() <= REACH
        if is_caught { r.score += if apple.is_golden { 3 } else { 1 } } else { r.lives -= 1 }
    }
    r.apples.retain() { apple => apple.y < Round.HEIGHT }
}

test "an apple above the basket counts, and three beside it end the round" {
    let above = Round {}
    while above.score == 0 { above.step(0.0, 0.5, 0.1) }
    assert above.lives == 3
    let beside = Round {}
    while !beside.is_over() { beside.step(0.0, 0.0, 0.1) }
    assert beside.score == 0
}

test "the basket stays inside" {
    let r = Round {}
    for _ in 0..100 { r.step(-1.0, 0.5, 0.1) }
    assert r.basket == 50.0
}
```

**The class**, `my_game/main.blood`. It reads the keys, hands them to the rules, shows the state and keeps the file:

```blood
namespace my_game

priv const BEST_FILE: str = "user://best.json"

/// What the file holds.
@derive(std.Json)
pub struct Best { pub scores: Vec<i64> = [] }

/// A round is over. GDScript and other Blood classes can connect to this.
@derive(gdblood.Signal)
pub struct Main.Ended { pub score: i64 }

/// The root of `main.tscn`.
@derive(gdblood.Class)
pub struct Main.State {
    pub node: gdblood.Control
    /// Slower for practice. Set it in the Inspector.
    @gdblood.Class(export) pub speed: f64 = 1.0
    pub round: Round = Round {}
    pub is_playing: bool = false
    pub best: Best = Best {}
    pub problem: str = ""
    // The nodes of the scene with these names. A renamed one is an error of `check`.
    pub field: gdblood.Control
    pub basket: gdblood.ColorRect
    pub status: gdblood.Label
    pub menu: gdblood.Control
    pub start: gdblood.Button
    pub scores: gdblood.VBoxContainer
}

pub fn Main._ready(me: Main) needs { gdblood.Godot } {
    me.start().on_pressed(me, Main.START_PRESSED)
    me.on(me, Main.ROUND_ENDED)
    me.load_best()
}

/// @handler
pub fn Main.State.start_pressed(mut s: Main.State) {
    s.round = Round {}
    s.is_playing = true
}

pub fn Main._process(me: Main, delta: f64) needs { gdblood.Godot } {
    if !me.is_playing() { return }
    // Ask the engine first: inside `edit` it may not be called.
    let way = gdblood.Input.get_axis("ui_left", "ui_right")
    let roll = gdblood.randf()
    let is_over = me.edit() { mut s =>
        s.round.step(way, roll, delta * s.speed)
        s.is_playing = !s.round.is_over()
        s.round.is_over()
    }
    if is_over { me.emit(Main.Ended { score: me.read() { s => s.round.score } }) }
}

/// @handler
pub fn Main.round_ended(me: Main, ended: Main.Ended) needs { gdblood.Godot } {
    me.edit() { mut s => s.best.add(ended.score) }
    if !gdblood.write_text(BEST_FILE, std.json.encode(me.best_copy())) { me.set_problem("Your scores could not be saved") }
}

pub fn Best.add(mut b: Best, score: i64) {
    b.scores.push(score)
    b.scores.sort_by() { a, b => b.cmp(a) }
    b.scores.truncate(3)
}

pub fn Main.load_best(me: Main) needs { gdblood.Godot } {
    match gdblood.read_text(BEST_FILE) {
        .Missing => {}  // a new player
        .Unreadable(reason) => me.set_problem("Your scores could not be read: $reason")
        .Text(text) => {
            let found: Option<Best> = try std.json.decode<Best>(text)
            if found is .Some(best) { me.set_best(best); return }
            // Out of the way, or the next round would replace it.
            let _ = gdblood.DirAccess.rename_absolute(BEST_FILE, "$BEST_FILE.damaged")
            me.set_problem("Your scores were damaged. They are in $BEST_FILE.damaged")
        }
    }
}

/// Shows the state. gdblood calls it before a frame is drawn, if the state changed.
pub fn Main.changed(_me: Main, s: Main.State) needs { gdblood.Godot } {
    s.menu.set_visible(!s.is_playing)
    s.basket.set_position_x(s.round.basket - 50.0)
    s.status.set_text(if s.problem != "" { s.problem.clone() } else { "Score ${s.round.score}   Lives ${s.round.lives}" })
    // A node for each apple: its key, how to make it, what it shows. The nodes of apples that are gone are freed.
    gdblood.show_rows(s.field, s.round.apples, { apple => apple.id },
        { _id => let dot = gdblood.ColorRect.new(); dot.set_size(gdblood.Vector2.new(20.0, 20.0)); dot },
        { dot, apple =>
            dot.set_position_x(apple.x - 10.0)
            dot.set_position_y(apple.y)
            dot.set_color(if apple.is_golden { gdblood.Color.GOLD } else { gdblood.Color.CRIMSON })
        })
    let places: Vec<(i64, i64)> = []
    for i in 0..s.best.scores.len() { places.push((i.to_i64() + 1, s.best.scores[i])) }
    gdblood.show_rows(s.scores, places, { place => place.0 }, { _place => gdblood.Label.new() },
        { row, place => row.set_text("${place.0}.  ${place.1}") })
}

test "the three best are kept" {
    let best = Best { scores: [5, 3] }
    best.add(4)
    best.add(1)
    assert best.scores == [5, 4, 3]
}
```

**The scene**, `godot/main.tscn`:

```
[gd_scene format=3]

[node name="Main" type="Main"]
layout_mode = 3
anchors_preset = 15
anchor_right = 1.0
anchor_bottom = 1.0

[node name="Status" type="Label" parent="."]
offset_left = 20.0
offset_top = 10.0

[node name="Field" type="Control" parent="."]
offset_top = 50.0
offset_right = 600.0
offset_bottom = 450.0

[node name="Basket" type="ColorRect" parent="."]
offset_left = 250.0
offset_top = 450.0
offset_right = 350.0
offset_bottom = 470.0
color = Color(0.6, 0.4, 0.2, 1)

[node name="Menu" type="VBoxContainer" parent="."]
offset_left = 200.0
offset_top = 150.0
offset_right = 400.0
offset_bottom = 350.0

[node name="Start" type="Button" parent="Menu"]
text = "Start"

[node name="Scores" type="VBoxContainer" parent="Menu"]
```

**Look at it**, after `gdblood/gdblood check`. The game stands still between commands, and keeps running until `play stop`:

```sh
gdblood/gdblood play start "press Start" "action ui_left --frames 30" "get Main" "wait $Main.round.lives < 3" "shot now.png"
```

New projects also include `tests/smoke.play` — run it with `gdblood/gdblood play run tests/smoke.play --sheet sheet.png`
and inspect scenes with `audit`. Where to look for more: `docs building-a-screen` and `building-a-list` for menus, `waiting` for things that happen later, `load` for scenes and
other files, `heavy-work-on-other-threads`, `saving-a-game`, `rules-in-a-package`, `is-it-good` for tests, `when-something-goes-wrong`.
