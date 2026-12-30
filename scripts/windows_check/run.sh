#!/usr/bin/env bash
# Runs on Windows, in Git's bash, what build.sh has built on Linux. Goes on after a failure, since each step says more.
#
#   run.sh GODOT_CONSOLE_EXE
set -uo pipefail

console="$1"
godot="${console%_console.exe}.exe"  # Without the program in between, so that a debugger and `timeout` get Godot itself.
cd "$(dirname "${BASH_SOURCE[0]}")"
mkdir -p work
failed=0

# Prints everything, and then what came of it. A step fails too if its output has the text in `never`, or lacks `wanted`.
never="Can't open GDExtension|GDExtension dynamic library not found|GDBLOOD_VERIFY_FAIL|GDBLOOD_CALLBACKS_FAIL"
step() {
  local name="$1" limit="$2" code=0
  shift 2
  echo "::group::$name"
  timeout "$limit" "$@" 2>&1 | tee work/step.log
  code="${PIPESTATUS[0]}"
  echo "::endgroup::"
  if ((code == 0)) && { grep -qE "$never" work/step.log || ! grep -qF "${wanted:-}" work/step.log; }; then code=1; fi
  if ((code)); then failed=1 && echo "FAILED ($code): $name"; else echo "ok: $name"; fi
}

# A new copy of a project. As `listed` it has the list of extensions that `gdblood build` writes, and Godot itself in its first import.
copy_project() {
  local project="$1" kind="$2" to="$3" file
  rm -rf "$to"
  mkdir -p "$(dirname "$to")"
  cp -r "$project" "$to"
  if [[ "$kind" == listed ]]; then
    mkdir -p "$to/.godot"
    for file in "$to"/*.gdextension; do echo "res://$(basename "$file")"; done >"$to/.godot/extension_list.cfg"
  fi
}

import_code() {
  timeout 180 "$console" --headless --import --path "$1" >work/import.log 2>&1
  echo $?
}

step "errors and threads without Godot" 120 ./host.exe trap.dll
step "a game's library without Godot" 60 ./host.exe hello_gdblood/bin/hello_gdblood.dll extension
for example in hello_gdblood callback_checks; do
  copy_project "$example" listed "work/$example"
  step "import $example" 180 "$console" --headless --import --path "work/$example"
  step "scene $example" 300 "$console" --headless --path "work/$example" --quit-after 100000
done

# It has no AVX2, but the processor here has, so this only shows that it works.
copy_project hello_gdblood listed "work/v2"
cp v2/hello_gdblood.dll work/v2/bin/
step "library for x86-64-v2, without Godot" 60 ./host.exe v2/hello_gdblood.dll extension
step "library for x86-64-v2, scene" 120 "$console" --headless --path work/v2 --quit-after 100000

# The library reads the .gdextension file on the disk, and says so if that names it for another kind of build than it is.
for folder in "plain" "a folder with é and ł"; do
  copy_project hello_gdblood listed "work/$folder/game"
  sed -i 's/^windows\.release.*/windows.release.x86_64 = "res:\/\/bin\/another.dll"/' "work/$folder/game/hello_gdblood.gdextension"
  wanted="is a release build, but hello_gdblood.gdextension names it for debug" \
    step "files beside the library in $folder" 120 "$console" --headless --path "work/$folder/game" --quit-after 100000
done

# Godot up to 4.8 crashes at the end of an import that finds a new extension (godotengine/godot#111645), whoever made it. Each
# import has a project of its own, three times: `first` has never been imported, and `again` is imported once more.
# A project sent from Linux comes with the `whole` .godot folder that Linux made, or with only the list of extensions from it.
echo "exit codes of imports:"
first_plain=0 first_ours=0
for try in 1 2 3; do
  for project in none plain hello_gdblood callback_checks; do
    copy_project "$project" first "work/first"
    first="$(import_code work/first)"
    again="$(import_code work/first)"
    listed=-
    if [[ "$project" != none ]]; then
      copy_project "$project" listed "work/listed"
      listed="$(import_code work/listed)"
    fi
    echo "  $try $project: first $first, again $again, listed $listed"
    if [[ "$again" != 0 || ("$listed" != 0 && "$listed" != -) || ("$project" == none && "$first" != 0) ]]; then failed=1; fi
    if [[ "$first" != 0 ]]; then case "$project" in plain) ((++first_plain)) ;; none) ;; *) ((++first_ours)) ;; esac; fi
  done
done
if [[ -d sent ]]; then
  for try in 1 2 3; do
    for kind in whole listed; do
      for start in import play edit; do
        rm -rf work/sent
        cp -r sent work/sent
        if [[ "$kind" == listed ]]; then find work/sent/.godot -mindepth 1 ! -name extension_list.cfg -delete; fi
        case "$start" in
          import) options=(--import) ;;
          play) options=(--quit-after 100000) ;;
          edit) options=(--editor --quit-after 600) ;;
        esac
        timeout 180 "$console" --headless "${options[@]}" --path work/sent >work/sent.log 2>&1
        code=$?
        errors="$(grep -c 'ERROR' work/sent.log)"
        echo "  $try sent from Linux, .godot $kind, $start: $code, $errors errors"
        if ((code || errors)); then grep -A 2 'ERROR' work/sent.log | head -n 12; fi
        if ((code)); then failed=1; fi
      done
    done
  done
fi
echo "first imports that failed: $first_plain of 3 without Blood, $first_ours of 6 with it"
if ((first_ours && !first_plain)); then failed=1 && echo "FAILED: only ours crash"; fi

# Where it crashes. Godot comes without symbols, but the same offsets in it mean the same place.
cdb="/c/Program Files (x86)/Windows Kits/10/Debuggers/x64/cdb.exe"
if [[ -x "$cdb" ]]; then
  # At the start: stop at a bad access, say where, and quit.
  printf 'sxe -c ".echo STACK; .exr -1; kc 60; k 60; ~*kc 12; q" av\nsxi ld\ng\nq\n' >work/cdb.txt
  for project in plain hello_gdblood; do
    copy_project "$project" first "work/first"
    echo "::group::the stack of the first import of $project"
    timeout 240 "$cdb" -y nothing -cf work/cdb.txt "$(cygpath -w "$godot")" --headless --import --path "$(cygpath -w "$PWD/work/first")" 2>&1 |
      sed -n '/STACK/,$p' | head -n 250
    echo "::endgroup::"
  done
else
  echo "no debugger here: $(ls "/c/Program Files (x86)/Windows Kits/10/" 2>&1 | tr '\n' ' ')"
fi

# The editor with nobody to end it has to be there after 45 seconds, which `timeout` says with 124. And it has to end when asked.
for kind in first listed; do
  copy_project hello_gdblood "$kind" "work/editor"
  timeout 45 "$godot" --headless --editor --path work/editor --log-file "$(cygpath -w "$PWD/work/editor.log")" >/dev/null 2>&1
  code=$?
  echo "editor, $kind, not asked to end: $code"
  if ((code != 124)); then failed=1 && tail -n 20 work/editor.log; fi
  copy_project hello_gdblood "$kind" "work/editor2"
  timeout 180 "$console" --headless --editor --path work/editor2 --quit-after 600 >work/editor.log 2>&1
  code=$?
  echo "editor, $kind, ends after 600 frames: $code"
  if [[ "$kind" == listed ]] && ((code)); then failed=1 && tail -n 20 work/editor.log; fi
done

# It ends the process on Linux too, so this is only to know.
echo "::group::a full stack"
timeout 60 ./host.exe trap.dll deep
echo "ended with $?"
echo "::endgroup::"
exit "$failed"
