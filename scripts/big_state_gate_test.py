#!/usr/bin/env python3
"""Permanent Big-State + Non-ASCII Release Gate for gdblood.

Generates a 2-package Blood game (`sim_rules` pure Blood + `gate_game` Godot classes) with:
  - `StadiumNode`: 20,000 `Vec<sim_rules.SeatRecord>` structs, 512 KiB `Vec<u8>` occupancy buffer,
    2,000-entry UTF-8 `Map<str, i64>`, multi-byte UTF-8 `banner: str` crossing 80/120/240/4096B
    boundaries, and plain scalars (`tick`, `cash`, `mode`).
  - `TickerNode`: per-frame `_process` updating `spent_us` and `clock` + 10,000-element `Vec<i64>`.
  - Non-ASCII UI buttons + `LineEdit`.

Enforces hard release caps:
  - < 5.0 s per interactive command (< 10.0 s for first heavy touch)
  - < 60.0 s for full `.play` script run
  - < 1,536 MiB peak Godot RSS (`/proc/<pid>/status` VmRSS/VmHWM)
  - <= 4,096 UTF-8 bytes valid UTF-8 Turn Deltas, scalars before heavy summaries, zero `__gdblood_summary` leaks
  - Full `.play` verbs (`expect`, `expect still`, `keep`, `wait`, non-ASCII `press`/`type`, `step`, `get`, `look`)
  - `gdblood check --quick --json` strict UTF-8 and valid JSON sanity

Usage: big_state_gate_test.py WORK_DIR [GODOT]
"""

from __future__ import annotations

import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import threading
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent

MAX_CMD_SEC = 5.0
MAX_FIRST_HEAVY_SEC = 10.0
MAX_PLAY_RUN_SEC = 60.0
MAX_GODOT_RSS_MIB = 1536.0
MAX_TURN_DELTA_BYTES = 4096

SIM_RULES_PACKAGE = """Package {
    name: "sim_rules"
    deps: [
        Dep { name: "gdblood_state" }
    ]
}
"""

SIM_RULES_BLOOD = """namespace sim_rules

@derive(std.Eq)
pub struct SeatRecord {
    pub section: i64 = 0
    pub row: i64 = 0
    pub seat: i64 = 0
    pub occupied: bool = false
    pub price: i64 = 25
    pub zone: str = "Nord · 席"
}

pub fn build_seats(count: i64) -> Vec<SeatRecord> {
    let out: Vec<SeatRecord> = Vec.with_capacity(count.to_u64())
    for i in 0i64..count {
        out.push(SeatRecord {
            section: i % 16
            row: (i / 16) % 50
            seat: i % 40
            occupied: (i % 3) == 0
            price: 20 + (i % 5) * 10
            zone: if (i % 2) == 0 { "Nord · 3×13" } else { "Süd — €席" }
        })
    }
    out
}

pub fn build_occupancy(size: i64) -> Vec<u8> {
    let out: Vec<u8> = Vec.filled(size.to_u64(), 0u8)
    for i in 0i64..256i64 {
        out[(i * 2048).to_u64()] = (i % 251).to_u8()
    }
    out
}

pub fn build_crowd_map(count: i64) -> Map<str, i64> {
    let out: Map<str, i64> = Map.new()
    for i in 0i64..count {
        out.insert("席_$i·×—€", i * 3 + 1)
    }
    out
}

/// Multi-byte UTF-8 strings placing 2-, 3-, and 4-byte code points right across the
/// 80, 120, 240, and 4096-byte boundaries so naive byte slicing would corrupt UTF-8.
pub fn banner_for(stage: i64) -> str {
    if stage == 0 {
        "3 × 13 · café — €100 席"
    } else if stage == 1 {
        let s = "A"
        for _ in 0..76 { s.push("b") }
        s.push("×—€🏟️·80B_END")
        s
    } else if stage == 2 {
        let s = "C"
        for _ in 0..116 { s.push("d") }
        s.push("席🏟️—×·120B_END")
        s
    } else if stage == 3 {
        let s = "E"
        for _ in 0..236 { s.push("f") }
        s.push("€🏟️席×·240B_END")
        s
    } else {
        let s = ""
        for _ in 0..409 { s.push("0123456789") }
        s.push("abcd席🏟️×—€·4096B_TAIL_日本語_Français")
        s
    }
}

test "sim_rules UTF-8 banners cross 80/120/240/4096B boundaries" {
    assert banner_for(0).contains("×")
    assert banner_for(1).len() > 80
    assert banner_for(2).len() > 120
    assert banner_for(3).len() > 240
    assert banner_for(4).len() > 4096
}
"""

