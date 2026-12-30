# Compares every constant, method, operator and constructor that Blood has for Vector2 and the other value types with
# what GDScript gets for the same arguments, to the last bit.
# godot --headless --path . --script value_methods_test.gd [-- <rounds>]
extends SceneTree

const EDGES: Array[float] = [0.0, -0.0, 1.0, -1.0, 0.5, -0.5, 1.5, 2.5, 0.00001, 0.0000099, 1e-20, 1e-40, 1e20, -1e30, 16777217.0,
	8388607.5, 3e38, INF, -INF, NAN]
const WHOLE_EDGES: Array[int] = [0, 1, -1, 2, 7, 1 << 30, -(1 << 30), (1 << 31) - 1, -(1 << 31)]
const TEXTS: Array[String] = ["#ff8000", "ff800080", "#fa3", "dark red", "ROYAL_BLUE", "", "#12345", "no colour", "é"]
# C++ leaves open what becomes of a float that does not fit in an int, and processors differ.
const TO_WHOLE: Array[String] = ["Vector2.to_vector2i", "Vector3.to_vector3i", "Vector4.to_vector4i", "Rect2.to_rect2i"]
# `asinf` varies by up to 1 ULP across C libraries (glibc 2.39 vs glibc 2.41+/CORE-MATH/SunPro/Cephes/Apple/UCRT).
# For Euler extraction, allow at most 1 ULP on the single component computed via `asinf`; the two `atan2f` components
# and every other method remain bit-for-bit exact.
const EULER_METHODS: Array[String] = [
	"Basis.get_euler",
	"Basis.get_euler with its defaults",
	"Quaternion.get_euler",
	"Quaternion.get_euler with its defaults",
]
# Component index (0=x, 1=y, 2=z) computed via `asinf` for each EulerOrder (0=XYZ..5=ZYX).
const EULER_ASIN_AXIS: Array[int] = [1, 2, 0, 2, 0, 1]

var random := RandomNumberGenerator.new()


func _initialize() -> void:
	# An error in this script ends it here, and has to count as a failure.
	quit(1)
	random.seed = 11
	var arguments := OS.get_cmdline_user_args()
	var rounds := int(arguments[0]) if arguments else 400
	var blood: Object = ClassDB.instantiate("ValueMethods")
	var rows: PackedStringArray = blood.call("rows")
	var failures: Array[String] = []
	var compared := 0
	var constants: Array[String] = []
	var godot_constants: Array[String] = []
	# Godot reports a negative size, a normal of the wrong length and so on for many of these.
	Engine.print_error_messages = false
	for row in rows:
		var parts := row.split("|")
		var types := parts[2].split(" ", false)
		if types.is_empty():
			constants.append(parts[0])
			godot_constants.append(parts[1])
			continue
		var names := PackedStringArray()
		for i in types.size():
			names.append("abcdefghijkl"[i])
		var expression := Expression.new()
		if expression.parse(parts[1], names) != OK:
			failures.append("%s: GDScript cannot read `%s`" % [parts[0], parts[1]])
			continue
		var used := 0
		var wrong := 0
		for i in rounds:
			var args := _arguments(parts[0], types, i)
			if parts[0] in TO_WHOLE and not _fits(args[0]):
				continue
			var godot: Variant = expression.execute(args, null, false)
			if expression.has_execute_failed():
				# A whole number divided by 0, which ends the call in Blood too.
				continue
			var ours: Variant = blood.call("answer", parts[0], args)
			used += 1
			var same := _is_same_euler(ours, godot, args) if parts[0] in EULER_METHODS else _is_same(ours, godot)
			if not same:
				wrong += 1
				if wrong == 1:
					failures.append("%s%s is %s in Blood and %s in Godot" % [parts[0], var_to_str(args), var_to_str(ours), var_to_str(godot)])
		if wrong > 1:
			failures.append("    and %d more of %d" % [wrong - 1, used])
		if used * 3 < rounds:
			failures.append("%s: only %d of %d rounds could be compared" % [parts[0], used, rounds])
		compared += used
	# `Expression` cannot read a constant, and a script can.
	var script := GDScript.new()
	script.source_code = "static func values() -> Array:\n\treturn [%s]\n" % ", ".join(godot_constants)
	script.reload()
	var values: Array = script.values()
	for i in constants.size():
		var ours: Variant = blood.call("answer", constants[i], [])
		if not _is_same(ours, values[i]):
			failures.append("%s is %s in Blood and %s in Godot" % [constants[i], var_to_str(ours), var_to_str(values[i])])
	# These end the call, which then returns null.
	for division: Array in [["div", Vector2i(5, 5), 0], ["rem_each", Vector2i(5, 5), Vector2i(1, 0)], ["div", Vector2i(-(1 << 31), 5), -1]]:
		if blood.call("answer", "Vector2i." + division[0], division.slice(1)) != null:
			failures.append("%s did not end the call" % [division])
	Engine.print_error_messages = true
	_compare_properties(blood, failures)
	blood.free()
	for failure in failures:
		printerr("value_methods_test: ", failure)
	print("value_methods_test: %d calls of %d methods and %d constants compared, %d lines of failures" % [compared, rows.size() - constants.size(), constants.size(), failures.size()])
	quit(1 if failures or rows.size() - constants.size() < 400 or constants.size() < 200 else 0)


