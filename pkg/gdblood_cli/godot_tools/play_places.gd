extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# A map of the window in letters: what lies under a grid of points, and what a click would do there. An agent that sees
# no picture, or cannot tell a gate from a wall in one, finds a place in the world by it.

const UNSEEN := "not looked at"
const PASSING := "texts that come and go"
const LETTERS := "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"        # For the world, and small ones for what lies over it.
const SMALL_LETTERS := "abcdefghijklmnopqrstuvwxyz"
const MOST_POINTS := 1200
const MOST_LINES := 20           # Sorts of things in the world that get a line of their own, and so many Controls.
const MOST_AWAY := 12            # Things out of sight that are named.
const REST_FRAMES := 12          # So long the mouse rests at first, to tell a clock from an answer to the mouse.
const FRAMES := 2                # A game may answer the mouse one frame late.
const MOST_FRAMES := 60          # So long a point may take to come to rest.
const MOST_MS := 8000            # And no longer than this, if its frames are slow.
# A game may leave out what the mouse does for a while after a slow frame, to stay smooth. So long nothing may change, in
# lengths of the slowest frame since the mouse came.
const QUIET := 4
const MOST_US := 5000000          # So long the map may take, and then so long what is out of sight.
const MOST_AWAY_US := 1000000
const MOST_HOVER_MS := 60000     # So long the mouse goes over the points.
const HOW := "write it as: places, places 24x16 for more points, places 400,300 800,600 for a part of the window, and `hover` at the end to read what the game says under the mouse"

var play: SceneTree
var is_late := false             # The time was over before all points were looked at.


func tell(text: String) -> void:
	var asked := read(text)
	if not asked:
		play.reply.error = HOW
		return
	var size: Vector2i = asked.size
	var area: Rect2 = asked.area
	var spots: PackedVector2Array = []
	for y in size.y:
		for x in size.x:
			spots.append((area.position + area.size * Vector2((x + 0.5) / size.x, (y + 0.5) / size.y)).floor())
	is_late = false
	var points := look_at(spots)
	var remark := ""
	if asked.hovers:
		remark = await listen(points)
	var groups := grouped(points)
	var lines := drawn(points, groups, size)
	lines.append_array(legend(groups))
	if is_late:
		lines.append("Stopped after %d s, with %d of %d points looked at. Fewer points or a part of the window take less" % [MOST_US / 1000000, points.filter(func(point): return point.what != UNSEEN).size(), points.size()])
	if remark:
		lines.append(remark)
	lines.append_array(advice(points, asked.hovers))
	lines.append_array(away(points, area, asked.hovers))
	if play.player.things.is_cut:
		lines.append(play.player.things.cut_line())
	play.reply.text = "\n".join(lines)
	play.reply.value = points.map(func(point):
		var entry := {"at": play.plain(point.at)}
		for field in ["what", "name", "does", "says"]:
			if point[field]:
				entry[field] = point[field]
		return entry)


# {"size", "area", "hovers"}, or nothing if it is not written like that.
func read(text: String) -> Dictionary:
	var window := Rect2(Vector2.ZERO, play.root.get_visible_rect().size)
	var asked := {"size": Vector2i(12, 8), "area": window, "hovers": false}
	var corners: Array[Vector2] = []
	for word in text.split(" ", false):
		var numbers := word.split("x") if word.contains("x") else word.split(",")
		if word == "hover":
			asked.hovers = true
		elif numbers.size() != 2 or not numbers[0].is_valid_int() or not numbers[1].is_valid_int():
			return {}
		elif word.contains("x"):
			asked.size = Vector2i(int(numbers[0]), int(numbers[1]))
		else:
			corners.append(Vector2(int(numbers[0]), int(numbers[1])))
	if corners:
		if corners.size() != 2:
			return {}
		asked.area = Rect2(corners[0], corners[1] - corners[0]).abs().intersection(window)
	if asked.size.x < 1 or asked.size.y < 1 or asked.size.x * asked.size.y > MOST_POINTS or not asked.area.has_area():
		return {}
	return asked


