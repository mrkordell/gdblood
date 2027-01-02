# Headless & Scripted Playtesting (`gdblood play`)

`gdblood play` builds your game, starts Godot over loopback TCP (zero Bash on Linux, Windows, and macOS), and freezes the game between commands so nothing drifts while you inspect state.

## Interactive & one-shot sessions

```sh
gdblood play start --close "look --interactive" "shot out.png"   # isolated one-shot: auto-stops Godot on pass/fail/signal
gdblood play start --ui-only "look --interactive"                # sticky UI-only mode (skips Blood FFI state reads)
gdblood play "click @1" "step 60" "look"                         # act via stable @N handle; returns automatic Turn Delta
gdblood play "click-world 10,0,5" "camera look-at @place"        # 3D/2D world click (Camera3D/Camera2D) & camera aim
gdblood play "drag-world group:enemies 200,150 steps 8"          # world-space drag & group:<name> [--index N] target
gdblood play "mouse-delta 120,-40 steps 6"                       # relative mouse motion under captured or visible mouse
gdblood play "call \$Player.reset()"                             # explicitly invoke a Godot or Blood @method
gdblood play "get Main"                                          # fields, properties, signal connections
gdblood play "get \$Player.position.x"                           # evaluate expression on node (use $Node)
gdblood play "places"                                            # 12x8 spatial map of clickable/drawn things
gdblood play "shot overview"                                     # capture named shot (or `shot screen.png`; omit --headless for shots)
gdblood play reload                                              # build-first warm restart (never kills session on compile error; restores @save_state or `--replay`)
gdblood play again                                               # rebuild, restart, replay every command so far
gdblood play lint tests/*.play                                   # static zero-Godot validator (auto-run in `gdblood check`)
gdblood play log 40                                              # last 40 lines of Godot output
gdblood play stop                                                # ALWAYS call for non-`--close` sessions
```

Useful `start` flags: `--scene res://other.tscn`, `--headless` (uncapped FPS by default via `--max-fps 0`, no `shot`), `--close` (guaranteed cleanup), `--ui-only` (skip Blood state reads), `--allow-error SUBSTR` (repeatable, or `GDBLOOD_PLAY_ALLOW_ERROR` split by newline / `;;`; downgrades matching engine errors to `note`), `--renderer auto|forward_plus|mobile|gl_compatibility` (or `GDBLOOD_PLAY_RENDERER`), `--display xvfb|inherit` (or `GDBLOOD_PLAY_DISPLAY=inherit` to opt in to a GPU display / `godot-stage` instead of Linux Xvfb; under Xvfb `--renderer auto` uses only software Vulkan ICDs and never touches hardware GPUs), `--size 1280x720`, `--max-fps 0|60` (`0` = uncapped; graphical sessions default to `10`), `--seed 1`, `--patience 10`, `--save file.json`, `--json`, `--quiet`. CLI commands share the exact same parser as `.play` files (modifiers like `click 742,657 right anywhere`, `key F9 quiet`, and `# comments` work identically in both). Run `gdblood play help more` for the full advanced reference.

**Renderer honesty:** `play` reads `[rendering]` `renderer/rendering_method` from `project.godot` (defaulting to `forward_plus` when absent) and verifies the actual active renderer via `RenderingServer` after startup. `status`, every `shot`, `play run --json`, and `diff-shots` report `renderer`, `driver`, `adapter`, `requested_renderer`, and `renderer_mismatch`. Under `--renderer auto`, a fallback from the project's renderer logs a stderr warning and appends `[gl_compatibility != project forward_plus!]`; an explicit `--renderer forward_plus|mobile|gl_compatibility` fails with exit `2` on launch failure, mismatch, or when combined with `--headless`.

## Core command vocabulary

