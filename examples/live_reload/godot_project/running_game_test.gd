extends SceneTree

# Godot reloads extensions in the editor only. A running game says so and goes on with its build.

func _init() -> void:
	var status := GDExtensionManager.reload_extension("res://live_reload.gdextension")
	var stage: Node = ClassDB.instantiate(&"ReloadStage")
	var goes_on: bool = stage.call(&"build") == "before"
	stage.free()
	if status == GDExtensionManager.LOAD_STATUS_FAILED and goes_on:
		print("GDBLOOD_NO_RELOAD_IN_GAME_OK")
		quit()
	else:
		print("GDBLOOD_NO_RELOAD_IN_GAME_FAILED: status %d, goes on %s" % [status, goes_on])
		quit(1)
