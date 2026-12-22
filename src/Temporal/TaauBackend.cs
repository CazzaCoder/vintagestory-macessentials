using System;
using System.Diagnostics;
using System.Globalization;
using System.Text;
using OpenTK.Graphics.OpenGL;

namespace MacDisplay.Temporal
{
    // The temporal upscaler written in GLSL ("TAAU"), the default backend behind the seam in Upscaler.cs.
    // Shaders: Shaders/mefx-taau-resolve.fsh, mefx-taau-rcas.fsh, mefx-taau-depth.fsh, with Prepare's mefx-fullscreen.vsh.
    // They are the measured spike's shaders;
    // what differs from the spike's files is listed at the top of mefx-taau-resolve.fsh.
    //
    // Immediate (Lag 0): the picture on screen is this frame's. Per world frame, in the game's own GL context:
    //   Submit        resolve, at output size: this frame's low-res colour, depth, motion and reactive mask plus last
    //                 frame's history and depth -> this frame's history (RGBA16F, alpha = accumulated weight);
    //                 then a copy of this frame's depth (input size, R32F) for the next frame's disocclusion test
    //   AcquireOutput this frame's history texture: the finished picture before sharpening (rgb; alpha is the weight)
    //   DrawOutput    the sharpen pass (RCAS) from the history straight into the window, so no full-size copy is made
    // The history itself is never sharpened.
    //
    // It owns two history textures at output size (ping-pong), the depth copy, three programs, a vertex array, two
    // sampler objects and two timer queries. They are made in Configure (again on a new size) and deleted in Destroy
    // (feature switched off, another backend picked, a failure). Nothing here exists or runs before Upscaler makes
    // an instance, which only happens while the feature is on.
    //
    // Every call leaves the GL state as it found it. The game's textures are never modified: filtering comes from
    // this class's own sampler objects.
    public sealed class TaauBackend : IUpscaleBackend
    {
        // ------------------------------------------------------------ tunables (the spike's tuned defaults)
        //: about 30 variants scored on a still camera, two speeds, moving objects and thin
        // poles. Changed in the game with SetParam, never by a rebuild.
        public const float DefaultMaxAccum = 12f;        // frames of history a still pixel may hold
        public const float DefaultMaxAccumMoving = 1f;   // the same for a pixel moving 2 output px per frame or more; 2 -> 1 (spike: 2)
        public const float DefaultClipGamma = 2f;        // variance-clip box, in standard deviations, still pixels
        public const float DefaultClipGammaMoving = 1f;  // the same for a pixel moving 1 output px per frame or more
        public const float DefaultClipDamp = 3f;         // how strongly a far clip lowers the history weight
        public const float DefaultKernel2x = 1.0f;       // reconstruction kernel, output px, at 2x (ratio >= KernelSwitchRatio); 1.4 -> 1.0 (measuring: detail 0.78 -> 0.92 of native, same cost)
        public const float DefaultKernel = 1.0f;         // the same below 2x; 1.2 -> 1.0 (measuring: 67% detail 0.92 -> 1.00)
        public const float KernelSwitchRatio = 1.9f;     // the spike's rule: ratio >= 1.9 ? 1.4 : 1.2
        public const float DefaultSoftKernel = 0.75f;    // fallback kernel without history, input px
        public const float DefaultDisoccTol = 0.03f;     // relative depth difference that counts as disocclusion
        public const float DefaultSharpness = 0.8f;      // RCAS strength, 0..1
        public const float DefaultReactive = 1f;         // how much of the reactive mask is applied
        // sharpness in motion. The spike's values in the comments are what "same as the
        // spike" comparisons must set explicitly.
        public const float DefaultHistCubic = -0.75f;    // the history read's cubic 'a' (spike: -0.5, Catmull-Rom)
        public const float DefaultHistUnsharp = 0f;      // (1 + k) * cubic - k * bilinear history read (spike: 0)
        public const float DefaultSoftMix = 0.5f;        // cur = mix(soft, sharp, h * softmix) (spike: 0.5)
        public const float DefaultMotionSharpen = 0.1f;  // extra RCAS strength on pixels the camera moves across, at 2x; scaled by (ratio - 1) (spike: 0)
        public const float DefaultDilateTol = 0.05f;     // motion dilation only across depth edges above this (spike: 0 = always)

        sealed class Param
        {
            public readonly string Name, Help;
            public readonly float Default, Min, Max;
            public float Value;
            public Param(string name, float def, float min, float max, string help) { Name = name; Default = Value = def; Min = min; Max = max; Help = help; }
        }

        static readonly Param pMaxAccum = new Param("maxaccum", DefaultMaxAccum, 1f, 64f, "frames of history a still pixel may hold");
        static readonly Param pMaxAccumMoving = new Param("maxaccummoving", DefaultMaxAccumMoving, 0.5f, 64f, "the same at 2+ output px of motion per frame");
        static readonly Param pClipGamma = new Param("clipgamma", DefaultClipGamma, 0.25f, 8f, "history clip box in standard deviations, still pixels");
        static readonly Param pClipGammaMoving = new Param("clipgammamoving", DefaultClipGammaMoving, 0.25f, 8f, "the same at 1+ output px of motion per frame");
        static readonly Param pClipDamp = new Param("clipdamp", DefaultClipDamp, 0f, 20f, "how strongly a far clip lowers the history weight (anti-ghosting)");
        static readonly Param pKernel2x = new Param("kernel2x", DefaultKernel2x, 0.5f, 3f, "reconstruction kernel in output px at 2x and above");
        static readonly Param pKernel = new Param("kernel", DefaultKernel, 0.5f, 3f, "reconstruction kernel in output px below 2x");
        static readonly Param pSoftKernel = new Param("softkernel", DefaultSoftKernel, 0.3f, 2f, "fallback kernel without history, input px");
        static readonly Param pDisoccTol = new Param("disocctol", DefaultDisoccTol, 0.001f, 1f, "relative depth difference that counts as disocclusion");
        static readonly Param pSharpness = new Param("sharpness", DefaultSharpness, 0f, 1f, "RCAS sharpening strength");
        static readonly Param pReactive = new Param("reactive", DefaultReactive, 0f, 1f, "how much of the reactive mask is applied");
        static readonly Param pHistCubic = new Param("histcubic", DefaultHistCubic, -1.5f, 0f, "history read: the cubic's a (-0.5 Catmull-Rom; more negative = less blur per reprojection)");
        static readonly Param pHistUnsharp = new Param("histunsharp", DefaultHistUnsharp, 0f, 2f, "history read: k in (1+k) cubic - k bilinear (0 = off)");
        static readonly Param pSoftMix = new Param("softmix", DefaultSoftMix, 0.05f, 8f, "how fast this frame's reconstruction turns sharp as history builds (h x softmix)");
        static readonly Param pMotionSharpen = new Param("motionsharpen", DefaultMotionSharpen, 0f, 1f, "extra sharpen strength where the camera moves the picture, at 2x (x (ratio - 1); added to sharpness, at most 1)");
        static readonly Param pDilateTol = new Param("dilatetol", DefaultDilateTol, 0f, 1f, "motion dilation only across a depth edge of more than this (relative); 0 = always dilate");
        static readonly Param pTiming = new Param("timing", 0f, 0f, 1f, "1 = GPU timer queries around the passes on one frame in 32, 0 = none (default; FINAL: no queries unless asked for)");
        // the clip box once per render pixel (mefx-taau-box.fsh) for any tier, 1 = with the 2x2 current-frame read
        // (TAAU_LIGHT 2), 2 = with one filtered tap (TAAU_LIGHT 1). dropped for grainy foliage in the game; the
        // cause was GL state, not the design (see the box pass below). With that fixed, box 1 looks like full at actual
        // pixels (still and turning) and is 0.45 ms cheaper at 50%, so it is the default for every tier.
        // It runs only from ratio LightBoxRatio up (not at Native, where it is no cheaper).
        static readonly Param pBoxMode = new Param("box", 1f, 0f, 2f, "clip box per render pixel: 0 off, 1 with a 2x2 current read, 2 with one filtered tap");
        static readonly Param pTier = new Param("tier", 0f, 0f, TierCount - 1, "upscaler tier: 0 full, 1 balanced, 2 light (also by name: .mefx taau tier full|balanced|light)");
        static readonly Param[] parameters =
        {
            pMaxAccum, pMaxAccumMoving, pClipGamma, pClipGammaMoving, pClipDamp, pKernel2x, pKernel, pSoftKernel,
            pDisoccTol, pSharpness, pReactive, pTiming, pTier, pBoxMode,
            pHistCubic, pHistUnsharp, pSoftMix, pMotionSharpen, pDilateTol,
        };

