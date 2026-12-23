# Agent and Contributor Guide

`gdblood` is a highly experimental proof-of-concept binding connecting the Blood
language (`0.0.19`+) to Godot `4.8` via GDExtension.

## Repository map

- `workspace.blood` — Blood workspace listing `pkg/gdblood_sys`,
  `pkg/gdblood_codegen`, `pkg/gdblood`, and `examples/hello_gdblood`.
- `pkg/gdblood_sys/` — C11 dispatch shim (`gdextension_dispatch.{h,c}`),
  vendored `godot_headers/gdextension_interface.h`, `extern service GdExtensionDispatch`,
  Godot ABI enum/struct declarations, and standalone mock tests under `tests/`.
- `pkg/gdblood_codegen/` — Blood-native `extension_api.json` parser covering all
  10 top-level schema sections plus allowlisted code emitter.
- `pkg/gdblood/` — Runtime wrappers (`Gd<T>`, `InstanceSlotTable<T>`,
  `Variant` helpers, `ClassRegistration` helpers, logging) and generated files
  under `pkg/gdblood/generated/`.
- `examples/hello_gdblood/` — Runnable Godot 4.8 GDExtension defining
  `HelloSpinner` (`Node2D`) and headless verifier `godot_project/main_verifier.gd`.
- `third_party/godot/4.8-stable/` — Unmodified dumps from Godot
  `4.8.stable.official.6b1d9928d`.
- `scripts/check_invariants.py` — Automated repository invariant checker (including callback typedef parity).
- `scripts/verify.sh` — Full local verification gate script.
- `scripts/steam_linux_clang.sh` — Clang wrapper for Linux libraries that must load on older glibc (see `docs/PLATFORMS.md`).
- `docs/ARCHITECTURE.md` and `docs/CODEGEN.md` — Technical design notes.

## Rules

1. Follow `blood guide style` and `blood guide naming`; use specific file and
   function names (no `utils`, `helpers`, `common`, or `misc`).
2. Never edit files in `pkg/gdblood/generated/` by hand. Change
   `pkg/gdblood_codegen/` and re-run `blood run gdblood_codegen.main`.
3. Keep `pkg/gdblood_sys/godot_headers/gdextension_interface.h` byte-identical
   to `third_party/godot/4.8-stable/gdextension_interface.h`.
4. Do not add `std.Unsafe` to `pkg/gdblood/` or `examples/`.
5. Do not add `godot-cpp` or C++ sources.
6. Run the full verification gate before committing (`./scripts/verify.sh`):
   - `python3 scripts/check_invariants.py`
   - `clang -std=c11 -Wall -Wextra -Werror -fPIC -Ipkg/gdblood_sys -Ipkg/gdblood_sys/godot_headers -c pkg/gdblood_sys/gdextension_dispatch.c -o /tmp/gdextension_dispatch.o`
   - `clang -std=c11 -Wall -Wextra -Werror -g -fsanitize=address,undefined -Ipkg/gdblood_sys -Ipkg/gdblood_sys/godot_headers pkg/gdblood_sys/gdextension_dispatch.c pkg/gdblood_sys/tests/dispatch_mock_test.c -lm -o /tmp/gdblood_dispatch_mock_test && /tmp/gdblood_dispatch_mock_test`
   - `blood run gdblood_codegen.main -- --check third_party/godot/4.8-stable/extension_api.json pkg/gdblood/generated`
   - `blood check && blood lint && blood test`
   - `blood build hello_gdblood --emit cdylib -o examples/hello_gdblood/godot_project/bin/libhello_gdblood.so`
   - Godot 4.8 headless import & scene run (when Godot 4.8 is installed).
7. Keep GitCafe (`origin`, `git.cafe`) as the primary remote and GitHub
   (`github`, `github.com/Den1zzDev/gdblood`) as the mirror.
