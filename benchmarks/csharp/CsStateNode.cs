using Godot;

/// <summary>Child node owning mutable state for Workload 3 (state edit/read).</summary>
public partial class CsStateNode : Node
{
    private const long ChecksumMod = 1_000_000_007L;

    public long Counter;
    public long Energy = 1000;
    public long Checksum;

    public void ResetState()
    {
        Counter = 0;
        Energy = 1000;
        Checksum = 0;
    }

    public void EditStep(long i)
    {
        Counter += 1;
        Energy = (Energy * 3 + i) % ChecksumMod;
        Checksum = (Checksum + Counter + Energy) % ChecksumMod;
    }

    public long ReadChecksum() => Checksum;
}
