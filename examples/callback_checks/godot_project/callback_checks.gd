extends Control

# Godot calls Blood objects back while they are calling Godot, trapping, or being freed.
# Every call has to arrive, and every mistake has to be reported once without a crash.
# Each error this scene expects is taken from the log; any other one fails it.

class ErrorLog extends Logger:
	var _lock := Mutex.new()
	var _messages: PackedStringArray = []

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		if error_type == ERROR_TYPE_WARNING:
			return
		_lock.lock()
		_messages.append(rationale if rationale else code)
		_lock.unlock()

	func take() -> PackedStringArray:
		_lock.lock()
		var taken := _messages
		_messages = []
		_lock.unlock()
		return taken


class CallingChild extends Control:
	func _ready() -> void:
		get_parent().on_event("child_ready")

	func _notification(what: int) -> void:
		if what == 1234:
			get_parent().on_event("poked")
			get_parent().measure()


class TrapSetter extends Node:
	var target: StressNode

	func _notification(what: int) -> void:
		if what == 1234:
			target.trap_outside()


class Killer extends Node:
	var target: StressNode

	func _notification(what: int) -> void:
		if what == 1234:
			target.free()


class Witness extends Node:
	var freed_counts: Array[int] = []

	func on_freed(count: int) -> void:
		freed_counts.append(count)


var _log := ErrorLog.new()
var _failures := 0
var _passed := 0


func _expect(condition: bool, message: String) -> void:
	if condition:
		_passed += 1
	else:
		_failures += 1
		print("GDBLOOD_CALLBACKS_FAIL: ", message)


func _expect_errors(fragments: Array[String], during: String) -> void:
	var errors := _log.take()
	var matches := errors.size() == fragments.size()
	for i in fragments.size():
		matches = matches and errors[i].contains(fragments[i])
	_expect(matches, "%s: expected errors %s, got %s" % [during, fragments, errors])


func _expect_seen(dial: Dial, wanted: Array[String], during: String) -> void:
	var seen: PackedStringArray = dial.take_seen()
	for event in wanted:
		_expect(event in seen, "%s: %s did not reach the dial, only %s" % [during, event, seen])
	_expect_errors([], during)


func _ready() -> void:
	OS.add_logger(_log)
	await _check_dial()
	_check_knob()
	_check_traps()
	_check_freeing()
	_check_notifications()
	_check_conversions()
	await _check_resources()
	_check_missing_objects()
	_check_switchboard()
	_check_threads()
	_expect_errors([], "the whole run")
	OS.remove_logger(_log)
	if _failures == 0:
		print("GDBLOOD_CALLBACKS_PASS: %d checks" % _passed)
	get_tree().quit(1 if _failures > 0 else 0)


func _check_dial() -> void:
	var dial := Dial.new()
	var slider := HSlider.new()
	slider.max_value = 100.0
	add_child(slider)
	slider.value_changed.connect(dial.on_level)
	dial.bind(slider, CallingChild.new())

	add_child(dial)
	_expect_seen(dial, ["ready", "child_ready"], "_ready adds a child that calls its parent")
	dial.resized.connect(dial.on_event.bind("resized"))
	dial.visibility_changed.connect(dial.on_event.bind("visibility"))
	dial.renamed.connect(dial.on_event.bind("renamed"))

	dial.set_level(7.0)
	_expect_seen(dial, ["level 7.0"], "setting a slider connected to the dial")
	dial.grow()
	_expect_seen(dial, ["resized"], "resizing itself")
	var minimum: Vector2 = dial.measure_again()
	_expect(minimum == Vector2(47, 20), "_get_minimum_size gave %s" % minimum)
	_expect_seen(dial, ["minimum_size"], "measuring itself")
	_expect(dial.get_tooltip(Vector2(5, 0)) == "level 7.0 at 5.0", "_get_tooltip gave " + dial.get_tooltip(Vector2(5, 0)))
	dial.conceal()
	_expect_seen(dial, ["visibility"], "hiding itself")
	dial.show()
	dial.rename()
	_expect_seen(dial, ["renamed"], "renaming itself")
	dial.poke_child()
	_expect_seen(dial, ["poked"], "a child that calls back")

	# The mistake the closures exist to prevent: the edit survives, the call back does not.
	dial.poke_child_inside_edit()
	_expect_errors([
		"engine call inside `read` or `edit`",
		"closure is still running further up",
		"closure is still running further up",
	], "an engine call inside edit")
	_expect_seen(dial, ["edit_finished"], "an engine call inside edit")

	dial.redraw()
	await get_tree().process_frame
	await get_tree().process_frame
	_expect_seen(dial, ["draw"], "redrawing")
	dial.free()
	slider.free()


