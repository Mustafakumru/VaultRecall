using System.Text.Json;
using Npgsql;
using NpgsqlTypes;

namespace VaultRecall.Api.Jobs;

/// <summary>Handles one <c>background_jobs.job_type</c>. Must be idempotent: a job may run more than once.</summary>
internal interface IJobHandler
{
    string JobType { get; }

    Task HandleAsync(JobContext job, CancellationToken ct);
}

internal sealed record JobContext(long Id, string JobType, JsonElement Payload, int Attempt);

internal static class JobQueueLimits
{
    public static readonly TimeSpan PollInterval = TimeSpan.FromSeconds(5);
    public static readonly TimeSpan Lease = TimeSpan.FromMinutes(10);
    public static readonly TimeSpan HandlerTimeout = TimeSpan.FromMinutes(5); // < Lease: a healthy worker never loses its lease
    public static readonly TimeSpan MaxLag = TimeSpan.FromMinutes(5);          // /health threshold (spec 04 §2)
    public const int BatchSize = 10;
    public const int MaxAttempts = 5;
}

/// <summary>Producer side of the durable PostgreSQL job queue.</summary>
internal sealed class JobQueue(NpgsqlDataSource db)
{
    /// <summary>
    /// Enqueues a job. With <paramref name="dedupeKey"/>, at most one pending/processing job per key exists
    /// (ux_jobs_active_dedupe); a duplicate enqueue is a no-op and returns false.
    /// </summary>
    public async Task<bool> EnqueueAsync(
        string jobType, object? payload = null, DateTimeOffset? runAt = null, string? dedupeKey = null, CancellationToken ct = default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(jobType);
        await using var cmd = db.CreateCommand("""
            INSERT INTO public.background_jobs (job_type, payload_json, run_at, dedupe_key)
            VALUES ($1, $2, coalesce($3, now()), $4)
            ON CONFLICT (dedupe_key) WHERE dedupe_key IS NOT NULL AND status IN ('pending', 'processing') DO NOTHING
            """);
        cmd.Parameters.Add(new NpgsqlParameter { Value = jobType, NpgsqlDbType = NpgsqlDbType.Text });
        cmd.Parameters.Add(new NpgsqlParameter { Value = JsonSerializer.Serialize(payload ?? new { }), NpgsqlDbType = NpgsqlDbType.Jsonb });
        cmd.Parameters.Add(new NpgsqlParameter { Value = (object?)runAt ?? DBNull.Value, NpgsqlDbType = NpgsqlDbType.TimestampTz });
        cmd.Parameters.Add(new NpgsqlParameter { Value = (object?)dedupeKey ?? DBNull.Value, NpgsqlDbType = NpgsqlDbType.Text });
        return await cmd.ExecuteNonQueryAsync(ct) == 1;
    }
}
