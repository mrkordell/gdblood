#!/usr/bin/env python3
"""Compares what the `gdblood` command wrote with what Blood finds in the same source.

    compare_lists_with_blood_map.py WORKSPACE PACKAGE_FOLDER...

`gdblood` reads the source with a scanner of its own. This works out from Blood's parser instead what the
lists should say and which fields have methods, and fails on any difference. The folders are relative to
the workspace, whose generated files have to be up to date.
"""

from __future__ import annotations

import collections
import json
import os
import pathlib
import re
import subprocess
import sys

BLOOD = os.environ.get("BLOOD", "blood")
MARKERS = ("handler", "method", "property", "static", "steps", "background")


def ask_blood(workspace: pathlib.Path, *arguments: str) -> dict:
    result = subprocess.run([BLOOD, *arguments], cwd=workspace, capture_output=True, text=True, timeout=300)
    if result.returncode != 0:
        sys.exit(f"blood {' '.join(arguments[:4])} failed:\n{result.stdout}{result.stderr}")
    return json.loads(result.stdout)


def split_top_level(text: str) -> list[str]:
    """Splits at the commas that are in no bracket."""
    parts, depth, current = [], 0, ""
    for i, c in enumerate(text):
        if c in "([{<":
            depth += 1
        elif c in ")]}" or (c == ">" and text[i - 1] not in "-="):
            depth -= 1
        if c == "," and depth == 0:
            parts.append(current)
            current = ""
        else:
            current += c
    return [part.strip() for part in [*parts, current] if part.strip()]


def engine_nodes() -> set[str]:
    """`gdblood.Label` and every other class of Godot that is a node."""
    listed = (pathlib.Path(__file__).resolve().parents[1] / "pkg/gdblood/generated/overrides.tsv").read_text(encoding="utf-8")
    parents = dict(re.findall(r"^class\t(\w+)\t(\w+)$", listed, re.M))
    nodes = {"Node"}
    while more := {name for name, parent in parents.items() if parent in nodes} - nodes:
        nodes |= more
    return {f"gdblood.{name}" for name in nodes}


def is_from_scene(field: str, name: str, declared: str, node_types: set[str]) -> bool:
    """Whether gdblood takes the value from the scene: by a path, or by the field's name if it has no other value."""
    if re.match(r"@gdblood\.Class\([^()]*\bnode: ", field):
        return True
    return name != "node" and not field.startswith("@gdblood.Class(") and " = " not in field and re.sub(r"^Option<(.+)>$", r"\1", declared) in node_types


def join_parts(text: str, problems: list[str]) -> str:
    """Puts the parts of a long list back where they are called, where they count on from each other."""
    functions = dict(re.findall(r"^priv fn (.+\.godot_(?:members|call)\d+|(?:classes|jobs)\d+)\(.*\{\n((?:    .*\n)*)\}$", text, re.M))
    used = set()

    def listed(match: re.Match) -> str:
        used.add(match[1])
        return functions[match[1]]

    def calls(match: re.Match) -> str:
        used.add(match[2])
        body = functions[match[2]]
        numbers = [int(n) for n in re.findall(r"^        (\d+) => ", body, re.M)]
        if numbers and numbers[-1] != int(match[1]):
            problems.append(f"{match[2]} is called up to {match[1]}, but goes to {numbers[-1]}")
        return body

    # A part with classes or jobs goes away where it stood, or each of them would be found twice.
    text = re.sub(r"^    (.+\.godot_members\d+)\(mut m\)\n", listed, text, flags=re.M)
    text = re.sub(r"^priv fn (?:classes|jobs)\d+\(.*\{\n(?:    .*\n)*\}$", "", text, flags=re.M)
    text = re.sub(r"^        ((?:classes|jobs)\d+)\(mut (?:ext|call)\)\n", listed, text, flags=re.M)
    text = re.sub(r"^    if member <= (\d+) \{ return (.+\.godot_call\d+)\(.*\n", calls, text, flags=re.M)
    problems.extend(f"never called: {name}" for name in functions.keys() - used)
    return text


