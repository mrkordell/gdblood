#!/usr/bin/env python3
"""End-to-end tests for v0.8.0 Track 3:
  1. `gdblood game run --trace` & `gdblood game compare --trace` (with `--set` counterfactual,
     `--with <commit>`, `--with <saved-dir>`, uninstrumented baseline, missing `.trace.json`,
     `--lto full`, and zero direct `gdblood_state` dep in the game package).
  2. Unified Moments: `/// @save_state`, lightweight `command_history` under `--quiet` and
     `--ui-only`, enriched F9 Pin JSON (`scene`, `seed`, `frame`, `camera`, `save_path`,
     `commands`), `play pins --to-test` & `--from-file` & `pins --clear` (`*.save` cleanup),
     and safe warm-restart `play reload` / `play reload --replay` + compile-error preservation.

Usage: python3 scripts/moments_trace_test.py WORK_FOLDER
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORK = Path(sys.argv[1]).resolve()
GDBLOOD = ROOT / "gdblood"


def run_cmd(args: list[str], cwd: Path, check: bool = True, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    merged_env = os.environ.copy()
    if env:
        merged_env.update(env)
    proc = subprocess.run(args, cwd=cwd, capture_output=True, text=True, env=merged_env)
    if check and proc.returncode != 0:
        raise AssertionError(
            f"Command failed ({proc.returncode}): {' '.join(args)}\n"
            f"--- stdout ---\n{proc.stdout}\n--- stderr ---\n{proc.stderr}"
        )
    return proc


def run_git(args: list[str], cwd: Path) -> None:
    run_cmd(["git", *args], cwd=cwd, check=True)


# ---------------------------------------------------------------------------
# Part 1: `game run --trace`, `game compare --trace` (`--set` & `--with`), `--lto`
# ---------------------------------------------------------------------------

RULES_V1_UNINSTRUMENTED = """namespace sim_rules

@derive(std.Json, Eq)
pub struct SimConfig {
    pub ticks: i64 = 3
    pub aggression: f64 = 0.8
}

@derive(std.Json, Eq)
pub struct SimResult {
    pub final_choice: str
    pub advance_count: i64
}

/// @command
pub fn simulate(cfg: SimConfig) -> SimResult {
    let adv: i64 = 0
    let last = "hold"
    for t in 1..=cfg.ticks {
        let score = cfg.aggression * 10.0 - t.to_f64()
        last = if score >= 5.0 { "advance" } else { "hold" }
        if last == "advance" { adv += 1 }
    }
    SimResult { final_choice: last, advance_count: adv }
}
"""

RULES_V2_TRACED = """namespace sim_rules

@derive(std.Json, Eq)
pub struct SimConfig {
    pub ticks: i64 = 3
    pub aggression: f64 = 0.8
}

@derive(std.Json, Eq)
pub struct SimResult {
    pub final_choice: str
    pub advance_count: i64
}

