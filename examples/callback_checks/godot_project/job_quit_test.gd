extends SceneTree

# Quits while more jobs run than usual, because none of them ends: with `stubborn`, one that never asks whether it should stop.

func _init() -> void:
	var runner := JobRunner.new()
	root.add_child(runner)
	if "stubborn" in OS.get_cmdline_user_args():
		runner.sleep(20000)
	for i in 17:
		runner.wait_for_cancel()
	# One reads values of two objects.
	var chronicle := Chronicle.new()
	var binder := Binder.new()
	chronicle.write(1000)
	binder.bind(1000, 3)
	chronicle.leaf_with(binder, 20000)
	runner.play(100000000)
	while runner.progress() == 0.0:
		await process_frame
	await process_frame
	await process_frame
	quit()
