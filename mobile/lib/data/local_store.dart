import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../core/fsrs.dart';
import '../core/hlc.dart';
import '../core/uuid_v7.dart';
import 'database.dart';

/// Wire description of one synced entity: which local columns travel in the push payload / pull data.
class SyncEntity {
  const SyncEntity(this.type, this.table, this.key, this.columns, {this.jsonColumns = const {}});

  final String type;
  final String table;
  final String key;
  final List<String> columns;
  final Set<String> jsonColumns;

  static const _timestampColumns = {'deleted_at', 'next_due_at', 'last_reviewed_at', 'updated_at'};

  static const document = SyncEntity('document', 'documents', 'id', ['title', 'doc_category', 'page_count', 'deleted_at']);
  static const page = SyncEntity('document_page', 'document_pages', 'id',
      ['document_id', 'page_index', 'r2_object_key', 'ocr_raw_text', 'ocr_blocks_json', 'deleted_at'],
      jsonColumns: {'ocr_blocks_json'});
  static const item = SyncEntity('knowledge_item', 'knowledge_items', 'id',
      ['page_id', 'document_id', 'item_type', 'prompt_text', 'answer_text', 'occlusion_masks_json', 'meta_json', 'deleted_at'],
      jsonColumns: {'occlusion_masks_json', 'meta_json'});
  static const schedule = SyncEntity('review_schedule', 'review_schedules', 'item_id', [
    'schedule_mode', 'fsrs_state', 'stability', 'difficulty', 'elapsed_days', 'scheduled_days', 'reps', 'lapses',
    'next_due_at', 'last_reviewed_at',
  ]);

  static const all = [document, page, item, schedule];

  static SyncEntity? byType(String type) {
    for (final e in all) {
      if (e.type == type) {
        return e;
      }
    }
    return null;
  }

  /// Local row -> push payload (JSON columns become objects, as the server stores jsonb).
  Map<String, Object?> toPayload(Map<String, Object?> row) => {
        for (final c in columns) c: jsonColumns.contains(c) && row[c] is String ? jsonDecode(row[c]! as String) : row[c],
      };

  /// Pull data -> local column values (JSON columns as text, instants normalized to [Ts]).
  Map<String, Object?> fromServer(Map<String, Object?> data) => {
        for (final c in [...columns, 'hlc_ts', 'updated_at'])
          c: jsonColumns.contains(c)
              ? (data[c] == null ? null : jsonEncode(data[c]))
              : _timestampColumns.contains(c)
                  ? Ts.normalize(data[c])
                  : data[c],
      };
}

/// One captured page ready to persist: [ocrBlocks] are already normalized `{t, b: [x, y, w, h]}` maps.
class ScannedPage {
  const ScannedPage({required this.localImagePath, required this.ocrRawText, required this.ocrBlocks});

  final String localImagePath;
  final String ocrRawText;
  final List<Map<String, Object?>> ocrBlocks;
}

class DocumentSummary {
  const DocumentSummary(this.id, this.title, this.pageCount);

  final String id;
  final String title;
  final int pageCount;
}

/// Normalized `[x, y, w, h]` in `[0, 1]` of the page image (spec 03 §2.3).
class NormRect {
  const NormRect(this.x, this.y, this.w, this.h);

  static NormRect? tryParse(Object? v) {
    if (v is! List || v.length != 4 || v.any((e) => e is! num)) {
      return null;
    }
    final n = v.cast<num>();
    return NormRect(n[0].toDouble(), n[1].toDouble(), n[2].toDouble(), n[3].toDouble());
  }

  final double x;
  final double y;
  final double w;
  final double h;

  bool contains(double px, double py) => px >= x && px <= x + w && py >= y && py <= y + h;

  List<double> toJson() => [x, y, w, h];

  @override
  bool operator ==(Object other) => other is NormRect && other.x == x && other.y == y && other.w == w && other.h == h;

  @override
  int get hashCode => Object.hash(x, y, w, h);

  @override
  String toString() => 'NormRect($x, $y, $w, $h)';
}

