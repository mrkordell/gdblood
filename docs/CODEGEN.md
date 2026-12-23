# Code Generation (`gdblood_codegen`)

`gdblood_codegen` is a Blood CLI that parses Godot's `extension_api.json` and
emits typed Blood source files into `pkg/gdblood/generated/`.

## Input schema coverage

`pkg/gdblood_codegen/extension_api_parser.blood` uses `std.json.Cursor`
(zero-copy RFC 8259 streaming cursor) and parses all 10 top-level sections of
Godot's `extension_api.json`:

1. `header`
2. `builtin_class_sizes`
3. `builtin_class_member_offsets`
4. `global_constants`
5. `global_enums`
6. `utility_functions`
7. `builtin_classes`
8. `classes`
9. `singletons`
10. `native_structures`

## Allowlist policy

`pkg/gdblood_codegen/allowlist_config.blood` controls emitted output via
`AllowlistConfig`:

- `build_configuration`: `"float_64"` (standard 64-bit pointer, single-precision
  vector/color layout)
- `global_enums`: everything except `EulerOrder`, `MIDIMessage` and `Variant.*`
- `math_builtins`: all 16 plain value types, `Vector2` through `Projection`
- `engine_classes`: the scene tree, every `Control`, and what they need: style
  boxes, themes, fonts, textures, input events, tweens (179 classes)
- `emit_global_constants`: `true`
- `emit_class_enums`: `true`

## CLI flags

```sh
blood run gdblood_codegen.main -- \
  [--check] \
  [--build-config <cfg>] \
  [--classes <ClassA,ClassB|all>] \
  [--no-global-constants] \
  [--no-class-enums] \
  [<extension_api.json> [<output_dir>]]
```

- `--check` generates bindings in memory and fails with exit code `1` if any
  file in `<output_dir>` differs byte-for-byte.
- `--build-config` selects the `builtin_class_sizes` /
  `builtin_class_member_offsets` configuration (defaults to `float_64`).
- `--classes` overrides the emitted `engine_classes` allowlist; `all` binds every
  class. `Object`, `RefCounted` and `Node` are always added, because
  `pkg/gdblood` is written on top of them.

The summary lists every method that got no binding, grouped by reason, and
`godot_engine_classes.blood` has a `// not bound:` comment where the method would
be. With the default classes that is 25 of 4,787 methods, all because they mention
a class outside the list, and 1 of 94 virtual methods; with `all` it is 3 of 15,385 and 57 of 1,437, which take raw C pointers.
Utility functions and the methods of builtin types (`Vector2.length`, ...) are not
generated.

Before emitting files, `verify_math_builtin_offsets` checks every computed
`@repr(C)` member offset and total struct size against `extension_api.json` and
aborts if any mismatch is found.

## Generated files

| File | Contents |
|---|---|
| `pkg/gdblood/generated/godot_global_enums.blood` | `pub const` global constants and enum/bitfield integer constants (safe for duplicate alias values) |
| `pkg/gdblood/generated/godot_builtin_math.blood` | `@repr(C) @derive(Copy)` math structs matching `builtin_class_member_offsets` for `float_64` |
| `pkg/gdblood/generated/godot_engine_classes.blood` | For each class: a handle struct, `new()` or `singleton()`, `is_alive`, `as_<parent>` upcasts, `downcast`, `retain` for `RefCounted` classes, `Gd<T>` bridges, constants and enums, `SIGNAL_*` names, `VIRTUAL_HASH_*`, and its methods (a direct `ptrcall` for common 0- and 1-argument shapes, a staged one otherwise, and a Variant call for varargs) |
| `pkg/gdblood/generated/godot_virtual_overrides.blood` | One function on `Members` per virtual method, with its argument and result types |

## How Godot types map to Blood

| Godot | Parameter | Result |
|---|---|---|
| `int`, enum, bitfield | `i64` | `i64` |
| `String`, `StringName`, `NodePath` | `str` | `str` |
| `Vector2` ... `Projection`, `Color`, `RID` | same-named struct | same |
| `Packed*Array` | `Vec<T>` | `Vec<T>` |
| `Array[T]` | `Vec<T>` | `Vec<T>`, or `Held<Vec<T>>` for `RefCounted` elements |
| `Variant`, `Array`, `Dictionary`, `Callable`, `Signal` | `Variant`, `Vec<Variant>`, `Vec<DictionaryEntry>`, `Callable`, `BoundSignal` | the same in `Held<...>` |
| object | handle, or `T.none()` for null | `Option<T>` |
| `RefCounted` object | handle | `Option<Ref<T>>` |

- **Null.** Any object result can be null, so all of them are `Option`. The API
  dump doesn't say which parameters accept null, so a parameter is a plain handle
  and `T.none()` is the null one.
