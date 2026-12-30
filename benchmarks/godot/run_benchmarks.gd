extends SceneTree

# Reproducible Blood vs GDScript benchmark harness for gdblood.
# Invoked by benchmarks/run.py via:
#   godot --headless --path benchmarks/godot --script res://run_benchmarks.gd -- --runs=5 --warmup=1

const CHECKSUM_MOD: int = 1000000007

# Workload parameters (identical across Blood and GDScript).
const SIM_ENTITIES: int = 512
const SIM_STEPS: int = 200
const PROCESS_NODES: int = 2000
const PROCESS_FRAMES: int = 5   # 2,000 * 5 = 10,000 real _process(delta) ticks
const STATE_ITERS: int = 50000
const SIGNAL_COUNT: int = 10000
const PACKED_INSTANCES: int = 10000
const PACKED_FRAMES: int = 20   # 20 * 120,000 = 2,400,000 f32 floats uploaded

var _runs: int = 5
var _warmup: int = 1
var _only: PackedStringArray = PackedStringArray()
var _run_gdscript: bool = true
var _mode_label: String = "blood"


class GdState:
	var counter: int = 0
	var energy: int = 1000
	var checksum: int = 0


class GdBenchRunner extends Node:
	signal pulse(seq: int, payload: int)

	var _state := GdState.new()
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

	func _edit_step(i: int) -> void:
		_state.counter += 1
		_state.energy = (_state.energy * 3 + i) % CHECKSUM_MOD
		_state.checksum = (_state.checksum + _state.counter + _state.energy) % CHECKSUM_MOD

	func _read_checksum() -> int:
		return _state.checksum

	func run_state_edit_read(iterations: int) -> int:
		_state.counter = 0
		_state.energy = 1000
		_state.checksum = 0
		var total: int = 0
		for i in range(iterations):
			_edit_step(i)
			var snap: int = _read_checksum()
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
		if arg.begins_with("--runs="):
			_runs = maxi(1, int(arg.substr(7)))
		elif arg.begins_with("--warmup="):
			_warmup = maxi(0, int(arg.substr(9)))
		elif arg.begins_with("--only="):
			var raw: String = arg.substr(7).strip_edges()
			if raw != "":
				_only = raw.split(",", false)
		elif arg == "--skip-gdscript":
			_run_gdscript = false
		elif arg.begins_with("--mode="):
			_mode_label = arg.substr(7)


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


func _bench_process_ticks(is_blood: bool) -> Dictionary:
	var samples_ms: Array[float] = []
	var last_checksum: int = 0
	var total_iters: int = _warmup + _runs
	for it in range(total_iters):
		var holder := Node.new()
		root.add_child(holder)
		var nodes: Array[Node] = []
		nodes.resize(PROCESS_NODES)
		for i in range(PROCESS_NODES):
			var n: Node = ClassDB.instantiate("BenchTickNode") if is_blood else GdTickNode.new()
			n.configure((i % 7) + 1)
			nodes[i] = n
			holder.add_child(n)
		# Wait one frame boundary before timing so the first counted frame is clean.
		await process_frame
		for i in range(PROCESS_NODES):
			nodes[i].configure((i % 7) + 1)
		var t0: int = Time.get_ticks_usec()
		for _f in range(PROCESS_FRAMES):
			await process_frame
		var dt_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0
		var total_ticks: int = 0
		var acc_sum: int = 0
		for i in range(PROCESS_NODES):
			if is_blood:
				total_ticks += nodes[i].read_ticks()
				acc_sum = (acc_sum + nodes[i].read_acc()) % CHECKSUM_MOD
			else:
				var gn: GdTickNode = nodes[i]
				total_ticks += gn.ticks
				acc_sum = (acc_sum + gn.acc) % CHECKSUM_MOD
		holder.queue_free()
		await process_frame
		if total_ticks != PROCESS_NODES * PROCESS_FRAMES:
			push_error("process_ticks mismatch (blood=%s): got %d expected %d" % [str(is_blood), total_ticks, PROCESS_NODES * PROCESS_FRAMES])
			quit(1)
			return {}
		last_checksum = acc_sum
		if it >= _warmup:
			samples_ms.append(dt_ms)
	return {"samples_ms": samples_ms, "checksum": last_checksum}


