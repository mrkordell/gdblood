extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# The player of `gdblood play`: mouse and keyboard. Input arrives as from a real device, at the start of a frame, and the
# answer says what came of it, not what was tried. Places are the game's own, as `tree` shows them; a window may be
# larger or smaller than that.

# Signals that say nothing about what a click did.
const QUIET := ["draw", "resized", "item_rect_changed", "minimum_size_changed", "maximum_size_changed", "theme_changed", "size_flags_changed",
	"mouse_entered", "mouse_exited", "focus_exited", "property_list_changed", "script_changed", "renamed", "ready",
	"tree_entered", "tree_exiting", "tree_exited", "child_entered_tree", "child_exiting_tree", "child_order_changed",
	"replacing_by", "editor_description_changed", "editor_state_changed", "pre_sort_children", "sort_children"]
const SMALL := ["gui_input", "button_down", "button_up", "focus_entered", "visibility_changed", "hidden"]

const MOUSE_BUTTONS := {"left": MOUSE_BUTTON_LEFT, "right": MOUSE_BUTTON_RIGHT, "middle": MOUSE_BUTTON_MIDDLE}
const WHEEL := {"up": MOUSE_BUTTON_WHEEL_UP, "down": MOUSE_BUTTON_WHEEL_DOWN, "left": MOUSE_BUTTON_WHEEL_LEFT, "right": MOUSE_BUTTON_WHEEL_RIGHT}
const MODIFIERS := {"ctrl": [KEY_CTRL, KEY_MASK_CTRL], "shift": [KEY_SHIFT, KEY_MASK_SHIFT], "alt": [KEY_ALT, KEY_MASK_ALT], "meta": [KEY_META, KEY_MASK_META]}
const DRAG_FRAMES := 10
const SPOTS := 24                 # So many places of a mesh are tried for one that nothing covers.
const MOST_NAMED := 40           # Buttons in an answer that lists them.
# Where on a button to try, in parts of its size, when its middle is covered.
const STEPS := [0.5, 0.3, 0.7, 0.1, 0.9]

var play: SceneTree              # play_server.gd
var changes: RefCounted
var names: RefCounted            # play_names.gd
var things: RefCounted           # play_things.gd
var is_hovering := false
var mouse := Vector2.ZERO
var has_hinted := false          # Once in a session is enough.
# After a word: the end, or a space, with nothing but marks between: `Save (F5)`, but not the `Don't` for `Don`.
var end_of_word := RegEx.create_from_string("^[^\\s\\p{L}\\p{N}_]*(\\s|$)")
var _type_handle_re := RegEx.create_from_string("^(@[1-9]\\d*)\\s+([\\s\\S]+)$")
var kept := {}                   # What `hold` keeps down: {"left": {"button"}, "W": {"key"}, "shift": {"modifier"}}.
var outlet_now: Viewport = null  # The viewport that got the last movement.
var held := 0                    # The mask of the mouse buttons that are down.
var modifiers := 0               # The mask of the keys such as Shift that are down.
var is_injecting := false        # True while `play` itself pushes a synthetic input event.


# Events. `outlet` is the viewport that gets them, or null for the game's window.

func move(at: Vector2, outlet: Viewport = null) -> void:
	var event := InputEventMouseMotion.new()
	event.button_mask = held
	event.relative = at - mouse
	mouse = at
	outlet_now = outlet
	send(event, at, outlet)


func turn(button: int, is_down: bool, at: Vector2, outlet: Viewport = null) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = button
	event.pressed = is_down
	if button <= MOUSE_BUTTON_MIDDLE:
		held = held | (1 << (button - 1)) if is_down else held & ~(1 << (button - 1))
	event.button_mask = held
	send(event, at, outlet)


func send(event: InputEventMouse, at: Vector2, outlet: Viewport, force_counts := false) -> void:
	modify(event, modifiers)
	# A mouse that only passes by lights things up, and nobody meant that.
	var counts := force_counts or not event is InputEventMouseMotion or held != 0 or is_hovering
	if outlet:
		var to_vp: Transform2D = outlet.get_final_transform()
		event.position = to_vp * at
		event.global_position = event.position
		if event is InputEventMouseMotion:
			event.relative = to_vp.basis_xform(event.relative)
			event.screen_relative = event.relative
		if counts:
			play.proofs.around(_push_vp_input.bind(outlet, event, true), outlet, control_at(at, outlet))
		else:
			_push_vp_input(outlet, event, true)
		return
	var to_window: Transform2D = play.root.get_final_transform()
	event.position = to_window * at
	event.global_position = event.position
	if event is InputEventMouseMotion:
		event.relative = to_window.basis_xform(event.relative)
		event.screen_relative = event.relative
	if counts:
		play.proofs.around(give.bind(event), play.root, control_at(at, null))
	else:
		give(event)


func _push_vp_input(viewport: Viewport, event: InputEvent, in_local_coords := false) -> void:
	var t0 := Time.get_ticks_usec()
	viewport.push_input(event, in_local_coords)
	if play.perf:
		play.perf.add_input_work(Time.get_ticks_usec() - t0)


func give(event: InputEvent) -> void:
	is_injecting = true
	var t0 := Time.get_ticks_usec()
	Input.parse_input_event(event)
	Input.flush_buffered_events()
	if play.perf:
		play.perf.add_input_work(Time.get_ticks_usec() - t0)
	is_injecting = false


func send_key(code: int, is_down: bool, unicode := 0) -> void:
	var event := InputEventKey.new()
	event.keycode = code & KEY_CODE_MASK
	event.physical_keycode = event.keycode
	modify(event, code | modifiers)
	event.unicode = unicode
	event.pressed = is_down
	play.proofs.around(give.bind(event), play.root, null)


func modify(event: InputEventWithModifiers, mask: int) -> void:
	event.ctrl_pressed = mask & KEY_MASK_CTRL
	event.shift_pressed = mask & KEY_MASK_SHIFT
	event.alt_pressed = mask & KEY_MASK_ALT
	event.meta_pressed = mask & KEY_MASK_META


# Does something while keys such as Shift are down. A game may ask the event or the keyboard.
func holding(keys: PackedStringArray, act: Callable) -> void:
	# `hold shift` keeps it down after this too.
	keys = Array(keys).filter(func(key_name): return not kept.has(key_name))
	for key_name in keys:
		modifiers |= MODIFIERS[key_name][1]
		send_key(MODIFIERS[key_name][0], true)
	await act.call()
	for key_name in keys:
		modifiers &= ~MODIFIERS[key_name][1]
		send_key(MODIFIERS[key_name][0], false)


# After a command that broke off, for example because the game freed the viewport in the middle of a drag. What `hold` keeps
# down stays.
func release_all() -> void:
	for button_name in MOUSE_BUTTONS:
		if held & (1 << (MOUSE_BUTTONS[button_name] - 1)) and not kept.has(button_name):
			turn(MOUSE_BUTTONS[button_name], false, mouse, outlet_now if is_instance_valid(outlet_now) else null)
	for key_name in MODIFIERS:
		if modifiers & MODIFIERS[key_name][1] and not kept.has(key_name):
			modifiers &= ~MODIFIERS[key_name][1]
			send_key(MODIFIERS[key_name][0], false)


# What is down over several commands

# `hold 700,450 right shift`, `hold W`, `hold Ctrl+W`. A name that a key has is the key, and `hold "W"` is a thing.
func hold(what: String) -> void:
	var keys := keys_in(what)
	if keys:
		var free := keys.filter(func(name): return not kept.has(name))
		if not free or kept.has(keys[-1]):
			play.reply.error = "%s is held already" % label_of(keys[-1])
			return
		play.proofs.has_no_mouse = true
		await with_changes(keep_keys.bind(free))
		play.reply.text = "holds %s" % " and ".join(free.map(label_of))
		return
	var split := split_hands(what)
	if not split[0]:
		play.reply.error = "write it as: hold 700,450, hold Crate right shift, or hold W"
		return
	var place: Dictionary = await place_of(split[0])
	if place:
		await with_changes(keep_button.bind(place, split[1]))


# The keys of `W`, `shift`, `Ctrl+W` or `key Left` by the names that `kept` has for them, the last one last.
func keys_in(what: String) -> Array:
	what = what.trim_prefix("key ").strip_edges()
	var low := what.to_lower()
	if MODIFIERS.has(low):
		return [low]
	var code := key_called(what)
	if not code & KEY_CODE_MASK:
		return []
	var last := OS.get_keycode_string(code & KEY_CODE_MASK)
	return MODIFIERS.keys().filter(func(name): return code & MODIFIERS[name][1]) + [last.to_lower() if MODIFIERS.has(last.to_lower()) else last]


# `left` is the button of the mouse, and `Left` also a key.
func label_of(name: String) -> String:
	return "key " + name if not kept.get(name, {}).has("button") and MOUSE_BUTTONS.has(name.to_lower()) else name


func keep_keys(names: Array) -> void:
	for name in names:
		await keep_key(name, 0 if MODIFIERS.has(name) else key_called(name))


# What a key types. With Ctrl, Alt or Meta it is a command and no letter.
func letter_of(code: int) -> int:
	var letter := code & KEY_CODE_MASK
	return letter if letter >= 32 and letter < 127 and not (code | modifiers) & (KEY_MASK_CTRL | KEY_MASK_ALT | KEY_MASK_META) else 0


func keep_key(name: String, code: int) -> void:
	if MODIFIERS.has(name):
		kept[name] = {"modifier": true}
		modifiers |= MODIFIERS[name][1]
		send_key(MODIFIERS[name][0], true)
	else:
		kept[name] = {"key": code}
		send_key(code, true, letter_of(code))
	await play.frames(2)


func keep_button(place: Dictionary, hands: Dictionary) -> void:
	move(place.at, place.outlet)
	if not things.is_still(place):
		return
	var hit := control_at(place.at, place.outlet)
	if hit is BaseButton and hit.disabled:
		play.reply.error = is_disabled(hit)
		return
	for name in hands.keys:
		if not kept.has(name):
			await keep_key(name, 0)
	var on := ", on %s (%s)" % [name_of(hit), play.kind_of(hit)] if hit else ", on no Control"
	if not things.stops(hit):
		on += in_world(place)
	kept[hands.button] = {"button": true}
	turn(MOUSE_BUTTONS[hands.button], true, place.at, place.outlet)
	await play.frames(2)
	play.reply.text = "holds %s%s at %d,%d%s" % [hands.button, with_keys(hands), place.at.x, place.at.y, on]


# `release` for all, or `release right`, `release W`. If both the button and the arrow key are held, `release mouse right` or
# `release key Right`.
func release(what: String) -> void:
	var names := kept.keys()
	if what:
		var low := what.to_lower()
		var button := [low.trim_prefix("mouse ")].filter(func(name): return MOUSE_BUTTONS.has(name) and kept.has(name))
		var keys := keys_in(what).filter(func(name): return kept.has(name) and not name in button)
		if button and keys:
			play.reply.error = "the button %s of the mouse and the key %s are held. Say `release mouse %s` or `release key %s`" % [button[0], keys[0], button[0], keys[0]]
			return
		names = button + keys
	if not names:
		play.reply.error = "%s is not held" % what if what and kept else "nothing is held"
		return
	await with_changes(let_go_and_wait.bind(names))


func let_go_and_wait(names: Array) -> void:
	play.reply.text = let_go(names)
	await play.frames(2)


# Returns what was let go, and where: a button that goes up may well build something.
func let_go(names: Array) -> String:
	var said: PackedStringArray = []
	# The mouse first, as a game reads the keys then, and Ctrl and its like last.
	var kinds := ["button", "key", "modifier"]
	names.sort_custom(func(a, b): return kinds.find(kept[a].keys()[0]) < kinds.find(kept[b].keys()[0]))
	for name in names:
		var one: Dictionary = kept[name]
		kept.erase(name)
		if one.has("button"):
			turn(MOUSE_BUTTONS[name], false, mouse, outlet_now if is_instance_valid(outlet_now) else null)
			said.append("%s at %d,%d" % [name, mouse.x, mouse.y])
		elif one.has("key"):
			send_key(one.key, false)
			said.append("key " + name if MOUSE_BUTTONS.has(name.to_lower()) else name)
		else:
			modifiers &= ~MODIFIERS[name][1]
			send_key(MODIFIERS[name][0], false)
			said.append(name)
	return "released %s" % " and ".join(said) if said else ""


func held_line() -> String:
	return ", ".join(kept.keys().map(func(name): return "%s at %d,%d" % [name, mouse.x, mouse.y] if kept[name].has("button") else label_of(name)))


# Whether a command would press what is held already, or drag it about.
func is_taken(verb: String, rest: String) -> bool:
	var name := ""
	match verb:
		"press":
			name = "left"
		"click", "click-world", "drag", "hold":
			if verb != "hold" or not keys_in(rest):
				name = split_hands(rest)[1].get("button", "")
		"drag-world":
			var dw_tokens := Array(rest.split(" ", false)).map(func(t): return t.to_lower())
			name = "right" if "right" in dw_tokens else "middle" if "middle" in dw_tokens else "left"
		"key":
			var keys := keys_in(rest)
			name = keys[-1] if keys else ""
		"places":
			var buttons := kept.keys().filter(func(one): return kept[one].has("button"))
			if buttons and "hover" in rest.split(" "):
				play.reply.error = "%s is held, and the mouse would drag over all points. `release` first, or use `places` without hover" % buttons[0].capitalize()
				return true
	if not kept.has(name):
		return false
	play.reply.error = "%s is held already, so `%s` cannot press it. `release` first" % [label_of(name), verb]
	return true


# What an input says at its end: `right`, `shift`, `ctrl+right`. {"button", "keys"}, or nothing if a word is something else.
func read_hands(words: Array, takes_button := true) -> Dictionary:
	var hands := {"button": "left", "keys": PackedStringArray()}
	for word in words:
		for one in word.to_lower().split("+"):
			if MODIFIERS.has(one):
				if not hands.keys.has(one):
					hands.keys.append(one)
			elif takes_button and MOUSE_BUTTONS.has(one):
				hands.button = one
			else:
				return {}
	return hands


# `right-clicked` and ` with Shift`, for an answer.
func did(verb: String, hands: Dictionary) -> String:
	return ("" if hands.button == "left" else hands.button + "-") + verb


func with_keys(hands: Dictionary) -> String:
	return " with " + "+".join(Array(hands.keys).map(func(one): return one.capitalize())) if hands.keys else ""


# Takes those words from the end of a text: ["Turn", {hands}] for `Turn right`, unless something is called that.
func split_hands(text: String, takes_button := true) -> Array:
	var words := []
	while true:
		var cut := text.rfind(" ")
		if cut < 0 or not read_hands([text.substr(cut + 1)], takes_button) or is_called(text):
			break
		words.push_front(text.substr(cut + 1))
		text = text.left(cut).strip_edges()
	return [unquoted(text), read_hands(words, takes_button)]


# Whether something that `place_of` finds by its words has these.
func is_called(text: String) -> bool:
	return not parts_called(text).is_empty() or not shown_called(text).is_empty()


func shown_called(text: String) -> Array[Node]:
	return names.called(text, play.root.find_children("*", "Control", true, false).filter(names.is_shown))


