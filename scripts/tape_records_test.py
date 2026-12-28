#!/usr/bin/env python3
"""Checks that `gdblood replay` uses everything a tape holds, from the lists in pkg/gdblood_sys/call_tape.h.

usage: tape_records_test.py LIBRARY TAPE...

LIBRARY is the one that `gdblood replay` built. Each tape has to be one that it plays with status 0. This reads them with
nothing but the lists, changes one value at a time, writes the tape again with the right checksums, and plays it. What has
to happen is said by the mark of the value:

  =  any change ends with another status than 0
  <  some change does. Not every one can: Blood may not look at an answer
  ?  no change does

It fails if a tape has something that is not in the lists, or if something in the lists is on none of the tapes.
"""

from __future__ import annotations

import ctypes
import os
import pathlib
import re
import struct
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
HEADER = (ROOT / "pkg/gdblood_sys/call_tape.h").read_text(encoding="utf-8")
CALLS = (ROOT / "pkg/gdblood_sys/generated/call_tape_wrappers.c").read_text(encoding="utf-8")

PIECE = 256 * 1024
TEXT = 4096
PIECE_HEAD = 24
NAMES = 0xFFFFFFFF
OUTER = 0x80
CUT = 256  # GDBLOOD_TAPE_LONG_BYTES
SIZES = {"b": 1, "h": 2, "i": 4, "u": 4, "l": 8, "q": 8}
CALL_SIZES = {"b": 1, "h": 1, "i": 4, "u": 4, "f": 4} | dict.fromkeys("ldqpmoH", 8)
MOST_OF_A_KIND = 4


def list_of(name: str) -> str:
    text = re.search(rf"#define {name}\(\w+\)((?:.*\\\n)*.*)", HEADER)
    if not text:
        sys.exit(f"tape_records_test: there is no {name} any more")
    return text[1].replace("\\\n", " ")


RECORDS = {}
for letter, kind, _, values in re.findall(r"RECORD\('(.)', (\w+), \"([^\"]*)\",\s*\"([^\"]*)\"\)", list_of("GDBLOOD_TAPE_RECORDS")):
    fields = [re.fullmatch(r"(\w+) (\S) ([=<?])(?: if (.*))?", value.strip()) for value in values.split(";")]
    if not all(fields):
        sys.exit(f"tape_records_test: cannot read the values of {kind}")
    RECORDS[letter] = (kind, [field.groups() for field in fields])
HEAD = re.findall(r'NUMBER\((\w+), "(.)"\)', list_of("GDBLOOD_TAPE_HEAD"))
LINES = dict(re.findall(r'LINE\((\w+), "(.)"\)', list_of("GDBLOOD_TAPE_LINES")))
CALL_VALUES = re.findall(r'^    \{"(\w+)", "(\w*)", "(\w*)"\},$', CALLS, re.M)


class Record:
    """One of a tape: its values by name, of which bytes are without their length."""

    def __init__(self, letter: str, is_outer: bool) -> None:
        self.letter = letter
        self.is_outer = is_outer
        self.values: dict[str, int | bytes | list] = {}
        self.call = 0
        self.is_first = False  # Of the first segment.
        self.is_explained = False  # A trap that an X follows.

    def has(self, condition: str | None) -> bool:
        if not condition:
            return True
        if condition == "outer":
            return self.is_outer
        name, _, wanted = condition.partition(" ")
        value = self.values[name]
        return value == int(wanted) if wanted else bool(value)


def read_record(data: bytes, at: int, calls: list[int]) -> tuple[Record, int]:
    letter = chr(data[at] & ~OUTER)
    if letter not in RECORDS:
        sys.exit(f"tape_records_test: a tape has a record `{letter}`, which is not in GDBLOOD_TAPE_RECORDS")
    record = Record(letter, bool(data[at] & OUTER))
    at += 1

    def take(size: int) -> bytes:
        nonlocal at
        if at + size > len(data):
            sys.exit(f"tape_records_test: a record {RECORDS[letter][0]} is longer than its list says")
        at += size
        return data[at - size:at]

    for name, kind, _, condition in RECORDS[letter][1]:
        if not record.has(condition):
            continue
        if kind == "T":
            record.values[name] = take(struct.unpack("<I", take(4))[0])
        elif kind == "*":
            if letter == "C":
                record.call = record.values["call"]
                calls.append(record.call)
            else:
                record.call = calls.pop()
            values = []
            for of in CALL_VALUES[record.call][1 if letter == "C" else 2]:
                if of in CALL_SIZES:
                    values.append((of, None, take(CALL_SIZES[of])))
                else:
                    size = struct.unpack("<I", take(4))[0]
                    values.append((of, size, take(min(size, CUT) if letter == "C" else size)))
            record.values[name] = values
        else:
            record.values[name] = int.from_bytes(take(SIZES[kind]), "little")
    return record, at