        // ------------------------------------------------------------ tiers
        // What each tier compiles into the resolve (mefx-taau-resolve.fsh) and the history format it uses. Every tier
        // reads the packed per-render-pixel texture of Prepare's resolve when there is one (TAAU_PACKED 1), which moves
        // the depth dilation, the reprojection and the depth copy out of the output-size pass. "Native" is not a tier
        // of its own: at Resolution 100% each tier runs as temporal anti-aliasing only (ratio 1), and its cost there
        // is reported separately.
        sealed class TierSpec
        {
            public readonly string Name, Defines, Help;
            public readonly bool Rgb10;   // history RGB10_A2 (2-bit weight, TAAU_HISTORY_ALPHA 3) instead of RGBA16F
            public readonly string LightDefines; // with packed input at ratio >= LightBoxRatio: TAAU_LIGHT n + the box pass
            public bool Light => LightDefines != null;
            public TierSpec(string name, string defines, bool rgb10, string help, string lightDefines = null) { Name = name; Defines = defines; Rgb10 = rgb10; Help = help; LightDefines = lightDefines; }
        }
        const int TierCount = 3, BalancedTier = 1;
        /// <summary>The light tier's box pass and one-tap current frame only pay off when there are clearly fewer render
        /// pixels than output pixels; below this ratio (Native, 75%) it runs as balanced + bilinear history.</summary>
        const float LightBoxRatio = 1.4f;
        static readonly TierSpec[] tiers =
        {
            new TierSpec("full", "", false, "5-tap Catmull-Rom history, 3x3 neighbourhood, RGBA16F history (the upscaler as tuned)"),
            new TierSpec("balanced", "#define TAAU_HISTORY_ALPHA 3", true,
                "as full with an RGB10_A2 history and a 2-bit weight: in the game no faster than full on an M4 Pro (TFIN s1), a little softer"),
            new TierSpec("light", "#define TAAU_HISTORY_ALPHA 3\n#define TAAU_HIST_TAPS 1", true,
                "as balanced with one bilinear history read: the fastest (+3-4 points at 50%), visibly softer while the camera moves"),
        };

        /// <summary>Tier names, separated by '|', in order (the index is the 'tier' tunable's value).</summary>
        public static string TierNames => string.Join("|", Array.ConvertAll(tiers, t => t.Name));

        /// <summary>The upscaler tier in use from the next frame: "full" (default), "balanced" or "light". Setting an
        /// unknown name does nothing (use SetTier for the answer). For the settings dialog: a dropdown of
        /// TierNames bound to this property, saved as a setting and assigned again when the feature is switched on.</summary>
        public static string Tier
        {
            get => tiers[TierIndex].Name;
            set => SetTier(value);
        }

        /// <summary>One line per tier for the dialog's help text and .mefx: name, what it does.</summary>
        public static string TierHelp()
        {
            var s = new StringBuilder();
            foreach (TierSpec t in tiers) s.Append(t.Name).Append(": ").Append(t.Help).Append('\n');
            return s.ToString().TrimEnd('\n');
        }

        /// <summary>Sets the tier by name ("full", "balanced", "light") or index ("0".."2"). False if unknown.</summary>
        public static bool SetTier(string name)
        {
            name = name?.Trim().ToLowerInvariant();
            for (int i = 0; i < tiers.Length; i++)
                if (tiers[i].Name == name || i.ToString(CultureInfo.InvariantCulture) == name) return SetParam(pTier.Name, i);
            return false;
        }

        static int TierIndex => Math.Clamp((int)Math.Round(pTier.Value), 0, TierCount - 1);
        static int BoxMode => Math.Clamp((int)Math.Round(pBoxMode.Value), 0, 2);
        static int tuningVersion = 1; // bumped by SetParam; an instance uploads when its own copy is behind

        /// <summary>Names SetParam accepts, separated by '|'.</summary>
        public static string ParamNames => string.Join("|", Array.ConvertAll(parameters, p => p.Name));

        /// <summary>Sets a tunable by name; the value is clamped to the tunable's range, and NaN puts the tuned
        /// default back. Takes effect on the next frame, no rebuild. False for an unknown name.</summary>
        public static bool SetParam(string name, float value)
        {
            Param p = Find(name);
            if (p == null) return false;
            float v = float.IsNaN(value) ? p.Default : Math.Clamp(value, p.Min, p.Max);
            if (v != p.Value) { p.Value = v; tuningVersion++; }
            Prepare.PackDilateTol = pDilateTol.Value; // Prepare's packed resolve reads it every frame
            return true;
        }

        public static bool TryGetParam(string name, out float value)
        {
            Param p = Find(name);
            value = p?.Value ?? 0f;
            return p != null;
        }

        /// <summary>Every tunable back to its tuned default.</summary>
        public static void ResetParams()
        {
            foreach (Param p in parameters) if (p != pTier) p.Value = p.Default; // the tier is the player's choice, like the sharpness setting
            tuningVersion++;
            Prepare.PackDilateTol = pDilateTol.Value;
        }

        static Param Find(string name)
        {
            name = name?.Trim().ToLowerInvariant();
            foreach (Param p in parameters) if (p.Name == name) return p;
            return null;
        }

        /// <summary>The sharpen strength (RCAS), 0 = off .. 1. Default 0.8, as tuned in the spike. The player's
        /// setting (Settings.TemporalSharpness, the dialog's slider) is assigned here by Temporal.ApplySettings.</summary>
        public static float Sharpness
        {
            get => pSharpness.Value;
            set => SetParam(pSharpness.Name, value);
        }

        /// <summary>FINAL (WATER's moiré measurements): while true, the sharpen strength follows the render scale
        /// (AutoSharpness) instead of the player's setting. RCAS at the old fixed 0.8 raised texture contrast to
        /// 1.14-1.24x native and frame-to-frame change in motion to 1.30x, seen as flicker on stone and dark areas when
        /// flying forward; these values bring it to native level. Set from Settings.TemporalSharpnessAuto; .mefx taau
        /// sharpness &lt;v&gt; turns it off for the session, ".mefx taau sharpness auto" back on.</summary>
        public static bool SharpnessAuto = true;
        public const float OldDefaultSharpness = 0.8f;

        /// <summary>Anchored on the presets: 0.65 at Performance 50%, 0.62 at Balanced 62%, 0.50 at Quality 75%; linear
        /// between and beyond, clamped to 0.5..0.7 (so 58% gets 0.63, 67% 0.57, 75% and up 0.5). Measured on the user's
        /// save, WATER's flight, stone texture contrast vs native: 50% 0.97-1.00,
        /// 62% about 1.0 (0.58: 0.95-0.97, 0.65: 1.01-1.02), 75% 0.98-0.99; the old fixed 0.8 gave 1.13-1.22.</summary>
        public static float AutoSharpness(float scale)
        {
            float s = scale <= 0.62f ? 0.65f + (scale - 0.5f) * (-0.03f / 0.12f) : 0.62f + (scale - 0.62f) * (-0.12f / 0.13f);
            return Math.Clamp(s, 0.5f, 0.7f);
        }

        /// <summary>One line per tunable: value, default, range, meaning (for the .mefx command's help).</summary>
        public static string Params()
        {
            var c = CultureInfo.InvariantCulture;
            var s = new StringBuilder();
            foreach (Param p in parameters)
                s.Append(string.Format(c, "{0} = {1:0.###}{2} ({3:0.###}..{4:0.###}): {5}\n", p.Name, p.Value,
                    p.Value != p.Default ? string.Format(c, " (default {0:0.###})", p.Default) : "", p.Min, p.Max, p.Help));
            return s.ToString().TrimEnd('\n');
        }

