using System.Globalization;
using System.Text.RegularExpressions;

namespace VaultRecall.Modules.Capture.Receipts;

/// <summary>
/// Deterministic receipt / contract parser over on-device OCR text (spec 02 §4). Zero AI cost, pure CPU.
/// <para>
/// Matching runs on a length-preserving "folded" copy of each line (lowercase, Turkish letters → ASCII: ç→c, ğ→g,
/// ı/İ→i, ö→o, ş→s, ü→u), so keywords match regardless of OCR case/diacritics while indices still map 1:1 to the
/// original text. All regexes are source-generated with a match timeout (ReDoS guard).
/// </para>
/// </summary>
public static partial class ReceiptParser
{
    public const int MaxInputChars = 20_000;
    private const int RegexTimeoutMs = 200;
    private const int MerchantScanLines = 5;
    private const int MaxWarrantyMonths = 120;

    private static readonly Dictionary<ReceiptDateKind, int> LeadDays = new()
    {
        [ReceiptDateKind.WarrantyEnd] = 15, // spec: warranty reminder lead time
        [ReceiptDateKind.PaymentDue] = 3,
        [ReceiptDateKind.ContractEnd] = 30,
        [ReceiptDateKind.Expiry] = 7,
    };

    private static readonly Dictionary<string, int> Months = new(StringComparer.Ordinal)
    {
        ["ocak"] = 1, ["oca"] = 1, ["subat"] = 2, ["sub"] = 2, ["mart"] = 3, ["nisan"] = 4, ["nis"] = 4,
        ["mayis"] = 5, ["haziran"] = 6, ["haz"] = 6, ["temmuz"] = 7, ["tem"] = 7, ["agustos"] = 8, ["agu"] = 8,
        ["eylul"] = 9, ["eyl"] = 9, ["ekim"] = 10, ["eki"] = 10, ["kasim"] = 11, ["kas"] = 11, ["aralik"] = 12, ["ara"] = 12,
        ["january"] = 1, ["jan"] = 1, ["february"] = 2, ["feb"] = 2, ["march"] = 3, ["mar"] = 3, ["april"] = 4, ["apr"] = 4,
        ["may"] = 5, ["june"] = 6, ["jun"] = 6, ["july"] = 7, ["jul"] = 7, ["august"] = 8, ["aug"] = 8,
        ["september"] = 9, ["sep"] = 9, ["sept"] = 9, ["october"] = 10, ["oct"] = 10, ["november"] = 11, ["nov"] = 11,
        ["december"] = 12, ["dec"] = 12,
    };

    private static readonly (Regex Pattern, ReceiptDateKind Kind)[] DateKeywords =
    [
        (PaymentDueKeyword(), ReceiptDateKind.PaymentDue),
        (ContractEndKeyword(), ReceiptDateKind.ContractEnd),
        (WarrantyEndKeyword(), ReceiptDateKind.WarrantyEnd),
        (ExpiryKeyword(), ReceiptDateKind.Expiry),
        (InvoiceKeyword(), ReceiptDateKind.Invoice),
    ];

    public static ReceiptParseResult Parse(string? ocrText, ReceiptCulture culture, DateOnly today)
    {
        var text = (ocrText ?? "").Replace(' ', ' ');
        if (text.Length > MaxInputChars)
        {
            text = text[..MaxInputChars];
        }

        var lines = text.Split('\n', StringSplitOptions.TrimEntries);
        var folded = Array.ConvertAll(lines, Fold);

        var dates = new List<DetectedDate>();
        var spansPerLine = new List<(int Start, int End)>[lines.Length];
        int? warrantyMonths = null;
        for (var i = 0; i < lines.Length; i++)
        {
            var found = FindDates(folded[i], culture);
            spansPerLine[i] = found.ConvertAll(d => (d.Start, d.End));
            foreach (var d in found)
            {
                dates.Add(new DetectedDate(Classify(folded, i, d.Start), d.Date, i));
            }

            warrantyMonths ??= FindWarrantyMonths(folded[i]);
        }

        var total = FindTotal(folded, spansPerLine, DocumentCurrency(folded));
        var merchant = FindMerchant(lines, folded);
        var suggestion = Suggest(dates, warrantyMonths, today);
        var meta = suggestion is null
            ? null
            : new DeadlineAlertMeta(merchant, total?.Value, total?.Currency, suggestion.DeadlineDate, suggestion.AlertDaysBefore);
        return new ReceiptParseResult(merchant, total, warrantyMonths, dates, suggestion, meta);
    }

