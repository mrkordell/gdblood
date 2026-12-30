#!/usr/bin/env bash
# Clang stand-in that links Windows libraries on Linux, without any file of Microsoft's. Point BLOOD_CC at it:
#
#   GDBLOOD_LLVM_MINGW=/path/to/llvm-mingw BLOOD_CC="$PWD/gdblood/scripts/windows_from_linux_clang.sh" \
#     blood build my_game --emit cdylib --target windows-x64 -o my_game.dll
#
# GDBLOOD_LLVM_MINGW is an unpacked `ucrt` release of https://github.com/mstorsjo/llvm-mingw for this machine.
#
# Blood compiles for Windows anywhere, but links with the C runtime of Visual Studio. Here MinGW-w64 stands in for it: Blood's
# code stays as it is, C is compiled against MinGW's headers, and the linker gets MinGW's startup code and import libraries.
# In C the two have the same calling convention. The library then needs only files that come with Windows 10, while one that
# Visual Studio's libraries made also needs VCRUNTIME140.dll, which does not.
set -euo pipefail

if [[ ! -x "${GDBLOOD_LLVM_MINGW:-}/bin/clang" ]]; then
  echo "windows_from_linux_clang.sh: set GDBLOOD_LLVM_MINGW to an unpacked llvm-mingw (the ucrt one)" >&2
  exit 1
fi
clang="$GDBLOOD_LLVM_MINGW/bin/clang"
target=x86_64-w64-windows-gnu

compiles=0 links=0 has_code_of_blood=0
for arg in "$@"; do
  case "$arg" in
    -c | -E) compiles=1 ;;  # Blood compares the headers that both of them name.
    -shared) links=1 ;;
    *.ll) has_code_of_blood=1 ;;
  esac
done

if ((compiles && has_code_of_blood)); then exec "$clang" "$@"; fi
if ((!compiles && !links)); then exec "$clang" "$@"; fi

args=()
while (($#)); do
  case "$1" in
    --target=*-windows-msvc | -fms-runtime-lib=*) ;;
    -mno-incremental-linker-compatible) ;;
    # The libraries of Visual Studio. MinGW's driver names its own.
    -llegacy_stdio_definitions | -lmsvcrt | -lucrt | -lvcruntime) ;;
    -Wl,/Brepro) args+=(-Wl,--no-insert-timestamp) ;;
    -Wl,/OPT:REF) args+=(-Wl,--gc-sections) ;;
    -Wl,/OPT:SAFEICF) args+=(-Wl,--icf=safe) ;;
    -Wl,/DEBUG | -Wl,/pdbaltpath:*) ;;  # /PDB below says where.
    -Wl,/DEBUG:NONE) args+=(-Wl,--strip-debug) ;;
    # What MinGW does anyway, or has no need of.
    -Wl,/OPT:* | -Wl,/NODEFAULTLIB:* | -Wl,/MANIFEST:NO | -Wl,/INCREMENTAL:NO) ;;
    -Xlinker)
      shift
      case "$1" in
        # Not with -Wl, which would take a path apart at its commas.
        /IMPLIB:*) args+=(-Xlinker "--out-implib=${1#/IMPLIB:}") ;;
        /PDB:*) args+=(-Xlinker "--pdb=${1#/PDB:}") ;;
        *) echo "windows_from_linux_clang.sh: does not know the linker option $1" >&2 && exit 1 ;;
      esac
      ;;
    -Wl,/*) echo "windows_from_linux_clang.sh: does not know the linker option $1" >&2 && exit 1 ;;
    *) args+=("$1") ;;
  esac
  shift
done
if ((links)); then
  # Two names that only Visual Studio has. `__chkstk` touches the pages of a large stack frame, as MinGW's function does with
  # the same registers. `_fltused` says that there are floats, and nobody reads it, so any symbol will do.
  args+=(-Xlinker "-Xlink=/alternatename:__chkstk=___chkstk_ms" -Xlinker "-Xlink=/alternatename:_fltused=___chkstk_ms")
fi
exec "$clang" "--target=$target" "${args[@]}"
