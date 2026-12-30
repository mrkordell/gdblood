# shellcheck shell=bash
# For the scripts here: what a person would have to have, and we fetch. After steps.sh.
godot_zip=Godot_v4.7.2-stable_macos.universal.zip
blood_archive=blood-0.0.28-macos-arm64.tar.gz
blood_sum=67037f4b13d6e8eacfd9f320dac2a02f9f6fe393263bed06d02ba281db2d9ee1

fetch() {
  local url="$1" bits="$2" sum="$3" file="$4/${1##*/}"
  step "fetch ${file##*/}" curl -fsSL --retry 5 --retry-all-errors "$url" -o "$file"
  if ! echo "$sum  $file" | shasum -a "$bits" -c - >/dev/null; then failed "the sum of ${file##*/}" && exit 1; fi
  note "size of ${file##*/}" "$(size "$file")"
}

# Into a folder.
fetch_all() {
  mkdir -p "$1"
  fetch "https://github.com/anomalyco/blood/releases/download/v0.0.28/$blood_archive" 256 "$blood_sum" "$1"
  fetch https://raw.githubusercontent.com/anomalyco/blood/v0.0.28/tools/install/install.sh 256 \
    29e42b571c5a519500dd65a94a285d20ade25f9a953f78c935f139309b526251 "$1"
  fetch "https://github.com/godotengine/godot/releases/download/4.7.2-stable/$godot_zip" 512 \
    38aa16e5bba2083941fc5b3e54be0089bd4cc35e32415f5b9fd9a8a6a7b9818255d44532ea8ef94b5aef56c4b407c2d634fa4f657e4ebe681ebbf59b7bac69ca "$1"
  echo "$blood_sum  $blood_archive" >"$1/SHA256SUMS.txt"
}

# From that folder into another one, by Blood's own installer.
install_blood() {
  step "install Blood with its own installer" sh "$1/install.sh" --version 0.0.28 --root "$2" \
    --archive "$1/$blood_archive" --checksums "$1/SHA256SUMS.txt"
}