/// `occlusion_masks_json` contract: `{target_mask: [x,y,w,h], context_masks: [[x,y,w,h], ...]}`.
class OcclusionMasks {
  const OcclusionMasks(this.target, this.context);

  static OcclusionMasks? tryParse(String? json) {
    if (json == null) {
      return null;
    }
    final v = jsonDecode(json);
    final target = v is Map ? NormRect.tryParse(v['target_mask']) : null;
    if (target == null) {
      return null;
    }
    final ctx = (v as Map)['context_masks'];
    return OcclusionMasks(target, [
      if (ctx is List)
        for (final c in ctx) ?NormRect.tryParse(c),
    ]);
  }

  final NormRect target;
  final List<NormRect> context;

  Map<String, Object?> toJson() => {
        'target_mask': target.toJson(),
        'context_masks': [for (final c in context) c.toJson()],
      };
}

class DueCard {
  const DueCard({
    required this.itemId,
    required this.itemType,
    required this.schedule,
    this.promptText,
    this.answerText,
    this.masks,
    this.localImagePath,
  });

  final String itemId;
  final String itemType;
  final String? promptText;
  final String? answerText;
  final OcclusionMasks? masks;
  final String? localImagePath;
  final ReviewSchedule schedule;
}

class DeadlineAlert {
  const DeadlineAlert(
      {required this.itemId, required this.title, required this.nextDueAt, this.documentId, this.meta});

  final String itemId;
  final String? documentId;
  final String title;
  final Map<String, Object?>? meta;
  final DateTime nextDueAt;

  /// `meta_json.expiry_date` (calendar date, `yyyy-MM-dd`), if the alert came from a parsed receipt.
  DateTime? get expiryDate => DateTime.tryParse(meta?['expiry_date'] as String? ?? '');
}

class SearchHit {
  const SearchHit(this.documentId, this.documentTitle, this.pageId, this.pageIndex, this.snippet);

  final String documentId;
  final String documentTitle;
  final String pageId;
  final int pageIndex;
  final String snippet;
}

/// Diacritic/case folding shared by the SQL expression and the Dart side, so both match identically.
abstract final class SearchFold {
  static const Map<String, String> _map = {
    'ç': 'c', 'Ç': 'c', 'ğ': 'g', 'Ğ': 'g', 'ı': 'i', 'İ': 'i', 'I': 'i',
    'ö': 'o', 'Ö': 'o', 'ş': 's', 'Ş': 's', 'ü': 'u', 'Ü': 'u',
  };

  static String fold(String s) {
    final b = StringBuffer();
    for (final ch in s.split('')) {
      b.write(_map[ch] ?? ch);
    }
    return b.toString().toLowerCase();
  }

  /// `lower(replace(replace(col, 'ç', 'c'), ...))` — SQLite's lower() is ASCII-only, so fold first.
  static String sql(String column) {
    var e = column;
    _map.forEach((from, to) => e = "replace($e, '$from', '$to')");
    return 'lower($e)';
  }

  /// ~120 chars around the first match (folding keeps string length: every mapping is 1 char -> 1 char).
  static String snippet(String text, String query, {int radius = 60}) {
    final flat = text.replaceAll(RegExp(r'\s+'), ' ');
    final at = fold(flat).indexOf(fold(query));
    if (at < 0) {
      return flat.length <= radius * 2 ? flat : '${flat.substring(0, radius * 2)}…';
    }
    final start = (at - radius).clamp(0, flat.length);
    final end = (at + query.length + radius).clamp(0, flat.length);
    return '${start > 0 ? '…' : ''}${flat.substring(start, end)}${end < flat.length ? '…' : ''}';
  }
}

class PageRecord {
  const PageRecord(this.id, this.pageIndex, this.ocrRawText, this.localImagePath, [this.ocrBlocksJson]);

  final String id;
  final int pageIndex;
  final String ocrRawText;
  final String? localImagePath;
  final String? ocrBlocksJson;
}

