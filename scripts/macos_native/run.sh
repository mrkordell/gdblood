#!/bin/bash
# On a Mac of GitHub's: leaves only macOS and Apple's Command Line Tools, lets a new user without rights run
# build_on_mac.sh, says which programs that user started, then builds from an app that was opened, and last without the Command
# Line Tools. It hides programs and adds a user, so never run it on a Mac that somebody needs.
#
#   run.sh IN OUT     IN is what the workflow made on Linux, and OUT gets a picture and the logs
set -uo pipefail
# shellcheck source=scripts/macos_native/only_apple.sh
source "$1/macos_native/only_apple.sh"
as_user build_on_mac.sh

# ---- From an app. launchd opens it, because `open` would pass on what this script has in its environment.
mine="$HOME/finder_try"
mkdir -p "$mine"
sudo cp -R "/Users/$user/gdblood_try/downloads" "$mine/downloads"
sudo chown -R "$(id -un)" "$mine"
install_blood "$mine/downloads" "$mine/blood"
ditto -xk "$mine/downloads/$godot_zip" "$mine"
cp -R "$in/repository" "$mine/game"
mkdir "$mine/project"
echo 'config_version=5' >"$mine/project/project.godot"
cp "$in/macos_native/from_finder.gd" "$mine/project/"
{
  echo '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Label</key><string>gdblood.open</string><key>RunAtLoad</key><true/><key>ProgramArguments</key><array>'
  for word in /usr/bin/open -n -a "$mine/Godot.app" --args --headless --path "$mine/project" --script res://from_finder.gd -- \
    "$mine/blood/bin/blood" "$mine/game/examples" "$mine/finder"; do echo "<string>$word</string>"; done
  echo '</array></dict></plist>'
} >"$mine/open.plist"
step "open Godot as an app" launchctl bootstrap "gui/$(id -u)" "$mine/open.plist"
for _ in $(seq 300); do
  if grep -qs '^FROM_FINDER_' "$mine/finder"; then break; fi
  sleep 1
done
echo "::group::what the app did"
cat "$mine/finder"
echo "::endgroup::"
note "PATH of an app that was opened" "$(sed -n 's/^PATH=//p' "$mine/finder" | head -n 1)"
if grep -q '^FROM_FINDER_PASS' "$mine/finder"; then note "build from that app" "$(grep '^/bin/sh ended' "$mine/finder")"; else failed "build from that app"; fi

# ---- Without the Command Line Tools, as on a new Mac.
sudo mv "$tools" /Library/Developer/hidden_tools
sudo xcode-select --reset
small="$mine/small"
cp -R "$in/macos_check" "$small"
cd "$small" || exit 1
# shellcheck disable=SC2009 # With its time and arguments.
windows() { ps -axo pid,etime,command | grep -iE 'Command Line Developer Tools|softwareupdate|SoftwareUpdate' | grep -v grep; }
echo "::group::before anybody asked"
windows
echo "::endgroup::"
see "without tools: xcode-select -p" xcode-select -p
see "without tools: Blood builds" "$mine/blood/bin/blood" build macos_check --emit cdylib --dev --opt=1 -o "$small/none.dylib"
sleep 3
see "a window after Blood asked for Clang" windows
sudo pkill -f 'Install Command Line Developer Tools'
see "without tools: clang --version" /usr/bin/clang --version
sudo pkill -f 'Install Command Line Developer Tools'
see "without tools: xcode-select --install" xcode-select --install
sleep 8
see "a window after that" windows
screencapture -x "$out/install.png" || true
sudo pkill -f 'Install Command Line Developer Tools'

# What the button in that window does, as far as a script can: the same package from the same server. An addon could wait for
# the first of these that only is there when all is.
marks() {
  local at=""
  if xcode-select -p >/dev/null 2>&1; then at="$at xcode-select"; fi
  if [[ -x "$tools/usr/bin/clang" ]]; then at="$at clang"; fi
  if "$tools/usr/bin/clang" --version >/dev/null 2>&1; then at="$at clang-starts"; fi
  if [[ -x "$tools/usr/bin/ld" ]]; then at="$at ld"; fi
  if [[ -f "$tools/SDKs/MacOSX.sdk/usr/include/stdio.h" ]]; then at="$at SDK"; fi
  if pkgutil --pkg-info com.apple.pkg.CLTools_Executables 2>/dev/null | grep -q '^version'; then at="$at receipt"; fi
  echo "${at:- nothing}"
}
# The receipts of the ones that were here would tell us nothing.
for package in $(pkgutil --pkgs | grep '^com.apple.pkg.CLTools_'); do sudo pkgutil --forget "$package" >/dev/null; done
mark=/tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress
touch "$mark"
see "what the server offers" softwareupdate --list
label="$(sed -n 's/^\* Label: \(Command Line Tools.*\)$/\1/p' "$said" | sort -V | tail -n 1)"
note "to install" "${label:-nothing offered} $(grep -A 1 -F "Label: $label" "$said" | grep -oE 'Size: [0-9]+ ?[A-Za-z]*' | head -n 1)"
if [[ -n "$label" ]]; then
  echo "::group::what appears when"
  begin="$(date +%s)" last="" installer=""
  # shellcheck disable=SC2024
  sudo softwareupdate --install "$label" --verbose >"$mine/install.log" 2>&1 &
  installer=$!
  while :; do
    is_over=0
    if ! kill -0 "$installer" 2>/dev/null; then is_over=1; fi
    here="$(marks)"
    if [[ "$here" != "$last" ]]; then note "after $(($(date +%s) - begin)) s there is" "$here" && last="$here"; fi
    if ((is_over)) || (($(date +%s) - begin > 1500)); then break; fi
    sleep 1
  done
  echo "::endgroup::"
  note "the installer ended after" "$(($(date +%s) - begin)) s"
  tail -n 15 "$mine/install.log"
  step "Blood builds, with no other step" "$mine/blood/bin/blood" build macos_check --emit cdylib --dev --opt=1 -o "$small/after.dylib"
fi
rm -f "$mark"

echo
echo "SUMMARY of the rest"
cat "$table"
finish "$out/summary"
