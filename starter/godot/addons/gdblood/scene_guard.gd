# Written by gdblood. It keeps this file up to date, so changes to it are lost.
@tool
extends ResourceFormatSaver
## Keeps the values in scenes and resources that the editor does not know.
##
## Godot puts a stand-in where it does not know a class, and saves the values that it holds. But it leaves out what refers to
## other objects: a node or a resource in a field, lists of nodes, and connections to signals of the class. A value whose
## field the class does not have is dropped as well. And Godot saves by itself before it plays. So while the editor runs
## without the library of the present source, this has Godot save such a file, and puts back what it dropped. Where that
## is not possible the file stays as it was, and what is in the editor goes into a file beside it. Godot does not get an
## error then: after one it goes on to its own saver, which would write the file without those values.

## The file stayed as it was, and `copy` has what is in the editor, or is empty if nothing could be written.
signal copied(path: String, copy: String, reason: String)
signal saved(path: String)
## The new file lacks values that the editor does not know. `original` still has them.
signal incomplete(path: String, original: String)

const SceneMerge := preload("scene_merge.gd")
const TEXTS: Array[String] = ["tscn", "tres"]
const BINARIES: Array[String] = ["scn", "res"]

const SIGN := "gdblood-scene-guard"

## Returns whether the editor runs another library than that of the present source. It takes a moment to find out.
var is_behind: Callable

var _is_looking := false
# While Godot's own savers have their turn.
var _is_passing := false
# The copies of this session by the files they belong to.
var _copies := {}
var _section := RegEx.create_from_string("(?m)^\\[(?:gd_scene|gd_resource|ext_resource|sub_resource|node)\\b.*? type=\"(\\w+)\"")
# For the files of one question.
var _answers := {}


func start() -> void:
	come_first()
	# After this signal Godot takes away every saver that is a script, at once or somewhat later.
	EditorInterface.get_resource_filesystem().script_classes_updated.connect(_come_back)


func stop() -> void:
	EditorInterface.get_resource_filesystem().script_classes_updated.disconnect(_come_back)
	if _is_asked():
		ResourceSaver.remove_resource_format_saver(self)


## Has Godot ask this before its own savers from now on.
func come_first() -> void:
	if not _is_asked():
		ResourceSaver.add_resource_format_saver(self, true)


func _come_back() -> void:
	(Engine.get_main_loop() as SceneTree).process_frame.connect(come_first, CONNECT_ONE_SHOT)


# Godot does not say which savers it has, but asks each of them this.
func _is_asked() -> bool:
	_is_looking = true
	var answers := ResourceSaver.get_recognized_extensions(Resource.new())
	_is_looking = false
	return SIGN in answers


func _get_recognized_extensions(_resource: Resource) -> PackedStringArray:
	return [SIGN] if _is_looking else []


func _recognize(_resource: Resource) -> bool:
	return not _is_passing


func _recognize_path(resource: Resource, path: String) -> bool:
	if not path.begins_with("res://") or path.begins_with("res://.godot/") or not path.get_extension() in TEXTS + BINARIES:
		return false
	_answers.clear()
	return _uses_blood(_original_of(resource, path))


# A scene that gets another name still has the old one here.
func _original_of(resource: Resource, path: String) -> String:
	if FileAccess.file_exists(path):
		return path
	var scene := EditorInterface.get_edited_scene_root()
	return scene.scene_file_path if resource is PackedScene and scene != null else ""


## Returns true when any node in `root`'s subtree is a `MissingNode` placeholder.
static func has_missing_nodes(root: Node) -> bool:
	if root == null:
		return false
	if root is MissingNode or root.get_class() == "MissingNode":
		return true
	for child in root.get_children():
		if has_missing_nodes(child):
			return true
	return false


static func _variant_has_missing(value: Variant, depth := 0) -> bool:
	if depth > 8 or value == null:
		return false
	if value is Object:
		var cls := (value as Object).get_class()
		if cls == "MissingResource" or cls == "MissingNode":
			return true
	elif value is Array:
		for item in value:
			if _variant_has_missing(item, depth + 1):
				return true
	elif value is Dictionary:
		for k in value:
			if _variant_has_missing(k, depth + 1) or _variant_has_missing(value[k], depth + 1):
				return true
	return false