/// @command
pub fn simulate(cfg: SimConfig) -> SimResult needs { gdblood_state.Trace } {
    let adv: i64 = 0
    let last = "hold"
    for t in 1..=cfg.ticks {
        let adv_score = cfg.aggression * 10.0 - t.to_f64()
        let hold_score = 5.0
        last = if adv_score >= hold_score { "advance" } else { "hold" }
        if last == "advance" { adv += 1 }
        gdblood_state.Trace.record_with() {
            gdblood_state.DecisionTrace {
                tick: t
                actor: 7
                tag: "ai"
                seen: "tick=$t,aggr=${cfg.aggression}"
                options: [
                    gdblood_state.TraceOption { name: "advance", score: adv_score, note: "push" }
                    gdblood_state.TraceOption { name: "hold", score: hold_score, note: "defend" }
                ]
                choice: last.clone()
                reason: if adv_score >= hold_score { "score>=5" } else { "score<5" }
            }
        }
    }
    SimResult { final_choice: last, advance_count: adv }
}
"""

RULES_V3_DIVERGED = RULES_V2_TRACED.replace("let hold_score = 5.0", "let hold_score = 6.5")


def test_game_trace_and_lto() -> None:
    print("[1/2] Testing game run/compare --trace and --lto ...")
    game_dir = WORK / "trace_game"
    if game_dir.exists():
        shutil.rmtree(game_dir)
    run_cmd([str(GDBLOOD), "new", str(game_dir)], cwd=ROOT)

    # Add a separate pure-rules package `sim_rules` (depends on `gdblood_state`), while `trace_game`
    # depends ONLY on `gdblood` + `sim_rules` (NOT `gdblood_state`) to verify zero direct dep requirement!
    (game_dir / "sim_rules").mkdir(parents=True, exist_ok=True)
    (game_dir / "sim_rules/package.blood").write_text(
        'Package {\n    name: "sim_rules"\n    deps: [Dep { name: "gdblood_state" }]\n}\n'
    )
    ws_path = game_dir / "workspace.blood"
    ws_text = ws_path.read_text()
    ws_path.write_text(ws_text.replace('"trace_game"', '"trace_game"\n        "sim_rules"'))
    game_pkg_path = game_dir / "trace_game/package.blood"
    game_pkg = game_pkg_path.read_text()
    assert "deps: [" in game_pkg
    game_pkg_path.write_text(game_pkg.replace("deps: [", 'deps: [\n        Dep { name: "sim_rules" }'))
    game_pkg = game_pkg_path.read_text()
    assert 'name: "sim_rules"' in game_pkg
    assert "gdblood_state" not in game_pkg, f"expected trace_game not to depend on gdblood_state directly:\n{game_pkg}"

    # Initialize git repo for commit-to-commit comparisons.
    run_git(["init", "-q"], cwd=game_dir)
    run_git(["config", "user.email", "test@example.com"], cwd=game_dir)
    run_git(["config", "user.name", "Test User"], cwd=game_dir)

    cfg_path = game_dir / "cfg.json"
    cfg_path.write_text('{"ticks": 3, "aggression": 0.8}\n')

    # Commit 1: uninstrumented rule (predates Trace).
    rules_file = game_dir / "sim_rules/sim.blood"
    rules_file.write_text(RULES_V1_UNINSTRUMENTED)
    run_git(["add", "."], cwd=game_dir)
    run_git(["commit", "-q", "-m", "v1 uninstrumented"], cwd=game_dir)

    # Commit 2: instrumented with `needs { gdblood_state.Trace }`.
    rules_file.write_text(RULES_V2_TRACED)
    run_git(["add", "."], cwd=game_dir)
    run_git(["commit", "-q", "-m", "v2 traced"], cwd=game_dir)

    # 1a. `game run --trace --out saved_with_trace --json`
    saved_with_trace = game_dir / "saved_with_trace"
    res_run = run_cmd(
        [str(GDBLOOD), "game", "run", "simulate", str(cfg_path), "--trace", "--out", str(saved_with_trace), "--json"],
        cwd=game_dir,
    )
    run_json = json.loads(res_run.stdout)
    assert run_json["ok"] is True, run_json
    run_entry = run_json["runs"][0]
    assert run_entry["trace_count"] == 3, run_entry
    assert run_entry["trace_truncated"] is False, run_entry
    trace_file = saved_with_trace / "cfg.simulate.trace.json"
    assert trace_file.exists(), f"missing {trace_file}"
    trace_items = json.loads(trace_file.read_text())
    assert isinstance(trace_items, list) and len(trace_items) == 3, trace_items
    assert trace_items[0]["tick"] == 1 and trace_items[0]["choice"] == "advance"
    assert trace_items[2]["tick"] == 3 and trace_items[2]["choice"] == "advance"

    # 1b. `--lto full` builds and runs cleanly; invalid `--lto` exits 2.
    res_lto = run_cmd(
        [str(GDBLOOD), "game", "run", "simulate", str(cfg_path), "--lto", "full", "--json"],
        cwd=game_dir,
    )
    assert json.loads(res_lto.stdout)["ok"] is True
    res_bad_lto = run_cmd(
        [str(GDBLOOD), "game", "run", "simulate", str(cfg_path), "--lto", "bogus"],
        cwd=game_dir,
        check=False,
    )
    assert res_bad_lto.returncode == 2, f"expected exit 2 on invalid --lto, got {res_bad_lto.returncode}"

    # 1c. `game compare --trace --with HEAD~1` (old commit has 0 traced decisions -> `predates Trace instrumentation`).
    res_uninst = run_cmd(
        [str(GDBLOOD), "game", "compare", "simulate", str(cfg_path), "--trace", "--with", "HEAD~1", "--json"],
        cwd=game_dir,
    )
    uninst_json = json.loads(res_uninst.stdout)
    assert uninst_json["ok"] is True, uninst_json
    assert uninst_json["cases"][0]["trace"]["kind"] == "old_uninstrumented", uninst_json
    assert "predates Trace instrumentation" in uninst_json["cases"][0]["trace"]["note"], uninst_json

    # 1d. Counterfactual `--set` self-comparison (no `--with`, bypasses `other.source == program.source`!).
    res_cf = run_cmd(
        [str(GDBLOOD), "game", "compare", "simulate", str(cfg_path), "--trace", "--set", "aggression=0.65", "--json"],
        cwd=game_dir,
        check=False,
    )
    assert res_cf.returncode == 1, f"expected exit 1 on counterfactual diff, got {res_cf.returncode}: {res_cf.stdout}{res_cf.stderr}"
    cf_json = json.loads(res_cf.stdout)
    cf_trace = cf_json["cases"][0]["trace"]
    # At aggression=0.8: tick 1 -> 7.0>=5 (adv), tick 2 -> 6.0>=5 (adv), tick 3 -> 5.0>=5 (adv).
    # At aggression=0.65: tick 1 -> 5.5>=5 (adv, but seen/options score differ at index 0!).
    assert cf_trace["kind"] == "different", cf_trace
    assert cf_trace["index"] == 0 and cf_trace["tick"] == 1 and cf_trace["actor"] == 7 and cf_trace["tag"] == "ai", cf_trace

    # Also verify human-readable text output for counterfactual `--trace`.
    res_cf_txt = run_cmd(
        [str(GDBLOOD), "game", "compare", "simulate", str(cfg_path), "--trace", "--set", "aggression=0.1"],
        cwd=game_dir,
        check=False,
    )
    assert res_cf_txt.returncode == 1
    assert "first differing decision [#0]" in res_cf_txt.stdout, res_cf_txt.stdout
    assert "choice: advance -> hold" in res_cf_txt.stdout, res_cf_txt.stdout

    # 1e. Saved dir WITHOUT `.trace.json` must exit 2 with a clear message.
    saved_no_trace = game_dir / "saved_no_trace"
    run_cmd([str(GDBLOOD), "game", "run", "simulate", str(cfg_path), "--out", str(saved_no_trace)], cwd=game_dir)
    assert not (saved_no_trace / "cfg.simulate.trace.json").exists()
    res_missing = run_cmd(
        [str(GDBLOOD), "game", "compare", "simulate", str(cfg_path), "--trace", "--with", str(saved_no_trace)],
        cwd=game_dir,
        check=False,
    )
    assert res_missing.returncode == 2, f"expected exit 2 when saved dir lacks .trace.json, got {res_missing.returncode}"
    assert "trace.json" in res_missing.stdout or "trace.json" in res_missing.stderr

    # 1f. Commit 3 changes threshold so tick 2 diverges (`advance` -> `hold`); compare `--with HEAD~1` AND `--with saved_with_trace`.
    rules_file.write_text(RULES_V3_DIVERGED)
    run_git(["add", "."], cwd=game_dir)
    run_git(["commit", "-q", "-m", "v3 threshold 6.5"], cwd=game_dir)

    for target in ["HEAD~1", str(saved_with_trace)]:
        res_cmp = run_cmd(
            [str(GDBLOOD), "game", "compare", "simulate", str(cfg_path), "--trace", "--with", target, "--json"],
            cwd=game_dir,
            check=False,
        )
        assert res_cmp.returncode == 1, f"expected exit 1 comparing with {target}, got {res_cmp.returncode}"
        cmp_json = json.loads(res_cmp.stdout)
        td = cmp_json["cases"][0]["trace"]
        assert td["kind"] == "different", td
        # Tick 1: adv_score=7.0 >= 6.5 -> still advance, but hold option score changed from 5.0 to 6.5 at index 0.
        assert td["index"] == 0 and td["tick"] == 1, td
        assert td["old_options"][1]["score"] == 5.0 and td["new_options"][1]["score"] == 6.5, td
    print("  PASS: game run/compare --trace and --lto")


# ---------------------------------------------------------------------------
# Part 2: Unified Moments, `@save_state`, F9 Pin-to-Test, `play reload`
# ---------------------------------------------------------------------------

STAGE_BLOOD_TEMPLATE = """namespace moments_game

