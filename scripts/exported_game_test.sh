#!/usr/bin/env bash
# Exports a new game with Godot's own template and starts it, as a player does.
#
#   scripts/exported_game_test.sh FOLDER GODOT TEMPLATE    TEMPLATE is `linux_release.x86_64` of the same Godot
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
folder="$(cd "$1" && pwd)"
godot="$(realpath "$(command -v "$2")")"
template="$(realpath "$3")"
game="$folder/space-race"
"$ROOT/gdblood" new "$game"
cd "$game"
# The click takes a signal, a handler, the state and a call into the engine.
sed -i -e 's/^    me.node().add_child(button)$/&\n    let _ = button.as_object().emit_signal("pressed", [])/' \
  -e 's/^    me.button().set_text(.*/&\n    gdblood.print([.String(me.button().get_text())])/' space_race/main.blood
gdblood/gdblood build
"$godot" --headless --import --path godot
printf '[preset.0]\nname="Linux"\nplatform="Linux"\nexport_filter="all_resources"\ninclude_filter=""\nexclude_filter=""\n[preset.0.options]\nbinary_format/architecture="x86_64"\nbinary_format/embed_pck=false\ncustom_template/release="%s"\n' \
  "$template" >godot/export_presets.cfg
mkdir "$folder/player"
"$godot" --headless --path godot --export-release Linux "$folder/player/game"
# A player has none of the author's files.
mv "$game" "$folder/away"
cd "$folder/player"
ls -l
timeout 60 ./game --headless --quit-after 10 2>&1 | tee "$folder/log"
grep -q "^Clicked" "$folder/log"
if grep -q ERROR "$folder/log"; then exit 1; fi
echo "ok: the exported game runs"
