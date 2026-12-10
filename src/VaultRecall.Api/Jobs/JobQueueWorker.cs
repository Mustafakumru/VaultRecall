using System.Globalization;
using System.Text.Json;
using Npgsql;
using NpgsqlTypes;

namespace VaultRecall.Api.Jobs;

/// <summary>
/// Lease-based consumer of <c>background_jobs</c>:
/// claim (FOR UPDATE SKIP LOCKED → status='processing', attempts+1, locked_at=now()) → run outside any row lock →
/// complete (DELETE) or fail (retry with exponential backoff, 'failed' after MaxAttempts).
/// Every completion/failure write is fenced on (id, status='processing', attempts = claimed attempts), so a worker
/// whose lease expired and whose job was re-claimed elsewhere cannot overwrite the newer attempt.
/// Jobs run sequentially: 2 vCPU budget, and handlers are I/O-bound.
/// </summary>
internal sealed class JobQueueWorker(
    NpgsqlDataSource db, IEnumerable<IJobHandler> handlers, ILogger<JobQueueWorker> logger) : BackgroundService
{
    private const string ReapSql = """
        UPDATE public.background_jobs
           SET status = CASE WHEN attempts >= $2 THEN 'failed' ELSE 'pending' END,
               locked_at = NULL, run_at = now(), last_error = 'lease expired'
         WHERE status = 'processing' AND locked_at < now() - $1
        """;

    private const string ClaimSql = """
        WITH c AS (
            SELECT id FROM public.background_jobs
             WHERE status = 'pending' AND run_at <= now()
             ORDER BY run_at
             LIMIT $1
             FOR UPDATE SKIP LOCKED
        )
        UPDATE public.background_jobs j
           SET status = 'processing', attempts = j.attempts + 1, locked_at = now()
          FROM c
         WHERE j.id = c.id
        RETURNING j.id, j.job_type, j.payload_json::text, j.attempts
        """;

    private const string CompleteSql =
        "DELETE FROM public.background_jobs WHERE id = $1 AND status = 'processing' AND attempts = $2";

    private const string FailSql = """
        UPDATE public.background_jobs
           SET status = CASE WHEN $3 OR attempts >= $4 THEN 'failed' ELSE 'pending' END,
               run_at = now() + $5, locked_at = NULL, last_error = $6
         WHERE id = $1 AND status = 'processing' AND attempts = $2
        """;

    private readonly Dictionary<string, IJobHandler> _handlers = handlers.ToDictionary(h => h.JobType, StringComparer.Ordinal);

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        logger.LogInformation("Job worker started ({Types})", string.Join(", ", _handlers.Keys));
        while (!stoppingToken.IsCancellationRequested)
        {
            var claimed = 0;
            try
            {
                await ReapExpiredLeasesAsync(stoppingToken);
                var jobs = await ClaimAsync(stoppingToken);
                claimed = jobs.Count;
                foreach (var job in jobs)
                {
                    await RunAsync(job, stoppingToken);
                }
            }
            catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
            {
                break;
            }
            catch (Exception ex) when (ex is NpgsqlException or TimeoutException)
            {
                logger.LogWarning(ex, "Job queue poll failed; retrying");
            }

            if (claimed < JobQueueLimits.BatchSize)
            {
                // Full batch => more work is likely waiting: poll again immediately.
                try
                {
                    await Task.Delay(JobQueueLimits.PollInterval, stoppingToken);
                }
                catch (OperationCanceledException)
                {
                    break;
                }
            }
        }
    }

    private async Task RunAsync(JobContext job, CancellationToken stoppingToken)
    {
        if (!_handlers.TryGetValue(job.JobType, out var handler))
        {
            await FailAsync(job, $"no handler for job_type '{job.JobType}'", permanent: true, CancellationToken.None);
            return;
        }

        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(stoppingToken);
        timeout.CancelAfter(JobQueueLimits.HandlerTimeout);
        try
        {
            await handler.HandleAsync(job, timeout.Token);
            if (!await ExecFencedAsync(CompleteSql, job, CancellationToken.None))
            {
                logger.LogWarning("Job {Id} completed after its lease was lost; result discarded by fence", job.Id);
            }
        }
        catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
        {
            // Shutdown: hand the job back right away (the attempt still counts, so a crash loop cannot spin forever).
            await FailAsync(job, "worker shutdown", permanent: false, CancellationToken.None, retryNow: true);
            throw;
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Job {Id} ({Type}) attempt {Attempt} failed", job.Id, job.JobType, job.Attempt);
            await FailAsync(job, ex.GetType().Name + ": " + ex.Message, permanent: false, CancellationToken.None);
        }
    }

    private async Task ReapExpiredLeasesAsync(CancellationToken ct)
    {
        await using var cmd = db.CreateCommand(ReapSql);
        cmd.Parameters.Add(new NpgsqlParameter { Value = JobQueueLimits.Lease, NpgsqlDbType = NpgsqlDbType.Interval });
        cmd.Parameters.Add(new NpgsqlParameter { Value = JobQueueLimits.MaxAttempts, NpgsqlDbType = NpgsqlDbType.Integer });
        var reaped = await cmd.ExecuteNonQueryAsync(ct);
        if (reaped > 0)
        {
            logger.LogWarning("Reclaimed {Count} jobs whose lease expired", reaped);
        }
    }

    private async Task<List<JobContext>> ClaimAsync(CancellationToken ct)
    {
        var jobs = new List<JobContext>(JobQueueLimits.BatchSize);
        await using var cmd = db.CreateCommand(ClaimSql);
        cmd.Parameters.Add(new NpgsqlParameter { Value = JobQueueLimits.BatchSize, NpgsqlDbType = NpgsqlDbType.Integer });
        await using var reader = await cmd.ExecuteReaderAsync(ct);
        while (await reader.ReadAsync(ct))
        {
            using var payload = JsonDocument.Parse(reader.GetString(2));
            jobs.Add(new JobContext(reader.GetInt64(0), reader.GetString(1), payload.RootElement.Clone(), reader.GetInt16(3)));
        }

        return jobs;
    }

    private async Task FailAsync(JobContext job, string error, bool permanent, CancellationToken ct, bool retryNow = false)
    {
        // 1, 2, 4, 8 ... minutes, capped at 1 hour.
        var backoff = retryNow ? TimeSpan.Zero : TimeSpan.FromMinutes(Math.Min(60, Math.Pow(2, job.Attempt - 1)));
        await using var cmd = db.CreateCommand(FailSql);
        AddFence(cmd, job);
        cmd.Parameters.Add(new NpgsqlParameter { Value = permanent, NpgsqlDbType = NpgsqlDbType.Boolean });
        cmd.Parameters.Add(new NpgsqlParameter { Value = JobQueueLimits.MaxAttempts, NpgsqlDbType = NpgsqlDbType.Integer });
        cmd.Parameters.Add(new NpgsqlParameter { Value = backoff, NpgsqlDbType = NpgsqlDbType.Interval });
        cmd.Parameters.Add(new NpgsqlParameter { Value = Truncate(error), NpgsqlDbType = NpgsqlDbType.Text });
        if (await cmd.ExecuteNonQueryAsync(ct) == 0)
        {
            logger.LogWarning("Job {Id} failure not recorded: lease was lost (fenced)", job.Id);
        }
    }

    private async Task<bool> ExecFencedAsync(string sql, JobContext job, CancellationToken ct)
    {
        await using var cmd = db.CreateCommand(sql);
        AddFence(cmd, job);
        return await cmd.ExecuteNonQueryAsync(ct) == 1;
    }

    private static void AddFence(NpgsqlCommand cmd, JobContext job)
    {
        cmd.Parameters.Add(new NpgsqlParameter { Value = job.Id, NpgsqlDbType = NpgsqlDbType.Bigint });
        cmd.Parameters.Add(new NpgsqlParameter { Value = (short)job.Attempt, NpgsqlDbType = NpgsqlDbType.Smallint });
    }

    private static string Truncate(string s) =>
        s.Length <= 1000 ? s : string.Create(CultureInfo.InvariantCulture, $"{s.AsSpan(0, 997)}...");
}
