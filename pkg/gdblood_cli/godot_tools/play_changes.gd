extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# What a player would see change: texts, what is shown, what can be pressed, nodes that come and go, the scene.

const MOST := 12                 # Lines in an answer.
const MOST_MEANWHILE := 4
const LONGEST := 60              # Letters of a text that only says which thing is meant.
const NEW_SECONDS := 5.0         # What a game shows for a moment is gone by then.
const FEW := 3                   # So many nodes of the 3D world are named, and more are counted.
const ONCE := " (changed once without input before)"
const FREE_TEXTS := 3            # What has said so many different things by itself may say anything.
const MAX_TRACKED_TRANSFORMS := 256  # Bound per-frame spatial diffs to protect large-scene performance.
# What a player reads and presses comes first.
enum {GAME, TEXT, BUTTON, PART, REST, HIDDEN, WORLD}

var play: SceneTree              # play_server.gd
var alone := {}                  # How often each thing changed while there was no input.
var last := {}
var command := ""               # The one that runs.
var camera_by := {}              # The last command that moved the camera, and the last that turned it.
var ahead: Array = []            # What changed in the frame before the last input, so not by it.
var clocks := {}                 # What surely moves by itself: it changed before any input, or at the end when all has come to rest.
var texts := {}                  # How many different things each text said by itself.
var is_settling := false
var dated := {}                  # How everything stood when `since` was brought up to date.
var since := {}                  # The frame in which a text was seen to change or appear, by the id of its node.
var restless := {}               # The last two frames in which it changed while there was no input.
var digits := RegEx.create_from_string("\\d+([.,:]\\d+)*")


# How everything stands now, by the nodes' ids.
func look() -> Dictionary:
	var seen := {}
	var tracked_transforms := 0
	var left: Array[Node] = [play.root]
	while left:
		var node: Node = left.pop_back()
		if node.name == "_GdBloodPlayOverlay":
			continue
		var text: Variant = play.handles.text_of(node) if (play.handles and node is LineEdit and node.secret) else node.get("text")
		var is_blood := ClassDB.class_get_api_type(node.get_class()) == ClassDB.API_EXTENSION
		var version: Variant = node.get("gdblood_state_version") if is_blood else null
		var xform: Variant = null
		if tracked_transforms < MAX_TRACKED_TRANSFORMS and (
			node is CharacterBody3D or node is RigidBody3D
			or node is CharacterBody2D or node is RigidBody2D
			or (is_blood and (node is Node3D or node is Node2D))
		):
			xform = node.global_transform
			tracked_transforms += 1
		seen[node.get_instance_id()] = {"path": play.short_path(node), "class": node.get_class(), "part": part_of(node),
			"parent": node.get_parent().get_instance_id() if node.get_parent() else 0,
			"text": text if text is String else null, "visible": node.get("visible"),
			"value": node.value if node is Range else null, "disabled": node.disabled if node is BaseButton else null,
			"on": node.button_pressed if node is BaseButton and node.toggle_mode and not node is OptionButton and not node is MenuButton else null,
			"version": version if version is int else null,
			"xform": xform}
		var children := node.get_children()
		children.reverse()       # So the answer is in the order of the tree.
		left.append_array(children)
	var camera := play.root.get_camera_3d()
	return {"scene": play.current_scene.get_instance_id() if play.current_scene else 0,
		"camera": camera.global_transform if camera else play.root.canvas_transform, "scene_name": str(play.current_scene.name) if play.current_scene else "none", "paused": play.paused, "nodes": seen}


func part_of(node: Node) -> int:
	if node is Node3D:
		return WORLD
	if node is CanvasItem:
		return HIDDEN if not node.is_visible_in_tree() else PART if node is Control else REST
	return REST


