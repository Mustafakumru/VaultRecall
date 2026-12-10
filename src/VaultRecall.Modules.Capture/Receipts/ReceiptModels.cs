namespace VaultRecall.Modules.Capture.Receipts;

/// <summary>Disambiguates slash dates (dd/MM vs MM/dd) and nothing else; keywords of both languages always apply.</summary>
public enum ReceiptCulture
{
    Tr = 0,
    En = 1,
}

public enum ReceiptDateKind
{
    Unlabeled = 0,
    Invoice = 1,      // Fatura / satış / işlem tarihi, invoice / purchase date
    PaymentDue = 2,   // Son ödeme, due date
    ContractEnd = 3,  // Sözleşme bitiş, contract end
    WarrantyEnd = 4,  // Garanti bitiş, warranty until (explicit or purchase date + warranty period)
    Expiry = 5,       // Son kullanma, SKT, expiry, valid until
}

public sealed record DetectedDate(ReceiptDateKind Kind, DateOnly Date, int Line);

public sealed record MoneyAmount(decimal Value, string? Currency); // ISO 4217: TRY, USD, EUR, GBP

/// <summary>Suggested <c>deadline_alert</c> for 1-tap confirmation on the phone.</summary>
public sealed record DeadlineSuggestion(
    ReceiptDateKind Kind,
    DateOnly DeadlineDate,
    DateOnly RemindOn,
    int AlertDaysBefore,
    bool Derived); // true = computed (purchase date + warranty period), not printed on the document

/// <summary>Exactly the <c>knowledge_items.meta_json</c> contract: {merchant, amount, currency, expiry_date, alert_days_before}.</summary>
public sealed record DeadlineAlertMeta(string? Merchant, decimal? Amount, string? Currency, DateOnly ExpiryDate, int AlertDaysBefore);

public sealed record ReceiptParseResult(
    string? Merchant,
    MoneyAmount? Total,
    int? WarrantyMonths,
    IReadOnlyList<DetectedDate> Dates,
    DeadlineSuggestion? Suggestion,
    DeadlineAlertMeta? AlertMeta);
