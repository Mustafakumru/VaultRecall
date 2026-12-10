using VaultRecall.Shared.Storage;
using Xunit;

namespace VaultRecall.Modules.Capture.Tests;

public sealed class ObjectKeysTests
{
    private static readonly Guid User = Guid.Parse("01936F3A-0000-7000-8000-0000000000A1");
    private static readonly Guid Other = Guid.Parse("01936f3a-0000-7000-8000-0000000000a2");
    private static readonly Guid Page = Guid.Parse("01936f3a-0000-7000-8000-0000000000F1");

    [Fact]
    public void PageImage_IsCanonicalLowercase_MatchingPostgresUuidText() =>
        Assert.Equal("users/01936f3a-0000-7000-8000-0000000000a1/pages/01936f3a-0000-7000-8000-0000000000f1.webp",
            ObjectKeys.PageImage(User, Page));

    [Theory]
    [InlineData("users/01936f3a-0000-7000-8000-0000000000a1/pages/01936f3a-0000-7000-8000-0000000000f1.webp", true)]
    [InlineData("users/01936F3A-0000-7000-8000-0000000000A1/pages/01936f3a-0000-7000-8000-0000000000f1.webp", false)] // case
    [InlineData("users/01936f3a-0000-7000-8000-0000000000a2/pages/01936f3a-0000-7000-8000-0000000000f1.webp", false)] // other tenant
    [InlineData("users/01936f3a-0000-7000-8000-0000000000a1/pages/../../a2/pages/x.webp", false)]
    [InlineData("users/01936f3a-0000-7000-8000-0000000000a1/pages/01936f3a-0000-7000-8000-0000000000f1.png", false)]
    [InlineData("", false)]
    [InlineData(null, false)]
    public void IsPageImageKey_RequiresExactMatch(string? key, bool expected) =>
        Assert.Equal(expected, ObjectKeys.IsPageImageKey(key, User, Page));

    [Fact]
    public void OtherUsersPrefix_NeverMatches() =>
        Assert.False(ObjectKeys.IsPageImageKey(ObjectKeys.PageImage(Other, Page), User, Page));
}
