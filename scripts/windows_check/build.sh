#!/usr/bin/env bash
# Builds on Linux what run.sh needs on Windows, into a new folder: libraries, a program that loads them without Godot, and two
# of the examples. Needs GDBLOOD_LLVM_MINGW, see ../windows_from_linux_clang.sh.
#
#   scripts/windows_check/build.sh FOLDER
set -euo pipefail

folder="$(realpath -m "$1")"
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
export BLOOD_CC="$PWD/scripts/windows_from_linux_clang.sh"
examples=(hello_gdblood callback_checks)
mkdir "$folder"

# `gdblood` builds itself for this computer.
env -u BLOOD_CC ./gdblood --in examples generate
for example in "${examples[@]}"; do
  cp -r "examples/$example/godot_project" "$folder/$example"
  rm -rf "$folder/$example/.godot" "$folder/$example/bin"
  mkdir "$folder/$example/bin"
  (cd examples && blood build "$example" --emit cdylib --target windows-x64 -o "$folder/$example/bin/$example.dll")
  # Here and not in the example itself, which should only list what has been seen to run.
  printf 'windows.%s.x86_64 = "res://bin/'"$example"'.dll"\n' debug release >>"$folder/$example/$example.gdextension"
done

# A package by itself, so not inside this workspace.
package="$(mktemp -d)"
trap 'rm -rf "$package"' EXIT
cp scripts/windows_check/*.blood "$package"
(cd "$package" && blood build trap --emit cdylib --target windows-x64 -o "$folder/trap.dll")
"$GDBLOOD_LLVM_MINGW/bin/x86_64-w64-mingw32-clang" -std=c11 -O1 -Wall -Wextra -Werror scripts/windows_check/host.c -o "$folder/host.exe"
cp scripts/windows_check/run.sh "$folder"

# A plain Windows 10 has these, and no VCRUNTIME140.dll. A runner of GitHub has that too, so it would not notice.
missing=0
while IFS= read -r library; do
  while IFS= read -r needed; do
    case "${needed,,}" in
      kernel32.dll | ws2_32.dll | bcrypt.dll | api-ms-win-core-synch-l1-2-0.dll | api-ms-win-crt-*-l1-1-0.dll) ;;
      *) echo "$library needs $needed, which Windows may not have" >&2 && missing=1 ;;
    esac
  done < <("$GDBLOOD_LLVM_MINGW/bin/llvm-readobj" --coff-imports "$library" | awk '$1 == "Name:" { print $2 }')
done < <(find "$folder" -name '*.dll' -o -name '*.exe')
exit "$missing"
