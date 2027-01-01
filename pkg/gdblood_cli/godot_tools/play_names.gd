extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# What a player calls a thing. A game often draws a button itself, and then neither its text nor its node's name says
# what it is. What a screen reader or a tooltip says of it does.

const LONGEST := 60              # Letters of a name in an answer.
const READABLE := 300            # Letters of a text that a player reads. What a game explains is often one long sentence.

var play: SceneTree              # play_server.gd
var spaces := RegEx.create_from_string("\\s+")


# What stands on it, or else what it is called: the words of the labels in a button, the name for screen readers, the
# tooltip of a button, what an empty field asks for. Empty if nobody has said.
func words(node: Node) -> String:
	if not (node is LineEdit or node is TextEdit):
		var own := text_of(node)
		if own:
			return own
		if node is BaseButton or (node is Control and play.handles and play.handles.listens(node)):
			var inside := labels_in(node)
			if inside:
				return clean(" ".join(inside))
	if not node is Control:
		return ""
	for said in [node.accessibility_name, node.get("placeholder_text"), node.tooltip_text if node is BaseButton or play.player.listens(node) else ""]:
		if said is String and clean(said):
			return clean(said)
	return ""


func text_of(node: Node) -> String:
	if play.handles:
		return play.handles.text_of(node)
	if node is RichTextLabel:
		return clean(node.get_parsed_text())
	var text: Variant = node.get("text")
	if not text is String:
		return ""
	return clean(node.atr(text) if node is Label or (node is Button and not node is OptionButton) else text)


func labels_in(node: Node) -> PackedStringArray:
	var found: PackedStringArray = []
	for child in node.get_children():
		var child_active: bool = play.handles.is_active(child) if play.handles else (child is BaseButton)
		if (child is CanvasItem and not child.visible) or child is Window or child_active:
			continue
		if text_of(child):
			found.append(text_of(child))
		found.append_array(labels_in(child))
	return found


# In one line, with one space between two words.
func clean(text: String) -> String:
	return spaces.sub(text, " ", true).strip_edges()


# Those of `nodes` that are called this. The exact name counts before one with other capitals, and that before what is
# only said about a button that has a text. What is shown counts before all that is hidden.
func called(wanted: String, nodes: Array) -> Array[Node]:
	var name := clean(wanted)
	var low := name.to_lower()
	var ways: Array[Callable] = [
		func(node): return wanted in [str(node.name), play.short_path(node), str(node.get_path())] or name in names_of(node),
		func(node): return Array(names_of(node)).any(func(one): return one.to_lower() == low),
		func(node): return node is Control and low in [clean(node.accessibility_name).to_lower(), clean(node.tooltip_text).to_lower()],
		# `"Halftime.."` for a text that goes on, as an answer writes one that it cuts.
		func(node): return low.ends_with("..") and low.length() > 2 and Array(names_of(node)).any(func(one): return one.to_lower().begins_with(low.trim_suffix("..")))]
	var hidden: Array[Node] = []
	if not name:
		return hidden
	for way in ways:
		var found: Array[Node] = []
		found.assign(nodes.filter(way))
		var shown := found.filter(is_shown)
		if shown:
			found.assign(shown)
			return found
		if not hidden:
			hidden = found
	return hidden


func names_of(node: Node) -> PackedStringArray:
	var names: PackedStringArray = [words(node)]
	if node is BaseButton:
		# What the code calls it, in a game that is translated.
		names.append(clean(str(node.get("text"))) if "text" in node else "")
		names.append_array(labels_in(node))
	return names


func is_shown(node: Node) -> bool:
	return node.is_visible_in_tree() if node is CanvasItem else true


# A node in an answer. Godot makes up a name such as `@Button@111` for one that got none, and that tells nobody anything.
func label(node: Node) -> String:
	var path: String = play.short_path(node)
	var said := words(node) if "@" in path else ""
	return "%s %s" % [path, quoted(said)] if said else path


func quoted(text: String) -> String:
	return JSON.stringify(text if text.length() <= LONGEST else text.left(LONGEST) + "..")


# A text for reading. If it is cut, this says how long it is and what shows the rest.
func readable(text: String, whole: String) -> String:
	return JSON.stringify(text) if text.length() <= READABLE else "%s (%d letters, and `%s` has them all)" % [JSON.stringify(text.left(READABLE) + ".."), text.length(), whole]


