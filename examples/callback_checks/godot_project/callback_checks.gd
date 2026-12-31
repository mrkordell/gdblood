extends Control

# Godot calls Blood objects back while they are calling Godot, trapping, or being freed.
# Every call has to arrive, and every mistake has to be reported once without a crash.
# Each error this scene expects is taken from the log; any other one fails it.

class ErrorLog extends Logger:
	var _lock := Mutex.new()
	var _messages: PackedStringArray = []
	var _warnings: PackedStringArray = []

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		_lock.lock()
		(_warnings if error_type == ERROR_TYPE_WARNING else _messages).append(rationale if rationale else code)
		_lock.unlock()

	func take() -> PackedStringArray:
		_lock.lock()
		var taken := _messages
		_messages = []
		_lock.unlock()
		return taken

	func take_warnings() -> PackedStringArray:
		_lock.lock()
		var taken := _warnings
		_warnings = []
		_lock.unlock()
		return taken


class CallingChild extends Control:
	func _ready() -> void:
		get_parent().on_event("child_ready")

	func _notification(what: int) -> void:
		if what == 1234:
			get_parent().on_event("poked")
			get_parent().measure()


class TrapSetter extends Node:
	var target: StressNode

	func _notification(what: int) -> void:
		if what == 1234:
			target.trap_outside()


class Bumper extends Node:
	var target: StressNode

	func _notification(what: int) -> void:
		if what == 1234:
			target.bump()


class Killer extends Node:
	var target: Object

	func _notification(what: int) -> void:
		if what == 1234:
			target.free()


class LambdaMaker extends Node:
	var step := 1

	func make() -> Callable:
		return func(value: int) -> int: return value + step


class Witness extends Node:
	var freed_counts: Array[int] = []

	func on_freed(count: int) -> void:
		freed_counts.append(count)


var _log := ErrorLog.new()
var _failures := 0
var _passed := 0


func _expect(condition: bool, message: String) -> void:
	if condition:
		_passed += 1
	else:
		_failures += 1
		print("GDBLOOD_CALLBACKS_FAIL: ", message)


class Mortal extends RefCounted:
	var order: Array
	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE:
			order.append("gone")


func _expect_errors(fragments: Array[String], during: String) -> void:
	var errors := _log.take()
	var matches := errors.size() == fragments.size()
	for i in fragments.size():
		matches = matches and errors[i].contains(fragments[i])
	_expect(matches, "%s: expected errors %s, got %s" % [during, fragments, errors])


func _check_structs_by_name() -> void:
	var old := RowList.way_report()
	var new := RowList.new_way_report()
	for report: Dictionary in [old, new]:
		_expect(report.load == PackedInt32Array([1]) and report.wait == PackedInt32Array([2]), "the fields by name of %s" % [report])
	_expect(old.size() == 25 and new.size() == 26 and old.first == PackedInt32Array([3]), "all fields by name")
	_expect_errors([], "reading fields by name")
	_expect(not new.has("first"), "no field under the old name, so that reading it is an error")
	_expect(RowList.read_way_report(old) == PackedInt32Array([1, 2, 3]), "a struct by name as an argument")
	_expect(RowList.read_new_way_reports([new, new]) == 2, "a list of structs by name")
	_expect_errors([], "structs by name as arguments")
	# The lists as a script writes them, which Godot does not convert inside a Dictionary.
	var plain := RowList.way_report()
	var typed: Array[int] = [8, 9]
	plain.merge({ "load": [7, 7], "wait": typed, "first": [6], "pace": [1, 2.5], "flags": [255], "spots": [Vector3.ONE], "kind": [] }, true)
	_expect(RowList.read_way_report(plain) == PackedInt32Array([7, 8, 6]), "ordinary lists in a struct by name")
	_expect_errors([], "ordinary lists in a struct by name")
	plain["load"] = [7, 5000000000]
	RowList.read_way_report(plain)
	_expect_errors([".load[1]: expected an int from -2147483648 to 2147483647, got int 5000000000", "argument 1 does not fit the method's type"], "a number that does not fit in a list")
	_expect(RowList.next_row(6) == 7, "a number that fits")
	RowList.next_row(5000000000)
	_expect_errors(["expected an int from -2147483648 to 2147483647, got int 5000000000", "argument 1 does not fit the method's type"], "a number that does not fit")
	RowList.read_new_way_reports([new, old])
	_expect_errors(["[1].start: `NewWayReport` needs it, and it is missing, and `NewWayReport` has no `first`", "expected Array[Dictionary], got one with something else in it", "argument 1 does not fit the method's type"], "a struct written for the old names")
	old["laod"] = 1
	RowList.read_way_report(old)
	_expect_errors(["`WayReport` has no `laod`", "argument 1 does not fit the method's type"], "a misspelled field")


func _check_records() -> void:
	var gate := {"kind": "gate", "turn": 2, "step": 0, "owner": self, "rows": [{"depth": 1.5, "seats": 9}, {&"depth": 2}]}
	gate["whole"] = gate  # Never read, or it would be nested too deeply.
	var tiles := {Vector3i(1, 0, 0): gate, Vector3i(2, 0, 0): {&"kind": "floor", "turn": null, "height": 3}}
	_expect(RowList.describe_tiles(tiles) == PackedStringArray(["1 gate 2 0 0.5 2 3.5", "2 floor -1 5 3.0 0 0.0"]), "records by cell: %s" % [RowList.describe_tiles(tiles)])
	_expect(RowList.describe_tiles({}).is_empty(), "no records")
	# Records in records of their own kind, and one in itself: where nobody looks, and where the struct does.
	var trunk := {"name": "trunk", "children": [{"name": "a", "age": 3}, {"name": "b", "children": [{"name": "c"}]}], "by_side": {"left": {"name": "d"}}}
	trunk["whole"] = trunk
	_expect(RowList.describe_branch(trunk) == "trunk(a b(c) left d)", "a record with its own kind in it: %s" % RowList.describe_branch(trunk))
	_expect_errors([], "a record with its own kind in it")
	trunk["children"].append_array([trunk, trunk])
	RowList.describe_branch(trunk)
	_expect("nested over 100 deep" in "\n".join(_log.take()), "a record that is inside itself")
	trunk.clear()
	_expect_errors([], "records by cell")
	gate.erase("whole")
	gate.rows[1] = {"deep": 1.0}
	RowList.describe_tiles(tiles)
	_expect_errors(["[(1, 0, 0)].rows[1].depth: `TileRow` needs it, and it is missing", "expected Dictionary[Vector3i, Dictionary], got one with something else in it", "argument 1 does not fit the method's type"], "a record in a record without its field")


func _expect_seen(dial: Dial, wanted: Array[String], during: String) -> void:
	var seen: PackedStringArray = dial.take_seen()
	for event in wanted:
		_expect(event in seen, "%s: %s did not reach the dial, only %s" % [during, event, seen])
	_expect_errors([], during)


func _ready() -> void:
	OS.add_logger(_log)
	await _check_dial()
	_check_knob()
	_check_traps()
	_check_freeing()
	_check_notifications()
	_check_conversions()
	await _check_resources()
	_check_missing_objects()
	_check_containers()
	_check_switchboard()
	await _check_row_handlers()
	_check_freed_nodes()
	_check_kept_resources()
	_check_fields()
	_check_busy_objects()
	_check_exported_objects()
	_check_wrong_objects_inside()
	_check_new_results()
	_check_threads()
	_check_plain_state()
	await _check_jobs()
	await _check_callables()
	await _check_typed_callbacks()
	await _check_waiting()
	await _check_shared_behaviour()
	_check_signal_enums()
	await _check_fast_signals_and_buffers()
	await _check_v02_ergonomics()
	_check_odd_layouts()
	_check_repeated_calls()
	_expect_errors([], "the whole run")
	OS.remove_logger(_log)
	if _failures == 0:
		print("GDBLOOD_CALLBACKS_PASS: %d checks" % _passed)
	get_tree().quit(1 if _failures > 0 else 0)


func _check_repeated_calls() -> void:
	var calls := RepeatedCalls.new()
	add_child(calls)
	calls.count_name_lookups()
	var lookups := calls.count_name_lookups()
	_expect(lookups == 0, "calls made again looked up %d names" % lookups)
	calls.free()


static func _triple(value: int) -> int:
	return value * 3


func _plus_one(value: int) -> int:
	return value + 1


# In a function of its own, whose temporary values are gone when it returns.
func _keep_lambda(keeper: CallableKeeper) -> int:
	var captured := RefCounted.new()
	keeper.keep(func(value: int) -> int: return value if captured else -1)
	return captured.get_instance_id()


func _check_shared_behaviour() -> void:
	var barrel := Barrel.new()
	add_child(barrel)
	var gate := Gate.new()
	barrel.hit(1)
	await get_tree().process_frame
	_expect(barrel.modulate.g == 0.5 and not barrel.is_queued_for_deletion(), "a hit shows")
	barrel.hit(1)
	await _frames(2)
	_expect(not is_instance_valid(barrel), "a barrel bursts")
	gate.hit(50)
	_expect(gate.modulate.g == 0.5 and gate.name == "OpenGate", "a gate opens")
	gate.free()

	var bomb := Bomb.new()
	var near: Array[Node2D] = [Barrel.new(), Gate.new(), Barrel.new()]
	add_child(near[0])
	_expect(near.all(bomb.touch) and not bomb.touch(bomb), "a bomb finds what can be hit")
	near[2].free()
	bomb.explode(50)
	await _frames(3)
	_expect(not is_instance_valid(near[0]), "a bomb bursts a barrel")
	_expect(near[1].name == "OpenGate", "a bomb hits different things")
	_expect_errors([], "a bomb leaves out what was freed")
	near[1].free()
	bomb.free()


func _wait_until(condition: Callable) -> bool:
	var end := Time.get_ticks_msec() + 60000
	while not condition.call() and Time.get_ticks_msec() < end:
		await get_tree().process_frame
	return condition.call()


func _frames(count: int) -> void:
	for i in count:
		await get_tree().process_frame


func _check_waiting() -> void:
	var waiter := Waiter.new()
	add_child(waiter)
	waiter.close_later(0.02)
	var heard: PackedStringArray = waiter.take_heard()
	_expect(heard.is_empty(), "nothing is called at once")
	await _wait_until(func() -> bool:
		heard.append_array(waiter.take_heard())
		return heard.size() >= 3)
	heard.sort()
	_expect(heard == PackedStringArray(["closed", "closed left", "closed right"]), "all are called later: %s" % heard)

	# All the kinds of wait, a loop and a jump.
	waiter.start()
	_expect(waiter.take_heard() == PackedStringArray(["0"]) and waiter.waits(), "the first step runs at once")
	heard.clear()
	await _wait_until(func() -> bool:
		heard.append_array(waiter.take_heard())
		return heard.size() >= 1)
	_expect(heard == PackedStringArray(["1"]), "a step waits for a signal")
	waiter.knock()
	waiter.knock()
	_expect(waiter.take_heard() == PackedStringArray(["2"]), "a signal with arguments goes on once")
	_expect(await _wait_until(func() -> bool: return not waiter.waits()), "the steps end")
	heard = waiter.take_heard()
	_expect(heard == PackedStringArray(["3", "3", "3", "10"]), "a loop and a jump: %s" % heard)

	# Starting again ends the earlier run, whatever that waits for.
	waiter.start_at(1)
	waiter.start_at(1)
	waiter.start_at(0)
	waiter.start_at(1)
	waiter.take_heard()
	await get_tree().create_timer(0.05).timeout
	_expect(waiter.take_heard().is_empty(), "the timer of an earlier run does nothing")
	waiter.knock()
	_expect(waiter.take_heard() == PackedStringArray(["2"]), "one run is left")
	waiter.stop_cycle()
	await _frames(5)
	_expect(waiter.take_heard().is_empty() and not waiter.waits(), "a stopped run is over")

	# A copy, and a scene saved meanwhile, have no wait of their own and can start.
	waiter.start_at(1)
	var scene := PackedScene.new()
	_expect(scene.pack(waiter) == OK, "a waiting object is packed")
	for copy: Waiter in [waiter.duplicate(), scene.instantiate()]:
		add_child(copy)
		_expect(not copy.waits(), "a copy does not wait")
		copy.start_at(1)
		_expect(copy.waits() and copy.take_heard() == PackedStringArray(["1"]), "a copy starts")
		copy.knock()
		_expect(copy.take_heard() == PackedStringArray(["2"]), "a copy goes on")
		copy.free()
	_expect(waiter.waits() and waiter.take_heard() == PackedStringArray(["1"]), "the original still waits")
	_expect(waiter.get_meta_list().is_empty(), "nothing of the steps is in the metadata")
	waiter.stop_cycle()

	# Steps that trap, stop their own run, start another one, or wait for nothing.
	_expect_errors([], "steps")
	waiter.start_wrong()
	await _frames(4)
	_expect(waiter.take_heard() == PackedStringArray(["wrong 0", "wrong 1"]) and not waiter.waits(), "a trap is the last step")
	_expect(_log.take().size() == 1, "a trap in a step is reported once")
	waiter.start_early(0)
	await _frames(4)
	_expect(waiter.take_heard() == PackedStringArray(["early 0"]) and not waiter.waits(), "a step stops its run")
	waiter.start_early(20)
	await _frames(4)
	_expect(waiter.take_heard() == PackedStringArray(["early 20", "early 30", "early 31"]), "a step starts another run")
	waiter.start_early(50)
	_expect(not waiter.waits(), "nothing waits for a signal that is not there")
	_expect_errors(["cannot wait for `no_such_signal`"], "a signal that is not there")

	# Freed while it waits: by others, and by itself.
	waiter.start_at(0)
	waiter.close_later(0.02)
	waiter.free()
	var other := Waiter.new()
	add_child(other)
	other.start_early(39)
	var other_id := other.get_instance_id()
	_expect(await _wait_until(func() -> bool: return not is_instance_id_valid(other_id)), "a step can free its object")
	_expect_errors([], "objects freed while they wait")

	# The scene is paused: a timer goes on, as in GDScript.
	waiter = Waiter.new()
	add_child(waiter)
	get_tree().paused = true
	waiter.close_later(0.01)
	heard.clear()
	await _wait_until(func() -> bool:
		heard.append_array(waiter.take_heard())
		return heard.size() >= 3)
	_expect(heard.size() == 3, "a timer goes on while the scene is paused")
	get_tree().paused = false
	waiter.free()


