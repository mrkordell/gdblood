# Makes, changes, frees and makes again more objects than Blood has boxes, which are 65,535.
# godot --headless --path . --script many_objects_test.gd [-- <objects>]
extends SceneTree

const THREADS := 8
const ROUNDS := 6


class ErrorLog extends Logger:
	var _lock := Mutex.new()
	var _errors: PackedStringArray = []

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, _error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		_lock.lock()
		_errors.append(rationale if rationale else code)
		_lock.unlock()

	func take() -> PackedStringArray:
		_lock.lock()
		var taken := _errors
		_errors = []
		_lock.unlock()
		return taken


var _log := ErrorLog.new()
var _failures := 0


func _initialize() -> void:
	OS.add_logger(_log)
	var arguments := OS.get_cmdline_user_args()
	var count := int(arguments[0]) if arguments else 100000
	# First, so that the memory of the others does not hide what an object takes.
	_check_memory(count)
	_check_one_class(count)
	_check_freed_objects(1000)
	_check_several_classes(count / 5)
	OS.remove_logger(_log)
	if _failures == 0:
		print("GDBLOOD_MANY_PASS: %d objects of one class, and %d of four" % [count, count / 5 * 4])
	quit(1 if _failures else 0)


func _expect(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		print("GDBLOOD_MANY_FAIL: " + message)


func _expect_errors(fragments: Array[String], during: String) -> void:
	var errors := _log.take()
	var matches := errors.size() == fragments.size()
	for i in mini(errors.size(), fragments.size()):
		matches = matches and errors[i].contains(fragments[i])
	_expect(matches, "%s: expected errors %s, got %s" % [during, fragments, errors.slice(0, 5)])


func _make(count: int) -> Array[Mote]:
	var motes: Array[Mote] = []
	motes.resize(count)
	for i in count:
		motes[i] = Mote.new()
	return motes


# Object `i` has the value `i * factor`, and nobody else's.
func _check_values(motes: Array[Mote], factor: int, during: String) -> void:
	var wrong := 0
	for i in motes.size():
		if not motes[i] or motes[i].get_count() != i * factor:
			wrong += 1
	_expect(wrong == 0, "%s: %d of %d objects have the wrong value" % [during, wrong, motes.size()])


func _on_threads(body: Callable) -> void:
	var threads: Array[Thread] = []
	for t in THREADS:
		var thread := Thread.new()
		thread.start(body.bind(t))
		threads.append(thread)
	for thread in threads:
		thread.wait_to_finish()


func _check_one_class(count: int) -> void:
	var motes := _make(count)
	for i in count:
		motes[i].add(i)
	_check_values(motes, 1, "after a change of each")

	# Two of three make room, which others take.
	for i in count:
		if i % 3:
			motes[i] = null
	for i in count:
		if i % 3:
			motes[i] = Mote.new()
			_expect(motes[i].get_count() == 0, "a new object starts from its defaults")
			motes[i].add(i)
	_check_values(motes, 1, "after two of three were made again")
	_expect_errors([], "making and freeing")

	# A trap costs only the object it happened in, and the ones beside it go on.
	var middle := count / 2
	motes[middle].trap_after_change(false)
	_check_values(motes, 1, "after a trap in `edit`")
	motes[middle].trap_after_change(true)
	_expect(motes[middle].get_count() == 0, "a trap in `edit_in_place` brings the defaults")
	motes[middle].add(middle)
	_check_values(motes, 1, "after a trap in `edit_in_place`")
	_expect_errors(["keeps the values from before it", "back to their defaults"], "traps")

	for i in range(0, mini(count - 1, 2000), 2):
		_expect(motes[i].tangle(motes[i + 1]), "calls that come back, objects %d and %d" % [i, i + 1])
		motes[i].add(-3)
		motes[i + 1].add(-3)
	_check_values(motes, 1, "after calls that come back")
	_expect_errors([], "calls that come back")

	# Threads with their own objects, which are neighbours, and with one for all.
	var shared := Mote.new()
	_on_threads(func(t: int) -> void:
		for i in range(t, count, THREADS):
			motes[i].add(i)
			if i % 10 == 0:
				shared.add(1))
	_check_values(motes, 2, "after changes from %d threads" % THREADS)
	var wanted := ceili(count / 10.0)
	_expect(shared.get_count() == wanted, "one object changed by all threads: %d, not %d" % [shared.get_count(), wanted])
	_on_threads(func(t: int) -> void:
		for i in range(t, count, THREADS):
			motes[i] = null
			motes[i] = Mote.new()
			motes[i].add(i * 3))
	_check_values(motes, 3, "after %d threads freed and made them" % THREADS)
	_expect_errors([], "threads")


# A field may still name an object that was freed, and whose place another one has by now.
func _check_freed_objects(count: int) -> void:
	var nodes: Array[SwarmNode] = []
	for i in count:
		nodes.append(SwarmNode.new())
	var follower := SwarmNode.new()
	follower.follow(nodes[1])
	follower.add_to_followed()
	_expect(follower.read_followed() == 5, "a followed object is found")
	for node in nodes:
		node.free()
	_expect_errors([], "following an object")
	for i in count:
		nodes[i] = SwarmNode.new()
	_expect(follower.read_followed() == 0, "a freed object has the defaults")
	follower.add_to_followed()
	_expect_errors(["`SwarmNode` used after it was freed", "`SwarmNode.count` used after it was freed"], "using a freed object")
	for node in nodes:
		_expect(node.get_count() == 0, "the object in the place of a freed one was changed")
		node.free()
	follower.free()


func _check_several_classes(count: int) -> void:
	var styles: Array[StyleBoxFlat] = []
	for i in 10:
		styles.append(StyleBoxFlat.new())
	var unused := styles[0].get_reference_count()
	var motes: Array[Mote] = []
	var embers: Array[Ember] = []
	var sparks: Array[Spark] = []
	var nodes: Array[SwarmNode] = []
	for round in 2:
		for i in count:
			motes.append(Mote.new())
			embers.append(Ember.new())
			sparks.append(Spark.new())
			nodes.append(SwarmNode.new())
			motes[i].add(i)
			embers[i].fill(i, styles[i % 10])
			sparks[i].heat = i
			nodes[i].speed = i
		_check_values(motes, 1, "beside other classes")
		var wrong := 0
		for i in count:
			wrong += int(embers[i].describe() != "%d ember number %d, with a text too long for the struct false" % [i, i])
			wrong += int(sparks[i].heat != i)
			wrong += int(nodes[i].speed != i)
		_expect(wrong == 0, "%d wrong values in the other classes" % wrong)
		_expect(styles[0].get_reference_count() == unused + ceili(count / 10.0), "references to a style: %d" % styles[0].get_reference_count())
		motes.clear()
		embers.clear()
		sparks.clear()
		for node in nodes:
			node.free()
		nodes.clear()
		_expect(styles[0].get_reference_count() == unused, "references after the objects are gone: %d" % styles[0].get_reference_count())
	_expect_errors([], "several classes")


# The first rounds fill what the engine and the allocator keep. After that, nothing is added.
func _check_memory(count: int) -> void:
	var used: Array[int] = []
	var before := _resident_kib()
	for round in ROUNDS:
		var motes := _make(count)
		if round == 0:
			print("%d objects take %d bytes each, with Godot's part" % [count, (_resident_kib() - before) * 1024 / count])
		motes.clear()
		used.append(_resident_kib())
	print("resident after each round: ", used, " KiB")
	_expect(used[-1] - used[1] < count / 50, "memory grows with every round")


# The only part of this test that needs Linux.
func _resident_kib() -> int:
	var status := FileAccess.open("/proc/self/status", FileAccess.READ)
	var line := status.get_line()
	while not line.begins_with("VmRSS:"):
		line = status.get_line()
	return line.to_int()
