#!/usr/bin/env python3
"""Tests self-contained Turn Deltas and honest input diagnostics (`blocker`, `candidates`/`--index`,
multi-point occluded probing, `SubViewport` routing, and `--quiet`) in live Godot.

Usage: play_turn_test.py GAME_FOLDER

GAME_FOLDER is the game `ball` that `check_command_test.py --only-make` made.
"""

import json
import os
import subprocess
import sys
from pathlib import Path

GAME = Path(sys.argv[1]).resolve()

TURN_LAB_BLOOD = """namespace ball

@derive(gdblood.Class)
pub struct TurnLab.State {
    pub node: gdblood.Control
    pub clicks: i64 = 0
    pub first_buys: i64 = 0
    pub second_buys: i64 = 0
    pub partial_hits: i64 = 0
    pub container_vp_hits: i64 = 0
    pub standalone_vp_hits: i64 = 0
    pub noop_ticks: i64 = 0
    pub steps: i64 = 0
    pub be_quiet_hits: i64 = 0
    pub spent_us: i64 = 0
    pub clock: i64 = 0
    pub label: str = "3 × 13 tiles · ok"
    pub tags: Vec<i64> = []
    pub big: Vec<i64> = []
    pub a01_buf: Vec<i64> = []
    pub a02_buf: Vec<i64> = []
    pub a03_buf: Vec<i64> = []
    pub a04_buf: Vec<i64> = []
    pub a05_buf: Vec<i64> = []
    pub a06_buf: Vec<i64> = []
    pub a07_buf: Vec<i64> = []
    pub a08_buf: Vec<i64> = []
    pub a09_buf: Vec<i64> = []
    pub a10_buf: Vec<i64> = []
    pub a11_buf: Vec<i64> = []
    pub a12_buf: Vec<i64> = []
    pub a13_buf: Vec<i64> = []
    pub a14_buf: Vec<i64> = []
    pub a15_buf: Vec<i64> = []
    pub a16_buf: Vec<i64> = []
    pub a17_buf: Vec<i64> = []
    pub a18_buf: Vec<i64> = []
    pub a19_buf: Vec<i64> = []
    pub a20_buf: Vec<i64> = []
    pub a21_buf: Vec<i64> = []
    pub a22_buf: Vec<i64> = []
    pub a23_buf: Vec<i64> = []
    pub a24_buf: Vec<i64> = []
    pub a25_buf: Vec<i64> = []
    pub a26_buf: Vec<i64> = []
    pub a27_note: str = ""
    pub walk_pos: gdblood.Vector2 = gdblood.Vector2 { x: 0.0, y: 0.0 }
    pub walking: bool = false
}

pub fn TurnLab._ready(me: TurnLab) needs { gdblood.Godot } {
    me.edit_in_place() { mut s =>
        for i in 0i64..12i64 {
            s.tags.push(i)
        }
    }
}

fn fill_ten(mut v: Vec<i64>, seed: i64) {
    v.clear()
    for i in 0i64..10i64 {
        v.push(seed + i)
    }
}

/// @method
pub fn TurnLab.on_walk_storm(me: TurnLab) needs { gdblood.Godot } {
    me.edit_in_place() { mut s =>
        let next = s.steps + 1
        fill_ten(mut s.a01_buf, next); fill_ten(mut s.a02_buf, next); fill_ten(mut s.a03_buf, next); fill_ten(mut s.a04_buf, next)
        fill_ten(mut s.a05_buf, next); fill_ten(mut s.a06_buf, next); fill_ten(mut s.a07_buf, next); fill_ten(mut s.a08_buf, next)
        fill_ten(mut s.a09_buf, next); fill_ten(mut s.a10_buf, next); fill_ten(mut s.a11_buf, next); fill_ten(mut s.a12_buf, next)
        fill_ten(mut s.a13_buf, next); fill_ten(mut s.a14_buf, next); fill_ten(mut s.a15_buf, next); fill_ten(mut s.a16_buf, next)
        fill_ten(mut s.a17_buf, next); fill_ten(mut s.a18_buf, next); fill_ten(mut s.a19_buf, next); fill_ten(mut s.a20_buf, next)
        fill_ten(mut s.a21_buf, next); fill_ten(mut s.a22_buf, next); fill_ten(mut s.a23_buf, next); fill_ten(mut s.a24_buf, next)
        fill_ten(mut s.a25_buf, next); fill_ten(mut s.a26_buf, next)
        s.a27_note = "long_summary_text_0123456789_0123456789_0123456789_0123456789_0123456789_0123456789_0123456789_0123456789_0123456789_0123456789_end_$next"
        if !s.big.is_empty() {
            s.big[0] = s.big[0] + 1
        }
        s.steps = next
        s.walk_pos = gdblood.Vector2 { x: 3.0, y: 4.0 }
        s.walking = !s.walking
    }
}

/// @method
pub fn TurnLab.on_fill_big(me: TurnLab) needs { gdblood.Godot } {
    me.edit_in_place() { mut s =>
        if s.big.is_empty() {
            for i in 0i64..50000i64 {
                s.big.push(i)
            }
        } else {
            s.big[0] = s.big[0] + 1
        }
        s.steps = s.steps + 1
    }
}

/// @method
pub fn TurnLab.on_mutate_big_only(me: TurnLab) needs { gdblood.Godot } {
    me.edit_in_place() { mut s =>
        if !s.big.is_empty() {
            s.big[0] = s.big[0] + 1
        }
    }
}

/// @method
pub fn TurnLab.on_trace_click(me: TurnLab) needs { gdblood.Godot } {
    let next = me.clicks() + 1
    me.set_clicks(next)
    gdblood.trace("ui", 11, "clicked trace")
    gdblood.trace_decision("ui", 11, "open_modal", "clicks=$next")
}

/// @method
pub fn TurnLab.on_reset_trace_click(me: TurnLab) needs { gdblood.Godot } {
    gdblood.trace_clear()
    gdblood.trace("reset", 99, "fresh after clear")
}

/// @method
pub fn TurnLab.on_buy_first(me: TurnLab) needs { gdblood.Godot } {
    me.set_first_buys(me.first_buys() + 1)
}

/// @method
pub fn TurnLab.on_buy_second(me: TurnLab) needs { gdblood.Godot } {
    me.set_second_buys(me.second_buys() + 1)
}

/// @method
pub fn TurnLab.on_partial_hit(me: TurnLab) needs { gdblood.Godot } {
    me.set_partial_hits(me.partial_hits() + 1)
}

/// @method
pub fn TurnLab.on_container_vp_hit(me: TurnLab) needs { gdblood.Godot } {
    me.set_container_vp_hits(me.container_vp_hits() + 1)
}

/// @method
pub fn TurnLab.on_standalone_vp_hit(me: TurnLab) needs { gdblood.Godot } {
    me.set_standalone_vp_hits(me.standalone_vp_hits() + 1)
}

/// @method
pub fn TurnLab.on_be_quiet(me: TurnLab) needs { gdblood.Godot } {
    me.set_be_quiet_hits(me.be_quiet_hits() + 1)
}

/// @method
pub fn TurnLab.on_tick_noisy(me: TurnLab) needs { gdblood.Godot } {
    me.edit_in_place() { mut s =>
        s.spent_us = s.spent_us + 17
        s.clock = s.clock + 1
        if !s.big.is_empty() {
            s.big[0] = s.big[0] + 1
        }
    }
}

/// @method
pub fn TurnLab.on_tick_both(me: TurnLab) needs { gdblood.Godot } {
    me.edit_in_place() { mut s =>
        s.spent_us = s.spent_us + 19
        s.clock = s.clock + 1
        s.clicks = s.clicks + 1
    }
}
"""

