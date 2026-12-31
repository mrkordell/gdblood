extends Logger
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# Hears every error and message of a game that a command of gdblood runs. `engine_errors.blood` reads what `describe`
# makes.
#
# These scripts are no part of any game: a command gives them to Godot with `--script`, which an exported game ignores.

const KINDS := ["error", "warning", "script", "shader"]

var on_error: Callable           # Gets each error as a dictionary, on the thread that made it.
var on_message := Callable()


func _log_message(message: String, error: bool) -> void:
	if not error and on_message.is_valid():
		on_message.call(message)


func _log_error(function: String, file: String, line: int, code: String, rationale: String, _notify: bool, type: int,
		traces: Array[ScriptBacktrace]) -> void:
	var error := {"kind": KINDS[type], "message": rationale if rationale else code, "file": file, "line": line,
		"function": function, "scripts": [], "blood": []}
	for trace in traces:
		var frames: Array = error.blood if trace.get_language_name().begins_with("Blood") else error.scripts
		for i in trace.get_frame_count():
			if trace.get_frame_file(i).get_base_dir() != get_script().resource_path.get_base_dir():
				frames.append({"file": trace.get_frame_file(i), "line": trace.get_frame_line(i), "function": trace.get_frame_function(i)})
	on_error.call(error)
