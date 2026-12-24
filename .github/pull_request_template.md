## Summary

Briefly describe what this change does and why it is needed.

## Changes

-

## Code origin disclosure

Please check one:
- [ ] This code was written by hand without AI code generation.
- [ ] This code was generated or written with AI assistance (e.g. Claude, ChatGPT, Gemini, Copilot).
  - Tool/Model used:

## Verification

- [ ] `python3 scripts/check_invariants.py` passes
- [ ] `clang -std=c11 -Wall -Wextra -Werror -fPIC -Ipkg/gdblood_sys -Ipkg/gdblood_sys/godot_headers -c pkg/gdblood_sys/gdextension_dispatch.c -o /tmp/gdextension_dispatch.o` passes
- [ ] `./gdblood lists hello_ui && blood check && blood lint pkg/gdblood{,_sys,_codegen}/*.blood examples/*/*.blood && blood test --release` passes
- [ ] `./gdblood build hello_gdblood` succeeds
- [ ] Headless import & `main_verifier.gd` pass on Godot 4.7 and 4.8 (if runtime/ABI/example changed)