def parameters_of(signature: str) -> list[tuple[str, str, str]]:
    """The name, type and default value of each parameter."""
    start = signature.index("(")
    depth = 0
    for end in range(start, len(signature)):
        depth += {"(": 1, ")": -1}.get(signature[end], 0)
        if depth == 0:
            break
    pairs = []
    for parameter in split_top_level(signature[start + 1 : end]):
        name, declared = parameter.split(":", 1)
        parts = [*re.split(r"\s=\s", declared, maxsplit=1), ""]
        pairs.append((plain(name.strip().removeprefix("move ")), parts[0].strip(), parts[1].strip()))
    return pairs


def ref_return_kind(signature: str) -> str:
    found = re.search(r"\)\s*->\s*(.+?)(?:\s+(?:needs|fails|from)\b|$)", signature)
    if not found:
        return ""
    result = found[1].strip()
    if result.startswith("gdblood.Ref<") and result.endswith(">"):
        return "ref"
    for prefix in ("Option<", "std.Option<", "std.option.Option<"):
        if result.startswith(prefix) and result.endswith(">"):
            inner = result[len(prefix) : -1].strip()
            if inner.startswith("gdblood.Ref<") and inner.endswith(">"):
                return "optional_ref"
    return ""


def method_call(function: str, signature: str, path: str, is_static: bool = False) -> str:
    """The line for a function that Godot calls. One with a `move` parameter or `Ref` result is wrapped."""
    arguments = parameters_of(signature)[0 if is_static else 1 :]
    names = "[" + ", ".join(f'"{name}"' for name, *_ in arguments) + "], " if arguments else ""
    form = "static" if is_static else "method"
    moves = re.findall(r"[(,]\s*move (?:r#)?(\w+):", signature)
    ref_kind = ref_return_kind(signature)
    if moves or ref_kind:
        if moves:
            form = "static_taking" if is_static else "taking"
        me, first = ([], 0) if is_static else (["me"], 1)
        taken = [f"{'move ' if moves else ''}_{i}" for i in range(first, first + len(arguments))]
        given = [f"move _{i}" if name in moves else f"_{i}" for i, (name, *_) in enumerate(arguments, first)]
        invoked = f"{path}({', '.join(me + given)})"
        if ref_kind == "ref":
            invoked = f"{invoked}.until_return()"
        elif ref_kind == "optional_ref":
            invoked = f"gdblood.optional_ref_until_return({invoked})"
        params = ", ".join(me + taken)
        path = f"{{ {params} => {invoked} }}" if params else f"{{ {invoked} }}"
    return f'm.{form}{len(arguments)}("{function}", {names}{path})'


def plain(name: str) -> str:
    return name.removeprefix("r#")


def tuple_of(types: list[str]) -> str:
    return types[0] if len(types) == 1 else f"({', '.join(types)})"


def squeeze(text: str) -> str:
    """A line without its comment, spaces and `r#`, which Blood and the lists place differently."""
    return re.sub(r"\s+|r#", "", re.sub(r" // \S+$", "", text))


def namespace_of(path: pathlib.Path) -> str:
    return re.search(r"^namespace (\S+)$", path.read_text(encoding="utf-8"), re.M)[1]


