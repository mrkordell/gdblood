using Godot;

/// <summary>
/// A C# script on a node whose class is written in Blood. C# has no ScoreKeeper type to inherit,
/// so the script extends the engine base class and reaches Blood members by name.
/// </summary>
public partial class KeeperScript : Node
{
    [Export] public int Bonus { get; set; }

    public long ScoreWithBonus() => Get("score").AsInt64() + Bonus;
}
