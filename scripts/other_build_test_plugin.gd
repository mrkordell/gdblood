@tool
extends EditorPlugin
## For verify.sh: replaces the library in the project after the export has checked it and before Godot copies it, as
## `gdblood watch` can. With OTHER_BUILD_LATE set it also adds that library to the export after gdblood's own.

var _other := OtherBuild.new()


func _enter_tree() -> void:
	add_export_plugin(_other)


func _exit_tree() -> void:
	remove_export_plugin(_other)


class OtherBuild:
	extends EditorExportPlugin

	func _get_name() -> String:
		return "other_build"

	func _export_begin(_features: PackedStringArray, _is_debug: bool, _path: String, _flags: int) -> void:
		var library := ProjectSettings.globalize_path("res://bin/libspace_race.debug.so")
		DirAccess.copy_absolute(library, library + ".new")
		var file := FileAccess.open(library + ".new", FileAccess.READ_WRITE)
		file.seek_end()
		file.store_string("another build")
		file.close()
		DirAccess.rename_absolute(library + ".new", library)
		print("OTHER_BUILD")

	func _export_file(path: String, _type: String, _features: PackedStringArray) -> void:
		if path == "res://space_race.gdextension" and OS.has_environment("OTHER_BUILD_LATE"):
			add_shared_object("res://bin/libspace_race.debug.so", [], "")
