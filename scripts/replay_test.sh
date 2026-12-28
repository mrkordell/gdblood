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
  env GDBLOOD_RECORD="$tape" "$@" timeout 120 "$godot" --headless --path "$game/godot" \
    --quit-after 100 >"$work/log" 2>&1 </dev/null || true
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
    pub lap: gdblood.Run = gdblood.Run.none()
    pub seen: Map<i64, i64> = Map.new()
    pub kinds: Set<i64> = Set.new()
    pub mood: Mood = .Calm
    pub notes: Vec<gdblood.DictionaryEntry> = []
}

pub enum Mood { Calm, Lucky { with: i64 } }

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
        s.seen.insert(s.total % 20, worth)
        let _ = s.seen.remove(worth)
        s.kinds.insert(s.total % 7)
        let _ = s.kinds.remove(worth)
        s.mood = if worth > 3 { .Lucky { with: worth } } else { .Calm }
        s.notes = [gdblood.DictionaryEntry { key: .String("worth"), value: .Int(worth) }]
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

pub struct Lap { pub coins: Vec<Coin>, pub name: Option<str>, pub best: Result<u64, str> }

/// Its clock and its pace are not those of a replay.
///
/// @background
pub fn run_lap(steps: u64) -> Lap needs { gdblood.Progress } {
    let end = std.perf.now_ns() + 50000000
    while std.perf.now_ns() < end {}
    let worth = (std.perf.now_ns() % 1000).to_i64()
    Lap { coins: [Coin { worth, place: gdblood.Vector2 { x: 0.1, y: 3.0 } }], name: .Some("lap"), best: .Ok(steps) }
}

/// @background
pub fn stumble(index: u64) -> i64 { [1i64, 2][index] }

/// @method
pub fn Runner.start_laps(me: gdblood.Instance<Runner>) needs { gdblood.Godot } {
    me.set_lap(me.start_job(RUN_LAP, 3u64, Runner.LAP_DONE))
    let _ = me.start_job(STUMBLE, 5u64, Runner.STUMBLED)
}

/// @handler
pub fn Runner.lap_done(me: gdblood.Instance<Runner>, result: gdblood.JobResult<Lap>) needs { gdblood.Godot } {
    if result is .Done(lap) {
        me.node().set_z_index(lap.coins[0].worth)
        me.node().set_name("${lap.name ?? "none"}_${lap.coins[0].place.x}_${lap.best is .Ok(3)}")
    }
}

/// @handler
pub fn Runner.stumbled(me: gdblood.Instance<Runner>, result: gdblood.JobResult<i64>) needs { gdblood.Godot } {
    if result is .Failed { me.node().set_z_index(1) }
}

priv fn first_after<T: std.Clone>(items: Vec<T>, index: u64) -> T { items[index].clone() }

/// @method
pub fn Runner.lose_generic(_me: gdblood.Instance<Runner>) -> i64 needs { gdblood.Godot } {
    let words: Vec<str> = ["one", "two"]
    let word = first_after(words, 1)
    let numbers: Vec<i64> = [1, 2]
    first_after(numbers, word.len() + 2)
}

priv fn second_after(items: Vec<i64>, index: u64) -> i64 { items[index] }

/// @method
pub fn Runner.lose_small(_me: gdblood.Instance<Runner>) -> i64 needs { gdblood.Godot } { second_after([1, 2], 5) }

pub struct Order { pub name: str, pub sizes: Vec<i64> }
pub struct Branch { pub children: Vec<Branch> = [] }

/// @background
pub fn pack(order: Order) -> i64 { order.sizes.len().to_i64() }

/// @background
pub fn count_branches(branch: Branch) -> i64 { branch.children.len().to_i64() }

/// @method
pub fn Runner.start_packing(me: gdblood.Instance<Runner>) needs { gdblood.Godot } {
    let _ = me.start_job(PACK, Order { name: "small", sizes: [1, 2, 3] }, Runner.STUMBLED)
    // Too long for the tape, which has hashes of its parts.
    let sizes: Vec<i64> = Vec.filled(20000, 7)
    let _ = me.start_job(PACK, Order { name: "large", sizes: move sizes }, Runner.STUMBLED)
}

