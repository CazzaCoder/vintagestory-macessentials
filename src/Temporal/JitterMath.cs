using System;

namespace MacDisplay.Temporal
{
    // The game-free half of Jitter: the jitter sequence, the projection maths, the camera history and the
    // ring of earlier frames' matrices. It depends only on FrameState and Mefx, so the Jitter test console
    // compiles this file as it is. Everything that reads the game or calls GL is in Jitter.cs.
    //
    // Matrices are column-major (GL): element (row r, column c) is m[c*4 + r], and a point is transformed as M·p.
    public static partial class Jitter
    {
        // ------------------------------------------------------------ the sequence (interop)
        /// <summary>Halton radical inverse, same as the interop spike's halton(i, b).</summary>
        public static float Halton(int index, int b)
        {
            float f = 1, r = 0;
            while (index > 0) { f /= b; r += f * (index % b); index /= b; }
            return r;
        }

        /// <summary>max(8, ceil(8·ratio²)) with ratio = outW/inW, as libvsupscale's vsu_jitter.</summary>
        public static int PhaseCount(int inW, int outW)
        {
            float ratio = inW > 0 ? (float)outW / inW : 1f;
            return System.Math.Max(8, (int)System.Math.Ceiling(8f * ratio * ratio));
        }

        /// <summary>Jitter for world frame n in input pixels, [-0.5, 0.5): k = n % phases + 1.</summary>
        public static void Sequence(long frame, int phases, out float jx, out float jy)
        {
            int k = (int)(frame % phases) + 1;
            jx = Halton(k, 2) - 0.5f;
            jy = Halton(k, 3) - 0.5f;
        }

        /// <summary>Post-multiplies an NDC translation of (2jx/W, 2jy/H) into a column-major projection, in place:
        /// for every column c, m[c*4+0] += dx*m[c*4+3]; m[c*4+1] += dy*m[c*4+3]. (Interop-verified convention.)</summary>
        public static void ApplyToProjection(double[] m, float jxPx, float jyPx, int renderW, int renderH)
        {
            double dx = 2.0 * jxPx / renderW, dy = 2.0 * jyPx / renderH;
            for (int c = 0; c < 4; c++)
            {
                m[c * 4 + 0] += dx * m[c * 4 + 3];
                m[c * 4 + 1] += dy * m[c * 4 + 3];
            }
        }

        // ------------------------------------------------------------ small matrix helpers (double, column-major)
        /// <summary>r = a·b. r must not be a or b.</summary>
        internal static void Mul(double[] a, double[] b, double[] r)
        {
            for (int c = 0; c < 4; c++)
            {
                double b0 = b[c * 4], b1 = b[c * 4 + 1], b2 = b[c * 4 + 2], b3 = b[c * 4 + 3];
                r[c * 4 + 0] = a[0] * b0 + a[4] * b1 + a[8] * b2 + a[12] * b3;
                r[c * 4 + 1] = a[1] * b0 + a[5] * b1 + a[9] * b2 + a[13] * b3;
                r[c * 4 + 2] = a[2] * b0 + a[6] * b1 + a[10] * b2 + a[14] * b3;
                r[c * 4 + 3] = a[3] * b0 + a[7] * b1 + a[11] * b2 + a[15] * b3;
            }
        }

        /// <summary>r = m·T(x, y, z): only the last column changes. r may be m.</summary>
        internal static void MulTranslation(double[] m, double x, double y, double z, double[] r)
        {
            if (!ReferenceEquals(m, r)) Array.Copy(m, r, 16);
            for (int i = 0; i < 4; i++) r[12 + i] = m[i] * x + m[4 + i] * y + m[8 + i] * z + m[12 + i];
        }

