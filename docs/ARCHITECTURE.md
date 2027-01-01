# Architecture

How gdblood works inside, for people who change it. To write a game with it, read
[Getting started](GETTING_STARTED.md) and [Rules and limits](RULES.md). For the
project's North Star and engine-vs-game design filter, see [AGENTS.md](../AGENTS.md#north-star).

`gdblood` mirrors the layering of `godot-rust` (`gdext`) while fitting Blood's
manifest, FFI, and ownership rules.

## Layer boundaries

```text
hello_gdblood (extension / game code)
        │
        ▼
gdblood (typed handles, registration helpers, generated Godot 4.7+ bindings)
        │
        ▼
gdblood_sys (extern service GdExtensionDispatch + gdextension_dispatch.c)
        │
        ▼
Godot 4.7+ C ABI (gdextension_interface.h / GDExtensionClassCreationInfo6)
```

A game lists `gdblood` and not `gdblood_sys`. What its generated entry point has to provide has names in `gdblood` for that,
`gdblood.Godot` and `gdblood.JobThreads`, and so has `gdblood.VariantType` for a `GodotType` written by hand.

### Rules without the engine

```text
my_game (classes) ──► gdblood ──► gdblood_state
     │                                 ▲
     └──► my_game_rules (no Godot) ────┘
```

A package that does not list `gdblood` cannot call Godot: Blood refuses a name from a package that is not in `deps`. Another
package could still hand Godot out under a name of its own, as with `pub bundle Engine = { gdblood.Godot }`. So the command
follows the `deps` through the workspace, and refuses a package of a game without `gdblood` that leads to one with it. The
rules stay code that a test runs in a moment. But their types are in the state of classes, and have to outlast a live reload.

Only a type's own package can save it: Blood lets no other read its `priv` fields, refuses an `impl` of gdblood's trait
for a type of the rules in the package of the game, and two games with the same rules would both write that one. So the
command writes the code there, against `gdblood_state`: a trait, a derive and a `SavedValue`, which knows numbers, text, lists
and fields and nothing of Godot. In the state of a class, `save_plain_part` and `load_plain_part` turn it into Godot's values and
back (`plain_parts.blood`), so a type is saved the same way in either kind of package.

Both derives write the same code, from `state_deriver.blood` in `gdblood_state`. It calls functions by name, and each derive
lists its own.

### Why `gdblood_sys` keeps a small C11 dispatch file

Godot exposes its GDExtension API as 179 runtime function pointers returned by
`GDExtensionInterfaceGetProcAddress`, and passes 23-field structs such as
`GDExtensionClassCreationInfo6` across the C boundary.

In Blood `0.0.30`:

1. `@export` functions may only list `extern service`s without `@indirect` in
   their `needs` row, and `std.ffi.CFn<F>` exposes no call operation.
2. Blood cannot take raw function-pointer addresses of `@export` or `@c_fn`
   symbols inside Blood code to populate C callback tables (`service_wiring`
   rejects referencing them as function values).
3. Blood has no mutable globals or user-facing thread-local storage for holding
   the runtime function-pointer table returned by `get_proc_address`.
4. `blood build <pkg> --emit cdylib` only emits `@export` symbols from `<pkg>`
   itself, and a dependency's are left out without a message. (A namespace as the
   target takes them from every package, but then two games in one workspace cannot
   each have their own entry.) Plain Blood `pub fn`s cannot
   `provide { std.Unsafe }` outside `std`/compiler roots.
5. Blood package manifests restrict `include_dirs` to files inside the
   declaring package directory, so `pkg/gdblood_sys/godot_headers/` carries a
   verbatim copy of `third_party/godot/4.7-stable/gdextension_interface.h`.

Pure-Blood `@repr(C)` mirrors of Godot's core ABI structs live in
`pkg/gdblood_sys/gdextension_abi.blood` (`GdExtensionCallError`,
`GdExtensionInstanceBindingCallbacks`, `GdExtensionPropertyInfo`,
`GdExtensionClassCreationInfo6`, `GdExtensionClassMethodInfo`,
`GdExtensionMethodInfo`, `GdExtensionInitialization`,
`GdExtensionGodotVersion2`, and `MethodArgumentMetadata`). Both Blood unit tests
(`std.mem.size_of` / `align_of`) and C11 `_Static_assert`s in
`pkg/gdblood_sys/gdextension_dispatch.c` lock those layouts against Godot's
official header.

Compiling `pkg/gdblood_sys/gdextension_dispatch.c` against Godot's official
header guarantees exact struct layout, padding, and calling conventions while
keeping zero C++, zero `godot-cpp`, and zero game logic in C. It also hosts
the alignment-safe `memcpy` slot/deref accessors because Blood `0.0.30` does
not yet emit dependency `@export`s in downstream `cdylib` builds or permit
`provide { std.Unsafe }` inside ordinary library functions.

### Pointer aliasing and `cdylib` entry points

Blood `cdylib` builds enforce two strict contracts at the C boundary:

- **Symbol visibility:** A linker version script hides all non-`@export`
  symbols, and a library keeps only the `@export`s of the package it is built
  from. So `gdblood_library_init`, `gdblood_dispatch` and `gdblood_background`
  cannot live in gdblood: the `gdblood` command writes them into each game, and the
  game's `ffi` block has to allow them. The C layer finds the last two through weak symbols.
- **Non-null / disjoint parameters:** Generated `@export` wrappers trap
  (`assertion_failed`) if non-optional pointer parameters receive `NULL` or
  alias a writable parameter. `gdblood_dispatch` takes only integers, so Godot's
  nullable callback pointers never reach an export; C keeps them in the current
  call frame.
- **Null through an `extern service`:** Blood also assumes that a plain `Ptr` or
  `MutPtr` passed to or returned from C is never null. Breaking that traps, or in
  an optimized build silently removes null checks, so `is_null()` returns `false`
  for a null pointer. Every `GdExtensionDispatch` parameter or result that can be
  null is therefore an `Option`.

### Calls that come back

Godot calls into Blood while a Blood call is still running: `add_child` runs
`_ready`, and setting a property can run `_draw` or a signal handler. Arguments
are staged in thread-local storage, so `ptrcall_*` and `emit_signal_commit` move
them to the C stack before calling Godot.

### Instance state without `std.Unsafe`

Blood forbids mutable globals and restricts `std.Unsafe` to `std`/compiler
realms. A class is an ordinary struct whose state lives in either a **per-cell
C11 seqlock plain-state slab** (`<= 16 u64` words / `128 B`) or a **`std.hot`
box** (for larger or non-plain states), with zero `std.Unsafe` anywhere in
`pkg/gdblood/`:

- **Per-cell C11 seqlock plain-state slab (`<= 128 B`).** A state whose fields
  are only numbers, handles, and plain value math types (no heap allocations, no
  objects beyond `node`, no `Run`, and no `Frozen`) that packs into at most
  `16 u64` words (`128 B`) via `@inline(always)` `PlainPack`
  (`pkg/gdblood/plain_pack.blood`) is stored inline inside a never-unmapped
  per-cell C11 slab in `pkg/gdblood_sys/gdextension_dispatch.c`
  (`gdblood_plain_cell`, tagged by `GDBLOOD_PLAIN_HANDLE_BIT`). This bypasses
  `std.hot`'s keyed-handle lookup on every tick, read, and edit while keeping
  full trap isolation, thread safety, and live-reload serialization:
  - Readers copy words through a lock-free C11 seqlock (`seq` even/odd checks)
    with zero heap allocation and no lock acquisition.
  - Writers and short C transitions serialize with CAS on `editor` (holding the
    editing thread's id during an open `edit`, or `GDBLOOD_PLAIN_LOCK_BIT`
    during short atomic C operations).
  - For plain-state `State._process` / `State._physics_process` callbacks,
    `gdblood_dispatch_tick` pre-loads the cell's packed words in C before calling
    Blood and commits the updated words back on return.
