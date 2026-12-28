#!/usr/bin/env python3
"""Writes the wrappers that let a tape record and answer every call from Blood to the C layer.

usage: generate_call_tape.py [--check]

Reads which C functions Blood calls (`extern service` in pkg/) and what they take and return
(gdextension_dispatch.c), and writes three files in pkg/gdblood_sys/generated/:

  call_tape_names.h      gives each real function another name, so that Blood calls the wrapper
  call_tape_calls.h      a number for each call
  call_tape_wrappers.c   the wrappers, and a description of each call for `gdblood replay`

With --check it writes nothing and fails if a file is not what it would write.
"""

from __future__ import annotations

import hashlib
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
LAYER = ROOT / "pkg/gdblood_sys"
OUT = LAYER / "generated"

# Not on the tape, with what a replay does instead. Most of them serve how gdblood keeps the state of the
# objects, and a tape has to outlive that. The others depend on the clock or on the machine, and what they
# answer never reaches the game.
NOT_TAPED = {
    "frame_object": "return gdblood_tape_play_object();",
    "state_keep": "return 1;",  # So that the next one is always called, which knows what happened.
    "state_release_dropped": "gdblood_tape_play_dropped(); return;",
    "snapshot_len": "return gdblood_tape_play_fields(NULL, 0);",
    "snapshot_copy": "return gdblood_tape_play_fields(out_buf, max_len);",
    "reload_note": "gdblood_tape_note(utf8, len); return;",
} | dict.fromkeys([
    "state_hold", "state_release", "state_is_moving", "state_copy_begins", "state_copy_ends", "state_copied",
    "method_bind_cache_size", "method_bind_cache_hits", "name_lookups", "reset_thread_caches",
])
# Where an edit of an object begins and ends, which orders the events of several threads.
EDITS = {"state_hold": 1, "state_release": 0}
# Only outside of every recorded event, such as while the library loads or is replaced.
NEVER_IN_AN_EVENT = {
    "job_work", "job_total", "job_step", "job_is_cancelled",  # On the thread of a job.
    "init", "library_init", "set_dispatch_callbacks", "set_extended_callbacks", "snapshot_state",
    "state_save", "state_saved_box",
}

# How a value is written on the tape: a letter for its kind, which also gives its size.
SCALARS = {
    "uint8_t": "b", "int32_t": "i", "uint32_t": "u", "int64_t": "l", "uint64_t": "q", "size_t": "q",
    "float": "f", "double": "d",
}
# Arrays: their size, then their items.
ARRAYS = {"uint8_t": "X", "int32_t": "I", "int64_t": "L", "float": "F", "double": "D", "uint64_t": "Q"}


def blood_calls() -> dict[str, list[tuple[bool, str]]]:
    """Each C symbol Blood calls, with (is `mut`, type) of its parameters."""
    calls = {}
    for path in sorted((ROOT / "pkg").rglob("*.blood")):
        if ".blood/" in str(path.relative_to(ROOT)) or "gdblood_cli" in path.parts:
            continue
        text = path.read_text(encoding="utf-8")
        for service in re.finditer(r"extern service \w+ \{(.*?)\n\}", text, re.S):
            for found in re.finditer(r'fn \w+\((.*?)\)(?:\s*->\s*[^=]+?)?\s*=\s*"(gdblood_sys_\w+)"', service.group(1), re.S):
                parameters = []
                for part in re.split(r",\s*(?![^<\[(]*[>\])])", found.group(1).strip().strip(",")):
                    if part.strip():
                        name, kind = part.strip().split(":", 1)
                        parameters.append((name.startswith("mut "), kind.strip()))
                calls[found.group(2)] = parameters
    return calls


def prototypes() -> dict[str, tuple[str, list[tuple[str, str]]]]:
    expanded = subprocess.run(
        ["clang", "-std=c11", "-E", "-P", f"-I{LAYER}", f"-I{LAYER / 'godot_headers'}", str(LAYER / "gdextension_dispatch.c")],
        check=True, capture_output=True, text=True, timeout=120,
    ).stdout
    expanded = re.sub(r"__attribute__\s*\(\((?:[^()]|\([^()]*\))*\)\)", " ", expanded)
    found = {}
    # What a macro defines has no declaration in the header.
    for match in re.finditer(r"(?:^|(?<=[;}\n]))\s*(\w[\w \*]*?[ \*])(gdblood_sys_\w+)\(([^;{}()]*?)\)\s*[;{]", expanded, re.S):
        if match.group(1).split()[0] in ("return", "else", "static"):
            continue
        result, name, inside = " ".join(match.group(1).split()), match.group(2), " ".join(match.group(3).split())
        parameters = []
        if inside != "void":
            for part in inside.split(","):
                kind, parameter = re.match(r"(.*?)(\w+)$", part.strip()).groups()
                parameters.append((" ".join(kind.split()).replace(" *", "*"), parameter))
        found[name] = (result.replace(" *", "*"), parameters)
    return found


