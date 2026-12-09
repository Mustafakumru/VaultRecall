using System.Diagnostics.CodeAnalysis;
using System.Globalization;

namespace VaultRecall.Shared.Clock;

/// <summary>
/// HLC timestamp serialized as <c>{13-digit epoch ms}-{4 hex counter}-{8-char device id}</c> (27 chars).
/// Fixed width + lowercase hex make ordinal string order identical to logical order (use COLLATE "C" in SQL).
/// </summary>
public readonly record struct HlcTimestamp : IComparable<HlcTimestamp>
{
    public const int Length = 27;
    public const long MaxWallMs = 9_999_999_999_999;
    public const int MaxCounter = 0xFFFF;
    public const int DeviceIdLength = 8;

    public HlcTimestamp(long wallMs, int counter, string deviceId)
    {
        ArgumentOutOfRangeException.ThrowIfNegative(wallMs);
        ArgumentOutOfRangeException.ThrowIfGreaterThan(wallMs, MaxWallMs);
        ArgumentOutOfRangeException.ThrowIfNegative(counter);
        ArgumentOutOfRangeException.ThrowIfGreaterThan(counter, MaxCounter);
        if (!IsValidDeviceId(deviceId))
        {
            throw new ArgumentException($"Device id must be exactly {DeviceIdLength} chars of [0-9a-z].", nameof(deviceId));
        }

        WallMs = wallMs;
        Counter = counter;
        DeviceId = deviceId;
    }

    public long WallMs { get; }
    public int Counter { get; }
    public string DeviceId { get; }

    public static bool IsValidDeviceId([NotNullWhen(true)] string? deviceId) =>
        deviceId is { Length: DeviceIdLength } && IsValidDeviceId(deviceId.AsSpan());

    private static bool IsValidDeviceId(ReadOnlySpan<char> s)
    {
        foreach (var c in s)
        {
            if (!char.IsAsciiDigit(c) && !char.IsAsciiLetterLower(c))
            {
                return false;
            }
        }

        return s.Length == DeviceIdLength;
    }

    public int CompareTo(HlcTimestamp other)
    {
        var c = WallMs.CompareTo(other.WallMs);
        if (c != 0)
        {
            return c;
        }

        c = Counter.CompareTo(other.Counter);
        return c != 0 ? c : string.CompareOrdinal(DeviceId, other.DeviceId);
    }

    public static bool operator <(HlcTimestamp l, HlcTimestamp r) => l.CompareTo(r) < 0;
    public static bool operator >(HlcTimestamp l, HlcTimestamp r) => l.CompareTo(r) > 0;
    public static bool operator <=(HlcTimestamp l, HlcTimestamp r) => l.CompareTo(r) <= 0;
    public static bool operator >=(HlcTimestamp l, HlcTimestamp r) => l.CompareTo(r) >= 0;

    public override string ToString() =>
        string.Create(Length, this, static (span, ts) =>
        {
            ts.WallMs.TryFormat(span[..13], out _, "D13", CultureInfo.InvariantCulture);
            span[13] = '-';
            ts.Counter.TryFormat(span.Slice(14, 4), out _, "x4", CultureInfo.InvariantCulture);
            span[18] = '-';
            ts.DeviceId.CopyTo(span[19..]);
        });

    public static HlcTimestamp Parse(ReadOnlySpan<char> s) =>
        TryParse(s, out var ts) ? ts : throw new FormatException($"Invalid HLC timestamp '{s}'.");

    public static bool TryParse(ReadOnlySpan<char> s, out HlcTimestamp result)
    {
        result = default;
        if (s.Length != Length || s[13] != '-' || s[18] != '-')
        {
            return false;
        }

        var wall = s[..13];
        foreach (var c in wall)
        {
            if (!char.IsAsciiDigit(c))
            {
                return false;
            }
        }

        var counter = s.Slice(14, 4);
        foreach (var c in counter)
        {
            if (!char.IsAsciiHexDigitLower(c) && !char.IsAsciiDigit(c))
            {
                return false;
            }
        }

        var device = s[19..];
        if (!IsValidDeviceId(device))
        {
            return false;
        }

        result = new HlcTimestamp(
            long.Parse(wall, NumberStyles.None, CultureInfo.InvariantCulture),
            int.Parse(counter, NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture),
            device.ToString());
        return true;
    }
}
