using System.Net;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Extensions.Logging.Abstractions;
using Microsoft.Extensions.Options;
using VaultRecall.Modules.Billing.AdMob;
using Xunit;

namespace VaultRecall.Modules.Billing.Tests;

public sealed class AdMobSsvTests : IDisposable
{
    private const long KeyId = 3335741209;
    private const string UserId = "0193a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b";
    private readonly ECDsa _google = ECDsa.Create(ECCurve.NamedCurves.nistP256);

    public void Dispose() => _google.Dispose();

    // Google SSV format: params alphabetical, signature then key_id always LAST. Values are percent-encoded.
    private const string EncodedPrefix =
        "ad_network=5450213213286189855&ad_unit=1234567890&custom_data=bridge%5Fbatch%3Av%201" +
        "&reward_amount=1&reward_item=Reward&timestamp=1765000000000&transaction_id=a1b2c3d4e5f6&user_id=" + UserId;

    private string SignedQuery(string? signContent = null)
    {
        var content = signContent ?? Uri.UnescapeDataString(EncodedPrefix);
        var sig = _google.SignData(Encoding.UTF8.GetBytes(content), HashAlgorithmName.SHA256, DSASignatureFormat.Rfc3279DerSequence);
        var b64Url = Convert.ToBase64String(sig).TrimEnd('=').Replace('+', '-').Replace('/', '_');
        return $"?{EncodedPrefix}&signature={b64Url}&key_id={KeyId}";
    }

    private AdMobSsvVerifier Verifier(string env = "Production", bool devSkip = false, IAdMobKeyProvider? keys = null) =>
        new(keys ?? new StaticKeys(KeyId, _google.ExportSubjectPublicKeyInfo()),
            Options.Create(new AdMobOptions { DevSkipSignature = devSkip }), new TestHostEnvironment(env));

    [Fact]
    public void SignedContent_IsDecodedPrefixBeforeSignature_ExcludingTrailingKeyId()
    {
        var content = AdMobSsvVerifier.GetSignedContent(
            "ad_network=54&custom_data=a%20b%26c&user_id=1234567&signature=MEUCIQ_x-y&key_id=1268887");
        Assert.Equal("ad_network=54&custom_data=a b&c&user_id=1234567", content);
    }

    [Theory]
    [InlineData("signature=abc&key_id=1")]   // marker must be preceded by '&' content
    [InlineData("ad_network=54&key_id=1")]   // no signature
    public void SignedContent_MissingMarker_IsNull(string query)
    {
        Assert.Null(AdMobSsvVerifier.GetSignedContent(query));
    }

    [Fact]
    public async Task ValidGoogleSignature_Verifies_AndExposesDecodedFields()
    {
        var v = await Verifier().VerifyAsync(SignedQuery(), TestContext.Current.CancellationToken);
        Assert.Equal(SsvStatus.Valid, v.Status);
        Assert.Equal("a1b2c3d4e5f6", v.Callback!.TransactionId);
        Assert.Equal(UserId, v.Callback.UserId);
        Assert.Equal("bridge_batch:v 1", v.Callback.CustomData);
        Assert.Equal(1, v.Callback.RewardAmount);
    }

    [Fact]
    public async Task SignatureOverRawEncodedBytes_IsRejected_ProvingDecodeBeforeVerify()
    {
        var v = await Verifier().VerifyAsync(SignedQuery(signContent: EncodedPrefix), TestContext.Current.CancellationToken);
        Assert.Equal(SsvStatus.InvalidSignature, v.Status);
    }

    [Fact]
    public async Task TamperedUserId_IsRejected()
    {
        var tampered = SignedQuery().Replace(UserId, "0193a1b2-c3d4-7e5f-8a9b-000000000000", StringComparison.Ordinal);
        Assert.Equal(SsvStatus.InvalidSignature, (await Verifier().VerifyAsync(tampered, TestContext.Current.CancellationToken)).Status);
    }

    [Fact]
    public async Task UnknownKeyId_IsRejected()
    {
        var q = SignedQuery().Replace($"key_id={KeyId}", "key_id=42", StringComparison.Ordinal);
        Assert.Equal(SsvStatus.UnknownKey, (await Verifier().VerifyAsync(q, TestContext.Current.CancellationToken)).Status);
    }

    [Fact]
    public async Task DevSkipSignature_OnlyHonouredInDevelopment()
    {
        var unsigned = "?" + EncodedPrefix;
        var ct = TestContext.Current.CancellationToken;
        Assert.Equal(SsvStatus.Valid, (await Verifier("Development", devSkip: true).VerifyAsync(unsigned, ct)).Status);
        Assert.Equal(SsvStatus.Malformed, (await Verifier("Production", devSkip: true).VerifyAsync(unsigned, ct)).Status);
    }

    [Fact]
    public async Task KeyProvider_UnknownKeyRefresh_RespectsCooldown()
    {
        var spki = Convert.ToBase64String(_google.ExportSubjectPublicKeyInfo());
        var handler = new CountingHandler($$"""{"keys":[{"keyId":{{KeyId}},"pem":"-","base64":"{{spki}}"}]}""");
        var time = new ManualTime(DateTimeOffset.Parse("2026-12-10T00:00:00Z", System.Globalization.CultureInfo.InvariantCulture));
        var provider = new GoogleAdMobKeyProvider(new Factory(handler), Options.Create(new AdMobOptions()), time,
            NullLogger<GoogleAdMobKeyProvider>.Instance);
        var ct = TestContext.Current.CancellationToken;

        Assert.NotNull(await provider.GetKeyAsync(KeyId, ct));
        Assert.Equal(1, handler.Calls);

        // Random key_id spam: no outbound call inside the cooldown, known keys still served from cache.
        for (var i = 0; i < 50; i++)
        {
            Assert.Null(await provider.GetKeyAsync(1000 + i, ct));
        }

        Assert.NotNull(await provider.GetKeyAsync(KeyId, ct));
        Assert.Equal(1, handler.Calls);

        time.Advance(TimeSpan.FromMinutes(5));
        Assert.Null(await provider.GetKeyAsync(7, ct));
        Assert.Equal(2, handler.Calls);
    }

    [Fact]
    public void ParseKeys_RejectsNonP256()
    {
        using var p384 = ECDsa.Create(ECCurve.NamedCurves.nistP384);
        using var doc = System.Text.Json.JsonDocument.Parse(
            $$"""{"keys":[{"keyId":1,"base64":"{{Convert.ToBase64String(p384.ExportSubjectPublicKeyInfo())}}"}]}""");
        Assert.Throws<CryptographicException>(() => GoogleAdMobKeyProvider.ParseKeys(doc.RootElement));
    }

    private sealed class StaticKeys(long id, byte[] spki) : IAdMobKeyProvider
    {
        public ValueTask<byte[]?> GetKeyAsync(long keyId, CancellationToken ct) => ValueTask.FromResult(keyId == id ? spki : null);
    }

    private sealed class CountingHandler(string json) : HttpMessageHandler
    {
        public int Calls { get; private set; }

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Calls++;
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(json) });
        }
    }

    private sealed class Factory(HttpMessageHandler handler) : IHttpClientFactory
    {
        public HttpClient CreateClient(string name) => new(handler, disposeHandler: false);
    }

    private sealed class ManualTime(DateTimeOffset now) : TimeProvider
    {
        private DateTimeOffset _now = now;

        public override DateTimeOffset GetUtcNow() => _now;

        public void Advance(TimeSpan by) => _now += by;
    }
}