def main() -> int:
    workspace = pathlib.Path(sys.argv[1]).resolve()
    folders = sys.argv[2:]
    symbols = ask_blood(workspace, "map", "--json", "--sig", *folders)["sigs"]
    written = [s for s in symbols if "/gdblood_generated/" in s["file"]]
    own = [s for s in symbols if "/gdblood_generated/" not in s["file"]]

    # The derives leave an `impl` behind: `shop.Class_for_Counter`, for `r#Counter`.
    classes, signals = {}, set()
    for symbol in own:
        found = re.fullmatch(r"impl gdblood\.(Class|Signal) for (.+)", symbol["sig"])
        if not found:
            continue
        # Blood gives the full name. Where the namespace ends in it is only in the file.
        namespace = namespace_of(workspace / symbol["file"])
        name = plain(found[2].replace(".r#", ".")).removeprefix(namespace + ".")
        if found[1] == "Class":
            name = name.removesuffix(".State")
            classes[f"{namespace}.{name}"] = name
        else:
            signals.add(f"{namespace}.{name}")

    expected = collections.Counter()
    functions = {s["name"]: s for s in own if s["kind"] == "fn"}
    documented = {}
    names = sorted(functions)
    for i in range(0, len(names), 200):
        reply = ask_blood(workspace, "show", "--docs", "--json", *names[i : i + 200])
        # One name gets the item itself.
        for item in reply.get("items", [reply]):
            documented[item["name"]] = item
    # The constant of each background job, and the input type of each constant.
    job_constants, jobs = {}, {}
    listed_functions = 0
    for full_name, item in documented.items():
        words = [line.strip()[1:].split(None, 1) for line in (item.get("doc") or "").splitlines() if line.strip().startswith("@")]
        words = [word for word in words if word and word[0] in MARKERS]
        owner, _, function = full_name.rpartition(".")
        # Around a rule, a function of the state, gdblood writes one of the object with the same name.
        owner = owner.removesuffix(".State")
        # Godot's own methods have no marker. Any other name with `_` has one, or is `priv`.
        is_override = not words and owner in classes and function.startswith("_") and re.match(r"pub fn", item["sig"])
        if not words and not is_override:
            continue
        marker, rest = ("override", "") if is_override else (words[0][0], words[0][1] if len(words[0]) > 1 else "")
        if marker == "background":
            job_constants[full_name] = f"{owner}.{plain(function).upper()}"
            taken = [declared for _, declared, _ in parameters_of(item["sig"])]
            jobs[job_constants[full_name]] = tuple(taken or ["()"])
            listed_functions += 1
            continue
        if owner not in classes:
            sys.exit(f"{full_name} is marked, but Blood knows no class {owner}")
        listed_functions += 1
        name = classes[owner]
        path = f"{name}.{function}"
        arguments = parameters_of(item["sig"])[0 if marker == "static" else 1 :]
        method = method_call(plain(function), item["sig"], path, marker == "static")
        if marker == "override":
            expected[owner, "override", squeeze(path)] += 1
        elif marker == "steps":
            constant = f"{name}.{plain(function).upper()}"
            expected[owner, squeeze(f"pub const {constant}: gdblood.Steps<{name}>")] += 1
            expected[owner, squeeze(f"m.steps({constant}, {path})")] += 1
        elif marker in ("method", "static"):
            expected[owner, squeeze(method)] += 1
            given = [f"m.add_default<{name}, {declared}>({value})" for _, declared, value in arguments if value]
            if given:
                expected[owner, squeeze("if m.is_registering() { " + "; ".join(given) + " }")] += 1
        elif marker == "property":
            property_name = function.removeprefix("get_")
            result = re.search(r"-> (.+?)(?: needs .*)?$", item["sig"])[1]
            limits = rest.removeprefix("range ").strip()
            # Godot knows both by names of ours, so that they hide nothing of the engine's.
            expected[owner, squeeze(f'm.method0("_gdblood_get_{property_name}", {path})')] += 1
            written_setter = functions.get(f"{owner}.set_{property_name}") or functions[f"{owner}.State.set_{property_name}"]
            setter = method_call(f"_gdblood_set_{property_name}", written_setter["sig"], f"{name}.set_{property_name}")
            expected[owner, squeeze(setter)] += 1
            expected[owner, squeeze(f'm.property<{name}, {result}>("{property_name}", "{limits}")')] += 1
        else:
            bound = len(rest.removeprefix("with ").split(",")) if rest else 0
            types = [declared for _, declared, _ in arguments]
            sent, given = types[: len(types) - bound], types[len(types) - bound :]
            result_match = re.search(r"-> (.+?)(?: needs .*)?$", item["sig"])
            result = result_match[1].strip() if result_match else "()"
            constant = f"{name}.{plain(function).upper()}"
            parts = [name, tuple_of(sent)]
            if given:
                parts.append(tuple_of(given))
            elif result != "()":
                parts.append("()")
            if result != "()":
                parts.append(result)
            handler = ", ".join(parts)
            expected[owner, squeeze(f"pub const {constant}: gdblood.Handler<{handler}>")] += 1
            namespace = owner.removesuffix("." + name)
            if len(sent) == 1 and (f"{namespace}.{sent[0]}" in signals or sent[0] in signals):
                form = ["signal_handler", "signal_handler_with", "signal_handler_with2", "signal_handler_with3",
                        "signal_handler_with4"][bound]
                expected[owner, squeeze(f"m.{form}({constant}, {path})")] += 1
            elif re.search(r"\bmove (r#)?\w+: gdblood\.JobResult<", item["sig"]):
                form = ["job_handler", "job_handler_with", "job_handler_with2", "job_handler_with3", "job_handler_with4"][bound]
                expected[owner, squeeze(f"m.{form}({constant}, {path})")] += 1
            else:
                expected[owner, squeeze(method)] += 1
    for full_name, item in functions.items():
        owner, _, function = full_name.rpartition(".")
        types = [declared for _, declared, _ in parameters_of(item["sig"])]
        if owner in classes and function == "changed" and len(types) > 1 and types[1].endswith(".State"):
            expected[owner, "override", squeeze(f"{classes[owner]}.changed")] += 1
    for signal in signals:
        owner = signal.rpartition(".")[0]
        expected[owner, squeeze(f"m.signals.add<{classes[owner]}.{signal.rpartition('.')[2]}>()")] += 1

    # `@constant`, and the enums that belong to a class.
    constants = sorted(s["name"] for s in own if s["kind"] == "const")
    for i in range(0, len(constants), 200):
        reply = ask_blood(workspace, "show", "--docs", "--json", *constants[i : i + 200])
        for item in reply.get("items", [reply]):
            owner, _, name = item["name"].rpartition(".")
            if re.search(r"^\s*@constant\s*$", item.get("doc") or "", re.M):
                convert = "" if re.search(r": i64\b", item["sig"]) else ".to_i64()"
                expected[owner, squeeze(f'm.constant("{name}", {classes[owner]}.{name}{convert})')] += 1
    enums = {s["name"].replace("r#", "") for s in own if s["kind"] == "enum" and s["sig"].startswith("pub enum ")}
    class_enums = []
    for symbol in own:
        found = re.fullmatch(r"impl gdblood\.GodotType for (.+)", symbol["sig"])
        full_name = found[1].replace("r#", "") if found else ""
        owner, _, name = full_name.rpartition(".")
        if full_name in enums and owner in classes:
            class_enums.append((full_name, owner, name))
    if class_enums:
        reply = ask_blood(workspace, "show", "--json", *(full for full, _, _ in class_enums))
        by_name = {item["name"].replace("r#", ""): item["text"] for item in reply.get("items", [reply])}
        for full_name, owner, name in class_enums:
            text = by_name.get(full_name, "")
            body = text[text.index("{") + 1 : text.rindex("}")] if "{" in text and "}" in text else ""
            body = re.sub(r"//.*", "", body)
            body = re.sub(r"@[\w.]+\([^)]*\)", "", body)
            if "(" not in body and "{" not in body:
                expected[owner, squeeze(f'm.enum_constants<{classes[owner]}, {classes[owner]}.{name}>("{name}")')] += 1

    # A field is read by a method with its name, or by `rows_copy`, and that has the field's type.
    fields = 0
    needed_parts: set[tuple[str, str]] = set()
    names = [f"{name}.State" for name in sorted(classes)]
    # No game builds that has such a field for an object of its own that is no node.
    node_types = engine_nodes() | set(classes) | set(classes.values())
    reply = ask_blood(workspace, "show", "--json", *names)
    for item in reply.get("items", [reply]):
        class_name = item["name"].removesuffix(".State")
        body = item["text"][item["text"].index("{", item["text"].index("pub struct")) + 1 : item["text"].rindex("}")]
        body = re.sub(r"^\s*//.*$", "", body, flags=re.M)
        # Each field for a node of the scene is listed with its line, for the errors about it.
        source = next(s["file"] for s in own if s["name"] == item["name"] and s["kind"] == "struct")
        lines = (workspace / source).read_text(encoding="utf-8").splitlines()
        first = next(i for i, line in enumerate(lines) if re.search(rf"\bstruct {re.escape(classes[class_name])}\.State\b", line))
        places = []
        for part in split_top_level(re.sub(r"\n", ",", body)):
            found = re.fullmatch(r"(?:@gdblood\.Class\(.*?\)\s*)?(?:(?:pub|priv) )?(\S+): (.+?)(?: = .*)?", part)
            if not found or not is_from_scene(part, found[1], found[2], node_types):
                continue
            name = found[1]
            line = next(i for i in range(first, len(lines)) if re.search(rf"(^|\s){re.escape(name)}:", lines[i]))
            places.append(f"{plain(name)} {line + 1} {source}")
        if places:
            needed_parts.add((class_name, "scene_fields"))
            expected[class_name, squeeze("m.scene_places(\"" + r"\n".join(places) + "\")")] += 1
        if re.search(r"@gdblood\.Class\([^()]*\bexport\b", body):
            needed_parts.add((class_name, "properties"))
        for part in split_top_level(re.sub(r"\n", ",", body)):
            field = re.fullmatch(r"(?:@gdblood\.Class\(.*\)\s*)?pub (\S+): (.+?)(?: = .*)?", part)
            if field:
                expected[class_name, "field", plain(field[1]), squeeze(field[2])] += 1
                fields += 1

    actual = collections.Counter()
    entered = set()
    entered_parts: set[tuple[str, str]] = set()
    called = []
    misnumbered = []
    callable_classes = set()
    written_jobs, entered_jobs = {}, set()
    by_length = sorted(classes, key=len, reverse=True)
    for symbol in written:
        if symbol["kind"] == "const" and (found := re.search(r": gdblood\.Background(?:Sharing)?<(.+)>", symbol["sig"])):
            # The result comes last. What the job is lent comes first, one `Frozen` or a tuple of them.
            *lent, given, _result = split_top_level(found[1])
            if lent:
                boxes = split_top_level(lent[0][1:-1]) if lent[0].startswith("(") else lent
                lent = [box.removeprefix("gdblood.Frozen<").removesuffix(">") for box in boxes]
            written_jobs[symbol["name"]] = (*lent, given)
        elif symbol["kind"] == "const":
            owner = next(c for c in by_length if symbol["name"].startswith(c + "."))
            actual[owner, squeeze(symbol["sig"])] += 1
    for folder in folders:
        for path in sorted((workspace / folder).glob("gdblood_generated/*.blood")):
            text = join_parts(path.read_text(encoding="utf-8"), misnumbered)
            namespace = namespace_of(path)
            in_library = re.findall(r"^    (?:    )?ext\.(?:tool_)?class<.+>\((.+)\.godot_members\)(?:; .+)?$", text, re.M)
            entered.update(in_library)
            for name, rest in re.findall(r"\((.+)\.godot_members\); (.+)$", text, re.M):
                entered_parts.update((name, part) for part in re.findall(r"ext\.(?:shown_)?(\w+)<", rest))
            misnumbered += [f"{n} times in the library: {name}" for name, n in collections.Counter(in_library).items() if n > 1]
            for number, name in re.findall(r"^                (\d+) => (.+)\.godot_call\(member, instance, object, cell\)$", text, re.M):
                called.append(name)
                place = in_library[int(number) - 1] if int(number) <= len(in_library) else "missing"
                if place != name:
                    misnumbered.append(f"class {number} is {place}, but {name} is called")
            entered_jobs.update(re.findall(r"^    (?:    )?call\.job(?:_sharing\(.+, \{ lent, mut input => (?:lent(?:\.\d)?\.read\(\) \{ lent\d => )+|\(.+, \{ move input => )(.+?)\(.*\) (?:\} ?)+\)", text, re.M))
            if path.name.endswith("_fields.blood"):
                name = re.search(r"^pub struct (.+) \{ priv place: gdblood\.ObjectPlace \}$", text, re.M)[1]
                owner = f"{namespace}.{name}"
                known = {key[2] for key in expected if key[:2] == (owner, "field")}
                getter = rf"^pub fn {re.escape(name)}\.(\S+)\(me: {re.escape(name)}\) -> (.+?)(?: needs \{{ gdblood\.Godot \}} \{{$| \{{ gdblood\..+\.from_id\(.*$)"
                for field, declared in re.findall(getter, text, re.M):
                    # `rows_len` belongs to `rows`, unless there is a field of that name.
                    field = plain(field)
                    if field == "tween" and declared.startswith("gdblood.TweenBuilder"):
                        continue
                    if field not in known and field.endswith("_len") and declared == "u64":
                        continue
                    # `take_rows` gives what `rows` holds.
                    if field not in known and expected[owner, "field", field.removeprefix("take_"), squeeze(declared)]:
                        continue
                    if field not in known:
                        field = field.removesuffix("_copy")
                    actual[owner, "field", field, squeeze(declared)] += 1
            calls = dict(re.findall(r"^pub fn (.+)\.godot_call\(.*\{\n((?:    .*\n)*)\}$", text, re.M))
            for name, body in re.findall(r"^pub fn (.+)\.godot_members\(.*\{\n((?:    .*\n)*)\}$", text, re.M):
                # A member's number is its place in the list, and Godot calls it by that number.
                numbered = [line.strip() for line in body.splitlines() if not re.match(r"    (m\.(signals\.|property<|constant\(|enum_constants<|scene_places\()|if m\.is_registering\(\) )", line)]
                arms = re.findall(r"^        (\d+) => (.+)$", calls.get(name, ""), re.M)
                if arms != [(str(i), line) for i, line in enumerate(numbered, 1)]:
                    misnumbered.append(f"{namespace}.{name}: godot_call has other numbers than godot_members")
                if numbered:
                    callable_classes.add(f"{namespace}.{name}")
                for line in body.splitlines():
                    override = re.fullmatch(r"    m\.(?!method\d|static\d|(?:static_)?taking\d|signal|job_handler|steps|property|constant|enum_constants|scene_places)\w+\((.+)\)(?: // \S+)?", line)
                    key = ("override", squeeze(override[1])) if override else (squeeze(line),)
                    actual[(f"{namespace}.{name}", *key)] += 1

    # A name may be written in full, as `shop.Counter` in the namespace `shop`.
    expected, actual = (
        collections.Counter({(o, *(part.replace(o.removesuffix(classes[o]), "") for part in rest)): n for (o, *rest), n in lines.items()})
        for lines in (expected, actual)
    )
    problems = [f"not written: {key}" for key in (expected - actual)]
    problems += [f"should not be written: {key}" for key in (actual - expected)]
    problems += misnumbered
    problems += [f"never called: {name}" for name in callable_classes - set(called)]
    problems += [f"not in the library: {name}" for name in classes.keys() - entered]
    problems += [f"in one of source and library only: ext.{part} of {name}" for name, part in needed_parts ^ entered_parts]
    problems += [f"in the library, but no class: {name}" for name in entered - classes.keys()]
    problems += [f"not a background job as it is written: {name}" for name in jobs.items() ^ written_jobs.items()]
    problems += [f"in one of source and library only: {name}" for name in job_constants.keys() ^ entered_jobs]
    if problems or not classes:
        print("\n".join(problems) or "no classes found", file=sys.stderr)
        return 1
    print(
        f"ok: `gdblood` agrees with Blood on {len(classes)} classes, {fields} fields, {listed_functions} marked "
        f"functions and {len(signals)} signals"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
