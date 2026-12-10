using System.Collections.Frozen;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Options;
using Npgsql;
using NpgsqlTypes;

namespace VaultRecall.Modules.Billing.AdMob;

public sealed class AdMobOptions
{
    public const string SectionName = "Billing:AdMob";
    public const string HttpClientName = "admob-ssv-keys";

    public Uri KeysUrl { get; set; } = new("https://www.gstatic.com/admob/reward/verifier-keys.json");

    /// <summary>Normal key refresh period (Google rotates keys rarely).</summary>
    public TimeSpan KeyCacheTtl { get; set; } = TimeSpan.FromHours(24);

    /// <summary>Minimum gap between key fetches: unknown key_id spam cannot drive outbound HTTP.</summary>
    public TimeSpan RefreshCooldown { get; set; } = TimeSpan.FromMinutes(5);

    /// <summary>DEVELOPMENT ONLY: accept callbacks without a valid signature. Ignored outside Development.</summary>
    public bool DevSkipSignature { get; set; }
}

/// <summary>Google's published SSV verifier keys (SubjectPublicKeyInfo DER, ECDSA P-256).</summary>
public interface IAdMobKeyProvider
{
    ValueTask<byte[]?> GetKeyAsync(long keyId, CancellationToken ct);
}

/// <summary>
/// Immutable key snapshot + single-flight refresh. An unknown key_id forces a refresh at most once per
/// <see cref="AdMobOptions.RefreshCooldown"/>; failed fetches also respect the cooldown and keep the last good keys.
/// Raw SPKI bytes are cached (not ECDsa instances, which are not thread-safe).
/// </summary>
internal sealed class GoogleAdMobKeyProvider(
    IHttpClientFactory httpFactory, IOptions<AdMobOptions> options, TimeProvider time, ILogger<GoogleAdMobKeyProvider> log)
    : IAdMobKeyProvider
{
    private const int MaxResponseBytes = 64 * 1024;
    private readonly SemaphoreSlim _gate = new(1, 1);
    private volatile FrozenDictionary<long, byte[]> _keys = FrozenDictionary<long, byte[]>.Empty;
    private long _fetchedAtTicks; // UTC ticks; long + Volatile avoids torn DateTimeOffset reads on the lock-free path
    private long _lastAttemptTicks;

    public async ValueTask<byte[]?> GetKeyAsync(long keyId, CancellationToken ct)
    {
        var o = options.Value;
        if (IsFresh(o) && _keys.TryGetValue(keyId, out var cached))
        {
            return cached;
        }

        await _gate.WaitAsync(ct);
        try
        {
            if (IsFresh(o) && _keys.TryGetValue(keyId, out cached))
            {
                return cached; // refreshed by a concurrent caller
            }

            var now = time.GetUtcNow().UtcTicks;
            if (now - Volatile.Read(ref _lastAttemptTicks) >= o.RefreshCooldown.Ticks)
            {
                Volatile.Write(ref _lastAttemptTicks, now);
                await RefreshAsync(o, ct);
            }

            return _keys.GetValueOrDefault(keyId); // stale-but-known keys stay usable if Google is unreachable
        }
        finally
        {
            _gate.Release();
        }
    }

    private async Task RefreshAsync(AdMobOptions o, CancellationToken ct)
    {
        try
        {
            using var http = httpFactory.CreateClient(AdMobOptions.HttpClientName);
            using var response = await http.GetAsync(o.KeysUrl, HttpCompletionOption.ResponseHeadersRead, ct);
            response.EnsureSuccessStatusCode();
            if (response.Content.Headers.ContentLength > MaxResponseBytes)
            {
                throw new InvalidDataException("AdMob key list too large.");
            }

            await using var stream = await response.Content.ReadAsStreamAsync(ct);
            using var doc = await JsonDocument.ParseAsync(new BoundedStream(stream, MaxResponseBytes), default, ct);
            _keys = ParseKeys(doc.RootElement);
            Volatile.Write(ref _fetchedAtTicks, time.GetUtcNow().UtcTicks);
        }
        catch (Exception ex) when (ex is not OperationCanceledException || !ct.IsCancellationRequested)
        {
            log.LogWarning(ex, "AdMob SSV key refresh failed; keeping {Count} cached keys.", _keys.Count);
        }
    }

    private bool IsFresh(AdMobOptions o) => time.GetUtcNow().UtcTicks - Volatile.Read(ref _fetchedAtTicks) < o.KeyCacheTtl.Ticks;

    /// <summary>Parses <c>{"keys":[{"keyId":123,"base64":"MFkw..."}]}</c>; every key is import-checked.</summary>
    internal static FrozenDictionary<long, byte[]> ParseKeys(JsonElement root)
    {
        var keys = new Dictionary<long, byte[]>();
        foreach (var k in root.GetProperty("keys").EnumerateArray())
        {
            var id = k.GetProperty("keyId").GetInt64();
            var spki = Convert.FromBase64String(k.GetProperty("base64").GetString() ?? "");
            using var ecdsa = ECDsa.Create();
            ecdsa.ImportSubjectPublicKeyInfo(spki, out _);
            if (ecdsa.KeySize != 256)
            {
                throw new CryptographicException($"AdMob key {id} is not P-256.");
            }

            keys[id] = spki;
        }

        return keys.ToFrozenDictionary();
    }

    private sealed class BoundedStream(Stream inner, long max) : Stream
    {
        private long _read;

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => _read; set => throw new NotSupportedException(); }

        public override int Read(byte[] buffer, int offset, int count) => Track(inner.Read(buffer, offset, count));

        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default) =>
            Track(await inner.ReadAsync(buffer, cancellationToken));

        public override void Flush()
        {
        }

        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();

        private int Track(int n)
        {
            _read += n;
            return _read > max ? throw new InvalidDataException("AdMob key list too large.") : n;
        }
    }
}

