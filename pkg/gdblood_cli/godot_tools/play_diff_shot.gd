extends SceneTree
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# Standalone headless PNG diff helper for `gdblood play diff-shot` when no play session is running.
# Usage: godot --headless --script play_diff_shot.gd -- <A.png> <B.png> [--out DIFF.png] [--threshold N]

const MARKER := "GDBLOOD_DIFF_SHOT_JSON:"

var _exit_code := 1


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var positional: Array[String] = []
	var out_path := ""
	var threshold := 0
	var i := 0
	while i < args.size():
		var tok := args[i]
		if tok == "--out" and i + 1 < args.size():
			out_path = args[i + 1]
			i += 2
		elif tok == "--threshold" and i + 1 < args.size() and args[i + 1].is_valid_int():
			threshold = int(args[i + 1])
			i += 2
		else:
			positional.append(tok)
			i += 1
	if positional.size() < 2:
		print(MARKER + JSON.stringify({"error": "`diff-shot` needs two PNG paths: A.png B.png"}))
		_exit_code = 1
		quit(_exit_code)
		return
	var audit_script: GDScript = load(get_script().resource_path.get_base_dir().path_join("play_audit.gd"))
	if audit_script == null:
		print(MARKER + JSON.stringify({"error": "cannot load play_audit.gd"}))
		_exit_code = 1
		quit(_exit_code)
		return
	var res: Dictionary = audit_script.diff_images(positional[0], positional[1], out_path, threshold)
	if res.has("error"):
		print(MARKER + JSON.stringify({"error": str(res["error"])}))
		_exit_code = 1
	else:
		print(MARKER + JSON.stringify({
			"value": res,
			"text": audit_script.format_diff_text(res),
			"same": bool(res["same"]),
		}))
		_exit_code = 0
	quit(_exit_code)


func _process(_delta: float) -> bool:
	quit(_exit_code)
	return true