@derive(gdblood.Class)
pub struct Stage.State {
    node: gdblood.Node2D
    pub score: i64 = 0
    pub status: str = "idle"
}

pub fn Stage._ready(me: Stage) needs { gdblood.Godot } {
    let label = me.node().get_node_or_null("Hud/ScoreLabel")
    if label is .Some(n) {
        if gdblood.Label.downcast(n.as_object()) is .Some(lbl) {
            lbl.set_text("score: ${me.score()}")
        }
    }
}

/// @handler
pub fn Stage.on_bump(me: Stage) needs { gdblood.Godot } {
    let next = me.edit { mut s =>
        s.score += __DELTA__
        s.status = "active"
        s.score
    }
    let label = me.node().get_node_or_null("Hud/ScoreLabel")
    if label is .Some(n) {
        if gdblood.Label.downcast(n.as_object()) is .Some(lbl) {
            lbl.set_text("score: $next")
        }
    }
}

/// @handler
pub fn Stage.on_go_room2(me: Stage) needs { gdblood.Godot } {
    if me.node().get_tree() is .Some(tree) {
        let _ = tree.change_scene_to_file("res://room2.tscn")
    }
}

/// @save_state
pub fn Stage.save_moment(me: Stage, path: str) -> Result<str, str> needs { gdblood.Godot, std.sys.Fs } {
    let text = "${me.score()}\\n${me.status()}\\n"
    std.sys.Fs.write(path, std.bytes.of_str(text)) catch {
        std.sys.IoError { .. } => return .Err("write failed")
    }
    .Ok("saved score=${me.score()}")
}