        // ------------------------------------------------------------ what failed, kept across instances
        static bool versionChecked, versionOk;
        static string unsupported;   // why this backend can't run in this context at all (GL too old, shaders don't build)
        static TaauBackend current;  // the configured instance, for Stats()

        // ------------------------------------------------------------ GL objects
        sealed class ResolveProgram
        {
            public int Id, InSize, OutSize, Jitter, NearFar, Reproj, ReprojRot, Reset, MaxAccum, MaxAccumMoving, ClipGamma,
                       ClipGammaMoving, DisoccTol, SharpKernel, SoftKernel, ClipDamp, ReactiveScale,
                       HistCubic, HistUnsharp, SoftMix;
            public int AppliedTuning, AppliedSizes; // tuningVersion / sizesVersion its uniforms hold
            public bool Failed;                     // didn't build: the unpacked full-tier program is used instead
        }
        struct SharpenProgram { public int Id, Sharpness, SharpMoving, SpeedLo, SpeedHi, InScale, OutSize; }

        // texture units of the resolve pass
        const int UColor = 0, UDepth = 1, UPrevDepth = 2, UMotion = 3, UReactive = 4, UHistory = 5, UBoxMin = 6, UBoxMax = 7, Units = 8;

        int inW, inH, outW, outH;
        ResolveProgram pResolve = new ResolveProgram();               // tier full, unpacked: always built (the fallback)
        readonly ResolveProgram[] variants = new ResolveProgram[TierCount * 4 * 2]; // [(keys ? TierCount * 4 : 0) + tier * 4 + (0 plain, 1 packed, 2 packed + box 2x2, 3 packed + box one tap)], built on first use
        readonly bool[] mask1 = new bool[4];
        int sizesVersion = 1;
        int histTier = -1;            // tier whose history format the history textures have
        bool lastPacked;              // the last Submit read Prepare's packed texture (a change of mode starts over)
        string lastVariant = "none";
        SharpenProgram pSharpen;
        int pDepthCopy;
        int vao, samplerNearest, samplerLinear;
        readonly int[] historyTex = new int[2], historyFbo = new int[2];
        int prevDepthTex, prevDepthFbo;
        int pBox, pBoxOutSize, pBoxGamma, pBoxGammaMoving, boxFbo; // light tier: the clip box per render pixel
        readonly int[] boxTex = new int[2];
        bool boxTried;
        bool ready;                   // Configure succeeded and nothing was destroyed since
        bool needReset = true;        // the next resolve must not read the history (nothing valid is in it)
        bool inputResized;            // the render size changed and the history was kept; next resolve skips the depth test
        int resizesKept;
        /// <summary>Keep the output-size history when only the render size changes (default on).</summary>
        public static bool KeepHistoryOnResize = true;
        /// <summary>True from a Configure that only changed the render size and kept the history until the next
        /// resolve. Frame then does not ask for a history reset. It stays set across the second framebuffer setup the
        /// game runs for one rebuild (same sizes, so no Configure), and is cleared by the next submit, so a later
        /// same-size rebuild resets as before.</summary>
        public static bool KeptHistoryPending { get; private set; }
        int written = -1;             // index of the history texture the last Submit wrote, -1: none yet
        int lastMotionTex;            // the motion texture the last Submit read (render size, rg = motion in UV)
        readonly GlState stSubmit = new GlState(), stDraw = new GlState(), stSetup = new GlState();
        readonly GpuTimer timerResolve = new GpuTimer(), timerSharpen = new GpuTimer();

        // counters for Stats()
        long submits, draws, resets, resetsNoCamera;
        double cpuSubmit, cpuDraw;    // smoothed Stopwatch ticks of Submit and DrawOutput on the render thread
#if DEBUG_AIDS
        long glErrors;
        string lastGlError;
#endif

        // ------------------------------------------------------------ the seam
        public string Name => "Temporal upscaler (GLSL)";
        public string Reason { get; private set; }
        public bool Accumulates => true;
        public int Lag => 0;
        public bool OutputIsRectangle => false;

        /// <summary>Needs GLSL 4.00 for textureGather (every Metal-backed macOS context is 4.1), and shaders that built.</summary>
        public bool Supported
        {
            get
            {
                if (!versionChecked)
                {
                    versionChecked = true;
                    try
                    {
                        GL.GetInteger(GetPName.MajorVersion, out int major);
                        versionOk = major >= 4;
                        if (!versionOk) unsupported = "needs an OpenGL 4 context, this one is " + GL.GetString(StringName.Version);
                    }
                    catch (Exception e) { versionOk = false; unsupported = e.Message; }
                }
                if (unsupported != null) Reason = unsupported;
                return unsupported == null;
            }
        }

        /// <summary>(Re)creates the targets for these sizes; the programs are built once. The wanted lag is ignored:
        /// this backend is immediate. The history starts empty, so the next resolve doesn't read it.</summary>
        public bool Configure(int inW, int inH, int outW, int outH, int lag)
        {
            Reason = null;
            if (inW <= 0 || inH <= 0 || outW <= 0 || outH <= 0) { Reason = "no size"; return false; }
            if (!Supported) return false;
            bool ok = false, keep = false;
            // Save(1, ...) leaves texture unit 0 selected, so the textures made below are bound on a unit that is
            // put back. A pixel-unpack buffer left bound by the game would be read by glTexImage2D(..., NULL).
            stSetup.Save(1, true, false);
            GL.GetInteger(GetPName.PixelUnpackBufferBinding, out int unpack);
            try
            {
                if (unpack != 0) GL.BindBuffer(BufferTarget.PixelUnpackBuffer, 0);
                if (EnsurePrograms())
                {
                    keep = KeepHistoryOnResize && historyTex[0] != 0 && written >= 0 && !needReset && // (lag: this backend has none, whatever the setting says)
                           
                           outW == this.outW && outH == this.outH && (inW != this.inW || inH != this.inH);
                    if (keep)
                    {
                        // only the render size changed (dynamic resolution, the Resolution slider). The history is
                        // at output size and its colours are still right where they are, so it stays; only the
                        // input-size targets go (the depth copy and the box), and the next resolve skips the
                        // disocclusion test once, since there is no previous depth at the new size.
                        if (prevDepthFbo != 0) { GL.DeleteFramebuffer(prevDepthFbo); prevDepthFbo = 0; }
                        if (prevDepthTex != 0) { GL.DeleteTexture(prevDepthTex); prevDepthTex = 0; }
                        DeleteBox();
                        this.inW = inW; this.inH = inH;
                        tuningVersion++;      // the kernel in use depends on the ratio
                        inputResized = true;
                        resizesKept++;
                        ok = true;
                    }
                    else if (inW != this.inW || inH != this.inH || outW != this.outW || outH != this.outH || historyTex[0] == 0)
                    {
                        DeleteTargets();
                        this.inW = inW; this.inH = inH; this.outW = outW; this.outH = outH;
                        ok = CreateTargets();
                    }
                    else ok = true;
                    if (ok) UploadStatic();
                }
            }
            catch (Exception e) { Reason = e.Message; ok = false; }
            finally
            {
                if (unpack != 0) GL.BindBuffer(BufferTarget.PixelUnpackBuffer, unpack);
                stSetup.Restore();
            }

            KeptHistoryPending = ok && keep;
            if (!KeptHistoryPending) { needReset = true; written = -1; inputResized = false; }
            if (!ok)
            {
                string why = Reason ?? "couldn't be set up";
                Destroy();
                Reason = why;
                return false;
            }
            ready = true;
            current = this;
            Prepare.PackForTaau = true; // Prepare's resolve does the per-render-pixel part for us
            Prepare.PackDilateTol = pDilateTol.Value;
            return true;
        }

        /// <summary>The shared sequence (README "Jitter"): Halton(2,3) - 0.5, max(8, ceil(8 * (out/in)^2)) phases,
        /// the one the spike's upscaler was measured with.</summary>
        public void JitterFor(uint frameIndex, out float jx, out float jy) =>
            Jitter.Sequence(frameIndex, Jitter.PhaseCount(inW, outW), out jx, out jy);

