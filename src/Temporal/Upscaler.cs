using System;

namespace MacDisplay.Temporal
{
    // The upscaler seam: everything above it (Frame, Jitter, Prepare) talks to IUpscaleBackend and the
    // static Upscaler only. Nothing outside the backends below knows how the upscale is made (MetalFX through a GL
    // handoff, a temporal upscaler written in GLSL, ...). A new backend is one more class and one more line in
    // Upscaler.Candidates; Frame, Jitter and Prepare don't change.
    //
    // Two kinds of backend work behind the same calls, told apart by Lag:
    //  - pipelined (Lag 1 or 2, MetalFX): AcquireOutput after Submit returns the upscale of the submission made Lag
    //    submissions earlier, and 0 for the first Lag submissions after Configure;
    //  - immediate (Lag 0, a GL backend): AcquireOutput returns the upscale of the submission just made.
    // The frame order is always Submit, then AcquireOutput, once each per world frame. OutputLedger (UpscalerLedger.cs)
    // keeps track of which world frame the returned texture holds, and of cuts.
    //
    // The immediate path is the one that ships first (a temporal upscaler in GLSL, class TaauBackend, TaauBackend): its
    // output is this frame's, so FrameState.OutputFrame is the current frame, nothing is held back after a cut, and
    // the GUI needs no older matrices. The delayed path stays for a backend that needs it.
    //
    // What a backend gets: Configure gives the input and output sizes; each frame UpscaleInputs gives the finished
    // low-res colour, the depth, the resolved motion and reactive textures, the jitter in input pixels, the
    // reset flag and the frame number. It keeps its own history. It hands back a texture at output size
    // (AcquireOutput), and may also draw that picture itself into the window (DrawOutput), which saves the copy.

    /// <summary>One frame's inputs, all GL_TEXTURE_2D at render size.</summary>
    public struct UpscaleInputs
    {
        public uint ColorTex, DepthTex, MotionTex, ReactiveTex;
        /// <summary>Input-pixel jitter applied this frame (FrameState.JitterPxX/Y).</summary>
        public float JitterX, JitterY;
        /// <summary>Drop the history: first frame, cut, resize, settings change. Upscaler.Submit fills this in.</summary>
        public bool Reset;
        /// <summary>FrameState.Frame of this picture (for backends that keep their own per-frame state).</summary>
        public long Frame;
    }

    public interface IUpscaleBackend
    {
        string Name { get; }
        /// <summary>False if this backend can't run on this Mac or failed (Reason says why).</summary>
        bool Supported { get; }
        string Reason { get; }
        /// <summary>True if the picture is built from several jittered frames. Only then do the projection jitter, the
        /// texture LOD bias and the replacement of FXAA make sense; a backend that returns false (the bilinear stand-in)
        /// wants none of them.</summary>
        bool Accumulates { get; }
        /// <summary>Submissions between Submit and the matching AcquireOutput: 0 for an immediate backend. Valid after Configure.</summary>
        int Lag { get; }
        /// <summary>(Re)creates for these sizes; lag is the wanted pipelining depth, which the backend may ignore
        /// (see Lag). The next Submit must have Reset = true.</summary>
        bool Configure(int inW, int inH, int outW, int outH, int lag);
        /// <summary>The jitter this backend wants for world frame n, in input pixels, [-0.5, 0.5).</summary>
        void JitterFor(uint frameIndex, out float jx, out float jy);
        /// <summary>Hands one frame's inputs over. Never blocks on the GPU. Leaves the GL state as it found it.</summary>
        bool Submit(in UpscaleInputs f);
        /// <summary>GL texture (output size) with the upscale of the submission made Lag submissions before the last
        /// one, or 0 if there is none yet. Must be called after every accepted Submit, also when its result is not
        /// shown: a pipelined backend frees that frame's buffers here.</summary>
        uint AcquireOutput();
        /// <summary>True if AcquireOutput returns a GL_TEXTURE_RECTANGLE (texelFetch at gl_FragCoord.xy), false for GL_TEXTURE_2D.</summary>
        bool OutputIsRectangle { get; }
        /// <summary>Cost report for .mefx stats: render-thread wait ms, backend GPU ms (as reported), frames in flight.</summary>
        void Cost(out float waitMs, out float gpuMs, out int inFlight);
        void Destroy();