/// @load_save
pub fn Stage.load_moment(me: Stage, path: str) -> Result<str, str> needs { gdblood.Godot, std.sys.Fs } {
    let text = std.sys.Fs.read_text(path) catch {
        std.sys.IoError { .. } => return .Err("read failed")
        std.Malformed { .. } => return .Err("bad utf8")
    }
    let lines = text.lines()
    if lines.is_empty() { return .Err("empty save") }
    let loaded = (try std.num.parse_i64(lines[0].trim())).ok() ?? return .Err("bad score")
    let st = if lines.len() > 1 { lines[1].trim().clone() } else { "loaded" }
    me.edit { mut s =>
        s.score = loaded
        s.status = st.clone()
    }
    let label = me.node().get_node_or_null("Hud/ScoreLabel")
    if label is .Some(n) {
        if gdblood.Label.downcast(n.as_object()) is .Some(lbl) {
            lbl.set_text("score: $loaded")
        }
    }
    .Ok("loaded score=$loaded")
}
"""

MAIN_TSCN = """[gd_scene format=3]

[node name="Stage" type="Stage"]

[node name="Camera2D" type="Camera2D" parent="."]
position = Vector2(240, 160)
zoom = Vector2(1.5, 1.5)
enabled = true

[node name="Hud" type="CanvasLayer" parent="."]

[node name="ScoreLabel" type="Label" parent="Hud"]
offset_left = 20.0
offset_top = 20.0
offset_right = 220.0
offset_bottom = 50.0
text = "score: 0"

[node name="BumpBtn" type="Button" parent="Hud"]
offset_left = 20.0
offset_top = 60.0
offset_right = 160.0
offset_bottom = 100.0
text = "Bump"

[node name="Room2Btn" type="Button" parent="Hud"]
offset_left = 20.0
offset_top = 110.0
offset_right = 160.0
offset_bottom = 150.0
text = "Go Room 2"

