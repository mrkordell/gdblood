extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# What only the game can name: a tile of the ground, a plant in a bed, a strip that a Control draws. The game marks the rule that its
# own mouse uses, `_play_pointed`, and may mark another that lists what there is, `_play_places`.

const COARSE := 12               # Pixels between two places that are asked.
const FINE := 6
# A slow rule is not asked for longer than this. On a busy computer the clock goes on while the game stands in line for the
# processor, so where Linux tells what this thread has computed, that counts, and the clock only for a rule that waits.
const LONGEST_MS := 500
const LONGEST_WAIT_MS := 3000
const SHOWN := 60                # Things of a kind that `look` lists.

var play: SceneTree
var is_cut := false              # The time was over before all places were asked.


# Every node that can say what is at a place, or list places. Of what lies in a viewport of its own, `play` does not know where it is seen.
func askers() -> Array[Node]:
	var found: Array[Node] = []
	for node in play.root.find_children("*", "", true, false):
		if (node.has_method("_play_pointed") or node.has_method("_play_places")) and node.get_viewport() == play.root and not ((node is CanvasItem or node is Node3D) and not node.is_visible_in_tree()):
			found.append(node)
	return found


# {"text", "kind", "key", "does", "at", "first"}, or nothing. A struct in Blood comes as a list of its fields.
func read(answer: Variant) -> Dictionary:
	var thing := {}
	if answer is Array and answer.size() >= 3:
		# `Pointed` goes on with `does`, and `Place` with `at` and `first`.
		var is_pointed: bool = answer.size() == 4 and answer[3] is String
		thing = {"text": str(answer[0]), "kind": str(answer[1]), "key": str(answer[2]) if str(answer[2]) else str(answer[0]), "does": answer[3] if is_pointed else "",
			"at": answer[3] if answer.size() > 3 and not is_pointed else null, "first": str(answer[4]) if answer.size() > 4 else ""}
	elif answer is Dictionary and answer.get("text"):
		thing = {"text": str(answer.text), "kind": str(answer.get("kind", "")), "key": str(answer.get("key")) if answer.get("key") else str(answer.text), "at": answer.get("at"),
			"does": str(answer.get("does", "")), "first": str(answer.get("first", ""))}
	elif answer is String or answer is StringName:
		thing = {"text": str(answer), "kind": "", "key": str(answer), "at": null, "does": "", "first": ""}
	if not thing or not thing.text:
		return {}
	# As it is typed: in one line, with one space between two words.
	thing.text = play.player.names.clean(thing.text)
	thing.key = play.player.names.clean(thing.key)
	return thing


# What this node says is at a place of the window.
func ask(node: Node, at: Vector2) -> Dictionary:
	if not node.has_method("_play_pointed"):
		return {}
	if node is Control:
		return read(node._play_pointed(node.get_global_transform_with_canvas().affine_inverse() * at))
	if node.get_method_argument_count("_play_pointed") == 1:
		return read(node._play_pointed(canvas_of(node).affine_inverse() * at))
	var camera: Camera3D = play.root.get_camera_3d()
	return read(node._play_pointed(camera.project_ray_origin(at), camera.project_ray_normal(at))) if camera else {}


# A CanvasLayer moves what is in it.
func canvas_of(node: Node) -> Transform2D:
	return node.get_canvas_transform() if node is CanvasItem else play.root.canvas_transform


# Whether a node's listed places live in 2D canvas/control space rather than 3D world space.
func _is_2d_place_node(node: Node) -> bool:
	if node is Control:
		return true
	if node.has_method("_play_pointed"):
		return node.get_method_argument_count("_play_pointed") == 1
	if node is CanvasItem:
		return true
	if node is Node3D:
		return false
	return play.root.get_camera_3d() == null


# Where a listed place is in the window, or null.
func seen_at(node: Node, at: Variant) -> Variant:
	if at is Vector3 and _is_2d_place_node(node):
		at = Vector2(at.x, at.y)
	if at is Vector2:
		return (node.get_global_transform_with_canvas() if node is Control else canvas_of(node)) * at
	var camera: Camera3D = play.root.get_camera_3d()
	return camera.unproject_position(at) if at is Vector3 and camera and not camera.is_position_behind(at) else null


