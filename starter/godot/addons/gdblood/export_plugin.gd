@tool
extends EditorPlugin
## Builds the game's library before each export, from the editor's window and from the command line.
##
## `gdblood` keeps this file up to date, so changes to it are lost.

var _builder := LibraryBuilder.new()


func _enter_tree() -> void:
	add_export_plugin(_builder)


func _exit_tree() -> void:
	remove_export_plugin(_builder)


class LibraryBuilder:
	extends EditorExportPlugin

	# A plugin cannot stop an export. A library that is not there does, before Godot copies the real one.
	const MISSING := "res://bin/no-library-of-the-present-source"

	func _get_name() -> String:
		return "gdblood"

	func _export_begin(features: PackedStringArray, is_debug: bool, _path: String, _flags: int) -> void:
		if not (OS.has_feature("linux") and "linux" in features and Engine.get_architecture_name() in features):
			_say(EditorExportPlatform.EXPORT_MESSAGE_WARNING,
					"gdblood cannot build for this platform here, so the library goes out as it is.")
			return
		var project := ProjectSettings.globalize_path("res://")
		var program := _find_program(project)
		if program.is_empty():
			_stop("There is no gdblood in a folder above %s to build the library with." % project)
			return
		print("gdblood: building the library for this export")
		var output := []
		var arguments := ["build", "--debug" if is_debug else "--exports", "--in", project]
		if OS.execute(program, arguments, output, true) != 0:
			_stop("".join(output).strip_edges().trim_prefix("gdblood: "))

	func _stop(reason: String) -> void:
		_say(EditorExportPlatform.EXPORT_MESSAGE_ERROR, reason)
		add_shared_object(MISSING, [], "")

	func _say(kind: EditorExportPlatform.ExportMessageType, text: String) -> void:
		get_export_platform().add_message(kind, "gdblood", text)

	# In a game's workspace it is `gdblood/gdblood`, in gdblood's own `gdblood`.
	func _find_program(project: String) -> String:
		var folder := project.trim_suffix("/")
		while folder != folder.get_base_dir():
			folder = folder.get_base_dir()
			for program: String in [folder.path_join("gdblood/gdblood"), folder.path_join("gdblood")]:
				if FileAccess.file_exists(program):
					return program
		return ""
