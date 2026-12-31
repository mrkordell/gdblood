# Written by gdblood. It keeps this file up to date, so changes to it are lost.
@tool
extends AcceptDialog
## Guided local install & setup dialog shown inside the Godot editor when `gdblood`, Blood, or the
## host C compiler is missing or out of date. Re-checks live on disk without restarting Godot.

const BuildPanel := preload("build_panel.gd")

signal check_and_build_requested
signal old_build_requested
signal xcode_tools_requested

const POLL_INTERVAL_SEC := 0.1

var _subtitle := Label.new()
var _checklist_title := Label.new()
var _rows := {}
var _install_heading := Label.new()
var _install_preview_label := Label.new()
var _install_steps := Label.new()
var _command_field := LineEdit.new()
var _copy_button := Button.new()
var _install_button := Button.new()
var _cancel_install_button := Button.new()
var _xcode_button := Button.new()
var _log_box := TextEdit.new()
var _feedback_label := Label.new()
var _check_button := Button.new()
var _releases_button := Button.new()
var _old_build_button := Button.new()

var _install_command := ""
var _current_os := "linux"
var _release_tag := BuildPanel.DEFAULT_RELEASE_TAG
var _has_library := false
var _install_pid := -1
var _install_pipes: Array[FileAccess] = []
var _install_timer: Timer
var _is_busy := false
var _ansi_re := RegEx.create_from_string("\\x1b\\[[0-9;]*m")


func _init() -> void:
	name = "GdBloodSetupDialog"
	title = "Set up GDBlood"
	unresizable = false
	get_ok_button().text = "Close"
	var scale := _editor_scale()
	min_size = Vector2i(roundi(640 * scale), roundi(420 * scale))

	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", roundi(10 * scale))
	add_child(root)

	_subtitle.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	root.add_child(_subtitle)

	var checklist_panel := PanelContainer.new()
	root.add_child(checklist_panel)
	var checklist_box := VBoxContainer.new()
	checklist_box.add_theme_constant_override("separation", roundi(6 * scale))
	checklist_panel.add_child(checklist_box)

	_checklist_title.text = "Toolchain Status"
	checklist_box.add_child(_checklist_title)

	for key: String in ["gdblood", "blood", "compiler"]:
		_rows[key] = _make_status_row(checklist_box, scale)

	var sep := HSeparator.new()
	root.add_child(sep)

	_install_heading.text = "One-Step Local Install"
	root.add_child(_install_heading)

	var preview_panel := PanelContainer.new()
	root.add_child(preview_panel)
	_install_preview_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	preview_panel.add_child(_install_preview_label)

	_install_steps.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	root.add_child(_install_steps)

	var cmd_row := HBoxContainer.new()
	cmd_row.add_theme_constant_override("separation", roundi(6 * scale))
	root.add_child(cmd_row)

	_command_field.editable = false
	_command_field.selecting_enabled = true
	_command_field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cmd_row.add_child(_command_field)

	_copy_button.text = "Copy Install Command"
	_copy_button.pressed.connect(_on_copy_pressed)
	cmd_row.add_child(_copy_button)

	var install_row := HBoxContainer.new()
	install_row.add_theme_constant_override("separation", roundi(8 * scale))
	root.add_child(install_row)

	_install_button.text = "Install Now"
	_install_button.pressed.connect(_on_install_pressed)
	install_row.add_child(_install_button)

	_cancel_install_button.text = "Cancel"
	_cancel_install_button.visible = false
	_cancel_install_button.pressed.connect(cancel_install)
	install_row.add_child(_cancel_install_button)

	_xcode_button.text = "Install Apple Command Line Tools"
	_xcode_button.visible = false
	_xcode_button.pressed.connect(_on_xcode_pressed)
	install_row.add_child(_xcode_button)

	_releases_button.text = "Open Releases"
	_releases_button.pressed.connect(_on_releases_pressed)
	install_row.add_child(_releases_button)

	_log_box.editable = false
	_log_box.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_log_box.custom_minimum_size.y = roundi(120 * scale)
	_log_box.visible = false
	root.add_child(_log_box)

	_feedback_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_feedback_label.visible = false
	root.add_child(_feedback_label)

	var action_row := HBoxContainer.new()
	action_row.add_theme_constant_override("separation", roundi(12 * scale))
	root.add_child(action_row)

	_check_button.text = "Check Again & Build"
	_check_button.pressed.connect(_on_check_and_build_pressed)
	action_row.add_child(_check_button)

	_old_build_button.text = "Play with prebuilt library"
	_old_build_button.visible = false
	_old_build_button.pressed.connect(_on_old_build_pressed)
	action_row.add_child(_old_build_button)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	action_row.add_child(spacer)

	close_requested.connect(_on_closed)
	confirmed.connect(_on_closed)
	canceled.connect(_on_closed)


