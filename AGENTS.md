# Agent and Contributor Guide

`gdblood` is a highly experimental proof-of-concept binding connecting the Blood
language (`0.0.26`+) to Godot `4.7`+ via GDExtension.

## Repository map

- `workspace.blood` — Blood workspace listing `pkg/gdblood_sys`,
  `pkg/gdblood_codegen`, `pkg/gdblood_state` and `pkg/gdblood`, with every class of Godot.
- `examples/workspace.blood` — The examples, a workspace of their own like any game's. `../gdblood generate` writes the
  gdblood it lists. A class there has an inherited method only once its name occurs in the code, so generate before you
  believe a plain `blood check` that says `no method`.
- `pkg/gdblood_sys/` — C11 dispatch shim (`gdextension_dispatch.{h,c}`),
  vendored `godot_headers/gdextension_interface.h`, `extern service GdExtensionDispatch`,
  Godot ABI enum/struct declarations, and standalone mock tests under `tests/`.
- `pkg/gdblood_codegen/` — Blood-native `extension_api.json` parser covering all
  10 top-level schema sections plus the code emitters.
- `pkg/gdblood/` — Runtime wrappers (`Gd<T>`, `InstanceSlotTable<T>`,
  the `Variant` enum, utility functions, methods of value types, `GodotType` conversions, `Class` / `Signal` derives and `Members` in
  `extension_class.blood`, the state of objects in `object_state.blood`, `ClassRegistration` helpers, logging) and generated files
  under `pkg/gdblood/generated/`.
- `pkg/gdblood_state/` — How types are saved for a live reload, without a word of Godot: what the rules of a game list instead of
  `gdblood`. Has the code generator that both kinds of saved types use.
- `gdblood` and `pkg/gdblood_cli/` — The command authors use to build, run and watch a game. It writes
  `gdblood_generated/`, the lists of members and the methods for fields, and the trimmed gdblood in `.gdblood/engine`, which are never committed. A
  workspace of its own: run `blood check` and `blood test` in its folder.
- `examples/hello_gdblood/` — Runnable GDExtension defining
  `HelloSpinner` (`Node2D`) and `ScoreBoard` (`Node`), headless verifier
  `godot_project/main_verifier.gd`, and leak test `godot_project/create_free_test.gd`.
- `examples/hello_ui/` — UI built from Blood, plus the ownership and `Variant`
  checks for the generated bindings (`binding_checks.blood`).
- `examples/callback_checks/` — Test scene for callbacks: calls that come back,
  traps, notifications, typed overrides, missing objects, threads, background jobs, waiting and callables. An engine error it
  does not expect fails it.
- `examples/csharp_interop/` — Godot .NET project that uses a Blood class from C# (see `docs/CSHARP.md`).
  `verify.sh` runs it when it is given a .NET Godot.
- `starter/` — Template for an extension outside this repository. `gdblood new` copies it, and
  `verify.sh` builds a copy.
- `third_party/godot/4.7-stable/` — Unmodified dumps from Godot
  `4.7.stable.official.5b4e0cb0f`, the minimum version everything is built against.
- `third_party/godot/4.8-stable/` — Unmodified dumps from Godot
  `4.8.stable.official.6b1d9928d`, used only for forward-compatibility checks
  (see "Supported Godot versions" in `docs/CODEGEN.md`).
