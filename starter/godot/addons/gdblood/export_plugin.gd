# Written by gdblood. It keeps this file up to date, so changes to it are lost.
@tool
extends EditorPlugin
## Builds the game's library when somebody opens the project or presses Play, and before each export. Nobody has to run a
## command first.

const RunningBuild := preload("running_build.gd")
const BuildPanel := preload("build_panel.gd")
const SceneGuard := preload("scene_guard.gd")
const SourceHash := preload("source_hash.gd")
# What the command `gdblood` ends with if there is no Blood to build with.
const NO_BLOOD := 127
# And without Apple's tools on a Mac.
const NO_COMPILER := 126
const XCODE_SELECT := "/usr/bin/xcode-select"
# Stored in `_skipped_source` when somebody chose to play the existing library and `gdblood` itself is not installed to hash the source.
const UNKNOWN_SOURCE := "unknown"
# For the next start of the editor: Godot may quit right after it could not save a file.
const COPIES := "res://.godot/gdblood_copies.cfg"

var _builder := LibraryBuilder.new()
var _colours := BloodColours.new()
var _panel: BuildPanel
var _guard := SceneGuard.new()
var _is_building := false
# The builds that started when somebody came back to Godot.
var _early_builds: Array[int] = []
# Whether the editor began without the classes of the present source, so that Godot may hold stand-ins for some.
var _began_behind := false
# The files that the editor could not save, and where it put what it has of them.
var _copies := {}
var _copy_reason := ""
# When Godot last asked this plugin to save.
var _saved_in_frame := -1
# The SHA-256 of the library that this editor loaded for each `.gdextension` file, where the system does not say which it runs.
var _loaded := {}
# The source that somebody wants to play an older library with, because this computer has no Blood.
var _skipped_source := ""
# Status from the most recent missing-Blood onboarding check (`"outdated"`, `"unverified"`, `"missing_library"`, or `""`).
var _missing_blood_status := ""
# True when the editor is running a verified prebuilt library without Blood/gdblood installed.
var _using_prebuilt := false
# Runs while somebody installs Apple's tools.
var _tools_timer: Timer


static func strip_blood_script(source: String) -> String:
	return LibraryBuilder.strip_blood_script(source)


func _enter_tree() -> void:
	_builder.is_running = _is_running
	add_export_plugin(_builder)
	var script_editor := EditorInterface.get_script_editor()
	if script_editor != null:
		script_editor.register_syntax_highlighter(_colours)
	_panel = BuildPanel.new()
	_panel.old_build_chosen.connect(_use_old_build)
	_panel.reopening_chosen.connect(_reopen)
	_panel.tools_chosen.connect(_install_tools)
	add_control_to_bottom_panel(_panel, "Blood")
	_guard.copied.connect(_say_copied)
	_guard.saved.connect(_forget_copy)
	_guard.incomplete.connect(_say_incomplete)
	_guard.is_behind = _is_behind
	_guard.start()
	_is_building = true
	_prepare_editor()
	_is_building = false
	_show_older_copies()


func _exit_tree() -> void:
	remove_export_plugin(_builder)
	var script_editor := EditorInterface.get_script_editor()
	if script_editor != null:
		script_editor.unregister_syntax_highlighter(_colours)
	_guard.stop()
	remove_control_from_bottom_panel(_panel)
	_panel.queue_free()


# Godot calls this right before it saves a scene.
func _apply_changes() -> void:
	_guard.come_first()


# Godot calls this before it plays any scene, here or on another device. `false` keeps it from starting.
func _build() -> bool:
	if _is_building:
		return false
	_is_building = true
	var is_ready := true
	for extension: String in _builder.find_extensions():
		is_ready = is_ready and _make_ready(extension)
	_is_building = false
	if is_ready and ((_began_behind and _skipped_source.is_empty() and not _using_prebuilt) or not _copies.is_empty()):
		if _copies.is_empty():
			_panel.offer_reopening()
		else:
			_panel.show_copied(_copies, _copy_reason)
		make_bottom_panel_item_visible(_panel)
	return is_ready


# Somebody comes back from the program where they write code, and may press Play next. What is not done by then, Play waits
# for: gdblood builds one after the other, and the second finds the library ready. Play also says what is wrong.
func _notification(what: int) -> void:
	if what != NOTIFICATION_APPLICATION_FOCUS_IN or _is_building or DisplayServer.get_name() == "headless":
		return
	if _early_builds.any(OS.is_process_running):
		return
	_early_builds.clear()
	var project := ProjectSettings.globalize_path("res://")
	var workspace := _builder.find_workspace()
	var gdblood := _builder.find_gdblood(project)
	var command := _builder.find_command(gdblood) if not gdblood.is_empty() else PackedStringArray()
	if command.is_empty() or workspace.is_empty():
		return
	for extension: String in _builder.find_extensions():
		_early_builds.append(RunningBuild.new().start(command + PackedStringArray(["build", extension.get_file().get_basename(), "--if-needed", "--in", project, "--root", workspace])))