func _check_knob() -> void:
	var knob := Knob.new()
	add_child(knob)
	knob.toggle_mode = true
	knob.switch_on()
	_expect(knob.get_toggles() == 1, "_toggled ran %d times" % knob.get_toggles())
	knob.free()


func _check_traps() -> void:
	var node := StressNode.new()
	node.fill(10)
	var order: Array[String] = []
	node.pinged.connect(func(_count: int, sender: Object, at: Vector2) -> void:
		order.append("handler %s %s %d" % [sender == node, at, node.bump()]))
	order.append("before")
	node.ping(Vector2.ONE)
	order.append("after")
	_expect(order == ["before", "handler true (1.0, 1.0) 1", "after"], "signal order was %s" % [order])
	_expect_errors([], "a handler that calls the sender")

	_expect(node.trap_outside() == 0 and node.number_at(1) == 1, "a trap outside a closure lost the state")
	_expect_errors(["out of bounds"], "a trap outside a closure")
	var setter := TrapSetter.new()
	setter.target = node
	_expect(node.poke_then_count(setter) == 10, "an inner trap ended the outer call")
	_expect_errors(["out of bounds"], "an inner trap")
	setter.free()

	_expect(node.trap_in_edit() == 0, "a trap did not return zero")
	_expect_errors(["out of bounds"], "a trap inside edit")
	_expect(node.bump() == 0, "a lost state still counts")
	_expect_errors(["lost this object's state"], "using a lost state")
	node.free()
	_expect_errors([], "freeing an object without its state")


func _check_freeing() -> void:
	var node := StressNode.new()
	node.fill(3)
	_expect(node.free_self() == 3 and not is_instance_valid(node), "free_self")
	_expect_errors([], "free_self")

	node = StressNode.new()
	node.fill(3)
	_expect(node.free_self_in_edit() == 3 and not is_instance_valid(node), "free_self_in_edit")
	# Its `_notification` hears NOTIFICATION_PREDELETE while the state is still out.
	_expect_errors(["closure is still running further up"], "free_self_in_edit")

	node = StressNode.new()
	_expect(node.free_then_read() == 0 and not is_instance_valid(node), "free_then_read")
	_expect_errors(["the object has been freed"], "free_then_read")

	node = StressNode.new()
	var killer := Killer.new()
	killer.target = node
	_expect(node.poke_then_count(killer) == 0 and not is_instance_valid(node), "a handler frees the object")
	_expect_errors(["the object has been freed"], "a handler frees the object")
	killer.free()


func _check_notifications() -> void:
	var dial := Dial.new()
	var created: PackedStringArray = dial.take_seen()
	_expect("notification %d" % NOTIFICATION_POSTINITIALIZE in created, "creation sent %s" % created)
	add_child(dial)
	dial.take_seen()
	dial.notification(1234)
	_expect(dial.take_seen() == PackedStringArray(["notification 1234", "notification 1235"]),
		"a notification sent from a notification is out of order")
	dial.theme_type_variation = &"Other"
	_expect_seen(dial, ["notification %d" % NOTIFICATION_THEME_CHANGED], "changing the theme")
	remove_child(dial)
	_expect_seen(dial, ["notification %d" % NOTIFICATION_EXIT_TREE], "leaving the tree")
	dial.free()

	var witness := Witness.new()
	var node := StressNode.new()
	node.fill(4)
	node.tell_when_freed(witness)
	node.free()
	_expect(witness.freed_counts == [4], "NOTIFICATION_PREDELETE told %s" % [witness.freed_counts])
	witness.free()
	_expect_errors([], "notifications")