    // ------------------------------------------------------------------ suggestion

    private static DeadlineSuggestion? Suggest(List<DetectedDate> dates, int? warrantyMonths, DateOnly today)
    {
        // 1) A deadline printed on the document wins: the earliest one not already past.
        var explicitDeadline = dates
            .Where(d => d.Kind is ReceiptDateKind.PaymentDue or ReceiptDateKind.ContractEnd or ReceiptDateKind.WarrantyEnd or ReceiptDateKind.Expiry)
            .Where(d => d.Date >= today)
            .OrderBy(d => d.Date)
            .FirstOrDefault();
        if (explicitDeadline is not null)
        {
            return Build(explicitDeadline.Kind, explicitDeadline.Date, today, derived: false);
        }

        // 2) Otherwise warranty period + purchase date (labeled invoice date first, else the earliest unlabeled date).
        if (warrantyMonths is { } months)
        {
            var purchase = dates.Where(d => d.Kind == ReceiptDateKind.Invoice).Select(d => (DateOnly?)d.Date).Min()
                           ?? dates.Where(d => d.Kind == ReceiptDateKind.Unlabeled).Select(d => (DateOnly?)d.Date).Min();
            if (purchase is { } p && p.AddMonths(months) is var end && end >= today)
            {
                return Build(ReceiptDateKind.WarrantyEnd, end, today, derived: true);
            }
        }

        return null;
    }

    private static DeadlineSuggestion Build(ReceiptDateKind kind, DateOnly deadline, DateOnly today, bool derived)
    {
        var remindOn = deadline.AddDays(-LeadDays[kind]);
        if (remindOn < today)
        {
            remindOn = today;
        }

        return new DeadlineSuggestion(kind, deadline, remindOn, deadline.DayNumber - remindOn.DayNumber, derived);
    }

    // ------------------------------------------------------------------ dates

    private readonly record struct FoundDate(DateOnly Date, int Start, int End);

    private static List<FoundDate> FindDates(string line, ReceiptCulture culture)
    {
        var found = new List<FoundDate>();
        foreach (Match m in IsoDate().Matches(line))
        {
            Add(found, m, Int(m, "y"), Int(m, "m"), Int(m, "d"));
        }

        foreach (Match m in NumericDate().Matches(line))
        {
            int a = Int(m, "a"), b = Int(m, "b");
            var dayFirst = m.Groups["sep"].Value != "/" || culture == ReceiptCulture.Tr;
            if (dayFirst ? b > 12 && a <= 12 : a > 12 && b <= 12)
            {
                dayFirst = !dayFirst; // the only reading that yields a valid month
            }

            var y = Int(m, "y");
            Add(found, m, y < 100 ? 2000 + y : y, dayFirst ? b : a, dayFirst ? a : b);
        }

        foreach (Match m in DayMonthNameDate().Matches(line))
        {
            if (Months.TryGetValue(m.Groups["mon"].Value, out var month))
            {
                Add(found, m, Int(m, "y"), month, Int(m, "d"));
            }
        }

        foreach (Match m in MonthNameDayDate().Matches(line))
        {
            if (Months.TryGetValue(m.Groups["mon"].Value, out var month))
            {
                Add(found, m, Int(m, "y"), month, Int(m, "d"));
            }
        }

        found.Sort((x, y) => x.Start.CompareTo(y.Start));
        return found;

        static void Add(List<FoundDate> list, Match m, int year, int month, int day)
        {
            if (year is < 1990 or > 2100 || month is < 1 or > 12 || day < 1 || day > DateTime.DaysInMonth(year, month))
            {
                return;
            }

            var end = m.Index + m.Length;
            if (list.Exists(f => m.Index < f.End && f.Start < end))
            {
                return; // overlapping reading of the same characters
            }

            list.Add(new FoundDate(new DateOnly(year, month, day), m.Index, end));
        }
    }