# For each place: {"at", "what", "name", "does", "says", "node", "sort"}. `sort` is what puts points together.
func look_at(spots: PackedVector2Array) -> Array:
	var points := []
	var covers: Array = play.player.things.covers(null)
	var parts: Array = play.player.world_parts()
	var exclusive: Window = play.player.taker()
	var askers: Array = play.player.things.askers()
	var flat := flat_parts()
	var until := Time.get_ticks_usec() + MOST_US
	for spot in spots:
		# A large world takes long, and is no game that hangs.
		play.watch.beat += 1
		var point := {"at": spot, "what": "", "name": "", "does": "", "says": "", "node": null, "sort": "", "is_world": false}
		points.append(point)
		if Time.get_ticks_usec() > until:
			is_late = true
			point.what = UNSEEN
			point.sort = UNSEEN
			continue
		var window := window_at(spot, exclusive)
		if window:
			point.node = window
			point.what = "%s, a window over the game" % play.player.name_of(window)
			point.sort = str(window.get_instance_id())
			continue
		var over: Control = null
		for cover in covers:
			if cover.area.has_point(spot):
				over = cover.node
		# What the Control in front says itself comes first. A button is pressed also if it hands the click on to a thing below.
		var thing: Dictionary = play.player.things.at(spot, over, askers.filter(func(node): return node == over)) if over else {}
		if not thing and not over is BaseButton:
			thing = play.player.things.at(spot, over, askers)
		if thing:
			point.name = thing.text
			point.does = thing.does
			point.what = thing.kind if thing.kind else thing.text
			point.sort = "%s %s" % [point.what, play.player.changes.digits.sub(thing.does, "#", true)]
			point.is_world = not over
			continue
		if over:
			point.node = over
			point.what = control_line(over)
			point.sort = str(over.get_instance_id())
			# A Control as large as the window is often how a game takes clicks for its world.
			if over is BaseButton or over.get_global_rect().get_area() < 0.8 * play.root.get_visible_rect().get_area():
				continue
		var node: Node = play.player.drawn_at(spot, parts)
		if not node:
			node = play.player.body_at(spot)
		if not node:
			node = drawn_2d_at(spot, flat)
		point.is_world = true
		if node:
			point.node = node
			point.what = play.player.name_in_world(node) + (", under " + point.what if over else "")
			point.sort += " %d" % node.get_instance_id()
			point.does = own_click(node, spot)
	return points


func window_at(spot: Vector2, exclusive: Window) -> Window:
	if exclusive:
		return exclusive
	var found: Window = null
	for window in play.root.get_embedded_subwindows():
		if window.visible and Rect2(window.position, window.size).has_point(spot):
			found = window
	return found


func control_line(node: Control) -> String:
	var name: String = play.player.names.label(node)
	var tip: String = play.player.tip_of(node)
	var told := JSON.stringify(tip) if tip and tip != play.player.names.words(node) else ""
	if node is BaseButton:
		return "%s, a button%s%s" % [name, " that is DISABLED" if node.disabled else "", ": " + told if told else ""]
	return "%s (%s)%s" % [name, node.get_class(), " with the tooltip " + told if told else ""]


# A body that answers the mouse itself says so in its connections.
func own_click(node: Node, spot: Vector2) -> String:
	for body in [node, play.player.body_at(spot)]:
		if (body is CollisionObject3D or body is CollisionObject2D) and body.input_event.get_connections():
			return "%s gets the click" % play.player.name_of(body)
	return ""


# Of a 2D world, what `play` can tell the shape of: {"node", "back", "layer", "depth"}.
func flat_parts() -> Array:
	var found := []
	for node in play.root.find_children("*", "Node2D", true, false):
		if not (node is TileMapLayer or node is Polygon2D or node.has_method("get_rect")) or not node.is_visible_in_tree() or node.get_viewport() != play.root:
			continue
		var layer: CanvasLayer = node.get_canvas_layer_node()
		var depth: int = node.z_index
		var alpha: float = node.modulate.a * node.self_modulate.a
		var counts: bool = node.z_as_relative
		var above: Node = node.get_parent()
		while above is CanvasItem and not node.top_level:
			alpha *= above.modulate.a
			if counts and above is Node2D:
				depth += above.z_index
				counts = above.z_as_relative
			above = above.get_parent()
		if alpha > 0:
			found.append({"node": node, "back": node.get_global_transform_with_canvas().affine_inverse(), "layer": layer.layer if layer else 0, "depth": depth})
	return found


