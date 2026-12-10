import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaultrecall/core/fsrs.dart';
import 'package:vaultrecall/core/hlc.dart';
import 'package:vaultrecall/core/uuid_v7.dart';

void main() {
  group('UuidV7', () {
    test('layout: 48-bit ms, version 7, RFC variant', () {
      final t = DateTime.utc(2026, 12, 10, 8, 30);
      final id = UuidV7(clock: () => t).next();
      expect(UuidV7.isValid(id), isTrue);
      expect(id[14], '7');
      expect('89ab'.contains(id[19]), isTrue);
      expect(UuidV7.timestampOf(id), t);
    });

    test('strictly increasing in the same ms, across seq exhaustion and a backwards clock', () {
      var now = DateTime.utc(2026, 12, 10);
      final gen = UuidV7(clock: () => now, random: Random(1));
      final ids = <String>[for (var i = 0; i < 5000; i++) gen.next()]; // > 0xFFF per ms => borrows next ms
      now = now.subtract(const Duration(seconds: 5));
      ids.add(gen.next());
      for (var i = 1; i < ids.length; i++) {
        expect(ids[i].compareTo(ids[i - 1]), greaterThan(0), reason: 'index $i');
      }
      expect(ids.toSet().length, ids.length);
    });

    test('known vector matches C# byte layout', () {
      // ms = 0x01936f3a7c00, seq seeded 0, rand bytes all 0 => variant byte 0x80.
      final gen = UuidV7(clock: () => DateTime.fromMillisecondsSinceEpoch(0x01936f3a7c00, isUtc: true), random: _Zero());
      expect(gen.next(), '01936f3a-7c00-7000-8000-000000000000');
    });
  });

  group('HLC', () {
    test('format/parse round trip and fixed width ordering', () {
      final ts = HlcTimestamp(1765000000000, 0x2a, 'dev00001');
      expect(ts.toString(), '1765000000000-002a-dev00001');
      expect(ts.toString().length, HlcTimestamp.length);
      expect(HlcTimestamp.parse(ts.toString()), ts);
      expect(HlcTimestamp.tryParse('1765000000000-002A-dev00001'), isNull); // uppercase hex
      expect(HlcTimestamp.tryParse('1765000000000-002a-DEV00001'), isNull);
      final a = HlcTimestamp(5, 0xffff, 'aaaaaaaa');
      final b = HlcTimestamp(6, 0, 'aaaaaaaa');
      expect(a < b, isTrue);
      expect(a.toString().compareTo(b.toString()), lessThan(0));
    });

    test('now() is monotonic with a frozen or backwards clock; overflow borrows next ms', () {
      var now = DateTime.fromMillisecondsSinceEpoch(1000, isUtc: true);
      final clock = HybridLogicalClock('dev00001', clock: () => now);
      final first = clock.now();
      expect(first.toString(), '0000000001000-0000-dev00001');
      now = DateTime.fromMillisecondsSinceEpoch(500, isUtc: true);
      final second = clock.now();
      expect(second > first, isTrue);
      expect(second.counter, 1);

      clock.restore(HlcTimestamp(1000, 0xffff, 'dev00001'));
      final borrowed = clock.now();
      expect(borrowed.wallMs, 1001);
      expect(borrowed.counter, 0);
    });

    test('receive() merges remote causality and rejects excessive drift (C# parity)', () {
      final now = DateTime.fromMillisecondsSinceEpoch(10000, isUtc: true);
      final clock = HybridLogicalClock('dev00001', clock: () => now, maxDrift: const Duration(seconds: 60));
      clock.now(); // (10000, 0)
      final r = clock.receive(HlcTimestamp(10000, 7, 'remote01'));
      expect(r.wallMs, 10000);
      expect(r.counter, 8);
      final ahead = clock.receive(HlcTimestamp(15000, 3, 'remote01'));
      expect((ahead.wallMs, ahead.counter), (15000, 4));
      expect(() => clock.receive(HlcTimestamp(80000, 0, 'remote01')), throwsA(isA<HlcClockDriftException>()));
    });
  });

  // Reference values identical to tests/VaultRecall.Modules.Recall.Tests/FsrsSchedulerTests.cs.
  group('FSRS v5 (C# parity)', () {
    const tol = 1e-4;
    final t0 = DateTime.utc(2026, 12, 1, 9);
    final fsrs = FsrsScheduler.standard;
    ReviewSchedule fresh() => ReviewSchedule.newCard(t0);

    for (final (rating, s, d, minutes) in [(Rating.again, 0.40255, 7.1949, 5), (Rating.hard, 1.18385, 6.4883, 10)]) {
      test('new + ${rating.name} enters learning', () {
        final next = fsrs.review(fresh(), rating, t0);
        expect(next.stability, closeTo(s, tol));
        expect(next.difficulty, closeTo(d, tol));
        expect(next.state, FsrsState.learning);
        expect(next.nextDueAt, t0.add(Duration(minutes: minutes)));
        expect(next.scheduledDays, 0);
        expect(next.reps, 1);
      });
    }

    for (final (rating, s, d, days) in [(Rating.good, 3.173, 5.2824, 3), (Rating.easy, 15.69105, 3.2245, 16)]) {
      test('new + ${rating.name} graduates with day interval', () {
        final next = fsrs.review(fresh(), rating, t0);
        expect(next.stability, closeTo(s, tol));
        expect(next.difficulty, closeTo(d, tol));
        expect(next.state, FsrsState.review);
        expect(next.scheduledDays, days);
        expect(next.nextDueAt, t0.add(Duration(days: days)));
      });
    }

    for (final (rating, s, d) in [(Rating.hard, 4.9245, 6.0349), (Rating.good, 10.739, 5.2729), (Rating.easy, 25.7937, 4.5109)]) {
      test('review after 3 days + ${rating.name}', () {
        final card = fsrs.review(fresh(), Rating.good, t0);
        final next = fsrs.review(card, rating, t0.add(const Duration(days: 3)));
        expect(next.stability, closeTo(s, tol));
        expect(next.difficulty, closeTo(d, tol));
        expect(next.elapsedDays, 3);
        expect(next.state, FsrsState.review);
        expect(next.scheduledDays, max(1, s.round()));
      });
    }

    test('review + again is a lapse into relearning', () {
      final card = fsrs.review(fresh(), Rating.good, t0);
      final now = t0.add(const Duration(days: 3));
      final next = fsrs.review(card, Rating.again, now);
      expect(next.stability, closeTo(1.0556, tol));
      expect(next.difficulty, closeTo(6.7969, tol));
      expect(next.state, FsrsState.relearning);
      expect(next.lapses, 1);
      expect(next.nextDueAt, now.add(const Duration(minutes: 5)));
    });

    test('learning same-day good uses short-term stability and graduates', () {
      final learning = fsrs.review(fresh(), Rating.again, t0);
      final now = t0.add(const Duration(minutes: 6));
      final next = fsrs.review(learning, Rating.good, now);
      expect(next.stability, closeTo(0.5667, tol));
      expect(next.difficulty, closeTo(7.1766, tol));
      expect(next.state, FsrsState.review);
      expect(next.scheduledDays, 1);
      expect(next.nextDueAt, now.add(const Duration(days: 1)));
    });

    test('relearning stays relearning on again and hard', () {
      final lapsed = fsrs.review(fsrs.review(fresh(), Rating.good, t0), Rating.again, t0.add(const Duration(days: 3)));
      final later = t0.add(const Duration(days: 3, minutes: 5));
      expect(fsrs.review(lapsed, Rating.again, later).state, FsrsState.relearning);
      final hard = fsrs.review(lapsed, Rating.hard, later);
      expect(hard.state, FsrsState.relearning);
      expect(hard.nextDueAt, t0.add(const Duration(days: 3, minutes: 15)));
      expect(hard.lapses, 1);
    });

    test('retrievability and interval edges', () {
      expect(fsrs.retrievability(10, 10), closeTo(0.9, 1e-12));
      expect(fsrs.retrievability(0, 10), closeTo(1.0, 1e-12));
      expect(fsrs.nextIntervalDays(10.0), 10);
      expect(fsrs.nextIntervalDays(0.2), 1);
      expect(fsrs.nextIntervalDays(1e9), 36500);
    });

    test('difficulty stays clamped', () {
      var high = 10.0;
      var low = 1.0;
      for (var i = 0; i < 200; i++) {
        high = fsrs.nextDifficulty(high, Rating.again);
        low = fsrs.nextDifficulty(low, Rating.easy);
      }
      expect(high, inInclusiveRange(9.0, 10.0));
      expect(low, inInclusiveRange(1.0, 10.0));
    });

    test('deterministic', () {
      ReviewSchedule run() =>
          fsrs.review(fsrs.review(fresh(), Rating.good, t0), Rating.hard, t0.add(const Duration(days: 4)));
      expect(run(), run());
    });

    test('fixed_date bypasses FSRS: snooze +3d, mark done', () {
      final deadline = ReviewSchedule.deadline(t0.add(const Duration(days: 10)));
      expect(() => fsrs.review(deadline, Rating.good, t0), throwsStateError);
      final snoozed = DeadlineScheduler.snooze(deadline, t0.add(const Duration(days: 10)));
      expect(snoozed.nextDueAt, t0.add(const Duration(days: 13)));
      expect(snoozed.stability, 0);
      expect(snoozed.mode, ScheduleMode.fixedDate);
      final done = DeadlineScheduler.markDone(snoozed, t0.add(const Duration(days: 13)));
      expect(done.lastReviewedAt, t0.add(const Duration(days: 13)));
      expect(() => DeadlineScheduler.snooze(ReviewSchedule.newCard(t0), t0), throwsStateError);
    });
  });
}

class _Zero implements Random {
  @override
  int nextInt(int max) => 0;

  @override
  double nextDouble() => 0;

  @override
  bool nextBool() => false;
}
