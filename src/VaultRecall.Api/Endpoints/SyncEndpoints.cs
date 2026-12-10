using System.Data;
using System.Security.Claims;
using System.Text.Json;
using Microsoft.AspNetCore.Http.Json;
using Microsoft.Extensions.Options;
using Npgsql;
using NpgsqlTypes;
using VaultRecall.Api.Http;
using VaultRecall.Shared.Clock;
using VaultRecall.Shared.Security;
using VaultRecall.Shared.Storage;

namespace VaultRecall.Api.Endpoints;

/// <summary>HLC delta-sync: push = fn_apply_sync_batch, pull = commit-ordered server_version keyset.</summary>
internal static class SyncEndpoints
{
    public const int MaxMutations = 200;
    public const int MaxPullLimit = 500;

    /// <summary>Hard cap on the DECOMPRESSED push body (gzip-bomb guard).</summary>
    public const long MaxPushBodyBytes = 8 * 1024 * 1024;

    /// <summary>An hlc_ts further ahead than this would win Last-Write-Wins forever; reject it.</summary>
    public static readonly TimeSpan MaxHlcFutureDrift = TimeSpan.FromHours(1);

    private static readonly HashSet<string> EntityTypes =
        new(["document", "document_page", "knowledge_item", "review_schedule"], StringComparer.Ordinal);

    // Each branch is index-ordered on (user_id, server_version) and capped, so the merge reads at most 4*(limit+1) rows.
    // Rows are rendered to JSON in SQL: the API streams them without materializing entities.
    private const string PullSql = """
        (SELECT 'document' AS entity_type, d.server_version AS v,
                jsonb_build_object('id', d.id, 'title', d.title, 'doc_category', d.doc_category, 'page_count', d.page_count,
                                   'hlc_ts', d.hlc_ts, 'updated_at', d.updated_at, 'deleted_at', d.deleted_at)::text AS data
           FROM public.documents d WHERE d.user_id = $1 AND d.server_version > $2 ORDER BY d.server_version LIMIT $3)
        UNION ALL
        (SELECT 'document_page', p.server_version,
                jsonb_build_object('id', p.id, 'document_id', p.document_id, 'page_index', p.page_index,
                                   'r2_object_key', p.r2_object_key, 'ocr_raw_text', p.ocr_raw_text,
                                   'ocr_blocks_json', p.ocr_blocks_json, 'hlc_ts', p.hlc_ts,
                                   'updated_at', p.updated_at, 'deleted_at', p.deleted_at)::text
           FROM public.document_pages p WHERE p.user_id = $1 AND p.server_version > $2 ORDER BY p.server_version LIMIT $3)
        UNION ALL
        (SELECT 'knowledge_item', k.server_version,
                jsonb_build_object('id', k.id, 'page_id', k.page_id, 'document_id', k.document_id, 'item_type', k.item_type,
                                   'prompt_text', k.prompt_text, 'answer_text', k.answer_text,
                                   'occlusion_masks_json', k.occlusion_masks_json, 'meta_json', k.meta_json,
                                   'hlc_ts', k.hlc_ts, 'updated_at', k.updated_at, 'deleted_at', k.deleted_at)::text
           FROM public.knowledge_items k WHERE k.user_id = $1 AND k.server_version > $2 ORDER BY k.server_version LIMIT $3)
        UNION ALL
        (SELECT 'review_schedule', r.server_version,
                jsonb_build_object('item_id', r.item_id, 'schedule_mode', r.schedule_mode, 'fsrs_state', r.fsrs_state,
                                   'stability', r.stability, 'difficulty', r.difficulty, 'elapsed_days', r.elapsed_days,
                                   'scheduled_days', r.scheduled_days, 'reps', r.reps, 'lapses', r.lapses,
                                   'next_due_at', r.next_due_at, 'last_reviewed_at', r.last_reviewed_at,
                                   'hlc_ts', r.hlc_ts, 'updated_at', r.updated_at)::text
           FROM public.review_schedules r WHERE r.user_id = $1 AND r.server_version > $2 ORDER BY r.server_version LIMIT $3)
        ORDER BY v
        LIMIT $3
        """;

    public static IEndpointRouteBuilder MapSyncEndpoints(this IEndpointRouteBuilder app)
    {
        var group = app.MapGroup("/api/v1/sync").RequireAuthorization();
        group.MapPost("/push", PushAsync);
        group.MapGet("/pull", Pull);
        return app;
    }

    /// <summary>Synced rows are keyed by users.id (uuid): the JWT sub must be a UUID.</summary>
    internal static bool TryGetUserGuid(ClaimsPrincipal user, out Guid userId) =>
        Guid.TryParse(user.GetUserId(), out userId) && userId != Guid.Empty;

