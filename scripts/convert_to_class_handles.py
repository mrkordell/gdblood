#!/usr/bin/env python3
"""Rewrites an author's code from `gdblood.Instance<Counter>` to a type for each class.

    convert_to_class_handles.py FOLDER_OR_FILE...

    before                                          after
    @derive(gdblood.Class) pub struct Counter       pub struct Counter.State
    me: gdblood.Instance<Counter>                   me: Counter
    fn Counter.add(mut s: Counter, n: i64)          fn Counter.State.add(mut s: Counter.State, n: i64)
    gdblood.Instance.new<Counter>()                 Counter.new()
    Counter.keep_style(me, style)                   me.set_style(style)
    Counter.show(me, 1)                             me.show(1)
    me.object                                       me.as_object()

Give it all of a game at once: it has to see each class to know its name. It leaves strings and comments alone, and a
class whose name another type of the game has too. It prints the lines with those for you to look at, and what it cannot
see the build reports. Run it once; a second time it changes nothing. In a `.md` file it
changes the examples between ```blood and ```.
"""

from __future__ import annotations

import pathlib
import re
import sys

NAME = r"[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*"
CLASS = re.compile(
    r"@derive\([^)]*\b(?:gdblood\.)?Class\b[^)]*\)\s*(?:(?:///?[^\n]*|@[^\n]*)\n\s*)*(?:pub\s+|priv\s+)?struct\s+(" + NAME + r")\b"
)
TYPE = re.compile(r"\b(?:struct|enum|type|trait)\s+(" + NAME + r")\b")
# A comment, a raw string, a text block, a string, or a character.
OPAQUE = re.compile(r'//[^\n]*|r#".*?"#|""".*?"""|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])\'', re.S)


def closing(text: str, start: int) -> int:
    """The place of the bracket that closes the one at `start`, or -1."""
    depth = 0
    for at in range(start, len(text)):
        if text[at] in "([{":
            depth += 1
        elif text[at] in ")]}":
            depth -= 1
            if depth == 0:
                return at
    return -1


def first_argument(text: str, start: int) -> tuple[str, int]:
    """The first argument after the bracket at `start`, and where the next one begins."""
    end = closing(text, start)
    depth = 0
    for at in range(start + 1, end):
        if text[at] in "([{":
            depth += 1
        elif text[at] in ")]}":
            depth -= 1
        elif text[at] == "," and depth == 0:
            rest = at + 1
            while text[rest].isspace():
                rest += 1
            return text[start + 1 : at].strip(), rest
    return text[start + 1 : end].strip(), end


def namespace_of(text: str) -> str:
    found = re.search(r"^namespace (\S+)", text, re.M)
    return found[1] if found else ""


def hide(text: str) -> tuple[str, list[str]]:
    """The code without its strings and comments, and what to put in their places."""
    hidden: list[str] = []

    def keep(match: re.Match) -> str:
        hidden.append(match[0])
        return f"\0{len(hidden) - 1}\0"

    return OPAQUE.sub(keep, text), hidden


def show(code: str, hidden: list[str]) -> str:
    return re.sub("\0(\\d+)\0", lambda match: hidden[int(match[1])], code)


