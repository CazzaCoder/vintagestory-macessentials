using System;
using System.Collections.Generic;

namespace MacDisplay.Temporal
{
    // The game-free half of dynamic resolution: the controller that picks the render scale from frame
    // times, and the benchmark's recommendation. No game or GL types, so the offline harness compiles this
    // file as it is and feeds it recorded frame times.
    //
    // How the controller behaves (each rule is a check in the harness):
    // - It moves along a fixed ladder of scales between a floor and a ceiling, one rung at a time going up and at
    //   most three rungs at a time going down, so a change is never a big visible jump.
    // - Down is fast: the median of the last 8 frames over budget by 5% (about 0.13 s at 60 fps) steps down at once,
    //   by as many rungs as the cost model says are needed. One long frame (a chunk upload, a GC) moves the median of
    //   8 by at most one place, so single spikes are ignored.
    // - Up is slow: only after 1.5 s at the current rung, and only when the 90th percentile of that time predicts
    //   the next rung fits within 95% of the budget. A rung left again within 4 s of reaching it is a "bounce": it is
    //   not tried again for 4 s, doubling with each bounce up to 32 s (20 s without one halves the wait).
    // - Slow drift: a whole 1.5 s window whose mean is over the budget by 1% (58 fps for a 60 target) is one rung down.
    // - Hysteresis: up needs 95% of the budget predicted at the next rung, down 105% measured at this one (or the
    //   drift rule), so a scene whose cost moves by a few percent changes nothing.
    // - Never on a cut: after a history reset (teleport, world load, settings) and after its own change, frames are
    //   not counted for a while (30 and 12 frames), so the hitch of the cut itself never moves the scale.
    // - When the frame rate sits exactly on the target with almost no spread, the frame is capped (vsync, or the
    //   game's own frame limit): headroom cannot be seen in frame times, so it probes one rung up every few seconds and
    //   comes back if that misses (a bounce, so the probes get rarer).
    public sealed class DynController
    {
        /// <summary>Every scale dynamic resolution can use (fraction of the window's pixels per side).</summary>
        public static readonly float[] Ladder = { 0.40f, 0.44f, 0.47f, 0.50f, 0.54f, 0.58f, 0.62f, 0.67f, 0.71f, 0.75f, 0.80f, 0.85f, 0.90f, 0.95f, 1.00f };

        // tunables (.mefx dyn set <name> <value>)
        public double DownOver = 1.05;      // short-window median over budget by this factor: step down
        public double DriftOver = 1.01;     // long-window mean over budget by this factor (a full window): one rung down
        public int ShortFrames = 8;
        public double UpWaitMs = 1500;      // time at a rung before going up
        public double UpFit = 0.95;         // the next rung must be predicted within this share of the budget
        public double DownFit = 0.98;       // a step down aims for this share of the budget
        public int MaxDownRungs = 3;
        public int FreezeAfterChange = 12;  // frames not counted after our own change (the rebuild and the first frames)
        public int FreezeAfterCut = 30;     // frames not counted after a history reset
        public double BounceMs = 4000;      // leaving a rung within this long after reaching it is a bounce
        public double MinUpBlockMs = 4000, MaxUpBlockMs = 32000, CalmMs = 20000;
        public double GapMs = 400;          // a frame longer than this is a pause (menu, alt-tab): start over

        /// <summary>UX (06): above this scale the upscaler costs more than it saves, so the rungs between it and 100% are
        /// skipped: the controller goes from here straight to native (100%, where DynamicRes lets the upscaler step aside)
        /// and back. 0 = off (every rung used, as before). Leaving native needs NativeLeaveMs of frames over the budget.</summary>
        public float NativeAbove;
        public double NativeLeaveMs = 2000;
        /// <summary>Native frame time predicted from the frame time at the cap: measured native / 85% = 1.02 on Metal
        /// (11.0 / 10.8 ms) and 1.03 on Apple's GL (14.9 / 14.5 ms, game run ux/runs/dialog-gl); 1.08 leaves room.
        /// (The scale model would count the upscaler's fixed cost, which native does not pay, and never get there.)</summary>
        public double NativeFactor = 1.08, NativeFit = 0.97;

        public float Floor { get; private set; } = 0.5f;
        public float Ceiling { get; private set; } = 1f;
        public double TargetFps { get; private set; } = 60;
        public double BudgetMs => 1000.0 / TargetFps;

        /// <summary>Index into Ladder of the scale in use.</summary>
        public int Index { get; private set; }
        public float Scale => Ladder[Index];
        public int Lo { get; private set; }
        public int Hi { get; private set; }

