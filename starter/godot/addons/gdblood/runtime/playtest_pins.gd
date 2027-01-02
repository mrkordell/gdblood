# Written by gdblood. It keeps this file up to date, so changes to it are lost.
extends CanvasLayer
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# Native Human-to-Agent Playtest Pins overlay (`pin.json` v1).
#
# Auto-attached by gdblood's C runtime (`GDExtensionMainLoopCallbacks.startup_func`) in
# interactive debug and `playtest` builds when not running inside the editor, headless,
# or `gdblood play`. Press F9, Cmd+Shift+P (macOS), or Ctrl+Shift+P (Windows/Linux) to
# freeze the game, capture a clean screenshot, optionally sketch markup, add a note, and
# atomically write a `pin.json` v1 bundle.

const DEFAULT_HOTKEYS := "F9,Meta+Shift+P,Ctrl+Shift+P"
const DEFAULT_STROKE_COLOR := "#f24759"
const MAX_STROKES := 128
const MAX_TOTAL_POINTS := 2000
const PEN_MIN_SPACING_PX := 3.0
const SNAPSHOT_BUDGET_US := 25000
const SNAPSHOT_MAX_NODES := 256
const MAX_TRACES := 128
const COMPACT_INLINE_ARRAY := 8
const COMPACT_INLINE_DICT := 6
const COMPACT_INLINE_STRING := 120
const PLAY_OVERLAY_NAME := "_GdBloodPlayOverlay"

var _hotkeys: Array[Dictionary] = []
var _is_capturing := false
var _is_open := false
var _is_submitting := false
var _was_paused := false
var _prev_mouse_mode := Input.MOUSE_MODE_VISIBLE
var _captured_screen_pos := Vector2.ZERO
var _captured_vp_size := Vector2.ZERO
var _captured_frame := 0
var _clean_image: Image = null
var _hit_node: Node = null
var _hit_node_path := ""
var _hit_node_type := ""
var _hit_node_text := ""
var _hit_node_visible: Variant = null
var _hit_rect: Variant = null
var _hit_world: Variant = null
var _pin_seq := 0

var _active_tool := "pen"
var _strokes: Array[Dictionary] = []
var _total_points := 0
var _drawing := false
var _active_stroke: Dictionary = {}

var _backdrop: Control = null
var _sketch_canvas: Control = null
var _toolbar: PanelContainer = null
var _tool_buttons: Dictionary = {}
var _target_label: Label = null
var _note_edit: LineEdit = null
var _toast_panel: PanelContainer = null
var _toast_label: Label = null
var _toast_gen := 0


class _SketchCanvas extends Control:
	var owner_layer: CanvasLayer = null

	func _draw() -> void:
		if owner_layer == null:
			return
		var strokes: Array = owner_layer._strokes
		for s in strokes:
			_draw_stroke(s)
		if owner_layer._drawing and not owner_layer._active_stroke.is_empty():
			_draw_stroke(owner_layer._active_stroke)
		# Subtle crosshair at captured cursor position.
		var p: Vector2 = owner_layer._captured_screen_pos
		var dark := Color(0.06, 0.08, 0.12, 0.90)
		var ring := Color(0.95, 0.28, 0.35, 0.95)
		draw_circle(p, 7.0, dark)
		draw_circle(p, 4.5, ring)

	func _draw_stroke(s: Dictionary) -> void:
		var pts: Array = s.get("points", [])
		if pts.is_empty():
			return
		var col := Color.html(str(s.get("color", "#f24759")))
		var outline := Color(0.06, 0.08, 0.12, 0.85)
		var tool := str(s.get("tool", "pen"))
		if tool == "pen":
			if pts.size() == 1:
				var p0 := Vector2(float(pts[0][0]), float(pts[0][1]))
				draw_circle(p0, 4.0, outline)
				draw_circle(p0, 3.0, col)
				return
			var poly := PackedVector2Array()
			for pt in pts:
				poly.append(Vector2(float(pt[0]), float(pt[1])))
			draw_polyline(poly, outline, 5.0, true)
			draw_polyline(poly, col, 3.0, true)
		elif tool == "box" and pts.size() >= 2:
			var a := Vector2(float(pts[0][0]), float(pts[0][1]))
			var b := Vector2(float(pts[1][0]), float(pts[1][1]))
			var rect := Rect2(Vector2(minf(a.x, b.x), minf(a.y, b.y)), Vector2(absf(b.x - a.x), absf(b.y - a.y)))
			draw_rect(rect, outline, false, 5.0)
			draw_rect(rect, col, false, 3.0)
		elif tool == "arrow" and pts.size() >= 2:
			var a := Vector2(float(pts[0][0]), float(pts[0][1]))
			var b := Vector2(float(pts[1][0]), float(pts[1][1]))
			var diff := b - a
			var dist := diff.length()
			draw_line(a, b, outline, 5.0, true)
			draw_line(a, b, col, 3.0, true)
			if dist > 4.0:
				var dir := diff / dist
				var head_len := clampf(dist * 0.25, 12.0, 28.0)
				var wing_l := b - dir.rotated(0.52) * head_len
				var wing_r := b - dir.rotated(-0.52) * head_len
				draw_line(b, wing_l, outline, 5.0, true)
				draw_line(b, wing_r, outline, 5.0, true)
				draw_line(b, wing_l, col, 3.0, true)
				draw_line(b, wing_r, col, 3.0, true)


func _ready() -> void:
	layer = 128
	process_mode = Node.PROCESS_MODE_ALWAYS
	var raw_hotkeys := OS.get_environment("GDBLOOD_PIN_HOTKEY").strip_edges()
	_hotkeys = parse_hotkeys(raw_hotkeys if not raw_hotkeys.is_empty() else DEFAULT_HOTKEYS)
	_build_ui()


