# How gdblood compares

An honest look at what you get out of the box with **gdblood** (Blood) next to **GDScript**, **Godot C# (.NET)**, and
**Rust (`gdext` / `godot-rust`)** on Godot 4. Every option here has real strengths and real limits; this page tries to
state both plainly without hiding trade-offs.

---

## Out-of-the-box tooling and workflow

| Dimension | GDScript | Godot C# (.NET) | Rust (`gdext`) | Blood (`gdblood`) |
|---|---|---|---|---|
| **Compile-time effect isolation (pure rules without Godot)** | No — any script can call engine APIs; separation is by convention and still runs inside Godot | Convention / separate `.csproj` library without Godot refs; no per-function effect tracking | Separate pure crate without `godot` dep; within a `gdext` crate any function can call Godot | **Yes** — engine calls require `needs { gdblood.Godot }`; pure rules and pure-Blood value math (`Vector2`/`3`, `Basis`, `Transform`, `Quaternion`, `Rect2`, `AABB`) cannot call Godot, and `check` rejects engine calls inside `edit` |
| **Headless unit tests, diffing & profiling** | Boots Godot `--headless` + third-party framework (GUT / GdUnit4); editor profiler only; no built-in rule differ | Pure `.csproj` tests/benches via `dotnet test` / BenchmarkDotNet; node code needs Godot (GdUnit4 / GoDotTest); no built-in cross-commit rule differ | Pure crates via `cargo test` / Criterion / `perf`; engine tests via `#[itest]` in headless Godot; no built-in cross-commit rule differ | **Built in, no Godot boot** — `gdblood test`, `gdblood game run` (release rules), `gdblood game compare` (diff vs `HEAD`/commits/`cases.jsonl`), and `gdblood game profile` (per-line time & peak memory) |
| **Fast check & error loop** | Instant in the editor; dynamic paths defer some bugs to runtime; CLI check boots Godot `--headless --check-only` | Fast incremental `dotnet build` + Roslyn IDE diagnostics; scene/signal strings stay runtime-checked | `cargo check` + `rust-analyzer` without Godot; proc macros & large crate graphs slow cold checks; scene wiring stays runtime-checked | `gdblood check --quick` (fail-fast types, markers, rules, edit-safety, unit tests, `--json`, no Godot) + full `gdblood check` (scenes, signals, short headless run). Slower than GDScript/Roslyn on large codebases; new Godot classes need `gdblood generate` before plain `blood check` |
| **Built-in scripted UI playtester** | None built in (use GUT/GdUnit4 helpers or custom scripts) | None built in (use GdUnit4 or custom harnesses) | None built in (write custom integration scenes) | **Built in** (`gdblood play`: `press`, `click`, `drag`, `look`, `places`, `tree`, `get`, `expect`, `wait`, `shot`, `again`) with targeted single-field reads and O(1) proof tracking; also works on GDScript/C# projects. **Linux-only today** |
| **Press-Play editor plugin & 3-way scene merge** | Native to Godot — zero build step, instant Play, no library skew | Built-in MSBuild integration on Play; compile errors block launch in the MSBuild dock | External `cargo build` or custom plugin; opening/saving scenes with a stale or missing native library can drop unknown classes/fields | **Built in** (zero-Bash plugin on Linux, Windows, macOS): background pre-build on focus, Play finishes automatically, clickable `file:line` errors in the Blood panel, and 3-way scene merge (with `.your-edits` backups) prevents dropped classes/fields |
| **Real scripts vs GDExtension classes** | Real `Script`, attachable to any node, full `extends` inheritance and `@tool` | Real `CSharpScript`, attachable to any node, full C# inheritance and `[Tool]` | GDExtension `ClassDB` classes only (`#[derive(GodotClass)]`); no Rust-to-Rust class inheritance (use composition/traits) | **Both:** `@derive(gdblood.Class)` `ClassDB` types **and** attachable `.blood` scripts (`/// @script` / `/// @script global`) via a C11 `ScriptLanguageExtension` host. **Limit:** Blood classes cannot inherit from another Blood class (GDScript can `extends` them; C# cannot) |
| **Compile-time checked signals & payload enums** | Godot 4 `Signal` properties exist, but argument signatures and `Variant` payloads are checked at runtime; no algebraic payload enums | `[Signal]` delegates check C#-to-C# signatures at compile time; payloads must be `Variant`-compatible (no sum-type payload enums) | Typed `#[signal]` checks signatures at compile time; custom payload enums need manual `GodotConvert`/`ToGodot` impls | `@derive(gdblood.Signal)` + `/// @handler` generate typed constants (`Main.CLICKED`) checked at compile time; `@derive(gdblood.GodotType)` / `@derive(gdblood.OneOf)` payload enums cross signals and `Variant` cleanly |
| **Resource safety vs lifetimes vs GC** | Ref-counted `RefCounted` + manual `queue_free()` for nodes; runtime `is_instance_valid` checks only | Tracing GC (possible allocation pauses) + `IDisposable` native wrappers; dangling handles throw at runtime | No GC; `Gd<T>` smart pointers + explicit Rust lifetimes + runtime `RefCell` borrow guards (`bind`/`bind_mut` panics on re-entry); manual `queue_free()` | **No GC, no lifetimes.** Linear `Ref<T>` (`release`, `until_return`, `to_variant`) catches leaks/double-frees at compile time; `Keep<T>` stores resources in state; traps isolate to the failing call with `file:line` backtraces. Trade-off: explicit linear handling and no operator overloading (`a.add(b)`) |
| **Warm 1-line rebuild speed** | Instant (0 s) | Very fast incremental MSBuild (typically 1–3 s) | Incremental `cargo build` (typically 2–10 s; slower with heavy proc macros or cold link) | Incremental debug build (typically 2–5 s once warm, with cross-worktree shared object cache; only referenced Godot classes compile). Cold builds on large projects still take minutes |
| **Cross-platform zero-VS builds** | Nothing to compile; export templates work from any OS | Cross-platform .NET SDK (no Visual Studio required), plus platform workloads for export | Cargo + Rustup; Windows MSVC targets usually need VS Build Tools (or `xwin`/MinGW); macOS cross-builds need SDK tooling | Native builds need **no Visual Studio or Bash** on Windows (`llvm-mingw`) and **only Apple Command Line Tools** on macOS (no Xcode/Homebrew/Bash), plus Linux cross-compiles to Windows/macOS. Automated tool downloads & macOS signing/notarization are not done yet |
| **Hot reload** | First-class live reload in editor and running game | Editor assembly reload on rebuild; limited live reload in running game | Experimental GDExtension `reloadable = true` in editor; no live running-game code swap | `gdblood watch` cleanly restarts on save and live-reloads `.tres` resources on Linux. In-place editor reload (`reloadable = true` with state save/restore) is **experimental and off by default** (Linux CI tested, worker-thread reload caveat) |
| **Platform reach** | Desktop (Linux, Windows, macOS), Android, iOS, Web (WASM), consoles (third-party ports) | Desktop, Android, iOS; Web is experimental/limited; console support varies | Desktop, Android, iOS, experimental Web (WASM) | **Desktop only today:** Linux `x86-64` (primary), Windows `x64`, macOS `arm64`. No Web, mobile, or console targets yet; `play` and live `.tres` reload are Linux-only |
| **Ecosystem & maturity** | Production-proven, built into Godot, huge community and Asset Library | Production-proven, huge NuGet ecosystem, mature IDE debugging/refactoring (Rider, VS Code, VS) | Active, battle-tested Godot 4 ecosystem, full `crates.io` access | **Pre-1.0 / early development.** Blood (`0.0.28`) is young with a small ecosystem, evolving APIs, and maturing IDE/LSP support. Not ready to bet a commercial launch on yet |
| **AI-agent friendliness** | Huge LLM training familiarity and instant iteration, but weak static guarantees and no built-in CLI check/play loop | Strong LLM familiarity and static C# types (`dotnet build`), but string-based Godot scene/signal wiring and no built-in UI driver | Strong static types and `cargo check`, though borrow/lifetime/proc-macro friction adds retries and UI testing requires custom harnesses | **Built for agents and humans:** 1-page `AGENTS.md`, offline `gdblood docs`, `--json` diagnostics with `fix:` hints and honest exit codes (`0`/`1`/`2`), headless `check`, `play`, and `game compare`/`profile`. Trade-off: LLMs have almost no pretraining on Blood, so they lean on `AGENTS.md` and `gdblood docs` |

