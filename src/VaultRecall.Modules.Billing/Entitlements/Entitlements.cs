using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Options;
using Npgsql;
using NpgsqlTypes;

namespace VaultRecall.Modules.Billing.Entitlements;

/// <summary>Server-side tier gate. Every paid capability (cloud binaries, AI, unlimited exports) checks here.</summary>
public interface IEntitlements
{
    /// <summary>True when the user holds an active Pro tier (tier = 'pro' and not past tier_expires_at).</summary>
    ValueTask<bool> HasProAsync(Guid userId, CancellationToken ct);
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

        await using var cmd = db.CreateCommand(
            "SELECT EXISTS (SELECT 1 FROM public.users WHERE id = $1 AND tier = 'pro' AND (tier_expires_at IS NULL OR tier_expires_at > now()))");
        cmd.Parameters.Add(new NpgsqlParameter { Value = userId, NpgsqlDbType = NpgsqlDbType.Uuid });
        return (bool)(await cmd.ExecuteScalarAsync(ct))!;
    }
}

public static class BillingModule
{
    public static IServiceCollection AddBillingModule(this IServiceCollection services, IConfiguration configuration)
    {
        services.AddOptions<BillingOptions>().Bind(configuration.GetSection(BillingOptions.SectionName));
        services.TryAddSingleton<IEntitlements, PostgresEntitlements>();
        return services;
    }
}
