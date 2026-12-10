using Microsoft.Extensions.Options;

namespace VaultRecall.Api.Auth;

/// <summary>
/// Bound from "Auth" (env: Auth__Google__ClientIds__0, Auth__Apple__ClientIds__0, ...). A provider with no client ids
/// is disabled; outside Development at least one provider must be configured and dev fake tokens must be off.
/// </summary>
internal sealed class AuthOptions
{
    public const string SectionName = "Auth";
    public static readonly TimeSpan MaxClockSkew = TimeSpan.FromSeconds(60);

    public TimeSpan AccessTokenLifetime { get; set; } = TimeSpan.FromMinutes(15);
    public TimeSpan RefreshTokenLifetime { get; set; } = TimeSpan.FromDays(30);

    /// <summary>Tolerance for external ID token exp/nbf. Kept short: at most <see cref="MaxClockSkew"/>.</summary>
    public TimeSpan ClockSkew { get; set; } = TimeSpan.FromSeconds(60);

    /// <summary>Minimum gap between JWKS fetches per provider: unknown-kid spam cannot drive outbound HTTP.</summary>
    public TimeSpan JwksRefreshCooldown { get; set; } = TimeSpan.FromMinutes(5);

    public ProviderOptions Google { get; set; } = new()
    {
        JwksUri = new Uri("https://www.googleapis.com/oauth2/v3/certs"),
        Issuers = ["https://accounts.google.com", "accounts.google.com"],
    };

    public ProviderOptions Apple { get; set; } = new()
    {
        JwksUri = new Uri("https://appleid.apple.com/auth/keys"),
        Issuers = ["https://appleid.apple.com"],
    };

    /// <summary>
    /// DEVELOPMENT ONLY: accept <c>dev:{subject}[:{email}]</c> as an ID token. Ignored outside Development and
    /// rejected there by <see cref="AuthOptionsValidator"/> (ValidateOnStart).
    /// </summary>
    public bool DevAcceptFakeIdTokens { get; set; }

    internal sealed class ProviderOptions
    {
        public Uri JwksUri { get; set; } = null!;
        public string[] Issuers { get; set; } = [];

        /// <summary>Accepted <c>aud</c> values: Google OAuth client ids / Apple bundle id + Services id.</summary>
        public string[] ClientIds { get; set; } = [];

        public bool IsEnabled => ClientIds.Length > 0;
    }
}

internal sealed class AuthOptionsValidator(IHostEnvironment environment) : IValidateOptions<AuthOptions>
{
    public ValidateOptionsResult Validate(string? name, AuthOptions o)
    {
        var failures = new List<string>();
        if (o.AccessTokenLifetime < TimeSpan.FromMinutes(1) || o.AccessTokenLifetime > TimeSpan.FromHours(1))
        {
            failures.Add("Auth:AccessTokenLifetime must be between 1 minute and 1 hour.");
        }

        if (o.RefreshTokenLifetime < TimeSpan.FromHours(1) || o.RefreshTokenLifetime > TimeSpan.FromDays(90))
        {
            failures.Add("Auth:RefreshTokenLifetime must be between 1 hour and 90 days.");
        }

        if (o.ClockSkew < TimeSpan.Zero || o.ClockSkew > AuthOptions.MaxClockSkew)
        {
            failures.Add($"Auth:ClockSkew must be between 0 and {AuthOptions.MaxClockSkew.TotalSeconds:0} seconds.");
        }

        if (o.JwksRefreshCooldown < TimeSpan.FromSeconds(10))
        {
            failures.Add("Auth:JwksRefreshCooldown must be at least 10 seconds.");
        }

        Check("Google", o.Google, failures);
        Check("Apple", o.Apple, failures);

        if (!environment.IsDevelopment())
        {
            if (o.DevAcceptFakeIdTokens)
            {
                failures.Add("Auth:DevAcceptFakeIdTokens must be false outside Development.");
            }

            if (!o.Google.IsEnabled && !o.Apple.IsEnabled)
            {
                failures.Add("Auth: configure Auth:Google:ClientIds and/or Auth:Apple:ClientIds.");
            }
        }

        return failures.Count == 0 ? ValidateOptionsResult.Success : ValidateOptionsResult.Fail(failures);
    }

    private static void Check(string name, AuthOptions.ProviderOptions p, List<string> failures)
    {
        if (p.JwksUri is not { IsAbsoluteUri: true, Scheme: "https" })
        {
            failures.Add($"Auth:{name}:JwksUri must be an absolute https URI.");
        }

        if (p.Issuers.Length == 0 || p.Issuers.Any(string.IsNullOrWhiteSpace))
        {
            failures.Add($"Auth:{name}:Issuers must contain non-empty values.");
        }

        if (p.ClientIds.Any(string.IsNullOrWhiteSpace))
        {
            failures.Add($"Auth:{name}:ClientIds must not contain empty values.");
        }
    }
}