        /// <summary>r = inverse(m). False (r untouched) when m is singular or not finite. r must not be m.</summary>
        internal static bool Invert(double[] m, double[] r)
        {
            double a00 = m[0], a01 = m[1], a02 = m[2], a03 = m[3], a10 = m[4], a11 = m[5], a12 = m[6], a13 = m[7],
                   a20 = m[8], a21 = m[9], a22 = m[10], a23 = m[11], a30 = m[12], a31 = m[13], a32 = m[14], a33 = m[15];
            double b00 = a00 * a11 - a01 * a10, b01 = a00 * a12 - a02 * a10, b02 = a00 * a13 - a03 * a10,
                   b03 = a01 * a12 - a02 * a11, b04 = a01 * a13 - a03 * a11, b05 = a02 * a13 - a03 * a12,
                   b06 = a20 * a31 - a21 * a30, b07 = a20 * a32 - a22 * a30, b08 = a20 * a33 - a23 * a30,
                   b09 = a21 * a32 - a22 * a31, b10 = a21 * a33 - a23 * a31, b11 = a22 * a33 - a23 * a32;
            double det = b00 * b11 - b01 * b10 + b02 * b09 + b03 * b08 - b04 * b07 + b05 * b06;
            if (det == 0 || double.IsNaN(det) || double.IsInfinity(det)) return false;
            double d = 1.0 / det;
            r[0] = (a11 * b11 - a12 * b10 + a13 * b09) * d;
            r[1] = (a02 * b10 - a01 * b11 - a03 * b09) * d;
            r[2] = (a31 * b05 - a32 * b04 + a33 * b03) * d;
            r[3] = (a22 * b04 - a21 * b05 - a23 * b03) * d;
            r[4] = (a12 * b08 - a10 * b11 - a13 * b07) * d;
            r[5] = (a00 * b11 - a02 * b08 + a03 * b07) * d;
            r[6] = (a32 * b02 - a30 * b05 - a33 * b01) * d;
            r[7] = (a20 * b05 - a22 * b02 + a23 * b01) * d;
            r[8] = (a10 * b10 - a11 * b08 + a13 * b06) * d;
            r[9] = (a01 * b08 - a00 * b10 - a03 * b06) * d;
            r[10] = (a30 * b04 - a31 * b02 + a33 * b00) * d;
            r[11] = (a21 * b02 - a20 * b04 - a23 * b00) * d;
            r[12] = (a11 * b07 - a10 * b09 - a12 * b06) * d;
            r[13] = (a00 * b09 - a01 * b07 + a02 * b06) * d;
            r[14] = (a31 * b01 - a30 * b03 - a32 * b00) * d;
            r[15] = (a20 * b03 - a21 * b01 + a22 * b00) * d;
            return true;
        }

        static void ToFloat(double[] s, float[] d) { for (int i = 0; i < 16; i++) d[i] = (float)s[i]; }

        static void Identity(float[] d) { for (int i = 0; i < 16; i++) d[i] = (i % 5 == 0) ? 1f : 0f; }

        static bool Same(double[] a, double[] b)
        {
            for (int i = 0; i < 16; i++) if (a[i] != b[i]) return false;
            return true;
        }

        /// <summary>
        /// The two matrices the resolve pass uses (Prepare), as doubles:
        ///   reproj    = Pprev·Vprev·T(delta)·inverse(PcurJit·Vcur)
        ///   reprojRot = Pprev·Rprev·inverse(PcurJit·Rcur), R = V without its translation (for depth == 1: the sky)
        /// Applied to a pixel's JITTERED ndc (uv*2-1, depth*2-1, 1) they give the previous frame's UNJITTERED clip
        /// position of what that pixel shows. delta = CameraPos_cur - CameraPos_prev: positions are relative to the
        /// camera position, so the same world point was at rel + delta last frame.
        /// False if PcurJit·Vcur can't be inverted (the outputs are untouched).
        /// </summary>
        internal static bool BuildReproj(double[] projPrevUnjit, double[] viewPrev, double dx, double dy, double dz,
            double[] projCurJit, double[] viewCur, double[] reproj, double[] reprojRot)
        {
            Mul(projCurJit, viewCur, t0);
            if (!Invert(t0, t1)) return false;                 // t1 = inverse(PcurJit·Vcur)
            Mul(projPrevUnjit, viewPrev, t0);                  // t0 = Pprev·Vprev
            MulTranslation(t0, dx, dy, dz, t2);                // t2 = Pprev·Vprev·T(delta)

            // rotation only: a direction is the same in both frames whatever the camera did, and whatever offset the
            // third-person camera adds inside the view matrix
            Array.Copy(viewCur, t3, 16); t3[12] = t3[13] = t3[14] = 0;
            Mul(projCurJit, t3, t0);
            if (!Invert(t0, t4)) return false;                 // t4 = inverse(PcurJit·Rcur)
            Array.Copy(viewPrev, t3, 16); t3[12] = t3[13] = t3[14] = 0;
            Mul(projPrevUnjit, t3, t0);                        // t0 = Pprev·Rprev

            Mul(t2, t1, reproj);
            Mul(t0, t4, reprojRot);
            return true;
        }

