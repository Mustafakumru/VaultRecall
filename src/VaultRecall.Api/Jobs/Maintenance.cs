using Npgsql;
using NpgsqlTypes;

namespace VaultRecall.Api.Jobs;

/// <summary>Enqueues periodic maintenance as singleton jobs (dedupe_key), so N instances still yield one job.</summary>
internal sealed class MaintenanceScheduler(JobQueue queue, ILogger<MaintenanceScheduler> logger) : BackgroundService
{
    private static readonly TimeSpan Period = TimeSpan.FromHours(6);
    private static readonly string[] Jobs = [PurgeSyncDedupHandler.Type, PurgeRefreshTokensHandler.Type];

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        using var timer = new PeriodicTimer(Period);
        do
        {
            foreach (var job in Jobs)
            {
                try
                {
                    if (await queue.EnqueueAsync(job, dedupeKey: job, ct: stoppingToken))
                    {
                        logger.LogInformation("Enqueued {Job}", job);
                    }
                }
                catch (NpgsqlException ex)
                {
                    logger.LogWarning(ex, "Could not enqueue {Job}; next attempt in {Period}", job, Period);
                }
            }
        }
        while (await timer.WaitForNextTickAsync(stoppingToken)); // throws OperationCanceledException on shutdown: expected
    }
}

/// <summary>
/// Deletes <c>sync_mutations_dedup</c> rows older than 30 days (spec 01 §2) in small batches: short transactions,
/// bounded WAL per statement, and the BRIN index on applied_at keeps each scan cheap.
/// </summary>
internal sealed class PurgeSyncDedupHandler(NpgsqlDataSource db, ILogger<PurgeSyncDedupHandler> logger) : IJobHandler
{
    public const string Type = "purge_sync_dedup";
    public static readonly TimeSpan Retention = TimeSpan.FromDays(30);
    private const int BatchSize = 5000;

    public string JobType => Type;

    public async Task HandleAsync(JobContext job, CancellationToken ct)
    {
        long total = 0;
        int deleted;
        do
        {
            await using var cmd = db.CreateCommand("""
                DELETE FROM public.sync_mutations_dedup
                 WHERE mutation_id IN (SELECT mutation_id FROM public.sync_mutations_dedup
                                        WHERE applied_at < now() - $1 LIMIT $2)
                """);
            cmd.Parameters.Add(new NpgsqlParameter { Value = Retention, NpgsqlDbType = NpgsqlDbType.Interval });
            cmd.Parameters.Add(new NpgsqlParameter { Value = BatchSize, NpgsqlDbType = NpgsqlDbType.Integer });
            deleted = await cmd.ExecuteNonQueryAsync(ct);
            total += deleted;
        }
        while (deleted == BatchSize);

        logger.LogInformation("Purged {Count} sync dedup rows older than {Days} days", total, Retention.TotalDays);
    }
}

/// <summary>
/// Deletes refresh tokens past <c>expires_at</c> (spec: 30-day lifetime) in small batches via ix_refresh_tokens_expires.
/// Revoked-but-unexpired rows are kept on purpose: presenting one must still trigger reuse detection.
/// </summary>
internal sealed class PurgeRefreshTokensHandler(NpgsqlDataSource db, ILogger<PurgeRefreshTokensHandler> logger) : IJobHandler
{
    public const string Type = "purge_refresh_tokens";
    private const int BatchSize = 5000;

    public string JobType => Type;

    public async Task HandleAsync(JobContext job, CancellationToken ct)
    {
        long total = 0;
        int deleted;
        do
        {
            await using var cmd = db.CreateCommand("""
                DELETE FROM public.refresh_tokens
                 WHERE id IN (SELECT id FROM public.refresh_tokens WHERE expires_at < now() LIMIT $1)
                """);
            cmd.Parameters.Add(new NpgsqlParameter { Value = BatchSize, NpgsqlDbType = NpgsqlDbType.Integer });
            deleted = await cmd.ExecuteNonQueryAsync(ct);
            total += deleted;
        }
        while (deleted == BatchSize);

        logger.LogInformation("Purged {Count} expired refresh tokens", total);
    }
}
