"""Shows Blood values in gdb as an author thinks of them.

`source gdblood/scripts/gdb_blood_values.py` makes a `str` its text, a `Vec` its items, and `me` the object's id and
fields. Without it, gdb has no name for the parts of a `str`, and `me` is two numbers.

It only reads the memory of the stopped game and never runs any of its code. Where Blood keeps values another way than
0.0.29, a value is shown as gdb would without this file, and scripts/gdb_blood_values_test.sh fails.
"""

import re
import struct

import gdb

# A `str` of up to 23 bytes is kept in its own three words, and says so in its last byte.
INLINE_MARK = 0x80
LONGEST_INLINE = 23
LONGEST_SHOWN = 4096

# Blood's table of boxed values: where its address and bump count are in `__blood_rt_root`, and one entry of it.
TABLE_ADDRESS = 264
TABLE_LENGTH = 272
TABLE_TAG = 0x484F54534C4F5432  # `HOT_TABLE_TAG` ("HOTSLOT2"): Blood 0.0.29 keyed handle table
ENTRY = struct.Struct("<8Q")  # generation and state, address, size, two tags, owner, alignment, mark
SHARED_BOX = 0x424C4F4F44534852
BOX_HEADER = 32
MASK32 = 0xFFFFFFFF

STATE_TYPES = {}  # by class, as finding one takes a while


def _ror32(value, shift):
    return ((value >> shift) | ((value << (32 - shift)) & MASK32)) & MASK32


def _rol32(value, shift):
    return (((value << shift) & MASK32) | (value >> (32 - shift))) & MASK32


def _speck64_128_dec(block, k0, k1):
    """Inverse of Blood's `std.rt.hot_speck_enc` (Speck64/128, 27 rounds, alpha=8, beta=3)."""
    b = k0 & MASK32
    a0 = (k0 >> 32) & MASK32
    a1 = k1 & MASK32
    a2 = (k1 >> 32) & MASK32
    rk = [b]
    for i in range(26):
        a = ((_ror32(a0, 8) + b) & MASK32) ^ i
        b = _rol32(b, 3) ^ a
        rk.append(b)
        a0, a1, a2 = a1, a2, a
    x = (block >> 32) & MASK32
    y = block & MASK32
    for step in range(27):
        k = rk[26 - step]
        y = _ror32(x ^ y, 3)
        x = _rol32(((x ^ k) - y) & MASK32, 8)
    return (x << 32) | y


def decode_handle(table, raw):
    """Decodes a `std.hot` handle under Blood 0.0.29's per-table Speck64/128 key."""
    if raw == 0:
        return 0
    (tag,) = words(table + 56, 1)
    if tag != TABLE_TAG:
        return raw
    k0, k1 = words(table + 16, 2)
    plain = _speck64_128_dec(raw, k0, k1)
    return _speck64_128_dec(0, k0, k1) if plain == 0 else plain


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
    def __init__(self, class_name, place):
        self.class_name = class_name
        self.object_id = int(place["object"]["id"])
        self.state = None
        self.ending = ""
        if self.object_id == 0:
            return
        state_type = type_of_state(class_name)
        if state_type is None:
            self.ending = ", whose fields no function in the library uses"
            return
        self.state = state_of(place, state_type)
        if self.state is None:
            self.ending = ", freed or being changed"

    def to_string(self):
        if self.object_id == 0:
            return f"no {self.class_name}"
        return f"{self.class_name} #{self.object_id}{self.ending}"

    def children(self):
        if self.state is not None:
            for field in self.state.type.fields():
                yield field.name, self.state[field]


def type_of_state(class_name):
    """The struct `ClickCounter.State`. Blood calls it `State` for every class, so it is taken from the function that
    saves the state of this one."""
    if class_name not in STATE_TYPES:
        listed = gdb.execute(rf"info functions -q -n _{class_name}_State\.save$", to_string=True)
        found = {}
        for name in set(re.findall(r"(\S+)\(", listed)):
            for function in gdb.lookup_static_symbols(name) + [gdb.lookup_global_symbol(name)]:
                if not function:
                    continue
                for variable in gdb.block_for_pc(int(function.value().address)):
                    kind = variable.type.strip_typedefs()
                    if kind.code == gdb.TYPE_CODE_PTR:
                        kind = kind.target().strip_typedefs()
                    if kind.code == gdb.TYPE_CODE_STRUCT and (kind.name or "").removeprefix("struct ") == "State":
                        found[tuple((field.name, str(field.type)) for field in kind.fields())] = kind
        # Two classes of this name in different namespaces cannot be told apart.
        STATE_TYPES[class_name] = found.popitem()[1] if len(found) == 1 else None
    return STATE_TYPES[class_name]


def state_of(place, state_type):
    """The struct of the object, or None if its cell is empty or belongs to another object by now."""
    handle = int(place["block"])
    root = int(gdb.parse_and_eval("(unsigned long) &__blood_rt_root"))
    (table,), (length,) = words(root + TABLE_ADDRESS, 1), words(root + TABLE_LENGTH, 1)
    if table == 0:
        return None
    plain = decode_handle(table, handle)
    slot = plain & 0xFFFF
    gen = plain >> 16
    if slot == 0 or slot >= length:
        return None
    state, address, size, _, _, _, align, mark = ENTRY.unpack(read(table + slot * ENTRY.size, ENTRY.size))
    # Each class has a type of this name, and they are laid out alike: a cell only points to the state.
    block = gdb.lookup_type("struct StateBlock_State")
    if state >> 16 != gen or mark != SHARED_BOX or size != block.sizeof:
        return None
    cells = gdb.Value(address + max(BOX_HEADER, align)).cast(block.pointer())["cells"]["items"]
    index = int(place["cell"]) & 0xFFFF
    if index >= int(cells["len"]):
        return None
    cell = (cells["ptr"] + index).dereference()
    # An `Option` of a pointer is only that, and null for `.None`.
    (shared,) = words(int(cell["state"].address), 1)
    if shared == 0 or int(cell["user"]["owner"]) != int(place["object"]["id"]):
        return None
    # The state is in a `CountedValue`, after its `mark`. In front of that is the number of references, with as much room.
    return gdb.Value(shared + 2 * room_of_mark(state_type)).cast(state_type.pointer()).dereference()


def room_of_mark(state_type):
    """How far into its `CountedValue` this struct is: 8 bytes, or its alignment if that is more. gdb does not hear of an
    `@align(64)`, but the `CountedValue` shows it. Each class has one of the same name, and gdb finds only one in each
    part of the library, so it may miss this one. An alignment above 8 is unknown then."""
    for symbol in gdb.lookup_static_symbols("CountedValue_State", gdb.SYMBOL_STRUCT_DOMAIN):
        value = next(field for field in symbol.type.strip_typedefs().fields() if field.name == "value")
        if layout_of(value.type.strip_typedefs()) == layout_of(state_type):
            return value.bitpos // 8
    return 8


def layout_of(kind):
    return kind.sizeof, [(field.name, field.bitpos, str(field.type)) for field in kind.fields()]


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
        fields = value.type.strip_typedefs().fields() if value.type.strip_typedefs().code == gdb.TYPE_CODE_STRUCT else []
        if len(fields) == 1 and fields[0].name == "place" and (fields[0].type.name or "").endswith("ObjectPlace"):
            return RunningObject(name, value["place"])
    except (gdb.error, struct.error, OverflowError):
        pass
    return None


gdb.pretty_printers.insert(0, printer_for)