TURN_LAB_GD = """extends Node

@onready var lab: Node = $"../TurnLab"
@onready var modal: ConfirmationDialog = $"../TestModal"

func _ready() -> void:
	$"../BuyFirst".pressed.connect(func(): lab.on_buy_first())
	$"../BuySecond".pressed.connect(func(): lab.on_buy_second())
	$"../PartialBtn".pressed.connect(func(): lab.on_partial_hit())
	$"../TraceBtn".pressed.connect(func():
		lab.on_trace_click()
		modal.popup_centered(Vector2i(260, 120))
	)
	$"../ErrorBtn".pressed.connect(func():
		push_error("synthetic turn error")
	)
	$"../ResetTraceBtn".pressed.connect(func(): lab.on_reset_trace_click())
	$"../FillBigBtn".pressed.connect(func(): lab.on_fill_big())
	$"../MutateBigOnlyBtn".pressed.connect(func(): lab.on_mutate_big_only())
	$"../WalkStormBtn".pressed.connect(func(): lab.on_walk_storm())
	$"../NoopBtn".pressed.connect(func(): pass)
	$"../VpContainer/InnerVp/ContainerVpBtn".pressed.connect(func(): lab.on_container_vp_hit())
	$"../StandaloneVp/StandaloneVpBtn".pressed.connect(func(): lab.on_standalone_vp_hit())
	$"../BeQuietBtn".pressed.connect(func(): lab.on_be_quiet())
	$"../TickNoisyBtn".pressed.connect(func(): lab.on_tick_noisy())
	$"../TickBothBtn".pressed.connect(func(): lab.on_tick_both())
"""

