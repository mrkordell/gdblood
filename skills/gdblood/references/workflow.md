# gdblood Workflow Reference

## 1. Fast inner loop

| Step | Command | When |
|---|---|---|
| Lookup APIs | `gdblood docs <Name>` / `gdblood docs --find as_node` | Before guessing a Godot method, signal, conversion helper, enum, or Blood std signature |
| Diagnose setup | `gdblood doctor [--json]` | Verify Blood pin, C compiler/linker, Godot version, `libblood_host`, imports, and cross SDKs |
| Fast verify | `gdblood check --quick [--affected[=BASE]]` | After every code edit (markers, rules, `blood check`, `blood test`, static `play_lint` on `tests/*.play`, `edit`-box & silent-copy checks; no Godot) |
| Scoped tests | `gdblood test --affected[=BASE]` / `blood test -k "sub"` | Run only tests in git-changed packages (+ reverse dependents) or a single pure rule test |
| Full verify | `gdblood check [--affected[=BASE]]` | Before finishing (builds library, validates `.tscn`, `.tres` / `[sub_resource]` silent property mismatches, scripts, signals, `play_lint`, and runs main scene 120 frames) |
| Cross-target | `gdblood check --targets linux,macos,windows` | Linux-hosted cross-target compilation check (`--targets all` supported; isolated in `.gdblood/cross/<target>/`; exit `2` if SDK missing) |
| Machine-readable | `gdblood check --json` / `gdblood docs --json <Name>` | Automated parsing (`0` pass, `1` issues, `2` could not run) |

Set `GDBLOOD_MAX_FPS=10` on shared machines so `check`/`play`/`run` keep CPU usage polite.

- **Fresh clone / worktree auto-bootstrap & `.godot/imported` CoW cache:** `check`, `test`, `build`, `play`, and `game` automatically bootstrap `.gdblood/engine` on demand before invoking Blood — no manual `setup` or `generate` step required. When `setup` or automatic imports run, `gdblood` hydrates `.godot/imported/` (plus `.md5` sidecars) from a content-addressed cross-worktree CoW cache (`~/.cache/gdblood/imports`, 2 GiB LRU cap; override with `GDBLOOD_IMPORT_CACHE` or disable with `GDBLOOD_NO_IMPORT_CACHE=1`) before Godot refreshes `.godot/uid_cache.bin`, avoiding full asset re-imports in new worktrees.
- **Unified re-entrant locking & K2 contention resilience:** competing `gdblood` invocations in one folder serialize through a re-entrant `.gdblood/turn` lock (nested invocations in the same process tree never deadlock). If concurrent Blood `0.0.30` K2 store writes collide (e.g. from a plain `blood` call), `gdblood` auto-retries with jittered backoff and exits with code `2` + a clear store-contention diagnosis if contention persists.
- **Embedded library ownership (`GDBLOOD_OWNED_LIBRARY_V1`):** every gdblood-built `.so`/`.dylib`/`.dll` embeds `GDBLOOD_OWNED_LIBRARY_V1`, so `gdblood` never refuses to replace prebuilt libraries pulled via `git pull` while still refusing to overwrite unknown foreign libraries.

## 2. Pure rules benchmarking & regression diffs (`gdblood game`)

Mark pure entry points with `/// @command` in your rules package, then run release-mode checks without Godot:

```sh
gdblood game                              # list @command functions
gdblood game run sim cases.jsonl          # run every case in release mode (`--lto off|thin|full`, default `off`)
gdblood game run sim cases.jsonl --trace --out results
                                          # capture pure-Blood `gdblood_state.Trace` decisions alongside JSON
gdblood game compare sim cases.jsonl      # bit-exact diff vs HEAD (--tolerance 0.001 for floats)
gdblood game compare sim cases.jsonl:1 --trace --set speed=1.2
                                          # pinpoint first differing `Trace` decision (against `--with` ref or un-overridden baseline under `--set`)
gdblood game compare sim cases.jsonl --stats --top 5 --json
                                          # multi-seed mean/median/std, delta_in_sds, and top-K movers
gdblood game profile sim cases.jsonl:1 --lto full
                                          # line-level timing, allocations, and peak memory (full LTO for deterministic benchmarks)
gdblood game profile sim cases.jsonl:1 --max-us 500 --max-allocs 0 --max-bytes 0
                                          # fail with exit code 1 if any performance budget is exceeded
```

## 3. Cross-compilation (`gdblood build --target`)

Build release/debug libraries for other desktop platforms with zero Bash scripts:

```sh
gdblood build --target windows-x86_64     # needs GDBLOOD_LLVM_MINGW=/path/to/llvm-mingw
gdblood build --target macos-arm64        # needs GDBLOOD_ZIG=/path/to/zig-x86_64-linux-0.15.2
gdblood build --target macos-x86_64
gdblood build --target all                # builds every target listed in .gdextension
```

Each cross-build writes a matching `.made-from` source hash beside the library so Godot's export plugin can ship it without rebuilding on the target OS. For automated GitHub Actions builds that ship playable Linux/Windows/macOS exports on push, see `docs/PLATFORMS.md#ci-playable-builds-on-push`.

## 4. Godot 4.7 vs 4.8 API bindings

Projects default to Godot `4.7` bindings (forward-compatible with Godot 4.7, 4.7.2, and 4.8). To opt into APIs added in Godot 4.8:

```sh
gdblood new --godot 4.8 my-game           # new project targeting 4.8
gdblood generate --godot 4.8              # opt an existing workspace into 4.8
```

This adds `// @godot 4.8` to `workspace.blood` and sets `compatibility_minimum = "4.8"` in `.gdextension` files.

## 5. Refactoring, upgrading, and updating

- **Rename safely:** `gdblood rename OldClass NewClass` or `gdblood rename Hero.hp Hero.health` (add `--dry-run` to preview). Commit to git first; if interrupted, re-run the same command.
- **Upgrade a project's vendored `gdblood/`:** `gdblood --in my-game upgrade` (preview with `--dry-run`). Updates manifests, editor plugin, script host, and migrated names.
- **Self-update the installed `gdblood` CLI + `libblood_host`:**
  ```sh
  gdblood update --check                  # check current vs latest GitHub Release without writing
  gdblood update                          # download, SHA-256 verify, and atomically replace binaries
  gdblood update --version v0.8.3         # pin a specific release tag
  ```
- **Install this agent skill:**
  ```sh
  gdblood skill install --project         # -> .agents/skills/gdblood
  gdblood skill install --global          # -> ~/.agents/skills/gdblood
  ```
- **Manifest forward-compatibility (`Ffi.links`):** `package.blood` manifests dual-accept both legacy `Ffi { common/linux/macos/windows: Link { ... } }` blocks and Blood `0.0.29+` (pinned `0.0.30`) target-filtered `Ffi { links: [Link { target: ..., ... }] }` blocks (plus `test_deps`), preserving user `ffi:` entries across `check`, `generate`, `build`, and `upgrade`.
- **Press-Play editor safety & first-launch banner:** Godot's `addons/gdblood` plugin shows a first-launch progress banner (**Step 1/2** toolchain probe + **Step 2/2** first compile, live elapsed time, rolling build log tail, and clickable **Cancel** button alongside `Esc`), pre-builds on editor focus, blocks Play on compile errors with clickable `file:line` links in the **Blood** panel, reloads clean open Blood scenes after guided setup builds (protecting stale `MissingNode` tabs from corrupting `.tscn` on save), and three-way merges `.tscn`/`.tres` files (writing `NAME.your-edits.EXT` on conflict) if the editor is behind your source.
