extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# Bidirectional Human-to-Agent Pinning for `gdblood play`.
#
# During a live interactive session:
#   - Press F9 (at mouse cursor) or Ctrl+Shift+Click anywhere to drop a pin and enter a note.
#   - Or run `gdblood play pin "NOTE" [--at x,y|TARGET]` from the CLI/scripts.
# Each pin draws a non-intrusive marker on `_GdBloodPlayOverlay` (layer=128, ignored by
# `look`/`changed`/`ui-audit`) and atomically writes `.gdblood/pins/<id>.json` (+ `<id>.png`
# when non-headless) with screen position, hit node, handle, rect, note, screenshot, and Blood state.

const OVERLAY_NAME := "_GdBloodPlayOverlay"
const PINS_CANVAS_NAME := "PinsCanvas"
const PIN_PROMPT_NAME := "PinPrompt"

var play: SceneTree              # play_server.gd
var pins_canvas: Control = null
var prompt_panel: Control = null
var prompt_edit: LineEdit = null
var pending_pos := Vector2.ZERO
var pending_node: Node = null
var active_markers: Array[Dictionary] = []
var pin_seq := 0


class PinsCanvas extends Control:
	var markers: Array[Dictionary] = []

	func _draw() -> void:
		if markers.is_empty():
			return
		var font: Font = ThemeDB.fallback_font
		var font_size: int = 12
		var ascent := font.get_ascent(font_size)
		var fill := Color(0.95, 0.28, 0.35, 0.94)
		var ring := Color(0.08, 0.10, 0.14, 0.94)
		var text_color := Color(1.0, 1.0, 1.0, 1.0)
		for idx in markers.size():
			var m: Dictionary = markers[idx]
			var pos := Vector2(float(m.get("x", 0.0)), float(m.get("y", 0.0)))
			var badge := str(idx + 1)
			draw_circle(pos, 13.0, ring)
			draw_circle(pos, 10.5, fill)
			var tw := font.get_string_size(badge, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x
			var baseline := Vector2(pos.x - tw * 0.5, pos.y + ascent * 0.42)
			draw_string(font, baseline, badge, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size, text_color)


func _pins_dir() -> String:
	return play.dvr._workspace_root().path_join(".gdblood/pins")


func has_active_ui() -> bool:
	return not active_markers.is_empty() or (prompt_panel != null and is_instance_valid(prompt_panel))


func _ensure_pins_canvas() -> void:
	play.dvr.ensure_overlay_layer()
	if pins_canvas != null and is_instance_valid(pins_canvas):
		return
	pins_canvas = PinsCanvas.new()
	pins_canvas.name = PINS_CANVAS_NAME
	pins_canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pins_canvas.set_anchors_preset(Control.PRESET_FULL_RECT)
	play.dvr.overlay_layer.add_child(pins_canvas)


func _clear_pin_ui() -> void:
	active_markers.clear()
	_close_prompt(false)
	if pins_canvas != null and is_instance_valid(pins_canvas):
		if pins_canvas.get_parent():
			pins_canvas.get_parent().remove_child(pins_canvas)
		pins_canvas.free()
	pins_canvas = null
	play.dvr.maybe_free_overlay_layer()


func _close_prompt(cleanup_overlay: bool = true) -> void:
	if prompt_panel != null and is_instance_valid(prompt_panel):
		if prompt_panel.get_parent():
			prompt_panel.get_parent().remove_child(prompt_panel)
		prompt_panel.free()
	prompt_panel = null
	prompt_edit = null
	pending_node = null
	if cleanup_overlay:
		play.dvr.maybe_free_overlay_layer()


# Interactive window input listener (F9 at mouse cursor, or Ctrl+Shift+LeftClick).
# Ignores headless runs and synthetic events injected by `play_input.gd` so game shortcuts
# and `play run` scripts (such as `key F9 quiet`) are never intercepted.
func on_window_input(event: InputEvent) -> void:
	if DisplayServer.get_name() == "headless":
		return
	if play.player != null and play.player.is_injecting:
		return
	if prompt_panel != null and is_instance_valid(prompt_panel):
		if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
			play.root.set_input_as_handled()
			_close_prompt(true)
			if DisplayServer.get_name() != "headless":
				play.draw()
		return

	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT and mb.ctrl_pressed and mb.shift_pressed:
			play.root.set_input_as_handled()
			_open_interactive_prompt(mb.position)
			return

	if event is InputEventKey:
		var key: InputEventKey = event
		if key.pressed and not key.echo and key.keycode == KEY_F9:
			play.root.set_input_as_handled()
			_open_interactive_prompt(play.root.get_mouse_position())


func _open_interactive_prompt(screen_pos: Vector2) -> void:
	pending_pos = screen_pos
	pending_node = _hit_test_control(screen_pos)
	play.dvr.ensure_overlay_layer()
	_close_prompt(false)

	var panel := PanelContainer.new()
	panel.name = PIN_PROMPT_NAME
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.09, 0.11, 0.16, 0.96)
	style.border_color = Color(0.95, 0.28, 0.35, 0.96)
	style.set_border_width_all(2)
	style.set_corner_radius_all(8)
	style.content_margin_left = 10
	style.content_margin_right = 10
	style.content_margin_top = 8
	style.content_margin_bottom = 8
	panel.add_theme_stylebox_override("panel", style)

	var box := VBoxContainer.new()
	box.custom_minimum_size = Vector2(300.0, 0.0)
	var title := Label.new()
	var target_label: String = str(play.short_path(pending_node)) if pending_node != null and is_instance_valid(pending_node) else "%.0f,%.0f" % [screen_pos.x, screen_pos.y]
	title.text = "Pin at %s (Enter to save, Esc to cancel)" % target_label
	var edit := LineEdit.new()
	edit.placeholder_text = "Describe what looks wrong..."
	edit.text_submitted.connect(_on_prompt_submitted)
	box.add_child(title)
	box.add_child(edit)
	panel.add_child(box)

	var vp_size := play.root.get_visible_rect().size
	var px := clampf(screen_pos.x + 12.0, 8.0, maxf(8.0, vp_size.x - 332.0))
	var py := clampf(screen_pos.y + 12.0, 8.0, maxf(8.0, vp_size.y - 96.0))
	panel.position = Vector2(px, py)

	play.dvr.overlay_layer.add_child(panel)
	prompt_panel = panel
	prompt_edit = edit
	edit.grab_focus()
	if DisplayServer.get_name() != "headless":
		play.draw()


