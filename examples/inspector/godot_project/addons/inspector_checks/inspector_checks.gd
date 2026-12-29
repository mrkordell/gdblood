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
	_check_property_list()
	_check_editors()
	await _check_exported_values()
	await _check_dynamic_properties()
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
	if EditorInterface.get_open_scenes().has(SCENE):
		EditorInterface.close_scene()
		await get_tree().process_frame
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
	# The engine's class can hold an object that does not run, and the scene keeps it.
	var note: Resource = ClassDB.instantiate("Item")
	note.set("title", "Pinned")
	marker.set("pinned", note)
	saved = _save()
	_expect(saved.contains('type="Item"') and saved.contains('title = "Pinned"') and saved.contains("pinned = SubResource"),
			"a tool class keeps a resource that does not run: " + saved)
	marker.call("make_timer")
	_expect_errors(["`GameTimer` does not run in the editor. Mark it `/// @tool`"], "a tool class that needs one that does not run")
	var ran := _ran()
	_expect(ran.has("PreviewMarker._ready 8.0"), "a tool class runs: %s" % [ran])
	_expect(not "\n".join(ran).contains("GameTimer"), "nothing else runs: %s" % [ran])


# Name, type, class, hint, text of the hint.
const HERO_PROPERTIES := [
	["rarity", TYPE_INT, &"", PROPERTY_HINT_ENUM, "Common,Rare,Very Rare"],
	["rarities", TYPE_ARRAY, &"", PROPERTY_HINT_TYPE_STRING, "2/2:Common,Rare,Very Rare"],
	["weapon", TYPE_OBJECT, &"Item", PROPERTY_HINT_RESOURCE_TYPE, "Item"],
	["bag", TYPE_ARRAY, &"", PROPERTY_HINT_TYPE_STRING, "24/17:Item"],
	["icons", TYPE_ARRAY, &"", PROPERTY_HINT_TYPE_STRING, "24/17:Texture2D"],
	["goal", TYPE_OBJECT, &"Waypoint", PROPERTY_HINT_NODE_TYPE, "Waypoint"],
	["route", TYPE_ARRAY, &"", PROPERTY_HINT_TYPE_STRING, "24/34:Node2D"],
	["prices", TYPE_DICTIONARY, &"", PROPERTY_HINT_TYPE_STRING, "4:;2:"],
	["by_name", TYPE_DICTIONARY, &"", PROPERTY_HINT_TYPE_STRING, "4:;24/17:Item"],
	["Looks", TYPE_NIL, &"", PROPERTY_HINT_NONE, ""],
	["tint", TYPE_COLOR, &"", PROPERTY_HINT_COLOR_NO_ALPHA, ""],
	["story", TYPE_STRING, &"", PROPERTY_HINT_MULTILINE_TEXT, ""],
	["nickname", TYPE_STRING, &"", PROPERTY_HINT_PLACEHOLDER_TEXT, "Nobody"],
	["Files", TYPE_NIL, &"", PROPERTY_HINT_NONE, ""],
	["stats_file", TYPE_STRING, &"", PROPERTY_HINT_FILE, "*.json"],
	["voice_folder", TYPE_STRING, &"", PROPERTY_HINT_DIR, ""],
	["extra_files", TYPE_PACKED_STRING_ARRAY, &"", PROPERTY_HINT_TYPE_STRING, "4/13:"],
	["Fighting", TYPE_NIL, &"", PROPERTY_HINT_NONE, ""],
	["elements", TYPE_INT, &"", PROPERTY_HINT_FLAGS, "Fire,Water,Earth"],
	["hits", TYPE_INT, &"", PROPERTY_HINT_LAYERS_2D_PHYSICS, ""],
	["level", TYPE_INT, &"", PROPERTY_HINT_RANGE, "0,255"],
	["place", TYPE_INT, &"", PROPERTY_HINT_RANGE, "0,100,or_greater"],
	["odds", TYPE_PACKED_FLOAT64_ARRAY, &"", PROPERTY_HINT_TYPE_STRING, "3/1:0,1,0.05"],
	["focus", TYPE_INT, &"Control.FocusMode", PROPERTY_HINT_ENUM, "None:0,Click:1,All:2,Accessibility:3"],
	["grows", TYPE_INT, &"Control.SizeFlags", PROPERTY_HINT_FLAGS, "Fill:1,Expand:2,Expand Fill:3,Shrink Center:4,Shrink End:8"],
]


func _check_property_list() -> void:
	var listed := ClassDB.class_get_property_list("Hero", true).filter(
			func(p: Dictionary) -> bool: return p.name != "Hero")
	# The last has every key, too many to write down here.
	var hotkey: Dictionary = listed.pop_back()
	_expect_equal([hotkey.name, String(hotkey["class_name"]), hotkey.hint], ["hotkey", "Key", PROPERTY_HINT_ENUM], "a property for a key")
	_expect(",Space:32," in hotkey.hint_string and ",F1:4194332," in hotkey.hint_string, "the keys: " + hotkey.hint_string)
	_expect_equal(listed.size(), HERO_PROPERTIES.size(), "number of properties")
	for i in mini(listed.size(), HERO_PROPERTIES.size()):
		var p: Dictionary = listed[i]
		_expect_equal([p.name, p.type, StringName(p["class_name"]), p.hint, p.hint_string], HERO_PROPERTIES[i], "property %d" % i)
	_expect_equal(listed[9].usage, PROPERTY_USAGE_GROUP, "a group")
	_expect_equal(listed[13].usage, PROPERTY_USAGE_SUBGROUP, "a subgroup")
	_expect_equal(listed[-2].usage, PROPERTY_USAGE_DEFAULT | PROPERTY_USAGE_CLASS_IS_ENUM, "one of Godot's enums")
	_expect_equal(listed[-1].usage, PROPERTY_USAGE_DEFAULT | PROPERTY_USAGE_CLASS_IS_BITFIELD, "a list of Godot's flags")


