#!/usr/bin/env bash
# Makes a game outside the repository with the `gdblood` command and checks what its commands do,
# with a stand-in for Godot. Takes an empty folder to work in.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(cd "$1" && pwd)"
game="$work/space-race"
library="$game/godot/bin/libspace_race.so"
source="$game/space_race/click_counter.blood"
watcher=""
trap '[[ -z "$watcher" ]] || kill "$watcher" 2>/dev/null || true' EXIT

fail() {
  echo "gdblood command: $1" >&2
  [[ ! -f "$work/log" ]] || cat "$work/log" >&2
  exit 1
}

# wait_until MESSAGE COMMAND...
wait_until() {
  local message="$1"
  shift
  for _ in $(seq 600); do
    if "$@"; then return; fi
    sleep 0.1
  done
  fail "$message"
}

expect_refusal() {
  if gdblood/gdblood build >"$work/log" 2>&1; then fail "built in spite of: $1"; fi
  grep -qF -- "$1" "$work/log" || fail "did not say: $1"
}

"$ROOT/gdblood" new "$game"
cd "$game"
if "$ROOT/gdblood" new "$game" 2>/dev/null; then fail "\`new\` wrote into a folder that is not empty"; fi
gdblood/gdblood build
gdblood/gdblood test
good="$(cat "$source")"

echo "A build without gdblood's symbols is refused, and the library stays"
before="$(sha256sum "$library")"
cat > "$work/blood_without_exports" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == --version ]]; then echo "blood 9.9.9"; exit; fi
while [[ "$1" != -o ]]; do shift; done
echo 'void other(void) {}' | clang -shared -x c - -o "$2"
EOF
chmod +x "$work/blood_without_exports"
BLOOD="$work/blood_without_exports" expect_refusal "Blood left \`gdblood_library_init\` out of the library"
[[ "$(sha256sum "$library")" == "$before" ]] || fail "a refused build replaced the library"

echo "Errors name the author's line, and a list left behind does no harm"
printf '\n/// @method\npub fn ClickCounter.rank(me: gdblood.Instance<ClickCounter>, by: Map<str, i64>) {}\n' >> "$source"
expect_refusal "space_race/click_counter.blood:$(($(wc -l < "$source"))): error: Blood's message above is about \`ClickCounter.rank\`"
printf '%s\n' "$good" > "$source"
printf '// Written by gdblood.\nnamespace gone\nfn broken( {\n' > space_race/gdblood_lists/gone_members.blood
gdblood/gdblood build
[[ ! -e space_race/gdblood_lists/gone_members.blood ]] || fail "an old list is still there"

echo "An edit inside a function leaves the lists alone"
lists="$(stat -c '%Y %i' space_race/gdblood_lists/*)"
sed -i 's/Clicked once/Clicked one time/' "$source"
gdblood/gdblood build
[[ "$(stat -c '%Y %i' space_race/gdblood_lists/*)" == "$lists" ]] || fail "the lists were written again"

echo "watch restarts its own game after a good build, and only then"
cat > "$work/godot" <<EOF
#!/usr/bin/env bash
echo \$\$ >> "$work/started"
exec sleep 600
EOF
chmod +x "$work/godot"
touch "$work/started"
started() { [[ "$(wc -l < "$work/started")" == "$1" ]]; }
nth_game() { sed -n "$1p" "$work/started"; }
GODOT="$work/godot" gdblood/gdblood watch >"$work/log" 2>&1 &
watcher=$!
wait_until "the game did not start" started 1
printf 'fn broken( {\n' >> "$source"
wait_until "a failed build was not reported" grep -q "Waiting for a change" "$work/log"
kill -0 "$(nth_game 1)" || fail "a failed build stopped the game"
started 1 || fail "a failed build started a game"
printf '%s\n' "$good" > "$source"
wait_until "the game did not start again" started 2
if kill -0 "$(nth_game 1)" 2>/dev/null; then fail "the old game is still running"; fi
kill -INT "$watcher"
wait "$watcher" || fail "watch did not end well"
watcher=""
if kill -0 "$(nth_game 2)" 2>/dev/null; then fail "watch left its game running"; fi

echo "ok: the gdblood command"