# Gives the editor the library of the present source: there is none in a fresh clone, and after a pull it is old. Godot has
# made the autoloads already, and opens the scenes after this.
func _prepare_editor() -> void:
	var is_shown := DisplayServer.get_name() != "headless"
	var to_load: Array[String] = []
	for extension: String in _builder.find_extensions():
		var library := _builder.find_editor_library(extension)
		var is_loaded := GDExtensionManager.is_extension_loaded(extension)
		if is_loaded:
			_note_loaded(extension)
		if is_loaded and not is_shown:
			continue  # Commands that start Godot without a window have built already, and save no scenes.
		var before := FileAccess.get_sha256(library) if is_loaded else ""
		if not _make_ready(extension):
			# Only mark `_began_behind` if the extension failed to load or Blood failed to build an updated library.
			# When the prebuilt library is already loaded and Blood is simply absent, reopening cannot load a newer build.
			if not is_loaded or _missing_blood_status.is_empty():
				_began_behind = true
		elif is_loaded and FileAccess.get_sha256(library) != before and not OS.has_feature("linux"):
			# Only on Linux can an open editor change to another build.
			_began_behind = true
			_panel.offer_reopening()
			make_bottom_panel_item_visible.call_deferred(_panel)
		elif not is_loaded or FileAccess.get_sha256(library) != before:
			to_load.append(extension)
	if to_load.is_empty():
		return
	var unknown := _guard.find_cached_unknown()
	for extension in to_load:
		if GDExtensionManager.is_extension_loaded(extension):
			GDExtensionManager.unload_extension(extension)
		if GDExtensionManager.load_extension(extension) != GDExtensionManager.LOAD_STATUS_OK:
			_began_behind = true
		elif not _began_behind:
			_note_loaded(extension)
	if _began_behind:
		return
	var repaired := _guard.read_again(unknown)
	if is_shown:
		_clear_output.call_deferred()
		_close_popups.call_deferred(repaired)


# Godot has written an error for each class that it did not know until now. What is still wrong shows up again as soon as
# somebody opens or plays it.
func _clear_output() -> void:
	for output: Node in EditorInterface.get_base_control().find_children("*", "EditorLog", true, false):
		for button: Button in output.find_children("*", "Button", true, false):
			if button.shortcut != null and button.shortcut.resource_name == "Clear Output":
				button.pressed.emit()
				print("gdblood: The Blood code is built, and the editor knows its classes. What Godot said before that is no longer here.")


# Godot made the autoloads before there was a library, and a red popup for each script that failed for that.
func _close_popups(repaired: Array[String]) -> void:
	for label: Label in EditorInterface.get_editor_toaster().find_children("*", "Label", true, false):
		if repaired.any(func(path: String) -> bool: return label.text.begins_with("Failed to load script \"%s\"" % path)):
			var buttons := label.find_parent("*PanelContainer*").find_children("*", "Button", true, false)
			if not buttons.is_empty():
				buttons[-1].pressed.emit()  # The cross.


# Whether the editor runs another library than that of the present source.
func _is_behind() -> bool:
	if _began_behind:
		return true
	if _builder.find_workspace().is_empty() or _builder.find_gdblood(ProjectSettings.globalize_path("res://")).is_empty():
		return false  # Somebody got the game without its Blood code.
	for extension: String in _builder.find_extensions():
		var library := _builder.find_editor_library(extension)
		if _builder.ask(["check", _builder.find_workspace(), library, "any"], []) != 0 or not _is_running(extension, library):
			return true
	return false


# Whether the editor runs the library that is there now.
func _is_running(extension: String, library: String) -> bool:
	if OS.has_feature("linux"):
		return _builder.ask(["loaded", library, str(OS.get_process_id())], []) == 0
	return _loaded.get(extension) == FileAccess.get_sha256(library)


func _note_loaded(extension: String) -> void:
	if not OS.has_feature("linux"):
		_loaded[extension] = FileAccess.get_sha256(_builder.find_editor_library(extension))