---

## Where gdblood wins today

- **Enforced separation of pure game logic from the engine.** `needs { gdblood.Godot }` is not a style guideline — the
  compiler rejects engine calls in pure rules, and `gdblood check` catches hidden engine calls inside `me.edit()` blocks.
  Pure-Blood value math (`Vector2`/`3`, `Quaternion`, `Basis`, `Transform2D`/`3D`, `Rect2`, `AABB`), unit tests,
  regression diffs (`gdblood game compare`), and per-line profiling (`gdblood game profile`) all run natively at full
  compiled speed without ever launching Godot.
- **One cohesive CLI from scaffold to verification.** You do not have to assemble separate tools for building, testing,
  linting scene wiring, renaming fields across `.tscn`/`.tres`, reading offline API docs, profiling rules, or driving UI
  smoke tests. `gdblood check`, `gdblood play`, `gdblood game`, `gdblood docs`, `gdblood rename`, and `gdblood upgrade`
  all ship together with machine-readable `--json` output.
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
- **Pre-1.0 language and binding stability.** Blood (`0.0.28`) and gdblood are still evolving before 1.0.
- **Desktop only.** No Web, Android, iOS, or console targets yet; `gdblood play` and live `.tres` reload are Linux-only.
- **Language constraints in game code.** No operator overloading on Godot value types (`a.add(b)` instead of `a + b`),
  no `await` (use `after`, `@steps`, or `Tween`), and no Blood-to-Blood class inheritance. See [Rules and limits](RULES.md)
  and [Platforms](PLATFORMS.md) for the full list.

