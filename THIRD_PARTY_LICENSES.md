# Third-party licenses

`gdblood` is MIT licensed (see [LICENSE](LICENSE)). It includes and builds
against third-party files under their own terms. This file summarizes those
licenses for redistribution.

## Godot Engine GDExtension headers and API dumps

The following files were dumped unmodified from Godot
`4.7.stable.official.5b4e0cb0f` and `4.8.stable.official.6b1d9928d`:

- `third_party/godot/4.7-stable/extension_api.json`
- `third_party/godot/4.7-stable/gdextension_interface.h`
- `third_party/godot/4.7-stable/gdextension_interface.json`
- `third_party/godot/4.8-stable/extension_api.json`
- `third_party/godot/4.8-stable/gdextension_interface.h`
- `third_party/godot/4.8-stable/gdextension_interface.json`
- `pkg/gdblood_sys/godot_headers/gdextension_interface.h` (verbatim copy of
  the 4.7 header, kept inside `pkg/gdblood_sys` to satisfy Blood's package-scoped `include_dirs` rule)

These files are distributed by the Godot Engine project under the **MIT License**:

> Copyright (c) 2014-present Godot Engine contributors (see AUTHORS.md).
> Copyright (c) 2007-2014 Juan Linietsky, Ariel Manzur.
>
> Permission is hereby granted, free of charge, to any person obtaining a copy
> of this software and associated documentation files (the "Software"), to deal
> in the Software without restriction, including without limitation the rights
> to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
> copies of the Software, and to permit persons to whom the Software is
> furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all
> copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
> IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
> FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
> AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
> LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
> OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
> SOFTWARE.

`pkg/gdblood_cli/godot_descriptions.tsv.gz` has the texts of Godot's class reference, as
`godot --dump-extension-api-with-docs` of both versions writes them, in another form. The class reference is under the same
license and copyright.

The arithmetic in `pkg/gdblood_state/plain_arithmetic.blood`, in `pkg/gdblood/utility_values.blood` and in the files of
`pkg/gdblood` whose names end in `_math.blood` (vectors, rectangles, transforms, colors and the utility functions) is
ported from Godot's `core/math` and `core/variant/variant_utility.cpp`, under the same license and copyright. So are the
decibels in `pkg/gdblood_state/c_library_maths.blood` and, in `pkg/gdblood_state/c_library_maths.c`, the answers of `asin`,
`acos`, `acosh` and `atanh` outside their range.

The hashes in `pkg/gdblood_state/godot_hash.blood` are those of Godot's `core/templates/hashfuncs.h`, `core/string/ustring.cpp`
and `core/variant/variant.cpp`, under the same license and copyright. The way that `pkg/gdblood_state/packed_surface.blood` packs a
mesh is that of `servers/rendering/rendering_server.cpp` and `core/math/vector3.cpp`, under the same license and copyright.
What `pkg/gdblood_state/godot_random.blood` makes of random numbers is as in `core/math/random_pcg.h` and
`core/math/random_pcg.cpp`, under them too.

## PCG

The generator in `pkg/gdblood_state/godot_random.blood` is PCG32 (XSH RR), as in https://github.com/imneme/pcg-cpp, which
may be used under the **MIT License**:

> Copyright (c) 2014-2017 Melissa O'Neill and PCG Project contributors
>
> Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
> documentation files (the "Software"), to deal in the Software without restriction, including without limitation the
> rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit
> persons to whom the Software is furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all copies or substantial portions of the
> Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
> WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
> COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
> OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

## Arm Optimized Routines

The power function and its tables in `pkg/gdblood_state/godot_power.blood` are ported from `math/pow.c`,
`math/pow_log_data.c` and `math/exp_data.c`, and `sinf` and `cosf` with their tables in
`pkg/gdblood_state/godot_trig.blood` are ported from `math/sinf.c`, `math/cosf.c`, `math/sincosf.h` and
`math/sincosf_data.c`, of https://github.com/ARM-software/optimized-routines, used under the **MIT License**:

> Copyright (c) 1999-2022, Arm Limited.
>
> Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
> documentation files (the "Software"), to deal in the Software without restriction, including without limitation the
> rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit
> persons to whom the Software is furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all copies or substantial portions of the
> Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
> WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
> COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
> OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

## SunPro FDLIBM (via FreeBSD msun / OpenBSD libm)

`atanf`, `atan2f`, `acosf` and the range reduction of `asinf` in `pkg/gdblood_state/godot_trig.blood` are ported from
SunPro's fdlibm (`s_atanf.c`, `e_atan2f.c`, `e_acosf.c`, `e_asinf.c`; single-precision conversions by Ian Lance Taylor,
Cygnus Support), used under Sun's permissive license:

> Copyright (C) 1993 by Sun Microsystems, Inc. All rights reserved.
>
> Developed at SunPro, a Sun Microsystems, Inc. business.
> Permission to use, copy, modify, and distribute this software is freely granted, provided that this notice is
> preserved.

## Cephes Math Library

The single-precision minimax polynomial coefficients in `asinf` in `pkg/gdblood_state/godot_trig.blood` are from the
Cephes Math Library (`asinf.c`), used under the **3-Clause BSD License**:

> Copyright (c) 1984-2000 Stephen L. Moshier
>
> Redistribution and use in source and binary forms, with or without modification, are permitted provided that the
> following conditions are met:
>
> 1. Redistributions of source code must retain the above copyright notice, this list of conditions and the following
>    disclaimer.
> 2. Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following
>    disclaimer in the documentation and/or other materials provided with the distribution.
> 3. Neither the name of the copyright holder nor the names of its contributors may be used to endorse or promote
>    products derived from this software without specific prior written permission.
>
> THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES,
> INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
> NONINFRINGEMENT. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
> SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
> SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY,
> WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
> OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

## Blood compiler and standard library

`gdblood` targets the Blood toolchain (`0.0.30`+) and links only against Blood's
standard library (`std`) when building packages or `cdylib` extensions. No
external third-party Blood packages (`pkg/*`) are currently required.

This summary is not legal advice. Review the copyright headers in
`third_party/godot/` and your installed Blood toolchain before
distributing builds.
