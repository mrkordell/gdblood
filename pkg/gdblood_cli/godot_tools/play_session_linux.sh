#!/usr/bin/env bash
# Starts and ends the game of `gdblood play`, with a screen that nobody sees. Everything in `play` that only works on
# Linux is in here.
#
#   play_session_linux.sh start LOG SIZE|none GODOT ARGUMENTS..   prints the session's folder; the game goes on after it
#   play_session_linux.sh stop FOLDER                              ends a game that no longer answers
set -euo pipefail

source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../../../scripts/own_files.sh"

case "$1" in
  start)
    # Only this user can enter the folder, so only this user can give the game commands or see its screen. A path in
    # the game's own folder could be longer than the 107 bytes a socket may have.
    folder="$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/gdblood-XXXXXX")"
    list_own_files "$folder" pid screen play play.new waiting waiting.new
    log="$2"
    shift 2
    # The game and its screen come after everything else on the machine.
    setsid nice -n 19 "$0" run "$folder" "$PPID" "$@" >"$log" 2>&1 </dev/null &
    echo "$folder"
    ;;
  run)
    folder="$2" starter="$3" size="$4" screen="" game="" watcher=""
    shift 4
    end() {
      # Whoever asks twice must not break off the rest.
      trap '' TERM INT HUP
      [[ -z "$watcher" ]] || kill "$watcher" 2>/dev/null || true
      if [[ -n "$game" ]] && kill "$game" 2>/dev/null; then
        # A launcher in GODOT needs a moment to end its Godot.
        for _ in $(seq 60); do
          kill -0 "$game" 2>/dev/null || { game=""; break; }
          sleep 0.05
        done
        [[ -z "$game" ]] || kill -KILL "$game" 2>/dev/null || true
      fi
      [[ -z "$screen" ]] || kill "$screen" 2>/dev/null || true
      # `play` takes a folder without its list for a game that has ended.
      remove_own_folder "$folder" || true
    }
    trap end EXIT
    trap 'exit 1' TERM INT HUP
    echo $$ >"$folder/pid"
    export GDBLOOD_PLAY_SOCKET="$folder/play"
    # A launcher in GODOT makes this file while it waits for its turn, and `play start` does not count that time.
    export GDBLOOD_WAITING="$folder/waiting"
    if [[ "$size" != none ]]; then
      if ! command -v Xvfb >/dev/null; then
        echo "a game nobody sees needs Xvfb (package xvfb). \`play start --headless\` works without it and takes no pictures."
        exit 1
      fi
      export XAUTHORITY="$folder/screen"
      # One entry for any display of this user: family 65535, no address, no number, a name and 16 random bytes.
      (umask 077 && { printf '\377\377\0\0\0\0\0\022MIT-MAGIC-COOKIE-1\0\020' && head -c 16 /dev/urandom; } >"$XAUTHORITY")
      for _ in 1 2 3 4 5; do
        # Not -displayfd: it takes the lowest free number, and a server that just ended with that number deletes the
        # new one's socket. Without -noreset the server starts over when Godot first looks at it.
        number=$((1000 + RANDOM))
        [[ ! -e "/tmp/.X11-unix/X$number" ]] || continue
        Xvfb ":$number" -noreset -screen 0 2560x1600x24 -nolisten tcp -auth "$XAUTHORITY" >/dev/null 2>&1 &
        screen=$!
        for _ in $(seq 400); do
          if [[ -S "/tmp/.X11-unix/X$number" ]] || ! kill -0 "$screen" 2>/dev/null; then break; fi
          sleep 0.05
        done
        if kill -0 "$screen" 2>/dev/null && [[ -S "/tmp/.X11-unix/X$number" ]]; then break; fi
        kill "$screen" 2>/dev/null || true
        screen=""
      done
      if [[ -z "$screen" ]]; then
        echo "Xvfb did not start"
        exit 1
      fi
      export DISPLAY=":$number"
      unset WAYLAND_DISPLAY
      set -- "$@" --display-driver x11 --rendering-method gl_compatibility --resolution "$size"
    fi
    "$@" &
    game=$!
    # Until the game answers, only `play start` knows of it. If somebody ends that, nobody would look for the game.
    # The list, because the folder stays if a launcher left something in it.
    while [[ -f "$folder/$OWN_LIST" && ! -e "$folder/play" ]]; do
      # Empty too for one that has ended and whose parent has not looked yet.
      if [[ -z "$(tr -d '\0' <"/proc/$starter/cmdline" 2>/dev/null)" ]]; then
        # `play start` ends well only after the game has answered, and that may have been just now.
        [[ -e "$folder/play" ]] || kill $$ 2>/dev/null || true
        break
      fi
      sleep 0.5
    done &
    watcher=$!
    code=0
    wait "$game" || code=$?
    game=""
    # Linux has 64 signals, and `quit(-1)` ends with 255.
    if ((code > 128 && code < 160)); then echo "the game was ended by signal $((code - 128))"; else echo "the game ended with exit code $code"; fi
    ;;
  stop)
    pid="$(cat "$2/pid" 2>/dev/null || true)"
    # Another program may have the number by now.
    if [[ -n "$pid" ]] && tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null | grep -qF "run $2 "; then kill "$pid"; else remove_own_folder "$2"; fi
    ;;
esac
