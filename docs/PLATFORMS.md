# Platforms

What a `gdblood` extension can build and run on, with Blood `0.0.30` and Godot 4.7.2. Native builds, 5-package debug &
release headless Godot 4.7.2 runs (`installer-test.yml`), and Play in the editor run natively on Linux `x86_64`, Windows
`x86_64` (headless, with `llvm-mingw`), and macOS 15 `arm64` (headless and Metal window, with Apple's Command Line
Tools, Apple Clang 17+). The Linux-cross-compiled examples (`windows.yml`, `macos.yml`) last ran on Blood `0.0.26`.

| Platform | Builds | Loads and runs | Missing |
|---|---|---|---|
| Linux `x86_64` | Yes (debug, `--for-debugger`, and release with embedded source-line tables) | Yes, in the editor and in an exported release build (Godot 4.7.2 & 4.8.0, Blood `0.0.30`) | An old-glibc sysroot for public releases, see below |
| Windows `x86_64` | Yes, natively with `llvm-mingw` (no Bash/VS; 5-package debug & release) and from Linux (`--target windows-x86_64`) | Play in the headless editor, native 5-package debug & release `.dll` headless Godot 4.7.2 runs (Blood `0.0.30`), and cross-compiled release examples | Native GUI window, full exported `.exe`/`.pck` CI test, and source-line backtrace tables |
| macOS `arm64` | Yes, natively with Apple's Command Line Tools (Apple Clang 17+; 5-package debug & release, ad-hoc signed) and from Linux (`--target macos-arm64`, Clang 18+) | Play in the editor (headless & Metal window), native 5-package debug & release `.dylib` headless Godot 4.7.2 runs (Blood `0.0.30`), signed Mach-O export verification, and cross-compiled examples | Automated exported `.app` CI test, Developer ID signing & notarization, and source-line backtrace tables |
| macOS `x86_64` | Yes, on Linux (`--target macos-x86_64`) | `hello_gdblood` as a release build, in Rosetta (Blood `0.0.26`) | Native builds and an Intel Mac |

## One-step toolchain installer

Games do **not** need to commit `.dll`, `.dylib`, or `.so` binaries to git (`godot/bin/` is gitignored by default in
new projects). Just like Godot .NET or Rust `gdext` projects, each developer installs the local toolchain once and
lets Godot's editor plugin build natively on Play. If `gdblood`, Blood, or the platform C compiler is missing or out of
date when opening a project or pressing Play, Godot opens the **Set up GDBlood** dialog with a live checklist,
one-click **Install Now**, and **Check Again & Build** (detecting the fresh install immediately without restarting
Godot). While the GUI editor probes the toolchain and compiles the initial extension on Windows, macOS, or Linux, a
first-launch progress banner in the editor toolbar displays the active step, elapsed time, log tail, and a Cancel button.

The installers fetch and SHA-256-verify the latest release archive from GitHub Releases together with the pinned Blood
`0.0.30` toolchain (and `llvm-mingw` on Windows), put them where Godot's editor plugin searches automatically, and run a
`--version` smoke test. Both scripts are idempotent and safe to re-run.

**Windows 10/11 (PowerShell, x64 — zero Bash, zero Visual Studio):**

```powershell
irm https://raw.githubusercontent.com/mrkordell/gdblood/dev/scripts/install.ps1 | iex
```

- Installs `gdblood.exe`, `gdblood-clang.exe`, Blood `0.0.30` (with restored `std-store` proof timestamps), and
  `llvm-mingw` into `%LOCALAPPDATA%\gdblood\tools` (or `-ToolsDir` / `GDBLOOD_TOOLS`).
- Adds the tools and Blood directories to User `PATH` without duplicates (pass `-NoPath` or `GDBLOOD_NO_PATH=1` to skip).
- Pin a release with `.\scripts\install.ps1 -Version v0.8.3` (or `$env:GDBLOOD_VERSION = 'v0.8.3'`).

**macOS (`arm64`) and Linux (`x86_64`) (POSIX `sh`):**

```sh
curl -fsSL https://raw.githubusercontent.com/mrkordell/gdblood/dev/scripts/install.sh | sh
```

- Installs `gdblood` and Blood `0.0.30` into `~/.local/share/gdblood/tools` (or `--tools-dir` / `GDBLOOD_TOOLS`), and
  symlinks `~/.local/bin/gdblood` and `~/.local/bin/blood` (or `--bin-dir`; pass `--no-symlinks` to skip).
- On macOS, links `~/Library/Caches/gdblood/tools` to the tools directory so Godot's editor plugin finds `gdblood` with
  no extra environment variables, and checks for Apple's Command Line Tools (`xcode-select --install`, Apple Clang 17+
  required on `arm64`).
- On Linux, checks for Clang 16+ (`x86_64`) or Clang 18+ (`arm64`) and mentions `lld` when absent.
- Pin a release with `| sh -s -- --version v0.8.3` (or `GDBLOOD_VERSION=v0.8.3`).

`hello_gdblood.gdextension` lists Linux only. Add an entry for another platform after Godot has
loaded the library there.

## Debug and release builds

