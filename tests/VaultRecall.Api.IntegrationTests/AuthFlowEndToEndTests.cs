using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.Extensions.DependencyInjection;
using Npgsql;
using VaultRecall.Shared.Ids;
using Xunit;

namespace VaultRecall.Api.IntegrationTests;

/// <summary>
/// Real HTTP + PostgreSQL: dev ID token login -> same user on re-login -> access token works -> refresh rotation ->
/// reuse of a rotated token revokes the account's active tokens -> logout -> concurrent refresh rotates exactly once.
/// Needs the dev database (docker-compose.dev.yml, or VR_TEST_PG); skipped when it is unreachable.
/// Migrations run on startup (applies 0005 to that database). Created users are deleted afterwards.
/// </summary>
public sealed class AuthFlowEndToEndTests : IAsyncLifetime
{
    private const string DefaultPg =
        "Host=127.0.0.1;Port=5433;Database=vaultrecall;Username=vaultrecall;Password=vaultrecall_dev;Timeout=3";

    private static readonly JsonSerializerOptions Json = new() { PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower };
    private static readonly string ConnectionString = Environment.GetEnvironmentVariable("VR_TEST_PG") ?? DefaultPg;

    private readonly HashSet<Guid> _users = [];
    private WebApplicationFactory<Program>? _factory;
    private HttpClient _http = null!;

    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    public async ValueTask InitializeAsync()
    {
        try
        {
            await using var probe = new NpgsqlConnection(ConnectionString);
            await probe.OpenAsync(Ct);
        }
        catch (Exception ex) when (ex is NpgsqlException or TimeoutException or System.Net.Sockets.SocketException)
        {
            return; // tests call Assert.Skip
        }

        _factory = new WebApplicationFactory<Program>().WithWebHostBuilder(b => b
            .UseEnvironment("Development")
            .UseSetting("ConnectionStrings:Postgres", ConnectionString)
            .UseSetting("Jobs:Enabled", "false")
            .UseSetting("Auth:DevAcceptFakeIdTokens", "true"));
        _http = _factory.CreateClient();
    }

    public async ValueTask DisposeAsync()
    {
        if (_factory is null)
        {
            return;
        }

        if (_users.Count > 0)
        {
            await using var cmd = _factory.Services.GetRequiredService<NpgsqlDataSource>()
                .CreateCommand("DELETE FROM public.users WHERE id = ANY($1)");
            cmd.Parameters.Add(new NpgsqlParameter { Value = _users.ToArray() });
            await cmd.ExecuteNonQueryAsync();
        }

        _http.Dispose();
        await _factory.DisposeAsync();
    }

    [Fact]
    public async Task Login_rotate_reuse_logout_lifecycle()
    {
        Assert.SkipWhen(_factory is null, "PostgreSQL dev database is not reachable.");
        var sub = "it-" + Guid.NewGuid().ToString("N");

        // 1) First login provisions a UUIDv7 user; second login maps to the same user.
        var first = await LoginAsync("google", $"dev:{sub}:{sub}@example.com");
        Assert.True(first.IsNewUser);
        var userId = Guid.Parse(first.UserId);
        Assert.Equal(7, userId.Version);
        Assert.InRange(UuidV7Generator.GetTimestamp(userId), DateTimeOffset.UtcNow.AddMinutes(-5), DateTimeOffset.UtcNow.AddMinutes(1));
        Assert.Equal(900, first.ExpiresIn);

        var second = await LoginAsync("google", $"dev:{sub}");
        Assert.False(second.IsNewUser);
        Assert.Equal(first.UserId, second.UserId);

        // Same subject at another provider is a different account (no implicit linking).
        var apple = await LoginAsync("apple", $"dev:{sub}");
        Assert.NotEqual(first.UserId, apple.UserId);

        // 2) The issued access token is accepted by the API.
        using (var req = new HttpRequestMessage(HttpMethod.Get, "/api/v1/me/entitlements"))
        {
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", first.AccessToken);
            Assert.Equal(HttpStatusCode.OK, (await _http.SendAsync(req, Ct)).StatusCode);
        }

        // 3) Rotation: R1 -> R2; R2 is fresh, R1 is now single-use spent.
        var rotated = await RefreshOkAsync(first.RefreshToken);
        Assert.Equal(first.UserId, rotated.UserId);
        Assert.NotEqual(first.RefreshToken, rotated.RefreshToken);

        // 4) Reuse of R1: security event -> every active refresh token of this user (R2 and the second login) dies.
        await AssertRefreshFailsAsync(first.RefreshToken, "auth.refresh_reuse_detected");
        await AssertRefreshFailsAsync(rotated.RefreshToken, "auth.refresh_reuse_detected");
        await AssertRefreshFailsAsync(second.RefreshToken, "auth.refresh_reuse_detected");
        // Other accounts are untouched.
        await RefreshOkAsync(apple.RefreshToken);

        // 5) Logout: 204 and the token is gone; unknown/garbage tokens are 204 too.
        var third = await LoginAsync("google", $"dev:{sub}");
        Assert.Equal(HttpStatusCode.NoContent, (await PostAsync("/api/v1/auth/logout", new { refresh_token = third.RefreshToken })).StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, (await PostAsync("/api/v1/auth/logout", new { refresh_token = "garbage" })).StatusCode);
        await AssertRefreshFailsAsync(third.RefreshToken, "auth.invalid_refresh_token");
    }

