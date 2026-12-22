using System;
using System.Collections.Generic;
using HarmonyLib;
using OpenTK.Graphics.OpenGL;
using Vintagestory.API.Client;
using Vintagestory.Client;
using Vintagestory.Client.NoObf;

namespace MacDisplay.Temporal
{
    // Jitter and camera history. This file is the half that touches the game and GL; the sequence, the
    // matrix maths, the history and the MatricesFor ring are in JitterMath.cs (same class, no game types).
    //
    // Patch points (offsets (game 1.22.7). All three pass through when Temporal.Active is false:
    //  - ClientMain.Set3DProjection(float zfar, float fov)  postfix (310270: Mat4d.Perspective IL_003c, GlLoadMatrix
    //        IL_004f copies it into PMatrix.Top). Keeps the unjittered PMatrix.Top as main (fov == MainCamera.Fov, what
    //        Reset3DProjection passes) or hand (anything else: EntityPlayerShapeRenderer.DoRender3DOpaque),
    //        then adds this frame's jitter in place. Every pass reads PMatrix.Top, so sky, terrain, entities,
    //        LiquidDepth, clouds, decals, SSAO, Farseer and the hands all get the same jitter. Shadow maps and the GUI
    //        push their own ortho and are untouched.
    //  - ClientMain.MainRenderLoop  prefix, ahead of Temporal's: only remembers the ClientMain. Temporal's prefix then
    //        calls BeginFrame(): frame number, previous <- current, this frame's jitter, Reset3DProjection() so stage 0
    //        (LiquidDepth 0.995), the frustum snapshot (IL_01d1-025b) and Opaque renderers below the sky's 0.2 already
    //        have this frame's jitter.
    //  - ClientMain.TriggerRenderStage(EnumRenderStage, float)  prefix (309193; every stage goes through it):
    //        Opaque (1): the camera is final (PlayerCamera.OnBeforeRenderFrame3D ran in stage 0): camera history,
    //                    warp counters, the resolve matrices; world LOD bias on the atlas textures.
    //        AfterBlit/Ortho/Done (9/10/12): the world is on screen: atlas LOD bias back to 0 before any GUI draw.
    //        Ortho (10): ClientMain.PerspectiveProjectionMat/PerspectiveViewMat become the UNJITTERED matrices of the
    //                    frame being DISPLAYED (FrameState.OutputFrame), so nametags and other world-projected GUI sit
    //                    on the lagged world image.
    //        Done (12):  the game's own snapshot is put back into those arrays.
    // Writes FrameState: Frame, Jitter*, Proj*, View*, Cam*, CamDelta, PrevViewProj*, Reproj*, HistoryValid, ZNear/ZFar, Prev*.
    public static partial class Jitter
    {
        static JitterMode mode = JitterMode.On;
        static bool modeForced; // set through Mode (.mefx jitter ...): On then jitters whatever the backend is

        /// <summary>On: jitter whenever the upscaler accumulates frames. Off: never. Freeze: keep the current offset.
        /// Setting On explicitly (.mefx jitter on) also jitters with a backend that doesn't accumulate (the bilinear
        /// test backend), to make the ±0.5 px wobble visible.</summary>
        public static JitterMode Mode
        {
            get => mode;
            set { mode = value; modeForced = true; }
        }

        /// <summary>For tuning: the world texture LOD bias to use while an accumulating upscaler is engaged,
        /// instead of log2(inW/outW). NaN = automatic. Test builds also read MEFX_LOD_BIAS at start.</summary>
        public static float LodBiasOverride = float.NaN;

        /// <summary>The automatic bias is log2(inW/outW) - 0.5 (-1.5 at 50%, -1.29 at 58%,
        /// -1.08 at 67%): walking detail 0.80 -> 0.85 and still detail 0.90 -> 0.94 at 50% for 0.3 dB less still-camera
        /// stability; -2 starts to shimmer. `.mefx lodbias` still overrides it.</summary>
        public const float AutoLodBiasOffset = -0.5f;

        const int GL_TEXTURE_LOD_BIAS = 0x8501;
        /// <summary>A change of DefaultShaderUniforms.GlobalWorldWarp or GlitchWaviness larger than this in one frame
        /// (temporal-storm flicker: the whole world is displaced at once) drops the upscaler's history.</summary>
        internal const float WarpJump = 0.5f;

