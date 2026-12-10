using VaultRecall.Modules.Billing.RevenueCat;
using Xunit;

namespace VaultRecall.Modules.Billing.Tests;

public sealed class RevenueCatTests
{
    private const long Exp = 1_800_000_000_000;
    private static readonly string Uid = "0193a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b";

    private static RevenueCatEvent Evt(string type, long? exp = Exp, string? cancel = null, long? purchased = null, string? user = null) =>
        new("evt", type, user ?? Uid, null, null, exp, purchased, null, cancel);

    [Theory]
    [InlineData("INITIAL_PURCHASE")]
    [InlineData("RENEWAL")]
    [InlineData("UNCANCELLATION")]
    [InlineData("PRODUCT_CHANGE")]
    public void GrantEvents_GrantProUntilExpiration(string type)
    {
        var d = RevenueCatPolicy.Decide(Evt(type), 14);
        Assert.Equal(TierAction.Grant, d.Action);
        Assert.Equal(DateTimeOffset.FromUnixTimeMilliseconds(Exp), d.ExpiresAt);
    }

    [Fact]
    public void Expiration_IsGuardedExpire()
    {
        Assert.Equal(TierAction.Expire, RevenueCatPolicy.Decide(Evt("EXPIRATION"), 14).Action);
    }

    [Fact]
    public void Refund_CancellationByCustomerSupport_RevokesImmediately()
    {
        Assert.Equal(TierAction.Revoke, RevenueCatPolicy.Decide(Evt("CANCELLATION", cancel: "CUSTOMER_SUPPORT"), 14).Action);
    }

    [Theory]
    [InlineData("CANCELLATION", "UNSUBSCRIBE")]
    [InlineData("BILLING_ISSUE", null)]
    [InlineData("TEST", null)]
    [InlineData("TRANSFER", null)]
    public void NonTerminalEvents_KeepAccessUntilExpiration(string type, string? cancel)
    {
        Assert.Equal(TierAction.None, RevenueCatPolicy.Decide(Evt(type, cancel: cancel), 14).Action);
    }

    [Fact]
    public void NonRenewingPass_WithoutExpiration_LastsConfiguredDays_NeverLifetime()
    {
        var purchased = DateTimeOffset.Parse("2026-12-01T10:00:00Z", System.Globalization.CultureInfo.InvariantCulture);
        var d = RevenueCatPolicy.Decide(Evt("NON_RENEWING_PURCHASE", exp: null, purchased: purchased.ToUnixTimeMilliseconds()), 14);
        Assert.Equal(TierAction.Grant, d.Action);
        Assert.Equal(purchased.AddDays(14), d.ExpiresAt);

        Assert.Equal(TierAction.None, RevenueCatPolicy.Decide(Evt("NON_RENEWING_PURCHASE", exp: null), 14).Action);
    }

    [Fact]
    public void ResolveUserId_SkipsAnonymousIds_FallsBackToAliases()
    {
        Assert.Equal(Guid.Parse(Uid), RevenueCatPolicy.ResolveUserId(Evt("RENEWAL")));
        Assert.Null(RevenueCatPolicy.ResolveUserId(Evt("RENEWAL", user: "$RCAnonymousID:abc")));

        var aliased = new RevenueCatEvent("e", "RENEWAL", "$RCAnonymousID:abc", "$RCAnonymousID:abc", ["$RCAnonymousID:x", Uid], Exp, null, null, null);
        Assert.Equal(Guid.Parse(Uid), RevenueCatPolicy.ResolveUserId(aliased));
    }

    [Theory]
    [InlineData("Bearer s3cr3t-value-0123456789abcdef", true)]
    [InlineData("s3cr3t-value-0123456789abcdef", true)]
    [InlineData("bearer   s3cr3t-value-0123456789abcdef ", true)]
    [InlineData("Bearer s3cr3t-value-0123456789abcdeX", false)]
    [InlineData("Bearer ", false)]
    [InlineData(null, false)]
    public void WebhookSecret_ConstantTimeMatch(string? header, bool expected)
    {
        Assert.Equal(expected, WebhookSecret.Matches(header, "s3cr3t-value-0123456789abcdef"));
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("   ")]
    public void WebhookSecret_Unconfigured_NeverAuthorizes(string? configured)
    {
        Assert.False(WebhookSecret.Matches("", configured));
        Assert.False(WebhookSecret.Matches("Bearer ", configured));
    }

    [Fact]
    public void OptionsValidator_RequiresSecretOutsideDevelopment()
    {
        var empty = new RevenueCatOptions();
        Assert.True(new RevenueCatOptionsValidator(new TestHostEnvironment("Production")).Validate(null, empty).Failed);
        Assert.True(new RevenueCatOptionsValidator(new TestHostEnvironment("Development")).Validate(null, empty).Succeeded);
        Assert.True(new RevenueCatOptionsValidator(new TestHostEnvironment("Production"))
            .Validate(null, new RevenueCatOptions { WebhookSecret = new string('k', 32) }).Succeeded);
    }
}
