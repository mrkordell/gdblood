# Writes and reads whole text files, also where that has to fail.
# godot --headless --path . --script text_files_test.gd
# With `-- full`, no file can grow over 64 KiB, which fails in the middle of a file as a full disk does:
# (trap '' XFSZ; ulimit -f 64; godot --headless --path . --script text_files_test.gd -- full)
extends SceneTree

const FOLDER := "user://text_files_test"
const PATH := FOLDER + "/save.json"

var files: Object = ClassDB.instantiate("TextFiles")
var failures := 0
var errors := ErrorLog.new()


class ErrorLog extends Logger:
	var _lines := PackedStringArray()
	var _mutex := Mutex.new()

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, _error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		_mutex.lock()
		_lines.append(code + rationale)
		_mutex.unlock()

	func take() -> PackedStringArray:
		_mutex.lock()
		var taken := _lines.duplicate()
		_lines.clear()
		_mutex.unlock()
		return taken


func _initialize() -> void:
	# An error in this script ends it here, and has to count as a failure.
	quit(1)
	OS.add_logger(errors)
	_empty_folder()
	DirAccess.make_dir_recursive_absolute(FOLDER)
	if "full" in OS.get_cmdline_user_args():
		_check_full_disk()
	else:
		_check_texts()
		_check_what_cannot_be_written()
		_check_what_cannot_be_read()
		_check_threads()
		_check_left_over()
	_empty_folder()
	DirAccess.remove_absolute(FOLDER)
	OS.remove_logger(errors)
	if failures == 0:
		print("TEXT_FILES_PASS")
	quit(1 if failures else 0)


func _expect(condition: bool, message: String) -> void:
	if not condition:
		failures += 1
		printerr("TEXT_FILES_FAIL: " + message)


func _expect_error(fragment: String, during: String) -> void:
	var taken := errors.take()
	_expect(taken.size() == 1 and fragment in taken[0], "%s: expected one error with '%s', got %s" % [during, fragment, taken])


func _empty_folder() -> void:
	if DirAccess.dir_exists_absolute(FOLDER):
		for file in DirAccess.get_files_at(FOLDER):
			DirAccess.remove_absolute(FOLDER.path_join(file))


func _check_texts() -> void:
	_expect(files.load(PATH) == null, "a missing file gave a text")
	for text: String in ["{\"best\":3}", "", "é 漢字 🎲\r\n\ttwo\n", "x".repeat(300000), "short again"]:
		_expect(files.store(PATH, text), "could not write %d characters" % text.length())
		_expect(files.load(PATH) == text, "%d characters came back different" % text.length())
		_expect(FileAccess.get_file_as_string(PATH) == text, "Godot reads %d characters differently" % text.length())
	_expect(DirAccess.get_files_at(FOLDER) == PackedStringArray(["save.json"]), "files left: %s" % DirAccess.get_files_at(FOLDER))
	_expect(errors.take().is_empty(), "an error for files in order")


func _check_what_cannot_be_written() -> void:
	_expect(not files.store(FOLDER + "/none/save.json", "new"), "wrote into a folder that is not there")
	_expect_error("there is no folder `%s/none`" % FOLDER, "missing folder")
	DirAccess.make_dir_absolute(FOLDER + "/taken")
	_expect(not files.store(FOLDER + "/taken", "new"), "wrote over a folder")
	_expect(errors.take().size() > 0 and DirAccess.dir_exists_absolute(FOLDER + "/taken"), "a folder with the file's name")
	DirAccess.remove_absolute(FOLDER + "/taken")
	_expect(DirAccess.get_files_at(FOLDER) == PackedStringArray(["save.json"]), "files left: %s" % DirAccess.get_files_at(FOLDER))


func _check_what_cannot_be_read() -> void:
	_store(PackedByteArray([0xEF, 0xBB, 0xBF, 0x41]))
	_expect(files.load(PATH) == "A", "the mark at the start was not left out")
	_store(PackedByteArray([0x41, 0xFF, 0x42]))
	_expect(files.load(PATH) == PackedStringArray(["it is not text in UTF-8"]), "bytes that are no text gave %s" % [files.load(PATH)])
	errors.take()
	files.load(PATH)
	_expect_error("not text in UTF-8", "bytes that are no text")
	_expect(files.load(FOLDER) is PackedStringArray, "a folder passed for a missing file")
	_expect_error("cannot read `%s`" % FOLDER, "reading a folder")


func _store(bytes: PackedByteArray) -> void:
	var file := FileAccess.open(PATH, FileAccess.WRITE)
	file.store_buffer(bytes)
	file.close()


# Whichever thread is last, the file has to be one of the texts as a whole.
func _check_threads() -> void:
	var results := []
	results.resize(200)
	var write := func(i: int) -> void:
		var writer: Object = ClassDB.instantiate("TextFiles")
		results[i] = writer.store(PATH, String.chr(65 + i % 26).repeat(20000 + i))
	WorkerThreadPool.wait_for_group_task_completion(WorkerThreadPool.add_group_task(write, 200, 8))
	_expect(results.count(true) == 200, "%d of 200 were written by threads" % results.count(true))
	var text: String = files.load(PATH)
	_expect(text.length() >= 20000 and text == text[0].repeat(text.length()), "two threads wrote into one file")
	_expect(DirAccess.get_files_at(FOLDER) == PackedStringArray(["save.json"]), "files left: %s" % DirAccess.get_files_at(FOLDER))


# What a killed game left goes with the next write. What a running one is writing stays.
func _check_left_over() -> void:
	var ended := OS.create_process("true", [])
	while DirAccess.dir_exists_absolute("/proc/%d" % ended) and OS.is_process_running(ended):
		OS.delay_msec(10)
	var kept := PackedStringArray(["save.json", "save.json.1-1.new", "save.json.%d-0.new" % OS.get_process_id(), "save.json.new"])
	for file in ["save.json.%d-1.new" % ended] + Array(kept.slice(1)):
		FileAccess.open(FOLDER.path_join(file), FileAccess.WRITE).close()
	_expect(files.store(PATH, "after"), "could not write beside what was left over")
	var found := DirAccess.get_files_at(FOLDER)
	found.sort()
	kept.sort()
	_expect(found == kept, "left over: %s, and not %s" % [found, kept])


func _check_full_disk() -> void:
	_expect(files.store(PATH, "old"), "could not write a small file")
	# Of the first, the last 100 bytes fail only when the file is closed, where Godot reports nothing.
	for length: int in [65536 + 100, 200000]:
		_expect(not files.store(PATH, "x".repeat(length)), "%d bytes were written into 64 KiB" % length)
		_expect_error("not all of it could be stored", "%d bytes" % length)
		_expect(files.load(PATH) == "old", "the old file is gone")
	_expect(DirAccess.get_files_at(FOLDER) == PackedStringArray(["save.json"]), "files left: %s" % DirAccess.get_files_at(FOLDER))