- **Fallback to `std.hot` boxes (larger or non-plain states).** Every state that
  exceeds `16 u64` words or holds heap-owning fields (such as `str`, `Vec`,
  `Map`, `Run`, or `Frozen`) lives in a `std.hot` box:
  - Blood allows 65,535 boxes in a library, and only one thread at a time can
    have a box open. So an object has a box to itself until a library has 32,768
    of them. After that, new boxes are for a block of 8 objects of a class, and
    later for up to 4,096, which leaves room for several times the 16.8 million
    objects Godot can have. Nothing is ever moved. C chooses the cell
    (`gdblood_take_cell`), as it knows which are free, and gives objects that
    are made one after the other cells in different boxes, because those are
    often worked on at the same time.
  - An empty block is freed, except one for each class.
  - A `std.hot` cell holds either a `Shared` of the struct or, for small
    non-packed plain states (`keeps_plain`), a one-element `Vec` in the cell so
    copying neither allocates nor traps. Every other state lives in a `Shared`:
    `read` takes a second reference to it and `edit` works on a copy that
    replaces it at the end. A trap with the box open would leave it closed for
    good, with every object in it, and other threads wait for it. So nothing
    allocates, drops, runs an author's code or makes a non-plain copy while a
    box is open: it is only open to move a state in or out, copy a plain state,
    count a reference, or look at a number.
- On create, C constructs the engine object and asks Blood to fill its cell. If
  Blood refuses, C destroys the object again.
- A method receives the object, a `ClickCounter`. It holds an `ObjectPlace`: the
  handle of the slab or box, the cell, and the object's id. The handle carries a
  generation/tag and type, so a stale or foreign one is rejected. The cell knows
  the id of its object, so the place of a freed object does not fit the next one
  in that cell.
- Each class's `std.hot.BoxKey` is stored as a generated constant (`ClassState.box_key()`), because computing the key
  at run time takes longer than the rest of a small `edit`.
- The cell also names the thread that is editing. That tells a call back into an open `edit` (an error)
  from another thread's turn (wait). A waiting thread looks 200 times, then sleeps 0.1 ms between looks,
  and traps after five seconds, since the two may be waiting for each other.
- `edit` on non-plain states times its copy. Reading the clock twice costs as much as a small `edit`, so an object's
  first copy is timed and then every 16th copy until one is at least 10 µs, after which every copy is timed while it
  stays long. C adds up the copies over 10 µs of each class and warns once when they take 10 ms
  of a second. That is the time the thread ran, so a busy machine does not count against an author. As that
  clock is slow to read, it is used only for 100 ms after a copy that looked long, on any thread.
- Copies inside an expression never pass there. `silent_copies.blood` in the command finds them in the text: Blood `0.0.30` lends a place to a
  plain `let`, but copies it when an `if`, a `match`, `??`, a `catch` or a `loop` hands it on. Where a value of its own is needed, Blood
  refuses a borrowed one, unless another branch makes a new value; then the command looks at what the code does with it. So such a copy is
  waste, and a warning needs no size and no count. Measuring them in the tests was the other choice. Blood's record of allocations keeps six
  callers, and with structs in lists in structs the author's line is not among them; and it only sees what runs.
- C keeps the objects each thread is editing. After a trap it asks Blood to end those edits, adds what
  became of the values to the error, and it lets every engine call made inside `edit` be reported.
- The type of the object and the methods for single fields are written by the `gdblood` command. All of these methods
  need `gdblood.Godot`, also those that never call it, so that a function on the state alone cannot depend on an
  object. A change of a field that may hold a resource lists the resources of the object again, so that C can take the reference. A mistake is a trap
  and not a logged error, also after the object was freed. The text of that trap travels in a box, whose handle is the
  wrong index in the trap's message.
- A method that changes a field takes the state out, closes the box, makes the change, and puts the state back. It
  needs no copy, unless a `read` is looking at the state. Running out of memory is a trap in the middle of that, and C
  is not told of each change, to keep them cheap. So the change runs under a `Mutex` of the cell, which
  Blood marks as poisoned by a trap. Whoever wants the object next sees that and puts the class's defaults in the cell,
  as after `edit_in_place`. After a trap for lack of memory, and only then, C asks each box which object that is, and
  names it in the error.
- A push to a full list does not get that far: it puts the state back, gets the memory, and tries again. Adding
  to a map does not, so it can still cost the object its values.
- C has a record for each object. It attaches that to the object as an
  instance binding, which is how `Counter.new` and `Counter.downcast` find the cell of an object they were given.
  Records are used again and never freed, because another thread may still be reading one.
- On free, Blood drops its reference to the struct. A closure that still runs drops its own when it ends.
- **The copy of an `edit` that trapped is never given back.** It lies in the stack that the trap left. The author's code may have moved
  a field out of it, into a `Frozen` or another object, so to drop it could free that a second time. Blood does the same with a `Mutex` that
  a trap poisoned.
- **The reference of a `read` that trapped is given back.** The state it counted is still whole in its cell. Left alone, the next change
  would copy the state, and the old one would stay for ever. After the outermost callback that trapped, or after the frame if others still
  run, C asks each block of objects for this. Only then is each reference to a state known: one of the cell, and one for `was`.
- A trap in `edit_in_place`, which makes no copy, puts the class's defaults in the box.
- An engine handle is Godot's instance id, not a pointer. C looks the object up on every call, so a
  freed one is reported instead of touched, and an id is never reused for another object.
- After `edit`, Blood lists the ids of the `RefCounted` objects in the struct, and C compares them
  with the references in that object's record. C owns the references because Blood has no destructor
  and a trap skips cleanup. A class whose fields cannot hold an object skips this.
- C counts live objects and warns at unload if any were never freed.

### Functions that take a closure

`me.edit() { .. }` is written into the caller: `edit` and `edit_in_place` are `@inline(always)` and call the closure
themselves, between `begin_edit` and `end_edit`. Historically, through Blood `0.0.26`, a closure counted as new when it
or something before it in the same function changed, forcing a full program re-read (`3.6 GB` vs `1.6 GB` with inlining
on 300 classes; `2.4 GB` vs `0.7 GB` in `big_game_test.sh` once Blood `0.0.27`+ began preserving its build plan).

Even though incremental builds no longer require it for memory, keeping `@inline(always)` on `edit` and `edit_in_place`
in Blood `0.0.30` still lets closures move owned outer values into state
(`me.edit() { mut s => s.packed.push(move surface) }`), which a non-inlined closure refuses with `moved_read_param`.
Likewise, `read` and `Frozen.read` call the closure directly because handing a closure on through another helper brings
rebuild overhead back, and `read` cannot take the state out as `edit_in_place` does because an engine call inside `read`
may re-enter and read the same object. Because `std.sync.Shared.with` is not `@inline` in Blood `0.0.30`, `block_expand`
cannot expand `Frozen.read` inside an expanded `edit`/`edit_in_place` when its closure captures `mut s`.
`Frozen.read_with(mut s) { v, mut s => .. }` passes `mut s` explicitly through `Shared.with` so authors can read any
number of `Frozen` values inside `edit` or `edit_in_place` without moving the `read` outside or giving up outer `move`
captures.

`check` is another matter: it compiles nothing, so it can afford an `edit` that is a function of its own. It keeps a second copy of the
game's Blood files in `.gdblood/edit_check`, in which `edit` is not inlined and asks for `std.tasks.Tasks`. Blood takes a closure for such
a function for work on another thread, and refuses the engine in it, through any number of helpers. The check refuses what the running
game would report, and no more. So whatever reaches no object of Godot's, such as `Frozen.new` and `other.load()`, asks for no engine in
the copy, and what a function of the author's names in its `needs` does not count: Blood finds out which of them reach the engine. For a
bundle of the author's with the engine in it, the copy has a second one without. What the check cannot see is that `other` is `me`, a
closure that a function hands on to `edit`, `me.edit { .. }` without its brackets, and a service of the author's whose layer reaches the
engine. The game reports those. It takes as long
as another check the first time, 10 seconds with 260 classes, and then less than half a second for a changed line. After a refusal it runs
again for each step of the longest chain of helpers, with only those changed that the refused call can lead to.

`build`, `run` and `watch` leave it out. They would keep and check a second copy of the game too, those 10 seconds in each fresh checkout
and half a second for each line that `watch` sees, for a mistake that the running game names with its line.

### Nodes of the scene

