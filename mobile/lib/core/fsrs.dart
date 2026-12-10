import 'dart:math' as math;

/// Wire values (`review_schedules` + review ratings) shared with the C# backend.
enum Rating {
  again(1),
  hard(2),
  good(3),
  easy(4);

  const Rating(this.value);
  final int value;
}

enum FsrsState {
  newCard(0),
  learning(1),
  review(2),
  relearning(3);

  const FsrsState(this.value);
  final int value;

  static FsrsState fromValue(int v) => values.firstWhere((s) => s.value == v, orElse: () => throw RangeError.value(v));
}

enum ScheduleMode {
  fsrs('fsrs'),
  fixedDate('fixed_date');

  const ScheduleMode(this.wire);
  final String wire;

  static ScheduleMode fromWire(String w) => values.firstWhere((m) => m.wire == w, orElse: () => throw ArgumentError(w));
}

/// Immutable snapshot of one `review_schedules` row (mirrors C# `ReviewSchedule`).
class ReviewSchedule {
  const ReviewSchedule({
    required this.mode,
    required this.state,
    required this.stability,
    required this.difficulty,
    required this.elapsedDays,
    required this.scheduledDays,
    required this.reps,
    required this.lapses,
    required this.nextDueAt,
    this.lastReviewedAt,
  });

  factory ReviewSchedule.newCard(DateTime now) => ReviewSchedule(
      mode: ScheduleMode.fsrs, state: FsrsState.newCard, stability: 0, difficulty: 0, elapsedDays: 0,
      scheduledDays: 0, reps: 0, lapses: 0, nextDueAt: now.toUtc());

  factory ReviewSchedule.deadline(DateTime dueAt) => ReviewSchedule(
      mode: ScheduleMode.fixedDate, state: FsrsState.newCard, stability: 0, difficulty: 0, elapsedDays: 0,
      scheduledDays: 0, reps: 0, lapses: 0, nextDueAt: dueAt.toUtc());

  final ScheduleMode mode;
  final FsrsState state;
  final double stability;
  final double difficulty;
  final int elapsedDays;
  final int scheduledDays;
  final int reps;
  final int lapses;
  final DateTime nextDueAt;
  final DateTime? lastReviewedAt;

  ReviewSchedule copyWith({
    FsrsState? state,
    double? stability,
    double? difficulty,
    int? elapsedDays,
    int? scheduledDays,
    int? reps,
    int? lapses,
    DateTime? nextDueAt,
    DateTime? lastReviewedAt,
  }) =>
      ReviewSchedule(
        mode: mode,
        state: state ?? this.state,
        stability: stability ?? this.stability,
        difficulty: difficulty ?? this.difficulty,
        elapsedDays: elapsedDays ?? this.elapsedDays,
        scheduledDays: scheduledDays ?? this.scheduledDays,
        reps: reps ?? this.reps,
        lapses: lapses ?? this.lapses,
        nextDueAt: nextDueAt ?? this.nextDueAt,
        lastReviewedAt: lastReviewedAt ?? this.lastReviewedAt,
      );

  @override
  bool operator ==(Object other) =>
      other is ReviewSchedule &&
      other.mode == mode &&
      other.state == state &&
      other.stability == stability &&
      other.difficulty == difficulty &&
      other.elapsedDays == elapsedDays &&
      other.scheduledDays == scheduledDays &&
      other.reps == reps &&
      other.lapses == lapses &&
      other.nextDueAt == nextDueAt &&
      other.lastReviewedAt == lastReviewedAt;

  @override
  int get hashCode => Object.hash(
      mode, state, stability, difficulty, elapsedDays, scheduledDays, reps, lapses, nextDueAt, lastReviewedAt);
}