static func parse_hotkeys(spec: String) -> Array[Dictionary]:
	var parsed: Array[Dictionary] = []
	for raw_chord in spec.split(",", false):
		var chord_str := raw_chord.strip_edges()
		if chord_str.is_empty():
			continue
		var meta := false
		var ctrl := false
		var alt := false
		var shift := false
		var key_token := ""
		for part in chord_str.split("+", false):
			var tok := part.strip_edges()
			var low := tok.to_lower()
			if low == "meta" or low == "cmd" or low == "command" or low == "super":
				meta = true
			elif low == "ctrl" or low == "control":
				ctrl = true
			elif low == "alt" or low == "option":
				alt = true
			elif low == "shift":
				shift = true
			else:
				key_token = tok
		if key_token.is_empty():
			continue
		var code := OS.find_keycode_from_string(key_token)
		if code == KEY_NONE:
			continue
		parsed.append({
			"keycode": code,
			"meta": meta,
			"ctrl": ctrl,
			"alt": alt,
			"shift": shift,
		})
	return parsed


func _matches_hotkey(ev: InputEventKey) -> bool:
	if not ev.pressed or ev.echo:
		return false
	for chord in _hotkeys:
		var code: int = int(chord["keycode"])
		if ev.keycode != code and ev.physical_keycode != code:
			continue
		if ev.meta_pressed == bool(chord["meta"]) and ev.ctrl_pressed == bool(chord["ctrl"]) and ev.alt_pressed == bool(chord["alt"]) and ev.shift_pressed == bool(chord["shift"]):
			return true
	return false


func resolve_output_dir() -> String:
	var outbox := OS.get_environment("GDBLOOD_PIN_OUTBOX").strip_edges()
	if not outbox.is_empty():
		return outbox
	if not OS.has_feature("standalone"):
		var cur := ProjectSettings.globalize_path("res://").simplify_path().trim_suffix("/")
		for _i in range(6):
			if cur.is_empty():
				break
			if FileAccess.file_exists(cur.path_join("workspace.blood")):
				return cur.path_join(".gdblood/pins")
			var parent := cur.get_base_dir()
			if parent == cur or parent.is_empty():
				break
			cur = parent
	return ProjectSettings.globalize_path("user://gdblood_pins")


func is_overlay_open() -> bool:
	return _is_open


func _build_ui() -> void:
	_backdrop = Control.new()
	_backdrop.name = "Backdrop"
	_backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_backdrop.visible = false
	add_child(_backdrop)

	_sketch_canvas = _SketchCanvas.new()
	_sketch_canvas.name = "SketchCanvas"
	_sketch_canvas.owner_layer = self
	_sketch_canvas.set_anchors_preset(Control.PRESET_FULL_RECT)
	_sketch_canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_backdrop.add_child(_sketch_canvas)

	_toolbar = PanelContainer.new()
	_toolbar.name = "Toolbar"
	_toolbar.mouse_filter = Control.MOUSE_FILTER_STOP
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.10, 0.15, 0.94)
	style.border_color = Color(0.95, 0.28, 0.35, 0.95)
	style.set_border_width_all(2)
	style.set_corner_radius_all(8)
	style.content_margin_left = 10
	style.content_margin_right = 10
	style.content_margin_top = 8
	style.content_margin_bottom = 8
	_toolbar.add_theme_stylebox_override("panel", style)
	_toolbar.anchor_left = 0.0
	_toolbar.anchor_right = 1.0
	_toolbar.anchor_top = 1.0
	_toolbar.anchor_bottom = 1.0
	_toolbar.offset_left = 12.0
	_toolbar.offset_right = -12.0
	_toolbar.offset_top = -92.0
	_toolbar.offset_bottom = -12.0
	_backdrop.add_child(_toolbar)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 6)
	_toolbar.add_child(vbox)

	var top_row := HBoxContainer.new()
	top_row.add_theme_constant_override("separation", 6)
	vbox.add_child(top_row)

	for pair in [["pen", "Pen"], ["arrow", "Arrow"], ["box", "Box"]]:
		var btn := Button.new()
		btn.text = pair[1]
		btn.toggle_mode = true
		btn.button_pressed = (pair[0] == _active_tool)
		btn.focus_mode = Control.FOCUS_NONE
		btn.pressed.connect(_select_tool.bind(pair[0]))
		top_row.add_child(btn)
		_tool_buttons[pair[0]] = btn

	var undo_btn := Button.new()
	undo_btn.text = "Undo"
	undo_btn.focus_mode = Control.FOCUS_NONE
	undo_btn.pressed.connect(undo_stroke)
	top_row.add_child(undo_btn)

	var clear_btn := Button.new()
	clear_btn.text = "Clear"
	clear_btn.focus_mode = Control.FOCUS_NONE
	clear_btn.pressed.connect(clear_strokes)
	top_row.add_child(clear_btn)

	_target_label = Label.new()
	_target_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_target_label.clip_text = true
	top_row.add_child(_target_label)

	var bottom_row := HBoxContainer.new()
	bottom_row.add_theme_constant_override("separation", 6)
	vbox.add_child(bottom_row)

	_note_edit = LineEdit.new()
	_note_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_note_edit.placeholder_text = "Describe what looks wrong... (Enter to send, Esc to cancel)"
	_note_edit.text_submitted.connect(_on_note_submitted)
	bottom_row.add_child(_note_edit)

	var send_btn := Button.new()
	send_btn.text = "Send & Resume"
	send_btn.focus_mode = Control.FOCUS_NONE
	send_btn.pressed.connect(_on_send_pressed)
	bottom_row.add_child(send_btn)

	var cancel_btn := Button.new()
	cancel_btn.text = "Cancel"
	cancel_btn.focus_mode = Control.FOCUS_NONE
	cancel_btn.pressed.connect(cancel_overlay)
	bottom_row.add_child(cancel_btn)

	_toast_panel = PanelContainer.new()
	_toast_panel.name = "Toast"
	_toast_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_toast_panel.visible = false
	var tstyle := StyleBoxFlat.new()
	tstyle.bg_color = Color(0.08, 0.12, 0.16, 0.92)
	tstyle.border_color = Color(0.32, 0.82, 0.56, 0.95)
	tstyle.set_border_width_all(2)
	tstyle.set_corner_radius_all(6)
	tstyle.content_margin_left = 12
	tstyle.content_margin_right = 12
	tstyle.content_margin_top = 6
	tstyle.content_margin_bottom = 6
	_toast_panel.add_theme_stylebox_override("panel", tstyle)
	_toast_panel.position = Vector2(16.0, 16.0)
	_toast_label = Label.new()
	_toast_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_toast_panel.add_child(_toast_label)
	add_child(_toast_panel)