func unquoted(text: String) -> String:
	# An answer writes a quote in a name as `\"`.
	return text.substr(1, text.length() - 2).replace("\\\"", "\"") if text.length() > 2 and text[0] in "\"'" and text[-1] == text[0] else text


# Places

# Where a player finds a place of a control: {"at", "outlet"}. A dialog or a SubViewportContainer is a part of the game's
# window, and gets the mouse from there.
func way_to(control: Control, inside: Vector2) -> Dictionary:
	var at := control.get_global_transform_with_canvas() * inside
	var viewport := control.get_viewport()
	var outside := viewport
	while outside != play.root:
		var holder := outside.get_parent()
		if outside is Window and (outside as Window).is_embedded():
			at = outside.get_final_transform() * at + Vector2((outside as Window).position)
		elif holder is SubViewportContainer:
			outside.notification(Node.NOTIFICATION_VP_MOUSE_ENTER)
			at = holder.get_global_transform_with_canvas() * (at * (float(holder.stretch_shrink) if holder.stretch else 1.0))
		else:
			# Standalone SubViewport (e.g. offscreen or 3D screen): route directly via push_input.
			viewport.notification(Node.NOTIFICATION_VP_MOUSE_ENTER)
			return {"at": control.get_global_transform_with_canvas() * inside, "outlet": viewport}
		outside = holder.get_viewport()
	return {"at": at, "outlet": null}


# The open window that lets no other have input.
func taker() -> Window:
	var windows: Array[Window] = play.root.get_embedded_subwindows()
	windows.reverse()
	for window in windows:
		if window.visible and window.exclusive:
			return window
	return null


# The control under the mouse, which has to be there already.
func control_at(at: Vector2, outlet: Viewport) -> Control:
	var viewport: Viewport = outlet if outlet else play.root
	if not outlet:
		var windows: Array[Window] = play.root.get_embedded_subwindows()
		windows.reverse()
		var exclusive := taker()
		for window in windows:
			if window.visible and (window == exclusive or not exclusive) and Rect2(window.position, window.size).has_point(at):
				viewport = window
				break
		if exclusive and viewport == play.root:
			return null
	var hit := viewport.gui_get_hovered_control()
	while hit is SubViewportContainer:
		var deeper: Control = null
		for child in hit.get_children():
			if child is SubViewport and child.gui_get_hovered_control():
				deeper = child.gui_get_hovered_control()
		if not deeper:
			break
		hit = deeper
	return hit


# Structured diagnostics helpers (composes cleanly with Track 1's `play.handle_of(node)` when present).

func handle_for(node: Node) -> String:
	if node and is_instance_valid(node) and play.has_method("handle_of"):
		return str(play.call("handle_of", node))
	return ""


func rect_array(node: Node) -> Array:
	if node is Control:
		var r: Rect2 = node.get_global_transform_with_canvas() * Rect2(Vector2.ZERO, node.size)
		return [roundi(r.position.x), roundi(r.position.y), roundi(r.size.x), roundi(r.size.y)]
	if node is Window:
		return [node.position.x, node.position.y, node.size.x, node.size.y]
	return [0, 0, 0, 0]


func node_diag(node: Node, idx := -1) -> Dictionary:
	if not node or not is_instance_valid(node):
		return {}
	var text_val := ""
	if node is Control:
		text_val = names.words(node)
	elif node is Window and "title" in node:
		text_val = str(node.title)
	var info := {
		"handle": handle_for(node),
		"path": play.short_path(node),
		"type": node.get_class(),
		"name": str(node.name),
		"text": text_val,
		"rect": rect_array(node),
	}
	if idx >= 0:
		info["index"] = idx
		info["disabled"] = node.disabled if node is BaseButton else false
	return info


func blocker_of(control: Control, way: Dictionary, hit: Control) -> Node:
	var exclusive := taker()
	if exclusive and not exclusive.is_ancestor_of(control):
		return exclusive
	if not control.can_process():
		return null
	var size: Vector2 = way.outlet.get_visible_rect().size if way.outlet else play.root.get_visible_rect().size
	if not Rect2(Vector2.ZERO, size).has_point(way.at):
		return null
	for scroll in scrolls_around(control):
		if not scroll.get_global_rect().intersects(control.get_global_rect()):
			return null
	if hit and is_instance_valid(hit) and hit != control and not control.is_ancestor_of(hit) and hit.mouse_filter != Control.MOUSE_FILTER_IGNORE:
		return hit
	return null


func set_blocked_error(target: Node, way: Dictionary, fmt := "a player cannot click %s: %s") -> void:
	play.reply.error = fmt % [name_of(target), way.why]
	var blk: Variant = way.get("blocker")
	if blk is Node and is_instance_valid(blk):
		var target_info := node_diag(target)
		var blocker_info := node_diag(blk)
		play.reply.error_kind = "blocked"
		play.reply.target = target_info
		play.reply.blocker = blocker_info
		play.reply.value = {"error": "blocked", "target": target_info, "blocker": blocker_info}


func row_diag(row: Array, idx: int) -> Dictionary:
	var owner: Node = row[0]
	var item_idx: int = int(row[1])
	var text_val := ""
	var is_off := false
	if owner is PopupMenu:
		text_val = owner.get_item_text(item_idx)
		is_off = owner.is_item_disabled(item_idx)
	elif owner is TabBar:
		text_val = owner.get_tab_title(item_idx)
		is_off = owner.is_tab_disabled(item_idx)
	elif owner is ItemList:
		text_val = owner.get_item_text(item_idx)
		is_off = owner.is_item_disabled(item_idx)
	return {
		"index": idx,
		"handle": handle_for(owner),
		"path": str(row[2]),
		"type": owner.get_class(),
		"name": str(owner.name),
		"text": text_val,
		"disabled": is_off,
		"rect": rect_array(owner),
	}


func candidates_of(entries: Array) -> Array:
	var out := []
	for i in entries.size():
		if entries[i] is Node:
			out.append(node_diag(entries[i], i))
		elif entries[i] is Array and entries[i].size() >= 3 and entries[i][0] is Node:
			out.append(row_diag(entries[i], i))
	return out


func set_ambiguous_error(nodes: Array, message: String) -> void:
	var cands := candidates_of(nodes)
	play.reply.error = message
	play.reply.error_kind = "ambiguous"
	play.reply.candidates = cands
	play.reply.value = {"error": "ambiguous", "candidates": cands}


# Strips `--index N` from a command argument string without disturbing quoted text.
func extract_index(text: String) -> Dictionary:
	var quote := ""
	var escaped := false
	var i := 0
	var length := text.length()
	while i < length:
		var ch := text.substr(i, 1)
		if escaped:
			escaped = false
			i += 1
			continue
		if quote != "":
			if ch == "\\" and quote == "\"":
				escaped = true
			elif ch == quote:
				quote = ""
			i += 1
			continue
		if ch == "\"" or ch == "'":
			quote = ch
			i += 1
			continue
		if text.substr(i, 7) == "--index" and (i == 0 or text.substr(i - 1, 1) == " ") and (i + 7 == length or text.substr(i + 7, 1) == " "):
			var before := text.left(i).strip_edges()
			var after := text.substr(i + 7).strip_edges()
			var parts := after.split(" ", false, 1)
			if parts.is_empty() or not parts[0].is_valid_int() or int(parts[0]) < 0:
				play.reply.error = "`--index` needs a non-negative integer, e.g. `--index 0`"
				return {"error": true}
			var rest_after := parts[1].strip_edges() if parts.size() > 1 else ""
			var joined := before if rest_after.is_empty() else (rest_after if before.is_empty() else before + " " + rest_after)
			return {"text": joined, "has_index": true, "index": int(parts[0])}
		i += 1
	return {"text": text, "has_index": false, "index": -1}


# Moves the mouse to a free spot of a control, or of an area in it, the nearest to its middle. {"at", "outlet", "spot"},
# or {"why", "blocker"}.
func aim(control: Control, area := Rect2()) -> Dictionary:
	if not area.has_area():
		area = Rect2(Vector2.ZERO, control.size)
	var spots: Array[Vector2] = []
	for y in STEPS:
		for x in STEPS:
			spots.append(Vector2(x, y))
	spots.sort_custom(func(a, b): return a.distance_squared_to(Vector2(0.5, 0.5)) < b.distance_squared_to(Vector2(0.5, 0.5)))
	var first := {}
	for spot in spots:
		var way := way_to(control, area.position + area.size * spot)
		move(way.at, way.outlet)
		var hit := control_at(way.at, way.outlet)
		if hit == control or (hit and control.is_ancestor_of(hit)):
			way.spot = spot
			return way
		if not first:
			first = {"way": way, "hit": hit}
	return {"why": why_out_of_reach(control, first.way, first.hit), "blocker": blocker_of(control, first.way, first.hit)}


func why_out_of_reach(control: Control, way: Dictionary, hit: Control) -> String:
	if not control.can_process():
		return why_still(control)
	var exclusive := taker()
	if exclusive and not exclusive.is_ancestor_of(control):
		return "%s is open and takes all input" % name_of(exclusive)
	var size: Vector2 = way.outlet.get_visible_rect().size if way.outlet else play.root.get_visible_rect().size
	if not Rect2(Vector2.ZERO, size).has_point(way.at):
		return "it is at %s, outside the %s of %dx%d" % [way.at, "viewport" if way.outlet else "window", size.x, size.y]
	for scroll in scrolls_around(control):
		if not scroll.get_global_rect().intersects(control.get_global_rect()):
			return "it is outside the visible part of %s, which does not scroll there" % name_of(scroll)
	if control.mouse_filter == Control.MOUSE_FILTER_IGNORE:
		return "its mouse_filter ignores the mouse"
	if hit and hit.is_ancestor_of(control):
		var closed := control.get_viewport().gui_disable_input
		return "%s (%s) gets the mouse, and passes nothing on to it%s" % [name_of(hit), play.kind_of(hit), ": its viewport has gui_disable_input" if closed else ""]
	if hit:
		return "it is covered by %s (%s)" % [name_of(hit), play.kind_of(hit)]
	return "nothing at %s takes the mouse, and `play` does not know why. A window may lie above it, or a parent's mouse_filter ignores the mouse" % way.at


func why_still(node: Node) -> String:
	return "the tree is paused, and its process_mode does not let it run then" if play.paused else "its process_mode, or that of a parent, does not let it run"


func name_of(node: Node) -> String:
	return names.label(node)


func scrolls_around(control: Control) -> Array[ScrollContainer]:
	var found: Array[ScrollContainer] = []
	var above := control.get_parent()
	while above:
		if above is ScrollContainer:
			found.append(above)
		above = above.get_parent()
	return found


# Brings a control into the visible part of what it scrolls in. Returns what to say about it.
func scroll_to(control: Control) -> String:
	var moved: PackedStringArray = []
	for scroll in scrolls_around(control):
		var before := Vector2(scroll.scroll_horizontal, scroll.scroll_vertical)
		if scroll.get_global_rect().encloses(control.get_global_rect()):
			continue
		scroll.ensure_control_visible(control)
		await play.frames(1)
		if before != Vector2(scroll.scroll_horizontal, scroll.scroll_vertical):
			moved.append(name_of(scroll))
		if not is_instance_valid(control):
			break
	return ", after scrolling %s" % " and ".join(moved) if moved else ""


# Deterministically sorted nodes in a Godot group (excluding play overlays).
func _group_nodes(group_name: String) -> Array[Node]:
	var found: Array[Node] = []
	for node in play.get_nodes_in_group(group_name):
		if node != null and is_instance_valid(node) and node.is_inside_tree():
			if play.dvr != null and play.dvr._in_overlay_tree(node):
				continue
			found.append(node)
	found.sort_custom(func(a, b): return str(a.get_path()) < str(b.get_path()))
	return found


func _pick_group_node(selector: String, pick_index := -1) -> Node:
	var group_name := selector.substr("group:".length()).strip_edges()
	if group_name.is_empty():
		play.reply.error = "group selector needs a group name, e.g. `group:enemies`"
		return null
	var found := _group_nodes(group_name)
	if found.is_empty():
		play.reply.error = "no nodes in group \"%s\"" % group_name
		return null
	if found.size() == 1:
		if pick_index > 0:
			set_ambiguous_error(found, "--index %d is out of range for 1 node in group \"%s\" (0..0)" % [pick_index, group_name])
			return null
		return found[0]
	if pick_index >= 0:
		if pick_index >= found.size():
			set_ambiguous_error(found, "--index %d is out of range for %d nodes in group \"%s\" (0..%d)" % [pick_index, found.size(), group_name, found.size() - 1])
			return null
		return found[pick_index]
	set_ambiguous_error(found, "%d nodes in group \"%s\". Pass `--index N` (0..%d) or use a path: %s" % [
		found.size(),
		group_name,
		found.size() - 1,
		", ".join(found.slice(0, 8).map(name_of)),
	])
	return null


# A place `320,200`, a `@N` session handle, `group:<name>`, or the middle of what is called this: {"at", "outlet", "node"}. Empty if there is an error.
func place_of(text: String, pick_index := -1, check_blocked := false) -> Dictionary:
	if text.begins_with("group:"):
		var grouped := _pick_group_node(text, pick_index)
		if grouped == null:
			return {}
		return await _place_of_node(grouped, check_blocked)
	if play.handles and play.handles.is_handle(text):
		var target: Node = play.node_for(text)
		if target == null:
			play.reply.error = play.handles.why_missing(text)
			return {}
		return await _place_of_node(target, check_blocked)
	var parts := text.split(",")
	if parts.size() == 2 and parts[0].strip_edges().is_valid_float() and parts[1].strip_edges().is_valid_float() and not is_called(text):
		if play.proofs.is_asked and not play.proofs.is_anywhere:
			play.reply.error = "nothing is called \"%s\", and a place in the window is another thing as soon as something moves. End the line with `anywhere` if any spot will do" % text
			return {}
		var at := Vector2(float(parts[0]), float(parts[1]))
		var size: Vector2 = play.root.get_visible_rect().size
		if not Rect2(Vector2.ZERO, size).has_point(at):
			play.reply.error = "%s is outside the window of %dx%d" % [at, size.x, size.y]
			return {}
		return {"at": at, "outlet": null, "node": null}
	if text == "nothing" and not is_called(text):
		var free: Dictionary = things.nothing()
		if free.has("error"):
			play.reply.error = free.error
			return {}
		return {"at": free.at, "outlet": null, "node": null}
	var buttons := buttons_called(text)
	var node: Node = null
	if buttons.size() > 1:
		if pick_index >= 0:
			if pick_index >= buttons.size():
				set_ambiguous_error(buttons, "--index %d is out of range for %d buttons matching \"%s\" (0..%d)" % [pick_index, buttons.size(), text, buttons.size() - 1])
				return {}
			node = buttons[pick_index]
		else:
			set_ambiguous_error(buttons, "%d buttons match \"%s\". Use a path: %s" % [buttons.size(), text, ", ".join(buttons.map(name_of))])
			return {}
	elif buttons.size() == 1:
		if pick_index > 0:
			set_ambiguous_error(buttons, "--index %d is out of range for 1 button matching \"%s\" (0..0)" % [pick_index, text])
			return {}
		node = buttons[0]
	else:
		node = play.find(text)
		if node and pick_index > 0:
			set_ambiguous_error([node], "--index %d is out of range for 1 node matching \"%s\" (0..0)" % [pick_index, text])
			return {}
	if not node:
		var unknown: String = play.reply.error
		play.reply.erase("error")
		var rows := parts_called(text)
		var others := shown_called(text)
		if others.size() + rows.size() > 1:
			var combined := []
			combined.append_array(others)
			combined.append_array(rows)
			if pick_index >= 0:
				if pick_index >= combined.size():
					set_ambiguous_error(combined, "--index %d is out of range for %d things called \"%s\" (0..%d)" % [pick_index, combined.size(), text, combined.size() - 1])
					return {}
				var chosen: Variant = combined[pick_index]
				if chosen is Array:
					return await place_of_part(chosen[0], chosen[1])
				node = chosen
			else:
				set_ambiguous_error(combined, "%d things are called \"%s\". Use a path: %s" % [combined.size(), text, ", ".join(others.map(name_of) + rows.map(func(row): return row[2]))])
				return {}
		elif rows:
			if pick_index > 0:
				set_ambiguous_error(rows, "--index %d is out of range for 1 item called \"%s\" (0..0)" % [pick_index, text])
				return {}
			return await place_of_part(rows[0][0], rows[0][1])
		elif not others:
			var thing: Dictionary = things.place_of(text)
			if thing:
				if thing.has("error"):
					play.reply.error = thing.error
					return {}
				thing.outlet = null
				return thing
			var near: PackedStringArray = names.with_part(text)
			var kinds: String = things.kinds()
			if Array(parts).any(func(one): return one.strip_edges().is_valid_float()) and not near and not kinds:
				play.reply.error = "`%s` is no place, and nothing is called that. Write a place as x,y, such as 320,200" % text
				return {}
			play.reply.error = unknown
			if near:
				play.reply.error += ". On the screen, this has it as a part: %s" % ", ".join(near)
			elif kinds:
				play.reply.error += ". The game itself names, with the tool in hand: %s. `look KIND` lists them, and x,y is a place in the window. What is smaller than 6 pixels needs `/// @places`" % kinds
			elif things.askers():
				play.reply.error += ". The game names nothing in sight now. What is smaller than 6 pixels needs `/// @places`"
			return {}
		else:
			if pick_index > 0:
				set_ambiguous_error(others, "--index %d is out of range for 1 control called \"%s\" (0..0)" % [pick_index, text])
				return {}
			node = others[0]
	return await _place_of_node(node, check_blocked)


