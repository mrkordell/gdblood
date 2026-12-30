# Checks when `changed` runs after a change of an object's state, how often, and what stops it. A change that is made right
# after a wait for `process_frame` is shown by the next.
# godot --headless --path . --script changed_test.gd
extends SceneTree


class ErrorLog extends Logger:
	var _lock := Mutex.new()
	var _messages := PackedStringArray()

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, _error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		# On a slow machine gdblood advises against edits in a loop. That is no error.
		if (rationale if rationale else code).contains(" copied the state of "):
			return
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
	await _check_plain_board()
	OS.remove_logger(errors)
	if failures == 0:
		print("GDBLOOD_CHANGED_PASS")
	quit(1 if failures else 0)


func _check_all() -> void:
	await process_frame
	# Before `_ready` there is nothing to show the state on.
	var board := ScoreBoard.new()
	board.add(3)
	await process_frame
	await process_frame
	_expect(board.get_child_count() == 0, "`changed` ran before `_ready`")
	root.add_child(board)
	await _expect_shown(board, "3;", "after `_ready`")

	board.add(2)
	await _expect_shown(board, "5;", "after a rule")
	_expect(board.total() == 5 and board.total(3) == 15, "a rule that only reads")
	_expect(board.look() == 10 and board.half == 2, "reading")
	await _expect_shown(board, "", "after reading")
	_expect(board.add_name("Ada") == 1, "the result of a rule")
	await _expect_shown(board, "5;", "after a rule with a result")
	board.half = 4
	await _expect_shown(board, "8;", "after a property that a rule sets")
	board.change_often()
	_expect(board.get_child(0).text == "", "a call was shown before the frame")
	await _expect_shown(board, "100;", "once, after a handler that changed everything")
	for i in 5:
		board.add(1)
		board.add(-1)
	board.add_name("Bo")
	await _expect_shown(board, "100;", "once, after several calls")

	# Writing what is there already is no change. Only `edit_in_place` always counts, for it keeps nothing to compare with.
	for way in ["setter", "sum", "list", "text", "object", "edit"]:
		board.write_again(way)
		await _expect_shown(board, "", "after writing the same with " + way)
	board.bonus = board.bonus
	board.weather = board.weather
	board.side = board.side
	board.fit = board.fit
	board.half = board.half
	board.add(0)
	await _expect_shown(board, "", "after a property and a rule that make no difference")
	board.write_again("there and back")
	await _expect_shown(board, "100;", "after two changes, which are not compared with each other")
	board.write_again("in place")
	await _expect_shown(board, "100;", "after `edit_in_place`")
	board.rename_first("Cy")
	await _expect_shown(board, "100;", "after a list with another name in it")
	board.write_again("take")
	await _expect_shown(board, "100;", "after a list was taken")
	board.write_again("take")
	await _expect_shown(board, "", "after taking an empty list")
	board.bonus += 1
	await _expect_shown(board, "100;", "after an exported property")
	board.weather = 1
	await _expect_shown(board, "100;", "after an exported enum")
	board.side = SIDE_RIGHT
	await _expect_shown(board, "100;", "after an enum of Godot's")
	board.fit = Control.SIZE_EXPAND_FILL
	await _expect_shown(board, "100;", "after flags of Godot's")

	# Whatever calls the object: each call is shown once.
	board.count_later(5)
	for i in 100:
		if board.total() == 15:
			break
		await process_frame
	await process_frame
	await _expect_shown(board, "15;", "after the result of a job")
	board.start_climb()
	for i in 100:
		if board.total() == 21:
			break
		await process_frame
	await process_frame
	await _expect_shown(board, "17;19;21;", "after each of three steps")
	var lambda := func(points: int) -> void: board.add(points)
	lambda.call(4)
	await _expect_shown(board, "25;", "after a lambda")
	lambda.call_deferred(75)
	await _expect_shown(board, "100;", "after a deferred lambda")
	_expect_no_error("changes from everywhere")

	# What a call changed before a mistake is shown, and what the mistake undid is not.
	board.add_and_trap(1)
	_expect_error("score_board.blood", "a mistake in a rule")
	await _expect_shown(board, "", "after a mistake in a rule")
	board.change_and_trap("setter")
	_expect_error("score_board.blood", "a mistake after a change")
	await _expect_shown(board, "7;", "after a change and a mistake")
	board.change_and_trap("edit")
	_expect_error("score_board.blood", "a mistake after an edit")
	await _expect_shown(board, "8;", "after an edit and a mistake")

	# A mistake in `changed` ends only that. The change stays, and it is not tried again every frame.
	board.begin_trouble("trap")
	await process_frame
	_expect_error("score_board.blood", "a mistake in `changed`")
	await process_frame
	await process_frame
	_expect_no_error("the frame after a mistake in `changed`")
	_expect(board.total() == 8, "a mistake in `changed` undid the change")
	await _log_of(board)
	board.end_trouble()
	await _expect_shown(board, "8;", "after the mistake was put right")

	# What `changed` brings about is shown as well, until it settles.
	board.begin_trouble("settle")
	await _expect_shown(board, "8;9;10;", "until nothing changes")
	board.begin_trouble("circle")
	await _frames(1)
	_expect_no_error("the first frame of a circle, which may still settle")
	await _frames(3)
	var circle := errors.take()
	var place := " (callback_checks/score_board.blood:%d)" % _line_of("pub fn ScoreBoard.State.slider_moved(")
	_expect("`changed` ran 8 times" in circle and "runs `ScoreBoard.slider_moved`%s, which" % place in circle,
			"the circle was explained as: " + circle)
	# It goes on in each frame, eight times. It is only reported once.
	await process_frame
	await process_frame
	_expect_no_error("the frames after a circle")
	var rounds := (await _log_of(board)).split(";", false)
	_expect(rounds.size() >= 40 and rounds.size() <= 72 and rounds.size() % 8 == 0 and Array(rounds) == range(10, 10 + rounds.size()).map(str), "in a circle it showed %s" % [rounds])
	await _settle(board)
	board.add(-board.total())
	await _log_of(board)
	board.begin_trouble("settle late")
	for i in 6:
		await process_frame
	await _expect_shown(board, "".join(range(0, 21).map(func(score: int) -> String: return "%d;" % score)), "until it settled in a later frame")
	_expect_no_error("one that settled late")
	for trouble: Array in [["circle", "runs `ScoreBoard.slider_moved`"], ["property", "runs `ScoreBoard.set_bonus`"],
			["note", "runs `ScoreNote.raise`"], ["itself", "It changes the object itself"]]:
		board.begin_trouble(trouble[0])
		await _frames(4)
		var said := errors.take()
		_expect("`changed` ran 8 times" in said and trouble[1] in said, "\"%s\" was explained as: %s" % [trouble[0], said])
		await _settle(board)
	_expect_no_error("the end of the circles")

	# Each go brings about the next by a deferred call. Godot still gets to draw.
	board.begin_trouble("defer")
	await _frames(4)
	_expect_error("`changed` ran 100 times", "a circle of deferred calls")
	await _settle(board)
	_expect_no_error("the end of the deferred calls")

	# Signals belong in `changed`. Who hears one may change the object again.
	board.begin_trouble("emit")
	await _log_of(board)
	var heard := []
	board.shown.connect(func(score: int) -> void:
		heard.append(score)
		if score < 40:
			board.add(10))
	board.add(40 - board.total() - 15)
	await _expect_shown(board, "25;35;45;", "for changes of a listener")
	_expect(heard == [25, 35, 45], "heard %s" % [heard])
	board.end_trouble()
	await _log_of(board)

	# A frame that changes several things is shown once.
	board.begin_trouble("count frames")
	await _log_of(board)
	await process_frame
	await process_frame
	var frames := (await _log_of(board)).split(";", false)
	_expect(frames.size() >= 1 and frames.size() <= 5 and Array(frames) == range(int(frames[0]), int(frames[0]) + frames.size()).map(str),
			"`_process` was shown as %s" % [frames])
	board.end_trouble()
	await _log_of(board)

	# Another object that changes this one, and other threads.
	var other := ScoreBoard.new()
	root.add_child(other)
	await _log_of(other)
	board.join(other)
	await _log_of(board)
	board.change_other(77)
	await _expect_shown(board, "", "after a change of another object")
	await _expect_shown(other, "77;", "when another object changed it")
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
	_expect((await _log_of(other)).ends_with("2077;"), "the changes of threads were not shown")
	_expect_no_error("threads")

	# A thread that is quicker than `changed`. Its changes wait for the next frame, and the last one is shown.
	other.begin_trouble("slow")
	await _log_of(other)
	for turn in 4:
		var busy := Thread.new()
		busy.start(func() -> void:
			for i in 60 + turn:
				other.add(1)
				OS.delay_usec(1000))
		var most := 0
		while busy.is_alive():
			other.add(1)
			most = maxi(most, (await _log_of(other)).count(";"))
		busy.wait_to_finish()
		for i in 3:
			await process_frame
		_expect(most <= 5, "a busy thread had it shown %d times in one frame" % most)
		other.end_trouble()
		var last := (await _log_of(other)).split(";", false)
		other.begin_trouble("slow")
		await _log_of(other)
		_expect(last.size() > 0 and int(last[-1]) == other.total(), "the last change of a thread was not shown")
	other.end_trouble()
	await _log_of(other)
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
		_take_log(each)
	board.join(chain[0])
	await _log_of(board)
	board.change_other(5000)
	await process_frame
	await process_frame
	for i in 30:
		_expect(_take_log(chain[i]) == "5000;", "number %d of a chain was not shown once" % i)
	_expect_no_error("a chain of objects")
	chain[1].join(chain[0])
	chain[0].begin_trouble("mutual")
	chain[1].begin_trouble("mutual")
	await _frames(4)
	var mutual := errors.take()
	_expect(mutual.count("`ScoreBoard.changed` changes this `ScoreBoard`") == 1, "two objects that change each other were explained as: " + mutual)
	await process_frame
	await process_frame
	_expect_no_error("the frame after two objects were stopped")
	for each in chain:
		each.free()
	await _check_long_chains(board)
	await _check_orders()
	await _check_drawing()

	# Freed by its own `changed`, and freed while the list of changed objects waits.
	other.begin_trouble("free")
	await process_frame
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
		_expect(_take_log(gone[i]).ends_with("%d;" % i), "object %d was not shown" % i)
		gone[i].free()
	_expect_no_error("freed objects")

	# `was` is the state that was shown last.
	var table := LongTable.new()
	root.add_child(table)
	await _expect_table(table, "first;", "a class without `_ready`")
	table.fill(3000)
	await _expect_table(table, "3000 rows;", "a table with rows")
	table.rename(7, "seven")
	table.rename(8, "eight")
	await _expect_table(table, "7 seven, 8 eight;", "a table with two new names")
	table.rename_in_place(2999, "last")
	await _expect_table(table, "2999 last;", "a table that is changed in place")
	table.free()

	# `was` is what a `changed` showed to its end. One that failed may have shown nothing.
	table = LongTable.new()
	table.begin_trouble("trap")
	root.add_child(table)
	await process_frame
	_expect_error("score_board.blood", "a mistake in the first `changed`")
	table.begin_trouble("")
	await _expect_table(table, "first;", "after a mistake in the first `changed`")
	table.fill(4)
	await _expect_table(table, "4 rows;", "a short table")
	table.begin_trouble("trap")
	table.rename(1, "one")
	await process_frame
	errors.take()
	table.begin_trouble("")
	await _expect_table(table, "1 one;", "after a mistake")
	table.begin_trouble("endless")
	await _frames(4)
	_expect_error("`changed` ran 8 times", "a table that changes itself")
	table.free()

	var names := NameList.new()
	root.add_child(names)
	names.add_line()
	names.add_line()
	await process_frame
	_expect(root.gui_get_focus_owner() == names.get_child(-1), "the new line did not get the keyboard")
	names.free()

	var note := ScoreNote.new()
	note.add(4)
	await process_frame
	_expect(note.get_meta("shown") == 4, "an object that is no node was not shown")
	note = null

	await _check_odd_moments(board)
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
			_take_log(each)
		if way == "pass on":
			board.join(chain[0])
			board.change_other(6000)
		else:
			chain[0].follow(6000)
		await process_frame
		await process_frame
		var shown := chain.filter(func(each: ScoreBoard) -> bool: return _take_log(each) == "6000;").size()
		_expect(shown == 5000, "of a chain with \"%s\", %d were shown once" % [way, shown])
		_expect_no_error("a chain with " + way)
		for each in chain:
			each.free()
	await _log_of(board)


