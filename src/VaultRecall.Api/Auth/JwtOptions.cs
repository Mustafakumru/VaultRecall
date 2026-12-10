using System.Security.Cryptography;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.Tokens;

namespace VaultRecall.Api.Auth;

/// <summary>
/// Bound from the "Jwt" section (env: Jwt__Issuer, Jwt__Audience, Jwt__Algorithm, Jwt__SigningKey, Jwt__PrivateKeyPem,
/// Jwt__PublicKeyPem). The API issues access tokens itself (auth endpoints), so it must be able to sign:
/// HS256: <see cref="SigningKey"/> is Base64 of >= 32 random bytes. RS256: <see cref="PrivateKeyPem"/> is a >= 2048-bit
/// RSA private key; an optional <see cref="PublicKeyPem"/> must then be its public half (rotation sanity check).
/// </summary>
internal sealed class JwtOptions
{
    public const string SectionName = "Jwt";
    public const int MinSymmetricKeyBytes = 32;
    public const int MinRsaKeyBits = 2048;

    public string Issuer { get; set; } = "";
    public string Audience { get; set; } = "";
    public string Algorithm { get; set; } = SecurityAlgorithms.HmacSha256;
    public string? SigningKey { get; set; }
    public string? PrivateKeyPem { get; set; }
    public string? PublicKeyPem { get; set; }

    public bool IsSymmetric => string.Equals(Algorithm, SecurityAlgorithms.HmacSha256, StringComparison.Ordinal);

    /// <summary>Builds the validation key, or explains why the configured material is unusable.</summary>
    public SecurityKey? TryCreateKey(out string? error)
    {
        if (IsSymmetric)
        {
            if (string.IsNullOrWhiteSpace(SigningKey))
            {
                error = "Jwt:SigningKey is required for HS256.";
                return null;
            }

            byte[] bytes;
            try
            {
                bytes = Convert.FromBase64String(SigningKey);
            }
            catch (FormatException)
            {
                error = "Jwt:SigningKey must be Base64 (e.g. `openssl rand -base64 32`).";
                return null;
            }

            if (bytes.Length < MinSymmetricKeyBytes)
            {
                error = $"Jwt:SigningKey must decode to at least {MinSymmetricKeyBytes} bytes (256 bits).";
                return null;
            }

            if (LooksLikePassphrase(bytes))
            {
                error = "Jwt:SigningKey looks like an encoded passphrase/placeholder, not random bytes.";
                return null;
            }

            error = null;
            return new SymmetricSecurityKey(bytes) { KeyId = "hs256" };
        }

        if (string.Equals(Algorithm, SecurityAlgorithms.RsaSha256, StringComparison.Ordinal))
        {
            if (string.IsNullOrWhiteSpace(PrivateKeyPem))
            {
                error = "Jwt:PrivateKeyPem is required for RS256 (the API signs its own access tokens).";
                return null;
            }

            if (PublicKeyPem?.Contains("PRIVATE KEY", StringComparison.Ordinal) == true)
            {
                error = "Jwt:PublicKeyPem must hold only the public key.";
                return null;
            }

            var rsa = ImportRsa(PrivateKeyPem, requirePrivate: true, "Jwt:PrivateKeyPem", out error);
            if (rsa is null)
            {
                return null;
            }

            if (!string.IsNullOrWhiteSpace(PublicKeyPem))
            {
                using var pub = ImportRsa(PublicKeyPem, requirePrivate: false, "Jwt:PublicKeyPem", out error);
                if (pub is null)
                {
                    rsa.Dispose();
                    return null;
                }

                var a = rsa.ExportParameters(false);
                var b = pub.ExportParameters(false);
                if (!a.Modulus.AsSpan().SequenceEqual(b.Modulus) || !a.Exponent.AsSpan().SequenceEqual(b.Exponent))
                {
                    rsa.Dispose();
                    error = "Jwt:PublicKeyPem does not match Jwt:PrivateKeyPem.";
                    return null;
                }
            }

            return new RsaSecurityKey(rsa) { KeyId = "rs256" };
        }

        error = "Jwt:Algorithm must be HS256 or RS256.";
        return null;
    }

