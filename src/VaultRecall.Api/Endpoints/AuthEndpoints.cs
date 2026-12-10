using System.Globalization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Extensions.Options;
using VaultRecall.Api.Auth;
using VaultRecall.Api.Auth.External;
using VaultRecall.Shared.Ids;

namespace VaultRecall.Api.Endpoints;

/// <summary>
/// Google/Apple sign-in -> API access token (JWT, 15 min) + single-use rotating refresh token (30 days).
/// All responses are <c>no-store</c>; every route is anonymous, IP rate limited and body-size bounded.
/// </summary>
internal static class AuthEndpoints
{
    private const long MaxBodyBytes = 16 * 1024;

    public static IEndpointRouteBuilder MapAuthEndpoints(this IEndpointRouteBuilder app)
    {
        var group = app.MapGroup("/api/v1/auth")
            .AllowAnonymous()
            .RequireRateLimiting(AuthModule.RateLimitPolicy)
            .WithMetadata(new RequestSizeLimitAttribute(MaxBodyBytes));

        group.MapPost("/google", (IdTokenRequest body, IGoogleIdTokenValidator v, HttpContext http, [AsParameters] LoginDeps deps, CancellationToken ct)
            => LoginAsync(body, v.ValidateAsync, GoogleIdTokenValidator.ProviderName, http, deps, ct));
        group.MapPost("/apple", (IdTokenRequest body, IAppleIdTokenValidator v, HttpContext http, [AsParameters] LoginDeps deps, CancellationToken ct)
            => LoginAsync(body, v.ValidateAsync, AppleIdTokenValidator.ProviderName, http, deps, ct));
        group.MapPost("/refresh", RefreshAsync);
        group.MapPost("/logout", LogoutAsync);
        return app;
    }

    private delegate ValueTask<ExternalIdentity?> IdTokenValidate(string idToken, string? nonce, CancellationToken ct);

    private static async Task<IResult> LoginAsync(
        IdTokenRequest body, IdTokenValidate validate, string provider, HttpContext http, LoginDeps deps, CancellationToken ct)
    {
        http.Response.Headers.CacheControl = "no-store";
        if (string.IsNullOrEmpty(body.IdToken))
        {
            return SyncEndpoints.Problem(StatusCodes.Status400BadRequest, "auth.id_token_required");
        }

        ExternalIdentity? identity;
        try
        {
            identity = await validate(body.IdToken, string.IsNullOrEmpty(body.Nonce) ? null : body.Nonce, ct);
        }
        catch (JwksUnavailableException)
        {
            return SyncEndpoints.Problem(StatusCodes.Status503ServiceUnavailable, "auth.provider_unavailable");
        }

        if (identity is null)
        {
            return SyncEndpoints.Problem(StatusCodes.Status401Unauthorized, "auth.invalid_id_token");
        }

        var o = deps.Options.Value;
        var refresh = RefreshTokens.Create();
        var login = await deps.Store.LoginAsync(
            identity, deps.Ids.NewGuid(), deps.Ids.NewGuid(), deps.Ids.NewGuid(), RefreshTokens.Hash(refresh),
            o.RefreshTokenLifetime, ct);
        deps.Log.LogInformation("Login via {Provider}: user {UserId} (new: {IsNew})", provider, login.UserId, login.IsNewUser);
        return Results.Ok(BuildResponse(deps.Issuer, o, login.UserId, refresh, login.RefreshExpiresAt, login.IsNewUser));
    }

    private static async Task<IResult> RefreshAsync(RefreshRequest body, HttpContext http, [AsParameters] LoginDeps deps, CancellationToken ct)
    {
        http.Response.Headers.CacheControl = "no-store";
        if (!RefreshTokens.IsWellFormed(body.RefreshToken))
        {
            return SyncEndpoints.Problem(StatusCodes.Status401Unauthorized, "auth.invalid_refresh_token");
        }

        var o = deps.Options.Value;
        var next = RefreshTokens.Create();
        var r = await deps.Store.RotateAsync(
            RefreshTokens.Hash(body.RefreshToken), deps.Ids.NewGuid(), RefreshTokens.Hash(next), o.RefreshTokenLifetime, ct);
        switch (r.Status)
        {
            case RotateStatus.Rotated:
                return Results.Ok(BuildResponse(deps.Issuer, o, r.UserId!.Value, next, r.RefreshExpiresAt!.Value, isNewUser: false));
            case RotateStatus.ReuseDetected:
                deps.Log.LogWarning("Refresh token reuse for user {UserId}: all active refresh tokens revoked", r.UserId);
                return SyncEndpoints.Problem(StatusCodes.Status401Unauthorized, "auth.refresh_reuse_detected");
            case RotateStatus.Expired:
                return SyncEndpoints.Problem(StatusCodes.Status401Unauthorized, "auth.refresh_expired");
            default:
                return SyncEndpoints.Problem(StatusCodes.Status401Unauthorized, "auth.invalid_refresh_token");
        }
    }

    /// <summary>Always 204: the response never reveals whether the token existed.</summary>
    private static async Task<IResult> LogoutAsync(RefreshRequest body, HttpContext http, AuthStore store, CancellationToken ct)
    {
        http.Response.Headers.CacheControl = "no-store";
        if (RefreshTokens.IsWellFormed(body.RefreshToken))
        {
            await store.RevokeAsync(RefreshTokens.Hash(body.RefreshToken), ct);
        }

        return Results.NoContent();
    }

    private static TokenResponse BuildResponse(
        AccessTokenIssuer issuer, AuthOptions o, Guid userId, string refresh, DateTimeOffset refreshExpiresAt, bool isNewUser)
    {
        var userIdText = userId.ToString("D", CultureInfo.InvariantCulture);
        var access = issuer.Issue(userIdText, o.AccessTokenLifetime);
        return new TokenResponse(
            access.Token, "Bearer", (int)o.AccessTokenLifetime.TotalSeconds, access.ExpiresAt,
            refresh, refreshExpiresAt, userIdText, isNewUser);
    }

    /// <summary>Shared services, bound from DI via [AsParameters] so each handler keeps a short parameter list.</summary>
    private sealed record LoginDeps(
        AuthStore Store, AccessTokenIssuer Issuer, UuidV7Generator Ids, IOptions<AuthOptions> Options, ILogger<AuthStore> Log);

    private sealed record IdTokenRequest(string? IdToken, string? Nonce);

    private sealed record RefreshRequest(string? RefreshToken);

    private sealed record TokenResponse(
        string AccessToken, string TokenType, int ExpiresIn, DateTimeOffset ExpiresAt,
        string RefreshToken, DateTimeOffset RefreshExpiresAt, string UserId, bool IsNewUser);
}
