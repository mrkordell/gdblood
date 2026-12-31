#!/usr/bin/env python3
"""Reproducible 4-language benchmark runner for gdblood:
Typed GDScript vs C# (.NET) vs Rust (gdext) vs Blood (gdblood).

Zero shell/Bash runtime dependencies — works on Linux, macOS, and Windows with Python 3,
Blood, Godot, and optionally Cargo (Rust) and .NET SDK (C#). Missing optional toolchains
are gracefully skipped.

Usage:
    python3 benchmarks/run.py
    python3 benchmarks/run.py --langs gdscript,blood,csharp,rust --suite all
    python3 benchmarks/run.py --mode release --runs 7 --warmup 2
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
import tempfile
import time

BENCH_DIR = pathlib.Path(__file__).resolve().parent
REPO_ROOT = BENCH_DIR.parent
GODOT_DIR = BENCH_DIR / "godot"
RUST_DIR = BENCH_DIR / "rust"
CSHARP_DIR = BENCH_DIR / "csharp"

ALL_LANGS = ("gdscript", "blood", "csharp", "rust")
ALL_WORKLOADS = (
    "pure_sim",
    "process_ticks",
    "state_edit_read",
    "signal_storm",
    "packed_array_upload",
)


def platform_lib_names(stem: str) -> tuple[str, str]:
    system = platform.system()
    if system == "Windows":
        return f"{stem}.debug.dll", f"{stem}.dll"
    if system == "Darwin":
        return f"lib{stem}.debug.dylib", f"lib{stem}.dylib"
    return f"lib{stem}.debug.so", f"lib{stem}.so"


def rust_cargo_lib_name() -> str:
    system = platform.system()
    if system == "Windows":
        return "gdblood_rust_bench.dll"
    if system == "Darwin":
        return "libgdblood_rust_bench.dylib"
    return "libgdblood_rust_bench.so"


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


def tool_version(cmd: list[str], env: dict[str, str]) -> str:
    try:
        res = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=30)
    except OSError:
        return ""
    if res.returncode != 0:
        return ""
    return (res.stdout or res.stderr).strip().splitlines()[0] if (res.stdout or res.stderr).strip() else ""


def godot_has_dotnet(godot: str, env: dict[str, str]) -> bool:
    ver = tool_version([godot, "--version"], env)
    return "mono" in ver.lower()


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


def run_timed_cmd(cmd: list[str], cwd: pathlib.Path, env: dict[str, str], expect_ok: bool, label: str) -> float:
    t0 = time.perf_counter()
    proc = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True)
    dt_ms = (time.perf_counter() - t0) * 1000.0
    if expect_ok and proc.returncode != 0:
        sys.exit(
            f"benchmarks: {label} failed (exit {proc.returncode})\n"
            f"command: {' '.join(cmd)}\n"
            f"--- stdout ---\n{proc.stdout}\n"
            f"--- stderr ---\n{proc.stderr}"
        )
    if not expect_ok and proc.returncode == 0:
        sys.exit(f"benchmarks: {label} unexpectedly succeeded (expected type error)\n--- stdout ---\n{proc.stdout}")
    return dt_ms


def stage_plain_project(name: str) -> pathlib.Path:
    stage_dir = BENCH_DIR / ".gdblood" / name
    if stage_dir.exists():
        shutil.rmtree(stage_dir)
    stage_dir.mkdir(parents=True)
    shutil.copy2(GODOT_DIR / "project.godot", stage_dir / "project.godot")
    shutil.copy2(GODOT_DIR / "run_benchmarks.gd", stage_dir / "run_benchmarks.gd")
    return stage_dir


def stage_gdextension_project(name: str, ext_file: str, lib_path: pathlib.Path, stem: str) -> pathlib.Path:
    stage_dir = stage_plain_project(name)
    (stage_dir / "bin").mkdir(parents=True)
    debug_name, release_name = platform_lib_names(stem)
    shutil.copy2(lib_path, stage_dir / "bin" / debug_name)
    ext_text = (GODOT_DIR / ext_file).read_text(encoding="utf-8")
    ext_text = ext_text.replace(release_name, debug_name)
    (stage_dir / ext_file).write_text(ext_text, encoding="utf-8")
    (stage_dir / ".godot").mkdir(parents=True, exist_ok=True)
    (stage_dir / ".godot/extension_list.cfg").write_text(f"res://{ext_file}\n", encoding="utf-8")
    return stage_dir


def stage_csharp_project(name: str, env: dict[str, str], config: str = "Release") -> pathlib.Path:
    stage_dir = stage_plain_project(name)
    (stage_dir / ".editorconfig").write_text("root = true\n", encoding="utf-8")
    proj_text = (
        "; Engine configuration file.\n"
        "config_version=5\n\n"
        "[application]\n\n"
        'config/name="gdblood C# Benchmarks"\n'
        'config/features=PackedStringArray("4.7", "C#")\n\n'
        "[dotnet]\n\n"
        'project/assembly_name="GdbloodBenchCSharp"\n'
    )
    (stage_dir / "project.godot").write_text(proj_text, encoding="utf-8")
    for src in CSHARP_DIR.iterdir():
        if src.is_file() and src.suffix in (".cs", ".csproj"):
            shutil.copy2(src, stage_dir / src.name)
    dotnet = shutil.which("dotnet")
    assert dotnet is not None
    build_env = env.copy()
    build_env["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1"
    run_checked(
        [dotnet, "build", str(stage_dir / "GdbloodBenchCSharp.csproj"), "-c", config, "-nodeReuse:false"],
        stage_dir,
        build_env,
        f"dotnet build -c {config}",
    )
    # Godot editor binaries always load `.godot/mono/temp/bin/Debug/<Assembly>.dll`;
    # mirror the compiled Release assembly there so Godot runs true Release IL + RyuJIT.
    if config == "Release":
        rel_bin = stage_dir / ".godot/mono/temp/bin/Release"
        dbg_bin = stage_dir / ".godot/mono/temp/bin/Debug"
        if dbg_bin.exists():
            shutil.rmtree(dbg_bin)
        shutil.copytree(rel_bin, dbg_bin)
    return stage_dir


def build_blood_extension(gdblood_cmd: list[str], env: dict[str, str], mode: str) -> pathlib.Path:
    flag = "--debug" if mode == "debug" else "--release"
    run_checked([*gdblood_cmd, "build", flag], BENCH_DIR, env, f"gdblood build {flag}")
    debug_name, release_name = platform_lib_names("gdblood_bench")
    lib = GODOT_DIR / "bin" / (debug_name if mode == "debug" else release_name)
    if not lib.is_file():
        sys.exit(f"benchmarks: expected built Blood library at {lib}")
    return lib


def cargo_build_cmd(cargo: str, mode: str, extra: list[str] | None = None) -> list[str]:
    cmd = [cargo, "build"]
    if mode == "release":
        cmd.append("--release")
    if extra:
        cmd.extend(extra)
    return cmd


def run_cargo_checked(cargo: str, args: list[str], cwd: pathlib.Path, env: dict[str, str], label: str) -> None:
    # Prefer --offline when crates are cached; fall back to online if cache is incomplete.
    offline = subprocess.run([cargo, *args, "--offline"], cwd=cwd, env=env, capture_output=True, text=True)
    if offline.returncode == 0:
        return
    run_checked([cargo, *args], cwd, env, label)


def build_rust_extension(cargo: str, env: dict[str, str], mode: str) -> pathlib.Path:
    args = ["build", "--release"] if mode == "release" else ["build"]
    run_cargo_checked(cargo, args, RUST_DIR, env, f"cargo build ({mode})")
    target_dir = pathlib.Path(env.get("CARGO_TARGET_DIR") or (RUST_DIR / "target"))
    profile_dir = "release" if mode == "release" else "debug"
    lib = target_dir / profile_dir / rust_cargo_lib_name()
    if not lib.is_file():
        sys.exit(f"benchmarks: expected built Rust library at {lib}")
    return lib


def run_godot_harness(
    godot: str,
    project_dir: pathlib.Path,
    env: dict[str, str],
    lang: str,
    mode: str,
    runs: int,
    warmup: int,
    only: str,
) -> dict:
    user_args = [f"--lang={lang}", f"--mode={mode}", f"--runs={runs}", f"--warmup={warmup}"]
    if only:
        user_args.append(f"--only={only}")
    proc = run_checked(
        [godot, "--headless", "--path", str(project_dir), "--script", "res://run_benchmarks.gd", "--", *user_args],
        BENCH_DIR,
        env,
        f"godot benchmark ({lang} {mode})",
    )
    for line in proc.stdout.splitlines():
        if line.startswith("BENCH_JSON:"):
            return json.loads(line[len("BENCH_JSON:") :])
    sys.exit(
        f"benchmarks: missing BENCH_JSON output from Godot ({lang} {mode})\n"
        f"--- stdout ---\n{proc.stdout}\n--- stderr ---\n{proc.stderr}"
    )


def run_build_speed_suite(
    langs: list[str],
    modes: tuple[str, ...],
    jobs: int,
    gdblood_cmd: list[str],
    godot: str,
    cargo: str | None,
    dotnet: str | None,
    env: dict[str, str],
) -> list[dict]:
    """Measures cold build, warm 1-line body edit rebuild, and warm 1-line type-error feedback.

    Every language uses isolated fresh build caches/stores for Cold Debug and Cold Release,
    the same `--jobs N` parallelism cap (`BLOOD_JOBS`, `CARGO_BUILD_JOBS`, `dotnet -m:N`),
    and a 1-line edit inside the Godot-linked extension package (`bench_runner.blood`,
    `src/lib.rs`, `CsStateNode.cs`, `run_benchmarks.gd`).
    """
    work_root = BENCH_DIR / ".gdblood/build_bench"
    if work_root.exists():
        shutil.rmtree(work_root)
    work_root.mkdir(parents=True)
    rows: list[dict] = []

    if "blood" in langs:
        with tempfile.TemporaryDirectory(prefix="gdblood-bench-cache-") as tmp_cache_root:
            cache_root = pathlib.Path(tmp_cache_root)

            def make_blood_copy(sub: str) -> tuple[pathlib.Path, dict[str, str]]:
                d = work_root / sub
                d.mkdir(parents=True)
                shutil.copy2(BENCH_DIR / "workspace.blood", d / "workspace.blood")
                shutil.copytree(BENCH_DIR / "bench_rules", d / "bench_rules")
                shutil.copytree(BENCH_DIR / "gdblood_bench", d / "gdblood_bench")
                (d / "godot").mkdir()
                shutil.copy2(GODOT_DIR / "project.godot", d / "godot/project.godot")
                shutil.copy2(GODOT_DIR / "gdblood_bench.gdextension", d / "godot/gdblood_bench.gdextension")
                # Blood forbids cache directories inside the git checkout, so isolate each
                # cold-build store under a fresh temporary directory outside the repo.
                cache_dir = cache_root / sub
                cache_dir.mkdir(parents=True)
                e = env.copy()
                e["GDBLOOD_SHARED"] = "0"
                e["BLOOD_JOBS"] = str(jobs)
                e["XDG_CACHE_HOME"] = str(cache_dir)
                e["BLOOD_CACHE_DIR"] = str(cache_dir / "blood")
                # Clear BLOOD_DB so Blood creates separate stores for `d` and `d/.gdblood/edit_check` inside `cache_dir`.
                e.pop("BLOOD_DB", None)
                e.pop("GDBLOOD_CACHE_DIR", None)
                if platform.system() == "Windows":
                    e["LOCALAPPDATA"] = str(cache_dir)
                return d, e

            entry: dict = {"lang": "Blood (gdblood)"}

            # Separate clean folders + isolated Blood caches for honest Cold Debug and Cold Release builds.
            b_dbg_pair = make_blood_copy("blood_debug") if "debug" in modes else None
            b_rel_pair = make_blood_copy("blood_release") if "release" in modes else None
            if b_dbg_pair is not None:
                b_dbg, b_env = b_dbg_pair
                entry["cold_debug_ms"] = run_timed_cmd([*gdblood_cmd, "build", "--debug"], b_dbg, b_env, True, "blood cold debug")
                runner_file = b_dbg / "gdblood_bench/bench_runner.blood"
                orig_runner = runner_file.read_text(encoding="utf-8")
                runner_file.write_text(orig_runner.replace("s.energy = 1000", "s.energy = 1001"), encoding="utf-8")
                entry["warm_debug_ms"] = run_timed_cmd([*gdblood_cmd, "build", "--debug"], b_dbg, b_env, True, "blood warm debug")
                runner_file.write_text(orig_runner, encoding="utf-8")
            if b_rel_pair is not None:
                b_rel, b_env = b_rel_pair
                entry["cold_release_ms"] = run_timed_cmd([*gdblood_cmd, "build", "--release"], b_rel, b_env, True, "blood cold release")
                runner_file = b_rel / "gdblood_bench/bench_runner.blood"
                orig_runner = runner_file.read_text(encoding="utf-8")
                runner_file.write_text(orig_runner.replace("s.energy = 1000", "s.energy = 1002"), encoding="utf-8")
                entry["warm_release_ms"] = run_timed_cmd([*gdblood_cmd, "build", "--release"], b_rel, b_env, True, "blood warm release")
                runner_file.write_text(orig_runner, encoding="utf-8")

            b_chk, b_chk_env = b_dbg_pair or b_rel_pair or make_blood_copy("blood_check")
            run_checked([*gdblood_cmd, "check", "--quick"], b_chk, b_chk_env, "blood check warmup")
            runner_file = b_chk / "gdblood_bench/bench_runner.blood"
            orig_runner = runner_file.read_text(encoding="utf-8")
            runner_file.write_text(orig_runner.replace("s.energy = 1000", 's.energy = "bad"'), encoding="utf-8")
            entry["type_error_ms"] = run_timed_cmd([*gdblood_cmd, "check", "--quick"], b_chk, b_chk_env, False, "blood type error")
            runner_file.write_text(orig_runner, encoding="utf-8")
            rows.append(entry)

    if "rust" in langs and cargo:
        def make_rust_copy(sub: str) -> tuple[pathlib.Path, dict[str, str]]:
            d = work_root / sub
            shutil.copytree(RUST_DIR, d, ignore=shutil.ignore_patterns("target"))
            e = env.copy()
            e["CARGO_TARGET_DIR"] = str(d / "target")
            e["CARGO_BUILD_JOBS"] = str(jobs)
            return d, e

        entry = {"lang": "Rust (gdext)"}
        r_dbg_pair = make_rust_copy("rust_debug") if "debug" in modes else None
        r_rel_pair = make_rust_copy("rust_release") if "release" in modes else None
        probe_dir, probe_env = r_dbg_pair or r_rel_pair or make_rust_copy("rust_check")
        offline_flag = ["--offline"] if subprocess.run(
            [cargo, "metadata", "--offline", "--format-version=1"], cwd=probe_dir, env=probe_env, capture_output=True
        ).returncode == 0 else []

        if r_dbg_pair is not None:
            r_dir, r_env = r_dbg_pair
            entry["cold_debug_ms"] = run_timed_cmd([cargo, "build", *offline_flag], r_dir, r_env, True, "rust cold debug")
            lib_rs = r_dir / "src/lib.rs"
            orig_rs = lib_rs.read_text(encoding="utf-8")
            lib_rs.write_text(orig_rs.replace("self.energy = 1000;", "self.energy = 1001;"), encoding="utf-8")
            entry["warm_debug_ms"] = run_timed_cmd([cargo, "build", *offline_flag], r_dir, r_env, True, "rust warm debug")
            lib_rs.write_text(orig_rs, encoding="utf-8")
        if r_rel_pair is not None:
            r_dir, r_env = r_rel_pair
            entry["cold_release_ms"] = run_timed_cmd([cargo, "build", "--release", *offline_flag], r_dir, r_env, True, "rust cold release")
            lib_rs = r_dir / "src/lib.rs"
            orig_rs = lib_rs.read_text(encoding="utf-8")
            lib_rs.write_text(orig_rs.replace("self.energy = 1000;", "self.energy = 1002;"), encoding="utf-8")
            entry["warm_release_ms"] = run_timed_cmd([cargo, "build", "--release", *offline_flag], r_dir, r_env, True, "rust warm release")
            lib_rs.write_text(orig_rs, encoding="utf-8")

        # Warm `cargo check` metadata before measuring warm 1-line type-error feedback.
        c_dir, c_env = r_dbg_pair or r_rel_pair or make_rust_copy("rust_check")
        run_checked([cargo, "check", *offline_flag], c_dir, c_env, "rust check warmup")
        lib_rs = c_dir / "src/lib.rs"
        orig_rs = lib_rs.read_text(encoding="utf-8")
        lib_rs.write_text(orig_rs.replace("self.energy = 1000;", 'self.energy = "bad";'), encoding="utf-8")
        entry["type_error_ms"] = run_timed_cmd([cargo, "check", *offline_flag], c_dir, c_env, False, "rust type error")
        lib_rs.write_text(orig_rs, encoding="utf-8")
        rows.append(entry)

    if "csharp" in langs and dotnet:
        def make_csharp_copy(sub: str) -> tuple[pathlib.Path, str]:
            d = work_root / sub
            d.mkdir(parents=True)
            (d / ".editorconfig").write_text("root = true\n", encoding="utf-8")
            shutil.copy2(GODOT_DIR / "project.godot", d / "project.godot")
            for src in CSHARP_DIR.iterdir():
                if src.is_file() and src.suffix in (".cs", ".csproj"):
                    shutil.copy2(src, d / src.name)
            return d, str(d / "GdbloodBenchCSharp.csproj")

        c_env = env.copy()
        c_env["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1"
        jobs_flag = f"-m:{jobs}"
        entry = {"lang": "C# (.NET)"}

        c_dbg = make_csharp_copy("csharp_debug") if "debug" in modes else None
        c_rel = make_csharp_copy("csharp_release") if "release" in modes else None
        if c_dbg is not None:
            d, csproj = c_dbg
            entry["cold_debug_ms"] = run_timed_cmd([dotnet, "build", csproj, "-c", "Debug", jobs_flag, "-nodeReuse:false"], d, c_env, True, "csharp cold debug")
            state_cs = d / "CsStateNode.cs"
            orig_cs = state_cs.read_text(encoding="utf-8")
            state_cs.write_text(orig_cs.replace("        Energy = 1000;", "        Energy = 1001;"), encoding="utf-8")
            entry["warm_debug_ms"] = run_timed_cmd([dotnet, "build", csproj, "-c", "Debug", jobs_flag, "--no-restore", "-nodeReuse:false"], d, c_env, True, "csharp warm debug")
            state_cs.write_text(orig_cs, encoding="utf-8")
        if c_rel is not None:
            d, csproj = c_rel
            entry["cold_release_ms"] = run_timed_cmd([dotnet, "build", csproj, "-c", "Release", jobs_flag, "-nodeReuse:false"], d, c_env, True, "csharp cold release")
            state_cs = d / "CsStateNode.cs"
            orig_cs = state_cs.read_text(encoding="utf-8")
            state_cs.write_text(orig_cs.replace("        Energy = 1000;", "        Energy = 1002;"), encoding="utf-8")
            entry["warm_release_ms"] = run_timed_cmd([dotnet, "build", csproj, "-c", "Release", jobs_flag, "--no-restore", "-nodeReuse:false"], d, c_env, True, "csharp warm release")
            state_cs.write_text(orig_cs, encoding="utf-8")

        chk_d, chk_csproj = c_dbg or c_rel or make_csharp_copy("csharp_check")
        chk_cfg = "Debug" if c_dbg is not None else ("Release" if c_rel is not None else "Debug")
        if c_dbg is None and c_rel is None:
            run_checked([dotnet, "build", chk_csproj, "-c", chk_cfg, jobs_flag, "-nodeReuse:false"], chk_d, c_env, "csharp check warmup")
        state_cs = chk_d / "CsStateNode.cs"
        orig_cs = state_cs.read_text(encoding="utf-8")
        state_cs.write_text(orig_cs.replace("        Energy = 1000;", '        Energy = "bad";'), encoding="utf-8")
        entry["type_error_ms"] = run_timed_cmd([dotnet, "build", chk_csproj, "-c", chk_cfg, jobs_flag, "--no-restore", "-nodeReuse:false"], chk_d, c_env, False, "csharp type error")
        state_cs.write_text(orig_cs, encoding="utf-8")
        rows.append(entry)

    if "gdscript" in langs:
        g_dir = stage_plain_project("build_bench/gdscript")
        gd_script = g_dir / "run_benchmarks.gd"
        orig_gd = gd_script.read_text(encoding="utf-8")
        entry = {"lang": "GDScript"}
        gd_script.write_text(orig_gd.replace("energy = 1000", "energy = 1001"), encoding="utf-8")
        entry["warm_debug_ms"] = run_timed_cmd(
            [godot, "--headless", "--path", str(g_dir), "--check-only", "--script", "res://run_benchmarks.gd"],
            g_dir,
            env,
            True,
            "gdscript parse check",
        )
        gd_script.write_text(orig_gd.replace("energy = 1000", 'energy = "bad"'), encoding="utf-8")
        entry["type_error_ms"] = run_timed_cmd(
            [godot, "--headless", "--path", str(g_dir), "--check-only", "--script", "res://run_benchmarks.gd"],
            g_dir,
            env,
            False,
            "gdscript type error",
        )
        gd_script.write_text(orig_gd, encoding="utf-8")
        rows.append(entry)

    return rows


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


def fmt_opt_ms(val: float | None) -> str:
    if val is None:
        return "N/A"
    if val >= 1000.0:
        return f"{val / 1000.0:.2f} s"
    return f"{val:.0f} ms"


def fmt_speedup(gd: dict[str, float] | None, target: dict[str, float] | None) -> str:
    if not gd or not target or target["median_ms"] <= 0.0:
        return "-"
    return f"{gd['median_ms'] / target['median_ms']:.2f}x"


def resolve_languages(requested: str, godot: str, env: dict[str, str]) -> tuple[list[str], list[str], str | None, str | None]:
    cargo = shutil.which("cargo")
    dotnet = shutil.which("dotnet")
    has_mono = godot_has_dotnet(godot, env)
    skipped: list[str] = []

    if requested == "auto":
        wanted = list(ALL_LANGS)
    else:
        wanted = [lang.strip().lower() for lang in requested.split(",") if lang.strip()]
        bad = [lang for lang in wanted if lang not in ALL_LANGS]
        if bad:
            sys.exit(f"benchmarks: unknown --langs value(s): {', '.join(bad)} (valid: {', '.join(ALL_LANGS)}, auto)")

    active: list[str] = []
    for lang in wanted:
        if lang == "rust" and not cargo:
            skipped.append("rust (cargo not found on PATH)")
            continue
        if lang == "csharp" and (not dotnet or not has_mono):
            reason = "dotnet not found on PATH" if not dotnet else "Godot binary is not a .NET/Mono build"
            skipped.append(f"csharp ({reason})")
            continue
        active.append(lang)
    if not active:
        sys.exit("benchmarks: no enabled languages available to run")
    return active, skipped, cargo, dotnet


def default_jobs() -> int:
    for var in ("BLOOD_JOBS", "CARGO_BUILD_JOBS"):
        raw = os.environ.get(var, "").strip()
        if raw.isdigit() and int(raw) > 0:
            return int(raw)
    return 2


def main() -> int:
    parser = argparse.ArgumentParser(description="Run reproducible 4-language gdblood benchmarks.")
    parser.add_argument("--langs", default="auto", help="Comma-separated: gdscript,blood,csharp,rust or 'auto' (default)")
    parser.add_argument("--suite", choices=("runtime", "build", "all"), default="runtime", help="Which suite to run (default: runtime)")
    parser.add_argument("--mode", choices=("debug", "release", "both"), default="both", help="Build mode(s) for Blood and Rust")
    parser.add_argument("--jobs", type=int, default=None, help="Shared compiler worker cap for Blood/Rust/C# build suite (default: $BLOOD_JOBS/$CARGO_BUILD_JOBS or 2)")
    parser.add_argument("--runs", type=int, default=5, help="Measured runtime iterations per workload (default: 5)")
    parser.add_argument("--warmup", type=int, default=1, help="Warmup runtime iterations per workload (default: 1)")
    parser.add_argument("--only", default="", help=f"Comma-separated subset of: {', '.join(ALL_WORKLOADS)}")
    parser.add_argument("--godot", default=None, help="Path to Godot binary (default: $GODOT or `godot` on PATH)")
    parser.add_argument("--gdblood", default=None, help="Path to gdblood CLI binary (optional)")
    parser.add_argument("--json", action="store_true", help="Emit machine-readable JSON instead of Markdown tables")
    args = parser.parse_args()

    jobs = max(1, args.jobs) if args.jobs is not None else default_jobs()

    if args.only:
        unknown = [name for name in args.only.split(",") if name and name not in ALL_WORKLOADS]
        if unknown:
            sys.exit(f"benchmarks: unknown workload(s): {', '.join(unknown)} (valid: {', '.join(ALL_WORKLOADS)})")

    godot = find_godot(args.godot)
    env = os.environ.copy()
    langs, skipped, cargo, dotnet = resolve_languages(args.langs, godot, env)

    gdblood_cmd: list[str] = []
    if "blood" in langs:
        gdblood_cmd, extra_env = find_gdblood_command(args.gdblood)
        env.update(extra_env)

    modes = ("debug", "release") if args.mode == "both" else (args.mode,)
    versions = {
        "system": f"{platform.system()} {platform.machine()}",
        "godot": tool_version([godot, "--version"], env) or "unknown",
        "blood": tool_version([env.get("BLOOD") or shutil.which("blood") or "blood", "--version"], env) if "blood" in langs else "",
        "rustc": tool_version(["rustc", "--version"], env) if "rust" in langs and cargo else "",
        "dotnet": tool_version([dotnet, "--version"], env) if "csharp" in langs and dotnet else "",
    }

    runtime_columns: list[tuple[str, str]] = []
    payloads: dict[str, dict] = {}
    lib_sizes: dict[str, int] = {}

    if args.suite in ("runtime", "all"):
        if "gdscript" in langs:
            col = "gdscript"
            runtime_columns.append((col, "GDScript"))
            stage = stage_plain_project("gdscript_project")
            payloads[col] = run_godot_harness(godot, stage, env, "gdscript", "interpreted", args.runs, args.warmup, args.only)

        if "csharp" in langs:
            col = "csharp_release"
            runtime_columns.append((col, "C# (.NET)"))
            stage = stage_csharp_project("csharp_project", env, "Release")
            payloads[col] = run_godot_harness(godot, stage, env, "csharp", "release", args.runs, args.warmup, args.only)

        if "rust" in langs and cargo:
            for mode in modes:
                col = f"rust_{mode}"
                runtime_columns.append((col, f"Rust ({mode})"))
                lib = build_rust_extension(cargo, env, mode)
                lib_sizes[col] = lib.stat().st_size
                stage = stage_gdextension_project(f"rust_{mode}_project", "rust_bench.gdextension", lib, "gdblood_rust_bench")
                payloads[col] = run_godot_harness(godot, stage, env, "rust", mode, args.runs, args.warmup, args.only)

        if "blood" in langs:
            for mode in modes:
                col = f"blood_{mode}"
                runtime_columns.append((col, f"Blood ({mode})"))
                lib = build_blood_extension(gdblood_cmd, env, mode)
                lib_sizes[col] = lib.stat().st_size
                stage = stage_gdextension_project(f"blood_{mode}_project", "gdblood_bench.gdextension", lib, "gdblood_bench")
                payloads[col] = run_godot_harness(godot, stage, env, "blood", mode, args.runs, args.warmup, args.only)

    runtime_rows: list[dict] = []
    if runtime_columns:
        first_col = runtime_columns[0][0]
        for entry in payloads[first_col]["results"]:
            name = entry["name"]
            expected_checksum = entry["result"]["checksum"]
            row: dict = {
                "name": name,
                "label": entry["label"],
                "checksum": expected_checksum,
                "columns": {},
            }
            for col, _title in runtime_columns:
                match = next(r for r in payloads[col]["results"] if r["name"] == name)
                got_checksum = match["result"]["checksum"]
                if got_checksum != expected_checksum:
                    sys.exit(
                        f"benchmarks: checksum mismatch for {name}: "
                        f"{first_col}={expected_checksum} vs {col}={got_checksum}"
                    )
                row["columns"][col] = summarize(match["result"]["samples_ms"])
            runtime_rows.append(row)

    build_rows: list[dict] = []
    if args.suite in ("build", "all"):
        build_rows = run_build_speed_suite(langs, modes, jobs, gdblood_cmd, godot, cargo, dotnet, env)

    report = {
        "versions": versions,
        "langs": langs,
        "skipped": skipped,
        "jobs": jobs,
        "runs": args.runs,
        "warmup": args.warmup,
        "library_bytes": lib_sizes,
        "runtime": runtime_rows,
        "build": build_rows,
    }

    if args.json:
        print(json.dumps(report, indent=2))
        return 0

    print(f"# gdblood 4-Language Benchmarks ({versions['system']})")
    print(f"- **Godot:** `{versions['godot']}`")
    if versions["blood"]:
        print(f"- **Blood:** `{versions['blood']}`")
    if versions["rustc"]:
        print(f"- **Rust:** `{versions['rustc']}` (`gdext 0.5.6`)")
    if versions["dotnet"]:
        print(f"- **.NET:** `{versions['dotnet']}` (`Godot.NET.Sdk 4.7.2`)")
    if skipped:
        print(f"- **Skipped:** {', '.join(skipped)}")
    if runtime_rows:
        print(f"- **Protocol:** {args.warmup} warmup + {args.runs} measured runs (median ms, bit-for-bit checksum verified)")
    print()

    if runtime_rows:
        headers = ["Workload", *[title for _, title in runtime_columns]]
        if "gdscript" in payloads and "blood_release" in payloads:
            headers.append("Blood(rel) vs GD")
        if "csharp_release" in payloads and "blood_release" in payloads:
            headers.append("Blood(rel) vs C#")
        if "rust_release" in payloads and "blood_release" in payloads:
            headers.append("Blood(rel) vs Rust(rel)")

        print("| " + " | ".join(headers) + " |")
        print("|---" + "|---:" * (len(headers) - 1) + "|")
        for r in runtime_rows:
            cells = [r["label"], *[fmt_ms(r["columns"].get(col)) for col, _ in runtime_columns]]
            br = r["columns"].get("blood_release")
            if "gdscript" in payloads and "blood_release" in payloads:
                cells.append(fmt_speedup(r["columns"].get("gdscript"), br))
            if "csharp_release" in payloads and "blood_release" in payloads:
                cells.append(fmt_speedup(r["columns"].get("csharp_release"), br))
            if "rust_release" in payloads and "blood_release" in payloads:
                cells.append(fmt_speedup(r["columns"].get("rust_release"), br))
            print("| " + " | ".join(cells) + " |")
        print()

    if build_rows:
        print(f"## Build & Iteration Speed (`--jobs {jobs}`, isolated cold caches)")
        print()
        print("| Language | Cold Debug | Cold Release | Warm 1-Line Debug | Warm 1-Line Release | Type-Error Feedback |")
        print("|---|---:|---:|---:|---:|---:|")
        for r in build_rows:
            print(
                f"| {r['lang']} | {fmt_opt_ms(r.get('cold_debug_ms'))} | {fmt_opt_ms(r.get('cold_release_ms'))} | "
                f"{fmt_opt_ms(r.get('warm_debug_ms'))} | {fmt_opt_ms(r.get('warm_release_ms'))} | "
                f"{fmt_opt_ms(r.get('type_error_ms'))} |"
            )

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
