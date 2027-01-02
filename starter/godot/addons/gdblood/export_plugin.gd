# Written by gdblood. It keeps this file up to date, so changes to it are lost.
@tool
extends EditorPlugin
## Builds the game's library when somebody opens the project or presses Play, and before each export. Nobody has to run a
## command first.

const RunningBuild := preload("running_build.gd")
const BuildPanel := preload("build_panel.gd")
const SetupDialog := preload("setup_dialog.gd")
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
var _export_filter := EditorFilesFilter.new()
var _colours := BloodColours.new()
var _panel: BuildPanel
var _setup_dialog: SetupDialog
var _guard := SceneGuard.new()
var _is_building := false
# True when missing-toolchain setup was triggered by pressing Play, so Check Again & Build launches Play on success.
var _setup_from_play := false
# Remembered onboarding context (`{"status": String, "has_library": bool}`) for reopening the setup dialog.
var _last_setup_context := {}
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
# Declared `.gdextension` editor library that failed ownership check, offered for explicit in-Godot replace & rebuild.
var _unowned_library_path := ""
# GUI-only first-launch progress banner (strictly guarded by `_has_editor_node()` + non-headless).
var _progress_banner: FirstLaunchBanner
var _probe_thread: Thread
var _probe_timer: Timer
var _probe_cancelled := false
var _probe_done := false
var _probe_result := {}
var _first_launch_started_msec := 0
var _active_build: RunningBuild


static func _has_editor_node() -> bool:
	return BuildPanel._has_editor_node()


static func _can_show_progress_banner() -> bool:
	return _has_editor_node() and DisplayServer.get_name() != "headless"


static func strip_blood_script(source: String) -> String:
	return LibraryBuilder.strip_blood_script(source)


static func should_include_runtime_export(features: PackedStringArray, is_debug: bool) -> bool:
	return LibraryBuilder.should_include_runtime_export(features, is_debug)


static func should_skip_export_file(path: String, include_runtime := false) -> bool:
	return LibraryBuilder.should_skip_export_file(path, include_runtime)


static func exclude_filter_blocks_runtime(exclude_filter: String) -> bool:
	return LibraryBuilder.exclude_filter_blocks_runtime(exclude_filter)


## Returns true only when the guided SetupDialog should auto-open:
## NEVER auto-open when a prebuilt library already exists on disk AND matches the source (`SourceHash.UP_TO_DATE`),
## even if Blood/gdblood/compiler are missing or wrong version — playtesters must start Play immediately.
static func should_auto_open_setup(has_library: bool, freshness_code: int) -> bool:
	return not (has_library and freshness_code == SourceHash.UP_TO_DATE)


static func probe_toolchain(gdblood: String, platform_override := "") -> Dictionary:
	return LibraryBuilder.probe_toolchain(gdblood, platform_override)


static func discovered_env(probe: Dictionary) -> Dictionary:
	return LibraryBuilder.discovered_env(probe)


func _enter_tree() -> void:
	_builder.is_running = _is_running
	add_export_plugin(_export_filter)
	add_export_plugin(_builder)
	var script_editor := EditorInterface.get_script_editor()
	if script_editor != null:
		script_editor.register_syntax_highlighter(_colours)
	_panel = BuildPanel.new()
	_panel.old_build_chosen.connect(_use_old_build)
	_panel.reopening_chosen.connect(_reopen)
	_panel.tools_chosen.connect(_install_tools)
	_panel.setup_guide_chosen.connect(_open_setup_dialog)
	_panel.check_and_build_chosen.connect(_check_again_and_build)
	_panel.replace_library_chosen.connect(_replace_and_rebuild)
	_panel.cancel_build_chosen.connect(_cancel_first_launch)
	add_control_to_bottom_panel(_panel, "Blood")
	_guard.copied.connect(_say_copied)
	_guard.saved.connect(_forget_copy)
	_guard.incomplete.connect(_say_incomplete)
	_guard.is_behind = _is_behind
	_guard.start()
	if _can_show_progress_banner() and _needs_first_launch_prepare():
		_begin_async_first_launch()
	else:
		_is_building = true
		_prepare_editor()
		_is_building = false
		_show_older_copies()


func _exit_tree() -> void:
	_cleanup_async_first_launch()
	if _tools_timer != null:
		_tools_timer.stop()
	if _setup_dialog != null:
		_setup_dialog.cancel_install()
		_setup_dialog.queue_free()
		_setup_dialog = null
	if get("_builder") is LibraryBuilder:
		remove_export_plugin(_builder)
	if get("_export_filter") is EditorFilesFilter:
		remove_export_plugin(_export_filter)
	var script_editor := EditorInterface.get_script_editor()
	if script_editor != null:
		script_editor.unregister_syntax_highlighter(_colours)
	_guard.stop()
	remove_control_from_bottom_panel(_panel)
	_panel.queue_free()


# Godot calls this right before it saves a scene.
func _apply_changes() -> void:
	_guard.come_first()


## Restores default values for fields added across plugin upgrades when Godot hot-reloads
## `export_plugin.gd` on top of an already-instantiated `EditorPlugin` / `LibraryBuilder`.
func _ensure_hot_reload_state() -> void:
	if not (get("_builder") is LibraryBuilder):
		_builder = LibraryBuilder.new()
		_builder.is_running = _is_running
		if is_inside_tree():
			add_export_plugin(_builder)
	if not (get("_export_filter") is EditorFilesFilter):
		_export_filter = EditorFilesFilter.new()
		if is_inside_tree():
			add_export_plugin(_export_filter)
	_export_filter.ensure_hot_reload_state()
	_builder.ensure_hot_reload_state()
	if not (get("_last_setup_context") is Dictionary):
		_last_setup_context = {}
	if not (get("_missing_blood_status") is String):
		_missing_blood_status = ""
	if not (get("_unowned_library_path") is String):
		_unowned_library_path = ""
	if not (get("_setup_from_play") is bool):
		_setup_from_play = false
	if not (get("_using_prebuilt") is bool):
		_using_prebuilt = false
	if not (get("_copies") is Dictionary):
		_copies = {}
	if not (get("_loaded") is Dictionary):
		_loaded = {}
	if not (get("_skipped_source") is String):
		_skipped_source = ""
	if not (get("_early_builds") is Array):
		_early_builds = []
	if not (get("_probe_cancelled") is bool):
		_probe_cancelled = false
	if not (get("_probe_done") is bool):
		_probe_done = false
	if not (get("_probe_result") is Dictionary):
		_probe_result = {}
	if not (get("_first_launch_started_msec") is int):
		_first_launch_started_msec = 0
	if _panel != null:
		if _panel.has_signal("setup_guide_chosen") and not _panel.is_connected("setup_guide_chosen", _open_setup_dialog):
			_panel.connect("setup_guide_chosen", _open_setup_dialog)
		if _panel.has_signal("check_and_build_chosen") and not _panel.is_connected("check_and_build_chosen", _check_again_and_build):
			_panel.connect("check_and_build_chosen", _check_again_and_build)
		if _panel.has_signal("replace_library_chosen") and not _panel.is_connected("replace_library_chosen", _replace_and_rebuild):
			_panel.connect("replace_library_chosen", _replace_and_rebuild)
		if _panel.has_signal("cancel_build_chosen") and not _panel.is_connected("cancel_build_chosen", _cancel_first_launch):
			_panel.connect("cancel_build_chosen", _cancel_first_launch)


# Godot calls this before it plays any scene, here or on another device. `false` keeps it from starting.
func _build() -> bool:
	_ensure_hot_reload_state()
	if _is_building:
		return false
	_is_building = true
	_setup_from_play = true
	var is_ready := true
	for extension: String in _builder.find_extensions():
		is_ready = is_ready and _make_ready(extension)
	_is_building = false
	if is_ready:
		_setup_from_play = false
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
	_ensure_hot_reload_state()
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
		_early_builds.append(RunningBuild.new().start(command + PackedStringArray(["build", extension.get_file().get_basename(), "--if-needed", "--in", project, "--root", workspace]), _builder.get_discovered_env()))


