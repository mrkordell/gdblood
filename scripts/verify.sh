#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
# Several copies may run at once, so nothing goes to a fixed name outside the repository.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

echo "[1/7] Repository invariants"
python3 scripts/check_invariants.py
python3 scripts/check_signatures.py

echo "[2/7] Compile the C11 layer (every supported Godot header) with -Werror"
for godot_dump in third_party/godot/*/; do
  for source in gdextension_dispatch library_builds author_lines_linux crash_log_linux live_answers live_resources; do
    # With optimization, some have the code of release builds.
    for level in 0 2; do
      clang -std=c11 "-O$level" -Wall -Wextra -Werror -fPIC \
        -Ipkg/gdblood_sys \
        -I"$godot_dump" \
        -c "pkg/gdblood_sys/$source.c" \
        -o "$work/$source.o"
    done
  done
done

echo "[3/7] Compile & run C11 dispatch mock tests (every supported Godot header)"
for godot_dump in third_party/godot/*/; do
  # What a debug build has more than a release build is told apart by the optimization.
  for level in 0 2; do
    clang -std=c11 -Wall -Wextra -Werror -g "-O$level" -fsanitize=address,undefined -DGDBLOOD_MOCK_TEST \
      -Ipkg/gdblood_sys \
      -I"$godot_dump" \
      pkg/gdblood_sys/gdextension_dispatch.c \
      pkg/gdblood_sys/author_lines_linux.c \
      pkg/gdblood_sys/crash_log_linux.c \
      pkg/gdblood_sys/tests/dispatch_mock_test.c \
      -lm -pthread -ldl \
      -o "$work/dispatch_mock_test"
    "$work/dispatch_mock_test"
  done
done

BLOOD="${BLOOD:-blood}"
if ! command -v "$BLOOD" >/dev/null 2>&1 && [[ -x "$HOME/.blood/bin/blood" ]]; then
  BLOOD="$HOME/.blood/bin/blood"
fi

export BLOOD

echo "[4/7] Check generated bindings for drift, and codegen against every supported Godot API"
"$BLOOD" run gdblood_codegen.main -- --check third_party/godot/4.7-stable/extension_api.json pkg/gdblood/generated
codegen_out="$work/codegen"
mkdir "$codegen_out"
for godot_dump in third_party/godot/*/; do
  "$BLOOD" run gdblood_codegen.main -- "${godot_dump}extension_api.json" "$codegen_out"
done

echo "[5/7] Blood check, lint, and test"
"$BLOOD" check
# Named files, because the generated ones repeat Godot's own signatures.
"$BLOOD" lint pkg/gdblood/*.blood pkg/gdblood_sys/*.blood pkg/gdblood_codegen/*.blood
"$BLOOD" test
# The examples are a workspace of their own, like any game's.
(cd examples && ../gdblood generate && "$BLOOD" check && "$BLOOD" test && "$BLOOD" lint ./*/*.blood)
# The `gdblood` command is a workspace of its own, so that no game loads it.
(cd pkg/gdblood_cli && "$BLOOD" check && "$BLOOD" lint && "$BLOOD" test)
python3 scripts/compare_lists_with_blood_map.py examples hello_gdblood hello_ui callback_checks csharp_interop inspector

echo "[6/7] Build the examples, and a new game outside the repository"
examples=(hello_gdblood hello_ui callback_checks inspector)
for example in "${examples[@]}"; do (cd examples && ../gdblood build "$example"); done
# The C# example needs a .NET build of Godot. Its library is built here, where Blood still has its cache.
IFS=: read -ra godot_binaries <<<"${GODOT:-}"
has_dotnet_godot=0
for godot in "${godot_binaries[@]}"; do
  if [[ "$("$godot" --version)" == *.mono.* ]]; then has_dotnet_godot=1; fi
