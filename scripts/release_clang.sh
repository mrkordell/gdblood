#!/usr/bin/env bash
# Clang stand-in for the libraries that players get. `gdblood build` names it in BLOOD_CC for release builds, since Blood has
# no setting for this.
#
# Clang makes one call of two equal ones, such as `label.set_text(..)` in two branches of a `match`. An error in it then
# has no line, or could only name both. The attribute `nomerge` keeps every call by itself. It costs about 1 % to 4 % of the code.
#
# GDBLOOD_RELEASE_CLANG is what BLOOD_CC was before. Without it, this takes the Clang that Blood would: the newest `clang-N` on
# the PATH, or else `clang`.
set -euo pipefail

clang="${GDBLOOD_RELEASE_CLANG:-}"
if [[ -z "$clang" ]]; then
  newest="$({ compgen -c clang- || true; } | sed -n 's/^clang-\([0-9]\+\)$/\1/p' | sort -n | tail -n 1)"
  clang="clang${newest:+-$newest}"
fi

# Only for Blood's code. C has lines of its own, which no error names.
if [[ "${!#}" == *.ll ]]; then
  for arg in "$@"; do
    if [[ "$arg" == -c ]]; then set -- -mllvm -force-attribute=nomerge "$@"; break; fi
  done
fi
exec "$clang" "$@"