        // cost model: frame ms at scale s = k * (a + s^2). a is the part that does not shrink with the render size
        // (upscaler, HUD, CPU-bound work), in units of the full-size pixel cost; learnt from two rungs, else 0.25.
        public double FixedShare { get; private set; } = 0.25;
        readonly double[] rungMs = new double[Ladder.Length];   // smoothed frame ms last seen at each rung
        readonly double[] rungAt = new double[Ladder.Length];   // when (controller time, ms)

        readonly List<double> shortW = new List<double>();
        readonly List<(double t, double ms)> longW = new List<(double, double)>();
        int freeze;
        double now, reachedAt, upBlockedUntil, upBlockMs, lastBounceAt = double.NegativeInfinity;
        bool lastWasUp, capped;
        int failedRung = int.MaxValue;  // a rung left again soon after reaching it: not tried again before failedUntil
        double failedUntil;

        // counters for stats and the harness
        public int Ups, Downs, Bounces, Probes, CutsSeen, SpikesIgnored;
        public string LastWhy = "";

        public DynController() { upBlockMs = MinUpBlockMs; Configure(60, 0.5f, 1f, 0.5f); }

        /// <summary>Sets the target and limits; keeps the current scale if it is within them, else the nearest rung.</summary>
        public void Configure(double targetFps, float floor, float ceiling, float start)
        {
            TargetFps = Math.Clamp(targetFps, 15, 500);
            if (ceiling < floor) (floor, ceiling) = (ceiling, floor);
            Lo = Nearest(floor); Hi = Nearest(ceiling);
            Floor = Ladder[Lo]; Ceiling = Ladder[Hi];
            Index = Math.Clamp(Nearest(start), Lo, Hi);
            while (Skipped(Index) && Index > Lo) Index--;
            ResetWindows(FreezeAfterCut);
            reachedAt = now;
        }

        public static int Nearest(float s)
        {
            int best = 0;
            for (int i = 1; i < Ladder.Length; i++) if (Math.Abs(Ladder[i] - s) < Math.Abs(Ladder[best] - s)) best = i;
            return best;
        }

        /// <summary>UX (06): a rung Auto never rests on (between NativeAbove and native).</summary>
        public bool Skipped(int i) => NativeAbove > 0 && Ladder[i] > NativeAbove + 1e-4f && Ladder[i] < 0.999f;
        public bool AtNative => NativeAbove > 0 && Ladder[Index] >= 0.999f;
        int Above(int i) { int j = i + 1; while (j < Ladder.Length - 1 && Skipped(j)) j++; return j; }
        int Below(int i) { int j = i - 1; while (j > 0 && Skipped(j)) j--; return j; }

        /// <summary>A history reset (teleport, world load, settings change): the next frames are not counted.</summary>
        public void Cut() { CutsSeen++; ResetWindows(FreezeAfterCut); }

        void ResetWindows(int freezeFrames)
        {
            shortW.Clear(); longW.Clear();
            freeze = Math.Max(freeze, freezeFrames);
        }

        /// <summary>Predicted frame ms at rung j, from the frame ms ms measured at rung i.</summary>
        public double Predict(int i, double ms, int j)
        {
            double si = Ladder[i] * Ladder[i], sj = Ladder[j] * Ladder[j];
            double p = ms * (FixedShare + sj) / (FixedShare + si);
            // a recent measurement at rung j itself beats the model
            if (rungAt[j] > 0 && now - rungAt[j] < 15000) p = 0.5 * p + 0.5 * rungMs[j];
            return p;
        }

