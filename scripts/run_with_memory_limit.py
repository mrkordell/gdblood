#!/usr/bin/env python3
"""Runs a command and fails if one of its processes used more memory than allowed.

    run_with_memory_limit.py MEGABYTES COMMAND...

It stops a process that goes far beyond that, before it can take the memory of the whole machine.
"""

from __future__ import annotations

import os
import resource
import subprocess
import sys
import threading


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


def main() -> int:
    allowed = int(sys.argv[1]) * 1024
    command = subprocess.Popen(sys.argv[2:])
    is_done = threading.Event()

    def watch() -> None:
        while not is_done.wait(0.5):
            used, process = largest(command.pid)
            if used > allowed * 2:
                os.kill(process, 9)

    threading.Thread(target=watch, daemon=True).start()
    code = command.wait()
    is_done.set()
    used = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
    print(f"largest process: {used // 1024} MB of the {allowed // 1024} MB allowed")
    if used > allowed:
        print("the command needs too much memory", file=sys.stderr)
        return 1
    return code


if __name__ == "__main__":
    sys.exit(main())