func _on_prompt_submitted(text: String) -> void:
	var note := text.strip_edges()
	var pos := pending_pos
	var node: Node = pending_node if (pending_node != null and is_instance_valid(pending_node)) else null
	_close_prompt(false)
	await save_pin(note, pos, node)


func _in_overlay(node: Node) -> bool:
	var cur: Node = node
	while cur != null:
		if cur.name == OVERLAY_NAME:
			return true
		cur = cur.get_parent()
	return false


static func _is_fullscreen_passthrough_control(ctrl: Control, rect: Rect2, vp_rect: Rect2, text: String) -> bool:
	if ctrl.mouse_filter != Control.MOUSE_FILTER_IGNORE:
		return false
	if not text.strip_edges().is_empty():
		return false
	var vp_area := vp_rect.size.x * vp_rect.size.y
	if vp_area <= 0.0:
		return false
	var clipped := rect.intersection(vp_rect)
	return (clipped.size.x * clipped.size.y) >= vp_area * 0.5


# Hit-tests visible Controls outside `_GdBloodPlayOverlay` at `screen_pos`.
# Prefers deepest/frontmost leaf controls over full-screen layout containers,
# skipping full-screen MOUSE_FILTER_IGNORE non-text overlays (e.g. post-FX ColorRects).
func _hit_test_control(screen_pos: Vector2) -> Node:
	var vp_rect := play.root.get_visible_rect()
	var best: Control = null
	var best_area := INF
	var best_depth := -1
	var stack: Array = [[play.root, 0]]
	while not stack.is_empty():
		var pair: Array = stack.pop_back()
		var node: Node = pair[0]
		var depth: int = pair[1]
		if node.name == OVERLAY_NAME:
			continue
		if node is Control and node.is_visible_in_tree():
			var ctrl: Control = node
			var rect: Rect2 = ctrl.get_global_transform_with_canvas() * Rect2(Vector2.ZERO, ctrl.size)
			if rect.size.x > 0.0 and rect.size.y > 0.0 and rect.has_point(screen_pos):
				if not _is_fullscreen_passthrough_control(ctrl, rect, vp_rect, play.player.names.words(ctrl)):
					var area := rect.size.x * rect.size.y
					if depth > best_depth or (depth == best_depth and area <= best_area):
						best = ctrl
						best_depth = depth
						best_area = area
		var children := node.get_children()
		for i in range(children.size() - 1, -1, -1):
			stack.append([children[i], depth + 1])
	return best


