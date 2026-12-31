#!/usr/bin/env python3
"""Repository invariant checks for gdblood.

Enforces structural rules shared across local development and CI:
  1. The licences and notices are there.
  2. Vendored GDExtension header in pkg/gdblood_sys matches third_party/.
  3. No std.Unsafe usage in pkg/gdblood/ or examples/.
  4. Generated files in pkg/gdblood/generated/ keep the codegen banner.
  5. No build artifacts or editor caches are tracked in git.
  6. Every supported Godot version has its dumps: valid JSON with all 10
     expected top-level sections, taken from that version.
  7. Everything built against the minimum Godot version (generated method
     hashes, C dispatch hashes and procs, builtin layouts) still resolves in
     every newer supported version.
  8. The generated bindings call methods by number, each number is one method,
     and only values that need it take the longer way through the stage.
  9. Extensions contain no C, and the lists the `gdblood` command writes are not tracked.
 10. While the box with a state is open, the runtime calls nothing in C that may allocate or let go of an object.
 11. All Blood toolchain version and SHA-256 pin files match `.github/toolchain.env` and `.github/workflows/release.yml`.
 12. Every `@export` and `extern service` C symbol in every package is admitted by its `package.blood` `ffi.symbols` (Blood 0.0.29 `pkg_symbols_gate`).
 13. Every PowerShell script under `scripts/` passes static syntax hygiene (no unbraced `$var:` in double-quoted strings, pure ASCII `scripts/install.ps1`) and PowerShell AST parsing when `pwsh` is on PATH.
"""

from __future__ import annotations

import hashlib
import json
import re
import pathlib
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

# Nothing else would miss them. Without any other file something does not build.
REQUIRED_FILES = [
    "LICENSE",
    "NOTICE",
    "THIRD_PARTY_LICENSES.md",
]

# Oldest first. Bindings and the vendored header are generated from the first
# entry; the rest are checked for forward compatibility.
SUPPORTED_GODOT = ("4.7-stable", "4.8-stable")
MINIMUM_GODOT = SUPPORTED_GODOT[0]
GODOT_DUMPS = ROOT / "third_party/godot"

EXPECTED_API_SECTIONS = {
    "header",
    "builtin_class_sizes",
    "builtin_class_member_offsets",
    "global_constants",
    "global_enums",
    "utility_functions",
    "builtin_classes",
    "classes",
    "singletons",
    "native_structures",
}

FORBIDDEN_TRACKED_SUFFIXES = (".so", ".dylib", ".dll", ".a", ".o")
FORBIDDEN_TRACKED_SEGMENTS = ("/.godot/", "/.blood/", "/.gdblood/", "/bin/", "/gdblood_generated/")


