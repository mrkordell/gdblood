@tool
extends EditorPlugin

# Runs inside the real editor. Set GDBLOOD_RELOADS to a number of rounds; without it this does
# nothing. Each round puts the other build in place of the library, reloads it and checks the open
# scene, while threads, a timer, a tween and the renderer go on calling its objects. GDBLOOD_RELOAD_OBJECTS
# is the number of other objects that go along.

const EXTENSION := "res://live_reload.gdextension"
const LIBRARY := "res://bin/liblive_reload.so"
const SCENE := "res://main.tscn"
const OLD_PANEL_SCENE := "res://old_panel.tscn"
const PLAIN_SCENE := "res://plain.tscn"
const THREADS := 4
const NO_THUMBNAIL := "Parameter \"t\" is null."
const GONE := "Reload: the new build has no class `%s`. Its objects keep their values until the editor closes. If you renamed it, run `gdblood rename %s NEW_NAME`"
const DROPPED := "Reload: `ReloadPlain` has no field `%s` any more. Open objects keep their values for it until the editor closes. If you renamed it, run `gdblood rename ReloadPlain.%s ReloadPlain.NEW_NAME`"

class EditorLog extends Logger:
	var _lock := Mutex.new()
	var _messages: PackedStringArray = []

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, _error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		_lock.lock()
		_messages.append(rationale if rationale else code)
		_lock.unlock()

	func take() -> PackedStringArray:
		_lock.lock()
		var taken := _messages
		_messages = []
		_lock.unlock()
		return taken


var _log := EditorLog.new()
var _passed := 0
var _failures := 0
var _threads: Array[Thread] = []
var _stop_threads := false
var _gate := Mutex.new()
var _is_gate_open := true
var _inside := 0
var _interrupted := 0
var _thread_calls := [0, 0, 0, 0]
var _stage: Node
var _recipes: Array[RefCounted] = []
var _served := 0
var _build := "before"
var _is_finished := false


func _enter_tree() -> void:
	if OS.has_environment("GDBLOOD_RELOADS"):
		_run.call_deferred(OS.get_environment("GDBLOOD_RELOADS").to_int())


func _expect(condition: bool, message: String) -> void:
	if condition:
		_passed += 1
	else:
		_failures += 1
		print("GDBLOOD_RELOAD_FAIL: ", message)


func _expect_equal(actual: Variant, expected: Variant, message: String) -> void:
	_expect(actual == expected, "%s: expected %s, got %s" % [message, expected, actual])


# Messages that need not come in this order. Those of threads that called in the middle are left out.
func _expect_messages(fragments: Array[String], during: String) -> void:
	var messages: Array[String] = []
	for message in _log.take():
		if not _is_from_thread(message):
			messages.append(message)
	var matches := messages.size() == fragments.size()
	for fragment in fragments:
		matches = matches and messages.any(func(message: String) -> bool: return message.contains(fragment))
	_expect(matches, "%s: expected messages %s, got %s" % [during, fragments, messages])


func _is_from_thread(message: String) -> bool:
	# The threads call `tick_for`, which edits in a loop on purpose. On a slow machine gdblood advises against that.
	return message.contains("after it was freed") or message.contains(" copied the state of `ReloadStage`")


func _replace_library(build: String) -> void:
	# As `blood build -o` does it: written beside the old file, then renamed over it.
	var next := LIBRARY + ".next"
	DirAccess.copy_absolute("res://bin/%s.so" % build, next)
	DirAccess.rename_absolute(next, LIBRARY)


func _reload(build: String) -> void:
	_replace_library(build)
	_expect_equal(GDExtensionManager.reload_extension(EXTENSION), GDExtensionManager.LOAD_STATUS_OK, "reload")
	_build = build


# Every reload comes while threads are in a method of the object. They start no call while it runs: Godot
# 4.7 and 4.8 look a method up without a lock, and crash if its class is being replaced.
func _call_from_thread(index: int) -> void:
	while not _stop_threads:
		_gate.lock()
		var enters := _is_gate_open
		if enters:
			_inside += 1
		_gate.unlock()
		if not enters:
			OS.delay_usec(200)
			continue
		_stage.call(&"tick_for", 30)
		_thread_calls[index] += 1
		_gate.lock()
		_inside -= 1
		_gate.unlock()