func _check_callables() -> void:
	var keeper := CallableKeeper.new()
	add_child(keeper)
	var seen := []
	var offset := 100
	var lambda := func(value: int) -> int:
		seen.append(value)
		return value + offset
	_expect(keeper.call_now(lambda, 5) == 105 and seen == [5], "a lambda is called with what it captured")
	_expect(keeper.call_now(_plus_one, 5) == 6, "a named method is called")
	_expect(keeper.call_now(_triple, 5) == 15, "a static function is called")
	_expect(keeper.call_now(func(value: int, more: int) -> int: return value - more, 5) == null, "a call without enough arguments")
	_expect(_log.take().size() >= 1, "it is an error")
	_expect(keeper.call_now((func(value: int, more: int) -> int: return value - more).bind(2), 5) == 3, "a lambda with a bound value")
	_expect(keeper.call_now((func() -> int: return 9).unbind(1), 5) == 9, "a lambda with an argument unbound")
	_expect(keeper.describe(Callable(self, "_plus_one").bind(3)) == "_plus_one 1 true", "a named method with a bound value is no lambda")

	# Given back, it is the very same callable.
	_expect(keeper.give_back(lambda) == lambda and keeper.give_back(lambda).call(1) == 101, "a lambda comes back")
	_expect(keeper.give_back(Callable(self, "_plus_one")) == Callable(self, "_plus_one"), "a named method comes back")
	_expect(keeper.give_back(Callable()) == Callable(), "an empty callable comes back")
	_expect(keeper.bind_more(func(a: int, b: int, c: String) -> Array: return [a, b, c]).call(0) == [0, 1, "two"], "values bound in Blood")
	_expect(keeper.bind_more((func(a: int, b: int, c: String, d: int) -> Array: return [a, b, c, d]).bind(3)).call(0) == [0, 1, "two", 3],
			"values bound in Blood come before those it had")

	# A field keeps it, and what it captured, and no longer than that.
	var captured_id := _keep_lambda(keeper)
	keeper.wait_for(func(value: int) -> void: seen.append(value * 2))
	seen.clear()
	_expect(keeper.is_kept_valid() and is_instance_id_valid(captured_id), "a kept lambda is alive")
	_expect(keeper.call_kept(21) == 21 and seen == [42], "kept lambdas are called later")
	keeper.keep(func(value: int) -> void: seen.append(value))
	_expect(not is_instance_id_valid(captured_id), "a lambda that is replaced goes, with what it captured")
	keeper.call_kept_later(77)
	_expect(not 77 in seen, "a deferred call waits")
	await get_tree().process_frame
	_expect(77 in seen, "a deferred call comes")

	_expect_errors([], "kept lambdas")
	seen.clear()
	keeper.call_let_go()
	_expect(seen == [1], "a lambda can be called until the method returns that let go of it: %s" % [seen])
	_expect(not keeper.is_kept_valid(), "and no longer than that")
	_expect_errors([], "a lambda that is called after its field let go")
	var order := []
	var item := Mortal.new()
	item.order = order
	keeper.keep_item(item)
	item = null
	keeper.let_go_of_item(func() -> void: order.append("next"))
	_expect(order == ["gone", "next"], "a script's own object goes when the field lets go of it: %s" % [order])
	keeper.keep(func(value: int) -> void: seen.append(value))
	keeper.call_after(func() -> void: keeper.keep(Callable()))
	_expect(seen == [1], "a lambda that an inner method let go of is gone for the outer one: %s" % [seen])
	_expect_errors(["the Callable is a lambda or a `GodotValue` that no field keeps any more"], "a lambda that is called after an inner method let go")

	# The object it was made in goes first.
	var maker := LambdaMaker.new()
	keeper.keep(maker.make())
	_expect(keeper.call_kept(1) == 2, "a lambda of another object")
	maker.free()
	_expect_errors([], "callables")
	_expect(not keeper.is_kept_valid(), "a lambda whose object is gone is not valid")
	_expect(keeper.call_kept(1) == null and _log.take().size() >= 1, "calling it is an error")

	keeper.connect_to(func() -> void: seen.append("renamed"))
	keeper.name = "Other"
	_expect("renamed" in seen, "a signal connected in Blood to a lambda")
	keeper.ask()
	_expect(keeper.get_meta("answered") == "why 1 b 2.5 true" and keeper.get_meta("partly") == "why 1 b 2.5"
			and keeper.get_meta("four") == "7 8 9 ten", "three and four bound values")
	_expect_errors([], "bound values")
	keeper.hear_renamed()
	_expect_errors(["For several values give the handler a list"], "a second connection to a handler")
	keeper.renamed.emit()
	_expect(keeper.get_meta("renamed_one") == 7 and keeper.get_meta("renamed_all") == 216, "one connection with a list of values")
	keeper.free()


## Lets frames pass until `runner` has heard `count` things, for ten seconds at most.
func _hear(runner: JobRunner, count: int) -> PackedStringArray:
	var heard: PackedStringArray = []
	var end := Time.get_ticks_msec() + 60000
	while heard.size() < count and Time.get_ticks_msec() < end:
		await get_tree().process_frame
		heard.append_array(runner.take_heard())
	return heard


func _check_jobs() -> void:
	var runner := JobRunner.new()
	runner.name = "Runner"
	add_child(runner)
	_expect(not runner.is_running() and runner.progress() == 0.0, "no job runs before one is started")

	# A result that Godot has no type for, made on several threads.
	runner.play(20)
	_expect(runner.is_running(), "a job runs until its handler is called")
	_expect(runner.take_heard().is_empty(), "no handler is called inside the call that starts the job")
	var heard := await _hear(runner, 1)
	_expect(heard.size() == 1 and heard[0].begins_with("20 days, ") and heard[0].ends_with(" goals, 1.0, false, Runner"),
			"the handler gets the days, on the main thread: %s" % heard)
	_expect(not runner.is_running() and runner.progress() == 1.0, "the job is over")
	_expect(runner.kept_days() == 20, "the handler keeps the list that the job made")
	_expect_errors([], "a job")

	# Progress moves, and cancelling is heard.
	runner.play(100000000)
	var end := Time.get_ticks_msec() + 60000
	while runner.progress() == 0.0 and Time.get_ticks_msec() < end:
		await get_tree().process_frame
	_expect(runner.progress() > 0.0 and runner.progress() < 1.0, "progress is seen while the job runs")
	runner.cancel()
	_expect(await _hear(runner, 1) == PackedStringArray(["season cancelled"]), "a cancelled job says so")
	runner.cancel()

	# Many at once, one of which starts another from its handler.
	runner.count_many(20)
	heard = await _hear(runner, 21)
	heard.sort()
	var wanted: PackedStringArray = ["next: 10000"]
	for i in 20:
		wanted.append("job %d: %d" % [i, i * i])
	wanted.sort()
	_expect(heard == wanted, "each job has its own input and label: %s" % heard)

	# Far more than run at once: the others wait, and none is lost.
	runner.count_many(1000)
	heard = await _hear(runner, 1001)
	heard.sort()
	wanted = ["next: 10000"]
	for i in 1000:
		wanted.append("job %d: %d" % [i, i * i])
	wanted.sort()
	_expect(heard == wanted, "a thousand jobs of one frame are each heard once: %d" % heard.size())
	_expect_errors([], "a thousand jobs")

	# Jobs share a value with the object and each other. It outlives the field as long as one reads it.
	runner.freeze(2000)
	_expect(runner.venues() == 2000, "a frozen value is read on the main thread")
	runner.count_seats(40)
	runner.thaw()
	for i in 3:
		await get_tree().process_frame
	heard = await _hear(runner, 39)
	runner.cancel()
	heard.append_array(await _hear(runner, 1))
	heard.sort()
	wanted = ["seats 0: nothing"]
	for i in range(1, 40):
		wanted.append("seats %d: %d" % [i, 1999000 + i])
	wanted.sort()
	_expect(heard == wanted, "jobs share a frozen value: %s" % heard)
	_expect_errors([], "a frozen value")
	runner.venues()
	_expect_errors(["`Frozen.none()` has no value to read"], "a field without a frozen value")

	# Jobs that never end hold up the others for a moment only.
	var endless := JobRunner.new()
	for i in 20:
		endless.wait_for_cancel()
	runner.count_many(3)
	heard = await _hear(runner, 3)
	heard.sort()
	_expect(heard == PackedStringArray(["job 0: 0", "job 1: 1", "job 2: 4"]), "twenty endless jobs let others pass: %s" % heard)
	endless.free()
	_expect_errors([], "endless jobs")

	# A paused scene still hears.
	get_tree().paused = true
	runner.count_many(1)
	_expect(await _hear(runner, 1) == PackedStringArray(["job 0: 0"]), "a job ends while the scene is paused")
	get_tree().paused = false

	var path := OS.get_user_data_dir().path_join("job_check.txt")
	runner.write_and_read(path)
	_expect(await _hear(runner, 1) == PackedStringArray(["written by a job"]), "a job reads and writes files")
	DirAccess.remove_absolute(path)

	# Lists that the job made ready for Godot.
	var names: Array = []
	runner.named.connect(func(some: PackedStringArray) -> void: names.append(some))
	runner.find_paths(3000)
	_expect(await _hear(runner, 1) == PackedStringArray(["9000 steps"]), "a job makes values for Godot")
	_expect(names == [PackedStringArray(["one", "two"])], "a signal takes %s from a job" % [names])
	var paths: Array[Array] = runner.see_paths()
	_expect(paths.size() == 3000 and paths[2999] == [Vector3i(2999, 0, 0), Vector3i(2999, 1, 0), Vector3i(2999, 2, 0)], "the paths end with %s" % [paths.back()])
	_expect(is_same(paths, runner.see_paths()), "the paths are not copied")
	var last: Array[Vector3i] = paths[2999]
	_expect(last.size() == 3, "a list in a list has its type")
	runner.find_paths(1)
	await _hear(runner, 1)
	_expect(runner.see_paths().size() == 1 and paths.size() == 3000, "new paths leave the old ones alone")
	_expect(runner.take_paths() == [[Vector3i(0, 0, 0), Vector3i(0, 1, 0), Vector3i(0, 2, 0)]], "a method takes the paths out of their field")
	_expect(runner.see_paths().is_empty(), "no paths are left")
	_expect_errors([], "values for Godot from a job")
	runner.find_paths(2)
	await _hear(runner, 1)
	_expect(runner.give_paths_after(func() -> void: runner.take_paths()).is_empty(), "the paths went to somebody else")
	_expect_errors(["a result is a lambda or a `GodotValue` that no field keeps any more"], "a value that is lost on the way")
	var other := JobRunner.new()
	other.find_paths(2)
	await _hear(other, 1)
	_expect(runner.give_paths_of(other, other.free).size() == 2, "a value outlives its object until the method returns")
	_expect_errors([], "a value whose object is freed on the way")
	runner.find_paths(2)
	await _hear(runner, 1)
	var chunks: Array[Array] = runner.paths_and_none()
	_expect(chunks.size() == 2 and chunks[0].size() == 2 and chunks[1] == [], "a list with a value and with none: %s" % [chunks])
	names.clear()
	runner.name_nobody()
	_expect(names == [PackedStringArray()], "a signal with no value for its list gives %s" % [names])
	_expect_errors([], "no value for Godot")
	runner.hide_object(runner.get_instance_id())
	await _hear(runner, 1)
	_expect_errors(["the job `callback_checks.hide_object` put an object into a `GodotValue`"], "an object in a value for Godot")
	runner.make_deep(20)
	await _hear(runner, 1)
	_expect_errors([], "a value that is not too deep")
	runner.make_deep(5000)
	_expect(await _hear(runner, 1) == PackedStringArray(["deep"]), "a job makes a value that is too deep")
	_expect_errors(["the job `callback_checks.make_deep` made a `GodotValue` that is nested over 100 deep"], "a value for Godot that is too deep")
	runner.find_paths(13)
	_expect(await _hear(runner, 1) == PackedStringArray(["no paths"]), "a trap before the values for Godot")
	_expect(_log.take().size() == 1, "that trap is reported once")

	# A trap in the job, and one in a thread the job started. The game and the object go on.
	_expect_errors([], "jobs before the traps")
	runner.trap(3)
	_expect(await _hear(runner, 1) == PackedStringArray(["trap failed"]), "the handler hears of a trap")
	_expect_errors(["index 3"], "a trap in a job")
	runner.trap(-2)
	_expect(await _hear(runner, 1) == PackedStringArray(["trap failed"]), "the handler hears of a number that does not fit")
	_expect_errors(["-2 does not fit, only whole numbers from 0 to 4294967295 do"], "a number that does not fit in a job")
	runner.trap(9)
	_expect(await _hear(runner, 1) == PackedStringArray(["trap failed"]), "the handler hears of a trap in par_map")
	_expect_errors(["job_runner.blood:"], "a trap in par_map in a job is reported once, with its place")
	# Either error may be the other's, and then both places are named.
	for i in 20:
		runner.trap_together()
		var ended := await _hear(runner, 2)
		ended.sort()
		_expect(ended == PackedStringArray(["first failed", "second failed"]), "two traps at once: %s" % ended)
		var errors := _log.take()
		_expect(errors.size() == 2, "two errors: %s" % errors)
		for error in errors:
			_expect(error.contains("job_runner.blood:"), "an error in par_map names a place: " + error)
			_expect(error.contains("index") and not error.contains("not here"), "and what is wrong: " + error)
	runner.start_without_room()
	_expect(runner.take_heard().is_empty(), "no handler is called inside start_job")
	_expect(await _hear(runner, 1) == PackedStringArray(["no room failed"]), "the handler hears that there was no room")
	_expect_errors(["there is no room for its input"], "a job without room")
	runner.trap(0)
	_expect(await _hear(runner, 1) == PackedStringArray(["trap: 1"]), "the next job works")

	# The object is freed while its job runs, and right before its job is answered.
	runner.wait_for_cancel()
	runner.count_many(3)
	runner.free()
	# It gets the record of the one that is gone.
	runner = JobRunner.new()
	for i in 20:
		await get_tree().process_frame
	_expect(runner.take_heard().is_empty(), "a new object hears nothing of the jobs of a freed one")
	runner.free()
	_expect_errors([], "an object freed with jobs running")

	# GDScript cannot make up a result.
	runner = JobRunner.new()
	runner.number_done(123456, "made up")
	_expect(runner.take_heard().is_empty(), "a made-up result reaches no handler")
	_expect_errors(["expected what a job of this handler's type gave, got int 123456", "argument 1 does not fit the method's type"], "a made-up result")
	runner.free()

	# In a method, on several threads, with the caller waiting.
	runner = JobRunner.new()
	add_child(runner)
	_expect(runner.squares(1000) == 332833500, "par_map in a method")
	runner.trap_in_par_map()
	_expect_errors(["job_runner.blood:"], "a trap in par_map in a method is reported once, with its place")
	_expect(runner.squares(10) == 285, "par_map after a trap")

	# Left running, for the extension to stop as the game quits.
	runner.wait_for_cancel()


