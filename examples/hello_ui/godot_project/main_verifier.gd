extends Control

# Verifies the Blood panel through the same input path a player uses, then the bindings below it.
# `-- --screenshot=<path.png>` saves the finished panel instead of quitting straight away.

const LEAK_ROUNDS := 2000
const PANEL := preload("res://counter_panel.tscn")

var _counts: Array[int] = []
var _failures := 0


func _expect(condition: bool, message: String) -> void:
	if not condition:
		printerr("GDBLOOD_VERIFY_FAIL: ", message)
		_failures += 1


func _ready() -> void:
	await _verify_panel()
	_verify_variants()
	_verify_math()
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
		await get_tree().process_frame
	_expect(panel.call("get_count") == 3, "three presses counted %s" % panel.call("get_count"))
	_click(meter, Vector2(meter.size.x * 0.65, 10.0))
	await get_tree().process_frame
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


# Compared as bytes, because `==` takes -0.0 for 0.0. Any NaN is as good as another.
func _expect_same(checks: Object, function: String, answer: Variant, args: Array) -> void:
	var ours: Variant = checks.call("math", function, args)
	var both_nan: bool = ours is float and answer is float and is_nan(ours) and is_nan(answer)
	_expect(both_nan or var_to_bytes(ours) == var_to_bytes(answer),
		"%s%s is %s in Blood and %s in Godot" % [function, args, var_to_str(ours), var_to_str(answer)])


func _random_float() -> float:
	match randi() % 4:
		0: return randf_range(-1.0, 1.0)
		1: return randf_range(-10.0, 10.0)
		2: return snappedf(randf_range(-20.0, 20.0), 0.25)
	return randf_range(-1e6, 1e6)


func _random_values(type: int) -> Array:
	var a: Array = range(4).map(func(_i: int) -> float: return _random_float())
	var turn := Basis.from_euler(Vector3(a[0], a[1], a[2]))
	match type:
		TYPE_INT: return [int(a[0]), int(a[1]), int(a[2])]
		TYPE_FLOAT: return [a[0], a[1], a[2]]
		TYPE_VECTOR2: return [Vector2(a[0], a[1]), Vector2(a[2], a[3])]
		TYPE_VECTOR2I: return [Vector2i(a[0], a[1]), Vector2i(a[2], a[3])]
		TYPE_VECTOR3: return [Vector3(a[0], a[1], a[2]), Vector3(a[3], a[2], a[0])]
		TYPE_VECTOR3I: return [Vector3i(a[0], a[1], a[2]), Vector3i(a[3], a[2], a[0])]
		TYPE_VECTOR4: return [Vector4(a[0], a[1], a[2], a[3]), Vector4(a[3], a[2], a[1], a[0])]
		TYPE_VECTOR4I: return [Vector4i(a[0], a[1], a[2], a[3]), Vector4i(a[3], a[2], a[1], a[0])]
		TYPE_COLOR: return [Color(a[0], a[1], a[2], a[3]), Color(a[3], a[2], a[1], a[0])]
		TYPE_QUATERNION: return [turn.get_rotation_quaternion(), Quaternion.IDENTITY]
		TYPE_BASIS: return [turn, Basis.IDENTITY]
		TYPE_TRANSFORM2D: return [Transform2D(a[0], Vector2(a[1], a[2])), Transform2D(a[3], Vector2(a[2], a[0]))]
	return [Transform3D(turn, Vector3(a[0], a[1], a[2])), Transform3D(Basis.IDENTITY, Vector3(a[3], a[2], a[1]))]


