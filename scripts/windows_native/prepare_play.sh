#!/usr/bin/env bash
# Makes on Linux what play_on_pc.ps1 needs on Windows: the program `gdblood`, the one that Blood takes for Clang, and a game.
#
#   GDBLOOD_LLVM_MINGW=/path/to/llvm-mingw scripts/windows_native/prepare_play.sh FOLDER    FOLDER is an empty one
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
to="$(cd "$1" && pwd)"
flags=(-std=c11 -Wall -Wextra -Werror -Os)
mkdir "$to/tools" "$to/play"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

"${CC:-clang}" "${flags[@]}" "$ROOT/scripts/windows_native/gdblood_clang.c" -o "$work/gdblood-clang"
"$GDBLOOD_LLVM_MINGW/bin/x86_64-w64-mingw32-clang" "${flags[@]}" -s -municode "$ROOT/scripts/windows_native/gdblood_clang.c" -o "$to/tools/gdblood-clang.exe"
(cd "$ROOT/pkg/gdblood_cli" && BLOOD_CC="$work/gdblood-clang" blood build gdblood_cli.main --target windows-x64 -o "$to/tools/gdblood.exe")

"$ROOT/scripts/play_test.sh" "$to/play" --prepare
cp -r "$ROOT/scripts/windows_native" "$to"
