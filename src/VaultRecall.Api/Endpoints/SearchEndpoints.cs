using System.Buffers.Binary;
using System.Buffers.Text;
using System.Security.Claims;
using Microsoft.AspNetCore.Mvc;
using Npgsql;
using NpgsqlTypes;

namespace VaultRecall.Api.Endpoints;

/// <summary>Hybrid fuzzy OCR search over the caller's own pages (fn_search_pages).</summary>
internal static class SearchEndpoints
{
    public const int MinQueryLength = 2;
    public const int MaxQueryLength = 200;
    public const int MaxLimit = 30;

    private const string SearchSql =
        "SELECT page_id, document_id, page_index, doc_title, score, snippet FROM public.fn_search_pages($1, $2, $3, $4, $5)";

    // Cursor = base64url(score as IEEE-754 double LE || page id), so keyset equality is bit-exact.
    private const int CursorBytes = sizeof(double) + 16;

    public static IEndpointRouteBuilder MapSearchEndpoints(this IEndpointRouteBuilder app)
    {
        app.MapGet("/api/v1/pages/search", SearchAsync).RequireAuthorization();
        return app;
    }

    private static async Task<IResult> SearchAsync(
        ClaimsPrincipal user,
        NpgsqlDataSource db,
        [FromQuery(Name = "q")] string? q,
        [FromQuery(Name = "limit")] int? limit,
        [FromQuery(Name = "cursor")] string? cursor,
        CancellationToken ct)
    {
        if (!SyncEndpoints.TryGetUserGuid(user, out var userId))
        {
            return SyncEndpoints.Problem(StatusCodes.Status403Forbidden, "auth.sub_not_uuid");
        }

        var query = q?.Trim();
        if (query is null || query.Length is < MinQueryLength or > MaxQueryLength)
        {
            return SyncEndpoints.Problem(StatusCodes.Status400BadRequest, "search.invalid_query", $"q must be {MinQueryLength}-{MaxQueryLength} chars.");
        }

        var take = limit ?? MaxLimit;
        if (take is < 1 or > MaxLimit)
        {
            return SyncEndpoints.Problem(StatusCodes.Status400BadRequest, "search.invalid_limit", $"limit must be 1-{MaxLimit}.");
        }

        double? afterScore = null;
        Guid? afterId = null;
        if (!string.IsNullOrEmpty(cursor))
        {
            if (!TryDecodeCursor(cursor, out var score, out var id))
            {
                return SyncEndpoints.Problem(StatusCodes.Status400BadRequest, "search.invalid_cursor");
            }

            afterScore = score;
            afterId = id;
        }

        await using var cmd = db.CreateCommand(SearchSql);
        cmd.Parameters.Add(new NpgsqlParameter { Value = userId, NpgsqlDbType = NpgsqlDbType.Uuid });
        cmd.Parameters.Add(new NpgsqlParameter { Value = query, NpgsqlDbType = NpgsqlDbType.Text });
        cmd.Parameters.Add(new NpgsqlParameter { Value = take, NpgsqlDbType = NpgsqlDbType.Integer });
        cmd.Parameters.Add(new NpgsqlParameter { Value = (object?)afterScore ?? DBNull.Value, NpgsqlDbType = NpgsqlDbType.Double });
        cmd.Parameters.Add(new NpgsqlParameter { Value = (object?)afterId ?? DBNull.Value, NpgsqlDbType = NpgsqlDbType.Uuid });

        var items = new List<SearchHit>(take);
        await using (var reader = await cmd.ExecuteReaderAsync(ct))
        {
            while (await reader.ReadAsync(ct))
            {
                items.Add(new SearchHit(
                    reader.GetGuid(0), reader.GetGuid(1), reader.GetInt16(2), reader.GetString(3), reader.GetDouble(4), reader.GetString(5)));
            }
        }

        var next = items.Count == take ? EncodeCursor(items[^1].Score, items[^1].PageId) : null;
        return Results.Ok(new SearchResponse(items, next));
    }

    private static string EncodeCursor(double score, Guid id)
    {
        Span<byte> buf = stackalloc byte[CursorBytes];
        BinaryPrimitives.WriteDoubleLittleEndian(buf, score);
        id.TryWriteBytes(buf[sizeof(double)..]);
        return Base64Url.EncodeToString(buf);
    }

    private static bool TryDecodeCursor(string cursor, out double score, out Guid id)
    {
        score = 0;
        id = Guid.Empty;
        Span<byte> buf = stackalloc byte[CursorBytes];
        if (cursor.Length != Base64Url.GetEncodedLength(CursorBytes)
            || !Base64Url.TryDecodeFromChars(cursor, buf, out var written) || written != CursorBytes)
        {
            return false;
        }

        score = BinaryPrimitives.ReadDoubleLittleEndian(buf);
        id = new Guid(buf[sizeof(double)..]);
        return double.IsFinite(score);
    }

    private sealed record SearchHit(Guid PageId, Guid DocumentId, short PageIndex, string DocTitle, double Score, string Snippet);

    private sealed record SearchResponse(List<SearchHit> Items, string? NextCursor);
}