class Game:
    def __init__(self, texts: list[str]):
        self.classes: set[str] = set()
        # Functions whose first parameter is the state, and those whose first is the object.
        # With the namespace, because two may have a class of one name.
        self.of_state: set[tuple[str, str, str]] = set()
        self.of_object: set[tuple[str, str, str]] = set()
        others: set[str] = set()
        for text in texts:
            self.classes |= {name for name in CLASS.findall(text) if not name.endswith(".State")}
            others |= set(TYPE.findall(hide(text)[0])) - set(CLASS.findall(text))
        # Only a reader can tell which of the two is meant.
        self.ambiguous = self.classes & others
        self.classes -= self.ambiguous
        for text in texts:
            for owner, name, parameter, first in re.findall(rf"\bfn\s+({NAME})\.((?:r#)?\w+)(?:<[^(]*>)?\(\s*(?:(?:mut|move)\s+)?(\w+):\s*([\w.<>]+)", text):
                owner = self.short(owner)
                if owner not in self.classes:
                    continue
                if parameter in ("me", "_me") and self.short(first) == owner:
                    continue  # Converted already.
                if self.short(first) == owner:
                    self.of_state.add((namespace_of(text), owner, name))
                elif self.short(first.removeprefix("gdblood.Instance<").removesuffix(">")) == owner:
                    self.of_object.add((namespace_of(text), owner, name))

    def takes(self, functions: set[tuple[str, str, str]], namespace: str, owner: str, name: str) -> bool:
        """Whether `functions` has this one, of its own namespace if that has it at all."""
        owner = self.short(owner)
        if any((namespace, owner, name) in known for known in (self.of_state, self.of_object)):
            return (namespace, owner, name) in functions
        return any(known[1:] == (owner, name) for known in functions)

    def short(self, name: str) -> str:
        """The class as its file declares it: `Counter` for `shop.Counter`."""
        parts = name.split(".")
        for i in range(len(parts)):
            if ".".join(parts[i:]) in self.classes:
                return ".".join(parts[i:])
        return name

    def convert(self, text: str) -> str:
        # A file with a class in the new form has been converted before.
        if not self.classes or any(name.endswith(".State") for name in CLASS.findall(text)):
            return text
        text, hidden = hide(text)
        any_class = r"(?:[a-z_]\w*\.)*(?:" + "|".join(sorted(map(re.escape, self.classes), key=len, reverse=True)) + r")\b"
        held = set(re.findall(r"\b(\w+):\s*gdblood\.Instance<", text)) | set(re.findall(r"\blet\s+(\w+)\s*=\s*gdblood\.Instance\.new<", text))
        # A counted object comes in a `Ref`, whose `object` stays.
        held -= set(re.findall(r"\blet\s+(\w+)\s*=\s*gdblood\.Instance\.new_counted<[^>]*>\(\)\s*\n", text))

        namespace = namespace_of(text)

        # The state, where the class is named as a type, a value, or the owner of a function of the state.
        def name_state(code: str) -> str:
            code = re.sub(rf"(?<![\w.<])({any_class})(?!\s*\.|\w)", r"\1.State", code)
            code = re.sub(rf"(?<!Instance)(?<!new)(?<!new_counted)(?<!downcast)(?<!none)(?<!Handler)<({any_class})(?=[>,])", r"<\1.State", code)

            def owner(match: re.Match) -> str:
                return f"{match[1]}.State.{match[2]}" if self.takes(self.of_state, namespace, match[1], match[2]) else match[0]

            return re.sub(rf"(?<![\w.])({any_class})\.((?:r#)?\w+)\b", owner, code)

        text = name_state(text)

        text = re.sub(rf"gdblood\.Instance<({NAME})>", r"\1", text)
        text = re.sub(rf"gdblood\.Instance\.(?:new|new_counted)<({NAME})>\(", r"\1.new(", text)
        text = re.sub(rf"gdblood\.Instance\.(downcast|none)<({NAME})>\(", r"\2.\1(", text)
        text = re.sub(rf"(:\s*({any_class})\s*=\s*)gdblood\.Instance\.none\(\)", r"\1\2.none()", text)
        text = re.sub(rf"(({any_class})\.downcast\([^\n]*\?\? )gdblood\.Instance\.none\(\)", r"\1\2.none()", text)
        for name in held | {"me"}:
            text = re.sub(rf"(?<![\w.]){name}\.object\b(?!\()", f"{name}.as_object()", text)
        text = re.sub(r"\.read\(\) \{ (\w+) => \1\.node \}", ".node()", text)
        return show(self.call_on_object(text, any_class), hidden)

    def left_over(self, text: str) -> list[tuple[int, str]]:
        """The lines that a person has to look at."""
        found: dict[int, str] = {}
        calls = re.compile(r"\b(?:" + "|".join(map(re.escape, sorted(self.classes))) + r")\.\w+\(") if self.classes else None
        for match in OPAQUE.finditer(text):
            for offset, line in enumerate(match[0].split("\n")):
                if "gdblood.Instance" in line or (calls and calls.search(line)):
                    found[text.count("\n", 0, match.start()) + 1 + offset] = "in a string or a comment"
        for number, line in enumerate(text.splitlines(), 1):
            if any(re.search(rf"\b{re.escape(name)}\b", line) for name in self.ambiguous):
                found[number] = "two types have this name"
            elif "gdblood.Instance" in line:
                found.setdefault(number, "by hand")
        return sorted(found.items())

    def call_on_object(self, text: str, any_class: str) -> str:
        """`Counter.show(me, 1)` is `me.show(1)`."""
        at, namespace = 0, namespace_of(text)
        call = re.compile(rf"(?<!fn )(?<![\w.])({any_class})\.((?:r#)?\w+)\(")
        while match := call.search(text, at):
            at = match.end()
            name = match[2]
            is_own = self.takes(self.of_object, namespace, match[1], name)
            is_keep = name.startswith("keep_") and not is_own
            if not is_keep and not is_own:
                continue
            if closing(text, match.end() - 1) < 0:
                continue
            receiver, rest = first_argument(text, match.end() - 1)
            if not re.fullmatch(r"\w+(?:\.\w+(?:\(\w*\))?)*", receiver):
                continue
            method = "set_" + name[len("keep_") :] if is_keep else name
            text = f"{text[: match.start()]}{receiver}.{method}({text[rest:]}"
            at = match.start() + len(receiver) + len(method) + 2
        return text


def main() -> None:
    files: list[pathlib.Path] = []
    for argument in map(pathlib.Path, sys.argv[1:]):
        files += [argument] if argument.is_file() else sorted([*argument.rglob("*.blood"), *argument.rglob("*.md")])
    files = [file for file in files if not {"gdblood_generated", "generated", ".blood"} & set(file.parts)]
    if not files:
        sys.exit(__doc__)
    texts = {file: file.read_text() for file in files}
    game = Game(list(texts.values()))
    for file, before in texts.items():
        if file.suffix == ".md":
            after = re.sub(r"(?<=```blood\n).*?(?=```)", lambda match: game.convert(match[0]), before, flags=re.S)
        else:
            after = game.convert(before)
        if after != before:
            file.write_text(after)
        if after == before and file.suffix != ".md":
            continue
        for number, reason in game.left_over(after):
            print(f"{file}:{number}: {reason}: {after.splitlines()[number - 1].strip()}")


main()
