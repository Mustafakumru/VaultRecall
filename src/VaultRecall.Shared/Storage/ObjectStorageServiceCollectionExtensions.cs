using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Microsoft.Extensions.Hosting;

namespace VaultRecall.Shared.Storage;

public static class ObjectStorageServiceCollectionExtensions
{
    /// <summary>
    /// Registers the single process-wide <see cref="IObjectStorageSigner"/>. Idempotent: every module may call it.
    /// Development without an R2 section gets the non-routable dev signer; anywhere else (or once any R2 value is set)
    /// a broken config fails fast at startup.
    /// </summary>
    public static IServiceCollection AddObjectStorage(this IServiceCollection services, IConfiguration configuration, IHostEnvironment environment)
    {
        if (services.Any(d => d.ServiceType == typeof(IObjectStorageSigner)))
        {
            return services;
        }

        services.TryAddSingleton(TimeProvider.System);
        var r2 = configuration.GetSection(R2Options.SectionName);
        if (!r2.Exists() && environment.IsDevelopment())
        {
            services.AddSingleton<IObjectStorageSigner, LocalDevObjectStorageSigner>();
            return services;
        }

        services.AddOptions<R2Options>()
            .Bind(r2)
            .Validate(o => o.IsValid(), "R2 section is missing or invalid (AccountId: 32 hex, Bucket: S3 name, keys required).")
            .ValidateOnStart();
        services.AddSingleton<IObjectStorageSigner, R2SigV4Signer>();
        return services;
    }
}
