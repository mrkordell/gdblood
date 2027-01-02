extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
@warning_ignore_start("redundant_await", "unused_private_class_variable", "confusable_local_declaration", "confusable_local_usage")
# Lets few frames pass in a second, as a game that nobody looks at runs beside other people's work. Godot's own limit
# does not count with --fixed-fps, which gives all frames the same length and otherwise runs as fast as it can.

var next_us := 0
var length_us := _init_length_us()
# So many frames come first, as fast as players have them. A short run is then over before it is in anyone's way.
var brisk := int(OS.get_environment("GDBLOOD_BRISK_FRAMES"))
const BRISK_US := 1000000 / 60


static func _init_length_us() -> int:
	var raw := OS.get_environment("GDBLOOD_MAX_FPS").strip_edges()
	if raw.is_empty():
		return 1000000 / 10
	if raw.is_valid_int():
		var fps := int(raw)
		if fps <= 0:
			return 0
		return 1000000 / fps
	return 1000000 / 10


# Call it once in each frame.
func wait() -> void:
	if length_us <= 0:
		return
	var now := Time.get_ticks_usec()
	if now < next_us:
		OS.delay_usec(next_us - now)
	# A frame that came late, or after a pause, does not let the ones after it hurry.
	next_us = maxi(next_us, now) + (BRISK_US if brisk > 0 else length_us)
	brisk -= 1
