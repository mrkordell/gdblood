# Checks when `changed` runs after a change of an object's state, how often, and what stops it.
# godot --headless --path . --script changed_test.gd [-- debug]
extends SceneTree


class ErrorLog extends Logger:
	var _lock := Mutex.new()
	var _messages := PackedStringArray()

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, _error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		_lock.lock()
		_messages.append(rationale if rationale else code)
		_lock.unlock()

	func take() -> String:
		_lock.lock()
		var text := "\n".join(_messages)
		_messages.clear()
		_lock.unlock()
		return text


var errors := ErrorLog.new()
var failures := 0


func _initialize() -> void:
	OS.add_logger(errors)
	await _check_all()
	OS.remove_logger(errors)
	if failures == 0:
		print("GDBLOOD_CHANGED_PASS")
	quit(1 if failures else 0)


func _check_all() -> void:
	# Before `_ready` there is nothing to show the state on. The first time comes right after it.
	var board := ScoreBoard.new()
	board.add(3)
	await process_frame
	await process_frame
	_expect(board.get_child_count() == 0, "`changed` ran before `_ready`")
	root.add_child(board)
	_expect_shown(board, "3;", "after `_ready`")

	board.add(2)
	_expect_shown(board, "5;", "after a rule")
	_expect(board.total() == 5 and board.total(3) == 15, "a rule that only reads")
	_expect(board.look() == 10 and board.get_half() == 2, "reading")
	_expect_shown(board, "", "after reading")
	_expect(board.add_name("Ada") == 1, "the result of a rule")
	_expect_shown(board, "5;", "after a rule with a result")
	board.half = 4
	_expect_shown(board, "8;", "after a property that a rule sets")
	board.change_often()
	_expect_shown(board, "100;", "once, after a handler that changed everything")

	# Writing what is there already is no change. Only `edit_in_place` always counts, for it keeps nothing to compare with.
	for way in ["setter", "sum", "list", "text", "object", "edit"]:
		board.write_again(way)
		_expect_shown(board, "", "after writing the same with " + way)
	board.bonus = board.bonus
	board.weather = board.weather
	board.half = board.half
	board.add(0)
	_expect_shown(board, "", "after a property and a rule that make no difference")
	board.write_again("there and back")
	_expect_shown(board, "100;", "after two changes, which are not compared with each other")
	board.write_again("in place")
	_expect_shown(board, "100;", "after `edit_in_place`")
	board.rename_first("Bo")
	_expect_shown(board, "100;", "after a list with another name in it")
	board.bonus += 1
	_expect_shown(board, "100;", "after an exported property")
	board.weather = 1
	_expect_shown(board, "100;", "after an exported enum")

	# Whatever calls the object: each call is shown once.
	board.count_later(5)
	for i in 100:
		if board.total() == 15:
			break
		await process_frame
	await process_frame
	_expect_shown(board, "15;", "after the result of a job")
	board.start_climb()
	for i in 100:
		if board.total() == 21:
			break
		await process_frame
	await process_frame
	_expect_shown(board, "17;19;21;", "after each of three steps")
	var lambda := func(points: int) -> void: board.add(points)
	lambda.call(4)
	_expect_shown(board, "25;", "after a lambda")
	lambda.call_deferred(75)
	await process_frame
	_expect_shown(board, "100;", "after a deferred lambda")
	_expect_no_error("changes from everywhere")

	# What a call changed before a mistake is shown, and what the mistake undid is not.
	board.add_and_trap(1)
	_expect_error("score_board.blood", "a mistake in a rule")
	_expect_shown(board, "", "after a mistake in a rule")
	board.change_and_trap("setter")
	_expect_error("score_board.blood", "a mistake after a change")
	_expect_shown(board, "7;", "after a change and a mistake")
	board.change_and_trap("edit")
	_expect_error("score_board.blood", "a mistake after an edit")
	_expect_shown(board, "8;", "after an edit and a mistake")

	# A mistake in `changed` ends only that. The change stays, and it is not tried again every frame.
	board.begin_trouble("trap")
	_expect_error("score_board.blood", "a mistake in `changed`")
	await process_frame
	await process_frame
	_expect_no_error("the frame after a mistake in `changed`")
	_expect(board.total() == 8, "a mistake in `changed` undid the change")
	_log_of(board)
	board.end_trouble()
	_expect_shown(board, "8;", "after the mistake was put right")

	# What `changed` brings about is shown as well, until it settles.
	board.begin_trouble("settle")
	_expect_shown(board, "8;9;10;", "until nothing changes")
	board.begin_trouble("circle")
	var circle := errors.take()
	# Only a debug build knows the author's lines.
	var place := ""
	if "debug" in OS.get_cmdline_user_args():
		place = " (callback_checks/score_board.blood:%d)" % _line_of("pub fn ScoreBoard.State.slider_moved(")
	_expect("`changed` ran 8 times" in circle and "runs `ScoreBoard.slider_moved`%s, which" % place in circle,
			"the circle was explained as: " + circle)
	_expect_shown(board, "10;11;12;13;14;15;16;17;", "eight times")
	# It goes on, eight times after each frame and each call, for it may still settle. It is only reported once.
	await process_frame
	await process_frame
	await process_frame
	_expect_no_error("the frames after a circle")
	var rounds := _log_of(board).split(";", false)
	_expect(rounds.size() >= 16 and rounds.size() <= 64 and rounds.size() % 8 == 0 and Array(rounds) == range(18, 18 + rounds.size()).map(str), "after a circle it showed %s" % [rounds])
	await _settle(board)
	board.add(-board.total())
	_log_of(board)
	board.begin_trouble("settle late")
	_expect_error("`changed` ran 8 times", "one that settles late")
	for i in 6:
		await process_frame
	_expect_shown(board, "0;" + "".join(range(1, 31).map(func(score: int) -> String: return "%d;" % score)), "until it settled in a later frame")
	_expect_no_error("one that settled late")
	board.begin_trouble("circle")
	_expect_error("`changed` ran 8 times", "a second circle")
	await _settle(board)
	board.begin_trouble("property")
	var property := errors.take()
	_expect("`changed` ran 8 times" in property and "runs `ScoreBoard.set_bonus`" in property, "a property was explained as: " + property)
	await _settle(board)
	board.begin_trouble("note")
	var note_circle := errors.take()
	_expect("`changed` ran 8 times" in note_circle and "runs `ScoreNote.raise`" in note_circle and not "the object itself" in note_circle,
			"another object was explained as: " + note_circle)
	await _settle(board)
	board.begin_trouble("itself")
	var itself := errors.take()
	_expect("`changed` ran 8 times" in itself and "It changes the object itself" in itself, "a change of its own was explained as: " + itself)
	await _settle(board)
	_expect_no_error("the end of the circles")

	# Signals belong in `changed`. Who hears one may change the object again.
	board.begin_trouble("emit")
	_log_of(board)
	var heard := []
	board.shown.connect(func(score: int) -> void:
		heard.append(score)
		if score < 40:
			board.add(10))
	board.add(40 - board.total() - 15)
	_expect(heard == [25, 35, 45], "heard %s" % [heard])
	_expect_shown(board, "25;35;45;", "for changes of a listener")
	board.end_trouble()
	_log_of(board)

	# A frame that changes several things is shown once.
	board.begin_trouble("count frames")
	_log_of(board)
	board.add(0)
	_log_of(board)
	await process_frame
	await process_frame
	var frames := _log_of(board).split(";", false)
	_expect(frames.size() >= 1 and frames.size() <= 3 and Array(frames) == range(int(frames[0]), int(frames[0]) + frames.size()).map(str),
			"`_process` was shown as %s" % [frames])
	board.end_trouble()
	_log_of(board)

	# Another object that changes this one: it is shown before the call returns. After another thread it takes a frame.
	var other := ScoreBoard.new()
	root.add_child(other)
	_log_of(other)
	board.join(other)
	_log_of(board)
	board.change_other(77)
	_expect_shown(board, "", "after a change of another object")
	_expect_shown(other, "77;", "when another object changed it")
	var threads: Array[Thread] = []
	for i in 4:
		var thread := Thread.new()
		thread.start(func() -> void:
			for j in 500:
				other.add(1))
		threads.append(thread)
	for thread in threads:
		thread.wait_to_finish()
	for i in 3:
		await process_frame
	_expect(_log_of(other).ends_with("2077;"), "the changes of threads were not shown")
	_expect_no_error("threads")

	# A thread that is quicker than `changed`. Its changes wait for the next frame, and the last one is shown.
	other.begin_trouble("slow")
	_log_of(other)
	for turn in 4:
		var busy := Thread.new()
		busy.start(func() -> void:
			for i in 60 + turn:
				other.add(1)
				OS.delay_usec(1000))
		var most := 0
		while busy.is_alive():
			var before := _log_of(other).count(";")
			most = maxi(most, before)
			# A call on the main thread shows what is there, once.
			other.add(1)
			await process_frame
		busy.wait_to_finish()
		for i in 3:
			await process_frame
		_expect(most <= 3, "a busy thread had it shown %d times in one frame" % most)
		other.end_trouble()
		var last := _log_of(other).split(";", false)
		other.begin_trouble("slow")
		_log_of(other)
		_expect(last.size() > 0 and int(last[-1]) == other.total(), "the last change of a thread was not shown")
	other.end_trouble()
	_log_of(other)
	_expect_no_error("a busy thread")

	# Objects that change each other: a chain is shown to its end in one frame, and a circle is stopped.
	var chain: Array[ScoreBoard] = []
	for i in 30:
		chain.append(ScoreBoard.new())
		root.add_child(chain[i])
	for i in 29:
		chain[i].join(chain[i + 1])
		chain[i].begin_trouble("pass on")
	await process_frame
	await process_frame
	for each in chain:
		_log_of(each)
	board.join(chain[0])
	_log_of(board)
	board.change_other(5000)
	await process_frame
	await process_frame
	for i in 30:
		_expect(_log_of(chain[i]) == "5000;", "number %d of a chain was not shown once" % i)
	_expect_no_error("a chain of objects")
	chain[1].join(chain[0])
	chain[0].begin_trouble("mutual")
	chain[1].begin_trouble("mutual")
	await process_frame
	await process_frame
	var mutual := errors.take()
	_expect(mutual.count("`ScoreBoard.changed` changes a `ScoreBoard`") == 1, "two objects that change each other were explained as: " + mutual)
	await process_frame
	await process_frame
	_expect_no_error("the frame after two objects were stopped")
	for each in chain:
		each.free()
	await _check_long_chains(board)
	await _check_drawing()

	# Freed by its own `changed`, and freed while the list of changed objects waits.
	other.begin_trouble("free")
	_expect(not is_instance_valid(other), "`changed` did not free the object")
	var gone: Array[ScoreBoard] = []
	for i in 20:
		var each := ScoreBoard.new()
		root.add_child(each)
		gone.append(each)
	for i in 20:
		board.join(gone[i])
		board.change_other(i)
	gone[0].begin_trouble("free")
	for i in range(1, 20, 2):
		gone[i].free()
	for i in 3:
		await process_frame
	for i in range(2, 20, 2):
		_expect(_log_of(gone[i]).ends_with("%d;" % i), "object %d was not shown" % i)
		gone[i].free()
	_expect_no_error("freed objects")

	# `was` is the state that was shown last.
	var table := LongTable.new()
	root.add_child(table)
	_expect(table.get_meta("shown", "") == "first;", "a class without `_ready` was not shown at once")
	table.fill(3000)
	table.rename(7, "seven")
	table.rename_in_place(2999, "last")
	_expect(table.get_meta("shown") == "first;3000 rows;7 seven;2999 last;", "the table showed " + str(table.get_meta("shown")))
	table.free()

	# `was` is what a `changed` showed to its end. One that failed may have shown nothing.
	table = LongTable.new()
	table.begin_trouble("trap")
	root.add_child(table)
	_expect_error("score_board.blood", "a mistake in the first `changed`")
	table.begin_trouble("")
	_expect(table.get_meta("shown", "") == "first;", "after a mistake in the first `changed` the table showed " + str(table.get_meta("shown", "")))
	table.fill(4)
	table.begin_trouble("trap")
	table.rename(1, "one")
	errors.take()
	table.begin_trouble("")
	_expect(table.get_meta("shown") == "first;4 rows;1 one;", "after a mistake the table showed " + str(table.get_meta("shown")))
	table.set_meta("shown", "")
	table.begin_trouble("endless")
	_expect_error("`changed` ran 8 times", "a table that changes itself")
	table.set_meta("shown", "")
	table.begin_trouble("")
	await process_frame
	await process_frame
	_expect(table.get_meta("shown") == "11 more;", "after eight times the table showed " + str(table.get_meta("shown")))
	table.free()

	var names := NameList.new()
	root.add_child(names)
	names.add_line()
	names.add_line()
	_expect(root.gui_get_focus_owner() == names.get_child(-1), "the new line did not get the keyboard")
	names.free()

	var note := ScoreNote.new()
	note.add(4)
	_expect(note.get_meta("shown") == 4, "an object that is no node was not shown")
	note = null
	board.free()
	_expect_no_error("the end")


