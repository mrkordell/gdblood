extends Control

# Verifies the Blood panel through the same input path a player uses, then the bindings below it.
# `-- --screenshot=<path.png>` saves the finished panel instead of quitting straight away.

const LEAK_ROUNDS := 2000

var _counts: Array[int] = []
var _failures := 0


func _expect(condition: bool, message: String) -> void:
	if not condition:
		printerr("GDBLOOD_VERIFY_FAIL: ", message)
		_failures += 1


func _ready() -> void:
	await _verify_panel()
	_verify_variants()
	await _verify_ownership()
	if _failures == 0:
		print("GDBLOOD_VERIFY_PASS: counts=%s" % [_counts])
	get_tree().quit(1 if _failures > 0 else 0)


func _click(control: Control, local_position: Vector2) -> void:
	for pressed in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = MOUSE_BUTTON_LEFT
		event.pressed = pressed
		event.position = control.get_global_transform() * local_position
		event.global_position = event.position
		get_viewport().push_input(event)


# Headless Godot never hovers a button, and a button ignores clicks it was not hovered for.
func _press(button: Button) -> void:
	if DisplayServer.get_name() != "headless":
		var motion := InputEventMouseMotion.new()
		motion.position = button.get_global_rect().get_center()
		motion.global_position = motion.position
		get_viewport().push_input(motion)
		_click(button, button.size / 2.0)
		return
	button.grab_focus()
	for pressed in [true, false]:
		var event := InputEventKey.new()
		event.keycode = KEY_ENTER
		event.pressed = pressed
		get_viewport().push_input(event)


func _verify_panel() -> void:
	var panel: Control = $CounterPanel
	var title: Label = panel.find_child("Title", true, false)
	var button: Button = panel.find_child("AddButton", true, false)
	var count_label: Label = panel.find_child("CountLabel", true, false)
	var meter: Control = panel.find_child("Meter", true, false)
	for node in [title, button, count_label, meter]:
		if node == null:
			_expect(false, "the panel is missing a child")
			return
	panel.connect("count_changed", func(count: int) -> void: _counts.append(count))
	await get_tree().process_frame
	await get_tree().process_frame

	_expect(title.text == "Built in Blood", "title text is %s" % title.text)
	_expect(title.get_theme_font_size("font_size") == 28, "title font size override is missing")
	_expect(meter.is_class("CounterMeter"), "meter is a %s" % meter.get_class())
	_expect(meter.get_combined_minimum_size() == Vector2(320, 48),
		"_get_minimum_size gave %s" % meter.get_combined_minimum_size())
	_expect(meter.size.x >= 320.0 and panel.size.x > meter.size.x, "containers did not lay out the meter")
	_expect(button.get_theme_stylebox("normal") is StyleBoxFlat, "button style override is missing")
	_expect(count_label.text == "0 of 10", "count label starts as %s" % count_label.text)
	_expect(panel.get_theme_default_font() != null, "the panel has no theme")

	for i in 3:
		_press(button)
	_expect(panel.call("get_count") == 3, "three presses counted %s" % panel.call("get_count"))
	_click(meter, Vector2(meter.size.x * 0.65, 10.0))
	_expect(panel.call("get_count") == 7, "clicking segment 7 counted %s" % panel.call("get_count"))
	_expect(count_label.text == "7 of 10", "count label shows %s" % count_label.text)
	_expect(_counts == [1, 2, 3, 7], "count_changed sent %s" % [_counts])

	await get_tree().create_timer(0.4).timeout
	_expect(is_equal_approx(meter.get("fill"), 7.0), "the tween left fill at %s" % meter.get("fill"))
	# Headless Godot still runs _draw; it only skips the pixels.
	_expect(meter.call("get_draw_count") > 1, "_draw ran %s times" % meter.call("get_draw_count"))
	await _save_screenshot()


func _save_screenshot() -> void:
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--screenshot="):
			await RenderingServer.frame_post_draw
			var path := argument.trim_prefix("--screenshot=")
			_expect(get_viewport().get_texture().get_image().save_png(path) == OK, "could not save " + path)