# Gives the editor the library of the present source: there is none in a fresh clone, and after a pull it is old. Godot has
# made the autoloads already, and opens the scenes after this.
func _prepare_editor() -> bool:
	_ensure_hot_reload_state()
	var is_shown := DisplayServer.get_name() != "headless"
	var to_load: Array[String] = []
	var all_ready := true
	var needs_reopen := false
	for extension: String in _builder.find_extensions():
		var library := _builder.find_editor_library(extension)
		var is_loaded := GDExtensionManager.is_extension_loaded(extension)
		if is_loaded:
			_note_loaded(extension)
		if is_loaded and not is_shown:
			continue  # Commands that start Godot without a window have built already, and save no scenes.
		var before := FileAccess.get_sha256(library) if is_loaded else ""
		if not _make_ready(extension):
			all_ready = false
			# Only mark `_began_behind` if the extension failed to load or Blood failed to build an updated library.
			# When the prebuilt library is already loaded and Blood is simply absent, reopening cannot load a newer build.
			if not is_loaded or _missing_blood_status.is_empty():
				needs_reopen = true
		elif is_loaded and FileAccess.get_sha256(library) != before and not OS.has_feature("linux"):
			# Only on Linux can an open editor change to another build.
			needs_reopen = true
			_panel.offer_reopening()
			make_bottom_panel_item_visible.call_deferred(_panel)
		elif not is_loaded or FileAccess.get_sha256(library) != before:
			to_load.append(extension)
	_began_behind = needs_reopen
	if to_load.is_empty():
		return all_ready
	var unknown := _guard.find_cached_unknown()
	for extension in to_load:
		if GDExtensionManager.is_extension_loaded(extension):
			GDExtensionManager.unload_extension(extension)
		if GDExtensionManager.load_extension(extension) != GDExtensionManager.LOAD_STATUS_OK:
			_began_behind = true
			all_ready = false
		elif not _began_behind:
			_note_loaded(extension)
	if _began_behind:
		return all_ready
	var repaired := _guard.read_again(unknown)
	_reload_open_blood_scenes()
	if is_shown:
		_clear_output.call_deferred()
		_close_popups.call_deferred(repaired)
	return all_ready


## Reloads any clean open scene tabs that had MissingNode placeholders (or use Blood classes) right
## after GDExtensionManager.load_extension() succeeds, clearing red crosses and warnings without
## restarting Godot. Unsaved scenes are left untouched (and protected by SceneGuard._save).
func _reload_open_blood_scenes() -> void:
	var open_scenes := EditorInterface.get_open_scenes()
	if open_scenes.is_empty():
		return
	var unsaved := EditorInterface.get_unsaved_scenes()
	var missing_paths := {}
	for root: Node in EditorInterface.get_open_scene_roots():
		if root != null and not root.scene_file_path.is_empty() and SceneGuard.has_missing_nodes(root):
			missing_paths[root.scene_file_path] = true
	var active_root := EditorInterface.get_edited_scene_root()
	var active_path := active_root.scene_file_path if active_root != null else ""
	for scene_path: String in open_scenes:
		if not (missing_paths.has(scene_path) or _guard.uses_blood(scene_path)):
			continue
		if scene_path in unsaved:
			if missing_paths.has(scene_path):
				_began_behind = true
			continue
		EditorInterface.reload_scene_from_path(scene_path)
	if not active_path.is_empty() and active_path in open_scenes:
		var now_root := EditorInterface.get_edited_scene_root()
		if now_root == null or now_root.scene_file_path != active_path:
			EditorInterface.open_scene_from_path(active_path)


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
	var build_args := PackedStringArray(["build", extension.get_file().get_basename(), "--if-needed", "--in", project, "--root", workspace])
	var progress_cb := _on_build_progress if _can_show_progress_banner() else Callable()
	var build_title := "Step 2/2: Compiling Blood extension…" if (get("_progress_banner") is FirstLaunchBanner and _progress_banner.visible) else "Building the Blood code…"
	if not command.is_empty():
		_active_build = build
		code = build.run(build_title, command + build_args, _builder.get_discovered_env(), progress_cb)
		_active_build = null
	if code != 0 and code != RunningBuild.STOPPED and code != NO_BLOOD and code != NO_COMPILER:
		var comp := _builder._probe_compiler(BuildPanel.current_os())
		if str(comp.get("status", "")) != "ok":
			code = NO_COMPILER
	if code == NO_BLOOD or code == NO_COMPILER:
		var probe := _builder.probe_toolchain(gdblood)
		var fresh_env := _builder.discovered_env(probe)
		if bool(probe.get("ready", false)):
			var probed_cmd: PackedStringArray = probe["gdblood"]["command"]
			if not probed_cmd.is_empty() and (command.is_empty() or fresh_env != _builder.get_discovered_env()):
				_builder.discovered_env_cache = fresh_env
				build = RunningBuild.new()
				_active_build = build
				code = build.run(build_title, probed_cmd + build_args, fresh_env, progress_cb)
				_active_build = null
		if code == NO_BLOOD or code == NO_COMPILER:
			var wanted := str(probe.get("wanted_blood", SourceHash.read_wanted_blood(gdblood)))
			if is_there:
				var check := _builder.check_library_freshness(workspace, gdblood, library, "any")
				if not should_auto_open_setup(true, int(check["code"])):
					_using_prebuilt = true
					_missing_blood_status = ""
					_last_setup_context = {"status": "prebuilt", "has_library": true}
					_panel.show_prebuilt_info(wanted, str(probe.get("gdblood_tag", BuildPanel.DEFAULT_RELEASE_TAG)))
					return true
				if code == NO_BLOOD:
					var status := "outdated" if (check["code"] == SourceHash.OUTDATED and not bool(check.get("unverified", false))) else "unverified"
					return _show_missing_blood(status, true, str(check["reason"]), wanted, probe)
			if code == NO_BLOOD:
				var status := "wrong_blood" if str(probe.get("blood", {}).get("status", "")) == "wrong_version" else "missing_library"
				return _show_missing_blood(status, false, build.output, wanted, probe)
			if bool(probe.get("compiler", {}).get("needs_xcode_clt", false)):
				print(build.output.strip_edges())
				_last_setup_context = {"status": "missing_compiler", "has_library": is_there}
				_panel.offer_tools(is_there)
				make_bottom_panel_item_visible.call_deferred(_panel)
				_present_setup_dialog(probe, _last_setup_context)
				return false
			return _show_missing_blood("missing_compiler", is_there, build.output, wanted, probe)
	_using_prebuilt = false
	_missing_blood_status = ""
	_unowned_library_path = ""
	if code == 0:
		if build.output.is_empty():
			return true
		print(build.output.strip_edges())
		_panel.clear()
		return true
	if code == RunningBuild.STOPPED:
		return _fail("The build was stopped, so the game did not start.", build.output, workspace)
	var is_unowned := is_there and (build.output.contains("is not the library that gdblood put there") or build.output.contains("is not a file of gdblood's"))
	if is_unowned:
		_unowned_library_path = library
	return _fail(_panel.headline_of(build.output, workspace), build.output, workspace, false, is_unowned)


func _needs_first_launch_prepare() -> bool:
	_ensure_hot_reload_state()
	var extensions := _builder.find_extensions()
	if extensions.is_empty():
		return false
	for extension: String in extensions:
		if not GDExtensionManager.is_extension_loaded(extension):
			return true
		var library := _builder.find_editor_library(extension)
		if library.is_empty() or not FileAccess.file_exists(library):
			return true
	return false


func _ensure_progress_banner() -> FirstLaunchBanner:
	if not _can_show_progress_banner():
		return null
	if not (get("_progress_banner") is FirstLaunchBanner) or not is_instance_valid(_progress_banner):
		_progress_banner = FirstLaunchBanner.new()
		_progress_banner.cancel_requested.connect(_cancel_first_launch)
		add_control_to_container(CONTAINER_TOOLBAR, _progress_banner)
	return _progress_banner


func _hide_progress_banner() -> void:
	if get("_progress_banner") is FirstLaunchBanner and is_instance_valid(_progress_banner):
		_progress_banner.visible = false