    /// <summary>Nearest keyword ending before the date on its line (longest wins on ties); else a label-only line above.</summary>
    private static ReceiptDateKind Classify(string[] folded, int lineIndex, int dateStart)
    {
        var best = NearestKeyword(folded[lineIndex], dateStart);
        if (best is { } kind)
        {
            return kind;
        }

        if (lineIndex > 0 && folded[lineIndex].AsSpan(0, dateStart).Trim(" :-".AsSpan()).IsEmpty)
        {
            var above = folded[lineIndex - 1];
            if (FindDates(above, ReceiptCulture.Tr).Count == 0 && NearestKeyword(above, above.Length) is { } labelAbove)
            {
                return labelAbove;
            }
        }

        return ReceiptDateKind.Unlabeled;
    }

    private static ReceiptDateKind? NearestKeyword(string line, int before)
    {
        ReceiptDateKind? kind = null;
        int bestEnd = -1, bestStart = int.MaxValue;
        foreach (var (pattern, k) in DateKeywords)
        {
            foreach (Match m in pattern.Matches(line))
            {
                var end = m.Index + m.Length;
                if (end <= before && (end > bestEnd || (end == bestEnd && m.Index < bestStart)))
                {
                    (kind, bestEnd, bestStart) = (k, end, m.Index);
                }
            }
        }

        return kind;
    }

    private static int? FindWarrantyMonths(string line)
    {
        if (!WarrantyContext().IsMatch(line))
        {
            return null;
        }

        var m = WarrantyPeriod().Match(line);
        if (!m.Success)
        {
            return null;
        }

        var n = Int(m, "n");
        var months = m.Groups["u"].Value[0] is 'y' or 's' ? n * 12 : n; // yil/sene/year(s)/yr => years
        return months is >= 1 and <= MaxWarrantyMonths ? months : null;
    }

    // ------------------------------------------------------------------ amounts

    private static MoneyAmount? FindTotal(string[] folded, List<(int Start, int End)>[] dateSpans, string? documentCurrency)
    {
        (int Priority, int Line, MoneyAmount Amount)? best = null;
        for (var i = 0; i < folded.Length; i++)
        {
            var line = folded[i];
            if (SubtotalOrTax().IsMatch(line))
            {
                continue;
            }

            var priority = GrandTotalKeyword().IsMatch(line) ? 3 : TotalKeyword().IsMatch(line) ? 2 : AmountKeyword().IsMatch(line) ? 1 : 0;
            if (priority == 0)
            {
                continue;
            }

            var masked = Mask(line, dateSpans[i]); // a date like 01.02.2025 must never read as an amount
            MoneyAmount? lineAmount = null;
            foreach (Match m in Amount().Matches(masked))
            {
                if (TryParseNumber(m.Groups["num"].Value, out var value) && value > 0)
                {
                    lineAmount = new MoneyAmount(value, CurrencyCode(m.Groups["pre"].Value) ?? CurrencyCode(m.Groups["post"].Value));
                }
            }

            if (lineAmount is null)
            {
                continue;
            }

            lineAmount = lineAmount with { Currency = lineAmount.Currency ?? LineCurrency(line) ?? documentCurrency };

            // Higher priority wins; equal priority => later line (grand totals are printed last).
            if (best is null || priority >= best.Value.Priority)
            {
                best = (priority, i, lineAmount);
            }
        }

        return best?.Amount;
    }

    /// <summary>TR "1.250,50" and intl "1,250.50"; a lone separator followed by exactly 3 digits is a thousands mark.</summary>
    internal static bool TryParseNumber(string raw, out decimal value)
    {
        var s = raw.Replace(" ", "", StringComparison.Ordinal).Replace("'", "", StringComparison.Ordinal);
        int lastDot = s.LastIndexOf('.'), lastComma = s.LastIndexOf(',');
        string normalized;
        if (lastDot >= 0 && lastComma >= 0)
        {
            var decimalSep = lastDot > lastComma ? '.' : ',';
            var groupSep = decimalSep == '.' ? ',' : '.';
            normalized = s.Replace(groupSep.ToString(), "", StringComparison.Ordinal).Replace(decimalSep, '.');
        }
        else if (lastDot >= 0 || lastComma >= 0)
        {
            var sep = lastDot >= 0 ? '.' : ',';
            var last = Math.Max(lastDot, lastComma);
            var digitsAfter = s.Length - last - 1;
            var occurrences = s.Count(c => c == sep);
            normalized = occurrences == 1 && digitsAfter is 1 or 2
                ? s.Replace(sep, '.')
                : s.Replace(sep.ToString(), "", StringComparison.Ordinal);
        }
        else
        {
            normalized = s;
        }

        return decimal.TryParse(normalized, NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture, out value);
    }

