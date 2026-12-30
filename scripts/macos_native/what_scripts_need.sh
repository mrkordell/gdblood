#!/bin/bash
# Tries what gdblood's scripts use and a Mac may lack, one by one, with the bash that starts this. The names say where.
# shellcheck disable=SC2016 # Another bash expands them.
set -u
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work" || exit 1
printf 'two\none\n' >lines
mkdir -p folder/.hidden && echo x >folder/a && echo y >folder/.hidden/b && ln -s folder/a link

# has WHAT WANTED COMMAND: whether the command, given to bash, prints that.
has() {
  local got
  if got="$("$BASH" -c "$3" 2>error)" && [[ "$got" == "$2" ]]; then echo "works    $1"; else echo "MISSING  $1: $(head -n 1 error) $(head -n 1 <<<"$got" | cut -c 1-60)"; fi
}
echo "bash $BASH_VERSION"
for program in sha256sum realpath readlink timeout setsid setpriv flock nice seq perl git tar strip objdump addr2line llvm-symbolizer dsymutil atos ld.lld Xvfb; do
  echo "$(command -v "$program" >/dev/null && echo 'there   ' || echo 'MISSING ') $program"
done
has 'readlink -f' "$(pwd -P)/folder/a" 'readlink -f link'
has 'realpath -s' "$PWD/link" 'realpath -s link'
has 'realpath of a folder' "$(pwd -P)/folder" 'realpath folder'
has 'sort -V' '9 10' 'printf "10\n9\n" | sort -V | xargs'
has 'sort -zu' 'a b' 'printf "b\0a\0a\0" | sort -zu | tr "\0" " " | sed "s/ $//"'
has 'xargs -0r with nothing' '' 'printf "" | xargs -0r echo ran'
has 'find -print -quit' 1 'find folder -type f -print -quit | wc -l | tr -d " "'
has 'find -H .. -prune -print0' 'folder/a' "find -H folder \\( -name '.?*' -o -type d -exec test -e '{}/project.godot' \\; \\) -prune -o \\( -type f -o -type l \\) -print0 | tr -d '\\0'"
has 'sha256sum of the input' '2d711642b726b04401627ca9fbac32f5c8530fb1903cc4db02258717921a4881' 'printf x | sha256sum | cut -d " " -f 1'
has 'sha256sum FILE prints two spaces' '73cb3858a687a8494ca3323053016282f3dad39d42cf62ca4e79dda2aac7d9ac  folder/a' 'sha256sum folder/a'
has 'sed: \+ without -E' 18 "echo clang-18 | sed -n 's/^clang-\\([0-9]\\+\\)\$/\\1/p'"
has 'sed: \| without -E' 'x18' "echo 'LLD 18.1' | sed -n 's/^\\(.*LLD \\|\\)\\([0-9]\\+\\)\\..*/x\\2/p'"
has 'sed: \{0,1\}' 'a' "echo '# a' | sed 's/^# \\{0,1\\}//'"
has 'sed: commands in { } on one line' 'one' "sed -n '1,/^one/{/^two/d;s/^# //;p;}' lines"
has 'sed: the same with } right after p' 'one' "sed -n '1,/^one/{/^two/d;s/^# //p;p}' lines"
has 'grep -o with a pattern' '"a"' "echo 'x \"a\" y' | grep -o '\"[^\"]*\"'"
has 'grep -vF -e' 'one' 'grep -vF -e two lines'
has 'env -u' '' 'A=1 env -u A sh -c "echo \$A"'
has 'touch -c' '' 'touch -c nothing'
has 'mktemp -d with a template' yes 'test -d "$(mktemp -d "$PWD/making.XXXXXX")" && echo yes'
has 'tail -n +2' one 'tail -n +2 lines'
has 'head -c' tw 'head -c 2 lines'
has 'strip --strip-all' '' 'cp /bin/ls ls && strip --strip-all ls'
has 'objdump -d --no-show-raw-insn' yes 'objdump -d --no-show-raw-insn /bin/ls >asm && test -s asm && echo yes'
has 'awk: getline < file, match, sub' 'b 2' "awk 'BEGIN { getline line < \"lines\"; match(\"aab\", /b\$/); print \"b\", RSTART - 1 }'"
has 'awk: sprintf of 4000000000' 4000000000 "awk 'BEGIN { printf \"%.0f\", 4000000000 }'"
has 'awk: ENVIRON' v "A=v awk 'BEGIN { print ENVIRON[\"A\"] }'"
has 'bash: an empty array under set -u' 0 'set -u; a=(); f() { echo $#; }; f "${a[@]}"'
has 'bash: ${a[-1]}' b 'a=(a b); echo "${a[-1]}"'
has "bash: unset 'a[-1]'" a "a=(a b); unset 'a[-1]'; echo \"\${a[*]}\""
has 'bash: {23..16}' '23 22 21' 'echo {23..21}'
has 'bash: compgen -c' yes 'compgen -c clang | grep -qx clang && echo yes'
has 'bash: ${@:1:$#-1}' 'a b' 'set -- a b c; echo "${@:1:$#-1}"'
has 'bash: ${x//$'"'\\\\n'"'/ }' 'a b' 'x=$'"'a\\nb'"'; echo "${x//$'"'\\n'"'/ }"'
has 'bash: declare -A' v 'declare -A a; a[k]=v; echo "${a[k]}"'
has 'bash: type -P' yes 'test -x "$(type -P sh)" && echo yes'
has '/proc' yes 'test -d /proc/self && echo yes'
has 'cp keeps a signed program running' yes 'cp /bin/ls ls2 && ./ls2 lines >/dev/null && echo yes'
