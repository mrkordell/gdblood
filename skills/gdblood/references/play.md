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
| UI & mouse | `press "Button"`, `click 320,200`, `click Node`, `drag A B`, `hold ...` / `release`, `wheel Node down 3`, `hover "Label"` |
| Keyboard & state | `key Space`, `key Ctrl+S`, `type "hello"`, `action jump`, `set Player.hp = 5` |
| Time | `step 60` (frames), `wait $Player.score >= 3 [--frames 600]`, `wait look "Victory"` |

Modifiers after `click`/`drag`: `right`, `middle`, `shift`, `ctrl`, `alt`, `meta`; `--frames N` holds input for `N` frames.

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
