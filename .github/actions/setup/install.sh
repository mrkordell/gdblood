#!/usr/bin/env bash
# Installs Blood, and what else is asked for: GODOTS, TEMPLATE=true, GDB=true, LLD=true. BLOOD=newest takes the last release of Blood.
set -euo pipefail

wanted_godots="${GODOTS:-}"
wanted_blood="${BLOOD:-}"
source "$(dirname "${BASH_SOURCE[0]}")/../../toolchain.env"
gdblood="$PWD"
tools="$RUNNER_TEMP/tools"
mkdir -p "$tools"
cd "$tools"

fetch() { curl -fsSL --retry 5 --retry-all-errors "$1" -o "$2"; }

if [[ "$wanted_blood" == newest ]]; then
  release="$(gh api repos/anomalyco/blood/releases/latest)"
  BLOOD_VERSION="$(jq -r '.tag_name | ltrimstr("v")' <<<"$release")"
  BLOOD_SHA256="$(jq -r --arg name "blood-$BLOOD_VERSION-linux-x86_64.tar.gz" '.assets[] | select(.name == $name) | .digest | ltrimstr("sha256:")' <<<"$release")"
  echo "The newest Blood is $BLOOD_VERSION" | tee -a "$GITHUB_STEP_SUMMARY"
fi
fetch "https://github.com/anomalyco/blood/releases/download/v$BLOOD_VERSION/blood-$BLOOD_VERSION-linux-x86_64.tar.gz" blood.tar.gz
sha256sum -c - <<<"$BLOOD_SHA256  blood.tar.gz"
mkdir -m 0755 blood
tar -xzf blood.tar.gz -C blood
chmod -R go-w blood
echo "$tools/blood" >>"$GITHUB_PATH"

wanted_godots="${wanted_godots/newest/${GODOTS##* }}"
programs=()
for godot in $wanted_godots; do
  case "$godot" in
    *_mono) archive="Godot_v${godot}_linux_x86_64" program="Godot_v${godot}_linux_x86_64/Godot_v${godot}_linux.x86_64" ;;
    *) archive="Godot_v${godot}_linux.x86_64" program="$archive" ;;
  esac
  program="${program:-$archive}"
  fetch "https://github.com/godotengine/godot/releases/download/${godot%_mono}/$archive.zip" "$godot.zip"
  sha512sum -c - <<<"${GODOT_SHA512[$godot]}  $godot.zip"
  unzip -q "$godot.zip" -d "$godot"
  programs+=("$tools/$godot/$program")
done
if ((${#programs[@]})); then (IFS=: && echo "GODOT=${programs[*]}" >>"$GITHUB_ENV"); fi

if [[ "${TEMPLATE:-}" == true ]]; then
  # Of the last Godot that this job has.
  version="${wanted_godots##* }"
  fetch "https://github.com/godotengine/godot/releases/download/$version/Godot_v${version}_export_templates.tpz" templates.tpz
  sha512sum -c - <<<"${TEMPLATES_SHA512[$version]}  templates.tpz"
  unzip -q -j templates.tpz templates/linux_release.x86_64
  rm templates.tpz
  chmod +x linux_release.x86_64
  echo "TEMPLATE=$tools/linux_release.x86_64" >>"$GITHUB_ENV"
fi
packages=()
if [[ "${GDB:-}" == true ]]; then packages+=(gdb); fi
# Release builds use `ld.lld` to optimize at link time. It has to be as new as the newest Clang, which they take.
if [[ "${LLD:-}" == true && "$("$gdblood/scripts/lines-clang" --gdblood-linker)" != fits ]]; then
  clang="$(compgen -c clang- | sed -n 's/^clang-\([0-9]\+\)$/\1/p' | sort -n | tail -n 1)"
  packages+=("lld${clang:+-$clang}")
  if [[ -n "$clang" ]]; then echo "/usr/lib/llvm-$clang/bin" >>"$GITHUB_PATH"; fi
fi
if ((${#packages[@]})); then
  sudo apt-get update -qq
  sudo apt-get install -y -qq "${packages[@]}" >/dev/null
fi
