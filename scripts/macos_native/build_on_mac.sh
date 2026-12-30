#!/bin/bash
# Run by run.sh on a Mac, as a user without rights over the computer: fetches Blood and Godot into that user's own folder,
# builds libraries, and plays. Goes on after a failure, since each step says more. For the bash that comes with macOS, 3.2.
#
#   build_on_mac.sh IN OUT     IN is what the workflow made on Linux, and OUT a folder for the results
set -uo pipefail
in="$1" out="$2"
home="$HOME/gdblood_try"
mkdir -p "$home/downloads" "$out"
# shellcheck source=scripts/macos_native/steps.sh
source "$in/macos_native/steps.sh"

echo "user $(id -un), groups: $(id -Gn), PATH=$PATH"
sw_vers
note "processors" "$(sysctl -n hw.ncpu)"
if id -Gn | grep -qw admin; then failed "a user without rights"; else note "administrator" no; fi
note "developer tools in use" "$(xcode-select -p 2>&1)"
for name in clang ld git make python3 brew gcc cmake swift ld.lld; do note "\`$name\` on the PATH" "$(command -v "$name" || echo none)"; done
see "which Clang that is" clang --version
see "which linker" xcrun --find ld
see "which SDK" xcrun --show-sdk-path

# ---- What a person would have to have, and we fetch.
fetch() {
  local url="$1" bits="$2" sum="$3" file="$home/downloads/${1##*/}"
  step "fetch ${file##*/}" curl -fsSL --retry 5 --retry-all-errors "$url" -o "$file"
  if ! echo "$sum  $file" | shasum -a "$bits" -c - >/dev/null; then failed "the sum of ${file##*/}" && exit 1; fi
  note "size of ${file##*/}" "$(size "$file")"
}
archive="blood-0.0.26-macos-arm64.tar.gz"
archive_sum=d057a989731a975d68da322a5cee546b72dff5a0553ae9a7df0bf3cdbe2bf028
fetch "https://github.com/anomalyco/blood/releases/download/v0.0.26/$archive" 256 "$archive_sum"
fetch https://raw.githubusercontent.com/anomalyco/blood/v0.0.26/tools/install/install.sh 256 274a4dcb8b763c0f565110f77aa764f26b1d46dd071cbed569ecf195ede8adb3
fetch https://github.com/godotengine/godot/releases/download/4.7.2-stable/Godot_v4.7.2-stable_macos.universal.zip 512 \
  38aa16e5bba2083941fc5b3e54be0089bd4cc35e32415f5b9fd9a8a6a7b9818255d44532ea8ef94b5aef56c4b407c2d634fa4f657e4ebe681ebbf59b7bac69ca
echo "$archive_sum  $archive" >"$home/downloads/SHA256SUMS.txt"

step "install Blood with its own installer" sh "$home/downloads/install.sh" --version 0.0.26 --root "$home/blood" \
  --archive "$home/downloads/$archive" --checksums "$home/downloads/SHA256SUMS.txt"
blood="$home/blood/bin/blood"
note "size of Blood on the disk" "$(size "$home/blood")"
step "unpack Godot" ditto -xk "$home/downloads/Godot_v4.7.2-stable_macos.universal.zip" "$home"
godot="$home/Godot.app/Contents/MacOS/Godot"
step "Blood starts" "$blood" --version
see "whose Blood that is" codesign -dvv "$home/blood/default/blood"
see "whether Gatekeeper would let a downloaded one start" spctl --assess --type execute --verbose "$home/blood/default/blood"

# What a library looks like to macOS.
look_at() {
  local library="$1"
  see "signature of ${library##*/}" codesign -dvv "$library"
  step "strict check of ${library##*/}" codesign --verify --strict --verbose=2 "$library"
  note "marks on ${library##*/}" "$(xattr "$library" | tr '\n' ' ' | grep . || echo none)"
  if xattr "$library" | grep -q quarantine; then failed "no quarantine on ${library##*/}"; fi
  see "what ${library##*/} needs" otool -L "$library"
}

# ---- The smallest library.
small="$home/small"
cp -R "$in/macos_check" "$small"
cd "$small" || exit 1
step "build the program that tries it" clang -std=c11 "$small/host.c" -o "$small/host"
for kind in debug release; do
  if [[ "$kind" == debug ]]; then options=(--dev --opt=1); else options=(--release); fi
  step "smallest library, $kind" "$blood" build macos_check --emit cdylib "${options[@]}" -o "$small/check.$kind.dylib"
  note "size of it" "$(size "$small/check.$kind.dylib")"
  step "it works: calls, errors, threads" "$small/host" "$small/check.$kind.dylib"
  look_at "$small/check.$kind.dylib"
done

# ---- A game. `play` is what Play in the editor starts.
game="$home/game" examples="$home/game/examples"
cp -R "$in/repository" "$game"
project="$examples/hello_gdblood/godot_project"
library="$project/bin/libhello_gdblood.dylib"
mkdir -p "$project/bin" "$project/.godot"
echo "res://hello_gdblood.gdextension" >"$project/.godot/extension_list.cfg"
printf 'macos.%s = "res://bin/libhello_gdblood.dylib"\n' debug release >>"$project/hello_gdblood.gdextension"
cd "$examples" || exit 1