def write_record(record: Record) -> bytes:
    out = bytes([ord(record.letter) | (OUTER if record.is_outer else 0)])
    for name, kind, _, condition in RECORDS[record.letter][1]:
        if not record.has(condition):
            continue
        # A value that another one that was changed asks for.
        value = record.values.get(name, b"" if kind == "T" else 0)
        if kind == "T":
            out += struct.pack("<I", len(value)) + value
        elif kind == "*":
            for _, size, content in value:
                out += (struct.pack("<I", size) if size is not None else b"") + content
        else:
            out += value.to_bytes(SIZES[kind], "little")
    return out


def sum_of(data: bytes, start: int = 2166136261) -> int:
    for byte in data:
        start = ((start ^ byte) * 16777619) & 0xFFFFFFFF
    return start


class Tape:
    def __init__(self, path: str) -> None:
        self.path = path
        data = pathlib.Path(path).read_bytes()
        self.first = data[:PIECE]
        streams: dict[tuple[int, int], list[tuple[int, bytes]]] = {}
        for at in range(PIECE, len(data), PIECE):
            segment, thread, part, _, used = struct.unpack_from("<IIIII", data, at)
            if segment:
                streams.setdefault((segment, thread), []).append((part, data[at + PIECE_HEAD:at + used]))
        self.streams = {key: b"".join(content for _, content in sorted(parts)) for key, parts in streams.items()}
        self.head = {name: struct.unpack_from("<Q", data, TEXT + 16 + 8 * i)[0] for i, (name, _) in enumerate(HEAD)}
        self.records: dict[tuple[int, int], list[tuple[int, int, Record]]] = {}
        first = min(segment for segment, _ in self.streams)
        for key, content in self.streams.items():
            if key[0] == NAMES:
                continue
            at, calls, found = 0, [], []
            while at < len(content):
                record, end = read_record(content, at, calls)
                record.is_first = key[0] == first
                if record.letter == "X":
                    found[-1][2].is_explained = True
                if write_record(record) != content[at:end]:
                    sys.exit("tape_records_test: a record is not what this writes for it")
                found.append((at, end, record))
                at = end
            self.records[key] = found

    def write(self, path: str, key: tuple[int, int] | None = None, content: bytes = b"", head: dict[str, int] | None = None) -> None:
        """The tape with other content for one stream, or with other numbers in its head."""
        first = bytearray(self.first)
        for i, (name, _) in enumerate(HEAD):
            struct.pack_into("<Q", first, TEXT + 16 + 8 * i, (head or self.head)[name])
        with open(path, "wb") as out:
            out.write(first)
            for stream, whole in self.streams.items():
                whole = content if stream == key else whole
                room = PIECE - PIECE_HEAD
                for part, at in enumerate(range(0, max(len(whole), 1), room)):
                    piece = whole[at:at + room]
                    numbers = struct.pack("<III", *stream, part)
                    known = SUMS.get((numbers, piece))
                    if known is None:
                        known = SUMS[(numbers, piece)] = sum_of(piece, sum_of(numbers))
                    out.write(numbers + struct.pack("<III", 0, len(piece) + PIECE_HEAD, known))
                    out.write(piece.ljust(room, b"\0"))


SUMS: dict[tuple[bytes, bytes], int] = {}


def play(library: str, tape: str, said: str) -> int:
    child = os.fork()
    if child == 0:
        out = os.open(said, os.O_WRONLY | os.O_CREAT | os.O_TRUNC)
        os.dup2(out, 1)
        os.dup2(out, 2)
        os.environ["GDBLOOD_REPLAY"] = tape
        nothing = ctypes.create_string_buffer(64)
        ctypes.CDLL(library, mode=os.RTLD_NOW | os.RTLD_DEEPBIND).gdblood_library_init(nothing, nothing, nothing)
        os._exit(99)
    _, ended = os.waitpid(child, 0)
    return os.waitstatus_to_exitcode(ended)


def change_bytes(content: bytes, at: int) -> bytes:
    if not content:
        return b"x"
    at %= len(content)
    return content[:at] + bytes([content[at] ^ 1]) + content[at + 1:]