func _exit_tree() -> void:
	cancel_install()


func _make_status_row(parent: Control, scale: float) -> Dictionary:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", roundi(8 * scale))
	parent.add_child(row)

	var badge := Label.new()
	badge.custom_minimum_size.x = roundi(110 * scale)
	row.add_child(badge)

	var name_label := Label.new()
	name_label.custom_minimum_size.x = roundi(130 * scale)
	row.add_child(name_label)

	var detail := Label.new()
	detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	detail.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(detail)

	return {"badge": badge, "name": name_label, "detail": detail, "status": "missing"}


## Updates the dialog checklist, OS-specific install command, and optional prebuilt fallback from a live probe.
func update_status(probe: Dictionary, context := {}) -> void:
	_current_os = str(probe.get("os", BuildPanel.current_os()))
	var wanted := str(probe.get("wanted_blood", "0.0.28"))
	_release_tag = BuildPanel.sanitize_release_tag(str(probe.get("gdblood_tag", BuildPanel.DEFAULT_RELEASE_TAG)))
	_has_library = bool(context.get("has_library", false))
	var status_kind := str(context.get("status", "missing_library"))

	var gdblood_info: Dictionary = probe.get("gdblood", {})
	var blood_info: Dictionary = probe.get("blood", {})
	var compiler_info: Dictionary = probe.get("compiler", {})
	var blood_status := str(blood_info.get("status", "missing"))
	var blood_mismatch := blood_status == "wrong_version" or bool(blood_info.get("version_mismatch", false))
	var found_ver := str(blood_info.get("version", ""))

	_checklist_title.text = "Toolchain Status — this project's gdblood/ requires Blood %s" % wanted

	if blood_mismatch and not found_ver.is_empty():
		_subtitle.text = "This project's gdblood/ requires Blood %s, but Blood %s was found on this machine. Run the one-step installer targeting Blood %s (or `gdblood update`), then click Check Again & Build — no Godot restart needed." % [wanted, found_ver, wanted]
	elif bool(probe.get("ready", false)):
		_subtitle.text = "GDBlood, Blood %s (required by this project's gdblood/), and the C compiler are ready. Click Check Again & Build to compile this project and play without restarting Godot." % wanted
	elif bool(compiler_info.get("needs_xcode_clt", false)):
		_subtitle.text = "Apple's Command Line Tools are needed to build native libraries on macOS. Install them first, then run the one-step installer for Blood %s and click Check Again & Build." % wanted
	elif status_kind == "missing_compiler" or str(compiler_info.get("status", "")) == "missing":
		_subtitle.text = "No C compiler was found on this machine. Install clang (Linux) or run the one-step installer (Windows includes llvm-mingw), then click Check Again & Build — no Godot restart needed."
	elif status_kind == "outdated" and _has_library:
		_subtitle.text = "Your .blood files changed since the existing library was built. Install GDBlood + Blood %s (required by this project's gdblood/) once to build locally — no Godot restart needed." % wanted
	else:
		_subtitle.text = "Install GDBlood and Blood %s (required by this project's gdblood/) once on this computer to build and play this project locally. No Godot restart is needed after installing." % wanted

	_set_row("gdblood", "gdblood CLI", str(gdblood_info.get("status", "missing")), str(gdblood_info.get("detail", "Not installed")))
	var shown_blood_status := "wrong_version" if blood_mismatch else blood_status
	_set_row("blood", "Blood %s" % wanted, shown_blood_status, str(blood_info.get("detail", "Not installed")))
	_set_row("compiler", "C Compiler / SDK", str(compiler_info.get("status", "missing")), str(compiler_info.get("detail", "Not installed")))

	var preview := install_preview(_current_os, wanted, _release_tag)
	_install_preview_label.text = str(preview["summary"])

	var guide := BuildPanel.install_guide(_current_os, wanted, _release_tag)
	_install_command = str(guide.get("command", ""))
	_install_steps.text = str(guide.get("steps", ""))
	_command_field.text = _install_command
	_copy_button.text = "Copy Install Command"

	_xcode_button.visible = bool(compiler_info.get("needs_xcode_clt", false))
	_old_build_button.visible = _has_library
	_update_button_states()


