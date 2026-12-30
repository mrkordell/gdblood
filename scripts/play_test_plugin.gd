@tool
extends EditorPlugin
## For play_test.sh: does in the editor what the words in PLAY_TEST say, one after the other.
##
##   save SCENE       open the scene, change nothing, and save it
##   play             the same as F5. Waits for the game to end
##   play_scene       the same as F6
##   change OLD NEW   in the Blood code
##   choose LINK      click on a link in the panel below the editor
##   until FILE       go on when the file is there, from the project's folder

var _steps := OS.get_environment("PLAY_TEST").split("\n", false)
var _is_busy := false
# What `until` waits for.
var _awaited := ""


func _process(_delta: float) -> void:
	var files := EditorInterface.get_resource_filesystem()
	if _is_busy or files.is_scanning() or files.get_filesystem() == null or EditorInterface.is_playing_scene():
		return
	if not _awaited.is_empty() and not FileAccess.file_exists(_awaited):
		return
	_awaited = ""
	if _steps.is_empty():
		get_tree().quit()
		return
	var step := _steps[0].split(" ")
	_steps.remove_at(0)
	# A build holds the step up, and draws meanwhile.
	_is_busy = true
	match step[0]:
		"save":
			EditorInterface.open_scene_from_path(step[1])
			EditorInterface.mark_scene_as_unsaved()
			EditorInterface.save_scene()
			print("PLAY_TEST saved ", EditorInterface.get_edited_scene_root().get_child(0).get_class())
		"play":
			EditorInterface.play_main_scene()
			print("PLAY_TEST plays: ", EditorInterface.is_playing_scene())
		"play_scene":
			EditorInterface.play_current_scene()
			print("PLAY_TEST plays the scene: ", EditorInterface.is_playing_scene())
		"choose":
			var panel: RichTextLabel = EditorInterface.get_base_control().find_children("Blood", "RichTextLabel", true, false)[0]
			print("PLAY_TEST panel: ", panel.get_parsed_text().strip_edges().replace("\n", " "))
			panel.meta_clicked.emit(step[1])
		"until":
			_awaited = ProjectSettings.globalize_path("res://").path_join(step[1])
			print("PLAY_TEST waits for ", step[1])
		"change":
			var path := ProjectSettings.globalize_path("res://").path_join("../space_race/main.blood")
			var text := FileAccess.get_file_as_string(path).replace(step[1], step[2])
			FileAccess.open(path, FileAccess.WRITE).store_string(text)
	_is_busy = false
