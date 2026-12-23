#!/usr/bin/env bash
# Clang stand-in for Linux builds that players will run. Point BLOOD_CC at it:
#
#   GDBLOOD_LINUX_SYSROOT=/path/to/sysroot BLOOD_CC="$PWD/scripts/steam_linux_clang.sh" \
#     blood build hello_gdblood --emit cdylib -o libhello_gdblood.so
#
# Linking against the build machine's glibc makes a library that refuses to load on any older one,
# and Blood 0.0.19 has no setting for that: its manifest rejects these linker flags. The sysroot
# supplies an old glibc, and three flags change:
#   - packed relative relocations need glibc 2.36, so they are turned off;
#   - libpthread and libdl are separate libraries before glibc 2.34, so they are linked;
#   - the gnu2 TLS dialect is dropped, because older glibc loses float arguments on each thread's
#     first call into the library (anomalyco/blood#327).
set -euo pipefail

if [[ ! -d "${GDBLOOD_LINUX_SYSROOT:-}" ]]; then
  echo "steam_linux_clang.sh: set GDBLOOD_LINUX_SYSROOT to a directory with an old glibc's headers and libraries" >&2
  exit 1
fi

args=()
linking=1
for arg in "$@"; do
  case "$arg" in
    -mtls-dialect=gnu2) continue ;;
    -c | -E | -S | --version | -v | -dump* | -print-*) linking=0 ;;
  esac
  args+=("$arg")
done
if [[ "$linking" == 1 ]]; then
  args+=("-Wl,-z,nopack-relative-relocs" -lpthread -ldl)
fi

exec "${GDBLOOD_CLANG:-clang}" --sysroot="$GDBLOOD_LINUX_SYSROOT" "${args[@]}"
