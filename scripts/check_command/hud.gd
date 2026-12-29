extends Label

func _on_walker_moved(steps: int) -> void:
	text = "Steps: %d" % steps
