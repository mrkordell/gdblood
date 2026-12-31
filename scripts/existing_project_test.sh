#!/usr/bin/env bash
# Gives Blood to a Godot project that is there already, with folders, scripts and plugins of its own, as `gdblood add` does.
# Then the same from a fresh clone and in a second worktree.
#
#   scripts/existing_project_test.sh FOLDER [GODOT]    without GODOT only what needs none
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
folder="$(cd "$1" && pwd)"
if [[ -n "${2:-}" ]]; then
  GODOT="$(realpath "$(command -v "$2")")"
else
  GODOT=/nowhere
fi
export GODOT
repo="$folder/farm"
fail() {
  echo "scripts/existing_project_test.sh:${BASH_LINENO[0]}: $1" >&2
  [[ ! -f "$folder/log" ]] || cat "$folder/log" >&2
  exit 1
}
commit() { git add . && git -c user.name=test -c user.email=test@example.com commit -qm "$1"; }

echo "A command writes to the folder it was started in or given, and to no project around that"
around="$folder/around"
mkdir -p "$around/game" "$around/copies/farm/client" "$folder/library"
printf 'config_version=5\n' | tee "$around/game/project.godot" >"$around/copies/farm/client/project.godot"
cp "$around/game/project.godot" "$folder/library"
(cd "$folder/library" && git init -q && commit "A library")
cd "$around"
git init -q
echo "copies/" >.gitignore
commit "A game"
git worktree add -q copies/tree
git -c protocol.file.allow=always submodule add -q "$folder/library" library
commit "A submodule"
echo "not committed" >game/note.txt
state() { git -C "$around" status --porcelain --ignored --untracked-files=all; }
# All that `stops WORDS.. -- COMMAND..` runs has to fail, say every one of WORDS, and leave everything as it was.
stops() {
  local words=() word before
  while [[ "$1" != -- ]]; do words+=("$1") && shift; done
  shift
  before="$(state)"
  if "$ROOT/gdblood" "$@" >"$folder/log" 2>&1; then fail "\`$*\` did not stop"; fi
  for word in "${words[@]}"; do grep -qF -- "$word" "$folder/log" || fail "\`$*\` does not say: $word"; done
  [[ "$(state)" == "$before" ]] || fail "\`$*\` stopped, and wrote: $(state)"
}
into() { grep -qxF "gdblood: writing into $1" <(head -n 1 "$folder/log") || fail "did not say first that it writes into $1"; }
# What is not committed counts where it writes.
stops "commit what is in $around first" "game/note.txt" -- add game
rm game/note.txt
stops "$around/game" "--root $around" -- add . --in game
stops "$folder" "--root $around" -- add around/game --in "$folder"
stops "is not in $around/copies" -- add game --root copies
stops "git ignores $around/copies/farm/client" -- add copies/farm/client --root .
stops "$around/copies/tree is a git repository or worktree of its own" -- add copies/tree/game --root .
stops "$around/library is a git repository or worktree of its own" -- add library --root .
echo "not committed" >copies/tree/note.txt
stops "commit what is in $around/copies/tree first" "note.txt" -- add game --in copies/tree
rm copies/tree/note.txt
echo "not committed" >library/note.txt
stops "commit what is in $around/library first" -- add library
rm library/note.txt
# And then the same projects do get Blood, while the one around them is in the middle of something.
echo "not committed" >game/note.txt
before="$(git status --porcelain)"
(cd copies/farm && "$ROOT/gdblood" add client farm) 2>"$folder/log" || fail "no Blood for a copy that git ignores"
into "$around/copies/farm/client"
grep -q "No git repository keeps this folder" "$folder/log" || fail "did not say that there is no way back"
"$ROOT/gdblood" add copies/tree/game tree --root copies/tree 2>"$folder/log" || fail "no Blood for a worktree"
into "$around/copies/tree"
[[ "$(git status --porcelain)" == "$before" ]] || fail "\`add\` wrote into the project around a copy or a worktree: $(git status --porcelain)"
"$ROOT/gdblood" add library 2>"$folder/log" || fail "no Blood for a submodule"
into "$around/library"
[[ "$(git status --porcelain --ignore-submodules=all)" == "$before" ]] || fail "\`add\` wrote into the project around a submodule: $(git status --porcelain)"
rm game/note.txt
(cd library && commit "Blood")
commit "Blood in the submodule"
# Now with Blood in the project around them.
"$ROOT/gdblood" add game 2>"$folder/log" || fail "no Blood for the game around them"
into "$around"
rm -rf copies/farm/client library
mkdir -p copies/farm/client
cp game/project.godot copies/farm/client
for command in setup upgrade generate "rename Hello Bye" build "check --quick" "play start" "docs Button" test; do
  # shellcheck disable=SC2086
  stops "$around/copies/farm" "Git ignores" "--root $around" -- $command --in copies/farm
