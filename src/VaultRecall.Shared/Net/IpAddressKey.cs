using System.Net;
using System.Net.Sockets;

namespace VaultRecall.Shared.Net;

/// <summary>
/// Normalizes a client IP into a stable partition key: IPv4-mapped IPv6 collapses to IPv4 and IPv6 is
/// truncated to its /64 prefix, so a single subscriber cannot dodge per-IP limits by rotating interface IDs.
/// </summary>
public static class IpAddressKey
{
    public const string Unknown = "unknown";

    public static string From(IPAddress? ip)
    {
        if (ip is null)
        {
            return Unknown;
        }

        if (ip.IsIPv4MappedToIPv6)
        {
            return ip.MapToIPv4().ToString();
        }

        if (ip.AddressFamily != AddressFamily.InterNetworkV6)
        {
            return ip.ToString();
        }

        Span<byte> b = stackalloc byte[16];
        ip.TryWriteBytes(b, out _);
        b[8..].Clear();
        return new IPAddress(b).ToString() + "/64";
    }
}
