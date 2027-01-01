# How gdblood compares

An honest look at what you get out of the box with **gdblood** (Blood) next to **GDScript**, **Godot C# (.NET)**, and
**Rust (`gdext` / `godot-rust`)** on Godot 4. Every option here has real strengths and real limits; this page tries to
state both plainly without hiding trade-offs.

---

## Out-of-the-box tooling and workflow

| Dimension | GDScript | Godot C# (.NET) | Rust (`gdext`) | Blood (`gdblood`) |
|---|---|---|---|---|
| **Compile-time effect isolation (pure rules without Godot)** | No — any script can call engine APIs; separation is by convention and still runs inside Godot | Convention / separate `.csproj` library without Godot refs; no per-function effect tracking | Separate pure crate without `godot` dep; within a `gdext` crate any function can call Godot | **Yes** — engine calls require `needs { gdblood.Godot }`; pure rules and pure-Blood value math (`Vector2`/`3`, `Basis`, `Transform`, `Quaternion`, `Rect2`, `AABB`) cannot call Godot, and `check` rejects engine calls inside `edit` |
| **Headless unit tests, diffing & profiling** | Boots Godot `--headless` + third-party framework (GUT / GdUnit4); editor profiler only; no built-in rule differ | Pure `.csproj` tests/benches via `dotnet test` / BenchmarkDotNet; node code needs Godot (GdUnit4 / GoDotTest); no built-in cross-commit rule differ | Pure crates via `cargo test` / Criterion / `perf`; engine tests via `#[itest]` in headless Godot; no built-in cross-commit rule differ | **Built in, no Godot boot** — `gdblood test`, `gdblood game run` (release rules), `gdblood game compare` (diff vs `HEAD`/commits/`cases.jsonl`), and `gdblood game profile` (per-line time, heap allocations & hard `--max-us` / `--max-allocs` / `--max-bytes` CI gates) |
| **Fast check & error loop** | Instant in the editor; dynamic paths defer some bugs to runtime; CLI check boots Godot `--headless --check-only` | Fast incremental `dotnet build` + Roslyn IDE diagnostics; scene/signal strings stay runtime-checked | `cargo check` + `rust-analyzer` without Godot; proc macros & large crate graphs slow cold checks; scene wiring stays runtime-checked | `gdblood check --quick` (fail-fast types, markers, rules, edit-safety, unit tests, `--json`, no Godot) + full `gdblood check` (`.tscn`, `.tres` / `[sub_resource]` property validation, signals, short headless run) + `gdblood doctor`. Slower than GDScript/Roslyn on large codebases; new Godot classes need `gdblood generate` before plain `blood check` |
| **Built-in scripted UI playtester** | None built in (use GUT/GdUnit4 helpers or custom scripts) | None built in (use GdUnit4 or custom harnesses) | None built in (write custom integration scenes) | **Built in** (`gdblood play`: parallel `.play` runs with `--jobs`/`--perf` & `expect max_frame_ms`, `start --close`, `--ui-only`/`.gdblood-play-ignore`, 3D `click-world`/`hover-world`/`camera`, 1-line `audit`, stable `@N` handles, automatic Turn Deltas, filtered `look`/`tree`, `filmstrip`, `diff-shot`, pure-Godot `zoom`, `state`, `diff`, visual `record --shots`/`replay`, target-aware `say`, Human Pins `F9`/`Ctrl+Shift+Click`, `trace`, `expect`, `wait`, `shot`, `again`) with targeted single-field reads and O(1) proof tracking; runs on Linux, Windows, and macOS over loopback TCP and also works on GDScript/C# projects |
| **Press-Play editor plugin & 3-way scene merge** | Native to Godot — zero build step, instant Play, no library skew | Built-in MSBuild integration on Play; compile errors block launch in the MSBuild dock | External `cargo build` or custom plugin; opening/saving scenes with a stale or missing native library can drop unknown classes/fields | **Built in** (zero-Bash plugin on Linux, Windows, macOS): background pre-build on focus, Play finishes automatically, clickable `file:line` errors in the Blood panel, and 3-way scene merge (with `.your-edits` backups) prevents dropped classes/fields |
| **Real scripts vs GDExtension classes** | Real `Script`, attachable to any node, full `extends` inheritance and `@tool` | Real `CSharpScript`, attachable to any node, full C# inheritance and `[Tool]` | GDExtension `ClassDB` classes only (`#[derive(GodotClass)]`); no Rust-to-Rust class inheritance (use composition/traits) | **Both:** `@derive(gdblood.Class)` `ClassDB` types **and** attachable `.blood` scripts (`/// @script` / `/// @script global`) via a C11 `ScriptLanguageExtension` host. **Limit:** Blood classes cannot inherit from another Blood class (GDScript can `extends` them; C# cannot) |
| **Compile-time checked signals & payload enums** | Godot 4 `Signal` properties exist, but argument signatures and `Variant` payloads are checked at runtime; no algebraic payload enums | `[Signal]` delegates check C#-to-C# signatures at compile time; payloads must be `Variant`-compatible (no sum-type payload enums) | Typed `#[signal]` checks signatures at compile time; custom payload enums need manual `GodotConvert`/`ToGodot` impls | `@derive(gdblood.Signal)` + `/// @handler` generate typed constants (`Main.CLICKED`) checked at compile time; `@derive(gdblood.GodotType)` / `@derive(gdblood.OneOf)` payload enums cross signals and `Variant` cleanly |
| **Resource safety vs lifetimes vs GC** | Ref-counted `RefCounted` + manual `queue_free()` for nodes; runtime `is_instance_valid` checks only | Tracing GC (possible allocation pauses) + `IDisposable` native wrappers; dangling handles throw at runtime | No GC; `Gd<T>` smart pointers + explicit Rust lifetimes + runtime `RefCell` borrow guards (`bind`/`bind_mut` panics on re-entry); manual `queue_free()` | **No GC, no lifetimes.** Linear `Ref<T>` (`release`, `until_return`, `to_variant`) catches leaks/double-frees at compile time; `Keep<T>` stores resources in state; traps isolate to the failing call with `file:line` backtraces. Trade-off: explicit linear handling and no operator overloading (`a.add(b)`) |
| **Warm 1-line rebuild speed** | Instant in the editor (`0 s`); CLI `--check-only` ~1.6 s | Fast incremental MSBuild (`858 ms` debug / `707 ms` release on bench suite) | Fast warm debug (`736 ms`), slow thin-LTO release (`27.17 s`) on bench suite | Fastest compiled warm debug (**`629 ms`** with `--opt=1`, 1.2×–11.8× faster debug runtime than Rust) and fast warm release (`1.23 s`) on bench suite, with shared cross-worktree cache and only referenced Godot classes compiled |
| **Cross-platform zero-VS builds** | Nothing to compile; export templates work from any OS | Cross-platform .NET SDK (no Visual Studio required), plus platform workloads for export | Cargo + Rustup; Windows MSVC targets usually need VS Build Tools (or `xwin`/MinGW); macOS cross-builds need SDK tooling | Native builds need **no Visual Studio or Bash** on Windows (`llvm-mingw`) and **only Apple Command Line Tools** on macOS (no Xcode/Homebrew/Bash), with one-step `install.ps1`/`install.sh` installers, `gdblood update`, and `gdblood build --target` cross-compiles. macOS signing/notarization are not automated yet |
| **Hot reload** | First-class live reload in editor and running game | Editor assembly reload on rebuild; limited live reload in running game | Experimental GDExtension `reloadable = true` in editor; no live running-game code swap | `gdblood watch` cleanly restarts on save and live-reloads `.tres` resources on Linux. In-place editor reload (`reloadable = true` with state save/restore) is **experimental and off by default** (Linux CI tested, worker-thread reload caveat) |
| **Platform reach** | Desktop (Linux, Windows, macOS), Android, iOS, Web (WASM), consoles (third-party ports) | Desktop, Android, iOS; Web is experimental/limited; console support varies | Desktop, Android, iOS, experimental Web (WASM) | **Desktop only today:** Linux `x86-64` (primary), Windows `x64`, macOS `arm64`. No Web, mobile, or console targets yet; live `.tres` reload is Linux-only (`gdblood play` runs on Linux, Windows, and macOS) |
| **Ecosystem & maturity** | Production-proven, built into Godot, huge community and Asset Library | Production-proven, huge NuGet ecosystem, mature IDE debugging/refactoring (Rider, VS Code, VS) | Active, battle-tested Godot 4 ecosystem, full `crates.io` access | **Pre-1.0 / early development.** Blood (`0.0.29`) is young with a small ecosystem, evolving APIs, and maturing IDE/LSP support. Not ready to bet a commercial launch on yet |
| **AI-agent friendliness** | Huge LLM training familiarity and instant iteration, but weak static guarantees and no built-in CLI check/play loop | Strong LLM familiarity and static C# types (`dotnet build`), but string-based Godot scene/signal wiring and no built-in UI driver | Strong static types and `cargo check`, though borrow/lifetime/proc-macro friction adds retries and UI testing requires custom harnesses | **Built for agents and humans:** 1-page `AGENTS.md`, bundled `skills/gdblood/` (`gdblood skill install`), offline `gdblood docs`, `gdblood doctor`, `--json` diagnostics with `fix:` hints and honest exit codes (`0`/`1`/`2`), headless `check`, `play` (parallel `.play` runs, `--perf` hitch gates, `start --close`, `--ui-only`/`.gdblood-play-ignore`, 3D `click-world`/`camera`, 1-line `audit`, `@N` handles, Turn Deltas, pure-Godot `zoom`, visual takes, Human Pins, DVR/trace), and `game compare`/`profile`. Trade-off: LLMs have almost no pretraining on Blood, so they lean on `AGENTS.md`, `skills/gdblood/`, and `gdblood docs` |

