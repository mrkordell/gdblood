# An object that runs out of memory while it is changed must cost no other object anything, and be usable
# again itself. The process needs a limit, and one run each, because a trap leaks what it was working on.
# (ulimit -v 4000000; godot --headless --path . --script storage_trap_test.gd -- push)
# The others are add_while_read, edit_while_read and add_page_to.
extends SceneTree


class ErrorLog extends Logger:
	var errors: PackedStringArray = []

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		# On a slow machine gdblood advises against edits in a loop. That is no error, and memory isn't out yet.
		if error_type != ERROR_TYPE_WARNING:
			errors.append(rationale if rationale else code)

var _failures := 0
var _others: Array[Hoard] = []
var _plain_others: Array[PlainCounter] = []
var _log := ErrorLog.new()


func _initialize() -> void:
	OS.add_logger(_log)
	for i in 40:
		_others.append(Hoard.new())
		_others[i].add(i)
		var p := PlainCounter.new()
		p.set_pair(i)
		_plain_others.append(p)
	var arguments := OS.get_cmdline_user_args()
	var change := arguments[0] if arguments else "push"
	if change == "add_page_to":
		await _check_lost_object()
		_check_plain_oom()
	else:
		_check_kept_object(change)
	_check_others()
	for p in _plain_others:
		p.free()
	OS.remove_logger(_log)
	if _failures == 0:
		print("GDBLOOD_TRAP_PASS: " + change)
	quit(1 if _failures else 0)


# The object gets no memory for its change, and keeps what it had.
func _check_kept_object(change: String) -> void:
	if change == "push":
		_check_dropping()
	# Until a list fits, but not twice.
	var size := 16_000_000
	var full: Hoard
	while size < 2_000_000_000:
		full = Hoard.new()
		full.fill(size)
		_expect(full.get_size() == size, "a list of %d fits" % size)
		full.add(7)
		_log.errors.clear()
		full.call(change)
		if _log.errors:
			break
		_expect(full.get_size() == size + int(change == "push"), "a change that fits is made")
		size = size * 5 / 4
	_expect(size < 2_000_000_000, "memory runs out; set a limit")
	_expect(not _log.errors[0].contains("back to their defaults"), "nothing says that values were lost: " + _log.errors[0])

	var seen: Array[int] = [-1]
	# There may be no memory left for a new thread.
	WorkerThreadPool.wait_for_task_completion(
			WorkerThreadPool.add_task(func() -> void: seen[0] = full.get_count()))
	_expect(seen[0] == 7 and full.get_size() == size, "the object keeps its values")
	# A trap in `read` never gives back what it was reading. So each later change makes a copy, for which there
	# is no memory here.
	if change == "push":
		_expect(full.add(1) == 8, "the object can still change")


# A map gets its memory during the change, so the object loses its values. The error has to name it, and not only
# the one whose edit was running.
func _check_lost_object() -> void:
	const PAGES := 1_000_000
	var editing := Hoard.new()
	var other := Hoard.new()
	other.add_pages(PAGES)
	other.add(7)
	var ballast: Array[Hoard] = []
	var size := 32_000_000
	while size >= 2_000_000:
		var part := Hoard.new()
		_log.errors.clear()
		part.fill(size)
		if _log.errors:
			size /= 2
		else:
			ballast.append(part)
	_log.errors.clear()
	other.count_later(100)
	var page := PAGES
	while not _log.errors and page < PAGES * 4:
		editing.add_page_to(other, page)
		page += 1
	ballast.clear()
	_expect(_log.errors.size() == 1, "one error: %s" % _log.errors)
	var text := _log.errors[0] if _log.errors else ""
	_expect(text.contains("back to their defaults: Hoard#%d" % other.get_instance_id()), "the error names the object: " + text)
	_expect(text.contains("keeps the values from before it: Hoard#%d" % editing.get_instance_id()), "and the edit: " + text)
	_expect(editing.get_count() == page - PAGES - 1, "the edit that failed is undone")
	_expect(other.count_pages() == 0, "the other object has its defaults")
	# Its job went with the field, so nobody hears of it.
	await create_timer(1.0).timeout
	_expect(other.get_count() == 0 and other.add(1) == 1, "and works")


func _expect(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		print("GDBLOOD_TRAP_FAIL: " + message)


func _check_others() -> void:
	var begin := Time.get_ticks_msec()
	var kept := true
	for i in _others.size():
		kept = kept and _others[i].add(0) == i
		kept = kept and _plain_others[i].get_a() == i and _plain_others[i].check_invariant()
	_expect(kept, "other objects keep their values")
	for i in 3:
		var made := Hoard.new()
		_expect(made and made.add(1) == 1, "there can be new objects")
		var made_plain := PlainCounter.new()
		_expect(made_plain and made_plain.bump() == 1, "there can be new plain objects")
		made_plain.free()
	# A box that a trap left open holds up each call for five seconds.
	_expect(Time.get_ticks_msec() - begin < 4000, "nobody waits for the object")


# A plain object being edited when memory runs out keeps its values (edit) or resets to defaults (edit_in_place),
# and does not leave its box open.
func _check_plain_oom() -> void:
	for in_place: bool in [false, true]:
		var plain := PlainCounter.new()
		plain.set_pair(5)
		var other := Hoard.new()
		other.add_pages(1_000_000)
		var ballast: Array[Hoard] = []
		var size := 32_000_000
		while size >= 2_000_000:
			var part := Hoard.new()
			_log.errors.clear()
			part.fill(size)
			if _log.errors:
				size /= 2
			else:
				ballast.append(part)
		_log.errors.clear()
		var page := 1_000_000
		while not _log.errors and page < 4_000_000:
			plain.edit_and_add_page(other, page, in_place)
			page += 1
		ballast.clear()
		_expect(_log.errors.size() == 1, "plain OOM (in_place=%s) one error: %s" % [in_place, _log.errors])
		var text := _log.errors[0] if _log.errors else ""
		if in_place:
			_expect(text.contains("back to their defaults: PlainCounter#%d" % plain.get_instance_id()),
				"plain OOM in_place names plain: " + text)
			_expect(plain.get_a() == 0 and plain.get_b() == 0 and plain.bump() == 1,
				"plain OOM in_place restored defaults and works")
		else:
			_expect(text.contains("keeps the values from before it: PlainCounter#%d" % plain.get_instance_id()),
				"plain OOM edit names plain: " + text)
			var expected_a := 5 + (page - 1_000_000 - 1)
			_expect(plain.get_a() == expected_a and plain.get_b() == -expected_a and plain.bump() == expected_a + 1,
				"plain OOM edit kept values (%d) and works" % plain.get_a())
		plain.free()


# Dropping a value can run deep, which is no business of the box either.
func _check_dropping() -> void:
	var chained := Hoard.new()
	chained.fill_chain(1_000_000)
	chained.drop_chain()
	_expect(chained.add(2) == 2, "an object can drop a long chain")
