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
  symbols. Extension entry points (such as `gdblood_hello_library_init`) must
  therefore be declared with `@export(...)` in Blood and forward to the C
  bootstrapper that passes callback addresses into `gdblood_sys_init`.
- **Non-null / disjoint parameters:** Generated `@export` wrappers trap
  (`assertion_failed`) if non-optional pointer parameters receive `NULL` or
  alias a writable parameter. Unused nullable Godot callback pointers (`args`
  for 0-arg calls, `ret` for `void` virtuals) are either omitted from the Blood
  `@export` signature or replaced with a non-null sentinel pointer in the C
  forwarder (`examples/hello_gdblood/hello_callbacks.c`).
- **Null through an `extern service`:** Blood also assumes that a plain `Ptr` or
  `MutPtr` passed to or returned from C is never null. Breaking that traps, or in
  an optimized build silently removes null checks, so `is_null()` returns `false`
  for a null pointer. Every `GdExtensionDispatch` parameter or result that can be
  null is therefore an `Option`. `ptr_array_get` is not: read an argument only when
  the method has one.

### Calls that come back

Godot calls into Blood while a Blood call is still running: `add_child` runs
`_ready`, and setting a property can run `_draw` or a signal handler. Arguments
are staged in thread-local storage, so `ptrcall_*` and `emit_signal_commit` move
them to the C stack before calling Godot.

### Instance state without `std.Unsafe`

Blood forbids mutable globals and restricts `std.Unsafe` to `std`/compiler
realms. Per-instance state for Godot nodes lives in memory allocated via
Godot's `mem_alloc2` / `mem_free2`:

- `gdblood_hello_create_instance` allocates a fixed-layout buffer, checks both
  `owner` and `state_raw` for `NULL` (destroying `owner` if allocation fails),
  stores the owning `Node2D` pointer, initializes `HelloSpinnerState`, and binds
  the buffer via `object_set_instance`.
- `gdblood_sys_slot_{read,write}_{ptr,f64,i64,u8}` and
  `gdblood_sys_{deref,write}_{f64,i64,u8}` perform alignment-safe `memcpy`
  loads/stores so extension code stays free of `std.Unsafe`.
- `gdblood_hello_free_instance` releases the buffer with `mem_free2`.

Extensions that prefer owning movable Blood values without hand-computed byte
offsets can use `gdblood.InstanceSlotTable<T>` and store its integer handle.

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
ASan and UBSan without requiring a Godot binary. `scripts/check_invariants.py`
also verifies callback typedef parity between `gdextension_dispatch.h` and
`examples/hello_gdblood/hello_callbacks.c`.
