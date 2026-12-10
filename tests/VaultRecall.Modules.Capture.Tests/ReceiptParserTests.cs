using VaultRecall.Modules.Capture.Receipts;
using Xunit;

namespace VaultRecall.Modules.Capture.Tests;

public sealed class ReceiptParserTests
{
    private static ReceiptParseResult Parse(string text, string today, ReceiptCulture culture = ReceiptCulture.Tr) =>
        ReceiptParser.Parse(text, culture, DateOnly.Parse(today, System.Globalization.CultureInfo.InvariantCulture));

    [Fact]
    public void TurkishUtilityBill_PaymentDueWins_GrandTotalIgnoresSubtotalAndVat()
    {
        var r = Parse("""
            ENERJİSA ELEKTRİK PERAKENDE SATIŞ A.Ş.
            VKN: 1234567890
            Fatura Tarihi: 01.02.2026
            Son Ödeme Tarihi: 15.02.2026
            Ara Toplam: 1.059,75 TL
            KDV (%18): 190,75 TL
            Genel Toplam: 1.250,50 TL
            """, "2026-02-01");

        Assert.Equal("ENERJİSA ELEKTRİK PERAKENDE SATIŞ A.Ş.", r.Merchant);
        Assert.Equal(new MoneyAmount(1250.50m, "TRY"), r.Total);
        Assert.Contains(new DetectedDate(ReceiptDateKind.Invoice, new DateOnly(2026, 2, 1), 2), r.Dates);
        Assert.Contains(new DetectedDate(ReceiptDateKind.PaymentDue, new DateOnly(2026, 2, 15), 3), r.Dates);
        Assert.Equal(new DeadlineSuggestion(ReceiptDateKind.PaymentDue, new DateOnly(2026, 2, 15), new DateOnly(2026, 2, 12), 3, false), r.Suggestion);
        Assert.Equal(new DeadlineAlertMeta(r.Merchant, 1250.50m, "TRY", new DateOnly(2026, 2, 15), 3), r.AlertMeta);
    }

    [Fact]
    public void WarrantyReceipt_DerivesEndFromPurchaseDatePlusPeriod_With15DayLead()
    {
        var r = Parse("""
            TEKNOSA
            Tarih: 10.03.2026
            Ürün: Kablosuz Kulaklık
            2 YIL GARANTİ
            TOPLAM ₺2.499,00
            """, "2026-03-10");

        Assert.Equal("TEKNOSA", r.Merchant);
        Assert.Equal(24, r.WarrantyMonths);
        Assert.Equal(new MoneyAmount(2499.00m, "TRY"), r.Total);
        Assert.Equal(new DeadlineSuggestion(ReceiptDateKind.WarrantyEnd, new DateOnly(2028, 3, 10), new DateOnly(2028, 2, 24), 15, true), r.Suggestion);
    }

    [Theory]
    [InlineData("Garanti Süresi: 24 Ay", 24)]
    [InlineData("Warranty: 1 year", 12)]
    [InlineData("guarantee 6 months", 6)]
    [InlineData("3 yıllık garanti", 36)]
    [InlineData("Kargo 2 gün", null)]
    public void WarrantyPeriod(string line, int? months) =>
        Assert.Equal(months, Parse("X Store\n" + line, "2026-01-01").WarrantyMonths);

    [Fact]
    public void EnglishContract_LongestKeywordWins_ContractEndWith30DayLead()
    {
        var r = Parse("""
            Acme Software Inc.
            Service Agreement
            Start Date: January 1, 2026
            Contract End Date: March 31, 2027
            Total Amount: $1,250.50
            """, "2026-06-01", ReceiptCulture.En);

        Assert.Equal("Acme Software Inc.", r.Merchant);
        Assert.Equal(new MoneyAmount(1250.50m, "USD"), r.Total);
        Assert.Contains(r.Dates, d => d is { Kind: ReceiptDateKind.ContractEnd } && d.Date == new DateOnly(2027, 3, 31));
        Assert.Equal(new DeadlineSuggestion(ReceiptDateKind.ContractEnd, new DateOnly(2027, 3, 31), new DateOnly(2027, 3, 1), 30, false), r.Suggestion);
    }