[connection signal="pressed" from="Hud/BumpBtn" to="." method="on_bump"]
[connection signal="pressed" from="Hud/Room2Btn" to="." method="on_go_room2"]
"""

ROOM2_TSCN = """[gd_scene format=3]

[node name="Stage" type="Stage"]

[node name="Camera2D" type="Camera2D" parent="."]
position = Vector2(500, 300)
zoom = Vector2(2.0, 2.0)
enabled = true

[node name="Hud" type="CanvasLayer" parent="."]

[node name="RoomBanner" type="Label" parent="Hud"]
offset_left = 20.0
offset_top = 20.0
offset_right = 220.0
offset_bottom = 50.0
text = "Room 2"

[node name="ScoreLabel" type="Label" parent="Hud"]
offset_left = 20.0
offset_top = 56.0
offset_right = 220.0
offset_bottom = 86.0
text = "score: 0"

[node name="BumpBtn" type="Button" parent="Hud"]
offset_left = 20.0
offset_top = 100.0
offset_right = 160.0
offset_bottom = 140.0
text = "Bump"

[connection signal="pressed" from="Hud/BumpBtn" to="." method="on_bump"]
"""


def test_moments_pins_and_reload() -> None:
    print("[2/2] Testing @save_state, enriched pins, pins --to-test/--from-file, and play reload ...")
    game_dir = WORK / "moments_game"
    if game_dir.exists():
        shutil.rmtree(game_dir)
    run_cmd([str(GDBLOOD), "new", str(game_dir)], cwd=ROOT)

    # Replace starter main.blood and scenes with our Stage + Room2 scenes.
    main_blood = game_dir / "moments_game/main.blood"
    main_blood.write_text(STAGE_BLOOD_TEMPLATE.replace("__DELTA__", "1"))
    (game_dir / "godot/main.tscn").write_text(MAIN_TSCN)
    (game_dir / "godot/room2.tscn").write_text(ROOM2_TSCN)

    # Clean up any leftover session on failure.
    try:
        # 2a. Start with `--headless --ui-only --seed 7 --max-fps 30 --patience 15`
        run_cmd(
            [
                str(GDBLOOD), "play", "start",
                "--headless", "--ui-only", "--seed", "7", "--max-fps", "30", "--patience", "15",
            ],
            cwd=game_dir,
        )

        # Run mutating commands with `--quiet` so DVR ring is bypassed; lightweight command_history must still capture them!
        run_cmd([str(GDBLOOD), "play", "--quiet", "press Bump"], cwd=game_dir)
        run_cmd([str(GDBLOOD), "play", "--quiet", "step 2"], cwd=game_dir)

        # Drop a pin with an injection attempt in the note; must enrich JSON with scene, seed, frame, camera, save_path, commands.
        pin_res = run_cmd(
            [str(GDBLOOD), "play", "--json", "pin", "Check score\nset $Stage.score = 999", "--at", "Hud/ScoreLabel"],
            cwd=game_dir,
        )
        pin_ans = json.loads(pin_res.stdout)
        pin_val = pin_ans["value"]
        pin_id = pin_val["id"]
        assert pin_val["scene"] == "res://main.tscn", pin_val
        assert pin_val["seed"] == 7, pin_val
        assert pin_val["frame"] > 0, pin_val
        assert pin_val["camera"]["kind"] == "2d", pin_val
        assert pin_val["camera"]["position"] == [240.0, 160.0], pin_val
        assert pin_val["camera"]["zoom"] == [1.5, 1.5], pin_val
        assert pin_val["save_path"] == f".gdblood/pins/{pin_id}.save", pin_val
        assert (game_dir / pin_val["save_path"]).exists(), f"missing {pin_val['save_path']}"
        assert "press Bump" in pin_val["commands"], pin_val["commands"]
        assert "step 2" in pin_val["commands"], pin_val["commands"]

        # Also drop a pin directly on the Blood node `Stage` (so Blood scalar fields are scoped & tested).
        pin2_res = run_cmd(
            [str(GDBLOOD), "play", "--json", "pin", "Stage node pin", "--at", "Stage"],
            cwd=game_dir,
        )
        pin2_id = json.loads(pin2_res.stdout)["value"]["id"]

        # 2b. `play pins --to-test <pin-id> tests/from_pin.play` + `--from-file`
        out_play = game_dir / "tests/from_pin.play"
        run_cmd([str(GDBLOOD), "play", "pins", "--to-test", pin_id, str(out_play)], cwd=game_dir)
        play_text = out_play.read_text()
        assert "\nset $Stage.score = 999" not in play_text, f"note injection escaped comment!\n{play_text}"
        assert "--save from_pin.save" in play_text, play_text
        assert 'expect still $Hud/ScoreLabel.text == "score: 1"' in play_text, play_text
        assert (game_dir / "tests/from_pin.save").exists()

        out_stage_play = game_dir / "tests/from_stage_pin.play"
        run_cmd([str(GDBLOOD), "play", "pins", "--to-test", pin2_id, str(out_stage_play)], cwd=game_dir)
        stage_play_text = out_stage_play.read_text()
        assert "expect still $Stage.score == 1" in stage_play_text, stage_play_text
        assert 'expect still $Stage.status == "active"' in stage_play_text, stage_play_text

        # Export pin JSON to an external file and generate via `--from-file`
        exported_pin = WORK / "exported_pin.json"
        shutil.copyfile(game_dir / f".gdblood/pins/{pin_id}.json", exported_pin)
        out_from_file = game_dir / "tests/from_exported.play"
        run_cmd([str(GDBLOOD), "play", "pins", "--from-file", str(exported_pin), str(out_from_file)], cwd=game_dir)
        assert out_from_file.exists() and (game_dir / "tests/from_exported.save").exists()

        # 2c. `play pins --clear` must remove `.json`, `.png`, AND `.save` files!
        run_cmd([str(GDBLOOD), "play", "pins", "--clear"], cwd=game_dir)
        leftover_pins = list((game_dir / ".gdblood/pins").glob("pin_*"))
        assert not leftover_pins, f"pins --clear left files behind: {leftover_pins}"

        # 2d. Navigate live session to Room 2, bump score to 2, then test compile-error preservation on `play reload`!
        run_cmd([str(GDBLOOD), "play", "press Go Room 2"], cwd=game_dir)
        run_cmd([str(GDBLOOD), "play", "press Bump"], cwd=game_dir)
        run_cmd([str(GDBLOOD), "play", "press Bump"], cwd=game_dir)
        before_err = json.loads(run_cmd([str(GDBLOOD), "play", "--json", "get $Stage.score"], cwd=game_dir).stdout)
        assert before_err["value"] == 2, before_err

        # Break compilation on purpose -> `play reload` MUST fail AND leave the running session alive untouched!
        main_blood.write_text("namespace moments_game\nthis is a syntax error {{{{\n")
        bad_reload = run_cmd([str(GDBLOOD), "play", "reload"], cwd=game_dir, check=False)
        assert bad_reload.returncode != 0, "expected play reload to fail on compile error"
        still_alive = json.loads(run_cmd([str(GDBLOOD), "play", "--json", "get $Stage.score"], cwd=game_dir).stdout)
        assert still_alive["value"] == 2, f"compile error killed or reset live session! {still_alive}"

        # Fix code with new behavior (`__DELTA__ = 10`) -> `play reload` must rebuild, restore Room 2 + score == 2 via `@save_state`,
        # preserve every PlaySession flag, and activate the new `+10` behavior!
        main_blood.write_text(STAGE_BLOOD_TEMPLATE.replace("__DELTA__", "10"))
        ok_reload = run_cmd([str(GDBLOOD), "play", "--json", "reload"], cwd=game_dir)
        reload_ans = json.loads(ok_reload.stdout)
        reload_val = reload_ans["value"]
        assert reload_val["mode"] == "save_state", reload_val
        assert reload_val["scene"] == "res://room2.tscn", reload_val
        assert reload_val["preserved_headless"] is True, reload_val
        assert reload_val["preserved_ui_only"] is True, reload_val
        assert reload_val["seed"] == 7, reload_val
        assert reload_val["max_fps"] == 30, reload_val
        assert reload_val["patience"] == 15, reload_val

        # Confirm score was restored to 2 on Room 2, then press Bump -> new code adds +10 -> 12!
        after_reload = json.loads(run_cmd([str(GDBLOOD), "play", "--json", "get $Stage.score"], cwd=game_dir).stdout)
        assert after_reload["value"] == 2, after_reload
        banner = json.loads(run_cmd([str(GDBLOOD), "play", "--json", "get $Hud/RoomBanner.text"], cwd=game_dir).stdout)
        assert banner["value"] == "Room 2", banner
        run_cmd([str(GDBLOOD), "play", "press Bump"], cwd=game_dir)
        after_bump = json.loads(run_cmd([str(GDBLOOD), "play", "--json", "get $Stage.score"], cwd=game_dir).stdout)
        assert after_bump["value"] == 12, f"expected 2 + 10 = 12 from newly compiled code, got {after_bump}"

        # 2e. `play reload --replay`: must restart on initial launch scene (`""` -> main.tscn) and replay command_history!
        replay_reload = run_cmd([str(GDBLOOD), "play", "--json", "reload", "--replay"], cwd=game_dir)
        replay_val = json.loads(replay_reload.stdout)["value"]
        assert replay_val["mode"] == "replay", replay_val
        assert replay_val["scene"] == "", replay_val
        assert replay_val["preserved_headless"] is True and replay_val["preserved_ui_only"] is True, replay_val
        assert replay_val["seed"] == 7 and replay_val["max_fps"] == 30 and replay_val["patience"] == 15, replay_val
        # In the replayed run, every Bump added +10 (on main, then Go Room 2 -> 2 Bumps in Room 2 = 20, or 3 Bumps in Room 2).
        # Specifically after `reload` via save_state, `command_history` on the new process only had the 1 `press Bump` after reload,
        # OR `live_commands` had `press Bump` -> on main scene score == 10!
        after_replay_score = json.loads(run_cmd([str(GDBLOOD), "play", "--json", "get $Stage.score"], cwd=game_dir).stdout)
        assert after_replay_score["value"] == 10, f"expected score 10 after reload --replay, got {after_replay_score}"

        run_cmd([str(GDBLOOD), "play", "stop"], cwd=game_dir)

        # 2f. Now run the generated `.play` regression tests with `gdblood play run` (after `pins --clear`!)
        run_cmd([str(GDBLOOD), "play", "run", str(out_play), str(out_stage_play), str(out_from_file)], cwd=game_dir)
    finally:
        run_cmd([str(GDBLOOD), "play", "stop"], cwd=game_dir, check=False)

    print("  PASS: @save_state, enriched pins, pins --to-test/--from-file, and play reload")


NO_SAVE_BLOOD = """namespace no_save_game

