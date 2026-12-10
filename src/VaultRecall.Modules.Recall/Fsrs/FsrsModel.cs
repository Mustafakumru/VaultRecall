namespace VaultRecall.Modules.Recall.Fsrs;

/// <summary>User answer. Values are part of the sync/wire contract.</summary>
public enum Rating : byte
{
    Again = 1, // Unuttum
    Hard = 2,  // Zor
    Good = 3,  // İyi
    Easy = 4,  // Kolay
}

/// <summary>Matches <c>review_schedules.fsrs_state</c>.</summary>
public enum FsrsState : short
{
    New = 0,
    Learning = 1,
    Review = 2,
    Relearning = 3,
}

/// <summary>Matches <c>review_schedules.schedule_mode</c> ('fsrs' | 'fixed_date').</summary>
public enum ScheduleMode : byte
{
    Fsrs = 0,
    FixedDate = 1,
}

/// <summary>Immutable snapshot of one <c>review_schedules</c> row.</summary>
public sealed record ReviewSchedule(
    ScheduleMode Mode,
    FsrsState State,
    double Stability,
    double Difficulty,
    int ElapsedDays,
    int ScheduledDays,
    int Reps,
    int Lapses,
    DateTimeOffset NextDueAt,
    DateTimeOffset? LastReviewedAt)
{
    public static ReviewSchedule NewCard(DateTimeOffset now) =>
        new(ScheduleMode.Fsrs, FsrsState.New, 0, 0, 0, 0, 0, 0, now, null);

    public static ReviewSchedule Deadline(DateTimeOffset dueAt) =>
        new(ScheduleMode.FixedDate, FsrsState.New, 0, 0, 0, 0, 0, 0, dueAt, null);
}

/// <summary>FSRS v5 configuration. Defaults are the spec's 19 weights, R = 0.90 and 5/10-minute learning steps.</summary>
public sealed class FsrsParameters
{
    public const int WeightCount = 19;

    public static FsrsParameters Default { get; } = new(
        [0.40255, 1.18385, 3.173, 15.69105, 7.1949, 0.5345, 1.4604, 0.0046, 1.54575, 0.1192,
         1.01925, 1.9395, 0.11, 0.29605, 2.2698, 0.2315, 2.9898, 0.51655, 0.6621]);

    public FsrsParameters(
        IReadOnlyList<double> weights,
        double desiredRetention = 0.90,
        int maximumIntervalDays = 36_500,
        TimeSpan? againStep = null,
        TimeSpan? hardStep = null)
    {
        ArgumentNullException.ThrowIfNull(weights);
        if (weights.Count != WeightCount)
        {
            throw new ArgumentException($"FSRS v5 needs exactly {WeightCount} weights.", nameof(weights));
        }

        ArgumentOutOfRangeException.ThrowIfLessThanOrEqual(desiredRetention, 0.0);
        ArgumentOutOfRangeException.ThrowIfGreaterThanOrEqual(desiredRetention, 1.0);
        ArgumentOutOfRangeException.ThrowIfLessThan(maximumIntervalDays, 1);

        W = [.. weights];
        DesiredRetention = desiredRetention;
        MaximumIntervalDays = maximumIntervalDays;
        AgainStep = againStep ?? TimeSpan.FromMinutes(5);
        HardStep = hardStep ?? TimeSpan.FromMinutes(10);
    }

    internal double[] W { get; }

    public IReadOnlyList<double> Weights => W;
    public double DesiredRetention { get; }
    public int MaximumIntervalDays { get; }
    public TimeSpan AgainStep { get; }
    public TimeSpan HardStep { get; }
}
