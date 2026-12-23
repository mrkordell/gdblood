# Rebuilds a list of 200 rows again and again, each time from the handler of one of its own buttons,
# and checks that the right row was named and that nothing is left over.
# godot --headless --path . --script row_list_test.gd [-- <rebuilds>]
extends SceneTree

const ROWS := 200
const WARM_UP := 20


func _initialize() -> void:
	var arguments := OS.get_cmdline_user_args()
	var rebuilds := int(arguments[0]) if arguments else 50
	var random := RandomNumberGenerator.new()
	random.seed = 7
	var list := RowList.new()
	root.add_child(list)
	list.fill(ROWS)
	var order: Array[int] = []
	for row in ROWS:
		order.append(row * 10)

	var objects := 0.0
	var memory := 0.0
	var growth: Array[float] = []
	for i in WARM_UP + rebuilds:
		if i == WARM_UP:
			objects = Performance.get_monitor(Performance.OBJECT_COUNT)
			growth.clear()
		var now := Performance.get_monitor(Performance.MEMORY_STATIC)
		growth.append(now - memory)
		memory = now
		var at := random.randi_range(0, ROWS - 1)
		var row := order[at]
		var wanted := ""
		match random.randi_range(1, 3):
			1:
				wanted = "move %d up" % row
				_press(list, at, 1)
				if at > 0:
					order[at] = order[at - 1]
					order[at - 1] = row
			2:
				wanted = "move %d down" % row
				_press(list, at, 2)
				if at < ROWS - 1:
					order[at] = order[at + 1]
					order[at + 1] = row
			3:
				wanted = "cut %d" % row
				_press(list, at, 3)
				order.remove_at(at)
				order.append(row)
		var heard: PackedStringArray = list.take_heard()
		if heard != PackedStringArray([wanted]):
			_fail("rebuild %d: heard %s, not %s" % [i, heard, wanted])
			return
		await process_frame
		if list.get_child_count() != ROWS:
			_fail("rebuild %d: %d rows" % [i, list.get_child_count()])
			return
		for index in ROWS:
			var shown: String = (list.get_child(index).get_child(0) as LineEdit).text
			if shown != "row %d" % order[index]:
				_fail("rebuild %d: place %d shows %s" % [i, index, shown])
				return

	# Godot doubles a table of its own now and then, also for a list written in GDScript, so the total
	# says little. A leak would add to every rebuild: one byte for each button is 600.
	growth.sort()
	var typical := growth[growth.size() / 2]
	var more_objects := Performance.get_monitor(Performance.OBJECT_COUNT) - objects
	if more_objects > 10 or typical > 300:
		_fail("%d more objects, and typically %d more bytes for each rebuild" % [more_objects, typical])
		return
	print("GDBLOOD_ROWS_PASS: %d rebuilds of %d rows, %+d objects, typically %+d bytes for each rebuild"
			% [rebuilds, ROWS, more_objects, typical])
	list.free()
	quit()


func _press(list: RowList, row: int, button: int) -> void:
	(list.get_child(row).get_child(button) as Button).pressed.emit()


func _fail(message: String) -> void:
	push_error("GDBLOOD_ROWS_FAIL: " + message)
	quit(1)
