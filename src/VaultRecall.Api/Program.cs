using System.Text.Json;
using Npgsql;
using VaultRecall.Api.Endpoints;

var builder = WebApplication.CreateBuilder(args);

var pgConnectionString = builder.Configuration.GetConnectionString("Postgres")
    ?? throw new InvalidOperationException("ConnectionStrings:Postgres is not configured (env: ConnectionStrings__Postgres).");

// Single pooled data source for the whole process; disposed by the container on shutdown.
builder.Services.AddSingleton(_ => NpgsqlDataSource.Create(pgConnectionString));

builder.Services.ConfigureHttpJsonOptions(o =>
    o.SerializerOptions.PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower);

var app = builder.Build();

app.MapHealthEndpoints();

app.Run();
