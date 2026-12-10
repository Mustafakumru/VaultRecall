using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http.Connections;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.SignalR;
using Microsoft.AspNetCore.SignalR.Client;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.DependencyInjection;
using VaultRecall.Modules.Bridge;
using Xunit;

namespace VaultRecall.Api.IntegrationTests;

/// <summary>
/// Real SignalR round trip over in-memory WebSockets: anonymous desktop -> room -> JWT mobile claim -> Paired ->
/// mobile hub (token via ?access_token=, user id via SubClaimUserIdProvider) -> SendText -> desktop TextReceived;
/// a second user is rejected both on claim (HTTP 409) and on the hub (bridge.not_paired).
/// No database: migrations and the job worker are off, and nothing in this flow touches PostgreSQL.
/// </summary>
public sealed class BridgeHubEndToEndTests : IAsyncLifetime
{
    private const string UserA = "01936f3a-7c00-7000-8000-00000000000a";
    private const string UserB = "01936f3a-7c00-7000-8000-00000000000b";
    private static readonly TimeSpan EventTimeout = TimeSpan.FromSeconds(10);
    private static readonly JsonSerializerOptions Json = new() { PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower };

    private readonly WebApplicationFactory<Program> _factory = new WebApplicationFactory<Program>().WithWebHostBuilder(b => b
        .UseEnvironment("Development")
        .UseSetting("Database:MigrateOnStartup", "false")
        .UseSetting("Jobs:Enabled", "false"));

    private readonly List<HubConnection> _connections = [];

    public ValueTask InitializeAsync() => ValueTask.CompletedTask;

    public async ValueTask DisposeAsync()
    {
        foreach (var c in _connections)
        {
            await c.DisposeAsync();
        }

        await _factory.DisposeAsync();
    }

    [Fact]
    public async Task Desktop_pairs_with_claiming_mobile_receives_text_and_rejects_other_user()
    {
        var ct = TestContext.Current.CancellationToken;
        var http = _factory.CreateClient();

        // 1) Anonymous desktop connects and IMMEDIATELY opens a room for its own connection id (no delay: regression
        //    guard for the handshake-before-OnConnectedAsync race).
        var paired = new TaskCompletionSource<PairedEvent>(TaskCreationOptions.RunContinuationsAsynchronously);
        var textReceived = new TaskCompletionSource<TextReceivedEvent>(TaskCreationOptions.RunContinuationsAsynchronously);
        var desktop = CreateHubConnection(accessToken: null);
        desktop.On<PairedEvent>(nameof(IBridgeClient.Paired), e => paired.TrySetResult(e));
        desktop.On<TextReceivedEvent>(nameof(IBridgeClient.TextReceived), e => textReceived.TrySetResult(e));
        await desktop.StartAsync(ct);
        Assert.False(string.IsNullOrEmpty(desktop.ConnectionId));

        var createResponse = await http.PostAsJsonAsync("/api/v1/bridge/rooms", new { connection_id = desktop.ConnectionId }, Json, ct);
        Assert.True(createResponse.StatusCode == HttpStatusCode.OK, await createResponse.Content.ReadAsStringAsync(ct));
        var room = (await createResponse.Content.ReadFromJsonAsync<RoomResponse>(Json, ct))!;
        Assert.Equal("vr://bridge/" + room.RoomToken, room.QrPayload);
        Assert.InRange(room.ExpiresAt - DateTimeOffset.UtcNow, TimeSpan.FromMinutes(4), BridgeLimits.RoomTtl);

        // 2) Mobile user A claims -> desktop gets Paired.
        var tokenA = await IssueTokenAsync(http, UserA, ct);
        var claimA = await ClaimAsync(http, tokenA, room.RoomToken, ct);
        Assert.Equal(HttpStatusCode.OK, claimA.StatusCode);
        var pairedEvent = await paired.Task.WaitAsync(EventTimeout, ct);
        Assert.Equal(room.ExpiresAt, pairedEvent.ExpiresAt);

        // 3) Mobile A hub connection authenticated ONLY via ?access_token= (browser/WebSocket path) -> SendText reaches desktop.
        var mobileA = CreateHubConnection(tokenA);
        await mobileA.StartAsync(ct);
        const string ocrText = "Fatura toplamı: 1.234,56 ₺ — ğüşıöç";
        await mobileA.InvokeAsync(nameof(BridgeHub.SendText), room.RoomToken, ocrText, ct);
        var received = await textReceived.Task.WaitAsync(EventTimeout, ct);
        Assert.Equal(ocrText, received.Text);

        // 4) User B: claim refused with 409, and hub calls on A's room refused.
        var tokenB = await IssueTokenAsync(http, UserB, ct);
        var claimB = await ClaimAsync(http, tokenB, room.RoomToken, ct);
        Assert.Equal(HttpStatusCode.Conflict, claimB.StatusCode);
        Assert.Contains(BridgeErrors.RoomAlreadyClaimed, await claimB.Content.ReadAsStringAsync(ct), StringComparison.Ordinal);

        var mobileB = CreateHubConnection(tokenB);
        await mobileB.StartAsync(ct);
        var hubError = await Assert.ThrowsAsync<HubException>(
            () => mobileB.InvokeAsync(nameof(BridgeHub.SendText), room.RoomToken, "intruder", ct));
        Assert.Contains(BridgeErrors.NotPaired, hubError.Message, StringComparison.Ordinal);

        // Anonymous connections cannot call mobile methods at all ([Authorize]).
        await Assert.ThrowsAsync<HubException>(
            () => desktop.InvokeAsync(nameof(BridgeHub.SendText), room.RoomToken, "anon", ct));
    }

