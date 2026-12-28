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
    rm -r "$game/godot"
    cp -r "$ROOT/examples/live_reload/godot_project" "$game/godot"
    rm -rf "$game/godot/bin" "$game/godot/.godot"
    # One extension whose source changes, as an author would change it.
    for build in before after lacking; do
      rm -f "$game"/live_reload/{click_counter,reload_*}.blood
      cp "$ROOT/examples/live_reload/${build/lacking/after}"/*.blood "$game/live_reload/"
      # A class that does not run in the editor cannot go in a reload, so only `lacking` is without these.
      if [ "$build" = after ]; then
        cp "$ROOT"/examples/live_reload/before/reload_{quiet_panel,quiet_note,deep_note}.blood "$game/live_reload/"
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