def spell(kind: str, name: str) -> str:
    return f"{kind[:-1]} *{name}" if kind.endswith("*") else f"{kind} {name}"


def pod_letter(kind: str) -> str:
    return "I" if re.search(r"vec\di_t$", kind) else "F"


class Wrapper:
    """One C function as the tape sees it."""

    def __init__(self, symbol: str, result: str, parameters: list[tuple[str, str]], blood: list[tuple[bool, str]]):
        self.symbol, self.short = symbol, symbol.removeprefix("gdblood_sys_")
        self.result, self.parameters = result, parameters
        self.inputs, self.outputs = "", ""   # Letters.
        self.put: list[str] = []
        self.take: list[str] = []
        self.read_parameters()

    def read_parameters(self) -> None:
        returns = self.result != "void"
        if returns:
            letter = SCALARS.get(self.result) or ("p" if self.result.endswith("*") else pod_letter(self.result))
            if self.short == "object_state":
                letter = "h"
            self.outputs += letter
            if letter == "h":
                self.take.append("gdblood_tape_answer_handle(t, object_id, &result);")
            elif letter in "FI":
                self.take.append("gdblood_tape_answer_bytes(t, &result, sizeof(result));")
            else:
                self.take.append("gdblood_tape_answer(t, &result, sizeof(result));")
        i = 0
        while i < len(self.parameters):
            kind, name = self.parameters[i]
            following = self.parameters[i + 1] if i + 1 < len(self.parameters) else ("", "")
            has_length = following[0] == "size_t" and following[1] != "byte_offset"
            plain = kind.removeprefix("const ").removesuffix("*").strip()
            if name == "number" and kind == "uint32_t":
                # The place of the method in the bindings, which its name says better.
                pass
            elif self.short == "job_start" and name == "input":
                # A box, which is another one in every run. `gdblood_tape_job_input` looks into it.
                pass
            elif kind in SCALARS:
                self.inputs += {"object_id": "o", "argument_id": "o", "hash": "H"}.get(name, SCALARS[kind])
                self.put.append(f"gdblood_tape_value(t, &{name}, sizeof({name}));")
            elif kind.startswith("const ") and kind.endswith("*") and plain != "void" and has_length:
                letter = ARRAYS.get(plain) or pod_letter(plain)
                is_text = plain == "uint8_t" and name != "data" and name != "bytes"
                self.inputs += "M" if name == "method" else "T" if is_text else letter
                self.put.append(f"gdblood_tape_bytes(t, {name}, {following[1]} * sizeof(*{name}));")
                i += 1
            elif kind == "const void*" and name == "value":
                size = re.search(r"pod(\d+)$", self.short)
                self.inputs += "F"
                self.put.append(f"gdblood_tape_bytes(t, {name}, {size.group(1) if size else 'byte_size'});")
            elif not kind.startswith("const ") and kind.endswith("*") and plain != "void" and has_length:
                self.inputs += "q"
                self.put.append(f"gdblood_tape_value(t, &{following[1]}, sizeof({following[1]}));")
                self.outputs += ARRAYS.get(plain) or pod_letter(plain)
                count = following[1]
                if self.result == "int64_t" and plain == "uint8_t":
                    # The rest of the buffer is not written.
                    count = f"(result >= 0 && (size_t)result < {count} ? (size_t)result : {count})"
                self.take.append(f"gdblood_tape_answer_bytes(t, {name}, {count} * sizeof(*{name}));")
                i += 1
            elif kind == "float*":
                self.outputs += "f"
                self.take.append(f"gdblood_tape_answer(t, {name}, sizeof(*{name}));")
            elif kind.endswith("*"):
                # Something of Godot's that Blood only hands back.
                self.inputs += "m" if name in ("method_bind", "utility") else "p"
                self.put.append(f"gdblood_tape_value(t, &{name}, sizeof({name}));")
            else:
                self.inputs += pod_letter(kind)
                self.put.append(f"gdblood_tape_bytes(t, &{name}, sizeof({name}));")
            i += 1

    def signature(self, name: str) -> str:
        parameters = ", ".join(spell(kind, parameter) for kind, parameter in self.parameters) or "void"
        return f"{spell(self.result, name)}({parameters})"

    def real_call(self) -> str:
        return f"real_{self.symbol}({', '.join(name for _, name in self.parameters)})"

    def code(self) -> str:
        returns = self.result != "void"
        lines = [f"{self.signature('real_' + self.symbol)};", f"{self.signature(self.symbol)} {{"]
        lines.append("    gdblood_tape_thread_t *t = gdblood_tape_on();")
        if self.short in NOT_TAPED:
            if self.short in EDITS:
                lines.append(f"    if (t) gdblood_tape_edit(t, {EDITS[self.short]});")
            instead = NOT_TAPED[self.short] or f"return{' 0' if returns else ''};"
            lines.append(f"    if (t && t->plays) {{ {instead} }}")
            lines.append(f"    {'return ' if returns else ''}{self.real_call()};")
        else:
            real = f"return {self.real_call()};" if returns else f"{{ {self.real_call()}; return; }}"
            lines.append(f"    if (!t) {real}")
            if self.short == "job_start":
                lines.append("    gdblood_tape_job_input(t, function, &input, name, name_len);")
            lines.append(f"    gdblood_tape_call(t, GDBLOOD_TAPE_{self.short.upper()});")
            lines += [f"    {line}" for line in self.put]
            if returns:
                lines += [f"    {spell(self.result, 'result')};", "    memset(&result, 0, sizeof(result));"]
            lines.append(f"    if (gdblood_tape_ask(t)) {'result = ' if returns else ''}{self.real_call()};")
            lines.append("    gdblood_tape_answers(t);")
            lines += [f"    {line}" for line in self.take]
            lines.append("    gdblood_tape_answered(t);")
            if self.short == "job_start":
                lines.append("    gdblood_tape_drop_input(t, function, input);")
            if self.short == "get_method_bind":
                lines.append("    gdblood_tape_name_method(t, result, class_name, class_len, method_name, method_len);")
            if self.short == "numbered_method":
                lines.append("    gdblood_tape_name_method(t, result, NULL, 0, method, method_len);")
            if self.short == "get_utility_function":
                lines.append("    gdblood_tape_name_method(t, result, NULL, 0, name, name_len);")
            if returns:
                lines.append("    return result;")
        lines.append("}")
        return "\n".join(lines)


