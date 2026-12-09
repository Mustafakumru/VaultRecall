using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Routing;
using Microsoft.AspNetCore.SignalR;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Microsoft.Extensions.Hosting;
using VaultRecall.Modules.Bridge.Storage;
using VaultRecall.Shared.Ids;

namespace VaultRecall.Modules.Bridge;

public static class BridgeModule
{
    public static IServiceCollection AddBridgeModule(this IServiceCollection services, IConfiguration configuration, IHostEnvironment environment)
    {
        services.TryAddSingleton(TimeProvider.System);
        services.TryAddSingleton(UuidV7Generator.Default);
        services.AddSingleton<BridgeRoomManager>();

        var r2 = configuration.GetSection(R2Options.SectionName);
        if (!r2.Exists() && environment.IsDevelopment())
        {
            services.AddSingleton<IObjectStorageSigner, LocalDevObjectStorageSigner>();
        }
        else
        {
            // Outside Development (or once any R2 value is set) a broken config must fail fast at startup.
            services.AddOptions<R2Options>()
                .Bind(r2)
                .Validate(o => o.IsValid(), "R2 section is missing or invalid (AccountId: 32 hex, Bucket: S3 name, keys required).")
                .ValidateOnStart();
            services.AddSingleton<IObjectStorageSigner, R2SigV4Signer>();
        }

        services.AddSignalR()
            .AddHubOptions<BridgeHub>(o => o.MaximumReceiveMessageSize = BridgeLimits.MaxHubMessageBytes);

        // SignalR registers its default (NameIdentifier-based) provider with TryAdd; replace it with the sub-claim one.
        services.Replace(ServiceDescriptor.Singleton<IUserIdProvider, SubClaimUserIdProvider>());

        return services;
    }

    public static IEndpointRouteBuilder MapBridgeHub(this IEndpointRouteBuilder app)
    {
        app.MapHub<BridgeHub>(BridgeHub.Path);
        return app;
    }
}
