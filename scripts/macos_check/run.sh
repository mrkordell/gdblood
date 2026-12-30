#!/usr/bin/env bash
# On a Mac: says how far the libraries that build.sh made on Linux get. Every step runs, also after one that fails.
#
#   scripts/macos_check/run.sh LIBRARIES [GODOT]
#
# macOS has bash 3.2 and no `timeout`.
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
libraries="$(cd "$1" && pwd)"
godot="${2:-}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failed=""

# Runs a command for at most a minute or two, and notes under its name whether it went well.
try() {
  local name="$1"
  shift
  echo "::group::$name"
  perl -e 'alarm shift; exec @ARGV or die "$!\n"' 150 "$@"
  local code=$?
  echo "::endgroup::"
  if [[ "$code" == 0 ]]; then echo "PASS  $name"; else echo "FAIL  $name (exit code $code)" && failed="$failed\n  $name"; fi
}
# The same for what we only want to know.
ask() {
  echo "::group::$1"
  perl -e 'alarm shift; exec @ARGV or die "$!\n"' 60 "${@:2}"
  echo "exit code $?"
  echo "::endgroup::"
}
prints() {
  local wanted="$1"
  shift
  "$@" 2>&1 | tee "$work/said"
  grep -q "$wanted" "$work/said"
}
export -f prints
export work

sw_vers
uname -m
ask "Gatekeeper" spctl --status

for library in "$libraries"/*.dylib; do
  ask "signature of ${library##*/}" codesign -dvv "$library"
  try "strict check of ${library##*/}" codesign --verify --strict --verbose=2 "$library"
done

xcrun clang -std=c11 -Wall -Wextra -Werror "$root/scripts/macos_check/host.c" -o "$work/host"
for kind in debug release; do
  try "check.$kind: calls, errors on purpose, threads" "$work/host" "$libraries/check.$kind.dylib"
  for game in hello_gdblood callback_checks; do
    try "$game.$kind loads without Godot" "$work/host" --only-load "$libraries/$game.$kind.dylib"
  done
done

# What a download through a browser and Finder leaves on each file. The host is not a downloaded app, so Godot can fare worse.
cp "$libraries/check.debug.dylib" "$work/quarantined.dylib"
xattr -w com.apple.quarantine "0081;00000000;Safari;" "$work/quarantined.dylib"
ask "with quarantine" "$work/host" "$work/quarantined.dylib"
# What gdblood puts behind a library on Linux: the table for the author's lines.
cp "$libraries/check.debug.dylib" "$work/longer.dylib"
echo "gdblood-table 0000000025" >>"$work/longer.dylib"
ask "with text behind its end" "$work/host" "$work/longer.dylib"
ask "strict check of that" codesign --verify --strict --verbose=2 "$work/longer.dylib"

# The C part without Blood and Godot. Among other things: a thread that ends leaves nothing behind.
sys="$root/pkg/gdblood_sys"
if xcrun clang -std=c11 -Wall -Wextra -Werror -g -O0 -fsanitize=address,undefined -DGDBLOOD_MOCK_TEST -I"$sys" -I"$sys/godot_headers" \
  "$sys/gdextension_dispatch.c" "$sys/tests/dispatch_mock_test.c" -o "$work/mock_test"; then
  try "tests of the C part" "$work/mock_test"
else
  failed="$failed\n  building the tests of the C part"
fi

if [[ -n "$godot" ]]; then
  for kind in debug release; do
    for game in hello_gdblood callback_checks; do
      project="$work/$game.$kind"
      cp -R "$root/examples/$game/godot_project" "$project"
      mkdir -p "$project/bin" "$project/.godot"
      cp "$libraries/$game.$kind.dylib" "$project/bin/lib$game.dylib"
      # The editor's Godot is a debug build and takes the first line, whatever kind of library that names.
      printf 'macos.debug = "res://bin/lib%s.dylib"\nmacos.release = "res://bin/lib%s.dylib"\n' "$game" "$game" >>"$project/$game.gdextension"
      printf 'res://%s.gdextension' "$game" >"$project/.godot/extension_list.cfg"
    done
    # `callback_checks` is about errors: calls that trap, on Godot's threads and Blood's. It wants the author's place of an
    # error in `par_map` too, which only Linux finds so far, so expect those and no other failures.
    try "Godot, hello_gdblood.$kind" bash -c 'prints GDBLOOD_VERIFY_PASS "$@"' _ \
      "$godot" --headless --path "$work/hello_gdblood.$kind" --quit-after 100000
    try "Godot, callback_checks.$kind" bash -c 'prints GDBLOOD_CALLBACKS_PASS "$@"' _ \
      "$godot" --headless --path "$work/callback_checks.$kind" --quit-after 100000
  done
fi

if [[ -n "$failed" ]]; then
  printf '\nThese failed:%b\n' "$failed"
  exit 1
fi
