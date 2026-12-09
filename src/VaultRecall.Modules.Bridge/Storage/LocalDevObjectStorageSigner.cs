using System.Globalization;
using Microsoft.Extensions.Logging;

namespace VaultRecall.Modules.Bridge.Storage;

/// <summary>
/// Development-only stand-in used when no R2 section is configured. Produces deterministic, non-routable
/// URLs (reserved ".invalid" TLD) so bridge flows can be exercised end-to-end without cloud credentials.
/// </summary>
public sealed class LocalDevObjectStorageSigner : IObjectStorageSigner
{
    private readonly TimeProvider _time;

    public LocalDevObjectStorageSigner(TimeProvider time, ILogger<LocalDevObjectStorageSigner> logger)
    {
        _time = time;
        logger.LogWarning("R2 is not configured: using LocalDevObjectStorageSigner (URLs are not routable).");
    }

    public PresignedUrl CreateUploadUrl(string objectKey, string contentType, long contentLength, TimeSpan ttl) =>
        Build("PUT", objectKey, ttl, new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["Content-Type"] = contentType,
            ["Content-Length"] = contentLength.ToString(CultureInfo.InvariantCulture),
        });

    public PresignedUrl CreateDownloadUrl(string objectKey, string fileName, TimeSpan ttl) =>
        Build("GET", objectKey, ttl, new Dictionary<string, string>());

    private PresignedUrl Build(string method, string objectKey, TimeSpan ttl, IReadOnlyDictionary<string, string> headers)
    {
        var expires = _time.GetUtcNow() + ttl;
        var url = new Uri($"https://r2.invalid/dev-bucket/{objectKey}?dev-method={method}&dev-expires={expires.ToUnixTimeSeconds()}");
        return new PresignedUrl(url, method, headers, expires);
    }
}
