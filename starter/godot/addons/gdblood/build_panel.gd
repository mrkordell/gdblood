# Written by gdblood. It keeps this file up to date, so changes to it are lost.
@tool
extends RichTextLabel
## Says below the editor why the game did not start, with the code around the first mistake. A click on a place opens it.

signal old_build_chosen
signal reopening_chosen(is_told: bool)
signal tools_chosen
signal setup_guide_chosen
signal check_and_build_chosen
signal replace_library_chosen
signal cancel_build_chosen

const NOT_SAVED := "Not saved:"
const OLD_BUILD := "gdblood:old-build"
const REOPEN := "gdblood:reopen"
const REOPEN_ANYWAY := "gdblood:reopen-anyway"
const TOOLS := "gdblood:tools"
const OPEN_SETUP := "gdblood:open-setup"
const CHECK_AND_BUILD := "gdblood:check-and-build"
const REPLACE_LIBRARY := "gdblood:replace-and-rebuild"
const CANCEL_BUILD := "gdblood:cancel-build"
const COPY_COMMAND := "gdblood:copy-command"
const RELEASES_URL := "https://github.com/mrkordell/gdblood/releases/latest"
const DEFAULT_RELEASE_TAG := "v0.8.0"
const WINDOWS_INSTALL_COMMAND := "$env:GDBLOOD_VERSION='v0.8.0'; irm https://raw.githubusercontent.com/mrkordell/gdblood/v0.8.0/scripts/install.ps1 | iex"
const UNIX_INSTALL_COMMAND := "curl -fsSL https://raw.githubusercontent.com/mrkordell/gdblood/v0.8.0/scripts/install.sh | sh -s -- --version v0.8.0"
# Programs that open a file at a line, if the editor's settings name none.
const EDITORS: Array[String] = ["code", "codium", "cursor", "zed", "subl"]

# `game/main.blood:17:48`, with the line, and the column if there is one.
var _place := RegEx.create_from_string("([^\\s:()'\"`]+\\.[A-Za-z]+):(\\d+)(?::(\\d+))?")
var _folder := ""
var _link := RegEx.create_from_string("https?://[^\\s)]+")
var _copy_command := ""
var _copied_note_shown := false


static func _has_editor_node() -> bool:
	if not Engine.is_editor_hint():
		return false
	var loop := Engine.get_main_loop()
	if not (loop is SceneTree):
		return false
	var tree := loop as SceneTree
	if tree.root == null:
		return false
	for child: Node in tree.root.get_children():
		if child.get_class() == "EditorNode":
			return true
	return false


func _init() -> void:
	name = "Blood"
	var scale := EditorInterface.get_editor_scale() if _has_editor_node() else 1.0
	custom_minimum_size.y = 200 * scale
	selection_enabled = true
	context_menu_enabled = true
	focus_mode = Control.FOCUS_ALL
	meta_clicked.connect(_open)


## Shows the first mistake large, and below it all that the build said. `folder` is where its paths begin.
func show_failure(headline: String, said: String, folder: String, has_old_build := false, can_replace_library := false) -> void:
	clear()
	_add_headline(headline, folder)
	_add_code_around(_place.search(headline), folder)
	if can_replace_library:
		push_meta(REPLACE_LIBRARY)
		add_text("Replace existing library and rebuild")
		pop()
		add_text("  (moves the unrecognized library in bin/ aside and builds a fresh one)")
		newline()
	if has_old_build:
		push_meta(OLD_BUILD)
		add_text("Use the last build, without your changes since")
		pop()
		newline()
	newline()
	push_mono()
	_add_with_links(said.strip_edges(), folder)
	pop()
	scroll_to_line(0)