func _check_dial() -> void:
	var dial := Dial.new()
	var slider := HSlider.new()
	slider.max_value = 100.0
	add_child(slider)
	slider.value_changed.connect(dial.on_level)
	dial.bind(slider, CallingChild.new())

	add_child(dial)
	_expect_seen(dial, ["ready", "child_ready"], "_ready adds a child that calls its parent")
	dial.resized.connect(dial.on_event.bind("resized"))
	dial.visibility_changed.connect(dial.on_event.bind("visibility"))
	dial.renamed.connect(dial.on_event.bind("renamed"))

	dial.set_level(7.0)
	_expect_seen(dial, ["level 7.0"], "setting a slider connected to the dial")
	dial.grow()
	_expect_seen(dial, ["resized"], "resizing itself")
	var minimum: Vector2 = dial.measure_again()
	_expect(minimum == Vector2(47, 20), "_get_minimum_size gave %s" % minimum)
	_expect_seen(dial, ["minimum_size"], "measuring itself")
	_expect(dial.get_tooltip(Vector2(5, 0)) == "level 7.0 at 5.0", "_get_tooltip gave " + dial.get_tooltip(Vector2(5, 0)))
	dial.conceal()
	_expect_seen(dial, ["visibility"], "hiding itself")
	dial.show()
	dial.rename()
	_expect_seen(dial, ["renamed"], "renaming itself")
	dial.poke_child()
	_expect_seen(dial, ["poked"], "a child that calls back")

	# The mistake the closures exist to prevent: the edit survives, the call back does not. The child also
	# calls `measure`, which only uses `me.node()`, and that needs no state.
	dial.poke_child_inside_edit()
	_expect_errors([
		"engine call inside `edit`",
		"closure is still running further up",
	], "an engine call inside edit")
	_expect_seen(dial, ["edit_finished"], "an engine call inside edit")

	dial.redraw()
	await get_tree().process_frame
	await get_tree().process_frame
	_expect_seen(dial, ["draw"], "redrawing")
	dial.free()
	slider.free()


func _check_knob() -> void:
	var knob := Knob.new()
	add_child(knob)
	knob.toggle_mode = true
	knob.switch_on()
	_expect(knob.get_toggles() == 1, "_toggled ran %d times" % knob.get_toggles())
	knob.free()


func _check_traps() -> void:
	var node := StressNode.new()
	node.fill(10)
	var order: Array[String] = []
	node.pinged.connect(func(_count: int, sender: Object, at: Vector2) -> void:
		order.append("handler %s %s %d" % [sender == node, at, node.bump()]))
	order.append("before")
	node.ping(Vector2.ONE)
	order.append("after")
	_expect(order == ["before", "handler true (1.0, 1.0) 1", "after"], "signal order was %s" % [order])
	_expect_errors([], "a handler that calls the sender")

	_expect(node.trap_outside() == 0 and node.number_at(1) == 1, "a trap outside a closure lost the state")
	_expect_errors(["out of bounds"], "a trap outside a closure")
	var setter := TrapSetter.new()
	setter.target = node
	_expect(node.poke_then_count(setter) == 10, "an inner trap ended the outer call")
	_expect_errors(["out of bounds"], "an inner trap")
	setter.free()

	# `bump` counted once above. An edit that traps changes nothing, and the object works on.
	_expect(node.trap_in_edit() == 0, "a trap did not return zero")
	_expect_errors(["out of bounds"], "a trap inside edit")
	_expect(node.bump() == 2 and node.number_at(9) == 9, "a trap inside edit changed the values")
	_expect(node.trap_in_read() == 0, "a trap in read did not return zero")
	_expect_errors(["out of bounds"], "a trap inside read")
	_expect(node.bump() == 3 and node.number_at(9) == 9, "a trap inside read changed the values")
	_expect(node.trap_in_edit_in_place() == 0, "a trap did not return zero")
	_expect_errors(["back to their defaults: StressNode#%d" % node.get_instance_id()], "a trap inside edit_in_place")
	node.fill(2)
	_expect(node.bump() == 1 and node.number_at(1) == 1 and node.get_text() == "a string long enough to live on the heap",
		"an object does not start again after a trap inside edit_in_place")

	var other := StressNode.new()
	other.name = "Other"
	node.trap_in_nested_edits(other)
	var messages := _log.take()
	_expect(messages.size() == 1 and messages[0].contains("back to their defaults: StressNode#%d (\"Other\")" % other.get_instance_id())
		and messages[0].contains("keeps the values from before it: StressNode#%d" % node.get_instance_id()),
		"a trap in nested edits said %s" % messages)
	_expect(node.bump() == 2 and other.bump() == 1, "a trap in nested edits left wrong values")
	_expect(node.edit_around(other) == 4 and node.bump() == 5 and other.bump() == 2, "an inner trap ended the outer edit")
	_expect_errors(["engine call inside `edit`", "keeps the values from before it"], "a trap in another object's method")
	_expect(node.leave_edits_early(other) == 603 and node.bump() == 7 and other.bump() == 4, "a return in an edit")
	_expect_errors([], "a return in an edit")
	var bumper := Bumper.new()
	bumper.target = node
	_expect(node.poke_in_read(bumper) and node.bump() == 9, "an engine call inside read")
	_expect_errors([], "an engine call inside read")
	bumper.free()
	other.free()
	node.free()
	_expect_errors([], "freeing objects after a trap")

	# Godot sets a property, and the author's conversion of its value traps.
	var hoard := Hoard.new()
	hoard.add(7)
	hoard.even = 4
	hoard.even = 5
	_expect_errors(["assert"], "a trap in the conversion of a property")
	_expect(hoard.even == 4 and hoard.add(1) == 8, "a trap in the conversion of a property changed the values")

	# More objects than there can be at once: a trap must not use up a place.
	Engine.print_error_messages = false
	for i in 70000:
		node = StressNode.new()
		if i % 2 == 0:
			node.trap_in_edit()
		else:
			node.trap_in_edit_in_place()
		node.free()
	Engine.print_error_messages = true
	node = StressNode.new()
	_expect(node.bump() == 1, "there is no place left after 70000 traps")
	node.free()
	_log.take()


func _check_freeing() -> void:
	var node := StressNode.new()
	node.fill(3)
	_expect(node.free_self() == 3 and not is_instance_valid(node), "free_self")
	_expect_errors([], "free_self")

	node = StressNode.new()
	node.fill(3)
	_expect(node.free_self_in_edit() == 3 and not is_instance_valid(node), "free_self_in_edit")
	# Its `_notification` hears NOTIFICATION_PREDELETE while the state is still out.
	_expect_errors(["closure is still running further up"], "free_self_in_edit")

	node = StressNode.new()
	node.fill(3)
	_expect(node.free_self_in_read() == 3 and not is_instance_valid(node), "free_self_in_read")
	_expect_errors([], "free_self_in_read")

	node = StressNode.new()
	_expect(node.free_then_read() == 0 and not is_instance_valid(node), "free_then_read")
	_expect_errors(["`StressNode` used after it was freed"], "free_then_read")

	node = StressNode.new()
	var killer := Killer.new()
	killer.target = node
	_expect(node.poke_then_count(killer) == 0 and not is_instance_valid(node), "a handler frees the object")
	_expect_errors(["`StressNode` used after it was freed"], "a handler frees the object")
	killer.free()


func _check_notifications() -> void:
	var dial := Dial.new()
	var created: PackedStringArray = dial.take_seen()
	_expect("notification %d" % NOTIFICATION_POSTINITIALIZE in created, "creation sent %s" % created)
	add_child(dial)
	dial.take_seen()
	dial.notification(1234)
	_expect(dial.take_seen() == PackedStringArray(["notification 1234", "notification 1235"]),
		"a notification sent from a notification is out of order")
	dial.theme_type_variation = &"Other"
	_expect_seen(dial, ["notification %d" % NOTIFICATION_THEME_CHANGED], "changing the theme")
	remove_child(dial)
	_expect_seen(dial, ["notification %d" % NOTIFICATION_EXIT_TREE], "leaving the tree")
	dial.free()

	var witness := Witness.new()
	var node := StressNode.new()
	node.fill(4)
	node.tell_when_freed(witness)
	node.free()
	_expect(witness.freed_counts == [4], "NOTIFICATION_PREDELETE told %s" % [witness.freed_counts])
	witness.free()
	_expect_errors([], "notifications")


func _check_conversions() -> void:
	var node := StressNode.new()
	var untyped: Variant = node
	node.fill(6)
	_expect(untyped.number_at(5.0) == 5 and untyped.number_at(true) == 1, "numbers do not convert")
	_expect(untyped.mix(1, 1, Color.RED) == Color(1, 1, 0, 1), "mix gave %s" % untyped.mix(1, 1, Color.RED))
	_expect(untyped.join(PackedStringArray(["a", "b"]), &"-") == "a-b", "packed strings do not cross")
	_expect(untyped.join(["a", "b"], "+") == "a+b", "an Array does not convert to a PackedStringArray")
	_expect(node.join(PackedStringArray(["a", "b"]), "+") == "a+b", "a typed call lost its array")
	_expect(node.shift(Rect2(1, 2, 3, 4)) == Rect2(2, 2, 3, 4), "a typed Rect2 changed on the way")
	_expect(untyped.shift(Rect2i(1, 2, 3, 4)) == Rect2(2, 2, 3, 4), "a Rect2i does not convert to a Rect2")
	_expect(node.same_object(null) == null and node.same_object(self) == self, "objects changed on the way")
	# GDScript only takes its typed path here because the call has no object arguments.
	var shared := StyleBoxFlat.new()
	node.tell_when_freed(shared)
	var same: Object = node.get_witness()
	_expect(same == shared, "a typed call returned another object")
	same = null
	_expect(shared.get_reference_count() == 2, "a typed call left its result with %d references" % shared.get_reference_count())
	node.tell_when_freed(null)
	_expect(shared.get_reference_count() == 1, "the state did not let go of an object")
	node.tags = PackedStringArray(["x", "y"])
	_expect(node.tags == PackedStringArray(["x", "y"]), "tags are %s" % node.tags)
	_expect(node.level == 1 and node.tint == Color(1, 0.5, 0.25), "exported defaults are wrong")
	node.free()
	_expect_errors([], "conversions")


func _check_resources() -> void:
	var texture := CheckerTexture.new()
	_expect(texture.get_size() == Vector2(2, 1) and texture.has_alpha(), "the texture has size %s" % texture.get_size())
	var image := texture.get_image()
	_expect(image != null and image.get_pixel(0, 0) == Color.RED, "_get_image gave %s" % image)
	_expect(image != null and image.get_reference_count() == 1, "_get_image leaked a reference")

	draw.connect(func() -> void:
		draw_texture_rect_region(texture, Rect2(1, 2, 3, 4), Rect2(5, 6, 7, 8), Color.BLUE, true, false))
	queue_redraw()
	await get_tree().process_frame
	await get_tree().process_frame
	_expect(texture.get_drawn() == [get_canvas_item(), Rect2(1, 2, 3, 4), Rect2(5, 6, 7, 8), Color.BLUE, true, false],
		"_draw_rect_region got %s" % [texture.get_drawn()])

	var mesh := SingleSurfaceMesh.new()
	var arrays := mesh.surface_get_arrays(0)
	_expect(arrays == [PackedVector3Array([Vector3(1, 2, 3)]), null], "_surface_get_arrays gave %s" % [arrays])
	_expect(mesh.get_aabb() == AABB(Vector3(1, 2, 3), Vector3(4, 5, 6)), "_get_aabb gave %s" % mesh.get_aabb())
	var material := ShaderMaterial.new()
	mesh.surface_set_material(0, material)
	_expect(mesh.get_material_id() == material.get_instance_id(), "_surface_set_material got another object")
	mesh.surface_set_material(0, null)
	_expect(mesh.get_material_id() == 0, "_surface_set_material did not get null")
	_expect(mesh.surface_get_material(0) == null, "_surface_get_material did not give null")
	_expect(material.get_reference_count() == 1, "the material has %d references" % material.get_reference_count())
	_expect_errors([], "resources")


func _check_missing_objects() -> void:
	var node := StressNode.new()
	var found: PackedStringArray = node.lookups_that_found_something()
	_expect(found.is_empty(), "lookups that should be empty: %s" % found)
	_expect_errors(["null object", "null object", "NoSuchClass"], "looking for missing objects")
	node.free()


class Talker extends Object:
	var node: StressNode

	func _to_string() -> String:
		return "bump %d" % node.bump()