func _count_inside() -> int:
	_gate.lock()
	var count := _inside
	_gate.unlock()
	return count


func _reload_under_threads(build: String) -> void:
	_gate.lock()
	_is_gate_open = false
	_gate.unlock()
	# The number of threads that will call, read first, and then how many of them have arrived.
	while _count_inside() != int(_stage.call(&"caller_count")):
		OS.delay_usec(100)
	_interrupted += _count_inside()
	_reload(build)
	while _count_inside() > 0:
		OS.delay_usec(100)
	_stage.call(&"forget_callers")
	_gate.lock()
	_is_gate_open = true
	_gate.unlock()


func _run(rounds: int) -> void:
	OS.add_logger(_log)
	while EditorInterface.get_resource_filesystem().is_scanning():
		await get_tree().process_frame
	await _run_rounds(rounds)
	# A script error ends `_run_rounds` early, with its threads still running.
	_expect(_is_finished, "the checks ran to their end")
	_stop_all_threads()
	print("GDBLOOD_RELOAD_%s: %d checks passed, %d failed, %d reloads" % [
			"OK" if _failures == 0 else "FAILED", _passed, _failures, rounds])
	OS.remove_logger(_log)
	get_tree().quit(0 if _failures == 0 else 1)


func _run_rounds(rounds: int) -> void:
	EditorInterface.open_scene_from_path(OLD_PANEL_SCENE)
	await get_tree().process_frame
	var old_panel := EditorInterface.get_edited_scene_root()
	_expect_equal(old_panel.get_class(), "ReloadOldPanel", "class that the next build lacks")
	EditorInterface.open_scene_from_path(SCENE)
	await get_tree().process_frame
	_stage = EditorInterface.get_edited_scene_root().get_node(^"Stage")
	_expect_equal(_stage.get_class(), "ReloadStage", "class in the open scene")
	EditorInterface.save_scene()
	var saved := FileAccess.get_file_as_string(SCENE)
	_expect(saved.contains("speed = 2.5"), "the scene has the exported value: " + saved)
	_stage.call(&"fill")
	# What the error leaves must not keep the value from the next build.
	_stage.call(&"misread_league")
	(_stage.get_child(1) as Timer).start()
	# A handler in GDScript, on a signal whose arguments change in the next build.
	_stage.connect(&"stage_moved", _on_stage_moved)
	_log.take()

	_check_state("Sam", "false 42 'gone'", "1998")
	_check_refused_build(old_panel)
	_check_fields_of_renamed_class()
	var loose := await _edit_plain_objects()
	_check_class_that_becomes_tool(loose)
	var tool_panel := await _delete_from_old_panel(old_panel)

	_reload("after")
	_expect_messages([
		"Reload: the saved value of `ReloadStage.other_mode` does not fit the field",
		"Reload: the saved value of `ReloadStage.retyped` does not fit the field",
		"Reload: `Pick` has no field `scout` any more, and its value is dropped (2 times)",
		"Reload: `ReloadStage` has no field `removed` any more",
		"Reload: `Row` has no field `coach` any more, and its value is dropped (2 times)",
		"Reload: the saved value of `Table.season` does not fit the field",
		"Reload: `ReloadStage` has no field `title` any more",
		"Reload: `Nest.inner` starts from its default: a value of its type cannot be saved",
		GONE % ["ReloadOldPanel", "ReloadOldPanel"], GONE % ["ReloadQuietPanel", "ReloadQuietPanel"],
		GONE % ["ReloadBox", "ReloadBox"], DROPPED % ["hp", "hp"], DROPPED % ["boxes", "boxes"],
		"Reload: `ReloadPlain.mana` has another type now",
		GONE % ["ReloadQuietNote", "ReloadQuietNote"], GONE % ["ReloadDeepNote", "ReloadDeepNote"],
		GONE % ["ReloadLostBoard", "ReloadLostBoard"],
	], "first reload")
	_check_state("new unknown", "true default", "none")
	_check_members("after", "before", "new_answer", "ReloadNewPanel", "ReloadOldPanel")
	_expect_equal(_stage.get(&"lives"), 5, "an exported field nobody set has the new default")
	_expect_equal(_stage.call(&"changed", 1.5, 2), 3.0, "a method with new arguments")
	EditorInterface.save_scene()
	_expect_equal(FileAccess.get_file_as_string(SCENE), saved, "scene saved after a reload")

	await _check_stand_ins(old_panel, tool_panel)
	await _check_plain_objects(loose)

	# The value came with the reload.
	_stage.call(&"misread_league")
	_reload("before")
	_log.take()
	_check_returned_classes(old_panel, tool_panel)
	_expect_equal([loose.get(&"hp"), (loose.get(&"boxes") as Array).size(), loose.get(&"kept")], [9, 1, 5], "fields that are back")
	loose.free()
	_check_state("", "true 0 ''", "0")
	_check_members("before", "after", "old_answer", "ReloadOldPanel", "ReloadNewPanel")
	_expect_equal(_stage.call(&"changed", 4), 4, "a method with its old arguments")
	EditorInterface.save_scene()
	_expect_equal(FileAccess.get_file_as_string(SCENE), saved, "scene saved after two reloads")
	await _check_bad_libraries()
	_check_edits()
	await _check_jobs()
	_check_deep_state()
	await _check_waiting_changes()

	for i in THREADS:
		var thread := Thread.new()
		thread.start(_call_from_thread.bind(i))
		_threads.append(thread)
	_make_recipes()
	# Their `changed` runs again by itself after a reload, once each, with nothing that it showed before.
	var boards: Array[Node] = []
	for i in 5:
		boards.append(ClassDB.instantiate(&"ReloadBoard"))
		add_child(boards[i])
	await get_tree().process_frame
	for i in rounds:
		var before: PackedInt64Array = _stage.call(&"counts")
		for board in boards:
			board.set_meta(&"shown", "")
			# What is not shown yet is shown after the reload.
			board.call(&"add", 1)
		_reload_under_threads("after" if _build == "before" else "before")
		_expect_equal(_stage.get_class(), "ReloadStage", "class after a reload")
		_expect_equal(_stage.call(&"build"), _build, "build after a reload")
		_check_state("" if _build == "before" else "new unknown", "true 0 ''" if _build == "before" else "true default", "0" if _build == "before" else "none")
		var kept: PackedInt64Array = _stage.call(&"counts")
		_expect(kept[0] >= before[0] and kept[3] >= before[3], "counters go on: %s, %s" % [before, kept])
		_expect_equal(kept[5], before[5] + 1, "notifications that the extension was reloaded")
		(_stage.get_child(0) as Button).pressed.emit()
		_expect_equal(_stage.call(&"take_heard"), PackedStringArray([_build + " bound value"]), "a connected signal")
		_stage.call(&"queue_redraw")
		for frame in 8:
			await get_tree().process_frame
		_check_recipes()
		for board in boards:
			_expect_equal(board.get_meta(&"shown"), "%s nothing to %d;" % [_build, 2 * i + 1], "what `changed` shows after a reload")
			board.call(&"add", 1)
		await get_tree().process_frame
		for board in boards:
			_expect(board.get_meta(&"shown").ends_with(";%s %d to %d;" % [_build, 2 * i + 1, 2 * i + 2]), "after a rule `changed` showed %s" % board.get_meta(&"shown"))
	for board in boards:
		board.free()
	_recipes.clear()
	_stop_all_threads()
	var counts: PackedInt64Array = _stage.call(&"counts")
	for i in counts.size():
		_expect(counts[i] > 0, "%s has been called" % ["ticks", "draws", "frames", "wakeups", "tween", "reloads"][i])
	_expect(_interrupted > rounds, "reloads came into calls from threads: %d" % _interrupted)
	print("calls from threads: ", _thread_calls, ", ", _interrupted, " in progress at a reload, counted by the object: ", counts)
	var others: Array[String] = []
	for message in _log.take():
		if not (_is_from_thread(message) or message.begins_with("Reload: ")):
			others.append(message)
	_expect_equal(others, [] as Array[String], "messages of all rounds")
	if _build == "before":
		_reload("after")
	old_panel.set(&"caption", "has no place")
	_log.take()
	_reload("changed")
	var messages := "\n".join(_log.take())
	_expect(messages.contains("Reload: `ReloadOldPanel` has no field `caption` any more, and its value is dropped"),
			"a class that is back without a field says so: " + messages)
	_is_finished = true