        static bool patched;
        // A ClientMain is a whole world. Nothing here may keep one alive after it closed: `game` is only set during a
        // frame (MainRenderLoop prefix .. stage Done), and the world the history belongs to is remembered weakly.
        static ClientMain game;
        static readonly WeakReference<ClientMain> historyGame = new WeakReference<ClientMain>(null);
        static bool frameBegun;          // BeginFrame ran for the frame being rendered
        static long capturedFrame = -1;  // FrameState.Frame of the last camera capture
        static bool projectionDirty;     // PMatrix.Top may still carry a jitter
        static bool dirty;               // something to undo when the feature is switched off
        static bool frozenSet; static float frozenX, frozenY;
        static int phases;
        static int seqMismatch;          // frames where the backend's jitter differed from Sequence by more than 1e-5
        static object brokenBackend;     // a backend whose JitterFor threw: not asked again
        static string failure;

        // world LOD bias
        static float worldBias;          // log2(inW/outW) - 0.5 while an accumulating upscaler is engaged, else 0
        static bool atlasBiasOn;         // the atlas textures carry worldBias right now (Opaque .. AfterBlit)
        static int atlasCount;
        static float samplerBias;        // what the sampler objects below were last given
        static readonly List<ShaderProgram> samplerOwner = new List<ShaderProgram>(); // one entry per sampler object,
        static readonly List<int> samplerId = new List<int>();                        // in program order
        static AccessTools.FieldRef<ShaderProgram[]> programsRef;

        // GUI matrix swap
        static bool guiSwapped; static ClientMain guiSwappedGame; static long guiFrame = -1;
        static readonly double[] guiSavedProj = new double[16], guiSavedView = new double[16];

        // last frame's vertex-warp uniforms
        static readonly float[] warpCur = new float[7], playerPosCur = new float[3];
        static bool warpCurSet, warpPrevSet;

        internal static void Patch(Harmony h)
        {
            var set3D = AccessTools.Method(typeof(ClientMain), "Set3DProjection", new[] { typeof(float), typeof(float) });
            var loop = AccessTools.Method(typeof(ClientMain), "MainRenderLoop");
            var stage = AccessTools.Method(typeof(ClientMain), "TriggerRenderStage", new[] { typeof(EnumRenderStage), typeof(float) });
            if (set3D == null || loop == null || stage == null)
            {
                failure = "game methods not found";
                throw new MissingMethodException("ClientMain.Set3DProjection/MainRenderLoop/TriggerRenderStage"); // all or nothing
            }
            try { programsRef = AccessTools.StaticFieldRefAccess<ShaderProgram[]>(AccessTools.Field(typeof(ShaderRegistry), "shaderPrograms")); }
            catch { programsRef = null; } // only the chunk programs' sampler objects need it; the atlas textures don't

            h.Patch(set3D, postfix: new HarmonyMethod(typeof(Jitter), nameof(ProjectionPostfix)));
            // must run before Temporal's own prefix (Priority.First), which calls BeginFrame()
            h.Patch(loop, prefix: new HarmonyMethod(typeof(Jitter), nameof(FramePrefix)) { priority = Priority.First + 100 });
            h.Patch(stage, prefix: new HarmonyMethod(typeof(Jitter), nameof(StagePrefix)));
            patched = true;
#if DEBUG_AIDS
            // test builds: MEFX_JITTER_FLIP=x|y|xy renders with the wrong jitter sign while the upscaler is still told
            // (+jx, +jy); a correct convention then shows as doubled edges (the interop spike's sign table)
            string flip = Environment.GetEnvironmentVariable("MEFX_JITTER_FLIP") ?? "";
            DebugFlip(flip.Contains("x"), flip.Contains("y"));
            if (float.TryParse(Environment.GetEnvironmentVariable("MEFX_LOD_BIAS"), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out float lb)) LodBiasOverride = lb;
#endif
        }

#if DEBUG_AIDS
        /// <summary>Test builds only: flips the sign of the jitter added to the projection (not what the upscaler is told).</summary>
        public static void DebugFlip(bool x, bool y) { signX = x ? -1f : 1f; signY = y ? -1f : 1f; }
#endif

        // ------------------------------------------------------------ hooks
        static void FramePrefix(ClientMain __instance)
        {
            if (Temporal.Active) game = __instance; // Temporal's prefix runs next and calls BeginFrame()
        }

        static void ProjectionPostfix(ClientMain __instance, float __1)
        {
            if (!Temporal.Active) return;
            try
            {
                // the game always asks for the camera's own field of view through MainCamera.Fov (Reset3DProjection,
                // Set3DProjection(zfar)); any other value is a second projection inside the frame: the first-person hands
                RecordProjection(__instance.PMatrix.Top, __1 == __instance.MainCamera.Fov);
                FlushReset();
            }
            catch (Exception e) { Fail("projection", e); }
        }