func _handle_for_node(node: Node) -> String:
	if node == null or not is_instance_valid(node):
		return ""
	if play.has_method("handle_of"):
		var h: Variant = play.call("handle_of", node)
		if h is String:
			return h
	if play.handles != null and play.handles.has_method("handle_of"):
		var h2: Variant = play.handles.call("handle_of", node)
		if h2 is String:
			return h2
	return ""


func _capture_camera_state() -> Variant:
	var cam3d := play.root.get_camera_3d()
	if cam3d != null and is_instance_valid(cam3d):
		var pos3 := cam3d.global_position
		var rot3 := cam3d.global_rotation_degrees
		return {
			"kind": "3d",
			"position": [snappedf(pos3.x, 0.001), snappedf(pos3.y, 0.001), snappedf(pos3.z, 0.001)],
			"rotation_deg": [snappedf(rot3.x, 0.01), snappedf(rot3.y, 0.01), snappedf(rot3.z, 0.01)],
			"fov": snappedf(cam3d.fov, 0.01),
		}
	var cam2d := play.root.get_camera_2d()
	if cam2d != null and is_instance_valid(cam2d):
		var pos2 := cam2d.global_position
		var zoom2 := cam2d.zoom
		return {
			"kind": "2d",
			"position": [snappedf(pos2.x, 0.01), snappedf(pos2.y, 0.01)],
			"zoom": [snappedf(zoom2.x, 0.001), snappedf(zoom2.y, 0.001)],
		}
	return null


