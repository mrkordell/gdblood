extends SceneTree

# Ends in a stack overflow, on a thread of its own with `-- thread`. See scripts/crash_log_test.sh.


func _initialize() -> void:
	var mishaps: Object = ClassDB.instantiate("Mishaps")
	if "thread" in OS.get_cmdline_user_args():
		var thread := Thread.new()
		thread.start(mishaps.begin.bind("endless"))
		thread.wait_to_finish()
	else:
		mishaps.begin("endless")
	print("GDBLOOD_STILL_THERE")
	quit()