        static void StagePrefix(ClientMain __instance, EnumRenderStage __0)
        {
            if (!Temporal.Active)
            {
                if (dirty) Cleanup(__instance, __0);
                return;
            }
            try
            {
                switch (__0)
                {
                    case EnumRenderStage.Opaque:
                        OnOpaque(__instance);
                        break;
                    case EnumRenderStage.AfterBlit:
                    case EnumRenderStage.Ortho:
                    case EnumRenderStage.Done:
                        if (atlasBiasOn) SetAtlasBias(__instance, 0f);
                        if (__0 == EnumRenderStage.Ortho) SwapGuiMatrices(__instance);
                        else if (__0 == EnumRenderStage.Done)
                        {
                            // the GUI is drawn: the arrays get the game's own snapshot back, and the frame is over
                            RestoreGuiMatrices();
                            game = null; frameBegun = false;
                        }
                        break;
                }
            }
            catch (Exception e) { Fail("stage " + __0, e); }
        }

        /// <summary>Called once per world frame before the Before stage (from Temporal's MainRenderLoop prefix).</summary>
        public static void BeginFrame()
        {
            RollFrame(); // FrameState.Frame++, previous <- current: always, other packages count frames with it
            RollWarp();
            frameBegun = false;
            try
            {
                var g = game;
                if (!patched || g == null) { SetFrameJitter(0, 0, 0, 0, false); return; }
                dirty = true;
                if (!historyGame.TryGetTarget(out var last) || !ReferenceEquals(g, last))
                {
                    // another world: nothing of the last one may be reused
                    historyGame.SetTarget(g);
                    ClearHistory();
                    warpPrevSet = false; frozenSet = false; guiSwapped = false; guiSwappedGame = null;
                    Temporal.RequestReset("world");
                }
                RestoreGuiMatrices(); // normally done at stage Done already

                bool engaged = Frame.ShouldEngage();
                GetSizes(out int inW, out int inH, out int outW, out int outH);
                bool accumulates = engaged && BackendAccumulates();
                bool jitter = engaged && inW > 0 && inH > 0 && mode != JitterMode.Off && (accumulates || modeForced);

                float jx = 0, jy = 0;
                if (jitter)
                {
                    if (mode == JitterMode.Freeze && frozenSet) { jx = frozenX; jy = frozenY; }
                    else { PickJitter(FrameState.Frame, inW, outW, out jx, out jy); frozenX = jx; frozenY = jy; frozenSet = true; }
                }
                SetFrameJitter(jx, jy, inW, inH, jitter);

                worldBias = !accumulates ? 0f
                    : !float.IsNaN(LodBiasOverride) ? Math.Clamp(LodBiasOverride, -4f, 4f)
                    : outW > inW && inW > 0 ? (float)Math.Log2((double)inW / outW) + AutoLodBiasOffset : 0f;
                SyncSamplerBias(worldBias);

                frameBegun = true;
                if (jitter || projectionDirty)
                {
                    // PMatrix.Top still holds last frame's projection (and jitter): rebuild it now, as the sky renderer
                    // will again at Opaque 0.2. With nothing to add and nothing left over, leave the game's order alone.
                    projectionDirty = jitter;
                    g.Reset3DProjection();
                }
            }
            catch (Exception e) { Fail("frame start", e); }
        }

        /// <summary>The upscaler dropped its history (Temporal.ResetHistories).</summary>
        public static void Reset() => InvalidateHistory();

        // ------------------------------------------------------------ frame steps
        static void OnOpaque(ClientMain g)
        {
            if (!frameBegun || !ReferenceEquals(g, game) || capturedFrame == FrameState.Frame) return;
            capturedFrame = FrameState.Frame;

            CaptureWarp(g);
            FlushReset(); // a warp jump counts for this frame's HistoryValid

            var cam = g.MainCamera;
            var pos = g.EntityPlayer?.CameraPos;
            if (cam?.CameraMatrixOrigin != null && pos != null)
            {
                CaptureCamera(cam.CameraMatrixOrigin, pos.X, pos.Y, pos.Z, cam.ZNear, cam.ZFar, g.PerspectiveViewMat);
                FlushReset();
            }
            if (worldBias != 0f && !CostSwitch.NoAtlasBias) SetAtlasBias(g, worldBias);
        }

