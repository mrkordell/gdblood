#!/usr/bin/env bash
# Edits a game while `watch` is open and builds, tests and checks run beside it. No gdblood command may fail, because
# the code is right at every moment.
#
#   commands_at_once_test.sh FOLDER [SECONDS]
#
# FOLDER is an empty one to work in.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(cd "$1" && pwd)"
seconds="${2:-60}"
blood="${BLOOD:-blood}"
game="$work/at_once"
source="$game/at_once/click_counter.blood"

"$ROOT/gdblood" new "$game" 2>/dev/null
cd "$game"
cp "$source" "$work/original"

# Three versions of one file. Each uses a class of Godot that the others do not, and `new_class` one that none did.
edit() {
  local classes=(Timer HTTPRequest GPUParticles2D) new_classes=(AudioStreamPlayer Path3D RayCast2D GraphEdit Skeleton3D NavigationAgent2D)
  local class="${classes[$1 % 3]}"
  if (($1 % 8 == 7)); then class="${new_classes[$1 / 8 % 6]}"; fi
  {
    cat "$work/original"
    printf '\npub fn look_%s(node: gdblood.%s) -> str needs { gdblood.Godot } { node.get_name() }\n' "$(($1 % 5))" "$class"
  } > "$work/next"
  # In one step, like an editor that takes care: a file that is half written is not right code.
  mv "$work/next" "$source"
}

# repeat NAME COMMAND...: runs the command until the time is up, and keeps what failed.
repeat() {
  local name="$1" runs=0 failed=0
  shift
  while [[ ! -e "$work/stop" ]]; do
    runs=$((runs + 1))
    if ! "$@" > "$work/$name.log" 2>&1; then
      failed=$((failed + 1))
      { echo "--- $name, run $runs"; cat "$work/$name.log"; } >> "$work/$name.failures"
    fi
  done
  echo "$runs $failed" > "$work/$name.result"
}

edit 0
gdblood/gdblood generate 2>/dev/null
setsid gdblood/gdblood watch --build-only > "$work/watch.log" 2>&1 &
watcher=$!
loops=()
trap 'touch "$work/stop"; kill "$watcher" 2>/dev/null || true; wait' EXIT
repeat build gdblood/gdblood build --debug & loops+=($!)
repeat test gdblood/gdblood test & loops+=($!)
repeat generate gdblood/gdblood generate & loops+=($!)
repeat blood_check "$blood" check & loops+=($!)
repeat blood_test "$blood" test & loops+=($!)

end=$((SECONDS + seconds))
for ((i = 1; SECONDS < end; i++)); do
  edit "$i"
  sleep "0.$((RANDOM % 10))"
  # On a busy machine a build has to come to an end between edits, or it gives up: "the source keeps changing".
  if ((i % 4 == 0)); then sleep 8; fi
done
touch "$work/stop"
wait "${loops[@]}"

result=0
for name in build test generate blood_check blood_test; do
  read -r runs failed < "$work/$name.result"
  echo "$name: $failed of $runs runs failed"
  # Blood itself gives up when its source changes, and does not know a class before gdblood has seen the edit.
  if [[ "$name" != blood_* ]] && ((failed > 0)); then
    tail -n 60 "$work/$name.failures" >&2
    result=1
  fi
done
if grep -n "cannot be built\|does not exist" "$work/watch.log" >&2; then result=1; fi
((result == 0)) && echo "ok: $((i - 1)) edits with every command at once"
exit "$result"
