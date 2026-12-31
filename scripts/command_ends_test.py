#!/usr/bin/env python3
"""Whoever ends a command of gdblood finds no game left over, however the command ends.

    command_ends_test.py FOLDER    makes a game there

GODOT is a launcher here, in front of a "Godot" that sleeps, so this needs no Godot. The launcher ends its Godot when it is
asked to, and cannot if it is killed: gdblood has to ask.
"""

import os
import pathlib
import shutil
import signal
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
GDBLOOD_CMD = ROOT / "gdblood"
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


def wait_until(asked, seconds: float) -> bool:
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        if asked():
            return True
        time.sleep(0.1)
    return bool(asked())


def end_all(mark: str) -> None:
    for one in with_mark(mark):
        try:
            os.kill(int(one.split()[0]), signal.SIGKILL)
        except ProcessLookupError:
            pass


class Session:
    """The supervisor behind `play`, without starting Godot: gdblood _play-session run FOLDER STARTER none PROGRAM.."""

    def __init__(self, work: pathlib.Path, name: str, starter: int, program: str, env: dict[str, str] | None = None):
        self.mark = f"{name}-{os.getpid()}"
        self.folder = pathlib.Path(tempfile.mkdtemp(prefix="gdblood-")).resolve()
        (self.folder / ".made-by-gdblood").write_text(
            "Written by gdblood. It deletes the files with these names, and the folder if nothing else is in it.\n"
            f"folder {self.folder}\n"
            "file pid\nfile screen\nfile play\nfile play.new\nfile waiting\nfile waiting.new\nfile alive\nfile .alive.lock\nfile stop\n"
        )
        run = work / name
        run.write_text(f"#!/usr/bin/env bash\n{program}\n")
        run.chmod(0o755)
        self.process = subprocess.Popen(
            [GDBLOOD_CMD, "_play-session", "run", str(self.folder), str(starter), "none", str(run)],
            env={**os.environ, **(env or {}), "GDBLOOD_ENDS": self.mark},
            start_new_session=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )

    def close(self) -> None:
        end_all(self.mark)
        self.process.wait()
        shutil.rmtree(self.folder, ignore_errors=True)


def leaves_a_file(work: pathlib.Path) -> str:
    """A launcher that dies with a file of its own beside GDBLOOD_WAITING leaves nobody who looks after it for ever."""
    starter = subprocess.Popen(["sleep", "2"])
    session = Session(work, "leaves_a_file", starter.pid, 'touch "$GDBLOOD_WAITING.mine"; exit 1')
    # Somebody has to take note of its end, as `init` does. Otherwise a signal still finds it.
    session.process.wait()
    starter.wait()
    left = [] if wait_until(lambda: not with_mark(session.mark), 5) else with_mark(session.mark)
    session.close()
    return f"still there: {left}" if left else ""


def answers_in_time(work: pathlib.Path) -> str:
    """The game answers before `play start` ends. It is a healthy game and stays running."""
    starter = subprocess.Popen(["sleep", "0.5"])
    session = Session(work, "answers_in_time", starter.pid, 'printf \'{"host":"127.0.0.1","port":1,"token":"x"}\\n\' >"$GDBLOOD_PLAY_SOCKET"\nexec sleep 1000')
    wait_until((session.folder / "play").exists, 5)
    starter.wait()
    time.sleep(1.0)
    is_alive = session.process.poll() is None
    session.close()
    return "" if is_alive else "a game that answers was ended"


def asked_twice(work: pathlib.Path) -> str:
    """A second signal does not stop the cleaning, here of a game that takes no notice of the first."""
    session = Session(work, "asked_twice", os.getpid(), "trap '' TERM\nwhile true; do sleep 0.2; done")
    wait_until((session.folder / "pid").exists, 5)
    time.sleep(0.5)
    for _ in range(2):
        session.process.terminate()
        time.sleep(0.5)
    wait_until(lambda: not with_mark(session.mark) and not session.folder.exists(), 8)
    left = with_mark(session.mark) + ([str(session.folder)] if session.folder.exists() else [])
    session.close()
    return f"still there: {left}" if left else ""