        static void FlushReset()
        {
            string r = TakePendingReset();
            if (r != null) Temporal.RequestReset(r);
        }

        /// <summary>Feature switched off (Temporal.Active false): undo what would otherwise outlive it. Runs from the
        /// first render stage after the switch; the projection waits for stage Before, when PMatrix.Top is the
        /// perspective matrix again and nothing was drawn with it yet.</summary>
        static void Cleanup(ClientMain g, EnumRenderStage stage)
        {
            try
            {
                RestoreGuiMatrices();
                if (atlasBiasOn) SetAtlasBias(g, 0f);
                if (samplerBias != 0f) SyncSamplerBias(0f);
                samplerOwner.Clear(); samplerId.Clear(); // don't keep disposed programs alive
                worldBias = 0f;
                SetFrameJitter(0, 0, 0, 0, false);
                ClearHistory();
                historyGame.SetTarget(null); game = null; frameBegun = false; frozenSet = false; warpCurSet = warpPrevSet = false;
                brokenBackend = null;
                if (projectionDirty)
                {
                    if (stage != EnumRenderStage.Before) return; // stay dirty until the next frame starts
                    projectionDirty = false;
                    g.Reset3DProjection(); // the postfix passes through now: the game's own matrix
                }
                dirty = false;
            }
            catch (Exception e) { dirty = false; projectionDirty = false; Fail("cleanup", e); }
        }

        // ------------------------------------------------------------ jitter choice
        static void GetSizes(out int inW, out int inH, out int outW, out int outH)
        {
            inW = inH = 0;
            // Primary as it is now: FrameState.RenderW/H are written at the blit, one frame late after a resize
            var fbs = ScreenManager.Platform?.FrameBuffers;
            var primary = fbs != null && fbs.Count > 0 ? fbs[(int)EnumFrameBuffer.Primary] : null;
            if (primary != null) { inW = primary.Width; inH = primary.Height; }
            if (inW <= 0 || inH <= 0) { inW = FrameState.RenderW; inH = FrameState.RenderH; }
            outW = FrameState.OutputW; outH = FrameState.OutputH;
            if (outW <= 0 || outH <= 0)
            {
                var w = Core.Window;
                if (w != null) { var s = w.FramebufferSize; outW = s.X; outH = s.Y; }
            }
            if (outW <= 0 || outH <= 0) { outW = inW; outH = inH; }
        }

        // Jitter and the sharper mip level are only right for a backend that builds its picture from several frames
        // (IUpscaleBackend.Accumulates, Frame). The bilinear stand-in does not: with it they would show as a wobble.
        static bool BackendAccumulates() => Upscaler.Accumulates;

        static void PickJitter(long frame, int inW, int outW, out float jx, out float jy)
        {
            phases = PhaseCount(inW, outW);
            Sequence(frame, phases, out jx, out jy);
            // a backend with its own sequence decides (MetalFX: vsu_jitter); the two are the same numbers by contract
            var b = Upscaler.Backend;
            if (b == null || !Upscaler.Ready || ReferenceEquals(b, brokenBackend)) return;
            try
            {
                b.JitterFor((uint)frame, out float bx, out float by);
                if (bx >= -0.5f && bx <= 0.5f && by >= -0.5f && by <= 0.5f) // also false for NaN
                {
                    if (Math.Abs(bx - jx) > 1e-5f || Math.Abs(by - jy) > 1e-5f) seqMismatch++;
                    jx = bx; jy = by;
                }
                else seqMismatch++;
            }
            catch (Exception e) { brokenBackend = b; Core.Log("Temporal jitter: the backend's sequence isn't available, using the built-in one: " + e.Message); }
        }

        // ------------------------------------------------------------ world-projected GUI
        static void SwapGuiMatrices(ClientMain g)
        {
            guiFrame = -1;
            if (guiSwapped || !frameBegun || !ReferenceEquals(g, game)) return;
            long now = FrameState.Frame, want = now;
            // what is on screen: the upscale of an earlier frame while engaged (Frame writes OutputFrame every frame,
            // equal to the current frame when it shows the current picture)
            if (FrameState.Engaged && FrameState.OutputFrame <= now && FrameState.OutputFrame > now - RingSize) want = FrameState.OutputFrame;
            if (want == now && !jitterOn) return; // the game's own snapshot is already right
            if (!MatricesFor(want, out double[] p, out double[] v))
            {
                if (!jitterOn || !MatricesFor(now, out p, out v)) return;
                want = now;
            }
            var proj = g.PerspectiveProjectionMat; var view = g.PerspectiveViewMat;
            if (proj == null || view == null || proj.Length < 16 || view.Length < 16) return;
            Array.Copy(proj, guiSavedProj, 16); Array.Copy(view, guiSavedView, 16);
            Array.Copy(p, proj, 16); Array.Copy(v, view, 16); // in place: the API hands these arrays out
            guiSwapped = true; guiSwappedGame = g; guiFrame = want;
        }