# Every mathematical function has to give Godot's own answer, to the last bit.
func _verify_math() -> void:
	var checks: Object = ClassDB.instantiate("BindingChecks")
	var on_floats := {
		"sin": sin, "cos": cos, "tan": tan, "sinh": sinh, "cosh": cosh, "tanh": tanh, "asin": asin, "acos": acos,
		"atan": atan, "atan2": atan2, "asinh": asinh, "acosh": acosh, "atanh": atanh, "sqrt": sqrt, "fmod": fmod,
		"fposmod": fposmod, "floorf": floorf, "floori": floori, "ceilf": ceilf, "ceili": ceili, "roundf": roundf,
		"roundi": roundi, "absf": absf, "signf": signf, "snappedf": snappedf, "pow": pow, "log": log, "exp": exp,
		"is_nan": is_nan, "is_inf": is_inf, "is_equal_approx": is_equal_approx, "is_zero_approx": is_zero_approx,
		"is_finite": is_finite, "ease": ease, "step_decimals": step_decimals, "lerpf": lerpf,
		"cubic_interpolate": cubic_interpolate, "cubic_interpolate_angle": cubic_interpolate_angle,
		"cubic_interpolate_in_time": cubic_interpolate_in_time,
		"cubic_interpolate_angle_in_time": cubic_interpolate_angle_in_time, "bezier_interpolate": bezier_interpolate,
		"bezier_derivative": bezier_derivative, "angle_difference": angle_difference, "lerp_angle": lerp_angle,
		"inverse_lerp": inverse_lerp, "remap": remap, "smoothstep": smoothstep, "move_toward": move_toward,
		"rotate_toward": rotate_toward, "deg_to_rad": deg_to_rad, "rad_to_deg": rad_to_deg,
		"linear_to_db": linear_to_db, "db_to_linear": db_to_linear, "wrapf": wrapf, "maxf": maxf, "minf": minf,
		"clampf": clampf, "pingpong": pingpong,
	}
	var on_ints := {
		"posmod": posmod, "absi": absi, "signi": signi, "wrapi": wrapi, "maxi": maxi, "mini": mini, "clampi": clampi,
		"nearest_po2": nearest_po2,
	}
	var edges: Array[float] = [0.0, -0.0, 0.5, -0.5, 0.49999999999999994, 1.0, -1.0, 1.5, 2.5, -2.5, 0.1, 0.01, 0.000001,
		PI, -PI, TAU, 180.0, 0.99999, 2147483648.25, 3000000000.25, 10000000000.01, 4503599627370497.5, 1e-310,
		INF, -INF, NAN]
	# What becomes of a float that no int can hold depends on the processor.
	var to_int := ["floori", "ceili", "roundi"]
	seed(1)
	for function: String in on_floats:
		var callable: Callable = on_floats[function]
		for i in 1500:
			var args := []
			for n in callable.get_argument_count():
				var edge: float = edges[(i if n == 0 else randi()) % edges.size()]
				args.append(edge if i < 500 and (is_finite(edge) or function not in to_int) else _random_float())
			_expect_same(checks, function, callable.callv(args), args)
	for function: String in on_ints:
		var callable: Callable = on_ints[function]
		for i in 1000:
			var args := range(callable.get_argument_count()).map(
				func(n: int) -> int: return randi_range(-20, 20) if i % 2 else ((randi() << 31 | randi()) >> n) - (1 << 61))
			if function == "posmod" and args[1] == 0:
				args[1] = 3
			_expect_same(checks, function, callable.callv(args), args)
	_verify_math_without_engine(checks, edges)
	_verify_random_without_engine(checks)
	for i in 500:
		var value := _random_float()
		var step := randi_range(-9, 9)
		_expect_same(checks, "snappedi", snappedi(value, step), [value, step])
		var large := randi_range(-(1 << 62), 1 << 62)
		_expect_same(checks, "snapped", snapped(large, 1 << (i % 50)), [large, 1 << (i % 50)])
		for type: int in [TYPE_INT, TYPE_FLOAT, TYPE_VECTOR2, TYPE_VECTOR2I, TYPE_VECTOR3, TYPE_VECTOR3I, TYPE_VECTOR4, TYPE_VECTOR4I]:
			var pair := _random_values(type)
			for function: Callable in [floor, ceil, round, abs, sign]:
				_expect_same(checks, function.get_method(), function.call(pair[0]), [pair[0]])
			_expect_same(checks, "snapped", snapped(pair[0], pair[1]), [pair[0], pair[1]])
		for type: int in [TYPE_INT, TYPE_FLOAT]:
			var three := _random_values(type)
			if type == TYPE_INT:
				three[0] += randi() << 20
			elif i < edges.size():
				three[i % 3] = edges[i]
			_expect_same(checks, "min", min(three[0], three[1]), three)
			_expect_same(checks, "max", max(three[0], three[1]), three)
			_expect_same(checks, "clamp", clamp(three[0], three[1], three[2]), three)
			_expect_same(checks, "wrap", wrap(three[0], three[1], three[2]), three)
		for type: int in [TYPE_FLOAT, TYPE_VECTOR2, TYPE_VECTOR3, TYPE_VECTOR4, TYPE_COLOR, TYPE_QUATERNION, TYPE_BASIS,
				TYPE_TRANSFORM2D, TYPE_TRANSFORM3D]:
			var pair := _random_values(type)
			var weight := randf()
			_expect_same(checks, "lerp", lerp(pair[0], pair[1], weight), [pair[0], pair[1], weight])
	seed(5)
	var random: Array = checks.call("random")
	seed(5)
	var expected := [randi(), randf(), randi_range(-5, 1000000), randf_range(-1.0, 1.0), randfn(10.0, 2.0), rand_from_seed(7)]
	_expect(random == expected, "after seed(5) Blood drew %s and Godot %s" % [random, expected])
	checks.free()