# Godot calls Blood back while it sorts and prints, and refuses what a container cannot do.
func _check_containers() -> void:
	var node := StressNode.new()
	var holder := Talker.new()
	holder.node = node
	var list := [3, 1, 4, 1, 5, 9, 2, 6]
	holder.set_meta("list", list)
	var sorted: String = node.sort_list(holder)
	_expect(sorted.begins_with("8 [9, 6, 5, 4, 3, 2, 1, 1] bump "), "sorting with a Blood function gave " + sorted)
	_expect(list == [9, 6, 5, 4, 3, 2, 1, 1], "the sorted list is %s" % [list])
	_expect_errors([], "sorting with a Blood function")

	list = [1, 2, 3]
	var whole_numbers: Array[int] = [1]
	var constant := {"a": 1}
	constant.make_read_only()
	holder.set_meta("list", list)
	holder.set_meta("whole_numbers", whole_numbers)
	holder.set_meta("constant", constant)
	holder.set_meta("number", 1)
	node.change_wrongly(holder)
	var messages := _log.take()
	var wanted := ["no item with this index", "no item with this index", "a whole number", "a freed object",
		"no item with this index", "no such method"]
	for i in wanted.size():
		_expect(i < messages.size() and messages[i].contains(wanted[i]), "wrong change %d: %s" % [i, messages])
	_expect(messages.size() >= 11 and messages[-1].contains("no Array or Dictionary"), "wrong changes gave %s" % messages)
	_expect(messages.count("Dictionary is in read-only state.") == 3, "a read-only dictionary gave %s" % messages)
	_expect(list == [1, 2, 3] and whole_numbers == [1] and constant == {"a": 1}, "a wrong change was made")

	var gone := Node.new()
	var entries := {"number": 1, "freed": gone, "list": [1, "two"]}
	gone.free()
	var found: PackedStringArray = node.wrong_reads_that_found_something(entries)
	_expect(found.is_empty(), "wrong reads found %s" % found)
	_expect_errors([], "wrong reads")
	node.remove_meta("last")

	_check_nested(node, holder)
	_expect(node.as_map({&"a": 1, "b": 2}) == "a=1 b=2", "names as keys gave " + node.as_map({&"a": 1, "b": 2}))
	_expect(node.as_map({"a": 1, 2: 2}) == "no map", "a number among the keys gave " + node.as_map({"a": 1, 2: 2}))
	_expect(node.same_key_twice() == "no map", "the same key twice gave " + node.same_key_twice())
	_expect_errors([], "dictionaries as maps")
	node.print_inside_edit()
	_expect_errors(["engine call inside `edit`", "engine call inside `edit`", "engine call inside `edit`"], "printing inside edit")
	holder.free()
	node.free()


# A container can contain itself, and Blood would copy it for ever.
func _check_nested(node: StressNode, holder: Object) -> void:
	var list := []
	list.append_array([list, list])
	var dictionary := {}
	dictionary["self"] = dictionary
	var mixed := []
	mixed.append({"list": mixed})
	var bound := []
	bound.append(node.bump.bind(bound))
	for value: Variant in [list, dictionary, mixed, bound]:
		holder.set_meta("nested", value)
		_expect(node.reads_as_null(value, holder), "a container in itself was read")
		_expect_errors(["nested over 100 deep", "nested over 100 deep"], "a container in itself")
		value.clear()

	# Godot's own limit is just as low, so `str` and `==` are no use here.
	var hundred: Variant = node.nest(100, holder)
	_expect(_levels(hundred) == 100 and _levels(holder.get_meta("nested")) == 100, "100 levels were not kept")
	_expect(not node.reads_as_null(hundred, holder), "100 levels were read as null")
	_expect_errors([], "100 levels")
	holder.set_meta("nested", 0)
	for levels: int in [101, 20000]:
		_expect(_levels(node.nest(levels, holder)) == 100, "%d levels were not cut off" % levels)
		_expect(holder.get_meta("nested") is int, "%d levels were sent" % levels)
		_expect_errors(["nested over 100 deep", "nested over 100 deep"], "%d levels" % levels)


func _levels(value: Variant) -> int:
	var levels := 0
	while value is Array:
		value = value[0]
		levels += 1
	return levels


# A crash here means that a handle reached a freed object.
func _expect_heard(list: RowList, wanted: Array[String], during: String) -> void:
	var heard: PackedStringArray = list.take_heard()
	_expect(heard == PackedStringArray(wanted), "%s: heard %s, not %s" % [during, heard, wanted])


# A handler that is given a value when it is connected gets that value with every signal.
## A list that an author's own conversion makes: with its type, and empty where that gives no value.
func _check_own_lists() -> void:
	var bits := RowList.new()
	var seats: Array[bool] = bits.seats(2)
	_expect(seats == [true, true], "a list from an author's own conversion")
	var untyped: Variant = bits
	_expect(untyped.seats(0) == [] and untyped.seats(1).is_typed(), "no list, and one, from an author's own conversion")
	_expect_errors([], "lists from an author's own conversion")
	bits.free()


func _check_row_handlers() -> void:
	_check_own_lists()
	var list := RowList.new()
	add_child(list)

	# Each handler builds the whole list again, so the rows are looked up every time.
	list.fill(3)
	list.get_child(1).get_child(3).pressed.emit()
	list.get_child(2).get_child(1).pressed.emit()
	list.get_child(0).get_child(2).pressed.emit()
	list.get_child(0).get_child(0).text_submitted.emit("Ada")
	_expect_heard(list, ["cut 10", "move 10 up", "move 0 down", "retitled 10 Ada"], "rows")
	await get_tree().process_frame
	_expect(list.get_child_count() == 3, "the list has %d rows" % list.get_child_count())

	# The method takes its list by `move` and changes it. Godot's stays as it was.
	var rows := PackedInt64Array([1, 2, 3])
	list.show_rows(rows, 4)
	await get_tree().process_frame
	_expect(list.get_child_count() == 4 and rows == PackedInt64Array([1, 2, 3]), "%d rows from %s" % [list.get_child_count(), rows])
	_expect(RowList.add_lists(rows, rows) == PackedInt64Array([2, 4, 6]) and rows == PackedInt64Array([1, 2, 3]), "one list twice: %s" % [rows])
	for shapes: Array in [
		[PackedVector3Array([Vector3(1, 2, 3)]), PackedVector4Array([Vector4(1, 2, 3, 4)]), PackedColorArray([Color.RED, Color.BLUE])],
		[PackedVector3Array(), PackedVector4Array(), PackedColorArray()],
	]:
		_expect(RowList.same_shapes(shapes) == shapes, "%s came back as something else" % [shapes])
	var many := {}
	for i in 5000:
		many[Vector3i(i, 0, 1)] = [i, "text %d" % i, {}]
	for value: Variant in [[], {}, many, many.values()]:
		_expect(RowList.same_value(value) == value, "%d values came back as others" % value.size())
	RowList.add_lists(PackedInt64Array([1]), rows)
	_expect_errors(["out of bounds"], "an error in a function that was given its list")
	list.keep_rows(rows)
	list.callv("keep_rows", ["no list"])
	_expect_errors(["Cannot convert argument 1"], "a text for a list")
	_expect(rows == PackedInt64Array([1, 2, 3]), "the list is %s" % [rows])

	var typed: Array[Vector2] = [Vector2(1, 2), Vector2(3, 4)]
	var spots: Variant = list.shift_spots(typed, Vector2.ONE)
	_expect(spots is PackedVector2Array and spots == PackedVector2Array([Vector2(2, 3), Vector2(4, 5)]), "shifted to %s" % [spots])

	# The same handler with another value on each button, and one of them taken off.
	var buttons: Array[Button] = []
	for row in 3:
		var button := Button.new()
		buttons.append(button)
		list.connect_row(button, row)
	list.disconnect_row(buttons[1])
	for button in buttons:
		button.pressed.emit()
	_expect_heard(list, ["cut 0", "cut 2"], "one handler on three buttons, less one")
	list.disconnect_row(buttons[1])
	_expect_errors(["nonexistent"], "disconnecting twice")

	# Godot has one connection for each method of an object, so a second value has to be refused.
	list.connect_row(buttons[0], 5)
	_expect_errors(["`Button.pressed` of this object is already connected"], "a second value on one button")
	list.connect_row_flags(buttons[0], 5, CONNECT_REFERENCE_COUNTED)
	_expect_errors(["`Button.pressed` of this object is already connected"], "a second value, reference counted")
	buttons[0].pressed.emit()
	_expect_heard(list, ["cut 0"], "a second value on one button")
	list.disconnect_row(buttons[0])
	list.connect_row(buttons[0], 5)
	buttons[0].pressed.emit()
	_expect_heard(list, ["cut 5"], "another value after disconnecting")

	list.connect_row_flags(buttons[1], 6, CONNECT_ONE_SHOT)
	buttons[1].pressed.emit()
	buttons[1].pressed.emit()
	_expect_heard(list, ["cut 6"], "a one-shot connection")
	list.connect_row_flags(buttons[1], 7, CONNECT_DEFERRED)
	buttons[1].pressed.emit()
	_expect_heard(list, [], "a deferred connection, before the frame ends")
	await get_tree().process_frame
	await get_tree().process_frame
	_expect_heard(list, ["cut 7"], "a deferred connection")

	# A struct, both values of a Blood signal, and a handler as a callable.
	var cell_button := Button.new()
	list.connect_cell(cell_button, 4)
	cell_button.pressed.emit()
	list.connect_chosen(8)
	list.choose("Bo")
	(list.cut_callable(9) as Callable).call()
	_expect_heard(list, ["cell 4 2 0.5", "chosen Bo 8", "chosen Bo 9 true", "cut 9"], "other values")
	_expect(list.make_cell(3) == [3, 1, 0.25] and list.cell_row([6, 1, 0.0]) == 6, "a struct as an array")
	_expect_errors([], "handlers with values")
	var untyped: Variant = list
	var numbers := "expected an int from -2147483648 to 2147483647"
	for wrong: Array in [[[6, 1], "`Cell` has 3 fields, and the Array has 2 items"], [[6, "1", 0.0], '[1]: %s, got String "1"' % numbers], [[6, 1 << 40, 0.0], "[1]: %s, got int 1099511627776" % numbers]]:
		untyped.callv("cell_row", [wrong[0]])
		_expect_errors([wrong[1], "Cannot convert argument 1"], "%s for a cell" % [wrong[0]])

	_check_structs_by_name()
	_check_records()

	# The connection owns one reference to a resource, for as long as it lasts.
	var style := StyleBoxEmpty.new()
	style.content_margin_left = 2.0
	var counts: Array[int] = [style.get_reference_count()]
	list.connect_style(cell_button, style)
	counts.append(style.get_reference_count())
	cell_button.pressed.emit()
	counts.append(style.get_reference_count())
	list.disconnect_style(cell_button)
	counts.append(style.get_reference_count())
	list.connect_style(cell_button, style)
	cell_button.free()
	counts.append(style.get_reference_count())
	_expect(counts == [1, 2, 2, 1, 1], "references to a style held by a connection: %s" % [counts])
	var own_style: int = list.connect_own_style(buttons[2])
	_expect(is_instance_id_valid(own_style), "a style that only a connection holds was freed")
	buttons[2].pressed.emit()
	list.disconnect_style(buttons[2])
	_expect(not is_instance_id_valid(own_style), "disconnecting did not free the style")
	_expect_heard(list, ["cell 4 2 0.5", "styled 7 2.0", "cut 2", "styled 8 3.0"], "a style held by a connection")

	# A node is not owned. Once it is gone the handler gets null in its place.
	var target := Node2D.new()
	var pointer := Button.new()
	list.connect_target(pointer, target)
	pointer.pressed.emit()
	target.free()
	pointer.pressed.emit()
	pointer.pressed.disconnect(list.pointed)
	list.connect_target(pointer, null)
	pointer.pressed.emit()
	_expect_heard(list, ["pointed false true", "pointed true false", "pointed true false"], "a node held by a connection")
	_expect_errors([], "a node held by a connection")

	# A freed receiver takes its connections and what they hold with it.
	var gone := RowList.new()
	var kept := Button.new()
	gone.connect_style(kept, style)
	_expect(style.get_reference_count() == 2, "the connection does not hold the style")
	gone.free()
	_expect(style.get_reference_count() == 1 and kept.pressed.get_connections().is_empty(),
			"a freed receiver left its connection")
	kept.pressed.emit()
	_expect_errors([], "a signal after its receiver was freed")
	for button: Button in buttons + [pointer, kept]:
		button.free()
	list.free()
	_expect_errors([], "freeing the row list")


func _check_freed_nodes() -> void:
	var keeper := Keeper.new()
	var other := Node2D.new()
	other.name = "Other"
	keeper.watch(other)
	keeper.turn_other(0.5)
	_expect(keeper.sees_other() and is_equal_approx(keeper.other_angle(), 0.5), "a live object does not answer")
	_expect(keeper.get_other() == other, "get_other gave %s" % keeper.get_other())
	other.free()
	# New objects take over the memory and the slots of freed ones.
	var newer: Array[Node2D] = []
	for i in 500:
		newer.append(Node2D.new())

	_expect(not keeper.sees_other(), "a freed object is alive")
	keeper.turn_other(1.0)
	_expect_errors(["`Node2D.set_rotation` called on a freed object"], "a setter on a freed object")
	_expect(newer.all(func(node: Node2D) -> bool: return node.rotation == 0.0), "a stale handle reached a new object")
	_expect(keeper.other_angle() == 0.0, "a number from a freed object")
	_expect_errors(["`Node2D.get_rotation` called on a freed object"], "a number from a freed object")
	_expect(keeper.other_name() == "", "a name from a freed object")
	_expect_errors(["`Node.get_name` called on a freed object"], "a name from a freed object")
	_expect(keeper.other_parent() == false, "an object from a freed object")
	_expect_errors(["`Node.get_parent` called on a freed object"], "an object from a freed object")
	_expect(keeper.other_position() == Vector2.ZERO, "a vector from a freed object")
	_expect_errors(["`Node2D.get_position` called on a freed object"], "a vector from a freed object")
	_expect(keeper.other_children() == 0, "an array from a freed object")
	_expect_errors(["`Node.get_children` called on a freed object"], "an array from a freed object")
	keeper.give_other_a_child()
	_expect_errors(["`Node.add_child` called on a freed object"], "a child for a freed object")
	keeper.call_other()
	_expect_errors(["`Object.call` called on a freed object"], "a call by name on a freed object")
	keeper.emit_from_other()
	_expect_errors(["signal `noticed` emitted on a freed object"], "a signal of a freed object")
	keeper.free_other()
	_expect_errors(["`free` called on a freed object"], "freeing an object twice")

	keeper.adopt_other()
	_expect_errors(["`Node.add_child` not called: argument 1 is a freed object"], "a freed argument")
	keeper.tag_with_other()
	_expect_errors(["`Object.set_meta` not called: an argument holds a freed object"], "a freed object in an array")
	_expect(keeper.get_child_count() == 0 and not keeper.has_meta("other"), "a call with a freed argument went through")
	var noticed: Array = []
	keeper.noticed.connect(func(what: Object) -> void: noticed.append(what))
	keeper.notice_other()
	_expect(noticed.size() == 1 and noticed[0] == null, "a signal with a freed object gave %s" % [noticed])
	_expect_errors(["signal `noticed` carries a freed object"], "a signal with a freed object")
	_expect(keeper.get_other() == null, "a method returned a freed object")
	_expect_errors([], "returning a freed object")

	# Freed by what the method calls, between two uses of the same handle.
	var killer := Killer.new()
	killer.target = newer.pop_back()
	keeper.watch(killer.target)
	_expect(keeper.poke_then_ask_other(killer) == "", "an object freed during the method answered")
	_expect_errors(["`Node.get_name` called on a freed object"], "an object freed during the method")
	killer.free()

	var threads: Array[Thread] = []
	for i in 4:
		var thread := Thread.new()
		thread.start(func() -> void:
			for j in 50:
				keeper.other_angle())
		threads.append(thread)
	for thread in threads:
		thread.wait_to_finish()
	var errors := _log.take()
	_expect(errors.size() == 200 and Array(errors).all(func(text: String) -> bool:
		return text == "`Node2D.get_rotation` called on a freed object"), "threads reported %d errors" % errors.size())
	for node in newer:
		node.free()
	keeper.free()
	_expect_errors([], "freed nodes")


