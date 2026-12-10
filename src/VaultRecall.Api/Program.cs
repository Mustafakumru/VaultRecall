using System.Net;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.AspNetCore.HttpOverrides;
using Npgsql;
using VaultRecall.Api.Auth;
using VaultRecall.Api.Database;
using VaultRecall.Api.Endpoints;
using VaultRecall.Api.Jobs;
using VaultRecall.Modules.Billing;
using VaultRecall.Modules.Bridge;
using VaultRecall.Shared.Storage;

var builder = WebApplication.CreateBuilder(args);

var pgConnectionString = builder.Configuration.GetConnectionString("Postgres")
    ?? throw new InvalidOperationException("ConnectionStrings:Postgres is not configured (env: ConnectionStrings__Postgres).");

// Single pooled data source for the whole process; disposed by the container on shutdown.
builder.Services.AddSingleton(_ => NpgsqlDataSource.Create(pgConnectionString));

builder.Services.ConfigureHttpJsonOptions(o =>
{
    o.SerializerOptions.PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower;
    o.SerializerOptions.Converters.Add(new JsonStringEnumConverter(JsonNamingPolicy.SnakeCaseLower));
});

// Trust X-Forwarded-* only from Caddy: loopback or Docker bridge networks, exactly one hop.
builder.Services.Configure<ForwardedHeadersOptions>(o =>
{
    o.ForwardedHeaders = ForwardedHeaders.XForwardedFor | ForwardedHeaders.XForwardedProto;
    o.ForwardLimit = 1;
    o.KnownProxies.Clear();
    o.KnownIPNetworks.Clear();
    o.KnownIPNetworks.Add(new System.Net.IPNetwork(IPAddress.Loopback, 8));
    o.KnownIPNetworks.Add(new System.Net.IPNetwork(IPAddress.IPv6Loopback, 128));
    o.KnownIPNetworks.Add(System.Net.IPNetwork.Parse("172.16.0.0/12"));
    o.KnownIPNetworks.Add(System.Net.IPNetwork.Parse("192.168.0.0/16"));
});

// JWT bearer (HS256/RS256); missing or weak key material aborts startup outside Development.
builder.Services.AddVaultRecallJwt(builder.Configuration, builder.Environment);
// Google/Apple ID token sign-in + rotating refresh tokens (JWKS cached in IMemoryCache).
builder.Services.AddVaultRecallAuth(builder.Configuration);
builder.Services.AddAuthorization();
// gzip/br/deflate request bodies (sync push). Lazy stream wrapper: the push handler bounds the DECOMPRESSED bytes.
builder.Services.AddRequestDecompression();
builder.Services.AddBridgeRateLimiting();
builder.Services.AddObjectStorage(builder.Configuration, builder.Environment);
builder.Services.AddBridgeModule(builder.Configuration, builder.Environment);
builder.Services.AddBillingModule(builder.Configuration);
builder.Services.AddSingleton<IBridgeBatchGate, BillingBridgeBatchGate>();
builder.Services.AddSingleton<MigrationRunner>();

// Durable job queue (PostgreSQL, lease-based). Jobs:Enabled=false keeps an instance API-only.
builder.Services.AddSingleton<JobQueue>();
builder.Services.AddSingleton<IJobHandler, PurgeSyncDedupHandler>();
builder.Services.AddSingleton<IJobHandler, PurgeRefreshTokensHandler>();
if (builder.Configuration.GetValue("Jobs:Enabled", true))
{
    builder.Services.AddHostedService<JobQueueWorker>();
    builder.Services.AddHostedService<MaintenanceScheduler>();
}
builder.Services.AddSignalR(o => o.EnableDetailedErrors = false)
    .AddJsonProtocol(o => o.PayloadSerializerOptions.PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower);

var app = builder.Build();

// Schema first: `--migrate` applies migrations and exits (deploy step); otherwise migrate on startup unless disabled.
var migrateOnly = args.Contains("--migrate", StringComparer.Ordinal);
if (migrateOnly || app.Configuration.GetValue("Database:MigrateOnStartup", true))
{
    await app.Services.GetRequiredService<MigrationRunner>().RunAsync(CancellationToken.None);
    if (migrateOnly)
    {
        return;
    }
}

app.UseForwardedHeaders();
app.UseRouting();
app.UseRequestDecompression();
app.UseRateLimiter();
app.UseAuthentication();
app.UseAuthorization();

app.MapHealthEndpoints();
app.MapAuthEndpoints();
app.MapBridgeEndpoints();
app.MapBridgeHub();
app.MapSyncEndpoints();
app.MapSearchEndpoints();
app.MapPageImageEndpoints();
app.MapCaptureEndpoints();
app.MapBillingEndpoints();

if (app.Environment.IsDevelopment())
{
    app.MapDevTokenEndpoints(); // route does not exist at all in other environments -> 404
}

await app.RunAsync();