# Jobs of the old build are stopped, and the object hears of each before the new build takes over. Some still wait for
# their turn. It does not hear of the first, whose field gets another.
func _check_jobs() -> void:
	for build: String in ["after", "before"]:
		_stage.call(&"take_heard")
		_stage.call(&"begin_job")
		for i in 16:
			_stage.call(&"begin_job_apart")
		_stage.call(&"begin_job")
		# The last one runs beside the usual sixteen.
		while _stage.call(&"job_progress") == 0.0:
			await get_tree().process_frame
		for i in 3:
			_stage.call(&"begin_job_apart")
		_reload(build)
		var old := "before" if build == "after" else "after"
		var cancelled: PackedStringArray = []
		cancelled.resize(20)
		cancelled.fill(old + " cancelled")
		_expect_equal(_stage.call(&"take_heard"), cancelled, "jobs that a reload came into")
		_expect_equal(_stage.call(&"job_progress"), 0.0, "the new build has no job")
		# Steps that wait go on in the new build.
		_stage.call(&"begin_steps")
		_reload(old)
		await get_tree().process_frame
		_reload(build)
		_stage.emit_signal(&"renamed")
		_expect_equal(_stage.call(&"take_heard"), PackedStringArray([build + " step 0", old + " step 1", build + " step 2"]),
				"steps that two reloads came into")
	_log.take()


