using System.Net;
using System.Text.Json;
using Microsoft.AspNetCore.HttpOverrides;
using Npgsql;
using VaultRecall.Api.Auth;
using VaultRecall.Api.Endpoints;
using VaultRecall.Modules.Bridge;

var builder = WebApplication.CreateBuilder(args);

var pgConnectionString = builder.Configuration.GetConnectionString("Postgres")
    ?? throw new InvalidOperationException("ConnectionStrings:Postgres is not configured (env: ConnectionStrings__Postgres).");

// Single pooled data source for the whole process; disposed by the container on shutdown.
builder.Services.AddSingleton(_ => NpgsqlDataSource.Create(pgConnectionString));

builder.Services.ConfigureHttpJsonOptions(o =>
    o.SerializerOptions.PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower);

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
builder.Services.AddAuthorization();
// gzip/br/deflate request bodies (sync push). Lazy stream wrapper: the push handler bounds the DECOMPRESSED bytes.
builder.Services.AddRequestDecompression();
builder.Services.AddBridgeRateLimiting();
builder.Services.AddBridgeModule(builder.Configuration, builder.Environment);
builder.Services.AddSignalR(o => o.EnableDetailedErrors = false)
    .AddJsonProtocol(o => o.PayloadSerializerOptions.PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower);

var app = builder.Build();

app.UseForwardedHeaders();
app.UseRouting();
app.UseRequestDecompression();
app.UseRateLimiter();
app.UseAuthentication();
app.UseAuthorization();

app.MapHealthEndpoints();
app.MapBridgeEndpoints();
app.MapBridgeHub();
app.MapSyncEndpoints();
app.MapSearchEndpoints();

if (app.Environment.IsDevelopment())
{
    app.MapDevTokenEndpoints(); // route does not exist at all in other environments -> 404
}

app.Run();
