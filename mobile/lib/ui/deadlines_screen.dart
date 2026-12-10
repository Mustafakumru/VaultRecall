import 'dart:async';

import 'package:flutter/material.dart';

import '../app.dart';
import '../data/local_store.dart';
import '../l10n/gen/app_localizations.dart';

/// Upcoming receipt/contract/warranty alerts (fixed_date, bypasses FSRS): Snooze +3 days or Mark Done (archive).
class DeadlinesScreen extends StatefulWidget {
  const DeadlinesScreen({super.key, required this.services, this.clock = DateTime.now});

  final AppServices services;
  final DateTime Function() clock;

  @override
  State<DeadlinesScreen> createState() => _DeadlinesScreenState();
}

class _DeadlinesScreenState extends State<DeadlinesScreen> {
  List<DeadlineAlert>? _alerts;
  final _busy = <String>{};

  AppServices get _s => widget.services;

  @override
  void initState() {
    super.initState();
    _s.changes.addListener(_load);
    unawaited(_load());
  }

  @override
  void dispose() {
    _s.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final alerts = await _s.store.listDeadlines();
    if (mounted) {
      setState(() => _alerts = alerts);
    }
  }

  Future<void> _act(DeadlineAlert a, Future<void> Function() action, String Function(AppLocalizations) done) async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy.add(a.itemId));
    try {
      await action();
      messenger.showSnackBar(SnackBar(content: Text(done(l))));
    } finally {
      _busy.remove(a.itemId);
      _s.afterLocalWrite(); // reloads the list via the change notifier
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final alerts = _alerts;
    if (alerts == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (alerts.isEmpty) {
      return Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(l.deadlinesEmpty, textAlign: TextAlign.center)));
    }
    final loc = MaterialLocalizations.of(context);
    final now = widget.clock();
    final scheme = Theme.of(context).colorScheme;
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: alerts.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final a = alerts[i];
        final overdue = !a.nextDueAt.isAfter(now);
        final expiry = a.expiryDate;
        final busy = _busy.contains(a.itemId);
        return ListTile(
          leading: Icon(overdue ? Icons.notification_important : Icons.alarm, color: overdue ? scheme.error : null),
          title: Text(a.title.isEmpty ? l.docUntitled : a.title),
          subtitle: Text([
            l.deadlineRemindOn(loc.formatMediumDate(a.nextDueAt.toLocal())),
            if (expiry != null) l.deadlineExpiresOn(loc.formatMediumDate(expiry)),
          ].join('\n')),
          isThreeLine: expiry != null,
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(
              key: Key('snooze-${a.itemId}'),
              tooltip: l.deadlineSnooze,
              icon: const Icon(Icons.snooze),
              onPressed: busy ? null : () => _act(a, () => _s.store.snoozeDeadline(a.itemId), (l) => l.deadlineSnoozed),
            ),
            IconButton(
              key: Key('done-${a.itemId}'),
              tooltip: l.deadlineMarkDone,
              icon: const Icon(Icons.check_circle_outline),
              onPressed: busy ? null : () => _act(a, () => _s.store.markDeadlineDone(a.itemId), (l) => l.deadlineDone),
            ),
          ]),
        );
      },
    );
  }
}
