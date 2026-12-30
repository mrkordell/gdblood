# Written by gdblood. It keeps this file up to date, so changes to it are lost.
@tool
extends EditorPlugin
## Builds the game's library before each export, from the editor's window and from the command line.

var _builder := LibraryBuilder.new()
var _colours := BloodColours.new()


static func strip_blood_script(source: String) -> String:
	return LibraryBuilder.strip_blood_script(source)


func _enter_tree() -> void:
	add_export_plugin(_builder)
	var script_editor := EditorInterface.get_script_editor()
	if script_editor != null:
		script_editor.register_syntax_highlighter(_colours)


func _exit_tree() -> void:
	remove_export_plugin(_builder)
	var script_editor := EditorInterface.get_script_editor()
	if script_editor != null:
		script_editor.unregister_syntax_highlighter(_colours)


class LibraryBuilder:
	extends EditorExportPlugin

	# A plugin cannot stop an export. A library that is not there does, before Godot copies the real one.
	const MISSING := "res://bin/no-library-of-the-present-source"
	# What `library_source.sh check` answers for a library that a build may replace.
	const OUTDATED := 3
	# Where Godot keeps the scenes and resources it converted for exports.
	const CONVERTED := ".godot/exported"
	# The same words and the same list of files as in the command's `own_files.sh`: what we delete or replace has them.
	const MARK := "Written by gdblood."
	const LIST := ".made-by-gdblood"

	var _began := 0
	var _export_path := ""
	# The library of this export for each `.gdextension` file, in a folder that nothing else writes to.
	var _libraries := {}
	var _folder := ""
	var _has_old_editor := false

	func _get_name() -> String:
		return "gdblood"

	func _export_begin(features: PackedStringArray, is_debug: bool, path: String, _flags: int) -> void:
		_export_path = path
		_libraries.clear()
		_began = int(Time.get_unix_time_from_system())
		_has_old_editor = false
		_folder = ""
		var configs := {}
		for extension in FileAccess.get_file_as_string("res://.godot/extension_list.cfg").split("\n", false):
			var config := ConfigFile.new()
			if config.load(extension) == OK and config.get_value("configuration", "entry_symbol", "") == "gdblood_library_init":
				configs[extension] = config
		if configs.is_empty():
			return
		var editor_libraries := ""
		for extension: String in configs:
			var library := _find_library(extension, configs[extension], OS.has_feature)
			var reason := "%s names no library for the editor." % extension
			if not library.is_empty():
				library = ProjectSettings.globalize_path(library)
				reason = _check_editor(library)
			if not reason.is_empty():
				_has_old_editor = true
				_stop(reason)
				return
			editor_libraries += FileAccess.get_sha256(library) + "\n"
		# Godot only converts a scene again when its file changes, not when the classes in it do.
		var stale := _forget_converted() if _read_converted_by() != editor_libraries else ""
		if stale.is_empty():
			stale = _write_converted_by(editor_libraries)
		if not stale.is_empty():
			_stop(stale)
			return
		for extension: String in configs:
			var reason := _prepare(extension, configs[extension], features, "debug" if is_debug else "release")
			if not reason.is_empty():
				_stop(reason)
				return

	# Godot fails an export that names a file which does not exist.
	func _stop(reason: String) -> void:
		add_shared_object(MISSING, [], "")
		_fail(reason)

	# Godot's own plugin has just named the library in the project for this file. Any command may replace that one before
	# Godot copies it, even with a debug build. Godot copies in the order of the names, so this one replaces it.
	# For `.blood` files inside the project, strip implementation source code and skip generated/manifest files.
	func _export_file(path: String, _type: String, _features: PackedStringArray) -> void:
		if path in _libraries:
			add_shared_object(_libraries[path], [], "")
			return
		if path.contains("/gdblood_generated/") or path.contains("/.gdblood/") or path.ends_with("/package.blood") or path == "res://package.blood":
			skip()
			return
		if path.ends_with(".blood"):
			var stripped := LibraryBuilder.strip_blood_script(FileAccess.get_file_as_string(path))
			if stripped.is_empty():
				skip()
			else:
				add_file(path, stripped.to_utf8_buffer(), false)
				skip()

	# Reduces a `.blood` script file to a tiny metadata header (class, base, exported fields, signals)
	# with zero function bodies or game logic, so exported packs never ship `.blood` source code.
	static func strip_blood_script(source: String) -> String:
		if source.is_empty() or not source.contains(".State"):
			return ""
		var lines := source.split("\n")
		var out := PackedStringArray(["// exported Blood script metadata"])
		var cls_name := ""
		var base_type := ""
		var is_script := false
		var is_global := false
		var in_state := false
		var brace_depth := 0
		var pending_export := ""
		var signals := PackedStringArray()
		var i := 0
		while i < lines.size():
			var trimmed := lines[i].strip_edges()
			if not in_state:
				if trimmed == "/// @script":
					is_script = true
				elif trimmed == "/// @script global":
					is_script = true
					is_global = true
				elif trimmed == "/// @global":
					is_global = true
				elif trimmed.contains("struct ") and trimmed.contains(".State") and trimmed.contains("{"):
					var after_struct := trimmed.get_slice("struct ", 1)
					var before_state := after_struct.get_slice(".State", 0).strip_edges()
					cls_name = before_state.get_slice(".", before_state.get_slice_count(".") - 1)
					in_state = true
					brace_depth = trimmed.count("{") - trimmed.count("}")
					if is_script:
						out.append("/// @script global" if is_global else "/// @script")
					elif is_global:
						out.append("/// @global")
					out.append("@derive(gdblood.Class)")
					out.append("pub struct %s.State {" % cls_name)
					if brace_depth <= 0:
						out.append("}")
						in_state = false
				elif trimmed.contains("@derive(") and trimmed.contains("Signal"):
					var sig_line := lines[i + 1].strip_edges() if i + 1 < lines.size() else ""
					if sig_line.contains("struct ") and sig_line.contains("{"):
						signals.append(trimmed)
						signals.append(sig_line)
						i += 1
				elif trimmed.is_empty():
					is_script = false
					is_global = false
			else:
				brace_depth += trimmed.count("{") - trimmed.count("}")
				if trimmed.begins_with("pub node:"):
					var rest := trimmed.substr("pub node:".length()).strip_edges().get_slice(" ", 0).trim_suffix(",")
					base_type = rest.trim_prefix("gdblood.")
					out.append("    pub node: gdblood.%s" % base_type)
				elif trimmed.contains("Class(") and trimmed.contains("export"):
					if trimmed.contains("pub "):
						out.append("    " + trimmed.get_slice("=", 0).strip_edges())
					else:
						pending_export = trimmed
				elif not pending_export.is_empty() and trimmed.begins_with("pub "):
					out.append("    " + pending_export + " " + trimmed.get_slice("=", 0).strip_edges())
					pending_export = ""
				if brace_depth <= 0:
					out.append("}")
					in_state = false
			i += 1
		if cls_name.is_empty() or base_type.is_empty():
			return ""
		for s_line in signals:
			out.append(s_line)
		return "\n".join(out) + "\n"

	func _export_end() -> void:
		for library: String in _libraries.values():
			var exported := _find_wrong_library(library)
			if exported.is_empty():
				continue
			var reason := "%s has another %s than the one that was built for this export." % [exported, library.get_file()]
			if exported.get_file() == library.get_file():
				reason = "%s is not the library that was built for this export." % exported
			var renamed := exported + ".wrong"
			var number := 1
			while FileAccess.file_exists(renamed) or DirAccess.dir_exists_absolute(renamed):
				number += 1
				renamed = "%s.wrong%d" % [exported, number]
			if DirAccess.rename_absolute(exported, renamed) == OK:
				reason += " It is now called %s, so that nobody ships it." % renamed.get_file()
			else:
				reason += " Do not ship it."
			_fail(reason + " Another plugin may have added it. Export again without that one.")
		_libraries.clear()
		if not _folder.is_empty():
			_remove_own_folder(_folder)
			_folder = ""
		if _has_old_editor:
			# Godot has gone on and converted scenes all the same. If they cannot go now, the next export says so.
			_write_converted_by("")
			_forget_converted()

	# Returns the file of this export that has something else in place of `library`: the exported library, or the zip.
	func _find_wrong_library(library: String) -> String:
		var is_zip := _export_path.ends_with("zip")
		var exported := _export_path if is_zip else _export_path.get_base_dir().path_join(library.get_file())
		# One from an earlier export is no part of this one.
		if not FileAccess.file_exists(exported) or FileAccess.get_modified_time(exported) < _began:
			return ""
		if not is_zip:
			return "" if FileAccess.get_sha256(exported) == FileAccess.get_sha256(library) else exported
		var zip := ZIPReader.new()
		if zip.open(exported) != OK:
			return exported
		for file in zip.get_files():
			if file.get_file() == library.get_file() and zip.read_file(file) != FileAccess.get_file_as_bytes(library):
				return exported
		return ""

	# Godot ignores errors of plugins: a pack alone, or an export with a wrong library, would end with exit code 0. A
	# call that is deferred here runs after Godot has set its own code. In the editor's window the message is enough.
	func _fail(reason: String) -> void:
		get_export_platform().add_message(EditorExportPlatform.EXPORT_MESSAGE_ERROR, "gdblood", reason)
		if Array(OS.get_cmdline_args()).any(func(argument: String) -> bool: return argument.begins_with("--export-")):
			(Engine.get_main_loop() as SceneTree).quit.call_deferred(1)

	# The editor converts the scenes, with the classes of the library it runs. It drops a value whose field that one does not
	# have, and says nothing. Returns why this export would be wrong, or nothing.
	func _check_editor(library: String) -> String:
		var project := ProjectSettings.globalize_path("res://")
		var workspace := _folder_with(project, "workspace.blood")
		var script := _find_gdblood(project).path_join("scripts/library_source.sh")
		if workspace.is_empty() or not FileAccess.file_exists(script):
			return "There is no gdblood in a folder above %s to check the library with." % project
		var output := []
		if _run(script, ["check", workspace, library, "any"], output) != 0:
			return "The editor's library does not match the source, so values in scenes could get lost. Run `gdblood build`, then export again. " \
					+ "".join(output).strip_edges()
		if _run(script, ["loaded", library, str(OS.get_process_id())], output) != 0:
			return "".join(output).strip_edges() + " Values in scenes could get lost. Restart Godot, then export again."
		return ""

	# Deletes what Godot converted, by the names it gives such files, in the folders with numbers for names that it makes.
	# They cannot have our list, so the place has to be the project's own. Returns why old scenes would be exported, or
	# nothing.
	func _forget_converted() -> String:
		var project := ProjectSettings.globalize_path("res://")
		var converted := project.path_join(CONVERTED)
		var is_ours := _is_without_links(project, CONVERTED)
		var file_name := RegEx.create_from_string("^(file_cache|export-[0-9a-f]{32}-.*)$")
		for folder in DirAccess.get_directories_at(converted) if DirAccess.dir_exists_absolute(converted) else PackedStringArray():
			if not folder.is_valid_int():
				continue
			var path := converted.path_join(folder)
			for file in DirAccess.get_files_at(path):
				if file_name.search(file) == null:
					continue
				if not is_ours or not _is_without_links(converted, folder) or DirAccess.remove_absolute(path.path_join(file)) != OK:
					return "Godot has scenes in %s that an older library may have converted, and values in them could be lost. gdblood cannot delete them%s. Delete that folder yourself, then export again." \
							% [converted, "" if is_ours else ", because there is a link in the path"]
			if is_ours and _is_without_links(converted, folder) and _is_empty(path):
				DirAccess.remove_absolute(path)
		return ""

	# The hashes of the editor's libraries that converted what Godot has now. Nothing when that is not known.
	func _read_converted_by() -> String:
		var note := _converted_by()
		return FileAccess.get_file_as_string(note).trim_prefix(MARK + "\n") if FileAccess.file_exists(note) else ""

	func _write_converted_by(libraries: String) -> String:
		var note := _converted_by()
		var workspace := _folder_with(ProjectSettings.globalize_path("res://"), "workspace.blood")
		if workspace.is_empty():
			return ""  # Then the check has failed already.
		if not _is_without_links(workspace, ".gdblood") or (FileAccess.file_exists(note) and not _is_marked(note)):
			return "Nothing shows that gdblood wrote %s, or there is a link in the path. Move it away, then export again." % note
		DirAccess.make_dir_recursive_absolute(note.get_base_dir())
		var file := FileAccess.open(note, FileAccess.WRITE)
		if file == null or not file.store_string(MARK + "\n" + libraries):
			return "%s cannot be written." % note
		return ""

	func _converted_by() -> String:
		var project := ProjectSettings.globalize_path("res://")
		return _folder_with(project, "workspace.blood").path_join(".gdblood/converted-" + project.md5_text())

	func _find_gdblood(project: String) -> String:
		var gdblood := _folder_with(project, "gdblood/gdblood").path_join("gdblood")
		if FileAccess.file_exists(gdblood.path_join("gdblood")):
			return gdblood
		return _folder_with(project, "gdblood")  # In gdblood's own folder.

	# Returns why the export cannot have the library, or nothing.
	func _prepare(extension: String, config: ConfigFile, features: PackedStringArray, kind: String) -> String:
		var library := _find_library(extension, config, func(tag: String) -> bool: return tag in features)
		if library.is_empty():
			return "%s names no library for this platform." % extension
		var project := ProjectSettings.globalize_path("res://")
		var workspace := _folder_with(project, "workspace.blood")
		var gdblood := _find_gdblood(project)
		if workspace.is_empty() or gdblood.is_empty():
			return "There is no gdblood in a folder above %s to check the library with." % project
		if not _is_without_links(workspace, ".gdblood/export"):
			return "There is a link in the path %s, where gdblood writes and deletes files. Put a folder there instead." % workspace.path_join(".gdblood/export")
		var own := _make_folder(workspace.path_join(".gdblood/export")).path_join(library.get_file())
		if own in _libraries.values():
			return "%s and %s both have a library called %s, and an export has room for one. Rename one of them." \
					% [_libraries.find_key(own), extension, library.get_file()]
		if not _list_own_files(own.get_file()):
			return "Nothing shows that gdblood made %s, or it cannot be written. Move that folder away, then export again." % _folder
		var in_project := ProjectSettings.globalize_path(library)
		var script := gdblood.path_join("scripts/library_source.sh")
		var output := []
		var answer := _run(script, ["check", workspace, in_project, kind], output)
		if answer != 0 and answer != OUTDATED:
			return "".join(output).strip_edges()
		if answer == 0:
			_copy_library(in_project, own)
			# It may have been replaced while it was copied.
			if _run(script, ["check", workspace, own, kind], output) == 0:
				_libraries[extension] = own
				return ""
			_remove_library(own)
		if not (OS.has_feature("linux") and "linux" in features and Engine.get_architecture_name() in features):
			return "".join(output).strip_edges() + " gdblood cannot build it on this computer."
		var build := ["build", extension.get_file().get_basename(), "--" + kind, "--to", own, "--in", project]
		output.clear()
		var notice := _show_notice("Building the Blood library for this export…")
		answer = _run(gdblood.path_join("gdblood"), build, output)
		RenderingServer.free_rid(notice)
		if answer != 0:
			return "".join(output).strip_edges().trim_prefix("gdblood: ")
		output.clear()
		if _run(script, ["check", workspace, own, kind], output) != 0:
			return "".join(output).strip_edges()
		if not FileAccess.file_exists(in_project):
			# Godot also copies that one, and fails without it.
			output.clear()
			if _run(script, ["own", in_project], output) != 0:
				return "".join(output).strip_edges()
			DirAccess.make_dir_recursive_absolute(in_project.get_base_dir())
			_copy_library(own, in_project)
			if FileAccess.get_sha256(in_project) != FileAccess.get_sha256(own):
				_remove_library(in_project)
				return "%s could not be written whole. Is the disk full?" % in_project
		_libraries[extension] = own
		return ""

	func _copy_library(from: String, to: String) -> void:
		for ending: String in [".made-from", ""]:
			DirAccess.copy_absolute(from + ending, to + ending)

	func _remove_library(library: String) -> void:
		for ending: String in ["", ".made-from"]:
			if FileAccess.file_exists(library + ending):
				DirAccess.remove_absolute(library + ending)

	# Several Godots may export at once. One that crashed has left its folder. Without /proc nobody knows who still runs.
	func _make_folder(parent: String) -> String:
		if not _folder.is_empty():
			return _folder
		_folder = parent.path_join(str(OS.get_process_id()))
		for process in DirAccess.get_directories_at(parent) if DirAccess.dir_exists_absolute(parent) else PackedStringArray():
			var is_over := DirAccess.dir_exists_absolute("/proc/self") and not DirAccess.dir_exists_absolute("/proc/" + process)
			if process.is_valid_int() and (is_over or process == _folder.get_file()):
				_remove_own_folder(parent.path_join(process))
		return _folder

	# Before the files are there, so that whoever stops this export leaves none that is not in the list.
	func _list_own_files(library: String) -> bool:
		var list := _folder.path_join(LIST)
		if not DirAccess.dir_exists_absolute(_folder):
			DirAccess.make_dir_recursive_absolute(_folder)
		elif not _is_marked(list):
			return false
		var text := FileAccess.get_file_as_string(list) if FileAccess.file_exists(list) else ""
		if text.is_empty():
			text = MARK + " It deletes the files with these names, and the folder if nothing else is in it.\n"
		var file := FileAccess.open(list, FileAccess.WRITE)
		return file != null and file.store_string("%sfile %s\nfile %s.made-from\n" % [text, library, library])

	# Deletes the files that the list in a folder of an export names, and the folder if it is empty then. Without a list,
	# or behind a link, the folder is not ours. Godot takes an empty path for the project's own folder.
	func _remove_own_folder(folder: String) -> void:
		var list := folder.path_join(LIST)
		var workspace := folder.trim_suffix("/.gdblood/export/" + folder.get_file())
		if workspace == folder or not _is_without_links(workspace, folder.trim_prefix(workspace + "/")) or not _is_marked(list):
			print("gdblood leaves %s, since nothing shows that gdblood made it." % folder)
			return
		for line in FileAccess.get_file_as_string(list).split("\n"):
			var file := line.trim_prefix("file ")
			if file != line and not file.is_empty() and file == file.get_file() and FileAccess.file_exists(folder.path_join(file)):
				DirAccess.remove_absolute(folder.path_join(file))
		DirAccess.remove_absolute(list)
		if _is_empty(folder):
			DirAccess.remove_absolute(folder)

	# A full disk leaves an empty file, which nobody can lose.
	func _is_marked(file: String) -> bool:
		if not FileAccess.file_exists(file):
			return false
		var text := FileAccess.get_file_as_string(file)
		return text.begins_with(MARK) or (text.is_empty() and FileAccess.get_open_error() == OK)

	func _is_empty(folder: String) -> bool:
		var around := DirAccess.open(folder)
		if around == null:
			return false
		around.include_hidden = true
		return around.get_files().is_empty() and around.get_directories().is_empty()

	# Whether no part of `path` below `folder` is a link, behind which the files are somebody else's.
	func _is_without_links(folder: String, path: String) -> bool:
		for part in path.split("/"):
			var around := DirAccess.open(folder)
			if around == null:
				return true  # Nothing is there yet.
			if around.is_link(part):
				return false
			folder = folder.path_join(part)
		return true

	# Godot gives the whole line to a shell, with each argument in double quotes and nothing in it escaped.
	func _run(program: String, arguments: Array, output: Array) -> int:
		var line := PackedStringArray()
		for text: String in [program] + arguments:
			if not OS.has_feature("windows"):
				for letter: String in ["\\", "\"", "$", "`"]:
					text = text.replace(letter, "\\" + letter)
			line.append(text)
		return OS.execute(line[0], line.slice(1), output, true)

	# As Godot does: of the lines whose tags all fit, the one with most.
	func _find_library(extension: String, config: ConfigFile, has_tag: Callable) -> String:
		var best := ""
		var best_count := 0
		if config.has_section("libraries"):
			for key in config.get_section_keys("libraries"):
				var tags := key.split(".")
				if tags.size() > best_count and Array(tags).all(has_tag):
					best = config.get_value("libraries", key)
					best_count = tags.size()
		return best if best.is_empty() or not best.is_relative_path() else extension.get_base_dir().path_join(best)

	func _folder_with(folder: String, file: String) -> String:
		folder = folder.trim_suffix("/")
		while true:
			if FileAccess.file_exists(folder.path_join(file)):
				return folder
			if folder == folder.get_base_dir():
				return ""
			folder = folder.get_base_dir()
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


