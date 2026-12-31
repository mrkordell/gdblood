# Headless & Scripted Playtesting (`gdblood play`)

`gdblood play` builds your game, starts Godot over loopback TCP (zero Bash on Linux, Windows, and macOS), and freezes the game between commands so nothing drifts while you inspect state.

## Interactive session

```sh
gdblood play start "look"                                # build, boot, list visible UI
gdblood play "press Play" "step 60" "look"               # click button, advance 1s (60 frames), inspect
gdblood play "get Main"                                  # fields, properties, signal connections
gdblood play "get \$Player.position.x"                   # evaluate expression on node (use $Node)
gdblood play "places"                                    # 12x8 spatial map of clickable/drawn things
gdblood play "shot screen.png"                           # capture screenshot (omit --headless for shots)
gdblood play again                                       # rebuild, restart, replay every command so far
gdblood play log 40                                      # last 40 lines of Godot output
gdblood play stop                                        # ALWAYS call when finished
```

Useful `start` flags: `--scene res://other.tscn`, `--headless` (faster, no `shot`), `--size 1280x720`, `--max-fps 60`, `--seed 1`, `--patience 10`, `--save file.json`, `--json`.

## Core command vocabulary

| Category | Commands |
|---|---|
| Inspect | `look [NODE]`, `places [24x16\|hover]`, `tree [NODE]`, `get NODE`, `get $Node.prop`, `shot file.png`, `log [N]` |
| Visual audits | `ui-audit [NODE]` (`--json`), `scene-audit [--max-nodes N]` (`--json`), `filmstrip OUT.png [--frames 60] [--shots 6]`, `diff-shot A.png B.png [--out DIFF.png] [--expect-same] [--json]` |
| Live DVR & trace | `state [Node.field]`, `diff [--since LABEL] [--save LABEL]`, `record NAME` / `record-stop`, `say "MSG" [--at x,y] [--arrow x1,y1,x2,y2] [--clear]`, `trace [--tag TAG] [--actor ID] [--clear]` (`--json`) |
| UI & mouse | `press "Button"`, `click 320,200`, `click Node`, `drag A B`, `hold ...` / `release`, `wheel Node down 3`, `hover "Label"` |
| Keyboard & state | `key Space`, `key Ctrl+S`, `type "hello"`, `action jump`, `set Player.hp = 5` |
| Time | `step 60` (frames), `wait $Player.score >= 3 [--frames 600]`, `wait look "Victory"` |

Modifiers after `click`/`drag`: `right`, `middle`, `shift`, `ctrl`, `alt`, `meta`; `--frames N` holds input for `N` frames.

## Visual audits, filmstrips, and screenshot diffs

```sh
gdblood play "ui-audit" --json                           # overlapping controls, clipped text, out-of-bounds, zero-size, focus
gdblood play "scene-audit --max-nodes 500" --json        # NaN/Inf transforms, missing mesh/material, z-fighting, blank frame
gdblood play "filmstrip walk.png --frames 60 --shots 6"  # step 60 frames and write one labeled 6-frame contact sheet
gdblood play diff-shot before.png after.png --out diff.png --expect-same --json
                                                         # works standalone (no running session) or inside a session
```

## Live state diffing, DVR takes, callouts, and debug traces

```sh
gdblood play "state"                                     # dump all Blood nodes' state (or `state Player.hp`)
gdblood play "diff --save before"                        # save a named Blood state snapshot
gdblood play "press Buy" "diff --since before"           # print exact `before -> after` Blood field changes
gdblood play "record shop_buy" "press Buy" "step 30" "record-stop"
                                                         # writes .gdblood/takes/shop_buy/take.json + .play
gdblood play replay shop_buy --diff --json               # headless regression replay; reports first divergent step
gdblood play 'say "Watch here" --at 240,120 --arrow 240,120,400,260'
gdblood play "say --clear"                               # draw / clear temporary visual callout & arrow overlay
gdblood play "trace --tag ai --actor 1" --json           # query debug-only gdblood.trace / trace_decision ring buffer
gdblood play "trace --clear"                             # reset ring buffer
```

## Reusable `.play` regression scripts

Save a sequence to `tests/shop.play`:

```text
start res://main.tscn --seed 1
keep before = $Shop.coins
press "Buy"
wait look "Bought" "purchase confirmation"
expect $Shop.coins == before - 10
expect "Buy" disabled
expect still $Shop.stock >= 0
```

Run it cleanly in its own fresh process:

```sh
gdblood play run --shot-on-fail shots/ tests/shop.play
```

- Every input that has no visible effect fails unless suffixed with `quiet` (e.g. `key F9 quiet`).
- Any Godot/Blood runtime error fails the script immediately and prints the failing line, state values, and last input.
- Coordinate clicks in `.play` files require `anywhere` (prefer node/label names so tests survive layout tweaks).
