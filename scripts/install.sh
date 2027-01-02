#!/bin/sh
# One-step macOS (arm64) and Linux (x86_64) installer for the gdblood toolchain.
# Downloads and SHA-256-verifies the gdblood release archive and pinned Blood 0.0.30
# into ~/.local/share/gdblood/tools, symlinks ~/.local/bin/gdblood and ~/.local/bin/blood,
# checks the platform C toolchain, and runs a --version smoke test.
#
# POSIX sh only (no Bashisms). Idempotent and safe to re-run.
#
# Examples:
#   curl -fsSL https://raw.githubusercontent.com/mrkordell/gdblood/dev/scripts/install.sh | sh
#   curl -fsSL https://raw.githubusercontent.com/mrkordell/gdblood/dev/scripts/install.sh | sh -s -- --version v0.2.0

set -eu

# Pinned toolchain versions and SHA-256 checksums.
# Must stay in sync with .github/toolchain.env and .github/workflows/release.yml.
BLOOD_VERSION="0.0.30"
BLOOD_LINUX_SHA256="634709a5df3dcea0b6922ad6d48c426cfe92987f1457c4a13e678ab4915cf1ab"
BLOOD_MACOS_SHA256="302e8fa1c7cdf15822870f8c4577eb7fd1f4796f06beedba6f545f2ac55007ed"
BLOOD_MACOS_INSTALLER_SHA256="aa370ee4ec5204e7c76273840e27af55ca55a72f8171f29de323aae0ad6a2a6e"

DEFAULT_RELEASE_BASE_URL="https://github.com/mrkordell/gdblood/releases"
DEFAULT_BLOOD_BASE_URL="https://github.com/anomalyco/blood/releases/download"
DEFAULT_BLOOD_INSTALLER_URL="https://raw.githubusercontent.com/anomalyco/blood/v${BLOOD_VERSION}/tools/install/install.sh"

VERSION="${GDBLOOD_VERSION:-latest}"
TOOLS_DIR="${GDBLOOD_TOOLS:-${XDG_DATA_HOME:-$HOME/.local/share}/gdblood/tools}"
BIN_DIR="${GDBLOOD_BIN_DIR:-$HOME/.local/bin}"
RELEASE_BASE_URL="${GDBLOOD_RELEASE_BASE_URL:-$DEFAULT_RELEASE_BASE_URL}"
BLOOD_BASE_URL="${GDBLOOD_BLOOD_BASE_URL:-$DEFAULT_BLOOD_BASE_URL}"
BLOOD_INSTALLER_URL="${GDBLOOD_BLOOD_INSTALLER_URL:-$DEFAULT_BLOOD_INSTALLER_URL}"
MAKE_SYMLINKS=1
INSTALL_SKILL=1
if [ "${GDBLOOD_NO_SKILL:-0}" = "1" ]; then
  INSTALL_SKILL=0
fi
CUSTOM_BLOOD_BASE=0

if [ -n "${GDBLOOD_BLOOD_BASE_URL:-}" ]; then
  CUSTOM_BLOOD_BASE=1
fi

usage() {
  cat <<'EOF'
Usage: install.sh [OPTIONS]

Install the gdblood CLI and pinned Blood 0.0.30 toolchain on macOS (arm64) or Linux (x86_64).

Options:
  --version VERSION           gdblood release tag to install (default: latest, e.g. v0.2.0)
  --tools-dir DIR             Toolchain install directory (default: ~/.local/share/gdblood/tools)
  --bin-dir DIR               Directory for gdblood/blood symlinks (default: ~/.local/bin)
  --no-symlinks               Do not create symlinks in --bin-dir
  --no-skill                  Do not install the gdblood agent skill into ~/.agents/skills/gdblood
  --release-base-url URL      Override gdblood releases base URL
  --blood-base-url URL        Override Blood releases base URL
  --blood-installer-url URL   Override Blood macOS installer URL
  -h, --help                  Show this help and exit
EOF
}

say() {
  printf '[gdblood-install] %s\n' "$1"
}

