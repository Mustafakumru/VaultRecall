using System.Buffers.Text;
using System.Diagnostics.CodeAnalysis;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;
using Npgsql;
using NpgsqlTypes;
using VaultRecall.Api.Auth.External;
using VaultRecall.Shared.Ids;
using VaultRecall.Shared.Security;

namespace VaultRecall.Api.Auth;

internal readonly record struct AccessToken(string Token, DateTimeOffset ExpiresAt);

/// <summary>Signs short-lived API access tokens (sub = user UUIDv7) with the startup-validated key.</summary>
internal sealed class AccessTokenIssuer(IOptions<JwtOptions> jwt, JwtKeys keys, UuidV7Generator ids, TimeProvider time)
{
    private static readonly JsonWebTokenHandler Handler = new() { SetDefaultTimesOnTokenCreation = false };

    public AccessToken Issue(string userId, TimeSpan lifetime)
    {
        var now = time.GetUtcNow();
        var expiresAt = now + lifetime;
        var token = Handler.CreateToken(new SecurityTokenDescriptor
        {
            Issuer = jwt.Value.Issuer,
            Audience = jwt.Value.Audience,
            IssuedAt = now.UtcDateTime,
            NotBefore = now.UtcDateTime,
            Expires = expiresAt.UtcDateTime,
            SigningCredentials = keys.SigningCredentials,
            Claims = new Dictionary<string, object>(2)
            {
                [UserClaims.UserId] = userId,
                [JwtRegisteredClaimNames.Jti] = ids.NewGuid().ToString(),
            },
        });
        return new AccessToken(token, expiresAt);
    }
}

/// <summary>Opaque refresh tokens: 256 random bits, base64url (43 chars). Only the SHA-256 hex digest is persisted.</summary>
internal static class RefreshTokens
{
    public const int TokenLength = 43;

    public static string Create() => Base64Url.EncodeToString(RandomNumberGenerator.GetBytes(32));

    /// <summary>Cheap shape check before any DB work.</summary>
    public static bool IsWellFormed([NotNullWhen(true)] string? token) => token is { Length: TokenLength } && Base64Url.IsValid(token);

    public static string Hash(string token) => Convert.ToHexStringLower(SHA256.HashData(Encoding.ASCII.GetBytes(token)));
}

internal enum RotateStatus
{
    Rotated,
    ReuseDetected,
    Expired,
    NotFound,
}

internal readonly record struct LoginResult(Guid UserId, bool IsNewUser, DateTimeOffset RefreshExpiresAt);

internal readonly record struct RotateResult(RotateStatus Status, Guid? UserId, DateTimeOffset? RefreshExpiresAt);

/// <summary>Thin SQL wrapper: every state transition is one PL/pgSQL call (0005_auth.sql), atomic per statement.</summary>
internal sealed class AuthStore(NpgsqlDataSource db)
{
    public async Task<LoginResult> LoginAsync(
        ExternalIdentity identity, Guid newUserId, Guid newIdentityId, Guid tokenId, string tokenHash, TimeSpan lifetime,
        CancellationToken ct)
    {
        await using var cmd = db.CreateCommand(
            "SELECT out_user_id, out_is_new, out_expires_at FROM public.fn_auth_login($1, $2, $3, $4, $5, $6, $7, $8)");
        cmd.Parameters.Add(new NpgsqlParameter { Value = identity.Provider, NpgsqlDbType = NpgsqlDbType.Text });
        cmd.Parameters.Add(new NpgsqlParameter { Value = identity.Subject, NpgsqlDbType = NpgsqlDbType.Text });
        cmd.Parameters.Add(new NpgsqlParameter { Value = (object?)identity.Email ?? DBNull.Value, NpgsqlDbType = NpgsqlDbType.Text });
        cmd.Parameters.Add(new NpgsqlParameter { Value = newUserId, NpgsqlDbType = NpgsqlDbType.Uuid });
        cmd.Parameters.Add(new NpgsqlParameter { Value = newIdentityId, NpgsqlDbType = NpgsqlDbType.Uuid });
        cmd.Parameters.Add(new NpgsqlParameter { Value = tokenId, NpgsqlDbType = NpgsqlDbType.Uuid });
        cmd.Parameters.Add(new NpgsqlParameter { Value = tokenHash, NpgsqlDbType = NpgsqlDbType.Char });
        cmd.Parameters.Add(new NpgsqlParameter { Value = lifetime, NpgsqlDbType = NpgsqlDbType.Interval });
        await using var reader = await cmd.ExecuteReaderAsync(ct);
        await reader.ReadAsync(ct);
        return new LoginResult(reader.GetGuid(0), reader.GetBoolean(1), reader.GetFieldValue<DateTimeOffset>(2));
    }

    public async Task<RotateResult> RotateAsync(string oldHash, Guid newId, string newHash, TimeSpan lifetime, CancellationToken ct)
    {
        await using var cmd = db.CreateCommand(
            "SELECT out_status, out_user_id, out_expires_at FROM public.fn_auth_rotate_refresh($1, $2, $3, $4)");
        cmd.Parameters.Add(new NpgsqlParameter { Value = oldHash, NpgsqlDbType = NpgsqlDbType.Char });
        cmd.Parameters.Add(new NpgsqlParameter { Value = newId, NpgsqlDbType = NpgsqlDbType.Uuid });
        cmd.Parameters.Add(new NpgsqlParameter { Value = newHash, NpgsqlDbType = NpgsqlDbType.Char });
        cmd.Parameters.Add(new NpgsqlParameter { Value = lifetime, NpgsqlDbType = NpgsqlDbType.Interval });
        await using var reader = await cmd.ExecuteReaderAsync(ct);
        await reader.ReadAsync(ct);
        var status = reader.GetString(0) switch
        {
            "rotated" => RotateStatus.Rotated,
            "reuse_detected" => RotateStatus.ReuseDetected,
            "expired" => RotateStatus.Expired,
            _ => RotateStatus.NotFound,
        };
        return new RotateResult(
            status,
            reader.IsDBNull(1) ? null : reader.GetGuid(1),
            reader.IsDBNull(2) ? null : reader.GetFieldValue<DateTimeOffset>(2));
    }

    /// <summary>Logout deletes (not revokes): a stale logged-out client must not trip account-wide reuse detection.</summary>
    public async Task RevokeAsync(string hash, CancellationToken ct)
    {
        await using var cmd = db.CreateCommand("DELETE FROM public.refresh_tokens WHERE token_hash = $1");
        cmd.Parameters.Add(new NpgsqlParameter { Value = hash, NpgsqlDbType = NpgsqlDbType.Char });
        await cmd.ExecuteNonQueryAsync(ct);
    }
}