## Returns true when `resource` itself contains `MissingNode` or `MissingResource` placeholders
## (e.g. a scene tab opened before the GDExtension loaded). Saving such a resource directly over
## an existing scene can strip Blood properties and connections even after the extension loads.
static func resource_has_missing(resource: Resource) -> bool:
	if resource == null:
		return false
	if resource is MissingResource or resource.get_class() == "MissingResource":
		return true
	if resource is PackedScene:
		var state: SceneState = (resource as PackedScene).get_state()
		if state == null:
			return false
		for i in state.get_node_count():
			if state.get_node_type(i) == "MissingNode":
				return true
			for j in state.get_node_property_count(i):
				if _variant_has_missing(state.get_node_property_value(i, j)):
					return true
	return false


static func _has_editor_node() -> bool:
	if not Engine.is_editor_hint():
		return false
	var loop := Engine.get_main_loop()
	if not (loop is SceneTree):
		return false
	var tree := loop as SceneTree
	if tree.root == null:
		return false
	for child: Node in tree.root.get_children():
		if child.get_class() == "EditorNode":
			return true
	return false


## Returns true when any currently open editor scene tab for `scene_path` still holds `MissingNode`
## placeholders (e.g. opened before GDExtension loaded and not yet reloaded).
static func has_open_missing_scene(scene_path: String) -> bool:
	if scene_path.is_empty() or not _has_editor_node():
		return false
	for root: Node in EditorInterface.get_open_scene_roots():
		if root != null and root.scene_file_path == scene_path and has_missing_nodes(root):
			return true
	return false


## Public check for whether `path` uses Blood/extension classes (directly or via dependencies).
func uses_blood(path: String) -> bool:
	_answers.clear()
	return _uses_blood(path)


func _save(resource: Resource, path: String, flags: int) -> Error:
	var original := _original_of(resource, path)
	var is_text := original.get_extension() in TEXTS
	var old := FileAccess.get_file_as_string(original) if is_text else ""
	var plain := _text_without_edits(original) if is_text else ""
	var has_missing := has_open_missing_scene(original) or resource_has_missing(resource)
	var loses := not SceneMerge.new().keeps_all(old, plain) if is_text else _has_unknown_name(original)
	if not has_missing and (not loses or not is_behind.call()):
		saved.emit(path)
		return _pass(resource, path, flags)
	if original != path:
		var error := _pass(resource, path, flags)
		if error == OK:
			incomplete.emit(path, original)
		return error
	if not is_text:
		return _save_copy(resource, path, flags, "the open scene still has unloaded Blood nodes" if has_missing else "it is a binary file")
	if has_missing and not loses:
		# The extension is now loaded (so `plain` has real classes), but the open scene tab still
		# holds MissingNode/MissingResource placeholders. Never overwrite the clean scene on disk
		# with placeholders — keep the file intact and save edits beside it.
		return _save_copy(resource, path, flags, "the open scene still has unloaded Blood nodes — reload the scene first")
	var merge := SceneMerge.new()
	var error := _pass(resource, path, flags)
	if error != OK:
		return error
	var text := merge.merge(old, plain, FileAccess.get_file_as_string(path))
	if merge.reason.is_empty() and not text.contains("type=\"MissingNode\"") and not text.contains("type=\"MissingResource\"") and _write(path, text):
		saved.emit(path)
		return OK
	_write(path, old)
	return _save_copy(resource, path, flags, merge.reason if not merge.reason.is_empty() else "the file could not be written")


func _pass(resource: Resource, path: String, flags: int) -> Error:
	_is_passing = true
	var error := ResourceSaver.save(resource, path, flags)
	_is_passing = false
	return error


func _write(path: String, text: String) -> bool:
	var file := FileAccess.open(path, FileAccess.WRITE)
	return file != null and file.store_string(text)