# What the game calls that which is under a place in the window. `hit` is the Control there, if any.
func at(place: Vector2, hit: Control, nodes := askers()) -> Dictionary:
	for node in nodes:
		if reaches(hit, node):
			var thing := ask(node, place)
			if thing:
				return thing
	return {}


# Whether a click on this Control ends there. Godot hands one with `mouse_filter` pass on to what it lies in, and from there
# to the world, and nearly every container is such a one.
func stops(hit: Control) -> bool:
	return is_instance_valid(hit) and not reaches(hit, null)


# Whether a click on the Control `hit`, or on none, comes to `node`: a Control, or the world.
func reaches(hit: Control, node: Node) -> bool:
	var at := hit
	while at:
		if at == node:
			return true
		if at.mouse_filter == Control.MOUSE_FILTER_STOP:
			return false
		at = null if at.top_level else at.get_parent_control()
	return not node is Control


# The parts of the window where a panel takes the mouse from the world. Godot itself only tells for where the mouse is, and
# to move it there thousands of times would be a player who waves it about, so the place that is chosen is tried again.
func panels(but: Node) -> Array[Rect2]:
	var found: Array[Rect2] = []
	found.assign(covers(but).map(func(cover): return cover.area))
	var exclusive: Window = play.player.taker()
	for window in play.root.get_embedded_subwindows():
		if window == exclusive:
			found.append(Rect2(Vector2.ZERO, play.root.get_visible_rect().size))
		elif window.visible and window.theme_type_variation != "TooltipPanel":
			found.append(Rect2(window.position, window.size))
	return found


# The same with the Control of each part, the one in front last: {"node", "area"}.
func covers(but: Node) -> Array:
	var found := []
	for node in play.root.find_children("*", "Control", true, false):
		if node == but or node.mouse_filter == Control.MOUSE_FILTER_IGNORE or not node.is_visible_in_tree() or node.get_viewport() != play.root:
			continue
		# On the map, what a player can press or point at is there although it hands the click on.
		var is_mapped: bool = but == null and (node is BaseButton or node.has_method("_play_pointed") or node.has_method("_play_places"))
		if (reaches(node, but) and not is_mapped) or (but is Control and not is_over(node, but)):
			continue
		var area: Rect2 = node.get_global_transform_with_canvas() * Rect2(Vector2.ZERO, node.size)
		var above: Node = node.get_parent()
		while above is Control:
			if above.clip_contents:
				area = area.intersection(above.get_global_transform_with_canvas() * Rect2(Vector2.ZERO, above.size))
			above = above.get_parent()
		if area.has_area():
			found.append({"node": node, "area": area})
	var layers := {}
	for cover in found:
		var layer: CanvasLayer = cover.node.get_canvas_layer_node()
		layers[cover.node] = layer.layer if layer else 0
	# Those of one layer stay in the order of the tree.
	var sorted := []
	var used := {}
	for layer in layers.values():
		used[layer] = true
	var order: Array = used.keys()
	order.sort()
	for layer in order:
		sorted.append_array(found.filter(func(cover): return layers[cover.node] == layer))
	return sorted


# Whether a Control gets the mouse before another. Godot goes by the layer and the order of the tree, and not by `z_index`.
func is_over(node: Control, other: Control) -> bool:
	var layers := [node, other].map(func(one):
		var layer: CanvasLayer = one.get_canvas_layer_node()
		return layer.layer if layer else 0)
	return layers[0] > layers[1] if layers[0] != layers[1] else node.is_greater_than(other)


# Milliseconds: what this thread has computed, or -1 where nobody tells, and the clock.
func now() -> Vector2i:
	var file := FileAccess.open("/proc/thread-self/stat", FileAccess.READ)
	# User and system time in hundredths of a second. The name comes before, and may have spaces.
	var fields := file.get_line().get_slice(") ", 1).split(" ") if file else PackedStringArray()
	return Vector2i((int(fields[11]) + int(fields[12])) * 10 if fields.size() > 12 else -1, Time.get_ticks_msec())


func is_too_long(since: Vector2i) -> bool:
	var took := now() - since
	return took.x > LONGEST_MS or took.y > (LONGEST_MS if since.x < 0 else LONGEST_WAIT_MS)


