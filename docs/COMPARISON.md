# How gdblood compares

An honest look at what you get out of the box with **`gdblood v0.7.0` (Blood `0.0.30`)** next to **GDScript**,
**Godot C# (.NET)**, and **Rust (`gdext` / `godot-rust`)** on Godot 4. Every option here has real strengths and real
limits; this page states both plainly without hiding trade-offs.

---

## Out-of-the-box tooling and workflow

| Dimension | GDScript | Godot C# (.NET) | Rust (`gdext`) | Blood (`gdblood v0.7.0`) |
|---|---|---|---|---|
| **Compile-time effect isolation & pure decision tracing** | No — any script can call engine APIs; separation is by convention and still runs inside Godot | Convention / separate `.csproj` library without Godot refs; no per-function effect tracking | Separate pure crate without `godot` dep; within a `gdext` crate any function can call Godot | **Yes** — engine calls require `needs { gdblood.Godot }`; pure rules, pure-Blood value math (`Vector2`/`3`, `Basis`, `Transform`, `Quaternion`, `Rect2`, `AABB`), and zero-cost `gdblood_state.Trace` (`Trace.Off` dead-code-eliminated at `-O2`, `Trace.Buffer` in tests/`game run`, stateless `gdblood.GodotTrace` in Godot) run without Godot; `check` rejects engine calls inside `edit` |
| **Headless unit tests, multi-seed diffs & profiling** | Boots Godot `--headless` + third-party framework (GUT / GdUnit4); editor profiler only; no built-in rule differ | Pure `.csproj` tests/benches via `dotnet test` / BenchmarkDotNet; node code needs Godot (GdUnit4 / GoDotTest); no built-in cross-commit rule differ | Pure crates via `cargo test` / Criterion / `perf`; engine tests via `#[itest]` in headless Godot; no built-in cross-commit rule differ | **Built in, no Godot boot** — `gdblood test`, `gdblood game run` (release rules), `gdblood game compare` (bit-exact diff vs `HEAD`/commits/`cases.jsonl` plus `--stats [--top K]` multi-seed mean/median/std, `delta_in_sds`, and top movers), and `gdblood game profile` (per-line time, heap allocations & hard `--max-us` / `--max-allocs` / `--max-bytes` CI gates) |
| **Fast check & cross-target loop** | Instant in the editor; dynamic paths defer some bugs to runtime; CLI check boots Godot `--headless --check-only` | Fast incremental `dotnet build` + Roslyn IDE diagnostics; scene/signal strings stay runtime-checked | `cargo check` + `rust-analyzer` without Godot; proc macros & large crate graphs slow cold checks; scene wiring stays runtime-checked | `gdblood check --quick` (`141 ms` warm type-error, markers, rules, edit-safety, unit tests, `--json`, no Godot) + full `gdblood check` (`.tscn`, `.tres` / `[sub_resource]` property validation, signals, short headless run) + Linux-hosted `gdblood check --targets linux,macos,windows\|all` (isolated `.gdblood/cross/<target>/`, exit `2` on missing SDK) + `gdblood doctor` + Blood `0.0.30` K2 contention auto-retry/exit-2 diagnosis. New Godot classes need `gdblood generate` before plain `blood check` |
| **Built-in 2D/3D playtester, audits & visual diffs** | None built in (use GUT/GdUnit4 helpers or custom scripts) | None built in (use GdUnit4 or custom harnesses) | None built in (write custom integration scenes) | **Built in** (`gdblood play`: parallel `.play` runs with `--jobs`/`--perf`/`--sheet OUT.png` & `expect max_frame_ms`, `diff-shots BASE..HEAD FILE.play` Before/After/Diff sheets, `start --close`, `--ui-only`/`.gdblood-play-ignore`, 3D `click-world`/`hover-world`/`camera` & 2D `camera2d`, zero-code `overlay` + `gdblood_overlay_provider`, headless `audit` covering `--ui` `LineEdit`/`clip_text`/`gdblood_text_boxes`, 12k-mesh spatial-hash `--geometry`, and generic `CapsuleShape3D` `--clearance`, stable `@N` handles, Turn Deltas, `filmstrip`, `diff-shot`, pure-Godot `zoom`, `state`/`diff`/`trace`, visual `record --shots`/`replay`, target-aware `say`, Human Pins `F9`/`Ctrl+Shift+Click`) on Linux, Windows & macOS; also works on GDScript/C# projects |
| **Press-Play editor plugin & 3-way scene merge** | Native to Godot — zero build step, instant Play, no library skew | Built-in MSBuild integration on Play; compile errors block launch in the MSBuild dock | External `cargo build` or custom plugin; opening/saving scenes with a stale or missing native library can drop unknown classes/fields | **Built in** (zero-Bash plugin on Linux, Windows, macOS): guided local setup, live first-launch progress banner (step, elapsed time, log tail, Cancel), background pre-build on focus, clickable `file:line` errors in the Blood panel, embedded `GDBLOOD_OWNED_LIBRARY_V1` ownership marker (`git pull`-safe rebuilds), and 3-way scene merge (with `.your-edits` backups) preventing dropped classes/fields |
| **Real scripts vs GDExtension classes** | Real `Script`, attachable to any node, full `extends` inheritance and `@tool` | Real `CSharpScript`, attachable to any node, full C# inheritance and `[Tool]` | GDExtension `ClassDB` classes only (`#[derive(GodotClass)]`); no Rust-to-Rust class inheritance (use composition/traits) | **Both:** `@derive(gdblood.Class)` `ClassDB` types **and** attachable `.blood` scripts (`/// @script` / `/// @script global`) via a C11 `ScriptLanguageExtension` host. **Limit:** Blood classes cannot inherit from another Blood class (GDScript can `extends` them; C# cannot) |
| **Compile-time checked signals & payload enums** | Godot 4 `Signal` properties exist, but argument signatures and `Variant` payloads are checked at runtime; no algebraic payload enums | `[Signal]` delegates check C#-to-C# signatures at compile time; payloads must be `Variant`-compatible (no sum-type payload enums) | Typed `#[signal]` checks signatures at compile time; custom payload enums need manual `GodotConvert`/`ToGodot` impls | `@derive(gdblood.Signal)` + `/// @handler` generate typed constants (`Main.CLICKED`) checked at compile time; `@derive(gdblood.GodotType)` / `@derive(gdblood.OneOf)` payload enums cross signals and `Variant` cleanly |
| **Resource safety vs lifetimes vs GC** | Ref-counted `RefCounted` + manual `queue_free()` for nodes; runtime `is_instance_valid` checks only | Tracing GC (possible allocation pauses) + `IDisposable` native wrappers; dangling handles throw at runtime | No GC; `Gd<T>` smart pointers + explicit Rust lifetimes + runtime `RefCell` borrow guards (`bind`/`bind_mut` panics on re-entry); manual `queue_free()` | **No GC, no lifetimes.** Linear `Ref<T>` (`release`, `until_return`, `to_variant`) catches leaks/double-frees at compile time; `Keep<T>` stores resources in state; traps isolate to the failing call with `file:line` backtraces. Trade-off: explicit linear handling and no operator overloading (`a.add(b)`) |
| **Warm 1-line rebuild speed** | Instant in the editor (`0 s`); CLI `--check-only` `242 ms` | Fast incremental MSBuild (`552 ms` debug / **`527 ms`** release on bench suite) | Fastest warm debug (**`385 ms`**), slow thin-LTO release (`21.70 s`) on bench suite | Fast warm debug (`521 ms` with `--opt=1`, **3.0×–13.6×** faster debug runtime than Rust) and fast warm release (**`1.00 s`**, **21.7×** faster than Rust) on bench suite, with shared cross-worktree cache and only referenced Godot classes compiled |
| **Cross-platform zero-VS builds & CI** | Nothing to compile; export templates work from any OS | Cross-platform .NET SDK (no Visual Studio required), plus platform workloads for export | Cargo + Rustup; Windows MSVC targets usually need VS Build Tools (or `xwin`/MinGW); macOS cross-builds need SDK tooling | Native builds need **no Visual Studio or Bash** on Windows (`llvm-mingw`) and **only Apple Command Line Tools** on macOS (no Xcode/Homebrew/Bash), with one-step `install.ps1`/`install.sh` installers, `gdblood update`, `build --target` / `check --targets` cross-compiles, and a copy-paste playable-builds CI workflow in [PLATFORMS.md](PLATFORMS.md#ci-playable-builds-on-push). macOS signing/notarization are not automated yet |
| **Hot reload** | First-class live reload in editor and running game | Editor assembly reload on rebuild; limited live reload in running game | Experimental GDExtension `reloadable = true` in editor; no live running-game code swap | `gdblood watch` cleanly restarts on save and live-reloads `.tres` resources on Linux. In-place editor reload (`reloadable = true` with state save/restore) is **experimental and off by default** (Linux CI tested, worker-thread reload caveat) |
| **Platform reach** | Desktop (Linux, Windows, macOS), Android, iOS, Web (WASM), consoles (third-party ports) | Desktop, Android, iOS; Web is experimental/limited; console support varies | Desktop, Android, iOS, experimental Web (WASM) | **Desktop only today:** Linux `x86-64` (primary), Windows `x64`, macOS `arm64`. No Web, mobile, or console targets yet; live `.tres` reload is Linux-only (`gdblood play` runs on Linux, Windows, and macOS) |
| **Ecosystem & maturity** | Production-proven, built into Godot, huge community and Asset Library | Production-proven, huge NuGet ecosystem, mature IDE debugging/refactoring (Rider, VS Code, VS) | Active, battle-tested Godot 4 ecosystem, full `crates.io` access | **Pre-1.0 / early development.** Blood (`0.0.30`) is young with a small ecosystem, evolving APIs, and maturing IDE/LSP support. Not ready to bet a commercial launch on yet |
| **AI-agent & human-in-the-loop friendliness** | Huge LLM training familiarity and instant iteration, but weak static guarantees and no built-in CLI check/play loop | Strong LLM familiarity and static C# types (`dotnet build`), but string-based Godot scene/signal wiring and no built-in UI driver | Strong static types and `cargo check`, though borrow/lifetime/proc-macro friction adds retries and UI testing requires custom harnesses | **Agent-first out of the box:** copy-paste Day-0 onboarding prompt, `gdblood new` auto-installs 1-page `AGENTS.md` + `.agents/skills/gdblood/` + passing `tests/smoke.play`, offline `gdblood docs`, `gdblood doctor`, `--json` diagnostics with `fix:` hints & honest exit codes (`0`/`1`/`2`), fresh-worktree auto-bootstrap & K2 contention resilience, headless `check`, `play` (parallel `.play`, `--perf`, `--sheet`, `diff-shots`, `camera2d`, 3D `click-world`/`camera`, zero-code `overlay`, 12k-mesh `audit --geometry`/`--clearance`/`--ui`, Human Pins), pure `Trace`, and `game compare --stats`/`profile`. Trade-off: minimal LLM pretraining on Blood, so agents lean on `AGENTS.md`, `skills/gdblood/`, and `gdblood docs` |

---

## Where gdblood wins today

- **Enforced separation of pure game logic from the engine.** `needs { gdblood.Godot }` is not a style guideline — the
  compiler rejects engine calls in pure rules, and `gdblood check` catches hidden engine calls inside `me.edit()` blocks.
  Pure-Blood value math (`Vector2`/`3`, `Quaternion`, `Basis`, `Transform2D`/`3D`, `Rect2`, `AABB`), unit tests,
  zero-cost pure decision tracing (`gdblood_state.Trace`), multi-seed statistical comparisons (`gdblood game compare
  --stats`), and per-line profiling (`gdblood game profile`) all run natively at full compiled speed without ever
  launching Godot.
- **Turnkey visual QA and agent-first studio loop.** From Day 0, `gdblood new` ships `AGENTS.md`,
  `.agents/skills/gdblood/`, and a passing `tests/smoke.play`. Agents and humans share one CLI across `check`
  (including Linux cross-target `--targets`), `doctor`, `play` (parallel `.play` scripts, `--sheet` contact sheets,
  `diff-shots BASE..HEAD` Before/After/Diff sheets, zero-code `overlay` + `gdblood_overlay_provider`, headless
  `audit --ui`/`--geometry`/`--clearance`, `F9` Human Pins), `game`, `docs`, `rename`, `upgrade`, and `update`.
- **Safer native extension workflow in the Godot editor.** Native Press-Play builds on Linux, Windows, and macOS without
  Visual Studio or Bash, a live first-launch progress banner, clickable `file:line` error panels, embedded binary
  ownership so `git pull` never traps developers on stale `.dll`/`.dylib` files, and 3-way scene merging so Godot does
  not wipe scene properties when source gets ahead of the loaded library.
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
- **Pre-1.0 language and binding stability.** Blood (`0.0.30`) and `gdblood` are still evolving before 1.0.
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
- **Godot:** `4.7.2.stable.mono.official.ed1daf0bf` (headless, `Engine.max_fps = 0`, headless idle sleep disabled)
- **Blood (`gdblood v0.7.0`):** `blood 0.0.30` (`#b47e811c`, store vintage `#0a10e4f8`, `BLOOD_JOBS=2`)
- **Rust (`gdext`):** `rustc 1.99.1` / `cargo 1.99.1`, `godot 0.5.6` (`features = ["api-4-7"]`, release `opt-level = 3`,
  `lto = "thin"`, `codegen-units = 1`, `CARGO_BUILD_JOBS=2`)
- **C# (.NET):** `.NET 10.0.403`, `Godot.NET.Sdk 4.7.2` (`net10.0`, compiled `-c Release` so Godot runs true Release
  IL + RyuJIT; `dotnet build -m:2`)