func _save_copy(resource: Resource, path: String, flags: int, reason: String) -> Error:
	var copy: String = _copies.get(path, "")
	var number := 1
	while copy.is_empty():
		var name := "%s.your-edits%s.%s" % [path.get_basename(), "" if number == 1 else "-%d" % number, path.get_extension()]
		if not FileAccess.file_exists(name):
			copy = name
		number += 1
	# The parts of the resource still belong to the file itself.
	if _pass(resource, copy, flags & ~(ResourceSaver.FLAG_REPLACE_SUBRESOURCE_PATHS | ResourceSaver.FLAG_CHANGE_PATH)) != OK:
		copy = ""
	else:
		_copies[path] = copy
	copied.emit(path, copy, reason)
	return OK


# What Godot makes of the file on the disk when nobody has changed anything.
func _text_without_edits(path: String) -> String:
	var resource := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	if resource is PackedScene:
		var scene: Node = resource.instantiate(PackedScene.GEN_EDIT_STATE_MAIN)
		if scene == null:
			return ""
		resource = PackedScene.new()
		var error: Error = resource.pack(scene)
		scene.free()
		if error != OK:
			return ""
	var file := OS.get_temp_dir().path_join("gdblood-%d.%s" % [OS.get_process_id(), path.get_extension()])
	if resource == null or _pass(resource, file, 0) != OK:
		return ""
	var text := FileAccess.get_file_as_string(file)
	DirAccess.remove_absolute(file)
	return text


## The files with a class that Godot does not know, among those that it has read already.
func find_cached_unknown(folder := "res://") -> Array[String]:
	var found: Array[String] = []
	for file in DirAccess.get_files_at(folder):
		var path := folder.path_join(file)
		_answers.clear()
		if ResourceLoader.has_cached(path) and (path.get_extension() == "gd" or _uses_blood(path)):
			found.append(path)
	for name in DirAccess.get_directories_at(folder):
		if not name.begins_with(".") and not FileAccess.file_exists(folder.path_join(name).path_join(".gdignore")):
			found.append_array(find_cached_unknown(folder.path_join(name)))
	return found


## Reads the files again now that Godot knows the classes. The scripts last, since they may load the others. Returns the
## scripts that had not worked and do now.
func read_again(files: Array[String]) -> Array[String]:
	var repaired: Array[String] = []
	for path in files:
		if path.get_extension() != "gd":
			ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
	for path in files:
		if path.get_extension() == "gd":
			var script := load(path) as GDScript
			if script != null and script.get_script_method_list().is_empty() and script.reload() == OK:
				repaired.append(path)
	return repaired


# Whether the file has a class that Godot does not know or that is from a library, or uses a file that does.
func _uses_blood(path: String) -> bool:
	if path in _answers:
		return _answers[path]
	_answers[path] = false
	if not FileAccess.file_exists(path) or not path.get_extension() in TEXTS + BINARIES:
		return false
	var types: Array = []
	if path.get_extension() in TEXTS:
		types = _section.search_all(FileAccess.get_file_as_string(path)).map(func(found: RegExMatch) -> String: return found.get_string(1))
	else:
		var binary := BinaryNames.read(path)
		types = binary.types
		if binary.is_unreadable:
			types.append("?")
	var is_ours := types.any(_is_not_godots)
	for dependency in ResourceLoader.get_dependencies(path):
		# "uid://b7dk6::::res://rope.tres", or the path alone.
		is_ours = is_ours or _uses_blood(ResourceUID.ensure_path(dependency.get_slice("::", 0)))
	_answers[path] = is_ours
	return is_ours


func _is_not_godots(type: String) -> bool:
	return not ClassDB.class_exists(type) or ClassDB.class_get_api_type(type) == ClassDB.API_EXTENSION


# Whether a binary file has a class or a field that Godot does not know. Which object a field belongs to is not
# looked at: a name that no class in the file and in the scenes it uses has is one that Godot drops.
func _has_unknown_name(path: String) -> bool:
	var types := {}
	var names := {}
	var known := {}
	var is_unreadable := _collect(path, types, names, known, {})
	if is_unreadable or types.keys().any(func(type: String) -> bool: return not ClassDB.class_exists(type)):
		return true
	for type: String in types:
		for property in ClassDB.class_get_property_list(type):
			known[property.name] = true
	names.erase("_bundled")  # The nodes of a scene.
	return not known.has_all(names.keys())


