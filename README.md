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
> **Early development.** Blood (`0.0.30`) is a young language and gdblood is moving quickly alongside it. APIs can still
> change before 1.0, so don't bet a production launch on it yet — though what works today is already fast, thorough, and
> very encouraging. `gdblood new` vendors a copy of `gdblood` inside your project so updates happen only when you run
> `gdblood upgrade`.

## Start with an AI agent

Using **Claude Code**, **Codex**, or **Antigravity**? Paste this prompt into a fresh terminal or session to install
`gdblood` + Blood `0.0.30`, scaffold a new Godot project with the `gdblood` agent skill and a passing smoke test, verify
everything end-to-end, and hand you a ready-to-play game:

```text
Set up a new Godot 4 + Blood game with gdblood in ./my-game:
1. Install gdblood and Blood 0.0.30 if missing:
   - macOS / Linux: curl -fsSL https://raw.githubusercontent.com/mrkordell/gdblood/dev/scripts/install.sh | sh
   - Windows (PowerShell): irm https://raw.githubusercontent.com/mrkordell/gdblood/dev/scripts/install.ps1 | iex
2. Verify the environment with `gdblood doctor`.
3. Clone https://github.com/mrkordell/gdblood.git (or use an existing checkout) and run `gdblood new my-game` — this
   creates the Godot project, installs `.agents/skills/gdblood/` automatically, and writes `tests/smoke.play`.
4. Read `my-game/AGENTS.md` and `my-game/.agents/skills/gdblood/SKILL.md`.
5. Run `gdblood/gdblood check` and `gdblood/gdblood play run tests/smoke.play` inside `my-game` and verify both pass.
6. Confirm the project is ready to open in Godot (`my-game/godot/project.godot`) and ask what game we should build next.
```

## Highlights

