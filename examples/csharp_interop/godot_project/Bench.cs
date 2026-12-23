using System;
using System.Diagnostics;
using System.Globalization;
using System.Linq;
using System.Runtime.CompilerServices;
using Godot;

/// <summary>Cost of crossing the C#/Blood boundary. Run with `-- --bench`.</summary>
public static class Bench
{
    private const int Trials = 41;
    private static double _sink;

    [MethodImpl(MethodImplOptions.NoInlining)] private static long Add(long a, long b) => a + b;

    [MethodImpl(MethodImplOptions.NoInlining)]
    private static StandingRow Row(long row) => new() { TeamId = row, Points = row * 3.0, Wins = row + 1.0, Losses = 40.0 - row, Streak = row * 0.5, Rating = 1500.0 + row };

    [MethodImpl(MethodImplOptions.NoInlining)]
    private static double Field(long row, long f) { var r = Row(row); return f switch { 0 => r.TeamId, 1 => r.Points, 2 => r.Wins, 3 => r.Losses, 4 => r.Streak, _ => r.Rating }; }

    private static double Sum(Span<StandingRow> rows)
    {
        double s = 0; foreach (ref var r in rows) s += r.TeamId + r.Points + r.Wins + r.Losses + r.Streak + r.Rating; return s;
    }

    private static (double Median, double Min, double P90) Time(int iterations, Action<int> body)
    {
        body(Math.Max(iterations / 4, 1)); System.Threading.Thread.Sleep(150); body(Math.Max(iterations / 4, 1));
        var t = new double[Trials];
        for (int i = 0; i < Trials; i++) { long s = Stopwatch.GetTimestamp(); body(iterations); t[i] = Stopwatch.GetElapsedTime(s).TotalNanoseconds / iterations; }
        Array.Sort(t); return (t[Trials / 2], t[0], t[Trials * 9 / 10]);
    }

    private static void Line(string name, int iterations, Action<int> body)
    {
        long a0 = GC.GetAllocatedBytesForCurrentThread(); body(100); long alloc = (GC.GetAllocatedBytesForCurrentThread() - a0) / 100;
        var (med, min, p90) = Time(iterations, body);
        GD.Print(string.Create(CultureInfo.InvariantCulture, $"BENCH|{name}|{med:F1}|{min:F1}|{p90:F1}|{alloc}"));
    }

    public static void Run(Node keeper)
    {
        StringName add = "add", field = "standing_field", text = "standings_text", score = "score", addPoints = "add_points";
        GD.Print("BENCH|name|median ns|min ns|p90 ns|bytes allocated per op");
        Line("empty loop", 5_000_000, n => { long x = 0; for (int i = 0; i < n; i++) x += i; _sink += x; });
        Line("C# to C# (not inlined)", 5_000_000, n => { long x = 0; for (int i = 0; i < n; i++) x = Add(x, i); _sink += x; });
        Line("C# to Blood, P/Invoke", 2_000_000, n => { long x = 0; for (int i = 0; i < n; i++) x = BloodInterop.Add(x, i); _sink += x; });
        Line("C# to Godot engine method (GetChildCount)", 500_000, n => { long x = 0; for (int i = 0; i < n; i++) x += keeper.GetChildCount(); _sink += x; });
        Line("C# to Blood through Godot, Call(add)", 100_000, n => { long x = 0; for (int i = 0; i < n; i++) x = keeper.Call(add, x, i).AsInt64(); _sink += x; });
        Line("C# to Blood through Godot, Call(\"add\") name not cached", 50_000, n => { long x = 0; for (int i = 0; i < n; i++) x = keeper.Call("add", x, i).AsInt64(); _sink += x; });
        Line("C# to Blood through Godot, Get(score)", 100_000, n => { long x = 0; for (int i = 0; i < n; i++) x += keeper.Get(score).AsInt64(); _sink += x; });
        long received = 0;
        keeper.Connect("score_changed", Callable.From((long s, string _) => { received += s; }));
        Line("C# to Blood, which emits a signal to a C# lambda", 20_000, n => { for (int i = 0; i < n; i++) keeper.Call(addPoints, 1); });
        _sink += received;

        foreach (int rows in new[] { 40, 2000 })
        {
            int it = rows == 40 ? 20_000 : 400;
            var buf = new StandingRow[rows];
            Line($"{rows} rows: C# fills an array", it, n => { for (int i = 0; i < n; i++) { for (int r = 0; r < rows; r++) buf[r] = Row(r); _sink += Sum(buf); } });
            Line($"{rows} rows: one P/Invoke fills an array", it, n => { for (int i = 0; i < n; i++) { BloodInterop.FillStandings(buf); _sink += Sum(buf); } });
            Line($"{rows} rows: one P/Invoke per field", it / 4, n => { for (int i = 0; i < n; i++) for (int r = 0; r < rows; r++) for (int f = 0; f < 6; f++) _sink += BloodInterop.StandingField(r, f); });
            Line($"{rows} rows: one Godot call returning text, parsed in C#", rows == 40 ? 400 : 8, n => { for (int i = 0; i < n; i++) _sink += Parse(keeper.Call(text, rows).AsString()); });
            Line($"{rows} rows: one Godot call per field", rows == 40 ? 100 : 2, n => { for (int i = 0; i < n; i++) for (int r = 0; r < rows; r++) for (int f = 0; f < 6; f++) _sink += keeper.Call(field, r, f).AsDouble(); });
        }
        if (double.IsNaN(_sink)) GD.Print(_sink);
    }

    private static double Parse(string s)
    {
        double sum = 0;
        foreach (var line in s.AsSpan().EnumerateLines()) foreach (var f in line.Split('\t')) if (!line[f].IsEmpty) sum += double.Parse(line[f], CultureInfo.InvariantCulture);
        return sum;
    }
}
