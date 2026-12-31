extends SceneTree

# Reproducible 4-language benchmark harness for gdblood (GDScript, Blood, Rust gdext, C# .NET).
# Invoked by benchmarks/run.py via:
#   godot --headless --path <staged_project> --script res://run_benchmarks.gd -- --lang=blood --mode=release --runs=5 --warmup=1

const CHECKSUM_MOD: int = 1000000007

# Workload parameters (identical across GDScript, Blood, Rust, and C#).
const SIM_ENTITIES: int = 512
const SIM_STEPS: int = 200
const PROCESS_NODES: int = 2000
const PROCESS_FRAMES: int = 5   # 2,000 * 5 = 10,000 real _process(delta) ticks
const STATE_ITERS: int = 50000
const SIGNAL_COUNT: int = 10000
const PACKED_INSTANCES: int = 10000
const PACKED_FRAMES: int = 20   # 20 * 120,000 = 2,400,000 f32 floats uploaded

var _lang: String = "blood"
var _mode_label: String = "release"
var _runs: int = 5
var _warmup: int = 1
var _only: PackedStringArray = PackedStringArray()


class GdStateNode extends Node:
	var counter: int = 0
	var energy: int = 1000
	var checksum: int = 0

	func reset_state() -> void:
		counter = 0
		energy = 1000
		checksum = 0

	func edit_step(i: int) -> void:
		counter += 1
		energy = (energy * 3 + i) % CHECKSUM_MOD
		checksum = (checksum + counter + energy) % CHECKSUM_MOD

	func read_checksum() -> int:
		return checksum


class GdBenchRunner extends Node:
	signal pulse(seq: int, payload: int)

	var _state_node: GdStateNode = null
	var _signal_count: int = 0
	var _signal_sum: int = 0
	var _signals_connected: bool = false

	func run_pure_sim(entity_count: int, steps: int) -> int:
		var px := PackedInt64Array()
		var py := PackedInt64Array()
		var vx := PackedInt64Array()
		var vy := PackedInt64Array()
		px.resize(entity_count)
		py.resize(entity_count)
		vx.resize(entity_count)
		vy.resize(entity_count)
		var seed: int = 1234567
		for i in range(entity_count):
			seed = (seed * 1103515245 + 12345) % 2147483647
			px[i] = seed % 65536
			seed = (seed * 1103515245 + 12345) % 2147483647
			py[i] = seed % 65536
			seed = (seed * 1103515245 + 12345) % 2147483647
			vx[i] = (seed % 513) - 256
			seed = (seed * 1103515245 + 12345) % 2147483647
			vy[i] = (seed % 513) - 256

		var cells := PackedInt64Array()
		cells.resize(1024)

		var checksum: int = 0
		for _step in range(steps):
			cells.fill(0)
			for i in range(entity_count):
				var nvx: int = vx[i] - int(vx[i] / 64)
				var nvy: int = vy[i] - 12 - int(vy[i] / 64)
				var nx: int = px[i] + nvx
				var ny: int = py[i] + nvy
				if nx < 0:
					nx = -nx
					nvx = -nvx
				elif nx >= 65536:
					nx = 131071 - nx
					nvx = -nvx
				if ny < 0:
					ny = -ny
					nvy = -nvy
				elif ny >= 65536:
					ny = 131071 - ny
					nvy = -nvy
				px[i] = nx
				py[i] = ny
				vx[i] = nvx
				vy[i] = nvy
				var gx: int = int(nx / 2048)
				var gy: int = int(ny / 2048)
				var idx: int = gy * 32 + gx
				cells[idx] += 1
			var step_sum: int = 0
			for c in range(1024):
				var count: int = cells[c]
				if count > 0:
					step_sum = (step_sum + count * (c + 1)) % CHECKSUM_MOD
			checksum = (checksum * 31 + step_sum) % CHECKSUM_MOD
		return checksum

	func run_state_edit_read(iterations: int) -> int:
		if _state_node == null:
			_state_node = GdStateNode.new()
			add_child(_state_node)
		_state_node.reset_state()
		var total: int = 0
		for i in range(iterations):
			_state_node.edit_step(i)
			var snap: int = _state_node.read_checksum()
			total = (total + snap) % CHECKSUM_MOD
		return total

	func prepare_signals() -> void:
		if _signals_connected:
			return
		pulse.connect(_on_pulse)
		_signals_connected = true

	func _on_pulse(seq: int, payload: int) -> void:
		_signal_count += 1
		_signal_sum = (_signal_sum + seq * 7 + payload) % CHECKSUM_MOD

	func run_signal_storm(count: int) -> int:
		_signal_count = 0
		_signal_sum = 0
		for i in range(count):
			pulse.emit(i, (i * 13 + 5) % 10000)
		if _signal_count != count:
			return -1
		return _signal_sum

	func run_packed_upload(mesh: MultiMesh, instances: int, frames: int) -> int:
		var buf := PackedFloat32Array()
		buf.resize(instances * 12)
		buf.fill(0.0)
		for i in range(instances):
			var base: int = i * 12
			buf[base] = 1.0
			buf[base + 5] = 1.0
			buf[base + 10] = 1.0
		for f in range(frames):
			for i in range(instances):
				var base: int = i * 12
				buf[base + 3] = float((i + f) % 256)
				buf[base + 7] = float((i * 3 + f) % 256)
				buf[base + 11] = float((i * 7 + f) % 256)
			mesh.set_buffer(buf)
		return mesh.get_instance_count()


