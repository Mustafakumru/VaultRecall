namespace VaultRecall.Modules.Recall.Fsrs;

/// <summary>
/// Deterministic FSRS v5 scheduler. Pure and thread-safe; the mobile/web clients MUST implement the identical math
/// (same formulas, same rounding) because the server accepts client-computed schedules during sync.
/// <para>
/// Determinism rules: stability/difficulty are rounded to 4 decimals and intervals to whole days, both with
/// <see cref="MidpointRounding.AwayFromZero"/> (= JavaScript <c>Math.round</c> for positive values). No fuzz.
/// </para>
/// Formulas (w = weights, G = rating 1..4, t = elapsed days, D0 = initial difficulty):
/// <list type="bullet">
/// <item>S0(G) = w[G-1];  D0(G) = clamp(w4 − e^(w5·(G−1)) + 1, 1, 10)</item>
/// <item>R(t,S) = (1 + 19/81 · t/S)^−0.5</item>
/// <item>D' = clamp(w7·D0(4) + (1−w7)·(D − w6·(G−3)·(10−D)/9), 1, 10)</item>
/// <item>recall S' = S·(1 + e^w8·(11−D)·S^−w9·(e^(w10·(1−R)) − 1)·[G=2: w15]·[G=4: w16])</item>
/// <item>forget S' = min(w11·D^−w12·((S+1)^w13 − 1)·e^(w14·(1−R)), S / e^(w17·w18))</item>
/// <item>same-day (t = 0) S' = S·e^(w17·(G − 3 + w18))</item>
/// <item>interval I = clamp(round(S/F·(R_target^(1/−0.5) − 1)), 1, max) = max(1, round(S')) at R_target = 0.90</item>
/// </list>
/// Steps: Again → +5 min, Hard → +10 min (Learning/Relearning), Good/Easy → Review with a day interval.
/// A Review lapse (Again) increments lapses and moves to Relearning.
/// </summary>
public sealed class FsrsScheduler(FsrsParameters parameters)
{
    private const double Decay = -0.5;
    private const double Factor = 19.0 / 81.0; // 0.9^(1/Decay) − 1, so R(S, S) = 0.9
    private const double MinStability = 0.01;
    private const double MinDifficulty = 1.0;
    private const double MaxDifficulty = 10.0;
    private const int StateDecimals = 4;

    private readonly double[] _w = parameters.W;

    public FsrsScheduler()
        : this(FsrsParameters.Default)
    {
    }

    public static FsrsScheduler Default { get; } = new();

    public FsrsParameters Parameters { get; } = parameters;

    /// <summary>Applies one review. Throws for <see cref="ScheduleMode.FixedDate"/>: deadlines bypass FSRS.</summary>
    public ReviewSchedule Review(ReviewSchedule card, Rating rating, DateTimeOffset now)
    {
        ArgumentNullException.ThrowIfNull(card);
        if (card.Mode != ScheduleMode.Fsrs)
        {
            throw new InvalidOperationException("fixed_date schedules bypass FSRS; use DeadlineScheduler.Snooze/MarkDone.");
        }

        if (rating is < Rating.Again or > Rating.Easy)
        {
            throw new ArgumentOutOfRangeException(nameof(rating), rating, "Rating must be 1..4.");
        }

        var g = (int)rating;
        var elapsedDays = card.State == FsrsState.New ? 0 : ElapsedDays(card.LastReviewedAt, now);

        double stability;
        double difficulty;
        if (card.State == FsrsState.New)
        {
            stability = InitialStability(rating);
            difficulty = InitialDifficulty(rating);
        }
        else
        {
            difficulty = NextDifficulty(card.Difficulty, rating);
            if (elapsedDays == 0)
            {
                stability = ShortTermStability(card.Stability, rating);
            }
            else
            {
                var r = Retrievability(elapsedDays, card.Stability);
                stability = rating == Rating.Again
                    ? ForgetStability(card.Difficulty, card.Stability, r)
                    : RecallStability(card.Difficulty, card.Stability, r, rating);
            }
        }

        stability = Round(Math.Max(stability, MinStability));
        difficulty = Round(difficulty);

        var lapses = card.Lapses;
        FsrsState state;
        TimeSpan step;
        var intervalDays = 0;
        switch (card.State, g)
        {
            case (FsrsState.Review, 1):
                lapses++;
                state = FsrsState.Relearning;
                step = Parameters.AgainStep;
                break;
            case (_, 1):
                state = card.State == FsrsState.Relearning ? FsrsState.Relearning : FsrsState.Learning;
                step = Parameters.AgainStep;
                break;
            case (not FsrsState.Review, 2):
                state = card.State == FsrsState.Relearning ? FsrsState.Relearning : FsrsState.Learning;
                step = Parameters.HardStep;
                break;
            default: // Good/Easy anywhere, or Hard while already in Review
                state = FsrsState.Review;
                intervalDays = NextIntervalDays(stability);
                step = TimeSpan.FromDays(intervalDays);
                break;
        }

        return card with
        {
            State = state,
            Stability = stability,
            Difficulty = difficulty,
            ElapsedDays = elapsedDays,
            ScheduledDays = intervalDays,
            Reps = card.Reps + 1,
            Lapses = lapses,
            NextDueAt = now + step,
            LastReviewedAt = now,
        };
    }

