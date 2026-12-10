using Npgsql;
using NpgsqlTypes;

namespace VaultRecall.Api.Jobs;

/// <summary>Enqueues periodic maintenance as singleton jobs (dedupe_key), so N instances still yield one job.</summary>
internal sealed class MaintenanceScheduler(JobQueue queue, ILogger<MaintenanceScheduler> logger) : BackgroundService
{
    private static readonly TimeSpan Period = TimeSpan.FromHours(6);

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        using var timer = new PeriodicTimer(Period);
        do
        {
            try
            {
                if (await queue.EnqueueAsync(PurgeSyncDedupHandler.Type, dedupeKey: PurgeSyncDedupHandler.Type, ct: stoppingToken))
                {
                    logger.LogInformation("Enqueued {Job}", PurgeSyncDedupHandler.Type);
                }
            }
            catch (NpgsqlException ex)
            {
                logger.LogWarning(ex, "Could not enqueue maintenance jobs; next attempt in {Period}", Period);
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
