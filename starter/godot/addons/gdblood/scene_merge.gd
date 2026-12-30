# Written by gdblood. It keeps this file up to date, so changes to it are lost.
@tool
extends RefCounted
## Puts back into a scene or resource what Godot dropped from it because it did not know a class or a field.
##
## It needs three texts: the file as it was, what Godot makes of that file when nobody changes anything, and what Godot has
## just saved. The first two differ by what Godot drops, and the last two by what somebody edited. Where both
## touched the same value, or an edit moved a node that a dropped value may name, it gives up and says so.

## Why there is no answer.
var reason := ""

var _attribute := RegEx.create_from_string("(\\w+)=( ?(?:\\w*\\((?:\"(?:[^\"\\\\]|\\\\.)*\"|[^()\"])*\\)|\\[(?:\"(?:[^\"\\\\]|\\\\.)*\"|[^\\]\"])*\\]|\"(?:[^\"\\\\]|\\\\.)*\"|[^\\s\\]]+))")
var _field := RegEx.create_from_string("^([\\w/:.\\-]+|\"(?:[^\"\\\\]|\\\\.)*\") = ")
var _escaped := RegEx.create_from_string("\\\\.")
var _text := RegEx.create_from_string("\"[^\"]*\"")
var _reference := RegEx.create_from_string("\\b(Sub|Ext)Resource\\(\"([^\"]*)\"\\)")


class Section:
	var kind := ""
	var key := ""
	# Both map a name to the text of the value.
	var attributes := {}
	var fields := {}


## Whether Godot keeps everything in the file `old`, of which it makes `plain`.
func keeps_all(old: String, plain: String) -> bool:
	var sections := _read_all([old, plain])
	return reason.is_empty() and _is_same(sections[0], sections[1])


## Returns the text to write, or nothing if there is a `reason`.
func merge(old: String, plain: String, edited: String) -> String:
	var sections := _read_all([old, plain, edited])
	if not reason.is_empty():
		return ""
	var was: Dictionary = sections[0]
	var kept: Dictionary = sections[1]
	var now: Dictionary = sections[2]
	var paths := _paths(now)
	var gone := _paths(was).keys().filter(func(path: String) -> bool: return not path in paths)
	var result := {}
	for key: String in now:
		if key in was and key in kept:
			result[key] = _merge_section(was[key], kept[key], now[key], not gone.is_empty())
		elif key in was and not _is_equal(was[key], now[key]):
			_give_up("%s is new, and was there before with other values" % key)
		else:
			result[key] = now[key]
	var restored := {}
	for key: String in was:
		var section: Section = was[key]
		if key in now:
			continue
		if key in kept:
			# Somebody deleted it. A node without a number may as well have another name now.
			if section.kind == "node" and not "unique_id" in section.attributes and not _is_equal(section, kept[key]):
				_give_up("%s has another name or place, or was deleted" % _name_of(section))
			continue
		if section.kind == "connection" and not gone.is_empty():
			_give_up("a connection may name a node that has moved")
		restored[key] = true
	if not reason.is_empty():
		return ""
	result = _with_restored(result, was, restored)
	_drop_unused(result, restored)
	_check_references(result)
	return _write(result) if reason.is_empty() else ""


func _merge_section(was: Section, kept: Section, now: Section, has_moved: bool) -> Section:
	var section := Section.new()
	section.kind = now.kind
	section.key = now.key
	section.attributes = _merge_values(was.attributes, kept.attributes, now.attributes, has_moved, _name_of(now))
	# These are Godot's own to choose.
	for name: String in ["unique_id", "uid"]:
		if name in now.attributes:
			section.attributes[name] = now.attributes[name]
	section.fields = _merge_values(was.fields, kept.fields, now.fields, has_moved, _name_of(now))
	return section


func _name_of(section: Section) -> String:
	return "the node " + section.attributes["name"] if section.kind == "node" else section.key