        static void RestoreGuiMatrices()
        {
            if (!guiSwapped) return;
            guiSwapped = false;
            var g = guiSwappedGame; guiSwappedGame = null;
            if (g?.PerspectiveProjectionMat == null || g.PerspectiveViewMat == null) return;
            Array.Copy(guiSavedProj, g.PerspectiveProjectionMat, 16);
            Array.Copy(guiSavedView, g.PerspectiveViewMat, 16);
        }

        // ------------------------------------------------------------ texture LOD bias (log2(inW/outW) - 0.5, -1.5 at 2x)
        // The world is drawn at render size, so the driver picks mip levels for render-size pixels; the upscaler
        // rebuilds output-size detail, which needs the level output-size pixels would have picked.
        //  - Block, item and entity atlas textures: glTexParameter, only between Opaque and the blit. The GUI draws
        //    item and block icons from the same atlases at output size; it must keep the game's own level.
        //  - chunkopaque and chunktopsoil sample the block atlas through sampler objects (ShaderRegistry.
        //    loadRegisteredShaderPrograms: SetCustomSampler "terrainTex"/"terrainTexLinear"), and a
        //    bound sampler object replaces the texture's own parameters. Those programs only draw the world, so their
        //    samplers keep the bias while engaged. Shader reloads make new sampler objects: checked every frame.
        static void SetAtlasBias(ClientMain g, float bias)
        {
            atlasCount = 0;
            SetAtlasBias(g.BlockAtlasManager, bias);
            SetAtlasBias(g.ItemAtlasManager, bias);
            SetAtlasBias(g.EntityAtlasManager, bias);
            atlasBiasOn = bias != 0f;
            // the last atlas stays bound on the active unit, as after the game's own BuildMipMaps; every draw binds its own
        }

        static void SetAtlasBias(TextureAtlasManager atlas, float bias)
        {
            List<LoadedTexture> list = atlas?.AtlasTextures;
            if (list == null) return;
            for (int i = 0; i < list.Count; i++)
            {
                var t = list[i];
                if (t == null || t.TextureId <= 0 || t.Disposed) continue;
                GL.BindTexture(TextureTarget.Texture2D, t.TextureId);
                GL.TexParameter(TextureTarget.Texture2D, (TextureParameterName)GL_TEXTURE_LOD_BIAS, bias);
                atlasCount++;
            }
        }

        static void SyncSamplerBias(float bias)
        {
            var programs = programsRef?.Invoke();
            if (programs == null) return;
            // Same program objects with the same sampler ids as last time, and the same bias: nothing to send.
            // The ids alone don't tell: a shader reload deletes the samplers and the driver hands the same numbers
            // out again for the new ones (bias 0). The reload does make new program objects (ShaderRegistry.ReloadShaders:
            // Dispose, registerDefaultShaderProgramsPre, loadRegisteredShaderPrograms), so those are compared too.
            int k = 0; bool same = bias == samplerBias;
            for (int i = 0; i < programs.Length && same; i++)
            {
                var p = programs[i];
                if (p == null || p.Disposed) continue;
                var cs = p.customSamplers;
                if (cs == null || cs.Count == 0) continue;
                foreach (var kv in cs)
                {
                    if (k >= samplerId.Count || !ReferenceEquals(samplerOwner[k], p) || samplerId[k] != kv.Value) { same = false; break; }
                    k++;
                }
            }
            if (same && k == samplerId.Count) return;

            samplerOwner.Clear(); samplerId.Clear(); samplerBias = bias;
            for (int i = 0; i < programs.Length; i++)
            {
                var p = programs[i];
                if (p == null || p.Disposed) continue;
                var cs = p.customSamplers;
                if (cs == null || cs.Count == 0) continue;
                foreach (var kv in cs)
                {
                    samplerOwner.Add(p); samplerId.Add(kv.Value);
                    if (kv.Value > 0 && GL.IsSampler(kv.Value))
                        GL.SamplerParameter(kv.Value, (SamplerParameterName)GL_TEXTURE_LOD_BIAS, bias);
                }
            }
        }