def changed(record: Record, name: str, kind: str, turn: int) -> Record | None:
    """The record with another value, or None if this one has nothing to change."""
    new = Record(record.letter, record.is_outer)
    new.values = dict(record.values)
    value = record.values[name]
    if kind == "T" and record.is_explained:
        new.values[name] = change_bytes(value, -1)  # Not in the name of the function.
    elif kind == "T":
        new.values[name] = change_bytes(value, len(value) * (2 * turn + 1) // (2 * MOST_OF_A_KIND))
    elif kind == "*":
        if not value:
            return None
        which = turn % len(value)
        of, size, content = value[which]
        content = change_bytes(content, len(content) // 2)
        values = list(value)
        values[which] = (of, len(content) if size == 0 else size, content)
        new.values[name] = values
    elif name == "kind":
        new.values[name] = 3 - value
    elif name == "what":
        new.values[name] = value % 4 + 1
    elif name in ("trapped", "has_result"):
        new.values[name] = 1 - value
    else:
        new.values[name] = (value + 1) % (1 << 8 * SIZES[kind])
    return new


def samples(tapes: list[Tape], letter: str, field: tuple) -> list[tuple[Tape, tuple[int, int], int, int, Record]]:
    """Records that have the field, from all over the tapes. Of calls and answers, some of each call."""
    name, kind, _, condition = field
    groups: dict[object, list] = {}
    for tape in tapes:
        for key, records in tape.records.items():
            for at, end, record in records:
                if record.letter == letter and record.has(condition) and (kind != "*" or record.values[name]):
                    # What the first minute of a cut tape says of an object is given to it, and not compared.
                    if not (letter == "O" and record.is_first):
                        groups.setdefault(record.call if kind == "*" else tape, []).append((tape, key, at, end, record))
    found = []
    for group in groups.values():
        count = min(len(group), 2 if kind == "*" else MOST_OF_A_KIND)
        found += [group[(2 * i + 1) * len(group) // (2 * count)] for i in range(count)]
    return found


def main() -> int:
    library, paths = sys.argv[1], sys.argv[2:]
    if not RECORDS or not HEAD or not LINES or not CALL_VALUES or not paths:
        sys.exit(__doc__)
    tapes = [Tape(path) for path in paths]
    problems: list[str] = []
    played = 0
    with tempfile.TemporaryDirectory() as folder:
        tape_path, said = os.path.join(folder, "tape"), os.path.join(folder, "said")

        def check(what: str, mark: str, statuses: list[int]) -> None:
            nonlocal played
            played += len(statuses)
            if not statuses:
                problems.append(f"{what} is on none of the tapes")
            elif mark == "=" and 0 in statuses:
                problems.append(f"{what} can change and nobody notices, {statuses.count(0)} times of {len(statuses)}")
            elif mark == "<" and not any(statuses):
                problems.append(f"{what} can change and nothing depends on it")
            elif mark == "?" and any(statuses):
                problems.append(f"{what} is said to be only for the author, and a change ends with {statuses}")

        for tape in tapes:
            tape.write(tape_path)
            status = play(library, tape_path, said)
            if status != 0:
                print(pathlib.Path(said).read_text(errors="replace")[-3000:], file=sys.stderr)
                sys.exit(f"tape_records_test: {tape.path} ends with {status} before anything is changed")

        for letter, (kind, fields) in RECORDS.items():
            for field in fields:
                name, of, mark, _ = field
                statuses = []
                for turn, (tape, key, at, end, record) in enumerate(samples(tapes, letter, field)):
                    for part in range(turn % MOST_OF_A_KIND, 4 * MOST_OF_A_KIND if letter == "O" and of == "T" else turn % MOST_OF_A_KIND + 1):
                        new = changed(record, name, of, part)
                        content = tape.streams[key]
                        tape.write(tape_path, key, content[:at] + write_record(new) + content[end:])
                        statuses.append(play(library, tape_path, said))
                        if mark == "=" and statuses[-1] == 0:
                            print(f"{kind}.{name} of {tape.path}: {record.values} became {new.values}", file=sys.stderr)
                check(f"{kind}.{name}", mark, statuses)

        for name, mark in HEAD:
            statuses = []
            for tape in tapes:
                now = tape.head[name]
                # With a complement above it, unless it is still 0. `stamp` has none.
                value = now + 1 if name == "stamp" else (now & 0xFFFFFFFF) * 64 if name == "stack_room" else (now & 0xFFFFFFFF) + 1
                value = 0 if name == "closed" and now else value
                if name in ("overflowed", "stack_room") and not now:
                    continue
                both = value if name == "stamp" or not value else (~value & 0xFFFFFFFF) << 32 | value
                tape.write(tape_path, head=tape.head | {name: both})
                # A game that died may have counted one more.
                if name != "stamp" or tape.head["closed"]:
                    statuses.append(play(library, tape_path, said))
            check(f"`{name}` in the head", mark, statuses)

        found: dict[str, list[int]] = {name: [] for name in LINES}
        tape = tapes[0]
        key = next(key for key in tape.streams if key[0] == NAMES)
        lines = tape.streams[key].decode().splitlines()
        for word in sorted({line.split("\t")[0] for line in lines}):
            if word not in LINES:
                sys.exit(f"tape_records_test: a tape has a line `{word}`, which is not in GDBLOOD_TAPE_LINES")
            for i in [i for i, line in enumerate(lines) if line.startswith(word + "\t")]:
                new = lines[:i] + [lines[i] + "_"] + lines[i + 1:]
                tape.write(tape_path, key, ("\n".join(new) + "\n").encode())
                found[word].append(play(library, tape_path, said))
        for word, statuses in found.items():
            check(f"the line `{word}`", LINES[word], statuses)
    for problem in problems:
        print(f"tape_records_test: {problem}", file=sys.stderr)
    print(f"tape_records_test: {len(RECORDS)} kinds of records, {played} changes")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
