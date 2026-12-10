using System.Threading.RateLimiting;
using Microsoft.AspNetCore.RateLimiting;
using Microsoft.Extensions.Options;
using VaultRecall.Api.Auth.External;
using VaultRecall.Shared.Net;

namespace VaultRecall.Api.Auth;

internal static class AuthModule
{
    public const string RateLimitPolicy = "auth";
    public const int RequestsPerMinutePerIp = 30;

    /// <summary>Process-wide IMemoryCache cap (CLAUDE.md: 256 MB); every entry must declare its Size in bytes.</summary>
    public const long MemoryCacheSizeLimitBytes = 256L * 1024 * 1024;

    public static IServiceCollection AddVaultRecallAuth(this IServiceCollection services, IConfiguration configuration)
    {
        services.AddSingleton<IValidateOptions<AuthOptions>, AuthOptionsValidator>();
        services.AddOptions<AuthOptions>()
            .Bind(configuration.GetSection(AuthOptions.SectionName))
            .ValidateOnStart();

        services.AddMemoryCache(o => o.SizeLimit = MemoryCacheSizeLimitBytes);
        services.AddHttpClient(JwksKeyCache.HttpClientName, c =>
        {
            c.Timeout = TimeSpan.FromSeconds(10);
            c.MaxResponseContentBufferSize = JwksKeyCache.MaxResponseBytes;
        });
        services.AddSingleton<JwksKeyCache>();
        services.AddSingleton<IGoogleIdTokenValidator, GoogleIdTokenValidator>();
        services.AddSingleton<IAppleIdTokenValidator, AppleIdTokenValidator>();
        services.AddSingleton<AccessTokenIssuer>();
        services.AddSingleton<AuthStore>();

        // Adds a policy to the shared limiter (rejection status/Retry-After are configured by AddBridgeRateLimiting).
        services.AddRateLimiter(o => o.AddPolicy(RateLimitPolicy, http => RateLimitPartition.GetFixedWindowLimiter(
            IpAddressKey.From(http.Connection.RemoteIpAddress),
            static _ => new FixedWindowRateLimiterOptions
            {
                PermitLimit = RequestsPerMinutePerIp,
                Window = TimeSpan.FromMinutes(1),
                QueueLimit = 0,
                AutoReplenishment = true,
            })));
        return services;
    }
}
