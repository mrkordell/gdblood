extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# Live Blood state inspection, rolling DVR snapshots, state diffs, take recording,
# debug trace queries, and in-game callout overlays for `gdblood play`.

const OVERLAY_NAME := "_GdBloodPlayOverlay"
const MAX_DVR_ENTRIES := 128
const NON_RECORDED_VERBS := {
	"record": true,
	"record-stop": true,
	"status": true,
	"stop": true,
	"state": true,
	"diff": true,
	"trace": true,
	"say": true,
	"log": true,
	"shot": true,
}

var play: SceneTree              # play_server.gd
var node_cache := {}             # instance_id -> {"version": int, "fields": Dictionary}
var snapshots := {}              # label -> snapshot dict
var last_diff_snapshot := {}     # baseline for incremental `diff`
var dvr_ring: Array = []         # rolling ring of {"frame", "command", "snapshot"}
var is_recording := false
var recording := {}              # active take being recorded
var record_prev_state := {}      # previous step snapshot during recording
var overlay_layer: CanvasLayer = null
var overlay_canvas: Control = null


class CalloutCanvas extends Control:
	var message := ""
	var box_at := Vector2(24.0, 24.0)
	var has_arrow := false
	var arrow_from := Vector2.ZERO
	var arrow_to := Vector2.ZERO

	func _draw() -> void:
		if message.is_empty():
			return
		var font: Font = ThemeDB.fallback_font
		var font_size: int = 16
		var pad := Vector2(14.0, 10.0)
		var max_line_width := 460.0
		var lines := _wrap_lines(font, font_size, message, max_line_width)
		var line_height: float = font.get_height(font_size) + 4.0
		var content_w := 0.0
		for line in lines:
			content_w = maxf(content_w, font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x)
		var box_size := Vector2(maxf(80.0, content_w + pad.x * 2.0), maxf(36.0, lines.size() * line_height + pad.y * 2.0))
		var vp_size := get_viewport_rect().size
		var pos := box_at
		if vp_size.x > 0.0 and vp_size.y > 0.0:
			pos.x = clampf(pos.x, 4.0, maxf(4.0, vp_size.x - box_size.x - 4.0))
			pos.y = clampf(pos.y, 4.0, maxf(4.0, vp_size.y - box_size.y - 4.0))
		var rect := Rect2(pos, box_size)

		if has_arrow:
			var dir := (arrow_to - arrow_from)
			var dist := dir.length()
			var accent := Color(1.0, 0.78, 0.20, 0.96)
			var outline := Color(0.06, 0.08, 0.12, 0.90)
			if dist > 1.0:
				var unit := dir / dist
				var head_len := minf(16.0, dist * 0.4)
				var head_w := head_len * 0.55
				var perp := Vector2(-unit.y, unit.x)
				var shaft_end := arrow_to - unit * (head_len * 0.75)
				draw_line(arrow_from, shaft_end, outline, 5.5, true)
				draw_line(arrow_from, shaft_end, accent, 3.0, true)
				var tip := arrow_to
				var left := arrow_to - unit * head_len + perp * head_w
				var right := arrow_to - unit * head_len - perp * head_w
				draw_colored_polygon(PackedVector2Array([tip, left, right]), accent)
			draw_arc(arrow_to, 10.0, 0.0, TAU, 24, outline, 4.0, true)
			draw_arc(arrow_to, 10.0, 0.0, TAU, 24, accent, 2.0, true)

		var shadow := StyleBoxFlat.new()
		shadow.bg_color = Color(0.0, 0.0, 0.0, 0.45)
		shadow.set_corner_radius_all(8)
		draw_style_box(shadow, Rect2(rect.position + Vector2(3.0, 4.0), rect.size))

		var panel := StyleBoxFlat.new()
		panel.bg_color = Color(0.09, 0.11, 0.16, 0.93)
		panel.border_color = Color(1.0, 0.78, 0.20, 0.96)
		panel.set_border_width_all(2)
		panel.set_corner_radius_all(8)
		draw_style_box(panel, rect)

		var ascent := font.get_ascent(font_size)
		for i in lines.size():
			var baseline := Vector2(rect.position.x + pad.x, rect.position.y + pad.y + i * line_height + ascent)
			draw_string(font, baseline, lines[i], HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size, Color(0.97, 0.98, 1.0, 1.0))

	func _wrap_lines(font: Font, font_size: int, text: String, max_w: float) -> PackedStringArray:
		var out := PackedStringArray()
		for raw_line in text.split("\n"):
			if raw_line.is_empty():
				out.append("")
				continue
			var current := ""
			for word in raw_line.split(" "):
				var candidate := word if current.is_empty() else current + " " + word
				if not current.is_empty() and font.get_string_size(candidate, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x > max_w:
					out.append(current)
					current = word
				else:
					current = candidate
			out.append(current)
		return out


# Called right after the initial scene layout in play_server.gd::_initialize().
func init_baseline() -> void:
	var snap := capture_snapshot()
	snapshots["start"] = snap
	last_diff_snapshot = snap
	_push_dvr("start", snap)


func _push_dvr(command_text: String, snap: Dictionary) -> void:
	dvr_ring.append({"frame": play.frame, "command": command_text, "snapshot": snap})
	if dvr_ring.size() > MAX_DVR_ENTRIES:
		dvr_ring.pop_front()


func _workspace_root() -> String:
	var env_root := OS.get_environment("GDBLOOD_PLAY_ROOT")
	if not env_root.is_empty():
		return env_root
	return ProjectSettings.globalize_path("res://").trim_suffix("/")


func _current_scene_path() -> String:
	if play.current_scene and not play.current_scene.scene_file_path.is_empty():
		return play.current_scene.scene_file_path
	var env_scene := OS.get_environment("GDBLOOD_PLAY_SCENE")
	if not env_scene.is_empty():
		return env_scene
	return str(ProjectSettings.get_setting("application/run/main_scene", ""))


# Walks the tree in deterministic order and collects all live Blood nodes.
func _blood_nodes() -> Array[Node]:
	var found: Array[Node] = []
	var stack: Array[Node] = [play.root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node.name == OVERLAY_NAME:
			continue
		if ClassDB.class_get_api_type(node.get_class()) == ClassDB.API_EXTENSION:
			if play.field_names_of(node) is Array:
				found.append(node)
		var children := node.get_children()
		children.reverse()
		stack.append_array(children)
	return found


func _read_node_fields_cached(node: Node) -> Dictionary:
	var id := node.get_instance_id()
	var version: Variant = node.get("gdblood_state_version")
	if version is int and node_cache.has(id) and node_cache[id].version == version:
		return node_cache[id].fields.duplicate(true)
	var names: Variant = play.field_names_of(node)
	var out := {}
	if names is Array:
		var sorted_names: Array = names.duplicate()
		sorted_names.sort()
		for fname in sorted_names:
			var got: Variant = play.field_of(node, str(fname))
			if got is Dictionary and got.has(fname):
				out[str(fname)] = play.plain(got[fname])
	if version is int:
		node_cache[id] = {"version": version, "fields": out.duplicate(true)}
	return out


func capture_snapshot() -> Dictionary:
	var live_ids := {}
	var nodes_dict := {}
	for node in _blood_nodes():
		var id := node.get_instance_id()
		live_ids[id] = true
		var key: String = play.short_path(node)
		if nodes_dict.has(key):
			key = str(node.get_path())
		nodes_dict[key] = _read_node_fields_cached(node)
	for cached_id in node_cache.keys():
		if not live_ids.has(cached_id):
			node_cache.erase(cached_id)
	return {
		"frame": play.frame,
		"scene": _current_scene_path(),
		"nodes": nodes_dict,
	}


func _values_equal(a: Variant, b: Variant) -> bool:
	if a == null or b == null:
		return a == null and b == null
	if (a is bool) != (b is bool):
		return false
	if (a is int or a is float) and (b is int or b is float):
		return is_equal_approx(float(a), float(b)) if (a is float or b is float) else int(a) == int(b)
	if typeof(a) != typeof(b):
		return false
	if a is Array:
		if a.size() != b.size():
			return false
		for i in a.size():
			if not _values_equal(a[i], b[i]):
				return false
		return true
	if a is Dictionary:
		if a.size() != b.size():
			return false
		for k in a:
			if not b.has(k) or not _values_equal(a[k], b[k]):
				return false
		return true
	return a == b


func diff_snapshots(before: Dictionary, after: Dictionary) -> Array:
	var changes := []
	var b_nodes: Dictionary = before.get("nodes", {})
	var a_nodes: Dictionary = after.get("nodes", {})
	var all_paths := {}
	for k in b_nodes:
		all_paths[k] = true
	for k in a_nodes:
		all_paths[k] = true
	var sorted_paths: Array = all_paths.keys()
	sorted_paths.sort()
	for path in sorted_paths:
		var in_b := b_nodes.has(path)
		var in_a := a_nodes.has(path)
		if not in_b and in_a:
			changes.append({"kind": "added", "node": path, "fields": a_nodes[path]})
		elif in_b and not in_a:
			changes.append({"kind": "removed", "node": path, "fields": b_nodes[path]})
		else:
			var bf: Dictionary = b_nodes[path]
			var af: Dictionary = a_nodes[path]
			var all_fields := {}
			for f in bf:
				all_fields[f] = true
			for f in af:
				all_fields[f] = true
			var sorted_fields: Array = all_fields.keys()
			sorted_fields.sort()
			for fname in sorted_fields:
				if not bf.has(fname):
					changes.append({"kind": "field_added", "node": path, "field": fname, "after": af[fname]})
				elif not af.has(fname):
					changes.append({"kind": "field_removed", "node": path, "field": fname, "before": bf[fname]})
				elif not _values_equal(bf[fname], af[fname]):
					changes.append({"kind": "changed", "node": path, "field": fname, "before": bf[fname], "after": af[fname]})
	return changes


func _format_val(val: Variant) -> String:
	return JSON.stringify(val)


func _format_changes(changes: Array, from_frame: int, to_frame: int) -> String:
	if changes.is_empty():
		return "no Blood state changes (frame %d -> %d)" % [from_frame, to_frame]
	var lines := PackedStringArray()
	for ch in changes:
		match ch.kind:
			"changed":
				lines.append("%s.%s: %s -> %s" % [ch.node, ch.field, _format_val(ch.before), _format_val(ch.after)])
			"added":
				lines.append("+ %s (added)" % ch.node)
			"removed":
				lines.append("- %s (removed)" % ch.node)
			"field_added":
				lines.append("+ %s.%s = %s" % [ch.node, ch.field, _format_val(ch.after)])
			"field_removed":
				lines.append("- %s.%s (was %s)" % [ch.node, ch.field, _format_val(ch.before)])
	return "\n".join(lines)


# Tokenizes a command argument string preserving quoted spans.
func _split_tokens(text: String) -> Array[String]:
	var tokens: Array[String] = []
	var cur := ""
	var quote := ""
	var in_token := false
	var escaped := false
	for i in text.length():
		var ch := text.substr(i, 1)
		if escaped:
			cur += ch
			escaped = false
			in_token = true
			continue
		if quote != "":
			if ch == "\\" and quote == "\"":
				escaped = true
			elif ch == quote:
				quote = ""
			else:
				cur += ch
			continue
		if ch == "\"" or ch == "'":
			quote = ch
			in_token = true
		elif ch == " " or ch == "\t":
			if in_token:
				tokens.append(cur)
				cur = ""
				in_token = false
		else:
			cur += ch
			in_token = true
	if in_token:
		tokens.append(cur)
	return tokens


# ---------------------------------------------------------------------------
# 1. Live state query: `state [Node[.field]]`
# ---------------------------------------------------------------------------

func cmd_state(rest: String) -> void:
	var target := rest.strip_edges().trim_prefix("$")
	if target.is_empty():
		var snap := capture_snapshot()
		var nodes_dict: Dictionary = snap.nodes
		play.reply.value = nodes_dict
		if nodes_dict.is_empty():
			play.reply.text = "no Blood nodes in the scene"
			return
		var paths: Array = nodes_dict.keys()
		paths.sort()
		var lines := PackedStringArray()
		for path in paths:
			lines.append(str(path))
			var fields: Dictionary = nodes_dict[path]
			var fnames: Array = fields.keys()
			fnames.sort()
			for fname in fnames:
				lines.append("  .%s = %s" % [fname, _format_val(fields[fname])])
		play.reply.text = "\n".join(lines)
		return

	var dot := target.find(".")
	if dot < 0:
		var node: Node = play.find(target)
		if not node:
			return
		var names: Variant = play.field_names_of(node)
		if not names is Array:
			play.reply.error = "%s is not a Blood node" % play.short_path(node)
			return
		var fields := _read_node_fields_cached(node)
		var path_str: String = play.short_path(node)
		play.reply.value = {"node": path_str, "fields": fields}
		var lines := PackedStringArray([path_str])
		var fnames: Array = fields.keys()
		fnames.sort()
		for fname in fnames:
			lines.append("  .%s = %s" % [fname, _format_val(fields[fname])])
		play.reply.text = "\n".join(lines)
		return

	var node_part := target.left(dot)
	var field_part := target.substr(dot + 1)
	if node_part.is_empty() or field_part.is_empty():
		play.reply.error = "write it as: state Node.field"
		return
	var node: Node = play.find(node_part)
	if not node:
		return
	var segments := field_part.split(".", false)
	if segments.is_empty():
		play.reply.error = "write it as: state Node.field"
		return
	var first_field := segments[0]
	var got: Variant = play.field_of(node, first_field)
	var val: Variant = null
	if got is Dictionary:
		if got.has(first_field):
			val = got[first_field]
		else:
			var avail: Variant = play.field_names_of(node)
			play.reply.error = "%s has no field `%s`%s" % [play.short_path(node), first_field,
				". Its fields: %s" % ", ".join(avail) if avail is Array else ""]
			return
	elif first_field in node:
		val = node.get(first_field)
	else:
		play.reply.error = "%s has no `%s`" % [play.short_path(node), first_field]
		return

	for i in range(1, segments.size()):
		var seg := segments[i]
		if val is Dictionary and val.has(seg):
			val = val[seg]
		elif val is Object and seg in val:
			val = val.get(seg)
		else:
			play.reply.error = "%s.%s has no `%s`" % [play.short_path(node), ".".join(segments.slice(0, i)), seg]
			return

	var plain_val: Variant = play.plain(val)
	var path_str: String = play.short_path(node)
	play.reply.value = {"node": path_str, "field": field_part, "value": plain_val}
	play.reply.text = "%s.%s = %s" % [path_str, field_part, _format_val(plain_val)]


# ---------------------------------------------------------------------------
# 2. State snapshots & diff: `diff [--since LABEL] [--save LABEL]`
# ---------------------------------------------------------------------------

func _is_ascii_digits(text: String) -> bool:
	if text.is_empty():
		return false
	for i in text.length():
		var code := text.unicode_at(i)
		if code < 48 or code > 57:
			return false
	return true


func cmd_diff(rest: String) -> void:
	var tokens := _split_tokens(rest)
	var since_label := ""
	var save_label := ""
	var i := 0
	while i < tokens.size():
		var tok := tokens[i]
		if tok == "--since":
			if i + 1 >= tokens.size():
				play.reply.error = "`diff --since` needs a label"
				return
			since_label = tokens[i + 1]
			i += 2
		elif tok == "--save":
			if i + 1 >= tokens.size():
				play.reply.error = "`diff --save` needs a label"
				return
			save_label = tokens[i + 1]
			i += 2
		else:
			play.reply.error = "`diff` has no option `%s`. Use `diff [--since LABEL] [--save LABEL]`" % tok
			return

	var current := capture_snapshot()
	if not save_label.is_empty():
		snapshots[save_label] = current
		last_diff_snapshot = current
		play.reply.value = {"label": save_label, "frame": current.frame, "nodes": current.nodes}
		play.reply.text = "saved snapshot `%s` (%d Blood nodes, frame %d)" % [save_label, current.nodes.size(), current.frame]
		return

	var baseline := last_diff_snapshot
	var label_used := "last"
	if not since_label.is_empty():
		label_used = since_label
		if since_label == "last" or since_label == "prev":
			baseline = last_diff_snapshot
		elif snapshots.has(since_label):
			baseline = snapshots[since_label]
		elif since_label.begins_with("-") and _is_ascii_digits(since_label.substr(1)):
			var back := int(since_label.substr(1))
			if dvr_ring.is_empty():
				baseline = last_diff_snapshot
			else:
				var idx := clampi(dvr_ring.size() - 1 - back, 0, dvr_ring.size() - 1)
				baseline = dvr_ring[idx].snapshot
		else:
			var known := PackedStringArray(snapshots.keys())
			known.sort()
			play.reply.error = "no snapshot named `%s`. Known snapshots: %s" % [since_label, ", ".join(known)]
			return

	if baseline.is_empty():
		baseline = {"frame": 0, "scene": current.scene, "nodes": {}}

	var changes := diff_snapshots(baseline, current)
	if since_label.is_empty():
		last_diff_snapshot = current
	play.reply.value = {
		"from_frame": baseline.get("frame", 0),
		"to_frame": current.frame,
		"since": label_used,
		"changes": changes,
	}
	play.reply.text = _format_changes(changes, int(baseline.get("frame", 0)), int(current.frame))


# ---------------------------------------------------------------------------
# 3. Take recording: `record NAME` / `record-stop`
# ---------------------------------------------------------------------------

const WINDOWS_RESERVED_NAMES := {
	"CON": true, "PRN": true, "AUX": true, "NUL": true,
	"COM1": true, "COM2": true, "COM3": true, "COM4": true, "COM5": true,
	"COM6": true, "COM7": true, "COM8": true, "COM9": true,
	"LPT1": true, "LPT2": true, "LPT3": true, "LPT4": true, "LPT5": true,
	"LPT6": true, "LPT7": true, "LPT8": true, "LPT9": true,
}


func _is_valid_take_name(name: String) -> bool:
	if name.is_empty() or name.begins_with(".") or name.ends_with(".") or name.contains(".."):
		return false
	for i in name.length():
		var code := name.unicode_at(i)
		var ok := (code >= 48 and code <= 57) or (code >= 65 and code <= 90) or (code >= 97 and code <= 122) or code == 95 or code == 45 or code == 46
		if not ok:
			return false
	var stem := name.get_slice(".", 0).to_upper()
	if WINDOWS_RESERVED_NAMES.has(stem):
		return false
	return true


func cmd_record(rest: String) -> void:
	var name := rest.strip_edges()
	if not _is_valid_take_name(name):
		play.reply.error = "take name `%s` must use only letters, digits, `_`, `-`, or `.`" % name
		return
	if is_recording:
		play.reply.error = "already recording take `%s`. Run `record-stop` first" % recording.name
		return
	var snap := capture_snapshot()
	var seed_val := int(OS.get_environment("GDBLOOD_PLAY_SEED"))
	var size_val := OS.get_environment("GDBLOOD_PLAY_SIZE")
	recording = {
		"version": 1,
		"name": name,
		"scene": snap.scene,
		"seed": seed_val,
		"size": size_val,
		"initial_frame": snap.frame,
		"initial_state": snap.nodes,
		"steps": [],
	}
	record_prev_state = snap
	is_recording = true
	play.reply.value = {"name": name, "recording": true, "frame": snap.frame, "scene": snap.scene}
	play.reply.text = "recording take `%s` (frame %d, %d Blood nodes)" % [name, snap.frame, snap.nodes.size()]


func after_command(ask: Dictionary, before_frame: int) -> void:
	var words: PackedStringArray = ask.get("words", PackedStringArray())
	if words.is_empty():
		return
	var verb := words[0]
	if NON_RECORDED_VERBS.has(verb):
		return
	if play.reply.has("error") or play.reply.get("stops", false):
		return
	var cmd_text := " ".join(words)
	var frames_opt := int(ask.get("frames", 0))
	if frames_opt > 0:
		cmd_text += " --frames %d" % frames_opt
	var snap := capture_snapshot()
	_push_dvr(cmd_text, snap)
	if not is_recording:
		return
	var step_diff := diff_snapshots(record_prev_state, snap)
	recording.steps.append({
		"index": recording.steps.size(),
		"command": cmd_text,
		"words": Array(words),
		"frames": frames_opt,
		"frame_before": before_frame,
		"frame_after": snap.frame,
		"state": snap.nodes,
		"diff": step_diff,
	})
	record_prev_state = snap


func _needs_anywhere(command: String) -> bool:
	var parts := command.split(" ", false)
	if parts.size() < 2:
		return false
	var verb := parts[0]
	if not verb in ["click", "drag", "wheel", "hover", "hold"]:
		return false
	var limit := mini(3 if verb == "drag" else 2, parts.size())
	for i in range(1, limit):
		var coords := parts[i].split(",")
		if coords.size() == 2 and coords[0].is_valid_int() and coords[1].is_valid_int():
			return true
	return false


func _export_play_script(take: Dictionary) -> String:
	const INPUT_VERBS := ["press", "click", "drag", "wheel", "hover", "hold", "release", "key", "type", "action", "set"]
	var lines := PackedStringArray()
	var start_line := "start"
	var scene_str := str(take.get("scene", ""))
	if not scene_str.is_empty():
		start_line += " " + scene_str
	start_line += " --seed %d" % int(take.get("seed", 1))
	lines.append(start_line)
	var saw_input := false
	var added_expect := false
	for step in take.steps:
		var cmd := str(step.command)
		var verb := cmd.get_slice(" ", 0)
		if verb in INPUT_VERBS:
			saw_input = true
		if _needs_anywhere(cmd) and not cmd.ends_with(" anywhere"):
			cmd += " anywhere"
		lines.append(cmd)
		if saw_input:
			var step_diff: Array = step.get("diff", [])
			for ch in step_diff:
				if ch is Dictionary and ch.get("kind", "") == "changed":
					var v: Variant = ch.get("after")
					if v is int or v is bool or v is String:
						var rhs := JSON.stringify(v) if v is String else ("true" if v else "false") if v is bool else str(v)
						lines.append("expect $%s.%s == %s" % [ch.node, ch.field, rhs])
						added_expect = true
	if not added_expect:
		lines.append("# Add an `expect` assertion here before running with `gdblood play run`")
	return "\n".join(lines) + "\n"


func _write_atomic(path: String, content: String) -> String:
	var tmp := path + ".new"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return "cannot write %s: %s" % [tmp, error_string(FileAccess.get_open_error())]
	f.store_string(content)
	f.close()
	var err := DirAccess.rename_absolute(tmp, path)
	if err != OK:
		return "cannot save %s: %s" % [path, error_string(err)]
	return ""


func cmd_record_stop() -> void:
	if not is_recording:
		play.reply.error = "no recording is active. Start one with `record NAME`"
		return
	var take_name: String = recording.name
	var take_dir := _workspace_root().path_join(".gdblood/takes").path_join(take_name)
	var mk_err := DirAccess.make_dir_recursive_absolute(take_dir)
	if mk_err != OK:
		play.reply.error = "cannot create take directory %s: %s" % [take_dir, error_string(mk_err)]
		return
	var json_path := take_dir.path_join("take.json")
	var play_path := take_dir.path_join("take.play")
	var write_err := _write_atomic(json_path, JSON.stringify(recording, "  ") + "\n")
	if not write_err.is_empty():
		play.reply.error = write_err
		return
	write_err = _write_atomic(play_path, _export_play_script(recording))
	if not write_err.is_empty():
		play.reply.error = write_err
		return
	var step_count: int = recording.steps.size()
	is_recording = false
	recording = {}
	record_prev_state = {}
	play.reply.value = {
		"name": take_name,
		"steps": step_count,
		"dir": take_dir,
		"take_json": json_path,
		"take_play": play_path,
	}
	play.reply.text = "saved take `%s` (%d steps) to %s" % [take_name, step_count, take_dir]


# ---------------------------------------------------------------------------
# 4. In-game callout overlay: `say "MESSAGE" [--at x,y] [--arrow x1,y1,x2,y2] [--clear]`
# ---------------------------------------------------------------------------

func _parse_vec2_pair(text: String) -> Variant:
	var parts := text.split(",")
	if parts.size() != 2 or not parts[0].is_valid_float() or not parts[1].is_valid_float():
		return null
	return Vector2(float(parts[0]), float(parts[1]))


func _parse_arrow(text: String) -> Variant:
	var parts := text.split(",")
	if parts.size() != 4:
		return null
	for p in parts:
		if not p.is_valid_float():
			return null
	return [Vector2(float(parts[0]), float(parts[1])), Vector2(float(parts[2]), float(parts[3]))]


func _clear_overlay() -> void:
	if overlay_layer != null and is_instance_valid(overlay_layer):
		if overlay_layer.get_parent():
			overlay_layer.get_parent().remove_child(overlay_layer)
		overlay_layer.free()
	overlay_layer = null
	overlay_canvas = null


func _ensure_overlay() -> void:
	if overlay_layer != null and is_instance_valid(overlay_layer):
		return
	overlay_layer = CanvasLayer.new()
	overlay_layer.name = OVERLAY_NAME
	overlay_layer.layer = 128
	overlay_canvas = CalloutCanvas.new()
	overlay_canvas.name = "Callout"
	overlay_canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	overlay_canvas.set_anchors_preset(Control.PRESET_FULL_RECT)
	overlay_layer.add_child(overlay_canvas)
	play.root.add_child(overlay_layer)


func cmd_say(rest: String) -> void:
	var tokens := _split_tokens(rest)
	var clear := false
	var has_at := false
	var at_pos := Vector2(24.0, 24.0)
	var has_arrow := false
	var arrow_from := Vector2.ZERO
	var arrow_to := Vector2.ZERO
	var msg_parts: Array[String] = []

	var i := 0
	var accept_flags := true
	while i < tokens.size():
		var tok := tokens[i]
		if accept_flags and tok == "--":
			accept_flags = false
			i += 1
		elif accept_flags and tok == "--clear":
			clear = true
			i += 1
		elif accept_flags and tok == "--at":
			if i + 1 >= tokens.size():
				play.reply.error = "`say --at` needs `x,y` or `@N`"
				return
			var at_arg := tokens[i + 1]
			var parsed: Variant = null
			if play.handles and play.handles.is_handle(at_arg):
				var target: Node = play.node_for(at_arg)
				if target == null:
					play.reply.error = "%s is gone (the node was freed)" % at_arg if play.handles.is_known_handle(at_arg) else "there is no handle %s" % at_arg
					return
				if target is Control:
					var rect: Rect2 = (target as Control).get_global_transform_with_canvas() * Rect2(Vector2.ZERO, (target as Control).size)
					parsed = rect.get_center()
				elif target is Node2D:
					parsed = (target as Node2D).global_position
				else:
					play.reply.error = "`say --at %s` requires a Control or Node2D" % at_arg
					return
			else:
				parsed = _parse_vec2_pair(at_arg)
			if parsed == null:
				play.reply.error = "`say --at` expects `x,y` or `@N`, got `%s`" % at_arg
				return
			at_pos = parsed
			has_at = true
			i += 2
		elif accept_flags and tok == "--arrow":
			if i + 1 >= tokens.size():
				play.reply.error = "`say --arrow` needs `x1,y1,x2,y2`"
				return
			var parsed: Variant = _parse_arrow(tokens[i + 1])
			if parsed == null:
				play.reply.error = "`say --arrow` expects `x1,y1,x2,y2`, got `%s`" % tokens[i + 1]
				return
			arrow_from = parsed[0]
			arrow_to = parsed[1]
			has_arrow = true
			i += 2
		elif accept_flags and tok.begins_with("--"):
			play.reply.error = "`say` has no option `%s`. Use `say \"MESSAGE\" [--at x,y] [--arrow x1,y1,x2,y2] [--clear]`" % tok
			return
		else:
			msg_parts.append(tok)
			i += 1

	if clear:
		_clear_overlay()
		if DisplayServer.get_name() != "headless":
			play.draw()
		play.reply.value = {"active": false}
		play.reply.text = "cleared callout overlay"
		return

	var msg := " ".join(msg_parts).strip_edges()
	if msg.is_empty():
		play.reply.error = "write it as: say \"MESSAGE\" [--at x,y] [--arrow x1,y1,x2,y2] or say --clear"
		return

	if has_arrow and not has_at:
		at_pos = Vector2(maxf(8.0, arrow_from.x - 16.0), maxf(8.0, arrow_from.y - 52.0))

	_ensure_overlay()
	overlay_canvas.message = msg
	overlay_canvas.box_at = at_pos
	overlay_canvas.has_arrow = has_arrow
	overlay_canvas.arrow_from = arrow_from
	overlay_canvas.arrow_to = arrow_to
	overlay_layer.set_meta("message", msg)
	overlay_layer.set_meta("at", at_pos)
	overlay_layer.set_meta("has_arrow", has_arrow)
	if has_arrow:
		overlay_layer.set_meta("arrow_from", arrow_from)
		overlay_layer.set_meta("arrow_to", arrow_to)
	overlay_canvas.queue_redraw()
	if DisplayServer.get_name() != "headless":
		play.draw()

	var value := {
		"active": true,
		"message": msg,
		"at": {"x": at_pos.x, "y": at_pos.y},
	}
	if has_arrow:
		value["arrow"] = {
			"from": {"x": arrow_from.x, "y": arrow_from.y},
			"to": {"x": arrow_to.x, "y": arrow_to.y},
		}
	play.reply.value = value
	play.reply.text = "showing callout at %.0f,%.0f: %s" % [at_pos.x, at_pos.y, msg]


# ---------------------------------------------------------------------------
# 5. Debug trace query: `trace [--tag TAG] [--actor ID] [--clear]`
# ---------------------------------------------------------------------------

func _first_blood_node() -> Node:
	var stack: Array[Node] = [play.root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node.name == OVERLAY_NAME:
			continue
		if ClassDB.class_get_api_type(node.get_class()) == ClassDB.API_EXTENSION and play.field_names_of(node) is Array:
			return node
		var children := node.get_children()
		children.reverse()
		stack.append_array(children)
	return null


func cmd_trace(rest: String) -> void:
	var tokens := _split_tokens(rest)
	var filter_tag := ""
	var has_actor := false
	var filter_actor := 0
	var clear := false
	var i := 0
	while i < tokens.size():
		var tok := tokens[i]
		if tok == "--clear":
			clear = true
			i += 1
		elif tok == "--tag":
			if i + 1 >= tokens.size():
				play.reply.error = "`trace --tag` needs a tag"
				return
			filter_tag = tokens[i + 1]
			i += 2
		elif tok == "--actor":
			if i + 1 >= tokens.size() or not tokens[i + 1].is_valid_int():
				play.reply.error = "`trace --actor` needs an integer actor id"
				return
			filter_actor = int(tokens[i + 1])
			has_actor = true
			i += 2
		else:
			play.reply.error = "`trace` has no option `%s`. Use `trace [--tag TAG] [--actor ID] [--clear]`" % tok
			return

	var blood_node := _first_blood_node()
	if clear:
		if blood_node:
			blood_node.get("gdblood_trace_clear")
		play.reply.value = {"cleared": true}
		play.reply.text = "cleared trace buffer"
		return

	if Engine.get_meta("gdblood_build", "") == "release":
		play.reply.value = {"build": "release", "entries": [], "total": 0, "dropped": 0}
		play.reply.text = "trace is compiled out in release builds"
		return

	if not blood_node:
		play.reply.value = {"entries": [], "total": 0, "dropped": 0}
		play.reply.text = "no Blood nodes in the scene"
		return

	var raw: Variant = blood_node.get("gdblood_trace")
	if not raw is String or raw.is_empty():
		play.reply.value = {"entries": [], "total": 0, "dropped": 0}
		play.reply.text = "no trace entries"
		return

	var parsed: Variant = JSON.parse_string(raw)
	if not parsed is Dictionary:
		play.reply.error = "cannot parse trace buffer"
		return

	var all_entries: Array = parsed.get("entries", [])
	var dropped := int(parsed.get("dropped", 0))
	var filtered := []
	for entry in all_entries:
		if not entry is Dictionary:
			continue
		if not filter_tag.is_empty() and str(entry.get("tag", "")) != filter_tag:
			continue
		if has_actor and int(entry.get("actor", 0)) != filter_actor:
			continue
		filtered.append(entry)

	play.reply.value = {
		"entries": filtered,
		"total": all_entries.size(),
		"dropped": dropped,
		"capacity": int(parsed.get("capacity", 512)),
	}
	if filtered.is_empty():
		play.reply.text = "no matching trace entries" if (not filter_tag.is_empty() or has_actor) else "no trace entries"
		return
	var lines := PackedStringArray()
	for e in filtered:
		if e.has("decision"):
			lines.append("[#%d] tag=%s actor=%d decision=%s: %s" % [int(e.seq), str(e.tag), int(e.actor), str(e.decision), str(e.msg)])
		else:
			lines.append("[#%d] tag=%s actor=%d: %s" % [int(e.seq), str(e.tag), int(e.actor), str(e.msg)])
	play.reply.text = "\n".join(lines)
