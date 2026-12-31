extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# Unified session core for `gdblood play`:
# 1. Stable `@N` session handle registry keyed by instance_id for the lifetime of the session.
# 2. Composite player-facing text extraction (`words_of`) and interactive control detection (`is_active`).
# 3. Ambient-motion tracking (`by_itself`, `moving`, `known`) and smart settle (`only_by_itself`).

const AMBIENT_NOTE := "All that changed has also changed without input before"
const DEFAULT_SETTLE_MAX_FRAMES := 12
const DEFAULT_SETTLE_QUIET_FRAMES := 2
const MAX_BY_ITSELF := 512
const MOVING_TTL_MS := 60000

var play: SceneTree              # play_server.gd
var numbers := {}                # instance_id (int) -> handle number N (int, 1-based)
var nodes := {}                  # handle number N (int) -> instance_id (int)
var moving := {}                 # instance_id or home key -> last tick msec it changed while settling
var known := {}                  # instance_id or home key -> true (known ambient movers; settle skips them)
var latest := {}                 # latest snapshot items dict
var there := {}                  # snapshot items dict when `known` was recorded
var by_itself := {}              # change key -> count of autonomous (non-input) changes
var only_by_itself := false      # true when the last action saw only known ambient changes
var _snapshot_count := 0

var _handle_re := RegEx.create_from_string("^@([1-9]\\d*)$")
var _spaces := RegEx.create_from_string("\\s+")


# ---------------------------------------------------------------------------
# 1. Stable `@N` session handle registry
# ---------------------------------------------------------------------------

func is_handle(token: String) -> bool:
	return _handle_re.search(token.strip_edges()) != null


func number_of(node: Object) -> int:
	if node == null or not is_instance_valid(node):
		return 0
	var id := node.get_instance_id()
	if not numbers.has(id):
		var n := numbers.size() + 1
		numbers[id] = n
		nodes[n] = id
	return int(numbers[id])


func handle_of(node: Object) -> String:
	var n := number_of(node)
	return "@%d" % n if n > 0 else ""


func is_known_handle(token: String) -> bool:
	var m := _handle_re.search(token.strip_edges())
	if m == null:
		return false
	return nodes.has(int(m.get_string(1)))


func node_for(token: String) -> Node:
	var m := _handle_re.search(token.strip_edges())
	if m == null:
		return null
	var n := int(m.get_string(1))
	if not nodes.has(n):
		return null
	var id := int(nodes[n])
	var obj: Object = instance_from_id(id)
	if obj == null or not is_instance_valid(obj) or not (obj is Node):
		return null
	var node := obj as Node
	return node if node.is_inside_tree() else null


# Explains why `node_for(token)` returned null: unknown handle, freed node, or detached node.
func why_missing(token: String) -> String:
	var trimmed := token.strip_edges()
	var m := _handle_re.search(trimmed)
	if m == null:
		return "there is no handle %s. `look` lists current handles" % trimmed
	var n := int(m.get_string(1))
	if not nodes.has(n):
		return "there is no handle %s. `look` lists current handles" % trimmed
	var obj: Object = instance_from_id(int(nodes[n]))
	if obj == null or not is_instance_valid(obj):
		return "%s is gone (the node was freed)" % trimmed
	if obj is Node and not (obj as Node).is_inside_tree():
		return "%s is detached (no longer in the scene tree)" % trimmed
	return "there is no handle %s. `look` lists current handles" % trimmed


# ---------------------------------------------------------------------------
# 2. Composite text (`words_of`) and interactive control detection (`is_active`)
# ---------------------------------------------------------------------------

func clean(text: String) -> String:
	return _spaces.sub(text, " ", true).strip_edges()


func is_field(node: Node) -> bool:
	return node is LineEdit or node is TextEdit


func has_rows(node: Node) -> bool:
	return node is ItemList or node is Tree or node is TabBar or node is TabContainer or node is PopupMenu or node is MenuBar


func listens(node: Node) -> bool:
	if not node.get_signal_connection_list("gui_input").is_empty():
		return true
	return node.get_script() != null and (node.has_method("_gui_input") or node.has_method("_GuiInput"))