# All that `node` names, as {key: {"text", "kind", "key", "spots"}}: the places in the window that gave this name.
func grid(node: Node, step: int, since: Vector2i) -> Dictionary:
	var found := {}
	if not node.has_method("_play_pointed"):
		return found
	var window := Rect2(Vector2.ZERO, play.root.get_visible_rect().size)
	var area := window
	if node is Control:
		area = window.intersection(node.get_global_transform_with_canvas() * Rect2(Vector2.ZERO, node.size))
	var covers := panels(node)
	var y := area.position.y + step / 2.0
	while y < area.end.y:
		var row := covers.filter(func(cover): return cover.position.y <= y and y < cover.end.y)
		var x := area.position.x + step / 2.0
		while x < area.end.x:
			var spot := Vector2(x, y)
			x += step
			var is_covered := false
			for cover in row:
				if cover.has_point(spot):
					is_covered = true
					break
			if is_covered:
				continue
			var thing := ask(node, spot)
			var key: String = thing.get("key", "")
			if not found.has(key):
				found[key] = thing
				thing.spots = PackedVector2Array()
			found[key].spots.append(spot)
		if is_too_long(since) and y + step < area.end.y:
			is_cut = true
			break
		y += step
	return found


# The things that a node lists itself, each asked for once. {"spots"} is empty for what is covered or not in the window.
func listed(node: Node) -> Dictionary:
	var found := {}
	if not node.has_method("_play_places"):
		return found
	var window := Rect2(Vector2.ZERO, play.root.get_visible_rect().size)
	var covers := panels(node)
	for place in node._play_places():
		var thing := read(place)
		if not thing:
			continue
		thing.spots = PackedVector2Array()
		var spot: Variant = seen_at(node, thing.at)
		if spot == null or not window.has_point(spot):
			thing.why = "outside the window" if spot != null else "behind the camera"
		elif covers.any(func(cover): return cover.has_point(spot)):
			thing.why = "behind a panel"
		elif node.has_method("_play_pointed"):
			var there := ask(node, spot)
			if there.get("key", "") == thing.key:
				thing.spots.append(spot)
			else:
				thing.why = "behind %s" % play.player.names.quoted(there.text) if there else "not where the game says it is"
		else:
			thing.spots.append(spot)
		# Two with the same key stay two.
		found["%s #%d" % [thing.key, found.size()]] = thing
	return found


# All things that the game names now. One that a player cannot see has no `spots`, and says `why`.
func everything() -> Array:
	is_cut = false
	var found := []
	var since := now()
	for node in askers():
		# A list is there because the rule is slow, or misses what is small. So it counts alone.
		var things := listed(node) if node.has_method("_play_places") else grid(node, COARSE, since)
		found.append_array(things.values().filter(func(thing): return thing.get("text")))
	return found


# {"at"} for the thing with these words, or with `key=..` that key. {"error"} if there are several, or it cannot be reached.
# Empty if no node of the game names things, or none names this one: then `kinds` says what there is.
func place_of(wanted: String) -> Dictionary:
	var search := search_for(wanted)
	var found: Array = search.found
	if found.size() > 1:
		var has_keys := found.all(func(thing): return found.filter(func(other): return other.key == thing.key).size() == 1)
		return {"error": "%d things are called %s. Take one by its %s: %s" % [found.size(), JSON.stringify(wanted), "key" if has_keys else "place, and give each a key in the game",
			", ".join(found.slice(0, 8).map(func(thing): return ("key=%s at " % thing.key if has_keys else "") + "%d,%d" % [thing.spots[0].x, thing.spots[0].y]))]}
	if found:
		return middle(found[0])
	if search.why:
		return {"error": "%s is %s" % [wanted, search.why]}
	return {"error": "nothing is called %s so far. %s" % [JSON.stringify(wanted), cut_line()]} if is_cut else {}


func cut_line() -> String:
	return "The game's rule for what is where is so slow that the search stopped before the end. A list, `/// @places`, finds things at once"


# Whether a player sees something of this name. Unlike `place_of`, this does not move the mouse.
func is_there(wanted: String) -> bool:
	return not search_for(wanted, false).found.is_empty()


