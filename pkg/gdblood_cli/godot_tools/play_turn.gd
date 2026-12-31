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

const MAX_RECENT_ERRORS := 50
const MAX_TURN_STATE_CHANGES := 24
const MAX_TURN_ERRORS := 10
const MAX_TURN_TRACES := 12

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
var _before_state := {}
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


func _format_state_changes(changes: Array) -> Array[String]:
	var lines: Array[String] = []
	var limit := mini(changes.size(), MAX_TURN_STATE_CHANGES)
	for i in limit:
		var ch: Dictionary = changes[i]
		match str(ch.get("kind", "")):
			"changed":
				lines.append("%s.%s: %s -> %s" % [ch.node, ch.field, JSON.stringify(ch.before), JSON.stringify(ch.after)])
			"added":
				lines.append("+ %s (added)" % ch.node)
			"removed":
				lines.append("- %s (removed)" % ch.node)
			"field_added":
				lines.append("+ %s.%s = %s" % [ch.node, ch.field, JSON.stringify(ch.after)])
			"field_removed":
				lines.append("- %s.%s (was %s)" % [ch.node, ch.field, JSON.stringify(ch.before)])
	if changes.size() > MAX_TURN_STATE_CHANGES:
		lines.append(".. +%d more" % (changes.size() - MAX_TURN_STATE_CHANGES))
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
	_before_state = play.dvr.capture_snapshot() if play.dvr else {}
	_before_error_seq = _current_error_seq()
	_before_trace_seq = _latest_trace_seq()


func end_turn(ask: Dictionary) -> void:
	if not _active:
		return
	_active = false
	if play.reply.get("stops", false):
		return
	var state_changes: Array[String] = []
	if play.dvr and not _before_state.is_empty():
		var after_state: Dictionary = play.dvr.capture_snapshot()
		var raw_changes: Array = play.dvr.diff_snapshots(_before_state, after_state)
		if not raw_changes.is_empty():
			state_changes = _format_state_changes(raw_changes)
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