func _begin_async_first_launch() -> void:
	_ensure_hot_reload_state()
	if not _can_show_progress_banner():
		return
	var project := ProjectSettings.globalize_path("res://")
	var gdblood := _builder.find_gdblood(project)
	_is_building = true
	_probe_cancelled = false
	_probe_done = false
	_probe_result = {}
	_first_launch_started_msec = Time.get_ticks_msec()
	var banner := _ensure_progress_banner()
	if banner != null:
		banner.visible = true
		banner.update_progress("Step 1/2: Checking GDBlood & Blood toolchain…", 0, "Probing local GDBlood, Blood, and C compiler…")
	if _panel != null:
		_panel.show_progress("Step 1/2: Checking GDBlood & Blood toolchain…", 0, "Probing local GDBlood, Blood, and C compiler…", true)
		make_bottom_panel_item_visible.call_deferred(_panel)
	_probe_thread = Thread.new()
	var err := _probe_thread.start(func() -> void:
		var res := LibraryBuilder.probe_toolchain(gdblood)
		_probe_result = res
		_probe_done = true)
	if err != OK:
		_probe_thread = null
		_probe_done = true
		_finish_async_first_launch()
		return
	if not (get("_probe_timer") is Timer) or not is_instance_valid(_probe_timer):
		_probe_timer = Timer.new()
		_probe_timer.wait_time = 0.1
		_probe_timer.timeout.connect(_poll_first_launch_probe)
		add_child(_probe_timer)
	_probe_timer.start()


func _poll_first_launch_probe() -> void:
	_ensure_hot_reload_state()
	var elapsed := int((Time.get_ticks_msec() - _first_launch_started_msec) / 1000)
	if not _probe_done:
		if get("_progress_banner") is FirstLaunchBanner and is_instance_valid(_progress_banner) and _progress_banner.visible:
			_progress_banner.update_progress("Step 1/2: Checking GDBlood & Blood toolchain…", elapsed, "Probing local GDBlood, Blood, and C compiler…")
		if _panel != null:
			_panel.show_progress("Step 1/2: Checking GDBlood & Blood toolchain…", elapsed, "Probing local GDBlood, Blood, and C compiler…", true)
		return
	if get("_probe_timer") is Timer and is_instance_valid(_probe_timer):
		_probe_timer.stop()
	if get("_probe_thread") is Thread and _probe_thread.is_started():
		_probe_thread.wait_to_finish()
	_probe_thread = null
	_finish_async_first_launch()


func _finish_async_first_launch() -> void:
	_ensure_hot_reload_state()
	if _probe_cancelled:
		_hide_progress_banner()
		_is_building = false
		if _panel != null:
			_panel.clear()
			_panel.add_text("First-launch Blood setup was cancelled. Press Play to build when ready.")
		_show_older_copies()
		return
	if not _probe_result.is_empty():
		var fresh_env := _builder.discovered_env(_probe_result)
		if not fresh_env.is_empty():
			_builder.discovered_env_cache = fresh_env
	var elapsed := int((Time.get_ticks_msec() - _first_launch_started_msec) / 1000)
	if get("_progress_banner") is FirstLaunchBanner and is_instance_valid(_progress_banner):
		_progress_banner.visible = true
		_progress_banner.update_progress("Step 2/2: Compiling Blood extension…", elapsed, "Preparing first build…")
	_prepare_editor()
	_hide_progress_banner()
	_is_building = false
	_show_older_copies()


func _on_build_progress(step_name: String, elapsed_sec: int, log_tail: String) -> void:
	if not _can_show_progress_banner():
		return
	_ensure_hot_reload_state()
	if get("_progress_banner") is FirstLaunchBanner and is_instance_valid(_progress_banner) and _progress_banner.visible:
		_progress_banner.update_progress(step_name, elapsed_sec, log_tail)
	if _panel != null:
		_panel.show_progress(step_name, elapsed_sec, log_tail, true)


func _cancel_first_launch() -> void:
	_ensure_hot_reload_state()
	_probe_cancelled = true
	if get("_active_build") is RunningBuild:
		_active_build.stop()


func _cleanup_async_first_launch() -> void:
	if get("_probe_cancelled") is bool:
		_probe_cancelled = true
	if get("_active_build") is RunningBuild:
		_active_build.stop()
		_active_build = null
	if get("_probe_timer") is Timer and is_instance_valid(_probe_timer):
		_probe_timer.stop()
		_probe_timer.queue_free()
		_probe_timer = null
	if get("_probe_thread") is Thread and _probe_thread.is_started():
		_probe_thread.wait_to_finish()
	_probe_thread = null
	if get("_progress_banner") is FirstLaunchBanner and is_instance_valid(_progress_banner):
		remove_control_from_container(CONTAINER_TOOLBAR, _progress_banner)
		_progress_banner.queue_free()
		_progress_banner = null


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
	_check_again_and_build()


func _fail(headline: String, said: String, folder: String, has_old_build := false, can_replace_library := false) -> bool:
	_using_prebuilt = false
	_missing_blood_status = ""
	_panel.show_failure(headline, said, folder, has_old_build, can_replace_library)
	# While Godot opens the project it still arranges its panels.
	make_bottom_panel_item_visible.call_deferred(_panel)
	print("gdblood: %s\n%s" % [headline, said.strip_edges()])
	return false


## Moves an unrecognized library declared in `.gdextension` aside (safe even when Windows holds a
## loaded DLL open via `rename_absolute`), removes its stale `.made-from`, and triggers a fresh build.
static func move_library_aside(library: String) -> String:
	if library.is_empty() or not library.is_absolute_path():
		return "No library path to replace."
	var folder := library.get_base_dir()
	var file_name := library.get_file()
	var notes_name := file_name + ".made-from"
	var dir := DirAccess.open(folder)
	if dir == null:
		return "Cannot open %s to replace %s." % [folder, file_name]
	if dir.is_link(file_name) or dir.is_link(notes_name):
		return "%s or %s is a symbolic link, so gdblood will not remove or replace it." % [file_name, notes_name]
	var notes_path := library + ".made-from"
	if FileAccess.file_exists(notes_path):
		var rm_notes := DirAccess.remove_absolute(notes_path)
		if rm_notes != OK:
			return "Could not remove %s (error %d)." % [notes_path, rm_notes]
	if not FileAccess.file_exists(library):
		return ""
	# Clean up any stale `.old-N` backups left from earlier Windows locked-DLL replacements.
	for i: int in range(1, 21):
		var stale := "%s.old-%d" % [library, i]
		if FileAccess.file_exists(stale) and not dir.is_link(stale.get_file()):
			DirAccess.remove_absolute(stale)
	if DirAccess.remove_absolute(library) == OK:
		return ""
	# Windows refuses to delete a loaded DLL, but NTFS allows renaming it aside while mapped.
	var aside := ""
	for i: int in range(1, 100):
		var candidate := "%s.old-%d" % [library, i]
		if not FileAccess.file_exists(candidate):
			aside = candidate
			break
	if aside.is_empty():
		return "Could not find a free backup name beside %s." % library
	var mv_err := DirAccess.rename_absolute(library, aside)
	if mv_err != OK:
		return "Could not remove or move %s aside (error %d). Close any running game using it and try again." % [library, mv_err]
	return ""


func _replace_and_rebuild() -> void:
	_ensure_hot_reload_state()
	if _is_building:
		return
	var target := _unowned_library_path
	var declared := PackedStringArray()
	for extension: String in _builder.find_extensions():
		var lib := _builder.find_editor_library(extension)
		if not lib.is_empty():
			declared.append(lib)
	if target.is_empty() or not (target in declared):
		_fail("No unrecognized project library to replace.", "", _builder.find_workspace())
		return
	var err := move_library_aside(target)
	if not err.is_empty():
		_fail(err, "", _builder.find_workspace())
		return
	_unowned_library_path = ""
	_skipped_source = ""
	_is_building = true
	var built_ok := _prepare_editor()
	_is_building = false
	if built_ok and not _began_behind and _copies.is_empty():
		_panel.say_built()
		print("gdblood: Your code is built. Press Play.")
	if built_ok and _setup_from_play:
		_setup_from_play = false
		if DisplayServer.get_name() != "headless":
			EditorInterface.play_main_scene.call_deferred()