/// @method
pub fn Runner.start_counting(me: gdblood.Instance<Runner>) needs { gdblood.Godot } {
    let _ = me.start_job(COUNT_BRANCHES, Branch {}, Runner.STUMBLED)
}

/// @method
pub fn Runner.fall(me: gdblood.Instance<Runner>, depth: i64) -> i64 needs { gdblood.Godot } {
    me.node().set_z_index(1)
    fall_on(depth)
}

/// @method
pub fn Runner.fall_loudly(me: gdblood.Instance<Runner>, depth: i64) -> i64 needs { gdblood.Godot } {
    me.node().set_z_index(depth % 100)
    if depth == 0 { 0 } else { Runner.fall_loudly(me, depth - 1) + depth }
}

priv fn fall_on(depth: i64) -> i64 { if depth == 0 { 0 } else { fall_on(depth - 1) + fall_on(depth / 1000) } }

/// @method
pub fn Runner.edit_twice(me: gdblood.Instance<Runner>) needs { gdblood.Godot } {
    me.edit() { mut s =>
        s.total += 1
        me.set_total(2)
    }
}

/// @method
pub fn Runner.lap_progress(me: gdblood.Instance<Runner>) -> f64 needs { gdblood.Godot } { me.lap().progress() }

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
# A thread may not look for a node.
@onready var first := $First

func _ready() -> void:
	$First.meet($Second)
	if OS.has_environment("WITH_THREADS"):
		for i in 3:
			var thread := Thread.new()
			thread.start(func() -> void:
				# Nobody uses `add_total` on this one, whose order is not on the tape.
				for j in 3000: first.add_slowly(i))
			threads.append(thread)

func _process(_delta: float) -> void:
	frame += 1
	if frame == 25: $Third.free()
	if OS.has_environment("WITH_JOBS"):
		if frame == 5: $Second.start_laps()
		if frame > 5 and has_node("Second"): $Second.lap_progress()
		# Its handler hears of the end after this frame.
		while frame == 45 and has_node("Second") and $Second.lap_progress() < 1.0: OS.delay_msec(10)
	if frame == 10 and OS.has_environment("WITH_ORDERS"): $First.start_packing()
	if frame == 10 and OS.has_environment("WITH_BRANCHES"): $First.start_counting()
	if frame == 30 and OS.has_environment("FALLS"): $First.fall(100000000)
	if frame == 30 and OS.has_environment("THREAD_FALLS"):
		threads.append(Thread.new())
		threads[0].start(func() -> void: first.fall(100000000))
	if frame == 30 and OS.has_environment("FALLS_LOUDLY"): $First.fall_loudly(100000000)
	if frame == 30 and OS.has_environment("WITH_THREAD_BUG"):
		threads.append(Thread.new())
		threads[0].start(func() -> void: first.coin_at(1000))
	if frame == 35:
		for thread in threads: thread.wait_to_finish()
	if frame == 70 and OS.has_environment("WITH_BUG"): $First.coin_at(1000)
	if frame == 72 and OS.has_environment("WITH_EDIT_TWICE"): $First.edit_twice()
	if frame == 73 and OS.has_environment("LOSES"): $First.call(OS.get_environment("LOSES"))
	if frame == 75 and OS.has_environment("KILLED_IN_BLOOD"): $First.die()
	if frame == 80 and OS.has_environment("KILLED"): OS.kill(OS.get_process_id())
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

printf '%s\n' "$runner" | sed 's/^    me.read() { s => s.coins\[index/    assert index < 5\n&/' > coin_run/runner.blood
replay 3 "it traps for another reason than in the recording"
printf '%s\n' "$runner" > coin_run/runner.blood

echo "A damaged tape, or what is none, is refused"
cp "$tape" "$work/whole"
python3 - "$tape" <<'PYTHON'
import sys
with open(sys.argv[1], "r+b") as tape:
    data = tape.read()
    tape.seek(data.index(b"out of bounds"))
    tape.write(b"X")