# Returns whether the library is there and made from the present source, after a build if it takes one.
func _make_ready(extension: String) -> bool:
	var project := ProjectSettings.globalize_path("res://")
	var workspace := _builder.find_workspace()
	var gdblood := _builder.find_gdblood(project)
	var library := _builder.find_editor_library(extension)
	if library.is_empty():
		return _fail("%s names no library for this system." % extension, "", workspace)
	var is_there := FileAccess.file_exists(library)
	if workspace.is_empty() or gdblood.is_empty():
		# Somebody got the game without its Blood code.
		return is_there or _fail("%s is missing, and there is no Blood code here to build it from." % library, "", project)
	if is_there and not _skipped_source.is_empty():
		var current := _source()
		if _skipped_source == current or (_skipped_source == UNKNOWN_SOURCE and current.is_empty()):
			return true
	var command := _builder.find_command(gdblood)
	var build := RunningBuild.new()
	var code := NO_BLOOD
	if not command.is_empty():
		command += PackedStringArray(["build", extension.get_file().get_basename(), "--if-needed", "--in", project, "--root", workspace])
		code = build.run("Building the Blood code…", command)
	if code == NO_BLOOD:
		var wanted := SourceHash.read_wanted_blood(gdblood)
		if is_there:
			var check := _builder.check_library_freshness(workspace, gdblood, library, "any")
			if check["code"] == SourceHash.UP_TO_DATE:
				_using_prebuilt = true
				_missing_blood_status = ""
				_panel.show_prebuilt_info(wanted)
				return true
			var status := "outdated" if check["code"] == SourceHash.OUTDATED else "unverified"
			return _show_missing_blood(status, true, str(check["reason"]), wanted)
		return _show_missing_blood("missing_library", false, build.output, wanted)
	_using_prebuilt = false
	_missing_blood_status = ""
	if code == 0:
		if build.output.is_empty():
			return true
		print(build.output.strip_edges())
		_panel.clear()
		return true
	if code == RunningBuild.STOPPED:
		return _fail("The build was stopped, so the game did not start.", build.output, workspace)
	if code == NO_COMPILER:
		print(build.output.strip_edges())
		_panel.offer_tools(is_there)
		make_bottom_panel_item_visible.call_deferred(_panel)
		return false
	return _fail(_panel.headline_of(build.output, workspace), build.output, workspace)


# Apple's installer asks the person, fetches the tools and says nothing to us. macOS names their folder once they are there.
func _install_tools() -> void:
	OS.create_process(XCODE_SELECT, ["--install"])
	_panel.say_waiting_for_tools()
	if _tools_timer == null:
		_tools_timer = Timer.new()
		_tools_timer.wait_time = 2
		_tools_timer.timeout.connect(_look_for_tools)
		add_child(_tools_timer)
	_tools_timer.start()


func _look_for_tools() -> void:
	if OS.execute(XCODE_SELECT, ["-p"]) != 0:
		return
	_tools_timer.stop()
	if _build() and not _began_behind and _copies.is_empty():
		_panel.say_built()


func _fail(headline: String, said: String, folder: String, has_old_build := false) -> bool:
	_using_prebuilt = false
	_missing_blood_status = ""
	_panel.show_failure(headline, said, folder, has_old_build)
	# While Godot opens the project it still arranges its panels.
	make_bottom_panel_item_visible.call_deferred(_panel)
	print("gdblood: %s\n%s" % [headline, said.strip_edges()])
	return false


func _show_missing_blood(status: String, has_library: bool, detail: String, wanted_blood: String) -> bool:
	_using_prebuilt = false
	_missing_blood_status = status
	_panel.show_missing_blood(status, has_library, detail, wanted_blood)
	make_bottom_panel_item_visible.call_deferred(_panel)
	var summary := "Your Blood code has changed, and GDBlood / Blood is not installed on this machine." if status == "outdated" else "GDBlood / Blood is not installed on this machine."
	print("gdblood: %s\n%s" % [summary, detail.strip_edges()])
	return false


func _use_old_build() -> void:
	_skipped_source = _source()
	if _skipped_source.is_empty():
		_skipped_source = UNKNOWN_SOURCE
	_panel.clear()
	if _missing_blood_status == "outdated":
		_panel.add_text("Press Play again to run with the prebuilt library (without your newer .blood edits until you install GDBlood).")
	else:
		_panel.add_text("Press Play again to run with the prebuilt library.")


func _source() -> String:
	var project := ProjectSettings.globalize_path("res://")
	var workspace := _builder.find_workspace()
	var gdblood := _builder.find_gdblood(project)
	var direct := SourceHash.hash_source(workspace, gdblood)
	if not direct.is_empty():
		return direct
	var output := []
	return "".join(output).strip_edges() if _builder.ask(["hash", workspace], output) == 0 else ""


func _say_copied(path: String, copy: String, reason: String) -> void:
	_copies[path] = copy
	_copy_reason = reason
	_note_copies()
	_panel.show_copied(_copies, reason)
	make_bottom_panel_item_visible(_panel)


func _forget_copy(path: String) -> void:
	if _copies.erase(path):
		var notes := ConfigFile.new()
		if notes.load(COPIES) == OK and notes.has_section_key("copies", path):
			notes.erase_section_key("copies", path)
			if notes.get_section_keys("copies").is_empty():
				DirAccess.remove_absolute(ProjectSettings.globalize_path(COPIES))
			else:
				notes.save(COPIES)


func _note_copies() -> void:
	var notes := ConfigFile.new()
	notes.load(COPIES)
	for path: String in _copies:
		notes.set_value("copies", path, _copies[path])
	notes.save(COPIES)


