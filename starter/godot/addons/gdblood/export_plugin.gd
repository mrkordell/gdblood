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
	# What `library_source.sh check` answers for a library that a build may replace.
	const OUTDATED := 3

	var _failed_path := ""
	var _began := 0

	func _get_name() -> String:
		return "gdblood"

	func _export_begin(features: PackedStringArray, is_debug: bool, path: String, _flags: int) -> void:
		_failed_path = ""
		_began = int(Time.get_unix_time_from_system())
		for extension in FileAccess.get_file_as_string("res://.godot/extension_list.cfg").split("\n", false):
			var config := ConfigFile.new()
			if config.load(extension) != OK or config.get_value("configuration", "entry_symbol", "") != "gdblood_library_init":
				continue
			var reason := _prepare(extension, config, features, "debug" if is_debug else "release")
			if not reason.is_empty():
				_failed_path = path
				get_export_platform().add_message(EditorExportPlatform.EXPORT_MESSAGE_ERROR, "gdblood", reason)
				add_shared_object(MISSING, [], "")
				return

	# Godot leaves a program and a pack that look finished, and for a pack alone it even reports success.
	func _export_end() -> void:
		if _failed_path.is_empty():
			return
		for file: String in [_failed_path, _failed_path.get_basename() + ".pck"]:
			# One from an earlier export is no part of this one.
			if FileAccess.file_exists(file) and FileAccess.get_modified_time(file) >= _began:
				DirAccess.remove_absolute(file)
				printerr("gdblood: removed %s, because the export failed" % file)

	# Returns why the export cannot have the library, or nothing.
	func _prepare(extension: String, config: ConfigFile, features: PackedStringArray, kind: String) -> String:
		var library := _find_library(config, features)
		if library.is_empty():
			return "%s names no library for this platform." % extension
		var project := ProjectSettings.globalize_path("res://")
		var workspace := _folder_above(project, "workspace.blood")
		var gdblood := _folder_above(project, "gdblood/gdblood").path_join("gdblood")
		if not FileAccess.file_exists(gdblood.path_join("gdblood")):
			gdblood = _folder_above(project, "gdblood")  # In gdblood's own folder.
		if workspace.is_empty() or gdblood.is_empty():
			return "There is no gdblood in a folder above %s to check the library with." % project
		var check := ["check", workspace, ProjectSettings.globalize_path(library), kind]
		var output := []
		var answer := OS.execute(gdblood.path_join("scripts/library_source.sh"), check, output, true)
		if answer != OUTDATED:
			return "" if answer == 0 else "".join(output).strip_edges()
		if not (OS.has_feature("linux") and "linux" in features and Engine.get_architecture_name() in features):
			return "".join(output).strip_edges() + " gdblood cannot build it on this computer."
		var build := ["build", extension.get_file().get_basename(), "--debug" if kind == "debug" else "--exports", "--in", project]
		output.clear()
		var notice := _show_notice("Building the Blood library for this export…")
		answer = OS.execute(gdblood.path_join("gdblood"), build, output, true)
		RenderingServer.free_rid(notice)
		if answer != 0:
			return "".join(output).strip_edges().trim_prefix("gdblood: ")
		output.clear()
		return "" if OS.execute(gdblood.path_join("scripts/library_source.sh"), check, output, true) == 0 else "".join(output).strip_edges()

	# As Godot does: of the lines whose tags all fit, the one with most.
	func _find_library(config: ConfigFile, features: PackedStringArray) -> String:
		var best := ""
		var best_count := 0
		if config.has_section("libraries"):
			for key in config.get_section_keys("libraries"):
				var tags := key.split(".")
				if tags.size() > best_count and Array(tags).all(func(tag: String) -> bool: return tag in features):
					best = config.get_value("libraries", key)
					best_count = tags.size()
		return best

	func _folder_above(folder: String, file: String) -> String:
		folder = folder.trim_suffix("/")
		while folder != folder.get_base_dir():
			folder = folder.get_base_dir()
			if FileAccess.file_exists(folder.path_join(file)):
				return folder
		return ""

	# The editor stands still during the build, and what a Control shows waits for the next frame. So this draws at once.
	func _show_notice(text: String) -> RID:
		print("gdblood: ", text)
		var item := RenderingServer.canvas_item_create()
		if DisplayServer.get_name() == "headless":
			return item
		var window := EditorInterface.get_base_control().get_last_exclusive_window()
		var font := ThemeDB.fallback_font
		var size := roundi(20 * EditorInterface.get_editor_scale())
		var box := Rect2(Vector2.ZERO, font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size) + Vector2(2, 2) * size)
		box.position = ((Vector2(window.size) - box.size) / 2).round()
		RenderingServer.canvas_item_set_parent(item, window.find_world_2d().canvas)
		RenderingServer.canvas_item_set_z_index(item, RenderingServer.CANVAS_ITEM_Z_MAX)
		RenderingServer.canvas_item_add_rect(item, box, Color(0.1, 0.1, 0.12))
		font.draw_string(item, box.position + Vector2(size, size + font.get_ascent(size)), text, HORIZONTAL_ALIGNMENT_LEFT, -1, size)
		RenderingServer.force_draw()
		return item