# Which control the inspector makes for a property, and what the picker in it accepts.
func _check_editors() -> void:
	var hero: Object = ClassDB.instantiate("Hero")
	var expected := {
		"rarity": "EditorPropertyEnum", "rarities": "EditorPropertyArray", "weapon": "EditorPropertyResource",
		"bag": "EditorPropertyArray", "goal": "EditorPropertyNodePath", "prices": "EditorPropertyDictionary",
		"tint": "EditorPropertyColor", "story": "EditorPropertyMultilineText", "stats_file": "EditorPropertyPath",
		"voice_folder": "EditorPropertyPath", "elements": "EditorPropertyFlags", "hits": "EditorPropertyLayers",
		"level": "EditorPropertyInteger", "focus": "EditorPropertyEnum", "grows": "EditorPropertyFlags",
	}
	for p in hero.get_property_list():
		if not expected.has(p.name):
			continue
		var editor := EditorInspector.instantiate_property_editor(hero, p.type, p.name, p.hint, p.hint_string, p.usage)
		_expect_equal(editor.get_class(), expected[p.name], "the inspector's control for `%s`" % p.name)
		if p.name == "weapon":
			var picker: EditorResourcePicker = editor.find_children("*", "EditorResourcePicker", true, false)[0]
			_expect_equal(picker.base_type, "Item", "what the picker offers")
		editor.free()
	hero.free()


func _check_exported_values() -> void:
	var root := await _edit_new([&"Hero", &"Waypoint"])
	var hero := root.get_node(^"Hero")
	_expect_equal(hero.get("rarity"), 1, "the default of an enum")
	_expect_equal([hero.get("focus"), hero.get("grows"), hero.get("hotkey")], [Control.FOCUS_ALL, Control.SIZE_FILL, KEY_SPACE], "the defaults of Godot's enums")
	hero.set("hotkey", KEY_F1)
	hero.set("grows", Control.SIZE_EXPAND | Control.SIZE_SHRINK_END)
	_expect(not is_instance_valid(hero.get("goal")), "the default of an object is null")
	var sword: Resource = ClassDB.instantiate("Item")
	_expect_equal(sword.get("title"), "Item", "the default of a resource's field")
	sword.set("title", "Sword")
	sword.set("rarity", 2)
	hero.set("rarity", 2)
	hero.set("weapon", sword)
	var bag: Array = hero.get("bag")
	_expect(bag.is_typed() and bag.get_typed_class_name() == &"Item", "the list only takes an Item: %s" % bag.get_typed_class_name())
	bag = bag.duplicate()
	bag.append(sword)
	hero.set("bag", bag)
	hero.set("goal", root.get_node(^"Waypoint"))
	hero.set("route", [root.get_node(^"Waypoint")])
	hero.set("prices", {"rope": 3})
	hero.set("extra_files", PackedStringArray(["res://main.tscn"]))
	var saved := _save()
	for part in ['type="Item"', 'title = "Sword"', "rarity = 2", "Array[Item]([", 'goal = NodePath("../Waypoint")',
			'route = [NodePath("../Waypoint")]', '"rope": 3', 'PackedStringArray("res://main.tscn")']:
		_expect(saved.contains(part), "the scene has `%s`: %s" % [part, saved])
	EditorInterface.close_scene()
	await get_tree().process_frame
	hero = (await _open()).get_node(^"Hero")
	_expect_equal(hero.get("weapon").get("title"), "Sword", "a resource after opening the scene again")
	_expect_equal(hero.get("bag")[0], hero.get("weapon"), "the same resource in a list")
	_expect_equal(hero.get("goal"), hero.get_node(^"../Waypoint"), "a node after opening the scene again")
	GDExtensionManager.reload_extension(EXTENSION)
	_expect_equal(hero.get("bag")[0].get("title"), "Sword", "a list of resources after a reload")
	_expect_equal(hero.get("rarity"), 2, "an enum after a reload")
	_expect_equal([hero.get("hotkey"), hero.get("grows")], [KEY_F1, Control.SIZE_EXPAND | Control.SIZE_SHRINK_END], "Godot's enums after a reload")


func _check_dynamic_properties() -> void:
	var root := await _edit_new([&"Backpack"])
	var pack := root.get_node(^"Backpack")
	pack.set("slot_1", 5)
	var saved := _save()
	_expect(saved.contains("slot_1 = 5"), "the scene has a property that only `_get_property_list` names: " + saved)
	GDExtensionManager.reload_extension(EXTENSION)
	_expect_equal(pack.get("slot_1"), 5, "a dynamic property after a reload")
	_expect_equal(_save(), saved, "the scene saved after a reload")
	pack.set("is_locked", true)
	for p in pack.get_property_list():
		if p.name == "secret":
			_expect_equal(p.usage & PROPERTY_USAGE_EDITOR, 0, "a property that `_validate_property` hides")
	_expect_errors([], "dynamic properties")
