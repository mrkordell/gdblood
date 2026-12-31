# gdblood Benchmarks

Repeatable, bit-for-bit checksum-verified benchmarks comparing **Typed GDScript**, **C# (.NET Release)**, **Rust (`gdext` debug & release)**, and **Blood (`gdblood` debug & release)** inside Godot — plus cold/warm build and type-error iteration speed.

## Workloads

| Name | What it measures |
|---|---|
| `pure_sim` | Deterministic 2D entity + 32×32 spatial-grid fixed-point simulation (`512 entities × 200 steps = 102,400 entity-steps`) in pure Blood (`bench_rules`), Rust (`Vec<i64>`), C# (`long[]`), and typed GDScript (`PackedInt64Array`). |
| `process_ticks` | Real Godot `SceneTree` main-loop `_process(delta)` dispatch (`2,000 nodes × 5 frames = 10,000 ticks`, headless idle sleep disabled) across all 4 languages (using `BenchTickNode.State._process(mut s, delta)` direct plain-state dispatch in Blood). |
| `state_edit_read` | `50,000` paired state mutation + readback cycles on a Godot `Node` using each language's idiomatic access pattern: Blood `me.edit()`/`me.read()` (`ObjectState` guard), Rust `bind_mut()`/`bind()` (`GdCell` guard), C# direct `Node` methods, and GDScript typed `Node` methods. |
| `signal_storm` | `10,000` typed Godot signal emissions (`seq: i64, payload: i64`) and connected handler callbacks across all 4 languages. |
| `packed_array_upload` | In-place fill and upload of `20` frames × `10,000` 3D transforms (`120,000 f32` per upload, `2.4M` floats total) via zero-copy `MultiMesh` upload (`gdblood.FloatBuffer` + `MultiMesh.set_float_buffer` in Blood, `PackedFloat32Array::as_mut_slice` in Rust, `float[]` in C#, `PackedFloat32Array` in GDScript). |

## Running

Requires Python 3, Blood, and Godot (zero Bash runtime dependencies; works on Linux, macOS, and Windows). Optional toolchains (`cargo` for Rust, `dotnet` + Godot `.NET` for C#) are auto-detected and gracefully skipped when absent:

```bash
# Run runtime benchmarks for all detected languages
python3 benchmarks/run.py

# Run both runtime and build/iteration-speed benchmarks across all 4 languages
python3 benchmarks/run.py --langs gdscript,blood,csharp,rust --suite all

# Run Blood vs GDScript only, or release mode only
python3 benchmarks/run.py --langs gdscript,blood --mode release --runs 7 --warmup 2

# Explicit Godot binary + machine-readable JSON output
python3 benchmarks/run.py --godot /path/to/godot --suite all --json
```

## Methodology

- **Bit-for-bit checksum parity:** Every runtime workload computes a deterministic integer checksum modulo `1,000,000,007`, and `benchmarks/run.py` aborts if any language or build mode disagrees.
- **Idiomatic code per language:** Every implementation uses standard static types, pre-allocated buffers, and release optimizations (`gdblood build --release`, `cargo build --release` with `opt-level = 3` and `lto = "thin"`, `dotnet build -c Release`).
- **Isolated staging:** Each `(language, mode)` runs in its own temporary staged Godot project under `benchmarks/.gdblood/` so extensions never collide and tracked files stay clean. Standard Godot editor binaries always load `*.debug.*` extension paths and `.godot/mono/temp/bin/Debug/` assemblies; `run.py` stages each compiled release artifact into that slot so Godot executes true release codegen.
- **Iteration / build speed (`--suite build` / `--suite all`):** Runs on isolated scratch copies under `benchmarks/.gdblood/build_bench/` with separate empty caches/stores for Cold Debug and Cold Release across every language (Blood isolates `XDG_CACHE_HOME`, `BLOOD_CACHE_DIR`, and Windows `LOCALAPPDATA` in a fresh temporary directory outside the checkout plus `GDBLOOD_SHARED=0` with `BLOOD_DB`/`GDBLOOD_CACHE_DIR` cleared; Rust uses an empty `CARGO_TARGET_DIR`; C# uses empty `bin/`/`obj/`). All three compiled toolchains share the same `--jobs N` cap (`BLOOD_JOBS`, `CARGO_BUILD_JOBS`, `dotnet build -m:N`), and warm 1-line edits + type-error checks modify the Godot-linked extension code symmetrically (`gdblood_bench/bench_runner.blood`, `rust/src/lib.rs`, `csharp/CsStateNode.cs`, `godot/run_benchmarks.gd`).
