#!/usr/bin/env python3
"""Runs gdblood's checks: all of them, a part, or those that a change can affect. CI runs the same parts, each in a job.

    scripts/verify.sh                            everything
    scripts/verify.sh scenes reload              two parts
    scripts/verify.sh scenes -k "leak test"      the checks of a part whose name contains this, with what they need built
    scripts/verify.sh mistakes=2/6               a sixth of a part that can be divided
    scripts/verify.sh --changed [COMMIT]         what the changes since COMMIT, or since the nearest main line, can affect
    scripts/verify.sh --list                     every part and check
    scripts/verify.sh --at-once 3                three parts beside each other, where nobody else needs the machine
    scripts/verify.sh --nightly                  what takes too long or depends on luck: large games, new seeds

CI runs the parts in `JOBS` for a pull request that is ready, on one Godot. Those in `NIGHT_JOBS`, and the other Godot, wait
for the night, unless a change is in a folder that is about just that. A change of CI itself, or of a Godot, runs everything.

GODOT names the Godot programs, divided by `:`. What needs Godot is skipped without it, and fails in CI. The C# example
needs one with .NET, and TEMPLATE names `linux_release.x86_64` of the newest one, to start an exported game.
BLOOD and GDB name those programs if they are not on the PATH. LOGS is a folder for the output of every check. The exit code
is 1 if a check failed, and 3 if none did and those in Godot were skipped.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import dataclasses
import fnmatch
import functools
import json
import os
import pathlib
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
IS_CI = os.environ.get("CI") == "true"

# ---------------------------------------------------------------------------
# What a change can affect
# ---------------------------------------------------------------------------

# The first pattern that fits a file says what it belongs to, perhaps to two areas. A file that fits none can affect
# everything, and so do the files that decide what runs.
AREAS = [
    # What only answers an author, and changes no build: these areas are for few parts. A file whose functions the build uses
    # does not belong here, since a draft would not find out what it breaks.
    ("pkg/gdblood_cli/*_tests.blood", "cli-tests"),
    ("pkg/gdblood_cli/version.blood", "cli-tests docs"),
    ("pkg/gdblood_cli/check_command.blood", "check play-command look-up"), ("pkg/gdblood_cli/blood_errors.blood", "check"), ("pkg/gdblood_cli/hidden_errors.blood", "check"),
    ("pkg/gdblood_cli/blood_habits.blood", "check"), ("pkg/gdblood_cli/engine_errors.blood", "check"),
    ("pkg/gdblood_cli/docs_*.blood", "look-up"), ("pkg/gdblood_cli/editor_index.blood", "look-up check"),
    ("pkg/gdblood_cli/api_lookup.blood", "look-up check"), ("pkg/gdblood_cli/api_suggestions.blood", "look-up check"),
    ("pkg/gdblood_cli/play_lint.blood", "check play-command"), ("pkg/gdblood_cli/play_*.blood", "play-command"),
    ("pkg/gdblood_cli/godot_tools/play_*", "play-command"),
    ("pkg/gdblood_cli/godot_tools/*", "check play-command"), ("starter/*.md", "docs"),
    ("starter/godot/addons/gdblood/runtime/*", "play-command"),
    ("starter/godot/addons/gdblood/*", "addon"),
    (".github/ISSUE_TEMPLATE/*", "docs"), (".github/pull_request_template.md", "docs"),
    (".github/workflows/ci.yml", "all"), (".github/toolchain.env", "all"), (".github/actions/*", "all"),
    (".github/workflows/*", "docs"),
    (".github/*", "all"), ("scripts/verify*", "all"), ("third_party/*", "all"),
    ("starter/*", "cli"), ("starter_existing/*", "cli"), ("scripts/check_command/*", "scripts/check_command_test.py"), ("scripts/play_server/*", "scripts/play_server_test.py"),
    ("*.md", "docs"), ("LICENSE", "docs"), ("NOTICE", "docs"),
    ("pkg/gdblood_sys/*", "c"), ("pkg/gdblood_state/*.c", "c"), ("pkg/gdblood/generated/*", "bindings"), ("pkg/gdblood_codegen/*", "codegen"),
    ("pkg/gdblood_cli/*", "cli"), ("gdblood", "cli"), ("pkg/gdblood/*", "runtime"), ("pkg/gdblood_state/*", "runtime"), ("examples/*", "examples"),
    ("scripts/own_files.sh", "cli"), ("scripts/library_source.sh", "cli"), ("scripts/commit_source.sh", "cli"), ("scripts/lines-clang", "cli"),
    ("scripts/steam_linux_clang.sh", "cli"), ("scripts/rule_samples.c", "cli"),
]
CODE = ("c", "runtime", "bindings", "codegen", "cli", "examples")
# Generated files that differ from what the generator writes fail in `bindings`, so the generator alone changes no game.
GAME = ("c", "runtime", "bindings", "cli", "examples")
COMMAND = (*CODE, "check", "look-up", "play-command", "cli-tests")
ALWAYS = (*COMMAND, "docs")
# The command is a workspace of its own, and so are the examples.
PACKAGES = ("c", "runtime", "bindings", "codegen")


def areas_of(files: list[str]) -> set[str]:
    areas = set()
    commands = " ".join(check.run for part in PARTS for check in part.checks)
    for file in files:
        area = next((area for pattern, area in AREAS if fnmatch.fnmatchcase(file, pattern)), None)
        if area is None and file.startswith("scripts/") and pathlib.Path(file).name in commands:
            area = file
        areas |= set((area or "all").split())
        areas |= {f"about-{part}" for part, folders in AT_NIGHT.items() if any(fnmatch.fnmatchcase(file, folder) for folder in folders)}
    return areas or {"all"}


def git(*words: str) -> str:
    return subprocess.run(["git", *words], cwd=ROOT, capture_output=True, text=True, check=True).stdout


def nearest_main_line() -> str:
    """Where this branch left the main line that it is closest to."""
    found = []
    for line in ("dev", "next", "next-round"):
        for name in (f"origin/{line}", line):
            if subprocess.run(["git", "rev-parse", "-q", "--verify", name], cwd=ROOT, capture_output=True).returncode == 0:
                base = git("merge-base", name, "HEAD").strip()
                found.append((int(git("rev-list", "--count", f"{base}..HEAD")), base))
                break
    if not found:
        sys.exit("verify: no main line is here to compare with. Name a commit: --changed COMMIT")
    return min(found)[1]


def changed_files(base: str) -> list[str]:
    # Both names of a file that moved, and what is not committed yet.
    files = git("diff", "--name-only", "--no-renames", base).splitlines()
    return sorted({*files, *git("ls-files", "--others", "--exclude-standard").splitlines()})


# ---------------------------------------------------------------------------
# The checks
# ---------------------------------------------------------------------------

@dataclasses.dataclass(frozen=True)
class Check:
    """`run` is Bash, in the repository's folder. `$work` is a folder of its part, and `$GODOT` one Godot."""
    name: str
    run: str
    when: tuple[str, ...] = CODE
    # In seconds, several times what it takes on GitHub. Whoever is over it is stopped and named.
    timeout: int = 300
    # What comes after it in the part needs what this makes.
    makes: bool = False
    # `each` Godot. With `one`, the newest alone runs what a change can affect, and each runs it when everything runs.
    # `newest` alone, or one with `.NET`.
    godot: str = ""
    is_nightly: bool = False


