# Checks that `show_rows` keeps the rows of a list, with what the player does in them.
# godot --headless --path . --script shop_rows_test.gd
extends SceneTree


class ErrorLog extends Logger:
	var _messages := PackedStringArray()

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, _error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		# On a slow machine gdblood advises against edits in a loop. That is no error.
		if rationale.begins_with("`edit` copied the state of ") or code.begins_with("`edit` copied the state of "):
			return
		_messages.append(rationale if rationale else code)

	func take() -> String:
		var text := "\n".join(_messages)
		_messages.clear()
		return text


var errors := ErrorLog.new()
var failures := 0
var made := 0
var freed := 0


func _initialize() -> void:
	OS.add_logger(errors)
	await process_frame
	await _check_shops()
	await _check_teams()
	await _check_tweens()
	await _check_typing()
	await _check_one_container()
	OS.remove_logger(errors)
	if failures == 0:
		print("GDBLOOD_ROWS_PASS")
	quit(1 if failures else 0)


func _check_shops() -> void:
	var kept := KeptShop.new()
	var rebuilt := RebuiltShop.new()
	root.add_child(kept)
	root.add_child(rebuilt)
	await process_frame
	_expect(_texts(kept) == _texts(rebuilt) and kept.get_child_count() == 3, "the shops differ: %s" % [_texts(kept)])
	node_added.connect(func(_node: Node) -> void: made += 1)
	node_removed.connect(func(_node: Node) -> void: freed += 1)

	var lamp: Button = kept.get_child(1)
	lamp.grab_focus()
	lamp.pressed.emit()
	await process_frame
	_expect(made == 0 and freed == 0, "a purchase made %d rows and removed %d" % [made, freed])
	_expect(lamp == kept.get_child(1) and lamp.has_focus() and lamp.text == "Buy Lamp for 5 (have 1)", "the pressed row became: " + lamp.text)
	# The third item did not change, only the money did.
	_expect(kept.get_child(2).disabled, "a row does not follow the rest of the state")

	rebuilt.get_child(1).grab_focus()
	rebuilt.get_child(1).pressed.emit()
	await process_frame
	print("one purchase, with all rows made again: %d made, %d removed; with rows kept: 0 and 0" % [made, freed])
	_expect(made == 3 and freed == 3 and root.gui_get_focus_owner() == null, "the other shop kept something")
	_expect(_texts(kept) == _texts(rebuilt), "after a purchase the shops differ")
	await process_frame
	kept.free()
	rebuilt.free()
	_expect_no_error("the shops")


func _check_teams() -> void:
	var list := TeamList.new()
	var footer := Label.new()
	list.add_child(footer)
	var scroll := ScrollContainer.new()
	scroll.size = Vector2(200, 60)
	root.add_child(scroll)
	scroll.add_child(list)
	list.set_all("red:Ann,Bo blue:Cy green:Di,Ed,Flo gold:Gus")
	await process_frame
	await process_frame
	scroll.scroll_vertical = 40
	var scrolled := scroll.scroll_vertical
	_expect(scrolled > 0, "nothing to scroll")
	var green := list.get_child(2)
	var ed: LineEdit = green.get_child(1)
	ed.grab_focus()
	ed.caret_column = 1
	green.modulate.a = 0.5

	# Moved, added and removed, in both lists.
	list.set_all("green:Ed,Hal,Di blue:Cy,Ivy pink:Jo gold:Gus")
	await process_frame
	_expect(_teams(list) == [["Ed", "Hal", "Di"], ["Cy", "Ivy"], ["Jo"], ["Gus"]], "it showed %s" % [_teams(list)])
	_expect(list.get_child(-1) == footer and list.get_child(0) == green and green.get_child(0) == ed, "a row was made again")
	_expect(ed.has_focus() and ed.caret_column == 1 and green.modulate.a == 0.5, "a moved row lost its focus, caret or colour")
	await process_frame
	await process_frame
	_expect(scroll.scroll_vertical == scrolled, "the list scrolled to %d" % scroll.scroll_vertical)

	# Freed by somebody else, at once and later.
	list.get_child(1).free()
	list.get_child(1).queue_free()
	list.set_all("green:Ed blue:Cy pink:Jo gold:Gus")
	await process_frame
	_expect(_teams(list) == [["Ed"], ["Cy"], ["Jo"], ["Gus"]], "after rows were freed it showed %s" % [_teams(list)])
	_expect_no_error("the teams")

	# Two items with one key both show, and the third time nothing is left over.
	list.set_all("green:Ed,Ed gold:Gus")
	await process_frame
	_expect("two rows have the key `Ed`" in errors.take(), "a doubled key was not reported")
	_expect(_teams(list) == [["Ed", "Ed"], ["Gus"]], "with a doubled key it showed %s" % [_teams(list)])
	list.set_all("green:Ed")
	await process_frame
	_expect(_teams(list) == [["Ed"]], "after a doubled key it showed %s" % [_teams(list)])
	list.set_all("")
	await process_frame
	_expect(_teams(list) == [], "an empty list showed %s" % [_teams(list)])
	list.set_all("green:Ed")
	await process_frame
	list.set_all("pink:Jo gold:Gus")
	await process_frame
	_expect(_teams(list) == [["Jo"], ["Gus"]] and list.get_child(-1) == footer, "new rows came below the footer")
	list.set_all("nobody:Al gold:Gus")
	await process_frame
	_expect("the row for `nobody` could not be made" in errors.take(), "a row that was not made was not reported")
	_expect(_teams(list) == [["Gus"]], "without one row it showed %s" % [_teams(list)])
	scroll.free()
	_expect_no_error("the end")