func _show_missing_blood(status: String, has_library: bool, detail: String, wanted_blood: String, probe := {}) -> bool:
	_using_prebuilt = false
	_missing_blood_status = status
	_last_setup_context = {"status": status, "has_library": has_library}
	_panel.show_missing_blood(status, has_library, detail, wanted_blood, probe)
	make_bottom_panel_item_visible.call_deferred(_panel)
	_present_setup_dialog(probe, _last_setup_context)
	var summary := "Your Blood code has changed, and GDBlood / Blood is not installed on this machine." if status == "outdated" else "GDBlood / Blood is not installed on this machine."
	if status == "wrong_blood":
		summary = "Blood %s is required, but Blood %s is installed on this machine." % [wanted_blood, str(probe.get("blood", {}).get("version", ""))]
	elif status == "missing_compiler":
		summary = "No C compiler is installed on this machine."
	print("gdblood: %s\n%s" % [summary, detail.strip_edges()])
	return false


func _ensure_setup_dialog() -> SetupDialog:
	if _setup_dialog == null:
		_setup_dialog = SetupDialog.new()
		_setup_dialog.check_and_build_requested.connect(_check_again_and_build)
		_setup_dialog.old_build_requested.connect(_use_old_build)
		_setup_dialog.xcode_tools_requested.connect(_install_tools)
		EditorInterface.get_base_control().add_child(_setup_dialog)
	return _setup_dialog


func _present_setup_dialog(probe: Dictionary, context: Dictionary) -> void:
	if DisplayServer.get_name() == "headless":
		return
	var dialog := _ensure_setup_dialog()
	dialog.update_status(probe, context)
	if not dialog.visible:
		dialog.popup_centered.call_deferred()


func _open_setup_dialog() -> void:
	_ensure_hot_reload_state()
	var project := ProjectSettings.globalize_path("res://")
	var gdblood := _builder.find_gdblood(project)
	var probe := _builder.probe_toolchain(gdblood)
	var context := _last_setup_context.duplicate()
	if not context.has("has_library"):
		var has_lib := false
		for extension: String in _builder.find_extensions():
			var lib := _builder.find_editor_library(extension)
			if not lib.is_empty() and FileAccess.file_exists(lib):
				has_lib = true
				break
		context["has_library"] = has_lib
	_present_setup_dialog(probe, context)


## Re-probes standard install paths live on disk (without restarting Godot), updates UI, builds locally,
## reloads the GDExtension, and launches Play if setup was triggered by pressing Play.
func _check_again_and_build() -> void:
	_ensure_hot_reload_state()
	if _is_building:
		return
	var project := ProjectSettings.globalize_path("res://")
	var gdblood := _builder.find_gdblood(project)
	var probe := _builder.probe_toolchain(gdblood)
	var context := _last_setup_context.duplicate()
	if not context.has("has_library"):
		var has_lib := false
		for extension: String in _builder.find_extensions():
			var lib := _builder.find_editor_library(extension)
			if not lib.is_empty() and FileAccess.file_exists(lib):
				has_lib = true
				break
		context["has_library"] = has_lib
	if _setup_dialog != null:
		_setup_dialog.update_status(probe, context)
	if not bool(probe.get("ready", false)):
		var missing_parts := PackedStringArray()
		if str(probe["gdblood"]["status"]) != "ok":
			missing_parts.append("gdblood CLI")
		if str(probe["blood"]["status"]) == "wrong_version":
			missing_parts.append("Blood %s (found %s)" % [str(probe["wanted_blood"]), str(probe["blood"]["version"])])
		elif str(probe["blood"]["status"]) != "ok":
			missing_parts.append("Blood %s" % str(probe["wanted_blood"]))
		if str(probe["compiler"]["status"]) != "ok":
			missing_parts.append("C compiler")
		var msg := "Still missing: %s. Finish installing, then click Check Again & Build." % ", ".join(missing_parts)
		if _setup_dialog != null:
			_setup_dialog.set_feedback(msg, true)
		_panel.show_missing_blood(str(context.get("status", "missing_library")), bool(context.get("has_library", false)), msg, str(probe["wanted_blood"]), probe)
		make_bottom_panel_item_visible.call_deferred(_panel)
		print("gdblood: %s" % msg)
		return

	_builder.discovered_env_cache = _builder.discovered_env(probe)
	_skipped_source = ""
	if _setup_dialog != null:
		_setup_dialog.set_busy(true, "Toolchain ready! Building project locally…")
	_is_building = true
	var built_ok := _prepare_editor()
	_is_building = false
	if _setup_dialog != null:
		_setup_dialog.set_busy(false)
	if not built_ok:
		if _setup_dialog != null:
			_setup_dialog.set_feedback("Build failed — see the Blood panel below for details.", true)
		return
	if _setup_dialog != null and _setup_dialog.visible:
		_setup_dialog.hide()
	if not _began_behind and _copies.is_empty():
		_panel.say_built()
		print("gdblood: Your code is built. Press Play.")
	if _setup_from_play:
		_setup_from_play = false
		if DisplayServer.get_name() != "headless":
			EditorInterface.play_main_scene.call_deferred()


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


