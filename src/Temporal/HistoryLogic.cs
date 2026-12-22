using System;
using System.Collections.Generic;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;

namespace MacDisplay.Temporal
{
    // The part of the per-object history that needs no GL and no game types, so the console checks in
    // the tests compile this file on its own. History.cs holds the Harmony hooks and the uploads.

    /// <summary>Which of this frame's perspective matrices a "projectionMatrix" upload is.</summary>
    internal enum ProjKind { Other = 0, Main = 1, Hand = 2 }

    internal static class HistoryMath
    {
        /// <summary>Exact equality of two column-major 4x4 matrices. The game uploads float copies of the same
        /// doubles (ClientMain.CurrentProjectionMatrix), so the issued and the uploaded matrix are bit-equal.</summary>
        public static bool Same16(float[] a, float[] b)
        {
            if (a == null || b == null || a.Length < 16 || b.Length < 16) return false;
            for (int i = 0; i < 16; i++) if (a[i] != b[i]) return false;
            return true;
        }

        /// <summary>Main is tested first: when the hand and the main field of view are equal, both previous
        /// view-projections are equal too.</summary>
        public static ProjKind Classify(float[] uploaded, float[] mainJit, float[] handJit, bool handValid)
        {
            if (Same16(uploaded, mainJit)) return ProjKind.Main;
            if (handValid && Same16(uploaded, handJit)) return ProjKind.Hand;
            return ProjKind.Other;
        }

        /// <summary>r = a * b, column-major 4x4 (GL convention). r must not be a or b.</summary>
        public static void Mul(float[] a, float[] b, float[] r)
        {
            for (int c = 0; c < 4; c++)
            {
                float b0 = b[c * 4], b1 = b[c * 4 + 1], b2 = b[c * 4 + 2], b3 = b[c * 4 + 3];
                r[c * 4 + 0] = a[0] * b0 + a[4] * b1 + a[8] * b2 + a[12] * b3;
                r[c * 4 + 1] = a[1] * b0 + a[5] * b1 + a[9] * b2 + a[13] * b3;
                r[c * 4 + 2] = a[2] * b0 + a[6] * b1 + a[10] * b2 + a[14] * b3;
                r[c * 4 + 3] = a[3] * b0 + a[7] * b1 + a[11] * b2 + a[15] * b3;
            }
        }
    }

    /// <summary>
    /// Identity history of model matrices. Renderers keep their matrix arrays and rebuild them in
    /// place every frame, so "the same float[] in the same render stage" is the same object one frame later.
    /// Key = (float[] reference, render stage); the k-th upload of that array in a frame is slot k, which separates
    /// a scratch array that one renderer reuses for several draws (falling blocks, both held items).
    ///
    /// For such a shared array the list of draws can change between frames (a falling block lands, an item is put
    /// away). Slot k of this frame then belongs to another object than slot k of last frame. Two guards:
    ///  - neighbours: when last frame had more than one slot, slots k-1 and k+1 (after the running shift) are
    ///    compared too, and one of them wins only if it is at most half as far away as slot k. The offset found is
    ///    kept for the following draws of that array, so one removed or added draw costs nothing after it;
    ///  - jump: a match further than JumpBlocks away (in world space, camera motion taken out) is a miss.
    /// A miss means "no previous matrix": the shader then uses camera-only motion, which is right for anything static.
    /// </summary>
    internal sealed class ModelHistory
    {
        /// <summary>World-space distance in blocks beyond which a stored matrix is taken to be another object's.</summary>
        public const float JumpBlocks = 4f;
        /// <summary>Entries not uploaded for more than this many frames are dropped.</summary>
        public const int KeepFrames = 2;
        /// <summary>Most uploads of one array per stage and frame that are tracked. Later ones are misses.</summary>
        public const int MaxSlots = 4096;

        // One entry per (array, stage). Both frames' matrices live in one array (two halves that swap roles), and
        // the table is a plain open-addressing hash on the array's identity: a record touches the table slot, the
        // entry and its matrices, with no interface calls and no reference writes (measured on .NET 10 with server GC, as the
        // game runs: 7 ns a record against 53 ns for a Dictionary with a struct key and two matrix arrays).
        sealed class Entry
        {
            public float[] Arr;                // key: the renderer's array (identity)...
            public int Stage;                  // ...and the render stage
            public long Frame = long.MinValue; // frame whose uploads the current half holds
            public int CurCount, PrevCount;    // slots used in the current half (frame Frame) and the other (Frame - 1)
            public int Shift;                  // running slot offset of this frame's matches
            public int CurHalf;                // 0 or 1
            public int Cap = 1;                // slots per half
            public float[] Mats = new float[32]; // [half][slot][16]
        }

        Entry[] table = new Entry[256];        // open addressing, linear probing; length is a power of two
        Entry[] live = new Entry[128];         // the same entries, dense, for the sweep
        int count;
        readonly Stack<Entry> pool = new Stack<Entry>();
        long frame;