## Files that the editor could not save whole, and the files beside them that have what is in the editor.
func show_copied(copies: Dictionary, reason: String) -> void:
	var before := "" if get_parsed_text().begins_with(NOT_SAVED) else get_parsed_text()
	clear()
	_add_headline("%s %s" % [NOT_SAVED, ", ".join(copies.keys())], "")
	add_text("This editor does not know all of your Blood code yet, and would drop values from there. gdblood could not put them back: %s.\n" % reason)
	for path: String in copies:
		var copy: String = copies[path]
		if copy.is_empty():
			add_text("What you changed in %s could not be written anywhere. Do not close Godot.\n" % path)
		else:
			add_text("What you have in the editor is now in %s, without those values.\n" % copy)
	add_text("Press Play to build the code, open the project again, and make your changes once more, with that file beside you.\n")
	push_meta(REOPEN_ANYWAY)
	add_text("Open the project again")
	pop()
	add_text("\n\n")
	_add_with_links(before, _folder)
	scroll_to_line(0)


## Copies from the last time that Godot was open.
func show_older_copies(copies: Dictionary) -> void:
	var before := get_parsed_text()
	clear()
	_add_headline("Edits from last time are in files of their own", "")
	for path: String in copies:
		add_text("What you had changed in %s is in %s.\n" % [path, copies[path]])
	add_text("The editor could not save those files whole then. Make the changes once more, and delete the copies.\n\n")
	_add_with_links(before, _folder)
	scroll_to_line(0)


## A scene that somebody saved under another name.
func show_incomplete(path: String, original: String) -> void:
	clear()
	_add_headline("%s lacks some values" % path, "")
	add_text("This editor does not know all of your Blood code yet. %s still has them. Open the project again, and then save it under the new name." % original)


## After a build in an editor that was opened without the library.
func offer_reopening() -> void:
	clear()
	push_font_size(roundi(18 * EditorInterface.get_editor_scale()))
	add_text("Your code runs, but this editor still knows only the code from when it was opened.\n")
	pop()
	push_meta(REOPEN)
	add_text("Open the project again")
	pop()
	add_text("\n\nUntil then, gdblood puts back the values that this editor would drop when you save a scene.")


## For a Mac without a compiler. Only Apple may hand that out.
func offer_tools(has_old_build: bool) -> void:
	clear()
	_add_headline("This Mac cannot build your code yet.", "")
	add_text("It needs Apple's Command Line Tools. They are free, take about 900 MB, and one installation is enough for all your games.\n\n")
	push_meta(TOOLS)
	add_text("Install them")
	pop()
	add_text("   |   ")
	push_meta(OPEN_SETUP)
	add_text("Open Setup Guide")
	pop()
	add_text("   |   ")
	push_meta(CHECK_AND_BUILD)
	add_text("Check Again & Build")
	pop()
	if has_old_build:
		add_text("\n\n")
		push_meta(OLD_BUILD)
		add_text("Use the last build, without your changes since")
		pop()


## What Apple's installer asks may be behind the editor.
func say_waiting_for_tools() -> void:
	clear()
	add_text("macOS asks you in a window of its own. When the tools are there, your code is built here by itself.\n\n")
	push_meta(TOOLS)
	add_text("Ask once more")
	pop()


func say_built() -> void:
	clear()
	_copy_command = ""
	_copied_note_shown = false
	add_text("Your code is built. Press Play.")


## Displays live first-launch progress (async toolchain probe or initial compilation) in the Blood panel.
func show_progress(step_name: String, elapsed_sec: int, log_tail := "", can_cancel := true) -> void:
	clear()
	var scale := EditorInterface.get_editor_scale() if _has_editor_node() else 1.0
	var s := maxi(elapsed_sec, 0)
	var elapsed_text := ("%d s" % s) if s < 60 else ("%dm %02ds" % [s / 60, s % 60])
	push_font_size(roundi(16 * scale))
	add_text("%s  (%s)\n" % [step_name, elapsed_text])
	pop()
	var trimmed := log_tail.strip_edges()
	if not trimmed.is_empty():
		push_mono()
		add_text(trimmed + "\n")
		pop()
	if can_cancel:
		newline()
		push_meta(CANCEL_BUILD)
		add_text("Cancel")
		pop()
	scroll_to_line(0)