A field with `node: "Panel/Bar"` is filled when Godot sends `NOTIFICATION_POST_ENTER_TREE`, if the node is not ready yet.
So is one for a node with neither a path nor a default. Its node is the one with the field's name, without regard to `_` and capitals,
among the nodes whose `owner` is the object or the object's own owner: those that the scene's file names. So the command, which reads
only the file, and the running game agree. The derive cannot know which classes are nodes, so the command says that a `Texture2D` needs a default.
That is the last callback before `_ready`: Godot runs `_ready` first and only then sends an extension
`NOTIFICATION_READY`. The nodes below are ready by then. All nodes are looked up before the state is taken, because a call to the
engine could come back to it.

A derive does not know a field's line, so the `gdblood` command writes the lines into the list of members, for the errors.
The command also follows each path through the `.tscn` files (`scene_tree.blood`). Whatever a file does not tell, such as
a script that adds nodes, a binary scene or an unknown class, makes it say nothing.

### One dispatch export

`gdblood_sys_library_init` installs C forwarders that push a frame and call
`gdblood_dispatch(event, class_id, member, instance, object, cell)`. `gdblood.Extension` and
`gdblood.Members` list classes and methods as functions, because Blood has no
globals to keep a table in; a class or member's number is its place in the list.
Property accessors use the negative numbers. Nearly every callback is Godot calling a
member, so the `gdblood` command writes a second function for that, `godot_call`: a
`match` with one line of the list for each number. Its cost does not grow with the
number of classes or members. Errors and traps go to Godot's log under the name of the
class and member, and the failed call returns a zero of its declared type.

Blood compiles a generic function again for every class, and most classes have no exported fields and no nodes of the
scene. So only the entry of a class with exported fields goes on with `ext.properties`, and only that of one with nodes
with `ext.scene_fields`. For the same reason a closure in such a function, which is one more function for every class,
should be there once and not in two branches. And so what does not depend on the class is in types without it: `CellUser` has who
owns an object's cell and who changes it, and only `StateCell` around it is there for each class. `@inline(always)` changes nothing
about this: Blood still compiles such a function for each class before it puts it into others. Nor does a function in place of a closure,
because Blood wraps it in one wherever it is given to a generic function.

Blood refuses a function in which it has to expand more than 256 inlined functions that
take a closure, and each line of these lists is one. So the command writes a list of more
than 200 members as several functions, which count on from each other.

Classes are listed in functions of 16, `classes0`, `classes1` and so on. After a new field in one class, Blood looks again
at the whole function that lists it, and that time grows faster than the square of its length.
With 240 classes in functions of 200 it was half of a build.

A notification is an event of its own. C asks for it only when the class listed
`m.notification`, since Godot sends many that no one needs.

### Background jobs

`gdblood_background(request, function, job, box)` runs the functions marked `@background`. Only an export can provide a
service, and this one provides everything but `gdblood.Godot`. That is the whole reason why a job
cannot reach the scene: Blood refuses the export if any of its jobs needs the engine.

- **Who owns what.** The C layer keeps the jobs in the order they came. Up to 16 OS threads take them from there and
  end when none waits. If jobs wait and none could begin for a second, one more thread is allowed until fewer
  than 16 run again. So jobs that never end cannot block the rest, and an author need not know the number or say which
  kind a job is. `par_map` uses Blood's own pool, which starts with the first use and lasts as long as the process.
  Both are Blood's. The list is in C because Blood has no globals.
- **Priority.** Blood has no option for it, and starts the threads of `par_map` itself. So `thread_priority.c` defines the
  `pthread_create` that Blood's code calls, hidden from everything outside the library, and each new thread lowers itself. It does
  so in all of them, because a thread otherwise gets the priority of the one that started it, and which one starts the pool is chance.
  It is nice 10 and not 19 because of a `par_map` in a method, which a frame waits for. `blood test` and the command run without Godot,
  and nothing is lowered there.
- **No objects.** The `gdblood` command writes a struct with each job's input and result, and derives `JobValues` for
  it. That deriver looks through the types and refuses an engine object at any depth. It runs only because the entry
  names the struct.
- **`move` arguments.** What a method or handler gets is a copy that gdblood made of Godot's value, and nobody else has it.
  So the function may take it by `move`. A handler of a Blood signal gets a struct that is lent.
- **`move result`.** Godot carries the number of the result's box, and `job_handler` takes the value out.
- **Frozen values** are in boxes of their own. Blood has no destructors, so an object's
  fields are counted in C with its resources, and so is what each job was lent, from its start until it is off the list.
  A value that neither a field nor a job has is dropped between two frames, when no callback
  runs on any thread. Only Blood code that knows the type can drop a box, so each class is asked, then the jobs.
  An error jumps past the end of `read`, so the reference that this took is never given back. No Blood code can do that
  later. But when no field, job or callback has the value any more, C knows that the box has the only reference that
  counts. If there was an error in the value's time, C asks for `mend_frozen`, before the value goes or an object with it is
  saved. That corrects Blood's own counter, which is in memory just before the value, if the right number is there.
