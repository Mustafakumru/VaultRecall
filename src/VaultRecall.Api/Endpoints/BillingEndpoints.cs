using System.Security.Claims;
using System.Text.Json;
using VaultRecall.Api.Http;
using VaultRecall.Modules.Billing;
using VaultRecall.Modules.Billing.AdMob;
using VaultRecall.Modules.Billing.Entitlements;
using VaultRecall.Modules.Billing.RevenueCat;
using VaultRecall.Modules.Bridge;

namespace VaultRecall.Api.Endpoints;

internal static class BillingEndpoints
{
    private const long MaxWebhookBodyBytes = 64 * 1024;

    public static IEndpointRouteBuilder MapBillingEndpoints(this IEndpointRouteBuilder app)
    {
        app.MapGet("/api/v1/me/entitlements", GetEntitlementsAsync).RequireAuthorization();

        var hooks = app.MapGroup("/api/v1/webhooks").AllowAnonymous();
        hooks.MapPost("/revenuecat", RevenueCatAsync);
        hooks.MapGet("/admob-ssv", AdMobSsvAsync);
        return app;
    }

    private static async Task<IResult> GetEntitlementsAsync(
        ClaimsPrincipal user, IEntitlements entitlements, HttpResponse response, CancellationToken ct)
    {
        if (!SyncEndpoints.TryGetUserGuid(user, out var userId))
        {
            return SyncEndpoints.Problem(StatusCodes.Status403Forbidden, "auth.sub_not_uuid");
        }

        var s = await entitlements.GetSnapshotAsync(userId, ct);
        response.Headers.CacheControl = "no-store";
        return Results.Ok(new EntitlementsResponse(
            s.IsPro ? "pro" : "free", s.IsPro ? s.TierExpiresAt : null,
            s.StorageUsedBytes, s.StorageQuotaBytes,
            s.ActiveCards, s.MaxCards, s.ActiveDeadlineAlerts, s.MaxDeadlineAlerts, s.BridgeBatchCredits));
    }

    /// <summary>
    /// Auth before body: an unauthenticated caller never gets the payload parsed. Non-2xx makes RevenueCat retry,
    /// so only auth/body errors are non-2xx; unknown users/events are acknowledged.
    /// </summary>
    private static async Task<IResult> RevenueCatAsync(
        HttpRequest request, RevenueCatService revenueCat, ILogger<RevenueCatService> log, CancellationToken ct)
    {
        if (!revenueCat.IsAuthorized(request.Headers.Authorization))
        {
            return SyncEndpoints.Problem(StatusCodes.Status401Unauthorized, BillingErrors.WebhookUnauthorized);
        }

        if (request.ContentLength > MaxWebhookBodyBytes)
        {
            return SyncEndpoints.Problem(StatusCodes.Status413PayloadTooLarge, BillingErrors.InvalidPayload);
        }

        RevenueCatEvent? evt;
        try
        {
            await using var bounded = new MaxLengthReadStream(request.Body, MaxWebhookBodyBytes);
            evt = (await JsonSerializer.DeserializeAsync<RevenueCatWebhook>(bounded, cancellationToken: ct))?.Event;
        }
        catch (Exception ex) when (ex is JsonException or BodyTooLargeException)
        {
            return SyncEndpoints.Problem(StatusCodes.Status400BadRequest, BillingErrors.InvalidPayload);
        }

        if (evt is null || string.IsNullOrEmpty(evt.Id) || evt.Id.Length > 128 || string.IsNullOrEmpty(evt.Type))
        {
            return SyncEndpoints.Problem(StatusCodes.Status400BadRequest, BillingErrors.InvalidPayload, "event.id and event.type are required.");
        }

        var result = await revenueCat.ApplyAsync(evt, ct);
        log.LogInformation("RevenueCat {EventType} {EventId}: {Outcome} ({Action})", evt.Type, evt.Id, result.Outcome, result.Action);
        return Results.Ok(new { status = result.Outcome });
    }

    /// <summary>
    /// Google calls this GET with the signed reward. The raw (still percent-encoded) query is verified as-is.
    /// A validly signed callback is always acknowledged (200) so Google stops retrying, even when ignored.
    /// </summary>
    private static async Task<IResult> AdMobSsvAsync(
        HttpRequest request, AdMobSsvVerifier verifier, AdRewardService rewards, ILogger<AdRewardService> log, CancellationToken ct)
    {
        var v = await verifier.VerifyAsync(request.QueryString.Value, ct);
        switch (v.Status)
        {
            case SsvStatus.Malformed:
                return SyncEndpoints.Problem(StatusCodes.Status400BadRequest, BillingErrors.InvalidPayload);
            case SsvStatus.InvalidSignature or SsvStatus.UnknownKey:
                log.LogWarning("AdMob SSV rejected: {Status}", v.Status);
                return SyncEndpoints.Problem(StatusCodes.Status403Forbidden, BillingErrors.InvalidSignature);
        }

        var cb = v.Callback!;
        var kind = string.IsNullOrEmpty(cb.CustomData) ? CreditKinds.BridgeBatch : cb.CustomData;
        if (!Guid.TryParse(cb.UserId, out var userId) || userId == Guid.Empty || !CreditKinds.IsKnown(kind))
        {
            // e.g. the AdMob console's "verify URL" test callback (no user id).
            return Results.Ok(new { status = "ignored" });
        }

        var status = await rewards.GrantAsync(cb.TransactionId, userId, kind, cb.AdUnit, ct);
        return Results.Ok(new { status });
    }

    private sealed record EntitlementsResponse(
        string Tier,
        DateTimeOffset? TierExpiresAt,
        long StorageUsedBytes,
        long StorageQuotaBytes,
        int ActiveCards,
        int? MaxCards,
        int ActiveDeadlineAlerts,
        int? MaxDeadlineAlerts,
        int BridgeBatchCredits);
}

/// <summary>Bridge multi-file unlock: free for Pro, otherwise atomically consumes one rewarded-ad credit.</summary>
internal sealed class BillingBridgeBatchGate(IEntitlements entitlements) : IBridgeBatchGate
{
    public async ValueTask<bool> TryUnlockBatchAsync(string userId, CancellationToken ct)
    {
        if (!Guid.TryParse(userId, out var id) || id == Guid.Empty)
        {
            return false;
        }

        return await entitlements.HasProAsync(id, ct) || await entitlements.TryConsumeCreditAsync(id, CreditKinds.BridgeBatch, ct);
    }
}