static func sanitize_release_tag(release_tag: String) -> String:
	var trimmed := release_tag.strip_edges()
	var m := RegEx.create_from_string("^v?(\\d+\\.\\d+\\.\\d+(?:-[A-Za-z0-9._-]+)?)$").search(trimmed)
	if m != null:
		return "v" + m.get_string(1)
	return DEFAULT_RELEASE_TAG


static func install_command_for(os_name: String, release_tag := DEFAULT_RELEASE_TAG) -> String:
	var tag := sanitize_release_tag(release_tag)
	if os_name.to_lower() == "windows":
		return "$env:GDBLOOD_VERSION='%s'; irm https://raw.githubusercontent.com/mrkordell/gdblood/%s/scripts/install.ps1 | iex" % [tag, tag]
	return "curl -fsSL https://raw.githubusercontent.com/mrkordell/gdblood/%s/scripts/install.sh | sh -s -- --version %s" % [tag, tag]


## Returns OS-specific developer installation instructions and a copyable one-step install command
## pinned to the project's gdblood release tag.
static func install_guide(os_name: String, wanted_blood: String, release_tag := DEFAULT_RELEASE_TAG) -> Dictionary:
	var os := os_name.to_lower()
	var tag := sanitize_release_tag(release_tag)
	var cmd := install_command_for(os, tag)
	if os == "windows":
		return {
			"summary": "Install GDBlood %s + Blood %s on Windows to edit and build .blood files:" % [tag, wanted_blood],
			"steps": "1. Run the one-step installer below in PowerShell (installs gdblood %s, Blood %s, and llvm-mingw into %%LOCALAPPDATA%%\\gdblood\\tools).\n   Manual download: %s (unpack into %%LOCALAPPDATA%%\\gdblood\\tools or set GDBLOOD_TOOLS)." % [tag, wanted_blood, RELEASES_URL],
			"command": cmd,
			"release_tag": tag,
		}
	if os == "macos":
		return {
			"summary": "Install GDBlood %s + Blood %s on macOS to edit and build .blood files:" % [tag, wanted_blood],
			"steps": "1. Install Apple's Command Line Tools (`xcode-select --install`) if needed.\n2. Run the one-step installer below (installs gdblood %s and Blood %s into ~/Library/Caches/gdblood/tools).\n   Manual download: %s (unpack into ~/Library/Caches/gdblood/tools or set GDBLOOD_TOOLS)." % [tag, wanted_blood, RELEASES_URL],
			"command": cmd,
			"release_tag": tag,
		}
	return {
		"summary": "Install GDBlood %s + Blood %s on Linux to edit and build .blood files:" % [tag, wanted_blood],
		"steps": "1. Run the one-step installer below (installs gdblood %s and Blood %s into ~/.local/share/gdblood/tools and ~/.local/bin).\n   Manual download: %s (or set GDBLOOD_TOOLS / BLOOD)." % [tag, wanted_blood, RELEASES_URL],
		"command": cmd,
		"release_tag": tag,
	}


static func current_os() -> String:
	if OS.has_feature("windows"):
		return "windows"
	if OS.has_feature("macos"):
		return "macos"
	return "linux"


static func _current_os() -> String:
	return current_os()


## Quiet, non-blocking info note when a prebuilt library matches the source on disk and GDBlood/Blood is not installed.
func show_prebuilt_info(wanted_blood: String, release_tag := DEFAULT_RELEASE_TAG) -> void:
	clear()
	_copied_note_shown = false
	var guide := install_guide(current_os(), wanted_blood, release_tag)
	_copy_command = guide["command"]
	add_text("Using prebuilt library — install GDBlood to edit .blood files on this machine.\n")
	push_meta(OPEN_SETUP)
	add_text("Open Setup Guide")
	pop()
	add_text("   |   ")
	push_meta(CHECK_AND_BUILD)
	add_text("Check Again & Build")
	pop()
	add_text("\n\n")
	_add_install_section(guide)
	scroll_to_line(0)


