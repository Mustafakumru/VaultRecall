using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.ModelBinding;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;
using VaultRecall.Api.Auth;
using VaultRecall.Shared.Ids;
using VaultRecall.Shared.Security;

namespace VaultRecall.Api.Endpoints;

/// <summary>DEVELOPMENT ONLY: Program.cs maps these routes exclusively when the environment is Development.</summary>
internal static class DevTokenEndpoints
{
    /// <summary>Fixed, valid UUIDv7 test user so local runs are reproducible.</summary>
    public const string DefaultTestUserId = "01936f3a-7c00-7000-8000-000000000001";
    private static readonly TimeSpan Lifetime = TimeSpan.FromHours(1);

    public static IEndpointRouteBuilder MapDevTokenEndpoints(this IEndpointRouteBuilder app)
    {
        app.MapPost("/api/v1/dev/token", IssueToken).AllowAnonymous();
        return app;
    }

    private static IResult IssueToken(
        [FromBody(EmptyBodyBehavior = EmptyBodyBehavior.Allow)] DevTokenRequest? request,
        IOptions<JwtOptions> options,
        JwtKeys keys,
        UuidV7Generator ids,
        TimeProvider time)
    {
        var userId = request?.UserId ?? DefaultTestUserId;
        if (!UserClaims.IsValidUserId(userId))
        {
            return Results.Problem(
                statusCode: StatusCodes.Status400BadRequest,
                title: "dev.invalid_user_id",
                detail: $"user_id must be 1-{UserClaims.MaxUserIdLength} chars without whitespace.");
        }

        if (keys.DevSigningCredentials is null)
        {
            return Results.Problem(
                statusCode: StatusCodes.Status409Conflict,
                title: "dev.signing_unavailable",
                detail: "RS256 mode holds only the public key; issue tokens from the identity provider.");
        }

        var now = time.GetUtcNow();
        var expiresAt = now + Lifetime;
        var token = new JsonWebTokenHandler { SetDefaultTimesOnTokenCreation = false }.CreateToken(new SecurityTokenDescriptor
        {
            Issuer = options.Value.Issuer,
            Audience = options.Value.Audience,
            IssuedAt = now.UtcDateTime,
            NotBefore = now.UtcDateTime,
            Expires = expiresAt.UtcDateTime,
            SigningCredentials = keys.DevSigningCredentials,
            Claims = new Dictionary<string, object>(2)
            {
                [UserClaims.UserId] = userId,
                [JwtRegisteredClaimNames.Jti] = ids.NewGuid().ToString(),
            },
        });

        return Results.Ok(new DevTokenResponse(token, "Bearer", expiresAt, userId));
    }

    private sealed record DevTokenRequest(string? UserId);

    private sealed record DevTokenResponse(string AccessToken, string TokenType, DateTimeOffset ExpiresAt, string UserId);
}