@dataclasses.dataclass(frozen=True)
class Part:
    name: str
    title: str
    checks: list[Check]
    # Whether NAME=2/6 means something. Its commands then have `$slice`.
    is_divisible: bool = False
    # Whether it builds in `examples`. Those never run beside each other: a debug build and a release build of an example
    # write the same library, and two builds in one workspace end each other.
    uses_examples: bool = False


HEADERS = "for headers in third_party/godot/*/; do"
C_SOURCES = "gdextension_dispatch library_builds author_lines_linux crash_log_linux live_answers live_resources thread_priority thread_traps blood_script_parse blood_host"
CALLBACKS = '"$GODOT" --headless --path examples/callback_checks/godot_project'
EXAMPLES = "hello_gdblood hello_ui callback_checks inspector"
STORAGE = ("c", "runtime", "examples")


def compile_c(level: int) -> str:
    return f"""{HEADERS} for source in {C_SOURCES}; do
        clang -std=c11 -O{level} -Wall -Wextra -Werror -fPIC -Ipkg/gdblood_sys -I"$headers" -c "pkg/gdblood_sys/$source.c" -o "$work/$source.o"
    done; done
    clang -std=c11 -O{level} -Wall -Wextra -Werror -fPIC -c pkg/gdblood_state/c_library_maths.c -o $work/c_library_maths.o"""


def mock_tests(level: int) -> str:
    return f"""{HEADERS}
        clang -std=c11 -Wall -Wextra -Werror -g -O{level} -fsanitize=address,undefined -DGDBLOOD_MOCK_TEST -Ipkg/gdblood_sys -I"$headers" \\
            pkg/gdblood_sys/gdextension_dispatch.c pkg/gdblood_sys/author_lines_linux.c pkg/gdblood_sys/crash_log_linux.c pkg/gdblood_sys/thread_traps.c \\
            pkg/gdblood_sys/tests/dispatch_mock_test.c -lm -pthread -ldl -o "$work/dispatch_mock_test_{level}"
        "$work/dispatch_mock_test_{level}"
    done"""


PRIORITY_TEST = """clang -std=c11 -O2 -Wall -Wextra -Werror pkg/gdblood_sys/thread_priority.c \\
    pkg/gdblood_sys/tests/thread_priority_test.c -pthread -ldl -o "$work/thread_priority_test"
"$work/thread_priority_test"
"""

BLOOD_HOST_TEST = f"""{HEADERS}
    clang -std=c11 -Wall -Wextra -Werror -g -O1 -fsanitize=address,undefined -Ipkg/gdblood_sys -I"$headers" \\
        pkg/gdblood_sys/blood_script_parse.c pkg/gdblood_sys/tests/blood_host_test.c -lpthread -lm -o "$work/blood_host_test_asan"
    "$work/blood_host_test_asan"
    clang -std=c11 -Wall -Wextra -Werror -g -O1 -fsanitize=thread -Ipkg/gdblood_sys -I"$headers" \\
        pkg/gdblood_sys/blood_script_parse.c pkg/gdblood_sys/tests/blood_host_test.c -lpthread -lm -o "$work/blood_host_test_tsan"
    "$work/blood_host_test_tsan"
done"""

OWNED_MARKER_TEST = """clang -std=c11 -O2 -fPIC -ffunction-sections -fdata-sections -Wall -Wextra -Werror \\
    -Ipkg/gdblood_sys -Ithird_party/godot/4.7-stable -shared -Wl,--gc-sections \\
    pkg/gdblood_sys/gdextension_dispatch.c pkg/gdblood_sys/library_builds.c pkg/gdblood_sys/author_lines_linux.c \\
    pkg/gdblood_sys/crash_log_linux.c pkg/gdblood_sys/live_answers.c pkg/gdblood_sys/live_resources.c \\
    pkg/gdblood_sys/thread_priority.c pkg/gdblood_sys/thread_traps.c -lm -lpthread -ldl -o "$work/libmarker_check.so"
strip --strip-all "$work/libmarker_check.so"
LC_ALL=C grep -aFq -- "GDBLOOD_OWNED_LIBRARY_V1" "$work/libmarker_check.so"
"""


def scene(example: str) -> Check:
    # The limit only matters when a scene fails to quit by itself.
    return Check(f"scene {example}", f'"$GODOT" --headless --path examples/{example}/godot_project --quit-after 100000', GAME, 120, godot="each")


def callbacks(name: str, script: str, when: tuple[str, ...] = GAME, godot: str = "one", timeout: int = 120) -> Check:
    return Check(name, f"{CALLBACKS} --script {script}", when, timeout, godot=godot)


def storage_trap(change: str) -> Check:
    # So little memory that a list cannot grow. In a .NET build of Godot, the runtime would otherwise reserve most of it.
    return Check(f"out of memory in {change}", f"""
        ulimit -v 4000000
        export DOTNET_GCHeapHardLimit=0x4000000
        {CALLBACKS} --script storage_trap_test.gd -- {change} 2>&1 | tee "$work/storage_trap.log"
        grep -q GDBLOOD_TRAP_PASS "$work/storage_trap.log" """, STORAGE, 120, godot="one")


def command_test(part: str) -> str:
    # This path once looked like gdblood's own, whose lines no error names.
    return f'mkdir -p "$work/pkg/{part}" && scripts/gdblood_command_test.sh "$work/pkg/{part}" {part}'


def mistakes(option: str) -> str:
    return f'python3 scripts/check_command_test.py "$(mktemp -d "$work/mistakes.XXXXXX")" --slice "${{slice:-1/1}}" {option}'


def build_reload(folder: str, option: str) -> Check:
    return Check(f"build of live_reload{' for the editor' if option else ''}",
                 f'mkdir -p "$work/{folder}" && scripts/live_reload_test.sh build "$work/{folder}" {option}', GAME, 600, makes=True)


def watch(name: str, test: str) -> Check:
    return Check(f"watch: {name}", f'mkdir -p "$work/watch" && scripts/live_resources_test.sh "$work/watch" "$GODOT" {test}', ("c", "cli"), 300, godot="one")


def stress(kind: str) -> Check:
    return Check(f"storage stress with {kind}", f'mkdir -p "$work/{kind}" && scripts/storage_stress_test.sh "$work/{kind}" 2 {kind}', STORAGE, 900)


