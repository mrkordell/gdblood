extends SceneTree
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# For `gdblood check`: opens every script, scene and resource of the project, then lets the main scene run. Writes one
# line of JSON to the file named by GDBLOOD_CHECK_REPORT for each problem, and a last one when it is done.

var during := ""                 # The file being opened, `run`, or `end`.
# The one that runs: what `--scene` named, or the main scene.
var scene := OS.get_environment("GDBLOOD_CHECK_SCENE")
var frames := 0
var left := 0
var opened_scenes: PackedStringArray = []
var lock := Mutex.new()
var report: FileAccess
var catcher: Logger
var limit: RefCounted
var watch: RefCounted
# Godot has said that something does not open, which may be the script of a node.
var is_broken := false
# The connections of scenes that Godot could not make, and the methods that this script has reported about them. Godot
# says it again for each scene that has an instance of the one with the mistake, and names no line.
var unmade_connections: Array[Dictionary] = []
var missing_methods := {}
# This script gives an object a value to see if it takes it, and what Godot says to that is no news.
var is_asking := false
var values: RefCounted
# The author's Blood classes, each with its function that takes properties of any name, if it has one: "Moth Walker/_set".
# Of a class of another extension, nobody here knows.
var blood_classes := OS.get_environment("GDBLOOD_CLASSES").split(" ")


func _initialize() -> void:
	report = FileAccess.open(OS.get_environment("GDBLOOD_CHECK_REPORT"), FileAccess.WRITE)
	catcher = load(get_script().resource_path.get_base_dir().path_join("error_catcher.gd")).new()
	catcher.on_error = tell
	OS.add_logger(catcher)
	limit = load(get_script().resource_path.get_base_dir().path_join("frame_limit.gd")).new()
	watch = load(get_script().resource_path.get_base_dir().path_join("hang_watch.gd")).new()
	watch.ends_alone_after_ms = 5000
	watch.ends_by_ms = 18 * 60000    # `check` gives Godot 20 minutes.
	watch.start()
	values = load(get_script().resource_path.get_base_dir().path_join("resource_values.gd")).new()
	seed(1)
	var files: PackedStringArray = []
	list("res://", files)
	# Scripts and shaders first: a scene that fails because of one would only repeat it.
	for ending in ["gd", "gdshader", "tres", "tscn"]:
		for path in files:
			if path.get_extension() == ending:
				open(path)
	during = "run"
	frames = int(OS.get_environment("GDBLOOD_CHECK_FRAMES"))
	left = frames
	if not scene:
		scene = str(ProjectSettings.get_setting("application/run/main_scene", ""))
	if scene and left > 0:
		change_scene_to_file(scene)
	else:
		quit()


func _process(_delta: float) -> bool:
	watch.beat += 1
	limit.wait()
	left -= 1
	return left <= 0


func _finalize() -> void:
	# What Godot says from here on is about closing, not about the game.
	during = "end"
	for error in unmade_connections:
		if not missing_methods.has(missing_method_in(error)):
			write(error)
	write({"done": true, "called": called(), "build": Engine.get_meta("gdblood_build", ""), "scenes": opened_scenes, "main_scene": scene, "frames": frames - maxi(left, 0), "frames_left": maxi(left, 0)})
	OS.remove_logger(catcher)
	watch.stop()


# Every function that Godot has called, as "Boat._ready Boat.hit", or null if this library cannot tell. Any Blood object
# answers for all of them.
func called() -> Variant:
	for name in blood_classes:
		name = name.get_slice("/", 0)
		if name and ClassDB.can_instantiate(name):
			var asked: Object = ClassDB.instantiate(name)
			var found: Variant = asked.get("gdblood_called")
			if not asked is RefCounted:
				asked.free()
			return found
	return null


func write(line: Dictionary) -> void:
	lock.lock()
	report.store_line(JSON.stringify(line))
	report.flush()
	lock.unlock()


func tell(error: Dictionary) -> void:
	if during == "end" or is_asking:
		return
	is_broken = is_broken or error.kind in ["error", "script"]
	error.during = during
	if missing_method_in(error) and not error.scripts and not error.blood:
		lock.lock()
		unmade_connections.append(error)
		lock.unlock()
	else:
		write(error)


