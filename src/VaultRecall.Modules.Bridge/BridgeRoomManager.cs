using System.Buffers.Text;
using System.Collections.Concurrent;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Extensions.Caching.Memory;
using VaultRecall.Shared.Net;

namespace VaultRecall.Modules.Bridge;

/// <summary>
/// Owns ephemeral QR rooms in a private, size-bounded <see cref="MemoryCache"/> (isolated from the shared
/// app cache so bridge traffic can never evict other modules' entries).
/// </summary>
public sealed class BridgeRoomManager : IDisposable
{
    private const int TokenBytes = 16;   // 128-bit
    private const int TokenLength = 22;  // Base64Url without padding

    // Per-process HMAC key: ip_hash only needs to correlate within a 5-minute room lifetime, never across restarts.
    private readonly byte[] _ipHashKey = RandomNumberGenerator.GetBytes(32);
    private readonly ConcurrentDictionary<string, byte> _liveConnections = new(StringComparer.Ordinal);
    private readonly MemoryCache _cache = new(new MemoryCacheOptions { SizeLimit = BridgeLimits.MaxRooms * 2L });
    private readonly TimeProvider _time;

    public BridgeRoomManager(TimeProvider time) => _time = time;

    internal void TrackConnection(string connectionId) => _liveConnections.TryAdd(connectionId, 0);

    internal void ReleaseConnection(string connectionId)
    {
        _liveConnections.TryRemove(connectionId, out _);
        if (_cache.TryGetValue(ConnectionKey(connectionId), out string? token) && token is not null)
        {
            _cache.Remove(ConnectionKey(connectionId));
            RemoveRoomIfOwnedBy(token, connectionId);
        }
    }

    public CreateRoomStatus TryCreate(string desktopConnectionId, IPAddress? clientIp, out BridgeRoom? room)
    {
        room = null;
        if (!_liveConnections.ContainsKey(desktopConnectionId))
        {
            return CreateRoomStatus.UnknownConnection;
        }

        // One active room per desktop connection: a refreshed QR invalidates the previous one.
        if (_cache.TryGetValue(ConnectionKey(desktopConnectionId), out string? previous) && previous is not null)
        {
            RemoveRoomIfOwnedBy(previous, desktopConnectionId);
        }

        var created = new BridgeRoom(NewToken(), desktopConnectionId, HashIp(clientIp), _time.GetUtcNow());
        var entry = new MemoryCacheEntryOptions { AbsoluteExpiration = created.ExpiresAt, Size = 1 };

        _cache.Set(RoomKey(created.Token), created, entry);
        _cache.Set(ConnectionKey(desktopConnectionId), created.Token, entry);

        // MemoryCache silently drops writes beyond SizeLimit: verify both entries landed.
        if (!_cache.TryGetValue(RoomKey(created.Token), out _) || !_cache.TryGetValue(ConnectionKey(desktopConnectionId), out _))
        {
            _cache.Remove(RoomKey(created.Token));
            _cache.Remove(ConnectionKey(desktopConnectionId));
            return CreateRoomStatus.CapacityExceeded;
        }

        room = created;
        return CreateRoomStatus.Created;
    }

    public BridgeRoom? Find(string? token)
    {
        if (!IsWellFormedToken(token))
        {
            return null;
        }

        // Expiry is also checked here because MemoryCache evicts lazily.
        return _cache.TryGetValue(RoomKey(token!), out BridgeRoom? room) && room is not null && room.ExpiresAt > _time.GetUtcNow()
            ? room
            : null;
    }

    public ClaimStatus TryClaim(string? token, string userId, out BridgeRoom? room)
    {
        ArgumentException.ThrowIfNullOrEmpty(userId);
        room = Find(token);
        return room is null ? ClaimStatus.NotFound : room.TryClaim(userId);
    }

    public void Dispose() => _cache.Dispose();

    private void RemoveRoomIfOwnedBy(string token, string connectionId)
    {
        if (_cache.TryGetValue(RoomKey(token), out BridgeRoom? room) && room?.DesktopConnectionId == connectionId)
        {
            _cache.Remove(RoomKey(token));
        }
    }

    private static string NewToken()
    {
        Span<byte> bytes = stackalloc byte[TokenBytes];
        RandomNumberGenerator.Fill(bytes);
        return Base64Url.EncodeToString(bytes);
    }

    private static bool IsWellFormedToken(string? token) =>
        token is { Length: TokenLength } && Base64Url.IsValid(token.AsSpan(), out var decoded) && decoded == TokenBytes;

    private string HashIp(IPAddress? ip)
    {
        Span<byte> mac = stackalloc byte[32];
        HMACSHA256.HashData(_ipHashKey, Encoding.ASCII.GetBytes(IpAddressKey.From(ip)), mac);
        return Convert.ToHexStringLower(mac[..16]);
    }

    private static string RoomKey(string token) => "r:" + token;

    private static string ConnectionKey(string connectionId) => "c:" + connectionId;
}