STADIUM_NODE_BLOOD = """namespace gate_game

@derive(gdblood.Class)
pub struct StadiumNode.State {
    pub node: gdblood.Control
    pub seats: Vec<sim_rules.SeatRecord> = []
    pub occupancy_bytes: Vec<u8> = []
    pub crowd_map: Map<str, i64> = Map.new()
    pub banner: str = "3 × 13 · café — €100 席"
    pub tick: i64 = 0
    pub cash: i64 = 1000
    pub mode: str = "ready · 待機"
    pub banner_stage: i64 = 0
}

/// @method
pub fn StadiumNode.populate_all(me: StadiumNode) needs { gdblood.Godot } {
    me.edit_in_place { mut s =>
        s.seats = sim_rules.build_seats(20000)
        s.occupancy_bytes = sim_rules.build_occupancy(524288)
        s.crowd_map = sim_rules.build_crowd_map(2000)
        s.banner_stage = 4
        s.banner = sim_rules.banner_for(4)
        s.tick += 1
        s.cash += 500
        s.mode = "filled · 満席"
    }
}

/// @method
pub fn StadiumNode.mutate_heavy_and_scalars(me: StadiumNode) needs { gdblood.Godot } {
    me.edit_in_place { mut s =>
        if !s.seats.is_empty() {
            s.seats[0].price += 1
        }
        if !s.occupancy_bytes.is_empty() {
            s.occupancy_bytes[0] = ((s.occupancy_bytes[0].to_i64() + 1) % 251).to_u8()
        }
        s.crowd_map.insert("席_0·×—€", s.tick + 10)
        let next = (s.banner_stage + 1) % 5
        s.banner_stage = next
        s.banner = sim_rules.banner_for(next)
        s.tick += 1
        s.cash += 250
        s.mode = "active · 稼働"
    }
}

/// @method
pub fn StadiumNode.mutate_heavy_only(me: StadiumNode) needs { gdblood.Godot } {
    me.edit_in_place { mut s =>
        if !s.seats.is_empty() {
            s.seats[0].price += 1
        }
        if !s.occupancy_bytes.is_empty() {
            s.occupancy_bytes[0] = ((s.occupancy_bytes[0].to_i64() + 1) % 251).to_u8()
        }
        s.crowd_map.insert("席_1·×—€", 999)
    }
}

/// @method
pub fn StadiumNode.mutate_scalars_only(me: StadiumNode) needs { gdblood.Godot } {
    me.edit_in_place { mut s =>
        s.tick += 1
        s.cash += 100
        s.mode = "scalar · 単体"
    }
}

/// @method
pub fn StadiumNode.cycle_banner_boundary(me: StadiumNode) needs { gdblood.Godot } {
    me.edit_in_place { mut s =>
        let next = (s.banner_stage + 1) % 5
        s.banner_stage = next
        s.banner = sim_rules.banner_for(next)
        s.tick += 1
    }
}
"""

TICKER_NODE_BLOOD = """namespace gate_game

@derive(gdblood.Class)
pub struct TickerNode.State {
    pub node: gdblood.Node
    pub spent_us: i64 = 0
    pub clock: i64 = 0
    pub history: Vec<i64> = []
}

pub fn TickerNode._ready(me: TickerNode) needs { gdblood.Godot } {
    me.edit_in_place { mut s =>
        s.history = Vec.with_capacity(10000)
        for i in 0i64..10000i64 {
            s.history.push(i)
        }
    }
}

pub fn TickerNode._process(me: TickerNode, delta: f64) needs { gdblood.Godot } {
    me.edit_in_place { mut s =>
        s.spent_us = (delta * 1000000.0).to_i64()
        s.clock += 1
    }
}
"""