func _focus_note_edit() -> void:
	if not _is_open or _note_edit == null or not is_instance_valid(_note_edit):
		return
	_note_edit.grab_focus()
	_note_edit.caret_column = _note_edit.text.length()


func _select_tool(tool_name: String) -> void:
	_active_tool = tool_name
	for k in _tool_buttons.keys():
		var b: Button = _tool_buttons[k]
		b.set_pressed_no_signal(k == tool_name)
	_focus_note_edit()


func _on_note_submitted(_text: String) -> void:
	submit_pin()


func _on_send_pressed() -> void:
	submit_pin()


func _input(event: InputEvent) -> void:
	var vp := get_viewport()
	if vp == null:
		return
	if _is_capturing:
		if event is InputEventKey or event is InputEventMouse:
			vp.set_input_as_handled()
		return
	if not _is_open:
		if event is InputEventKey and _matches_hotkey(event):
			vp.set_input_as_handled()
			open_overlay()
		return

	# Modal is open: isolate game from all keyboard/mouse input.
	if event is InputEventKey:
		var kev: InputEventKey = event
		if kev.pressed and not kev.echo:
			if kev.keycode == KEY_ESCAPE:
				vp.set_input_as_handled()
				cancel_overlay()
				return
			var has_cmd := kev.meta_pressed or kev.ctrl_pressed
			if has_cmd and (kev.keycode == KEY_ENTER or kev.keycode == KEY_KP_ENTER):
				vp.set_input_as_handled()
				submit_pin()
				return
			if has_cmd and kev.keycode == KEY_Z:
				var can_undo_stroke := _note_edit == null or not _note_edit.has_focus() or (_note_edit.text.is_empty() and not _strokes.is_empty())
				if can_undo_stroke:
					vp.set_input_as_handled()
					undo_stroke()
					return
		if _note_edit == null or not _note_edit.has_focus():
			vp.set_input_as_handled()
		return

	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if _drawing and mb.button_index == MOUSE_BUTTON_LEFT and not mb.pressed:
			vp.set_input_as_handled()
			_finish_stroke(mb.position)
			return
		if _toolbar != null and _toolbar.get_global_rect().has_point(mb.position):
			return
		vp.set_input_as_handled()
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				_begin_stroke(mb.position)
			else:
				_finish_stroke(mb.position)
		elif not mb.pressed:
			_focus_note_edit()
		return

	if event is InputEventMouseMotion:
		var mm: InputEventMouseMotion = event
		if _drawing:
			vp.set_input_as_handled()
			_update_stroke(mm.position)
		elif _toolbar == null or not _toolbar.get_global_rect().has_point(mm.position):
			vp.set_input_as_handled()


func _unhandled_input(event: InputEvent) -> void:
	if (_is_open or _is_capturing) and (event is InputEventKey or event is InputEventMouse):
		var vp := get_viewport()
		if vp != null:
			vp.set_input_as_handled()


func _unhandled_key_input(event: InputEvent) -> void:
	if _is_open or _is_capturing:
		var vp := get_viewport()
		if vp != null:
			vp.set_input_as_handled()


func _begin_stroke(pos: Vector2) -> void:
	if _strokes.size() >= MAX_STROKES or _total_points >= MAX_TOTAL_POINTS:
		return
	if _note_edit != null and _note_edit.has_focus():
		_note_edit.release_focus()
	_drawing = true
	var p := [snappedf(pos.x, 0.1), snappedf(pos.y, 0.1)]
	if _active_tool == "pen":
		_active_stroke = {"tool": "pen", "color": DEFAULT_STROKE_COLOR, "points": [p]}
	else:
		_active_stroke = {"tool": _active_tool, "color": DEFAULT_STROKE_COLOR, "points": [p, p.duplicate()]}
	if _sketch_canvas != null:
		_sketch_canvas.queue_redraw()


func _update_stroke(pos: Vector2) -> void:
	if not _drawing or _active_stroke.is_empty():
		return
	var pts: Array = _active_stroke["points"]
	var tool := str(_active_stroke["tool"])
	if tool == "pen":
		if _total_points + pts.size() >= MAX_TOTAL_POINTS:
			return
		var last: Array = pts[pts.size() - 1]
		var dist := Vector2(float(last[0]), float(last[1])).distance_to(pos)
		if dist >= PEN_MIN_SPACING_PX:
			pts.append([snappedf(pos.x, 0.1), snappedf(pos.y, 0.1)])
	else:
		pts[1] = [snappedf(pos.x, 0.1), snappedf(pos.y, 0.1)]
	if _sketch_canvas != null:
		_sketch_canvas.queue_redraw()


func _finish_stroke(pos: Vector2) -> void:
	if not _drawing:
		_focus_note_edit()
		return
	_update_stroke(pos)
	_drawing = false
	var pts: Array = _active_stroke.get("points", [])
	if not pts.is_empty() and _strokes.size() < MAX_STROKES and _total_points + pts.size() <= MAX_TOTAL_POINTS:
		_strokes.append(_active_stroke.duplicate(true))
		_total_points += pts.size()
	_active_stroke = {}
	if _sketch_canvas != null:
		_sketch_canvas.queue_redraw()
	_focus_note_edit()