        /// <summary>Optional. Draws the picture the last AcquireOutput returned into the framebuffer that is bound,
        /// 1:1, in one fullscreen pass: the caller has bound the window's framebuffer and set the viewport to
        /// (0, 0, outW, outH). Everything else of the GL state must be left as found. Return false without drawing
        /// if this backend doesn't do it; Frame then draws the AcquireOutput texture through Prepare.Present.
        /// A backend whose last pass can write straight to the window (a sharpen pass, say) saves a full-size copy
        /// this way. Not called while a debug view is on, or when there is no output to show.</summary>
        bool DrawOutput(int outW, int outH) => false;
    }

    /// <summary>MetalFX temporal scaling through libvsupscale (Native): pipelined, lag 1 or 2.</summary>
    public sealed class MetalFxBackend : IUpscaleBackend
    {
        IntPtr handle;
        int inW, inH, outW, outH;

        public string Name => "MetalFX temporal";
        public bool Supported => Native.Load();
        public string Reason => Native.Reason ?? Native.LastError();
        public bool Accumulates => true;
        public int Lag { get; private set; } = Mefx.DefaultLag;
        public bool OutputIsRectangle => true;

        public bool Configure(int inW, int inH, int outW, int outH, int lag)
        {
            if (!Native.Load()) return false;
            lag = lag <= 1 ? 1 : 2; // the library has two or three buffer sets
            var d = new Native.Desc
            {
                InputWidth = inW, InputHeight = inH, OutputWidth = outW, OutputHeight = outH, Lag = lag,
                MotionSource = 1,   // Prepare's resolve supplies RG16F prevUV - curUV
                DepthReversed = 0,  // the game's depth: near 0, far 1
                ReactiveMask = 1,   // Prepare's resolve supplies the R8 mask
            };
            // a new size keeps the library's helper thread and context (vsu_resize); a new lag changes the number of
            // buffer sets, so that goes through destroy and create
            bool ok = handle != IntPtr.Zero && lag == Lag && Native.Resize(handle, d) == 0;
            if (!ok)
            {
                if (handle != IntPtr.Zero) { Native.Destroy(handle); handle = IntPtr.Zero; }
                handle = Native.Create(d);
                ok = handle != IntPtr.Zero;
            }
            if (!ok) return false;
            Lag = lag;
            this.inW = inW; this.inH = inH; this.outW = outW; this.outH = outH;
            return true;
        }

        public void JitterFor(uint frameIndex, out float jx, out float jy)
        {
            if (handle != IntPtr.Zero) Native.Jitter(handle, frameIndex, out jx, out jy);
            else Jitter.Sequence(frameIndex, Jitter.PhaseCount(inW, outW), out jx, out jy); // the same sequence (README "Jitter")
        }

        public bool Submit(in UpscaleInputs f)
        {
            if (handle == IntPtr.Zero) return false;
            var n = new Native.FrameIn
            {
                ColorTex = f.ColorTex, DepthTex = f.DepthTex, MotionTex = f.MotionTex, ReactiveTex = f.ReactiveTex,
                JitterX = f.JitterX, JitterY = f.JitterY,
                Reset = f.Reset ? 1 : 0,
                // ViewProj / PrevViewProj stay zero: they are only read with MotionSource 0
            };
            return Native.Submit(handle, ref n) == 0;
        }

        public uint AcquireOutput() => Native.AcquireOutput(handle);
        public void Cost(out float waitMs, out float gpuMs, out int inFlight) => Native.Stats(handle, out waitMs, out gpuMs, out inFlight);
        public void Destroy() { Native.Destroy(handle); handle = IntPtr.Zero; }
    }

    /// <summary>Owns the active backend. Frame calls Submit and Acquire once per world frame.</summary>
    public static class Upscaler
    {
        // In order of preference. This list and EnsureConfigured are the only places that know which backends exist.
        static readonly (string Code, Func<IUpscaleBackend> Make)[] Candidates =
        {
            // The temporal upscaler written in GLSL: immediate, the default. It lives in its own files and is
            // looked up by name, so this file builds with or without it; without it the entry is skipped.
            ("taau", () => ByName("MacDisplay.Temporal.TaauBackend")),
            ("metalfx", () => new MetalFxBackend()),
            ("bilinear", () => new BilinearBackend()),
        };