func _stop_all_threads() -> void:
	_stop_threads = true
	for thread in _threads:
		thread.wait_to_finish()
	_threads.clear()


func _on_stage_moved(_x: int) -> void:
	pass


# Everything `fill` put in the state that both builds have a place for.
func _check_state(changed: String, rest: String, season: String) -> void:
	var lines: PackedStringArray = _stage.call(&"describe")
	_expect_equal(lines, PackedStringArray([
		"picks 2 first 0.5 second 1.5",
		"scores 21 17",
		"mode running since 9 for kickoff not running, scored 3 by goal",
		"player Kim true",
		"pair 4 four grid 123 at 3.0 4.0 small 200",
		"changed %s %s" % ["'%s'" % changed if _build == "before" else changed, rest],
		"tree root(left(leaf()) right())",
		"styles 7 9",
		"child Press",
		"scene Kept" if _build == "before" else "scene Kept Added",
		"friend Fran",
		"recipe 12",
		"league Lee true",
		"table United 61 [won,lost 3,drawn 2 late] 1.75 4000000000 (Rovers 2 [] 0.0 0 ()) place 1 true 250 0.5 season " + season,
		"lists [61, 62, 63] changed ",
		"hook tick 1 true",
	]), "state in build `%s`" % _build)
	_expect_equal(_stage.get(&"speed"), 2.5, "exported value in build `%s`" % _build)


# Pairs, the first of which knows the second and keeps it alive.
func _make_recipes() -> void:
	var count := 1000
	if OS.has_environment("GDBLOOD_RELOAD_OBJECTS"):
		count = OS.get_environment("GDBLOOD_RELOAD_OBJECTS").to_int()
	for i in count:
		var second: RefCounted = ClassDB.instantiate(&"ReloadRecipe")
		second.call(&"plan", i, null)
		_recipes.append(ClassDB.instantiate(&"ReloadRecipe"))
		_recipes[i].call(&"plan", 2 * i, second)


func _check_recipes() -> void:
	_served += 1
	var wrong := 0
	for i in _recipes.size():
		wrong += int(_recipes[i].call(&"serve_both") != 3 * i + _served)
	_expect_equal(wrong, 0, "pairs of objects that a reload mixed up")


