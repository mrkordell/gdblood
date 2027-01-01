# Contributing to gdblood

This is a fork of [Den1zzDev/gdblood](https://github.com/Den1zzDev/gdblood). Issues and
pull requests opened here reach this fork only; open pull requests against `dev`.

Anyone is welcome to contribute: expanding codegen coverage, tightening C-ABI
dispatch checks, improving `gdblood` ergonomics, adding Godot demos, testing on
additional platforms, or improving documentation.

Blood (`0.0.30`) is a young language and `gdblood` is in active pre-1.0
development alongside it. What works today is fast, tested across Linux,
Windows, and macOS, and ready to build on — while APIs can still change before
1.0. Before designing a new feature, read the three-pillar
[North Star and four-gate Engine Primitive vs. Game Tool filter](AGENTS.md#north-star).

By participating, you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md).
Report security issues [privately](https://github.com/mrkordell/gdblood/security/advisories/new),
not in a public issue. [SECURITY.md](SECURITY.md) has the details.

## Code origin and AI disclosure

Much of the repository — both the original project's initial code and ongoing
work in this fork — has been built with AI coding agents alongside human review
and architectural direction. You can write a pull request by hand, use an LLM to
scaffold it, or have a coding agent generate the implementation. All three are
accepted.

The only requirement is honesty:

- If you used an AI assistant, LLM, or coding agent, say so in the PR
  description and mention the model, tool, or agent harness you used.
- If you wrote the code by hand without AI generation, say that instead.
- Follow `.github/pull_request_template.md` and include the origin disclosure.

## Development setup

### Requirements

- **Blood** `0.0.30`+ (with precompiled `std-store`; synchronized toolchain pins
  and the upgrade checklist live in
  [docs/PLATFORMS.md#blood-toolchain-pin](docs/PLATFORMS.md#blood-toolchain-pin))
- **Clang** 16 or newer (tested with 18.1.3)
- **Python 3** for `scripts/check_invariants.py`
- **Godot** `4.7.2-stable` (primary) and `4.8-stable` (forward-compatibility)
  (`linux.x86_64`) for running the end-to-end verification scenes (versions and
  SHA-512 sums are pinned in `.github/toolchain.env`)

### Regenerating bindings

Never hand-edit files in `pkg/gdblood/generated/`. To change them, edit
`pkg/gdblood_codegen/` and re-run codegen:

```sh
blood run gdblood_codegen.main -- third_party/godot/4.7-stable/extension_api.json pkg/gdblood/generated
```

## Checks to run before opening a PR

```sh
export GODOT=/path/to/godot-4.7:/path/to/godot-4.8
scripts/verify.sh --changed           # what your changes can affect
scripts/verify.sh                     # everything
scripts/verify.sh --list              # every part and check
scripts/verify.sh scenes -k "leak"    # one check of a part
```

A draft pull request gets what its change can affect. One that is ready for review gets what has to be right before a merge,
on Godot 4.7.2. The rest, and Godot 4.8, run at night, or at once when the change is about just that.
The page of a failed run says what failed, in which file and line, and the command that repeats it here. What takes too
long or depends on luck runs at night, against the newest Blood too: `scripts/verify.sh --nightly`.

The C# example needs a .NET build of Godot in `GODOT` and the .NET 10 SDK, starting an exported game needs `TEMPLATE`,
and Blood's values in gdb need gdb. Without them `verify.sh` says what it skipped. In CI a skipped check fails.

## Project boundaries to protect

1. **No `godot-cpp`, no C++ runtime, no game logic in C.** Keep
   `pkg/gdblood_sys/gdextension_dispatch.c` limited to thin C11 ABI
   dispatch, struct construction against `gdextension_interface.h`, staged
   buffers, and callback address forwarding.
2. **Keep `gdextension_interface.h` in sync.**
   `pkg/gdblood_sys/godot_headers/gdextension_interface.h` must stay
   byte-identical to `third_party/godot/4.7-stable/gdextension_interface.h`.
   `scripts/check_invariants.py` enforces this.
3. **No `std.Unsafe` in extension or runtime Blood code.** Keep raw memory
   reads/writes isolated inside the alignment-safe `memcpy` slot accessors in
   `pkg/gdblood_sys/gdextension_dispatch.c`.
4. **Specific file and function names.** Avoid vague catch-all names (`utils`,
   `helpers`, `common`, `misc`, `manager`). Name each file and function after
   the concrete Godot or Blood responsibility it owns.
5. **No committed build artifacts or editor caches.** Keep `.blood/`, `.gdblood/`, `.godot/`,
   `bin/`, `.so`, `.dylib`, `.dll`, and `.o` files out of git.
6. **Follow the North Star and keep toolchain pins synchronized.** New features
   should clear the four Engine Primitive vs. Game Tool gates in
   [AGENTS.md#north-star](AGENTS.md#north-star). Blood version bumps must update
   every synchronized pin file and keep `scripts/check_invariants.py` green
   ([docs/PLATFORMS.md#blood-toolchain-pin](docs/PLATFORMS.md#blood-toolchain-pin)).

## Pull request process

1. Keep each pull request focused on one feature, fix, or refactor.
2. Add or update unit tests when changing parser logic, emitters, ABI tag
   mappings, or runtime containers.
3. Use plain conventional commit titles (`feat(codegen): ...`, `fix(sys): ...`,
   `docs: ...`, `chore: ...`).
4. Fill out `.github/pull_request_template.md`, including the code origin
   disclosure and verification commands you actually ran.

## License of contributions

By submitting a pull request, patch, or other contribution, you agree that your
contribution is licensed under the [MIT License](LICENSE).