        static IUpscaleBackend ByName(string typeName)
        {
            Type t = typeof(Upscaler).Assembly.GetType(typeName);
            return t == null ? null : Activator.CreateInstance(t) as IUpscaleBackend;
        }

        const int MaxFailures = 3;

        static readonly OutputLedger ledger = new OutputLedger();
        static string code;                  // Candidates code of Backend
        static string broken, brokenWhy;     // a backend that failed while running; not picked again until Shutdown or Force
        static int cfgInW, cfgInH, cfgOutW, cfgOutH, cfgLag;
        static int failures;
        static long resets, shownRaw;
        static string lastReset;
        static bool envRead;
        static string forced;

        public static IUpscaleBackend Backend { get; private set; }

        /// <summary>True once a backend is configured for the current sizes.</summary>
        public static bool Ready { get; private set; }

        /// <summary>Why there is no ready backend (null while Ready).</summary>
        public static string Reason { get; private set; } = "not set up yet";

        /// <summary>See IUpscaleBackend.Accumulates. False without a backend.</summary>
        public static bool Accumulates => Ready && Backend != null && Backend.Accumulates;

        /// <summary>Whether FrameState.OutputTex is a GL_TEXTURE_RECTANGLE (true) or a GL_TEXTURE_2D (false).</summary>
        public static bool OutputIsRectangle => Backend != null && Backend.OutputIsRectangle;

        /// <summary>Backend codes Force accepts.</summary>
        public static string BackendCodes => string.Join("|", Array.ConvertAll(Candidates, c => c.Code));

        /// <summary>The backend picked by hand, or null: the first backend that accumulates and works.
        /// Starts from the environment variable MEFX_BACKEND, then from the setting TemporalBackend.</summary>
        public static string Forced
        {
            get
            {
                if (!envRead)
                {
                    envRead = true;
                    try { forced = Normalise(Environment.GetEnvironmentVariable("MEFX_BACKEND")); } catch { }
                    // STAND-IN: Settings has no TemporalBackend yet. Until
                    // it has, this finds nothing and the choice is automatic; once it has, "auto" or a backend code.
                    try { forced ??= Normalise(Core.S?.GetType().GetProperty("TemporalBackend")?.GetValue(Core.S) as string); } catch { }
                }
                return forced;
            }
        }

        /// <summary>Frames the world picture on screen trails the frame being drawn: 0 with an immediate backend.</summary>
        public static int Lag => Ready && Backend != null ? Backend.Lag : 0;

        /// <summary>The sentence about latency for the settings dialog: empty with an immediate backend.</summary>
        public static string LatencyNote
        {
            get
            {
                int lag = Lag;
                return lag <= 0 ? "" : $"The world image shows up about {(lag == 1 ? "one frame" : lag == 2 ? "two frames" : lag + " frames")} later than without it (the HUD doesn't), which keeps the GPU from waiting.";
            }
        }

        /// <summary>For the harness: read the environment and the setting again at the next Forced.</summary>
        internal static void RereadForced() { envRead = false; forced = null; }

        static string Normalise(string name)
        {
            name = name?.Trim().ToLowerInvariant();
            if (string.IsNullOrEmpty(name) || name == "auto") return null;
            foreach (var c in Candidates) if (c.Code == name) return name;
            return null;
        }

        /// <summary>Picks a backend by code ("auto" or null: back to automatic). Takes effect at the next
        /// EnsureConfigured, so rebuild the framebuffers afterwards (Frame.Rebuild()). False for an unknown code.</summary>
        public static bool Force(string name)
        {
            string n = Normalise(name);
            name = name?.Trim().ToLowerInvariant();
            if (n == null && !string.IsNullOrEmpty(name) && name != "auto") return false;
            envRead = true;
            forced = n;
            broken = brokenWhy = null;
            return true;
        }

        /// <summary>True if the ready backend is set up for exactly these sizes.</summary>
        public static bool Matches(int inW, int inH, int outW, int outH) =>
            Ready && inW == cfgInW && inH == cfgInH && outW == cfgOutW && outH == cfgOutH;