def sha256(path: pathlib.Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def check_required_files(errors: list[str]) -> None:
    for rel in REQUIRED_FILES:
        if not (ROOT / rel).is_file():
            errors.append(f"missing required file: {rel}")


def check_vendored_header(errors: list[str]) -> None:
    canonical = GODOT_DUMPS / MINIMUM_GODOT / "gdextension_interface.h"
    vendored = ROOT / "pkg/gdblood_sys/godot_headers/gdextension_interface.h"
    if not canonical.is_file() or not vendored.is_file():
        errors.append("missing canonical or vendored gdextension_interface.h")
        return
    if sha256(canonical) != sha256(vendored):
        errors.append(
            "pkg/gdblood_sys/godot_headers/gdextension_interface.h differs from "
            f"third_party/godot/{MINIMUM_GODOT}/gdextension_interface.h"
        )


def check_no_unsafe_in_runtime_or_examples(errors: list[str]) -> None:
    for folder in ("pkg/gdblood", "pkg/gdblood_state", "examples", "starter", "starter_existing"):
        for blood_file in sorted((ROOT / folder).rglob("*.blood")):
            text = blood_file.read_text(encoding="utf-8")
            if "std.Unsafe" in text:
                rel = blood_file.relative_to(ROOT)
                errors.append(f"forbidden std.Unsafe usage in {rel}")


# Those that only count, compare, mark, or move what is there already.
CALLS_WITH_OPEN_BOX = {"counter", "job_fields", "place_of", "state_changed", "state_exchange", "state_keeps", "state_release"}


def check_calls_with_open_box(errors: list[str]) -> None:
    for blood_file in sorted((ROOT / "pkg/gdblood").glob("*.blood")):
        is_open = False
        given = 0  # How deep in the closures that a mending function gets, which it calls with a box open.
        for number, line in enumerate(blood_file.read_text(encoding="utf-8").splitlines(), 1):
            if ".Some(opened) =>" in line or "let opened =" in line or "let .Some(opened) =" in line:
                is_open = True
            is_given = given > 0 or re.search(r"\bmend(_box)?<\w+>\(", line)
            given = given + line.count("{") - line.count("}") if is_given else 0
            for call in re.findall(r"\b(?:GdExtensionDispatch|Jobs)\.(\w+)\(", line) if is_open or is_given else []:
                if call not in CALLS_WITH_OPEN_BOX:
                    errors.append(f"{blood_file.relative_to(ROOT)}:{number}: `{call}` while a box is open")
            if "opened.close()" in line or line == "}":
                is_open = False


def generated_files() -> list[pathlib.Path]:
    return sorted((ROOT / "pkg/gdblood/generated").rglob("*.blood"))


def check_generated_banners(errors: list[str]) -> None:
    if not (ROOT / "pkg/gdblood/generated/classes/object.blood").is_file():
        errors.append("missing generated class files in pkg/gdblood/generated/classes/")
    for path in generated_files():
        if not path.read_text(encoding="utf-8").startswith("// Generated by gdblood_codegen from "):
            errors.append(f"missing codegen banner on {path.relative_to(ROOT)}")


def load_godot_dumps(errors: list[str]) -> dict[str, tuple[dict, dict]]:
    """Returns `{version: (extension_api, gdextension_interface)}`."""
    present = {p.name for p in GODOT_DUMPS.iterdir() if p.is_dir()}
    if present != set(SUPPORTED_GODOT):
        errors.append(
            f"third_party/godot/ has {sorted(present)} but SUPPORTED_GODOT is "
            f"{list(SUPPORTED_GODOT)}"
        )

    dumps = {}
    for version in SUPPORTED_GODOT:
        folder = GODOT_DUMPS / version
        names = ("extension_api.json", "gdextension_interface.json", "gdextension_interface.h")
        absent = [name for name in names if not (folder / name).is_file()]
        if absent:
            errors.append(f"missing from third_party/godot/{version}/: {absent}")
            continue
        api = json.loads((folder / names[0]).read_text(encoding="utf-8"))
        interface = json.loads((folder / names[1]).read_text(encoding="utf-8"))
        missing = EXPECTED_API_SECTIONS - set(api.keys())
        if missing:
            errors.append(f"{version} extension_api.json missing sections: {sorted(missing)}")
            continue
        header = api["header"]
        dumped = f"{header['version_major']}.{header['version_minor']}-{header['version_status']}"
        if dumped != version:
            errors.append(f"third_party/godot/{version}/extension_api.json was dumped from {dumped}")
        dumps[version] = (api, interface)
    return dumps


def check_built_for_minimum(errors: list[str], dumps: dict[str, tuple[dict, dict]]) -> None:
    if MINIMUM_GODOT not in dumps:
        return
    full_name = dumps[MINIMUM_GODOT][0]["header"]["version_full_name"]
    for path in generated_files():
        if f" from {full_name} (" not in path.read_text(encoding="utf-8").splitlines()[0]:
            errors.append(f"{path.relative_to(ROOT)} was not generated from {full_name}")

    minimum = MINIMUM_GODOT.split("-")[0]
    for path in sorted((ROOT / "examples").rglob("*.gdextension")):
        if f'compatibility_minimum = "{minimum}"' not in path.read_text(encoding="utf-8"):
            errors.append(f"{path.relative_to(ROOT)} must set compatibility_minimum to {minimum}")


# The form, number, class, method and hash of a call in the generated bindings.
NUMBERED_CALL = re.compile(r'GodotCalls\.(find|begin|call[0148]_\w+)\((\d+), "(\w+)\.(\w+)", (\d+)[,)]')
SINGLETON_CALL = re.compile(r'GodotCalls\.singleton\((\d+), "(\w+)"\)')
MATH_TYPES_IN_CELLS = {
    "Vector2", "Vector2i", "Vector3", "Vector3i", "Vector4", "Vector4i", "Rect2", "Rect2i", "Plane", "Quaternion", "Color",
}
LARGE_MATH_TYPES = {"Transform2D", "AABB", "Basis", "Transform3D", "Projection"}


def check_numbered_calls(errors: list[str], api: dict) -> None:
    """Checks that a number stands for one method, and that nothing went back to a slower way.

    Godot is given whatever the table holds for a number, so two methods with one number would be
    called with each other's arguments.
    """
    generated = "".join(path.read_text(encoding="utf-8") for path in generated_files())
    dispatch = (ROOT / "pkg/gdblood_sys/gdextension_dispatch.c").read_text(encoding="utf-8")
    for slow in ("of_str(", ".get_method_bind("):
        if slow in generated:
            errors.append(f"the generated bindings use `{slow}`, which converts or looks up names on every call")

    calls = NUMBERED_CALL.findall(generated)
    singletons = SINGLETON_CALL.findall(generated)
    if not calls or len(singletons) != generated.count("GodotCalls.singleton("):
        errors.append("check_numbered_calls no longer recognizes the generated calls")
    for what, slots, found in (
        ("method", "GDBLOOD_METHOD_SLOTS", {(int(number), (cls, name, value)) for _, number, cls, name, value in calls}),
        ("singleton", "GDBLOOD_SINGLETON_SLOTS", {(int(number), name) for number, name in singletons}),
    ):
        numbers = [number for number, _ in found]
        if len(numbers) != len(set(numbers)):
            errors.append(f"two generated {what}s have the same number")
        if len(numbers) != len({of for _, of in found}):
            errors.append(f"a generated {what} has two numbers")
        size = re.search(rf"#define {slots} (\d+)", dispatch)
        if not size or max(numbers, default=0) >= int(size[1]):
            errors.append(f"{slots} is too small for the generated {what}s")

    classes = {cls["name"] for cls in api["classes"]}

    def is_plain(kind: str) -> bool:
        return kind in ("int", "float", "bool", "RID") or kind in classes or kind.startswith(("enum::", "bitfield::"))

    def cells(kind: str) -> int:
        if kind in MATH_TYPES_IN_CELLS:
            return 2 if kind not in ("Vector2", "Vector2i") else 1
        return 1 if is_plain(kind) else 99

    methods = {(cls["name"], method["name"]): method for cls in api["classes"] for method in cls.get("methods", [])}
    for form, _, cls, name, _ in calls:
        method = methods.get((cls, name))
        if form != "begin" or not method or method["is_static"] or method["is_vararg"]:
            continue
        result = method.get("return_value", {}).get("type", "")
        arguments = [argument["type"] for argument in method.get("arguments", [])]
        in_cells = sum(map(cells, arguments)) <= 8 or (not result and arguments in [[large] for large in LARGE_MATH_TYPES])
        if in_cells and (not result or is_plain(result) or result in MATH_TYPES_IN_CELLS | LARGE_MATH_TYPES):
            errors.append(f"{cls}.{name} takes the longer way through the stage, although its values are plain")


def check_forward_compatibility(errors: list[str], dumps: dict[str, tuple[dict, dict]]) -> None:
    """Checks each hash, proc and layout the build relies on in every version.

    Godot looks a method up by its current hash and then by its
    `hash_compatibility` list, so an older hash is fine while it is listed.
    """
    generated = "".join(path.read_text(encoding="utf-8") for path in generated_files())
    dispatch = (ROOT / "pkg/gdblood_sys/gdextension_dispatch.c").read_text(encoding="utf-8")

    numbered = NUMBERED_CALL.findall(generated)
    binds = {(cls, name, int(value)) for _, _, cls, name, value in numbered}
    virtuals = re.findall(r"const VIRTUAL_HASH_(\w+): u32 = (\d+)", generated)
    procs = set(re.findall(r'gdblood_load_symbol\(.*?, "(\w+)"\)', dispatch))
    # The arrays' procs are in a table, and each has a second one for reading.
    in_table = re.findall(r'"((?:packed_\w+|array)_operator_index)"\}', dispatch)
    procs.update(in_table, (f"{name}_const" for name in in_table))
    if len(in_table) != 11:
        errors.append("check_forward_compatibility no longer recognizes the procs for packed arrays")
    c_hashes = dict(re.findall(r"#define GDBLOOD_HASH_(\w+) (\d+)LL", dispatch))
    utility_re = re.compile(r'\.get_utility_function\("(\w+)", (\d+)\)')
    used_utilities = {(name, int(value)) for name, value in utility_re.findall(generated)}
    if len(utility_re.findall(generated)) != generated.count(".get_utility_function("):
        errors.append("check_forward_compatibility no longer recognizes every generated get_utility_function call")
    value_type = re.compile(r'\.get_value_method\((\d+), "(\w+)", "(\w+)", (\d+)\)')
    value_methods = {(int(tag), name, method, int(value)) for tag, name, method, value in value_type.findall(generated)}
    constructors = {(int(tag), int(index)) for tag, index in re.findall(r"\.get_value_constructor\((\d+), (\d+)\)", generated)}
    if len(value_type.findall(generated)) != generated.count(".get_value_method(") or not value_methods or not constructors:
        errors.append("check_forward_compatibility no longer recognizes every generated call on a value type")
    if len(numbered) != len(re.findall(r"GodotCalls\.(?:find|begin|call)", generated)):
        errors.append("check_forward_compatibility no longer recognizes every generated call of a method")
    if not binds or not used_utilities or not virtuals or not procs or set(c_hashes) != {"UTILITY_PRINT", "OBJECT_EMIT_SIGNAL", "OBJECT_NOTIFICATION", "CLASSDB_CLASS_EXISTS", "CLASSDB_CLASS_GET_API_TYPE", "CLASSDB_IS_PARENT_CLASS", "PROJECT_SETTINGS_GET_GLOBAL_CLASS_LIST", "OBJECT_IS_CLASS", "ENGINE_IS_EDITOR_HINT", "NODE_GET_NAME", "NODE_IS_NODE_READY", "REFCOUNTED_UNREFERENCE", "PACKED_SIZE", "PACKED_RESIZE", "DICTIONARY_LIST", "FILE_ACCESS_FILE_EXISTS"}:
        errors.append("check_forward_compatibility no longer recognizes the hashes and procs in use")
        return
    used_utilities.add(("print", int(c_hashes["UTILITY_PRINT"])))
    binds.add(("Object", "emit_signal", int(c_hashes["OBJECT_EMIT_SIGNAL"])))
    binds.add(("Object", "notification", int(c_hashes["OBJECT_NOTIFICATION"])))
    binds.add(("Node", "get_name", int(c_hashes["NODE_GET_NAME"])))
    binds.add(("ClassDB", "class_exists", int(c_hashes["CLASSDB_CLASS_EXISTS"])))
    binds.add(("ClassDB", "class_get_api_type", int(c_hashes["CLASSDB_CLASS_GET_API_TYPE"])))
    binds.add(("ProjectSettings", "get_global_class_list", int(c_hashes["PROJECT_SETTINGS_GET_GLOBAL_CLASS_LIST"])))
    binds.add(("ClassDB", "is_parent_class", int(c_hashes["CLASSDB_IS_PARENT_CLASS"])))
    binds.add(("Object", "is_class", int(c_hashes["OBJECT_IS_CLASS"])))
    binds.add(("Engine", "is_editor_hint", int(c_hashes["ENGINE_IS_EDITOR_HINT"])))
    binds.add(("RefCounted", "unreference", int(c_hashes["REFCOUNTED_UNREFERENCE"])))
    binds.add(("Node", "is_node_ready", int(c_hashes["NODE_IS_NODE_READY"])))
    binds.add(("FileAccess", "file_exists", int(c_hashes["FILE_ACCESS_FILE_EXISTS"])))

    for version, (api, interface) in dumps.items():
        accepted = {}
        virtual_hashes = {}
        for cls in api["classes"]:
            for method in cls.get("methods", []):
                key = (cls["name"], method["name"])
                if method["is_virtual"]:
                    # Matches the constant name without repeating the emitter's snake_case rules.
                    virtual_hashes["".join(key).replace("_", "").upper()] = method["hash"]
                else:
                    accepted[key] = {method["hash"], *method.get("hash_compatibility", [])}
        for cls, name, value in sorted(binds):
            if value not in accepted.get((cls, name), set()):
                errors.append(f"Godot {version} does not accept {cls}.{name} with hash {value}")
        for name, value in virtuals:
            if virtual_hashes.get(name.replace("_", "")) != int(value):
                errors.append(f"Godot {version} calls virtual {name} with a hash other than {value}")

        utilities = {f["name"]: f["hash"] for f in api["utility_functions"]}
        for name, value in sorted(used_utilities):
            if utilities.get(name) != value:
                errors.append(f"Godot {version} does not accept {name} with hash {value}")

        types = {c["name"]: c for c in api["builtin_classes"]}
        for _, name, method, value in sorted(value_methods):
            if value not in {m["hash"] for m in types[name].get("methods", []) if m["name"] == method}:
                errors.append(f"Godot {version} does not accept {name}.{method} with hash {value}")
        # A constructor has no hash, only its place in the list.
        built_for = {c["name"]: c for c in dumps[MINIMUM_GODOT][0]["builtin_classes"]}
        names = {tag: name for tag, name, _, _ in value_methods}
        for tag, index in sorted(constructors):
            if tag not in names or types[names[tag]]["constructors"][index] != built_for[names[tag]]["constructors"][index]:
                errors.append(f"Godot {version} changes constructor {index} of {names.get(tag, tag)}")
        for array in api["builtin_classes"]:
            hashes = {method["name"]: method["hash"] for method in array.get("methods", [])}
            for name in ("size", "resize"):
                value = int(c_hashes[f"PACKED_{name.upper()}"])
                if (array["name"].startswith("Packed") or array["name"] == "Array") and hashes.get(name) != value:
                    errors.append(f"Godot {version} does not accept {array['name']}.{name} with hash {value}")
            for name in ("keys", "values"):
                if array["name"] == "Dictionary" and hashes[name] != int(c_hashes["DICTIONARY_LIST"]):
                    errors.append(f"Godot {version} does not accept Dictionary.{name} with hash {c_hashes['DICTIONARY_LIST']}")

        missing_procs = procs - {proc["name"] for proc in interface["interface"]}
        if missing_procs:
            errors.append(f"Godot {version} does not provide procs {sorted(missing_procs)}")

        for section in ("builtin_class_sizes", "builtin_class_member_offsets"):
            built_for = builtin_layouts(dumps[MINIMUM_GODOT][0], section)
            if not built_for.items() <= builtin_layouts(api, section).items():
                errors.append(f"Godot {version} changes float_64 {section} from {MINIMUM_GODOT}")


def builtin_layouts(api: dict, section: str) -> dict[str, str]:
    for config in api[section]:
        if config["build_configuration"] == "float_64":
            key = "sizes" if section == "builtin_class_sizes" else "classes"
            return {entry["name"]: json.dumps(entry) for entry in config[key]}
    raise ValueError(f"{section} has no float_64 configuration")


def check_extensions_are_blood_only(errors: list[str]) -> None:
    for source in sorted([*(ROOT / "examples").rglob("*.[ch]"), *(ROOT / "starter").rglob("*.[ch]")]):
        # `.blood` and `.gdblood` hold what Blood and the `gdblood` command wrote.
        if not {".blood", ".gdblood"} & set(source.parts):
            errors.append(f"extensions must not need C: {source.relative_to(ROOT)}")


def check_tracked_artifacts(errors: list[str]) -> None:
    result = subprocess.run(
        ["git", "ls-files"],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=True,
    )
    for line in result.stdout.splitlines():
        normalized = "/" + line
        if line.endswith(FORBIDDEN_TRACKED_SUFFIXES):
            errors.append(f"tracked binary artifact: {line}")
        for seg in FORBIDDEN_TRACKED_SEGMENTS:
            if seg in normalized:
                errors.append(f"tracked build/cache path: {line}")


def check_blood_toolchain_pins(errors: list[str]) -> None:
    """Enforces single-sourced Blood version and SHA-256 pins across CI, installers, CLI, and scripts."""
    toolchain_env = (ROOT / ".github/toolchain.env").read_text(encoding="utf-8")
    ver_match = re.search(r"^BLOOD_VERSION=(\S+)$", toolchain_env, re.M)
    linux_sha_match = re.search(r"^BLOOD_SHA256=([0-9a-f]{64})$", toolchain_env, re.M)
    if not ver_match or not linux_sha_match:
        errors.append(".github/toolchain.env missing BLOOD_VERSION or BLOOD_SHA256")
        return
    ver = ver_match.group(1)
    linux_sha = linux_sha_match.group(1)

    release_yml = (ROOT / ".github/workflows/release.yml").read_text(encoding="utf-8")
    rel_ver = re.search(r'^\s*BLOOD_VERSION:\s*"([^"]+)"', release_yml, re.M)
    win_sha_m = re.search(r'^\s*BLOOD_WINDOWS_SHA256:\s*"([0-9a-f]{64})"', release_yml, re.M)
    macos_sha_m = re.search(r'^\s*BLOOD_MACOS_SHA256:\s*"([0-9a-f]{64})"', release_yml, re.M)
    macos_inst_m = re.search(r'^\s*BLOOD_MACOS_INSTALLER_SHA256:\s*"([0-9a-f]{64})"', release_yml, re.M)
    if not (rel_ver and win_sha_m and macos_sha_m and macos_inst_m):
        errors.append(".github/workflows/release.yml missing Blood pin variables")
        return
    if rel_ver.group(1) != ver:
        errors.append(
            f".github/workflows/release.yml BLOOD_VERSION ({rel_ver.group(1)}) != "
            f".github/toolchain.env ({ver})"
        )
    win_sha = win_sha_m.group(1)
    macos_sha = macos_sha_m.group(1)
    macos_inst_sha = macos_inst_m.group(1)

    escaped_ver = ver.replace(".", r"\.")
    required_substrings = [
        ("pkg/gdblood_cli/library_source.blood", f'pub const WANTED_BLOOD: str = "{ver}"'),
        ("scripts/library_source.sh", f'BLOOD_VERSION="blood {ver}"'),
        ("starter/godot/addons/gdblood/source_hash.gd", f'const FALLBACK_WANTED_BLOOD := "{ver}"'),
        ("starter/godot/addons/gdblood/setup_dialog.gd", f'probe.get("wanted_blood", "{ver}")'),
        (".github/workflows/installer-test.yml", f"Expected Blood {ver},"),
        (".github/workflows/installer-test.yml", f"Expected Blood {ver} after re-run,"),
        (".github/workflows/installer-test.yml", f"grep -q '{escaped_ver}'"),
        ("benchmarks/workspace.blood", f'toolchain: "{ver}"'),
        ("scripts/install.sh", f'BLOOD_VERSION="{ver}"'),
        ("scripts/install.sh", f'BLOOD_LINUX_SHA256="{linux_sha}"'),
        ("scripts/install.sh", f'BLOOD_MACOS_SHA256="{macos_sha}"'),
        ("scripts/install.sh", f'BLOOD_MACOS_INSTALLER_SHA256="{macos_inst_sha}"'),
        ("scripts/install.ps1", f"$BloodVersion = '{ver}'"),
        ("scripts/install.ps1", f"$BloodWindowsSha256 = '{win_sha}'"),
        ("scripts/macos_native/downloads.sh", f"blood_archive=blood-{ver}-macos-arm64.tar.gz"),
        ("scripts/macos_native/downloads.sh", f"blood_sum={macos_sha}"),
        ("scripts/macos_native/downloads.sh", f"releases/download/v{ver}/"),
        ("scripts/macos_native/downloads.sh", f"anomalyco/blood/v{ver}/tools/install/install.sh"),
        ("scripts/macos_native/downloads.sh", macos_inst_sha),
        ("scripts/macos_native/downloads.sh", f"--version {ver}"),
        ("scripts/windows_native/build_on_pc.ps1", f"releases/download/v{ver}/blood-{ver}-windows-x86_64.zip"),
        ("scripts/windows_native/build_on_pc.ps1", f"anomalyco/blood/v{ver}/tools/install/install.ps1"),
        ("scripts/windows_native/build_on_pc.ps1", f"{win_sha}  blood-{ver}-windows-x86_64.zip"),
        ("scripts/windows_native/play_on_pc.ps1", f"releases/download/v{ver}/blood-{ver}-windows-x86_64.zip"),
        ("scripts/windows_native/play_on_pc.ps1", win_sha),
    ]
    for rel, expected in required_substrings:
        path = ROOT / rel
        if not path.is_file():
            errors.append(f"missing Blood pin file: {rel}")
            continue
        if expected not in path.read_text(encoding="utf-8"):
            errors.append(f"{rel} is out of sync with Blood {ver} pins (missing `{expected}`)")


def _admits_symbol(patterns: list[str], symbol: str) -> bool:
    for pattern in patterns:
        if pattern == symbol:
            return True
        if pattern.endswith("*") and symbol.startswith(pattern[:-1]):
            return True
    return False


def _package_blood_files(pkg_dir: pathlib.Path) -> list[pathlib.Path]:
    files: list[pathlib.Path] = []
    stack = [pkg_dir]
    while stack:
        current = stack.pop()
        for entry in sorted(current.iterdir()):
            if entry.is_dir():
                if entry.name.startswith(".") or entry.name in ("generated", "gdblood_generated"):
                    continue
                if (entry / "package.blood").is_file():
                    continue
                stack.append(entry)
            elif entry.suffix == ".blood" and entry.name != "package.blood":
                files.append(entry)
    return files


def check_ffi_symbols_declared(errors: list[str]) -> None:
    """Verifies every package's `@export` and `extern service` C symbols are admitted by its `ffi.symbols`."""
    roots = ("pkg", "examples", "starter", "starter_existing", "benchmarks", "scripts")
    manifests: list[pathlib.Path] = []
    for folder in roots:
        base = ROOT / folder
        if not base.is_dir():
            continue
        for manifest in sorted(base.rglob("package.blood")):
            if {".blood", ".gdblood", "generated", "gdblood_generated"} & set(manifest.parts):
                continue
            manifests.append(manifest)

    export_re = re.compile(r'^\s*@export\(\s*"([^"]+)"\s*\)')
    extern_start_re = re.compile(
        r'^\s*(?:pub\s+|priv\s+)?(?:shareable\s+)?extern\s+(?:"[^"]*"\s+)?(?:shareable\s+)?service\b'
    )
    extern_sym_re = re.compile(r'=\s*"([^"]+)"')
    checked_symbols = 0
    checked_services = 0

    for manifest in manifests:
        text = "\n".join(line.split("//", 1)[0] for line in manifest.read_text(encoding="utf-8").splitlines())
        sym_match = re.search(r"\bsymbols\s*:\s*\[([^\]]*)\]", text, re.S)
        patterns = re.findall(r'"([^"]+)"', sym_match.group(1)) if sym_match else []
        for blood_file in _package_blood_files(manifest.parent):
            extern_depth = 0
            in_extern = False
            in_multiline_str = False
            for lineno, raw_line in enumerate(blood_file.read_text(encoding="utf-8").splitlines(), 1):
                if in_multiline_str:
                    if raw_line.count('"""') % 2 == 1:
                        in_multiline_str = False
                    continue
                line = raw_line.split("//", 1)[0]
                if line.count('"""') % 2 == 1:
                    in_multiline_str = True
                    continue
                m = export_re.match(line)
                if m:
                    checked_symbols += 1
                    if not _admits_symbol(patterns, m.group(1)):
                        errors.append(
                            f"{blood_file.relative_to(ROOT)}:{lineno}: @export(\"{m.group(1)}\") "
                            f"is not admitted by {manifest.relative_to(ROOT)} ffi.symbols"
                        )
                if not in_extern and extern_start_re.match(line):
                    in_extern = True
                    checked_services += 1
                    extern_depth = line.count("{") - line.count("}")
                    for sym in extern_sym_re.findall(line):
                        checked_symbols += 1
                        if not _admits_symbol(patterns, sym):
                            errors.append(
                                f"{blood_file.relative_to(ROOT)}:{lineno}: extern symbol \"{sym}\" "
                                f"is not admitted by {manifest.relative_to(ROOT)} ffi.symbols"
                            )
                    if extern_depth <= 0 and "{" in line:
                        in_extern = False
                    continue
                if in_extern:
                    for sym in extern_sym_re.findall(line):
                        checked_symbols += 1
                        if not _admits_symbol(patterns, sym):
                            errors.append(
                                f"{blood_file.relative_to(ROOT)}:{lineno}: extern symbol \"{sym}\" "
                                f"is not admitted by {manifest.relative_to(ROOT)} ffi.symbols"
                            )
                    extern_depth += line.count("{") - line.count("}")
                    if extern_depth <= 0:
                        in_extern = False

    if checked_symbols < 400 or checked_services < 4:
        errors.append(
            "check_ffi_symbols_declared no longer recognizes the repository's "
            f"@export and extern service declarations (found {checked_symbols} symbols in {checked_services} services)"
        )


VALID_PS_SCOPES = {
    "env",
    "script",
    "global",
    "local",
    "private",
    "using",
    "variable",
    "function",
    "alias",
}


def _scan_ps_unbraced_colon_vars(text: str) -> list[tuple[int, str]]:
    """Finds invalid unbraced `$ident:` inside PowerShell double-quoted strings and `@"..."@` here-strings."""
    bad: list[tuple[int, str]] = []
    var_colon_re = re.compile(r"(?<!`)\$([A-Za-z_][A-Za-z0-9_]*):")
    in_dq = False
    in_sq = False
    in_dq_here = False
    in_sq_here = False
    in_block_comment = False

    for lineno, line in enumerate(text.splitlines(), 1):
        i = 0
        n = len(line)
        buf: list[str] = []
        dq_chunks: list[str] = []

        if in_dq_here:
            if line.startswith('"@'):
                in_dq_here = False
                i = 2
            else:
                for m in var_colon_re.finditer(line):
                    if m.group(1).lower() not in VALID_PS_SCOPES:
                        bad.append((lineno, m.group(1)))
                continue
        elif in_sq_here:
            if line.startswith("'@"):
                in_sq_here = False
                i = 2
            else:
                continue

        while i < n:
            ch = line[i]
            if in_block_comment:
                if line[i : i + 2] == "#>":
                    in_block_comment = False
                    i += 2
                else:
                    i += 1
                continue
            if not in_dq and not in_sq:
                if line[i : i + 2] == "<#":
                    in_block_comment = True
                    i += 2
                    continue
                if ch == "#":
                    break
                if line[i : i + 2] == '@"' and line[i + 2 :].strip() == "":
                    in_dq_here = True
                    break
                if line[i : i + 2] == "@'" and line[i + 2 :].strip() == "":
                    in_sq_here = True
                    break
                if ch == "'":
                    in_sq = True
                elif ch == '"':
                    in_dq = True
                    buf = []
            elif in_sq:
                if ch == "'":
                    if i + 1 < n and line[i + 1] == "'":
                        i += 1
                    else:
                        in_sq = False
            elif in_dq:
                if ch == "`" and i + 1 < n:
                    i += 1
                elif ch == '"':
                    if i + 1 < n and line[i + 1] == '"':
                        i += 1
                    else:
                        in_dq = False
                        dq_chunks.append("".join(buf))
                        buf = []
                else:
                    buf.append(ch)
            i += 1

        if in_dq and buf:
            dq_chunks.append("".join(buf))
        for chunk in dq_chunks:
            for m in var_colon_re.finditer(chunk):
                if m.group(1).lower() not in VALID_PS_SCOPES:
                    bad.append((lineno, m.group(1)))
    return bad


def check_powershell_scripts(errors: list[str]) -> None:
    """Checks PowerShell scripts under scripts/ for parser hazards, ASCII hygiene, and AST validity."""
    ps1_files = sorted((ROOT / "scripts").rglob("*.ps1"))
    if not ps1_files:
        errors.append("no PowerShell scripts found under scripts/")
        return

    install_ps1 = ROOT / "scripts/install.ps1"
    if install_ps1.is_file():
        raw = install_ps1.read_bytes()
        for lineno, line in enumerate(raw.splitlines(), 1):
            if any(b > 127 for b in line):
                errors.append(
                    f"scripts/install.ps1:{lineno}: contains non-ASCII byte (Windows PowerShell 5.1 requires ASCII-only)"
                )
                break

    for path in ps1_files:
        rel = path.relative_to(ROOT)
        text = path.read_text(encoding="utf-8")
        for lineno, name in _scan_ps_unbraced_colon_vars(text):
            errors.append(
                f"{rel}:{lineno}: invalid unbraced `${name}:` inside double-quoted PowerShell string "
                f"(use `${{{name}}}:`)"
            )

    pwsh = shutil.which("pwsh")
    if pwsh:
        ps_cmd = (
            "$ErrorActionPreference = 'Stop'; "
            "$paths = @([Console]::In.ReadToEnd() | ConvertFrom-Json); "
            "$failed = $false; "
            "foreach ($p in $paths) { "
            "  $toks = $null; $errs = $null; "
            "  $null = [System.Management.Automation.Language.Parser]::ParseFile($p, [ref]$toks, [ref]$errs); "
            "  if ($errs -and $errs.Count -gt 0) { "
            "    $failed = $true; "
            "    foreach ($e in $errs) { "
            "      [Console]::Error.WriteLine(\"$($p):$($e.Extent.StartLineNumber):$($e.Extent.StartColumnNumber): $($e.Message)\") "
            "    } "
            "  } "
            "}; "
            "if ($failed) { exit 1 }"
        )
        res = subprocess.run(
            [pwsh, "-NoProfile", "-Command", ps_cmd],
            input=json.dumps([str(p) for p in ps1_files]),
            cwd=ROOT,
            capture_output=True,
            text=True,
        )
        if res.returncode != 0:
            details = (res.stderr.strip() or res.stdout.strip()).splitlines()
            if not details:
                errors.append(f"pwsh AST parse failed with exit code {res.returncode}")
            else:
                for line in details:
                    errors.append(f"pwsh AST parse error: {line}")


def main() -> int:
    errors: list[str] = []
    check_required_files(errors)
    check_vendored_header(errors)
    check_no_unsafe_in_runtime_or_examples(errors)
    check_calls_with_open_box(errors)
    check_generated_banners(errors)
    check_extensions_are_blood_only(errors)
    check_blood_toolchain_pins(errors)
    check_ffi_symbols_declared(errors)
    check_powershell_scripts(errors)
    dumps = load_godot_dumps(errors)
    check_built_for_minimum(errors, dumps)
    if MINIMUM_GODOT in dumps:
        check_forward_compatibility(errors, dumps)
        check_numbered_calls(errors, dumps[MINIMUM_GODOT][0])
    check_tracked_artifacts(errors)

    if errors:
        for err in errors:
            print(f"invariant error: {err}", file=sys.stderr)
        return 1

    print("ok: gdblood invariants passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
