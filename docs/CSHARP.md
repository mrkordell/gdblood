# Using a Blood extension from C#

A Godot .NET project can load a gdblood extension beside its C# code. [`examples/csharp_interop`](https://github.com/mrkordell/gdblood/tree/main/examples/csharp_interop)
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

Such a function stands in the game's own package, next to its Godot classes, as `standings.blood` shows. List
its name in the `ffi` block of `package.blood`, beside `gdblood_*`. Blood leaves an export of any other
package out of the library; `gdblood` warns about it.

A Blood export that traps returns zero. Check `blood_cdylib_last_trap` when a result is zero, as
`BloodInterop.Checked` does. An `@repr(C)` struct and a C# struct with the same fields share memory,
so one call can fill a `Span<T>`; nothing checks that the two declarations match.

## What a call costs

From fastest to slowest:

1. A direct call of an export, as above.
2. A call through Godot, such as `Get` or `Call` with a cached `StringName`. It costs many times more.
3. The same with the name as text, which makes Godot look the name up on every call.

Use Godot calls for actions, properties and signals, where there are a few per frame. Hand over
tables and simulation results in one direct call that fills an array, not in one call for each number.

## Running the example

Needs a clone of gdblood, the .NET build of Godot and the .NET 10 SDK.

```bash
P=examples/csharp_interop/godot_project
(cd examples && ../gdblood build csharp_interop)
dotnet build $P/CSharpInterop.csproj
godot --headless --import --path $P
godot --headless --path $P                # INTEROP_PASS failures=0
godot --headless --path $P -- --bench     # times each kind of call
```

If the import ends with signal 11, the `.godot` folder was deleted after the build. `gdblood build` lists the extension in
there, and Godot can crash when it first meets one that is not listed. Run `gdblood build` again, or only the
import. [More here](RULES.md#when-godots-import-crashes).

Exporting needs a solution file next to the project, which is why `CSharpInterop.sln` is committed.
