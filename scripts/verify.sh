#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

echo "[1/7] Repository invariants"
python3 scripts/check_invariants.py

echo "[2/7] Compile C11 dispatch shim with -Werror"
clang -std=c11 -Wall -Wextra -Werror -fPIC \
  -Ipkg/gdblood_sys \
  -Ipkg/gdblood_sys/godot_headers \
  -c pkg/gdblood_sys/gdextension_dispatch.c \
  -o /tmp/gdextension_dispatch.o

echo "[3/7] Compile & run C11 dispatch mock tests"
clang -std=c11 -Wall -Wextra -Werror -g -fsanitize=address,undefined \
  -Ipkg/gdblood_sys \
  -Ipkg/gdblood_sys/godot_headers \
  pkg/gdblood_sys/gdextension_dispatch.c \
  pkg/gdblood_sys/tests/dispatch_mock_test.c \
  -lm \
  -o /tmp/gdblood_dispatch_mock_test
/tmp/gdblood_dispatch_mock_test

BLOOD="${BLOOD:-blood}"
if ! command -v "$BLOOD" >/dev/null 2>&1 && [[ -x "$HOME/.blood/bin/blood" ]]; then
  BLOOD="$HOME/.blood/bin/blood"
fi

echo "[4/7] Check generated bindings for drift"
"$BLOOD" run gdblood_codegen.main -- --check third_party/godot/4.8-stable/extension_api.json pkg/gdblood/generated

echo "[5/7] Blood check, lint, and test"
"$BLOOD" check
"$BLOOD" lint
"$BLOOD" test

echo "[6/7] Build hello_gdblood cdylib"
mkdir -p examples/hello_gdblood/godot_project/bin
"$BLOOD" build hello_gdblood \
  --emit cdylib \
  -o examples/hello_gdblood/godot_project/bin/libhello_gdblood.so

if [[ -n "${GODOT:-}" ]] && [[ -x "${GODOT}" ]]; then
  echo "[7/7] Run Godot 4.8 headless verifier"
  "$GODOT" --headless --import --path examples/hello_gdblood/godot_project
  "$GODOT" --headless --path examples/hello_gdblood/godot_project --quit-after 30
  "$GODOT" --headless --path examples/hello_gdblood/godot_project --script create_free_test.gd
else
  echo "[7/7] Skipped Godot 4.8 headless run (set GODOT=/path/to/Godot_v4.8-stable_linux.x86_64)"
fi

echo "ok: gdblood verification gate passed"
