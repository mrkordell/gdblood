#!/usr/bin/env bash
# Makes a game outside the repository with the `gdblood` command and checks what its commands do,
# with a stand-in for Godot.
#
#   gdblood_command_test.sh FOLDER [PART]    FOLDER is an empty one to work in
#
# The parts are build, commands, docs, libraries, rename, values and watch. Each starts with a new game, so they can run beside each other.
# What is between `if is_part` and its `fi` is not indented.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(cd "$1" && pwd)"
game="$work/space-race"
library="$game/godot/bin/libspace_race.so"
debug_library="$game/godot/bin/libspace_race.debug.so"
source="$game/space_race/main.blood"
rules="$game/space_race_rules/clicks.blood"
watcher=""
trap '[[ -z "$watcher" ]] || kill "$watcher" 2>/dev/null || true' EXIT

wanted="${2:-}"
case "$wanted" in
  "" | build | commands | docs | libraries | rename | values | watch) ;;
  *) echo "gdblood_command_test.sh: there is no part \`$wanted\`" >&2 && exit 2 ;;
esac
is_part() { [[ -z "$wanted" || "$wanted" == "$1" ]]; }

# Names the line of the test that led here, and not the one in a function that many use.
fail() {
  echo "scripts/gdblood_command_test.sh:${BASH_LINENO[-2]}: gdblood command: $1" >&2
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

is_debug() { readelf -S --wide "$1" | grep -q '\.debug_line'; }
"$ROOT/gdblood" new "$game"
if is_part build; then
  # As it is made, before it gets a package for its rules.
  (cd "$game" && gdblood/gdblood test)
fi
"$ROOT/scripts/add_rules.sh" "$game"
cd "$game"
if is_part build; then
for name in loop Test gdblood 2048 _ con; do
  if "$ROOT/gdblood" new "$work/names/$name" 2>"$work/log"; then fail "\`new\` made a game called $name"; fi
  grep -q "^gdblood: .*named after" "$work/log" || fail "\`new\` did not say why no game can be called $name: $(cat "$work/log")"
done
[[ ! -e "$work/names" ]] || fail "\`new\` wrote something for a name it refused"
printf '#!/bin/sh\necho "blood 0.0.9 (an old one)"\n' >"$work/old_blood"
chmod +x "$work/old_blood"
if BLOOD="$work/old_blood" gdblood/gdblood build >"$work/log" 2>&1; then fail "built with an old Blood"; fi
grep -q "old_blood is Blood 0.0.9, and gdblood needs [0-9.]*[.] Install Blood" "$work/log" || fail "did not say that Blood is old"
if "$ROOT/gdblood" new "$game" 2>/dev/null; then fail "\`new\` wrote into a folder that is not empty"; fi
gdblood/gdblood build
[[ ! -e "$library" ]] || fail "a build made the library of exports, which an export makes itself"
gdblood/gdblood build --exports
gdblood/gdblood test
# The classes in AGENTS.md are the first ones that many games will copy.
awk '/^```blood$/ { n++; inside = 1; next } /^```$/ { inside = 0 } inside { print > "space_race/example" n ".blood" }' AGENTS.md
grep -q 'namespace space_race' space_race/example2.blood || fail "AGENTS.md does not name the game's package"
gdblood/gdblood test -- -k space_race. 2>&1 | tee "$work/log"
grep -q "passed=1 " "$work/log" || fail "the tests in AGENTS.md did not run"
rm space_race/example?.blood
gdblood/gdblood generate --clean
is_debug "$debug_library" || fail "the editor's library is not a debug build"
if is_debug "$library"; then fail "the library of exported games is a debug build"; fi
grep -q '<brief_description>The root of [[]code]godot/main.tscn[[]/code], where the game starts.' "$debug_library.xml" ||
  fail "the comments are not beside the library for the editor's help"
grep -q gdblood_fields "$debug_library" || fail "\`play\` cannot read the fields of a debug build"
if grep -q "gdblood_fields\|GDBLOOD_INSPECT" "$library"; then fail "exported games have a way to read their fields"; fi
[[ -x gdblood/scripts/lines-clang ]] || fail "\`new\` did not copy the script around Clang"
[[ -x gdblood/scripts/steam_linux_clang.sh ]] || fail "\`new\` did not copy the script for Steam builds"
[[ -f gdblood/scripts/gdb_blood_values.py ]] || fail "\`new\` did not copy the script for gdb"
else
  gdblood/gdblood build --exports
fi
good="$(cat "$source")"
good_rules="$(cat "$rules")"

if is_part build; then
echo "The library that players get knows the author's lines and its source, and no folder of this computer"
table() { tail -c "$(tail -c 11 "$1" | sed 's/^0*//')" "$1"; }
table "$library" >"$work/table"
grep -q '^declared Main.clicked ' "$work/table" || fail "the library does not know where a method is"
grep -q '^place Main.State.clicked ' "$work/table" || fail "the library has no line for a call"
grep -qx 'file space_race_rules/clicks.blood' "$work/table" || fail "the library names other files: $(cat "$work/table")"
if grep '^near ' "$work/table"; then fail "the compiler joined calls, so they have no line"; fi
if grep -qaF "$work" "$library"; then fail "players could see the folder $work"; fi
build="$(sed -n 's/^build \(.*\) space_race$/\1/p' "$work/table")"
printf 'gdblood: space_race is build %s\n' "$build" >"$work/godot.log"
gdblood/gdblood source "$work/godot.log" | grep -q "the source that is here now" || fail "did not know its own source"
git init -q
git add .
git -c user.name=test -c user.email=test@example.com commit -qm "The game that was released"
printf '\npub fn later() {}\n' >>"$source"
gdblood/gdblood source "$work/godot.log" | grep -q "The game that was released" || fail "did not find the commit of a build"
if gdblood/gdblood source 0123456789abcdef; then fail "found a build that nobody made"; fi
rm -rf .git
printf '%s\n' "$good" > "$source"

echo "Without the programs for the lines there is still a library, and it knows its source"
mkdir "$work/bin"
ln -s /usr/bin/* "$work/bin/"
rm "$work/bin/objdump"
rm "$library"
PATH="$work/bin" BLOOD="$(command -v "${BLOOD:-blood}")" gdblood/gdblood build --exports 2>&1 | tee "$work/log"
grep -q "will not name your lines" "$work/log" || fail "did not say that lines will be missing"
table "$library" | grep -qx "build $build space_race" || fail "a library without lines does not know its source"
rm -r "$work/bin" "$library"
gdblood/gdblood build --exports

echo "\`test\` finds a mistake in a function that nothing uses, and a file with a class needs a namespace"
printf '\npub fn unused() -> i64 { "text" }\n' >> "$source"
if gdblood/gdblood test >"$work/log" 2>&1; then fail "\`test\` passed in spite of a mistake"; fi
grep -q "main.blood:$(wc -l < "$source")" "$work/log" || fail "\`test\` did not name the line"
printf '%s\n' "$good" > "$source"
printf '@derive(gdblood.Class)\npub struct Door { pub node: gdblood.Node }\n' > space_race/door.blood
expect_refusal "space_race/door.blood:1: error: the file needs a namespace. Make its first line \`namespace space_race\`."
rm space_race/door.blood

echo "A constant of Godot's is reported under its name in Blood, and a missing value with all there are"
sed -i 's/^    me.button().on_pressed(.*/&\n    me.button().set_focus_mode(gdblood.Control.FOCUS_NONE)/' "$source"
expect_refusal "error: \`gdblood.Control.FOCUS_NONE\` is \`gdblood.Control.FocusMode.NONE\` in Blood, and \`.NONE\` is enough"
printf '%s\n' "$good" > "$source"

printf '\npub fn hide(at: gdblood.Control) needs { gdblood.Godot } { at.set_focus_mode(.NEVER) }\n' >> "$source"
if gdblood/gdblood test >"$work/log" 2>&1; then fail "\`test\` passed in spite of a wrong value"; fi
grep -q "error: .gdblood.Control.FocusMode. has NONE, CLICK, ALL, ACCESSIBILITY" "$work/log" || fail "\`test\` did not list the values"
printf '%s\n' "$good" > "$source"

# The other cases are in `field_methods_tests.blood`.
sed -i 's/^    me.button().on_pressed(.*/&\n    me.button().set_focus_mode(.Other(2))/' "$source"
expect_refusal 'write `from_i64(number)`'
printf '%s\n' "$good" > "$source"

echo "A build has the engine classes the source names, and takes up another by itself"
used=.gdblood/engine/gdblood/generated/classes
[[ -e "$used/button.blood" && ! -e "$used/audio_stream_player2d.blood" ]] || fail "wrong classes: $(ls "$used")"
printf '\npub fn play(player: gdblood.AudioStreamPlayer2D) needs { gdblood.Godot } {\n    player.set_max_distance(gdblood.AudioServer.SpeakerMode.STEREO.to_i64().to_f64())\n    player.play()\n}\n' >> "$source"
gdblood/gdblood test
printf '%s\n' "$good" > "$source"

echo "Blood checks and tests the author's files in place, once the command has written the rest"
printf '\npub fn wait(timer: gdblood.Timer) needs { gdblood.Godot } { timer.start() }\n' >> "$source"
if "${BLOOD:-blood}" check >"$work/log" 2>&1; then fail "Blood knew a class that no code named before"; fi
grep -q "did you mean gdblood.run_gdblood_generate.Timer" "$work/log" || fail "Blood did not say what to run"
gdblood/gdblood generate
"${BLOOD:-blood}" check
"${BLOOD:-blood}" test
printf '%s\n' "$good" > "$source"
printf '\npub fn save() -> bool needs { gdblood.Godot } { gdblood.write_text("user://save.json", "{}") }\n' >> "$source"
"${BLOOD:-blood}" check || fail "a new game cannot save a file without another command"
printf '\npub fn look(ray: gdblood.Raycast2D) {}\n' >> "$source"
if gdblood/gdblood test >"$work/log" 2>&1; then fail "\`test\` passed in spite of a misspelled class"; fi
grep -q "did you mean gdblood.RayCast2D" "$work/log" || fail "\`test\` did not name the class: $(cat "$work/log")"
printf '%s\n' "$good" > "$source"

echo "An inherited method is there for every class once its name is in the code, and stays until \`generate --clean\`"
grep -q "^pub fn Node.get_tree_string_pretty(" "$used/node.blood" || fail "a class lacks a method of its own"
if grep -q "Button.get_tree_string_pretty(" "$used/button.blood"; then fail "a class has an inherited method that nothing uses"; fi
printf '\npub fn show(label: gdblood.Label) needs { gdblood.Godot } { let _ = label.get_tree_string_pretty() }\n' >> "$source"
if "${BLOOD:-blood}" check >"$work/log" 2>&1; then fail "Blood knew an inherited method that no code named before"; fi
grep -q "no method \`.get_tree_string_pretty\` on \`gdblood.Label\`" "$work/log" || fail "Blood gave another error for an inherited method"
gdblood/gdblood generate
"${BLOOD:-blood}" check
printf '%s\n' "$good" > "$source"
gdblood/gdblood generate
for class in button label; do grep -q "\.get_tree_string_pretty(" "$used/$class.blood" || fail "$class lost an inherited method while the author works"; done

echo "A class that no code names any more stays until \`generate --clean\`, so a switch back changes nothing"
gdblood/gdblood generate
[[ -e "$used/audio_stream_player2d.blood" ]] || fail "a class went away while the author works"
gdblood/gdblood generate --clean
[[ ! -e "$used/audio_stream_player2d.blood" ]] || fail "\`--clean\` kept a class that nothing uses"
if grep -q "Button.get_tree_string_pretty(" "$used/button.blood"; then fail "\`--clean\` kept an inherited method that nothing uses"; fi

echo "\`blood lint\` has nothing to say about a new game, gdblood's packages included"
"${BLOOD:-blood}" lint > "$work/log" 2>&1
grep -q "ok: 0 lint findings" "$work/log" || fail "\`blood lint\` reports what the author did not write"

echo "A folder that cannot be written is named"
chmod a-w .gdblood .gdblood/generate.lock
if gdblood/gdblood build >"$work/log" 2>&1; then fail "a build wrote to a folder that is read-only"; fi
chmod u+w .gdblood .gdblood/generate.lock
grep -q "space-race/.gdblood.*: permission denied" "$work/log" || fail "a build did not name the folder it cannot write"

echo "A game from the time of the compiled copy is told what is left of it"
mkdir -p .gdblood/workspace/space_race
launch="$(cat .vscode/launch.json)"
sed -i 's|"text": "set breakpoint pending on"|"text": "set substitute-path ${workspaceFolder}/.gdblood/workspace ${workspaceFolder}"|' .vscode/launch.json
gdblood/gdblood generate 2>"$work/log"
[[ -d .gdblood/workspace ]] && grep -q "gdblood/workspace is not used any more. If nothing in it is yours" "$work/log" || fail "the old copy was not left to the author"
rm -r .gdblood/workspace
grep -q "launch.json: remove the line with \`set substitute-path\`" "$work/log" || fail "nothing was said about launch.json"
printf '%s\n' "$launch" > .vscode/launch.json

fi
if is_part docs; then
echo "The page of a new game is short"
python3 "$ROOT/scripts/check_docs_test.py" . page || fail "AGENTS.md is too long"

echo "Each whole file in the docs builds by itself"
package="$(cat space_race/package.blood)"
grep -q '"gdblood_state"' space_race/package.blood || sed -i 's/^    deps: \[$/&\n        Dep { name: "gdblood_state" }/' space_race/package.blood
python3 - "$ROOT" "$work/docs" <<'EOF'
import pathlib, re, sys
root, out = map(pathlib.Path, sys.argv[1:])
out.mkdir()
for page in [root / "README.md", *(root / "docs").glob("*.md")]:
    # Its files need each other. `check_docs_test.py` builds them together, and plays the game.
    if page.name == "SMALL_GAME.md":
        continue
    text = page.read_text()
    for block in re.finditer(r"^```blood\n(namespace my_game\n.*?)^```$", text, re.M | re.S):
        line = text.count("\n", 0, block.start()) + 2
        (out / f"{page.stem}_{line}.blood").write_text(block[1].replace("my_game", "space_race"))
EOF
[[ "$(find "$work/docs" -name '*.blood' | wc -l)" -ge 5 ]] || fail "found too few examples in the docs"
for example in "$work"/docs/*.blood; do
  cp "$example" "$source"
  # Without the classes that other examples have brought.
  gdblood/gdblood generate --clean
  gdblood/gdblood build --debug >"$work/log" 2>&1 || fail "the example in the docs does not build: $(basename "$example" .blood)"
  if grep -q "^space_race/.*: warning:" "$work/log"; then fail "the example in the docs has a warning: $(basename "$example" .blood)"; fi
done
printf '%s\n' "$good" > "$source"
printf '%s\n' "$package" > space_race/package.blood

fi
if is_part build; then
echo "A class needs a name that no other class of the game has, and that Godot does not have"
printf 'namespace space_race.shop\n\n@derive(gdblood.Class)\npub struct Main.State { pub node: gdblood.Node }\n' > space_race/shop.blood
expect_refusal "space_race/shop.blood:4: error: the class \`space_race.Main\` in space_race/main.blood:6 is a \`Main\` for Godot too,"
printf 'namespace space_race.shop\n\n@derive(gdblood.Class)\npub struct Timer.State { pub node: gdblood.Node }\n' > space_race/shop.blood
expect_refusal "space_race/shop.blood:4: error: Godot has a class \`Timer\` of its own"
rm space_race/shop.blood
gdblood/gdblood build

echo "Another copy of the game gets answers about its own code, whatever store is named"
mkdir "$work/other"
cp -r godot space_race space_race_rules workspace.blood "$work/other/"
(
  cd "$work/other"
  store="$work/store"
  (cd "$game" && "${BLOOD:-blood}" --db "$store" check space_race_rules)
  sed -i 's/=> "Clicked once"/=> false/' space_race_rules/clicks.blood
  # It needs no copy of gdblood: any will do.
  if BLOOD_DB="$store" "$ROOT/gdblood" test >"$work/log" 2>&1; then fail "\`test\` answered for the code of another copy"; fi
  grep -q "space_race_rules/clicks.blood:$(grep -n false space_race_rules/clicks.blood | cut -d: -f1)" "$work/log" || fail "\`test\` did not name the line"
)
rm -r "$work/other"

echo "A package from another repository is built with the game"
mkdir -p "$work/dice/dice"
printf 'Package { name: "dice" }\n' > "$work/dice/dice/package.blood"
printf 'namespace dice\n\npub fn highest(sides: i64) -> i64 { sides }\n' > "$work/dice/dice/dice.blood"
git -C "$work/dice" init -q
git -C "$work/dice" add .
git -C "$work/dice" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false commit -qm "dice"
manifest="$(cat space_race/package.blood)"
dice="Dep { name: \"dice\", source: .Git { url: \"file://$work/dice\", rev: \"$(git -C "$work/dice" rev-parse HEAD)\", path: \"dice\" } }"
sed -i "s|^        Dep { name: \"space_race_rules\" }|&\n        $dice|" space_race/package.blood
printf '\n/// @method\npub fn Main.roll(me: Main) -> i64 { dice.highest(6) }\n' >> "$source"
"${BLOOD:-blood}" pkg lock
gdblood/gdblood build
gdblood/gdblood test
grep -q "Main.roll" space_race/gdblood_generated/space_race.Main_members.blood || fail "the method is not in the library"
printf '%s\n' "$manifest" > space_race/package.blood
printf '%s\n' "$good" > "$source"
rm -r package.lock "$work/dice"

echo "A workspace that lists the copy of gdblood itself is refused, and says what to list"
members="$(cat workspace.blood)"
sed -i 's|".gdblood/engine/|"gdblood/pkg/|' workspace.blood
expect_refusal 'instead of "gdblood/pkg/gdblood_sys" and "gdblood/pkg/gdblood_state" and "gdblood/pkg/gdblood"'
expect_refusal '".gdblood/engine/gdblood_sys"'
printf '%s\n' "$members" > workspace.blood

echo "Without the \`ffi\` lines a build is refused, and says which to add"
gdblood/gdblood build --exports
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

echo "Godot knows every extension before it can meet one in an import"
mkdir -p godot/addons/other godot/drafts godot/inner
touch godot/drafts/{.gdignore,draft.gdextension} godot/inner/{project.godot,inner.gdextension}
printf '[libraries]\nwindows.x86_64 = "res://other.dll"\n' >godot/addons/other/other.gdextension
printf '[libraries]\nlinux = "libfar.so"\n' >"$work/far.gdextension"
mkdir "$work/shared" godot/shut
printf '[libraries]\nlinux = "here.so"\n' >"$work/shared/UPPER.GDEXTENSION"
touch "$work/shared/here.so"
ln -s "$work/shared" godot/linked
ln -s "$work/far.gdextension" godot/far.gdextension
ln -s .. godot/addons/up
chmod 000 godot/shut
# The last line has no end, and its extension is gone.
printf 'res://space_race.gdextension\nres://gone.gdextension' >godot/.godot/extension_list.cfg
gdblood/gdblood build 2>"$work/log" || fail "a folder that cannot be read stopped the build"
[[ "$(sort godot/.godot/extension_list.cfg)" == "$(printf 'res://%s\n' addons/other/other.gdextension far.gdextension linked/UPPER.GDEXTENSION space_race.gdextension)" ]] ||
  fail "Godot's list has $(cat godot/.godot/extension_list.cfg)"
[[ "$(grep -c 'has no library here' "$work/log")" == 2 ]] && grep -q 'warning: res://addons/other/other.gdextension has' "$work/log" &&
  grep -q 'warning: res://far.gdextension has' "$work/log" || fail "did not name the two extensions that cannot load"
chmod 700 godot/shut
rm -r godot/addons/{other,up} godot/{drafts,inner,shut,linked,far.gdextension}
chmod 500 godot/.godot
gdblood/gdblood build 2>"$work/log" || fail "a .godot that is read-only stopped the build"
[[ "$(id -u)" == 0 ]] || grep -q 'warning: Godot may crash' "$work/log" || fail "did not say that the list was not written"
chmod 700 godot/.godot
rm -r godot/.godot
gdblood/gdblood build

echo "gdblood does not write over or delete what is not its own"
mine="$work/mine"
mkdir "$mine"
echo mine >"$mine/mine.blood"
is_untouched() { [[ "$(ls -A "$mine")" == mine.blood && "$(<"$mine/mine.blood")" == mine ]] || fail "$1"; }
mv .gdblood/engine "$work/engine"
ln -s "$mine" .gdblood/engine
expect_refusal ".gdblood/engine is a link"
rm .gdblood/engine
is_untouched "wrote through a link in place of the engine's packages"
mkdir .gdblood/engine
cp "$mine/mine.blood" .gdblood/engine/
expect_refusal "nothing shows that gdblood made"
[[ -e .gdblood/engine/mine.blood ]] || fail "deleted a folder that has no list"
rm -r .gdblood/engine
mv "$work/engine" .gdblood/engine
cp "$mine/mine.blood" .gdblood/engine/gdblood/
gdblood/gdblood generate --clean
[[ -e .gdblood/engine/gdblood/mine.blood ]] || fail "deleted the author's file among the engine's"
rm .gdblood/engine/gdblood/mine.blood
mv .gdblood "$work/hidden"
ln -s "$mine" .gdblood
expect_refusal ".gdblood is a link"
rm .gdblood
mv "$work/hidden" .gdblood
is_untouched "wrote through a link in place of .gdblood"
mv space_race/gdblood_generated "$work/lists"
ln -s "$mine" space_race/gdblood_generated
expect_refusal "gdblood_generated is a link"
rm space_race/gdblood_generated
is_untouched "wrote through a link in place of the generated files"
mv "$work/lists" space_race/gdblood_generated
list="$(ls space_race/gdblood_generated/*.blood | head -n 1)"
cp "$mine/mine.blood" "$list"
expect_refusal "nothing shows that gdblood wrote"
[[ "$(<"$list")" == mine ]] || fail "wrote over the author's file $list"
rm "$list"
before="$(sha256sum "$source")"
if gdblood/gdblood build --to space_race/main.blood 2>"$work/log"; then fail "\`--to\` took a source file"; fi
if grep -qi "delete" "$work/log"; then fail "advises to delete a file of the author's"; fi
grep -q "is not a file of gdblood's.*Name another file" "$work/log" && [[ "$(sha256sum "$source")" == "$before" ]] || fail "\`--to\` wrote over a source file"
mv "$debug_library" "$work/ours.so"
mv "$debug_library.made-from" "$work/ours.made-from"
mv "$debug_library.xml" "$work/ours.xml"
for ending in "" .made-from .xml; do
  cp "$mine/mine.blood" "$debug_library$ending"
  if [[ "$ending" == .xml ]]; then expect_refusal "nothing shows that gdblood wrote"; else expect_refusal "is not a file of gdblood's"; fi
  if grep -qi "delete" "$work/log"; then fail "advises to delete a file of the author's"; fi
  [[ "$(<"$debug_library$ending")" == mine ]] || fail "wrote over the author's $debug_library$ending"
  rm -f "$debug_library"{,.made-from,.xml}
done
mv "$work/ours.so" "$debug_library"
mv "$work/ours.made-from" "$debug_library.made-from"
mv "$work/ours.xml" "$debug_library.xml"
# Stopped between the notes and the library, and right after the library.
hash="$(sha256sum <"$debug_library" | cut -d ' ' -f 1)"
echo 'printf "" # another' >"$work/next.so"
gdblood/scripts/library_source.sh claim "$debug_library" "$(sha256sum <"$work/next.so" | cut -d ' ' -f 1)"
gdblood/scripts/library_source.sh own "$debug_library" || fail "does not know its library after a stop before the new one"
cp "$work/next.so" "$debug_library"
gdblood/gdblood build || fail "does not know its library after a stop before the notes"
[[ "$(sha256sum <"$debug_library" | cut -d ' ' -f 1)" == "$hash" ]] || fail "did not build the library again"
for command in new build run watch test source generate check play docs rename upgrade; do
  gdblood/gdblood "$command" --help >"$work/log" 2>&1 || fail "\`$command --help\` fails: $(<"$work/log")"
  grep -q "gdblood $command" "$work/log" || fail "\`$command --help\` does not say how to use it"
  [[ ! -e ./--help ]] || fail "\`$command --help\` made a folder"
done
for flag in --version -V version; do
  gdblood/gdblood "$flag" >"$work/log" 2>&1 || fail "\`$flag\` fails: $(<"$work/log")"
  grep -q "^gdblood " "$work/log" || fail "\`$flag\` does not print gdblood version: $(<"$work/log")"
  grep -q "^blood: " "$work/log" || fail "\`$flag\` does not print Blood version: $(<"$work/log")"
  grep -q "^target: " "$work/log" || fail "\`$flag\` does not print host target: $(<"$work/log")"
done
gdblood/gdblood version --help >"$work/log" 2>&1 || fail "\`version --help\` fails: $(<"$work/log")"
grep -q "gdblood version" "$work/log" || fail "\`version --help\` does not print usage: $(<"$work/log")"
gdblood/gdblood help version >"$work/log" 2>&1 || fail "\`help version\` fails: $(<"$work/log")"
grep -q "gdblood version" "$work/log" || fail "\`help version\` does not print usage: $(<"$work/log")"
session="$work/gdblood-engine"
cp -r "$mine" "$session"
if gdblood/gdblood _play-session stop "$session" 2>"$work/log"; then fail "\`play\` took a folder without a list"; fi
[[ -e "$session/mine.blood" ]] || fail "\`play\` deleted a folder that is not of a session"
(source gdblood/scripts/own_files.sh && list_own_files "$session" pid play && touch "$session/pid")
cp -r "$session" "$work/gdblood-copied"
if gdblood/gdblood _play-session stop "$work/gdblood-copied" 2>"$work/log"; then fail "\`play\` believed a copied list"; fi
gdblood/gdblood _play-session stop "$session" 2>"$work/log"
[[ "$(ls -A "$session")" == mine.blood ]] || fail "\`play\` deleted more or less than its files: $(ls -A "$session")"
mkdir -p godot/addons
[[ ! -e godot/addons/gdblood ]] || mv godot/addons/gdblood "$work/plugin"
ln -s "$mine" godot/addons/gdblood
expect_refusal "godot/addons/gdblood is a link"
rm godot/addons/gdblood
mkdir godot/addons/gdblood
cp "$mine/mine.blood" godot/addons/gdblood/export_plugin.gd
expect_refusal "nothing shows that gdblood wrote"
[[ "$(<godot/addons/gdblood/export_plugin.gd)" == mine ]] || fail "wrote over the author's plugin"
rm -r godot/addons/gdblood
[[ ! -e "$work/plugin" ]] || mv "$work/plugin" godot/addons/gdblood
is_untouched "wrote the plugin through a link"
gdblood/gdblood build

echo "A game from an older gdblood is stopped once, with one command to copy"
rm .gdblood/engine/.made-by-gdblood
sed -i 1d godot/addons/gdblood/{plugin.cfg,export_plugin.gd} "$debug_library.xml"
sed -i 's/^description=.*/description="Builds the Blood library of the game in every export."/' godot/addons/gdblood/plugin.cfg
sed -i "s/^## Builds the game's library when .*/## Builds the game's library before each export./" godot/addons/gdblood/export_plugin.gd
# A page that somebody else wrote is not in the command.
cp "$debug_library.xml" "$work/page.xml"
printf '<?xml version="1.0"?>\n<class name="Mine" inherits="Node">\n\t<brief_description>\n' >"$debug_library.xml"
expect_refusal "an older gdblood made these files"
if grep -q "\.xml'" "$work/log"; then fail "advises to move a page that somebody else wrote"; fi
cp "$work/page.xml" "$debug_library.xml"
# Whatever the author put or changed there is moved with the folder, also under a name that gdblood once used, and into no older folder.
mkdir .gdblood/engine/mine .gdblood/engine.old
echo mine | tee .gdblood/engine/mine/notes.txt >.gdblood/engine/gdblood/state_saving_derive.blood
expect_refusal "an older gdblood made these files"
if grep -q "rm " "$work/log"; then fail "advises to delete what may be somebody else's"; fi
command="$(grep '^    mv -n ' "$work/log")"
[[ "$(grep -o "mv -n '[^']*'" <<<"$command" | wc -l)" == 4 ]] || fail "did not name all four"
eval "$command"
gdblood/gdblood build 2>"$work/log" || fail "stopped again after the command"
saved="$(cat godot/addons/gdblood/plugin.cfg.old)"
echo "# Changed." >>godot/addons/gdblood/plugin.cfg
eval "$command" || true
[[ "$(cat godot/addons/gdblood/plugin.cfg.old)" == "$saved" ]] || fail "the command wrote over what it had moved the first time"
rm -rf .gdblood/engine.old2/engine godot/addons/gdblood/plugin.cfg
gdblood/gdblood build 2>"$work/log" || fail "stopped after the command had run twice"
[[ "$(cat .gdblood/engine.old2/{mine/notes.txt,gdblood/state_saving_derive.blood})" == $'mine\nmine' ]] || fail "lost the author's files"
[[ -z "$(ls .gdblood/engine.old)" && ! -e .gdblood/engine/mine ]] || fail "mixed up the folders"
rm -r .gdblood/engine.old{,2} godot/addons/gdblood/*.old "$debug_library.xml.old"

echo "A game that was copied or renamed goes on without a question"
cp -r . "$work/copied"
mv "$work/copied" "$work/another name"
text="$(<.gdblood/engine/gdblood/text_files.blood)"
(
  cd "$work/another name"
  echo "// Changed." >>.gdblood/engine/gdblood/text_files.blood
  gdblood/gdblood build --exports
  gdblood/gdblood generate --clean
  [[ "$(<.gdblood/engine/gdblood/text_files.blood)" == "$text" ]]
) >"$work/log" 2>&1 || fail "a game in another place was stopped, or its engine was not made anew"
rm -r "$work/another name"

fi
if is_part libraries; then
manifest="$(cat space_race/package.blood)"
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
gdblood/gdblood build --exports space_race
gdblood/gdblood build --exports tank_race
[[ "$(exports "$library")" == "gdblood_background gdblood_dispatch gdblood_dispatch_tick gdblood_library_init space_score " ]] ||
  fail "space_race exports $(exports "$library")"
[[ "$(exports tank_project/bin/libtank_race.so)" == "gdblood_background gdblood_dispatch gdblood_dispatch_tick gdblood_library_init tank_score " ]] ||
  fail "tank_race exports $(exports tank_project/bin/libtank_race.so)"
both="$(written space; written tank)"
gdblood/gdblood build --exports space_race
gdblood/gdblood build --exports tank_race
[[ "$(written space; written tank)" == "$both" ]] || fail "building one game wrote files of the other"
mkdir godot/tank
sed 's|/libspace_race|/tank/libspace_race|' godot/space_race.gdextension >godot/tank/tank_race.gdextension
mv tank_project/tank_race.gdextension "$work/"
expect_refusal "both have a library called libspace_race.debug.so, and an export has room for one" space_race
mv "$work/tank_race.gdextension" tank_project/
rm -r godot/tank
printf '\n/// @method\npriv fn Main.hidden(me: Main) {}\n' >> tank_race/main.blood
gdblood/gdblood build --exports space_race 2>"$work/log" || fail "a mistake in one game stopped the other"
grep -qxF "gdblood: tank_race has errors too. \`gdblood build tank_race\` shows them" "$work/log" || fail "the mistake was not reported"
if grep -q "tank_race/main.blood" "$work/log"; then fail "a build of one game shows the errors of the other"; fi
if gdblood/gdblood build tank_race 2>"$work/log"; then fail "built in spite of a mistake"; fi
grep -q "tank_race/main.blood:.*cannot be .priv." "$work/log" || fail "the mistake was not shown for its game"
if gdblood/gdblood generate 2>"$work/log"; then fail "generated in spite of a mistake"; fi
grep -q "tank_race/main.blood:.*cannot be .priv." "$work/log" || fail "\`generate\` does not show every mistake"
# The library that was built again names the source of the whole workspace, which has the mistake in it.
others() { grep -vF "$library "; }
[[ "$({ written space; written tank; } | others)" == "$(others <<<"$both")" ]] || fail "a mistake in one game changed files"
cp space_race/main.blood tank_race/
sed -i 's/space_race/tank_race/g' tank_race/main.blood
gdblood/gdblood generate
python3 "$ROOT/scripts/compare_lists_with_blood_map.py" . space_race tank_race
# Checking a clean game must never cache away an `edit` mistake in another game of the same workspace.
cp space_race/main.blood "$work/space_main.blood"
printf '\npub fn Main.clean_edit(me: Main) needs { gdblood.Godot } { me.edit() { mut s => s.clicks += 1 } }\n' >> space_race/main.blood
printf '\npub fn Main.bad_edit(me: Main) needs { gdblood.Godot } { me.edit() { mut s => gdblood.print_godot("${s.clicks}") } }\n' >> tank_race/main.blood
gdblood/gdblood check --quick space_race >"$work/log" 2>&1 || fail "clean game failed beside another game's edit mistake: $(cat "$work/log")"
if gdblood/gdblood check --quick tank_race >"$work/log" 2>&1; then fail "cached edit check of space_race masked mistake in tank_race: $(cat "$work/log")"; fi
grep -q "calls Godot inside \`edit\`" "$work/log" || fail "did not report edit mistake in tank_race: $(cat "$work/log")"
mv "$work/space_main.blood" space_race/main.blood
rm -r tank_race tank_race_rules tank_project space_race/scores.blood
sed -i '/"tank_race/d' workspace.blood
printf '%s\n' "$manifest" > space_race/package.blood
gdblood/gdblood build

echo "Errors name the author's line, and a generated file left behind does no harm"
printf '\n/// @method\npub fn Main.rank(me: Main, by: (bool, i64)) {}\n' >> "$source"
expect_refusal "space_race/main.blood:$(($(wc -l < "$source"))): error: Blood's message above is about \`Main.rank\`"
printf '%s\n' "$good" > "$source"
sed -i 's/pub clicks: i64 = 0/&\n    pub on: bool = false/' "$source"
expect_refusal "space_race/main.blood:$(grep -n "pub on:" "$source" | cut -d: -f1): error: every object of the class has a \`me.on\` already"
# An object may be freed at any moment, so no job can get at one, however deep it is hidden.
printf '%s\n' "$good" 'pub struct Hidden { pub nodes: Vec<Option<gdblood.Node2D>> }' '/// @background' 'pub fn work(hidden: Hidden) {}' > "$source"
expect_refusal "a job cannot have objects"
expect_refusal "space_race/main.blood:$(wc -l < "$source"): error: Blood's message above is about \`work\`"
# What a job makes ready for Godot is made on its thread too, and no scene can set such a value.
for_godot() { printf '%s\n' "$good" '/// @background' "pub fn work(id: i64) -> gdblood.GodotValue<$1> needs { gdblood.ForGodot } { gdblood.GodotValue.new($2) }" > "$source"; }
for_godot gdblood.Node 'gdblood.Node.from_id(id.to_u64())'
expect_refusal "a job cannot have objects"
for_godot 'Vec<gdblood.GodotValue<Vec<i64>>>' '[gdblood.GodotValue.new([id])]'
expect_refusal "One is enough"
printf '%s\n' "$good" > "$source"
sed -i 's/pub clicks: i64 = 0/&\n    @gdblood.Class(export) pub made: gdblood.GodotValue<Vec<i64>> = gdblood.GodotValue.none()/' "$source"
expect_refusal "neither a scene nor the inspector can set it"
sed -i 's/pub made: .*/pub made: Vec<gdblood.GodotValue<Vec<i64>>> = []/' "$source"
expect_refusal "neither a scene nor the inspector can set it"
# Nothing counts a job as a reader of a frozen value that it was not started with. So it can have no other, in its input or
# in the frozen value it shares, whatever that one hides in. The command finds one that is a field of the input's struct and
# writes how to lend it; Blood finds those further inside.
printf '%s\n' "$good" > "$source"
cat >> "$rules" <<'BLOOD'

pub struct Wrap<T> { pub value: T }
BLOOD
cat >> "$source" <<'BLOOD'

pub struct Scores { pub list: Vec<i64> }
pub enum Prize { None, Won(i64, gdblood.Frozen<Scores>) }
pub struct Hidden<T> { priv scores: Map<str, Option<gdblood.Frozen<T>>> }
pub struct Compared { pub scores: gdblood.Frozen<Scores> }
impl std.Eq for Prize { fn eq(_a: Prize, _b: Prize) -> bool { true } }
/// @background
pub fn frozen_plain(_x: Compared) {}
/// @background
pub fn frozen_in_struct(_x: Compared, move _times: i64) {}
BLOOD
expect_refusal "nothing would keep the value for it"
for place in plain in_struct; do
  grep -qF "pub fn frozen_$place(scores: Scores, " "$work/log" || fail "a job may read a frozen value that nobody counts: $place"
done
sed -i '/^\/\/\/ @background$/{N;/frozen_plain\|frozen_in_struct/d}' "$source"
cat >> "$source" <<'BLOOD'
/// @background
pub fn frozen_in_enum(_x: Prize) {}
/// @background
pub fn frozen_in_option(_x: Option<gdblood.Frozen<Scores>>) {}
/// @background
pub fn frozen_in_tuple(_x: (i64, gdblood.Frozen<Scores>)) {}
/// @background
pub fn frozen_in_wrap(_x: space_race_rules.Wrap<gdblood.Frozen<Scores>>) {}
/// @background
pub fn frozen_in_generic(_x: Hidden<Scores>) {}
/// @background
pub fn frozen_in_frozen(_x: Prize, move _times: i64) {}
BLOOD
expect_refusal "which the job would not keep alive"
for place in in_enum in_option in_tuple in_wrap in_generic in_frozen; do
  grep -qF "Blood's message above is about \`frozen_$place\`" "$work/log" || fail "a job may read a frozen value that nobody counts: $place"
done
printf '%s\n' "$good_rules" > "$rules"
printf '%s\n' "$good" > "$source"
sed -i 's/me\.button()/me.buton()/' "$source"
expect_refusal "no method \`.buton\`"
printf '%s\n' "$good" 'pub fn Main.set_clicks(me: Main) {}' \
  '/// @method' 'pub fn Main.start_again(me: Main) needs { gdblood.Godot } { me.set_clicks(0) }' > "$source"
expect_refusal "expected 1 argument, got 2"  # The author's own `set_clicks` is the only one.
printf '%s\n' "$good" > "$source"
cat >> "$source" <<'BLOOD'

pub trait Resettable { fn reset_all(mut s: Self) }
impl Resettable for Main.State { fn reset_all(mut s: Main.State) { s.button.set_text("0") } }
BLOOD
if gdblood/gdblood test >"$work/log" 2>&1; then fail "\`test\` passed in spite of Godot in a trait"; fi
grep -qF "space_race/main.blood:$(wc -l < "$source"): error: a method of the trait \`Resettable\` cannot use Godot" "$work/log" ||
  fail "\`test\` did not explain Blood's error: $(cat "$work/log")"
{
  printf '%s\n\npub fn Main.add_often(me: Main) needs { gdblood.Godot } {\n' "$good"
  for _ in {1..257}; do echo '    me.edit() { mut s => s.clicks += 1 }'; done
  echo '}'
} > "$source"
if gdblood/gdblood test >"$work/log" 2>&1; then fail "Blood takes more than 256 calls of \`edit\` now: change what gdblood says about it"; fi
grep -q "space_race/main.blood:[0-9]*: error: this function calls \`edit\` too often" "$work/log" ||
  fail "\`test\` did not explain the limit of \`edit\`: $(cat "$work/log")"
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

echo "The guide's lists of different objects and shared rules work in a game that lists only gdblood"
awk '/^## / { here = /^## Sharing behaviour between classes$/ } !here { next }
  /^```blood$/ { inside = 1; next } /^```$/ { inside = 0; print "" } inside' gdblood/docs/GETTING_STARTED.md > "$work/shared"
grep -q "gdblood.OneOf" "$work/shared" && grep -q "^impl Hittable for" "$work/shared" || fail "the guide to shared behaviour has other examples"
{
  printf '%s\n\n' "$good"
  cat "$work/shared"
  cat <<'BLOOD'
@derive(gdblood.Class)
pub struct Barrel.State { pub node: gdblood.Node2D, pub strength: i64 = 2 }

@derive(gdblood.Class)
pub struct Gate.State { pub node: gdblood.StaticBody2D }
pub fn Gate.hit(me: Gate, _power: i64) needs { gdblood.Godot } { me.node().hide() }

pub fn show_damage(node: gdblood.Node2D, share: f32) needs { gdblood.Godot } { node.set_scale(gdblood.Vector2 { x: share, y: 1.0 }) }

@derive(Copy, gdblood.OneOf)
pub enum Found { Wall(gdblood.StaticBody2D), Any(gdblood.Node) }

/// @method
pub fn Main.hit_all(me: Main) needs { gdblood.Godot } {
    for child in me.node().get_children() {
        if Target.of(child.as_object()) is .Some(target) { target.hit(1) }
        if Found.of(child.as_object()) is .Some(.Wall(wall)) { wall.hide() }
    }
}
BLOOD
} > "$source"
gdblood/gdblood test >"$work/log" 2>&1 && gdblood/gdblood build >"$work/log" 2>&1 || fail "the guide's shared behaviour does not work: $(cat "$work/log")"
if grep warning "$work/log"; then fail "warns about the guide's shared behaviour"; fi
printf '%s\n' "$good" > "$source"

echo "A rule that calls Godot is told where that belongs, before Blood advises \`needs\`"
refuse_in_rule() {
  sed -i "s/{ s.clicks += 1 }/{ $1 }/" "$source"
  local advice
  advice="space_race/main.blood:$(grep -nF "$1" "$source" | cut -d: -f1): error: \`Main.State.clicked\` only has the state \`s\`, and so neither Godot nor other objects"
  expect_refusal "$advice"
  [[ "$(grep -nF -m1 "$advice" "$work/log" | cut -d: -f1)" -lt "$(grep -n -m1 service_wiring "$work/log" | cut -d: -f1)" ]] ||
    fail "Blood's advice came first"
  if gdblood/gdblood test >"$work/log" 2>&1; then fail "tested in spite of a mistake in a rule"; fi
  grep -qF -- "$advice" "$work/log" || fail "\`test\` did not explain the error"
  printf '%s\n' "$good" > "$source"
}
refuse_in_rule "s.button.grab_focus()"
good_state="$good"
good="$(sed 's/pub clicks: i64 = 0/&\n    pub other: Main = Main.none()/' <<<"$good")"
printf '%s\n' "$good" > "$source"
refuse_in_rule "s.other.set_clicks(9)"
good="$good_state"
printf '%s\n' "$good" > "$source"

echo "A rule that uses a method of the object, or \`me\`, is told how a rule does it"
explain_in_rule() {
  sed -i "s/{ s.clicks += 1 }/{ $1 }/" "$source"
  expect_refusal "space_race/main.blood:$(grep -nF "$1" "$source" | cut -d: -f1): error: $2"
  printf '%s\n' "$good" > "$source"
}
explain_in_rule "s.set_clicks(3)" "\`s\` is the state, which has the fields themselves: write \`s.clicks = ..\`"
explain_in_rule "me.set_clicks(3)" "\`Main.State.clicked\` is a rule and has no \`me\`"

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
rules_manifest="$(cat space_race_rules/package.blood)"
printf 'Package { name: "space_race_rules" }\n' > space_race_rules/package.blood
gdblood/gdblood build >"$work/log" 2>&1 || fail "rules that cannot save their types stop a build"
grep -q "^space_race_rules/clicks.blood:[0-9]*: warning: .*start fresh after a live reload" "$work/log" || fail "did not say that a type of the rules starts fresh"
[[ ! -e "$written_rules/space_race_rules.Row_state.blood" ]] || fail "wrote code into rules that cannot have it"
mkdir helper
printf 'Package {\n    name: "helper"\n    deps: [Dep { name: "gdblood", allow_ffi: true }]\n}\n' > helper/package.blood
printf 'namespace helper\n\npub bundle Engine = { gdblood.Godot }\n' > helper/engine.blood
printf 'Package {\n    name: "space_race_rules"\n    deps: [Dep { name: "helper", allow_ffi: true }]\n}\n' > space_race_rules/package.blood
sed -i 's/"space_race_rules"/&\n        "helper"/' workspace.blood
expect_refusal "space_race_rules/package.blood does not list gdblood, so space_race_rules has to do without Godot, but its \`deps\` lead there: space_race_rules -> helper -> gdblood"
sed -i '/"helper"/d' workspace.blood
rm -r helper
printf '%s\n' "$rules_manifest" > space_race_rules/package.blood
cp "$rules" "$work/rules"
printf '\npub fn add_row(parent: gdblood.Node) needs { gdblood.Godot } { parent.add_child(gdblood.Node.new()) }\n' >> "$rules"
# A build only looks at what the game uses, and a test at everything.
if gdblood/gdblood test >"$work/log" 2>&1; then fail "the rules can call Godot"; fi
grep -qF "[check] rejected undeclared_dep: \`gdblood.Node\`" "$work/log" || fail "Blood gave another reason to refuse Godot in the rules"
grep -qF "fix: this package does without Godot" "$work/log" || fail "did not say how rules get by without Godot"
mv "$work/rules" "$rules"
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

echo "A game of an older gdblood is upgraded by one command, and by no other"
mkdir "$work/new"
cp workspace.blood space_race_rules/package.blood "$work/new/"
sed -i '/gdblood_state/d; s|^    members|    // Mine.\n&|' workspace.blood
printf 'Package { name: "space_race_rules" }\n' > space_race_rules/package.blood
printf '\npub struct Row { pub score: i64 = 0 }\n' >> "$rules"
sed -i 's/pub clicks: i64 = 0/&\n    pub best: Vec<space_race_rules.Row> = []/' "$source"
printf '\n// gdblood_sys.VariantType\npub fn is_nothing(kind: gdblood_sys.VariantType) -> bool { kind == .Nil }\n' >> "$source"
upgraded=(workspace.blood space_race_rules/package.blood "$source")
old="$(cat "${upgraded[@]}")"
expect_refusal "\`gdblood upgrade\` does it"
gdblood/gdblood upgrade --dry-run >"$work/log"
grep -q '^  [0-9]* + ".gdblood/engine/gdblood_state"$' "$work/log" || fail "did not show the line for workspace.blood"
[[ "$(cat "${upgraded[@]}")" == "$old" ]] || fail "\`upgrade --dry-run\` or a build changed a file"
gdblood/gdblood upgrade | tee "$work/log"
grep -q '^      because a class keeps `Row` of this package in its state' "$work/log" || fail "did not say why space_race_rules needs gdblood_state"
if grep -q "allow_ffi\|ffi:" "$work/log"; then fail "wrote a line for C that nothing asks for"; fi
diff <(cat "${upgraded[@]}") - <<<"$(sed -e 's|^\( *\)".gdblood/engine/gdblood_sys"$|&\n\1".gdblood/engine/gdblood_state"|' \
  -e 's/^Package { name: "space_race_rules"/&, deps: [Dep { name: "gdblood_state" }]/' -e 's/kind: gdblood_sys/kind: gdblood/' <<<"$old")" || fail "\`upgrade\` changed something else"
gdblood/gdblood upgrade | grep -qx "There is nothing to upgrade." || fail "a second \`upgrade\` found something"
gdblood/gdblood test >"$work/log" 2>&1 || fail "the game is not right after \`upgrade\`"
if grep "warning" "$work/log"; then fail "\`upgrade\` left something undone"; fi
printf 'Package {\n    name: "space_race_rules"\n    // My deps are nowhere.\n}\n' > space_race_rules/package.blood
if gdblood/gdblood upgrade >"$work/log" 2>&1; then fail "\`upgrade\` says that it could read an odd manifest"; fi
grep -q "space_race_rules/package.blood is not written in a way that \`upgrade\` can change" "$work/log" || fail "did not say what to do by hand"
cp "$work/new/workspace.blood" .
mv "$work/new/package.blood" space_race_rules/
printf '%s\n' "$good" > "$source"
printf '%s\n' "$good_rules" > "$rules"
gdblood/gdblood build
rm -rf "$written_rules"

echo "An edit inside a function leaves the generated files alone"
lists="$(stat -c '%Y %i' space_race/gdblood_generated/*)"
sed -i 's/Clicked once/Clicked one time/' "$rules"
gdblood/gdblood build
[[ "$(stat -c '%Y %i' space_race/gdblood_generated/*)" == "$lists" ]] || fail "the generated files were written again"

echo "An export gets a library made from the present source, and keeps one that is"
[[ -f godot/addons/gdblood/export_plugin.gd ]] || fail "\`new\` did not copy the plugin that builds in an export"
for_export="$work/for_export/libspace_race.so"
export_build() { "$game/gdblood/gdblood" build --to "$for_export" --in "$game/godot" "$@" >"$work/log" 2>&1; }
in_project() { stat -c '%n %i %Y' godot/bin/* godot/.godot/*; }
# The program itself, without the script that would build it again after a change.
ask_program() { GDBLOOD_FOLDER="$game/gdblood" "$game/gdblood/pkg/gdblood_cli/.gdblood/gdblood" library "$@"; }
# expect_answer CODE WORDS: what an export hears about the library, from the script and from the program.
expect_answer() {
  local code=0 program_code=0
  "$game/gdblood/scripts/library_source.sh" check "$game" "$game/$library_name" release >"$work/log" 2>&1 || code=$?
  ask_program check "$game" "$game/$library_name" release >"$work/program_log" 2>&1 || program_code=$?
  [[ "$program_code" == "$code" ]] && cmp "$work/log" "$work/program_log" || fail "the program answered $program_code: $(<"$work/program_log")"
  [[ "$code" == "$1" && "$(<"$work/log")" == *"$2"* ]] || fail "answered $code about the library, not $1 with: $2"
}
library_name="${library#"$game/"}"
gdblood/gdblood build --exports
expect_answer 0 ""
built="$(stat -c '%i' "$library")"
before_change="$(cat "$rules")"
(cd / && export_build) || fail "an export cannot build"
cmp "$for_export" "$library" || fail "an export gets another library than a build makes"
gdblood/gdblood build --exports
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
source_hash() {
  local hash
  hash="$(gdblood/scripts/library_source.sh hash .)"
  [[ "$(ask_program hash .)" == "$hash" ]] || fail "the program and library_source.sh count other files"
  echo "$hash"
}
# Files that one of the two could easily count in another way.
odd="space_race_rules/odd files"
mkdir -p "$odd/.hidden" "$odd/gdblood_generated" "$odd/a_project"
printf 'one\r\ntwo\rtwo\r\n\r' >"$odd/returns.blood"
printf 'one\r\n\0\r\n' >"$odd/zero.bin"
: >"$odd/empty"
for left_out in .hidden/a .b gdblood_generated/c a_project/project.godot a_project/d; do echo x >"$odd/$left_out"; done
ln -s returns.blood "$odd/link.blood"
echo x >"$odd-a"
echo x >"$odd.a"
source_hash >/dev/null
rm -r "$odd" "$odd-a" "$odd.a"
# `loaded` agrees between library_source.sh and `gdblood library loaded`.
loaded_code=0; program_loaded_code=0
gdblood/scripts/library_source.sh loaded "$library" "$$" >"$work/log" 2>&1 || loaded_code=$?
ask_program loaded "$library" "$$" >"$work/program_log" 2>&1 || program_loaded_code=$?
[[ "$program_loaded_code" == "$loaded_code" && "$loaded_code" == 3 ]] && cmp "$work/log" "$work/program_log" \
  || fail "loaded differed: script=$loaded_code program=$program_loaded_code ($(<"$work/program_log"))"
ask_program loaded "$library" "no-such-pid" >"$work/program_log" 2>&1 || fail "loaded with unreadable /proc failed"
with_engine="$(source_hash)"
echo '// A change.' >>.gdblood/engine/gdblood_sys/gdextension_dispatch.c
[[ "$(source_hash)" == "$with_engine" ]] || fail "took what a build writes for source"
cp -p gdblood/pkg/gdblood_sys/gdextension_dispatch.c "$work/dispatch.c"
echo '// A change.' >>gdblood/pkg/gdblood_sys/gdextension_dispatch.c
[[ "$(source_hash)" != "$with_engine" ]] || fail "an export would miss a change in gdblood"
cp -p "$work/dispatch.c" gdblood/pkg/gdblood_sys/gdextension_dispatch.c
rm -r .gdblood/engine
[[ "$(source_hash)" == "$with_engine" ]] || fail "a clone would not know its library"
expect_answer 0 ""

# A gdblood-owned library with a mismatched `.made-from` hash is recognized as OUTDATED (3) rather than NOT_OURS (4).
cp "$library" "$library.made-from" "$work/"
gdblood/scripts/library_source.sh note "$library" release "$(source_hash)" "$(sha256sum <"$debug_library" | cut -d ' ' -f 1)"
expect_answer 3 "missing or mismatched"
cp "$work/$(basename "$library").made-from" "$library.made-from"
expect_answer 0 ""
(BLOOD="$work/blood"; printf '#!/bin/sh\necho blood 99.0.0\n' >"$BLOOD"; chmod +x "$BLOOD"; export BLOOD; expect_answer 3 "made from other source")
# Only with our Blood: a trial with the newest one made another library than that one would.
if grep -qF "BLOOD_VERSION=\"$("${BLOOD:-blood}" --version | cut -d ' ' -f 1-2)\"" gdblood/scripts/library_source.sh; then (unset BLOOD; expect_answer 0 ""); fi
printf '\n// A change in gdblood.\n' >>gdblood/pkg/gdblood_sys/gdextension_dispatch.c
gdblood/gdblood build --exports
expect_answer 0 ""

cp "$library" "$library.made-from" "$work/"
cp "$debug_library" "$library"
expect_answer 3 "missing or mismatched"
cp "$work/$(basename "$library")" "$library"
expect_answer 0 ""
rm "$library.made-from"
expect_answer 3 "missing or mismatched"
# An unknown third-party binary without GDBLOOD_OWNED_LIBRARY_V1 is still refused as NOT_OURS (4).
printf 'third-party-library-bytes' >"$library"
expect_answer 4 "libspace_race.so.made-from"
cp "$work/$(basename "$library").made-from" "$library.made-from"
expect_answer 4 "may be old"
rm "$library.made-from" "$library"
export_build || fail "an export cannot build a library that is missing"
[[ ! -e "$library" ]] || fail "an export wrote into the project"
gdblood/gdblood build --exports
before_export="$(in_project)"
sed -i 's/Clicked one time/Clicked for an export/' "$rules"
export_build || fail "an export cannot build after a change"
grep -q "Clicked for an export" "$for_export" || fail "an export would get an outdated library"
if is_debug "$for_export"; then fail "an export gets a debug build"; fi
gdblood/scripts/library_source.sh check . "$for_export" release || fail "nothing says what the library of an export was made from"
export_build --debug && is_debug "$for_export" || fail "a debug export gets no debug build"
[[ "$(in_project)" == "$before_export" ]] || fail "an export changed the project"
BLOOD_CC="$(command -v clang)" gdblood/gdblood build --exports
expect_answer 0 ""
printf '\n// A change.\n' >> "$rules"
expect_answer 5 "built with BLOOD_CC=clang"
# A build leaves no outdated library that an export could ship, and an export does not make a plain one of it.
gdblood/gdblood build
[[ ! -e "$library" ]] || fail "an outdated library for exports is still there"
expect_answer 5 "built with BLOOD_CC=clang"
printf '%s\n' "$before_change" > "$rules"
gdblood/gdblood build --exports
expect_answer 0 ""
printf '\n// A change.\n' >> "$rules"
gdblood/gdblood build
[[ ! -e "$library" && ! -e "$library.made-from" ]] || fail "an outdated library for exports is still there"
printf '%s\n' "$before_change" > "$rules"
gdblood/gdblood build --exports

# As git writes a text on Windows.
sed -i 's/$/\r/' "$rules"
expect_answer 0 ""
printf '%s\n' "$before_change" > "$rules"

echo "Blood is found again without the PATH and the variable that named it"
env -u BLOOD PATH=/usr/bin:/bin gdblood/gdblood build --to "$for_export" || fail "forgot where Blood is"

touch godot/export_presets.cfg
sed -i.on '/^enabled=/d' godot/project.godot
rm godot/addons/gdblood/export_plugin.gd
rm "$library"
gdblood/gdblood build 2>&1 | tee "$work/log"
grep -q "turns on the plugin" "$work/log" || fail "did not say that the plugin is off"
[[ -f "$library" ]] || fail "without the plugin nothing makes the library of exports"
[[ -f godot/addons/gdblood/export_plugin.gd ]] || fail "did not bring the plugin back"
gdblood/gdblood upgrade >"$work/log" || fail "\`upgrade\` failed"
grep -q '^enabled=.*"res://addons/gdblood/plugin.cfg"' godot/project.godot || fail "\`upgrade\` did not turn the plugin on"
plugin=godot/addons/gdblood
echo "# Mine." >>$plugin/scene_guard.gd
rm $plugin/running_build.gd
gdblood/gdblood upgrade --dry-run >"$work/log" || fail "\`upgrade --dry-run\` failed"
grep -q "^$plugin/running_build.gd: new" "$work/log" || fail "did not name a new file of the plugin"
grep -q "^$plugin/scene_guard.gd: .*kept as $plugin/scene_guard.gd.old" "$work/log" || fail "did not name a changed file of the plugin"
[[ ! -e $plugin/running_build.gd && ! -e $plugin/scene_guard.gd.old ]] || fail "\`upgrade --dry-run\` wrote the plugin"
gdblood/gdblood upgrade >"$work/log" || fail "\`upgrade\` failed"
diff -r $plugin gdblood/starter/$plugin | grep -vx "Only in $plugin: .*" && fail "\`upgrade\` left an older plugin"
grep -qx "# Mine." $plugin/scene_guard.gd.old || fail "\`upgrade\` wrote over a changed file of the plugin"
rm $plugin/scene_guard.gd.old
gdblood/gdblood upgrade | grep -qx "There is nothing to upgrade." || fail "a second \`upgrade\` changed the plugin"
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
gdblood/gdblood build --exports 2>&1 | tee "$work/log"
# On GitHub `ld.lld` is there, and this notices when Blood no longer optimizes at link time.
linker="$(gdblood/scripts/lines-clang --gdblood-linker)"
if [[ "$linker" == fits || -n "${GITHUB_ACTIONS:-}" ]]; then
  if grep "runs slower than it could" "$work/log"; then fail "a release build without optimization at link time"; fi
else
  grep -q "runs slower than it could, because .*ld.lld" "$work/log" || fail "did not say that a release build lacks ld.lld"
fi
# Blood takes one with a version in its name before a plain one that would fit, and 23 before all others.
mkdir "$work/linkers"
linker_says() { printf '#!/bin/sh\necho "LLD %s (compatible with GNU linkers)"\n' "$1" >"$work/linkers/$2" && chmod +x "$work/linkers/$2"; }
linker_says 20.1.2 ld.lld
printf '#!/bin/sh\ncase "$1" in -dumpversion) echo 20.1.0 ;; *) echo "%s" ;; esac\n' "$work/linkers/ld.lld" >"$work/linkers/clang"
chmod +x "$work/linkers/clang"
about_linker() { PATH="$work/linkers:$PATH" GDBLOOD_LINES_CLANG="$work/linkers/clang" gdblood/scripts/lines-clang --gdblood-linker; }
linker_says 16.0.6 ld.lld-23
[[ "$(about_linker)" == "old 20 16" ]] || fail "takes a linker that is older than Clang: $(about_linker)"
linker_says 20.1.2 ld.lld-23
[[ "$(about_linker)" == fits ]] || fail "does not take a linker that fits: $(about_linker)"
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

fi
game_files() { cat "$source" godot/*.tscn godot/*.gd; }
expect_no_rename() {
  local before
  before="$(game_files)"
  if gdblood/gdblood rename "${@:2}" >"$work/log" 2>&1; then fail "renamed in spite of: $1"; fi
  grep -qF -- "$1" "$work/log" || fail "did not say: $1"
  [[ "$(game_files)" == "$before" ]] || fail "a refused \`rename\` changed a file"
  [[ ! -e .gdblood/rename ]] || fail "a refused \`rename\` left the copy it tried in"
}
if is_part commands; then
echo "A rule runs without Godot, and is compared with a commit and with results"
cp "$ROOT/examples/town_rules/walking.blood" space_race_rules/walking.blood
sed -i 's/^namespace .*/namespace space_race_rules/' space_race_rules/walking.blood
cat > space_race_rules/shelf.blood <<'EOF'
namespace space_race_rules

pub enum Size { Round(f64), Square { side: f32 }, Flat }

pub struct Label { pub text: Option<str>, pub at: (i64, f64) }

/// A field for each way in which a value is written.
pub struct Shelf {
    pub size: Size
    pub big: u64
    pub order: std.OrderedMap<str, i64>
    pub twice: Option<Option<i64>>
    pub long: Vec<f64>
    pub short: Vec<f64>
    pub rows: Vec<Vec<f32>>
    pub names: Map<str, f64>
    pub places: Map<(i64, i64), f64>
    pub kinds: Set<i64>
    pub label: Label
    pub labels: Vec<Label>
}

/// Everything that JSON or a float could lose. Each `which` changes one field by no more than that.
///
/// @command
pub fn shelf(which: i64 = 0) -> Shelf {
    let (nan, inf) = (std.f64.NAN, std.f64.INFINITY)
    let shelf = Shelf {
        size: .Round(if which == 1 { inf } else { nan })
        big: if which == 2 { 9007199254740992 } else { 9007199254740993 }
        order: std.OrderedMap.new()
        twice: if which == 4 { .None } else { .Some(.None) }
        long: Vec.filled<f64>(40, nan)
        short: [if which == 6 { 0.0 } else { -0.0 }]
        rows: [[], [if which == 7 { std.f32.INFINITY } else { std.f32.NAN }]]
        names: Map.new()
        places: Map.new()
        kinds: Set.new()
        label: Label { text: if which == 11 { .None } else { .Some("null") }, at: (1, 2.0) }
        labels: [Label { text: .None, at: (1, if which == 12 { inf } else { nan }) }]
    }
    for name in if which == 3 { ["b", "a"] } else { ["a", "b"] } { shelf.order.insert(name.clone(), 1) }
    if which == 5 { shelf.long[39] = inf }
    shelf.names.insert("a.b", if which == 8 { inf } else { nan })
    shelf.places.insert((1, 2), if which == 9 { inf } else { nan })
    let _ = shelf.kinds.insert(if which == 10 { 9007199254740992 } else { 9007199254740993 })
    shelf
}

@derive(std.Json)
pub enum Kind { Farm, Mill }

@derive(std.Json)
pub struct Cell { pub x: i64, pub y: i64 }

@derive(std.Json)
pub struct House { pub cell: Cell, pub kind: Kind }

/// The houses of one street, if it has any.
///
/// @command
pub fn street(count: i64) -> Option<Vec<House>> {
    if count == 0 { return .None }
    .Some([House { cell: Cell { x: i, y: count }, kind: if i % 2 == 0 { .Farm } else { .Mill } } for i in 0..count])
}

/// Changes nothing, so the compiler leaves out calls whose result nobody uses.
///
/// @command
pub fn roots(count: i64 = 300000) -> f64 {
    let sum: f64 = 0.0
    for i in 0..count { sum += (i.to_f64() + sum).sqrt() }
    sum
}

/// Those houses that are mills.
///
/// @command
pub fn mills(houses: Vec<House>) -> i64 {
    let count: i64 = 0
    for house in houses { if house.kind is .Mill { count += 1 } }
    count
}
EOF
git init -q
git add -A
git -c user.name=test -c user.email=test@example.com commit -qm "A town"
# expect_status STATUS TEXT ARGUMENTS...
expect_status() {
  local status=0
  gdblood/gdblood game "${@:3}" >"$work/log" 2>&1 </dev/null || status=$?
  [[ "$status" == "$1" ]] || fail "\`gdblood game ${*:3}\` ended with $status, not $1"
  grep -qF -- "$2" "$work/log" || fail "\`gdblood game ${*:3}\` did not say: $2"
}
expect_status 0 "homes 40 numbers" run found_town --people 40 --out towns
town=towns/found_town.found_town.json
gdblood/gdblood game profile walk "$town" --seconds 4 --pause 5 --json >"$work/profile.json" 2>"$work/log" || fail "\`gdblood game profile\` failed"
python3 - "$work/profile.json" <<'EOF' || fail "\`gdblood game profile\` does not see where the time goes"
import json, sys
profile = json.load(open(sys.argv[1]))
assert profile["pause_ms"] == 5 and profile["paused_seconds"]["middle"] > 0, profile
assert profile["seconds"]["low"] <= profile["seconds"]["middle"] <= profile["seconds"]["high"]
assert "walk" in [function["name"] for function in profile["functions"]], profile
assert any(site["file"].endswith("walking.blood") for site in profile["allocations"]), profile
EOF
gdblood/gdblood game profile roots --seconds 2 --pause 1 --json >"$work/profile.json" 2>"$work/log" || fail "\`gdblood game profile roots\` failed"
python3 - "$work/profile.json" <<'EOF' || fail "\`gdblood game profile\` measures calls that the compiler left out"
import json, sys
profile = json.load(open(sys.argv[1]))
assert min(profile["seconds"]["middle"], profile["paused_seconds"]["middle"]) > 0.0001, profile
EOF
# The program of the commit is the one that was just built here, whose lines name another folder.
echo '// A comment is another version.' >>space_race_rules/walking.blood
gdblood/gdblood game profile walk "$town" --seconds 4 --pause 0 --with HEAD --json >"$work/profile.json" 2>"$work/log" || [[ $? == 2 ]] || fail "\`gdblood game profile --with HEAD\` failed"
python3 - "$work/profile.json" <<'EOF' || fail "\`gdblood game profile --with HEAD\` does not find the functions of the commit"
import json, sys
profile = json.load(open(sys.argv[1]))
assert all(change["old_own_seconds"] > 0 for change in profile["changes"] if change["name"] == "walk"), profile
assert not profile["results_differ"], profile
EOF
git checkout -q space_race_rules/walking.blood
expect_status 0 "arrived 40" run walk "$town" --out results
# A 0 would pass for "at most so much memory".
for count in 8 9; do
  mapfile -t towns_named < <(for i in $(seq "$count"); do cp "$town" "towns/copy$i.json"; cp "${town%.json}.bin" "towns/copy$i.bin" 2>/dev/null || true; echo "towns/copy$i.json"; done)
  gdblood/gdblood game run walk "${towns_named[@]}" --json >"$work/runs.json" 2>"$work/log" || fail "$count cases did not run"
  python3 - "$work/runs.json" "$count" <<'EOF' || fail "\`--json\` has a wrong memory for $count cases"
import json, sys
found = [run["memory_bytes"] for run in json.load(open(sys.argv[1]))["runs"]]
assert len(found) == int(sys.argv[2]) and all(bytes is None if len(found) > 8 else bytes > 0 for bytes in found), found
EOF
done
expect_status 0 "memory: not measured, because more than 8 cases share a process" run walk "${towns_named[@]}" --out copies
gdblood/gdblood game run walk "${towns_named[@]}" --memory --json >"$work/runs.json" 2>"$work/log" || fail "9 cases with --memory did not run"
grep -q '"memory_bytes":[1-9]' "$work/runs.json" && ! grep -q '"memory_bytes":null' "$work/runs.json" || fail "\`--memory\` did not measure 9 cases"
expect_status 0 "memory: at most " compare walk "${towns_named[@]}" --with copies --memory
rm -r towns/copy* copies
expect_status 2 "nothing changed since" compare walk "$town"
expect_status 1 "tiles are not 60 times 3" run walk "$town" --set height=3
expect_status 2 "no field has that name" run walk "$town" --set hight=3
expect_status 2 "Did you mean \`walk\`" run wall "$town"

# The difference that happened first is named, wherever it is in the list.
sed -i 's/pub gap: f64 = 0.4$/pub gap: f64 = 0.5/' space_race_rules/walking.blood
expect_status 1 "the last commit (A town)" compare walk "$town"
grep -qE '^towns/.*json: times\[[0-9]+\] \(person [0-9]+, step [0-9]+\): [0-9.]+ -> [0-9.]+, and ' "$work/log" || fail "did not name the difference"
expect_status 1 "times[" compare walk "$town" --with results
expect_status 0 "same in arrived, lost: 1 case; not compared: ends," compare walk "$town" --only arrived,lost
expect_status 0 "numbers are not exact" compare walk "$town" --tolerance 1000
expect_status 2 "NOT COMPARED: there is no" compare walk "$town" --with towns
expect_status 2 "there is no \`arived\`" compare walk "$town" --only arived --only lost

# Nothing that differs is the same.
expect_status 0 "shelf: " run shelf --out results
expect_status 0 "same: 1 case" compare shelf --with results
which=0
for field in size.Round.0 big 'order\[0\]\[0\]' twice 'long\[39\]' 'short\[0\]' 'rows\[1\]\[0\]' names.a.b 'places\[0\]\[1\]' 'kinds\[0\]' label.text 'labels\[0\].at\[1\]'; do
  which=$((which + 1))
  name="${field%%[.\\]*}"
  for rule in "--only $name" "--skip long[0],short[1],labels[].text"; do
    # shellcheck disable=SC2086
    expect_status 1 " -> " compare shelf --with results --which $which $rule
    grep -qE "^shelf: $field( |:)" "$work/log" || fail "did not name $field as the difference with '$rule'"
  done
  expect_status 0 "not compared: $name" compare shelf --with results --which $which --skip "$name"
done
cat > space_race_rules/closed.blood <<'EOF'
namespace space_race_rules

@derive(std.Json)
pub struct Closed { priv weight: f64 }

/// @command
pub fn closed(weight: f64) -> Closed { Closed { weight } }
EOF
expect_status 2 "Write \`pub weight: f64\` in space_race_rules/closed.blood:4" run closed --weight 1
rm space_race_rules/closed.blood
# What a state has of the engine is named, for every field that has such a state.
cat > space_race/dock.blood <<'EOF'
namespace space_race.dock

@derive(gdblood.Class)
pub struct Dock.State { pub node: gdblood.Node, priv label: Option<gdblood.Label> = .None, pub ships: i64 = 2 }

pub struct Docks { pub north: Dock.State, pub south: Dock.State }

/// @command
pub fn docks(ships: i64) -> Docks {
    let south = Dock.State.blank()
    south.ships = ships
    Docks { north: Dock.State.blank(), south }
}
EOF
expect_status 0 'south {"ships":5}' run docks --ships 5 --out docks
expect_status 0 "not compared: north.node, north.label, south.node, south.label" compare docks --ships 5 --with docks
rm space_race/dock.blood
# Many cases in one file, with rows of numbers for structs.
python3 - <<'EOF'
import json
head = {"columns": {"house": {"names": ["cell.x", "cell.y", "kind"], "key": 2}}, "rows": {"want": "house"}, "values": {"kind": ["Farm", "Mill"]}, "maps": []}
def write(name, change):
    lines = [head]
    for case in range(200):
        rows = [[x, case % 5, x % 2] for x in range(case % 5)]
        if case == 137: change(rows)
        lines.append({"case": case, "input": {"count": case % 5}, "want": rows or None})
    open(name, "w").write("".join(json.dumps(line) + "\n" for line in lines))
write("streets.jsonl", lambda rows: None)
write("changed.jsonl", lambda rows: rows[1].__setitem__(2, 0))
write("unnamed.jsonl", lambda rows: rows[1].__setitem__(2, 2))
EOF
expect_status 0 "same: 200 cases" compare street streets.jsonl
expect_status 1 'changed.jsonl:137: result[1].kind (cell.x 1, cell.y 2): "Farm" -> "Mill"' compare street changed.jsonl
expect_status 0 "same: 1 case" compare street changed.jsonl:136
sed 's/{"case": /{"town": "towns\/none", "case": /' streets.jsonl > towns.jsonl
expect_status 0 "\`street\` does not take one" compare street towns.jsonl
sed 's/{"case": 137,/{"case": 137, "marks": {"order_may_differ": true, "seen": false},/' changed.jsonl > marked.jsonl
expect_status 1 "  marked: order may differ" compare street marked.jsonl
expect_status 2 "has no name for it" compare street unnamed.jsonl
sed '/"case": 137,/s/\[\[0, /[[-0, /' streets.jsonl > minus.jsonl
expect_status 1 "minus.jsonl:137: " compare street minus.jsonl
sed '/"case": 137,/s/\[0, 2, 0\]/{"a": 0, "b": 2, "c": 0}/' streets.jsonl > object.jsonl
expect_status 2 "a row has to be a list" compare street object.jsonl
sed '1s/"kind": \["Farm", "Mill"\]/"kind": []/' streets.jsonl > nameless.jsonl
expect_status 2 "has no name for it" compare street nameless.jsonl
sed '/"case": 137,/s/, \[1, 2, 1\]//' streets.jsonl > fewer.jsonl
expect_status 1 "the length of result" compare street fewer.jsonl --skip 'result[1]'
expect_status 0 "same: 200 cases; not compared: result[].kind" compare street changed.jsonl --skip 'result[].kind'
expect_status 0 "nothing there" compare street streets.jsonl --only 'result[].kind'
sed 's/"input": {/"count": 1, "input": {/' streets.jsonl > twice.jsonl
expect_status 2 "\`count\` is there twice" compare street twice.jsonl:3
cp towns/found_town.found_town.bin streets.bin
expect_status 2 "that no line mentions" compare street streets.jsonl
expect_status 0 "same: 1 case" compare street streets.jsonl:136
rm streets.bin
expect_status 2 "there is no \`result[].roof\` to compare or to skip" compare street streets.jsonl --skip 'result[].roof'
expect_status 2 "there is no case after" compare street streets.jsonl:
python3 - <<'EOF'
import json
columns = {"names": ["cell.x", "cell.y", "kind"], "key": 2}
def write(name, columns):
    lines = [{"columns": {"house": columns}, "rows": {"input.houses": "house"}, "values": {"kind": ["Farm", "Mill"]}}]
    lines += [{"case": n, "input": {"houses": [[x, 0, x % 2] for x in range(n)]}, "want": n // 2} for n in range(5)]
    open(name, "w").write("".join(json.dumps(line) + "\n" for line in lines))
write("mills.jsonl", columns)
write("other.jsonl", {"names": ["cell.x", "cell.y", "sort"], "key": 2})
EOF
expect_status 0 "same: 5 cases" compare mills mills.jsonl
expect_status 2 'the column `sort` is no field' compare mills other.jsonl
cp streets.jsonl streets_2.jsonl
expect_status 2 "streets.jsonl is not among" compare street streets_2.jsonl
cp streets_2.jsonl streets_02.jsonl
expect_status 2 "streets_02.jsonl is part 2 of streets.jsonl" compare street streets_02.jsonl
rm streets_02.jsonl
cp streets.jsonl streets_3.jsonl
sed -i 's/{"case": /{"case": 3000/' streets_3.jsonl
mv streets_2.jsonl away.jsonl
expect_status 2 "streets_2.jsonl is not among" compare street streets.jsonl streets_3.jsonl
mv away.jsonl streets_2.jsonl
rm streets_3.jsonl
expect_status 2 "streets_2.jsonl goes on where" compare street streets.jsonl
expect_status 2 "are no parts of one recording" compare street streets.jsonl streets_2.jsonl
sed -i 's/{"case": /{"case": 1000/' streets_2.jsonl
expect_status 0 "how many \`parts\`" compare street streets.jsonl streets_2.jsonl
sed -i '1s/"maps"/"parts": 3, "recording": "May", "maps"/' streets_2.jsonl
expect_status 2 "are parts of two recordings" compare street streets.jsonl streets_2.jsonl
sed -i '1s/"recording": "May", //' streets_2.jsonl
expect_status 2 "streets_3.jsonl is not among" compare street streets.jsonl streets_2.jsonl
sed '1s/"maps"/"cases": 200, "maps"/; 50d' streets.jsonl > short.jsonl
expect_status 2 "has 199 cases, and its first line says 200" compare street short.jsonl
cat > space_race_rules/keys.blood <<'EOF'
namespace space_race_rules

/// @command
pub fn key(row: i64) -> u32 fails { gdblood_state.DoesNotFit } { gdblood_state.fit_u32(row)? << 5 }

/// @command
pub fn sure_key(row: i64) -> u32 { gdblood_state.must_fit_u32(row) << 5 }

pub struct Crate { pub row: i64 }

pub fn Crate.sure_key(crate: Crate) -> u32 {
    let row = crate.row
    gdblood_state.must_fit_u32(row)
}
EOF
expect_status 0 "160" run key --row 5
expect_status 1 "-2 does not fit, only whole numbers from 0 to 4294967295 do" run key --row -2
expect_status 1 "got a number that does not fit" run sure_key --row -2
cat "$work/log"
cat > space_race_rules/key_tests.blood <<'EOF'
namespace space_race_rules

test "a key below 0" {
    assert sure_key(5) == 160
    assert sure_key(-2) == 0
}

test "a book that is not there" {
    let books: Vec<i64> = []
    assert books[3] == 0
}

test "a crate below 0" { assert Crate { row: -3 }.sure_key() == 0 }
EOF
gdblood/gdblood test >"$work/log" 2>&1 && fail "a test with a number that does not fit passed"
grep -q 'space_race_rules/keys.blood:13: -3 does not fit.* in space_race_rules.Crate.sure_key' "$work/log" || fail "\`gdblood test\` does not say where a method stopped"
grep -q 'key_tests.blood:[0-9:]*:* *index 3 out of bounds' "$work/log" || fail "\`gdblood test\` lost the message of another mistake"
grep -Eq 'space_race_rules/keys.blood:7: -2 does not fit, only whole numbers from 0 to 4294967295 do .`must_fit_u32` in space_race_rules.sure_key' "$work/log" || fail "\`gdblood test\` does not say which number does not fit"
rm space_race_rules/key_tests.blood
rm space_race_rules/keys.blood
printf '\0' | dd of=results/found_town.found_town.walk.bin bs=1 seek=9 conv=notrunc status=none
printf 'x' | dd of=results/found_town.found_town.walk.bin bs=1 seek=8 conv=notrunc status=none
expect_status 2 "the checksum of the list" compare walk "$town" --with results
git diff --quiet HEAD -- space_race || fail "comparing changed the author's files"
expect_status 0 "" clean

fi
if is_part rename; then
echo "A class that is renamed names the scenes that still have the old one"
printf '[gd_scene format=3]\n\n[node name="Old" type="Main"]\n' > godot/old.tscn
sed -i 's/Main/PressCounter/g' "$source"
gdblood/gdblood generate 2>"$work/log"
grep -q '^godot/old.tscn:3: warning: this file has a `Main`' "$work/log" && grep -q '^  fix: .* run `gdblood rename Main PressCounter`' "$work/log" ||
  fail "did not name the scene and the command: $(cat "$work/log")"
gdblood/gdblood generate 2>"$work/log"
grep -q 'run `gdblood rename Main PressCounter`' "$work/log" || fail "only the first build named the scene"
printf 'RSRC Main ' > godot/skin.material
gdblood/gdblood generate 2>"$work/log"
grep -A1 '^godot/skin.material:1: warning: this binary file has the name `Main`' "$work/log" | grep -q '^  fix: .* `gdblood rename Main PressCounter`' ||
  fail "did not name the binary resource: $(cat "$work/log")"
rm godot/skin.material

echo "\`rename\` changes the code, the scenes and the scripts together, or nothing"
printf 'extends Node\n# Not PressCounter\nvar counter := PressCounter.new()\n' > godot/counter.gd
printf 'extends Node\nvar counter: Main\n' > godot/old.gd
expect_no_rename "commit your files to git first" Main PressCounter
git init -q
git add -A
git -c user.name=test -c user.email=test@example.com commit -qm "A game"
gdblood/gdblood rename Main PressCounter
grep -q 'type="PressCounter"' godot/old.tscn && grep -q 'type="PressCounter"' godot/main.tscn && grep -q 'counter: PressCounter' godot/old.gd ||
  fail "did not finish what was renamed by hand"
expect_no_rename "commit these files to git first" PressCounter Main
git -c user.name=test -c user.email=test@example.com commit -qam "Renamed"
expect_no_rename "Godot has a class \`Button\` of its own" PressCounter Button
expect_no_rename "Godot has a type \`Color\` of its own" PressCounter Color
expect_no_rename "there is no class \`Nobody\`" Nobody Somebody
printf 'RSRC PressCounter ' > godot/panel.scn
expect_no_rename "godot/panel.scn" PressCounter Main
mv godot/panel.scn godot/skin.material
expect_no_rename "godot/skin.material" PressCounter Main
rm godot/skin.material
mkdir "$work/elsewhere"
printf '[gd_scene format=3]\n\n[node name="Far" type="PressCounter"]\n' > "$work/elsewhere/far.tscn"
ln -s "$work/elsewhere" godot/elsewhere
expect_no_rename "godot/elsewhere/far.tscn is " PressCounter Main
rm godot/elsewhere
mkdir parts
printf '[gd_scene format=3]\n\n[node name="Near" type="PressCounter"]\n\n[node name="Button" type="Button" parent="."]\n' > parts/near.tscn
chmod 755 parts/near.tscn
ln -s ../parts godot/parts
ln -s .. godot/parts/round
git add -A
git -c user.name=test -c user.email=test@example.com commit -qm "Links"
printf '[gd_resource type="PressCounter" format=3]\n\n[resource]\n' > godot/look.theme
git add -A
git -c user.name=test -c user.email=test@example.com commit -qm "Another ending"
if [[ "$(id -u)" != 0 ]]; then
  # The file in this folder is the last to be written, after others that have to be put back.
  chmod 555 parts
  expect_no_rename "nothing was renamed: " PressCounter Main
  chmod 755 parts
  [[ -z "$(git status --porcelain)" ]] || fail "a rename that could not write left changes: $(git status --porcelain)"
fi
if [[ "$(id -u)" != 0 ]]; then
  # A build leaves out a folder that it cannot read. A rename would miss the scenes in it.
  mkdir godot/shut
  chmod 000 godot/shut
  expect_no_rename "godot/shut" PressCounter Main
  rmdir godot/shut
fi
mkdir .gdblood/rename
echo mine >.gdblood/rename/mine.blood
if gdblood/gdblood rename PressCounter Main >"$work/log" 2>&1; then fail "\`rename\` took a folder that is not its own"; fi
grep -q "nothing shows that gdblood made" "$work/log" && [[ "$(<.gdblood/rename/mine.blood)" == mine ]] || fail "\`rename\` deleted a folder that is not its own"
rm -r .gdblood/rename
before="$(game_files)"
gdblood/gdblood rename PressCounter Main --dry-run >"$work/log" 2>&1
[[ "$(game_files)" == "$before" ]] || fail "\`--dry-run\` changed a file"
grep -qF '+ var counter := Main.new()' "$work/log" || fail "\`--dry-run\` did not show a changed line"
gdblood/gdblood rename PressCounter Main >"$work/log" 2>&1
[[ "$(cat "$source")" == "$good" ]] || fail "\`rename\` left the source different: $(diff <(printf '%s\n' "$good") "$source")"
grep -q 'type="Main"' parts/near.tscn && [[ -x parts/near.tscn && -L godot/parts ]] || fail "did not rename behind a link"
grep -q 'type="Main"' godot/look.theme || fail "did not rename in a text resource with another ending"
grep -qF 'godot/counter.gd:2: # Not PressCounter' "$work/log" || fail "did not list a comment"
git -c user.name=test -c user.email=test@example.com commit -qam "Back again"
# With what gdblood writes for a type inside the class, and another class that has a method of the same name.
cat > space_race/ship.blood <<'SHIP'
namespace space_race

pub struct Ship.Dent { pub depth: i64 = 0, pub cause: Ship.Cause = .Rock }
pub enum Ship.Cause { Rock, Ship }

@derive(gdblood.Class)
pub struct Ship.State {
    pub node: gdblood.Node
    @gdblood.Class(export) pub fuel: i64 = 3
    pub dents: Vec<Ship.Dent> = []
    pub tank: Tank = Tank.none()
}

@derive(gdblood.Class)
pub struct Tank.State {
    pub node: gdblood.Node
    pub fuel: i64 = 3
}

pub fn Ship.fill(me: Ship) needs { gdblood.Godot } {
    me.push_dents(Ship.Dent { depth: 1 })
    me.set_fuel(me.fuel() + me.tank().fuel())
}

pub trait Burns { fn burn(mut s: Self, much: i64) }
impl Burns for Ship.State { fn burn(mut s: Ship.State, much: i64) { s.fuel -= much } }

/// @method
pub fn Ship.State.sail(mut s: Ship.State, far: i64) {
    s.burn(far)
    if s.fuel < 0 { s.fuel = 0 }
}

/// @property
pub fn Ship.State.get_share(s: Ship.State) -> f64 { s.fuel.to_f64() / 3.0 }
pub fn Ship.State.set_share(mut s: Ship.State, share: f64) { s.fuel = (share * 3.0).to_i64() }

pub fn Ship.changed(_me: Ship, s: Ship.State, was: Option<view Ship.State>) needs { gdblood.Godot } {
    let burnt = if was is .Some(old) { old.fuel - s.fuel } else { 0 }
    gdblood.print([.Int(burnt)])
}

test "a ship burns its fuel" {
    let ship = Ship.State.blank()
    ship.sail(1)
    assert ship.fuel == 2 && ship.get_share() > 0.6
    ship.sail(9)
    assert ship.fuel == 0
}
SHIP
printf '[gd_scene format=3]\n\n[node name="Ship" type="Ship"]\nfuel = 5\nshare = 0.5\n' >godot/ship.tscn
gdblood/gdblood test 2>"$work/log" || fail "the ships do not work before the rename: $(cat "$work/log")"
if grep -q 'godot/ship.tscn' "$work/log"; then fail "warned of a property whose getter is a rule"; fi
git add -A
git -c user.name=test -c user.email=test@example.com commit -qm "Ships"
gdblood/gdblood rename Ship Boat
git -c user.name=test -c user.email=test@example.com commit -qam "Boats"
gdblood/gdblood rename Boat.fuel Boat.petrol
grep -qF 'me.set_petrol(me.petrol() + me.tank().fuel())' space_race/ship.blood && ! grep -q 'Ship\.\|: Ship' space_race/ship.blood || fail "did not rename a class with types of its own: $(cat space_race/ship.blood)"
# In rules, in `changed`, in a trait for the state and in a test.
for line in 'mut s: Boat.State, much: i64) { s.petrol -= much }' 'if s.petrol < 0 { s.petrol = 0 }' 'old.petrol - s.petrol' 'let ship = Boat.State.blank()' 'assert ship.petrol == 0'; do
  grep -qF "$line" space_race/ship.blood || fail "did not rename \`$line\`: $(cat space_race/ship.blood)"
done
grep -qx 'petrol = 5' godot/ship.tscn || fail "did not rename the value of a field that rules use"
gdblood/gdblood test 2>"$work/log" || fail "the boats do not work after the rename: $(cat "$work/log")"
expect_no_rename "\`share\` is a property with functions of yours" Boat.share Boat.part
sed -i 's/_share/_part/g' space_race/ship.blood
git -c user.name=test -c user.email=test@example.com commit -qam "Its functions renamed by hand"
gdblood/gdblood rename Boat.share Boat.part
grep -qx 'part = 0.5' godot/ship.tscn || fail "did not finish a property whose getter is a rule"
rm space_race/ship.blood godot/ship.tscn
gdblood/gdblood generate
git add -A
git -c user.name=test -c user.email=test@example.com commit -qm "No ships"

echo "A \`rename\` that is killed is finished by the same command, with what was written since"
mkdir godot/many
for i in $(seq 400); do printf '[gd_scene format=3]\n\n[node name="N" type="Main"]\n' > "godot/many/$i.tscn"; done
git add -A
git -c user.name=test -c user.email=test@example.com commit -qm "Many scenes"
changed_scenes() { grep -rl 'type="PressCounter"' godot/many | wc -l; }
# In a group of its own, since a rename has children.
setsid gdblood/gdblood rename Main PressCounter >"$work/log" 2>&1 &
renaming=$!
# Without a pause: a fast computer writes all 400 within a tenth of a second.
begin=$SECONDS
until [[ -e .gdblood/unfinished_rename.json && "$(changed_scenes)" -gt 20 ]]; do
  ((SECONDS - begin < 60)) || fail "the rename did not begin to write"
  kill -0 "$renaming" 2>/dev/null || fail "the rename ended before it was seen to write"
done
kill -9 -- "-$renaming"
wait "$renaming" || true
[[ "$(changed_scenes)" -lt 400 ]] || fail "the rename was done before it could be killed"
echo "killed with $(changed_scenes) of 400 scenes renamed"
if grep -L --exclude='.*' '^\[node name="N" type="[A-Za-z]*"\]$' -r godot/many | grep .; then fail "left a scene cut off"; fi
cp .gdblood/unfinished_rename.json "$work/unfinished.json"
# A file that the killed run was about to move into place, and one that is not ours.
run="$(grep -o '"runs":\[[0-9]*' .gdblood/unfinished_rename.json | grep -o '[0-9]*$')"
printf 'half' > "godot/many/.1.tscn.blood-tmp-$run-0"
printf 'mine' > "godot/many/.1.tscn.blood-tmp-1$run-0"
expect_refusal "Finish it with \`gdblood rename Main PressCounter\`"
expect_no_rename "Finish it first with \`gdblood rename Main PressCounter\`" PressCounter Other
if grep -q 'git restore' "$work/log"; then fail "told the author to throw work away"; fi
# The author goes on, in a file with the new name, in one that may have either, and in one that is new; and commits it all.
printf '\npub fn after_the_kill() -> i64 { 1 }\n// Main again\n' >> "$source"
for i in 1 400; do printf '\n[node name="Mine" type="Label" parent="."]\ntext = "mine"\n' >> "godot/many/$i.tscn"; done
printf '[gd_scene format=3]\n\n[node name="New" type="Main"]\n' > godot/many/new.tscn
git add -A
git -c user.name=test -c user.email=test@example.com commit -qm "Half of it"
printf 'RSRC Main ' > godot/skin.material
expect_no_rename "the rename is still not finished: these binary files have the name \`Main\`" Main PressCounter
grep -qF 'run `gdblood rename Main PressCounter` again' "$work/log" && grep -qF 'godot/skin.material' "$work/log" || fail "named no way out: $(cat "$work/log")"
if grep -q 'nothing was renamed' "$work/log"; then fail "denied what the killed run had done"; fi
rm godot/skin.material
mv godot moved
gdblood/gdblood rename Main PressCounter --dry-run >"$work/log" 2>&1 || fail "did not follow the moved project: $(cat "$work/log")"
grep -qF 'the Godot project in godot is gone. Going on in moved' "$work/log" && grep -q '^moved/many/new.tscn: 1 line' "$work/log" || fail "did not plan for the moved project: $(cat "$work/log")"
mv moved "$work/away"
gdblood/gdblood rename Main PressCounter --dry-run >"$work/log" 2>&1 || fail "did not go on without the project: $(cat "$work/log")"
grep -qF 'run `gdblood rename Main PressCounter` once more' "$work/log" || fail "did not say what to do if the project comes back"
mv "$work/away" godot
before="$(game_files)"
gdblood/gdblood rename Main PressCounter --dry-run >"$work/log" 2>&1
[[ "$(game_files)" == "$before" && -e .gdblood/unfinished_rename.json ]] || fail "\`--dry-run\` went on with a rename"
gdblood/gdblood rename Main PressCounter >"$work/log" 2>&1
[[ "$(changed_scenes)" == 401 && ! -e .gdblood/unfinished_rename.json ]] || fail "did not finish the rename"
grep -q 'fn after_the_kill' "$source" && grep -q 'text = "mine"' godot/many/1.tscn && grep -q 'text = "mine"' godot/many/400.tscn || fail "lost what the author wrote"
grep -qF '// Main again' "$work/log" || fail "did not list the author's new line with the old name"
[[ "$(find godot/many -name '.*')" == "godot/many/.1.tscn.blood-tmp-1$run-0" ]] || fail "wrong temporary files removed"
gdblood/gdblood test
# The code itself was only half renamed, and has been worked on.
sed -i '1,15s/PressCounter/Main/g; s/fn after_the_kill/fn after_two_kills/' "$source"
cp "$work/unfinished.json" .gdblood/unfinished_rename.json
gdblood/gdblood rename Main PressCounter >"$work/log" 2>&1
[[ "$(grep -v '^//' "$source" | grep -c Main)" == 0 ]] && grep -q 'fn after_two_kills' "$source" || fail "did not finish the code"
gdblood/gdblood test
git add -A
git -c user.name=test -c user.email=test@example.com commit -qm "All of it"
gdblood/gdblood rename PressCounter Main >"$work/log" 2>&1
rm -r godot/many
printf '%s\n' "$good" > "$source"
git add -A
git -c user.name=test -c user.email=test@example.com commit -qm "Back once more"

fi
if is_part values; then
if [[ "$wanted" == values ]]; then
  # What `rename` leaves here.
  printf '[gd_scene format=3]\n\n[node name="Old" type="Main"]\n' > godot/old.tscn
  printf 'extends Node\nvar counter: Main\n' > godot/old.gd
  git init -q
  git add -A
  git -c user.name=test -c user.email=test@example.com commit -qm "Before"
fi
echo "A value that no field takes is a warning, also in a fresh clone"
sed -i 's/    pub clicks: /    @gdblood.Class(export) pub clicks: /' "$source"
printf 'clicks = "three"\nhealth = 3\nmetadata/health = 3\ntheme_override_colors/font_color = Color(1, 1, 1, 1)\n' >> godot/old.tscn
rm .gdblood/names.tsv
gdblood/gdblood generate 2>"$work/log"
grep -q '^godot/old.tscn:4: warning: this value does not fit `Main.clicks`, which is a `i64`' "$work/log" || fail "did not name the value of another type"
grep -A1 '^godot/old.tscn:5: warning: `Main` has no property `health`' "$work/log" | grep -q '^  fix: .* run `gdblood rename Main.health Main.NEW_NAME`' || fail "did not name the value without a field"
[[ "$(grep -c '^godot/old.tscn:.*: warning: .*\(value\|property\)' "$work/log")" == 2 ]] || fail "warned of other values"
cp godot/old.tscn "$work/old.tscn"
printf 'script = ExtResource("1")\n' >> godot/old.tscn
gdblood/gdblood generate 2>"$work/log"
# Known from the last build, or not: only one of them is certain.
printf 'mana = 3\n' >> godot/old.tscn
gdblood/gdblood generate 2>"$work/log"
grep -A1 'no property `mana`' "$work/log" >"$work/note" || fail "did not mention a value that a script may take"
grep -q '^godot/old.tscn:9: note: .*the object has a script' "$work/note" || fail "did not say why it is not certain: $(cat "$work/note")"
if grep -q 'delete' "$work/note"; then fail "told the author to delete a value that may be in use"; fi
printf 'extends Node\n@export var mana := 1\n' > godot/mage.gd
gdblood/gdblood generate 2>"$work/log"
if grep -q '`mana`' "$work/log"; then fail "doubted a value that a script has a variable for"; fi
rm godot/mage.gd
cp "$work/old.tscn" godot/old.tscn
sed -i '/^clicks\|^health\|^metadata\|^theme_/d' godot/old.tscn
printf 'clicks = 3\n' >> godot/old.tscn
git -c user.name=test -c user.email=test@example.com commit -qam "An exported field"
expect_no_rename "every object of the class has a \`me.on\` already" Main.clicks Main.on
expect_no_rename "Godot's \`Control\` has a \`theme\` already" Main.clicks Main.theme
expect_no_rename "a field stays in its class" Main.clicks PressCounter.count
gdblood/gdblood rename Main.clicks Main.count
grep -qF '{ s.count += 1 }' "$source" && grep -qF 'click_text(s.count)' "$source" && grep -qx 'count = 3' godot/old.tscn || fail "did not rename the field"
git -c user.name=test -c user.email=test@example.com commit -qam "A renamed field"
sed -i 's/pub count: /pub total: /; s/s\.count/s.total/g' "$source"
for _ in 1 2; do
  gdblood/gdblood generate 2>"$work/log"
  grep -A1 '^godot/old.tscn:4: warning: `Main` has no property `count`' "$work/log" | grep -q '^  fix: .* run `gdblood rename Main.count Main.total`' ||
    fail "did not name the value of a field renamed by hand: $(cat "$work/log")"
done
gdblood/gdblood rename Main.count Main.total
grep -qx 'total = 3' godot/old.tscn || fail "did not finish the field renamed by hand"
sed -i 's/@gdblood.Class(export) pub total: /pub total: /' "$source"
printf '\n/// @property\npub fn Main.get_sum(me: Main) -> i64 needs { gdblood.Godot } { me.total() }\npub fn Main.set_sum(me: Main, value: i64) needs { gdblood.Godot } { me.set_total(value) }\n' >> "$source"
expect_no_rename "Rename \`get_sum\` and \`set_sum\` in the code" Main.sum Main.total
git -c user.name=test -c user.email=test@example.com commit -qam "A property"
gdblood/gdblood rename Main.total Main.sum 2>"$work/log" && fail "renamed a field to a property that is there" || true
sed -i 's/pub total: /pub clicks: /; s/total/clicks/g' "$source"
gdblood/gdblood rename Main.total Main.sum
grep -qx 'sum = 3' godot/old.tscn || fail "did not rename the value for a property"
sed -n '/^\[node name="Box"/,$ { /^$/! p }' godot/main.tscn >> godot/old.tscn
gdblood/gdblood generate 2>"$work/log"
if grep -q warning "$work/log"; then fail "still warns: $(cat "$work/log")"; fi
gdblood/gdblood test
printf '%s\n' "$good" > "$source"
gdblood/gdblood build
rm -rf .git parts godot/look.theme godot/parts godot/old.tscn godot/old.gd godot/counter.gd

fi
if is_part watch; then
echo "A path that a scene lacks is a warning, in a build and in a test"
sed -i 's/pub clicks: i64 = 0/&\n    @gdblood.Class(node: "Panel\/Baar") pub bar: gdblood.Label/' "$source"
line="$(grep -n Baar "$source" | cut -d: -f1)"
scene="$(cat godot/main.tscn)"
root="$(grep -n 'type="Main"' godot/main.tscn | cut -d: -f1)"
printf '\n[node name="Panel" type="Panel" parent="."]\n\n[node name="Bar" type="Label" parent="Panel"]\n' >> godot/main.tscn
gdblood/gdblood build 2>"$work/log" || fail "a path stopped the build"
says="space_race/main.blood:$line: warning: \`bar\` needs a Label at \`Panel/Baar\`, but at build time, in godot/main.tscn:$root, \`Panel\` has no \`Baar\`, only \`Bar\`"
grep -qF "$says" "$work/log" || fail "did not say: $says"
gdblood/gdblood test >"$work/log" 2>&1 || fail "a path that code may add stopped \`test\`"
grep -qF "$says" "$work/log" || fail "\`test\` did not say: $says"
sed -i 's/Baar/Bar/' "$source"
gdblood/gdblood test
printf '%s\n' "$scene" > godot/main.tscn
printf '%s\n' "$good" > "$source"

echo "each Godot has its own cache, and Blood keeps its usual one"
for name in one two; do
  printf '#!/usr/bin/env bash\necho "$XDG_CACHE_HOME"\n' > "$work/godot_$name"
  chmod +x "$work/godot_$name"
  GODOT="$work/godot_$name" gdblood/gdblood run 2>/dev/null | tail -1 > "$work/cache_$name"
  grep -q "/gdblood/godot-[0-9]*$" "$work/cache_$name" || fail "Godot got the cache folder $(cat "$work/cache_$name")"
done
if cmp -s "$work/cache_one" "$work/cache_two"; then fail "two Godots share a cache folder"; fi
[[ "$(GODOT_CACHE="$work/mine" GODOT="$work/godot_one" gdblood/gdblood run 2>/dev/null | tail -1)" == "$work/mine" ]] ||
  fail "GODOT_CACHE has no effect"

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
# So that the good code below is not what the first game has.
sed -i 's/Clicked once/Clicked another time/' "$rules"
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
{ printf '%s\n' "$good"; printf '\n/// @method\npub fn Main.first(me: Main) {}\n'; } > "$source"
sleep 0.4
printf '\n/// @method\npub fn Main.written_later(me: Main) {}\n' >> "$source"
in_library() { grep -q "$1" "$debug_library"; }
wait_until "watch missed the second half of a file" grep -q Main.written_later space_race/gdblood_generated/space_race.Main_members.blood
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
if [[ " \$* " == *" build "* && ! -e "$work/changed" ]]; then
  touch "$work/changed"
  printf '\n/// @method\npub fn Main.late(me: Main) {}\n' >> "$source"
fi
exec "${BLOOD:-blood}" "\$@"
EOF
chmod +x "$work/slow_blood"
BLOOD="$work/slow_blood" gdblood/gdblood build 2>&1 | tee "$work/log"
grep -q "changed during the build" "$work/log" || fail "the change was not noticed"
grep -q Main.late space_race/gdblood_generated/space_race.Main_members.blood || fail "the list lacks the late method"
printf '%s\n' "$good" > "$source"

echo "A build shows no errors of a try that the source has outrun"
# stand_in NAME VERB LINES: a stand-in for Blood that runs LINES after each command VERB, when Blood has read the source.
stand_in() {
  printf '%s\n' '#!/usr/bin/env bash' "status=0; \"${BLOOD:-blood}\" \"\$@\" || status=\$?" \
    "if [[ \" \$* \" == *\" $2 \"* ]]; then" "$3" 'fi' 'exit "$status"' > "$work/$1"
  chmod +x "$work/$1"
}
printf '\npub fn Main.wrong(me: Main) -> i64 { "text" }\n' | sed 's|^pub|/// @method\n&|' >> "$source"
printf '%s\n' "$good" > "$work/good"
stand_in fixing_blood build "cmp -s '$work/good' '$source' || cp '$work/good' '$source'"
BLOOD="$work/fixing_blood" gdblood/gdblood build >"$work/log" 2>&1 || fail "the corrected source was not built"
grep -q "changed during the build" "$work/log" || fail "the correction was not noticed"
if grep -q "rejected" "$work/log"; then fail "a build blamed code that was correct by then"; fi

echo "A test that passed before the source changed does not count"
stand_in breaking_blood test "[[ -e '$work/broken' ]] || { touch '$work/broken'; printf '\\npub fn late() -> i64 { \"text\" }\\n' >> '$source'; }"
if BLOOD="$work/breaking_blood" gdblood/gdblood test >"$work/log" 2>&1; then fail "\`test\` passed for source that is wrong by now"; fi
grep -q "main.blood:$(wc -l < "$source")" "$work/log" || fail "\`test\` did not name the line that came late"
printf '%s\n' "$good" > "$source"

echo "A test that gives up shows what the last try found"
sed -i 's/=> "Clicked once"/=> "wrong"/' "$rules"
stand_in busy_blood test "echo '// Saved again.' >> '$source'"
if BLOOD="$work/busy_blood" gdblood/gdblood test >"$work/log" 2>&1; then fail "\`test\` passed in spite of a failed assertion"; fi
grep -q "assert failed in space_race_rules" "$work/log" || fail "\`test\` hid the failed assertion"
grep -q "the source keeps changing. What the last try found is above" "$work/log" || fail "\`test\` did not say that the source has changed since"
printf '%s\n' "$good" > "$source"
printf '%s\n' "$good_rules" > "$rules"

fi
echo "ok: the gdblood command${wanted:+, $wanted}"
