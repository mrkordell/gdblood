#!/usr/bin/env bash
# Builds what the checks build, so that Blood's store has it. CI keeps the store of a main line for the runs after it.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export BLOOD="${BLOOD:-blood}"

"$BLOOD" check
"$BLOOD" test
"$BLOOD" run gdblood_codegen.main -- third_party/godot/4.8-stable/extension_api.json "$work"
(cd pkg/gdblood_cli && "$BLOOD" check && "$BLOOD" test)
(
  cd examples
  ../gdblood generate
  "$BLOOD" check
  "$BLOOD" test
  for example in hello_gdblood hello_ui callback_checks inspector csharp_interop; do ../gdblood build "$example"; done
  ../gdblood build callback_checks --debug
  for kind in tsan asan; do "$BLOOD" build callback_checks --emit cdylib "--$kind" -o "$work/$kind.so"; done
)
./gdblood new "$work/space-race"
(cd "$work/space-race" && gdblood/gdblood build --exports && gdblood/gdblood test)
for option in "" --debug; do
  mkdir "$work/reload$option"
  scripts/live_reload_test.sh build "$work/reload$option" ${option:+"$option"}
done