## Runs before Godot's built-in `GDScript` export plugin (alphabetically by `_get_name()`) so
## editor-only `res://addons/gdblood/*.gd` scripts (and `runtime/*` on pure release exports)
## are skipped before Godot compiles them into `.gdc` + `.gd.remap`.
class EditorFilesFilter:
	extends EditorExportPlugin

	var _include_runtime := false

	func ensure_hot_reload_state() -> void:
		if not (get("_include_runtime") is bool):
			_include_runtime = false

	func _get_name() -> String:
		return "00_gdblood_filter"

	func _export_begin(features: PackedStringArray, is_debug: bool, _path: String, _flags: int) -> void:
		ensure_hot_reload_state()
		_include_runtime = LibraryBuilder.should_include_runtime_export(features, is_debug)

	func _export_file(path: String, _type: String, _features: PackedStringArray) -> void:
		ensure_hot_reload_state()
		if LibraryBuilder.should_skip_export_file(path, _include_runtime):
			skip()

	func _export_end() -> void:
		_include_runtime = false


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
	## Freshly discovered environment variables (`GDBLOOD_TOOLS`, `BLOOD`, `GDBLOOD_LLVM_MINGW`) injected into child builds without restarting Godot.
	var discovered_env_cache := {}

	var _began := 0
	var _export_path := ""
	# The library of this export for each `.gdextension` file, in a folder that nothing else writes to.
	var _libraries := {}
	var _folder := ""
	var _has_old_editor := false
	var _include_runtime := false

	func ensure_hot_reload_state() -> void:
		if not (get("discovered_env_cache") is Dictionary):
			discovered_env_cache = {}
		if not (get("_libraries") is Dictionary):
			_libraries = {}
		if not (get("_include_runtime") is bool):
			_include_runtime = false

	func get_discovered_env() -> Dictionary:
		ensure_hot_reload_state()
		return discovered_env_cache

	func _get_name() -> String:
		return "gdblood"

	func _export_begin(features: PackedStringArray, is_debug: bool, path: String, _flags: int) -> void:
		ensure_hot_reload_state()
		_include_runtime = LibraryBuilder.should_include_runtime_export(features, is_debug)
		_export_path = path
		_libraries.clear()
		_began = int(Time.get_unix_time_from_system())
		_has_old_editor = false
		_folder = ""
		if _include_runtime:
			var preset := get_export_preset()
			if preset != null and LibraryBuilder.exclude_filter_blocks_runtime(preset.get_exclude_filter()):
				push_warning("gdblood: export preset '%s' has exclude_filter='%s', which matches addons/gdblood/runtime/playtest_pins.gd. Godot applies exclude_filter before export plugins, silently stripping native F9 playtest pins from this build. Remove addons/gdblood/* from exclude_filter (gdblood already strips editor-only plugin scripts automatically)." % [preset.get_preset_name(), preset.get_exclude_filter()])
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

	static func should_include_runtime_export(features: PackedStringArray, is_debug: bool) -> bool:
		return is_debug or features.has("debug") or features.has("playtest")

	## Returns true if a Godot export preset's comma-separated `exclude_filter` matches
	## `addons/gdblood/runtime/playtest_pins.gd` (which Godot evaluates before export plugins,
	## silently stripping native playtest pins from debug/`playtest` exports).
	static func exclude_filter_blocks_runtime(exclude_filter: String) -> bool:
		const REL_TARGET := "addons/gdblood/runtime/playtest_pins.gd"
		const RES_TARGET := "res://addons/gdblood/runtime/playtest_pins.gd"
		for raw_pat: String in exclude_filter.split(","):
			var pat := raw_pat.strip_edges().replace("\\", "/")
			if pat.is_empty():
				continue
			if REL_TARGET.matchn(pat) or RES_TARGET.matchn(pat):
				return true
		return false

	## Returns true for files that should never be packaged into exported builds:
	## generated/internal Blood artifacts and editor-only plugin scripts/metadata under `res://addons/gdblood/`.
	## Runtime overlays under `res://addons/gdblood/runtime/` are skipped by default (pure release exports)
	## and included only when `include_runtime` is true (debug or `playtest` feature exports).
	## Never skips runtime libraries or `.gdextension` manifests (e.g. `res://addons/gdblood/bin/*`,
	## `res://addons/gdblood/blood_host.gdextension`).
	static func should_skip_export_file(path: String, include_runtime := false) -> bool:
		var norm := path.replace("\\", "/")
		if norm.contains("/gdblood_generated/") or norm.contains("/.gdblood/") or norm.ends_with("/package.blood") or norm == "res://package.blood":
			return true
		const PLUGIN_PREFIX := "res://addons/gdblood/"
		if norm.begins_with(PLUGIN_PREFIX):
			var rel := norm.substr(PLUGIN_PREFIX.length())
			if rel.begins_with("bin/") or rel.ends_with(".gdextension") or rel.ends_with(".gdextension.uid"):
				return false
			if rel.begins_with("runtime/"):
				return not include_runtime
			var file_name := rel.get_file()
			if file_name == "plugin.cfg" or file_name == ".made-by-gdblood" or file_name.to_upper().begins_with("README"):
				return true
			if file_name.ends_with(".gd") or file_name.ends_with(".gd.uid"):
				return true
		return false

	# Godot's own plugin has just named the library in the project for this file. Any command may replace that one before
	# Godot copies it, even with a debug build. Godot copies in the order of the names, so this one replaces it.
	# For `.blood` files inside the project, strip implementation source code and skip generated/manifest/editor-plugin files.
	func _export_file(path: String, _type: String, _features: PackedStringArray) -> void:
		ensure_hot_reload_state()
		if path in _libraries:
			add_shared_object(_libraries[path], [], "")
			return
		if LibraryBuilder.should_skip_export_file(path, _include_runtime):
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
		_include_runtime = false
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

	# Mach-O magic numbers and load-command constants for signature-tolerant export verification.
	const MACHO_MAGIC_64 := 0xFEEDFACF
	const MACHO_MAGIC_32 := 0xFEEDFACE
	const MACHO_FAT_MAGIC := 0xCAFEBABE
	const MACHO_FAT_MAGIC_64 := 0xCAFEBABF
	const LC_SEGMENT := 0x01
	const LC_SEGMENT_64 := 0x19
	const LC_CODE_SIGNATURE := 0x1D

	# Returns the file of this export that has something else in place of `library`: the exported library, or the zip.
	func _find_wrong_library(library: String) -> String:
		return find_wrong_library_at(library, _export_path, _began)

	## Checks whether the exported file or zip at `export_path` (written at or after `began`)
	## contains a library differing from `library` (allowing macOS `codesign` Mach-O changes).
	static func find_wrong_library_at(library: String, export_path: String, began: int) -> String:
		var is_zip := export_path.ends_with("zip")
		var exported := export_path if is_zip else export_path.get_base_dir().path_join(library.get_file())
		# One from an earlier export is no part of this one.
		if not FileAccess.file_exists(exported) or FileAccess.get_modified_time(exported) < began:
			return ""
		if not is_zip:
			if FileAccess.get_sha256(exported) == FileAccess.get_sha256(library):
				return ""
			return "" if libraries_match(FileAccess.get_file_as_bytes(library), FileAccess.get_file_as_bytes(exported)) else exported
		var zip := ZIPReader.new()
		if zip.open(exported) != OK:
			return exported
		var expected := FileAccess.get_file_as_bytes(library)
		for file in zip.get_files():
			if file.get_file() == library.get_file() and not libraries_match(expected, zip.read_file(file)):
				return exported
		return ""

	## Returns true when `actual` matches `expected`, tolerating macOS `codesign` mutations to Mach-O
	## `LC_CODE_SIGNATURE` and `__LINKEDIT` size fields while rejecting any change to code, data,
	## symbols, or non-signature load commands.
	static func libraries_match(expected: PackedByteArray, actual: PackedByteArray) -> bool:
		if expected == actual:
			return true
		var expected_hash := _macho_unsigned_hash(expected)
		if expected_hash.is_empty():
			return false
		var actual_hash := _macho_unsigned_hash(actual)
		return not actual_hash.is_empty() and expected_hash == actual_hash

	static func _read_u32_be(bytes: PackedByteArray, offset: int) -> int:
		return (bytes[offset] << 24) | (bytes[offset + 1] << 16) | (bytes[offset + 2] << 8) | bytes[offset + 3]

	static func _read_u64_be(bytes: PackedByteArray, offset: int) -> int:
		return (_read_u32_be(bytes, offset) << 32) | _read_u32_be(bytes, offset + 4)

	static func _read_cstr16(bytes: PackedByteArray, offset: int) -> String:
		var end := offset
		var limit := offset + 16
		while end < limit and bytes[end] != 0:
			end += 1
		return bytes.slice(offset, end).get_string_from_ascii()

	static func _u64_bytes(value: int) -> PackedByteArray:
		var b := PackedByteArray()
		b.resize(8)
		b.encode_u64(0, value)
		return b

	static func _macho_unsigned_hash(bytes: PackedByteArray) -> PackedByteArray:
		if bytes.size() >= 8:
			var be_magic := _read_u32_be(bytes, 0)
			if be_magic == MACHO_FAT_MAGIC or be_magic == MACHO_FAT_MAGIC_64:
				var is_fat64 := be_magic == MACHO_FAT_MAGIC_64
				var nfat := _read_u32_be(bytes, 4)
				if nfat < 1 or nfat > 16:
					return PackedByteArray()
				var entry_size := 32 if is_fat64 else 20
				var header_end := 8 + nfat * entry_size
				if header_end > bytes.size():
					return PackedByteArray()
				var ctx := HashingContext.new()
				ctx.start(HashingContext.HASH_SHA256)
				ctx.update("macho_fat\n".to_utf8_buffer())
				ctx.update(_u64_bytes(nfat))
				for i in nfat:
					var off := 8 + i * entry_size
					var cputype := _read_u32_be(bytes, off)
					var cpusubtype := _read_u32_be(bytes, off + 4)
					var slice_off := _read_u64_be(bytes, off + 8) if is_fat64 else _read_u32_be(bytes, off + 8)
					var slice_size := _read_u64_be(bytes, off + 16) if is_fat64 else _read_u32_be(bytes, off + 12)
					var align := _read_u32_be(bytes, off + 24) if is_fat64 else _read_u32_be(bytes, off + 16)
					if slice_off < header_end or slice_size <= 0 or slice_off + slice_size > bytes.size():
						return PackedByteArray()
					var slice_hash := _macho_single_unsigned_hash(bytes.slice(slice_off, slice_off + slice_size))
					if slice_hash.is_empty():
						return PackedByteArray()
					ctx.update(_u64_bytes(cputype))
					ctx.update(_u64_bytes(cpusubtype))
					ctx.update(_u64_bytes(align))
					ctx.update(slice_hash)
				return ctx.finish()
		return _macho_single_unsigned_hash(bytes)

	static func _macho_single_unsigned_hash(bytes: PackedByteArray) -> PackedByteArray:
		if bytes.size() < 28:
			return PackedByteArray()
		var magic := bytes.decode_u32(0)
		var is_64 := false
		var hdr_size := 28
		var seg_cmd := LC_SEGMENT
		var seg_min_size := 56
		if magic == MACHO_MAGIC_64:
			is_64 = true
			hdr_size = 32
			seg_cmd = LC_SEGMENT_64
			seg_min_size = 72
		elif magic != MACHO_MAGIC_32:
			return PackedByteArray()
		if bytes.size() < hdr_size:
			return PackedByteArray()
		var ncmds := bytes.decode_u32(16)
		var sizeofcmds := bytes.decode_u32(20)
		var cmds_end := hdr_size + sizeofcmds
		if ncmds > 4096 or cmds_end > bytes.size():
			return PackedByteArray()
		var ctx := HashingContext.new()
		ctx.start(HashingContext.HASH_SHA256)
		ctx.update(("macho64\n" if is_64 else "macho32\n").to_utf8_buffer())
		var hdr := bytes.slice(0, hdr_size)
		hdr.encode_u32(16, 0)
		hdr.encode_u32(20, 0)
		ctx.update(hdr)
		var pos := hdr_size
		var kept_cmds := 0
		var linkedit_fileoff := -1
		var linkedit_filesize := -1
		var sig_dataoff := -1
		var sig_datasize := -1
		for _i in ncmds:
			if pos + 8 > cmds_end:
				return PackedByteArray()
			var cmd := bytes.decode_u32(pos)
			var cmdsize := bytes.decode_u32(pos + 4)
			if cmdsize < 8 or pos + cmdsize > cmds_end:
				return PackedByteArray()
			if cmd == LC_CODE_SIGNATURE:
				if cmdsize != 16 or sig_dataoff >= 0:
					return PackedByteArray()
				sig_dataoff = bytes.decode_u32(pos + 8)
				sig_datasize = bytes.decode_u32(pos + 12)
			elif cmd == seg_cmd and cmdsize >= seg_min_size and _read_cstr16(bytes, pos + 8) == "__LINKEDIT":
				var cmd_bytes := bytes.slice(pos, pos + cmdsize)
				if is_64:
					linkedit_fileoff = bytes.decode_u64(pos + 40)
					linkedit_filesize = bytes.decode_u64(pos + 48)
					cmd_bytes.encode_u64(32, 0)
					cmd_bytes.encode_u64(48, 0)
				else:
					linkedit_fileoff = bytes.decode_u32(pos + 32)
					linkedit_filesize = bytes.decode_u32(pos + 36)
					cmd_bytes.encode_u32(28, 0)
					cmd_bytes.encode_u32(36, 0)
				ctx.update(cmd_bytes)
				kept_cmds += 1
			else:
				ctx.update(bytes.slice(pos, pos + cmdsize))
				kept_cmds += 1
			pos += cmdsize
		if pos != cmds_end:
			return PackedByteArray()
		ctx.update(_u64_bytes(kept_cmds))
		var sig_end := bytes.size()
		if sig_dataoff >= 0:
			var sig_tail := sig_dataoff + sig_datasize
			if sig_dataoff < cmds_end or sig_tail > bytes.size():
				return PackedByteArray()
			if linkedit_fileoff >= 0 and (sig_dataoff < linkedit_fileoff or sig_tail > linkedit_fileoff + linkedit_filesize):
				return PackedByteArray()
			if bytes.size() - sig_tail > 15:
				return PackedByteArray()
			for idx in range(sig_tail, bytes.size()):
				if bytes[idx] != 0:
					return PackedByteArray()
			sig_end = sig_dataoff
		var body_start := cmds_end
		while body_start < sig_end and bytes[body_start] == 0:
			body_start += 1
		var body_end := sig_end
		if linkedit_fileoff >= 0:
			var trim_floor := maxi(body_start, linkedit_fileoff)
			while body_end > trim_floor and bytes[body_end - 1] == 0:
				body_end -= 1
		ctx.update(_u64_bytes(body_start))
		ctx.update(_u64_bytes(body_end))
		if body_end > body_start:
			ctx.update(bytes.slice(body_start, body_end))
		return ctx.finish()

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
		var export_args := PackedStringArray(["build", extension.get_file().get_basename(), "--" + kind, "--to", own, "--in", project])
		var running := RunningBuild.new()
		answer = running.run("Building the Blood library for this export…", command + export_args, get_discovered_env())
		if answer == NO_BLOOD or answer == NO_COMPILER:
			var probe := probe_toolchain(gdblood)
			var fresh_env := discovered_env(probe)
			if bool(probe.get("ready", false)):
				var probed_cmd: PackedStringArray = probe["gdblood"]["command"]
				if not probed_cmd.is_empty() and fresh_env != get_discovered_env():
					discovered_env_cache = fresh_env
					running = RunningBuild.new()
					answer = running.run("Building the Blood library for this export…", probed_cmd + export_args, fresh_env)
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
		for line in FileAccess.get_file_as_string(list).replace("\r\n", "\n").replace("\r", "").split("\n"):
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

	## Standard tools search folders for `os_name`, checked live on disk without relying on stale PATH.
	## When `GDBLOOD_TOOLS` is explicitly set, only that folder is searched (honoring user/CI isolation).
	static func _tools_search_dirs(os_name: String) -> Array[String]:
		var explicit := OS.get_environment("GDBLOOD_TOOLS").strip_edges().replace("\\", "/")
		if not explicit.is_empty():
			return [explicit]
		var dirs: Array[String] = []
		if os_name == "windows":
			var local_app := OS.get_environment("LOCALAPPDATA").strip_edges().replace("\\", "/")
			if not local_app.is_empty():
				dirs.append(local_app.path_join("gdblood/tools"))
			return dirs
		var home := OS.get_environment("HOME").strip_edges().replace("\\", "/")
		var xdg_data := OS.get_environment("XDG_DATA_HOME").strip_edges().replace("\\", "/")
		if xdg_data.is_empty() and not home.is_empty():
			xdg_data = home.path_join(".local/share")
		if not xdg_data.is_empty():
			dirs.append(xdg_data.path_join("gdblood/tools"))
		if os_name == "macos":
			if not home.is_empty():
				dirs.append(home.path_join("Library/Caches/gdblood/tools"))
		else:
			var xdg_cache := OS.get_environment("XDG_CACHE_HOME").strip_edges().replace("\\", "/")
			if xdg_cache.is_empty() and not home.is_empty():
				xdg_cache = home.path_join(".cache")
			if not xdg_cache.is_empty():
				dirs.append(xdg_cache.path_join("gdblood/tools"))
		return dirs

	static func _find_on_path(binary_name: String, os_name: String) -> String:
		var sep := ";" if os_name == "windows" else ":"
		var raw_path := OS.get_environment("PATH")
		for entry in raw_path.split(sep, false):
			var dir := entry.strip_edges().trim_prefix("\"").trim_suffix("\"").replace("\\", "/")
			if dir.is_empty():
				continue
			var candidate := dir.path_join(binary_name)
			if FileAccess.file_exists(candidate):
				return candidate
		return ""

	## Extracts `"X.Y.Z"` from `blood --version` output (e.g. `"blood 0.0.29 (#abc...)"`).
	static func parse_blood_version(text: String) -> String:
		var first := text.replace("\r\n", "\n").strip_edges().get_slice("\n", 0).strip_edges()
		var m := RegEx.create_from_string("^blood\\s+(\\d+(?:\\.\\d+)*)").search(first)
		return m.get_string(1) if m != null else ""

	## Compares dot-separated version strings (`-1` if `a < b`, `0` if `a == b`, `1` if `a > b`).
	static func compare_versions(a: String, b: String) -> int:
		var pa := a.split(".")
		var pb := b.split(".")
		var n := maxi(pa.size(), pb.size())
		for i in n:
			var va := pa[i].to_int() if i < pa.size() and pa[i].is_valid_int() else 0
			var vb := pb[i].to_int() if i < pb.size() and pb[i].is_valid_int() else 0
			if va != vb:
				return -1 if va < vb else 1
		return 0

	## Probes `gdblood` CLI, `blood` compiler + version, and platform C compiler / SDK live on disk
	## without relying on Godot's inherited PATH. Pure GDScript, zero Bash, no Godot restart needed.
	static func probe_toolchain(gdblood: String, platform_override := "") -> Dictionary:
		var os_name := platform_override.to_lower() if not platform_override.is_empty() else BuildPanel.current_os()
		var wanted := SourceHash.read_wanted_blood(gdblood)
		var gdblood_tag := SourceHash.release_tag(gdblood)
		var g_info := _probe_gdblood(gdblood, os_name)
		var b_info := _probe_blood(os_name, wanted)
		var c_info := _probe_compiler(os_name)
		var tools_dir := str(g_info.get("tools_dir", ""))
		if tools_dir.is_empty():
			tools_dir = str(b_info.get("tools_dir", ""))
		if tools_dir.is_empty():
			tools_dir = str(c_info.get("tools_dir", ""))
		var ready := str(g_info["status"]) == "ok" and str(b_info["status"]) == "ok" and str(c_info["status"]) == "ok"
		return {
			"os": os_name,
			"wanted_blood": wanted,
			"gdblood_tag": gdblood_tag,
			"gdblood_source": gdblood,
			"ready": ready,
			"tools_dir": tools_dir,
			"gdblood": g_info,
			"blood": b_info,
			"compiler": c_info,
		}

	## Returns newly discovered environment variables (`GDBLOOD_TOOLS`, `BLOOD`, `GDBLOOD_LLVM_MINGW`)
	## that are unset in Godot's process environment, so spawned builds succeed immediately without restarting Godot.
	static func discovered_env(probe: Dictionary) -> Dictionary:
		var env := {}
		var tools_dir := str(probe.get("tools_dir", ""))
		if OS.get_environment("GDBLOOD_TOOLS").strip_edges().is_empty() and not tools_dir.is_empty():
			env["GDBLOOD_TOOLS"] = tools_dir
		var blood_info: Dictionary = probe.get("blood", {})
		if OS.get_environment("BLOOD").strip_edges().is_empty() and str(blood_info.get("status", "")) == "ok":
			var bpath := str(blood_info.get("path", ""))
			if not bpath.is_empty():
				env["BLOOD"] = bpath
		var comp_info: Dictionary = probe.get("compiler", {})
		if str(probe.get("os", "")) == "windows" and OS.get_environment("GDBLOOD_LLVM_MINGW").strip_edges().is_empty():
			var mingw_dir := str(comp_info.get("mingw_dir", ""))
			if not mingw_dir.is_empty():
				env["GDBLOOD_LLVM_MINGW"] = mingw_dir
		return env

	static func _probe_gdblood(gdblood: String, os_name: String) -> Dictionary:
		var bin_name := "gdblood.exe" if os_name == "windows" else "gdblood"
		var explicit_tools := not OS.get_environment("GDBLOOD_TOOLS").strip_edges().is_empty()
		if os_name == "linux" and not gdblood.is_empty():
			var launcher := gdblood.path_join("gdblood")
			if FileAccess.file_exists(launcher):
				return {
					"status": "ok",
					"path": launcher,
					"tools_dir": "",
					"command": PackedStringArray([launcher]),
					"detail": launcher,
				}
		for dir in _tools_search_dirs(os_name):
			var candidate := dir.path_join(bin_name)
			if FileAccess.file_exists(candidate):
				var cmd := PackedStringArray([candidate, "--gdblood", gdblood, "--while", str(OS.get_process_id())]) if not gdblood.is_empty() else PackedStringArray([candidate])
				return {
					"status": "ok",
					"path": candidate,
					"tools_dir": dir,
					"command": cmd,
					"detail": candidate,
				}
		if not explicit_tools:
			if os_name != "windows":
				var home := OS.get_environment("HOME").strip_edges().replace("\\", "/")
				if not home.is_empty():
					var local_bin := home.path_join(".local/bin/gdblood")
					if FileAccess.file_exists(local_bin):
						var cmd := PackedStringArray([local_bin, "--gdblood", gdblood, "--while", str(OS.get_process_id())]) if not gdblood.is_empty() else PackedStringArray([local_bin])
						return {
							"status": "ok",
							"path": local_bin,
							"tools_dir": "",
							"command": cmd,
							"detail": local_bin,
						}
			var on_path := _find_on_path(bin_name, os_name)
			if not on_path.is_empty():
				var cmd := PackedStringArray([on_path, "--gdblood", gdblood, "--while", str(OS.get_process_id())]) if not gdblood.is_empty() else PackedStringArray([on_path])
				return {
					"status": "ok",
					"path": on_path,
					"tools_dir": "",
					"command": cmd,
					"detail": on_path,
				}
		return {
			"status": "missing",
			"path": "",
			"tools_dir": "",
			"command": PackedStringArray(),
			"detail": "Not found in standard install folders or PATH",
		}

	static func _probe_blood(os_name: String, wanted: String) -> Dictionary:
		var exe := "blood.exe" if os_name == "windows" else "blood"
		var explicit_blood := OS.get_environment("BLOOD").strip_edges().replace("\\", "/")
		var explicit_tools := not OS.get_environment("GDBLOOD_TOOLS").strip_edges().is_empty()
		var candidates: Array[Dictionary] = []
		if not explicit_blood.is_empty():
			candidates.append({"path": explicit_blood, "tools_dir": ""})
		else:
			for dir in _tools_search_dirs(os_name):
				candidates.append({"path": dir.path_join("blood/bin").path_join(exe), "tools_dir": dir})
				candidates.append({"path": dir.path_join("blood").path_join(exe), "tools_dir": dir})
				candidates.append({"path": dir.path_join(exe), "tools_dir": dir})
			if not explicit_tools:
				var home := OS.get_environment("USERPROFILE" if os_name == "windows" else "HOME").strip_edges().replace("\\", "/")
				if not home.is_empty():
					if os_name != "windows":
						candidates.append({"path": home.path_join(".local/bin/blood"), "tools_dir": ""})
					candidates.append({"path": home.path_join(".blood/toolchains/v%s/%s" % [wanted, exe]), "tools_dir": ""})
					candidates.append({"path": home.path_join(".blood/bin").path_join(exe), "tools_dir": ""})
					candidates.append({"path": home.path_join(".local/blood").path_join(exe), "tools_dir": ""})
				if os_name == "windows":
					var local_app := OS.get_environment("LOCALAPPDATA").strip_edges().replace("\\", "/")
					if not local_app.is_empty():
						candidates.append({"path": local_app.path_join("Programs/Blood/bin/blood.exe"), "tools_dir": ""})
				var on_path := _find_on_path(exe, os_name)
				if not on_path.is_empty():
					candidates.append({"path": on_path, "tools_dir": ""})
		var seen := {}
		var newer_match := {}
		var older_match := {}
		var host_matches := os_name == BuildPanel.current_os()
		for entry in candidates:
			var path: String = entry["path"]
			if path.is_empty() or seen.has(path):
				continue
			seen[path] = true
			if not FileAccess.file_exists(path):
				continue
			var out := []
			var code := OS.execute(path, ["--version"], out, true) if host_matches else -1
			var ver := parse_blood_version("".join(out)) if code == 0 else ""
			if not host_matches:
				# Cross-OS unit test simulation on another host OS: executable exists on disk at expected path.
				var marker := path.get_base_dir().get_base_dir().path_join(".gdblood-installed")
				if FileAccess.file_exists(marker):
					ver = FileAccess.get_file_as_string(marker).strip_edges().trim_prefix("blood-")
				else:
					ver = wanted
			if ver.is_empty():
				if older_match.is_empty():
					older_match = {"path": path, "version": "unknown", "tools_dir": entry["tools_dir"]}
				continue
			var cmp := compare_versions(ver, wanted)
			if cmp == 0:
				return {
					"status": "ok",
					"path": path,
					"version": ver,
					"wanted": wanted,
					"version_mismatch": false,
					"tools_dir": entry["tools_dir"],
					"detail": "Blood %s (%s) — matches this project's gdblood/" % [ver, path],
				}
			if cmp > 0 and newer_match.is_empty():
				newer_match = {"path": path, "version": ver, "tools_dir": entry["tools_dir"]}
			elif cmp < 0 and older_match.is_empty():
				older_match = {"path": path, "version": ver, "tools_dir": entry["tools_dir"]}
		if not newer_match.is_empty():
			return {
				"status": "ok",
				"path": newer_match["path"],
				"version": newer_match["version"],
				"wanted": wanted,
				"version_mismatch": true,
				"tools_dir": newer_match["tools_dir"],
				"detail": "Found Blood %s (%s), while this project's gdblood/ requires Blood %s" % [newer_match["version"], newer_match["path"], wanted],
			}
		if not older_match.is_empty():
			return {
				"status": "wrong_version",
				"path": older_match["path"],
				"version": older_match["version"],
				"wanted": wanted,
				"version_mismatch": true,
				"tools_dir": older_match["tools_dir"],
				"detail": "Found Blood %s (%s), but this project's gdblood/ requires Blood %s — run installer or `gdblood update`" % [older_match["version"], older_match["path"], wanted],
			}
		return {
			"status": "missing",
			"path": "",
			"version": "",
			"wanted": wanted,
			"version_mismatch": false,
			"tools_dir": "",
			"detail": "Blood %s required by this project's gdblood/ (not installed)" % wanted,
		}

	static func _probe_compiler(os_name: String) -> Dictionary:
		var explicit_tools := not OS.get_environment("GDBLOOD_TOOLS").strip_edges().is_empty()
		var blood_cc := OS.get_environment("BLOOD_CC").strip_edges().replace("\\", "/")
		if not blood_cc.is_empty() and FileAccess.file_exists(blood_cc):
			return {
				"status": "ok",
				"path": blood_cc,
				"mingw_dir": "",
				"tools_dir": "",
				"needs_xcode_clt": false,
				"has_lld": false,
				"detail": "BLOOD_CC (%s)" % blood_cc,
			}
		if os_name == "windows":
			var env_mingw := OS.get_environment("GDBLOOD_LLVM_MINGW").strip_edges().replace("\\", "/")
			if not env_mingw.is_empty():
				var clang := env_mingw.path_join("bin/clang.exe")
				if FileAccess.file_exists(clang):
					return {
						"status": "ok",
						"path": clang,
						"mingw_dir": env_mingw,
						"tools_dir": "",
						"needs_xcode_clt": false,
						"has_lld": true,
						"detail": "llvm-mingw clang (%s)" % clang,
					}
			for dir in _tools_search_dirs("windows"):
				var mingw_dir := dir.path_join("llvm-mingw")
				var clang := mingw_dir.path_join("bin/clang.exe")
				if FileAccess.file_exists(clang):
					return {
						"status": "ok",
						"path": clang,
						"mingw_dir": mingw_dir,
						"tools_dir": dir,
						"needs_xcode_clt": false,
						"has_lld": true,
						"detail": "llvm-mingw clang (%s)" % clang,
					}
			if not explicit_tools:
				for bin_name: String in ["clang.exe", "cl.exe"]:
					var found := _find_on_path(bin_name, "windows")
					if not found.is_empty():
						return {
							"status": "ok",
							"path": found,
							"mingw_dir": "",
							"tools_dir": "",
							"needs_xcode_clt": false,
							"has_lld": false,
							"detail": found,
						}
			return {
				"status": "missing",
				"path": "",
				"mingw_dir": "",
				"tools_dir": "",
				"needs_xcode_clt": false,
				"has_lld": false,
				"detail": "Missing llvm-mingw clang.exe (included automatically by the Windows one-step installer)",
			}
		if os_name == "macos":
			var host_is_mac := BuildPanel.current_os() == "macos"
			var has_clt := (OS.execute(XCODE_SELECT, ["-p"]) == 0) if host_is_mac else false
			var has_clang := FileAccess.file_exists("/usr/bin/clang") if host_is_mac else false
			if has_clt and has_clang:
				return {
					"status": "ok",
					"path": "/usr/bin/clang",
					"mingw_dir": "",
					"tools_dir": "",
					"needs_xcode_clt": false,
					"has_lld": false,
					"detail": "Apple Command Line Tools (/usr/bin/clang)",
				}
			return {
				"status": "missing",
				"path": "",
				"mingw_dir": "",
				"tools_dir": "",
				"needs_xcode_clt": true,
				"has_lld": false,
				"detail": "Apple Command Line Tools missing — click Install Apple Command Line Tools or run `xcode-select --install`",
			}
		# Linux
		var cc := _find_on_path("clang", "linux")
		var has_path := not OS.get_environment("PATH").strip_edges().is_empty()
		if cc.is_empty() and has_path:
			for fallback_cc: String in ["/usr/bin/clang", "/usr/local/bin/clang"]:
				if FileAccess.file_exists(fallback_cc):
					cc = fallback_cc
					break
		if not cc.is_empty():
			var lld := _find_on_path("ld.lld", "linux")
			if lld.is_empty() and has_path and FileAccess.file_exists("/usr/bin/ld.lld"):
				lld = "/usr/bin/ld.lld"
			var has_lld := not lld.is_empty()
			return {
				"status": "ok",
				"path": cc,
				"mingw_dir": "",
				"tools_dir": "",
				"needs_xcode_clt": false,
				"has_lld": has_lld,
				"detail": "%s + ld.lld" % cc if has_lld else "%s (install lld for faster release builds)" % cc,
			}
		return {
			"status": "missing",
			"path": "",
			"mingw_dir": "",
			"tools_dir": "",
			"needs_xcode_clt": false,
			"has_lld": false,
			"detail": "Clang not found — install clang and lld (e.g. `sudo apt install clang lld`)",
		}

	## The words that start gdblood, or none if nothing here can. Searches project-local launcher (Linux),
	## `GDBLOOD_TOOLS`, standard per-OS install folders (`%LOCALAPPDATA%\gdblood\tools`, `~/.local/share/gdblood/tools`,
	## `~/Library/Caches/gdblood/tools`, `~/.cache/gdblood/tools`, `~/.local/bin`), and `PATH`.
	static func find_command(gdblood: String, platform_override := "") -> PackedStringArray:
		var os_name := platform_override.to_lower() if not platform_override.is_empty() else BuildPanel.current_os()
		var probed := _probe_gdblood(gdblood, os_name)
		return probed["command"] if str(probed["status"]) == "ok" else PackedStringArray()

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
		var saved := {}
		var env_map := get_discovered_env()
		for key: String in env_map:
			saved[key] = {"had": OS.has_environment(key), "value": OS.get_environment(key)}
			OS.set_environment(key, str(env_map[key]))
		var code := OS.execute(line[0], line.slice(1), output, true)
		for key: String in saved:
			if saved[key]["had"]:
				OS.set_environment(key, str(saved[key]["value"]))
			else:
				OS.unset_environment(key)
		return code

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