        // counters of the frame in progress (History snapshots them in BeginFrame)
        public int Hits, Misses, Jumps, Shifted;
        public int Entries => count;
        public int Pooled => pool.Count;
        /// <summary>Occupied table slots; equals Entries (the checks use it: a stale slot would never free up).</summary>
        public int TableSlotsUsed { get { int n = 0; foreach (var e in table) if (e != null) n++; return n; } }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        static int Hash(float[] arr, int stage) => (RuntimeHelpers.GetHashCode(arr) * -1640531535) ^ (stage * 0x2545F491);

        /// <summary>Next frame: this frame's uploads become "previous"; stale entries go back to the pool.</summary>
        public void BeginFrame()
        {
            frame++;
            Hits = Misses = Jumps = Shifted = 0;
            bool removed = false;
            for (int i = count - 1; i >= 0; i--)
            {
                var e = live[i];
                if (frame - e.Frame <= KeepFrames) continue;
                var lastE = live[--count];
                live[i] = lastE;
                live[count] = null;
                Retire(e);
                removed = true;
            }
            if (removed) Rehash(table.Length);
        }

        public void Clear()
        {
            for (int i = 0; i < count; i++) { Retire(live[i]); live[i] = null; }
            count = 0;
            Array.Clear(table, 0, table.Length);
        }

        void Retire(Entry e)
        {
            e.Arr = null; // lets go of the renderer's array
            e.Frame = long.MinValue;
            e.CurCount = e.PrevCount = e.Shift = 0;
            pool.Push(e); // keeps its matrices for the next array
        }

        void Rehash(int size)
        {
            if (table.Length == size) Array.Clear(table, 0, size); else table = new Entry[size];
            int mask = size - 1;
            for (int i = 0; i < count; i++)
            {
                var e = live[i];
                int at = Hash(e.Arr, e.Stage) & mask;
                while (table[at] != null) at = (at + 1) & mask;
                table[at] = e;
            }
        }

        Entry Add(float[] m, int stage)
        {
            if ((count + 1) * 2 > table.Length) Rehash(table.Length * 2);
            if (count == live.Length) Array.Resize(ref live, count * 2);
            var e = pool.Count > 0 ? pool.Pop() : new Entry();
            e.Arr = m;
            e.Stage = stage;
            live[count++] = e;
            int mask = table.Length - 1;
            int at = Hash(m, stage) & mask;
            while (table[at] != null) at = (at + 1) & mask;
            table[at] = e;
            return e;
        }

        static void Grow(Entry e, int slots)
        {
            int cap = Math.Max(e.Cap * 2, slots);
            var n = new float[cap * 32];
            Array.Copy(e.Mats, 0, n, 0, e.Cap * 16);
            Array.Copy(e.Mats, e.Cap * 16, n, cap * 16, e.Cap * 16);
            e.Mats = n;
            e.Cap = cap;
        }

        /// <summary>
        /// Records one "modelMatrix" upload and finds last frame's matrix of the same object.
        /// camDx/Dy/Dz = CameraPos_cur - CameraPos_prev: model matrices are camera-relative, so the object's own
        /// movement is (t_cur - t_prev) + camDelta. Returns true with prev[prevOffset .. +16) valid until the next
        /// Record or BeginFrame; false = no usable previous matrix. No allocation once the entry exists.
        /// </summary>
        public bool Record(float[] m, int stage, float camDx, float camDy, float camDz, out float[] prev, out int prevOffset)
        {
            prev = null;
            prevOffset = 0;
            Entry e;
            {
                var t = table;
                int mask = t.Length - 1;
                int at = Hash(m, stage) & mask;
                for (;;)
                {
                    e = t[at];
                    if (e == null) { e = Add(m, stage); break; }
                    if (ReferenceEquals(e.Arr, m) && e.Stage == stage) break;
                    at = (at + 1) & mask;
                }
            }
            if (e.Frame != frame)
            {
                if (e.Frame == frame - 1)
                {
                    e.CurHalf ^= 1;
                    e.PrevCount = e.CurCount;
                }
                else e.PrevCount = 0;
                e.CurCount = 0;
                e.Shift = 0;
                e.Frame = frame;
            }

            int k = e.CurCount;
            if (k >= MaxSlots) { Misses++; return false; }
            if (k >= e.Cap) Grow(e, k + 1);
            e.CurCount = k + 1;
            var p = e.Mats;
            int cap16 = e.Cap * 16;
            new ReadOnlySpan<float>(m, 0, 16).CopyTo(new Span<float>(p, e.CurHalf * cap16 + k * 16, 16));

            int c = k + e.Shift;
            if ((uint)c >= (uint)e.PrevCount) { Misses++; return false; }

            // the object's own movement since the candidate: (t_cur - t_prev) + camDelta
            float tx = m[12] + camDx, ty = m[13] + camDy, tz = m[14] + camDz;
            int prevBase = (e.CurHalf ^ 1) * cap16;
            int best = c;
            float bestD = Dist2(p, prevBase + c * 16, tx, ty, tz);
            if (e.PrevCount > 1 && bestD > 0f)
            {
                float limit = bestD * 0.25f; // half the distance
                if (c > 0)
                {
                    float d = Dist2(p, prevBase + (c - 1) * 16, tx, ty, tz);
                    if (d < limit) { best = c - 1; bestD = limit = d; }
                }
                if (c + 1 < e.PrevCount)
                {
                    float d = Dist2(p, prevBase + (c + 1) * 16, tx, ty, tz);
                    if (d < limit) { best = c + 1; bestD = d; }
                }
            }
            if (!(bestD <= JumpBlocks * JumpBlocks)) { Misses++; Jumps++; return false; } // also catches NaN
            if (best != c) Shifted++;
            e.Shift = best - k;
            prev = p;
            prevOffset = prevBase + best * 16;
            Hits++;
            return true;
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        static float Dist2(float[] p, int o, float tx, float ty, float tz)
        {
            float dx = tx - p[o + 12], dy = ty - p[o + 13], dz = tz - p[o + 14];
            return dx * dx + dy * dy + dz * dz;
        }
    }