func _check_members(present: String, absent: String, panel_method: StringName,
		new_class: StringName, old_class: StringName) -> void:
	_expect_equal(_stage.call("answer_" + present), _build, "a method of this build")
	_expect(not _stage.has_method("answer_" + absent), "method `answer_%s` is gone" % absent)
	_expect(_stage.has_signal("only_" + present), "signal `only_%s`" % present)
	_expect(not _stage.has_signal("only_" + absent), "signal `only_%s` is gone" % absent)
	_expect(not ClassDB.class_has_method(old_class, &"old_answer") and ClassDB.class_exists(old_class),
			"something stands in for class `%s`" % old_class)
	var stand_in: Object = ClassDB.instantiate(old_class)
	_expect(stand_in.get_class() == old_class and not (stand_in.has_method(&"old_answer") or stand_in.has_method(&"new_answer")),
			"what stands in for `%s` runs nothing" % old_class)
	stand_in.free()
	var panel: Object = ClassDB.instantiate(new_class)
	_expect_equal(panel.call(panel_method), _build, "a class of this build")
	panel.free()


# The build in use goes on when the file at its path cannot replace it.
func _check_bad_libraries() -> void:
	_expect_equal(GDExtensionManager.reload_extension(EXTENSION), GDExtensionManager.LOAD_STATUS_OK, "reload of the same file")
	_log.take()
	_check_state("", "true 0 ''", "0")
	var file := FileAccess.open(LIBRARY + ".next", FileAccess.WRITE)
	file.store_string("not a library")
	file.close()
	DirAccess.rename_absolute(LIBRARY + ".next", LIBRARY)
	_expect_equal(GDExtensionManager.reload_extension(EXTENSION), GDExtensionManager.LOAD_STATUS_OK, "reload of a broken file")
	_expect(_log.take()[0].contains("The new build does not load, so the old one keeps running"), "report of a broken file")
	_check_state("", "true 0 ''", "0")
	await get_tree().process_frame


# The state crosses as the last edit that ended left it. A reload waits up to a second for one that runs.
func _check_edits() -> void:
	var others: Array[Node] = []
	for i in 5:
		others.append(ClassDB.instantiate(&"ReloadStage"))
		others[i].call(&"tick", 7)
	others[3].call(&"trap_in_edit", false)
	others[4].call(&"trap_in_edit", true)
	var threads: Array[Thread] = []
	for i in 3:
		var thread := Thread.new()
		thread.start(others[i].call.bind(&"edit_slowly", 4000 if i == 2 else 700, i == 1))
		threads.append(thread)
	OS.delay_msec(200)
	_log.take()
	_reload("after")
	var ticks: Array[int] = []
	for other in others:
		ticks.append(other.call(&"counts")[0])
	_expect_equal(ticks, [1000007, 1000007, 7, 7, 0] as Array[int], "edits that a reload came into")
	var messages := "\n".join(_log.take())
	_expect(messages.contains("Reload: an `edit` of a `ReloadStage` was still running, and what it changes is lost"),
			"report of the edit that took too long: " + messages)
	for thread in threads:
		thread.wait_to_finish()
	for other in others:
		_expect_equal(other.call(&"tick", 0), other.call(&"counts")[0], "an object after its edit ended in the old build")
		other.free()
	_reload("before")
	_log.take()


