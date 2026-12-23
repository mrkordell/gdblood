# Contributing to gdblood

This is a fork of [Den1zzDev/gdblood](https://github.com/Den1zzDev/gdblood). Issues and
pull requests opened here reach this fork only; open pull requests against `dev`.

Anyone is welcome to contribute: expanding codegen coverage, tightening C-ABI
dispatch checks, improving `gdblood` ergonomics, adding Godot demos, testing on
additional platforms, or improving documentation.

Both Blood and `gdblood` are highly experimental, and this repository is a
proof-of-concept. Expect breaking changes before 1.0.

By participating, you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md).
Report security issues [privately](https://github.com/mrkordell/gdblood/security/advisories/new),
not in a public issue. [SECURITY.md](SECURITY.md) has the details.

## Code origin and AI disclosure

Most of the original project's initial code was written with AI assistance, and
the work added in this fork was written by AI agents (Claude). You can
write a pull request by hand, use an LLM to scaffold it, or have a coding agent
generate the implementation. All three are accepted.

The only requirement is honesty:

- If you used an AI assistant, LLM, or coding agent, say so in the PR
  description and mention the model, tool, or agent harness you used.
- If you wrote the code by hand without AI generation, say that instead.
- Follow `.github/pull_request_template.md` and include the origin disclosure.

## Development setup

### Requirements

- **Blood** `0.0.19`+ (with precompiled `std-store`)
- **Clang** 16 to 18 (tested with 18.1.3); [newer versions can corrupt float arguments](docs/PLATFORMS.md#clang-19-and-newer-can-corrupt-float-arguments)
- **Python 3** for `scripts/check_invariants.py`
- **Godot** `4.7.stable` and `4.8.stable` (`linux.x86_64`) for running the end-to-end verification scene

### Regenerating bindings

Never hand-edit files in `pkg/gdblood/generated/`. To change them, edit
`pkg/gdblood_codegen/` and re-run codegen:

```sh
blood run gdblood_codegen.main -- third_party/godot/4.7-stable/extension_api.json pkg/gdblood/generated
```

## Checks to run before opening a PR

```sh
python3 scripts/check_invariants.py
clang -std=c11 -Wall -Wextra -Werror -fPIC \
  -Ipkg/gdblood_sys \
  -Ipkg/gdblood_sys/godot_headers \
  -c pkg/gdblood_sys/gdextension_dispatch.c \
  -o /tmp/gdextension_dispatch.o

blood check
blood lint pkg/*/*.blood examples/*/*.blood
blood test --release

mkdir -p examples/hello_gdblood/godot_project/bin
# List the extension first, or Godot crashes on exit from the first headless import.
mkdir -p examples/hello_gdblood/godot_project/.godot
echo "res://hello_gdblood.gdextension" > examples/hello_gdblood/godot_project/.godot/extension_list.cfg
blood build hello_gdblood \
  --emit cdylib \
  --emit-header examples/hello_gdblood/godot_project/bin/hello_gdblood.h \
  -o examples/hello_gdblood/godot_project/bin/libhello_gdblood.so

# Repeat with a Godot 4.8 binary. The empty cache keeps this import from finding the
# editor help cache of another 4.7 build, which also crashes Godot on exit.
GODOT=/path/to/Godot_v4.7-stable_linux.x86_64
export XDG_CACHE_HOME="$(mktemp -d)"
"$GODOT" --headless --import --path examples/hello_gdblood/godot_project
"$GODOT" --headless --path examples/hello_gdblood/godot_project --quit-after 30
```

`GODOT=/path/to/godot-4.7:/path/to/godot-4.8 ./scripts/verify.sh` runs all of
this, plus the C and codegen checks against both Godot versions.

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
5. **No committed build artifacts or editor caches.** Keep `.blood/`, `.godot/`,
   `bin/`, `.so`, `.dylib`, `.dll`, and `.o` files out of git.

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
