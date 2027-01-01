#!/usr/bin/env bash
# Says whether a library was made from the source that is there now. `gdblood build` and an export from Godot both ask
# this, so that they never disagree. It needs no Blood: a teammate or a build server may only have the library.
#
#   library_source.sh hash WORKSPACE                      print the hash of everything the libraries are made from
#   library_source.sh own LIBRARY                         0 if gdblood made the library that is there, or there is none
#   library_source.sh claim LIBRARY LIBRARY_HASH          note what is about to be written, if gdblood may
#   library_source.sh note LIBRARY KIND HASH LIBRARY_HASH write beside the library what it was made from. The last is
#                                                         of what was written, since another build may have replaced it
#   library_source.sh check WORKSPACE LIBRARY KIND [HASH] 0 if it is up to date, else the reason and one of the codes below
#   library_source.sh find WORKSPACE BUILD                say where the source of a build is, by the start of its hash or by
#                                                         a log that names it. 1 if it is nowhere
#   library_source.sh loaded LIBRARY PROCESS              0 if the process runs the library that is there now
#   library_source.sh forget WORKSPACE LIBRARY HASH       delete a release library that is outdated
#   library_source.sh tools                               the programs of this computer that decide what a build makes
#
# KIND is `debug`, `debugger` or `release`, or `any` for the one of the editor. BLOOD and BLOOD_CC mean what they mean to a build.
set -euo pipefail
here="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
source "$here/scripts/own_files.sh"
OUTDATED=3
NOT_OURS=4
OTHER_COMPILER=5
# Whoever has no Blood trusts libraries of the one that this gdblood is made for.
BLOOD_VERSION="blood 0.0.30"
export LC_ALL=C

# The folders of the workspace whose file `workspace.blood` is on the standard input.
list_members() { sed 's|//.*||' | grep -o '"[^"]*"' | tr -d '"' | sed 's|/\*\**$||' | grep -v '^\.gdblood/' || true; }

# Every file in the packages of the workspace, and all of gdblood's own. Not what a build writes, among it the packages in
# `.gdblood`, nor a Godot project in a package.
hash_source() {
  local root="$1" member
  local -a folders=()
  while IFS= read -r member; do
    if [[ -d "$root/$member" ]]; then folders+=("$member"); fi
  done < <(list_members <"$root/workspace.blood")
  {
    (cd "$root" && hash_files workspace.blood && hash_files "${folders[@]}")
    (cd "$here" && hash_files pkg scripts/author_lines_table.sh scripts/lines-clang)
  } | sha256sum | cut -d ' ' -f 1
}

# Another Clang or linker makes another library of the same source. Blood 0.0.27 takes the newest `clang-N` or else `clang`,
# and the first of `ld.lld-23` to `ld.lld-16`, or else the one that Clang names. Without the last three there is no table of lines.
print_tools() {
  local clang="${BLOOD_CC:-}" linker="" version program
  if [[ -z "$clang" ]]; then
    version="$({ compgen -c clang- || true; } | sed -n 's/^clang-\([0-9]\+\)$/\1/p' | sort -n | tail -n 1)"
    clang="clang${version:+-$version}"
  fi
  for version in {23..16}; do linker="${linker:-$(type -P "ld.lld-$version" || true)}"; done
  linker="${linker:-$(type -P "$("$clang" -print-prog-name=ld.lld 2>/dev/null)" || true)}"
  for program in "$(type -P "$clang" || true)" "$linker"; do
    if [[ -n "$program" ]]; then echo "$(readlink -f "$program") $("$program" --version 2>/dev/null)"; else echo none; fi
  done
  for program in objdump addr2line strip; do type -P "$program" >/dev/null || echo "no $program"; done
}

