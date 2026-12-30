# That an error while an object's state is read does not keep that state forever, or change what others read.
# godot --headless --path . --script object_memory_test.gd
extends SceneTree

const ENTRIES := 500000  # Of eight bytes each.
const ROUNDS := 100

var _failures := 0


func _initialize() -> void:
	var book := VisitorBook.new()
	await _check("a read", book, func() -> void: book.misread(3))
	await _check("a read on another thread", book, func() -> void:
		var thread := Thread.new()
		thread.start(book.misread.bind(1))
		thread.wait_to_finish()
		await process_frame)
	var shown := ShownVisitorBook.new()
	await _check("`changed`", shown, func() -> void: await process_frame)
	_check_reader(book)
	await _check_plain()
	if _failures == 0:
		print("GDBLOOD_OBJECT_MEMORY_PASS")
	quit(1 if _failures else 0)


func _check_plain() -> void:
	var plain := PlainCounter.new()
	_expect(plain.is_kept_plain(), "PlainCounter must use the plain inline cell path")
	var before := _resident_mib()
	for i in ROUNDS:
		plain.trap_in_read(3)
		plain.bump()
	var thread_plain := PlainCounter.new()
	for i in 20:
		var thread := Thread.new()
		thread.start(thread_plain.trap_in_read.bind(2))
		thread.wait_to_finish()
		thread_plain.bump()
	var board := PlainBoard.new()
	root.add_child(board)
	board.set_trouble_mode(2)
	for i in ROUNDS:
		board.add(1)
		await process_frame
	for i in ROUNDS:
		board.badge = -999
	var simple := PlainSimpleBoard.new()
	root.add_child(simple)
	simple.set_trouble_mode(1)
	for i in ROUNDS:
		simple.add(1)
		await process_frame
	var more := _resident_mib() - before
	print("%d plain errors: %d MiB more" % [ROUNDS, more])
	_expect(more < 20, "plain errors kept %d MiB" % more)
	var before_a: int = plain.get_a()
	var seen: int = plain.read_around(func() -> void:
		plain.trap_in_read(1)
		plain.bump())
	_expect(seen == before_a, "plain read_around saw %d instead of %d" % [seen, before_a])
	_expect(plain.get_a() == before_a + 1, "plain went on after read_around")
	simple.free()
	board.free()
	thread_plain.free()
	plain.free()


func _expect(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		print("GDBLOOD_OBJECT_MEMORY_FAIL: " + message)


func _check(where: String, book: Object, misread: Callable) -> void:
	book.fill(ENTRIES)
	var before := 0
	for i in ROUNDS + 5:
		# The first errors load what finds their lines.
		if i == 5:
			before = _resident_mib()
		await misread.call()
		book.visit()
	var more := _resident_mib() - before
	print("%d errors in %s: %d MiB more" % [ROUNDS, where, more])
	_expect(more < 20, "%d errors in %s keep %d MiB" % [ROUNDS, where, more])


# An error in a call further in ends while a read further out goes on.
func _check_reader(book: VisitorBook) -> void:
	var visits := book.visit()
	var seen := book.read_around(func() -> void:
		book.misread(1)
		book.fill(10)
		book.visit())
	_expect(seen == visits + 7, "a read further out saw %d" % seen)
	_expect(book.visit() == visits + 2, "the object went on")


# Needs Linux.
func _resident_mib() -> int:
	var status := FileAccess.open("/proc/self/status", FileAccess.READ)
	var line := status.get_line()
	while not line.begins_with("VmRSS:"):
		line = status.get_line()
	return line.to_int() / 1024