func _place_of_node(node: Node, check_blocked := false) -> Dictionary:
	if node is Control:
		if not node.is_visible_in_tree():
			play.reply.error = "%s is hidden" % name_of(node)
			return {}
		await scroll_to(node)
		var way := aim(node)
		if way.has("why"):
			if check_blocked and node.mouse_filter != Control.MOUSE_FILTER_IGNORE and way.get("blocker") != null:
				set_blocked_error(node, way, "blocked: a player cannot click %s: %s")
				return {}
			# Something that ignores the mouse, such as a Label, is still a place.
			way = way_to(node, node.size / 2)
		way.node = node
		return way
	return place_in_world(node)


func place_in_world(node: Node) -> Dictionary:
	var name := name_of(node)
	var spot := {}
	if node is Node2D:
		spot.at = node.get_global_transform_with_canvas() * (node.get_rect().get_center() if node.has_method("get_rect") else Vector2.ZERO)
	elif node is Node3D and play.root.get_camera_3d():
		if not node.is_visible_in_tree():
			play.reply.error = "%s is hidden. If the game is still building it, `step 30` first" % name
			return {}
		spot = spot_on(node, play.root.get_camera_3d())
	var size: Vector2 = play.root.get_visible_rect().size
	if not spot:
		play.reply.error = "%s has no place on the screen" % name
		return {}
	if not Rect2(Vector2.ZERO, size).has_point(spot.at):
		play.reply.error = "%s is outside the window of %dx%d, at %d,%d" % [name, size.x, size.y, spot.at.x, spot.at.y]
		return {}
	return {"at": spot.at, "outlet": null, "node": node, "world": spot.get("world", "")}


# A place in the window at which this node, or one below it, is drawn in front of all others, and what to say of it. Many
# nodes lie at 0,0,0 and draw somewhere else, so their own place says nothing. Empty if it is behind the camera.
func spot_on(node: Node3D, camera: Camera3D) -> Dictionary:
	var name := name_of(node)
	var window := Rect2(Vector2.ZERO, play.root.get_visible_rect().size)
	var parts := world_parts()
	var free: Array[Vector2] = []
	var outside := {}
	var covered := {}
	var drawn := false
	var tried := 0
	for part in [node] + node.find_children("*", "GeometryInstance3D", true, false):
		if not part is GeometryInstance3D or not part.is_visible_in_tree():
			continue
		drawn = true
		for point in points_of(part):
			tried += 1
			if camera.is_position_behind(point):
				continue
			var at := camera.unproject_position(point)
			if not window.has_point(at):
				outside = {"at": at}
				continue
			var first := drawn_at(at, parts)
			if first and (first == node or node.is_ancestor_of(first)):
				free.append(at)
			elif not covered:
				covered = {"at": at, "occluder": first, "world": ". But %s is not in front there: look at a `shot`%s" % [name, there_is(first)]}
	# The middle of what is in sight, as the first place may be a sliver at its edge.
	var middle: Vector2 = free.reduce(func(sum, at): return sum + at, Vector2.ZERO) / maxi(free.size(), 1)
	free.sort_custom(func(a, b): return a.distance_squared_to(middle) < b.distance_squared_to(middle))
	# The mouse moves only now, as many games draw a mark where it is, and that would lie over the node.
	var over: Control = null
	for at in free:
		move(at)
		var hit := control_at(at, null)
		if not things.stops(hit):
			return {"at": at, "world": ", where %s is in front, as at %d of %d places tried%s" % [name, free.size(), tried, "" if free.size() * 5 > tried else ". Little of it is in sight"]}
		over = hit if not over else over
	if free:
		return {"at": free[0], "ui_blocker": over, "world": ". But %s lies over %s: hide it, or turn the camera" % [name_of(over), name]}
	if covered or outside:
		return covered if covered else outside
	if drawn or camera.is_position_behind(node.global_position):
		return {}
	var at := camera.unproject_position(node.global_position)
	var body := body_at(at)
	if body and (body == node or node.is_ancestor_of(body)):
		return {"at": at, "world": ", where %s is in front" % name}
	return {"at": at, "world": ". That is where %s lies, but it draws nothing%s" % [name, there_is(drawn_at(at, parts))]}


# Middles of some of its triangles, spread over the whole.
func points_of(part: GeometryInstance3D) -> PackedVector3Array:
	var points: PackedVector3Array = []
	var to_world := part.global_transform
	var mesh := mesh_of(part)
	if part is MultiMeshInstance3D and part.multimesh and part.multimesh.instance_count:
		to_world *= part.multimesh.get_instance_transform(part.multimesh.instance_count / 2)
	var faces: PackedVector3Array = mesh.get_faces() if mesh else PackedVector3Array()
	var triangles := faces.size() / 3
	for i in mini(triangles, SPOTS):
		var first := i * triangles / mini(triangles, SPOTS) * 3
		points.append(to_world * ((faces[first] + faces[first + 1] + faces[first + 2]) / 3))
	if not points:
		points.append(part.global_transform * part.get_aabb().get_center())
	return points


func mesh_of(part: GeometryInstance3D) -> Mesh:
	if part is MeshInstance3D:
		return part.mesh
	if part is MultiMeshInstance3D and part.multimesh:
		return part.multimesh.mesh
	return null


# What the 3D world draws first under a place in the window, by its triangles, or null. A game's physics knows less: many
# have no bodies for it. A shader that moves what it draws is not seen.
func drawn_at(at: Vector2, parts := world_parts()) -> Node:
	var camera: Camera3D = play.root.get_camera_3d()
	if not camera:
		return null
	var from := camera.project_ray_origin(at)
	var along := camera.project_ray_normal(at)
	var nearest := INF
	var first: Node = null
	for part in parts:
		if not part.box.intersects_ray(from, along):
			continue
		if not part.has("triangles"):
			part.triangles = mesh_of(part.node).generate_triangle_mesh()
			part.places = places_of(part.node)
		var triangles: TriangleMesh = part.triangles
		if not triangles:
			continue
		for place: Transform3D in part.places:
			if part.places.size() > 1 and not (place * mesh_of(part.node).get_aabb()).intersects_ray(from, along):
				continue
			if is_zero_approx(place.basis.determinant()):
				continue
			var back := place.affine_inverse()
			var hit := triangles.intersect_ray(back * from, (back.basis * along).normalized())
			if hit and from.distance_to(place * hit.position) < nearest:
				nearest = from.distance_to(place * hit.position)
				first = part.node
	return first


# All that the 3D world draws: {"node", "box"}, for several questions about the same moment.
func world_parts() -> Array:
	var found := []
	var camera: Camera3D = play.root.get_camera_3d()
	if not camera:
		return found
	# What lies in the world of a SubViewport, or in a layer that the camera leaves out, is not in the window.
	var world := camera.get_world_3d()
	for part in play.root.find_children("*", "GeometryInstance3D", true, false):
		if mesh_of(part) and part.is_visible_in_tree() and part.layers & camera.cull_mask and part.get_world_3d() == world and not is_clear(part):
			found.append({"node": part, "box": part.global_transform * part.get_aabb()})
	return found


# Whether nothing of it shows, as far as a plain material says.
func is_clear(part: GeometryInstance3D) -> bool:
	if part.transparency >= 1:
		return true
	if part.material_override:
		return shows_nothing(part.material_override)
	# A house may have its glass first.
	return part is MeshInstance3D and part.mesh.get_surface_count() > 0 and range(part.mesh.get_surface_count()).all(func(i): return shows_nothing(part.get_active_material(i)))


func shows_nothing(material: Material) -> bool:
	return material is BaseMaterial3D and material.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED and material.albedo_color.a <= 0


# A MultiMeshInstance3D draws its mesh in many places.
func places_of(part: GeometryInstance3D) -> Array[Transform3D]:
	if not part is MultiMeshInstance3D:
		return [part.global_transform]
	var places: Array[Transform3D] = []
	var many: MultiMesh = part.multimesh
	for i in many.instance_count if many.visible_instance_count < 0 else many.visible_instance_count:
		places.append(part.global_transform * many.get_instance_transform(i))
	return places


# The body or area of the game's physics that lies first under a place in the window, or null.
func body_at(at: Vector2) -> Node:
	var camera: Camera3D = play.root.get_camera_3d()
	if not camera or not camera.is_inside_tree():
		return null
	var from := camera.project_ray_origin(at)
	var ray := PhysicsRayQueryParameters3D.create(from, from + camera.project_ray_normal(at) * camera.far)
	ray.collide_with_areas = true
	return camera.get_world_3d().direct_space_state.intersect_ray(ray).get("collider")


# A mesh often has a name that Godot made up, and what it belongs to has the one that says something.
func name_in_world(node: Node) -> String:
	var name := "%s (%s)" % [name_of(node), node.get_class()]
	var above := node.get_parent()
	while str(node.name).begins_with("@") and above and above != play.current_scene and above != play.root:
		if not str(above.name).begins_with("@"):
			return "%s in %s" % [name, name_of(above)]
		above = above.get_parent()
	return name


func there_is(node: Node) -> String:
	return ". In the 3D world, %s is there" % name_in_world(node) if node else ""


# What a click on no Control may have hit, for an answer. Asked before the click, which may change it.
func in_world(place: Dictionary) -> String:
	if place.outlet or place.has("world"):
		return place.get("world", "")
	var thing: Dictionary = things.at(place.at, null)
	if thing:
		return ". The game calls it %s" % names.quoted(thing.text)
	var first := drawn_at(place.at)
	return there_is(first if first else body_at(place.at))


func place_of_part(control: Control, index: int) -> Dictionary:
	var name := name_of(holder_of(control))
	var text := text_of(control, index)
	await scroll_to(control)
	var area := Rect2()
	if is_instance_valid(control) and control.is_inside_tree():
		area = await area_of(control, index)
	if not is_instance_valid(control) or not control.is_inside_tree():
		play.reply.error = "%s went away before the mouse was there" % name
		return {}
	var way := aim(control, area) if area.has_area() else {"why": "it cannot be brought into sight"}
	if way.has("why"):
		play.reply.error = "the mouse cannot get to %s in %s: %s" % [text, name, way.why]
		return {}
	way.node = control
	return way


# What happened

# The names of the signals that an object sends from now on. `stop_listening` ends it.
func listen(object: Object) -> Dictionary:
	var ear := {"object": object, "heard": [], "links": []}
	if not object:
		return ear
	var heard: Array = ear.heard
	for described in object.get_signal_list():
		if described.name in QUIET:
			continue
		var signal_name: String = described.name
		var note := func(): heard.append(signal_name)
		if described.args.size() > 0:
			note = note.unbind(described.args.size())
		object.connect(signal_name, note)
		ear.links.append([signal_name, note])
	return ear


func stop_listening(ear: Dictionary) -> void:
	if is_instance_valid(ear.object):
		for link in ear.links:
			if ear.object.is_connected(link[0], link[1]):
				ear.object.disconnect(link[0], link[1])


# The signals worth telling, each once.
func told(ear: Dictionary) -> PackedStringArray:
	var names: PackedStringArray = []
	for heard in ear.heard:
		if not heard in SMALL and not names.has(heard):
			names.append(heard)
	return names


# Why a button that got a click did not send `pressed`.
func why_silent(button: Variant, name: String, ear: Dictionary, popups: Array[Window]) -> String:
	if not is_instance_valid(button) or not button.is_inside_tree():
		return "%s went away when the mouse button went down" % name
	if button is BaseButton and button.disabled:
		return "it was disabled when the mouse button went down"
	if not button.can_process():
		return why_still(button)
	var exclusive := taker()
	if exclusive and not exclusive.is_ancestor_of(button):
		return "%s is open and takes all input" % name_of(exclusive)
	if button is BaseButton and not (button.button_mask & MOUSE_BUTTON_MASK_LEFT) and not "button_down" in ear.heard:
		return "its button_mask does not have this mouse button"
	for popup in popups:
		if is_instance_valid(popup) and not popup.visible:
			return "the click only closed %s" % name_of(popup)
	if not "gui_input" in ear.heard:
		return "the click did not reach it, and `play` does not know why. An `_input` of the game may have taken it"
	return "it got the click, and `play` does not know why it sent nothing"


func open_popups() -> Array[Window]:
	return play.root.get_embedded_subwindows().filter(func(window): return window.visible)


# Does something, and answers with what changed meanwhile.
func with_changes(act: Callable) -> void:
	var earlier: Dictionary = changes.look()
	await play.frames(1)
	var before: Dictionary = changes.look()
	changes.ahead = [] if not kept.is_empty() else changes.count(earlier, before)
	play.proofs.ask_before()
	play.proofs.watch_bodies()
	await act.call()
	play.proofs.leave_bodies()
	# A new scene comes a frame later.
	for _wait in 3:
		if play.current_scene:
			break
		await play.frames(1)
	changes.tell(before, changes.look())
	if not has_hinted and not play.reply.has("error"):
		has_hinted = true
		play.reply.hint = "later effects: `step 30`, then look"


