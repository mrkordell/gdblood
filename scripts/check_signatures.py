#!/usr/bin/env python3
"""Compares each generated method with Godot's own description of it.

Godot trusts the bytes that a call hands it, and hands over the arguments of a virtual method
without their types. A float sent as an integer, two arguments in the wrong order or a result
read as another type does not fail: it gives a wrong value. So does an enum with a wrong number. So this
works out from extension_api.json what each binding has to say, without the generator's code.

    scripts/check_signatures.py [--api path/to/extension_api.json] [folder with the generated bindings]
"""

from __future__ import annotations

import argparse
import collections
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
API = ROOT / "third_party/godot/4.7-stable/extension_api.json"
CONFIGURATION = "float_64"

# The components of the types that travel in the 8-byte cells of a numbered call.
IN_CELLS = {
    "Vector2": "x y", "Vector2i": "x y", "Vector3": "x y z", "Vector3i": "x y z",
    "Vector4": "x y z w", "Vector4i": "x y z w", "Quaternion": "x y z w", "Color": "r g b a",
    "Plane": "normal.x normal.y normal.z d",
    "Rect2": "position.x position.y size.x size.y", "Rect2i": "position.x position.y size.x size.y",
}
MATH = {*IN_CELLS, "Transform2D", "AABB", "Basis", "Transform3D", "Projection"}
SNAKE = {
    "Vector2i": "vector2i", "Vector3i": "vector3i", "Vector4i": "vector4i", "Rect2i": "rect2i",
    "Transform2D": "transform2d", "Transform3D": "transform3d", "AABB": "aabb",
}
# Godot's number for a type that is sent as a Variant, what Blood calls it, and the end of the
# names of the functions that write and read it.
VALUES = {
    "Variant": (0, "Variant", "variant"), "NodePath": (22, "str", "node_path"),
    "Callable": (25, "Callable", "callable"), "Signal": (26, "BoundSignal", "signal"),
    "Dictionary": (27, "Vec<DictionaryEntry>", "dictionary"), "Array": (28, "Vec<Variant>", "array"),
    "PackedByteArray": (29, "Vec<u8>", "packed_byte_array"),
    "PackedInt32Array": (30, "Vec<i32>", "packed_int32_array"),
    "PackedInt64Array": (31, "Vec<i64>", "packed_int64_array"),
    "PackedFloat32Array": (32, "Vec<f32>", "packed_float32_array"),
    "PackedFloat64Array": (33, "Vec<f64>", "packed_float64_array"),
    "PackedStringArray": (34, "Vec<str>", "packed_string_array"),
    "PackedVector2Array": (35, "Vec<Vector2>", "packed_vector2_array"),
    "PackedVector3Array": (36, "Vec<Vector3>", "packed_vector3_array"),
    "PackedColorArray": (37, "Vec<Color>", "packed_color_array"),
    "PackedVector4Array": (38, "Vec<Vector4>", "packed_vector4_array"),
}
TEXT = {"String", "StringName", "NodePath"}
# Godot's numbers for the types that Blood has as structs.
MATH_TAGS = {
    "Vector2": 5, "Vector2i": 6, "Rect2": 7, "Rect2i": 8, "Vector3": 9, "Vector3i": 10, "Transform2D": 11,
    "Vector4": 12, "Vector4i": 13, "Plane": 14, "Quaternion": 15, "AABB": 16, "Basis": 17,
    "Transform3D": 18, "Projection": 19, "Color": 20,
}
DISPATCH = "gdblood_sys.GdExtensionDispatch."
FUNCTION = re.compile(r"^pub fn (\w+)\.((?:r#)?\w+)(<.*?>)?\((.*)\)(?: -> (.*?))? needs \{ Godot \} \{$")
OVERRIDE = re.compile(
    r"^pub fn Members\.\S+<T: ClassHandle>\(\n    mut m: Members<T>,\n"
    r"    body: \|T([^\n]*)\| -> ([^\n]*),\n\) needs \{ Godot \} \{\n    if take_turn\(mut m\) \{\n(.*?)\n    \}\n"
    r'    match_virtual\(mut m, "(\w+)", "(\w+)", (VIRTUAL_HASH_\w+)\)\n\}$', re.S | re.M,
)
CALL = re.compile(r'GodotCalls\.(find|begin|call\w+)\((\d+), "(\w+)\.(\w+)", (\d+)')