---

## Where gdblood wins today

- **Enforced separation of pure game logic from the engine.** `needs { gdblood.Godot }` is not a style guideline — the
  compiler rejects engine calls in pure rules, and `gdblood check` catches hidden engine calls inside `me.edit()` blocks.
  Pure-Blood value math (`Vector2`/`3`, `Quaternion`, `Basis`, `Transform2D`/`3D`, `Rect2`, `AABB`), unit tests,
  regression diffs (`gdblood game compare`), and per-line profiling (`gdblood game profile`) all run natively at full
  compiled speed without ever launching Godot.
- **One cohesive CLI from scaffold to verification.** You do not have to assemble separate tools for building, testing,
  linting scene and `.tres` wiring, diagnosing toolchains, renaming fields across `.tscn`/`.tres`, reading offline API
  docs, profiling rules against CI budgets, or driving visual/DVR playtests. `gdblood check`, `gdblood doctor`,
  `gdblood play`, `gdblood game`, `gdblood docs`, `gdblood rename`, `gdblood upgrade`, `gdblood update`, and
  `gdblood skill install` all ship together with machine-readable `--json` output.
- **Safer native extension workflow in the Godot editor.** Native Press-Play builds on Linux, Windows, and macOS without
  Visual Studio or Bash, clickable `file:line` error panels, and three-way scene merging so Godot does not wipe scene
  properties when source gets ahead of the loaded library.