---

## Speed and iteration benchmarks

Reproducible, checksum-verified workloads live in [`benchmarks/run.py`](../benchmarks/run.py) (see
[`benchmarks/README.md`](../benchmarks/README.md) for methodology and CLI flags). Every workload computes a deterministic
checksum modulo `1,000,000,007` across all implementations to guarantee bit-for-bit parity before recording median wall
times.

> [!NOTE]
> **4-language measurements in progress.** The tables below match the exact workloads in
> [`benchmarks/run.py`](../benchmarks/run.py) and will be filled in once the cross-language GDScript, C# (.NET), Rust
> (`gdext`), and Blood (`gdblood`) benchmark suite lands. You can run the Blood vs. GDScript suite locally today with
> `python3 benchmarks/run.py`.

### Runtime workloads (median wall time — lower is better)

| Workload | What it measures | GDScript (typed) | C# (.NET, Release) | Rust (`gdext`, Release) | Blood (`gdblood --debug`) | Blood (`gdblood --release`) |
|---|---|---|---|---|---|---|
| `pure_sim` | 2D entity + 32×32 spatial-grid fixed-point sim (`512 × 200` steps) | *TBD* | *TBD* | *TBD* | *TBD* | *TBD* |
| `process_ticks` | Real `SceneTree` `_process(delta)` dispatch (`2,000` nodes × `5` frames) | *TBD* | *TBD* | *TBD* | *TBD* | *TBD* |
| `state_edit_read` | `50,000` paired state write + read cycles | *TBD* | *TBD* | *TBD* | *TBD* | *TBD* |
| `signal_storm` | `10,000` typed signal emissions + handler callbacks | *TBD* | *TBD* | *TBD* | *TBD* | *TBD* |
| `packed_array_upload` | `20` frames × `10,000` 3D transforms (`2.4M f32`) via `MultiMesh.set_buffer` | *TBD* | *TBD* | *TBD* | *TBD* | *TBD* |

### Iteration loop timings (lower is better)

| Metric | GDScript | C# (.NET) | Rust (`gdext`) | Blood (`gdblood`) |
|---|---|---|---|---|
| Cold build (first build in clean folder) | *TBD* | *TBD* | *TBD* | *TBD* |
| Warm 1-line debug rebuild | *TBD* | *TBD* | *TBD* | *TBD* |
| Warm 1-line release rebuild | *TBD* | *TBD* | *TBD* | *TBD* |
| Fail-fast 1-line type-error check | *TBD* | *TBD* | *TBD* | *TBD* |

For existing debug-vs-release micro-timings inside gdblood, see
[Debug and release builds](PLATFORMS.md#debug-and-release-builds).
