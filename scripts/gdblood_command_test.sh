#!/usr/bin/env bash
# Makes a game outside the repository with the `gdblood` command and checks what its commands do,
# with a stand-in for Godot. Takes an empty folder to work in.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(cd "$1" && pwd)"
game="$work/space-race"
library="$game/godot/bin/libspace_race.so"
debug_library="$game/godot/bin/libspace_race.debug.so"
source="$game/space_race/click_counter.blood"
rules="$game/space_race_rules/clicks.blood"
watcher=""
trap '[[ -z "$watcher" ]] || kill "$watcher" 2>/dev/null || true' EXIT

fail() {
  echo "gdblood command: $1" >&2
  [[ ! -f "$work/log" ]] || cat "$work/log" >&2
  exit 1
}

# wait_until MESSAGE COMMAND...
wait_until() {
  local message="$1"
  shift
  for _ in $(seq 600); do
    if "$@"; then return; fi
    sleep 0.1
  done
  fail "$message"
}

# expect_refusal MESSAGE [GAME]
expect_refusal() {
  if gdblood/gdblood build "${@:2}" >"$work/log" 2>&1; then fail "built in spite of: $1"; fi
  grep -qF -- "$1" "$work/log" || fail "did not say: $1"
}

"$ROOT/gdblood" new "$game"
cd "$game"
if "$ROOT/gdblood" new "$game" 2>/dev/null; then fail "\`new\` wrote into a folder that is not empty"; fi
gdblood/gdblood build
gdblood/gdblood test
is_debug() { readelf -S --wide "$1" | grep -q '\.debug_line'; }
is_debug "$debug_library" || fail "the editor's library is not a debug build"
if is_debug "$library"; then fail "the library of exported games is a debug build"; fi
grep -q '<brief_description>A button that counts its clicks.</brief_description>' "$debug_library.xml" ||
  fail "the comments are not beside the library for the editor's help"
[[ -x gdblood/scripts/steam_linux_clang.sh ]] || fail "\`new\` did not copy the script for Steam builds"
[[ -f gdblood/scripts/gdb_blood_values.py ]] || fail "\`new\` did not copy the script for gdb"
good="$(cat "$source")"
good_rules="$(cat "$rules")"

echo "\`test\` finds a mistake in a function that nothing uses, and a file with a class needs a namespace"
printf '\npub fn unused() -> i64 { "text" }\n' >> "$source"
if gdblood/gdblood test >"$work/log" 2>&1; then fail "\`test\` passed in spite of a mistake"; fi
grep -q "click_counter.blood:$(wc -l < "$source")" "$work/log" || fail "\`test\` did not name the line"
printf '%s\n' "$good" > "$source"
printf '@derive(gdblood.Class)\npub struct Door { pub node: gdblood.Node }\n' > space_race/door.blood
expect_refusal "space_race/door.blood:1: error: the file needs a namespace. Make its first line \`namespace space_race\`."
rm space_race/door.blood

echo "A build has the engine classes the source names, and takes up another by itself"
used=.gdblood/workspace/gdblood/pkg/gdblood/generated/classes
[[ -e "$used/button.blood" && ! -e "$used/audio_stream_player2d.blood" ]] || fail "wrong classes: $(ls "$used")"
printf '\npub fn play(player: gdblood.AudioStreamPlayer2D) needs { gdblood.Godot } {\n    player.set_max_distance(gdblood.AUDIO_SERVER_SPEAKER_MODE_STEREO.to_f64())\n    player.play()\n}\n' >> "$source"
gdblood/gdblood test
printf '%s\n' "$good" > "$source"