func save_pin(note: String, screen_pos: Vector2, node: Node) -> Dictionary:
	var pins_dir := _pins_dir()
	var mk_err := DirAccess.make_dir_recursive_absolute(pins_dir)
	if mk_err != OK:
		return {"error": "cannot create pins directory %s: %s" % [pins_dir, error_string(mk_err)]}

	pin_seq += 1
	var ts_ms := int(Time.get_unix_time_from_system() * 1000.0)
	var pin_id := "pin_%d_%03d" % [ts_ms, pin_seq]

	var node_path := ""
	var node_type := ""
	var node_text := ""
	var node_visible: Variant = null
	var handle := ""
	var rect_arr: Variant = null
	if node != null and is_instance_valid(node) and not _in_overlay(node):
		node_path = play.short_path(node)
		node_type = node.get_class()
		node_text = play.player.names.words(node)
		if node is CanvasItem or node is Node3D:
			node_visible = node.is_visible_in_tree()
		handle = _handle_for_node(node)
		var rect_info: Dictionary = play.dvr.node_screen_rect(node)
		if rect_info.get("ok", false):
			var r: Rect2 = rect_info.rect
			rect_arr = [snappedf(r.position.x, 0.1), snappedf(r.position.y, 0.1), snappedf(r.size.x, 0.1), snappedf(r.size.y, 0.1)]

	var shot_rel := ""
	if DisplayServer.get_name() != "headless":
		var shot_abs := pins_dir.path_join(pin_id + ".png")
		var cap_err: String = play.dvr.capture_clean_png(shot_abs)
		if cap_err.is_empty():
			shot_rel = ".gdblood/pins/" + pin_id + ".png"

	var save_rel := ""
	if play.proofs != null and play.proofs.has_save_state():
		var save_abs := pins_dir.path_join(pin_id + ".save")
		var save_res: Dictionary = await play.proofs.try_save_state(save_abs)
		if save_res.get("ok", false) and FileAccess.file_exists(save_abs):
			save_rel = ".gdblood/pins/" + pin_id + ".save"

	var seed_str := OS.get_environment("GDBLOOD_PLAY_SEED")
	var seed_val := int(seed_str) if seed_str.is_valid_int() else 1
	var vp_size := play.root.get_visible_rect().size
	var state_snap: Dictionary = play.dvr.capture_snapshot().get("nodes", {})
	var record := {
		"schema_version": 1,
		"id": pin_id,
		"source": "gdblood_play",
		"timestamp_ms": ts_ms,
		"scene": play.dvr._current_scene_path(),
		"seed": seed_val,
		"frame": play.frame,
		"viewport_size": [snappedf(vp_size.x, 0.1), snappedf(vp_size.y, 0.1)],
		"camera": _capture_camera_state(),
		"commands": play.command_history.duplicate(),
		"screen_pos": {"x": snappedf(screen_pos.x, 0.1), "y": snappedf(screen_pos.y, 0.1)},
		"node_path": node_path,
		"node_type": node_type,
		"node_text": node_text,
		"handle": handle,
		"rect": rect_arr,
		"note": note,
		"shot_path": shot_rel,
		"state_snapshot": state_snap,
	}
	if node_visible != null:
		record["node_visible"] = bool(node_visible)
	if not save_rel.is_empty():
		record["save_path"] = save_rel
	if not node_path.is_empty():
		if not play.last_input_state_before.is_empty() and state_snap.has(node_path) and state_snap[node_path] is Dictionary:
			var cur_fields: Dictionary = state_snap[node_path]
			var changed_fields: Array[String] = []
			if play.last_input_state_before.has(node_path) and play.last_input_state_before[node_path] is Dictionary:
				var prev_fields: Dictionary = play.last_input_state_before[node_path]
				for fname in cur_fields.keys():
					var k := str(fname)
					if not prev_fields.has(k) or JSON.stringify(cur_fields[fname]) != JSON.stringify(prev_fields[k]):
						changed_fields.append(k)
			else:
				for fname in cur_fields.keys():
					changed_fields.append(str(fname))
			changed_fields.sort()
			record["changed_fields"] = changed_fields
		if not play.last_input_ui_before.is_empty():
			if play.last_input_ui_before.has(node_path):
				var prev_ui: Dictionary = play.last_input_ui_before[node_path]
				record["node_text_changed"] = node_text != str(prev_ui.get("text", ""))
				if node_visible != null:
					record["node_visible_changed"] = bool(node_visible) != bool(prev_ui.get("visible", false))
			else:
				record["node_text_changed"] = true
				if node_visible != null:
					record["node_visible_changed"] = true

	var json_path := pins_dir.path_join(pin_id + ".json")
	var write_err: String = play.dvr._write_atomic(json_path, JSON.stringify(record, "  ") + "\n")
	if not write_err.is_empty():
		return {"error": write_err}

	_ensure_pins_canvas()
	active_markers.append({"id": pin_id, "x": screen_pos.x, "y": screen_pos.y, "note": note})
	pins_canvas.markers = active_markers.duplicate(true)
	pins_canvas.queue_redraw()
	if DisplayServer.get_name() != "headless":
		play.draw()
	return record