        /// <summary>One frame's duration (ms, start to start). Returns true when Index changed.</summary>
        public bool Feed(double ms)
        {
            if (!(ms > 0) || double.IsInfinity(ms)) return false;
            now += ms;
            if (ms > GapMs) { ResetWindows(FreezeAfterChange); LastWhy = "pause"; return false; }
            if (freeze > 0) { freeze--; return false; }
            double b = BudgetMs;
            double v = Math.Min(ms, 4 * b);
            if (ms > 2 * b) SpikesIgnored++; // counted; the median below keeps one from mattering

            shortW.Add(v); if (shortW.Count > ShortFrames) shortW.RemoveAt(0);
            longW.Add((now, v));
            while (longW.Count > 0 && now - longW[0].t > UpWaitMs) longW.RemoveAt(0);

            double med = shortW.Count >= ShortFrames ? Quantile(shortW, 0.5) : 0;
            if (med > 0)
            {
                rungMs[Index] = rungAt[Index] > 0 && now - rungAt[Index] < 2000 ? 0.9 * rungMs[Index] + 0.1 * med : med;
                rungAt[Index] = now;
            }

            if (upBlockMs > MinUpBlockMs && now - lastBounceAt > CalmMs) { upBlockMs = Math.Max(MinUpBlockMs, upBlockMs / 2); lastBounceAt = now; }

            // ---- UX (06): leaving native needs a sustained shortfall (a whole NativeLeaveMs over the budget), not one bad moment
            if (AtNative && Index > Lo)
            {
                if (med > b * DownOver && now - reachedAt >= NativeLeaveMs && longW.Count >= 8 && now - longW[0].t >= Math.Min(UpWaitMs, NativeLeaveMs) * 0.9)
                {
                    double sum = 0; foreach (var x in longW) sum += x.ms;
                    double mean = sum / longW.Count;
                    if (mean > b * DownOver)
                    {
                        if (lastWasUp && now - reachedAt < BounceMs + NativeLeaveMs)
                        {
                            Bounces++;
                            upBlockMs = Math.Min(MaxUpBlockMs, Math.Max(MinUpBlockMs, upBlockMs * 2));
                            lastBounceAt = now;
                            failedRung = Index; failedUntil = now + upBlockMs;
                        }
                        LastWhy = $"down from native: {1000 / mean:0.0} fps for {NativeLeaveMs / 1000:0.#} s, under the target";
                        return Move(Below(Index), false);
                    }
                }
                return false; // at native nothing else applies (there is no rung above)
            }

            // ---- down: fast
            if (med > b * DownOver && Index > Lo)
            {
                int j = Below(Index);
                // capped (vsync): a missed refresh doubles the frame time, which says nothing about how far over the
                // budget the frame is, so one rung only
                if (!capped)
                    while (j > Lo && Index - j < MaxDownRungs && Predict(Index, med, j) > b * DownFit) j = Below(j);
                if (lastWasUp && now - reachedAt < BounceMs)
                {
                    Bounces++;
                    upBlockMs = Math.Min(MaxUpBlockMs, Math.Max(MinUpBlockMs, upBlockMs * 2));
                    lastBounceAt = now;
                    failedRung = Index; failedUntil = now + upBlockMs;
                }
                LastWhy = $"down: median {med:0.0} ms over {b * DownOver:0.0}";
                return Move(j, false);
            }

            // ---- slow drift: just under the target for a whole window (58 fps for a 60 target): one rung down
            if (Index > Lo && longW.Count >= 8 && now - longW[0].t >= UpWaitMs * 0.9 && now - reachedAt >= UpWaitMs)
            {
                double sum = 0; foreach (var x in longW) sum += x.ms;
                double mean = sum / longW.Count;
                if (mean > b * DriftOver && !capped)
                {
                    LastWhy = $"down: {1000 / mean:0.0} fps over {UpWaitMs / 1000:0.0} s, under the target";
                    return Move(Below(Index), false);
                }
            }

            // ---- up: slow, and only with a full window at this rung
            int up1 = Above(Index);
            bool blocked = up1 >= failedRung && now < failedUntil;
            if (up1 <= Hi && Index < Hi && !blocked && now - reachedAt >= UpWaitMs && now >= upBlockedUntil && longW.Count >= 8 && now - longW[0].t >= UpWaitMs * 0.9)
            {
                var all = longW.ConvertAll(x => x.ms);
                var ms75 = Quantile(all, 0.75);
                double p25 = Quantile(all, 0.25), p50 = Quantile(all, 0.5);
                // capped: half the frames within 1.2% of the budget on both sides (a frame limit or vsync at the
                // target; an uncapped scene's own variation is wider than that)
                capped = Math.Abs(p25 / b - 1) < 0.012 && Math.Abs(ms75 / b - 1) < 0.012 && Math.Abs(p50 / b - 1) < 0.012;
                if (capped)
                {
                    // capped at the target: the frame time cannot show headroom. Probe one rung, rarely.
                    if (now - reachedAt >= upBlockMs)
                    {
                        Probes++;
                        LastWhy = "probe up (frame rate capped at the target)";
                        return Move(up1, true);
                    }
                }
                else if (NativeAbove > 0 && Ladder[up1] >= 0.999f)
                {
                    double p90 = Quantile(all, 0.9);
                    double pred = p90 * NativeFactor;
                    if (rungAt[up1] > 0 && now - rungAt[up1] < 60000) pred = Math.Max(pred, 0.5 * pred + 0.5 * rungMs[up1]); // native seen lately
                    if (pred <= b * NativeFit)
                    {
                        LastWhy = $"up to native: p90 {p90:0.0} ms at {Ladder[Index]:0.00} predicts {pred:0.0} ms native";
                        return Move(up1, true);
                    }
                }
                else if (Predict(Index, Quantile(all, 0.9), up1) <= b * UpFit)
                {
                    // UX (06): to native the model still counts the upscaler's fixed cost, which native does not pay:
                    // it predicts native slower than it is, so native is reached only with room to spare
                    double p90 = Quantile(all, 0.9);
                    LastWhy = $"up: p90 {p90:0.0} ms predicts {Predict(Index, p90, up1):0.0} at {Ladder[up1]:0.00}";
                    return Move(up1, true);
                }
            }
            return false;
        }

