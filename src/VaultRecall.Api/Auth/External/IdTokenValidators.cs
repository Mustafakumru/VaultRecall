using System.Security.Cryptography;
using System.Text;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;

namespace VaultRecall.Api.Auth.External;

/// <summary>A verified external account. <see cref="Email"/> is set only when the provider marks it verified.</summary>
internal sealed record ExternalIdentity(string Provider, string Subject, string? Email);

internal interface IGoogleIdTokenValidator
{
    /// <returns>The identity, or <c>null</c> when the token is invalid. Throws <see cref="JwksUnavailableException"/>.</returns>
    ValueTask<ExternalIdentity?> ValidateAsync(string idToken, string? nonce, CancellationToken ct);
}

internal interface IAppleIdTokenValidator
{
    /// <returns>The identity, or <c>null</c> when the token is invalid. Throws <see cref="JwksUnavailableException"/>.</returns>
    ValueTask<ExternalIdentity?> ValidateAsync(string idToken, string? nonce, CancellationToken ct);
}

internal sealed class GoogleIdTokenValidator(
    JwksKeyCache jwks, IOptions<AuthOptions> options, IHostEnvironment env, ILogger<GoogleIdTokenValidator> log)
    : JwksIdTokenValidator(ProviderName, jwks, options, env, log), IGoogleIdTokenValidator
{
    public const string ProviderName = "google";

    protected override AuthOptions.ProviderOptions Provider => Options.Google;
}

internal sealed class AppleIdTokenValidator(
    JwksKeyCache jwks, IOptions<AuthOptions> options, IHostEnvironment env, ILogger<AppleIdTokenValidator> log)
    : JwksIdTokenValidator(ProviderName, jwks, options, env, log), IAppleIdTokenValidator
{
    public const string ProviderName = "apple";

    protected override AuthOptions.ProviderOptions Provider => Options.Apple;
}

/// <summary>
/// SDK-free OIDC ID token check: RS256 only (alg pinned), signature against the provider JWKS key named by <c>kid</c>,
/// <c>iss</c> in the provider's issuers, <c>aud</c> in the configured client ids, <c>exp</c> required (skew &lt;= 60 s),
/// optional <c>nonce</c> binding (raw value or lowercase hex SHA-256 of it, as Apple's native flow sends).
/// </summary>
internal abstract class JwksIdTokenValidator(
    string providerName, JwksKeyCache jwks, IOptions<AuthOptions> options, IHostEnvironment env, ILogger log)
{
    public const int MaxIdTokenLength = 8 * 1024;
    public const int MaxNonceLength = 256;
    private const int MaxSubjectLength = 256;
    private const int MaxEmailLength = 320;
    private const string DevPrefix = "dev:";
    private static readonly JsonWebTokenHandler Handler = new() { MapInboundClaims = false };

    protected AuthOptions Options => options.Value;

    protected abstract AuthOptions.ProviderOptions Provider { get; }

    public async ValueTask<ExternalIdentity?> ValidateAsync(string idToken, string? nonce, CancellationToken ct)
    {
        if (string.IsNullOrEmpty(idToken) || idToken.Length > MaxIdTokenLength || nonce is { Length: 0 or > MaxNonceLength })
        {
            return null;
        }

        if (env.IsDevelopment() && Options.DevAcceptFakeIdTokens && idToken.StartsWith(DevPrefix, StringComparison.Ordinal))
        {
            return ParseDevToken(idToken);
        }

        var provider = Provider;
        if (!provider.IsEnabled)
        {
            return null;
        }

        string? kid;
        try
        {
            kid = Handler.ReadJsonWebToken(idToken).Kid;
        }
        catch (Exception ex) when (ex is ArgumentException or SecurityTokenException)
        {
            return null;
        }

        if (string.IsNullOrEmpty(kid))
        {
            return null;
        }

        var key = await jwks.GetSigningKeyAsync(providerName, provider.JwksUri, kid, ct);
        if (key is null)
        {
            log.LogInformation("{Provider} ID token rejected: unknown kid {Kid}", providerName, kid);
            return null;
        }

        var result = await Handler.ValidateTokenAsync(idToken, new TokenValidationParameters
        {
            ValidateIssuer = true,
            ValidIssuers = provider.Issuers,
            ValidateAudience = true,
            ValidAudiences = provider.ClientIds,
            ValidateLifetime = true,
            RequireExpirationTime = true,
            RequireSignedTokens = true,
            ValidateIssuerSigningKey = true,
            IssuerSigningKey = key,
            TryAllIssuerSigningKeys = false,
            ValidAlgorithms = [SecurityAlgorithms.RsaSha256],
            ClockSkew = Options.ClockSkew,
        });

        if (!result.IsValid || result.SecurityToken is not JsonWebToken jwt)
        {
            log.LogInformation("{Provider} ID token rejected: {Reason}", providerName, result.Exception?.GetType().Name);
            return null;
        }

        if (!jwt.TryGetPayloadValue<string>(JwtRegisteredClaimNames.Sub, out var sub) || sub is not { Length: > 0 and <= MaxSubjectLength })
        {
            return null;
        }

        if (nonce is not null && !NonceMatches(jwt, nonce))
        {
            log.LogInformation("{Provider} ID token rejected: nonce mismatch", providerName);
            return null;
        }

        return new ExternalIdentity(providerName, sub, VerifiedEmail(jwt));
    }

    /// <summary>The client sent a nonce: the token MUST carry one equal to it or to hex(SHA-256(nonce)).</summary>
    internal static bool NonceMatches(JsonWebToken jwt, string nonce)
    {
        if (!jwt.TryGetPayloadValue<string>(JwtRegisteredClaimNames.Nonce, out var claim) || string.IsNullOrEmpty(claim))
        {
            return false;
        }

        var hashed = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(nonce)));
        return FixedTimeEquals(claim, nonce) | FixedTimeEquals(claim, hashed);
    }

    private static bool FixedTimeEquals(string a, string b) =>
        CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(a), Encoding.UTF8.GetBytes(b));

    /// <summary>Google sends <c>email_verified</c> as a JSON bool, Apple sometimes as the string "true".</summary>
    private static string? VerifiedEmail(JsonWebToken jwt)
    {
        if (!jwt.TryGetPayloadValue<string>("email", out var email) || email is not { Length: > 0 and <= MaxEmailLength })
        {
            return null;
        }

        var verified = (jwt.TryGetPayloadValue<bool>("email_verified", out var b) && b)
            || (jwt.TryGetPayloadValue<string>("email_verified", out var s) && string.Equals(s, "true", StringComparison.OrdinalIgnoreCase));
        return verified ? email : null;
    }

    private ExternalIdentity? ParseDevToken(string token)
    {
        var parts = token[DevPrefix.Length..].Split(':', 2);
        var sub = parts[0];
        if (sub is not { Length: > 0 and <= MaxSubjectLength })
        {
            return null;
        }

        var email = parts.Length == 2 && parts[1] is { Length: > 0 and <= MaxEmailLength } e ? e : null;
        return new ExternalIdentity(providerName, sub, email);
    }
}
