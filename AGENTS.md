# Agent and Contributor Guide

`gdblood` connects the Blood language (`0.0.30`+) to Godot `4.7`+ via
GDExtension — combining native bindings, live reload, cross-platform builds,
and agent-first playtesting and verification tooling.

## North Star

`gdblood` aims to be the engine-level layer by which Godot games are built,
guided by three pillars:

1. **The best way to build a Godot game** — ergonomic, type-safe, zero-friction
   cross-platform development where common engine needs work cleanly out of the
   box across every genre (2D and 3D).
2. **The fastest way to build and run a Godot game** — both **iteration speed**
   (compile, check, test, and live-reload latency) and **pure runtime
   performance** (beating scripting runtimes and competing directly with native
   C++/Rust).
3. **The best way to build a Godot game through AI agents with humans in the
   loop** — deterministic headless and GPU inspection, automated audits, visual
   diffs, and seamless handoff between autonomous agent loops and humans playing
   or reviewing in Godot.

### Design Filter (Engine Primitive vs. Game Tool)

Before implementing a new feature or request from a game project, test it
against four gates (including a lightweight design review before coding):

- **Abstract out domain vocabulary:** Strip game-specific concepts (presets,
  floors, walkways, grids, playbooks) down to the smallest universal 2D/3D
  engine primitive plus a minimal opt-in hook or metadata protocol if games need
  to supply domain data.
- **No graveyard flags:** Every new tool must plug into a loop developers,
  agents, or CI already run (`check`, `play`, `audit`, `build`, editor startup)
  instead of adding standalone commands nobody remembers to invoke.
- **Compose over duplicate:** Extend existing engine primitives (`audit`,
  `.play`, `ClassState`, `cross_target`, shared build caches) rather than
  building parallel mechanisms.
- **Protect both speed pillars:** Never silently trade away warm-iteration speed
  or runtime frame performance; benchmark or budget-cap any instrumentation
  added to hot paths.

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
  traps, notifications, typed overrides, missing objects, threads, background jobs, waiting, callables and `changed`. An engine error it
  does not expect fails it.
- `examples/csharp_interop/` — Godot .NET project that uses a Blood class from C# (see `docs/CSHARP.md`).
  `verify.sh` runs it when it is given a .NET Godot.
- `starter/` — Template for an extension outside this repository. `gdblood new` copies it, and
  `verify.sh` builds a copy.
- `starter_existing/` — The same for a Godot project that is there already: what `gdblood add` puts beside it.
- `third_party/godot/4.7-stable/` — Unmodified dumps from Godot
  `4.7.stable.official.5b4e0cb0f`, the minimum version everything is built against.
- `third_party/godot/4.8-stable/` — Unmodified dumps from Godot
  `4.8.stable.official.6b1d9928d`, used only for forward-compatibility checks
  (see "Supported Godot versions" in `docs/CODEGEN.md`).
- `scripts/check_invariants.py` — Automated repository invariant checker (including that extensions contain no C).
- `scripts/check_signatures.py` — Compares each generated method with `extension_api.json`: argument and result types, order, layout and hash.
- `scripts/made_up_properties.sh` — Asks Godot which classes make up properties that `extension_api.json` lacks, and which names they take without listing them. `words_in_program.py` finds the words to try. Its answer is `pkg/gdblood_codegen/made_up_properties.tsv`.
- `scripts/gdblood_command_test.sh` — Checks the `gdblood` command on a game outside the repository.
- `scripts/existing_project_test.sh` — Gives Blood to a project with folders of its own, then runs, checks and exports it from a fresh clone and a second worktree.
- `scripts/commit_source.sh` — Names a commit and writes its files into a folder, for `gdblood game compare`. Games have it too.
- `scripts/macos_from_linux.sh` — Runs a build for macOS on Linux, with the headers that Zig has. `scripts/macos_check/` builds libraries with it and tries them on a Mac, in the workflow `macOS`.
- `scripts/rule_samples.c` — Looks where a program is, for `gdblood game profile`, which compiles it and loads it into the program. Games have it too.
- `scripts/commands_at_once_test.sh` — Checks that commands in one folder take turns, also after one was killed. Then runs `watch`, `build`, `test` and Blood at the same time while the source changes.
- `scripts/gdb_blood_values.py` — Shows Blood values in gdb; `scripts/gdb_blood_values_test.sh` checks it, with gdb installed.
- `scripts/big_game_test.sh` — Builds and runs a generated game with more classes, methods and nested state than gdblood once could build. It has limits for the memory and for what is compiled again after a new method, and says how the functions and the code have changed (`measure_build.py`). Its large game runs at night. `make_big_game.py` makes one of any size.
- `scripts/verify.sh` — Runs the checks: all, a part, or what a change can affect. `verify.py` has the table of all checks, and CI runs the same parts.
- `scripts/exported_game_test.sh` — Starts a game exported with Godot's own template.
- `.github/toolchain.env` — The versions of Blood and Godot that CI installs, and their sums.
- `scripts/storage_stress_test.sh` — Many threads change, trap, free and reload objects under TSan and
  AddressSanitizer. Part of `verify.sh`; run it alone with more seeds after a change to how objects are stored.
- `scripts/lines-clang` — Clang wrapper of debug and release builds: keeps equal calls apart, so that each has its line.
- `scripts/steam_linux_clang.sh` — Clang wrapper for Linux libraries that must load on older glibc (see `docs/PLATFORMS.md`).
- `scripts/macos_native/` — Tries on a Mac of GitHub's whether a game can be built there with only Apple's Command Line Tools, and presses Play in the editor there. By hand, in the workflows `macOS, built there` and `macOS, Play in the editor`.
- `scripts/windows_from_linux_clang.sh` — Clang wrapper that links Windows libraries on Linux, with llvm-mingw in place of Visual Studio.
- `scripts/windows_check/` — Built on Linux by `build.sh` and run on Windows by `run.sh`; `.github/workflows/windows.yml` does both, by hand.
- `docs/SMALL_GAME.md`, `docs/GETTING_STARTED.md` and `docs/RULES.md` — For authors of extensions.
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
6. Before committing, run `GODOT=/path/to/godot-4.7:/path/to/godot-4.8 ./scripts/verify.sh --changed`, which runs what
   your changes can affect. `--list` names every part and check, and `verify.sh PART -k "NAME"` repeats one. When a pull
   request is ready for review, CI runs `JOBS` of `verify.py` on Godot 4.7.2; for a draft it runs what the change can affect. `NIGHT_JOBS` and Godot 4.8 wait for the night.
   A new check belongs in the table in `scripts/verify.py`, with the files that can break it.
   Run the large game too after a change to what gdblood writes for each class or field: `verify.sh big-game --nightly`.
7. This repository is a fork. `origin` is `github.com/mrkordell/gdblood`, and work lands on `dev`.
   The original is `github.com/Den1zzDev/gdblood`; send nothing there unless this fork's maintainer asks.
