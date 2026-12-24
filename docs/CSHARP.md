# Using a Blood extension from C#

A Godot .NET project can load a gdblood extension beside its C# code. `examples/csharp_interop`
runs everything on this page; it was tested on Godot 4.7.2 (.NET, Linux x86_64), in the editor build
and in an exported release.

## Calling Blood

Godot does not generate C# types for extension classes, so a Blood class appears as its engine base
class and its own members are reached by name:

```csharp
var keeper = (Node)ClassDB.Instantiate("ScoreKeeper").AsGodotObject();
keeper.Call("add_points", 3);
keeper.Set("label", "home");
keeper.Connect("score_changed", Callable.From((long score, string label) => Show(score, label)));
await ToSignal(keeper, "score_changed");
```

- **Keep names in a `static readonly StringName`** on busy paths. A plain string is converted on
  every call, which costs several times the call itself.
- **Mistakes do not throw.** A missing method, a wrong argument or a trap in Blood prints an error.
  A trap returns a zero of the method's type; `AsInt64()` turns the empty `Variant` of the others into `0`.
- **C# cannot inherit a Blood class.** `class Sub : ScoreKeeper` does not compile. Write a script for
  the engine base class (`KeeperScript : Node`) and attach it to the Blood node. GDScript can use
  `extends ScoreKeeper`.
- **A script's `_ready` or `_process` replaces Blood's.** Blood's version does not run, in C# or
  GDScript.
- **Attaching a C# script replaces the C# object.** References taken before `SetScript` are disposed;
  fetch the node again.

## Calling Blood without Godot

The extension is an ordinary shared library, so C# can also call its `@export` functions directly.
`BloodInterop.cs` points `[LibraryImport]` at the copy Godot has loaded. These calls work on any
thread as long as the Blood function does not use the engine. If nothing in the library needs Godot,
it does not need gdblood either.

Put these functions in files with `namespace gdblood_entry`, as `library_exports.blood` does, and list their
names in the package's `ffi` block. Blood leaves every other export out of the library without saying so;
`gdblood` stops the build instead. In a workspace with several games, each library gets the exports of all.

A Blood export that traps returns zero. Check `blood_cdylib_last_trap` when a result is zero, as
`BloodInterop.Checked` does. An `@repr(C)` struct and a C# struct with the same fields share memory,
so one call can fill a `Span<T>`; nothing checks that the two declarations match.

## What a call costs

Medians on a busy Ryzen 7 7700, rounded. Compare them with each other; do not read them as limits.

| | Editor build | Exported release |
|---|---|---|
| C# to C#, not inlined | 1 ns | 1 ns |
| C# to Blood, direct | 13 ns | 13 ns |
| C# to an engine method | 35 ns | 11 ns |
| C# to Blood through Godot, `Get` | 240 ns | 140 ns |
| C# to Blood through Godot, `Call` with two arguments | 520 ns | 230 ns |
| the same with an uncached name | 1,900 ns | 1,600 ns |
| 40 rows of 6 numbers, one direct call | 0.11 µs | 0.15 µs |
| 40 rows, one direct call per number | 6 µs | 6 µs |
| 40 rows, one Godot call returning text to parse | 35 µs | 38 µs |
| 40 rows, one Godot call per number | 130 µs | 57 µs |
| 2,000 rows, one direct call | 5 µs | 5 µs |
| 2,000 rows, one Godot call per number | 6,600 µs | 2,900 µs |

From GDScript in the editor build, a typed call of the same method took about 170 ns and an
untyped one 200 ns.

Use Godot calls for actions, properties and signals, where there are a few per frame. Hand over
tables and simulation results in one direct call.

## Running the example

Needs the .NET build of Godot and the .NET 10 SDK.

```bash
P=examples/csharp_interop/godot_project
./gdblood build csharp_interop
dotnet build $P/CSharpInterop.csproj
godot --headless --import --path $P
godot --headless --path $P                # INTEROP_PASS failures=0
godot --headless --path $P -- --bench     # the C# rows of the table
```

Exporting needs a solution file next to the project, which is why `CSharpInterop.sln` is committed.