# {"found", "why"}: the things with this name that are in sight, or else why one is not. The
# lists come first, and only for what none of them has the rule of their nodes is asked everywhere. With `finds_all` the nodes
# without a list are asked in any case, as one of them may have a second thing of that name.
func search_for(wanted: String, finds_all := true) -> Dictionary:
	is_cut = false
	var nodes := askers()
	var since := now()
	var why := ""
	for step in [0, COARSE, FINE]:
		var found := []
		for node in nodes:
			var has_list: bool = node.has_method("_play_places")
			var has_pointed: bool = node.has_method("_play_pointed")
			if step == 0 and not has_list and not finds_all:
				continue
			if step > 0 and not has_pointed:
				continue
			if step == 0 and not has_list and not has_pointed:
				continue
			var things := listed(node) if step == 0 and has_list else grid(node, step if step else COARSE, since)
			var here := called(wanted, things.values())
			for thing in here.filter(func(one): return not one.spots):
				why = thing.why + (". First: %s" % thing.first if thing.first else ". " + play.places.way_to_turn() if thing.at is Vector3 and play.root.get_camera_3d() else "")
			for thing in here.filter(func(one): return one.spots):
				thing.node = node
				found.append(thing)
		if found:
			return {"found": found, "why": ""}
	return {"found": [], "why": why}


func called(wanted: String, things: Array) -> Array:
	wanted = play.player.names.clean(wanted)
	if wanted.begins_with("key="):
		return things.filter(func(thing): return thing.get("key") == wanted.trim_prefix("key="))
	for way in [func(thing): return thing.get("text") == wanted, func(thing): return thing.get("text", "").to_lower() == wanted.to_lower()]:
		var found := things.filter(way)
		if found:
			return found
	return []


# Of the places that gave this name the one nearest to their middle, as the middle of a ring is not on it.
func middle(thing: Dictionary) -> Dictionary:
	var spots := Array(thing.spots)
	var centre: Vector2 = spots.reduce(func(sum, spot): return sum + spot, Vector2.ZERO) / spots.size()
	spots.sort_custom(func(a, b): return a.distance_squared_to(centre) < b.distance_squared_to(centre))
	for spot in spots.slice(0, 40):
		play.player.move(spot)
		var hit: Control = play.player.control_at(spot, null)
		if reaches(hit, thing.node):
			var place := {"at": spot, "node": thing.node, "thing": thing, "remark": ""}
			var others := apart(thing.spots, spot) if thing.key == thing.text else []
			if others:
				place.remark = ". The game gives the name %s to another place too, %d,%d. If that is another thing, it needs a key of its own" % [JSON.stringify(thing.text), others[0].x, others[0].y]
			return place
	return {"error": "%s is behind a panel" % thing.text}


# Those of the places that no chain of neighbours links with this one.
func apart(spots: PackedVector2Array, from: Vector2) -> Array:
	var step := INF
	for spot in spots:
		if spot != from:
			step = minf(step, spot.distance_to(from))
	var left := {}
	for spot in spots:
		left[Vector2i(((spot - from) / step).round())] = spot
	left.erase(Vector2i.ZERO)
	var edge: Array[Vector2i] = [Vector2i.ZERO]
	while edge:
		var one: Vector2i = edge.pop_back()
		for x in [-1, 0, 1]:
			for y in [-1, 0, 1]:
				if left.erase(one + Vector2i(x, y)):
					edge.append(one + Vector2i(x, y))
	return left.values()


# Whether the thing is still where it was found, now that the mouse is there: a game may move it away. Says so if not.
func is_still(place: Dictionary) -> bool:
	if not place.get("thing") or not is_instance_valid(place.node) or not place.node.has_method("_play_pointed"):
		return true
	var now := ask(place.node, place.at)
	if now.get("key", "") == place.thing.key:
		return true
	play.reply.error = "%s went away from %d,%d when the mouse came, and %s there now" % [JSON.stringify(place.thing.text), place.at.x, place.at.y, JSON.stringify(now.text) + " is" if now else "nothing is"]
	return false


