# shellcheck shell=bash
# For the scripts here: runs a step, says how long it took and how it ended, and keeps a line of that for the end.
table="$(mktemp)" said="$(mktemp)" has_failed=0

note() { printf '  %-52s %s\n' "$1" "$2" | tee -a "$table"; }
failed() { has_failed=1 && note "$1" FAILED; }
size() { du -sk "$1" | awk '{ if ($1 < 10000) print $1 " KB"; else printf "%.0f MB\n", $1 / 1024 }'; }
now() { perl -MTime::HiRes=time -e 'printf "%.1f\n", time'; }

# Leaves the exit code in `code`, the output in the file `said` and the seconds in `seconds`. Functions of the scripts can be
# steps too, so a watcher ends what takes over ten minutes.
code=0 seconds=0
run() {
  local begin watcher process
  begin="$(now)"
  "$@" >"$said" 2>&1 </dev/null &
  process=$!
  (sleep 600 && pkill -KILL -P "$process"; kill -KILL "$process") >/dev/null 2>&1 &
  watcher=$!
  wait "$process"
  code=$?
  # Its `sleep` first, which would go on.
  pkill -P "$watcher" 2>/dev/null
  kill "$watcher" 2>/dev/null
  wait "$watcher" 2>/dev/null
  seconds="$(echo "$(now) $begin" | awk '{ printf "%.1f", $1 - $2 }')"
}
show() {
  echo "::group::$1 (ended with $code after $seconds s)"
  tail -n "$2" "$said"
  echo "::endgroup::"
}

# Has to go well.
step() {
  local name="$1"
  shift
  run "$@"
  show "$name" 60
  if [[ "$code" == 0 ]]; then note "$name" "$seconds s"; else failed "$name"; fi
}
# Has to go well and to print something.
wants() {
  local text="$1" name="$2"
  shift 2
  run "$@"
  show "$name" 60
  if [[ "$code" == 0 ]] && grep -qF -- "$text" "$said"; then note "$name" "$seconds s"; else failed "$name"; fi
}
# Nobody knows how it ends, and we want to.
see() {
  local name="$1"
  shift
  run "$@"
  show "$name" 60
  note "$name" "ended with $code, $seconds s: $(head -n 1 "$said" | cut -c 1-110)"
}

finish() {
  cp "$table" "$1"
  exit "$has_failed"
}
