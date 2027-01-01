#!/usr/bin/env bash
# Exports a new game with gdblood's plugin, in the ways that once shipped an old library, dropped a value or deleted a file.
#
#   scripts/export_test.sh FOLDER GODOT    makes its game in FOLDER, unless one is there
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
folder="$(cd "$1" && pwd)"
godot="$(realpath "$(command -v "$2")")"
export GODOT="$godot"
game="$folder/space-race"
[[ -e "$game" ]] || "$ROOT/gdblood" new "$game"
cd "$game"
gdblood/gdblood build
# Shows below which source a library was made from.
sed -i 's/^    me.button().on_pressed(.*$/&\n    gdblood.Label.none().set_text("nobody") \/\/ mistake/' space_race/main.blood
mkdir -p "$folder/exported" godot/addons/other_build
# Any program can stand in for Godot's template, which copying does not run.
printf '[preset.0]\nname="Linux"\nplatform="Linux"\nexport_filter="all_resources"\ninclude_filter=""\nexclude_filter=""\n[preset.0.options]\nbinary_format/architecture="%s"\ncustom_template/release="%s"\n' \
  "$(uname -m | sed s/aarch64/arm64/)" "$(realpath "$(type -P true)")" >godot/export_presets.cfg
# One library for everything, which another command replaces with a debug build in the middle of the export.
cp godot/space_race.gdextension godot/project.godot "$folder/"
sed -i -e '/^linux\.release/d' -e 's/^linux\.debug\./linux./' godot/space_race.gdextension
sed -i 's|^enabled=.*|enabled=PackedStringArray("res://addons/gdblood/plugin.cfg", "res://addons/other_build/plugin.cfg")|' godot/project.godot
cp "$ROOT/scripts/other_build_test_plugin.gd" godot/addons/other_build/plugin.gd
printf '[plugin]\nname="other_build"\ndescription=""\nauthor=""\nversion="1"\nscript="plugin.gd"\n' >godot/addons/other_build/plugin.cfg
gdblood/gdblood build --debug
exported="$folder/exported/libspace_race.debug.so"
"$godot" --headless --path godot --export-release Linux "$folder/exported/game" 2>&1 | tee "$folder/log"
if grep -q ERROR "$folder/log"; then exit 1; fi
grep -q OTHER_BUILD "$folder/log" && grep -q nobody "$exported"
if readelf -S --wide "$exported" | grep -q '\.debug_line'; then exit 1; fi
readelf -S --wide godot/bin/libspace_race.debug.so | grep -q '\.debug_line'
[[ -z "$(ls .gdblood/export)" ]]
# A wrong library makes Godot fail, and does not keep the name a game would load.
for wrong in "$exported" "$folder/exported/game.zip"; do
  program="${wrong/%libspace_race.debug.so/game}"
  # What other_build left there is not a build of ours.
  rm godot/bin/libspace_race.debug.so*
  gdblood/gdblood build --debug
  if OTHER_BUILD_LATE=1 "$godot" --headless --path godot --export-release Linux "$program" >"$folder/log" 2>&1; then
    exit 1
  fi
  grep -q "ERROR: gdblood: $wrong " "$folder/log"
  [[ ! -e "$wrong" && -e "$wrong.wrong" ]]
done
rm godot/bin/libspace_race.debug.so*
gdblood/gdblood build --debug
"$godot" --headless --path godot --export-release Linux "$folder/exported/game.zip"
cp "$folder/space_race.gdextension" "$folder/project.godot" godot/
rm -r godot/addons/other_build "$folder/exported" godot/bin/libspace_race.debug.so*
gdblood/gdblood build
export_pack() { "$godot" --headless --path godot --export-pack Linux "$folder/game.pck" 2>&1 | tee "$folder/log"; }
export_pack
if grep -q ERROR "$folder/log"; then exit 1; fi
# Editor-only plugin files under addons/gdblood/ must never be packaged into exported packs.
python3 - "$folder/game.pck" <<'PY'
import struct, sys

data = open(sys.argv[1], "rb").read()
assert data[:4] == b"GDPC", f"unexpected PCK magic: {data[:4]!r}"
version, major, minor, patch, flags, files_base = struct.unpack_from("<5IQ", data, 4)
pos = 4 + 5 * 4 + 8
if version >= 3:
    (dir_offset,) = struct.unpack_from("<Q", data, pos)
    pos = dir_offset
else:
    pos += 16 * 4
(count,) = struct.unpack_from("<I", data, pos)
pos += 4
entries = []
for _ in range(count):
    (plen,) = struct.unpack_from("<I", data, pos)
    pos += 4
    path = data[pos : pos + plen].rstrip(b"\x00").decode("utf-8")
    pos += plen + 8 + 8 + 16 + 4
    entries.append(path)