WIRING_GD = """extends Node

@onready var stadium: Node = $"../StadiumNode"

func _ready() -> void:
	$"../FillBtn".pressed.connect(func(): stadium.populate_all())
	$"../StepBtn".pressed.connect(func(): stadium.mutate_heavy_and_scalars())
	$"../HeavyOnlyBtn".pressed.connect(func(): stadium.mutate_heavy_only())
	$"../ScalarBtn".pressed.connect(func(): stadium.mutate_scalars_only())
	$"../BannerBtn".pressed.connect(func(): stadium.cycle_banner_boundary())
"""

MAIN_TSCN = """[gd_scene load_steps=2 format=3]

[ext_resource type="Script" path="res://gate_wiring.gd" id="1"]

[node name="GateStage" type="Control"]
layout_mode = 3
anchors_preset = 15
anchor_right = 1.0
anchor_bottom = 1.0

[node name="StadiumNode" type="StadiumNode" parent="."]

[node name="TickerNode" type="TickerNode" parent="."]

[node name="Wiring" type="Node" parent="."]
script = ExtResource("1")

[node name="StatusLabel" type="Label" parent="."]
offset_left = 40.0
offset_top = 16.0
offset_right = 460.0
offset_bottom = 44.0
text = "3 × 13 tiles · 準備完了"

[node name="FillBtn" type="Button" parent="."]
offset_left = 40.0
offset_top = 60.0
offset_right = 280.0
offset_bottom = 104.0
text = "🏟️ Fill 20k × Seats"

[node name="StepBtn" type="Button" parent="."]
offset_left = 300.0
offset_top = 60.0
offset_right = 540.0
offset_bottom = 104.0
text = "⚡ Step · 3×13 — €"

[node name="HeavyOnlyBtn" type="Button" parent="."]
offset_left = 40.0
offset_top = 120.0
offset_right = 280.0
offset_bottom = 164.0
text = "🔄 Heavy Only — 席"

[node name="ScalarBtn" type="Button" parent="."]
offset_left = 300.0
offset_top = 120.0
offset_right = 540.0
offset_bottom = 164.0
text = "✓ Scalar · Cash €"

[node name="BannerBtn" type="Button" parent="."]
offset_left = 40.0
offset_top = 180.0
offset_right = 340.0
offset_bottom = 224.0
text = "📝 Cycle UTF-8 · 80/120/240/4K"

[node name="SearchBox" type="LineEdit" parent="."]
offset_left = 40.0
offset_top = 244.0
offset_right = 360.0
offset_bottom = 288.0
placeholder_text = "Поиск · 検索"
"""

PLAY_SCRIPT = """start --headless --scene res://main.tscn
expect still $StadiumNode.tick == 0
expect still $StadiumNode.banner == "3 × 13 · café — €100 席"
look
get $StadiumNode.cash
press "🏟️ Fill 20k × Seats"
expect $StadiumNode.tick == 1
expect $StadiumNode.cash == 1500
expect $StadiumNode.mode == "filled · 満席"
press "⚡ Step · 3×13 — €"
expect $StadiumNode.tick == 2
expect $StadiumNode.cash == 1750
expect still $StadiumNode.banner != ""
press "📝 Cycle UTF-8 · 80/120/240/4K"
expect $StadiumNode.tick == 3
click SearchBox
type 3 × 13 — café € 席
expect $SearchBox.text == "3 × 13 — café € 席"
keep clock_before = $TickerNode.clock
step 3
wait $TickerNode.clock > clock_before "ticker clock advances past clock_before"
expect $TickerNode.clock > clock_before
get $TickerNode.clock
"""


def fail(msg: str, details: object = "") -> None:
    suffix = f"\n{details}" if details != "" else ""
    sys.exit(f"scripts/big_state_gate_test.py: FAIL: {msg}{suffix}")


def strict_utf8(data: bytes, label: str) -> str:
    try:
        text = data.decode("utf-8", errors="strict")
    except UnicodeDecodeError as exc:
        fail(f"{label} emitted invalid UTF-8: {exc}", data[:512])
    if "\ufffd" in text:
        fail(f"{label} emitted Unicode replacement character U+FFFD", text[:512])
    return text