# These never ask Godot, so nothing but this comparison keeps them the same.
func _verify_math_without_engine(checks: Object, edges: Array[float]) -> void:
	for x in edges:
		for y in edges:
			_expect_same(checks, "gdblood_state.pow", pow(x, y), [x, y])
			_expect_same(checks, "Libm.atan2", atan2(x, y), [x, y])
	for i in 5000:
		var angle := edges[i] if i < edges.size() else _random_float()
		var other := _random_float()
		for function: Callable in [sin, cos, tan, sinh, cosh, tanh, asin, acos, atan, asinh, acosh, atanh, exp, log]:
			_expect_same(checks, "Libm." + function.get_method(), function.call(angle), [angle])
		_expect_same(checks, "Libm.atan2", atan2(angle, other), [angle, other])
		_expect_same(checks, "Libm.pow", pow(angle, other), [angle, other])
		_expect_same(checks, "gdblood_state.ease", ease(angle, other), [angle, other])
		_expect_same(checks, "gdblood_state.linear_to_db", linear_to_db(angle), [angle])
		_expect_same(checks, "gdblood_state.db_to_linear", db_to_linear(angle), [angle])
		# Any number at all, and a power of it that fits.
		var bits := PackedInt64Array([(randi() << 31 | randi()) & 0x7fffffffffffffff]).to_byte_array()
		var x := bits.decode_double(0)
		if is_finite(x) and x > 0.0 and x != 1.0:
			var y := randf_range(-760.0, 760.0) / log(x)
			_expect_same(checks, "gdblood_state.pow", pow(x, y), [x, y])
		var base := randf_range(-50.0, 50.0)
		_expect_same(checks, "gdblood_state.pow", pow(absf(base), 0.75), [absf(base), 0.75])
		_expect_same(checks, "gdblood_state.pow", pow(base, i % 401 - 200), [base, float(i % 401 - 200)])
		var a := randi() - (1 << 31)
		var b := randi() - (1 << 31)
		for value: Variant in [i - 2500, a << 31 ^ b, Vector2i(i % 71 - 35, i / 71 - 35), Vector2i(a, b), Vector3i(b, i, a),
				Vector4i(i, a, -i, b), String.num_int64(a), "Größe %s 🏟" % i]:
			_expect_same(checks, "gdblood_state.hash_of", hash(value), [value])
		var list := _random_list(3)
		_expect_same(checks, "gdblood_state.hash_of", hash(list), [list])
		_expect_same(checks, "gdblood_state.hash_of_list", hash([Vector3i(a, i, b), b]), [Vector3i(a, i, b), b])
		_expect_same(checks, "gdblood_state.hash_of_list", hash([a, "Größe %s 🌍" % i, a]), [a, "Größe %s 🌍" % i])
		# Any bits at all: also those of very small numbers, and of many that are none.
		var any := PackedInt64Array([randi() << 32 | randi(), randi() << 32 | randi()]).to_byte_array()
		var point := Vector4(any.decode_float(0), any.decode_float(4), any.decode_float(8), any.decode_float(12))
		for value: Variant in [any.decode_double(0), point, Vector2(point.x, point.y), Vector3(randf(), -randf() * 1e-40, i),
				[Vector3(point.x, point.y, point.z), randf(), i]]:
			_expect_same(checks, "gdblood_state.hash_of", hash(value), [value])
	for x: float in edges + [0.0, -0.0, NAN, -NAN, INF, -INF, 5e-324, -5e-324, 2.2250738585072014e-308, 1.401298464324817e-45, 1e-39, 3.4e38, 1e39]:
		for value: Variant in [x, Vector2(x, 1.0), Vector3(1.0, x, x), Vector4(x, x, x, x), [x, Vector3(x, 0.0, x)]]:
			_expect_same(checks, "gdblood_state.hash_of", hash(value), [value])
	for value: Variant in ["", [], [[]], [""], [0], [[], []]]:
		_expect_same(checks, "gdblood_state.hash_of", hash(value), [value])
	for i: int in 300:
		var bytes := PackedByteArray()
		bytes.resize(i % 6 * 48)
		for at: int in bytes.size() / 4: bytes.encode_u32(at * 4, randi())
		for list: Variant in [bytes.to_float32_array(), bytes.to_float64_array(), bytes.to_int32_array(), bytes.to_int64_array(),
				bytes.to_vector2_array(), bytes.to_vector3_array(), bytes.to_vector4_array(), bytes.to_color_array()]:
			_expect_same(checks, "gdblood_state.hash_of_bits", hash(list.to_byte_array()), [list])


