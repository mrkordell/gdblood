#!/bin/bash
# On a Mac of GitHub's: leaves only macOS and Apple's Command Line Tools, lets a new user without rights run
# build_on_mac.sh, says which programs that user started, then builds from an app that was opened, and last without the Command
# Line Tools. It hides programs and adds a user, so never run it on a Mac that somebody needs.
#
#   run.sh IN OUT     IN is what the workflow made on Linux, and OUT gets a picture and the logs
set -uo pipefail
if [[ "${GITHUB_ACTIONS:-}" != true ]]; then echo "only for a runner of GitHub" >&2 && exit 2; fi
in="/Users/Shared/gdblood_in" out="$2"
tools=/Library/Developer/CommandLineTools
rm -rf "$in"
cp -R "$1" "$in"
chmod -R a+rX "$in"
mkdir -p "$out"
# shellcheck source=scripts/macos_native/steps.sh
source "$in/macos_native/steps.sh"
sudo -n true || exit 1

# ---- Everything that could build C, but Apple's Command Line Tools.
if [[ ! -x "$tools/usr/bin/clang" ]]; then echo "this Mac has no Command Line Tools" >&2 && exit 1; fi
note "Command Line Tools" "$(pkgutil --pkg-info com.apple.pkg.CLTools_Executables | awk '/^version/ { print $2 }'), $(size "$tools")"
sudo mkdir -p /Users/Shared/hidden /Users/Shared/hidden_apps
left=""
for thing in /Applications/Xcode*.app /opt/homebrew /usr/local/bin /usr/local/lib /usr/local/include /usr/local/opt /usr/local/Cellar /opt/local /Library/Frameworks/Python.framework /Library/Frameworks/Mono.framework; do
  if [[ ! -e "$thing" && ! -L "$thing" ]]; then continue; fi
  if sudo mv "$thing" "/Users/Shared/hidden/$(echo "$thing" | tr / _)"; then echo "hidden: $thing"; else left="$left $thing"; fi
done
sudo chmod 700 /Users/Shared/hidden
sudo xcode-select --switch "$tools"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
if [[ -n "$left" ]]; then failed "hide$left"; fi

# ---- Another user.
user=player
sudo sysadminctl -addUser "$user" -password "$(uuidgen)" -home "/Users/$user" 2>&1 | tail -n 3
sudo mkdir -p "/Users/$user" /Users/Shared/gdblood_out
sudo chown -R "$user:staff" "/Users/$user" /Users/Shared/gdblood_out
number="$(id -u "$user")" || exit 1

# macOS tells of every program that starts. Either way needs root; the first says who started it and with which arguments.
# shellcheck disable=SC2024 # The files are ours.
sudo eslogger exec >/tmp/started.json 2>/tmp/eslogger.err &
# shellcheck disable=SC2024
sudo fs_usage -w -f exec >/tmp/started.txt 2>/tmp/fs_usage.err &
sleep 5

# The environment of an app that was opened from Finder.
sudo -u "$user" /usr/bin/env -i HOME="/Users/$user" USER="$user" LOGNAME="$user" SHELL=/bin/zsh PATH=/usr/bin:/bin:/usr/sbin:/sbin \
  /bin/bash -c 'cd "$HOME" && exec /bin/bash "$1/macos_native/build_on_mac.sh" "$1" /Users/Shared/gdblood_out' _ "$in"
code=$?
if [[ "$code" != 0 ]]; then failed "the part of the user without rights"; fi
sudo pkill -x eslogger
sudo pkill -x fs_usage
sleep 3

# ---- What was started.
echo "::group::programs that the user started"
perl -MJSON::PP -ne '
  BEGIN { $user = shift @ARGV }
  next if !/"ruid":$user\b/;  # Quick, as each line has all variables of the program.
  my $event = eval { decode_json($_) } or next;
  my $exec = $event->{event}{exec} or next;
  next if $exec->{target}{audit_token}{ruid} != $user;
  my $program = $exec->{target}{executable}{path};
  $count{$program}++;
  $foreign{$program}++ if $program !~ m{^(/Users/player/|/usr/|/bin/|/sbin/|/System/|/Library/Apple/|/Library/Developer/CommandLineTools/)} or $program =~ m{^/usr/local/};
  my $before = "";
  for my $word (@{ $exec->{args} || [] }) {
    # Clang looks into this folder of the SDK by itself, whether it is there or not.
    my $is_usual = $before eq "-internal-isystem" && $word =~ m{^(/Library/Developer/CommandLineTools/SDKs/[^/]+)?/usr/local/include$};
    $named{"$program: $before $word"}++ if !$is_usual && $word =~ m{Xcode[^/]*\.app|homebrew|/usr/local/};
    $before = $word;
  }
  END {
    printf "%6d  %s\n", $count{$_}, $_ for sort { $count{$b} <=> $count{$a} } keys %count;
    print "FOREIGN  $_\n" for sort keys %foreign;
    print "NAMES ANOTHER COMPILER  ", "$_\n" for sort keys %named;
  }' "$number" /tmp/started.json | tee "$out/started"
head -n 3 /tmp/eslogger.err
echo "::endgroup::"
if [[ -s "$out/started" ]]; then
  note "programs that the user started" "$(grep -c '^ ' "$out/started") different ones, $(grep -c '^FOREIGN' "$out/started") from elsewhere, $(grep -c '^NAMES' "$out/started") name another compiler"
  if grep -q '^FOREIGN\|^NAMES' "$out/started"; then failed "only Apple's tools"; fi
elif [[ -s /tmp/started.txt ]]; then
  # Of all users, and without arguments. Long paths lose their start.
  echo "::group::programs that anybody started"
  grep -oE '(execve|posix_spawn) +[^ ]+' /tmp/started.txt | awk '{ print $2 }' | sort | uniq -c | sort -rn | tee "$out/started" | head -n 150
  echo "::endgroup::"
  note "programs that anybody started" "$(wc -l <"$out/started" | tr -d ' ') different ones, $(grep -cE 'Xcode[^ ]*\.app|homebrew|/usr/local/' "$out/started") of another compiler"
else
  failed "macOS says what was started: $(cat /tmp/eslogger.err /tmp/fs_usage.err | tr '\n' ' ' | cut -c 1-200)"
fi

# ---- From an app. launchd opens it, because `open` would pass on what this script has in its environment.
mine="$HOME/finder_try"
mkdir -p "$mine"
sudo cp -R "/Users/$user/gdblood_try/downloads" "$mine/downloads"
sudo chown -R "$(id -un)" "$mine"
step "install Blood once more" sh "$mine/downloads/install.sh" --version 0.0.26 --root "$mine/blood" \
  --archive "$mine/downloads/blood-0.0.26-macos-arm64.tar.gz" --checksums "$mine/downloads/SHA256SUMS.txt"
ditto -xk "$mine/downloads/Godot_v4.7.2-stable_macos.universal.zip" "$mine"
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
echo "SUMMARY of the user without rights"
sudo cat /Users/Shared/gdblood_out/summary
echo
echo "SUMMARY of the rest"
cat "$table"
finish "$out/summary"
