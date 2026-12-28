#!/usr/bin/env bash
# Builds a game that is past the limits gdblood once had, and checks that every class in it answers.
#
#   big_game_test.sh build FOLDER [small|large]    makes the game in an empty folder and builds it
#   big_game_test.sh run FOLDER GODOT
#
# Blood does not take over 256 classes, or over 256 methods of one, in one function. The state in these games is more
# than it takes when a struct is written out for each way that leads to it. And memory is what a large game runs out of
# first, so the build has a limit, a little above what it takes with 16 jobs. Lower it whenever that gets better.
# `verify.sh` takes the small game. Run the large one after a change to what gdblood writes for each class or field.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
game="$(cd "$2" && pwd)/big-game"

case "$1" in
  build)
    case "${3:-small}" in
      small) megabytes=3500 size=(--units 40 --screens 20 --marks 200 --acts 1) ;;
      large) megabytes=4600 size=(--units 240 --screens 20 --acts 1) ;;
      *) echo "big_game_test.sh: \`$3\` is neither small nor large" >&2 && exit 1 ;;
    esac
    "$ROOT/gdblood" new "$game" 2>/dev/null
    python3 "$ROOT/scripts/make_big_game.py" "$game" "${size[@]}" --unit-packages 2 --methods 260 --leagues 6
    cd "$game"
    python3 "$ROOT/scripts/run_with_memory_limit.py" "$megabytes" gdblood/gdblood build --debug
    ;;
  run)
    log="$game/game.log"
    XDG_DATA_HOME="$game" timeout 300 "$3" --headless --path "$game/godot" --script check_big_game.gd 2>&1 | tee "$log"
    grep -q GDBLOOD_BIG_GAME_OK "$log"
    if grep -q ERROR "$log"; then exit 1; fi
    ;;
  *)
    echo "big_game_test.sh: \`$1\` is neither build nor run" >&2
    exit 1
    ;;
esac
