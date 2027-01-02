---
name: gdblood
description: Build, test, playtest, and ship Godot 4 (4.7/4.8) games written in Blood 0.0.30 with gdblood. Use when a task touches a gdblood workspace (`workspace.blood`), `@derive(gdblood.Class)` nodes, `/// @script` `.blood` scripts, `gdblood` CLI commands (`check`, `doctor`, `play`, `game`, `docs`, `build --target`, `rename`, `upgrade`, `update`), or Godot GDExtension errors in a Blood project.
---

# gdblood

Native Blood (`0.0.30`) integration for **Godot 4.7 / 4.8** (`@derive(gdblood.Class)` `ClassDB` classes + attachable `/// @script` `.blood` scripts). Pure game rules stay effect-free (`State`), UI syncs via `changed`, and the CLI verifies types, tests, scenes, and headless playtests in one loop.

## First-time setup (if `gdblood` is not installed yet)

Run one command — it installs `gdblood`, Blood `0.0.30`, and this skill automatically:
- **macOS / Linux:** `curl -fsSL https://raw.githubusercontent.com/mrkordell/gdblood/dev/scripts/install.sh | sh`
- **Windows (PowerShell):** `irm https://raw.githubusercontent.com/mrkordell/gdblood/dev/scripts/install.ps1 | iex`

Then scaffold and verify a brand-new project directly (zero `git clone`, zero `--gdblood`):
```sh
gdblood doctor                                         # verify Blood, compiler, and Godot 4.7+
gdblood new my-game                                    # 2D starter (default); `--template 3d` for 3D Forward+ starter
cd my-game && gdblood check && gdblood play run tests/smoke.play
```
*(Or add Blood to an existing Godot project with `gdblood add path/to/project`. Offline? Pass `--gdblood /path/to/gdblood`.)*

## Quick start & golden loop

1. **Fresh clone/worktree?** `.gdblood/engine` bootstraps automatically on demand in `check`, `test`, `build`, `play`, and `game` (no manual `setup` required).
2. **Before writing code:** never search `gdblood/pkg/` with `rg` (it is `.ignore`d). Look up Godot, Blood stdlib, your own symbols, and guides offline with:
   ```sh
   gdblood docs Button.pressed Vector2.length TweenBuilder FloatBuffer
   gdblood docs --find as_node
   gdblood docs guides
   ```
3. **After every edit (fast, no Godot):**
   ```sh
   gdblood check --quick [--affected[=BASE]]   # markers, rules, blood check, tests, static play_lint, edit-box & copy checks
   blood test -k "test name"                   # single unit test
   ```
4. **Before finishing (boots Godot headlessly):**
   ```sh
   gdblood check                  # full build, .tscn/.tres/[sub_resource]/script/signal checks, 120-frame run
   ```
5. **Drive the game like a player (use `--close` for one-shot runs, or `stop` when done):**
   ```sh
   gdblood play start --close "look --interactive" "click @1" "step 60" "audit" "shot out.png"
   gdblood play --jobs 4 --perf --sheet shots.png tests/*.play     # parallel .play scripts + perf summary + contact sheet
   gdblood play diff-shots HEAD~1..HEAD tests/smoke.play --sheet diff.png --json
   ```

> Never edit `gdblood/` or `*/gdblood_generated/` — `gdblood` regenerates or replaces them on build and upgrade.

## CLI command map

Use `gdblood` (when installed via `scripts/install.sh` / `scripts/install.ps1`) or `./gdblood/gdblood` (vendored launcher inside a game):