class OutboxMutation {
  const OutboxMutation(this.mutationId, this.entityType, this.entityId, this.hlcTs, this.payload);

  final String mutationId;
  final String entityType;
  final String entityId;
  final String hlcTs;
  final Map<String, Object?> payload;

  Map<String, Object?> toJson() => {
        'mutation_id': mutationId,
        'entity_type': entityType,
        'entity_id': entityId,
        'hlc_ts': hlcTs,
        'payload': payload,
      };
}

/// Per-mutation server verdict (`POST /api/v1/sync/push`).
class PushOutcome {
  const PushOutcome(this.mutationId, this.status, this.error);

  final String mutationId;
  final String status;
  final String? error;
}

/// The only writer of the local database. Every user write is ONE SQLite transaction that updates the entity table(s)
/// AND upserts the entity's outbox row (spec 03 §1). Outbox rows are coalesced per entity: a newer local write
/// rewrites the not-yet-acknowledged row in place (fresh UUIDv7 mutation_id, original seq => parents stay first).
class LocalStore {
  LocalStore._(this._db, this._clock, this._ids, this._now);

  static const quotaErrorPrefix = 'quota.';
  static const _metaDeviceId = 'device_id';
  static const _metaHlcLast = 'hlc_last';
  static const _metaPullCursor = 'pull_cursor';

  final Database _db;
  final HybridLogicalClock _clock;
  final UuidV7 _ids;
  final DateTime Function() _now;
  final FsrsScheduler _fsrs = FsrsScheduler.standard;

  String get deviceId => _clock.deviceId;

  static Future<LocalStore> open(Database db, {DateTime Function()? clock, UuidV7? ids}) async {
    final now = clock ?? DateTime.now;
    var deviceId = await _readMeta(db, _metaDeviceId);
    if (deviceId == null) {
      deviceId = HlcTimestamp.newDeviceId();
      await _writeMeta(db, _metaDeviceId, deviceId);
    }
    final hlc = HybridLogicalClock(deviceId, clock: now);
    final last = HlcTimestamp.tryParse(await _readMeta(db, _metaHlcLast));
    if (last != null) {
      hlc.restore(last);
    }
    return LocalStore._(db, hlc, ids ?? UuidV7(clock: now), now);
  }

  // ------------------------------------------------------------------ user writes (atomic: entity + outbox)

  Future<String> createDocument({String title = '', String category = 'general'}) {
    final id = _ids.next();
    return _db.transaction((txn) async {
      await _write(txn, SyncEntity.document, id, {'title': title, 'doc_category': category, 'page_count': 0});
      return id;
    });
  }

  /// Adds a page and bumps the document's page_count in the same transaction (two outbox rows, one commit).
  Future<String> addPage(String documentId,
      {required int pageIndex, String ocrRawText = '', List<Object?>? ocrBlocks, String? localImagePath}) {
    final id = _ids.next();
    return _db.transaction((txn) async {
      await _write(txn, SyncEntity.page, id, {
        'document_id': documentId,
        'page_index': pageIndex,
        'ocr_raw_text': ocrRawText,
        'ocr_blocks_json': ocrBlocks == null ? null : jsonEncode(ocrBlocks),
        'local_image_path': localImagePath,
      });
      final count = Sqflite.firstIntValue(await txn.rawQuery(
          'SELECT count(*) FROM document_pages WHERE document_id = ? AND deleted_at IS NULL', [documentId]));
      await _write(txn, SyncEntity.document, documentId, {'page_count': count ?? 0}, mustExist: true);
      return id;
    });
  }

  /// A scanned document with all its pages in ONE transaction (document + N pages + outbox rows): a crash mid-way
  /// leaves nothing behind. Returns the document id.
  Future<String> createScannedDocument(String title, List<ScannedPage> pages, {String category = 'general'}) {
    final docId = _ids.next();
    return _db.transaction((txn) async {
      await _write(txn, SyncEntity.document, docId, {'title': title, 'doc_category': category, 'page_count': pages.length});
      for (var i = 0; i < pages.length; i++) {
        final p = pages[i];
        await _write(txn, SyncEntity.page, _ids.next(), {
          'document_id': docId,
          'page_index': i,
          'ocr_raw_text': p.ocrRawText,
          'ocr_blocks_json': jsonEncode(p.ocrBlocks),
          'local_image_path': p.localImagePath,
        });
      }
      return docId;
    });
  }

