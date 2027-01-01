# For the scripts that delete or replace files. They only touch what gdblood can be shown to have made.
# `own_files.blood` and the export plugin do the same for theirs, with the same words and the same list.
OWN_MARK="Written by gdblood."
OWN_LIST=".made-by-gdblood"
OWNED_LIBRARY_MARKER="GDBLOOD_OWNED_LIBRARY_V1"

# Streams a binary file in 256 KB chunks with 32-byte overlap looking for OWNED_LIBRARY_MARKER.
# Only used as a fallback when `.made-from` is missing or mismatched.
has_owned_library_marker() {
  local library="$1"
  [[ ! -L "$library" && -f "$library" ]] || return 1
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$library" "$OWNED_LIBRARY_MARKER" <<'PY'
import sys
path, marker = sys.argv[1], sys.argv[2].encode("ascii")
chunk_size = 262144
overlap = 32
tail = b""
try:
    with open(path, "rb") as f:
        while True:
            chunk = f.read(chunk_size)
            if not chunk:
                sys.exit(1)
            buf = tail + chunk
            if marker in buf:
                sys.exit(0)
            tail = buf[-overlap:] if len(buf) > overlap else buf
except OSError:
    sys.exit(1)
PY
    return $?
  fi
  LC_ALL=C grep -aFq -- "$OWNED_LIBRARY_MARKER" "$library"
}

# Whether gdblood made the library that is there, or there is none. The notes beside it have the hash of what gdblood
# wrote, and under `next` of what it was about to write, in case it was stopped then. Says why not.
is_own_library() {
  local library="$1" notes="$1.made-from" hash=""
  if [[ ! -L "$library" && ! -L "$notes" ]]; then
    if [[ -f "$library" ]]; then
      if [[ -f "$notes" ]]; then
        hash="$(hash_of_file "$library")"
        if [[ -n "$hash" ]] && tr -d '\r' <"$notes" | grep -qxE "(library|next) $hash"; then return 0; fi
      fi
      if has_owned_library_marker "$library"; then return 0; fi
    elif [[ ! -e "$library" ]] && { [[ ! -e "$notes" ]] || is_marked "$notes"; }; then
      return 0
    fi
  fi
  if is_marked "$notes"; then
    echo "$library is not the library that gdblood put there, so it stays as it is. If it was a build of this game, move it to another place and build again."
  else
    echo "$library or $(basename "$notes") is not a file of gdblood's, so it stays as it is. Name another file for the library of this game, after \`--to\` or in the \`.gdextension\` file."
  fi
  return 1
}

hash_of_file() { sha256sum <"$1" | cut -d ' ' -f 1; }

is_marked() { [[ -f "$1" && "$(head -n 1 "$1")" == *"$OWN_MARK"* ]]; } 2>/dev/null

# Marks a new folder that gdblood may delete later: list_own_files FOLDER NAME...
list_own_files() {
  local folder="$1"
  shift
  {
    echo "$OWN_MARK It deletes the files with these names, and the folder if nothing else is in it."
    echo "folder $(realpath "$folder")"
    printf 'file %s\n' "$@"
  } >"$folder/$OWN_LIST"
}

# Deletes the files that the list in the folder names, and then the folder if it is empty. The list says where the folder
# was made, so one that was copied elsewhere proves nothing.
remove_own_folder() {
  local folder="$1" list="$1/$OWN_LIST" name
  if [[ -L "$folder" || -L "$list" ]] || ! is_marked "$list" || ! tr -d '\r' <"$list" | grep -qxF -- "folder $(realpath "$folder")"; then
    echo "Nothing shows that gdblood made $folder, so it stays." >&2
    return 1
  fi
  while IFS= read -r name; do
    if [[ -n "$name" && "$name" != */* && "$name" != .. ]]; then rm -f -- "${folder:?}/${name:?}"; fi
  done < <(tr -d '\r' <"$list" | sed -n 's/^file //p')
  rm -f -- "${folder:?}/${OWN_LIST:?}"
  rmdir -- "${folder:?}" 2>/dev/null || echo "$folder has files that gdblood did not write, so it stays." >&2
}