| Category | Commands |
|---|---|
| Inspect | `look [NODE] [--interactive] [--filter TEXT] [--max-depth N]`, `tree [NODE] [--interactive] [--filter TEXT] [--max-depth N]`, `places [24x16\|hover]`, `get NODE`, `get $Node.prop`, `shot NAME\|file.png`, `log [N]` |
| Visual audits, overlays & zoom | `audit [NODE] [--ui] [--scene] [--geometry] [--clearance] [--errors] [--max-nodes N] [--ignore KIND] [--fail-on error\|warning]` (`--json`), `ui-audit [NODE]`, `scene-audit [NODE] [--max-nodes N]`, `overlay <wireframe,overdraw,collisions,bounds,ui-boxes,clearance\|custom\|off>`, `filmstrip OUT.png [--frames 60] [--shots 6]`, `diff-shot A.png B.png [--out DIFF.png] [--threshold N] [--expect-same] [--json]`, `diff-shots BASE..HEAD FILE.play [--sheet DIFF.png] [--threshold N] [--headless] [--json]`, `zoom IN.png WxH+X+Y [--scale 3] --out OUT.png [--json]`, `zoom --from-diff A.png B.png [--pad 16] [--scale 3] [--threshold 0] --out OUT.png [--json]` |
| Live DVR & trace | `state [Node.field]`, `diff [--since LABEL] [--save LABEL]`, `record NAME [--shots]` / `record-stop`, `replay <take-dir> [--diff] [--visual-threshold N] [--max-fps 60] [--json]`, `trace [--tag TAG] [--actor ID] [--clear]` (`--json`) |
| Whiteboard & pins | `say "MSG" [--at TARGET\|x,y] [--arrow TARGET\|x1,y1,x2,y2] [--clear]`, `pin "NOTE" [--at TARGET\|x,y]`, `pins [--clear \| --to-test <id> [OUT.play] \| --from-file <pin.json> [OUT.play]] [--json]` (live window: `F9` or `Ctrl+Shift+Click`) |
| UI, 2D/3D & mouse | `press TARGET [--index N]`, `click TARGET\|x,y [--index N]`, `click-world x,y[,z]\|Node\|@N\|@place\|group:<name> [right\|middle]`, `hover TARGET [--index N]`, `hover-world TARGET`, `drag-world A B [right\|middle] [steps N]`, `mouse-delta dx,dy [steps N]`, `camera [inspect \| look-at TARGET \| set x,y,z \| turn yaw,pitch]`, `camera2d [inspect \| set x,y [zoom z]]`, `drag A B`, `hold ...` / `release`, `wheel TARGET down 3` (alias `scroll`) |
| Keyboard, calls & state | `key Space`, `key Ctrl+S`, `type [@N] "hello"`, `action jump`, `set Player.hp = 5`, `call $Node.method(args...)` |
| Time & session | `step 60` (alias `frames`), `wait $Player.score >= 3 [--frames 600]`, `wait look "Victory"`, `reload [--replay]`, `lint [FILE.play ..] [--json]` |

Modifiers after `click`/`drag`: `right`, `middle`, `shift`, `ctrl`, `alt`, `meta`; `--frames N` holds input for `N` frames.

## Stable `@N` handles, Turn Deltas, and rich diagnostics

- **Session handles (`@N`):** `look` assigns each visible node a stable `@N` handle for the session (and returns `handles` under `--json`). Use `@N` anywhere a target is accepted: `click @3`, `press @3`, `hover @3`, `drag @4 @7`, `hold @3`, `wheel @3 down 3`, `type @4 "hello"` (focuses and types), `say "Here" --at @3`, `pin "Bug" --at @3`. Freed or detached handles report why they are gone. `LineEdit.secret` fields mask text as `*`.
- **Smart ambient settle:** Persistent ambient motion (clocks, spinners, pulsing widgets) is tracked automatically so future settles do not stall. When an action only observes known ambient motion, `--json` sets `"only_by_itself": true` with `ambient_note`.
- **Automatic Turn Deltas & noise control:** Every mutating action (`click`, `press`, `hover`, `click-world`, `hover-world`, `type`, `key`, `action`, `wheel`/`scroll`, `drag`, `hold`, `release`, `step`/`frames`, `set`) automatically returns a `turn` summary (`visible_modals`, Blood `Node.field` `state_changes` prioritized scalars-first within a 25ms/4KB budget, `new_errors`, `new_traces`). Opt out with `--quiet`, skip Blood state reads while keeping UI/modals/errors/traces via `--ui-only` (global, per-command, sticky `start --ui-only`, or `GDBLOOD_PLAY_UI_ONLY=1`), or add glob patterns (e.g. `spent_us`, `World/Grid.occupancy_bytes`) to `.gdblood-play-ignore` (repo root) or `.gdblood/play-ignore` (local) so noisy fields are skipped before FFI reads.
- **3D & 2D world targeting, groups, and camera aiming:** `click-world`, `hover-world`, and `drag-world <from> <to> [right|middle] [steps N]` project 3D (`x,y,z`) or 2D (`x,y`) coordinates, `Node3D`/`Node2D` paths, `@N` handles, `@places` targets, or `group:<name>` (`--index N`, sorted deterministically by node path) through the active `Camera3D` or `Camera2D` (returning structured `no_camera`, `behind_camera`, `off_screen`, or `blocked` errors with `camera look-at` hints). `camera` inspects or aims the active `Camera3D` (`camera`, `camera look-at TARGET`, `camera set x,y,z`, `camera turn yaw,pitch`) and `camera2d` inspects/positions `Camera2D`, detecting if game code overrides the camera on the next frame. Use `mouse-delta dx,dy [steps N]` for captured-mouse or freelook motion.
- **Blocker & ambiguity diagnostics:** Occluded clicks return `error_kind: "blocked"` with `target` and occluding `blocker` details. Ambiguous text matches return `error_kind: "ambiguous"` with indexed `candidates` — disambiguate directly with `--index N` (e.g. `gdblood play click "Buy" --index 1`) or by `@N` handle.