func add_stroke(tool: String, points: Array, color := DEFAULT_STROKE_COLOR) -> bool:
	if _strokes.size() >= MAX_STROKES or points.is_empty():
		return false
	var norm_tool := tool if (tool == "pen" or tool == "arrow" or tool == "box") else "pen"
	var clean_pts: Array = []
	for pt in points:
		if _total_points + clean_pts.size() >= MAX_TOTAL_POINTS:
			break
		if pt is Vector2:
			clean_pts.append([snappedf(pt.x, 0.1), snappedf(pt.y, 0.1)])
		elif pt is Array and pt.size() >= 2:
			clean_pts.append([snappedf(float(pt[0]), 0.1), snappedf(float(pt[1]), 0.1)])
	if clean_pts.is_empty():
		return false
	_strokes.append({"tool": norm_tool, "color": color, "points": clean_pts})
	_total_points += clean_pts.size()
	if _sketch_canvas != null:
		_sketch_canvas.queue_redraw()
	return true


func undo_stroke() -> void:
	if _strokes.is_empty():
		_focus_note_edit()
		return
	var popped: Dictionary = _strokes.pop_back()
	var pts: Array = popped.get("points", [])
	_total_points = maxi(0, _total_points - pts.size())
	if _sketch_canvas != null:
		_sketch_canvas.queue_redraw()
	_focus_note_edit()


func clear_strokes() -> void:
	_strokes.clear()
	_active_stroke = {}
	_drawing = false
	_total_points = 0
	if _sketch_canvas != null:
		_sketch_canvas.queue_redraw()
	_focus_note_edit()


func open_overlay(override_screen_pos := Vector2(-1.0, -1.0)) -> void:
	if _is_open or _is_capturing:
		return
	var tree := get_tree()
	var vp := get_viewport()
	if tree == null or vp == null:
		return
	_is_capturing = true
	var parent := get_parent()
	if parent != null:
		parent.move_child(self, parent.get_child_count() - 1)

	_was_paused = tree.paused
	_prev_mouse_mode = Input.mouse_mode
	_captured_vp_size = vp.get_visible_rect().size
	if override_screen_pos.x >= 0.0:
		_captured_screen_pos = override_screen_pos
	elif _prev_mouse_mode == Input.MOUSE_MODE_CAPTURED:
		_captured_screen_pos = _captured_vp_size * 0.5
	else:
		_captured_screen_pos = vp.get_mouse_position()
	_captured_frame = Engine.get_process_frames()

	tree.paused = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

	if _backdrop != null:
		_backdrop.visible = false
	if _toast_panel != null:
		_toast_panel.visible = false

	await RenderingServer.frame_post_draw

	var tex := vp.get_texture()
	_clean_image = tex.get_image() if tex != null else null
	_capture_target_info(tree, vp, _captured_screen_pos)

	clear_strokes()
	_select_tool("pen")
	if _target_label != null:
		var target_txt := _hit_node_path if not _hit_node_path.is_empty() else "%.0f,%.0f" % [_captured_screen_pos.x, _captured_screen_pos.y]
		if not _hit_node_type.is_empty():
			target_txt += " (%s)" % _hit_node_type
		_target_label.text = "Target: " + target_txt
	if _note_edit != null:
		_note_edit.text = ""
	if _backdrop != null:
		_backdrop.visible = true
	if _sketch_canvas != null:
		_sketch_canvas.queue_redraw()
	_is_capturing = false
	_is_open = true
	if _note_edit != null:
		_note_edit.grab_focus()


func cancel_overlay() -> void:
	if not _is_open and not _is_capturing:
		return
	_close_and_resume()


func _close_and_resume() -> void:
	_is_open = false
	_is_capturing = false
	_is_submitting = false
	_drawing = false
	_active_stroke = {}
	_clean_image = null
	_hit_node = null
	if _backdrop != null:
		_backdrop.visible = false
	Input.mouse_mode = _prev_mouse_mode
	var tree := get_tree()
	if tree != null:
		tree.paused = _was_paused


