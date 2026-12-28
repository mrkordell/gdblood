extends SceneTree

# Quits while jobs run: with `stubborn`, one that never asks whether it should stop.

func _init() -> void:
	var runner := JobRunner.new()
	root.add_child(runner)
	runner.wait_for_cancel()
	runner.play(100000000)
	if "stubborn" in OS.get_cmdline_user_args():
		runner.sleep(20000)
	await process_frame
	await process_frame
	quit()
