using System;
using System.Linq;
using System.Threading.Tasks;
using Godot;

/// <summary>Uses a Blood class from C# in every supported way and exits 0 when all of them work.</summary>
public partial class Main : Node
{
    [Signal] public delegate void EarnedEventHandler(long points);

    private int _failures;

    private void Check(string name, bool ok)
    {
        if (!ok) _failures++;
        GD.Print($"{(ok ? "PASS" : "FAIL")} {name}");
    }

    public override async void _Ready()
    {
        try { await Run(); }
        catch (Exception e) { Check(e.ToString(), false); }
        GD.Print($"INTEROP_{(_failures == 0 ? "PASS" : "FAIL")} failures={_failures}");
        GetTree().Quit(_failures == 0 ? 0 : 1);
    }

    private async Task Run()
    {
        var keeper = (Node)ClassDB.Instantiate("ScoreKeeper").AsGodotObject();
        AddChild(keeper);
        Check("instantiate a Blood class", keeper.GetClass() == "ScoreKeeper");
        Check("Blood _ready ran", keeper.Call("get_ready_count").AsInt64() == 1);
        Check("call a method", keeper.Call("add", 2, 40).AsInt64() == 42);
        keeper.Set("score", 5);
        keeper.Set("label", "Zürich 東京");
        Check("set and get properties", keeper.Get("score").AsInt64() == 5 && keeper.Get("label").AsString() == "Zürich 東京");

        (long Score, string Label, long Read) received = default;
        keeper.Connect("score_changed", Callable.From((long score, string label) =>
        {
            received = (score, label, keeper.Get("score").AsInt64());
        }));
        keeper.Call("add_points", 3);
        Check("receive a signal and read its sender", received == (8, "Zürich 東京", 8));
        var signal = ToSignal(keeper, "score_changed");
        Callable.From(() => keeper.Call("add_points", 1)).CallDeferred();
        Check("await a signal", (await signal)[0].AsInt64() == 9);

        var scripted = GetNode<KeeperScript>("ScriptedKeeper");
        Check("C# script on a Blood node", scripted.ScoreWithBonus() == 15 && scripted.GetClass() == "ScoreKeeper");

        keeper.Set("score", 0);
        Check("leave out an argument with a default", keeper.Call("add_scaled", 3).AsInt64() == 6 && keeper.Call("add_scaled", 3, 5).AsInt64() == 21);
        Connect(SignalName.Earned, new Callable(keeper, "add_scaled"));
        EmitSignal(SignalName.Earned, 4);
        Check("a C# signal without that argument", keeper.Get("score").AsInt64() == 29);
        Check("an object from C#", keeper.Call("describe_icon_of", this, true).AsString() == "7 wide");
        Check("an object of another class from C#", keeper.Call("describe_icon_of", this, false).AsString() == "no icon");

        var rows = new StandingRow[50];
        await Task.Run(() => BloodInterop.FillStandings(rows));
        Check("fill an array directly, on a worker thread", rows[49].TeamId == 49 && rows[49].Rating == 1549);
        Check("a trap becomes an exception", Throws(() => BloodInterop.Add(long.MaxValue, 1)) && BloodInterop.Add(1, 1) == 2);

        var checks = (Node)GD.Load<GDScript>("res://gdscript_checks.gd").New().AsGodotObject();
        AddChild(checks);
        Check("typed GDScript calls, properties and signals", checks.Call("run").AsBool());

        if (!OS.GetCmdlineUserArgs().Contains("--bench")) return;
        var unobserved = (Node)ClassDB.Instantiate("ScoreKeeper").AsGodotObject();
        Bench.Run(unobserved);
        unobserved.Free();
    }

    public Resource GiveIcon(bool wantsIcon) => wantsIcon ? new GradientTexture1D { Width = 7 } : new Gradient();

    private static bool Throws(Action action)
    {
        try { action(); return false; }
        catch (BloodTrapException) { return true; }
    }
}
