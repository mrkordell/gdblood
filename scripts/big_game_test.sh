#!/usr/bin/env bash
# Builds a game that is past the limits gdblood once had, and checks that every class in it answers.
#
#   big_game_test.sh build FOLDER [small|large]    makes the game in an empty folder and builds it
#   big_game_test.sh run FOLDER GODOT
#
# Blood does not take over 256 classes, or over 256 methods of one, in one function. The state in these games is more
# than it takes when a struct is written out for each way that leads to it. And memory is what a large game runs out of
# first, so the build has a limit for it, well above what it takes. The functions and the code are what it took when they
# were last written down here. `measure_build.py` says how they have changed since and fails far above. Write down the new
# numbers with a change that is worth it in every class.
#
# Then a class gets one more method, and nearly every object file has to stay as it is. The class is the first of its
# package: whatever moves the lines of the classes after it makes Blood compile them all again.
# `verify.sh` takes the small game. Run the large one after a change to what gdblood writes for each class or field.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
game="$(cd "$2" && pwd)/big-game"

case "$1" in
  build)
    case "${3:-small}" in
      small) limits=(--memory 3050 --functions 31844 --code 14538) size=(--units 40 --screens 20 --marks 200 --acts 1) ;;
      large) limits=(--memory 4600 --functions 45810 --code 20476) size=(--units 240 --screens 20 --acts 1) ;;
      *) echo "big_game_test.sh: \`$3\` is neither small nor large" >&2 && exit 1 ;;
    esac
    "$ROOT/gdblood" new "$game" 2>/dev/null
    python3 "$ROOT/scripts/make_big_game.py" "$game" "${size[@]}" --unit-packages 2 --methods 260 --leagues 6
    cd "$game"
    # What Blood needs depends on how many jobs it has, and on what it finds in its cache. Blood takes no cache that is
    # inside the workspace it builds.
    export BLOOD_JOBS=4 BLOOD_CACHE_DIR="$game-cache"
    mkdir -m 700 "$BLOOD_CACHE_DIR"
    measure=(python3 "$ROOT/scripts/measure_build.py")
    "${measure[@]}" "${limits[@]}" gdblood/gdblood build --debug
    printf '\n/// @method\npub fn Unit0.one_more(me: Unit0) -> i64 needs { gdblood.Godot } { me.score() + 1 }\n' >> units0/unit0.blood
    "${measure[@]}" --objects 10 gdblood/gdblood build --debug
    rm -r "$BLOOD_CACHE_DIR"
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
