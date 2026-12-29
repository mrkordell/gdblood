extends SceneTree
## Prints the nodes and resources of this Godot that make up properties, which `ClassDB` and `extension_api.json` do not
## list. Only an object shows them, and some only once something in it is set. `made_up_properties.sh` runs this.
##
## Each line has a class, then `slash` if every such name has one, as `theme_override_colors/font_color` does, or `plain`,
## and then those of the names that a scene saves and a field of an extension could have.

const USAGE_HEADINGS := PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP


func _init() -> void:
	var count := 0
	for name in ClassDB.get_class_list():
		var is_saved := ClassDB.is_parent_class(name, &"Node") or ClassDB.is_parent_class(name, &"Resource")
		# An extension cannot extend a class that has no objects. The two `Missing` ones stand for
		# classes that Godot does not know, and the last is only in .NET builds.
		if not is_saved or not ClassDB.can_instantiate(name) or name in ["MissingNode", "MissingResource", "CSharpScript"]:
			continue
		if ClassDB.class_get_api_type(name) != ClassDB.API_CORE:
			continue
		var object: Object = ClassDB.instantiate(name)
		var listed := {"script": true}
		for property in ClassDB.class_get_property_list(name):
			listed[property.name] = true
		var found := {}
		var made_up := {}
		_add_made_up(object, listed, made_up, found)
		_change_plain_values(object)
		_add_made_up(object, listed, made_up, found)
		if not made_up.is_empty():
			var has_plain := made_up.keys().any(func(made: String) -> bool: return not "/" in made)
			var names := found.keys()
			names.sort()
			print("MADE_UP\t%s\t%s\t%s" % [name, "plain" if has_plain else "slash", " ".join(names)])
		count += 1
		if object is Node:
			object.free()
	print("ASKED\t%d" % count)
	quit()


func _add_made_up(object: Object, listed: Dictionary, made_up: Dictionary, found: Dictionary) -> void:
	for property in object.get_property_list():
		if property.usage & USAGE_HEADINGS or listed.has(property.name):
			continue
		var name: String = property.name
		made_up[name] = true
		if property.usage & PROPERTY_USAGE_STORAGE and name.is_valid_identifier():
			found[name] = true


## A count that is no longer 0 brings the properties of the first element, and a switch those that go with it.
func _change_plain_values(object: Object) -> void:
	for property in object.get_property_list():
		if not property.usage & PROPERTY_USAGE_STORAGE or "/" in property.name:
			continue
		var value: Variant = object.get(property.name)
		if value is bool:
			object.set(property.name, not value)
		elif value is int and value == 0:
			object.set(property.name, 1)
