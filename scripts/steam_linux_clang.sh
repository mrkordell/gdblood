#!/usr/bin/env bash
# Clang stand-in for Linux builds that players will run. Point BLOOD_CC at it:
#
#   GDBLOOD_LINUX_SYSROOT=/path/to/sysroot BLOOD_CC="$PWD/gdblood/scripts/steam_linux_clang.sh" \
#     gdblood/gdblood build --exports
#
# Linking against the build machine's glibc makes a library that refuses to load on any older one,
# and Blood has no setting for that: a manifest may not name these linker flags. The sysroot
# supplies an old glibc, and two things change for it:
#   - packed relative relocations need glibc 2.36, so they are turned off;
#   - libpthread and libdl are separate libraries before glibc 2.34, so they are linked.
set -euo pipefail

if [[ ! -d "${GDBLOOD_LINUX_SYSROOT:-}" ]]; then
  echo "steam_linux_clang.sh: set GDBLOOD_LINUX_SYSROOT to a directory with an old glibc's headers and libraries" >&2
  exit 1
fi

args=()
linking=1
for arg in "$@"; do
  case "$arg" in
    -c | -E | -S | --version | -v | -dump* | -print-*) linking=0 ;;
  esac
  args+=("$arg")
done
if [[ "$linking" == 1 ]]; then
  args+=("-Wl,-z,nopack-relative-relocs" -lpthread -ldl)
fi

exec "${GDBLOOD_CLANG:-clang}" --sysroot="$GDBLOOD_LINUX_SYSROOT" "${args[@]}"