## Returns transparent pre-download details (what, from where, approximate size, destination folder)
## shown in the dialog before the user clicks "Install Now".
static func install_preview(os_name: String, wanted_blood: String, release_tag := BuildPanel.DEFAULT_RELEASE_TAG) -> Dictionary:
	var os := os_name.to_lower()
	var tag := BuildPanel.sanitize_release_tag(release_tag)
	var installer_script := "scripts/install.ps1" if os == "windows" else "scripts/install.sh"
	var what := "gdblood CLI %s and pinned Blood %s (required by this project's gdblood/)" % [tag, wanted_blood]
	var source := "GitHub Releases (%s) via %s (mrkordell/gdblood %s, anomalyco/blood; targets Blood %s)" % [tag, installer_script, tag, wanted_blood]
	var size := "~90 MB"
	var destination := "~/.local/share/gdblood/tools (symlinks in ~/.local/bin)"
	if os == "windows":
		what = "gdblood CLI %s, pinned Blood %s (required by this project's gdblood/), and llvm-mingw C compiler" % [tag, wanted_blood]
		source = "GitHub Releases (%s) via %s (mrkordell/gdblood %s, anomalyco/blood, mstorsjo/llvm-mingw; targets Blood %s)" % [tag, installer_script, tag, wanted_blood]
		size = "~260 MB (includes llvm-mingw)"
		destination = "%LOCALAPPDATA%\\gdblood\\tools"
	elif os == "macos":
		destination = "~/Library/Caches/gdblood/tools (linked to ~/.local/share/gdblood/tools)"
	var summary := "Downloads: %s\nFrom: %s\nApproximate size: %s\nDestination: %s\nNothing is downloaded until you click Install Now." % [what, source, size, destination]
	return {
		"what": what,
		"from": source,
		"size": size,
		"destination": destination,
		"wanted_blood": wanted_blood,
		"release_tag": tag,
		"summary": summary,
	}


func get_install_preview_text() -> String:
	return _install_preview_label.text


func get_checklist_heading() -> String:
	return _checklist_title.text


func get_subtitle_text() -> String:
	return _subtitle.text


func _set_row(key: String, label_text: String, status: String, detail_text: String) -> void:
	if not _rows.has(key):
		return
	var row: Dictionary = _rows[key]
	row["status"] = status
	var badge: Label = row["badge"]
	var name_label: Label = row["name"]
	var detail: Label = row["detail"]
	name_label.text = label_text
	detail.text = detail_text
	if status == "ok":
		badge.text = "[OK]"
		badge.add_theme_color_override("font_color", _status_color("success"))
	elif status == "wrong_version" or status == "warn":
		badge.text = "[Update]"
		badge.add_theme_color_override("font_color", _status_color("warning"))
	else:
		badge.text = "[Missing]"
		badge.add_theme_color_override("font_color", _status_color("error"))