        static readonly double[] t0 = new double[16], t1 = new double[16], t2 = new double[16], t3 = new double[16], t4 = new double[16];

        // ------------------------------------------------------------ the ring MatricesFor reads
        // Frames kept. The GUI needs the frame on screen, FrameState.Lag (1 or 2) frames back; 8 leaves room.
        internal const int RingSize = 8;
        static readonly long[] ringFrame = NewRingFrames();
        static readonly double[][] ringProj = NewRing(), ringView = NewRing();

        static long[] NewRingFrames() { var a = new long[RingSize]; for (int i = 0; i < RingSize; i++) a[i] = -1; return a; }
        static double[][] NewRing() { var a = new double[RingSize][]; for (int i = 0; i < RingSize; i++) a[i] = new double[16]; return a; }

        static void RingStore(long frame, double[] projUnjit, double[] view)
        {
            int i = (int)(frame % RingSize);
            ringFrame[i] = frame;
            Array.Copy(projUnjit, ringProj[i], 16);
            if (view != null) Array.Copy(view, ringView[i], 16);
        }

        static void RingClear() { for (int i = 0; i < RingSize; i++) ringFrame[i] = -1; }

        /// <summary>Unjittered main projection and view (as ClientMain.PerspectiveProjectionMat / PerspectiveViewMat) of an
        /// earlier world frame, from a ring of the last 8 frames. False if that frame isn't kept.
        /// The arrays belong to the ring: read them now, don't keep or change them.</summary>
        public static bool MatricesFor(long frame, out double[] projUnjit, out double[] view)
        {
            if (frame >= 0)
            {
                int i = (int)(frame % RingSize);
                if (ringFrame[i] == frame) { projUnjit = ringProj[i]; view = ringView[i]; return true; }
            }
            projUnjit = view = null;
            return false;
        }

        // ------------------------------------------------------------ per-frame state
        // Doubles behind FrameState's float copies: the resolve matrices are built from these.
        static readonly double[] pMainUnjit = new double[16], pMainJit = new double[16], pMainUnjitPrev = new double[16],
                                 pHandUnjit = new double[16], pHandUnjitPrev = new double[16],
                                 vCur = new double[16], vPrev = new double[16],
                                 reprojD = new double[16], reprojRotD = new double[16], pvD = new double[16];
        static float jitX, jitY;          // this frame's jitter, input pixels
        static int renderW, renderH;      // the size the jitter is scaled by (Primary)
        static bool jitterOn;             // the projection gets jitX/jitY this frame
        static bool mainSet;              // a main projection was recorded this frame
        static bool camSet;               // the camera was captured this frame
        static bool evaluated;            // this frame's history was judged (once both of the above are true)
        static bool prevOk;               // last frame has a main projection and a camera, and nothing cut it off
        static bool handPrevOk;           // last frame also had a hand projection
        static string pendingReset;       // a cut this file found; Jitter.cs passes it to Temporal.RequestReset
        internal static int ResetsRequested;
        internal static string LastResetReason;

        /// <summary>More than this many blocks of camera travel in one frame is a cut (teleport, dimension change).</summary>
        internal const double JumpBlocks = 8.0;
        /// <summary>A projection scale that changes by more than this factor in one frame is a cut. Smaller field of
        /// view changes are ordinary motion: the vectors are built with the previous frame's real projection.</summary>
        internal const double FovJumpRatio = 1.10;

        /// <summary>Frame start, part 1: next frame number, and what was current becomes previous.</summary>
        internal static void RollFrame()
        {
            FrameState.Frame++;
            prevOk = mainSet && camSet && evaluated;
            if (prevOk)
            {
                Array.Copy(pMainUnjit, pMainUnjitPrev, 16);
                Array.Copy(FrameState.ProjMainUnjit, FrameState.ProjMainUnjitPrev, 16);
                Array.Copy(vCur, vPrev, 16);
                Array.Copy(FrameState.ViewCur, FrameState.ViewPrev, 16);
                FrameState.PrevCamX = FrameState.CamX; FrameState.PrevCamY = FrameState.CamY; FrameState.PrevCamZ = FrameState.CamZ;
            }
            handPrevOk = prevOk && FrameState.HandValid;
            if (handPrevOk)
            {
                Array.Copy(pHandUnjit, pHandUnjitPrev, 16);
                Array.Copy(FrameState.ProjHandUnjit, FrameState.ProjHandUnjitPrev, 16);
            }
            FrameState.HandPrevValid = handPrevOk;
            FrameState.HandValid = false;
            FrameState.HistoryValid = false; // until this frame is judged
            mainSet = camSet = evaluated = false;
        }