# A tween stops while its node is out of the tree, and ends with it.
func _check_tweens() -> void:
	var list := TeamList.new()
	list.add_child(Label.new())
	root.add_child(list)
	list.set_all("red:Ann blue:Cy green:Di,Ed")
	await process_frame
	var green := list.get_child(2)
	var ed := green.get_child(1)
	var red := list.get_child(0)
	var left := []
	for row: Node in [green, ed, red]:
		row.tree_exiting.connect(func() -> void: left.append(row.get_index()))
	var tweens: Array[Tween] = []
	for row: Node in [green, ed, red]:
		var tween := row.create_tween()
		tween.tween_property(row, "modulate:a", 0.0, 1.0)
		tweens.append(tween)
	while tweens[0].get_total_elapsed_time() < 0.3:
		await process_frame
	var elapsed := tweens[0].get_total_elapsed_time()
	var alpha: float = green.modulate.a
	_expect(elapsed < 1.0 and alpha > 0.0 and alpha < 1.0, "the tween is not half done: %s after %s s" % [alpha, elapsed])

	# Both rows move, and the red one goes.
	list.set_all("green:Ed,Di blue:Cy")
	await process_frame
	_expect(list.get_child(0) == green and green.get_child(0) == ed and left.size() == 1, "a moved row left the tree")
	_expect(tweens[0].is_running() and tweens[1].is_running(), "a moved row lost its tween")
	_expect(tweens[0].get_total_elapsed_time() > elapsed and green.modulate.a < alpha, "a tween started again")
	var deadline := Time.get_ticks_msec() + 30000
	while (tweens[0].is_valid() or tweens[1].is_valid()) and Time.get_ticks_msec() < deadline:
		_expect(green.modulate.a <= alpha, "the colour went back")
		alpha = green.modulate.a
		await process_frame
	_expect(green.modulate.a == 0.0 and ed.modulate.a == 0.0, "the tweens ended at %s and %s" % [green.modulate.a, ed.modulate.a])
	_expect(not is_instance_valid(red) and not tweens[2].is_valid(), "the tween of a row that is gone went on")
	list.free()
	_expect_no_error("the tweens")