# Every object sets the next one's score to one more than its own. In whatever order they change, a chain comes to its end
# and is no mistake, and a circle is one.
func _check_orders() -> void:
	seed(7)
	for length: int in [12, 40, 300]:
		for way in ["forward", "backward", "shuffled"]:
			var chain := await _row_of_boards(length)
			_change_in(way, chain)
			await _frames(2)
			var right := range(length).filter(func(i: int) -> bool: return chain[i].total() == i and (";" + _take_log(chain[i])).ends_with(";%d;" % i))
			_expect(right.size() == length, "of %d in a chain that changed %s, %d were right in the next frame" % [length, way, right.size()])
			await _frames(3)
			_expect_no_error("a chain of %d that changed %s" % [length, way])
			_free_all(chain)
	for length: int in [2, 200]:
		for way in ["forward", "backward", "shuffled"]:
			var circle := await _row_of_boards(length)
			circle[-1].join(circle[0])
			_change_in(way, circle)
			circle[-1].begin_trouble("mutual")
			await _frames(8)
			var said := errors.take()
			_expect(said.count("whose own `changed` leads back") == 1 and said.count("\n") == 0, "a circle of %d that changed %s was explained as: %s" % [length, way, said])
			_free_all(circle)


func _row_of_boards(length: int) -> Array[ScoreBoard]:
	var boards: Array[ScoreBoard] = []
	for i in length:
		boards.append(ScoreBoard.new())
		root.add_child(boards[i])
		if i > 0:
			boards[i - 1].join(boards[i])
	await _frames(2)
	for board in boards:
		_take_log(board)
	return boards