# CLI command: `pin "NOTE" [--at x,y|TARGET]`
func cmd_pin(rest: String) -> void:
	var tokens: Array[String] = play.dvr._split_tokens(rest)
	var has_at := false
	var at_token := ""
	var note_parts: Array[String] = []
	var i := 0
	var accept_flags := true
	while i < tokens.size():
		var tok := tokens[i]
		if accept_flags and tok == "--":
			accept_flags = false
			i += 1
		elif accept_flags and tok == "--at":
			if i + 1 >= tokens.size():
				play.reply.error = "`pin --at` needs `x,y` or a node target"
				return
			at_token = tokens[i + 1]
			has_at = true
			i += 2
		elif accept_flags and tok.begins_with("--"):
			play.reply.error = "`pin` has no option `%s`. Use `pin \"NOTE\" [--at x,y|TARGET]`" % tok
			return
		else:
			note_parts.append(tok)
			i += 1

	var note := " ".join(note_parts).strip_edges()
	if note.is_empty():
		play.reply.error = "write it as: pin \"NOTE\" [--at x,y|TARGET]"
		return

	var pos := play.root.get_mouse_position()
	var target_node: Node = null
	if has_at:
		var resolved: Dictionary = play.dvr.resolve_target_point(at_token, "pin")
		if not resolved.get("ok", false):
			play.reply.error = str(resolved.get("error", "cannot resolve pin target"))
			return
		pos = resolved.pos
		target_node = resolved.get("node", null)
		if target_node == null:
			target_node = _hit_test_control(pos)
	else:
		target_node = _hit_test_control(pos)

	var saved := await save_pin(note, pos, target_node)
	if saved.has("error"):
		play.reply.error = str(saved.error)
		return
	play.reply.value = saved
	var where := str(saved.node_path) if not str(saved.node_path).is_empty() else "%.0f,%.0f" % [pos.x, pos.y]
	play.reply.text = "pinned %s at %s: %s" % [saved.id, where, note]


# In-session command: `pins [--clear]`
func cmd_pins(rest: String) -> void:
	var tokens: Array[String] = play.dvr._split_tokens(rest)
	var clear := false
	for tok in tokens:
		if tok == "--clear":
			clear = true
		else:
			play.reply.error = "`pins` has no option `%s`. Use `pins [--clear]`" % tok
			return

	var pins_dir := _pins_dir()
	if clear:
		var removed := 0
		if DirAccess.dir_exists_absolute(pins_dir):
			var d := DirAccess.open(pins_dir)
			if d != null:
				d.list_dir_begin()
				var fname := d.get_next()
				while not fname.is_empty():
					if not d.current_is_dir() and fname.begins_with("pin_") and (fname.ends_with(".json") or fname.ends_with(".annotated.png") or fname.ends_with(".png") or fname.ends_with(".save") or fname.ends_with(".json.new") or fname.ends_with(".json.tmp")):
						if DirAccess.remove_absolute(pins_dir.path_join(fname)) == OK and fname.ends_with(".json"):
							removed += 1
					fname = d.get_next()
				d.list_dir_end()
		_clear_pin_ui()
		if DisplayServer.get_name() != "headless":
			play.draw()
		play.reply.value = {"cleared": true, "removed": removed}
		play.reply.text = "cleared %d %s" % [removed, "pin" if removed == 1 else "pins"]
		return

	var items: Array[Dictionary] = []
	if DirAccess.dir_exists_absolute(pins_dir):
		var names := PackedStringArray()
		var d := DirAccess.open(pins_dir)
		if d != null:
			d.list_dir_begin()
			var fname := d.get_next()
			while not fname.is_empty():
				if not d.current_is_dir() and fname.begins_with("pin_") and fname.ends_with(".json"):
					names.append(fname)
				fname = d.get_next()
			d.list_dir_end()
		names.sort()
		for fname in names:
			var f := FileAccess.open(pins_dir.path_join(fname), FileAccess.READ)
			if f == null:
				continue
			var parsed: Variant = JSON.parse_string(f.get_as_text())
			f.close()
			if parsed is Dictionary:
				items.append(parsed)

	play.reply.value = {"count": items.size(), "pins": items}
	if items.is_empty():
		play.reply.text = "no saved pins"
		return
	var lines := PackedStringArray()
	for p in items:
		var sp: Dictionary = p.get("screen_pos", {})
		var where := str(p.get("node_path", ""))
		if where.is_empty():
			where = "%.0f,%.0f" % [float(sp.get("x", 0.0)), float(sp.get("y", 0.0))]
		lines.append("[%s] %s (%s): %s" % [str(p.get("id", "")), where, str(p.get("node_type", "")), str(p.get("note", ""))])
	play.reply.text = "\n".join(lines)