PARTS = [
    Part("repository", "Repository rules", [
        Check("invariants", "python3 scripts/check_invariants.py", ALWAYS),
        Check("signatures of the bindings", "python3 scripts/check_signatures.py", ALWAYS),
    ]),
    Part("c", "C layer", [
        Check("compile without warnings, -O0", compile_c(0), ("c",)),
        Check("compile without warnings, -O2", compile_c(2), ("c",)),
        Check("mock tests, -O0", mock_tests(0), ("c",)),
        # What a debug build has more than a release build is told apart by the optimization.
        Check("mock tests, -O2", mock_tests(2), ("c",)),
        # Without a sanitizer, because it tests a `pthread_create` of ours.
        Check("priority of threads", PRIORITY_TEST, ("c",)),
        Check("script host parser and concurrency", BLOOD_HOST_TEST, ("c",)),
        Check("embedded ownership marker survives gc-sections and strip", OWNED_MARKER_TEST, ("c",)),
    ]),
    Part("bindings", "Generated bindings", [
        Check("bindings are up to date", '"$BLOOD" run gdblood_codegen.main -- --check third_party/godot/4.7-stable/extension_api.json pkg/gdblood/generated', ("codegen", "bindings")),
        Check("codegen for every Godot", f'{HEADERS} out="$work/$(basename "$headers")"; "$BLOOD" run gdblood_codegen.main -- "${{headers}}extension_api.json" "$out" && python3 scripts/check_signatures.py --api "${{headers}}extension_api.json" "$out"; done', ("codegen", "bindings")),
    ]),
    Part("blood", "Blood: check, lint and tests", [
        Check("gdblood: check", '"$BLOOD" check', PACKAGES),
        # Named files, because the generated ones repeat Godot's own signatures.
        Check("gdblood: lint", '"$BLOOD" lint pkg/gdblood/*.blood pkg/gdblood_state/*.blood pkg/gdblood_sys/*.blood pkg/gdblood_codegen/*.blood', PACKAGES),
        Check("gdblood: tests", '"$BLOOD" test', PACKAGES),
    ]),
    Part("blood-command", "Blood: the command", [
        # The `gdblood` command is a workspace of its own, so that no game loads it.
        Check("command: check", 'cd pkg/gdblood_cli && "$BLOOD" check', COMMAND),
        Check("command: lint", 'cd pkg/gdblood_cli && "$BLOOD" lint', COMMAND),
        Check("command: tests", 'cd pkg/gdblood_cli && "$BLOOD" test', COMMAND),
    ]),
    Part("blood-examples", "Blood: the examples", [
        # The examples are a workspace of their own, like any game's.
        Check("examples: generate", "cd examples && ../gdblood generate", makes=True),
        Check("examples: check", 'cd examples && "$BLOOD" check'),
        Check("examples: tests", 'cd examples && "$BLOOD" test'),
        Check("examples: lint", 'cd examples && "$BLOOD" lint ./*/*.blood'),
        Check("lists of members agree with Blood", "python3 scripts/compare_lists_with_blood_map.py examples hello_gdblood hello_ui callback_checks csharp_interop inspector"),
    ], uses_examples=True),
    Part("command", "The command: build, and files of the author", [
        Check("gdblood command, building", command_test("build"), timeout=900),
    ]),
    Part("libraries", "The command: libraries for the editor and for exports", [
        Check("gdblood command, libraries", command_test("libraries"), timeout=900),
    ]),
    Part("command-watch", "The command: watching, and source that changes during a build", [
        Check("gdblood command, watching", command_test("watch"), timeout=600),
    ]),
    Part("rename", "The commands: rename and game", [
        Check("gdblood command, rules by themselves", command_test("commands"), ("cli", "runtime", "examples"), 900),
        Check("gdblood command, renaming", command_test("rename"), ("cli", "runtime"), 900),
    ]),
    Part("values", "The command: values in scenes that no field takes", [
        Check("gdblood command, values in scenes", command_test("values"), ("cli", "runtime"), 600),
    ]),
    Part("guide-files", "The guides' whole files build", [
        Check("gdblood command, files in the docs", command_test("docs"), ("docs", "bindings", "runtime", "cli"), 600),
    ]),
    Part("at-once", "Every command at the same time", [
        Check("commands at once", 'mkdir -p "$work/at_once" && scripts/commands_at_once_test.sh "$work/at_once"', ("cli", "runtime", "bindings"), 400),
        Check("ending a command", 'mkdir -p "$work/ends" && python3 scripts/command_ends_test.py "$work/ends/game"', ("cli", "play-command"), 300),
        Check("commands at once, for ten minutes", 'mkdir -p "$work/longer" && scripts/commands_at_once_test.sh "$work/longer" 600', is_nightly=True, timeout=1200),
    ]),
    Part("big-game", "A big game", [
        Check("build of a big game", 'mkdir -p "$work/big" && scripts/big_game_test.sh build "$work/big"', GAME, 600, makes=True),
        Check("big game", 'scripts/big_game_test.sh run "$work/big" "$GODOT"', GAME, godot="one"),
        Check("build of a large game", 'mkdir -p "$work/large" && scripts/big_game_test.sh build "$work/large" large', timeout=1800, is_nightly=True, makes=True),
        Check("large game", 'scripts/big_game_test.sh run "$work/large" "$GODOT"', godot="each", is_nightly=True),
    ]),
    Part("stress-tsan", "Objects under stress, ThreadSanitizer", [stress("tsan")], uses_examples=True),
    Part("stress-asan", "Objects under stress, AddressSanitizer", [stress("asan")], uses_examples=True),
    Part("stress-more", "Objects under stress, new seeds", [
        Check("threads hardly wait for each other", 'mkdir -p "$work/apart" && scripts/storage_stress_test.sh "$work/apart" 0 apart', is_nightly=True, timeout=1200),
        # A seed that failed is in the output, with the command that repeats it.
        Check("storage stress with new seeds", 'for kind in tsan asan; do mkdir -p "$work/new_$kind"; scripts/storage_stress_test.sh "$work/new_$kind" 6 "$kind" "${SEED:-$(date +%Y%m%d)}"; done', is_nightly=True, timeout=5000),
    ], uses_examples=True),
    Part("scenes", "Scenes in Godot", [
        *[Check(f"build of {example}", f"cd examples && ../gdblood build {example}", GAME, 600, makes=True) for example in EXAMPLES.split()],
        # What a build leaves out must not change what it keeps.
        Check("signatures of the trimmed bindings", "python3 scripts/check_signatures.py examples/.gdblood/engine/gdblood/generated", GAME),
        Check("made-up properties", 'scripts/made_up_properties.sh --check "$GODOT"', ("codegen", "bindings", "c"), 400, godot="one"),
        Check("import of the examples", f'for example in {EXAMPLES}; do "$GODOT" --headless --import --path "examples/$example/godot_project"; done', GAME, godot="each", makes=True),
        *[scene(example) for example in EXAMPLES.split()],
        Check("leak test", '"$GODOT" --headless --path examples/hello_gdblood/godot_project --script create_free_test.gd', GAME, 120, godot="one"),
        callbacks("rows of a list", "row_list_test.gd -- 10"),
        callbacks("`changed` shows a state once", "changed_test.gd", godot="each"),
        callbacks("rows that keep their nodes", "shop_rows_test.gd", godot="each"),
        callbacks("value types compute as Godot does", "value_methods_test.gd", godot="each"),
        callbacks("a job in place of another", "job_restart_test.gd", godot="each"),
        callbacks("threads give way to the game", "thread_priority_test.gd"),
        callbacks("packed surfaces are Godot's to the byte", "packed_surface_test.gd", godot="each"),
        callbacks("quit while a job runs", "job_quit_test.gd", timeout=60),
        callbacks("many objects", "many_objects_test.gd"),
        callbacks("frozen values", "frozen_values_test.gd"),
        callbacks("memory of objects after errors", "object_memory_test.gd"),
        callbacks("text files", "text_files_test.gd"),
        # Files that cannot grow over 64 KiB, in place of a full disk. `cat` has no limit, so a long log gets the output too.
        Check("text files on a full disk", f"(trap '' XFSZ; ulimit -f 64; {CALLBACKS} --script text_files_test.gd -- full 2>&1) | cat", GAME, 120, godot="one"),
        *[storage_trap(change) for change in ("push", "add_while_read", "edit_while_read", "add_page_to")],
        callbacks("lines of errors, release", "author_lines_test.gd -- release", timeout=300),
        Check("log of a crash", 'scripts/crash_log_test.sh "$(mktemp -d "$work/crash_log.XXXXXX")" "$GODOT"', GAME, 400, godot="one"),
        Check("inspector in the editor", 'GDBLOOD_INSPECTOR=1 "$GODOT" --headless --editor --path examples/inspector/godot_project', GAME, godot="each"),
    ], uses_examples=True),
    Part("debug", "Scenes in Godot, debug build", [
        # A debug build finds the author's lines by other means.
        Check("debug build of callback_checks", "cd examples && ../gdblood build callback_checks --debug", GAME, 600, makes=True),
        Check("import of the debug build", f"{CALLBACKS} --import", GAME, godot="each", makes=True),
        callbacks("lines of errors, debug", "author_lines_test.gd -- debug", timeout=300),
        # Five errors with a program that never answers. Waiting for it once is allowed.
        Check("lines of errors, without an answer", f"""mkdir -p "$work/stuck"
            printf '#!/bin/sh\\nsleep 1000\\n' >"$work/stuck/addr2line"
            chmod +x "$work/stuck/addr2line"
            PATH="$work/stuck:$PATH" {CALLBACKS} --script author_lines_test.gd -- stuck""", GAME, 60, godot="one"),
        # As with `addr2line` 2.42, which finds no line for the first address it is asked about in some of the files.
        Check("lines of errors, unknown at first", f"""mkdir -p "$work/first"
            printf '#!/bin/sh\\n%s "$@" | awk -f "%s"\\n' "$(command -v addr2line)" "$work/first/unknown.awk" >"$work/first/addr2line"
            echo '/^0x/ {{ is_known = $0 == last; last = $0; print; next }} !is_known && /:/ {{ print "blood:?"; next }} {{ print }}' >"$work/first/unknown.awk"
            chmod +x "$work/first/addr2line"
            PATH="$work/first:$PATH" {CALLBACKS} --script author_lines_test.gd -- debug""", GAME, 300, godot="one"),
        Check("scene callback_checks, debug", f"{CALLBACKS} --quit-after 100000", GAME, 120, godot="each"),
        Check("Blood values in gdb", """if ! command -v "${GDB:-gdb}" >/dev/null; then echo "Skipped: gdb is not installed (or set GDB=/path/to/gdb)"; exit; fi
            (cd examples && ../gdblood build callback_checks --for-debugger)
            scripts/gdb_blood_values_test.sh "$GODOT" "${GDB:-gdb}" """, ("runtime", "c", "examples", "scripts/gdb_blood_values.py"), 600, godot="one"),
    ], uses_examples=True),
    Part("game", "A new game: run, mistakes, exports", [
        Check("a project that was there before", 'mkdir -p "$work/pkg/existing" && scripts/existing_project_test.sh "$work/pkg/existing" "$GODOT"', GAME, 900, godot="one"),
        Check("new game", 'mkdir -p "$work/pkg/games" && scripts/new_game_test.sh "$work/pkg/games" "$GODOT"', GAME, 400, godot="each"),
        Check("3D starter and renderer honesty", 'mkdir -p "$work/pkg/starter3d" && python3 scripts/starter_3d_renderer_test.py "$work/pkg/starter3d" "$GODOT"', GAME, 600, godot="one"),
        Check("blood scripts", 'mkdir -p "$work/pkg/scripts" && scripts/blood_scripts_test.sh "$work/pkg/scripts" "$GODOT"', GAME, 600, godot="each"),
        Check("Play in the editor", 'mkdir -p "$work/pkg/play" && scripts/play_test.sh "$work/pkg/play" "$GODOT"', (*GAME, "addon"), 600, godot="each"),
        Check("Playtester DevX without Blood", 'mkdir -p "$work/pkg/playtester" && scripts/playtester_devx_test.sh "$work/pkg/playtester" "$GODOT"', (*GAME, "addon"), 600, godot="one"),
        Check("Guided local install and setup dialog", 'mkdir -p "$work/pkg/guided_setup" && python3 scripts/guided_setup_test.py "$work/pkg/guided_setup" "$GODOT"', (*GAME, "addon"), 600, godot="one"),
        Check("Godot 4.8 opt-in API", 'mkdir -p "$work/pkg/godot48" && python3 scripts/godot_48_api_test.py "$work/pkg/godot48" "$GODOT"', GAME, 600, godot="each"),
        Check("Worktree import cache and --affected", 'mkdir -p "$work/pkg/worktree_affected" && python3 scripts/worktree_affected_test.py "$work/pkg/worktree_affected" "$GODOT"', ("cli", "check"), 600, godot="one"),
        Check("exports", 'mkdir -p "$work/pkg/exports" && scripts/export_test.sh "$work/pkg/exports" "$GODOT"', (*GAME, "addon"), 900, godot="one"),
    ]),
    Part("exported", "An exported game", [
        Check("exported game, with Godot's template", """if [[ ! -e "${TEMPLATE:-}" ]]; then echo "Skipped: starting an exported game (set TEMPLATE=/path/to/linux_release.x86_64)"; exit; fi
            mkdir -p "$work/pkg/exported" && scripts/exported_game_test.sh "$work/pkg/exported" "$GODOT" "$TEMPLATE" """, GAME, 300, godot="newest"),
    ]),
    Part("csharp", "The C# example", [
        # A copy, because a newer Godot writes its own version into the project file. Without reuse, no build process stays
        # behind. Without its C# code the scene would run and say nothing.
        Check("C# example", """(cd examples && ../gdblood build csharp_interop)
            project="$(mktemp -d "$work/csharp.XXXXXX")/project"
            cp -r examples/csharp_interop/godot_project "$project"
            dotnet build "$project/CSharpInterop.csproj" -nodeReuse:false
            "$GODOT" --headless --import --path "$project"
            "$GODOT" --headless --path "$project" --quit-after 1000 2>&1 | tee "$work/csharp.log"
            grep -q "^INTEROP_PASS" "$work/csharp.log" """, GAME, 600, godot=".NET"),
    ], uses_examples=True),
    Part("reload", "Live reload in the editor", [
        build_reload("reload_debug", "--debug"),
        Check("100 reloads, debug", 'scripts/live_reload_test.sh run "$work/reload_debug" "$GODOT" 100', GAME, 500, godot="each"),
        Check("resources of a running game", 'scripts/live_resources_test.sh "$work/reload_debug" "$GODOT" resources', GAME, 450, godot="one"),
    ]),
    Part("reload-release", "Live reload, release build", [
        build_reload("reload", ""),
        Check("100 reloads, release", 'scripts/live_reload_test.sh run "$work/reload" "$GODOT" 100', ("c", "runtime"), 500, godot="one"),
    ]),
    Part("watch", "gdblood watch", [
        watch("resources", "watch_a_game"),
        watch("changed code", "watch_changed_code"),
        watch("two games", "watch_two_games"),
        watch("steady saves", "watch_steady_saves"),
        watch("endless restarts", "watch_endless_restarts"),
    ]),
    Part("mistakes", "gdblood check explains mistakes that end before Godot starts", [
        Check("mistakes before Godot starts", mistakes("--without-godot"), ("cli", "check", "bindings", "runtime"), 900),
    ], is_divisible=True),
    Part("mistakes-godot", "gdblood check explains mistakes that Godot or the running game finds", [
        Check("mistakes in Godot", mistakes("--no-without-godot"), ("cli", "check", "bindings", "runtime", "c"), 1500, godot="one"),
    ], is_divisible=True),
    Part("play", "gdblood play", [
        Check("the game to play", 'folder="$(mktemp -d "$work/play.XXXXXX")"; echo "$folder" >"$work/played"; python3 scripts/check_command_test.py "$folder" --only-make', ("cli", "play-command", "c"), 300, godot="one", makes=True),
        Check("play", 'python3 scripts/play_command_test.py "$(<"$work/played")/ball"', ("cli", "play-command", "c"), 600, godot="one"),
        Check("the game's answers", 'python3 scripts/play_server_test.py "$(<"$work/played")/ball"', ("cli", "play-command", "c"), 600, godot="one"),
        Check("unified session core (@N handles and smart settle)", 'mkdir -p "$work/handles" && python3 scripts/play_handles_test.py "$work/handles"', ("cli", "play-command"), 300, godot="one"),
        Check("visual audits, filmstrip, and diff-shot", 'mkdir -p "$work/audit" && python3 scripts/play_audit_test.py "$work/audit"', ("cli", "play-command"), 300, godot="one"),
        Check("turn deltas and input diagnostics", 'python3 scripts/play_turn_test.py "$(<"$work/played")/ball"', ("cli", "play-command", "c"), 600, godot="one"),
        Check("3D world clicking, camera aiming, frame-time gates, and 1-line audit", 'mkdir -p "$work/world_perf" && python3 scripts/play_world_perf_test.py "$work/world_perf"', ("cli", "play-command"), 300, godot="one"),
        Check("2D camera, visual overlays, contact sheets, and diff-shots", 'mkdir -p "$work/visuals" && python3 scripts/play_visuals_test.py "$work/visuals"', ("cli", "play-command"), 300, godot="one"),
        Check("action .play ergonomics, @query, Blood enums, 2D world targets, and play lint", 'mkdir -p "$work/action" && python3 scripts/play_action_test.py "$work/action"', ("cli", "play-command", "check"), 600, godot="one"),
        Check("game trace diff, @save_state moments, pin-to-test, and play reload", 'mkdir -p "$work/moments_trace" && python3 scripts/moments_trace_test.py "$work/moments_trace"', ("cli", "play-command", "runtime"), 600, godot="one"),
        Check("native playtest pins overlay and outbox handoff", 'mkdir -p "$work/playtest_pins" && python3 scripts/playtest_pins_test.py "$work/playtest_pins" "$GODOT"', ("cli", "play-command", "c"), 600, godot="one"),
    ]),
    Part("big-state-gate", "Big-state and non-ASCII release gate", [
        Check("big-state and non-ASCII release gate", 'mkdir -p "$work/big_state_gate" && python3 scripts/big_state_gate_test.py "$work/big_state_gate" "$GODOT"', ("cli", "play-command", "c", "runtime", "bindings"), 600, godot="one"),
    ]),
    Part("docs", "gdblood docs, and the guides' examples", [
        Check("a game with the docs", '[[ -e "$work/docs-game" ]] || ./gdblood new "$work/docs-game"', ("docs", "look-up", "bindings", "runtime", "cli"), makes=True),
        Check("docs", 'python3 scripts/check_docs_test.py "$work/docs-game"', ("docs", "look-up", "bindings", "runtime", "cli"), 900, godot="one"),
        Check("docs, every class", './gdblood new "$work/every-class" && python3 scripts/check_docs_test.py "$work/every-class" all', timeout=5000, godot="one", is_nightly=True),
    ]),
]


