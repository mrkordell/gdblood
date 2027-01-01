# Written by gdblood. It keeps this file up to date, so changes to it are lost.
@tool
extends RefCounted
## Runs a build of gdblood and shows that in the editor's window until it ends.
##
## Godot waits for the answer of a plugin before it plays or exports, and does nothing meanwhile. So this draws, and reads
## the window's events, which keeps the system from calling the editor hung. It holds the answer back rather than play
## later by itself: a plugin cannot learn which scene, with which arguments or on which device somebody wanted to play.

const STOPPED := -1
# In milliseconds. The editor does nothing else, and a build needs the processor more.
const STEP := 50
# Until the build says something.
const QUICK_STEP := 4
const DIM := Color(0, 0, 0, 0.5)
const BACK := Color(0.1, 0.1, 0.12)
const FAINT := Color(1, 1, 1, 0.6)
const CANCEL_BG := Color(0.24, 0.24, 0.28)
const CANCEL_BORDER := Color(1, 1, 1, 0.35)

## All that the build has said, without colours.
var output := ""

var _title := ""
var _item := RID()
var _window: Window
var _is_stopped := false
var _cancel_rect := Rect2()
# -1 until somebody has asked.
static var _can_tie := -1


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


static func format_elapsed(seconds: int) -> String:
	var s := maxi(seconds, 0)
	if s < 60:
		return "%d s" % s
	return "%dm %02ds" % [s / 60, s % 60]


static func tail_lines(text: String, max_lines := 4) -> String:
	var clean := RegEx.create_from_string("\\x1b\\[[0-9;]*m").sub(text, "", true)
	var kept := PackedStringArray()
	for raw_line: String in clean.replace("\r\n", "\n").split("\n"):
		var line := raw_line.strip_edges().trim_prefix("gdblood: ")
		if not line.is_empty():
			kept.append(line)
	if kept.is_empty():
		return ""
	var start := maxi(0, kept.size() - maxi(max_lines, 1))
	return "\n".join(kept.slice(start))


func _ensure_hot_reload_state() -> void:
	if not (get("output") is String):
		output = ""
	if not (get("_title") is String):
		_title = ""
	if not (get("_is_stopped") is bool):
		_is_stopped = false
	if not (get("_cancel_rect") is Rect2):
		_cancel_rect = Rect2()


## Requests cancellation of an in-progress build.
func stop() -> void:
	_is_stopped = true


## Returns the build's exit code, or `STOPPED` if somebody pressed Esc / Cancel or it could not start.
##
## With `--if-needed` in the command, nobody sees anything of it until it says that it has something to build.
func run(title: String, command: PackedStringArray, env_overrides: Variant = {}, on_progress: Callable = Callable()) -> int:
	_ensure_hot_reload_state()
	_title = title
	# This hands over each argument as it is. `OS.execute` would have a shell read them.
	var program := command[0]
	command = _tied_to_editor(command)
	var saved_env := _apply_env(env_overrides)
	var started := OS.execute_with_pipe(command[0], command.slice(1), false)
	_restore_env(saved_env)
	if started.is_empty():
		output = "%s could not be started." % program
		return STOPPED
	var pipes: Array[FileAccess] = [started["stdio"], started["stderr"]]
	var bytes: Array[PackedByteArray] = [PackedByteArray(), PackedByteArray()]
	var began := Time.get_ticks_msec()
	var shown := 0
	var may_have_nothing := "--if-needed" in command
	if not may_have_nothing:
		print("gdblood: ", title)
	_is_stopped = false
	while OS.is_process_running(started["pid"]):
		_read(pipes, bytes)
		if shown == 0:
			if may_have_nothing and bytes[1].is_empty():
				OS.delay_msec(QUICK_STEP)
				continue
			_open()
		if Time.get_ticks_msec() >= shown:
			shown = Time.get_ticks_msec() + 200
			var elapsed := int((Time.get_ticks_msec() - began) / 1000)
			var tail := _log_tail(bytes)
			_draw(elapsed, tail)
			if on_progress.is_valid():
				on_progress.call(_title, elapsed, tail)
		if _window != null:
			DisplayServer.process_events()
		if _is_stopped:
			# What the build has started ends with it.
			var pid := int(started["pid"])
			if pid > 1:
				if OS.has_feature("macos") or OS.has_feature("linux"):
					# Signal the build's process group safely using `--` before the negative PGID.
					OS.execute("/bin/kill", ["-TERM", "--", "-%d" % pid])
				OS.kill(pid)
			_is_stopped = true
			break
		OS.delay_msec(STEP)
	_read(pipes, bytes)
	_close()
	output = _text(bytes[0]) + _text(bytes[1])
	return STOPPED if _is_stopped else OS.get_process_exit_code(started["pid"])


## Starts a build that nobody waits for or hears of. Returns its process, or -1.
func start(command: PackedStringArray, env_overrides: Variant = {}) -> int:
	command = _tied_to_editor(command)
	var saved_env := _apply_env(env_overrides)
	var pid := OS.create_process(command[0], command.slice(1))
	_restore_env(saved_env)
	return pid


func _apply_env(overrides: Variant) -> Dictionary:
	var saved := {}
	if not (overrides is Dictionary):
		return saved
	for key: String in overrides:
		saved[key] = {"had": OS.has_environment(key), "value": OS.get_environment(key)}
		OS.set_environment(key, str(overrides[key]))
	return saved


func _restore_env(saved: Dictionary) -> void:
	for key: String in saved:
		if saved[key]["had"]:
			OS.set_environment(key, str(saved[key]["value"]))
		else:
			OS.unset_environment(key)