warn() {
  printf '[gdblood-install] warning: %s\n' "$1" >&2
}

die() {
  printf '[gdblood-install] error: %s\n' "$1" >&2
  exit 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --version)
      [ "$#" -ge 2 ] || die "--version requires a value"
      VERSION="$2"
      shift 2
      ;;
    --version=*)
      VERSION="${1#*=}"
      shift
      ;;
    --tools-dir)
      [ "$#" -ge 2 ] || die "--tools-dir requires a value"
      TOOLS_DIR="$2"
      shift 2
      ;;
    --tools-dir=*)
      TOOLS_DIR="${1#*=}"
      shift
      ;;
    --bin-dir)
      [ "$#" -ge 2 ] || die "--bin-dir requires a value"
      BIN_DIR="$2"
      shift 2
      ;;
    --bin-dir=*)
      BIN_DIR="${1#*=}"
      shift
      ;;
    --no-symlinks)
      MAKE_SYMLINKS=0
      shift
      ;;
    --no-skill)
      INSTALL_SKILL=0
      shift
      ;;
    --release-base-url)
      [ "$#" -ge 2 ] || die "--release-base-url requires a value"
      RELEASE_BASE_URL="$2"
      shift 2
      ;;
    --release-base-url=*)
      RELEASE_BASE_URL="${1#*=}"
      shift
      ;;
    --blood-base-url)
      [ "$#" -ge 2 ] || die "--blood-base-url requires a value"
      BLOOD_BASE_URL="$2"
      CUSTOM_BLOOD_BASE=1
      shift 2
      ;;
    --blood-base-url=*)
      BLOOD_BASE_URL="${1#*=}"
      CUSTOM_BLOOD_BASE=1
      shift
      ;;
    --blood-installer-url)
      [ "$#" -ge 2 ] || die "--blood-installer-url requires a value"
      BLOOD_INSTALLER_URL="$2"
      shift 2
      ;;
    --blood-installer-url=*)
      BLOOD_INSTALLER_URL="${1#*=}"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown option: $1 (run with --help for usage)"
      ;;
  esac
done

# Strip trailing slashes from base URLs.
RELEASE_BASE_URL="${RELEASE_BASE_URL%/}"
BLOOD_BASE_URL="${BLOOD_BASE_URL%/}"

# ---- Detect platform and required host tools ----

OS="$(uname -s)"
ARCH="$(uname -m)"

case "$OS" in
  Linux)
    case "$ARCH" in
      x86_64|amd64)
        TARGET="linux-x86_64"
        BLOOD_ARCHIVE="blood-${BLOOD_VERSION}-linux-x86_64.tar.gz"
        BLOOD_SHA256="$BLOOD_LINUX_SHA256"
        ;;
      *)
        die "unsupported Linux architecture '$ARCH' (gdblood releases support linux-x86_64)"
        ;;
    esac
    ;;
  Darwin)
    case "$ARCH" in
      arm64|aarch64)
        TARGET="macos-arm64"
        BLOOD_ARCHIVE="blood-${BLOOD_VERSION}-macos-arm64.tar.gz"
        BLOOD_SHA256="$BLOOD_MACOS_SHA256"
        ;;
      *)
        die "unsupported macOS architecture '$ARCH' (gdblood releases support macos-arm64 / Apple Silicon)"
        ;;
    esac
    ;;
  *)
    die "unsupported operating system '$OS' (use scripts/install.ps1 on Windows)"
    ;;
esac

# Allow custom Blood mirror checksum only when --blood-base-url / GDBLOOD_BLOOD_BASE_URL is explicitly overridden.
if [ -n "${GDBLOOD_BLOOD_SHA256:-}" ]; then
  if [ "$CUSTOM_BLOOD_BASE" -ne 1 ]; then
    die "GDBLOOD_BLOOD_SHA256 may only be set when --blood-base-url is overridden"
  fi
  BLOOD_SHA256="$GDBLOOD_BLOOD_SHA256"
fi