- **One place to cross.** The input goes in through `gdblood_sys_job_start`. The result comes out in
  `gdblood_answer_job`, on the main thread, after a frame (`frame_func` of Godot's main loop callbacks). Both are boxes of
  `std.hot`, so Godot never sees the value. Progress and cancelling are atomics beside them. A recorder has to
  look nowhere else, and a job's number is a hash of its name, the same in every build.
- **Every end is the same.** The job's thread writes the result or the error, then the state `HAS_ENDED`, both under
  the lock that the main thread reads them with. If the object is gone, the result is dropped by the job's own
  function, which knows its type.
- **A job's place is its field.** After each change of a state with fields of the type `Run`, `gdblood_sys_job_fields` gets
  what they have. A job that was in one and is in none now is cancelled and marked `is_let_go`. `gdblood_answer_job`
  looks at that last, on the main thread, so it does not matter how far the job had come.
- **Unloading** cancels all jobs, waits up to five seconds, and lets the objects that are left hear of it. A job that
  goes on is named in the log, and keeps its thread and its record. The library stays mapped, and nothing of Godot's is
  in reach.

On Windows this was not tried. Blood starts the threads there too, and the C part uses C11 atomics only. But the
library has to stay loaded while such a job goes on, which `library_builds.c` sees to on Linux and macOS. It says how on Windows.
On the web, Blood cannot start a thread. A job would have to run inside the frame or in slices, which this design does
not do; there its handler gets `.Failed`.

### Waiting

`std.tasks` has fibers, but in native code they run to their end at once. Switching stacks in the C layer was not tried:
Blood ends a trap with a `longjmp`, which must not leave the stack it began on, and the web has no such
switch. Running the function on another thread and letting the main one wait would put engine calls on a thread that
Godot does not take for its main one. So a wait is a connection to a method by its name. That gives the right answer
for free when the object is freed or the library reloaded.

If Blood gets fibers in native code, `await` still needs an answer for a fiber whose object is freed while it waits: Blood has no
destructors, and drops nothing that a stack still holds.

### What `needs` on traits would give

A trait for the states says how a hit changes a `Barrel`, but not how a broken one leaves the scene. That is in each class's
own `hit`, which repeats the order of the steps: `edit`, `flash`, and then its own end. With
`fn end(me: Self) needs { gdblood.Godot }` in a trait for the objects, that would be written once for all of them. A derive could
also list a class's methods without the export having to name each one.

It would not give a list of different things that can be hit. For that, Blood would need values of different types behind
one trait.

### The `gdblood` command

`pkg/gdblood_cli` is a program in Blood and a workspace of its own, so that games do not load it. The script
`gdblood` compiles it when it is missing or out of date.

- **What it writes.** It splits the source of every package a game uses into tokens and finds the marked
  functions and the fields of each class. In each package's `gdblood_generated/` it writes for each class
  `.._members.blood`, with the lists of members and the handler constants, and `.._fields.blood`, with the type
  of its objects and the methods for its fields. `.._state.blood` stands for a struct or an enum in the state of a class, and `.._jobs.blood` has the
  constants of the background jobs of a namespace. (In one file for all
  classes, a new method or field would move the lines of every class below it,
  and Blood would compile those again.) A game also gets `library_entry.blood`, the entry point of its library, which names the classes of
  the packages it uses. Every game has its own, so building one leaves the others alone.
- **Its own scanner.** `blood map` could have named the functions, but it is slow and refuses a file
  that uses a constant that is not written yet.
  `scripts/compare_lists_with_blood_map.py` checks that both find the same.
- **Types.** It copies a field's type as written, and only looks into it for two questions: is a copy cheap,
  and may it hold a resource? For a type it cannot find, the answer is the careful one. For gdblood's own
  types it reads gdblood's source, so there is no second list of them.
- **Unchanged files are not written again**, so an edit inside a function costs Blood nothing extra. For the
  same reason the lists name the author's file but not the line; the command adds the line to an error.
- **The author's comments** become pages of Godot's help in an XML file beside the editor's library, which the
  editor reads as it loads the library. Inside the library they would make each changed comment a slow build, and
  every game would carry them.
- **gdblood deletes and replaces only what it can show that it made**, because names and folders prove nothing: an export
  once deleted the author's project, since Godot takes an empty path for `res://`. Everything else it refuses, with the
  path and what to do. `scripts/own_files.sh`, `pkg/gdblood_cli/own_files.blood`, and the export plugin (`source_hash.gd`)
  each enforce this in one place:
  - A text file has the mark `Written by gdblood.` in its first line.
  - A library has notes beside it, `.made-from`, with its SHA-256 hash. They name the next one before it is written, so
    that a build stopped in between does not lose the proof.
  - **Embedded `GDBLOOD_OWNED_LIBRARY_V1` ownership marker:** every `gdblood`-compiled extension library also bakes a
    `__attribute__((used))` read-only sentinel (`gdblood_owned_library_marker`) into `pkg/gdblood_sys/gdextension_dispatch.c`,
    kept alive across `-fdata-sections -Wl,--gc-sections`, `-Wl,-dead_strip`, LTO, and `strip` via an exported accessor
    (`gdblood_owned_marker()`) and a `volatile` anchor referenced from `gdblood_sys_library_init`. When `.made-from` is
    missing or mismatched (for example after pulling a prebuilt `gdblood` library via `git pull`), all three layers
    (Blood, shell, and GDScript) fall back to a streaming 256 KB chunk scan with a 32-byte overlap (never loading large
    debug libraries whole into memory) to recognize `gdblood`-built libraries cleanly while still refusing unknown
    third-party libraries.
  - A folder whose files gdblood deletes has the list `.made-by-gdblood`. Only the files in it go, and the folder only if
    it is empty then. The list is written before the files.
  - The copy of the game in which `rename` tries the new name has that list too, but goes as a whole, because Blood
    writes there as well.
  - No part of the path below the workspace may be a link.
  - What Godot converted for exports cannot have our list. There the place is the proof, and the names Godot gives.
- **Play waits for the build (with a first-launch progress banner).** Godot asks a plugin's `_build()` before it plays
  any scene, and takes the answer at once. If the plugin said no and played later, Godot would print an error for each
  build, and no plugin can learn which scene, arguments, or device somebody wanted. So `_build()` keeps Godot waiting,
  and `running_build.gd` draws a notice, streams progress via its `on_progress` callback, and reads window events
  meanwhile (only Esc, Cancel, and closing the window count). In the GUI editor, `FirstLaunchBanner` in
  `export_plugin.gd` (strictly guarded by non-headless + `_has_editor_node()` and defensive against `@tool` hot-reload
  field resets) displays live step status (`Step 1/2: Checking GDBlood & Blood toolchain…`, `Step 2/2: Compiling Blood
  extension…`), elapsed time, log tail, and a Cancel button in the toolbar during initial toolchain probing and first
  compile. Returning focus to the editor also starts a background build ahead of Play; gdblood serializes builds so Play
  waits for it and finds the library ready. The build ends with the editor, by `setpriv` on Linux; elsewhere `gdblood`
  gets the editor's PID with `--while`, and what it starts on Windows ends with it.
- **The library is made before the scenes open.** Godot starts its plugins between looking through the project and opening scenes.
  A library that is loaded there gives scenes their real classes. Autoloads were read before that, so the
  plugin has them read again, closes the red script-load popups for repaired scripts, and clears Godot's errors about the missing classes from Output. An outdated library is
  replaced at the same moment (compared by SHA-256). A Godot without a window only gets one that is missing: commands have built already.
- **`scene_guard.gd` and `scene_merge.gd` keep scenes from losing values or edits.** Godot puts a stand-in in place of a class it does not know, and saves it without its nodes,
  resources and connections, also by itself before it plays. The guard is a `ResourceFormatSaver` that Godot asks before its own. It
  steps in only if the file names a class or field that the editor does not know, and the editor's library is not
  that of the present source. For text files (`.tscn`, `.tres`), `scene_merge.gd` does a three-way merge between the file on disk,
  what Godot produces when re-saving it unedited, and the newly saved edits, putting back dropped values while keeping the author's edits.
  Where merging is not possible (binary `.scn`/`.res` files, conflicting edits, or moved nodes referenced by dropped `NodePath`s or connections),
  the original file stays untouched, the editor's version is written to `NAME.your-edits.EXT`, and `_get_unsaved_status` plus `.godot/gdblood_copies.cfg`
  warn on close and on the next editor start. A class that was deleted for good stops nothing after a build and a restart.
- **An export builds its own library.** The plugin in `starter/godot/addons/gdblood` runs `gdblood build --to FILE` in
  Godot's `_export_begin`, which the editor's window and `--export-release` both reach. A command of ours that exports
  would leave the window out. It is GDScript, because the extension is what may be missing or outdated.
  So a plain `gdblood build` makes the editor's library only, not both. A project where the plugin is off
  still gets both, or it would ship an old library without a word.
- **An export needs the editor's library to be up to date and loaded.** Godot loads each scene, packs it again and keeps the
  result in `.godot/exported` until the scene's file changes. A value whose field the library lacks is lost there for
  good. Godot does not ask whether a class has changed, so the plugin notes in `.gdblood` which library converted
  them, and deletes them when it is another. It asks for the whole library to be the same, since nothing tells whether an
  edit changed a field.
- **An export uses a library of its own**, in `.gdblood/export`, because any other command may replace the one in the
  project between the check and Godot's copy, even with a debug build. Godot's plugin for extensions always names the one in
  the project, and nothing can take that back. But Godot copies in the order in which files are named, and asks its own
  plugins first. So ours names its file for the same `.gdextension` file and overwrites the other. It compares
  the result afterwards, also inside a zip, because another plugin may add a library later. It deletes nothing, since the
  target may hold files of someone else: a wrong library, or the zip it is in, only gets another name.
- **Two games in one Godot project cannot have libraries with one file name.** Godot puts all libraries of an export
  into one folder, and the later would replace the earlier without a word. `gdblood build` and the plugin both refuse.
- **One rule says whether a library is up to date, in two programs.** `source_hash.blood` and `library_source.blood` have it for builds and
  for Play, `scripts/library_source.sh` for exports on Linux. A test asks both, because they may not disagree. A changed file is one with other content: time and Windows line endings do not count. It hashes every file in the workspace's packages and in gdblood's `pkg`, and the script that makes the table of lines, but nothing that a build writes, and
  compares that and Blood's version with the notes beside the library. The shell script is there because it has to
  answer where there is no Blood too, and on Linux Blood builds the command. Windows and macOS get the command ready-made, and have
  no use for the script.
- **Godot lets no plugin stop an export**, so after a failed build the plugin names a library that does not exist. Godot
  copies the plugin's libraries before the extension's, and stops at the first it cannot copy. An export of only a pack
  copies none, and Godot ignores a plugin's errors, so on the command line the plugin also sets the exit code. It defers
  `SceneTree.quit(1)`, which then runs after Godot's own `quit(0)`.
- **gdblood is trimmed, and the game is not copied.** The command writes gdblood's three packages into the game's
  workspace, `.gdblood/engine`, with only the engine classes that the source names, and those that these name, in turn. The starter gets 102 of 954.
  Each has all methods of its own. An enum has a file of its own: `RenderingDevice.DataFormat`
  is in the methods of textures, and would bring all of `RenderingDevice`. They are members like the author's own packages, so a build, `blood check`,
  `blood test` and an editor share the author's files and one `package.lock`, and errors and debug information name the file
  the author wrote. Blood reads every file again whenever a definition is added, so the classes left out save most of the
  time a build of a small game takes, and most of the memory. The choice goes by names alone: too much may be kept, but nothing the source
  names is missing. `generated/class_names.tsv` says which file has a name.
  `text_files.blood` and its two classes are always there, since nearly every game saves something, and they cost a
  check of a new game 0.05 seconds at most.
- **An inherited method comes once its name occurs in the code**, then for every class in the engine that inherits it. The same
  goes for `on_<signal>`. Two thirds of the bindings are such copies. The choice goes by name alone, because the command does not know
  types. About 120 names are there from the start (`INHERITED_FROM_THE_START`), and `generated/inherited_names.txt` in the
  engine remembers the rest.
- **The engine only grows while the author works.** A class or an inherited method stays when no code names it any more, until `generate --clean`.
  Otherwise every switch between two versions of a file would change the engine under a running `blood check`, which then blames
  correct code. A build leaves out what the game does not use: the library is the same to the byte. With 40 more classes and what
  they name, a check after an edit takes 1.4 instead of 0.8 seconds of CPU time, and 480 instead of 350 MB.
- **A new class can cost a whole check, once.** Blood `0.0.30` checks everything again when too much is new at the same time: more
  than 512 constants or generic functions, about 410 methods, or about 148 small enums with what they derive. In a game of 60
  classes that takes about 30 seconds of CPU time for the check and 35 for the build. Without the unused copies a first
  `RayCast2D` costs 1.4 and 3.4 seconds, like any other change. Some classes bring many others. Twelve of those are there from
  the start (`CLASSES_FROM_THE_START`), so that the first body, mesh, animation or scroll container of a game stays below, and
  a test weighs that. They cost a small game about 0.1 seconds in each check. `TextEdit` is too large by itself. A new inherited
  name brings one definition for each class that inherits it. With 259 engine classes, one name at a time is cheap and five
  at once cost a whole check.
- **One command at a time writes these files (`.gdblood/turn`), with auto-bootstrap and K2 contention recovery:**
  - All CLI commands that generate files or invoke Blood serialize per workspace through a unified re-entrant OS file
    lock on `.gdblood/turn` (`pkg/gdblood_cli/one_at_a_time.blood::in_turn`), with `.gdblood/turn-holder` recording the
    holder's PID, monotonic start timestamp, and command so waiting commands report who holds the turn and nested helpers
    in the same process never self-deadlock. Each generated file appears atomically, and new classes are written before
    the list of absent ones so Blood always finds a class in one of the two.
  - Inside fresh clones and git worktrees where `.gdblood/engine` does not exist yet, `check`, `test`, `build`, `play`,
    and `game` auto-bootstrap `.gdblood/engine` on demand under `in_turn`
    (`pkg/gdblood_cli/engine_packages.blood::auto_bootstrap_engine_if_needed` / `ensure_engine_bootstrapped`), skipping
    non-Blood Godot projects and pure `--rules` workspaces silently.
  - When Blood `0.0.30`'s K2 store reports transient contention (superseded owner/selection/test run, `K2 form
    unavailable`, or zero tests executed despite test functions existing), `extension_library.blood`,
    `check_command.blood`, and `main.blood` automatically retry with short jittered backoff (`sleep_k2_backoff`). If
    contention persists after retries, `gdblood` exits with code `2` and a clear diagnosis (`K2_CONTENTION_DIAGNOSIS`)
    naming the store contention instead of a false pass or opaque compiler error.
- **What that costs.** Blood by itself does not know a class that is named for the first time. The command always
  writes the packages before it calls Blood, so only a plain `blood check` or an editor can see that, until the next
  `generate` or build. Blood's error then says `did you mean gdblood.run_gdblood_generate.Timer`, because the
  package declares the classes it lacks in a namespace of that name. Otherwise Blood would suggest `std.time.Timer`. After
  the command has written the packages, the same hint can only mean a misspelled class, so it shows `gdblood.Timer`.
  `gdblood docs` reads all of Godot's classes, in the copy of gdblood, and never those in the workspace.
- **Builds have a store of their own** in Blood's cache, `--slot gdblood`. In one store, Blood ends a command when
  another starts after a change: a build of `watch` and the author's `blood test` would stop each other with
  `source was superseded by a newer owner`. `gdblood test` uses the author's store, and starts over when that happens. The price is one more check, and disk. The compiled objects are shared.
- **`BLOOD_DB` is not passed on.** It names one store for every folder, and Blood refuses to use another folder's.
- **An old file is deleted** when nothing writes it any more.
- **`rename` lets Blood say what a name means.** A class goes through `blood rewrite`, in a copy of the workspace that
  is only there meanwhile, `.gdblood/rename`. That has no rule for a field, so the copy gets the new declaration, and
  each use that `blood check` then refuses gets the new name, until nothing is refused. In scenes a word changes only
  where the format says it is the class or its property. Scripts do not say what `x.health` belongs to, so those lines
  are listed, and so are those of a node whose scene is not found. Every file has to be committed to git first, and all
  are written or none.
- **`.gdblood/names.tsv` remembers every class and exported field** that the code had, until no scene uses it. A build
  warns of those that are gone. The scenes alone would not tell: an unknown class may be another extension's. For
  `check` they are errors, and what Godot says about the same line when it opens the scene is added to them, not repeated.
- **Blood's errors get a second line** when they are about a generated file, or about a method that `me` does
  not have.
- **A file saved during a build** may have been read by the command before the change and by Blood after it.
  That build is thrown away and starts over.
- **A file it cannot split** is left to Blood, whose error is better, and the lists stay as they were.
- **The library is replaced in one step**, after a good build, and only if it differs. A running game or
  editor keeps the one it has loaded.

### The author's lines in errors

Blood names the line of a trap, and cannot ask for the line of a caller, so an error found in gdblood or in Godot
would name no line of the author's. The stack has it.

- `author_lines_linux.c` takes stacks and turns them into lines. It is the one place for that, whoever has a stack to
  explain. A debug build asks `addr2line`, once for each address.
- **A debug build is optimized a little**, with `blood build --dev --opt 1`. A function inside another then has no step of its own on
  the stack, but the symbols know it, and an error names it too. `build --for-debugger` leaves the option out. Blood compiles
  the C code without optimization in both, so C sees a release build by `__OPTIMIZE__`; Blood passes on no other sign of it.
- **A release build has a table** of the author's lines at every call, because a player has no `addr2line`, and symbols are five
  times as large as the library. `scripts/author_lines_table.sh` makes it from a build with symbols, which it then takes away.
  It is behind the end of the file, where the system's loader does not look, so it needs no program to put it there and
  the hash of the source is there even without binutils.
- **The function of a line** comes from the command, which knows where each starts and also puts that behind a debug build. Blood puts small functions into others before the
  compiler sees them, so the symbols often name the one around it.
- **Clang joins equal calls** of a function, and the one that is left has no line. `set_text` in two branches of a `match` is enough,
  and Blood may have put one of them there from another function. So a build goes through
  `scripts/lines-clang`, which gives every function the attribute `nomerge`. This made a small library 1.5 % larger and one
  full of equal calls 5.5 %. If a call is joined all the same, the error names only the class.
- **Optimization at link time (LTO)** is Blood's default for release libraries, and Blood leaves it out without a word when it finds no
  `ld.lld` or when the compiler's file name does not look like Clang's: `clang`, `clang-*`, `*-clang` or `*-clang-*`. Hence the script's
  name. It puts a symbol into the library when Blood does ask for LTO; `gdblood build` looks for that before it takes the symbols away, and
  says so if it is missing. An `ld.lld` older than Clang cannot read what Clang writes, and the build would fail, so
  then `gdblood` sets `BLOOD_LTO=off`. Blood still links with that `ld.lld`, which was tried with a stand-in only.
- **Blood `0.0.30` calls a closure through a function without lines.** Clang puts the closure into that function when both are in one file,
  and then the closure and the rule in it have no lines either. The same script gives that function a place, which changes no code.
- **A function whose last step is a call** gives up its place on the stack to the called one. A debug build forbids that, by the same
  script. A release build does not, so the function is missing in the backtrace.
- **A second folder with the same code** would compile all of it again, because Blood `0.0.30` writes the workspace's path into the debug
  information of every file, and so into the key of its own store. The script takes the path out for a debug build and keeps the
  objects under a hash of the code, the options, Clang's version and path, and itself. A build for a debugger keeps the path,
  and a release build with link-time optimization is another case. When Blood no longer names the path, this store can go.
- **The table names the source**, not the commit: the commit of a build is not known before it is made, and an export may
  come from changes that are in none. `library_source.sh find` compares the hash with that of each commit. So a release
  library is a new one after every change of the source, even of a comment.
- **An error found in C or in Godot** still has its stack. **A trap** has unwound by the time C hears of it, so that
  file defines the `_longjmp` with which Blood unwinds, and keeps the stack on the way. It follows frame pointers, which
  end at Godot's code; from there on `backtrace` gives the rest, since those callers are still running.
- **A trap in a `par_map` closure** ends on Blood's thread. The one that waits for it traps again, with a message that has no place
  in Blood `0.0.30`. So the same `_longjmp` also keeps the message and the stack of each trap, and whoever reports the second one
  looks for the first among those since its call or job began. Nothing says which of them it was, so different places are all named.
  `thread_traps.c` keeps them. On Windows and macOS it stands in front of the jump itself, and keeps the message without a stack.
- **A crash or a stack overflow** ends an exported game without a word from Godot, so `crash_log_linux.c` handles the signal, in
  release builds on x86_64. Everything it needs is made beforehand: a stack for each thread that runs Blood, the open log,
  the table. It asks only for what POSIX allows in a signal handler, so it follows frame pointers and not `backtrace`, and
  cannot name lines when the crash is in Godot's code, which has none. It does nothing where somebody handles the signal
  already. .NET comes later and is asked first, so its null exceptions never get here, and an overflow of its main
  thread comes as an `abort` or as a crash in its own code.
- **Whose code it is** says the symbol, which starts with the package. A path or a class name alone would mistake
  one thing for another, and a wrong line is worse than none.
- **An `addr2line` that does not answer** within 3 s is stopped, and none is started again until the game ends.
- **Godot prints and hands out** a backtrace for each script language, so a running game gets one named Blood that
  answers where Blood code is and does nothing else.
- The library is held open from the start. After a rebuild, another file with other lines is at its path.
- Another Blood may unwind in another way. Then errors name only the class and method, and `author_lines_test.gd` fails.

### Looking at a running game

A debug build started with `GDBLOOD_INSPECT=1` answers `object.get("gdblood_fields")` with a dictionary of every field,
exported or not, `object.get("gdblood_field:<name>")` with a one-entry dictionary for that field alone (or `{}` when
the struct has no such field), `object.get("gdblood_field_names")` with the field names without serializing any value,
and `object.get("gdblood_state_version")` with an O(1) per-cell integer counter incremented whenever the state is
written. It uses the code that saves an object's state for a reload: C asks as if the object were freed, and
`state_is_moving` tells Blood which inspection mode is requested and to drop nothing. That C code is left out of a
release build, like the lines above.

### Rules and `changed`

- **A rule gets a function around it.** For `Shop.State.buy(mut s, ..)` the command writes `Shop.buy(me, ..)`, which is an `edit`. It
  has the rule's own name, so that an author can call it as `me.buy(..)`, and so that a rule `set_fill` takes the place of the setter.
  The compiler refuses the engine in a rule because a rule has no `needs`. The command refuses `needs` there, and puts its own advice
  before Blood's `service_wiring` error, whose hint is to add them.
- **C counts the changes and decides when to show them** ("Showing what changed" in `gdextension_dispatch.c`). Blood tells it of each
  difference with the object's box open, so that no other thread can free the object meanwhile. That only counts and adds the object
  to a list. An object is in it once, so one that does not change costs nothing, however many there are.
- **A class without a `changed` has no code for all this.** What compares and tells is in functions that the command calls
  only for a class with one (`state_showing.blood`), after the same change that every class has. Questions like "does this class show?"
  inside the change itself are code for each class and field, which made the library of a big game 7% larger.
- **The list is shown from Godot's queue of deferred calls, and never inside a call.** Godot redraws and sorts its controls from
  the same queue. `changed` is the author's code, and an earlier design that ran it at the end of the call ran it wherever Godot happened
  to call: while a parent may not get a child, while the object is locked, and halfway through a reload. Now there is one
  moment for all changes, whoever made them.
- **Godot empties that queue several times a frame**: after a physics step, around `_process`, and after the timers and tweens, just
  before it draws. So "once a frame" is not enough, and the first change after each time asks for another go. `frame_pre_draw` is
  too late, since controls redraw from the queue, and the callback after each frame comes when it has been drawn.
- **What `changed` changes is shown in the same go**, new objects included, so no frame has half of it. An object that was already shown
  waits until all others have been. So a total that every object of a long chain changes is shown twice, and only what
  goes in a circle is shown eight times in every frame, where it stops until the next one. A `changed` that brings about the next go by a
  deferred call stops after a hundred.
- **What was changed last is shown next.** If every object of a chain changes in the same frame, in any order, each round halves the places
  from which there is something left to do: 300 objects take eight rounds. From front to back it would be one place less in each round.
- **An object at its limit is no mistake yet**, since a chain gets further in every frame. In the third frame running it is a circle.
  The error comes once, until a frame passes without it.
- **What other threads change is asked for once a frame**, or a busy one would keep Godot in its queue for ever.
- **The call in the queue goes to an object of gdblood's own by its id**, so one that is still there when the library is reloaded does
  nothing. If the queue is emptied while nothing can be shown, in a reload or in the frames of a modal dialog, the end of
  the frame asks again.
- **`was` is stored after `changed` returns.** Stored before, it would be a state that a trap kept off the screen.

**Whether a state differs** is found out by comparing (`state_comparing.blood`):

- **An `edit` has both states anyway**, the copy and the one it replaces, so comparing costs no memory. It stops at the first difference.
  A method for one field compares only that. `edit_in_place` has nothing to compare with.
- **An author's `Eq` is not asked.** One that only looks at an id would keep a change off the screen, and nobody would know why. An error
  in the other direction, showing once too often, cannot be seen. So whatever cannot be compared counts as changed, and floats are
  compared by their bits.
- **The code is made for each type**, like that for saving a state, and only for the types in the states of classes with a `changed`.

### Reloading in the editor

Godot reloads an extension by closing the library and opening the same path again. Each open object keeps
its engine half and gets a new struct through `recreate_instance_func`.

- `library_builds.c` never lets a build be unmapped. The first one holds itself open, so `dlopen` gives Godot
  that one again, and its entry symbol opens the new file under another spelling of the path and passes the
  call on. The usual way, unloading, is not safe with Blood `0.0.30`: a thread that ran the library crashes when
  it exits, and so does the thread pool behind `std.tasks`.
- The old build saves each struct as Godot frees it. The code for that is written by the derive
  `gdblood.StateCode` (`state_parts.blood`), once for each struct and enum in a state, and carries fields as engine values under their names, since the two builds share
  no types. Between the builds the values are in the metadata of the `Engine` singleton, which no scene saves.
- The new build fills all structs before the first call that could see one, on the main thread. It waits until
  every object has its struct, because objects refer to each other.
- The new build names its classes before it starts. For each one that is missing it registers a stand-in in C, with the old
  name, exported properties, defaults and signals, since Godot would make plain engine objects of the open ones. A stand-in
  holds the values it is given and does nothing else. It ends when a build has the class again.
- In the editor, objects of a class without `@tool` are Godot's placeholders. An extension cannot list them, and Godot gives
  them back only the values that the class has a property for. So a property that the new build lacks is registered all the
  same, for storage only, with its old default.
- Where a stand-in could not keep the values, the new build does not start and the old one goes on: a class with another
  engine base, a missing `@tool` class whose own code listed its properties, and a field that held an object of a missing
  class. For the last, the new build loads every saved state into a struct that it throws away, with those objects taken as
  gone (`GDBLOOD_EVENT_TRY`), and looks for each of them among the values that found no place.
- `free_instance` saves what the object's `StateCell` holds. An `edit` on another thread gets a second to end;
  after that the state from before it is saved, and what it still changes is lost, with a warning.
- The replaced build refuses every call from then on. Its boxes are freed, but its records of objects are kept,
  since another thread may still be reading one.

### A running game takes resource files

In a game that `gdblood watch` started, the library looks for changed `.tres` files between two frames.
`GDBLOOD_LIVE` in the environment turns that on, for the library that `GDBLOOD_LIVE_LIBRARY` names. The library removes
both, so that a game started by the game does not answer too.

- The command and the game talk through files in `.gdblood`, which each game of a workspace has for itself:
  `live-my_game` with the answer, which names the file it is about by its inode, `live-my_game-running` with the inode of
  the library that the game runs, and `live-my_game-resources` with the `.tres` files that changed (`live_answers.c`).
- **`watch` compares with what the game runs, never with what it built itself.** Another command can install the same
  build first, and then `watch` finds nothing new to build while the game runs the old one. So the game starts again
  unless it says that it runs the file whose source `watch` has read. After five such starts in a row, `watch` stops.
- Godot can load a file into the resource it has, but leaves what the file does not mention, though a default is never
  written, and undoes what the game has set. `live_resources.c` loads the old and the new file apart and gives the
  game's resource only the differences. The old one is the file as it was when Godot loaded it, which can be half of
  one: Godot takes `25` cut after the 2 for a 2.
- **So the library has to know of every load.** Looking at Godot's cache missed resources that were gone by the next
  frame, though a scene had its own copy of them. Godot has each `ResourceFormatLoader` try a file
  until one returns a resource. The library adds one in front that returns nothing, and keeps the text of each `.tres`
  file it is to load. Its `_recognize_path` cannot do that, since Godot calls it for `ResourceLoader.exists()` too.
  It does this only in a game that `watch` started, and looks at no file that the game does not load.

**Why a running game does not take new code.** We built that, for changes to code that the game had not run yet, and
dropped it. With 100 and 300 classes a restart takes 1.1 to 1.2 seconds beyond the build, and finding out what a change
affects takes one more Blood command, 0.9 to 1.4 seconds, so it saves no time. About 3 of 10 ordinary edits qualified at
best, and hardly ever the ones that somebody was looking at. And it lost state without saying so: after a changed comment, a
`Vec<Branch>` and a struct with a private field had their defaults again. Four reviews each found another way for the
screen to be wrong. A restart is always right.

### Why it works this way

**Methods get a handle, not the state.** Godot often calls an object back while that object is calling Godot.
`_ready` adds a child whose own `_ready` calls its parent, or a slider is set whose `value_changed` is connected to
the object. If a method held the state until it returned, those calls would have to be refused. So a method receives
the object and opens the state only for a moment, and signals arrive at once, as in GDScript and C#. We
decided against:

- **Lending the state back around each engine call**, as `base_mut()` in `godot-rust` does. Every engine line would
  need a wrapper, and whether a line without one is wrong depends on what a scene connects later.
- **Queueing the call** until the method ends. It cannot answer calls that return a value, and it changes the
  order of events without saying so.
- **A box for each field.** Blood allows 65,535 of them in a library.

A function that needs no engine can have the state, since nothing can call back meanwhile. That is a rule.

**Each class has a type of its own for its objects**, and not one `Instance<ClickCounter>` for all. Blood finds a
method and an `impl` by the first name of a type. With one name for every class, each `me.clicks()` in the game had to be
compared with every class, so the memory and the time of a build grew with the square of their number. The struct is
`ClickCounter.State` because the object is what an author writes most often, and what the name means in Godot. A trait
`ClassHandle` leads from the object to its state's name and place, so gdblood's own code is written once.

**Objects share boxes only when there are very many.** With a box for each object, a game could have no more than
65,535 of them. We decided against:

- **Blocks from the start.** Threads that work on objects of their own would wait for each other, because Blood
  opens a box for one thread at a time. A lock for each object inside the block does not help, since the box has to be
  opened to reach the lock.
- **One growing list for each class.** Every thread would wait for the same box, and the list is copied, with the box
  open, each time it outgrows its memory.
- **The state on the heap, with its address in C's record**, as `godot-cpp` and `godot-rust` do. Blood lets only
  the program's `main`, a test or an `@export` open `std.Unsafe`, and the field methods cannot declare that they
  need it. An address also cannot tell that its object is gone.

**`edit` works on a copy.** A trap skips all cleanup, and the old bytes have been overwritten by then. Going
back to the values from before the `edit` therefore needs a copy up front. The other choice, going back to the
defaults, would cost a player all the object had for one bad index. `edit_in_place` does that, for a state that is large
and changes often. The methods for single fields need neither, because no code of the author runs in them.

**A handler is a constant.** Godot connects a signal to a method name and accepts a name that does not exist. A
`gdblood.Handler<Roster, str>` ties the name to the class and its arguments, so a mistake does not compile. A
reference to the function would be shorter, but Blood cannot keep a function with `needs` in a value, and the connection has to
outlive the call. Values given with `with` are a third type of the constant, and Godot's `Callable.bindv` carries them.

**A command writes the lists.** Blood's traits are pure, so a trait method cannot call the engine. A derive sees the
struct but not the functions written for it. Lists kept by hand went wrong without an error: a method left out
compiled, and was missing in the game. The command can go when a derive can see functions. A derive cannot write the
field methods either: what it adds may be named after the class, but not after the fields.

**Each type in a state has code of its own.** The derive of a class can write functions only under names that are fixed
in advance, so it cannot write one for each struct it finds. It used to write the code in place, again for each way
that leads to a struct, and a career with four leagues of teams of players was more than Blood takes. So the command
writes a struct such as `League.GdbloodStateCode` for each of them, which has a derive of its own (`state_parts.blood`).
Types with parameters, such as `Option<Player>`, are still written out in place. So is a
`priv` struct of another namespace, which generated code cannot name. A type that leads back to itself is saved as deep as
Godot lets a value be nested, and the log says that a reload loses what is deeper.

**The box key is a generated constant.** For non-plain states stored in `std.hot`, each class's `std.hot.BoxKey` is
emitted as a generated constant (`ClassState.box_key()`), avoiding a per-call runtime hash. Small plain states
(`<= 16 u64` words) bypass `std.hot` altogether via the per-cell C11 seqlock slab described above.

### Caching and interning

To avoid locking and eliminate per-call allocations on hot paths:

- The generated bindings number their methods, and C keeps what Godot found in one table by number, for all
  threads. A call reads one slot. Only the first call of a method, and one Godot lacks, goes by name:
  `gdblood_sys_get_method_bind` caches `(class_name, method_name, hash) -> MethodBind*` in a hash table, which is
  read without a lock. Utility functions such as `print` and methods of value types such as `Vector2.rotated` are in
  that one. Both start anew with the extension.
- A call with plain values is one C function (`GodotCalls`): it finds the method, checks the object and calls.
  The arguments are its own locals, so nothing that Godot calls back can change them. Strings, arrays and
  Variants still go through the stage below.
- Each call checks that its object is alive, which asks Godot under a lock. An object calling itself, as in most
  `_process` methods, is checked without: its record holds its address, and an id that becomes 0 before Godot
  frees it. The id is read before and after the address, because the record may be given to a new object meanwhile.
  The mock tests run that in every order. As with Godot's own look-up, another thread can still free the object
  between the check and the call.
- Records of objects are used again but never freed, so a method that outlives its object reads a valid record.
- Names of signals and StringName arguments are kept for each thread (64 names). Others are made on each use.
- `gdblood_sys_name_lookups` counts what goes by name. `callback_checks` and the mock tests check that a repeated
  call adds nothing to it, and `check_invariants.py` that no binding for plain values goes back to the stage.
- A thread that ends frees the memory it kept, as long as the extension runs. After that it leaks: Godot may be
  gone, and a stopped build gives back its thread-local key, since a process has only 1,024 of them.

### Staged registration, signal emission, and generic `ptrcall`

To avoid constructing raw `const uint8_t **` and `const void **` arrays (or
taking stack field addresses) in Blood, `gdextension_dispatch.c` provides
`_Thread_local` staged begin/add/commit APIs for:

- ClassDB method registration (`method_spec_begin`, `method_spec_set_return_class`,
  `method_spec_add_arg[_ex]`, `method_spec_add_default_*`, `method_spec_commit`)
- ClassDB signal registration (`signal_spec_begin`, `signal_spec_add_arg`,
  `signal_spec_commit`)
- Signal emission (`emit_signal_begin`, `emit_signal_push_*`,
  `emit_signal_commit`), freeing any uncommitted `Variant`s when a new `begin`
  starts
- Generic `ptrcall` dispatch (`ptrcall_begin`, `ptrcall_push_*`,
  `ptrcall_commit_*`) plus `_Thread_local` return buffers (`last_f32`,
  `last_utf8_len`, `last_utf8_copy`) for multi-arg, static, `Vector2`,
  `Vector3`, `Color`, `String`, `StringName`, and `Object` methods

All staged buffers are bounded by `GDBLOOD_MAX_STAGED_ARGS` (`16`) and
`GDBLOOD_MAX_NAME_BYTES` (`128`); overflows and truncations record an error and
return `GDEXTENSION_CALL_ERROR_TOO_MANY_ARGUMENTS` from commit instead of
silently dropping data.

### Extended callbacks and ABI checks

- `gdblood_sys_init` validates every required proc address plus string
  destructors before returning `1`, and `_Static_assert` checks pin `float_64`
  type sizes (`String`, `StringName`, `Variant`, `Vector2`, `Vector3`, `Color`).
- `gdblood_sys_is_single_precision()` lets extensions verify the compiled ABI
  precision at init time.
- `gdblood_sys_register_class` leaves `create_instance_func` `NULL` for
  `is_virtual` and `is_abstract` classes.
- `gdblood_sys_set_extended_callbacks` wires optional `property_can_revert`,
  `property_get_revert`, `to_string`, `reference`, `unreference`, and
  `method_ptrcall` callbacks.

### Standalone C mock tests

`pkg/gdblood_sys/tests/dispatch_mock_test.c` mocks
`GDExtensionInterfaceGetProcAddress` so the C11 dispatch shim is tested under
ASan and UBSan without requiring a Godot binary. It stands in for an extension by
defining `gdblood_dispatch` itself.

### Real `.blood` Godot scripts (`ScriptLanguageExtension`)

A class marked `/// @script` (or `/// @script global`) is compiled into the game's
Blood library without registering a `ClassDB` type (`Extension.script_class`). Instead,
a small portable C11 GDExtension host (`pkg/gdblood_sys/blood_host.c` +
`pkg/gdblood_sys/blood_script_parse.c`, built into `addons/gdblood/bin/libblood_host` by
`gdblood build` / `scripts/build_blood_host.sh`) registers `BloodLanguage`, `BloodScript`,
`BloodLoader`, and `BloodSaver` with Godot:

- **Direct `.blood` parsing (no manifest):** `blood_script_parse.c` extracts the class
  name, base type, global flag, `@gdblood.Class(export ...)` properties and defaults
  (including nullable `Option<T>` / `.None` defaults), `@derive(Signal)` declarations, and
  methods with 1-based line numbers directly from each `.blood` file's source. Broken
  source mid-edit preserves the last known good metadata.
- **Behaviour bridge & live reload:** The game library publishes a versioned
  `gdblood_script_behaviour_t` table (`pkg/gdblood_sys/script_behaviour.h`) with a
  monotonic `generation` counter in `Engine` metadata (`gdblood_script_behaviour` /
  `gdblood_script_generation`), and withdraws it on deinit. `blood_host.c` tracks the
  active generation and invalidates per-script member caches under a recursive mutex so
  concurrent calls and editor live reloads never dereference stale pointers or poison the
  cache with a departing generation.
- **Independent script & node state:** Blood scripts bind to their owner Godot object
  under a dedicated token (`g_script_token`), separate from `ClassDB` Blood nodes.
  `changed()` tracking carries the `is_script` discriminator and `@steps` methods are
  scoped by class name (`__gdblood_steps_<Class>_<name>`), so attaching a Blood script to
  a Blood node type runs both independently without collision.
- **Portability & export hygiene:** File I/O uses `ClassDB.class_call_static` against
  `FileAccess` / `DirAccess` (no hardcoded method-bind hashes, full `.pck` support,
  non-ASCII path support) with atomic write-and-rename saves. `export_plugin.gd` strips
  `.blood` files to metadata-only headers on export and skips `gdblood_generated/`,
  `.gdblood/`, and `package.blood`, while registering `BloodColours` in the script editor.

### Pure-Blood decision tracing (`gdblood_state.Trace`)

Structured AI and simulation tracing lives in `pkg/gdblood_state/trace.blood` with zero
Godot dependency so pure rules packages can emit `DecisionTrace` records without pulling
in `gdblood`:

- **Zero-cost default (`Trace.Off`):** `pub service Trace default Trace.Off` provides
  `@inline(always)` no-ops (`is_on() -> false`, `push` empty). Guarded call sites using
  `Trace.record_with() { ... }` or `Trace.if_on() { ... }` are completely dead-code-eliminated
  by Blood `0.0.30` + Clang `-O2`, avoiding all `Vec<TraceOption>` and string allocations
  when tracing is off.
- **In-memory capture (`Trace.Buffer`):** `provide { gdblood_state.Trace.Buffer }` wires
  both `Trace` and the `TraceBuffer` query service (`by_tag`, `by_actor`, `at_tick`,
  `filter`, `to_json`) for `blood test` and `gdblood game run`.
- **Stateless Godot bridge (`gdblood.GodotTrace`):** `pkg/gdblood/trace.blood` provides
  a stateless `GodotTrace` layer over `gdblood_sys.GdExtensionDispatch`. Its `is_on()`
  checks `gdblood_sys_trace_enabled()` (compiled to constant `0` in release builds and `1`
  in debug builds) and forwards active decisions into `gdextension_dispatch.c`'s
  fixed-capacity debug trace ring buffer, queryable live via `gdblood play trace`.

### Play harness internals (`audit`, `overlay`, `diff-shots`)

The `gdblood play` verification harness runs purely in Blood CLI + Godot GDScript/Image
APIs with zero external tools (no ImageMagick, ffmpeg, or Bash):

- **Spatial-hash 3D audit & clearance sweeps (`pkg/gdblood_cli/godot_tools/play_audit.gd`):**
  UI and 3D scene audits cap node traversal (`DEFAULT_MAX_NODES`, `MAX_INTERACTIVE_CONTROLS`,
  `MAX_MULTIMESH_AUDIT`) and index 3D geometry in a 2.0 m spatial-hash grid
  (`SPATIAL_HASH_CELL`, capped per-bucket and large-pair budgets) to detect z-fighting,
  coincident/duplicate meshes, and overlaps in bounded time. `audit --clearance` runs
  3D physics capsule sweeps (default radius `0.35 m`, height `2.0 m`) against the active
  physics space to surface head/body clearance obstructions.
- **Zero-code visual overlays (`pkg/gdblood_cli/godot_tools/play_overlays.gd`):**
  Built-in overlays (`wireframe`, `overdraw`, `collisions`, `bounds`, `ui-boxes`,
  `clearance`) and opt-in custom scene providers render into nodes rooted under
  `_GdBloodPlayOverlay` so `look`, `changed`, `tree`, `handles`, `turn`, and `audit`
  ignore them automatically while `shot` captures them when enabled.
- **Detached-worktree visual diffs (`pkg/gdblood_cli/play_diff_shots.blood`):**
  `gdblood play diff-shots BASE..HEAD FILE.play` validates the script, sweeps any stale
  dead-PID `.gdblood/diff-shots-*` worktrees, creates detached temporary git worktrees
  for `BASE` (and non-`HEAD` targets), strips `HEAD`-specific `BLOOD` / `GDBLOOD_FOLDER`
  / `GIT_*` env vars so `BASE` resolves its own vendored `gdblood/` and `wanted_blood`,
  runs `FILE.play` on both refs, and composes a labeled Before/After/Diff contact sheet
  PNG via headless Godot's `Image` API.