# What is different, as {key: {"line", "part", "count"}}. What changes by itself, such as a clock, has the same key each
# time, also after its scene was loaded anew. A text counts as the same if only its numbers differ: `77 min to go` is
# no reason to expect `Closed`.
func between(before: Dictionary, after: Dictionary) -> Dictionary:
	if before.scene != after.scene:
		return {"scene": {"line": "the scene is %s now, and was %s" % [after.scene_name, before.scene_name], "part": GAME, "count": 1, "more": ""}}
	var found := {}
	if before.paused != after.paused:
		add(found, "paused %s" % after.paused, GAME, "the game is paused" if after.paused else "the game is not paused any more")
	if typeof(before.camera) != typeof(after.camera) or not before.camera.is_equal_approx(after.camera):
		add(found, "camera", PART, "the camera %s" % ("moved" if before.camera is Transform2D or after.camera is Transform2D or before.camera.basis.is_equal_approx(after.camera.basis) else "turned"))
	for id in after.nodes:
		var now: Dictionary = after.nodes[id]
		if not before.nodes.has(id):
			# Its children come with it.
			if before.nodes.has(now.parent):
				add(found, "new %s %s" % [after.nodes[now.parent].path, now.class], now.part, "%s (%s) is new" % [named(id, now), now.class], content(id), id, now.path)
			continue
		var was: Dictionary = before.nodes[id]
		if now.text != was.text:
			add(found, "%s text %s" % [now.path, digits.sub(str(now.text), "#", true)], HIDDEN if now.part == HIDDEN else TEXT, "%s says %s, and said %s" % [now.path, play.player.names.readable(now.text, "look " + now.path) if now.text is String else "nothing", shorten(was.text)], "", id, now.path)
		if now.visible != was.visible:
			# A thing that is hidden now was a part of the screen.
			add(found, "%s visible %s" % [now.path, now.visible], was.part if now.part == HIDDEN else now.part, "%s is %s" % [named(id, now), "shown" if now.visible else "hidden"], content(id) if now.visible else "", id, now.path)
		if now.disabled != was.disabled:
			add(found, "%s disabled %s" % [now.path, now.disabled], HIDDEN if now.part == HIDDEN else BUTTON, "%s is %s" % [named(id, now), "disabled" if now.disabled else "enabled"], "", id, now.path)
		if now.on != was.on and now.on != null:
			add(found, "%s on %s" % [now.path, now.on], HIDDEN if now.part == HIDDEN else BUTTON, "%s is %s" % [named(id, now), "on" if now.on else "off"], "", id, now.path)
		if now.value != was.value:
			add(found, "%s value" % now.path, HIDDEN if now.part == HIDDEN else BUTTON, "%s is at %s, and was at %s" % [named(id, now), now.value, was.value], "", id, now.path)
		if now.version != null and was.version != null and now.version != was.version:
			add(found, "%s state" % now.path, REST, "the state of %s changed" % named(id, now), "", id, now.path)
		if now.xform != null and was.xform != null and typeof(now.xform) == typeof(was.xform) and not now.xform.is_equal_approx(was.xform):
			var moved_verb := "turned" if now.xform.origin.is_equal_approx(was.xform.origin) else "moved"
			add(found, "%s %s" % [now.path, moved_verb], REST, "%s %s" % [named(id, now), moved_verb], "", id, now.path)
	for id in before.nodes:
		var was: Dictionary = before.nodes[id]
		if not after.nodes.has(id) and after.nodes.has(was.parent):
			add(found, "gone %s %s" % [after.nodes[was.parent].path, was.class], was.part, "%s (%s) is gone" % [named(id, was), was.class], "", id, was.path)
	return found


# With its words, if Godot made up its name. It may be gone by now.
func named(id: int, entry: Dictionary) -> String:
	var node: Object = instance_from_id(id)
	if node and node.is_inside_tree():
		return play.player.names.label(node)
	return "%s %s" % [entry.path, shorten(entry.text)] if "@" in entry.path and entry.text else entry.path


# What a panel that appears says.
func content(id: int) -> String:
	var node: Object = instance_from_id(id)
	if not (node is Control or node is Window) or node is BaseButton:
		return ""
	var said: PackedStringArray = []
	for child in node.find_children("*", "Control", true, false):
		if said.size() < 6 and child.is_visible_in_tree() and not (child.get_parent() is BaseButton) and play.player.names.words(child):
			said.append(shorten(play.player.names.words(child)))
	return ", with %s%s" % [", ".join(said.slice(0, 5)), ", .. for `look %s`" % play.short_path(node) if said.size() > 5 else ""] if said else ""