# Whether Godot draws `a` after `b`, which comes before it in the tree.
func is_in_front(a: Dictionary, b: Dictionary) -> bool:
	if a.layer != b.layer:
		return a.layer > b.layer
	if a.depth != b.depth:
		return a.depth > b.depth
	var above: Node = b.node
	while above and above != a.node and not above.is_ancestor_of(a.node):
		above = above.get_parent()
	if not above is CanvasItem:
		return true
	var one := part_below(above, a.node)
	if above == b.node:
		return not one or not one.show_behind_parent
	var other := part_below(above, b.node)
	if above.y_sort_enabled and one is Node2D and other is Node2D:
		var back: Transform2D = above.get_global_transform().affine_inverse()
		return (back * one.global_position).y >= (back * other.global_position).y
	return true


# What is drawn as one child of `above`, on the way down to `node`. With y_sort_enabled a child's own children count alone.
func part_below(above: Node, node: Node) -> CanvasItem:
	var way: Array[Node] = [node]
	while way[-1].get_parent() != above:
		way.append(way[-1].get_parent())
	var at := way.size() - 1
	while at > 0 and above.y_sort_enabled and way[at] is CanvasItem and way[at].y_sort_enabled:
		at -= 1
	return way[at] as CanvasItem


func drawn_2d_at(spot: Vector2, parts: Array) -> Node:
	var first := {}
	for part in parts:
		var node: Node2D = part.node
		var inside: Vector2 = part.back * spot
		var is_there := false
		if node is TileMapLayer:
			is_there = node.get_cell_source_id(node.local_to_map(inside)) >= 0
		elif node is Polygon2D:
			is_there = Geometry2D.is_point_in_polygon(inside - node.offset, node.polygon)
		else:
			is_there = node.get_rect().has_point(inside)
		if is_there and (not first or is_in_front(part, first)):
			first = part
	if first:
		return first.node
	var query := PhysicsPointQueryParameters2D.new()
	query.position = play.root.canvas_transform.affine_inverse() * spot
	query.collide_with_areas = true
	for hit in play.root.world_2d.direct_space_state.intersect_point(query, 1):
		return hit.collider
	return null


# Moves the mouse from point to point as a player does who looks for a place, and reads which words of the game answer.
func listen(points: Array) -> String:
	var player: RefCounted = play.player
	var back: Vector2 = player.mouse
	var world := points.filter(func(point): return point.is_world)
	if not world:
		return "no point is in the world, so the mouse stayed where it was"
	var camera := camera_now()
	player.move(world[0].at)
	await play.frames(FRAMES)
	# What changes while the mouse rests is a clock.
	var clocks := {}
	var first := words()
	var known := {}
	for node in text_nodes():
		known[node.get_instance_id()] = true
	for id in first:
		if play.player.changes.is_clock(instance_from_id(id)):
			clocks[id] = true
	for i in REST_FRAMES:
		await play.frames(1)
		var now := words()
		for id in now:
			if now[id] != first.get(id, ""):
				clocks[id] = true
	var heard := []
	var restless := clocks.duplicate()
	var late: PackedStringArray = []
	var names_things: bool = not player.things.askers().is_empty()
	var began := Time.get_ticks_msec()
	var began_frame: int = play.frame
	for point in world:
		if Time.get_ticks_msec() - began > MOST_HOVER_MS:
			break
		player.move(point.at)
		if not await settle(point.at, restless, names_things):
			late.append("%d,%d" % [point.at.x, point.at.y])
		heard.append(words())
	# One movement, so that what follows the mouse is where it was again.
	player.move(back)
	await settle(back, restless, names_things)
	var answers := {}
	for said in heard:
		for id in said:
			# Where texts come and go all the time, a new one says nothing about the mouse.
			if not clocks.has(id) and (known.has(id) or not restless.has(PASSING)) and answers_mouse(heard.map(func(other): return other.get(id, ""))):
				answers[id] = true
			else:
				clocks[id] = true
	for i in heard.size():
		var said: PackedStringArray = []
		for id in answers:
			if heard[i].get(id, ""):
				said.append(heard[i][id])
		world[i].says = " / ".join(said)
		if world[i].says:
			world[i].sort = "%s %s" % [world[i].what if world[i].name else "", play.player.changes.digits.sub(world[i].says, "#", true)]
	var remark := "The game went on for %.1f s of its time meanwhile" % (float(play.frame - began_frame) / Engine.physics_ticks_per_second)
	if heard.size() < world.size():
		remark += "\nStopped after %d s: the mouse was at %d of %d points%s" % [MOST_HOVER_MS / 1000, heard.size(), world.size(), ", and the game never came to rest" if late else ""]
	if not answers:
		remark += "\nnothing that the game says changed while the mouse went over these points. %s" % ("The game is paused" if play.paused else "Take a tool in hand first, or the game shows it without words: `shot`")
	if late:
		var names := restless.keys().filter(func(id): return not clocks.has(id) and (id is int and is_instance_id_valid(id) or id is String and id != "named")).map(func(id): return play.player.name_of(instance_from_id(id)) if id is int else id)
		remark += "\n%s had not come to rest in time at %s, so what the game says there may be of the point before. `hover X,Y` and `look` ask again" % [", ".join(names.slice(0, 3)) if names else "What the game does there",
			", ".join(late.slice(0, 5)) + (" and %d more" % (late.size() - 5) if late.size() > 5 else "")]
	if not camera.is_equal_approx(camera_now()):
		remark += "\nThe camera moved while the mouse went over the points, so look again"
	return remark


