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
- `global_enums`: everything except `EulerOrder`, `MIDIMessage` and `Variant.Operator`
- `math_builtins`: all 16 plain value types, `Vector2` through `Projection`
- `blood_utilities`: the utility functions that are written in Blood (see [Utility functions](#utility-functions))
- The methods of value types that are written in Blood are in `blood_value_methods.blood` (see
  [Methods of value types](#methods-of-value-types))
- `engine_classes`: empty, which means every class a running game has, 954 in Godot 4.7. Only the
  classes of the editor itself are left out. See [How many classes to generate](#how-many-classes-to-generate)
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
112 of the 114 utility functions are bound; the summary names the other two and says what to use instead.
All 368 methods and 234 constants of the value types are bound. The summary says why operators and constructors are
left out, and `godot_value_methods.blood` has a `// not bound:` comment for each of them.

Before emitting files, `verify_math_builtin_offsets` checks every computed
`@repr(C)` member offset and total struct size against `extension_api.json` and
aborts if any mismatch is found.

## Generated files

| File | Contents |
|---|---|
| `pkg/gdblood/generated/godot_global_enums.blood` | `pub const` global constants and enum/bitfield integer constants (safe for duplicate alias values) |
| `pkg/gdblood/generated/godot_builtin_math.blood` | `@repr(C) @derive(Copy, Eq)` math structs matching `builtin_class_member_offsets` for `float_64` |
| `pkg/gdblood/generated/godot_utility_functions.blood` | GDScript's global functions, such as `gdblood.lerp` and `gdblood.randi_range` |
| `pkg/gdblood/generated/godot_value_constants.blood` | `Vector2.UP`, `Color.RED`, `Vector3.AXIS_X` and the others |
| `pkg/gdblood/generated/godot_value_methods.blood` | The methods of `Vector2` and the other value types that call Godot |
| `examples/callback_checks/value_method_calls.blood` | Every such method by name, for the scene that compares them with Godot. Only written when the output is `pkg/gdblood/generated` |
| `pkg/gdblood/generated/method_arities.blood` | `Members.method0` to `method8` |
| `pkg/gdblood/generated/overrides.tsv` | Every class with its parent, and every virtual method with its arguments and its function on `Members`. The `gdblood` command reads it to check `/// @override` |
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
- **Defaults** become Blood defaults and are positional: Blood `0.0.25` has no
  labeled arguments for scalar parameters.
- **Names** that Blood or the generator already uses get a trailing underscore:
  `TextEdit.copy` is `TextEdit.copy_`.
- **`Basis`** has fields `row_x`, `row_y`, `row_z`. That is what is in memory;
  `basis.x` in GDScript is a column.

## Methods of value types

Like the utility functions below, 382 of the 488 methods, operators and constructors are written in Blood
(`vector_math.blood`, `integer_vector_math.blood`, `rect_math.blood`, `transform_math.blood`, `color_math.blood`), because
they only do arithmetic. Their answers are Godot's to the last bit, and they also work in `blood test`. The
other 106 call Godot: what needs `sin`, `atan2` or `pow`, such as `Vector2.rotated`, all of `Projection`, and the methods
below that depend on the build. `examples/callback_checks/godot_project/value_methods_test.gd` compares every one with
GDScript's answer, edge values included.

- **Numbers** are `f32`, and `i32` for the parts of a `Vector2i` and its like. Godot computes in these too, so nothing is
  lost. `length` and `distance_to` of whole vectors are `f64`, as in Godot. Other whole numbers are `i64`.
- **Intersections** that are null in GDScript when there is none, such as `Plane.intersects_ray`, are `Option<Vector3>`.
- **Wrong input without an error.** For some wrong input Godot logs an error and still answers. The methods that call
  Godot log it too. Those in Blood give the same answer and log nothing, because only a function with
  `needs { gdblood.Godot }` can reach Godot's log, and these are meant to work without. They are:
  - `has_point`, `intersects`, `encloses`, `intersection`, `merge` and `expand` of a `Rect2`, `Rect2i` or `AABB` with a
    negative size, and `AABB.intersects_segment` and `intersects_ray`. Call `abs` on it first.
  - `normalized`, `direction_to`, `orthonormalized` and `Plane.from_points` with an infinite number or a NaN.
  - `AABB.get_endpoint` with an index outside 0 to 7.

  In an exported game GDScript is silent about these too, apart from `get_endpoint`.
- **Answers that depend on the build.** With a direction, axis or quaternion that is not normalized, or a transform
  that is flat, methods such as `slide`, `rotated`, `Quaternion.xform` and `affine_inverse` log an error in the editor
  and in debug builds, and answer with a default or an unchanged value. An exported release game computes with the
  input as it is and says nothing: `Vector2(3, 4).slide(Vector2(0, 2))` is `(0, 0)` in the editor and `(3, -12)` in
  the game. All of these call Godot, so Blood does what GDScript does in each build.
- **Dividing whole vectors by 0** ends the call with an error, and so does dividing the smallest number by -1.
- **`to_vector2i` and its like** agree with Godot when each number fits in 32 bits. For others the result in Godot depends on
  the processor.
- **On processors other than x86-64** the last bit can differ, as below.

## Utility functions

Functions that only do arithmetic are written in Blood (`utility_math.blood`, `utility_values.blood`) and never
call Godot, so they also work in `blood test`. The rule for being one of them is that the answer is Godot's to the last
bit; `examples/hello_ui` compares every one with Godot's own on thousands of values. A few things follow:

- **`sin`, `pow`, `log` and their like call Godot**, and so do `ease`, `linear_to_db` and `db_to_linear`. Blood's own
  can differ in the last digit, which matters to a replay or a lockstep game. Where it does not matter to
  you, `std.f64.sin` saves the call.
- **Random functions call Godot**, so `gdblood.seed` and GDScript's `seed` are the same one.
- **`floori`, `ceili`, `roundi`, `snappedi` and `snapped`** agree with Godot when the result fits its type: `i64`, or
  32 bits for each part of a `Vector2i` and its like. For others the result in Godot depends on the processor.
- **On processors other than x86-64** a Godot built with fused multiplication can differ in the last bit.

Godot declares `lerp`, `clamp`, `snapped` and eight more for any value. Here they take a type parameter,
and a type they cannot work on does not compile. `min` and `max` take two values.

A game pays only for the functions it calls: the others are not in its library.

## How many classes to generate

Every class is there by default, so nobody has to change gdblood to use `RenderingServer`. Unused
bindings don't reach the library, but they do cost build time:

- An edit inside a function costs little, however many classes there are.
- After a new field, function or constant, Blood 0.0.25 loads every package again, generated ones included. Fewer
  classes make that faster.
- The first build and the first `blood check` take longest, and the check needs a few gigabytes of memory.

If that is too slow for your project, generate only the classes it names. This needs a gdblood
from git, such as a submodule. In your project:

```sh
classes=$(grep -rhoE 'gdblood\.[A-Z][A-Za-z0-9]+' my_game --include='*.blood' | cut -d. -f2 | sort -u | paste -sd,)
cd gdblood
git checkout -- pkg/gdblood/generated     # the generator needs a gdblood that compiles
./gdblood generate
blood run gdblood_codegen.main -- --classes "$classes,PopupMenu"
```

Parent classes are added by themselves. Add by hand the ones you use without naming them, such as
`PopupMenu` for `option_button.get_popup()`: a method is left out if a class in its signature is
missing, and the generator lists those. A screen with a table needs about 36 classes.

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
   two matrices in `.github/workflows/ci.yml`. The second one runs Godot, and wants the newest patch release
   with its sum from the release's `SHA512-SUMS.txt`.
3. Run `scripts/verify.sh` with `GODOT` listing a binary of each version.

### Raising the minimum version

1. Remove the older dumps and their `SUPPORTED_GODOT` entries, and those in both CI matrices.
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
