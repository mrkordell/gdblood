#!/usr/bin/env bash
# Asks each Godot which of its classes make up properties of their own, and writes that down for `gdblood_codegen`. With
# `--check` it only compares.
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
  # Godot reports errors about some of the values that it is given here.
  XDG_CACHE_HOME="$work/cache" timeout 300 "$godot" --headless --path "$work/project" --script made_up_properties.gd >"$work/out" 2>"$work/errors" || {
    cat "$work/out" "$work/errors" >&2
    exit 1
  }
  if ! grep -q '^ASKED' "$work/out"; then
    echo "made_up_properties: Godot $version did not get to its last class: $(tail -n 3 "$work/out")" >&2
    exit 1
  fi
  sed -n "s/^MADE_UP/$version/p" "$work/out" | LC_ALL=C sort >"$work/found"
  grep "^$version"$'\t' "$list" >"$work/known" || true
  if ((is_check)); then
    if ! diff "$work/known" "$work/found"; then
      echo "made_up_properties: ${list#"$ROOT"/} is not what Godot $version says. Run scripts/made_up_properties.sh with every supported Godot" >&2
      exit 1
    fi
  else
    {
      echo "# Written by scripts/made_up_properties.sh: a version of Godot, a class that makes up properties, whether each has a slash in its name, and the plain names that scenes save."
      { grep -v "^#\|^$version"$'\t' "$list" || true; cat "$work/found"; } | LC_ALL=C sort
    } >"$work/new"
    cp "$work/new" "$list"
  fi
  echo "ok: made-up properties of Godot $version ($(wc -l <"$work/found") classes)"
done
