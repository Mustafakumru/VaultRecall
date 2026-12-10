namespace VaultRecall.Modules.Billing;

/// <summary>One-shot unlocks earned by a verified rewarded ad (spec 04 §3). Mirrors user_action_credits.kind.</summary>
public static class CreditKinds
{
    public const string BridgeBatch = "bridge_batch";

    /// <summary>Upper bound of a stored balance: ad farming cannot stockpile unlocks.</summary>
    public const int MaxBalance = 20;

    public static bool IsKnown(string? kind) => string.Equals(kind, BridgeBatch, StringComparison.Ordinal);
}

/// <summary>Stable error codes returned to clients (problem+json title / sync out_error).</summary>
public static class BillingErrors
{
    public const string ProRequired = "billing.pro_required";
    public const string StorageQuotaExceeded = "billing.storage_quota_exceeded";
    public const string BridgeBatchRequiresCredit = "billing.bridge_batch_requires_credit";
    public const string CardsQuotaExceeded = "quota.cards_exceeded";
    public const string AlertsQuotaExceeded = "quota.alerts_exceeded";
    public const string WebhookUnauthorized = "billing.webhook_unauthorized";
    public const string InvalidPayload = "billing.invalid_payload";
    public const string InvalidSignature = "billing.invalid_signature";
}
