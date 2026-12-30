#!/usr/bin/env bash
# Builds the small portable C11 `.blood` script host shared library (`libblood_host`).
#
#   scripts/build_blood_host.sh [OUTPUT_PATH]
#
# Defaults to building for the current host OS into `starter/godot/addons/gdblood/bin/`.
# Set CC / BLOOD_CC to pick the compiler (default: clang) and TARGET_OS=linux|macos|windows
# when cross-compiling (for example with llvm-mingw or macOS clang).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CC="${CC:-${BLOOD_CC:-clang}}"
TARGET_OS="${TARGET_OS:-}"
if [[ -z "$TARGET_OS" ]]; then
  case "$(uname -s)" in
    Linux) TARGET_OS=linux ;;
    Darwin) TARGET_OS=macos ;;
    MINGW*|MSYS*|CYGWIN*) TARGET_OS=windows ;;
    *) echo "build_blood_host.sh: unsupported OS $(uname -s)" >&2; exit 1 ;;
  esac
fi

ARCH="${TARGET_ARCH:-$(uname -m)}"
case "$ARCH" in
  amd64) ARCH=x86_64 ;;
  aarch64) ARCH=arm64 ;;
esac

case "$TARGET_OS" in
  linux) ext=so ;;
  macos) ext=dylib ;;
  windows) ext=dll ;;
  *) echo "build_blood_host.sh: TARGET_OS must be linux, macos, or windows" >&2; exit 1 ;;
esac

OUT="${1:-$ROOT/starter/godot/addons/gdblood/bin/libblood_host.$TARGET_OS.$ARCH.$ext}"
mkdir -p "$(dirname "$OUT")"

SRCS=(
  "$ROOT/pkg/gdblood_sys/blood_script_parse.c"
  "$ROOT/pkg/gdblood_sys/blood_host.c"
)
INCLUDES=(
  "-I$ROOT/pkg/gdblood_sys"
  "-I$ROOT/third_party/godot/4.7-stable"
)

case "$TARGET_OS" in
  linux)
    "$CC" -std=c11 -O2 -Wall -Wextra -Werror -fPIC -shared "${INCLUDES[@]}" "${SRCS[@]}" -lpthread -o "$OUT"
    ;;
  macos)
    "$CC" -std=c11 -O2 -Wall -Wextra -Werror -fPIC -dynamiclib "${INCLUDES[@]}" "${SRCS[@]}" -lpthread -o "$OUT"
    ;;
  windows)
    "$CC" -std=c11 -O2 -Wall -Wextra -Werror -shared "${INCLUDES[@]}" "${SRCS[@]}" -o "$OUT"
    ;;
esac

echo "built $OUT ($(wc -c < "$OUT") bytes)"