PYTHON
replay 1 "the file is damaged, in block"
head -c 300000 "$work/whole" > "$tape"
replay 1 "the file is damaged"
rm "$tape"
mkfifo "$tape"
replay 1 "not a file"
rm "$tape"
mkdir "$tape"
replay 1 "not a file"
rmdir "$tape"
mv "$work/whole" "$tape"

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
replay 6 "before it, as asked" --until 20
grep -q "A part of the tape was not played: events: [0-9]*, calls: " "$work/log" || fail "it does not say what \`--until\` left out"
replay 0 "Runner._process of object" --events --function Runner._process --from 200
[[ "$(grep -c "$said" "$work/log")" -lt "$shown" ]] || fail "--from did not shorten what \`dbg\` says"
replay 0 '"trap":' --json --from 200
grep '^{' "$work/log" | python3 -c 'import json, sys; [json.loads(line) for line in sys.stdin]'

echo "A change shows where the replay parts from the tape"
sed -i 's/delta \* 40.0/delta * 41.0/' coin_run/runner.blood
replay 3 "a call has other values"
printf '%s\n' "$runner" | sed 's/s.coins\[index.to_u64()\].worth/0/' > coin_run/runner.blood
replay 4 "the trap that ended it in the recording did not come"
printf '%s\n' "$runner" | sed 's/^    me.read() { s => s.coins\[index.*/    coin_of(me.coins_copy(), index)/' > coin_run/runner.blood
printf '\npriv fn coin_of(coins: Vec<Coin>, index: i64) -> i64 { coins[index.to_u64()].worth }\n' >> coin_run/runner.blood
replay 3 "it traps in another function than in the recording"
printf '%s\n' "$runner" | sed 's/add_slowly/add_fast/' > coin_run/runner.blood
replay 0 "out of bounds"
printf '%s\n' "$runner" | sed 's/coin_at/coin_number/' > coin_run/runner.blood
replay 3 "no such class or function"
printf '%s\n' "$runner" > coin_run/runner.blood
rm coin_run/another.blood

echo "The last minutes are enough"
record WITH_BUG=1 GDBLOOD_RECORD_SEGMENT_EVENTS=30
replay 0 "$trap_line"
grep -q "last minutes of the session" "$work/log" || fail "the tape was not cut"

echo "A state that differs shows where the next minute begins, before a call does"
record GDBLOOD_RECORD_SEGMENT_EVENTS=60
replay 0 "all as in the recording"
grep -q "whole session" "$work/log" || fail "the tape was cut"
# state FROM TO FIELD: with FROM changed to TO, FIELD differs where the second minute begins
state() {
  printf '%s\n' "$runner" | sed "s/$1/$2/" > coin_run/runner.blood
  replay 3 "where minute 2 of the game begins: \`$3\` of object #"
}
state 's.total += worth' 's.total += worth + worth' Runner.total
state 'place: at }' 'place: gdblood.Vector2 { x: 1.0, y: 0.0 } }' 'Runner.coins[0].place'
state 'if worth > 3 { .Lucky' 'if worth > 9 { .Lucky' Runner.mood
state 'key: .String("worth"), value: .Int(worth) }' 'key: .String("worth"), value: .Int(worth) }, gdblood.DictionaryEntry { key: .String("more"), value: .Nil }' Runner.notes
state 'me.set_title("\${me.node().get_name()}")' 'me.set_title("\${me.node().get_name()}!")' Runner.title
gdblood/gdblood replay "$tape" --json >"$work/log" 2>&1 || true
tail -n 1 "$work/log" | python3 -c 'import json, sys
end = json.loads(sys.stdin.read())
sys.exit((end["minute"], end["field"]) != (2, "Runner.title"))' || fail "the result as JSON does not name the minute and the field"
# New fields of an object, of a struct and of a variant are not on the tape.
printf '%s\n' "$runner" | sed 's/^pub struct Coin { /&pub age: i64 = 3, /; s/^    pub total: i64 = 0/    pub best: i64 = 7\n&/' > coin_run/runner.blood
replay 0 "all as in the recording"
printf '%s\n' "$runner" | sed 's/title: str/headline: str/; s/set_title/set_headline/' > coin_run/runner.blood
replay 6 "1 field could not be compared at the beginning of a minute, because a tape cannot hold its type or this build does not have it: \`Runner.title\`"
printf '%s\n' "$runner" > coin_run/runner.blood