func submit_pin(override_note := "") -> Dictionary:
	if not _is_open or _is_submitting:
		return {"error": "pin overlay is not open or already submitting"}
	_is_submitting = true
	var tree := get_tree()
	var vp := get_viewport()
	if tree == null or vp == null:
		_close_and_resume()
		return {"error": "scene tree unavailable"}

	var note := override_note.strip_edges() if not override_note.is_empty() else (_note_edit.text.strip_edges() if _note_edit != null else "")
	var out_dir := resolve_output_dir()
	var mk_err := DirAccess.make_dir_recursive_absolute(out_dir)
	if mk_err != OK:
		_close_and_resume()
		return {"error": "cannot create pin directory %s: %s" % [out_dir, error_string(mk_err)]}

	_pin_seq += 1
	var ts_ms := int(Time.get_unix_time_from_system() * 1000.0)
	var pin_id := "pin_%d_%03d" % [ts_ms, _pin_seq]

	# 1. Save clean screenshot (bare filename).
	var shot_name := ""
	var annotated_name := ""
	if _clean_image != null and not _clean_image.is_empty():
		if _clean_image.get_format() != Image.FORMAT_RGBA8:
			_clean_image.convert(Image.FORMAT_RGBA8)
		var clean_abs := out_dir.path_join(pin_id + ".png")
		if _clean_image.save_png(clean_abs) == OK:
			shot_name = pin_id + ".png"
		if not _strokes.is_empty():
			var annotated := _clean_image.duplicate()
			if annotated.get_format() != Image.FORMAT_RGBA8:
				annotated.convert(Image.FORMAT_RGBA8)
			_rasterize_strokes(annotated, vp, _captured_vp_size, _strokes)
			var ann_abs := out_dir.path_join(pin_id + ".annotated.png")
			if annotated.save_png(ann_abs) == OK:
				annotated_name = pin_id + ".annotated.png"

	# 2. Optional _play_save_state(abs_path) hook.
	var save_name := ""
	var save_state_note := ""
	var build_kind := str(Engine.get_meta("gdblood_build", ""))
	var inspect_env := OS.get_environment("GDBLOOD_INSPECT") == "1"
	var save_nodes := _find_save_state_nodes(tree.root)
	if save_nodes.size() == 1:
		var save_abs := out_dir.path_join(pin_id + ".save")
		var save_ret: Variant = await save_nodes[0]._play_save_state(save_abs)
		if FileAccess.file_exists(save_abs):
			save_name = pin_id + ".save"
		else:
			var err_msg := ""
			if (save_ret is Array or save_ret is PackedStringArray) and save_ret.size() >= 2:
				err_msg = str(save_ret[1]).strip_edges()
			elif save_ret is Dictionary and save_ret.has("error"):
				err_msg = str(save_ret["error"]).strip_edges()
			save_state_note = "_play_save_state failed: %s" % err_msg if not err_msg.is_empty() else "_play_save_state did not write a save file"
	elif save_nodes.size() > 1:
		save_state_note = "multiple nodes define _play_save_state (%d found)" % save_nodes.size()
	elif build_kind == "release":
		save_state_note = "no @save_state (release build omits _play_save_state)"
	elif not inspect_env:
		save_state_note = "no @save_state (set GDBLOOD_INSPECT=1 in a debug build for Blood @save_state and internal state_snapshot)"

	# 3. Bounded state snapshot & optional traces.
	var state_snap := _capture_state_snapshot(tree.root)
	var traces := _capture_traces(tree.root)

	var seed_str := OS.get_environment("GDBLOOD_PLAY_SEED")
	var seed_val := int(seed_str) if seed_str.is_valid_int() else 1

	var record := {
		"schema_version": 1,
		"id": pin_id,
		"source": "playtest",
		"timestamp_ms": ts_ms,
		"scene": _current_scene_path(tree),
		"seed": seed_val,
		"frame": _captured_frame,
		"viewport_size": [snappedf(_captured_vp_size.x, 0.1), snappedf(_captured_vp_size.y, 0.1)],
		"camera": _capture_camera_state(vp),
		"commands": [],
		"screen_pos": {"x": snappedf(_captured_screen_pos.x, 0.1), "y": snappedf(_captured_screen_pos.y, 0.1)},
		"node_path": _hit_node_path,
		"node_type": _hit_node_type,
		"node_text": _hit_node_text,
		"handle": "",
		"rect": _hit_rect,
		"world_hit": _hit_world,
		"note": note,
		"shot_path": shot_name,
		"strokes": _strokes.duplicate(true),
		"renderer": _capture_renderer_info(),
		"build": _capture_build_info(),
		"state_snapshot": state_snap,
		"traces": traces,
		"log_tail": "",
	}
	if _hit_node_visible != null:
		record["node_visible"] = bool(_hit_node_visible)
	if not annotated_name.is_empty():
		record["annotated_shot_path"] = annotated_name
	if not save_name.is_empty():
		record["save_path"] = save_name
	if not save_state_note.is_empty():
		record["save_state_note"] = save_state_note

	# 4. Atomic write: <pin_id>.json.tmp -> flush/close -> rename -> <pin_id>.json.
	var tmp_path := out_dir.path_join(pin_id + ".json.tmp")
	var final_path := out_dir.path_join(pin_id + ".json")
	var f := FileAccess.open(tmp_path, FileAccess.WRITE)
	if f == null:
		_close_and_resume()
		return {"error": "cannot write %s: %s" % [tmp_path, error_string(FileAccess.get_open_error())]}
	f.store_string(JSON.stringify(record, "  ") + "\n")
	f.flush()
	f.close()
	var ren_err := DirAccess.rename_absolute(tmp_path, final_path)
	if ren_err != OK:
		DirAccess.remove_absolute(tmp_path)
		_close_and_resume()
		return {"error": "cannot commit %s: %s" % [final_path, error_string(ren_err)]}

	_close_and_resume()
	var toast_msg := "Pin saved (%s)" % pin_id
	if not save_name.is_empty():
		toast_msg = "Pin saved (%s + .save)" % pin_id
	elif build_kind == "release" and not save_state_note.is_empty():
		toast_msg = "Pin saved (%s; release build: no @save_state)" % pin_id
	elif not inspect_env and not save_state_note.is_empty():
		toast_msg = "Pin saved (%s; set GDBLOOD_INSPECT=1 for @save_state/state)" % pin_id
	elif not save_state_note.is_empty():
		toast_msg = "Pin saved (%s; %s)" % [pin_id, save_state_note]
	_show_toast(toast_msg)
	return record


func _show_toast(message: String) -> void:
	if _toast_panel == null or _toast_label == null:
		return
	_toast_gen += 1
	var my_gen := _toast_gen
	_toast_label.text = message
	_toast_panel.visible = true
	var tree := get_tree()
	if tree == null:
		return
	await tree.create_timer(2.5, true, false, true).timeout
	if is_instance_valid(self) and _toast_gen == my_gen and _toast_panel != null:
		_toast_panel.visible = false


# ---------------------------------------------------------------------------
# Target hit-testing, 3D raycast, camera, renderer, build, state & traces
# ---------------------------------------------------------------------------

func _is_ignored_node(node: Node) -> bool:
	return node == self or node.name == PLAY_OVERLAY_NAME or node.name == "_GdBloodPlaytestPins"


func _short_path(root: Node, node: Node) -> String:
	if node == null or not is_instance_valid(node) or root == null:
		return ""
	if node == root:
		return "/"
	var rel := str(root.get_path_to(node))
	return rel.trim_prefix("./")


func _control_text(node: Node) -> String:
	if node is LineEdit:
		var le: LineEdit = node
		return "*".repeat(le.text.length()) if le.secret else le.text
	if node is BaseButton and "text" in node:
		return str(node.get("text"))
	if node is Label:
		return node.text
	if node is RichTextLabel:
		return node.get_parsed_text()
	if node is TextEdit:
		return node.text
	return ""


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