def sample_godot_rss_kib(project_dir: pathlib.Path) -> tuple[int, int]:
    """Returns `(max_rss_kib, max_hwm_kib)` across live Godot processes using `project_dir`."""
    marker = str(project_dir).encode("utf-8")
    max_rss = 0
    max_hwm = 0
    proc_root = pathlib.Path("/proc")
    if not proc_root.is_dir():
        return (0, 0)
    my_pid = os.getpid()
    for entry in proc_root.iterdir():
        if not entry.name.isdigit():
            continue
        pid = int(entry.name)
        if pid == my_pid:
            continue
        try:
            cmdline = (entry / "cmdline").read_bytes()
        except OSError:
            continue
        if marker not in cmdline:
            continue
        argv0 = cmdline.split(b"\0", 1)[0].lower()
        if b"godot" not in argv0 and b"godot" not in cmdline.lower():
            continue
        try:
            status = (entry / "status").read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        m_rss = re.search(r"^VmRSS:\s+(\d+)\s+kB", status, re.M)
        m_hwm = re.search(r"^VmHWM:\s+(\d+)\s+kB", status, re.M)
        if m_rss:
            max_rss = max(max_rss, int(m_rss.group(1)))
        if m_hwm:
            max_hwm = max(max_hwm, int(m_hwm.group(1)))
    return (max_rss, max_hwm)


class RssMonitor:
    def __init__(self, project_dir: pathlib.Path) -> None:
        self.project_dir = project_dir
        self.peak_kib = 0
        self._stop = threading.Event()
        self._thread = threading.Thread(target=self._run, daemon=True)

    def _run(self) -> None:
        while not self._stop.is_set():
            self.sample_now()
            self._stop.wait(0.05)

    def sample_now(self) -> None:
        rss, hwm = sample_godot_rss_kib(self.project_dir)
        self.peak_kib = max(self.peak_kib, rss, hwm)

    def start(self) -> None:
        self._thread.start()

    def stop(self) -> float:
        self._stop.set()
        self._thread.join(timeout=2.0)
        self.sample_now()
        return self.peak_kib / 1024.0


def run_raw(cmd: list[str], cwd: pathlib.Path, env: dict[str, str], timeout: float, label: str) -> tuple[int, str, str, float]:
    t0 = time.monotonic()
    proc = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, timeout=timeout)
    elapsed = time.monotonic() - t0
    stdout = strict_utf8(proc.stdout, f"{label} stdout")
    stderr = strict_utf8(proc.stderr, f"{label} stderr")
    return proc.returncode, stdout, stderr, elapsed


def create_gate_game(work: pathlib.Path, env: dict[str, str]) -> pathlib.Path:
    game = work / "gate_game"
    if game.exists():
        shutil.rmtree(game)
    rc, out, err, _ = run_raw([str(ROOT / "gdblood"), "new", str(game)], ROOT, env, 120.0, "gdblood new")
    if rc != 0:
        fail("gdblood new failed", (rc, out, err))

    # Add pure Blood `sim_rules` package (no engine dependency).
    sim_dir = game / "sim_rules"
    sim_dir.mkdir(exist_ok=True)
    (sim_dir / "package.blood").write_text(SIM_RULES_PACKAGE, encoding="utf-8")
    (sim_dir / "rules.blood").write_text(SIM_RULES_BLOOD, encoding="utf-8")

    # Populate `gate_game` Godot classes and wire `sim_rules` dependency.
    own_dir = game / "gate_game"
    (own_dir / "main.blood").unlink(missing_ok=True)
    (own_dir / "stadium_node.blood").write_text(STADIUM_NODE_BLOOD, encoding="utf-8")
    (own_dir / "ticker_node.blood").write_text(TICKER_NODE_BLOOD, encoding="utf-8")

    manifest = own_dir / "package.blood"
    manifest_text = manifest.read_text(encoding="utf-8")
    if '"sim_rules"' not in manifest_text:
        manifest.write_text(
            manifest_text.replace("    deps: [\n", '    deps: [\n        Dep { name: "sim_rules" }\n', 1),
            encoding="utf-8",
        )
    ws = game / "workspace.blood"
    ws_text = ws.read_text(encoding="utf-8")
    if '"sim_rules"' not in ws_text:
        ws.write_text(
            ws_text.replace('        "gate_game"\n', '        "sim_rules"\n        "gate_game"\n', 1),
            encoding="utf-8",
        )

    (game / "godot/gate_wiring.gd").write_text(WIRING_GD, encoding="utf-8")
    (game / "godot/main.tscn").write_text(MAIN_TSCN, encoding="utf-8")
    return game


