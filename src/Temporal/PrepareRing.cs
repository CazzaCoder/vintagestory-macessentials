namespace MacDisplay.Temporal
{
    // Bookkeeping for the "error" debug view, kept free of GL so it can be unit-tested.
    //
    // The world image on screen is Lag frames older than the frame being rendered. The error view compares two
    // DISPLAYED outputs (frames n-1 and n), so it needs the resolved motion of frame n, which was produced Lag frames
    // ago. While that view is on, the resolve writes into a small ring of motion textures, one per world frame, and
    // this class remembers which frame each slot holds. With the view off there is one slot and no extra memory.
    internal sealed class PrepareRing
    {
        /// <summary>Slots while the error view is on. Covers a lag of up to Size - 1 frames.</summary>
        public const int Size = 4;

        readonly long[] frames = { -1, -1, -1, -1 };

        /// <summary>World frame of the last output copied for the error view (-1: none).</summary>
        public long PrevOutputFrame = -1;

        /// <summary>The slot the resolve of this world frame writes: one per frame while history is kept, else slot 0.</summary>
        public static int SlotFor(long frame, bool keepHistory)
        {
            if (!keepHistory) return 0;
            return (int)(((frame % Size) + Size) % Size);
        }

        public void Store(int slot, long frame)
        {
            // a frame number lives in one slot only (slot 0 is reused when history isn't kept)
            for (int i = 0; i < Size; i++) if (frames[i] == frame) frames[i] = -1;
            frames[slot] = frame;
        }

        /// <summary>Slot holding this world frame's resolved motion, or -1.</summary>
        public int Find(long frame)
        {
            if (frame < 0) return -1;
            for (int i = 0; i < Size; i++) if (frames[i] == frame) return i;
            return -1;
        }

        /// <summary>Forget a slot (its texture was deleted).</summary>
        public void Drop(int slot) { frames[slot] = -1; }

        public void Clear()
        {
            for (int i = 0; i < Size; i++) frames[i] = -1;
            PrevOutputFrame = -1;
        }

        /// <summary>True when the error view can be drawn for the output of world frame `outputFrame`: the previous
        /// displayed output is exactly the frame before it, and that frame's motion is still in the ring.</summary>
        public bool ErrorInputs(bool haveOutput, long outputFrame, out int motionSlot)
        {
            motionSlot = -1;
            if (!haveOutput || PrevOutputFrame < 0 || PrevOutputFrame != outputFrame - 1) return false;
            motionSlot = Find(outputFrame);
            return motionSlot >= 0;
        }
    }
}