hash_files() {
  if [[ $# == 0 ]]; then return; fi  # `find` would take the whole folder.
  # Git on Windows gives a text other line endings, and it is the same source all the same. Both parts run at once,
  # because Godot's editor waits for this whenever somebody presses Play.
  awk 'FILENAME == ARGV[1] { plain[substr($0, 67)] = $0; next } { path = substr($0, 67); print path in plain ? plain[path] : $0 }' \
    <(hash_without_returns "$@") <(list_files "$@" | xargs -0r sha256sum)
}

hash_without_returns() {
  local file
  list_files "$@" | { xargs -0r grep -lIUZF $'\r' -- || true; } | while IFS= read -r -d '' file; do
    echo "$(sed 's/\r$//' "$file" | sha256sum | cut -d ' ' -f 1)  $file"
  done
}

list_files() {
  local -a project=()
  # Asking each folder starts a program for each.
  if [[ -n "$(find -H "$@" -name project.godot -print -quit)" ]]; then project=(-o -type d -exec test -e '{}/project.godot' \;); fi
  find -H "$@" \( -name '.?*' -o -name gdblood_generated "${project[@]}" \) -prune \
    -o \( -type f -o -type l \) -print0 | sort -zu
}

field() { tr -d '\r' <"$1" | sed -n "s/^$2 //p" | head -n 1; }

check() {
  local root="$1" library="$2" kind="$3" source="${4:-}" notes="$2.made-from" blood
  if [[ ! -e "$library" ]]; then
    # `forget` leaves the notes of such a library, or an export would build a plain one in its place.
    if [[ "$kind" == release && -z "${BLOOD_CC:-}" && -n "$(field "$notes" compiler 2>/dev/null)" ]]; then
      echo "$library was built with BLOOD_CC=$(field "$notes" compiler), which is not set now. Run \`gdblood build --exports\` as you did then, and export again. Or delete $(basename "$notes") for a plain one."
      return "$OTHER_COMPILER"
    fi
    echo "There is no $library."
    return "$OUTDATED"
  fi
  if [[ ! -f "$notes" || "$(field "$notes" library)" != "$(hash_of_file "$library")" ]]; then
    if has_owned_library_marker "$library"; then
      echo "$library is a gdblood library whose $(basename "$notes") note is missing or mismatched, so it will be rebuilt."
      return "$OUTDATED"
    fi
    echo "Nothing says what $library was made from, so it may be old. If you copied it here, copy the file $(basename "$notes") that was beside it too. If it is an old build of this game, move it to another place and build again."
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
  if [[ "$kind" == any ]]; then
    kind="$(field "$notes" kind)" wanted_compiler="" compiler=""
  fi
  if [[ -z "$blood" && "$(field "$notes" kind)" == "$kind" && "$(field "$notes" source)" == "${source:-$(hash_source "$root")}" ]] &&
    [[ -z "$wanted_compiler" || "${wanted_compiler##*/}" == "$compiler" ]]; then
    return 0
  fi
  if [[ -n "$compiler" && -z "$wanted_compiler" ]]; then
    echo "$library is outdated, and was built with BLOOD_CC=$compiler, which is not set now. Run \`gdblood build --exports\` as you did then, and export again."
    return "$OTHER_COMPILER"
  fi
  echo "$library was made from other source than what is there now."
  return "$OUTDATED"
}

# How many commits a search looks at, the newest first, on this branch and then on others. Each takes a moment.
MOST_COMMITS=200

# Prints the newest commit whose source has a hash that starts with BUILD. Fails if there is none.
find_commit() {
  local root="$1" build="$2" inside="" work member commit script
  local -a paths counted=(.)
  if [[ "$here/" == "$root"/* ]]; then inside="${here#"$root"}"; fi
  inside="${inside#/}"
  work="$(mktemp -d)"
  # shellcheck disable=SC2064 # The folder is known now.
  trap "rm -rf '$work'" EXIT
  cd "$root"
  # Most commits of a game change only its Godot project, which is no source of a library.
  while IFS= read -r member; do counted+=(":(exclude)$(dirname "$member")"); done < <(git ls-files '*/project.godot' 2>/dev/null)
  while IFS= read -r commit; do
    paths=()
    while IFS= read -r member; do
      if git cat-file -e "$commit:./$member" 2>/dev/null; then paths+=("$member"); fi
    done < <(
      echo workspace.blood
      if [[ "$here/" == "$root"/* ]]; then printf '%s\n' "${inside:+$inside/}pkg" "${inside:+$inside/}scripts"; fi
      git show "$commit:./workspace.blood" 2>/dev/null | list_members
    )
    if [[ ${#paths[@]} == 0 || "${paths[0]}" != workspace.blood ]]; then continue; fi
    rm -rf "$work/source"
    mkdir "$work/source"
    git archive "$commit" -- "${paths[@]}" | tar -x -C "$work/source"
    # A commit names that of a submodule.
    if [[ -n "$inside" && "$(git ls-tree "$commit" "./$inside")" =~ ^160000\ commit\ ([0-9a-f]+) ]]; then
      mkdir -p "$work/source/$inside"
      git -C "$here" archive "${BASH_REMATCH[1]}" -- pkg scripts 2>/dev/null | tar -x -C "$work/source/$inside" || continue
    fi
    # A commit has the gdblood of its time, which may have counted other files.
    script="$work/source/${inside:+$inside/}scripts/library_source.sh"
    if [[ ! -x "$script" ]]; then script="$here/scripts/library_source.sh"; fi
    if [[ "$("$script" hash "$work/source" 2>/dev/null)" == "$build"* ]]; then
      echo "$commit"
      return
    fi
  done < <(
    git log --format=%H -n "$MOST_COMMITS" HEAD -- "${counted[@]}" 2>/dev/null
    git log --format=%H -n "$MOST_COMMITS" --all --not HEAD -- "${counted[@]}" 2>/dev/null
  )
  return 1
}

BLOOD_ONLY="That is the Blood code: a build does not say which scripts, scenes and other files the game had."

find_build() {
  local root build="$2" commit
  root="$(cd "$1" && pwd -P)"
  if [[ -f "$build" ]]; then
    build="$(grep -o 'gdblood: .* is build [0-9a-f]*' "$build" | sed 's/.* //' | sort -u || true)"
    if [[ -z "$build" ]]; then
      echo "$2 names no build. A release build made with this gdblood prints a line about it when the game starts."
      return 1
    fi
    if [[ "$build" == *$'\n'* ]]; then
      echo "$2 names several builds. Give one of them: ${build//$'\n'/ }"
      return 1
    fi
  fi
  if [[ ! "$build" =~ ^[0-9a-f]{7,64}$ ]]; then
    echo "$build is no log, and no build, which has at least 7 of the digits 0 to 9 and a to f."
    return 1
  fi
  if [[ "$(hash_source "$root")" == "$build"* ]]; then
    echo "Build $build was made from the source that is here now. $BLOOD_ONLY"
  elif commit="$(find_commit "$root" "$build")"; then
    echo "Build $build was made from other source than what is here now, that of commit $(git -C "$root" log -1 --format='%h (%cs, %s)' "$commit"). $BLOOD_ONLY"
    echo "To read it beside yours: git worktree add ../build-${build:0:7} ${commit:0:12}"
  else
    echo "Build $build was made from other source than what is here now. None of the newest commits in git has it, so its changes were not committed, or it was built from another copy."
    return 1
  fi
}

case "${1:-}" in
  hash) hash_source "$2" ;;
  tools) print_tools ;;
  own) is_own_library "$2" ;;
  claim)
    is_own_library "$2" || exit 1
    {
      echo "$OWN_MARK"
      if [[ -f "$2.made-from" ]]; then tr -d '\r' <"$2.made-from" | grep -vF -e "$OWN_MARK" | grep -v '^next ' || true; fi
      echo "next $3"
    } >"$2.made-from.$$"
    mv "$2.made-from.$$" "$2.made-from"
    ;;
  note)
    is_own_library "$2" || exit 1
    compiler="${BLOOD_CC:-}"
    printf '%s\nlibrary %s\nsource %s\nkind %s\nblood %s\ncompiler %s\n' \
      "$OWN_MARK" "$5" "$4" "$3" "$("${BLOOD:-blood}" --version)" "${compiler##*/}" >"$2.made-from.$$"
    mv "$2.made-from.$$" "$2.made-from"
    ;;
  check) check "${@:2}" ;;
  find) find_build "${@:2}" ;;
  loaded)
    [[ -r "/proc/$3/maps" ]] || exit 0
    # What Linux names there is the file itself, with " (deleted)" once another has taken its place, and \012 for a line break.
    running="$(readlink -f "$2")"
    running="${running//$'\n'/\\012}"
    if sed -E 's/^([^ ]+ +){5}//' "/proc/$3/maps" | grep -xF -- "$running" >/dev/null; then exit 0; fi
    echo "Godot runs an older build of $2."
    exit "$OUTDATED"
    ;;
  forget)
    is_own_library "$3" >/dev/null || exit 0
    code=0
    check "$2" "$3" release "$4" >/dev/null || code=$?
    if [[ "$code" != "$OUTDATED" && "$code" != "$OTHER_COMPILER" ]]; then exit 0; fi
    rm -f "$3"
    if [[ -z "$(field "$3.made-from" compiler)" ]]; then rm -f "$3.made-from"; fi
    ;;
  *) sed -n '2,/^set /{/^set /d;s/^# \{0,1\}//p}' "$0" >&2; exit 2 ;;
esac
