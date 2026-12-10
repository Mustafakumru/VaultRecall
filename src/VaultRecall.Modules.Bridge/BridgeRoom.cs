using System.Collections.Concurrent;
using System.Diagnostics.CodeAnalysis;

namespace VaultRecall.Modules.Bridge;

public sealed record PendingUpload(string ObjectKey, string FileName, string ContentType, long SizeBytes);

/// <summary>Ephemeral desktop room. Lives only in the bridge's private memory cache.</summary>
public sealed class BridgeRoom
{
    private readonly ConcurrentDictionary<string, PendingUpload> _pendingUploads = new(StringComparer.Ordinal);
    private string? _claimedUserId;
    private int _uploadsIssued;
    private int _batchUnlocked;

    internal BridgeRoom(string token, string desktopConnectionId, string ipHash, DateTimeOffset createdAt)
    {
        Token = token;
        DesktopConnectionId = desktopConnectionId;
        IpHash = ipHash;
        CreatedAt = createdAt;
        ExpiresAt = createdAt + BridgeLimits.RoomTtl;
    }

    public string Token { get; }
    public string DesktopConnectionId { get; }
    public string IpHash { get; }
    public DateTimeOffset CreatedAt { get; }
    public DateTimeOffset ExpiresAt { get; }
    public string? ClaimedUserId => Volatile.Read(ref _claimedUserId);

    /// <summary>Single-claim lock: the first user wins atomically; the same user may re-claim idempotently.</summary>
    internal ClaimStatus TryClaim(string userId)
    {
        var previous = Interlocked.CompareExchange(ref _claimedUserId, userId, null);
        if (previous is null)
        {
            return ClaimStatus.Paired;
        }

        return string.Equals(previous, userId, StringComparison.Ordinal) ? ClaimStatus.AlreadyPaired : ClaimStatus.Conflict;
    }

    /// <summary>Reserves the next upload slot; <paramref name="ordinal"/> is 1-based (1 = the free single transfer).</summary>
    internal bool TryReserveUploadSlot(out int ordinal)
    {
        ordinal = Interlocked.Increment(ref _uploadsIssued);
        return ordinal <= BridgeLimits.MaxUploadsPerRoom;
    }

    internal void ReleaseUploadSlot() => Interlocked.Decrement(ref _uploadsIssued);

    /// <summary>Set once the room's multi-file transfer is unlocked (Pro, or one consumed rewarded-ad credit).</summary>
    internal bool BatchUnlocked => Volatile.Read(ref _batchUnlocked) != 0;

    /// <summary>Serializes the unlock so concurrent requests consume at most one credit per room.</summary>
    internal SemaphoreSlim BatchUnlockGate { get; } = new(1, 1);

    internal void MarkBatchUnlocked() => Volatile.Write(ref _batchUnlocked, 1);

    internal void AddPendingUpload(PendingUpload upload) => _pendingUploads[upload.ObjectKey] = upload;

    /// <summary>Removes the upload so a key can be announced to the desktop only once.</summary>
    internal bool TryTakePendingUpload(string objectKey, [MaybeNullWhen(false)] out PendingUpload upload) =>
        _pendingUploads.TryRemove(objectKey, out upload);
}

public enum ClaimStatus
{
    Paired,
    AlreadyPaired,
    NotFound,
    Conflict,
}

public enum CreateRoomStatus
{
    Created,
    UnknownConnection,
    CapacityExceeded,
}
