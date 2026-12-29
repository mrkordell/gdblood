#!/usr/bin/env bash
# Reloads `examples/live_reload` in a headless editor, while threads and the engine call its objects.
#
#   live_reload_test.sh build FOLDER [--debug]       makes the game in an empty folder, and its builds
#   live_reload_test.sh run FOLDER GODOT [ROUNDS]    100 reloads unless told otherwise
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
game="$(cd "$2" && pwd)/live-reload"
library="$game/godot/bin/liblive_reload.so"

case "$1" in
  build)
    "$ROOT/gdblood" new "$game" 2>/dev/null
    "$ROOT/scripts/add_rules.sh" "$game"
    rm -r "$game/godot"
    cp -r "$ROOT/examples/live_reload/godot_project" "$game/godot"
    rm -rf "$game/godot/bin" "$game/godot/.godot"
    # One extension whose source changes, as an author would change it.
    # Godot cannot take `refused`: a class extends another one, and one that names its own properties is gone.
    # In `tool` a class starts to run in the editor. In `renamed` a class has another name, and in `changed` a field, as after a rename by hand.
    for build in before after refused renamed changed tool; do
      rm -f "$game"/live_reload/{main,reload_*}.blood
      source=before
      if [ "$build" = after ]; then source=after; fi
      cp "$ROOT/examples/live_reload/$source"/*.blood "$game/live_reload/"
      cp "$ROOT/examples/live_reload/rules/$source.blood" "$game/live_reload_rules/table.blood"
      if [ "$build" = after ]; then
        cp "$ROOT"/examples/live_reload/before/reload_{listed_panel,shelf}.blood "$game/live_reload/"
      elif [ "$build" = refused ]; then
        rm "$game/live_reload/reload_listed_panel.blood"
        sed -i 's/node: gdblood.Panel/node: gdblood.Button/' "$game/live_reload/reload_old_panel.blood"
      elif [ "$build" = renamed ]; then
        sed -i 's/ReloadBook/ReloadVolume/g' "$game/live_reload/reload_shelf.blood"
      elif [ "$build" = tool ]; then
        sed -i 's|^/// Does not run.*|/// @tool|' "$game/live_reload/reload_plain.blood"
        sed -i 's|^/// Gone in.*|/// @tool|' "$game/live_reload/reload_plain.blood"
      elif [ "$build" = changed ]; then
        sed -i 's/pub caption/pub title/' "$game/live_reload/reload_old_panel.blood"
      fi
      (cd "$game" && gdblood/gdblood build ${3:+"$3"})
      cp "$library" "$game/godot/bin/$build.so"
    done
    ;;
  run)
    godot="$3"
    log="$game/editor.log"
    cp "$game/godot/bin/before.so" "$library.next"
    mv "$library.next" "$library"
    "$godot" --headless --import --path "$game/godot"
    "$godot" --headless --path "$game/godot" --script running_game_test.gd
    # The error output is long: every thread reports the object that the reload took from it.
    if ! GDBLOOD_RELOADS="${4:-100}" timeout 400 "$godot" --headless --editor --path "$game/godot" >"$log" 2>&1; then
      grep -a GDBLOOD_RELOAD_ "$log" || tail -n 40 "$log"
      exit 1
    fi
    grep -a GDBLOOD_RELOAD_OK "$log"
    ;;
  *)
    echo "live_reload_test.sh: \`$1\` is neither build nor run" >&2
    exit 1
    ;;
esac