    private static string? DocumentCurrency(string[] folded)
    {
        foreach (var line in folded)
        {
            if (LineCurrency(line) is { } c)
            {
                return c;
            }
        }

        return null;
    }

    private static string? LineCurrency(string line) => CurrencyToken().Match(line) is { Success: true } m ? CurrencyCode(m.Value) : null;

    private static string? CurrencyCode(string token) => token switch
    {
        "₺" or "tl" or "try" => "TRY",
        "$" or "usd" => "USD",
        "€" or "eur" => "EUR",
        "£" or "gbp" => "GBP",
        _ => null,
    };

    // ------------------------------------------------------------------ merchant

    private static string? FindMerchant(string[] lines, string[] folded)
    {
        var seen = 0;
        for (var i = 0; i < lines.Length && seen < MerchantScanLines; i++)
        {
            if (lines[i].Length == 0)
            {
                continue;
            }

            seen++;
            var letters = lines[i].Count(char.IsLetter);
            var visible = lines[i].Count(c => !char.IsWhiteSpace(c));
            if (letters >= 3 && letters * 2 >= visible && !MerchantNoise().IsMatch(folded[i]))
            {
                return lines[i].Length <= 80 ? lines[i] : lines[i][..80];
            }
        }

        return null;
    }

    // ------------------------------------------------------------------ helpers

    /// <summary>Lowercases and maps Turkish letters to ASCII, one char per char (indices stay aligned).</summary>
    internal static string Fold(string s) => string.Create(s.Length, s, static (span, src) =>
    {
        for (var i = 0; i < src.Length; i++)
        {
            span[i] = src[i] switch
            {
                'Ç' or 'ç' => 'c',
                'Ğ' or 'ğ' => 'g',
                'I' or 'ı' or 'İ' => 'i',
                'Ö' or 'ö' => 'o',
                'Ş' or 'ş' => 's',
                'Ü' or 'ü' => 'u',
                var c => char.ToLowerInvariant(c),
            };
        }
    });

    private static string Mask(string line, List<(int Start, int End)> spans)
    {
        if (spans.Count == 0)
        {
            return line;
        }

        var chars = line.ToCharArray();
        foreach (var (start, end) in spans)
        {
            Array.Fill(chars, ' ', start, end - start);
        }

        return new string(chars);
    }

    private static int Int(Match m, string group) => int.Parse(m.Groups[group].ValueSpan, CultureInfo.InvariantCulture);

    // ------------------------------------------------------------------ patterns (folded, lowercase ASCII input)

    [GeneratedRegex(@"(?<!\d)(?<y>\d{4})-(?<m>\d{1,2})-(?<d>\d{1,2})(?!\d)", RegexOptions.CultureInvariant, RegexTimeoutMs)]
    private static partial Regex IsoDate();

    [GeneratedRegex(@"(?<!\d)(?<a>\d{1,2})(?<sep>[./-])(?<b>\d{1,2})\k<sep>(?<y>\d{4}|\d{2})(?![\d.,])", RegexOptions.CultureInvariant, RegexTimeoutMs)]
    private static partial Regex NumericDate();

    [GeneratedRegex(@"(?<!\d)(?<d>\d{1,2})\.?\s+(?<mon>[a-z]{3,9})\.?,?\s+(?<y>\d{4})(?!\d)", RegexOptions.CultureInvariant, RegexTimeoutMs)]
    private static partial Regex DayMonthNameDate();

    [GeneratedRegex(@"\b(?<mon>[a-z]{3,9})\.?\s+(?<d>\d{1,2})(?:st|nd|rd|th)?,?\s+(?<y>\d{4})(?!\d)", RegexOptions.CultureInvariant, RegexTimeoutMs)]
    private static partial Regex MonthNameDayDate();

