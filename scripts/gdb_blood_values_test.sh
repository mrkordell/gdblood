#!/usr/bin/env bash
# Checks what gdb shows of Blood values, in a debug build of examples/callback_checks:
#   scripts/gdb_blood_values_test.sh GODOT [GDB]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
godot="$(realpath "$(command -v "$1")")"  # Or a script that starts it, which gdb gets past through `env`.
gdb="${2:-gdb}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
line="$(grep -n '// look$' "$ROOT/examples/callback_checks/mishaps.blood" | cut -d: -f1)"

cat >"$work/look.gd" <<'GDSCRIPT'
extends SceneTree

func _init() -> void:
	var mishaps: Object = ClassDB.instantiate("Mishaps")
	mishaps.look(7)
	mishaps.free()
	quit()
GDSCRIPT
cat >"$work/commands" <<COMMANDS
set breakpoint pending on
set debuginfod enabled off
source $ROOT/scripts/gdb_blood_values.py
break mishaps.blood:$line
run
info locals
info args
kill
COMMANDS
timeout 120 "$gdb" -batch -x "$work/commands" --args env "$godot" --headless \
  --path "$ROOT/examples/callback_checks/godot_project" --script "$work/look.gd" >"$work/shown" 2>&1 || true

expect() {
  if ! grep -qE "$1" "$work/shown"; then
    cat "$work/shown"
    echo "error: gdb does not show $1" >&2
    exit 1
  fi
}
expect '^empty = ""$'
expect '^short = "short 7"$'
expect '^long = "a text that does not fit into its own 7 words"$'
expect '^names = 2 items = \{"Ada", "Bo"\}$'
expect '^nobody = no Mishaps$'
expect '^me = Mishaps #[0-9]+ = \{node = .*, names = 2 items = \{"Ada", "Bo"\}, small = 2147483647, '
echo "ok: Blood values in gdb"
