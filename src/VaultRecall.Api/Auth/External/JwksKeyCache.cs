using System.Collections.Concurrent;
using System.Collections.Frozen;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.Tokens;

namespace VaultRecall.Api.Auth.External;

/// <summary>Signing keys of one provider could not be obtained at all (never fetched successfully).</summary>
internal sealed class JwksUnavailableException(string provider, Exception? inner = null)
    : Exception($"JWKS for '{provider}' is unavailable.", inner);

/// <summary>
/// Provider JWKS in <see cref="IMemoryCache"/> (sized entries; the cache is capped process-wide). Freshness comes from
/// <c>Cache-Control: max-age</c> clamped to [1 h, 24 h]. Unknown <c>kid</c> or stale keys trigger a single-flight
/// refresh at most once per <see cref="AuthOptions.JwksRefreshCooldown"/> per provider; on fetch failure the last good
/// keys stay usable for a further 24 h (stale-if-error).
/// </summary>
internal sealed class JwksKeyCache(
    IHttpClientFactory httpFactory, IMemoryCache cache, IOptions<AuthOptions> options, TimeProvider time,
    ILogger<JwksKeyCache> log)
{
    public const string HttpClientName = "auth-jwks";
    public const int MaxResponseBytes = 64 * 1024;
    private const int MaxKeys = 32;
    private static readonly TimeSpan MinTtl = TimeSpan.FromHours(1);
    private static readonly TimeSpan MaxTtl = TimeSpan.FromHours(24);
    private static readonly TimeSpan StaleGrace = TimeSpan.FromHours(24);

    private readonly ConcurrentDictionary<string, SourceState> _states = new(StringComparer.Ordinal);

    public async ValueTask<SecurityKey?> GetSigningKeyAsync(string provider, Uri jwksUri, string kid, CancellationToken ct)
    {
        var cacheKey = "jwks:" + provider;
        if (cache.TryGetValue(cacheKey, out JwksSnapshot? snap) && snap!.IsFresh(time) && snap.Keys.TryGetValue(kid, out var hit))
        {
            return hit;
        }

        var state = _states.GetOrAdd(provider, static _ => new SourceState());
        await state.Gate.WaitAsync(ct);
        try
        {
            cache.TryGetValue(cacheKey, out snap);
            if (snap is not null && snap.IsFresh(time) && snap.Keys.TryGetValue(kid, out hit))
            {
                return hit; // refreshed by a concurrent caller
            }

            var now = time.GetUtcNow().UtcTicks;
            if (now - state.LastAttemptTicks >= options.Value.JwksRefreshCooldown.Ticks)
            {
                state.LastAttemptTicks = now;
                snap = await FetchAsync(provider, jwksUri, cacheKey, ct) ?? snap;
            }

            return snap is null ? throw new JwksUnavailableException(provider) : snap.Keys.GetValueOrDefault(kid);
        }
        finally
        {
            state.Gate.Release();
        }
    }

    private async Task<JwksSnapshot?> FetchAsync(string provider, Uri jwksUri, string cacheKey, CancellationToken ct)
    {
        try
        {
            using var http = httpFactory.CreateClient(HttpClientName);
            using var response = await http.GetAsync(jwksUri, ct); // buffered; bounded by MaxResponseContentBufferSize
            response.EnsureSuccessStatusCode();
            var json = await response.Content.ReadAsStringAsync(ct);
            if (json.Length > MaxResponseBytes)
            {
                throw new InvalidDataException("JWKS document too large.");
            }

            var keys = ParseKeys(json);
            var ttl = response.Headers.CacheControl?.MaxAge ?? MinTtl;
            ttl = ttl < MinTtl ? MinTtl : ttl > MaxTtl ? MaxTtl : ttl;
            var snap = new JwksSnapshot(keys, time.GetUtcNow() + ttl);
            cache.Set(cacheKey, snap, new MemoryCacheEntryOptions
            {
                AbsoluteExpirationRelativeToNow = ttl + StaleGrace,
                Size = json.Length,
                Priority = CacheItemPriority.High,
            });
            log.LogInformation("Fetched {Count} JWKS keys for {Provider}; fresh for {Ttl}", keys.Count, provider, ttl);
            return snap;
        }
        catch (Exception ex) when (ex is not OperationCanceledException || !ct.IsCancellationRequested)
        {
            log.LogWarning(ex, "JWKS refresh for {Provider} failed; keeping cached keys if any.", provider);
            return null;
        }
    }

    /// <summary>RSA signing keys only (kty=RSA, use=sig|absent, alg=RS256|absent, >= 2048-bit, non-empty kid).</summary>
    internal static FrozenDictionary<string, SecurityKey> ParseKeys(string json)
    {
        var set = new JsonWebKeySet(json);
        var keys = new Dictionary<string, SecurityKey>(StringComparer.Ordinal);
        foreach (var k in set.Keys)
        {
            if (keys.Count == MaxKeys
                || !string.Equals(k.Kty, JsonWebAlgorithmsKeyTypes.RSA, StringComparison.Ordinal)
                || string.IsNullOrEmpty(k.Kid)
                || string.IsNullOrEmpty(k.N) || string.IsNullOrEmpty(k.E)
                || (k.Use is { Length: > 0 } && !string.Equals(k.Use, JsonWebKeyUseNames.Sig, StringComparison.Ordinal))
                || (k.Alg is { Length: > 0 } && !string.Equals(k.Alg, SecurityAlgorithms.RsaSha256, StringComparison.Ordinal))
                || Base64UrlEncoder.DecodeBytes(k.N).Length * 8 < JwtOptions.MinRsaKeyBits)
            {
                continue;
            }

            keys[k.Kid] = k;
        }

        if (keys.Count == 0)
        {
            throw new InvalidDataException("JWKS contains no usable RS256 keys.");
        }

        return keys.ToFrozenDictionary(StringComparer.Ordinal);
    }

    private sealed record JwksSnapshot(FrozenDictionary<string, SecurityKey> Keys, DateTimeOffset FreshUntil)
    {
        public bool IsFresh(TimeProvider time) => time.GetUtcNow() < FreshUntil;
    }

    private sealed class SourceState
    {
        public SemaphoreSlim Gate { get; } = new(1, 1);

        /// <summary>Only read/written while holding <see cref="Gate"/>.</summary>
        public long LastAttemptTicks { get; set; } = long.MinValue / 2;
    }
}