echo "What a cut tape cannot restore is named where the replay parts from it"
printf '%s\n' "$runner" | sed 's/^    pub total: i64 = 0/&\n    pub tree: Branch = Branch {}/' |
  sed 's/^    let friend = me.friend()/    me.edit() { mut s => s.tree.children.push(Branch {}) }\n    me.node().set_z_index(me.read() { s => s.tree.children.len().to_i64() })\n&/' > coin_run/runner.blood
gdblood/gdblood build
record GDBLOOD_RECORD_SEGMENT_EVENTS=30
replay 3 "Branch.children\` starts from its default"
printf '%s\n' "$runner" | sed 's/^    pub total: i64 = 0/&\n    pub tree: Branch = Branch {}/' |
  sed 's/^    let friend = me.friend()/    me.edit() { mut s => s.tree.children.push(Branch {}) }\n&/' > coin_run/runner.blood
gdblood/gdblood build
record GDBLOOD_RECORD_SEGMENT_EVENTS=30
replay 6 "Branch.children\` starts from its default"
if grep -q "as in the recording" "$work/log"; then fail "it calls a replay from another state the same"; fi
printf '%s\n' "$runner" > coin_run/runner.blood
gdblood/gdblood build

echo "A killed game leaves its tape"
record KILLED=1 2>/dev/null
replay 0 "The game did not end by itself"
for events in 0 30; do
  record KILLED_IN_BLOOD=1 GDBLOOD_RECORD_SEGMENT_EVENTS="$events" 2>/dev/null
  replay 0 "the recording ends in the last of these calls"
  grep -q "OS.kill(" "$work/log" || fail "the call that the game died in is missing"
done

echo "A tape that is full says so, in the game and in the replay"
record GDBLOOD_RECORD_PIECES=3 WITH_THREADS=1
grep -q "WARNING: The tape .* ends here: it is full" "$work/log" || fail "the game did not say that its tape ended"
replay 6 "The tape ends before the game did: it was full"

echo "A stack overflow ends the game and the replay in the same event"
for falls in FALLS THREAD_FALLS; do
  record "$falls=1" 2>/dev/null
  grep -q "gdblood: the stack overflowed" "$work/log" || fail "the game did not say what ended it"
  replay 0 "Runner.fall of object"
  grep -q "the stack overflows, as in the recording" "$work/log" || fail "the replay ended in another way"
done
printf '%s\n' "$runner" | sed 's/fall_on(depth \/ 1000)/0/; s/fall_on(depth - 1)/0/' > coin_run/runner.blood
replay 4 "the stack overflow that ended the game did not come"
# It ends now, and far down it calls into Godot. That is not the same mistake, however much of the stack it needs.
printf '%s\n' "$runner" | sed 's/^    fall_on(depth)/    fall_and_tell(me, 60000)/' > coin_run/runner.blood
printf '\npriv fn fall_and_tell(me: gdblood.Instance<Runner>, depth: i64) -> i64 needs { gdblood.Godot } {\n    if depth == 0 { me.node().get_index(); 0 } else { fall_and_tell(me, depth - 1) + depth }\n}\n' >> coin_run/runner.blood
replay 4 "it makes another call into Godot"
printf '%s\n' "$runner" > coin_run/runner.blood
record FALLS_LOUDLY=1 2>/dev/null
replay 6 "A replay has more stack, so it cannot tell whether that still happens"
printf '%s\n' "$runner" | sed 's/^    if depth == 0 { 0 } else { Runner.fall_loudly/    if depth == 99999900 { 0 } else { Runner.fall_loudly/' > coin_run/runner.blood
replay 3 "it makes another call"
printf '%s\n' "$runner" > coin_run/runner.blood

echo "A trap in a small function, which an optimized build has inside of another"
record LOSES=lose_small
replay 0 "coin_run.second_after at"
record LOSES=lose_generic
replay 0 "coin_run.first_after at"

echo "A trap on another thread"
record WITH_THREAD_BUG=1
replay 0 "$trap_line"
grep -q "Trap in event .*, Runner.coin_at of object" "$work/log" || fail "the trap on the thread is not there"
printf '%s\n' "$runner" | sed 's/s.coins\[index.to_u64()\].worth/0/' > coin_run/runner.blood
replay 4 "the trap that ended it in the recording did not come"
printf '%s\n' "$runner" > coin_run/runner.blood

