# Architecture

How gdblood works inside, for people who change it. To write a game with it, read
[Getting started](GETTING_STARTED.md) and [Rules and limits](RULES.md).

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

### Why `gdblood_sys` keeps a small C11 dispatch file

Godot exposes its GDExtension API as 179 runtime function pointers returned by
`GDExtensionInterfaceGetProcAddress`, and passes 23-field structs such as
`GDExtensionClassCreationInfo6` across the C boundary.

In Blood `0.0.25`:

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
the alignment-safe `memcpy` slot/deref accessors because Blood `0.0.25` does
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
realms. A class is an ordinary struct kept in a `std.hot` box:

- On create, C constructs the engine object and asks Blood for a box handle. If
  Blood refuses, C destroys the object again. The handle carries a generation
  and type, so a stale or foreign one is rejected.
- A method receives `Instance<T>`: the box handle and the object's id. The box holds a `Shared` of the
  struct. `read` takes a second reference to it and `edit` works on a copy that replaces it at the end,
  so the box is only open for a few instructions that cannot trap, and never while an author's code
  runs. A trap with the box open would leave it closed for good, with its data in it.
- The box also names the thread that is editing. That tells a call back into an open `edit` (an error)
  from another thread's turn (wait). A waiting thread looks 200 times, then sleeps 0.1 ms between looks,
  and traps after five seconds, since the two may be waiting for each other.
- `edit` times its copy. C adds up the copies over 10 µs of each class and warns once when they take 10 ms
  of a second. That is the time the thread ran, so a busy machine does not count against an author. As that
  clock is slow to read, it is used only for 100 ms after a copy that looked long, on any thread.
- C keeps the objects each thread is editing. After a trap it asks Blood to end those edits, adds what
  became of the values to the error, and it lets every engine call made inside `edit` be reported.
- The methods for single fields are written by the `gdblood` command: a trait for each class, because that is
  the only way Blood allows `me.rows()` on two classes. A trait's functions cannot use the engine, which has
  three effects. A field that may hold a resource gets a function of the class instead, so that C can take
  the reference. A mistake is a trap and not a logged error, also after the object was freed. And the
  text of that trap travels in a box, whose handle is the wrong index in the trap's message.
- These methods open the box, take a step that cannot trap, and close it. They need no copy.
- C also attaches its record to the object as an instance binding, which is how
  `Instance.new` and `Instance.downcast` find the box of an object they were given.
- On free, Blood drops its reference to the struct. A closure that still runs drops its own when it ends.
- A trap in `edit_in_place`, which makes no copy, puts the class's defaults in the box.
- An engine handle is Godot's instance id, not a pointer. C looks the object up on every call, so a
  freed one is reported instead of touched, and an id is never reused for another object.
- After `edit`, Blood lists the ids of the `RefCounted` objects in the struct, and C compares them
  with the references it holds for that object. C owns the references because Blood has no destructor
  and a trap skips cleanup. A class whose fields cannot hold an object skips this.
- C counts live objects and warns at unload if any were never freed.

### One dispatch export

`gdblood_sys_library_init` installs C forwarders that push a frame and call
`gdblood_dispatch(event, class_id, member, instance, object)`. `gdblood.Extension` and
`gdblood.Members` list classes and methods as functions, because Blood has no
globals to keep a table in; a class or member's number is its place in the list.
Property accessors use the negative numbers. Nearly every callback is Godot calling a
member, so the `gdblood` command writes a second function for that, `godot_call`: a
`match` with one line of the list for each number. Its cost does not grow with the
number of classes or members. Errors and traps go to Godot's log under the name of the
class and member, and the failed call returns a zero of its declared type.

A notification is an event of its own. C asks for it only when the class listed
`m.notification`, since Godot sends many that no one needs.

### Background jobs

`gdblood_background(request, function, job, box)` runs the functions marked `@background`. Only an export can provide a
service, and this one provides everything but `gdblood.Godot`. That is the whole reason why a job
cannot reach the scene: Blood refuses the export if any of its jobs needs the engine.

- **Who owns what.** Each job has an OS thread of its own, so a long one never blocks another. `par_map` uses Blood's own
  pool, which starts with the first use and lasts as long as the process. Both are Blood's. The C layer only keeps
  the list of jobs, because Blood has no globals.