# Buttons and menus

func buttons_called(wanted: String) -> Array[Node]:
	return names.called(wanted, play.root.find_children("*", "BaseButton", true, false))


# What is no button, and still does something when it is clicked.
func listeners_called(wanted: String) -> Array[Node]:
	return names.called(wanted, play.root.find_children("*", "Control", true, false).filter(func(node): return listens(node) and node.is_visible_in_tree()))


func listens(node: Control) -> bool:
	if node.mouse_filter == Control.MOUSE_FILTER_IGNORE or node is BaseButton:
		return false
	# Godot does not tell whether a class of an extension, as those in Blood are, overrides `_gui_input`.
	if ClassDB.class_get_api_type(node.get_class()) == ClassDB.API_EXTENSION:
		return true
	return not node.get_signal_connection_list("gui_input").is_empty() or (node.get_script() != null and (node.has_method("_gui_input") or node.has_method("_GuiInput")))


# The items of menus that a player can open: [menu, index, path].
func items_called(wanted: String) -> Array:
	var found := []
	for menu in play.root.find_children("*", "PopupMenu", true, false):
		var owner: Node = menu.get_parent()
		var opener: Node = owner if owner is OptionButton or owner is MenuButton else menu
		if not menu.visible and not (opener is BaseButton and opener.is_visible_in_tree()):
			continue
		for i in menu.item_count:
			var path := "%s/%s" % [play.short_path(opener), menu.get_item_text(i)]
			if not menu.is_item_separator(i) and wanted in [menu.get_item_text(i), path]:
				found.append([menu, i, path])
	return found


# Whether a text begins with whole words: "Ship 0" does "Ship 0, 0 crates", but not "Ship 0.5" or "Ship 07".
func begins_with_words(text: String, words: String) -> bool:
	return text.begins_with(words) and end_of_word.search(text.substr(words.length())) != null


# All buttons, menu items, tabs and rows whose text begins with these words. Those that a player cannot press now count
# too, with why: one of them may be the one that was meant.
func beginning_with(words: String, frames: int) -> Array:
	var found := []
	for node in play.root.find_children("*", "BaseButton", true, false):
		var text: String = names.words(node)
		if begins_with_words(text, words):
			var why := "hidden" if not node.is_visible_in_tree() else "disabled" if node.disabled else ""
			found.append({text = text, path = play.short_path(node), why = why, act = press_button.bind(node, frames)})
	for menu in play.root.find_children("*", "PopupMenu", true, false):
		var owner: Node = menu.get_parent()
		var opener: Node = owner if owner is OptionButton or owner is MenuButton else menu
		var can_open: bool = menu.visible or (opener is BaseButton and opener.is_visible_in_tree() and not opener.disabled)
		for i in menu.item_count:
			var text: String = menu.get_item_text(i).strip_edges()
			if not menu.is_item_separator(i) and begins_with_words(text, words):
				var why := "hidden" if not can_open else "disabled" if menu.is_item_disabled(i) else ""
				found.append({text = text, path = play.short_path(opener), why = why, act = choose.bind(menu, i)})
	for kind in ["TabBar", "ItemList"]:
		for control in play.root.find_children("*", kind, true, false):
			for i in control.tab_count if control is TabBar else control.item_count:
				var text := text_of(control, i).strip_edges()
				if begins_with_words(text, words):
					var is_hidden: bool = not control.is_visible_in_tree() or (control is TabBar and control.is_tab_hidden(i))
					var is_off: bool = control.is_tab_disabled(i) if control is TabBar else control.is_item_disabled(i)
					found.append({text = text, path = play.short_path(holder_of(control)), why = "hidden" if is_hidden else "disabled" if is_off else "", act = press_part.bind(control, i)})
	return found


func press(wanted: String, frames: int) -> void:
	var idx_info := extract_index(wanted)
	if idx_info.has("error"):
		return
	var pick_index: int = idx_info.index
	wanted = unquoted(idx_info.text)
	if wanted.begins_with("group:"):
		var target := _pick_group_node(wanted, pick_index)
		if target == null:
			return
		if target is BaseButton:
			if can_press(target):
				await with_changes(press_button.bind(target, frames))
		elif target is Control:
			await press_listener(target, frames)
		else:
			var place: Dictionary = await _place_of_node(target)
			if place:
				await with_changes(click_at.bind(place, read_hands([]), frames))
		return
	if play.handles and play.handles.is_handle(wanted):
		var target: Node = play.node_for(wanted)
		if target == null:
			play.reply.error = play.handles.why_missing(wanted)
			return
		if target is BaseButton:
			if can_press(target):
				await with_changes(press_button.bind(target, frames))
		elif target is Control:
			await press_listener(target, frames)
		else:
			var place: Dictionary = await _place_of_node(target)
			if place:
				await with_changes(click_at.bind(place, read_hands([]), frames))
		return
	var found := buttons_called(wanted)
	if found.size() > 1:
		if pick_index >= 0:
			if pick_index >= found.size():
				set_ambiguous_error(found, "--index %d is out of range for %d buttons matching \"%s\" (0..%d)" % [pick_index, found.size(), wanted, found.size() - 1])
				return
			if can_press(found[pick_index]):
				await with_changes(press_button.bind(found[pick_index], frames))
			return
		set_ambiguous_error(found, "%d buttons match \"%s\". Use a path: %s" % [found.size(), wanted, ", ".join(found.map(name_of))])
		return
	if found:
		if pick_index > 0:
			set_ambiguous_error(found, "--index %d is out of range for 1 button matching \"%s\" (0..0)" % [pick_index, wanted])
			return
		if can_press(found[0]):
			await with_changes(press_button.bind(found[0], frames))
		return
	var items := items_called(wanted) + parts_called(wanted)
	if not items:
		var listeners := listeners_called(wanted)
		if listeners.size() > 1:
			if pick_index >= 0:
				if pick_index >= listeners.size():
					set_ambiguous_error(listeners, "--index %d is out of range for %d things called \"%s\" (0..%d)" % [pick_index, listeners.size(), wanted, listeners.size() - 1])
					return
				await press_listener(listeners[pick_index], frames)
				return
			set_ambiguous_error(listeners, "%d things are called \"%s\". Use a path: %s" % [listeners.size(), wanted, ", ".join(listeners.map(name_of))])
			return
		if listeners:
			if pick_index > 0:
				set_ambiguous_error(listeners, "--index %d is out of range for 1 thing called \"%s\" (0..0)" % [pick_index, wanted])
				return
			await press_listener(listeners[0], frames)
			return
		var near := beginning_with(wanted, frames)
		if near.size() == 1 and near[0].why == "":
			await with_changes(near[0].act)
			if play.reply.has("text") and not names.quoted(near[0].text) in play.reply.text:
				play.reply.text += ", which said \"%s\"" % near[0].text
			return
		if near:
			var shown := near.slice(0, 20).map(func(one): return "%s \"%s\"%s" % [one.path, one.text, " (%s)" % one.why if one.why else ""])
			play.reply.error = "nothing is called \"%s\", and a beginning is only enough for one text that a player can press. Name one of these: %s%s" % [
				wanted, ", ".join(shown), ", .. %d in all" % near.size() if near.size() > 20 else ""]
			return
	if items.size() == 1:
		var act: Callable = choose if items[0][0] is PopupMenu else press_part
		await with_changes(act.bind(items[0][0], items[0][1]))
	elif items:
		play.reply.error = "%d menus, tabs or lists have \"%s\". Use a path: %s" % [items.size(), wanted, ", ".join(items.map(func(item): return item[2]))]
	else:
		var shown := play.root.find_children("*", "BaseButton", true, false).filter(func(node): return node.is_visible_in_tree())
		# What a player would have to scroll to is less likely to be meant, and the list has an end.
		var others := (shown.filter(is_in_sight) + shown.filter(func(node): return not is_in_sight(node))).slice(0, MOST_NAMED).map(listed)
		if shown.size() > MOST_NAMED:
			others.append(".. %d in all" % shown.size())
		var thing: Dictionary = things.place_of(wanted)
		if thing.has("at"):
			thing.outlet = null
			await with_changes(click_at.bind(thing, read_hands([]), frames))
			return
		if thing:
			play.reply.error = thing.error
			return
		var near: PackedStringArray = names.with_part(wanted)
		play.reply.error = "no button, menu item, tab or row is called or says \"%s\". %sVisible buttons: %s. `click` takes any other node" % [
			wanted, "This has it as a part: %s. " % ", ".join(near) if near else "", ", ".join(others) if others else "none"]


func is_in_sight(control: Control) -> bool:
	var area := control.get_global_rect()
	return control.get_viewport().get_visible_rect().intersects(area) and scrolls_around(control).all(func(scroll): return scroll.get_global_rect().intersects(area))


func listed(button: Node) -> String:
	var path: String = play.short_path(button)
	var words: String = names.words(button)
	return names.quoted(words) if words and ("@" in path or words == path) else "%s %s" % [path, names.quoted(words)] if words else path


func press_listener(control: Control, frames: int) -> void:
	var name := name_of(control)
	await scroll_to(control)
	if not is_instance_valid(control) or not control.is_inside_tree():
		play.reply.error = "%s went away before it could be pressed" % name
		return
	var way := aim(control)
	if way.has("why"):
		set_blocked_error(control, way)
		return
	await with_changes(click_at.bind(way, read_hands([]), frames))


# A button that nobody listens to does nothing, however well it fired.
func note_fired(button: Variant) -> void:
	if not is_instance_valid(button):
		play.proofs.note("the button went away")
	elif button.get_script() or ClassDB.class_get_api_type(button.get_class()) == ClassDB.API_EXTENSION or ["pressed", "toggled", "button_down", "button_up"].any(func(one): return button.get_signal_connection_list(one)):
		play.proofs.note("the button fired")


func can_press(button: BaseButton) -> bool:
	if not button.is_visible_in_tree():
		play.reply.error = "the button %s is hidden" % name_of(button)
	elif button.disabled:
		play.reply.error = is_disabled(button)
	return not play.reply.has("error")


# Often the only place where a game says why.
func is_disabled(button: BaseButton) -> String:
	var tip := tip_of(button)
	return "the button %s is disabled%s" % [name_of(button), ". Its tooltip: %s" % JSON.stringify(tip) if tip and tip != names.words(button) else ", and has no tooltip that says why"]


# What Godot would show over the middle of a control: its own tooltip, or that of what it lies in.
func tip_of(control: Control) -> String:
	var at := control.get_global_transform_with_canvas() * (control.size / 2)
	while control:
		var tip: String = names.clean(control.get_tooltip(control.get_global_transform_with_canvas().affine_inverse() * at))
		if tip:
			return tip
		control = control.get_parent_control()
	return ""


func press_button(button: BaseButton, frames := 0) -> void:
	var name := name_of(button)
	var scrolled: String = await scroll_to(button)
	if not is_instance_valid(button) or not button.is_inside_tree():
		play.reply.error = "%s went away before it could be pressed" % name
		return
	var way := aim(button)
	if way.has("why"):
		set_blocked_error(button, way)
		return
	var index := MOUSE_BUTTON_LEFT
	if not button.button_mask & MOUSE_BUTTON_MASK_LEFT:
		index = MOUSE_BUTTON_RIGHT if button.button_mask & MOUSE_BUTTON_MASK_RIGHT else MOUSE_BUTTON_MIDDLE
	var popups := open_popups()
	var ear := listen(button)
	turn(index, true, way.at, way.outlet)
	await play.frames(maxi(frames, 1))
	if is_instance_valid(button) and button.is_inside_tree() and button.is_visible_in_tree():
		# A player follows a button that moves.
		var now := way_to(button, button.size * way.spot)
		if now.at != way.at:
			way.at = now.at
			move(way.at, way.outlet)
	turn(index, false, way.at, way.outlet)
	await play.frames(1)
	stop_listening(ear)
	if "pressed" in ear.heard:
		note_fired(button)
		play.reply.text = "pressed %s%s%s%s" % [name, scrolled, ", with the right mouse button" if index == MOUSE_BUTTON_RIGHT else "",
			", in a viewport of its own" if is_instance_valid(way.outlet) else ""]
		if is_instance_valid(button) and (button is OptionButton or button is MenuButton) and button.get_popup().visible:
			play.reply.text += ". Its menu is open: `press` takes an item too"
	else:
		play.reply.error = "clicked %s at %s, but it did not fire: %s" % [name, way.at, why_silent(button, name, ear, popups)]


# Opens the menu as a player does, and takes the item with the keyboard: Godot tells nobody where an item is drawn.
func choose(menu: PopupMenu, index: int) -> void:
	var text := menu.get_item_text(index)
	if menu.is_item_disabled(index):
		play.reply.error = "the item %s is disabled" % text
		return
	var opener := menu.get_parent()
	if not menu.visible:
		if not can_press(opener):
			return
		await press_button(opener)
		if play.reply.has("error"):
			return
		if not menu.visible:
			play.reply.error = "%s was pressed, and its menu did not open" % name_of(opener)
			return
	var name := name_of(opener) if opener is BaseButton else name_of(menu)
	var ear := listen(menu)
	menu.set_focused_item(index)
	# The viewport that shows the menu gives it the key. `Input` never hears of it, nor does the game.
	var holder := opener.get_viewport()
	while holder is Window and holder != play.root:
		holder = holder.get_parent().get_viewport()
	var event := InputEventKey.new()
	event.keycode = KEY_ENTER
	event.pressed = true
	play.proofs.around(_push_vp_input.bind(holder, event, false), holder, null)
	await play.frames(1)
	stop_listening(ear)
	if "index_pressed" in ear.heard or "id_pressed" in ear.heard:
		play.reply.text = "chose %s in %s" % [text, name]
	elif is_instance_valid(menu) and menu.get_item_submenu_node(index) and menu.get_item_submenu_node(index).visible:
		play.reply.text = "opened %s in %s" % [text, name]
	else:
		play.reply.text = ""
		play.reply.error = "%s is open, but %s did not fire: %s" % [name, text,
			"the tree is paused" if play.paused else "`play` does not know why"]


# Tabs, and the rows of an ItemList: [control, index, path].
func parts_called(wanted: String) -> Array:
	var found := []
	for kind in ["TabBar", "ItemList"]:
		for control in play.root.find_children("*", kind, true, false):
			if not control.is_visible_in_tree():
				continue
			for i in control.tab_count if control is TabBar else control.item_count:
				if control is TabBar and control.is_tab_hidden(i):
					continue
				var path := "%s/%s" % [play.short_path(holder_of(control)), text_of(control, i)]
				if wanted in [text_of(control, i), path]:
					found.append([control, i, path])
	return found


# The bar of a TabContainer has no name that a game knows.
func holder_of(control: Control) -> Node:
	var above := control.get_parent()
	while above and not above is TabContainer:
		above = above.get_parent()
	return above if above and above.get_tab_bar() == control else control


func text_of(control: Control, index: int) -> String:
	return control.get_tab_title(index) if control is TabBar else control.get_item_text(index)