## Honest onboarding banner when GDBlood/Blood is missing or outdated, separating Playtester and Developer flows.
## `status` is `"outdated"` (source actually changed), `"unverified"` (library exists without matching `.made-from`),
## `"wrong_blood"` (an older Blood version is installed), or `"missing_library"` (no prebuilt library exists).
func show_missing_blood(status: String, has_library: bool, detail: String, wanted_blood: String, probe := {}) -> void:
	clear()
	_copied_note_shown = false
	var release_tag := str(probe.get("gdblood_tag", DEFAULT_RELEASE_TAG))
	var guide := install_guide(current_os(), wanted_blood, release_tag)
	_copy_command = guide["command"]
	var blood_info: Dictionary = probe.get("blood", {})
	var is_wrong_blood := status == "wrong_blood" or str(blood_info.get("status", "")) == "wrong_version"
	var headline := "GDBlood / Blood is not installed on this machine."
	if status == "outdated":
		headline = "Your Blood code has changed, and GDBlood / Blood is not installed on this machine."
	elif status == "missing_compiler":
		headline = "No C compiler is installed on this machine."
	elif is_wrong_blood:
		var found_ver := str(blood_info.get("version", ""))
		headline = "This project's gdblood/ requires Blood %s, but Blood %s is installed on this machine." % [wanted_blood, found_ver]
	_add_banner_headline(headline, status == "missing_library" or status == "missing_compiler" or is_wrong_blood)
	if is_wrong_blood:
		add_text("Run the one-step installer (or `gdblood update`) to install Blood %s, then click Check Again & Build — no Godot restart needed.\n" % wanted_blood)
	elif status == "missing_compiler":
		add_text("Install a C compiler (e.g. clang on Linux, or run the one-step installer on Windows for llvm-mingw), then click Check Again & Build — no Godot restart needed.\n")
	elif status == "unverified":
		add_text("A prebuilt library is present, but GDBlood could not verify it matches the .blood files on disk (missing or mismatched .made-from note).\n")
	elif status == "missing_library":
		add_text("No prebuilt library was found for this platform, so this project must be built with GDBlood before Play can run.\n")
	newline()
	push_meta(OPEN_SETUP)
	add_text("Open Setup Guide")
	pop()
	add_text("   |   ")
	push_meta(CHECK_AND_BUILD)
	add_text("Check Again & Build")
	pop()
	newline()
	if has_library:
		newline()
		push_bold()
		add_text("Playtester — run without installing Blood\n")
		pop()
		push_meta(OLD_BUILD)
		add_text("Play with prebuilt library")
		pop()
		if status == "outdated":
			add_text("  (runs the existing prebuilt library without the newer .blood edits)")
		newline()
	newline()
	push_bold()
	add_text("Developer — edit and build .blood files\n")
	pop()
	_add_install_section(guide)
	var trimmed := detail.strip_edges()
	if not trimmed.is_empty():
		newline()
		push_mono()
		_add_with_links(trimmed, _folder)
		pop()
	scroll_to_line(0)


func _add_banner_headline(text: String, is_error: bool) -> void:
	var color_name := "error_color" if is_error else "warning_color"
	push_color(EditorInterface.get_editor_theme().get_color(color_name, "Editor"))
	push_font_size(roundi(18 * EditorInterface.get_editor_scale()))
	add_text(text)
	pop()
	pop()
	newline()


func _add_install_section(guide: Dictionary) -> void:
	add_text(str(guide["summary"]) + "\n")
	_add_with_links(str(guide["steps"]) + "\n", _folder)
	if not _copy_command.is_empty():
		push_mono()
		add_text("  " + _copy_command + "\n")
		pop()
		push_meta(COPY_COMMAND)
		add_text("Copy install command")
		pop()
		newline()