class Wrong(Exception):
    pass


def expect(is_right: bool, what: str) -> None:
    if not is_right:
        raise Wrong(what)


def is_integer(kind: str) -> bool:
    return kind == "int" or kind.startswith(("enum::", "bitfield::"))


def enum_name(kind: str) -> str:
    """`Control.SizeFlags` for `bitfield::Control.SizeFlags`, and nothing for a plain `int`."""
    return kind.partition("::")[2] if kind.startswith(("enum::", "bitfield::")) else ""


def number(kind: str, value: str) -> str:
    """The number that Godot gets for an argument, which Blood has as one of Godot's enums or a list of flags."""
    if kind.startswith("bitfield::"):
        return f"mask_of({value})"
    return f"{value}.to_i64()" if enum_name(kind) else value


def from_number(kind: str, value: str) -> str:
    if kind.startswith("bitfield::"):
        return f"Flags.from_mask<{enum_name(kind)}>({value})"
    return f"{enum_name(kind)}.from_i64({value})" if enum_name(kind) else value


def is_typed_container(kind: str) -> bool:
    return kind.startswith(("typedarray::", "typeddictionary::"))


def snake(kind: str) -> str:
    return SNAKE.get(kind, kind.lower())


def closing(text: str) -> int:
    """The index of the bracket that closes the one before `text`."""
    depth, quoted = 1, False
    for i, char in enumerate(text):
        quoted ^= char == '"'
        if not quoted:
            depth += (char in "([{") - (char in ")]}")
            if depth == 0:
                return i
    raise Wrong("a bracket that does not close")


def split(text: str) -> list[str]:
    parts, depth, part, quoted = [], 0, "", False
    for i, char in enumerate(text):
        quoted ^= char == '"'
        if not quoted:
            depth += (char in "([{<") - (char in ")]}" or (char == ">" and text[i - 1] not in "-="))
            if char == "," and depth == 0:
                parts.append(part.strip())
                part = ""
                continue
        part += char
    return [*parts, part.strip()] if part.strip() else parts