        // ------------------------------------------------------------ last frame's vertex-warp uniforms
        // Read at Opaque, when they are what the world shaders will get this frame: the counters advance in
        // DefaultShaderUniforms.Update (MainRenderLoop IL_010f), but GlobalWorldWarp and GlitchWaviness are written by
        // the game tick before that (EntityBehaviorTemporalStabilityAffected.OnGameTick) and by
        // a renderer (TemporalStabilityEffects.OnRenderFrame, 531984), and PlayerPos by the camera in stage Before
        // (PlayerCamera.OnBeforeRenderFrame3D). A prefix on Update would see two of them too late.
        static void RollWarp()
        {
            warpPrevSet = warpCurSet;
            if (warpCurSet) StoreWarpPrev();
            warpCurSet = false;
        }

        static void StoreWarpPrev()
        {
            FrameState.PrevTimeCounter = warpCur[0];
            FrameState.PrevWindWaveCounter = warpCur[1];
            FrameState.PrevWindWaveCounterHighFreq = warpCur[2];
            FrameState.PrevWaterWaveCounter = warpCur[3];
            FrameState.PrevWindSpeed = warpCur[4];
            FrameState.PrevGlobalWarpIntensity = warpCur[5];
            FrameState.PrevGlitchWaviness = warpCur[6];
            FrameState.PrevPlayerPos[0] = playerPosCur[0]; FrameState.PrevPlayerPos[1] = playerPosCur[1]; FrameState.PrevPlayerPos[2] = playerPosCur[2];
        }

        static void CaptureWarp(ClientMain g)
        {
            var u = g.shUniforms;
            if (u == null) return;
            warpCur[0] = u.TimeCounter;
            warpCur[1] = u.WindWaveCounter;
            warpCur[2] = u.WindWaveCounterHighFreq;
            warpCur[3] = u.WaterWaveCounter;
            warpCur[4] = u.WindSpeed;
            warpCur[5] = u.GlobalWorldWarp;
            warpCur[6] = u.GlitchWaviness;
            var pp = u.PlayerPos;
            if (pp != null) { playerPosCur[0] = pp.X; playerPosCur[1] = pp.Y; playerPosCur[2] = pp.Z; }
            warpCurSet = true;
            if (!warpPrevSet) { StoreWarpPrev(); return; } // first frame: previous = current, no warp motion
            if (Math.Abs(warpCur[5] - FrameState.PrevGlobalWarpIntensity) > WarpJump || Math.Abs(warpCur[6] - FrameState.PrevGlitchWaviness) > WarpJump)
                pendingReset = "warp jump";
        }

        // ------------------------------------------------------------ reporting
        static void Fail(string where, Exception e)
        {
            if (failure != null) return; // once: these run every frame
            failure = where + ": " + e.Message;
            Core.Log("Temporal jitter failed at " + failure);
        }

        public static string Stats()
        {
            if (!patched) return "Jitter: not patched" + (failure != null ? " (" + failure + ")" : "");
            string m = mode == JitterMode.On ? (modeForced ? "on (forced)" : "on") : mode == JitterMode.Off ? "off" : "freeze";
            string j = jitterOn
                ? FormattableString.Invariant($"{jitX:+0.000;-0.000}, {jitY:+0.000;-0.000} px of {renderW}x{renderH}, {phases} phases")
                : "not applied this frame";
            string hist = FrameState.HistoryValid ? "valid" : "none";
            string gui = guiFrame >= 0 ? FormattableString.Invariant($"frame {guiFrame} ({FrameState.Frame - guiFrame} back)") : "the game's own";
            string s = FormattableString.Invariant($"Jitter: {m}; {j}; frame {FrameState.Frame}; camera history {hist}, hand {(FrameState.HandValid ? "yes" : "no")}; ") +
                       FormattableString.Invariant($"LOD bias {worldBias:0.00} ({atlasCount} atlas textures, {samplerId.Count} samplers); GUI matrices: {gui}; ") +
                       FormattableString.Invariant($"resets asked {ResetsRequested}{(LastResetReason != null ? " (last: " + LastResetReason + ")" : "")}");
            if (seqMismatch > 0) s += FormattableString.Invariant($"; backend sequence differed {seqMismatch}x");
#if DEBUG_AIDS
            if (signX < 0 || signY < 0) s += "; TEST: sign flipped " + (signX < 0 ? "x" : "") + (signY < 0 ? "y" : "");
#endif
            if (failure != null) s += "; FAILED: " + failure;
            return s;
        }
    }
}