| Command | Purpose |
|---|---|
| `gdblood new [--template 2d\|3d] [--godot 4.7\|4.8] FOLDER` | Scaffold a Godot + Blood game (`2d` default or `3d` Forward+ starter) with vendored `gdblood/`, `.agents/skills/gdblood/`, and passing `tests/smoke.play` (fetches & caches the SHA-256-verified starter bundle automatically; pass `--gdblood <dir>` offline; `--rules` for pure rules without Godot, incompatible with `--template 3d`) |
| `gdblood add PROJECT [NAME]` | Add Blood packages and the Press-Play editor plugin to an existing Godot project |
| `gdblood setup [GAME]` | Build library and run initial Godot import in a fresh clone/worktree (auto-hydrates `.godot/imported` via CoW cache with `.md5` sidecars) |
| `gdblood check [GAME] [--quick] [--affected[=BASE]] [--targets LIST] [--json]` | Fail-fast verification including static `play_lint` on `tests/*.play`, `--affected[=BASE]` git-scoped tests, `.tscn`/`.tres`/`[sub_resource]` property checks, and Linux cross-target compilation (`--targets linux,macos,windows\|all`; `--quick` skips Godot; exit `0`/`1`/`2`) |
| `gdblood doctor [--json]` | Diagnose Blood, compiler/linker, Godot version, `libblood_host`, project imports, and cross-compile SDKs |
| `gdblood test [GAME] [-k PATTERN] [--affected[=BASE]] [-- BLOOD ARGS]` | Generate bindings, type-check all extension code, and run Blood unit tests (`-k` / `--filter` filters tests; `--affected[=BASE]` scopes to git-changed packages and reverse dependents) |
| `gdblood build [GAME] [--release\|--debug\|--for-debugger\|--exports]` | Build native extension (`--to FILE` writes a standalone library) |
| `gdblood build [GAME] --target TARGET` | Cross-compile (`linux-x86_64`, `windows-x86_64`, `macos-arm64`, `macos-x86_64`, `all`) + `.made-from` hashes |
| `gdblood run / watch [GAME] [-- GODOT ARGS]` | Build and run; `watch` rebuilds on save and live-applies `.tres` edits on Linux (`--build-only` for editor) |
| `gdblood play start \| COMMAND \| [run] FILE.play \| lint \| reload \| diff-shots \| pins \| replay \| stop` | Agent+Human UI, 2D/3D visual & perf harness: Forward+ renderer honesty (`--renderer auto\|forward_plus\|mobile\|gl_compatibility`, `--display xvfb\|inherit`, renderer telemetry on `status`/`shot`/`play run`/`diff-shots`), parallel `.play` runs (`--jobs N`, `--perf`, `--sheet OUT.png`, `expect max_frame_ms`), static `play lint` (auto-run in `check`), build-first warm-restart `play reload [--replay]` (`/// @save_state`), `diff-shots BASE..HEAD FILE.play`, `start --close`, `--ui-only` & `.gdblood-play-ignore`, 3D/2D `click-world`/`hover-world`/`drag-world`, `group:<name>` (`--index N`), `hold`/`release` chord proofs, `mouse-delta`, `call`/`/// @query`, Blood enum `expect` (`== "Variant"` & `._variant`), `camera`/`camera2d`, `overlay`, 1-line `audit` (`--ui`, `--geometry`, `--clearance`), `@N` handles, Turn Deltas (`--quiet`), `zoom`, `state`/`diff`/`trace`, `record --shots`/`replay`, `say`, and Native Human-to-Agent Pins (`F9` / `Cmd+Shift+P` / `Ctrl+Shift+P` in any interactive debug/`playtest` run -> `.gdblood/pins/`, `user://gdblood_pins/`, or `GDBLOOD_PIN_OUTBOX` outbox + `play pins --to-test` / `--from-file`; `play help more` for full list) |
| `gdblood game [run\|compare\|profile\|clean]` | Run, trace-diff (`--trace` pinpoints first differing `gdblood_state.Trace` decision across `--with` or `--set` counterfactuals), `--lto off\|thin\|full`, stats-diff (`compare --stats [--top K] [--json]`), and profile `/// @command` rules with hard budget gates (`--max-us`, `--max-allocs`, `--max-bytes`) without Godot |
| `gdblood docs NAME \| --find WORD \| guides` | Offline signature, description, and verified example lookup (e.g. `docs --find as_node`) |
| `gdblood generate [--clean] [--godot 4.7\|4.8]` | Regenerate bindings; `--godot 4.8` opts the workspace into Godot 4.8 APIs (`// @godot 4.8`) |
| `gdblood rename Old New [--dry-run]` | Rename a class or exported field (`Class.old Class.new`) across Blood, `.tscn`, `.tres`, and scripts |
| `gdblood upgrade [--dry-run]` | Upgrade a project's vendored `gdblood/`, manifests, plugin, and migrated APIs |
| `gdblood update [--check] [--version vX.Y.Z]` | Self-update installed `gdblood` + `libblood_host` from SHA-256-verified GitHub Releases |
| `gdblood skill install [--project\|--global]` | Install this agent skill into `.agents/skills/gdblood` or `~/.agents/skills/gdblood` |
| `gdblood version` (`--version`, `-V`) | Print gdblood version, active Blood version, and host target |
| `gdblood source LOG` | Identify the exact source/commit that built the library named in a player's log |

