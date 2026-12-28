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
source="$game/at_once/main.blood"

"$ROOT/gdblood" new "$game" 2>/dev/null
cd "$game"
cp "$source" "$work/original"

# Three versions of one file. Each uses a class of Godot and an inherited method that the others do not. Every eighth edit
# has a class that none had, and another eighth a method.
edit() {
  local classes=(Timer HTTPRequest GPUParticles2D) new_classes=(AudioStreamPlayer Path3D RayCast2D GraphEdit Skeleton3D NavigationAgent2D)
  local methods=(get_groups get_window can_process)
  local new_methods=(get_tree_string_pretty is_processing_input get_process_thread_group is_physics_processing get_scene_file_path)
  local class="${classes[$1 % 3]}" method="${methods[$1 % 3]}"
  if (($1 % 8 == 7)); then class="${new_classes[$1 / 8 % 6]}"; fi
  if (($1 % 8 == 3)); then method="${new_methods[$1 / 8 % 5]}"; fi
  {
    cat "$work/original"
    printf '\npub fn look_%s(node: gdblood.%s) -> str needs { gdblood.Godot } {\n    let _ = node.%s()\n    node.get_name()\n}\n' "$(($1 % 5))" "$class" "$method"
  } > "$work/next"
  # In one step, like an editor that takes care: a file that is half written is not right code.
  mv "$work/next" "$source"
}

classes() { ls .gdblood/engine/gdblood/generated/classes | tr -d _; }

# is_expected LOG BEFORE: whether plain Blood may fail like that. It gives up when its source or its store changes, and does
# not know a class that the code names for the first time, until a gdblood command has seen the edit. BEFORE lists the
# classes that were there when it started. Those have to stay.
is_expected() {
  local errors line name
  errors="$(grep -a "rejected\|refused request\|error:" "$1" | grep -v "definition(s) refused")" || return 1
  while read -r line; do
    if [[ "$line" =~ "unbound_name: gdblood."([A-Za-z0-9]+) ]]; then
      name="${BASH_REMATCH[1]}"
      if grep -qx "${name,,}.blood" "$2"; then return 1; fi
    elif [[ ! "$line" =~ superseded|"compiler store could not be read"|"query engine is unavailable"|"K2 form unavailable" ]]; then
      return 1
    fi
  done <<<"$errors"
}

# repeat NAME COMMAND...: runs the command until the time is up, and keeps what failed.
repeat() {
  local name="$1" runs=0 failed=0
  shift
  while [[ ! -e "$work/stop" ]]; do
    runs=$((runs + 1))
    classes > "$work/$name.before"
    if ! "$@" > "$work/$name.log" 2>&1; then
      failed=$((failed + 1))
      { echo "--- $name, run $runs"; cat "$work/$name.log"; } >> "$work/$name.failures"
      if [[ "$name" == blood_* ]] && ! is_expected "$work/$name.log" "$work/$name.before"; then cat "$work/$name.log" >> "$work/$name.unexpected"; fi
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
  if [[ "$name" != blood_* ]] && ((failed > 0)); then
    tail -n 60 "$work/$name.failures" >&2
    result=1
  fi
  if [[ -e "$work/$name.unexpected" ]]; then
    echo "$name failed for another reason than the edit:" >&2
    tail -n 60 "$work/$name.unexpected" >&2
    result=1
  fi
done
if grep -n "cannot be built\|does not exist" "$work/watch.log" >&2; then result=1; fi
((result == 0)) && echo "ok: $((i - 1)) edits with every command at once"
exit "$result"