  /// Live documents, newest first (UUIDv7 ids are time-ordered, updated_at is the fixed-width UTC string).
  Future<List<DocumentSummary>> listDocuments() async => [
        for (final r in await _db.rawQuery('''
SELECT id, title, page_count, updated_at FROM documents WHERE deleted_at IS NULL ORDER BY updated_at DESC, id DESC'''))
          DocumentSummary(r['id']! as String, r['title']! as String, r['page_count']! as int),
      ];

  Future<List<PageRecord>> listPages(String documentId) async => [
        for (final r in await _db.rawQuery('''
SELECT id, page_index, ocr_raw_text, ocr_blocks_json, local_image_path FROM document_pages
 WHERE document_id = ? AND deleted_at IS NULL ORDER BY page_index''', [documentId]))
          PageRecord(r['id']! as String, r['page_index']! as int, r['ocr_raw_text']! as String,
              r['local_image_path'] as String?, r['ocr_blocks_json'] as String?),
      ];

  /// Image Occlusion (spec 03 §3): N masks on one page = N `occlusion_card` rows on the SAME page_id, each with its
  /// own target and the siblings as context, plus N new FSRS schedules — all in one transaction. No image copies.
  Future<List<String>> createOcclusionCards(String pageId, List<NormRect> masks) {
    if (masks.isEmpty) {
      throw ArgumentError.value(masks, 'masks', 'at least one mask is required');
    }
    return _db.transaction((txn) async {
      final page = await txn.query('document_pages',
          columns: ['document_id'], where: 'id = ? AND deleted_at IS NULL', whereArgs: [pageId]);
      if (page.isEmpty) {
        throw StateError('document_page $pageId does not exist');
      }
      final ids = <String>[];
      for (var i = 0; i < masks.length; i++) {
        final id = _ids.next();
        final payload = OcclusionMasks(masks[i], [for (var j = 0; j < masks.length; j++) if (j != i) masks[j]]);
        await _write(txn, SyncEntity.item, id, {
          'page_id': pageId,
          'document_id': page.single['document_id'],
          'item_type': 'occlusion_card',
          'occlusion_masks_json': jsonEncode(payload.toJson()),
        });
        await _write(txn, SyncEntity.schedule, id, _scheduleValues(ReviewSchedule.newCard(_now())));
        ids.add(id);
      }
      return ids;
    });
  }

  /// Card or alert + its schedule. `deadlineDueAt` != null => fixed_date schedule (bypasses FSRS).
  Future<String> createItem({
    required String itemType,
    String? pageId,
    String? documentId,
    String? promptText,
    String? answerText,
    Map<String, Object?>? occlusionMasks,
    Map<String, Object?>? meta,
    DateTime? deadlineDueAt,
  }) {
    final id = _ids.next();
    return _db.transaction((txn) async {
      await _write(txn, SyncEntity.item, id, {
        'page_id': pageId,
        'document_id': documentId,
        'item_type': itemType,
        'prompt_text': promptText,
        'answer_text': answerText,
        'occlusion_masks_json': occlusionMasks == null ? null : jsonEncode(occlusionMasks),
        'meta_json': meta == null ? null : jsonEncode(meta),
      });
      final schedule = deadlineDueAt == null ? ReviewSchedule.newCard(_now()) : ReviewSchedule.deadline(deadlineDueAt);
      await _write(txn, SyncEntity.schedule, id, _scheduleValues(schedule));
      return id;
    });
  }

  Future<ReviewSchedule> review(String itemId, Rating rating) => _updateSchedule(itemId, (s) => _fsrs.review(s, rating, _now()));

