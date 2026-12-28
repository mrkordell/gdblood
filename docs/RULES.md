# Rules and limits

What to watch for when you write a class in Blood, and what happens when something goes wrong.
[Getting started](GETTING_STARTED.md) comes first; this page has the details behind it.

## Changing your object

`me` is your object. `me.edit() { mut s => .. }` changes several of its fields in one step: inside the braces, `s`
is the struct with all fields. `me.read() { s => .. }` only looks at them. For one field, `me.set_clicks(5)` is enough.

- **Keep engine calls out of `edit`.** Copy what you need out of it, then call the engine:
  ```blood
  let (button, clicks) = me.edit() { mut s => s.clicks += 1; (s.button, s.clicks) }
  button.set_text("$clicks")
  ```
  Godot may call your object back during an engine call, while the `edit` is not finished. Blood's compiler
  cannot see this, so gdblood logs an error each time. It names the class and method, but not the line. The engine
  call still runs, but a call back into the object fails. Engine calls inside `read` are fine: it keeps the
  values it began with.
- **Every field needs a default value**, because Godot creates objects without arguments. The compiler tells you
  when one is missing.
- **Threads take turns on one object.** Do not open one object's `edit` inside another's if two threads might do
  it in opposite order. One of them then gives up with an error after five seconds.

## Background jobs

[Heavy work on other threads](GETTING_STARTED.md#heavy-work-on-other-threads) shows how to write one. The compiler
makes sure that:

- no engine call can be reached from a `@background` function, nor from a `par_map` closure anywhere;
- several threads do not write to one variable;
- the handler is one of the class, and takes what the job returns.

It does not see everything. This is up to you:

- **Ask `Progress` now and then** in a long job. One that never asks cannot be stopped. When the game quits, it is left
  behind with a warning after five seconds, and what it was writing to a file may be cut off.
- **Give the job values, not objects.** A field method of a Blood object inside the input works: it takes turns with the
  main thread. But the object may be freed meanwhile, and the job then fails.
- **C functions of your own** and an `@export` that provides the engine itself go around all of this.

An error in a `par_map` closure ends the job, not the game. A live reload cancels the jobs of the old build, and
their objects hear `.Cancelled`. Cancel first and `queue_free` later if the job must have ended before something else.

## Names

- **A class needs a name that is free in Godot.** One named like an engine class, or like a class of another
  extension, is refused when the game starts, with an error.
- **A method, property or signal needs a name its base class does not use.** Godot 4.8 refuses it with
  `already has member`, and has new names, such as `BaseButton.press`. Godot 4.7 refuses only the signal: your
  `hide` on a `Button` then answers some callers, and the engine's own answers others. An exported `name`
  hides `Node.name`. Only names you give to Godot matter: a function without a marker, such as
  `Roster.hide(me)`, is free.

## Freed objects and resources

- **A call on a freed engine object** does nothing, returns zero or `.None`, and logs an error under your method.
  A call with a freed object as an argument is not made either. A signal is still sent, with null in its place.
  Ask with `is_alive()`.
- **Your own objects can be freed too**, `me` included. A field method such as `me.clicks()` then ends the call
  with an error. `read` and `edit` log one and go on with the default values.
- **Nothing protects a call from another thread that frees the object at that moment.** Godot can crash, as it
  can with GDScript.
- **A resource in a field stays alive**, and so does a lambda. Taken out of the field, it is gone at once: call it or use
  it first, then clear the field. This also holds inside an `Option`, `Vec`, `Map` value, `Variant`, or a struct or enum
  of your own. It is let go when the field changes or the object is freed. A type gdblood cannot look into,
  such as a tuple with a resource in it, does not compile.
- **Two objects that keep each other are never freed.** On one side, keep `get_instance_id()` instead.
- **To keep or return a resource you just made**, call `until_return()` on it:
  `let style = gdblood.StyleBoxFlat.new().until_return()`. A method can also return the `Ref` that `new` gives.

## Overrides

- **`_ready` and `_process` also run in the editor**, for nodes in the open scene.
- **`_notification` also hears the object being created and freed**, so it runs before `_ready`. An object that
  frees itself inside `edit` misses the last one, with an error.

## When something goes wrong

Blood stops a function at a mistake such as a bad list index, a failed `assert`, or a sum that does not fit its
type. It calls this a trap.

- **A trap ends one call, not the game.** Godot's log gets the Blood file and line. The call returns zero, and
  the object goes on working.
- **After a trap inside `edit`**, the object has the values from before that `edit`. Inside `edit_in_place`, all its
  values go back to their defaults, engine objects too. The log says which happened. The memory that the
  `edit` was using is lost.
- **A trap ends everything up to the call from Godot.** If one Blood object calls another and an `assert`
  fails in the second, both stop.
- **Endless recursion does end the game.** Running out of stack is not a trap.

## Limits

- **A Blood class cannot extend another Blood class.** Share plain structs and functions instead. GDScript can extend a
  Blood class. [C# cannot](CSHARP.md#calling-blood).
- **An extension can have 65,535 of its objects alive at once.** This is a limit of Blood's. One more logs an
  error and gives null. Keep bullets and particles as plain data inside one object.
- **A new field or function takes longer to build** than a change inside a function, because Blood then loads all of
  Godot's classes again. [Generate only the ones you use](CODEGEN.md#how-many-classes-to-generate) to shorten it.
- **The editor's own classes are left out** by default, so editor plugins need
  [an extra step](CODEGEN.md#cli-flags). A few methods that take raw C pointers are left out always.

- **A function cannot wait in its middle**, as GDScript's can with `await`. Blood 0.0.25 has fibers, but in a built library
  one runs to its end before the call returns. [Write steps](GETTING_STARTED.md#waiting) instead.
- **A trait's method cannot call the engine**, because Blood does not let it declare `needs`.
  [This pattern](GETTING_STARTED.md#sharing-behaviour-between-classes) works.

## When Godot's import crashes

`godot --headless --import` can crash as it exits, on Godot 4.7 and 4.8. The cause is one of two bugs in Godot.
Playing the game is not affected.

- **The first import of a project with a new extension**
  ([godotengine/godot#111645](https://github.com/godotengine/godot/issues/111645)). `gdblood build` avoids it: it adds the
  extension to `.godot/extension_list.cfg`. So build before you import, also in a fresh clone.
- **The first import after another Godot build with the same minor version**, such as 4.7.0 and then 4.7.2. It
  happens without any extension too
  ([godotengine/godot#126531](https://github.com/godotengine/godot/pull/126531), fixed for 4.9). Run the import again, or
  give each Godot build its own `XDG_CACHE_HOME`.