echo "Another copy of the game takes over what Blood knows, and gets answers about its own code"
mkdir "$work/other"
cp -r godot gdblood space_race space_race_rules workspace.blood "$work/other/"
other_rules="$work/other/space_race_rules/clicks.blood"
gdblood/gdblood warm "$work/other" >"$work/log" 2>&1 && fail "took over a store that is not there"
(
  cd "$work/other"
  sed -i 's/{ "Clicked once" }/{ false }/' "$other_rules"
  gdblood/gdblood warm "$game" 2>&1 | tee "$work/log"
  grep -q "took over what Blood knew" "$work/log" || fail "did not take over the store"
  if gdblood/gdblood test >"$work/log" 2>&1; then fail "\`test\` answered for the code of another copy"; fi
  grep -q "space_race_rules/clicks.blood:5" "$work/log" || fail "\`test\` did not name the line"
  printf '%s\n' "$good_rules" > "$other_rules"
  store="$work/store"
  (cd "$game/.gdblood/workspace" && "${BLOOD:-blood}" --db "$store" check space_race_rules)
  if BLOOD_DB="$store" gdblood/gdblood build >"$work/log" 2>&1; then fail "built with the store of another copy"; fi
  grep -q "names a store that belongs to $game" "$work/log" || fail "did not say whose store it is"
  if gdblood/gdblood test -- --db "$store" >"$work/log" 2>&1; then fail "tested with the store of another copy"; fi
)
rm -r "$work/other"

echo "Without the \`ffi\` lines a build is refused, and says which to add"
before="$(sha256sum "$library")"
manifest="$(cat space_race/package.blood)"
sed -i '/ffi: Ffi {/,/^    }/d' space_race/package.blood
expect_refusal "space_race/package.blood has to allow the symbols Godot looks for. Add these lines"
[[ "$(sha256sum "$library")" == "$before" ]] || fail "a refused build replaced the library"
sed -i '$d' space_race/package.blood
{ grep '^    ffi: Ffi {' -A2 "$work/log"; echo "}"; } >> space_race/package.blood
gdblood/gdblood build
[[ "$(cat space_race/package.blood)" == "$manifest" ]] || fail "the lines to add are not those \`new\` writes"

echo "CRLF line endings change neither the generated files nor the library"
list="$(cat space_race/gdblood_generated/*)"
sed -i 's/$/\r/' "$source"
gdblood/gdblood build
[[ "$(cat space_race/gdblood_generated/*)" == "$list" ]] || fail "CRLF changed the generated files"
printf '%s\n' "$good" > "$source"

