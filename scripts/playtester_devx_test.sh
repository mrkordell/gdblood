#!/usr/bin/env bash
# Verifies pure-GDScript source-hash / `.made-from` parity against Blood `gdblood library hash`
# AND tests the Playtester vs Developer missing-Blood flows inside Godot's editor (no Blood/gdblood needed for Play).
#
#   scripts/playtester_devx_test.sh FOLDER GODOT
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(cd "$1" && pwd)"
godot="$(realpath "$(command -v "$2")")"

fail() {
  echo "scripts/playtester_devx_test.sh: FAIL: $1" >&2
  [[ ! -f "$work/log" ]] || cat "$work/log" >&2
  exit 1
}

echo "=== Part 1: Bit-for-bit Blood vs GDScript source_hash parity ==="
# Ensure the gdblood CLI binary is built so `gdblood library hash` works cleanly.
"$ROOT/gdblood" --version >/dev/null

# Prepare edge-case test workspaces and compute authoritative hashes with Blood `gdblood library hash`.
cases_dir="$work/hash_cases"
rm -rf "$cases_dir"
mkdir -p "$cases_dir/slash/ball" "$cases_dir/lf/ball" "$cases_dir/crlf/ball" \
         "$cases_dir/edge/ball/nested_proj" "$cases_dir/edge/ball/.hidden" "$cases_dir/edge/ball/gdblood_generated" \
         "$cases_dir/checks/game" "$cases_dir/checks/godot/bin"

printf 'Workspace {\n    members: [\n        "ball/"\n    ]\n}\n' >"$cases_dir/slash/workspace.blood"
printf 'namespace ball\npub const N: i64 = 1\n' >"$cases_dir/slash/ball/main.blood"

printf 'Workspace {\n    members: [\n        "ball"\n    ]\n}\n' >"$cases_dir/lf/workspace.blood"
printf 'namespace ball\npub const N: i64 = 1\n' >"$cases_dir/lf/ball/main.blood"

printf 'Workspace {\r\n    members: [\r\n        "ball"\r\n    ]\r\n}\r\n' >"$cases_dir/crlf/workspace.blood"
printf 'namespace ball\r\npub const N: i64 = 1\r\n' >"$cases_dir/crlf/ball/main.blood"

printf 'Workspace {\n    members: [\n        "ball"\n    ]\n}\n' >"$cases_dir/edge/workspace.blood"
printf 'a\rb\nline\r\r\nend\r' >"$cases_dir/edge/ball/edge.txt"
printf '\x00\r\n' >"$cases_dir/edge/ball/bin.dat"
: >"$cases_dir/edge/ball/empty.txt"
printf 'config_version=5\n' >"$cases_dir/edge/ball/nested_proj/project.godot"
printf 'ignored\n' >"$cases_dir/edge/ball/nested_proj/ignored.blood"
printf 'ignored\n' >"$cases_dir/edge/ball/.hidden/skip.blood"
printf 'ignored\n' >"$cases_dir/edge/ball/gdblood_generated/skip.blood"

# Checks workspace for `.made-from` verification codes.
printf 'Workspace {\n    members: [\n        "game"\n    ]\n}\n' >"$cases_dir/checks/workspace.blood"
printf 'namespace game\npub const V: i64 = 1\n' >"$cases_dir/checks/game/main.blood"

blood_hash() {
  "$ROOT/gdblood" library hash "$1" | tr -d '\r\n'
}

h_examples="$(blood_hash "$ROOT/examples")"
h_slash="$(blood_hash "$cases_dir/slash")"
h_lf="$(blood_hash "$cases_dir/lf")"
h_crlf="$(blood_hash "$cases_dir/crlf")"
h_edge="$(blood_hash "$cases_dir/edge")"
h_checks="$(blood_hash "$cases_dir/checks")"

[[ "$h_lf" == "$h_crlf" ]] || fail "Blood hash differed between LF and CRLF"
wanted_blood="$(sed -n 's/^pub const WANTED_BLOOD: str = "\(.*\)"$/\1/p' "$ROOT/pkg/gdblood_cli/library_source.blood")"

