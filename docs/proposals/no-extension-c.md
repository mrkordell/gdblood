# Proposal: extensions written only in Blood

Today an extension author writes game code plus its own C file, 306 lines of callbacks and byte
offsets, and a switch over member numbers. This branch moves all of that into gdblood. A game class
becomes an ordinary struct with ordinary functions:

```blood
@derive(gdblood.Class)
pub struct HelloSpinner {
    pub node: gdblood.Node2D
    @gdblood.Class(export, range: "0.0,100.0,0.1") pub spin_speed: f64 = 2.0
    pub burst_count: i64 = 0
}

pub fn HelloSpinner.members(mut m: gdblood.Members<HelloSpinner>) needs { gdblood.Godot } {
    m.process(HelloSpinner.process)
    m.method1("spin_burst", "multiplier", HelloSpinner.spin_burst)
    m.signals.add<BurstTriggered>()
}

pub fn HelloSpinner.spin_burst(me: gdblood.Instance<HelloSpinner>, multiplier: f64) -> f64 needs { gdblood.Godot } {
    let burst = me.edit() { mut s => s.burst(multiplier) }  // game rules, with no engine in them
    me.emit(burst)
    burst.new_speed
}
```

`extension.blood` lists the classes. Lines an author writes for `HelloSpinner`:

| | Before | After |
|---|---|---|
| Callback glue | 306 Blood + 124 C | 7 |
| The class | 121 | 65, with its unit test |
| Manifest | 23 | 12 |
| **Total** | **574** | **84** |

There is also `gdblood_entry.blood`, 22 lines copied into every extension with only the namespace changed.

## How it works

**One C file.** `gdextension_dispatch.c` receives every Godot callback and calls one Blood export,
`gdblood_dispatch(event, class_id, member, instance)`. Only integers cross. Arguments, results and
the object being created are read through the current call frame, so no Godot pointer reaches
extension code and typed and untyped GDScript calls take the same path. Virtuals use Godot's
`get_virtual_call_data_func`, so names are matched up front and not on every call.

**State.** The struct lives in a `std.hot` box and Godot holds the box's checked handle. Freeing it
twice or using it afterwards is refused, not undefined. Structs can own strings, vectors and maps.

**Registration.** `@derive(gdblood.Class)` writes the pure half: names, defaults, exported
properties. `@derive(gdblood.Signal)` turns a struct into a signal. A field with no default
or an exported type Godot does not have is a compile error at the `@derive`.
`Members` is the other half: a list of methods, run once to register them and again for each call.

## Why methods get a handle, not the state

Godot calls back into an object while that object is calling Godot. In the first version of this
branch a method held the state until it returned, so those calls were refused. Trying a `Control`
and a `Button` written in Blood showed how ordinary that is. All of these lost a call, each with an
error in the log:

- `_ready` adds a child whose own `_ready` calls its parent
- setting a slider whose `value_changed` is connected to the object
- resizing, hiding or renaming itself with `resized`, `visibility_changed` or `renamed` connected
- measuring itself with `_get_minimum_size` overridden
- notifying a child that calls its parent back
- a button setting itself pressed with `_toggled` overridden

Only `queue_redraw` was safe, because Godot draws later. Now a method receives
`me: gdblood.Instance<T>` and reaches the state through it, with `me.read() { s => .. }` and
`me.edit() { mut s => .. }`. All of the cases above work, and signals are delivered at once, as in
GDScript and C#.

The alternatives:

- **Lend the state back around each engine call**, as godot-rust's `base_mut()` does. It works in
  Blood, but every engine line has to be wrapped, and a line without it is right or wrong depending on
  what a scene connects later.
- **Queue the call** until the method ends. It cannot answer calls that return a value, and it
  changes the order of events without saying so.
- **A box for each field.** Boxes are limited to 65,535, so this runs out quickly.

The cost is that an engine object is copied out of an `edit` before it is called:
`let (slider, level) = me.edit() { mut s => s.level += 1.0; (s.slider, s.level) }`.

## What a trap leaves behind

A trap skips all cleanup, so what a closure had taken out of the box is gone. Two ways to keep the
object usable were compared:

- **Go back to the default values.** It costs nothing, but a player loses what the object had, for one
  bad index.
- **Go back to the values from before the `edit`.** The old bytes have been overwritten when the trap
  happens, so this needs a copy up front.

`edit` does the second, `read` never needs a copy, and `edit_in_place` does the first, for a
state that is large and changes often. Methods for single fields, such as `me.set_clicks(1)`, need neither: no
code of the author runs while they change the state. Time for one access inside a method, best of 25
rounds on a busy machine:

| State | `me.clicks()` | `me.set_clicks(1)` | `read` | `edit` | `edit_in_place` |
|---|---|---|---|---|---|
| Before, for any size | | | 75 ns | 80 ns | |
| A few fields | 10 ns | 26 ns | 55 ns | 125 ns | 100 ns |
| 2,000 rows with short names | 10 ns | 26 ns | 55 ns | 6.4 µs | 100 ns |
| 2,000 rows with long names | 10 ns | 28 ns | 55 ns | 80 to 100 µs | 100 ns |

## Why the entry file exists

A dependency's `@export` functions are left out of the final library, and a deriver cannot emit
`@export`. Something in the extension's own package must hold the two symbols, so the file is fixed
and `check_invariants.py` checks that copies differ only in the namespace. It can go when Blood exports from
dependencies.

## Overriding Godot's methods

`gdblood_codegen` writes one function on `Members` for each virtual method, with Godot's own types, so
a wrong argument or result type does not compile. Overrides of `Node`, `CanvasItem` and `Control`
have short names (`m.ready`, `m.draw`, `m.gui_input`). The others start with their class
(`m.base_button_toggled`, `m.texture2d_get_width`), because Blood has no overloading and names such
as `_draw` exist in several classes. `m.notification() { me, what => .. }` receives every
notification; a class that does not ask for it costs nothing.

`m.property("fill", .Float)` makes a Godot property from the methods `set_fill` and `get_fill`, for a
setter that has to do something, such as redraw.

Methods, properties and signals can use every Godot type. `gdblood.Variant` holds any of them, and a
parameter declared as one accepts anything.

## Signals

Godot connects a signal to a method name and accepts a name that does not exist. A
`gdblood.Handler<RosterScreen, str>` constant ties the name to the class and its arguments. The list of members
and `search.on_text_changed(me, SEARCH_CHANGED)` both use the constant, so mistakes do not compile. A
reference to the method itself would be shorter, but Blood 0.0.19 cannot keep a function in a value,
and the connection has to outlive the call.

