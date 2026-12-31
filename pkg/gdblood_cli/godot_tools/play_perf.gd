extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# Built-in frame-time and hitch tracking for `gdblood play`.
# Measures pure CPU simulation + physics + synchronous input-callback work (`work_us + input_work_us`),
# excluding `--max-fps` sleep (`limit.wait()`), TCP idle wait (`serve()`), harness checks, and startup.

const MAX_SAMPLES := 20000
const METRIC_NAMES := [
	"max_frame_ms",
	"p95_frame_ms",
	"avg_frame_ms",
	"last_frame_ms",
	"frame_count",
	"step_max_frame_ms",
	"step_p95_frame_ms",
	"step_avg_frame_ms",
]
const SESSION_GATED := ["max_frame_ms", "p95_frame_ms", "avg_frame_ms", "last_frame_ms"]
const STEP_GATED := ["step_max_frame_ms", "step_p95_frame_ms", "step_avg_frame_ms"]

var play: SceneTree
var ready := false
var current_command := ""
var pending_input_us := 0

# Session-wide CPU work metrics.
var frame_count := 0
var sum_us := 0
var max_us := 0
var last_us := 0
var worst_frame := 0
var worst_command := ""
var samples := PackedInt64Array()
var sample_write_idx := 0

# Per-step (`step` / `wait`) CPU work window.
var in_step := false
var step_count := 0
var step_sum_us := 0
var step_max_us := 0
var step_worst_frame := 0
var step_worst_command := ""
var step_samples := PackedInt64Array()
var step_write_idx := 0

# Explicit `draw()` timings tracked separately from CPU simulation work.
var draw_count := 0
var draw_sum_us := 0
var draw_max_us := 0

var _metric_res := {}


func _init() -> void:
	for name in METRIC_NAMES:
		_metric_res[name] = RegEx.create_from_string("(?<![\\w.$/\"])%s(?!\\w)" % name)


func begin_command(cmd: String) -> void:
	current_command = cmd


func begin_step() -> void:
	in_step = true
	step_count = 0
	step_sum_us = 0
	step_max_us = 0
	step_worst_frame = 0
	step_worst_command = ""
	step_samples.clear()
	step_write_idx = 0


func add_input_work(us: int) -> void:
	if ready and us > 0:
		pending_input_us += us


func record_draw(us: int) -> void:
	if not ready or us < 0:
		return
	draw_count += 1
	draw_sum_us += us
	if us > draw_max_us:
		draw_max_us = us


func record_frame(frame_num: int, work_us: int) -> void:
	if not ready:
		pending_input_us = 0
		return
	var total_us := maxi(work_us, 0) + maxi(pending_input_us, 0)
	pending_input_us = 0
	frame_count += 1
	sum_us += total_us
	last_us = total_us
	if samples.size() < MAX_SAMPLES:
		samples.append(total_us)
	else:
		samples[sample_write_idx] = total_us
		sample_write_idx = (sample_write_idx + 1) % MAX_SAMPLES
	if total_us >= max_us:
		max_us = total_us
		worst_frame = frame_num
		worst_command = current_command
	if in_step:
		step_count += 1
		step_sum_us += total_us
		if step_samples.size() < MAX_SAMPLES:
			step_samples.append(total_us)
		else:
			step_samples[step_write_idx] = total_us
			step_write_idx = (step_write_idx + 1) % MAX_SAMPLES
		if total_us >= step_max_us:
			step_max_us = total_us
			step_worst_frame = frame_num
			step_worst_command = current_command


func end_command(frame_num: int) -> void:
	if ready and pending_input_us > 0:
		record_frame(frame_num, 0)
	in_step = false


func _p95_us(buf: PackedInt64Array) -> int:
	var n := buf.size()
	if n == 0:
		return 0
	var sorted := buf.duplicate()
	sorted.sort()
	var idx := clampi(ceili(float(n) * 0.95) - 1, 0, n - 1)
	return sorted[idx]


