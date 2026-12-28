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
const THREADS := 4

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
	return message.contains("after it was freed")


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
	(_stage.get_child(1) as Timer).start()
	# A handler in GDScript, on a signal whose arguments change in the next build.
	_stage.connect(&"stage_moved", _on_stage_moved)
	_log.take()

	_check_state("Sam", "false 42 'gone'")
	await _check_missing_classes(old_panel)
	EditorInterface.close_scene()
	EditorInterface.open_scene_from_path(SCENE)
	await get_tree().process_frame
	_expect(not is_instance_valid(old_panel), "the scene of the panel is closed")
	_log.take()

	_reload("after")
	_expect_messages([
		"Reload: the saved value of `ReloadStage.other_mode` does not fit the field",
		"Reload: the saved value of `ReloadStage.retyped` does not fit the field",
		"Reload: `Pick` has no field `scout` any more, and its value is dropped (2 times)",
		"Reload: `ReloadStage` has no field `removed` any more",
		"Reload: `ReloadStage` has no field `title` any more",
		"Reload: `Nest.inner` starts from its default: a value of its type cannot be saved",
	], "first reload")
	_check_state("new unknown", "true default")
	_check_members("after", "before", "new_answer", "ReloadNewPanel", "ReloadOldPanel")
	_expect_equal(_stage.get(&"lives"), 5, "an exported field nobody set has the new default")
	_expect_equal(_stage.call(&"changed", 1.5, 2), 3.0, "a method with new arguments")
	EditorInterface.save_scene()
	_expect_equal(FileAccess.get_file_as_string(SCENE), saved, "scene saved after a reload")

	_reload("before")
	_log.take()
	_check_state("", "true 0 ''")
	_check_members("before", "after", "old_answer", "ReloadOldPanel", "ReloadNewPanel")
	_expect_equal(_stage.call(&"changed", 4), 4, "a method with its old arguments")
	EditorInterface.save_scene()
	_expect_equal(FileAccess.get_file_as_string(SCENE), saved, "scene saved after two reloads")
	await _check_bad_libraries()
	_check_edits()
	await _check_jobs()
	_check_deep_state()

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
		_check_state("" if _build == "before" else "new unknown", "true 0 ''" if _build == "before" else "true default")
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
	_is_finished = true


# Jobs of the old build are stopped, and the object hears of each before the new build takes over. Some still wait for
# their turn.
func _check_jobs() -> void:
	for build: String in ["after", "before"]:
		_stage.call(&"take_heard")
		_stage.call(&"begin_job")
		for i in 16:
			_stage.call(&"begin_job")
		# The last one runs beside the usual sixteen.
		while _stage.call(&"job_progress") == 0.0:
			await get_tree().process_frame
		for i in 3:
			_stage.call(&"begin_job")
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
func _check_state(changed: String, rest: String) -> void:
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
	_expect(not ClassDB.class_exists(old_class), "class `%s` is gone" % old_class)
	var panel: Object = ClassDB.instantiate(new_class)
	_expect_equal(panel.call(panel_method), _build, "a class of this build")
	panel.free()


# The build in use goes on when the file at its path cannot replace it.
func _check_bad_libraries() -> void:
	_expect_equal(GDExtensionManager.reload_extension(EXTENSION), GDExtensionManager.LOAD_STATUS_OK, "reload of the same file")
	_log.take()
	_check_state("", "true 0 ''")
	var file := FileAccess.open(LIBRARY + ".next", FileAccess.WRITE)
	file.store_string("not a library")
	file.close()
	DirAccess.rename_absolute(LIBRARY + ".next", LIBRARY)
	_expect_equal(GDExtensionManager.reload_extension(EXTENSION), GDExtensionManager.LOAD_STATUS_OK, "reload of a broken file")
	_expect(_log.take()[0].contains("The new build does not load, so the old one keeps running"), "report of a broken file")
	_check_state("", "true 0 ''")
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


# Saving a scene without the class of one of its objects would lose the object's values, so a build that
# lacks it waits. That goes for what is open, and for what only Undo still holds.
func _check_missing_classes(old_panel: Node) -> void:
	const LACKS := "Reload: the new build has no class `%s` that extends `%s`, %s"
	const IS_OPEN := "but an object of it is open"
	const MAY_BE_HELD := "and Undo may still hold an object of it"
	const GOES_ON := "The new build does not start, so the old one keeps running"
	const DROPPED := "Reload: `Nest.inner` starts from its default"
	_replace_library("lacking")
	GDExtensionManager.reload_extension(EXTENSION)
	_expect_messages([
		LACKS % ["ReloadOldPanel", "Panel", IS_OPEN], LACKS % ["ReloadQuietPanel", "Panel", IS_OPEN],
		LACKS % ["ReloadQuietNote", "Resource", IS_OPEN], LACKS % ["ReloadDeepNote", "Resource", IS_OPEN],
		GOES_ON, DROPPED,
	], "reload without the class of an open object")
	_check_state("Sam", "false 42 'gone'")
	_expect_equal(old_panel.get_class(), "ReloadOldPanel", "class of the open object")

	EditorInterface.open_scene_from_path(OLD_PANEL_SCENE)
	await get_tree().process_frame
	var tool_panel: Node = ClassDB.instantiate(&"ReloadOldPanel")
	tool_panel.name = "Tool"
	tool_panel.set(&"caption", "kept by Undo")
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
	_log.take()
	GDExtensionManager.reload_extension(EXTENSION)
	_expect_messages([
		# The panel itself, and the one that Undo holds.
		"to run the new build (", LACKS % ["ReloadQuietPanel", "Panel", MAY_BE_HELD],
		LACKS % ["ReloadQuietNote", "Resource", MAY_BE_HELD], LACKS % ["ReloadDeepNote", "Resource", MAY_BE_HELD],
		GOES_ON, DROPPED,
	], "reload without the class of an object that only Undo holds")
	undo.get_history_undo_redo(undo.get_object_history_id(old_panel)).undo()
	await get_tree().process_frame
	EditorInterface.save_scene()
	var panel_scene := FileAccess.get_file_as_string(OLD_PANEL_SCENE)
	for part: String in ["ReloadOldPanel", "written by the author", "kept by Undo", "ReloadQuietPanel", "kept by the editor",
			"ReloadQuietNote", "kept in a resource", "ReloadDeepNote", "kept in a list of a resource"]:
		_expect(panel_scene.contains(part), "the scene of the panel keeps `%s`: %s" % [part, panel_scene])