    internal static IResult Problem(int status, string code, string? detail = null) =>
        Results.Problem(statusCode: status, title: code, detail: detail);

    private static async Task<IResult> PushAsync(
        HttpRequest request,
        ClaimsPrincipal user,
        NpgsqlDataSource db,
        IOptions<JsonOptions> json,
        TimeProvider time,
        CancellationToken ct)
    {
        if (!TryGetUserGuid(user, out var userId))
        {
            return Problem(StatusCodes.Status403Forbidden, "auth.sub_not_uuid");
        }

        if (request.ContentLength > MaxPushBodyBytes)
        {
            return Problem(StatusCodes.Status413PayloadTooLarge, "sync.body_too_large");
        }

        PushRequest? body;
        try
        {
            // RequestDecompression has already swapped in the decompressing stream; bound what we actually read.
            await using var bounded = new MaxLengthReadStream(request.Body, MaxPushBodyBytes);
            body = await JsonSerializer.DeserializeAsync<PushRequest>(bounded, json.Value.SerializerOptions, ct);
        }
        catch (BodyTooLargeException)
        {
            return Problem(StatusCodes.Status413PayloadTooLarge, "sync.body_too_large");
        }
        catch (Exception ex) when (ex is JsonException or InvalidDataException)
        {
            return Problem(StatusCodes.Status400BadRequest, "sync.invalid_body");
        }

        var mutations = body?.Mutations;
        if (mutations is null)
        {
            return Problem(StatusCodes.Status400BadRequest, "sync.invalid_body", "'mutations' array is required.");
        }

        if (mutations.Count > MaxMutations)
        {
            return Problem(StatusCodes.Status400BadRequest, "sync.batch_too_large", $"At most {MaxMutations} mutations per push.");
        }

        var results = new PushResult[mutations.Count];
        var accepted = new List<(int Index, Mutation M)>(mutations.Count);
        var maxWallMs = (time.GetUtcNow() + MaxHlcFutureDrift).ToUnixTimeMilliseconds();
        for (var i = 0; i < mutations.Count; i++)
        {
            var m = mutations[i];
            var error = Validate(m, userId, maxWallMs);
            if (error is null)
            {
                accepted.Add((i, m!));
            }
            else
            {
                results[i] = new PushResult(m?.MutationId ?? Guid.Empty, "rejected", error);
            }
        }

        if (accepted.Count > 0)
        {
            try
            {
                await ApplyAsync(db, userId, accepted, results, json.Value.SerializerOptions, ct);
            }
            catch (PostgresException ex) when (ex.SqlState == PostgresErrorCodes.ForeignKeyViolation)
            {
                // Deferred FK checked at COMMIT: a referenced parent is in neither this batch nor the database.
                return Problem(StatusCodes.Status409Conflict, "sync.missing_parent", ex.ConstraintName);
            }
        }

        return Results.Ok(new PushResponse(results));
    }

    private static string? Validate(Mutation? m, Guid userId, long maxWallMs)
    {
        if (m is null || m.MutationId == Guid.Empty)
        {
            return "mutation_id_required";
        }

        if (m.EntityId == Guid.Empty)
        {
            return "entity_id_required";
        }

        if (m.EntityType is null || !EntityTypes.Contains(m.EntityType))
        {
            return "entity_type_invalid";
        }

        if (!HlcTimestamp.TryParse(m.HlcTs, out var hlc))
        {
            return "hlc_ts_invalid";
        }

        if (hlc.WallMs > maxWallMs)
        {
            return "hlc_ts_in_future";
        }

        if (m.Payload.ValueKind != JsonValueKind.Object)
        {
            return "payload_must_be_object";
        }

        // Mirrors ck_pages_r2_key_owner: a page may only reference users/{caller}/pages/{page_id}.webp.
        if (m.EntityType == "document_page"
            && m.Payload.TryGetProperty("r2_object_key", out var key)
            && key.ValueKind != JsonValueKind.Null
            && (key.ValueKind != JsonValueKind.String || !ObjectKeys.IsPageImageKey(key.GetString(), userId, m.EntityId)))
        {
            return "r2_object_key_invalid";
        }

        return null;
    }

