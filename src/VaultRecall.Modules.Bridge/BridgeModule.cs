using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Routing;
using Microsoft.AspNetCore.SignalR;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Microsoft.Extensions.Hosting;
using VaultRecall.Shared.Storage;
using VaultRecall.Shared.Ids;

namespace VaultRecall.Modules.Bridge;

public static class BridgeModule
{
    public static IServiceCollection AddBridgeModule(this IServiceCollection services, IConfiguration configuration, IHostEnvironment environment)
    {
        services.TryAddSingleton(TimeProvider.System);
        services.TryAddSingleton(UuidV7Generator.Default);
        services.AddSingleton<BridgeRoomManager>();

        services.AddObjectStorage(configuration, environment);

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