class GdTickNode extends Node:
	var ticks: int = 0
	var acc: int = 0
	var step_size: int = 1

	func configure(step: int) -> void:
		ticks = 0
		acc = 0
		step_size = step

	func _process(delta: float) -> void:
		var bump: int = 1 if delta >= 0.0 else 0
		ticks += bump
		acc = (acc + step_size * ticks) % CHECKSUM_MOD


func _initialize() -> void:
	Engine.max_fps = 0
	OS.low_processor_usage_mode = false
	OS.low_processor_usage_mode_sleep_usec = 0
	_parse_args()
	call_deferred("_run_all")


func _parse_args() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--lang="):
			_lang = arg.substr(7)
		elif arg.begins_with("--mode="):
			_mode_label = arg.substr(7)
		elif arg.begins_with("--runs="):
			_runs = maxi(1, int(arg.substr(7)))
		elif arg.begins_with("--warmup="):
			_warmup = maxi(0, int(arg.substr(9)))
		elif arg.begins_with("--only="):
			var raw: String = arg.substr(7).strip_edges()
			if raw != "":
				_only = raw.split(",", false)


func _want(bench_name: String) -> bool:
	return _only.is_empty() or bench_name in _only


func _measure_sync(fn: Callable) -> Dictionary:
	var checksum: int = 0
	for _w in range(_warmup):
		checksum = fn.call()
	var samples_ms: Array[float] = []
	for _r in range(_runs):
		var t0: int = Time.get_ticks_usec()
		checksum = fn.call()
		var dt_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0
		samples_ms.append(dt_ms)
	return {"samples_ms": samples_ms, "checksum": checksum}


func _buffer_checksum(mesh: MultiMesh) -> int:
	var buf: PackedFloat32Array = mesh.get_buffer()
	var total: int = buf.size()
	var stride: int = maxi(1, int(buf.size() / 256))
	var i: int = 0
	while i < buf.size():
		total = (total * 31 + int(roundf(buf[i]))) % CHECKSUM_MOD
		i += stride
	return total


func _make_runner() -> Node:
	match _lang:
		"gdscript":
			return GdBenchRunner.new()
		"blood":
			if not ClassDB.class_exists("BenchRunner") or not ClassDB.class_exists("BenchTickNode"):
				push_error("gdblood benchmark classes not loaded (BenchRunner / BenchTickNode missing)")
				return null
			return ClassDB.instantiate("BenchRunner")
		"rust":
			if not ClassDB.class_exists("RustBenchRunner") or not ClassDB.class_exists("RustTickNode"):
				push_error("Rust gdext benchmark classes not loaded (RustBenchRunner / RustTickNode missing)")
				return null
			return ClassDB.instantiate("RustBenchRunner")
		"csharp":
			var script_res = load("res://CsBenchRunner.cs")
			if script_res == null:
				push_error("Failed to load res://CsBenchRunner.cs (is Godot .NET installed and built?)")
				return null
			var inst = script_res.new()
			if inst == null:
				push_error("Failed to instantiate CsBenchRunner")
				return null
			return inst
		_:
			push_error("Unknown --lang=%s" % _lang)
			return null


func _make_tick_node(runner: Node, step_size: int) -> Node:
	match _lang:
		"gdscript":
			var n := GdTickNode.new()
			n.configure(step_size)
			return n
		"blood":
			var n: Node = ClassDB.instantiate("BenchTickNode")
			n.configure(step_size)
			return n
		"rust":
			var n: Node = ClassDB.instantiate("RustTickNode")
			n.configure(step_size)
			return n
		"csharp":
			return runner.call("MakeTickNode", step_size)
		_:
			return null


func _configure_tick_node(node: Node, step_size: int) -> void:
	if _lang == "csharp":
		node.call("Configure", step_size)
	else:
		node.configure(step_size)


func _read_tick_node(node: Node) -> Vector2i:
	if _lang == "csharp":
		return Vector2i(int(node.call("ReadTicks")), int(node.call("ReadAcc")))
	if _lang == "gdscript":
		var gn: GdTickNode = node
		return Vector2i(gn.ticks, gn.acc)
	return Vector2i(int(node.read_ticks()), int(node.read_acc()))


