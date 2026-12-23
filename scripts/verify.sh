#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

echo "[1/7] Repository invariants"
python3 scripts/check_invariants.py

echo "[2/7] Compile C11 dispatch shim (every supported Godot header) & forwarder with -Werror"
for godot_dump in third_party/godot/*/; do
  clang -std=c11 -Wall -Wextra -Werror -fPIC \
    -Ipkg/gdblood_sys \
    -I"$godot_dump" \
    -c pkg/gdblood_sys/gdextension_dispatch.c \
    -o /tmp/gdextension_dispatch.o
done
clang -std=c11 -Wall -Wextra -Werror -fPIC \
  -c examples/hello_gdblood/hello_callbacks.c \
  -o /tmp/hello_callbacks.o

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

echo "[5/7] Blood check, lint, and test"
"$BLOOD" check
"$BLOOD" lint
"$BLOOD" test

echo "[6/7] Build hello_gdblood cdylib"
mkdir -p examples/hello_gdblood/godot_project/bin
# Godot segfaults on exit when a headless import first discovers an extension that
# registers a class: a deferred EditorHelp call runs after the editor freed its docs
# (godotengine/godot#111645). A listed extension loads at startup, which avoids it.
mkdir -p examples/hello_gdblood/godot_project/.godot
echo "res://hello_gdblood.gdextension" > examples/hello_gdblood/godot_project/.godot/extension_list.cfg
"$BLOOD" build hello_gdblood \
  --emit cdylib \
  -o examples/hello_gdblood/godot_project/bin/libhello_gdblood.so

if [[ -n "${GODOT:-}" ]]; then
  IFS=: read -ra godot_binaries <<<"$GODOT"
  for godot in "${godot_binaries[@]}"; do
    echo "[7/7] Run headless verifier on Godot $("$godot" --version)"
    "$godot" --headless --import --path examples/hello_gdblood/godot_project
    "$godot" --headless --path examples/hello_gdblood/godot_project --quit-after 30
  done
else
  echo "[7/7] Skipped Godot headless run (set GODOT=/path/to/godot-4.7:/path/to/godot-4.8)"
fi

echo "ok: gdblood verification gate passed"
