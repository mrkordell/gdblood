using System;
using Godot;

/// <summary>
/// Idiomatic typed C# (.NET) implementation of all 5 gdblood benchmark workloads.
/// Computes bit-for-bit identical checksums to Blood, Rust (gdext), and GDScript.
/// </summary>
public partial class CsBenchRunner : Node
{
    private const long ChecksumMod = 1_000_000_007L;

    [Signal]
    public delegate void PulseEventHandler(long seq, long payload);

    private CsStateNode? _stateNode;
    private long _signalCount;
    private long _signalSum;
    private bool _signalsConnected;

    /// <summary>Workload 1: Pure rules / deterministic 2D fixed-point simulation loop.</summary>
    public long RunPureSim(long entityCount, long steps)
    {
        int n = (int)entityCount;
        long[] px = new long[n];
        long[] py = new long[n];
        long[] vx = new long[n];
        long[] vy = new long[n];
        long seed = 1234567;
        for (int i = 0; i < n; i++)
        {
            seed = (seed * 1103515245 + 12345) % 2147483647;
            px[i] = seed % 65536;
            seed = (seed * 1103515245 + 12345) % 2147483647;
            py[i] = seed % 65536;
            seed = (seed * 1103515245 + 12345) % 2147483647;
            vx[i] = (seed % 513) - 256;
            seed = (seed * 1103515245 + 12345) % 2147483647;
            vy[i] = (seed % 513) - 256;
        }

        long[] cells = new long[1024];
        long checksum = 0;
        for (long step = 0; step < steps; step++)
        {
            Array.Clear(cells);
            for (int i = 0; i < n; i++)
            {
                long nvx = vx[i] - (vx[i] / 64);
                long nvy = vy[i] - 12 - (vy[i] / 64);
                long nx = px[i] + nvx;
                long ny = py[i] + nvy;
                if (nx < 0)
                {
                    nx = -nx;
                    nvx = -nvx;
                }
                else if (nx >= 65536)
                {
                    nx = 131071 - nx;
                    nvx = -nvx;
                }
                if (ny < 0)
                {
                    ny = -ny;
                    nvy = -nvy;
                }
                else if (ny >= 65536)
                {
                    ny = 131071 - ny;
                    nvy = -nvy;
                }
                px[i] = nx;
                py[i] = ny;
                vx[i] = nvx;
                vy[i] = nvy;
                long gx = nx / 2048;
                long gy = ny / 2048;
                cells[gy * 32 + gx] += 1;
            }

            long stepSum = 0;
            for (int c = 0; c < 1024; c++)
            {
                long count = cells[c];
                if (count > 0)
                {
                    stepSum = (stepSum + count * (c + 1)) % ChecksumMod;
                }
            }
            checksum = (checksum * 31 + stepSum) % ChecksumMod;
        }
        return checksum;
    }

    /// <summary>Workload 3: Paired state mutation and readback cycles on a Godot Node.</summary>
    public long RunStateEditRead(long iterations)
    {
        if (_stateNode == null)
        {
            _stateNode = new CsStateNode();
            AddChild(_stateNode);
        }
        _stateNode.ResetState();
        long total = 0;
        for (long i = 0; i < iterations; i++)
        {
            _stateNode.EditStep(i);
            long snap = _stateNode.ReadChecksum();
            total = (total + snap) % ChecksumMod;
        }
        return total;
    }

    public void PrepareSignals()
    {
        if (_signalsConnected) return;
        Pulse += OnPulse;
        _signalsConnected = true;
    }

    private void OnPulse(long seq, long payload)
    {
        _signalCount += 1;
        _signalSum = (_signalSum + seq * 7 + payload) % ChecksumMod;
    }

    /// <summary>Workload 4: Emit `count` typed Godot signals and accumulate payloads in the handler.</summary>
    public long RunSignalStorm(long count)
    {
        _signalCount = 0;
        _signalSum = 0;
        for (long i = 0; i < count; i++)
        {
            EmitSignal(SignalName.Pulse, i, (i * 13 + 5) % 10000);
        }
        if (_signalCount != count) return -1;
        return _signalSum;
    }

    /// <summary>Workload 5: Fill an `instances * 12` 3D transform float buffer in-place and upload via MultiMesh.Buffer.</summary>
    public long RunPackedUpload(MultiMesh mesh, long instances, long frames)
    {
        int n = (int)instances;
        float[] buf = new float[n * 12];
        for (int i = 0; i < n; i++)
        {
            int b = i * 12;
            buf[b] = 1.0f;
            buf[b + 5] = 1.0f;
            buf[b + 10] = 1.0f;
        }
        for (long f = 0; f < frames; f++)
        {
            for (int i = 0; i < n; i++)
            {
                int b = i * 12;
                buf[b + 3] = (float)((i + f) % 256);
                buf[b + 7] = (float)((i * 3L + f) % 256);
                buf[b + 11] = (float)((i * 7L + f) % 256);
            }
            mesh.Buffer = buf;
        }
        return mesh.InstanceCount;
    }

    public CsTickNode MakeTickNode(long stepSize)
    {
        var node = new CsTickNode();
        node.Configure(stepSize);
        return node;
    }
}