# Looks up a named 3D (`Vector3`) or 2D (`Vector2`) place from nodes implementing `_play_places` (`/// @places`).
# Accepts `@name`, `name`, or `key=name`. Returns `{"point": Vector3|Vector2, "thing": Dictionary, "node": Node, "label": String}`,
# `{"error": String}` if ambiguous, or `{}` if not found.
func world_point_of(wanted: String, is_2d := false) -> Dictionary:
	var raw: String = play.player.names.clean(wanted)
	if raw.is_empty():
		return {}
	var trimmed := raw.trim_prefix("@") if raw.begins_with("@") else raw
	var key_query := trimmed.trim_prefix("key=") if trimmed.begins_with("key=") else ""
	var low := trimmed.to_lower()
	var exact_matches := []
	var ci_matches := []
	for node in play.root.find_children("*", "", true, false):
		if not node.has_method("_play_places") or node.get_viewport() != play.root:
			continue
		if (node is CanvasItem or node is Node3D) and not node.is_visible_in_tree():
			continue
		var raw_places: Variant = node._play_places()
		if not (raw_places is Array):
			continue
		var node_is_2d := _is_2d_place_node(node)
		for place in raw_places:
			var thing := read(place)
			if not thing:
				continue
			var pt: Variant = null
			if is_2d:
				if thing.at is Vector2:
					pt = thing.at
				elif thing.at is Vector3 and node_is_2d:
					pt = Vector2(thing.at.x, thing.at.y)
				else:
					continue
			else:
				if thing.at is Vector3 and not (node is CanvasItem):
					pt = thing.at
				else:
					continue
			var entry := {"point": pt, "thing": thing, "node": node, "label": thing.text}
			if not key_query.is_empty():
				if thing.key == key_query:
					exact_matches.append(entry)
			elif thing.key == trimmed or thing.text == trimmed or thing.key == raw or thing.text == raw:
				exact_matches.append(entry)
			elif thing.text.to_lower() == low or thing.key.to_lower() == low:
				ci_matches.append(entry)
	var found := exact_matches if not exact_matches.is_empty() else ci_matches
	if found.size() > 1:
		var labels := found.slice(0, 8).map(func(item):
			if item.point is Vector2:
				var p2: Vector2 = item.point
				return "%s (key=%s at %.2f,%.2f)" % [JSON.stringify(item.label), item.thing.key, p2.x, p2.y]
			var p: Vector3 = item.point
			return "%s (key=%s at %.2f,%.2f,%.2f)" % [JSON.stringify(item.label), item.thing.key, p.x, p.y, p.z])
		return {"error": "%d %s places match %s. Pick one by `key=...`: %s" % [found.size(), "2D" if is_2d else "3D", JSON.stringify(wanted), ", ".join(labels)]}
	if found.size() == 1:
		return found[0]
	return {}


# A place where the game names nothing and no panel lies.
func nothing() -> Dictionary:
	var nodes := askers().filter(func(node): return not node is Control and node.has_method("_play_pointed"))
	if not nodes:
		return {"error": "nothing in this game says what is at a place, so `play` cannot know where nothing is. Take a place, x,y"}
	var since := now()
	var free := {}
	for i in nodes.size():
		var spots: PackedVector2Array = grid(nodes[i], COARSE, since).get("", {}).get("spots", [])
		var both := {}
		for spot in spots:
			if i == 0 or free.has(spot):
				both[spot] = true
		free = both
	if not free:
		return {"error": "there is no place in the window where nothing is"}
	return middle({"text": "nothing", "key": "", "spots": free.keys(), "node": nodes[0]})


# For `look`: the names by kind, or all of one kind.
func lines(kind: Variant = null) -> PackedStringArray:
	var by_kind := {}
	for thing in everything():
		by_kind.get_or_add(thing.kind, []).append(thing)
	var said: PackedStringArray = []
	if is_cut:
		said.append(cut_line())
	for one in by_kind:
		var things: Array = by_kind[one]
		if kind == null:
			var seen := things.filter(func(thing): return thing.spots)
			said.append("%s: %d%s, such as %s" % [one if one else "in the game's world", things.size(), " and %d of them in sight" % seen.size() if seen.size() < things.size() else "", line_of(seen[0] if seen else things[0])])
		elif one == kind:
			for thing in things.slice(0, SHOWN):
				said.append(line_of(thing))
			if things.size() > SHOWN:
				said.append(".. %d in all, and `places` says what is where" % things.size())
	return said


func line_of(thing: Dictionary) -> String:
	if not thing.spots:
		return "%s key=%s is %s%s" % [JSON.stringify(thing.text), thing.key, thing.why, ". First: %s" % thing.first if thing.first else ""]
	return "%s key=%s at %d,%d" % [JSON.stringify(thing.text), thing.key, thing.spots[0].x, thing.spots[0].y]


# What to say when nothing has a name.
func kinds() -> String:
	var found := {}
	for thing in everything():
		found[thing.kind if thing.kind else thing.text] = true
	return ", ".join(found.keys().slice(0, 12))
