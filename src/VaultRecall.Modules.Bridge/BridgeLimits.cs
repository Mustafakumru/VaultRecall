using System.Collections.Frozen;

namespace VaultRecall.Modules.Bridge;

public static class BridgeLimits
{
    /// <summary>Strict absolute room lifetime (spec 02 §2.1).</summary>
    public static readonly TimeSpan RoomTtl = TimeSpan.FromMinutes(5);

    public static readonly TimeSpan UploadUrlTtl = TimeSpan.FromMinutes(10);
    public static readonly TimeSpan DownloadUrlTtl = TimeSpan.FromMinutes(15);

    /// <summary>Semantic cap for plain text / OCR payloads, measured in UTF-8 bytes.</summary>
    public const int MaxTextBytes = 64 * 1024;

    /// <summary>
    /// Transport cap for one hub frame. Larger than <see cref="MaxTextBytes"/> because JSON escaping
    /// (e.g. "ç" for Turkish characters) can inflate a 64 KB text several times on the wire.
    /// </summary>
    public const long MaxHubMessageBytes = 256 * 1024;

    public const long MaxUploadBytes = 50L * 1024 * 1024;
    public const int MaxUploadsPerRoom = 20;
    public const int MaxFileNameLength = 200;

    /// <summary>Upper bound of live rooms per process (each room uses 2 cache units).</summary>
    public const int MaxRooms = 10_000;

    public const int RoomCreationsPerMinutePerIp = 10;

    public static readonly FrozenSet<string> AllowedContentTypes = FrozenSet.Create(
        StringComparer.OrdinalIgnoreCase,
        "application/pdf",
        "image/jpeg",
        "image/png",
        "image/webp",
        "image/heic",
        "text/csv",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet");
}

public static class BridgeErrors
{
    public const string RoomNotFound = "bridge.room_not_found";
    public const string RoomAlreadyClaimed = "bridge.room_already_claimed";
    public const string NotPaired = "bridge.not_paired";
    public const string UnknownConnection = "bridge.unknown_connection";
    public const string CapacityExceeded = "bridge.capacity_exceeded";
    public const string TextEmpty = "bridge.text_empty";
    public const string TextTooLarge = "bridge.text_too_large";
    public const string ContentTypeNotAllowed = "bridge.content_type_not_allowed";
    public const string InvalidFileSize = "bridge.invalid_file_size";
    public const string UploadQuotaExceeded = "bridge.upload_quota_exceeded";
    public const string UnknownUpload = "bridge.unknown_upload";
    public const string BatchRequiresCredit = "billing.bridge_batch_requires_credit";
}