## Unified audits, overlays, visual rigs, diff-shots, and pure-Godot zoom

```sh
gdblood play "audit --fail-on error" --json              # UI hygiene (incl. LineEdit, clip_text, gdblood_text_boxes) + 3D spatial-hash geometry + runtime errors
gdblood play "audit --geometry --clearance --fail-on error" --json
                                                         # 12k-mesh duplicate/z-fighting/mirrored_scale/alpha_opaque_clash + CapsuleShape3D clearance along `gdblood_clearance_path` group / `gdblood_clearance_paths` meta (both run headless automatically!)
gdblood play "audit Main --ui --fail-on warning" --json  # scope to a subtree or section (--ui / --scene / --geometry / --clearance / --errors)
gdblood play "overlay collisions,bounds,clearance"       # zero-code overlays (`wireframe`, `overdraw`, `collisions`, `bounds`, `ui-boxes`, `clearance`, or custom `gdblood_overlay(name, enabled)` on group `gdblood_overlay_provider` / scene root; `overlay off` clears)
gdblood play "camera2d set 640,360 zoom 1.5"             # 2D camera positioning (counterpart to 3D `camera`)
gdblood play "shot overview"                             # named shot (composed by `play run --sheet OUT.png` and diffed by `play diff-shots`)
gdblood play "filmstrip walk.png --frames 60 --shots 6"  # step 60 frames and write one labeled 6-frame contact sheet
gdblood play run --sheet shots.png tests/smoke.play      # compose all named `shot <name>` frames into one labeled contact sheet PNG
gdblood play diff-shots HEAD~1..HEAD tests/smoke.play --sheet diff.png --json
                                                         # build BASE in isolated temp worktree, run FILE.play on both refs, write Before/After/Diff sheet sorted by visual delta
gdblood play diff-shot before.png after.png --out diff.png --expect-same --json
                                                         # works standalone (no running session) or inside a session
gdblood play zoom shot.png 120x48+640+300 --scale 3 --out crop.png --json
gdblood play zoom --from-diff before.png after.png --pad 16 --scale 3 --threshold 0 --out pair.png --json
                                                         # pure-Godot crop & side-by-side BEFORE/AFTER diff zoom (zero ImageMagick)
```

## Live state diffing, visual takes, callouts, pins, and traces

```sh
gdblood play "state"                                     # dump all Blood nodes' state (or `state Player.hp`)
gdblood play "diff --save before"                        # save a named Blood state snapshot
gdblood play "press Buy" "diff --since before"           # print exact `before -> after` Blood field changes
gdblood play "record shop_buy --shots" "press Buy" "step 30" "record-stop"
                                                         # saves .gdblood/takes/shop_buy/take.json, take.play, and shots/step_NNN.png
gdblood play replay shop_buy --diff --visual-threshold 0 --json
                                                         # auto-boots non-headless for --shots takes; writes replay-diff-step-NNN.png on visual divergence
gdblood play 'say "Check this price" --at @4 --arrow @4' # target-aware callout & arrow (`@N`, node path, text, or x,y / x1,y1,x2,y2)
gdblood play "say --clear"                               # clear callout overlay
gdblood play 'pin "Button clipped" --at @4'              # drop visual pin + save .gdblood/pins/<id>.json (+ .png + optional @save_state + Blood state)
gdblood play pins --json                                 # list saved pins (live or offline, including F9 / Ctrl+Shift+Click pins)
gdblood play pins --to-test <pin-id> tests/pin.play      # convert a saved pin into a reusable .play regression script (or `--from-file <pin.json>`)
gdblood play pins --clear                                # clear saved pins on disk and markers in any live session
gdblood play reload [--replay]                           # build-first warm restart: never kills session on compile error; restores via @save_state + @load_save or replays commands with `--replay`
gdblood play "trace --tag ai --actor 1" --json           # query debug-only gdblood.trace / trace_decision ring buffer
gdblood play "trace --clear"                             # reset ring buffer
```

