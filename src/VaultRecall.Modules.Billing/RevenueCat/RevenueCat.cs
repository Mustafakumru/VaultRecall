using System.ComponentModel.DataAnnotations;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Serialization;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Options;
using Npgsql;
using NpgsqlTypes;

namespace VaultRecall.Modules.Billing.RevenueCat;

public sealed class RevenueCatOptions
{
    public const string SectionName = "Billing:RevenueCat";
    public const int MinSecretLength = 24;

    /// <summary>Value configured as the webhook "Authorization header" in RevenueCat (with or without "Bearer ").</summary>
    public string? WebhookSecret { get; set; }

    /// <summary>Exam/Tax pass length when a NON_RENEWING_PURCHASE carries no expiration.</summary>
    [Range(1, 366)]
    public int NonRenewingPassDays { get; set; } = 14;
}

/// <summary>Outside Development a missing/weak secret aborts startup (ValidateOnStart).</summary>
internal sealed class RevenueCatOptionsValidator(IHostEnvironment env) : IValidateOptions<RevenueCatOptions>
{
    public ValidateOptionsResult Validate(string? name, RevenueCatOptions options)
    {
        if (env.IsDevelopment())
        {
            return ValidateOptionsResult.Success;
        }

        return (options.WebhookSecret?.Trim().Length ?? 0) < RevenueCatOptions.MinSecretLength
            ? ValidateOptionsResult.Fail($"{RevenueCatOptions.SectionName}:WebhookSecret must be set (>= {RevenueCatOptions.MinSecretLength} chars) outside Development.")
            : ValidateOptionsResult.Success;
    }
}

public sealed record RevenueCatWebhook([property: JsonPropertyName("event")] RevenueCatEvent? Event);

public sealed record RevenueCatEvent(
    [property: JsonPropertyName("id")] string? Id,
    [property: JsonPropertyName("type")] string? Type,
    [property: JsonPropertyName("app_user_id")] string? AppUserId,
    [property: JsonPropertyName("original_app_user_id")] string? OriginalAppUserId,
    [property: JsonPropertyName("aliases")] string[]? Aliases,
    [property: JsonPropertyName("expiration_at_ms")] long? ExpirationAtMs,
    [property: JsonPropertyName("purchased_at_ms")] long? PurchasedAtMs,
    [property: JsonPropertyName("event_timestamp_ms")] long? EventTimestampMs,
    [property: JsonPropertyName("cancel_reason")] string? CancelReason);

public enum TierAction
{
    None,
    Grant,

    /// <summary>Period ended; ignored in SQL when a later period was already granted (out-of-order delivery).</summary>
    Expire,

    /// <summary>Refund / revocation: immediate, unconditional downgrade.</summary>
    Revoke,
}

public sealed record TierDecision(TierAction Action, DateTimeOffset? ExpiresAt);

public static class RevenueCatPolicy
{
    /// <summary>Pure mapping of a RevenueCat event to a tier change.</summary>
    public static TierDecision Decide(RevenueCatEvent e, int nonRenewingPassDays)
    {
        var expires = e.ExpirationAtMs is { } ms ? DateTimeOffset.FromUnixTimeMilliseconds(ms) : (DateTimeOffset?)null;
        switch (e.Type)
        {
            case "INITIAL_PURCHASE" or "RENEWAL" or "UNCANCELLATION" or "PRODUCT_CHANGE"
                or "SUBSCRIPTION_EXTENDED" or "TEMPORARY_ENTITLEMENT_GRANT":
                return new TierDecision(TierAction.Grant, expires);

            case "NON_RENEWING_PURCHASE":
                // Exam/Tax pass: never let a missing expiration turn a 14-day pass into lifetime Pro.
                var from = e.PurchasedAtMs ?? e.EventTimestampMs;
                return expires is null && from is null
                    ? new TierDecision(TierAction.None, null)
                    : new TierDecision(TierAction.Grant, expires ?? DateTimeOffset.FromUnixTimeMilliseconds(from!.Value).AddDays(nonRenewingPassDays));

            case "EXPIRATION":
                return new TierDecision(TierAction.Expire, expires);

            // RevenueCat reports refunds as CANCELLATION with cancel_reason CUSTOMER_SUPPORT: access ends now.
            case "CANCELLATION" when string.Equals(e.CancelReason, "CUSTOMER_SUPPORT", StringComparison.Ordinal):
            case "REFUND" or "REVOKE":
                return new TierDecision(TierAction.Revoke, null);

            // Plain CANCELLATION / BILLING_ISSUE keep access until EXPIRATION; TEST, TRANSFER, aliases: no-op.
            default:
                return new TierDecision(TierAction.None, null);
        }
    }

