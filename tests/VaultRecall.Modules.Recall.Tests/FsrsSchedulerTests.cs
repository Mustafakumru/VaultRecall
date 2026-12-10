using VaultRecall.Modules.Recall.Fsrs;
using Xunit;

namespace VaultRecall.Modules.Recall.Tests;

/// <summary>
/// Reference values were computed by an independent Python implementation of the documented FSRS v5 formulas
/// (spec 03 §4 weights), rounded to 4 decimals. Clients must reproduce these exact numbers.
/// </summary>
public sealed class FsrsSchedulerTests
{
    private const double Tol = 1e-4;
    private static readonly DateTimeOffset T0 = new(2026, 12, 1, 9, 0, 0, TimeSpan.Zero);
    private readonly FsrsScheduler _fsrs = FsrsScheduler.Default;

    [Theory]
    [InlineData(Rating.Again, 0.40255, 7.1949, FsrsState.Learning, 5)]
    [InlineData(Rating.Hard, 1.18385, 6.4883, FsrsState.Learning, 10)]
    public void NewCard_AgainHard_EnterLearningSteps(Rating rating, double s, double d, FsrsState state, int minutes)
    {
        var next = _fsrs.Review(ReviewSchedule.NewCard(T0), rating, T0);

        Assert.Equal(s, next.Stability, Tol);
        Assert.Equal(d, next.Difficulty, Tol);
        Assert.Equal(state, next.State);
        Assert.Equal(T0.AddMinutes(minutes), next.NextDueAt);
        Assert.Equal(0, next.ScheduledDays);
        Assert.Equal(1, next.Reps);
    }

    [Theory]
    [InlineData(Rating.Good, 3.173, 5.2824, 3)]
    [InlineData(Rating.Easy, 15.69105, 3.2245, 16)]
    public void NewCard_GoodEasy_GraduateWithDayInterval(Rating rating, double s, double d, int days)
    {
        var next = _fsrs.Review(ReviewSchedule.NewCard(T0), rating, T0);

        Assert.Equal(s, next.Stability, Tol);
        Assert.Equal(d, next.Difficulty, Tol);
        Assert.Equal(FsrsState.Review, next.State);
        Assert.Equal(days, next.ScheduledDays);
        Assert.Equal(T0.AddDays(days), next.NextDueAt);
    }

    [Theory]
    [InlineData(Rating.Hard, 4.9245, 6.0349)]
    [InlineData(Rating.Good, 10.739, 5.2729)]
    [InlineData(Rating.Easy, 25.7937, 4.5109)]
    public void Review_AfterThreeDays_MatchesReference(Rating rating, double s, double d)
    {
        var card = _fsrs.Review(ReviewSchedule.NewCard(T0), Rating.Good, T0); // S=3.173, D=5.2824, due +3d
        var now = T0.AddDays(3);

        var next = _fsrs.Review(card, rating, now);

        Assert.Equal(s, next.Stability, Tol);
        Assert.Equal(d, next.Difficulty, Tol);
        Assert.Equal(3, next.ElapsedDays);
        Assert.Equal(FsrsState.Review, next.State);
        Assert.Equal(Math.Max(1, (int)Math.Round(s, MidpointRounding.AwayFromZero)), next.ScheduledDays);
    }

    [Fact]
    public void Review_Again_IsLapseIntoRelearning()
    {
        var card = _fsrs.Review(ReviewSchedule.NewCard(T0), Rating.Good, T0);

        var next = _fsrs.Review(card, Rating.Again, T0.AddDays(3));

        Assert.Equal(1.0556, next.Stability, Tol); // long-term forget value; below the S/e^(w17·w18) cap of 2.2539
        Assert.Equal(6.7969, next.Difficulty, Tol);
        Assert.Equal(FsrsState.Relearning, next.State);
        Assert.Equal(1, next.Lapses);
        Assert.Equal(T0.AddDays(3).AddMinutes(5), next.NextDueAt);
    }