A handler can take values that come with the connection, such as a row's number:
`button.on_pressed(me, CUT_PLAYER.with(7))`. They are a third type of the constant, so the compiler checks
them too, and Godot's `Callable.bindv` carries them. `with` returns the plain handler that `on_pressed`
takes, so the generated connectors know nothing about values. See
[Building a list](../GETTING_STARTED.md#building-a-list).

`Object.connect` still takes names. It reports a method that does not exist at once, with the class
and the signal.

## Why methods are listed by hand

Blood traits must be pure, so a trait method cannot call the engine, and a deriver only sees the
struct, not the functions written for it:

```blood
pub trait Ready { fn ready(mut s: Self) needs { gdblood.Godot } }  // refused: traits are strictly pure
```

The alternative was to generate the glue from source with `gdblood_codegen`. That would allow
annotated methods, but it needs a Blood parser, a second build step, and generated files in every
game. The derive needs none of these and `blood show --expanded` prints what it wrote.

The methods for fields are the exception, because a derive cannot write them. It may only add items with fixed
names, and in a workspace of 60 classes that alone made an edit inside a function take 6 seconds in place
of 1.5. `gdblood_fields` reads the structs and writes ordinary source. Methods nobody calls cost nothing.

Processor time to build that workspace, with 15 fields in each class, after one edit:

| | Inside a function | A new field |
|---|---|---|
| Before both | 1.9 s | 9.4 s |
| With an `edit` that can be undone | 2.3 s | 10.4 s |
| With field methods too | 2.5 s | 11.4 s |

## Rules an author will meet

- **No engine calls inside `edit`.** Blood cannot refuse this at compile time, so gdblood
  reports it every time it happens, naming the class and method, whether or not Godot called back.
  The engine call still runs. A call back into the object fails with its own error. Inside `read` engine
  calls are fine: it keeps the values it began with, whatever a call back changes.
- **A trap ends one call, not the game.** Godot logs the Blood file and line, and the call returns
  zero. The object works on. If the trap was inside `edit`, it keeps the values from before that `edit`;
  inside `edit_in_place`, all its values go back to their defaults, engine handles too. The log says
  which, with the object's class and id. The memory the closure was using is lost. Running out of stack is not a trap: endless recursion ends the game.
- **Using a Blood object after it was freed**, `me` included, logs the class and the running method.
  The closure then gets a blank state, so the caller receives the class's defaults and carries on, as
  after a call on a freed engine object. Ask with `is_alive()`.
- **A call from one Blood object to another belongs to the callback that makes it.** A failed assert
  in the callee ends both.
- **Threads** take turns on one object. Do not open one object's `edit` inside another's if two
  threads might do it in opposite order.
- **65,535 live objects per extension**, a `std.hot` limit. Creating one more logs an error and
  returns null. Keep bullets and particles as plain data inside one object.
- **Every field needs a default**, because Godot creates objects with no arguments.
- **A class name must be free in Godot.** A class named like an engine class or like one from another
  extension is refused at startup with an error. An exported `name` hides `Node.name`.
- **A method, property or signal needs a name its base class does not use.** Godot 4.8 refuses it with
  "already has member", and has new names, such as `BaseButton.press`. Godot 4.7 refuses only the signal:
  your `hide` on a `Button` then answers some callers, and the engine's own answers others. Only names given
  to Godot matter: functions such as `Roster.hide(me)` are free.
- **`_ready` and `_process` also run inside the editor** for nodes in the open scene.
- **An override Godot will never call is reported at startup**, for example `base_button_toggled` in a
  class that extends `Control`.
- **`_notification` also hears the object being created and freed**, so it runs before `_ready`. An
  object that frees itself inside `edit` misses the last one, with an error.
- **A node kept in the state may be freed by anyone.** Calls through the handle then do nothing,
  return zero or `.None`, and log "`Node2D.set_rotation` called on a freed object" against your method.
  Ask with `is_alive()`. A call with a freed object as an argument is not made either. A signal is
  still sent, with null in its place. As in GDScript, nothing protects a call from another thread that
  frees the object at that moment: Godot can crash.
- **A field method on a freed object ends the call** with an error, as in GDScript. `read` and `edit` carry on
  with a blank state.
- **A resource kept in the state stays alive**, also inside an `Option`, `Vec`, `Map` value, `Variant`
  or a struct or enum of your own. It is let go when the field changes and when the object is freed. Two objects that keep each other are never freed, as in
  GDScript: keep `get_instance_id()` on one side. A type the derive cannot look into, such as a tuple
  with a resource in it, is a compile error.
- **To keep or return a resource you just made**, call `until_return()` on it:
  `let style = gdblood.StyleBoxFlat.new().until_return()`. A method can also return the `Ref` itself.
- One Blood class cannot yet extend another. GDScript can extend a Blood class.

## Cost

Time for an untyped `get_burst_count()` from GDScript, best of 15 runs taken in turn on one machine:

| | |
|---|---|
| Original, state at byte offsets in C | 60 ns |
| First version of this branch | 210 to 250 ns |
| Key worked out at compile time | 137 ns |
| Now | about 200 ns |
| A built-in method, `get_child_count()` | 52 ns |

The last step back is on purpose. `std.hot` needs a hash of the type each time a box is opened. The
derive can keep it in a constant, but then Blood loads every package again after any edit to a file
with a class. The class list was also walked on every call. It now compiles to a jump, so the 65th class costs the same as the 6th. What remains is the handle check, the frame that makes
callbacks and errors safe, and Blood's trap guard.

Looking an object up by its id makes a short engine call about a tenth slower: 2 to 10 ns on calls of
40 to 90 ns, with both versions taking turns in one process. After `edit` and after a property is set,
the state is searched for resources, so a large list costs time there if its type can hold objects:
0.3 to 0.4 µs for 1,000 nodes and 1.5 to 2.4 µs for 1,000 `Variant`s. Lists of numbers, text or plain
structs cost nothing extra, and neither does `read`. The copy that `edit` makes is listed under
[What a trap leaves behind](#what-a-trap-leaves-behind).

## Fixed on the way

- Typed GDScript calls (`var s: HelloSpinner`) crashed: methods had no `ptrcall_func`.
- A signal handler that emitted its own signal overwrote the outer signal's arguments. Generated
  engine calls had the same fault.
- A call that failed on the untyped path returned nil. Typed GDScript had already reserved an `int`, so
  later arithmetic gave nonsense. It now returns a zero of the declared type.
- Godot expects the extension to send `NOTIFICATION_POSTINITIALIZE`; nothing did.

## Open questions

1. `set_dispatch_callbacks`, the byte-offset accessors and `InstanceSlotTable` are now unused by the
   example. Remove them, or keep them for extensions that want the low-level route?
2. The C file finds the Blood exports through weak symbols. That is tested on Linux only.
