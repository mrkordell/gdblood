#!/usr/bin/env bash
# Runs a game that `gdblood new` has just made: as it is, beside a C# class of the same name, and with a mistake.
#
#   scripts/new_game_test.sh FOLDER GODOT    makes its game in FOLDER, unless one is there
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
folder="$(cd "$1" && pwd)"
godot="$(realpath "$(command -v "$2")")"
export GODOT="$godot"
game="$folder/space-race"
[[ -e "$game" ]] || "$ROOT/gdblood" new "$game"
cd "$game"
is_first=1
if [[ -e .gdblood/debug ]]; then is_first=0; fi
gdblood/gdblood build 2>&1 | tee "$folder/log"
if ((is_first)); then grep -q 'the first build in a folder' "$folder/log"; fi
gdblood/gdblood run -- --headless --quit-after 10 2>&1 |
  tee "$folder/log"
if grep -q ERROR "$folder/log"; then exit 1; fi
grep -qx 'gdblood: debug build' "$folder/log"
if grep -q 'names it for' "$folder/log"; then exit 1; fi
# A release library over the debug one, as a script that measures may copy it. Its name says nothing about it.
gdblood/gdblood build --to "$folder/fast.so"
library=godot/bin/libspace_race.debug.so
mv "$library" "$folder/kept.so"
cp "$folder/fast.so" "$library"
"$godot" --headless --path godot --quit-after 10 2>&1 | tee "$folder/log"
grep -qxF 'gdblood: libspace_race.debug.so is a release build, but space_race.gdextension names it for debug' "$folder/log"
mv "$folder/kept.so" "$library"
# There on purpose.
gdblood/gdblood run --release -- --headless --quit-after 10 2>&1 | tee "$folder/log"
grep -qx 'gdblood: release build' "$folder/log"
if grep -q 'names it for' "$folder/log"; then exit 1; fi
# What an import writes about a script, which Godot itself says nothing of when it is C#.
scripts="godot/.godot/global_script_class_cache.cfg"
mkdir -p godot/.godot
printf 'list=[{\n"base": &"Node",\n"class": &"Main",\n"icon": "",\n"is_abstract": false,\n"is_tool": false,\n"language": &"C#",\n"path": "res://Twin.cs"\n}]\n' >"$scripts"
gdblood/gdblood run -- --headless --quit-after 10 2>&1 |
  tee "$folder/log"
grep -qF 'WARNING: res://Twin.cs has a global class `Main`, and so has the Blood code.' "$folder/log"
rm "$scripts"
# A mistake is reported with its line.
sed -i 's/^    me.button().on_pressed(.*$/&\n    gdblood.Label.none().set_text("nobody") \/\/ mistake/' space_race/main.blood
line="$(grep -n '// mistake$' space_race/main.blood | cut -d: -f1 | head -n 1)"
gdblood/gdblood run -- --headless --quit-after 10 2>&1 |
  tee "$folder/log"
grep -qF "(space_race/main.blood:$line)" "$folder/log"
if grep -q 'the first build in a folder' "$folder/log"; then exit 1; fi
sed -i '/\/\/ mistake$/d' space_race/main.blood
echo "ok: a new game"
