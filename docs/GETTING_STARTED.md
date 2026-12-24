# Starting an extension

You need Blood 0.0.19, Clang 16 to 18 and Godot 4.7 or newer. No C, and no build system besides Blood.

```sh
git clone https://github.com/mrkordell/gdblood.git
gdblood/gdblood new my-game && cd my-game
gdblood/gdblood watch       # a button that counts its clicks
```

`watch` builds the game and starts it. When you save a file it builds again and restarts the game. If the
build fails, you see the error and the running game stays. Ctrl-C ends both.

| | |
|---|---|
| `gdblood/gdblood watch` | As above. With `--build-only` it starts no game, for work in the Godot editor |
| `gdblood/gdblood run` | Build and start the game once |
| `gdblood/gdblood build` | Build only |
| `gdblood/gdblood test` | Run the extension's own tests |
| `... run -- --headless` | What follows `--` goes to Godot |

The variables `GODOT` and `BLOOD` name the programs, if they are not on your `PATH`.

| | |
|---|---|
| `my_game/click_counter.blood` | A class: its state and its functions |
| `my_game/gdblood_lists/` | Written by every build. Do not edit or commit it |
| `godot/` | The Godot project. `my_game.gdextension` names the library |
| `gdblood/` | A copy of gdblood |

To follow gdblood with git instead of keeping a copy, delete the folder and run
`git submodule add https://github.com/mrkordell/gdblood.git gdblood`. It has to be a real folder: Blood
refuses a symbolic link, or a package outside the workspace.

On a project with 60 classes and 20,000 lines, an edit inside a function takes about two seconds to
build, and a new function or field about eight, because Blood then loads all of Godot's classes again.
[Generating only the classes you use](CODEGEN.md#how-many-classes-to-generate) makes that two to five
times faster.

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
| `/// @property` | Above `get_fill`, with a `set_fill` beside it: the property `fill`. `/// @property range 0,10,0.1` adds a slider |

A signal is a struct named after its class, and `me.emit(ClickCounter.Counted { count })` sends it:

```blood
@derive(gdblood.Signal)
pub struct ClickCounter.Counted { pub count: i64 }
```

`gdblood` reads the source before each build and writes the lists that Godot needs. It stops at a marked
function that Godot cannot call, and at a constant whose function is not marked. It warns about an
unmarked function with the name of a Godot method, and about one that nothing calls.

A method, property or signal needs a name of its own. Godot 4.8 also counts what the class inherits: it leaves
out a method called `name` and logs `already has member 'name'`. `gdblood` only compares your own names.

`blood check`, `blood test` and your editor use the lists of the last build. After a new marker, or in a
fresh clone, run `gdblood/gdblood lists` first.

## Finding the engine's methods

Every class of a running game is bound, with Godot's own names. Blood prints them:

```sh
blood map --sig 'gdblood.Tree.*'          # everything a Tree has, inherited methods included
blood map --sig 'gdblood.Tree.on_*'       # its signals, with the arguments a handler gets
blood map --sig 'gdblood.*.get_children'  # which classes have a method
grep _gui_input gdblood/pkg/gdblood/generated/overrides.tsv   # what an override receives
```

[Code generation](CODEGEN.md#how-godot-types-map-to-blood) says what each Godot type becomes. Godot's
class reference has the descriptions.

## Building a screen

```blood
/// @override
pub fn Roster._ready(me: gdblood.Instance<Roster>) needs { gdblood.Godot } {
    let screen = me.read() { s => s.node }
    let search = gdblood.LineEdit.new()
    search.set_placeholder("Search")
    search.on_text_changed(me, Roster.SEARCH_CHANGED)
    screen.add_child(search)

    let chart = gdblood.Instance.new<RatingsChart>()
    screen.add_child(chart.read() { c => c.node })
    chart.on(me, Roster.PLAYER_PICKED)
    me.edit() { mut s => s.chart = chart }
}

/// @handler
pub fn Roster.search_changed(me: gdblood.Instance<Roster>, text: str) needs { gdblood.Godot } { .. }

/// @handler
pub fn Roster.player_picked(me: gdblood.Instance<Roster>, picked: RatingsChart.Picked) needs { gdblood.Godot } { .. }
```

- **Signals.** A handler's constant knows its class and its arguments. A misspelled one, one for other
  arguments, and one of another class do not compile. The handler of a Blood class's signal gets the
  signal's struct.
- **Other Blood classes.** `gdblood.Instance.new<RatingsChart>()` creates one, and its functions are
  called as they are: `RatingsChart.show(chart, ratings)`. No name lookup, and no trip through Godot.
  `gdblood.Instance.downcast<RatingsChart>(object)` finds the Blood object behind an engine object.
- **Resources** made in a method: `gdblood.StyleBoxFlat.new().until_return()`.
- **Do not call the engine inside `read` or `edit`.** Copy the handles out first. The other rules are
  in [Extensions written only in Blood](proposals/no-extension-c.md#rules-an-author-will-meet).

## Building a list

A button in a row has to say which row it is in. Name that argument after `with`, and give the value
where you connect the handler. It arrives after the signal's own arguments.

```blood
/// @override
pub fn Roster._ready(me: gdblood.Instance<Roster>) needs { gdblood.Godot } { Roster.build_rows(me) }

pub fn Roster.build_rows(me: gdblood.Instance<Roster>) needs { gdblood.Godot } {
    let (list, players) = me.read() { s => (s.node, s.players.clone()) }
    for old in list.get_children() { old.queue_free() }
    for player in players {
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
```

`Roster.CUT_PLAYER` without `with`, or with a value of another type, does not compile. Free old rows with
`queue_free`, not at once: one of them holds the button whose signal is still running.

- **Two values:** `/// @handler with number, direction` and `Roster.MOVE.with2(number, "up")`.
- **Which values:** numbers, text, engine objects, and a small struct of your own with
  `@derive(gdblood.GodotType)`, for more than two. To pass on a Blood object, pass its `object` and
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

## When something goes wrong

Errors go to Godot's log under the class and method that was running. A failed `assert` names the Blood
file and line. A call on a null or freed object names both methods, but not the line: Blood 0.0.19
has no way to ask for the line of a caller.

An error in `gdblood_lists/` is about a function of yours. The line below it says which one.

## Several games in one workspace

Name the one you mean: `gdblood/gdblood build my_game`. Each game has its own library and lists.

A package belongs to a game when the game's `package.blood` depends on it. The classes of both are in the
library. The `ffi` lines are only needed in the package of a game.
