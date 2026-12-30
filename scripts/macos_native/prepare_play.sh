#!/usr/bin/env bash
# On Linux: packs what play.sh needs on a Mac, the program `gdblood` and a game. GDBLOOD_ZIG as for macos_from_linux.sh.
#
#   scripts/macos_native/prepare_play.sh ARCHIVE
set -euo pipefail
archive="$(realpath -m "$1")"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/tools" "$work/play"
(cd "$root/pkg/gdblood_cli" && "$root/scripts/macos_from_linux.sh" blood build gdblood_cli.main --target macos-arm64 -o "$work/tools/gdblood")
"$root/scripts/play_test.sh" "$work/play" --prepare
cp -r "$root/scripts/macos_native" "$work"
tar -czf "$archive" -C "$work" .
