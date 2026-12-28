extends RefCounted
# What a player would see change: texts, what is shown, what can be pressed, nodes that come and go, the scene.

const MOST := 8                  # Lines in an answer.
const LONGEST := 60              # Letters of a text.

var play: SceneTree              # play_server.gd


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
			"value": node.value if node is Range else null, "disabled": node.disabled if node is BaseButton else null}
		left.append_array(node.get_children())
	return {"scene": play.current_scene.get_instance_id() if play.current_scene else 0,
		"scene_name": str(play.current_scene.name) if play.current_scene else "none", "nodes": seen}


# What is different, as {key: line}. What changes by itself, such as a clock, has the same key each time.
func between(before: Dictionary, after: Dictionary) -> Dictionary:
	if before.scene != after.scene:
		return {"scene": "the scene is %s now, and was %s" % [after.scene_name, before.scene_name]}
	var found := {}
	for id in after.nodes:
		var now: Dictionary = after.nodes[id]
		if not before.nodes.has(id):
			# Its children come with it.
			if before.nodes.has(now.parent):
				add(found, "new %d %s" % [now.parent, now.class], "%s (%s) is new" % [now.path, now.class])
			continue
		var was: Dictionary = before.nodes[id]
		if now.text != was.text:
			found["%d text" % id] = "%s says %s, and said %s" % [now.path, shorten(now.text), shorten(was.text)]
		if now.visible != was.visible:
			found["%d visible" % id] = "%s is %s" % [now.path, "shown" if now.visible else "hidden"]
		if now.disabled != was.disabled:
			found["%d disabled" % id] = "%s is %s" % [now.path, "disabled" if now.disabled else "enabled"]
		if now.value != was.value:
			found["%d value" % id] = "%s is at %s, and was at %s" % [now.path, now.value, was.value]
	for id in before.nodes:
		var was: Dictionary = before.nodes[id]
		if not after.nodes.has(id) and after.nodes.has(was.parent):
			add(found, "gone %d %s" % [was.parent, was.class], "%s (%s) is gone" % [was.path, was.class])
	return found


# Many of a kind in one place, such as the rows of a list, are one line.
func add(found: Dictionary, key: String, line: String) -> void:
	if not found.has(key):
		found[key] = line
		found[key + " count"] = 0
	found[key + " count"] += 1


func shorten(text: Variant) -> String:
	return JSON.stringify(text if len(text) <= LONGEST else text.left(LONGEST) + "..") if text is String else "nothing"


# The lines for an answer, without what changed by itself before.
func told(before: Dictionary, after: Dictionary, by_itself: Dictionary) -> PackedStringArray:
	var found := between(before, after)
	var lines: PackedStringArray = []
	for key in found:
		if by_itself.has(key) or found[key] is int:
			continue
		var count: int = found.get(key + " count", 1)
		lines.append(found[key] + (", and %d more like it" % (count - 1) if count > 1 else ""))
	if lines.size() > MOST:
		var more := lines.size() - MOST + 1
		lines.resize(MOST - 1)
		lines.append(".. and %d more changes" % more)
	return lines