func is_active(node: Node) -> bool:
	if node is BaseButton or is_field(node) or has_rows(node) or node is Slider or node is SpinBox or node is FoldableContainer:
		return true
	if not (node is Control) or node.mouse_filter == Control.MOUSE_FILTER_IGNORE or node is ScrollBar:
		return false
	return listens(node)


func text_of(node: Node) -> String:
	if node is LineEdit and node.secret:
		return "*".repeat(node.text.length())
	if node is RichTextLabel:
		return clean(node.get_parsed_text())
	if node is Label or (node is Button and not node is OptionButton):
		return clean(node.atr(node.text))
	if node is Window or node is FoldableContainer:
		return clean(node.atr(node.title))
	var text: Variant = node.get("text")
	return clean(text) if text is String else ""


# Gathers player-facing text for Label/Button/RichTextLabel/Window/FoldableContainer, masks
# LineEdit.secret as `*`, walks non-active children of composite BaseButtons / clickable Controls
# built from Panels+Labels, and falls back to accessibility_name and tooltip_text.
func words_of(node: Node) -> String:
	if node == null:
		return ""
	var own := text_of(node)
	if not own.is_empty():
		return own
	if is_field(node):
		if node is Control:
			for fallback in [node.accessibility_name, node.get("placeholder_text")]:
				if fallback is String and not clean(fallback).is_empty():
					return clean(fallback)
		return ""
	if node is BaseButton or (node is Control and listens(node)):
		var parts: PackedStringArray = []
		_gather_words(node, parts)
		if not parts.is_empty():
			return clean(" ".join(parts))
	if node is Control:
		if not clean(node.accessibility_name).is_empty():
			return clean(node.accessibility_name)
		if (node is BaseButton or is_active(node)) and not clean(node.tooltip_text).is_empty():
			return clean(node.tooltip_text)
	return ""


func _gather_words(node: Node, parts: PackedStringArray) -> void:
	for child in node.get_children(true):
		if (child is CanvasItem and not child.visible) or (child is CanvasLayer and not child.visible) or child is Window or is_active(child):
			continue
		var child_text := text_of(child)
		if not child_text.is_empty():
			parts.append(child_text)
		_gather_words(child, parts)


# ---------------------------------------------------------------------------
# 3. Smart settle & ambient-motion tracker (`by_itself`, `moving`, `known`)
# ---------------------------------------------------------------------------

func note_ambient(key: String) -> int:
	if not by_itself.has(key) and by_itself.size() >= MAX_BY_ITSELF:
		_prune_by_itself()
	var count := int(by_itself.get(key, 0)) + 1
	by_itself[key] = count
	return count


func _prune_by_itself() -> void:
	var target := MAX_BY_ITSELF / 2
	for key in by_itself.keys():
		if by_itself.size() <= target:
			return
		if int(by_itself[key]) < 2:
			by_itself.erase(key)
	for key in by_itself.keys():
		if by_itself.size() <= target:
			return
		by_itself.erase(key)


func prune(now_ms := -1) -> void:
	var now: int = Time.get_ticks_msec() if now_ms < 0 else now_ms
	for key in moving.keys():
		var stale := now - int(moving[key]) > MOVING_TTL_MS
		var dead := key is int and not is_instance_valid(instance_from_id(key))
		if stale or dead:
			moving.erase(key)
	for key in known.keys():
		if key is int and not is_instance_valid(instance_from_id(key)):
			known.erase(key)
	if by_itself.size() > MAX_BY_ITSELF:
		_prune_by_itself()


func ambient_count(key: String) -> int:
	return int(by_itself.get(key, 0))