- **Compile-time resource ownership without GC pauses or Rust lifetimes.** Linear `Ref<T>` makes leaked or double-freed
  Godot resources a compile error without forcing lifetime parameters through your game code, while ordinary runtime
  traps (out-of-bounds index, overflow, freed object) isolate to the failing callback instead of bringing down the game.
- **Real `.blood` scripts alongside GDExtension classes.** Unlike GDExtension-only bindings, you can attach `.blood`
  scripts directly to nodes (`/// @script` / `/// @script global`) as well as register `ClassDB` classes, and mix freely
  with GDScript and [C#](CSHARP.md).

---

## Where GDScript, C#, and Rust (`gdext`) win today

### Where GDScript wins
- **Zero-friction prototyping and live iteration.** Zero compile step, instant Play, live script reload in both the
  editor and running game, `await` coroutines, and full class inheritance (`extends`).
- **Universal platform reach.** Exports cleanly to Desktop, Android, iOS, Web (WASM), and consoles with zero native
  toolchain setup.
- **Community, docs, and tutorials.** Every Godot tutorial, Asset Library plugin, and LLM training example speaks
  GDScript natively.

### Where Godot C# (.NET) wins
- **Mature tooling and ecosystem.** First-class IDE refactoring, step-through debugging, profiling, and static analysis
  in Rider, VS Code, and Visual Studio, backed by all of NuGet.
- **Production stability and broad reach.** Stable language and runtime, fast incremental builds, `async`/`await`,
  operator overloading on math types, real `CSharpScript` inheritance, and mature Desktop + Mobile support.

### Where Rust (`gdext`) wins
- **Mature native ecosystem and `crates.io`.** Production-ready compiler, thousands of battle-tested crates (networking,
  physics, serialization, ECS, audio), mature `rust-analyzer` IDE support, and predictable semver stability.
- **Expressive native language features.** Operator overloading, generics/traits without GDExtension-only constraints,
  deep control over memory layout and SIMD, and broader native platform reach (including Android, iOS, and experimental
  WASM).

### Honest current limits of gdblood
- **Pre-1.0 language and binding stability.** Blood (`0.0.29`) and gdblood are still evolving before 1.0.
- **Desktop only.** No Web, Android, iOS, or console targets yet; live `.tres` reload is Linux-only (`gdblood play` runs
  on Linux, Windows, and macOS over loopback TCP).
- **Language constraints in game code.** No operator overloading on Godot value types (`a.add(b)` instead of `a + b`),
  no `await` (use `after`, `@steps`, or `Tween`), and no Blood-to-Blood class inheritance. See [Rules and limits](RULES.md)
  and [Platforms](PLATFORMS.md) for the full list.

---

## Speed and iteration benchmarks

Reproducible, checksum-verified workloads live in [`benchmarks/run.py`](../benchmarks/run.py) (see
[`benchmarks/README.md`](../benchmarks/README.md) for methodology and CLI flags). Every runtime workload computes a
deterministic integer checksum modulo `1,000,000,007` and aborts if GDScript, C#, Rust, and Blood disagree.

### Environment and toolchains

- **Hardware & OS:** AMD Ryzen 7 7700 (8 cores / 16 threads), Linux `x86_64`
- **Godot:** `4.7.2.stable.mono.official` (headless, `Engine.max_fps = 0`, headless idle sleep disabled)
- **Blood (`gdblood`):** `blood 0.0.29` (`#60aab0c7`, store vintage `#0a10e4f8`, `BLOOD_JOBS=2`)
- **Rust (`gdext`):** `rustc 1.99.1` / `cargo 1.99.1`, `godot 0.5.6` (`features = ["api-4-7"]`, release `opt-level = 3`,
  `lto = "thin"`, `codegen-units = 1`, `CARGO_BUILD_JOBS=2`)
- **C# (.NET):** `.NET 10.0.403`, `Godot.NET.Sdk 4.7.2` (`net10.0`, compiled `-c Release` so Godot runs true Release
  IL + RyuJIT; `dotnet build -m:2`)