func press_part(control: Control, index: int) -> void:
	var text := text_of(control, index)
	var name := name_of(holder_of(control))
	if control.is_tab_disabled(index) if control is TabBar else control.is_item_disabled(index):
		play.reply.error = "%s in %s is disabled" % [text, name]
		return
	var scrolled: String = await scroll_to(control)
	var area: Rect2 = await area_of(control, index)
	if not area.has_area():
		play.reply.error = "%s in %s cannot be brought into sight" % [text, name]
		return
	var way := aim(control, area)
	if way.has("why"):
		play.reply.error = "a player cannot click %s in %s: %s" % [text, name, way.why]
		return
	var popups := open_popups()
	var ear := listen(control)
	turn(MOUSE_BUTTON_LEFT, true, way.at, way.outlet)
	await play.frames(1)
	turn(MOUSE_BUTTON_LEFT, false, way.at, way.outlet)
	await play.frames(1)
	stop_listening(ear)
	if told(ear):
		play.reply.text = "pressed %s in %s%s: %s" % [text, name, scrolled, ", ".join(told(ear))]
	else:
		play.reply.error = "clicked %s in %s at %s, but it did not fire: %s" % [text, name, way.at, why_silent(control, name, ear, popups)]


# Where a tab or row is in its control, after bringing it into sight. Empty if that does not work.
func area_of(control: Control, index: int) -> Rect2:
	var whole := Rect2(Vector2.ZERO, control.size)
	if control is TabBar:
		control.ensure_tab_visible(index)
		await play.frames(1)
		return control.get_tab_rect(index).intersection(whole)
	var bar: VScrollBar = control.get_v_scroll_bar()
	var row: Rect2 = control.get_item_rect(index)
	if bar.visible:
		bar.value = row.get_center().y - control.size.y / 2
		await play.frames(1)
	# Whether the place counts what is scrolled away depends on the version of Godot, so the list itself is asked.
	for scrolled in [bar.value if bar.visible else 0.0, 0.0]:
		var area := Rect2(row.position - Vector2(0, scrolled), row.size).intersection(whole)
		if area.has_area() and control.get_item_at_position(area.get_center(), true) == index:
			return area
	return Rect2()


# The mouse anywhere

# `click Shop`, `click 320,200 right`, `click Shop shift`, `click "Buy" --index 1`
func click(what: String, frames: int) -> void:
	var idx_info := extract_index(what)
	if idx_info.has("error"):
		return
	var split := split_hands(idx_info.text)
	var place: Dictionary = await place_of(split[0], idx_info.index, true)
	if place:
		await with_changes(holding.bind(split[1].keys, click_at.bind(place, split[1], frames)))


func click_at(place: Dictionary, hands: Dictionary, frames: int) -> void:
	var index: int = MOUSE_BUTTONS[hands.button]
	move(place.at, place.outlet)
	if not things.is_still(place):
		return
	var hit := control_at(place.at, place.outlet)
	var name := name_of(hit) if hit else ""
	var kind: String = play.kind_of(hit) if hit else ""
	# It may free itself when it is clicked, and then only this is left of it.
	var is_hit := hit != null
	var is_button := hit is BaseButton
	if is_button and hit.disabled:
		play.reply.error = is_disabled(hit)
		return
	var exclusive := taker()
	var popups := open_popups()
	var below := (in_world(place) if not things.stops(hit) or place.has("world") else "") + str(place.get("remark", ""))
	var ear := listen(hit)
	turn(index, true, place.at, place.outlet)
	await play.frames(maxi(frames, 1))
	turn(index, false, place.at, place.outlet)
	await play.frames(1)
	stop_listening(ear)
	var text := "%s %s%s" % [did("clicked", hands), place.at, with_keys(hands)]
	if not is_hit:
		play.reply.text = text + (", but %s is open and takes all input" % name_of(exclusive) if is_instance_valid(exclusive) and exclusive.visible else ", on no Control" + below)
		return
	text += ", on %s (%s)" % [name, kind]
	if is_button and not "pressed" in ear.heard:
		var why := why_silent(hit, name, ear, popups)
		if is_instance_valid(hit) and not hit.button_mask & (1 << (index - 1)):
			why = "it does not take this mouse button"
		text += ", but it did not fire: %s" % why
	elif told(ear):
		text += ": %s" % ", ".join(told(ear))
	elif not "gui_input" in ear.heard:
		text += ", but it did not get the click: %s" % ("the tree is paused" if play.paused else "`play` does not know why")
	play.reply.text = text + below


# Moves the mouse there and leaves it.
func hover(what: String, frames: int) -> void:
	# To find the place moves the mouse already, and what that does may stay. So all of it comes after the questions.
	is_hovering = true
	await with_changes(hover_at.bind(unquoted(what), frames))
	is_hovering = false


func hover_at(what: String, frames: int) -> void:
	var idx_info := extract_index(what)
	if idx_info.has("error"):
		return
	var place: Dictionary = await place_of(unquoted(idx_info.text), idx_info.index, true)
	if not place:
		return
	move(place.at, place.outlet)
	await play.frames(maxi(frames, 2))
	var hit := control_at(place.at, place.outlet)
	if not hit:
		play.reply.text = "the mouse is at %s, on no Control%s" % [place.at, in_world(place)]
		return
	var text := "the mouse is at %s, on %s (%s)" % [place.at, name_of(hit), play.kind_of(hit)]
	var tip := tooltip_at(hit)
	play.reply.text = text + (", whose tooltip says %s" % JSON.stringify(tip) if tip else ", which has no tooltip")


# Godot shows a tooltip after half a second. One that a game builds itself says more than its text, once it is there.
func tooltip_at(hit: Control) -> String:
	for window in play.root.get_embedded_subwindows():
		if window.visible and window.theme_type_variation == "TooltipPanel":
			var shown: PackedStringArray = names.labels_in(window)
			if shown:
				return " / ".join(shown)
	while hit:
		var tip: String = hit.get_tooltip(hit.get_global_transform_with_canvas().affine_inverse() * hit.get_viewport().get_mouse_position())
		if tip:
			return names.clean(tip)
		hit = hit.get_parent_control()
	return ""


# `drag Crate 500,300`, `drag "Row 3" "Row 5" shift`, `drag 700,400 900,400 right`
func drag(what: String, frames: int) -> void:
	var parts := RegEx.create_from_string("\"(?:[^\"\\\\]|\\\\.)+\"|(?<!\\S)'[^']+'(?!\\S)|\\S+").search_all(what).map(func(part): return unquoted(part.get_string()))
	var hands := read_hands(parts.slice(2))
	if parts.size() < 2 or not hands:
		play.reply.error = "write it as: drag Crate 500,300. Names with a space need quotes: drag \"Row 3\" \"Row 5\". After that may come right or middle for the mouse button, and shift, ctrl, alt or meta"
		return
	# Both have to be there before the mouse goes down.
	var is_offset := RegEx.create_from_string("^[+-]\\d+,[+-]\\d+$").search(parts[1]) != null
	var to: Dictionary = {} if is_offset else await place_of(parts[1])
	var from: Dictionary = await place_of(parts[0]) if to or is_offset else {}
	if from and is_offset:
		var way: PackedStringArray = parts[1].split(",")
		to = {"at": from.at + Vector2(float(way[0]), float(way[1])), "outlet": from.outlet, "node": null}
	if not from:
		return
	if from.outlet != to.outlet:
		play.reply.error = "%s and %s are not in the same viewport" % [parts[0], parts[1]]
		return
	await with_changes(holding.bind(hands.keys, drag_between.bind(from, to, hands, frames if frames else DRAG_FRAMES)))


func drag_between(from: Dictionary, to: Dictionary, hands: Dictionary, frames: int) -> void:
	var index: int = MOUSE_BUTTONS[hands.button]
	var viewport: Viewport = from.outlet if from.outlet else play.root
	move(from.at, from.outlet)
	if not things.is_still(from) or not things.is_still(to):
		return
	var hit := control_at(from.at, from.outlet)
	var name := name_of(hit) if hit else ""
	var kind: String = play.kind_of(hit) if hit else ""
	var before := hit.global_position if hit else Vector2.ZERO
	var is_hit := hit != null
	var ear := listen(hit)
	turn(index, true, from.at, from.outlet)
	await play.frames(1)
	for i in frames:
		move(from.at.lerp(to.at, float(i + 1) / frames), from.outlet)
		await play.frames(1)
	var data := viewport.gui_is_dragging()
	var below := control_at(to.at, to.outlet)
	var below_name := name_of(below) if below else ""
	turn(index, false, to.at, to.outlet)
	var is_taken := viewport.gui_is_drag_successful()
	await play.frames(1)
	stop_listening(ear)
	var text := "%s%s from %s%s to %s" % [did("dragged", hands), with_keys(hands), from.at, ", on %s (%s)," % [name, kind] if is_hit else ", on no Control,", to.at]
	text += str(from.get("remark", "")) + str(to.get("remark", ""))
	if data:
		text += ". " + ("%s took what was dropped" % below_name if is_taken else "%s did not take what was dropped" % below_name if below_name else "There is no Control to drop it on")
	elif is_instance_valid(hit) and hit.global_position != before:
		text += ". %s is at %s now, and was at %s" % [name, hit.global_position, before]
	elif told(ear):
		text += ": %s" % ", ".join(told(ear))
	elif is_hit and not "gui_input" in ear.heard:
		text += ", but %s did not get the mouse: %s" % [name, "the tree is paused" if play.paused else "`play` does not know why"]
	elif not is_hit and taker():
		text += ", but %s is open and takes all input" % name_of(taker())
	play.reply.text = text


# `wheel Rows down 3`, `wheel 320,200 up ctrl`
func wheel(what: String) -> void:
	var split := split_hands(what, false)
	var words := Array(split[0].split(" ", false))
	var count := 1
	if words.size() > 2 and words[-1].is_valid_int():
		count = int(words.pop_back())
	if words.size() < 2 or not WHEEL.has(words[-1]) or count < 1:
		play.reply.error = "write it as: wheel Rows down 3, or wheel 320,200 up"
		return
	var index: int = WHEEL[words.pop_back()]
	var place: Dictionary = await place_of(unquoted(" ".join(words)))
	if place:
		await with_changes(holding.bind(split[1].keys, wheel_at.bind(place, split[1], index, count)))


func wheel_at(place: Dictionary, hands: Dictionary, index: int, count: int) -> void:
	move(place.at, place.outlet)
	if not things.is_still(place):
		return
	var hit := control_at(place.at, place.outlet)
	var scrolls: Array[ScrollContainer] = []
	if hit:
		scrolls = scrolls_around(hit)
		if hit is ScrollContainer:
			scrolls.push_front(hit)
	var is_hit := hit != null
	var before := scrolls.map(func(scroll): return Vector2(scroll.scroll_horizontal, scroll.scroll_vertical))
	var ear := listen(hit)
	for _turn in count:
		for is_down in [true, false]:
			turn(index, is_down, place.at, place.outlet)
		await play.frames(1)
	stop_listening(ear)
	var text := "turned the wheel%s at %s, on %s" % [with_keys(hands), place.at, name_of(hit) if is_instance_valid(hit) else "no Control"]
	for i in scrolls.size():
		var now: Vector2 = Vector2(scrolls[i].scroll_horizontal, scrolls[i].scroll_vertical) if is_instance_valid(scrolls[i]) else before[i]
		if now != before[i]:
			play.reply.text = "%s. %s scrolled from %s to %s" % [text, name_of(scrolls[i]), before[i], now]
			return
	if told(ear):
		text += ": %s" % ", ".join(told(ear))
	elif taker() and not is_hit:
		text += ", but %s is open and takes all input" % name_of(taker())
	elif play.paused and is_instance_valid(hit) and not hit.can_process():
		text += ", but the tree is paused"
	elif scrolls:
		text += ", but %s did not scroll: it is at its end, or all of it is visible" % name_of(scrolls[0])
	play.reply.text = text


# The keyboard

func focused() -> Control:
	for window in open_popups():
		if window.has_focus():
			return window.gui_get_focus_owner()
	return play.root.gui_get_focus_owner()


func _unquote_type_payload(raw: String) -> String:
	if raw.length() >= 2 and raw[0] in "\"'" and raw[-1] == raw[0]:
		return raw.substr(1, raw.length() - 2).replace("\\\"", "\"")
	return raw


func type(text: String) -> void:
	if play.handles:
		var m := _type_handle_re.search(text)
		if m != null:
			var token := m.get_string(1)
			var raw_rest := m.get_string(2)
			var is_quoted := raw_rest.length() >= 2 and raw_rest[0] in "\"'" and raw_rest[-1] == raw_rest[0]
			var cur_focus := focused()
			var is_known: bool = play.handles.is_known_handle(token)
			var as_target := (is_known and (is_quoted or cur_focus == null)) or (cur_focus == null and is_quoted)
			if as_target:
				var payload := _unquote_type_payload(raw_rest)
				var target: Node = play.node_for(token)
				if target == null:
					play.reply.error = play.handles.why_missing(token)
					return
				if not (target is LineEdit or target is TextEdit):
					play.reply.error = "%s (%s) is not a text input (LineEdit or TextEdit)" % [name_of(target), target.get_class()]
					return
				var place: Dictionary = await _place_of_node(target)
				if not place:
					return
				await with_changes(type_into.bind(place, target, payload))
				return
	await with_changes(type_letters.bind(text))


func type_into(place: Dictionary, target: Node, text: String) -> void:
	move(place.at, place.outlet)
	turn(MOUSE_BUTTON_LEFT, true, place.at, place.outlet)
	await play.frames(1)
	turn(MOUSE_BUTTON_LEFT, false, place.at, place.outlet)
	await play.frames(1)
	if is_instance_valid(target) and target is Control and target.is_inside_tree() and focused() != target:
		(target as Control).grab_focus()
		await play.frames(1)
	if text.is_empty():
		play.reply.text = "focused %s (empty text)" % name_of(target)
		return
	await type_letters(text)


func type_letters(text: String) -> void:
	var control := focused()
	var ear := listen(control)
	for letter in text:
		send_key(KEY_NONE, true, letter.unicode_at(0))
		await play.frames(1)
	await play.frames(1)
	stop_listening(ear)
	if "text_changed" in ear.heard and is_instance_valid(control):
		var shown_text: String = play.handles.text_of(control) if (play.handles and control is LineEdit and control.secret) else str(control.text)
		play.reply.text = "typed into %s, which says %s" % [name_of(control), changes.shorten(shown_text)]
	elif control is LineEdit or control is TextEdit:
		var why := "`play` does not know why"
		if not control.editable:
			why = "it is not editable"
		elif not control.can_process():
			why = "the tree is paused"
		elif control is LineEdit and not control.is_editing():
			why = "it has the focus and is not being edited. `click` it first"
		elif control is LineEdit and control.max_length > 0 and control.text.length() >= control.max_length:
			why = "it is full, with %d letters" % control.max_length
		play.reply.error = "typed, but %s did not change: %s" % [name_of(control), why]
	elif has_key_listener():
		play.reply.text = "typed with %s. The game has nodes that listen to keys, and `play` cannot tell what they did" % (
			"the focus on %s, which takes no text" % name_of(control) if control else "no focus")
	else:
		play.reply.error = "typed, but nothing took it: %s. `click` a LineEdit or TextEdit first" % (
			"%s has the focus and takes no text" % name_of(control) if control else "no Control has the focus")