# ---------------------------------------------------------------------------
# Jobs of CI
# ---------------------------------------------------------------------------

# One runner each, and the name of a red one has to say what broke. `&2` runs two parts beside each other. These run for a
# pull request that is ready, and are what has caught faults before.
JOBS: list[tuple[str, str]] = [
    ("New game, exports, and live reload", "game reload &2"),
    ("Command: build, lint and libraries", "command libraries &2"),
    ("gdblood watch and play", "play watch command-watch &2"),
    ("Big-state and non-ASCII release gate", "big-state-gate"),
    ("Scenes in Godot, and an exported game", "scenes exported"),
    ("gdblood check, mistakes", "mistakes mistakes-godot &2"),
    ("Blood code, and values in scenes", "bindings blood blood-command blood-examples values"),
    ("C layer, and objects under stress", "c stress-tsan stress-asan"),
    ("Repository rules, docs, and the guides' files", "repository docs guide-files"),
]

# What has caught little so far, or takes long, and the folders of which every change runs it at once. A file that fits none of
# them may break it all the same, and then the night finds it.
NIGHT_JOBS: list[tuple[str, str, tuple[str, ...]]] = [
    ("Command: rename, and commands at once", "rename at-once &2", ("pkg/gdblood_cli/*rename*", "pkg/gdblood_cli/one_at_a_time*")),
    ("Big game", "big-game", ()),
    ("Debug build in Godot", "debug", ()),
    ("The C# example", "csharp", ("examples/csharp_interop/*",)),
    ("Live reload, release build", "reload-release", ("examples/live_reload/*",)),
]
AT_NIGHT = {word: folders for _, words, folders in NIGHT_JOBS for word in words.split() if word[0] != "&"}


