# gdblood

[![CI](https://github.com/mrkordell/gdblood/actions/workflows/ci.yml/badge.svg?branch=dev)](https://github.com/mrkordell/gdblood/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

Native [Blood](https://github.com/anomalyco/blood) integration for **Godot 4** (4.7, 4.7.2, and 4.8). Write Godot
classes and `.blood` scripts in a compiled language with checked effects (`needs { gdblood.Godot }`), linear resource
ownership without lifetime annotations, compile-time checked signals, and inline plain state — backed by native
Press-Play editor integration and a self-contained CLI toolchain built for developers and coding agents.

Your code compiles to a native GDExtension library that sits right beside Godot's built-in classes: add your nodes to
scenes, tune exports in the Inspector, and mix freely with GDScript and [C#](docs/CSHARP.md). Runs on **Linux
(`x86-64`)**, **Windows (`x64`)**, and **macOS (`arm64`, Apple Silicon)**.

> [!NOTE]
> **Early development.** Blood (`0.0.28`) is a young language and gdblood is moving quickly alongside it. APIs can still
> change before 1.0, so don't bet a production launch on it yet — though what works today is already fast, thorough, and
> very encouraging. `gdblood new` vendors a copy of `gdblood` inside your project so updates happen only when you run
> `gdblood upgrade`.

## Highlights

- **Pure game rules and math.** Blood's effect system (`needs { gdblood.Godot }`) keeps engine calls out of game logic.
  Pure-Blood `Vector2`, `Vector3`, `Quaternion`, `Basis`, `Transform2D`, `Transform3D`, `Rect2`, and `AABB` math, unit
  tests, regression diffs, and `gdblood game profile` all run natively without starting Godot.
- **Fast native runtime.** Compiles directly to a native GDExtension with zero C++ glue. Small plain states
  (`<= 128 B`) live inline in their cell without heap allocation; packed arrays and `move` arguments avoid unnecessary
  copies; linear `Ref<T>` handles (`until_return()`, `to_variant()`, `release()`) prevent resource leaks and
  double-frees at compile time; ordinary runtime faults (bad index, overflow, freed object) isolate to the failing call
  and log `file:line` backtraces without crashing the game.
- **First-class Godot integration.** Write **`@derive(gdblood.Class)`** types registered in `ClassDB` alongside built-in
  nodes, or attach real **`.blood` Godot scripts** (`/// @script` / `/// @script global`) directly to nodes via a
  portable C11 `ScriptLanguageExtension` host. Includes Inspector exports, compile-time checked signals and payload
  enums, typed `Callback<A, R>` hooks, `@background` worker threads with `Frozen<T>` immutable snapshots, and GDScript
  global functions. Only the Godot classes your code references are compiled.
- **Press Play and stay safe.** Native zero-Bash editor plugin on Linux, Windows, and macOS. Returning focus to Godot
  pre-builds changed Blood code in the background, pressing **Play** finishes it automatically, and compile errors stop
  before launch with clickable `file:line` diagnostics in the **Blood** panel. When source gets ahead of the editor's
  loaded library, three-way scene merging (with `.your-edits` backups when a merge is unsafe) prevents Godot from
  dropping unknown classes or fields.
- **Built-in CLI and verification toolchain.** Fast fail-fast `check --quick` without booting Godot, full headless
  `check`, live `watch` (with hot `.tres` tuning on Linux), scripted headless playtesting (`play`), headless rule
  runner/differ/profiler (`game run`, `game compare`, `game profile`), offline API and guide lookup (`docs`), safe
  cross-project `rename`, and one-command `upgrade`.

## What it looks like

A complete Godot class that counts button clicks and updates a label. Every new project starts with this file in
[`starter/my_game/main.blood`](starter/my_game/main.blood):

```blood
namespace my_game

/// The root of `godot/main.tscn`, where the game starts. This one counts clicks: put your own game here instead.
// How to work here is in AGENTS.md: one page, with the forms to copy.
@derive(gdblood.Class)
pub struct Main.State {
    pub node: gdblood.CenterContainer
    pub clicks: i64 = 0
    // The nodes `Label` and `Button` of the scene, wherever they are below this one.
    pub label: gdblood.Label
    pub button: gdblood.Button
}

/// A rule: it changes the state `s`, and has no Godot.
///
/// @handler
pub fn Main.State.clicked(mut s: Main.State) { s.clicks += 1 }

/// Shows the state. gdblood runs this after `_ready`, and then before the next frame is drawn whenever the state changed.
pub fn Main.changed(_me: Main, s: Main.State) needs { gdblood.Godot } {
    s.label.set_text(click_text(s.clicks))
}

pub fn Main._ready(me: Main) needs { gdblood.Godot } {
    me.button().on_pressed(me, Main.CLICKED)
}

pub fn click_text(clicks: i64) -> str {
    match clicks {
        0 => "No clicks yet"
        1 => "Clicked once"
        _ => "Clicked $clicks times"
    }
}

test "a click counts, and one is not `1 times`" {
    let s = Main.State.blank()
    assert click_text(s.clicks) == "No clicks yet"
    s.clicked()
    assert click_text(s.clicks) == "Clicked once"
}
```

- `@derive(gdblood.Class)` registers the struct as a Godot class. `node` names the engine base class, and typed node
  fields like `label` and `button` bind to matching nodes in the scene (or an explicit path via
  `@gdblood.Class(node: "Box/Label")`).
- `/// @handler` marks a signal handler and generates the typed constant `Main.CLICKED` so mismatched signal signatures
  fail at compile time. Engine overrides (`_ready`, `_process`, `_draw`, `_notification`, ...) bind by name.
- Functions on `Main.State` are pure rules — the compiler keeps Godot out of them, so unit tests and headless benchmarks
  run them directly.
- `changed` syncs the scene before the next frame whenever the state actually differs.
- `me` is the object handle (like `self` in GDScript), and `needs { gdblood.Godot }` marks functions that touch the
  engine.

Prefer script-attached workflows? Mark a type with `/// @script` (or `/// @script global`) to attach `.blood` scripts
directly to any node — with Inspector properties, signals, methods, syntax highlighting, and independent per-instance
state even when attached to a Blood node class.

![A panel with a title, a meter filled to 7 of 10 and an "Add one" button](docs/hello_ui.png)

*[`examples/hello_ui`](examples/hello_ui): the panel, styling, and meter are written in Blood.*

## Quick start

### Prerequisites

- **Linux `x86-64`**, **Windows `x64`**, or **macOS `arm64` (Apple Silicon)** — see [Platforms](docs/PLATFORMS.md) for
  Windows (`llvm-mingw`, no Visual Studio or Bash) and macOS (Apple's Command Line Tools only, no Xcode, Homebrew, or
  Bash) tool setup.
- [Blood](https://github.com/anomalyco/blood#get-started) `0.0.28` (matching version required).
- Clang 16+ on Linux (or `llvm-mingw` on Windows / Apple's Command Line Tools on macOS). You write no C yourself.
- Godot 4.7, 4.7.2, or 4.8 as `godot` on `PATH` (or set `GODOT` to its full path).

### Create and run a project

```sh
git clone https://github.com/mrkordell/gdblood.git
gdblood/gdblood new my-game
```

Open `my-game/godot/project.godot` in Godot and press **Play**:

- Returning focus to Godot starts a background build of changed Blood files, and pressing Play finishes or runs it
  automatically (on macOS, Play offers to install Command Line Tools if missing).
- Compile errors stop before launch and display clickable `file:line` diagnostics in the **Blood** panel.
- If the editor's loaded library is missing or behind your source, gdblood preserves scene edits via three-way merge (or
  `.your-edits` backups when a merge is not possible).

### Add to an existing Godot project

```sh
gdblood/gdblood add my-game
```

Sets up Blood cleanly [beside existing GDScript or C# code](docs/GETTING_STARTED.md#adding-blood-to-a-game-you-already-have).

### Terminal loop

- `gdblood/gdblood watch` rebuilds and restarts the game on save, keeps the previous instance running if a build fails,
  and live-applies changed `.tres` [resource tweaks](docs/GETTING_STARTED.md#tuning-numbers-while-the-game-runs) on
  Linux.
- `gdblood/gdblood test` checks all extension code and runs unit tests without starting Godot.

**Next:** [Getting started](docs/GETTING_STARTED.md) covers every command and idiom, and
[A small game, whole](docs/SMALL_GAME.md) puts every file of a working game on one page.

## CLI toolchain

Every new project ships with a single-page `AGENTS.md` (or `BLOOD.md` for `gdblood add`) summarizing the commands and
Blood idioms so developers and coding agents can work productively immediately. Verification commands support `--json`
and return consistent exit codes (`0` pass, `1` issues found, `2` could not run).

| Command | What it does |
|---|---|
| `gdblood new <name>` | Scaffold a standalone Godot + Blood project (or `new --rules <name>` for a pure-rules package) |
| `gdblood add <project>` | Add Blood packages and the Press-Play editor plugin to an existing Godot project |
| `gdblood setup` | Build the extension and run initial Godot import in a fresh clone or worktree |
| `gdblood check --quick` | Fail-fast type-check, unit tests, hidden engine calls inside `edit`, copy & key-truncation warnings — without Godot |
| `gdblood check` | Everything in `--quick`, plus build, headless scene/script validation, signal & orphaned-field checks, and a brief run |
| `gdblood test` | Check all extension code and run unit tests without Godot |
| `gdblood watch` | Rebuild and restart on save; live-reload `.tres` resources on Linux (`--build-only` for editor workflows) |
| `gdblood play` | Scriptable headless UI driver (`press`, `click`, `drag`, `hover`, `look`, `places`, `tree`, `get`, `expect`, `shot`, `again`) on Linux, Windows, and macOS — works on GDScript/C# projects too |
| `gdblood game run` / `compare` / `profile` | Run `/// @command` pure rules in release builds, diff against `HEAD`/commits/`cases.jsonl`, and profile per-line timing and peak memory without Godot |
| `gdblood docs <query>` | Offline lookup of Godot classes, methods, signals, constants, Blood stdlib, your own symbols, and guides (`docs Button.pressed`, `docs --find`, `docs guides`) |
| `gdblood rename <Old> <New>` | Rename a class or exported field across Blood source, `.tscn`/`.tres` files, and scripts |
| `gdblood upgrade` | Update a project's vendored `gdblood`, manifests, and migrated APIs cleanly (`--dry-run` previews changes) |

## How gdblood compares

A quick snapshot against the other ways to write Godot 4 code — see [How gdblood compares](docs/COMPARISON.md) for the
full 14-dimension matrix, honest trade-offs, and benchmark tables.

| Area | GDScript | C# (.NET) | Rust (`gdext`) | Blood (`gdblood`) |
|---|---|---|---|---|
| **Pure logic without Godot** | Convention only (runs in Godot) | Separate `.csproj` | Separate pure crate | Compiler-enforced `needs { gdblood.Godot }` + pure-Blood value math |
| **Built-in CLI check / play / profile** | Editor + third-party plugins | `dotnet test` + third-party plugins | `cargo test` + custom harnesses | Built-in `check`, `play`, `game run`/`compare`/`profile`, `docs` |
| **Memory & resource safety** | Ref-counted + runtime checks | Tracing GC + `IDisposable` | Ownership + lifetimes + runtime `bind_mut` | No GC, no lifetimes; linear `Ref<T>` + isolated call traps |
| **Platform reach & maturity** | Desktop, Mobile, Web, Console; mature | Desktop, Mobile; mature | Desktop, Mobile, exp. Web; mature | Desktop only (Linux, Windows, macOS); pre-1.0 |

**Measured highlights** (Ryzen 7 7700, Godot 4.7.2, Blood 0.0.28, Rust 1.99.1 / `gdext` 0.5.6, .NET 10 — [full tables](docs/COMPARISON.md#speed-and-iteration-benchmarks)):

- **Pure simulation:** Blood release (`0.48 ms`) is **55× faster than GDScript** (`26.50 ms`), **1.27× faster than C#** (`0.61 ms`), and within 6% of Rust `-O3 + LTO` (`0.45 ms`); Blood debug (`0.54 ms`) is **11.6× faster than Rust debug** (`6.25 ms`).
- **Signals & GPU uploads:** Blood `signal_storm` (`2.11 ms`) beats Rust release (`2.40 ms`) and C# (`5.20 ms`), behind in-VM GDScript (`1.68 ms`); `packed_array_upload` (`0.62 ms`) is **30.7× faster than GDScript** and **1.32× faster than C#**, behind Rust zero-copy (`0.43 ms`).
- **Where others lead:** Rust release wins `_process` ticks (`0.21 ms` vs `0.72 ms`) and zero-copy uploads (`0.43 ms`); C# wins raw state `edit`/`read` (`0.20 ms` vs `1.89 ms`, no runtime borrow guard); GDScript wins in-VM signals (`1.68 ms`) and zero-compile editor iteration.
- **Iteration speed:** Blood warm type-error (`159 ms`) beats Rust `cargo check` (`259 ms`) and C# `dotnet build` (`1.00 s`); Blood cold release (`7.63 s`) and warm release (`1.64 s`) are **10.5× / 15.1× faster than Rust**, while Rust edges warm debug (`424 ms` vs `587 ms`) and C# leads cold builds (`2.24 s` / `1.36 s`) and warm release (`1.15 s`).

## Platforms and current limits

### Platforms and CI coverage

- **Linux `x86-64` (primary):** CI runs all examples, memory-leak checks, new-game and existing-project flows, Play in
  the editor, `check`, `play`, `watch`, release exports, C# interop, and 100-reload editor live-reload tests on Godot
  4.7.2 and 4.8. Exporting from Godot or `--export-release` builds a matching release library automatically.
  - Plain Linux builds link against the host glibc and target AVX2 (`x86-64-v3`). See
    [Platforms](docs/PLATFORMS.md) for [Steam's Linux runtime](docs/PLATFORMS.md#glibc),
    [older CPUs (`x86-64-v2`)](docs/PLATFORMS.md#cpu), and
    [debug vs. release micro-timings](docs/PLATFORMS.md#debug-and-release-builds).
- **Windows `x64` & macOS `arm64` (Apple Silicon):** CI verifies cross-compiled examples and native Play in the editor
  (Windows headless with `llvm-mingw`, no Visual Studio or Bash; macOS 15 headless and Metal window with Apple's Command
  Line Tools only). Automatic downloads of the Windows/macOS tool binaries, exported Windows/macOS apps, code signing,
  and notarization are not automated yet. See [Platforms](docs/PLATFORMS.md) for the full matrix.
- **Desktop only for now:** No Web, mobile, or console targets yet. Live `.tres` resource reloading is Linux-only
  (`gdblood play` runs on Linux, Windows, and macOS over loopback TCP).
- **Editor live reload (experimental, off by default):** `watch` restarts the game cleanly. On Linux, setting
  `reloadable = true` in `.gdextension` enables in-place reloads while keeping open scene state, though scripts that
  call scene objects from worker threads can crash the editor during a reload. Read
  [Reloading in the editor](docs/PLATFORMS.md#reloading-in-the-editor) before enabling it.

### Language and API limits

| Limit | Workaround / idiom |
|---|---|
| Value types have no operator overloading (`position + step` does not compile) | Use `position.add(step)`, `step.scale(2.0)`, and property helpers like `tug.add_position_x(way)`. All Godot methods and constants (`Vector2.length`, `Vector2.UP`) are present. [Examples](docs/GETTING_STARTED.md#vectors-and-other-value-types) |
| No `await` | Use [`after` and `@steps`](docs/GETTING_STARTED.md#waiting), or a `Tween` |
| A Blood class cannot inherit from another Blood class | Share behavior with plain structs, functions, traits, and enums. GDScript can extend a Blood class; C# cannot |
| Unbounded recursion terminates the process rather than isolating the call | Bound recursion depth explicitly |

See [Rules and limits](docs/RULES.md) for details on where engine calls are disallowed, incremental rebuild triggers,
Godot import edge cases, name collisions, threads, and resources.

## Documentation

- [How gdblood compares](docs/COMPARISON.md) — honest matrix against GDScript, Godot C# (.NET), and Rust (`gdext`), plus benchmarks
- [A small game, whole](docs/SMALL_GAME.md) — every file of a working game on one page
- [Getting started](docs/GETTING_STARTED.md) — commands, markers, fields, UI, lists, `check`, `play`, and `game`
- [Sharing an engine](docs/SHARED_ENGINE.md) — sharing one gdblood or engine package across multiple games
- [Rules and limits](docs/RULES.md) — constraints, edge cases, and error isolation
- [Using a Blood extension from C#](docs/CSHARP.md) — C# interop and call costs
- [Platforms](docs/PLATFORMS.md) — Linux, Steam runtime, Windows, macOS, exports, timings, and live reload
- [Code generation](docs/CODEGEN.md) — Godot-to-Blood type mappings, pure-Blood math, and class selection
- [Architecture](docs/ARCHITECTURE.md) — internal runtime, C11 dispatch layer, and `ScriptLanguageExtension` design

Examples: [`hello_ui`](examples/hello_ui), [`callback_checks`](examples/callback_checks) (signals, threads, and error
isolation), [`hello_gdblood`](examples/hello_gdblood) (spinning node), [`town_rules`](examples/town_rules) (pure rules
without Godot), [`inspector`](examples/inspector) (exports and properties), and
[`csharp_interop`](examples/csharp_interop) (calling Blood from C#).

## Contributing

Bug reports, ideas, and pull requests are welcome. [Open an issue](https://github.com/mrkordell/gdblood/issues) if
something is broken or unclear, and read [CONTRIBUTING.md](CONTRIBUTING.md) for development setup and verification
checks. Participation follows the [Code of Conduct](CODE_OF_CONDUCT.md).

For security vulnerabilities, please use the
[private advisory form](https://github.com/mrkordell/gdblood/security/advisories/new) as described in
[SECURITY.md](SECURITY.md).

## Origin

gdblood began as [Den1zzDev/gdblood](https://github.com/Den1zzDev/gdblood), where the C dispatch layer, API generator,
and initial runtime originated. This fork is maintained independently and has not been reviewed or endorsed by Den1zz,
so please report issues here.

gdblood is not affiliated with the Godot Foundation or the makers of Blood.

## License

[MIT](LICENSE). See [NOTICE](NOTICE) and [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) for attribution and
third-party license notices.