## Blood changes three nodes, and GDScript three others in the same way.
func _compare_properties(blood: Object, failures: Array[String]) -> void:
	var nodes: Array[Array] = []
	for turn in 2:
		var box := Control.new()
		box.position = Vector2(10, 20)
		box.size = Vector2(40, 50)
		nodes.append([box, ProgressBar.new(), Camera3D.new()])
	blood.call("change_properties", nodes[0][0], nodes[0][1], nodes[0][2])
	var box: Control = nodes[1][0]
	var bar: ProgressBar = nodes[1][1]
	var eye: Camera3D = nodes[1][2]
	box.position.x += 2.5
	box.position += Vector2(1, -4)
	box.size.y = 30
	box.modulate.a = 0.25
	box.modulate.r += -0.5
	box.z_index += 3
	bar.value += 7.5
	bar.rotation += 0.5
	eye.position.z += -1.5
	eye.rotation.y = 1.25
	for i in 3:
		for property in ["position", "size", "modulate", "z_index", "value", "rotation"]:
			if nodes[0][i].get(property) != nodes[1][i].get(property):
				failures.append("%s of a %s is %s in Blood and %s in Godot" % [property, nodes[0][i].get_class(), nodes[0][i].get(property), nodes[1][i].get(property)])
		nodes[0][i].free()
		nodes[1][i].free()


func _is_same(ours: Variant, godot: Variant) -> bool:
	if typeof(ours) != typeof(godot):
		return false
	var a := var_to_bytes(ours)
	var b := var_to_bytes(godot)
	if a == b:
		return true
	if ours is float:
		return is_nan(ours) and is_nan(godot)
	if ours is String or ours is Vector2i or ours is Vector3i or ours is Vector4i or ours is Rect2i or a.size() != b.size():
		return false
	# One NaN is as good as another.
	for at in range(4, a.size(), 4):
		if a.decode_u32(at) != b.decode_u32(at) and not (is_nan(a.decode_float(at)) and is_nan(b.decode_float(at))):
			return false
	return true


func _is_same_euler(ours: Variant, godot: Variant, args: Array) -> bool:
	if _is_same(ours, godot):
		return true
	if not (ours is Vector3 and godot is Vector3):
		return false
	var order: int = args[1] if args.size() > 1 else 2
	if order < 0 or order >= EULER_ASIN_AXIS.size():
		return false
	var asin_at := 4 + 4 * EULER_ASIN_AXIS[order]
	var a := var_to_bytes(ours)
	var b := var_to_bytes(godot)
	for at in range(4, a.size(), 4):
		var ua := a.decode_u32(at)
		var ub := b.decode_u32(at)
		if ua == ub or (is_nan(a.decode_float(at)) and is_nan(b.decode_float(at))):
			continue
		if at != asin_at:
			return false
		# Same sign bit and at most 1 ULP apart on the `asinf` component.
		if (ua & 0x80000000) != (ub & 0x80000000) or absi(ua - ub) > 1:
			return false
	return true


func _fits(value: Variant) -> bool:
	var bytes := var_to_bytes(value)
	for at in range(4, bytes.size(), 4):
		if not absf(bytes.decode_float(at)) < 2147483000.0:
			return false
	return true


# The first rounds use edge values, and later ones values that methods are meant for: directions, rotations, and
# two values that are nearly the same.
func _arguments(method: String, types: PackedStringArray, turn: int) -> Array:
	var args: Array = []
	for type in types:
		var value: Variant = _value(type, turn, method)
		if turn % 5 == 0 and args and typeof(args[0]) == typeof(value) and typeof(value) != TYPE_INT:
			value = _nudged(args[0])
		args.append(value)
	return args


func _float(turn: int) -> float:
	var value := 0.0
	if turn % 4 == 0 and random.randi() % 3 == 0:
		value = EDGES[random.randi() % EDGES.size()]
	else:
		match random.randi() % 4:
			0: value = random.randf()
			1: value = random.randf_range(-1.0, 1.0)
			2: value = snappedf(random.randf_range(-20.0, 20.0), 0.25)
			3: value = random.randf_range(-1000.0, 1000.0) * 10.0 ** random.randi_range(-6, 6)
	# As the 32 bits that Blood gets.
	return Vector2(value, 0.0).x


func _whole(method: String, turn: int) -> int:
	if method.begins_with("Color.hex"):
		return (random.randi() << 32) | random.randi()
	var value := random.randi_range(-1, 8) if turn % 2 else random.randi_range(-100000, 100000)
	if turn % 4 == 0 and random.randi() % 2:
		value = WHOLE_EDGES[random.randi() % WHOLE_EDGES.size()]
	# Rounded to a step, the greatest numbers would not fit, and Godot 4.7 ends over the smallest divided by -1.
	return clampi(value, -(1 << 29), 1 << 29) if method.get_slice(".", 1) in ["snapped", "snappedi", "div", "div_each", "rem", "rem_each"] else value