func snapshot() -> Dictionary:
	_snapshot_count += 1
	if _snapshot_count % 64 == 0 or moving.size() > 256:
		prune()
	var items := {}
	if play == null or play.root == null:
		return {"items": items, "scene": 0, "paused": false}
	var stack: Array = [[play.root, 0]]
	while not stack.is_empty():
		var pair: Array = stack.pop_back()
		var node: Node = pair[0]
		var above: int = pair[1]
		if node.name == "_GdBloodPlayOverlay":
			continue
		if node is CanvasItem and not node.visible:
			continue
		if node is CanvasLayer and not node.visible:
			continue
		if node is Window and node != play.root and not node.visible:
			continue
		if node is Control or (node is Window and node != play.root):
			var id := node.get_instance_id()
			var own := [node.position, node.size]
			var place_hash := 0
			if node is Control:
				own.append_array([node.scale, node.rotation])
				place_hash = hash(node.get_global_transform_with_canvas())
			items[id] = {
				"above": above,
				"text": text_of(node),
				"own": own,
				"place": place_hash,
				"tint": node.modulate if node is Control else Color.WHITE,
				"class": node.get_class(),
			}
			above = id
			if node is ScrollBar:
				continue
		var children := node.get_children()
		for i in range(children.size() - 1, -1, -1):
			stack.append([children[i], above])
	return {
		"items": items,
		"scene": play.current_scene.get_instance_id() if play.current_scene else 0,
		"paused": play.paused,
	}


func home_of(item: Dictionary) -> String:
	return "%d %s" % [int(item.get("above", 0)), str(item.get("class", ""))]


func is_known_mover(id: int, items: Dictionary) -> bool:
	if known.has(id):
		return true
	var cur := id
	while items.has(cur) and not there.has(cur):
		if known.has(home_of(items[cur])):
			return true
		cur = int(items[cur].get("above", 0))
	return false


func has_novel_motion(old: Dictionary, cur: Dictionary) -> bool:
	var now := Time.get_ticks_msec()
	var old_items: Dictionary = old.get("items", {})
	var cur_items: Dictionary = cur.get("items", {})
	var novel := int(old.get("scene", 0)) != int(cur.get("scene", 0))
	latest = cur_items
	for id in cur_items:
		var item: Dictionary = cur_items[id]
		if not old_items.has(id) or old_items[id].hash() != item.hash():
			moving[id] = now
			if not old_items.has(id) and (int(item.above) == 0 or old_items.has(item.above)):
				moving[home_of(item)] = now
			if not is_known_mover(id, cur_items):
				novel = true
	for id in old_items:
		var item: Dictionary = old_items[id]
		if not cur_items.has(id) and (int(item.above) == 0 or cur_items.has(item.above)):
			moving[home_of(item)] = now
			if not (known.has(id) or known.has(home_of(item))):
				novel = true
	return novel


func mark_ambient_moving(within_ms: int) -> Array[String]:
	var now := Time.get_ticks_msec()
	prune(now)
	var recent: Array = []
	for key in moving:
		if now - int(moving[key]) <= within_ms:
			recent.append(key)
	var marked: Array[String] = []
	for key in recent:
		known[key] = true
		if key is int:
			var obj: Object = instance_from_id(key)
			if obj != null and is_instance_valid(obj) and obj is Node:
				marked.append(handle_of(obj))
		elif key is String:
			marked.append(key)
	there = latest.duplicate()
	return marked


# Steps frames until `quiet_frames` consecutive frames have no novel (non-ambient) motion, or
# `max_frames` is reached (at which point persistent movers are recorded in `known` so future
# settles finish immediately without stalling on ambient clocks/spinners/pulsing animations).
func settle(max_frames: int = DEFAULT_SETTLE_MAX_FRAMES, quiet_frames: int = DEFAULT_SETTLE_QUIET_FRAMES) -> Dictionary:
	var prev := snapshot()
	var quiet := 0
	var stepped := 0
	var began := Time.get_ticks_msec()
	while stepped < max_frames and quiet < quiet_frames:
		await play.frames(1)
		stepped += 1
		var cur := snapshot()
		if has_novel_motion(prev, cur):
			quiet = 0
		else:
			quiet += 1
		prev = cur
	var ambient: Array[String] = []
	var settled := quiet >= quiet_frames
	if not settled:
		ambient = mark_ambient_moving(maxi(250, Time.get_ticks_msec() - began + 50))
	return {
		"frames": stepped,
		"settled": settled,
		"ambient": ambient,
	}


func update_only_by_itself(total_changes: int, ambient_changes: int) -> bool:
	only_by_itself = total_changes > 0 and ambient_changes == total_changes
	return only_by_itself