@derive(gdblood.Class)
pub struct NoSaveStage.State {
    node: gdblood.Node2D
    pub score: i64 = 0
    pub max_hp: i64 = 100
    pub status: str = "idle"
}

pub fn NoSaveStage._ready(me: NoSaveStage) needs { gdblood.Godot } {
    let label = me.node().get_node_or_null("Hud/ScoreLabel")
    if label is .Some(n) {
        if gdblood.Label.downcast(n.as_object()) is .Some(lbl) {
            lbl.set_text("score: ${me.score()}")
        }
    }
}

/// @handler
pub fn NoSaveStage.on_bump(me: NoSaveStage) needs { gdblood.Godot } {
    let next = me.edit { mut s =>
        s.score += 1
        s.status = "active"
        s.score
    }
    let label = me.node().get_node_or_null("Hud/ScoreLabel")
    if label is .Some(n) {
        if gdblood.Label.downcast(n.as_object()) is .Some(lbl) {
            lbl.set_text("score: $next")
        }
    }
}
"""

NO_SAVE_TSCN = """[gd_scene format=3]

[node name="NoSaveStage" type="NoSaveStage"]

[node name="Hud" type="CanvasLayer" parent="."]

[node name="ScoreLabel" type="Label" parent="Hud"]
offset_left = 20.0
offset_top = 20.0
offset_right = 220.0
offset_bottom = 50.0
text = "score: 0"

