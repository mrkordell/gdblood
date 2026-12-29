# shellcheck shell=bash
# Bash reads this before each script that `verify.py` starts. With `set -e` a test can end without a word, so this writes
# down the line where that happened. Only for the tests: what others write is part of what is tested.
case "$0" in
  */scripts/*_test.sh | scripts/*_test.sh)
    set -o errtrace
    trap 'echo "${BASH_SOURCE[0]}:$LINENO" >>"$GDBLOOD_FAILED_AT"' ERR
    exit() {
      local code="${1:-$?}"
      if [[ "$code" != 0 ]]; then echo "${BASH_SOURCE[1]}:${BASH_LINENO[0]}" >>"$GDBLOOD_FAILED_AT"; fi
      builtin exit "$code"
    }
    ;;
esac
