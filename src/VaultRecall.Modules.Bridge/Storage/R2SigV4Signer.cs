using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Extensions.Options;

namespace VaultRecall.Modules.Bridge.Storage;

/// <summary>
/// Dependency-free AWS Signature V4 query-string presigner for Cloudflare R2 (S3-compatible, region "auto").
/// Path-style URLs: https://{account}.r2.cloudflarestorage.com/{bucket}/{key}.
/// </summary>
public sealed class R2SigV4Signer(IOptions<R2Options> options, TimeProvider time) : IObjectStorageSigner
{
    private const string Algorithm = "AWS4-HMAC-SHA256";
    private const string Region = "auto";
    private const string Service = "s3";
    private const string UnsignedPayload = "UNSIGNED-PAYLOAD";
    private static readonly TimeSpan MaxTtl = TimeSpan.FromDays(7);

    private readonly R2Options _o = options.Value;
    private readonly string _host = options.Value.AccountId + ".r2.cloudflarestorage.com";

    public PresignedUrl CreateUploadUrl(string objectKey, string contentType, long contentLength, TimeSpan ttl)
    {
        var length = contentLength.ToString(CultureInfo.InvariantCulture);
        var headers = new SortedDictionary<string, string>(StringComparer.Ordinal)
        {
            ["content-length"] = length,
            ["content-type"] = contentType,
            ["host"] = _host,
        };

        var required = new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["Content-Type"] = contentType,
            ["Content-Length"] = length,
        };

        return Sign("PUT", objectKey, headers, extraQuery: null, ttl, required);
    }

    public PresignedUrl CreateDownloadUrl(string objectKey, string fileName, TimeSpan ttl)
    {
        var headers = new SortedDictionary<string, string>(StringComparer.Ordinal) { ["host"] = _host };
        var query = new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["response-content-disposition"] = ContentDisposition.Inline(fileName),
        };

        return Sign("GET", objectKey, headers, query, ttl, new Dictionary<string, string>());
    }

    private PresignedUrl Sign(
        string method,
        string objectKey,
        SortedDictionary<string, string> signedHeaders,
        Dictionary<string, string>? extraQuery,
        TimeSpan ttl,
        IReadOnlyDictionary<string, string> requiredHeaders)
    {
        if (ttl <= TimeSpan.Zero || ttl > MaxTtl)
        {
            throw new ArgumentOutOfRangeException(nameof(ttl), "SigV4 presign TTL must be within (0, 7 days].");
        }

        var now = time.GetUtcNow();
        var amzDate = now.ToString("yyyyMMdd'T'HHmmss'Z'", CultureInfo.InvariantCulture);
        var dateStamp = amzDate[..8];
        var scope = $"{dateStamp}/{Region}/{Service}/aws4_request";
        var signedHeaderNames = string.Join(';', signedHeaders.Keys);

        var query = new SortedDictionary<string, string>(StringComparer.Ordinal)
        {
            ["X-Amz-Algorithm"] = Algorithm,
            ["X-Amz-Credential"] = $"{_o.AccessKeyId}/{scope}",
            ["X-Amz-Date"] = amzDate,
            ["X-Amz-Expires"] = ((long)ttl.TotalSeconds).ToString(CultureInfo.InvariantCulture),
            ["X-Amz-SignedHeaders"] = signedHeaderNames,
        };
        if (extraQuery is not null)
        {
            foreach (var (k, v) in extraQuery)
            {
                query[k] = v;
            }
        }

        // All keys used here are RFC 3986 unreserved, so sorting raw keys equals sorting encoded keys.
        var canonicalQuery = string.Join('&', query.Select(kv => $"{Uri.EscapeDataString(kv.Key)}={Uri.EscapeDataString(kv.Value)}"));
        var canonicalUri = "/" + Uri.EscapeDataString(_o.Bucket) + "/" + EncodeKey(objectKey);
        var canonicalHeaders = string.Concat(signedHeaders.Select(kv => $"{kv.Key}:{kv.Value.Trim()}\n"));

        var canonicalRequest = $"{method}\n{canonicalUri}\n{canonicalQuery}\n{canonicalHeaders}\n{signedHeaderNames}\n{UnsignedPayload}";
        var stringToSign = $"{Algorithm}\n{amzDate}\n{scope}\n{Hex(SHA256.HashData(Encoding.UTF8.GetBytes(canonicalRequest)))}";

        var signingKey = Hmac(Hmac(Hmac(Hmac(Encoding.UTF8.GetBytes("AWS4" + _o.SecretAccessKey), dateStamp), Region), Service), "aws4_request");
        var signature = Hex(Hmac(signingKey, stringToSign));

        var url = new Uri($"https://{_host}{canonicalUri}?{canonicalQuery}&X-Amz-Signature={signature}");
        return new PresignedUrl(url, method, requiredHeaders, now + ttl);
    }

    private static string EncodeKey(string key) => string.Join('/', key.Split('/').Select(Uri.EscapeDataString));

    private static byte[] Hmac(byte[] key, string data) => HMACSHA256.HashData(key, Encoding.UTF8.GetBytes(data));

    private static string Hex(byte[] bytes) => Convert.ToHexStringLower(bytes);
}

internal static class ContentDisposition
{
    /// <summary>RFC 6266: ASCII fallback + RFC 5987 UTF-8 filename* for Turkish/Unicode names.</summary>
    public static string Inline(string fileName)
    {
        var ascii = string.Create(fileName.Length, fileName, static (span, src) =>
        {
            for (var i = 0; i < src.Length; i++)
            {
                var c = src[i];
                span[i] = c is >= ' ' and <= '~' and not '"' and not '\\' ? c : '_';
            }
        });

        return $"inline; filename=\"{ascii}\"; filename*=UTF-8''{Uri.EscapeDataString(fileName)}";
    }
}
