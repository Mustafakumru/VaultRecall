using VaultRecall.Modules.Capture.Receipts;

namespace VaultRecall.Api.Endpoints;

internal static class CaptureEndpoints
{
    public static IEndpointRouteBuilder MapCaptureEndpoints(this IEndpointRouteBuilder app)
    {
        app.MapPost("/api/v1/capture/receipt/parse", Parse).RequireAuthorization();
        return app;
    }

    /// <summary>
    /// Deterministic receipt/contract parse → deadline_alert suggestion for 1-tap confirmation. Pure CPU, no DB,
    /// no AI cost: available to every tier. "today" is the caller's local date (alerts are calendar dates).
    /// </summary>
    private static IResult Parse(ParseRequest request, TimeProvider time)
    {
        if (string.IsNullOrWhiteSpace(request.OcrRawText) || request.OcrRawText.Length > ReceiptParser.MaxInputChars)
        {
            return SyncEndpoints.Problem(StatusCodes.Status400BadRequest, "capture.invalid_text", $"ocr_raw_text must be 1..{ReceiptParser.MaxInputChars} chars.");
        }

        ReceiptCulture culture;
        switch (request.Locale)
        {
            case null or "tr" or "tr-TR":
                culture = ReceiptCulture.Tr;
                break;
            case "en" or "en-US" or "en-GB":
                culture = ReceiptCulture.En;
                break;
            default:
                return SyncEndpoints.Problem(StatusCodes.Status400BadRequest, "capture.invalid_locale", "locale must be tr or en.");
        }

        var today = request.Today ?? DateOnly.FromDateTime(time.GetUtcNow().UtcDateTime);
        return Results.Ok(ReceiptParser.Parse(request.OcrRawText, culture, today));
    }

    private sealed record ParseRequest(string? OcrRawText, string? Locale, DateOnly? Today);
}
