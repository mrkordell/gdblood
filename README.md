# gdblood

[![CI](https://github.com/mrkordell/gdblood/actions/workflows/ci.yml/badge.svg?branch=dev)](https://github.com/mrkordell/gdblood/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

gdblood lets you write Godot nodes and scripts in [Blood](https://github.com/anomalyco/blood), a compiled language with
checked effects and linear types. Your code compiles into a native library that Godot loads as an extension. Your
classes sit beside Godot's own: you can add them to scenes, edit them in the Inspector, and call them from GDScript or
C#.

It runs on Linux (`x86-64`), Windows (`x64`), and macOS (`arm64`, Apple Silicon) with Godot 4.7, 4.7.2, and 4.8. It is
still pre-1.0 and moving fast alongside Blood `0.0.28`. This version is a [fork](#where-it-comes-from), and AI agents
wrote its code under the maintainer's direction.

## Is it for you?

**Try gdblood if** you want compiled native speed for game logic, compile-time checks on signals and pure rules you can
test and profile without opening Godot, or a Godot setup built to work cleanly with AI coding agents. It suits
prototypes, tools, and self-contained game systems, and mixes freely with GDScript or [C#](docs/CSHARP.md).

**Use GDScript if** you want zero build step or are new to Godot. Nearly every tutorial uses it.

**Use C# if** you want a mature compiled ecosystem and first-party Godot support for a game you plan to ship soon.

Pure rules and heavy loops run as compiled native code, and small plain states stay inline in their cell to keep
per-frame `edit`/`read` calls cheap. [Platforms](docs/PLATFORMS.md#debug-and-release-builds) has measured debug vs.
release micro-timings, though we have not benchmarked a full game against GDScript or C# — measure your own workload
with `--release` before moving code purely for speed.

## What it looks like

This is a whole class that counts clicks on a button and updates a label. Every new project starts with it, in
[`main.blood`](starter/my_game/main.blood), and you put your own game in its place:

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

- `@derive(gdblood.Class)` registers the struct as a Godot class. `node` names the engine class it extends, and node
  fields like `label` and `button` bind to matching nodes in the scene (or an explicit path via
  `@gdblood.Class(node: "Box/Label")`).
- `/// @handler` marks a signal handler and generates the typed constant `Main.CLICKED` so mismatched signals fail at
  compile time. Godot calls `_ready`, `_process`, and other overrides by name.
- A function on the state (`Main.State.clicked`) is a pure rule: the compiler keeps Godot out of it, so unit tests and
  headless benchmarks run it directly.
- `changed` updates the screen before the next frame whenever the state actually differs.
- `me` is the object handle (like `self` in GDScript), and `needs { gdblood.Godot }` marks functions that touch the
  engine.

gdblood supports two ways to write Blood classes for Godot: **`@derive(gdblood.Class)` node types** (above, registered
in `ClassDB` alongside built-in nodes) and **real `.blood` Godot scripts** (`/// @script` / `/// @script global`,
attached directly to nodes through a portable C11 `ScriptLanguageExtension` host with Inspector properties, signals,
methods, syntax highlighting, and independent state even when attached to a Blood node class).

## Try it

You need:

- **Linux `x86-64`**, **Windows `x64`**, or **macOS `arm64` (Apple Silicon)** — see [Platforms](docs/PLATFORMS.md) for
  Windows (`llvm-mingw`, no Visual Studio or Bash) and macOS (Apple's Command Line Tools only, no Xcode, Homebrew, or
  Bash) tool setup.
- [Blood](https://github.com/anomalyco/blood#get-started) `0.0.28`. Other versions may not build gdblood.
- Clang 16+ on Linux (or `llvm-mingw` on Windows / Apple's Command Line Tools on macOS). You write no C yourself.
- Godot 4.7, 4.7.2, or 4.8 as `godot` on your `PATH` (or set `GODOT` to its full path).

```sh
git clone https://github.com/mrkordell/gdblood.git
gdblood/gdblood new my-game
```

Open `my-game/godot/project.godot` in Godot and press **Play**:

- Returning focus to the editor starts a background build of changed Blood code ahead of time, and pressing Play
  finishes or runs it automatically (on macOS, Play offers to install Command Line Tools if they are missing).
- If your code does not compile, Play stops before launching and shows clickable `file:line` diagnostics in the
  **Blood** panel.
- If the editor's loaded library is missing or older than your source, gdblood protects your scene edits instead of
  letting Godot drop unknown classes or fields (three-way merging `.tscn`/`.tres` files, or writing `.your-edits`
  backups when a merge is not possible).

For a Godot project you already have, `gdblood/gdblood add my-game` sets up Blood
[beside what is there](docs/GETTING_STARTED.md#adding-blood-to-a-game-you-already-have).

From the terminal, `gdblood/gdblood watch` rebuilds and restarts the game on code saves (and live-applies changed
`.tres` [resource tweaks](docs/GETTING_STARTED.md#tuning-numbers-while-the-game-runs) on Linux while keeping the old
game open if a build fails). Run unit tests without Godot via `gdblood/gdblood test`.

**Next:** [Getting started](docs/GETTING_STARTED.md) covers all commands and idioms, and
[A small game, whole](docs/SMALL_GAME.md) puts every file of a working game on one page.

## Built for developers and coding agents

gdblood ships with a self-contained CLI workflow designed so both humans and AI coding agents can look up APIs, catch
mistakes fast, playtest headlessly, and profile pure rules from the terminal. Every new game also includes a single-page
`AGENTS.md` with the commands and Blood idioms needed to start right away.

- **Fast, structured checks (`gdblood check --quick` / `check`):**
  [`check --quick`](docs/GETTING_STARTED.md#is-it-good) fail-fast type-checks Blood code, runs unit tests, catches
  engine calls hidden inside `edit` blocks, and warns on silent copies and integer-key truncation — without waiting for
  Godot. Full `gdblood check` also builds, opens every scene and script in headless Godot, checks signal connections
  and orphaned scene fields, and runs the main scene briefly. It reports multiple mistakes together with `file:line`
  and suggested fixes, supports `--json`, and exits honestly (`0` good, `1` problems found, `2` could not check).
- **Scriptable headless playtesting (`gdblood play`, Linux):**
  Drive a running Godot game interactively or from `.play` scripts
  ([`press`, `click`, `drag`, `hover`, `look`, `places`, `tree`, `get $Node.field`, `expect`, `wait`, `keep`, `step`,
  `shot`, `again`](docs/GETTING_STARTED.md#playing-without-a-screen)). Debug builds expose targeted single-field reads
  and an `O(1)` per-object state-version counter, and `.play` checks fail if an input changed nothing or an `expect`
  was already true beforehand. Works on plain GDScript and C# Godot projects too.
- **Headless rule runner, regression diffing, and profiler (`gdblood game`):**
  Mark pure-Blood rules with `/// @command`, then [run (`game run`), regression-compare against `HEAD`, another commit,
  or multi-case `cases.jsonl` files (`game compare`), and profile with per-line timing and peak memory (`game profile`,
  `--with HEAD`)](docs/GETTING_STARTED.md#game-commands) in compiled release builds — without starting Godot.
- **Self-contained CLI docs and project tools (`docs`, `new`, `add`, `setup`, `watch`, `rename`, `upgrade`):**
  `gdblood docs` answers Godot classes, methods, signals, constants, Blood's standard library, your own classes and
  handlers, and the guides without booting Godot (`docs Button.pressed`, `docs --find`, `docs guides`). `gdblood rename`
  safely renames classes or exported fields across Blood code, scenes, resources, and scripts; `setup` prepares fresh
  clones; `upgrade` migrates a project to a newer gdblood.

## What works today

- **Godot's API and exports.** Every class a running game uses, under Godot's own names, with its methods, signals,
  Inspector properties, and GDScript global functions (`lerp`, `randf`, etc.). Only the classes your code references
  are compiled. Exporting from Godot or `--export-release` automatically builds a matching release library.
- **Pure-Blood math and rich types.** Pure-Blood `Vector2`, `Vector3`, `Quaternion`, `Basis`, `Transform2D`,
  `Transform3D`, `Rect2`, and `AABB` math runs in rules and `blood test` without `needs { gdblood.Godot }`.
  Payload enums work in `@derive(gdblood.GodotType)` and `@derive(gdblood.Signal)`. Typed `Callback<A, R>` hooks erase
  the target class while checking argument and return types at compile time. Linear `Ref<T>` handles
  (`until_return()`, `to_variant()`, `release()`) catch resource leaks and double-frees at compile time.
- **Fast inline state and safe multithreading.** Small plain states (up to 128 bytes) stay inline in their cell without
  heap allocation. `@background` jobs, `Frozen<T>` immutable shared snapshots, and `par_map` run heavy work on worker
  threads with progress, cancellation, and main-thread callbacks, while the compiler refuses engine calls inside them.
- **Runtime error isolation.** Ordinary runtime errors — a bad list index, integer overflow, or freed object — end only
  that call, log `file:line` and a Blood backtrace (on Linux, including in release exports), and keep the game running.

![A panel with a title, a meter filled to 7 of 10 and an "Add one" button](docs/hello_ui.png)

*[`examples/hello_ui`](examples/hello_ui): the panel, its styling and the meter are all written in Blood.*

## What to expect

**Pre-1.0 and changing.** Blood is `0.0.28`, and both Blood and gdblood still make breaking changes. `gdblood new` puts
a copy of gdblood inside your game so it only changes when you run `gdblood upgrade`. Keep the matching Blood version.

**Platforms and CI.**
- **Linux `x86-64`:** Primary target. GitHub CI runs the examples, memory-leak checks, new-game and existing-project
  flows, Play in the editor, `check`, `play`, `watch`, exports, the C# example, and 100-reload live-reload tests on
  Godot 4.7.2 and 4.8.
- **Windows `x64` & macOS `arm64` (Apple Silicon):** GitHub CI tests cross-compiled examples and native Play in the
  editor (Windows headless with `llvm-mingw`, no Visual Studio or Bash; macOS 15 headless and Metal window with Apple's
  Command Line Tools only). Automatic downloads of the Windows/macOS tool binaries, exported Windows/macOS apps, code
  signing, and notarization are not built or verified yet. See [Platforms](docs/PLATFORMS.md) for the exact matrix.
- **Desktop only for now.** No Web, mobile, or console targets yet. `gdblood play` and live `.tres` resource reloading
  are Linux-only.

**Shipping Linux builds.** A plain Linux build links against your machine's glibc and targets AVX2 (`x86-64-v3`).
Platforms explains how to build for [Steam's Linux runtime](docs/PLATFORMS.md#glibc) and
[older CPUs](docs/PLATFORMS.md#cpu).

**Editor live reload is off and experimental.** `watch` restarts the game cleanly. On Linux you can set
`reloadable = true` in `.gdextension` to reload in place while keeping open scene state, but scripts that call scene
objects from their own threads have crashed the editor during reloads. Save your work and
[read this first](docs/PLATFORMS.md#reloading-in-the-editor) before turning it on.

Language and API limits you will meet while writing code:

| Limit | What to do |
|---|---|
| Vectors have no operators, so `position + step` does not compile | Write `position.add(step)` and `step.scale(2.0)`, and `tug.add_position_x(way)` for `tug.position.x += way`. Godot's methods and constants (`Vector2.length`, `Vector2.UP`) are all there. [Examples](docs/GETTING_STARTED.md#vectors-and-other-value-types) |
| There is no `await` | [`after` and `@steps`](docs/GETTING_STARTED.md#waiting), or a `Tween` |
| A Blood class cannot extend another Blood class | Share functions, plain structs, and enums. GDScript can extend a Blood class, C# cannot |
| Endless recursion ends the whole game, not only the call | Give recursion a limit |

[Rules and limits](docs/RULES.md) has the rest: where not to call the engine, build speed after certain changes, a crash
in Godot's import, names that clash with Godot's, threads, and resources.

## Documentation

- [A small game, whole](docs/SMALL_GAME.md): all its files on one page
- [Getting started](docs/GETTING_STARTED.md): commands, markers, fields, screens, lists, `check`, `play`, and `game`
- [Sharing an engine](docs/SHARED_ENGINE.md): several games with one gdblood, or one engine of your own
- [Rules and limits](docs/RULES.md): what to watch for, and what happens when something goes wrong
- [Using a Blood extension from C#](docs/CSHARP.md)
- [Platforms](docs/PLATFORMS.md): Linux, Steam, Windows, macOS, exports, and live reload
- [Code generation](docs/CODEGEN.md): what each Godot type becomes in Blood, pure-Blood math, and choosing classes
- [Architecture](docs/ARCHITECTURE.md): how gdblood works inside

More code to read: [signals, threads and errors](examples/callback_checks), [a spinning node](examples/hello_gdblood),
[pure rules without Godot](examples/town_rules), and [Blood called from C#](examples/csharp_interop).

## Help and contributing

Something broken or unclear? [Open an issue](https://github.com/mrkordell/gdblood/issues). For a security problem,
please use the [private form](https://github.com/mrkordell/gdblood/security/advisories/new) instead, as
[Security](SECURITY.md) explains.

Contributions are welcome, written by hand, with AI, or both. Just say which.
[Contributing](CONTRIBUTING.md) has the setup and the checks, and there is a [Code of Conduct](CODE_OF_CONDUCT.md).

## Where it comes from

gdblood was started by [Den1zz](https://github.com/Den1zzDev/gdblood). The C layer, the generator that reads Godot's API
and the first runtime come from there. This fork has its own maintainer. Den1zz has not reviewed or endorsed it, so
please report problems with it here.

**AI wrote most of this.** AI agents (Claude and Antigravity/Gemini) wrote the code and documentation added in this
fork. The fork's maintainer directed them, and other AI agents reviewed the work. The original project says that most of
its first code and documentation was written with AI help too.

gdblood is not affiliated with the Godot Foundation or the makers of Blood.

## License

[MIT](LICENSE), like the original. See also [NOTICE](NOTICE) and
[the licenses of other work included here](THIRD_PARTY_LICENSES.md).
