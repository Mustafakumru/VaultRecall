using System.Globalization;
using System.Security.Claims;
using System.Threading.RateLimiting;
using Microsoft.AspNetCore.RateLimiting;
using Microsoft.AspNetCore.SignalR;
using VaultRecall.Modules.Bridge;
using VaultRecall.Shared.Net;

namespace VaultRecall.Api.Endpoints;

internal static class BridgeEndpoints
{
    public const string RoomCreationPolicy = "bridge-room-creation";
    private const string QrScheme = "vr://bridge/";

    public static IServiceCollection AddBridgeRateLimiting(this IServiceCollection services) =>
        services.AddRateLimiter(o =>
        {
            o.RejectionStatusCode = StatusCodes.Status429TooManyRequests;
            o.OnRejected = static (ctx, _) =>
            {
                if (ctx.Lease.TryGetMetadata(MetadataName.RetryAfter, out var retryAfter))
                {
                    ctx.HttpContext.Response.Headers.RetryAfter =
                        ((int)Math.Ceiling(retryAfter.TotalSeconds)).ToString(CultureInfo.InvariantCulture);
                }

                return ValueTask.CompletedTask;
            };

            // Partitioned by the (forwarded-header-resolved) client IP; IPv6 grouped by /64.
            o.AddPolicy(RoomCreationPolicy, http => RateLimitPartition.GetFixedWindowLimiter(
                IpAddressKey.From(http.Connection.RemoteIpAddress),
                static _ => new FixedWindowRateLimiterOptions
                {
                    PermitLimit = BridgeLimits.RoomCreationsPerMinutePerIp,
                    Window = TimeSpan.FromMinutes(1),
                    QueueLimit = 0,
                    AutoReplenishment = true,
                }));
        });

    public static IEndpointRouteBuilder MapBridgeEndpoints(this IEndpointRouteBuilder app)
    {
        var group = app.MapGroup("/api/v1/bridge");

        group.MapPost("/rooms", CreateRoom)
            .AllowAnonymous()
            .RequireRateLimiting(RoomCreationPolicy);

        group.MapPost("/claim", ClaimAsync)
            .RequireAuthorization();

        return app;
    }

    private static IResult CreateRoom(CreateRoomRequest request, HttpContext http, BridgeRoomManager rooms)
    {
        if (string.IsNullOrWhiteSpace(request.ConnectionId) || request.ConnectionId.Length > 64)
        {
            return Problem(StatusCodes.Status400BadRequest, BridgeErrors.UnknownConnection);
        }

        return rooms.TryCreate(request.ConnectionId, http.Connection.RemoteIpAddress, out var room) switch
        {
            CreateRoomStatus.Created => Results.Ok(new CreateRoomResponse(room!.Token, QrScheme + room.Token, room.ExpiresAt)),
            CreateRoomStatus.UnknownConnection => Problem(StatusCodes.Status400BadRequest, BridgeErrors.UnknownConnection),
            _ => Problem(StatusCodes.Status503ServiceUnavailable, BridgeErrors.CapacityExceeded),
        };
    }

    private static async Task<IResult> ClaimAsync(
        ClaimRoomRequest request,
        ClaimsPrincipal user,
        BridgeRoomManager rooms,
        IHubContext<BridgeHub, IBridgeClient> hub,
        TimeProvider time)
    {
        var userId = user.FindFirstValue(ClaimTypes.NameIdentifier);
        if (string.IsNullOrEmpty(userId))
        {
            return Results.Unauthorized();
        }

        var status = rooms.TryClaim(request.RoomToken, userId, out var room);
        switch (status)
        {
            case ClaimStatus.NotFound:
                return Problem(StatusCodes.Status404NotFound, BridgeErrors.RoomNotFound);
            case ClaimStatus.Conflict:
                return Problem(StatusCodes.Status409Conflict, BridgeErrors.RoomAlreadyClaimed);
            case ClaimStatus.Paired:
                // The desktop learns only that pairing happened; the mobile user id is never exposed to it.
                await hub.Clients.Client(room!.DesktopConnectionId).Paired(new PairedEvent(time.GetUtcNow(), room.ExpiresAt));
                break;
        }

        return Results.Ok(new ClaimRoomResponse(room!.Token, room.ExpiresAt));
    }

    private static IResult Problem(int status, string code) => Results.Problem(statusCode: status, title: code);

    private sealed record CreateRoomRequest(string? ConnectionId);

    private sealed record CreateRoomResponse(string RoomToken, string QrPayload, DateTimeOffset ExpiresAt);

    private sealed record ClaimRoomRequest(string? RoomToken);

    private sealed record ClaimRoomResponse(string RoomToken, DateTimeOffset ExpiresAt);
}
