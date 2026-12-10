using System.Net;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Extensions.FileProviders;
using Microsoft.Extensions.Hosting;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;

namespace VaultRecall.Api.Tests;

internal sealed class TestHostEnvironment(string name) : IHostEnvironment
{
    public string EnvironmentName { get; set; } = name;
    public string ApplicationName { get; set; } = "tests";
    public string ContentRootPath { get; set; } = AppContext.BaseDirectory;
    public IFileProvider ContentRootFileProvider { get; set; } = new NullFileProvider();
}

internal sealed class ManualTimeProvider : TimeProvider
{
    private DateTimeOffset _now = DateTimeOffset.UtcNow;

    public override DateTimeOffset GetUtcNow() => _now;

    public void Advance(TimeSpan by) => _now += by;
}

/// <summary>Serves whatever <see cref="Respond"/> returns and counts requests.</summary>
internal sealed class StubJwksHandler : HttpMessageHandler
{
    public int Requests;

    public Func<HttpResponseMessage> Respond { get; set; } = () => new HttpResponseMessage(HttpStatusCode.NotFound);

    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        Interlocked.Increment(ref Requests);
        return Task.FromResult(Respond());
    }

    public static HttpResponseMessage Json(string json, TimeSpan? maxAge = null)
    {
        var r = new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(json, Encoding.UTF8, "application/json") };
        if (maxAge is not null)
        {
            r.Headers.CacheControl = new CacheControlHeaderValue { Public = true, MaxAge = maxAge };
        }

        return r;
    }
}

internal sealed class StubHttpClientFactory(HttpMessageHandler handler) : IHttpClientFactory
{
    public HttpClient CreateClient(string name) => new(handler, disposeHandler: false);
}

/// <summary>An RSA signing key published under <see cref="Kid"/>.</summary>
internal sealed class TestSigningKey : IDisposable
{
    private readonly RSA _rsa = RSA.Create(2048);

    public TestSigningKey(string kid) => Kid = kid;

    public string Kid { get; }

    public string JwkJson()
    {
        var p = _rsa.ExportParameters(false);
        return $$"""{"kty":"RSA","kid":"{{Kid}}","use":"sig","alg":"RS256","n":"{{Base64UrlEncoder.Encode(p.Modulus)}}","e":"{{Base64UrlEncoder.Encode(p.Exponent)}}"}""";
    }

    public static string Jwks(params TestSigningKey[] keys) => $$"""{"keys":[{{string.Join(",", keys.Select(k => k.JwkJson()))}}]}""";

    public string Sign(IDictionary<string, object> claims, DateTimeOffset? expires = null, string? kidOverride = null)
    {
        var now = DateTimeOffset.UtcNow;
        var exp = expires ?? now.AddMinutes(10);
        return new JsonWebTokenHandler { SetDefaultTimesOnTokenCreation = false }.CreateToken(new SecurityTokenDescriptor
        {
            Claims = claims,
            IssuedAt = exp.AddMinutes(-20).UtcDateTime,
            NotBefore = exp.AddMinutes(-20).UtcDateTime,
            Expires = exp.UtcDateTime,
            SigningCredentials = new SigningCredentials(
                new RsaSecurityKey(_rsa) { KeyId = kidOverride ?? Kid }, SecurityAlgorithms.RsaSha256),
        });
    }

    public void Dispose() => _rsa.Dispose();
}