func _add_headline(text: String, folder: String) -> void:
	_folder = folder if not folder.is_empty() else _folder
	push_color(EditorInterface.get_editor_theme().get_color("error_color", "Editor"))
	push_font_size(roundi(18 * EditorInterface.get_editor_scale()))
	_add_with_links(text, folder)
	pop()
	pop()
	newline()


## "The first mistake is at game/main.blood:17:48: expected `i64`, found `str`", or the last line if no place is named.
func headline_of(said: String, folder: String) -> String:
	for line in said.split("\n"):
		for found in _place.search_all(line):
			if not FileAccess.file_exists(_path_of(found.get_string(1), folder)):
				continue
			var words := line.replace(found.get_string(), "").strip_edges()
			var kind := RegEx.create_from_string("^\\[\\w+\\] rejected (\\w+)").search(line)
			# "[check] rejected type_mismatch: expected .. (game.Main.State.clicked) at PLACE (expr 3)"
			words = RegEx.create_from_string("^\\[\\w+\\] rejected \\w+:? ?|^: (error: )?| \\([^()]*\\)(?= at)| at *(\\(expr \\d+\\))?$").sub(words, "", true).strip_edges()
			if kind != null and not " " in words:
				words = "%s: %s" % [kind.get_string(1).replace("_", " "), words]  # As in "unbound_name: x".
			return "%s: %s" % [found.get_string(), words]
	var lines := said.strip_edges().split("\n")
	return lines[-1].trim_prefix("gdblood: ")


func _add_code_around(place: RegExMatch, folder: String) -> void:
	if place == null or not FileAccess.file_exists(_path_of(place.get_string(1), folder)):
		return
	var lines := FileAccess.get_file_as_string(_path_of(place.get_string(1), folder)).split("\n")
	var wrong := place.get_string(2).to_int()
	push_mono()
	for number in range(maxi(wrong - 2, 1), mini(wrong + 2, lines.size()) + 1):
		var color := get_theme_color("default_color")
		push_color(color if number == wrong else Color(color, 0.5))
		add_text("%s %4d  %s\n" % [">" if number == wrong else " ", number, lines[number - 1].strip_edges(false, true)])
		pop()
	pop()


func _add_with_links(text: String, folder: String) -> void:
	var at := 0
	var found: Array[RegExMatch] = _place.search_all(text) + _link.search_all(text)
	found.sort_custom(func(a: RegExMatch, b: RegExMatch) -> bool: return a.get_start() < b.get_start())
	for one in found:
		var meta := one.get_string()
		if not meta.begins_with("http"):
			var path := _path_of(one.get_string(1), folder)
			if one.get_start() < at or not FileAccess.file_exists(path):
				continue
			meta = "%s\n%s\n%s" % [path, one.get_string(2), one.get_string(3)]
		add_text(text.substr(at, one.get_start() - at))
		push_meta(meta)
		add_text(one.get_string())
		pop()
		at = one.get_end()
	add_text(text.substr(at))


func _path_of(path: String, folder: String) -> String:
	return path if path.is_absolute_path() else folder.path_join(path)


func _open(meta: String) -> void:
	if meta == OLD_BUILD:
		old_build_chosen.emit()
	elif meta == REOPEN:
		reopening_chosen.emit(false)
	elif meta == REOPEN_ANYWAY:
		reopening_chosen.emit(true)
	elif meta == TOOLS:
		tools_chosen.emit()
	elif meta == OPEN_SETUP:
		setup_guide_chosen.emit()
	elif meta == CHECK_AND_BUILD:
		check_and_build_chosen.emit()
	elif meta == REPLACE_LIBRARY:
		replace_library_chosen.emit()
	elif meta == CANCEL_BUILD:
		cancel_build_chosen.emit()
	elif meta == COPY_COMMAND:
		if not (get("_copy_command") is String):
			_copy_command = ""
		if not (get("_copied_note_shown") is bool):
			_copied_note_shown = false
		if not _copy_command.is_empty():
			DisplayServer.clipboard_set(_copy_command)
			if not _copied_note_shown:
				_copied_note_shown = true
				add_text("\nCopied install command to clipboard.\n")
	elif meta.begins_with("gdblood:"):
		return
	elif meta.begins_with("http"):
		OS.shell_open(meta)
	else:
		var place := meta.split("\n")
		if place.size() >= 3:
			open_file(place[0], maxi(place[1].to_int(), 1), maxi(place[2].to_int(), 1))