class FsrsParameters {
  FsrsParameters(
    List<double> weights, {
    this.desiredRetention = 0.90,
    this.maximumIntervalDays = 36500,
    this.againStep = const Duration(minutes: 5),
    this.hardStep = const Duration(minutes: 10),
  }) : w = List.unmodifiable(weights) {
    if (weights.length != weightCount) {
      throw ArgumentError('FSRS v5 needs exactly $weightCount weights.');
    }
    if (desiredRetention <= 0 || desiredRetention >= 1) {
      throw RangeError.value(desiredRetention, 'desiredRetention');
    }
    if (maximumIntervalDays < 1) {
      throw RangeError.value(maximumIntervalDays, 'maximumIntervalDays');
    }
  }

  static const int weightCount = 19;

  /// Spec 03 §4 default weights (identical to C# `FsrsParameters.Default`).
  static final FsrsParameters defaults = FsrsParameters(const [
    0.40255, 1.18385, 3.173, 15.69105, 7.1949, 0.5345, 1.4604, 0.0046, 1.54575, 0.1192, //
    1.01925, 1.9395, 0.11, 0.29605, 2.2698, 0.2315, 2.9898, 0.51655, 0.6621,
  ]);

  final List<double> w;
  final double desiredRetention;
  final int maximumIntervalDays;
  final Duration againStep;
  final Duration hardStep;
}

/// Deterministic FSRS v5, a line-by-line port of C# `FsrsScheduler` (same formulas, same order of operations, same
/// rounding: 4 decimals / whole days, half away from zero — Dart `round()` semantics). No fuzz.
class FsrsScheduler {
  FsrsScheduler([FsrsParameters? parameters]) : parameters = parameters ?? FsrsParameters.defaults;

  static final FsrsScheduler standard = FsrsScheduler();

  static const double _decay = -0.5;
  static const double _factor = 19.0 / 81.0;
  static const double _minStability = 0.01;
  static const double _minDifficulty = 1.0;
  static const double _maxDifficulty = 10.0;

  final FsrsParameters parameters;

  List<double> get _w => parameters.w;

  ReviewSchedule review(ReviewSchedule card, Rating rating, DateTime now) {
    if (card.mode != ScheduleMode.fsrs) {
      throw StateError('fixed_date schedules bypass FSRS; use DeadlineScheduler.snooze/markDone.');
    }
    now = now.toUtc();
    final g = rating.value;
    final elapsedDays = card.state == FsrsState.newCard ? 0 : _elapsedDays(card.lastReviewedAt, now);

    double stability;
    double difficulty;
    if (card.state == FsrsState.newCard) {
      stability = initialStability(rating);
      difficulty = initialDifficulty(rating);
    } else {
      difficulty = nextDifficulty(card.difficulty, rating);
      if (elapsedDays == 0) {
        stability = shortTermStability(card.stability, rating);
      } else {
        final r = retrievability(elapsedDays.toDouble(), card.stability);
        stability = rating == Rating.again
            ? forgetStability(card.difficulty, card.stability, r)
            : recallStability(card.difficulty, card.stability, r, rating);
      }
    }

    stability = _round4(math.max(stability, _minStability));
    difficulty = _round4(difficulty);

    var lapses = card.lapses;
    FsrsState state;
    Duration step;
    var intervalDays = 0;
    if (card.state == FsrsState.review && g == 1) {
      lapses++;
      state = FsrsState.relearning;
      step = parameters.againStep;
    } else if (g == 1) {
      state = card.state == FsrsState.relearning ? FsrsState.relearning : FsrsState.learning;
      step = parameters.againStep;
    } else if (card.state != FsrsState.review && g == 2) {
      state = card.state == FsrsState.relearning ? FsrsState.relearning : FsrsState.learning;
      step = parameters.hardStep;
    } else {
      state = FsrsState.review;
      intervalDays = nextIntervalDays(stability);
      step = Duration(days: intervalDays);
    }

    return card.copyWith(
      state: state,
      stability: stability,
      difficulty: difficulty,
      elapsedDays: elapsedDays,
      scheduledDays: intervalDays,
      reps: card.reps + 1,
      lapses: lapses,
      nextDueAt: now.add(step),
      lastReviewedAt: now,
    );
  }

