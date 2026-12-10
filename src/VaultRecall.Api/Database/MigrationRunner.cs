using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using Npgsql;

namespace VaultRecall.Api.Database;

/// <summary>
/// Zero-dependency forward-only migrator for the embedded <c>db/migrations/*.sql</c> files.
/// <list type="bullet">
/// <item>Serialized across instances by a session-level <c>pg_advisory_lock</c> on a dedicated connection.</item>
/// <item>Each file runs in its own transaction together with its <c>schema_migrations</c> row (all or nothing).</item>
/// <item>Checksums are SHA-256 over BOM-less, LF-normalized text, so a CRLF checkout (Windows autocrlf) and an LF
///       checkout (Linux/Docker) hash identically. An applied file whose checksum changed aborts startup.</item>
/// <item>Legacy baseline: when <c>schema_migrations</c> does not exist yet, a file carrying a
///       <c>-- vr:applied-if: &lt;SELECT boolean&gt;</c> header whose probe is true is recorded as applied without
///       running (databases created by the old docker initdb path).</item>
/// </list>
/// </summary>
internal sealed class MigrationRunner(NpgsqlDataSource db, ILogger<MigrationRunner> logger)
{
    /// <summary>Arbitrary constant shared by every VaultRecall instance: "VRMIGRAT" as a 64-bit key.</summary>
    private const long AdvisoryLockKey = 0x5652_4D49_4752_4154;
    private const string ResourcePrefix = "migrations/";
    private const string ProbePrefix = "-- vr:applied-if:";
    private static readonly TimeSpan LockWait = TimeSpan.FromMinutes(2);

    public async Task<int> RunAsync(CancellationToken ct)
    {
        var migrations = LoadEmbedded();
        await using var conn = await db.OpenConnectionAsync(ct);
        await AcquireLockAsync(conn, ct);
        try
        {
            var legacy = !await ScalarAsync<bool>(conn, "SELECT to_regclass('public.schema_migrations') IS NOT NULL", ct);
            await ExecAsync(conn, """
                CREATE TABLE IF NOT EXISTS public.schema_migrations (
                    version      text        PRIMARY KEY,
                    checksum     text        NOT NULL,
                    applied_at   timestamptz NOT NULL DEFAULT now(),
                    execution_ms int         NOT NULL DEFAULT 0,
                    baselined    boolean     NOT NULL DEFAULT false
                )
                """, ct);

            var applied = new Dictionary<string, string>(StringComparer.Ordinal);
            await using (var cmd = new NpgsqlCommand("SELECT version, checksum FROM public.schema_migrations", conn))
            await using (var reader = await cmd.ExecuteReaderAsync(ct))
            {
                while (await reader.ReadAsync(ct))
                {
                    applied[reader.GetString(0)] = reader.GetString(1);
                }
            }

            var drifted = migrations.Where(m => applied.TryGetValue(m.Version, out var sum) && sum != m.Checksum).Select(m => m.Version).ToList();
            if (drifted.Count > 0)
            {
                throw new InvalidOperationException(
                    $"Applied migrations were modified after deployment: {string.Join(", ", drifted)}. Add a new migration instead.");
            }

            var known = migrations.Select(m => m.Version).ToHashSet(StringComparer.Ordinal);
            foreach (var unknown in applied.Keys.Where(v => !known.Contains(v)))
            {
                logger.LogWarning("Database has migration {Version} that this build does not know (newer schema than code?)", unknown);
            }

            var count = 0;
            foreach (var m in migrations.Where(m => !applied.ContainsKey(m.Version)))
            {
                await ApplyAsync(conn, m, legacy, ct);
                count++;
            }

            logger.LogInformation("Migrations up to date: {Applied} applied now, {Total} known", count, migrations.Count);
            return count;
        }
        finally
        {
            // Pooled connections keep session locks: release explicitly (DISCARD ALL on return is only a backstop).
            await ExecAsync(conn, $"SELECT pg_advisory_unlock({AdvisoryLockKey})", CancellationToken.None);
        }
    }

