# Compares the surfaces that Blood packs with those of `add_surface_from_arrays`: every byte that Godot keeps, for every
# combination of parts. A Godot with another layout, or another way to round, fails here.
# godot --headless --path . --script packed_surface_test.gd
extends SceneTree

const PARTS: Array[int] = [Mesh.ARRAY_NORMAL, Mesh.ARRAY_COLOR, Mesh.ARRAY_TEX_UV, Mesh.ARRAY_TEX_UV2, Mesh.ARRAY_CUSTOM0, Mesh.ARRAY_CUSTOM1]
const EDGES: Array[float] = [0.0, -0.0, 1.0, -1.0, 0.5, -0.5, 1e-20, -1e-30, 1e-42, 1e15, -3e19, 0.1, 65535.0]

var random := RandomNumberGenerator.new()
var failures: Array[String] = []


func _initialize() -> void:
	# An error in this script leaves Godot running, until the time for this check is over. `quit(1)` would leave no time for a job.
	random.seed = 7
	var packer: Node = ClassDB.instantiate("MeshPacker")
	root.add_child(packer)
	var compared := 0
	for mask in 1 << PARTS.size():
		for has_indices: bool in [false, true]:
			_compare(packer, _made_up(mask, 3 * random.randi_range(1, 200), has_indices))
			compared += 1
	# The last count that two bytes for each index can take, and the first that they cannot.
	for count: int in [65536, 65537]:
		_compare(packer, _made_up(63, count, true))
	_compare(packer, _made_up(63, 300000, false))
	_compare_whole_mesh(packer)
	_replace_surfaces(packer)
	_check_problems(packer)
	await _check_job(packer)
	for failure in failures.slice(0, 20):
		printerr("packed_surface_test: ", failure)
	print("packed_surface_test: %d combinations compared, %d failures" % [compared, failures.size()])
	quit(1 if failures or compared != 128 else 0)


## What Blood makes of `arrays` against what Godot does.
func _compare(packer: Node, arrays: Array) -> void:
	packer.pack(arrays)
	var ours: ArrayMesh = packer.take_mesh([])
	var godot := _mesh_of([arrays])
	var name := _name_of(arrays)
	if ours.get_surface_count() != 1 or packer.last_problem():
		failures.append("%s: %d surfaces, %s" % [name, ours.get_surface_count(), packer.last_problem()])
		return
	_compare_surface(name, ours, godot, 0)


func _compare_surface(name: String, ours: ArrayMesh, godot: ArrayMesh, at: int) -> void:
	var a := RenderingServer.mesh_get_surface(ours.get_rid(), at)
	var b := RenderingServer.mesh_get_surface(godot.get_rid(), at)
	if (b.vertex_data as PackedByteArray).is_empty():
		failures.append("%s: this Godot keeps no bytes to compare" % name)
	if a.keys() != b.keys():
		failures.append("%s: %s in Blood and %s in Godot" % [name, a.keys(), b.keys()])
	for key: String in b:
		if var_to_bytes(a.get(key)) == var_to_bytes(b[key]):
			continue
		if b[key] is PackedByteArray:
			failures.append("%s: %s, %s" % [name, key, _difference(a[key], b[key])])
		else:
			failures.append("%s: %s is %s in Blood and %s in Godot" % [name, key, a.get(key), b[key]])
	# What the resource keeps itself.
	for method: String in ["surface_get_arrays", "surface_get_format", "surface_get_primitive_type", "surface_get_array_len", "surface_get_array_index_len", "surface_get_material"]:
		if var_to_bytes(ours.call(method, at)) != var_to_bytes(godot.call(method, at)):
			failures.append("%s: %s differs" % [name, method])
	if var_to_bytes(ours.get_aabb()) != var_to_bytes(godot.get_aabb()):
		failures.append("%s: get_aabb is %s in Blood and %s in Godot" % [name, ours.get_aabb(), godot.get_aabb()])


