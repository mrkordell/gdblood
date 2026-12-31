extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# Self-contained per-turn deltas and bounded recent-error ring buffer for `gdblood play`.
# Automatically summarizes Blood state changes, visible modals, new runtime errors, and
# new debug `gdblood.trace(...)` entries on mutating actions (unless `--quiet` is passed).
#
# Performance guardrails for large Blood games:
# - `begin_turn` records ONLY `{ node_id: { path, version } }` (0 field reads, 0 deep copies).
# - `end_turn` skips every Blood node whose `gdblood_state_version` did not change.
# - Changed nodes are inspected under a strict 25 ms per-turn budget, 5 ms per-field guard,
#   and 4 KB total output cap; large arrays/dicts/strings are summarized compactly and cached
#   in `play.dvr.heavy_fields` so subsequent turns never re-serialize them over FFI.

const MAX_RECENT_ERRORS := 50
const MAX_TURN_STATE_CHANGES := 24
const MAX_TURN_ERRORS := 10
const MAX_TURN_TRACES := 12
const MAX_TURN_US := 25000
const MAX_FIELD_US := 5000
const MAX_TURN_STATE_BYTES := 4096

const TURN_VERBS := {
	"click": true,
	"press": true,
	"hover": true,
	"type": true,
	"key": true,
	"action": true,
	"wheel": true,
	"scroll": true,
	"drag": true,
	"hold": true,
	"release": true,
	"step": true,
	"frames": true,
	"set": true,
}

var play: SceneTree              # play_server.gd
var _err_lock := Mutex.new()
var _recent_errors: Array[Dictionary] = []
var _error_seq := 0

var _active := false
var _turn_verb := ""
var _before_versions := {}       # instance_id -> {"path": String, "version": Variant}
var _before_error_seq := 0
var _before_trace_seq := 0


# Records a Godot/script error or warning into the bounded session ring buffer (thread-safe).
func record_error(error: Dictionary) -> void:
	_err_lock.lock()
	_error_seq += 1
	var entry := {
		"seq": _error_seq,
		"frame": play.frame,
		"kind": str(error.get("kind", "error")),
		"message": str(error.get("message", "")),
		"file": str(error.get("file", "")),
		"line": int(error.get("line", 0)),
	}
	_recent_errors.append(entry)
	while _recent_errors.size() > MAX_RECENT_ERRORS:
		_recent_errors.pop_front()
	_err_lock.unlock()


func recent_errors(since_seq := 0) -> Array[Dictionary]:
	_err_lock.lock()
	var out: Array[Dictionary] = []
	for entry in _recent_errors:
		if int(entry.get("seq", 0)) > since_seq:
			out.append(entry.duplicate(true))
	_err_lock.unlock()
	return out


func _current_error_seq() -> int:
	_err_lock.lock()
	var seq := _error_seq
	_err_lock.unlock()
	return seq


