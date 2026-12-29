# Third-party licenses

`gdblood` is MIT licensed (see [LICENSE](LICENSE)). It includes and builds
against third-party files under their own terms. This file summarizes those
licenses for redistribution.

## Godot Engine GDExtension headers and API dumps

The following files were dumped unmodified from Godot
`4.7.stable.official.5b4e0cb0f` and `4.8.stable.official.6b1d9928d`:

- `third_party/godot/4.7-stable/extension_api.json`
- `third_party/godot/4.7-stable/gdextension_interface.h`
- `third_party/godot/4.7-stable/gdextension_interface.json`
- `third_party/godot/4.8-stable/extension_api.json`
- `third_party/godot/4.8-stable/gdextension_interface.h`
- `third_party/godot/4.8-stable/gdextension_interface.json`
- `pkg/gdblood_sys/godot_headers/gdextension_interface.h` (verbatim copy of
  the 4.7 header, kept inside `pkg/gdblood_sys` to satisfy Blood's package-scoped `include_dirs` rule)

These files are distributed by the Godot Engine project under the **MIT License**:
Copyright (c) 2014-present Godot Engine contributors (see `AUTHORS.md` in Godot);
Copyright (c) 2007-2014 Juan Linietsky, Ariel Manzur.

The arithmetic in `pkg/gdblood/utility_values.blood` and in the files of `pkg/gdblood` whose names end in
`_math.blood` (vectors, rectangles, transforms, colors and the utility functions) is ported from
Godot's `core/math` and `core/variant/variant_utility.cpp`, under the same license and copyright.

## Blood compiler and standard library

`gdblood` targets the Blood toolchain (`0.0.26`+) and links only against Blood's
standard library (`std`) when building packages or `cdylib` extensions. No
external third-party Blood packages (`pkg/*`) are currently required.

This summary is not legal advice. Review the copyright headers in
`third_party/godot/` and your installed Blood toolchain before
distributing builds.