def waits_no_more(work: pathlib.Path, game: pathlib.Path) -> str:
    """What the last launcher left in the file of GDBLOOD_WAITING is not about the next one."""
    launcher, seen, mark = work / "late", work / "seen", f"late-{os.getpid()}"
    launcher.write_text("""#!/usr/bin/env bash
[[ -e "$GDBLOOD_WAITING" ]] && echo stale >>"$SEEN" || echo clean >>"$SEEN"
trap 'echo "number 4 in line" >"$GDBLOOD_WAITING"; kill "$godot"; exit 143' TERM INT HUP
sleep 1000 &
godot=$!
wait "$godot"
""")
    launcher.chmod(0o755)
    source = next(game.glob("*/main.blood"))
    before = source.read_text()
    env = {**os.environ, "GODOT": str(launcher), "SEEN": str(seen), "GDBLOOD_ENDS": mark}
    watch = subprocess.Popen([game / "gdblood/gdblood", "watch"], cwd=game, env=env, start_new_session=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def starts() -> list[str]:
        return seen.read_text().split() if seen.exists() else []

    try:
        if not wait_until(lambda: len(starts()) == 1, 120):
            return "`watch` started no game"
        time.sleep(1)
        source.write_text(before + "\n/// @method\npub fn Main.counted(_me: Main) -> i64 { 41 }\n")
        if not wait_until(lambda: len(starts()) == 2, 120):
            return "`watch` started no second game"
        return "" if starts()[1] == "clean" else "the next launcher found the file of the last one"
    finally:
        source.write_text(before)
        watch.terminate()
        watch.wait()
        end_all(mark)


def watch_killed_during_import(work: pathlib.Path, game: pathlib.Path, launcher: pathlib.Path) -> str:
    """Killing `watch` with SIGTERM while it is running `godot --import` leaves no launcher or Godot behind."""
    uid = game / "godot/.godot/uid_cache.bin"
    started = work / "import_started"
    mark = f"watch-import-{os.getpid()}"
    uid.unlink(missing_ok=True)
    try:
        env = {**os.environ, "GODOT": str(launcher), "STARTED": str(started), "GDBLOOD_ENDS": mark}
        watch = subprocess.Popen([game / "gdblood/gdblood", "watch"], cwd=game, env=env, start_new_session=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if not wait_until(started.exists, 120):
            return "`watch` did not start `--import`"
        time.sleep(0.5)
        os.kill(watch.pid, signal.SIGTERM)
        wait_until(lambda: not with_mark(mark), 10)
        left = with_mark(mark)
        if left:
            end_all(mark)
            return f"still there: {left}"
        watch.wait(timeout=5)
        return ""
    finally:
        uid.parent.mkdir(parents=True, exist_ok=True)
        uid.write_bytes(b"")
        end_all(mark)


def main() -> int:
    game = pathlib.Path(sys.argv[1]).resolve()
    subprocess.run([ROOT / "gdblood", "new", game], check=True, capture_output=True)
    # No real Godot runs here, so mark the project imported so commands start the game instead of `--import`.
    (game / "godot/.godot").mkdir(parents=True, exist_ok=True)
    (game / "godot/.godot/uid_cache.bin").write_bytes(b"")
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
    work = pathlib.Path(tempfile.mkdtemp(dir=game.parent))
    for case, asks in ((leaves_a_file, (work,)), (answers_in_time, (work,)), (asked_twice, (work,)), (waits_no_more, (work, game)), (watch_killed_during_import, (work, game, launcher))):
        fault = case(*asks)
        print(f"{'FAIL' if fault else 'ok  '} {case.__name__}{': ' if fault else ''}{fault}", flush=True)
        failed += bool(fault)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
