#!/usr/bin/env bash
# Opens a new game in Godot's editor and presses Play, with code that was never built, changed or has a mistake.
#
#   scripts/play_test.sh FOLDER GODOT        makes its game in FOLDER, unless one is there
#   scripts/play_test.sh FOLDER --prepare    only makes the game, for windows_native/ and macos_native/
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
folder="$(cd "$1" && pwd)"
if [[ "$2" != --prepare ]]; then godot="$(realpath "$(command -v "$2")")"; fi
fail() { echo "error: $1" >&2; cat "$folder/log" >&2; exit 1; }
game="$folder/space-race"
[[ -e "$game" ]] || "$ROOT/gdblood" new "$game"
cd "$game"
mkdir -p godot/addons/play_test
cp "$ROOT/scripts/play_test_plugin.gd" godot/addons/play_test/plugin.gd
printf '[plugin]\nname="play_test"\ndescription=""\nauthor=""\nversion="1"\nscript="plugin.gd"\n' >godot/addons/play_test/plugin.cfg
sed -i 's|^enabled=.*|enabled=PackedStringArray("res://addons/gdblood/plugin.cfg", "res://addons/play_test/plugin.cfg")|' godot/project.godot
printf '\n[editor]\n\nrun/main_run_args="--headless --quit-after 5"\n\n[autoload]\n\nHelper="*res://helper.gd"\n' >>godot/project.godot
printf 'extends Node\nfunc first(hero: Hero) -> Item:\n\treturn hero.bag[0]\nfunc _ready() -> void:\n\tprint("helper has ", Item.new().get_class())\n' >godot/helper.gd
cat >>space_race/main.blood <<'END'

@derive(gdblood.Class)
pub struct Item.State {
    pub node: gdblood.Resource
    @gdblood.Class(export) pub title: str = ""
}

@derive(gdblood.Class)
pub struct Hero.State {
    pub node: gdblood.Node2D
    @gdblood.Class(export) pub weapon: Item = Item.none()
    @gdblood.Class(export) pub bag: Vec<Item> = []
    @gdblood.Class(export) pub by_name: Map<str, Item> = Map.new()
    @gdblood.Class(export) pub friends: Vec<Hero> = []
}
END
cat >godot/heroes.tscn <<'END'
[gd_scene format=3 uid="uid://c6nq3x8a1b2c3"]

[sub_resource type="Item" id="Item_a"]
title = "Sword"

[node name="World" type="Node2D" unique_id=1]

[node name="Hero" type="Hero" parent="." unique_id=2 node_paths=PackedStringArray("friends")]
weapon = SubResource("Item_a")
bag = Array[Item]([SubResource("Item_a")])
by_name = {
"a": SubResource("Item_a")
}
friends = [NodePath("../Friend")]

[node name="Friend" type="Hero" parent="." unique_id=3]

[connection signal="visibility_changed" from="Hero" to="Friend" method="show"]
END
sed -i 's/^    me.button().on_pressed(.*$/&\n    gdblood.print([.String("version-1")])/' space_race/main.blood
cp godot/heroes.tscn "$folder/heroes.tscn"
if [[ "$2" == --prepare ]]; then exit; fi
edit() { PLAY_TEST="$1" "$godot" --headless --path godot --editor >"$folder/log" 2>&1 || fail "the editor failed"; }
expect() { [[ "$(grep -o "$1" "$folder/log" | wc -l)" == "$2" ]] || fail "not $2 times: $1"; }
keeps_scene() { diff "$folder/heroes.tscn" godot/heroes.tscn || fail "$1"; }
forget() { rm -rf godot/.godot godot/bin; }

echo "The first time, the code has a mistake"
forget
sed -i 's/"version-1"/7/' space_race/main.blood
edit "save res://heroes.tscn
play
change String(7) String(\"version-1\")
play
save res://heroes.tscn"
expect "PLAY_TEST saved MissingNode" 2
expect "PLAY_TEST plays: false" 1
expect "PLAY_TEST plays: true" 1
expect "gdblood: space_race/main.blood:[0-9]*:[0-9]*: " 2
expect "^version-1" 1
keeps_scene "an editor without the library dropped values from a scene"

echo "A fresh clone"
forget
edit "save res://heroes.tscn
play
change version-1 version-2
play
play"
expect "PLAY_TEST saved Hero" 1
expect "PLAY_TEST plays: true" 3
expect "^version-1" 1
expect "^version-2" 2
expect "^helper has Item" 3
expect "gdblood: built " 2
keeps_scene "the first save changed a scene"
echo "ok: Play in the editor"
