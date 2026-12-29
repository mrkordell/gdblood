#!/usr/bin/env bash
# Asks each Godot which of its classes make up properties of their own, and which names they take but do not list, and
# writes that down for `gdblood_codegen`. Takes some minutes, because it tries every word in Godot's program.
#
# With `--check` it only compares, and tries the names that it knows: the words in one version of Godot stay the same.
#
#   scripts/made_up_properties.sh [--check] /path/to/godot-4.7 [/path/to/godot-4.8]
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
list="$ROOT/pkg/gdblood_codegen/made_up_properties.tsv"
is_check=0
if [[ "${1:-}" == --check ]]; then
  is_check=1
  shift
fi
if (($# == 0)); then
  echo "usage: scripts/made_up_properties.sh [--check] GODOT..." >&2
  exit 2
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/project" "$work/cache"
echo 'config_version=5' >"$work/project/project.godot"
cp "$ROOT/scripts/made_up_properties.gd" "$work/project/"
for godot in "$@"; do
  version="$("$godot" --version | cut -d. -f1,2)"
  if ((is_check)); then
    grep "^$version"$'\t' "$list" | awk -F'\t' '$3 == "takes" { print $4 }' | tr ' ' '\n' | LC_ALL=C sort -u >"$work/words"
  else
    # If GODOT is a script that starts the program, GODOT_PROGRAM names the program.
    python3 "$ROOT/scripts/words_in_program.py" "${GODOT_PROGRAM:-$godot}" >"$work/words"
  fi
  # Godot reports errors about some of the values that it is given here.
  XDG_CACHE_HOME="$work/cache" MADE_UP_WORDS="$work/words" timeout 1800 "$godot" --headless --path "$work/project" --script made_up_properties.gd >"$work/out" 2>"$work/errors" || {
    cat "$work/out" "$work/errors" >&2
    exit 1
  }
  if ! grep -q '^ASKED' "$work/out"; then
    echo "made_up_properties: Godot $version did not get to its last class: $(tail -n 3 "$work/out")" >&2
    exit 1
  fi
  sed -n -e "s/^MADE_UP/$version/p" -e "s/^TAKES\t\([^\t]*\)/$version\t\1\ttakes/p" "$work/out" | sed 's/\t$//' | LC_ALL=C sort >"$work/found"
  grep "^$version"$'\t' "$list" >"$work/known" || true
  if ((is_check)); then
    if ! diff "$work/known" "$work/found"; then
      echo "made_up_properties: ${list#"$ROOT"/} is not what Godot $version says. Run scripts/made_up_properties.sh with every supported Godot" >&2
      exit 1
    fi
  else
    {
      echo "# Written by scripts/made_up_properties.sh: a version of Godot, a class that makes up properties, whether each has a slash in its name, and the plain names that scenes save. Or takes, and the names that the class takes and lists nowhere."
      { grep -v "^#\|^$version"$'\t' "$list" || true; cat "$work/found"; } | LC_ALL=C sort
    } >"$work/new"
    cp "$work/new" "$list"
  fi
  echo "ok: made-up properties of Godot $version ($(wc -l <"$work/found") classes)"
done