TURN_LAB_SCENE = """[gd_scene load_steps=2 format=3]

[ext_resource type="Script" path="res://turn_lab_wiring.gd" id="1"]

[node name="TurnStage" type="Control"]
layout_mode = 3
anchors_preset = 15
anchor_right = 1.0
anchor_bottom = 1.0

[node name="TurnLab" type="TurnLab" parent="."]

[node name="Wiring" type="Node" parent="."]
script = ExtResource("1")

[node name="BlockedBtn" type="Button" parent="."]
offset_left = 40.0
offset_top = 40.0
offset_right = 180.0
offset_bottom = 80.0
text = "Blocked"

[node name="ModalBackdrop" type="ColorRect" parent="."]
offset_left = 30.0
offset_top = 30.0
offset_right = 190.0
offset_bottom = 90.0
mouse_filter = 0
color = Color(0.2, 0.2, 0.2, 0.8)

[node name="BuyFirst" type="Button" parent="."]
offset_left = 220.0
offset_top = 40.0
offset_right = 320.0
offset_bottom = 80.0
text = "Buy"

[node name="BuySecond" type="Button" parent="."]
offset_left = 340.0
offset_top = 40.0
offset_right = 440.0
offset_bottom = 80.0
text = "Buy"

[node name="PartialBtn" type="Button" parent="."]
offset_left = 40.0
offset_top = 120.0
offset_right = 200.0
offset_bottom = 180.0
text = "Partial"

[node name="CenterPatch" type="ColorRect" parent="."]
offset_left = 80.0
offset_top = 115.0
offset_right = 160.0
offset_bottom = 185.0
mouse_filter = 0
color = Color(0.8, 0.2, 0.2, 0.8)

[node name="TraceBtn" type="Button" parent="."]
offset_left = 240.0
offset_top = 120.0
offset_right = 380.0
offset_bottom = 160.0
text = "Trigger Trace"

[node name="ErrorBtn" type="Button" parent="."]
offset_left = 400.0
offset_top = 120.0
offset_right = 540.0
offset_bottom = 160.0
text = "Trigger Error"

[node name="ResetTraceBtn" type="Button" parent="."]
offset_left = 560.0
offset_top = 120.0
offset_right = 700.0
offset_bottom = 160.0
text = "Reset Trace"

[node name="FillBigBtn" type="Button" parent="."]
offset_left = 560.0
offset_top = 340.0
offset_right = 700.0
offset_bottom = 380.0
text = "Fill Big"

[node name="MutateBigOnlyBtn" type="Button" parent="."]
offset_left = 720.0
offset_top = 340.0
offset_right = 880.0
offset_bottom = 380.0
text = "Mutate Big Only"

[node name="WalkStormBtn" type="Button" parent="."]
offset_left = 720.0
offset_top = 220.0
offset_right = 880.0
offset_bottom = 260.0
text = "Walk Storm"

[node name="NoopBtn" type="Button" parent="."]
offset_left = 720.0
offset_top = 120.0
offset_right = 840.0
offset_bottom = 160.0
text = "Noop"

[node name="InputField" type="LineEdit" parent="."]
offset_left = 560.0
offset_top = 40.0
offset_right = 720.0
offset_bottom = 80.0

[node name="OffscreenBtn" type="Button" parent="."]
offset_left = 2000.0
offset_top = 40.0
offset_right = 2120.0
offset_bottom = 80.0
text = "Offscreen"

[node name="DupList" type="ItemList" parent="."]
offset_left = 560.0
offset_top = 220.0
offset_right = 720.0
offset_bottom = 320.0
item_count = 2
item_0/text = "DupRow"
item_1/text = "DupRow"

[node name="TestModal" type="ConfirmationDialog" parent="."]
title = "Confirm Action"
visible = false

[node name="ScrollBox" type="ScrollContainer" parent="."]
offset_left = 40.0
offset_top = 220.0
offset_right = 220.0
offset_bottom = 320.0

[node name="Rows" type="VBoxContainer" parent="ScrollBox"]
custom_minimum_size = Vector2(160, 400)

[node name="Row1" type="Label" parent="ScrollBox/Rows"]
text = "Row 1"

[node name="VpContainer" type="SubViewportContainer" parent="."]
offset_left = 260.0
offset_top = 220.0
offset_right = 460.0
offset_bottom = 340.0
stretch = true

[node name="InnerVp" type="SubViewport" parent="VpContainer"]
handle_input_locally = false
size = Vector2i(200, 120)

[node name="ContainerVpBtn" type="Button" parent="VpContainer/InnerVp"]
offset_left = 20.0
offset_top = 20.0
offset_right = 160.0
offset_bottom = 70.0
text = "Container VP"

[node name="StandaloneVp" type="SubViewport" parent="."]
size = Vector2i(200, 120)

[node name="StandaloneVpBtn" type="Button" parent="StandaloneVp"]
offset_left = 20.0
offset_top = 20.0
offset_right = 160.0
offset_bottom = 70.0
text = "Standalone VP"

[node name="BeQuietBtn" type="Button" parent="."]
offset_left = 40.0
offset_top = 340.0
offset_right = 180.0
offset_bottom = 380.0
text = "Be quiet"

[node name="TickNoisyBtn" type="Button" parent="."]
offset_left = 200.0
offset_top = 340.0
offset_right = 340.0
offset_bottom = 380.0
text = "Tick Noisy"

[node name="TickBothBtn" type="Button" parent="."]
offset_left = 360.0
offset_top = 340.0
offset_right = 500.0
offset_bottom = 380.0
text = "Tick Both"
"""


def run_play(*words: str, as_json: bool = True) -> tuple[int, list[dict] | str, str]:
    cmd = [str(GAME / "gdblood/gdblood"), "play"]
    if as_json:
        cmd.append("--json")
    if words and words[0] == "start":
        words = ("start", "--headless", "--max-fps", os.environ.get("MAX_FPS", "10"), *words[1:])
    cmd.extend(words)
    proc = subprocess.run(cmd, cwd=GAME, capture_output=True, text=True, timeout=1500)
    if as_json:
        parsed = [json.loads(line) for line in proc.stdout.splitlines() if line.strip()]
        return proc.returncode, parsed, proc.stderr
    return proc.returncode, proc.stdout, proc.stderr


