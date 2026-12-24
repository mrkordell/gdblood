# Agent and Contributor Guide

`gdblood` is a highly experimental proof-of-concept binding connecting the Blood
language (`0.0.19`+) to Godot `4.7`+ via GDExtension.

## Repository map

- `workspace.blood` — Blood workspace listing `pkg/gdblood_sys`,
  `pkg/gdblood_codegen`, `pkg/gdblood`, and the examples.
- `pkg/gdblood_sys/` — C11 dispatch shim (`gdextension_dispatch.{h,c}`),
  vendored `godot_headers/gdextension_interface.h`, `extern service GdExtensionDispatch`,
  Godot ABI enum/struct declarations, and standalone mock tests under `tests/`.
- `pkg/gdblood_codegen/` — Blood-native `extension_api.json` parser covering all
  10 top-level schema sections plus the code emitters.
- `pkg/gdblood/` — Runtime wrappers (`Gd<T>`, `InstanceSlotTable<T>`,
  the `Variant` enum, `GodotType` conversions, `Class` / `Signal` derives and `Members` in
  `extension_class.blood`, `ClassRegistration` helpers, logging) and generated files
  under `pkg/gdblood/generated/`.
- `examples/hello_gdblood/` — Runnable GDExtension defining
  `HelloSpinner` (`Node2D`) and `ScoreBoard` (`Node`), headless verifier
  `godot_project/main_verifier.gd`, and leak test `godot_project/create_free_test.gd`.
  `gdblood_entry.blood` differs only in its namespace between extensions; game classes are listed in
  `extension.blood`.
- `examples/hello_ui/` — UI built from Blood, plus the ownership and `Variant`
  checks for the generated bindings (`binding_checks.blood`).
- `examples/callback_checks/` — Test scene for callbacks: calls that come back,
  traps, notifications, typed overrides, missing objects, and threads. An engine error it
  does not expect fails it.
- `examples/csharp_interop/` — Godot .NET project that uses a Blood class from C# (not in `verify.sh`;
  see `docs/CSHARP.md`).
- `starter/` — Template for an extension outside this repository. `verify.sh` builds a copy of it.
- `third_party/godot/4.7-stable/` — Unmodified dumps from Godot
  `4.7.stable.official.5b4e0cb0f`, the minimum version everything is built against.
- `third_party/godot/4.8-stable/` — Unmodified dumps from Godot
  `4.8.stable.official.6b1d9928d`, used only for forward-compatibility checks
  (see "Supported Godot versions" in `docs/CODEGEN.md`).
- `scripts/check_invariants.py` — Automated repository invariant checker (including that extensions contain no C).
- `scripts/verify.sh` — Full local verification gate script.
- `scripts/steam_linux_clang.sh` — Clang wrapper for Linux libraries that must load on older glibc (see `docs/PLATFORMS.md`).
- `docs/GETTING_STARTED.md` — For authors of extensions.
- `docs/ARCHITECTURE.md` and `docs/CODEGEN.md` — Technical design notes.

## Rules

1. Follow `blood guide style` and `blood guide naming`; use specific file and
   function names (no `utils`, `helpers`, `common`, or `misc`).
2. Never edit files in `pkg/gdblood/generated/` by hand. Change
   `pkg/gdblood_codegen/` and re-run `blood run gdblood_codegen.main`.
3. Keep `pkg/gdblood_sys/godot_headers/gdextension_interface.h` byte-identical
   to `third_party/godot/4.7-stable/gdextension_interface.h`.
4. Do not add `std.Unsafe` to `pkg/gdblood/` or `examples/`.
5. Do not add `godot-cpp` or C++ sources, or any C to an extension.
6. Run the full verification gate before committing (`./scripts/verify.sh`):
   - `python3 scripts/check_invariants.py`
   - `clang -std=c11 -Wall -Wextra -Werror -fPIC -Ipkg/gdblood_sys -Ipkg/gdblood_sys/godot_headers -c pkg/gdblood_sys/gdextension_dispatch.c -o /tmp/gdextension_dispatch.o`,
     and the same for `library_builds.c`
   - `clang -std=c11 -Wall -Wextra -Werror -g -fsanitize=address,undefined -Ipkg/gdblood_sys -Ipkg/gdblood_sys/godot_headers pkg/gdblood_sys/gdextension_dispatch.c pkg/gdblood_sys/tests/dispatch_mock_test.c -lm -o /tmp/gdblood_dispatch_mock_test && /tmp/gdblood_dispatch_mock_test`
   - `blood run gdblood_codegen.main -- --check third_party/godot/4.7-stable/extension_api.json pkg/gdblood/generated`
   - the `clang` commands again with `-Ithird_party/godot/4.8-stable` in place
     of `-Ipkg/gdblood_sys/godot_headers`, and codegen of the 4.8 dump into a
     scratch directory
   - `blood check && blood lint pkg/*/*.blood examples/*/*.blood examples/live_reload/*/*.blood && blood test --release`
     (a plain `blood lint` adds 1,700 notes about Godot's own method signatures)
   - `blood build hello_gdblood --emit cdylib -o examples/hello_gdblood/godot_project/bin/libhello_gdblood.so`,
     and the same for `hello_ui` and `callback_checks`
   - Headless import & scene run on Godot 4.7 and 4.8 (whichever are installed), and 100 reloads of
     `examples/live_reload` in a headless editor.
7. This repository is a fork. `origin` is `github.com/mrkordell/gdblood`, and work lands on `dev`.
   The original is `github.com/Den1zzDev/gdblood`; send nothing there unless this fork's maintainer asks.