### Runtime workloads (median wall time — lower is better)

Measured with `python3 benchmarks/run.py --langs gdscript,csharp,rust,blood --suite runtime --mode both --runs 7 --warmup 2`
(2 warmups + 7 measured runs, median ms; `>1.00×` means Blood release is faster; fastest result in each row is bolded):

| Workload | GDScript (typed) | C# (.NET, Release) | Rust (debug) | Rust (release) | Blood (debug) | Blood (release) | Blood (rel) vs GD | Blood (rel) vs C# | Blood (rel) vs Rust (rel) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **`pure_sim`** (512 entities × 200 steps, 32×32 grid) | 26.50 ms | 0.57 ms | 6.26 ms | 0.47 ms | **0.46 ms** | 0.48 ms | **55.68×** | **1.20×** | 0.98× |
| **`process_ticks`** (2,000 nodes × 5 frames = 10k ticks) | 0.97 ms | 10.40 ms | 2.47 ms | **0.21 ms** | 0.77 ms | 0.34 ms | **2.89×** | **30.96×** | 0.62× |
| **`state_edit_read`** (50k paired edit + read cycles) | 8.01 ms | **0.21 ms** | 23.10 ms | 1.42 ms | 5.05 ms | 1.77 ms | **4.53×** | 0.12× | 0.80× |
| **`signal_storm`** (10k typed signal emits + handlers) | **1.71 ms** | 4.65 ms | 29.10 ms | 2.54 ms | 5.00 ms | 2.23 ms | 0.77× | **2.09×** | **1.14×** |
| **`packed_array_upload`** (20 × 10k MultiMesh3D transforms) | 19.71 ms | 0.84 ms | 2.30 ms | **0.42 ms** | 0.76 ms | 0.52 ms | **37.68×** | **1.61×** | 0.81× |

