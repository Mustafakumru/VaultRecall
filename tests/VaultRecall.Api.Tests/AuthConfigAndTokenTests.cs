using System.Security.Cryptography;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;
using VaultRecall.Api.Auth;
using VaultRecall.Shared.Ids;
using Xunit;

namespace VaultRecall.Api.Tests;

public sealed class AuthConfigAndTokenTests
{
    private static ValidateOptionsResult Validate(string env, Action<AuthOptions> configure)
    {
        var o = new AuthOptions();
        configure(o);
        return new AuthOptionsValidator(new TestHostEnvironment(env)).Validate(null, o);
    }

    [Fact]
    public void Production_requires_a_provider_and_forbids_dev_fake_tokens()
    {
        Assert.True(Validate("Production", _ => { }).Failed);
        Assert.True(Validate("Production", o => { o.Google.ClientIds = ["g"]; o.DevAcceptFakeIdTokens = true; }).Failed);
        Assert.True(Validate("Production", o => o.Apple.ClientIds = ["com.vaultrecall.app"]).Succeeded);
        Assert.True(Validate("Development", o => o.DevAcceptFakeIdTokens = true).Succeeded);
    }

    [Theory]
    [InlineData(61)]
    [InlineData(-1)]
    public void Clock_skew_is_capped_at_60_seconds(int seconds)
    {
        Assert.True(Validate("Development", o => o.ClockSkew = TimeSpan.FromSeconds(seconds)).Failed);
    }

    [Fact]
    public void Refresh_tokens_are_256_bit_base64url_and_hashed_to_lower_hex()
    {
        var a = RefreshTokens.Create();
        var b = RefreshTokens.Create();
        Assert.NotEqual(a, b);
        Assert.True(RefreshTokens.IsWellFormed(a));
        Assert.False(RefreshTokens.IsWellFormed(a[..^1]));
        Assert.False(RefreshTokens.IsWellFormed(a[..^1] + "+"));
        Assert.False(RefreshTokens.IsWellFormed(null));

        var h = RefreshTokens.Hash(a);
        Assert.Matches("^[0-9a-f]{64}$", h);
        Assert.Equal(h, RefreshTokens.Hash(a));
    }

    [Fact]
    public void Rs256_requires_private_key_and_matching_public_half()
    {
        using var rsa = RSA.Create(2048);
        using var other = RSA.Create(2048);
        var o = new JwtOptions { Issuer = "i", Audience = "a", Algorithm = SecurityAlgorithms.RsaSha256 };

        o.PublicKeyPem = rsa.ExportSubjectPublicKeyInfoPem();
        Assert.Null(o.TryCreateKey(out var error));
        Assert.Contains("PrivateKeyPem", error, StringComparison.Ordinal);

        o.PrivateKeyPem = rsa.ExportPkcs8PrivateKeyPem();
        Assert.NotNull(o.TryCreateKey(out _));

        o.PublicKeyPem = other.ExportSubjectPublicKeyInfoPem();
        Assert.Null(o.TryCreateKey(out error));
        Assert.Contains("does not match", error, StringComparison.Ordinal);

        o.PublicKeyPem = null;
        o.PrivateKeyPem = rsa.ExportSubjectPublicKeyInfoPem(); // public key in the private slot
        Assert.Null(o.TryCreateKey(out _));
    }

    [Fact]
    public async Task Access_token_issued_with_rs256_validates_against_the_api_parameters()
    {
        using var rsa = RSA.Create(2048);
        var o = new JwtOptions
        {
            Issuer = "https://api.test", Audience = "vaultrecall-api", Algorithm = SecurityAlgorithms.RsaSha256,
            PrivateKeyPem = rsa.ExportPkcs8PrivateKeyPem(),
        };
        var keys = new JwtKeys(Options.Create(o));
        var issuer = new AccessTokenIssuer(Options.Create(o), keys, UuidV7Generator.Default, TimeProvider.System);

        var token = issuer.Issue("01936f3a-7c00-7000-8000-000000000001", TimeSpan.FromMinutes(15));

        var result = await new JsonWebTokenHandler().ValidateTokenAsync(token.Token, new TokenValidationParameters
        {
            ValidIssuer = o.Issuer,
            ValidAudience = o.Audience,
            IssuerSigningKey = keys.ValidationKey,
            ValidAlgorithms = [SecurityAlgorithms.RsaSha256],
        });
        Assert.True(result.IsValid, result.Exception?.Message);
        Assert.Equal("01936f3a-7c00-7000-8000-000000000001", result.Claims["sub"]);
        Assert.InRange(token.ExpiresAt - DateTimeOffset.UtcNow, TimeSpan.FromMinutes(14), TimeSpan.FromMinutes(15));
    }
}