    private static RSA? ImportRsa(string pem, bool requirePrivate, string name, out string? error)
    {
        if (requirePrivate != pem.Contains("PRIVATE KEY", StringComparison.Ordinal))
        {
            error = requirePrivate ? $"{name} must be an RSA private key PEM." : $"{name} must be an RSA public key PEM.";
            return null;
        }

        var rsa = RSA.Create();
        try
        {
            rsa.ImportFromPem(pem);
        }
        catch (Exception ex) when (ex is ArgumentException or CryptographicException)
        {
            rsa.Dispose();
            error = $"{name} is not a valid RSA key PEM.";
            return null;
        }

        if (rsa.KeySize < MinRsaKeyBits)
        {
            rsa.Dispose();
            error = $"{name} must be at least {MinRsaKeyBits} bits.";
            return null;
        }

        error = null;
        return rsa;
    }

    /// <summary>
    /// Random 32+ byte keys are essentially never all printable ASCII ((95/256)^32 ~ 1e-14) nor low-diversity;
    /// both patterns indicate "base64(some-secret-string)" or a filler value such as all zeros.
    /// </summary>
    private static bool LooksLikePassphrase(byte[] bytes)
    {
        var allPrintable = true;
        Span<bool> seen = stackalloc bool[256];
        var distinct = 0;
        foreach (var b in bytes)
        {
            allPrintable &= b is >= 0x20 and <= 0x7E;
            if (!seen[b])
            {
                seen[b] = true;
                distinct++;
            }
        }

        return allPrintable || distinct < 16;
    }
}

internal sealed class JwtOptionsValidator : IValidateOptions<JwtOptions>
{
    public ValidateOptionsResult Validate(string? name, JwtOptions options)
    {
        var failures = new List<string>(3);
        if (string.IsNullOrWhiteSpace(options.Issuer))
        {
            failures.Add("Jwt:Issuer is required.");
        }

        if (string.IsNullOrWhiteSpace(options.Audience))
        {
            failures.Add("Jwt:Audience is required.");
        }

        if (options.TryCreateKey(out var error) is null)
        {
            failures.Add(error!);
        }

        return failures.Count == 0 ? ValidateOptionsResult.Success : ValidateOptionsResult.Fail(failures);
    }
}

/// <summary>
/// DEVELOPMENT ONLY: when HS256 has no key configured, generate an ephemeral random one per process so local runs
/// work without committing secrets. Tokens die with the process. Never registered outside Development.
/// </summary>
internal sealed class DevEphemeralJwtKey : IPostConfigureOptions<JwtOptions>
{
    public void PostConfigure(string? name, JwtOptions options)
    {
        if (options.IsSymmetric && string.IsNullOrWhiteSpace(options.SigningKey))
        {
            options.SigningKey = Convert.ToBase64String(RandomNumberGenerator.GetBytes(JwtOptions.MinSymmetricKeyBytes));
        }
    }
}

/// <summary>Validated key material, created once from the (already validated) options.</summary>
internal sealed class JwtKeys
{
    public JwtKeys(IOptions<JwtOptions> options)
    {
        var o = options.Value;
        Algorithm = o.Algorithm;
        ValidationKey = o.TryCreateKey(out var error) ?? throw new InvalidOperationException(error);
        SigningCredentials = new SigningCredentials(ValidationKey, o.Algorithm);
    }

    public string Algorithm { get; }

    public SecurityKey ValidationKey { get; }

    /// <summary>HS256 secret or RS256 private key (validated at startup): used by <see cref="AccessTokenIssuer"/>.</summary>
    public SigningCredentials SigningCredentials { get; }
}