done
for command in setup upgrade generate "rename Hello Bye"; do
  # shellcheck disable=SC2086
  stops "$around/game" "--root $around" -- $command --in game
done
stops "no workspace.blood in $around/game" -- generate --root game
"$ROOT/gdblood" generate --root . --in game >"$folder/log" 2>&1 || fail "\`generate\` refused the folder that --root names"
grep -qF "\`generate\` writes into $around:" <(head -n 1 "$folder/log") || fail "\`generate\` did not say first where it writes"
"$ROOT/gdblood" docs Button.pressed --in game >"$folder/log" 2>&1 || fail "\`docs\` does not work in a folder of the game"
grep -qF "works in $around" "$folder/log" || fail "\`docs\` did not say where it works"
# `play` needs no Blood, and plays a project of its own there. This Godot does not start, which comes after the folder.
for words in "--in copies/farm/client" "--root copies/farm/client"; do
  # shellcheck disable=SC2086
  if GODOT=/nowhere "$ROOT/gdblood" play start --headless $words >"$folder/log" 2>&1; then fail "played without a Godot"; fi
  if grep -q "Git ignores" "$folder/log"; then fail "\`play\` refused a project without Blood in an ignored folder"; fi
  [[ -d copies/farm/client/.gdblood/play && ! -e .gdblood/play ]] || fail "\`play\` works in another folder than the project's"
  rm -r copies/farm/client/.gdblood
done
"$ROOT/gdblood" add copies/farm/client 2>"$folder/log" || fail "took the Blood of the project around it for the copy's own"
into "$around/copies/farm/client"
(cd "$folder" && "$ROOT/gdblood" new fresh --in around/copies) 2>"$folder/log" || fail "\`new\` failed"
grep -qF "writing into $around/copies/fresh:" <(head -n 1 "$folder/log") || fail "\`new\` did not say first where it writes"
[[ -f copies/fresh/workspace.blood && ! -e "$folder/fresh" ]] || fail "\`new\` did not write where it said"

mkdir -p "$repo/client/fields" "$repo/client/addons/other" "$repo/tests" "$repo/old/client"
cd "$repo"
git init -q
printf 'config_version=5\n\n[application]\n\nconfig/name="Farm"\nrun/main_scene="res://title.tscn"\nconfig/features=PackedStringArray("4.7")\n\n[editor_plugins]\n\nenabled=PackedStringArray("res://addons/other/plugin.cfg")\n' >client/project.godot
printf '[plugin]\nname="other"\ndescription=""\nauthor=""\nversion="1"\nscript="plugin.gd"\n' >client/addons/other/plugin.cfg
printf '@tool\nextends EditorPlugin\n' >client/addons/other/plugin.gd
printf '[gd_scene format=3]\n\n[node name="Title" type="Node"]\n' >client/title.tscn
printf 'class_name Crop\nextends RefCounted\n\nvar seeds := 3\n' >client/fields/crop.gd
printf 'extends Node\n\nfunc _ready() -> void:\n\tprint("FIELD ", FarmHello.greet("Ann"), " ", Crop.new().seeds)\n' >client/fields/field.gd
printf '[gd_scene load_steps=2 format=3]\n\n[ext_resource type="Script" path="res://fields/field.gd" id="1"]\n\n[node name="Field" type="Node"]\nscript = ExtResource("1")\n' >client/fields/field.tscn
printf '<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><rect width="8" height="8"/></svg>\n' >client/fields/corn.svg
# As a script of an existing game tests it, outside the project.
printf 'extends SceneTree\n\nfunc _init() -> void:\n\tassert(load("res://fields/corn.svg") != null)\n\tprint("TEST ", FarmHello.greet(""), " ", Crop.new().seeds)\n\tquit()\n' >tests/crop_test.gd
printf 'old/\n*.tmp' >.gitignore
printf 'Our own rules.\n' >AGENTS.md
commit "A game without Blood"

