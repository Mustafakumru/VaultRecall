using System.Security.Claims;
using System.Text.Encodings.Web;
using Microsoft.AspNetCore.Authentication;
using Microsoft.Extensions.Options;

namespace VaultRecall.Api.Auth;

/// <summary>
/// DEVELOPMENT ONLY: trusts an "X-Dev-User" header as the user id. Program.cs registers it exclusively when
/// the host environment is Development; production must use real token authentication.
/// </summary>
internal sealed class DevHeaderAuthenticationHandler(
    IOptionsMonitor<AuthenticationSchemeOptions> options, ILoggerFactory logger, UrlEncoder encoder)
    : AuthenticationHandler<AuthenticationSchemeOptions>(options, logger, encoder)
{
    public const string SchemeName = "DevHeader";
    public const string HeaderName = "X-Dev-User";
    private const int MaxUserIdLength = 128;

    protected override Task<AuthenticateResult> HandleAuthenticateAsync()
    {
        var userId = Request.Headers[HeaderName].ToString().Trim();
        if (userId.Length == 0)
        {
            return Task.FromResult(AuthenticateResult.NoResult());
        }

        if (userId.Length > MaxUserIdLength)
        {
            return Task.FromResult(AuthenticateResult.Fail($"{HeaderName} exceeds {MaxUserIdLength} chars."));
        }

        var identity = new ClaimsIdentity([new Claim(ClaimTypes.NameIdentifier, userId)], SchemeName);
        return Task.FromResult(AuthenticateResult.Success(new AuthenticationTicket(new ClaimsPrincipal(identity), SchemeName)));
    }
}
