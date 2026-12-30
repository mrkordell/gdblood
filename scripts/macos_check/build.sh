#!/usr/bin/env bash
# On Linux: builds what run.sh and downloaded.sh try on a Mac into a folder. GDBLOOD_ZIG as for macos_from_linux.sh.
#
#   scripts/macos_check/build.sh OUT
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
mkdir -p "$1"
out="$(realpath "$1")"

build() {
  "$root/scripts/macos_from_linux.sh" "${BLOOD:-blood}" build "$1" --emit cdylib "${@:3}" -o "$out/$2"
}
cd "$root/scripts/macos_check"
build macos_check check.debug.dylib --dev --opt=1 --target macos-arm64
build macos_check check.release.dylib --release --target macos-arm64
build macos_check check.release.x64.dylib --release --target macos-x64
cd "$root/examples"
../gdblood generate
for game in hello_gdblood callback_checks; do
  build "$game" "$game.debug.dylib" --dev --opt=1 --target macos-arm64
  build "$game" "$game.release.dylib" --release --target macos-arm64
done
build hello_gdblood hello_gdblood.release.x64.dylib --release --target macos-x64