func _check_kept_resources() -> void:
	var keeper := Keeper.new()
	var id: int = keeper.make_and_keep_style()
	_expect(is_instance_id_valid(id), "a style kept in the state was freed")
	_expect(keeper.style_margin() == 0.0, "the kept style does not answer")
	var second: int = keeper.make_and_keep_style()
	_expect(not is_instance_id_valid(id), "a replaced style was not freed")

	var style := StyleBoxEmpty.new()
	keeper.keep_everywhere(style)
	# One here, and one each for the Option, the Map, the enum in a struct, the generic struct and the Variant.
	_expect(style.get_reference_count() == 6, "a nested resource has %d references" % style.get_reference_count())
	_expect(is_instance_id_valid(second), "a style kept in a field of its own was freed")
	keeper.keep_icons(3)
	_expect(keeper.icons_width() == 192, "the kept icons are %d wide" % keeper.icons_width())
	var kept := style.get_reference_count()
	keeper.reverse_icons()
	keeper.reverse_icons()
	_expect(style.get_reference_count() == kept and keeper.icons_width() == 192, "references change with an unrelated edit")
	var icon: WeakRef = weakref(keeper.first_icon())
	_expect(keeper.take_icons_width() == 192 and keeper.icons_width() == 0, "taken icons were gone, or stayed")
	_expect(icon.get_ref() == null and style.get_reference_count() == kept, "taken icons outlived the method")
	keeper.keep_spare(7.0)
	_expect(keeper.take_spare_margin() == 7.0 and keeper.take_spare_margin() == -1.0, "a taken style was gone, or stayed")
	keeper.keep_everywhere(style)
	keeper.forget_everything()
	_expect(style.get_reference_count() == 1 and not is_instance_id_valid(second), "forgotten resources are still kept")

	keeper.keep_everywhere(style)
	id = keeper.make_and_keep_style()
	keeper.free()
	_expect(style.get_reference_count() == 1 and not is_instance_id_valid(id), "a freed object kept its resources")

	keeper = Keeper.new()
	id = keeper.make_and_keep_style()
	keeper.keep_style_then_trap(style)
	_expect_errors(["trap"], "a trap while the state changes")
	_expect(style.get_reference_count() == 1, "a trap leaked the new resource")
	_expect(is_instance_id_valid(id) and keeper.style_margin() == 0.0, "a trap let go of the resource the object still has")
	keeper.keep_style_then_trap_in_place(style)
	_expect_errors(["back to their defaults"], "a trap while the state changes in place")
	_expect(style.get_reference_count() == 1 and not is_instance_id_valid(id) and keeper.style == null,
		"a trap in place left a resource")
	id = keeper.make_and_keep_style()
	_expect(is_instance_id_valid(id), "a style kept after a trap was freed")
	keeper.free()
	_expect(not is_instance_id_valid(id), "a style kept after a trap leaked")

	keeper = Keeper.new()
	keeper.keep_style_then_free_self(style)
	_expect(not is_instance_valid(keeper) and style.get_reference_count() == 1, "an object freed in its edit kept a resource")
	_expect_errors([], "kept resources")


func _check_exported_objects() -> void:
	var root := Node.new()
	var keeper := Keeper.new()
	var target := Node2D.new()
	root.add_child(keeper)
	root.add_child(target)
	keeper.owner = root
	target.owner = root
	var style := StyleBoxFlat.new()
	style.corner_detail = 3
	keeper.style = style
	keeper.target = target
	_expect(style.get_reference_count() == 2 and keeper.style == style, "an exported style is not kept")
	for property in keeper.get_property_list():
		if property.name == "style":
			_expect(property.hint == PROPERTY_HINT_RESOURCE_TYPE and property.hint_string == "StyleBox", "style is %s" % property)
		if property.name == "target":
			_expect(property.hint == PROPERTY_HINT_NODE_TYPE and property.hint_string == "Node2D", "target is %s" % property)
	keeper.set("style", Gradient.new())
	_expect_errors(["expected a StyleBox, got a Gradient"], "a resource of the wrong class")
	keeper.set("target", root)
	_expect_errors(["expected a Node2D, got a Node"], "a node of the wrong class")
	_expect(keeper.style == style and keeper.target == target, "an object of the wrong class was kept")

	var scene := PackedScene.new()
	_expect(scene.pack(root) == OK, "the scene does not pack")
	keeper.style = null
	_expect(style.get_reference_count() == 2, "clearing an exported style left %d references" % style.get_reference_count())
	root.free()
	var copy := scene.instantiate()
	scene = null
	_expect(copy.get_child(0).style == style, "a saved style became %s" % copy.get_child(0).style)
	_expect(copy.get_child(0).target == copy.get_child(1), "a saved node became %s" % copy.get_child(0).target)
	copy.free()
	_expect(style.get_reference_count() == 1, "a loaded scene left %d references" % style.get_reference_count())
	_expect_errors([], "exported objects")


func give_icon(good: bool) -> Resource:
	return _wide_icon() if good else Gradient.new()


func _wide_icon() -> Texture2D:
	var icon := GradientTexture1D.new()
	icon.width = 7
	return icon


# An object of another class inside a value has to be refused on every way into Blood. If one gets
# through, `get_width` runs on a Gradient, which reads the wrong memory and can end the game.
func _check_wrong_objects_inside() -> void:
	var taker := LootTaker.new()
	var good := _wide_icon()
	var bad := Gradient.new()
	var freed := Node.new()
	freed.free()
	_expect(taker.take_object(good) == "7 wide", "an object as an argument")
	_expect(taker.take_map({"a": good}) == "7 wide", "an object in a map")
	_expect(taker.take_map({"a": null}) == "null", "null in a map")
	_expect(taker.take_nested_map({"a": {"a": good}}) == "7 wide", "an object in a map in a map")
	_expect(taker.take_struct([{"a": good}, 1]) == "7 wide", "an object in a struct")
	_expect(taker.take_badge(good) == "7 wide", "an object in a type of the author's")
	_expect(taker.read_entry({"a": good}) == "7 wide", "an object in an entry")
	_expect(taker.ask(self, true) == "7 wide", "an object from another script")
	_expect_errors([], "right objects inside values")

	for call: Array in [["take_map", {"a": bad}], ["take_map", {"b": good, "a": bad}],
			["take_nested_map", {"a": {"a": bad}}], ["take_struct", [{"a": bad}, 1]], ["take_badge", bad]]:
		var answer = taker.callv(call[0], [call[1]])
		_expect(answer == null, "%s took a Gradient: %s" % [call[0], answer])
		var said := _log.take()
		_expect(said.size() == 2 and said[0].contains("got") and said[0].contains("a Gradient")
				and said[1].contains("Cannot convert argument 1"), "%s said %s" % [call[0], said])
	var values := {"object": [good, bad, freed], "list": [[good], [bad], [good, bad], good, 7, {"a": good}, null], "map": [{"a": good}, {"a": bad}],
		"struct": [[{"a": good}, 1], [{"a": bad}, 1]]}
	for how: String in values:
		_expect(taker.read_as(values[how][0], how) == "7 wide", "a right %s is %s" % [how, taker.read_as(values[how][0], how)])
		for wrong in values[how].slice(1):
			var answer: String = taker.read_as(wrong, how)
			_expect(answer == "refused" or (how == "object" and answer == "null"), "a wrong %s is %s" % [how, answer])
	_expect(taker.read_entry({"a": bad}) == "refused", "a wrong object in an entry")
	_expect(taker.ask(self, false) == "refused", "a wrong object from another script")
	_expect_errors([], "reading wrong objects")

	taker.listen()
	taker.loot_found.emit(1, {"a": good})
	_expect(taker.take_heard() == "7 wide", "an object in a signal")
	_expect_errors([], "a signal with a right object")
	taker.loot_found.emit(1, {"a": bad})
	_expect(taker.take_heard() == "nothing", "a wrong object in a signal")
	var said := _log.take()
	_expect(said.size() == 2 and said[0].contains("expected Dictionary[String, Texture2D], got one with a Gradient")
			and said[1].contains("Cannot convert argument 2"), "a wrong object in a signal said %s" % [said])

	taker.icons = {"a": good}
	taker.set("icons", {"a": bad})
	_expect_errors(["expected Dictionary[String, Texture2D], got one with a Gradient"], "a wrong object in an exported map")
	_expect(taker.icons == {"a": good}, "a wrong object was kept in an exported map: %s" % [taker.icons])

	_expect(taker.read_unchecked(null) == "null", "null without a check")
	taker.read_unchecked(good)
	_expect_errors(["can only be checked with the engine"], "an object read without a check")


func _check_new_results() -> void:
	var keeper := Keeper.new()
	var untyped: Variant = keeper
	for method in ["make_style", "maybe_make_style", "make_style_as_object"]:
		var arguments: Array = [true] if method == "maybe_make_style" else []
		var called: RefCounted = keeper.callv(method, arguments)
		_expect(called is StyleBoxFlat and called.get_reference_count() == 1, "%s gave %s" % [method, called])
	var typed: RefCounted = keeper.make_style()
	_expect(typed.get_reference_count() == 1, "a typed call gave %d references" % typed.get_reference_count())
	typed = keeper.make_style_as_object()
	_expect(typed.get_reference_count() == 1, "a typed call gave %d references" % typed.get_reference_count())
	var dynamic: RefCounted = untyped.maybe_make_style(true)
	_expect(dynamic.get_reference_count() == 1, "an untyped call gave %d references" % dynamic.get_reference_count())
	_expect(keeper.maybe_make_style(false) == null, "no style became one")

	keeper.make_and_keep_style()
	var shared: RefCounted = keeper.share_style()
	_expect(shared.get_reference_count() == 2, "a shared style has %d references" % shared.get_reference_count())

	var before := Performance.get_monitor(Performance.OBJECT_COUNT)
	keeper.make_style()
	keeper.make_style_then_trap()
	_expect(Performance.get_monitor(Performance.OBJECT_COUNT) == before, "an unused or trapped result leaked")
	_expect_errors(["trap"], "a trap with a new style")
	keeper.free()
	_expect_errors([], "new results")


func _check_fields() -> void:
	var inventory := Inventory.new()
	var wrong: String = inventory.use_all()
	_expect(wrong == "", "fields that came back different: %s" % wrong)
	_expect_errors([], "using all fields")

	# None of these mistakes changes anything, and each says what was wrong.
	inventory.fill(3)
	_expect(inventory.row_at(2) == 2, "row_at gave %d" % inventory.row_at(2))
	_expect(inventory.row_at(3) == 0, "a row outside the list")
	_expect_errors(["index 3 is outside `Inventory.rows`, which has 3"], "reading outside a list")
	_expect(inventory.callv("row_at", [-1]) == null, "a row before the list")
	_expect_errors(["expected an int that is not below 0, got -1", "Cannot convert argument 1"], "a place below zero")
	_expect(inventory.last_place() == 9223372036854775807, "the largest number that Godot has")
	var count: int = inventory.bump()
	_expect(inventory.callv("count_too_far", []) == 0, "a number that Godot does not have")
	_expect_errors(["18446744073709551615 is too large for Godot, whose numbers end at 9223372036854775807"], "a result too large for Godot")
	_expect(inventory.bump() == count + 2 and inventory.row_at(2) == 2, "the object after a result too large for Godot: %d" % inventory.bump())
	_expect(inventory.key_of(7) == 7 and inventory.key_of(-2) == 0, "a key that does not fit")
	_expect_errors(["-2 does not fit, only whole numbers from 0 to 4294967295 do"], "a key that does not fit")
	inventory.change_row_at(3, 5)
	_expect_errors(["index 3 is outside `Inventory.rows`, which has 3"], "writing outside a list")
	_expect(inventory.get_rows() == PackedInt64Array([0, 1, 2]), "the rows are %s" % [inventory.get_rows()])
	_expect(inventory.get_small() == 255 and inventory.add_too_much() == 0 and inventory.get_small() == 255, "a sum that does not fit")
	_expect_errors(["adding to `Inventory.small` gives more than its type can hold"], "a sum that does not fit")

	inventory.trap_after_changes()
	_expect_errors(["keeps the values from before it"], "a trap after field changes")
	_expect(inventory.get_count() == 20, "a trap in edit left the count %d" % inventory.get_count())
	for call: String in ["read_in_edit", "set_in_edit", "read_large_in_edit"]:
		inventory.call(call)
		var messages := _log.take()
		_expect(messages.size() == 1 and messages[0].contains("`Inventory.") and messages[0].contains("`edit` closure is still running")
			and messages[0].contains("keeps the values from before it"), "%s said %s" % [call, messages])
		_expect(inventory.get_count() == 20, "%s left the count %d" % [call, inventory.get_count()])
	var both: Array = inventory.set_in_read()
	_expect(both == [2003, 2104], "changing fields inside read gave %s" % [both])
	_expect_errors([], "changing fields inside read")

	var other := Inventory.new()
	other.bump()
	inventory.connect_other(other)
	inventory.other_traps_in_edit()
	_expect_errors(["index 1000 is outside `Inventory.rows`, which has 0"], "a trap in another object's field")
	_expect(inventory.get_count() == 21 and other.bump() == 2, "a trap in another object's field left wrong values")
	inventory.read_in_edit_in_place()
	_expect_errors(["back to their defaults"], "a field used inside edit_in_place")
	_expect(inventory.bump() == 1 and inventory.get_rows().is_empty(), "the object does not start again after edit_in_place")

	var style := StyleBoxEmpty.new()
	inventory.take_style(style)
	inventory.take_styles(style)
	# One here, one in `style`, and two in the list.
	_expect(style.get_reference_count() == 4, "a kept style has %d references" % style.get_reference_count())
	var id: int = inventory.take_new_style()
	_expect(is_instance_id_valid(id) and style.get_reference_count() == 3, "a replaced style is still kept")
	inventory.free()
	_expect(not is_instance_id_valid(id) and style.get_reference_count() == 1, "a freed object kept its style")

	_expect(other.use_after_free() == 0 and not is_instance_valid(other), "use_after_free")
	_expect_errors(["`Inventory.count` used after it was freed"], "a field of a freed object")
	other = Inventory.new()
	other.set_after_free()
	_expect_errors(["`Inventory.count` used after it was freed"], "changing a field of a freed object")
	other = Inventory.new()
	_expect(other.use_none() == 0, "use_none")
	_expect_errors(["`Inventory.rows` used through `none()`"], "a field of no object")

	# Each thread adds 20000 to one number while the others do, and reads a list that changes.
	other.fill(3)
	var threads: Array[Thread] = []
	for i in 4:
		var thread := Thread.new()
		thread.start(func() -> void:
			for j in 20000:
				other.bump()
				if j % 10 == 0:
					other.change_row_at(i % 3, j)
					other.get_rows())
		threads.append(thread)
	for thread in threads:
		thread.wait_to_finish()
	_expect(other.get_count() == 80000, "four threads counted %d" % other.get_count())
	other.free()
	_expect_errors([], "fields used by four threads")