func _hit_test_control(root: Node, vp: Viewport, screen_pos: Vector2) -> Control:
	var vp_rect := vp.get_visible_rect()
	var best: Control = null
	var best_area := INF
	var best_depth := -1
	var stack: Array = [[root, 0]]
	while not stack.is_empty():
		var pair: Array = stack.pop_back()
		var node: Node = pair[0]
		var depth: int = pair[1]
		if _is_ignored_node(node):
			continue
		if node is Control and node.is_visible_in_tree():
			var ctrl: Control = node
			var rect: Rect2 = ctrl.get_global_transform_with_canvas() * Rect2(Vector2.ZERO, ctrl.size)
			if rect.size.x > 0.0 and rect.size.y > 0.0 and rect.has_point(screen_pos):
				if not _is_fullscreen_passthrough_control(ctrl, rect, vp_rect, _control_text(ctrl)):
					var area := rect.size.x * rect.size.y
					if depth > best_depth or (depth == best_depth and area <= best_area):
						best = ctrl
						best_depth = depth
						best_area = area
		var children := node.get_children()
		for i in range(children.size() - 1, -1, -1):
			stack.append([children[i], depth + 1])
	return best


func _capture_world_hit(root: Node, vp: Viewport, screen_pos: Vector2) -> Dictionary:
	var cam := vp.get_camera_3d()
	if cam == null or not is_instance_valid(cam):
		return {}
	var world := cam.get_world_3d()
	if world == null:
		return {}
	var space := world.direct_space_state
	if space == null:
		return {}
	var origin := cam.project_ray_origin(screen_pos)
	var dir := cam.project_ray_normal(screen_pos)
	var query := PhysicsRayQueryParameters3D.create(origin, origin + dir * 1000.0)
	query.collide_with_areas = true
	query.collide_with_bodies = true
	var res := space.intersect_ray(query)
	if res.is_empty():
		return {}
	var collider: Variant = res.get("collider", null)
	var col_node: Node = collider if collider is Node else null
	var pos3: Vector3 = res.get("position", Vector3.ZERO)
	var norm3: Vector3 = res.get("normal", Vector3.ZERO)
	return {
		"collider": col_node,
		"data": {
			"node_path": _short_path(root, col_node) if col_node != null else "",
			"position": [snappedf(pos3.x, 0.001), snappedf(pos3.y, 0.001), snappedf(pos3.z, 0.001)],
			"normal": [snappedf(norm3.x, 0.001), snappedf(norm3.y, 0.001), snappedf(norm3.z, 0.001)],
		},
	}


func _capture_target_info(tree: SceneTree, vp: Viewport, screen_pos: Vector2) -> void:
	_hit_node = null
	_hit_node_path = ""
	_hit_node_type = ""
	_hit_node_text = ""
	_hit_node_visible = null
	_hit_rect = null
	_hit_world = null

	var ctrl := _hit_test_control(tree.root, vp, screen_pos)
	var wh := _capture_world_hit(tree.root, vp, screen_pos)
	if not wh.is_empty():
		_hit_world = wh["data"]

	var prefer_world := _prev_mouse_mode == Input.MOUSE_MODE_CAPTURED and not wh.is_empty() and wh.get("collider", null) is Node
	if prefer_world:
		var col_node: Node = wh["collider"]
		_hit_node = col_node
		_hit_node_path = _short_path(tree.root, col_node)
		_hit_node_type = col_node.get_class()
		if col_node is Node3D:
			_hit_node_visible = col_node.is_visible_in_tree()
	elif ctrl != null:
		_hit_node = ctrl
		_hit_node_path = _short_path(tree.root, ctrl)
		_hit_node_type = ctrl.get_class()
		_hit_node_text = _control_text(ctrl)
		_hit_node_visible = ctrl.is_visible_in_tree()
		var rect: Rect2 = ctrl.get_global_transform_with_canvas() * Rect2(Vector2.ZERO, ctrl.size)
		_hit_rect = [snappedf(rect.position.x, 0.1), snappedf(rect.position.y, 0.1), snappedf(rect.size.x, 0.1), snappedf(rect.size.y, 0.1)]
	elif not wh.is_empty() and wh.get("collider", null) is Node:
		var col_node: Node = wh["collider"]
		_hit_node = col_node
		_hit_node_path = _short_path(tree.root, col_node)
		_hit_node_type = col_node.get_class()
		if col_node is Node3D:
			_hit_node_visible = col_node.is_visible_in_tree()


func _current_scene_path(tree: SceneTree) -> String:
	if tree.current_scene != null and not tree.current_scene.scene_file_path.is_empty():
		return tree.current_scene.scene_file_path
	return str(ProjectSettings.get_setting("application/run/main_scene", ""))


func _capture_camera_state(vp: Viewport) -> Variant:
	var cam3d := vp.get_camera_3d()
	if cam3d != null and is_instance_valid(cam3d):
		var pos3 := cam3d.global_position
		var rot3 := cam3d.global_rotation_degrees
		return {
			"kind": "3d",
			"position": [snappedf(pos3.x, 0.001), snappedf(pos3.y, 0.001), snappedf(pos3.z, 0.001)],
			"rotation_deg": [snappedf(rot3.x, 0.01), snappedf(rot3.y, 0.01), snappedf(rot3.z, 0.01)],
			"fov": snappedf(cam3d.fov, 0.01),
		}
	var cam2d := vp.get_camera_2d()
	if cam2d != null and is_instance_valid(cam2d):
		var pos2 := cam2d.global_position
		var zoom2 := cam2d.zoom
		return {
			"kind": "2d",
			"position": [snappedf(pos2.x, 0.01), snappedf(pos2.y, 0.01)],
			"zoom": [snappedf(zoom2.x, 0.001), snappedf(zoom2.y, 0.001)],
		}
	return null


func _capture_renderer_info() -> Dictionary:
	var method := str(ProjectSettings.get_setting("rendering/renderer/rendering_method", "forward_plus"))
	var driver := ""
	var adapter := ""
	if DisplayServer.get_name() != "headless":
		method = str(RenderingServer.get_current_rendering_method())
		driver = str(RenderingServer.get_current_rendering_driver_name())
		adapter = str(RenderingServer.get_video_adapter_name())
	return {
		"method": method,
		"driver": driver,
		"adapter": adapter,
	}