def validate_turn_delta(ans: dict, label: str, require_scalars_before_summaries: bool = False) -> None:
    raw = json.dumps(ans, ensure_ascii=False)
    if "__gdblood_summary" in raw:
        fail(f"{label}: leaked internal __gdblood_summary marker", raw[:600])
    turn = ans.get("turn")
    if not isinstance(turn, dict):
        fail(f"{label}: missing turn delta object", ans)
    changes = turn.get("state_changes", [])
    if not isinstance(changes, list):
        fail(f"{label}: turn.state_changes is not a list", ans)
    total_bytes = 0
    for line in changes:
        if not isinstance(line, str):
            fail(f"{label}: non-string state_change entry", changes)
        encoded = line.encode("utf-8", errors="strict")
        if "\ufffd" in line:
            fail(f"{label}: U+FFFD replacement char in state_change", line)
        total_bytes += len(encoded)
    if total_bytes > MAX_TURN_DELTA_BYTES:
        fail(f"{label}: Turn Delta exceeded {MAX_TURN_DELTA_BYTES} UTF-8 bytes ({total_bytes} B)", changes)
    if require_scalars_before_summaries:
        scalar_idxs = [
            i for i, s in enumerate(changes)
            if s.startswith(("StadiumNode.tick:", "StadiumNode.cash:", "StadiumNode.mode:", "StadiumNode.banner_stage:"))
            and " -> " in s
        ]
        summary_idxs = [
            i for i, s in enumerate(changes)
            if ": changed, " in s or ": changed (" in s
        ]
        if not scalar_idxs:
            fail(f"{label}: expected StadiumNode scalar changes in Turn Delta", changes)
        if summary_idxs and max(scalar_idxs) >= min(summary_idxs):
            fail(f"{label}: scalar changes were not ordered before heavy summaries", changes)


