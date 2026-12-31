using Godot;

/// <summary>Workload 2: Node subclass whose `_Process(delta)` is driven directly by Godot's SceneTree.</summary>
public partial class CsTickNode : Node
{
    private const long ChecksumMod = 1_000_000_007L;

    public long Ticks;
    public long Acc;
    public long StepSize = 1;

    public void Configure(long stepSize)
    {
        Ticks = 0;
        Acc = 0;
        StepSize = stepSize;
    }

    public override void _Process(double delta)
    {
        long bump = delta >= 0.0 ? 1 : 0;
        Ticks += bump;
        Acc = (Acc + StepSize * Ticks) % ChecksumMod;
    }

    public long ReadTicks() => Ticks;
    public long ReadAcc() => Acc;
}