# A `changed` that still waits when a reload comes runs once after it, whatever becomes of the build and of the class.
func _check_waiting_changes() -> void:
	var boards: Array[Node] = []
	for name: StringName in [&"ReloadBoard", &"ReloadLostBoard", &"ReloadBareBoard"]:
		boards.append(ClassDB.instantiate(name))
		add_child(boards[-1])
	# What makes the build `renamed` try every saved state, and be refused.
	var shelf: Node = ClassDB.instantiate(&"ReloadShelf")
	shelf.call(&"hide", ClassDB.instantiate(&"ReloadBook"))
	await _expect_shown_by(boards, ["before nothing to 0;", "before nothing to 0;", "before nothing to 0;"], "at first")
	var score := 0
	for build: String in ["refused", "renamed", "before"]:
		for board in boards:
			board.call(&"add", 1)
		score += 1
		_replace_library(build)
		GDExtensionManager.reload_extension(EXTENSION)
		var shown := "before nothing to %d;" % score
		await _expect_shown_by(boards, [shown, shown, shown], "after the build `%s`, which left the old one running" % build)
		for board in boards:
			board.call(&"add", 1)
		score += 1
		shown = "before %d to %d;" % [score - 1, score]
		await _expect_shown_by(boards, [shown, shown, shown], "after a change that followed the build `%s`" % build)
	shelf.free()
	for board in boards:
		board.call(&"add", 1)
	_reload("after")
	await _expect_shown_by(boards, ["after nothing to 7;", "", "after nothing to no field;"], "without a class and a field")
	boards[0].call(&"add", 1)
	_reload("before")
	await _expect_shown_by(boards, ["before nothing to 8;", "before nothing to 7;", "before nothing to 0;"], "with both again")
	# The state also holds a table of the rules, whose package compares it without the engine.
	boards[0].call(&"mark", 7)
	await _expect_shown_by(boards, ["before 8 to 8;", "", ""], "after a change in what the rules keep")
	boards[0].call(&"mark", 7)
	await _expect_shown_by(boards, ["", "", ""], "after a rule that changed nothing")
	for board in boards:
		board.free()
	_log.take()


func _expect_shown_by(boards: Array[Node], expected: Array, when: String) -> void:
	for frame in 3:
		await get_tree().process_frame
	_expect_equal(boards.map(func(board: Node) -> String: return board.get_meta(&"shown", "")), expected, "what `changed` showed " + when)
	for board in boards:
		board.set_meta(&"shown", "")


# Saving stops where Godot would refuse the value, long before the stack is full.
func _check_deep_state() -> void:
	var chains: Array[Node] = []
	for links: int in [20, 10000]:
		chains.append(ClassDB.instantiate(&"ReloadChain"))
		chains[-1].call(&"grow", links)
	_log.take()
	_reload("after")
	var messages := "\n".join(_log.take())
	_expect(messages.contains("`ReloadChain.chain` is nested over 100 deep, and a reload loses what is deeper"), "report of a deep state: " + messages)
	_expect(messages.contains("`Vine.vines` starts empty"), "report of an enum that is too deep: " + messages)
	_expect_equal(chains[0].call(&"count_leaves"), 20, "an enum that contains itself")
	_expect_equal(chains[1].call(&"count_leaves"), 50, "the upper levels of an enum that is too deep")
	_expect_equal(chains[0].call(&"get_numbers"), PackedInt64Array([20, 19]), "structs that contain each other")
	_expect_equal(chains[1].call(&"get_numbers"), PackedInt64Array([10000, 9999]), "what is not too deep")
	for chain in chains:
		chain.free()
	_reload("before")
	_log.take()


# A build waits if not even a stand-in would keep the values of a class that it lacks.
func _check_refused_build(old_panel: Node) -> void:
	_replace_library("refused")
	GDExtensionManager.reload_extension(EXTENSION)
	_expect_messages([
		"Reload: `ReloadOldPanel` extends `Button` in the new build and `Panel` in the old one",
		"Reload: the new build has no class `ReloadListedPanel`, and the values that its `_get_property_list` names would be lost",
		"The new build does not start, so the old one keeps running",
		"Reload: `Nest.inner` starts from its default",
	], "reload that cannot keep every value")
	_check_state("Sam", "false 42 'gone'", "1998")
	_expect_equal(old_panel.call(&"old_answer"), "before", "a method of the class that stays")


