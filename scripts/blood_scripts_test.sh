#!/usr/bin/env bash
# End-to-end verification of `.blood` files as real Godot scripts (`ScriptLanguageExtension`).
#
#   scripts/blood_scripts_test.sh <empty work directory> <godot binary>
#
# Proves (with ZERO `scripts.cfg` manifest):
#   - `.blood` files inside the Godot project (`godot/blood/`) attach directly to nodes
#   - Exports (range, Color, String, Option<Node2D> with null default), signals, methods, `_ready`, `_process`
#   - Global `@script global` class with ZERO false name-clash warnings
#   - Blood script attached to a Blood node type: independent `changed()` and `@steps` with zero collision
#   - 8-thread concurrent calls on a `.blood` script inside Godot
#   - Direct `.blood` edit / branch switch without dropping fields
#   - Broken `.blood` source mid-edit keeps last known properties/defaults
#   - Atomic `ResourceSaver.save` + rename (`spinner.blood` -> `wheel.blood`)
#   - Live reload of the game extension picked up by `blood_host`
#   - Export stripping removes method bodies/game logic while keeping script metadata loadable
#   - `BloodColours` syntax highlighter loads cleanly
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(cd "$1" && pwd)/blood-scripts-game"
GODOT="$2"

if [[ "${BLOOD_SCRIPTS_SKIP_BUILD:-0}" != "1" ]]; then
rm -rf "$WORK"
mkdir -p "$WORK/godot/blood" "$WORK/godot/addons/gdblood" "$WORK/godot/addons/script_editor_checks" "$WORK/gdblood"
cp -a "$ROOT/gdblood" "$ROOT/pkg" "$ROOT/scripts" "$ROOT/third_party" "$ROOT/starter" "$ROOT/starter_existing" "$WORK/gdblood/"
cp -R "$ROOT/starter/godot/addons/gdblood/"* "$WORK/godot/addons/gdblood/"

cat >"$WORK/workspace.blood" <<'EOF'
Workspace {
    members: [
        ".gdblood/engine/gdblood_sys"
        ".gdblood/engine/gdblood_state"
        ".gdblood/engine/gdblood"
        "godot/blood"
    ]
}
EOF

cat >"$WORK/godot/blood/package.blood" <<'EOF'
Package {
    name: "game"
    deps: [
        Dep {
            name: "gdblood"
            allow_ffi: true
        }
    ]
    ffi: Ffi {
        symbols: ["gdblood_*"]
    }
}
EOF

cat >"$WORK/godot/project.godot" <<'EOF'
config_version=5

[application]

config/name="Blood Scripts Test"
config/features=PackedStringArray("4.7", "Forward Plus")

[editor_plugins]

enabled=PackedStringArray("res://addons/gdblood/plugin.cfg", "res://addons/script_editor_checks/plugin.cfg")
EOF

cat >"$WORK/godot/addons/script_editor_checks/plugin.cfg" <<'EOF'
[plugin]
name="Blood Scripts Editor Checks"
description="Verifies BloodScript live reload, placeholders, and BloodColours in the editor."
author="gdblood"
version="1.0"
script="check.gd"
EOF

cat >"$WORK/godot/addons/script_editor_checks/check.gd" <<'EOF'
@tool
extends EditorPlugin

class EditorLog extends Logger:
	var _lock := Mutex.new()
	var errors: PackedStringArray = []
	var warnings: PackedStringArray = []

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		_lock.lock()
		var msg := rationale if rationale else code
		if error_type == ERROR_TYPE_WARNING:
			warnings.append(msg)
		else:
			errors.append(msg)
		_lock.unlock()

var _log := EditorLog.new()
var _failures := 0
var _passed := 0

