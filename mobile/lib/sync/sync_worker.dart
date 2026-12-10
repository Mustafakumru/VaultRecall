import 'dart:async';
import 'dart:convert';
import 'dart:io' show gzip, SocketException;

import 'package:http/http.dart' as http;

import '../data/local_store.dart';
import 'api_client.dart';

enum SyncStatus { ok, offline, signedOut, failed }

class SyncReport {
  const SyncReport(this.status, {this.pushed = 0, this.blocked = 0, this.pulledChanged = 0, this.error});

  final SyncStatus status;
  final int pushed;
  final int blocked;
  final int pulledChanged;
  final String? error;
}

/// Outbox push (<= 200 mutations, gzip) then commit-ordered pull (spec 01 §4). Runs are single-flight; triggers
/// (foreground, reconnect, 3 s debounce after a local write) go through [requestSync].
class SyncWorker {
  SyncWorker(this._store, this._api, {this.debounce = const Duration(seconds: 3)});

  static const int maxPushBatch = 200;
  static const int pullLimit = 500;

  final LocalStore _store;
  final ApiClient _api;
  final Duration debounce;
  Timer? _timer;
  Future<SyncReport>? _running;

  /// Coalesces bursts of local writes into one run after [debounce].
  void requestSync() {
    _timer?.cancel();
    _timer = Timer(debounce, () => unawaited(run()));
  }

  void dispose() => _timer?.cancel();

  /// Concurrent callers share the in-flight run.
  Future<SyncReport> run() => _running ??= _run().whenComplete(() => _running = null);

  Future<SyncReport> _run() async {
    var pushed = 0;
    var blocked = 0;
    try {
      // ---------------------------------------------------------------- push
      String? previousHead;
      while (true) {
        final batch = await _store.nextPushBatch(maxPushBatch);
        // Guard: a batch whose head did not move made no progress (unknown status) -> stop instead of looping.
        if (batch.isEmpty || batch.first.mutationId == previousHead) {
          break;
        }
        previousHead = batch.first.mutationId;
        final body = gzip.encode(utf8.encode(jsonEncode({'mutations': [for (final m in batch) m.toJson()]})));
        final res = await _api.send('POST', '/api/v1/sync/push',
            body: body, headers: {'Content-Type': 'application/json', 'Content-Encoding': 'gzip'});
        final failure = _failure(res);
        if (failure != null) {
          return SyncReport(failure.$1, pushed: pushed, blocked: blocked, error: failure.$2);
        }
        final results = ((jsonDecode(res.body) as Map)['results'] as List).cast<Map<String, Object?>>();
        final outcomes = [
          for (final r in results) PushOutcome(r['mutation_id']! as String, r['status']! as String, r['error'] as String?),
        ];
        await _store.applyPushOutcomes(outcomes);
        pushed += outcomes.where((o) => o.status != 'rejected').length;
        blocked += outcomes.where((o) => o.status == 'rejected').length;
      }

      // ---------------------------------------------------------------- pull (stage pages, apply once complete)
      var cursor = await _store.pullCursor();
      while (true) {
        final res = await _api.send('GET', '/api/v1/sync/pull',
            query: {'after_version': '$cursor', 'limit': '$pullLimit'});
        final failure = _failure(res);
        if (failure != null) {
          return SyncReport(failure.$1, pushed: pushed, blocked: blocked, error: failure.$2);
        }
        final page = (jsonDecode(res.body) as Map).cast<String, Object?>();
        final items = (page['items']! as List).cast<Map<String, Object?>>();
        cursor = page['next_after_version']! as int;
        await _store.stagePullPage(items, cursor);
        if (page['has_more'] != true) {
          break;
        }
      }
      final changed = await _store.applyInbox();
      return SyncReport(SyncStatus.ok, pushed: pushed, blocked: blocked, pulledChanged: changed);
    } on SocketException catch (e) {
      return SyncReport(SyncStatus.offline, pushed: pushed, blocked: blocked, error: e.message);
    } on http.ClientException catch (e) {
      return SyncReport(SyncStatus.offline, pushed: pushed, blocked: blocked, error: e.message);
    } on ApiException catch (e) {
      return SyncReport(SyncStatus.failed, pushed: pushed, blocked: blocked, error: e.toString());
    }
  }

  /// 401 after the single refresh => signed out. Anything else non-200 (409 sync.missing_parent, 429, 5xx) leaves
  /// the outbox untouched for the next run.
  static (SyncStatus, String)? _failure(http.Response res) => switch (res.statusCode) {
        200 => null,
        401 => (SyncStatus.signedOut, 'unauthorized'),
        final code => (SyncStatus.failed, 'http_$code'),
      };
}
