"""Shows Blood values in gdb as an author thinks of them.

`source gdblood/scripts/gdb_blood_values.py` makes a `str` its text, a `Vec` its items, and `me` the object's id and
fields. Without it, gdb has no name for the parts of a `str`, and `me` is two numbers.

It only reads the memory of the stopped game and never runs any of its code. Where Blood keeps values another way than
0.0.25, a value is shown as gdb would without this file, and scripts/gdb_blood_values_test.sh fails.
"""

import struct

import gdb

# A `str` of up to 23 bytes is kept in its own three words, and says so in its last byte.
INLINE_MARK = 0x80
LONGEST_INLINE = 23
LONGEST_SHOWN = 4096

# Blood's table of boxed values: where its address is in `__blood_rt_root`, and one entry of it.
TABLE_ADDRESS = 264
TABLE_LENGTH = 272
ENTRY = struct.Struct("<8Q")  # generation and state, address, size, two tags, owner, alignment, mark
SHARED_BOX = 0x424C4F4F44534852
BOX_HEADER = 32


def read(address, size):
    return gdb.selected_inferior().read_memory(address, size).tobytes()


def words(address, count):
    return struct.unpack(f"<{count}Q", read(address, 8 * count))


def text_of(value):
    """The text of a `str`, or None if it is not one that can be read, such as before its first assignment."""
    if value.address is None or value.type.sizeof != 24:
        return None
    raw = read(int(value.address), 24)
    if INLINE_MARK <= raw[23] <= INLINE_MARK + LONGEST_INLINE:
        return raw[: raw[23] - INLINE_MARK].decode("utf-8", "replace")
    address, length, _ = struct.unpack("<3Q", raw)
    if length == 0:
        return ""
    if length > 1 << 40:
        return None
    shown = read(address, min(length, LONGEST_SHOWN)).decode("utf-8", "replace")
    return shown if length <= LONGEST_SHOWN else f"{shown}... ({length} bytes)"


class Text:
    def __init__(self, text):
        self.text = text

    def to_string(self):
        return self.text

    def display_hint(self):
        return "string"


class Items:
    def __init__(self, first, length):
        self.first = first
        self.length = length

    def to_string(self):
        return f"{self.length} items"

    def children(self):
        for index in range(self.length):
            yield f"[{index}]", (self.first + index).dereference()

    def display_hint(self):
        return "array"


class RunningObject:
    def __init__(self, class_name, object_id, state):
        self.class_name = class_name
        self.object_id = object_id
        self.state = state

    def to_string(self):
        if self.object_id == 0:
            return f"no {self.class_name}"
        ending = "" if self.state is not None else ", freed or being changed"
        return f"{self.class_name} #{self.object_id}{ending}"

    def children(self):
        if self.state is not None:
            for field in self.state.type.fields():
                yield field.name, self.state[field]


def state_of(instance, class_name):
    """The struct of the object, or None if its cell is empty or belongs to another object by now."""
    handle = int(instance["block"])
    root = int(gdb.parse_and_eval("(unsigned long) &__blood_rt_root"))
    (table,), (length,) = words(root + TABLE_ADDRESS, 1), words(root + TABLE_LENGTH, 1)
    slot = handle & 0xFFFF
    if slot == 0 or slot >= length:
        return None
    state, address, size, _, _, _, _, mark = ENTRY.unpack(read(table + slot * ENTRY.size, ENTRY.size))
    block = gdb.lookup_type(f"struct StateBlock_{class_name}")
    if state >> 16 != handle >> 16 or mark != SHARED_BOX or size != block.sizeof:
        return None
    cells = gdb.Value(address + BOX_HEADER).cast(block.pointer())["cells"]["items"]
    index = int(instance["cell"]) & 0xFFFF
    if index >= int(cells["len"]):
        return None
    cell = (cells["ptr"] + index).dereference()
    is_there, shared = words(int(cell["state"].address), 2)
    if is_there != 1 or int(cell["owner"]) != int(instance["object"]["id"]):
        return None
    kept = gdb.lookup_type(f"struct SharedWrap_{class_name}")
    return gdb.Value(shared + max(8, kept.alignof)).cast(kept.pointer()).dereference()["inner"]


def printer_for(value):
    name = value.type.strip_typedefs().name or ""
    name = name.removeprefix("struct ")
    try:
        if name == "str":
            text = text_of(value)
            return None if text is None else Text(text)
        if name.startswith("Vec_"):
            items = value["items"]
            length = int(items["len"])
            return Items(items["ptr"], length) if length < 1 << 32 else None
        if name.startswith("Instance_"):
            class_name = name.removeprefix("Instance_")
            return RunningObject(class_name, int(value["object"]["id"]), state_of(value, class_name))
    except (gdb.error, struct.error, OverflowError):
        pass
    return None


gdb.pretty_printers.insert(0, printer_for)
