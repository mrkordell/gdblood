#!/usr/bin/env bash
# On Linux: packs what run.sh needs on a Mac. An archive of its own, because GitHub's forgets which files are programs.
#
#   scripts/macos_native/pack.sh ARCHIVE
set -euo pipefail
archive="$(realpath -m "$1")"
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
./gdblood --in examples generate
cp -r scripts/macos_check scripts/macos_native "$work"
mkdir "$work/repository"
git ls-files -z | grep -zv '^third_party/' | xargs -0 cp --parents -t "$work/repository"
for package in examples/*/gdblood_generated; do cp -r "$package" "$work/repository/$package"; done
mkdir "$work/repository/examples/.gdblood"
cp -r examples/.gdblood/engine "$work/repository/examples/.gdblood"
scripts/library_source.sh hash "$work/repository/examples" >"$work/source_hash"
tar -czf "$archive" -C "$work" .
