# Architecture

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

In Blood `0.0.19`:

1. `@export` functions may only list `extern service`s without `@indirect` in
   their `needs` row, and `std.ffi.CFn<F>` exposes no call operation.
2. Blood cannot take raw function-pointer addresses of `@export` or `@c_fn`
   symbols inside Blood code to populate C callback tables (`service_wiring`
   rejects referencing them as function values).
3. Blood has no mutable globals or user-facing thread-local storage for holding
   the runtime function-pointer table returned by `get_proc_address`.
4. `blood build <pkg> --emit cdylib` only emits `@export` symbols from `<pkg>`
   itself (dependency `@export`s referenced through `extern service` fail at
   link time with `undefined symbol`), and plain Blood `pub fn`s cannot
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
the alignment-safe `memcpy` slot/deref accessors because Blood `0.0.19` does
not yet emit dependency `@export`s in downstream `cdylib` builds or permit
`provide { std.Unsafe }` inside ordinary library functions.

### Pointer aliasing and `cdylib` entry points

Blood `cdylib` builds enforce two strict contracts at the C boundary:

- **Symbol visibility:** A linker version script hides all non-`@export`
  symbols, and only the package being built keeps its `@export`s. Each
  extension therefore carries the same `gdblood_entry.blood`, which exports
  `gdblood_library_init` and `gdblood_dispatch`. The C layer finds the second
  through a weak symbol.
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
- A method receives `Instance<T>`: the box handle and the object's id. `read` and `edit` take the struct
  out of the box for the length of a closure. Outside them the box is full, so
  Godot can call the same object back.
- C keeps the handles each thread has out. That tells a call back into an open
  closure (an error) from another thread's turn (wait), and it lets every engine
  call made inside a closure be reported.
- C also attaches its record to the object as an instance binding, which is how
  `Instance.new` and `Instance.downcast` find the box of an object they were given.
- On free, Blood drops the struct once. If a closure still has it out, the
  closure drops it when it ends.
- A trap inside a closure loses the struct. C remembers the handle, so later
  uses say so instead of waiting for it.
- An engine handle is Godot's instance id, not a pointer. C looks the object up on every call, so a
  freed one is reported instead of touched, and an id is never reused for another object.
- After `edit`, Blood lists the ids of the `RefCounted` objects in the struct, and C compares them
  with the references it holds for that object. C owns the references because Blood has no destructor
  and a trap skips cleanup. A class whose fields cannot hold an object skips this.
- C counts live objects and warns at unload if any were never freed.

### One dispatch export

`gdblood_sys_library_init` installs C forwarders that push a frame and call
`gdblood_dispatch(event, class_id, member, instance)`. `gdblood.Extension` and
`gdblood.Members` list classes and methods as functions, because Blood has no
globals to keep a table in; a class or member's number is its place in the list.
Property accessors use the negative numbers. The checks are inlined, so both
lists compile to a jump. Errors and traps go to Godot's log under the name of the
class and member, and the failed call returns a zero of its declared type.

A notification is an event of its own. C asks for it only when the class listed
`m.notification`, since Godot sends many that no one needs.

### Reloading in the editor

Godot reloads an extension by closing the library and opening the same path again. Each open object keeps
its engine half and gets a new struct through `recreate_instance_func`.

- `library_builds.c` never lets a build be unmapped. The first one holds itself open, so `dlopen` gives Godot
  that one again, and its entry symbol opens the new file under another spelling of the path and passes the
  call on. The usual way, unloading, is not safe with Blood 0.0.19: a thread that ran the library crashes when
  it exits, and so does the thread pool behind `std.tasks`.
- The old build saves each struct as Godot frees it. `Class.save` and `Class.load` are written by the derive
  (`state_saving_derive.blood`) and carry fields as engine values under their names, since the two builds share
  no types. Between the builds the values are in the metadata of the `Engine` singleton, which no scene saves.
- The new build fills all structs before the first call that could see one, on the main thread. It waits until
  every object has its struct, because objects refer to each other.
- The replaced build refuses every call from then on. Its records of objects are kept, since another thread may
  still be reading one.

### Thread-local caching and interning

To avoid locking and eliminate per-call allocations on hot paths:

- `gdblood_sys_get_method_bind` caches `(class_name, method_name, hash) ->
  MethodBind*` in a `_Thread_local` open-addressed table (512 entries,
  epoch-invalidated on re-init or `CORE` deinit).
- `gdblood_sys_string_name_equals_utf8` interns queried names in a
  `_Thread_local` cache (64 entries) so repeated comparisons check the 8-byte
  opaque `StringName` handle directly, falling back to a 256-byte stack buffer
  before `malloc`.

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