    /// <summary>The JWT sub is a UUID; anonymous RevenueCat ids ($RCAnonymousID:...) are skipped.</summary>
    public static Guid? ResolveUserId(RevenueCatEvent e)
    {
        if (TryUuid(e.AppUserId, out var id) || TryUuid(e.OriginalAppUserId, out id))
        {
            return id;
        }

        foreach (var alias in e.Aliases ?? [])
        {
            if (TryUuid(alias, out id))
            {
                return id;
            }
        }

        return null;

        static bool TryUuid(string? s, out Guid g) => Guid.TryParse(s, out g) && g != Guid.Empty;
    }

    internal static string ToSql(TierAction action) => action switch
    {
        TierAction.Grant => "grant",
        TierAction.Expire => "expire",
        TierAction.Revoke => "revoke",
        _ => "none",
    };
}

/// <summary>Constant-time shared-secret check. Both sides are hashed first so the secret's length never leaks.</summary>
public static class WebhookSecret
{
    public static bool Matches(string? authorizationHeader, string? configuredSecret)
    {
        var expected = Normalize(configuredSecret);
        if (expected.Length == 0)
        {
            return false; // unconfigured secret never authorizes anything
        }

        var provided = Normalize(authorizationHeader);
        Span<byte> a = stackalloc byte[SHA256.HashSizeInBytes];
        Span<byte> b = stackalloc byte[SHA256.HashSizeInBytes];
        SHA256.HashData(Encoding.UTF8.GetBytes(provided), a);
        SHA256.HashData(Encoding.UTF8.GetBytes(expected), b);
        return CryptographicOperations.FixedTimeEquals(a, b);
    }

    private static string Normalize(string? value)
    {
        var v = (value ?? "").Trim();
        return v.StartsWith("Bearer ", StringComparison.OrdinalIgnoreCase) ? v[7..].Trim() : v;
    }
}

public sealed record RevenueCatResult(string Outcome, Guid? UserId, TierAction Action);

public sealed class RevenueCatService(NpgsqlDataSource db, IOptions<RevenueCatOptions> options)
{
    public bool IsAuthorized(string? authorizationHeader) => WebhookSecret.Matches(authorizationHeader, options.Value.WebhookSecret);

    /// <summary>Idempotent on event.id: a redelivered webhook returns "duplicate" and changes nothing.</summary>
    public async ValueTask<RevenueCatResult> ApplyAsync(RevenueCatEvent e, CancellationToken ct)
    {
        var userId = RevenueCatPolicy.ResolveUserId(e);
        var decision = RevenueCatPolicy.Decide(e, options.Value.NonRenewingPassDays);
        var action = userId is null ? TierAction.None : decision.Action;

        await using var cmd = db.CreateCommand("SELECT public.fn_billing_apply_revenuecat($1, $2, $3, $4, $5)");
        cmd.Parameters.Add(new NpgsqlParameter { Value = e.Id!, NpgsqlDbType = NpgsqlDbType.Text });
        cmd.Parameters.Add(new NpgsqlParameter { Value = (object?)userId ?? DBNull.Value, NpgsqlDbType = NpgsqlDbType.Uuid });
        cmd.Parameters.Add(new NpgsqlParameter { Value = e.Type ?? "UNKNOWN", NpgsqlDbType = NpgsqlDbType.Text });
        cmd.Parameters.Add(new NpgsqlParameter { Value = RevenueCatPolicy.ToSql(action), NpgsqlDbType = NpgsqlDbType.Text });
        cmd.Parameters.Add(new NpgsqlParameter { Value = (object?)decision.ExpiresAt ?? DBNull.Value, NpgsqlDbType = NpgsqlDbType.TimestampTz });
        var outcome = (string)(await cmd.ExecuteScalarAsync(ct))!;
        return new RevenueCatResult(outcome, userId, action);
    }
}