# `hit` in "Cannot connect to 'timeout': the provided callable is not valid: 'Hero::hit'.", or nothing.
func missing_method_in(error: Dictionary) -> String:
	var parts: PackedStringArray = error.message.split("callable is not valid: '")
	return parts[1].get_slice("::", 1).get_slice("'", 0) if parts.size() == 2 else ""


# What this script found itself.
func write_found(problem: Dictionary) -> void:
	problem.during = during
	write(problem)


func list(folder: String, files: PackedStringArray) -> void:
	if FileAccess.file_exists(folder.path_join(".gdignore")):
		return
	for name in DirAccess.get_files_at(folder):
		files.append(folder.path_join(name))
	for name in DirAccess.get_directories_at(folder):
		if not name.begins_with("."):
			list(folder.path_join(name), files)


func open(path: String) -> void:
	during = path
	watch.beat += 1
	var opened: Resource = load(path)
	if opened is PackedScene and opened.can_instantiate():
		opened_scenes.append(path)
		# Freed before it is in the tree, so no `_ready` runs.
		var made: Node = opened.instantiate()
		if made:
			check_connections(path, opened.get_state(), made)
			check_properties(path, opened.get_state(), made)
			made.free()
	if opened and path.get_extension() in ["tres", "tscn"]:
		check_resources(path, opened)


# Nor does it say anything about a value that a resource does not take.
func check_resources(path: String, opened: Resource) -> void:
	is_asking = true
	var lost: Array[Dictionary] = values.find_lost(path, opened)
	is_asking = false
	for found in lost:
		var reason: String = found.doubt if found.doubt else why_unsure(found.object)
		write_found({"kind": "note" if reason else "property", "message": with_reason(found.message, reason), "file": path,
			"line": found.line, "function": "", "scripts": [], "blood": []})


# Godot says nothing about a connection to a method that is not there, neither here nor when the signal comes.
func check_connections(path: String, state: SceneState, made: Node) -> void:
	for i in state.get_connection_count():
		var from := made.get_node_or_null(state.get_connection_source(i))
		var to := made.get_node_or_null(state.get_connection_target(i))
		if not from or not to or is_stand_in(state, from, made) or is_stand_in(state, to, made):
			continue
		var method := str(state.get_connection_method(i))
		var signal_name := str(state.get_connection_signal(i))
		if not to.has_method(method):
			var best := ""
			for described in to.get_method_list():
				if method.similarity(described.name) > maxf(0.5, method.similarity(best)):
					best = described.name
			missing_methods[method] = true
			tell_connection(path, "the signal `%s` is connected to `%s.%s`, and %s has no such method%s" % [signal_name, to.name, method, to.name, ". Did you mean `%s`?" % best if best else ""], signal_name, method)
			continue
		var gives := -1
		for described in from.get_signal_list():
			if described.name == signal_name:
				gives = described.args.size() + state.get_connection_binds(i).size() - state.get_connection_unbinds(i)
		for described in to.get_method_list():
			if described.name != method or gives < 0 or described.flags & METHOD_FLAG_VARARG:
				continue
			var most: int = described.args.size()
			if gives > most or gives < most - described.default_args.size():
				tell_connection(path, "the signal `%s` gives %d arguments, and `%s.%s` takes %d" % [signal_name, gives, to.name, method, most], signal_name, method)
			break


# Whether Godot made this node in place of one whose class it does not know. That was reported, and the rest follows.
func is_stand_in(state: SceneState, node: Node, made: Node) -> bool:
	for i in state.get_node_count():
		if made.get_node_or_null(state.get_node_path(i)) != node:
			continue
		if state.get_node_type(i):
			return not ClassDB.class_exists(state.get_node_type(i))
		var inner := state.get_node_instance(i)
		if inner:
			return is_stand_in(inner.get_state(), node, node)
	return is_broken and node.get_class() == "Node" and not node.get_script()


