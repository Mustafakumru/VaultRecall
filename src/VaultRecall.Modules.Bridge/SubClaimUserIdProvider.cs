using Microsoft.AspNetCore.SignalR;
using VaultRecall.Shared.Security;

namespace VaultRecall.Modules.Bridge;

/// <summary>Makes <c>Hub.Context.UserIdentifier</c> the same validated <c>sub</c> claim the HTTP endpoints read.</summary>
internal sealed class SubClaimUserIdProvider : IUserIdProvider
{
    public string? GetUserId(HubConnectionContext connection) => connection.User.GetUserId();
}
