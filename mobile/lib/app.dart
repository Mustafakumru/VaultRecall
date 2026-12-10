import 'dart:async';

import 'package:flutter/material.dart';

import 'data/local_store.dart';
import 'l10n/gen/app_localizations.dart';
import 'sync/sync_worker.dart';
import 'ui/theme/app_theme.dart';

class VaultRecallApp extends StatelessWidget {
  const VaultRecallApp({super.key, required this.store, required this.sync});

  final LocalStore store;
  final SyncWorker sync;

  @override
  Widget build(BuildContext context) => MaterialApp(
        onGenerateTitle: (c) => AppLocalizations.of(c).appTitle,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: ThemeMode.system,
        home: HomeScreen(store: store, sync: sync),
      );
}

/// Reads only from SQLite; the network never blocks rendering (spec 03 §1).
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.store, required this.sync});

  final LocalStore store;
  final SyncWorker sync;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  int _due = 0;
  int _pending = 0;
  int _blocked = 0;
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_reload());
    unawaited(_syncNow(silent: true));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_syncNow(silent: true)); // foreground trigger
    }
  }

  Future<void> _reload() async {
    final due = await widget.store.dueCount();
    final pending = await widget.store.pendingCount();
    final blocked = await widget.store.blockedQuotaCount();
    if (mounted) {
      setState(() {
        _due = due;
        _pending = pending;
        _blocked = blocked;
      });
    }
  }

  Future<void> _syncNow({bool silent = false}) async {
    setState(() => _syncing = true);
    final report = await widget.sync.run();
    if (!mounted) {
      return;
    }
    setState(() => _syncing = false);
    await _reload();
    if (silent || !mounted) {
      return;
    }
    final l = AppLocalizations.of(context);
    final message = switch (report.status) {
      SyncStatus.ok => l.syncDone,
      SyncStatus.offline || SyncStatus.failed => l.syncOffline,
      SyncStatus.signedOut => l.syncSignedOut,
    };
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.appTitle)),
      body: RefreshIndicator(
        onRefresh: _syncNow,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ListTile(leading: const Icon(Icons.style_outlined), title: Text(l.homeDueCount(_due))),
            ListTile(leading: const Icon(Icons.cloud_upload_outlined), title: Text(l.homePendingChanges(_pending))),
            if (_blocked > 0)
              ListTile(leading: const Icon(Icons.lock_outline), title: Text(l.syncQuotaBlocked(_blocked))),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _syncing ? null : _syncNow,
        icon: const Icon(Icons.sync),
        label: Text(_syncing ? l.syncInProgress : l.syncNow),
      ),
    );
  }
}