# Nor about a value for a property that the node does not have, or that cannot hold it. The next save drops the value.
# Where code may take the value all the same, that is a note, which says why it is not certain.
func check_properties(path: String, state: SceneState, made: Node) -> void:
	for i in state.get_node_count():
		var node := made.get_node_or_null(state.get_node_path(i))
		if not node or node.is_class("MissingNode") or is_stand_in(state, node, made):
			continue
		for p in state.get_node_property_count(i):
			var property := str(state.get_node_property_name(i, p))
			var wanted: Variant = state.get_node_property_value(i, p)
			if property == "script" or property.begins_with("metadata/"):
				continue
			var message := ""
			if not property in node:
				message = "%s has no property `%s`, so Godot leaves its value out%s" % [node.name, property, values.suggestion(node, property)]
			elif group_of(typeof(wanted)) != group_of(typeof(node.get(property))) and wanted != null and node.get(property) != null:
				message = "`%s` of %s is a %s, and the scene gives it a %s" % [property, node.name, type_string(typeof(node.get(property))), type_string(typeof(wanted))]
			# It takes names that it lists nowhere, as those of Godot 3.
			if message and will_take(node, property, wanted):
				continue
			if message:
				var reason := why_unsure(node)
				tell_property(path, state, i, property, "note" if reason else "property", with_reason(message, reason))


func with_reason(message: String, reason: String) -> String:
	if not reason:
		return message
	return message + "%s This is not certain, because %s" % ["" if message.ends_with("?") else ".", reason]


func will_take(object: Object, property: String, value: Variant) -> bool:
	is_asking = true
	# A refusal ends the called function with an error, and then it gives nothing.
	var is_taken: bool = values.takes(object, property, value) == true
	is_asking = false
	return is_taken


# Why the object may take values that it does not show, or nothing if it cannot.
func why_unsure(object: Object) -> String:
	var script: Script = object.get_script()
	if not script and is_broken:
		return "something else does not open, which may be its script"
	while script:
		if not script is GDScript or not script.has_source_code():
			return "`check` cannot read its script"
		for method in script.get_script_method_list():
			if method.name in ["_set", "_get_property_list"]:
				return "its script has a `%s`" % method.name
		script = script.get_base_script()
	var name := object.get_class()
	while name and ClassDB.class_get_api_type(name) in [ClassDB.API_EXTENSION, ClassDB.API_EDITOR_EXTENSION]:
		if not name in blood_classes:
			for method in ["_set", "_get_property_list"]:
				if "%s/%s" % [name, method] in blood_classes:
					return "`%s` has a `%s`" % [name, method]
			return "`%s` is of another extension, which may take it" % name
		name = ClassDB.get_parent_class(name)
	return ""


# Godot turns types of one group into each other.
func group_of(type: int) -> int:
	match type:
		TYPE_BOOL, TYPE_INT, TYPE_FLOAT:
			return TYPE_INT
		TYPE_STRING, TYPE_STRING_NAME, TYPE_NODE_PATH:
			return TYPE_STRING
		TYPE_VECTOR2, TYPE_VECTOR2I:
			return TYPE_VECTOR2
		TYPE_VECTOR3, TYPE_VECTOR3I:
			return TYPE_VECTOR3
		TYPE_VECTOR4, TYPE_VECTOR4I:
			return TYPE_VECTOR4
		TYPE_RECT2, TYPE_RECT2I:
			return TYPE_RECT2
		TYPE_BASIS, TYPE_QUATERNION, TYPE_TRANSFORM3D:
			return TYPE_BASIS
		# A path in the scene is how it stores a node.
		TYPE_OBJECT:
			return TYPE_STRING
	return TYPE_ARRAY if type >= TYPE_ARRAY else type


func tell_property(path: String, state: SceneState, node: int, property: String, kind: String, message: String) -> void:
	var line := 0
	var number := 0
	var is_inside := false
	var header := "[node name=\"%s\"" % str(state.get_node_name(node)).c_escape()
	var parent := "parent=\"%s\"" % str(state.get_node_path(node, true)).trim_prefix("./")
	for text in FileAccess.get_file_as_string(path).split("\n"):
		number += 1
		if text.begins_with("["):
			is_inside = text.begins_with(header) and (node == 0 or text.contains(parent))
		elif is_inside and text.begins_with(property + " ="):
			line = number
	write_found({"kind": kind, "message": message, "file": path, "line": line, "function": "", "scripts": [], "blood": []})


func tell_connection(path: String, message: String, signal_name: String, method: String) -> void:
	var line := 0
	var number := 0
	for text in FileAccess.get_file_as_string(path).split("\n"):
		number += 1
		if text.contains("signal=\"%s\"" % signal_name) and text.contains("method=\"%s\"" % method):
			line = number
	write_found({"kind": "connection", "message": message, "file": path, "line": line, "function": "", "scripts": [], "blood": []})
