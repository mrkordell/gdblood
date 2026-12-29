#!/usr/bin/env bash
# Edits a game while `watch` is open and builds, tests and checks run beside it. No gdblood command may fail, because
# the code is right at every moment. Before that, four commands at once have to take turns.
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

methods=(get_groups get_window can_process)
new_methods=(get_tree_string_pretty is_processing_input get_process_thread_group is_physics_processing get_scene_file_path)

# Three versions of one file. Each uses a class of Godot and an inherited method that the others do not. Every eighth edit
# has a class that none had, and another eighth a method.
edit() {
  local classes=(Timer HTTPRequest GPUParticles2D) new_classes=(AudioStreamPlayer Path3D RayCast2D GraphEdit Skeleton3D NavigationAgent2D)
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

# What the engine has of all that the edits name: `timer.blood` for a class, `Timer.get_groups` for a method.
known() {
  ls .gdblood/engine/gdblood/generated/classes | tr -d _
  grep -hoE "^pub fn [A-Za-z0-9]+\.($(IFS='|'; echo "${methods[*]}|${new_methods[*]}"))\b" .gdblood/engine/gdblood/generated/classes/*.blood | cut -c8- || true
}

# is_expected LOG BEFORE: whether plain Blood may fail like that. It gives up when its source or its store changes, and does
# not know a class or an inherited method that the code names for the first time, until a gdblood command has seen the
# edit. BEFORE lists those that were there when it started. They have to stay.
is_expected() {
  local errors line name
  errors="$(grep -a "rejected\|refused request\|error:" "$1" | grep -v "definition(s) refused")" || return 1
  while read -r line; do
    if [[ "$line" =~ "unbound_name: gdblood."([A-Za-z0-9]+) ]]; then
      name="${BASH_REMATCH[1]}"
      if grep -qx "${name,,}.blood" "$2"; then return 1; fi
    elif [[ "$line" =~ "no method \`."([a-z0-9_]+)"\` on \`gdblood."([A-Za-z0-9]+) ]]; then
      if grep -qx "${BASH_REMATCH[2]}.${BASH_REMATCH[1]}" "$2"; then return 1; fi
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
    known > "$work/$name.before"
    if ! "$@" > "$work/$name.log" 2>&1; then
      failed=$((failed + 1))
      { echo "--- $name, run $runs"; cat "$work/$name.log"; } >> "$work/$name.failures"
      if [[ "$name" == blood_* ]] && ! is_expected "$work/$name.log" "$work/$name.before"; then cat "$work/$name.log" >> "$work/$name.unexpected"; fi
    fi
    echo "$runs" > "$work/$name.count"
  done
  echo "$runs $failed" > "$work/$name.result"
}

# Waits until a build and a test have come to an end. After too many edits in a row they give up: "the source keeps changing".
pause() {
  local name
  local -A before
  for name in build test; do before[$name]="$(cat "$work/$name.count" 2>/dev/null || true)"; done
  for name in build test; do
    for _ in $(seq 600); do
      if [[ "$(cat "$work/$name.count" 2>/dev/null || true)" != "${before[$name]}" ]]; then break; fi
      sleep 0.1
    done
  done
}

edit 0
gdblood/gdblood generate 2>/dev/null
# Otherwise `known` cannot read the generated files any more, and `is_expected` would forgive everything.
known | grep -x "Timer.get_groups" >/dev/null || { echo "the engine has no Timer.get_groups, or in another form" >&2; exit 1; }

# Four at once take turns, and whoever waits says for whom. This Blood takes three seconds longer for each build.
printf '#!/bin/sh\ncase " $* " in *" cdylib "*) sleep 3 ;; esac\nexec "%s" "$@"\n' "$(realpath -s "$(command -v "$blood")")" > "$work/slow_blood"
chmod +x "$work/slow_blood"
fail() { echo "$1" >&2; tail -n 30 "$work"/turn* >&2; exit 1; }
wait_for_holder() {
  for _ in $(seq 100); do
    if grep -q "gdblood build" .gdblood/turn-holder 2>/dev/null && pgrep -P "$1" >/dev/null; then return; fi
    sleep 0.1
  done
  fail "a build did not say that it is at work"
}
turns=()
rm -rf godot/bin
for command in "build" "check --quick" "test" "build"; do
  # shellcheck disable=SC2086 # Words of a command.
  BLOOD="$work/slow_blood" gdblood/gdblood $command > "$work/turn${#turns[@]}.log" 2>&1 & turns+=($!)
done
for turn in "${turns[@]}"; do wait "$turn" || fail "one of four commands at once failed"; done
grep -qE 'waiting for `gdblood (build|check --quick|test)` \(process [0-9]+, for [0-9]+ seconds\)' "$work"/turn*.log || fail "nobody said for whom it waits"
# Killed in the middle of a build, a command leaves no lock.
rm -rf godot/bin
rm -f .gdblood/turn-holder
BLOOD="$work/slow_blood" gdblood/gdblood build > "$work/turn_killed.log" 2>&1 & killed=$!
wait_for_holder "$killed"
if GDBLOOD_WAIT=1 gdblood/gdblood generate > "$work/turn_refused.log" 2>&1; then fail "two commands were at work in one folder"; fi
grep -q "gave up after 1 seconds, because .gdblood build. (process $killed, .*git worktree add" "$work/turn_refused.log" || fail "a command that gave up did not name the way out"
if GDBLOOD_WAIT=1 gdblood/gdblood check --quick --json > "$work/turn_refused.json" 2>/dev/null; then fail "check did not wait for the build"; fi
grep -q '"waits":\[{"what":"another command' "$work/turn_refused.json" || fail "a check that gave up does not say in JSON whom it waited for"
kill -9 "$killed"
wait "$killed" 2>/dev/null || true
GDBLOOD_WAIT=1 gdblood/gdblood build 2>&1 | tee "$work/turn_after.log"
grep -q "built godot/bin" "$work/turn_after.log" || fail "a killed build left a lock"
! ls .gdblood | grep "^step-" || fail "what a killed build left is still there"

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
  if ((i % 4 == 0)); then pause; fi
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
