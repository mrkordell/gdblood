#!/usr/bin/env python3
"""Runs a build of the `gdblood` command, and fails if it takes more than allowed.

    measure_build.py [--memory MB] [--functions N] [--code KB] [--objects N] COMMAND...

Memory and objects are limits. Functions and code are what the build took when somebody last looked: it says how that has
changed, and only fails at SLACK percent more.

--memory     the largest process. It differs by a few percent from run to run, so it only shows a big jump.
--functions  how many functions Blood compiles or takes over from the last build
--code       how large their checked code is. It also sees functions that are as many as before, but larger.
--objects    how many object files are not taken over from the last build

All but the memory are the same in every run and on every machine.
"""

from __future__ import annotations

import argparse
import json
import os
import pathlib
import resource
import shutil
import subprocess
import sys
import tempfile
import threading

# The build finds this script under the name of Blood, and these say which one is meant and where the profile goes.
BLOOD = "GDBLOOD_MEASURED_BLOOD"
PROFILE = "GDBLOOD_MEASURED_PROFILE"

SLACK = 15


def run_blood(arguments: list[str]) -> int:
    """Stands in for `blood`, and keeps the profile of the last build that is not of the `gdblood` command itself."""
    blood = os.environ[BLOOD]
    # Options such as `--slot gdblood` may come first.
    if "build" not in arguments or "gdblood_cli.main" in arguments:
        os.execv(blood, [blood, *arguments])
    done = subprocess.run([blood, *arguments, "--self-profile-json"], stderr=subprocess.PIPE, text=True, check=False)
    for line in done.stderr.splitlines(keepends=True):
        if line.startswith('{"profile"'):
            pathlib.Path(os.environ[PROFILE]).write_text(line, encoding="utf-8")
        else:
            sys.stderr.write(line)
    return done.returncode if done.returncode >= 0 else 1


def largest(process: int) -> tuple[int, int]:
    """The memory in kB and the number of the largest process under `process`."""
    found = (0, process)
    try:
        with open(f"/proc/{process}/status", encoding="utf-8") as status:
            found = max(found, *((int(line.split()[1]), process) for line in status if line.startswith("VmRSS:")), (0, 0))
        for thread in os.listdir(f"/proc/{process}/task"):
            with open(f"/proc/{process}/task/{thread}/children", encoding="utf-8") as children:
                found = max(found, *(largest(int(child)) for child in children.read().split()), (0, 0))
    except (FileNotFoundError, ProcessLookupError):
        pass  # It has just ended.
    return found


def run_build(command: list[str], profile: pathlib.Path, megabytes: int | None) -> int:
    """Stops a process that goes far beyond the limit, before it can take the memory of the whole machine."""
    blood = shutil.which(os.environ.get("BLOOD", "blood"))
    if blood is None:
        sys.exit("measure_build.py: cannot find Blood. Put it on your PATH, or name it in the variable BLOOD")
    names = {"BLOOD": os.path.abspath(__file__), BLOOD: os.path.abspath(blood), PROFILE: str(profile)}
    build = subprocess.Popen(command, env=os.environ | names)
    is_done = threading.Event()

    def watch() -> None:
        while megabytes is not None and not is_done.wait(0.5):
            used, process = largest(build.pid)
            if used > megabytes * 2 * 1024:
                os.kill(process, 9)

    threading.Thread(target=watch, daemon=True).start()
    code = build.wait()
    is_done.set()
    return code


def main() -> int:
    parser = argparse.ArgumentParser()
    limits = ["memory", "functions", "code", "objects"]
    for name in limits:
        parser.add_argument(f"--{name}", type=int)
    parser.add_argument("command", nargs=argparse.REMAINDER)
    options = parser.parse_args()
    with tempfile.TemporaryDirectory() as folder:
        profile = pathlib.Path(folder) / "profile.json"
        code = run_build(options.command, profile, options.memory)
        measured = json.loads(profile.read_text(encoding="utf-8")) if profile.exists() else None
    used = {"memory": resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss // 1024}
    if measured and "emit" in measured:
        emit = measured["emit"]
        used["functions"] = emit["scan_hits"] + emit["scan_misses"]
        used["code"] = measured["query"]["staged_ordinal_bytes"] // 1024
        used["objects"] = emit["compiled"] + emit["obj_host_hits"]
    has_failed = code != 0
    for name in limits:
        limit = getattr(options, name)
        said = f"measured: {name} {used.get(name, 'unknown')}"
        if limit is not None and name in ("functions", "code") and used.get(name):
            said += f", {(used[name] / limit - 1) * 100:+.1f} % against {limit}"
            limit = limit * (100 + SLACK) // 100
        print(said if limit is None else f"{said}, at most {limit}")
        if limit is None:
            continue
        if used.get(name, 0) > limit:
            print(f"the build needs too much: {name}", file=sys.stderr)
            code = code or 1
        elif not has_failed and not used.get(name):
            # Every build has some of each, so the profile has changed. One that failed by itself has said why.
            print(f"cannot tell what the build needs: {name}", file=sys.stderr)
            code = 1
    return code


if __name__ == "__main__":
    sys.exit(run_blood(sys.argv[1:]) if PROFILE in os.environ else main())
