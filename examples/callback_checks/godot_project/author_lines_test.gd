extends SceneTree

# Every error has to name the author's line: `-- debug` with a debug build, `-- release` with a release build.
# Run it after `gdblood build callback_checks --debug` or `--release`. `-- stuck` is for a debug build with an `addr2line` on the PATH that never answers.

class Reports extends Logger:
	var lock := Mutex.new()
	var seen: Array[Dictionary] = []

	func _log_error(function: String, file: String, line: int, code: String, rationale: String,
			_editor_notify: bool, _error_type: int, backtraces: Array[ScriptBacktrace]) -> void:
		var frames: PackedStringArray = []
		for backtrace in backtraces:
			if backtrace.get_language_name() != "Blood":
				continue
			for i in backtrace.get_frame_count():
				frames.append("%s %s:%d" % [backtrace.get_frame_function(i), backtrace.get_frame_file(i), backtrace.get_frame_line(i)])
		lock.lock()
		seen.append({"message": rationale if rationale else code, "function": function, "place": "%s:%d" % [file, line], "frames": frames})
		lock.unlock()

	func take() -> Array[Dictionary]:
		lock.lock()
		var taken := seen
		seen = []
		lock.unlock()
		return taken


const SOURCE := "callback_checks/mishaps.blood"
# What each mistake is reported as. The first five end the call with a trap.
const MESSAGES := {
	"assert": "trap: assertion_failed",
	"index": "trap: bounds_check",
	"field index": "index 9 is outside `Mishaps.names`, which has 2",
	"overflow": "adding to `Mishaps.small` gives more than its type can hold",
	"must fit": "-2 does not fit, only whole numbers from 0 to 4294967295 do",
	"no object": "`Mishaps.small` used through `none()`, which is no object",
	"call in edit": "engine call inside `edit`",
	"null": "`Label.set_text` called on a null object",
	"equal": "`Label.set_text` called on a null object",
	"equal too": "`Label.set_text` called on a null object",
	"missing node": "Node not found: \"Nope\"",
}

var reports := Reports.new()
var failures := 0


func fail(message: String) -> void:
	failures += 1
	print("GDBLOOD_LINES_FAIL: ", message)


# Where the source has the comment `// name`.
func place_of(name: String) -> String:
	var lines := FileAccess.get_file_as_string("res://../mishaps.blood").split("\n")
	for i in lines.size():
		if lines[i].ends_with("// " + name):
			return "%s:%d" % [SOURCE, i + 1]
	fail("mishaps.blood has no comment `%s`" % name)
	return ""


func check(name: String, message: String, place: String, frames: Array, during: Callable) -> void:
	during.call()
	var taken := reports.take()
	if taken.size() != 1:
		fail("%s: expected one error, got %s" % [name, taken])
		return
	var report := taken[0]
	# The message is one line: the places come beside it, not in it.
	if not report.message.get_slice("\n", 0).contains(message):
		fail("%s: expected `%s`, got `%s`" % [name, message, report.message])
	if place and report.place != place:
		fail("%s: expected the place %s, got %s" % [name, place, report.place])
	if Array(report.frames) != frames:
		fail("%s: expected the Blood backtrace %s, got %s" % [name, frames, report.frames])


# The first error may wait for the program, and none after it. Whoever runs this sets the limit.
func check_stuck() -> void:
	OS.add_logger(reports)
	var mishaps: Object = ClassDB.instantiate("Mishaps")
	root.add_child(mishaps)
	for kind: String in ["assert", "null", "no object", "overflow", "generic"]:
		mishaps.begin(kind)
	mishaps.free()
	OS.remove_logger(reports)
	var count := reports.take().size()
	if count == 5:
		print("GDBLOOD_STUCK_OK")
	else:
		fail("expected 5 errors, got %d" % count)
	quit(1 if failures > 0 else 0)