# Create fixture libraries + `.made-from` notes for every check_library status code.
make_lib() {
  local path="$1" content="$2"
  printf '%s' "$content" >"$path"
  sha256sum "$path" | cut -d ' ' -f 1
}

lib_fresh="$cases_dir/checks/godot/bin/libfresh.so"
sha_fresh="$(make_lib "$lib_fresh" "FRESH_LIB")"
printf 'Written by gdblood.\nlibrary %s\nsource %s\nkind debug\nblood blood %s (#test)\ncompiler \n' \
  "$sha_fresh" "$h_checks" "$wanted_blood" >"$lib_fresh.made-from"

lib_outdated="$cases_dir/checks/godot/bin/liboutdated.so"
sha_outdated="$(make_lib "$lib_outdated" "OLD_LIB")"
printf 'Written by gdblood.\nlibrary %s\nsource 0000000000000000000000000000000000000000000000000000000000000000\nkind debug\nblood blood %s (#test)\ncompiler \n' \
  "$sha_outdated" "$wanted_blood" >"$lib_outdated.made-from"

lib_wrong_blood="$cases_dir/checks/godot/bin/libwrongblood.so"
sha_wrong_blood="$(make_lib "$lib_wrong_blood" "WRONG_BLOOD_LIB")"
printf 'Written by gdblood.\nlibrary %s\nsource %s\nkind debug\nblood blood 0.0.1 (#old)\ncompiler \n' \
  "$sha_wrong_blood" "$h_checks" >"$lib_wrong_blood.made-from"

lib_no_notes="$cases_dir/checks/godot/bin/libnonotes.so"
make_lib "$lib_no_notes" "NO_NOTES_LIB" >/dev/null

lib_tampered="$cases_dir/checks/godot/bin/libtampered.so"
make_lib "$lib_tampered" "TAMPERED_LIB" >/dev/null
printf 'Written by gdblood.\nlibrary 0000000000000000000000000000000000000000000000000000000000000000\nsource %s\nkind debug\nblood blood %s (#test)\ncompiler \n' \
  "$h_checks" "$wanted_blood" >"$lib_tampered.made-from"

lib_other_cc="$cases_dir/checks/godot/bin/libothercc.so"
sha_other_cc="$(make_lib "$lib_other_cc" "CUSTOM_CC_LIB")"
printf 'Written by gdblood.\nlibrary %s\nsource 0000000000000000000000000000000000000000000000000000000000000000\nkind release\nblood blood %s (#test)\ncompiler steam_linux_clang.sh\n' \
  "$sha_other_cc" "$wanted_blood" >"$lib_other_cc.made-from"

python3 - "$cases_dir/cases.json" "$ROOT" "$cases_dir" "$wanted_blood" \
  "$h_examples" "$h_slash" "$h_lf" "$h_crlf" "$h_edge" "$h_checks" \
  "$lib_fresh" "$lib_outdated" "$lib_wrong_blood" "$lib_no_notes" "$lib_tampered" "$lib_other_cc" <<'PY'
import json, sys
out, root, cdir, wanted = sys.argv[1:5]
h_examples, h_slash, h_lf, h_crlf, h_edge, h_checks = sys.argv[5:11]
lib_fresh, lib_outdated, lib_wrong_blood, lib_no_notes, lib_tampered, lib_other_cc = sys.argv[11:17]
data = {
    "wanted_blood": wanted,
    "hashes": [
        {"name": "examples (real repo)", "workspace": f"{root}/examples", "gdblood": root, "expected": h_examples},
        {"name": "trailing slash member", "workspace": f"{cdir}/slash", "gdblood": root, "expected": h_slash},
        {"name": "LF workspace", "workspace": f"{cdir}/lf", "gdblood": root, "expected": h_lf},
        {"name": "CRLF workspace", "workspace": f"{cdir}/crlf", "gdblood": root, "expected": h_crlf},
        {"name": "CR/binary/empty/prune", "workspace": f"{cdir}/edge", "gdblood": root, "expected": h_edge},
    ],
    "checks": [
        {"name": "fresh library", "workspace": f"{cdir}/checks", "gdblood": root, "library": lib_fresh, "kind": "any", "expected_code": 0},
        {"name": "outdated source", "workspace": f"{cdir}/checks", "gdblood": root, "library": lib_outdated, "kind": "any", "expected_code": 3},
        {"name": "wrong Blood version", "workspace": f"{cdir}/checks", "gdblood": root, "library": lib_wrong_blood, "kind": "any", "expected_code": 3},
        {"name": "missing .made-from", "workspace": f"{cdir}/checks", "gdblood": root, "library": lib_no_notes, "kind": "any", "expected_code": 4},
        {"name": "tampered library hash", "workspace": f"{cdir}/checks", "gdblood": root, "library": lib_tampered, "kind": "any", "expected_code": 4},
        {"name": "missing library", "workspace": f"{cdir}/checks", "gdblood": root, "library": f"{cdir}/checks/godot/bin/missing.so", "kind": "any", "expected_code": 3},
        {"name": "other BLOOD_CC", "workspace": f"{cdir}/checks", "gdblood": root, "library": lib_other_cc, "kind": "release", "expected_code": 5},
        {"name": "unverifiable workspace", "workspace": f"{cdir}/nonexistent", "gdblood": root, "library": lib_fresh, "kind": "any", "expected_code": -1},
    ],
}
with open(out, "w") as f:
    json.dump(data, f)
