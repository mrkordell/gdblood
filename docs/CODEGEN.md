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
- `global_enums`: `Side`, `Corner`, `Orientation`, `Error`, `PropertyHint`,
  `PropertyUsageFlags`, `MethodFlags`
- `math_builtins`: `Vector2`, `Vector2i`, `Rect2`, `Rect2i`, `Vector3`,
  `Vector3i`, `Vector4`, `Vector4i`, `Color`
- `engine_classes`: `Object`, `Node`, `CanvasItem`, `Node2D`, `Node3D`, `Engine`
- `emit_global_constants`: `true`
- `emit_class_enums`: `true`

## CLI flags

```sh
blood run gdblood_codegen.main -- \
  [--check] \
  [--build-config <cfg>] \
  [--classes <ClassA,ClassB>] \
  [--no-global-constants] \
  [--no-class-enums] \
  [<extension_api.json> [<output_dir>]]
```

- `--check` generates bindings in memory and fails with exit code `1` if any
  file in `<output_dir>` differs byte-for-byte.
- `--build-config` selects the `builtin_class_sizes` /
  `builtin_class_member_offsets` configuration (defaults to `float_64`).
- `--classes` overrides the emitted `engine_classes` allowlist.

Before emitting files, `verify_math_builtin_offsets` checks every computed
`@repr(C)` member offset and total struct size against `extension_api.json` and
aborts if any mismatch is found.

## Generated files

| File | Contents |
|---|---|
| `pkg/gdblood/generated/godot_global_enums.blood` | `pub const` global constants and enum/bitfield integer constants (safe for duplicate alias values) |
| `pkg/gdblood/generated/godot_builtin_math.blood` | `@repr(C) @derive(Copy)` math structs matching `builtin_class_member_offsets` for `float_64` |
| `pkg/gdblood/generated/godot_engine_classes.blood` | Class handle structs, `as_gd`/`from_gd` bridges to `Gd<T>`, transitive `as_<parent>` upcasts, `<Singleton>.singleton()` accessors, class constants/enums, `VIRTUAL_HASH_*` constants, and typed `ptrcall` bindings (direct fast path for common 0/1-arg scalars; staged generic `ptrcall` for multi-arg, static, `Vector2`/`Vector3`/`Color`/`String`/`StringName`/`Object` methods) |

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
does not need that yet: between 4.7 and 4.8 the allowlisted output differs by
one new `PropertyHint` value, the C header by one unused typedef, and every
interface function the C shim loads exists in 4.7. A selector would double the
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