        bool Move(int j, bool up)
        {
            j = Math.Clamp(j, Lo, Hi);
            while (Skipped(j) && j > Lo) j = up && Above(j) <= Hi ? Above(j) : j - 1; // never rest between NativeAbove and native
            if (j == Index) return false;
            Learn(Index, j);
            Index = j;
            if (up) Ups++; else Downs++;
            lastWasUp = up;
            reachedAt = now;
            upBlockedUntil = now + UpWaitMs;
            ResetWindows(FreezeAfterChange);
            return true;
        }

        // two rungs measured within 5 s of each other: solve t1/t2 = (a + s1^2)/(a + s2^2) for a
        void Learn(int i, int j)
        {
            int k = -1; double best = 5000;
            for (int r = 0; r < Ladder.Length; r++)
                if (r != i && rungAt[r] > 0 && rungAt[i] > 0 && Math.Abs(rungAt[i] - rungAt[r]) < best && Math.Abs(r - i) >= 1)
                { best = Math.Abs(rungAt[i] - rungAt[r]); k = r; }
            if (k < 0) return;
            double t1 = rungMs[i], t2 = rungMs[k], s1 = Ladder[i] * Ladder[i], s2 = Ladder[k] * Ladder[k];
            if (Math.Abs(t2 - t1) < 0.05 * Math.Max(t1, t2)) return; // too close to tell
            double a = (t1 * s2 - t2 * s1) / (t2 - t1);
            if (!double.IsFinite(a)) return;
            FixedShare = Math.Clamp(0.7 * FixedShare + 0.3 * a, 0.0, 2.0);
        }

        public static double Quantile(List<double> l, double q)
        {
            if (l.Count == 0) return 0;
            var c = new List<double>(l); c.Sort();
            return c[Math.Min(c.Count - 1, (int)(q * c.Count))];
        }

        public string Describe() =>
            $"scale {Scale * 100:0}% (floor {Floor * 100:0}%, ceiling {Ceiling * 100:0}%), target {TargetFps:0} fps ({BudgetMs:0.0} ms); " +
            $"{Ups} up, {Downs} down, {Bounces} bounces, {Probes} probes, {CutsSeen} cuts, {SpikesIgnored} long frames seen; " +
            $"fixed share {FixedShare:0.00}; last: {LastWhy}";
    }

    /// <summary>One measured combination in the self-benchmark.</summary>
    public struct BenchResult
    {
        public string Label;     // "native (feature off)", "75%", "50% fast tier" ...
        public float Scale;      // 0 = the feature off at the player's own Resolution
        public string Tier;      // null = the default tier
        public double Fps, P99Ms;
        public int Frames;
    }

    /// <summary>Picks what to recommend from benchmark results (game-free, checked offline).</summary>
    public static class BenchPick
    {
        /// <summary>
        /// The highest-quality combination that holds the target with 10% to spare: the largest scale, then the best
        /// tier. With none that holds it, the fastest one, and the dynamic range is suggested instead. Returns the
        /// index into results (only entries with Scale &gt; 0), or -1.
        /// </summary>
        public static int Recommend(IList<BenchResult> r, double targetFps, IList<string> tierOrderBestFirst, out string why)
        {
            int best = -1;
            for (int i = 0; i < r.Count; i++)
            {
                if (r[i].Scale <= 0 || r[i].Frames < 10) continue;
                if (r[i].Fps < targetFps * 1.10) continue;
                if (best < 0 || Better(r[i], r[best], tierOrderBestFirst)) best = i;
            }
            if (best >= 0) { why = $"the sharpest choice that holds {targetFps:0} fps with 10% to spare"; return best; }
            int fastest = -1;
            for (int i = 0; i < r.Count; i++)
                if (r[i].Scale > 0 && r[i].Frames >= 10 && (fastest < 0 || r[i].Fps > r[fastest].Fps)) fastest = i;
            why = fastest < 0 ? "nothing measured" : $"nothing measured holds {targetFps:0} fps here; this is the fastest";
            return fastest;
        }

        static int TierRank(string t, IList<string> order)
        {
            if (t == null || order == null) return 0;
            int i = order.IndexOf(t);
            return i < 0 ? order.Count : i;
        }

        static bool Better(BenchResult a, BenchResult b, IList<string> order)
        {
            if (Math.Abs(a.Scale - b.Scale) > 0.005f) return a.Scale > b.Scale;
            return TierRank(a.Tier, order) < TierRank(b.Tier, order);
        }
    }
}