Compiled extension sizes on Linux `x86_64`: Blood release **`0.69 MiB`** (`723 KB`) / debug **`2.46 MiB`** (`2.58 MB`)
vs Rust `gdext` release `3.41 MiB` (`3.58 MB`, **4.95× larger**) / debug `103.31 MiB` (`108.3 MB`, **41.9× larger**).

**Honest runtime takeaways:**

- **Where Blood (`gdblood v0.7.0`) wins or stays near the top:**
  - `signal_storm` (`2.23 ms` release / `5.00 ms` debug): **beats Rust release (`2.54 ms`, 1.14× faster)** and
    **C# (`4.65 ms`, 2.09× faster)**, and runs **5.82× faster in debug than Rust debug** (`29.10 ms`).
  - `pure_sim` (`0.48 ms` release / **`0.46 ms` debug**): within **2%** of Rust `-O3 + LTO` (`0.47 ms`), **1.20× faster
    than C# Release** (`0.57 ms`), and **55.7× faster than typed GDScript** (`26.50 ms`). Notably, **Blood debug
    (`0.46 ms`) is 13.6× faster than Rust debug (`6.26 ms`)**, so day-to-day editor runs match release speed.
  - `packed_array_upload` (`0.52 ms` release / `0.76 ms` debug): using zero-copy `gdblood.FloatBuffer` +
    `MultiMesh.set_float_buffer` (with zero `std.Unsafe`), Blood is **37.7× faster than GDScript**, **1.61× faster
    than C#**, within 19% of Rust release (`0.42 ms`), and **3.03× faster in debug than Rust debug** (`2.30 ms`).
  - `process_ticks` (`0.34 ms` release / `0.77 ms` debug): using direct plain-state `State._process(mut s, delta)`
    dispatch over gdblood's lock-free C11 seqlock plain-state slab, Blood is **31.0× faster than C# (.NET)**
    (`10.40 ms`), **2.89× faster than GDScript** (`0.97 ms`), and **3.21× faster in debug than Rust debug** (`2.47 ms`).
  - `state_edit_read` (`1.77 ms` release / `5.05 ms` debug): **4.53× faster than GDScript** (`8.01 ms`), within 20% of
    Rust release (`1.42 ms`), and **4.58× faster in debug than Rust debug** (`23.10 ms`).
  - **Debug-mode performance across the board:** Blood debug (`--opt=1`) beats Rust debug (`-O0`) on **all 5 workloads
    (3.0×–13.6× faster)**.
