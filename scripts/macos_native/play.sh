#!/bin/bash
# On a Mac of GitHub's: lets a new user without rights run play_on_mac.sh, then opens Godot's editor in a window, presses real keys
# there, and last presses Play without Apple's Command Line Tools. It hides programs and adds a user, so never run it on a Mac
# that somebody needs.
#
#   play.sh IN OUT     IN is what prepare_play.sh made on Linux, and OUT gets pictures and logs
set -uo pipefail
# shellcheck source=scripts/macos_native/only_apple.sh
source "$1/macos_native/only_apple.sh"
as_user play_on_mac.sh

home="$HOME/play"
mkdir -p "$home"
# shellcheck source=scripts/macos_native/play_steps.sh
source "$in/macos_native/play_steps.sh"
sudo cp -R "/Users/$user/play/downloads" "$home/downloads"
sudo chown -R "$(id -un)" "$home/downloads"
install_all "$home/downloads"

# launchd opens it, because `open` would pass on what this script has in its environment.
log="$home/window.log"
number=0
open_editor() {
  number=$((number + 1))
  : >"$log"
  printf '%s\n' "$1" >"$home/play_test_steps"
  {
    echo '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Label</key><string>gdblood.open'"$number"'</string><key>RunAtLoad</key><true/><key>ProgramArguments</key><array>'
    for word in /usr/bin/open -n -a "$home/Godot.app" --stdout "$log" --stderr "$log" --env "PLAY_TEST_FILE=$home/play_test_steps" --env "BLOOD_CACHE_DIR=$BLOOD_CACHE_DIR" \
      --args ${options[@]+"${options[@]}"} --path "$game/godot" --editor; do echo "<string>$word</string>"; done
    echo '</array></dict></plist>'
  } >"$home/open.plist"
  launchctl bootstrap "gui/$(id -u)" "$home/open.plist"
}
# Waits until the log of that editor has a pattern so often: until_log SECONDS PATTERN COUNT
until_log() {
  local i
  for ((i = 0; i < $1 * 5; i++)); do
    if (($(grep -cE -- "$2" "$log") >= $3)); then return 0; fi
    sleep 0.2
  done
  return 1
}
until_closed() {
  local i
  for ((i = 0; i < $1 * 5; i++)); do
    if ! pgrep -f "$home/Godot.app/Contents/MacOS/Godot.*--editor" >/dev/null; then return 0; fi
    sleep 0.2
  done
  failed "the editor closes"
  pkill -KILL -f "$home/Godot.app/Contents/MacOS/Godot"
}
# As if somebody typed it: press 'key code 53'
press() {
  osascript -e 'tell application "System Events" to set frontmost of (first process whose name is "Godot") to true' \
    -e "tell application \"System Events\" to $1" 2>&1
}
show_window_log() {
  cp "$log" "$said"
  code=0 seconds=0
  show "$1" 80
}

# The first way of drawing that works on this Mac.
mkdir "$home/empty"
echo 'config_version=5' >"$home/empty/project.godot"
printf '[gd_scene format=3]\n\n[node name="Idle" type="Node"]\n' >"$home/empty/idle.tscn"
options=()
for way in "--rendering-driver metal" "--rendering-method gl_compatibility" "--rendering-driver opengl3_angle"; do
  # shellcheck disable=SC2086 # Two words.
  see "a window with $way" "$godot" $way --path "$home/empty" --quit-after 60 res://idle.tscn
  # shellcheck disable=SC2206
  if [[ "$code" == 0 ]]; then options=($way) && break; fi
done
if [[ "$code" != 0 ]]; then failed "a window"; fi

# ---- Esc while the editor builds. It builds when it opens the project, and the plugin presses Play after that.
new_clone "a fourth game"
open_editor play
if wait_for_build "Esc"; then
  sleep 1
  screencapture -x "$out/notice.png"
  # The window may still be on its way to the front.
  for _ in 1 2 3 4 5; do
    said_keys="$(press 'key code 53')"
    if until_log 2 'The build was stopped' 1; then break; fi
  done
  if until_log 1 'The build was stopped' 1; then note "Esc stops the build" yes; else failed "Esc stops the build. $said_keys"; fi
fi
if until_log 120 '^version-1' 1; then note "Play after Esc" yes; else failed "Play after Esc"; fi
until_closed 60
show_window_log "Esc"

# Once more, to see that nothing goes on: the project has nothing to do after Esc but to close.
new_clone "a fifth game"
open_editor ""
if wait_for_clang "after Esc"; then
  for _ in 1 2 3 4 5; do
    press 'key code 53' >/dev/null
    if until_log 2 'The build was stopped' 1; then break; fi
  done
  wait_for_end "after Esc"
fi
until_closed 60
show_window_log "after Esc"

# ---- The keys for Play and for Play Scene, and a game with a window of its own, which Godot has macOS open as an app.
new_clone "a sixth game"
perl -pi -e 's/--headless --quit-after 5/--quit-after 60/' "$game/godot/project.godot"
own_log="$HOME/Library/Application Support/Godot/app_userdata/$(sed -n 's/^config\/name="\(.*\)"/\1/p' "$game/godot/project.godot")/logs/godot.log"
open_editor 'save res://heroes.tscn
until ../go-on'
if until_log 180 '^PLAY_TEST waits' 1; then
  sleep 2
  for way in "Cmd+R plays the scene:r:helper has Item" "Cmd+B plays the game:b:version-1"; do
    name="${way%%:*}" text="${way##*:}" key="${way#*:}"
    rm -f "$own_log"
    said_keys="$(press "keystroke \"${key%%:*}\" using command down")"
    for _ in $(seq 100); do
      if grep -qs "$text" "$own_log"; then break; fi
      sleep 0.2
    done
    if grep -qs "$text" "$own_log"; then note "$name" yes; else failed "$name. $said_keys"; fi
    screencapture -x "$out/${key%%:*}.png"
    sleep 4
  done
else
  failed "an editor in a window"
fi
touch "$game/go-on"
until_closed 60
keeps_scene "an editor in a window changed a scene"
show_window_log "keys"

# ---- Without the Command Line Tools, as on a new Mac. They come back in one step, as Apple's installer puts them there.
sudo mv "$tools" /Library/Developer/hidden_tools
sudo xcode-select --reset
new_clone "a seventh game"
open_editor 'play
choose gdblood:tools
until bin/libspace_race.debug.dylib
play'
if until_log 60 '^PLAY_TEST waits' 1; then
  sleep 5
  screencapture -x "$out/tools.png"
  windows="$(pgrep -fl 'Install Command Line Developer Tools' | head -n 1)"
  if [[ -n "$windows" ]]; then note "Apple's installer asks" yes; else failed "Apple's installer asks"; fi
  if [[ -e "$library" ]]; then failed "nothing is built without tools"; fi
  sudo pkill -f 'Install Command Line Developer Tools'
else
  failed "the panel offers the tools"
fi
sudo mv /Library/Developer/hidden_tools "$tools"
if until_log 120 '^version-1' 1; then note "the build and Play after that" yes; else failed "the build and Play after that"; fi
until_closed 60
show_window_log "without tools"
expect "without tools" '^PLAY_TEST plays: false' 1 '^PLAY_TEST plays: true' 1 '^PLAY_TEST panel: This Mac cannot build your code yet' 1 'gdblood: built ' 1

echo
echo "SUMMARY of the rest"
cat "$table"
finish "$out/summary"