class Checker:
    def __init__(self, api: dict) -> None:
        self.classes = {cls["name"]: cls for cls in api["classes"]}
        self.singletons = {found["type"] for found in api["singletons"] if found["name"] == found["type"]}
        self.methods = {
            (cls["name"], method["name"]): method
            for cls in api["classes"] for method in cls.get("methods", []) if not method["is_virtual"]
        }
        self.virtuals = {
            (cls["name"], method["name"]): method
            for cls in api["classes"] for method in cls.get("methods", []) if method["is_virtual"]
        }
        self.sizes = {
            entry["name"]: entry["size"]
            for config in api["builtin_class_sizes"] if config["build_configuration"] == CONFIGURATION
            for entry in config["sizes"]
        }

    def is_right_type(self, kind: str, blood: str) -> bool:
        """Whether an argument of type `kind` can be declared as `blood`."""
        if kind in self.classes:
            # A type parameter takes any class that inherits from it.
            return blood in (kind, f"Is{kind}") or bool(re.fullmatch(r"A\d+", blood))
        if is_typed_container(kind):
            return blood.startswith("Vec<")
        if kind.startswith("bitfield::"):
            return blood == f"[{enum_name(kind)}]"
        return blood == self.blood_type(kind)

    def blood_type(self, kind: str) -> str:
        if kind.startswith("bitfield::"):
            return f"Flags<{enum_name(kind)}>"
        if is_integer(kind):
            return enum_name(kind) or "i64"
        if kind in TEXT:
            return "str"
        return {"float": "f64"}.get(kind) or (VALUES[kind][1] if kind in VALUES else kind)

    def cells(self, kind: str, value: str) -> list[str]:
        if is_integer(kind):
            return [f"cell_i64({number(kind, value)})"]
        if kind in ("float", "bool"):
            return [f"cell_{'f64' if kind == 'float' else 'bool'}({value})"]
        if kind == "RID":
            return [f"cell_i64({value}.id)"]
        if kind in self.classes:
            return [f"{value}.id"]
        expect(kind in IN_CELLS, f"a {kind} does not fit in cells")
        size = "i32" if kind.endswith("i") else "f32"
        parts = [f"{value}.{part}" for part in IN_CELLS[kind].split()]
        pairs = [parts[i:i + 2] for i in range(0, len(parts), 2)]
        return [f"cell_{size}{'x2' if len(pair) == 2 else ''}({', '.join(pair)})" for pair in pairs]

    def pushes(self, kind: str, value: str) -> list[str]:
        """The lines that add an argument to a staged call, as patterns."""
        def line(text: str) -> list[str]:
            return [re.escape(DISPATCH + text)]

        if is_integer(kind):
            return line(f"ptrcall_push_i64({number(kind, value)})")
        if kind == "float":
            return line(f"ptrcall_push_f64({value})")
        if kind == "bool":
            return line(f"ptrcall_push_bool(if {value} {{ 1 }} else {{ 0 }})")
        if kind == "RID":
            return line(f"ptrcall_push_i64({value}.id)")
        if kind in ("String", "StringName"):
            return line(f"ptrcall_push_{'string' if kind == 'String' else 'string_name'}_utf8({value})")
        if kind in ("Vector2", "Vector3", "Color"):
            parts = ", ".join(f"{value}.{part}" for part in IN_CELLS[kind].split())
            return line(f"ptrcall_push_{ {'Vector2': 'vec2', 'Vector3': 'vec3', 'Color': 'color'}[kind] }({parts})")
        if kind in MATH:
            return [re.escape(f"GodotCalls.push_{snake(kind)}({value}, {self.sizes[kind]})")]
        if kind in self.classes:
            return line(f"ptrcall_push_obj({value}.id)")
        if is_typed_container(kind):
            tag, push = 28 if kind.startswith("typedarray") else 27, rf"push_value_\w+\({re.escape(value)}\).*"
        else:
            tag, _, name = VALUES[kind]
            push = re.escape(f"push_value_{name}({value})")
        return [push, *line(f"ptrcall_push_value({tag})")]

    def element_reader(self, kind: str) -> str:
        """How one element of a typed array is read from the Variant `_e`."""
        kind = kind.rpartition(":")[2]
        if kind in self.classes:
            return f"{kind}.from_id(read_variant_object_id(_e))"
        if kind in TEXT:
            return "read_variant_str(_e)"
        if kind in VALUES:
            return f"read_variant_{VALUES[kind][2]}(_e)"
        return f"read_variant_{ {'int': 'i64', 'float': 'f64', 'bool': 'bool'}.get(kind) or snake(kind)}(_e)"

    def reader(self, kind: str) -> tuple[int, str]:
        """The type a staged result is asked for as, and what reads it from its box."""
        box = "(std.ffi.Ptr.as_const(_box))"
        if kind.startswith("typedarray::"):
            return 28, f"read_variant_elements{box} {{ _e => {self.element_reader(kind.removeprefix('typedarray::'))} }}"
        tag, _, name = VALUES["Dictionary" if kind.startswith("typeddictionary::") else kind]
        return tag, ("read_variant" if kind == "Variant" else f"read_variant_{'str' if kind in TEXT else name}") + box

    def check_result_type(self, kind: str, blood: str, body: str) -> None:
        # What may hold objects comes with references to them.
        is_held = blood.startswith("Held<")
        expect(is_held == ("hold_value(" in body), "holds the objects in its result, or not, wrongly")
        if is_held:
            blood = blood[len("Held<"):-1]
        if not kind:
            right = blood == ""
        elif kind in self.classes:
            right = blood == (f"Option<Ref<{kind}>>" if self.classes[kind]["is_refcounted"] else f"Option<{kind}>")
        elif is_typed_container(kind):
            right = blood.startswith("Vec<")
        else:
            right = blood == self.blood_type(kind)
        expect(right, f"returns {kind or 'nothing'} as {blood or 'nothing'}")

    def object_result(self, kind: str) -> str:
        made = f"{kind}.from_id(_id)"
        # Godot hands over a reference with a RefCounted object.
        return f"if _id == 0 {{ .None }} else {{ .Some({f'adopt_ref({made}, _id)' if self.classes[kind]['is_refcounted'] else made}) }}"

    def staged_result(self, kind: str) -> list[str]:
        """The lines that end a staged call and read what it returned."""
        def commit(what: str) -> str:
            return f"{DISPATCH}ptrcall_commit_{what}"

        if not kind:
            return [f"let _ = {commit('void()')}"]
        if is_integer(kind):
            return [from_number(kind, commit("i64()"))]
        if kind == "float":
            return [commit("f64()")]
        if kind == "bool":
            return [commit("bool() != 0")]
        if kind == "RID":
            return [f"RID {{ id: {commit('i64()')} }}"]
        if kind in ("String", "StringName"):
            return [f"let _len = {commit('string_last()' if kind == 'String' else 'string_name_last()')}", "take_last_utf8(_len)"]
        if kind in MATH:
            return [commit("pod_last()"), f"last_{snake(kind)}()"]
        if kind in self.classes:
            return [f"let _id = {commit('obj()')}", self.object_result(kind)]
        tag, reader = self.reader(kind)
        return [f"let _box = {commit(f'value({tag})')}", *self.unboxed(kind, reader)]

    def unboxed(self, kind: str, reader: str) -> list[str]:
        element = kind.rpartition(":")[2]
        holds_objects = element in ("Variant", "Array", "Dictionary", "Callable", "Signal") or (
            element in self.classes and (element == "Object" or self.classes[element]["is_refcounted"])
        )
        if holds_objects:
            return [f"hold_value({reader}, _box)"]
        return [f"let _value = {reader}", f"{DISPATCH}variant_box_free(_box)", "_value"]

    def check_numbered(self, method: dict, form: str, extra: list[str], tail: str, line: str, body: str, values: list) -> None:
        """A call that is one C function: `call<cells>_<result>`, or `call1_<argument>` without a result."""
        expect(not method["is_static"] and not method["is_vararg"], "static or vararg, and called by number alone")
        result = method.get("return_value", {}).get("type", "")
        arguments = [argument["type"] for argument in method.get("arguments", [])]

        def form_of(kind: str) -> str:
            if not kind:
                return "void"
            if is_integer(kind) or kind in ("bool", "RID"):
                return "i64"
            return "f64" if kind == "float" else "object" if kind in self.classes else snake(kind)

        room, suffix = re.fullmatch(r"call(\d+)_(\w+)", form).groups()
        expect(extra[:1] == ["obj.id"], "calls another object")
        if room == "1":
            expect(len(arguments) == 1 and not result, f"{form} for {len(arguments)} arguments")
            expect(arguments[0] not in ("bool", "RID") and arguments[0] not in self.classes, f"{form} sends {arguments[0]}")
            expect(suffix == form_of(arguments[0]), f"{form} sends {arguments[0]}")
            expect(extra[1:] == [number(arguments[0], values[0])], "sends another value")
        else:
            expect(suffix == form_of(result), f"{form} reads {result or 'nothing'}")
            expected = []
            if room != "0":
                layout, cells = 0, []
                for kind, value in zip(arguments, values):
                    layout |= (2 if kind in self.classes else 1) << (2 * len(cells))
                    cells += self.cells(kind, value)
                expected = [str(layout), *cells, *["0"] * (int(room) - len(cells))]
            expect(extra[1:] == expected and (room != "0" or not arguments), f"cells {extra[1:]}, not {expected}")
        if result in self.classes:
            expect(line.startswith("let _id = GodotCalls."), "reads no object")
            expect(self.object_result(result) in body, "makes another object of the result")
        elif result == "bool":
            expect(line.startswith("GodotCalls.") and tail == "!= 0", "reads no bool")
        elif result == "RID":
            expect(line.startswith("RID { id: GodotCalls."), "reads no RID")
        elif enum_name(result):
            before, after = from_number(result, "|").split("|")
            expect(line.startswith(f"{before}GodotCalls.") and tail == after, f"reads no {enum_name(result)}")
        else:
            expect(line.startswith("GodotCalls.") and not tail, "changes the result")

    def check_staged(self, method: dict, form: str, extra: list[str], line: str, after: list[str], values: list) -> None:
        if method["is_static"]:
            expect(form == "find" and "ptrcall_begin_static(GodotCalls.find(" in line, "a static method with an object")
        else:
            expect(form == "begin" and extra == ["obj.id"], "calls another object")
        wanted = [
            push for argument, value in zip(method.get("arguments", []), values)
            for push in self.pushes(argument["type"], value)
        ]
        pushed, rest = after[:len(wanted)], after[len(wanted):]
        for want, got in zip(wanted, pushed):
            expect(re.fullmatch(want, got) is not None, f"sends `{got}`")
        expect(len(pushed) == len(wanted) and "ptrcall_push" not in "\n".join(rest), "another number of arguments")

        wanted = self.staged_result(method.get("return_value", {}).get("type", ""))
        expect(rest == wanted, f"ends with {rest}, not {wanted}")

    def frame_argument(self, kind: str, i: int) -> list[str]:
        """The lines that read argument `i` of a virtual method into `_a<i>`."""
        def read(how: str) -> list[str]:
            return [f"let _a{i} = {how}"]

        def take(what: str) -> str:
            return f"{DISPATCH}frame_arg_{what}({i})"

        if is_integer(kind):
            return read(from_number(kind, take("i64")))
        if kind == "float":
            return read(take("f64"))
        if kind == "bool":
            return read(f"{take('bool')} != 0")
        if kind == "RID":
            return read(f"RID {{ id: {take('i64')} }}")
        if kind == "String":
            return read(f"take_last_utf8({take('utf8')})")
        if kind in MATH:
            return [f"{DISPATCH}frame_arg_pod({i}, {self.sizes[kind]})", *read(f"last_{snake(kind)}()")]
        if kind in self.classes:
            return read(f"{kind}.from_id({take('object')})")
        tag, reader = (21, "read_variant_str(std.ffi.Ptr.as_const(_box))") if kind == "StringName" else self.reader(kind)
        return [
            f"let _box{i} = {DISPATCH}frame_arg_box({i}, {tag})", *read(reader.replace("(_box)", f"(_box{i})")),
            f"{DISPATCH}variant_box_free(_box{i})",
        ]

    def frame_result(self, kind: str, call: str) -> list[str]:
        """The lines that run the author's function and hand its result to Godot, as patterns."""
        def give(what: str) -> str:
            return f"{DISPATCH}frame_return_{what}"

        if not kind:
            lines = [call]
        elif is_integer(kind):
            lines = [give(f"i64({call}.mask)" if kind.startswith("bitfield::") else f"i64({number(kind, call)})")]
        elif kind == "float":
            lines = [give(f"f64({call})")]
        elif kind == "bool":
            lines = [give(f"bool(if {call} {{ 1 }} else {{ 0 }})")]
        elif kind == "String":
            lines = [f"let _result = {call}", give("utf8(_result)")]
        elif kind in self.classes and self.classes[kind]["is_refcounted"]:
            lines = [f"if {call} is .Some(_result) {{", give("ref(_result.object.id)"), "_result.release()", "}"]
        elif kind in self.classes:
            lines = [f"let _result = {call}", give("object(_result.id)")]
        else:
            push = None
            if kind in MATH or kind in ("RID", "StringName"):
                tag, name = {"RID": (23, "rid"), "StringName": (21, "string_name")}.get(kind) or (MATH_TAGS[kind], snake(kind))
            elif is_typed_container(kind):
                tag, push = 28 if kind.startswith("typedarray") else 27, r"push_value_\w+\(_result\).*"
            else:
                tag, _, name = VALUES[kind]
            push = push or re.escape(f"push_value_{name}(_result)")
            return [re.escape(f"let _result = {call}"), push, re.escape(give(f"value({tag})"))]
        return [re.escape(line) for line in lines]

    def check_override(self, taken: str, blood_result: str, body: list[str], name: tuple[str, str], value: str, constants: dict) -> None:
        method = self.virtuals.get(name)
        expect(method is not None, "Godot has no such virtual method")
        expect(constants.get(value) == method["hash"], "another hash")
        kinds = [argument["type"] for argument in method.get("arguments", [])]
        types = split(taken.removeprefix(","))
        expect(len(types) == len(kinds), f"passes {len(types)} arguments, not {len(kinds)}")
        for kind, blood in zip(kinds, types):
            expect(blood.startswith("Vec<") if is_typed_container(kind) else blood == (kind if kind in self.classes else self.blood_type(kind)),
                   f"passes {kind} as {blood}")
        result = method.get("return_value", {}).get("type", "")
        if result in self.classes:
            right = blood_result == (f"Option<Ref<{result}>>" if self.classes[result]["is_refcounted"] else result)
        else:
            right = blood_result.startswith("Vec<") if is_typed_container(result) else blood_result == (self.blood_type(result) if result else "()")
        expect(right, f"takes {result or 'nothing'} as {blood_result}")
        arguments = "".join(f", _a{i}" for i in range(len(kinds)))
        wanted = [re.escape(line) for i, kind in enumerate(kinds) for line in self.frame_argument(kind, i)]
        wanted += self.frame_result(result, f"body(running_object(m){arguments})")
        for want, got in zip(wanted, body):
            expect(re.fullmatch(want, got) is not None, f"has `{got}`")
        expect(len(wanted) == len(body), f"has {len(body)} lines, not {len(wanted)}")

    def check_vararg(self, method: dict, form: str, parameters: str, after: list[str], values: list) -> None:
        body = "\n".join(after)
        expect(form == "find" and not method["is_static"], "a vararg method that is not looked up")
        fixed = method.get("arguments", [])
        wanted = []
        for argument, value in zip(fixed, values):
            kind = argument["type"]
            name = {"String": "str", "StringName": "string_name"}.get(kind) or ("i64" if is_integer(kind) else VALUES[kind][2])
            wanted.append(f"push_value_{name}({number(kind, value)})")
        rest = split(parameters)[-1].partition(":")
        expect(rest[2].strip() == "Vec<Variant> = []", f"takes the other arguments as {rest[2].strip()}")
        wanted += [f"for _arg in {rest[0]} {{", "push_value_variant(_arg)", "}"]
        expect(after[:len(wanted)] == wanted and body.count("push_value") == len(fixed) + 1, f"sends {after[:len(wanted)]}, not {wanted}")
        count = f"{len(fixed)} + {rest[0]}.len().to_i64()"
        expect(f"object_call_values(_mb, obj.id, {count})" in body, "another number of arguments")
        result = method.get("return_value", {}).get("type", "")
        reader = from_number(result, "read_variant_i64(|").split("|")[0] if is_integer(result) else self.reader(result)[1] if result else ""
        expect(reader in body and (bool(result) or "read_variant" not in body), f"reads no {result}")

    def check(self, name: tuple[str, str], owner: str, parameters: str, blood_result: str, body: list[str]) -> None:
        method = self.methods.get(name)
        expect(method is not None, "Godot has no such method")
        at = next(i for i, line in enumerate(body) if CALL.search(line))
        found = CALL.search(body[at])
        form = found[1]
        expect(owner == name[0], f"written for {owner}")
        expect(int(found[5]) == method["hash"], "another hash")

        taken = split(parameters)
        if name[0] in self.singletons and not method["is_static"]:
            expect(body[0] == f"let obj = {name[0]}.singleton()", "does not find the one object itself")
            expect(not any(parameter.startswith("obj: ") for parameter in taken), "takes an object, and there is only one")
        elif not method["is_static"]:
            expect(bool(taken) and taken.pop(0).startswith("obj: "), "takes no object")
        arguments = method.get("arguments", [])
        expect(len(taken) == len(arguments) + method["is_vararg"], f"takes {len(taken)} arguments, not {len(arguments)}")
        values = []
        for parameter, argument in zip(taken, arguments):
            ident, blood = parameter.removeprefix("mut ").split(":", 1)
            blood = blood.split(" = ")[0].strip().removeprefix("move ")
            expect(self.is_right_type(argument["type"], blood), f"takes {argument['type']} as {blood}")
            # An argument that may be of any inheriting class is turned into the class itself first.
            casts = [cast for line in body[:at] if (cast := re.fullmatch(r"let (_\w+) = Is(\w+)\.to_\w+\((.+)\)", line)) and cast[3] == ident]
            if casts:
                expect(len(casts) == 1 and casts[0][2] == argument["type"], f"`{casts[0][0]}`")
            expect(bool(casts) == (argument["type"] in self.classes and blood != argument["type"]), f"takes {blood} without turning it into {argument['type']}")
            values.append(casts[0][1] if casts else ident)
        result = method.get("return_value", {}).get("type", "")
        self.check_result_type(result, blood_result, "\n".join(body))

        inside = body[at][found.start():].partition("(")[2]
        end = closing(inside)
        extra, tail = split(inside[:end])[3:], inside[end + 1:].strip()
        after = body[at + 1:]
        if form.startswith("call"):
            self.check_numbered(method, form, extra, tail, body[at], "\n".join(body), values)
        elif method["is_vararg"]:
            self.check_vararg(method, form, parameters, after, values)
        else:
            self.check_staged(method, form, extra, body[at], after, values)