**Native Human-to-Agent Pins (`pin.json` v1):** In any interactive debug or `playtest`-tagged run (Godot `F5`, `gdblood run`, `gdblood watch`, or local/exported playtest builds — with zero `project.godot` edits), gdblood auto-attaches a lightweight runtime overlay (`addons/gdblood/runtime/playtest_pins.gd`; stripped from pure release exports and skipped in headless/editor/`gdblood play` runs, or disabled via `GDBLOOD_PINS=0`). Press `F9`, `Cmd+Shift+P` (macOS), or `Ctrl+Shift+P` (Windows/Linux) — configurable via `GDBLOOD_PIN_HOTKEY` — to pause the game, capture a clean screenshot, sketch pen/arrow/box markup, enter a note, and atomically write `<pin_id>.json` (+ `.png`, optional `.annotated.png`, optional `_play_save_state` `.save`) to `<workspace>/.gdblood/pins/` locally, `user://gdblood_pins/` in standalone exports, or `GDBLOOD_PIN_OUTBOX` for external playtest launchers (configured with optional `GDBLOOD_PIN_GAME`/`CHANNEL`/`BUILD_ID`/`VERSION`/`COMMIT`). Set `GDBLOOD_INSPECT=1` when launching a plain local debug export or `F5` run if you want pins to include `/// @save_state` snapshots and internal Blood `State` fields in addition to exported properties (external launchers and `gdblood play` set it automatically), and do not put `addons/gdblood/*` in `export_presets.cfg` `exclude_filter` (gdblood's export plugin already strips editor-only files automatically). Convert any pin file directly into a regression test via `gdblood play pins --from-file <pin.json> tests/repro.play`.

## Reusable `.play` regression scripts (parallel, 1-line `audit`, frame-time gates)

Save a sequence to `tests/shop.play`:

```text
start res://main.tscn --seed 1
keep before = $Shop.coins
press "Buy"
wait look "Bought" "purchase confirmation"
expect $Shop.coins == before - 10
expect "Buy" disabled
expect still $Shop.stock >= 0
expect max_frame_ms < 25
audit
```

Run scripts in parallel (builds once, spawns isolated workers — default `min(files, 4)` or `--jobs N` / `-j N` / `GDBLOOD_PLAY_JOBS`):

```sh
gdblood play --jobs 4 --perf --shot-on-fail shots/ tests/*.play
# equivalent to: gdblood play run --jobs 4 --perf --shot-on-fail shots/ tests/*.play
```

- **Static `.play` linter (`gdblood play lint`):** validates `.play` syntax, flags, `hold`/`release` pairing, and target patterns statically in milliseconds with zero Godot; also runs automatically inside `gdblood check` whenever `tests/*.play` files exist.
- **Action ergonomics, `/// @query`, and Blood enum `expect`:**
  - `hold`/`release` chord proofs verify sustained keys/buttons across `step`/`mouse-delta` frames cleanly in `.play` scripts.
  - `call $Node.method(args...)` invokes mutating Godot or Blood `@method`s explicitly; mark read-only inspection methods with standalone `/// @query` (no `mut`, non-unit return, guarded against mutation at compile time and runtime) so `expect`/`wait` can call them safely.
  - Blood enum fields compare cleanly in `expect` (`expect $Player.mode == "Combat"` and `$Player.mode._variant`).
- **1-line `audit`:** inside `.play`, `audit` defaults to `--fail-on error`, counts toward `checks`, preserves `--headless`, and supports `--ignore KIND` (or `set_meta("gdblood_audit_ignore", ["kind"])` on specific nodes).
- **Built-in frame-time / hitch gates:** `expect` exposes pure CPU+physics+input frame metrics (excluding `--max-fps` idle sleep and frame 0 startup): `max_frame_ms`, `p95_frame_ms`, `avg_frame_ms`, `last_frame_ms`, `frame_count`, `step_max_frame_ms`, `step_p95_frame_ms`, `step_avg_frame_ms`. Add `--perf` to `play run` to print per-script `max`/`p95`/`avg` ms summaries (and include them in `--json`).
- **Turn Deltas off by default in `play run`:** pass `--turn-deltas` to opt in for debugging; every input that has no visible effect fails unless suffixed with `quiet` (e.g. `key F9 quiet`).
- Any Godot/Blood runtime error fails the script immediately and prints the failing line, state values, and last input.
- Coordinate clicks in `.play` files require `anywhere` (prefer node/label names, `group:<name>`, or `click-world` in 2D/3D, so tests survive layout tweaks). Note that `hold x,y right anywhere` moves the cursor to `(x, y)` before pressing, which injects a large synthetic mouse-motion delta when the game uses `MOUSE_MODE_CAPTURED`; prefer `mouse-delta dx,dy [steps N]` (or `action` / keyboard inputs) when mouse capture is active (bare `hold right` holds the Right Arrow key, not the right mouse button).