    private static async Task ApplyAsync(
        NpgsqlDataSource db, Guid userId, List<(int Index, Mutation M)> accepted, PushResult[] results,
        JsonSerializerOptions jsonOptions, CancellationToken ct)
    {
        var batch = new List<Mutation>(accepted.Count);
        foreach (var (_, m) in accepted)
        {
            batch.Add(m);
        }

        await using var conn = await db.OpenConnectionAsync(ct);
        await using var tx = await conn.BeginTransactionAsync(IsolationLevel.ReadCommitted, ct);
        await using (var cmd = new NpgsqlCommand("SELECT out_mutation_id, out_status, out_error FROM public.fn_apply_sync_batch($1, $2)", conn, tx))
        {
            cmd.Parameters.Add(new NpgsqlParameter { Value = userId, NpgsqlDbType = NpgsqlDbType.Uuid });
            cmd.Parameters.Add(new NpgsqlParameter
            {
                Value = JsonSerializer.Serialize(batch, jsonOptions),
                NpgsqlDbType = NpgsqlDbType.Jsonb,
            });

            await using var reader = await cmd.ExecuteReaderAsync(ct);
            var i = 0;
            while (await reader.ReadAsync(ct))
            {
                // The function emits exactly one row per input mutation, in input order.
                results[accepted[i++].Index] = new PushResult(
                    reader.GetGuid(0), reader.GetString(1), await reader.IsDBNullAsync(2, ct) ? null : reader.GetString(2));
            }

            if (i != accepted.Count)
            {
                throw new InvalidOperationException($"fn_apply_sync_batch returned {i} rows for {accepted.Count} mutations.");
            }
        }

        await tx.CommitAsync(ct);
    }

    private static IResult Pull(
        ClaimsPrincipal user,
        NpgsqlDataSource db,
        [Microsoft.AspNetCore.Mvc.FromQuery(Name = "after_version")] long? afterVersion,
        [Microsoft.AspNetCore.Mvc.FromQuery(Name = "limit")] int? limit)
    {
        if (!TryGetUserGuid(user, out var userId))
        {
            return Problem(StatusCodes.Status403Forbidden, "auth.sub_not_uuid");
        }

        var after = afterVersion ?? 0;
        var take = limit ?? MaxPullLimit;
        if (after < 0 || take is < 1 or > MaxPullLimit)
        {
            return Problem(StatusCodes.Status400BadRequest, "sync.invalid_cursor", $"after_version >= 0, limit 1..{MaxPullLimit}.");
        }

        return new PullResult(db, userId, after, take);
    }

    /// <summary>
    /// Streams <c>{"items":[{entity_type, version, data}], "next_after_version", "has_more"}</c> straight from the
    /// data reader: up to 500 OCR pages are never buffered as objects. The query runs before the status line is
    /// written, so DB errors still surface as 500 instead of a truncated 200.
    /// </summary>
    private sealed class PullResult(NpgsqlDataSource db, Guid userId, long afterVersion, int limit) : IResult
    {
        private const int FlushThresholdBytes = 32 * 1024;

        public async Task ExecuteAsync(HttpContext http)
        {
            var ct = http.RequestAborted;
            await using var cmd = db.CreateCommand(PullSql);
            cmd.Parameters.Add(new NpgsqlParameter { Value = userId, NpgsqlDbType = NpgsqlDbType.Uuid });
            cmd.Parameters.Add(new NpgsqlParameter { Value = afterVersion, NpgsqlDbType = NpgsqlDbType.Bigint });
            cmd.Parameters.Add(new NpgsqlParameter { Value = limit + 1, NpgsqlDbType = NpgsqlDbType.Integer });
            await using var reader = await cmd.ExecuteReaderAsync(CommandBehavior.SequentialAccess, ct);

            http.Response.StatusCode = StatusCodes.Status200OK;
            http.Response.ContentType = "application/json; charset=utf-8";
            var pipe = http.Response.BodyWriter;
            await using var json = new Utf8JsonWriter(pipe);

            json.WriteStartObject();
            json.WriteStartArray("items");
            var count = 0;
            var last = afterVersion;
            var hasMore = false;
            while (await reader.ReadAsync(ct))
            {
                if (count == limit)
                {
                    hasMore = true;
                    break;
                }

                var entityType = reader.GetString(0);
                last = reader.GetInt64(1);
                json.WriteStartObject();
                json.WriteString("entity_type", entityType);
                json.WriteNumber("version", last);
                json.WritePropertyName("data");
                json.WriteRawValue(reader.GetString(2), skipInputValidation: true);
                json.WriteEndObject();
                count++;

                if (json.BytesPending > FlushThresholdBytes)
                {
                    json.Flush();
                    await pipe.FlushAsync(ct);
                }
            }

            json.WriteEndArray();
            json.WriteNumber("next_after_version", last);
            json.WriteBoolean("has_more", hasMore);
            json.WriteEndObject();
            json.Flush();
            await pipe.FlushAsync(ct);
        }
    }

    internal sealed record PushRequest(List<Mutation?>? Mutations);

    internal sealed record Mutation(Guid MutationId, string? EntityType, Guid EntityId, string? HlcTs, JsonElement Payload);

    private sealed record PushResult(Guid MutationId, string Status, string? Error);

    private sealed record PushResponse(PushResult[] Results);
}