    [GeneratedRegex(@"son\s*odeme(\s*tarihi)?|odeme\s*tarihi|due\s*date|payment\s*due|pay\s*by", RegexOptions.CultureInvariant, RegexTimeoutMs)]
    private static partial Regex PaymentDueKeyword();

    [GeneratedRegex(@"sozlesme\s*(bitis|sonu)(\s*tarihi)?|bitis\s*tarihi|contract\s*(end|expiry|expiration)(\s*date)?|end\s*date|termination\s*date", RegexOptions.CultureInvariant, RegexTimeoutMs)]
    private static partial Regex ContractEndKeyword();

    [GeneratedRegex(@"garanti\s*(bitis|sonu)(\s*tarihi)?|warranty\s*(end|expiry|expiration|expires|until|valid\s*until)(\s*date)?", RegexOptions.CultureInvariant, RegexTimeoutMs)]
    private static partial Regex WarrantyEndKeyword();

    [GeneratedRegex(@"son\s*kullanma(\s*tarihi)?|\bskt\b|expiry(\s*date)?|expiration(\s*date)?|exp\.?\s*date|expires|valid\s*until|gecerlilik(\s*tarihi)?", RegexOptions.CultureInvariant, RegexTimeoutMs)]
    private static partial Regex ExpiryKeyword();

    [GeneratedRegex(@"fatura\s*tarihi|duzenleme\s*tarihi|satis\s*tarihi|islem\s*tarihi|alis\s*tarihi|invoice\s*date|purchase\s*date|date\s*of\s*purchase|\btarih\b|\bdate\b", RegexOptions.CultureInvariant, RegexTimeoutMs)]
    private static partial Regex InvoiceKeyword();

    [GeneratedRegex(@"garanti|warranty|guarantee", RegexOptions.CultureInvariant, RegexTimeoutMs)]
    private static partial Regex WarrantyContext();

    [GeneratedRegex(@"(?<!\d)(?<n>\d{1,3})\s*(?<u>yillik|yil|senelik|sene|aylik|ay|years?|yrs?|months?|mos?)\b", RegexOptions.CultureInvariant, RegexTimeoutMs)]
    private static partial Regex WarrantyPeriod();

    [GeneratedRegex(@"ara\s*toplam|sub-?\s*total|toplam\s*kdv|kdv\s*toplam|total\s*(vat|tax)|(vat|tax)\s*total|para\s*ustu|\bchange\b", RegexOptions.CultureInvariant, RegexTimeoutMs)]
    private static partial Regex SubtotalOrTax();

    [GeneratedRegex(@"genel\s*toplam|toplam\s*tutar|odenecek(\s*tutar)?|grand\s*total|amount\s*due|total\s*due|total\s*amount", RegexOptions.CultureInvariant, RegexTimeoutMs)]
    private static partial Regex GrandTotalKeyword();

    [GeneratedRegex(@"\btoplam\b|\btotal\b", RegexOptions.CultureInvariant, RegexTimeoutMs)]
    private static partial Regex TotalKeyword();

    [GeneratedRegex(@"\btutar\b|\bamount\b", RegexOptions.CultureInvariant, RegexTimeoutMs)]
    private static partial Regex AmountKeyword();

    [GeneratedRegex(@"(?<pre>₺|\$|€|£)?\s?(?<num>\d{1,3}(?:[.,']\d{3})+(?:[.,]\d{1,2})?|\d+(?:[.,]\d{1,2})?)(?!\d)\s?(?<post>₺|tl|try|usd|eur|gbp|\$|€|£)?", RegexOptions.CultureInvariant, RegexTimeoutMs)]
    private static partial Regex Amount();

    [GeneratedRegex(@"₺|\$|€|£|(?<![a-z])(tl|try|usd|eur|gbp)(?![a-z])", RegexOptions.CultureInvariant, RegexTimeoutMs)]
    private static partial Regex CurrencyToken();

    [GeneratedRegex(@"fatura|fis\b|receipt|invoice|tarih|date|vkn|vergi|tckn|mersis|\bno\s*[:.]|tel\b|www\.|http|@|e-arsiv|sayin|toplam|total", RegexOptions.CultureInvariant, RegexTimeoutMs)]
    private static partial Regex MerchantNoise();
}