- **Where Rust, C#, and GDScript win (and why):**
  - **Rust release leads `process_ticks` (`0.21 ms`) and `packed_array_upload` (`0.42 ms`), and edges out `pure_sim`
    (`0.47 ms`):** Rust's `INode::process(&mut self)` avoids gdblood's trap-isolation and thread-safe seqlock writeback,
    and `PackedFloat32Array::as_mut_slice()` writes directly to Godot's raw pointer without Blood's zero-`Unsafe`
    `FloatBuffer` transfer.
  - **GDScript leads same-node `signal_storm` (`1.71 ms`):** GDScript stays inside Godot's VM without crossing the
    GDExtension C boundary.
  - **C# (.NET) wins `state_edit_read` (`0.21 ms` vs Rust `1.42 ms` / Blood `1.77 ms`):** C# reads and writes managed
    `Node` fields directly with no runtime re-entrancy borrow guard, whereas both Blood (`ObjectState` `edit`/`read`
    over the C11 seqlock plain-state slab) and Rust `gdext` (`GdCell` `bind_mut`/`bind`) enforce re-entrancy and
    trap/borrow safety on every access. In real games, batch mutations inside a single `me.edit() { mut s => ... }`
    block rather than looping tens of thousands of tiny guards.

### Iteration loop timings (`--jobs 2`, lower is better)

