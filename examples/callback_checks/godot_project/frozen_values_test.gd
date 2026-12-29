# What a history of large `Frozen` values takes, and that an error while one is read does not keep it forever.
# godot --headless --path . --script frozen_values_test.gd
extends SceneTree

const WORDS := 1000000  # Of four bytes each.
const ROUNDS := 30

var _failures := 0


func _initialize() -> void:
	# The errors are meant to be.
	Engine.print_error_messages = false
	await _check_history()
	await _check_errors("read", func(chronicle: Chronicle) -> void: chronicle.misread(3))
	await _check_errors("a job", func(chronicle: Chronicle) -> void:
		var heard: int = chronicle.heard + 2
		chronicle.misread_in_jobs(2)
		while chronicle.heard < heard:
			await process_frame)
	if _failures == 0:
		print("GDBLOOD_FROZEN_PASS")
	quit(1 if _failures else 0)


func _expect(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		print("GDBLOOD_FROZEN_FAIL: " + message)


func _check_history() -> void:
	var before := _resident_mib()
	var chronicle := Chronicle.new()
	for i in ROUNDS:
		chronicle.write(WORDS)
		await process_frame
	_expect(chronicle.number() == ROUNDS, "the last chapter is %d" % chronicle.number())
	var full := _resident_mib()
	_expect(full - before > ROUNDS * 3, "%d chapters take only %d MiB" % [ROUNDS, full - before])
	chronicle.forget()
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
