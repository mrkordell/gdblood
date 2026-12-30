#!/bin/bash
# Run by play.sh on a Mac, as a user without rights over the computer: puts the program `gdblood` and Blood into one folder, opens
# the game of play_test.sh in Godot's editor and presses Play there. Nobody runs a command to build. For bash 3.2.
#
#   play_on_mac.sh IN OUT
set -uo pipefail
in="$1" out="$2"
home="$HOME/play"
mkdir -p "$home" "$out"
# shellcheck source=scripts/macos_native/steps.sh
source "$in/macos_native/steps.sh"
# shellcheck source=scripts/macos_native/downloads.sh
source "$in/macos_native/downloads.sh"
# shellcheck source=scripts/macos_native/play_steps.sh
source "$in/macos_native/play_steps.sh"

echo "user $(id -un), groups: $(id -Gn), PATH=$PATH"
if id -Gn | grep -qw admin; then failed "a user without rights"; fi
fetch_all "$home/downloads"
install_all "$home/downloads"
note "size of the folder with all that a build needs" "$(size "$own_tools")"
see "whose program gdblood is" codesign -dvv "$own_tools/gdblood"

# ---- The same as play_test.sh.
new_clone "a first game"
change '"version-1"' 7
step "the code has a mistake" edit 'save res://heroes.tscn
play
change String(7) String("version-1")
play
save res://heroes.tscn'
expect "the code has a mistake" '^PLAY_TEST plays: false' 1 '^PLAY_TEST plays: true' 1 '^version-1' 1 'gdblood: space_race/main\.blood:[0-9]+:[0-9]+: ' 2
keeps_scene "an editor without the library dropped values from a scene"
if [[ ! -f "$library" ]]; then failed "anything was built" && finish "$out/summary"; fi

new_clone "a second game"
step "a fresh clone" edit 'save res://heroes.tscn
play
play_scene
change version-1 version-2
play
play'
expect "a fresh clone" '^PLAY_TEST plays: true' 3 '^PLAY_TEST plays the scene: true' 1 '^version-1' 1 '^version-2' 2 '^helper has Item' 4 'gdblood: built ' 2
keeps_scene "the first save changed a scene"
note "files beside the library" "$(cd "$game/godot/bin" && echo *)"
step "strict check of the library" codesign --verify --strict --verbose=2 "$library"

# The command that the plugin gives with each Play.
build() { "$own_tools/gdblood" --gdblood "$game/gdblood" --while $$ build space_race --if-needed --in "$game/godot" --root "$game"; }
times=""
for _ in 1 2 3 4 5 6; do
  run build
  if [[ "$code" != 0 || -s "$said" ]]; then failed "Play with nothing changed: $(head -c 200 "$said")"; fi
  times="$times $seconds"
done
note "Play with nothing changed waits, in seconds" "$times"

# ---- An editor that opens with the library of older code, as after a pull. It cannot change to the new one while it is open.
change version-2 version-3
step "an editor opens with an old library" edit 'save res://heroes.tscn
play'
expect "an editor opens with an old library" '^version-3' 1 '^PLAY_TEST plays: true' 1 'gdblood: built ' 1
keeps_scene "an editor with an old library changed a scene"

# ---- A game that still runs has the library in use.
"$godot" --headless --path "$game/godot" res://idle.tscn >"$home/idle.log" 2>&1 &
idle=$!
sleep 5
if ! lsof -p "$idle" 2>/dev/null | grep -q libspace_race; then failed "the other game has the library" && tail -n 5 "$home/idle.log"; fi
step "Play while another game runs" edit 'change version-3 version-4
play'
expect "Play while another game runs" '^version-4' 1 '^PLAY_TEST plays: true' 1
if ! kill -0 "$idle" 2>/dev/null; then failed "the other game is still there" && tail -n 20 "$home/idle.log"; fi
kill "$idle"
wait "$idle" 2>/dev/null

# ---- An editor that ends in the middle of a build, as in a crash.
new_clone "a third game"
PLAY_TEST=play "$godot" --headless --path "$game/godot" --editor >"$home/editor.log" 2>&1 &
editor=$!
if wait_for_clang "a killed editor"; then
  kill -KILL "$editor"
  wait "$editor" 2>/dev/null
  wait_for_end "a killed editor"
fi
step "Play after that" edit play
expect "Play after that" '^version-1' 1

# ---- Another compiler, which is first on the PATH of a terminal.
mkdir "$home/false"
printf '#!/bin/sh\nexit 1\n' >"$home/false/clang"
chmod +x "$home/false/clang"
change version-1 version-5
# shellcheck disable=SC2031
PATH="$home/false:$PATH" step "another Clang on the PATH" edit play
expect "another Clang on the PATH" '^version-5' 1

# ---- A game that somebody got with a library and without its Blood code.
rm -rf "$game/gdblood" "$game/space_race" "$game/workspace.blood"
step "Play without the code" edit play
expect "Play without the code" '^version-5' 1 'gdblood: built ' 0
finish "$out/summary"