func _bench_process_ticks(runner: Node) -> Dictionary:
	var samples_ms: Array[float] = []
	var last_checksum: int = 0
	var total_iters: int = _warmup + _runs
	for it in range(total_iters):
		var holder := Node.new()
		root.add_child(holder)
		var nodes: Array[Node] = []
		nodes.resize(PROCESS_NODES)
		for i in range(PROCESS_NODES):
			var n: Node = _make_tick_node(runner, (i % 7) + 1)
			nodes[i] = n
			holder.add_child(n)
		# Wait one frame boundary before timing so the first counted frame is clean.
		await process_frame
		for i in range(PROCESS_NODES):
			_configure_tick_node(nodes[i], (i % 7) + 1)
		var t0: int = Time.get_ticks_usec()
		for _f in range(PROCESS_FRAMES):
			await process_frame
		var dt_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0
		var total_ticks: int = 0
		var acc_sum: int = 0
		for i in range(PROCESS_NODES):
			var stats := _read_tick_node(nodes[i])
			total_ticks += stats.x
			acc_sum = (acc_sum + stats.y) % CHECKSUM_MOD
		holder.queue_free()
		await process_frame
		if total_ticks != PROCESS_NODES * PROCESS_FRAMES:
			push_error("process_ticks mismatch (%s): got %d expected %d" % [_lang, total_ticks, PROCESS_NODES * PROCESS_FRAMES])
			quit(1)
			return {}
		last_checksum = acc_sum
		if it >= _warmup:
			samples_ms.append(dt_ms)
	return {"samples_ms": samples_ms, "checksum": last_checksum}


func _call_pure_sim(runner: Node) -> int:
	if _lang == "csharp":
		return int(runner.call("RunPureSim", SIM_ENTITIES, SIM_STEPS))
	return int(runner.run_pure_sim(SIM_ENTITIES, SIM_STEPS))


func _call_state_edit_read(runner: Node) -> int:
	if _lang == "csharp":
		return int(runner.call("RunStateEditRead", STATE_ITERS))
	return int(runner.run_state_edit_read(STATE_ITERS))


func _call_prepare_signals(runner: Node) -> void:
	if _lang == "csharp":
		runner.call("PrepareSignals")
	else:
		runner.prepare_signals()


func _call_signal_storm(runner: Node) -> int:
	if _lang == "csharp":
		return int(runner.call("RunSignalStorm", SIGNAL_COUNT))
	return int(runner.run_signal_storm(SIGNAL_COUNT))


func _call_packed_upload(runner: Node, mesh: MultiMesh) -> int:
	if _lang == "csharp":
		return int(runner.call("RunPackedUpload", mesh, PACKED_INSTANCES, PACKED_FRAMES))
	return int(runner.run_packed_upload(mesh, PACKED_INSTANCES, PACKED_FRAMES))


func _run_all() -> void:
	var runner: Node = _make_runner()
	if runner == null:
		quit(1)
		return
	root.add_child(runner)

	var results: Array[Dictionary] = []

	if _want("pure_sim"):
		var res: Dictionary = _measure_sync(func() -> int: return _call_pure_sim(runner))
		results.append({
			"name": "pure_sim",
			"label": "Pure rules / sim loop (512 entities x 200 steps)",
			"result": res,
		})

	if _want("process_ticks"):
		var res: Dictionary = await _bench_process_ticks(runner)
		if res.is_empty():
			return
		results.append({
			"name": "process_ticks",
			"label": "10k _process ticks (2,000 nodes x 5 frames)",
			"result": res,
		})

	if _want("state_edit_read"):
		var res: Dictionary = _measure_sync(func() -> int: return _call_state_edit_read(runner))
		results.append({
			"name": "state_edit_read",
			"label": "State edit/read (50k edit+read cycles)",
			"result": res,
		})

	if _want("signal_storm"):
		_call_prepare_signals(runner)
		var res: Dictionary = _measure_sync(func() -> int: return _call_signal_storm(runner))
		if int(res["checksum"]) < 0:
			push_error("signal_storm failed for %s: checksum=%d" % [_lang, int(res["checksum"])])
			quit(1)
			return
		results.append({
			"name": "signal_storm",
			"label": "Signal storm (10k typed signal emits + handlers)",
			"result": res,
		})

	if _want("packed_array_upload"):
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.instance_count = PACKED_INSTANCES
		var res: Dictionary = _measure_sync(func() -> int: return _call_packed_upload(runner, mm))
		res["checksum"] = (int(res["checksum"]) * 31 + _buffer_checksum(mm)) % CHECKSUM_MOD
		results.append({
			"name": "packed_array_upload",
			"label": "Packed-array upload (20 x 10k MultiMesh3D transforms)",
			"result": res,
		})

	var payload := {
		"lang": _lang,
		"mode": _mode_label,
		"godot_version": Engine.get_version_info().get("string", "unknown"),
		"runs": _runs,
		"warmup": _warmup,
		"results": results,
	}
	print("BENCH_JSON:" + JSON.stringify(payload))
	runner.queue_free()
	quit(0)
