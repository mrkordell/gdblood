# gdblood

[![CI](https://github.com/mrkordell/gdblood/actions/workflows/ci.yml/badge.svg?branch=dev)](https://github.com/mrkordell/gdblood/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

**The fastest, agent-first way to build Godot 4 games in [Blood](https://github.com/anomalyco/blood).**

`gdblood` (`v0.8.0`, Blood `0.0.30`+, Godot `4.7` / `4.7.2` / `4.8`) turns Godot 4 into a native, type-safe,
agent-ready game studio built around three pillars:

1. **The best way to build a Godot game** — `@derive(gdblood.Class)` `ClassDB` classes, attachable `.blood` scripts
   (`/// @script`), compile-time checked signals and effects (`needs { gdblood.Godot }`), linear `Ref<T>` ownership
   without GC pauses or Rust lifetimes, and zero-Bash Press-Play integration on **Linux (`x86-64`)**, **Windows
   (`x64`)**, and **macOS (`arm64`, Apple Silicon)**.
2. **The fastest way to build and run a Godot game** — **`141 ms`** CLI type-error feedback, **`521 ms`** warm debug
   rebuilds, **`1.00 s`** warm release rebuilds (**21.7×** faster than Rust thin-LTO), **`0.69 MiB`** release binaries,
   and native runtime speed **3.0×–13.6× faster than Rust debug** and up to **55.7× faster than GDScript**.
3. **The best way to build a Godot game with AI agents and humans in the loop** — one-prompt Day-0 scaffolding,
   bundled agent skills, offline API docs, fail-fast `check`, pure-Blood simulation tracing and multi-seed stats,
   scripted 2D/3D playtesting, automated UI/3D/clearance audits, and `BASE..HEAD` visual diff contact sheets.

> [!NOTE]
> **Pre-1.0 / active development.** Blood (`0.0.30`) is a young language and `gdblood` moves quickly alongside it. APIs
> can still evolve before 1.0, so don't bet a commercial launch on it yet — though what works today is fast, tested
> end-to-end across Linux, Windows, and macOS, and vendored inside each project (`gdblood/`) so upgrades happen only
> when you run `gdblood upgrade`.

---

## Start with an AI agent

Paste one sentence into **Claude Code**, **Codex**, or **Antigravity**:

```text
Install gdblood from https://github.com/mrkordell/gdblood and build me a Godot 4 game in ./my-game.
```

Or add the agent skill directly (`npx skills add mrkordell/gdblood`), or install the toolchain yourself in one line
(installs `gdblood`, Blood `0.0.30`, and the `gdblood` agent skill into `~/.agents/skills/gdblood` automatically):

- **macOS (`arm64`) / Linux (`x86-64`):**
  ```sh
  curl -fsSL https://raw.githubusercontent.com/mrkordell/gdblood/dev/scripts/install.sh | sh
  ```
- **Windows (`x64`, PowerShell — no Visual Studio or Bash required):**
  ```powershell
  irm https://raw.githubusercontent.com/mrkordell/gdblood/dev/scripts/install.ps1 | iex
  ```

Then scaffold a project in one command (zero `git clone`, zero `--gdblood`):

```sh
gdblood new my-game                    # 2D starter (default); or `--template 3d` for a 3D Forward+ starter
cd my-game && gdblood check && gdblood play run tests/smoke.play
```

**What `gdblood new my-game` gives you out of the box:**

- `my_game/` — starter Blood package with a working `@derive(gdblood.Class)` scene root, pure rule function, reactive
  `changed` UI sync, and unit test.
- `godot/` — ready-to-open Godot 4 project with `addons/gdblood/` Press-Play plugin and `.gdextension` wired up.
- `AGENTS.md` + `CLAUDE.md` + `.agents/skills/gdblood/` — concise project guide and full offline-first agent skill
  (automatically refreshed on `gdblood upgrade`).
- `tests/smoke.play` — passing end-to-end playtest that boots the scene, clicks the button, asserts state + label text,
  runs `audit --fail-on error`, and captures a screenshot.
- `gdblood/` — vendored copy of `gdblood` (automatically discovered by installed `gdblood` from any folder inside the
  project, and automatically bootstrapped in fresh worktrees).

---

## Why teams and agents choose gdblood

- **Pure rules enforced by the compiler.** Engine calls require `needs { gdblood.Godot }`. Pure-Blood math
  (`Vector2`, `Vector3`, `Quaternion`, `Basis`, `Transform2D`, `Transform3D`, `Rect2`, `AABB`), unit tests, zero-cost
  structured decision tracing (`gdblood_state.Trace`, dead-code-eliminated at `-O2` under `Trace.Off`), trace-level
  decision diffs (`gdblood game run/compare --trace` pinpointing the first differing decision across `--with` commits or
  `--set` counterfactuals, plus `--lto off|thin|full`), multi-seed statistical diffs (`gdblood game compare --stats`),
  and per-line profiling with hard CI budgets (`gdblood game profile --max-us --max-allocs --max-bytes`) all run
  natively without launching Godot.
- **Native speed without C++ glue, GC pauses, or Rust lifetimes.** Small plain states (`<= 128 B`) live in a
  per-cell C11 seqlock slab with zero heap allocation and zero `std.Unsafe` in `pkg/gdblood/`. Linear `Ref<T>` and
  `FloatBuffer` catch leaks and double-frees at compile time; `Keep<T>` holds resources cleanly in state; ordinary
  runtime faults isolate to the failing callback with `file:line` logs instead of crashing the game.
- **First-class Godot integration — classes *and* real scripts.** Write `@derive(gdblood.Class)` `ClassDB` nodes or
  attach real `.blood` scripts (`/// @script` / `/// @script global`) via a portable C11 `ScriptLanguageExtension`
  host. Mix freely with GDScript and [C#](docs/CSHARP.md). Only the Godot classes your code references are compiled.
- **Press Play and stay safe on Linux, Windows, and macOS.** Native zero-Bash editor plugin with guided local setup, a
  live first-launch progress banner (step, elapsed time, rolling log tail, clickable **Cancel**), focus-triggered
  background pre-builds, clickable `file:line` diagnostics in the **Blood** panel, embedded `GDBLOOD_OWNED_LIBRARY_V1`
  binary ownership (clean `git pull` rebuilds without stale `.dll`/`.dylib` traps), and 3-way scene merging with
  `.your-edits` backups.
- **Built-in 2D/3D visual QA, audits & human-in-the-loop playtesting.** Drive any Godot scene with `gdblood play`:
  Forward+ renderer honesty (`--renderer auto|forward_plus|mobile|gl_compatibility`, `--display xvfb|inherit`, renderer
  telemetry on every `shot`/`status`), parallel `.play` runs (`--jobs`, `--perf`, `expect max_frame_ms`), static
  `play lint` (auto-run in `check`), `start --close`, build-first warm-restart `play reload [--replay]` (`/// @save_state`),
  3D/2D `click-world`/`hover-world`/`drag-world`, `group:<name>`, `hold`/`release` chord proofs, `mouse-delta`,
  `call`/`/// @query`, Blood enum `expect` (`== "Variant"` & `._variant`), `camera`/`camera2d`, zero-code debug `overlay`
  (`wireframe`, `overdraw`, `collisions`, `bounds`, `ui-boxes`, `clearance`, plus custom `gdblood_overlay_provider`),
  named `shot` + `--sheet` contact sheets, `play diff-shots BASE..HEAD FILE.play` Before/After/Diff sheets, headless
  12k-mesh spatial-hash `audit --geometry` + `audit --clearance` + `audit --ui`, live `state`/`diff`/`trace`, and
  interactive Human Pins (`F9` / `Ctrl+Shift+Click`, exportable to `.play` via `play pins --to-test` / `--from-file`).
- **Built for multi-worktree agent teams.** Re-entrant `.gdblood/turn` workspace locking, Blood `0.0.30` K2 store
  contention auto-retry + clear exit `2` diagnosis, automatic `.gdblood/engine` bootstrap and content-addressed
  `.godot/imported` CoW cache (with `.md5` sidecars) in fresh worktrees, `--affected[=BASE]` change-scoped `check`/`test`,
  shared cross-worktree build cache, Linux-hosted `gdblood check --targets linux,macos,windows|all`, and a copy-paste
  [playable-builds CI recipe](docs/PLATFORMS.md#ci-playable-builds-on-push).

---

## What Blood in Godot looks like

Every new project starts with this complete class in [`starter/my_game/main.blood`](starter/my_game/main.blood):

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

- `@derive(gdblood.Class)` registers the struct as a Godot class. `node` selects the engine base class, and typed node
  fields (`label`, `button`) auto-bind to matching children (or an explicit path via `@gdblood.Class(node: "Box/Label")`).
- `/// @handler` marks a signal handler and generates the typed constant `Main.CLICKED` so mismatched signal signatures
  fail at compile time.
- Methods on `Main.State` are pure rules — the compiler keeps Godot out of them, so unit tests, pure decision traces,
  and headless simulations run directly at native speed.
- `changed` runs after `_ready` and before the next frame whenever state actually mutated.
- Attach `.blood` scripts directly to any node with `/// @script` (or `/// @script global`) for per-instance script
  workflows.

![A panel with a title, a meter filled to 7 of 10 and an "Add one" button](docs/hello_ui.png)

*[`examples/hello_ui`](examples/hello_ui): the panel, styling, and meter are written in Blood.*

---

## Manual quick start

### 1. Install `gdblood`, Blood `0.0.30`, and the agent skill

- **macOS (`arm64`) / Linux (`x86-64`):**
  ```sh
  curl -fsSL https://raw.githubusercontent.com/mrkordell/gdblood/dev/scripts/install.sh | sh
  ```
- **Windows (`x64`, PowerShell — no Visual Studio or Bash required):**
  ```powershell
  irm https://raw.githubusercontent.com/mrkordell/gdblood/dev/scripts/install.ps1 | iex
  ```
- Install **Godot 4.7, 4.7.2, or 4.8** (`godot` on `PATH` or `GODOT=/path/to/godot`), then run `gdblood doctor`. See
  [Platforms](docs/PLATFORMS.md) for offline/manual setup and compiler requirements.

### 2. Create a project or add Blood to an existing Godot project

```sh
# New project (fetches & caches the verified starter bundle automatically; vendors gdblood/, installs skill, writes tests/smoke.play)
gdblood new my-game

# Or add Blood beside existing GDScript/C# in an existing Godot project:
# gdblood add ./existing-game
```

*(Working offline from a local checkout? Pass `--gdblood /path/to/gdblood` or run `./gdblood/gdblood new my-game`.)*

### 3. Verify and press Play

```sh
cd my-game
gdblood check                                          # types, tests, build, .tscn/.tres checks, 120-frame run
gdblood play run tests/smoke.play --sheet .gdblood/smoke-sheet.png
gdblood watch                                          # live rebuild on save (+ live .tres reload on Linux)
```

Or open `my-game/godot/project.godot` in Godot and press **Play**: the first-launch progress banner shows live compile
steps, returning focus pre-builds changed Blood files in the background, errors open clickable `file:line` diagnostics
in the **Blood** panel, and 3-way scene merge protects your scene edits.

**Next:** [Getting started](docs/GETTING_STARTED.md) covers every command and idiom, and
[A small game, whole](docs/SMALL_GAME.md) puts every file of a working game on one page.

---

## CLI toolchain

Verification commands support `--json` and return consistent exit codes (`0` pass, `1` issues found, `2` could not run
— e.g. missing SDK or Blood K2 store contention). Installed `gdblood` automatically discovers a project's vendored
`gdblood/` folder beside `workspace.blood`.

| Command | What it does |
|---|---|
| `gdblood new [--template 2d\|3d] <name>` | Scaffold a 2D (default) or 3D Forward+ Godot + Blood project with vendored `gdblood/`, `.agents/skills/gdblood/`, `AGENTS.md`, and passing `tests/smoke.play` (fetches & caches the verified source bundle automatically; pass `--gdblood <dir>` offline, or `--rules` for pure rules) |
| `gdblood add <project>` | Add Blood packages and the Press-Play editor plugin beside existing GDScript or C# code |
| `gdblood setup` | Build the extension and run initial Godot import in a fresh clone or worktree, hydrating `.godot/imported` automatically from a content-addressed CoW cache with `.md5` sidecars (`check`/`test`/`build`/`play`/`game` also auto-bootstrap missing `.gdblood/engine`) |
| `gdblood check [--quick] [--affected[=BASE]] [--targets LIST]` | Fail-fast type-check, markers, rules, unit tests (optionally git-scoped via `--affected[=BASE]`), static `play_lint` on `tests/*.play`, hidden engine calls inside `edit`, copy warnings (`--quick`, no Godot); full `check` adds build, `.tscn`/`.tres`/`[sub_resource]`/signal validation, and 120-frame run; `--targets linux,macos,windows\|all` cross-compiles in isolated `.gdblood/cross/<target>/` |
| `gdblood doctor [--json]` | Check Blood version pin, C compiler/linker, Godot version, `libblood_host`, project imports, and cross-compile SDKs |
| `gdblood test [-k PATTERN] [--affected[=BASE]]` | Check all extension code and run Blood unit tests without Godot (`--affected[=BASE]` scopes to git-changed packages and reverse dependents) |
| `gdblood build [--release] [--target TARGET]` | Build native or cross-compiled desktop extensions (`linux-x86_64`, `windows-x86_64`, `macos-arm64`, `macos-x86_64`, `all`) with embedded ownership marker & `.made-from` hashes |
| `gdblood watch` | Rebuild and restart on save; live-reload `.tres` resources on Linux (`--build-only` for editor workflows) |
| `gdblood play` | 2D/3D Agent+Human playtest & visual QA harness on Linux, Windows, and macOS: Forward+ renderer honesty (`--renderer`, `--display`, telemetry on `shot`/`status`), parallel `.play` runs (`--jobs`, `--perf`, `--sheet OUT.png`, `expect max_frame_ms`), static `play lint`, `play reload [--replay]` (`/// @save_state`), `diff-shots BASE..HEAD FILE.play`, `start --close`, `--ui-only`/`.gdblood-play-ignore`, 3D/2D `click-world`/`hover-world`/`drag-world`, `group:<name>`, `hold`/`release` chord proofs, `mouse-delta`, `call`/`/// @query`, Blood enum `expect`, `camera`/`camera2d`, zero-code `overlay` + `gdblood_overlay_provider`, headless `audit` (`--ui`, 12k-mesh `--geometry`, `--clearance`), `@N` handles, Turn Deltas, pure-Godot `zoom`, visual `record --shots`/`replay`, `say`, Human Pins (`F9` + `play pins --to-test` / `--from-file`), `state`/`diff`/`trace` — works on GDScript/C# projects too |
| `gdblood game run \| compare \| profile` | Run `/// @command` pure rules in release without Godot (`--lto off\|thin\|full`), diff against `HEAD`/commits/`cases.jsonl` (`--trace` pinpoints the first differing `Trace` decision across `--with` or `--set` counterfactuals; `compare --stats [--top K] [--json]` for multi-seed mean/median/std, `delta_in_sds`, and top movers), and profile per-line timing & allocations with hard `--max-us` / `--max-allocs` / `--max-bytes` CI gates |
| `gdblood docs <query>` | Offline lookup of Godot classes, methods, signals, constants, Blood stdlib, your own symbols, and guides (`docs Button.pressed`, `docs --find as_node`, `docs guides`) |
| `gdblood rename <Old> <New>` | Rename a class or exported field across Blood source, `.tscn`/`.tres` files, and scripts (`--dry-run` previews) |
| `gdblood upgrade` | Update a project's vendored `gdblood/`, plugin, `.agents/skills/gdblood/`, manifests, and migrated APIs (`--dry-run` previews) |
| `gdblood update [--check] [--version TAG]` | Self-update installed `gdblood` CLI + `libblood_host` from SHA-256-verified GitHub Releases |
| `gdblood skill install [--project\|--global]` | Install version-matched agent skill (`skills/gdblood/`) into `.agents/skills/gdblood` or `~/.agents/skills/gdblood` |

---

## How gdblood compares

An honest comparison of **Blood (`gdblood v0.7.0`)** beside **GDScript**, **Godot C# (.NET)**, and **Rust (`gdext`)** —
both where `gdblood` leads and where the other languages win today. Full breakdown in
[docs/COMPARISON.md](docs/COMPARISON.md); reproduce every benchmark with [`benchmarks/run.py`](benchmarks/run.py)
([`benchmarks/README.md`](benchmarks/README.md)).

### Out-of-the-box tooling and workflow

| Dimension | GDScript | Godot C# (.NET) | Rust (`gdext`) | Blood (`gdblood v0.7.0`) |
|---|---|---|---|---|
| **Compile-time effect isolation & pure decision tracing** | No — any script can call engine APIs; runs inside Godot | Convention / separate `.csproj`; no per-function effect tracking | Separate pure crate without `godot`; any `gdext` fn can call Godot | **Yes** — `needs { gdblood.Godot }` enforced by compiler; pure rules, pure-Blood math, and zero-cost `gdblood_state.Trace` (`Trace.Off` DCE at `-O2`, `Trace.Buffer` in tests, `GodotTrace` in Godot) run without Godot; `check` rejects engine calls in `edit` |
| **Headless unit tests, multi-seed diffs & profiling** | Boots Godot `--headless` + GUT/GdUnit4; no rule differ | Pure `.csproj` via `dotnet test`; node code needs Godot; no rule differ | Pure crates via `cargo test`; engine code via headless `#[itest]`; no rule differ | **Built in, no Godot boot** — `test`, `game run`, `game compare` (bit-exact diff + `--stats [--top K]` multi-seed `delta_in_sds` & top movers), `game profile` (per-line timing, allocs & hard CI budget gates) |
| **Fast check & cross-target loop** | Instant in editor; dynamic paths fail at runtime; CLI boots Godot | Fast incremental `dotnet build` + Roslyn; scene/signal strings runtime-checked | `cargo check` + `rust-analyzer` without Godot; scene wiring runtime-checked | `check --quick` (`141 ms` warm type-error, no Godot) + full `check` (`.tscn`, `.tres`/`[sub_resource]`, signals, short run) + Linux-hosted `check --targets linux,macos,windows\|all` + `doctor`; new Godot classes need `gdblood generate` before plain `blood check` |
| **Built-in 2D/3D playtester, audits & visual diffs** | None built in | None built in | None built in | **Built in** (`gdblood play`: parallel `.play` runs with `--jobs`/`--perf`/`--sheet` & `expect max_frame_ms`, `diff-shots BASE..HEAD FILE.play`, `start --close`, 3D `click-world`/`camera` & 2D `camera2d`, zero-code `overlay` + `gdblood_overlay_provider`, headless 12k-mesh `audit --geometry` + `--clearance` + `--ui`, `@N` handles, Turn Deltas, `zoom`, `record --shots`/`replay`, `say`, Human Pins, `state`/`diff`/`trace`); works on GDScript/C# too |
| **Press-Play editor plugin & 3-way scene merge** | Native to editor — zero build step, no library skew | Built-in MSBuild on Play; errors block launch | External `cargo build` or custom plugin; stale/missing lib can drop scene fields | **Built in** (zero-Bash on Linux/Windows/macOS): guided setup, live first-launch progress banner, focus pre-build, clickable `file:line` Blood panel, embedded binary ownership marker (`git pull`-safe), 3-way scene merge + `.your-edits` backups |
| **Real scripts vs GDExtension classes** | Real `Script`, attachable to any node, full `extends` inheritance | Real `CSharpScript`, attachable to any node, full C# inheritance | GDExtension `ClassDB` classes only; no Rust-to-Rust inheritance | **Both:** `@derive(gdblood.Class)` `ClassDB` types **and** attachable `.blood` scripts (`/// @script` / `/// @script global`). **Limit:** no Blood-to-Blood class inheritance |
| **Compile-time checked signals & payload enums** | Runtime-checked signatures & `Variant` payloads; no sum-type enums | `[Signal]` delegates check C#-to-C# signatures; no sum-type payload enums | Typed `#[signal]` compile-time checked; custom payload enums need manual impls | `@derive(gdblood.Signal)` + `/// @handler` compile-time checked; `@derive(gdblood.GodotType)` / `@derive(gdblood.OneOf)` payload enums cross signals cleanly |
| **Resource safety vs lifetimes vs GC** | Ref-counted + manual `queue_free()`; runtime `is_instance_valid` | Tracing GC + `IDisposable`; dangling handles throw at runtime | No GC; `Gd<T>` + explicit lifetimes + runtime `bind_mut` panics on re-entry | **No GC, no lifetimes.** Linear `Ref<T>` catches leaks/double-frees at compile time; `Keep<T>` holds state resources; traps isolate with `file:line` logs. Trade-off: explicit linear handling, no operator overloading |
| **Warm 1-line rebuild speed** | Instant in editor (`0 s`); CLI `--check-only` `242 ms` | `552 ms` debug / **`527 ms`** release (IL emit) | **`385 ms`** debug, `21.70 s` thin-LTO release | `521 ms` debug (`--opt=1`, **3.0×–13.6×** faster debug runtime than Rust) & **`1.00 s`** release (**21.7×** faster than Rust); shared cross-worktree cache; only referenced Godot classes compile |
| **Cross-platform zero-VS builds & CI** | Nothing to compile | Cross-platform .NET SDK (no VS needed) + export workloads | Cargo + Rustup; Windows MSVC typically needs VS Build Tools | **No Visual Studio or Bash** on Windows (`llvm-mingw`), **Apple Command Line Tools only** on macOS, one-step installers & `gdblood update`, `build --target` & `check --targets`, plus copy-paste playable-builds CI workflow. macOS signing/notarization not yet automated |
| **Hot reload** | First-class live reload in editor and running game | Editor assembly reload; limited running-game reload | Experimental editor `reloadable = true`; no live game swap | `watch` restarts cleanly on save + live `.tres` reload (Linux); editor `reloadable = true` with state save/restore is **experimental & off by default** |
| **Platform reach** | Desktop, Android, iOS, Web (WASM), consoles | Desktop, Android, iOS; Web experimental/limited | Desktop, Android, iOS, experimental Web (WASM) | **Desktop only today:** Linux `x86-64`, Windows `x64`, macOS `arm64`. No Web, mobile, or console targets yet; live `.tres` reload is Linux-only |
| **Ecosystem & maturity** | Production-proven, built into Godot, huge Asset Library | Production-proven, NuGet, Rider/VS/VS Code debugging | Active, battle-tested, `crates.io`, mature `rust-analyzer` | **Pre-1.0 / early development.** Blood (`0.0.30`) is young with a small ecosystem, evolving APIs, and maturing IDE/LSP support |
| **AI-agent & human-in-the-loop readiness** | Huge LLM familiarity, instant edit-run, weak static checks & no CLI play loop | Huge LLM familiarity + `dotnet build`, string-based scene/signal wiring | Strong static checks, borrow/lifetime retries, bespoke UI harnesses | **Agent-first out of the box:** copy-paste Day-0 prompt, `gdblood new` auto-installs `AGENTS.md` + `.agents/skills/gdblood/` + `tests/smoke.play`, offline `gdblood docs`, `doctor`, `--json` diagnostics with `fix:` hints & honest exit codes (`0`/`1`/`2`), K2 contention retry & fresh-worktree auto-bootstrap, full `play` / `audit` / `diff-shots` / `game compare --stats` / pure `Trace`. Trade-off: minimal LLM pretraining on Blood |

### 4-language runtime and build benchmarks (`gdblood v0.7.0`, Blood `0.0.30`)

Measured on **AMD Ryzen 7 7700** (Linux `x86_64`), **Godot `4.7.2.stable.mono.official`** (headless, `Engine.max_fps = 0`),
**Blood `0.0.30`** (`#b47e811c`, store vintage `#0a10e4f8`, `BLOOD_JOBS=2`), **Rust `1.99.1` / `godot` (`gdext`) `0.5.6`**
(release `-O3` + thin LTO, `CARGO_BUILD_JOBS=2`), and **.NET `10.0.403` / `Godot.NET.Sdk 4.7.2`** (Release IL + RyuJIT).
Every runtime workload verifies an identical integer checksum (`mod 1,000,000,007`) across all 6 columns (`--runs 7 --warmup 2`,
median ms; fastest column in each row is bolded; `>1.00×` means Blood release is faster):

| Runtime workload | GDScript (typed) | C# (.NET, Release) | Rust (debug) | Rust (release) | Blood (debug) | Blood (release) | Blood (rel) vs GD | Blood (rel) vs C# | Blood (rel) vs Rust (rel) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **`pure_sim`** (512 entities × 200 steps, 32×32 grid) | 26.50 ms | 0.57 ms | 6.26 ms | 0.47 ms | **0.46 ms** | 0.48 ms | **55.68×** | **1.20×** | 0.98× |
| **`process_ticks`** (2,000 nodes × 5 frames = 10k ticks) | 0.97 ms | 10.40 ms | 2.47 ms | **0.21 ms** | 0.77 ms | 0.34 ms | **2.89×** | **30.96×** | 0.62× |
| **`state_edit_read`** (50k paired edit + read cycles) | 8.01 ms | **0.21 ms** | 23.10 ms | 1.42 ms | 5.05 ms | 1.77 ms | **4.53×** | 0.12× | 0.80× |
| **`signal_storm`** (10k typed signal emits + handlers) | **1.71 ms** | 4.65 ms | 29.10 ms | 2.54 ms | 5.00 ms | 2.23 ms | 0.77× | **2.09×** | **1.14×** |
| **`packed_array_upload`** (20 × 10k MultiMesh3D transforms) | 19.71 ms | 0.84 ms | 2.30 ms | **0.42 ms** | 0.76 ms | 0.52 ms | **37.68×** | **1.61×** | 0.81× |

Compiled extension sizes on Linux `x86_64`: Blood release **`0.69 MiB`** (`723 KB`) / debug **`2.46 MiB`** vs Rust
`gdext` release `3.41 MiB` (**4.95× larger**) / debug `103.31 MiB` (**41.9× larger**).

Build & iteration timings on the benchmark suite (`--jobs 2` across Blood/Rust/C#, truly isolated empty cold caches per
run, warm 1-line edits on the Godot-linked extension package symmetrically; fastest column bolded):

| Language | Cold Debug | Cold Release | Warm 1-Line Debug | Warm 1-Line Release | Warm Type-Error Feedback |
|---|---:|---:|---:|---:|---:|
| **Blood (`gdblood v0.7.0`)** | 4.97 s | 13.57 s | 521 ms | 1.00 s | **141 ms** (`gdblood check --quick`) |
| **Rust (`gdext`)** | 31.59 s | 73.17 s | **385 ms** | 21.70 s | 230 ms (`cargo check`) |
| **C# (.NET)** | **1.14 s** | **1.13 s**† | 552 ms | **527 ms** | 515 ms (`dotnet build --no-restore`) |
| **GDScript** | N/A | N/A | 242 ms\* | N/A | 238 ms\* (`godot --check-only`) |

*\*GDScript has no compile step; CLI `--check-only` pays headless Godot startup (~240 ms), while editor feedback is instant.*

*†C# compiles against pre-compiled NuGet `GodotSharp` binaries and emits IL (no LLVM codegen/LTO).*

**Honest summary:** On Blood `0.0.30` + `gdblood v0.7.0` with gdblood's C11 seqlock plain-state slab (zero `std.Unsafe`,
full trap isolation & live-reload support), Blood release beats Rust `-O3 + LTO` on `signal_storm` (`2.23 ms` vs `2.54
ms`, **1.14×** faster), matches Rust within **2%** on `pure_sim` (`0.48 ms` vs `0.47 ms`, **55.7×** faster than
GDScript, **1.20×** faster than C#), stays within 19–20% of Rust on `packed_array_upload` (`0.52 ms`, **37.7×** faster
than GDScript, **1.61×** faster than C#) and `state_edit_read` (`1.77 ms`, **4.53×** faster than GDScript), beats
GDScript (**2.89×**) and C# (**31.0×**) on direct `State._process` ticks (`0.34 ms`), and runs **3.0×–13.6× faster in
debug** than Rust debug across all 5 workloads. On iteration speed, Blood `0.0.30` leads **all four CLI toolchains** on
warm type-error feedback (**`141 ms`** vs Rust `230 ms` / GDScript `238 ms` / C# `515 ms`), beats Rust by **6.35×** on
cold debug (`4.97 s` vs `31.59 s`), **5.39×** on cold release (`13.57 s` vs `73.17 s`), and **21.7×** on warm release
(`1.00 s` vs `21.70 s`), and beats C# on warm debug (`521 ms` vs `552 ms`). Rust leads warm debug (`385 ms`) and
release `process_ticks` / `packed_array_upload`; GDScript leads same-node `signal_storm` (`1.71 ms`); C# leads raw
`state_edit_read` (`0.21 ms`, no runtime borrow guard), cold builds (`1.14 s` / `1.13 s`), and warm release (`527 ms`).
Full analysis in [docs/COMPARISON.md](docs/COMPARISON.md).

---

## Platforms and current limits

### Platforms and CI coverage

- **Linux `x86-64` (primary):** CI runs all examples, memory-leak checks, new-game and existing-project flows, Play in
  the editor, `check`, `play` (including `audit`, overlays, and `diff-shots`), `watch`, release exports, C# interop,
  big-game / big-state release gates, and 100-reload editor live-reload tests on Godot 4.7.2 and 4.8. Exporting from
  Godot or `--export-release` builds a matching release library automatically and excludes editor-only `addons/gdblood/`
  scripts automatically.
  - Plain Linux builds link against the host glibc and target AVX2 (`x86-64-v3`). See [Platforms](docs/PLATFORMS.md)
    for [Steam's Linux runtime](docs/PLATFORMS.md#glibc), [older CPUs (`x86-64-v2`)](docs/PLATFORMS.md#cpu), and
    [debug vs. release micro-timings](docs/PLATFORMS.md#debug-and-release-builds).
- **Windows `x64` & macOS `arm64` (Apple Silicon):** One-step installers (`scripts/install.ps1`, `scripts/install.sh`)
  and `gdblood update` install and verify the native toolchain; CI verifies 5-package native debug & release builds plus
  real headless Godot 4.7.2 load/run checks (`installer-test.yml`), cross-compiled examples, and native Play in the
  editor (Windows with `llvm-mingw`, no Visual Studio or Bash; macOS 15 with Apple Command Line Tools only). Signed
  macOS Mach-O `.dylib` binaries pass export verification (`export_plugin.gd`); automated `.exe`/`.app` packaging,
  Developer ID signing/notarization, and Windows/macOS source-line backtrace tables are not yet automated. See
  [Platforms](docs/PLATFORMS.md) for the full matrix and playable-builds CI recipe.
- **Desktop only for now:** No Web, mobile, or console targets yet. Live `.tres` resource reloading is Linux-only
  (`gdblood play` runs on Linux, Windows, and macOS over loopback TCP).
- **Editor live reload (experimental, off by default):** `watch` restarts the game cleanly. On Linux, setting
  `reloadable = true` in `.gdextension` enables in-place reloads while keeping open scene state, though scripts calling
  scene objects from worker threads can crash the editor during a reload. Read
  [Reloading in the editor](docs/PLATFORMS.md#reloading-in-the-editor) before enabling it.

### Language and API limits

| Limit | Workaround / idiom |
|---|---|
| Value types have no operator overloading (`position + step` does not compile) | Use `position.add(step)`, `step.scale(2.0)`, and property helpers like `tug.add_position_x(way)`. All Godot methods and constants (`Vector2.length`, `Vector2.UP`) are present. [Examples](docs/GETTING_STARTED.md#vectors-and-other-value-types) |
| No `await` | Use [`after` and `@steps`](docs/GETTING_STARTED.md#waiting), or a `Tween` |
| A Blood class cannot inherit from another Blood class | Share behavior with plain structs, functions, traits, and enums. GDScript can extend a Blood class; C# cannot |
| Unbounded recursion terminates the process rather than isolating the call | Bound recursion depth explicitly |

See [Rules and limits](docs/RULES.md) for engine-call boundaries, incremental rebuild triggers, Godot import edge cases,
name collisions, threads, and resources.

---

## Documentation

- [How gdblood compares](docs/COMPARISON.md) — honest matrix against GDScript, Godot C# (.NET), and Rust (`gdext`), plus Blood `0.0.30` benchmarks
- [Getting started](docs/GETTING_STARTED.md) — Day-0 agent prompt, commands, markers, fields, UI, `check`, `play`, `audit`, `diff-shots`, `Trace`, and `game`
- [A small game, whole](docs/SMALL_GAME.md) — every file of a working game on one page
- [Sharing an engine](docs/SHARED_ENGINE.md) — sharing one `gdblood` or rules package across multiple games
- [Rules and limits](docs/RULES.md) — constraints, edge cases, and error isolation
- [Using a Blood extension from C#](docs/CSHARP.md) — C# interop and call costs
- [Platforms](docs/PLATFORMS.md) — Linux, Steam runtime, Windows, macOS, exports, playable-builds CI, timings, and live reload
- [Code generation](docs/CODEGEN.md) — Godot-to-Blood type mappings, pure-Blood math, and class selection
- [Architecture](docs/ARCHITECTURE.md) — C11 seqlock plain-state slab, `ScriptLanguageExtension` host, `gdblood_state.Trace`, and CLI internals
- [Agent and Contributor Guide](AGENTS.md) — GDBlood's North Star, 4-gate Engine-vs-Game Design Filter, and repository map

Examples: [`hello_ui`](examples/hello_ui), [`callback_checks`](examples/callback_checks) (signals, threads, and error
isolation), [`hello_gdblood`](examples/hello_gdblood) (spinning node), [`town_rules`](examples/town_rules) (pure rules
without Godot), [`inspector`](examples/inspector) (exports and properties), and
[`csharp_interop`](examples/csharp_interop) (calling Blood from C#).

## Contributing

Bug reports, ideas, and pull requests are welcome. [Open an issue](https://github.com/mrkordell/gdblood/issues) if
something is broken or unclear, and read [CONTRIBUTING.md](CONTRIBUTING.md) and [AGENTS.md](AGENTS.md#north-star) for
development setup, verification checks, and our engine-vs-game design filter. Participation follows the
[Code of Conduct](CODE_OF_CONDUCT.md).

For security vulnerabilities, please use the
[private advisory form](https://github.com/mrkordell/gdblood/security/advisories/new) as described in
[SECURITY.md](SECURITY.md).

## Origin

`gdblood` began as [Den1zzDev/gdblood](https://github.com/Den1zzDev/gdblood), where the C dispatch layer, API generator,
and initial runtime originated. This fork is maintained independently and has not been reviewed or endorsed by Den1zz,
so please report issues here.

`gdblood` is not affiliated with the Godot Foundation or the makers of Blood.

## License

[MIT](LICENSE). See [NOTICE](NOTICE) and [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) for attribution and
third-party license notices.