        /// <summary>The upscale itself: this frame's history is written. On a packed frame (Prepare's MEFX_PACK resolve
        /// ran for this frame) the previous depth comes from Prepare; otherwise this frame's depth is copied for the next.</summary>
        public bool Submit(in UpscaleInputs f)
        {
            if (!ready) { Reason = "not set up"; return false; }
            if (f.ColorTex == 0 || f.DepthTex == 0 || f.MotionTex == 0 || f.ReactiveTex == 0) { Reason = "an input texture is missing"; return false; }
            long t0 = Stopwatch.GetTimestamp();

            // The motion vectors and the reprojection matrix only mean something with last frame's camera
            // (FrameState.HistoryValid, Jitter). Without it the vectors are zero, and reprojecting the history with them
            // would smear for a frame, so such a frame starts over just as a reset does.
            float[] reproj = FrameState.Reproj, reprojRot = FrameState.ReprojRot;
            bool camera = FrameState.HistoryValid && HasW(reproj) && HasW(reprojRot);
            // packed input this frame? It needs last frame's linear depth from Prepare, and a change between the
            // packed and the plain way (a debug view switched on or off) has no matching previous depth: start over.
            bool packed = Prepare.PackedFrame == f.Frame && Prepare.PackedTex != 0 && f.MotionTex == (uint)Prepare.PackedTex;
            int prevDepth = packed ? Prepare.PackedPrevDepthTex : prevDepthTex;
            bool modeChange = packed != lastPacked;
            int tier = TierIndex;
            bool tierChange = tier != histTier;
            bool reset;

            stSubmit.Save(Units, true, true);
            try
            {
                GL.ActiveTexture(TextureUnit.Texture0); // unit 0 is put back; new textures are bound there
                if (tierChange && !RecreateHistory(tier)) { Reason = "history targets for tier " + tiers[tier].Name + " couldn't be made"; return false; }
                // light tier with packed input needs its box pass; without it, the balanced tier's program (same history format)
                int boxMode = BoxMode;
                bool light = packed && boxMode > 0 && (float)outW / inW >= LightBoxRatio;
                int progTier = tier;
                if (light && !EnsureBox()) light = false; // same tier without the box
                ResolveProgram rp = ProgramFor(progTier, packed, light ? boxMode : 0);
                if (rp == null)
                {
                    // the packed variant didn't build: from the next frame Prepare resolves the plain way; this frame's
                    // inputs are packed, which the plain program can't read, so it starts over (reads colour only)
                    Prepare.PackForTaau = false;
                    rp = pResolve;
                    modeChange = true;
                }
                if (!packed && prevDepthTex == 0 && !CreateDepthCopy()) { Reason = "depth-copy target couldn't be made"; return false; }
                if (!packed) prevDepth = prevDepthTex;
                bool skipDepth = inputResized; // first frame at a new render size, history kept
                reset = f.Reset || needReset || !camera || modeChange || tierChange || ((prevDepth == 0 || prevDepthFresh) && !skipDepth);
                if (reset) { resets++; if (!f.Reset && !needReset && !modeChange && !tierChange && prevDepth != 0 && !prevDepthFresh) resetsNoCamera++; }
                prevDepthFresh = false;
                int cur = written == 0 ? 1 : 0, prev = 1 - cur;

                if (rp == pResolve) light = false;

                timerResolve.Begin(pTiming.Value > 0.5f);

                if (light)
                {
                    // the clip box once per render pixel (mefx-taau-box.fsh), read by the light resolve
                    GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, boxFbo);
                    GL.Viewport(0, 0, inW, inH);
                    stSubmit.SetForFullscreenPass();
                    // the box pass writes TWO draw buffers. SetForFullscreenPass clears blending and the write mask
                    // of buffer 0 only; the game leaves blending enabled on every buffer (glEnable(GL_BLEND) is not
                    // indexed), so oMax (alpha 0) was blended away and the box's upper corner stayed stale: the grainy
                    // foliage seen in the game and not offline. Buffer 1 is cleared here and put back below.
                    bool blend1 = GL.IsEnabled(IndexedEnableCap.Blend, 1);
                    GL.GetBoolean(GetIndexedPName.ColorWritemask, 1, mask1);
                    bool masked1 = !(mask1[0] && mask1[1] && mask1[2] && mask1[3]);
                    if (blend1) GL.Disable(IndexedEnableCap.Blend, 1);
                    if (masked1) GL.ColorMask(1, true, true, true, true);
                    GL.UseProgram(pBox);
                    GL.Uniform2(pBoxOutSize, (float)outW, (float)outH);
                    GL.Uniform1(pBoxGamma, pClipGamma.Value);
                    GL.Uniform1(pBoxGammaMoving, pClipGammaMoving.Value);
                    Bind(UColor, (int)f.ColorTex, samplerNearest);
                    Bind(UMotion, (int)f.MotionTex, samplerNearest);
                    Bind(UBoxMin, 0, samplerNearest); // not bound for sampling while they are the targets
                    Bind(UBoxMax, 0, samplerNearest);
                    GL.BindVertexArray(vao);
                    GL.DrawArrays(PrimitiveType.Triangles, 0, 3);
                    if (blend1) GL.Enable(IndexedEnableCap.Blend, 1);
                    if (masked1) GL.ColorMask(1, mask1[0], mask1[1], mask1[2], mask1[3]);
                }

                GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, historyFbo[cur]);
                GL.Viewport(0, 0, outW, outH);
                stSubmit.SetForFullscreenPass();
                GL.UseProgram(rp.Id);
                if (rp.AppliedSizes != sizesVersion) UploadStatic(rp);
                if (rp.AppliedTuning != tuningVersion) UploadTuning(rp);
                if (skipDepth && !reset)
                {
                    GL.Uniform1(rp.DisoccTol, 1e6f); // no previous depth at this size: no disocclusion test this once
                    rp.AppliedTuning = -1;            // the real tolerance goes back next frame
                }
                inputResized = false;
                KeptHistoryPending = false;
                GL.Uniform2(rp.Jitter, f.JitterX, f.JitterY);
                GL.Uniform1(rp.Reset, reset ? 1f : 0f);
                if (!reset)
                {
                    GL.UniformMatrix4(rp.Reproj, 1, false, reproj);
                    GL.UniformMatrix4(rp.ReprojRot, 1, false, reprojRot);
                    GL.Uniform2(rp.NearFar, FrameState.ZNear > 0f ? FrameState.ZNear : 0.1f,
                                            FrameState.ZFar > FrameState.ZNear && FrameState.ZFar > 0f ? FrameState.ZFar : 1000f);
                }
                Bind(UColor, (int)f.ColorTex, light ? samplerLinear : samplerNearest); // light: one filtered read
                Bind(UDepth, (int)f.DepthTex, samplerNearest);
                Bind(UPrevDepth, prevDepth != 0 ? prevDepth : (int)f.DepthTex, samplerNearest); // (a reset frame doesn't read it)
                Bind(UMotion, (int)f.MotionTex, samplerNearest);
                lastMotionTex = (int)f.MotionTex; // the sharpen pass reads the speed from it
                Bind(UReactive, (int)f.ReactiveTex, samplerNearest);
                Bind(UHistory, historyTex[prev], samplerLinear);
                Bind(UBoxMin, light ? boxTex[0] : historyTex[prev], samplerNearest); // a complete texture either way
                Bind(UBoxMax, light ? boxTex[1] : historyTex[prev], samplerNearest);
                GL.BindVertexArray(vao);
                GL.DrawArrays(PrimitiveType.Triangles, 0, 3);

                if (!packed)
                {
                    // this frame's depth, kept for the next frame (the game overwrites its depth texture every frame)
                    Bind(UPrevDepth, 0, samplerNearest); // not bound for sampling while it is the target
                    GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, prevDepthFbo);
                    GL.Viewport(0, 0, inW, inH);
                    GL.UseProgram(pDepthCopy); // its sampler is on UDepth, still bound
                    GL.DrawArrays(PrimitiveType.Triangles, 0, 3);
                }