    [Fact]
    public void TurkishMonthNames_AndLabelOnLineAbove()
    {
        var r = Parse("""
            Kira Sözleşmesi
            Sözleşme Bitiş Tarihi: 30 Haziran 2027
            SON ÖDEME TARİHİ
            20.02.2026
            SKT: 05.05.2026
            """, "2026-02-01");

        Assert.Contains(r.Dates, d => d is { Kind: ReceiptDateKind.ContractEnd } && d.Date == new DateOnly(2027, 6, 30));
        Assert.Contains(r.Dates, d => d is { Kind: ReceiptDateKind.PaymentDue } && d.Date == new DateOnly(2026, 2, 20));
        Assert.Contains(r.Dates, d => d is { Kind: ReceiptDateKind.Expiry } && d.Date == new DateOnly(2026, 5, 5));
        Assert.Equal(ReceiptDateKind.PaymentDue, r.Suggestion?.Kind); // earliest upcoming explicit deadline
    }

    [Theory]
    [InlineData("Date: 03/04/2026", ReceiptCulture.Tr, 2026, 4, 3)]
    [InlineData("Date: 03/04/2026", ReceiptCulture.En, 2026, 3, 4)]
    [InlineData("Date: 13/04/2026", ReceiptCulture.En, 2026, 4, 13)] // only valid reading
    [InlineData("Date: 04/13/2026", ReceiptCulture.Tr, 2026, 4, 13)] // only valid reading
    [InlineData("Tarih: 2026-04-03", ReceiptCulture.En, 2026, 4, 3)]
    [InlineData("Tarih: 03-04-26", ReceiptCulture.En, 2026, 4, 3)]
    public void SlashDates_FollowCulture_UnlessOnlyOneReadingIsValid(string line, ReceiptCulture culture, int y, int m, int d) =>
        Assert.Equal(new DateOnly(y, m, d), Assert.Single(Parse(line, "2026-01-01", culture).Dates).Date);

    [Fact]
    public void InvalidDates_AreIgnored() =>
        Assert.Empty(Parse("Tarih: 31.02.2026 ve 45.13.2026", "2026-01-01").Dates);

    [Fact]
    public void PastDeadline_YieldsNoSuggestion()
    {
        var r = Parse("Son Ödeme: 15.01.2026\nToplam 100,00 TL", "2026-02-01");
        Assert.Null(r.Suggestion);
        Assert.Null(r.AlertMeta);
    }

    [Fact]
    public void DateOnTotalLine_IsNotReadAsAmount() =>
        Assert.Equal(new MoneyAmount(500.00m, "TRY"), Parse("Toplam 01.02.2026 tarihli fatura 500,00 TL", "2026-01-01").Total);

    [Fact]
    public void LaterGrandTotalBeatsEarlierPlainTotal() =>
        Assert.Equal(1180m, Parse("Toplam 1.000,00\nKDV 180,00\nGenel Toplam 1.180,00 TL", "2026-01-01").Total?.Value);

    [Theory]
    [InlineData("1.250,50", 1250.50)]
    [InlineData("1,250.50", 1250.50)]
    [InlineData("1.250", 1250)]
    [InlineData("1,25", 1.25)]
    [InlineData("12.5", 12.5)]
    [InlineData("1.234.567,89", 1234567.89)]
    [InlineData("1,234,567", 1234567)]
    [InlineData("999", 999)]
    public void NumberFormats(string raw, double expected)
    {
        Assert.True(ReceiptParser.TryParseNumber(raw, out var value));
        Assert.Equal((decimal)expected, value);
    }

    [Fact]
    public void Fold_IsLengthPreservingTurkishAsciiLowercase() =>
        Assert.Equal("sozlesme bitis ig ou", ReceiptParser.Fold("SÖZLEŞME BİTİŞ IĞ ÖÜ"));

    [Fact]
    public void HugeOrEmptyInput_IsSafe()
    {
        Assert.Null(ReceiptParser.Parse(null, ReceiptCulture.Tr, new DateOnly(2026, 1, 1)).Suggestion);
        var big = string.Concat(Enumerable.Repeat("1.1.1.1.1.1 toplam ", 5000));
        Assert.NotNull(ReceiptParser.Parse(big, ReceiptCulture.Tr, new DateOnly(2026, 1, 1)));
    }
}