# With real keys, through a rule and back into the control that has the keyboard.
func _check_typing() -> void:
	var list := TypedList.new()
	for control: TextEdit in [TextEdit.new(), CodeEdit.new()]:
		control.name = "Code" if control is CodeEdit else "Plain"
		control.custom_minimum_size = Vector2(200, 100)
		list.add_child(control)
	root.add_child(list)
	await process_frame
	await process_frame
	var line: LineEdit = list.get_child(1)
	line.edit()
	await _type("abc")
	_expect(line.text == "abc" and line.caret_column == 3, "`abc` became `%s`" % line.text)
	line.caret_column = 1
	await _type("xy")
	_expect(line.text == "axybc" and line.caret_column == 3, "typing in the middle gave `%s`" % line.text)
	_expect(list.get_child(1) == line and list.get_child(0).text == "", "another row was filled")
	# The rule makes another text of it.
	list.be_tidy()
	await _type("z")
	_expect(line.text == "axyZbc" and line.caret_column == 4, "the rule's text came as `%s`, with the caret at %d" % [line.text, line.caret_column])
	line.caret_column = 6
	await _type("(c)")
	_expect(line.text == "axyZbc©" and line.caret_column == 7, "at the end it became `%s`, with the caret at %d" % [line.text, line.caret_column])

	for control: TextEdit in [list.get_node("Plain"), list.get_node("Code")]:
		list.write_note("")
		await process_frame
		control.grab_focus()
		await _type("ab\ncd")
		_expect(control.text == "ab\ncd", "in a %s it became `%s`" % [control.get_class(), control.text])
		control.set_caret_line(0)
		control.set_caret_column(1)
		await _type("xy")
		_expect(control.text == "axyb\ncd" and control.get_caret_line() == 0 and control.get_caret_column() == 3, "in the middle it gave `%s`" % control.text)
		list.write_note("long\ntext")
		await process_frame
		_expect(control.text == "long\ntext" and control.get_caret_line() == 0 and control.get_caret_column() == 3, "another text moved the caret")
		control.set_caret_line(1)
		control.set_caret_column(4)
		list.write_note("one\ntwo\nthree")
		await process_frame
		_expect(control.get_caret_line() == 2 and control.get_caret_column() == 5, "the caret left the end")
		# A `TextEdit` keeps no `\r`, and that is no difference.
		list.write_note("one\r\ntwo")
		await process_frame
		var again := [0]
		control.text_set.connect(func() -> void: again[0] += 1)
		control.select_all()
		list.typed("other %s" % control.name, 2)
		await process_frame
		_expect(line.text == "other %s" % control.name and control.text == "one\ntwo", "the note with Windows' line ends came as `%s`" % control.text.c_escape())
		_expect(again[0] == 0 and control.has_selection(), "the same text was set again")
	list.free()
	_expect_no_error("typing")


func _type(text: String) -> void:
	for letter in text:
		var key := InputEventKey.new()
		key.pressed = true
		if letter == "\n":
			key.keycode = KEY_ENTER
		else:
			key.unicode = letter.unicode_at(0)
		root.push_input(key)
		await process_frame
		await process_frame


func _check_one_container() -> void:
	var list := OneContainer.new()
	root.add_child(list)
	await process_frame
	_expect(_labels(list) == ["one", "two"], "it showed %s" % [_labels(list)])
	# As after a live reload in which the key became another type.
	list.choose(true, false)
	await process_frame
	_expect(_labels(list) == ["1", "2", "3"], "with keys of another type it showed %s" % [_labels(list)])
	list.choose(false, true)
	await process_frame
	_expect(_labels(list) == ["one", "two"], "and back it showed %s" % [_labels(list)])
	_expect_no_error("one list at a time")
	list.choose(true, true)
	await process_frame
	var said := errors.take()
	var lines := FileAccess.get_file_as_string("res://../shop_rows.blood").split("\n")
	var first := 0
	for i in lines.size():
		if lines[i].ends_with("// names"):
			first = i + 1
	_expect("another one at callback_checks/shop_rows.blood:%d, in `OneContainer.changed`" % first in said, "two lists in one container: " + said)
	list.free()


func _labels(list: Node) -> Array:
	return list.get_children().map(func(label: Label) -> String: return label.text)


func _texts(shop: Node) -> Array:
	return shop.get_children().map(func(button: Button) -> String: return button.text + str(button.disabled))


func _teams(list: Node) -> Array:
	return list.get_children().slice(0, -1).map(func(row: Node) -> Array:
		return row.get_children().map(func(line: LineEdit) -> String: return line.text))


func _expect_no_error(what: String) -> void:
	var text := errors.take()
	_expect(text == "", "%s: %s" % [what, text])


func _expect(condition: bool, message: String) -> void:
	if condition:
		return
	failures += 1
	printerr("GDBLOOD_ROWS_FAIL: " + message)
