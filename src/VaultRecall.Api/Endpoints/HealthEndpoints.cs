using System.Diagnostics;
using Npgsql;

namespace VaultRecall.Api.Endpoints;

internal static class HealthEndpoints
{
    private static readonly TimeSpan DbTimeout = TimeSpan.FromSeconds(2);

    // Verifies connectivity AND that the init migration's required extensions exist.
    private const string ProbeSql =
        "SELECT count(*)::int FROM pg_extension WHERE extname = ANY('{pg_trgm,unaccent}'::name[])";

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
            var extensions = (int)(await cmd.ExecuteScalarAsync(cts.Token))!;
            var latencyMs = Math.Round(Stopwatch.GetElapsedTime(started).TotalMilliseconds, 2);

            return extensions == RequiredExtensionCount
                ? Results.Ok(new HealthResponse("healthy", latencyMs))
                : Results.Json(new HealthResponse("degraded", latencyMs, "missing pg_trgm/unaccent"), statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        catch (Exception ex) when (ex is NpgsqlException or OperationCanceledException && !ct.IsCancellationRequested)
        {
            loggers.CreateLogger(typeof(HealthEndpoints)).LogWarning(ex, "PostgreSQL health probe failed");
            return Results.Json(new HealthResponse("unhealthy", null, "database unreachable"), statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }

    private sealed record HealthResponse(string Status, double? DbLatencyMs, string? Detail = null);
}
