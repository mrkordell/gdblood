#!/usr/bin/env bash
# Runs a build of Blood for macOS on Linux, without a Mac and without Apple's SDK:
#
#   GDBLOOD_ZIG=/path/to/zig-x86_64-linux-0.15.2 gdblood/scripts/macos_from_linux.sh \
#     blood build my_game --emit cdylib --release --target macos-arm64 -o libmy_game.dylib
#
# Zig is only a folder here: its archive has the headers of macOS and `libSystem.tbd`, the list of what the system's
# library offers, and nothing of Zig is run. It also needs Clang as `/usr/bin/clang`, and `ld64.lld`. GDBLOOD_CLANG names
# another Clang for everything but the linking of debug builds.
#
# Blood 0.0.26 links a debug library for macOS with `/usr/bin/clang`, whatever BLOOD_CC says, and no option reaches that one.
# But any Clang looks on the PATH for a linker that has the name of the target in front, so that is where ours is.
# The PATH has no other new name but `macos-clang` and `macos-ld`, so what the command builds for Linux still gets the linker of Linux.
set -euo pipefail

if [[ ! -f "${GDBLOOD_ZIG:-}/lib/libc/darwin/libSystem.tbd" ]]; then
  echo "macos_from_linux.sh: set GDBLOOD_ZIG to an unpacked Zig 0.15.2" >&2
  exit 1
fi
zig="$(realpath "$GDBLOOD_ZIG")"
linker="$(command -v ld64.lld || compgen -c ld64.lld- | sort -V | tail -n 1 || true)"
if [[ -z "$linker" ]]; then
  echo "macos_from_linux.sh: install lld, which has \`ld64.lld\`" >&2
  exit 1
fi

# As Clang spells the target: with the version that Blood asks for.
version="${MACOSX_DEPLOYMENT_TARGET:-15.0}"
if [[ "$version" != *.* ]]; then version="$version.0"; fi
# The same folder each time, because Blood compiles everything anew for a compiler with another path.
caches="${XDG_CACHE_HOME:-$HOME/.cache}/gdblood"
finished="$caches/macos-$({ echo "$zig $linker $version ${GDBLOOD_CLANG:-clang}" && cat "$0"; } | sha256sum | cut -c 1-16)"
mkdir -p "$caches"
if [[ ! -d "$finished" ]]; then
  work="$(mktemp -d "$caches/macos.XXXXXX")"
  mkdir -p "$work/bin" "$work/sdk/usr/lib"
  ln -s "$zig/lib/libc/include/any-macos-any" "$work/sdk/usr/include"
  ln -s "$zig/lib/libc/darwin/libSystem.tbd" "$work/sdk/usr/lib/libSystem.tbd"

  # The name has to end in `-clang`, or Blood leaves out the optimization at link time.
  cat >"$work/bin/macos-clang" <<END
#!/bin/sh
exec "${GDBLOOD_CLANG:-clang}" -isysroot "$finished/sdk" "\$@"
END

  # Clang passes the version in an old way, because it takes the linker for an old one of Apple's. The signature is for Intel:
  # without one from the linker Blood calls \`codesign\`, which only a Mac has.
  cat >"$work/bin/macos-ld" <<END
#!/usr/bin/env bash
arguments=()
while ((\$#)); do
  case "\$1" in
    -macosx_version_min | -macos_version_min) arguments+=(-platform_version macos "\$2" "\$2") && shift ;;
    -F/System/Library/Frameworks | -F/Library/Frameworks) ;;
    -syslibroot) shift ;;
    *) arguments+=("\$1") ;;
  esac
  shift
done
exec "$linker" -syslibroot "$finished/sdk" -adhoc_codesign "\${arguments[@]}"
END
  chmod +x "$work/bin/macos-clang" "$work/bin/macos-ld"

  for processor in arm64 x86_64; do ln -s macos-ld "$work/bin/$processor-apple-macosx$version-ld"; done
  # Two may do this at once, and both make the same.
  mv -T "$work" "$finished" 2>/dev/null || rm -rf "$work"
fi

PATH="$finished/bin:$PATH" BLOOD_CC="$finished/bin/macos-clang" exec "$@"
