#!/usr/bin/env bash
# On Linux: builds what run.sh tries on a Mac, for `macos-arm64`, into a folder. GDBLOOD_ZIG as for macos_from_linux.sh.
#
#   scripts/macos_check/build.sh OUT
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
mkdir -p "$1"
out="$(realpath "$1")"

build() {
  "$root/scripts/macos_from_linux.sh" "${BLOOD:-blood}" build "$1" --emit cdylib "${@:3}" --target macos-arm64 -o "$out/$2"
}
cd "$root/scripts/macos_check"
build macos_check check.debug.dylib --dev --opt=1
build macos_check check.release.dylib --release
cd "$root/examples"
../gdblood generate
for game in hello_gdblood callback_checks; do
  build "$game" "$game.debug.dylib" --dev --opt=1
  build "$game" "$game.release.dylib" --release
done