func _check_busy_objects() -> void:
	# A change made while another thread is editing waits for its turn, and neither is lost.
	var counter := SharedCounter.new()
	for method: String in ["add_ten_slowly", "add_ten_slowly_in_place"]:
		var before: int = counter.get_count()
		var thread := Thread.new()
		thread.start(counter.call.bind(method, 300))
		OS.delay_msec(100)
		# Reading does not wait for an edit that can be undone, and sees none of it.
		if method == "add_ten_slowly":
			_expect(counter.get_count() == before and thread.is_alive(), "reading waited for another thread's edit")
		counter.add_one()
		_expect(not thread.is_alive() or counter.get_count() == before + 11, "a change did not wait")
		thread.wait_to_finish()
		_expect(counter.get_count() == before + 11, "%s and a change made %d" % [method, counter.get_count() - before])
	_expect_errors([], "changing an object that another thread edits")

	# Two threads that wait for each other would never end. One gives up, and the other goes on.
	var other := SharedCounter.new()
	var both: Array[Thread] = [Thread.new(), Thread.new()]
	var first: int = counter.get_count()
	var started := Time.get_ticks_msec()
	both[0].start(counter.change_both.bind(other))
	both[1].start(other.change_both.bind(counter))
	for thread in both:
		thread.wait_to_finish()
	_expect(Time.get_ticks_msec() - started < 20000, "two threads waited for each other too long")
	var messages := _log.take()
	_expect(messages.size() in [1, 2] and messages[0].contains("`SharedCounter.count` was not free for 5 seconds"),
		"two threads that wait for each other said %s" % [messages])
	# The one that gave up lost its 100. If both did, neither has anything.
	_expect(counter.get_count() - first + other.get_count() in [0, 101], "they left %d and %d" % [counter.get_count() - first, other.get_count()])
	other.free()

	# Adding to a list copies nothing. Editing in a loop copies the list each time, and says so once.
	_log.take_warnings()
	_expect(counter.push_long_names(4000) == 4000, "names were lost")
	_expect(_log.take_warnings().is_empty(), "adding names made copies")
	counter.edit_often(500)
	counter.edit_often(500)
	var warnings := _log.take_warnings()
	_expect(warnings.size() == 1 and warnings[0].contains("copied the state of `SharedCounter`"),
		"copying a long list 1000 times said %s" % [warnings])
	counter.free()
	_expect_errors([], "long lists")


func _check_threads() -> void:
	var node := StressNode.new()
	var threads: Array[Thread] = []
	for i in 4:
		var thread := Thread.new()
		thread.start(func() -> void:
			for j in 20000:
				node.bump())
		threads.append(thread)
	for thread in threads:
		thread.wait_to_finish()
	var count: int = node.bump()
	_expect(count == 80001, "four threads counted %d" % (count - 1))
	_expect_errors([], "threads")

	# One thread's edits keep trapping while the others count and read.
	node.fill(5)
	threads.clear()
	Engine.print_error_messages = false
	for i in 4:
		var thread := Thread.new()
		thread.start(func() -> void:
			for j in 2000:
				if i == 0:
					node.trap_in_edit()
				elif i == 1:
					node.trap_in_read()
				else:
					node.bump())
		threads.append(thread)
	for thread in threads:
		thread.wait_to_finish()
	Engine.print_error_messages = true
	_log.take()
	count = node.bump()
	_expect(count == 84002, "traps in other threads left %d" % count)
	node.free()


func _check_plain_state() -> void:
	var plain := PlainCounter.new()
	_expect(plain.is_kept_plain(), "PlainCounter must use the plain inline cell path")
	_expect(plain.tag == 7 and plain.get_a() == 0 and plain.get_b() == 0 and plain.check_invariant(), "plain defaults")
	_expect(plain.bump() == 1 and plain.bump_in_place() == 2 and plain.add_one_field() == 3, "plain edits and field methods")
	_expect(plain.get_a() == 3 and plain.get_b() == -3 and plain.check_invariant(), "plain state after edits")
	plain.set_pair(10)
	_expect(plain.get_a() == 10 and plain.get_b() == -10 and plain.check_invariant(), "plain set_pair")
	plain.tag = 42
	_expect(plain.tag == 42, "plain exported property")
	_expect(plain.exercise_kept_plain_fields(17) == 44, "plain change_kept and take_kept on external plain struct")
	_expect(plain.get_a() == 11 and plain.get_b() == -11 and plain.check_invariant(), "plain usable after change_kept and take_kept")
	plain.set_pair(10)
	_expect_errors([], "plain basic operations")

	# Errors: trap in edit/read/field keeps old values; trap in edit_in_place resets to defaults.
	_expect(plain.trap_in_edit() == 0, "plain trap_in_edit returns zero")
	_expect_errors(["out of bounds"], "plain trap_in_edit")
	_expect(plain.get_a() == 10 and plain.get_b() == -10 and plain.tag == 42, "plain trap_in_edit keeps old values")

	_expect(plain.trap_in_read(3) == 0, "plain trap_in_read returns zero")
	_expect_errors(["out of bounds"], "plain trap_in_read")
	_expect(plain.get_a() == 10 and plain.get_b() == -10, "plain trap_in_read keeps old values")

	plain.overflow_small()
	_expect_errors(["adding to `PlainCounter.small`"], "plain overflow_small")
	_expect(plain.get_small() == 2147483640 and plain.get_a() == 10, "plain field trap keeps old values")

	_expect(plain.trap_in_edit_in_place() == 0, "plain trap_in_edit_in_place returns zero")
	_expect_errors(["back to their defaults: PlainCounter#%d" % plain.get_instance_id()], "plain trap_in_edit_in_place")
	_expect(plain.get_a() == 0 and plain.get_b() == 0 and plain.tag == 7 and plain.check_invariant(),
		"plain trap_in_edit_in_place restores defaults")
	_expect(plain.bump() == 1 and plain.get_b() == -1, "plain usable after trap_in_edit_in_place")

	# Calls on none() report errors and return defaults.
	_expect(plain.read_none() == 7, "plain read_none")
	_expect_errors(["`PlainCounter` used through `none()`"], "plain read_none")
	_expect(plain.edit_none() == 7, "plain edit_none")
	_expect_errors(["`PlainCounter` used through `none()`"], "plain edit_none")
	_expect(plain.field_none() == 0, "plain field_none")
	_expect_errors(["`PlainCounter.a` used through `none()`"], "plain field_none")

	# Trap directly inside `change_field` poisons guard and recovers while keeping values.
	plain.set_pair(5)
	_expect(plain.trap_in_change_field() == 0, "plain trap_in_change_field")
	_expect_errors(["bounds_check"], "plain trap_in_change_field")
	_expect(plain.get_a() == 5 and plain.get_b() == -5, "plain kept values after trap_in_change_field")
	_expect(plain.add_one_field() == 6 and plain.get_b() == -6, "plain field change usable after trap_in_change_field")

	# Borrow violations: re-entering read/edit/field inside an open edit or edit_in_place traps cleanly.
	plain.set_pair(5)
	for kind: String in ["read_in_edit", "edit_in_edit", "in_place_in_edit", "field_get_in_edit", "field_set_in_edit"]:
		_expect(plain.borrow_violation(kind) == 0, "plain borrow_violation " + kind)
		_expect_errors(["`edit` closure is still running further up"], "plain borrow_violation " + kind)
		_expect(plain.get_a() == 5 and plain.get_b() == -5, "plain kept values after borrow_violation " + kind)
	_expect(plain.borrow_violation("read_in_in_place") == 0, "plain borrow_violation read_in_in_place")
	_expect_errors(["`edit` closure is still running further up"], "plain borrow_violation read_in_in_place")
	_expect(plain.get_a() == 0 and plain.get_b() == 0, "plain restored defaults after borrow_violation in edit_in_place")

	# Concurrent threads: slow_edit lets read proceed with old value; slow_edit_in_place makes read wait.
	plain.set_pair(20)
	var t_edit := Thread.new()
	t_edit.start(plain.slow_edit.bind(300))
	OS.delay_msec(100)
	_expect(plain.get_a() == 20 and t_edit.is_alive(), "plain read did not wait for another thread's edit")
	plain.add_one_field()
	t_edit.wait_to_finish()
	_expect(plain.get_a() == 31 and plain.get_b() == -31 and plain.check_invariant(), "plain slow_edit + field change")

	var t_ip := Thread.new()
	t_ip.start(plain.slow_edit_in_place.bind(250))
	OS.delay_msec(80)
	var seen_after_ip: int = plain.get_a()
	t_ip.wait_to_finish()
	_expect(seen_after_ip == 41 and plain.get_b() == -41 and plain.check_invariant(), "plain read waited for edit_in_place")
	_expect_errors([], "plain slow edits")

	# Four threads racing with edit, edit_in_place, field methods, and reads.
	plain.set_pair(0)
	plain.tag = 0
	var threads: Array[Thread] = []
	for i in 4:
		var thread := Thread.new()
		thread.start(func() -> void:
			for j in 5000:
				var op := (i + j) % 4
				if op == 0:
					plain.bump()
				elif op == 1:
					plain.bump_in_place()
				elif op == 2:
					plain.add_tag_field()
				elif not plain.check_invariant():
					push_error("plain invariant broken"))
		threads.append(thread)
	for thread in threads:
		thread.wait_to_finish()
	_expect(plain.get_a() == 10000 and plain.get_b() == -10000 and plain.tag == 5000 and plain.check_invariant(),
		"plain 4-thread race left a=%d b=%d tag=%d" % [plain.get_a(), plain.get_b(), plain.tag])
	_expect_errors([], "plain 4-thread race")

	# Traps on other threads while counting.
	threads.clear()
	Engine.print_error_messages = false
	for i in 4:
		var thread := Thread.new()
		thread.start(func() -> void:
			for j in 1500:
				if i == 0:
					plain.trap_in_edit()
				elif i == 1:
					plain.trap_in_read(2)
				else:
					plain.bump())
		threads.append(thread)
	for thread in threads:
		thread.wait_to_finish()
	Engine.print_error_messages = true
	_log.take()
	_expect(plain.get_a() == 13000 and plain.get_b() == -13000 and plain.check_invariant(),
		"plain traps on other threads left a=%d b=%d" % [plain.get_a(), plain.get_b()])

	# Deadlock between two plain objects times out cleanly after 5 seconds.
	var other := PlainCounter.new()
	var both: Array[Thread] = [Thread.new(), Thread.new()]
	var first_a: int = plain.get_a()
	var started := Time.get_ticks_msec()
	both[0].start(plain.change_both.bind(other))
	both[1].start(other.change_both.bind(plain))
	for thread in both:
		thread.wait_to_finish()
	_expect(Time.get_ticks_msec() - started < 20000, "plain deadlock waited too long")
	var dl_messages := _log.take()
	_expect(dl_messages.size() in [1, 2] and dl_messages[0].contains("`PlainCounter.a` was not free for 5 seconds"),
		"plain deadlock said %s" % [dl_messages])
	_expect(plain.get_a() - first_a + other.get_a() in [0, 101], "plain deadlock left %d and %d" % [plain.get_a() - first_a, other.get_a()])
	other.free()

	# Leaks: creating, trapping, and freeing many plain objects leaves no leaked objects or cells.
	var live_before := Performance.get_monitor(Performance.OBJECT_COUNT)
	Engine.print_error_messages = false
	for i in 5000:
		var tmp := PlainCounter.new()
		if i % 3 == 0:
			tmp.trap_in_edit()
		elif i % 3 == 1:
			tmp.trap_in_edit_in_place()
		else:
			tmp.bump()
		tmp.free()
	Engine.print_error_messages = true
	_log.take()
	var live_after := Performance.get_monitor(Performance.OBJECT_COUNT)
	_expect(live_after - live_before < 10, "5000 plain objects left %d live" % (live_after - live_before))

	plain.free()
	_expect_errors([], "plain state checks")