`gdblood build`, `run` and `watch` make a debug build, which is also what the editor loads. In it every error names your
line and all the functions that led there. An exported game gets a release build, which the [export](#exporting) makes. The
starter names a file for each in its `.gdextension` file, after `linux.debug` and `linux.release`. For a debugger there is
`gdblood build --for-debugger`, a build without any optimization; [Stopping at a line](GETTING_STARTED.md#stopping-at-a-line)
says more.

All three find the same mistakes: an overflow, an index that is not there or an object that is gone ends the call in each of
them. They also compute the same, to the last bit of a float. What differs is the time, here on one computer, in microseconds:

| | For a debugger | Debug | Release |
|---|---|---|---|
| GDScript calls a method that adds two numbers | 0.67 | 0.44 | 0.31 |
| 100,000 steps of arithmetic | 347 | 225 | 231 |
| Small functions called for each of 500 rows | 80 | 27 | 18 |
| One `edit` that changes 500 rows | 10 | 6.0 | 4.6 |
| 10,000 numbers handed to GDScript | 37 | 9.5 | 8.7 |

So most code takes at most 1.6 times as long in a debug build as in the exported game, and a loop over a large packed array up to
three times. Before you change a design because something is slow, measure it with `--release`, which any of the three
commands takes.

After a change of one line, a debug build takes hardly longer than one for a debugger. The first build in a folder compiles
everything, which can take minutes for a large game, and is about twice as much work as for a debugger. `gdblood check --quick`
and `gdblood test` need no library and do not wait for it. A debug build is three to four times as large as a release build.

Which one ran, the library says itself, whatever its file is called and whatever was asked for: `run` has it print "gdblood: debug
build", `check` and `play` name it in their answer, with `--json` as `build`, and `game run` behind each time. However the game is
started, its log says when somebody has put a release build where the `.gdextension` file names one for debug, or the other way
round. `--release` puts one there too, which gets no such line.

**Install `lld` too**, for faster release builds: with it Blood also optimizes across the parts that it compiles one by one. It has to be of
Clang's version or newer, and Ubuntu's packages `clang` and `lld` match. Without it, or with an older one, a release build works as well and
says that it runs slower than it could. How much depends on the game: a rule with many small functions gained a tenth. The build takes a few
seconds longer. `BLOOD_LTO=off` does without on purpose.

Lines need Linux with glibc. A debug build looks them up with `addr2line` (binutils) or `llvm-symbolizer`; the first error
at each place starts that program, which stops the game for a moment.

A release build names your lines too, on any player's machine: `gdblood build` puts a table of them into the library,
for which it needs `objdump`, `addr2line` and `strip` (binutils). Without them it says so, and errors name only the class and
method. The table is about 3 KB for a small game, and what comes with it makes the library 65 KB larger. It has the paths
from your workspace's folder and the names of your functions, and nothing about your computer. So that every engine call keeps its
own line, equal calls are not joined, which makes your code 1 to 4 % larger. If the compiler joins some all the same, the error
names the class with "line unknown". The backtrace can leave out a function whose last step is the call that leads to the
error: the compiler lets the called function take its place.

A script can read all this from a [`Logger`](https://docs.godotengine.org/en/stable/classes/class_logger.html):
`_log_error` gets the file and line, and among its `script_backtraces` one whose `get_language_name()` is `Blood`.

## Exporting

Export from Godot's window or with `--export-release`. The plugin `gdblood` builds the library of
the exported game by itself, and Godot waits for that. On the command line, run `gdblood build` first. If something is wrong, the export fails, shows why, and on the
command line ends with exit code 1. Do not use what a failed export wrote: Godot leaves a program or a pack
that looks finished.

- **If the export got another library than the one built for it**, it fails too, and that library or the zip with it is
  renamed to end in `.wrong`. On macOS, codesigned single-arch and universal `.dylib` binaries pass this check via
  canonical unsigned Mach-O hashing (ignoring `LC_CODE_SIGNATURE` and `__LINKEDIT` signing changes while still rejecting
  any code, data, symbol, or other load-command mutations).
- **If the source has changed since Godot was opened**, the export fails too, because the editor still runs the older library:
  choose Project > Reload Current Project, which builds, and export again. Godot converts the scenes for an export with the classes of the editor's
  library, and drops the value of a field that one does not have, without a word.
- **Every build deletes a library for exports that its source has outrun**, so that no old one is shipped. The next export
  makes a new one.
- **If `.godot` is a link**, gdblood deletes nothing behind it. After a change to your code the export then asks you to
  delete `.godot/exported` yourself.
- **Two exports at once** need two target folders.
- **A game from before this plugin** gets it from `gdblood upgrade`. Every build reminds you until then, and makes the library
  for exports too if there is an `export_presets.cfg`.
- **To export without Blood installed**, run `gdblood build --exports` where it is, for example on a build server. Copy
  both libraries, the editor's and the release one, and the files beside them that end in `.made-from`. If your source is
  the one they were made from, the game is exported. In a fresh clone
  without Blood also run this in the Godot project, or Godot [crashes](RULES.md#when-godots-import-crashes) after the export:
  `mkdir -p .godot && echo res://my_game.gdextension >.godot/extension_list.cfg`
- **A library without `.made-from`:** exports without Blood installed still require `.made-from` to prove the binary
  matches the current source hash. For local rebuilds and Play (for example after pulling a prebuilt `gdblood` library via
  `git pull` without its `.made-from`), every `gdblood`-compiled library embeds a `GDBLOOD_OWNED_LIBRARY_V1` ownership
  marker so `gdblood` recognizes and replaces `gdblood`-built binaries cleanly instead of stopping on a `.made-from`
  mismatch, while still refusing to overwrite unknown third-party libraries.
- **A library for players' machines**, built with `--exports` and `BLOOD_CC` as [below](#glibc), is exported as long as
  the source has not changed. After that the export fails until you build it that way again, or start Godot with the same
  variables. To go back to a plain one, delete it and its `.made-from`.
- **For another platform than this one**, the library has to be there with its `.made-from`, or the export fails.
- **Editor plugin scripts are stripped automatically on export** by the gdblood export plugin (while keeping
  `addons/gdblood/runtime/playtest_pins.gd` in debug and `playtest` exports for native F9 playtest pins, and stripping
  it too in pure release exports). Do **not** set `exclude_filter="addons/gdblood/*"` in `export_presets.cfg`, or Godot
  will drop `runtime/playtest_pins.gd` before the export plugin runs and silently disable playtest pins.
- **Godot started from a desktop icon** may not have Blood on its PATH. gdblood then takes the Blood it used last.
- **If the program ends with signal 11** after the export failed over a missing library, that is Godot before 4.8. The
  library named in the message is the cause, whichever extension it belongs to.

## CI: playable builds on push

Add `.github/workflows/playable-builds.yml` to your game repository to build and upload playable Windows, macOS, and
Linux artifacts on every push or pull request. It installs `gdblood` + Blood `0.0.30` via the one-step installers,
compiles the native extension on each runner, exports with Godot 4.7.2, and uploads the resulting artifacts.

Prerequisites in your game repository:

- Configure export presets named `"Linux"`, `"Windows Desktop"`, and `"macOS"` in `godot/export_presets.cfg`.
- Do **not** add `addons/gdblood/*` to `exclude_filter` on your export presets — the gdblood export plugin already
  excludes editor-only plugin scripts automatically while keeping `addons/gdblood/runtime/playtest_pins.gd` in debug and
  `playtest` exports.
- For macOS Apple Silicon exports, enable `textures/vram_compression/import_etc2_astc=true` under `[rendering]` in
  `godot/project.godot`.

```yaml
name: Playable Builds

on:
  push:
    branches: [main]
  pull_request:

env:
  GDBLOOD_VERSION: v0.8.3
  GODOT_VERSION: 4.7.2-stable

jobs:
  check:
    name: Quick code & test check
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Install gdblood + Blood
        run: curl -fsSL "https://raw.githubusercontent.com/mrkordell/gdblood/${GDBLOOD_VERSION}/scripts/install.sh" | sh -s -- --version "${GDBLOOD_VERSION}"
      - name: Check types and unit tests
        run: |
          export PATH="$HOME/.local/bin:$PATH"
          gdblood check --quick

  build:
    name: Export (${{ matrix.name }})
    needs: check
    strategy:
      fail-fast: false
      matrix:
        include:
          - name: linux
            os: ubuntu-latest
            preset: Linux
            out: dist/linux/game.x86_64
          - name: windows
            os: windows-latest
            preset: Windows Desktop
            out: dist/windows/game.exe
          - name: macos
            os: macos-15
            preset: macOS
            out: dist/macos/game.zip
    runs-on: ${{ matrix.os }}
    steps:
      - uses: actions/checkout@v4

      - name: Install gdblood + Blood (Unix)
        if: runner.os != 'Windows'
        run: |
          curl -fsSL "https://raw.githubusercontent.com/mrkordell/gdblood/${GDBLOOD_VERSION}/scripts/install.sh" | sh -s -- --version "${GDBLOOD_VERSION}"
          echo "$HOME/.local/bin" >> "$GITHUB_PATH"

      - name: Install gdblood + Blood + llvm-mingw (Windows)
        if: runner.os == 'Windows'
        shell: pwsh
        run: |
          $env:GDBLOOD_VERSION = "${{ env.GDBLOOD_VERSION }}"
          irm "https://raw.githubusercontent.com/mrkordell/gdblood/${{ env.GDBLOOD_VERSION }}/scripts/install.ps1" | iex
          $tools = Join-Path $env:LOCALAPPDATA "gdblood\tools"
          Add-Content -Path $env:GITHUB_PATH -Value $tools
          Add-Content -Path $env:GITHUB_PATH -Value (Join-Path $tools "blood\bin")

      - name: Install Godot and export templates
        uses: chickensoft-games/setup-godot@v2
        with:
          version: ${{ env.GODOT_VERSION }}
          include-templates: true

      - name: Build release extension
        run: gdblood build --exports

      - name: Import and export playable build
        shell: bash
        run: |
          mkdir -p "$(dirname "${{ matrix.out }}")"
          godot --headless --path godot --import
          godot --headless --path godot --export-release "${{ matrix.preset }}" "../${{ matrix.out }}"

      - name: Upload playable artifact
        uses: actions/upload-artifact@v4
        with:
          name: playable-${{ matrix.name }}
          path: dist/${{ matrix.name }}
```

For fast Linux-hosted cross-compile checks (without waiting for Windows or macOS runners), set `GDBLOOD_LLVM_MINGW`
and `GDBLOOD_ZIG` and run `gdblood check --quick --targets linux,macos,windows` (or `gdblood check --targets all` to
check every target configured in `.gdextension`; cross artifacts stay isolated in `.gdblood/cross/<target>/`, and
missing SDKs fail honestly with exit code `2`).

## Linux

### glibc

A plain build links against the build machine's glibc. Built on Ubuntu 24.04, the library needs
glibc 2.38, while Godot's own Linux binaries need 2.28. Steam's `sniper` runtime has 2.31 and refuses it:

```text
libc.so.6: version `GLIBC_ABI_DT_RELR' not found
```

`steam_linux_clang.sh` wraps Clang to link against an older glibc. In the folder of your game:

```sh
GDBLOOD_LINUX_SYSROOT=/path/to/sysroot BLOOD_CC="$PWD/gdblood/scripts/steam_linux_clang.sh" \
  gdblood/gdblood build --exports
```

With a glibc 2.31 sysroot the library needs only glibc 2.17, and the exported example passes its
verifier inside the `sniper` container.

For the sysroot, unpack `com.valvesoftware.SteamRuntime.Sdk-amd64,i386-sniper-sysroot.tar.gz` (1.2 GB)
from [Valve's sniper releases](https://repo.steampowered.com/steamrt-images-sniper/snapshots/latest-container-runtime-public-beta/).
Its absolute links would lead back to the build machine's own libraries, so make them relative:

```sh
sysroot=/path/to/sysroot
find "$sysroot/lib64" "$sysroot/usr/lib/x86_64-linux-gnu" -lname '/*' | while IFS= read -r link; do
  ln -sfn "$(realpath -ms --relative-to="$(dirname "$link")" "$sysroot$(readlink "$link")")" "$link"
done
```

### CPU

Blood targets `x86-64-v3` by default, which needs AVX2 (Intel Haswell, AMD Zen, Steam Deck). On an
older CPU that Godot itself still supports, the game dies with an illegal instruction.
`BLOOD_CPU=x86-64-v2` matches Godot's own minimum (SSE4.2), and `BLOOD_CPU=generic` goes lower. Loops
that work on many numbers at once become slower.

### Priority of threads

The threads that Blood starts in a game run at nice 10, so that they do not make frames late. This is only so on Linux with
glibc. If the system refuses, and on Windows and macOS, they have the priority of any other thread, and nothing says so.

## Windows

Blood compiles for Windows on Linux, but links with the libraries of Visual Studio and the Windows SDK, which come under
Microsoft's license terms. `gdblood build --target windows-x86_64` (alias `windows-x64`) links with
[llvm-mingw](https://github.com/mstorsjo/llvm-mingw) directly in pure Blood — no Bash wrapper script needed — and writes
the matching `.dll` and `.made-from` hash files for every `windows.*` entry in your `.gdextension` file:

```sh
# Unpack the Linux `ucrt` release of llvm-mingw, then in your game folder:
# Tested release: llvm-mingw-20261215-ucrt-ubuntu-22.04-x86_64.tar.xz
# SHA-256: 7f4e94c4c3a22644d55d161c15c3c0cb4aae2373a83af87e460bb8c0af7058be
GDBLOOD_LLVM_MINGW=/path/to/llvm-mingw gdblood build --target windows-x86_64

# Release only, or write to a custom path before adding windows.* to .gdextension:
GDBLOOD_LLVM_MINGW=/path/to/llvm-mingw gdblood build --target windows-x86_64 --release
GDBLOOD_LLVM_MINGW=/path/to/llvm-mingw gdblood build --target windows-x64 --to godot/bin/my_game.dll
```

You can also build every target listed in `.gdextension` in one command with `gdblood build --target all`. `gdblood build --target`
is self-contained — a game's vendored `gdblood/` copy does not need any repository-only helper scripts (in a full gdblood
checkout, `scripts/windows_from_linux_clang.sh` also exists for calling `blood build` by hand).

By its list of imports the library needs only what Windows 10 and 11 come with, but it has not run on one that has nothing
else. One linked with Visual Studio's libraries also needs `VCRUNTIME140.dll`, which players may not have ([anomalyco/blood#1470](https://github.com/anomalyco/blood/issues/1470)). A little code of MinGW-w64
gets into the library, so put its license notice (`COPYING.MinGW-w64-runtime.txt`) beside your game's others.

In the gdblood repository itself, `scripts/windows_check/` builds two of the examples and a small program that loads libraries
without Godot, and `.github/workflows/windows.yml` runs them on Windows Server. `gdblood build`, Play in the editor and the
export plugin make libraries for the system that they run on. On Windows they need `gdblood.exe`, Blood, `gdblood-clang.exe`
and `llvm-mingw` (`llvm-mingw-20261215-ucrt-x86_64.zip`, SHA-256
`3a8a99a53ba23f48e8f9c41214e3170a97aeb1b0b7d9dd2eb4e2c514669a2797`) in one folder, `%LOCALAPPDATA%\gdblood\tools` or that in
`GDBLOOD_TOOLS`. Install all four in one step with PowerShell:

```powershell
irm https://raw.githubusercontent.com/mrkordell/gdblood/dev/scripts/install.ps1 | iex
```

In the gdblood repository, `.github/workflows/installer-test.yml` verifies `install.ps1` end to end under PowerShell 5.1
and 7, builds `starter/my_game` and a 5-package multi-class game (cold + warm incremental debug, plus release) with zero
prebuilt binaries or Visual Studio environment variables, verifies DLL exports and zero MSVC runtime imports, and loads
and executes both the debug and release 5-package DLLs inside headless Godot 4.7.2 (`check_big_game.gd`).
`scripts/windows_native/` exercises the same layout in CI and `.github/workflows/windows-play.yml` presses Play there.
Before the first import, write the list of extensions as `gdblood build` does, or
[Godot may crash](RULES.md#when-godots-import-crashes): `mkdir -p .godot && echo res://my_game.gdextension >.godot/extension_list.cfg`

What is different there:

- An error names the function and the line where it happened, which Blood writes itself, but not the functions that led there. An
  error in an engine call names only the class and the method.
- A crash leaves no note of what Blood was doing. A function that calls itself without end is one: it fills the stack and ends
  the game, as on Linux.
- Nothing is reloaded, and the library stays in memory until the game ends.

## macOS

Linux builds libraries for macOS without a Mac and without Apple's SDK. Unpack Zig 0.15.2 (only its macOS headers and
`libSystem.tbd` are used — nothing of Zig is executed), install Clang and `lld` (`ld64.lld`), and run `gdblood build --target`:

```sh
GDBLOOD_ZIG=/path/to/zig-x86_64-linux-0.15.2 gdblood build --target macos-arm64
GDBLOOD_ZIG=/path/to/zig-x86_64-linux-0.15.2 gdblood build --target macos-x86_64 --release
```

Pass `--debug` for a debug build, `--to FILE` to write a single `.dylib` without editing `.gdextension`, or `--target all`
to build every platform listed in `.gdextension` (each library gets its matching `.made-from` file automatically). `lipo -create`
on a Mac can also join `macos-arm64` and `macos-x86_64` into a universal library. `gdblood build --target` is self-contained
and needs none of the gdblood repository's standalone scripts (a full gdblood checkout also has `scripts/macos_from_linux.sh`
for invoking `blood build` directly).

On a Mac (`arm64`), `gdblood build`, Play in the editor, and the export plugin build natively with only Apple's Command Line
Tools (Apple Clang 17+) — no Homebrew, Xcode, or Bash required. Install `gdblood` and Blood `0.0.30` in one step:

```sh
curl -fsSL https://raw.githubusercontent.com/mrkordell/gdblood/dev/scripts/install.sh | sh
```

The installer places `gdblood` and Blood in `~/.local/share/gdblood/tools`, symlinks `~/.local/bin/gdblood` and
`~/.local/bin/blood`, and links `~/Library/Caches/gdblood/tools` (the editor plugin's default search path, overridable
with `GDBLOOD_TOOLS`). When Apple's Command Line Tools are missing, Play offers an
**Install them** link that starts `xcode-select --install`, waits until the tools appear, and builds automatically. Pressing Esc
cancels a running build and terminates its compiler process group. In the gdblood repository, `.github/workflows/installer-test.yml` verifies `install.sh` end to end on Apple Silicon
(`macos-15`), builds `starter/my_game` and a 5-package multi-class game (cold + warm incremental debug, plus release),
verifies `arm64`, strict ad-hoc code signing, `_gdblood_library_init` export, and zero Homebrew/`/usr/local` links, and
loads and executes both the debug and release 5-package `.dylib`s inside headless Godot 4.7.2 (`check_big_game.gd`).
`.github/workflows/mac-play.yml` and `scripts/macos_native/` verify Play in the editor (both headless and in a Metal
window, as a non-admin user with only Apple's Command Line Tools).

- **Exporting for Apple Silicon needs ETC2/ASTC enabled in `project.godot`:** set
  `textures/vram_compression/import_etc2_astc=true` under `[rendering]` (Godot's macOS export checks this even if your
  project has no compressed textures).

- **It needs macOS 15**, the only one where it has run. `MACOSX_DEPLOYMENT_TARGET=14.4` is the lowest that Blood takes, because
  its threads use functions that came with 14.4. It ignores a lower number without a word and takes 15.
- **It has the signature that Apple's processors ask for**, but nobody's name in it. The official Godot loads such libraries:
  it has the entitlement for libraries of others.
- **A project that somebody downloads as a zip with a browser is in quarantine.** What macOS then does with the library has not
  been tried. `xattr -dr com.apple.quarantine path/to/project` ends the quarantine. Files from `git clone` or `curl` have
  none. For players, sign and notarize the exported app.
- **Errors say less.** An error in your code still names its line. The calls that led there are missing, and so is the line of a
  call that gdblood refuses. Threads keep their normal priority, nothing in the
  game's log explains a crash, and live reload and changed `.tres` files are off.

The workflow `macOS` builds the examples from Linux and tries them on a Mac of GitHub's; `macOS, Play in the editor` builds and
runs natively on macOS 15 `arm64`.

## Releases

Tagged releases (`v*.*.*`, built by `.github/workflows/release.yml` with Blood `0.0.30`) publish four archives and a checksum
file:

| File | Contents |
|---|---|
| `gdblood-v<version>-linux-x86_64.tar.gz` | Release `gdblood` CLI binary (built on Ubuntu 24.04; needs glibc 2.38+ and `x86-64-v3`), `addons/gdblood/` with `blood_host.gdextension` and `addons/gdblood/bin/libblood_host.linux.x86_64.so`, `LICENSE`, `NOTICE`, `THIRD_PARTY_LICENSES.md`, and `VERSION` |
| `gdblood-v<version>-windows-x64.zip` | Release `gdblood.exe` and `gdblood-clang.exe` (linked with `llvm-mingw` UCRT, no Visual Studio runtime), `addons/gdblood/` with `blood_host.gdextension` and `addons/gdblood/bin/libblood_host.windows.x86_64.dll`, licenses (and `COPYING.MinGW-w64-runtime.txt` when present in `llvm-mingw`), and `VERSION` |
| `gdblood-v<version>-macos-arm64.tar.gz` | Ad-hoc-signed `arm64` release `gdblood` CLI binary (built on macOS 15 with Apple Clang `/usr/bin/clang`, no Homebrew or `/usr/local` links), `addons/gdblood/` with `blood_host.gdextension` and `addons/gdblood/bin/libblood_host.macos.arm64.dylib`, licenses, and `VERSION` |
| `gdblood-addon-v<version>.zip` | Pure GDScript editor plugin (`addons/gdblood/`), licenses, and `VERSION`, with no compiled binaries (for dropping into a Godot project or the Godot Asset Library) |
| `SHA256SUMS.txt` | SHA-256 checksums for all four archives |

These archives do not bundle Blood `0.0.30`, `llvm-mingw`, or Apple's Command Line Tools; use the
[one-step toolchain installer](#one-step-toolchain-installer) (`scripts/install.ps1` on Windows, `scripts/install.sh` on
macOS/Linux) to fetch and verify both gdblood and its pinned dependencies automatically. macOS binaries are ad-hoc
signed, not notarized; if downloaded with a browser, remove quarantine with `xattr -dr com.apple.quarantine` before
running them.

Verify a downloaded archive against `SHA256SUMS.txt`:

```sh
# Linux
sha256sum -c --ignore-missing SHA256SUMS.txt

# macOS
shasum -a 256 -c --ignore-missing SHA256SUMS.txt
```

On Windows PowerShell, compare `(Get-FileHash gdblood-v<version>-windows-x64.zip -Algorithm SHA256).Hash` against the matching
line in `SHA256SUMS.txt`.

## Blood toolchain pin

`gdblood` pins a single Blood release across CI, release builds, the editor plugin, and both one-step installers, with
`.github/toolchain.env` and `.github/workflows/release.yml` as the canonical sources. `gdblood` manifests use Blood
`0.0.29`+ (pinned `0.0.30`) target-filtered `Ffi { links: [Link { target: ..., ... }] }` blocks while continuing to accept legacy
`Ffi { common/linux/macos/windows: Link { ... } }` blocks without clobbering user `ffi:` blocks during `check`,
`generate`, `build`, or `upgrade`, and repository invariants check every package's `@export` and `extern service` C
symbols against its `package.blood` `ffi.symbols` allowlist (including `test_deps`).

### Blood upgrade & idiom adoption checklist

Every Blood release upgrade (`0.0.30` -> `0.0.31`, ...) follows two mandatory passes: **1. Compatibility & pin bump**
so nothing breaks, and **2. Idiom & stdlib adoption** so `gdblood` stays idiomatic and benefits from new Blood
features instead of carrying old workarounds forward.

#### 1. Compatibility & pin bump

Update all synchronized pin files together:

1. `.github/toolchain.env` — `BLOOD_VERSION` and Linux `BLOOD_SHA256`.
2. `.github/workflows/release.yml` — `BLOOD_VERSION`, `BLOOD_WINDOWS_SHA256`, `BLOOD_MACOS_SHA256`, and
   `BLOOD_MACOS_INSTALLER_SHA256`.
3. `.github/workflows/installer-test.yml` — expected Blood version assertions in Windows and macOS E2E steps.
4. `pkg/gdblood_cli/library_source.blood` — `WANTED_BLOOD` (read by `doctor`, `upgrade`, `version`, and the Godot editor
   plugin), plus `pkg/gdblood_cli/without_launcher_tests.blood` (`is_newer` test case).
5. `scripts/library_source.sh` — `BLOOD_VERSION`.
6. `starter/godot/addons/gdblood/source_hash.gd` (`FALLBACK_WANTED_BLOOD`) and
   `starter/godot/addons/gdblood/setup_dialog.gd` (fallback `wanted_blood`).
7. `scripts/install.sh` — `BLOOD_VERSION`, `BLOOD_LINUX_SHA256`, `BLOOD_MACOS_SHA256`, and
   `BLOOD_MACOS_INSTALLER_SHA256` (keeping `chmod -R go-w` on unpacked toolchains).
8. `scripts/install.ps1` — `$BloodVersion` and `$BloodWindowsSha256`.
9. `scripts/windows_native/build_on_pc.ps1` and `scripts/windows_native/play_on_pc.ps1` — Blood Windows archive URL,
   installer URL/SHA-256, and archive SHA-256.
10. `scripts/macos_native/downloads.sh` — `blood_archive`, `blood_sum`, download URLs, installer SHA-256, and `--version`.
11. `benchmarks/workspace.blood` — `toolchain`.

Then run the compatibility verification gate:

- Run `python3 scripts/check_invariants.py` — confirms every synchronized pin file agrees on version and SHA-256s and
  that all `@export` and `extern service` C symbols remain declared in `ffi.symbols`.
- Run `blood rewrite --to <NEW> --from <OLD>` across the root workspace and `pkg/gdblood_cli`, and with `--in <pkg>`
  on game workspaces (bare `blood rewrite` refuses `.gdblood/` hidden directories).
- Run `gdblood new` in a temp directory and verify `blood lint` reports **0 findings** (catching new lints on generated
  engine/game files).
- Run `scripts/verify.sh repository c blood blood-command` plus `reload` (verifying `live_reload` and `Frozen<T>` across
  any `hot_state_abi` / `hot_box_tag` bump) and `stress-tsan`.

#### 2. Idiom & stdlib adoption pass

After the pin bump is green, audit the new Blood release notes, `api-diff.txt`, and `blood guide` for features that
simplify `gdblood`, tighten compile-time guarantees, or speed up workflows:

- **Language & type-system idioms:** adopt new attributes/syntax (e.g., `@sealed` traits/services/handles, updated
  closure and slice syntax, visibility rules) in `pkg/gdblood*`, `pkg/gdblood_cli`, and emitted `gdblood_generated/`
  code while keeping user-code parsers compatible with older syntax where helpful.
- **Manifest & CLI improvements:** adopt new manifest formats (e.g., `Ffi.links`) and compiler/store-head wins (e.g.,
  scoped `blood check` / `blood test` / `edit_check` via `packages_of(game)`).
- **New `blood lint` rules:** clean up new advice/warnings across `pkg/gdblood*`, `pkg/gdblood_cli`, and generated code,
  and re-check stale compiler workaround comments tied to older Blood versions.
- **Standard library additions:** wire useful new `std.*` collections and services (e.g., `std.OrderedMap`,
  `std.BTreeMap`, `std.Log.Sim`) into `gdblood_state` derives/comparisons, docs, and `skills/gdblood/`.
- **Docs & agent skill sync:** update `README.md`, `docs/GETTING_STARTED.md`, `docs/PLATFORMS.md`, `docs/COMPARISON.md`,
  `AGENTS.md`, and `skills/gdblood/` (leaving historical benchmark prose honest about the Blood version measured).

## Reloading in the editor

This is experimental and off by default. The main reason: a script that calls scene objects from a thread of its
own can crash the editor during a reload.

Set `reloadable = true` in the `.gdextension` file, and the Godot editor takes a new build when its
window gets the focus back. Open scenes stay open, and their objects keep their state. This works on
Linux only. `gdblood watch --build-only` makes the builds.

[`examples/live_reload`](https://github.com/mrkordell/gdblood/tree/main/examples/live_reload) runs 100 reloads in one editor on Godot 4.7.2 and 4.8.0. Two builds with
different fields, methods, signals and classes take turns, each time while four threads are in a method of an
open object, and a timer, a tween and drawing go on calling it.

What crosses to the new build, by field name:

- Numbers, text, engine values, engine objects, Blood objects, and options, lists, maps, sets, tuples,
  short arrays, structs and enums of those. Resources stay alive.
- Exported fields, which Godot restores itself. One that nobody changed takes the new default.
- A new field starts from its default. A field that was removed or renamed, or has another type now, is
  dropped with a warning in the log.
- A type may contain itself, as in `children: Vec<Branch>` in a `Branch`. Godot takes no value that is nested over
  100 deep, which is 50 levels of such a tree, and 33 if the children are in a `Map` or an `Option<Vec<..>>`. An error names the
  field that loses what is deeper. In a generic type, as in `inner: Vec<Nest<T>>` in a `Nest<T>`, such a field starts
  from its default, with a warning. A type that contains itself cannot hold objects, and the build says so.

Nothing is added to scene files.

What to know before turning it on:

- **A class that you removed or renamed leaves a stand-in in the editor.** Its objects, also those that Undo or the
  clipboard holds, keep their type, their exported values and their connections, so saving a scene loses nothing. The
  log names the class. When a later build has the class again, the objects are whole again.
- **The editor has to start again after a class extends another engine class.** Godot does not let an object change that.
  The old build goes on, and an error names the class. The same goes for a `@tool` class that is gone and had a
  `_get_property_list`: only its code knew those values. And the same for a `@tool` class with a field that held such an
  object, as `Vec<Thing>` did before you renamed `Thing`: the error names each field that would lose it.
- **A field that is gone from a class without `@tool`** keeps its values in the open objects until the editor closes, hidden
  from the inspector, and scenes still save them. A warning names the class and the field, so that you can rename instead.
- A class with exported fields that gets `@tool` while the editor runs needs Project > Reload Current Project. Until then the
  old build goes on, because Godot would not give the open objects their values back.
- **Rename a class with `gdblood rename Old New`**, which changes your scenes too. Godot keeps an object whose class it does
  not know, and a field that holds one, but it drops a list or dictionary of them as it opens the scene. That is so for the
  classes of every extension. An exported field has the same trouble: `gdblood rename Hero.health Hero.life`. If you
  renamed either by hand, each build names the scenes that still have the old name, and the same command changes the rest.
  For a class, do not count on that warning: gdblood only knows its old name from earlier builds in the same folder, so a
  fresh clone does not warn. `gdblood rename` is the way to rename.
- **Values without a field.** Each build looks through the text scenes and resources for values that your class has no
  field for, or a field of another type, such as `hp = 8` where `hp` is a `str` now. Godot drops them without a word,
  so the build warns with the file and the line. Where something else may take the value, it prints a note that says
  what: a script on the node (if some script of the game declares that variable, it says nothing), a `_set` or
  `_get_property_list` of yours, or an engine class that makes up properties while it runs, such as `TileMap` or
  `SoftBody3D`. A field that gdblood remembers from an earlier build is a warning there too. Binary files are only
  searched for names that it remembers.
- **If `rename` is interrupted,** builds stop until the same command has finished it. It keeps what you have changed since,
  and follows the Godot project if you have moved it inside the workspace.
- A field with `node: "Panel/Bar"` keeps its node, and a new one is filled right after the reload. If you change the path
  of a field, its old node stays until the scene is opened again.
- `_ready` does not run again. A class that has to set something up again can do so in its `_notification`,
  on `Object.NOTIFICATION_EXTENSION_RELOADED`.
- **A tool script that calls scene objects from a thread of its own can crash the editor during a reload.**
  Godot 4.7 and 4.8 look the method up while the class is being replaced. Under constant calls from four
  threads the editor crashed there 3 times in about 800 reloads. Code that is already running in a method is safe: it finishes in the
  old build.
- An `edit` that runs on another thread gets a second to end. After that the object keeps the state from
  before it, and the log says so. An `edit_in_place` that takes longer loses the state.
- Godot also reloads its tool scripts, which ends a function of theirs that waits in `await`.
- Old builds stay in memory until the editor closes, because unmapping code that another thread may be
  running would crash. That is about 1 MB for a small extension, and more with many open objects. After 200
  builds the log asks for a restart.
- If the new library does not load, the old one keeps running and the log says why.
- Replace the library by renaming a file over it, as `gdblood build` and `mv` do. Copying onto the file
  changes code that is running and can crash the editor, whether or not it reloads.

On Windows and macOS `gdblood` leaves this off, because nobody has tried it there.

## Playing without a screen

`gdblood play` (`start`, `run`, `stop`, and interactive commands) talks to `godot_tools/play_server.gd` over loopback TCP
(`127.0.0.1` on an ephemeral port, authenticated with a per-session token) and supervises the game natively inside `gdblood`
with zero Bash scripts or Unix domain sockets across Linux, Windows, and macOS. On Linux, non-headless sessions start Xvfb
for offscreen screenshots (`--headless` needs no display server); on Windows and macOS, non-headless sessions open a native
window and `--headless` opens none. `gdblood docs` and `gdblood --version` need nothing of the kind.

`setpriv` (`tied_to_us` in `waiting.blood`) ends what a command has started when somebody ends the command on Linux. Elsewhere
`kill` and `kill -9` leave the game of `gdblood run` running. `gdblood check` and `gdblood play` use `godot_tools/hang_watch.gd`:
on Linux it reads `/proc` to detect a hang and triggers a signal so Godot prints the hung stack; on Windows and macOS it watches
wall-clock progress and ends a hung process directly without a shell.

## A running game

Godot never reloads an extension in a running game, so `gdblood watch` starts the game again whenever the library has
changed. On Linux the game takes changed `.tres` files while it runs, if `gdblood watch` started it. Other games, such as
the ones you ship, contain the code for it but never use it.

A changed comment starts nothing if the code after it stays on its lines. Otherwise the game does start again, because
errors name the lines. With `--release` every change of the source starts it again, even one of a comment, because a release
library names the source it was built from.

**To tune numbers while the game runs, [put them in a resource](GETTING_STARTED.md#tuning-numbers-while-the-game-runs).**

When a `.tres` file changes, a resource that the game has loaded from it gets the values that differ from what the file
said when it was loaded, in place, and sends `changed`. So do the resources written inside the file. Whatever holds them
sees the change, and values that the game has set itself stay unless the file has a new one. The game starts again if

- the file, or a resource inside it, has another class or script now, or a resource inside it is gone or new in a list;
- the resource is, or was, local to its scene, because each scene has a copy;
- the game has loaded the file and let go of the resource, because code can have made copies.

**Nobody can know what code has copied out of a resource**, with `duplicate()` or by reading a value once. That stays as
it was, and `watch` says so each time. Listen to `changed`, or read the resource when you need it.

A file has to stay the same for a moment and end with a line break, as Godot writes it. Until then, and while Godot
cannot read it, `watch` says that the game does not take it. If the game loads a file while it is half written, it
gets the rest once the file is whole, or starts again if the file changed just as the game loaded it. Scenes and
scripts are not read again.