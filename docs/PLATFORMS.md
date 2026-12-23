# Platforms

What a `gdblood` extension can ship on with Blood `0.0.19`. Everything here was built from Linux
`x86_64`, using Godot 4.7.2 and the bindings regenerated for it. Godot was not run on Windows or macOS.

| Platform | Builds | Loads and runs | Missing |
|---|---|---|---|
| Linux `x86_64` | Yes | Yes, in the editor and in an exported release build | An old-glibc sysroot for public releases, see below |
| Windows `x86_64` | Compiles and gets as far as linking | Not tried | MSVC and Windows SDK headers and libraries |
| macOS `arm64` | Yes, by cross-linking | Not tried | A Mac to run it on, signing and notarization |
| macOS `x86_64` | Yes, with `--lto full` only | Not tried | The same; every other build mode fails in Blood |

`hello_gdblood.gdextension` lists Linux only. Add an entry for another platform after Godot has
loaded the library there.

## Linux

### glibc

A plain build links against the build machine's glibc. Built on Ubuntu 24.04, the library needs
glibc 2.36, while Godot's own Linux binaries need 2.28. Steam's `sniper` runtime has 2.31 and refuses it:

```text
libc.so.6: version `GLIBC_ABI_DT_RELR' not found
```

`scripts/steam_linux_clang.sh` wraps Clang to link against an older glibc:

```sh
GDBLOOD_LINUX_SYSROOT=/path/to/sysroot BLOOD_CC="$PWD/scripts/steam_linux_clang.sh" \
  blood build hello_gdblood --emit cdylib \
  -o examples/hello_gdblood/godot_project/bin/libhello_gdblood.so
```

With a glibc 2.31 sysroot the library needs only glibc 2.16, and the exported example passes its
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

### Clang 19 and newer can corrupt float arguments

From Clang 19 on, Blood compiles Linux `x86_64` libraries with a thread-local storage mode that some
glibc versions handle wrongly: the first call on each thread into an `@export` function that takes
`f32` or `f64` directly can receive `0.0`
([anomalyco/blood#327](https://github.com/anomalyco/blood/issues/327)). It happens on Ubuntu 24.04 and
Debian 12, without an error. `HelloSpinner` is not affected because Godot passes its floats through
pointers. Build with Clang 16 to 18, or through the wrapper above, which removes the mode.

### CPU

Blood targets `x86-64-v3` by default, which needs AVX2 (Intel Haswell, AMD Zen, Steam Deck). On an
older CPU that Godot itself still supports, the game dies with an illegal instruction.
`BLOOD_CPU=x86-64-v2` matches Godot's own minimum (SSE4.2), and `BLOOD_CPU=generic` goes lower. On a
busy Ryzen 7700, a branchy simulation loop, a sort and an `f64` sum took about the same time either
way; loops that vectorize ran roughly two to five times slower.

## Windows

`blood build --target windows-x64` compiles everything and then needs, from the MSVC Build Tools and
the Windows SDK: `stdlib.h`, `string.h`, and `kernel32`, `synchronization`, `bcrypt`, `ws2_32`,
`legacy_stdio_definitions`, `msvcrt`, `ucrt`, `vcruntime` and `oldnames` `.lib`. It also needs
`lld-link`. Those Microsoft files come under Microsoft's license terms, so a Windows machine or CI
runner is the simplest place to link. Blood `0.0.19` has no Windows download: it has to be built from
source there ([anomalyco/blood#187](https://github.com/anomalyco/blood/issues/187)).

## macOS

Clang and LLD 20 on Linux produced both slices without an Apple SDK, using the macOS headers and
`libSystem.tbd` that ship with Zig 0.15.2. `llvm-lipo -create` joins them into the universal library
Godot expects. For release builds use a Mac or a macOS CI runner, where Xcode supplies the SDK and signing tools.

- `--target macos-x64` fails with `unsupported relocation with subtraction expression`
  ([anomalyco/blood#179](https://github.com/anomalyco/blood/issues/179)) unless it is built with
  `--lto full`.
- Libraries require macOS 15 by default. `MACOSX_DEPLOYMENT_TARGET=12.0` lowers the version recorded
  in the library; it has not been run on one that old.

## Hot reload

`reloadable` stays `false`. Godot refuses to reload `HelloSpinner` because `gdblood` does not set
`recreate_instance_func`. With a prototype of that callback, Godot 4.7.2 reloaded a rebuilt library 40
times in one editor session and kept a live node's properties.

Unloading is not safe once another thread has used the library. If a thread runs Blood code that
allocates and is still alive when the library is unloaded, the process crashes when that thread
exits, even after `blood_thread_leave()`. Turning `reloadable` on needs an answer to that first.
