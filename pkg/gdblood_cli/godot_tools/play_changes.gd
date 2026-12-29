extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
# What a player would see change: texts, what is shown, what can be pressed, nodes that come and go, the scene.

const MOST := 8                  # Lines in an answer.
const MOST_MEANWHILE := 4
const LONGEST := 60              # Letters of a text.

var play: SceneTree              # play_server.gd
var alone := {}                  # How often each thing changed while there was no input.
var last := {}


# How everything stands now, by the nodes' ids.
func look() -> Dictionary:
	var seen := {}
	var left: Array[Node] = [play.root]
	while left:
		var node: Node = left.pop_back()
		var text: Variant = node.get("text")
		seen[node.get_instance_id()] = {"path": play.short_path(node), "class": node.get_class(),
			"parent": node.get_parent().get_instance_id() if node.get_parent() else 0,
			"text": text if text is String else null, "visible": node.get("visible"),
			"value": node.value if node is Range else null, "disabled": node.disabled if node is BaseButton else null,
			"on": node.button_pressed if node is BaseButton and node.toggle_mode and not node is OptionButton and not node is MenuButton else null}
		var children := node.get_children()
		children.reverse()       # So the answer is in the order of the tree.
		left.append_array(children)
	var camera := play.root.get_camera_3d()
	return {"scene": play.current_scene.get_instance_id() if play.current_scene else 0,
		"camera": camera.global_transform if camera else play.root.canvas_transform, "scene_name": str(play.current_scene.name) if play.current_scene else "none", "paused": play.paused, "nodes": seen}


# What is different, as {key: line}. What changes by itself, such as a clock, has the
# same key each time, also after its scene was loaded anew.
func between(before: Dictionary, after: Dictionary) -> Dictionary:
	if before.scene != after.scene:
		return {"scene": "the scene is %s now, and was %s" % [after.scene_name, before.scene_name]}
	var found := {}
	if before.paused != after.paused:
		found.paused = "the game is paused" if after.paused else "the game is not paused any more"
	if typeof(before.camera) != typeof(after.camera) or not before.camera.is_equal_approx(after.camera):
		found.camera = "the camera %s" % ("moved" if before.camera is Transform2D or after.camera is Transform2D or before.camera.basis.is_equal_approx(after.camera.basis) else "turned")
	for id in after.nodes:
		var now: Dictionary = after.nodes[id]
		if not before.nodes.has(id):
			# Its children come with it.
			if before.nodes.has(now.parent):
				add(found, "new %s %s" % [after.nodes[now.parent].path, now.class], "%s (%s) is new" % [named(id, now), now.class])
			continue
		var was: Dictionary = before.nodes[id]
		if now.text != was.text:
			found["%s text" % now.path] = "%s says %s, and said %s" % [now.path, shorten(now.text), shorten(was.text)]
		if now.visible != was.visible:
			found["%s visible" % now.path] = "%s is %s" % [named(id, now), "shown" if now.visible else "hidden"]
		if now.disabled != was.disabled:
			found["%s disabled" % now.path] = "%s is %s" % [named(id, now), "disabled" if now.disabled else "enabled"]
		if now.on != was.on and now.on != null:
			found["%s on" % now.path] = "%s is %s" % [named(id, now), "on" if now.on else "off"]
		if now.value != was.value:
			found["%s value" % now.path] = "%s is at %s, and was at %s" % [named(id, now), now.value, was.value]
	for id in before.nodes:
		var was: Dictionary = before.nodes[id]
		if not after.nodes.has(id) and after.nodes.has(was.parent):
			add(found, "gone %s %s" % [after.nodes[was.parent].path, was.class], "%s (%s) is gone" % [named(id, was), was.class])
	return found


# With its words, if Godot made up its name. It may be gone by now.
func named(id: int, entry: Dictionary) -> String:
	var node: Object = instance_from_id(id)
	if node and node.is_inside_tree():
		return play.player.names.label(node)
	return "%s %s" % [entry.path, shorten(entry.text)] if "@" in entry.path and entry.text else entry.path


# Many of a kind in one place, such as the rows of a list, are one line.
func add(found: Dictionary, key: String, line: String) -> void:
	if not found.has(key):
		found[key] = line
		found[key + " count"] = 0
	found[key + " count"] += 1


func shorten(text: Variant) -> String:
	return JSON.stringify(text if len(text) <= LONGEST else text.left(LONGEST) + "..") if text is String else "nothing"


# Looks once while nobody gives input, and counts what is different.
func notice() -> void:
	var now := look()
	if last:
		count(last, now)
	last = now


func count(before: Dictionary, after: Dictionary) -> void:
	for key in between(before, after):
		alone[key] = alone.get(key, 0) + 1


# Lets time pass without input. A large game is not looked at in each frame, or it would take too long. That goes by its
# size and not by the clock, so `again` finds the same.
# With `is_over`, it ends in the first frame where that is true.
func pass_time(frames: int, is_over := Callable()) -> void:
	last = look()
	var pause: int = 1 + last.nodes.size() / 200
	for i in frames:
		await play.frames(1)
		# It may come true in the last frame too.
		var is_done: bool = is_over.is_valid() and is_over.call()
		var ends := is_done or i == frames - 1
		if (i + 1) % pause == 0 or ends:
			notice()
		if ends:
			return


# Fills in the answer: what changed during the input, and apart from it what is known to change without any.
func tell(before: Dictionary, after: Dictionary) -> void:
	var found := between(before, after)
	var changed: PackedStringArray = []
	var meanwhile: PackedStringArray = []
	for key in found:
		if found[key] is int:
			continue
		var many: int = found.get(key + " count", 1)
		var line: String = found[key] + (", and %d more like it" % (many - 1) if many > 1 else "")
		if alone.has(key):
			meanwhile.append("%s (changed %s without input before)" % [line, "once" if alone[key] == 1 else "%d times" % alone[key]])
		else:
			changed.append(line)
	play.reply.changed = shortened(changed, MOST)
	play.reply.meanwhile = shortened(meanwhile, MOST_MEANWHILE)


func shortened(lines: PackedStringArray, most: int) -> PackedStringArray:
	if lines.size() > most:
		var more := lines.size() - most + 1
		lines.resize(most - 1)
		lines.append(".. and %d more changes" % more)
	return lines
