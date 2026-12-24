#!/usr/bin/env bash
# Writes the field methods of the packages named, and builds the program that does it when it is
# missing or older than its source. Run it in the folder of workspace.blood, before `blood build`:
#
#   write_fields.sh [--check] <package folder>...
#
# The program is built from a copy outside the workspace. Inside it Blood would first want all of the
# game to be correct, and code that uses a new field is not until this has run.
set -euo pipefail
source="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
program="$source/.blood/gdblood_fields"

if [[ ! -x "$program" || -n "$(find "$source" -maxdepth 1 -type f -name '*.blood' -newer "$program" -print -quit)" ]]; then
  copy="$(mktemp -d)"
  trap 'rm -rf "$copy"' EXIT
  cp "$source"/*.blood "$copy"
  (cd "$copy" && "${BLOOD:-blood}" build gdblood_fields.main -o gdblood_fields.new >&2)
  mkdir -p "$source/.blood"
  # Two builds may finish at once, so the program appears in one step.
  mv "$copy/gdblood_fields.new" "$program.$$"
  # Blood may hand out a program it built earlier.
  touch "$program.$$"
  mv "$program.$$" "$program"
  rm -rf "$copy"
  trap - EXIT
fi
exec "$program" "$@"
