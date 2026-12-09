namespace VaultRecall.Shared.Clock;

/// <summary>
/// Thread-safe Hybrid Logical Clock (Kulkarni et al.). Produces strictly increasing <see cref="HlcTimestamp"/>s
/// that stay close to physical time and respect causality on <see cref="Receive"/>.
/// Counter overflow borrows the next millisecond instead of failing, preserving monotonicity.
/// </summary>
public sealed class HybridLogicalClock
{
    private readonly TimeProvider _time;
    private readonly long _maxDriftMs;
    private readonly Lock _gate = new();
    private long _wallMs;
    private int _counter;

    public HybridLogicalClock(string deviceId, TimeProvider timeProvider, TimeSpan maxDrift)
    {
        if (!HlcTimestamp.IsValidDeviceId(deviceId))
        {
            throw new ArgumentException($"Device id must be exactly {HlcTimestamp.DeviceIdLength} chars of [0-9a-z].", nameof(deviceId));
        }

        ArgumentNullException.ThrowIfNull(timeProvider);
        ArgumentOutOfRangeException.ThrowIfLessThanOrEqual(maxDrift, TimeSpan.Zero);

        DeviceId = deviceId;
        _time = timeProvider;
        _maxDriftMs = (long)maxDrift.TotalMilliseconds;
    }

    public string DeviceId { get; }

    /// <summary>Timestamp for a local event / outgoing mutation.</summary>
    public HlcTimestamp Now()
    {
        lock (_gate)
        {
            var pt = PhysicalMs();
            if (pt > _wallMs)
            {
                _wallMs = pt;
                _counter = 0;
            }
            else
            {
                Increment();
            }

            return new HlcTimestamp(_wallMs, _counter, DeviceId);
        }
    }

    /// <summary>
    /// Merges a remote timestamp (e.g. from a pushed mutation) and returns a local timestamp causally after it.
    /// Rejects remote clocks further ahead of local physical time than the configured max drift.
    /// </summary>
    public HlcTimestamp Receive(HlcTimestamp remote)
    {
        lock (_gate)
        {
            var pt = PhysicalMs();
            if (remote.WallMs - pt > _maxDriftMs)
            {
                throw new HlcClockDriftException(remote, pt, _maxDriftMs);
            }

            var newWall = Math.Max(Math.Max(_wallMs, remote.WallMs), pt);
            int newCounter;
            if (newWall == _wallMs && newWall == remote.WallMs)
            {
                newCounter = Math.Max(_counter, remote.Counter) + 1;
            }
            else if (newWall == _wallMs)
            {
                newCounter = _counter + 1;
            }
            else if (newWall == remote.WallMs)
            {
                newCounter = remote.Counter + 1;
            }
            else
            {
                newCounter = 0;
            }

            _wallMs = newWall;
            _counter = newCounter - 1;
            Increment();
            return new HlcTimestamp(_wallMs, _counter, DeviceId);
        }
    }

    private void Increment()
    {
        if (++_counter > HlcTimestamp.MaxCounter)
        {
            _wallMs++;
            _counter = 0;
        }
    }

    private long PhysicalMs() => _time.GetUtcNow().ToUnixTimeMilliseconds();
}

public sealed class HlcClockDriftException(HlcTimestamp remote, long localPhysicalMs, long maxDriftMs)
    : Exception($"Remote HLC {remote} is {remote.WallMs - localPhysicalMs} ms ahead of local clock (max {maxDriftMs} ms).")
{
    public HlcTimestamp Remote { get; } = remote;
}
