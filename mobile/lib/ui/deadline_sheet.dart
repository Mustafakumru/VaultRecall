import 'package:flutter/material.dart';

import '../app.dart';
import '../capture/receipt_client.dart';
import '../l10n/gen/app_localizations.dart';

/// Suggestion card: prefilled from the receipt parse (or empty offline); one tap creates the deadline_alert.
class DeadlineSheet extends StatefulWidget {
  const DeadlineSheet({
    super.key,
    required this.services,
    required this.documentId,
    required this.defaultTitle,
    required this.suggestion,
    this.clock = DateTime.now,
  });

  final AppServices services;
  final String documentId;
  final String defaultTitle;
  final ReceiptSuggestion? suggestion;
  final DateTime Function() clock;

  static const alertDayChoices = [0, 1, 3, 7, 15, 30];

  @override
  State<DeadlineSheet> createState() => _DeadlineSheetState();
}

class _DeadlineSheetState extends State<DeadlineSheet> {
  late final TextEditingController _title =
      TextEditingController(text: widget.suggestion?.merchant ?? widget.defaultTitle);
  late DateTime? _date = widget.suggestion?.deadlineDate;
  late int _daysBefore = _nearestChoice(widget.suggestion?.alertDaysBefore ?? 3);
  bool _saving = false;

  static int _nearestChoice(int v) => DeadlineSheet.alertDayChoices
      .reduce((a, b) => (a - v).abs() <= (b - v).abs() ? a : b);

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = widget.clock();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date ?? now.add(const Duration(days: 30)),
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 30),
    );
    if (picked != null) {
      setState(() => _date = picked);
    }
  }

  Future<void> _save() async {
    final date = _date!;
    final l = AppLocalizations.of(context);
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final s = widget.suggestion;
    setState(() => _saving = true);
    try {
      await widget.services.store.createItem(
        itemType: 'deadline_alert',
        documentId: widget.documentId,
        promptText: _title.text.trim().isEmpty ? widget.defaultTitle : _title.text.trim(),
        meta: {
          'merchant': s?.merchant,
          'amount': s?.amount,
          'currency': s?.currency,
          'expiry_date': ReceiptClient.formatDate(date),
          'alert_days_before': _daysBefore,
        },
        deadlineDueAt: deadlineRemindAt(date, _daysBefore, widget.clock()),
      );
      widget.services.afterLocalWrite();
      messenger.showSnackBar(SnackBar(content: Text(l.deadlineCreated)));
      navigator.pop(true);
    } on Exception {
      messenger.showSnackBar(SnackBar(content: Text(l.deadlineCreateFailed)));
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final date = _date;
    final loc = MaterialLocalizations.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 16, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 12, children: [
        Text(widget.suggestion?.deadlineDate != null ? l.deadlineSuggested : l.deadlineManual,
            style: Theme.of(context).textTheme.titleMedium),
        TextField(controller: _title, decoration: InputDecoration(labelText: l.deadlineTitleLabel)),
        OutlinedButton.icon(
          icon: const Icon(Icons.event),
          label: Text(date == null ? l.deadlinePickDate : l.deadlineDateValue(loc.formatMediumDate(date))),
          onPressed: _pickDate,
        ),
        Text(l.deadlineRemindLabel),
        Wrap(spacing: 8, children: [
          for (final d in DeadlineSheet.alertDayChoices)
            ChoiceChip(
              label: Text(l.deadlineDaysBefore(d)),
              selected: _daysBefore == d,
              onSelected: (_) => setState(() => _daysBefore = d),
            ),
        ]),
        FilledButton.icon(
          key: const Key('deadline-save'),
          icon: const Icon(Icons.alarm_add),
          label: Text(l.deadlineConfirm),
          onPressed: date == null || _saving ? null : _save,
        ),
      ]),
    );
  }
}
