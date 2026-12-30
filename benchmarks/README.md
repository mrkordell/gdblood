# gdblood Benchmarks

Repeatable, checksum-verified benchmarks comparing **Blood** (`--debug` and `--release`) against typed **GDScript** inside Godot.

## Workloads

| Name | What it measures |
|---|---|
| `pure_sim` | Deterministic 2D entity + 32×32 spatial-grid fixed-point simulation (`512 entities × 200 steps = 102,400 entity-steps`) in a pure-rules Blood package (`bench_rules`) vs typed GDScript (`PackedInt64Array`). |
| `process_ticks` | Real Godot `SceneTree` main-loop `_process(delta)` dispatch (`2,000 nodes × 5 frames = 10,000 ticks`, with headless idle sleep disabled) on Blood `BenchTickNode` vs GDScript `Node`. |
| `state_edit_read` | `50,000` paired `me.edit() { mut s => ... }` + `me.read() { s => ... }` state cycles in Blood vs typed GDScript state mutation/read methods. |
| `signal_storm` | `10,000` typed signal emissions (`seq: i64, payload: i64`) and connected handler callbacks in Blood (`@derive(gdblood.Signal)`) vs GDScript (`signal`). |
| `packed_array_upload` | In-place fill and upload of `20` frames × `10,000` 3D transforms (`120,000 f32` per upload, `2.4M` floats total) via `MultiMesh.set_buffer` in Blood (`Vec<f32>`) vs GDScript (`PackedFloat32Array`). |

## Running

Requires Python 3, Blood, and Godot (zero Bash runtime dependencies; works on Linux, macOS, and Windows):

```bash
python3 benchmarks/run.py
```

Common options:

```bash
# Run with an explicit Godot binary and more iterations
python3 benchmarks/run.py --godot /path/to/godot --runs 7 --warmup 2

# Run only release mode or a subset of workloads
python3 benchmarks/run.py --mode release --only pure_sim,packed_array_upload

# Emit machine-readable JSON
python3 benchmarks/run.py --json
```

## Methodology

- **Bit-for-bit checksum parity:** Every workload computes a deterministic integer checksum (modulo `1,000,000,007`) and aborts if Blood (debug), Blood (release), and GDScript disagree.
- **Idiomatic typed GDScript:** All GDScript benchmarks use static types (`int`, `float`, `PackedInt64Array`, `PackedFloat32Array`) and pre-allocated buffers matching the Blood code.
- **True `--release` measurement:** Standard Godot editor binaries always load `*.debug.*` entries from `.gdextension`. To measure real `--release` codegen without modifying tracked files, `benchmarks/run.py` stages a temporary copy of `benchmarks/godot` under `benchmarks/.gdblood/release_project` pointing its debug entries at the freshly built release library.
- **Warmups & medians:** Each workload runs warmup iterations first and reports median wall time across measured iterations (`>1.00x` means Blood is faster than GDScript; `<1.00x` means GDScript is faster).