- **One place to cross.** The input goes in through `gdblood_sys_job_start`. The result comes out in
  `gdblood_answer_job`, on the main thread, after a frame (`frame_func` of Godot's main loop callbacks). Both are boxes of
  `std.hot`, so Godot never sees the value. Progress and cancelling are atomics beside them. A recorder has to
  look nowhere else, and a job's number is a hash of its name, the same in every build.
- **Every end is the same.** The job's thread writes the result or the error, then `has_ended`. The main thread joins it, and
  only then reads. If the object is gone, the result is dropped by the job's own function, which knows its type.
- **Unloading** cancels all jobs, waits up to five seconds, and lets the objects that are left hear of it. A job that
  goes on keeps its thread and its record. The library stays mapped, and nothing of Godot's is in reach.

On Windows this should work as it is, but was not tried: Blood starts the threads there too, and the C part uses C11 atomics only.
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

With `fn die(me: Self) needs { gdblood.Godot }` in a trait, the function parameter in `hit(me, power, Barrel.burst)`
would go, and a class would say once how it dies. The field methods could keep resources alive themselves, so
`Panel.keep_style(me, style)` would become `me.set_style(style)`, and a derive could list a class's methods without the
export having to name each one.

### The `gdblood` command

`pkg/gdblood_cli` is a program in Blood and a workspace of its own, so that games do not load it. The script
`gdblood` compiles it when it is missing or out of date.

- **What it writes.** It splits the source of every package a game uses into tokens and finds the marked
  functions and the fields of each class. In each package's `gdblood_generated/` it writes `.._members.blood`
  for each namespace, with the lists of members and the handler constants, and `.._fields.blood` for each
  class, with the methods for its fields. (In one file for all classes, a new field would move the lines of
  every class below it, and Blood would compile those again.) A game also gets `library_entry.blood`, the entry point of its library, which names the classes of
  the packages it uses. Every game has its own, so building one leaves the others alone.
- **Its own scanner.** `blood map` could have named the functions, but it is slow and refuses a file
  that uses a constant that is not written yet.
  `scripts/compare_lists_with_blood_map.py` checks that both find the same.
- **Types.** It copies a field's type as written, and only looks into it for two questions: is a copy cheap,
  and may it hold a resource? For a type it cannot find, the answer is the careful one. For gdblood's own
  types and the methods of `Instance` it reads gdblood's source, so there is no second list of them.
- **Unchanged files are not written again**, so an edit inside a function costs Blood nothing extra. For the
  same reason the lists name the author's file but not the line; the command adds the line to an error.
- **An old file is deleted** when nothing writes it any more.
- **Blood's errors get a second line** when they are about a generated file, or about a method that `me` does
  not have.
- **A file saved during a build** may have been read by the command before the change and by Blood after it.
  That build is thrown away and starts over.
- **A file it cannot split** is left to Blood, whose error is better, and the lists stay as they were.
- **The library is replaced in one step**, after a good build, and only if it differs. A running game or
  editor keeps the one it has loaded.

### Tapes

[Replaying a session](REPLAY.md) is for authors. Inside:

- **Where it records.** Blood reaches Godot only through its `extern service` functions, and Godot reaches Blood only
  through `gdblood_dispatch`. `scripts/generate_call_tape.py` reads those declarations and writes a wrapper for each,
  under the name Blood calls. `call_tape.c` records with them, and `call_tape_player.c` answers with them. After a change
  to `gdextension_dispatch.h` or its `extern service`, run the script; `verify.sh` fails if you forget.
- **Absent, not switched off.** The wrappers exist only with `-DGDBLOOD_RECORDER`. A manifest cannot set a flag for one
  build, so the command points `BLOOD_CC` at `scripts/recorder_clang.sh`.
- **What identifies things.** Classes and functions go by name, objects by Godot's instance id. How gdblood stores the
  state of an object is not on the tape: the functions that serve it are in `NOT_TAPED` in the script, and the player
  answers them itself. New ones have to go there too. An event a tool sends, rather than the game, stays off the tape
  because `kind_of` in `call_tape.c` does not list it.
- **A crash loses nothing** because the file is mapped into memory: each record is stored before the call is made.
- **A tape without its beginning** starts with the state of every object, saved by field name as for a reload
  (`state_snapshot.blood`). That is only possible while no Blood code runs on any thread.
- **Background jobs do not run in a replay.** `gdblood_answer_job` tells the recorder of the job just before the handler. The
  result is asked for in the job's own type, through `gdblood_background`, and stands with the handler's event. The player
  makes it again in a new box, and gives the handler the number of that box instead of the recorded one. The input is
  asked for in the same way at `job_start`, and compared. A derive needs a type of its own, so the generated lists have
  a struct `Taped..` around each result, and `Taped.._Input` around each input.
- **"As in the recording" is decided in one place.** `GDBLOOD_TAPE_RECORDS` in `call_tape.h` lists every kind of record, with
  each value in it and what a replay does with that value. `find_events` counts the records of each kind, and the player calls
  `use` when it has compared one or given it to Blood. `finish` asks `add_reasons` about every record that is left. One
  reason is enough for status 6. Whatever new way there is to leave something out has to add its reason there.
- **A new kind of record cannot be forgotten.** The player does not compile until it reads it. `scripts/tape_records_test.py`
  reads the lists, changes each value on real tapes, and fails if the replay does not notice, or if no tape has the record.
- **Every later minute checks the state.** It begins with all objects as they were, so the player asks its own objects for
  their state and compares them by field. `save_struct` marks a struct, because a new field in one is no difference, and
  a new entry in a dictionary is.
- **Nothing can go missing unseen.** Each 256 KB block has a checksum, stored in one step with its length. Each beginning
  and end of an outer event and of an edit takes the next stamp, and the head has the last one. So the player notices
  a block that is gone as well as one that changed. Why a tape ended is in its head too, which a full disk cannot prevent.
- **Stack overflows.** Each thread that runs an event gets a second stack for signals (`gdblood_tape_prepare_stack`). The handler
  notes the thread in the head and passes the signal on. .NET starts after the library is loaded and ends the game on an overflow
  without asking anyone, so the first event of a thread puts a second handler in front (`watch_again`). The player gives that event
  four times the room, as its build has other frames. Only if that overflows too, at the end of the tape, is it the same.
- **Linux only so far:** the mapped file, the signals and their stacks, `pthread_getattr_np`, and the stack limit of the player.
  Windows needs `CreateFileMapping`, a vectored exception handler with `SetThreadStackGuarantee`, and a thread of the
  wanted stack size for the player.
- **Threads.** Outer events are numbered as they begin and end, and so is each `edit`. The player puts an event where its
  last edit ended.

### Reloading in the editor

Godot reloads an extension by closing the library and opening the same path again. Each open object keeps
its engine half and gets a new struct through `recreate_instance_func`.

- `library_builds.c` never lets a build be unmapped. The first one holds itself open, so `dlopen` gives Godot
  that one again, and its entry symbol opens the new file under another spelling of the path and passes the
  call on. The usual way, unloading, is not safe with Blood 0.0.25: a thread that ran the library crashes when
  it exits, and so does the thread pool behind `std.tasks`.
- The old build saves each struct as Godot frees it. `Class.save` and `Class.load` are written by the derive
  (`state_saving_derive.blood`) and carry fields as engine values under their names, since the two builds share
  no types. Between the builds the values are in the metadata of the `Engine` singleton, which no scene saves.
- The new build fills all structs before the first call that could see one, on the main thread. It waits until
  every object has its struct, because objects refer to each other.
- The new build names its classes before it starts. If one is missing that an open object has, it does not
  start and the old build goes on, since Godot would make a plain engine object of it.
- `free_instance` saves what the object's `StateCell` holds. An `edit` on another thread gets a second to end;
  after that the state from before it is saved, and what it still changes is lost, with a warning.
- The replaced build refuses every call from then on. Its records of objects are kept, since another thread may
  still be reading one.

### Why it works this way

**Methods get a handle, not the state.** Godot often calls an object back while that object is calling Godot.
`_ready` adds a child whose own `_ready` calls its parent, or a slider is set whose `value_changed` is connected to
the object. If a method held the state until it returned, those calls would have to be refused. So a method receives
`Instance<T>` and opens the state only for a moment, and signals arrive at once, as in GDScript and C#. We
decided against:

- **Lending the state back around each engine call**, as `base_mut()` in `godot-rust` does. Every engine line would
  need a wrapper, and whether a line without one is wrong depends on what a scene connects later.
- **Queueing the call** until the method ends. It cannot answer calls that return a value, and it changes the
  order of events without saying so.
- **A box for each field.** Boxes are limited to 65,535, so this runs out quickly.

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

**The box key is worked out on each call.** `std.hot` needs a hash of the type each time a box is opened. The derive
could keep it in a constant. Older versions of Blood then loaded every package again after any edit to a file with a
class. Blood 0.0.25 does not, so this is worth trying.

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
