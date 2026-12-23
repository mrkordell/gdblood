# Security Policy

## Supported versions

Both Blood (`0.0.19`) and `gdblood` (`0.1.0`) are **highly experimental,
pre-1.0 proof-of-concept** software. Do not rely on `gdblood` in
security-sensitive production builds. Fixes land on `dev` only; older
snapshots do not receive backports.

## Reporting a vulnerability

If you discover a security vulnerability in `gdblood` (for example, memory
safety issues, buffer/bounds bugs, or ABI confusion across the GDExtension
boundary), keep the details out of public issues and pull requests:

1. Open a [bug report](https://github.com/mrkordell/gdblood/issues/new?template=bug_report.yml)
   that says only that you have a security problem to report. Write "withheld"
   in the other required fields.
2. The maintainer of this fork will answer there and arrange a private way to
   send the details.
3. Then send a clear description, reproduction steps, the affected package or
   file, and a minimal proof of concept where possible.
4. Allow time for review and a coordinated fix before public disclosure.

If the original project has the same problem, please tell its maintainer too,
as [its security policy](https://github.com/Den1zzDev/gdblood/blob/main/SECURITY.md)
describes. This fork cannot fix it there.

## Security model

### C-ABI boundary (`pkg/gdblood_sys`)

- `pkg/gdblood_sys/gdextension_dispatch.c` compiles with
  `-std=c11 -Wall -Wextra -Werror -fPIC` directly against Godot's official
  `gdextension_interface.h` so `GDExtensionClassCreationInfo6`,
  `GDExtensionClassMethodInfo`, and `GDExtensionPropertyInfo` match the
  engine's ABI layout.
- Staged registration and signal-emission buffers are fixed-size and
  bounds-checked against `GDBLOOD_MAX_STAGED_ARGS` (`16`).
- String copies into staged buffers are bounded and always NUL-terminated.
- Instance slot accessors (`gdblood_sys_slot_{read,write}_{ptr,f64,i64,u8}`)
  use `memcpy` to avoid unaligned accesses and undefined behavior.
- Extension Blood code (`examples/hello_gdblood/`) and `pkg/gdblood/` avoid
  `std.Unsafe` (enforced by `scripts/check_invariants.py`).

### Blood `cdylib` boundary contracts

- Linker version scripts in `blood build --emit cdylib` hide all non-`@export`
  symbols so internal runtime symbols do not collide with the host engine or
  other extensions.
- Non-optional pointer parameters on `@export` functions are checked by Blood's
  entry wrappers for non-null and non-aliasing invariants; nullable Godot
  callback parameters are omitted or replaced with a non-null sentinel pointer
  in the C forwarder before entering Blood.

### Current gaps and caveats

- Per-instance raw byte buffers (`gdblood_sys_mem_alloc`) rely on the extension
  keeping field byte offsets synchronized between `load_state`/`store_state`
  and `INSTANCE_BUFFER_BYTES`.
- Blood's cryptographic, TLS, and pre-alpha compiler runtime components are
  explicitly unaudited upstream; treat the entire toolchain as experimental.
- Calling into Blood from foreign Godot worker threads requires wrapping entry
  with `blood_thread_enter` / `blood_thread_leave` (not yet exercised by
  `examples/hello_gdblood`).
- Traps across the C boundary should be checked via `blood_cdylib_last_trap` /
  `blood_last_trap_code` / `blood_last_trap_msg`; Blood traps do not unwind
  through C++.