  double retrievability(double elapsedDays, double stability) =>
      math.pow(1.0 + (_factor * math.max(elapsedDays, 0) / math.max(stability, _minStability)), _decay).toDouble();

  int nextIntervalDays(double stability) {
    final raw = stability / _factor * (math.pow(parameters.desiredRetention, 1.0 / _decay) - 1.0);
    final days = raw.round(); // half away from zero == C# MidpointRounding.AwayFromZero
    return days.clamp(1, parameters.maximumIntervalDays);
  }

  double initialStability(Rating rating) => math.max(_w[rating.value - 1], _minStability);

  double initialDifficulty(Rating rating) => _clampDifficulty(_rawInitialDifficulty(rating.value));

  double nextDifficulty(double difficulty, Rating rating) {
    final delta = -_w[6] * (rating.value - 3);
    final damped = difficulty + (delta * (_maxDifficulty - difficulty) / 9.0);
    return _clampDifficulty((_w[7] * _rawInitialDifficulty(4)) + ((1.0 - _w[7]) * damped));
  }

  double recallStability(double difficulty, double stability, double retrievability, Rating rating) {
    final hardPenalty = rating == Rating.hard ? _w[15] : 1.0;
    final easyBonus = rating == Rating.easy ? _w[16] : 1.0;
    return stability *
        (1.0 +
            (math.exp(_w[8]) *
                (11.0 - difficulty) *
                math.pow(stability, -_w[9]) *
                (math.exp((1.0 - retrievability) * _w[10]) - 1.0) *
                hardPenalty *
                easyBonus));
  }

  double forgetStability(double difficulty, double stability, double retrievability) {
    final longTerm = _w[11] *
        math.pow(difficulty, -_w[12]) *
        (math.pow(stability + 1.0, _w[13]) - 1.0) *
        math.exp((1.0 - retrievability) * _w[14]);
    return math.min(longTerm, stability / math.exp(_w[17] * _w[18]));
  }

  double shortTermStability(double stability, Rating rating) =>
      stability * math.exp(_w[17] * (rating.value - 3 + _w[18]));

  double _rawInitialDifficulty(int g) => _w[4] - math.exp(_w[5] * (g - 1)) + 1.0;

  static double _clampDifficulty(double d) => d.clamp(_minDifficulty, _maxDifficulty);

  /// C# Math.Round(v, 4, AwayFromZero) == scale, round half away from zero, unscale.
  static double _round4(double v) => (v * 10000).round() / 10000;

  static int _elapsedDays(DateTime? lastReviewedAt, DateTime now) {
    if (lastReviewedAt == null || !now.isAfter(lastReviewedAt)) {
      return 0;
    }
    return now.difference(lastReviewedAt).inMicroseconds ~/ Duration.microsecondsPerDay;
  }
}

/// Fixed-date deadline/warranty alerts: no FSRS math (mirrors C# `DeadlineScheduler`).
abstract final class DeadlineScheduler {
  static const Duration snoozeDuration = Duration(days: 3);

  static ReviewSchedule snooze(ReviewSchedule s, DateTime now) {
    _ensureFixedDate(s);
    now = now.toUtc();
    return s.copyWith(nextDueAt: now.add(snoozeDuration), lastReviewedAt: now, reps: s.reps + 1);
  }

  /// The caller archives the alert with a synced soft delete of the knowledge item.
  static ReviewSchedule markDone(ReviewSchedule s, DateTime now) {
    _ensureFixedDate(s);
    return s.copyWith(lastReviewedAt: now.toUtc(), reps: s.reps + 1);
  }

  static void _ensureFixedDate(ReviewSchedule s) {
    if (s.mode != ScheduleMode.fixedDate) {
      throw StateError('Snooze/MarkDone apply only to fixed_date schedules.');
    }
  }
}