command -v curl >/dev/null 2>&1 || die "curl is required but was not found on PATH"
command -v tar >/dev/null 2>&1 || die "tar is required but was not found on PATH"

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{ print $1 }' | tr 'A-F' 'a-f'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{ print $1 }' | tr 'A-F' 'a-f'
  else
    die "neither sha256sum nor shasum was found on PATH"
  fi
}

verify_sha256() {
  file_path="$1"
  expected="$(printf '%s' "$2" | tr 'A-F' 'a-f')"
  label="$3"
  actual="$(sha256_file "$file_path")"
  if [ "$actual" != "$expected" ]; then
    die "SHA-256 mismatch for $label: expected $expected, got $actual"
  fi
}

download() {
  url="$1"
  out="$2"
  curl -fsSL --retry 5 --retry-all-errors -o "$out" "$url" || die "failed to download $url"
}

is_valid_tag() {
  case "$1" in
    *..*) return 1 ;;
  esac
  printf '%s\n' "$1" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$'
}

lookup_checksum() {
  sums_file="$1"
  asset_name="$2"
  awk -v target="$asset_name" '
    {
      sum = $1
      name = $2
      sub(/\r$/, "", name)
      if (name == target || name == "*" target) {
        print sum
        exit
      }
    }
  ' "$sums_file"
}

resolve_tag() {
  req="$1"
  if [ "$req" != "latest" ] && [ -n "$req" ]; then
    case "$req" in
      v*) tag="$req" ;;
      *) tag="v$req" ;;
    esac
    is_valid_tag "$tag" || die "invalid gdblood release version '$req' (expected e.g. v0.2.0 or latest)"
    printf '%s\n' "$tag"
    return
  fi

  say "Resolving latest gdblood release version..." >&2
  effective="$(curl -fsSL -o /dev/null -w '%{url_effective}' "${RELEASE_BASE_URL}/latest" 2>/dev/null || true)"
  case "$effective" in
    */tag/*)
      tag="${effective##*/tag/}"
      tag="${tag%%\?*}"
      tag="${tag%%#*}"
      if is_valid_tag "$tag"; then
        printf '%s\n' "$tag"
        return
      fi
      ;;
  esac

  probe_sums="$TMP_DIR/latest-SHA256SUMS.txt"
  download "${RELEASE_BASE_URL}/latest/download/SHA256SUMS.txt" "$probe_sums"
  tag="$(awk -v suffix="-${TARGET}.tar.gz" '
    length($1) == 64 && $1 ~ /^[0-9a-fA-F]+$/ {
      name = $2
      sub(/\r$/, "", name)
      sub(/^\*/, "", name)
      if (index(name, "gdblood-") == 1 && length(name) > 8 + length(suffix) &&
          substr(name, length(name) - length(suffix) + 1) == suffix) {
        print substr(name, 9, length(name) - 8 - length(suffix))
        exit
      }
    }
  ' "$probe_sums")"
  if [ -n "$tag" ] && is_valid_tag "$tag"; then
    printf '%s\n' "$tag"
    return
  fi
  die "could not determine latest gdblood release tag from $RELEASE_BASE_URL"
}

remove_tree() {
  target_path="$1"
  if [ -e "$target_path" ] || [ -L "$target_path" ]; then
    chmod -R u+w "$target_path" 2>/dev/null || true
    rm -rf "$target_path"
  fi
}

