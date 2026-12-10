import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../app.dart';
import '../data/local_store.dart';
import '../l10n/gen/app_localizations.dart';
import '../sync/sync_worker.dart';
import 'deadlines_screen.dart';
import 'document_screen.dart';
import 'study_screen.dart';

/// Shell with 3 tabs (Documents, Study, Deadlines). Everything reads SQLite; the network never blocks (spec 03 §1).
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.services});

  final AppServices services;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  int _tab = 0;
  int _dueCards = 0;
  int _pending = 0;
  int _blocked = 0;
  bool _syncing = false;

  AppServices get _s => widget.services;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _s.changes.addListener(_reloadCounts);
    unawaited(_reloadCounts());
    unawaited(_syncNow(silent: true));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _s.changes.removeListener(_reloadCounts);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_syncNow(silent: true)); // foreground trigger
    }
  }

  Future<void> _reloadCounts() async {
    final due = await _s.store.dueCardCount();
    final pending = await _s.store.pendingCount();
    final blocked = await _s.store.blockedQuotaCount();
    if (mounted) {
      setState(() {
        _dueCards = due;
        _pending = pending;
        _blocked = blocked;
      });
    }
  }

  Future<void> _syncNow({bool silent = false}) async {
    final l = AppLocalizations.of(context);
    setState(() => _syncing = true);
    final report = await _s.sync.run();
    if (!mounted) {
      return;
    }
    setState(() => _syncing = false);
    _s.changes.value++; // pulled rows may have changed any tab
    if (!silent) {
      _toast(switch (report.status) {
        SyncStatus.ok => l.syncDone,
        SyncStatus.offline || SyncStatus.failed => l.syncOffline,
        SyncStatus.signedOut => l.syncSignedOut,
      });
    }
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
    final titles = [l.tabDocuments, l.tabStudy, l.tabDeadlines];
    return Scaffold(
      appBar: AppBar(
        title: Text(titles[_tab]),
        actions: [
          if (kDebugMode)
            IconButton(tooltip: l.devSignIn, icon: const Icon(Icons.developer_mode), onPressed: _devSignIn),
          IconButton(
            tooltip: _syncing ? l.syncInProgress : l.syncNow,
            icon: Badge(isLabelVisible: _pending > 0, smallSize: 8, child: const Icon(Icons.sync)),
            onPressed: _syncing ? null : _syncNow,
          ),
        ],
      ),
      body: IndexedStack(index: _tab, children: [
        _DocumentsTab(services: _s, blocked: _blocked, onRefresh: _syncNow),
        StudyScreen(services: _s),
        DeadlinesScreen(services: _s),
      ]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: [
          NavigationDestination(icon: const Icon(Icons.description_outlined), label: l.tabDocuments),
          NavigationDestination(
            icon: Badge.count(count: _dueCards, isLabelVisible: _dueCards > 0, child: const Icon(Icons.style_outlined)),
            label: l.tabStudy,
          ),
          NavigationDestination(icon: const Icon(Icons.alarm), label: l.tabDeadlines),
        ],
      ),
    );
  }
}

class _DocumentsTab extends StatefulWidget {
  const _DocumentsTab({required this.services, required this.blocked, required this.onRefresh});

  final AppServices services;
  final int blocked;
  final Future<void> Function() onRefresh;

  @override
  State<_DocumentsTab> createState() => _DocumentsTabState();
}

class _DocumentsTabState extends State<_DocumentsTab> {
  static const _searchDebounce = Duration(milliseconds: 250);

  final _query = TextEditingController();
  Timer? _debounce;
  List<DocumentSummary> _docs = const [];
  List<SearchHit>? _hits; // null = not searching
  bool _scanning = false;
  int _searchSeq = 0;

  AppServices get _s => widget.services;

  @override
  void initState() {
    super.initState();
    _s.changes.addListener(_reload);
    unawaited(_reload());
  }

  @override
  void dispose() {
    _s.changes.removeListener(_reload);
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final docs = await _s.store.listDocuments();
    if (mounted) {
      setState(() => _docs = docs);
    }
    if (_query.text.trim().isNotEmpty) {
      await _search();
    }
  }

  void _onQuery(String _) {
    _debounce?.cancel();
    _debounce = Timer(_searchDebounce, () => unawaited(_search()));
  }

  Future<void> _search() async {
    final q = _query.text.trim();
    final seq = ++_searchSeq; // only the latest query may write results
    final hits = q.isEmpty ? null : await _s.store.searchPages(q);
    if (mounted && seq == _searchSeq) {
      setState(() => _hits = hits);
    }
  }

  Future<void> _scan() async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final title = l.scanDefaultTitle(DateTime.now());
    setState(() => _scanning = true);
    try {
      final id = await _s.capture.scanDocument(title);
      if (id != null) {
        _s.changes.value++;
        if (mounted) {
          await _open(id, title);
        }
      }
    } on Exception {
      messenger.showSnackBar(SnackBar(content: Text(l.scanFailed)));
    } finally {
      if (mounted) {
        setState(() => _scanning = false);
      }
    }
  }

  Future<void> _open(String id, String title) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => DocumentScreen(services: _s, documentId: id, title: title)));

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final hits = _hits;
    return Scaffold(
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: TextField(
            controller: _query,
            onChanged: _onQuery,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: l.searchHint,
              border: const OutlineInputBorder(),
              isDense: true,
              suffixIcon: _query.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: l.searchClear,
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _query.clear();
                        _onQuery('');
                      }),
            ),
          ),
        ),
        if (widget.blocked > 0)
          ListTile(leading: const Icon(Icons.lock_outline), title: Text(l.syncQuotaBlocked(widget.blocked))),
        Expanded(
          child: RefreshIndicator(
            onRefresh: widget.onRefresh,
            child: hits != null ? _results(l, hits) : _documents(l),
          ),
        ),
      ]),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _scanning ? null : _scan,
        icon: _scanning
            ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.document_scanner_outlined),
        label: Text(l.scanNew),
      ),
    );
  }

  Widget _documents(AppLocalizations l) => ListView(
        padding: const EdgeInsets.only(bottom: 96),
        children: [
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
      );

  Widget _results(AppLocalizations l, List<SearchHit> hits) => ListView(
        padding: const EdgeInsets.only(bottom: 96),
        children: [
          if (hits.isEmpty)
            Padding(padding: const EdgeInsets.all(24), child: Text(l.searchNoResults, textAlign: TextAlign.center)),
          for (final h in hits)
            ListTile(
              leading: const Icon(Icons.find_in_page_outlined),
              title: Text('${h.documentTitle.isEmpty ? l.docUntitled : h.documentTitle} · ${l.pageTitle(h.pageIndex + 1)}'),
              subtitle: Text(h.snippet, maxLines: 2, overflow: TextOverflow.ellipsis),
              onTap: () => _open(h.documentId, h.documentTitle.isEmpty ? l.docUntitled : h.documentTitle),
            ),
        ],
      );
}
