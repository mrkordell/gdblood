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
    let screen = me.read() { s => s.node }
    let search = gdblood.LineEdit.new()
    search.set_placeholder("Search")
    search.on_text_changed(me, SEARCH_CHANGED)
    screen.add_child(search)

    let chart = gdblood.Instance.new<RatingsChart>()
    screen.add_child(chart.read() { c => c.node })
    me.edit() { mut s => s.chart = chart }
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
- **Do not call the engine inside `read` or `edit`.** Copy the handles out first. The other rules are
  in [Extensions written only in Blood](proposals/no-extension-c.md#rules-an-author-will-meet).

## When something goes wrong

Errors go to Godot's log under the class and method that was running. A failed `assert` names the Blood
file and line. A call on a null or freed object names both methods, but not the line: Blood 0.0.19
has no way to ask for the line of a caller.
