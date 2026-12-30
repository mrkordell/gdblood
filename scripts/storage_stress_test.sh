#!/usr/bin/env bash
# Runs pkg/gdblood_sys/tests/storage_stress_test.c with libraries built for TSan, for AddressSanitizer and for games.
#
#   scripts/storage_stress_test.sh <empty directory> [<seeds>] [tsan|asan|apart] [<first seed>]
#
# Without a kind it runs all three. `apart` counts how often threads wait for each other, and has no seeds. When a seed
# fails, the last line `mixed SEED` says which, and that number as the first seed with 1 seed repeats it.
# Linux only, because of how it builds and how it gives each program the sanitizer's own library.
set -euo pipefail

work="$1"
seeds="${2:-2}"
kinds="${3:-tsan asan apart}"
first="${4:-1}"
cd "$(dirname "${BASH_SOURCE[0]}")/.."
(cd examples && ../gdblood generate >/dev/null)
runtime="$(clang -print-runtime-dir)"

for kind in $kinds; do
  if [[ "$kind" == apart ]]; then continue; fi
  flag=$([[ $kind == tsan ]] && echo thread || echo address)
  library="$work/callback_checks_$kind.so"
  (cd examples && "${BLOOD:-blood}" build callback_checks --emit cdylib "--$kind" -o "$library" >/dev/null)
  # Two builds have to be two files, as in a real reload.
  cp "$library" "$work/callback_checks_${kind}_again.so"
  # The exe does not export its own copy of the C layer, so the library uses the one inside it.
  clang -std=c11 -Wall -Wextra -Werror -g -O1 "-fsanitize=$flag" -shared-libsan -DGDBLOOD_MOCK_TEST \
    -Ipkg/gdblood_sys -Ithird_party/godot/4.8-stable \
    pkg/gdblood_sys/gdextension_dispatch.c pkg/gdblood_sys/author_lines_linux.c pkg/gdblood_sys/crash_log_linux.c pkg/gdblood_sys/thread_traps.c \
    pkg/gdblood_sys/tests/storage_stress_test.c \
    -lm -pthread -ldl -o "$work/stress_$kind"
  run() {
    # What a trap was working on leaks, so leaks say nothing here.
    LD_LIBRARY_PATH="$runtime" ASAN_OPTIONS=detect_leaks=0 timeout 600 "$work/stress_$kind" "$library" "$@"
  }
  echo "$kind"
  for ((seed = first; seed < first + seeds; seed++)); do
    echo "mixed $seed"
    run mixed "$seed" 4 20 6000
    run mixed "$seed" 8 1500 3000
    run mixed "$seed" 3 9000 9000
    run frozen "$seed" 4 20 6000
    run plain "$seed" 4 40 2000
  done
  # So many that some share a box.
  run mixed 1 8 6500 4000
  run reload 4 400 "$work/callback_checks_${kind}_again.so"
done

if [[ " $kinds " != *" apart "* ]]; then
  echo "ok: storage stress tests passed ($kinds, $seeds seeds from $first)"
  exit
fi
# How often threads wait for each other is counted without a sanitizer, which has locks of its own.
(cd examples && ../gdblood build callback_checks 2>/dev/null)
clang -std=c11 -Wall -Wextra -Werror -O1 -DGDBLOOD_MOCK_TEST \
  -Ipkg/gdblood_sys -Ithird_party/godot/4.8-stable \
  pkg/gdblood_sys/gdextension_dispatch.c pkg/gdblood_sys/author_lines_linux.c pkg/gdblood_sys/crash_log_linux.c pkg/gdblood_sys/thread_traps.c \
  pkg/gdblood_sys/tests/storage_stress_test.c \
  -lm -pthread -ldl -o "$work/stress"
library=examples/callback_checks/godot_project/bin/libcallback_checks.so
for objects_and_rounds in "6400 200" "30000 40" "100000 10"; do
  read -ra counts <<<"$objects_and_rounds"
  timeout 600 "$work/stress" "$PWD/$library" apart 8 "${counts[@]}"
done
echo "ok: storage stress tests passed"
