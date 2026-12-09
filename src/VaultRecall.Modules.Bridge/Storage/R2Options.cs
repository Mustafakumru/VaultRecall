using System.Text.RegularExpressions;

namespace VaultRecall.Modules.Bridge.Storage;

public sealed partial class R2Options
{
    public const string SectionName = "R2";

    public string AccountId { get; set; } = "";
    public string Bucket { get; set; } = "";
    public string AccessKeyId { get; set; } = "";
    public string SecretAccessKey { get; set; } = "";

    /// <summary>Strict format checks: AccountId and Bucket become part of the signed host/path.</summary>
    public bool IsValid() =>
        AccountIdRegex().IsMatch(AccountId)
        && BucketRegex().IsMatch(Bucket)
        && !string.IsNullOrWhiteSpace(AccessKeyId)
        && !string.IsNullOrWhiteSpace(SecretAccessKey);

    [GeneratedRegex("^[a-f0-9]{32}$")]
    private static partial Regex AccountIdRegex();

    [GeneratedRegex("^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$")]
    private static partial Regex BucketRegex();
}
