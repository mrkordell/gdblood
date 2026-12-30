#!/usr/bin/env python3
"""Reproducible Blood (debug & release) vs GDScript benchmark runner for gdblood.

Zero shell/Bash runtime dependencies — works on Linux, macOS, and Windows with Python 3,
Blood, and Godot.

Usage:
    python3 benchmarks/run.py
    python3 benchmarks/run.py --runs 7 --warmup 2
    python3 benchmarks/run.py --mode release --only pure_sim,packed_array_upload
    python3 benchmarks/run.py --godot /path/to/godot --json
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import pathlib
import platform
import shutil
import statistics
import subprocess
import sys

BENCH_DIR = pathlib.Path(__file__).resolve().parent
REPO_ROOT = BENCH_DIR.parent
GODOT_DIR = BENCH_DIR / "godot"
ALL_WORKLOADS = (
    "pure_sim",
    "process_ticks",
    "state_edit_read",
    "signal_storm",
    "packed_array_upload",
)


def platform_library_names() -> tuple[str, str]:
    system = platform.system()
    if system == "Windows":
        return "gdblood_bench.debug.dll", "gdblood_bench.dll"
    if system == "Darwin":
        return "libgdblood_bench.debug.dylib", "libgdblood_bench.dylib"
    return "libgdblood_bench.debug.so", "libgdblood_bench.so"


def cli_source_digest() -> str:
    """Matches `gdblood`'s `sha256sum ./*.blood | sha256sum` freshness check without calling Bash."""
    cli_dir = REPO_ROOT / "pkg/gdblood_cli"
    outer = hashlib.sha256()
    for path in sorted(cli_dir.glob("*.blood")):
        file_hash = hashlib.sha256(path.read_bytes()).hexdigest()
        outer.update(f"{file_hash}  ./{path.name}\n".encode("utf-8"))
    return outer.hexdigest()


def find_gdblood_command(explicit: str | None) -> tuple[list[str], dict[str, str]]:
    """Returns `(command_prefix, extra_env)` without requiring Bash."""
    env: dict[str, str] = {}
    if explicit:
        path = pathlib.Path(explicit).resolve()
        if not path.is_file():
            sys.exit(f"benchmarks: --gdblood not found: {path}")
        return [str(path)], env

    is_windows = platform.system() == "Windows"
    exe_name = "gdblood.exe" if is_windows else "gdblood"
    compiled = REPO_ROOT / "pkg/gdblood_cli/.gdblood" / exe_name
    made_from_file = compiled.parent / f"{exe_name}.made-from"
    wanted_digest = cli_source_digest()
    current_digest = made_from_file.read_text(encoding="utf-8").strip() if made_from_file.is_file() else ""
    if compiled.is_file() and os.access(compiled, os.X_OK) and current_digest == wanted_digest:
        env["GDBLOOD_FOLDER"] = str(REPO_ROOT)
        return [str(compiled), "--gdblood", str(REPO_ROOT)], env

    # Build the CLI directly with `blood build` so no shell launcher is needed on any OS.
    blood = os.environ.get("BLOOD") or shutil.which("blood")
    if not blood:
        sys.exit("benchmarks: could not find `blood` (set BLOOD or put it on PATH)")
    out_dir = compiled.parent
    out_dir.mkdir(parents=True, exist_ok=True)
    build_env = os.environ.copy()
    build_env.pop("BLOOD_DB", None)
    build_env.setdefault("BLOOD_TOOLCHAIN", "local")
    tmp_name = f"gdblood.{os.getpid()}.exe" if is_windows else f"gdblood.{os.getpid()}"
    tmp_out = out_dir / tmp_name
    res = subprocess.run(
        [blood, "build", "gdblood_cli.main", "-o", str(tmp_out)],
        cwd=REPO_ROOT / "pkg/gdblood_cli",
        env=build_env,
        capture_output=True,
        text=True,
    )
    if res.returncode != 0:
        sys.exit(f"benchmarks: failed to build gdblood CLI:\n{res.stdout}\n{res.stderr}")
    tmp_out.replace(compiled)
    tmp_note = out_dir / f"{exe_name}.made-from.{os.getpid()}"
    tmp_note.write_text(f"{wanted_digest}\n", encoding="utf-8")
    tmp_note.replace(made_from_file)
    env["GDBLOOD_FOLDER"] = str(REPO_ROOT)
    return [str(compiled), "--gdblood", str(REPO_ROOT)], env


def find_godot(explicit: str | None) -> str:
    candidate = explicit or os.environ.get("GODOT") or shutil.which("godot")
    if not candidate:
        sys.exit("benchmarks: could not find Godot (pass --godot PATH or set GODOT)")
    return candidate


