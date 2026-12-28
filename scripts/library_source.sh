#!/usr/bin/env bash
# Says whether a library was made from the source that is there now. `gdblood build` and an export from Godot both ask
# this, so that they never disagree. It needs no Blood: a teammate or a build server may only have the library.
#
#   library_source.sh hash WORKSPACE                      print the hash of everything the libraries are made from
#   library_source.sh note LIBRARY KIND HASH LIBRARY_HASH write beside the library what it was made from. The last is
#                                                         of what was written, since another build may have replaced it
#   library_source.sh check WORKSPACE LIBRARY KIND [HASH] 0 if it is up to date, else the reason and one of the codes below
#
# KIND is `debug` or `release`. BLOOD and BLOOD_CC mean what they mean to a build.
set -euo pipefail
here="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
OUTDATED=3
NOT_OURS=4
OTHER_COMPILER=5
# Whoever has no Blood trusts libraries of the one that this gdblood is made for.
BLOOD_VERSION="blood 0.0.25"
export LC_ALL=C

# Every file in the packages of the workspace, and all of gdblood's own. Not what a build writes, among it the packages in
# `.gdblood`, nor a Godot project in a package.
hash_source() {
  local root="$1" member
  local -a folders=()
  while IFS= read -r member; do
    member="${member%/\*}"
    member="${member%/\*\*}"
    if [[ "$member" != .gdblood/* && -d "$root/$member" ]]; then folders+=("$member"); fi
  done < <(sed 's|//.*||' "$root/workspace.blood" | grep -o '"[^"]*"' | tr -d '"')
  {
    (cd "$root" && sha256sum workspace.blood && hash_files "${folders[@]}")
    (cd "$here" && hash_files pkg)
  } | sha256sum | cut -d ' ' -f 1
}

hash_files() {
  if [[ $# == 0 ]]; then return; fi  # `find` would take the whole folder.
  find -H "$@" \( -name '.?*' -o -name gdblood_generated -o -type d -exec test -e '{}/project.godot' \; \) -prune \
    -o \( -type f -o -type l \) -print0 | sort -zu | xargs -0r sha256sum
}

hash_of_file() { sha256sum <"$1" | cut -d ' ' -f 1; }

field() { sed -n "s/^$2 //p" "$1" | head -n 1; }

check() {
  local root="$1" library="$2" kind="$3" source="${4:-}" notes="$2.made-from" blood
  if [[ ! -e "$library" ]]; then
    echo "There is no $library."
    return "$OUTDATED"
  fi
  if [[ ! -f "$notes" || "$(field "$notes" library)" != "$(hash_of_file "$library")" ]]; then
    echo "Nothing says what $library was made from, so it may be old. If you copied it here, copy the file $(basename "$notes") that was beside it too. Or delete the library to have it built."
    return "$NOT_OURS"
  fi
  blood="$(field "$notes" blood)"
  if [[ -n "${BLOOD:-}" ]] && command -v "$BLOOD" >/dev/null; then
    if [[ "$blood" == "$("$BLOOD" --version)" ]]; then blood=""; fi
  elif [[ "$blood " == "$BLOOD_VERSION "* ]]; then
    blood=""
  fi
  local compiler wanted_compiler="${BLOOD_CC:-}"
  compiler="$(field "$notes" compiler)"
  if [[ -z "$blood" && "$(field "$notes" kind)" == "$kind" && "$(field "$notes" source)" == "${source:-$(hash_source "$root")}" ]] &&
    [[ -z "$wanted_compiler" || "${wanted_compiler##*/}" == "$compiler" ]]; then
    return 0
  fi
  if [[ -n "$compiler" && -z "$wanted_compiler" ]]; then
    echo "$library is outdated, and was built with BLOOD_CC=$compiler, which is not set now. Run \`gdblood build\` as you did then, and export again."
    return "$OTHER_COMPILER"
  fi
  echo "$library was made from other source than what is there now."
  return "$OUTDATED"
}

case "${1:-}" in
  hash) hash_source "$2" ;;
  note)
    compiler="${BLOOD_CC:-}"
    printf 'library %s\nsource %s\nkind %s\nblood %s\ncompiler %s\n' \
      "$5" "$4" "$3" "$("${BLOOD:-blood}" --version)" "${compiler##*/}" >"$2.made-from.$$"
    mv "$2.made-from.$$" "$2.made-from"
    ;;
  check) check "${@:2}" ;;
  *) sed -n '2,10s/^# \{0,1\}//p' "$0" >&2; exit 2 ;;
esac
