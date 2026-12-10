using System.Security.Claims;
using Npgsql;
using NpgsqlTypes;
using VaultRecall.Modules.Billing;
using VaultRecall.Modules.Billing.Entitlements;
using VaultRecall.Shared.Storage;

namespace VaultRecall.Api.Endpoints;

/// <summary>
/// Direct-to-R2 page images. The API only signs; bytes never touch the VPS. Keys are always derived server-side as
/// users/{caller}/pages/{page_id}.webp, so a caller can never sign a URL for another tenant's object.
/// </summary>
internal static class PageImageEndpoints
{
    public const long MaxImageBytes = 4_194_304; // 4 MiB: dense colour diagrams; typical page is 180-350 KB
    private static readonly TimeSpan UploadTtl = TimeSpan.FromMinutes(10);
    private static readonly TimeSpan DownloadTtl = TimeSpan.FromMinutes(15);

    public static IEndpointRouteBuilder MapPageImageEndpoints(this IEndpointRouteBuilder app)
    {
        var group = app.MapGroup("/api/v1/pages/{pageId:guid}").RequireAuthorization();
        group.MapPost("/upload-url", CreateUploadUrlAsync);
        group.MapGet("/image-url", CreateDownloadUrlAsync);
        return app;
    }

    /// <summary>
    /// Binary-upload-first (spec 03 §1): the page row may not be synced yet, so only an id owned by ANOTHER user is
    /// refused. Cloud binaries are a Pro feature; free users keep images on device.
    /// </summary>
    private static async Task<IResult> CreateUploadUrlAsync(
        Guid pageId,
        UploadUrlRequest request,
        ClaimsPrincipal user,
        NpgsqlDataSource db,
        IEntitlements entitlements,
        IObjectStorageSigner signer,
        CancellationToken ct)
    {
        if (!SyncEndpoints.TryGetUserGuid(user, out var userId))
        {
            return SyncEndpoints.Problem(StatusCodes.Status403Forbidden, "auth.sub_not_uuid");
        }

        if (request.ContentLength is not (>= 1 and <= MaxImageBytes))
        {
            return SyncEndpoints.Problem(StatusCodes.Status400BadRequest, "capture.invalid_content_length", $"content_length must be 1..{MaxImageBytes} bytes.");
        }

        if (!await entitlements.HasProAsync(userId, ct))
        {
            return SyncEndpoints.Problem(StatusCodes.Status403Forbidden, BillingErrors.ProRequired, "Cloud page backup requires Pro.");
        }

        await using (var cmd = db.CreateCommand("SELECT EXISTS (SELECT 1 FROM public.document_pages WHERE id = $1 AND user_id <> $2)"))
        {
            cmd.Parameters.Add(new NpgsqlParameter { Value = pageId, NpgsqlDbType = NpgsqlDbType.Uuid });
            cmd.Parameters.Add(new NpgsqlParameter { Value = userId, NpgsqlDbType = NpgsqlDbType.Uuid });
            if ((bool)(await cmd.ExecuteScalarAsync(ct))!)
            {
                return SyncEndpoints.Problem(StatusCodes.Status404NotFound, "capture.page_not_found"); // no existence oracle
            }
        }

        // The signed Content-Length is exact, so the reservation equals the object's size (10 GiB Pro quota).
        var key = ObjectKeys.PageImage(userId, pageId);
        if (!await entitlements.TryReserveStorageAsync(userId, key, pageId, request.ContentLength.Value, ct))
        {
            return SyncEndpoints.Problem(StatusCodes.Status403Forbidden, BillingErrors.StorageQuotaExceeded);
        }

        var url = signer.CreateUploadUrl(key, ObjectKeys.PageImageContentType, request.ContentLength.Value, UploadTtl);
        return Results.Ok(new PresignedResponse(key, url.Url, url.Method, url.RequiredHeaders, url.ExpiresAt));
    }

    /// <summary>Reading back one's own images stays allowed after a Pro downgrade (no data hostage).</summary>
    private static async Task<IResult> CreateDownloadUrlAsync(
        Guid pageId, ClaimsPrincipal user, NpgsqlDataSource db, IObjectStorageSigner signer, CancellationToken ct)
    {
        if (!SyncEndpoints.TryGetUserGuid(user, out var userId))
        {
            return SyncEndpoints.Problem(StatusCodes.Status403Forbidden, "auth.sub_not_uuid");
        }

        await using var cmd = db.CreateCommand(
            "SELECT r2_object_key FROM public.document_pages WHERE id = $1 AND user_id = $2 AND deleted_at IS NULL");
        cmd.Parameters.Add(new NpgsqlParameter { Value = pageId, NpgsqlDbType = NpgsqlDbType.Uuid });
        cmd.Parameters.Add(new NpgsqlParameter { Value = userId, NpgsqlDbType = NpgsqlDbType.Uuid });
        await using var reader = await cmd.ExecuteReaderAsync(ct);
        if (!await reader.ReadAsync(ct))
        {
            return SyncEndpoints.Problem(StatusCodes.Status404NotFound, "capture.page_not_found");
        }

        var key = await reader.IsDBNullAsync(0, ct) ? null : reader.GetString(0);
        if (!ObjectKeys.IsPageImageKey(key, userId, pageId))
        {
            // NULL (not uploaded yet). A non-canonical key cannot exist (ck_pages_r2_key_owner) but is refused anyway.
            return SyncEndpoints.Problem(StatusCodes.Status404NotFound, "capture.page_image_missing");
        }

        var url = signer.CreateDownloadUrl(key!, $"{pageId:D}.webp", DownloadTtl);
        return Results.Ok(new PresignedResponse(key!, url.Url, url.Method, url.RequiredHeaders, url.ExpiresAt));
    }

    private sealed record UploadUrlRequest(long? ContentLength);

    private sealed record PresignedResponse(
        string ObjectKey, Uri Url, string Method, IReadOnlyDictionary<string, string> Headers, DateTimeOffset ExpiresAt);
}