    [Fact]
    public void Learning_SameDayGood_UsesShortTermStabilityAndGraduates()
    {
        var learning = _fsrs.Review(ReviewSchedule.NewCard(T0), Rating.Again, T0);
        var now = T0.AddMinutes(6);

        var next = _fsrs.Review(learning, Rating.Good, now);

        Assert.Equal(0.5667, next.Stability, Tol);
        Assert.Equal(7.1766, next.Difficulty, Tol);
        Assert.Equal(FsrsState.Review, next.State);
        Assert.Equal(1, next.ScheduledDays);
        Assert.Equal(now.AddDays(1), next.NextDueAt);
    }

    [Fact]
    public void Relearning_StaysRelearningOnAgainAndHard()
    {
        var lapsed = _fsrs.Review(_fsrs.Review(ReviewSchedule.NewCard(T0), Rating.Good, T0), Rating.Again, T0.AddDays(3));

        Assert.Equal(FsrsState.Relearning, _fsrs.Review(lapsed, Rating.Again, T0.AddDays(3).AddMinutes(5)).State);
        var hard = _fsrs.Review(lapsed, Rating.Hard, T0.AddDays(3).AddMinutes(5));
        Assert.Equal(FsrsState.Relearning, hard.State);
        Assert.Equal(T0.AddDays(3).AddMinutes(15), hard.NextDueAt);
        Assert.Equal(1, hard.Lapses);
    }

    [Fact]
    public void Retrievability_EqualsTargetAtStability()
    {
        Assert.Equal(0.9, _fsrs.Retrievability(10, 10), 12);
        Assert.Equal(1.0, _fsrs.Retrievability(0, 10), 12);
        Assert.Equal(10, _fsrs.NextIntervalDays(10.0));
        Assert.Equal(1, _fsrs.NextIntervalDays(0.2));
        Assert.Equal(36_500, _fsrs.NextIntervalDays(1e9));
    }

    [Fact]
    public void Difficulty_StaysClamped()
    {
        var high = Enumerable.Range(0, 200).Aggregate(10.0, (d, _) => _fsrs.NextDifficulty(d, Rating.Again));
        Assert.InRange(high, 9.0, 10.0); // linear damping + mean reversion converge just below 10
        var low = Enumerable.Range(0, 200).Aggregate(1.0, (d, _) => _fsrs.NextDifficulty(d, Rating.Easy));
        Assert.InRange(low, 1.0, 10.0);
    }

    [Fact]
    public void Review_IsDeterministic()
    {
        var a = _fsrs.Review(_fsrs.Review(ReviewSchedule.NewCard(T0), Rating.Good, T0), Rating.Hard, T0.AddDays(4));
        var b = _fsrs.Review(_fsrs.Review(ReviewSchedule.NewCard(T0), Rating.Good, T0), Rating.Hard, T0.AddDays(4));
        Assert.Equal(a, b);
    }

    [Fact]
    public void FixedDate_BypassesFsrs()
    {
        var deadline = ReviewSchedule.Deadline(T0.AddDays(10));

        Assert.Throws<InvalidOperationException>(() => _fsrs.Review(deadline, Rating.Good, T0));

        var snoozed = DeadlineScheduler.Snooze(deadline, T0.AddDays(10));
        Assert.Equal(T0.AddDays(13), snoozed.NextDueAt);
        Assert.Equal(0, snoozed.Stability);
        Assert.Equal(ScheduleMode.FixedDate, snoozed.Mode);

        var done = DeadlineScheduler.MarkDone(snoozed, T0.AddDays(13));
        Assert.Equal(T0.AddDays(13), done.LastReviewedAt);
        Assert.Throws<InvalidOperationException>(() => DeadlineScheduler.Snooze(ReviewSchedule.NewCard(T0), T0));
    }

    [Fact]
    public void InvalidRating_Throws() =>
        Assert.Throws<ArgumentOutOfRangeException>(() => _fsrs.Review(ReviewSchedule.NewCard(T0), (Rating)5, T0));
}