func _change_in(way: String, boards: Array[ScoreBoard]) -> void:
	var order := range(boards.size())
	if way == "backward":
		order.reverse()
	elif way == "shuffled":
		order.shuffle()
	for i: int in order:
		boards[i].begin_trouble("mutual" if i < boards.size() - 1 else "end")


func _free_all(boards: Array[ScoreBoard]) -> void:
	for board in boards:
		board.free()


func _frames(count: int) -> void:
	for i in count:
		await process_frame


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
		await process_frame
	for i in 5:
		var thread := Thread.new()
		thread.start(func() -> void: second.add(10))
		thread.wait_to_finish()
		look_last.call()
		await process_frame
	first.begin_trouble("row")
	look_last.call()
	await process_frame
	var row: Node = first.get_child(-1)
	_expect(row is ScoreBoard and row.get_child(0).text == "8;", "a new row showed " + row.get_child(0).text)
	RenderingServer.frame_pre_draw.disconnect(look)
	_expect(drawn[1] >= 10, "only %d frames were looked at" % drawn[1])

	first.free()
	second.free()
	_expect_no_error("drawing")


# Moments at which Godot allows less than usual.
func _check_odd_moments(board: ScoreBoard) -> void:
	# While a child enters or leaves the tree, its parent can neither get nor lose a node.
	board.begin_trouble("row")
	await _log_of(board)
	var count := board.get_child_count()
	for i in 2:
		var child := Node.new()
		child.tree_entered.connect(board.add.bind(1))
		child.tree_exiting.connect(board.add.bind(1))
		board.add_child(child)
		await process_frame
		board.remove_child(child)
		await process_frame
		child.free()
	_expect(board.get_child_count() == count + 4, "it has %d children more, not 4" % (board.get_child_count() - count))
	_expect_no_error("a child that enters and leaves")
	board.end_trouble()
	await _log_of(board)

	# `changed` frees the object whose own function has just run.
	var brief := ScoreBoard.new()
	root.add_child(brief)
	await process_frame
	brief.begin_trouble("free")
	_expect(is_instance_valid(brief), "it was freed in the middle of the frame")
	await process_frame
	_expect(not is_instance_valid(brief), "it was not freed")
	_expect_no_error("an object that frees itself")

	# At once, for a test.
	board.add(1)
	ScoreBoard.show_now()
	_expect(_take_log(board) == "%d;" % board.total(), "`show_changes` did not show it")
	board.begin_trouble("show")
	await process_frame
	_expect_error("does nothing inside a `changed`", "`show_changes` inside a `changed`")
	board.end_trouble()
	await _log_of(board)

	# What `_process`, a physics step, a timer and a tween change is drawn in the same frame.
	var drawn := []
	var look := func() -> void: drawn.append([board.get_child(0).text, board.total()])
	var change := func() -> void:
		board.add(1)
		# gdblood goes to the end of the queue once more when its turn comes, and so does this, after it.
		(func() -> void: look.call_deferred()).call_deferred()
	process_frame.connect(change, CONNECT_ONE_SHOT)
	physics_frame.connect(change, CONNECT_ONE_SHOT)
	create_timer(0).timeout.connect(change)
	create_tween().tween_callback(change)
	for i in 5:
		await process_frame
	_expect(drawn.size() == 4 and drawn.all(func(one: Array) -> bool: return one[0].ends_with("%d;" % one[1])), "it was drawn as %s" % [drawn])
	await _log_of(board)