check_compiler() {
  if [ "$OS" = "Darwin" ]; then
    if /usr/bin/xcode-select -p >/dev/null 2>&1 && [ -x /usr/bin/clang ]; then
      clang_line="$(/usr/bin/clang --version | head -n 1)"
      say "C compiler: $clang_line"
    else
      warn "Apple Command Line Tools are not installed. Compiling games requires them: run 'xcode-select --install'."
    fi
  else
    clang_cmd=""
    if command -v clang >/dev/null 2>&1; then
      clang_cmd="clang"
    else
      for ver in 22 21 20 19 18 17 16; do
        if command -v "clang-$ver" >/dev/null 2>&1; then
          clang_cmd="clang-$ver"
          break
        fi
      done
    fi
    if [ -n "$clang_cmd" ]; then
      clang_line="$("$clang_cmd" --version | head -n 1)"
      say "C compiler: $clang_line"
      if ! command -v ld.lld >/dev/null 2>&1 && ! command -v lld >/dev/null 2>&1; then
        say "Tip: install 'lld' (matching your Clang version) for faster release builds."
      fi
    else
      warn "Clang 16+ was not found on PATH. Compiling games requires Clang (and lld/binutils, e.g. 'sudo apt install clang lld binutils')."
    fi
  fi
}

# ---- Stage installation inside $TOOLS_DIR for atomic same-filesystem swaps ----

mkdir -p "$TOOLS_DIR"
TOOLS_DIR="$(CDPATH='' cd -- "$TOOLS_DIR" && pwd)"
TMP_DIR="$(mktemp -d "$TOOLS_DIR/.install-tmp.XXXXXX")"

cleanup() {
  remove_tree "$TMP_DIR"
}
trap cleanup EXIT INT TERM

DOWNLOADS_DIR="$TMP_DIR/downloads"
mkdir -p "$DOWNLOADS_DIR"

check_compiler

TAG="$(resolve_tag "$VERSION")"
say "Installing gdblood $TAG + Blood $BLOOD_VERSION ($TARGET) into $TOOLS_DIR"

# ---- 1. Download and verify gdblood release archive ----

GDBLOOD_ASSET="gdblood-${TAG}-${TARGET}.tar.gz"
SUMS_FILE="$DOWNLOADS_DIR/SHA256SUMS.txt"
GDBLOOD_ARCHIVE="$DOWNLOADS_DIR/$GDBLOOD_ASSET"

say "Downloading SHA256SUMS.txt for $TAG..."
download "${RELEASE_BASE_URL}/download/${TAG}/SHA256SUMS.txt" "$SUMS_FILE"
GDBLOOD_EXPECTED_SHA="$(lookup_checksum "$SUMS_FILE" "$GDBLOOD_ASSET")"
if [ -z "$GDBLOOD_EXPECTED_SHA" ] || ! printf '%s\n' "$GDBLOOD_EXPECTED_SHA" | grep -Eq '^[0-9a-fA-F]{64}$'; then
  die "could not find valid SHA-256 entry for $GDBLOOD_ASSET in SHA256SUMS.txt"
fi

say "Downloading $GDBLOOD_ASSET..."
download "${RELEASE_BASE_URL}/download/${TAG}/${GDBLOOD_ASSET}" "$GDBLOOD_ARCHIVE"
verify_sha256 "$GDBLOOD_ARCHIVE" "$GDBLOOD_EXPECTED_SHA" "$GDBLOOD_ASSET"
say "Verified $GDBLOOD_ASSET SHA-256."

GDBLOOD_EXTRACT="$TMP_DIR/gdblood-extract"
mkdir -p "$GDBLOOD_EXTRACT"
tar -xzf "$GDBLOOD_ARCHIVE" -C "$GDBLOOD_EXTRACT"

GDBLOOD_SRC="$GDBLOOD_EXTRACT/gdblood-${TAG}-${TARGET}"
if [ ! -f "$GDBLOOD_SRC/gdblood" ]; then
  if [ -f "$GDBLOOD_EXTRACT/gdblood" ]; then
    GDBLOOD_SRC="$GDBLOOD_EXTRACT"
  else
    die "unexpected archive layout in $GDBLOOD_ASSET: gdblood binary not found"
  fi
fi
chmod +x "$GDBLOOD_SRC/gdblood"

# ---- 2. Download, verify, and unpack pinned Blood 0.0.30 ----

BLOOD_DIR="$TOOLS_DIR/blood"
BLOOD_MARKER="$BLOOD_DIR/.gdblood-installed"
BLOOD_MARKER_VALUE="blood-${BLOOD_VERSION}-${BLOOD_SHA256}"

