extends SceneTree

# Starts a job in place of another in the same field, in every way that the two can race. Only the last is ever heard.

var _failures := 0


func _initialize() -> void:
	await _check_rounds()
	await _check_late_finishers()
	await _check_letting_go()
	await _check_freed_objects()
	print("GDBLOOD_RESTART_PASS" if _failures == 0 else "GDBLOOD_RESTART_FAIL")
	quit(_failures)


func _expect(holds: bool, what: String) -> void:
	if not holds:
		_failures += 1
		printerr("not so: ", what)


# What the runner hears until nothing of what was started can come any more. The time is for what must not come. Jobs that
# have to be heard and are not in the field count in `at_least`, however long they take on a busy computer.
func _hear(runner: JobRunner, milliseconds := 0, at_least := 0) -> PackedStringArray:
	var heard := PackedStringArray()
	var end := Time.get_ticks_msec() + milliseconds
	var give_up := Time.get_ticks_msec() + 20000
	while runner.is_running() or Time.get_ticks_msec() < end or (heard.size() < at_least and Time.get_ticks_msec() < give_up):
		await process_frame
		heard.append_array(runner.take_heard())
	for i in 3:
		await process_frame
	heard.append_array(runner.take_heard())
	return heard


# The first is done at once, or after the second. It may have ended without being heard yet.
func _check_rounds() -> void:
	var runner := JobRunner.new()
	for round in 200:
		var first := round % 5
		runner.restart(first, "old")
		if round % 3 == 0:
			OS.delay_usec(round * 40)
		if round % 2 == 0:
			runner.restart(2, "new")
		else:
			runner.restart_in_edit(2, "new")
		var heard := await _hear(runner, 6)
		_expect(heard == PackedStringArray(["new: 1"]), "round %d: %s" % [round, heard])
	# Many in one frame, more than there are threads.
	for i in 300:
		runner.restart(1, "job %d" % i)
	var last := await _hear(runner, 50)
	_expect(last == PackedStringArray(["job 299: 1"]), "the last of 300: %s" % last)
	runner.free()


func _check_late_finishers() -> void:
	var runner := JobRunner.new()
	runner.restart(150, "slow")
	await process_frame
	runner.restart(0, "quick")
	var heard := await _hear(runner, 250)
	_expect(heard == PackedStringArray(["quick: 1"]), "a slow job that does not ask is not heard: %s" % heard)
	# Ended long ago, while this thread had no time for it.
	runner.restart(0, "done")
	OS.delay_msec(30)
	runner.restart(0, "after it")
	heard = await _hear(runner, 30)
	_expect(heard == PackedStringArray(["after it: 1"]), "a job that ended unheard: %s" % heard)
	runner.free()


func _check_letting_go() -> void:
	var runner := JobRunner.new()
	runner.wait_in_field()
	runner.never_mind()
	_expect(not runner.is_running(), "no job is in the field")
	var heard := await _hear(runner, 30)
	_expect(heard.is_empty(), "`Run.none()` lets go: %s" % heard)
	runner.wait_in_field()
	runner.cancel()
	heard = await _hear(runner)
	_expect(heard == PackedStringArray(["waiter in the field: 1"]) or heard == PackedStringArray(["waiter in the field cancelled"]), "`cancel` is heard: %s" % heard)
	# Both have a field. If a frame takes long, the slower one is done as well, and then the older one is heard first.
	runner.restart(20, "moved")
	runner.move_run()
	runner.restart(0, "second")
	heard = await _hear(runner, 0, 2)
	heard.sort()
	_expect(heard == PackedStringArray(["moved: 1", "second: 1"]), "two fields have two jobs: %s" % heard)
	# Those that no field has are nobody's to replace.
	runner.count_many(3)
	runner.restart(0, "beside them")
	heard = await _hear(runner, 0, 4)
	_expect(heard.size() == 4, "jobs without a field: %s" % heard)
	runner.free()


func _check_freed_objects() -> void:
	for round in 50:
		var runner := JobRunner.new()
		runner.restart(round % 4, "old")
		runner.restart(round % 3, "new")
		if round % 2 == 0:
			await process_frame
		runner.free()
		# It gets the record of the one that is gone.
		var next := JobRunner.new()
		next.restart(0, "next")
		var heard := await _hear(next, 5)
		_expect(heard == PackedStringArray(["next: 1"]), "after a freed object, round %d: %s" % [round, heard])
		next.free()