# A stand-in would keep the books, but not the fields of the shelf, which are of the class with the new name.
func _check_fields_of_renamed_class() -> void:
	var shelf: Node = ClassDB.instantiate(&"ReloadShelf")
	var book: Resource = ClassDB.instantiate(&"ReloadBook")
	book.set(&"title", "kept")
	shelf.set(&"books", _typed_books([book]))
	shelf.set(&"by_title", _books_by_title(book))
	shelf.set(&"best", book)
	shelf.call(&"hide", book)
	_log.take()
	_replace_library("renamed")
	GDExtensionManager.reload_extension(EXTENSION)
	var lost: Array[String] = []
	for field: String in ["books", "by_title", "best", "hidden"]:
		lost.append("Reload: `ReloadShelf.%s` holds a `ReloadBook`, a class that the new build does not have" % field)
	lost.append("The new build does not start, so the old one keeps running")
	lost.append("Reload: `Nest.inner` starts from its default")
	_expect_messages(lost, "reload that would empty the fields of a class")
	_expect_equal([shelf.get(&"books"), shelf.get(&"by_title"), shelf.get(&"best"), shelf.call(&"count_hidden")],
			[[book], {"kept": book}, book, 1], "the fields that hold the class with the old name")
	_check_state("Sam", "false 42 'gone'", "1998")
	shelf.free()


# The editor holds their values in Godot's placeholders. One is only held by this script, as Undo would.
func _edit_plain_objects() -> Node:
	EditorInterface.open_scene_from_path(PLAIN_SCENE)
	await get_tree().process_frame
	var box: Resource = ClassDB.instantiate(&"ReloadBox")
	box.set(&"title", "in a list")
	var loose: Node = ClassDB.instantiate(&"ReloadPlain")
	var hp := 8
	for plain: Node in [EditorInterface.get_edited_scene_root(), loose]:
		plain.set(&"kept", 5)
		plain.set(&"hp", hp)
		plain.set(&"mana", 4)
		plain.set(&"boxes", Array([box], TYPE_OBJECT, &"ReloadBox", null))
		hp += 1
	EditorInterface.open_scene_from_path(SCENE)
	await get_tree().process_frame
	_log.take()
	return loose


func _check_class_that_becomes_tool(loose: Node) -> void:
	_replace_library("tool")
	GDExtensionManager.reload_extension(EXTENSION)
	_expect_messages([
		"Reload: `ReloadPlain` runs in the editor in the new build, as `@tool`",
		"Reload: `ReloadBox` runs in the editor in the new build, as `@tool`",
		"The new build does not start, so the old one keeps running",
		"Reload: `Nest.inner` starts from its default",
	], "reload with a class that becomes a tool")
	_expect_equal(loose.get(&"hp"), 9, "a value of the class that would become a tool")


# Without the fields and the class of the list, a saved scene still has all of it.
func _check_plain_objects(loose: Node) -> void:
	_expect_equal([loose.get(&"hp"), loose.get(&"kept"), (loose.get(&"boxes") as Array)[0].get(&"title")], [9, 5, "in a list"],
			"values that no field of the new build has")
	for property in loose.get_property_list():
		_expect(property.name != "hp" or not property.usage & PROPERTY_USAGE_EDITOR, "the inspector does not show a field that is gone")
	EditorInterface.open_scene_from_path(PLAIN_SCENE)
	await get_tree().process_frame
	EditorInterface.save_scene()
	var saved := FileAccess.get_file_as_string(PLAIN_SCENE)
	for part: String in ["kept = 5", "hp = 8", "mana = 4", "boxes = Array[ReloadBox]([SubResource(", "title = \"in a list\""]:
		_expect(saved.contains(part), "the scene keeps `%s`: %s" % [part, saved])
	_expect(saved.count("hp =") == 1 and saved.count("boxes =") == 1, "an untouched object has nothing to save: " + saved)
	EditorInterface.open_scene_from_path(SCENE)
	await get_tree().process_frame
	_expect_messages([], "work without the fields")


func _typed_books(books: Array) -> Array:
	return Array(books, TYPE_OBJECT, &"ReloadBook", null)


func _books_by_title(book: Resource) -> Dictionary:
	return Dictionary({"kept": book}, TYPE_STRING, &"", null, TYPE_OBJECT, &"ReloadBook", null)