blood_ready=0
if [ -f "$BLOOD_MARKER" ] && { [ -x "$BLOOD_DIR/bin/blood" ] || [ -x "$BLOOD_DIR/blood" ]; }; then
  if [ "$(cat "$BLOOD_MARKER")" = "$BLOOD_MARKER_VALUE" ]; then
    blood_ready=1
  fi
fi

if [ "$blood_ready" -eq 1 ]; then
  say "Blood $BLOOD_VERSION is already installed and verified; skipping download."
else
  BLOOD_FILE="$DOWNLOADS_DIR/$BLOOD_ARCHIVE"
  say "Downloading $BLOOD_ARCHIVE..."
  download "${BLOOD_BASE_URL}/v${BLOOD_VERSION}/${BLOOD_ARCHIVE}" "$BLOOD_FILE"
  verify_sha256 "$BLOOD_FILE" "$BLOOD_SHA256" "$BLOOD_ARCHIVE"
  say "Verified $BLOOD_ARCHIVE SHA-256."

  BLOOD_STAGE="$TMP_DIR/blood-stage"
  mkdir -m 0755 -p "$BLOOD_STAGE"
  if [ "$OS" = "Darwin" ]; then
    say "Installing Blood $BLOOD_VERSION for macOS using Blood's verified installer..."
    BLOOD_INSTALLER="$DOWNLOADS_DIR/blood-install.sh"
    download "$BLOOD_INSTALLER_URL" "$BLOOD_INSTALLER"
    if [ "$CUSTOM_BLOOD_BASE" -eq 0 ] || [ -z "${GDBLOOD_BLOOD_INSTALLER_SHA256:-}" ]; then
      verify_sha256 "$BLOOD_INSTALLER" "$BLOOD_MACOS_INSTALLER_SHA256" "blood install.sh"
    else
      verify_sha256 "$BLOOD_INSTALLER" "$GDBLOOD_BLOOD_INSTALLER_SHA256" "blood install.sh"
    fi
    printf '%s  %s\n' "$BLOOD_SHA256" "$BLOOD_ARCHIVE" >"$DOWNLOADS_DIR/blood-SHA256SUMS.txt"
    sh "$BLOOD_INSTALLER" --version "$BLOOD_VERSION" --root "$BLOOD_STAGE" \
      --archive "$BLOOD_FILE" --checksums "$DOWNLOADS_DIR/blood-SHA256SUMS.txt"
  else
    say "Unpacking $BLOOD_ARCHIVE..."
    tar -xzf "$BLOOD_FILE" -C "$BLOOD_STAGE"
  fi
  chmod -R go-w "$BLOOD_STAGE" 2>/dev/null || true

  if [ ! -x "$BLOOD_STAGE/bin/blood" ] && [ ! -x "$BLOOD_STAGE/blood" ]; then
    die "blood executable not found after unpacking $BLOOD_ARCHIVE"
  fi

  printf '%s\n' "$BLOOD_MARKER_VALUE" >"$BLOOD_STAGE/.gdblood-installed"
  if [ -e "$BLOOD_DIR" ] || [ -L "$BLOOD_DIR" ]; then
    chmod -R u+w "$BLOOD_DIR" 2>/dev/null || true
    mv "$BLOOD_DIR" "$TMP_DIR/blood-old"
  fi
  mv "$BLOOD_STAGE" "$BLOOD_DIR"
  remove_tree "$TMP_DIR/blood-old"
fi

if [ -x "$BLOOD_DIR/bin/blood" ]; then
  BLOOD_BIN="$BLOOD_DIR/bin/blood"
else
  BLOOD_BIN="$BLOOD_DIR/blood"
fi

# ---- 3. Install gdblood binary, addon, and metadata atomically ----

say "Installing gdblood $TAG into $TOOLS_DIR..."
cp "$GDBLOOD_SRC/gdblood" "$TOOLS_DIR/.gdblood.new"
chmod +x "$TOOLS_DIR/.gdblood.new"
mv -f "$TOOLS_DIR/.gdblood.new" "$TOOLS_DIR/gdblood"