[node name="BumpBtn" type="Button" parent="Hud"]
offset_left = 20.0
offset_top = 60.0
offset_right = 160.0
offset_bottom = 100.0
text = "Bump"

[connection signal="pressed" from="Hud/BumpBtn" to="." method="on_bump"]
"""


def test_pins_to_test_without_save_state() -> None:
    print("[3/3] Testing pins --to-test + play run in a scene WITHOUT @save_state ...")
    game_dir = WORK / "no_save_game"
    if game_dir.exists():
        shutil.rmtree(game_dir)
    run_cmd([str(GDBLOOD), "new", str(game_dir)], cwd=ROOT)
    (game_dir / "no_save_game/main.blood").write_text(NO_SAVE_BLOOD)
    (game_dir / "godot/main.tscn").write_text(NO_SAVE_TSCN)

    try:
        run_cmd([str(GDBLOOD), "play", "start", "--headless", "--seed", "5"], cwd=game_dir)
        run_cmd([str(GDBLOOD), "play", "press Bump"], cwd=game_dir)
        run_cmd([str(GDBLOOD), "play", "step 2"], cwd=game_dir)

        # Pin both the Blood node (mix of changed score/status and unchanged max_hp) and the Control label (changed text, unchanged visible).
        blood_pin_val = json.loads(
            run_cmd([str(GDBLOOD), "play", "--json", "pin", "No-save blood pin", "--at", "NoSaveStage"], cwd=game_dir).stdout
        )["value"]
        assert "save_path" not in blood_pin_val, blood_pin_val
        assert "score" in blood_pin_val["changed_fields"] and "status" in blood_pin_val["changed_fields"], blood_pin_val
        assert "max_hp" not in blood_pin_val["changed_fields"], blood_pin_val

        ctrl_pin_val = json.loads(
            run_cmd([str(GDBLOOD), "play", "--json", "pin", "No-save control pin", "--at", "Hud/ScoreLabel"], cwd=game_dir).stdout
        )["value"]
        assert "save_path" not in ctrl_pin_val, ctrl_pin_val
        assert ctrl_pin_val["node_text_changed"] is True, ctrl_pin_val
        assert ctrl_pin_val["node_visible_changed"] is False, ctrl_pin_val

        blood_play = game_dir / "tests/no_save_blood.play"
        ctrl_play = game_dir / "tests/no_save_ctrl.play"
        run_cmd([str(GDBLOOD), "play", "pins", "--to-test", blood_pin_val["id"], str(blood_play)], cwd=game_dir)
        run_cmd([str(GDBLOOD), "play", "pins", "--to-test", ctrl_pin_val["id"], str(ctrl_play)], cwd=game_dir)

        blood_txt = blood_play.read_text()
        assert "expect $NoSaveStage.score == 1\n" in blood_txt, blood_txt
        assert 'expect $NoSaveStage.status == "active"\n' in blood_txt, blood_txt
        assert "expect still $NoSaveStage.max_hp == 100\n" in blood_txt, blood_txt

        ctrl_txt = ctrl_play.read_text()
        assert 'expect $Hud/ScoreLabel.text == "score: 1"\n' in ctrl_txt, ctrl_txt
        assert "expect still $Hud/ScoreLabel.visible == true\n" in ctrl_txt, ctrl_txt

        run_cmd([str(GDBLOOD), "play", "stop"], cwd=game_dir)

        # Actually execute both generated `.play` scripts end-to-end with `gdblood play run`!
        run_cmd([str(GDBLOOD), "play", "run", str(blood_play), str(ctrl_play)], cwd=game_dir)
    finally:
        run_cmd([str(GDBLOOD), "play", "stop"], cwd=game_dir, check=False)

    print("  PASS: pins --to-test + play run without @save_state")


def main() -> int:
    WORK.mkdir(parents=True, exist_ok=True)
    test_game_trace_and_lto()
    test_moments_pins_and_reload()
    test_pins_to_test_without_save_state()
    print("ALL TRACK 3 E2E TESTS PASSED")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