func _check_plain_board() -> void:
	var plain := PlainBoard.new()
	_expect(plain.is_kept_plain(), "PlainBoard must use the plain inline cell path")
	root.add_child(plain)
	await _expect_plain_shown(plain, "none->0;", "plain after `_ready`")

	# Unchanged edits and field writes must not run `changed`.
	plain.add(0)
	plain.add_field(0)
	plain.set_field(0)
	plain.score = 0
	await _expect_plain_shown(plain, "", "plain after unchanged writes")

	# Real changes advance `was` -> `s`.
	plain.add(3)
	await _expect_plain_shown(plain, "0->3;", "plain after edit")
	plain.add_field(2)
	await _expect_plain_shown(plain, "3->5;", "plain after add_field")
	plain.set_field(9)
	await _expect_plain_shown(plain, "5->9;", "plain after set_field")
	plain.score = 12
	await _expect_plain_shown(plain, "9->12;", "plain after exported property")

	# `edit_in_place` always counts, even with the same value.
	plain.write_in_place(12)
	await _expect_plain_shown(plain, "12->12;", "plain after edit_in_place same value")

	# Trap in `edit` changes nothing and does not fire `changed`.
	plain.trap_in_edit()
	_expect_error("plain_guard.blood", "plain trap_in_edit")
	await _expect_plain_shown(plain, "", "plain after trap_in_edit")
	_expect(plain.get_score() == 12, "plain kept score after trap_in_edit")

	# Trap in `edit_in_place` restores defaults and fires `changed`.
	plain.trap_in_edit_in_place()
	_expect_error("plain_guard.blood", "plain trap_in_edit_in_place")
	await _expect_plain_shown(plain, "12->0;", "plain after trap_in_edit_in_place")
	_expect(plain.get_score() == 0, "plain restored default score")

	# Trap inside `changed` must not advance `was`, and recovers once cleared.
	plain.set_trouble_mode(1)
	plain.add(4)
	await process_frame
	_expect_error("plain_guard.blood", "plain trap inside changed")
	_expect(plain.get_meta("shown", "") == "", "plain failed changed did not run")
	plain.set_trouble_mode(0)
	await _expect_plain_shown(plain, "0->4;", "plain recovered after trap in changed with preserved `was`")

	# Custom `GodotType` (`has_own_conversion == true`) on a plain class exercises `note_property` without leaking.
	plain.badge = 5
	await _expect_plain_shown(plain, "4->4;", "plain own-conversion property fired changed")
	plain.badge = 5
	await _expect_plain_shown(plain, "", "plain own-conversion unchanged property skipped changed")
	plain.badge = -999
	_expect_error("plain_guard.blood", "plain own-conversion property trap")
	await _expect_plain_shown(plain, "", "plain own-conversion trap did not fire changed")
	_expect(plain.badge == 5, "plain kept badge after own-conversion trap")

	plain.free()

	# Two-argument `changed(me, s)` on a plain class.
	var simple := PlainSimpleBoard.new()
	_expect(simple.is_kept_plain(), "PlainSimpleBoard must use the plain inline cell path")
	root.add_child(simple)
	await process_frame
	_expect(simple.get_meta("shown", "") == "0;", "simple plain after _ready")
	simple.set_meta("shown", "")
	simple.set_trouble_mode(1)
	simple.add(3)
	await process_frame
	_expect_error("plain_guard.blood", "simple plain trap inside changed")
	simple.set_trouble_mode(0)
	await process_frame
	_expect(simple.get_meta("shown", "") == "3;", "simple plain recovered after trap in changed")
	simple.free()
	_expect_no_error("plain board cleanup")


func _expect_plain_shown(plain: PlainBoard, wanted: String, when: String) -> void:
	await process_frame
	var shown: String = plain.get_meta("shown", "")
	plain.set_meta("shown", "")
	_expect(shown == wanted, "%s showed \"%s\", not \"%s\"" % [when, shown, wanted])


# Nothing is left for a later frame.
func _settle(board: ScoreBoard) -> void:
	board.end_trouble()
	await process_frame
	await process_frame
	await _log_of(board)


func _log_of(board: ScoreBoard) -> String:
	await process_frame
	return _take_log(board)


func _take_log(board: ScoreBoard) -> String:
	var label: Label = board.get_child(0)
	var text := label.text
	label.text = ""
	return text


func _expect_shown(board: ScoreBoard, wanted: String, when: String) -> void:
	var shown := await _log_of(board)
	_expect(shown == wanted, "%s it showed \"%s\", not \"%s\"" % [when, shown, wanted])


func _expect_table(table: LongTable, wanted: String, what: String) -> void:
	await process_frame
	var shown: String = table.get_meta("shown", "")
	table.remove_meta("shown")
	_expect(shown == wanted, "%s showed \"%s\", not \"%s\"" % [what, shown, wanted])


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