func _sample_values() -> Array:
	var typed: Array[Vector2i] = [Vector2i(1, 2)]
	return [
		null, true, -7, 2.5, "text ünï", &"name", ^"Path/To:prop",
		Vector2(1, 2), Vector2i(-1, 2), Rect2(1, 2, 3, 4), Rect2i(1, 2, 3, 4),
		Vector3(1, 2, 3), Vector3i(1, -2, 3), Transform2D(0.5, Vector2(3, 4)),
		Vector4(1, 2, 3, 4), Vector4i(1, 2, 3, -4), Plane(0, 1, 0, 5),
		Quaternion(0, 0.6, 0, 0.8), AABB(Vector3(1, 2, 3), Vector3(4, 5, 6)),
		Basis(Vector3(1, 2, 3).normalized(), 0.5), Transform3D(Basis(Vector3.UP, 0.5), Vector3(1, 2, 3)),
		Projection(Vector4(1, 2, 3, 4), Vector4(5, 6, 7, 8), Vector4(9, 10, 11, 12), Vector4(13, 14, 15, 16)),
		Color(0.1, 0.2, 0.3, 0.4), get_viewport().get_viewport_rid(), self, _sample_values,
		_click.bind(1, "two"), tree_entered,
		{"a": 1, 2: [3, {"nested": Vector2(4, 5)}]}, {}, [1, "two", [3.0]], [], typed,
		PackedByteArray([1, 2, 255]), PackedInt32Array([1, -2]), PackedInt64Array([1 << 40, -2]),
		PackedFloat32Array([0.5, 1.5]), PackedFloat64Array([0.1, 0.2]), PackedStringArray(["a", "ü", ""]),
		PackedVector2Array([Vector2(1, 2), Vector2(3, 4)]), PackedVector3Array([Vector3(1, 2, 3)]),
		PackedColorArray([Color.RED, Color(0, 0, 1, 0.5)]), PackedVector4Array([Vector4(1, 2, 3, 4)]),
		PackedByteArray(), PackedStringArray(), PackedVector2Array(),
	]


func _verify_variants() -> void:
	var checks: Object = ClassDB.instantiate("BindingChecks")
	var seen := {}
	for value in _sample_values():
		var returned: Variant = checks.call("echo", value)
		seen[typeof(value)] = true
		_expect(typeof(returned) == typeof(value) and returned == value,
			"%s came back as %s (%s)" % [var_to_str(value), var_to_str(returned), type_string(typeof(returned))])
	_expect(seen.size() == TYPE_MAX, "samples cover %d of %d Variant types" % [seen.size(), TYPE_MAX])
	var node := Node3D.new()
	node.rotation = Vector3(0.3, 0.7, 0.1)
	var basis := node.basis
	_expect(checks.call("basis_row_x", node).is_equal_approx(Vector3(basis.x.x, basis.y.x, basis.z.x)),
		"Basis rows and columns are swapped")
	node.free()
	checks.free()


func _verify_ownership() -> void:
	var checks: Object = ClassDB.instantiate("BindingChecks")
	_expect(not is_instance_id_valid(checks.call("released_style_box_id")), "a released object is still alive")
	# The first rounds fill caches that later rounds reuse.
	for i in 10:
		_run_binding_round(checks)
		_run_panel_round()
	# From its second await on, this coroutine itself keeps one more object alive.
	await get_tree().process_frame
	await get_tree().process_frame
	var objects := Performance.get_monitor(Performance.OBJECT_COUNT)
	for i in LEAK_ROUNDS:
		_run_panel_round()
	await get_tree().process_frame
	# Only binding calls are measured in bytes: nodes entering the tree also grow
	# buffers inside Godot, for a panel written in GDScript just the same.
	var memory := Performance.get_monitor(Performance.MEMORY_STATIC)
	for i in LEAK_ROUNDS:
		_run_binding_round(checks)
	await get_tree().process_frame
	var more_memory := Performance.get_monitor(Performance.MEMORY_STATIC) - memory
	var more_objects := Performance.get_monitor(Performance.OBJECT_COUNT) - objects
	_expect(more_objects <= 0, "%d rounds leaked %d objects" % [LEAK_ROUNDS, more_objects])
	_expect(more_memory < LEAK_ROUNDS, "%d rounds leaked %d bytes" % [LEAK_ROUNDS, more_memory])
	_expect(checks.call("live_held_values") == 0, "%d held values were not released" % checks.call("live_held_values"))
	print("ownership: %d rounds, %+d objects, %+d bytes" % [LEAK_ROUNDS, more_objects, more_memory])
	checks.free()


func _run_binding_round(checks: Object) -> void:
	var failure: String = checks.call("run")
	_expect(failure.is_empty(), failure)
	var shared := StyleBoxFlat.new()
	checks.call("echo", shared)
	checks.call("echo", [shared])
	checks.call("echo", {"box": shared})
	_expect(shared.get_reference_count() == 1, "echo left %d references" % shared.get_reference_count())


func _run_panel_round() -> void:
	var panel: Control = ClassDB.instantiate("CounterPanel")
	add_child(panel)
	panel.call("add_one")
	remove_child(panel)
	panel.free()
