using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.ModelBinding;
using VaultRecall.Api.Auth;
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
        [FromBody(EmptyBodyBehavior = EmptyBodyBehavior.Allow)] DevTokenRequest? request, AccessTokenIssuer issuer)
    {
        var userId = request?.UserId ?? DefaultTestUserId;
        if (!UserClaims.IsValidUserId(userId))
        {
            return Results.Problem(
                statusCode: StatusCodes.Status400BadRequest,
                title: "dev.invalid_user_id",
                detail: $"user_id must be 1-{UserClaims.MaxUserIdLength} chars without whitespace.");
        }

        var token = issuer.Issue(userId, Lifetime);
        return Results.Ok(new DevTokenResponse(token.Token, "Bearer", token.ExpiresAt, userId));
    }

    private sealed record DevTokenRequest(string? UserId);

    private sealed record DevTokenResponse(string AccessToken, string TokenType, DateTimeOffset ExpiresAt, string UserId);
}