# Waits until the game has answered the mouse: its words and what it names there stay as they are. False if they do not in
# time. A text that kept it waiting is put into `restless`, so that it does so only once.
func settle(at: Vector2, restless: Dictionary, names_things: bool) -> bool:
	var before := words()
	var named: Dictionary = play.player.things.at(at, null) if names_things else {}
	var began := Time.get_ticks_msec()
	var quiet_since := Time.get_ticks_usec()
	var slowest: int = 0
	var changing := {}
	var count := 0
	while count < MOST_FRAMES or not changing:
		await play.frames(1)
		count += 1
		var now := words()
		var name: Dictionary = play.player.things.at(at, null) if names_things else {}
		changing = {}
		for id in now.merged(before):
			# Texts that come and go, such as numbers that float up, are new ones each time, and count as one.
			var what: Variant = id if now.has(id) and before.has(id) else PASSING
			if now.get(id, "") != before.get(id, "") and not restless.has(what):
				changing[what] = true
		if name != named and not restless.has("named"):
			changing["named"] = true
		if changing or play.work_us > slowest:
			quiet_since = Time.get_ticks_usec()
			slowest = maxi(slowest, play.work_us)
		elif count >= FRAMES and Time.get_ticks_usec() - quiet_since >= QUIET * slowest:
			return true
		before = now
		named = name
		if Time.get_ticks_msec() - began > MOST_MS:
			break
	restless.merge(changing)
	return false


# Whether a text, as it was at one point after the other, goes by the mouse. One that only went away or came once is a
# hint that faded meanwhile.
func answers_mouse(texts: Array) -> bool:
	var turns := 0
	for i in range(1, texts.size()):
		turns += int(texts[i] != texts[i - 1])
	return turns > 1 or (turns == 1 and texts[0] and texts[-1])


func camera_now() -> Transform3D:
	var camera: Camera3D = play.root.get_camera_3d()
	return camera.global_transform if camera else Transform3D(play.root.canvas_transform)


func text_nodes() -> Array:
	return play.root.find_children("*", "Label", true, false) + play.root.find_children("*", "RichTextLabel", true, false) + play.root.find_children("*", "Label3D", true, false)


# {id: text} of all texts in sight.
func words() -> Dictionary:
	var found := {}
	for node in text_nodes():
		if node.is_visible_in_tree():
			found[node.get_instance_id()] = play.player.names.text_of(node)
	return found