        /// <summary>Frame start, part 2: this frame's jitter. apply = false leaves the projection as the game built it
        /// (jx, jy are then reported as 0).</summary>
        internal static void SetFrameJitter(float jx, float jy, int inW, int inH, bool apply)
        {
            apply &= inW > 0 && inH > 0;
            jitterOn = apply;
            jitX = apply ? jx : 0f; jitY = apply ? jy : 0f;
            renderW = inW; renderH = inH;
            FrameState.JitterPxX = jitX; FrameState.JitterPxY = jitY;
            FrameState.JitterUvX = apply ? jitX / inW : 0f;
            FrameState.JitterUvY = apply ? jitY / inH : 0f;
        }

        /// <summary>
        /// Called with ClientMain.PMatrix.Top right after the game built a perspective projection into it
        /// (Set3DProjection). Keeps the unjittered matrix, adds this frame's jitter to <paramref name="top"/> in place
        /// and keeps the float copy the game will hand the shaders (get_CurrentProjectionMatrix casts each element).
        /// main: the camera's own field of view; otherwise the first-person hand's.
        /// </summary>
        internal static void RecordProjection(double[] top, bool main)
        {
            if (main)
            {
                bool changed = !mainSet || !Same(top, pMainUnjit);
                Array.Copy(top, pMainUnjit, 16);
                ToFloat(top, FrameState.ProjMainUnjit);
                if (jitterOn) ApplyToProjection(top, jitX * signX, jitY * signY, renderW, renderH);
                Array.Copy(top, pMainJit, 16);
                ToFloat(top, FrameState.ProjMainJit);
                mainSet = true;
                if (changed && camSet) Finish();
            }
            else
            {
                Array.Copy(top, pHandUnjit, 16);
                ToFloat(top, FrameState.ProjHandUnjit);
                if (jitterOn) ApplyToProjection(top, jitX * signX, jitY * signY, renderW, renderH);
                ToFloat(top, FrameState.ProjHandJit);
                FrameState.HandValid = true;
                if (camSet && evaluated) FinishHand();
            }
        }

        // +1. Test builds can flip a sign to see the doubled edges a wrong convention gives (Jitter.DebugFlip).
        static float signX = 1f, signY = 1f;

        /// <summary>
        /// Called once per frame after the game updated its camera (stage Before) and before anything is drawn into
        /// Primary. viewOrigin = MainCamera.CameraMatrixOrigin (the view the world is drawn with, relative to
        /// cam = EntityPlayer.CameraPos); guiView = ClientMain.PerspectiveViewMat (absolute, what the GUI projects with).
        /// </summary>
        internal static void CaptureCamera(double[] viewOrigin, double camX, double camY, double camZ, float zNear, float zFar, double[] guiView)
        {
            Array.Copy(viewOrigin, vCur, 16);
            ToFloat(viewOrigin, FrameState.ViewCur);
            FrameState.CamX = camX; FrameState.CamY = camY; FrameState.CamZ = camZ;
            FrameState.ZNear = zNear; FrameState.ZFar = zFar;
            if (guiView != null) Array.Copy(guiView, guiViewCur, 16); else Array.Copy(viewOrigin, guiViewCur, 16);
            camSet = true;
            if (mainSet) Finish();
        }

        static readonly double[] guiViewCur = new double[16];

        /// <summary>
        /// The upscaler dropped its history (Temporal.ResetHistories, when a reset is consumed at submit).
        /// Before this frame was judged: the frame gets no history. After (the usual case, the submit comes at the end
        /// of the frame): nothing to drop. That frame is the first of the upscaler's new history, its camera is exactly
        /// what the next frame's vectors must point back to, so the next frame keeps HistoryValid. The reset frame
        /// itself has HistoryValid false whenever the reset was requested before it was judged (Finish checks
        /// FrameState.ResetPending), and its vectors are ignored by the upscaler either way.
        /// </summary>
        internal static void InvalidateHistory()
        {
            if (evaluated) return;
            prevOk = handPrevOk = false;
            FrameState.HandPrevValid = false;
        }

        /// <summary>Forgets everything (world change, feature switched off).</summary>
        internal static void ClearHistory()
        {
            prevOk = handPrevOk = mainSet = camSet = evaluated = false;
            FrameState.HistoryValid = false;
            FrameState.HandValid = FrameState.HandPrevValid = false;
            RingClear();
        }

