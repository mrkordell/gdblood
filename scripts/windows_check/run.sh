#!/usr/bin/env bash
# Runs on Windows, in Git's bash, what build.sh has built on Linux. Goes on after a failure, since each step says more.
#
#   run.sh GODOT_CONSOLE_EXE
set -uo pipefail

godot="$1"
cd "$(dirname "${BASH_SOURCE[0]}")"
failed=0

step() {
  local name="$1" limit="$2" code=0
  shift 2
  echo "::group::$name"
  timeout "$limit" "$@" 2>&1 | tee step.log
  code="${PIPESTATUS[0]}"
  echo "::endgroup::"
  # Godot ends with 0 after it could not load an extension.
  if ((code == 0)) && grep -qE "Can't open GDExtension|GDExtension dynamic library not found|GDBLOOD_VERIFY_FAIL" step.log; then code=1; fi
  if ((code)); then failed=1 && echo "FAILED ($code): $name"; else echo "ok: $name"; fi
}

step "errors and threads without Godot" 120 ./host.exe trap.dll
step "a game's library without Godot" 60 ./host.exe hello_gdblood/bin/hello_gdblood.dll extension
for example in hello_gdblood callback_checks; do
  step "import $example" 180 "$godot" --headless --import --path "$example"
  step "scene $example" 300 "$godot" --headless --path "$example" --quit-after 100000
done
# It ends the process on Linux, so this is only to know.
echo "::group::a full stack"
timeout 60 ./host.exe trap.dll deep
echo "ended with $?"
echo "::endgroup::"
exit "$failed"