func has_key_listener() -> bool:
	for node in play.root.find_children("*", "", true, false):
		if node.is_processing_input() or node.is_processing_unhandled_input() or node.is_processing_unhandled_key_input() or node.is_processing_shortcut_input():
			if node.can_process():
				return true
	return false


func act(action: String, frames: int) -> void:
	if not InputMap.has_action(action):
		var own := InputMap.get_actions().filter(func(a): return not str(a).begins_with("ui_"))
		play.reply.error = "the project has no action \"%s\". It has %s, and Godot's ui_accept, ui_left, .." % [action, ", ".join(own) if own else "none of its own"]
		return
	await with_changes(hold_action.bind(action, frames))


func hold_action(action: String, frames: int) -> void:
	for is_down in [true, false]:
		var event := InputEventAction.new()
		event.action = action
		event.pressed = is_down
		event.strength = 1.0 if is_down else 0.0
		play.proofs.around(give.bind(event), play.root, null)
		await play.frames(frames if is_down else 1)


func key(wanted: String, frames: int) -> void:
	var code := key_called(wanted)
	if code & KEY_CODE_MASK == KEY_NONE:
		var near := near_keys(wanted.get_slice("+", wanted.get_slice_count("+") - 1))
		play.reply.error = "Godot has no key \"%s\". %sNames are like Space, Left, Escape, A, -, Ctrl+S" % [wanted, "Did you mean %s? " % ", ".join(near) if near else ""]
		return
	await with_changes(hold_key.bind(code, frames))


# Godot calls the key `-` Minus. What stands on a key names it just as well: `-`, `Ctrl++`.
func key_called(wanted: String) -> int:
	var code := OS.find_keycode_from_string(wanted)
	if code & KEY_CODE_MASK or not wanted:
		return code
	var sign := wanted.unicode_at(wanted.length() - 1)
	if sign <= 32 or sign >= 127 or (wanted.length() > 1 and wanted[-2] != "+"):
		return KEY_NONE
	return OS.find_keycode_from_string(wanted.left(-1) + OS.get_keycode_string(sign))


func near_keys(wanted: String) -> PackedStringArray:
	var found := {}
	for code in range(KEY_ESCAPE, KEY_ESCAPE + 200) + range(32, 127):
		var named := OS.get_keycode_string(code)
		var likeness := named.to_lower().similarity(wanted.to_lower())
		if likeness >= 0.5:
			found[named] = likeness
	var names := found.keys()
	names.sort_custom(func(a, b): return found[a] > found[b])
	return PackedStringArray(names.slice(0, 3))


func hold_key(code: int, frames: int) -> void:
	send_key(code, true, letter_of(code))
	await play.frames(frames)
	send_key(code, false)
	await play.frames(1)


# Captured-mouse / relative motion: `mouse-delta dx,dy [steps N]`
func mouse_delta(what: String) -> void:
	var tokens := Array(what.strip_edges().split(" ", false))
	if tokens.is_empty():
		play.reply.error = "write it as: mouse-delta dx,dy [steps N]"
		return
	var parsed: Variant = _parse_vec2(tokens[0])
	if not (parsed is Vector2):
		play.reply.error = "`mouse-delta` needs finite coordinates dx,dy, e.g. `mouse-delta 60,-20`"
		return
	var delta: Vector2 = parsed
	var steps := 1
	if tokens.size() == 3 and tokens[1].to_lower() == "steps":
		if not tokens[2].is_valid_int():
			play.reply.error = "`mouse-delta` steps must be an integer between 1 and 600"
			return
		steps = int(tokens[2])
		if steps <= 0 or steps > 600:
			play.reply.error = "`mouse-delta` steps must be between 1 and 600, got %d" % steps
			return
	elif tokens.size() != 1:
		play.reply.error = "write it as: mouse-delta dx,dy [steps N]"
		return
	await with_changes(_apply_mouse_delta.bind(delta, steps))


func _apply_mouse_delta(delta: Vector2, steps: int) -> void:
	var accum := Vector2.ZERO
	var win_size := play.root.get_visible_rect().size
	var max_x := maxf(0.0, win_size.x - 1.0)
	var max_y := maxf(0.0, win_size.y - 1.0)
	for i in steps:
		var target_total := delta * (float(i + 1) / float(steps))
		var chunk := target_total - accum
		accum = target_total
		var pos := mouse
		if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
			if win_size.x > 0.0 and win_size.y > 0.0:
				if not Rect2(Vector2.ZERO, win_size).has_point(pos) or pos == Vector2.ZERO:
					pos = win_size * 0.5
				pos = Vector2(clampf(pos.x, 0.0, max_x), clampf(pos.y, 0.0, max_y))
		else:
			pos = pos + chunk
			if win_size.x > 0.0 and win_size.y > 0.0:
				pos = Vector2(clampf(pos.x, 0.0, max_x), clampf(pos.y, 0.0, max_y))
		mouse = pos
		outlet_now = null
		var event := InputEventMouseMotion.new()
		event.button_mask = held
		event.relative = chunk
		send(event, pos, null, true)
		await play.frames(1)
	play.reply.text = "moved mouse by (%s)%s" % [_fmt_vec2(delta), " over %d steps" % steps if steps > 1 else ""]
	play.reply.value = {"dx": delta.x, "dy": delta.y, "steps": steps, "mouse": play.plain(mouse)}


# ---------------------------------------------------------------------------
# 3D and 2D world clicking, hovering, dragging, and camera staging
# ---------------------------------------------------------------------------

func _fmt_vec3(v: Vector3) -> String:
	return "%s,%s,%s" % [str(snappedf(v.x, 0.01)), str(snappedf(v.y, 0.01)), str(snappedf(v.z, 0.01))]


func _parse_vec3(text: String) -> Variant:
	var cleaned := text.strip_edges()
	if cleaned.begins_with("(") and cleaned.ends_with(")"):
		cleaned = cleaned.substr(1, cleaned.length() - 2)
	var parts := cleaned.split(",")
	if parts.size() != 3:
		return null
	var p0 := parts[0].strip_edges()
	var p1 := parts[1].strip_edges()
	var p2 := parts[2].strip_edges()
	if not (p0.is_valid_float() and p1.is_valid_float() and p2.is_valid_float()):
		return null
	var v := Vector3(float(p0), float(p1), float(p2))
	if is_nan(v.x) or is_inf(v.x) or is_nan(v.y) or is_inf(v.y) or is_nan(v.z) or is_inf(v.z):
		return null
	return v


func _world_center_of(node: Node3D) -> Vector3:
	for part in [node] + node.find_children("*", "GeometryInstance3D", true, false):
		if part is GeometryInstance3D and part.is_visible_in_tree() and mesh_of(part):
			return part.global_transform * part.get_aabb().get_center()
	return node.global_position


# Resolves `<x,y,z | Node3D | @N | @place | group:<name>>` into a 3D world target dictionary without requiring on-screen visibility.
func _resolve_world_target(text: String, pick_index := -1) -> Dictionary:
	var wanted := unquoted(text.strip_edges())
	if wanted.is_empty():
		play.reply.error = "needs a 3D target: x,y,z, Node3D path/name, @N handle, @place, or group:<name>"
		return {}
	if wanted.begins_with("group:"):
		var grouped := _pick_group_node(wanted, pick_index)
		if grouped == null:
			return {}
		if not (grouped is Node3D):
			play.reply.error = "%s (%s) is not a Node3D" % [name_of(grouped), grouped.get_class()]
			return {}
		var n3 := grouped as Node3D
		return {"kind": "node", "point": _world_center_of(n3), "label": name_of(n3), "cure_target": play.short_path(n3), "node": n3, "thing": null}
	var parsed: Variant = _parse_vec3(wanted)
	if parsed is Vector3:
		var pt: Vector3 = parsed
		return {"kind": "point", "point": pt, "label": "(%s)" % _fmt_vec3(pt), "cure_target": _fmt_vec3(pt), "node": null, "thing": null}
	if play.handles and play.handles.is_handle(wanted):
		var target: Node = play.node_for(wanted)
		if target == null:
			play.reply.error = play.handles.why_missing(wanted)
			return {}
		if not (target is Node3D):
			play.reply.error = "%s (%s) is not a Node3D; use `click %s` for 2D/UI nodes" % [name_of(target), target.get_class(), wanted]
			return {}
		var n3 := target as Node3D
		return {"kind": "node", "point": _world_center_of(n3), "label": name_of(n3), "cure_target": play.short_path(n3), "node": n3, "thing": null}
	if wanted.begins_with("@"):
		var named_place: Dictionary = things.world_point_of(wanted, false)
		if named_place.has("error"):
			play.reply.error = str(named_place.error)
			return {}
		if named_place.has("point"):
			var pt: Vector3 = named_place.point
			return {"kind": "place", "point": pt, "label": str(named_place.label), "cure_target": _fmt_vec3(pt), "node": named_place.node, "thing": named_place.thing}
		# Fall through to Node3D lookup for Godot auto-generated names like `@MeshInstance3D@42`.
		var auto_node: Node = play.find(wanted)
		if auto_node != null:
			if not (auto_node is Node3D):
				play.reply.error = "%s (%s) is not a Node3D; use `click` for 2D/UI nodes" % [name_of(auto_node), auto_node.get_class()]
				return {}
			var n3 := auto_node as Node3D
			return {"kind": "node", "point": _world_center_of(n3), "label": name_of(n3), "cure_target": play.short_path(n3), "node": n3, "thing": null}
		play.reply.error = "no 3D @place or Node3D matches %s" % JSON.stringify(wanted)
		return {}
	var node: Node = play.find(wanted)
	if node != null:
		if node is Node3D:
			var n3 := node as Node3D
			return {"kind": "node", "point": _world_center_of(n3), "label": name_of(n3), "cure_target": play.short_path(n3), "node": n3, "thing": null}
		var place_hit: Dictionary = things.world_point_of(wanted, false)
		if place_hit.has("point"):
			var pt: Vector3 = place_hit.point
			return {"kind": "place", "point": pt, "label": str(place_hit.label), "cure_target": _fmt_vec3(pt), "node": place_hit.node, "thing": place_hit.thing}
		play.reply.error = "%s (%s) is not a Node3D; use `click` for 2D/UI nodes" % [name_of(node), node.get_class()]
		return {}
	var unknown_err: String = play.reply.error
	play.reply.erase("error")
	var by_place: Dictionary = things.world_point_of(wanted, false)
	if by_place.has("error"):
		play.reply.error = str(by_place.error)
		return {}
	if by_place.has("point"):
		var pt: Vector3 = by_place.point
		return {"kind": "place", "point": pt, "label": str(by_place.label), "cure_target": _fmt_vec3(pt), "node": by_place.node, "thing": by_place.thing}
	play.reply.error = "%s (expected x,y,z, Node3D, @N, @place, or group:<name>)" % unknown_err
	return {}


func _world_center_2d_of(node: Node2D) -> Vector2:
	if node.has_method("get_rect"):
		return node.global_transform * node.get_rect().get_center()
	for child in node.find_children("*", "Node2D", true, false):
		if child is Node2D and child.is_visible_in_tree() and child.has_method("get_rect"):
			return child.global_transform * child.get_rect().get_center()
	return node.global_position


# Resolves `<x,y | Node2D | @N | @place | group:<name>>` into a 2D world target dictionary.
func _resolve_world_target_2d(text: String, pick_index := -1) -> Dictionary:
	var wanted := unquoted(text.strip_edges())
	if wanted.is_empty():
		play.reply.error = "needs a 2D target: x,y, Node2D path/name, @N handle, @place, or group:<name>"
		return {}
	if wanted.begins_with("group:"):
		var grouped := _pick_group_node(wanted, pick_index)
		if grouped == null:
			return {}
		if not (grouped is Node2D):
			play.reply.error = "%s (%s) is not a Node2D" % [name_of(grouped), grouped.get_class()]
			return {}
		var n2 := grouped as Node2D
		var pt2 := _world_center_2d_of(n2)
		return {"kind": "node", "point": pt2, "label": name_of(n2), "cure_target": _fmt_vec2(pt2), "node": n2, "thing": null}
	var parsed: Variant = _parse_vec2(wanted)
	if parsed is Vector2:
		var pt: Vector2 = parsed
		return {"kind": "point", "point": pt, "label": "(%s)" % _fmt_vec2(pt), "cure_target": _fmt_vec2(pt), "node": null, "thing": null}
	if play.handles and play.handles.is_handle(wanted):
		var target: Node = play.node_for(wanted)
		if target == null:
			play.reply.error = play.handles.why_missing(wanted)
			return {}
		if not (target is Node2D):
			play.reply.error = "%s (%s) is not a Node2D; use `click %s` for UI controls" % [name_of(target), target.get_class(), wanted]
			return {}
		var n2 := target as Node2D
		var pt2 := _world_center_2d_of(n2)
		return {"kind": "node", "point": pt2, "label": name_of(n2), "cure_target": _fmt_vec2(pt2), "node": n2, "thing": null}
	if wanted.begins_with("@"):
		var named_place: Dictionary = things.world_point_of(wanted, true)
		if named_place.has("error"):
			play.reply.error = str(named_place.error)
			return {}
		if named_place.has("point"):
			var pt: Vector2 = named_place.point
			return {"kind": "place", "point": pt, "label": str(named_place.label), "cure_target": _fmt_vec2(pt), "node": named_place.node, "thing": named_place.thing}
		var auto_node: Node = play.find(wanted)
		if auto_node != null:
			if not (auto_node is Node2D):
				play.reply.error = "%s (%s) is not a Node2D; use `click` for UI controls" % [name_of(auto_node), auto_node.get_class()]
				return {}
			var n2 := auto_node as Node2D
			var pt2 := _world_center_2d_of(n2)
			return {"kind": "node", "point": pt2, "label": name_of(n2), "cure_target": _fmt_vec2(pt2), "node": n2, "thing": null}
		play.reply.error = "no 2D @place or Node2D matches %s" % JSON.stringify(wanted)
		return {}
	var node: Node = play.find(wanted)
	if node != null:
		if node is Node2D:
			var n2 := node as Node2D
			var pt2 := _world_center_2d_of(n2)
			return {"kind": "node", "point": pt2, "label": name_of(n2), "cure_target": _fmt_vec2(pt2), "node": n2, "thing": null}
		var place_hit: Dictionary = things.world_point_of(wanted, true)
		if place_hit.has("point"):
			var pt: Vector2 = place_hit.point
			return {"kind": "place", "point": pt, "label": str(place_hit.label), "cure_target": _fmt_vec2(pt), "node": place_hit.node, "thing": place_hit.thing}
		play.reply.error = "%s (%s) is not a Node2D; use `click` for UI controls" % [name_of(node), node.get_class()]
		return {}
	var unknown_err: String = play.reply.error
	play.reply.erase("error")
	var by_place: Dictionary = things.world_point_of(wanted, true)
	if by_place.has("error"):
		play.reply.error = str(by_place.error)
		return {}
	if by_place.has("point"):
		var pt: Vector2 = by_place.point
		return {"kind": "place", "point": pt, "label": str(by_place.label), "cure_target": _fmt_vec2(pt), "node": by_place.node, "thing": by_place.thing}
	play.reply.error = "%s (expected x,y, Node2D, @N, @place, or group:<name>)" % unknown_err
	return {}