### Runtime workloads (median wall time — lower is better)

Measured with `python3 benchmarks/run.py --langs gdscript,csharp,rust,blood --suite runtime --mode both --runs 7 --warmup 2`
(2 warmups + 7 measured runs, median ms; `>1.00×` means Blood release is faster; fastest result in each row is bolded):

| Workload | GDScript (typed) | C# (.NET, Release) | Rust (debug) | Rust (release) | Blood (debug) | Blood (release) | Blood (rel) vs GD | Blood (rel) vs C# | Blood (rel) vs Rust (rel) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **`pure_sim`** (512 entities × 200 steps, 32×32 grid) | 33.66 ms | 0.86 ms | 6.78 ms | **0.48 ms** | 0.57 ms | 0.49 ms | **68.14×** | **1.74×** | 0.97× |
| **`process_ticks`** (2,000 nodes × 5 frames = 10k ticks) | 1.56 ms | 13.72 ms | 3.08 ms | **0.21 ms** | 2.53 ms | 1.19 ms | **1.31×** | **11.55×** | 0.18× |
| **`state_edit_read`** (50k paired edit + read cycles) | 13.00 ms | **0.23 ms** | 24.26 ms | 1.30 ms | 16.88 ms | 7.17 ms | **1.81×** | 0.03× | 0.18× |
| **`signal_storm`** (10k typed signal emits + handlers) | 2.75 ms | 6.48 ms | 30.32 ms | **2.49 ms** | 6.94 ms | 3.00 ms | 0.92× | **2.16×** | 0.83× |
| **`packed_array_upload`** (20 × 10k MultiMesh3D transforms) | 25.60 ms | 1.21 ms | 2.35 ms | **0.44 ms** | 0.83 ms | 0.55 ms | **46.54×** | **2.19×** | 0.81× |