func _expect_noted(board: Switchboard, wanted: Array[String]) -> void:
	var seen: Array = Array(board.take_seen())
	_expect(seen == wanted, "the board noted %s, not %s" % [seen, wanted])


func _check_switchboard() -> void:
	var board := Switchboard.new()
	add_child(board)
	_expect_errors([], "building a board with inherited methods")
	_expect(board.get_child_count() == 4, "the board has %d children" % board.get_child_count())

	board.get_node("Press").pressed.emit()
	board.get_node("Field").text_changed.emit("abc")
	board.get_node("Table").columns = 2
	var item: TreeItem = board.get_node("Table").create_item()
	item.set_text(1, "Ada")
	board.get_node("Table").button_clicked.emit(item, 1, 7, MOUSE_BUTTON_RIGHT)
	_expect_noted(board, ["pressed", "typed abc", "cell Ada 7 2"])

	var press: Button = board.get_node("Press")
	press.pressed.disconnect(board.pressed)
	board.connect_pressed_once()
	press.pressed.emit()
	press.pressed.emit()
	_expect_noted(board, ["pressed"])

	# The board calls the lamp, which calls the board and then emits a signal the board handles.
	_expect(board.toggle_lamp() == 1, "toggle_lamp did not return the lamp's count")
	_expect_noted(board, ["called 1", "signal true 1 0.5 lamp 2.0 Lamp"])
	var lamp: Lamp = board.get_child(3)
	_expect(lamp.toggle() == 2 and board.lamp_times(lamp) == 2, "the lamp has two states")
	_expect_noted(board, ["called 2", "signal false 2 0.5 lamp 2.0 Lamp"])
	_expect_errors([], "typed calls between Blood objects")

	# Inside `edit` the board's own state is out, but the lamp's is not.
	_expect(board.read_lamp_in_edit() == 2, "reading another object inside `edit` failed")
	_expect_errors([], "reading another object inside `edit`")
	board.toggle_lamp_in_edit()
	_expect_errors(["`edit` closure is still running"], "calling back into an object inside its `edit`")

	# A failed assert ends the method that made the call too, and leaves both objects usable.
	var after := Switchboard.new()
	add_child(after)
	after.fail_in_lamp()
	_expect_errors(["assert"], "a failing typed call")
	_expect(after.toggle_lamp() == 1, "the board did not survive a failing typed call")

	# Like a freed engine object, a freed Blood object is reported and the caller carries on.
	_expect(after.use_no_lamp() == 0, "a call through `none()` gave no default")
	_expect_errors(["`Lamp.times` used through `none()`"], "calling no object")
	_expect(after.free_lamp() == 0, "a call to a freed object gave no default")
	_expect_errors(["`Lamp.times` used after it was freed"], "calling a freed object")
	_expect(after.toggle_lamp() == 1, "a change to a freed object did not start from a blank state")
	_expect_errors(["`Lamp` used after it was freed", "emitted on a freed object"], "changing a freed object")
	_expect(after.lamp_times(after) == -1 and after.lamp_times(null) == -1, "`downcast` found a lamp that is none")
	_expect(after.lamp_times(self) == -1, "`downcast` found a lamp in a GDScript object")

	after.connect_unlisted()
	_expect_errors(["cannot connect it to `Button.pressed`: `Switchboard` has no method `never_listed`"], "connecting an unlisted handler")
	after.connect_freed()
	_expect_errors(["`Object.has_method` called on a freed object"], "connecting a handler of a freed object")
	_expect(after.connect_misspelled() == ERR_METHOD_NOT_FOUND, "a misspelled method was connected")
	_expect_errors(["cannot connect it to `Button.pressed`: `Switchboard` has no method `presed`"], "connecting a misspelled method")

	_expect(after.cook() == 8, "a counted Blood object lost its state")
	after.keep_recipe()
	_expect(after.kept_servings() == 4, "a counted Blood object in the state was freed")
	_expect_errors([], "a counted Blood object in the state")
	var references: Array = after.recipe_references()
	_expect(references == [1, 2, 1, 2, 1, 0], "references of a counted Blood object: %s" % [references])
	_expect(not after.cook_by_name(), "a counted object was made without an owner")
	_expect_errors(["`Recipe` extends RefCounted"], "making a counted object by name")
	_expect(after.sum(1, 2, 3, 4, 5, 6, 7, 8) == 36, "a method with eight arguments")

	# Godot would pass any object; Blood takes only the declared class.
	var button := Button.new()
	button.text = "here"
	_expect(after.text_of(button) == "here" and after.text_of(null) == "none", "an engine class as an argument")
	var untyped: Variant = after
	_expect_errors([], "an engine class as an argument")
	after.set("partner", button)
	_expect(after.partner == null, "a property took an object of the wrong class")
	_log.take()
	button.free()
	untyped.callv("text_of", [self])
	_expect(_log.take().size() == 1, "an argument of the wrong class was not refused")

	after.free()
	board.free()
	_expect_errors([], "freeing the boards")

	# A few objects stay in Godot's own caches; a leak would grow with every round.
	var live := Performance.get_monitor(Performance.OBJECT_COUNT)
	for i in 100:
		var used := Switchboard.new()
		add_child(used)
		used.toggle_lamp()
		used.cook()
		used.free()
	var left := Performance.get_monitor(Performance.OBJECT_COUNT) - live
	_expect(left < 10, "100 rounds left %d objects" % left)


# The source of this class is laid out to be misread, so what counts is that all of it arrived.
func _check_odd_layouts() -> void:
	var ledger := Ledger.new()
	add_child(ledger)
	_expect(ledger.add([1, 2], ["a"]) == 3, "add with names")
	_expect(ledger.add([1, 2], []) == 3 and ledger.total == 3, "add without names")
	ledger.wheel()
	ledger.book(5, Vector2.ONE)
	_expect(ledger.total == 20, "the signal and its two bound values made %s" % ledger.total)
	_expect(ledger.match(4) == 4, "a method named after a Blood keyword")
	_expect(ledger.quoted_length() > 0, "quoted_length")
	_expect(not ledger.has_method("in_a_block") and not ledger.has_method("in_raw_text"), "a method made of text")
	var field := LineEdit.new()
	add_child(field)
	ledger.listen(field)
	field.text_submitted.emit("four")
	_expect(ledger.total == 4, "a handler written with its full name")
	field.free()
	ledger.free()
	_expect_errors([], "odd layouts")


func _check_typed_callbacks() -> void:
	var board := StageBoard.new()
	var wall := WallLayer.new()
	var floor := FloorLayer.new()
	add_child(board)
	add_child(wall)
	add_child(floor)

	board.add_wall(wall)
	board.add_floor(floor)

	# Heterogeneous layers driven purely via stored typed `gdblood.Callback` hooks.
	var total: int = board.run_pass(5, PackedInt64Array([2, 3, 4]))
	_expect(total == 9 + 30, "typed callback pass summed to %d, expected 39" % total)
	_expect(wall.active_tick() == 5 and floor.active_tick() == 5, "Frozen snapshot reached both layers")
	_expect(wall.get_notes() == PackedStringArray(["bound:0:pass"]), "bound + 2-arg callback on wall: %s" % [wall.get_notes()])
	_expect(floor.get_notes() == PackedStringArray(["floor:1:pass"]), "2-arg callback on floor: %s" % [floor.get_notes()])
	_expect(board.measure_all(3) == PackedStringArray(["wall:15", "floor:15"]), "ask returned %s" % [board.measure_all(3)])
	_expect_errors([], "typed callbacks pass")

	# Deferred typed callback.
	board.prepare_later(PackedInt64Array([10, 20]))
	await get_tree().process_frame
	await get_tree().process_frame
	_expect(wall.take() == 30 and floor.take() == 20, "deferred typed callbacks ran")
	_expect_errors([], "deferred typed callbacks")

	# Nested `Frozen.read_with` inside `edit_in_place`, `edit`, and 3-deep nesting.
	_expect(wall.apply_active_in_place(1) == 15, "read_with in edit_in_place gave %d" % wall.get_score())
	_expect(wall.apply_active_edit(2) == 22, "read_with in edit gave %d" % wall.get_score())
	wall.set_secondary_snap(3, 4)
	# 22 + (5 * 10 + 3 + 8) = 83
	_expect(wall.apply_two_in_place() == 83, "3-deep read_with gave %d" % wall.get_score())
	_expect_errors([], "Frozen.read_with in edit and edit_in_place")

	# Trap recovery inside `Frozen.read_with` inside `edit` (keeps prior state) and `edit_in_place` (resets defaults).
	wall.trap_in_read_with(false)
	_expect_errors(["out of bounds"], "trap in read_with inside edit")
	_expect(wall.get_score() == 83, "edit kept score %d after trap in read_with" % wall.get_score())
	wall.trap_in_read_with(true)
	_expect_errors(["out of bounds"], "trap in read_with inside edit_in_place")
	_expect(wall.get_score() == 0, "edit_in_place reset score to defaults after trap in read_with")

	# Forged integers and wrong-type `Frozen` handles passed from GDScript are cleanly rejected.
	var untyped_wall: Variant = wall
	untyped_wall.callv("swap", [123456])
	_expect_errors(["expected a live `Frozen` of this type", "Cannot convert argument 1"], "forged int for Frozen")
	var other_handle: Variant = board.make_other_snap()
	untyped_wall.callv("swap", [other_handle])
	_expect_errors(["expected a live `Frozen` of this type", "Cannot convert argument 1"], "wrong Frozen type")

	# `Callback.none()` reports cleanly.
	board.call_unset()
	_expect_errors(["cannot call `Callback.none()`"], "calling Callback.none()")

	# Bind unguarded `ask0()` callbacks on `floor` before freeing it.
	board.bind_floor_asks(floor)
	_expect(board.ask_all_unguarded() == "opt=Some var=Some self=Some int=Some none=None",
		"live unguarded asks: %s" % board.ask_all_unguarded())
	_expect_errors([], "live unguarded asks")

	# Freed target: `is_alive()` is false, unguarded `ask0()` returns `.None` for every return type
	# with ZERO Godot errors, and void `call0()` reports a clear freed-target error.
	floor.free()
	_expect(board.measure_all(2) == PackedStringArray(["wall:-2", "freed"]), "freed target reported: %s" % [board.measure_all(2)])
	_expect(board.ask_all_unguarded() == "opt=None var=None self=None int=None none=None",
		"freed unguarded asks: %s" % board.ask_all_unguarded())
	_expect_errors([], "freed callback target ask0")
	board.call_void_floor()
	_expect_errors(["cannot call `noop`: the target object was freed"], "void callback on freed target")

	wall.free()
	board.free()
	_expect_errors([], "freeing typed callback test nodes")


func _check_signal_enums() -> void:
	var palette := Palette.new()
	add_child(palette)
	palette.listen()
	var observed: Array = []
	palette.chosen.connect(func(hand: Array): observed.append(hand))
	palette.chosen.connect(palette.on_unpacked_hand)

	# Blood -> Blood (both Signal struct and unpacked handler) and Blood -> GDScript wire format.
	palette.emit_samples()
	_expect(observed == [["Nothing"], ["Paint", 1], ["Pair", 7, "ok"], ["Move", 3, -4]],
			"payload enum signal wire values: %s" % [observed])
	var heard: Array = Array(palette.take_heard())
	_expect(heard == [
		"chosen:Nothing", "unpacked:Nothing",
		"chosen:Paint(Coral)", "unpacked:Paint(Coral)",
		"chosen:Pair(7,ok)", "unpacked:Pair(7,ok)",
		"chosen:Move(3,-4)", "unpacked:Move(3,-4)",
		"batch:Many([Nothing;Paint(Sage);Move(1,2)],done)",
	], "payload enum signals heard in Blood: %s" % [heard])
	_expect_errors([], "Blood-emitted payload enum signals")

	# Direct method round-trip (uses give_to_godot and read_argument), including Vec<Palette.Hand>.
	_expect(palette.echo_hand(["Move", 8, 9]) == ["Move", 8, 9], "echo_hand struct variant")
	_expect(palette.echo_hand([&"Paint", 2]) == ["Paint", 2], "echo_hand with StringName tag")
	var batch: Array = palette.echo_hands([["Nothing"], ["Pair", -2, "two"], ["Move", 4, 5]])
	_expect(batch == [["Nothing"], ["Pair", -2, "two"], ["Move", 4, 5]], "echo_hands list: %s" % [batch])
	_expect_errors([], "payload enum method round-trip")

	# GDScript -> Blood signal delivery (including StringName tag).
	palette.chosen.disconnect(palette.on_unpacked_hand)
	palette.chosen.emit([&"Move", 10, 20])
	palette.batch_sent.emit(["One", ["Paint", 0]])
	_expect(Array(palette.take_heard()) == ["chosen:Move(10,20)", "batch:One(Paint(Navy))"], "GDScript-emitted payload enum signals")
	_expect_errors([], "GDScript-emitted payload enum signals")

	# Handler.with(payload_enum) bound to a Button.pressed signal.
	var button := Button.new()
	add_child(button)
	palette.connect_button_with_hand(button, ["Move", -1, 6])
	button.pressed.emit()
	_expect(Array(palette.take_heard()) == ["bound:Move(-1,6)"], "Handler.with payload enum")
	_expect_errors([], "Handler.with payload enum")
	button.free()

	# Engine object inside a payload enum signal: right class passes, wrong class is refused.
	var good := _wide_icon()
	var bad := Gradient.new()
	palette.emit_tip(good)
	palette.tip_picked.emit(["Dry"])
	_expect(Array(palette.take_heard()) == ["tip:Stamped(7)", "tip:Dry"], "object payload enum signal")
	_expect_errors([], "valid object payload enum signal")
	palette.tip_picked.emit(["Stamped", bad])
	_expect(Array(palette.take_heard()).is_empty(), "wrong object in payload enum signal must not run handler")
	var obj_err := _log.take()
	_expect(obj_err.size() == 2 and obj_err[0].contains("expected a Texture2D in the Array, got a Gradient")
			and obj_err[1].contains("Cannot convert argument 1"), "wrong object in payload enum signal said %s" % [obj_err])

	# Malformed payload enums emitted from GDScript are refused with clear diagnostics.
	palette.chosen.emit(["Bogus"])
	_expect(Array(palette.take_heard()).is_empty(), "unknown variant must not run handler")
	_expect_errors(["[0]: `Hand` has no variant `Bogus`", "Cannot convert argument 1"], "unknown variant in signal")

	palette.chosen.emit(["Move", 1])
	_expect(Array(palette.take_heard()).is_empty(), "wrong arity must not run handler")
	_expect_errors(["`Hand.Move` holds 2 values, and the Array has 2 items", "Cannot convert argument 1"], "wrong arity in signal")

	palette.chosen.emit(["Move", 1, "bad"])
	_expect(Array(palette.take_heard()).is_empty(), "wrong field type must not run handler")
	_expect_errors(["[2]: expected int, got String \"bad\"", "Cannot convert argument 1"], "wrong field type in signal")

	palette.free()
	_expect_errors([], "signal enums")


