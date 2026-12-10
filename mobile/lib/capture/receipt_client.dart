import 'dart:convert';

import '../sync/api_client.dart';

/// Server-side deterministic receipt/contract parse (spec 02 §4) -> suggestion for 1-tap confirmation.
class ReceiptSuggestion {
  const ReceiptSuggestion({this.merchant, this.amount, this.currency, this.kind, this.deadlineDate, this.alertDaysBefore});

  /// Parses the snake_case `ReceiptParseResult`; dates are calendar dates (`yyyy-MM-dd`).
  factory ReceiptSuggestion.fromJson(Map<String, Object?> j) {
    final s = j['suggestion'];
    final total = j['total'];
    final sug = s is Map ? s : const <String, Object?>{};
    return ReceiptSuggestion(
      merchant: j['merchant'] as String?,
      amount: total is Map ? (total['value'] as num?)?.toDouble() : null,
      currency: total is Map ? total['currency'] as String? : null,
      kind: sug['kind'] as String?,
      deadlineDate: parseDate(sug['deadline_date']),
      alertDaysBefore: (sug['alert_days_before'] as num?)?.toInt(),
    );
  }

  final String? merchant;
  final double? amount;
  final String? currency;

  /// `warranty_end`, `payment_due`, `contract_end`, `expiry`, ...
  final String? kind;
  final DateTime? deadlineDate;
  final int? alertDaysBefore;

  static DateTime? parseDate(Object? v) {
    final d = v is String ? DateTime.tryParse(v) : null;
    return d == null ? null : DateTime(d.year, d.month, d.day);
  }
}

class ReceiptClient {
  ReceiptClient(this._api);

  static const int maxInputChars = 20000; // = ReceiptParser.MaxInputChars

  final ApiClient _api;

  /// Null when offline, signed out or the server refuses: the UI then falls back to manual date entry.
  Future<ReceiptSuggestion?> parse(String ocrText, {required String locale, required DateTime today}) async {
    final text = ocrText.length > maxInputChars ? ocrText.substring(0, maxInputChars) : ocrText;
    if (text.trim().isEmpty) {
      return null;
    }
    try {
      final res = await _api.send('POST', '/api/v1/capture/receipt/parse',
          headers: {'Content-Type': 'application/json'},
          body: utf8.encode(jsonEncode({'ocr_raw_text': text, 'locale': locale, 'today': formatDate(today)})));
      if (res.statusCode != 200) {
        return null;
      }
      final j = jsonDecode(utf8.decode(res.bodyBytes));
      return j is Map ? ReceiptSuggestion.fromJson(j.cast<String, Object?>()) : null;
    } on Exception {
      return null;
    }
  }

  static String formatDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

/// Alert time for a calendar deadline: 09:00 local on (deadline - daysBefore), never in the past.
DateTime deadlineRemindAt(DateTime deadline, int daysBefore, DateTime now) {
  final day = DateTime(deadline.year, deadline.month, deadline.day - daysBefore, 9);
  return day.isBefore(now) ? now : day;
}
