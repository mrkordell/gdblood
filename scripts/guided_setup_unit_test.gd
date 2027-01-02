extends SceneTree
## Standalone headless Godot test for `LibraryBuilder.probe_toolchain`, `discovered_env`,
## `find_command`, and `SetupDialog` across simulated Linux, Windows, and macOS layouts.
##
## Usage:
##   godot --headless --script scripts/guided_setup_unit_test.gd -- <gdblood_root> <fixtures_json>

var _passed := 0
var _failures := 0
var _exit_code := 1


func _expect(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
	else:
		_failures += 1
		printerr("GUIDED_SETUP_UNIT_FAIL: " + msg)


func _set_env_map(vars: Dictionary) -> Dictionary:
	var saved := {}
	for key: String in vars:
		saved[key] = {"had": OS.has_environment(key), "value": OS.get_environment(key)}
		var val: Variant = vars[key]
		if val == null:
			OS.unset_environment(key)
		else:
			OS.set_environment(key, str(val))
	return saved


func _restore_env_map(saved: Dictionary) -> void:
	for key: String in saved:
		if saved[key]["had"]:
			OS.set_environment(key, str(saved[key]["value"]))
		else:
			OS.unset_environment(key)


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 2:
		printerr("Usage: -- <gdblood_root> <fixtures_json>")
		quit(2)
		return
	var gdblood_root := args[0]
	var fixtures: Variant = JSON.parse_string(FileAccess.get_file_as_string(args[1]))
	_expect(fixtures is Dictionary, "parsed fixtures JSON")
	if not (fixtures is Dictionary):
		quit(1)
		return

	var plugin_script: GDScript = load(gdblood_root.path_join("starter/godot/addons/gdblood/export_plugin.gd"))
	var dialog_script: GDScript = load(gdblood_root.path_join("starter/godot/addons/gdblood/setup_dialog.gd"))
	_expect(plugin_script != null, "loaded export_plugin.gd")
	_expect(dialog_script != null, "loaded setup_dialog.gd")
	if _failures > 0:
		quit(1)
		return

	var builder: Object = plugin_script.LibraryBuilder
	var wanted: String = str(fixtures["wanted_blood"])
	var no_launcher_gdblood: String = str(fixtures["no_launcher_gdblood"])

	# 1. Version parsing and comparison helpers.
	_expect(plugin_script.LibraryBuilder.parse_blood_version("blood 0.0.30 (#b47e811c, store vintage #0a10e4f8)\n") == "0.0.30", "parse_blood_version extracts 0.0.30")
	_expect(plugin_script.LibraryBuilder.parse_blood_version("blood 0.0.26") == "0.0.26", "parse_blood_version extracts 0.0.26")
	_expect(plugin_script.LibraryBuilder.parse_blood_version("unexpected output") == "", "parse_blood_version ignores non-blood output")
	_expect(plugin_script.LibraryBuilder.compare_versions("0.0.30", "0.0.30") == 0, "compare_versions equal")
	_expect(plugin_script.LibraryBuilder.compare_versions("0.0.26", "0.0.30") < 0, "compare_versions older")
	_expect(plugin_script.LibraryBuilder.compare_versions("0.0.31", "0.0.30") > 0, "compare_versions newer")

	# 2. All missing (isolated GDBLOOD_TOOLS + empty PATH + unset BLOOD).
	var saved := _set_env_map({
		"GDBLOOD_TOOLS": str(fixtures["empty_tools"]),
		"BLOOD": null,
		"BLOOD_CC": null,
		"GDBLOOD_LLVM_MINGW": null,
		"PATH": "",
	})
	var probe_missing: Dictionary = builder.probe_toolchain(no_launcher_gdblood, "linux")
	_expect(not bool(probe_missing["ready"]), "missing toolchain is not ready")
	_expect(str(probe_missing["gdblood"]["status"]) == "missing", "missing gdblood detected")
	_expect(str(probe_missing["blood"]["status"]) == "missing", "missing blood detected")
	_expect(str(probe_missing["compiler"]["status"]) == "missing", "missing compiler detected when PATH is empty")
	_restore_env_map(saved)

	# 3. Wrong Blood version (0.0.26 vs wanted 0.0.30) in GDBLOOD_TOOLS.
	saved = _set_env_map({
		"GDBLOOD_TOOLS": str(fixtures["old_blood_tools"]),
		"BLOOD": null,
		"BLOOD_CC": str(fixtures["fake_clang"]),
		"PATH": "",
	})
	var probe_old: Dictionary = builder.probe_toolchain(no_launcher_gdblood, "linux")
	_expect(not bool(probe_old["ready"]), "wrong Blood version is not ready")
	_expect(str(probe_old["gdblood"]["status"]) == "ok", "gdblood ok alongside old Blood")
	_expect(str(probe_old["blood"]["status"]) == "wrong_version", "wrong Blood version status")
	_expect(str(probe_old["blood"]["version"]) == "0.0.26", "wrong Blood version reports 0.0.26")
	_expect(str(probe_old["compiler"]["status"]) == "ok", "compiler ok via BLOOD_CC")
	_restore_env_map(saved)

	# 3b. Newer mismatched Blood version (0.0.31 vs vendored gdblood/ wanted 0.0.30).
	saved = _set_env_map({
		"GDBLOOD_TOOLS": str(fixtures["newer_blood_tools"]),
		"BLOOD": null,
		"BLOOD_CC": str(fixtures["fake_clang"]),
		"PATH": "",
	})
	var probe_newer: Dictionary = builder.probe_toolchain(no_launcher_gdblood, "linux")
	_expect(bool(probe_newer["blood"]["version_mismatch"]), "newer mismatched Blood sets version_mismatch=true")
	_expect(str(probe_newer["blood"]["version"]) == "0.0.31", "newer mismatched Blood reports found version 0.0.31")
	_expect(str(probe_newer["blood"]["detail"]).contains("0.0.31") and str(probe_newer["blood"]["detail"]).contains(wanted), "newer Blood detail names both found and project-required versions")
	_restore_env_map(saved)

	# 4. Fresh tools installed in fake GDBLOOD_TOOLS WITHOUT modifying PATH.
	saved = _set_env_map({
		"GDBLOOD_TOOLS": str(fixtures["good_tools"]),
		"BLOOD": null,
		"BLOOD_CC": str(fixtures["fake_clang"]),
		"PATH": "",
	})
	var probe_good_env: Dictionary = builder.probe_toolchain(no_launcher_gdblood, "linux")
	_expect(bool(probe_good_env["ready"]), "fresh tools in GDBLOOD_TOOLS are ready without PATH")
	_expect(str(probe_good_env["gdblood"]["status"]) == "ok", "gdblood found in GDBLOOD_TOOLS")
	_expect(str(probe_good_env["blood"]["status"]) == "ok", "blood found in GDBLOOD_TOOLS")
	_expect(str(probe_good_env["blood"]["version"]) == wanted, "blood version matches wanted")
	_expect(str(probe_good_env["tools_dir"]) == str(fixtures["good_tools"]), "tools_dir matches GDBLOOD_TOOLS")
	_restore_env_map(saved)

	# 5. Fresh tools installed in XDG_DATA_HOME/gdblood/tools with GDBLOOD_TOOLS UNSET and stale PATH!
	saved = _set_env_map({
		"GDBLOOD_TOOLS": null,
		"XDG_DATA_HOME": str(fixtures["xdg_data_home"]),
		"XDG_CACHE_HOME": str(fixtures["empty_tools"]),
		"HOME": str(fixtures["empty_tools"]),
		"BLOOD": null,
		"BLOOD_CC": str(fixtures["fake_clang"]),
		"PATH": "",
	})
	var probe_xdg: Dictionary = builder.probe_toolchain(no_launcher_gdblood, "linux")
	_expect(bool(probe_xdg["ready"]), "fresh tools in XDG_DATA_HOME discovered without PATH or restart")
	_expect(str(probe_xdg["gdblood"]["path"]).ends_with("/gdblood/tools/gdblood"), "gdblood found in XDG_DATA_HOME")
	_expect(str(probe_xdg["blood"]["path"]).ends_with("/gdblood/tools/blood/bin/blood"), "blood found in XDG_DATA_HOME")
	var disc_env: Dictionary = builder.discovered_env(probe_xdg)
	_expect(disc_env.has("GDBLOOD_TOOLS") and str(disc_env["GDBLOOD_TOOLS"]).ends_with("/gdblood/tools"), "discovered_env injects GDBLOOD_TOOLS")
	_expect(disc_env.has("BLOOD") and str(disc_env["BLOOD"]).ends_with("/blood/bin/blood"), "discovered_env injects BLOOD")
	var cmd_xdg: PackedStringArray = builder.find_command(no_launcher_gdblood, "linux")
	_expect(cmd_xdg.size() >= 1 and cmd_xdg[0].ends_with("/gdblood/tools/gdblood"), "find_command locates XDG_DATA_HOME gdblood")
	# Explicit BLOOD override must never be clobbered by discovered_env.
	OS.set_environment("BLOOD", "/custom/blood")
	var disc_override: Dictionary = builder.discovered_env(probe_xdg)
	_expect(not disc_override.has("BLOOD"), "discovered_env does not clobber explicit BLOOD")
	_restore_env_map(saved)

	# 6. Simulated Windows layout (%LOCALAPPDATA%\gdblood\tools with gdblood.exe, blood.exe, llvm-mingw\bin\clang.exe).
	saved = _set_env_map({
		"GDBLOOD_TOOLS": null,
		"LOCALAPPDATA": str(fixtures["win_localappdata"]),
		"USERPROFILE": str(fixtures["empty_tools"]),
		"BLOOD": null,
		"BLOOD_CC": null,
		"GDBLOOD_LLVM_MINGW": null,
		"PATH": "",
	})
	var probe_win: Dictionary = builder.probe_toolchain(no_launcher_gdblood, "windows")
	_expect(bool(probe_win["ready"]), "Windows LOCALAPPDATA layout is ready")
	_expect(str(probe_win["gdblood"]["path"]).ends_with("/gdblood/tools/gdblood.exe"), "Windows finds gdblood.exe")
	_expect(str(probe_win["blood"]["path"]).ends_with("/gdblood/tools/blood/bin/blood.exe"), "Windows finds blood.exe")
	_expect(str(probe_win["compiler"]["path"]).ends_with("/gdblood/tools/llvm-mingw/bin/clang.exe"), "Windows finds llvm-mingw clang.exe")
	var win_env: Dictionary = builder.discovered_env(probe_win)
	_expect(win_env.has("GDBLOOD_TOOLS") and win_env.has("BLOOD") and win_env.has("GDBLOOD_LLVM_MINGW"), "Windows discovered_env injects GDBLOOD_TOOLS, BLOOD, and GDBLOOD_LLVM_MINGW")
	_restore_env_map(saved)

	# 7. Simulated macOS layout (~/.local/share/gdblood/tools and ~/Library/Caches/gdblood/tools + missing CLT).
	saved = _set_env_map({
		"GDBLOOD_TOOLS": null,
		"XDG_DATA_HOME": null,
		"HOME": str(fixtures["mac_home"]),
		"BLOOD": null,
		"BLOOD_CC": null,
		"PATH": "",
	})
	var probe_mac: Dictionary = builder.probe_toolchain(no_launcher_gdblood, "macos")
	_expect(str(probe_mac["gdblood"]["status"]) == "ok" and str(probe_mac["gdblood"]["path"]).ends_with("/Library/Caches/gdblood/tools/gdblood"), "macOS finds Library/Caches gdblood")
	_expect(str(probe_mac["blood"]["status"]) == "ok", "macOS finds Blood in Library/Caches")
	_expect(bool(probe_mac["compiler"]["needs_xcode_clt"]), "macOS reports needs_xcode_clt when CLT absent")
	_restore_env_map(saved)

	# 8. Auto-open gate: NEVER auto-open SetupDialog when a prebuilt library exists and matches source (UP_TO_DATE).
	var source_hash_script: GDScript = load(gdblood_root.path_join("starter/godot/addons/gdblood/source_hash.gd"))
	_expect(not plugin_script.should_auto_open_setup(true, source_hash_script.UP_TO_DATE), "matching prebuilt library MUST NOT auto-open SetupDialog")
	_expect(plugin_script.should_auto_open_setup(false, source_hash_script.OUTDATED), "missing library DOES auto-open SetupDialog")
	_expect(plugin_script.should_auto_open_setup(true, source_hash_script.OUTDATED), "outdated library DOES auto-open SetupDialog")
	_expect(plugin_script.should_auto_open_setup(true, source_hash_script.NOT_OURS), "unverified library DOES auto-open SetupDialog")

	# 8b. Export file exclusion: skip editor-only addons/gdblood/ plugin scripts and metadata, never runtime files.
	for skip_path: String in [
		"res://addons/gdblood/plugin.cfg",
		"res://addons/gdblood/export_plugin.gd",
		"res://addons/gdblood/export_plugin.gd.uid",
		"res://addons/gdblood/build_panel.gd",
		"res://addons/gdblood/setup_dialog.gd.uid",
		"res://addons/gdblood/README.md",
		"res://addons/gdblood/readme.txt",
		"res://addons/gdblood/.made-by-gdblood",
		"res://package.blood",
		"res://my_game/package.blood",
		"res://my_game/gdblood_generated/members.blood",
		"res://.gdblood/engine/gdblood/trace.blood",
	]:
		_expect(plugin_script.should_skip_export_file(skip_path), "should_skip_export_file skips " + skip_path)
	for keep_path: String in [
		"res://addons/gdblood/blood_host.gdextension",
		"res://addons/gdblood/blood_host.gdextension.uid",
		"res://addons/gdblood/bin/libblood_host.linux.x86_64.so",
		"res://addons/gdblood/bin/libblood_host.windows.x86_64.dll",
		"res://addons/gdblood/bin/libblood_host.macos.universal.dylib",
		"res://addons/other_plugin/plugin.cfg",
		"res://addons/other_plugin/runtime.gd",
		"res://main.tscn",
		"res://scripts/player.gd",
		"res://space_race.gdextension",
	]:
		_expect(not plugin_script.should_skip_export_file(keep_path), "should_skip_export_file keeps " + keep_path)

	# 8c. Runtime overlay export gating: skipped by default / pure release exports, kept when debug or `playtest`.
	var rel_include: bool = plugin_script.should_include_runtime_export(PackedStringArray(["linux"]), false)
	var playtest_include: bool = plugin_script.should_include_runtime_export(PackedStringArray(["linux", "playtest"]), false)
	var debug_flag_include: bool = plugin_script.should_include_runtime_export(PackedStringArray(["linux"]), true)
	var debug_feat_include: bool = plugin_script.should_include_runtime_export(PackedStringArray(["linux", "debug"]), false)
	_expect(not rel_include, "should_include_runtime_export is false on pure release export")
	_expect(playtest_include, "should_include_runtime_export is true when playtest feature is set")
	_expect(debug_flag_include, "should_include_runtime_export is true when is_debug is true")
	_expect(debug_feat_include, "should_include_runtime_export is true when debug feature is set")
	for rt_path: String in [
		"res://addons/gdblood/runtime/playtest_pins.gd",
		"res://addons/gdblood/runtime/playtest_pins.gd.uid",
	]:
		_expect(plugin_script.should_skip_export_file(rt_path), "should_skip_export_file skips runtime file by default: " + rt_path)
		_expect(plugin_script.should_skip_export_file(rt_path, rel_include), "should_skip_export_file skips runtime file on release: " + rt_path)
		_expect(not plugin_script.should_skip_export_file(rt_path, playtest_include), "should_skip_export_file keeps runtime file on playtest export: " + rt_path)
		_expect(not plugin_script.should_skip_export_file(rt_path, debug_flag_include), "should_skip_export_file keeps runtime file on debug export: " + rt_path)

	# 8d. Export preset exclude_filter warning check: catches patterns stripping runtime/playtest_pins.gd.
	for bad_filter: String in [
		"addons/gdblood/*",
		"res://addons/gdblood/*",
		"*.md, addons/gdblood/*",
		"addons/*",
		"ADDONS/GDBLOOD/*",
		"addons\\gdblood\\*",
		"addons/gdblood/runtime/*",
	]:
		_expect(plugin_script.exclude_filter_blocks_runtime(bad_filter), "exclude_filter_blocks_runtime catches " + bad_filter)
	for ok_filter: String in [
		"",
		"docs/*, *.md",
		"addons/gdblood/export_plugin.gd, addons/gdblood/plugin.cfg",
		"addons/other/*",
	]:
		_expect(not plugin_script.exclude_filter_blocks_runtime(ok_filter), "exclude_filter_blocks_runtime allows " + ok_filter)

	# 9. SetupDialog instantiation, transparent install preview, live checklist updates, prebuilt button gating, and signals.
	var dialog: AcceptDialog = dialog_script.new()
	root.add_child(dialog)
	_expect(dialog.title == "Set up GDBlood", "SetupDialog has expected title")

	# Transparent pre-click install preview across Windows, macOS, and Linux.
	var prev_win: Dictionary = dialog_script.install_preview("windows", wanted)
	_expect(str(prev_win["what"]).contains("llvm-mingw") and str(prev_win["what"]).contains(wanted), "Windows preview names gdblood, Blood, llvm-mingw")
	_expect(str(prev_win["from"]).contains("mrkordell/gdblood") and str(prev_win["from"]).contains("anomalyco/blood") and str(prev_win["from"]).contains("mstorsjo/llvm-mingw"), "Windows preview names GitHub Releases sources")
	_expect(str(prev_win["size"]).contains("~260 MB"), "Windows preview shows ~260 MB")
	_expect(str(prev_win["destination"]).contains("%LOCALAPPDATA%\\gdblood\\tools"), "Windows preview shows %LOCALAPPDATA%\\gdblood\\tools")

	var prev_mac: Dictionary = dialog_script.install_preview("macos", wanted)
	_expect(str(prev_mac["size"]).contains("~90 MB"), "macOS preview shows ~90 MB")
	_expect(str(prev_mac["destination"]).contains("~/Library/Caches/gdblood/tools"), "macOS preview shows ~/Library/Caches/gdblood/tools")

	var prev_lin: Dictionary = dialog_script.install_preview("linux", wanted)
	_expect(str(prev_lin["size"]).contains("~90 MB"), "Linux preview shows ~90 MB")
	_expect(str(prev_lin["destination"]).contains("~/.local/share/gdblood/tools"), "Linux preview shows ~/.local/share/gdblood/tools")

	# Missing tools with NO library -> must hide "Play with prebuilt library" and show preview BEFORE any click.
	dialog.update_status(probe_missing, {"status": "missing_library", "has_library": false})
	var rows_missing: Dictionary = dialog.get_checklist_rows()
	_expect(str(rows_missing["gdblood"]["badge"]) == "[Missing]", "dialog gdblood badge is [Missing]")
	_expect(str(rows_missing["blood"]["badge"]) == "[Missing]", "dialog blood badge is [Missing]")
	_expect(str(rows_missing["compiler"]["badge"]) == "[Missing]", "dialog compiler badge is [Missing]")
	_expect(not dialog.is_old_build_visible(), "Play with prebuilt library hidden when no library exists")
	_expect(not dialog.is_xcode_clt_visible(), "Xcode CLT button hidden on Linux")
	_expect(dialog.get_install_command().contains("scripts/install.sh"), "Linux dialog shows install.sh command")
	var shown_preview: String = dialog.get_install_preview_text()
	_expect(shown_preview.contains("GitHub Releases") and shown_preview.contains("~90 MB") and shown_preview.contains("~/.local/share/gdblood/tools") and shown_preview.contains("Nothing is downloaded until you click Install Now"), "dialog displays full transparent install preview before click")
	_expect(not dialog.is_installing(), "installer never auto-starts before user clicks Install Now")

	# Wrong Blood version WITH existing outdated library -> shows [Update], names BOTH found & required versions, and shows "Play with prebuilt library".
	dialog.update_status(probe_old, {"status": "outdated", "has_library": true})
	var rows_old: Dictionary = dialog.get_checklist_rows()
	_expect(dialog.get_checklist_heading().contains("this project's gdblood/ requires Blood %s" % wanted), "checklist heading displays vendored gdblood/ required Blood version")
	_expect(str(rows_old["gdblood"]["badge"]) == "[OK]", "dialog gdblood updates to [OK]")
	_expect(str(rows_old["blood"]["badge"]) == "[Update]", "dialog blood shows [Update] on wrong version")
	_expect(str(rows_old["blood"]["detail"]).contains("0.0.26") and str(rows_old["blood"]["detail"]).contains(wanted), "older Blood row displays both found 0.0.26 and project-required version")
	_expect(dialog.get_subtitle_text().contains("0.0.26") and dialog.get_subtitle_text().contains(wanted), "older Blood subtitle displays both found and project-required versions")
	_expect(str(rows_old["compiler"]["badge"]) == "[OK]", "dialog compiler updates to [OK]")
	_expect(dialog.is_old_build_visible(), "Play with prebuilt library shown when library exists")

	# Newer mismatched Blood version -> SetupDialog also highlights both found 0.0.31 and vendored required version!
	dialog.update_status(probe_newer, {"status": "missing_library", "has_library": false})
	var rows_newer: Dictionary = dialog.get_checklist_rows()
	_expect(str(rows_newer["blood"]["badge"]) == "[Update]", "dialog blood shows [Update] on newer mismatched version")
	_expect(dialog.get_subtitle_text().contains("0.0.31") and dialog.get_subtitle_text().contains(wanted), "newer Blood subtitle displays both found 0.0.31 and project-required version")
	_expect(dialog.get_install_preview_text().contains("targets Blood %s" % wanted), "install preview notes exact target Blood version alongside installer script")

	# Windows probe -> shows install.ps1 command and ~260 MB preview.
	dialog.update_status(probe_win, {"status": "missing_library", "has_library": false})
	_expect(dialog.get_install_command().contains("scripts/install.ps1"), "Windows dialog shows install.ps1 command")
	_expect(dialog.get_install_preview_text().contains("~260 MB") and dialog.get_install_preview_text().contains("%LOCALAPPDATA%\\gdblood\\tools"), "Windows dialog preview shows ~260 MB and %LOCALAPPDATA%\\gdblood\\tools")
	var rows_win: Dictionary = dialog.get_checklist_rows()
	_expect(str(rows_win["gdblood"]["badge"]) == "[OK]" and str(rows_win["blood"]["badge"]) == "[OK]" and str(rows_win["compiler"]["badge"]) == "[OK]", "ready Windows probe marks all 3 rows [OK]")

	# macOS probe with missing CLT -> shows Xcode CLT button and install.sh command.
	dialog.update_status(probe_mac, {"status": "missing_compiler", "has_library": false})
	_expect(dialog.is_xcode_clt_visible(), "Xcode CLT button visible on macOS when CLT missing")
	_expect(dialog.get_install_command().contains("scripts/install.sh"), "macOS dialog shows install.sh command")

	# Installer launch args per OS.
	var win_launch: Dictionary = dialog_script.installer_launch_args("windows")
	_expect(str(win_launch["program"]) == "powershell.exe" and "-ExecutionPolicy" in win_launch["args"], "Windows installer uses powershell.exe")
	var mac_launch: Dictionary = dialog_script.installer_launch_args("macos")
	_expect(str(mac_launch["program"]) == "/bin/sh" and "-c" in mac_launch["args"], "macOS installer uses /bin/sh")
	var lin_launch: Dictionary = dialog_script.installer_launch_args("linux")
	_expect(str(lin_launch["program"]) == "/bin/sh" and "-c" in lin_launch["args"], "Linux installer uses /bin/sh")

	# Signals, copy button feedback, and safe cancel_install() reset.
	var got_signals := {"check": 0, "old": 0, "xcode": 0}
	dialog.check_and_build_requested.connect(func() -> void: got_signals["check"] += 1)
	dialog.old_build_requested.connect(func() -> void: got_signals["old"] += 1)
	dialog.xcode_tools_requested.connect(func() -> void: got_signals["xcode"] += 1)
	for btn: BaseButton in dialog.find_children("*", "BaseButton", true, false):
		if btn.text == "Check Again & Build":
			btn.pressed.emit()
		elif btn.text == "Play with prebuilt library":
			btn.pressed.emit()
		elif btn.text == "Install Apple Command Line Tools":
			btn.pressed.emit()
		elif btn.text == "Copy Install Command":
			btn.pressed.emit()
			_expect(btn.text == "Copied!", "Copy Install Command updates label to Copied!")
	dialog.cancel_install()
	_expect(not dialog.is_installing(), "cancel_install leaves dialog cleanly idle and retryable")
	_expect(got_signals["check"] == 1, "Check Again & Build emitted check_and_build_requested")
	_expect(got_signals["old"] == 1, "Play with prebuilt library emitted old_build_requested")
	_expect(got_signals["xcode"] == 1, "Install Apple Command Line Tools emitted xcode_tools_requested")

	# Linux probe with missing compiler only -> SetupDialog shows compiler guidance (not macOS CLT copy).
	var probe_lin_no_cc: Dictionary = probe_good_env.duplicate(true)
	probe_lin_no_cc["ready"] = false
	probe_lin_no_cc["compiler"] = {"status": "missing", "path": "", "detail": "No C compiler found", "needs_xcode_clt": false}
	dialog.update_status(probe_lin_no_cc, {"status": "missing_compiler", "has_library": false})
	_expect(not dialog.is_xcode_clt_visible(), "Xcode CLT button hidden on Linux missing compiler")
	_expect(dialog.get_subtitle_text().contains("No C compiler was found"), "Linux missing compiler shows non-macOS compiler subtitle")

	# Process-group cancellation regression test (Unix): cancel_install() and Escape (canceled) must terminate
	# grandchildren spawned behind a piped `... | sh` installer!
	if not OS.has_feature("windows"):
		var tmp_dir: String = str(fixtures["empty_tools"])
		var inner_sh := tmp_dir.path_join("inner_grandchild.sh")
		var pid_file := tmp_dir.path_join("grandchild.pid")
		var f := FileAccess.open(inner_sh, FileAccess.WRITE)
		f.store_string("sleep 30 &\necho $! > \"%s\"\nwait\n" % pid_file)
		f.close()
		if FileAccess.file_exists(pid_file):
			DirAccess.remove_absolute(pid_file)
		var started_ok: bool = dialog.start_install_spec({
			"program": "/bin/sh",
			"fallback_program": "sh",
			"args": PackedStringArray(["-c", "cat \"%s\" | /bin/sh" % inner_sh]),
		})
		_expect(started_ok and dialog.is_installing(), "start_install_spec launched piped grandchild installer")
		var waited := 0
		while waited < 2000 and (not FileAccess.file_exists(pid_file) or FileAccess.get_file_as_string(pid_file).strip_edges().is_empty()):
			OS.delay_msec(20)
			waited += 20
		var gc_pid := int(FileAccess.get_file_as_string(pid_file).strip_edges()) if FileAccess.file_exists(pid_file) else -1
		_expect(gc_pid > 1 and OS.execute("ps", ["-p", str(gc_pid)]) == 0, "grandchild process is alive before cancel")
		dialog.canceled.emit()
		_expect(not dialog.is_installing(), "AcceptDialog.canceled (Escape) cancels active install")
		var dead_wait := 0
		while dead_wait < 1000 and gc_pid > 1 and OS.execute("ps", ["-p", str(gc_pid)]) == 0:
			OS.delay_msec(20)
			dead_wait += 20
		_expect(gc_pid > 1 and OS.execute("ps", ["-p", str(gc_pid)]) != 0, "grandchild process terminated by process-group cancel")
		if gc_pid > 1 and OS.execute("ps", ["-p", str(gc_pid)]) == 0:
			OS.execute("kill", ["-KILL", "--", str(gc_pid)])
		DirAccess.remove_absolute(inner_sh)
		if FileAccess.file_exists(pid_file):
			DirAccess.remove_absolute(pid_file)

		# move_library_aside must refuse symlinks and remove regular library + .made-from cleanly.
		var real_target := tmp_dir.path_join("real_lib.so")
		var link_target := tmp_dir.path_join("link_lib.so")
		var rf := FileAccess.open(real_target, FileAccess.WRITE)
		rf.store_string("real")
		rf.close()
		OS.execute("/bin/ln", ["-sf", real_target, link_target])
		var link_err: String = plugin_script.move_library_aside(link_target)
		_expect(link_err.contains("symbolic link"), "move_library_aside refuses symbolic links")
		_expect(FileAccess.file_exists(real_target), "symlink target untouched")
		DirAccess.remove_absolute(link_target)
		var mf := FileAccess.open(real_target + ".made-from", FileAccess.WRITE)
		mf.store_string("Written by gdblood.\r\nlibrary deadbeef\r\n")
		mf.close()
		var ok_err: String = plugin_script.move_library_aside(real_target)
		_expect(ok_err.is_empty() and not FileAccess.file_exists(real_target) and not FileAccess.file_exists(real_target + ".made-from"), "move_library_aside removes regular library and .made-from")

	# Pinned release tag: Install Now & copyable command must point at the project's gdblood/ release tag (never dev).
	var ver_dir: String = str(fixtures["empty_tools"]).path_join("ver_tag_probe")
	DirAccess.make_dir_recursive_absolute(ver_dir.path_join("pkg/gdblood_cli"))
	var vf := FileAccess.open(ver_dir.path_join("VERSION"), FileAccess.WRITE)
	vf.store_string("0.4.7\n")
	vf.close()
	_expect(source_hash_script.release_tag(ver_dir) == "v0.4.7", "release_tag reads VERSION file")
	DirAccess.remove_absolute(ver_dir.path_join("VERSION"))
	var bvf := FileAccess.open(ver_dir.path_join("pkg/gdblood_cli/version.blood"), FileAccess.WRITE)
	bvf.store_string("pub const GDBLOOD_VERSION: str = \"0.4.2\"\n")
	bvf.close()
	_expect(source_hash_script.release_tag(ver_dir) == "v0.4.2", "release_tag reads version.blood fallback")
	var bad_vf := FileAccess.open(ver_dir.path_join("VERSION"), FileAccess.WRITE)
	bad_vf.store_string("dev; rm -rf /\n")
	bad_vf.close()
	_expect(source_hash_script.release_tag(ver_dir) == "v0.4.2", "release_tag rejects unsafe VERSION and falls back cleanly")
	var win_pinned: Dictionary = dialog_script.installer_launch_args("windows", "v0.4.7")
	var win_cmd: String = str(win_pinned["args"][-1])
	_expect(win_cmd.contains("/v0.4.7/scripts/install.ps1") and win_cmd.contains("GDBLOOD_VERSION='v0.4.7'") and not win_cmd.contains("/dev/"), "Windows Install Now pins exact release tag")
	var unix_pinned: Dictionary = dialog_script.installer_launch_args("macos", "v0.4.7")
	var unix_cmd: String = str(unix_pinned["args"][-1])
	_expect(unix_cmd.contains("/v0.4.7/scripts/install.sh") and unix_cmd.contains("--version v0.4.7") and not unix_cmd.contains("/dev/"), "Unix Install Now pins exact release tag")
	_expect(not dialog.get_install_command().contains("/dev/scripts/"), "dialog install command never points at mutable dev branch")

	# SceneGuard missing-placeholder detection (protects saving stale scenes after extension loads).
	var scene_guard_script: GDScript = load(gdblood_root.path_join("starter/godot/addons/gdblood/scene_guard.gd"))
	var clean_root := Node.new()
	_expect(not scene_guard_script.has_missing_nodes(clean_root), "clean Node has no MissingNode")
	var missing_node := MissingNode.new()
	clean_root.add_child(missing_node)
	missing_node.owner = clean_root
	_expect(scene_guard_script.has_missing_nodes(clean_root), "has_missing_nodes detects MissingNode child")
	_expect(scene_guard_script.resource_has_missing(MissingResource.new()), "resource_has_missing detects MissingResource")
	_expect(not scene_guard_script.resource_has_missing(Resource.new()), "resource_has_missing ignores normal Resource")
	clean_root.free()

	# Plugin hot-reload safety: newly added fields can be Nil in memory when Godot reloads scripts on live instances.
	var running_build_script: GDScript = load(gdblood_root.path_join("starter/godot/addons/gdblood/running_build.gd"))
	_expect(running_build_script.format_elapsed(0) == "0 s" and running_build_script.format_elapsed(75) == "1m 15s", "RunningBuild.format_elapsed formats seconds and minutes")
	_expect(running_build_script.tail_lines("\u001b[32mgdblood: a\u001b[0m\nb\nc\nd\ne\n", 3) == "c\nd\ne", "RunningBuild.tail_lines strips ANSI and returns last N lines")
	if not OS.has_feature("windows"):
		var rb = running_build_script.new()
		rb.set("_cancel_rect", null)
		rb.set("_is_stopped", null)
		_expect(rb.run("hot-reload nil env", PackedStringArray(["/bin/true"]), null) == 0, "RunningBuild.run accepts Nil env_overrides and Nil fields after hot-reload")
		var start_pid: int = rb.start(PackedStringArray(["/bin/true"]), null)
		_expect(start_pid > 0, "RunningBuild.start accepts Nil env_overrides after hot-reload")
		# Clickable Cancel hit-test on RunningBuild._hear
		rb._cancel_rect = Rect2(100, 100, 90, 30)
		rb._is_stopped = false
		var miss_ev := InputEventMouseButton.new()
		miss_ev.button_index = MOUSE_BUTTON_LEFT
		miss_ev.pressed = true
		miss_ev.position = Vector2(10, 10)
		rb._hear(miss_ev)
		_expect(not rb._is_stopped, "mouse click outside Cancel rect does not stop build")
		var hit_ev := InputEventMouseButton.new()
		hit_ev.button_index = MOUSE_BUTTON_LEFT
		hit_ev.pressed = true
		hit_ev.position = Vector2(120, 115)
		rb._hear(hit_ev)
		_expect(rb._is_stopped, "mouse click inside Cancel rect stops build")

	# First-launch progress banner: headless guard + FirstLaunchBanner widget + BuildPanel.show_progress.
	_expect(not plugin_script._can_show_progress_banner(), "first-launch progress banner stays disabled in headless mode")
	var banner = plugin_script.FirstLaunchBanner.new()
	var banner_cancelled := [false]
	banner.cancel_requested.connect(func() -> void: banner_cancelled[0] = true)
	banner.update_progress("Step 1/2: Checking toolchain…", 12, "line1\nline2")
	_expect(banner.get_step_text() == "Step 1/2: Checking toolchain…", "FirstLaunchBanner displays step name")
	_expect(banner.get_elapsed_text() == "12 s", "FirstLaunchBanner displays elapsed time")
	_expect(banner.get_tail_text() == "line2", "FirstLaunchBanner displays latest log tail line")
	for btn: BaseButton in banner.find_children("*", "BaseButton", true, false):
		if btn.text == "Cancel":
			btn.pressed.emit()
	_expect(banner_cancelled[0], "FirstLaunchBanner Cancel button emits cancel_requested")
	banner.free()

	var panel_script: GDScript = load(gdblood_root.path_join("starter/godot/addons/gdblood/build_panel.gd"))
	var hr_panel = panel_script.new()
	var panel_cancelled := [false]
	hr_panel.cancel_build_chosen.connect(func() -> void: panel_cancelled[0] = true)
	hr_panel.show_progress("Step 2/2: Compiling…", 5, "compiling game", true)
	_expect(hr_panel.get_parsed_text().contains("Step 2/2: Compiling…") and hr_panel.get_parsed_text().contains("5 s") and hr_panel.get_parsed_text().contains("compiling game"), "BuildPanel.show_progress renders step, elapsed, and tail")
	hr_panel._open(panel_script.CANCEL_BUILD)
	_expect(panel_cancelled[0], "BuildPanel Cancel meta emits cancel_build_chosen")
	hr_panel.set("_copy_command", null)
	hr_panel.set("_copied_note_shown", null)
	hr_panel._open(panel_script.COPY_COMMAND)
	_expect(hr_panel.get("_copy_command") is String, "BuildPanel._open recovers from Nil _copy_command")
	hr_panel.free()

	# Embedded ownership marker streaming scan (256 KB boundary straddling) in SourceHash.
	var marker_dir: String = str(fixtures["empty_tools"]).path_join("marker_scan_test")
	DirAccess.make_dir_recursive_absolute(marker_dir)
	var marked_lib := marker_dir.path_join("libmarked.so")
	var mf_bin := FileAccess.open(marked_lib, FileAccess.WRITE)
	var pad_buf := PackedByteArray()
	pad_buf.resize(262135)
	pad_buf.fill(0x41)
	mf_bin.store_buffer(pad_buf)
	mf_bin.store_buffer(source_hash_script.OWNED_LIBRARY_MARKER.to_ascii_buffer())
	mf_bin.store_buffer(PackedByteArray([0x42, 0x42, 0x42, 0x42]))
	mf_bin.close()
	_expect(source_hash_script.has_owned_library_marker(marked_lib), "SourceHash detects GDBLOOD_OWNED_LIBRARY_V1 straddling 256 KB chunk boundary")
	var marked_res: Dictionary = source_hash_script.check_library(marker_dir, no_launcher_gdblood, marked_lib, "any")
	_expect(int(marked_res["code"]) == source_hash_script.OUTDATED and bool(marked_res.get("unverified", false)), "SourceHash turns missing .made-from on marked library into OUTDATED + unverified")
	var alien_lib := marker_dir.path_join("libalien.so")
	var af_bin := FileAccess.open(alien_lib, FileAccess.WRITE)
	af_bin.store_string("third-party-binary-without-marker")
	af_bin.close()
	_expect(not source_hash_script.has_owned_library_marker(alien_lib), "SourceHash rejects third-party library without marker")
	var alien_res: Dictionary = source_hash_script.check_library(marker_dir, no_launcher_gdblood, alien_lib, "any")
	_expect(int(alien_res["code"]) == source_hash_script.NOT_OURS, "SourceHash still returns NOT_OURS for unmarked third-party library")
	DirAccess.remove_absolute(marked_lib)
	DirAccess.remove_absolute(alien_lib)
	DirAccess.remove_absolute(marker_dir)

	# Export verification (`libraries_match` and `_find_wrong_library`): accept codesigned Mach-O .dylib
	# binaries whose LC_CODE_SIGNATURE / __LINKEDIT sizes changed, while rejecting any code/data/symbol mutation.
	_test_macho_export_verification(plugin_script, str(fixtures["empty_tools"]))

	dialog.queue_free()

	if _failures == 0:
		print("GUIDED_SETUP_UNIT_PASS: %d checks" % _passed)
		_exit_code = 0
	quit(_exit_code)


func _build_test_macho64(
	text_byte: int,
	data_byte: int,
	sym_byte: int,
	uuid_byte: int,
	include_sig: bool,
	sig_blob: PackedByteArray,
	pre_sig_pad: int = 0,
	trailing_bytes: PackedByteArray = PackedByteArray(),
) -> PackedByteArray:
	# Layout:
	#   0x0000..0x0020: mach_header_64 (32 bytes)
	#   0x0020..cmds:   __TEXT (72), __DATA (72), __LINKEDIT (72), LC_UUID (24), [optional LC_CODE_SIGNATURE (16)]
	#   0x0200..0x0300: __TEXT payload (256 bytes)
	#   0x0300..0x0400: __DATA payload (256 bytes)
	#   0x0400..:       __LINKEDIT pre-sig symbols (16 bytes) + pre_sig_pad zeros + sig_blob + trailing_bytes
	var ncmds := 5 if include_sig else 4
	var sizeofcmds := 72 + 72 + 72 + 24 + (16 if include_sig else 0)
	var text_off := 0x200
	var data_off := 0x300
	var linkedit_off := 0x400
	var sym_len := 16
	var sig_off := linkedit_off + sym_len + pre_sig_pad
	var linkedit_filesize := sym_len + (pre_sig_pad + sig_blob.size() if include_sig else 0)
	var linkedit_vmsize := ((linkedit_filesize + 0x3FFF) / 0x4000) * 0x4000
	var total_size := linkedit_off + linkedit_filesize + trailing_bytes.size()
	var buf := PackedByteArray()
	buf.resize(total_size)

	# mach_header_64
	buf.encode_u32(0, 0xFEEDFACF)
	buf.encode_u32(4, 0x0100000C) # CPU_TYPE_ARM64
	buf.encode_u32(8, 0)
	buf.encode_u32(12, 6) # MH_DYLIB
	buf.encode_u32(16, ncmds)
	buf.encode_u32(20, sizeofcmds)
	buf.encode_u32(24, 0x00100085)
	buf.encode_u32(28, 0)

	var pos := 32
	# LC_SEGMENT_64 __TEXT
	_write_seg64(buf, pos, "__TEXT", 0x0, 0x4000, 0, data_off)
	pos += 72
	# LC_SEGMENT_64 __DATA
	_write_seg64(buf, pos, "__DATA", 0x4000, 0x4000, data_off, linkedit_off - data_off)
	pos += 72
	# LC_SEGMENT_64 __LINKEDIT
	_write_seg64(buf, pos, "__LINKEDIT", 0x8000, linkedit_vmsize, linkedit_off, linkedit_filesize)
	pos += 72
	# LC_UUID (0x1B, 24 bytes)
	buf.encode_u32(pos, 0x1B)
	buf.encode_u32(pos + 4, 24)
	for i in 16:
		buf[pos + 8 + i] = uuid_byte + i
	pos += 24
	if include_sig:
		buf.encode_u32(pos, 0x1D) # LC_CODE_SIGNATURE
		buf.encode_u32(pos + 4, 16)
		buf.encode_u32(pos + 8, sig_off)
		buf.encode_u32(pos + 12, sig_blob.size())
		pos += 16

	# __TEXT, __DATA, __LINKEDIT pre-signature bytes
	for i in 256:
		buf[text_off + i] = (text_byte + i) & 0xFF
		buf[data_off + i] = (data_byte + i) & 0xFF
	for i in sym_len:
		buf[linkedit_off + i] = (sym_byte + i) & 0xFF
	if include_sig:
		for i in sig_blob.size():
			buf[sig_off + i] = sig_blob[i]
	for i in trailing_bytes.size():
		buf[linkedit_off + linkedit_filesize + i] = trailing_bytes[i]
	return buf


func _write_seg64(buf: PackedByteArray, pos: int, name: String, vmaddr: int, vmsize: int, fileoff: int, filesize: int) -> void:
	buf.encode_u32(pos, 0x19) # LC_SEGMENT_64
	buf.encode_u32(pos + 4, 72)
	var name_bytes := name.to_ascii_buffer()
	for i in mini(name_bytes.size(), 16):
		buf[pos + 8 + i] = name_bytes[i]
	buf.encode_u64(pos + 24, vmaddr)
	buf.encode_u64(pos + 32, vmsize)
	buf.encode_u64(pos + 40, fileoff)
	buf.encode_u64(pos + 48, filesize)


func _write_u32_be(buf: PackedByteArray, pos: int, val: int) -> void:
	buf[pos] = (val >> 24) & 0xFF
	buf[pos + 1] = (val >> 16) & 0xFF
	buf[pos + 2] = (val >> 8) & 0xFF
	buf[pos + 3] = val & 0xFF


func _build_test_fat_macho(slice_a: PackedByteArray, slice_b: PackedByteArray) -> PackedByteArray:
	var off_a := 0x100
	var off_b := off_a + ((slice_a.size() + 0xFF) & ~0xFF)
	var total := off_b + slice_b.size()
	var buf := PackedByteArray()
	buf.resize(total)
	_write_u32_be(buf, 0, 0xCAFEBABE)
	_write_u32_be(buf, 4, 2)
	# Entry 0: arm64
	_write_u32_be(buf, 8, 0x0100000C)
	_write_u32_be(buf, 12, 0)
	_write_u32_be(buf, 16, off_a)
	_write_u32_be(buf, 20, slice_a.size())
	_write_u32_be(buf, 24, 14)
	# Entry 1: x86_64
	_write_u32_be(buf, 28, 0x01000007)
	_write_u32_be(buf, 32, 3)
	_write_u32_be(buf, 36, off_b)
	_write_u32_be(buf, 40, slice_b.size())
	_write_u32_be(buf, 44, 14)
	for i in slice_a.size():
		buf[off_a + i] = slice_a[i]
	for i in slice_b.size():
		buf[off_b + i] = slice_b[i]
	return buf


func _test_macho_export_verification(plugin_script: GDScript, tmp_dir: String) -> void:
	var builder_cls: Object = plugin_script.LibraryBuilder
	# 1. Non-Mach-O binaries require exact byte equality.
	var elf_a := PackedByteArray([0x7F, 0x45, 0x4C, 0x46, 0x02, 0x01, 0x01, 0x00, 0xAA, 0xBB])
	var elf_b := elf_a.duplicate()
	_expect(builder_cls.libraries_match(elf_a, elf_b), "identical non-Mach-O bytes accepted")
	elf_b[9] = 0xBC
	_expect(not builder_cls.libraries_match(elf_a, elf_b), "mutated non-Mach-O byte rejected")

	# 2. Mach-O 64-bit: identical, re-signed (mutated LC_CODE_SIGNATURE + larger signature + updated __LINKEDIT size),
	#    and unsigned -> signed transition (ncmds/sizeofcmds + 16-byte pre-signature alignment padding).
	var sig_adhoc := PackedByteArray([0xFA, 0xDE, 0x0C, 0xC0, 1, 2, 3, 4, 5, 6, 7, 8])
	var sig_signed := PackedByteArray()
	sig_signed.resize(0x4500) # forces __LINKEDIT vmsize to grow by a 16KB page too!
	sig_signed.fill(0x5A)
	sig_signed[0] = 0xFA
	sig_signed[1] = 0xDE

	var macho_adhoc := _build_test_macho64(0x10, 0x20, 0x30, 0x40, true, sig_adhoc)
	var macho_resigned := _build_test_macho64(0x10, 0x20, 0x30, 0x40, true, sig_signed)
	var macho_unsigned := _build_test_macho64(0x10, 0x20, 0x30, 0x40, false, PackedByteArray())
	var macho_signed_padded := _build_test_macho64(0x10, 0x20, 0x30, 0x40, true, sig_signed, 8)
	_expect(builder_cls.libraries_match(macho_adhoc, macho_adhoc.duplicate()), "identical Mach-O bytes accepted")
	_expect(macho_adhoc != macho_resigned, "re-signed Mach-O differs in raw bytes")
	_expect(builder_cls.libraries_match(macho_adhoc, macho_resigned), "re-signed Mach-O with mutated LC_CODE_SIGNATURE and __LINKEDIT size accepted")
	_expect(builder_cls.libraries_match(macho_unsigned, macho_signed_padded), "unsigned vs signed Mach-O with added LC_CODE_SIGNATURE and padding accepted")

	# 3. Any single-byte mutation outside LC_CODE_SIGNATURE must be rejected.
	var bad_text := _build_test_macho64(0x11, 0x20, 0x30, 0x40, true, sig_adhoc)
	var bad_data := _build_test_macho64(0x10, 0x21, 0x30, 0x40, true, sig_adhoc)
	var bad_sym := _build_test_macho64(0x10, 0x20, 0x31, 0x40, true, sig_adhoc)
	var bad_uuid := _build_test_macho64(0x10, 0x20, 0x30, 0x41, true, sig_adhoc)
	var bad_tail := _build_test_macho64(0x10, 0x20, 0x30, 0x40, true, sig_adhoc, 0, PackedByteArray([0x01]))
	_expect(not builder_cls.libraries_match(macho_adhoc, bad_text), "Mach-O with mutated __TEXT byte rejected")
	_expect(not builder_cls.libraries_match(macho_adhoc, bad_data), "Mach-O with mutated __DATA byte rejected")
	_expect(not builder_cls.libraries_match(macho_adhoc, bad_sym), "Mach-O with mutated __LINKEDIT symbol byte rejected")
	_expect(not builder_cls.libraries_match(macho_adhoc, bad_uuid), "Mach-O with mutated LC_UUID load command rejected")
	_expect(not builder_cls.libraries_match(macho_adhoc, bad_tail), "Mach-O with non-zero trailing payload after signature rejected")

	# 4. Universal / fat Mach-O: re-signed slices accepted, mutated slice rejected.
	var fat_orig := _build_test_fat_macho(macho_adhoc, _build_test_macho64(0x50, 0x60, 0x70, 0x80, true, sig_adhoc))
	var fat_resigned := _build_test_fat_macho(macho_resigned, _build_test_macho64(0x50, 0x60, 0x70, 0x80, true, sig_signed))
	var fat_bad := _build_test_fat_macho(macho_resigned, _build_test_macho64(0x51, 0x60, 0x70, 0x80, true, sig_signed))
	_expect(builder_cls.libraries_match(fat_orig, fat_resigned), "universal Mach-O with re-signed slices accepted")
	_expect(not builder_cls.libraries_match(fat_orig, fat_bad), "universal Mach-O with mutated slice rejected")

	# 5. End-to-end `_find_wrong_library` against a real .zip export archive.
	var lib_path := tmp_dir.path_join("libdemo.dylib")
	var ok_zip := tmp_dir.path_join("demo_signed.zip")
	var bad_zip := tmp_dir.path_join("demo_tampered.zip")
	var lf := FileAccess.open(lib_path, FileAccess.WRITE)
	lf.store_buffer(macho_adhoc)
	lf.close()

	var zp := ZIPPacker.new()
	_expect(zp.open(ok_zip) == OK, "created signed export test zip")
	zp.start_file("Demo.app/Contents/Frameworks/libdemo.dylib")
	zp.write_file(macho_resigned)
	zp.close_file()
	zp.close()

	var zp_bad := ZIPPacker.new()
	_expect(zp_bad.open(bad_zip) == OK, "created tampered export test zip")
	zp_bad.start_file("Demo.app/Contents/Frameworks/libdemo.dylib")
	zp_bad.write_file(bad_text)
	zp_bad.close_file()
	zp_bad.close()

	_expect(builder_cls.find_wrong_library_at(lib_path, ok_zip, 0) == "", "find_wrong_library_at accepts zip containing re-signed Mach-O .dylib")
	_expect(builder_cls.find_wrong_library_at(lib_path, bad_zip, 0) == bad_zip, "find_wrong_library_at rejects zip containing mutated-__TEXT Mach-O .dylib")

	# 6. End-to-end `find_wrong_library_at` against a loose exported .dylib beside a non-zip export.
	var loose_dir := tmp_dir.path_join("loose_export")
	DirAccess.make_dir_recursive_absolute(loose_dir)
	var loose_lib := loose_dir.path_join("libdemo.dylib")
	var loose_app := loose_dir.path_join("Demo.bin")
	var lo := FileAccess.open(loose_lib, FileAccess.WRITE)
	lo.store_buffer(macho_resigned)
	lo.close()
	_expect(builder_cls.find_wrong_library_at(lib_path, loose_app, 0) == "", "find_wrong_library_at accepts loose re-signed Mach-O .dylib")
	var lo_bad := FileAccess.open(loose_lib, FileAccess.WRITE)
	lo_bad.store_buffer(bad_text)
	lo_bad.close()
	_expect(builder_cls.find_wrong_library_at(lib_path, loose_app, 0) == loose_lib, "find_wrong_library_at rejects loose mutated-__TEXT Mach-O .dylib")

	DirAccess.remove_absolute(loose_lib)
	DirAccess.remove_absolute(loose_dir)
	DirAccess.remove_absolute(lib_path)
	DirAccess.remove_absolute(ok_zip)
	DirAccess.remove_absolute(bad_zip)


func _process(_delta: float) -> bool:
	quit(_exit_code)
	return true