                timerResolve.End();
                written = cur;
                lastVariant = tiers[tier].Name + (packed ? ", packed input" : ", plain input") + (light ? (boxMode == 1 ? ", box + 2x2" : ", box + one tap") : "") + (rp == pResolve && (tier != 0 || packed) ? " (its program didn't build: full, plain)" : "");
            }
            finally
            {
                timerResolve.End(); // no-op unless an exception left it open
                stSubmit.Restore();
            }
            CheckGlError("Submit");

            lastPacked = packed;
            needReset = false;
            submits++;
            if (packed) packedSubmits++;
            Reason = null;
            cpuSubmit = Smooth(cpuSubmit, Stopwatch.GetTimestamp() - t0);
            return true;
        }
        long packedSubmits;

        /// <summary>This frame's picture before sharpening: the history texture just written (GL_TEXTURE_2D,
        /// RGBA16F, output size). rgb is the picture; alpha holds the accumulated weight, not opacity.</summary>
        public uint AcquireOutput() => ready && written >= 0 ? (uint)historyTex[written] : 0u;

        /// <summary>The sharpen pass, from the history just written straight into the bound framebuffer (the
        /// window; the caller set the viewport). This is the normal way the picture reaches the screen.</summary>
        public bool DrawOutput(int outW, int outH)
        {
            if (!ready || written < 0 || outW != this.outW || outH != this.outH) return false;
            long t0 = Stopwatch.GetTimestamp();
            stDraw.Save(2, false, false); // unit 1 holds the motion texture for the motion-adaptive sharpening
            try
            {
                timerSharpen.Begin(pTiming.Value > 0.5f);
                stDraw.SetForFullscreenPass();
                GL.UseProgram(pSharpen.Id);
                if (SharpnessAuto && outW > 0) pSharpness.Value = AutoSharpness((float)inW / outW); // follows the scale, dynamic resolution included
                GL.Uniform1(pSharpen.Sharpness, pSharpness.Value);
                // pixels the camera moves across (2 -> 6 output px per frame, from this frame's motion
                // texture) get motionsharpen more at 2x, scaled by (ratio - 1): the history loses less at smaller
                // ratios (in the game 0.1 brought turning to 0.98 of native's detail at 50%, 1.03 at 58%, 1.10 at
                // 67% unscaled). Off without a motion texture, at Native, or when motionsharpen is 0.
                float boost = pMotionSharpen.Value * Math.Clamp((float)outW / inW - 1f, 0f, 1f);
                float sm = pSharpness.Value > 0f && lastMotionTex != 0 && boost > 0f ? Math.Min(1f, pSharpness.Value + boost) : 0f;
                GL.Uniform1(pSharpen.SharpMoving, sm);
                GL.Uniform1(pSharpen.SpeedLo, 2f);
                GL.Uniform1(pSharpen.SpeedHi, 6f);
                GL.Uniform2(pSharpen.InScale, (float)inW / outW, (float)inH / outH);
                GL.Uniform2(pSharpen.OutSize, (float)outW, (float)outH);
                Bind(0, historyTex[written], samplerNearest);
                Bind(1, sm > pSharpness.Value ? lastMotionTex : historyTex[written], samplerNearest); // (a complete texture either way)
                GL.BindVertexArray(vao);
                GL.DrawArrays(PrimitiveType.Triangles, 0, 3);
                timerSharpen.End();
            }
            finally
            {
                timerSharpen.End();
                stDraw.Restore();
            }
            CheckGlError("DrawOutput");
            draws++;
            cpuDraw = Smooth(cpuDraw, Stopwatch.GetTimestamp() - t0);
            return true;
        }

        /// <summary>waitMs: this backend never waits on the GPU, so 0. gpuMs: the two groups of passes by GL timer
        /// query (GL_TIME_ELAPSED on one frame in 32, read back only once the result is there), smoothed.</summary>
        public void Cost(out float waitMs, out float gpuMs, out int inFlight)
        {
            if (ready) { timerResolve.Poll(); timerSharpen.Poll(); }
            waitMs = 0f;
            gpuMs = timerResolve.AverageMs + timerSharpen.AverageMs;
            inFlight = 0;
        }

        public void Destroy()
        {
            Prepare.PackForTaau = false;
            try
            {
                DeleteTargets();
                DeleteProgram(ref pResolve.Id);
                for (int i = 0; i < variants.Length; i++)
                    if (variants[i] != null) { if (variants[i] != pResolve) DeleteProgram(ref variants[i].Id); variants[i] = null; }
                DeleteProgram(ref pSharpen.Id);
                DeleteProgram(ref pDepthCopy);
                DeleteProgram(ref pBox);
                boxTried = false;
                if (vao != 0) { GL.DeleteVertexArray(vao); vao = 0; }
                if (samplerNearest != 0) { GL.DeleteSampler(samplerNearest); samplerNearest = 0; }
                if (samplerLinear != 0) { GL.DeleteSampler(samplerLinear); samplerLinear = 0; }
                timerResolve.Delete();
                timerSharpen.Delete();
            }
            catch (Exception e) { Core.Log("Temporal upscaler: cleanup: " + e.Message); }
            ready = false;
            needReset = true;
            written = -1;
            pResolve.AppliedTuning = pResolve.AppliedSizes = 0;
            inW = inH = outW = outH = 0;
            if (current == this) current = null;
        }

        // ------------------------------------------------------------ resources
        bool EnsurePrograms()
        {
            if (pResolve.Id != 0 && pSharpen.Id != 0 && pDepthCopy != 0) return true;
            const string vs = "mefx-fullscreen.vsh"; // Prepare's fullscreen triangle; its unused 'uv' output is fine
            if (!BuildResolve(pResolve, null, out string log)) return ProgramsFailed("mefx-taau-resolve: " + log);
            pSharpen.Id = Prepare.CompileProgram(vs, "mefx-taau-rcas.fsh", out log);
            if (pSharpen.Id == 0) return ProgramsFailed("mefx-taau-rcas: " + log);
            pDepthCopy = Prepare.CompileProgram(vs, "mefx-taau-depth.fsh", out log);
            if (pDepthCopy == 0) return ProgramsFailed("mefx-taau-depth: " + log);

            int U(int program, string name) => GL.GetUniformLocation(program, name);
            pSharpen.Sharpness = U(pSharpen.Id, "uSharpness");
            pSharpen.SharpMoving = U(pSharpen.Id, "uSharpMoving");
            pSharpen.SpeedLo = U(pSharpen.Id, "uSpeedLo");
            pSharpen.SpeedHi = U(pSharpen.Id, "uSpeedHi");
            pSharpen.InScale = U(pSharpen.Id, "uInScale");
            pSharpen.OutSize = U(pSharpen.Id, "uOutSize");
            // sampler units never change (the caller saved the program binding)
            GL.UseProgram(pSharpen.Id);
            GL.Uniform1(U(pSharpen.Id, "uInput"), 0);
            GL.Uniform1(U(pSharpen.Id, "uMotion"), 1);
            GL.Uniform2(U(pSharpen.Id, "uOrigin"), 0, 0);
            GL.UseProgram(pDepthCopy);
            GL.Uniform1(U(pDepthCopy, "uDepth"), UDepth);

            vao = GL.GenVertexArray(); // attribute-less triangle: the core profile still needs a bound vertex array
            samplerNearest = MakeSampler(false);
            samplerLinear = MakeSampler(true);
            timerResolve.Create();
            timerSharpen.Create();
            variants[0] = pResolve; // tier full, plain input
            return true;
        }

        /// <summary>Compiles one variant of the resolve (defines after #version), finds its uniforms and sets its
        /// sampler units. The caller saved the program binding.</summary>
        static bool BuildResolve(ResolveProgram rp, string defines, out string log)
        {
            rp.Id = Prepare.CompileProgram("mefx-fullscreen.vsh", "mefx-taau-resolve.fsh", defines, out log);
            if (rp.Id == 0) return false;
            int r = rp.Id;
            int U(string name) => GL.GetUniformLocation(r, name);
            rp.InSize = U("uInSize"); rp.OutSize = U("uOutSize"); rp.Jitter = U("uJitter");
            rp.NearFar = U("uNearFar"); rp.Reproj = U("uReproj"); rp.ReprojRot = U("uReprojRot");
            rp.Reset = U("uReset"); rp.MaxAccum = U("uMaxAccum"); rp.MaxAccumMoving = U("uMaxAccumMoving");
            rp.ClipGamma = U("uClipGamma"); rp.ClipGammaMoving = U("uClipGammaMoving");
            rp.DisoccTol = U("uDisoccTol"); rp.SharpKernel = U("uSharpKernel");
            rp.SoftKernel = U("uSoftKernel"); rp.ClipDamp = U("uClipDamp"); rp.ReactiveScale = U("uReactiveScale");
            rp.HistCubic = U("uHistCubic"); rp.HistUnsharp = U("uHistUnsharp"); rp.SoftMix = U("uSoftMix");
            GL.UseProgram(r);
            GL.Uniform1(U("uColor"), UColor); GL.Uniform1(U("uDepth"), UDepth); GL.Uniform1(U("uPrevDepth"), UPrevDepth);
            GL.Uniform1(U("uMotion"), UMotion); GL.Uniform1(U("uReactive"), UReactive); GL.Uniform1(U("uHistory"), UHistory);
            GL.Uniform1(U("uBoxMin"), UBoxMin); GL.Uniform1(U("uBoxMax"), UBoxMax); // light variant only (-1 otherwise: ignored)
            rp.AppliedTuning = rp.AppliedSizes = 0;
            return true;
        }

        /// <summary>The resolve program for this tier and input layout, built on first use. A plain-input variant that
        /// doesn't build falls back to the full tier (logged once); a packed one answers null (the caller goes back to
        /// plain input).</summary>
        ResolveProgram ProgramFor(int tier, bool packed, int box = 0)
        {
            // a history cubic other than Catmull-Rom is its own program (TAAU_HIST_KEYS), so that at -0.5 the
            // program is the spike's arithmetic to the bit (the GPU compiler reassociates a runtime-zero correction)
            bool keys = pHistCubic.Value != -0.5f;
            int k = (keys ? TierCount * 4 : 0) + tier * 4 + (packed ? 1 + box : 0);
            ResolveProgram rp = variants[k];
            if (rp == null)
            {
                rp = variants[k] = new ResolveProgram();
                string defs = (packed ? "#define TAAU_PACKED 1\n" : "") + tiers[tier].Defines + (packed && box > 0 ? "\n#define TAAU_LIGHT " + (box == 1 ? "2" : "1") : "")
                            + (keys ? "\n#define TAAU_HIST_KEYS 1" : "");
                if (!BuildResolve(rp, defs, out string log))
                {
                    rp.Failed = true;
                    Core.Log($"Temporal upscaler (GLSL): the {tiers[tier].Name} tier ({(packed ? "packed" : "plain")} input) didn't build, using the full tier: {log}");
                }
            }
            if (!rp.Failed) return rp;
            return packed ? null : pResolve;
        }

        /// <summary>The shaders are part of this build, so a failure now is a failure every time: remember it, and
        /// Supported answers false from here on (Upscaler then moves to the next backend, or to the game's blit).</summary>
        bool ProgramsFailed(string why)
        {
            unsupported = Reason = "shader " + why;
            Core.Log("Temporal upscaler (GLSL) unavailable: " + unsupported);
            return false;
        }

        static int MakeSampler(bool linear)
        {
            int s = GL.GenSampler();
            int f = (int)(linear ? All.Linear : All.Nearest);
            GL.SamplerParameter(s, SamplerParameterName.TextureMinFilter, f);
            GL.SamplerParameter(s, SamplerParameterName.TextureMagFilter, f);
            GL.SamplerParameter(s, SamplerParameterName.TextureWrapS, (int)All.ClampToEdge);
            GL.SamplerParameter(s, SamplerParameterName.TextureWrapT, (int)All.ClampToEdge);
            return s; // a sampler object's compare mode is GL_NONE, whatever the depth texture's own is
        }

        /// <summary>Two history textures at output size, in the current tier's format, each with its framebuffer. Their
        /// contents are undefined until written: the reset frame doesn't read them. The depth copy (input size) is made
        /// only when a frame arrives without Prepare's packed input. Bindings are the caller's to restore.</summary>
        bool CreateTargets() => RecreateHistory(TierIndex);

        /// <summary>(Re)makes the two history textures in this tier's format (RGBA16F, or RGB10_A2 for the tiers that
        /// keep the weight in 2 bits). The next resolve must start over: the caller resets.</summary>
        bool RecreateHistory(int tier)
        {
            GL.GetInteger(GetPName.PixelUnpackBufferBinding, out int unpack);
            if (unpack != 0) GL.BindBuffer(BufferTarget.PixelUnpackBuffer, 0);
            try
            {
                for (int i = 0; i < 2; i++)
                {
                    if (historyFbo[i] != 0) { GL.DeleteFramebuffer(historyFbo[i]); historyFbo[i] = 0; }
                    if (historyTex[i] != 0) { GL.DeleteTexture(historyTex[i]); historyTex[i] = 0; }
                }
                histTier = -1;
                written = -1;
                bool r10 = tiers[tier].Rgb10;
                for (int i = 0; i < 2; i++)
                {
                    historyTex[i] = r10
                        ? MakeTexture(outW, outH, PixelInternalFormat.Rgb10A2, PixelFormat.Rgba, PixelType.UnsignedInt2101010Reversed, true)
                        : MakeTexture(outW, outH, PixelInternalFormat.Rgba16f, PixelFormat.Rgba, PixelType.HalfFloat, true);
                    historyFbo[i] = MakeFramebuffer(historyTex[i]);
                    if (historyFbo[i] == 0) { Reason = $"history framebuffer {outW}x{outH} ({(r10 ? "RGB10_A2" : "RGBA16F")}) incomplete"; return false; }
                }
                histTier = tier;
                histBytes = r10 ? 4 : 8;
                return true;
            }
            finally { if (unpack != 0) GL.BindBuffer(BufferTarget.PixelUnpackBuffer, unpack); }
        }
        int histBytes = 8;
        bool prevDepthFresh;          // the depth copy was just made: nothing valid in it yet

        /// <summary>The R32F copy of this frame's depth, for frames without Prepare's packed input.</summary>
        bool CreateDepthCopy()
        {
            GL.GetInteger(GetPName.PixelUnpackBufferBinding, out int unpack);
            if (unpack != 0) GL.BindBuffer(BufferTarget.PixelUnpackBuffer, 0);
            try
            {
                prevDepthTex = MakeTexture(inW, inH, PixelInternalFormat.R32f, PixelFormat.Red, PixelType.Float, false);
                prevDepthFbo = MakeFramebuffer(prevDepthTex);
                prevDepthFresh = true;
                if (prevDepthFbo != 0) return true;
                GL.DeleteTexture(prevDepthTex); prevDepthTex = 0;
                return false;
            }
            finally { if (unpack != 0) GL.BindBuffer(BufferTarget.PixelUnpackBuffer, unpack); }
        }

        /// <summary>Light tier: the box program (once) and its two RGBA16F targets at input size (per size). False if
        /// either can't be made; the light tier then runs its plain resolve.</summary>
        bool EnsureBox()
        {
            if (pBox == 0)
            {
                if (boxTried) return false;
                boxTried = true;
                pBox = Prepare.CompileProgram("mefx-fullscreen.vsh", "mefx-taau-box.fsh", out string log);
                if (pBox == 0) { Core.Log("Temporal upscaler (GLSL): the light tier's box pass didn't build: " + log); return false; }
                pBoxOutSize = GL.GetUniformLocation(pBox, "uOutSize");
                pBoxGamma = GL.GetUniformLocation(pBox, "uClipGamma");
                pBoxGammaMoving = GL.GetUniformLocation(pBox, "uClipGammaMoving");
                GL.UseProgram(pBox);
                GL.Uniform1(GL.GetUniformLocation(pBox, "uColor"), UColor);
                GL.Uniform1(GL.GetUniformLocation(pBox, "uMotion"), UMotion);
            }
            if (boxFbo != 0) return true;
            GL.GetInteger(GetPName.PixelUnpackBufferBinding, out int unpack);
            if (unpack != 0) GL.BindBuffer(BufferTarget.PixelUnpackBuffer, 0);
            try
            {
                for (int i = 0; i < 2; i++) boxTex[i] = MakeTexture(inW, inH, PixelInternalFormat.Rgba16f, PixelFormat.Rgba, PixelType.HalfFloat, false);
                boxFbo = GL.GenFramebuffer();
                GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, boxFbo);
                GL.FramebufferTexture2D(FramebufferTarget.DrawFramebuffer, FramebufferAttachment.ColorAttachment0, TextureTarget.Texture2D, boxTex[0], 0);
                GL.FramebufferTexture2D(FramebufferTarget.DrawFramebuffer, FramebufferAttachment.ColorAttachment1, TextureTarget.Texture2D, boxTex[1], 0);
                GL.DrawBuffers(2, new[] { DrawBuffersEnum.ColorAttachment0, DrawBuffersEnum.ColorAttachment1 });
                if (GL.CheckFramebufferStatus(FramebufferTarget.DrawFramebuffer) == FramebufferErrorCode.FramebufferComplete) return true;
            }
            finally { if (unpack != 0) GL.BindBuffer(BufferTarget.PixelUnpackBuffer, unpack); }
            DeleteBox();
            DeleteProgram(ref pBox); // boxTried stays set: not tried again
            return false;
        }

        void DeleteBox()
        {
            if (boxFbo != 0) { GL.DeleteFramebuffer(boxFbo); boxFbo = 0; }
            for (int i = 0; i < 2; i++) if (boxTex[i] != 0) { GL.DeleteTexture(boxTex[i]); boxTex[i] = 0; }
        }

        static int MakeTexture(int w, int h, PixelInternalFormat internalFormat, PixelFormat format, PixelType type, bool linear)
        {
            int t = GL.GenTexture();
            GL.BindTexture(TextureTarget.Texture2D, t);
            GL.TexImage2D(TextureTarget.Texture2D, 0, internalFormat, w, h, 0, format, type, IntPtr.Zero);
            int f = (int)(linear ? All.Linear : All.Nearest);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMinFilter, f);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMagFilter, f);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapS, (int)All.ClampToEdge);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapT, (int)All.ClampToEdge);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMaxLevel, 0);
            return t;
        }

        static int MakeFramebuffer(int tex)
        {
            int f = GL.GenFramebuffer();
            GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, f);
            GL.FramebufferTexture2D(FramebufferTarget.DrawFramebuffer, FramebufferAttachment.ColorAttachment0, TextureTarget.Texture2D, tex, 0);
            GL.DrawBuffer(DrawBufferMode.ColorAttachment0);
            if (GL.CheckFramebufferStatus(FramebufferTarget.DrawFramebuffer) == FramebufferErrorCode.FramebufferComplete) return f;
            GL.DeleteFramebuffer(f);
            return 0;
        }

        void DeleteTargets()
        {
            for (int i = 0; i < 2; i++)
            {
                if (historyFbo[i] != 0) { GL.DeleteFramebuffer(historyFbo[i]); historyFbo[i] = 0; }
                if (historyTex[i] != 0) { GL.DeleteTexture(historyTex[i]); historyTex[i] = 0; }
            }
            if (prevDepthFbo != 0) { GL.DeleteFramebuffer(prevDepthFbo); prevDepthFbo = 0; }
            if (prevDepthTex != 0) { GL.DeleteTexture(prevDepthTex); prevDepthTex = 0; }
            DeleteBox();
            histTier = -1;
            written = -1;
            needReset = true;
        }

        static void DeleteProgram(ref int id)
        {
            if (id != 0) GL.DeleteProgram(id);
            id = 0;
        }

        /// <summary>After a new size: every resolve program uploads its size uniforms again on its next use.</summary>
        void UploadStatic() => sizesVersion++;

        /// <summary>The uniforms that only change with the sizes (rp is the current program).</summary>
        void UploadStatic(ResolveProgram rp)
        {
            GL.Uniform2(rp.InSize, (float)inW, (float)inH);
            GL.Uniform2(rp.OutSize, (float)outW, (float)outH);
            // a reset frame doesn't use these, but they must never be garbage
            GL.Uniform2(rp.NearFar, 0.1f, 1000f);
            rp.AppliedSizes = sizesVersion;
            rp.AppliedTuning = 0; // the kernel depends on the ratio
        }

        /// <summary>The reconstruction kernel for the current ratio: the spike's rule, with both widths tunable.</summary>
        float KernelInUse => (float)outW / inW >= KernelSwitchRatio ? pKernel2x.Value : pKernel.Value;

        /// <summary>The tunables, on change only (rp is the current program).</summary>
        void UploadTuning(ResolveProgram rp)
        {
            GL.Uniform1(rp.MaxAccum, pMaxAccum.Value);
            GL.Uniform1(rp.MaxAccumMoving, pMaxAccumMoving.Value);
            GL.Uniform1(rp.ClipGamma, pClipGamma.Value);
            GL.Uniform1(rp.ClipGammaMoving, pClipGammaMoving.Value);
            GL.Uniform1(rp.ClipDamp, pClipDamp.Value);
            GL.Uniform1(rp.DisoccTol, pDisoccTol.Value);
            GL.Uniform1(rp.SharpKernel, KernelInUse);
            GL.Uniform1(rp.SoftKernel, pSoftKernel.Value);
            GL.Uniform1(rp.ReactiveScale, pReactive.Value);
            GL.Uniform1(rp.HistCubic, pHistCubic.Value);
            GL.Uniform1(rp.HistUnsharp, pHistUnsharp.Value);
            GL.Uniform1(rp.SoftMix, pSoftMix.Value);
            rp.AppliedTuning = tuningVersion;
        }

        static void Bind(int unit, int tex, int sampler)
        {
            GL.ActiveTexture(TextureUnit.Texture0 + unit);
            GL.BindTexture(TextureTarget.Texture2D, tex);
            GL.BindSampler(unit, sampler);
        }

        /// <summary>A projective matrix that was never filled in has an empty w row.</summary>
        static bool HasW(float[] m) => m != null && m.Length >= 16 && (m[3] != 0f || m[7] != 0f || m[11] != 0f || m[15] != 0f);

        /// <summary>Running average of the render-thread time. The first frames after Configure are left out: they
        /// hold the driver's one-off work for new programs and targets, which would colour the average for seconds.</summary>
        double Smooth(double average, long ticks) => submits <= 8 ? 0 : average == 0 ? ticks : average + (ticks - average) * 0.05;

        [Conditional("DEBUG_AIDS")]
        void CheckGlError(string where)
        {
#if DEBUG_AIDS
            // test builds only: reading the error flag also clears it, which a release build must not do to the game
            ErrorCode e = GL.GetError();
            if (e == ErrorCode.NoError) return;
            if (glErrors++ == 0) Core.Log($"Temporal upscaler: GL error {e} seen after {where} (raised there or earlier in the frame)");
            lastGlError = $"{e} after {where}";
            while (GL.GetError() != ErrorCode.NoError) { }
#endif
        }

        // ------------------------------------------------------------ report
        /// <summary>For .mefx stats: null while no instance is set up.</summary>
        public static string Stats()
        {
            TaauBackend b = current;
            if (b == null) return unsupported != null ? "TAAU: unavailable (" + unsupported + ")" : null;
            var c = CultureInfo.InvariantCulture;
            double mb = (2.0 * b.outW * b.outH * b.histBytes + (b.prevDepthTex != 0 ? (double)b.inW * b.inH * 4 : 0)) / (1024 * 1024);
            string s = string.Format(c, "TAAU: {0}x{1} to {2}x{3} ({4:0.00}x), tier {10} ({11}), kernel {5:0.##}, sharpen {6:0.##}, {7} frames ({12} with Prepare's packed input), {8} drawn to the window, {9:0} MB of textures",
                b.inW, b.inH, b.outW, b.outH, (double)b.outW / b.inW, b.KernelInUse, pSharpness.Value, b.submits, b.draws, mb,
                Tier, b.lastVariant, b.packedSubmits);
            s += string.Format(c, "\nTAAU: {0} history resets ({1} of them only because there was no camera history), {2} render-size changes with the history kept", b.resets, b.resetsNoCamera, b.resizesKept);
            if (pTiming.Value > 0.5f)
                s += string.Format(c, "\nTAAU: GPU {0:0.00} ms by GL timer query on one frame in {8} (resolve + depth copy {1:0.00}, sharpen {2:0.00}; last {3:0.00} + {4:0.00}; {5} samples, {6} not taken), render thread {7:0.000} ms",
                    b.timerResolve.AverageMs + b.timerSharpen.AverageMs, b.timerResolve.AverageMs, b.timerSharpen.AverageMs,
                    b.timerResolve.LastMs, b.timerSharpen.LastMs, b.timerResolve.Samples, b.timerResolve.Skipped + b.timerSharpen.Skipped,
                    (b.cpuSubmit + b.cpuDraw) * 1000.0 / Stopwatch.Frequency, GpuTimer.Interval);
            else
                s += string.Format(c, "\nTAAU: GPU timing off (.mefx taau timing 1 turns it on), render thread {0:0.000} ms", (b.cpuSubmit + b.cpuDraw) * 1000.0 / Stopwatch.Frequency);
            var changed = new StringBuilder();
            foreach (Param p in parameters)
                if (p != pTier && p.Value != p.Default) changed.Append(string.Format(c, " {0}={1:0.###} (default {2:0.###})", p.Name, p.Value, p.Default));
            s += "\nTAAU tuning:" + (changed.Length == 0 ? " all at the tuned defaults" : changed.ToString());
#if DEBUG_AIDS
            if (b.glErrors > 0) s += $"\nTAAU: {b.glErrors} GL errors seen after its passes (last: {b.lastGlError})";
#endif
            return s;
        }

        // ------------------------------------------------------------ GL state
        /// <summary>Saves and puts back every piece of GL state the passes change. One instance per call site,
        /// reused each frame: nothing is allocated per frame. Only draw buffer 0 is ever written, of framebuffers
        /// this class owns or of the one the caller bound, so blending and the colour mask are handled for buffer 0.</summary>
        sealed class GlState
        {
            int units;
            bool withFbo, withViewport;
            int drawFbo, program, vao, activeTexture;
            readonly int[] tex2D = new int[Units], sampler = new int[Units];
            readonly int[] viewport = new int[4];
            readonly bool[] mask = new bool[4];
            bool blend, depthTest, scissor, stencil, cull;

            public void Save(int units, bool withFbo, bool withViewport)
            {
                this.units = units;
                this.withFbo = withFbo;
                this.withViewport = withViewport;
                if (withFbo) GL.GetInteger(GetPName.DrawFramebufferBinding, out drawFbo);
                if (withViewport) GL.GetInteger(GetPName.Viewport, viewport);
                GL.GetInteger(GetPName.CurrentProgram, out program);
                GL.GetInteger(GetPName.VertexArrayBinding, out vao);
                GL.GetInteger(GetPName.ActiveTexture, out activeTexture);
                for (int u = 0; u < units; u++)
                {
                    GL.ActiveTexture(TextureUnit.Texture0 + u);
                    GL.GetInteger(GetPName.TextureBinding2D, out tex2D[u]);
                    GL.GetInteger(GetPName.SamplerBinding, out sampler[u]);
                }
                blend = GL.IsEnabled(IndexedEnableCap.Blend, 0);
                GL.GetBoolean(GetIndexedPName.ColorWritemask, 0, mask);
                depthTest = GL.IsEnabled(EnableCap.DepthTest);
                scissor = GL.IsEnabled(EnableCap.ScissorTest);
                stencil = GL.IsEnabled(EnableCap.StencilTest);
                cull = GL.IsEnabled(EnableCap.CullFace);
            }

            /// <summary>No blending or masking on buffer 0, no depth, scissor, stencil or culling. (Depth and stencil
            /// writes can't happen with their tests off.)</summary>
            public void SetForFullscreenPass()
            {
                if (blend) GL.Disable(IndexedEnableCap.Blend, 0);
                if (!(mask[0] && mask[1] && mask[2] && mask[3])) GL.ColorMask(0, true, true, true, true);
                if (depthTest) GL.Disable(EnableCap.DepthTest);
                if (scissor) GL.Disable(EnableCap.ScissorTest);
                if (stencil) GL.Disable(EnableCap.StencilTest);
                if (cull) GL.Disable(EnableCap.CullFace);
            }

            public void Restore()
            {
                if (blend) GL.Enable(IndexedEnableCap.Blend, 0);
                if (!(mask[0] && mask[1] && mask[2] && mask[3])) GL.ColorMask(0, mask[0], mask[1], mask[2], mask[3]);
                if (depthTest) GL.Enable(EnableCap.DepthTest);
                if (scissor) GL.Enable(EnableCap.ScissorTest);
                if (stencil) GL.Enable(EnableCap.StencilTest);
                if (cull) GL.Enable(EnableCap.CullFace);
                for (int u = 0; u < units; u++)
                {
                    GL.ActiveTexture(TextureUnit.Texture0 + u);
                    GL.BindTexture(TextureTarget.Texture2D, tex2D[u]);
                    GL.BindSampler(u, sampler[u]);
                }
                GL.ActiveTexture((TextureUnit)activeTexture);
                GL.BindVertexArray(vao);
                GL.UseProgram(program);
                if (withViewport) GL.Viewport(viewport[0], viewport[1], viewport[2], viewport[3]);
                if (withFbo) GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, drawFbo);
            }
        }

        // ------------------------------------------------------------ GPU time
        /// <summary>GL_TIME_ELAPSED around one group of passes, on one frame in Interval, read back without stalling:
        /// the result is fetched only once GL_QUERY_RESULT_AVAILABLE says it is there (a frame or two later), with one
        /// poll per frame while it is outstanding. Sampled, not continuous, because the queries are not free on this
        /// driver: around every frame's passes they cost about 0.15 ms of render-thread time in the TaauBackend harness.
        /// Queries of one kind can't nest, so a sample is skipped while someone else's timer is running.</summary>
        sealed class GpuTimer
        {
            public const int Interval = 32;   // frames between samples
            const int FirstFrame = 8;         // the first frames after Configure hold the driver's one-off work
            int query;
            long frames;
            bool created, open, pending;

            public float LastMs, AverageMs;
            public long Samples, Skipped;

            public void Create()
            {
                if (created) return;
                query = GL.GenQuery();
                created = true;
            }

            /// <summary>Collects the outstanding result if it has arrived. Never waits.</summary>
            public void Poll()
            {
                if (!created || !pending) return;
                GL.GetQueryObject(query, GetQueryObjectParam.QueryResultAvailable, out int available);
                if (available == 0) return;
                GL.GetQueryObject(query, GetQueryObjectParam.QueryResult, out long ns);
                pending = false;
                // the driver now and then answers a very short pass with a negative or absurd time: not a sample
                if (ns < 0 || ns > 1_000_000_000L) { Skipped++; return; }
                LastMs = ns / 1e6f;
                AverageMs = Samples == 0 ? LastMs : AverageMs + (LastMs - AverageMs) * 0.2f;
                Samples++;
            }

            /// <summary>Once per frame, before the passes. Starts a query on a sampling frame.</summary>
            public void Begin(bool enabled)
            {
                if (!created || open) return;
                long n = frames++;
                if (pending) { Poll(); if (pending) return; }
                if (!enabled || n % Interval != FirstFrame) return;
                GL.GetQuery(QueryTarget.TimeElapsed, GetQueryParam.CurrentQuery, out int active);
                if (active != 0) { Skipped++; return; }
                GL.BeginQuery(QueryTarget.TimeElapsed, query);
                open = true;
            }

            public void End()
            {
                if (!open) return;
                GL.EndQuery(QueryTarget.TimeElapsed);
                open = false;
                pending = true;
            }

            public void Delete()
            {
                if (!created) return;
                if (open) { GL.EndQuery(QueryTarget.TimeElapsed); open = false; }
                GL.DeleteQuery(query);
                query = 0;
                created = pending = false;
                frames = 0;
                LastMs = AverageMs = 0f;
                Samples = Skipped = 0;
            }
        }
    }
}