# The sorts of points, the most frequent first: [{"letter", "points"}]. What is nothing gets no letter.
func grouped(points: Array) -> Array:
	var by_sort := {}
	for point in points:
		by_sort.get_or_add(point.sort, []).append(point)
	var groups := []
	for sort in by_sort:
		groups.append({"points": by_sort[sort], "is_empty": not sort})
	groups.sort_custom(func(a, b): return a.points.size() > b.points.size())
	var used := {LETTERS: 0, SMALL_LETTERS: 0}
	for group in groups:
		group.is_world = group.points[0].is_world
		var letters := LETTERS if group.is_world else SMALL_LETTERS
		group.letter = "." if group.is_empty else letters[used[letters]] if used[letters] < letters.length() else "?" if group.is_world else "+"
		used[letters] += 0 if group.is_empty else 1
		for point in group.points:
			point.letter = group.letter
	return groups


func drawn(points: Array, groups: Array, size: Vector2i) -> PackedStringArray:
	var lines: PackedStringArray = ["x goes from %d to %d in steps of %d, and y is at the left" % [points[0].at.x, points[size.x - 1].at.x, points[mini(1, size.x - 1)].at.x - points[0].at.x]]
	for y in size.y:
		var row := points.slice(y * size.x, (y + 1) * size.x)
		lines.append("%5d  %s" % [row[0].at.y, " ".join(row.map(func(point): return point.letter))])
	return lines


func legend(groups: Array) -> PackedStringArray:
	var lines: PackedStringArray = []
	for of_world in [true, false]:
		var left := groups.filter(func(group): return not group.is_empty and group.is_world == of_world)
		for group in left.slice(0, MOST_LINES):
			lines.append("%s  %s" % [group.letter, line_of(group.points)])
		if left.size() > MOST_LINES:
			var count: int = left[MOST_LINES].points.size()
			lines.append("and %d more %s, each at %s. `places X,Y X,Y` looks at a part of the window%s" % [left.size() - MOST_LINES, "sorts" if of_world else "buttons and panels",
				"one point" if count == 1 else "%d points or fewer" % count, "" if of_world else ", and `look` lists what can be pressed"])
	if groups.any(func(group): return group.is_empty):
		lines.append(".  nothing that `play` can name. What the game draws itself is only in a `shot`")
	return lines


func line_of(points: Array) -> String:
	var line := ""
	var one := middle(points)
	if one.name:
		# Three are enough to see how the names go.
		var names := {}
		for point in points:
			names.get_or_add(point.name, point)
		var some: Array = names.values()
		if some.size() > 3:
			some = [some[0], some[some.size() / 2], some[-1]]
		line = ", ".join(some.map(func(point): return "%s at %d,%d" % [JSON.stringify(point.name), point.at.x, point.at.y]))
		if names.size() > 3:
			line = "%d of the sort %s, such as %s" % [names.size(), JSON.stringify(one.what), line]
	elif one.says:
		return "the game says %s at %d,%d%s" % [JSON.stringify(one.says), one.at.x, one.at.y, ". A click: %s" % one.does if one.does else ""]
	else:
		var kinds := {}
		for point in points:
			kinds[point.what] = true
		line = "%s%s at %d,%d" % [one.what if one.what else "nothing drawn", ", and %d more like it" % (kinds.size() - 1) if kinds.size() > 1 else "", one.at.x, one.at.y]
	return line + sentence(one)


# What the game says of a point, by `does` and by its words on the screen. Both are named only if they disagree.
func sentence(point: Dictionary) -> String:
	var does: String = point.does
	var says: String = point.says
	if not says:
		return ". A click: %s" % does if does else ""
	if does and not says.containsn(does) and not does.containsn(says):
		return ". The game says %s on the screen, and by `_play_pointed` that a click %s" % [JSON.stringify(says), does]
	return ". The game says %s" % JSON.stringify(does if does.length() > says.length() else says)


# The point nearest to the middle of them all, as the middle of a ring is not on it.
func middle(points: Array) -> Dictionary:
	var centre: Vector2 = points.reduce(func(sum, point): return sum + point.at, Vector2.ZERO) / points.size()
	return points.reduce(func(best, point): return point if point.at.distance_squared_to(centre) < best.at.distance_squared_to(centre) else best, points[0])


func advice(points: Array, was_hovering: bool) -> PackedStringArray:
	if was_hovering or points.any(func(point): return point.does) or not points.any(func(point): return point.is_world and point.sort):
		return []
	return ["What a click does in the world, the game does not tell `play`. `places hover` moves the mouse over these points and reads what the game says there"]


