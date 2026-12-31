extends RefCounted
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# Finds values in a text file of Godot's, `.tres` or `.tscn`, that its resources do not take. Godot says nothing about
# one, and the next save drops it.
#
# No list says which names a resource takes: `Animation` still takes `loop` from Godot 3, `Theme` takes dynamic
# `Class/kind/name` overrides, `TileSet` takes `terrain_set_0/mode`, and a `ShaderMaterial` takes whatever its shader
# declares. So Godot itself is asked, by giving the values to a new object in the order of the file.

var path := ""
var ext_paths := {}              # By id.
var resource_type := ""          # Of `[resource]`.
var sections: Array[Section] = []
# What only a lost value names. Godot has let go of it by now, and it has to stay until its value was tried.
var held: Array[Resource] = []
var quoted := RegEx.create_from_string("(\\w+)=\"((?:[^\"\\\\]|\\\\.)*)\"")
var reference := RegEx.create_from_string("\\b(Sub|Ext)Resource\\(\\s*\"([^\"]*)\"\\s*\\)")


class Section:
	var type := ""
	var id := ""                 # Empty for `[resource]`.
	var names: PackedStringArray = []
	var texts: PackedStringArray = []
	var lines: PackedInt32Array = []


# Each value that is lost: `{line, property, message, doubt, object}`. `doubt` says why it may not be lost. The object is the new one, with its script.
func find_lost(from: String, opened: Resource) -> Array[Dictionary]:
	path = from
	ext_paths = {}
	resource_type = ""
	sections = []
	var lost: Array[Dictionary] = []
	if not read(FileAccess.get_file_as_string(path)):
		return lost
	for section in sections:
		# A script would be compiled again.
		if not ClassDB.can_instantiate(section.type) or ClassDB.is_parent_class(section.type, "Script"):
			continue
		if not ClassDB.is_parent_class(section.type, "Resource"):
			continue
		var inner := "%s::%s" % [path, section.id]
		var loaded: Resource = opened if not section.id else (load(inner) if ResourceLoader.has_cached(inner) else null)
		if not loaded or has_doubt(section, loaded):
			var made := ask(section, lost)
			if made and not loaded:
				# So that the sections below find it by this name.
				made.take_over_path(inner)
				held.append(made)
	held.clear()
	return lost


# Whether the loaded resource leaves open that it took a value. Nearly none does, and then nothing runs twice.
func has_doubt(section: Section, loaded: Resource) -> bool:
	# What stands before the script is given to an object without it.
	if section.names.find("script") > 0:
		return true
	for i in section.names.size():
		var prop := section.names[i]
		if prop == "resource_path" or prop.begins_with("metadata/"):
			continue
		if not prop in loaded:
			return true
		var value: Variant = value_of(section.texts[i])
		if value != null:
			var kept: Variant = loaded.get(prop)
			if kept == null or family_of(typeof(value)) != family_of(typeof(kept)):
				return true
			if value is Resource and (not kept is Resource or kept != value):
				return true
	return false


# Types that Godot always turns into each other.
static func family_of(type: int) -> int:
	if type in [TYPE_BOOL, TYPE_INT, TYPE_FLOAT]:
		return TYPE_INT
	return TYPE_STRING if type in [TYPE_STRING_NAME, TYPE_NODE_PATH] else type


func ask(section: Section, lost: Array[Dictionary]) -> Resource:
	var object: Resource = ClassDB.instantiate(section.type)
	if not object:
		return null
	var unread := ""
	var script_at := section.names.find("script")
	for i in section.names.size():
		var property := section.names[i]
		if property == "resource_path" or property.begins_with("metadata/"):
			continue
		var value: Variant = value_of(section.texts[i])
		if value == null:
			if section.texts[i] != "null":
				# Godot has complained about that. A script or shader may be what has the names below.
				unread = "`%s` does not open" % property
			elif property in object:
				object.set(property, null)
			continue
		var message := ""
		var doubt := unread
		if not takes(object, property, as_typed(value, object.get(property))):
			var kept: Variant = object.get(property)
			if property in object and family_of(typeof(kept)) == family_of(typeof(value)):
				# A `TileSet` refuses the mode of a terrain set, and has it all the same.
				if kept == value:
					continue
				doubt = "Godot may have fitted it in"
			message = refusal(section, object, property, value)
		elif value is Resource and property in object:
			var kept_res: Variant = object.get(property)
			if kept_res == null or kept_res != value:
				message = wrong_resource(section, object, property, value)
		if message:
			lost.append({"line": section.lines[i], "property": property, "message": message, "doubt": doubt, "object": object, "is_early": i < script_at})
	for found in lost:
		if found.object == object and found.is_early and found.property in object:
			found.message = "`%s` stands above the `script` line of %s, so Godot leaves its value out. Move `script` to the top" % [found.property, name_of(section)]
	return object


# Godot's own answer. A value that is refused ends the function, with an error in the log.
static func takes(object: Object, property: StringName, value: Variant) -> bool:
	object[property] = value
	return true


# Godot gives `[]` in a file the type of the list it is for.
func as_typed(value: Variant, now: Variant) -> Variant:
	if value is Array and now is Array and now.is_typed() and not value.is_same_typed(now):
		return Array(value, now.get_typed_builtin(), now.get_typed_class_name(), now.get_typed_script())
	if value is Dictionary and now is Dictionary and now.is_typed() and not value.is_same_typed(now):
		return Dictionary(value, now.get_typed_key_builtin(), now.get_typed_key_class_name(), now.get_typed_key_script(),
			now.get_typed_value_builtin(), now.get_typed_value_class_name(), now.get_typed_value_script())
	return value