def forgotten_by_ci() -> list[str]:
    """The parts with checks that no job of CI runs."""
    in_jobs = {word for _, words, *_ in JOBS + NIGHT_JOBS for word in words.split()}
    nightly = set(re.findall(r"\bpart: ([\w-]+)", (ROOT / ".github/workflows/nightly.yml").read_text()))
    return [f"{part.name} ({where})" for part in PARTS for is_nightly, names, where in ((False, in_jobs, "JOBS in scripts/verify.py"), (True, nightly, ".github/workflows/nightly.yml"))
            if part.name not in names and any(check.is_nightly == is_nightly for check in part.checks)]


def ci_jobs(kind: str, areas: set[str], main: str, godots: list[str]) -> list[dict]:
    """The jobs for a `kind` of run: what a change in `areas` can affect (`related`), what a pull request needs before a
    merge (`ready`), what waits for the night, or `everything`. `main` is the Godot for all that does not wait. Those of
    `godots` with `_mono` have .NET."""
    about = {area for area in areas if area.startswith("about-") or area.startswith("scripts/")}
    others = [godot for godot in godots if godot != main and not godot.endswith("_mono")]
    if kind in ("related", "ready"):
        if kind == "ready" or "all" in areas:
            now = {"ready"} | about
        else:
            now = set(areas) | ({"cli-tests"} if areas - {"docs"} else set())
        jobs = [job for title, words, *_ in JOBS + NIGHT_JOBS for job in ci_job(title, words, now, [main], godots)]
        rules = next((job for job in jobs if job["parts"] == "repository"), None)
        if rules and len(jobs) > 1:
            # They take a second, and a runner takes thirty to begin.
            jobs.remove(rules)
            jobs[0] |= {"name": f"{rules['name']}, and {jobs[0]['name']}", "parts": f"repository {jobs[0]['parts']}"}
        return jobs
    # What needs no Godot has run for the pull request.
    in_godot = [(title, " ".join(word for word in words.split() if word[0] == "&" or any(check.godot for check in part_named(word).checks))) for title, words in JOBS]
    night = [job for godot in others for title, words in in_godot for job in ci_job(title, words, {"ready"}, [godot], godots, f", Godot {godot.split('-')[0]}")]
    night += [job for title, words, _ in NIGHT_JOBS for job in ci_job(title, words, {"night"}, [main, *others], godots)]
    return night if kind == "night" else ci_jobs("ready", set(), main, godots) + night