func _initialize() -> void:
	if "stuck" in OS.get_cmdline_user_args():
		check_stuck()
		return
	var is_debug := "debug" in OS.get_cmdline_user_args()
	OS.add_logger(reports)
	var mishaps: Object = ClassDB.instantiate("Mishaps")
	if mishaps == null:
		fail("there is no class Mishaps. Run `gdblood build callback_checks` and import the project first")
		quit(1)
		return
	root.add_child(mishaps)
	for kind: String in MESSAGES:
		var place := place_of(kind)
		var frames := ["Mishaps.make " + place, "Mishaps.begin " + place_of("caller")]
		if kind == "call in edit":
			frames = ["rename " + place, "Mishaps.make " + place_of("calls rename"), frames[1]]
		if kind == "missing node":
			place = ""
		check(kind, MESSAGES[kind], place, frames, mishaps.begin.bind(kind))
	check("in a thread", MESSAGES["index"], place_of("index"),
		["Mishaps.make " + place_of("index"), "Mishaps.begin " + place_of("caller")],
		func() -> void:
			var thread := Thread.new()
			thread.start(mishaps.begin.bind("index"))
			thread.wait_to_finish())
	check("generic", MESSAGES["index"], place_of("pick"),
		["pick " + place_of("pick"), "Mishaps.make " + place_of("calls pick"), "Mishaps.begin " + place_of("caller")],
		mishaps.begin.bind("generic"))
	check("closure", MESSAGES["null"], place_of("closure"),
		["Mishaps.make " + place_of("closure"), "Mishaps.begin " + place_of("caller")],
		mishaps.begin.bind("closure"))
	# Without the function, a player's error starts one further out.
	if is_debug:
		check("last step", MESSAGES["field index"], place_of("last step"),
			["Mishaps.name_at " + place_of("last step"), "Mishaps.make " + place_of("calls name_at"), "Mishaps.begin " + place_of("caller")],
			mishaps.begin.bind("last step"))
	check("recursion", MESSAGES["null"], place_of("down"),
		["Mishaps.down " + place_of("down"), "Mishaps.make " + place_of("recursion"), "Mishaps.begin " + place_of("caller")],
		mishaps.begin.bind("recursion"))
	check("in a rule", MESSAGES["index"], place_of("in a rule"), ["Mishaps.State.break_rule " + place_of("in a rule")],
		mishaps.call.bind("break_rule", 9))
	# A method that comes back to itself through Godot, until the stack is nearly full. The game goes on.
	mishaps.begin("round")
	var overflows := reports.take()
	if overflows.size() != 1 or not overflows[0].message.contains("Stack overflow"):
		fail("round: expected one error about the stack, got %s" % [overflows])
	else:
		var around := ["Mishaps.make " + place_of("round"), "Mishaps.begin " + place_of("caller")]
		if overflows[0].place != place_of("round") or Array(overflows[0].frames.slice(0, 4)) != around + around:
			fail("round: expected the place %s, got %s" % [place_of("round"), overflows])
	# Blood calls Godot, which calls Blood. A trap ends only the inner call.
	var other: Object = ClassDB.instantiate("Mishaps")
	for kind: String in ["assert", "null", "missing node"]:
		var place := place_of(kind)
		check("relayed " + kind, MESSAGES[kind], place if kind != "missing node" else "",
			["Mishaps.make " + place, "Mishaps.begin " + place_of("caller"), "Mishaps.relay " + place_of("relay")],
			mishaps.relay.bind(other, kind))
	other.free()
	# No code of the author's runs, so the best place is the declaration, and not that of a namesake.
	mishaps.namesakes()
	var endless := []
	endless.append(endless)
	for method: String in ["take", "take_a", "take_b", "take_c", "take_in_rule"]:
		check("an argument of " + method, "nested over 100 deep", place_of("declared: " + method), [],
			mishaps.call.bind(method, endless))
	endless.clear()
	var node := Node2D.new()
	check("a property", "expected a Sprite2D, got a Node2D", place_of("declared: struct"), [],
		mishaps.set.bind("picture", node))
	node.free()
	# The error comes on the main thread, after the job's own has gone on.
	mishaps.begin_job()
	while not mishaps.has_meta("job_failed"):
		await process_frame
	check("in a job", MESSAGES["index"], place_of("in a job"), ["go_wrong_in_job " + place_of("in a job")], func() -> void: pass)
	mishaps.free()
	OS.remove_logger(reports)
	if failures == 0:
		print("GDBLOOD_LINES_OK")
	else:
		print("If only the errors before `call in edit` have no lines, this Blood no longer leaves a trap the way ",
			"pkg/gdblood_sys/author_lines_linux.c expects. If none has any, its symbols, `addr2line` or ",
			"scripts/author_lines_table.sh changed.")
	quit(1 if failures > 0 else 0)
