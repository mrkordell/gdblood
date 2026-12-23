#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

echo "[1/7] Repository invariants"
python3 scripts/check_invariants.py

echo "[2/7] Compile C11 dispatch shim & forwarder with -Werror"
clang -std=c11 -Wall -Wextra -Werror -fPIC \
  -Ipkg/gdblood_sys \
  -Ipkg/gdblood_sys/godot_headers \
  -c pkg/gdblood_sys/gdextension_dispatch.c \
  -o /tmp/gdextension_dispatch.o
clang -std=c11 -Wall -Wextra -Werror -fPIC \
  -c examples/hello_gdblood/hello_callbacks.c \
  -o /tmp/hello_callbacks.o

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
# Godot segfaults on exit when a headless import first discovers an extension that
# registers a class: a deferred EditorHelp call runs after the editor freed its docs
# (godotengine/godot#111645). A listed extension loads at startup, which avoids it.
mkdir -p examples/hello_gdblood/godot_project/.godot
echo "res://hello_gdblood.gdextension" > examples/hello_gdblood/godot_project/.godot/extension_list.cfg
"$BLOOD" build hello_gdblood \
  --emit cdylib \
  -o examples/hello_gdblood/godot_project/bin/libhello_gdblood.so

if [[ -n "${GODOT:-}" ]] && [[ -x "${GODOT}" ]]; then
  echo "[7/7] Run Godot 4.8 headless verifier"
  "$GODOT" --headless --import --path examples/hello_gdblood/godot_project
  "$GODOT" --headless --path examples/hello_gdblood/godot_project --quit-after 30
else
  echo "[7/7] Skipped Godot 4.8 headless run (set GODOT=/path/to/Godot_v4.8-stable_linux.x86_64)"
fi

echo "ok: gdblood verification gate passed"
