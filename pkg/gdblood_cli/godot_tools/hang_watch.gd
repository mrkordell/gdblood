extends RefCounted
# A project may make every warning an error, and that would count for this script too.
@warning_ignore_start("untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access")
@warning_ignore_start("unsafe_cast", "unsafe_call_argument", "return_value_discarded", "missing_await", "integer_division")
@warning_ignore_start("narrowing_conversion", "unused_parameter", "unused_signal", "unused_variable", "standalone_ternary")
@warning_ignore_start("shadowed_variable", "shadowed_variable_base_class", "shadowed_global_identifier")
@warning_ignore_start("int_as_enum_without_cast", "int_as_enum_without_match", "incompatible_ternary")
# Ends a game in which no frame ends any more, as after a loop without an end. Godot then writes which functions were
# running, and `engine_errors.blood` finds that text. Everything here that only works on Linux is in `stat`, `parent` and `end`.
#
# A busy computer may give the game no processor for a minute, and a clock on the wall then takes any game for one that
# hangs. So two things count, and standing in line for the processor is neither: what the main thread has computed, and
# how long it has slept while nothing in the game wanted to compute.

const LOOK_MS := 250
# Waiting for a file or a thread costs nobody anything, so it may take longer than computing.
const IDLE_FACTOR := 6

var patience_ms := maxi(int(OS.get_environment("GDBLOOD_PATIENCE")), 1) * 1000
# The main thread counts it up whenever it gets on.
var beat := 0
# Nothing is asked of the main thread.
var is_resting := false
var is_over := false
# Set for a game that nobody needs without the command that started it. The command asks the game to end, but one that
# ignores that, or was never asked, would stay.
var ends_alone_after_ms := 0
var thread := Thread.new()


func start() -> void:
	thread.start(watch)


func stop() -> void:
	is_over = true
	thread.wait_to_finish()


func watch() -> void:
	var seen := -1
	var since := 0
	var computed := 0    # Of the main thread, and of the whole game.
	var all := 0
	var waited := 0
	var starter := parent()
	var alone_ms := 0
	while not is_over:
		var main := stat("/proc/self/task/%d/stat" % OS.get_process_id())
		var now_all := computed_ms(stat("/proc/self/stat"))
		if beat != seen or is_resting:
			seen = beat
			since = Time.get_ticks_msec()
			computed = computed_ms(main)
			waited = 0
		else:
			# Looks count, and not the clock: this thread stands in line too, and somebody may stop the game and go on later.
			if not wants_processor(main):
				# Another thread may be at work for the main one, or run for ever. What it gets is what counts.
				waited += mini(now_all - all, LOOK_MS) if is_anyone_in_line() else LOOK_MS
			if computed_ms(main) - computed > patience_ms or waited > patience_ms * IDLE_FACTOR:
				end(computed_ms(main) - computed, waited, Time.get_ticks_msec() - since)
				return
		all = now_all
		if ends_alone_after_ms > 0 and parent() != starter:
			alone_ms += LOOK_MS
			if alone_ms > ends_alone_after_ms:
				OS.kill(OS.get_process_id())
		OS.delay_msec(LOOK_MS)


# What Linux says about a thread or a process, from its state on. Empty elsewhere, where all time counts as waiting.
func stat(path: String) -> PackedStringArray:
	var file := FileAccess.open(path, FileAccess.READ)
	# The name comes before, and may have spaces.
	return file.get_line().get_slice(") ", 1).split(" ") if file else PackedStringArray()


# The process that started this one, or the one that got it when that ended. The same everywhere but on Linux.
func parent() -> String:
	var fields := stat("/proc/self/stat")
	return fields[1] if fields.size() > 1 else ""


# User and system time, which Linux has in hundredths of a second.
func computed_ms(fields: PackedStringArray) -> int:
	return (int(fields[11]) + int(fields[12])) * 10 if fields.size() > 12 else 0


# It computes, or would if it were its turn.
func wants_processor(fields: PackedStringArray) -> bool:
	return fields.size() > 0 and fields[0] == "R"


# Whether a thread other than this one wants the processor.
func is_anyone_in_line() -> bool:
	var own := FileAccess.open("/proc/thread-self/stat", FileAccess.READ)
	if not own:
		return false
	var me := own.get_line().get_slice(" ", 0)
	for id in DirAccess.get_directories_at("/proc/self/task"):
		if id != me and wants_processor(stat("/proc/self/task/%s/stat" % id)):
			return true
	return false


# A signal for a crash goes to the main thread, and Godot answers it with what that was doing. SIGSEGV would do too, but a
# Godot with C# crashes again while it answers that one, and says nothing.
func end(computed: int, waited: int, passed: int) -> void:
	printerr("gdblood: no frame ended within %d seconds, %d of them computing, %d waiting" % [passed / 1000, computed / 1000, waited / 1000])
	# Any thread may take the signal, and starting a program ends with one looking for signals. So it comes after that: a
	# main thread that got no processor for a while would otherwise be too late, and this one would take it.
	OS.execute("sh", ["-c", "sleep 1; kill -FPE %d" % OS.get_process_id()])