# Returns whether a file could not be read. `names` are those that `path` itself gives values, `known` those of scripts.
func _collect(path: String, types: Dictionary, names: Dictionary, known: Dictionary, seen: Dictionary) -> bool:
	if path in seen:
		return false
	var is_first := seen.is_empty()
	seen[path] = true
	var is_unreadable := false
	if path.get_extension() in BINARIES:
		var binary := BinaryNames.read(path)
		is_unreadable = binary.is_unreadable
		for type: String in binary.types:
			types[type] = true
		if is_first:
			for name: String in binary.names:
				names[name] = true
	elif path.get_extension() in TEXTS:
		for found in _section.search_all(FileAccess.get_file_as_string(path)):
			types[found.get_string(1)] = true
	for dependency in ResourceLoader.get_dependencies(path):
		var used := ResourceUID.ensure_path(dependency.get_slice("::", 0))
		is_unreadable = _collect(used, types, names, known, seen) or is_unreadable
		if used.get_extension() == "gd":
			for property in _properties_of(load(used)):
				known[property.name] = true
	return is_unreadable


func _properties_of(script: Script) -> Array:
	return [] if script == null else script.get_script_property_list()


## The classes in a binary scene or resource, and the fields that have values there.
class BinaryNames:
	var types: Array[String] = []
	var names: Array[String] = []
	var is_unreadable := false
	# How much further back everything is than the file says.
	var _left_out := 0

	static func read(path: String) -> BinaryNames:
		var found := BinaryNames.new()
		found._read_types(path)
		# Godot has the edited one in its cache.
		var resource := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
		if resource is PackedScene:
			var state: SceneState = resource.get_state()
			for i in state.get_node_count():
				if not state.get_node_type(i).is_empty():
					found.types.append(state.get_node_type(i))
				for j in state.get_node_property_count(i):
					found._add_name(state.get_node_property_name(i, j))
		return found

	# The file names its classes and fields at its start.
	func _read_types(path: String) -> void:
		var file := StreamPeerBuffer.new()
		file.data_array = _whole(FileAccess.get_file_as_bytes(path))
		is_unreadable = file.get_size() < 100
		if is_unreadable:
			return
		file.big_endian = file.get_u32() != 0
		file.seek(5 * 4)
		types.append(_text(file))
		file.seek(file.get_position() + 8)
		var has_script_class := file.get_u32() & 8 != 0
		file.seek(file.get_position() + 8)
		if has_script_class:
			_text(file)
		file.seek(file.get_position() + 11 * 4)
		for i in file.get_u32():
			_add_name(_text(file))
		for i in file.get_u32():
			for part in 2:
				_text(file)
			file.get_u64()
		var places: Array[int] = []
		for i in file.get_u32():
			_text(file)
			places.append(file.get_u64())
		for place in places:
			file.seek(place - _left_out)
			types.append(_text(file))

	# Godot's own classes make up names such as "tracks/0/type".
	func _add_name(field: String) -> void:
		if not "/" in field:
			names.append(field)

	# Without the four letters at the start. Godot's editor compresses such files.
	func _whole(bytes: PackedByteArray) -> PackedByteArray:
		var letters := bytes.slice(0, 4).get_string_from_ascii()
		if letters == "RSRC":
			_left_out = 4
			return bytes.slice(4)
		if letters != "RSCC" or bytes.size() < 20:
			return PackedByteArray()
		var way := bytes.decode_u32(4)
		var piece := bytes.decode_u32(8)
		var size := bytes.decode_u32(12)
		var count := size / piece + 1
		var at := 16 + count * 4
		var whole := PackedByteArray()
		for i in count:
			var length := bytes.decode_u32(16 + i * 4)
			var wanted := piece if i < count - 1 else size % piece
			if wanted > 0:
				whole.append_array(bytes.slice(at, at + length).decompress(wanted, way))
			at += length
		return whole

	func _text(file: StreamPeerBuffer) -> String:
		var length := file.get_u32()
		if length == 0 or length > file.get_available_bytes():
			return ""
		# It ends with a zero.
		return file.get_data(length)[1].slice(0, -1).get_string_from_utf8()
