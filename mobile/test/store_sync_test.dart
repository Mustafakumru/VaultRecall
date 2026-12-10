import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaultrecall/core/fsrs.dart';
import 'package:vaultrecall/core/hlc.dart';
import 'package:vaultrecall/core/uuid_v7.dart';
import 'package:vaultrecall/data/database.dart';
import 'package:vaultrecall/data/local_store.dart';
import 'package:vaultrecall/sync/api_client.dart';
import 'package:vaultrecall/sync/sync_worker.dart';

final _now = DateTime.utc(2026, 12, 10, 9);
final _nowMs = _now.millisecondsSinceEpoch;

/// Minimal server double: push answers per entity_type via [pushStatus]; pull serves [pullPages] in order.
class _FakeSyncServer {
  final pushes = <List<Map<String, Object?>>>[];
  final pullCursors = <String>[];
  (String, String?) Function(Map<String, Object?> m) pushStatus = (_) => ('applied', null);
  List<Map<String, Object?>> pullPages = [
    {'items': <Object?>[], 'next_after_version': 0, 'has_more': false},
  ];
  int failPullAt = -1;

  Future<http.Response> handle(http.Request req) async {
    if (req.url.path == '/api/v1/sync/push') {
      expect(req.headers['content-encoding'], 'gzip');
      final body = jsonDecode(utf8.decode(gzip.decode(req.bodyBytes))) as Map;
      final ms = (body['mutations'] as List).cast<Map<String, Object?>>();
      expect(ms.length, lessThanOrEqualTo(SyncWorker.maxPushBatch));
      pushes.add(ms);
      return http.Response(
          jsonEncode({
            'results': [
              for (final m in ms)
                {'mutation_id': m['mutation_id'], 'status': pushStatus(m).$1, 'error': pushStatus(m).$2},
            ],
          }),
          200);
    }
    if (req.url.path == '/api/v1/sync/pull') {
      final i = pullCursors.length;
      pullCursors.add(req.url.queryParameters['after_version']!);
      if (i == failPullAt) {
        throw http.ClientException('connection reset');
      }
      return http.Response(jsonEncode(pullPages[i.clamp(0, pullPages.length - 1)]), 200);
    }
    return http.Response('', 404);
  }
}