def run_checked(cmd: list[str], cwd: pathlib.Path, env: dict[str, str], label: str) -> subprocess.CompletedProcess[str]:
    proc = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True)
    if proc.returncode != 0:
        sys.exit(
            f"benchmarks: {label} failed (exit {proc.returncode})\n"
            f"command: {' '.join(cmd)}\n"
            f"--- stdout ---\n{proc.stdout}\n"
            f"--- stderr ---\n{proc.stderr}"
        )
    return proc


def build_extension(gdblood_cmd: list[str], env: dict[str, str], mode: str) -> pathlib.Path:
    flag = "--debug" if mode == "debug" else "--release"
    run_checked([*gdblood_cmd, "build", flag], BENCH_DIR, env, f"gdblood build {flag}")
    debug_name, release_name = platform_library_names()
    lib = GODOT_DIR / "bin" / (debug_name if mode == "debug" else release_name)
    if not lib.is_file():
        sys.exit(f"benchmarks: expected built library at {lib}")
    return lib


def stage_release_project(release_lib: pathlib.Path) -> pathlib.Path:
    """Stages a lightweight copy of benchmarks/godot pointing debug keys at the release library.

    Standard Godot editor binaries always load the `*.debug.*` entry from `.gdextension`; staging
    under `benchmarks/.gdblood/release_project` measures true `--release` codegen without touching
    tracked files or `gdblood`'s `.made-from` ownership notes.
    """
    stage_dir = BENCH_DIR / ".gdblood/release_project"
    if stage_dir.exists():
        shutil.rmtree(stage_dir)
    (stage_dir / "bin").mkdir(parents=True)
    shutil.copy2(GODOT_DIR / "project.godot", stage_dir / "project.godot")
    shutil.copy2(GODOT_DIR / "run_benchmarks.gd", stage_dir / "run_benchmarks.gd")
    shutil.copy2(release_lib, stage_dir / "bin" / release_lib.name)

    debug_name, release_name = platform_library_names()
    ext_text = (GODOT_DIR / "gdblood_bench.gdextension").read_text(encoding="utf-8")
    ext_text = ext_text.replace(debug_name, release_name)
    (stage_dir / "gdblood_bench.gdextension").write_text(ext_text, encoding="utf-8")
    (stage_dir / ".godot").mkdir(parents=True, exist_ok=True)
    (stage_dir / ".godot/extension_list.cfg").write_text("res://gdblood_bench.gdextension\n", encoding="utf-8")
    return stage_dir


def ensure_extension_list(project_dir: pathlib.Path) -> None:
    cfg = project_dir / ".godot/extension_list.cfg"
    wanted = "res://gdblood_bench.gdextension\n"
    if cfg.is_file() and cfg.read_text(encoding="utf-8") == wanted:
        return
    cfg.parent.mkdir(parents=True, exist_ok=True)
    cfg.write_text(wanted, encoding="utf-8")


def run_godot_harness(
    godot: str,
    project_dir: pathlib.Path,
    env: dict[str, str],
    mode: str,
    runs: int,
    warmup: int,
    only: str,
    skip_gdscript: bool,
) -> dict:
    ensure_extension_list(project_dir)
    user_args = [f"--runs={runs}", f"--warmup={warmup}", f"--mode={mode}"]
    if only:
        user_args.append(f"--only={only}")
    if skip_gdscript:
        user_args.append("--skip-gdscript")
    proc = run_checked(
        [godot, "--headless", "--path", str(project_dir), "--script", "res://run_benchmarks.gd", "--", *user_args],
        BENCH_DIR,
        env,
        f"godot benchmark ({mode})",
    )
    for line in proc.stdout.splitlines():
        if line.startswith("BENCH_JSON:"):
            return json.loads(line[len("BENCH_JSON:") :])
    sys.exit(
        f"benchmarks: missing BENCH_JSON output from Godot ({mode})\n"
        f"--- stdout ---\n{proc.stdout}\n--- stderr ---\n{proc.stderr}"
    )


def summarize(samples: list[float]) -> dict[str, float]:
    return {
        "median_ms": statistics.median(samples),
        "min_ms": min(samples),
        "max_ms": max(samples),
    }


def fmt_ms(stats: dict[str, float] | None) -> str:
    if not stats:
        return "-"
    return f"{stats['median_ms']:.2f} ms"


def fmt_speedup(gd: dict[str, float] | None, blood: dict[str, float] | None) -> str:
    if not gd or not blood or blood["median_ms"] <= 0.0:
        return "-"
    ratio = gd["median_ms"] / blood["median_ms"]
    return f"{ratio:.2f}x"


def blood_version(env: dict[str, str]) -> str:
    blood = env.get("BLOOD") or shutil.which("blood")
    if not blood:
        return "unknown"
    res = subprocess.run([blood, "--version"], env=env, capture_output=True, text=True)
    return res.stdout.strip() if res.returncode == 0 else "unknown"


