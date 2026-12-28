#!/usr/bin/env bash
# The C compiler for a library with the recorder in it (docs/REPLAY.md). `gdblood build` points BLOOD_CC at this
# script, because a manifest cannot ask for a flag in one build and not in another.
# GDBLOOD_RECORDER_CC names the compiler that BLOOD_CC had asked for.
set -euo pipefail
exec "${GDBLOOD_RECORDER_CC:-${GDBLOOD_CLANG:-clang}}" -DGDBLOOD_RECORDER "$@"