## Several surfaces, each with its material, and an empty one between them that takes no number.
func _compare_whole_mesh(packer: Node) -> void:
	var first := _made_up(63, 30, true)
	var second := _made_up(2, 60, false)
	var materials: Array[Material] = [StandardMaterial3D.new(), ShaderMaterial.new(), StandardMaterial3D.new()]
	packer.pack(first)
	packer.pack(_empty())
	packer.pack(second)
	var ours: ArrayMesh = packer.take_mesh(materials)
	var godot := _mesh_of([first, second])
	godot.surface_set_material(0, materials[0])
	godot.surface_set_material(1, materials[2])
	if ours.get_surface_count() != 2 or ours.surface_get_material(0) != materials[0] or ours.surface_get_material(1) != materials[2]:
		failures.append("a mesh of three has %d surfaces, or other materials" % ours.get_surface_count())
		return
	# An object is another number in each, so the materials are compared above.
	for mesh: ArrayMesh in [ours, godot]:
		for at in 2:
			mesh.surface_set_material(at, null)
	_compare_surface("the first of two", ours, godot, 0)
	_compare_surface("the second of two", ours, godot, 1)
	# It can be changed like any other.
	for mesh: ArrayMesh in [ours, godot]:
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, second)
	_compare_surface("one added by Godot", ours, godot, 2)
	packer.pack(_empty())
	if (packer.take_mesh([]) as ArrayMesh).get_surface_count() != 0 or packer.last_problem():
		failures.append("a mesh of nothing: %s" % packer.last_problem())
	# These end the call, which then returns null.
	Engine.print_error_messages = false
	packer.pack(second)
	if packer.take_mesh([materials[0], materials[1]]) != null:
		failures.append("two materials for one surface are no error")
	for i in 257:
		packer.pack(second)
	if packer.take_mesh([]) != null:
		failures.append("more surfaces than Godot takes are no error")
	Engine.print_error_messages = true


## New surfaces for a mesh that a node shows.
func _replace_surfaces(packer: Node) -> void:
	var old := _made_up(63, 90, true)
	var first := _made_up(7, 30, true)
	var second := _made_up(40, 60, false)
	var mesh := _mesh_of([old])
	var node := MeshInstance3D.new()
	node.mesh = mesh
	root.add_child(node)
	var number := mesh.get_rid()
	packer.pack(first)
	packer.pack(second)
	var materials: Array[Material] = [null, StandardMaterial3D.new()]
	if packer.fill_mesh(mesh, materials) != true or mesh.get_surface_count() != 2 or mesh.surface_get_material(1) != materials[1]:
		failures.append("a mesh with new surfaces has %d, or other materials" % mesh.get_surface_count())
		return
	if mesh.get_rid() != number or node.get_surface_override_material_count() != 2:
		failures.append("the node does not know the new surfaces of its mesh")
	mesh.surface_set_material(1, null)
	_compare_surface("the first new one", mesh, _mesh_of([first, second]), 0)
	_compare_surface("the second new one", mesh, _mesh_of([first, second]), 1)

	# Each ends the call, and the mesh stays as it was.
	Engine.print_error_messages = false
	packer.pack(old)
	if packer.fill_mesh(mesh, materials) == true:
		failures.append("two materials for one new surface are no error")
	for i in 257:
		packer.pack(second)
	if packer.fill_mesh(mesh, []) == true:
		failures.append("more new surfaces than Godot takes are no error")
	var shaped := ArrayMesh.new()
	shaped.add_blend_shape("smile")
	packer.pack(second)
	if packer.fill_mesh(shaped, []) == true or shaped.get_blend_shape_count() != 1:
		failures.append("new surfaces for a mesh with blend shapes are no error")
	Engine.print_error_messages = true
	if mesh.get_surface_count() == 2:
		_compare_surface("the first after an error", mesh, _mesh_of([first, second]), 0)
		_compare_surface("the second after an error", mesh, _mesh_of([first, second]), 1)
	else:
		failures.append("an error leaves a mesh with %d surfaces" % mesh.get_surface_count())

	var box := AABB(Vector3(1, 2, 3), Vector3(4, 5, 6))
	mesh.custom_aabb = box
	if packer.fill_mesh(mesh, []) != true or mesh.get_surface_count() != 0 or mesh.get_aabb() != AABB():
		failures.append("an empty list leaves %d surfaces in %s" % [mesh.get_surface_count(), mesh.get_aabb()])
	packer.pack(second)
	packer.fill_mesh(mesh, [])
	if mesh.custom_aabb != box:
		failures.append("the box of its own is %s after new surfaces" % mesh.custom_aabb)
	mesh.custom_aabb = AABB()
	_compare_surface("one after none", mesh, _mesh_of([second]), 0)
	node.free()


func _check_problems(packer: Node) -> void:
	var short := _made_up(63, 30, true)
	short[Mesh.ARRAY_TEX_UV2] = short[Mesh.ARRAY_TEX_UV2].slice(1)
	var outside := _made_up(0, 30, true)
	outside[Mesh.ARRAY_INDEX][4] = 30
	var no_number := _made_up(63, 30, true)
	no_number[Mesh.ARRAY_NORMAL][3] = Vector3(0, NAN, 0)
	for case: Array in [[short, "`uv2`"], [outside, "`indices[4]`"], [no_number, "`normals[3]`"]]:
		packer.pack(case[0])
		if packer.count() != 0 or not packer.last_problem().contains(case[1]):
			failures.append("expected a problem with %s, not \"%s\"" % [case[1], packer.last_problem()])


