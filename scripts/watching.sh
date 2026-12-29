# For the tests of `gdblood watch`, which set `folder` and `godot` and then source this.

# Waits until `gdblood watch` has written a line that contains the text.
wait_for() {
  for _ in $(seq 3000); do
    if grep -aqF -- "$1" "$log"; then return; fi
    kill -0 "$watcher" 2>/dev/null || break
    sleep 0.1
  done
  tail -n 40 "$log"
  echo "${BASH_SOURCE[1]#"$ROOT"/}:${BASH_LINENO[0]}: watch did not say \`$1\`" >&2
  exit 1
}

watcher=""
others=()  # More processes to end with the test.
trap 'for process in $watcher "${others[@]}"; do kill "$process" 2>/dev/null || true; done' EXIT

# Changes text in a file as an editor does, and waits for the text that the game shows then.
change() {
  FROM="$2" TO="$3" perl -0pe 's/\Q$ENV{FROM}\E/$ENV{TO}/ or die "no `$ENV{FROM}`\n"' "$1" >"$folder/changed"
  cp "$folder/changed" "$1"
  wait_for "$4"
}

start_watching() {
  log="$folder/watch-$1.log"
  shift
  GODOT="$godot" gdblood/gdblood watch "$@" -- --headless >"$log" 2>&1 &
  watcher=$!
}

stop_watching() {
  kill -INT "$watcher"
  wait "$watcher"
  watcher=""
  if grep -a ERROR "$log"; then exit 1; fi
}

# How often the game has started.
starts() { grep -ac "Godot Engine v" "$log"; }

expect() {
  if ! grep -aqF -- "$1" "$log"; then tail -n 20 "$log"; echo "${BASH_SOURCE[1]#"$ROOT"/}:${BASH_LINENO[0]}: watch did not say \`$1\`" >&2; exit 1; fi
}

# Makes the game that shows its state, in `$folder/watched`, and goes there.
make_watched_game() {
  cd "$folder"  # The last test may have ended in the one that goes.
  rm -rf watched
  "$ROOT/gdblood" new "$folder/watched" 2>/dev/null
  cd "$folder/watched"
  class=watched/main.blood
  box=godot/box.tres
  cp "$ROOT/examples/live_reload/watched/main.blood" "$class"
  printf '[gd_resource type="StyleBoxFlat" format=3]\n[resource]\ncorner_detail = 3\n' >"$box"
}
