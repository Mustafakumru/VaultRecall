using System.Net;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.Logging.Abstractions;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;
using VaultRecall.Api.Auth;
using VaultRecall.Api.Auth.External;
using Xunit;

namespace VaultRecall.Api.Tests;

public sealed class IdTokenValidatorTests : IDisposable
{
    private const string GoogleClient = "123-test.apps.googleusercontent.com";
    private const string AppleClient = "com.vaultrecall.app";
    private const string GoogleIss = "https://accounts.google.com";
    private const string AppleIss = "https://appleid.apple.com";

    private readonly TestSigningKey _k1 = new("k1");
    private readonly TestSigningKey _k2 = new("k2");
    private readonly StubJwksHandler _http = new();
    private readonly ManualTimeProvider _time = new();
    private readonly MemoryCache _cache = new(new MemoryCacheOptions { SizeLimit = AuthModule.MemoryCacheSizeLimitBytes });
    private readonly AuthOptions _options = new();
    private readonly GoogleIdTokenValidator _google;
    private readonly AppleIdTokenValidator _apple;

    public IdTokenValidatorTests()
    {
        _options.Google.ClientIds = [GoogleClient];
        _options.Apple.ClientIds = [AppleClient];
        var opts = Options.Create(_options);
        var env = new TestHostEnvironment("Production");
        var jwks = new JwksKeyCache(new StubHttpClientFactory(_http), _cache, opts, _time, NullLogger<JwksKeyCache>.Instance);
        _google = new GoogleIdTokenValidator(jwks, opts, env, NullLogger<GoogleIdTokenValidator>.Instance);
        _apple = new AppleIdTokenValidator(jwks, opts, env, NullLogger<AppleIdTokenValidator>.Instance);
        _http.Respond = () => StubJwksHandler.Json(TestSigningKey.Jwks(_k1), TimeSpan.FromHours(6));
    }

    public void Dispose()
    {
        _k1.Dispose();
        _k2.Dispose();
        _cache.Dispose();
        _http.Dispose();
    }

    private static Dictionary<string, object> Claims(string iss, string aud, string sub = "user-1", params (string, object)[] extra)
    {
        var d = new Dictionary<string, object> { ["iss"] = iss, ["aud"] = aud, ["sub"] = sub };
        foreach (var (k, v) in extra)
        {
            d[k] = v;
        }

        return d;
    }

    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task Google_valid_token_yields_identity_with_verified_email()
    {
        var token = _k1.Sign(Claims(GoogleIss, GoogleClient, "g-42", ("email", "a@example.com"), ("email_verified", true)));

        var id = await _google.ValidateAsync(token, null, Ct);

        Assert.Equal(new ExternalIdentity("google", "g-42", "a@example.com"), id);
    }

    [Fact]
    public async Task Google_legacy_issuer_without_scheme_is_accepted()
    {
        var id = await _google.ValidateAsync(_k1.Sign(Claims("accounts.google.com", GoogleClient)), null, Ct);
        Assert.NotNull(id);
    }

    [Fact]
    public async Task Unverified_email_is_dropped()
    {
        var token = _k1.Sign(Claims(GoogleIss, GoogleClient, "g-1", ("email", "a@example.com"), ("email_verified", false)));
        Assert.Null((await _google.ValidateAsync(token, null, Ct))!.Email);
    }

    [Fact]
    public async Task Apple_string_email_verified_is_accepted()
    {
        var token = _k1.Sign(Claims(AppleIss, AppleClient, "a-1", ("email", "x@privaterelay.appleid.com"), ("email_verified", "true")));
        Assert.Equal("x@privaterelay.appleid.com", (await _apple.ValidateAsync(token, null, Ct))!.Email);
    }

