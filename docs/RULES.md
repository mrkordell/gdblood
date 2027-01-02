# Rules and limits

What to watch for when you write a class in Blood, and what happens when something goes wrong.
[Getting started](GETTING_STARTED.md) comes first; this page has the details behind it.

## Rules and `changed`

A rule is a function of the state, `Shop.State.bought(mut s: Shop.State, ..)`. `Shop.changed(me: Shop, s: Shop.State)` shows the
state. [What goes where](GETTING_STARTED.md#what-goes-where) has an example.

- **A rule has no engine**, and no `needs`. Other objects need the engine too, so `s.other.set_score(9)` is refused as well. Do both
  in `changed`, or in a function with `me`. Blood's own error advises `needs`; the line gdblood prints above it says what to do. A
  rule that only reads, `total(s: Shop.State) -> i64`, is fine as a `@method`. Helper functions in pure packages can still ask for
  `needs { gdblood_state.Trace }` or `needs { std.Log }` — both carry zero-cost defaults (`gdblood_state.Trace.Off` and
  `std.Log.Null`), so pure rules can call them with no `needs` of their own. For hot traced simulations, wrap the outer tick
  boundary once with `provide { gdblood_state.Trace.Off } { w.tick_traced() }` instead of re-providing inside inner loops, and
  build release simulation or benchmark runs with `gdblood game ... --lto full` (also accepts `off` and `thin`) so
  cross-module inlining does not depend on codegen shard luck (`anomalyco/blood#15138`; measure `@inline` on hot leaf math
  helpers rather than assuming it speeds up `--lto off` builds).
- **A mistake in a rule changes nothing**: the object keeps the state from before it.
- **`changed` runs before the next frame is drawn, once for all changes until then.** It does not matter who made them and how: a rule,
  `me.set_coins(5)`, `me.edit() { .. }`, GDScript, another object, the result of a job, another thread. You never call it.
  What another thread changes may be seen a frame later, while it goes on changing the same object.
  While a call of yours waits for a dialog that draws frames of its own, such as the editor's when it imports files, nothing is shown.
- **It is for what the player sees.** An object that is freed before the frame is drawn is not shown any more, and neither is what
  changes while the game quits. So do not save in `changed`. Save in the function that decides to, or when the player leaves.
- **It does not run when nothing differs.** gdblood compares the values, texts and lists by what is in them. You do nothing for that,
  and an `Eq` of your own is not asked. A few things it cannot compare, and they count as changed after every `edit`: a type of `std` other than
  `Vec`, `Map`, `Set` and `Option`, and a type with `priv` fields in a package without the `Dep` that the build then asks for. Every
  `edit_in_place` counts too.
- **A signal from `changed` says "this looks different now"**, once for several changes. `changed` also runs at the start and after a
  change to any other field. So take `was`, below, and write `if was is .Some(old) && old.coins != s.coins { me.emit(..) }`. If each time counts,
  as with a hit or a sale, send the signal from a function with `me`.
- **Text that a player types is shown with `show_text`**, in a `LineEdit`, `TextEdit` or `CodeEdit`: `s.line.show_text(s.name)`. Each letter
  runs your rule and then `changed`, and Godot's `set_text` puts the caret at the start, so that "abc" would come out as "cba". `show_text`
  leaves an equal text alone. If your rule made another text of it, the caret stays in its column, or at the end. If your rule keeps the
  state as it was, nothing differs and `changed` does not run, so the control still has what was typed. Use its own `max_length` to refuse a letter.
- **It first runs after `_ready`**, so `_ready` only has to connect signals.
- **After that it also runs while the node is out of the tree**, as after `remove_child`. Ask `is_inside_tree()` before you use what
  only a node in the tree has, such as `get_tree()`, a tween or the focus.
- **Only the object's own fields count.** If a field holds a `Resource` or another object, a change inside that one is not a change
  of yours. Connect its signal, such as `changed` of a `Resource`, to a `@handler` that shows it.
- **Right after a change the screen is still the old one**, in Blood as in GDScript. If you need the new value, read the state and not
  the label. To do something with what `changed` will make,
  such as giving a new row the keyboard, say so in the state:
  ```blood
  /// @handler
  pub fn NameList.State.add_line(mut s: NameList.State) {
      s.focused = .Some(s.names.len())
      s.names.push("")
  }
  ```
  And in `changed`, where the line numbered `i` is made:
  ```blood
  if s.focused == .Some(i) { line.grab_focus() }
  ```
- **In `_process` it runs after each frame's change.** A counter that grows in every frame is a change. Compare with `was`, below, if
  showing costs much.
- **`changed` should only show.** If it changes the object itself, or sets something whose signal does, it runs again. After eight
  times in a frame it goes on in the next one. If that happens in three frames running, gdblood logs an error, which names the
  function that keeps changing the object. Two objects whose `changed` change each other get it too. A long chain, in which each changes
  the next, is fine, and shown in one frame. Only one of many hundreds that change in no order at all may take two.
- **A test that looks at the screen** waits for a frame after the change. In GDScript that is `await get_tree().process_frame`. A test
  that starts in `_initialize` waits for one before it begins, too. A test in Blood that runs in the game can call `gdblood.show_changes()`, which
  runs every `changed` that is due. `gdblood test` tests rules without Godot, and shows nothing.
- **After a mistake in `changed`** the change stays, and `changed` runs again after the next one.
- **Showing only what differs.** With a third parameter `changed` also gets the state it last showed to its end:
  ```blood
  pub fn Table.changed(me: Table, s: Table.State, was: Option<view Table.State>) needs { gdblood.Godot } {
      if was is .Some(old) && old.rows == s.rows { return }
      ..
  }
  ```
  **`.None` means "draw everything"**, not "the first time". There is none at first, after a `changed` that stopped with a mistake, and
  after a reload, when the nodes are there already. So do not make nodes just because it is `.None`: that belongs in the scene, in
  `_ready`, or in `show_rows`, which finds the rows it made before.
- **`was` costs no extra copy** after a rule or an `edit`, which work on a copy anyway. `me.push_rows(..)` and `edit_in_place` make
  one for the first change after each `changed`. If the state itself is too large to copy for each rule, change it with
  `edit_in_place` in a function with `me`, leave out `was`, and note in a field which rows changed.
- **A resource in `was` may be gone**, if the state no longer has it. Compare it, but do not call it.

## Changing your object

`me` is your object. `me.edit() { mut s => .. }` changes several of its fields in one step: inside the braces, `s`
is the struct with all fields. `me.read() { s => .. }` only looks at them. For one field, `me.set_clicks(5)` is enough.

- **Keep engine calls out of `edit`**, or write a rule, where the compiler does. Copy what you need out of it, then call the engine:
  ```blood
  let (button, clicks) = me.edit() { mut s => s.clicks += 1; (s.button, s.clicks) }
  button.set_text("$clicks")
  ```
  Godot may call your object back during an engine call, while the `edit` is not finished. Blood's compiler
  cannot see this. So Godot's log gets an error each time, which names the class, method and line.
  Every `gdblood` command also warns of the plainest cases before the game runs. The engine call still runs, but a call
  back into the object fails. Likewise, `provide { gdblood.GodotTrace }` (like `provide { gdblood.GodotLog }`) routes into
  Godot's sink, so place it outside `me.edit() { ... }` (`check` rejects providing either inside `edit`). Engine calls inside
  `read` are fine: it keeps the values it began with.
- **At most 256 calls of `edit` and `edit_in_place` in one function.** With more, Blood says that `edit` "takes a block and
  reaches itself". Change several fields in one `edit`, or use a loop.
- **Every field needs a default value**, because Godot creates objects without arguments. Only a field with
  `node: ".."` takes its value from the scene. The compiler tells you
  when one is missing.
- **Threads take turns on one object.** Do not open one object's `edit` inside another's if two threads might do
  it in opposite order. One of them then gives up with an error after five seconds.

## Background jobs

[Heavy work on other threads](GETTING_STARTED.md#heavy-work-on-other-threads) shows how to write one. The compiler
makes sure that:

- no engine call can be reached from a `@background` function, nor from a `par_map` closure anywhere;
- several threads do not write to one variable;
- the handler is one of the class, and takes what the job returns;
- no node, resource, object of a class, `Callable` or other engine object is in a job's input or result, however deep. This is
  `gdblood`'s own check, with the name of the field. A type that it cannot look into, such as a pointer, is refused too;
- nobody changes a `Frozen` value, and it is there as long as a field, a job or a running method has it.

It does not see everything. This is up to you:

- **Ask `Progress` now and then** in a long job. One that never asks cannot be stopped. When the game quits, it is left
  behind with a warning after five seconds, and what it was writing to a file may be cut off.
- **Keep a `Frozen` in a field.** One that no field has is gone when the method returns. An error inside its `read`, or in
  a job that shares it, costs no memory for long. A thread of your own (`std.sys.Thread`) that goes on after the method must
  not read one: nothing knows that it still does, and the value may go while it reads. Give a job the value instead.
- **A job is let go when its `Run` leaves the object's fields**: no handler hears of it, not even with `.Cancelled`. That
  goes for fields of the type `gdblood.Run`. One in a list, a struct or a variable is only a number, and its job is heard.
  So a field `Option<gdblood.Run>`, or a `Run` kept in another object's field, does not replace anything: both jobs are heard.
  And a job that was let go does not come back when its `Run` is put into the field again later.
- **A game has room for about 65,000 `Frozen` values**, together with its jobs and blocks of objects. At 10,000 the log has a warning,
  and when there is no room, `Frozen.new` ends the call with an error. So remove the oldest entries of a history.
- **Jobs give way to the game.** On Linux every thread that Blood starts in a game has a lower priority (nice 10): jobs, those of
  `par_map`, any you start with `std.sys.Thread.spawn`, and those that a C library in your extension starts. Otherwise as many
  busy threads as the computer has cores make frames late. For a thread that must never come late itself, as for sound or a
  connection, call `gdblood.next_thread_is_urgent()` right before you start it. If the work matters more than smooth frames in the
  whole game, call `gdblood.all_threads_are_urgent()` before the first job or `par_map`: a thread that runs already stays as it is.
- **C functions of your own** and an `@export` that provides the engine itself go around all of this.

An error in a `par_map` closure ends the job, not the game. On Linux the log says where it was. If such errors come at the
same time in several jobs, it may name several places, because Blood does not tell whose is whose. A live reload cancels the jobs of the old build, and
their objects hear `.Cancelled`. Cancel first and `queue_free` later if the job must have ended before something else.

## Names

- **A class needs a name that is free in Godot,** which knows no namespaces. The build refuses a second `Box` in one game,
  and a class named like one of Godot 4.7's. A newer Godot, its editor and other extensions can have more
  names. If one is taken, an error at the start of the game says by whom, and your class is missing. A script
  whose `class_name` repeats yours is what Godot refuses: `hides a native class`. Of a C# class with
  `[GlobalClass]` it says nothing, and GDScript then gets yours, so gdblood warns when the game starts. It knows the scripts
  of the last import.
- **A method, property or signal needs a name its base class does not use.** Godot 4.8 refuses it with
  `already has member`, and has new names, such as `BaseButton.press`. Godot 4.7 refuses only the signal: your
  `hide` on a `Button` then answers some callers, and the engine's own answers others. `gdblood` refuses a property
  such as `name` on a `Node`, as GDScript does. An exported `index` or `path` is fine, and `get_index` stays the
  engine's: scripts read and set `counter.index`, and no `set_index` is added. Only names you give to Godot
  matter: a function without a marker, such as `Roster.hide`, is free. `gdblood` warns about a method named like one of
  the engine's, but not about a signal.
- **`gdblood` is a taken name.** Give no parameter or variable that name, nor the name of a class: the build reads
  `gdblood.Button` and `Barrel.hit` as the package and the class.
- **`/// @query` is strictly read-only.** It binds a non-unit method callable from `gdblood play` `expect`/`wait` expressions,
  rejecting `mut` parameters and obvious mutations (`me.edit`, `.emit`, `.queue_free`, `.free`) at compile time and failing at
  runtime if any Blood node's state version changes or a node is freed during evaluation. `/// @save_state` (like `/// @load_save`)
  is debug-only and stripped from exported release builds.
- **Only whole numbers can be constants for Godot.** It has no others for an extension's class. Give it a `@method`
  that returns the text or the colour.

## Traits

- **A trait's method is a rule that classes share**: `impl Hittable for Barrel.State`. It cannot call the engine or use
  the fields of an object, because Blood does not let it declare `needs`. A method in an `impl` cannot have a marker. Call it in a
  rule that has one, such as `Barrel.State.hit`, or in an `edit`.
- **Give the trait's method another name than your functions have**: `weaken` in the trait, `hit` in the class. If
  `Barrel.State` had a function and a trait's method both called `hit`, Blood would take the function for every `s.hit(..)`
  without a word. In that function itself the call would never end. gdblood refuses such a pair, and also a trait for the
  object whose method has the name of one that gdblood writes, such as `level` for the field `level`.
- **Two games in one workspace may have classes of one name.** Then write the whole name, `impl Hittable for
  my_game.Barrel.State`. Otherwise Blood `0.0.30` says that the second `impl` is a duplicate definition.
- **An object that you keep in a list may be freed.** A call on it does nothing and logs errors, so ask `is_alive()` first.

## Exported fields

- **A value of the wrong kind changes nothing.** The Inspector does not offer one. When code sets one, Godot's log says
  what the field takes.
- **An exported enum is saved as a number**, counted from 0. Add new variants at the end, or old scenes change their
  meaning.
- **An object of another Blood class needs `/// @tool` on both**, if a `@tool` class is to use it in the editor.
  The build refuses a `@tool` class that exports an object of a class without it: the editor could not
  keep the object, and saving the scene would delete it. Or export the engine class it extends, such as
  `gdblood.Resource`.

## Freed objects and resources

- **A call on a freed engine object** does nothing, returns zero or `.None`, and logs an error under your method.
  A call with a freed object as an argument is not made either. A signal is still sent, with null in its place.
  Ask with `is_alive()`.
- **Your own objects can be freed too**, `me` included. A field method such as `me.clicks()` then ends the call
  with an error. `read` and `edit` log one and go on with the default values.
- **Nothing protects a call from another thread that frees the object at that moment.** Godot can crash, as it
  can with GDScript.
- **A resource in a field stays alive**, and so does a lambda. Once the field changes, it is gone at once: call it or use
  it first, then clear the field, or get it with `me.take_icons()`, which keeps it until the method returns. This also holds inside an `Option`, `Vec`, `Map` value, `Variant`, or a struct or enum
  of your own. It is let go when the field changes or the object is freed. A type gdblood cannot look into,
  such as a tuple with a resource in it, does not compile.
- **Two objects that keep each other are never freed.** On one side, keep `get_instance_id()` instead.
- **To keep or return a resource you just made**, call `until_return()` on it:
  `let style = gdblood.StyleBoxFlat.new().until_return()`. A method can also return the `Ref` that `new` gives.

## Overrides

- **Nothing runs in the editor**, unless the struct is marked `/// @tool`, as in GDScript. The editor still shows
  and saves the exported fields. In a `@tool` class, `gdblood.Engine.is_editor_hint()` tells the two
  apart, and an object of a class without the marker cannot be created or called there.
- **`_notification` also hears the object being created and freed**, so it runs before `_ready`. An object that
  frees itself inside `edit` misses the last one, with an error.

## When something goes wrong

Blood stops a function at a mistake such as a bad list index, a failed `assert`, or a sum that does not fit its
type. It calls this a trap.

- **A trap ends one call, not the game.** Godot's log gets the Blood file and line. The call returns zero, and
  the object goes on working.
- **After a trap inside `edit`**, the object has the values from before that `edit`. Inside `edit_in_place`, all its
  values go back to their defaults, engine objects too. The log says which happened. The memory that the
  `edit` was using, a copy of the whole state, is lost until the game ends. An error in a `read` or in `changed` loses none.
- **After a trap in a conversion you wrote**, the `from_variant` of your own `GodotType`, an exported property keeps its
  value, and so do the others.
- **When there is no memory** for a change of a field, the object keeps its values if the change was a `push` to a
  list or happened while the object was read. After others, such as adding to a map, all its values go back to their
  defaults. The log names the object that lost them. Other objects keep theirs.
- **A trap ends everything up to the call from Godot.** If one Blood object calls another and an `assert`
  fails in the second, both stop.
- **Untyped range loops default to unsigned `u64`.** `for i in 1..=3` and `for i in 0..n` iterate over `u64`, so
  subtracting below zero traps on underflow. Write `for i in 1i64..=3` (or `0i32..n`) when signed arithmetic is needed.
- **Defer `reload_current_scene()` from UI signals.** Calling `reload_current_scene()` directly inside a `Button`
  `pressed` handler destroys the emitting node mid-dispatch; defer it via `me.after(0.0, ...)` or
  `tree.as_object().call_deferred("reload_current_scene", [])`.
- **Endless recursion inside Blood does end the game**, also in a background job. Running out of stack is not a trap. If
  the calls go through Godot, as in a `_set` that sets its own property by name, only the innermost one fails, with
  "Stack overflow" in the log.

## Limits

- **A Blood class cannot extend another Blood class.** Share plain structs and functions instead. GDScript can extend a
  Blood class. [C# cannot](CSHARP.md#calling-blood).
- **Godot ends the game at 16,777,216 objects**, counting its own nodes and resources too. gdblood has no lower
  limit for yours. A small one that extends `RefCounted` takes 650 to 850 bytes, 430 of which are Godot's in any language. So
  hundreds of thousands of bullets or particles still fit better as plain data inside one object. Freed ones
  leave their memory to later objects, so the game does not shrink when they are gone.
- **An extension can have 65,535 classes.** Hundreds of them take minutes to build.
- **A new field or function takes longer to build** than a change inside a function, because Blood then reads every
  file again.
- **The editor's own classes are left out** by default, so editor plugins need
  [an extra step](CODEGEN.md#cli-flags). A few methods that take raw C pointers are left out always.
- **A function cannot wait in its middle**, as GDScript's can with `await`. Blood `0.0.30` has fibers, but in a built library
  one runs to its end before the call returns. [Write steps](GETTING_STARTED.md#waiting) instead.

## When Godot's import crashes

`godot --headless --import` can crash as it exits, on Godot 4.7 and 4.8. The cause is one of two bugs in Godot, both
[fixed for 4.9](https://github.com/godotengine/godot/pull/126531). The import itself is complete by then, and playing the
game is not affected.

- **The first import of a project with a new extension**
  ([godotengine/godot#111645](https://github.com/godotengine/godot/issues/111645)), whoever made the extension.
  `gdblood build` avoids it: it adds every extension in the project to `.godot/extension_list.cfg`. So build before you
  import, also in a fresh clone, after you delete `.godot`, and after you add someone else's extension. If it has crashed
  already, import again.
- **On 4.7, every import of a project with an extension that cannot load here**, such as one for Windows only or one whose
  library is missing. Nothing in `gdblood` prevents that, but `gdblood build` names the extension. It is the same bug.
- **The first import after another Godot build with the same minor version**, such as 4.7.0 and then 4.7.2. It
  happens without any extension too. The commands of `gdblood` avoid it: they give each Godot build a cache folder of its
  own. If you start Godot yourself, run the import again, or set `XDG_CACHE_HOME` for that one command. Never set it for
  the whole shell: Blood keeps its packages there too, and a build would stop with `is not cached`.