func _capture_build_info() -> Dictionary:
	return {
		"gdblood_build": str(Engine.get_meta("gdblood_build", "")),
		"source_id": str(Engine.get_meta("gdblood_source_id", "")),
		"game": OS.get_environment("GDBLOOD_PIN_GAME"),
		"channel": OS.get_environment("GDBLOOD_PIN_CHANNEL"),
		"build_id": OS.get_environment("GDBLOOD_PIN_BUILD_ID"),
		"version": OS.get_environment("GDBLOOD_PIN_VERSION"),
		"git_commit": OS.get_environment("GDBLOOD_PIN_COMMIT"),
		"os": OS.get_name(),
	}


func _find_save_state_nodes(root: Node) -> Array[Node]:
	var found: Array[Node] = []
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if _is_ignored_node(node):
			continue
		if node.has_method("_play_save_state"):
			found.append(node)
		var children := node.get_children()
		for i in range(children.size() - 1, -1, -1):
			stack.append(children[i])
	return found


func _plain_value(val: Variant, depth := 0) -> Variant:
	if depth > 4:
		return str(val)
	var t := typeof(val)
	if t == TYPE_NIL or t == TYPE_BOOL or t == TYPE_INT:
		return val
	if t == TYPE_FLOAT:
		return 0.0 if (is_nan(val) or is_inf(val)) else val
	if t == TYPE_STRING or t == TYPE_STRING_NAME or t == TYPE_NODE_PATH:
		var s := str(val)
		return {"__gdblood_summary": "%d chars" % s.length()} if s.length() > COMPACT_INLINE_STRING else s
	if t == TYPE_VECTOR2:
		return [snappedf(val.x, 0.001), snappedf(val.y, 0.001)]
	if t == TYPE_VECTOR2I:
		return [val.x, val.y]
	if t == TYPE_VECTOR3:
		return [snappedf(val.x, 0.001), snappedf(val.y, 0.001), snappedf(val.z, 0.001)]
	if t == TYPE_VECTOR3I:
		return [val.x, val.y, val.z]
	if t == TYPE_RECT2:
		return [snappedf(val.position.x, 0.01), snappedf(val.position.y, 0.01), snappedf(val.size.x, 0.01), snappedf(val.size.y, 0.01)]
	if t == TYPE_COLOR:
		return [snappedf(val.r, 0.001), snappedf(val.g, 0.001), snappedf(val.b, 0.001), snappedf(val.a, 0.001)]
	if val is Array:
		if val.size() > COMPACT_INLINE_ARRAY:
			return {"__gdblood_summary": "%d items" % val.size()}
		var out := []
		for item in val:
			out.append(_plain_value(item, depth + 1))
		return out
	if val is Dictionary:
		if val.size() > COMPACT_INLINE_DICT:
			return {"__gdblood_summary": "%d keys" % val.size()}
		var out := {}
		for k in val.keys():
			out[str(k)] = _plain_value(val[k], depth + 1)
		return out
	if t >= TYPE_PACKED_BYTE_ARRAY:
		return {"__gdblood_summary": "%d items" % val.size()}
	if val is Object:
		return str(val)
	return str(val)


func _capture_exported_props(node: Node, is_blood: bool) -> Dictionary:
	var fields := {}
	if is_blood:
		for prop in ClassDB.class_get_property_list(node.get_class(), true):
			var usage := int(prop.get("usage", 0))
			if (usage & PROPERTY_USAGE_EDITOR) == 0 and (usage & PROPERTY_USAGE_STORAGE) == 0:
				continue
			var pname := str(prop.get("name", ""))
			if pname.is_empty() or pname.begins_with("_"):
				continue
			fields[pname] = _plain_value(node.get(pname))
	var scr: Script = node.get_script()
	if scr != null:
		for prop in scr.get_script_property_list():
			var usage := int(prop.get("usage", 0))
			if (usage & PROPERTY_USAGE_EDITOR) == 0:
				continue
			var pname := str(prop.get("name", ""))
			if pname.is_empty() or pname.begins_with("_") or fields.has(pname):
				continue
			fields[pname] = _plain_value(node.get(pname))
	return fields


func _capture_state_snapshot(root: Node) -> Dictionary:
	var start_us := Time.get_ticks_usec()
	var nodes_map := {}
	var visited := 0
	var allow_blood_inspect := str(Engine.get_meta("gdblood_build", "")) != "release" and OS.get_environment("GDBLOOD_INSPECT") == "1"
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		if visited >= SNAPSHOT_MAX_NODES or (Time.get_ticks_usec() - start_us) >= SNAPSHOT_BUDGET_US:
			break
		var node: Node = stack.pop_back()
		if _is_ignored_node(node):
			continue
		visited += 1
		var is_blood := ClassDB.class_get_api_type(node.get_class()) == ClassDB.API_EXTENSION
		var fields := {}
		if is_blood and allow_blood_inspect:
			var names_dict: Variant = node.get("gdblood_field_names")
			if names_dict is Dictionary:
				for fname in names_dict.keys():
					if (Time.get_ticks_usec() - start_us) >= SNAPSHOT_BUDGET_US:
						break
					var fn := str(fname)
					var raw: Variant = node.get("gdblood_field:" + fn)
					if raw is Dictionary and raw.has(fn):
						fields[fn] = _plain_value(raw[fn])
		if fields.is_empty() and (is_blood or node.get_script() != null):
			fields = _capture_exported_props(node, is_blood)
		if not fields.is_empty():
			nodes_map[_short_path(root, node)] = fields
		var children := node.get_children()
		for i in range(children.size() - 1, -1, -1):
			stack.append(children[i])
	return nodes_map


func _capture_traces(root: Node) -> Array:
	if str(Engine.get_meta("gdblood_build", "")) == "release":
		return []
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if _is_ignored_node(node):
			continue
		if ClassDB.class_get_api_type(node.get_class()) == ClassDB.API_EXTENSION:
			var raw: Variant = node.get("gdblood_trace")
			if raw is String and not raw.is_empty():
				var parsed: Variant = JSON.parse_string(raw)
				if parsed is Dictionary and parsed.get("entries", null) is Array:
					var entries: Array = parsed["entries"]
					if entries.size() > MAX_TRACES:
						return entries.slice(entries.size() - MAX_TRACES, entries.size())
					return entries
			return []
		var children := node.get_children()
		for i in range(children.size() - 1, -1, -1):
			stack.append(children[i])
	return []