    [Fact]
    public async Task Concurrent_refresh_of_one_token_rotates_exactly_once()
    {
        Assert.SkipWhen(_factory is null, "PostgreSQL dev database is not reachable.");
        var login = await LoginAsync("apple", $"dev:it-{Guid.NewGuid():N}");

        var responses = await Task.WhenAll(Enumerable.Range(0, 4)
            .Select(_ => PostAsync("/api/v1/auth/refresh", new { refresh_token = login.RefreshToken })));

        Assert.Equal(1, responses.Count(r => r.StatusCode == HttpStatusCode.OK));
        Assert.Equal(3, responses.Count(r => r.StatusCode == HttpStatusCode.Unauthorized));
    }

    [Fact]
    public async Task Invalid_id_tokens_and_malformed_refresh_tokens_are_401()
    {
        Assert.SkipWhen(_factory is null, "PostgreSQL dev database is not reachable.");
        Assert.Equal(HttpStatusCode.Unauthorized, (await PostAsync("/api/v1/auth/google", new { id_token = "eyJ.not.valid" })).StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, (await PostAsync("/api/v1/auth/apple", new { id_token = "" })).StatusCode);
        await AssertRefreshFailsAsync("short", "auth.invalid_refresh_token");
        await AssertRefreshFailsAsync(new string('A', 43), "auth.invalid_refresh_token");
    }

    private async Task<HttpResponseMessage> PostAsync(string path, object body) =>
        await _http.PostAsJsonAsync(path, body, Json, Ct);

    private async Task<TokenResponse> LoginAsync(string provider, string idToken)
    {
        var response = await PostAsync($"/api/v1/auth/{provider}", new { id_token = idToken });
        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.Equal("no-store", response.Headers.CacheControl?.ToString());
        var token = (await response.Content.ReadFromJsonAsync<TokenResponse>(Json, Ct))!;
        _users.Add(Guid.Parse(token.UserId));
        return token;
    }

    private async Task<TokenResponse> RefreshOkAsync(string refreshToken)
    {
        var response = await PostAsync("/api/v1/auth/refresh", new { refresh_token = refreshToken });
        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        return (await response.Content.ReadFromJsonAsync<TokenResponse>(Json, Ct))!;
    }

    private async Task AssertRefreshFailsAsync(string refreshToken, string code)
    {
        var response = await PostAsync("/api/v1/auth/refresh", new { refresh_token = refreshToken });
        Assert.Equal(HttpStatusCode.Unauthorized, response.StatusCode);
        Assert.Contains(code, await response.Content.ReadAsStringAsync(Ct), StringComparison.Ordinal);
    }

    private sealed record TokenResponse(
        string AccessToken, string TokenType, int ExpiresIn, DateTimeOffset ExpiresAt,
        string RefreshToken, DateTimeOffset RefreshExpiresAt, string UserId, bool IsNewUser);
}