  Future<ReviewSchedule> snoozeDeadline(String itemId) =>
      _updateSchedule(itemId, (s) => DeadlineScheduler.snooze(s, _now()));

  /// Mark Done = schedule update + archive (synced soft delete of the item), atomically.
  Future<void> markDeadlineDone(String itemId) => _db.transaction((txn) async {
        final s = await _readSchedule(txn, itemId);
        await _write(txn, SyncEntity.schedule, itemId, _scheduleValues(DeadlineScheduler.markDone(s, _now())),
            mustExist: true);
        await _write(txn, SyncEntity.item, itemId, {'deleted_at': Ts.format(_now())}, mustExist: true);
      });

  /// Soft delete (tombstone) of a document, page or knowledge item.
  Future<void> softDelete(SyncEntity entity, String id) {
    if (!entity.columns.contains('deleted_at')) {
      throw ArgumentError.value(entity.type, 'entity', 'has no soft delete');
    }
    return _db.transaction((txn) => _write(txn, entity, id, {'deleted_at': Ts.format(_now())}, mustExist: true));
  }

  // ------------------------------------------------------------------ reads for UI

  /// Spaced-repetition cards due now (deadline alerts have their own list), oldest due first. Cards whose page or
  /// document was deleted are hidden.
  Future<List<DueCard>> dueCards({int limit = 200}) async => [
        for (final r in await _db.rawQuery('''
SELECT k.id, k.item_type, k.prompt_text, k.answer_text, k.occlusion_masks_json, p.local_image_path, r.*
  FROM review_schedules r
  JOIN knowledge_items k ON k.id = r.item_id
  LEFT JOIN document_pages p ON p.id = k.page_id
  LEFT JOIN documents d ON d.id = coalesce(k.document_id, p.document_id)
 WHERE k.deleted_at IS NULL AND p.deleted_at IS NULL AND d.deleted_at IS NULL
   AND k.item_type <> 'deadline_alert' AND r.schedule_mode = 'fsrs' AND r.next_due_at <= ?
 ORDER BY r.next_due_at, k.id
 LIMIT ?''', [Ts.format(_now()), limit]))
          DueCard(
            itemId: r['id']! as String,
            itemType: r['item_type']! as String,
            promptText: r['prompt_text'] as String?,
            answerText: r['answer_text'] as String?,
            masks: OcclusionMasks.tryParse(r['occlusion_masks_json'] as String?),
            localImagePath: r['local_image_path'] as String?,
            schedule: _scheduleFromRow(r),
          ),
      ];

  Future<int> dueCardCount() async => Sqflite.firstIntValue(await _db.rawQuery('''
SELECT count(*) FROM review_schedules r JOIN knowledge_items k ON k.id = r.item_id
  LEFT JOIN document_pages p ON p.id = k.page_id
  LEFT JOIN documents d ON d.id = coalesce(k.document_id, p.document_id)
 WHERE k.deleted_at IS NULL AND p.deleted_at IS NULL AND d.deleted_at IS NULL
   AND k.item_type <> 'deadline_alert' AND r.schedule_mode = 'fsrs' AND r.next_due_at <= ?''',
          [Ts.format(_now())])) ??
      0;

  /// Active deadline alerts, nearest first (overdue ones on top).
  Future<List<DeadlineAlert>> listDeadlines() async => [
        for (final r in await _db.rawQuery('''
SELECT k.id, k.document_id, k.prompt_text, k.meta_json, r.next_due_at
  FROM knowledge_items k JOIN review_schedules r ON r.item_id = k.id
 WHERE k.deleted_at IS NULL AND k.item_type = 'deadline_alert' AND r.schedule_mode = 'fixed_date'
 ORDER BY r.next_due_at, k.id'''))
          DeadlineAlert(
            itemId: r['id']! as String,
            documentId: r['document_id'] as String?,
            title: r['prompt_text'] as String? ?? '',
            meta: _decodeMap(r['meta_json'] as String?),
            nextDueAt: Ts.parse(r['next_due_at']! as String),
          ),
      ];

