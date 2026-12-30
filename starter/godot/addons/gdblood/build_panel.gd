# Written by gdblood. It keeps this file up to date, so changes to it are lost.
@tool
extends RichTextLabel
## Says below the editor why the game did not start, with the code around the first mistake. A click on a place opens it.

signal old_build_chosen
signal reopening_chosen(is_told: bool)
signal tools_chosen

const NOT_SAVED := "Not saved:"
const OLD_BUILD := "gdblood:old-build"
const REOPEN := "gdblood:reopen"
const REOPEN_ANYWAY := "gdblood:reopen-anyway"
const TOOLS := "gdblood:tools"
# Programs that open a file at a line, if the editor's settings name none.
const EDITORS: Array[String] = ["code", "codium", "cursor", "zed", "subl"]

# `game/main.blood:17:48`, with the line, and the column if there is one.
var _place := RegEx.create_from_string("([^\\s:()'\"`]+\\.[A-Za-z]+):(\\d+)(?::(\\d+))?")
var _folder := ""
var _link := RegEx.create_from_string("https?://[^\\s)]+")


func _init() -> void:
	name = "Blood"
	custom_minimum_size.y = 200 * EditorInterface.get_editor_scale()
	selection_enabled = true
	context_menu_enabled = true
	focus_mode = Control.FOCUS_ALL
	meta_clicked.connect(_open)


## Shows the first mistake large, and below it all that the build said. `folder` is where its paths begin.
func show_failure(headline: String, said: String, folder: String, has_old_build := false) -> void:
	clear()
	_add_headline(headline, folder)
	_add_code_around(_place.search(headline), folder)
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
	add_text("Your code is built. Press Play.")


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
	elif meta.begins_with("http"):
		OS.shell_open(meta)
	else:
		var place := meta.split("\n")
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