- **Pure game rules and math.** Blood's effect system (`needs { gdblood.Godot }`) keeps engine calls out of game logic.
  Pure-Blood `Vector2`, `Vector3`, `Quaternion`, `Basis`, `Transform2D`, `Transform3D`, `Rect2`, and `AABB` math, unit
  tests, pure decision tracing (`gdblood_state.Trace`, zero-cost at `-O2` when off), quantitative multi-seed regression
  diffs (`gdblood game compare --stats`), and `gdblood game profile` all run natively without starting Godot.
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
- [Blood](https://github.com/anomalyco/blood#get-started) `0.0.30` (matching version required).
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
| `gdblood new <name>` | Scaffold a Godot + Blood project with `.agents/skills/gdblood/` and passing `tests/smoke.play` (or `new --rules <name>` for pure rules) |
| `gdblood add <project>` | Add Blood packages and the Press-Play editor plugin to an existing Godot project |
| `gdblood setup` | Build the extension and run initial Godot import in a fresh clone or worktree |
| `gdblood check --quick` | Fail-fast type-check, unit tests, hidden engine calls inside `edit`, copy & key-truncation warnings — without Godot |
| `gdblood check` | Everything in `--quick`, plus build, headless `.tscn`/`.tres`/`[sub_resource]`/script validation, signal & orphaned-field checks, and a brief run |
| `gdblood doctor [--json]` | Check Blood version, C compiler/linker, Godot version, `libblood_host`, project imports, and cross-compile SDKs |
| `gdblood test` | Check all extension code and run unit tests without Godot |
| `gdblood watch` | Rebuild and restart on save; live-reload `.tres` resources on Linux (`--build-only` for editor workflows) |
| `gdblood play` | Agent+Human UI, 3D & perf harness on Linux, Windows, and macOS: parallel `.play` runs (`--jobs N`, `--perf`, `expect max_frame_ms`), `start --close` one-shots, `--ui-only` & `.gdblood-play-ignore`, 3D `click-world`/`hover-world`/`camera`, 1-line `audit`, `@N` handles, Turn Deltas, `zoom`, `state`/`diff`/`trace`, visual `record --shots`/`replay`, `say`, and Human Pins — works on GDScript/C# projects too |
| `gdblood game run` / `compare` / `profile` | Run `/// @command` pure rules in release builds, diff against `HEAD`/commits/`cases.jsonl` (with `--stats` for multi-seed mean/median/std, `delta_in_sds`, and `--top K` movers), and profile per-line timing, allocations, and hard budget gates (`--max-us`, `--max-allocs`, `--max-bytes`) without Godot |
| `gdblood docs <query>` | Offline lookup of Godot classes, methods, signals, constants, Blood stdlib, your own symbols, and guides (`docs Button.pressed`, `docs --find`, `docs guides`) |
| `gdblood rename <Old> <New>` | Rename a class or exported field across Blood source, `.tscn`/`.tres` files, and scripts |
| `gdblood upgrade` | Update a project's vendored `gdblood`, manifests, and migrated APIs cleanly (`--dry-run` previews changes) |
| `gdblood update [--check]` | Self-update an installed `gdblood` CLI and `libblood_host` from SHA-256-verified GitHub Releases |
| `gdblood skill install` | Install gdblood's version-matched agent skill (`skills/gdblood/`) into `.agents/skills/gdblood` (`--project` or `--global`) |

## How gdblood compares

An honest comparison of what you get out of the box with **Blood (`gdblood`)** beside **GDScript**, **Godot C# (.NET)**,
and **Rust (`gdext`)** — both where gdblood leads and where the other languages win today. See
[docs/COMPARISON.md](docs/COMPARISON.md) for the full per-language breakdown and detailed takeaways, and
[`benchmarks/run.py`](benchmarks/run.py) ([`benchmarks/README.md`](benchmarks/README.md)) to reproduce every number.

### Out-of-the-box tooling and workflow

| Dimension | GDScript | Godot C# (.NET) | Rust (`gdext`) | Blood (`gdblood`) |
|---|---|---|---|---|
| **Compile-time effect isolation (pure rules without Godot)** | No — any script can call engine APIs; runs inside Godot | Convention / separate `.csproj`; no per-function effect tracking | Separate pure crate without `godot`; any `gdext` fn can call Godot | **Yes** — `needs { gdblood.Godot }` enforced by compiler; pure rules & pure-Blood value math cannot touch Godot, and `check` rejects engine calls in `edit` |
| **Headless unit tests, diffing & profiling** | Boots Godot `--headless` + GUT/GdUnit4; no built-in rule differ | Pure `.csproj` via `dotnet test`; node code needs Godot; no rule differ | Pure crates via `cargo test`; engine code via headless `#[itest]`; no rule differ | **Built in, no Godot boot** — `test`, `game run`, `game compare` (vs `HEAD`/commits/`cases.jsonl`), `game profile` (per-line time, allocations & hard `--max-us` / `--max-allocs` / `--max-bytes` CI gates) |
| **Fast check & error loop** | Instant in editor; dynamic paths fail at runtime; CLI boots Godot | Fast incremental `dotnet build` + Roslyn; scene/signal strings runtime-checked | `cargo check` + `rust-analyzer` without Godot; scene wiring runtime-checked | `check --quick` (fail-fast types, markers, rules, edit-safety, tests, `--json`, no Godot) + full `check` (`.tscn`, `.tres`/`[sub_resource]`, signals, short run) + `doctor`; new Godot classes need `gdblood generate` before plain `blood check` |
| **Built-in scripted UI playtester** | None built in | None built in | None built in | **Built in** (`gdblood play`: parallel `.play` runs with `--jobs`/`--perf` & `expect max_frame_ms`, `start --close`, `--ui-only`/`.gdblood-play-ignore`, 3D `click-world`/`hover-world`/`camera`, 1-line `audit`, `@N` handles, Turn Deltas, pure-Godot `zoom`, visual `record --shots`/`replay`, `say`, Human Pins, `state`/`diff`/`trace`) on Linux, Windows & macOS; works on GDScript/C# too |
| **Press-Play editor plugin & 3-way scene merge** | Native to editor — zero build step, no library skew | Built-in MSBuild on Play; errors block launch | External `cargo build` or custom plugin; stale/missing lib can drop scene fields | **Built in** (zero-Bash on Linux/Windows/macOS): focus pre-build, Play finishes automatically, clickable `file:line` Blood panel, 3-way scene merge + `.your-edits` backups |
| **Real scripts vs GDExtension classes** | Real `Script`, attachable to any node, full `extends` inheritance | Real `CSharpScript`, attachable to any node, full C# inheritance | GDExtension `ClassDB` classes only; no Rust-to-Rust inheritance | **Both:** `@derive(gdblood.Class)` `ClassDB` types **and** attachable `.blood` scripts (`/// @script` / `/// @script global`). **Limit:** no Blood-to-Blood class inheritance |
| **Compile-time checked signals & payload enums** | Runtime-checked signatures & `Variant` payloads; no sum-type enums | `[Signal]` delegates check C#-to-C# signatures; no sum-type payload enums | Typed `#[signal]` compile-time checked; custom payload enums need manual impls | `@derive(gdblood.Signal)` + `/// @handler` compile-time checked; `@derive(gdblood.GodotType)` / `@derive(gdblood.OneOf)` payload enums cross signals cleanly |
| **Resource safety vs lifetimes vs GC** | Ref-counted + manual `queue_free()`; runtime `is_instance_valid` | Tracing GC + `IDisposable`; dangling handles throw at runtime | No GC; `Gd<T>` + explicit lifetimes + runtime `bind_mut` panics on re-entry | **No GC, no lifetimes.** Linear `Ref<T>` catches leaks/double-frees at compile time; `Keep<T>` holds state resources; traps isolate with `file:line` logs. Trade-off: explicit linear handling, no operator overloading |
| **Warm 1-line rebuild speed** | Instant in editor (`0 s`); CLI `--check-only` ~1.6 s | Fast incremental MSBuild (`858 ms` debug / `707 ms` release on bench suite) | Fast warm debug (`736 ms`), slow thin-LTO release (`27.17 s`) on bench suite | Fastest compiled warm debug (**`629 ms`** with `--opt=1`, 2.9×–12.6× faster debug runtime than Rust) & fast warm release (`1.23 s`) on bench suite; shared cross-worktree cache; only referenced Godot classes compile |
| **Cross-platform zero-VS builds** | Nothing to compile | Cross-platform .NET SDK (no VS needed) + export workloads | Cargo + Rustup; Windows MSVC typically needs VS Build Tools | **No Visual Studio or Bash** on Windows (`llvm-mingw`), **Apple Command Line Tools only** on macOS, one-step `install.ps1`/`install.sh` & `gdblood update`, plus `build --target` cross-compiles. macOS signing/notarization not yet automated |
| **Hot reload** | First-class live reload in editor and running game | Editor assembly reload; limited running-game reload | Experimental editor `reloadable = true`; no live game swap | `watch` restarts cleanly on save + live `.tres` reload (Linux); editor `reloadable = true` with state save/restore is **experimental & off by default** |
| **Platform reach** | Desktop, Android, iOS, Web (WASM), consoles | Desktop, Android, iOS; Web experimental/limited | Desktop, Android, iOS, experimental Web (WASM) | **Desktop only today:** Linux `x86-64`, Windows `x64`, macOS `arm64`. No Web, mobile, or console targets yet; live `.tres` reload is Linux-only |
| **Ecosystem & maturity** | Production-proven, built into Godot, huge Asset Library | Production-proven, NuGet, Rider/VS/VS Code debugging | Active, battle-tested, `crates.io`, mature `rust-analyzer` | **Pre-1.0 / early development.** Blood (`0.0.30`) is young with a small ecosystem, evolving APIs, and maturing IDE/LSP support |
| **AI-agent friendliness** | Huge LLM familiarity, instant edit-run, weak static checks & no CLI play loop | Huge LLM familiarity + `dotnet build`, string-based scene/signal wiring | Strong static checks, borrow/lifetime retries, bespoke UI harnesses | 1-page `AGENTS.md`, bundled `skills/gdblood/` (`skill install`), offline `gdblood docs`, `doctor`, `--json` errors with `fix:` hints & honest exit codes (`0`/`1`/`2`), `check`, `play` (parallel `.play` runs, `--perf` hitch gates, `start --close`, `--ui-only`/`.gdblood-play-ignore`, 3D `click-world`/`camera`, 1-line `audit`, `@N` handles, Turn Deltas, pure-Godot `zoom`, visual takes, Human Pins, DVR/trace), `game compare`/`profile`. Trade-off: minimal LLM pretraining on Blood |

### 4-language runtime and build benchmarks

Measured on **AMD Ryzen 7 7700** (Linux `x86_64`), **Godot `4.7.2.stable.mono.official`** (headless, `Engine.max_fps = 0`),
**Blood `0.0.29`** (`#60aab0c7`, `BLOOD_JOBS=2`), **Rust `1.99.1` / `godot` (`gdext`) `0.5.6`** (release `-O3` + thin LTO,
`CARGO_BUILD_JOBS=2`), and **.NET `10.0.403` / `Godot.NET.Sdk 4.7.2`** (Release IL + RyuJIT). Every runtime workload
verifies an identical integer checksum (`mod 1,000,000,007`) across all 6 columns (`--runs 7 --warmup 2`, median ms;
fastest column in each row is bolded; `>1.00×` means Blood release is faster):

| Runtime workload | GDScript (typed) | C# (.NET, Release) | Rust (debug) | Rust (release) | Blood (debug) | Blood (release) | Blood (rel) vs GD | Blood (rel) vs C# | Blood (rel) vs Rust (rel) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **`pure_sim`** (512 entities × 200 steps, 32×32 grid) | 28.98 ms | 0.56 ms | 6.06 ms | **0.46 ms** | 0.48 ms | 0.49 ms | **59.26×** | **1.14×** | 0.94× |
| **`process_ticks`** (2,000 nodes × 5 frames = 10k ticks) | 0.99 ms | 10.44 ms | 2.36 ms | **0.20 ms** | 0.81 ms | 0.33 ms | **2.97×** | **31.35×** | 0.61× |
| **`state_edit_read`** (50k paired edit + read cycles) | 8.40 ms | **0.21 ms** | 21.65 ms | 1.29 ms | 4.94 ms | 2.17 ms | **3.87×** | 0.10× | 0.60× |
| **`signal_storm`** (10k typed signal emits + handlers) | **1.73 ms** | 4.65 ms | 28.03 ms | 2.51 ms | 5.10 ms | 2.14 ms | 0.81× | **2.17×** | **1.17×** |
| **`packed_array_upload`** (20 × 10k MultiMesh3D transforms) | 20.74 ms | 0.82 ms | 2.24 ms | **0.47 ms** | 0.76 ms | 0.54 ms | **38.56×** | **1.52×** | 0.88× |

Build & iteration timings on the benchmark suite (`--jobs 2` across Blood/Rust/C#, truly isolated empty cold caches per
run, warm 1-line edits on the Godot-linked extension package symmetrically; fastest column bolded):

| Language | Cold Debug | Cold Release | Warm 1-Line Debug | Warm 1-Line Release | Warm Type-Error Feedback |
|---|---:|---:|---:|---:|---:|
| **Blood (`gdblood`)** | 9.48 s | 14.70 s | **629 ms** | 1.23 s | **171 ms** (`gdblood check --quick`) |
| **Rust (`gdext`)** | 38.63 s | 78.15 s | 736 ms | 27.17 s | 334 ms (`cargo check`) |
| **C# (.NET)** | **1.63 s** | **1.67 s**† | 858 ms | **707 ms** | 692 ms (`dotnet build --no-restore`) |
| **GDScript** | N/A | N/A | 1.65 s\* | N/A | 1.59 s\* (`godot --check-only`) |

*\*GDScript has no compile step; CLI `--check-only` pays cold Godot startup (~1.6 s), while editor feedback is instant.*

*†C# compiles against pre-compiled NuGet `GodotSharp` binaries and emits IL (no LLVM codegen/LTO).*

**Honest summary:** On Blood `0.0.29` with gdblood's lock-free C11 seqlock plain-state slab (zero `std.Unsafe`, full
trap isolation & live-reload support), Blood release beats Rust `-O3 + LTO` on `signal_storm` (`2.14 ms` vs `2.51 ms`,
**1.17×** faster), stays within 6–12% of Rust on `pure_sim` (`0.49 ms`, **59.3×** faster than GDScript, **1.14×** faster
than C#) and zero-copy `FloatBuffer` uploads (`0.54 ms`, **38.6×** faster than GDScript, **1.52×** faster than C#),
beats GDScript (**2.97×**) and C# (**31.4×**) on direct `State._process` ticks (`0.33 ms`, **3.6×** faster than
`v0.6.1`), beats GDScript (**3.87×**) on `state_edit_read` (`2.17 ms`, **3.3×** faster than `v0.6.1`), and runs
**2.9×–12.6×** faster in debug than Rust debug across all 5 workloads. On iteration speed, Blood `0.0.29` leads **every
compiled toolchain** on warm 1-line debug (`629 ms` vs Rust `736 ms` / C# `858 ms`) and leads all four CLI toolchains
on warm type-error feedback (`171 ms` vs Rust `334 ms`), while beating Rust by **4.1–5.3×** on cold builds and
**22.1×** on warm release (`1.23 s` vs `27.17 s`). Rust release leads `pure_sim` (`0.46 ms`), `_process` ticks
(`0.20 ms`), and `packed_array_upload` (`0.47 ms`); GDScript leads same-node `signal_storm` (`1.73 ms`); C# leads raw
`state_edit_read` (`0.21 ms`, no runtime borrow guard), cold builds (`1.63 s` / `1.67 s`), and warm release
(`707 ms`). Full analysis in [docs/COMPARISON.md](docs/COMPARISON.md).

## Platforms and current limits

### Platforms and CI coverage

- **Linux `x86-64` (primary):** CI runs all examples, memory-leak checks, new-game and existing-project flows, Play in
  the editor, `check`, `play`, `watch`, release exports, C# interop, and 100-reload editor live-reload tests on Godot
  4.7.2 and 4.8. Exporting from Godot or `--export-release` builds a matching release library automatically.
  - Plain Linux builds link against the host glibc and target AVX2 (`x86-64-v3`). See
    [Platforms](docs/PLATFORMS.md) for [Steam's Linux runtime](docs/PLATFORMS.md#glibc),
    [older CPUs (`x86-64-v2`)](docs/PLATFORMS.md#cpu), and
    [debug vs. release micro-timings](docs/PLATFORMS.md#debug-and-release-builds).
- **Windows `x64` & macOS `arm64` (Apple Silicon):** One-step installers (`scripts/install.ps1`, `scripts/install.sh`)
  and `gdblood update` install and verify the native toolchain, and CI verifies 5-package native debug & release builds
  plus real headless Godot 4.7.2 load/run checks (`installer-test.yml`), cross-compiled examples, and native Play in the
  editor (Windows headless with `llvm-mingw`, no Visual Studio or Bash; macOS 15 headless and Metal window with Apple's
  Command Line Tools only). Signed macOS Mach-O `.dylib` binaries pass export verification (`export_plugin.gd`);
  automated exported `.exe`/`.app` packaging, Developer ID signing/notarization, and Windows/macOS source-line backtrace
  tables are not yet automated. See [Platforms](docs/PLATFORMS.md) for the full matrix.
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
