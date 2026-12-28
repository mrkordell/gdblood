# Getting started

You need Linux, Blood 0.0.25, Clang 16 or newer, and Godot 4.7 or newer. You write no C, and need no build system
besides Blood.

```sh
git clone https://github.com/mrkordell/gdblood.git
gdblood/gdblood new my-game
cd my-game
gdblood/gdblood watch       # a button that counts its clicks
```

`watch` builds the game and starts it. When you save a file it builds again and restarts the game. If the
build fails, you see the error and the running game stays. Ctrl-C ends both.

`gdblood/gdblood` is the command `gdblood` in the folder `gdblood`. `new` puts a copy of that folder in your game, so
you can delete the first one.

The Godot editor loads your library once, so restart it after a build. It can also
[take each new build](PLATFORMS.md#reloading-in-the-editor) while it is open, on Linux. That is experimental and off by
default, because it can crash the editor when scripts call scene objects from threads of their own.

| | |
|---|---|
| `gdblood/gdblood watch` | As above. With `--build-only` it starts no game, for work in the Godot editor |
| `gdblood/gdblood run` | Build and start the game once |
| `gdblood/gdblood build` | Build only |
| `gdblood/gdblood replay TAPE` | Play what a debug build [recorded](REPLAY.md), without Godot |
| `gdblood/gdblood test` | Check all of the extension's code and run its tests |
| `... run -- --headless` | What follows `--` goes to Godot |

The variables `GODOT` and `BLOOD` name the programs, if they are not on your `PATH`.

| | |
|---|---|
| `my_game/click_counter.blood` | A class: its state and its functions |
| `my_game/gdblood_generated/` | Written by every build: the lists Godot needs, and `me.clicks()` for each field. Do not edit or commit it |
| `godot/` | The Godot project. `my_game.gdextension` names the library |
| `gdblood/` | A copy of gdblood |

To follow gdblood with git instead of keeping a copy, delete the folder and run
`git submodule add https://github.com/mrkordell/gdblood.git gdblood`. It has to be a real folder: Blood
refuses a symbolic link, or a package outside the workspace.

An edit inside a function builds fastest. A new function or field takes longer, because
Blood then loads all of Godot's classes again.
[Generating only the classes you use](CODEGEN.md#how-many-classes-to-generate) shortens that.

## Adding Blood to a game you already have

Make a new project beside your game and move its Blood parts over. Here your game is in `old-game`, with
`project.godot` directly inside. Commit your game first.

```sh
gdblood/gdblood new clicker
mv clicker/clicker clicker/gdblood clicker/workspace.blood clicker/godot/clicker.gdextension old-game/
cd old-game
touch clicker/.gdignore gdblood/.gdignore      # Godot should not look for assets in these
printf '%s\n' .gdblood/ gdblood_generated/ /bin/ >> .gitignore
gdblood/gdblood build
```

You can delete what is left of `clicker/`. The library goes to `bin/`. Open the editor, and `ClickCounter` is in the list
when you add a node. The name you give `new` becomes the name of the folder with your code, so choose one your game does not use yet.

## Giving functions to Godot

Every struct with `@derive(gdblood.Class)` becomes a Godot class. A line above a function says what
Godot does with it:

```blood
/// @override
pub fn ClickCounter._ready(me: gdblood.Instance<ClickCounter>) needs { gdblood.Godot } { .. }
```

| | |
|---|---|
| `/// @override` | Godot calls it. The name and arguments are Godot's: `_ready`, `_process`, `_draw`, `_gui_input`, `_notification` |
| `/// @handler` | A signal can be connected to it. `ClickCounter.clicked` becomes the constant `ClickCounter.CLICKED` |
| `/// @handler with row` | The same, and `row`, its last argument, is given where the signal is connected |
| `/// @method` | GDScript, C# and scenes can call it |
| `/// @steps` | It waits between its steps. See [Waiting](#waiting) |
| `/// @background` | It runs on a thread of its own. See [Heavy work](#heavy-work-on-other-threads) |
| `/// @property` | Above `get_fill`, with a `set_fill` beside it: the property `fill`. `/// @property range 0,10,0.1` adds a slider |

A signal is a struct named after its class, and `me.emit(ClickCounter.Counted { count })` sends it:

```blood
@derive(gdblood.Signal)
pub struct ClickCounter.Counted { pub count: i64 }
```

This function sends it, and GDScript can call it:

```blood
/// @method
pub fn ClickCounter.reset(me: gdblood.Instance<ClickCounter>) needs { gdblood.Godot } {
    me.set_clicks(0)
    me.emit(ClickCounter.Counted { count: 0 })
}
```

In GDScript, a Blood class looks like any other:

```gdscript
var counter := ClickCounter.new()
add_child(counter)
counter.counted.connect(func(count: int): print(count))
counter.reset()
```

`gdblood` reads the source before each build and writes the lists of all this for Godot. It stops at a marked
function that Godot cannot call, and at a constant whose function is not marked. It warns about an
unmarked function with the name of a Godot method, and about one that nothing calls.

A method, property or signal needs a name of its own. Godot 4.8 also counts what the class inherits: it leaves
out a method called `name` and logs `already has member 'name'`. `gdblood` only compares your own names.

`blood check`, `blood test` and your editor use what the last build wrote. After a new marker or field, or
in a fresh clone, run `gdblood/gdblood generate` first.

A build skips functions that nothing uses yet, mistakes included. `gdblood/gdblood test` finds those too: it checks all
of your code before it runs the tests. With arguments after `--`, such as `-- -k score`, it only runs the tests you picked.

## Finding the engine's methods

Every class of a running game is bound, with Godot's own names. Blood prints them:

```sh
blood map --sig 'gdblood.Tree.*'          # a Tree's methods, inherited ones included, except Object's
blood map --sig 'gdblood.Object.*'        # what every object has: get_meta, call, connect, ...
blood map --sig 'gdblood.Tree.on_*'       # its signals, with the arguments a handler gets
blood map --sig 'gdblood.*.get_children'  # which classes have a method
grep _gui_input gdblood/pkg/gdblood/generated/overrides.tsv   # what an override receives
```

`Object`'s methods need `as_object()` on any other class: `tree.as_object().set_meta("stock", .Int(3))`.

[Code generation](CODEGEN.md#how-godot-types-map-to-blood) says what each Godot type becomes. Godot's
class reference has the descriptions.

## Godot's global functions

GDScript's global functions have the same names in `gdblood`:

```blood
let angle = gdblood.deg_to_rad(90.0)
let roll = gdblood.randi_range(1, 6)
let place = gdblood.lerp(from, to, 0.5)      // numbers, vectors, colors, transforms
gdblood.print([.String("rolled "), .Int(roll)])
```

[Code generation](CODEGEN.md#utility-functions) says which of them call Godot.

### Vectors and other value types

`Vector2`, `Color` and the others are plain structs with the fields that Godot documents, and all of Godot's methods
and constants under Godot's names, such as `gdblood.Vector2.UP` and `gdblood.Color.RED`:

```blood
pub fn step_to(from: gdblood.Vector2, target: gdblood.Vector2, speed: f32) -> gdblood.Vector2 {
    if from.distance_to(target) < speed { return target }
    from.add(from.direction_to(target).scale(speed))
}
```

`==` compares two of them. The other operators are methods, because Blood has none for structs:

| GDScript | Blood |
|---|---|
| `a + b`, `a - b`, `-a` | `a.add(b)`, `a.sub(b)`, `a.neg()` |
| `a * 2.0`, `a / 2.0` | `a.scale(2.0)`, `a.div(2.0)` |
| `a * b`, `a / b`, each part by itself | `a.mul_each(b)`, `a.div_each(b)` |
| `a % 2`, `a % b` of whole vectors | `a.rem(2)`, `a.rem_each(b)` |
| `parent * child` of transforms, bases or quaternions | `parent.mul(child)` |
| `transform * point`, `point * transform` | `transform.xform(point)`, `transform.xform_inv(point)` |
| `transform * rect`, and an `AABB` or a `Plane` | `transform.xform_rect(rect)`, `xform_aabb`, `xform_plane` |
| `Vector2(3, 4)` | `gdblood.Vector2.new(3.0, 4.0)` |
| `Vector2i(position)`, `Vector2(cell)` | `position.to_vector2i()`, `cell.to_vector2()` |
| `Basis(Vector3.UP, 0.5)` | `gdblood.Basis.from_axis_angle(gdblood.Vector3.UP, 0.5)` |

The numbers are `f32`, as in the fields, and `i32` in whole vectors. Dividing a whole vector by 0 ends the call with an
error, as it does for a plain whole number. Godot's log then names your method and `Vector2i.div`, but not the line in your code.
[Code generation](CODEGEN.md#methods-of-value-types) says which methods call Godot, and which accept wrong input
without the error that GDScript logs.

## Moving with input, and finding a node

Each example from here on is a whole file. Put a new file in `my_game/`, next to `click_counter.blood`, and start it with
`namespace my_game`. The next build finds it. If your game has another name, use that for both.

This is `my_game/walker.blood`. It moves with the arrow keys and writes its place into a label:

```blood
namespace my_game

@derive(gdblood.Class)
pub struct Walker {
    pub node: gdblood.Node2D
    /// Pixels per second. `export` shows it in the Inspector.
    @gdblood.Class(export) pub speed: f64 = 200.0
    pub label: gdblood.Label = gdblood.Label.none()
}

/// @override
pub fn Walker._ready(me: gdblood.Instance<Walker>) needs { gdblood.Godot } {
    if me.node().get_node("Label") is .Some(found) {
        if gdblood.Label.downcast(found.as_object()) is .Some(label) { me.set_label(label) }
    }
}

/// @override
pub fn Walker._process(me: gdblood.Instance<Walker>, delta: f64) needs { gdblood.Godot } {
    let input = gdblood.Input.singleton().get_vector("ui_left", "ui_right", "ui_up", "ui_down")
    let step = input.scale((me.speed() * delta).to_f32())
    let position = me.node().get_position().add(step)
    me.node().set_position(position)
    if me.label().is_alive() { me.label().set_text("${position.x}, ${position.y}") }
}
```

After a build, restart the Godot editor. Add a `Walker` to a scene, and a `Label` named `Label` as its child.

- **`get_node` takes the same paths as in GDScript.** It gives an `Option`, because the node may not be there. `is .Some(found)`
  asks whether it is.
- **`downcast` turns the `Node` into a `Label`**, or gives `.None` if it is something else.

## Building a screen

This is `my_game/team_screen.blood`: a screen with a search field, and a chart that is a Blood class of its own. The
chart is only a button here, to keep it short:

```blood
namespace my_game

@derive(gdblood.Signal)
pub struct RatingsChart.Picked { pub number: i64 }

@derive(gdblood.Class)
pub struct RatingsChart { pub node: gdblood.Button }

/// @override
pub fn RatingsChart._pressed(me: gdblood.Instance<RatingsChart>) needs { gdblood.Godot } {
    me.emit(RatingsChart.Picked { number: 7 })
}

@derive(gdblood.Class)
pub struct TeamScreen {
    pub node: gdblood.VBoxContainer
    pub chart: gdblood.Instance<RatingsChart> = gdblood.Instance.none()
}

/// @override
pub fn TeamScreen._ready(me: gdblood.Instance<TeamScreen>) needs { gdblood.Godot } {
    let screen = me.node()
    let search = gdblood.LineEdit.new()
    search.set_placeholder("Search")
    search.on_text_changed(me, TeamScreen.SEARCH_CHANGED)
    screen.add_child(search)

    let chart = gdblood.Instance.new<RatingsChart>()
    screen.add_child(chart.node())
    chart.on(me, TeamScreen.PLAYER_PICKED)
    me.set_chart(chart)
}

/// @handler
pub fn TeamScreen.search_changed(me: gdblood.Instance<TeamScreen>, text: str) needs { gdblood.Godot } {
    gdblood.print_godot("Searching for $text")
}

/// @handler
pub fn TeamScreen.player_picked(me: gdblood.Instance<TeamScreen>, picked: RatingsChart.Picked) needs { gdblood.Godot } {
    gdblood.print_godot("Picked ${picked.number}")
}
```

- **Signals.** A handler's constant knows its class and its arguments. A misspelled one, one for other
  arguments, and one of another class do not compile. The handler of a Blood class's signal gets the
  signal's struct.
- **Other Blood classes.** `gdblood.Instance.new<RatingsChart>()` creates one, and its functions are
  called as they are, without going through Godot: `RatingsChart.show(chart, ratings)`.
  `gdblood.Instance.downcast<RatingsChart>(object)` finds the Blood object behind an engine object.
- **Resources** made in a method: `gdblood.StyleBoxFlat.new().until_return()`.
- **Changing several fields at once** is done with `me.edit() { .. }`, which the
  [next section](#reading-and-changing-fields) shows. Do not call the engine inside its braces.
  `print`, `print_godot` and `str_to_var` of gdblood count too, since they can run a script; `gdblood.lerp` and its like do not.
  The other rules are in [Rules and limits](RULES.md).

## Reading and changing fields

Every field of a class has methods:

| Field | Methods |
|---|---|
| any | `me.title()`, `me.set_title("Roster")` |
| a number | `me.add_clicks(1)` |
| `bool` | `me.toggle_open()` |
| `Vec` | `me.rows_len()`, `me.rows_at(i)`, `me.push_rows(row)`, `me.set_rows_at(i, row)`, `me.set_rows([])` |
| `Map` | `me.totals_len()`, `me.totals_lookup(key)`, `me.insert_totals(key, value)`, `me.set_totals(..)` |
| a list, a map, or a struct of your own that is not `Copy` | `me.rows_copy()` in place of `me.rows()`, because it copies all of it |
| anything that may hold a resource, such as a `StyleBox` | `Roster.keep_style(me, style)` in place of `me.set_style(..)` |
| `node` | `me.node()` |
| `priv` | none |

- **Several fields together, or a list without copying rows:** `me.read() { s => .. }` and
  `me.edit() { mut s => .. }` lend the whole struct.
  ```blood
  let best = me.read() { s => s.best_player() }
  me.edit() { mut s => s.cut(number); s.cuts += 1 }
  ```
- **If something in an `edit` goes wrong, none of it happened.** For that, `edit` works on a copy of the
  struct. You will not notice, except with thousands of rows of text or structs.
  `push_rows` and the other methods copy nothing. For many changes put the loop inside one `edit`. Godot's
  log warns about a class that spends 10 ms of a second on such copies. `edit_in_place` makes no copy, but
  an error in it puts the object back to its default values.
- **Your own `set_fill` replaces the written one.** With a function `Meter.set_fill(me, fill)` that also
  redraws, there is no `me.set_fill` or `me.add_fill` that would forget to. In it, use `me.edit`.
- **Threads.** `me.add_clicks(1)` counts right when several threads do it, `me.set_clicks(me.clicks() + 1)`
  does not. A thread that needs an object which another is editing waits, and gives up with an error after
  five seconds.
- **A sum that does not fit its type** changes nothing and ends the call with an error.
- **Names.** `gdblood` refuses a field whose methods cannot exist, and names its line: `rows` beside
  `rows_len`, or `on`, `edit` and `clone`, which every object has already. Rename it or make it `priv`.

## Building a list

A button in a row has to say which row it is in. Name that argument after `with`, and give the value
where you connect the handler. It arrives after the signal's own arguments. This is `my_game/roster.blood`:

```blood
namespace my_game

pub struct Player { pub name: str, pub number: i64 }

@derive(gdblood.Class)
pub struct Roster {
    pub node: gdblood.VBoxContainer
    pub players: Vec<Player> = [Player { name: "Ada", number: 7 }, Player { name: "Bo", number: 12 }]
}

/// @override
pub fn Roster._ready(me: gdblood.Instance<Roster>) needs { gdblood.Godot } { Roster.build_rows(me) }

pub fn Roster.build_rows(me: gdblood.Instance<Roster>) needs { gdblood.Godot } {
    let list = me.node()
    for old in list.get_children() { old.queue_free() }
    for i in 0..me.players_len() {
        let player = me.players_at(i)
        let button = gdblood.Button.new()
        button.set_text("Cut ${player.name}")
        button.on_pressed(me, Roster.CUT_PLAYER.with(player.number))
        list.add_child(button)
    }
}

/// @handler with number
pub fn Roster.cut_player(me: gdblood.Instance<Roster>, number: i64) needs { gdblood.Godot } {
    me.edit() { mut s => s.cut(number) }
    Roster.build_rows(me)
}

pub fn Roster.cut(mut s: Roster, number: i64) {
    let kept: Vec<Player> = []
    for player in s.players { if player.number != number { kept.push(player.clone()) } }
    s.players = kept
}
```

`Roster.CUT_PLAYER` without `with`, or with a value of another type, does not compile. Free old rows with
`queue_free`, not at once: one of them holds the button whose signal is still running.

- **Up to four values:** `/// @handler with number, direction` and `Roster.MOVE.with2(number, "up")`, or `with3`
  and `with4`.
- **Which values:** numbers, text, engine objects, and a small struct of your own with
  `@derive(gdblood.GodotType)`, for more than four. To pass on a Blood object, pass its `object` and
  use `Instance.downcast` in the handler.
- **A resource** given as a value stays alive as long as the connection. A node does not, and the
  handler gets null once it has been freed.
- **Connections end by themselves** when the button or the receiver is freed. To end one early:
  `Roster.CUT_PLAYER.disconnect(me, button, gdblood.SIGNAL_BASE_BUTTON_PRESSED)`.
- **One signal of one object keeps one connection to a handler**, whatever the values. A second is
  refused with an error. Different buttons are different objects, so rows are fine.
- **Flags** come last: `button.on_pressed(me, Roster.CUT_PLAYER.with(7), gdblood.OBJECT_CONNECT_DEFERRED)`.
  One-shot and deferred connections keep their value. Do not use
  `OBJECT_CONNECT_APPEND_SOURCE_OBJECT`: it adds an argument that the handler does not have.

## Heavy work on other threads

A function marked `@background` runs beside the game. It gets one value and returns one, of any Blood type:

```blood
/// @background
pub fn play_season(season: Season) -> Table needs { std.tasks.Tasks, gdblood.Progress } {
    gdblood.Progress.total(season.games.len())
    let results = std.tasks.par_map(season.games, { game =>
        if gdblood.Progress.step() { play(game) } else { Score.none() }
    })
    make_table(results)
}
```

An object starts it, watches it, and gets the result in a handler:

```blood
/// @handler
pub fn League.play_pressed(me: gdblood.Instance<League>) needs { gdblood.Godot } {
    me.set_run(me.start_job(PLAY_SEASON, me.season_copy(), League.SEASON_DONE))
}

/// @override
pub fn League._process(me: gdblood.Instance<League>, _delta: f64) needs { gdblood.Godot } {
    me.bar().set_value(me.run().progress())
}

/// @handler
pub fn League.cancel_pressed(me: gdblood.Instance<League>) needs { gdblood.Godot } { me.run().cancel() }

/// @handler
pub fn League.season_done(me: gdblood.Instance<League>, result: gdblood.JobResult<Table>) needs { gdblood.Godot } {
    if result is .Done(table) { League.show_table(me, table) }
}
```

`run` is a field: `pub run: gdblood.Run = gdblood.Run.none()`.

- **A job cannot touch the scene.** An engine call in it, or in anything it calls, does not compile. Give it a copy
  of the values it needs. The handler runs on the main thread, between two frames.
- **It can use the rest of the system.** Name what it needs: `std.tasks.Tasks` for `par_map`, `std.sys.Fs` for files, or
  `gdblood.System` for everything.
- **Stopping is up to the job.** `cancel` only asks. `Progress.step()` and `Progress.is_cancelled()` tell the job, and
  then its result does not matter. The handler gets `.Cancelled`.
- **If something goes wrong in it**, the handler gets `.Failed`, and Godot's log says what.
- **If the object is freed**, as when the scene changes, its jobs are asked to stop and no handler is called. If the
  game quits, it waits for them, five seconds at most.
- **Each job is a thread.** For many small pieces of work start one job, and use `par_map` in it.
- **In a test**, call the function itself:
  `provide { std.tasks.Tasks.Deterministic, gdblood.Progress.Quiet } { play_season(season) }`.

A method can also use several threads and wait for them, if it is quick:
`needs { gdblood.Godot, std.tasks.Tasks }`. Then no closure in it can call the engine, not even one given to `read`.
Move the parallel part to a function without `gdblood.Godot`.

## Waiting

Blood has no `await`. To do one thing later, give its handler to `after`:

```blood
me.after(1.5, Door.CLOSE)
```

For several waits in a row, mark a function `@steps`. It is called once for each step, and returns what to wait for:

```blood
/// @steps
pub fn Door.cycle(me: gdblood.Instance<Door>, step: i64) -> gdblood.Wait needs { gdblood.Godot } {
    let player = me.player()
    match step {
        0 => { player.play("open"); gdblood.Wait.signal(player, "animation_finished") }
        1 => gdblood.Wait.seconds(1.5)
        2 => { player.play("close"); gdblood.Wait.signal(player, "animation_finished") }
        _ => { me.node().queue_free(); gdblood.Wait.done() }
    }
}
```

`me.start_steps(Door.CYCLE)` runs it. In GDScript this would be one function with three `await`s.

- **If the object is freed while it waits**, nothing more happens, as in GDScript.
- **A local variable does not last** from one step to the next. Use a field.
- **For a loop or a branch**, say which step is next: `gdblood.Wait.seconds(0.2).then(1)`.
- **Starting again ends the run that waits.** `me.stop_steps(Door.CYCLE)` ends it too, and
  `me.is_waiting(Door.CYCLE)` asks.
- **If the object with the signal is freed first**, the next step never comes.
- **The signal's name is not checked by the compiler.** A wrong one logs an error and ends the run.

To animate, a `Tween` with `tween_interval` and `tween_callback` is often shorter.

## Callables

A method can receive a `Callable`, a lambda too, and call, keep, connect or return it:

```blood
/// @method
pub fn Roster.count(me: gdblood.Instance<Roster>, filter: gdblood.Callable) -> i64 needs { gdblood.Godot } {
    let count: i64 = 0
    for player in me.players_copy() {
        if filter.call([.String(player.name.clone())]).until_return().to<bool>() ?? false { count += 1 }
    }
    count
}
```

```gdscript
roster.count(func(player: String): return player.begins_with("K"))
```

A lambda in a field stays alive as long as it is there. `Roster.CUT_PLAYER.with(7).callable(me)` makes a callable of a
handler. Blood cannot make one of a closure.

## Sharing behaviour between classes

A method of a trait cannot have `needs`, so it cannot call the engine. Let the trait say where things are, and write
one function that does the work. What differs between the classes goes to it as a function:

```blood
pub trait Breakable {
    fn strength_left(me: Self) -> i64
    fn change_strength(me: Self, by: i64)
    fn body(me: Self) -> gdblood.Node2D
}

pub fn hit<T: Breakable>(target: T, power: i64, end: T -> ()) needs { gdblood.Godot } {
    target.change_strength(-power)
    target.body().set_modulate(gdblood.Color { r: 1.0, g: 0.5, b: 0.5, a: 1.0 })
    if target.strength_left() <= 0 { end(target) }
}

impl Breakable for gdblood.Instance<Barrel> { .. }

/// @method
pub fn Barrel.hit(me: gdblood.Instance<Barrel>, power: i64) needs { gdblood.Godot } { hit(me, power, Barrel.burst) }
```

`me.strength()` and `me.node()` need no engine, so the trait's methods can use them. Give those methods names that no
field has. [`shared_behaviour.blood`](../examples/callback_checks/shared_behaviour.blood) has all of it. Often a child
node with a class of its own, such as `Health`, is simpler.

## Arrays and dictionaries

A `Map` is a `Dictionary` with one type of key and value, as an argument, a result or a field. For values of
several types there is a list of entries:

```blood
/// @method
pub fn Hero.save(me: gdblood.Instance<Hero>) -> Vec<gdblood.DictionaryEntry> needs { gdblood.Godot } {
    [gdblood.entry("name", me.name()), gdblood.entry("hp", me.hp())]
}

/// @method
pub fn Hero.restore(me: gdblood.Instance<Hero>, saved: Vec<gdblood.DictionaryEntry>) needs { gdblood.Godot } {
    me.set_name(saved.value_of("name").to<str>() ?? "Nobody")
    me.set_hp(saved.value_of("hp").to<i64>() ?? 10)
    me.set_spells(saved.value_of("spells").to_list<str>() ?? [])
}
```

- **`.to<T>()` gives `.None`** for a missing key and for a value of another type, and converts nothing: numbers
  read from JSON are `f64`. `has_key` tells a missing key from a null.
- **`.to<Map<str, i64>>()`** is `.None` if a single entry does not fit, so `?? Map.new()` drops the others too.
  It is also `.None` if the same text is there as a `String` and as a `StringName` key.
- **A container that contains itself**, or is nested over 100 deep, reads as null and logs an error. Blood values
  nested that deep are not passed to Godot either.
- **An object that has been freed** reads as null: `.to<gdblood.Object>()` gives one that is not `is_alive()`.
- **These are copies.** To change a container that Godot has, use the `Held` value it came in:
  ```blood
  let stock = shop.get_meta("stock")
  stock.set("rope", 5i64)
  stock.erase("lamp")
  stock.call("merge", [.Dictionary([gdblood.entry("nail", 40i64)])]).release()
  stock.release()
  ```
  `push`, `set`, `erase` and `clear` have their own functions; `call` reaches the rest. An index that is not
  there, a freed object, or a type that a typed array refuses logs an error and changes nothing.

## When something goes wrong

Errors go to Godot's log under the class and method that was running. A failed `assert` names the Blood
file and line. A call on a null or freed object names both methods, but not the line: Blood has no way to ask
for the line of a caller. [Rules and limits](RULES.md#when-something-goes-wrong) says what happens to the object.

An error in `gdblood_generated/` is about a function or field of yours. The line below it says which one. A
second line also follows "no method `.rows`": it says which methods the field has.

A debug build also prints where it keeps a tape of its last minutes. `gdblood/gdblood replay` plays it with your code, without
Godot, so you can add a `dbg` and look at the same mistake again. A tape can hold what a player typed.
[Replaying a session](REPLAY.md) says more.

## Several games in one workspace

Name the one you mean: `gdblood/gdblood build my_game`. Each game has its own library and its own generated files.

A package belongs to a game when the game's `package.blood` depends on it. The classes of both are in the
library. The `ffi` lines are only needed in the package of a game.
