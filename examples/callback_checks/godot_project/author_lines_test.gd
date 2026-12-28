extends SceneTree

# Every error has to name the author's line: `-- debug` with a debug build, `-- release` with a release build, which
# only knows it for a trap in the author's own code. Run it after `gdblood build callback_checks --debug` or
# `--release`.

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


const SOURCE := "examples/callback_checks/mishaps.blood"
# What each mistake is reported as. The first four end the call with a trap.
const MESSAGES := {
	"assert": "trap: assertion_failed",
	"index": "trap: bounds_check",
	"field index": "index 9 is outside `Mishaps.names`, which has 2",
	"overflow": "adding to `Mishaps.small` gives more than its type can hold",
	"no object": "`Mishaps.small` used through `Instance.none()`, which is no object",
	"call in edit": "engine call inside `edit`",
	"null": "`Label.set_text` called on a null object",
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


func _initialize() -> void:
	var is_debug := "debug" in OS.get_cmdline_user_args()
	OS.add_logger(reports)
	var mishaps: Object = ClassDB.instantiate("Mishaps")
	root.add_child(mishaps)
	for kind: String in MESSAGES:
		var place := place_of(kind)
		var frames := ["Mishaps.make " + place, "Mishaps.begin " + place_of("caller")] if is_debug else []
		if kind == "missing node" or not is_debug and not kind in ["assert", "index"]:
			place = ""
		check(kind, MESSAGES[kind], place, frames, mishaps.begin.bind(kind))
	check("in a thread", MESSAGES["index"], place_of("index"),
		["Mishaps.make " + place_of("index"), "Mishaps.begin " + place_of("caller")] if is_debug else [],
		func() -> void:
			var thread := Thread.new()
			thread.start(mishaps.begin.bind("index"))
			thread.wait_to_finish())
	# No code of the author's runs, so the best place is the declaration.
	var endless := []
	endless.append(endless)
	check("an argument", "nested over 100 deep", place_of("declared: take") if is_debug else "", [], mishaps.take.bind(endless))
	endless.clear()
	var node := Node2D.new()
	check("a property", "expected a Sprite2D, got a Node2D", place_of("declared: class") if is_debug else "", [],
		mishaps.set.bind("picture", node))
	node.free()
	mishaps.free()
	OS.remove_logger(reports)
	if failures == 0:
		print("GDBLOOD_LINES_OK")
	elif is_debug:
		print("If only the errors before `call in edit` have no lines, this Blood no longer leaves a trap the way ",
			"pkg/gdblood_sys/author_lines_linux.c expects. If none has any, its debug builds or `addr2line` changed.")
	quit(1 if failures > 0 else 0)
