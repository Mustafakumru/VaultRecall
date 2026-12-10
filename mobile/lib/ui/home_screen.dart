import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../app.dart';
import '../data/local_store.dart';
import '../l10n/gen/app_localizations.dart';
import '../sync/sync_worker.dart';
import 'document_screen.dart';

/// Reads only from SQLite; the network never blocks rendering (spec 03 §1).
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.services});

  final AppServices services;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  List<DocumentSummary> _docs = const [];
  int _due = 0;
  int _pending = 0;
  int _blocked = 0;
  bool _syncing = false;
  bool _scanning = false;

  AppServices get _s => widget.services;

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
    final docs = await _s.store.listDocuments();
    final due = await _s.store.dueCount();
    final pending = await _s.store.pendingCount();
    final blocked = await _s.store.blockedQuotaCount();
    if (mounted) {
      setState(() {
        _docs = docs;
        _due = due;
        _pending = pending;
        _blocked = blocked;
      });
    }
  }

  Future<void> _syncNow({bool silent = false}) async {
    setState(() => _syncing = true);
    final report = await _s.sync.run();
    if (!mounted) {
      return;
    }
    setState(() => _syncing = false);
    await _reload();
    if (silent || !mounted) {
      return;
    }
    final l = AppLocalizations.of(context);
    _toast(switch (report.status) {
      SyncStatus.ok => l.syncDone,
      SyncStatus.offline || SyncStatus.failed => l.syncOffline,
      SyncStatus.signedOut => l.syncSignedOut,
    });
  }

  Future<void> _scan() async {
    final l = AppLocalizations.of(context);
    setState(() => _scanning = true);
    try {
      final id = await _s.capture.scanDocument(l.scanDefaultTitle(DateTime.now()));
      await _reload();
      if (id != null && mounted) {
        await _open(id, l.scanDefaultTitle(DateTime.now()));
      }
    } on Exception {
      _toast(l.scanFailed);
    } finally {
      if (mounted) {
        setState(() => _scanning = false);
      }
    }
  }

  Future<void> _open(String id, String title) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => DocumentScreen(services: _s, documentId: id, title: title)));
    await _reload();
  }

  Future<void> _devSignIn() async {
    final l = AppLocalizations.of(context);
    try {
      final session = await _s.api.signInDev();
      _toast(l.devSignedIn(session.userId));
      unawaited(_syncNow(silent: true));
    } on Exception {
      _toast(l.devSignInFailed);
    }
  }

  void _toast(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(l.appTitle),
        actions: [
          if (kDebugMode)
            IconButton(tooltip: l.devSignIn, icon: const Icon(Icons.developer_mode), onPressed: _devSignIn),
          IconButton(
            tooltip: _syncing ? l.syncInProgress : l.syncNow,
            icon: const Icon(Icons.sync),
            onPressed: _syncing ? null : _syncNow,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _syncNow,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 96),
          children: [
            ListTile(leading: const Icon(Icons.style_outlined), title: Text(l.homeDueCount(_due))),
            ListTile(leading: const Icon(Icons.cloud_upload_outlined), title: Text(l.homePendingChanges(_pending))),
            if (_blocked > 0)
              ListTile(leading: const Icon(Icons.lock_outline), title: Text(l.syncQuotaBlocked(_blocked))),
            const Divider(),
            if (_docs.isEmpty)
              Padding(padding: const EdgeInsets.all(24), child: Text(l.homeEmpty, textAlign: TextAlign.center)),
            for (final d in _docs)
              ListTile(
                leading: const Icon(Icons.description_outlined),
                title: Text(d.title.isEmpty ? l.docUntitled : d.title),
                subtitle: Text(l.docPageCount(d.pageCount)),
                onTap: () => _open(d.id, d.title.isEmpty ? l.docUntitled : d.title),
              ),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _scanning ? null : _scan,
        icon: _scanning
            ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.document_scanner_outlined),
        label: Text(l.scanNew),
      ),
    );
  }
}
