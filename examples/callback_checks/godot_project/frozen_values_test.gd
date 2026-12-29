# What a history of large `Frozen` values takes, and that an error while one is read does not keep it forever.
# godot --headless --path . --script frozen_values_test.gd
extends SceneTree

const WORDS := 1000000  # Of four bytes each.
const ROUNDS := 30

class ErrorLog extends Logger:
	var errors: PackedStringArray = []

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, _error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		errors.append(rationale if rationale else code)


var _failures := 0


func _initialize() -> void:
	await _check_limit()
	# The errors are meant to be.
	Engine.print_error_messages = false
	await _check_history()
	await _check_errors("read", func(chronicle: Chronicle) -> void: chronicle.misread(3))
	await _check_errors("read of an aligned value", func(chronicle: Chronicle) -> void: chronicle.misread_plate(WORDS))
	await _check_errors("a job", func(chronicle: Chronicle) -> void:
		var heard: int = chronicle.heard + 2
		chronicle.misread_in_jobs(2)
		while chronicle.heard < heard:
			await process_frame)
	# Last, because what it frees changes how much memory the C library keeps, which the others measure.
	await _check_lent_by_others()
	if _failures == 0:
		print("GDBLOOD_FROZEN_PASS")
	quit(1 if _failures else 0)


func _expect(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		print("GDBLOOD_FROZEN_FAIL: " + message)


# The log speaks up long before there is no room, and then the call ends and changes nothing.
func _check_limit() -> void:
	var log := ErrorLog.new()
	OS.add_logger(log)
	var chronicle := Chronicle.new()
	chronicle.fill(9000)
	await _frames()
	_expect(log.errors.is_empty(), "9,000 values are no reason to warn: %s" % log.errors)
	chronicle.fill(9001)
	_expect(log.errors.size() == 1 and log.errors[0].contains("10,000 different `Frozen` values"), "a warning: %s" % log.errors)
	log.errors.clear()
	await _frames()
	chronicle.fill(66000)
	_expect(log.errors.size() == 1 and log.errors[0].contains("there is no room for another `Frozen`"), "no room: %s" % log.errors)
	_expect(chronicle.chapters() == 9001, "the chapters from before are there: %d" % chronicle.chapters())
	await _frames()
	log.errors.clear()
	chronicle.fill(20000)
	_expect(log.errors.is_empty() and chronicle.chapters() == 20000, "there is room again: %s" % log.errors)
	OS.remove_logger(log)


# A job reads values of two objects while one makes others, both let go of theirs, or the other is freed.
func _check_lent_by_others() -> void:
	var before := 0
	for i in ROUNDS + 6:
		if i == 6:
			before = _resident_mib()
		var chronicle := Chronicle.new()
		var binder := Binder.new()
		chronicle.write(WORDS)
		binder.bind(WORDS, 3)
		var sum := 13
		if i % 6 == 4:
			# It goes wrong with all of them lent. The next job gets the same values.
			Engine.print_error_messages = false
			chronicle.leaf_with(binder, 0)
			await _until_heard(chronicle, -100)
			Engine.print_error_messages = true
			sum -= 100
		chronicle.leaf_with(binder, 50)
		await process_frame
		match i % 6:
			0:
				binder.bind(WORDS, 4)
				chronicle.write(WORDS)
				chronicle.forget()
			1:
				binder = null
			2:
				binder = null
				chronicle.write(WORDS)
				chronicle.forget()
			3:
				# Nobody hears of the job, which stops, and lets go of both.
				chronicle = null
			5:
				# Another job has the same value, and one more the next, while the other object replaces it twice.
				chronicle.leaf_with(binder, 80)
				binder.bind(WORDS, 4)
				chronicle.leaf_with(binder, 20)
				await process_frame
				binder.bind(WORDS, 5)
				sum += 13 + 15
		if chronicle:
			await _until_heard(chronicle, sum)
	await _frames()
	var more := _resident_mib() - before
	_expect(more < ROUNDS * 2, "%d jobs with values of two objects keep %d MiB" % [ROUNDS, more])


func _until_heard(chronicle: Chronicle, sum: int) -> void:
	var give_up := Time.get_ticks_msec() + 20000
	while chronicle.heard != sum and Time.get_ticks_msec() < give_up:
		await process_frame
	_expect(chronicle.heard == sum, "jobs that were lent values of two objects say %d, not %d" % [chronicle.heard, sum])


func _check_history() -> void:
	var before := _resident_mib()
	var chronicle := Chronicle.new()
	for i in ROUNDS:
		chronicle.write(WORDS)
		await process_frame
	_expect(chronicle.number() == ROUNDS, "the last chapter is %d" % chronicle.number())
	var full := _resident_mib()
	_expect(full - before > ROUNDS * 3, "%d chapters take only %d MiB" % [ROUNDS, full - before])
	_expect(chronicle.forget() == (ROUNDS - 1) * WORDS, "not all words could be read from the chapters that were taken")
	await _frames()
	_expect(_resident_mib() - before < ROUNDS, "a history that was given up keeps %d MiB" % (_resident_mib() - before))
	_expect(chronicle.number() == ROUNDS, "the last chapter is still there")


func _check_errors(where: String, misread: Callable) -> void:
	var chronicle := Chronicle.new()
	var before := 0
	for i in ROUNDS + 5:
		# The first errors load what finds their lines.
		if i == 5:
			before = _resident_mib()
		chronicle.write(WORDS)
		chronicle.forget()
		await misread.call(chronicle)
		await _frames()
	var more := _resident_mib() - before
	_expect(more < ROUNDS * 2, "%d errors in %s keep %d MiB" % [ROUNDS, where, more])


func _frames() -> void:
	await process_frame
	await process_frame


# Needs Linux.
func _resident_mib() -> int:
	var status := FileAccess.open("/proc/self/status", FileAccess.READ)
	var line := status.get_line()
	while not line.begins_with("VmRSS:"):
		line = status.get_line()
	return line.to_int() / 1024
