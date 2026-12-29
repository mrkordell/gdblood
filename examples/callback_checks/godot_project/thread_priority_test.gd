extends SceneTree

# Every thread that Blood starts in a game runs at nice 10: a job, those that help it or a method in `par_map`, and one of
# the author's own that is not urgent. The game's own thread stays as it is.
#
# With `-- normal` nothing is lowered from the start, and this has to fail.

const LOWERED := 10
const PIECES := 5000

var _failures := 0


func _initialize() -> void:
	await _check()
	print("GDBLOOD_PRIORITY_PASS" if _failures == 0 else "GDBLOOD_PRIORITY_FAIL")
	quit(_failures)


func _expect(holds: bool, what: String) -> void:
	if not holds:
		_failures += 1
		printerr("not so: ", what)


func _check() -> void:
	var runner := JobRunner.new()
	if "normal" in OS.get_cmdline_user_args():
		runner.stop_lowering()
	# The first is the thread that asks. The others are the pool's, which this very call starts.
	var in_method: Array = runner.nice_in_method(PIECES)
	var game: int = in_method[0]
	if OS.get_name() != "Linux":
		_expect(game == -100, "only Linux tells")
		runner.free()
		return
	var lowered := maxi(game, LOWERED)
	if game >= LOWERED:
		print("Godot itself runs at nice %d, so a thread that is not lowered goes unseen" % game)
		_expect(OS.get_environment("CI") != "true", "CI has to see it")
	_expect_all(in_method.slice(1), lowered, "par_map in a method")

	runner.ask_nice(PIECES)
	while runner.is_running():
		await process_frame
	await process_frame
	var in_job := Array(runner.take_heard()).map(func(nice: String) -> int: return nice.to_int())
	_expect_all(in_job.slice(0, 1), lowered, "a job")
	_expect_all(in_job.slice(1), lowered, "par_map in a job")

	_expect(runner.nice_of_own_thread(false) == lowered, "a thread of the author's own is lowered")
	_expect(runner.nice_of_own_thread(true) == game, "an urgent one is not")
	_expect(runner.nice_of_own_thread(false) == lowered, "only one thread is urgent")
	_expect(runner.nice_in_method(1)[0] == game, "the game's own thread stays as it was")
	runner.stop_lowering()
	_expect(runner.nice_of_own_thread(false) == game, "none is lowered once the author says so")
	runner.free()


func _expect_all(nices: Array, wanted: int, what: String) -> void:
	_expect(not nices.is_empty(), what + ": no thread of its own")
	_expect(nices.all(func(nice: int) -> bool: return nice == wanted), "%s: nice %d, not %s" % [what, wanted, nices.slice(0, 20)])