func _in_overlay(node: Node) -> bool:
	var cur: Node = node
	while cur != null:
		if cur.name == "_GdBloodPlayOverlay":
			return true
		cur = cur.get_parent()
	return false


# Controls in sight whose words have this somewhere in them, as lines. A strip that the game draws may hold much more
# than it says, and only a picture shows where.
func with_part(wanted: String) -> PackedStringArray:
	var low := clean(wanted).to_lower()
	var found: PackedStringArray = []
	for node in play.root.find_children("*", "Control", true, false):
		if _in_overlay(node):
			continue
		if node.is_visible_in_tree() and low in words(node).to_lower() and found.size() < 8:
			var line := "%s %s" % [play.short_path(node), quoted(words(node))]
			if not text_of(node) and not node is BaseButton:
				var from: Dictionary = play.player.way_to(node, Vector2.ZERO)
				var to: Dictionary = play.player.way_to(node, node.size)
				# In a viewport that only the game shows somewhere, a place in the window means nothing.
				if not from.outlet:
					line += " from %d,%d to %d,%d, which the game draws: `shot` shows its parts, and `click x,y` takes one" % [from.at.x, from.at.y, to.at.x, to.at.y]
			found.append(line)
	return found


# What a player can read and use, a line for each: `"Lemons" @Button@157 on at 1180,750`. Of `top` itself, nothing is cut.
func on_screen(top: Node = null, interactive_only := false, filter_text := "", max_depth := -1) -> PackedStringArray:
	var lines: PackedStringArray = []
	var player: RefCounted = play.player
	var is_filtered := interactive_only or not filter_text.is_empty() or max_depth >= 0
	var filter_low := filter_text.to_lower()
	player.changes.date(player.changes.look())
	var exclusive: Window = player.taker()
	if exclusive and not is_filtered:
		lines.append("%s is open and takes all input" % label(exclusive))
	if play.paused and not is_filtered:
		lines.append("the game is paused")
	if (top is CanvasItem or top is Node3D) and not top.is_visible_in_tree():
		lines.append("%s is hidden" % label(top))
	var depth_base: Node = top if top else (play.current_scene if play.current_scene else play.root)
	var away := 0
	for node in ([top] if top is Control else []) + (top if top else play.root).find_children("*", "Control", true, false):
		if _in_overlay(node):
			continue
		if not node.is_visible_in_tree() or node is ScrollBar or (node.get_parent() is BaseButton and not node is BaseButton):
			continue
		if max_depth >= 0 and _relative_depth(node, depth_base) > max_depth:
			continue
		var is_active: bool = play.handles.is_active(node) if play.handles else (node is BaseButton or node is Range or node is LineEdit or node is TextEdit or node is ItemList or node is TabBar or node is Tree)
		var node_listens: bool = play.handles.listens(node) if play.handles else player.listens(node)
		var draws: bool = not is_active and not text_of(node) and node_listens and words(node) != ""
		if interactive_only:
			if not (is_active or draws):
				continue
		elif not (is_active or draws or text_of(node)):
			continue
		if not filter_low.is_empty() and not matches_filter(node, filter_low):
			continue
		if not player.is_in_sight(node):
			away += 1
			continue
		lines.append(line_of(node, draws, node == top))
	if not is_filtered and Array(lines).any(func(line): return ", new for " in line):
		lines.append("The game's time stands still between commands, so what it shows only for a moment is still there. `step 120` lets two seconds pass")
	if away and not is_filtered:
		lines.append("%d more are out of sight, and `press` scrolls to them" % away)
	if not top and not interactive_only:
		var thing_lines: PackedStringArray = play.player.things.lines()
		if filter_low.is_empty():
			lines.append_array(thing_lines)
		else:
			for tl in thing_lines:
				if tl.to_lower().contains(filter_low):
					lines.append(tl)
	var world := play.root.find_children("*", "Node3D", true, false).filter(func(node): return node.is_visible_in_tree() and not _in_overlay(node)).size()
	if world and not top and not is_filtered:
		lines.append("and %d visible nodes in the 3D world, for `places`, `shot` and `tree`" % world)
	return lines


