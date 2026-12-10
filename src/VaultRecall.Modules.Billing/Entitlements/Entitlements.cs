using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Options;
using Npgsql;
using NpgsqlTypes;

namespace VaultRecall.Modules.Billing.Entitlements;

/// <summary>Effective tier state. Limits come from SQL (fn_billing_tier_limits); NULL limit = unlimited.</summary>
public sealed record EntitlementSnapshot(
    bool IsPro,
    DateTimeOffset? TierExpiresAt,
    long StorageUsedBytes,
    long StorageQuotaBytes,
    int ActiveCards,
    int? MaxCards,
    int ActiveDeadlineAlerts,
    int? MaxDeadlineAlerts,
    int BridgeBatchCredits);

/// <summary>Server-side tier gate. Every paid capability (cloud binaries, AI, unlimited exports) checks here.</summary>
public interface IEntitlements
{
    /// <summary>True when the user holds an active Pro tier (tier = 'pro' and not past tier_expires_at).</summary>
    ValueTask<bool> HasProAsync(Guid userId, CancellationToken ct);

    ValueTask<EntitlementSnapshot> GetSnapshotAsync(Guid userId, CancellationToken ct);

    /// <summary>Atomically decrements one credit of <paramref name="kind"/>; false when the balance is 0.</summary>
    ValueTask<bool> TryConsumeCreditAsync(Guid userId, string kind, CancellationToken ct);

    /// <summary>Reserves R2 bytes against the tier's storage quota; false when it would be exceeded.</summary>
    ValueTask<bool> TryReserveStorageAsync(Guid userId, string objectKey, Guid? pageId, long bytes, CancellationToken ct);
}

public sealed class BillingOptions
{
    public const string SectionName = "Billing";

    /// <summary>DEVELOPMENT ONLY: treat every user as Pro. Ignored (forced false) outside Development.</summary>
    public bool DevTreatAllAsPro { get; set; }
}

/// <summary>
/// Reads users.tier directly (one PK lookup). Not cached on purpose: tier changes from RevenueCat/Paddle webhooks
/// must apply immediately, and the hot paths gated here (presigned uploads) are not chatty.
/// </summary>
internal sealed class PostgresEntitlements(NpgsqlDataSource db, IOptions<BillingOptions> options, IHostEnvironment env) : IEntitlements
{
    private readonly bool _allPro = options.Value.DevTreatAllAsPro && env.IsDevelopment();

    public async ValueTask<bool> HasProAsync(Guid userId, CancellationToken ct)
    {
        if (_allPro)
        {
            return true;
        }

        await using var cmd = db.CreateCommand("SELECT public.fn_billing_is_pro($1)");
        cmd.Parameters.Add(Uuid(userId));
        return (bool)(await cmd.ExecuteScalarAsync(ct))!;
    }

    public async ValueTask<EntitlementSnapshot> GetSnapshotAsync(Guid userId, CancellationToken ct)
    {
        await using var cmd = db.CreateCommand(
            """
            SELECT is_pro, tier_expires_at, storage_used_bytes, storage_quota_bytes, active_cards, max_cards,
                   active_deadline_alerts, max_deadline_alerts, bridge_batch_credits
              FROM public.fn_billing_entitlements($1, $2)
            """);
        cmd.Parameters.Add(Uuid(userId));
        cmd.Parameters.Add(new NpgsqlParameter { Value = _allPro, NpgsqlDbType = NpgsqlDbType.Boolean });
        await using var r = await cmd.ExecuteReaderAsync(ct);
        await r.ReadAsync(ct); // always exactly one row

        return new EntitlementSnapshot(
            r.GetBoolean(0),
            r.IsDBNull(1) ? null : r.GetFieldValue<DateTimeOffset>(1),
            r.GetInt64(2),
            r.GetInt64(3),
            r.GetInt32(4),
            r.IsDBNull(5) ? null : r.GetInt32(5),
            r.GetInt32(6),
            r.IsDBNull(7) ? null : r.GetInt32(7),
            r.GetInt32(8));
    }

    public async ValueTask<bool> TryConsumeCreditAsync(Guid userId, string kind, CancellationToken ct)
    {
        await using var cmd = db.CreateCommand("SELECT public.fn_billing_consume_credit($1, $2)");
        cmd.Parameters.Add(Uuid(userId));
        cmd.Parameters.Add(new NpgsqlParameter { Value = kind, NpgsqlDbType = NpgsqlDbType.Text });
        return (bool)(await cmd.ExecuteScalarAsync(ct))!;
    }

    public async ValueTask<bool> TryReserveStorageAsync(Guid userId, string objectKey, Guid? pageId, long bytes, CancellationToken ct)
    {
        await using var cmd = db.CreateCommand("SELECT public.fn_storage_reserve($1, $2, $3, $4, $5)");
        cmd.Parameters.Add(Uuid(userId));
        cmd.Parameters.Add(new NpgsqlParameter { Value = objectKey, NpgsqlDbType = NpgsqlDbType.Text });
        cmd.Parameters.Add(new NpgsqlParameter { Value = (object?)pageId ?? DBNull.Value, NpgsqlDbType = NpgsqlDbType.Uuid });
        cmd.Parameters.Add(new NpgsqlParameter { Value = bytes, NpgsqlDbType = NpgsqlDbType.Bigint });
        cmd.Parameters.Add(new NpgsqlParameter { Value = _allPro, NpgsqlDbType = NpgsqlDbType.Boolean });
        return (bool)(await cmd.ExecuteScalarAsync(ct))!;
    }

    private static NpgsqlParameter Uuid(Guid value) => new() { Value = value, NpgsqlDbType = NpgsqlDbType.Uuid };
}