# shellcheck disable=SC2317 # The steps call them.
build() { "$blood" build hello_gdblood --emit cdylib "$@" -o "$library"; }
# shellcheck disable=SC2317
play() { "$godot" --headless --path "$project" --quit-after 100000; }
# Changes the one line that the game prints at its start.
change() {
  perl -pi -e 's/print_godot\("[^"]*"\)/print_godot("this is version '"$1"'")/' hello_gdblood/hello_spinner.blood
  grep -q "this is version $1" hello_gdblood/hello_spinner.blood || failed "the line to change"
}
step "debug build, first" build --dev --opt=1
note "size of it" "$(size "$library")"
step "debug build, nothing changed" build --dev --opt=1
look_at "$library"
step "it refuses a false Godot, and stays in memory" "$small/host" --game "$library"
step "import" "$godot" --headless --import --path "$project"
wants GDBLOOD_VERIFY_PASS "play" play
before="$(stat -f %i "$library")"
change two
step "debug build, one line changed" build --dev --opt=1
note "the new library is" "$(if [[ "$(stat -f %i "$library")" == "$before" ]]; then echo "written into the old file"; else echo "another file"; fi)"
wants "this is version two" "play the change" play
step "release build, first" build --release
note "size of it" "$(size "$library")"
look_at "$library"
wants GDBLOOD_VERIFY_PASS "play the release build" play
change three
step "release build, one line changed" build --release
wants "this is version three" "play that change" play

# With an editor open, which has the library loaded.
"$godot" --headless --editor --path "$project" >"$home/editor.log" 2>&1 &
editor=$!
for _ in $(seq 60); do
  if lsof -p "$editor" 2>/dev/null | grep -q libhello_gdblood; then break; fi
  sleep 1
done
note "the editor has the library loaded" "$(if lsof -p "$editor" 2>/dev/null | grep -q libhello_gdblood; then echo yes; else echo no; fi)"
change four
step "debug build with an editor open" build --dev --opt=1
wants "this is version four" "play with an editor open" play
sleep 5
if kill -0 "$editor" 2>/dev/null; then note "the editor is still there" yes; else failed "the editor is still there" && tail -n 20 "$home/editor.log"; fi
kill "$editor" 2>/dev/null
wait "$editor" 2>/dev/null

# ---- How little Blood can do with. The PATH so far is the one of an app that was opened from Finder.
change five
see "build with an empty PATH" env PATH= "$blood" build hello_gdblood --emit cdylib --dev --opt=1 -o "$home/empty.dylib"
change six
see "build with no variables but HOME" env -i HOME="$HOME" "$blood" build hello_gdblood --emit cdylib --dev --opt=1 -o "$home/bare.dylib"

# ---- The `gdblood` command. First its parts, then as it is.
command="$home/gdblood_command"
cd "$game/pkg/gdblood_cli" || exit 1
step "build the gdblood command" "$blood" build gdblood_cli.main -o "$command"
note "size of it" "$(size "$command")"
cd "$examples" || exit 1
export BLOOD="$blood" GODOT="$godot"
# What gdblood writes names its folder, and it leaves alone what was copied. So here is a game that nobody has built yet.
fresh="$home/fresh"
cp -R "$in/repository" "$fresh"
rm -rf "$fresh/examples/.gdblood" "$fresh"/examples/*/gdblood_generated
cd "$fresh/examples" || exit 1
see "the command alone: help" env GDBLOOD_FOLDER="$fresh" "$command" --gdblood "$fresh" --help
see "the command alone: generate" env GDBLOOD_FOLDER="$fresh" "$command" --gdblood "$fresh" generate
see "the same files as on Linux" diff -r -x .made-by-gdblood "$in/repository/examples/hello_gdblood/gdblood_generated" hello_gdblood/gdblood_generated
see "the command alone: build" env GDBLOOD_FOLDER="$fresh" "$command" --gdblood "$fresh" build hello_gdblood
see "the launcher: help" "$fresh/gdblood" --help
see "the launcher: build" "$fresh/gdblood" build hello_gdblood
scripts="$fresh/scripts"
see "library_source.sh hash" "$scripts/library_source.sh" hash "$in/repository/examples"
see "library_source.sh hash on Linux" cat "$in/source_hash"
see "library_source.sh tools" "$scripts/library_source.sh" tools
see "library_source.sh check" "$scripts/library_source.sh" check "$fresh/examples" "$library" debug
see "author_lines_table.sh can-read" "$scripts/author_lines_table.sh" can-read
see "lines-clang --version" "$scripts/lines-clang" --version
see "lines-clang --gdblood-linker" "$scripts/lines-clang" --gdblood-linker
cd "$examples" || exit 1
see "debug build through lines-clang" env BLOOD_CC="$scripts/lines-clang" "$blood" build hello_gdblood --emit cdylib --dev --opt=1 -o "$home/lines_debug.dylib"
see "release build through lines-clang" env BLOOD_CC="$scripts/lines-clang" "$blood" build hello_gdblood --emit cdylib --release -o "$home/lines_release.dylib"
echo "::group::what gdblood's scripts ask of the system"
/bin/bash "$in/macos_native/what_scripts_need.sh"
echo "::endgroup::"
finish "$out/summary"
