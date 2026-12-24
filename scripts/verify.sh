#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

echo "[1/7] Repository invariants"
python3 scripts/check_invariants.py

echo "[2/7] Compile C11 dispatch shim (every supported Godot header) with -Werror"
for godot_dump in third_party/godot/*/; do
  clang -std=c11 -Wall -Wextra -Werror -fPIC \
    -Ipkg/gdblood_sys \
    -I"$godot_dump" \
    -c pkg/gdblood_sys/gdextension_dispatch.c \
    -o /tmp/gdextension_dispatch.o
done

echo "[3/7] Compile & run C11 dispatch mock tests (every supported Godot header)"
for godot_dump in third_party/godot/*/; do
  clang -std=c11 -Wall -Wextra -Werror -g -fsanitize=address,undefined \
    -Ipkg/gdblood_sys \
    -I"$godot_dump" \
    pkg/gdblood_sys/gdextension_dispatch.c \
    pkg/gdblood_sys/tests/dispatch_mock_test.c \
    -lm \
    -o /tmp/gdblood_dispatch_mock_test
  /tmp/gdblood_dispatch_mock_test
done

BLOOD="${BLOOD:-blood}"
if ! command -v "$BLOOD" >/dev/null 2>&1 && [[ -x "$HOME/.blood/bin/blood" ]]; then
  BLOOD="$HOME/.blood/bin/blood"
fi

echo "[4/7] Check generated bindings for drift, and codegen against every supported Godot API"
"$BLOOD" run gdblood_codegen.main -- --check third_party/godot/4.7-stable/extension_api.json pkg/gdblood/generated
codegen_out="$(mktemp -d)"
trap 'rm -rf "$codegen_out"' EXIT
for godot_dump in third_party/godot/*/; do
  "$BLOOD" run gdblood_codegen.main -- "${godot_dump}extension_api.json" "$codegen_out"
done

examples=(hello_gdblood hello_ui callback_checks)
# Before `blood check`, which fails on the missing methods without saying why.
BLOOD="$BLOOD" pkg/gdblood_fields/write_fields.sh --check "${examples[@]/#/examples/}"

echo "[5/7] Blood check, lint, and test"
"$BLOOD" check
# Named files, because the generated ones repeat Godot's own signatures.
"$BLOOD" lint pkg/*/*.blood examples/*/*.blood
# The default dev build of the tests does not link on every machine with Blood 0.0.19
# (anomalyco/blood#59). The release build runs the same tests.
"$BLOOD" test --release

echo "[6/7] Build example cdylibs and a copy of the starter"
for example in "${examples[@]}"; do
  project="examples/$example/godot_project"
  mkdir -p "$project/bin" "$project/.godot"
  # Godot segfaults on exit when a headless import first discovers an extension that
  # registers a class: a deferred EditorHelp call runs after the editor freed its docs
  # (godotengine/godot#111645). A listed extension loads at startup, which avoids it.
  echo "res://$example.gdextension" > "$project/.godot/extension_list.cfg"
  "$BLOOD" build "$example" --emit cdylib -o "$project/bin/lib$example.so"
done

starter_copy="$codegen_out/starter"
cp -r starter "$starter_copy"
mkdir "$starter_copy/gdblood"
cp -r pkg "$starter_copy/gdblood/"
PATH="$(dirname "$(command -v "$BLOOD")"):$PATH" "$starter_copy/build.sh"

if [[ -n "${GODOT:-}" ]]; then
  IFS=: read -ra godot_binaries <<<"$GODOT"
  for godot in "${godot_binaries[@]}"; do
    echo "[7/7] Run headless verifiers on Godot $("$godot" --version)"
    # Builds with the same minor version share one editor help cache, and an import that
    # finds another build's cache can crash on exit, with or without an extension
    # (godotengine/godot#126531). So each binary starts with an empty cache of its own.
    XDG_CACHE_HOME="$(mktemp -d "$codegen_out/godot_cache.XXXXXX")"
    export XDG_CACHE_HOME
    for example in "${examples[@]}"; do
      "$godot" --headless --import --path "examples/$example/godot_project"
      # The limit only matters when a scene fails to quit by itself.
      "$godot" --headless --path "examples/$example/godot_project" --quit-after 100000
    done
    "$godot" --headless --path examples/hello_gdblood/godot_project --script create_free_test.gd
    "$godot" --headless --path examples/callback_checks/godot_project --script row_list_test.gd -- 10
  done
else
  echo "[7/7] Skipped Godot headless run (set GODOT=/path/to/godot-4.7:/path/to/godot-4.8)"
fi

echo "ok: gdblood verification gate passed"