func matches_filter(node: Node, filter_low: String) -> bool:
	if str(node.name).to_lower().contains(filter_low):
		return true
	if play.short_path(node).to_lower().contains(filter_low):
		return true
	if node.get_class().to_lower().contains(filter_low):
		return true
	if words(node).to_lower().contains(filter_low):
		return true
	if text_of(node).to_lower().contains(filter_low):
		return true
	return false


func _relative_depth(node: Node, base: Node) -> int:
	if node == base:
		return 0
	var d := 0
	var cur: Node = node
	while cur != null:
		if cur == base:
			return d
		if cur == play.root:
			return d
		d += 1
		cur = cur.get_parent()
	return d


func line_of(node: Control, draws: bool, is_whole := false) -> String:
	var said := words(node)
	var path: String = play.short_path(node)
	var show := func(text: String) -> String: return JSON.stringify(text) if is_whole else readable(text, "look " + path)
	var line := "%s %s" % [show.call(said), path] if said else path
	var tip := clean(node.get_tooltip(node.size / 2))
	if node is LineEdit or node is TextEdit:
		line += " says %s" % show.call("*".repeat(node.text.length()) if node is LineEdit and node.secret else node.text)
	if node is BaseButton:
		if node.toggle_mode and not node is OptionButton and not node is MenuButton:
			line += " on" if node.button_pressed else " off"
		if node.disabled:
			line += " DISABLED"
			tip = play.player.tip_of(node)
	elif node is Range:
		line += " at %s of %s to %s" % [node.value, node.min_value, node.max_value]
	elif node is ItemList or node is TabBar:
		var rows: Array = range(node.tab_count if node is TabBar else node.item_count).map(func(i): return quoted(play.player.text_of(node, i)))
		line += " has %s%s" % [", ".join(rows if is_whole else rows.slice(0, 12)), ", .. %d in all, for `look %s`" % [rows.size(), path] if rows.size() > 12 and not is_whole else ""]
	if tip and tip != said:
		line += "%s %s" % [":" if node is BaseButton and node.disabled else " with the tooltip", show.call(tip)]
	var area: Rect2 = node.get_global_transform_with_canvas() * Rect2(Vector2.ZERO, node.size)
	var handle: String = play.handle_of(node)
	var tag := " [%s]" % handle if handle else ""
	var age: float = play.player.changes.age(node) if text_of(node) and not node is BaseButton else -1.0
	if age >= 0:
		return line + " at %d,%d, new for %.1f s of the game%s" % [area.get_center().x, area.get_center().y, age, tag]
	if draws:
		return line + " from %d,%d to %d,%d, drawn by the game%s" % [area.position.x, area.position.y, area.end.x, area.end.y, tag]
	return line + " at %d,%d%s" % [area.get_center().x, area.get_center().y, tag]


# Structured handle metadata for visible controls on screen: {"@1": {"path", "class", "words", "active"}}.
func handles_on_screen(top: Node = null, interactive_only := false, filter_text := "", max_depth := -1) -> Dictionary:
	var result := {}
	var player: RefCounted = play.player
	var filter_low := filter_text.to_lower()
	var depth_base: Node = top if top else (play.current_scene if play.current_scene else play.root)
	for node in ([top] if top is Control else []) + (top if top else play.root).find_children("*", "Control", true, false):
		if not node.is_visible_in_tree() or node is ScrollBar or (node.get_parent() is BaseButton and not node is BaseButton):
			continue
		if max_depth >= 0 and _relative_depth(node, depth_base) > max_depth:
			continue
		var is_active: bool = play.handles.is_active(node) if play.handles else (node is BaseButton or node is Range or node is LineEdit or node is TextEdit or node is ItemList or node is TabBar or node is Tree)
		var node_listens: bool = play.handles.listens(node) if play.handles else player.listens(node)
		var draws: bool = not is_active and not text_of(node) and node_listens and words(node) != ""
		if interactive_only:
			if not (is_active or draws):
				continue
		elif not (is_active or draws or text_of(node)):
			continue
		if not filter_low.is_empty() and not matches_filter(node, filter_low):
			continue
		if not player.is_in_sight(node):
			continue
		var handle: String = play.handle_of(node)
		if handle:
			result[handle] = {
				"path": play.short_path(node),
				"class": node.get_class(),
				"words": play.handles.words_of(node) if play.handles else words(node),
				"active": is_active,
			}
	return result
