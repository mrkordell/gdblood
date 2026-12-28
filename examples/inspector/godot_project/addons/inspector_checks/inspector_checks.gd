@tool
extends EditorPlugin

# Runs inside the real editor when GDBLOOD_INSPECTOR is set: what the editor shows, saves and runs of a
# class written in Blood.

const SCENE := "res://edited.tscn"
const EXTENSION := "res://inspector.gdextension"

var _log := ErrorLog.new()
var _passed := 0
var _failures := 0
var _is_finished := false


func _enter_tree() -> void:
	if OS.has_environment("GDBLOOD_INSPECTOR"):
		_run.call_deferred()


func _expect(condition: bool, message: String) -> void:
	if condition:
		_passed += 1
	else:
		_failures += 1
		print("GDBLOOD_INSPECTOR_FAIL: ", message)


func _expect_equal(actual: Variant, expected: Variant, message: String) -> void:
	_expect(typeof(actual) == typeof(expected) and actual == expected, "%s: expected %s, got %s" % [message, expected, actual])


func _expect_errors(fragments: Array[String], during: String) -> void:
	var messages := _log.take()
	var matches := messages.size() == fragments.size()
	for i in mini(messages.size(), fragments.size()):
		matches = matches and messages[i].contains(fragments[i])
	_expect(matches, "%s: expected errors %s, got %s" % [during, fragments, messages])


func _run() -> void:
	while EditorInterface.get_resource_filesystem().is_scanning():
		await get_tree().process_frame
	OS.add_logger(_log)
	await _check_all()
	# A script error ends `_check_all` early.
	_expect(_is_finished, "the checks ran to their end")
	_expect_errors([], "checks without an error")
	OS.remove_logger(_log)
	print("GDBLOOD_INSPECTOR_EDITOR_%s: %d checks passed, %d failed" % ["OK" if _failures == 0 else "FAILED", _passed, _failures])
	get_tree().quit(0 if _failures == 0 else 1)


func _check_all() -> void:
	await _check_lifecycle()
	_is_finished = true


func _ran() -> PackedStringArray:
	return Engine.get_meta("blood_ran", PackedStringArray())


# Opens a new scene with one node of each class as its children.
func _edit_new(classes: Array[StringName]) -> Node:
	var root := Node2D.new()
	root.name = "Edited"
	for name in classes:
		var node: Node = ClassDB.instantiate(name)
		node.name = name
		root.add_child(node)
		node.owner = root
	var scene := PackedScene.new()
	scene.pack(root)
	ResourceSaver.save(scene, SCENE)
	root.free()
	return await _open()


func _open() -> Node:
	EditorInterface.open_scene_from_path(SCENE)
	for i in 3:
		await get_tree().process_frame
	return EditorInterface.get_edited_scene_root()


func _save() -> String:
	var before := _log.take()
	EditorInterface.save_scene()
	# Without a renderer Godot cannot draw the thumbnail of the scene.
	for message in _log.take():
		_expect(message == 'Parameter "t" is null.', "error while saving: " + message)
	_expect(before.is_empty(), "errors before saving: %s" % [before])
	return FileAccess.get_file_as_string(SCENE)


func _check_lifecycle() -> void:
	var root := await _edit_new([&"GameTimer", &"PreviewMarker"])
	var timer := root.get_node(^"GameTimer")
	_expect_equal(timer.get_class(), "GameTimer", "class of a node that does not run")
	_expect_equal(timer.get("title"), "Timer", "the default of a class that does not run")
	timer.set("seconds", 7.25)
	_expect_equal(timer.get("seconds"), 7.25, "a value the Inspector set")
	var saved := _save()
	_expect(saved.contains("seconds = 7.25") and not saved.contains("title"), "the scene has the changed value only: " + saved)
	GDExtensionManager.reload_extension(EXTENSION)
	_expect_equal(timer.get("seconds"), 7.25, "a value after a reload")
	_expect_equal(_save(), saved, "the scene saved after a reload")
	_expect_errors([], "a node that does not run")

	_expect_equal(timer.call("get_doubled"), null, "a method of a class that does not run")
	_expect_errors(["placeholder"], "a method of a class that does not run")
	var marker := root.get_node(^"PreviewMarker")
	marker.call("make_timer")
	_expect_errors(["`GameTimer` does not run in the editor. Mark it `/// @tool`"], "a tool class that needs one that does not run")
	var ran := _ran()
	_expect(ran.has("PreviewMarker._ready 8.0"), "a tool class runs: %s" % [ran])
	_expect(not "\n".join(ran).contains("GameTimer"), "nothing else runs: %s" % [ran])
