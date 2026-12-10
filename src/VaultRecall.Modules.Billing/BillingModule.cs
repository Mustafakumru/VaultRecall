using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Microsoft.Extensions.Options;
using VaultRecall.Modules.Billing.AdMob;
using VaultRecall.Modules.Billing.Entitlements;
using VaultRecall.Modules.Billing.RevenueCat;

namespace VaultRecall.Modules.Billing;

public static class BillingModule
{
    public static IServiceCollection AddBillingModule(this IServiceCollection services, IConfiguration configuration)
    {
        services.TryAddSingleton(TimeProvider.System);
        services.AddOptions<BillingOptions>().Bind(configuration.GetSection(BillingOptions.SectionName));
        services.TryAddSingleton<IEntitlements, PostgresEntitlements>();

        services.AddOptions<RevenueCatOptions>()
            .Bind(configuration.GetSection(RevenueCatOptions.SectionName))
            .ValidateDataAnnotations()
            .ValidateOnStart();
        services.AddSingleton<IValidateOptions<RevenueCatOptions>, RevenueCatOptionsValidator>();
        services.AddSingleton<RevenueCatService>();

        services.AddOptions<AdMobOptions>().Bind(configuration.GetSection(AdMobOptions.SectionName));
        services.AddHttpClient(AdMobOptions.HttpClientName, c =>
        {
            c.Timeout = TimeSpan.FromSeconds(10);
            c.MaxResponseContentBufferSize = 64 * 1024;
        });
        services.TryAddSingleton<IAdMobKeyProvider, GoogleAdMobKeyProvider>();
        services.AddSingleton<AdMobSsvVerifier>();
        services.AddSingleton<AdRewardService>();
        return services;
    }
}
