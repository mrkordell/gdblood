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

## All that the build has said, without colours.
var output := ""

var _title := ""
var _item := RID()
var _window: Window
var _is_stopped := false
# -1 until somebody has asked.
static var _can_tie := -1


## Returns the build's exit code, or `STOPPED` if somebody pressed Esc or it could not start.
##
## With `--if-needed` in the command, nobody sees anything of it until it says that it has something to build.
func run(title: String, command: PackedStringArray, env_overrides: Variant = {}) -> int:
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
			_draw((Time.get_ticks_msec() - began) / 1000, _last_line(bytes))
		if _window != null:
			DisplayServer.process_events()
			if _is_stopped:
				# What the build has started ends with it.
				var pid := int(started["pid"])
				if pid > 1:
					if OS.has_feature("macos"):
						# Not by itself there. Godot has made the build the first of a group, and Blood ends its compilers when it is asked to.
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


# A short press may begin and end between two looks at the keyboard.
func _hear(event: InputEvent) -> void:
	if event is InputEventKey and event.is_pressed() and event.get_keycode() == KEY_ESCAPE:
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


func _last_line(bytes: Array[PackedByteArray]) -> String:
	var lines := _text(bytes[1]).strip_edges().split("\n")
	return lines[-1].trim_prefix("gdblood: ")


func _open() -> void:
	if DisplayServer.get_name() == "headless":
		return
	_window = EditorInterface.get_base_control().get_last_exclusive_window()
	_item = RenderingServer.canvas_item_create()
	RenderingServer.canvas_item_set_parent(_item, _window.find_world_2d().canvas)
	RenderingServer.canvas_item_set_z_index(_item, RenderingServer.CANVAS_ITEM_Z_MAX)
	# Whoever closes the editor wants no build either.
	_window.get_tree().root.close_requested.connect(_stop)
	# Only Esc is for us. A click on a button of the editor would start something in the middle of this.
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


func _windows() -> Array[Window]:
	return [_window] if _window == _window.get_tree().root else [_window, _window.get_tree().root]


# What a Control shows would wait for the next frame.
func _draw(seconds: int, detail: String) -> void:
	if _window == null:
		return
	var font := ThemeDB.fallback_font
	var unit := EditorInterface.get_editor_scale()
	var size := roundi(20 * unit)
	var small := roundi(14 * unit)
	var width := minf(640 * unit, _window.size.x - 2 * size)
	var box := Rect2(Vector2.ZERO, Vector2(width, size * 6.2))
	# Above the middle, where Godot's own progress is while it opens a project.
	box.position = ((Vector2(_window.size) - box.size) * Vector2(0.5, 0.25)).round()
	RenderingServer.canvas_item_clear(_item)
	RenderingServer.canvas_item_add_rect(_item, Rect2(Vector2.ZERO, _window.size), DIM)
	RenderingServer.canvas_item_add_rect(_item, box, BACK)
	var at := box.position + Vector2(size, size + font.get_ascent(size))
	font.draw_string(_item, at, _title, HORIZONTAL_ALIGNMENT_LEFT, -1, size)
	font.draw_string(_item, at, "%d s" % seconds, HORIZONTAL_ALIGNMENT_RIGHT, width - 2 * size, size, FAINT)
	at.y += size * 1.6
	font.draw_multiline_string(_item, at, detail, HORIZONTAL_ALIGNMENT_LEFT, width - 2 * size, small, 2, FAINT)
	at.y = box.end.y - size * 0.7
	font.draw_string(_item, at, "Esc stops this", HORIZONTAL_ALIGNMENT_RIGHT, width - 2 * size, small, FAINT)
	RenderingServer.force_draw()