func _check_fast_signals_and_buffers() -> void:
	var fc := FastChecks.new()
	add_child(fc)
	fc.listen()

	var gd_heard: Array = []
	fc.ping.connect(func(): gd_heard.append("ping"))
	fc.scored.connect(func(team: int, points: float): gd_heard.append("scored:%d:%.1f" % [team, points]))
	fc.unit_moved.connect(func(unit: Node2D, pos: Vector2, cell: Vector2i, alive: bool):
		gd_heard.append("moved:%s:%.2f,%.2f:%d,%d:%s" % [unit == fc, pos.x, pos.y, cell.x, cell.y, alive]))
	fc.wide_numbers.connect(func(a: int, b: int, c: float, d: int):
		gd_heard.append("wide:%d:%d:%.1f:%d" % [a, b, c, d]))
	fc.note_sent.connect(func(text: String, at: Vector3, tint: Color):
		gd_heard.append("note:%s:%.0f,%.0f,%.0f:%.1f" % [text, at.x, at.y, at.z, tint.r]))
	fc.five_ints.connect(func(a: int, b: int, c: int, d: int, e: int):
		gd_heard.append("five:%d" % (a + b + c + d + e)))
	var gd_nested: Array = []
	fc.nested_arrays.connect(func(pairs: Array, ops: Array, grid: Array):
		gd_nested.append([pairs, ops, grid]))

	fc.emit_all(fc)
	_expect(gd_heard == [
		"ping",
		"scored:2:12.5",
		"moved:true:3.50,-4.25:-2,9:true",
		"wide:-11:22:0.5:9001",
		"note:hello:1,2,3:0.5",
		"five:15",
	], "fast signals received by GDScript: %s" % [gd_heard])
	_expect(gd_nested == [[
		[[1, "a"], [2, "b"]],
		[["Idle"], ["Jump", 7, "up"]],
		[[true, false], [false, true]],
	]], "nested array signal received by GDScript: %s" % [gd_nested])
	var blood_heard: Array = Array(fc.drain_heard())
	_expect(blood_heard == [
		"ping",
		"scored:2:12.5",
		"moved:false:3.5,-4.25:-2,9:true",
		"wide:-11:22:0.5:9001",
		"note:hello:1.0,2.0,3.0:0.5",
		"five:15",
		"nested:1:a,2:b|Idle,Jump(7,up)|10;01",
	], "fast signals received by Blood: %s" % [blood_heard])
	_expect_errors([], "fast signals delivery")

	# High-frequency burst: 1,000 emits trigger 0 extra StringName lookups.
	var burst := [0]
	var on_burst := func(_t: int, _p: float): burst[0] += 1
	fc.scored.connect(on_burst)
	var extra_lookups: int = fc.emit_burst(1000)
	fc.scored.disconnect(on_burst)
	_expect(extra_lookups == 0 and burst[0] == 1001, "fast signal burst lookups=%d count=%d" % [extra_lookups, burst[0]])
	fc.drain_heard()
	_expect_errors([], "fast signal burst")

	# Fast-path u64 > i64.MAX traps cleanly, and freed Node2D arg reports and arrives as null.
	fc.emit_u64_overflow()
	_expect_errors(["too large for Godot"], "fast signal u64 overflow")

	var doomed := Node2D.new()
	var dead_id: int = doomed.get_instance_id()
	doomed.free()
	var freed_arrived_null: Array = []
	var on_freed := func(unit: Node2D, _p: Vector2, _c: Vector2i, _a: bool): freed_arrived_null.append(unit == null)
	fc.unit_moved.connect(on_freed)
	fc.emit_with_freed_arg(dead_id)
	fc.unit_moved.disconnect(on_freed)
	fc.drain_heard()
	_expect(freed_arrived_null == [true], "freed Node2D arg arrived as null: %s" % [freed_arrived_null])
	_expect_errors(["carries a freed object"], "fast signal freed object arg")

	# Float image helpers (GAPS #7a) and MultiMesh.set_buffer scratch reuse + CoW isolation (GAPS #23).
	_expect(fc.check_float_images(), "floats_as_bytes / Image.create_from_floats / Image.set_data_floats")
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.instance_count = 16
	_expect(fc.check_multimesh_buffer(mm), "MultiMesh.set_buffer repeated uploads and CoW isolation")
	_expect_errors([], "float images and MultiMesh buffer")

	# Zero-copy FloatBuffer: 3D/2D MultiMesh, CoW isolation, chunks, Image upload, and trap leak cleanup.
	var mm3d := MultiMesh.new()
	mm3d.transform_format = MultiMesh.TRANSFORM_3D
	mm3d.instance_count = 4
	var mm2d := MultiMesh.new()
	mm2d.transform_format = MultiMesh.TRANSFORM_2D
	mm2d.instance_count = 2
	var fb_err: String = fc.check_float_buffer(mm3d, mm2d)
	_expect(fb_err == "", "FloatBuffer MultiMesh3D/2D, CoW, chunks, and Image: %s" % fb_err)
	_expect_errors([], "FloatBuffer normal path")
	var before_live: int = fc.live_float_buffers()
	fc.trap_with_float_buffer()
	_expect_errors(["out of bounds for len 16"], "FloatBuffer out-of-bounds trap")
	_expect(fc.live_float_buffers() == before_live, "FloatBuffer freed automatically on trap (live=%d)" % fc.live_float_buffers())

	# Direct plain-state virtual fast path: State._process, State._physics_process, trap recovery, changed(), non-plain fallback.
	var pt := PlainTicker.new()
	add_child(pt)
	await _frames(3)
	var ticks_before: int = pt.process_ticks
	_expect(ticks_before >= 3 and pt.delta_sum >= 0.0, "PlainTicker State._process ticked: %d" % ticks_before)
	_expect(pt.physics_ticks >= 1, "PlainTicker State._physics_process ticked: %d" % pt.physics_ticks)
	_expect_errors([], "PlainTicker normal ticks")
	# Trap inside State._process preserves pre-tick state and does not poison subsequent ticks.
	pt.should_trap = true
	var saved_ticks: int = pt.process_ticks
	await _frames(1)
	pt.should_trap = false
	var trap_errs := _log.take()
	_expect(trap_errs.size() >= 1 and trap_errs[0].contains("PlainTicker"), "PlainTicker trap reported: %s" % [trap_errs])
	_expect(pt.process_ticks == saved_ticks, "PlainTicker trap kept pre-tick state (%d == %d)" % [pt.process_ticks, saved_ticks])
	await _frames(2)
	_expect(pt.process_ticks >= saved_ticks + 2, "PlainTicker kept ticking after trap: %d" % pt.process_ticks)
	_expect_errors([], "PlainTicker recovery")
	pt.free()

	var pst := PlainShownTicker.new()
	add_child(pst)
	await _frames(2)
	_expect(String(pst.name) == "shown_0" and pst.ticks == 0, "PlainShownTicker initial shown name=%s" % pst.name)
	pst.name = "untouched"
	await _frames(2)
	_expect(String(pst.name) == "untouched" and pst.ticks == 0, "PlainShownTicker silent when unchanged: %s" % pst.name)
	pst.active = true
	await _frames(3)
	_expect(pst.ticks >= 2 and String(pst.name) == "shown_%d" % pst.ticks, "PlainShownTicker queued changed() on mutation: ticks=%d name=%s" % [pst.ticks, pst.name])
	_expect_errors([], "PlainShownTicker")
	pst.free()

	var rt := RichTicker.new()
	add_child(rt)
	await _frames(4)
	_expect(rt.ticks == 3 and Array(rt.tags) == ["t1", "t2", "t3"], "RichTicker non-plain State._process fallback")
	_expect_errors([], "RichTicker")
	rt.free()

	fc.free()
	_expect_errors([], "fast signals and buffers cleanup")


func _check_v02_ergonomics() -> void:
	# 1. Fluent TweenBuilder (`me.tween()`): chaining, parallel, chain, interval, typed Handler + Callback, method, zero leaks.
	var probe := TweenProbe.new()
	var target := Node2D.new()
	add_child(probe)
	add_child(target)

	probe.run_fluent_chain(target)
	_expect(target.position.is_equal_approx(Vector2(100.0, 0.0)), "fluent tween position=%s" % target.position)
	_expect(target.scale.is_equal_approx(Vector2(2.0, 2.0)), "fluent tween scale=%s" % target.scale)
	_expect(absf(probe.get_method_last() - 10.0) < 0.01, "fluent tween method_last=%s" % probe.get_method_last())
	_expect(Array(probe.take_events()) == ["step_one", "with:42", "bound", "finished"], "fluent tween events")
	_expect_errors([], "fluent tween chain")

	_expect(probe.run_modifiers_and_keep(target), "modifiers + keep tween was valid")
	_expect(target.position.is_equal_approx(Vector2(14.0, 7.0)), "from + as_relative position=%s" % target.position)
	_expect_errors([], "tween modifiers and keep")

	_expect(probe.check_out_of_tree_and_misuse(), "null builder safely no-ops")
	_expect_errors(["`TweenBuilder.from` must follow `.property(...)`"], "TweenBuilder.from without property")

	# Leak check for 100 fluent tween chains.
	probe.leak_burst(target, 5)
	await get_tree().process_frame
	var live_before := Performance.get_monitor(Performance.OBJECT_COUNT)
	probe.leak_burst(target, 100)
	await get_tree().process_frame
	var live_after := Performance.get_monitor(Performance.OBJECT_COUNT)
	_expect(live_after - live_before < 10, "100 fluent tweens left %d objects" % [live_after - live_before])
	_expect_errors([], "fluent tween leak check")

	target.free()
	probe.free()
	_expect_errors([], "freeing tween probe")

	# 2. `gdblood.Keep<T>` in State: exact refcounts, zero leaks, shader Variant pass, export, and non-RefCounted guard.
	var cabinet := ResourceCabinet.new()
	add_child(cabinet)
	var tex_id: int = cabinet.stock()
	_expect(tex_id != 0, "Keep.take stored ImageTexture")
	_expect(cabinet.tex_refcount() == 1, "kept tex refcount=%d (expected 1)" % cabinet.tex_refcount())
	# `style` is kept in both `style` and `shelf[0]` -> 2 references held by the cell, both released on `clear_all()`.
	_expect(cabinet.style_refcount() == 2, "kept style refcount=%d (expected 2)" % cabinet.style_refcount())
	_expect(cabinet.has_font(), "Keep.from_option captured theme font")
	_expect(cabinet.retain_and_release_tex() == 2, "Keep.retain bumped refcount to 2")
	_expect(cabinet.tex_refcount() == 1, "Keep.retain release restored refcount to 1")
	_expect(cabinet.bind_tex_to_shader(), "Keep.to_variant passed texture to ShaderMaterial")
	_expect(cabinet.tex_refcount() == 1, "ShaderMaterial temp freed, refcount back to 1")
	_expect_errors([], "Keep resource refcounts")

	# Exported `Keep<Texture2D>` accepts a Texture2D from Godot and holds it alive.
	var exported_icon := _wide_icon()
	cabinet.exported_tex = exported_icon
	_expect(cabinet.exported_tex == exported_icon, "exported Keep<Texture2D> round-trips")
	_expect_errors([], "exported Keep<Texture2D>")

	# Clearing drops the last reference so Godot frees the ImageTexture.
	cabinet.clear_all()
	_expect(not is_instance_id_valid(tex_id), "cleared Keep<ImageTexture> was freed")
	_expect_errors([], "clearing Keep fields")

	# Keep.from on a Node reports a clear error and returns Keep.none().
	_expect(cabinet.try_keep_node(), "Keep.from(Node) returned Keep.none()")
	_expect_errors(["`gdblood.Keep` is for `RefCounted` resources"], "Keep.from(Node) refusal")

	# 100-round Keep churn leaves zero leaks.
	cabinet.cycle_keeps(5)
	var keep_before := Performance.get_monitor(Performance.OBJECT_COUNT)
	cabinet.cycle_keeps(100)
	var keep_after := Performance.get_monitor(Performance.OBJECT_COUNT)
	_expect(keep_after - keep_before < 10, "100 Keep cycles left %d objects" % [keep_after - keep_before])
	_expect_errors([], "Keep leak check")

	# 3. `std.Show` for generated Godot enums + `me.tr` / `me.tr_n` forwarded on Blood handles.
	var prev_locale := TranslationServer.get_locale()
	var tr_cat := Translation.new()
	tr_cat.locale = "en"
	tr_cat.add_message("GREETING", "Hello from Blood")
	tr_cat.add_message("OPEN", "Open Menu", "menu")
	tr_cat.add_plural_message("ITEM", PackedStringArray(["1 item", "many items"]))
	TranslationServer.add_translation(tr_cat)
	TranslationServer.set_locale("en")
	var formatted: String = cabinet.format_enums_and_tr()
	TranslationServer.remove_translation(tr_cat)
	TranslationServer.set_locale(prev_locale)
	_expect(
		formatted == "Error.OK|Error.ERR_FILE_NOT_FOUND|Error.Other(999)|Hello from Blood|Open Menu|1 item|many items",
		"enum Show + me.tr gave: %s" % formatted,
	)
	_expect_errors([], "enum Show and me.tr")

	cabinet.free()
	_expect_errors([], "freeing resource cabinet")