def expect(cond: bool, msg: str, got: object) -> None:
    if not cond:
        run_play("stop")
        sys.exit(f"scripts/play_turn_test.py:{sys._getframe(1).f_lineno}: {msg}\n{got}")


def main() -> int:
    blood_file = GAME / "ball/turn_lab.blood"
    gd_file = GAME / "godot/turn_lab_wiring.gd"
    scene_file = GAME / "godot/turn_lab.tscn"
    blood_file.write_text(TURN_LAB_BLOOD)
    gd_file.write_text(TURN_LAB_GD)
    scene_file.write_text(TURN_LAB_SCENE)
    try:
        # Start the TurnLab scene.
        rc, answers, err = run_play("start", "--scene", "res://turn_lab.tscn")
        expect(rc == 0 and answers and not answers[0].get("error"), "failed to start turn_lab.tscn", (rc, answers, err))

        # Regression: `diff --since start` and `diff --since -1` on unchanged >8-item array must emit zero false diffs & zero __gdblood_summary!
        for diff_cmd in (("diff", "--since", "start"), ("diff", "--since", "-1")):
            rc_d, answers_d, _ = run_play(*diff_cmd)
            raw_d = json.dumps(answers_d)
            expect(rc_d == 0 and answers_d[0].get("value", {}).get("changes") == []
                   and "__gdblood_summary" not in raw_d,
                   f"`{' '.join(diff_cmd)}` emitted false diff or leaked __gdblood_summary on unchanged node", (rc_d, answers_d))

        # 1. Blocked click & hover return structured `blocker` + `target` diagnostics (with live `@N` handles).
        rc, answers, _ = run_play("click", "Blocked")
        ans = answers[0]
        blocker_handle = ans.get("blocker", {}).get("handle", "")
        target_handle = ans.get("target", {}).get("handle", "")
        expect(rc == 1 and ans.get("error_kind") == "blocked"
               and ans.get("value", {}).get("error") == "blocked"
               and ans.get("target", {}).get("name") == "BlockedBtn"
               and target_handle.startswith("@")
               and ans.get("blocker", {}).get("name") == "ModalBackdrop"
               and ans.get("blocker", {}).get("type") == "ColorRect"
               and ans.get("blocker", {}).get("path") == "ModalBackdrop"
               and blocker_handle.startswith("@")
               and len(ans.get("blocker", {}).get("rect", [])) == 4,
               "blocked click did not return rich structured blocker diagnostic", (rc, ans))

        rc_h, answers_h, _ = run_play("hover", "Blocked")
        expect(rc_h == 1 and answers_h[0].get("error_kind") == "blocked"
               and answers_h[0].get("blocker", {}).get("name") == "ModalBackdrop"
               and answers_h[0].get("blocker", {}).get("handle") == blocker_handle,
               "blocked hover did not return structured blocker diagnostic", (rc_h, answers_h))

        rc_txt, human_out, _ = run_play("click", "Blocked", as_json=False)
        expect(rc_txt == 1 and f"blocker: {blocker_handle} ModalBackdrop (ColorRect)" in human_out,
               "human blocked click output missing blocker summary", (rc_txt, human_out))

        # 2. Ambiguous click returns indexed `candidates` (with live `@N` handles) AND `--index 1` selects the second button.
        rc, answers, _ = run_play("click", "Buy")
        ans = answers[0]
        cands = ans.get("candidates", [])
        expect(rc == 1 and ans.get("error_kind") == "ambiguous"
               and ans.get("value", {}).get("error") == "ambiguous"
               and len(cands) == 2
               and [c["index"] for c in cands] == [0, 1]
               and [c["name"] for c in cands] == ["BuyFirst", "BuySecond"]
               and all(c["handle"].startswith("@") for c in cands)
               and all(set(c.keys()) >= {"index", "handle", "path", "type", "name", "text", "disabled", "rect"} for c in cands),
               "ambiguous click did not return indexed candidates", (rc, ans))

        rc, answers, _ = run_play("click", "Buy", "--index", "1")
        ans = answers[0]
        expect(rc == 0 and not ans.get("error")
               and "TurnLab.second_buys: 0 -> 1" in ans.get("turn", {}).get("state_changes", []),
               "`click Buy --index 1` did not click BuySecond with Turn Delta", (rc, ans))

        rc_oob, answers_oob, _ = run_play("click", "Buy", "--index", "5")
        expect(rc_oob == 1 and answers_oob[0].get("error_kind") == "ambiguous"
               and len(answers_oob[0].get("candidates", [])) == 2,
               "out-of-range --index did not report candidates", (rc_oob, answers_oob))

        # 3. Multi-point probing clicks a button whose center is occluded by CenterPatch.
        rc, answers, _ = run_play("click", "Partial")
        ans = answers[0]
        expect(rc == 0 and not ans.get("error")
               and "TurnLab.partial_hits: 0 -> 1" in ans.get("turn", {}).get("state_changes", []),
               "multi-point probing failed to click partially-occluded button", (rc, ans))

        # 4. SubViewport click routing (both SubViewportContainer and standalone SubViewport).
        rc, answers, _ = run_play("click", "Container VP")
        expect(rc == 0 and "TurnLab.container_vp_hits: 0 -> 1" in answers[0].get("turn", {}).get("state_changes", []),
               "SubViewportContainer button click failed", (rc, answers))

        rc, answers, _ = run_play("click", "Standalone VP")
        expect(rc == 0 and "TurnLab.standalone_vp_hits: 0 -> 1" in answers[0].get("turn", {}).get("state_changes", []),
               "standalone SubViewport button click failed", (rc, answers))

        # 5. Automatic Turn Delta: state_changes + new_traces + visible_modals in ONE click!
        rc, answers, _ = run_play("click", "Trigger Trace")
        ans = answers[0]
        turn = ans.get("turn", {})
        traces = turn.get("new_traces", [])
        expect(rc == 0 and turn.get("action") == "click"
               and turn.get("visible_modals") == 1
               and "TurnLab.clicks: 0 -> 1" in turn.get("state_changes", [])
               and any(t.get("tag") == "ui" and t.get("actor") == 11 and t.get("msg") == "clicked trace" for t in traces)
               and any(t.get("tag") == "ui" and t.get("decision") == "open_modal" and t.get("msg") == "clicks=1" for t in traces),
               "automatic Turn Delta missing state_changes, new_traces, or visible_modals", (rc, ans))

        # Dismiss the modal with Escape and verify visible_modals drops back to 0.
        rc, answers, _ = run_play("key", "Escape")
        expect(rc == 0 and answers[0].get("turn", {}).get("visible_modals") == 0,
               "modal did not close or visible_modals did not return to 0", (rc, answers))

        # Human output prints turn delta cleanly (state + trace + modals).
        rc_txt, human_out, _ = run_play("click", "Trigger Trace", as_json=False)
        expect(rc_txt == 0 and "modals: 1" in human_out
               and "state: TurnLab.clicks: 1 -> 2" in human_out
               and "trace:" in human_out and "decision=open_modal" in human_out,
               "human output missing compact turn delta lines", (rc_txt, human_out))
        run_play("key", "Escape")

        # Runtime error captured into turn.new_errors.
        rc, answers, _ = run_play("click", "Trigger Error")
        new_errs = answers[0].get("turn", {}).get("new_errors", [])
        expect(rc == 0 and any("synthetic turn error" in e.get("message", "") for e in new_errs),
               "Turn Delta did not capture new runtime error", (rc, answers))

        # Mid-turn gdblood.trace_clear() still returns fresh post-clear traces in turn.new_traces!
        rc, answers, _ = run_play("click", "Reset Trace")
        fresh_traces = answers[0].get("turn", {}).get("new_traces", [])
        expect(rc == 0 and any(t.get("tag") == "reset" and t.get("actor") == 99 and t.get("msg") == "fresh after clear" for t in fresh_traces),
               "Turn Delta dropped traces logged after mid-turn trace_clear()", (rc, answers))

        # Single play.find(text) match rejects out-of-range --index instead of silently clicking.
        rc_idx, answers_idx, _ = run_play("click", "InputField", "--index", "5")
        expect(rc_idx == 1 and answers_idx[0].get("error_kind") == "ambiguous"
               and len(answers_idx[0].get("candidates", [])) == 1,
               "single play.find() match silently ignored out-of-range --index 5", (rc_idx, answers_idx))

        # Ambiguous ItemList rows populate non-empty candidates AND --index 1 resolves row 1.
        rc_row, answers_row, _ = run_play("click", "DupRow")
        row_cands = answers_row[0].get("candidates", [])
        expect(rc_row == 1 and answers_row[0].get("error_kind") == "ambiguous"
               and len(row_cands) == 2 and [c["index"] for c in row_cands] == [0, 1]
               and all(c["type"] == "ItemList" and c["text"] == "DupRow" for c in row_cands),
               "ambiguous ItemList rows emitted empty or wrong candidates", (rc_row, answers_row))
        rc_row1, answers_row1, _ = run_play("click", "DupRow", "--index", "1")
        expect(rc_row1 == 0 and not answers_row1[0].get("error"),
               "`click DupRow --index 1` failed", (rc_row1, answers_row1))

        # Offscreen control does NOT falsely blame an unrelated blocker.
        rc_off, answers_off, _ = run_play("press", "Offscreen")
        expect(rc_off == 1 and "blocker" not in answers_off[0] and answers_off[0].get("error_kind", "") == "",
               "offscreen control falsely emitted blocker diagnostic", (rc_off, answers_off))

        # `type --quiet` preserves literal `--quiet` text into the focused LineEdit!
        rc_f, _, _ = run_play("click", "InputField")
        expect(rc_f == 0, "failed to focus InputField", rc_f)
        rc_t, answers_t, _ = run_play("type", "--quiet")
        expect(rc_t == 0 and not answers_t[0].get("error"), "`type --quiet` failed", (rc_t, answers_t))
        rc_g, answers_g, _ = run_play("get", "$InputField.text")
        expect(rc_g == 0 and answers_g[0].get("value") == "--quiet",
               "`type --quiet` did not type literal '--quiet'", (rc_g, answers_g))

        # 6. `frames` and `scroll` aliases + `--quiet` omits Turn Delta.
        rc, answers, _ = run_play("frames", "2")
        expect(rc == 0 and answers[0].get("turn", {}).get("action") == "frames",
               "`frames 2` did not return Turn Delta", (rc, answers))

        rc, answers, _ = run_play("scroll", "ScrollBox down 2")
        expect(rc == 0 and answers[0].get("turn", {}).get("action") == "scroll",
               "`scroll` alias did not return Turn Delta", (rc, answers))

        rc, answers, _ = run_play("--quiet", "click", "Partial")
        expect(rc == 0 and "turn" not in answers[0],
               "global `--quiet` did not omit Turn Delta", (rc, answers))

        rc, answers, _ = run_play("click Partial --quiet")
        expect(rc == 0 and "turn" not in answers[0],
               "per-command `--quiet` did not omit Turn Delta", (rc, answers))

        # 7. Big-state (50,000-element Vec<i64>) Turn Delta guardrails & UTF-8 `.play` script run!
        rc, answers, err = run_play("click", "Fill Big")
        expect(rc == 0 and not answers[0].get("error"), "`click Fill Big` failed or hung on 50k Vec", (rc, answers, err))
        big_changes = answers[0].get("turn", {}).get("state_changes", [])
        total_change_bytes = sum(len(s.encode("utf-8")) for s in big_changes)
        expect(total_change_bytes <= 4096, "50k Vec Turn Delta exceeded 4 KB cap", (total_change_bytes, big_changes))
        expect(any("TurnLab.big:" in s and ("50000 items" in s or "large field" in s) for s in big_changes),
               "50k Vec Turn Delta did not summarize big field compactly", big_changes)
        expect(not any("[0,1,2,3,4,5,6,7,8,9" in s for s in big_changes),
               "50k Vec Turn Delta dumped raw array elements!", big_changes)
        idx_steps = next((i for i, s in enumerate(big_changes) if s.startswith("TurnLab.steps:")), -1)
        idx_big = next((i for i, s in enumerate(big_changes) if s.startswith("TurnLab.big:")), -1)
        expect(idx_steps != -1 and idx_big != -1 and idx_steps < idx_big,
               "scalar `steps` did not appear BEFORE summarized `big` field", big_changes)

        # Second click of Fill Big skips heavy `big` (0 FFI reads) and immediately reports scalar `steps`!
        rc, answers, err = run_play("click", "Fill Big")
        expect(rc == 0 and not answers[0].get("error"), "second `click Fill Big` failed", (rc, answers, err))
        step2_changes = answers[0].get("turn", {}).get("state_changes", [])
        expect(any("TurnLab.steps:" in s and "-> 2" in s for s in step2_changes)
               and not any("[0,1,2,3,4,5,6,7,8,9" in s for s in step2_changes),
               "second Fill Big did not report scalar steps cleanly while skipping heavy big field", step2_changes)

        # Second mutation of only the heavy field hits the heavy-field cache (0 FFI re-serialization).
        rc, answers, err = run_play("click", "Mutate Big Only")
        expect(rc == 0 and not answers[0].get("error"), "`click Mutate Big Only` failed", (rc, answers, err))
        heavy_changes = answers[0].get("turn", {}).get("state_changes", [])
        expect(any("TurnLab.big:" in s and "large field" in s for s in heavy_changes),
               "subsequent mutation of heavy field did not use heavy-field shortcut", heavy_changes)

        # Untouched version click skips reading the 50k node completely.
        rc, answers, err = run_play("click", "Noop")
        expect(rc == 0 and not answers[0].get("error")
               and answers[0].get("turn", {}).get("state_changes") == [],
               "untouched-version click reported spurious state_changes", (rc, answers, err))

        # `diff --since -1` and `diff --since start` after 50k mutation never leak __gdblood_summary and report zero false diffs on unchanged turns.
        rc_d1, answers_d1, _ = run_play("diff", "--since", "-1")
        raw_d1 = json.dumps(answers_d1)
        expect(rc_d1 == 0 and answers_d1[0].get("value", {}).get("changes") == []
               and "__gdblood_summary" not in raw_d1,
               "`diff --since -1` emitted false diff or leaked __gdblood_summary after Noop", (rc_d1, answers_d1))
        rc_ds, answers_ds, _ = run_play("diff", "--since", "start")
        raw_ds = json.dumps(answers_ds)
        expect(rc_ds == 0 and "__gdblood_summary" not in raw_ds
               and any(c.get("field") == "big" and c.get("after") == "50000 items" for c in answers_ds[0].get("value", {}).get("changes", [])),
               "`diff --since start` leaked __gdblood_summary or failed to format 50k summary cleanly", (rc_ds, answers_ds))

        # 8. Scalars-first ordering under cap pressure: 27 summarized fields (`a01_buf`..`a26_buf`, `a27_note`)
        #    all sort alphabetically BEFORE `steps`, `walk_pos`, and `walking`, exceeding the 24-entry cap.
        #    All 3 scalar changes MUST appear FIRST before ANY summarized container/string entry!
        rc_ws, answers_ws, err_ws = run_play("click", "Walk Storm")
        expect(rc_ws == 0 and not answers_ws[0].get("error"), "`click Walk Storm` failed", (rc_ws, answers_ws, err_ws))
        storm_changes = answers_ws[0].get("turn", {}).get("state_changes", [])
        storm_bytes = sum(len(s.encode("utf-8")) for s in storm_changes)
        expect(storm_bytes <= 4096 and len(storm_changes) == 25 and storm_changes[-1] == ".. (truncated)",
               "Walk Storm Turn Delta did not enforce 24-entry / 4 KB cap with truncation marker", (storm_bytes, storm_changes))
        idx_s_steps = next((i for i, s in enumerate(storm_changes) if s == "TurnLab.steps: 2 -> 3"), -1)
        idx_s_pos = next((i for i, s in enumerate(storm_changes) if s.startswith("TurnLab.walk_pos:") and "3" in s and "4" in s), -1)
        idx_s_walk = next((i for i, s in enumerate(storm_changes) if s == "TurnLab.walking: false -> true"), -1)
        first_summary = next((i for i, s in enumerate(storm_changes) if ": changed, " in s or ": changed (" in s), -1)
        expect(idx_s_steps != -1 and idx_s_pos != -1 and idx_s_walk != -1
               and first_summary != -1
               and max(idx_s_steps, idx_s_pos, idx_s_walk) < first_summary,
               "scalar changes (`steps`, `walk_pos`, `walking`) were truncated or ordered after summarized fields!", storm_changes)

        # `gdblood play run` on a `.play` script with multi-byte UTF-8 (`×`, `·`) and 50k-element mutation!
        play_script = GAME / "big_utf8.play"
        play_script.write_text(
            'start res://turn_lab.tscn\n'
            'expect still $TurnLab.label == "3 × 13 tiles · ok"\n'
            'press "Fill Big"\n'
            'expect $TurnLab.steps == 1\n'
            'expect still $TurnLab.label == "3 × 13 tiles · ok"\n'
        )
        try:
            rc_run, run_answers, run_err = run_play("run", "--max-fps", os.environ.get("MAX_FPS", "10"), str(play_script))
            expect(rc_run == 0 and run_answers and run_answers[0].get("is_passed") is True,
                   "`gdblood play run` failed on 50k-element node + multi-byte UTF-8 expect", (rc_run, run_answers, run_err))
        finally:
            play_script.unlink(missing_ok=True)

        # 9. Unified CLI parser leaves `press "Be quiet"` intact in both single-arg and multi-arg CLI forms.
        rc_bq1, ans_bq1, _ = run_play('press "Be quiet"')
        expect(rc_bq1 == 0 and "TurnLab.be_quiet_hits: 0 -> 1" in ans_bq1[0].get("turn", {}).get("state_changes", []),
               "`play 'press \"Be quiet\"'` stripped `quiet` from quoted button name", (rc_bq1, ans_bq1))
        rc_bq2, ans_bq2, _ = run_play("press", "Be quiet")
        expect(rc_bq2 == 0 and "TurnLab.be_quiet_hits: 1 -> 2" in ans_bq2[0].get("turn", {}).get("state_changes", []),
               "`play press \"Be quiet\"` stripped `quiet` from button name", (rc_bq2, ans_bq2))

        # 10. `.gdblood-play-ignore` (workspace root) + `.gdblood/play-ignore` (local) skip fields BEFORE FFI reads with zero ghost fallback!
        root_ignore = GAME / ".gdblood-play-ignore"
        local_ignore = GAME / ".gdblood/play-ignore"
        try:
            root_ignore.write_text("# noisy timing & big buffer\nspent_us\nTurnLab.big\n")
            local_ignore.parent.mkdir(parents=True, exist_ok=True)
            local_ignore.write_text("clock\n")
            # Only ignored fields mutate -> empty state_changes and ZERO "state changed" ghost fallback!
            rc_ign, ans_ign, _ = run_play("click", "Tick Noisy")
            ign_changes = ans_ign[0].get("turn", {}).get("state_changes", [])
            expect(rc_ign == 0 and ign_changes == [],
                   "ignored-only mutation emitted fields or ghost `state changed` fallback", (rc_ign, ans_ign))
            # Both ignored and non-ignored fields mutate -> only non-ignored `clicks` appears!
            rc_both, ans_both, _ = run_play("click", "Tick Both")
            both_changes = ans_both[0].get("turn", {}).get("state_changes", [])
            expect(rc_both == 0
                   and any(s.startswith("TurnLab.clicks:") for s in both_changes)
                   and not any("spent_us" in s or "clock" in s or "state changed" in s for s in both_changes),
                   "mixed ignored/non-ignored mutation did not filter cleanly", (rc_both, ans_both))
        finally:
            root_ignore.unlink(missing_ok=True)
            local_ignore.unlink(missing_ok=True)

        # 11. `--ui-only` (per-command, global, env GDBLOOD_PLAY_UI_ONLY=1, and sticky `play start --ui-only`):
        #     skips Blood FFI state reads while keeping UI `changed:`, `visible_modals`, `new_errors`, and `new_traces`.
        rc_u1, ans_u1, _ = run_play('click "Trigger Trace" --ui-only')
        t_u1 = ans_u1[0].get("turn", {})
        expect(rc_u1 == 0 and t_u1.get("state_changes") == []
               and t_u1.get("visible_modals") == 1
               and any(t.get("decision") == "open_modal" for t in t_u1.get("new_traces", [])),
               "per-command `--ui-only` did not skip state_changes while keeping modals/traces", (rc_u1, ans_u1))
        run_play("key", "Escape")

        rc_u2, ans_u2, _ = run_play("--ui-only", "click", "Trigger Trace")
        t_u2 = ans_u2[0].get("turn", {})
        expect(rc_u2 == 0 and t_u2.get("state_changes") == [] and t_u2.get("visible_modals") == 1,
               "global `--ui-only` did not skip state_changes while keeping modals", (rc_u2, ans_u2))
        run_play("key", "Escape")

        # Env `GDBLOOD_PLAY_UI_ONLY=1`.
        env_proc = subprocess.run(
            [str(GAME / "gdblood/gdblood"), "play", "--json", "click", "Trigger Trace"],
            cwd=GAME,
            env={**os.environ, "GDBLOOD_PLAY_UI_ONLY": "1"},
            capture_output=True,
            text=True,
            timeout=1500,
        )
        env_ans = [json.loads(line) for line in env_proc.stdout.splitlines() if line.strip()]
        expect(env_proc.returncode == 0 and env_ans
               and env_ans[0].get("turn", {}).get("state_changes") == []
               and env_ans[0].get("turn", {}).get("visible_modals") == 1,
               "`GDBLOOD_PLAY_UI_ONLY=1` did not skip state_changes while keeping modals", (env_proc.returncode, env_ans))
        run_play("key", "Escape")

        # Regression: auto-started one-shot `--ui-only` or `GDBLOOD_PLAY_UI_ONLY=1` must NOT poison follow-up commands!
        run_play("stop")
        rc_a1, ans_a1, err_a1 = run_play("--ui-only", "click", "Trigger Trace")
        expect(rc_a1 == 0 and len(ans_a1) >= 2
               and ans_a1[-1].get("turn", {}).get("state_changes") == []
               and ans_a1[-1].get("turn", {}).get("visible_modals") == 1,
               "auto-started one-shot `--ui-only` failed", (rc_a1, ans_a1, err_a1))
        run_play("key", "Escape")
        rc_a2, ans_a2, err_a2 = run_play("click", "Trigger Trace")
        expect(rc_a2 == 0 and "TurnLab.clicks: 1 -> 2" in ans_a2[0].get("turn", {}).get("state_changes", []),
               "auto-started one-shot `--ui-only` permanently poisoned follow-up command", (rc_a2, ans_a2, err_a2))
        run_play("key", "Escape")

        run_play("stop")
        env_auto = subprocess.run(
            [str(GAME / "gdblood/gdblood"), "play", "--json", "click", "Trigger Trace"],
            cwd=GAME,
            env={**os.environ, "GDBLOOD_PLAY_UI_ONLY": "1"},
            capture_output=True,
            text=True,
            timeout=1500,
        )
        env_auto_ans = [json.loads(line) for line in env_auto.stdout.splitlines() if line.strip()]
        expect(env_auto.returncode == 0 and len(env_auto_ans) >= 2
               and env_auto_ans[-1].get("turn", {}).get("state_changes") == []
               and env_auto_ans[-1].get("turn", {}).get("visible_modals") == 1,
               "auto-started one-shot `GDBLOOD_PLAY_UI_ONLY=1` failed", (env_auto.returncode, env_auto_ans, env_auto.stderr))
        run_play("key", "Escape")
        rc_a3, ans_a3, err_a3 = run_play("click", "Trigger Trace")
        expect(rc_a3 == 0 and "TurnLab.clicks: 1 -> 2" in ans_a3[0].get("turn", {}).get("state_changes", []),
               "auto-started one-shot `GDBLOOD_PLAY_UI_ONLY=1` permanently poisoned follow-up command", (rc_a3, ans_a3, err_a3))
        run_play("key", "Escape")

        # Sticky `play start --ui-only`: skips `dvr.init_baseline()` AND skips state_changes on follow-up commands.
        rc_su, ans_su, err_su = run_play("start", "--ui-only", "--scene", "res://turn_lab.tscn")
        expect(rc_su == 0 and ans_su and not ans_su[0].get("error"), "failed sticky `play start --ui-only`", (rc_su, ans_su, err_su))
        rc_sdiff, ans_sdiff, _ = run_play("diff", "--since", "start")
        expect(rc_sdiff == 1 and "no snapshot named `start`" in ans_sdiff[0].get("error", ""),
               "`play start --ui-only` did not skip `dvr.init_baseline()`", (rc_sdiff, ans_sdiff))
        rc_sc, ans_sc, _ = run_play("click", "Trigger Trace")
        t_sc = ans_sc[0].get("turn", {})
        expect(rc_sc == 0 and t_sc.get("state_changes") == []
               and t_sc.get("visible_modals") == 1
               and any(t.get("decision") == "open_modal" for t in t_sc.get("new_traces", [])),
               "sticky `play start --ui-only` did not persist on follow-up command", (rc_sc, ans_sc))
    finally:
        run_play("stop")
        for path in (blood_file, gd_file, scene_file, GAME / "godot/turn_lab_wiring.gd.uid"):
            path.unlink(missing_ok=True)
    print("ok: `gdblood play` turn deltas and input diagnostics")
    return 0


if __name__ == "__main__":
    sys.exit(main())