    [Theory]
    [InlineData("https://evil.example.com", GoogleClient)]
    [InlineData(GoogleIss, "other-client")]
    [InlineData(AppleIss, GoogleClient)] // Apple issuer on the Google endpoint
    public async Task Wrong_issuer_or_audience_is_rejected(string iss, string aud)
    {
        Assert.Null(await _google.ValidateAsync(_k1.Sign(Claims(iss, aud)), null, Ct));
    }

    [Fact]
    public async Task Google_token_is_rejected_by_apple_validator()
    {
        Assert.Null(await _apple.ValidateAsync(_k1.Sign(Claims(GoogleIss, GoogleClient)), null, Ct));
    }

    [Fact]
    public async Task Expired_token_beyond_clock_skew_is_rejected()
    {
        var token = _k1.Sign(Claims(GoogleIss, GoogleClient), expires: DateTimeOffset.UtcNow.AddSeconds(-90));
        Assert.Null(await _google.ValidateAsync(token, null, Ct));
    }

    [Fact]
    public async Task Token_signed_by_foreign_key_with_known_kid_is_rejected()
    {
        var forged = _k2.Sign(Claims(GoogleIss, GoogleClient), kidOverride: "k1");
        Assert.Null(await _google.ValidateAsync(forged, null, Ct));
    }

    [Fact]
    public async Task Alg_none_and_hs256_confusion_are_rejected()
    {
        static string B64(string s) => Base64UrlEncoder.Encode(Encoding.UTF8.GetBytes(s));
        var payload = B64($$"""{"iss":"{{GoogleIss}}","aud":"{{GoogleClient}}","sub":"x","exp":{{DateTimeOffset.UtcNow.AddMinutes(5).ToUnixTimeSeconds()}}}""");
        var none = B64("""{"alg":"none","kid":"k1","typ":"JWT"}""") + "." + payload + ".";
        Assert.Null(await _google.ValidateAsync(none, null, Ct));

        var hs = new JsonWebTokenHandler().CreateToken(new SecurityTokenDescriptor
        {
            Claims = Claims(GoogleIss, GoogleClient),
            Expires = DateTime.UtcNow.AddMinutes(5),
            SigningCredentials = new SigningCredentials(
                new SymmetricSecurityKey(RandomNumberGenerator.GetBytes(32)) { KeyId = "k1" }, SecurityAlgorithms.HmacSha256),
        });
        Assert.Null(await _google.ValidateAsync(hs, null, Ct));
    }

    [Theory]
    [InlineData("")]
    [InlineData("not-a-jwt")]
    [InlineData("dev:someone")] // dev tokens are never accepted outside Development
    public async Task Garbage_is_rejected(string token)
    {
        Assert.Null(await _google.ValidateAsync(token, null, Ct));
    }

    [Fact]
    public async Task Unknown_kid_refreshes_once_per_cooldown_then_accepts_rotated_key()
    {
        Assert.NotNull(await _google.ValidateAsync(_k1.Sign(Claims(GoogleIss, GoogleClient)), null, Ct));
        Assert.Equal(1, _http.Requests);

        // Provider rotates to k2; a k2 token arrives: one forced refresh is allowed only after the cooldown.
        _http.Respond = () => StubJwksHandler.Json(TestSigningKey.Jwks(_k1, _k2), TimeSpan.FromHours(6));
        var k2Token = _k2.Sign(Claims(GoogleIss, GoogleClient));
        _time.Advance(_options.JwksRefreshCooldown); // the initial fetch consumed the cooldown window
        Assert.NotNull(await _google.ValidateAsync(k2Token, null, Ct));
        Assert.Equal(2, _http.Requests);

        // Unknown-kid spam within the cooldown triggers no further HTTP.
        var bogus = _k2.Sign(Claims(GoogleIss, GoogleClient), kidOverride: "nope");
        for (var i = 0; i < 5; i++)
        {
            Assert.Null(await _google.ValidateAsync(bogus, null, Ct));
        }

        Assert.Equal(2, _http.Requests);

        _time.Advance(_options.JwksRefreshCooldown);
        Assert.Null(await _google.ValidateAsync(bogus, null, Ct));
        Assert.Equal(3, _http.Requests);
    }