# Counts visible Popups, embedded modal Windows (excluding tooltips), and explicitly tagged modal Controls.
func count_visible_modals() -> int:
	var count := 0
	for window in play.root.get_embedded_subwindows():
		if is_instance_valid(window) and window.visible and window.theme_type_variation != "TooltipPanel":
			count += 1
	var stack: Array[Node] = [play.root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node.name == "_GdBloodPlayOverlay":
			continue
		if node is Control and node.is_visible_in_tree():
			if bool(node.get_meta("modal", false)) or node.is_in_group("modal") or node.is_in_group("modals"):
				count += 1
		stack.append_array(node.get_children())
	return count


func _read_traces() -> Array:
	if Engine.get_meta("gdblood_build", "") == "release" or not play.dvr:
		return []
	var blood_node: Node = play.dvr._first_blood_node()
	if not blood_node:
		return []
	var raw: Variant = blood_node.get("gdblood_trace")
	if not raw is String or raw.is_empty():
		return []
	var parsed: Variant = JSON.parse_string(raw)
	if not parsed is Dictionary:
		return []
	var entries: Variant = parsed.get("entries", [])
	return entries if entries is Array else []


func _latest_trace_seq() -> int:
	var entries := _read_traces()
	if entries.is_empty():
		return 0
	var last: Variant = entries[-1]
	return int(last.get("seq", 0)) if last is Dictionary else 0


func _new_traces_since(since_seq: int) -> Array:
	var entries := _read_traces()
	if entries.is_empty():
		return []
	var effective_since := since_seq
	var last: Variant = entries[-1]
	if last is Dictionary and int(last.get("seq", 0)) < since_seq:
		effective_since = 0
	var fresh := []
	for entry in entries:
		if entry is Dictionary and int(entry.get("seq", 0)) > effective_since:
			var item := {
				"seq": int(entry.get("seq", 0)),
				"tag": str(entry.get("tag", "")),
				"actor": int(entry.get("actor", 0)),
				"msg": str(entry.get("msg", "")),
			}
			if entry.has("decision"):
				item["decision"] = str(entry.get("decision", ""))
			fresh.append(item)
	if fresh.size() > MAX_TURN_TRACES:
		fresh = fresh.slice(fresh.size() - MAX_TURN_TRACES, fresh.size())
	return fresh


func _snapshot_versions() -> Dictionary:
	var versions := {}
	if not play.dvr:
		return versions
	var nodes: Array = play.dvr._blood_nodes()
	for n in nodes:
		var node: Node = n
		var id: int = node.get_instance_id()
		versions[id] = {
			"path": play.short_path(node),
			"version": node.get("gdblood_state_version"),
		}
	return versions


func _is_summary_marker(v: Variant) -> bool:
	return v is Dictionary and v.size() == 1 and v.has("__gdblood_summary")


func _append_bounded(lines: Array[String], byte_acc: Array[int], line: String) -> bool:
	if lines.size() >= MAX_TURN_STATE_CHANGES:
		return false
	var line_bytes := line.to_utf8_buffer().size()
	if byte_acc[0] + line_bytes > MAX_TURN_STATE_BYTES:
		return false
	lines.append(line)
	byte_acc[0] += line_bytes
	return true


func _collect_state_changes() -> Array[String]:
	var lines: Array[String] = []
	if not play.dvr:
		return lines
	var start_us := Time.get_ticks_usec()
	var deadline_us := start_us + MAX_TURN_US
	var byte_acc: Array[int] = [0]
	var truncated := false
	var any_budget_hit := false
	var live_ids := {}
	var nodes: Array = play.dvr._blood_nodes()
	for n in nodes:
		var live_node: Node = n
		live_ids[live_node.get_instance_id()] = true

	for n in nodes:
		var node: Node = n
		var id: int = node.get_instance_id()
		var path: String = play.short_path(node)
		var ver: Variant = node.get("gdblood_state_version")
		if not _before_versions.has(id):
			if not _append_bounded(lines, byte_acc, "+ %s (added)" % path):
				truncated = true
				break
			continue
		var before_info: Dictionary = _before_versions[id]
		if before_info.version is int and ver is int and before_info.version == ver:
			# Unchanged version: skip completely (0 field reads).
			continue
		# Node version changed (or no version counter available).
		var prev_fields: Dictionary = {}
		if play.dvr.compact_cache.has(id):
			prev_fields = play.dvr.compact_cache[id].fields
		var names: Variant = play.field_names_of(node)
		if not names is Array:
			if not _append_bounded(lines, byte_acc, "%s: state changed" % path):
				truncated = true
				break
			continue
		var sorted_names: Array = names.duplicate()
		sorted_names.sort()
		var new_fields := {}
		var skipped_heavy: Array[String] = []
		var emitted_for_node := false
		var budget_hit := false
		for fname in sorted_names:
			var key := str(fname)
			if play.dvr.is_heavy_field(id, key):
				new_fields[key] = {"__gdblood_summary": play.dvr.heavy_field_summary(id, key)}
				skipped_heavy.append(key)
				continue
			if Time.get_ticks_usec() >= deadline_us:
				budget_hit = true
				break
			var f_start: int = Time.get_ticks_usec()
			var got: Variant = play.field_of(node, key)
			var f_us: int = Time.get_ticks_usec() - f_start
			if not (got is Dictionary and got.has(key)):
				continue
			var info: Dictionary = play.dvr.summarize_field_value(got[key], f_us)
			if bool(info.is_heavy) or f_us > MAX_FIELD_US:
				play.dvr.mark_heavy_field(id, key, str(info.summary))
			var cur_val: Variant = info.value
			new_fields[key] = cur_val
			if prev_fields.has(key):
				var prev_val: Variant = prev_fields[key]
				if not play.dvr._values_equal(prev_val, cur_val):
					var entry_line := ""
					if bool(info.is_summary) or _is_summary_marker(prev_val):
						entry_line = "%s.%s: changed, %s" % [path, key, str(info.summary)]
					else:
						entry_line = "%s.%s: %s -> %s" % [path, key, JSON.stringify(prev_val), str(info.summary)]
					if _append_bounded(lines, byte_acc, entry_line):
						emitted_for_node = true
					else:
						truncated = true
						break
			elif bool(info.is_summary):
				var entry_line := "%s.%s: changed, %s" % [path, key, str(info.summary)]
				if _append_bounded(lines, byte_acc, entry_line):
					emitted_for_node = true
				else:
					truncated = true
					break
		if not budget_hit and ver is int:
			play.dvr.compact_cache[id] = {"version": ver, "fields": new_fields}
		if truncated:
			break
		if not emitted_for_node:
			if not skipped_heavy.is_empty():
				for hname in skipped_heavy:
					if not _append_bounded(lines, byte_acc, "%s.%s: changed (large field)" % [path, hname]):
						truncated = true
						break
			else:
				if not _append_bounded(lines, byte_acc, "%s: state changed" % path):
					truncated = true
		if budget_hit:
			any_budget_hit = true
		if truncated or budget_hit:
			break

	if not truncated and not any_budget_hit:
		for old_id in _before_versions:
			if not live_ids.has(old_id):
				var old_path: String = _before_versions[old_id].path
				if not _append_bounded(lines, byte_acc, "- %s (removed)" % old_path):
					truncated = true
					break
	if (truncated or any_budget_hit) and lines.size() < MAX_TURN_STATE_CHANGES + 1:
		lines.append(".. (truncated)")
	return lines


func begin_turn(ask: Dictionary) -> void:
	_active = false
	if bool(ask.get("quiet", false)):
		return
	var words: Variant = ask.get("words", [])
	if not words is Array or words.is_empty():
		return
	var verb := str(words[0])
	if not TURN_VERBS.has(verb):
		return
	_active = true
	_turn_verb = verb
	_before_versions = _snapshot_versions()
	_before_error_seq = _current_error_seq()
	_before_trace_seq = _latest_trace_seq()


func end_turn(ask: Dictionary) -> void:
	if not _active:
		return
	_active = false
	if play.reply.get("stops", false):
		return
	var state_changes := _collect_state_changes()
	var fresh_errors := recent_errors(_before_error_seq)
	if fresh_errors.size() > MAX_TURN_ERRORS:
		fresh_errors = fresh_errors.slice(fresh_errors.size() - MAX_TURN_ERRORS, fresh_errors.size())
	var fresh_traces := _new_traces_since(_before_trace_seq)
	play.reply.turn = {
		"action": _turn_verb,
		"visible_modals": count_visible_modals(),
		"state_changes": state_changes,
		"new_errors": fresh_errors,
		"new_traces": fresh_traces,
	}
