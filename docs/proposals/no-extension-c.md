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
    m.process() { mut s, delta => s.process(delta) }
    m.method1("spin_burst", "multiplier") { mut s, multiplier: f64 => s.spin_burst(multiplier) }
    m.signals.add<BurstTriggered>()
}
```

`extension.blood` lists the classes. Lines an author writes for `HelloSpinner`:

| | Before | After |
|---|---|---|
| Callback glue | 306 Blood + 124 C | 7 |
| The class | 121 | 60, with its unit test |
| Manifest | 23 | 12 |
| **Total** | **574** | **79** |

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

## Why the entry file exists

A dependency's `@export` functions are left out of the final library, and a deriver cannot emit
`@export`. Something in the extension's own package must hold the two symbols, so the file is fixed
and `check_invariants.py` checks that copies differ only in the namespace. It can go when Blood exports from
dependencies.

## Why methods are listed by hand

Blood traits must be pure, so a trait method cannot call the engine, and a deriver only sees the
struct, not the functions written for it:

```blood
pub trait Ready { fn ready(mut s: Self) needs { gdblood.Godot } }  // refused: traits are strictly pure
```

The alternative was to generate the glue from source with `gdblood_codegen`. That would allow
annotated methods, but it needs a Blood parser, a second build step, and generated files in every
game. The derive needs none of these and `blood show --expanded` prints what it wrote.

## Rules an author will meet

- **One method at a time per object.** While a method runs it owns the struct. Calling the same
  object again from inside is refused with a message; use `call_deferred()`.
- **Signals leave when the method returns**, so handlers can use the object that emitted them. This
  differs from GDScript, where handlers run in the middle of the method.
- **A trap breaks one object, not the game.** Godot logs the Blood file and line, the call returns
  zero (null if untyped), and that object refuses later calls. Freeing it still works, but whatever
  memory the struct owned is lost. If the trap was on another thread than the free, the object also
  keeps its place in the limit below. Running out of stack is not a trap: endless recursion ends the
  game.
- **65,535 live objects per extension**, a `std.hot` limit. Creating one more logs an error and
  returns null. Keep bullets and particles as plain data inside one object.
- **Every field needs a default**, because Godot creates objects with no arguments.
- **A class name must be free in Godot.** A class named like an engine class or like one from another
  extension is refused at startup with an error. An exported `name` hides `Node.name`.
- **`_ready` and `_process` also run inside the editor** for nodes in the open scene.
- **`Members.virtual0` and `virtual1` trust the types you give them.** A wrong argument type reads
  the wrong memory and can crash Godot. `ready`, `process` and the other named overrides are checked.
- One Blood class cannot yet extend another. GDScript can extend a Blood class.

## Cost

An untyped `get_burst_count()` from GDScript takes about 470 ns, against about 100 ns before; a
typed call takes about 300 ns. Before, a typed call crashed Godot. Most games call `_process` once per
object per frame, so this matters only for very chatty APIs. A large list in
the state does not slow it down.

## Fixed on the way

- Typed GDScript calls (`var s: HelloSpinner`) crashed: methods had no `ptrcall_func`.
- A signal handler that emitted its own signal overwrote the outer signal's arguments. Generated
  engine calls had the same fault.
- Godot expects the extension to send `NOTIFICATION_POSTINITIALIZE`; nothing did.

## Open questions

1. `set_dispatch_callbacks`, the byte-offset accessors and `InstanceSlotTable` are now unused by the
   example. Remove them, or keep them for extensions that want the low-level route?
2. Blood traps when an extern returns NULL as a plain `MutPtr`. Generated getters such as
   `Node.find_child` do this whenever nothing is found. They should return `Option`, which needs a
   generator change.
3. The C file finds the Blood exports through weak symbols. That is tested on Linux only.