def ci_job(title: str, words: str, areas: set[str], some: list[str], godots: list[str], where: str = "") -> list[dict]:
    """The job with these parts in the Godots `some`, or none if it has nothing to do."""
    affected = [part for part in map(part_named, (word for word in words.split() if word[0] != "&")) if choose(part, areas)]
    if not affected:
        return []
    if len(affected) == 1 and len([word for word in words.split() if word[0] != "&"]) > 1:
        title = affected[0].title
    kinds = {check.godot for part in affected for check in choose(part, areas)}
    needed = [godot for godot in godots if godot.endswith("_mono")][-1:] if ".NET" in kinds else []
    needed += some if kinds & {"one", "each", "newest"} else []
    at_once = [f"--at-once {word[1:]}" for word in words.split() if word[0] == "&" and len(affected) > 1]
    return [{"name": title + where, "areas": ",".join(sorted(areas)), "parts": " ".join([part.name for part in affected] + at_once), "godot": " ".join(needed),
             # Getting Blood's store takes longer than what these two build.
             "store": any(part.name not in ("repository", "c") for part in affected)}]


# ---------------------------------------------------------------------------
# Running
# ---------------------------------------------------------------------------

def part_named(name: str) -> Part:
    for part in PARTS:
        if part.name == name:
            return part
    sys.exit(f"verify: there is no part `{name}`. The parts are: {', '.join(part.name for part in PARTS)}")


def choose(part: Part, areas: set[str], words: str = "", is_nightly: bool = False) -> list[Check]:
    """The checks of a part that a change in `areas` can affect, with what they need made."""
    def is_wanted(check: Check) -> bool:
        is_affected = "all" in areas or any(area.startswith("scripts/") and area in check.run for area in areas)
        if part.name in AT_NIGHT and not is_nightly:
            is_affected = is_affected or "night" in areas or f"about-{part.name}" in areas
        else:
            is_affected = is_affected or "ready" in areas or bool(areas & set(check.when))
        return check.is_nightly == is_nightly and is_affected and words in check.name

    wanted = [check for check in part.checks if is_wanted(check)]
    if all(check.makes for check in wanted) and not words:
        return []
    last = max((part.checks.index(check) for check in wanted), default=-1)
    return [check for i, check in enumerate(part.checks) if check in wanted or (check.makes and i < last and check.is_nightly == is_nightly)]


# A place in a file: what Blood, Godot, clang, Python and these scripts write.
PLACE = re.compile(r"(?:res://|\./)?((?:[\w.+-]+/)*[\w.+-]+\.(?:blood|gd|py|sh|c|h|cs|md|tscn|tres|json|tsv))(?::|\", line )(\d+)")
PROBLEM = re.compile(r"error|fail|assert|drift|denies|rejected|mismatch|trap|expected|wrong|refus|does not|did not|differs|stopped", re.IGNORECASE)
COLORS = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")


def places_in(lines: list[str]) -> list[str]:
    """The files of this repository that the end of the output blames, the likeliest first."""
    global tracked
    if not tracked:
        tracked = git("ls-files").splitlines()
    found: dict[str, int] = {}
    last = lines[-120:]
    # `check --json` has a line for the file and one for its line.
    last += [f"error: {file}:{line}" for file, line in re.findall(r'"file": "([^"]+)",\s*"line": ([1-9]\d*)', "\n".join(last))]
    for age, line in enumerate(reversed(last)):
        for match in PLACE.finditer(line):
            # A game has a copy of gdblood's package.
            name = match[1].removeprefix(str(ROOT).lstrip("/") + "/").replace(".gdblood/engine/gdblood/", "pkg/gdblood/")
            files = [file for file in tracked if file == name] or [file for file in tracked if file.endswith("/" + name) and "/" in name] or \
                [file for file in tracked if file.endswith("/" + name) and not file.startswith("starter/")]
            if len(files) == 1:
                place = f"{files[0]}:{match[2]}"
                found[place] = max(found.get(place, -1000), (0 if PROBLEM.search(line) else -500) - age)
    if not found:
        # Some name the file alone.
        words = {word for line in last[-40:] if PROBLEM.search(line) for word in re.split(r"[\s:`'\"]+", line)}
        found = {f"{file}:1": 0 for file in tracked if file in words}
    return sorted(found, key=lambda place: -found[place])[:4]


tracked: list[str] = []


@dataclasses.dataclass
class Result:
    part: Part
    check: Check
    godot: str
    seconds: float
    problem: str = ""
    lines: list[str] = dataclasses.field(default_factory=list)
    places: list[str] = dataclasses.field(default_factory=list)


class Stopped(Exception):
    """Somebody wants `verify` to end."""


# The signal that ends `verify`, once there was one. Every thread looks at it, and ends its own check.
stopped_by: list[int] = []


def end_by_signals() -> None:
    for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        # `nohup` ignores SIGHUP.
        if number != signal.SIGHUP or signal.getsignal(number) != signal.SIG_IGN:
            signal.signal(number, lambda number, _: stopped_by.append(number))


def left_of(mark: str) -> list[int]:
    """The processes that have this mark in their environment. Some leave the group of their check, with `setsid`."""
    found = []
    for folder in pathlib.Path("/proc").glob("[0-9]*"):
        try:
            if f"GDBLOOD_CHECK={mark}".encode() in (folder / "environ").read_bytes().split(b"\0"):
                found.append(int(folder.name))
        except OSError:
            continue
    return found


def stop(process: subprocess.Popen, mark: str) -> None:
    """Ends a check with all that it started. The scripts clean up after a SIGTERM."""
    for number in (signal.SIGTERM, signal.SIGKILL):
        end = time.monotonic() + 4
        told: set[int] = set()
        # Again and again, because they may start others while they end.
        while time.monotonic() < end and (process.poll() is None or left_of(mark)):
            for pid in {process.pid, *left_of(mark)} - told:
                try:
                    os.kill(pid, number)
                except (ProcessLookupError, PermissionError):
                    pass
                told.add(pid)
            time.sleep(0.1)


def wait_for(process: subprocess.Popen, limit: float) -> int:
    end = time.monotonic() + limit
    while True:
        if stopped_by:
            raise Stopped
        try:
            return process.wait(min(0.2, max(0.0, end - time.monotonic())))
        except subprocess.TimeoutExpired:
            if time.monotonic() >= end:
                raise


def processes_of(group: int) -> str:
    said = subprocess.run(["ps", "-o", "etimes=,args=", "-g", str(group)], capture_output=True, text=True).stdout
    return "\n".join(line[:300] for line in said.splitlines())


