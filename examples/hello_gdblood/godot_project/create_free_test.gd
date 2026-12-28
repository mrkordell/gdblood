# Creates and frees many Blood objects and checks that memory settles.
# godot --headless --path . --script create_free_test.gd
extends SceneTree

const NODES_PER_ROUND := 5000
const ROUNDS := 20


func _initialize() -> void:
	# Load the allocator before taking the baseline.
	for round in 5:
		_create_and_free()
	var before := _resident_kb()
	if before == 0:
		push_error("GDBLOOD_LEAK_FAIL: this test reads /proc/self/status, so it needs Linux")
		quit(1)
		return
	for round in ROUNDS:
		_create_and_free()
	var grown := _resident_kb() - before
	# A leaked board of 20 long names is about 2 KB, and there were 50,000, so losing 2% of them fails.
	if grown > 1024:
		push_error("GDBLOOD_LEAK_FAIL: resident memory grew by %d KB" % grown)
		quit(1)
		return
	print("GDBLOOD_LEAK_PASS: %d nodes created and freed, resident memory grew by %d KB"
			% [NODES_PER_ROUND * ROUNDS, grown])
	quit()


func _create_and_free() -> void:
	var nodes: Array[Node] = []
	for i in NODES_PER_ROUND:
		if i % 2 == 0:
			var board := ScoreBoard.new()
			for player in 20:
				board.add_points("a player with a name too long to store inline %d" % player, player)
			nodes.append(board)
		else:
			var spinner := HelloSpinner.new()
			spinner.spin_burst(2.0)
			nodes.append(spinner)
	for node in nodes:
		node.free()


func _resident_kb() -> int:
	# OS.get_static_memory_usage() cannot see memory that Blood allocates. Files in memory do not count:
	# a .NET build of Godot may load 4 MB of its own libraries in the middle of the test.
	var status := FileAccess.open("/proc/self/status", FileAccess.READ)
	while status and not status.eof_reached():
		var line := status.get_line()
		if line.begins_with("RssAnon:"):
			return line.to_int()
	return 0
