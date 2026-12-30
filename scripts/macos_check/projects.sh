# shellcheck shell=bash disable=SC2154
# What run.sh and downloaded.sh share: `root`, `libraries` and `work` are set by them. macOS has bash 3.2 and no `timeout`.

# Runs a command for so many seconds. One that has to be ended gives 142.
limit() { perl -e 'alarm shift; exec @ARGV or die "$!\n"' "$@"; }

# A new copy of an example with a library in it. As `listed` it has the list of extensions that `gdblood build` writes, and as
# `first` Godot has never seen it.
#   copy_project GAME KIND LIBRARY TO
copy_project() {
  local game="$1" kind="$2" library="$3" to="$4"
  rm -rf "$to"
  mkdir -p "$(dirname "$to")"
  case "$game" in
    none | plain)
      mkdir -p "$to"
      printf 'config_version=5\n[application]\nconfig/name="%s"\n' "$game" >"$to/project.godot"
      if [[ "$game" == none ]]; then return; fi
      printf '[configuration]\nentry_symbol = "plain_init"\ncompatibility_minimum = "4.7"\n[libraries]\n' >"$to/$game.gdextension"
      ;;
    *) cp -R "$root/examples/$game/godot_project" "$to" ;;
  esac
  mkdir -p "$to/bin"
  cp "$library" "$to/bin/lib$game.dylib"
  # The editor's Godot is a debug build and takes the first line, whatever kind of library that names.
  printf 'macos.debug = "res://bin/lib%s.dylib"\nmacos.release = "res://bin/lib%s.dylib"\n' "$game" "$game" >>"$to/$game.gdextension"
  if [[ "$kind" == listed ]]; then
    mkdir -p "$to/.godot"
    printf 'res://%s.gdextension' "$game" >"$to/.godot/extension_list.cfg"
  fi
}
