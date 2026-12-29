#!/usr/bin/env python3
"""Whoever ends a command of gdblood finds no game left over, however the command ends.

    command_ends_test.py FOLDER    makes a game there

GODOT is a launcher here, in front of a "Godot" that sleeps, so this needs no Godot. The launcher ends its Godot when it is
asked to, and cannot if it is killed: gdblood has to ask.
"""

import os
import pathlib
import signal
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
LAUNCHER = """#!/usr/bin/env bash
trap 'kill "$godot"; wait "$godot"; exit 143' TERM INT HUP
sleep 1000 &
godot=$!
echo "$godot" >>"$STARTED"
wait "$godot"
"""


def with_mark(mark: str) -> list[str]:
    """The processes that inherited the mark, in whatever group or session they are."""
    found = []
    for folder in pathlib.Path("/proc").glob("[0-9]*"):
        try:
            if f"GDBLOOD_ENDS={mark}\0".encode() in (folder / "environ").read_bytes():
                found.append(f"{folder.name} {(folder / 'cmdline').read_text().replace(chr(0), ' ')[:120]}")
        except OSError:
            continue
    return found


def main() -> int:
    game = pathlib.Path(sys.argv[1]).resolve()
    subprocess.run([ROOT / "gdblood", "new", game], check=True, capture_output=True)
    launcher, started = game.parent / "launcher", game.parent / "started"
    launcher.write_text(LAUNCHER)
    launcher.chmod(0o755)
    gdblood = game / "gdblood/gdblood"
    subprocess.run([gdblood, "build"], cwd=game, check=True, capture_output=True)
    commands = {"run": ("run",), "watch": ("watch",), "check": ("check",), "play": ("play", "start", "--headless")}
    ways = {"kill": (signal.SIGTERM, False), "Ctrl-C": (signal.SIGINT, True), "closed terminal": (signal.SIGHUP, True), "kill -9": (signal.SIGKILL, False)}
    failed = 0
    for name, words in commands.items():
        for way, (number, to_group) in ways.items():
            started.unlink(missing_ok=True)
            mark = f"{name}-{way}-{os.getpid()}"
            env = {**os.environ, "GODOT": str(launcher), "STARTED": str(started), "GDBLOOD_ENDS": mark}
            command = subprocess.Popen([gdblood, *words], cwd=game, env=env, start_new_session=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            end = time.monotonic() + 120
            while not started.exists() and time.monotonic() < end and command.poll() is None:
                time.sleep(0.1)
            if not started.exists():
                sys.exit(f"`{name}` started no Godot, and ended with {command.poll()}")
            time.sleep(0.5)
            (os.killpg if to_group else os.kill)(command.pid, number)
            end = time.monotonic() + 10
            while (left := with_mark(mark)) and time.monotonic() < end:
                time.sleep(0.2)
            took = 10 - (end - time.monotonic())
            print(f"{'LEFT' if left else 'ok  '} {name}, {way}: {command.poll()} after {took:.1f} s{''.join(chr(10) + '       ' + one for one in left)}", flush=True)
            failed += bool(left)
            for one in left:
                os.kill(int(one.split()[0]), signal.SIGKILL)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