class BloodColours extends EditorSyntaxHighlighter:
	const WORDS := "namespace use pub priv fn struct enum trait impl let mut move linear needs fails provide test layer const type derive service bundle"
	const FLOW := "if else match for in loop while return continue break is catch fail try defer errdefer fork ensures"
	const TYPES := "u8 u16 u32 u64 i8 i16 i32 i64 f32 f64 bool str Vec Map Set Option Result Self"
	var _words := RegEx.create_from_string("(?<comment>//.*)|(?<string>\"(?:\\\\.|[^\"\\\\])*\"?)|(?<mark>@[\\w.]+)|(?<number>\\b\\d[\\w.]*)|(?<call>\\w+(?=\\())|(?<word>[A-Za-z_]\\w*)|(?<symbol>[^\\w\\s\"/@]+|/)")

	func _get_name() -> String:
		return "Blood"

	func _get_supported_languages() -> PackedStringArray:
		return PackedStringArray(["Blood"])

	func _create() -> EditorSyntaxHighlighter:
		return BloodColours.new()

	func _colour(name: String) -> Color:
		var settings := EditorInterface.get_editor_settings()
		if settings == null:
			return Color.WHITE
		var key := "text_editor/theme/highlighting/%s_color" % name
		return settings.get_setting(key) if settings.has_setting(key) else Color.WHITE

	func _get_line_syntax_highlighting(line: int) -> Dictionary:
		var found := {}
		var edit := get_text_edit()
		if edit == null:
			return found
		for part in _words.search_all(edit.get_line(line)):
			var kind: String = part.names.keys()[0]
			for name in part.names:
				if part.get_start(name) >= 0:
					kind = name
			var word := part.get_string()
			if word in FLOW.split(" "):
				kind = "control_flow_keyword"
			elif word in WORDS.split(" "):
				kind = "keyword"
			elif word in TYPES.split(" "):
				kind = "base_type"
			else:
				kind = {"mark": "keyword", "call": "function", "word": "text"}.get(kind, kind)
			found[part.get_start()] = {"color": _colour(kind)}
		return found