assert any(p.endswith("space_race.gdextension") for p in entries), f"missing expected extension in PCK: {entries}"
leaked = [
    p for p in entries
    if "addons/gdblood/" in p and not ("addons/gdblood/bin/" in p or p.endswith(".gdextension") or p.endswith(".gdextension.uid"))
]
if leaked:
    sys.exit(f"ERROR: exported pack unexpectedly contains editor-only plugin files: {leaked}")
PY
# An export deletes what one that crashed has left, and nothing else.
mkdir -p "$folder/mine/2024" .gdblood/export/{notes,2024,999999999}
touch "$folder/mine/2024/file" .gdblood/export/{notes,2024,999999999}/file
printf 'Written by gdblood.\nfile file\n' | tee "$folder/mine/2024/.made-by-gdblood" >.gdblood/export/999999999/.made-by-gdblood
ln -s "$folder/mine/2024" .gdblood/export/999999998
export_pack
if grep -q ERROR "$folder/log"; then exit 1; fi
[[ -e .gdblood/export/notes/file && -e .gdblood/export/2024/file && ! -e .gdblood/export/999999999 ]]
rm -r .gdblood/export
ln -s "$folder/mine" .gdblood/export
if export_pack; then exit 1; fi
grep -q 'ERROR: gdblood: There is a link in the path' "$folder/log"
rm .gdblood/export
# Of what Godot converted only its own files go, and nothing behind a link.
mkdir godot/.godot/exported/77
touch godot/.godot/exported/77/file
# As a full disk leaves it.
truncate -s 0 .gdblood/converted-*
export_pack
if grep -q ERROR "$folder/log"; then exit 1; fi
[[ -e godot/.godot/exported/77/file ]]
rm -r godot/.godot/exported/77 .gdblood/converted-*
mv godot/.godot "$folder/linked"
ln -s "$folder/linked" godot/.godot
find -L godot/.godot/exported -type f | sort >"$folder/before"
if export_pack; then exit 1; fi
grep -q 'ERROR: gdblood: Godot has scenes in .* link' "$folder/log"
find -L godot/.godot/exported -type f | sort | comm -23 "$folder/before" - >"$folder/gone"
[[ -s "$folder/before" && ! -s "$folder/gone" && -e "$folder/mine/2024/file" ]]
rm godot/.godot
mv "$folder/linked" godot/.godot
# Godot passes what the plugin runs through a shell.
odd="$folder/a\$HOME \"b\" \`c\`"$'\n'd
cp -r . "$odd"
(cd "$odd" && export_pack)
if grep -q ERROR "$folder/log"; then exit 1; fi
rm -r "$odd"
# An export that fails before it has a folder of its own deletes nothing.
sed -i '/^linux\.release/d' godot/space_race.gdextension
files="$(ls godot)"
if export_pack; then exit 1; fi
grep -q 'ERROR: gdblood: .* names no library for this platform' "$folder/log"
[[ "$(ls godot)" == "$files" ]]
cp "$folder/space_race.gdextension" godot/
sed -i '/\/\/ mistake$/d' space_race/main.blood
# Godot drops the value of a field that the editor's library lacks, and keeps the scene it converted that way.
cp godot/main.tscn space_race/main.blood "$folder/"
sed -i '0,/type="Main"/{/type="Main"/a test_speed = 55
}' godot/main.tscn
gdblood/gdblood build
export_pack
if grep -q test_speed "$folder/game.pck"; then exit 1; fi
sed -i 's/^    pub clicks: i64 = 0$/&\n    @gdblood.Class(export) pub test_speed: i64 = 1/' space_race/main.blood
if export_pack; then exit 1; fi
grep -q 'ERROR: gdblood: .*Run `gdblood build` or open the project again' "$folder/log"
gdblood/gdblood build
export_pack
grep -q test_speed "$folder/game.pck"
# Without the plugin an export would ship the library of the last one, if the build had left it there.
mkdir "$folder/exported"
"$godot" --headless --path godot --export-release Linux "$folder/exported/game"
[[ -e godot/bin/libspace_race.so ]]
cp "$folder/main.blood" space_race/
cp "$folder/main.tscn" godot/
gdblood/gdblood build
[[ ! -e godot/bin/libspace_race.so && ! -e godot/bin/libspace_race.so.made-from ]]
cp godot/project.godot "$folder/"
sed -i '/^enabled=/d' godot/project.godot
if "$godot" --headless --path godot --export-release Linux "$folder/exported/game"; then exit 1; fi
cp "$folder/project.godot" godot/
rm -r "$folder/exported"
echo "ok: exports"