## Godot opens no file outside of its project, and the Blood code is beside it. So this takes the program for scripts in
## the editor's settings, or else one of those above, or else a window of its own.
func open_file(path: String, line: int, column: int) -> void:
	var settings := EditorInterface.get_editor_settings()
	var program := str(settings.get_setting("text_editor/external/exec_path"))
	var flags := str(settings.get_setting("text_editor/external/exec_flags"))
	if program.is_empty():
		program = _find_editor()
		flags = "{file}:{line}:{col}"
		if program.get_file().get_basename() in ["code", "codium", "cursor"]:
			flags = "--goto " + flags
	if program.is_empty():
		_open_here(path, line, column)
		return
	var arguments := PackedStringArray()
	# As Godot reads them: divided by spaces, but not inside of quotes.
	for word in RegEx.create_from_string("(?:[^\\s\"]|\"[^\"]*\")+").search_all(flags):
		var text := word.get_string().replace("\"", "")
		for name_and_value: Array in [["{project}", ProjectSettings.globalize_path("res://")], ["{file}", path], ["{line}", str(line)], ["{col}", str(column)]]:
			text = text.replace(name_and_value[0], name_and_value[1])
		arguments.append(text)
	if not flags.contains("{file}"):
		arguments.append(path)
	if OS.create_process(program, arguments) == -1:
		_open_here(path, line, column)


# For somebody who has only Godot.
func _open_here(path: String, line: int, column: int) -> void:
	var before := FileAccess.get_file_as_string(path)
	var code := CodeEdit.new()
	code.text = before
	code.gutters_draw_line_numbers = true
	code.highlight_current_line = true
	code.indent_automatic = true
	code.indent_use_spaces = true
	code.add_theme_font_override("font", EditorInterface.get_editor_theme().get_font("source", "EditorFonts"))
	code.add_theme_font_size_override("font_size", EditorInterface.get_editor_theme().get_font_size("source_size", "EditorFonts"))
	var window := ConfirmationDialog.new()
	window.title = path
	window.ok_button_text = "Save"
	window.add_child(code)
	window.confirmed.connect(func() -> void: _save(path, before, code.text))
	window.visibility_changed.connect(func() -> void:
		if not window.visible:
			window.queue_free())
	EditorInterface.popup_dialog_centered_ratio(window, 0.7)
	code.set_caret_line(line - 1)
	code.set_caret_column(column - 1)
	code.center_viewport_to_caret()
	code.grab_focus()


func _save(path: String, before: String, text: String) -> void:
	# The window may have been open for long.
	if FileAccess.get_file_as_string(path) != before:
		show_failure("%s has changed since you opened it, so it was not saved. Your text is below." % path, text, "")
		return
	if before.contains("\r\n"):
		text = text.replace("\r\n", "\n").replace("\n", "\r\n")
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null or not file.store_string(text):
		show_failure("%s could not be saved. Your text is below." % path, text, "")


func _find_editor() -> String:
	var windows := OS.has_feature("windows")
	var folders := OS.get_environment("PATH").split(";" if windows else ":", false)
	# A Godot started from an icon may have a shorter PATH than a terminal.
	folders.append_array(["/usr/local/bin", "/opt/homebrew/bin", "/snap/bin"])
	for program in EDITORS:
		for folder in folders:
			var path := folder.path_join(program + (".cmd" if windows else ""))
			if FileAccess.file_exists(path):
				return path
	return ""
