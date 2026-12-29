#!/usr/bin/env python3
"""Prints every word in a program that could be the name of a property, and every end of one after a `_`: the linker keeps
`frames` only as the end of `sprite_frames`.

Usage: words_in_program.py PROGRAM
"""

import re
import sys
from pathlib import Path

NAME = re.compile(rb"[a-z][a-z0-9_]{2,60}(?=\0)")


def main() -> int:
    program = Path(sys.argv[1]).read_bytes()
    if not program.startswith(b"\x7fELF"):
        sys.exit(f"words_in_program.py: {sys.argv[1]} is no Linux program. Name Godot's own in GODOT_PROGRAM")
    words = set()
    for name in set(NAME.findall(program)):
        parts = name.decode().split("_")
        for i in range(len(parts)):
            end = "_".join(parts[i:])
            if len(end) > 2 and end[0].isalpha():
                words.add(end)
    print("\n".join(sorted(words)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