func _run_all() -> void:
	if not ClassDB.class_exists("BenchRunner") or not ClassDB.class_exists("BenchTickNode"):
		push_error("gdblood benchmark extension classes not loaded (BenchRunner / BenchTickNode missing)")
		quit(1)
		return

	var blood_runner: Node = ClassDB.instantiate("BenchRunner")
	var gd_runner := GdBenchRunner.new()
	root.add_child(blood_runner)
	root.add_child(gd_runner)

	var results: Array[Dictionary] = []

	# 1. Pure rules / simulation loop
	if _want("pure_sim"):
		var b_res: Dictionary = _measure_sync(func() -> int: return blood_runner.run_pure_sim(SIM_ENTITIES, SIM_STEPS))
		var g_res: Dictionary = _measure_sync(func() -> int: return gd_runner.run_pure_sim(SIM_ENTITIES, SIM_STEPS)) if _run_gdscript else {}
		if _run_gdscript and b_res["checksum"] != g_res["checksum"]:
			push_error("pure_sim checksum mismatch: blood=%d gd=%d" % [b_res["checksum"], g_res["checksum"]])
			quit(1)
			return
		results.append({
			"name": "pure_sim",
			"label": "Pure rules / sim loop (512 entities x 200 steps)",
			"blood": b_res,
			"gdscript": g_res,
		})

	# 2. 10,000 _process(delta) ticks
	if _want("process_ticks"):
		var b_res: Dictionary = await _bench_process_ticks(true)
		if b_res.is_empty():
			return
		var g_res: Dictionary = await _bench_process_ticks(false) if _run_gdscript else {}
		if _run_gdscript:
			if g_res.is_empty():
				return
			if b_res["checksum"] != g_res["checksum"]:
				push_error("process_ticks checksum mismatch: blood=%d gd=%d" % [b_res["checksum"], g_res["checksum"]])
				quit(1)
				return
		results.append({
			"name": "process_ticks",
			"label": "10k _process ticks (2,000 nodes x 5 frames)",
			"blood": b_res,
			"gdscript": g_res,
		})

	# 3. State edit / read cycles
	if _want("state_edit_read"):
		var b_res: Dictionary = _measure_sync(func() -> int: return blood_runner.run_state_edit_read(STATE_ITERS))
		var g_res: Dictionary = _measure_sync(func() -> int: return gd_runner.run_state_edit_read(STATE_ITERS)) if _run_gdscript else {}
		if _run_gdscript and b_res["checksum"] != g_res["checksum"]:
			push_error("state_edit_read checksum mismatch: blood=%d gd=%d" % [b_res["checksum"], g_res["checksum"]])
			quit(1)
			return
		results.append({
			"name": "state_edit_read",
			"label": "State edit/read (50k edit+read cycles)",
			"blood": b_res,
			"gdscript": g_res,
		})

	# 4. Signal storm
	if _want("signal_storm"):
		blood_runner.prepare_signals()
		gd_runner.prepare_signals()
		var b_res: Dictionary = _measure_sync(func() -> int: return blood_runner.run_signal_storm(SIGNAL_COUNT))
		var g_res: Dictionary = _measure_sync(func() -> int: return gd_runner.run_signal_storm(SIGNAL_COUNT)) if _run_gdscript else {}
		if b_res["checksum"] < 0 or (_run_gdscript and b_res["checksum"] != g_res["checksum"]):
			push_error("signal_storm checksum mismatch: blood=%d gd=%d" % [b_res["checksum"], g_res.get("checksum", -1)])
			quit(1)
			return
		results.append({
			"name": "signal_storm",
			"label": "Signal storm (10k typed signal emits + handlers)",
			"blood": b_res,
			"gdscript": g_res,
		})

	# 5. Packed-array upload (MultiMesh.set_buffer)
	if _want("packed_array_upload"):
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.instance_count = PACKED_INSTANCES
		var b_res: Dictionary = _measure_sync(func() -> int: return blood_runner.run_packed_upload(mm, PACKED_INSTANCES, PACKED_FRAMES))
		b_res["checksum"] = (int(b_res["checksum"]) * 31 + _buffer_checksum(mm)) % CHECKSUM_MOD
		var g_res: Dictionary = {}
		if _run_gdscript:
			g_res = _measure_sync(func() -> int: return gd_runner.run_packed_upload(mm, PACKED_INSTANCES, PACKED_FRAMES))
			g_res["checksum"] = (int(g_res["checksum"]) * 31 + _buffer_checksum(mm)) % CHECKSUM_MOD
		if _run_gdscript and b_res["checksum"] != g_res["checksum"]:
			push_error("packed_array_upload checksum mismatch: blood=%d gd=%d" % [b_res["checksum"], g_res["checksum"]])
			quit(1)
			return
		results.append({
			"name": "packed_array_upload",
			"label": "Packed-array upload (20 x 10k MultiMesh3D transforms)",
			"blood": b_res,
			"gdscript": g_res,
		})

	var payload := {
		"mode": _mode_label,
		"godot_version": Engine.get_version_info().get("string", "unknown"),
		"runs": _runs,
		"warmup": _warmup,
		"results": results,
	}
	print("BENCH_JSON:" + JSON.stringify(payload))
	blood_runner.queue_free()
	gd_runner.queue_free()
	quit(0)