    public double Retrievability(double elapsedDays, double stability) =>
        Math.Pow(1.0 + (Factor * Math.Max(elapsedDays, 0) / Math.Max(stability, MinStability)), Decay);

    public int NextIntervalDays(double stability)
    {
        var raw = stability / Factor * (Math.Pow(Parameters.DesiredRetention, 1.0 / Decay) - 1.0);
        var days = Math.Round(raw, MidpointRounding.AwayFromZero);
        return (int)Math.Clamp(days, 1, Parameters.MaximumIntervalDays);
    }

    public double InitialStability(Rating rating) => Math.Max(_w[(int)rating - 1], MinStability);

    public double InitialDifficulty(Rating rating) => ClampDifficulty(RawInitialDifficulty((int)rating));

    public double NextDifficulty(double difficulty, Rating rating)
    {
        var delta = -_w[6] * ((int)rating - 3);
        var damped = difficulty + (delta * (MaxDifficulty - difficulty) / 9.0);
        return ClampDifficulty((_w[7] * RawInitialDifficulty(4)) + ((1.0 - _w[7]) * damped));
    }

    public double RecallStability(double difficulty, double stability, double retrievability, Rating rating)
    {
        var hardPenalty = rating == Rating.Hard ? _w[15] : 1.0;
        var easyBonus = rating == Rating.Easy ? _w[16] : 1.0;
        return stability * (1.0 + (Math.Exp(_w[8])
                                    * (11.0 - difficulty)
                                    * Math.Pow(stability, -_w[9])
                                    * (Math.Exp((1.0 - retrievability) * _w[10]) - 1.0)
                                    * hardPenalty
                                    * easyBonus));
    }

    public double ForgetStability(double difficulty, double stability, double retrievability)
    {
        var longTerm = _w[11]
                       * Math.Pow(difficulty, -_w[12])
                       * (Math.Pow(stability + 1.0, _w[13]) - 1.0)
                       * Math.Exp((1.0 - retrievability) * _w[14]);
        return Math.Min(longTerm, stability / Math.Exp(_w[17] * _w[18]));
    }

    public double ShortTermStability(double stability, Rating rating) =>
        stability * Math.Exp(_w[17] * ((int)rating - 3 + _w[18]));

    private double RawInitialDifficulty(int g) => _w[4] - Math.Exp(_w[5] * (g - 1)) + 1.0;

    private static double ClampDifficulty(double d) => Math.Clamp(d, MinDifficulty, MaxDifficulty);

    private static double Round(double v) => Math.Round(v, StateDecimals, MidpointRounding.AwayFromZero);

    private static int ElapsedDays(DateTimeOffset? lastReviewedAt, DateTimeOffset now) =>
        lastReviewedAt is { } last && now > last ? (int)Math.Floor((now - last).TotalDays) : 0;
}

/// <summary>
/// Fixed-date deadline/warranty alerts (<c>schedule_mode = 'fixed_date'</c>): no FSRS math, only two user actions.
/// </summary>
public static class DeadlineScheduler
{
    public static readonly TimeSpan SnoozeDuration = TimeSpan.FromDays(3);

    /// <summary>Snooze: due again 3 days from now.</summary>
    public static ReviewSchedule Snooze(ReviewSchedule schedule, DateTimeOffset now)
    {
        EnsureFixedDate(schedule);
        return schedule with { NextDueAt = now + SnoozeDuration, LastReviewedAt = now, Reps = schedule.Reps + 1 };
    }

    /// <summary>
    /// Mark Done: records completion; the caller archives the alert by setting <c>knowledge_items.deleted_at = now</c>
    /// (a synced soft delete), which also removes it from every device's due list.
    /// </summary>
    public static ReviewSchedule MarkDone(ReviewSchedule schedule, DateTimeOffset now)
    {
        EnsureFixedDate(schedule);
        return schedule with { LastReviewedAt = now, Reps = schedule.Reps + 1 };
    }

    private static void EnsureFixedDate(ReviewSchedule schedule)
    {
        ArgumentNullException.ThrowIfNull(schedule);
        if (schedule.Mode != ScheduleMode.FixedDate)
        {
            throw new InvalidOperationException("Snooze/MarkDone apply only to fixed_date schedules.");
        }
    }
}
