@tool
extends EditorPlugin
## For play_test.sh: does in the editor what the words in PLAY_TEST say, one after the other.
##
##   save SCENE       open the scene, change nothing, and save it
##   add SCENE        open the scene, and add a node Added to it
##   title FILE       load the resource, and give it a new title in the editor, as the Inspector does
##   save-all         the same as Scene > Save All Scenes. Says what is still marked as unsaved
##   convert OLD NEW  save the scene or resource in another format
##   show FILE        say what nodes a scene has, or the title of a resource
##   press WORD       a click on what the panel Blood has for the signal, such as gdblood:reopen
##   quit             the same as closing the window and choosing Save & Quit
##   play             the same as F5. Waits for the game to end
##   play_scene       the same as F6
##   change OLD NEW   in the Blood code
##   code FILE        put this in place of the Blood code
##   choose LINK      click on a link in the panel below the editor
##   until FILE       go on when the file is there, from the project's folder

var _steps: Array[String] = []
var _is_busy := false
var _edited: Array[Resource] = []
# What `until` waits for.
var _awaited := ""


func _enter_tree() -> void:
	var file := OS.get_environment("PLAY_TEST_FILE")
	var raw := FileAccess.get_file_as_string(file) if not file.is_empty() else OS.get_environment("PLAY_TEST")
	for line in raw.replace("\r\n", "\n").split("\n", false):
		_steps.append(line)
	print("PLAY_TEST steps: ", _steps.size())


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
		"add":
			EditorInterface.open_scene_from_path(step[1])
			var root := EditorInterface.get_edited_scene_root()
			var added := Node2D.new()
			added.name = "Added"
			root.add_child(added)
			added.owner = root
			EditorInterface.mark_scene_as_unsaved()
		"title":
			var resource := load(step[1])
			resource.set("title", "Edited")
			resource.emit_changed()
			EditorInterface.edit_resource(resource)
			_edited.append(resource)
		"save-all":
			EditorInterface.save_all_scenes()
			for resource in _edited:
				ResourceSaver.save(resource, resource.resource_path)
			print("PLAY_TEST unsaved: ", EditorInterface.get_unsaved_scenes())
		"convert":
			print("PLAY_TEST converted: ", ResourceSaver.save(load(step[1]), step[2]))
		"show":
			var file := load(step[1])
			if file is PackedScene:
				var state: SceneState = file.get_state()
				print("PLAY_TEST has ", range(state.get_node_count()).map(state.get_node_name))
			else:
				print("PLAY_TEST has ", file.get("title"))
		"press":
			var panels := EditorInterface.get_base_control().find_children("Blood", "RichTextLabel", true, false)
			panels[0].meta_clicked.emit(step[1])
			print("PLAY_TEST panel: ", panels[0].get_parsed_text().get_slice("\n", 0))
		"quit":
			# Nothing else after it.
			_quit.call_deferred()
			return
		"play":
			EditorInterface.play_main_scene()
			print("PLAY_TEST plays: ", EditorInterface.is_playing_scene())
		"code":
			DirAccess.copy_absolute(step[1], ProjectSettings.globalize_path("res://").path_join("../space_race/main.blood"))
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


func _quit() -> void:
	# Godot's own node for the whole editor.
	get_tree().root.get_child(0).notification(NOTIFICATION_WM_CLOSE_REQUEST)
	await get_tree().create_timer(1.0).timeout
	for dialog: ConfirmationDialog in get_tree().root.find_children("*", "ConfirmationDialog", true, false):
		if dialog.visible:
			print("PLAY_TEST asks: ", dialog.dialog_text.replace("\n", " "))
			dialog.get_ok_button().pressed.emit()