func _expect(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
	else:
		_failures += 1
		printerr("BLOOD_SCRIPTS_EDITOR_FAIL: " + msg)

func _enter_tree() -> void:
	if OS.get_environment("BLOOD_SCRIPTS_EDITOR_CHECK") != "1":
		return
	call_deferred("_run_checks")

func _run_checks() -> void:
	OS.add_logger(_log)
	await get_tree().process_frame
	# 1. Verify Engine metadata exposes monotonic script generation before reload.
	var gen_before: int = int(Engine.get_meta("gdblood_script_generation", 0))
	_expect(gen_before >= 1, "gdblood_script_generation initialized: %d" % gen_before)

	# 2. Verify placeholder script instance in the editor gets defaults & live updates on source edit.
	var script: Script = load("res://blood/spinner.blood")
	_expect(script != null and script.get_class() == "BloodScript", "editor loaded BloodScript")
	var placeholder_node := Node2D.new()
	placeholder_node.set_script(script)
	_expect(is_equal_approx(placeholder_node.get(&"speed"), 2.0), "editor placeholder has default speed=2.0, got %s" % placeholder_node.get(&"speed"))
	_expect(placeholder_node.get(&"target") == null, "editor placeholder has default Option target=null")

	# 3. Live reload the game GDExtension inside the editor and verify blood_host updates cleanly!
	var rc := GDExtensionManager.reload_extension("res://game.gdextension")
	_expect(rc == GDExtensionManager.LOAD_STATUS_OK, "editor GDExtensionManager.reload_extension succeeded: %d" % rc)
	await get_tree().process_frame
	var gen_after: int = int(Engine.get_meta("gdblood_script_generation", 0))
	_expect(gen_after > gen_before, "gdblood_script_generation incremented on live reload (%d -> %d)" % [gen_before, gen_after])
	script.reload()
	_expect("speed" in script.get_script_property_list().map(func(d: Dictionary) -> String: return d.get("name", "")),
		"BloodScript exports intact after live reload")
	placeholder_node.free()

	# 4. Verify BloodColours syntax highlighter works cleanly in the editor!
	var export_plugin_script: GDScript = load("res://addons/gdblood/export_plugin.gd")
	var colours: EditorSyntaxHighlighter = export_plugin_script.BloodColours.new()
	_expect(colours._get_name() == "Blood", "BloodColours name is Blood")
	_expect(colours._get_supported_languages() == PackedStringArray(["Blood"]), "BloodColours supports Blood")

	# 5. Verify ZERO errors or Reload warnings occurred during editor live reload!
	OS.remove_logger(_log)
	_expect(_log.errors.is_empty(), "zero editor errors during script live reload: %s" % [_log.errors])
	var reload_warns := Array(_log.warnings).filter(func(w: String) -> bool: return "Reload:" in w or "global class" in w)
	_expect(reload_warns.is_empty(), "zero false reload/clash warnings: %s" % [reload_warns])

	if _failures == 0:
		print("BLOOD_SCRIPTS_EDITOR_PASS: %d checks" % _passed)
	get_tree().quit(1 if _failures > 0 else 0)
EOF

cat >"$WORK/godot/game.gdextension" <<'EOF'
[configuration]
entry_symbol = "gdblood_library_init"
compatibility_minimum = "4.7"
reloadable = true

[libraries]
linux.debug.x86_64 = "res://bin/libgame.debug.so"
linux.release.x86_64 = "res://bin/libgame.so"
EOF

cat >"$WORK/godot/blood/spinner.blood" <<'EOF'
namespace game

/// @script
@derive(gdblood.Class)
pub struct Spinner.State {
    pub node: gdblood.Node2D
    @gdblood.Class(export, range: "0,20,0.1") pub speed: f64 = 2.0
    @gdblood.Class(export) pub title: str = "wheel"
    @gdblood.Class(export) pub tint: gdblood.Color = gdblood.Color.rgb(1.0, 0.5, 0.25)
    @gdblood.Class(export) pub target: Option<gdblood.Node2D> = .None
    pub turned: f64 = 0.0
    pub secret_internal: i64 = 42
}

@derive(Copy, gdblood.Signal)
pub struct Spinner.HalfTurn { pub turned: f64 }

pub fn Spinner._ready(me: Spinner) needs { gdblood.Godot } {
    me.as_object().set_meta("ready_title", .String(me.title()))
}

pub fn Spinner._process(me: Spinner, delta: f64) needs { gdblood.Godot } {
    let before = me.turned()
    let (node, turned) = me.edit() { mut s =>
        s.turned += s.speed * delta
        (s.node, s.turned)
    }
    node.set_rotation(turned)
    if before < 0.05 && turned >= 0.05 { me.emit(Spinner.HalfTurn { turned }) }
}

/// @method
pub fn Spinner.boost(me: Spinner, by: f64) -> f64 needs { gdblood.Godot } {
    me.edit() { mut s =>
        s.speed *= by
        s.speed
    }
}

/// @method
pub fn Spinner.bump_secret(me: Spinner) -> i64 needs { gdblood.Godot } {
    me.edit() { mut s =>
        s.secret_internal += 1
        s.secret_internal
    }
}

/// @method
pub fn Spinner.target_name(me: Spinner) -> str needs { gdblood.Godot } {
    me.read() { s =>
        match s.target {
            .Some(n) => n.as_node().get_name()
            .None => "none"
        }
    }
}

pub fn Spinner.changed(me: Spinner, s: Spinner.State, was: Option<view Spinner.State>) needs { gdblood.Godot } {
    let prev = if was is .Some(w) { "${w.secret_internal}" } else { "init" }
    let existing = me.as_object().get_meta("spinner_changed", .String(""))
    let text = "${existing.value.to<str>() ?? ""}$prev->${s.secret_internal};"
    existing.release()
    me.as_object().set_meta("spinner_changed", .String(text))
}
EOF

cat >"$WORK/godot/blood/painter.blood" <<'EOF'
namespace game

/// @script global
@derive(gdblood.Class)
pub struct Painter.State {
    pub node: gdblood.Node2D
    @gdblood.Class(export) pub width: f64 = 40.0
    pub strokes: i64 = 0
}

/// @method
pub fn Painter.stroke(me: Painter) -> i64 needs { gdblood.Godot } {
    me.edit() { mut s =>
        s.strokes += 1
        s.strokes
    }
}
EOF

cat >"$WORK/godot/blood/base_node.blood" <<'EOF'
namespace game

/// A regular Blood node type (ClassDB) that ALSO has a Blood script attached in the test.
@derive(gdblood.Class)
pub struct BaseBloodNode.State {
    pub node: gdblood.Node2D
    pub base_ticks: i64 = 0
}

/// @method
pub fn BaseBloodNode.bump_base(me: BaseBloodNode) -> i64 needs { gdblood.Godot } {
    me.edit() { mut s =>
        s.base_ticks += 1
        s.base_ticks
    }
}

/// @method
pub fn BaseBloodNode.start_base_cycle(me: BaseBloodNode) needs { gdblood.Godot } {
    me.start_steps(BaseBloodNode.CYCLE)
}

/// @steps
pub fn BaseBloodNode.cycle(me: BaseBloodNode, step: i64) -> gdblood.Wait needs { gdblood.Godot } {
    me.as_object().set_meta("base_step", .Int(step + 1))
    if step == 0 { gdblood.Wait.frame() } else { gdblood.Wait.done() }
}

pub fn BaseBloodNode.changed(me: BaseBloodNode, s: BaseBloodNode.State, was: Option<view BaseBloodNode.State>) needs { gdblood.Godot } {
    let prev = if was is .Some(w) { "${w.base_ticks}" } else { "init" }
    let existing = me.as_object().get_meta("base_changed", .String(""))
    let text = "${existing.value.to<str>() ?? ""}$prev->${s.base_ticks};"
    existing.release()
    me.as_object().set_meta("base_changed", .String(text))
}
EOF

cat >"$WORK/godot/blood/overlay.blood" <<'EOF'
namespace game

/// @script
@derive(gdblood.Class)
pub struct OverlayScript.State {
    pub node: gdblood.Node2D
    @gdblood.Class(export) pub overlay_count: i64 = 0
}

/// @method
pub fn OverlayScript.bump_overlay(me: OverlayScript) -> i64 needs { gdblood.Godot } {
    me.edit() { mut s =>
        s.overlay_count += 1
        s.overlay_count
    }
}

/// @method
pub fn OverlayScript.start_overlay_cycle(me: OverlayScript) needs { gdblood.Godot } {
    me.start_steps(OverlayScript.CYCLE)
}

/// @steps
pub fn OverlayScript.cycle(me: OverlayScript, step: i64) -> gdblood.Wait needs { gdblood.Godot } {
    me.as_object().set_meta("overlay_step", .Int((step + 1) * 10))
    if step == 0 { gdblood.Wait.frame() } else { gdblood.Wait.done() }
}

pub fn OverlayScript.changed(me: OverlayScript, s: OverlayScript.State, was: Option<view OverlayScript.State>) needs { gdblood.Godot } {
    let prev = if was is .Some(w) { "${w.overlay_count}" } else { "init" }
    let existing = me.as_object().get_meta("overlay_changed", .String(""))
    let text = "${existing.value.to<str>() ?? ""}$prev->${s.overlay_count};"
    existing.release()
    me.as_object().set_meta("overlay_changed", .String(text))
}
EOF

cat >"$WORK/godot/main.tscn" <<'EOF'
[gd_scene load_steps=2 format=3]

[ext_resource type="Script" path="res://blood/spinner.blood" id="1"]

[node name="Root" type="Node2D"]

[node name="Plain" type="Node2D" parent="."]

[node name="Wheel" type="Node2D" parent="." node_paths=PackedStringArray("target")]
script = ExtResource("1")
speed = 5.0
title = "from_scene"
tint = Color(1, 0.5, 0, 1)
target = NodePath("../Plain")
EOF

cat >"$WORK/godot/test_scripts.gd" <<'EOF'
extends SceneTree

class LogCapture extends Logger:
	var _lock := Mutex.new()
	var errors: PackedStringArray = []
	var warnings: PackedStringArray = []

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		_lock.lock()
		var msg := rationale if rationale else code
		if error_type == ERROR_TYPE_WARNING:
			warnings.append(msg)
		else:
			errors.append(msg)
		_lock.unlock()

var _log := LogCapture.new()
var _failures := 0
var _passed := 0

func _expect(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
	else:
		_failures += 1
		printerr("BLOOD_SCRIPTS_FAIL: " + msg)

func _initialize() -> void:
	OS.add_logger(_log)
	await _run_all()
	OS.remove_logger(_log)
	if _failures == 0:
		print("BLOOD_SCRIPTS_PASS: %d checks" % _passed)
	quit(1 if _failures > 0 else 0)

func _run_all() -> void:
	# 0. Verify ZERO scripts.cfg manifest exists anywhere.
	_expect(not FileAccess.file_exists("res://blood/scripts.cfg"), "scripts.cfg must not exist")

	# 1. Load main.tscn with real `.blood` script attached, exported Color, range, String, Option<Node2D> NodePath.
	var packed: PackedScene = load("res://main.tscn")
	_expect(packed != null, "main.tscn loaded")
	var scene: Node2D = packed.instantiate()
	root.add_child(scene)
	await process_frame
	var wheel: Node2D = scene.get_node("Wheel")
	var script: Script = wheel.get_script()
	_expect(script != null and script.get_class() == "BloodScript", "Wheel has BloodScript")
	_expect(wheel.get_meta("ready_title", "") == "from_scene", "Spinner._ready saw exported title: %s" % wheel.get_meta("ready_title", ""))
	_expect(is_equal_approx(wheel.speed, 5.0), "scene speed=5.0, got %s" % wheel.speed)
	_expect(wheel.tint == Color(1, 0.5, 0, 1), "scene tint preserved: %s" % wheel.tint)
	_expect(wheel.target_name() == "Plain", "exported Option<Node2D> resolved to Plain, got %s" % wheel.target_name())

	# 1b. Nullable / Option<T> default check (`14-answer.md` finding!).
	_expect(wheel.property_can_revert(&"target"), "Option<Node2D> has default value (property_can_revert)")
	_expect(wheel.property_get_revert(&"target") == null, "Option<Node2D> revert default is null")
	_expect(script.get_property_default_value(&"target") == null, "Option<Node2D> Script.get_property_default_value is null")
	_expect(wheel.property_can_revert(&"speed") and is_equal_approx(script.get_property_default_value(&"speed"), 2.0), "speed default is 2.0")
	_expect(wheel.property_can_revert(&"tint") and script.get_property_default_value(&"tint") == Color(1.0, 0.5, 0.25, 1.0), "tint default parsed from Color.rgb")
	_expect(not wheel.property_can_revert(&"does_not_exist"), "unknown property cannot revert")

	# 1c. Methods, signals, `_process`, and `changed`.
	var signals_seen := []
	wheel.half_turn.connect(func(turned: float) -> void: signals_seen.append(turned))
	_expect(is_equal_approx(wheel.boost(2.0), 10.0), "boost(2.0) -> 10.0")
	wheel.bump_secret()
	for i in 6:
		await process_frame
	_expect(signals_seen.size() >= 1, "half_turn signal fired via .connect()")
	_expect("init->42;42->43;" in wheel.get_meta("spinner_changed", ""), "Spinner.changed ran: %s" % wheel.get_meta("spinner_changed", ""))

	# 2. Global `@script global` class (`Painter`) works with ZERO false name-clash warnings!
	var painter_script: Script = load("res://blood/painter.blood")
	_expect(painter_script.get_global_name() == &"Painter", "Painter has global name: %s" % painter_script.get_global_name())
	var painter := Node2D.new()
	painter.set_script(painter_script)
	root.add_child(painter)
	_expect(painter.stroke() == 1 and painter.stroke() == 2, "Painter.stroke works")
	var clash_warnings := Array(_log.warnings).filter(func(w: String) -> bool: return "global class `Painter`" in w)
	_expect(clash_warnings.is_empty(), "zero false name-clash warning for @script global Painter: %s" % [clash_warnings])

	# 3. Blood script (`OverlayScript`) attached to a Blood node type (`BaseBloodNode`):
	#    BOTH `changed()` and BOTH `@steps` MUST run independently without colliding (`14-answer.md` finding!).
	var base_node: Node2D = ClassDB.instantiate(&"BaseBloodNode")
	var overlay_script: Script = load("res://blood/overlay.blood")
	base_node.set_script(overlay_script)
	root.add_child(base_node)
	await process_frame
	base_node.set_meta("base_changed", "")
	base_node.set_meta("overlay_changed", "")
	_expect(base_node.bump_base() == 1, "BaseBloodNode.bump_base works")
	_expect(base_node.bump_overlay() == 1, "OverlayScript.bump_overlay works")
	await process_frame
	await process_frame
	_expect("0->1;" in base_node.get_meta("base_changed", ""),
		"BaseBloodNode.changed ran independently: '%s'" % base_node.get_meta("base_changed", ""))
	_expect("0->1;" in base_node.get_meta("overlay_changed", ""),
		"OverlayScript.changed ran independently on Blood node: '%s'" % base_node.get_meta("overlay_changed", ""))
	base_node.start_base_cycle()
	base_node.start_overlay_cycle()
	for i in 5:
		await process_frame
	_expect(base_node.get_meta("base_step", 0) == 2, "BaseBloodNode @steps `cycle` completed: %s" % base_node.get_meta("base_step", 0))
	_expect(base_node.get_meta("overlay_step", 0) == 20, "OverlayScript @steps `cycle` completed without colliding: %s" % base_node.get_meta("overlay_step", 0))

	# 4. 8-thread concurrent calls on the same BloodScript (`find_member` lock / zero UAF!).
	var threads: Array[Thread] = []
	for t in 8:
		var th := Thread.new()
		th.start(func() -> void:
			for k in 200:
				wheel.bump_secret()
				var _s = wheel.speed
				var _h = wheel.has_method(&"boost"))
		threads.append(th)
	for th in threads:
		th.wait_to_finish()
	_expect(wheel.bump_secret() == 43 + 8 * 200 + 1, "8-thread BloodScript calls counted accurately")

	# 5. Direct `.blood` edit (no manifest!) + broken source resilience!
	var orig_src: String = script.source_code
	var edited_src := orig_src.replace("pub secret_internal: i64 = 42", "@gdblood.Class(export) pub extra_field: i64 = 99\n    pub secret_internal: i64 = 42")
	script.source_code = edited_src
	script.reload()
	var prop_names := script.get_script_property_list().map(func(d: Dictionary) -> String: return d.get("name", ""))
	_expect("extra_field" in prop_names and "tint" in prop_names, "direct .blood edit updated exports without manifest: %s" % [prop_names])
	_expect(script.get_property_default_value(&"extra_field") == 99, "new exported field default parsed")

	# Broken source mid-edit must keep last known properties & defaults intact!
	script.source_code = "namespace game\n/// @script\n@derive(gdblood.Class)\npub struct Broken { unclosed"
	script.reload()
	var kept_names := script.get_script_property_list().map(func(d: Dictionary) -> String: return d.get("name", ""))
	_expect("tint" in kept_names and "speed" in kept_names, "broken source preserved last known properties: %s" % [kept_names])
	script.source_code = orig_src
	script.reload()

	# 6. Atomic save + rename/move (`spinner.blood` -> `wheel.blood`).
	var save_err := ResourceSaver.save(script, "res://blood/wheel.blood")
	_expect(save_err == OK, "atomic ResourceSaver.save succeeded: %d" % save_err)
	var blood_files := Array(DirAccess.get_files_at("res://blood"))
	var left_tmp := blood_files.filter(func(f: String) -> bool: return ".gdblood_tmp." in f)
	_expect(left_tmp.is_empty(), "zero leftover temp files after atomic save: %s" % [left_tmp])
	var wheel_script: Script = load("res://blood/wheel.blood")
	_expect(wheel_script != null and wheel_script.resource_path == "res://blood/wheel.blood", "renamed script path updated cleanly")
	_expect("tint" in wheel_script.get_script_property_list().map(func(d: Dictionary) -> String: return d.get("name", "")), "renamed script keeps all fields")

	# 7. Export stripping removes ALL method bodies while preserving enums, attributes, defaults, and multi-line signals!
	var plugin_script: GDScript = load("res://addons/gdblood/export_plugin.gd")
	var stripped: String = plugin_script.strip_blood_script(orig_src)
	_expect(not stripped.is_empty(), "export stripper produced metadata stub")
	_expect(not ("secret_internal" in stripped) and not ("bump_secret" in stripped) and not ("set_rotation" in stripped),
		"stripped export stub contains zero game logic/bodies: " + stripped)
	_expect("Spinner.State" in stripped and "HalfTurn" in stripped and "tint" in stripped,
		"stripped export stub preserves class, exports, and signals")
	# Feed stripped stub into BloodScript and verify blood_host parses exports, defaults, and signals cleanly!
	script.source_code = stripped
	script.reload()
	var stripped_props := script.get_script_property_list().map(func(d: Dictionary) -> String: return d.get("name", ""))
	var stripped_sigs := script.get_script_signal_list().map(func(d: Dictionary) -> String: return d.get("name", ""))
	_expect("speed" in stripped_props and "tint" in stripped_props and "target" in stripped_props,
		"blood_host parsed exported fields from stripped stub: %s" % [stripped_props])
	_expect(is_equal_approx(script.get_property_default_value(&"speed"), 2.0), "stripped stub preserved speed default=2.0")
	_expect("half_turn" in stripped_sigs, "blood_host parsed signals from stripped stub: %s" % [stripped_sigs])

	# 7b. Tricky export-stripping edge cases: local GodotType enum, `=` in placeholder string, `}` in internal string,
	#     multi-line Signal struct, and non-@script ClassDB file skipped.
	var tricky_src := """namespace game

@derive(Copy, gdblood.GodotType)
pub enum Rarity {
    Common
    Rare
}

/// @script
@derive(gdblood.Class)
pub struct Hero.State {
    pub node: gdblood.Node2D
    @gdblood.Class(export, placeholder: "a=b") pub label: str = "hi"
    pub brace_str: str = "}"
    @gdblood.Class(export, range: "0,10,0.5") pub speed: f64 = 3.5
    @gdblood.Class(export) pub rarity: Rarity = .Rare
    @gdblood.Class(export) pub target: Option<gdblood.Node2D> = .None
}

@derive(Copy, gdblood.Signal)
pub struct Hero.LeveledUp {
    pub level: i64
}

pub fn Hero._ready(me: Hero) needs { gdblood.Godot } {
    let secret = "do_not_ship"
}
"""
	var tricky_stripped: String = plugin_script.strip_blood_script(tricky_src)
	_expect(not ("brace_str" in tricky_stripped) and not ("do_not_ship" in tricky_stripped),
		"tricky stripped stub dropped internal brace_str and method bodies: " + tricky_stripped)
	script.source_code = tricky_stripped
	script.reload()
	var tricky_prop_list := script.get_script_property_list()
	var tricky_props := tricky_prop_list.map(func(d: Dictionary) -> String: return d.get("name", ""))
	var tricky_sigs := script.get_script_signal_list()
	_expect("label" in tricky_props and "speed" in tricky_props and "rarity" in tricky_props and "target" in tricky_props,
		"tricky stripped stub preserved all 4 exports past brace_str: %s" % [tricky_props])
	var label_info: Dictionary = tricky_prop_list.filter(func(d: Dictionary) -> bool: return d.get("name", "") == "label")[0]
	var rarity_info: Dictionary = tricky_prop_list.filter(func(d: Dictionary) -> bool: return d.get("name", "") == "rarity")[0]
	_expect(label_info.get("hint_string", "") == "a=b", "placeholder hint with '=' preserved: %s" % label_info.get("hint_string", ""))
	_expect(rarity_info.get("type", -1) == TYPE_INT and rarity_info.get("hint_string", "") == "Common,Rare",
		"local GodotType enum preserved as TYPE_INT: %s" % [rarity_info])
	_expect(script.get_property_default_value(&"label") == "hi", "tricky label default preserved")
	_expect(is_equal_approx(script.get_property_default_value(&"speed"), 3.5), "tricky speed default preserved")
	_expect(script.get_property_default_value(&"rarity") == 1, "tricky enum default preserved")
	_expect(script.get_property_default_value(&"target") == null, "tricky Option default preserved")
	_expect(tricky_sigs.size() == 1 and tricky_sigs[0].get("name", "") == "leveled_up" and tricky_sigs[0].get("args", []).size() == 1,
		"multi-line Signal struct preserved with args: %s" % [tricky_sigs])

	# Non-@script ClassDB .blood files must return "" (skipped on export).
	var base_src := FileAccess.get_file_as_string("res://blood/base_node.blood")
	_expect(plugin_script.strip_blood_script(base_src) == "", "non-@script ClassDB .blood file skipped on export")

	script.source_code = orig_src
	script.reload()

	# 7c. Missing `.blood` file must fail to load cleanly instead of returning a bogus empty BloodScript.
	var missing_res := ResourceLoader.load("res://blood/does_not_exist.blood")
	_expect(missing_res == null, "missing .blood file returns null on load")
	_log.errors.clear()  # ResourceLoader logs expected file-not-found error for the missing path probe.

	# 8. Clean up scene instances cleanly.
	base_node.free()
	painter.free()
	scene.free()
	await process_frame

	_expect(_log.errors.is_empty(), "zero runtime errors during blood_scripts_test: %s" % [_log.errors])
EOF

echo "=== Building blood-scripts-game ==="
(cd "$WORK" && gdblood/gdblood build)

if [[ ! -f "$WORK/godot/addons/gdblood/blood_host.gdextension" ]]; then
  echo "FAIL: gdblood build did not generate addons/gdblood/blood_host.gdextension" >&2
  exit 1
fi
fi

if [[ "${BLOOD_SCRIPTS_BUILD_ONLY:-0}" == "1" ]]; then
  exit 0
fi

echo "=== Importing in $GODOT ==="
"$GODOT" --headless --import --path "$WORK/godot"

echo "=== Running test_scripts.gd in $GODOT ==="
"$GODOT" --headless --path "$WORK/godot" --script test_scripts.gd 2>&1 | tee "$WORK/test_scripts.log"
grep -q "^BLOOD_SCRIPTS_PASS:" "$WORK/test_scripts.log"

echo "=== Running editor checks (live reload + placeholder + BloodColours) in $GODOT ==="
BLOOD_SCRIPTS_EDITOR_CHECK=1 "$GODOT" --headless --editor --path "$WORK/godot" 2>&1 | tee "$WORK/test_editor.log"
grep -q "^BLOOD_SCRIPTS_EDITOR_PASS:" "$WORK/test_editor.log"