# Many of a kind in one place, such as the rows of a list, are one line.
func add(found: Dictionary, key: String, part: int, line: String, more := "", node_id := 0, node_path := "") -> void:
	if not found.has(key):
		var handle := ""
		if node_id != 0 and play.handles:
			var obj: Object = instance_from_id(node_id)
			if obj != null and is_instance_valid(obj) and obj is Control:
				handle = play.handle_of(obj)
		found[key] = {"line": line, "part": part, "count": 0, "more": more, "handle": handle, "node": node_path, "node_id": node_id}
	found[key].count += 1


func shorten(text: Variant) -> String:
	return JSON.stringify(text if len(text) <= LONGEST else text.left(LONGEST) + "..") if text is String else "nothing"


# Looks once while nobody gives input, and counts what is different.
func notice() -> void:
	var now := look()
	if last:
		for key in count(last, now):
			find_clock(key)
	last = now


# For `play run`. What changes after an input may be its work, also if it goes on for a while, as a bar that fills up does. So
# only time without any input tells, and `find_clocks` lets some pass at the end.
func find_clock(key: String) -> void:
	if play.proofs.input_line != 0 or is_settling or clocks.has(key):
		return
	clocks[key] = true
	var text := key.find(" text ")
	if text > 0:
		var any := key.left(text) + " texts"
		texts[any] = texts.get(any, 0) + 1
		if texts[any] >= FREE_TEXTS:
			clocks[any] = true


func moves_by_itself(key: String) -> bool:
	var text := key.find(" text ")
	return clocks.has(key) or (text > 0 and clocks.has(key.left(text) + " texts"))


# Counts what is different, and returns the keys of that.
func count(before: Dictionary, after: Dictionary) -> Array:
	for id in date(after):
		restless[id] = (restless.get(id, []) + [play.frame]).slice(-2)
	var found := between(before, after)
	var keys := found.keys()
	for key in keys:
		alone[key] = alone.get(key, 0) + 1
		if play.handles:
			var count_ambient: int = play.handles.note_ambient(key)
			var entry: Dictionary = found[key]
			var nid := int(entry.get("node_id", 0))
			if nid != 0:
				play.handles.moving[nid] = Time.get_ticks_msec()
				if count_ambient >= 2:
					play.handles.known[nid] = true
		var text: int = key.find(" text ")
		if text > 0 and alone[key] == 1:
			var any: String = key.left(text) + " texts"
			alone[any] = alone.get(any, 0) + 1
			if play.handles:
				play.handles.note_ambient(any)
	return keys


# Remembers when texts changed or appeared, and returns which did.
func date(after: Dictionary) -> Array:
	var changed := []
	var before := dated
	dated = after
	if before.get("scene") != after.scene:
		since = {}
		return changed
	for id in after.nodes:
		var now: Dictionary = after.nodes[id]
		var was: Dictionary = before.nodes.get(id, {})
		if not was or now.text != was.text or (now.visible and not was.visible):
			since[id] = play.frame
			changed.append(id)
	return changed


# For how many seconds of the game a player has seen this as it is, or -1 if that is long, or it changes all the time.
# Between two commands no time passes, so a hint that fades after two seconds may be read an hour later.
func age(node: Node) -> float:
	var twice: Array = restless.get(node.get_instance_id(), [])
	if twice.size() == 2 and play.frame - twice[0] <= NEW_SECONDS * Engine.physics_ticks_per_second:
		return -1
	var newest := -1
	while node:
		newest = maxi(newest, since.get(node.get_instance_id(), -1))
		node = node.get_parent()
	var seconds := float(play.frame - newest) / Engine.physics_ticks_per_second
	return seconds if newest >= 0 and seconds <= NEW_SECONDS else -1.0


# Whether the number in its text went on by itself before. A hint that comes back by itself is none.
func is_clock(node: Node) -> bool:
	var form := digits.sub(play.player.names.text_of(node), "#", true)
	return "#" in form and alone.get("%s text %s" % [play.short_path(node), form], 0) >= 2


# How often this was seen without input. Once may have been a late effect of the input before.
func times_alone(key: String) -> int:
	var times: int = alone.get(key, 0)
	var text := key.find(" text ")
	if times < 2 and text > 0:
		var texts: int = alone.get(key.left(text) + " texts", 0)
		if texts >= FREE_TEXTS:
			return texts
	return times