func _merge_values(was: Dictionary, kept: Dictionary, now: Dictionary, has_moved: bool, of: String) -> Dictionary:
	var values := {}
	var names := now.keys()
	# In the place where it was, behind the same one.
	var last := ""
	for name: String in was:
		if not name in names:
			names.insert(names.find(last) + 1, name)
		last = name
	for name: String in names:
		var old: Variant = was.get(name)
		var plain: Variant = kept.get(name)
		var new: Variant = now.get(name)
		var value: Variant = new
		if name in ["unique_id", "uid"]:
			value = new if new != null else old
		elif _same(new, plain) and old != null:
			value = old
			if has_moved and not _same(old, plain) and ("NodePath(" in old or name == "node_paths"):
				_give_up("%s of %s may name a node that has moved" % [name, of])
		elif not _same(new, plain) and not _same(old, plain) and not _same(old, new):
			_give_up("%s of %s was edited, and Godot does not know all of it" % [name, of])
		if value != null:
			values[name] = value
	return values


func _with_restored(result: Dictionary, was: Dictionary, restored: Dictionary) -> Dictionary:
	var keys := result.keys()
	var last := ""
	for key: String in was:
		if key in restored:
			var at := keys.find(last) + 1
			if last.is_empty() or at == 0:
				at = 1
			keys.insert(at, key)
			result[key] = was[key]
		if key in result:
			last = key
	var sorted := {}
	# A new node comes before a connection that is back.
	for kinds: Array in [["gd_scene", "gd_resource"], ["ext_resource"], ["sub_resource"], ["node", "resource"], []]:
		for key: String in keys:
			if kinds.is_empty() or result[key].kind in kinds:
				sorted[key] = result[key]
	return sorted


# What only a node used that somebody has deleted.
func _drop_unused(result: Dictionary, restored: Dictionary) -> void:
	var is_done := false
	while not is_done:
		is_done = true
		var used := {}
		for key: String in result:
			for found in _references(result[key]):
				used[found] = true
		for key: String in restored.keys():
			if result[key].kind in ["sub_resource", "ext_resource"] and not key in used:
				result.erase(key)
				restored.erase(key)
				is_done = false


func _check_references(result: Dictionary) -> void:
	var known := {}
	for key: String in result:
		for found in _references(result[key]):
			if not found in known:
				_give_up("%s uses %s, which comes later or is gone" % [key, found])
		known[key] = true


func _references(section: Section) -> Array[String]:
	var found: Array[String] = []
	for value: String in section.attributes.values() + section.fields.values():
		for one in _reference.search_all(value):
			found.append("%s_resource %s" % [one.get_string(1).to_lower(), JSON.stringify(one.get_string(2))])
	return found


func _paths(sections: Dictionary) -> Dictionary:
	var paths := {}
	for section: Section in sections.values():
		if section.kind == "node":
			paths["%s/%s" % [section.attributes.get("parent", ""), section.attributes.get("name", "")]] = true
	return paths


func _is_same(one: Dictionary, other: Dictionary) -> bool:
	if one.size() != other.size():
		return false
	for key: String in one:
		if not key in other or not _is_equal(one[key], other[key]):
			return false
	return true


func _is_equal(one: Section, other: Section) -> bool:
	var ours := one.attributes.duplicate()
	var theirs := other.attributes.duplicate()
	for name: String in ["unique_id", "uid", "load_steps"]:
		ours.erase(name)
		theirs.erase(name)
	return ours == theirs and one.fields == other.fields


func _same(one: Variant, other: Variant) -> bool:
	return typeof(one) == typeof(other) and one == other


func _give_up(why: String) -> void:
	if reason.is_empty():
		reason = why


# The texts as sections by their keys, with the numbers of outside files that the first has. Godot invents such numbers.
func _read_all(texts: Array[String]) -> Array[Dictionary]:
	reason = ""
	var all: Array[Dictionary] = []
	var lists: Array = texts.map(_read)
	# Nodes have a number that stays when they get another name, but not in old files.
	var has_numbers: bool = lists[0].all(func(one: Section) -> bool: return one.kind != "node" or "unique_id" in one.attributes)
	var numbers := {}
	for one: Section in lists[0]:
		if one.kind == "ext_resource":
			numbers[one.attributes.get("path", "")] = one.attributes.get("id", "")
	for list: Array in lists:
		_renumber(list, numbers)
		var sections := {}
		for one: Section in list:
			one.key = _key_of(one, has_numbers)
			if one.key in sections:
				_give_up("%s is there twice" % one.key)
			sections[one.key] = one
		all.append(sections)
	return all