    /// <summary>
    /// Previous bone matrices per animator. The data array of a UBO update is the animator's matrices
    /// (AnimatorBase.TransformationMatrices, or TransformationMatricesDefaultPose while nothing is playing), stable
    /// per animator, so the array reference is the identity; the k-th upload of the same array in a frame is slot k.
    /// Only uploads made while an injected (Dynamic) program is in use are recorded: the shadow passes upload the
    /// same arrays earlier in the frame and must not count as "this frame's" upload.
    /// </summary>
    internal sealed class BoneHistory
    {
        public const int KeepFrames = 2;
        public const int MaxSlots = 64;

        sealed class Entry
        {
            public float[] Key;
            public long Frame = long.MinValue;
            public int CurCount, PrevCount;
            public float[][] Cur = new float[1][], Prev = new float[1][];
            public int[] CurLen = new int[1], PrevLen = new int[1];
        }

        readonly Dictionary<float[], Entry> map = new Dictionary<float[], Entry>(ReferenceEqualityComparer.Instance);
        readonly Stack<Entry> pool = new Stack<Entry>();
        readonly List<Entry> dead = new List<Entry>();
        long frame;

        public int Hits, Misses, Unchanged;
        public int Entries => map.Count;

        public void BeginFrame()
        {
            frame++;
            Hits = Misses = Unchanged = 0;
            foreach (var kv in map) if (frame - kv.Value.Frame > KeepFrames) dead.Add(kv.Value);
            for (int i = 0; i < dead.Count; i++) Release(dead[i], true);
            dead.Clear();
        }

        public void Clear()
        {
            foreach (var kv in map) Release(kv.Value, false);
            map.Clear();
        }

        void Release(Entry e, bool remove)
        {
            if (remove) map.Remove(e.Key);
            e.Key = null;
            e.Frame = long.MinValue;
            e.CurCount = e.PrevCount = 0;
            pool.Push(e); // keeps its buffers for the next animator
        }

        /// <summary>
        /// Records one bone upload (the first <paramref name="floats"/> values of <paramref name="data"/>).
        /// Returns true with <paramref name="prev"/> = what the same slot uploaded last frame (same length);
        /// false = first sight (or the length changed): the caller uploads the current data as "previous".
        /// <paramref name="changed"/> is false when last frame's values are identical (only computed when asked).
        /// </summary>
        public bool Record(float[] data, int floats, bool compare, out float[] prev, out bool changed)
        {
            prev = null;
            changed = true;
            if (!map.TryGetValue(data, out var e))
            {
                e = pool.Count > 0 ? pool.Pop() : new Entry();
                e.Key = data;
                map.Add(data, e);
            }
            if (e.Frame != frame)
            {
                if (e.Frame == frame - 1)
                {
                    var t = e.Prev; e.Prev = e.Cur; e.Cur = t;
                    var l = e.PrevLen; e.PrevLen = e.CurLen; e.CurLen = l;
                    e.PrevCount = e.CurCount;
                }
                else e.PrevCount = 0;
                e.CurCount = 0;
                e.Frame = frame;
            }

            int k = e.CurCount;
            if (k >= MaxSlots) { Misses++; return false; }
            e.CurCount = k + 1;
            if (k >= e.Cur.Length)
            {
                int n = Math.Max(e.Cur.Length * 2, k + 1);
                Array.Resize(ref e.Cur, n);
                Array.Resize(ref e.CurLen, n);
            }
            var buf = e.Cur[k];
            if (buf == null || buf.Length < floats) buf = e.Cur[k] = new float[floats];
            Array.Copy(data, 0, buf, 0, floats);
            e.CurLen[k] = floats;

            if (k < e.PrevCount && k < e.Prev.Length && e.PrevLen[k] == floats && e.Prev[k] != null)
            {
                prev = e.Prev[k];
                if (compare)
                {
                    // bytes, not floats: a float comparison isn't vectorised (NaN rules) and bit-equality is what is meant
                    changed = !MemoryMarshal.AsBytes(new ReadOnlySpan<float>(prev, 0, floats))
                        .SequenceEqual(MemoryMarshal.AsBytes(new ReadOnlySpan<float>(buf, 0, floats)));
                    if (!changed) Unchanged++;
                }
                Hits++;
                return true;
            }
            Misses++;
            return false;
        }
    }
}
