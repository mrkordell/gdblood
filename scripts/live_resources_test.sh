#!/usr/bin/env bash
# Changes `.tres` files and then code under a running headless game, as `gdblood watch` does.
#
#   live_resources_test.sh FOLDER GODOT [TEST]...    FOLDER is where `live_reload_test.sh` has built its game
#
# The tests are `resources` and the functions below whose names start with `watch_`.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
folder="$(cd "$1" && pwd)"
godot="$(realpath "$(command -v "$2")")"
game="$folder/live-reload"
library="$game/godot/bin/liblive_reload.so"

source "$ROOT/scripts/watching.sh"

# The command itself. Whether the game goes on or starts again, it has to show what the file says.
watch_a_game() {
  make_watched_game
  start_watching resources
  wait_for "group-a StyleBoxFlat 3"
  change "$box" "= 3" "= 4" "group-a StyleBoxFlat 4"
  # `watch` says so after the game has shown it.
  wait_for "the running game took res://box.tres. What code has copied out of it stays old"
  # Half a file, which Godot would take: 1 for 12.
  printf '[gd_resource type="StyleBoxFlat" format=3]\n[resource]\ncorner_detail = 1' >"$box"
  wait_for "res://box.tres does not end with a line break"
  printf '2\n' >>"$box"
  wait_for "group-a StyleBoxFlat 12"
  if grep -aq "StyleBoxFlat 1 " "$log"; then echo "the game took half a file" >&2; exit 1; fi
  [[ "$(starts)" == 1 ]]
  printf '[gd_resource type="StyleBoxLine" format=3]\n[resource]\nthickness = 7\n' >"$box"
  wait_for "group-a StyleBoxLine"
  expect "the game starts again: the resource in res://box.tres was a StyleBoxFlat and is a StyleBoxLine now"
  stop_watching
  echo "ok: gdblood watch with resource files"
}

# The game has to run the last change, whoever built that.
watch_changed_code() {
  make_watched_game
  start_watching code
  wait_for "speed 5 "
  change "$class" "speed: i64 = 5" "speed: i64 = 6" "speed 6 "
  # Another command is first with the library, so that `watch` finds nothing to build.
  for step in 7 8; do
    kill -STOP "$watcher"
    FROM="speed: i64 = $((step - 1))" TO="speed: i64 = $step" perl -0pi -e 's/\Q$ENV{FROM}\E/$ENV{TO}/' "$class"
    gdblood/gdblood build --debug
    kill -CONT "$watcher"
    wait_for "speed $step "
  done
  expect "up to date"
  [[ "$(starts)" == 4 ]]
  [[ "$(grep -ac "to tune numbers without a restart" "$log")" == 1 ]]
  stop_watching
  echo "ok: gdblood watch with changed code"
}

# Two games of one workspace, each with its own `watch`, leave each other alone.
watch_two_games() {
  local first_log first
  make_watched_game
  "$ROOT/gdblood" new "$folder/second" 2>/dev/null
  mv ../second/second ../second/second_rules .
  mv ../second/godot second_godot
  cp "$box" second_godot/
  rm -r ../second
  cp "$ROOT/examples/live_reload/watched/main.blood" second/main.blood
  sed -i 's/^namespace watched/namespace second/; s/title-a/title-two/' second/main.blood
  sed -i 's/"watched_rules"/"watched_rules"\n        "second"\n        "second_rules"/' workspace.blood
  start_watching first watched
  wait_for "title-a"
  first_log="$log"
  first="$watcher"
  others+=("$first")
  start_watching second second
  wait_for "title-two"
  change second/main.blood title-two title-three "title-three"
  sleep 5
  [[ "$(starts)" == 2 ]] || { echo "the second game started $(starts) times and not 2" >&2; exit 1; }
  stop_watching
  log="$first_log"
  watcher="$first"
  [[ "$(starts)" == 1 ]] || { echo "the first game started $(starts) times and not 1" >&2; exit 1; }
  stop_watching
  echo "ok: gdblood watch with two games at once"
}

# Somebody saves more often than a build takes. They hear of it once, and see the last state when they pause.
watch_steady_saves() {
  make_watched_game
  start_watching saves
  wait_for "speed 5 "
  for n in $(seq 101 130); do
    sed "s/speed: i64 = [0-9]*/speed: i64 = $n/" "$class" >"$folder/saved"
    mv "$folder/saved" "$class"
    sleep 0.4
  done
  wait_for "speed 130 "
  [[ "$(grep -ac "still saving" "$log")" == 1 ]] || { echo "watch did not say once that somebody keeps saving" >&2; exit 1; }
  if grep -a "invalidated during build" "$log"; then exit 1; fi
  stop_watching
  echo "ok: gdblood watch under steady saves"
}

# Something keeps claiming that the game runs another library.
watch_endless_restarts() {
  local claimer code=0
  make_watched_game
  start_watching endless
  wait_for "speed 5 "
  while true; do echo 1 >.gdblood/live-watched-running; sleep 0.05; done &
  claimer=$!
  others+=("$claimer")
  wait_for "still runs a build that another command made, although the source has not changed"
  wait "$watcher" || code=$?
  watcher=""
  kill "$claimer"
  [[ "$code" != 0 && "$(starts)" == 6 ]] || { echo "watch ended with $code after $(starts) starts" >&2; exit 1; }
  echo "ok: gdblood watch stops an endless restart"
}

resources() {
  cp "$game/godot/bin/before.so" "$library.next"
  mv "$library.next" "$library"
  "$godot" --headless --import --path "$game/godot"
  if ! GDBLOOD_LIVE="$game/live" GDBLOOD_LIVE_LIBRARY="$library" GDBLOOD_ANSWERS="$game/live" timeout 400 \
    "$godot" --headless --path "$game/godot" --script resource_checks.gd >"$game/resources.log" 2>&1; then
    grep -a GDBLOOD_RESOURCES_ "$game/resources.log" || tail -n 40 "$game/resources.log"
    exit 1
  fi
  grep -a GDBLOOD_RESOURCES_OK "$game/resources.log"
  if grep -a "leaked at exit" "$game/resources.log"; then exit 1; fi
}

tests=("${@:3}")
if ((${#tests[@]} == 0)); then tests=(resources watch_a_game watch_changed_code watch_two_games watch_steady_saves watch_endless_restarts); fi
for test in "${tests[@]}"; do "$test"; done
