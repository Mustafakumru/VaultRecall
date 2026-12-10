using System.Diagnostics;
using System.Globalization;
using Npgsql;
using VaultRecall.Api.Jobs;

namespace VaultRecall.Api.Endpoints;

internal static class HealthEndpoints
{
    private static readonly TimeSpan DbTimeout = TimeSpan.FromSeconds(2);

    // One round trip: connectivity, required extensions, and job lag = age of the oldest DUE pending job
    // (served by ix_jobs_pending). A future-scheduled retry is not lag.
    private const string ProbeSql = """
        SELECT (SELECT count(*)::int FROM pg_extension WHERE extname = ANY('{pg_trgm,unaccent}'::name[])),
               (SELECT coalesce(extract(epoch FROM now() - min(run_at)), 0)::float8
                  FROM public.background_jobs WHERE status = 'pending' AND run_at <= now())
        """;

    private const int RequiredExtensionCount = 2;

    public static IEndpointRouteBuilder MapHealthEndpoints(this IEndpointRouteBuilder app)
    {
        app.MapGet("/health", CheckAsync).ExcludeFromDescription();
        return app;
    }

    private static async Task<IResult> CheckAsync(NpgsqlDataSource db, ILoggerFactory loggers, CancellationToken ct)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(DbTimeout);
        var started = Stopwatch.GetTimestamp();

        try
        {
            await using var cmd = db.CreateCommand(ProbeSql);
            await using var reader = await cmd.ExecuteReaderAsync(cts.Token);
            await reader.ReadAsync(cts.Token);
            var extensions = reader.GetInt32(0);
            var jobLagSeconds = Math.Round(reader.GetDouble(1), 1);
            var latencyMs = Math.Round(Stopwatch.GetElapsedTime(started).TotalMilliseconds, 2);

            string? problem = extensions != RequiredExtensionCount
                ? "missing pg_trgm/unaccent"
                : jobLagSeconds > JobQueueLimits.MaxLag.TotalSeconds
                    ? $"job lag {jobLagSeconds.ToString(CultureInfo.InvariantCulture)}s exceeds {JobQueueLimits.MaxLag.TotalSeconds.ToString(CultureInfo.InvariantCulture)}s"
                    : null;

            return problem is null
                ? Results.Ok(new HealthResponse("healthy", latencyMs, jobLagSeconds))
                : Results.Json(new HealthResponse("degraded", latencyMs, jobLagSeconds, problem), statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        catch (Exception ex) when (ex is NpgsqlException or OperationCanceledException && !ct.IsCancellationRequested)
        {
            loggers.CreateLogger(typeof(HealthEndpoints)).LogWarning(ex, "PostgreSQL health probe failed");
            return Results.Json(new HealthResponse("unhealthy", null, null, "database unreachable"), statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }

    private sealed record HealthResponse(string Status, double? DbLatencyMs, double? JobLagSeconds, string? Detail = null);
}