Compiled extension sizes on Linux `x86_64`: Blood release `0.72 MiB` (`758 KB`) / debug `2.43 MiB` (`2.55 MB`) vs Rust
`gdext` release `3.41 MiB` (`3.58 MB`) / debug `103.31 MiB` (`108.3 MB`).

**Honest runtime takeaways:**

- **Where Blood (`gdblood`) wins or stays near the top:**
  - `pure_sim` (`0.49 ms`, faster than `0.0.28`'s `0.51 ms`): within 3% of Rust `-O3 + LTO` (`0.48 ms`), **1.74× faster
    than C# Release** (`0.86 ms`), and **68.1× faster than typed GDScript** (`33.66 ms`). Notably, **Blood debug
    (`0.57 ms`) is 11.8× faster than Rust debug (`6.78 ms`)**, so day-to-day editor runs stay close to release speed.
  - `packed_array_upload` (`0.55 ms` release / `0.83 ms` debug, faster than `0.0.28`'s `0.58 ms` / `0.91 ms`): using
    zero-copy `gdblood.FloatBuffer` + `MultiMesh.set_float_buffer`, Blood is **46.5× faster than GDScript**, **2.19×
    faster than C#**, and **2.82× faster in debug than Rust debug** (`2.35 ms`).
  - `process_ticks` (`1.19 ms` release / `2.53 ms` debug): using direct plain-state `State._process(mut s, delta)`
    dispatch, Blood is **11.6× faster than C# (.NET)** (`13.72 ms`, which pays GodotSharp per-frame managed marshaling
    across 2,000 nodes), **1.31× faster than GDScript** (`1.56 ms`), and **1.22× faster in debug than Rust debug**
    (`3.08 ms`).
  - `signal_storm` (`3.00 ms` release / `6.94 ms` debug): beats **C# (`6.48 ms`, 2.16× faster)**, stays close to
    GDScript (`2.75 ms`) and Rust release (`2.49 ms`), and runs **4.37× faster in debug than Rust debug** (`30.32 ms`).
  - **Debug-mode performance across the board:** Blood debug (`--opt=1`) beats Rust debug (`-O0`) on **all 5 workloads
    (1.22×–11.8× faster)**.
- **Where Rust, C#, and GDScript win (and why):**
  - **Rust release leads `pure_sim` (`0.48 ms`), `process_ticks` (`0.21 ms`), `signal_storm` (`2.49 ms`), and
    `packed_array_upload` (`0.44 ms`):** Rust's `INode::process(&mut self)` avoids gdblood's trap-isolation and
    `Shared`-box synchronization around plain-state ticks, and `PackedFloat32Array::as_mut_slice()` writes directly to
    the raw slice without Blood's chunked `set_translations3d` helper loop.
  - **C# (.NET) wins `state_edit_read` (`0.23 ms` vs Rust `1.30 ms` / Blood `7.17 ms`):** C# reads and writes managed
    `Node` fields directly with no runtime re-entrancy borrow guard, whereas both Blood (`ObjectState` `edit`/`read`) and
    Rust `gdext` (`GdCell` `bind_mut`/`bind`) acquire and release a runtime guard on every access.
  - **Blood `0.0.29` `ObjectState` guard trade-off:** Compared to Blood `0.0.28`, `0.0.29` made pure compute (`pure_sim`)
    and bulk buffer uploads (`packed_array_upload`) faster, but Blood `0.0.29`'s updated `Shared` hot-box synchronization
    (`hot_slot_claim` / `hot_speck_dec`) added ~50–60 ns per `ObjectState` open/close, slowing fine-grained
    `state_edit_read` (`2.02 ms -> 7.17 ms`), `process_ticks` (`0.57 ms -> 1.19 ms`), and `signal_storm` (`2.30 ms ->
    3.00 ms`). In real games, batch mutations inside a single `me.edit() { mut s => ... }` block rather than looping
    tens of thousands of tiny `edit`/`read` guards.

### Iteration loop timings (`--jobs 2`, lower is better)

Measured with `python3 benchmarks/run.py --langs gdscript,csharp,rust,blood --suite build --mode both --jobs 2` on
isolated scratch copies with truly empty per-run cold caches across all languages (Blood isolates `XDG_CACHE_HOME`,
`BLOOD_CACHE_DIR`, and `LOCALAPPDATA` in an external temp dir with `GDBLOOD_SHARED=0`; Rust uses an empty
`CARGO_TARGET_DIR` + `--offline`; C# uses empty `bin/`/`obj/`; all compiled toolchains share `--jobs 2` via
`BLOOD_JOBS=2`, `CARGO_BUILD_JOBS=2`, and `dotnet build -m:2`; warm 1-line edits and type-error checks all target the
Godot-linked package symmetrically; fastest result in each column is bolded):

| Language | Cold Debug | Cold Release | Warm 1-Line Debug | Warm 1-Line Release | Warm Type-Error Feedback |
|---|---:|---:|---:|---:|---:|
| **Blood (`gdblood`)** | 9.48 s | 14.70 s | **629 ms** | 1.23 s | **171 ms** (`gdblood check --quick`) |
| **Rust (`gdext`)** | 38.63 s | 78.15 s | 736 ms | 27.17 s | 334 ms (`cargo check`) |
| **C# (.NET)** | **1.63 s** | **1.67 s**† | 858 ms | **707 ms** | 692 ms (`dotnet build --no-restore`) |
| **GDScript** | N/A | N/A | 1.65 s\* | N/A | 1.59 s\* (`godot --check-only`) |

*\*GDScript has no compile step; CLI `godot --headless --check-only` includes cold Godot startup (~1.6 s), whereas
inside the Godot editor parse and type feedback is effectively instant.*

*†C# compiles only the small game assembly against pre-compiled NuGet `GodotSharp` binaries and emits IL (no LLVM
codegen/LTO).*