        // Both the main projection and the camera are known: judge the history once, then (re)build what depends on them.
        static void Finish()
        {
            if (!evaluated)
            {
                evaluated = true;
                bool valid = prevOk;
                if (valid)
                {
                    double dx = FrameState.CamX - FrameState.PrevCamX, dy = FrameState.CamY - FrameState.PrevCamY, dz = FrameState.CamZ - FrameState.PrevCamZ;
                    double d2 = dx * dx + dy * dy + dz * dz;
                    if (!(d2 <= JumpBlocks * JumpBlocks)) { valid = false; pendingReset = "camera jump"; }
                    else if (ScaleJump(pMainUnjit[0], pMainUnjitPrev[0]) || ScaleJump(pMainUnjit[5], pMainUnjitPrev[5])) { valid = false; pendingReset = "fov jump"; }
                }
                if (FrameState.ResetPending) valid = false; // this frame starts a new history in the upscaler anyway
                if (!valid)
                {
                    // no usable previous frame: make it equal to this one, so every consumer computes zero motion
                    Array.Copy(pMainUnjit, pMainUnjitPrev, 16);
                    Array.Copy(FrameState.ProjMainUnjit, FrameState.ProjMainUnjitPrev, 16);
                    Array.Copy(vCur, vPrev, 16);
                    Array.Copy(FrameState.ViewCur, FrameState.ViewPrev, 16);
                    FrameState.PrevCamX = FrameState.CamX; FrameState.PrevCamY = FrameState.CamY; FrameState.PrevCamZ = FrameState.CamZ;
                    handPrevOk = false;
                    FrameState.HandPrevValid = false;
                }
                FrameState.HistoryValid = valid;
            }
            else if (!FrameState.HistoryValid)
            {
                // the main projection changed again in a frame without history: previous follows current
                Array.Copy(pMainUnjit, pMainUnjitPrev, 16);
                Array.Copy(FrameState.ProjMainUnjit, FrameState.ProjMainUnjitPrev, 16);
            }

            double ddx = FrameState.CamX - FrameState.PrevCamX, ddy = FrameState.CamY - FrameState.PrevCamY, ddz = FrameState.CamZ - FrameState.PrevCamZ;
            FrameState.CamDelta[0] = (float)ddx; FrameState.CamDelta[1] = (float)ddy; FrameState.CamDelta[2] = (float)ddz;

            Mul(pMainUnjitPrev, vPrev, pvD);
            ToFloat(pvD, FrameState.PrevViewProjMain);

            if (BuildReproj(pMainUnjitPrev, vPrev, ddx, ddy, ddz, pMainJit, vCur, reprojD, reprojRotD))
            {
                ToFloat(reprojD, FrameState.Reproj);
                ToFloat(reprojRotD, FrameState.ReprojRot);
            }
            else
            {
                // can't happen with the game's matrices; if it does, say "no history" rather than hand out garbage
                Identity(FrameState.Reproj); Identity(FrameState.ReprojRot);
                FrameState.HistoryValid = false;
            }

            RingStore(FrameState.Frame, pMainUnjit, guiViewCur);
            if (FrameState.HandValid) FinishHand();
        }

        // PrevViewProjHand. Without a hand projection from last frame (first frame in first person), this frame's own is
        // the best stand-in: the hand's field of view is a setting, it doesn't change from frame to frame.
        static void FinishHand()
        {
            if (!handPrevOk)
            {
                Array.Copy(pHandUnjit, pHandUnjitPrev, 16);
                Array.Copy(FrameState.ProjHandUnjit, FrameState.ProjHandUnjitPrev, 16);
            }
            Mul(pHandUnjitPrev, vPrev, pvD);
            ToFloat(pvD, FrameState.PrevViewProjHand);
        }

        static bool ScaleJump(double cur, double prev)
        {
            if (prev == 0 || cur == 0) return prev != cur;
            double r = Math.Abs(cur / prev);
            return !(r <= FovJumpRatio && r >= 1.0 / FovJumpRatio);
        }

        /// <summary>The cut reason found since the last call, or null. Jitter.cs turns it into Temporal.RequestReset.</summary>
        internal static string TakePendingReset()
        {
            string r = pendingReset;
            pendingReset = null;
            if (r != null) { ResetsRequested++; LastResetReason = r; }
            return r;
        }
    }
}