def check_enums(api: dict, source: str, is_whole: bool) -> tuple[int, list[str]]:
    """Whether each enum has every value of Godot's, under a name that is the end of Godot's, and turns into the same
    number and back. Returns how many there are. Only gdblood itself, `is_whole`, has them all."""
    described = {entry["name"]: entry for entry in api["global_enums"]}
    # gdblood has no classes that only the editor has.
    for owner in [cls for cls in api["classes"] if cls["api_type"] == "core"] + api["builtin_classes"]:
        described |= {f"{owner['name']}.{entry['name']}": entry for entry in owner.get("enums", [])}
    problems = []
    written = dict(re.findall(r"^pub enum ([\w.]+) \{\n(.*?)\n\}", source, re.S | re.M))
    to_number = dict(re.findall(r"^pub fn ([\w.]+)\.to_i64\(.*?\{\n    match value \{\n(.*?)\n    \}", source, re.S | re.M))
    to_enum = dict(re.findall(r"^pub fn ([\w.]+)\.from_i64\(.*?\{\n    match number \{\n(.*?)\n    \}", source, re.S | re.M))
    flags = set(re.findall(r"^impl Flag for ([\w.]+) \{", source, re.M))
    aliases = collections.defaultdict(list)
    for owner, name, kind, variant in re.findall(r"^pub const ([\w.]+)\.(\w+): ([\w.]+) = \.(\w+)$", source, re.M):
        if owner == kind:
            aliases[owner].append((name, variant))
    counts = collections.defaultdict(list)
    for owner, name, value in re.findall(r"^pub const ([\w.]+)\.(\w+): i64 = (-?\d+)$", source, re.M):
        if owner in written:
            counts[owner].append((name, int(value)))
    for name in sorted(described.keys() | written.keys()):
        if name not in written and not is_whole:
            continue
        if name not in written or name not in described:
            problems.append(f"enum {name}: only {'Godot' if name in described else 'gdblood'} has it")
            continue
        variants = [line.strip() for line in written[name].split("\n") if not line.strip().startswith("//")]
        numbers = {variant: int(value) for variant, value in re.findall(r"^ *\.(\w+) => (-?\d+)$", to_number.get(name, ""), re.M)}
        back = {variant: int(value) for value, variant in re.findall(r"^ *(-?\d+) => \.(\w+)$", to_enum.get(name, ""), re.M)}
        godot = [(value["name"], value["value"]) for value in described[name]["values"]]
        names = [*numbers.items(), *((alias, numbers.get(variant)) for alias, variant in aliases[name]), *counts[name]]
        try:
            expect(variants == [*numbers, "Other(UnknownValue)"], "a variant without a number")
            expect(numbers == back, "another number on the way back")
            expect(".Other(unknown) => unknown.number" in to_number[name] and "_ => .Other(UnknownValue { number })" in to_enum[name], "loses an unknown number")
            expect(set(numbers.values()) | {value for _, value in counts[name]} == {value for _, value in godot} and len(set(numbers.values())) == len(numbers), "other numbers than Godot")
            expect(len(names) == len(godot), f"{len(names)} names, not {len(godot)}")
            for full, value in godot:
                expect(any(value == own and (full == short or full.endswith(f"_{short}")) for short, own in names), f"{full} has no name")
            expect((name in flags) == described[name].get("is_bitfield", False), "flags, or not, wrongly")
        except Wrong as wrong:
            problems.append(f"enum {name}: {wrong}")
    return len(written), problems