func _show_older_copies() -> void:
	var notes := ConfigFile.new()
	if notes.load(COPIES) != OK or not notes.has_section("copies"):
		return
	var older := {}
	for path in notes.get_section_keys("copies"):
		if FileAccess.file_exists(notes.get_value("copies", path)):
			older[path] = notes.get_value("copies", path)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(COPIES))
	if older.is_empty():
		return
	var remaining := ConfigFile.new()
	for path: String in older:
		remaining.set_value("copies", path, older[path])
	remaining.save(COPIES)
	_panel.show_older_copies(older)
	make_bottom_panel_item_visible.call_deferred(_panel)


# Makes Godot ask before it quits or closes the tab of a file that has only a copy.
func _get_unsaved_status(for_scene: String) -> String:
	if not for_scene.is_empty():
		return _told(for_scene) if for_scene in _copies else ""
	# Whoever says yes to saving would be asked the same again without an end.
	if _saved_in_frame == Engine.get_process_frames():
		return ""
	var others := _copies.keys().filter(func(path: String) -> bool: return not path.get_extension() in ["tscn", "scn"])
	return "\n".join(others.map(_told))


func _told(path: String) -> String:
	if _copies[path].is_empty():
		return "%s could not be saved, and your changes to it are nowhere else." % path
	return "%s could not be saved whole. What you have in the editor goes into %s." % [path, _copies[path]]


func _save_external_data() -> void:
	_saved_in_frame = Engine.get_process_frames()


func _say_incomplete(path: String, original: String) -> void:
	_panel.show_incomplete(path, original)
	make_bottom_panel_item_visible(_panel)


