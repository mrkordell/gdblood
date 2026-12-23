using System;
using System.Reflection;
using System.Runtime.InteropServices;
using Godot;

/// <summary>Matches `StandingRow` in `standings.blood` field for field.</summary>
[StructLayout(LayoutKind.Sequential)]
public struct StandingRow
{
    public long TeamId;
    public double Points, Wins, Losses, Streak, Rating;
}

public sealed class BloodTrapException(string message) : Exception(message);

/// <summary>Direct calls into the Blood library that Godot has already loaded.</summary>
public static unsafe partial class BloodInterop
{
    private const string Library = "csharp_interop";

    static BloodInterop() => NativeLibrary.SetDllImportResolver(typeof(BloodInterop).Assembly, Resolve);

    private static IntPtr Resolve(string name, Assembly assembly, DllImportSearchPath? path) =>
        name == Library ? NativeLibrary.Load(LibraryPath()) : IntPtr.Zero;

    // An export places extension libraries beside the executable instead of under res://.
    private static string LibraryPath() => OS.HasFeature("editor")
        ? ProjectSettings.GlobalizePath("res://bin/libcsharp_interop.so")
        : OS.GetExecutablePath().GetBaseDir().PathJoin("libcsharp_interop.so");

    [LibraryImport(Library, EntryPoint = "gdblood_interop_add")]
    private static partial long AddRaw(long a, long b);

    [LibraryImport(Library, EntryPoint = "gdblood_interop_standing_field")]
    public static partial double StandingField(long row, long field);

    [LibraryImport(Library, EntryPoint = "gdblood_interop_fill_standings")]
    private static partial ulong FillStandingsRaw(StandingRow* rows, nuint count);

    [LibraryImport(Library, EntryPoint = "blood_cdylib_last_trap")]
    private static partial int LastTrap();

    [LibraryImport(Library, EntryPoint = "blood_last_trap_msg")]
    private static partial IntPtr LastTrapMessage();

    public static long Add(long a, long b) => Checked(AddRaw(a, b));

    /// <summary>Fills all of <paramref name="rows"/> in one call.</summary>
    public static void FillStandings(Span<StandingRow> rows)
    {
        fixed (StandingRow* first = rows) Checked((long)FillStandingsRaw(first, (nuint)rows.Length));
    }

    // A Blood export that traps returns zero, so only a zero needs the second call.
    private static long Checked(long result)
    {
        if (result == 0 && LastTrap() != 0) throw new BloodTrapException(Marshal.PtrToStringUTF8(LastTrapMessage())!);
        return result;
    }
}
