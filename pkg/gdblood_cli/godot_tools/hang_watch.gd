extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
# Ends a game in which no frame ends any more, as after a loop without an end. Godot then writes which functions were
# running, and `engine_errors.blood` finds that text. Everything here that only works on Linux is in `cpu_ms` and `end`.

const LOOK_MS := 250
# The game may get no processor for a while, so time counts only this much less when it does nothing.
const IDLE_FACTOR := 6

var patience_ms := maxi(int(OS.get_environment("GDBLOOD_PATIENCE")), 1) * 1000
# The main thread counts it up whenever it gets on.
var beat := 0
# Nothing is asked of the main thread.
var is_resting := false
var is_over := false
var thread := Thread.new()


func start() -> void:
	thread.start(watch)


func stop() -> void:
	is_over = true
	thread.wait_to_finish()


func watch() -> void:
	var seen := -1
	var cpu := 0
	var since := 0
	while not is_over:
		if beat != seen or is_resting:
			seen = beat
			cpu = cpu_ms()
			since = Time.get_ticks_msec()
		elif cpu_ms() - cpu > patience_ms or Time.get_ticks_msec() - since > patience_ms * IDLE_FACTOR:
			end(cpu_ms() - cpu, Time.get_ticks_msec() - since)
			return
		OS.delay_msec(LOOK_MS)


# How long the main thread has computed.
func cpu_ms() -> int:
	var process := OS.get_process_id()
	var status := FileAccess.open("/proc/self/task/%d/stat" % process, FileAccess.READ)
	if not status:
		return 0
	# After the name, which may have spaces: user and system time, in hundredths of a second.
	var fields := status.get_line().get_slice(") ", 1).split(" ")
	return (int(fields[11]) + int(fields[12])) * 10


# A signal for a crash goes to the main thread, and Godot answers it with what that was doing. SIGSEGV would do too, but a
# Godot with C# crashes again while it answers that one, and says nothing.
func end(computed_ms: int, waited_ms: int) -> void:
	printerr("gdblood: no frame ended within %d seconds, %d of them computing" % [waited_ms / 1000, computed_ms / 1000])
	# Any thread may take the signal, and starting a program ends with one looking for signals. So it comes after that: a
	# main thread that got no processor for a while would otherwise be too late, and this one would take it.
	OS.execute("sh", ["-c", "sleep 1; kill -FPE %d" % OS.get_process_id()])