# However many objects there are, a chain is no circle, and neither its length nor the way it goes on fills the stack.
func _check_long_chains(board: ScoreBoard) -> void:
	for way in ["pass on", "call on"]:
		var chain: Array[ScoreBoard] = []
		for i in 5000:
			chain.append(ScoreBoard.new())
			root.add_child(chain[i])
			if i > 0:
				chain[i - 1].join(chain[i])
				chain[i - 1].begin_trouble(way)
		for i in 3:
			await process_frame
		for each in chain:
			_log_of(each)
		if way == "pass on":
			board.join(chain[0])
			board.change_other(6000)
		else:
			chain[0].follow(6000)
		await process_frame
		await process_frame
		var shown := chain.filter(func(each: ScoreBoard) -> bool: return _log_of(each) == "6000;").size()
		_expect(shown == 5000, "of a chain with \"%s\", %d were shown once" % [way, shown])
		_expect_no_error("a chain with " + way)
		for each in chain:
			each.free()
	_log_of(board)


# No frame shows one object before a call and another after it.
func _check_drawing() -> void:
	var first := ScoreBoard.new()
	var second := ScoreBoard.new()
	root.add_child(first)
	root.add_child(second)
	first.join(second)
	first.begin_trouble("pass on")
	var label: Label = second.get_child(0)
	var drawn := [label.text, 0]
	label.draw.connect(func() -> void: drawn[0] = label.text)
	var look := func() -> void:
		drawn[1] += 1
		for each: ScoreBoard in [first, second]:
			var text: String = each.get_child(0).text
			_expect(text.ends_with("%d;" % each.total()), "a frame was drawn with \"%s\" for %d" % [text, each.total()])
		_expect(drawn[0] == label.text, "the label with \"%s\" was drawn as \"%s\"" % [label.text, drawn[0]])
	await process_frame
	RenderingServer.frame_pre_draw.connect(look)
	# Without a display Godot draws nothing. Timers come last in a frame, and what they defer is called just before it draws.
	var look_last := func() -> void:
		create_timer(0).timeout.connect(func() -> void: look.call_deferred())
	for i in 5:
		look_last.call()
		first.add(1)
		_expect(second.total() == first.total() and label.text.ends_with("%d;" % first.total()), "a neighbour was shown after the call")
		await process_frame
	for i in 5:
		var thread := Thread.new()
		thread.start(func() -> void: second.add(10))
		thread.wait_to_finish()
		look_last.call()
		await process_frame
	first.begin_trouble("row")
	var row: Node = first.get_child(-1)
	_expect(row is ScoreBoard and row.get_child(0).text == "0;8;", "a new row showed " + row.get_child(0).text)
	await process_frame
	RenderingServer.frame_pre_draw.disconnect(look)
	_expect(drawn[1] >= 10, "only %d frames were looked at" % drawn[1])

	# A call that puts an endless one right is shown at once.
	first.begin_trouble("")
	second.begin_trouble("circle")
	_expect_error("`changed` ran 8 times", "the last circle")
	second.end_trouble()
	_expect(label.text.ends_with("%d;" % second.total()), "a call that put it right was not shown at once")
	first.free()
	second.free()
	_expect_no_error("drawing")


# Nothing is left for a later frame.
func _settle(board: ScoreBoard) -> void:
	board.end_trouble()
	await process_frame
	await process_frame
	_log_of(board)


func _log_of(board: ScoreBoard) -> String:
	var label: Label = board.get_child(0)
	var text := label.text
	label.text = ""
	return text


func _expect_shown(board: ScoreBoard, wanted: String, when: String) -> void:
	var shown := _log_of(board)
	_expect(shown == wanted, "%s it showed \"%s\", not \"%s\"" % [when, shown, wanted])


func _expect_error(wanted: String, what: String) -> void:
	var text := errors.take()
	_expect(wanted in text, "%s was reported as: %s" % [what, text])


func _expect_no_error(what: String) -> void:
	var text := errors.take()
	_expect(text == "", "%s: %s" % [what, text])


func _line_of(code: String) -> int:
	var lines := FileAccess.get_file_as_string("res://../score_board.blood").split("\n")
	for i in lines.size():
		if lines[i].begins_with(code):
			return i + 1
	return -1


func _expect(condition: bool, message: String) -> void:
	if condition:
		return
	failures += 1
	printerr("GDBLOOD_CHANGED_FAIL: " + message)