done
if ((has_dotnet_godot)); then (cd examples && ../gdblood build csharp_interop); fi
# This path once looked like gdblood's own, whose lines no error names.
new_game="$work/pkg/gdblood-games"
mkdir -p "$new_game" "$work/reload" "$work/reload_debug" "$work/big"
# What a build leaves out must not change what it keeps.
python3 scripts/check_signatures.py examples/.gdblood/engine/gdblood/generated
scripts/gdblood_command_test.sh "$new_game"
mkdir "$work/at_once"
scripts/commands_at_once_test.sh "$work/at_once"
scripts/live_reload_test.sh build "$work/reload"
scripts/live_reload_test.sh build "$work/reload_debug" --debug
scripts/big_game_test.sh build "$work/big"

mkdir "$work/stress"
scripts/storage_stress_test.sh "$work/stress"

skipped=""
if [[ -n "${GODOT:-}" ]]; then
  for godot in "${godot_binaries[@]}"; do
    echo "[7/7] Run headless verifiers on Godot $("$godot" --version)"
    # Builds with the same minor version share one editor help cache, and an import that
    # finds another build's cache can crash on exit, with or without an extension
    # (godotengine/godot#126531). So each binary starts with an empty cache of its own.
    XDG_CACHE_HOME="$(mktemp -d "$work/godot_cache.XXXXXX")"
    export XDG_CACHE_HOME
    scripts/made_up_properties.sh --check "$godot"
    for example in "${examples[@]}"; do
      "$godot" --headless --import --path "examples/$example/godot_project"
      # The limit only matters when a scene fails to quit by itself.
      "$godot" --headless --path "examples/$example/godot_project" --quit-after 100000
    done
    "$godot" --headless --path examples/hello_gdblood/godot_project --script create_free_test.gd
    "$godot" --headless --path examples/callback_checks/godot_project --script row_list_test.gd -- 10
    "$godot" --headless --path examples/callback_checks/godot_project --script value_methods_test.gd
    # Quits while a background job runs. `timeout` turns a wait without end into a failure.
    timeout 60 "$godot" --headless --path examples/callback_checks/godot_project --script job_quit_test.gd
    "$godot" --headless --path examples/callback_checks/godot_project --script many_objects_test.gd
    "$godot" --headless --path examples/callback_checks/godot_project --script text_files_test.gd
    # Files that cannot grow over 64 KiB, in place of a full disk. `cat` has no limit, so a long log gets the output too.
    (
      trap '' XFSZ
      ulimit -f 64
      "$godot" --headless --path examples/callback_checks/godot_project --script text_files_test.gd -- full 2>&1
    ) | cat
    # Each kind of trap in a run of its own, with so little memory that a list cannot grow.
    for change in push add_while_read edit_while_read add_page_to; do
      (
        ulimit -v 4000000
        # In a .NET build of Godot, the runtime would otherwise reserve most of that for itself.
        export DOTNET_GCHeapHardLimit=0x4000000
        "$godot" --headless --path examples/callback_checks/godot_project --script storage_trap_test.gd -- "$change" 2>&1 |
          tee "$work/storage_trap.log"
      )
      grep -q GDBLOOD_TRAP_PASS "$work/storage_trap.log"
    done
    timeout 300 "$godot" --headless --path examples/callback_checks/godot_project --script author_lines_test.gd -- release
    scripts/crash_log_test.sh "$(mktemp -d "$work/crash_log.XXXXXX")" "$godot"
    GDBLOOD_INSPECTOR=1 timeout 300 "$godot" --headless --editor --path examples/inspector/godot_project
    (
      cd "$new_game/space-race"
      GODOT="$(realpath "$(command -v "$godot")")" gdblood/gdblood run -- --headless --quit-after 10 2>&1 |
        tee "$new_game/log"
      if grep -q ERROR "$new_game/log"; then exit 1; fi
      # What an import writes about a script, which Godot itself says nothing of when it is C#.
      scripts="godot/.godot/global_script_class_cache.cfg"
      mkdir -p godot/.godot
      printf 'list=[{\n"base": &"Node",\n"class": &"Main",\n"icon": "",\n"is_abstract": false,\n"is_tool": false,\n"language": &"C#",\n"path": "res://Twin.cs"\n}]\n' >"$scripts"
      GODOT="$(realpath "$(command -v "$godot")")" gdblood/gdblood run -- --headless --quit-after 10 2>&1 |
        tee "$new_game/log"
      grep -qF 'WARNING: res://Twin.cs has a global class `Main`, and so has the Blood code.' "$new_game/log"
      rm "$scripts"
      # A mistake is reported with its line.
      sed -i 's/^    me.set_button(button)$/&\n    gdblood.Label.none().set_text("nobody") \/\/ mistake/' space_race/main.blood
      line="$(grep -n '// mistake$' space_race/main.blood | cut -d: -f1 | head -n 1)"
      GODOT="$(realpath "$(command -v "$godot")")" gdblood/gdblood run -- --headless --quit-after 10 2>&1 |
        tee "$new_game/log"
      grep -qF "(space_race/main.blood:$line)" "$new_game/log"
      mkdir -p "$new_game/exported" godot/addons/other_build
      # Any program can stand in for Godot's template, which copying does not run.
      printf '[preset.0]\nname="Linux"\nplatform="Linux"\nexport_filter="all_resources"\ninclude_filter=""\nexclude_filter=""\n[preset.0.options]\nbinary_format/architecture="%s"\ncustom_template/release="%s"\n' \
        "$(uname -m | sed s/aarch64/arm64/)" "$(realpath "$(type -P true)")" >godot/export_presets.cfg
      # One library for everything, which another command replaces with a debug build in the middle of the export.
      cp godot/space_race.gdextension godot/project.godot "$new_game/"
      sed -i -e '/^linux\.release/d' -e 's/^linux\.debug\./linux./' godot/space_race.gdextension
      sed -i 's|^enabled=.*|enabled=PackedStringArray("res://addons/gdblood/plugin.cfg", "res://addons/other_build/plugin.cfg")|' godot/project.godot
      cp "$ROOT/scripts/other_build_test_plugin.gd" godot/addons/other_build/plugin.gd
      printf '[plugin]\nname="other_build"\ndescription=""\nauthor=""\nversion="1"\nscript="plugin.gd"\n' >godot/addons/other_build/plugin.cfg
      gdblood/gdblood build --debug
      exported="$new_game/exported/libspace_race.debug.so"
      "$godot" --headless --path godot --export-release Linux "$new_game/exported/game" 2>&1 | tee "$new_game/log"
      if grep -q ERROR "$new_game/log"; then exit 1; fi
      grep -q OTHER_BUILD "$new_game/log" && grep -q nobody "$exported"
      if readelf -S --wide "$exported" | grep -q '\.debug_line'; then exit 1; fi
      readelf -S --wide godot/bin/libspace_race.debug.so | grep -q '\.debug_line'
      [[ -z "$(ls .gdblood/export)" ]]
      # A wrong library makes Godot fail, and does not keep the name a game would load.
      for wrong in "$exported" "$new_game/exported/game.zip"; do
        program="${wrong/%libspace_race.debug.so/game}"
        # What other_build left there is not a build of ours.
        rm godot/bin/libspace_race.debug.so*
        gdblood/gdblood build --debug
        if OTHER_BUILD_LATE=1 "$godot" --headless --path godot --export-release Linux "$program" >"$new_game/log" 2>&1; then
          exit 1
        fi
        grep -q "ERROR: gdblood: $wrong " "$new_game/log"
        [[ ! -e "$wrong" && -e "$wrong.wrong" ]]
      done
      rm godot/bin/libspace_race.debug.so*
      gdblood/gdblood build --debug
      "$godot" --headless --path godot --export-release Linux "$new_game/exported/game.zip"
      cp "$new_game/space_race.gdextension" "$new_game/project.godot" godot/
      rm -r godot/addons/other_build "$new_game/exported" godot/bin/libspace_race.debug.so*
      gdblood/gdblood build
      export_pack() { "$godot" --headless --path godot --export-pack Linux "$new_game/game.pck" 2>&1 | tee "$new_game/log"; }
      export_pack
      if grep -q ERROR "$new_game/log"; then exit 1; fi
      # An export deletes what one that crashed has left, and nothing else.
      mkdir -p "$new_game/mine/2024" .gdblood/export/{notes,2024,999999999}
      touch "$new_game/mine/2024/file" .gdblood/export/{notes,2024,999999999}/file
      printf 'Written by gdblood.\nfile file\n' | tee "$new_game/mine/2024/.made-by-gdblood" >.gdblood/export/999999999/.made-by-gdblood
      ln -s "$new_game/mine/2024" .gdblood/export/999999998
      export_pack
      if grep -q ERROR "$new_game/log"; then exit 1; fi
      [[ -e .gdblood/export/notes/file && -e .gdblood/export/2024/file && ! -e .gdblood/export/999999999 ]]
      rm -r .gdblood/export
      ln -s "$new_game/mine" .gdblood/export
      if export_pack; then exit 1; fi
      grep -q 'ERROR: gdblood: There is a link in the path' "$new_game/log"
      rm .gdblood/export
      # Of what Godot converted only its own files go, and nothing behind a link.
      mkdir godot/.godot/exported/77
      touch godot/.godot/exported/77/file
      # As a full disk leaves it.
      truncate -s 0 .gdblood/converted-*
      export_pack
      if grep -q ERROR "$new_game/log"; then exit 1; fi
      [[ -e godot/.godot/exported/77/file ]]
      rm -r godot/.godot/exported/77 .gdblood/converted-*
      mv godot/.godot "$new_game/linked"
      ln -s "$new_game/linked" godot/.godot
      find -L godot/.godot/exported -type f | sort >"$new_game/before"
      if export_pack; then exit 1; fi
      grep -q 'ERROR: gdblood: Godot has scenes in .* link' "$new_game/log"
      find -L godot/.godot/exported -type f | sort | comm -23 "$new_game/before" - >"$new_game/gone"
      [[ -s "$new_game/before" && ! -s "$new_game/gone" && -e "$new_game/mine/2024/file" ]]
      rm godot/.godot
      mv "$new_game/linked" godot/.godot
      # Godot passes what the plugin runs through a shell.
      odd="$new_game/a\$HOME \"b\" \`c\`"$'\n'd
      cp -r . "$odd"
      (cd "$odd" && export_pack)
      if grep -q ERROR "$new_game/log"; then exit 1; fi
      rm -r "$odd"
      # An export that fails before it has a folder of its own deletes nothing.
      sed -i '/^linux\.release/d' godot/space_race.gdextension
      files="$(ls godot)"
      if export_pack; then exit 1; fi
      grep -q 'ERROR: gdblood: .* names no library for this platform' "$new_game/log"
      [[ "$(ls godot)" == "$files" ]]
      cp "$new_game/space_race.gdextension" godot/
      sed -i '/\/\/ mistake$/d' space_race/main.blood
      # Godot drops the value of a field that the editor's library lacks, and keeps the scene it converted that way.
      cp godot/main.tscn space_race/main.blood "$new_game/"
      sed -i '0,/type="Main"/{/type="Main"/a test_speed = 55
      }' godot/main.tscn
      gdblood/gdblood build
      export_pack
      if grep -q test_speed "$new_game/game.pck"; then exit 1; fi
      sed -i 's/^    pub clicks: i64 = 0$/&\n    @gdblood.Class(export) pub test_speed: i64 = 1/' space_race/main.blood
      if export_pack; then exit 1; fi
      grep -q 'ERROR: gdblood: .*Run `gdblood build`, then export again' "$new_game/log"
      gdblood/gdblood build
      export_pack
      grep -q test_speed "$new_game/game.pck"
      # Without the plugin an export would ship the library of the last one, if the build had left it there.
      mkdir "$new_game/exported"
      "$godot" --headless --path godot --export-release Linux "$new_game/exported/game"
      [[ -e godot/bin/libspace_race.so ]]
      cp "$new_game/main.blood" space_race/
      cp "$new_game/main.tscn" godot/
      gdblood/gdblood build
      [[ ! -e godot/bin/libspace_race.so && ! -e godot/bin/libspace_race.so.made-from ]]
      cp godot/project.godot "$new_game/"
      sed -i '/^enabled=/d' godot/project.godot
      if "$godot" --headless --path godot --export-release Linux "$new_game/exported/game"; then exit 1; fi
      cp "$new_game/project.godot" godot/
      rm -r "$new_game/exported"
    )
    scripts/live_reload_test.sh run "$work/reload" "$godot" 100
    scripts/live_resources_test.sh "$work/reload" "$godot"
    scripts/big_game_test.sh run "$work/big" "$godot"
    if [[ "$("$godot" --version)" == *.mono.* ]]; then
      # A copy, because a newer Godot writes its own version into the project file.
      project="$(mktemp -d "$work/csharp.XXXXXX")/project"
      cp -r examples/csharp_interop/godot_project "$project"
      # Without reuse, no build process stays behind.
      dotnet build "$project/CSharpInterop.csproj" -nodeReuse:false
      "$godot" --headless --import --path "$project"
      # Without its C# code the scene would run and say nothing.
      "$godot" --headless --path "$project" --quit-after 1000 2>&1 | tee "$work/csharp.log"
      grep -q "^INTEROP_PASS" "$work/csharp.log"
    fi
    # Explanations need the words of Blood and of this Godot.
    mistakes="$(mktemp -d "$work/mistakes.XXXXXX")"
    GODOT="$(realpath "$(command -v "$godot")")" python3 scripts/check_command_test.py "$mistakes"
    GODOT="$(realpath "$(command -v "$godot")")" python3 scripts/play_command_test.py "$mistakes/ball"
    GODOT="$(realpath "$(command -v "$godot")")" python3 scripts/play_server_test.py "$mistakes/ball"
  done
  GODOT="$(realpath "$(command -v "${godot_binaries[0]}")")" python3 scripts/check_docs_test.py "$new_game/space-race"
  # Most of the above ran release builds. A debug build finds the author's lines by other means.
  (cd examples && ../gdblood build callback_checks --debug)
  mkdir "$work/stuck"
  printf '#!/bin/sh\nsleep 1000\n' >"$work/stuck/addr2line"
  chmod +x "$work/stuck/addr2line"
  for godot in "${godot_binaries[@]}"; do
    XDG_CACHE_HOME="$(mktemp -d "$work/godot_cache.XXXXXX")"
    export XDG_CACHE_HOME
    timeout 300 "$godot" --headless --path examples/callback_checks/godot_project --script author_lines_test.gd -- debug
    # Five errors with a program that never answers. Waiting for it once is allowed.
    PATH="$work/stuck:$PATH" timeout 60 "$godot" --headless --path examples/callback_checks/godot_project \
      --script author_lines_test.gd -- stuck
    scripts/live_reload_test.sh run "$work/reload_debug" "$godot" 100
    if command -v "${GDB:-gdb}" >/dev/null; then
      scripts/gdb_blood_values_test.sh "$godot" "${GDB:-gdb}"
    else
      skipped="Skipped: Blood values in gdb, which is not installed (or set GDB=/path/to/gdb)"
    fi
    "$godot" --headless --path examples/callback_checks/godot_project --quit-after 100000
  done
else
  skipped="Skipped: everything in Godot (set GODOT=/path/to/godot-4.7:/path/to/godot-4.8)"
fi

if [[ -n "$skipped" ]]; then echo "$skipped"; fi
if ((!has_dotnet_godot)); then
  echo "Skipped the C# example: GODOT names no .NET build of Godot"
fi
echo "ok: gdblood verification gate passed"