func _check_conversions() -> void:
	var node := StressNode.new()
	var untyped: Variant = node
	node.fill(6)
	_expect(untyped.number_at(5.0) == 5 and untyped.number_at(true) == 1, "numbers do not convert")
	_expect(untyped.mix(1, 1, Color.RED) == Color(1, 1, 0, 1), "mix gave %s" % untyped.mix(1, 1, Color.RED))
	_expect(untyped.join(PackedStringArray(["a", "b"]), &"-") == "a-b", "packed strings do not cross")
	_expect(untyped.join(["a", "b"], "+") == "a+b", "an Array does not convert to a PackedStringArray")
	_expect(node.join(PackedStringArray(["a", "b"]), "+") == "a+b", "a typed call lost its array")
	_expect(node.shift(Rect2(1, 2, 3, 4)) == Rect2(2, 2, 3, 4), "a typed Rect2 changed on the way")
	_expect(untyped.shift(Rect2i(1, 2, 3, 4)) == Rect2(2, 2, 3, 4), "a Rect2i does not convert to a Rect2")
	_expect(node.same_object(null) == null and node.same_object(self) == self, "objects changed on the way")
	# GDScript only takes its typed path here because the call has no object arguments.
	var shared := StyleBoxFlat.new()
	node.tell_when_freed(shared)
	var same: Object = node.get_witness()
	_expect(same == shared, "a typed call returned another object")
	same = null
	_expect(is_instance_valid(shared) and shared.get_reference_count() == 1, "a typed call took a reference from its result")
	node.tell_when_freed(null)
	node.tags = PackedStringArray(["x", "y"])
	_expect(node.tags == PackedStringArray(["x", "y"]), "tags are %s" % node.tags)
	_expect(node.level == 1 and node.tint == Color(1, 0.5, 0.25), "exported defaults are wrong")
	node.free()
	_expect_errors([], "conversions")


func _check_resources() -> void:
	var texture := CheckerTexture.new()
	_expect(texture.get_size() == Vector2(2, 1) and texture.has_alpha(), "the texture has size %s" % texture.get_size())
	var image := texture.get_image()
	_expect(image != null and image.get_pixel(0, 0) == Color.RED, "_get_image gave %s" % image)
	_expect(image != null and image.get_reference_count() == 1, "_get_image leaked a reference")

	draw.connect(func() -> void:
		draw_texture_rect_region(texture, Rect2(1, 2, 3, 4), Rect2(5, 6, 7, 8), Color.BLUE, true, false))
	queue_redraw()
	await get_tree().process_frame
	await get_tree().process_frame
	_expect(texture.get_drawn() == [get_canvas_item(), Rect2(1, 2, 3, 4), Rect2(5, 6, 7, 8), Color.BLUE, true, false],
		"_draw_rect_region got %s" % [texture.get_drawn()])

	var mesh := SingleSurfaceMesh.new()
	var arrays := mesh.surface_get_arrays(0)
	_expect(arrays == [PackedVector3Array([Vector3(1, 2, 3)]), null], "_surface_get_arrays gave %s" % [arrays])
	_expect(mesh.get_aabb() == AABB(Vector3(1, 2, 3), Vector3(4, 5, 6)), "_get_aabb gave %s" % mesh.get_aabb())
	var material := ShaderMaterial.new()
	mesh.surface_set_material(0, material)
	_expect(mesh.get_material_id() == material.get_instance_id(), "_surface_set_material got another object")
	mesh.surface_set_material(0, null)
	_expect(mesh.get_material_id() == 0, "_surface_set_material did not get null")
	_expect(mesh.surface_get_material(0) == null, "_surface_get_material did not give null")
	_expect(material.get_reference_count() == 1, "the material has %d references" % material.get_reference_count())
	_expect_errors([], "resources")


func _check_missing_objects() -> void:
	var node := StressNode.new()
	var found: PackedStringArray = node.lookups_that_found_something()
	_expect(found.is_empty(), "lookups that should be empty: %s" % found)
	_expect_errors(["null object", "null object", "NoSuchClass"], "looking for missing objects")
	node.free()


func _check_threads() -> void:
	var node := StressNode.new()
	var threads: Array[Thread] = []
	for i in 4:
		var thread := Thread.new()
		thread.start(func() -> void:
			for j in 20000:
				node.bump())
		threads.append(thread)
	for thread in threads:
		thread.wait_to_finish()
	_expect(node.bump() == 80001, "four threads counted %d" % (node.bump() - 2))
	node.free()
	_expect_errors([], "threads")


func _expect_noted(board: Switchboard, wanted: Array[String]) -> void:
	var seen: Array = Array(board.take_seen())
	_expect(seen == wanted, "the board noted %s, not %s" % [seen, wanted])


