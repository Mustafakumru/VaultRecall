using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Connections;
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
        var rooms = app.ServiceProvider.GetRequiredService<BridgeRoomManager>();

        // Track the transport connection BEFORE the hub handshake: SignalR completes the handshake (so the client's
        // start() resolves) before Hub.OnConnectedAsync runs, and an immediate POST /rooms would otherwise race it.
        app.MapConnections(BridgeHub.Path, b => b
            .Use(next => async connection =>
            {
                rooms.TrackConnection(connection.ConnectionId);
                try
                {
                    await next(connection);
                }
                finally
                {
                    rooms.ReleaseConnection(connection.ConnectionId);
                }
            })
            .UseHub<BridgeHub>());

        return app;
    }
}