echo "Edits from several threads keep their order"
record WITH_THREADS=1
replay 0 "all as in the recording"
replay 0 "on another thread" --events --function Runner.add_slowly

echo "What background jobs made is on the tape, and they do not run again"
for events in 0 30; do
  record WITH_JOBS=1 GDBLOOD_RECORD_SEGMENT_EVENTS="$events"
  replay 0 "all as in the recording"
done
record WITH_JOBS=1
replay 0 "told that the job \`coin_run.run_lap\` ended" --events
grep -q "told that the job \`coin_run.stumble\` ended: .*coin_run/runner.blood:" "$work/log" || fail "the job's trap is not named"
printf '%s\n' "$runner" | sed 's/^pub fn stumble(.*/pub fn stumble(index: u64) -> i64 { dbg(index).to_i64() }/' > coin_run/runner.blood
replay 0 "all as in the recording"
if grep -q "coin_run/runner.blood:.*: 5" "$work/log"; then fail "a job ran in the replay"; fi
printf '%s\n' "$runner" | sed 's/pub best: Result<u64, str>/pub best: Option<str>/; s/best: .Ok(steps)/best: .None/; s/lap.best is .Ok(3)/lap.best is .None/' > coin_run/runner.blood
replay 3 "it makes something else than in the recording"
printf '%s\n' "$runner" > coin_run/runner.blood
gdblood/gdblood build

echo "What a job gets is compared too"
record WITH_ORDERS=1
replay 0 "all as in the recording"
printf '%s\n' "$runner" | sed 's/sizes: \[1, 2, 3\]/sizes: [1, 5, 3]/' > coin_run/runner.blood
replay 3 "the job \`coin_run.pack\` gets another input, which differs in \`sizes[1]\`"
printf '%s\n' "$runner" | sed 's/Vec.filled(20000, 7)/Vec.filled(20000, 8)/' > coin_run/runner.blood
replay 3 "the job \`coin_run.pack\` gets another input, which differs in \`sizes\`"
printf '%s\n' "$runner" > coin_run/runner.blood
record WITH_BRANCHES=1
replay 6 "1 background job got an input of a type that a tape cannot hold, which may differ: \`coin_run.count_branches\`"

echo "Every value on a tape is compared or used"
kept=()
keep() {
  record "$@" 2>/dev/null
  replay 0 "Played"
  kept+=("$work/kept${#kept[@]}")
  mv "$tape" "${kept[-1]}"
}
keep GDBLOOD_RECORD_SEGMENT_EVENTS=60 WITH_BUG=1 WITH_EDIT_TWICE=1
keep GDBLOOD_RECORD_SEGMENT_EVENTS=60 WITH_JOBS=1 WITH_ORDERS=1
keep WITH_THREADS=1
record FALLS=1 2>/dev/null
replay 0 "the stack overflows, as in the recording"
python3 "$ROOT/scripts/tape_records_test.py" .gdblood/replay/libcoin_run.so "${kept[@]}" "$tape" >"$work/log" 2>&1 ||
  fail "a change of a tape goes unnoticed"

echo "No tape when the author wants none"
GDBLOOD_RECORD=0 timeout 120 "$godot" --headless --path godot --quit-after 10 >"$work/log" 2>&1 </dev/null
if grep -q "keeps a tape" "$work/log"; then fail "it recorded all the same"; fi
timeout 120 "$godot" --headless --editor --path godot --quit-after 10 >"$work/log" 2>&1 </dev/null
if grep -q "keeps a tape" "$work/log"; then fail "the editor kept a tape"; fi

echo "A clock that the tape does not have is reported when the game is built"
sed -i 's/^    let friend = me.friend()/    let clock: fn() -> u64 = { => std.perf.now_ns() }\n    let _now = clock()\n&/' coin_run/runner.blood
gdblood/gdblood build >"$work/log" 2>&1 || fail "a warning stopped the build"
grep -qE 'coin_run/runner.blood:[0-9]+: warning: .*now_ns' "$work/log" || fail "the clock was not reported"
echo "replay: passed"