## Compact first-launch progress banner shown in the GUI editor toolbar during async `probe_toolchain`
## and the first `RunningBuild` compilation. Never instantiated in headless mode.
class FirstLaunchBanner extends PanelContainer:
	signal cancel_requested

	var _step_label := Label.new()
	var _elapsed_label := Label.new()
	var _tail_label := Label.new()
	var _cancel_button := Button.new()

	func _init() -> void:
		name = "GdBloodFirstLaunchBanner"
		var scale := EditorInterface.get_editor_scale() if BuildPanel._has_editor_node() else 1.0
		var box := HBoxContainer.new()
		box.add_theme_constant_override("separation", roundi(8 * scale))
		add_child(box)

		_step_label.text = "Preparing GDBlood…"
		box.add_child(_step_label)

		_elapsed_label.text = "0 s"
		box.add_child(_elapsed_label)

		_tail_label.text = ""
		_tail_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		_tail_label.custom_minimum_size.x = roundi(180 * scale)
		_tail_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		box.add_child(_tail_label)

		_cancel_button.text = "Cancel"
		_cancel_button.pressed.connect(func() -> void: cancel_requested.emit())
		box.add_child(_cancel_button)

	func update_progress(step_name: String, elapsed_sec: int, log_tail := "") -> void:
		_step_label.text = step_name
		_elapsed_label.text = RunningBuild.format_elapsed(elapsed_sec)
		var lines := log_tail.strip_edges().split("\n", false)
		_tail_label.text = lines[-1] if not lines.is_empty() else ""
		_tail_label.tooltip_text = log_tail

	func get_step_text() -> String:
		return _step_label.text

	func get_elapsed_text() -> String:
		return _elapsed_label.text

	func get_tail_text() -> String:
		return _tail_label.text
