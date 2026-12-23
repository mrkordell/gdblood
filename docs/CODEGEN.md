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
- `engine_classes`: empty, which means every class a running game has, 954 in Godot 4.7. Only the
  classes of the editor itself are left out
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
- `--classes` picks the classes; `all` adds the editor's. `Object`, `RefCounted` and `Node` are always added, because
  `pkg/gdblood` is written on top of them.

The summary lists every method that got no binding, grouped by reason, and
the class's file has a `// not bound:` comment where the method would
be. By default that is 3 of 14,867 methods and 57 of 1,233 virtual methods, all of which take raw C
pointers. All 427 signals have a connector.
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
| `pkg/gdblood/generated/method_arities.blood` | `Members.method0` to `method8` and `handler0` to `handler8` |
| `pkg/gdblood/generated/classes/<class>.blood` | A handle struct, `new()` or `singleton()`, `is_alive`, `as_<parent>` upcasts, `downcast`, `retain` for `RefCounted` classes, `Gd<T>` bridges, constants and enums, `SIGNAL_*` names, `VIRTUAL_HASH_*`, its overrides on `Members`, `on_<signal>` connectors, and its methods (a direct `ptrcall` for common 0- and 1-argument shapes, a staged one otherwise, and a Variant call for varargs), followed by those it inherits |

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
- **Inherited methods** are repeated on each class, so `button.hide()` works. Those of `Object` are
  not: write `button.as_object().get_class()`.
- **Object arguments** take any class that extends the wanted one: `row.add_child(button)`. In your own
  functions, write `fn add_title<P: gdblood.IsNode>(parent: P)` and `parent.to_node()`.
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

## Why every class is generated

Unused bindings don't reach the library: `hello_ui` is 383 KB either way. What they could cost is
time, so this is what an edit in `examples/hello_ui` costs, with 3 jobs on a busy 16-core machine:

| Classes | Inherited methods | Files | Build after an edit | Cold build | Cold `blood check` |
|---|---|---|---|---|---|
| 954 | yes | one per class (default) | 0.5 s | 8 to 11 s | 25 to 30 s |
| 954 | yes | one | 1.0 to 1.3 s | | |
| 954 | no | one | 0.75 s | 6 s | 10 s |

`blood check` after an edit takes 0.1 to 0.2 s in all of them. A cold check needs 2.6 GB of memory. The
source is 30 MB on disk and 2.3 MB compressed.

One thing makes edits slow regardless of size: a derive that declares named items makes Blood
0.0.19 load every package again when a file that uses it changes. `@derive(gdblood.Class)` therefore writes only an
`impl`, and works its box key out at run time.

A project that wants fewer classes can generate its own set with `--classes`.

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
does not need that yet: every method bound from 4.7 still resolves in 4.8, the C header differs by one unused typedef,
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