def main() -> int:
    if len(sys.argv) < 2:
        sys.exit("usage: big_state_gate_test.py WORK_DIR [GODOT]")
    work = pathlib.Path(sys.argv[1]).resolve()
    work.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    if len(sys.argv) >= 3 and sys.argv[2]:
        godot = shutil.which(sys.argv[2]) or sys.argv[2]
        env["GODOT"] = os.path.realpath(godot) if os.path.exists(godot) else godot
    if not env.get("GODOT"):
        sys.exit("big_state_gate_test.py: GODOT must be passed as arg 2 or set in environment")
    max_fps = env.get("GDBLOOD_MAX_FPS") or env.get("MAX_FPS") or "10"

    game = create_gate_game(work, env)
    gdblood = str(game / "gdblood/gdblood")
    project_dir = game / "godot"

    # 1. `gdblood check --quick --json` strict UTF-8 and valid JSON sanity.
    rc, out, err, check_sec = run_raw([gdblood, "check", "--quick", "--json"], game, env, 300.0, "check --quick --json")
    if rc != 0:
        fail("gdblood check --quick --json failed", (rc, out, err))
    try:
        check_data = json.loads(out)
    except json.JSONDecodeError as exc:
        fail(f"gdblood check --quick --json emitted invalid JSON: {exc}", out[:600])
    problems = check_data.get("problems", []) if isinstance(check_data, dict) else []
    if any(p.get("kind") != "warning" and p.get("severity", "error") == "error" for p in problems if isinstance(p, dict)):
        fail("gdblood check --quick --json reported unexpected problems", check_data)

    # 2. Build debug extension before interactive timing so build cost is measured separately.
    rc, out, err, build_sec = run_raw([gdblood, "build", "--debug"], game, env, 600.0, "build --debug")
    if rc != 0:
        fail("gdblood build --debug failed", (rc, out, err))

    def run_play(*words: str, cap: float = MAX_CMD_SEC, label: str = "") -> tuple[list[dict], float]:
        cmd = [gdblood, "play", "--json"]
        if words and words[0] == "start":
            words = ("start", "--headless", "--max-fps", max_fps, *words[1:])
        cmd.extend(words)
        tag = label or " ".join(words)
        rc_p, out_p, err_p, elapsed_p = run_raw(cmd, game, env, max(cap * 4.0, 60.0), f"play {tag}")
        if rc_p != 0:
            fail(f"`gdblood play {tag}` failed (rc={rc_p})", (out_p, err_p))
        try:
            parsed = [json.loads(line) for line in out_p.splitlines() if line.strip()]
        except json.JSONDecodeError as exc:
            fail(f"`gdblood play {tag}` emitted invalid JSON: {exc}", out_p[:600])
        if not parsed or parsed[0].get("error"):
            fail(f"`gdblood play {tag}` returned error payload", parsed)
        if "__gdblood_summary" in out_p:
            fail(f"`gdblood play {tag}` leaked __gdblood_summary", out_p[:600])
        if elapsed_p >= cap:
            fail(f"`gdblood play {tag}` took {elapsed_p:.2f}s >= cap {cap:.2f}s", parsed)
        return parsed, elapsed_p

    # 3. Interactive session: measure latency, Turn Delta caps, UTF-8 boundaries, and RSS.
    interactive_monitor = RssMonitor(project_dir)
    interactive_monitor.start()
    max_interactive_sec = 0.0
    first_heavy_sec = 0.0
    try:
        run_play("start", "--scene", "res://main.tscn", cap=60.0, label="start")
        interactive_monitor.sample_now()

        ans_look, dt = run_play("look", label="look")
        max_interactive_sec = max(max_interactive_sec, dt)
        if "🏟️ Fill 20k × Seats" not in json.dumps(ans_look, ensure_ascii=False):
            fail("`look` did not preserve non-ASCII button label", ans_look)

        ans_banner, dt = run_play("get", "$StadiumNode.banner", label="get initial banner")
        max_interactive_sec = max(max_interactive_sec, dt)
        if ans_banner[0].get("value") != "3 × 13 · café — €100 席":
            fail("initial non-ASCII banner mismatch", ans_banner)

        # First heavy touch: populates 20k SeatRecord structs + 512 KiB Vec<u8> + 2k UTF-8 Map + >4096B UTF-8 banner.
        ans_fill, first_heavy_sec = run_play("press", "🏟️ Fill 20k × Seats", cap=MAX_FIRST_HEAVY_SEC, label="first heavy touch")
        validate_turn_delta(ans_fill[0], "first heavy touch", require_scalars_before_summaries=True)
        interactive_monitor.sample_now()

        # Mutate heavy + scalars simultaneously (< 5.0 s).
        ans_step, dt = run_play("press", "⚡ Step · 3×13 — €", label="mutate heavy+scalars")
        max_interactive_sec = max(max_interactive_sec, dt)
        validate_turn_delta(ans_step[0], "mutate heavy+scalars", require_scalars_before_summaries=True)

        # Cycle through all 4 multi-byte UTF-8 boundary lengths (80B, 120B, 240B, 4096B+).
        for i in range(4):
            ans_b, dt = run_play("press", "📝 Cycle UTF-8 · 80/120/240/4K", label=f"cycle UTF-8 boundary #{i + 1}")
            max_interactive_sec = max(max_interactive_sec, dt)
            validate_turn_delta(ans_b[0], f"cycle UTF-8 boundary #{i + 1}", require_scalars_before_summaries=True)

        # Heavy-only mutation hits heavy-field shortcut (< 5.0 s).
        ans_heavy, dt = run_play("press", "🔄 Heavy Only — 席", label="mutate heavy only")
        max_interactive_sec = max(max_interactive_sec, dt)
        validate_turn_delta(ans_heavy[0], "mutate heavy only", require_scalars_before_summaries=False)

        # Scalar-only mutation (< 5.0 s).
        ans_scalar, dt = run_play("press", "✓ Scalar · Cash €", label="mutate scalars only")
        max_interactive_sec = max(max_interactive_sec, dt)
        validate_turn_delta(ans_scalar[0], "mutate scalars only", require_scalars_before_summaries=True)

        # Non-ASCII LineEdit typing (< 5.0 s).
        _, dt = run_play("click", "SearchBox", label="click SearchBox")
        max_interactive_sec = max(max_interactive_sec, dt)
        _, dt = run_play("type", "3 × 13 — café € 席", label="type non-ASCII")
        max_interactive_sec = max(max_interactive_sec, dt)
        ans_typed, dt = run_play("get", "$SearchBox.text", label="get SearchBox.text")
        max_interactive_sec = max(max_interactive_sec, dt)
        if ans_typed[0].get("value") != "3 × 13 — café € 席":
            fail("non-ASCII `type` did not round-trip into SearchBox", ans_typed)

        # Frame stepping with per-frame TickerNode + 10k Vec<i64> (< 5.0 s).
        ans_frames, dt = run_play("step", "5", label="step 5")
        max_interactive_sec = max(max_interactive_sec, dt)
        validate_turn_delta(ans_frames[0], "step 5", require_scalars_before_summaries=False)

        # `diff --since start` and `diff --since -1` must never leak `__gdblood_summary`.
        for diff_args in (("diff", "--since", "start"), ("diff", "--since", "-1")):
            _, dt = run_play(*diff_args, label=" ".join(diff_args))
            max_interactive_sec = max(max_interactive_sec, dt)

        interactive_monitor.sample_now()
    finally:
        subprocess.run([gdblood, "play", "stop"], cwd=game, env=env, capture_output=True, timeout=30)
        interactive_peak_mib = interactive_monitor.stop()

    if interactive_peak_mib >= MAX_GODOT_RSS_MIB:
        fail(f"interactive Godot peak RSS {interactive_peak_mib:.1f} MiB >= cap {MAX_GODOT_RSS_MIB:.1f} MiB")

    # 4. Full `.play` script run with all verbs and background RSS monitor (< 60.0 s).
    play_file = game / "big_state_gate.play"
    play_file.write_text(PLAY_SCRIPT, encoding="utf-8")
    run_monitor = RssMonitor(project_dir)
    run_monitor.start()
    try:
        rc_r, out_r, err_r, play_run_sec = run_raw(
            [gdblood, "play", "--json", "run", "--max-fps", max_fps, str(play_file)],
            game,
            env,
            max(MAX_PLAY_RUN_SEC * 2.0, 120.0),
            "play run big_state_gate.play",
        )
    finally:
        run_peak_mib = run_monitor.stop()

    if rc_r != 0:
        fail(f"`gdblood play run` failed (rc={rc_r})", (out_r, err_r))
    if "__gdblood_summary" in out_r:
        fail("`gdblood play run` leaked __gdblood_summary", out_r[:600])
    try:
        run_results = [json.loads(line) for line in out_r.splitlines() if line.strip()]
    except json.JSONDecodeError as exc:
        fail(f"`gdblood play run` emitted invalid JSON: {exc}", out_r[:600])
    if not run_results or run_results[0].get("is_passed") is not True:
        fail("`gdblood play run` did not pass", run_results)
    if play_run_sec >= MAX_PLAY_RUN_SEC:
        fail(f"`gdblood play run` took {play_run_sec:.2f}s >= cap {MAX_PLAY_RUN_SEC:.2f}s", run_results)
    peak_rss_mib = max(interactive_peak_mib, run_peak_mib)
    if pathlib.Path("/proc").is_dir() and peak_rss_mib <= 0.0:
        fail("failed to measure Godot RSS from /proc/<pid>/status (peak_rss_mib=0.0)")
    if peak_rss_mib >= MAX_GODOT_RSS_MIB:
        fail(f"Godot peak RSS {peak_rss_mib:.1f} MiB >= cap {MAX_GODOT_RSS_MIB:.1f} MiB")

    print(
        f"measured: big-state-gate: check={check_sec:.2f}s, build={build_sec:.2f}s, "
        f"first_heavy={first_heavy_sec:.2f}s (<{MAX_FIRST_HEAVY_SEC:.0f}s), "
        f"max_cmd={max_interactive_sec:.2f}s (<{MAX_CMD_SEC:.0f}s), "
        f"play_run={play_run_sec:.2f}s (<{MAX_PLAY_RUN_SEC:.0f}s), "
        f"peak_rss={peak_rss_mib:.1f}MiB (<{MAX_GODOT_RSS_MIB:.0f}MiB)"
    )
    print("ok: big-state and non-ASCII release gate passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