def run_check(part: Part, check: Check, godot: str, work: pathlib.Path, piece: str, log: pathlib.Path) -> Result:
    failed_at = work / "failed_at"
    failed_at.unlink(missing_ok=True)
    environment = os.environ | {"work": str(work), "slice": piece, "BASH_ENV": str(ROOT / "scripts/verify_failed_line.sh"), "GDBLOOD_FAILED_AT": str(failed_at)}
    mark = environment["GDBLOOD_CHECK"] = f"{os.getpid()}-{time.monotonic_ns()}"
    if godot:
        environment["GODOT"] = godot
        # Another Godot's cache can crash an import, and parts that run beside each other have games of the same name.
        for name in ("XDG_CACHE_HOME", "XDG_DATA_HOME"):
            environment[name] = str(work / name.lower() / re.sub(r"\W+", "_", godot))
            os.makedirs(environment[name], exist_ok=True)
    limit = check.timeout * float(os.environ.get("PATIENCE", "1"))
    begin = time.monotonic()
    log.parent.mkdir(parents=True, exist_ok=True)
    problem = ""
    with log.open("wb") as output:
        process = subprocess.Popen(["bash", "-euo", "pipefail", "-c", check.run], cwd=ROOT, env=environment, stdin=subprocess.DEVNULL,
                                   stdout=output, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            code = wait_for(process, limit)
            if code != 0:
                problem = f"exit code {code}" if code > 0 else f"ended by signal {signal.Signals(-code).name}"
        except subprocess.TimeoutExpired:
            running = processes_of(process.pid)
            stop(process, mark)
            problem = f"stopped: it still ran after {limit:.0f} seconds"
            output.write(f"\nverify: {problem}. These were running, with their seconds:\n{running}\n".encode())
        except Stopped:
            stop(process, mark)
            raise
        if left_of(mark):
            stop(process, mark)
    text = COLORS.sub("", log.read_text(errors="replace"))
    lines = [line.rstrip() for line in text.splitlines() if line.strip()]
    result = Result(part, check, godot, time.monotonic() - begin, problem, lines)
    skipped = [line for line in lines if line.startswith("Skipped:")]
    if not problem and skipped and IS_CI:
        result.problem = "it skipped something, which nobody would see in CI"
        result.lines = skipped
    # A mistake in a script ends the function it is in, and what is left of that function is not checked. The script goes on and
    # counts no failure. Other checks have scripts with mistakes on purpose, and keep Godot's output to themselves.
    ended_early = [line for line in lines if line.startswith("SCRIPT ERROR:")]
    if not result.problem and ended_early and '"$GODOT" --' in check.run:
        result.problem = "a mistake in its script ended a part of it early"
    if result.problem:
        result.places = places_in(lines)
        if failed_at.exists():
            for line in failed_at.read_text().splitlines()[:1]:
                place = line.removeprefix(str(ROOT) + "/")
                if place not in result.places:
                    result.places.append(place)
    return result


@functools.cache
def version_of(godot: str) -> str:
    said = subprocess.run([godot, "--version"], capture_output=True, text=True, timeout=60).stdout.split()
    return next((word for word in said if word[:1].isdigit()), "unknown")


def short_version(godot: str) -> str:
    found = re.match(r"\d+(\.\d+)*", version_of(godot))
    return found[0] if found else "unknown"


def repeat_command(result: Result, piece: str) -> str:
    godot = f"GODOT=/path/to/godot-{'.'.join(version_of(result.godot).split('.')[:2])} " if result.godot else ""
    seed = f"SEED={os.environ['SEED']} " if "SEED" in os.environ and "SEED" in result.check.run else ""
    nightly = " --nightly" if result.check.is_nightly else ""
    if result.part.is_divisible:
        # It names those that failed itself.
        failed = [match[1] for line in result.lines if (match := re.search(r"FAILED ([^:]+):", line))]
        if failed:
            return f"{godot}CASES={shlex.quote('|'.join(failed))} scripts/verify.sh {result.part.name}{nightly}"
        return f"{godot}scripts/verify.sh {result.part.name}{'=' + piece if piece else ''}{nightly}"
    return f"{godot}{seed}scripts/verify.sh {result.part.name} -k {shlex.quote(result.check.name)}{nightly}"


def tell(result: Result, piece: str, log: pathlib.Path) -> None:
    """Says what failed, where, and how to see it again: here, beside the changed line, and on the page of the run."""
    where = f" in Godot {version_of(result.godot)}" if result.godot else ""
    command = repeat_command(result, piece)
    tail = result.lines[-60:]
    print(f"\nFAILED   {result.check.name}{where}: {result.problem}")
    for place in result.places:
        print(f"   at    {place}")
    print(f"   again {command}")
    print(f"   log   {log}\n" + "\n".join("   | " + line[:400] for line in tail) + "\n", flush=True)
    if os.environ.get("GITHUB_ACTIONS") == "true":
        said = next((line for line in reversed(tail) if PROBLEM.search(line)), result.problem)[:300]
        file = ""
        if result.places:
            path, _, number = result.places[0].rpartition(":")
            file = f"file={path},line={number},"
        escaped = f"{said}\nAgain: {command}".replace("%", "%25").replace("\r", "").replace("\n", "%0A")
        print(f"::error {file}title={result.check.name}{where}::{escaped}", flush=True)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        server, repository, commit = (os.environ.get(name, "") for name in ("GITHUB_SERVER_URL", "GITHUB_REPOSITORY", "GITHUB_SHA"))
        links = ["[`{}`]({}/{}/blob/{}/{}#L{})".format(place, server, repository, commit, *place.rsplit(":", 1)) for place in result.places]
        with open(summary, "a", encoding="utf-8") as page:
            page.write(f"### ❌ {result.check.name}{where}\n\n{result.problem}\n\n")
            if links:
                page.write(f"**Where:** {' · '.join(links)}\n\n")
            page.write(f"**Again:**\n```sh\n{command}\n```\n<details open><summary>The end of its output</summary>\n\n````\n"
                       + "\n".join(line[:400] for line in tail[-30:]) + "\n````\n</details>\n\n")


def find_programs(checks: list[Check]) -> list[str]:
    """Sets BLOOD, and returns the Godots."""
    blood = os.environ.get("BLOOD", "blood")
    if not shutil.which(blood) and (pathlib.Path.home() / ".blood/bin/blood").exists():
        blood = str(pathlib.Path.home() / ".blood/bin/blood")
    os.environ["BLOOD"] = blood
    # Blood's cache is not Godot's, which is empty at the start.
    os.environ.setdefault("BLOOD_CACHE_DIR", str(pathlib.Path(os.environ.get("XDG_CACHE_HOME") or pathlib.Path.home() / ".cache") / "blood"))
    # A cache from another run holds the results of tests too, and would report them as passed.
    os.environ["BLOOD_NO_VERDICT_CACHE"] = "1"
    godots = []
    if any(check.godot for check in checks):
        for name in filter(None, os.environ.get("GODOT", "").split(":")):
            found = shutil.which(name)
            if not found:
                sys.exit(f"verify: cannot run `{name}`, which GODOT names")
            godots.append(os.path.realpath(found))
    os.environ.pop("GODOT", None)
    return godots


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter, usage=argparse.SUPPRESS)
    parser.add_argument("parts", nargs="*")
    parser.add_argument("-k", dest="words", default="")
    parser.add_argument("--changed", nargs="?", const="", metavar="COMMIT")
    parser.add_argument("--areas", help=argparse.SUPPRESS)
    parser.add_argument("--list", action="store_true")
    parser.add_argument("--nightly", action="store_true")
    parser.add_argument("--at-once", type=int, default=1, metavar="PARTS")
    parser.add_argument("--jobs", choices=["related", "ready", "night", "everything"], help=argparse.SUPPRESS)
    parser.add_argument("--godots", default="", help=argparse.SUPPRESS)
    options = parser.parse_args()
    if forgotten := forgotten_by_ci():
        sys.exit(f"verify: no job of CI runs these parts. Name them there: {', '.join(forgotten)}")

    if options.changed is not None:
        files = changed_files(options.changed or nearest_main_line())
        areas = areas_of(files)
        print(f"verify: {len(files)} files changed: {' '.join(sorted(areas))}", file=sys.stderr)
    else:
        areas = set((options.areas or "all").split(","))
    if options.jobs:
        main_godot, *godots = options.godots.split(",")
        print(json.dumps({"areas": ",".join(sorted(areas)), "jobs": ci_jobs(options.jobs, areas, main_godot, godots)}))
        return 0

    named = [word.partition("=")[::2] for word in options.parts] or [(part.name, "") for part in PARTS]
    chosen = [(part, piece, choose(part, areas, options.words, options.nightly)) for part, piece in ((part_named(name), piece) for name, piece in named)]
    for part, piece, _ in chosen:
        if piece and not (part.is_divisible and re.fullmatch(r"\d+/\d+", piece)):
            sys.exit(f"verify: `{part.name}` cannot be divided into {piece}")
    checks = [check for _, _, some in chosen for check in some]
    if options.list:
        for part, _, some in chosen:
            if some:
                print(f"{part.name}: {part.title}")
                print("\n".join(f"    {check.name}{' (each Godot)' if check.godot else ''}" for check in some))
        return 0
    if not checks:
        print("verify: nothing to check")
        return 1 if options.words or IS_CI else 0

    godots = find_programs(checks)
    skipped: list[str] = []
    in_godot = sum(bool(check.godot) for check in checks)
    if not godots and in_godot:
        skipped.append(f"{'the only check' if in_godot == 1 else f'all {in_godot} checks'} in Godot (set GODOT=/path/to/godot-4.7:/path/to/godot-4.8)")
        print(f"Skipped: {skipped[0]}", flush=True)
        if IS_CI:
            return 1
    end_by_signals()
    is_related = not areas & {"all", "ready", "night"}
    results: list[Result] = []
    begin = time.monotonic()
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as temporary:
        logs = pathlib.Path(os.environ.get("LOGS") or tempfile.mkdtemp(prefix="gdblood-verify-"))
        lock = threading.Lock()

        def run_part(part: Part, piece: str, some: list[Check]) -> None:
            work = pathlib.Path(temporary) / part.name
            work.mkdir(exist_ok=True)
            rounds = [("", [check for check in some if not check.godot])]
            rounds += [(godot, [check for check in some if check.godot and takes(check, godot, godots, is_related)]) for godot in godots]
            if godots and any(check.godot == ".NET" for check in some) and not any(".mono" in version_of(godot) for godot in godots):
                skipped.append("the C# example (GODOT names no .NET build of Godot)")
                print(f"Skipped: {skipped[-1]}")
                if IS_CI:
                    results.append(Result(part, some[0], "", 0, "it was skipped, which nobody would see in CI"))
            is_broken = is_unbuilt = False
            for godot, those in rounds:
                for check in those:
                    if stopped_by:
                        raise Stopped
                    label = f"{part.name}: {check.name}" + (f" [{short_version(godot)}]" if godot else "") + (f" {piece}" if piece else "")
                    if is_broken:
                        print(f"not run  {label}")
                        continue
                    log = logs / (re.sub(r"[^\w.=-]+", "_", label.replace("/", "-")) + ".log")
                    result = run_check(part, check, godot, work, piece, log)
                    # Whatever was to be built is missing for the rest of the part.
                    is_broken = bool(result.problem) and check.makes
                    with lock:
                        results.append(result)
                        if result.problem:
                            tell(result, piece, log)
                        else:
                            print(f"ok {result.seconds:6.1f} s  {label}", flush=True)
                        if shown := [line for line in result.lines if line.startswith(("measured: ", "Skipped:"))]:
                            report_measures(shown)
                            skipped.extend(line.removeprefix("Skipped: ") for line in shown if line.startswith("Skipped:"))
                # What another Godot lacked may work in this one. A library that did not build is missing for all.
                is_unbuilt = is_unbuilt or (is_broken and not godot)
                is_broken = is_unbuilt

        waiting = [some for some in chosen if some[2]]
        free = threading.Condition()
        is_in_examples = False

        def run_parts() -> None:
            nonlocal is_in_examples
            while True:
                with free:
                    while (found := next((some for some in waiting if not (is_in_examples and some[0].uses_examples)), None)) is None:
                        if not waiting:
                            return
                        free.wait()
                    waiting.remove(found)
                    is_in_examples = is_in_examples or found[0].uses_examples
                try:
                    run_part(*found)
                finally:
                    with free:
                        if found[0].uses_examples:
                            is_in_examples = False
                        free.notify_all()

        try:
            if options.at_once > 1:
                # Two commands that both have to build the command first get into each other's way.
                first = Check("build of the command", "./gdblood help")
                run_check(PARTS[0], first, "", pathlib.Path(temporary), "", logs / "build_of_the_command.log")
            with concurrent.futures.ThreadPoolExecutor(options.at_once) as pool:
                for worker in [pool.submit(run_parts) for _ in range(options.at_once)]:
                    worker.result()
        except Stopped:
            pass
    failed = [result for result in results if result.problem]
    print(f"\n{len(results) - len(failed)} checks passed and {len(failed)} failed in {time.monotonic() - begin:.0f} seconds" + (f". Logs: {logs}" if failed else ""))
    for result in failed:
        print(f"FAILED   {result.part.name}: {result.check.name}: {result.problem}")
    if stopped_by:
        print(f"verify: stopped by {signal.Signals(stopped_by[0]).name}, with everything that ran. This says nothing about the rest")
        return 128 + stopped_by[0]
    if not failed and not os.environ.get("LOGS"):
        shutil.rmtree(logs, ignore_errors=True)
    if skipped:
        print(f"verify: not everything has run. Skipped: {'; '.join(dict.fromkeys(skipped))}")
    elif not failed and not options.parts and not options.words:
        print(f"ok: gdblood verification gate passed{', for what the changes can affect' if is_related else ''}")
    # Without Godot, most of what a change can break has not run.
    return 1 if failed else 3 if in_godot and not godots else 0


def takes(check: Check, godot: str, godots: list[str], is_related: bool) -> bool:
    if check.godot == ".NET":
        return ".mono" in version_of(godot)
    if check.godot == "each" or check.makes:
        return True
    return godot == newest(godots) or (check.godot == "one" and not is_related)


def newest(godots: list[str]) -> str:
    """The one that runs what a change needs only once."""
    return max(godots, key=lambda godot: [int(number) for number in re.findall(r"\d+", version_of(godot))[:3]])


def report_measures(lines: list[str]) -> None:
    print("\n".join(f"         {line}" for line in lines))
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a", encoding="utf-8") as page:
            page.write("\n".join(f"- {line}" for line in lines) + "\n")


if __name__ == "__main__":
    sys.exit(main())