func names_in(text: String) -> Array:
	var bare: String = play.proofs.without_strings(text) if play and play.proofs else text
	var found := []
	for name in METRIC_NAMES:
		var re: RegEx = _metric_res[name]
		if re.search(bare) != null:
			found.append(name)
	return found


func guard_error(name: String) -> String:
	if name in SESSION_GATED and frame_count == 0:
		return "cannot check `%s`: no frames have been measured yet (frame_count == 0). Run `step` or an input first" % name
	if name in STEP_GATED and step_count == 0:
		return "cannot check `%s`: no `step` or `wait` frames have been measured yet. Run `step N` or `wait ...` first" % name
	return ""


func metric_value(name: String) -> Variant:
	match name:
		"max_frame_ms":
			return float(max_us) / 1000.0
		"p95_frame_ms":
			return float(_p95_us(samples)) / 1000.0
		"avg_frame_ms":
			return float(sum_us) / float(maxi(frame_count, 1)) / 1000.0
		"last_frame_ms":
			return float(last_us) / 1000.0
		"frame_count":
			return frame_count
		"step_max_frame_ms":
			return float(step_max_us) / 1000.0
		"step_p95_frame_ms":
			return float(_p95_us(step_samples)) / 1000.0
		"step_avg_frame_ms":
			return float(step_sum_us) / float(maxi(step_count, 1)) / 1000.0
	return 0.0


func diagnostic_for(metrics: Array) -> PackedStringArray:
	var parts: PackedStringArray = []
	var has_session := false
	var has_step := false
	for name in metrics:
		if guard_error(name) != "":
			continue
		parts.append("%s is %s" % [name, play.show(metric_value(name))])
		if name in STEP_GATED:
			has_step = true
		else:
			has_session = true
	if has_session and frame_count > 0:
		var cmd_note := " during `%s`" % worst_command if worst_command != "" else ""
		parts.append("worst_frame=#%d (%.2fms%s), p95=%.2fms, avg=%.2fms over %d frames" % [
			worst_frame,
			float(max_us) / 1000.0,
			cmd_note,
			float(_p95_us(samples)) / 1000.0,
			float(sum_us) / float(frame_count) / 1000.0,
			frame_count,
		])
	if has_step and step_count > 0:
		var scmd_note := " during `%s`" % step_worst_command if step_worst_command != "" else ""
		parts.append("step worst_frame=#%d (%.2fms%s), step_p95=%.2fms, step_avg=%.2fms over %d step frames" % [
			step_worst_frame,
			float(step_max_us) / 1000.0,
			scmd_note,
			float(_p95_us(step_samples)) / 1000.0,
			float(step_sum_us) / float(step_count) / 1000.0,
			step_count,
		])
	return parts


func summary() -> Dictionary:
	var mode := "cpu-work, headless" if DisplayServer.get_name() == "headless" else "cpu-work, render-loop-disabled"
	var avg_ms := snappedf(float(sum_us) / float(maxi(frame_count, 1)) / 1000.0, 0.01) if frame_count > 0 else 0.0
	var p95_ms := snappedf(float(_p95_us(samples)) / 1000.0, 0.01) if frame_count > 0 else 0.0
	var max_ms := snappedf(float(max_us) / 1000.0, 0.01) if frame_count > 0 else 0.0
	var last_ms := snappedf(float(last_us) / 1000.0, 0.01) if frame_count > 0 else 0.0
	var draw_avg_ms := snappedf(float(draw_sum_us) / float(maxi(draw_count, 1)) / 1000.0, 0.01) if draw_count > 0 else 0.0
	var draw_max_ms := snappedf(float(draw_max_us) / 1000.0, 0.01) if draw_count > 0 else 0.0
	return {
		"mode": mode,
		"frames": frame_count,
		"avg_ms": avg_ms,
		"p95_ms": p95_ms,
		"max_ms": max_ms,
		"last_ms": last_ms,
		"worst_frame": worst_frame,
		"worst_command": worst_command,
		"draw_count": draw_count,
		"draw_avg_ms": draw_avg_ms,
		"draw_max_ms": draw_max_ms,
	}