  /// Offline OCR search over live pages: Turkish letters folded to ASCII + lower() on BOTH sides, so "sirket" finds
  /// "ŞİRKET" and "Şirket". LIKE wildcards in the query are escaped.
  Future<List<SearchHit>> searchPages(String query, {int limit = 50}) async {
    final folded = SearchFold.fold(query.trim());
    if (folded.isEmpty) {
      return const [];
    }
    final pattern = '%${folded.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_')}%';
    return [
      for (final r in await _db.rawQuery('''
SELECT p.id, p.document_id, p.page_index, p.ocr_raw_text, d.title
  FROM document_pages p JOIN documents d ON d.id = p.document_id
 WHERE p.deleted_at IS NULL AND d.deleted_at IS NULL
   AND (${SearchFold.sql('p.ocr_raw_text')} LIKE ? ESCAPE '\\' OR ${SearchFold.sql('d.title')} LIKE ? ESCAPE '\\')
 ORDER BY d.updated_at DESC, p.page_index
 LIMIT ?''', [pattern, pattern, limit]))
        SearchHit(r['document_id']! as String, r['title']! as String, r['id']! as String, r['page_index']! as int,
            SearchFold.snippet(r['ocr_raw_text']! as String, query.trim())),
    ];
  }

  static Map<String, Object?>? _decodeMap(String? json) {
    if (json == null) {
      return null;
    }
    final v = jsonDecode(json);
    return v is Map ? v.cast<String, Object?>() : null;
  }

  Future<int> dueCount() async => Sqflite.firstIntValue(await _db.rawQuery('''
SELECT count(*) FROM review_schedules r JOIN knowledge_items k ON k.id = r.item_id
 WHERE k.deleted_at IS NULL AND r.next_due_at <= ?''', [Ts.format(_now())])) ?? 0;

  Future<int> pendingCount() async =>
      Sqflite.firstIntValue(await _db.rawQuery("SELECT count(*) FROM outbox_mutations WHERE status = 'pending'")) ?? 0;

  Future<int> blockedQuotaCount() async => Sqflite.firstIntValue(await _db.rawQuery(
      "SELECT count(*) FROM outbox_mutations WHERE status = 'blocked' AND last_error LIKE ?", ['$quotaErrorPrefix%'])) ?? 0;

  Future<ReviewSchedule> readSchedule(String itemId) => _readSchedule(_db, itemId);

  Future<Map<String, Object?>?> readRow(SyncEntity entity, String id) async {
    final rows = await _db.query(entity.table, where: '${entity.key} = ?', whereArgs: [id]);
    return rows.isEmpty ? null : rows.single;
  }

  // ------------------------------------------------------------------ outbox API for SyncWorker

  /// Oldest-first pending mutations. Schedules of quota-blocked items are held back: pushing them would fail the
  /// whole batch on the server's deferred FK (409 sync.missing_parent).
  Future<List<OutboxMutation>> nextPushBatch(int limit) async {
    final rows = await _db.rawQuery('''
SELECT mutation_id, entity_type, entity_id, hlc_ts, payload_json FROM outbox_mutations o
 WHERE o.status = 'pending'
   AND NOT (o.entity_type = 'review_schedule' AND EXISTS (
         SELECT 1 FROM outbox_mutations b
          WHERE b.status = 'blocked' AND b.entity_type = 'knowledge_item' AND b.entity_id = o.entity_id))
 ORDER BY o.seq
 LIMIT ?''', [limit]);
    return [
      for (final r in rows)
        OutboxMutation(r['mutation_id']! as String, r['entity_type']! as String, r['entity_id']! as String,
            r['hlc_ts']! as String, (jsonDecode(r['payload_json']! as String) as Map).cast<String, Object?>()),
    ];
  }

  /// applied/duplicate/stale => acknowledged (deleted); rejected => kept as `blocked` with the error
  /// (`quota.*` rows can be re-queued after an upgrade). Matching is by mutation_id: a row rewritten while the push
  /// was in flight has a new id and therefore survives.
  Future<void> applyPushOutcomes(List<PushOutcome> outcomes) => _db.transaction((txn) async {
        for (final o in outcomes) {
          switch (o.status) {
            case 'applied' || 'duplicate' || 'stale':
              await txn.delete('outbox_mutations', where: 'mutation_id = ?', whereArgs: [o.mutationId]);
            case 'rejected':
              await txn.update('outbox_mutations', {'status': 'blocked', 'last_error': o.error ?? 'rejected'},
                  where: 'mutation_id = ?', whereArgs: [o.mutationId]);
          }
        }
      });

  /// After an upgrade to Pro: quota-blocked rows go back to `pending` (same mutation_id: the server rolled back the
  /// dedup row of a rejected mutation). Returns the number of re-queued rows.
  Future<int> requeueBlockedQuotaMutations() => _db.rawUpdate(
      "UPDATE outbox_mutations SET status = 'pending', last_error = NULL WHERE status = 'blocked' AND last_error LIKE ?",
      ['$quotaErrorPrefix%']);

  // ------------------------------------------------------------------ pull API for SyncWorker

  Future<int> pullCursor() async => int.tryParse(await _readMeta(_db, _metaPullCursor) ?? '') ?? 0;

  /// Stores one pull page + the advanced cursor atomically (resumable after a crash).
  Future<void> stagePullPage(List<Map<String, Object?>> items, int nextAfterVersion) => _db.transaction((txn) async {
        final batch = txn.batch();
        for (final it in items) {
          batch.insert(
              'sync_inbox',
              {'version': it['version'], 'entity_type': it['entity_type'], 'data_json': jsonEncode(it['data'])},
              conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await batch.commit(noResult: true);
        await _writeMeta(txn, _metaPullCursor, '$nextAfterVersion');
      });

  /// Applies every staged row in commit order with HLC Last-Write-Wins (only strictly newer `hlc_ts` wins), merges the
  /// newest remote HLC into the local clock and clears the inbox — all in ONE transaction with deferred FKs.
  /// Returns the number of rows that changed local state.
  Future<int> applyInbox() => _db.transaction((txn) async {
        await txn.execute('PRAGMA defer_foreign_keys = ON');
        final rows = await txn.query('sync_inbox', orderBy: 'version');
        var changed = 0;
        HlcTimestamp? newest;
        for (final r in rows) {
          final entity = SyncEntity.byType(r['entity_type']! as String);
          if (entity == null) {
            continue;
          }
          final data = (jsonDecode(r['data_json']! as String) as Map).cast<String, Object?>();
          final id = data[entity.key];
          final hlc = HlcTimestamp.tryParse(data['hlc_ts'] as String?);
          if (id is! String || hlc == null) {
            continue;
          }
          if (newest == null || hlc > newest) {
            newest = hlc;
          }
          final values = entity.fromServer(data);
          final existing = await txn.query(entity.table, columns: ['hlc_ts'], where: '${entity.key} = ?', whereArgs: [id]);
          if (existing.isEmpty) {
            await txn.insert(entity.table, {entity.key: id, ...values});
            changed++;
          } else if (hlc.toString().compareTo(existing.single['hlc_ts']! as String) > 0) {
            await txn.update(entity.table, values, where: '${entity.key} = ?', whereArgs: [id]);
            changed++;
          }
        }
        await txn.delete('sync_inbox');
        if (newest != null) {
          try {
            await _writeMeta(txn, _metaHlcLast, _clock.receive(newest).toString());
          } on HlcClockDriftException {
            // The server rejects pushes > 1 h ahead, so this is a skewed local clock: keep applying, skip the merge.
          }
        }
        return changed;
      });

  // ------------------------------------------------------------------ internals

  Future<ReviewSchedule> _updateSchedule(String itemId, ReviewSchedule Function(ReviewSchedule) next) =>
      _db.transaction((txn) async {
        final updated = next(await _readSchedule(txn, itemId));
        await _write(txn, SyncEntity.schedule, itemId, _scheduleValues(updated), mustExist: true);
        return updated;
      });

  /// Upserts the entity row with a fresh HLC and coalesces its outbox row; persists the HLC high-water mark.
  /// [mustExist] = partial update of an existing row: a missing row throws and rolls the whole transaction back.
  Future<void> _write(Transaction txn, SyncEntity entity, String id, Map<String, Object?> values,
      {bool mustExist = false}) async {
    final hlc = _clock.now().toString();
    final now = Ts.format(_now());
    final row = {...values, 'hlc_ts': hlc, 'updated_at': now};
    final updated = await txn.update(entity.table, row, where: '${entity.key} = ?', whereArgs: [id]);
    if (updated == 0) {
      if (mustExist) {
        throw StateError('${entity.type} $id does not exist');
      }
      await txn.insert(entity.table, {entity.key: id, ...row});
    }
    final full = (await txn.query(entity.table, where: '${entity.key} = ?', whereArgs: [id])).single;
    final payload = jsonEncode(entity.toPayload(full));

    final mutationId = _ids.next(); // always a NEW id, also when rewriting a pending/blocked row
    final rewritten = await txn.rawUpdate('''
UPDATE outbox_mutations SET mutation_id = ?, hlc_ts = ?, payload_json = ?, status = 'pending', last_error = NULL
 WHERE entity_type = ? AND entity_id = ?''', [mutationId, hlc, payload, entity.type, id]);
    if (rewritten == 0) {
      await txn.insert('outbox_mutations', {
        'mutation_id': mutationId,
        'entity_type': entity.type,
        'entity_id': id,
        'hlc_ts': hlc,
        'payload_json': payload,
        'created_at': now,
      });
    }
    await _writeMeta(txn, _metaHlcLast, hlc);
  }

  static Map<String, Object?> _scheduleValues(ReviewSchedule s) => {
        'schedule_mode': s.mode.wire,
        'fsrs_state': s.state.value,
        'stability': s.stability,
        'difficulty': s.difficulty,
        'elapsed_days': s.elapsedDays,
        'scheduled_days': s.scheduledDays,
        'reps': s.reps,
        'lapses': s.lapses,
        'next_due_at': Ts.format(s.nextDueAt),
        'last_reviewed_at': s.lastReviewedAt == null ? null : Ts.format(s.lastReviewedAt!),
      };

  static Future<ReviewSchedule> _readSchedule(DatabaseExecutor db, String itemId) async {
    final rows = await db.query('review_schedules', where: 'item_id = ?', whereArgs: [itemId]);
    if (rows.isEmpty) {
      throw StateError('No schedule for item $itemId');
    }
    return _scheduleFromRow(rows.single);
  }

  static ReviewSchedule _scheduleFromRow(Map<String, Object?> r) {
    final last = r['last_reviewed_at'] as String?;
    return ReviewSchedule(
      mode: ScheduleMode.fromWire(r['schedule_mode']! as String),
      state: FsrsState.fromValue(r['fsrs_state']! as int),
      stability: (r['stability']! as num).toDouble(),
      difficulty: (r['difficulty']! as num).toDouble(),
      elapsedDays: r['elapsed_days']! as int,
      scheduledDays: r['scheduled_days']! as int,
      reps: r['reps']! as int,
      lapses: r['lapses']! as int,
      nextDueAt: Ts.parse(r['next_due_at']! as String),
      lastReviewedAt: last == null ? null : Ts.parse(last),
    );
  }

  static Future<String?> _readMeta(DatabaseExecutor db, String key) async {
    final rows = await db.query('sync_meta', columns: ['value'], where: 'key = ?', whereArgs: [key]);
    return rows.isEmpty ? null : rows.single['value'] as String?;
  }

  static Future<void> _writeMeta(DatabaseExecutor db, String key, String value) =>
      db.insert('sync_meta', {'key': key, 'value': value}, conflictAlgorithm: ConflictAlgorithm.replace);
}