for doc in LICENSE NOTICE THIRD_PARTY_LICENSES.md VERSION; do
  if [ -f "$GDBLOOD_SRC/$doc" ]; then
    cp "$GDBLOOD_SRC/$doc" "$TOOLS_DIR/$doc"
  fi
done

if [ -d "$GDBLOOD_SRC/addons" ]; then
  cp -R "$GDBLOOD_SRC/addons" "$TMP_DIR/addons-stage"
  if [ -e "$TOOLS_DIR/addons" ] || [ -L "$TOOLS_DIR/addons" ]; then
    mv "$TOOLS_DIR/addons" "$TMP_DIR/addons-old"
  fi
  mv "$TMP_DIR/addons-stage" "$TOOLS_DIR/addons"
  remove_tree "$TMP_DIR/addons-old"
fi

if [ -d "$GDBLOOD_SRC/skills" ]; then
  cp -R "$GDBLOOD_SRC/skills" "$TMP_DIR/skills-stage"
  if [ -e "$TOOLS_DIR/skills" ] || [ -L "$TOOLS_DIR/skills" ]; then
    mv "$TOOLS_DIR/skills" "$TMP_DIR/skills-old"
  fi
  mv "$TMP_DIR/skills-stage" "$TOOLS_DIR/skills"
  remove_tree "$TMP_DIR/skills-old"
fi

if [ "$INSTALL_SKILL" -eq 1 ] && [ -f "$TOOLS_DIR/skills/gdblood/SKILL.md" ] && [ -n "${HOME:-}" ]; then
  install_skill_dir() {
    dst="$1"
    parent="$(dirname "$dst")"
    mkdir -p "$parent"
    stage="$parent/.gdblood-skill-stage-$$"
    old="$parent/.gdblood-skill-old-$$"
    remove_tree "$stage"
    remove_tree "$old"
    if ! cp -R "$TOOLS_DIR/skills/gdblood" "$stage"; then
      remove_tree "$stage"
      return 1
    fi
    if [ -L "$dst" ]; then
      rm -f "$dst"
    fi
    if [ -e "$dst" ]; then
      if ! mv "$dst" "$old"; then
        remove_tree "$stage"
        return 1
      fi
      if ! mv "$stage" "$dst"; then
        mv "$old" "$dst" 2>/dev/null || true
        remove_tree "$stage"
        return 1
      fi
      remove_tree "$old"
    else
      if ! mv "$stage" "$dst"; then
        remove_tree "$stage"
        return 1
      fi
    fi
  }
  install_skill_dir "$HOME/.agents/skills/gdblood"
  say "Installed gdblood agent skill into $HOME/.agents/skills/gdblood"
  if [ -d "$HOME/.claude" ]; then
    install_skill_dir "$HOME/.claude/skills/gdblood"
    say "Installed gdblood agent skill into $HOME/.claude/skills/gdblood"
  fi
fi

# ---- 4. Create symlinks in ~/.local/bin (and macOS Godot plugin cache path) ----

if [ "$MAKE_SYMLINKS" -eq 1 ]; then
  mkdir -p "$BIN_DIR"
  ln -sfn "$TOOLS_DIR/gdblood" "$BIN_DIR/gdblood"
  ln -sfn "$BLOOD_BIN" "$BIN_DIR/blood"
  say "Symlinked $BIN_DIR/gdblood and $BIN_DIR/blood"
fi

if [ "$OS" = "Darwin" ]; then
  MACOS_CACHE_TOOLS="$HOME/Library/Caches/gdblood/tools"
  if [ "$TOOLS_DIR" != "$MACOS_CACHE_TOOLS" ]; then
    if [ -L "$MACOS_CACHE_TOOLS" ] || [ ! -e "$MACOS_CACHE_TOOLS" ]; then
      mkdir -p "$HOME/Library/Caches/gdblood"
      ln -sfn "$TOOLS_DIR" "$MACOS_CACHE_TOOLS"
      say "Linked $MACOS_CACHE_TOOLS -> $TOOLS_DIR for Godot's editor plugin"
    else
      warn "$MACOS_CACHE_TOOLS already exists as a directory; set GDBLOOD_TOOLS=$TOOLS_DIR or remove it so Godot's editor plugin uses this install."
    fi
  fi