# ---------------------------------------------------------------------------
# HiDPI-aware CPU stroke rasterizer onto clean Image (zero toolbar chrome)
# ---------------------------------------------------------------------------

func _map_stroke_point(pt: Vector2, vp_xform: Transform2D, use_xform: bool, vp_size: Vector2, img_w: int, img_h: int) -> Vector2:
	var mapped: Vector2
	if use_xform:
		mapped = vp_xform * pt
	else:
		var sx := float(img_w) / maxf(1.0, vp_size.x)
		var sy := float(img_h) / maxf(1.0, vp_size.y)
		mapped = Vector2(pt.x * sx, pt.y * sy)
	return Vector2(
		float(clampi(roundi(mapped.x), 0, img_w - 1)),
		float(clampi(roundi(mapped.y), 0, img_h - 1))
	)


func _rasterize_strokes(img: Image, vp: Viewport, vp_size: Vector2, strokes: Array) -> void:
	var img_w := img.get_width()
	var img_h := img.get_height()
	if img_w <= 0 or img_h <= 0:
		return
	var xform := vp.get_final_transform()
	var xform_scale := xform.get_scale()
	var use_xform := false
	var scale_x := 1.0
	var scale_y := 1.0
	if vp_size.x > 0.0 and vp_size.y > 0.0:
		var corner := xform * vp_size
		if absf(xform_scale.x) > 0.01 and absf(xform_scale.y) > 0.01 and corner.x <= float(img_w) + 2.0 and corner.y <= float(img_h) + 2.0:
			use_xform = true
			scale_x = absf(xform_scale.x)
			scale_y = absf(xform_scale.y)
		else:
			scale_x = float(img_w) / vp_size.x
			scale_y = float(img_h) / vp_size.y
	var avg_scale := (scale_x + scale_y) * 0.5
	var radius := maxi(2, roundi(3.0 * avg_scale))
	var outline_radius := radius + 1
	var outline_col := Color(0.06, 0.08, 0.12, 0.85)

	for s in strokes:
		var raw_pts: Array = s.get("points", [])
		if raw_pts.is_empty():
			continue
		var col := Color.html(str(s.get("color", DEFAULT_STROKE_COLOR)))
		var tool := str(s.get("tool", "pen"))
		var mapped: Array[Vector2] = []
		for rp in raw_pts:
			mapped.append(_map_stroke_point(Vector2(float(rp[0]), float(rp[1])), xform, use_xform, vp_size, img_w, img_h))

		if tool == "pen":
			if mapped.size() == 1:
				_draw_disc(img, mapped[0], outline_radius, outline_col)
				_draw_disc(img, mapped[0], radius, col)
			else:
				for i in range(mapped.size() - 1):
					_draw_segment(img, mapped[i], mapped[i + 1], outline_radius, outline_col)
				for i in range(mapped.size() - 1):
					_draw_segment(img, mapped[i], mapped[i + 1], radius, col)
		elif tool == "box" and mapped.size() >= 2:
			var a := mapped[0]
			var b := mapped[1]
			var c0 := Vector2(a.x, a.y)
			var c1 := Vector2(b.x, a.y)
			var c2 := Vector2(b.x, b.y)
			var c3 := Vector2(a.x, b.y)
			_draw_segment(img, c0, c1, outline_radius, outline_col)
			_draw_segment(img, c1, c2, outline_radius, outline_col)
			_draw_segment(img, c2, c3, outline_radius, outline_col)
			_draw_segment(img, c3, c0, outline_radius, outline_col)
			_draw_segment(img, c0, c1, radius, col)
			_draw_segment(img, c1, c2, radius, col)
			_draw_segment(img, c2, c3, radius, col)
			_draw_segment(img, c3, c0, radius, col)
		elif tool == "arrow" and mapped.size() >= 2:
			var a := mapped[0]
			var b := mapped[1]
			var diff := b - a
			var dist := diff.length()
			_draw_segment(img, a, b, outline_radius, outline_col)
			if dist > 4.0:
				var dir := diff / dist
				var head_len := clampf(dist * 0.25, float(radius) * 4.0, float(radius) * 10.0)
				var wl := b - dir.rotated(0.52) * head_len
				var wr := b - dir.rotated(-0.52) * head_len
				_draw_segment(img, b, wl, outline_radius, outline_col)
				_draw_segment(img, b, wr, outline_radius, outline_col)
				_draw_segment(img, a, b, radius, col)
				_draw_segment(img, b, wl, radius, col)
				_draw_segment(img, b, wr, radius, col)
			else:
				_draw_segment(img, a, b, radius, col)


func _draw_segment(img: Image, p0: Vector2, p1: Vector2, radius: int, col: Color) -> void:
	var dist := p0.distance_to(p1)
	if dist < 0.5:
		_draw_disc(img, p0, radius, col)
		return
	var step := maxf(1.0, float(radius) * 0.45)
	var steps := maxi(1, int(ceilf(dist / step)))
	for i in range(steps + 1):
		var t := float(i) / float(steps)
		_draw_disc(img, p0.lerp(p1, t), radius, col)


func _draw_disc(img: Image, center: Vector2, radius: int, col: Color) -> void:
	var w := img.get_width()
	var h := img.get_height()
	var cx := roundi(center.x)
	var cy := roundi(center.y)
	var r2 := radius * radius
	var x0 := clampi(cx - radius, 0, w - 1)
	var x1 := clampi(cx + radius, 0, w - 1)
	var y0 := clampi(cy - radius, 0, h - 1)
	var y1 := clampi(cy + radius, 0, h - 1)
	for py in range(y0, y1 + 1):
		var dy := py - cy
		for px in range(x0, x1 + 1):
			var dx := px - cx
			if dx * dx + dy * dy <= r2:
				var dst := img.get_pixel(px, py)
				img.set_pixel(px, py, dst.blend(col))