**Honest iteration takeaways:**

- **Warm 1-line debug rebuild (Godot-linked package):** **Blood `0.0.29` (`629 ms`)** improved 16% from `0.0.28`
  (`748 ms`) and **now leads every compiled toolchain** — **1.17× faster than Rust `gdext` (`736 ms`)** and **1.36×
  faster than C# (`858 ms`)**, while still shipping `--opt=1` debug codegen that runs 1.2×–11.8× faster than Rust debug.
- **Warm 1-line type-error feedback (Godot-linked package):** **Blood `gdblood check --quick` (`171 ms`)** leads all
  four CLI toolchains — **1.96× faster than Rust `cargo check` (`334 ms`)**, **4.05× faster than C# `dotnet build
  --no-restore` (`692 ms`)**, and **9.3× faster than headless Godot `--check-only` (`1.59 s`)**.
- **Warm 1-line release rebuild:** C# (`707 ms`) leads overall (IL emit only), while **Blood (`1.23 s`, 21% faster than
  `0.0.28`'s `1.55 s`)** is **22.1× faster than Rust `gdext`** (`27.17 s` with thin LTO).
- **Cold native builds (`--jobs 2`, truly empty stores):** Blood (`9.48 s` debug / `14.70 s` release) is **4.07× faster
  than Rust `gdext`** on cold debug (`38.63 s`) and **5.32× faster** on cold release (`78.15 s`), while C# (.NET) leads
  cold builds overall (`1.63 s` / `1.67 s`) because `GodotSharp` ships pre-compiled and Roslyn emits IL rather than
  native LLVM machine code.

For micro-timings comparing gdblood's `--for-debugger`, `--debug`, and `--release` modes, see
[Debug and release builds](PLATFORMS.md#debug-and-release-builds).