def main() -> int:
    calls, declared = blood_calls(), prototypes()
    unknown = sorted(set(calls) - set(declared))
    if unknown:
        print(f"call tape: not in gdextension_dispatch.c: {unknown}", file=sys.stderr)
        return 1
    wrappers = [
        Wrapper(symbol, *declared[symbol], calls[symbol])
        for symbol in sorted(calls)
        if symbol.removeprefix("gdblood_sys_") not in NEVER_IN_AN_EVENT
    ]
    taped = [wrapper for wrapper in wrappers if wrapper.short not in NOT_TAPED]
    described = "".join(f'    {{"{w.short}", "{w.inputs}", "{w.outputs}"}},\n' for w in taped)
    version = int(hashlib.sha256(described.encode()).hexdigest()[:8], 16)
    banner = "// Generated by scripts/generate_call_tape.py. Do not edit.\n"

    names = banner + "#ifndef GDBLOOD_SYS_CALL_TAPE_NAMES_H_\n#define GDBLOOD_SYS_CALL_TAPE_NAMES_H_\n\n"
    names += "#define gdblood_dispatch gdblood_tape_dispatch\n#define gdblood_sys_library_init real_gdblood_sys_library_init\n"
    names += "".join(f"#define {w.symbol} real_{w.symbol}\n" for w in wrappers) + "\n#endif\n"

    header = banner + "#ifndef GDBLOOD_SYS_CALL_TAPE_CALLS_H_\n#define GDBLOOD_SYS_CALL_TAPE_CALLS_H_\n\n"
    header += f"// Changes with the calls or what they take, and a tape with it.\n#define GDBLOOD_TAPE_VERSION {version}u\n\nenum {{\n"
    header += "".join(f"    GDBLOOD_TAPE_{w.short.upper()},\n" for w in taped) + "    GDBLOOD_TAPE_CALL_COUNT\n};\n\n#endif\n"

    code = banner + "#ifdef GDBLOOD_RECORDER\n\n#include <string.h>\n\n"
    code += '#include "../call_tape.h"\n#include "../gdextension_dispatch.h"\n\n'
    code += f"const gdblood_tape_call_t gdblood_tape_calls[GDBLOOD_TAPE_CALL_COUNT] = {{\n{described}}};\n\n"
    code += "\n\n".join(wrapper.code() for wrapper in wrappers)
    code += "\n\n#else\n\ntypedef int gdblood_tape_has_no_recorder_t;\n\n#endif\n"

    files = {"call_tape_names.h": names, "call_tape_calls.h": header, "call_tape_wrappers.c": code}
    if "--check" in sys.argv[1:]:
        stale = [name for name, text in files.items() if not (OUT / name).is_file() or (OUT / name).read_text(encoding="utf-8") != text]
        if stale:
            print(f"call tape: run scripts/generate_call_tape.py, these are out of date: {stale}", file=sys.stderr)
            return 1
        print(f"ok: {len(taped)} calls are taped")
        return 0
    OUT.mkdir(exist_ok=True)
    for name, text in files.items():
        (OUT / name).write_text(text, encoding="utf-8")
    print(f"{len(taped)} calls are taped")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