## Modern v0.8 architecture & idioms

- **Pure `State` first, Godot second:** put game data and rules on `Foo.State` (`fn Foo.State.tick(mut s: Foo.State)`), including pure frame ticks `pub fn Foo.State._process(mut s: Foo.State, delta: f64)` (uses gdblood's direct plain-state fast path — zero Godot boundary overhead and directly unit-testable!).
- **Reactive `changed(me, s)`:** runs after `_ready` and whenever state mutates. Sync UI with `gdblood.show_rows(...)` (one per container) and `line.show_text(s.name)` (preserves caret). Never call `changed` manually.
- **Resources in `State` -> `gdblood.Keep<T>`:** store `RefCounted` textures/fonts/styles/tweens in `State` as `pub tex: gdblood.Keep<gdblood.ImageTexture> = gdblood.Keep.none()`, assign via `owned.keep()` or `gdblood.Keep.from_option(move opt)`, read with `.get()`.
- **Animations -> `TweenBuilder`:** chain `me.tween().property(node, "position", .Vector2(...), 0.2).trans(.QUAD).ease(.OUT).parallel().property(...).chain().interval(0.1).callback(me, Foo.DONE)` — zero manual `Ref` release boilerplate.
- **Bulk GPU/mesh/image floats -> `FloatBuffer`:** linear zero-copy `PackedFloat32Array` (`let buf = gdblood.FloatBuffer.new(n); defer buf.release()`) with `set_identity_transforms3d`, `set_transform3d`, `MultiMesh.set_float_buffer`, and `Image.create_from_float_buffer`.
- **Typed signals & payload enums:** mark enums `@derive(gdblood.GodotType)` and signals `@derive(gdblood.Signal)`, emit with `me.emit(MyClass.Event { ... })`, handle with `/// @handler` (`MyClass.ON_EVENT`).
- **Decoupled callbacks -> `Callback<A, R>`:** erase target class via `MyClass.HANDLER.on(me)`, invoke via `.call(...)` / `.ask(...)` / `.call_deferred(...)`.
- **Attachable `.blood` scripts:** add `/// @script` (or `/// @script global`) above `@derive(gdblood.Class) pub struct Foo.State` to attach directly to any Godot node with independent per-instance state.
- **Debug-only & pure-Blood decision tracing:** for Godot node code, emit events via `gdblood.trace(tag, actor, msg)` and `gdblood.trace_decision(tag, actor, decision, detail)`. For pure rules (zero Godot dependency), ask for `needs { gdblood_state.Trace }` and build records lazily via `gdblood_state.Trace.record_with() { gdblood_state.DecisionTrace { ... } }` (wrap hot simulation boundaries once with `provide { gdblood_state.Trace.Off } { w.tick_traced() }`, pass `--lto full` on `gdblood game` for deterministic release simulation/benchmark runs to avoid cross-shard inlining variance `anomalyco/blood#15138`, diff decisions directly with `gdblood game run/compare --trace` across `--with` commits or `--set` counterfactuals, query `Trace.Buffer` in `blood test`, and `provide { gdblood.GodotTrace }` in Godot to forward into `gdblood play trace [--tag TAG] [--actor ID]`).
- **Playtest markers (`/// @query` & `/// @save_state`):** mark read-only inspection methods `/// @query` (no `mut`, returns a value, mutation-guarded at compile time and runtime) so `.play` `expect`/`wait` expressions can call them safely; mark a `path: str -> Result<str, str>` snapshot hook `/// @save_state` alongside `/// @load_save` so F9 Human Pins (`play pins --to-test`) and build-first warm-restart `play reload` restore exact live scenes.
- **Godot 4.8 APIs:** opt in with `gdblood new --godot 4.8 my-game` or `gdblood generate --godot 4.8` (writes `// @godot 4.8` to `workspace.blood` and raises `.gdextension` `compatibility_minimum = "4.8"`).

See [references/idioms.md](references/idioms.md) for copy-paste examples of every pattern.

## High-frequency traps (Symptom -> Exact fix)

| Symptom | Exact fix |
|---|---|
| `position + step` / `v * 2.0` fails to compile | Value types have no operator overloading -> use `position.add(step)`, `v.scale(2.0)`, `node.add_position_x(dx)`. |
| Raw `Ref<T>` field in `State` rejected or linear error | Store `gdblood.Keep<T> = gdblood.Keep.none()`; fill with `res.keep()` or `gdblood.Keep.from_option(move res)`. |
| Unconsumed linear `Ref<T>` or `FloatBuffer` error | Call `.release()`, `.until_return()`, `.keep()`, `.to_variant()`, or `defer buf.release()`. |
| `check` flags Godot call inside `me.edit() { mut s => ... }` | Never call Godot while state box is open -> compute and return values from `edit`, then call Godot outside. |
| `i64` vs `u64` mismatch on `len()`, indexing, or `for i in 1..=3` | Blood `len()`, indices, and untyped range literals (`for i in 1..=3`) default to unsigned `u64`; Godot uses `i64` -> `xs[i.to_u64()]`, `xs.len().to_i64()`, and type signed loops `for i in 1i64..=3`. |
| Calling `reload_current_scene()` inside `Button.pressed` errors/traps | Tearing down the scene mid-signal dispatch frees the emitting button -> defer via `me.after(0.0, ...)` or `tree.as_object().call_deferred("reload_current_scene", [])`. |
| `f64` vs `f32` mismatch on `Vector2`/`Vector3`/`Color` | Godot math structs hold `f32` -> use `x.to_f32()` or `1.0f32`. |
| `Handler.with(frozen)` traps at runtime | `Frozen<T>` cannot be bound into signal connections -> store in a `State` field or pass directly. |
| `LineEdit` cursor jumps to start on every keystroke | Use `line.show_text(s.name)` instead of `line.set_text(s.name)`. |
| `/// @handler` / `/// @script` / `/// @method` ignored | Remove blank lines or `//` comments between `///` and the item/`@derive`. |
| Hand-renaming a class or exported field drops scene data | Always run `gdblood rename Old New` or `gdblood rename Class.old Class.new`. |
| Need `await` or Blood-to-Blood class inheritance | Neither exists -> use `me.after(sec, Foo.DONE)` / `/// @steps` / `me.tween()`, and compose structs + traits + `Callback<A, R>`. |
| `rg` finds nothing in `gdblood/pkg/` | Intentional (`.ignore` hides 1,900 generated files) -> use `gdblood docs <Name>` or `gdblood docs --find <word>`. |

## Reference files

| Need | Read |
|---|---|
| Inner loop, `check`, `game`, `build --target`, `--godot 4.8`, `upgrade`/`update` | [references/workflow.md](references/workflow.md) |
| Copy-paste Blood + Godot code patterns | [references/idioms.md](references/idioms.md) |
| Complete `Symptom -> Cause -> Exact fix` troubleshooting matrix | [references/traps.md](references/traps.md) |
| Driving and scripting headless playtests with `gdblood play` | [references/play.md](references/play.md) |
