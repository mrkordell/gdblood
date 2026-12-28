#!/usr/bin/env bash
# Records a small game in Godot and replays its tapes, with and without changes to the source.
#
#   scripts/replay_test.sh EMPTY_FOLDER GODOT
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(cd "$1" && pwd)"
godot="$2"
game="$work/coin-run"
tape="$work/tape"
export XDG_DATA_HOME="$work/data"

fail() {
  echo "replay: $1" >&2
  tail -n 30 "$work/log" >&2
  exit 1
}

# record NAME=VALUE...: plays the game to its end, or until it dies
record() {
  rm -f "$tape"
  env GDBLOOD_RECORD="$tape" "$@" timeout 120 "$godot" --headless --fixed-fps 60 --path "$game/godot" \
    --quit-after 400 >"$work/log" 2>&1 </dev/null || true
  [[ -s "$tape" ]] || fail "there is no tape"
}

# replay STATUS TEXT OPTION...: the replay has to end with STATUS and to say TEXT
replay() {
  local status="$1" text="$2" ended=0
  shift 2
  gdblood/gdblood replay "$tape" "$@" >"$work/log" 2>&1 || ended=$?
  [[ "$ended" == "$status" ]] || fail "a replay ended with $ended instead of $status"
  grep -qF -- "$text" "$work/log" || fail "a replay did not say: $text"
}

"$ROOT/gdblood" new "$game"
cd "$game"
cat > coin_run/runner.blood <<'BLOOD'
namespace coin_run

pub struct Coin { pub worth: i64, pub place: gdblood.Vector2 }

@derive(gdblood.Class)
pub struct Runner {
    pub node: gdblood.Node2D
    pub coins: Vec<Coin> = []
    pub total: i64 = 0
    pub random: gdblood.RandomNumberGenerator = gdblood.RandomNumberGenerator.none()
    pub friend: gdblood.Instance<Runner> = gdblood.Instance.none()
    pub title: str = ""
}

/// @override
pub fn Runner._ready(me: gdblood.Instance<Runner>) needs { gdblood.Godot } {
    let random = gdblood.RandomNumberGenerator.new()
    Runner.keep_random(me, random.until_return())
    me.set_title("${me.node().get_name()}")
}

/// @override
pub fn Runner._process(me: gdblood.Instance<Runner>, delta: f64) needs { gdblood.Godot } {
    let worth = me.random().randi_range(1, 6)
    let at = me.node().get_position()
    at.x += (delta * 40.0).to_f32()
    me.node().set_position(at)
    me.edit() { mut s =>
        s.coins.push(Coin { worth, place: at })
        s.total += worth
    }
    let friend = me.friend()
    if friend.is_alive() { friend.add_total(1) }
}

/// @method
pub fn Runner.meet(me: gdblood.Instance<Runner>, other: gdblood.Object) needs { gdblood.Godot } {
    if gdblood.Instance.downcast<Runner>(other) is .Some(friend) { me.set_friend(friend) }
}

/// @method
pub fn Runner.add_slowly(me: gdblood.Instance<Runner>, amount: i64) -> i64 needs { gdblood.Godot } {
    me.edit() { mut s => s.total += amount; s.total }
}

/// @method
pub fn Runner.coin_at(me: gdblood.Instance<Runner>, index: i64) -> i64 needs { gdblood.Godot } {
    me.read() { s => s.coins[index.to_u64()].worth }
}

/// @method
pub fn Runner.die(_me: gdblood.Instance<Runner>) needs { gdblood.Godot } {
    let os = gdblood.OS.singleton()
    let _ = os.kill(os.get_process_id())
}
BLOOD
runner="$(cat coin_run/runner.blood)"
trap_line="coin_run/runner.blood:$(grep -n 's.coins\[index' coin_run/runner.blood | cut -d: -f1)"
cat > godot/main.gd <<'GDSCRIPT'
extends Node

var frame := 0
var threads: Array[Thread] = []

func _ready() -> void:
	$First.meet($Second)
	if OS.has_environment("WITH_THREADS"):
		for i in 3:
			var thread := Thread.new()
			thread.start(func() -> void:
				for j in 3000: $Second.add_slowly(i))
			threads.append(thread)

func _process(_delta: float) -> void:
	frame += 1
	if frame == 100: $Third.free()
	if frame == 150:
		for thread in threads: thread.wait_to_finish()
	if frame == 300 and OS.has_environment("WITH_BUG"): $First.coin_at(1000)
	if frame == 310 and OS.has_environment("KILLED_IN_BLOOD"): $First.die()
	if frame == 320 and OS.has_environment("KILLED"): OS.kill(OS.get_process_id())
GDSCRIPT
cat > godot/main.tscn <<'SCENE'
[gd_scene load_steps=2 format=3]
[ext_resource type="Script" path="res://main.gd" id="1"]
[node name="Main" type="Node"]
script = ExtResource("1")
[node name="First" type="Runner" parent="."]
[node name="Second" type="Runner" parent="."]
[node name="Third" type="Runner" parent="."]
SCENE
gdblood/gdblood build
if grep -qa "keeps a tape" godot/bin/libcoin_run.so; then fail "the release library has the recorder"; fi
grep -qa "keeps a tape" godot/bin/libcoin_run.debug.so || fail "the debug library has no recorder"
timeout 300 "$godot" --headless --import --path godot >"$work/log" 2>&1 </dev/null || fail "the import failed"

