using System.Buffers.Binary;
using System.Security.Cryptography;

namespace VaultRecall.Shared.Ids;

/// <summary>
/// RFC 9562 UUIDv7 generator: 48-bit big-endian unix_ts_ms | ver(7) | 12-bit rand_a | var(10) | 62-bit rand_b.
/// rand_a is used as a monotonic sequence (RFC 9562 §6.2, method 1), so IDs from one instance are strictly
/// increasing even within the same millisecond or if the wall clock steps backwards. Time is injectable
/// via <see cref="TimeProvider"/> for deterministic tests.
/// </summary>
public sealed class UuidV7Generator(TimeProvider timeProvider)
{
    private const int SeqMax = 0xFFF;
    private const int SeqSeedMax = 0x800; // seed in lower half to leave headroom for same-ms bursts

    private readonly TimeProvider _time = timeProvider ?? throw new ArgumentNullException(nameof(timeProvider));
    private readonly Lock _gate = new();
    private long _lastMs = long.MinValue;
    private int _seq;

    public static UuidV7Generator Default { get; } = new(TimeProvider.System);

    public Guid NewGuid()
    {
        long ms;
        int seq;
        lock (_gate)
        {
            ms = _time.GetUtcNow().ToUnixTimeMilliseconds();
            if (ms > _lastMs)
            {
                _lastMs = ms;
                _seq = RandomNumberGenerator.GetInt32(SeqSeedMax);
            }
            else if (++_seq > SeqMax)
            {
                // Sequence exhausted (or clock went backwards): borrow the next millisecond to stay monotonic.
                _lastMs++;
                _seq = 0;
            }

            ms = _lastMs;
            seq = _seq;
        }

        Span<byte> b = stackalloc byte[16];
        RandomNumberGenerator.Fill(b[8..]);
        BinaryPrimitives.WriteInt64BigEndian(b, ms << 16); // top 48 bits = unix_ts_ms; bytes 6-7 overwritten below
        b[6] = (byte)(0x70 | (seq >> 8));
        b[7] = (byte)seq;
        b[8] = (byte)(0x80 | (b[8] & 0x3F));
        return new Guid(b, bigEndian: true);
    }

    /// <summary>Extracts the embedded unix-ms timestamp of a UUIDv7.</summary>
    public static DateTimeOffset GetTimestamp(Guid uuidV7)
    {
        Span<byte> b = stackalloc byte[16];
        if (!uuidV7.TryWriteBytes(b, bigEndian: true, out _) || (b[6] >> 4) != 7)
        {
            throw new ArgumentException("Not a UUIDv7.", nameof(uuidV7));
        }

        return DateTimeOffset.FromUnixTimeMilliseconds(BinaryPrimitives.ReadInt64BigEndian(b) >>> 16);
    }
}
