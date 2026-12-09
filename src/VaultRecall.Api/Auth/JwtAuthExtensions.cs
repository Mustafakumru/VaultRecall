using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.Tokens;
using VaultRecall.Modules.Bridge;
using VaultRecall.Shared.Security;

namespace VaultRecall.Api.Auth;

internal static class JwtAuthExtensions
{
    private const string AccessTokenQueryKey = "access_token";

    public static IServiceCollection AddVaultRecallJwt(this IServiceCollection services, IConfiguration configuration, IHostEnvironment environment)
    {
        if (environment.IsDevelopment())
        {
            services.AddSingleton<IPostConfigureOptions<JwtOptions>, DevEphemeralJwtKey>();
        }

        services.AddSingleton<IValidateOptions<JwtOptions>, JwtOptionsValidator>();
        services.AddOptions<JwtOptions>()
            .Bind(configuration.GetSection(JwtOptions.SectionName))
            .ValidateOnStart();
        services.AddSingleton<JwtKeys>();

        services.AddAuthentication(JwtBearerDefaults.AuthenticationScheme).AddJwtBearer();
        services.AddOptions<JwtBearerOptions>(JwtBearerDefaults.AuthenticationScheme)
            .Configure<IOptions<JwtOptions>, JwtKeys>((bearer, jwt, keys) =>
            {
                // Keep raw JWT claim names: "sub" stays "sub" (see UserClaims), no WS-Fed URI remapping.
                bearer.MapInboundClaims = false;
                bearer.RequireHttpsMetadata = !environment.IsDevelopment();
                bearer.TokenValidationParameters = new TokenValidationParameters
                {
                    ValidateIssuer = true,
                    ValidIssuer = jwt.Value.Issuer,
                    ValidateAudience = true,
                    ValidAudience = jwt.Value.Audience,
                    ValidateLifetime = true,
                    RequireExpirationTime = true,
                    RequireSignedTokens = true,
                    ValidateIssuerSigningKey = true,
                    IssuerSigningKey = keys.ValidationKey,
                    ValidAlgorithms = [keys.Algorithm], // pin: blocks alg confusion (e.g. HS256 signed with an RSA public key)
                    ClockSkew = TimeSpan.FromSeconds(30),
                    NameClaimType = UserClaims.UserId,
                };
                bearer.Events = new JwtBearerEvents
                {
                    OnMessageReceived = static ctx =>
                    {
                        // Browsers cannot set headers on WebSocket/SSE: accept the query token for the hub path only.
                        if (ctx.HttpContext.Request.Path.StartsWithSegments(BridgeHub.Path)
                            && ctx.Request.Query.TryGetValue(AccessTokenQueryKey, out var token)
                            && !string.IsNullOrEmpty(token))
                        {
                            ctx.Token = token.ToString();
                        }

                        return Task.CompletedTask;
                    },
                    OnTokenValidated = static ctx =>
                    {
                        if (ctx.Principal.GetUserId() is null)
                        {
                            ctx.Fail("Token 'sub' claim is missing or malformed.");
                        }

                        return Task.CompletedTask;
                    },
                };
            });

        return services;
    }
}
