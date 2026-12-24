#!/usr/bin/env bash
# Builds the extension into the Godot project. Run it after every change, then start the game.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

mkdir -p godot/bin godot/.godot
# Godot can crash the first time it imports a project with an extension it has not listed yet
# (godotengine/godot#111645).
[[ -f godot/.godot/extension_list.cfg ]] || echo "res://my_game.gdextension" > godot/.godot/extension_list.cfg
gdblood/pkg/gdblood_fields/write_fields.sh my_game
blood build my_game --emit cdylib -o godot/bin/libmy_game.so
