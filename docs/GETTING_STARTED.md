# Starting an extension

You need Blood 0.0.19, Clang 16 to 18 and Godot 4.7 or newer. No C, and no build system besides Blood.

```sh
cp -r /path/to/gdblood/starter my-game && cd my-game
git init && git submodule add https://github.com/mrkordell/gdblood.git gdblood
./build.sh
godot --path godot          # a button that counts its clicks
blood test --release my_game
```

The starter needs the gdblood it was copied from. If yours is a fork, use the fork's address.

Without git, copy the `gdblood` folder in. It has to be a real folder: Blood refuses a symbolic link,
or a package outside the workspace.

| | |
|---|---|
| `my_game/click_counter.blood` | A class: its state, the list of its methods, and the methods |
| `my_game/extension.blood` | The list of classes. Add yours here |
| `my_game/gdblood_fields/` | Written by `build.sh`: a method for each field, such as `me.clicks()` |
| `my_game/gdblood_entry.blood` | Fixed; the two symbols Godot calls. Leave it alone |
| `godot/` | The Godot project. `my_game.gdextension` names the library |

To rename `my_game`, change the folder, the `.gdextension` file, and the name inside the files:
`grep -rl my_game . --exclude-dir=gdblood`.

Run `build.sh` after an edit and restart the game. The first build takes about ten seconds, an edit inside
a function about one, and a new field or function several, because Blood then loads all of Godot's
classes again. [Generating only the classes you use](CODEGEN.md#how-many-classes-to-generate) makes
that two to five times faster.

## Finding the engine's methods

Every class of a running game is bound, with Godot's own names. Blood prints them:

```sh
blood map --sig 'gdblood.Tree.*'          # everything a Tree has, inherited methods included
blood map --sig 'gdblood.Tree.on_*'       # its signals, with the arguments a handler gets
blood map --sig 'gdblood.*.get_children'  # which classes have a method
blood map --sig 'gdblood.Members.*'       # overrides such as `ready` and `gui_input`
```

[Code generation](CODEGEN.md#how-godot-types-map-to-blood) says what each Godot type becomes. Godot's
class reference has the descriptions.

## Building a screen

```blood
priv const SEARCH_CHANGED: gdblood.Handler<Roster, str> = gdblood.Handler { name: "search_changed" }

pub fn Roster.members(mut m: gdblood.Members<Roster>) needs { gdblood.Godot } {
    m.ready(Roster.build)
    m.handler1(SEARCH_CHANGED, Roster.search_changed)
}

pub fn Roster.build(me: gdblood.Instance<Roster>) needs { gdblood.Godot } {
    let screen = me.node()
    let search = gdblood.LineEdit.new()
    search.set_placeholder("Search")
    search.on_text_changed(me, SEARCH_CHANGED)
    screen.add_child(search)

    let chart = gdblood.Instance.new<RatingsChart>()
    screen.add_child(chart.node())
    me.set_chart(chart)
}
```

- **Signals.** A handler is a constant with the class it belongs to and its arguments. A misspelled
  one, one for other arguments, and one of another class do not compile. A handler missing from
  `members` is an error when it is connected. Receive a signal of a Blood class with
  `m.signal_handler(PICKED, Roster.picked)` and `chart.on(me, PICKED)`; the handler gets the signal's
  struct.
- **Other Blood classes.** `gdblood.Instance.new<RatingsChart>()` creates one, and its functions are
  called as they are: `RatingsChart.show(chart, ratings)`. No name lookup, and no trip through Godot.
  `gdblood.Instance.downcast<RatingsChart>(object)` finds the Blood object behind an engine object.
- **Resources** made in a method: `gdblood.StyleBoxFlat.new().until_return()`.
- **Do not call the engine inside `edit`.** Copy the handles out first. Inside `read` it is fine. The
  other rules are in [Extensions written only in Blood](proposals/no-extension-c.md#rules-an-author-will-meet).

## Reading and changing fields

`build.sh` writes methods for every field of a class:

| Field | Methods |
|---|---|
| any | `me.title()`, `me.set_title("Roster")` |
| a number | `me.add_clicks(1)`, which returns the new value |
| `bool` | `me.toggle_open()`, the same |
| `Vec` | `me.rows_len()`, `me.rows_at(i)`, `me.push_rows(row)`, `me.set_rows_at(i, row)`, `me.set_rows([])` |
| `Map` | `me.totals_len()`, `me.totals_lookup(key)`, `me.insert_totals(key, value)`, `me.set_totals(..)` |
| a list, a map, or a struct of your own that is not `Copy` | `me.rows_copy()` in place of `me.rows()`, because it copies all of it |
| anything that may hold a resource, such as a `StyleBox` | `Roster.keep_style(me, style)` in place of `me.set_style(..)` |
| `node` | `me.node()` |
| `priv` | none |

- **Use `add_clicks(1)`, not `set_clicks(me.clicks() + 1)`,** when a thread may change the field in
  between. A sum that does not fit its type changes nothing and ends the call with an error.
- **Several fields together, or a list without copying rows:** `me.read() { s => .. }` and
  `me.edit() { mut s => .. }` lend the whole struct.
  ```blood
  let best = me.read() { s => s.best_player() }
  me.edit() { mut s => s.cut(number); s.cuts += 1 }
  ```
- **If something in an `edit` goes wrong, none of it happened.** For that, `edit` works on a copy of the
  struct. That costs nothing you will notice, except with thousands of rows of text or structs: about
  0.1 ms for 2,000. Then put the loop inside the `edit`, not around it. `edit_in_place` makes no copy, but an error
  in it puts the object back to its default values.
- **Two fields cannot share a method.** With `rows` and `rows_len`, or a field called `on`, which every object
  has as a method, `build.sh` stops and names the line.
- `blood lint` advises `let _ = me.add_clicks(1)` where you do not use the result.

## Building a list

A button in a row has to say which row it is in. Give the handler a third type for that, and the value
where you connect it. It arrives after the signal's own arguments.

```blood
priv const CUT_PLAYER: gdblood.Handler<Roster, (), i64> = gdblood.Handler { name: "cut_player" }

pub fn Roster.members(mut m: gdblood.Members<Roster>) needs { gdblood.Godot } {
    m.ready(Roster.build_rows)
    m.handler0_with(CUT_PLAYER, Roster.cut_player)
}

pub fn Roster.build_rows(me: gdblood.Instance<Roster>) needs { gdblood.Godot } {
    let list = me.node()
    for old in list.get_children() { old.queue_free() }
    for i in 0..me.players_len() {
        let player = me.players_at(i)
        let button = gdblood.Button.new()
        button.set_text("Cut ${player.name}")
        button.on_pressed(me, CUT_PLAYER.with(player.number))
        list.add_child(button)
    }
}

pub fn Roster.cut_player(me: gdblood.Instance<Roster>, number: i64) needs { gdblood.Godot } {
    me.edit() { mut s => s.cut(number) }
    Roster.build_rows(me)
}
```

`CUT_PLAYER` without `with`, or with a value of another type, does not compile. Free old rows with
`queue_free`, not at once: one of them holds the button whose signal is still running.

- **The digit counts the signal's arguments.** `on_text_submitted` has one, so its handler is
  `Handler<Roster, str, i64>` and goes in the list as `m.handler1_with`.
- **Two values:** `Handler<Roster, (), (i64, str)>`, `m.handler0_with2` and `MOVE.with2(number, "up")`.
- **Which values:** numbers, text, engine objects, and a small struct of your own with
  `@derive(gdblood.GodotType)`, for more than two. To pass on a Blood object, pass its `object` and
  use `Instance.downcast` in the handler.
- **Signals of a Blood class** use `m.signal_handler_with` and `m.signal_handler_with2`.
- **A resource** given as a value stays alive as long as the connection. A node does not, and the
  handler gets null once it has been freed.
- **Connections end by themselves** when the button or the receiver is freed. To end one early:
  `CUT_PLAYER.disconnect(me, button, gdblood.SIGNAL_BASE_BUTTON_PRESSED)`.
- **One signal of one object keeps one connection to a handler**, whatever the values. A second is
  refused with an error. Different buttons are different objects, so rows are fine.
- **Flags** come last: `button.on_pressed(me, CUT_PLAYER.with(7), gdblood.OBJECT_CONNECT_DEFERRED)`.
  One-shot and deferred connections keep their value. Do not use
  `OBJECT_CONNECT_APPEND_SOURCE_OBJECT`: it adds an argument that the handler does not have.

## When something goes wrong

Errors go to Godot's log under the class and method that was running. A failed `assert` names the Blood
file and line. A call on a null or freed object names both methods, but not the line: Blood 0.0.19
has no way to ask for the line of a caller.

A class missing from `extension.blood` compiles, because Blood cannot list the classes of a package.
`Instance.new` then says which line to add. For a node in a scene, Godot logs "Cannot get class" and puts
a plain node in its place.