# Lets time pass without input. A large game is not looked at in each frame, or it would take too long. That goes by its
# size and not by the clock, so `again` finds the same.
# With `is_over`, it ends in the first frame where that is true.
func pass_time(frames: int, is_over := Callable()) -> void:
	last = look()
	date(last)
	var first := last
	var is_held: bool = not play.player.kept.is_empty()
	var pause: int = 1 + last.nodes.size() / 200
	for i in frames:
		await play.frames(1)
		# It may come true in the last frame too.
		var is_done: bool = is_over.is_valid() and is_over.call()
		var ends := is_done or i == frames - 1
		if (i + 1) % pause == 0 or ends:
			if is_held:
				last = look()
				date(last)
			else:
				notice()
		if ends:
			var found := between(first, last)
			# What an input set going may show only now.
			if play.proofs.is_asked:
				note(found)
			play.reply.changed = lines_of(found, found.keys().filter(func(key): return found[key].part < WORLD and times_alone(key) < 2), MOST)
			for line in play.reply.changed.size():
				play.reply.changed[line] = play.reply.changed[line].trim_suffix(ONCE)
			return


# Fills in the answer: what changed during the input, and apart from it what is known to change without any.
func tell(before: Dictionary, after: Dictionary) -> void:
	date(after)
	var found := between(before, after)
	if found.has("camera") and command.get_slice(" ", 0) in ["drag", "wheel", "key", "action"]:
		camera_by[found.camera.line.get_slice(" ", 2)] = command
	var keys := {true: [], false: []}
	for key in found:
		keys[times_alone(key) >= 2].append(key)
	play.reply.changed = lines_of(found, keys[false], MOST)
	play.reply.meanwhile = lines_of(found, keys[true], MOST_MEANWHILE)
	var changed_handles: Array[Dictionary] = []
	for key in keys[false]:
		var entry: Dictionary = found[key]
		if entry.get("handle", ""):
			changed_handles.append({"handle": entry.handle, "node": entry.get("node", ""), "change": line_of(found, key)})
	if not changed_handles.is_empty():
		play.reply.changed_handles = changed_handles
	note(found)
	var only_ambient: bool = play.handles.update_only_by_itself(found.size(), keys[true].size()) if play.handles else (not found.is_empty() and keys[false].is_empty())
	if only_ambient:
		play.reply.only_by_itself = true
		play.reply.ambient_note = play.handles.AMBIENT_NOTE if play.handles else "All that changed has also changed without input before"
	if not keys[false]:
		play.reply.nothing = true


# Whoever proves something cannot take a clock for the work of an input. Under the mouse the world does not count: what lights
# up there is a node too.
func note(found: Dictionary) -> void:
	for key in found:
		if not moves_by_itself(key) and not key in ahead and (found[key].part != WORLD or play.proofs.has_no_mouse):
			play.proofs.note_late(key, line_of(found, key))


func lines_of(found: Dictionary, keys: Array, most: int) -> PackedStringArray:
	var lines: PackedStringArray = []
	var world := keys.filter(func(key): return found[key].part == WORLD)
	for part in WORLD:
		for key in keys:
			if found[key].part == part:
				lines.append(line_of(found, key))
	var is_many: bool = world.reduce(func(sum, key): return sum + found[key].count, 0) > FEW
	if not is_many:
		for key in world:
			lines.append(line_of(found, key))
	if lines.size() > most - int(is_many):
		var more := lines.size() - most + 1 + int(is_many)
		lines.resize(lines.size() - more)
		lines.append(".. and %d more changes. `look` says how it is now" % more)
	if is_many:
		var counts := {}
		for key in world:
			var word: String = found[key].line.get_slice(" is ", found[key].line.get_slice_count(" is ") - 1)
			counts[word] = counts.get(word, 0) + found[key].count
		lines.append("in the 3D world: " + ", ".join(counts.keys().map(func(word): return "%d nodes %s" % [counts[word], word])))
	return lines


func line_of(found: Dictionary, key: String) -> String:
	var change: Dictionary = found[key]
	var times := times_alone(key)
	return "%s%s%s%s" % [change.line, change.more, ", and %d more like it" % (change.count - 1) if change.count > 1 else "",
		"" if not times else ONCE if times == 1 else " (changed %d times without input before)" % times]
