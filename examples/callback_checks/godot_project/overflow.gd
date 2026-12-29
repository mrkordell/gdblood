extends SceneTree

# Ends in a stack overflow, on a thread of its own with `-- thread`, or as `abort()` does with `-- abort`. See scripts/crash_log_test.sh.


func _initialize() -> void:
	var mishaps: Object = ClassDB.instantiate("Mishaps")
	if "thread" in OS.get_cmdline_user_args():
		var thread := Thread.new()
		thread.start(mishaps.begin.bind("endless"))
		thread.wait_to_finish()
	elif "abort" in OS.get_cmdline_user_args():
		OS.execute("kill", ["-ABRT", str(OS.get_process_id())])
		# Another thread may get the signal, and `abort()` never returns. A line that Godot writes now would land on the report.
		OS.delay_msec(10000)
	else:
		mishaps.begin("endless")
	print("GDBLOOD_STILL_THERE")
	quit()