# Godot quits even if a file could not be saved. So this saves first, and stops if somebody should know something. Godot
# itself asks about what is still unsaved then.
func _reopen(is_told := false) -> void:
	if not is_told:
		EditorInterface.save_all_scenes()
	if is_told or _copies.is_empty():
		EditorInterface.restart_editor(false)
	else:
		_panel.show_copied(_copies, _copy_reason)
		make_bottom_panel_item_visible(_panel)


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

	## Returns whether the editor is running `library` for `extension`.
	var is_running: Callable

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
		var configs := find_extensions()
		if configs.is_empty():
			return
		var editor_libraries := ""
		for extension: String in configs:
			var library := _find_library(extension, configs[extension], OS.has_feature)
			var reason := "%s names no library for the editor." % extension
			if not library.is_empty():
				library = ProjectSettings.globalize_path(library)
				reason = _check_editor(extension, library)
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

	## The `.gdextension` files of Blood code, with what is in them.
	func find_extensions() -> Dictionary:
		var configs := {}
		for extension in FileAccess.get_file_as_string("res://.godot/extension_list.cfg").split("\n", false):
			var config := ConfigFile.new()
			if config.load(extension) == OK and config.get_value("configuration", "entry_symbol", "") == "gdblood_library_init":
				configs[extension] = config
		return configs

	## The path of the library that the editor and a game started from it load, or nothing if none is for this system.
	func find_editor_library(extension: String) -> String:
		var config := ConfigFile.new()
		config.load(extension)
		var library := _find_library(extension, config, OS.has_feature)
		return library if library.is_empty() else ProjectSettings.globalize_path(library)

	func find_workspace() -> String:
		return _folder_with(ProjectSettings.globalize_path("res://"), "workspace.blood")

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

	# Reduces a `.blood` script file to a tiny metadata header (local GodotType enums, class, base,
	# exported fields with attributes and defaults, and signals) with zero function bodies or internal
	# fields, so exported packs never ship `.blood` implementation source code.
	# Returns "" for non-`@script` files so ClassDB `.blood` sources are skipped on export.
	static func strip_blood_script(source: String) -> String:
		if source.is_empty() or not source.contains(".State"):
			return ""
		var n := source.length()
		var pos := 0
		var enums := PackedStringArray()
		var signals := PackedStringArray()
		var out := PackedStringArray(["// exported Blood script metadata"])
		var cls_name := ""
		var base_type := ""
		var is_script := false
		var is_global := false
		var found_state := false
		var pending_doc_script := false
		var pending_doc_global := false
		var pending_derive_start := -1
		var pending_derive_text := ""
		var blank_lines := 0

		while pos < n:
			var ch := source[pos]
			if ch == "\n":
				pos += 1
				blank_lines += 1
				if blank_lines >= 2 and pending_derive_start < 0:
					pending_doc_script = false
					pending_doc_global = false
				continue
			if ch == " " or ch == "\t" or ch == "\r":
				pos += 1
				continue
			if ch == "/" and pos + 1 < n and source[pos + 1] == "/":
				blank_lines = 0
				var line_end := source.find("\n", pos)
				if line_end < 0:
					line_end = n
				if pos + 2 < n and source[pos + 2] == "/":
					var doc := source.substr(pos + 3, line_end - (pos + 3)).strip_edges()
					if doc == "@script":
						pending_doc_script = true
					elif doc == "@script global":
						pending_doc_script = true
						pending_doc_global = true
					elif doc == "@global":
						pending_doc_global = true
				pos = line_end
				continue
			blank_lines = 0

			if ch == "@":
				var attr_start := pos
				pos += 1
				var aname_start := pos
				while pos < n and _is_ident_or_dot(source[pos]):
					pos += 1
				var aname := source.substr(aname_start, pos - aname_start)
				pos = _skip_ws_comments(source, pos)
				if pos < n and source[pos] == "(":
					pos = _skip_balanced(source, pos, "(", ")")
				if aname == "derive":
					if pending_derive_start < 0:
						pending_derive_start = attr_start
					pending_derive_text += source.substr(attr_start, pos - attr_start) + "\n"
				continue

			if ch == "\"" or (ch == "r" and pos + 1 < n and source[pos + 1] == "\""):
				pos = _skip_string(source, pos)
				continue
			if ch == "'":
				pos = _skip_char(source, pos)
				continue
			if ch == "{":
				pos = _skip_balanced(source, pos, "{", "}")
				pending_doc_script = false
				pending_doc_global = false
				pending_derive_start = -1
				pending_derive_text = ""
				continue
			if ch == "(":
				pos = _skip_balanced(source, pos, "(", ")")
				continue

			if _is_ident_start(ch):
				var item_start := pos
				while pos < n and _is_ident_char(source[pos]):
					pos += 1
				var word := source.substr(item_start, pos - item_start)
				if word == "pub" or word == "priv" or word == "linear":
					continue
				if word == "enum":
					var after_kw := _skip_ws_comments(source, pos)
					var brace := _find_top_level_char(source, after_kw, "{")
					if brace >= 0:
						var block_end := _skip_balanced(source, brace, "{", "}")
						if pending_derive_text.contains("GodotType"):
							var prefix := pending_derive_text.strip_edges()
							enums.append(prefix + "\npub " + source.substr(item_start, block_end - item_start).strip_edges())
						pos = block_end
					pending_doc_script = false
					pending_doc_global = false
					pending_derive_start = -1
					pending_derive_text = ""
					continue
				if word == "struct":
					var name_start := _skip_ws_comments(source, pos)
					var name_end := name_start
					while name_end < n and _is_ident_or_dot(source[name_end]):
						name_end += 1
					var sname := source.substr(name_start, name_end - name_start)
					var brace := _skip_ws_comments(source, name_end)
					if brace < n and source[brace] == "{":
						var block_end := _skip_balanced(source, brace, "{", "}")
						if pending_derive_text.contains("Class") and not found_state and sname.ends_with(".State"):
							var stem := sname.substr(0, sname.length() - 6)
							cls_name = stem.get_slice(".", stem.get_slice_count(".") - 1)
							is_script = pending_doc_script
							is_global = pending_doc_global
							found_state = true
							var body := source.substr(brace + 1, block_end - brace - 2)
							var extracted := _extract_state_exports(body)
							base_type = extracted["base"]
							if is_script:
								out.append("/// @script global" if is_global else "/// @script")
							elif is_global:
								out.append("/// @global")
							out.append("@derive(gdblood.Class)")
							out.append("pub struct %s.State {" % cls_name)
							if not base_type.is_empty():
								out.append("    pub node: gdblood.%s" % base_type)
							for field_text: String in extracted["exports"]:
								out.append("    " + field_text)
							out.append("}")
						elif pending_derive_text.contains("Signal"):
							var prefix := pending_derive_text.strip_edges()
							signals.append(prefix + "\npub " + source.substr(item_start, block_end - item_start).strip_edges())
						pos = block_end
					pending_doc_script = false
					pending_doc_global = false
					pending_derive_start = -1
					pending_derive_text = ""
					continue
				if word in ["fn", "namespace", "use", "const", "trait", "impl", "test", "type"]:
					pending_doc_script = false
					pending_doc_global = false
					pending_derive_start = -1
					pending_derive_text = ""
				continue
			pos += 1

		if not found_state or not is_script or cls_name.is_empty() or base_type.is_empty():
			return ""
		var final_out := PackedStringArray(["// exported Blood script metadata"])
		for e_block in enums:
			final_out.append(e_block)
		for idx in range(1, out.size()):
			final_out.append(out[idx])
		for s_block in signals:
			final_out.append(s_block)
		return "\n".join(final_out) + "\n"

	static func _is_ident_start(ch: String) -> bool:
		var c := ch.unicode_at(0)
		return (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or c == 95

	static func _is_ident_char(ch: String) -> bool:
		var c := ch.unicode_at(0)
		return _is_ident_start(ch) or (c >= 48 and c <= 57)

	static func _is_ident_or_dot(ch: String) -> bool:
		return _is_ident_char(ch) or ch == "."

	static func _skip_string(src: String, pos: int) -> int:
		var n := src.length()
		var is_raw := src[pos] == "r" and pos + 1 < n and src[pos + 1] == "\""
		pos += 2 if is_raw else 1
		while pos < n:
			var c := src[pos]
			if not is_raw and c == "\\" and pos + 1 < n:
				pos += 2
				continue
			if c == "\"":
				return pos + 1
			pos += 1
		return n

	static func _skip_char(src: String, pos: int) -> int:
		var n := src.length()
		pos += 1
		while pos < n:
			if src[pos] == "\\" and pos + 1 < n:
				pos += 2
				continue
			if src[pos] == "'":
				return pos + 1
			pos += 1
		return n

	static func _skip_ws_comments(src: String, pos: int) -> int:
		var n := src.length()
		while pos < n:
			var c := src[pos]
			if c == " " or c == "\t" or c == "\r" or c == "\n":
				pos += 1
			elif c == "/" and pos + 1 < n and src[pos + 1] == "/":
				var nl := src.find("\n", pos)
				pos = n if nl < 0 else nl + 1
			else:
				break
		return pos

	static func _skip_balanced(src: String, pos: int, open_ch: String, close_ch: String) -> int:
		var n := src.length()
		if pos >= n or src[pos] != open_ch:
			return pos
		var depth := 0
		while pos < n:
			var c := src[pos]
			if c == "/" and pos + 1 < n and src[pos + 1] == "/":
				var nl := src.find("\n", pos)
				pos = n if nl < 0 else nl + 1
				continue
			if c == "\"" or (c == "r" and pos + 1 < n and src[pos + 1] == "\""):
				pos = _skip_string(src, pos)
				continue
			if c == "'":
				pos = _skip_char(src, pos)
				continue
			if c == open_ch:
				depth += 1
			elif c == close_ch:
				depth -= 1
				if depth == 0:
					return pos + 1
			pos += 1
		return n

	static func _find_top_level_char(src: String, pos: int, target: String) -> int:
		var n := src.length()
		while pos < n:
			pos = _skip_ws_comments(src, pos)
			if pos >= n:
				return -1
			var c := src[pos]
			if c == target:
				return pos
			if c == "\"" or (c == "r" and pos + 1 < n and src[pos + 1] == "\""):
				pos = _skip_string(src, pos)
			elif c == "'":
				pos = _skip_char(src, pos)
			elif c == "(":
				pos = _skip_balanced(src, pos, "(", ")")
			elif c == "[":
				pos = _skip_balanced(src, pos, "[", "]")
			elif c == "{":
				pos = _skip_balanced(src, pos, "{", "}")
			elif c == ";":
				return -1
			else:
				pos += 1
		return -1

	static func _extract_state_exports(body: String) -> Dictionary:
		var n := body.length()
		var pos := 0
		var base_type := ""
		var exports := PackedStringArray()
		var pending_attr := ""
		var has_export := false

		while pos < n:
			pos = _skip_ws_comments(body, pos)
			if pos >= n:
				break
			var c := body[pos]
			if c == "@":
				var astart := pos
				pos += 1
				var name_start := pos
				while pos < n and _is_ident_or_dot(body[pos]):
					pos += 1
				var aname := body.substr(name_start, pos - name_start)
				pos = _skip_ws_comments(body, pos)
				if pos < n and body[pos] == "(":
					pos = _skip_balanced(body, pos, "(", ")")
				var attr_text := body.substr(astart, pos - astart).strip_edges()
				if aname == "Class" or aname == "gdblood.Class" or aname.ends_with(".Class"):
					pending_attr = (pending_attr + " " + attr_text).strip_edges()
					if _attr_has_export(attr_text):
						has_export = true
				continue

			if _is_ident_start(c):
				var fstart := pos
				var wstart := pos
				while pos < n and _is_ident_char(body[pos]):
					pos += 1
				var word := body.substr(wstart, pos - wstart)
				if word == "pub" or word == "priv":
					pos = _skip_ws_comments(body, pos)
					var nstart := pos
					while pos < n and _is_ident_char(body[pos]):
						pos += 1
					word = body.substr(nstart, pos - nstart)
				pos = _skip_ws_comments(body, pos)
				if pos < n and body[pos] == ":":
					pos += 1
					var ty_start := _skip_ws_comments(body, pos)
					# Advance across field type and optional `= default` up to top-level `,` or newline/comment.
					var depth := 0
					var ty_end := ty_start
					var seen_eq := false
					while pos < n:
						var fc := body[pos]
						if fc == "/" and pos + 1 < n and body[pos + 1] == "/":
							break
						if fc == "\"" or (fc == "r" and pos + 1 < n and body[pos + 1] == "\""):
							pos = _skip_string(body, pos)
							continue
						if fc == "'":
							pos = _skip_char(body, pos)
							continue
						if fc == "(" or fc == "[" or fc == "{" or fc == "<":
							depth += 1
							pos += 1
							continue
						if fc == ")" or fc == "]" or fc == "}" or fc == ">":
							if depth > 0:
								depth -= 1
							pos += 1
							continue
						if depth == 0 and fc == "=" and not seen_eq:
							ty_end = pos
							seen_eq = true
							pos += 1
							continue
						if depth == 0 and (fc == "," or fc == "\n"):
							if not seen_eq:
								ty_end = pos
							if fc == ",":
								pos += 1
							break
						pos += 1
					if not seen_eq and ty_end == ty_start:
						ty_end = pos
					var field_decl := body.substr(fstart, pos - fstart).strip_edges().trim_suffix(",").strip_edges()
					if word == "node" and base_type.is_empty():
						var raw_ty := body.substr(ty_start, ty_end - ty_start).strip_edges()
						base_type = raw_ty.trim_prefix("gdblood.")
					elif has_export:
						exports.append((pending_attr + " " + field_decl).strip_edges())
					pending_attr = ""
					has_export = false
					continue
			pos += 1
		return {"base": base_type, "exports": exports}

	static func _attr_has_export(attr_text: String) -> bool:
		var open := attr_text.find("(")
		if open < 0:
			return false
		var inner := attr_text.substr(open + 1, attr_text.length() - open - 2)
		var n := inner.length()
		var pos := 0
		while pos < n:
			pos = _skip_ws_comments(inner, pos)
			if pos >= n:
				break
			var c := inner[pos]
			if c == "\"" or (c == "r" and pos + 1 < n and inner[pos + 1] == "\""):
				pos = _skip_string(inner, pos)
			elif _is_ident_start(c):
				var s := pos
				while pos < n and _is_ident_char(inner[pos]):
					pos += 1
				var key := inner.substr(s, pos - s)
				pos = _skip_ws_comments(inner, pos)
				if key == "export":
					if pos < n and inner[pos] == ":":
						pos = _skip_ws_comments(inner, pos + 1)
						var vs := pos
						while pos < n and _is_ident_char(inner[pos]):
							pos += 1
						if inner.substr(vs, pos - vs) == "true":
							return true
					else:
						return true
			else:
				pos += 1
		return false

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
	func _check_editor(extension: String, library: String) -> String:
		var project := ProjectSettings.globalize_path("res://")
		var workspace := _folder_with(project, "workspace.blood")
		if workspace.is_empty() or find_gdblood(project).is_empty():
			return "There is no gdblood in a folder above %s to check the library with." % project
		var output := []
		if ask(["check", workspace, library, "any"], output) != 0:
			return "The editor's library does not match the source, so values in scenes could get lost. Run `gdblood build` or open the project again in Godot, which builds too. Then export again. " \
					+ "".join(output).strip_edges()
		if OS.has_feature("linux"):
			output.clear()
			if ask(["loaded", library, str(OS.get_process_id())], output) != 0:
				return "".join(output).strip_edges() + " Values in scenes could get lost. Restart Godot, then export again."
		elif is_running.is_valid() and not is_running.call(extension, library):
			return "Godot runs an older build of %s. Values in scenes could get lost. Restart Godot, then export again." % library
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

	func find_gdblood(project: String) -> String:
		var vendored := _folder_with(project, "gdblood/pkg/gdblood/package.blood")
		if not vendored.is_empty():
			return vendored.path_join("gdblood")
		var own := _folder_with(project, "pkg/gdblood/package.blood")
		if not own.is_empty():
			return own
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
		var gdblood := find_gdblood(project)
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
		var output := []
		var answer := ask(["check", workspace, in_project, kind], output)
		if answer != 0 and answer != OUTDATED:
			return _error_text(output, "gdblood could not check %s." % in_project)
		if answer == 0:
			_copy_library(in_project, own)
			# It may have been replaced while it was copied.
			output.clear()
			if ask(["check", workspace, own, kind], output) == 0:
				_libraries[extension] = own
				return ""
			_remove_library(own)
		var is_for_here := ["linux", "windows", "macos"].any(func(system: String) -> bool: return OS.has_feature(system) and system in features)
		var command := find_command(gdblood)
		if not is_for_here or not Engine.get_architecture_name() in features or command.is_empty():
			return _error_text(output, "%s is outdated." % in_project) + " gdblood cannot build it on this computer."
		command += PackedStringArray(["build", extension.get_file().get_basename(), "--" + kind, "--to", own, "--in", project])
		var running := RunningBuild.new()
		answer = running.run("Building the Blood library for this export…", command)
		if answer == RunningBuild.STOPPED:
			return "The build for this export was stopped."
		if answer != 0:
			var said := running.output.strip_edges().trim_prefix("gdblood: ")
			return "The build for this export failed." if said.is_empty() else said
		output.clear()
		if ask(["check", workspace, own, kind], output) != 0:
			return _error_text(output, "gdblood could not check %s." % own)
		if not FileAccess.file_exists(in_project):
			# Godot also copies that one, and fails without it.
			output.clear()
			if ask(["own", in_project], output) != 0:
				return _error_text(output, "gdblood could not check ownership of %s." % in_project)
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

	## The words that start gdblood, or none if nothing here can. On Linux that is its script if present,
	## or a prebuilt `gdblood` binary in `GDBLOOD_TOOLS`, `~/.local/share/gdblood/tools`, `~/.cache/gdblood/tools`,
	## or `~/.local/bin`. Elsewhere the program lies ready in one folder with Blood and a compiler.
	func find_command(gdblood: String) -> PackedStringArray:
		if OS.has_feature("linux"):
			var launcher := gdblood.path_join("gdblood")
			if FileAccess.file_exists(launcher):
				return [launcher]
			var linux_tools := OS.get_environment("GDBLOOD_TOOLS")
			var candidates: Array[String] = []
			if not linux_tools.is_empty():
				candidates.append(linux_tools.path_join("gdblood"))
			else:
				var home := OS.get_environment("HOME")
				var xdg_data := OS.get_environment("XDG_DATA_HOME")
				if xdg_data.is_empty():
					xdg_data = home.path_join(".local/share")
				var xdg_cache := OS.get_environment("XDG_CACHE_HOME")
				if xdg_cache.is_empty():
					xdg_cache = home.path_join(".cache")
				candidates.append(xdg_data.path_join("gdblood/tools/gdblood"))
				candidates.append(xdg_cache.path_join("gdblood/tools/gdblood"))
				candidates.append(home.path_join(".local/bin/gdblood"))
			for linux_bin in candidates:
				if FileAccess.file_exists(linux_bin):
					return [linux_bin, "--gdblood", gdblood, "--while", str(OS.get_process_id())]
			return []
		var folder := OS.get_environment("GDBLOOD_TOOLS")
		if folder.is_empty():
			folder = OS.get_environment("LOCALAPPDATA") if OS.has_feature("windows") else OS.get_environment("HOME").path_join("Library/Caches")
			folder = folder.path_join("gdblood/tools")
		var program := folder.replace("\\", "/").path_join("gdblood.exe" if OS.has_feature("windows") else "gdblood")
		return [program, "--gdblood", gdblood, "--while", str(OS.get_process_id())] if FileAccess.file_exists(program) else []

	## Pure-GDScript freshness check (no Bash, Blood, or `gdblood(.exe)` required).
	func check_library_freshness(workspace: String, gdblood: String, library: String, kind: String) -> Dictionary:
		return SourceHash.check_library(workspace, gdblood, library, kind)

	## Asks about a library, in the words of `library_source.sh`. Uses pure GDScript (`SourceHash`) for
	## `hash` and for `check` when no custom `BLOOD` / external checker is available, so Windows/macOS
	## machines without `gdblood(.exe)` or Bash can still verify prebuilt `.made-from` libraries.
	func ask(words: Array, output: Array) -> int:
		var gdblood := find_gdblood(ProjectSettings.globalize_path("res://"))
		if words.size() == 2 and words[0] == "hash":
			var digest := SourceHash.hash_source(words[1], gdblood)
			if not digest.is_empty():
				output.append(digest + "\n")
				return 0
		var blood_env := OS.get_environment("BLOOD")
		var has_custom_blood := not blood_env.is_empty() and FileAccess.file_exists(blood_env)
		if words.size() == 4 and words[0] == "check" and not has_custom_blood:
			var checked := SourceHash.check_library(words[1], gdblood, words[2], words[3])
			if checked["code"] != SourceHash.UNVERIFIABLE:
				if not checked["reason"].is_empty():
					output.append(checked["reason"] + "\n")
				return checked["code"]
		var code := -1
		if OS.has_feature("linux") and FileAccess.file_exists(gdblood.path_join("scripts/library_source.sh")):
			code = run(gdblood.path_join("scripts/library_source.sh"), words, output)
		else:
			var command := find_command(gdblood)
			if not command.is_empty():
				code = run(command[0], Array(command.slice(1)) + ["library"] + words, output)
			elif words.size() == 4 and words[0] == "check":
				var checked := SourceHash.check_library(words[1], gdblood, words[2], words[3])
				if not checked["reason"].is_empty():
					output.append(checked["reason"] + "\n")
				return checked["code"]
			elif words.size() == 3 and words[0] == "loaded":
				return 0
			else:
				output.append("gdblood is not installed on this computer to check the library.")
				return -1
		if code != 0 and "".join(output).strip_edges().is_empty():
			output.append("gdblood could not check the library (exit code %d)." % code)
		return code

	func _error_text(output: Array, fallback: String) -> String:
		var text := "".join(output).strip_edges()
		return fallback if text.is_empty() else text

	# Godot gives the whole line to a shell, with each argument in double quotes and nothing in it escaped.
	func run(program: String, arguments: Array, output: Array) -> int:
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