- `scripts/check_invariants.py` — Automated repository invariant checker (including that extensions contain no C).
- `scripts/check_signatures.py` — Compares each generated method with `extension_api.json`: argument and result types, order, layout and hash.
- `scripts/made_up_properties.sh` — Asks Godot which classes make up properties that `extension_api.json` lacks. Its answer is `pkg/gdblood_codegen/made_up_properties.tsv`.
- `scripts/gdblood_command_test.sh` — Checks the `gdblood` command on a game outside the repository.
- `scripts/commands_at_once_test.sh` — Runs `watch`, `build`, `test` and Blood at the same time while the source changes.
- `scripts/gdb_blood_values.py` — Shows Blood values in gdb; `scripts/gdb_blood_values_test.sh` checks it, with gdb installed.
- `scripts/big_game_test.sh` — Builds and runs a generated game with more classes, methods and nested state than gdblood once could build. It has limits for the memory, the functions and the code, which `measure_build.py` measures, and for what is compiled again after a new method. Its large game is not in `verify.sh`. `make_big_game.py` makes one of any size.
- `scripts/verify.sh` — Full local verification gate script.
- `scripts/storage_stress_test.sh` — Many threads change, trap, free and reload objects under TSan and
  AddressSanitizer. Part of `verify.sh`; run it alone with more seeds after a change to how objects are stored.
- `scripts/release_clang.sh` — Clang wrapper of release builds: keeps equal calls apart, so that each has its line.
- `scripts/steam_linux_clang.sh` — Clang wrapper for Linux libraries that must load on older glibc (see `docs/PLATFORMS.md`).
- `docs/GETTING_STARTED.md` and `docs/RULES.md` — For authors of extensions.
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
   - `python3 scripts/check_signatures.py`
   - `clang -std=c11 -Wall -Wextra -Werror -fPIC -Ipkg/gdblood_sys -Ipkg/gdblood_sys/godot_headers -c pkg/gdblood_sys/gdextension_dispatch.c -o /tmp/gdextension_dispatch.o`,
     and the same for `library_builds.c`, `author_lines_linux.c`, `crash_log_linux.c`, `live_answers.c` and `live_resources.c`
   - `clang -std=c11 -Wall -Wextra -Werror -g -fsanitize=address,undefined -DGDBLOOD_MOCK_TEST -Ipkg/gdblood_sys -Ipkg/gdblood_sys/godot_headers pkg/gdblood_sys/gdextension_dispatch.c pkg/gdblood_sys/author_lines_linux.c pkg/gdblood_sys/crash_log_linux.c pkg/gdblood_sys/tests/dispatch_mock_test.c -lm -pthread -ldl -o /tmp/gdblood_dispatch_mock_test && /tmp/gdblood_dispatch_mock_test`
   - `blood run gdblood_codegen.main -- --check third_party/godot/4.7-stable/extension_api.json pkg/gdblood/generated`
   - the `clang` commands again with `-Ithird_party/godot/4.8-stable` in place
     of `-Ipkg/gdblood_sys/godot_headers`, and codegen of the 4.8 dump into a
     scratch directory
   - `blood check && blood lint pkg/gdblood{,_state,_sys,_codegen}/*.blood && blood test`
     (a plain `blood lint` adds 1,700 notes about Godot's own method signatures)
   - `../gdblood generate`, then the same three in `examples`, with `./*/*.blood` for `lint`
   - the same three in `pkg/gdblood_cli`, then `scripts/gdblood_command_test.sh "$(mktemp -d)"`
     and `scripts/commands_at_once_test.sh "$(mktemp -d)"`
   - `python3 scripts/compare_lists_with_blood_map.py examples hello_gdblood hello_ui callback_checks csharp_interop inspector`
   - `../gdblood build hello_gdblood` in `examples`, and the same for `hello_ui`, `callback_checks` and `inspector`
   - Headless import & scene run on Godot 4.7 and 4.8 (whichever are installed), and
     `scripts/live_reload_test.sh`, which reloads `examples/live_reload` 100 times in a headless editor, and
     `scripts/live_resources_test.sh`, which changes `.tres` files and code under a running game.
     With `GDBLOOD_INSPECTOR=1`, `examples/inspector` runs its checks in the headless editor as well.
   - `scripts/big_game_test.sh` with its small game. Run the large one too after a change to what gdblood writes for each class or field: `scripts/big_game_test.sh build "$(mktemp -d)" large`
7. This repository is a fork. `origin` is `github.com/mrkordell/gdblood`, and work lands on `dev`.
   The original is `github.com/Den1zzDev/gdblood`; send nothing there unless this fork's maintainer asks.