PY

"$godot" --headless --script "$ROOT/scripts/source_hash_parity_test.gd" -- "$ROOT" "$cases_dir/cases.json" >"$work/log" 2>&1 || fail "source_hash_parity_test.gd failed"
cat "$work/log"
grep -q "^SOURCE_HASH_PARITY_PASS:" "$work/log" || fail "missing SOURCE_HASH_PARITY_PASS"

echo "=== Part 2: Godot Editor Playtester & Missing-Blood Onboarding Flows ==="
game="$work/playtester-game"
rm -rf "$game"
"$ROOT/gdblood" new "$game" >/dev/null
cd "$game"
mkdir -p godot/addons/play_test
cp "$ROOT/scripts/play_test_plugin.gd" godot/addons/play_test/plugin.gd
printf '[plugin]\nname="play_test"\ndescription=""\nauthor=""\nversion="1"\nscript="plugin.gd"\n' >godot/addons/play_test/plugin.cfg
sed -i 's|^enabled=.*|enabled=PackedStringArray("res://addons/gdblood/plugin.cfg", "res://addons/play_test/plugin.cfg")|' godot/project.godot
printf '\n[editor]\n\nrun/main_run_args="--headless --quit-after 5"\n' >>godot/project.godot
sed -i 's/^    me.button().on_pressed(.*$/&\n    gdblood.print([.String("prebuilt-ok")])/' playtester_game/main.blood

# Build once with Blood installed to create an authentic prebuilt library + `.made-from`, then simulate a machine WITHOUT Blood!
gdblood/gdblood build >/dev/null

# Helper: run the Godot editor with NO Blood on PATH (`BLOOD=/nonexistent` -> `gdblood/gdblood` exits 127 NO_BLOOD).
edit_no_blood() {
  BLOOD=/nonexistent PLAY_TEST="$1" "$godot" --headless --path godot --editor >"$work/log" 2>&1 || fail "editor failed"
}
expect_count() {
  local got
  got="$(grep -cE "$1" "$work/log" || true)"
  [[ "$got" == "$2" ]] || fail "expected $2 matches for /$1/, got $got"
}

echo "--- Case A: Fresh prebuilt library + .made-from, NO Blood (immediate Play, zero red error, no reopen banner) ---"
rm -rf godot/.godot
edit_no_blood "play
choose gdblood:noop"
expect_count "^PLAY_TEST plays: true$" 1
expect_count "^prebuilt-ok$" 1
expect_count "Your code has changed" 0
expect_count "Open the project again" 0
grep -q "PLAY_TEST panel: Using prebuilt library" "$work/log" || fail "Blood panel missing quiet prebuilt info line"
grep -q "https://github.com/mrkordell/gdblood/releases/latest" "$work/log" || fail "Blood panel missing releases URL in prebuilt info"