func _direction() -> Vector3:
	return Vector3(random.randfn(), random.randfn(), random.randfn()).normalized()


func _basis(turn: int) -> Basis:
	var turned := Basis(_direction(), random.randf_range(-7.0, 7.0))
	match turn % 4:
		0: return Basis(_vector3(turn), _vector3(turn), _vector3(turn))
		1: return turned
		2: return turned.scaled_local(Vector3(-2.0, 0.5, 3.0) if random.randi() % 2 else Vector3(1.5, 1.5, 1.5))
	return Basis(Vector3(_float(1), 0, 0), Vector3(0, _float(1), 0), Vector3(0, 0, _float(1)))


func _vector3(turn: int) -> Vector3:
	return _direction() if turn % 4 == 1 else Vector3(_float(turn), _float(turn), _float(turn))


func _vector2(turn: int) -> Vector2:
	return Vector2.from_angle(random.randf_range(-4.0, 4.0)) if turn % 4 == 1 else Vector2(_float(turn), _float(turn))


func _vector4(turn: int) -> Vector4:
	var value := Vector4(_float(turn), _float(turn), _float(turn), _float(turn))
	return value.normalized() if turn % 4 == 1 else value


func _vector2i(method: String, turn: int) -> Vector2i:
	return Vector2i(_whole(method, turn), _whole(method, turn))


func _value(type: String, turn: int, method: String) -> Variant:
	match type:
		"bool": return random.randi() % 2 == 0
		"int": return _whole(method, turn)
		"float": return _float(turn)
		"String": return TEXTS[random.randi() % TEXTS.size()]
		"Vector2": return _vector2(turn)
		"Vector2i": return _vector2i(method, turn)
		"Vector3": return _vector3(turn)
		"Vector3i": return Vector3i(_whole(method, turn), _whole(method, turn), _whole(method, turn))
		"Vector4": return _vector4(turn)
		"Vector4i": return Vector4i(_whole(method, turn), _whole(method, turn), _whole(method, turn), _whole(method, turn))
		# Boxes near the origin, so that points, segments and other boxes meet them.
		"Rect2":
			var rect := Rect2(_float(turn), _float(turn), _float(turn), _float(turn))
			return rect if turn % 4 == 0 else Rect2(rect.position.limit_length(2.0), rect.size.limit_length(4.0).abs())
		"Rect2i":
			var rect := Rect2i(_vector2i(method, turn), _vector2i(method, turn))
			return rect if turn % 2 == 0 else rect.abs()
		"AABB":
			var box := AABB(_vector3(turn), _vector3(turn))
			return box if turn % 4 == 0 else AABB(box.position.limit_length(2.0), box.size.limit_length(4.0).abs())
		"Plane": return Plane(_vector3(turn), _float(turn))
		"Quaternion":
			var value := Quaternion(_float(turn), _float(turn), _float(turn), _float(turn))
			return value if turn % 4 == 0 else Quaternion(_direction(), random.randf_range(-7.0, 7.0))
		"Basis": return _basis(turn)
		"Transform2D":
			if turn % 4 == 0:
				return Transform2D(_vector2(turn), _vector2(turn), _vector2(turn))
			var turned := Transform2D(random.randf_range(-7.0, 7.0), _vector2(turn))
			return turned if turn % 4 == 1 else turned.scaled_local(_vector2(1) * 2.0)
		"Transform3D": return Transform3D(_basis(turn), _vector3(turn))
		"Projection":
			if turn % 4 == 0:
				return Projection(_vector4(turn), _vector4(turn), _vector4(turn), _vector4(turn))
			if turn % 4 == 1:
				return Projection(Transform3D(_basis(1), _vector3(2)))
			if turn % 4 == 2:
				return Projection.create_orthogonal(-random.randf_range(1, 5), random.randf_range(1, 5), -1.0, 2.0, 0.1, 100.0)
			return Projection.create_perspective(random.randf_range(20, 120), 1.5, 0.05, random.randf_range(10, 4000))
		"Color": return Color(_float(turn), _float(turn), _float(turn), _float(turn)) if turn % 2 == 0 else Color(random.randf(), random.randf(), random.randf(), random.randf())
	assert(false, "no value of type " + type)
	return null


# The value with a tiny change in one of its numbers, or in none.
func _nudged(value: Variant) -> Variant:
	if value is bool or value is int or value is String or value is Vector2i or value is Vector3i or value is Vector4i or value is Rect2i:
		return value
	if value is float:
		return Vector2(value + 0.000009, 0.0).x
	var bytes := var_to_bytes(value)
	var at := 4 + 4 * (random.randi() % ((bytes.size() - 4) / 4))
	bytes.encode_float(at, bytes.decode_float(at) * (1.0 + random.randf_range(-0.00002, 0.00002)))
	return bytes_to_var(bytes)
