namespace VaultRecall.Modules.Bridge.Storage;

/// <summary>A presigned URL plus the exact headers the client must send for the signature to verify.</summary>
public sealed record PresignedUrl(Uri Url, string Method, IReadOnlyDictionary<string, string> RequiredHeaders, DateTimeOffset ExpiresAt);

/// <summary>
/// Signs direct-to-object-storage URLs. The API never proxies file bytes (CLAUDE.md §2):
/// implementations only compute signatures and perform no network I/O.
/// </summary>
public interface IObjectStorageSigner
{
    /// <summary>PUT URL bound to the exact Content-Type and Content-Length (both are signed headers).</summary>
    PresignedUrl CreateUploadUrl(string objectKey, string contentType, long contentLength, TimeSpan ttl);

    /// <summary>GET URL whose response is served with an inline Content-Disposition for <paramref name="fileName"/>.</summary>
    PresignedUrl CreateDownloadUrl(string objectKey, string fileName, TimeSpan ttl);
}