echo "--- Case B: Edited .blood source + prebuilt library + .made-from, NO Blood (honest banner + Playtester button) ---"
cp playtester_game/main.blood "$work/orig_main.blood"
printf '\n// edited without Blood installed\n' >>playtester_game/main.blood
edit_no_blood "play
choose gdblood:old-build
play"
expect_count "^PLAY_TEST plays: false$" 1
expect_count "^PLAY_TEST plays: true$" 1
expect_count "^prebuilt-ok$" 1
expect_count "Open the project again" 0
grep -q "Your Blood code has changed, and GDBlood / Blood is not installed on this machine" "$work/log" || fail "missing honest outdated headline"
grep -q "Play with prebuilt library" "$work/log" || fail "missing Playtester button"
grep -q "https://github.com/mrkordell/gdblood/releases/latest" "$work/log" || fail "missing GitHub Releases URL"
cp "$work/orig_main.blood" playtester_game/main.blood

echo "--- Case C: Prebuilt library WITHOUT .made-from, NO Blood (NEVER lies about 'code changed') ---"
mv godot/bin/libplaytester_game.debug.so.made-from "$work/saved.made-from"
edit_no_blood "play
choose gdblood:old-build
play"
expect_count "^PLAY_TEST plays: false$" 1
expect_count "^PLAY_TEST plays: true$" 1
expect_count "^prebuilt-ok$" 1
expect_count "Your code has changed" 0
expect_count "Your Blood code has changed" 0
expect_count "Open the project again" 0
grep -q "GDBlood / Blood is not installed on this machine" "$work/log" || fail "missing honest unverified headline"
grep -q "Play with prebuilt library" "$work/log" || fail "missing Playtester button in unverified state"
grep -q "https://github.com/mrkordell/gdblood/releases/latest" "$work/log" || fail "missing GitHub Releases URL in unverified state"
mv "$work/saved.made-from" godot/bin/libplaytester_game.debug.so.made-from

echo "--- Case D: NO prebuilt library, NO Blood (honest missing-library onboarding, no Playtester button) ---"
cp -r godot/bin "$work/saved_bin"
rm -rf godot/bin godot/.godot
edit_no_blood "play
choose gdblood:noop"
expect_count "^PLAY_TEST plays: false$" 1
expect_count "Your code has changed" 0
expect_count "Play with prebuilt library" 0
grep -q "GDBlood / Blood is not installed on this machine" "$work/log" || fail "missing headline when no library exists"
grep -q "No prebuilt library was found" "$work/log" || fail "missing no-prebuilt explanation"
grep -q "https://github.com/mrkordell/gdblood/releases/latest" "$work/log" || fail "missing GitHub Releases URL when no library exists"

echo "--- Case E: Zero bash scripts + zero gdblood binary (simulating Windows/macOS machine without gdblood installed) ---"
mv "$work/saved_bin" godot/bin
rm -f gdblood/gdblood gdblood/scripts/library_source.sh
rm -rf godot/.godot
GDBLOOD_TOOLS="$work/no-tools" BLOOD=/nonexistent PLAY_TEST="play
choose gdblood:noop" "$godot" --headless --path godot --editor >"$work/log" 2>&1 || fail "editor failed in Case E"
expect_count "^PLAY_TEST plays: true$" 1
expect_count "^prebuilt-ok$" 1
expect_count "Your code has changed" 0
expect_count "Open the project again" 0
grep -q "PLAY_TEST panel: Using prebuilt library" "$work/log" || fail "Case E missing quiet prebuilt info line"

echo "--- Case F: Zero bash scripts + zero gdblood binary + edited .blood source (honest outdated banner + Playtester button) ---"
printf '\n// edited without gdblood or bash\n' >>playtester_game/main.blood
GDBLOOD_TOOLS="$work/no-tools" BLOOD=/nonexistent PLAY_TEST="play
choose gdblood:old-build
play" "$godot" --headless --path godot --editor >"$work/log" 2>&1 || fail "editor failed in Case F"
expect_count "^PLAY_TEST plays: false$" 1
expect_count "^PLAY_TEST plays: true$" 1
expect_count "^prebuilt-ok$" 1
expect_count "Open the project again" 0
grep -q "Your Blood code has changed, and GDBlood / Blood is not installed on this machine" "$work/log" || fail "Case F missing honest outdated headline"
grep -q "Play with prebuilt library" "$work/log" || fail "Case F missing Playtester button"

echo "ok: Playtester & missing-Blood DevX verified"
