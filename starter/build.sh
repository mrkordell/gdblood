#!/usr/bin/env bash
# Builds the extension into the Godot project. Run it after every change, then start the game.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

mkdir -p godot/bin godot/.godot
# Godot can crash the first time it imports a project with an extension it has not listed yet
# (godotengine/godot#111645).
[[ -f godot/.godot/extension_list.cfg ]] || echo "res://my_game.gdextension" > godot/.godot/extension_list.cfg
library=godot/bin/libmy_game.so
blood build gdblood_entry --emit cdylib -o "$library"
for symbol in gdblood_library_init gdblood_dispatch; do
  if ! nm -D --defined-only "$library" | grep -q " T $symbol\$"; then
    echo "error: $library does not export $symbol, so Godot could not start it." >&2
    echo "gdblood builds it from the namespace gdblood_entry, which works with Blood 0.0.19; this is $(blood --version)." >&2
    rm "$library"
    exit 1
  fi
done
