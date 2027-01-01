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
- `math_builtins`: all 16 plain value types, `Vector2` through `Projection`
- `blood_utilities`: the utility functions that are written in Blood (see [Utility functions](#utility-functions))
- The methods of value types that are written in Blood are in `blood_value_methods.blood` (see
  [Methods of value types](#methods-of-value-types))
- `engine_classes`: empty, which means every class a running game has, 954 in Godot 4.7. Only the
  classes of the editor itself are left out. See [How many classes to generate](#how-many-classes-to-generate)
- `emit_global_constants`: `true`

## CLI flags

```sh
blood run gdblood_codegen.main -- \
  [--check] \
  [--build-config <cfg>] \
  [--classes <ClassA,ClassB|all>] \
  [--no-global-constants] \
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
| `pkg/gdblood/generated/godot_global_enums.blood` | Global constants, and the enums that belong to no class, such as `MouseButton` and `Error` |
| `pkg/gdblood/generated/godot_builtin_math.blood` | `@repr(C) @derive(Copy, Eq)` math structs matching `builtin_class_member_offsets` for `float_64` |
| `pkg/gdblood/generated/godot_utility_functions.blood` | GDScript's global functions, such as `gdblood.lerp` and `gdblood.randi_range` |
| `pkg/gdblood/generated/godot_value_constants.blood` | `Vector2.UP`, `Color.RED`, `Vector3.Axis` and the others |
| `pkg/gdblood/generated/godot_value_methods.blood` | The methods of `Vector2` and the other value types that call Godot |
| `examples/callback_checks/value_method_calls.blood` | Every such method by name, for the scene that compares them with Godot. Only written when the output is `pkg/gdblood/generated` |
| `pkg/gdblood/generated/method_arities.blood` | `Members.method0` to `method16`, and `static0` to `static16` |
| `pkg/gdblood/generated/overrides.tsv` | Every class with its parent, and every virtual method with its arguments and its function on `Members`. Also the names that an author cannot use: each class's properties, signals and methods, in this Godot and in those whose dumps lie beside its own, and Godot's types. `makes_up` marks a class with properties that Godot lists nowhere and whose names have no slash, so that no unknown value in a scene is surely lost. `takes` has the names that a class takes a value for and lists nowhere, most of them from Godot 3: `extents` of `BoxShape3D`. Both come from `pkg/gdblood_codegen/made_up_properties.tsv`, for which `scripts/made_up_properties.sh` asks an object of every node and resource, with every word in Godot's program. The `gdblood` command reads it to check what an author wrote |
| `pkg/gdblood/generated/enums.tsv` | Every enum with Godot's and Blood's name for each value, and the other constants of classes. The `gdblood` command explains a wrong name with it |
| `pkg/gdblood/generated/class_names.tsv` | Every class with its file and that file's constants and traits, and every enum of a class with its file. The `gdblood` command finds what a game uses with it |
| `pkg/gdblood/generated/classes/<class>.blood` | A handle struct, `new()`, or `singleton()` and methods without an object, `is_alive`, `as_<parent>` upcasts, `downcast`, `retain` for `RefCounted` classes, `Gd<T>` bridges, constants, `SIGNAL_*` names, `VIRTUAL_HASH_*`, its overrides on `Members`, `on_<signal>` connectors, and its methods (a direct `ptrcall` for common 0- and 1-argument shapes, a staged one otherwise, and a Variant call for varargs), followed by those it inherits |
| `pkg/gdblood/generated/classes/<class>.<enum>.enum.blood` | One enum of a class, such as `Image.Format`. Another class that names it does not need the whole class |

## How Godot types map to Blood

| Godot | Parameter | Result |
|---|---|---|
| `int` | `i64` | `i64` |
| enum | the enum, such as `Control.FocusMode` | same |
| bitfield | a list of flags, `[Control.SizeFlags]` | a set, `Flags<Control.SizeFlags>` |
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
- **Enums** are described in [Enums and flags](#enums-and-flags).
- **Inherited methods** are repeated on each class, so `button.hide()` works. Those of `Object` are
  not: write `button.as_object().get_class()`.
- **Changes of a property**, such as `add_position_x` for `position.x += ..`, and `get_position_x` to read one part, are not in the bindings: for all classes they would be
  20,000 functions. The `gdblood` command writes those that a game names (`property_changes.blood`), from the pair `get_position` and
  `set_position`. A method of Godot's with such a name stays what it is.
- **Object arguments** take any class that extends the wanted one: `row.add_child(button)`. In your own
  functions, write `fn add_title<P: gdblood.IsNode>(parent: P)` and `parent.to_node()`.
- **Nodes** are not reference counted. `T.new()` returns a plain handle that
  belongs to its parent once it is added to one.
- **Freed objects.** A handle holds Godot's instance id and `obj.is_alive()` asks about it. A call on
  or with a freed object logs an error and returns zero or `.None`.
- **Defaults** become Blood defaults and are positional: Blood `0.0.30` has no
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

## Enums and flags

Each of Godot's enums is an enum in Blood, so `button.set_focus_mode(.NONE)` needs no class name, and a wrong name does
not compile. `enum_emitter.blood` writes them.

- **Names.** The enum has Godot's name: `MouseButton`, `Control.FocusMode`, `Variant.Type`. Its variants have Godot's
  names without the words that all of them begin with: `FOCUS_NONE`, `FOCUS_CLICK` and `FOCUS_ALL` are `NONE`, `CLICK`
  and `ALL`. Where nothing is shared nothing is dropped, as in `Error.ERR_BUSY` beside `Error.OK`. A name cannot begin
  with a digit, so `KEY_0` stays `Key.KEY_0` beside `Key.A`. The last word of the enum's name goes too where a variant
  begins with it: `KEY_MASK_CTRL` of `KeyModifierMask` is `.CTRL`.
- **`MAX`** is a constant and no variant: `Image.Format.MAX` is the number 47. Godot counts its values with it, and a
  newer Godot uses that number for a new value. `COUNT`, `SDL_MAX` and `ENUM_SIZE` are the same. Two enums have a `MAX` that is
  a choice: `AudioEffectSpectrumAnalyzerInstance.MagnitudeMode` and the operators of visual shaders.
- **Two names for one value.** The first in Godot's list is the variant, and the others are constants for it:
  `ColorPicker.ColorModeType.LINEAR` is `.RAW`. A constant needs the full path. Two variants would compare as
  different although Godot cannot tell them apart.
- **Values of a newer Godot.** Every enum has a variant `Other`, with the number in it: `.Other(value) => value.to_i64()`.
  `from_i64` never fails, and `to_i64` gives the same number back. A `match` therefore needs an arm for the rest. Only
  `from_i64` can make an `Other`, so it never stands for a value that has a name.
- **Flags.** A method takes a list, `label.set_h_size_flags([.EXPAND, .FILL])`, and `[]` is 0. It returns a set,
  `gdblood.Flags`, which is Godot's number and costs no memory to ask:

  | | |
  |---|---|
  | `flags.contains(.EXPAND)` | whether it is set |
  | `flags.is([.EXPAND, .FILL])` | whether these are set and no others |
  | `flags.with(.EXPAND)`, `flags.without(.EXPAND)` | another set |
  | `flags.list()` | a list, to loop over or to hand to a method: `label.set_h_size_flags(flags.without(.EXPAND).list())` |
  | `flags.mask`, `gdblood.Flags.from_mask(3)` | the number |
  | `gdblood.Flags.of([.EXPAND, .FILL])` | a set for a field, an argument of your own or a result |

  A list has each bit once: `EXPAND_FILL` is in it as `EXPAND` and `FILL`. Bits without a name are together in one `Other`.
  A method cannot take a set as it is, because Blood `0.0.30` turns only its own lists into a `[Control.SizeFlags]`.
- **Where Godot itself says `int`**, so does Blood, and `.to_i64()` gives the number. The exceptions are `typeof`,
  `type_string`, `type_convert` and `error_string`, whose number is always a `Variant.Type` or an `Error`.
- **To Godot they are numbers**, in signals, exported fields, arguments and `Variant`s. The Inspector offers the names, and
  GDScript is told which enum it is.
- **Notifications** and the other constants of a class that belong to no enum are `i64` under Godot's names:
  `gdblood.Node.NOTIFICATION_READY`.

## Utility functions

Functions that only do arithmetic are written in Blood (`plain_arithmetic.blood` in `gdblood_state`, `utility_values.blood`) and never
call Godot, so they also work in `blood test`. The rule for being one of them is that the answer is Godot's to the last
bit; `examples/hello_ui` compares every one with Godot's own on thousands of values. A few things follow:

- **`sin`, `pow`, `log` and their like call Godot**, and so do `ease`, `linear_to_db` and `db_to_linear`. Blood's own
  can differ in the last digit, which matters to a replay or a lockstep game. Where it does not matter to
  you, `std.f64.sin` saves the call.
- **Without the engine**, in rules, `@background` functions and tests, all of them are in `gdblood_state`, for which your
  `package.blood` needs `Dep { name: "gdblood_state" }`. `gdblood_state.move_toward`, `lerpf`, `wrapi` and the others for
  numbers are the functions that `gdblood` has. `gdblood_state.Libm` has `sin`, `log` and their like
  ([Angles in rules](GETTING_STARTED.md#angles-in-rules)).
- **`gdblood_state.pow` and `ease`** need no `Libm`, and give the same bits on every computer. They are GDScript's on Linux
  with an x86-64 processor that has fused multiplication (FMA). GDScript's own can differ on other systems and processors.
- **`gdblood_state.hash_of`** is GDScript's `hash` everywhere, for an `i64`, an `f64`, a `str`, Godot's vectors, and tuples of
  two to four `i32` or `f32`. `hash_of_list((place, 3i64))` is `hash([place, 3])`, and `ListHash` takes the values one after
  the other.
- **Random functions call Godot**, so `gdblood.seed` and GDScript's `seed` are the same one.
  `gdblood_state.RandomNumberGenerator` does without Godot, and has the numbers of Godot's class of that name.
- **`floori`, `ceili`, `roundi`, `snappedi` and `snapped`** agree with Godot when the result fits its type: `i64`, or
  32 bits for each part of a `Vector2i` and its like. For others the result in Godot depends on the processor.
- **On processors other than x86-64** a Godot built with fused multiplication can differ in the last bit.

Godot declares `lerp`, `clamp`, `snapped` and eight more for any value. Here they take a type parameter,
and a type they cannot work on does not compile. `min` and `max` take two values.

A game pays only for the functions it calls: the others are not in its library.

## How many classes to generate

Every class is there by default, so nobody has to change gdblood to use `RenderingServer`. The `gdblood` command gives
Blood only the ones a game names (see [the command](ARCHITECTURE.md#the-gdblood-command)), so the others cost a build
nothing. Only gdblood's own workspace, this repository, reads them all, which takes long and needs a few gigabytes of memory.

## Supported Godot versions

By default, one build of `gdblood` targets Godot 4.7 and runs on Godot 4.7 and newer 4.x versions; 4.7 and 4.8 are
tested. The default pre-generated bindings (`pkg/gdblood/generated/`) and vendored `gdextension_interface.h` come from
the oldest supported version, `third_party/godot/4.7-stable/`.

This works because GDExtension is forward compatible within Godot 4. An
extension runs on its API version or newer, never older; when a method's
signature changes, Godot keeps accepting the old hash through
`hash_compatibility`. Every method bound from 4.7 still resolves in 4.8, the C header differs by one unused typedef,
and every interface function the C shim loads exists in 4.7.

4.7 is the floor because the C shim uses `classdb_construct_object3` and
`classdb_register_extension_class6`, both added in 4.7.

`scripts/check_invariants.py` checks, for every supported version, that Godot
accepts each generated method hash, virtual hash, C shim hash and interface
function name, and that `float_64` builtin layouts have not moved.
`scripts/verify.sh` and CI also compile and test the C shim against each header.

### Opting into Godot 4.8 APIs

To call APIs added in Godot 4.8 (such as `Label.set_resize_font_to_fit`, `Control.play_theme_sound`,
`PhysicsDirectSpaceState3D.intersect_ray_into`, or `FuzzySearch`), opt the workspace into Godot 4.8:

```sh
gdblood generate --godot 4.8
# or create a new project targeting 4.8 from the start:
gdblood new --godot 4.8 my-game
```

This adds `// @godot 4.8` to `workspace.blood`, raises `compatibility_minimum = "4.8"` in each `.gdextension` file,
and generates + caches Godot 4.8 bindings on demand from `third_party/godot/4.8-stable/extension_api.json` (shared
across workspaces under your `gdblood` cache folder after the first run). Running a 4.8 workspace against Godot 4.7
fails cleanly before launching Godot; switch back with `gdblood generate --godot 4.7`.

### Adding a newer Godot version

1. Dump the first release of that minor version (for example 4.9, not 4.9.1)
   from the standard, non-.NET build into `third_party/godot/<version>-stable/`:
   ```sh
   godot --headless --dump-gdextension-interface \
     --dump-extension-api --dump-gdextension-interface-json
   ```
2. Append it to `SUPPORTED_GODOT` in `scripts/check_invariants.py`, and its newest patch release to
   `.github/toolchain.env`, with the sums from the release's `SHA512-SUMS.txt`.
3. Run `scripts/made_up_properties.sh /path/to/godot`, with the program itself and no script that
   starts it (or name the program in `GODOT_PROGRAM`). It takes some minutes and adds the version to
   `pkg/gdblood_codegen/made_up_properties.tsv`, and codegen again.
4. Write the descriptions for `gdblood docs` again, from what `godot --headless --dump-extension-api-with-docs` of each
   supported version writes. `pkg/gdblood_cli/descriptions_main.blood` says how.
5. Run `scripts/verify.sh` with `GODOT` listing a binary of each version.

### Raising the minimum version

1. Remove the older dumps and their `SUPPORTED_GODOT` entries, and those in `.github/toolchain.env`.
2. Copy the new minimum's `gdextension_interface.h` into
   `pkg/gdblood_sys/godot_headers/`.
3. Update `compatibility_minimum` in `examples/`, the default path in
   `pkg/gdblood_codegen/codegen_main.blood`, and the paths in
   `scripts/verify.py` and the docs.
4. Re-run codegen and verification:
   ```sh
   blood run gdblood_codegen.main -- \
     third_party/godot/<version>-stable/extension_api.json pkg/gdblood/generated
   ./scripts/verify.sh
   ```
