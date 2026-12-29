#!/usr/bin/env bash
# Makes the library that players get out of one with symbols. A program such as `addr2line` is not on a player's machine,
# and the symbols are five times as large as the library. So this looks up beforehand what an error could ask, which
# pkg/gdblood_sys/author_lines_linux.c then reads: the author's lines of every call in the library.
#
#   author_lines_table.sh can-read                           whether the programs for the lines are here
#   author_lines_table.sh has-lto LIBRARY                    whether a library with symbols was optimized at link time. Its mark
#                                                            is from lines-clang
#   author_lines_table.sh add LIBRARY OUT WORKSPACE HASH GAME FUNCTIONS
#                                                            write the finished library to OUT. WORKSPACE is the folder that
#                                                            Blood built in, and HASH the source's. FUNCTIONS is a file with a line
#                                                            `function Player.hurt my_game/player.blood:12` for each of the
#                                                            author's functions, types and constants, and `declared ..` for each class and method that
#                                                            Godot knows
#
# The table is text behind the end of the library, which the system's loader does not look at. All its paths start at
# the workspace, because players send their logs to others:
#
#   build HASH GAME
#   file PATH                 numbered from 0, as the places are
#   declared NAME FILE LINE
#   place NAME FILE LINE      the author's code that a call can be in
#   near NAME FILE LINE       the same, where only the class is known, or the function if that is in none, and LINE is where it
#                             starts. The compiler made one of several equal calls, in this function or in what it put into
#                             it. lines-clang prevents that, as far as it can. Numbered with the others
#   call OFFSET PLACE...      where a call returns to, and its places. There are several where the
#                             compiler put one function into another; the innermost is first
#   gdblood-table SIZE        of the whole table, so that it can be found from the end
set -euo pipefail
export LC_ALL=C

can_read() { command -v objdump && command -v addr2line && command -v strip; } >/dev/null

# Prints `CALL RETURN`, the offsets of each call and of what follows it. The linker writes some as `addr32 call`.
list_calls() {
  objdump -d --no-show-raw-insn "$1" | awk '
    $1 !~ /^[0-9a-f]+:$/ { if (/^Disassembly/ || /\.\.\./) call = ""; next }
    { at = substr($1, 1, length($1) - 1) }
    call != "" { print call, at }
    { call = /[ \t](callq?|blr?)[ \t]/ ? at : "" }'
}

# Reads what `addr2line -a -i -f` says about the calls: the address, and then two lines for each function it is in. Blood puts
# small functions into others before the compiler sees them, so the function around such a line is the wrong one. What the
# author wrote says which it is: the last that starts at or above the line. Prints the table but for its ends.
write_places() {
  awk -v calls="$1" -v functions="$2" -v root="$3/" '
    BEGIN {
      while ((getline line < functions) > 0) {
        kind = substr(line, 1, index(line, " ") - 1)
        line = substr(line, length(kind) + 2)
        name = substr(line, 1, index(line, " ") - 1)
        match(line, /:[0-9]+$/)
        file = substr(line, length(name) + 2, RSTART - length(name) - 2)
        if (!(file in files)) { print "file " file; files[file] = file_count++ }
        if (kind == "declared") { print "declared " name " " files[file] " " substr(line, RSTART + 1); continue }
        first = count[file]++
        names[file, first] = name
        starts[file, first] = substr(line, RSTART + 1) + 0
        starts_by_name[file, name] = starts[file, first]
      }
    }
    function function_at(file, line,  i, best) {
      best = -1
      for (i = 0; i < count[file]; ++i) {
        if (starts[file, i] <= line && (best < 0 || starts[file, i] > starts[file, best])) best = i
      }
      return best < 0 ? "" : names[file, best]
    }
    # The function of `file` in `blood$game_game.Player.hurt$` and digits, or in `game.Player.hurt`, whose namespace may
    # have dots too. A closure has digits as well. Nothing if there is none.
    function name_in(symbol, file) {
      sub(/\$[0-9a-f]*$/, "", symbol)
      if (match(symbol, /_[0-9a-f]+$/) && RLENGTH > 12) symbol = substr(symbol, 1, RSTART - 1)
      while (sub(/^[^.]*\./, "", symbol)) if ((file, symbol) in starts_by_name) return symbol
      return ""
    }
    function add_place(kind, name, file, line) {
      if (!((kind, file, line) in numbers)) {
        print kind " " name " " files[file] " " line
        numbers[kind, file, line] = place_count++
      }
      return " " numbers[kind, file, line]
    }
    # The number of a place, or nothing for one that the author did not write.
    function number_of(symbol, place,  file, line, name, type) {
      if (!match(place, /:[0-9?]+$/)) return ""
      file = substr(place, 1, RSTART - 1)
      if (!(file in count)) return ""
      line = substr(place, RSTART + 1) + 0
      name = line > 0 ? function_at(file, line) : name_in(symbol, file)
      if (name == "") return ""
      if (line > 0) return add_place("place", name, file, line)
      for (type = name; sub(/\.[^.]*$/, "", type);) if ((file, type) in starts_by_name) { name = type; break }
      return add_place("near", name, file, starts_by_name[file, name])
    }
    function finish() {
      if (places != "") print "call " after places
      places = ""
    }
    /^0x[0-9a-f]+$/ { finish(); getline pair < calls; split(pair, ends, " "); after = ends[2]; next }
    {
      symbol = $0
      getline
      sub(/ \(discriminator [0-9]+\)$/, "")
      if (index($0, root) == 1) places = places number_of(symbol, substr($0, length(root) + 1))
    }
    END { finish() }'
}

add() {
  local library="$1" out="$2" workspace="$3" hash="$4" game="$5" functions="$6" work
  work="$(mktemp -d)"
  # shellcheck disable=SC2064 # The folder is known now.
  trap "rm -rf '$work'" EXIT
  cp "$library" "$work/library"
  {
    echo "build $hash $game"
    if can_read; then
      list_calls "$library" >"$work/calls"
      cut -d ' ' -f 1 "$work/calls" | addr2line -a -i -f -e "$library" | write_places "$work/calls" "$functions" "$workspace"
      strip --strip-all "$work/library"
    fi
  } >"$work/table"
  printf 'gdblood-table %010d\n' "$(($(wc -c <"$work/table") + 25))" >>"$work/table"
  cat "$work/library" "$work/table" >"$out"
}

case "${1:-}" in
  can-read) can_read ;;
  has-lto) objdump -t "$2" | grep -w gdblood_linked_with_lto >/dev/null ;;
  add) add "${@:2}" ;;
  *) sed -n '2,/^set /{/^set /d;s/^# \{0,1\}//p}' "$0" >&2; exit 2 ;;
esac
