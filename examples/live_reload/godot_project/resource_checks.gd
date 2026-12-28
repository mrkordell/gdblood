extends SceneTree

# Plays the part of `gdblood watch` for the game it runs in: changes resource files, reads what the game says about
# them and checks the resources that it holds.

const TUNING := "res://tuning.tres"
const BOX := "res://box.tres"

class GameLog extends Logger:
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


var _log := GameLog.new()
var _passed := 0
var _failures := 0
var _is_finished := false


func _initialize() -> void:
	_run.call_deferred()


func _expect(condition: bool, message: String) -> void:
	if condition:
		_passed += 1
	else:
		_failures += 1
		print("GDBLOOD_RESOURCES_FAIL: ", message)


func _expect_equal(actual: Variant, expected: Variant, message: String) -> void:
	_expect(actual == expected, "%s: expected %s, got %s" % [message, expected, actual])


func _run() -> void:
	OS.add_logger(_log)
	await _check_all()
	_expect(_is_finished, "the checks ran to their end")
	OS.remove_logger(_log)
	print("GDBLOOD_RESOURCES_%s: %d checks passed, %d failed" % ["OK" if _failures == 0 else "FAILED", _passed, _failures])
	quit(0 if _failures == 0 else 1)


func _check_all() -> void:
	_expect(not OS.has_environment("GDBLOOD_LIVE"), "a second game that this one starts leaves its answers alone")
	_write(OS.get_environment("GDBLOOD_ANSWERS") + "-files", TUNING + "\n" + BOX + "\n")
	await _check_resources()
	await _check_unfinished_files()
	_is_finished = true