Measured with `python3 benchmarks/run.py --langs gdscript,csharp,rust,blood --suite build --mode both --jobs 2` on
isolated scratch copies with truly empty per-run cold caches across all languages (Blood isolates `XDG_CACHE_HOME`,
`BLOOD_CACHE_DIR`, and `LOCALAPPDATA` in an external temp dir with `GDBLOOD_SHARED=0`; Rust uses an empty
`CARGO_TARGET_DIR` + `--offline`; C# uses empty `bin/`/`obj/`; all compiled toolchains share `--jobs 2` via
`BLOOD_JOBS=2`, `CARGO_BUILD_JOBS=2`, and `dotnet build -m:2`; warm 1-line edits and type-error checks all target the
Godot-linked package symmetrically; fastest result in each column is bolded):

| Language | Cold Debug | Cold Release | Warm 1-Line Debug | Warm 1-Line Release | Warm Type-Error Feedback |
|---|---:|---:|---:|---:|---:|
| **Blood (`gdblood v0.7.0`)** | 4.97 s | 13.57 s | 521 ms | 1.00 s | **141 ms** (`gdblood check --quick`) |
| **Rust (`gdext`)** | 31.59 s | 73.17 s | **385 ms** | 21.70 s | 230 ms (`cargo check`) |
| **C# (.NET)** | **1.14 s** | **1.13 s**† | 552 ms | **527 ms** | 515 ms (`dotnet build --no-restore`) |
| **GDScript** | N/A | N/A | 242 ms\* | N/A | 238 ms\* (`godot --check-only`) |

*\*GDScript has no compile step; CLI `godot --headless --check-only` includes headless Godot startup (~240 ms), whereas
inside the Godot editor parse and type feedback is effectively instant.*

*†C# compiles only the small game assembly against pre-compiled NuGet `GodotSharp` binaries and emits IL (no LLVM
codegen/LTO).*

**Honest iteration takeaways:**

- **Warm 1-line type-error feedback (Godot-linked package):** **Blood `gdblood check --quick` (`141 ms`)** leads **all
  four CLI toolchains** — **1.63× faster than Rust `cargo check` (`230 ms`)**, **1.69× faster than headless Godot
  `--check-only` (`238 ms`)**, and **3.65× faster than C# `dotnet build --no-restore` (`515 ms`)**.
- **Warm 1-line debug rebuild (Godot-linked package):** Rust (`385 ms`) leads warm debug compile time on this machine,
  while **Blood `0.0.30` (`521 ms`)** beats C# (`552 ms`) and ships `--opt=1` debug codegen that runs **3.0×–13.6×
  faster** than Rust debug across all 5 runtime workloads.
- **Warm 1-line release rebuild:** C# (`527 ms`) leads overall (IL emit only), while **Blood (`1.00 s`)** is **21.7×
  faster than Rust `gdext`** (`21.70 s` with thin LTO).
- **Cold native builds (`--jobs 2`, truly empty stores):** Blood `0.0.30` (`4.97 s` debug / `13.57 s` release) is
  **6.35× faster than Rust `gdext`** on cold debug (`31.59 s`) and **5.39× faster** on cold release (`73.17 s`), while
  C# (.NET) leads cold builds overall (`1.14 s` / `1.13 s`) because `GodotSharp` ships pre-compiled and Roslyn emits IL
  rather than native LLVM machine code.

For micro-timings comparing gdblood's `--for-debugger`, `--debug`, and `--release` modes, see
[Debug and release builds](PLATFORMS.md#debug-and-release-builds).
