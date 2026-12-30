# Written by gdblood. It keeps this file up to date, so changes to it are lost.
@tool
extends ResourceFormatSaver
## Keeps scenes and resources on disk as they are while the editor does not know the classes in them.
##
## Godot puts a stand-in where it does not know a class, and saves the values that it holds. But it leaves out what refers to
## other objects: a node or a resource in a field, lists of nodes, and connections to signals of the class. A value whose
## field the class does not have is dropped as well. And Godot saves by itself before it plays. So while the editor runs
## without the library of the present source, this says that it saved such a file, and leaves it alone.

signal kept(path: String)

const SIGN := "gdblood-scene-guard"

## Returns whether the editor runs another library than that of the present source. It takes a moment to find out.
var is_behind: Callable

var _is_looking := false
var _section := RegEx.create_from_string("^\\[(gd_scene|gd_resource|ext_resource|sub_resource|node|resource)\\b(?:.*? type=\"(\\w+)\")?")
var _field := RegEx.create_from_string("^(\\w+) = ")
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
	return true


func _recognize_path(_resource: Resource, path: String) -> bool:
	if not path.begins_with("res://") or path.begins_with("res://.godot/"):
		return false
	_answers.clear()
	return _names_unknown(path) and is_behind.call()


func _save(_resource: Resource, path: String, _flags: int) -> Error:
	kept.emit(path)
	return OK


## The files with a class that Godot does not know, among those that it has read already.
func find_cached_unknown(folder := "res://") -> Array[String]:
	var found: Array[String] = []
	for file in DirAccess.get_files_at(folder):
		var path := folder.path_join(file)
		_answers.clear()
		if ResourceLoader.has_cached(path) and (path.get_extension() == "gd" or _names_unknown(path)):
			found.append(path)
	for name in DirAccess.get_directories_at(folder):
		if not name.begins_with(".") and not FileAccess.file_exists(folder.path_join(name).path_join(".gdignore")):
			found.append_array(find_cached_unknown(folder.path_join(name)))
	return found


## Reads the files again now that Godot knows the classes. The scripts last, since they may load the others.
func read_again(files: Array[String]) -> void:
	for path in files:
		if path.get_extension() != "gd":
			ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
	for path in files:
		if path.get_extension() == "gd":
			var script := load(path) as GDScript
			if script != null and script.get_script_method_list().is_empty():
				script.reload()


# Whether the file has a class or a field that Godot does not know, or uses a file that does. An instance of a scene can
# have values for the nodes in it, and does not name their classes.
func _names_unknown(path: String) -> bool:
	if path in _answers:
		return _answers[path]
	_answers[path] = false
	if not FileAccess.file_exists(path) or not path.get_extension() in ["tscn", "scn", "tres", "res"]:
		return false
	var is_unknown := false
	if path.get_extension() in ["scn", "res"]:
		is_unknown = _has_unknown_node(load(path) as PackedScene)
	else:
		is_unknown = _has_unknown_line(FileAccess.get_file_as_string(path))
	for dependency in ResourceLoader.get_dependencies(path):
		# "uid://b7dk6::::res://rope.tres", or the path alone.
		is_unknown = is_unknown or _names_unknown(ResourceUID.ensure_path(dependency.get_slice("::", 0)))
	_answers[path] = is_unknown
	return is_unknown


func _has_unknown_line(text: String) -> bool:
	var file_type := ""
	# Of a class in the library, the fields of the object that the lines are about.
	var fields := {}
	for line in text.split("\n"):
		var section := _section.search(line)
		if section != null:
			var type := section.get_string(2)
			if not type.is_empty() and not ClassDB.class_exists(type):
				return true
			if section.get_string(1) == "gd_resource":
				file_type = type
			if section.get_string(1) == "resource":
				type = file_type
			fields.clear()
			if not type.is_empty() and ClassDB.class_get_api_type(type) == ClassDB.API_EXTENSION:
				for property in ClassDB.class_get_property_list(type):
					fields[property.name] = true
		elif not fields.is_empty():
			var field := _field.search(line)
			if field != null and field.get_string(1) == "script":
				fields.clear()  # The other fields may be of the script.
			elif field != null and not field.get_string(1) in fields:
				return true
	return false


func _has_unknown_node(scene: PackedScene) -> bool:
	if scene == null:
		return false
	var state := scene.get_state()
	for i in state.get_node_count():
		var type := state.get_node_type(i)
		if not type.is_empty() and not ClassDB.class_exists(type):
			return true
	return false
