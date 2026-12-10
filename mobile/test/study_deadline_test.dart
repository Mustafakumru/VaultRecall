import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaultrecall/capture/receipt_client.dart';
import 'package:vaultrecall/core/fsrs.dart';
import 'package:vaultrecall/data/local_store.dart';
import 'package:vaultrecall/l10n/gen/app_localizations.dart';
import 'package:vaultrecall/ui/deadlines_screen.dart';
import 'package:vaultrecall/ui/interval_format.dart';
import 'package:vaultrecall/ui/study_screen.dart';

import 'helpers.dart';

void main() {
  final t0 = DateTime.utc(2026, 12, 10, 9);
  late TestClock clock;
  late TestEnv env;
  LocalStore store() => env.store;

  Future<String> pageWithDoc({String title = 'Biyoloji', String text = ''}) async {
    final docId = await store().createScannedDocument(title, [
      ScannedPage(localImagePath: '/nope/p.webp', ocrRawText: text, ocrBlocks: const []),
    ]);
    return (await store().listPages(docId)).single.id;
  }

  group('store', () {
    setUp(() async {
      clock = TestClock(t0);
      env = await TestEnv.open(clock);
    });
    tearDown(() => env.close());

    test('createOcclusionCards: N masks -> N cards on the same page, target + siblings, one transaction', () async {
      final pageId = await pageWithDoc();
      final pending = await store().pendingCount();
      const a = NormRect(0.1, 0.1, 0.2, 0.05);
      const b = NormRect(0.5, 0.5, 0.3, 0.1);
      const c = NormRect(0.2, 0.8, 0.1, 0.1);

      final ids = await store().createOcclusionCards(pageId, const [a, b, c]);
      expect(ids, hasLength(3));
      expect(await store().pendingCount(), pending + 6); // 3 items + 3 schedules

      final row = await store().readRow(SyncEntity.item, ids[1]);
      expect(row!['page_id'], pageId);
      expect(row['item_type'], 'occlusion_card');
      expect(jsonDecode(row['occlusion_masks_json']! as String), {
        'target_mask': [0.5, 0.5, 0.3, 0.1],
        'context_masks': [
          [0.1, 0.1, 0.2, 0.05],
          [0.2, 0.8, 0.1, 0.1],
        ],
      });
      expect((await store().readSchedule(ids[0])).state, FsrsState.newCard);
    });

    test('createOcclusionCards rejects an empty list and an unknown page, writing nothing', () async {
      final pending = await store().pendingCount();
      expect(() => store().createOcclusionCards('missing', const []), throwsArgumentError);
      await expectLater(
          store().createOcclusionCards('missing', const [NormRect(0, 0, 0.5, 0.5)]), throwsA(isA<StateError>()));
      expect(await store().pendingCount(), pending);
    });

    test('dueCards: due FSRS cards only — no deadlines, no future cards, no deleted pages/documents', () async {
      final pageId = await pageWithDoc();
      final card = (await store().createOcclusionCards(pageId, const [NormRect(0.1, 0.1, 0.2, 0.2)])).single;
      await store().createItem(itemType: 'deadline_alert', deadlineDueAt: t0.subtract(const Duration(days: 1)));
      final otherPage = await pageWithDoc(title: 'Silinecek');
      await store().createOcclusionCards(otherPage, const [NormRect(0.1, 0.1, 0.2, 0.2)]);
      await store().softDelete(SyncEntity.page, otherPage);

      final due = await store().dueCards();
      expect(due.map((c) => c.itemId), [card]);
      expect(due.single.masks!.target, const NormRect(0.1, 0.1, 0.2, 0.2));
      expect(due.single.localImagePath, '/nope/p.webp');
      expect(await store().dueCardCount(), 1);
    });

    test('review(Good) on a new card schedules it out of the due queue; time brings it back', () async {
      final pageId = await pageWithDoc();
      final card = (await store().createOcclusionCards(pageId, const [NormRect(0.1, 0.1, 0.2, 0.2)])).single;
      final s = await store().review(card, Rating.good);
      expect(s.state, FsrsState.review);
      expect(s.nextDueAt.isAfter(t0), isTrue);
      expect(await store().dueCards(), isEmpty);
      clock.now = s.nextDueAt;
      expect((await store().dueCards()).single.itemId, card);
    });

    test('deadline: snooze = now + 3 days; mark done archives it out of the list', () async {
      final id = await store().createItem(
          itemType: 'deadline_alert',
          promptText: 'Laptop garanti',
          meta: {'expiry_date': '2027-01-15', 'alert_days_before': 15},
          deadlineDueAt: t0);
      final list = await store().listDeadlines();
      expect(list.single.title, 'Laptop garanti');
      expect(list.single.expiryDate, DateTime(2027, 1, 15));

      clock.now = t0.add(const Duration(hours: 2));
      final snoozed = await store().snoozeDeadline(id);
      expect(snoozed.nextDueAt, clock.now.add(const Duration(days: 3)));
      expect((await store().listDeadlines()).single.nextDueAt, snoozed.nextDueAt);

      await store().markDeadlineDone(id);
      expect(await store().listDeadlines(), isEmpty);
      expect((await store().readRow(SyncEntity.item, id))!['deleted_at'], isNotNull);
    });

    test('searchPages folds Turkish letters and case, escapes LIKE wildcards', () async {
      await pageWithDoc(title: 'Kira', text: 'ŞİRKET ünvanı: Çağdaş Öğretim A.Ş.\nTutar %18 KDV');
      await pageWithDoc(title: 'Diğer', text: 'unrelated text');
      expect((await store().searchPages('sirket')).single.documentTitle, 'Kira');
      expect((await store().searchPages('çağdaş öğretim')).single.snippet, contains('Çağdaş Öğretim'));
      expect((await store().searchPages('CAGDAS')), hasLength(1));
      expect((await store().searchPages('%18')), hasLength(1));
      expect((await store().searchPages('%')), hasLength(1)); // literal '%', not match-all
      expect((await store().searchPages('_')), isEmpty); // literal '_', not any-char
      expect(await store().searchPages('   '), isEmpty);
      expect((await store().searchPages('kira')).single.pageIndex, 0); // title matches too
    });
  });

  group('pure helpers', () {
    test('SearchFold.fold', () {
      expect(SearchFold.fold('IĞDIR Şişli ÇÖÜ'), 'igdir sisli cou');
    });

    test('formatInterval picks the right unit (tr + en)', () {
      final tr = lookupAppLocalizations(const Locale('tr'));
      final en = lookupAppLocalizations(const Locale('en'));
      expect(formatInterval(tr, const Duration(minutes: 5)), '5 dk');
      expect(formatInterval(tr, const Duration(seconds: 10)), '1 dk');
      expect(formatInterval(tr, const Duration(hours: 3)), '3 sa');
      expect(formatInterval(tr, const Duration(days: 3)), '3 gün');
      expect(formatInterval(en, const Duration(days: 1)), '1 day');
      expect(formatInterval(en, const Duration(days: 62)), '2 months');
      expect(formatInterval(en, const Duration(days: 400)), '1 year');
    });

    test('deadlineRemindAt: 09:00 local, N days before, never in the past', () {
      final now = DateTime(2026, 12, 10, 12);
      expect(deadlineRemindAt(DateTime(2027, 1, 15), 15, now), DateTime(2026, 12, 31, 9));
      expect(deadlineRemindAt(DateTime(2026, 12, 11), 3, now), now);
    });

    test('ReceiptSuggestion parses the snake_case server result', () {
      final s = ReceiptSuggestion.fromJson({
        'merchant': 'Teknosa',
        'total': {'value': 1250.5, 'currency': 'TRY'},
        'suggestion': {
          'kind': 'warranty_end',
          'deadline_date': '2028-03-01',
          'remind_on': '2028-02-15',
          'alert_days_before': 15,
          'derived': true,
        },
      });
      expect(s.merchant, 'Teknosa');
      expect(s.amount, 1250.5);
      expect(s.currency, 'TRY');
      expect(s.kind, 'warranty_end');
      expect(s.deadlineDate, DateTime(2028, 3, 1));
      expect(s.alertDaysBefore, 15);
      expect(ReceiptSuggestion.fromJson(const {}).deadlineDate, isNull);
    });
  });

  group('screens', () {
    testWidgets('StudyScreen: reveal shows 4 ratings with FSRS previews; rating empties the queue', (tester) async {
      clock = TestClock(t0);
      env = (await tester.runAsync(() => TestEnv.open(clock)))!;
      await tester.runAsync(() => env.store.createItem(itemType: 'text_card', promptText: 'ATP?', answerText: 'Enerji'));

      await tester.pumpWidget(localized(Scaffold(body: StudyScreen(services: env.services, clock: clock.call))));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pumpAndSettle();
      expect(find.text('ATP?'), findsOneWidget);
      expect(find.text('Enerji'), findsNothing);

      await tester.tap(find.byKey(const Key('study-reveal')));
      await tester.pumpAndSettle();
      expect(find.text('Enerji'), findsOneWidget);
      expect(find.text('5 min'), findsOneWidget); // Again = +5 min learning step
      expect(find.text('10 min'), findsOneWidget); // Hard = +10 min
      for (final r in Rating.values) {
        expect(find.byKey(Key('rate-${r.name}')), findsOneWidget);
      }

      await tester.tap(find.byKey(const Key('rate-good')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pumpAndSettle();
      expect(find.text('All done for now!'), findsOneWidget);
      final s = (await tester.runAsync(() => env.store.dueCardCount()))!;
      expect(s, 0);
      await tester.runAsync(env.close);
    });

    testWidgets('DeadlinesScreen: snooze and mark done', (tester) async {
      clock = TestClock(t0);
      env = (await tester.runAsync(() => TestEnv.open(clock)))!;
      final id = (await tester.runAsync(() => env.store.createItem(
          itemType: 'deadline_alert', promptText: 'Kira sözleşmesi', deadlineDueAt: t0.add(const Duration(days: 1)))))!;

      await tester.pumpWidget(localized(Scaffold(body: DeadlinesScreen(services: env.services, clock: clock.call))));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pumpAndSettle();
      expect(find.text('Kira sözleşmesi'), findsOneWidget);

      await tester.tap(find.byKey(Key('snooze-$id')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pumpAndSettle();
      final s = (await tester.runAsync(() => env.store.readSchedule(id)))!;
      expect(s.nextDueAt, t0.add(DeadlineScheduler.snoozeDuration));

      await tester.tap(find.byKey(Key('done-$id')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pumpAndSettle();
      expect(find.text('Kira sözleşmesi'), findsNothing);
      await tester.runAsync(env.close);
    });
  });
}