if "$ROOT/gdblood" add tests >"$folder/log" 2>&1; then fail "added Blood to a folder without project.godot"; fi
# `add` looks at everything first, and changes nothing if it cannot do it all.
refuses() {
  if "$ROOT/gdblood" add client >"$folder/log" 2>&1; then fail "\`add\` wrote over $1"; fi
  grep -qF "$1" "$folder/log" || fail "\`add\` did not name $1"
}
mkdir -p client/addons/gdblood
echo "mine" >client/addons/gdblood/plugin.cfg
refuses client/addons/gdblood
[[ "$(cat client/addons/gdblood/plugin.cfg)" == mine && ! -e gdblood && ! -e blood ]] || fail "a refused \`add\` changed something"
rm -r client/addons/gdblood
ln -s "$folder/elsewhere" client/addons/gdblood
refuses client/addons/gdblood
rm client/addons/gdblood
mv .gitignore "$folder/ignored" && ln -s "$folder/ignored" .gitignore
refuses .gitignore
rm .gitignore && mv "$folder/ignored" .gitignore
if ((EUID != 0)); then
  chmod a-w client/addons
  if "$ROOT/gdblood" add client >"$folder/log" 2>&1; then fail "wrote in a folder that is read-only"; fi
  chmod u+w client/addons
fi
[[ -z "$(git status --porcelain)" ]] || fail "an \`add\` that failed left something: $(git status --porcelain)"
"$ROOT/gdblood" add client
[[ ! -e gdblood/pkg/gdblood_cli/.gdblood ]] || fail "the copy has what was built on this computer"
[[ "$(git status --porcelain | grep -v '^??')" == " M .gitignore"$'\n'" M client/project.godot" ]] || fail "changed other files of the author's: $(git status --porcelain)"
grep -qxF 'enabled=PackedStringArray("res://addons/gdblood/plugin.cfg", "res://addons/other/plugin.cfg")' client/project.godot || fail "did not turn the plugin on"
if "$ROOT/gdblood" add client >"$folder/log" 2>&1; then fail "added Blood twice"; fi
grep -q "has Blood already" "$folder/log" || fail "did not say that there is Blood already"
# A second package of rules needs a line in one file.
mkdir blood/farm_prices
printf 'Package { name: "farm_prices" }\n' >blood/farm_prices/package.blood
printf 'namespace farm_prices\n\npub fn price(crates: i64) -> i64 { crates * 3 }\n\ntest "two crates" { assert price(2) == 6 }\n' >blood/farm_prices/prices.blood
sed -i 's/^        Dep { name: "farm_rules" }/&\n        Dep { name: "farm_prices" }/' blood/farm/package.blood
printf '\n/// @static\npub fn FarmHello.price(crates: i64) -> i64 { farm_prices.price(crates) }\n' >>blood/farm/first_class.blood
# A clone of the same game that somebody keeps in it is no second game.
git clone -q . old/clone
mkdir -p old/clone/client && cp -r client/farm.gdextension old/clone/client/ && cp workspace.blood old/clone/
gdblood/gdblood check --quick | tee "$folder/log"
grep -q "2 tests" "$folder/log" || fail "did not run the tests of both packages"
gdblood/gdblood build
[[ -f client/bin/libfarm.debug.so ]] || fail "the library is not in the project"
commit "Blood"
[[ -z "$(git status --porcelain)" ]] || fail "a build leaves files that git sees: $(git status --porcelain)"

echo "A project that is the whole repository"
mkdir "$folder/whole"
cp -r client/. "$folder/whole"
rm -rf "$folder"/whole/{farm.gdextension,bin,.godot,addons/gdblood}
sed -i 's|"res://addons/gdblood/plugin.cfg", ||' "$folder/whole/project.godot"
(cd "$folder/whole" && git init -q && commit "A project" && "$ROOT/gdblood" add . farm --command ./gd && gdblood/gdblood check --quick)
if grep -q "gdblood/gdblood" "$folder/whole/BLOOD.md" || ! grep -qF '`./gd check --quick`' "$folder/whole/BLOOD.md"; then fail "BLOOD.md does not name the project's own command"; fi
[[ "$(head -n 1 "$folder/whole/workspace.blood")" == "// @command ./gd" ]] || fail "workspace.blood does not name the project's own command"
# No pipe into `grep -q`: it leaves at the first hit, and a command that still writes then fails.
(cd "$folder/whole" && gdblood/gdblood docs zzqq || true) >"$folder/log"
grep -qF '`./gd docs --find' "$folder/log" || fail "messages do not name the project's own command"
sed -i 1d "$folder/whole/workspace.blood"
printf '#!/bin/sh\nexec gdblood/gdblood "$@"\n' >"$folder/whole/gd"
(cd "$folder/whole" && gdblood/gdblood upgrade --dry-run) >"$folder/log"
grep -qF '+ // @command ./gd' "$folder/log" || fail "\`upgrade\` does not find the project's own command"
(cd "$folder/whole" && git add -A && git diff --cached --check) || fail "git finds fault with what \`add\` writes"
[[ -f "$folder/whole/blood/.gdignore" && -f "$folder/whole/gdblood/.gdignore" ]] || fail "Godot looks for assets in Blood's folders"

