# shellcheck shell=bash
# For play_on_mac.sh and play.sh: a game and an editor that presses Play in it. After steps.sh. `home` is the folder for both.

# Where the plugin looks if nobody names another folder.
own_tools="$HOME/Library/Caches/gdblood/tools"
godot="$home/Godot.app/Contents/MacOS/Godot"
game="" source="" library=""

# The program `gdblood`, Blood and Godot, from the folder with the downloads.
install_all() {
  mkdir -p "$own_tools" "$home"
  cp "$in/tools/gdblood" "$own_tools/"
  install_blood "$1" "$own_tools/blood"
  step "unpack Godot" ditto -xk "$1/$godot_zip" "$home"
}

# A fresh clone, in a folder with a space in its name.
new_clone() {
  game="$home/$1"
  source="$game/space_race/main.blood" library="$game/godot/bin/libspace_race.debug.dylib"
  cp -R "$in/play/space-race" "$game"
  # Before the first scene that says what it is, a game goes on until somebody ends it.
  printf '[gd_scene format=3]\n\n[node name="Idle" type="Node"]\n' >"$game/godot/idle.tscn"
  export BLOOD_CACHE_DIR="$home/cache $1"
}
change() {
  grep -qF -- "$1" "$source" || failed "the code has $1"
  OLD="$1" NEW="$2" perl -pi -e 's/\Q$ENV{OLD}\E/$ENV{NEW}/' "$source"
}

# Opens the editor, which does these steps and ends. play_test_plugin.gd says what they can be.
edit() {
  printf '%s\n' "$1" >"$home/play_test_steps"
  PLAY_TEST_FILE="$home/play_test_steps" "$godot" --headless --path "$game/godot" --editor
}

# The file $said has these patterns so often: expect NAME PATTERN COUNT [PATTERN COUNT]..
expect() {
  local name="$1" wrong="" count
  shift
  while (($#)); do
    count="$(grep -cE -- "$1" "$said")"
    if [[ "$count" != "$2" ]]; then wrong="$wrong; $count times instead of $2: $1"; fi
    shift 2
  done
  if [[ -n "$wrong" ]]; then
    echo "::group::full output of $name"
    cat "$said"
    echo "::endgroup::"
    failed "$name$wrong"
  fi
  # What the builds said about their time.
  grep -E '^gdblood: (built|up to date)' "$said" | sed 's/^gdblood: //' | while read -r line; do printf '  %-52s %s\n' "  $name" "$line"; done | tee -a "$table"
}
keeps_scene() { if ! cmp -s "$in/play/heroes.tscn" "$game/godot/heroes.tscn"; then failed "$1"; fi; }

# What belongs to a build. Nobody else builds on this Mac.
builders() { ps -axo pid=,ppid=,command= | grep -E "$own_tools/|/usr/bin/clang|clang -cc1|/usr/bin/ld |dsymutil" | grep -vE 'grep|--editor'; }
wait_for_build() {
  local i
  for i in $(seq 1200); do
    if builders | grep -qE '/blood($| )|clang'; then return 0; fi
    sleep 0.1
  done
  failed "$1: a build began"
  return 1
}
wait_for_clang() {
  local i
  for i in $(seq 1200); do
    if builders | grep -q clang; then return 0; fi
    sleep 0.1
  done
  failed "$1: a build began"
  return 1
}
# Says how long the build of a clone goes on after somebody has ended it.
wait_for_end() {
  local begin
  begin="$(now)"
  while builders >/dev/null && (($(date +%s) < ${begin%.*} + 20)); do sleep 0.1; done
  if builders >/dev/null; then failed "$1: the build ends" && builders | cut -c 1-200 && return 1; fi
  note "$1: the build ended after" "$(echo "$(now) $begin" | awk '{ printf "%.1f s", $1 - $2 }')"
}
