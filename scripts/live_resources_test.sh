#!/usr/bin/env bash
# Changes `.tres` files under a running headless game, as `gdblood watch` does.
#
#   live_resources_test.sh FOLDER GODOT    FOLDER is where `live_reload_test.sh` has built its game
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
  expect "the running game took res://box.tres. What code has copied out of it stays old"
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
watch_a_game