    /// <summary>
    /// WebSockets over TestServer. The token is put in the query string exactly as browsers do (they cannot set headers
    /// on a WebSocket), so authentication goes through JwtBearerEvents.OnMessageReceived for the hub path.
    /// </summary>
    private HubConnection CreateHubConnection(string? accessToken)
    {
        var server = _factory.Server;
        var url = new Uri(server.BaseAddress, BridgeHub.Path + (accessToken is null ? "" : "?access_token=" + Uri.EscapeDataString(accessToken)));

        var connection = new HubConnectionBuilder()
            .WithUrl(url, o =>
            {
                o.Transports = HttpTransportType.WebSockets;
                o.HttpMessageHandlerFactory = _ => server.CreateHandler();
                o.WebSocketFactory = (ctx, token) => new ValueTask<System.Net.WebSockets.WebSocket>(
                    server.CreateWebSocketClient().ConnectAsync(ctx.Uri, token));
            })
            .AddJsonProtocol(o => o.PayloadSerializerOptions.PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower)
            .Build();

        _connections.Add(connection);
        return connection;
    }

    private static async Task<string> IssueTokenAsync(HttpClient http, string userId, CancellationToken ct)
    {
        var response = await http.PostAsJsonAsync("/api/v1/dev/token", new { user_id = userId }, Json, ct);
        response.EnsureSuccessStatusCode();
        return (await response.Content.ReadFromJsonAsync<TokenResponse>(Json, ct))!.AccessToken;
    }

    private static Task<HttpResponseMessage> ClaimAsync(HttpClient http, string token, string roomToken, CancellationToken ct)
    {
        var request = new HttpRequestMessage(HttpMethod.Post, "/api/v1/bridge/claim")
        {
            Content = JsonContent.Create(new { room_token = roomToken }, options: Json),
        };
        request.Headers.Authorization = new("Bearer", token);
        return http.SendAsync(request, ct);
    }

    private sealed record RoomResponse(string RoomToken, string QrPayload, DateTimeOffset ExpiresAt);

    private sealed record TokenResponse(string AccessToken);
}
