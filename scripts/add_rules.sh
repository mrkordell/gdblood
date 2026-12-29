#!/usr/bin/env bash
# Gives a game that `gdblood new` just made a package for its rules, as docs/GETTING_STARTED.md describes, and moves the text
# of a click there. For the tests of what gdblood does with such a package.
#
#   add_rules.sh GAME_FOLDER
set -euo pipefail

cd "$1"
name="$(basename "$(dirname "$(ls ./*/main.blood)")")"
rules="${name}_rules"
mkdir "$rules"
cat > "$rules/package.blood" <<EOF
Package {
    name: "$rules"
    deps: [Dep { name: "gdblood_state" }]
}
EOF
{
  printf 'namespace %s\n\n' "$rules"
  sed -n '/^pub fn click_text/,/^}/p' "$name/main.blood"
  cat <<'EOF'

test "one click is not `1 times`" {
    assert click_text(1) == "Clicked once"
    assert click_text(2) == "Clicked 2 times"
}
EOF
} > "$rules/clicks.blood"
sed -i -e '/^pub fn click_text/,$d' -e "s/set_text(click_text/set_text($rules.click_text/" "$name/main.blood"
# The empty line that stood before the function.
sed -i '$ { /^$/d }' "$name/main.blood"
sed -i "s/^\( *\)\"$name\"\$/&\n\1\"$rules\"/" workspace.blood
sed -i "s/^    deps: \[\$/&\n        Dep { name: \"$rules\" }/" "$name/package.blood"
grep -q "$rules.click_text" "$name/main.blood" && grep -q "\"$rules\"" workspace.blood && grep -q "\"$rules\"" "$name/package.blood"
