# gdblood

[![CI](https://github.com/Den1zzDev/gdblood/actions/workflows/ci.yml/badge.svg)](https://github.com/Den1zzDev/gdblood/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

Experimental GDExtension bindings connecting the [Blood](https://github.com/anomalyco/blood) programming language to Godot `4.7`+ without `godot-cpp`.

> **Experimental proof-of-concept:** Both Blood and `gdblood` are **HIGHLY experimental**, and this project is a proof-of-concept. APIs will break, edges are rough, and nobody is putting a gun to your head not to test it yourself.

**Primary repository:** [GitCafe (`git.cafe/den1zz/gdblood`)](https://git.cafe/den1zz/gdblood) *(mirror: [GitHub (`github.com/Den1zzDev/gdblood`)](https://github.com/Den1zzDev/gdblood))*

## What it does

`gdblood` follows the same three-layer design as `godot-rust` (`gdext`), skipping `godot-cpp` and talking directly to Godot's C GDExtension interface (`gdextension_interface.h`):

- **Minimal C11 ABI dispatch + Blood `@repr(C)` ABI mirrors (`pkg/gdblood_sys`).** Resolves Godot function pointers via `get_proc_address` (validating required procs), constructs `GDExtensionClassCreationInfo6` structs against Godot's official header, mirrors Godot's core ABI structs in pure Blood (`gdextension_abi.blood`, cross-checked by both Blood `size_of`/`align_of` tests and C11 `_Static_assert`s), caches `MethodBind*` lookups and interned `StringName`s in `_Thread_local` tables, stages method/signal/generic-`ptrcall` specs with overflow and `Variant` cleanup guarantees, provides alignment-safe `memcpy` slot accessors so extension code stays free of `std.Unsafe`, and includes a standalone ASan/UBSan mock test harness (`tests/dispatch_mock_test.c`).
- **Blood-native `extension_api.json` codegen (`pkg/gdblood_codegen`).** Uses Blood's zero-copy `std.json.Cursor` to parse all 10 top-level sections of Godot 4.7's `extension_api.json` (1,036 classes, 38 builtins, 22 global enums, 41 singletons, 114 utility functions), validates `@repr(C)` struct offsets against the API dump, supports `--check` / `--classes` / `--build-config` CLI flags, and emits Blood bindings for every class of a running game (including inherited methods, checked signal connectors, transitive upcasts, `Gd<T>` bridges, singleton accessors, class enums/constants, global constants, multi-arg and static `ptrcall` methods).
- **Typed runtime layer (`pkg/gdblood`).** Provides `Gd<T>`, `InstanceSlotTable<T>`, a `Variant` enum for every Godot type, `String`/`StringName` helpers, `@derive(gdblood.Class)` / `@derive(gdblood.Signal)` with the `Members` list, `ClassRegistration` helpers, Godot logging, ABI precision check, and generated bindings in `pkg/gdblood/generated/`.
- **Runnable demo (`examples/hello_gdblood`).** Registers a custom `HelloSpinner` (`Node2D`) node in Blood with `_ready`, `_process` (driving `Node2D.set_rotation` through the generated binding), an exported `spin_speed` property, a callable `spin_burst(multiplier)` method, and a `burst_triggered(new_speed, total_bursts)` signal. A second class, `ScoreBoard`, keeps strings and a list in its state.
- **UI demo (`examples/hello_ui`).** Builds a styled panel from Blood with a button that updates a counter through a signal, a `Tween`, and a custom `Control` with `_draw`, `_gui_input` and `_get_minimum_size`. Its verifier also round-trips every `Variant` type and checks that nothing leaks.
- **Callback checks (`examples/callback_checks`).** Objects that Godot calls back while they are calling Godot, failing or being freed.

## Quick start

### Requirements

- **Blood** `0.0.19`+ (tested with `blood 0.0.19`)
- **Clang** 16+ (tested with `clang 23.1.7`)
- **Python 3** for repository invariant checks
- **Godot** `4.7` or newer (`linux.x86_64`; tested with `4.7.stable`, `4.7.2.stable` and `4.8.stable`)

### Build and verify

```sh
git clone https://git.cafe/den1zz/gdblood.git
cd gdblood

# 1. Regenerate Godot bindings using Blood codegen.
blood run gdblood_codegen.main -- third_party/godot/4.7-stable/extension_api.json pkg/gdblood/generated

# 2. Run the full verification gate (invariants, C11 dispatch + ASan/UBSan mock tests,
#    codegen --check, blood check/lint/test, example cdylib builds).
./scripts/verify.sh

# Or pass GODOT to also import the extension and run the headless verifier
# (one binary, or several separated by colons):
GODOT=/path/to/Godot_v4.7-stable_linux.x86_64:/path/to/Godot_v4.8-stable_linux.x86_64 ./scripts/verify.sh
```

Expected output from the verification scene:

```text
HelloSpinner._ready executed in Blood
GDBLOOD_VERIFY_PASS: spin_speed=10.0 bursts=1 elapsed=0.0182 rotation=0.1822
```

### Start your own extension

Copy [`starter/`](starter/) out of this repository and follow [Starting an extension](docs/GETTING_STARTED.md).

## Documentation

- [Starting an extension](docs/GETTING_STARTED.md): the starter project, finding engine methods, and building a screen
- [Architecture](docs/ARCHITECTURE.md): layer split, C11 dispatch rationale, Blood `cdylib` aliasing contracts, and instance storage
- [Extensions written only in Blood](docs/proposals/no-extension-c.md): how game classes are written, and the rules they follow
- [Using a Blood extension from C#](docs/CSHARP.md): what works, what does not, and what each call costs
- [Code Generation](docs/CODEGEN.md): `extension_api.json` schema coverage, class selection, generated files, and supported Godot versions
- [Platforms](docs/PLATFORMS.md): what works on Linux, Windows and macOS, and how to build a Linux library that loads on Steam
- [Contributing](CONTRIBUTING.md): local checks, repository boundaries, and pull request workflow
- [Security](SECURITY.md): reporting vulnerabilities and the C-ABI boundary model
- [Agent Guide](AGENTS.md): concise repository map and invariants
- [Third-Party Licenses](THIRD_PARTY_LICENSES.md): Godot headers/API dumps and toolchain licensing
- [Code of Conduct](CODE_OF_CONDUCT.md): community standards

## Current limitations

- **Methods are listed by hand:** `@derive(gdblood.Class)` and `@derive(gdblood.Signal)` cover classes, exported properties, state, and signals. Blood traits cannot call the engine, so methods and overrides are listed in a `members` function.
- **No engine calls inside `read` or `edit` closures, and 65,535 live objects per extension:** see [Extensions written only in Blood](docs/proposals/no-extension-c.md).
- **Tiny C shim still required on Blood `0.0.19`:** Unlike `godot-rust`'s pure-Rust `godot-ffi`, Blood `0.0.19` cannot call runtime-loaded function pointers inside `@export` (`@indirect` / `CFn<F>`), take C callback addresses of `@export`/`@c_fn` symbols, hold mutable global/TLS runtime tables, emit dependency `@export`s into downstream `cdylib`s, or `provide { std.Unsafe }` from plain library functions. See [Architecture](docs/ARCHITECTURE.md) for the exact breakdown.
- **One copied entry file per extension:** Because dependency `@export`s are not emitted, each extension carries a copy of `gdblood_entry.blood` with its own namespace. Extensions need no C.
- **First headless import can crash Godot:** Without a `.godot/` folder, `godot --headless --import` segfaults on exit for any GDExtension that registers an exposed class ([godotengine/godot#111645](https://github.com/godotengine/godot/issues/111645); seen on `4.7.2` and `4.8`). Write the extension's `res://` path to `.godot/extension_list.cfg` before that import, as `scripts/verify.sh` does.
- **Platform tested:** Linux `x86_64` (`float_64` single-precision ABI). Libraries for players need an extra build step, and Windows and macOS are not ready: see [Platforms](docs/PLATFORMS.md).

## Transparency about AI

Most of the initial code and documentation in this repository was written with AI assistance. The maintainer directed the architecture, target version, naming constraints, proof-of-concept milestone, and live verification, while coding agents generated the implementation and scaffolding.

Contributions are welcome whether they are written by hand, scaffolded with models, or a mix of both.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). The only rule is honesty: in your pull request description, state whether you used AI to help write the code, or if you wrote it yourself.

## License

MIT License. See [LICENSE](LICENSE), [NOTICE](NOTICE), and [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