# The build ends when the editor does, also when that crashes. Only Linux has a program for it. Elsewhere gdblood looks after
# the editor by itself.
func _tied_to_editor(command: PackedStringArray) -> PackedStringArray:
	var tie := PackedStringArray(["setpriv", "--pdeathsig", "TERM"])
	if _can_tie < 0:
		_can_tie = int(OS.has_feature("linux") and OS.execute(tie[0], tie.slice(1) + PackedStringArray(["true"])) == 0)
	return tie + command if _can_tie == 1 else command


func _stop() -> void:
	_is_stopped = true


# A short press or Cancel button click may happen between two looks at input.
func _hear(event: InputEvent) -> void:
	if event is InputEventKey and event.is_pressed() and event.get_keycode() == KEY_ESCAPE:
		_stop()
	elif event is InputEventMouseButton and event.is_pressed() and event.button_index == MOUSE_BUTTON_LEFT:
		if get("_cancel_rect") is Rect2 and _cancel_rect.has_point(event.position):
			_stop()


func _read(pipes: Array[FileAccess], bytes: Array[PackedByteArray]) -> void:
	for i in pipes.size():
		while true:
			var piece := pipes[i].get_buffer(65536)
			if piece.is_empty():
				break
			bytes[i].append_array(piece)


func _text(bytes: PackedByteArray) -> String:
	return RegEx.create_from_string("\\x1b\\[[0-9;]*m").sub(bytes.get_string_from_utf8(), "", true)


func _log_tail(bytes: Array[PackedByteArray]) -> String:
	var combined := _text(bytes[1])
	if combined.strip_edges().is_empty():
		combined = _text(bytes[0])
	return tail_lines(combined, 4)


func _open() -> void:
	if not _has_editor_node() or DisplayServer.get_name() == "headless":
		return
	var base := EditorInterface.get_base_control()
	if base == null:
		return
	_window = base.get_last_exclusive_window()
	if _window == null:
		return
	_item = RenderingServer.canvas_item_create()
	RenderingServer.canvas_item_set_parent(_item, _window.find_world_2d().canvas)
	RenderingServer.canvas_item_set_z_index(_item, RenderingServer.CANVAS_ITEM_Z_MAX)
	# Whoever closes the editor wants no build either.
	_window.get_tree().root.close_requested.connect(_stop)
	# Only Esc and the Cancel button are for us. A click elsewhere would start something in the middle of this.
	for window in _windows():
		window.gui_disable_input = true
		window.window_input.connect(_hear)


func _close() -> void:
	if _window == null:
		return
	RenderingServer.free_rid(_item)
	_window.get_tree().root.close_requested.disconnect(_stop)
	for window in _windows():
		window.gui_disable_input = false
		window.window_input.disconnect(_hear)
	_window = null
	_cancel_rect = Rect2()


func _windows() -> Array[Window]:
	return [_window] if _window == _window.get_tree().root else [_window, _window.get_tree().root]


# What a Control shows would wait for the next frame.
func _draw(seconds: int, detail: String) -> void:
	if _window == null:
		return
	var font := ThemeDB.fallback_font
	var unit := EditorInterface.get_editor_scale() if _has_editor_node() else 1.0
	var size := roundi(20 * unit)
	var small := roundi(14 * unit)
	var width := minf(680 * unit, _window.size.x - 2 * size)
	var box := Rect2(Vector2.ZERO, Vector2(width, size * 9.2))
	# Above the middle, where Godot's own progress is while it opens a project.
	box.position = ((Vector2(_window.size) - box.size) * Vector2(0.5, 0.22)).round()
	RenderingServer.canvas_item_clear(_item)
	RenderingServer.canvas_item_add_rect(_item, Rect2(Vector2.ZERO, _window.size), DIM)
	RenderingServer.canvas_item_add_rect(_item, box, BACK)
	var at := box.position + Vector2(size, size + font.get_ascent(size))
	font.draw_string(_item, at, _title, HORIZONTAL_ALIGNMENT_LEFT, -1, size)
	font.draw_string(_item, at, format_elapsed(seconds), HORIZONTAL_ALIGNMENT_RIGHT, width - 2 * size, size, FAINT)
	at.y += size * 1.6
	var tail_text := detail if not detail.is_empty() else "Working…"
	font.draw_multiline_string(_item, at, tail_text, HORIZONTAL_ALIGNMENT_LEFT, width - 2 * size, small, 4, FAINT)
	var btn_w := roundf(92 * unit)
	var btn_h := roundf(28 * unit)
	_cancel_rect = Rect2(box.end.x - size - btn_w, box.end.y - size * 0.55 - btn_h, btn_w, btn_h)
	RenderingServer.canvas_item_add_rect(_item, _cancel_rect, CANCEL_BG)
	RenderingServer.canvas_item_add_rect(_item, Rect2(_cancel_rect.position, Vector2(_cancel_rect.size.x, 1)), CANCEL_BORDER)
	RenderingServer.canvas_item_add_rect(_item, Rect2(Vector2(_cancel_rect.position.x, _cancel_rect.end.y - 1), Vector2(_cancel_rect.size.x, 1)), CANCEL_BORDER)
	var btn_text_y := _cancel_rect.position.y + (btn_h + font.get_ascent(small) - font.get_descent(small)) * 0.5
	font.draw_string(_item, Vector2(_cancel_rect.position.x, btn_text_y), "Cancel", HORIZONTAL_ALIGNMENT_CENTER, btn_w, small, Color.WHITE)
	font.draw_string(_item, Vector2(box.position.x + size, btn_text_y), "Esc or Cancel stops this", HORIZONTAL_ALIGNMENT_LEFT, width - 2 * size - btn_w - size, small, FAINT)
	RenderingServer.force_draw()