# What is there and not in the window's points: things that the game lists, and nodes with a name that somebody gave them.
func away(points: Array, area: Rect2, was_hovering: bool) -> PackedStringArray:
	var lines: PackedStringArray = []
	for thing in play.player.things.everything():
		if thing.get("why"):
			lines.append("%s is %s%s" % [JSON.stringify(thing.text), thing.why, ". First: %s" % thing.first if thing.first else ""])
	var is_whole := area.is_equal_approx(Rect2(Vector2.ZERO, play.root.get_visible_rect().size))
	if not lines and is_whole and not was_hovering and play.root.get_camera_3d():
		lines = nodes_away(points)
	if not lines:
		return lines
	var count := lines.size()
	if count > MOST_AWAY:
		lines.resize(MOST_AWAY)
		lines.append(".. and %d more. `look KIND` lists all that the game names" % (count - MOST_AWAY) if play.player.things.askers() else ".. and %d more" % (count - MOST_AWAY))
	lines.insert(0, "Not in sight:")
	lines.append(way_to_turn())
	return lines


# What turned the camera before does it again.
func way_to_turn() -> String:
	var known: Dictionary = play.player.changes.camera_by
	if known:
		return "The camera %s here before by %s" % [" and ".join(known.keys()), ", ".join(known.values().map(func(command): return "`%s`" % command))]
	var centre := play.root.get_visible_rect().size / 2
	return "Many games turn the camera with `drag %d,%d +200,+0 right` and come nearer with `wheel %d,%d up 3`" % [centre.x, centre.y, centre.x, centre.y]


func nodes_away(points: Array) -> PackedStringArray:
	var seen := {}
	for point in points:
		if point.node:
			seen[owner_of(point.node)] = true
	var parts: Array = play.player.world_parts()
	var window := Rect2(Vector2.ZERO, play.root.get_visible_rect().size)
	var camera: Camera3D = play.root.get_camera_3d()
	var lines: PackedStringArray = []
	var between := 0
	var behind: PackedStringArray = []
	var unasked := 0
	var until := Time.get_ticks_usec() + MOST_AWAY_US
	for part in parts:
		var node := owner_of(part.node)
		if not node or seen.has(node):
			continue
		seen[node] = true
		var middle: Vector3 = part.box.get_center()
		if camera.is_position_behind(middle):
			lines.append("%s is behind the camera" % play.short_path(node))
			continue
		var at := camera.unproject_position(middle)
		if not window.has_point(at):
			var sides: PackedStringArray = []
			if at.x < 0 or at.x >= window.end.x:
				sides.append("left" if at.x < 0 else "right")
			if at.y < 0 or at.y >= window.end.y:
				sides.append("above" if at.y < 0 else "below")
			lines.append("%s is outside the window, %s" % [play.short_path(node), " and ".join(sides)])
			continue
		# This goes through the whole world once more, so not for thousands.
		if behind.size() > MOST_AWAY or Time.get_ticks_usec() > until:
			unasked += 1
			continue
		play.watch.beat += 1
		var first: Node = play.player.drawn_at(at, parts)
		if first and owner_of(first) != node:
			behind.append("%s is behind %s at %d,%d" % [play.short_path(node), play.player.name_in_world(first), at.x, at.y])
		elif first:
			between += 1
	var hidden := play.root.find_children("*", "Node3D", true, false).filter(func(node): return not node.visible and node.get_parent() is Node3D and node.get_parent().is_visible_in_tree() and not str(node.name).contains("@"))
	lines = behind + lines
	if unasked:
		lines.insert(0, "%d more things are in the window, and may be behind something: to ask for all takes too long. `places X,Y X,Y` looks at a part" % unasked)
	if between:
		lines.append("%d more things are between the points, and `places 24x16` has more points" % between)
	if hidden:
		lines.insert(0, "hidden by the game: %s%s" % [", ".join(hidden.slice(0, 8).map(play.short_path)), ", .. %d in all" % hidden.size() if hidden.size() > 8 else ""])
	return lines


# The node itself or the first above it whose name was given by somebody. Null if that is the scene itself.
func owner_of(node: Node) -> Node:
	while node and str(node.name).contains("@"):
		node = node.get_parent()
	return null if node == play.current_scene or node == play.root else node