# Leaves objects of classes that the next build lacks where only Undo holds them.
func _delete_from_old_panel(old_panel: Node) -> Node:
	EditorInterface.open_scene_from_path(OLD_PANEL_SCENE)
	await get_tree().process_frame
	old_panel.call(&"visit")
	var tool_panel: Node = ClassDB.instantiate(&"ReloadOldPanel")
	tool_panel.name = "Tool"
	tool_panel.set(&"caption", "kept by Undo")
	tool_panel.call(&"visit")
	tool_panel.call(&"visit")
	old_panel.add_child(tool_panel)
	tool_panel.owner = old_panel
	var undo := get_undo_redo()
	undo.create_action("Delete and clear", UndoRedo.MERGE_DISABLE, old_panel)
	for node: Node in [old_panel.get_node(^"Quiet"), tool_panel]:
		undo.add_do_method(old_panel, "remove_child", node)
		undo.add_undo_method(old_panel, "add_child", node)
		undo.add_undo_property(node, "owner", old_panel)
		undo.add_undo_reference(node)
	undo.add_do_property(old_panel, "metadata/holder", null)
	undo.add_undo_property(old_panel, "metadata/holder", old_panel.get_meta(&"holder"))
	undo.commit_action()
	EditorInterface.open_scene_from_path(SCENE)
	await get_tree().process_frame
	_log.take()
	return tool_panel


# Everything is as before for the author: Undo, saving, and opening the scene again.
func _check_stand_ins(old_panel: Node, tool_panel: Node) -> void:
	EditorInterface.open_scene_from_path(OLD_PANEL_SCENE)
	await get_tree().process_frame
	_expect_equal(old_panel.get_class(), "ReloadOldPanel", "class of an open object")
	_expect_equal(old_panel.get(&"caption"), "written by the author", "value of an open object")
	_expect(not old_panel.has_method(&"old_answer"), "its methods are gone")
	var undo := get_undo_redo()
	undo.get_history_undo_redo(undo.get_object_history_id(old_panel)).undo()
	await get_tree().process_frame
	EditorInterface.save_scene()
	var panel_scene := FileAccess.get_file_as_string(OLD_PANEL_SCENE)
	for part: String in ["ReloadOldPanel", "written by the author", "kept by Undo", "ReloadQuietPanel", "kept by the editor",
			"ReloadQuietNote", "kept in a resource", "ReloadDeepNote", "kept in a list of a resource",
			"notes = Array[ReloadQuietNote]([SubResource(", "[connection signal=\"opened\""]:
		_expect(panel_scene.contains(part), "the scene of the panel keeps `%s`: %s" % [part, panel_scene])
	var again: Node = (ResourceLoader.load(OLD_PANEL_SCENE, "", ResourceLoader.CACHE_MODE_IGNORE_DEEP) as PackedScene).instantiate(
			PackedScene.GEN_EDIT_STATE_INSTANCE)
	_expect_equal(again.get(&"caption"), "written by the author", "value in a scene opened without the class")
	_expect_equal((again.get_node(^"Quiet").get(&"notes") as Array).map(func(note: Resource) -> String: return note.get(&"words")),
			["kept in a resource"], "typed list in a scene opened without the class")
	again.free()
	old_panel.set(&"caption", "written without the class")
	tool_panel.set(&"caption", "")
	_expect_equal(tool_panel.get(&"caption"), "", "a value set back to its default")
	EditorInterface.open_scene_from_path(SCENE)
	await get_tree().process_frame
	# Without a screen, Godot has no picture for the thumbnail of a scene. Two were saved since the reload.
	_expect_messages([NO_THUMBNAIL, NO_THUMBNAIL], "work without the classes")


func _check_returned_classes(old_panel: Node, tool_panel: Node) -> void:
	_expect_equal(old_panel.call(&"old_answer"), "before", "a method of a class that is back")
	_expect_equal(old_panel.get(&"caption"), "written without the class", "value of a class that is back")
	_expect_equal(tool_panel.get(&"caption"), "", "default value of a class that is back")
	_expect_equal([old_panel.call(&"visit"), tool_panel.call(&"visit")], [2, 3], "state of a class that is back")
	_expect_equal((old_panel.get_node(^"Quiet").get(&"notes") as Array).size(), 1, "typed list of a class that is back")