## Updates transient busy state while re-probing or building.
func set_busy(busy: bool, message := "") -> void:
	_is_busy = busy
	if not message.is_empty():
		set_feedback(message, false)
	_update_button_states()


## Shows a status or error line inside the dialog.
func set_feedback(message: String, is_error := false) -> void:
	_feedback_label.text = message
	_feedback_label.visible = not message.is_empty()
	if not message.is_empty():
		_feedback_label.add_theme_color_override("font_color", _status_color("error" if is_error else "success"))


## Returns the OS-specific shell command and arguments used by "Install Now".
static func installer_launch_args(os_name: String, release_tag := BuildPanel.DEFAULT_RELEASE_TAG) -> Dictionary:
	var os := os_name.to_lower()
	var cmd := BuildPanel.install_command_for(os, release_tag)
	if os == "windows":
		return {
			"program": "powershell.exe",
			"fallback_program": "pwsh.exe",
			"args": PackedStringArray(["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", cmd]),
		}
	return {
		"program": "/bin/sh",
		"fallback_program": "sh",
		"args": PackedStringArray(["-c", cmd]),
	}


func get_install_command() -> String:
	return _install_command


func get_checklist_rows() -> Dictionary:
	var out := {}
	for key: String in _rows:
		var row: Dictionary = _rows[key]
		out[key] = {
			"status": str(row["status"]),
			"badge": (row["badge"] as Label).text,
			"name": (row["name"] as Label).text,
			"detail": (row["detail"] as Label).text,
		}
	return out


func is_old_build_visible() -> bool:
	return _old_build_button.visible


func is_xcode_clt_visible() -> bool:
	return _xcode_button.visible


func is_installing() -> bool:
	return _install_pid > 1


## Starts the platform one-step installer in the background and streams its output into the dialog log.
func start_install() -> bool:
	return start_install_spec(installer_launch_args(_current_os, _release_tag))


## Starts a caller-supplied `{program, fallback_program, args}` installer spec in the background.
func start_install_spec(spec: Dictionary) -> bool:
	if is_installing():
		return false
	var args: PackedStringArray = spec["args"]
	var started := OS.execute_with_pipe(str(spec["program"]), args, false)
	if started.is_empty() and not str(spec.get("fallback_program", "")).is_empty():
		started = OS.execute_with_pipe(str(spec["fallback_program"]), args, false)
	if started.is_empty():
		set_feedback("Could not start the installer automatically. Copy the command above and run it in a terminal, then click Check Again & Build.", true)
		return false
	var pid := int(started["pid"])
	if pid <= 1:
		set_feedback("Could not track the installer process safely. Copy the command above and run it in a terminal, then click Check Again & Build.", true)
		return false
	_install_pid = pid
	_install_pipes = [started["stdio"], started["stderr"]]
	_log_box.text = "Running installer: %s\n" % _install_command
	_log_box.visible = true
	set_feedback("Installing GDBlood toolchain… this can take a minute.", false)
	_update_button_states()
	if _install_timer == null:
		_install_timer = Timer.new()
		_install_timer.wait_time = POLL_INTERVAL_SEC
		_install_timer.autostart = true
		_install_timer.timeout.connect(_poll_install)
		add_child(_install_timer)
	elif _install_timer.is_inside_tree():
		_install_timer.start()
	return true


