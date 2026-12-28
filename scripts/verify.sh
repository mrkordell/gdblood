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
  for source in gdextension_dispatch library_builds author_lines_linux; do
    clang -std=c11 -Wall -Wextra -Werror -fPIC \
      -Ipkg/gdblood_sys \
      -I"$godot_dump" \
      -c "pkg/gdblood_sys/$source.c" \
      -o "$work/$source.o"
  done
done

echo "[3/7] Compile & run C11 dispatch mock tests (every supported Godot header)"
for godot_dump in third_party/godot/*/; do
  clang -std=c11 -Wall -Wextra -Werror -g -fsanitize=address,undefined -DGDBLOOD_MOCK_TEST \
    -Ipkg/gdblood_sys \
    -I"$godot_dump" \
    pkg/gdblood_sys/gdextension_dispatch.c \
    pkg/gdblood_sys/author_lines_linux.c \
    pkg/gdblood_sys/tests/dispatch_mock_test.c \
    -lm -pthread -ldl \
    -o "$work/dispatch_mock_test"
  "$work/dispatch_mock_test"
done

BLOOD="${BLOOD:-blood}"
if ! command -v "$BLOOD" >/dev/null 2>&1 && [[ -x "$HOME/.blood/bin/blood" ]]; then
  BLOOD="$HOME/.blood/bin/blood"
fi

export BLOOD
# Blood can load this workspace once its games have their generated files.
./gdblood generate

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
"$BLOOD" lint pkg/gdblood/*.blood pkg/gdblood_sys/*.blood pkg/gdblood_codegen/*.blood examples/*/*.blood
"$BLOOD" test
# The `gdblood` command is a workspace of its own, so that no game loads it.
(cd pkg/gdblood_cli && "$BLOOD" check && "$BLOOD" lint && "$BLOOD" test)
python3 scripts/compare_lists_with_blood_map.py . examples/*/

echo "[6/7] Build the examples, and a new game outside the repository"
examples=(hello_gdblood hello_ui callback_checks)
for example in "${examples[@]}"; do ./gdblood build "$example"; done
# The C# example needs a .NET build of Godot. Its library is built here, where Blood still has its cache.
IFS=: read -ra godot_binaries <<<"${GODOT:-}"
has_dotnet_godot=0
for godot in "${godot_binaries[@]}"; do
  if [[ "$("$godot" --version)" == *.mono.* ]]; then has_dotnet_godot=1; fi
done
if ((has_dotnet_godot)); then ./gdblood build csharp_interop; fi
mkdir "$work/new_game" "$work/reload"
scripts/gdblood_command_test.sh "$work/new_game"
scripts/live_reload_test.sh build "$work/reload"

mkdir "$work/stress"
scripts/storage_stress_test.sh "$work/stress"

if [[ -n "${GODOT:-}" ]]; then
  for godot in "${godot_binaries[@]}"; do
    echo "[7/7] Run headless verifiers on Godot $("$godot" --version)"
    # Builds with the same minor version share one editor help cache, and an import that
    # finds another build's cache can crash on exit, with or without an extension
    # (godotengine/godot#126531). So each binary starts with an empty cache of its own.
    XDG_CACHE_HOME="$(mktemp -d "$work/godot_cache.XXXXXX")"
    export XDG_CACHE_HOME
    for example in "${examples[@]}"; do
      "$godot" --headless --import --path "examples/$example/godot_project"
      # The limit only matters when a scene fails to quit by itself.
      "$godot" --headless --path "examples/$example/godot_project" --quit-after 100000
    done
    "$godot" --headless --path examples/hello_gdblood/godot_project --script create_free_test.gd
    "$godot" --headless --path examples/callback_checks/godot_project --script row_list_test.gd -- 10
    "$godot" --headless --path examples/callback_checks/godot_project --script value_methods_test.gd
    "$godot" --headless --path examples/callback_checks/godot_project --script many_objects_test.gd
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
    "$godot" --headless --path examples/callback_checks/godot_project --script author_lines_test.gd -- release
    (
      cd "$work/new_game/space-race"
      GODOT="$(realpath "$(command -v "$godot")")" gdblood/gdblood run -- --headless --quit-after 10 2>&1 |
        tee "$work/new_game/log"
      if grep -q ERROR "$work/new_game/log"; then exit 1; fi
    )
    scripts/live_reload_test.sh run "$work/reload" "$godot" 100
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
  done
  # Everything above ran release builds. Errors name the author's lines only in a debug build, by means that a new
  # Blood can break.
  ./gdblood build callback_checks --debug
  for godot in "${godot_binaries[@]}"; do
    XDG_CACHE_HOME="$(mktemp -d "$work/godot_cache.XXXXXX")"
    export XDG_CACHE_HOME
    "$godot" --headless --path examples/callback_checks/godot_project --script author_lines_test.gd -- debug
    if command -v "${GDB:-gdb}" >/dev/null; then
      scripts/gdb_blood_values_test.sh "$godot" "${GDB:-gdb}"
    else
      echo "Skipped the check of Blood values in gdb, which is not installed (or set GDB=/path/to/gdb)"
    fi
    "$godot" --headless --path examples/callback_checks/godot_project --quit-after 100000
  done
else
  echo "[7/7] Skipped Godot headless run (set GODOT=/path/to/godot-4.7:/path/to/godot-4.8)"
fi

if ((!has_dotnet_godot)); then
  echo "Skipped the C# example: GODOT names no .NET build of Godot"
fi
echo "ok: gdblood verification gate passed"
