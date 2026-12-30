#!/usr/bin/env bash
# Builds on Linux what run.sh needs on Windows, into a new folder: libraries, a program that loads them without Godot, and two
# of the examples. Needs GDBLOOD_LLVM_MINGW, see ../windows_from_linux_clang.sh.
#
#   scripts/windows_check/build.sh FOLDER [GODOT]
#
# With a Godot for Linux it also makes a project that Linux has imported, as somebody would send a game to a friend.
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

# Two projects to compare with: one without an extension, and one with an extension without Blood.
mkdir -p "$folder/none" "$folder/plain/bin"
printf 'config_version=5\n[application]\nconfig/name="none"\n' >"$folder/none/project.godot"
printf 'config_version=5\n[application]\nconfig/name="plain"\n' >"$folder/plain/project.godot"
cat >"$folder/plain/plain.gdextension" <<'END'
[configuration]
entry_symbol = "plain_init"
compatibility_minimum = "4.7"
[libraries]
windows.x86_64 = "res://bin/plain.dll"
END
"$GDBLOOD_LLVM_MINGW/bin/x86_64-w64-mingw32-clang" -std=c11 -O1 -Wall -Wextra -Werror -shared \
  -Ipkg/gdblood_sys/godot_headers scripts/windows_check/plain_extension.c -o "$folder/plain/bin/plain.dll"
cp scripts/windows_check/run.sh "$folder"

# For processors without AVX2, which Godot itself still supports. Blood's default needs it.
mkdir "$folder/v2"
(cd examples && BLOOD_CPU=x86-64-v2 blood build hello_gdblood --emit cdylib --target windows-x64 -o "$folder/v2/hello_gdblood.dll")

if [[ -n "${2:-}" ]]; then
  # With a picture, so that there is something to import.
  sent="$folder/sent"
  cp -r "$folder/hello_gdblood" "$sent"
  echo '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><rect width="16" height="16"/></svg>' >"$sent/square.svg"
  (cd examples && env -u BLOOD_CC blood build hello_gdblood --emit cdylib -o "$sent/bin/libhello_gdblood.so")
  mkdir "$sent/.godot"
  echo "res://hello_gdblood.gdextension" >"$sent/.godot/extension_list.cfg"
  timeout 180 "$2" --headless --import --path "$sent"
  rm -r "$sent/.godot/editor" "$sent/bin/libhello_gdblood.so"
  find "$sent/.godot" -type f
fi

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
