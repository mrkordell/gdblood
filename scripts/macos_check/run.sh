#!/usr/bin/env bash
# On a Mac: says how far the libraries that build.sh made on Linux get. Every step runs, also after one that fails.
#
#   scripts/macos_check/run.sh LIBRARIES [GODOT]
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
libraries="$(cd "$1" && pwd)"
godot="${2:-}"
# shellcheck source=scripts/macos_check/projects.sh
source "$root/scripts/macos_check/projects.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failed=""

# Runs a command for at most a minute or two, and notes under its name whether it went well.
try() {
  local name="$1"
  shift
  echo "::group::$name"
  limit 150 "$@"
  local code=$?
  echo "::endgroup::"
  if [[ "$code" == 0 ]]; then echo "PASS  $name"; else echo "FAIL  $name (exit code $code)" && failed="$failed\n  $name"; fi
}
# The same for what we only want to know.
ask() {
  echo "::group::$1"
  limit 60 "${@:2}"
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

# What gdblood puts behind a library on Linux: the table for the author's lines.
cp "$libraries/check.debug.dylib" "$work/longer.dylib"
echo "gdblood-table 0000000025" >>"$work/longer.dylib"
ask "with text behind its end" "$work/host" "$work/longer.dylib"
ask "strict check of that" codesign --verify --strict --verbose=2 "$work/longer.dylib"
ask "signing that" codesign --force -s - "$work/longer.dylib"

# One library for both kinds of Mac. Rosetta is on GitHub's runners, and stands in for an Intel Mac.
universal="$work/universal.dylib"
lipo -create "$libraries/check.release.dylib" "$libraries/check.release.x64.dylib" -output "$universal"
lipo -info "$universal"
try "strict check of a universal library" codesign --verify --strict --verbose=2 "$universal"
try "universal library, arm64" "$work/host" "$universal"
xcrun clang -arch x86_64 -std=c11 "$root/scripts/macos_check/host.c" -o "$work/host.x64"
if arch -x86_64 /usr/bin/true; then
  try "universal library, x86_64 in Rosetta" arch -x86_64 "$work/host.x64" "$universal"
else
  echo "no Rosetta here"
fi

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
      copy_project "$game" listed "$libraries/$game.$kind.dylib" "$work/$game.$kind"
    done
    # `callback_checks` is about errors: calls that trap, on Godot's threads and Blood's. It wants the author's place of an
    # error in `par_map` too, which only Linux finds so far, so expect those and no other failures.
    try "Godot, hello_gdblood.$kind" bash -c 'prints GDBLOOD_VERIFY_PASS "$@"' _ \
      "$godot" --headless --path "$work/hello_gdblood.$kind" --quit-after 100000
    try "Godot, callback_checks.$kind" bash -c 'prints GDBLOOD_CALLBACKS_PASS "$@"' _ \
      "$godot" --headless --path "$work/callback_checks.$kind" --quit-after 100000
  done

  lipo -create "$libraries/hello_gdblood.release.dylib" "$libraries/hello_gdblood.release.x64.dylib" -output "$universal"
  copy_project hello_gdblood listed "$universal" "$work/universal"
  try "Godot, universal hello_gdblood, arm64" bash -c 'prints GDBLOOD_VERIFY_PASS "$@"' _ \
    "$godot" --headless --path "$work/universal" --quit-after 100000
  if arch -x86_64 /usr/bin/true; then
    try "Godot, universal hello_gdblood, x86_64 in Rosetta" bash -c 'prints GDBLOOD_VERIFY_PASS "$@"' _ \
      arch -x86_64 "$godot" --headless --path "$work/universal" --quit-after 100000
  fi

  # Godot up to 4.8 can crash at the end of an import that finds a new extension (godotengine/godot#111645), whoever made it.
  # Each import has a project of its own, three times: `first` has never been imported, and `again` is imported once more.
  xcrun clang -std=c11 -Wall -Wextra -Werror -dynamiclib -I"$sys/godot_headers" "$root/scripts/macos_check/plain_extension.c" -o "$work/plain.dylib"
  import_code() {
    limit 180 "$godot" --headless --import --path "$1" >"$work/import.log" 2>&1
    echo $?
  }
  echo "exit codes of imports:"
  first_plain=0 first_ours=0
  for round in 1 2 3; do
    for game in none plain hello_gdblood callback_checks; do
      library="$libraries/$game.debug.dylib"
      if [[ "$game" == plain ]]; then library="$work/plain.dylib"; fi
      copy_project "$game" first "$library" "$work/first"
      first="$(import_code "$work/first")"
      if [[ "$first" != 0 && "$round" == 1 ]]; then cp "$work/import.log" "$work/crash.$game.log"; fi
      again="$(import_code "$work/first")"
      listed=0
      if [[ "$game" != none ]]; then
        copy_project "$game" listed "$library" "$work/listed"
        listed="$(import_code "$work/listed")"
      fi
      echo "  $round $game: first $first, again $again, listed $listed"
      if [[ "$again" != 0 || "$listed" != 0 || ("$game" == none && "$first" != 0) ]]; then failed="$failed\n  import of $game"; fi
      if [[ "$first" != 0 ]]; then case "$game" in plain) first_plain=$((first_plain + 1)) ;; none) ;; *) first_ours=$((first_ours + 1)) ;; esac; fi
    done
  done
  echo "first imports that failed: $first_plain of 3 without Blood, $first_ours of 6 with it"
  if ((first_ours && !first_plain)); then failed="$failed\n  the first import, only with Blood"; fi
  for log in "$work"/crash.*.log; do
    if [[ -f "$log" ]]; then echo "::group::${log##*/}" && tail -n 40 "$log" && echo "::endgroup::"; fi
  done

  # The editor with nobody to end it has to be there after 45 seconds, and has to end when asked.
  for kind in first listed; do
    copy_project hello_gdblood "$kind" "$libraries/hello_gdblood.debug.dylib" "$work/editor"
    limit 45 "$godot" --headless --editor --path "$work/editor" >"$work/editor.log" 2>&1
    code=$?
    echo "editor, $kind, not asked to end: $code (142 is our limit)"
    if [[ "$code" != 142 ]]; then failed="$failed\n  editor left open, $kind" && tail -n 40 "$work/editor.log"; fi
    copy_project hello_gdblood "$kind" "$libraries/hello_gdblood.debug.dylib" "$work/editor"
    limit 180 "$godot" --headless --editor --path "$work/editor" --quit-after 600 >"$work/editor.log" 2>&1
    code=$?
    echo "editor, $kind, ends after 600 frames: $code"
    if [[ "$kind" == listed && "$code" != 0 ]]; then failed="$failed\n  editor that ends" && tail -n 40 "$work/editor.log"; fi
  done
fi

if [[ -n "$failed" ]]; then
  printf '\nThese failed:%b\n' "$failed"
  exit 1
fi