    [Fact]
    public async Task Concurrent_unknown_kid_requests_fetch_once()
    {
        var token = _k1.Sign(Claims(GoogleIss, GoogleClient));
        var results = await Task.WhenAll(Enumerable.Range(0, 16).Select(_ => _google.ValidateAsync(token, null, Ct).AsTask()));
        Assert.All(results, Assert.NotNull);
        Assert.Equal(1, _http.Requests);
    }

    [Fact]
    public async Task Stale_keys_survive_a_failed_refresh()
    {
        var token = _k1.Sign(Claims(GoogleIss, GoogleClient));
        Assert.NotNull(await _google.ValidateAsync(token, null, Ct));

        _time.Advance(TimeSpan.FromHours(7)); // past max-age (6 h)
        _http.Respond = () => new HttpResponseMessage(HttpStatusCode.InternalServerError);
        Assert.NotNull(await _google.ValidateAsync(token, null, Ct));
        Assert.Equal(2, _http.Requests);
    }

    [Fact]
    public async Task No_keys_ever_fetched_throws_unavailable()
    {
        _http.Respond = () => new HttpResponseMessage(HttpStatusCode.ServiceUnavailable);
        await Assert.ThrowsAsync<JwksUnavailableException>(
            async () => await _google.ValidateAsync(_k1.Sign(Claims(GoogleIss, GoogleClient)), null, Ct));
    }

    [Fact]
    public async Task Disabled_provider_rejects_without_fetching()
    {
        _options.Apple.ClientIds = [];
        Assert.Null(await _apple.ValidateAsync(_k1.Sign(Claims(AppleIss, AppleClient)), null, Ct));
        Assert.Equal(0, _http.Requests);
    }

    [Fact]
    public async Task Apple_nonce_raw_and_sha256_forms_must_match()
    {
        const string nonce = "n-0123456789";
        var sha = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(nonce)));

        Assert.NotNull(await _apple.ValidateAsync(_k1.Sign(Claims(AppleIss, AppleClient, "a", ("nonce", sha))), nonce, Ct));
        Assert.NotNull(await _apple.ValidateAsync(_k1.Sign(Claims(AppleIss, AppleClient, "a", ("nonce", nonce))), nonce, Ct));
        Assert.Null(await _apple.ValidateAsync(_k1.Sign(Claims(AppleIss, AppleClient, "a", ("nonce", "other"))), nonce, Ct));
        Assert.Null(await _apple.ValidateAsync(_k1.Sign(Claims(AppleIss, AppleClient, "a")), nonce, Ct)); // nonce missing
        // No client nonce: a token nonce cannot be checked and is ignored.
        Assert.NotNull(await _apple.ValidateAsync(_k1.Sign(Claims(AppleIss, AppleClient, "a", ("nonce", sha))), null, Ct));
    }

    [Fact]
    public void Jwks_parser_skips_non_rsa_short_and_encryption_keys()
    {
        using var small = RSA.Create(1024);
        var p = small.ExportParameters(false);
        var json = $$"""
            {"keys":[
              {{_k1.JwkJson()}},
              {"kty":"EC","kid":"ec","crv":"P-256","x":"AA","y":"AA"},
              {"kty":"RSA","kid":"short","n":"{{Base64UrlEncoder.Encode(p.Modulus)}}","e":"AQAB"},
              {{_k2.JwkJson().Replace("\"use\":\"sig\"", "\"use\":\"enc\"", StringComparison.Ordinal)}}
            ]}
            """;
        Assert.Equal(["k1"], JwksKeyCache.ParseKeys(json).Keys);
        Assert.Throws<InvalidDataException>(() => JwksKeyCache.ParseKeys("""{"keys":[]}"""));
    }
}