func cancel_install() -> void:
	if _install_timer != null:
		_install_timer.stop()
	if _install_pid > 1:
		var pid := _install_pid
		if OS.is_process_running(pid):
			if OS.has_feature("windows"):
				OS.execute("taskkill", ["/PID", str(pid), "/T", "/F"])
			else:
				# OS.execute_with_pipe starts the child as its own process-group leader (PGID == pid).
				# Signal the whole group with SIGTERM first so curl/tar/inner sh run trap cleanup,
				# then force-kill any stragglers after a brief grace period.
				OS.execute("pkill", ["-TERM", "-g", str(pid)])
				var waited_ms := 0
				while waited_ms < 300 and OS.is_process_running(pid):
					OS.delay_msec(20)
					waited_ms += 20
				OS.execute("pkill", ["-KILL", "-g", str(pid)])
			if OS.is_process_running(pid):
				OS.kill(pid)
		_install_pid = -1
		_install_pipes.clear()
		_append_log("\n[Installer cancelled]\n")
		set_feedback("Installation cancelled. Each component is staged atomically and safe to re-run — click Install Now to try again, or run the command in a terminal.", true)
	_update_button_states()


func _poll_install() -> void:
	if _install_pid <= 1:
		if _install_timer != null:
			_install_timer.stop()
		return
	_drain_install_pipes()
	if OS.is_process_running(_install_pid):
		return
	var exit_code := OS.get_process_exit_code(_install_pid)
	_drain_install_pipes()
	_install_pid = -1
	_install_pipes.clear()
	if _install_timer != null:
		_install_timer.stop()
	_update_button_states()
	if exit_code == 0:
		_append_log("\n[Installer finished — checking toolchain and building…]\n")
		set_feedback("Install complete! Re-checking toolchain and building…", false)
		check_and_build_requested.emit()
	else:
		_append_log("\n[Installer exited with code %d]\n" % exit_code)
		set_feedback("Installer did not complete (exit code %d). If you are offline or behind a firewall, each component is staged atomically and safe to re-run — check your connection and retry, or use Open Releases." % exit_code, true)


func _drain_install_pipes() -> void:
	for pipe: FileAccess in _install_pipes:
		if pipe == null:
			continue
		while true:
			var chunk := pipe.get_buffer(65536)
			if chunk.is_empty():
				break
			var clean := _ansi_re.sub(chunk.get_string_from_utf8(), "", true)
			_append_log(clean)


func _append_log(text: String) -> void:
	if text.is_empty():
		return
	_log_box.text += text
	_log_box.scroll_vertical = _log_box.get_line_count()


func _update_button_states() -> void:
	var installing := is_installing()
	_install_button.disabled = installing or _is_busy
	_install_button.text = "Installing…" if installing else "Install Now"
	_cancel_install_button.visible = installing
	_check_button.disabled = installing or _is_busy
	_xcode_button.disabled = installing or _is_busy
	_old_build_button.disabled = installing or _is_busy


func _on_copy_pressed() -> void:
	if _install_command.is_empty():
		return
	if DisplayServer.get_name() != "headless":
		DisplayServer.clipboard_set(_install_command)
	_copy_button.text = "Copied!"


func _on_install_pressed() -> void:
	start_install()


func _on_xcode_pressed() -> void:
	set_feedback("Opening Apple's Command Line Tools installer… click Check Again & Build once it finishes.", false)
	xcode_tools_requested.emit()


func _on_releases_pressed() -> void:
	if DisplayServer.get_name() != "headless":
		OS.shell_open(BuildPanel.RELEASES_URL)


func _on_check_and_build_pressed() -> void:
	check_and_build_requested.emit()


func _on_old_build_pressed() -> void:
	hide()
	old_build_requested.emit()


func _on_closed() -> void:
	if is_installing():
		cancel_install()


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


static func _editor_scale() -> float:
	if _has_editor_node():
		return EditorInterface.get_editor_scale()
	return 1.0


static func _status_color(kind: String) -> Color:
	if _has_editor_node():
		var theme := EditorInterface.get_editor_theme()
		if theme != null:
			if kind == "success":
				return theme.get_color("success_color", "Editor")
			if kind == "warning":
				return theme.get_color("warning_color", "Editor")
			return theme.get_color("error_color", "Editor")
	if kind == "success":
		return Color(0.45, 0.85, 0.45)
	if kind == "warning":
		return Color(0.95, 0.78, 0.30)
	return Color(0.95, 0.42, 0.42)
