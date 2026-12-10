using System.Text;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.SignalR;
using VaultRecall.Shared.Storage;
using VaultRecall.Shared.Ids;

namespace VaultRecall.Modules.Bridge;

public sealed record PairedEvent(DateTimeOffset PairedAt, DateTimeOffset ExpiresAt);

public sealed record TextReceivedEvent(string Text, DateTimeOffset SentAt);

public sealed record FileReadyEvent(
    string ObjectKey, string FileName, string ContentType, long SizeBytes, Uri DownloadUrl, DateTimeOffset ExpiresAt);

public sealed record UploadTicket(
    string ObjectKey, Uri UploadUrl, string Method, IReadOnlyDictionary<string, string> RequiredHeaders, DateTimeOffset ExpiresAt);

/// <summary>
/// Free tier: one file per room. The 2nd file unlocks multi-file transfer for the rest of the room, which a Pro user
/// gets for free and a free user pays for with one rewarded-ad credit (implemented by the Billing module).
/// </summary>
public interface IBridgeBatchGate
{
    ValueTask<bool> TryUnlockBatchAsync(string userId, CancellationToken ct);
}

/// <summary>Server-to-desktop events.</summary>
public interface IBridgeClient
{
    Task Paired(PairedEvent evt);

    Task TextReceived(TextReceivedEvent evt);

    Task FileReady(FileReadyEvent evt);
}

/// <summary>
/// Desktop browsers connect anonymously and only receive events. Every mobile method is [Authorize]d AND
/// requires the caller to be the user who claimed the room; unclaimed rooms reject all mobile calls.
/// </summary>
public sealed class BridgeHub(
    BridgeRoomManager rooms, IObjectStorageSigner storage, UuidV7Generator ids, TimeProvider time, IBridgeBatchGate batchGate)
    : Hub<IBridgeClient>
{
    public const string Path = "/hubs/bridge";
    private const string EphemeralPrefix = "bridge-ephemeral/";

    public override Task OnConnectedAsync()
    {
        rooms.TrackConnection(Context.ConnectionId);
        return base.OnConnectedAsync();
    }

    public override Task OnDisconnectedAsync(Exception? exception)
    {
        rooms.ReleaseConnection(Context.ConnectionId);
        return base.OnDisconnectedAsync(exception);
    }

    [Authorize]
    public Task SendText(string roomToken, string text)
    {
        var room = RequirePairedRoom(roomToken);

        if (string.IsNullOrWhiteSpace(text))
        {
            throw new HubException(BridgeErrors.TextEmpty);
        }

        if (Encoding.UTF8.GetByteCount(text) > BridgeLimits.MaxTextBytes)
        {
            throw new HubException(BridgeErrors.TextTooLarge);
        }

        return Clients.Client(room.DesktopConnectionId).TextReceived(new TextReceivedEvent(text, time.GetUtcNow()));
    }

    [Authorize]
    public async Task<UploadTicket> RequestUpload(string roomToken, string fileName, string contentType, long sizeBytes)
    {
        var room = RequirePairedRoom(roomToken);

        if (string.IsNullOrEmpty(contentType) || !BridgeLimits.AllowedContentTypes.Contains(contentType))
        {
            throw new HubException(BridgeErrors.ContentTypeNotAllowed);
        }

        if (sizeBytes is <= 0 or > BridgeLimits.MaxUploadBytes)
        {
            throw new HubException(BridgeErrors.InvalidFileSize);
        }

        if (!room.TryReserveUploadSlot(out var ordinal))
        {
            room.ReleaseUploadSlot();
            throw new HubException(BridgeErrors.UploadQuotaExceeded);
        }

        if (ordinal > 1 && !await TryUnlockBatchAsync(room))
        {
            room.ReleaseUploadSlot(); // the refused request must not burn the room's slot
            throw new HubException(BridgeErrors.BatchRequiresCredit);
        }

        var normalizedType = contentType.ToLowerInvariant();
        var objectKey = EphemeralPrefix + ids.NewGuid().ToString("D");
        var url = storage.CreateUploadUrl(objectKey, normalizedType, sizeBytes, BridgeLimits.UploadUrlTtl);

        room.AddPendingUpload(new PendingUpload(objectKey, SanitizeFileName(fileName), normalizedType, sizeBytes));
        return new UploadTicket(objectKey, url.Url, url.Method, url.RequiredHeaders, url.ExpiresAt);
    }

    [Authorize]
    public Task NotifyFileReady(string roomToken, string objectKey)
    {
        var room = RequirePairedRoom(roomToken);

        // Only keys issued for THIS room can be announced, and each only once.
        if (string.IsNullOrEmpty(objectKey) || !room.TryTakePendingUpload(objectKey, out var upload))
        {
            throw new HubException(BridgeErrors.UnknownUpload);
        }

        var url = storage.CreateDownloadUrl(upload.ObjectKey, upload.FileName, BridgeLimits.DownloadUrlTtl);
        return Clients.Client(room.DesktopConnectionId).FileReady(new FileReadyEvent(
            upload.ObjectKey, upload.FileName, upload.ContentType, upload.SizeBytes, url.Url, url.ExpiresAt));
    }

    private async Task<bool> TryUnlockBatchAsync(BridgeRoom room)
    {
        if (room.BatchUnlocked)
        {
            return true;
        }

        var ct = Context.ConnectionAborted;
        await room.BatchUnlockGate.WaitAsync(ct);
        try
        {
            if (room.BatchUnlocked)
            {
                return true;
            }

            if (!await batchGate.TryUnlockBatchAsync(room.ClaimedUserId!, ct))
            {
                return false;
            }

            room.MarkBatchUnlocked();
            return true;
        }
        finally
        {
            room.BatchUnlockGate.Release();
        }
    }

    private BridgeRoom RequirePairedRoom(string? roomToken)
    {
        var room = rooms.Find(roomToken) ?? throw new HubException(BridgeErrors.RoomNotFound);
        var claimedBy = room.ClaimedUserId;

        if (claimedBy is null || Context.UserIdentifier is null || !string.Equals(claimedBy, Context.UserIdentifier, StringComparison.Ordinal))
        {
            throw new HubException(BridgeErrors.NotPaired);
        }

        return room;
    }

    private static string SanitizeFileName(string? fileName)
    {
        var name = System.IO.Path.GetFileName((fileName ?? "").Replace('\\', '/'));
        var clean = new string(name.Where(c => !char.IsControl(c) && c is not '"' and not '/').ToArray()).Trim();

        if (clean.Length > BridgeLimits.MaxFileNameLength)
        {
            clean = clean[^BridgeLimits.MaxFileNameLength..]; // keep the extension
        }

        return clean.Length == 0 ? "file" : clean;
    }
}