fi

# ---- 5. Smoke-test installed binaries ----

say "Running smoke tests..."
if [ "$MAKE_SYMLINKS" -eq 1 ]; then
  SMOKE_GDBLOOD="$BIN_DIR/gdblood"
  SMOKE_BLOOD="$BIN_DIR/blood"
else
  SMOKE_GDBLOOD="$TOOLS_DIR/gdblood"
  SMOKE_BLOOD="$BLOOD_BIN"
fi

# Releases before v0.2.0 do not support --version; fall back to --help.
if gdblood_ver="$("$SMOKE_GDBLOOD" --version 2>/dev/null)"; then
  printf '%s\n' "$gdblood_ver"
else
  gdblood_help="$("$SMOKE_GDBLOOD" --help)" || die "smoke test failed: $SMOKE_GDBLOOD --help"
  printf '%s\n' "$gdblood_help" | grep -q "Usage: gdblood" || die "smoke test failed: unexpected $SMOKE_GDBLOOD --help output"
  printf 'gdblood %s (verified via --help)\n' "$TAG"
fi
"$SMOKE_BLOOD" --version || die "smoke test failed: $SMOKE_BLOOD --version"

printf '\n'
say "gdblood $TAG toolchain is ready in $TOOLS_DIR"

if [ "$MAKE_SYMLINKS" -eq 1 ]; then
  case ":${PATH:-}:" in
    *":${BIN_DIR}:"*)
      active_blood="$(command -v blood 2>/dev/null || true)"
      if [ -n "$active_blood" ] && [ "$active_blood" != "$BIN_DIR/blood" ] && [ "$active_blood" != "$BLOOD_BIN" ]; then
        warn "another 'blood' precedes $BIN_DIR on PATH ($active_blood). Put $BIN_DIR earlier in PATH (or set BLOOD=$BIN_DIR/blood) to use Blood $BLOOD_VERSION by default."
      fi
      active_gdblood="$(command -v gdblood 2>/dev/null || true)"
      if [ -n "$active_gdblood" ] && [ "$active_gdblood" != "$BIN_DIR/gdblood" ] && [ "$active_gdblood" != "$TOOLS_DIR/gdblood" ]; then
        warn "another 'gdblood' precedes $BIN_DIR on PATH ($active_gdblood). Put $BIN_DIR earlier in PATH to use gdblood $TAG by default."
      fi
      ;;
    *)
      printf '\n'
      warn "$BIN_DIR is not on your PATH."
      if [ "$OS" = "Darwin" ]; then
        printf "Add this line to ~/.zshrc and restart your shell:\n  export PATH=\"%s:\$PATH\"\n" "$BIN_DIR"
      else
        printf "Add this line to ~/.bashrc or ~/.profile and restart your shell:\n  export PATH=\"%s:\$PATH\"\n" "$BIN_DIR"
      fi
      active_blood="$(command -v blood 2>/dev/null || true)"
      if [ -n "$active_blood" ] && [ "$active_blood" != "$BIN_DIR/blood" ] && [ "$active_blood" != "$BLOOD_BIN" ]; then
        warn "note: another 'blood' is currently on PATH at $active_blood; putting $BIN_DIR first in PATH will select Blood $BLOOD_VERSION."
      fi
      ;;
  esac
fi

printf '\nNext steps:\n'
printf '  1. Create a new Godot + Blood game (no git clone needed):\n'
printf '       gdblood new my-game\n'
printf '  2. Or add Blood to an existing Godot project:\n'
printf '       gdblood add path/to/project\n'
printf '  3. Or open any gdblood project in Godot 4.7+ and press Play.\n'