public sealed record SsvCallback(
    string TransactionId, string? UserId, string? CustomData, string? AdUnit, string? RewardItem, int RewardAmount);

public enum SsvStatus
{
    Valid,
    Malformed,
    InvalidSignature,
    UnknownKey,
}

public sealed record SsvVerification(SsvStatus Status, SsvCallback? Callback);

/// <summary>
/// Google AdMob rewarded-ad Server-Side Verification. Mirrors Google's reference verifier (Tink RewardedAdsVerifier):
/// the signed message is the URL-DECODED query string up to (excluding) "&amp;signature=" — key_id, which Google
/// always appends after signature, is therefore excluded too. Signature: URL-safe Base64 DER ECDSA-SHA256 (P-256).
/// </summary>
public sealed class AdMobSsvVerifier(IAdMobKeyProvider keys, IOptions<AdMobOptions> options, IHostEnvironment env)
{
    private const string SignatureMarker = "&signature=";
    private const int MaxQueryLength = 4096;

    private readonly bool _skipSignature = options.Value.DevSkipSignature && env.IsDevelopment();

    public async ValueTask<SsvVerification> VerifyAsync(string? rawQuery, CancellationToken ct)
    {
        var query = (rawQuery ?? "").TrimStart('?');
        if (query.Length is 0 or > MaxQueryLength)
        {
            return new SsvVerification(SsvStatus.Malformed, null);
        }

        var p = ParseQuery(query);
        var callback = ToCallback(p);
        if (callback is null)
        {
            return new SsvVerification(SsvStatus.Malformed, null);
        }

        if (_skipSignature)
        {
            return new SsvVerification(SsvStatus.Valid, callback);
        }

        var content = GetSignedContent(query);
        if (content is null
            || !p.TryGetValue("key_id", out var keyIdText)
            || !long.TryParse(keyIdText, NumberStyles.None, CultureInfo.InvariantCulture, out var keyId)
            || !TryDecodeBase64Url(p.GetValueOrDefault("signature"), out var signature))
        {
            return new SsvVerification(SsvStatus.Malformed, null);
        }

        var spki = await keys.GetKeyAsync(keyId, ct);
        if (spki is null)
        {
            return new SsvVerification(SsvStatus.UnknownKey, null);
        }

        return Verify(spki, content, signature)
            ? new SsvVerification(SsvStatus.Valid, callback)
            : new SsvVerification(SsvStatus.InvalidSignature, null);
    }