# Projects a 2D world target through `get_canvas_transform()` (respecting active Camera2D) and checks off_screen / blocked.
func _place_world_2d(text: String, pick_index := -1) -> Dictionary:
	var target := _resolve_world_target_2d(text, pick_index)
	if target.is_empty():
		return {}
	var exclusive := taker()
	if exclusive != null and exclusive.visible:
		var blk := node_diag(exclusive)
		play.reply.blocker = blk
		_set_world_error("blocked", "blocked: %s is open and takes all input; close it before clicking %s" % [name_of(exclusive), target.label], {"target": target.label, "blocker": blk})
		return {}
	if target.kind == "node" and not (target.node as Node2D).is_visible_in_tree():
		play.reply.error = "%s is hidden. If the game is still building it, `step 30` first" % name_of(target.node)
		return {}
	var window := Rect2(Vector2.ZERO, play.root.get_visible_rect().size)
	var point: Vector2 = target.point
	var canvas_xform: Transform2D = (target.node as CanvasItem).get_canvas_transform() if (target.node is CanvasItem) else play.root.get_canvas_transform()
	var at: Vector2 = canvas_xform * point
	var has_cam2d := play.root.get_camera_2d() != null
	var cure := "camera2d set %s" % str(target.cure_target)
	if not window.has_point(at):
		var target_val: Variant = node_diag(target.node) if target.kind == "node" else target.label
		var hint := "Pan first: `%s`" % cure if has_cam2d else "Pan Camera2D (`%s`) or move the target inside the viewport" % cure
		_set_world_error(
			"off_screen",
			"%s is off-screen at %d,%d (viewport %dx%d). %s" % [target.label, roundi(at.x), roundi(at.y), int(window.size.x), int(window.size.y), hint],
			{"target": target_val, "world_point": play.plain(point), "screen": play.plain(at), "viewport": play.plain(window.size), "cure": cure},
		)
		return {}
	move(at)
	var hit := control_at(at, null)
	if things.stops(hit):
		var blk := node_diag(hit)
		play.reply.blocker = blk
		var target_val: Variant = node_diag(target.node) if target.kind == "node" else target.label
		if target.kind == "node":
			play.reply.target = target_val
		_set_world_error(
			"blocked",
			"blocked: %s at %d,%d is covered by UI %s (%s). Hide it or pan the camera (`%s`)" % [target.label, roundi(at.x), roundi(at.y), name_of(hit), play.kind_of(hit), cure],
			{"target": target_val, "blocker": blk, "world_point": play.plain(point), "screen": play.plain(at), "cure": cure},
		)
		return {}
	var place := {
		"at": at,
		"outlet": null,
		"node": target.node,
		"point": point,
		"label": target.label,
		"is_2d": true,
		"world": (", on %s at world (%s)" % [name_of(target.node), _fmt_vec2(point)]) if target.kind == "node" else (", at world (%s)" % _fmt_vec2(point)),
	}
	if target.thing != null and target.node != null and target.node.has_method("_play_pointed"):
		place.thing = target.thing
	return place


# Dispatches `click-world` / `hover-world` / `drag-world` cleanly between 3D and 2D targets.
func _place_world(text: String, pick_index := -1) -> Dictionary:
	var wanted := unquoted(text.strip_edges())
	if wanted.is_empty():
		play.reply.error = "needs a world target: x,y,z or x,y, Node3D/Node2D, @N, @place, or group:<name>"
		return {}
	if _parse_vec3(wanted) is Vector3:
		return _place_world_3d(wanted, pick_index)
	if _parse_vec2(wanted) is Vector2:
		return _place_world_2d(wanted, pick_index)
	if wanted.begins_with("group:"):
		var grouped := _pick_group_node(wanted, pick_index)
		if grouped == null:
			return {}
		if grouped is Node3D:
			return _place_world_3d(wanted, pick_index)
		if grouped is Node2D:
			return _place_world_2d(wanted, pick_index)
		play.reply.error = "%s (%s) is neither Node3D nor Node2D; use `click` for UI controls" % [name_of(grouped), grouped.get_class()]
		return {}
	if play.handles and play.handles.is_handle(wanted):
		var hnode: Node = play.node_for(wanted)
		if hnode is Node2D:
			return _place_world_2d(wanted, pick_index)
		return _place_world_3d(wanted, pick_index)
	var has_cam3d := play.root.get_camera_3d() != null
	var has_cam2d := play.root.get_camera_2d() != null
	if wanted.begins_with("@"):
		if has_cam3d and not things.world_point_of(wanted, false).is_empty():
			return _place_world_3d(wanted, pick_index)
		if not things.world_point_of(wanted, true).is_empty():
			return _place_world_2d(wanted, pick_index)
		return _place_world_3d(wanted, pick_index) if has_cam3d else _place_world_2d(wanted, pick_index)
	var found_node: Node = play.find(wanted)
	if found_node != null:
		if found_node is Node3D:
			return _place_world_3d(wanted, pick_index)
		if found_node is Node2D:
			return _place_world_2d(wanted, pick_index)
	play.reply.erase("error")
	if has_cam3d:
		if not things.world_point_of(wanted, false).is_empty() or not has_cam2d:
			return _place_world_3d(wanted, pick_index)
	return _place_world_2d(wanted, pick_index) if (has_cam2d or not (play.current_scene is Node3D)) else _place_world_3d(wanted, pick_index)


func _set_world_error(kind: String, message: String, extra := {}) -> void:
	play.reply.error = message
	play.reply.error_kind = kind
	var val := {"error": kind}
	for k in extra:
		val[k] = extra[k]
	play.reply.value = val


# Projects a 3D world target through the active Camera3D and checks behind_camera / off_screen / blocked.
func _place_world_3d(text: String, pick_index := -1) -> Dictionary:
	var camera: Camera3D = play.root.get_camera_3d()
	if camera == null:
		_set_world_error("no_camera", "no active Camera3D in the scene; cannot project 3D target %s" % JSON.stringify(text), {"target": text})
		return {}
	var target := _resolve_world_target(text, pick_index)
	if target.is_empty():
		return {}
	var exclusive := taker()
	if exclusive != null and exclusive.visible:
		var blk := node_diag(exclusive)
		play.reply.blocker = blk
		_set_world_error("blocked", "blocked: %s is open and takes all input; close it before clicking %s" % [name_of(exclusive), target.label], {"target": target.label, "blocker": blk})
		return {}
	var window := Rect2(Vector2.ZERO, play.root.get_visible_rect().size)
	var point: Vector3 = target.point
	var cure := "camera look-at %s" % str(target.cure_target)
	if target.kind == "node":
		var node: Node3D = target.node
		if not node.is_visible_in_tree():
			play.reply.error = "%s is hidden. If the game is still building it, `step 30` first" % name_of(node)
			return {}
		var parts := world_parts()
		var free: Array[Vector2] = []
		var outside := {}
		var covered := {}
		var drawn := false
		var tried := 0
		for part in [node] + node.find_children("*", "GeometryInstance3D", true, false):
			if not part is GeometryInstance3D or not part.is_visible_in_tree():
				continue
			drawn = true
			for pt in points_of(part):
				tried += 1
				if camera.is_position_behind(pt):
					continue
				var at := camera.unproject_position(pt)
				if not window.has_point(at):
					outside = {"at": at}
					continue
				var first := drawn_at(at, parts)
				if first and (first == node or node.is_ancestor_of(first)):
					free.append(at)
				elif not covered:
					covered = {"at": at, "occluder": first}
		if not free.is_empty():
			var middle: Vector2 = free.reduce(func(sum, at): return sum + at, Vector2.ZERO) / free.size()
			free.sort_custom(func(a, b): return a.distance_squared_to(middle) < b.distance_squared_to(middle))
			var over: Control = null
			for at in free:
				move(at)
				var hit := control_at(at, null)
				if not things.stops(hit):
					return {
						"at": at,
						"outlet": null,
						"node": node,
						"point": point,
						"label": target.label,
						"world": ", on %s at world (%s)" % [name_of(node), _fmt_vec3(point)],
					}
				over = hit if over == null else over
			var target_info := node_diag(node)
			var blk := node_diag(over)
			play.reply.target = target_info
			play.reply.blocker = blk
			_set_world_error(
				"blocked",
				"blocked: %s at %d,%d is covered by UI %s (%s). Hide it or move the camera (`camera set <x,y,z> look-at %s`)" % [name_of(node), roundi(free[0].x), roundi(free[0].y), name_of(over), play.kind_of(over), str(target.cure_target)],
				{"target": target_info, "blocker": blk, "world_point": play.plain(point), "screen": play.plain(free[0]), "cure": cure},
			)
			return {}
		if not covered.is_empty():
			var occ: Node = covered.get("occluder")
			var target_info := node_diag(node)
			var blk := node_diag(occ) if occ and is_instance_valid(occ) else {}
			play.reply.target = target_info
			if not blk.is_empty():
				play.reply.blocker = blk
			var occ_label := name_in_world(occ) if occ and is_instance_valid(occ) else "another 3D object"
			_set_world_error(
				"blocked",
				"blocked: %s is occluded in 3D by %s at %d,%d. Move the camera to see it, e.g. `camera set <x,y,z> look-at %s`" % [name_of(node), occ_label, roundi(covered.at.x), roundi(covered.at.y), str(target.cure_target)],
				{"target": target_info, "blocker": blk, "world_point": play.plain(point), "screen": play.plain(covered.at), "cure": "camera set <x,y,z> look-at %s" % str(target.cure_target)},
			)
			return {}
		if not outside.is_empty():
			var out_at: Vector2 = outside.at
			_set_world_error(
				"off_screen",
				"%s is off-screen at %d,%d (viewport %dx%d). Aim first: `%s`" % [name_of(node), roundi(out_at.x), roundi(out_at.y), int(window.size.x), int(window.size.y), cure],
				{"target": node_diag(node), "world_point": play.plain(point), "screen": play.plain(out_at), "viewport": play.plain(window.size), "cure": cure},
			)
			return {}
		if drawn or camera.is_position_behind(point):
			_set_world_error(
				"behind_camera",
				"%s is behind the camera. Aim first: `%s`" % [name_of(node), cure],
				{"target": node_diag(node), "world_point": play.plain(point), "cure": cure},
			)
			return {}
		# Node3D without visible GeometryInstance3D: project its world origin directly.
		var origin_at := camera.unproject_position(point)
		if not window.has_point(origin_at):
			_set_world_error(
				"off_screen",
				"%s is off-screen at %d,%d (viewport %dx%d). Aim first: `%s`" % [name_of(node), roundi(origin_at.x), roundi(origin_at.y), int(window.size.x), int(window.size.y), cure],
				{"target": node_diag(node), "world_point": play.plain(point), "screen": play.plain(origin_at), "viewport": play.plain(window.size), "cure": cure},
			)
			return {}
		move(origin_at)
		var origin_hit := control_at(origin_at, null)
		if things.stops(origin_hit):
			var target_info := node_diag(node)
			var blk := node_diag(origin_hit)
			play.reply.target = target_info
			play.reply.blocker = blk
			_set_world_error(
				"blocked",
				"blocked: %s at %d,%d is covered by UI %s (%s). Hide it or move the camera (`camera set <x,y,z> look-at %s`)" % [name_of(node), roundi(origin_at.x), roundi(origin_at.y), name_of(origin_hit), play.kind_of(origin_hit), str(target.cure_target)],
				{"target": target_info, "blocker": blk, "world_point": play.plain(point), "screen": play.plain(origin_at), "cure": cure},
			)
			return {}
		return {
			"at": origin_at,
			"outlet": null,
			"node": node,
			"point": point,
			"label": target.label,
			"world": ", on %s at world (%s)" % [name_of(node), _fmt_vec3(point)],
		}
	# Raw `x,y,z` point or `@place` Vector3.
	if camera.is_position_behind(point):
		_set_world_error(
			"behind_camera",
			"%s is behind the camera. Aim first: `%s`" % [target.label, cure],
			{"target": target.label, "world_point": play.plain(point), "cure": cure},
		)
		return {}
	var at := camera.unproject_position(point)
	if not window.has_point(at):
		_set_world_error(
			"off_screen",
			"%s projects off-screen to %d,%d (viewport %dx%d). Aim first: `%s`" % [target.label, roundi(at.x), roundi(at.y), int(window.size.x), int(window.size.y), cure],
			{"target": target.label, "world_point": play.plain(point), "screen": play.plain(at), "viewport": play.plain(window.size), "cure": cure},
		)
		return {}
	move(at)
	var hit := control_at(at, null)
	if things.stops(hit):
		var blk := node_diag(hit)
		play.reply.blocker = blk
		_set_world_error(
			"blocked",
			"blocked: %s projects to %d,%d, covered by UI %s (%s). Hide it or move the camera (`camera set <x,y,z> look-at %s`)" % [target.label, roundi(at.x), roundi(at.y), name_of(hit), play.kind_of(hit), str(target.cure_target)],
			{"target": target.label, "blocker": blk, "world_point": play.plain(point), "screen": play.plain(at), "cure": cure},
		)
		return {}
	var place := {
		"at": at,
		"outlet": null,
		"node": target.node,
		"point": point,
		"label": target.label,
		"world": ", at world (%s)" % _fmt_vec3(point),
	}
	if target.thing != null and target.node != null and target.node.has_method("_play_pointed"):
		place.thing = target.thing
	return place


# `click-world <x,y,z | x,y | Node3D | Node2D | @N | @place | group:<name>> [--index N] [right|middle] [shift|ctrl|alt|meta]`
func click_world(what: String, frames: int) -> void:
	var idx_info := extract_index(what)
	if idx_info.has("error"):
		return
	var split := split_hands(idx_info.text)
	if str(split[0]).strip_edges().is_empty():
		play.reply.error = "write it as: click-world <x,y,z | x,y | Node | @N | @place | group:<name>> [--index N] [right|middle] [shift|ctrl|alt|meta]"
		return
	var place := _place_world(split[0], idx_info.index)
	if place.is_empty():
		return
	await with_changes(holding.bind(split[1].keys, _click_world_at.bind(place, split[1], frames)))


func _click_world_at(place: Dictionary, hands: Dictionary, frames: int) -> void:
	await click_at(place, hands, frames)
	if not play.reply.has("error"):
		var val := {
			"world_point": play.plain(place.point),
			"screen": play.plain(place.at),
			"target": place.label,
		}
		if (place.node is Node3D or place.node is Node2D) and is_instance_valid(place.node):
			val["node"] = play.short_path(place.node)
		play.reply.value = val


# `hover-world <x,y,z | x,y | Node3D | Node2D | @N | @place | group:<name>> [--index N]`
func hover_world(what: String, frames: int) -> void:
	is_hovering = true
	await with_changes(_hover_world_at.bind(what, frames))
	is_hovering = false


func _hover_world_at(what: String, frames: int) -> void:
	var idx_info := extract_index(what)
	if idx_info.has("error"):
		return
	var place := _place_world(unquoted(idx_info.text), idx_info.index)
	if place.is_empty():
		return
	move(place.at, null)
	await play.frames(maxi(frames, 2))
	var val := {
		"world_point": play.plain(place.point),
		"screen": play.plain(place.at),
		"target": place.label,
	}
	if (place.node is Node3D or place.node is Node2D) and is_instance_valid(place.node):
		val["node"] = play.short_path(place.node)
	play.reply.value = val
	play.reply.text = "the mouse is at %s%s" % [place.at, place.get("world", "")]