- **Ownership.** `Ref<T>` owns one reference and `Held<T>` keeps a returned value
  alive while its objects are in use. Both are `linear`: forgetting to `release`
  one, or releasing it twice, is a compile error. Parameters only borrow, since
  Godot takes its own reference if it keeps the object.
- **Overrides** borrow their arguments: objects arrive as plain handles that are valid
  during the call. A `RefCounted` result is an `Option<Ref<T>>` that gdblood hands to Godot.
- **Nodes** are not reference counted. `T.new()` returns a plain handle that
  belongs to its parent once it is added to one.
- **Freed objects.** A handle holds Godot's instance id and `obj.is_alive()` asks about it. A call on
  or with a freed object logs an error and returns zero or `.None`.
- **Defaults** become Blood defaults and are positional: Blood `0.0.19` has no
  labeled arguments for scalar parameters.
- **Names** that Blood or the generator already uses get a trailing underscore:
  `TextEdit.copy` is `TextEdit.copy_`.
- **`Basis`** has fields `row_x`, `row_y`, `row_z`. That is what is in memory;
  `basis.x` in GDScript is a column.

## How many classes to generate

Unused bindings don't reach the library, so its size doesn't depend on this.
Building `examples/hello_ui` with 3 jobs on a busy 16-core machine:

| Classes | Generated source | Cold build | Rebuild after an edit | `blood check` |
|---|---|---|---|---|
| 179 (default) | 2.7 MB | 2.9 s | 1.0 s | 3.3 s |
| 400 | 4.5 MB | 3.9 s | 1.1 s | 4.8 s |
| 700 | 7.3 MB | 4.3 s | 0.9 s | 6.5 s |
| 1,036 (`all`) | 10.0 MB | 5.2 s | 1.1 s | 10.9 s |

## Supported Godot versions

One build of `gdblood` supports Godot 4.7 and newer 4.x versions; 4.7 and 4.8 are
tested. There is no version switch: bindings and the vendored `gdextension_interface.h` come from
the oldest supported version, `third_party/godot/4.7-stable/`, and newer dumps
such as `third_party/godot/4.8-stable/` exist only to check that build against.

This works because GDExtension is forward compatible within Godot 4. An
extension runs on its API version or newer, never older; when a method's
signature changes, Godot keeps accepting the old hash through
`hash_compatibility`. `godot-rust` and `godot-cpp` follow the same rule and also
let users select an API version (`api-4-x` features, `api_version`). `gdblood`
does not need that yet: every method the default classes have in 4.7 still
resolves in 4.8, which adds 75 more, the C header differs by one unused typedef,
and every interface function the C shim loads exists in 4.7. A selector would double the
builds to test and gain nothing until a newer API is worth requiring.

4.7 is the floor because the C shim uses `classdb_construct_object3` and
`classdb_register_extension_class6`, both added in 4.7.

`scripts/check_invariants.py` checks, for every supported version, that Godot
accepts each generated method hash, virtual hash, C shim hash and interface
function name, and that `float_64` builtin layouts have not moved.
`scripts/verify.sh` and CI also compile and test the C shim against each header.

To use an API that only a newer Godot has, generate from that dump in your own
copy and raise `compatibility_minimum` in your `.gdextension` file to match. The
result no longer loads on older versions:

```sh
blood run gdblood_codegen.main -- \
  third_party/godot/4.8-stable/extension_api.json pkg/gdblood/generated
```

### Adding a newer Godot version

1. Dump the first release of that minor version (for example 4.9, not 4.9.1)
   from the standard, non-.NET build into `third_party/godot/<version>-stable/`:
   ```sh
   godot --headless --dump-gdextension-interface \
     --dump-extension-api --dump-gdextension-interface-json
   ```
2. Append it to `SUPPORTED_GODOT` in `scripts/check_invariants.py` and to the
   matrix in `.github/workflows/ci.yml`.
3. Run `scripts/verify.sh` with `GODOT` listing a binary of each version.

### Raising the minimum version

1. Remove the older dumps and their `SUPPORTED_GODOT` and CI matrix entries.
2. Copy the new minimum's `gdextension_interface.h` into
   `pkg/gdblood_sys/godot_headers/`.
3. Update `compatibility_minimum` in `examples/`, the default path in
   `pkg/gdblood_codegen/codegen_main.blood`, and the paths in
   `scripts/verify.sh` and the docs.
4. Re-run codegen and verification:
   ```sh
   blood run gdblood_codegen.main -- \
     third_party/godot/<version>-stable/extension_api.json pkg/gdblood/generated
   ./scripts/verify.sh
   ```