func refusal(section: Section, object: Resource, property: String, value: Variant) -> String:
	var who := name_of(section)
	if not property in object:
		return "%s has no property `%s`, so Godot leaves its value out%s" % [who, property, suggestion(object, property)]
	if value is Resource:
		var wrong := wrong_resource(section, object, property, value)
		if wrong:
			return wrong
	var kept: Variant = object.get(property)
	if family_of(typeof(kept)) == family_of(typeof(value)):
		return "%s does not take this value for `%s`, and has %s" % [who, property, var_to_str(kept).left(60)]
	var wanted := type_string(typeof(kept)) if kept != null else "resource"
	return "`%s` of %s is a %s, and the file gives it a %s" % [property, who, wanted, type_string(typeof(value))]


# A setter gets nothing in place of a resource of a class that it does not take.
func wrong_resource(section: Section, object: Resource, property: String, value: Resource) -> String:
	for described in object.get_property_list():
		if described.name != property or described.hint != PROPERTY_HINT_RESOURCE_TYPE or not described.hint_string:
			continue
		for wanted in described.hint_string.split(","):
			if not ClassDB.class_exists(wanted) or value.is_class(wanted):
				return ""
		return "`%s` of %s is a %s, and the file gives it a %s" % [property, name_of(section), described.hint_string.replace(",", " or a "), value.get_class()]
	return ""


static func suggestion(object: Object, property: String) -> String:
	var best := ""
	for described in object.get_property_list():
		if described.usage & PROPERTY_USAGE_STORAGE and property.similarity(described.name) > maxf(0.5, property.similarity(best)):
			best = described.name
	return ". Did you mean `%s`?" % best if best else ""


func name_of(section: Section) -> String:
	return "the %s `%s`" % [section.type, section.id] if section.id else "this %s" % section.type


# The value of `Color(1, 0, 0, 1)`, or null if this text alone does not tell.
func value_of(text: String) -> Variant:
	if not text.contains("Resource("):
		return str_to_var(text)
	var out := ""
	var at := 0
	for found in reference.search_all(text):
		var file := ""
		if found.get_string(1) == "Ext":
			file = ext_paths.get(found.get_string(2), "")
		else:
			file = "%s::%s" % [path, found.get_string(2)]
		if not ResourceLoader.has_cached(file):
			var again: Resource = load(file) if found.get_string(1) == "Ext" and ResourceLoader.exists(file) else null
			if not again:
				return null
			held.append(again)
		out += text.substr(at, found.get_start() - at) + "Resource(\"%s\")" % file.c_escape()
		at = found.get_end()
	return str_to_var(out + text.substr(at))


# False if the text is not as Godot writes it, and then nothing can be said about it.
func read(text: String) -> bool:
	var number := 0
	var section: Section = null
	var is_in_text := false
	var depth := 0
	var value: PackedStringArray = []
	for line in text.split("\n"):
		number += 1
		var is_start := not is_in_text and depth == 0
		var parts := line.replace("\\\\", "__").replace("\\\"", "__").split("\"")
		var code := ""
		for i in parts.size():
			if i > 0:
				is_in_text = not is_in_text
			if not is_in_text:
				var comment := parts[i].find(";")
				code += parts[i] if comment < 0 else parts[i].left(comment)
				if comment >= 0:
					break
		if is_start:
			if line.begins_with("["):
				if is_in_text:
					return false
				section = read_header(line)
				continue
			var equals := -1 if not code.strip_edges() else line.find("=", line.find("\"", 1) if line.begins_with("\"") else 0)
			if equals < 0:
				if code.strip_edges():
					return false
				continue
			value = [line.substr(equals + 1)]
			if section:
				var written := line.left(equals).strip_edges()
				section.names.append(str(str_to_var(written)) if written.begins_with("\"") else written)
				section.lines.append(number)
		else:
			value.append(line)
		depth += code.count("(") + code.count("[") + code.count("{") - code.count(")") - code.count("]") - code.count("}")
		if depth < 0:
			return false
		if depth == 0 and not is_in_text and section:
			section.texts.append("\n".join(value).strip_edges())
	return depth == 0 and not is_in_text


# The section of a resource, or null for one of a node.
func read_header(line: String) -> Section:
	var words := {}
	for found in quoted.search_all(line):
		words[found.get_string(1)] = found.get_string(2).c_unescape()
	if line.begins_with("[gd_resource"):
		resource_type = words.get("type", "")
	elif line.begins_with("[ext_resource"):
		var file: String = words.get("path", "")
		var uid := ResourceUID.text_to_id(words.get("uid", ""))
		if uid != ResourceUID.INVALID_ID and ResourceUID.has_id(uid):
			file = ResourceUID.get_id_path(uid)
		elif file.is_relative_path():
			file = path.get_base_dir().path_join(file)
		ext_paths[words.get("id", "")] = file
	elif line.begins_with("[sub_resource") or line.begins_with("[resource"):
		var section := Section.new()
		section.id = words.get("id", "")
		section.type = words.get("type", "") if section.id else resource_type
		sections.append(section)
		return section
	return null