func _check_switchboard() -> void:
	var board := Switchboard.new()
	add_child(board)
	_expect_errors([], "building a board with inherited methods")
	_expect(board.get_child_count() == 4, "the board has %d children" % board.get_child_count())

	board.get_node("Press").pressed.emit()
	board.get_node("Field").text_changed.emit("abc")
	board.get_node("Table").columns = 2
	var item: TreeItem = board.get_node("Table").create_item()
	item.set_text(1, "Ada")
	board.get_node("Table").button_clicked.emit(item, 1, 7, MOUSE_BUTTON_RIGHT)
	_expect_noted(board, ["pressed", "typed abc", "cell Ada 7 2"])

	# The board calls the lamp, which calls the board and then emits a signal the board handles.
	_expect(board.toggle_lamp() == 1, "toggle_lamp did not return the lamp's count")
	_expect_noted(board, ["called 1", "signal true 1 0.5 lamp 2.0 Lamp"])
	var lamp: Lamp = board.get_child(3)
	_expect(lamp.toggle() == 2 and board.lamp_times(lamp) == 2, "the lamp has two states")
	_expect_noted(board, ["called 2", "signal false 2 0.5 lamp 2.0 Lamp"])
	_expect_errors([], "typed calls between Blood objects")

	# Inside `edit` the board's own state is out, but the lamp's is not.
	_expect(board.read_lamp_in_edit() == 2, "reading another object inside `edit` failed")
	_expect_errors([], "reading another object inside `edit`")
	board.toggle_lamp_in_edit()
	_expect_errors(["`read` or `edit` closure is still running"], "calling back into an object inside its `edit`")

	# A failed assert ends the method that made the call too, and leaves both objects usable.
	var after := Switchboard.new()
	add_child(after)
	after.fail_in_lamp()
	_expect_errors(["assert"], "a failing typed call")
	_expect(after.toggle_lamp() == 1, "the board did not survive a failing typed call")

	after.use_no_lamp()
	_expect_errors(["`Instance.none()` is no object"], "calling no object")
	after.free_lamp()
	_expect_errors(["the object has been freed"], "calling a freed object")
	after.toggle_lamp()
	_expect_errors(["the object has been freed"], "calling an object freed earlier")
	_expect(after.lamp_times(after) == -1 and after.lamp_times(null) == -1, "`downcast` found a lamp that is none")
	_expect(after.lamp_times(self) == -1, "`downcast` found a lamp in a GDScript object")

	after.connect_unlisted()
	_expect_errors(["cannot connect it to `Button.pressed`: `Switchboard` has no method `never_listed`"], "connecting an unlisted handler")
	_expect(after.connect_misspelled() == ERR_METHOD_NOT_FOUND, "a misspelled method was connected")
	_expect_errors(["cannot connect it to `Button.pressed`: `Switchboard` has no method `presed`"], "connecting a misspelled method")

	_expect(after.cook() == 8, "a counted Blood object lost its state")
	after.cook_uncounted()
	_expect_errors(["create it with `Instance.new_counted`"], "creating a counted object without its reference")
	_expect(after.sum(1, 2, 3, 4, 5, 6, 7, 8) == 36, "a method with eight arguments")

	# Godot would pass any object; Blood takes only the declared class.
	var button := Button.new()
	button.text = "here"
	_expect(after.text_of(button) == "here" and after.text_of(null) == "none", "an engine class as an argument")
	var untyped: Variant = after
	_expect_errors([], "an engine class as an argument")
	after.set("partner", button)
	_expect(after.partner == null, "a property took an object of the wrong class")
	_log.take()
	button.free()
	untyped.callv("text_of", [self])
	_expect(_log.take().size() == 1, "an argument of the wrong class was not refused")

	after.free()
	board.free()
	_expect_errors([], "freeing the boards")

	# A few objects stay in Godot's own caches; a leak would grow with every round.
	var live := Performance.get_monitor(Performance.OBJECT_COUNT)
	for i in 100:
		var used := Switchboard.new()
		add_child(used)
		used.toggle_lamp()
		used.cook()
		used.free()
	var left := Performance.get_monitor(Performance.OBJECT_COUNT) - live
	_expect(left < 10, "100 rounds left %d objects" % left)
