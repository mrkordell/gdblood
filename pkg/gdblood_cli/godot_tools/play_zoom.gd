extends SceneTree
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# Standalone headless PNG zoom/crop helper for `gdblood play zoom` when no play session is running.
# Usage:
#   godot --headless --script play_zoom.gd -- --crop IN.png --x X --y Y --w W --h H --scale N --out OUT.png
#   godot --headless --script play_zoom.gd -- --from-diff A.png B.png --pad P --scale N --threshold T --out OUT.png

const MARKER := "GDBLOOD_ZOOM_JSON:"

var _exit_code := 1


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var mode := "crop"
	var in_path := ""
	var path_a := ""
	var path_b := ""
	var out_path := ""
	var x := 0
	var y := 0
	var w := 0
	var h := 0
	var pad := 16
	var scale := 3
	var threshold := 0
	var i := 0
	while i < args.size():
		var tok := args[i]
		if tok == "--crop" and i + 1 < args.size():
			mode = "crop"
			in_path = args[i + 1]
			i += 2
		elif tok == "--from-diff" and i + 2 < args.size():
			mode = "from_diff"
			path_a = args[i + 1]
			path_b = args[i + 2]
			i += 3
		elif tok == "--x" and i + 1 < args.size() and args[i + 1].is_valid_int():
			x = int(args[i + 1])
			i += 2
		elif tok == "--y" and i + 1 < args.size() and args[i + 1].is_valid_int():
			y = int(args[i + 1])
			i += 2
		elif tok == "--w" and i + 1 < args.size() and args[i + 1].is_valid_int():
			w = int(args[i + 1])
			i += 2
		elif tok == "--h" and i + 1 < args.size() and args[i + 1].is_valid_int():
			h = int(args[i + 1])
			i += 2
		elif tok == "--pad" and i + 1 < args.size() and args[i + 1].is_valid_int():
			pad = int(args[i + 1])
			i += 2
		elif tok == "--scale" and i + 1 < args.size() and args[i + 1].is_valid_int():
			scale = int(args[i + 1])
			i += 2
		elif tok == "--threshold" and i + 1 < args.size() and args[i + 1].is_valid_int():
			threshold = int(args[i + 1])
			i += 2
		elif tok == "--out" and i + 1 < args.size():
			out_path = args[i + 1]
			i += 2
		else:
			i += 1
	var audit_script: GDScript = load(get_script().resource_path.get_base_dir().path_join("play_audit.gd"))
	if audit_script == null:
		print(MARKER + JSON.stringify({"error": "cannot load play_audit.gd"}))
		_exit_code = 1
		quit(_exit_code)
		return
	var res: Dictionary
	if mode == "from_diff":
		res = audit_script.zoom_from_diff(path_a, path_b, pad, scale, threshold, out_path)
	else:
		res = audit_script.zoom_image(in_path, x, y, w, h, scale, out_path)
	if res.has("error"):
		print(MARKER + JSON.stringify({"error": str(res["error"])}))
		_exit_code = 1
	else:
		print(MARKER + JSON.stringify({
			"value": res,
			"text": audit_script.format_zoom_text(res),
		}))
		_exit_code = 0
	quit(_exit_code)


func _process(_delta: float) -> bool:
	quit(_exit_code)
	return true