echo "A project without git, in a folder with a space"
mkdir -p "$folder/my games/shop client" "$folder/my games/.git" # An empty one is no repository.
printf 'config_version=5\n' >"$folder/my games/shop client/project.godot"
"$ROOT/gdblood" add "shop client" shop --in "$folder/my games"
[[ ! -e "$folder/my games/gdblood" ]] || fail "\`add\` wrote above the project"
(cd "$folder/my games/shop client" && gdblood/gdblood check --quick && gdblood/gdblood build && [[ -f bin/libshop.debug.so ]]) || fail "no library in a folder with a space"

echo "An import that did not help is tried again when the file has changed, and forgotten once it did"
cat >"$folder/godot" <<'END'
#!/usr/bin/env bash
case " $* " in
  *" --version "*) echo "4.7.2.stable" ;;
  *" --import "*) echo import >>"$IMPORTS" ;;
esac
END
chmod +x "$folder/godot"
export IMPORTS="$folder/imports"
imports() {
  GODOT="$folder/godot" gdblood/gdblood setup >"$folder/log" 2>&1 || fail "\`setup\` failed"
  [[ "$(wc -l <"$IMPORTS")" == "$1" ]] || fail "$(wc -l <"$IMPORTS") imports instead of $1"
}
touch "$IMPORTS"
imports 1
imports 1
echo "# A cure" >>client/fields/crop.gd
imports 2
mkdir -p client/.godot
echo '&"Crop"' >client/.godot/global_script_class_cache.cfg
: >client/.godot/uid_cache.bin
printf '[remap]\nimporter="keep"\n' >client/fields/corn.svg.import
imports 2
rm -r client/.godot client/fields/corn.svg.import
imports 3
git checkout -q client
rm .gdblood/left-by-import-client

echo "A Godot that crashes or fails during import stops setup without saying ready"
cat >"$folder/godot_crash" <<'END'
#!/usr/bin/env bash
case " $* " in
  *" --version "*) echo "4.7.2.stable" ;;
  *" --import "*) echo "importing font" >&2; kill -11 $$ ;;
esac
END
chmod +x "$folder/godot_crash"
if GODOT="$folder/godot_crash" gdblood/gdblood setup >"$folder/log" 2>&1; then
  fail "\`setup\` succeeded after Godot crashed during import"
fi
if grep -q "ready\." "$folder/log"; then
  fail "\`setup\` said ready after Godot crashed during import: $(cat "$folder/log")"
fi
grep -q "signal 11" "$folder/log" || fail "\`setup\` did not report signal 11: $(cat "$folder/log")"
[[ ! -e .gdblood/left-by-import-client ]] || fail "crashed import wrote left-by-import"
cat >"$folder/godot_fail" <<'END'
#!/usr/bin/env bash
case " $* " in
  *" --version "*) echo "4.7.2.stable" ;;
  *" --import "*) echo "import failed" >&2; exit 2 ;;
esac
END
chmod +x "$folder/godot_fail"
if GODOT="$folder/godot_fail" gdblood/gdblood setup >"$folder/log" 2>&1; then
  fail "\`setup\` succeeded after Godot exited non-zero during import"
fi
if grep -q "ready\." "$folder/log"; then
  fail "\`setup\` said ready after Godot exited non-zero: $(cat "$folder/log")"
