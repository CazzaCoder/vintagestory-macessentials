namespace MacDisplay.Temporal
{
    // No GL, no game types: this file is compiled as is into the Frame test harness.
    //
    // Which world frame is on screen. A backend hands back the upscale of the submission made `Lag` submissions
    // earlier (Lag 0: the one just made; MetalFX through the handoff: 1 or 2). The ledger answers, after each
    // submission, whether that output may be shown and which world frame it holds. It never lets through an output
    // made before the last cut (reset), and it turns any frame without a submission into a cut for the next one.
    public sealed class OutputLedger
    {
        /// <summary>Largest lag a backend may report.</summary>
        public const int MaxLag = 4;
        const int Ring = MaxLag + 1;

        readonly long[] frames = new long[Ring];
        int lag;
        long submits;          // submissions accepted since Configure = index of the next one
        long firstShowable;    // index of the first submission whose output may be shown (the last cut)
        bool needReset = true; // the next submission must carry Reset
        bool acquirePending;   // a submission was accepted and its Acquire hasn't run yet

        /// <summary>True between an accepted submission and its Acquire.</summary>
        public bool AcquirePending => acquirePending;
        /// <summary>Submissions accepted since the backend was (re)configured.</summary>
        public long Submits => submits;
        public int Lag => lag;
        /// <summary>Submissions that carried Reset (cuts) since Configure.</summary>
        public long Cuts { get; private set; }
        /// <summary>Acquires answered "show the current frame's colour instead".</summary>
        public long Held { get; private set; }

        /// <summary>The backend was created or resized: nothing is in flight any more, and the next submission resets.</summary>
        public void Configure(int backendLag)
        {
            lag = backendLag < 0 ? 0 : backendLag > MaxLag ? MaxLag : backendLag;
            submits = 0;
            firstShowable = 0;
            needReset = true;
            acquirePending = false;
        }

        /// <summary>After Configure, the backend kept its history (render size
        /// changed, lag 0): the next submission is not a cut.</summary>
        public void KeepHistory() { if (lag == 0) needReset = false; }

        /// <summary>A frame went by without a submission (menu, bypass, failure). What is in flight is now out of step
        /// with what comes next, so the next submission is a cut.</summary>
        public void Skipped()
        {
            needReset = true;
            acquirePending = false;
        }

        /// <summary>True if the submission about to be made must carry Reset.</summary>
        public bool WantsReset(bool requested) => requested || needReset;

        /// <summary>The backend accepted a submission of this world frame.</summary>
        public void Submitted(long worldFrame, bool reset)
        {
            frames[submits % Ring] = worldFrame;
            if (reset) { firstShowable = submits; Cuts++; }
            submits++;
            needReset = false;
            acquirePending = true;
        }

        /// <summary>Call once after each accepted submission. True: the backend's output may be shown, and it holds
        /// <paramref name="worldFrame"/>. False: nothing is ready yet or it was made before the last cut, so show
        /// the current frame's own colour. (The backend's acquire must still be called: it is what frees its buffers.)</summary>
        public bool Acquire(out long worldFrame)
        {
            worldFrame = -1;
            if (!acquirePending) { Held++; return false; }
            acquirePending = false;
            long s = submits - 1 - lag;
            if (s < 0 || s < firstShowable) { Held++; return false; }
            worldFrame = frames[s % Ring];
            return true;
        }
    }
}