func _verify_random_without_engine(checks: Object) -> void:
	var ends := [0, 1, -1, 5, 6, 100, -100, 2147483647, -2147483648, 2147483648, 4294967295, -4294967297]
	var rng := RandomNumberGenerator.new()
	for i in 20000:
		var any := func() -> int: return randi() << 32 | randi()
		var start: int = [0, 1, -1, 9223372036854775807, -9223372036854775808][i] if i < 5 else any.call()
		var from: int = ends[randi() % ends.size()] if i % 2 else randi_range(-1000, 1000)
		var to: int = ends[randi() % ends.size()] if i % 4 > 1 else (any.call() if i % 3 == 0 else from + randi() % 100)
		var args := [start, from, to, _random_float(), [_random_float(), 1.0, 0.1, 1e30, 1e-42][i % 5]]
		_expect_same(checks, "gdblood_state.RandomNumberGenerator", _random_numbers(rng, args), args)


func _random_numbers(rng: RandomNumberGenerator, args: Array) -> Array:
	rng.seed = args[0]
	var found := [rng.state]
	for round in 4:
		found.append_array([rng.randi(), rng.randf(), rng.randi_range(args[1], args[2]), rng.randf_range(args[3], args[4])])
	found.append(rng.seed)
	rng.state = args[2]
	found.append_array([rng.randi(), rng.state])
	rng.seed = args[1]
	found.append(rng.randf())
	return found


# Numbers, texts, vectors, and lists of them inside each other.
func _random_list(depth: int) -> Array:
	var texts := ["", "a", "Größe", "東京の朝", "صباح الخير", "🌍️ e\u0301", "line\nline"]
	var list := []
	for i in randi() % 7:
		var a := randi() - (1 << 31)
		var b := randi_range(-3, 3)
		match randi() % (9 if depth > 0 else 8):
			0: list.append(b)
			1: list.append(a << 31 ^ randi())
			2: list.append(texts[randi() % texts.size()])
			3: list.append(Vector2i(a, b))
			4: list.append(Vector3i(b, a, b))
			5: list.append(Vector4i(b, b, a, a))
			6: list.append(randf_range(-10.0, 10.0))
			7: list.append(Vector3(randf(), b, a))
			8: list.append(_random_list(depth - 1))
	return list


func _verify_ownership() -> void:
	var checks: Object = ClassDB.instantiate("BindingChecks")
	_expect(not is_instance_id_valid(checks.call("released_style_box_id")), "a released object is still alive")
	var mat := ShaderMaterial.new()
	var tex_id: int = checks.call("set_shader_texture", mat)
	_expect(tex_id != 0 and is_instance_id_valid(tex_id), "set_shader_texture did not keep texture alive")
	var tex: ImageTexture = mat.get_shader_parameter("tex")
	_expect(tex != null and tex.get_reference_count() == 2, "ShaderMaterial + local ref should be 2, got %d" % (tex.get_reference_count() if tex != null else -1))
	tex = null
	mat.set_shader_parameter("tex", null)
	_expect(not is_instance_id_valid(tex_id), "Ref.to_variant leaked a reference in ShaderMaterial.set_shader_parameter")
	var discarded_id: int = checks.call("discarded_shader_texture_id")
	_expect(discarded_id != 0 and not is_instance_id_valid(discarded_id), "an unretained Ref.to_variant leaked after callback return")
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
	var panel: Control = PANEL.instantiate()
	add_child(panel)
	panel.call("add_one")
	remove_child(panel)
	panel.free()