func _write(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()


# Changes files as `gdblood watch` tells the game that they have changed.
func _change(texts: Dictionary[String, String]) -> String:
	var answer_path := OS.get_environment("GDBLOOD_ANSWERS")
	var lines := ""
	for path: String in texts:
		_write(path, texts[path])
		lines += path + "\n"
	DirAccess.remove_absolute(answer_path)
	_write(answer_path + ".list", lines)
	DirAccess.rename_absolute(answer_path + ".list", answer_path + "-resources")
	var end := Time.get_ticks_msec() + 20000
	while not FileAccess.file_exists(answer_path) and Time.get_ticks_msec() < end:
		await process_frame
	return FileAccess.get_file_as_string(answer_path).strip_edges().split(" ", true, 1)[-1]


func _tuning(lines: String, colors := "", colors_class := "GradientTexture1D") -> String:
	return """[gd_resource type="ReloadTuning" load_steps=2 format=3]
[sub_resource type="%s" id="colors"]
%s
[resource]
%s
metadata/colors = SubResource("colors")
metadata/list = [SubResource("colors"), 5]
""" % [colors_class, colors, lines]


# A loaded resource takes what changed in its file, and everything that holds it sees that.
func _check_resources() -> void:
	_log.take()
	_write(TUNING, "")
	_expect_equal(await _change({TUNING: _tuning('speed = 3.5\nnames = ["a", "b"]', "width = 7")}), "live 0", "a file nobody has loaded")
	await _wait_for_looks()
	var tuning: Resource = load(TUNING)
	await _wait_for_looks()
	var colors: GradientTexture1D = tuning.get_meta(&"colors")
	_expect_equal(tuning.call(&"use_speed"), 3.5, "the first value")
	var changes := [0]
	tuning.changed.connect(func() -> void: changes[0] += 1)

	_expect_equal(await _change({TUNING: _tuning('speed = 9.25\nnames = ["c"]', "width = 9")}), "live 1", "a changed file")
	_expect_equal(tuning.call(&"use_speed"), 9.25, "the changed value")
	_expect_equal(tuning.get(&"names"), PackedStringArray(["c"]), "the changed list")
	_expect(tuning.get_meta(&"colors") == colors and tuning.get_meta(&"list")[0] == colors and colors.width == 9,
			"the resource inside it has changed too")
	_expect(changes[0] > 0, "the resource says that it changed")

	# What the game changed itself stays, unless the file has something new for it.
	tuning.set(&"names", PackedStringArray(["game"]))
	tuning.resource_name = "game"
	colors.use_hdr = true
	_expect_equal(await _change({TUNING: _tuning('speed = 2.0\nnames = ["c"]', "width = 11")}), "live 1", "a file that says something else")
	_expect_equal([tuning.call(&"use_speed"), tuning.get(&"names"), tuning.resource_name, colors.width, colors.use_hdr],
			[2.0, PackedStringArray(["game"]), "game", 11, true], "values of the game and of the file")

	# Godot leaves values out that are the default.
	_expect_equal(await _change({TUNING: _tuning("", "width = 11")}), "live 1", "a file with lines removed")
	_expect_equal(tuning.call(&"use_speed"), 1.0, "the default value")
	_expect_equal(tuning.get(&"names"), PackedStringArray(["default"]), "the default list")
	_expect_equal(tuning.call(&"use_count"), 4, "state that is not in the file")
	_expect_equal(_log.take(), PackedStringArray(), "messages about resources")

	var whole := FileAccess.get_file_as_string(TUNING)
	_expect_equal(await _change({TUNING: whole.replace("[resource]", "[resource]\nspeed = = 5")}), "unread " + TUNING, "a file with a mistake")
	_expect_equal(tuning.call(&"use_speed"), 1.0, "the value from before the mistake")
	_write(TUNING, whole)
	_log.take()

	# What a resource that others hold cannot become. The game starts again then, and has not been touched.
	_expect_equal(await _change({TUNING: _tuning("speed = 8.0", "width = 9", "GradientTexture2D")}),
			"restart `metadata/colors` in res://tuning.tres was a GradientTexture1D and is a GradientTexture2D now", "another class inside")
	_write(TUNING, whole)
	_expect_equal(await _change({TUNING: whole.replace('SubResource("colors"), 5', "5")}),
			"restart `metadata/list` in res://tuning.tres holds other resources now", "a resource inside that is gone")
	_write(TUNING, whole)
	_expect_equal(await _change({TUNING: "[gd_resource type=\"StyleBoxLine\" format=3]\n[resource]\nthickness = 7\n"}),
			"restart the resource in res://tuning.tres was a ReloadTuning and is a StyleBoxLine now", "another class")
	_write(TUNING, whole)
	_log.take()


# Godot takes a file that somebody is still writing. The game may have that when the file is whole.
func _check_unfinished_files() -> void:
	var whole := "[gd_resource type=\"StyleBoxFlat\" format=3]\n[resource]\nexpand_margin_left = 25.0\n"
	_write(BOX, whole)
	await _wait_for_looks()
	_write(BOX, whole.left(whole.find("5.0")))
	await _wait_for_looks()
	var box: StyleBoxFlat = load(BOX)
	_expect_equal(box.expand_margin_left, 2.0, "what Godot makes of half a file")
	await _wait_for_looks()
	_expect_equal(await _change({BOX: whole}), "live 1", "the whole file")
	_expect_equal(box.expand_margin_left, 25.0, "the value from the whole file")
	box = null

	# Between two looks nobody can tell which of the two the game has.
	await _wait_for_looks()
	_write(BOX, whole.left(whole.find("5.0")))
	box = load(BOX)
	_expect_equal(await _change({BOX: whole}), "restart the resource in res://box.tres changed while the game loaded it", "a file that was loaded at once")
	box = null

	await _wait_for_looks()
	var local := whole.replace("[resource]", "[resource]\nresource_local_to_scene = true")
	_write(BOX, local)
	await _wait_for_looks()
	box = load(BOX)
	await _wait_for_looks()
	_expect_equal(await _change({BOX: local.replace("25", "26")}), "restart the resource in res://box.tres is local to the scene, which has a copy", "a resource that scenes copy")
	_log.take()


func _wait_for_looks() -> void:
	# Not a timer, which counts a long first frame.
	var end := Time.get_ticks_msec() + 400
	while Time.get_ticks_msec() < end:
		await process_frame