def functions(source: str):
    """Yields each generated function that calls Godot: its match, its lines, and its calls."""
    lines = source.split("\n")
    for start, line in enumerate(lines):
        head = FUNCTION.match(line)
        if head:
            body = [text.strip() for text in lines[start + 1:lines.index("}", start)]]
            calls = CALL.findall("\n".join(body))
            if calls:
                yield head, body, calls


def main() -> int:
    parser = argparse.ArgumentParser(description="Compare generated Blood bindings with Godot extension_api.json.")
    parser.add_argument("--api", type=pathlib.Path, default=API, help="Path to Godot extension_api.json (defaults to 4.7-stable)")
    parser.add_argument("generated", nargs="?", type=pathlib.Path, default=None, help="Folder containing generated bindings")
    args = parser.parse_args()
    is_whole = args.generated is None or (args.generated / "classes").is_dir() and len(list((args.generated / "classes").glob("*.blood"))) > 900
    generated = args.generated or ROOT / "pkg/gdblood/generated"
    api = json.loads(args.api.read_text(encoding="utf-8"))
    checker = Checker(api)
    seen, sites = collections.Counter(), 0
    everything = "\n".join(path.read_text(encoding="utf-8") for path in sorted(generated.rglob("*.blood")))
    enums, problems = check_enums(api, everything, is_whole)
    overrides, override_sites = collections.Counter(), 0
    for path in sorted(generated.rglob("*.blood")):
        source = path.read_text(encoding="utf-8")
        sites += len(re.findall(r"GodotCalls\.(?:find|begin|call)", source))
        for head, body, calls in functions(source):
            name = (calls[0][2], calls[0][3])
            seen[name] += 1
            try:
                expect(len(calls) == 1, "calls more than one method")
                checker.check(name, head[1], head[4], head[5] or "", body)
            except Wrong as wrong:
                problems.append(f"{'.'.join(name)}: {wrong}")
        constants = {key: int(value) for key, value in re.findall(r"const (VIRTUAL_HASH_\w+): u32 = (\d+)", source)}
        override_sites += source.count("match_virtual(mut m, ")
        for taken, result, body, cls, method, value in OVERRIDE.findall(source):
            overrides[cls, method] += 1
            try:
                checker.check_override(taken, result, [line.strip() for line in body.split("\n")], (cls, method), value, constants)
            except Wrong as wrong:
                problems.append(f"override of {cls}.{method}: {wrong}")
    # Whatever is not recognized is not checked, and must not pass for right.
    if not seen or sites != sum(seen.values()):
        problems.append(f"{sites} calls of methods, but only {sum(seen.values())} are recognized")
    if not overrides or override_sites != sum(overrides.values()):
        problems.append(f"{override_sites} overrides, but only {sum(overrides.values())} are recognized")
    problems += [f"{'.'.join(name)}: bound {count} times" for name, count in [*seen.items(), *overrides.items()] if count > 1]
    for problem in problems[:40]:
        print(f"signature error: {problem}", file=sys.stderr)
    if problems:
        print(f"{len(problems)} problems in {len(seen)} methods and {len(overrides)} overrides", file=sys.stderr)
        return 1
    print(f"ok: {len(seen)} generated methods and {len(overrides)} overrides and {enums} enums agree with Godot's description")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