echo "Every call is the same, and nobody else can read the tape"
record
replay 0 "all as in the recording"
[[ "$(stat -c %a "$tape")" == 600 ]] || fail "others can read the tape"
head -c 2000 "$tape" | grep -qa "typed" || fail "the tape does not say what is in it"

echo "A trap names the author's line"
record WITH_BUG=1
replay 0 "$trap_line"

echo "The source may have new classes, functions, fields and edits"
sed -i 's/^    pub total: i64 = 0/    pub best: i64 = 7\n&/' coin_run/runner.blood
sed -i 's/^    let friend = me.friend()/    me.edit() { mut s => s.best += 1 }\n&/' coin_run/runner.blood
printf '\n/// @method\npub fn Runner.a_new_one(me: gdblood.Instance<Runner>) needs { gdblood.Godot } { me.set_best(1) }\n' >> coin_run/runner.blood
printf 'namespace coin_run\n\n@derive(gdblood.Class)\npub struct Another { pub node: gdblood.Node }\n' > coin_run/another.blood
replay 0 "index 1000 out of bounds"

echo "\`dbg\` shows up, and only where asked"
sed -i 's/^    let friend = me.friend()/    dbg(worth)\n&/' coin_run/runner.blood
said="coin_run/runner.blood:$(grep -n 'dbg(worth)' coin_run/runner.blood | cut -d: -f1): "
replay 0 "$said"
shown="$(grep -c "$said" "$work/log")"
replay 0 "before it, as asked" --until 20
replay 0 "Runner._process of object" --events --function Runner._process --from 900
[[ "$(grep -c "$said" "$work/log")" -lt "$shown" ]] || fail "--from did not shorten what \`dbg\` says"
replay 0 '"trap":' --json --from 900
grep '^{' "$work/log" | python3 -c 'import json, sys; [json.loads(line) for line in sys.stdin]'

echo "A change shows where the replay parts from the tape"
sed -i 's/delta \* 40.0/delta * 41.0/' coin_run/runner.blood
replay 3 "a call has other values"
printf '%s\n' "$runner" | sed 's/s.coins\[index.to_u64()\].worth/0/' > coin_run/runner.blood
replay 4 "the trap that ended it in the recording did not come"
printf '%s\n' "$runner" | sed 's/add_slowly/add_fast/' > coin_run/runner.blood
replay 0 "out of bounds"
printf '%s\n' "$runner" | sed 's/coin_at/coin_number/' > coin_run/runner.blood
replay 3 "no such class or function"
printf '%s\n' "$runner" > coin_run/runner.blood
rm coin_run/another.blood

echo "The last minutes are enough"
record WITH_BUG=1 GDBLOOD_RECORD_SEGMENT_EVENTS=100
replay 0 "$trap_line"
grep -q "last minutes of the session" "$work/log" || fail "the tape was not cut"

echo "What a cut tape cannot restore is named where the replay parts from it"
printf '%s\n' "$runner" | sed 's/^    pub total: i64 = 0/&\n    pub tree: Branch = Branch {}/' |
  sed 's/^    let friend = me.friend()/    me.edit() { mut s => s.tree.children.push(Branch {}) }\n    me.node().set_z_index(me.read() { s => s.tree.children.len().to_i64() })\n&/' > coin_run/runner.blood
printf '\npub struct Branch { pub children: Vec<Branch> = [] }\n' >> coin_run/runner.blood
gdblood/gdblood build
record GDBLOOD_RECORD_SEGMENT_EVENTS=100
replay 3 "Branch.children\` starts from its default"
printf '%s\n' "$runner" > coin_run/runner.blood
gdblood/gdblood build

echo "A killed game leaves its tape"
record KILLED=1 2>/dev/null
replay 0 "The game did not end by itself"
for events in 0 100; do
  record KILLED_IN_BLOOD=1 GDBLOOD_RECORD_SEGMENT_EVENTS="$events" 2>/dev/null
  replay 0 "the recording ends in the last of these calls"
  grep -q "OS.kill(" "$work/log" || fail "the call that the game died in is missing"
done

echo "Edits from several threads keep their order"
record WITH_THREADS=1
replay 0 "all as in the recording"

echo "No tape when the author wants none"
GDBLOOD_RECORD=0 timeout 120 "$godot" --headless --path godot --quit-after 10 >"$work/log" 2>&1 </dev/null
if grep -q "keeps a tape" "$work/log"; then fail "it recorded all the same"; fi
timeout 120 "$godot" --headless --editor --path godot --quit-after 10 >"$work/log" 2>&1 </dev/null
if grep -q "keeps a tape" "$work/log"; then fail "the editor kept a tape"; fi

echo "A clock that the tape does not have is reported when the game is built"
sed -i 's/^    let friend = me.friend()/    let _now = std.perf.now_ns()\n&/' coin_run/runner.blood
gdblood/gdblood build >"$work/log" 2>&1 || fail "a warning stopped the build"
grep -qE 'coin_run/runner.blood:[0-9]+: warning: .*now_ns' "$work/log" || fail "the clock was not reported"
echo "replay: passed"
