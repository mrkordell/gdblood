#!/usr/bin/env bash
# Puts the Blood code of a commit into a folder, for `gdblood game compare --with COMMIT`. It only reads Git's data: the
# author's files and Git's index stay as they are.
#
#   commit_source.sh name WORKSPACE COMMIT             print the hash, how many commits HEAD is ahead, and the subject
#   commit_source.sh write WORKSPACE COMMIT FOLDER     FOLDER is an empty one
set -euo pipefail
export LC_ALL=C

cd "$2"
commit="$(git rev-parse --verify --quiet --end-of-options "$3^{commit}")" || exit 3
if [[ "$1" == name ]]; then
  git merge-base --is-ancestor "$commit" HEAD && ahead="$(git rev-list --count "$commit..HEAD")" || ahead=-1
  printf '%s %s %s\n' "$commit" "$ahead" "$(git log -1 --format=%s "$commit")"
  exit
fi

# The packages, and of Godot's projects what says that there is one and which extension it loads.
paths=(workspace.blood)
while IFS= read -r member; do
  if git cat-file -e "$commit:./$member" 2>/dev/null; then paths+=("$member"); fi
done < <(git show "$commit:./workspace.blood" | sed 's|//.*||' | { grep -o '"[^"]*"' || true; } | tr -d '"' | sed 's|/\*\**$||' | { grep -v '^\.gdblood/' || true; })
while IFS= read -r file; do paths+=("$file"); done < <(git ls-tree -r --name-only "$commit" | { grep -E '(^|/)project\.godot$|\.gdextension$' || true; })
git archive "$commit" -- "${paths[@]}" | tar -x -C "$4"