        /// <summary>Picks and configures the backend for these sizes (call on rebuild/resize). False = use the game's blit.
        ///
        /// Without Force, only a backend that accumulates is picked. The stand-in (BilinearBackend) is never picked on
        /// its own: while the upscaler is engaged the picture is jittered and FXAA is replaced, which only a temporal
        /// backend makes up for. When no temporal backend works, the answer is false and the game's own blit draws
        /// the frame, with the player's settings untouched.</summary>
        public static bool EnsureConfigured(int inW, int inH, int outW, int outH)
        {
            if (inW <= 0 || inH <= 0 || outW <= 0 || outH <= 0) return NotReady("the window has no size");
            // Resolution above 100% (and mega screenshots): the game's blit scales down; nothing to upscale.
            // The backend is kept as it is, so coming back to the old size costs nothing.
            if (inW > outW || inH > outH) return NotReady("Resolution is above 100%");

            string want = Forced;
            int lag = Core.S.TemporalLag;
            if (Backend != null && (want == null ? Backend.Accumulates : code == want) && code != broken &&
                inW == cfgInW && inH == cfgInH && outW == cfgOutW && outH == cfgOutH && lag == cfgLag)
            {
                Ready = true;
                Reason = null;
                return true;
            }

            string why = null;
            foreach (var c in Candidates)
            {
                if (want != null && c.Code != want) continue;
                if (want == null && c.Code == broken) { why = Join(why, brokenWhy); continue; }
                IUpscaleBackend b = code == c.Code && Backend != null ? Backend : null; // same kind: let it resize
                bool isNew = b == null;
                try
                {
                    b ??= c.Make();
                    if (b == null) { if (want != null) why = Join(why, $"this build has no '{c.Code}' backend"); continue; }
                    if (want == null && !b.Accumulates) continue;
                    if (!b.Supported) { why = Join(why, $"{b.Name}: {b.Reason}"); continue; }
                    if (isNew) DestroyBackend(); // free the other kind's buffers before this one allocates
                    if (b.Configure(inW, inH, outW, outH, lag))
                    {
                        Backend = b;
                        code = c.Code;
                        cfgInW = inW; cfgInH = inH; cfgOutW = outW; cfgOutH = outH; cfgLag = lag;
                        ledger.Configure(b.Lag);
                        // A backend that kept its output-size history across a
                        // render-size-only change (TaauBackend, dynamic resolution) needs no cut on the next submission
                        if (b is TaauBackend && TaauBackend.KeptHistoryPending) ledger.KeepHistory();
                        FrameState.Lag = b.Lag;
                        failures = 0;
                        broken = brokenWhy = null;
                        Ready = true;
                        Reason = null;
                        Core.Log($"Temporal upscaling: {b.Name}, {inW}x{inH} to {outW}x{outH}, lag {b.Lag}");
                        return true;
                    }
                    why = Join(why, $"{b.Name}: {b.Reason ?? "couldn't be set up"}");
                }
                catch (Exception e) { why = Join(why, $"{c.Code}: {e.Message}"); }
                // it failed: drop it (also when it was the running one, whose state is unknown now)
                try { b?.Destroy(); } catch { }
                if (!isNew) { Backend = null; code = null; }
            }
            return NotReady(why ?? "no temporal upscaler is available");
        }

        static string Join(string a, string b) => a == null ? b : b == null ? a : a + "; " + b;

        static bool NotReady(string why)
        {
            if (Ready || Reason != why) Core.Log("Temporal upscaling not in use: " + why);
            Ready = false;
            Reason = why;
            ledger.Skipped();
            return false;
        }

        /// <summary>Submits this frame's inputs (consumes FrameState.ResetPending, calling Temporal.ResetHistories).
        /// False: nothing was submitted; show this frame's own colour.</summary>
        public static bool Submit(in UpscaleInputs f)
        {
            var b = Backend;
            if (b == null || !Ready) { ledger.Skipped(); return false; }
            bool reset = ledger.WantsReset(f.Reset || FrameState.ResetPending);
            UpscaleInputs g = f;
            g.Reset = reset;
            bool ok;
            try { ok = b.Submit(in g); }
            catch (Exception e) { ok = false; Core.Log("Temporal upscaling: submit failed: " + e.Message); }
            if (!ok)
            {
                ledger.Skipped(); // whatever is in flight no longer lines up: the next accepted submission is a cut
                if (++failures >= MaxFailures) Fail($"{b.Name} refused {failures} frames in a row" + (b.Reason != null ? ": " + b.Reason : ""));
                return false;
            }
            failures = 0;
            ledger.Submitted(FrameState.Frame, reset);
            if (reset)
            {
                resets++;
                lastReset = FrameState.ResetPending ? FrameState.ResetReason : "a frame without a submission";
                FrameState.ResetPending = false;
                try { Temporal.ResetHistories(); }
                catch (Exception e) { Core.Log("Temporal upscaling: a history reset failed: " + e.Message); }
            }
            return true;
        }

        /// <summary>A world or menu frame went by without a submission (Frame calls this). The next one is a cut.</summary>
        public static void Skipped() => ledger.Skipped();

        /// <summary>After Submit: gets the output to show into FrameState.OutputTex/OutputFrame. 0 = show this frame's
        /// own colour (nothing ready yet, or what is ready was made before the last cut).</summary>
        public static uint Acquire()
        {
            uint tex = 0;
            long frame = FrameState.Frame;
            var b = Backend;
            if (b != null && Ready && ledger.AcquirePending)
            {
                // always called after an accepted submission, shown or not: a pipelined backend frees buffers here
                try { tex = b.AcquireOutput(); }
                catch (Exception e) { tex = 0; Fail("acquire failed: " + e.Message); }
                if (!ledger.Acquire(out long f)) tex = 0; // nothing yet, or made before the last cut: never shown
                else if (tex != 0) frame = f;
            }
            if (tex == 0) shownRaw++;
            FrameState.OutputTex = tex;
            FrameState.OutputFrame = frame;
            return tex;
        }

        /// <summary>After Acquire returned a texture, with the window's framebuffer bound and its viewport set: lets
        /// the backend draw that picture itself. False: the caller draws the texture (Prepare.Present).</summary>
        public static bool DrawOutput(int outW, int outH)
        {
            var b = Backend;
            if (b == null || !Ready || FrameState.OutputTex == 0) return false;
            try { return b.DrawOutput(outW, outH); }
            catch (Exception e) { Fail("drawing the output failed: " + e.Message); return false; }
        }

        /// <summary>The running backend stopped working: back to the game's own blit until the next Shutdown or Force.</summary>
        static void Fail(string why)
        {
            broken = code;
            brokenWhy = why;
            DestroyBackend(); // its buffers are of no use any more
            NotReady(why);
        }

        static void DestroyBackend()
        {
            try { Backend?.Destroy(); } catch { }
            Backend = null;
            code = null;
        }

        public static void Shutdown()
        {
            DestroyBackend();
            Ready = false;
            Reason = "switched off";
            broken = brokenWhy = null;
            failures = 0;
            cfgInW = cfgInH = cfgOutW = cfgOutH = cfgLag = 0;
            ledger.Configure(0);
            FrameState.Engaged = false;
            FrameState.OutputTex = 0;
        }

        /// <summary>The jitter for a world frame from the backend in use, or the shared sequence without one.</summary>
        public static void JitterFor(long frame, int inW, int outW, out float jx, out float jy)
        {
            var b = Backend;
            if (b != null && Ready) b.JitterFor((uint)frame, out jx, out jy);
            else Jitter.Sequence(frame, Jitter.PhaseCount(inW, outW), out jx, out jy);
        }

        public static string Stats()
        {
            var b = Backend;
            if (b == null) return "Upscaler: none (" + Reason + ")" + (Forced != null ? ", forced " + Forced : "");
            float wait = 0, gpu = 0; int inFlight = 0;
            try { b.Cost(out wait, out gpu, out inFlight); } catch { }
            string s = $"Upscaler: {b.Name}{(Forced != null ? " (forced)" : "")}, {cfgInW}x{cfgInH} to {cfgOutW}x{cfgOutH}, lag {b.Lag}, " +
                       (Ready ? "ready" : "not in use: " + Reason);
            s += $"\nUpscaler: render thread waited {wait:0.00} ms, GPU {gpu:0.00} ms as the backend reports it" +
                 (b is MetalFxBackend ? " (MetalFX's real cost is about 2.3x that)" : "") + $", {inFlight} in flight";
            s += $"\nUpscaler: {ledger.Submits} frames submitted, {resets} history resets" + (lastReset != null ? $" (last: {lastReset})" : "") +
                 $", {shownRaw} frames shown without upscaling";
            return s;
        }
    }
}
