#!/usr/bin/env bash
# Clang stand-in for the libraries that players get. `gdblood build` names it in BLOOD_CC for release builds, since Blood has
# no setting for this.
#
# Clang makes one call of two equal ones, such as `label.set_text(..)` in two branches of a `match`. An error in it then
# has no line, or could only name both. The attribute `nomerge` keeps every call by itself. It costs about 1 % to 4 % of the code.
#
# GDBLOOD_RELEASE_CLANG is what BLOOD_CC was before. Without it, this takes the Clang that Blood would: the newest `clang-N` on
# the PATH, or else `clang`.
set -euo pipefail

clang="${GDBLOOD_RELEASE_CLANG:-}"
if [[ -z "$clang" ]]; then
  newest="$({ compgen -c clang- || true; } | sed -n 's/^clang-\([0-9]\+\)$/\1/p' | sort -n | tail -n 1)"
  clang="clang${newest:+-$newest}"
fi

# Blood 0.0.26 gives the function through which it calls a closure no lines of its own. Clang then puts the closure into it
# and drops the lines of that too, among them those of a rule. Any place at all prevents that, even one in no file.
with_lines_for_closures() {
  awk '
    !unit && /^![0-9]+ = distinct !DISubprogram\(/ && match($0, /unit: ![0-9]+/) {
      unit = substr($0, RSTART + 6, RLENGTH - 6)
      if (match($0, /type: ![0-9]+/)) type = substr($0, RSTART + 6, RLENGTH - 6)
    }
    { lines[NR] = $0 }
    END {
      file = 4000000000
      next_id = file + 1
      for (i = 1; i <= NR; ++i) {
        line = lines[i]
        if (unit && type && line ~ /^define .*@qfnthunk_[0-9a-f]+\(/ && line !~ /!dbg/ && line ~ / \{$/) {
          function_id = next_id++
          place = next_id++
          sub(/ \{$/, " !dbg !" sprintf("%.0f", function_id) " {", line)
          added = added sprintf("!%.0f = distinct !DISubprogram(name: \"closure\", scope: !%.0f, file: !%.0f, type: %s, spFlags: DISPFlagDefinition | DISPFlagOptimized, unit: %s)\n", function_id, file, file, type, unit)
          added = added sprintf("!%.0f = !DILocation(line: 0, scope: !%.0f)\n", place, function_id)
          inside = 1
        } else if (inside && line == "}") {
          inside = 0
        } else if (inside && line ~ /^  (%[^ ]+ = )?(tail |musttail |notail )?call / && line !~ /!dbg/) {
          line = line ", !dbg !" sprintf("%.0f", place)
        }
        print line
      }
      if (added) printf "!%.0f = !DIFile(filename: \"closure\", directory: \"\")\n%s", file, added
    }' "$1"
}

# Only for Blood's code. C has lines of its own, which no error names.
code="${!#}"
if [[ "$code" == *.ll ]]; then
  for arg in "$@"; do
    if [[ "$arg" == -c ]]; then
      if ! grep -q '^define .*@qfnthunk_' "$code"; then exec "$clang" -mllvm -force-attribute=nomerge "$@"; fi
      options=("${@:1:$#-1}")
      if [[ "${options[-1]}" == -- ]]; then unset 'options[-1]'; fi
      with_lines_for_closures "$code" | "$clang" -mllvm -force-attribute=nomerge "${options[@]}" -x ir -
      exit
    fi
  done
fi
exec "$clang" "$@"