func _renumber(list: Array, numbers: Dictionary) -> void:
	var renamed := {}
	for one: Section in list:
		if one.kind != "ext_resource":
			continue
		var id: String = one.attributes.get("id", "")
		var wanted: String = numbers.get(one.attributes.get("path", ""), id)
		if wanted == id and id in numbers.values() and not one.attributes.get("path", "") in numbers:
			_give_up("two files have the number %s" % id)
		renamed["ExtResource(%s)" % id] = "ExtResource(%s)" % wanted
		one.attributes["id"] = wanted
	for one: Section in list:
		for values: Dictionary in [one.attributes, one.fields]:
			for name: String in values:
				var text: String = values[name]
				if not "ExtResource(" in text:
					continue
				var written := ""
				var at := 0
				for found in _reference.search_all(text):
					written += text.substr(at, found.get_start() - at) + renamed.get(found.get_string(), found.get_string())
					at = found.get_end()
				values[name] = written + text.substr(at)


func _key_of(section: Section, has_numbers: bool) -> String:
	var has := section.attributes
	match section.kind:
		"sub_resource", "ext_resource":
			return "%s %s" % [section.kind, has.get("id", "")]
		"node":
			return "node " + (str(has.get("unique_id", "")) if has_numbers else "%s/%s" % [has.get("parent", ""), has.get("name", "")])
		"gd_scene", "gd_resource", "resource":
			return section.kind
	return section.kind + str(has)


func _read(text: String) -> Array:
	var sections := []
	var section: Section
	var name := ""
	var value := PackedStringArray()
	var depth := 0
	var is_in_text := false
	for line in text.replace("\r\n", "\n").split("\n"):
		if name.is_empty():
			if line.strip_edges().is_empty() or line.begins_with(";"):
				continue
			if line.begins_with("["):
				section = _read_header(line)
				sections.append(section)
				continue
			var found := _field.search(line)
			if found == null or section == null:
				_give_up("a line is not as Godot writes it: %s" % line.left(80))
				return sections
			name = found.get_string(1)
			line = line.substr(found.get_end())
		value.append(line)
		# Whether the value ends with this line: neither a text nor a bracket is open.
		var rest := _escaped.sub(line, "", true) if "\\" in line else line
		if is_in_text:
			var end := rest.find("\"")
			if end < 0:
				continue
			rest = rest.substr(end + 1)
			is_in_text = false
		rest = _text.sub(rest, "", true)
		if "\"" in rest:
			rest = rest.left(rest.find("\""))
			is_in_text = true
		for bracket: String in ["(", "[", "{"]:
			depth += rest.count(bracket)
		for bracket: String in [")", "]", "}"]:
			depth -= rest.count(bracket)
		if depth <= 0 and not is_in_text:
			section.fields[name] = "\n".join(value)
			name = ""
			value.clear()
			depth = 0
	if not name.is_empty():
		_give_up("a value does not end")
	return sections


func _read_header(line: String) -> Section:
	var section := Section.new()
	section.kind = line.substr(1).get_slice(" ", 0).trim_suffix("]")
	for found in _attribute.search_all(line):
		section.attributes[found.get_string(1)] = found.get_string(2)
	if _header(section) != line.strip_edges():
		_give_up("a line is not as Godot writes it: %s" % line.left(80))
	return section


func _header(section: Section) -> String:
	var parts := PackedStringArray([section.kind])
	for name: String in section.attributes:
		parts.append("%s=%s" % [name, section.attributes[name]])
	return "[%s]" % " ".join(parts)


func _write(sections: Dictionary) -> String:
	var text := ""
	var last := ""
	for section: Section in sections.values():
		if not text.is_empty() and not (section.kind == last and section.kind in ["ext_resource", "connection", "editable"]):
			text += "\n"
		text += _header(section) + "\n"
		for name: String in section.fields:
			text += "%s = %s\n" % [name, section.fields[name]]
		last = section.kind
	return text