    /// <summary>URL-decoded bytes before "&amp;signature=" (null when the marker is missing or first).</summary>
    public static string? GetSignedContent(string rawQuery)
    {
        var query = rawQuery.TrimStart('?');
        var i = query.IndexOf(SignatureMarker, StringComparison.Ordinal);
        return i <= 0 ? null : Uri.UnescapeDataString(query[..i]);
    }

    internal static bool Verify(byte[] spki, string content, byte[] derSignature)
    {
        try
        {
            using var ecdsa = ECDsa.Create();
            ecdsa.ImportSubjectPublicKeyInfo(spki, out _);
            return ecdsa.VerifyData(Encoding.UTF8.GetBytes(content), derSignature, HashAlgorithmName.SHA256,
                DSASignatureFormat.Rfc3279DerSequence);
        }
        catch (CryptographicException)
        {
            return false;
        }
    }

    internal static Dictionary<string, string> ParseQuery(string query)
    {
        var result = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var part in query.Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            var eq = part.IndexOf('=', StringComparison.Ordinal);
            var name = Uri.UnescapeDataString(eq < 0 ? part : part[..eq]);
            var value = eq < 0 ? "" : Uri.UnescapeDataString(part[(eq + 1)..]);
            result.TryAdd(name, value); // first occurrence wins: no parameter smuggling past the signed prefix
        }

        return result;
    }

    private static SsvCallback? ToCallback(Dictionary<string, string> p)
    {
        if (!p.TryGetValue("transaction_id", out var tx) || tx.Length is 0 or > 128)
        {
            return null;
        }

        _ = int.TryParse(p.GetValueOrDefault("reward_amount"), NumberStyles.None, CultureInfo.InvariantCulture, out var amount);
        return new SsvCallback(tx, p.GetValueOrDefault("user_id"), p.GetValueOrDefault("custom_data"),
            p.GetValueOrDefault("ad_unit"), p.GetValueOrDefault("reward_item"), amount);
    }

    private static bool TryDecodeBase64Url(string? value, out byte[] bytes)
    {
        bytes = [];
        if (string.IsNullOrEmpty(value) || value.Length > 512)
        {
            return false;
        }

        var s = value.Replace('-', '+').Replace('_', '/');
        s = s.PadRight(s.Length + ((4 - (s.Length % 4)) % 4), '=');
        try
        {
            bytes = Convert.FromBase64String(s);
            return true;
        }
        catch (FormatException)
        {
            return false;
        }
    }
}

public sealed class AdRewardService(NpgsqlDataSource db)
{
    /// <summary>Idempotent on transaction_id: "granted" once, then "duplicate".</summary>
    public async ValueTask<string> GrantAsync(string transactionId, Guid userId, string kind, string? adUnit, CancellationToken ct)
    {
        await using var cmd = db.CreateCommand("SELECT public.fn_billing_grant_ad_reward($1, $2, $3, $4, $5)");
        cmd.Parameters.Add(new NpgsqlParameter { Value = transactionId, NpgsqlDbType = NpgsqlDbType.Text });
        cmd.Parameters.Add(new NpgsqlParameter { Value = userId, NpgsqlDbType = NpgsqlDbType.Uuid });
        cmd.Parameters.Add(new NpgsqlParameter { Value = kind, NpgsqlDbType = NpgsqlDbType.Text });
        cmd.Parameters.Add(new NpgsqlParameter { Value = (object?)adUnit ?? DBNull.Value, NpgsqlDbType = NpgsqlDbType.Text });
        cmd.Parameters.Add(new NpgsqlParameter { Value = CreditKinds.MaxBalance, NpgsqlDbType = NpgsqlDbType.Integer });
        return (string)(await cmd.ExecuteScalarAsync(ct))!;
    }
}