echo "Two games in one workspace leave each other alone"
cp -r space_race tank_race
cp -r space_race_rules tank_race_rules
rm -r tank_race/gdblood_generated
mkdir tank_project
cp godot/project.godot tank_project/
sed 's/space_race/tank_race/g' godot/space_race.gdextension > tank_project/tank_race.gdextension
sed -i 's/space_race/tank_race/g' tank_race/*.blood tank_race_rules/*.blood
sed -i 's/^\( *\)"space_race"/&\n\1"tank_race"\n\1"tank_race_rules"/' workspace.blood
for name in space tank; do
  printf 'namespace %s_race.scores\n\n@export("%s_score")\npub fn score(laps: i64) -> i64 { laps * 2 }\n' \
    "$name" "$name" > "${name}_race/scores.blood"
  sed -i "s/\"gdblood_\\*\"/\"gdblood_*\", \"${name}_*\"/" "${name}_race/package.blood"
done
written() { stat -c '%n %y %i' "$1"_race/gdblood_generated/* "$library" tank_project/bin/*; }
exports() { nm -D --defined-only "$1" | awk '{ print $3 }' | grep -v '^blood_' | sort | tr '\n' ' '; }
gdblood/gdblood build space_race
gdblood/gdblood build tank_race
[[ "$(exports "$library")" == "gdblood_background gdblood_dispatch gdblood_library_init space_score " ]] ||
  fail "space_race exports $(exports "$library")"
[[ "$(exports tank_project/bin/libtank_race.so)" == "gdblood_background gdblood_dispatch gdblood_library_init tank_score " ]] ||
  fail "tank_race exports $(exports tank_project/bin/libtank_race.so)"
both="$(written space; written tank)"
gdblood/gdblood build space_race
gdblood/gdblood build tank_race
[[ "$(written space; written tank)" == "$both" ]] || fail "building one game wrote files of the other"
mkdir godot/tank
sed 's|/libspace_race|/tank/libspace_race|' godot/space_race.gdextension >godot/tank/tank_race.gdextension
mv tank_project/tank_race.gdextension "$work/"
expect_refusal "both have a library called libspace_race.debug.so, and an export has room for one" space_race
mv "$work/tank_race.gdextension" tank_project/
rm -r godot/tank
printf '\n/// @method\npriv fn ClickCounter.hidden(me: ClickCounter) {}\n' >> tank_race/click_counter.blood
gdblood/gdblood build space_race 2>"$work/log" || fail "a mistake in one game stopped the other"
grep -q "tank_race/click_counter.blood:.*cannot be .priv." "$work/log" || fail "the mistake was not reported"
if gdblood/gdblood build tank_race 2>"$work/log"; then fail "built in spite of a mistake"; fi
[[ "$(written space; written tank)" == "$both" ]] || fail "a mistake in one game changed files"
cp space_race/click_counter.blood tank_race/
sed -i 's/space_race/tank_race/g' tank_race/click_counter.blood
gdblood/gdblood generate
python3 "$ROOT/scripts/compare_lists_with_blood_map.py" . space_race tank_race
rm -r tank_race tank_race_rules tank_project space_race/scores.blood
sed -i '/"tank_race/d' workspace.blood
printf '%s\n' "$manifest" > space_race/package.blood
gdblood/gdblood build

echo "Errors name the author's line, and a generated file left behind does no harm"
printf '\n/// @method\npub fn ClickCounter.rank(me: ClickCounter, by: (bool, i64)) {}\n' >> "$source"
expect_refusal "space_race/click_counter.blood:$(($(wc -l < "$source"))): error: Blood's message above is about \`ClickCounter.rank\`"
printf '%s\n' "$good" > "$source"
sed -i 's/pub clicks: i64 = 0/&\n    pub on: bool = false/' "$source"
expect_refusal "space_race/click_counter.blood:8: error: every object of the class has a \`me.on\` already"
# An object may be freed at any moment, so no job can get at one, however deep it is hidden.
printf '%s\n' "$good" 'pub struct Hidden { pub nodes: Vec<Option<gdblood.Node2D>> }' '/// @background' 'pub fn work(hidden: Hidden) {}' > "$source"
expect_refusal "a job cannot have objects"
expect_refusal "space_race/click_counter.blood:$(wc -l < "$source"): error: Blood's message above is about \`work\`"
printf '%s\n' "$good" > "$source"
sed -i 's/me\.set_clicks(/me.set_click(/' "$source"
expect_refusal "no method \`.set_click\`"
printf '%s\n\npub fn ClickCounter.set_button(me: ClickCounter) {}\n' "$good" > "$source"
expect_refusal "expected 1 argument, got 2"  # The author's own `set_button` is the only one.
printf '%s\n' "$good" > "$source"
cat >> "$source" <<'BLOOD'

pub trait Resettable { fn reset_all(mut s: Self) }
impl Resettable for ClickCounter.State { fn reset_all(mut s: ClickCounter.State) { s.button.set_text("0") } }
BLOOD
if gdblood/gdblood test >"$work/log" 2>&1; then fail "\`test\` passed in spite of Godot in a trait"; fi
grep -qF "space_race/click_counter.blood:$(wc -l < "$source"): error: a method of the trait \`Resettable\` cannot use Godot" "$work/log" ||
  fail "\`test\` did not explain Blood's error: $(cat "$work/log")"
printf '%s\n' "$good" > "$source"
cat >> "$source" <<'BLOOD'

pub struct Badge { pub number: i64, pub icon: gdblood.Texture2D }
impl std.Eq for Badge { fn eq(a: Badge, b: Badge) -> bool { a.number == b.number } }
impl std.Hash for Badge { fn hash(x: Badge) -> u64 { 0 } }
pub enum Prize { None, Named(str) }
BLOOD
with_types="$(cat "$source")"
sed -i 's/pub clicks: i64 = 0/&\n    pub worn: Map<Badge, i64> = Map.new()/' "$source"
expect_refusal "an object in the key of a Map would not be kept alive; keep it in the value"
printf '%s\n' "$with_types" > "$source"
sed -i 's/pub clicks: i64 = 0/&\n    pub won: Option<Prize.Named> = .None/' "$source"
expect_refusal "won: gdblood cannot tell whether this type holds objects, which it would have to keep alive. For one variant of an enum, use the enum itself"
printf '%s\n' "$good" > "$source"
sed -i 's/pub button: /priv button: /' "$source"
expect_refusal "error: the field \`button\` is \`priv\`, so it has no methods. Use it in \`read\` and \`edit\`."
printf '%s\n' "$good" > "$source"
printf '// Written by gdblood.\nnamespace gone\nfn broken( {\n' > space_race/gdblood_generated/gone_members.blood
gdblood/gdblood build
[[ ! -e space_race/gdblood_generated/gone_members.blood ]] || fail "an old file is still there"

echo "The rules lose the code for a struct that left the state, and no file of the author's"
written_rules=space_race_rules/gdblood_generated
expect_rules() {
  gdblood/gdblood build
  local files
  files="$(ls "$written_rules")"
  [[ "$files" == "$(printf '%s\n' "$@" Mine_state.blood notes.txt | sort)" ]] || fail "the rules have other files: $files"
}
mkdir -p "$written_rules"
printf 'namespace space_race_rules\n' > "$written_rules/Mine_state.blood"
printf '// Written by gdblood. A note about it.\n' > "$written_rules/notes.txt"
printf '\npub struct Row { pub score: i64 = 0 }\n' >> "$rules"
sed -i 's/pub clicks: i64 = 0/&\n    pub best: Vec<space_race_rules.Row> = []/' "$source"
expect_rules space_race_rules.Row_state.blood
sed -i 's/struct Row /struct Line /' "$rules"
sed -i 's/space_race_rules\.Row/space_race_rules.Line/' "$source"
expect_rules space_race_rules.Line_state.blood
printf '%s\n' "$good_rules" > "$rules"
printf 'namespace space_race_rules.board\n\npub struct Line { pub score: i64 = 0 }\n' > space_race_rules/board.blood
sed -i 's/space_race_rules\.Line/space_race_rules.board.Line/' "$source"
expect_rules space_race_rules.board.Line_state.blood
rm space_race_rules/board.blood
sed -i 's/space_race_rules\.board\.Line/Line/' "$source"
printf '\npub struct Line { pub score: i64 = 0 }\n' >> "$source"
expect_rules
[[ -e space_race/gdblood_generated/space_race.Line_state.blood ]] || fail "the struct has no code where it went"
printf '%s\n' "$good" > "$source"
expect_rules
[[ ! -e space_race/gdblood_generated/space_race.Line_state.blood ]] || fail "a deleted struct still has code"
rm -r "$written_rules"

echo "An edit inside a function leaves the generated files alone"
lists="$(stat -c '%Y %i' space_race/gdblood_generated/*)"
sed -i 's/Clicked once/Clicked one time/' "$rules"
gdblood/gdblood build
[[ "$(stat -c '%Y %i' space_race/gdblood_generated/*)" == "$lists" ]] || fail "the generated files were written again"

echo "An export gets a library made from the present source, and keeps one that is"
[[ -f godot/addons/gdblood/export_plugin.gd ]] || fail "\`new\` did not copy the plugin that builds in an export"
for_export="$game/.gdblood/export/1/libspace_race.so"
export_build() { "$game/gdblood/gdblood" build --to "$for_export" --in "$game/godot" "$@" >"$work/log" 2>&1; }
in_project() { stat -c '%n %i %Y' godot/bin/* godot/.godot/*; }
# expect_answer CODE WORDS: what an export hears about the library.
expect_answer() {
  local code=0
  "$game/gdblood/scripts/library_source.sh" check "$game" "$game/$library_name" release >"$work/log" 2>&1 || code=$?
  [[ "$code" == "$1" && "$(<"$work/log")" == *"$2"* ]] || fail "answered $code about the library, not $1 with: $2"
}
library_name="${library#"$game/"}"
gdblood/gdblood build
expect_answer 0 ""
built="$(stat -c '%i' "$library")"
before_change="$(cat "$rules")"
(cd / && export_build) || fail "an export cannot build"
cmp "$for_export" "$library" || fail "an export gets another library than a build makes"
gdblood/gdblood build
[[ "$(stat -c '%i' "$library")" == "$built" ]] || fail "built a library again that was not outdated"
for changed in "$rules" gdblood/pkg/gdblood_sys/gdextension_dispatch.c gdblood/pkg/gdblood/class_derive.blood gdblood/pkg/gdblood_cli/class_docs.blood; do
  cp -p "$changed" "$work/unchanged"
  printf '\n// A change.\n' >>"$changed"
  expect_answer 3 "made from other source"
  cp -p "$work/unchanged" "$changed"
done
echo 'pub const NEW: i64 = 1' >space_race_rules/new.blood
expect_answer 3 "made from other source"
rm space_race_rules/new.blood
# The packages that a build writes into `.gdblood` tell nothing about gdblood's own files, and a clone has none of them.
cp workspace.blood "$work/unchanged"
sed -i 's|"gdblood/pkg/|".gdblood/engine/|' workspace.blood
mkdir -p .gdblood/engine
cp -r gdblood/pkg/gdblood gdblood/pkg/gdblood_sys .gdblood/engine/
source_hash() { gdblood/scripts/library_source.sh hash .; }
with_engine="$(source_hash)"
echo '// A change.' >>.gdblood/engine/gdblood_sys/gdextension_dispatch.c
[[ "$(source_hash)" == "$with_engine" ]] || fail "took what a build writes for source"
cp -p gdblood/pkg/gdblood_sys/gdextension_dispatch.c "$work/dispatch.c"
echo '// A change.' >>gdblood/pkg/gdblood_sys/gdextension_dispatch.c
[[ "$(source_hash)" != "$with_engine" ]] || fail "an export would miss a change in gdblood"
cp -p "$work/dispatch.c" gdblood/pkg/gdblood_sys/gdextension_dispatch.c
rm -r .gdblood/engine
[[ "$(source_hash)" == "$with_engine" ]] || fail "a clone would not know its library"
cp "$work/unchanged" workspace.blood
expect_answer 0 ""

# A build that wrote other bytes than those there now may not vouch for them.
cp "$library" "$library.made-from" "$work/"
gdblood/scripts/library_source.sh note "$library" release "$(source_hash)" "$(sha256sum <"$debug_library" | cut -d ' ' -f 1)"
expect_answer 4 "may be old"
cp "$work/$(basename "$library").made-from" "$library.made-from"
expect_answer 0 ""
(BLOOD="$work/blood"; printf '#!/bin/sh\necho blood 0.0.26\n' >"$BLOOD"; chmod +x "$BLOOD"; export BLOOD; expect_answer 3 "made from other source")
(unset BLOOD; expect_answer 0 "")
printf '\n// A change in gdblood.\n' >>gdblood/pkg/gdblood_sys/gdextension_dispatch.c
gdblood/gdblood build
expect_answer 0 ""

cp "$library" "$library.made-from" "$work/"
cp "$debug_library" "$library"
expect_answer 4 "may be old"
cp "$work/$(basename "$library")" "$library"
expect_answer 0 ""
rm "$library.made-from"
expect_answer 4 "libspace_race.so.made-from"
rm "$library"
export_build || fail "an export cannot build a library that is missing"
[[ ! -e "$library" ]] || fail "an export wrote into the project"
gdblood/gdblood build
before_export="$(in_project)"
sed -i 's/Clicked one time/Clicked for an export/' "$rules"
export_build || fail "an export cannot build after a change"
grep -q "Clicked for an export" "$for_export" || fail "an export would get an outdated library"
if is_debug "$for_export"; then fail "an export gets a debug build"; fi
gdblood/scripts/library_source.sh check . "$for_export" release || fail "nothing says what the library of an export was made from"
export_build --debug && is_debug "$for_export" || fail "a debug export gets no debug build"
[[ "$(in_project)" == "$before_export" ]] || fail "an export changed the project"
BLOOD_CC="$(command -v clang)" gdblood/gdblood build
expect_answer 0 ""
printf '\n// A change.\n' >> "$rules"
expect_answer 5 "built with BLOOD_CC=clang"
printf '%s\n' "$before_change" > "$rules"
gdblood/gdblood build
expect_answer 0 ""

echo "Blood is found again without the PATH and the variable that named it"
env -u BLOOD PATH=/usr/bin:/bin gdblood/gdblood build --to "$for_export" || fail "forgot where Blood is"

touch godot/export_presets.cfg
sed -i.on '/^enabled=/d' godot/project.godot
rm godot/addons/gdblood/export_plugin.gd
gdblood/gdblood build --debug 2>&1 | tee "$work/log"
grep -q "turn on the plugin" "$work/log" || fail "did not say that the plugin is off"
[[ -f godot/addons/gdblood/export_plugin.gd ]] || fail "did not bring the plugin back"
rm godot/export_presets.cfg
mv godot/project.godot.on godot/project.godot

echo "A build writes each library it can make where Godot looks for it, and names the lines it left alone"
extension="$(cat godot/space_race.gdextension)"
rm "$debug_library" "$debug_library.xml"
case "$(uname -m)" in x86_64) cpu=x86_64 other=arm64 ;; *) cpu=arm64 other=x86_64 ;; esac
cat > godot/space_race.gdextension <<EOF
[configuration]
entry_symbol = "gdblood_library_init" ; not a library
compatibility_minimum = "4.7"
[libraries]
linux.debug = "res://bin/libspace_race.so"
linux.release.$other = "res://bin/other.so"
linux.release.$cpu = "res://my rel/a=b;c.so" ; exported games
linuxbsd.template_release.$cpu = "res://bin/bsd.so"
linux.release.$cpu.double = "res://bin/double.so"
windows.release.x86_64 = "res://bin/space_race.dll"
EOF
sed -i 's/Clicked one time/Clicked another time/' "$rules"
gdblood/gdblood build 2>&1 | tee "$work/log"
cmp "godot/my rel/a=b;c.so" godot/bin/bsd.so || fail "two libraries of one build differ"
grep -q "Clicked another time" godot/bin/bsd.so || fail "the library of exported games is not the new one"
if is_debug godot/bin/bsd.so || ! is_debug "$library"; then fail "mixed up debug and release builds"; fi
for left in other double; do
  [[ ! -e "godot/bin/$left.so" ]] || fail "wrote a library this build cannot make: $left.so"
done
grep -qF "linux.release.$other" "$work/log" && grep -qF "linux.release.$cpu.double" "$work/log" ||
  fail "did not name the libraries it left alone"
if grep -q windows "$work/log"; then fail "warned about a library for Windows"; fi
[[ -f "$library.xml" && "$(find godot -name '*.so*' ! -name '*.made-from' | wc -l)" == 4 ]] || fail "wrote other files: $(find godot -name '*.so*')"
sed -i "s|^linux.release.$cpu = .*|linux.release.$cpu = res://bin/a.so|" godot/space_race.gdextension
expect_refusal "space_race.gdextension:7: "
printf '%s\n' "$extension" > godot/space_race.gdextension
rm -r "godot/my rel" godot/bin/bsd.so
gdblood/gdblood build --release
if is_debug "$debug_library"; then fail "\`--release\` made a debug build"; fi

echo "A class that is renamed names the scenes that still have the old one"
printf '[gd_scene format=3]\n\n[node name="Old" type="ClickCounter"]\n' > godot/old.tscn
sed -i 's/ClickCounter/PressCounter/g' "$source"
gdblood/gdblood generate 2>"$work/log"
grep -q '^godot/old.tscn:3: warning: this file has a `ClickCounter`' "$work/log" || fail "did not name the scene: $(cat "$work/log")"
rm godot/old.tscn
printf '%s\n' "$good" > "$source"

echo "A path that a scene lacks is a warning, in a build and in a test"
sed -i 's/pub clicks: i64 = 0/&\n    @gdblood.Class(node: "Panel\/Baar") pub bar: gdblood.Label/' "$source"
line="$(grep -n Baar "$source" | cut -d: -f1)"
scene="$(cat godot/main.tscn)"
root="$(grep -n 'type="ClickCounter"' godot/main.tscn | cut -d: -f1)"
printf '\n[node name="Panel" type="Panel" parent="."]\n\n[node name="Bar" type="Label" parent="Panel"]\n' >> godot/main.tscn
gdblood/gdblood build 2>"$work/log" || fail "a path stopped the build"
says="space_race/click_counter.blood:$line: warning: \`bar\` needs a Label at \`Panel/Baar\`, but at build time, in godot/main.tscn:$root, \`Panel\` has no \`Baar\`, only \`Bar\`"
grep -qF "$says" "$work/log" || fail "did not say: $says"
gdblood/gdblood test >"$work/log" 2>&1 || fail "a path that code may add stopped \`test\`"
grep -qF "$says" "$work/log" || fail "\`test\` did not say: $says"
sed -i 's/Baar/Bar/' "$source"
gdblood/gdblood test
printf '%s\n' "$scene" > godot/main.tscn
printf '%s\n' "$good" > "$source"

echo "watch restarts its own game after a good build, and only then"
cat > "$work/godot" <<EOF
#!/usr/bin/env bash
echo \$\$ >> "$work/started"
exec sleep 600
EOF
chmod +x "$work/godot"
python3 -m json.tool .vscode/launch.json >/dev/null
GODOT="$work/godot" bash -c "$(python3 -c 'import json; print(json.load(open(".vscode/tasks.json"))["tasks"][0]["command"])')"
[[ "$(readlink .gdblood/godot)" == "$(realpath "$work/godot")" ]] || fail "the debugger would not find Godot"
touch "$work/started"
started() { [[ "$(wc -l < "$work/started")" == "$1" ]]; }
nth_game() { sed -n "$1p" "$work/started"; }
GODOT="$work/godot" gdblood/gdblood watch >"$work/log" 2>&1 &
watcher=$!
wait_until "the game did not start" started 1
printf 'fn broken( {\n' >> "$source"
wait_until "a failed build was not reported" grep -q "Waiting for a change" "$work/log"
kill -0 "$(nth_game 1)" || fail "a failed build stopped the game"
started 1 || fail "a failed build started a game"
printf '%s\n' "$good_rules" > "$rules"
printf '%s\n' "$good" > "$source"
wait_until "the game did not start again" started 2
if kill -0 "$(nth_game 1)" 2>/dev/null; then fail "the old game is still running"; fi
# An editor that writes in two steps: what is there first is a whole program without its last function.
{ printf '%s\n' "$good"; printf '\n/// @method\npub fn ClickCounter.first(me: ClickCounter) {}\n'; } > "$source"
sleep 0.4
printf '\n/// @method\npub fn ClickCounter.written_later(me: ClickCounter) {}\n' >> "$source"
in_library() { grep -q "$1" "$debug_library"; }
wait_until "watch missed the second half of a file" grep -q ClickCounter.written_later space_race/gdblood_generated/space_race.ClickCounter_members.blood
wait_until "the library lacks the second half of a file" in_library written_later
printf '%s\n' "$good" > "$source"
kill -INT "$watcher"
wait "$watcher" || fail "watch did not end well"
watcher=""
is_debug "$debug_library" || fail "watch did not make a debug build"
while read -r pid; do
  if kill -0 "$pid" 2>/dev/null; then fail "watch left its game running"; fi
done < "$work/started"

echo "A build during which the source changes starts over"
# Stands in for Blood, and adds a method between the lists and the first build.
cat > "$work/slow_blood" <<EOF
#!/usr/bin/env bash
if [[ "\$1" == build && ! -e "$work/changed" ]]; then
  touch "$work/changed"
  printf '\n/// @method\npub fn ClickCounter.late(me: ClickCounter) {}\n' >> "$source"
fi
exec "${BLOOD:-blood}" "\$@"
EOF
chmod +x "$work/slow_blood"
BLOOD="$work/slow_blood" gdblood/gdblood build 2>&1 | tee "$work/log"
grep -q "changed during the build" "$work/log" || fail "the change was not noticed"
grep -q ClickCounter.late space_race/gdblood_generated/space_race.ClickCounter_members.blood || fail "the list lacks the late method"
printf '%s\n' "$good" > "$source"

echo "ok: the gdblood command"
