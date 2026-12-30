# shellcheck shell=bash
# For run.sh and play.sh, on a Mac of GitHub's: leaves only macOS and Apple's Command Line Tools, and adds a user without rights.
# `as_user` runs a script here as that user and says which programs it started. `in` and `out` are the folders of the caller.
if [[ "${GITHUB_ACTIONS:-}" != true ]]; then echo "only for a runner of GitHub" >&2 && exit 2; fi
in="/Users/Shared/gdblood_in" out="$2"
tools=/Library/Developer/CommandLineTools
rm -rf "$in"
cp -R "$1" "$in"
chmod -R a+rX "$in"
mkdir -p "$out"
# shellcheck source=scripts/macos_native/steps.sh
source "$in/macos_native/steps.sh"
# shellcheck source=scripts/macos_native/downloads.sh
source "$in/macos_native/downloads.sh"
sudo -n true || exit 1

# ---- Everything that could build C, but Apple's Command Line Tools.
if [[ ! -x "$tools/usr/bin/clang" ]]; then echo "this Mac has no Command Line Tools" >&2 && exit 1; fi
note "Command Line Tools" "$(pkgutil --pkg-info com.apple.pkg.CLTools_Executables | awk '/^version/ { print $2 }'), $(size "$tools")"
sudo mkdir -p /Users/Shared/hidden /Users/Shared/hidden_apps
left=""
for thing in /Applications/Xcode*.app /opt/homebrew /usr/local/bin /usr/local/lib /usr/local/include /usr/local/opt /usr/local/Cellar /opt/local /Library/Frameworks/Python.framework /Library/Frameworks/Mono.framework; do
  if [[ ! -e "$thing" && ! -L "$thing" ]]; then continue; fi
  if sudo mv "$thing" "/Users/Shared/hidden/$(echo "$thing" | tr / _)"; then echo "hidden: $thing"; else left="$left $thing"; fi
done
sudo chmod 700 /Users/Shared/hidden
sudo xcode-select --switch "$tools"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
if [[ -n "$left" ]]; then failed "hide$left"; fi

# ---- Another user.
user=player
sudo sysadminctl -addUser "$user" -password "$(uuidgen)" -home "/Users/$user" 2>&1 | tail -n 3
sudo mkdir -p "/Users/$user" /Users/Shared/gdblood_out
sudo chown -R "$user:staff" "/Users/$user" /Users/Shared/gdblood_out
number="$(id -u "$user")" || exit 1

# macOS tells of every program that starts. Either way needs root; the first says who started it and with which arguments.
# shellcheck disable=SC2024 # The files are ours.
sudo eslogger exec >/tmp/started.json 2>/tmp/eslogger.err &
# shellcheck disable=SC2024
sudo fs_usage -w -f exec >/tmp/started.txt 2>/tmp/fs_usage.err &
sleep 5

what_was_started() {
  echo "::group::programs that the user started"
  perl -MJSON::PP -ne '
    BEGIN { $user = shift @ARGV }
    next if !/"ruid":$user\b/;  # Quick, as each line has all variables of the program.
    my $event = eval { decode_json($_) } or next;
    my $exec = $event->{event}{exec} or next;
    next if $exec->{target}{audit_token}{ruid} != $user;
    my $program = $exec->{target}{executable}{path};
    $count{$program}++;
    $foreign{$program}++ if $program !~ m{^(/Users/player/|/usr/|/bin/|/sbin/|/System/|/Library/Apple/|/Library/Developer/CommandLineTools/)} or $program =~ m{^/usr/local/};
    my $before = "";
    for my $word (@{ $exec->{args} || [] }) {
      # Clang and Blood add /usr/local/include to the search path whether it is there or not (hidden above).
      my $is_usual = ($before eq "-internal-isystem" && $word =~ m{^(/Library/Developer/CommandLineTools/SDKs/[^/]+)?/usr/local/include$})
        || $word eq "-I/usr/local/include";
      $named{"$program: $before $word"}++ if !$is_usual && $word =~ m{Xcode[^/]*\.app|homebrew|/usr/local/};
      $before = $word;
    }
    END {
      printf "%6d  %s\n", $count{$_}, $_ for sort { $count{$b} <=> $count{$a} } keys %count;
      print "FOREIGN  $_\n" for sort keys %foreign;
      print "NAMES ANOTHER COMPILER  ", "$_\n" for sort keys %named;
    }' "$number" /tmp/started.json | tee "$out/started"
  head -n 3 /tmp/eslogger.err
  echo "::endgroup::"
  if [[ -s "$out/started" ]]; then
    note "programs that the user started" "$(grep -c '^ ' "$out/started") different ones, $(grep -c '^FOREIGN' "$out/started") from elsewhere, $(grep -c '^NAMES' "$out/started") name another compiler"
    if grep -q '^FOREIGN\|^NAMES' "$out/started"; then failed "only Apple's tools"; fi
  elif [[ -s /tmp/started.txt ]]; then
    # Of all users, and without arguments. Long paths lose their start.
    echo "::group::programs that anybody started"
    grep -oE '(execve|posix_spawn) +[^ ]+' /tmp/started.txt | awk '{ print $2 }' | sort | uniq -c | sort -rn | tee "$out/started" | head -n 150
    echo "::endgroup::"
    note "programs that anybody started" "$(wc -l <"$out/started" | tr -d ' ') different ones, $(grep -cE 'Xcode[^ ]*\.app|homebrew|/usr/local/' "$out/started") of another compiler"
  else
    failed "macOS says what was started: $(cat /tmp/eslogger.err /tmp/fs_usage.err | tr '\n' ' ' | cut -c 1-200)"
  fi
}

# In the environment of an app that was opened from Finder.
as_user() {
  sudo -u "$user" /usr/bin/env -i HOME="/Users/$user" USER="$user" LOGNAME="$user" SHELL=/bin/zsh PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    /bin/bash -c 'cd "$HOME" && exec /bin/bash "$1/macos_native/$2" "$1" /Users/Shared/gdblood_out' _ "$in" "$1"
  local ended=$?
  if [[ "$ended" != 0 ]]; then failed "the part of the user without rights"; fi
  sudo pkill -x eslogger
  sudo pkill -x fs_usage
  sleep 3
  what_was_started
  echo "SUMMARY of the user without rights"
  sudo cat /Users/Shared/gdblood_out/summary
}