fi
[[ ! -e .gdblood/left-by-import-client ]] || fail "failed import wrote left-by-import"
# Even if Godot wrote every expected import file before crashing on shutdown, setup must fail honestly.
cat >"$folder/godot_crash_after_write" <<'END'
#!/usr/bin/env bash
case " $* " in
  *" --version "*) echo "4.7.2.stable" ;;
  *" --import "*)
    proj=""
    while (($# > 0)); do
      if [[ "$1" == "--path" ]]; then proj="$2"; shift 2; else shift; fi
    done
    mkdir -p "$proj/.godot"
    echo '&"Crop"' >"$proj/.godot/global_script_class_cache.cfg"
    : >"$proj/.godot/uid_cache.bin"
    printf '[remap]\nimporter="keep"\n' >"$proj/fields/corn.svg.import"
    echo "segfault during import shutdown" >&2
    kill -11 $$
    ;;
esac
END
chmod +x "$folder/godot_crash_after_write"
if GODOT="$folder/godot_crash_after_write" gdblood/gdblood setup >"$folder/log" 2>&1; then
  fail "\`setup\` succeeded after Godot crashed post-write during import"
fi
if grep -q "ready\." "$folder/log"; then
  fail "\`setup\` said ready after Godot crashed post-write during import: $(cat "$folder/log")"
fi
grep -q "signal 11" "$folder/log" || fail "\`setup\` did not report signal 11 after post-write crash: $(cat "$folder/log")"
[[ ! -e .gdblood/left-by-import-client ]] || fail "post-write crashed import wrote left-by-import"
rm -rf client/.godot client/fields/corn.svg.import

echo "Rules without a game, and later in one"
"$ROOT/gdblood" new --rules "$folder/yields"
(
  cd "$folder/yields"
  printf 'namespace yields\n\n@derive(std.Eq)\npub struct Crop { pub seeds: i64 = 3 }\n\npub fn grown(level: f64) -> f64 { gdblood_state.pow(level, 0.75) }\n\ntest "a crop grows" { assert grown(1.0) == 1.0 && gdblood_state.hash_of(7i64) != 0 }\n' >blood/yields/growth.blood
  "${BLOOD:-blood}" check
  "${BLOOD:-blood}" test | tee "$folder/log"
  git init -q && commit "Rules"
  [[ -z "$(git status --porcelain --ignored | grep -v '\.blood/$')" ]] || fail "a test leaves files: $(git status --porcelain --ignored)"
  grep -q "picked=2 " "$folder/log" || fail "tests that are not the author's ran"
  "$ROOT/gdblood" --in . upgrade >"$folder/log"
  grep -q "nothing to upgrade" "$folder/log" || fail "a new project is not up to date"
  # What Blood leaves in a folder is no difference.
  mkdir gdblood_state/.blood
  "$ROOT/gdblood" --in . upgrade >"$folder/log"
  grep -q "nothing to upgrade" "$folder/log" || fail "took Blood's own folder for a change"
  rmdir gdblood_state/.blood
  echo "// older" >>gdblood_state/godot_hash.blood
  if "$ROOT/gdblood" --in . upgrade 2>/dev/null; then fail "threw away changes that are not in git"; fi
  # A test with functions of C needs a word in the manifest, which `upgrade` writes.
  printf '\npub fn wave(angle: f64) -> f64 needs { gdblood_state.Libm } { gdblood_state.Libm.sin(angle) }\n\ntest "a wave starts level" { provide { gdblood_state.Libm } { assert wave(0.0) == 0.0 } }\n' >>blood/yields/growth.blood
  sed -i 's/toolchain: ".*"/toolchain: "0.0.1"/' workspace.blood
  commit "Older"
  "$ROOT/gdblood" --in . upgrade --dry-run >"$folder/log"
  for changed in "gdblood_state/" "toolchain: \"0.0.1\"" "allow_ffi: true" "Nothing was written"; do grep -qF "$changed" "$folder/log" || fail "a dry run does not name $changed"; done
  [[ -z "$(git status --porcelain)" ]] || fail "a dry run changed something"
  "$ROOT/gdblood" --in . upgrade
  "${BLOOD:-blood}" test | tee "$folder/log"
  grep -q "picked=3 .*refused=0" "$folder/log" || fail "a test cannot provide functions of C"
  cmp gdblood_state/godot_hash.blood "$ROOT/pkg/gdblood_state/godot_hash.blood"
)
grep -q "failed=0" "$folder/log" || fail "the rules have no tests that pass"
cp -r "$folder/yields/blood/yields" blood/
sed -i 's/^        Dep { name: "farm_rules" }/&\n        Dep { name: "yields", allow_ffi: true }/' blood/farm/package.blood
gdblood/gdblood check --quick | tee "$folder/log"
grep -q "5 tests" "$folder/log" || fail "the rules do not run in the game"
"${BLOOD:-blood}" test yields
git checkout -q blood && rm -r blood/yields

echo "A newer gdblood takes the place of the copy"
echo "// older" >>gdblood/pkg/gdblood_state/package.blood
grep -qx "pkg/" gdblood/.ignore || fail "the copy of gdblood fills every listing"
echo "# my own" >gdblood/.ignore
sed -i 's/toolchain: ".*"/toolchain: "0.0.1"/' workspace.blood
if "$ROOT/gdblood" --in "$repo" upgrade >"$folder/log" 2>&1; then fail "threw away changes that are not in git"; fi
commit "An older gdblood"
# What stops it comes before the first change.
echo "pub fn (" >blood/farm/broken.blood
if "$ROOT/gdblood" --in "$repo" upgrade >"$folder/log" 2>&1; then fail "upgraded code that cannot be read"; fi
grep -q "nothing was changed" "$folder/log" || fail "did not say that nothing was changed"
rm blood/farm/broken.blood
[[ -z "$(git status --porcelain)" ]] || fail "an \`upgrade\` that failed changed something: $(git status --porcelain)"
"$ROOT/gdblood" --in "$repo" upgrade
[[ -z "$(git status --porcelain gdblood | grep -v '^ M gdblood/pkg/gdblood_state/package.blood$')" ]] || fail "the copy is not this gdblood: $(git status --porcelain)"
[[ "$(cat gdblood/.ignore)" == "# my own" ]] || fail "\`upgrade\` replaced the author's .ignore"
cmp gdblood/pkg/gdblood_state/package.blood "$ROOT/pkg/gdblood_state/package.blood"
grep -q "toolchain: \"$("${BLOOD:-blood}" --version | cut -d ' ' -f 2)\"" workspace.blood || fail "the workspace names an older Blood"
commit "Upgraded"

echo "A clone finds the right Blood where an older one is on the PATH"
git clone -q . "$folder/clone"
cd "$folder/clone"
right="$(realpath -s "$(command -v "${BLOOD:-blood}")")"
mkdir -p "$folder/path" "$folder/home" "$folder/caches/gdblood"
version="$("$right" --version | cut -d ' ' -f 2)"
printf '#!/bin/sh\necho "blood 0.0.9 (an old one)"\n[ "$1" = --version ] || exit 1\n' >"$folder/path/blood"
chmod +x "$folder/path/blood"
elsewhere() { env -u BLOOD PATH="$folder/path:/usr/bin:/bin" HOME="$folder/home" XDG_CACHE_HOME="$folder/caches" BLOOD_CACHE_DIR="${BLOOD_CACHE_DIR:-$HOME/.cache/blood}" "$@"; }
rm -f gdblood/pkg/gdblood_cli/.gdblood/blood_path
if BLOOD_TOOLCHAIN_AUTO=0 elsewhere gdblood/gdblood generate >"$folder/log" 2>&1; then fail "worked with an old Blood"; fi
grep -q "needs $version" "$folder/log" || fail "did not say which Blood it needs"
echo "$right" >"$folder/caches/gdblood/blood-$version"
elsewhere gdblood/gdblood build
# Without any on the PATH, as from a desktop icon, a newer one that this copy knows will do.
printf '#!/bin/sh\n[ "$1" != --version ] || { echo "blood 99.0.0"; exit; }\nexec "%s" "$@"\n' "$right" >"$folder/newer"
chmod +x "$folder/newer"
rm "$folder/path/blood" "$folder/caches/gdblood/blood-$version"
echo "$folder/newer" >gdblood/pkg/gdblood_cli/.gdblood/blood_path
elsewhere gdblood/gdblood build 2>&1 | tee "$folder/log"
grep -q "is Blood 99.0.0, and gdblood is made for $version" "$folder/log" || fail "did not use the newer Blood that it knows"
rm gdblood/pkg/gdblood_cli/.gdblood/blood_path

echo "What is built from committed source serves other folders too"
git -C "$repo" clone -q . "$folder/shared_1"
git -C "$repo" clone -q . "$folder/shared_2"
export XDG_CACHE_HOME="$folder/shared_caches"
export BLOOD_CACHE_DIR="${BLOOD_CACHE_DIR:-$HOME/.cache/blood}"
library=client/bin/libfarm.debug.so
build_in() { (cd "$folder/$1" && gdblood/gdblood build --debug) 2>&1 | tee "$folder/log"; }
is_shared() { grep -q "is built already" "$folder/log"; }
objects="$XDG_CACHE_HOME/gdblood/objects"
count_objects() { find "$objects" -name '*.o' -size +0 | wc -l; }
build_in shared_1
if is_shared; then fail "took a library from nowhere"; fi
objects_before="$(count_objects)"
((objects_before > 5)) || fail "kept only $objects_before objects"
truncate -s 600M "$objects/older.o" "$objects/old.o"
touch -d "3 days ago" "$objects/older.o"
touch -d "2 days ago" "$objects/old.o"
build_in shared_2
is_shared || fail "built the same source twice"
cmp "$folder/shared_1/$library" "$folder/shared_2/$library"
cmp "$folder/shared_1/gdblood/pkg/gdblood_cli/.gdblood/gdblood" "$folder/shared_2/gdblood/pkg/gdblood_cli/.gdblood/gdblood"
sed -i 's/crates \* 3/crates * 4/; s/== 6/== 8/' "$folder/shared_2/blood/farm_prices/prices.blood"
build_in shared_2
if is_shared; then fail "took a library of other source"; fi
if cmp -s "$folder/shared_1/$library" "$folder/shared_2/$library"; then fail "did not build the change"; fi
[[ "$(find "$XDG_CACHE_HOME/gdblood/libraries" -name '*.sha256' | wc -l)" == 1 ]] || fail "shared source that is in no commit"
[[ ! -e "$objects/older.o" && -e "$objects/old.o" ]] || fail "the oldest object did not go first, or more than that one"
rm "$objects/old.o"
compiled=$(($(count_objects) - objects_before))
((compiled >= 1 && compiled <= 3)) || fail "one line changed, and $compiled files were compiled"
if grep -qa "$folder/shared_" "$folder/shared_2/$library"; then fail "a library names the folder where its objects were made"; fi
if compgen -G "$objects/making.*"; then fail "left an unfinished object"; fi
# Neither a broken object nor a store that cannot be there stops a build, and a broken one is replaced.
for file in "$objects"/*.o; do echo "garbage" >"$file"; done
sed -i 's/crates \* 4/crates * 5/; s/== 8/== 10/' "$folder/shared_2/blood/farm_prices/prices.blood"
git -C "$repo" clone -q . "$folder/shared_3"
cp "$folder/shared_2/blood/farm_prices/prices.blood" "$folder/shared_3/blood/farm_prices/prices.blood"
build_in shared_3
cmp "$folder/shared_3/$library" <(cd "$folder/shared_2" && GDBLOOD_SHARED=0 gdblood/gdblood build --debug >&2 && cat "$library") || fail "an object of the store is another than one just made"
for file in $(find "$objects" -name '*.o' -newer "$folder/shared_3/blood/farm_prices/prices.blood"); do
  sha256sum <"$file" | cmp - "$file.sha256" || fail "a broken object stays broken"
done
# What a script makes of the code may depend on more than the store knows.
printf '#!/bin/sh\nexec clang "$@"\n' >"$folder/my-clang"
chmod +x "$folder/my-clang"
objects_before="$(count_objects)"
sed -i 's/crates \* 5/crates * 7/; s/== 10/== 14/' "$folder/shared_3/blood/farm_prices/prices.blood"
BLOOD_CC="$folder/my-clang" build_in shared_3
[[ "$(count_objects)" == "$objects_before" ]] || fail "kept what a script compiled"
rm -r "$objects" && touch "$objects"
sed -i 's/crates \* 5/crates * 6/; s/== 10/== 12/' "$folder/shared_2/blood/farm_prices/prices.blood"
build_in shared_2
rm "$objects"
# Not a whole one.
for file in "$XDG_CACHE_HOME"/gdblood/{libraries,commands}/*; do [[ "$file" == *.sha256 ]] || echo "x" >"$file"; done
git -C "$folder/shared_2" checkout -q .
build_in shared_2
if is_shared; then fail "took a broken library"; fi
# This one links nothing, but another linker may make a better library, so what is there does not count.
git -C "$repo" clone -q . "$folder/shared_4"
mkdir "$folder/linker"
printf '#!/bin/sh\necho "LLD 23.0.0 (compatible with GNU linkers)"\n[ "$1" = --version ]\n' >"$folder/linker/ld.lld-23"
chmod +x "$folder/linker/ld.lld-23"
PATH="$folder/linker:$PATH" build_in shared_4 || true
if is_shared; then fail "took a library that another linker made"; fi
# Where Blood found one that works, this has a library now.
rm -f "$folder/shared_4/$library"*
build_in shared_4
is_shared || fail "built the same source again with the same linker, or a broken library stays broken"
for file in "$XDG_CACHE_HOME"/gdblood/commands/*.sha256; do sha256sum <"${file%.sha256}" | cmp - "$file" || fail "a broken command stays broken"; done
# A release library without optimization at link time is slow for whoever takes it too. Without a linker that is so already.
# Blood also finds one that only has a version in its name, or that lies beside Clang.
find_linker() {
  local clang name
  clang="$(compgen -c clang- | grep -x 'clang-[0-9]*' | sort -V | tail -n 1)"
  for name in ld.lld-{23..16} "$("${clang:-clang}" -print-prog-name=ld.lld)"; do command -v "$name" && return; done
}
if linker="$(find_linker)"; then
  printf '#!/bin/sh\nif [ "$1" = --version ]; then echo "LLD 9.0.0 (compatible with GNU linkers)"; else exec "%s" "$@"; fi\n' "$linker" >"$folder/linker/ld.lld-23"
  export PATH="$folder/linker:$PATH"
fi
for name in shared_1 shared_4; do
  (cd "$folder/$name" && gdblood/gdblood build --release) 2>&1 | tee "$folder/log"
  grep -q "runs slower than it could" "$folder/log" || fail "did not say in $name that a release build is slow"
done
is_shared || fail "built the same release library twice"
PATH="${PATH#"$folder/linker:"}"
unset XDG_CACHE_HOME

if [[ "$GODOT" == /nowhere ]]; then
  echo "ok: a project that was there before, without Godot"
  exit
fi

echo "A clone is ready after one command, also when the first is \`run\`"
gdblood/gdblood run -- --headless --quit-after 5 res://fields/field.tscn 2>&1 | tee "$folder/log"
grep -q "Godot imports the project first" "$folder/log" || fail "did not import"
grep -q "FIELD Hello, Ann 3" "$folder/log" || fail "the scene did not run"
if grep -q ERROR "$folder/log"; then fail "there are errors"; fi
gdblood/gdblood run -- --headless --script ../tests/crop_test.gd 2>&1 | tee "$folder/log"
grep -q "TEST Hello from Blood 3" "$folder/log" || fail "a test in GDScript did not run"
if grep -q "imports the project" "$folder/log"; then fail "imported again"; fi
# A class that a script has now, as after a change of the branch.
printf 'class_name Barn\nextends RefCounted\n' >client/fields/barn.gd
sed -i 's/Crop.new().seeds)/Crop.new().seeds, Barn.new() != null)/' tests/crop_test.gd
gdblood/gdblood run -- --headless --script ../tests/crop_test.gd 2>&1 | tee "$folder/log"
grep -q "TEST Hello from Blood 3true" "$folder/log" || fail "a new class of a script is not known"
# A newly added asset without a `.import` file is imported even when `.godot/imported` already exists.
[[ -d client/.godot/imported ]] || fail "expected .godot/imported after first import"
printf '<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><circle cx="4" cy="4" r="3"/></svg>\n' >client/fields/wheat.svg
gdblood/gdblood check --scene res://fields/field.tscn --max-fps 60 2>&1 | tee "$folder/log"
grep -q "Godot imports the project first" "$folder/log" || fail "\`check\` did not import newly added svg"
[[ -f client/fields/wheat.svg.import ]] || fail "\`check\` did not create wheat.svg.import"
grep -q "client/fields/field.tscn ran" "$folder/log" || fail "\`check\` ran another scene"
sed -i 's/corn.svg") != null)/corn.svg") != null)\n\tassert(load("res:\/\/fields\/wheat.svg") != null)/' tests/crop_test.gd
gdblood/gdblood run -- --headless --script ../tests/crop_test.gd 2>&1 | tee "$folder/log"
grep -q "TEST Hello from Blood 3true" "$folder/log" || fail "newly imported wheat.svg did not load"
# A newly added asset with a failing Godot fails setup non-zero.
printf '<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><rect width="8" height="8"/></svg>\n' >client/fields/oat.svg
if GODOT="$folder/godot_fail" gdblood/gdblood setup >"$folder/log" 2>&1; then
  fail "\`setup\` succeeded when importing a newly added asset failed"
fi
rm client/fields/oat.svg
gdblood/gdblood play start --headless --max-fps 60 --scene res://fields/field.tscn "get Field" | tee "$folder/log"
gdblood/gdblood play stop

echo "A second worktree, and an export from it"
git worktree add -q "$folder/worktree"
cd "$folder/worktree"
gdblood/gdblood setup
printf '[preset.0]\nname="Linux"\nplatform="Linux"\nexport_filter="all_resources"\ninclude_filter=""\nexclude_filter=""\n[preset.0.options]\nbinary_format/architecture="%s"\ncustom_template/release="%s"\n' \
  "$(uname -m | sed s/aarch64/arm64/)" "$(realpath "$(type -P true)")" >client/export_presets.cfg
mkdir "$folder/exported"
"$GODOT" --headless --path client --export-release Linux "$folder/exported/farm" 2>&1 | tee "$folder/log"
[[ -f "$folder/exported/libfarm.so" ]] || fail "the exported game has no library"
if grep -q ERROR "$folder/log"; then fail "there are errors"; fi

echo "An export of a project that is the whole repository"
cd "$folder/whole"
gdblood/gdblood setup
cp "$folder/worktree/client/export_presets.cfg" .
mkdir "$folder/exported_whole"
"$GODOT" --headless --path . --export-release Linux "$folder/exported_whole/farm" 2>&1 | tee "$folder/log"
[[ -f "$folder/exported_whole/libfarm.so" ]] || fail "the exported game has no library"
echo "ok: a project that was there before"
