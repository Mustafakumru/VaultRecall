namespace VaultRecall.Shared.Storage;

/// <summary>
/// Canonical R2 object keys. Ids are always rendered lowercase "D" format so the C# value is byte-identical to
/// PostgreSQL's <c>uuid::text</c>, which the <c>ck_pages_r2_key_owner</c> CHECK constraint compares against.
/// </summary>
public static class ObjectKeys
{
    public const string PageImageContentType = "image/webp";

    public static string UserPrefix(Guid userId) => $"users/{Format(userId)}/";

    /// <summary><c>users/{user_id}/pages/{page_id}.webp</c> — the only key a document_page may reference.</summary>
    public static string PageImage(Guid userId, Guid pageId) => $"users/{Format(userId)}/pages/{Format(pageId)}.webp";

    /// <summary>Exact (ordinal) match against the canonical page key; anything else is a cross-tenant or forged reference.</summary>
    public static bool IsPageImageKey(string? key, Guid userId, Guid pageId) =>
        key is not null && string.Equals(key, PageImage(userId, pageId), StringComparison.Ordinal);

    private static string Format(Guid id) => id.ToString("D"); // .NET "D" is lowercase hex, like uuid::text
}
