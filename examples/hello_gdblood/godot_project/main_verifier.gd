extends Node2D

var _spinner: Node2D
var _signal_received: bool = false
var _signal_speed: float = 0.0
var _signal_bursts: int = 0
var _frames_seen: int = 0
var _failed: bool = false
var _waiting_free: bool = false


func _fail(message: String) -> void:
	printerr("GDBLOOD_VERIFY_FAIL: ", message)
	_failed = true
	get_tree().quit(1)


func _on_burst_triggered(new_speed: float, total_bursts: int) -> void:
	_signal_received = true
	_signal_speed = new_speed
	_signal_bursts = total_bursts


func _ready() -> void:
	if not ClassDB.class_exists("HelloSpinner"):
		_fail("ClassDB does not contain HelloSpinner")
		return
	if not ClassDB.is_parent_class("HelloSpinner", "Node2D"):
		_fail("HelloSpinner does not inherit Node2D")
		return

	_spinner = ClassDB.instantiate("HelloSpinner")
	if _spinner == null:
		_fail("ClassDB.instantiate('HelloSpinner') returned null")
		return

	var initial_speed: float = _spinner.get("spin_speed")
	if not is_equal_approx(initial_speed, 2.0):
		_fail("expected default spin_speed=2.0, got %s" % initial_speed)
		return

	var found_export := false
	for prop in _spinner.get_property_list():
		if prop.name == "spin_speed" and (prop.usage & PROPERTY_USAGE_EDITOR) != 0 and (prop.usage & PROPERTY_USAGE_STORAGE) != 0:
			found_export = true
			break
	if not found_export:
		_fail("spin_speed is not exposed as an exported property")
		return

	_spinner.set("spin_speed", 4.0)
	var updated_speed: float = _spinner.get("spin_speed")
	if not is_equal_approx(updated_speed, 4.0):
		_fail("expected updated spin_speed=4.0, got %s" % updated_speed)
		return

	_spinner.connect("burst_triggered", _on_burst_triggered)
	add_child(_spinner)

	if not _spinner.call("was_ready_called"):
		_fail("HelloSpinner._ready was not invoked")
		return

	var burst_result: float = _spinner.call("spin_burst", 2.5)
	if not is_equal_approx(burst_result, 10.0):
		_fail("expected spin_burst(2.5)=10.0, got %s" % burst_result)
		return
	if _spinner.call("get_burst_count") != 1:
		_fail("expected get_burst_count()==1, got %s" % _spinner.call("get_burst_count"))
		return
	if not _signal_received:
		_fail("burst_triggered signal was not emitted")
		return
	if not is_equal_approx(_signal_speed, 10.0) or _signal_bursts != 1:
		_fail("unexpected signal payload: (%s, %s)" % [_signal_speed, _signal_bursts])
		return

	if _spinner.get("does_not_exist") != null:
		_fail("expected unknown property read to return null")
		return

	_verify_score_board()


# Typed variables make GDScript use ptrcall, the path HelloSpinner's untyped calls do not take.
func _verify_score_board() -> void:
	var board: ScoreBoard = ScoreBoard.new()
	var leaders: Array[String] = []
	# The handler calls back into the board that emitted the signal.
	board.leader_changed.connect(func(leader: String, points: int) -> void:
		leaders.append("%s %d of %d" % [leader, points, board.player_count()]))
	board.add_points("Ada", 3)
	board.add_points("Bo", 5)
	var total: int = board.add_points("Ada", 4)
	if total != 7 or board.leader() != "Ada":
		_fail("expected Ada to lead with 7, got %s with %d" % [board.leader(), total])
	elif leaders != ["Ada 3 of 1", "Bo 5 of 2", "Ada 7 of 2"]:
		_fail("unexpected leader_changed signals: %s" % [leaders])
	board.title = "Finals"
	if board.title != "Finals":
		_fail("expected title to be Finals, got %s" % board.title)
	board.free()


func _process(_delta: float) -> void:
	if _failed:
		return
	if _waiting_free:
		get_tree().quit(0)
		return
	if _spinner == null:
		return
	_frames_seen += 1
	if _frames_seen >= 5:
		var elapsed: float = _spinner.call("get_elapsed_seconds")
		if elapsed <= 0.0:
			_fail("expected _process elapsed_seconds > 0.0, got %s" % elapsed)
			return
		if _spinner.rotation <= 0.0:
			_fail("expected Node2D.rotation > 0.0 from Blood _process, got %s" % _spinner.rotation)
			return
		var final_speed: float = _spinner.get("spin_speed")
		var final_bursts: int = _spinner.call("get_burst_count")
		var final_rotation: float = _spinner.rotation
		_spinner.queue_free()
		_spinner = null
		_waiting_free = true
		print("GDBLOOD_VERIFY_PASS: spin_speed=%s bursts=%d elapsed=%.4f rotation=%.4f" % [
			final_speed,
			final_bursts,
			elapsed,
			final_rotation,
		])