func _check_job(packer: Node) -> void:
	var arrays := _made_up(63, 3000, true)
	packer.start_packing(arrays)
	for i in 600:
		if packer.count() == 1:
			break
		await process_frame
	if packer.count() != 1:
		failures.append("the job packed nothing")
		return
	_compare_surface("from a job", packer.take_mesh([]), _mesh_of([arrays]), 0)


func _mesh_of(surfaces: Array) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	for arrays: Array in surfaces:
		var flags := 0
		if arrays[Mesh.ARRAY_CUSTOM0] != null:
			flags |= Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
		if arrays[Mesh.ARRAY_CUSTOM1] != null:
			flags |= Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, flags)
	return mesh


func _empty() -> Array:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	return arrays


## Random vertices with the parts that `mask` names.
func _made_up(mask: int, count: int, has_indices: bool) -> Array:
	var arrays := _empty()
	var spread := 10.0 ** random.randi_range(-3, 4)
	arrays[Mesh.ARRAY_VERTEX] = _vectors(count, spread)
	for i in PARTS.size():
		if not mask & 1 << i:
			continue
		match PARTS[i]:
			Mesh.ARRAY_NORMAL:
				arrays[Mesh.ARRAY_NORMAL] = _vectors(count, 1.0)
			Mesh.ARRAY_COLOR:
				arrays[Mesh.ARRAY_COLOR] = _colors(count)
			Mesh.ARRAY_TEX_UV, Mesh.ARRAY_TEX_UV2:
				var pairs := PackedVector2Array()
				pairs.resize(count)
				for at in count:
					pairs[at] = Vector2(_number(4.0), _number(4.0))
				arrays[PARTS[i]] = pairs
			_:
				var numbers := PackedFloat32Array()
				numbers.resize(count * 4)
				for at in count * 4:
					numbers[at] = _number(1000.0)
				arrays[PARTS[i]] = numbers
	if has_indices:
		var indices := PackedInt32Array()
		indices.resize(3 * random.randi_range(1, 400))
		for at in indices.size():
			indices[at] = random.randi_range(0, count - 1)
		indices[0] = count - 1
		arrays[Mesh.ARRAY_INDEX] = indices
	return arrays


func _vectors(count: int, spread: float) -> PackedVector3Array:
	var vectors := PackedVector3Array()
	vectors.resize(count)
	for at in count:
		var vector := Vector3(_number(spread), _number(spread), _number(spread))
		# Most normals of a game are of length 1, or along an axis.
		if at % 3 == 1:
			vector = vector.normalized()
		elif at % 7 == 2:
			vector = [Vector3.UP, Vector3.DOWN, Vector3.LEFT, Vector3.RIGHT, Vector3.FORWARD, Vector3.BACK, Vector3.ZERO][random.randi_range(0, 6)]
		vectors[at] = vector
	return vectors


## Every other one is right at a step of the 8 bits, where rounding shows.
func _colors(count: int) -> PackedColorArray:
	var colors := PackedColorArray()
	colors.resize(count)
	for at in count:
		if at % 2:
			colors[at] = Color(_step(), _step(), _step(), _step())
		else:
			colors[at] = Color(_number(1.2), _number(1.2), _number(1.2), _number(1.2))
	return colors


func _step() -> float:
	return random.randi_range(0, 255) / 255.0 + random.randi_range(-1, 1) * 6e-8


func _number(spread: float) -> float:
	if random.randi_range(0, 9) == 0:
		return EDGES[random.randi_range(0, EDGES.size() - 1)]
	return random.randf_range(-spread, spread)


func _name_of(arrays: Array) -> String:
	var parts: Array[String] = []
	for i in arrays.size():
		if arrays[i] != null:
			parts.append(str(i))
	return "arrays %s of %d vertices" % [" ".join(parts), (arrays[0] as PackedVector3Array).size()]


func _difference(ours: PackedByteArray, godot: PackedByteArray) -> String:
	if ours.size() != godot.size():
		return "%d bytes in Blood and %d in Godot" % [ours.size(), godot.size()]
	var wrong := 0
	var first := -1
	for i in godot.size():
		if ours[i] != godot[i]:
			wrong += 1
			if first < 0:
				first = i
	return "%d of %d bytes, first %d: %d in Blood and %d in Godot" % [wrong, godot.size(), first, ours[first], godot[first]]