    private async Task ApplyAsync(NpgsqlConnection conn, Migration m, bool legacy, CancellationToken ct)
    {
        var started = Stopwatch.GetTimestamp();
        await using var tx = await conn.BeginTransactionAsync(ct);

        var baselined = legacy && m.Probe is not null && await ScalarAsync<bool>(conn, m.Probe, ct, tx);
        if (!baselined)
        {
            await using var script = new NpgsqlCommand(m.Sql, conn, tx) { CommandTimeout = 0 };
            await script.ExecuteNonQueryAsync(ct);
        }

        var elapsedMs = (int)Stopwatch.GetElapsedTime(started).TotalMilliseconds;
        await using (var record = new NpgsqlCommand(
            "INSERT INTO public.schema_migrations (version, checksum, execution_ms, baselined) VALUES ($1, $2, $3, $4)", conn, tx))
        {
            record.Parameters.Add(new NpgsqlParameter { Value = m.Version });
            record.Parameters.Add(new NpgsqlParameter { Value = m.Checksum });
            record.Parameters.Add(new NpgsqlParameter { Value = elapsedMs });
            record.Parameters.Add(new NpgsqlParameter { Value = baselined });
            await record.ExecuteNonQueryAsync(ct);
        }

        await tx.CommitAsync(ct);
        logger.LogInformation(
            baselined ? "Migration {Version} baselined (already present in legacy database)" : "Migration {Version} applied in {Ms} ms",
            m.Version, elapsedMs);
    }

    private async Task AcquireLockAsync(NpgsqlConnection conn, CancellationToken ct)
    {
        var deadline = Stopwatch.GetTimestamp() + (long)(LockWait.TotalSeconds * Stopwatch.Frequency);
        while (!await ScalarAsync<bool>(conn, $"SELECT pg_try_advisory_lock({AdvisoryLockKey})", ct))
        {
            if (Stopwatch.GetTimestamp() > deadline)
            {
                throw new TimeoutException($"Could not acquire the migration lock within {LockWait}.");
            }

            logger.LogInformation("Waiting for another instance to finish migrations...");
            await Task.Delay(TimeSpan.FromSeconds(1), ct);
        }
    }

    internal static List<Migration> LoadEmbedded()
    {
        var asm = typeof(MigrationRunner).Assembly;
        var list = new List<Migration>();
        foreach (var name in asm.GetManifestResourceNames().Where(n => n.StartsWith(ResourcePrefix, StringComparison.Ordinal)).Order(StringComparer.Ordinal))
        {
            using var stream = asm.GetManifestResourceStream(name)!;
            using var reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
            var sql = Normalize(reader.ReadToEnd());
            var version = Path.GetFileNameWithoutExtension(name[ResourcePrefix.Length..]);
            list.Add(new Migration(version, sql, Checksum(sql), ReadProbe(sql)));
        }

        return list.Count > 0 ? list : throw new InvalidOperationException("No embedded migrations found.");
    }

    /// <summary>Strips a UTF-8 BOM and folds CRLF/CR to LF before hashing and executing.</summary>
    internal static string Normalize(string sql) =>
        sql.TrimStart('﻿').Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');

    internal static string Checksum(string normalizedSql) =>
        Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(normalizedSql)));

    private static string? ReadProbe(string sql)
    {
        var end = sql.IndexOf('\n', StringComparison.Ordinal);
        var firstLine = end < 0 ? sql : sql[..end];
        return firstLine.StartsWith(ProbePrefix, StringComparison.Ordinal) ? firstLine[ProbePrefix.Length..].Trim() : null;
    }

    private static async Task<T> ScalarAsync<T>(NpgsqlConnection conn, string sql, CancellationToken ct, NpgsqlTransaction? tx = null)
    {
        await using var cmd = new NpgsqlCommand(sql, conn, tx);
        return (T)(await cmd.ExecuteScalarAsync(ct))!;
    }

    private static async Task ExecAsync(NpgsqlConnection conn, string sql, CancellationToken ct)
    {
        await using var cmd = new NpgsqlCommand(sql, conn);
        await cmd.ExecuteNonQueryAsync(ct);
    }

    internal sealed record Migration(string Version, string Sql, string Checksum, string? Probe);
}