void main() {
  sqfliteFfiInit();
  late Directory dir;
  late Database db;
  late LocalStore store;
  late _FakeSyncServer server;
  late SyncWorker worker;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('vr_store_');
    db = await LocalDatabase.open('${dir.path}/t.db', factory: databaseFactoryFfi);
    store = await LocalStore.open(db, clock: () => _now, ids: UuidV7(clock: () => _now));
    server = _FakeSyncServer();
    final api = ApiClient(
        baseUri: Uri.parse('https://api.test/'),
        tokens: MemoryTokenStore(const AuthSession(accessToken: 'a', refreshToken: 'r', userId: 'u')),
        client: MockClient(server.handle));
    worker = SyncWorker(store, api);
  });

  tearDown(() async {
    worker.dispose();
    await db.close();
    dir.deleteSync(recursive: true);
  });

  Future<List<Map<String, Object?>>> outbox() => db.query('outbox_mutations', orderBy: 'seq');

  test('WAL and foreign keys are on', () async {
    expect((await db.rawQuery('PRAGMA journal_mode')).single.values.single, 'wal');
    expect((await db.rawQuery('PRAGMA foreign_keys')).single.values.single, 1);
  });

  test('local writes update entity + outbox atomically; rewrites keep seq and get a new mutation_id', () async {
    final doc = await store.createDocument(title: 'Fatura', category: 'receipt');
    final firstMutation = (await outbox()).single['mutation_id'];
    final page = await store.addPage(doc, pageIndex: 0, ocrRawText: 'Toplam 120 TL', ocrBlocks: [
      {'t': 'Toplam', 'b': [0.1, 0.2, 0.3, 0.05]},
    ]);

    final rows = await outbox();
    expect(rows.map((r) => r['entity_type']), ['document', 'document_page']); // parent first (original seq kept)
    expect(rows.first['entity_id'], doc);
    expect(rows.first['mutation_id'], isNot(firstMutation));
    expect(UuidV7.isValid(rows.first['mutation_id'] as String?), isTrue);
    final docPayload = jsonDecode(rows.first['payload_json']! as String) as Map;
    expect(docPayload['page_count'], 1);
    final pagePayload = jsonDecode(rows.last['payload_json']! as String) as Map;
    expect(pagePayload['ocr_blocks_json'], isA<List<Object?>>()); // jsonb object, not a string
    expect(pagePayload.containsKey('local_image_path'), isFalse); // device-only column never leaves the phone
    expect((await store.readRow(SyncEntity.page, page))!['ocr_raw_text'], 'Toplam 120 TL');

    // HLCs strictly increase and are persisted as the high-water mark.
    expect((rows.last['hlc_ts']! as String).compareTo(rows.first['hlc_ts']! as String), isNot(0));
    final last = (await db.query('sync_meta', where: "key = 'hlc_last'")).single['value']! as String;
    expect(HlcTimestamp.tryParse(last), isNotNull);
  });

  test('a failing step rolls back the entity row AND its outbox row', () async {
    await expectLater(store.addPage(UuidV7().next(), pageIndex: 0), throwsStateError);
    expect(await db.query('document_pages'), isEmpty);
    expect(await outbox(), isEmpty);
  });

  test('FSRS review and deadline flows write schedule + outbox in one transaction', () async {
    final card = await store.createItem(itemType: 'text_card', promptText: 'Q', answerText: 'A');
    final s = await store.review(card, Rating.good);
    expect(s.stability, closeTo(3.173, 1e-4));
    final payload = jsonDecode((await outbox()).last['payload_json']! as String) as Map;
    expect(payload['fsrs_state'], FsrsState.review.value);
    expect(payload['next_due_at'], Ts.format(_now.add(const Duration(days: 3))));

    final alert = await store.createItem(itemType: 'deadline_alert', deadlineDueAt: _now);
    expect(await store.dueCount(), 1);
    expect((await store.snoozeDeadline(alert)).nextDueAt, _now.add(const Duration(days: 3)));
    await store.markDeadlineDone(alert);
    expect((await store.readRow(SyncEntity.item, alert))!['deleted_at'], isNotNull);
    expect(await store.dueCount(), 0);
  });

  test('push: applied/duplicate/stale leave the outbox, quota rejects stay blocked, requeue after upgrade', () async {
    final doc = await store.createDocument(title: 'Biyoloji');
    final page = await store.addPage(doc, pageIndex: 0);
    final card = await store.createItem(itemType: 'occlusion_card', pageId: page, occlusionMasks: {
      'target_mask': [0.1, 0.1, 0.2, 0.05],
      'context_masks': <Object?>[],
    });
    server.pushStatus = (m) => switch (m['entity_type']) {
          'document' => ('applied', null),
          'document_page' => ('duplicate', null),
          'knowledge_item' => ('rejected', 'quota.cards_exceeded'),
          _ => ('stale', null),
        };

    final report = await worker.run();

    expect(report.status, SyncStatus.ok);
    expect(report.blocked, 1);
    expect(server.pushes.single.map((m) => m['entity_type']),
        ['document', 'document_page', 'knowledge_item', 'review_schedule']);
    final rows = await outbox();
    expect(rows.single['entity_id'], card);
    expect(rows.single['status'], 'blocked');
    expect(await store.blockedQuotaCount(), 1);

    // A schedule of a quota-blocked item is held back (would 409 the batch on the server's deferred FK).
    await store.review(card, Rating.good);
    expect(await store.nextPushBatch(200), isEmpty);

    expect(await store.requeueBlockedQuotaMutations(), 1);
    expect((await store.nextPushBatch(200)).map((m) => m.entityType), ['knowledge_item', 'review_schedule']);
  });

  test('push splits into gzip batches of at most 200', () async {
    for (var i = 0; i < 450; i++) {
      await store.createDocument(title: 'd$i');
    }
    await worker.run();
    expect(server.pushes.map((b) => b.length), [200, 200, 50]);
    expect(await outbox(), isEmpty);
  });

  test('pull: child-before-parent pages apply with deferred FKs, HLC LWW, inbox cleared, clock merged', () async {
    final localWins = await store.createDocument(title: 'local newer');
    final remoteWins = await store.createDocument(title: 'local older');
    final parent = UuidV7().next();
    final child = UuidV7().next();
    final oldHlc = HlcTimestamp(_nowMs - 86400000, 0, 'remote01').toString();
    final newHlc = HlcTimestamp(_nowMs + 60000, 3, 'remote01').toString();
    Map<String, Object?> docData(String id, String title, String hlc) => {
          'id': id, 'title': title, 'doc_category': 'study', 'page_count': 1, 'hlc_ts': hlc,
          'updated_at': '2026-12-10T08:00:00.123456+00:00', 'deleted_at': null,
        };
    server.pullPages = [
      {
        'items': [
          {
            'entity_type': 'document_page', 'version': 7,
            'data': {
              'id': child, 'document_id': parent, 'page_index': 0, 'r2_object_key': null, 'ocr_raw_text': 'Fatvra',
              'ocr_blocks_json': [
                {'t': 'Fatvra', 'b': [0, 0, 1, 1]},
              ],
              'hlc_ts': oldHlc, 'updated_at': '2026-12-10T08:00:00+00:00', 'deleted_at': null,
            },
          },
          {'entity_type': 'document', 'version': 8, 'data': docData(localWins, 'remote stale', oldHlc)},
        ],
        'next_after_version': 8,
        'has_more': true,
      },
      {
        'items': [
          {'entity_type': 'document', 'version': 9, 'data': docData(parent, 'remote parent', oldHlc)},
          {'entity_type': 'document', 'version': 10, 'data': docData(remoteWins, 'remote newer', newHlc)},
        ],
        'next_after_version': 10,
        'has_more': false,
      },
    ];

    final report = await worker.run();

    expect(report.status, SyncStatus.ok);
    expect(server.pullCursors, ['0', '8']);
    expect((await store.readRow(SyncEntity.page, child))!['ocr_blocks_json'], isA<String>());
    expect((await store.readRow(SyncEntity.document, parent))!['title'], 'remote parent');
    expect((await store.readRow(SyncEntity.document, localWins))!['title'], 'local newer');
    final won = (await store.readRow(SyncEntity.document, remoteWins))!;
    expect(won['title'], 'remote newer');
    expect(won['updated_at'], '2026-12-10T08:00:00.123456Z');
    expect(await db.query('sync_inbox'), isEmpty);
    expect(await store.pullCursor(), 10);

    // The local clock is now causally after the newest remote HLC.
    await store.createDocument(title: 'after');
    final latest = (await outbox()).last['hlc_ts']! as String;
    expect(latest.compareTo(newHlc), greaterThan(0));
  });

  test('pull is resumable: staged pages survive a network failure and are applied on the next run', () async {
    final parent = UuidV7().next();
    final hlc = HlcTimestamp(_nowMs - 1000, 0, 'remote01').toString();
    server.pullPages = [
      {
        'items': [
          {
            'entity_type': 'document', 'version': 1,
            'data': {'id': parent, 'title': 't', 'doc_category': 'general', 'page_count': 0, 'hlc_ts': hlc,
              'updated_at': '2026-12-10T08:00:00+00:00', 'deleted_at': null},
          },
        ],
        'next_after_version': 1,
        'has_more': true,
      },
      {'items': <Object?>[], 'next_after_version': 1, 'has_more': false},
    ];
    server.failPullAt = 1;

    expect((await worker.run()).status, SyncStatus.offline);
    expect(await db.query('documents'), isEmpty); // nothing applied mid-way
    expect((await db.query('sync_inbox')).length, 1);
    expect(await store.pullCursor(), 1);

    server.failPullAt = -1;
    expect((await worker.run()).status, SyncStatus.ok);
    expect(server.pullCursors.last, '1');
    expect((await db.query('documents')).single['id'], parent);
    expect(await db.query('sync_inbox'), isEmpty);
  });
}