def main() -> int:
    parser = argparse.ArgumentParser(description="Run reproducible gdblood Blood vs GDScript benchmarks.")
    parser.add_argument("--mode", choices=("debug", "release", "both"), default="both", help="Blood build mode(s) to measure")
    parser.add_argument("--runs", type=int, default=5, help="Measured iterations per workload (default: 5)")
    parser.add_argument("--warmup", type=int, default=1, help="Warmup iterations per workload (default: 1)")
    parser.add_argument("--only", default="", help=f"Comma-separated subset of: {', '.join(ALL_WORKLOADS)}")
    parser.add_argument("--godot", default=None, help="Path to Godot binary (default: $GODOT or `godot` on PATH)")
    parser.add_argument("--gdblood", default=None, help="Path to gdblood CLI binary (optional)")
    parser.add_argument("--json", action="store_true", help="Emit full machine-readable JSON instead of a Markdown table")
    args = parser.parse_args()

    if args.only:
        unknown = [name for name in args.only.split(",") if name and name not in ALL_WORKLOADS]
        if unknown:
            sys.exit(f"benchmarks: unknown workload(s): {', '.join(unknown)} (valid: {', '.join(ALL_WORKLOADS)})")

    godot = find_godot(args.godot)
    gdblood_cmd, extra_env = find_gdblood_command(args.gdblood)
    env = os.environ.copy()
    env.update(extra_env)

    modes = ("debug", "release") if args.mode == "both" else (args.mode,)
    by_mode: dict[str, dict] = {}
    lib_sizes: dict[str, int] = {}

    for idx, mode in enumerate(modes):
        lib_path = build_extension(gdblood_cmd, env, mode)
        lib_sizes[mode] = lib_path.stat().st_size
        project_dir = GODOT_DIR if mode == "debug" else stage_release_project(lib_path)
        by_mode[mode] = run_godot_harness(
            godot=godot,
            project_dir=project_dir,
            env=env,
            mode=mode,
            runs=args.runs,
            warmup=args.warmup,
            only=args.only,
            skip_gdscript=(idx > 0),
        )

    first_mode = modes[0]
    first_payload = by_mode[first_mode]
    godot_ver = first_payload.get("godot_version", "unknown")
    blood_ver = blood_version(env)

    # Index results by workload name and verify checksums match across debug & release too.
    rows: list[dict] = []
    for entry in first_payload["results"]:
        name = entry["name"]
        row: dict = {
            "name": name,
            "label": entry["label"],
            "gdscript": summarize(entry["gdscript"]["samples_ms"]) if entry.get("gdscript") else None,
            "checksum": entry["blood"]["checksum"],
            "blood": {},
        }
        for mode in modes:
            match = next(r for r in by_mode[mode]["results"] if r["name"] == name)
            if match["blood"]["checksum"] != row["checksum"]:
                sys.exit(
                    f"benchmarks: checksum mismatch across modes for {name}: "
                    f"{first_mode}={row['checksum']} vs {mode}={match['blood']['checksum']}"
                )
            row["blood"][mode] = summarize(match["blood"]["samples_ms"])
        rows.append(row)

    report = {
        "system": f"{platform.system()} {platform.machine()}",
        "blood_version": blood_ver,
        "godot_version": godot_ver,
        "runs": args.runs,
        "warmup": args.warmup,
        "library_bytes": lib_sizes,
        "workloads": rows,
    }

    if args.json:
        print(json.dumps(report, indent=2))
        return 0

    print(f"# gdblood Benchmarks ({report['system']})")
    print(f"- **Blood:** `{blood_ver}`")
    print(f"- **Godot:** `{godot_ver}`")
    print(f"- **Protocol:** {args.warmup} warmup + {args.runs} measured runs (median ms, checksum-verified)")
    print()

    if args.mode == "both":
        print("| Workload | GDScript | Blood (debug) | Blood (release) | Debug vs GD | Release vs GD |")
        print("|---|---:|---:|---:|---:|---:|")
        for r in rows:
            gd = r["gdscript"]
            bd = r["blood"].get("debug")
            br = r["blood"].get("release")
            print(
                f"| {r['label']} | {fmt_ms(gd)} | {fmt_ms(bd)} | {fmt_ms(br)} | "
                f"{fmt_speedup(gd, bd)} | {fmt_speedup(gd, br)} |"
            )
    else:
        m = modes[0]
        print(f"| Workload | GDScript | Blood ({m}) | {m.capitalize()} vs GD |")
        print("|---|---:|---:|---:|")
        for r in rows:
            gd = r["gdscript"]
            bm = r["blood"].get(m)
            print(f"| {r['label']} | {fmt_ms(gd)} | {fmt_ms(bm)} | {fmt_speedup(gd, bm)} |")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
