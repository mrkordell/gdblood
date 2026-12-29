#!/usr/bin/env bash
# Checks what a stack overflow leaves in the player's log. Takes an empty folder and Godot, after `gdblood build
# callback_checks`. The editor's program stands in for an exported game, without its crash handler, which those lack.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export XDG_DATA_HOME="$1"
godot="$2"
log="$XDG_DATA_HOME/godot/app_userdata/$(sed -n 's/^config\/name="\(.*\)"$/\1/p' "$ROOT/examples/callback_checks/godot_project/project.godot")/logs/godot.log"

fail() {
  echo "scripts/crash_log_test.sh:${BASH_LINENO[-2]}: $1" >&2
  cat "$log" >&2
  exit 1
}

# overflow WHERE OPTIONS...: runs into the signal, and must end by it.
overflow() {
  local code=0
  (ulimit -c 0; timeout 120 "$godot" --headless --path "$ROOT/examples/callback_checks/godot_project" --script overflow.gd "${@:2}" -- "$1") >"$1.out" 2>&1 || code=$?
  [[ "$code" == $((128 + 11)) || "$code" == $((128 + 6)) ]] || fail "$1: the game ended with $code"
}

line_of() { grep -n "// $1\$" "$ROOT/examples/callback_checks/mishaps.blood" | cut -d: -f1; }

cd "$1"
for where in main thread; do
  overflow "$where" --disable-crash-handler
  # .NET ends the game itself when its main thread overflows, by an abort or a crash of its own.
  if [[ "$where" == main && "$("$godot" --version)" == *.mono.* ]]; then
    grep -q "^ERROR: The game crashed with signal .*, while code of .Mishaps. was running. In a C# game this is often a stack overflow$" "$log" || fail "$where: no report"
    continue
  fi
  [[ "$(grep -c "^ERROR: Stack overflow" "$log")" == 1 ]] || fail "$where: expected one report"
  grep -qF "fall (callback_checks/mishaps.blood:$(line_of fall))" "$log" || fail "$where: the function is missing"
  grep -qF "Mishaps.make (callback_checks/mishaps.blood:$(line_of endless))" "$log" || fail "$where: its caller is missing"
done
overflow abort --disable-crash-handler
grep -q "^ERROR: The game crashed with signal 6, which is an abort" "$log" || fail "abort: the log does not say so"
# Whoever handles crashes already keeps doing so, alone.
overflow main
if grep -q "^ERROR: Stack overflow" "$log" main.out; then fail "wrote a report beside Godot's crash handler"; fi
echo "ok: the log of a crash"