# `drag-world <from> <to> [right|middle] [shift|ctrl|alt|meta] [steps N]` for 3D and 2D world targets.
func drag_world(what: String, frames: int) -> void:
	var parts := RegEx.create_from_string("\"(?:[^\"\\\\]|\\\\.)+\"|(?<!\\S)'[^']+'(?!\\S)|\\S+").search_all(what).map(func(part): return unquoted(part.get_string()))
	if parts.size() < 2:
		play.reply.error = "write it as: drag-world <from> <to> [right|middle] [shift|ctrl|alt|meta] [steps N]"
		return
	var tail := parts.slice(2)
	var steps := frames if frames > 0 else DRAG_FRAMES
	var hand_tokens := []
	var i := 0
	while i < tail.size():
		if tail[i].to_lower() == "steps":
			if i + 1 >= tail.size() or not tail[i + 1].is_valid_int():
				play.reply.error = "`drag-world` steps must be an integer between 1 and 600"
				return
			steps = int(tail[i + 1])
			if steps <= 0 or steps > 600:
				play.reply.error = "`drag-world` steps must be between 1 and 600, got %d" % steps
				return
			i += 2
		else:
			hand_tokens.append(tail[i])
			i += 1
	var hands := read_hands(hand_tokens)
	if not hands:
		play.reply.error = "write it as: drag-world <from> <to> [right|middle] [shift|ctrl|alt|meta] [steps N]"
		return
	var to_place := _place_world(parts[1])
	if to_place.is_empty():
		return
	var from_place := _place_world(parts[0])
	if from_place.is_empty():
		return
	await with_changes(holding.bind(hands.keys, _drag_world_between.bind(from_place, to_place, hands, steps)))


func _drag_world_between(from_place: Dictionary, to_place: Dictionary, hands: Dictionary, steps: int) -> void:
	await drag_between(from_place, to_place, hands, steps)
	if not play.reply.has("error"):
		play.reply.value = {
			"from_world": play.plain(from_place.point),
			"to_world": play.plain(to_place.point),
			"from_screen": play.plain(from_place.at),
			"to_screen": play.plain(to_place.at),
			"steps": steps,
		}


# Staging verb `camera` / `camera look-at <target>` / `camera set <x,y,z> [look-at <target>]` / `camera turn <yaw,pitch>`
func camera(rest: String) -> void:
	var cam: Camera3D = play.root.get_camera_3d()
	if cam == null:
		_set_world_error("no_camera", "no active Camera3D in the scene")
		return
	var trimmed := rest.strip_edges()
	if trimmed.is_empty() or trimmed == "info" or trimmed == "get":
		var info := _camera_info(cam)
		play.reply.value = info
		play.reply.text = "camera %s at (%s) rot (%s) deg fov %.1f" % [
			info.node,
			_fmt_vec3(cam.global_position),
			_fmt_vec3(cam.global_rotation_degrees),
			cam.fov,
		]
		return
	if trimmed.begins_with("look-at "):
		var target_str := trimmed.substr("look-at ".length()).strip_edges()
		var target := _resolve_world_target(target_str)
		if target.is_empty():
			return
		var pt: Vector3 = target.point
		if cam.global_position.is_equal_approx(pt):
			play.reply.error = "camera %s is already at (%s); move it first with `camera set <x,y,z> look-at ...`" % [play.short_path(cam), _fmt_vec3(pt)]
			return
		_safe_look_at(cam, pt)
		await _verify_camera_staged(cam, "aimed camera %s at %s" % [play.short_path(cam), target.label])
		return
	if trimmed.begins_with("set "):
		var args := trimmed.substr("set ".length()).strip_edges()
		var pos_str := args
		var look_str := ""
		var la_idx := args.find(" look-at ")
		if la_idx >= 0:
			pos_str = args.left(la_idx).strip_edges()
			look_str = args.substr(la_idx + " look-at ".length()).strip_edges()
		var parsed_pos: Variant = _parse_vec3(pos_str)
		if not (parsed_pos is Vector3):
			play.reply.error = "write it as: camera set x,y,z [look-at <target>]"
			return
		var pos: Vector3 = parsed_pos
		if not look_str.is_empty():
			var target := _resolve_world_target(look_str)
			if target.is_empty():
				return
			var pt: Vector3 = target.point
			if pos.is_equal_approx(pt):
				play.reply.error = "camera position (%s) and look-at target (%s) are identical" % [_fmt_vec3(pos), _fmt_vec3(pt)]
				return
			cam.global_position = pos
			_safe_look_at(cam, pt)
			await _verify_camera_staged(cam, "moved camera %s to (%s) looking at %s" % [play.short_path(cam), _fmt_vec3(pos), target.label])
		else:
			cam.global_position = pos
			await _verify_camera_staged(cam, "moved camera %s to (%s)" % [play.short_path(cam), _fmt_vec3(pos)])
		return
	if trimmed.begins_with("turn "):
		var args := trimmed.substr("turn ".length()).strip_edges()
		var parts := args.split(",")
		if parts.size() != 2 or not parts[0].strip_edges().is_valid_float() or not parts[1].strip_edges().is_valid_float():
			play.reply.error = "write it as: camera turn yaw,pitch (degrees, e.g. camera turn 45,-15)"
			return
		var yaw := float(parts[0].strip_edges())
		var pitch := float(parts[1].strip_edges())
		var rot := cam.global_rotation_degrees
		rot.y += yaw
		rot.x = clampf(rot.x + pitch, -89.0, 89.0)
		cam.global_rotation_degrees = rot
		await _verify_camera_staged(cam, "turned camera %s by yaw=%.1f, pitch=%.1f deg" % [play.short_path(cam), yaw, pitch])
		return
	play.reply.error = "write it as: camera, camera look-at <target>, camera set x,y,z [look-at <target>], or camera turn yaw,pitch"


func _safe_look_at(cam: Camera3D, target_pos: Vector3) -> void:
	var dir := (target_pos - cam.global_position).normalized()
	var up := Vector3.UP
	if absf(dir.dot(up)) > 0.999:
		up = Vector3.FORWARD
	cam.look_at(target_pos, up)


func _camera_info(cam: Camera3D) -> Dictionary:
	var proj := "perspective"
	if cam.projection == Camera3D.PROJECTION_ORTHOGONAL:
		proj = "orthogonal"
	elif cam.projection == Camera3D.PROJECTION_FRUSTUM:
		proj = "frustum"
	return {
		"node": play.short_path(cam),
		"position": play.plain(cam.global_position),
		"rotation_deg": play.plain(cam.global_rotation_degrees),
		"forward": play.plain(-cam.global_transform.basis.z),
		"fov": snappedf(cam.fov, 0.01),
		"projection": proj,
		"near": snappedf(cam.near, 0.001),
		"far": snappedf(cam.far, 0.01),
	}


func _camera_controller_name(cam: Node) -> String:
	var cur: Node = cam
	while cur != null and cur != play.root:
		if cur.get_script() != null or ClassDB.class_get_api_type(cur.get_class()) == ClassDB.API_EXTENSION:
			return "%s (%s)" % [play.short_path(cur), play.kind_of(cur)]
		cur = cur.get_parent()
	return "%s (%s)" % [play.short_path(cam), play.kind_of(cam)]


func _verify_camera_staged(cam: Camera3D, ok_msg: String) -> void:
	var wanted_pos := cam.global_position
	var wanted_basis := cam.global_transform.basis.orthonormalized()
	await play.frames(1)
	if not is_instance_valid(cam) or not cam.is_inside_tree():
		_set_world_error("camera_overridden", "camera_overridden: camera was freed or removed on the next frame")
		return
	var active := play.root.get_camera_3d()
	if active != cam:
		var ctrl := _camera_controller_name(active if active else cam)
		_set_world_error(
			"camera_overridden",
			"camera_overridden: active camera switched to %s on the next frame (controlled by %s)" % [play.short_path(active) if active else "none", ctrl],
			{"camera": play.short_path(cam), "active_camera": play.short_path(active) if active else "", "controller": ctrl},
		)
		return
	var actual_pos := cam.global_position
	var actual_basis := cam.global_transform.basis.orthonormalized()
	var pos_drift := actual_pos.distance_to(wanted_pos)
	var dir_dot := wanted_basis.z.dot(actual_basis.z)
	var right_dot := wanted_basis.x.dot(actual_basis.x)
	if pos_drift > 0.02 or dir_dot < 0.999 or right_dot < 0.999:
		var ctrl := _camera_controller_name(cam)
		_set_world_error(
			"camera_overridden",
			"camera_overridden: %s moved/rotated the camera back on the next frame (requested pos=%s, got pos=%s). Move the game's camera controller instead" % [ctrl, _fmt_vec3(wanted_pos), _fmt_vec3(actual_pos)],
			{
				"camera": play.short_path(cam),
				"controller": ctrl,
				"requested_position": play.plain(wanted_pos),
				"actual_position": play.plain(actual_pos),
				"position_drift": snappedf(pos_drift, 0.001),
			},
		)
		return
	var info := _camera_info(cam)
	play.reply.value = info
	play.reply.text = "%s (at %s, rot %s deg)" % [ok_msg, _fmt_vec3(actual_pos), _fmt_vec3(cam.global_rotation_degrees)]


# ---------------------------------------------------------------------------
# 2D camera staging (`camera2d inspect` / `camera2d set X,Y [zoom Z]`)
# ---------------------------------------------------------------------------

func _fmt_vec2(v: Vector2) -> String:
	return "%s,%s" % [str(snappedf(v.x, 0.01)), str(snappedf(v.y, 0.01))]


func _parse_vec2(text: String) -> Variant:
	var cleaned := text.strip_edges()
	if cleaned.begins_with("(") and cleaned.ends_with(")"):
		cleaned = cleaned.substr(1, cleaned.length() - 2)
	var parts := cleaned.split(",")
	if parts.size() != 2:
		return null
	var p0 := parts[0].strip_edges()
	var p1 := parts[1].strip_edges()
	if not (p0.is_valid_float() and p1.is_valid_float()):
		return null
	var v := Vector2(float(p0), float(p1))
	if is_nan(v.x) or is_inf(v.x) or is_nan(v.y) or is_inf(v.y):
		return null
	return v


func _camera2d_info(cam: Camera2D) -> Dictionary:
	return {
		"node": play.short_path(cam),
		"position": play.plain(cam.global_position),
		"zoom": play.plain(cam.zoom),
		"rotation_deg": snappedf(cam.global_rotation_degrees, 0.01),
		"offset": play.plain(cam.offset),
		"enabled": cam.enabled,
	}


func camera2d(rest: String) -> void:
	var cam: Camera2D = play.root.get_camera_2d()
	if cam == null:
		_set_world_error("no_camera2d", "no active Camera2D in the scene")
		return
	var trimmed := rest.strip_edges()
	if trimmed.is_empty() or trimmed == "inspect" or trimmed == "info" or trimmed == "get":
		var info := _camera2d_info(cam)
		play.reply.value = info
		play.reply.text = "camera2d %s at (%s) zoom (%s) rot %.1f deg" % [
			info.node,
			_fmt_vec2(cam.global_position),
			_fmt_vec2(cam.zoom),
			cam.global_rotation_degrees,
		]
		return
	if trimmed.begins_with("set "):
		var args := trimmed.substr("set ".length()).strip_edges()
		var pos_str := args
		var zoom_str := ""
		var z_idx := args.find(" zoom ")
		if z_idx >= 0:
			pos_str = args.left(z_idx).strip_edges()
			zoom_str = args.substr(z_idx + " zoom ".length()).strip_edges()
		var parsed_pos: Variant = _parse_vec2(pos_str)
		if not (parsed_pos is Vector2):
			play.reply.error = "write it as: camera2d set x,y [zoom z]"
			return
		var pos: Vector2 = parsed_pos
		var has_zoom := false
		var zoom_vec := cam.zoom
		if not zoom_str.is_empty():
			has_zoom = true
			if zoom_str.contains(","):
				var parsed_z: Variant = _parse_vec2(zoom_str)
				if not (parsed_z is Vector2) or parsed_z.x <= 0.0 or parsed_z.y <= 0.0:
					play.reply.error = "camera2d zoom must be positive (e.g. zoom 2 or zoom 2,2)"
					return
				zoom_vec = parsed_z
			else:
				if not zoom_str.is_valid_float():
					play.reply.error = "camera2d zoom must be a positive number (e.g. zoom 2)"
					return
				var zf := float(zoom_str)
				if is_nan(zf) or is_inf(zf) or zf <= 0.0:
					play.reply.error = "camera2d zoom must be a positive finite number"
					return
				zoom_vec = Vector2(zf, zf)
		cam.global_position = pos
		if has_zoom:
			cam.zoom = zoom_vec
		if cam.position_smoothing_enabled:
			cam.reset_smoothing()
		var msg := "moved camera2d %s to (%s)%s" % [
			play.short_path(cam),
			_fmt_vec2(pos),
			" zoom (%s)" % _fmt_vec2(zoom_vec) if has_zoom else "",
		]
		await _verify_camera2d_staged(cam, pos, zoom_vec, has_zoom, msg)
		return
	play.reply.error = "write it as: camera2d [inspect] or camera2d set x,y [zoom z]"


func _verify_camera2d_staged(cam: Camera2D, wanted_pos: Vector2, wanted_zoom: Vector2, check_zoom: bool, ok_msg: String) -> void:
	await play.frames(1)
	if not is_instance_valid(cam) or not cam.is_inside_tree():
		_set_world_error("camera2d_overridden", "camera2d_overridden: Camera2D was freed or removed on the next frame")
		return
	var active := play.root.get_camera_2d()
	if active != cam:
		var ctrl := _camera_controller_name(active if active else cam)
		_set_world_error(
			"camera2d_overridden",
			"camera2d_overridden: active Camera2D switched to %s on the next frame (controlled by %s)" % [play.short_path(active) if active else "none", ctrl],
			{"camera": play.short_path(cam), "active_camera": play.short_path(active) if active else "", "controller": ctrl},
		)
		return
	var pos_drift := cam.global_position.distance_to(wanted_pos)
	var zoom_drift := cam.zoom.distance_to(wanted_zoom) if check_zoom else 0.0
	if pos_drift > 0.5 or zoom_drift > 0.01:
		var ctrl := _camera_controller_name(cam)
		_set_world_error(
			"camera2d_overridden",
			"camera2d_overridden: %s moved/zoomed Camera2D back on the next frame (requested pos=%s, got pos=%s). Move the game's camera controller instead" % [ctrl, _fmt_vec2(wanted_pos), _fmt_vec2(cam.global_position)],
			{
				"camera": play.short_path(cam),
				"controller": ctrl,
				"requested_position": play.plain(wanted_pos),
				"actual_position": play.plain(cam.global_position),
				"position_drift": snappedf(pos_drift, 0.01),
			},
		)
		return
	var info := _camera2d_info(cam)
	play.reply.value = info
	play.reply.text = "%s (at %s, zoom %s)" % [ok_msg, _fmt_vec2(cam.global_position), _fmt_vec2(cam.zoom)]
