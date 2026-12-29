extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
# What a player calls a thing. A game often draws a button itself, and then neither its text nor its node's name says
# what it is. What a screen reader or a tooltip says of it does.

const LONGEST := 60              # Letters of a name in an answer.

var play: SceneTree              # play_server.gd
var spaces := RegEx.create_from_string("\\s+")


# What stands on it, or else what it is called: the words of the labels in a button, the name for screen readers, the
# tooltip of a button, what an empty field asks for. Empty if nobody has said.
func words(node: Node) -> String:
	if not (node is LineEdit or node is TextEdit):
		var own := text_of(node)
		if own:
			return own
		if node is BaseButton:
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
	if node is RichTextLabel:
		return clean(node.get_parsed_text())
	var text: Variant = node.get("text")
	if not text is String:
		return ""
	return clean(node.atr(text) if node is Label or (node is Button and not node is OptionButton) else text)


func labels_in(node: Node) -> PackedStringArray:
	var found: PackedStringArray = []
	for child in node.get_children():
		if (child is CanvasItem and not child.visible) or child is Window or child is BaseButton:
			continue
		if (child is Label or child is RichTextLabel) and text_of(child):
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
		func(node): return node is Control and low in [clean(node.accessibility_name).to_lower(), clean(node.tooltip_text).to_lower()]]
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


# Controls in sight whose words have this somewhere in them, as lines. A strip that the game draws may hold much more
# than it says, and only a picture shows where.
func with_part(wanted: String) -> PackedStringArray:
	var low := clean(wanted).to_lower()
	var found: PackedStringArray = []
	for node in play.root.find_children("*", "Control", true, false):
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
