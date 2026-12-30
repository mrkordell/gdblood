#!/usr/bin/env bash
# On a Mac with somebody logged in: meets Godot and a project as a person does who has downloaded both as a zip with a browser.
# Finder unpacks them, `open` starts Godot, and what macOS says is read from the screen and kept as pictures.
#
#   scripts/macos_check/downloaded.sh LIBRARIES GODOT_ZIP PICTURES
#
# It has to be the first to load these libraries on this Mac, because macOS may remember what it has let through.
# It clicks nothing but `Open` for Godot itself, which Apple has notarized. A dialog about the library stays unanswered.
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
libraries="$(cd "$1" && pwd)"
godot_zip="$2"
mkdir -p "$3"
pictures="$(cd "$3" && pwd)"
# shellcheck source=scripts/macos_check/projects.sh
source "$root/scripts/macos_check/projects.sh"
# Where a browser puts them. Not in $TMPDIR, which macOS may treat in another way.
work="$HOME/Downloads/gdblood-check"
rm -rf "$work"
mkdir -p "$work"
xcrun clang -std=c11 "$root/scripts/macos_check/host.c" -o "$work/host"
sw_vers
spctl --status

# The mark that Safari puts on a download.
mark_as_download() {
  xattr -w com.apple.quarantine "0083;$(printf '%x' "$(date +%s)");Safari;$(uuidgen)" "$1"
}
mark_of() { xattr -p com.apple.quarantine "$1" 2>/dev/null || echo "none"; }

# Archive Utility, which Finder starts for a double click. It puts what is in the zip beside it.
unpack_as_finder() {
  local zip="$1" result="$2" i
  open "$zip"
  for ((i = 0; i < 90; ++i)); do
    # It works in a folder with another name, and gives the thing its own at the end.
    if [[ -e "$result" ]]; then sleep 3 && return; fi
    sleep 1
  done
  echo "Archive Utility did not unpack ${zip##*/}, so \`ditto\` does, which passes the mark on too"
  ditto -x -k "$zip" "$(dirname "$zip")"
}

# Every text and button of the windows that macOS itself puts up. Godot has none, as it runs without a window.
read_screen() {
  limit 40 osascript 2>&1 <<'END'
set found to ""
tell application "System Events"
  repeat with owner in {"CoreServicesUIAgent", "UserNotificationCenter", "SecurityAgent", "syspolicyd"}
    if exists process owner then
      repeat with w in windows of process owner
        set found to found & "[" & owner & "]"
        try
          repeat with part in (entire contents of w)
            try
              if class of part is static text then set found to found & " " & (value of part as text)
              if class of part is button then set found to found & " <" & (name of part as text) & ">"
            end try
          end repeat
        end try
        set found to found & linefeed
      end repeat
    end if
  end repeat
end tell
return found
END
}
press_open() {
  limit 40 osascript 2>&1 <<'END'
tell application "System Events" to tell process "CoreServicesUIAgent" to click (first button of window 1 whose name is "Open")
END
}

# Starts Godot.app with the project, as Launch Services does, and says what came of it.
#   start NAME APP PROJECT
start() {
  local name="$1" app="$2" project="$3" said i result="nothing"
  local log="$work/$name.log"
  : >"$log"
  echo "::group::$name"
  echo "mark of the app: $(mark_of "$app")"
  echo "mark of the library: $(mark_of "$project/bin/libhello_gdblood.dylib")"
  open -n --stdout "$log" --stderr "$log" "$app" --args --headless --path "$project" --quit-after 100000 &
  for ((i = 0; i < 12; ++i)); do
    sleep 5
    if grep -q GDBLOOD_VERIFY_PASS "$log"; then result="the library works" && break; fi
    if grep -qE "Can't open (GDExtension )?dynamic library" "$log"; then result="Godot could not load the library" && break; fi
    said="$(read_screen)"
    if [[ -n "$said" ]]; then
      echo "on the screen after $(((i + 1) * 5)) s: $said"
      screencapture -x "$pictures/$name-$i.png"
      if [[ "$said" == *"downloaded from the Internet"* && "$said" == *"<Open>"* && "$said" == *Godot* && "$said" != *dylib* ]]; then
        echo "clicking \`Open\` for Godot: $(press_open)"
      elif [[ "$said" == *dylib* ]]; then
        result="macOS asks about the library" && break
      fi
    fi
  done
  screencapture -x "$pictures/$name-end.png"
  echo "on the screen at the end: $(read_screen)"
  tail -n 25 "$log"
  # Only ours: `open` gives Godot no parent that we could wait for.
  pkill -f -- "--path $project" || true
  killall CoreServicesUIAgent 2>/dev/null || true
  echo "::endgroup::"
  echo "RESULT  $name: $result"
}

# The two downloads.
mkdir "$work/zips"
copy_project hello_gdblood listed "$libraries/hello_gdblood.debug.dylib" "$work/zips/game"
ditto -c -k --keepParent "$work/zips/game" "$work/game.zip"
cp "$godot_zip" "$work/godot.zip"
rm -rf "$work/zips"
mark_as_download "$work/game.zip"
mark_as_download "$work/godot.zip"
unpack_as_finder "$work/game.zip" "$work/game"
unpack_as_finder "$work/godot.zip" "$work/Godot.app"
app="$work/Godot.app" game="$work/game"
echo "after unpacking: the app has $(mark_of "$app"), the library $(mark_of "$game/bin/libhello_gdblood.dylib")"
# If neither way passes the mark on, the rest would prove nothing.
for part in "$app" "$game"; do
  if [[ "$(mark_of "$part")" == none ]]; then echo "putting the mark on ${part##*/} by hand" && mark_as_download "$part" && xattr -wr com.apple.quarantine "$(mark_of "$part")" "$part"; fi
done
spctl --assess --type execute -vv "$app"

# Never loaded on this Mac without the mark, unlike in run.sh.
cp "$libraries/check.release.dylib" "$work/check.dylib"
mark_as_download "$work/check.dylib"
echo "::group::a marked library in a small C program"
limit 60 "$work/host" "$work/check.dylib"
echo "exit code $?"
echo "::endgroup::"

start both-marked "$app" "$game"
echo "::group::a terminal starts Godot, both marked"
limit 60 "$app/Contents/MacOS/Godot" --headless --path "$game" --quit-after 100000 2>&1 | tail -n 15
echo "::endgroup::"

# The least a person can do, one step after the other.
echo "xattr -dr com.apple.quarantine on the project"
xattr -dr com.apple.quarantine "$game"
start only-app-marked "$app" "$game"
xattr -dr com.apple.quarantine "$app"
start none-marked "$app" "$game"

echo "::group::what macOS noted"
limit 100 log show --last 10m --style compact --predicate \
  'process == "syspolicyd" OR process == "CoreServicesUIAgent" OR eventMessage CONTAINS "disallowed by system policy"' 2>/dev/null |
  grep -iE 'libhello|check\.dylib|system policy|Godot' | cut -c 1-300 | tail -n 60
echo "::endgroup::"
