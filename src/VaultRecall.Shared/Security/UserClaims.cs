using System.Diagnostics.CodeAnalysis;
using System.Security.Claims;

namespace VaultRecall.Shared.Security;

/// <summary>
/// Single source of truth for the authenticated user id. JWT inbound claim mapping is disabled, so the id is the raw
/// <c>sub</c> claim everywhere: HTTP endpoints, the SignalR user id provider and token issuance.
/// </summary>
public static class UserClaims
{
    public const string UserId = "sub";
    public const int MaxUserIdLength = 128;

    /// <summary>1..128 chars, no whitespace or control characters anywhere.</summary>
    public static bool IsValidUserId([NotNullWhen(true)] string? value)
    {
        if (value is null || value.Length is 0 or > MaxUserIdLength)
        {
            return false;
        }

        foreach (var c in value)
        {
            if (char.IsWhiteSpace(c) || char.IsControl(c))
            {
                return false;
            }
        }

        return true;
    }

    /// <summary>Returns the validated <c>sub</c> claim, or <c>null</c> when absent or malformed.</summary>
    public static string? GetUserId(this ClaimsPrincipal? principal)
    {
        var value = principal?.FindFirst(UserId)?.Value;
        return IsValidUserId(value) ? value : null;
    }
}
