extends SceneTree
## Standalone Godot SceneTree test verifying bit-for-bit parity between `addons/gdblood/source_hash.gd`
## and `pkg/gdblood_cli/source_hash.blood` (`gdblood library hash`), plus `.made-from` check codes and
## `BuildPanel.install_guide` across Windows, macOS, and Linux.
##
## Usage:
##   godot --headless --script scripts/source_hash_parity_test.gd -- <gdblood_root> <cases_json>

var _failures := 0
var _passed := 0
var _exit_code := 1


func _expect(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
	else:
		_failures += 1
		printerr("SOURCE_HASH_PARITY_FAIL: " + msg)


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 2:
		printerr("Usage: -- <gdblood_root> <cases_json>")
		quit(2)
		return
	var gdblood_root := args[0]
	var cases_path := args[1]
	var source_hash_script: GDScript = load(gdblood_root.path_join("starter/godot/addons/gdblood/source_hash.gd"))
	var build_panel_script: GDScript = load(gdblood_root.path_join("starter/godot/addons/gdblood/build_panel.gd"))
	_expect(source_hash_script != null and source_hash_script.can_instantiate(), "loaded source_hash.gd")
	_expect(build_panel_script != null and build_panel_script.can_instantiate(), "loaded build_panel.gd")
	if _failures > 0:
		quit(1)
		return

	var raw := FileAccess.get_file_as_string(cases_path)
	var cases: Variant = JSON.parse_string(raw)
	_expect(cases is Dictionary, "parsed cases JSON")
	if not (cases is Dictionary):
		quit(1)
		return

	# 1. Bit-for-bit hash parity against Blood `gdblood library hash` on every test workspace.
	for entry: Dictionary in cases.get("hashes", []):
		var name: String = entry["name"]
		var ws: String = entry["workspace"]
		var gb: String = entry["gdblood"]
		var expected: String = entry["expected"]
		var t0 := Time.get_ticks_msec()
		var actual: String = source_hash_script.hash_source(ws, gb)
		var elapsed := Time.get_ticks_msec() - t0
		_expect(actual == expected, "hash parity for %s: got %s expected %s" % [name, actual, expected])
		print("  parity %-28s %s (%d ms)" % [name, "OK" if actual == expected else "MISMATCH", elapsed])

	# 2. `.made-from` check_library scenarios (fresh, edited source, missing .made-from, tampered binary,
	#    wrong Blood version, missing library, custom BLOOD_CC, unverifiable workspace).
	for entry: Dictionary in cases.get("checks", []):
		var name: String = entry["name"]
		var res: Dictionary = source_hash_script.check_library(entry["workspace"], entry["gdblood"], entry["library"], entry["kind"])
		var expected_code: int = int(entry["expected_code"])
		_expect(res["code"] == expected_code, "check_library %s: got code %d (%s), expected %d" % [name, res["code"], res["reason"], expected_code])

	# 3. `read_wanted_blood` reads `library_source.blood` dynamically.
	_expect(source_hash_script.read_wanted_blood(gdblood_root) == str(cases.get("wanted_blood", "0.0.30")), "read_wanted_blood matches Blood source")

	# 4. `BuildPanel.install_guide` covers Windows, macOS, and Linux with our one-step GDBlood installers pinned to the release tag.
	var expected_tag: String = build_panel_script.DEFAULT_RELEASE_TAG
	for os_name: String in ["windows", "macos", "linux"]:
		var guide: Dictionary = build_panel_script.install_guide(os_name, "0.0.30")
		var steps := str(guide.get("steps", ""))
		var cmd := str(guide.get("command", "")).strip_edges()
		_expect(steps.contains("https://github.com/mrkordell/gdblood/releases/latest"), "install_guide(%s) includes releases URL" % os_name)
		var expected_installer := "https://raw.githubusercontent.com/mrkordell/gdblood/%s/scripts/install.ps1" % expected_tag if os_name == "windows" else "https://raw.githubusercontent.com/mrkordell/gdblood/%s/scripts/install.sh" % expected_tag
		_expect(cmd.contains(expected_installer), "install_guide(%s) uses pinned GDBlood one-step installer (%s), got: %s" % [os_name, expected_installer, cmd])
		_expect(not cmd.contains("/dev/scripts/"), "install_guide(%s) does not point at mutable dev branch" % os_name)
		_expect(not cmd.contains("anomalyco/blood/HEAD"), "install_guide(%s) does not use unpinned anomalyco/blood/HEAD" % os_name)

	if _failures == 0:
		print("SOURCE_HASH_PARITY_PASS: %d checks" % _passed)
		_exit_code = 0
	quit(_exit_code)


func _process(_delta: float) -> bool:
	quit(_exit_code)
	return true
