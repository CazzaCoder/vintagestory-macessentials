using System;
using System.Collections.Generic;
using System.Reflection;
using HarmonyLib;
using OpenTK.Graphics.OpenGL;
using OpenTK.Mathematics;
using OpenTK.Windowing.Desktop;
using Vintagestory.API.Client;
using Vintagestory.Client;
using Vintagestory.Client.NoObf;

namespace MacDisplay.Temporal
{
    // Frame plumbing. What the game's frame looks like with the upscaler engaged (game 1.22.7):
    //
    //   ScreenManager.Render
    //     ClearFrameBuffer(Primary)            + C4 cleared                                   (ClearPostfix)
    //     world passes into Primary            + C4 written by the injected shaders, never blended
    //                                            (BlendPostfix, LoadPostfix, BindPostfix)
    //     MergeTransparentRenderPass           + the compose only raises C4.B                 (ComposePrefix, MergePostfix)
    //     post-processing, RenderFinalComposition  + C4 back in Primary's draw buffers        (FinalPostfix)
    //     stage 11 (block outline)
    //     BlitPrimaryToDefault                 replaced: resolve, submit, acquire, present, overlay  (BlitPrefix)
    //     stage 9, GUI                         unchanged, at output size
    //
    // The patches are only applied once the feature has been switched on (Temporal.EnsurePatched), and every hook's
    // first line returns to the game's own behaviour while Temporal.Active is false. The hooks that touch C4 also do
    // nothing while there is no C4 (FrameState.MotionTex == 0) or while another framebuffer is bound.
    public static class Frame
    {
        const int MaxFailures = 3;

        static bool patched;                 // every patch below is in place (all or nothing)
        static ClientPlatformWindows plat;
        static FrameBufferRef motionFb;      // the Primary framebuffer that carries C4
        static FrameBufferRef setupFor;      // the Primary that AfterSetup last looked at
        static bool drawBuffersSsao;         // Primary's draw buffers 2 and 3 as last set by the game
        static bool prepareOk;               // Prepare has its programs and textures for the render size
        static bool composeArmed;            // C4's compose state is set and must be put back
        static long seenFrame;               // FrameState.Frame at the last blit: it moves once per world frame
        static string disabled;              // our path failed: the game's blit is used until the next framebuffer rebuild
        static int resolveFailures;
        static long presented, passedOn, lastShownFrame;
        static bool lastShownUpscaled;
        static long upscaledShown;

        static AccessTools.FieldRef<ClientPlatformWindows, FrameBufferRef> CurFb;
        static AccessTools.FieldRef<ClientPlatformWindows, List<FrameBufferRef>> FrameBuffers;
        static AccessTools.FieldRef<ClientPlatformWindows, bool> Offscreen, RenderSsao, SetupSsao;
        static AccessTools.FieldRef<ClientPlatformWindows, GameWindowNative> Window;

        /// <summary>Binds the window's framebuffer the way the game's blit does (BlitPrimaryToDefault IL_001d–0046 are
        /// the same calls): framebuffer 0, viewport = window size in pixels, draw buffer BACK. The harness swaps it.</summary>
        internal static Action BindDefaultFb = () => plat.LoadFrameBuffer(EnumFrameBuffer.Default);

        // ------------------------------------------------------------ patching
        // The game methods this file patches. Hooks are counted in the same order (Stats: "hooks reached").
        static (MethodBase Target, string Prefix, string Postfix)[] Plan()
        {
            Type p = typeof(ClientPlatformWindows);
            var fbArg = new[] { typeof(EnumFrameBuffer) };
            return new (MethodBase Target, string Prefix, string Postfix)[]
            {
                (AccessTools.Method(p, "SetupDefaultFrameBuffers", Type.EmptyTypes), null, nameof(SetupPostfix)),
                (AccessTools.Method(p, "ClearFrameBuffer", fbArg), null, nameof(ClearPostfix)),
                (AccessTools.Method(p, "LoadFrameBuffer", fbArg), null, nameof(LoadPostfix)),
                (AccessTools.Method(p, "UnloadFrameBuffer", fbArg), null, nameof(BindPostfix)),
                (AccessTools.Method(p, "GlToggleBlend", new[] { typeof(bool), typeof(EnumBlendMode) }), null, nameof(BlendPostfix)),
                (AccessTools.PropertySetter(AccessTools.TypeByName("Vintagestory.Client.NoObf.ShaderProgramTransparentcompose"), "Revealage2D"), nameof(ComposePrefix), null),
                (AccessTools.Method(p, "MergeTransparentRenderPass", Type.EmptyTypes), null, nameof(MergePostfix)),
                (AccessTools.Method(p, "RenderFinalComposition", Type.EmptyTypes), null, nameof(FinalPostfix)),
                (AccessTools.Method(p, "BlitPrimaryToDefault", Type.EmptyTypes), nameof(BlitPrefix), null),
            };
        }

        const int HSetup = 0, HClear = 1, HLoad = 2, HBind = 3, HBlend = 4, HCompose = 5, HMerge = 6, HFinal = 7, HBlit = 8;
        static readonly string[] hookNames = { "setup", "clear", "load", "unload", "blend", "compose", "merge", "final", "blit" };
        static readonly long[] hits = new long[9]; // calls that reached each hook while the feature was on

        /// <summary>The methods Patch patches (null entries for any not found).</summary>
        public static MethodBase[] PatchTargets()
        {
            try { return Array.ConvertAll(Plan(), x => x.Target); }
            catch { return Array.Empty<MethodBase>(); }
        }

        /// <summary>To be called once at game start, whatever the setting says (called from
        /// Temporal.Apply): marks the methods above as not inlinable, so that callers compiled before the feature is
        /// switched on still reach the patches added then. Without it a caller the JIT has already optimised with a
        /// small target inlined never reaches a later patch (measured by History; set_Revealage2D is 14 bytes of IL).
        /// Patches nothing and changes no behaviour.</summary>
        public static void PrepareEarly()
        {
            try { History.DisableInlining(PatchTargets()); }
            catch (Exception e) { Core.Log("Temporal: could not prepare the frame methods for late patching: " + e.Message); }
        }

        internal static void Patch(Harmony h)
        {
            if (patched) return;
            CurFb = AccessTools.FieldRefAccess<ClientPlatformWindows, FrameBufferRef>("curFb");
            FrameBuffers = AccessTools.FieldRefAccess<ClientPlatformWindows, List<FrameBufferRef>>("frameBuffers");
            Offscreen = AccessTools.FieldRefAccess<ClientPlatformWindows, bool>("OffscreenBuffer");
            RenderSsao = AccessTools.FieldRefAccess<ClientPlatformWindows, bool>("RenderSSAO");
            SetupSsao = AccessTools.FieldRefAccess<ClientPlatformWindows, bool>("SetupSSAO");
            Window = AccessTools.FieldRefAccess<ClientPlatformWindows, GameWindowNative>("window");

            var plan = Plan();
            // all or nothing: a motion target that is attached but not kept clean, or a blit that is replaced without
            // one, is worse than the feature not engaging at all
            foreach (var x in plan)
                if (x.Target == null) throw new MissingMethodException("a game method the frame plumbing patches was not found (" + (x.Prefix ?? x.Postfix) + ")");
            var done = new List<(MethodBase, MethodInfo)>();
            try
            {
                foreach (var x in plan)
                {
                    MethodInfo mine = AccessTools.Method(typeof(Frame), x.Prefix ?? x.Postfix);
                    h.Patch(x.Target, prefix: x.Prefix != null ? new HarmonyMethod(mine) : null, postfix: x.Postfix != null ? new HarmonyMethod(mine) : null);
                    done.Add((x.Target, mine));
                }
            }
            catch
            {
                foreach (var (target, mine) in done) try { h.Unpatch(target, mine); } catch { }
                throw;
            }
            patched = true;
        }

        // ------------------------------------------------------------ engagement
        /// <summary>True when this frame should go through the upscaler: the feature is on, a backend and the motion
        /// target are set up, and nothing asks for the game's own blit this frame. Cheap; safe to call at any point
        /// of the frame, and it only changes at a framebuffer rebuild, a settings change or a failure.</summary>
        /// <summary>The "motion from depth only" mode. Primary keeps exactly the game's attachments (no C4), the shaders
        /// are not injected, and no per-binding hook makes a GL call; the resolve derives every pixel's motion from depth
        /// and the camera, and there is no reactive mask. Cheaper (about 0.7 ms at 50% on an M4 Pro), at the
        /// price of moving creatures and the hand being reprojected as if they were static (the upscaler's clip catches
        /// most of it: softer, no long trails). Changing it needs a shader reload and a framebuffer rebuild (ShaderInject.SetDepthOnly).</summary>
        public static bool DepthOnlyMotion;

        public static bool ShouldEngage() => Temporal.Active && SetUp(out _, out _) && !Final.BypassThisFrame;

        /// <summary>Everything a frame needs is in place: the patches, the motion target on the current Primary, the
        /// resolve and present passes, a backend set up for exactly the current sizes, and shaders that write C4.</summary>
        static bool SetUp(out FrameBufferRef primary, out Vector2i output)
        {
            primary = motionFb;
            output = default;
            if (!patched || disabled != null || (FrameState.MotionTex == 0 && !DepthOnlyMotion) || !prepareOk || !Upscaler.Ready ||
                plat == null || primary == null || primary.Disposed || !Offscreen(plat)) return false;
            var list = FrameBuffers(plat);
            if (list == null || list.Count == 0 || list[0] != primary) return false;
            output = OutputSize(plat);
            // the sizes change together with a framebuffer rebuild, which sets the backend up again
            return Upscaler.Matches(primary.Width, primary.Height, output.X, output.Y) && ShadersInjected();
        }

        /// <summary>The terrain program carries the motion output. Without it (the shaders were loaded before the
        /// feature was switched on and not reloaded since, or the injected terrain shader didn't link) C4 holds
        /// nothing an upscaler could use, and the game's own picture is the better one.</summary>
        static bool ShadersInjected()
        {
            if (DepthOnlyMotion) return true; // nothing is injected in this mode
            try
            {
                var terrain = ShaderPrograms.Chunkopaque;
                return terrain != null && ShaderInject.FamilyOf(terrain.ProgramId) != Family.None;
            }
            catch { return false; }
        }

        static string WhyNot()
        {
            if (!Temporal.Active) return "switched off";
            if (!patched) return "the game's frame code could not be patched";
            if (disabled != null) return disabled;
            if (!Upscaler.Ready) return Upscaler.Reason;
            if (!prepareOk) return "the resolve and present passes are not available";
            if (FrameState.MotionTex == 0 && !DepthOnlyMotion) return "no motion target on Primary";
            if (plat == null || !Offscreen(plat)) return "the game is drawing straight to the window";
            if (!ShadersInjected()) return "the terrain shader has no motion output (the shaders have not been reloaded since the feature was switched on, or the changed shader did not link)";
            if (!SetUp(out _, out _)) return "the window size changed and the framebuffers have not been rebuilt yet";
            if (Final.BypassThisFrame) return "bypassed for this frame";
            return null;
        }

        /// <summary>Back to the game's own blit until the framebuffers are next rebuilt.</summary>
        static void Disable(string why)
        {
            if (disabled == null) Core.Log("Temporal upscaling stopped, the game's own picture is used: " + why);
            disabled = why;
            FrameState.Engaged = false;
        }

        /// <summary>Rebuilds the game's framebuffers, which re-runs the setup below (after Upscaler.Force, for example).</summary>
        public static void Rebuild() => (ScreenManager.Platform as ClientPlatformWindows)?.RebuildFrameBuffers();

        /// <summary>The window's framebuffer size in pixels, exactly as the game's blit sizes its viewport: the game's
        /// get_ClientSize calls are routed through Hooks.GetClientSize, which is the Retina size while Retina is on.</summary>
        static Vector2i OutputSize(ClientPlatformWindows p)
        {
            NativeWindow w = Window(p) ?? Core.Window;
            return w == null ? default : Hooks.GetClientSize(w);
        }

        // ------------------------------------------------------------ the motion target on Primary
        // SetupDefaultFrameBuffers builds a new framebuffer list and returns it; the caller stores it
        // and disposes the old list afterwards (RebuildFrameBuffers IL_0010–001f). SsaoFormat transpiles the same
        // method, so this is a postfix.
        static void SetupPostfix(ClientPlatformWindows __instance, List<FrameBufferRef> __result)
        {
            if (!Temporal.Active) { DropMotion(); return; } // switched off: the rebuilt Primary has no C4, free the old texture
            hits[HSetup]++;
            try { AfterSetup(__instance, __result != null && __result.Count > 0 ? __result[0] : null); }
            catch (Exception e) { Disable("framebuffer setup failed: " + e.Message); }
        }

        /// <summary>The texture belongs to us; the framebuffer it was attached to is the game's to delete.</summary>
        static void DropMotion()
        {
            if (FrameState.MotionTex != 0)
            {
                try { MotionTarget.Delete(FrameState.MotionTex); } catch { }
                FrameState.MotionTex = 0;
            }
            motionFb = null;
            setupFor = null;
            composeArmed = false;
            FrameState.Engaged = false;
        }

        static void AfterSetup(ClientPlatformWindows p, FrameBufferRef primary)
        {
            plat = p;
            DropMotion();
            setupFor = primary;
            disabled = null;
            resolveFailures = 0;
            prepareOk = false;
            if (primary == null || primary.FboId == 0 || primary.Width <= 0 || primary.Height <= 0) return; // minimised (IL_00a0–00a7)

            Vector2i o = OutputSize(p);
            FrameState.RenderW = primary.Width; FrameState.RenderH = primary.Height;
            FrameState.OutputW = o.X; FrameState.OutputH = o.Y;

            // Nothing below is worth having unless a backend can take the frame: without one Primary stays exactly as
            // the game built it, and the injected shaders' location 4 goes nowhere.
            if (!Upscaler.EnsureConfigured(primary.Width, primary.Height, o.X, o.Y)) return;
            bool keptHistory = TaauBackend.KeptHistoryPending && Upscaler.Backend is TaauBackend;
            prepareOk = Prepare.EnsureResources(primary.Width, primary.Height);
            if (!prepareOk) { Core.Log("Temporal upscaling not in use: the resolve and present passes could not be set up"); return; }

            if (DepthOnlyMotion)
            {
                // Primary stays as the game built it; SetUp only needs to know which Primary this is
                motionFb = primary;
                if (!keptHistory) Temporal.RequestReset("framebuffers"); // kept across a render-size change
                return;
            }
            bool ssao = SetupSsao(p); // what the game just used for Primary's draw buffers (IL_032e)
            int tex = MotionTarget.Create(primary.FboId, primary.Width, primary.Height, ssao, out string error);
            if (tex == 0) { Disable(error); return; }
            FrameState.MotionTex = tex;
            motionFb = primary;
            drawBuffersSsao = ssao;
            // a render-size-only change (dynamic resolution) keeps the upscaler's output-size history, so no reset;
            // anything else (output size, first setup, another backend) starts over as before
            if (!keptHistory) Temporal.RequestReset("framebuffers");
        }

        // ClearFrameBuffer(EnumFrameBuffer): Primary is cleared with glClearBuffer per draw buffer
        // (IL_0071/008a, and 2 and 3 with SSAO), on the bound framebuffer. Called for Primary once a frame, from
        // ScreenManager.Render IL_003f, with Primary bound (ClearFrameBuffer(Default) binds it at IL_0057).
        static void ClearPostfix(ClientPlatformWindows __instance, EnumFrameBuffer __0)
        {
            if (!Temporal.Active) return;
            hits[HClear]++;
            if (__0 != EnumFrameBuffer.Primary) return;
            try
            {
                if (FrameState.MotionTex == 0)
                {
                    // switched on after the framebuffers were built and nothing rebuilt them since: set up on this Primary
                    var list = FrameBuffers(__instance);
                    FrameBufferRef primary = list != null && list.Count > 0 ? list[0] : null;
                    if (primary == null || primary == setupFor || CurFb(__instance) != primary) return;
                    AfterSetup(__instance, primary);
                    if (FrameState.MotionTex == 0) return;
                }
                if (CurFb(__instance) != motionFb || CostSwitch.NoHooks || CostSwitch.NoClearHook) return;
                // once a frame, put back everything C4 relies on, in case something outside the hooks below changed it
                MotionTarget.DrawBuffers(drawBuffersSsao);
                MotionTarget.ResetBlend();
                MotionTarget.Clear();
            }
            catch (Exception e) { Disable("clearing the motion target failed: " + e.Message); }
        }

        // RenderFinalComposition sets DrawBuffers(C0) at IL_0073 and puts back four (RenderSSAO) or
        // two buffers at IL_02c2/02e1, without C4. Stage 11 (block outline) draws after it and writes C4.
        static void FinalPostfix(ClientPlatformWindows __instance)
        {
            if (!Temporal.Active) return;
            hits[HFinal]++;
            if (CostSwitch.NoHooks || CostSwitch.NoFinalHook) return;
            if (FrameState.MotionTex == 0 || CurFb(__instance) != motionFb) return;
            drawBuffersSsao = RenderSsao(__instance);
            MotionTarget.DrawBuffers(drawBuffersSsao);
        }

        // GlToggleBlend sets glBlendFunc / glBlendFuncSeparate for every draw buffer on each call
        // (IL_0034–0082), and itself puts buffers 2 and 3 back to ONE, ZERO with SSAO (IL_008f–00b0). Only while
        // Primary is bound: the transparent (OIT) framebuffer has its own draw buffer 4, an accumulation bin that the
        // game blends ONE, ONE (SystemRenderOITLayers/BeforeOIT.OnRenderFrame IL_00e7–00ea).
        static void BlendPostfix(ClientPlatformWindows __instance, bool __0)
        {
            if (!Temporal.Active) return;
            hits[HBlend]++;
            if (CostSwitch.NoHooks || CostSwitch.NoBlendHook) return;
            if (!__0 || FrameState.MotionTex == 0 || CurFb(__instance) != motionFb) return;
            MotionTarget.NeverBlend();
        }

        // The blend functions are context state, not framebuffer state: a GlToggleBlend made while another framebuffer
        // was bound leaves buffer 4 blending when Primary comes back. Primary is bound again through
        // LoadFrameBuffer(Primary) (LoadFrameBuffer IL_0329–033e; also UnloadFrameBuffer(FrameBufferRef)) and
        // UnloadFrameBuffer(EnumFrameBuffer) (IL_004c–0059), so buffer 4 is put back there too.
        static void LoadPostfix(ClientPlatformWindows __instance, EnumFrameBuffer __0)
        {
            if (!Temporal.Active) return;
            hits[HLoad]++;
            if (CostSwitch.NoHooks || CostSwitch.NoLoadHook) return;
            if (__0 != EnumFrameBuffer.Primary || FrameState.MotionTex == 0 || CurFb(__instance) != motionFb) return;
            MotionTarget.NeverBlend();
        }

        static void BindPostfix(ClientPlatformWindows __instance)
        {
            if (!Temporal.Active) return;
            hits[HBind]++;
            if (CostSwitch.NoHooks || CostSwitch.NoLoadHook) return;
            if (FrameState.MotionTex == 0 || CurFb(__instance) != motionFb) return;
            MotionTarget.NeverBlend();
        }

        // MergeTransparentRenderPass binds Primary (IL_0015), sets glBlendFunc for every buffer at
        // IL_004b, calls set_Revealage2D at IL_006f and draws at IL_00ad. A prefix on the method itself would run
        // before IL_004b and be overwritten, so C4's state is set from the first uniform setter after it.
        // ShaderProgramTransparentcompose.set_Revealage2D has no other caller.
        static void ComposePrefix(ShaderProgramBase __instance)
        {
            if (!Temporal.Active) return;
            hits[HCompose]++;
            if (CostSwitch.NoHooks || CostSwitch.NoFinalHook) return;
            if (FrameState.MotionTex == 0 || plat == null || CurFb(plat) != motionFb) return;
            bool injected = false;
            try { injected = ShaderInject.FamilyOf(__instance.ProgramId) == Family.Compose; } catch { }
            MotionTarget.ComposeBegin(injected);
            composeArmed = true;
        }

        static void MergePostfix()
        {
            if (!Temporal.Active) return;
            hits[HMerge]++;
            if (!composeArmed) return;
            composeArmed = false;
            MotionTarget.ComposeEnd();
        }

        // ------------------------------------------------------------ the present path
        // BlitPrimaryToDefault: LoadFrameBuffer(Default), viewport = window size, blit shader, one
        // fullscreen triangle of Primary C0. Returning false skips it.
        static bool BlitPrefix()
        {
            if (!Temporal.Active) return true;
            hits[HBlit]++;
            // A world picture was drawn this frame only if the frame counter moved: Jitter.BeginFrame advances it in
            // the MainRenderLoop prefix. Menus and loading screens come through here too (ScreenManager.Render calls
            // the blit for every screen) and are left to the game.
            bool world = FrameState.Frame != seenFrame;
            seenFrame = FrameState.Frame;
            try
            {
                if (Present(world))
                {
                    presented++;
                    if (lastShownUpscaled) upscaledShown++;
                    // one line per session that says the upscaler is really drawing the picture (release logs too)
                    if (presented == 600) Core.Log($"Temporal upscaling engaged: {upscaledShown} of the first 600 world frames shown upscaled ({FrameState.RenderW}x{FrameState.RenderH} to {FrameState.OutputW}x{FrameState.OutputH}), {passedOn} frames left to the game's blit (menus, loading)");
                    return false;
                }
            }
            catch (Exception e)
            {
                Disable("the present step failed: " + e.Message);
                try { GL.UseProgram(0); GL.BindVertexArray(0); } catch { }
            }
            // the game's own blit draws this frame (menu, bypass, not set up, failure)
            passedOn++;
            Upscaler.Skipped();
            FrameState.Engaged = false;
            FrameState.OutputTex = 0;
            FrameState.OutputFrame = FrameState.Frame;
            return true;
        }

        static bool Present(bool world)
        {
            if (!world || !SetUp(out FrameBufferRef primary, out Vector2i o) || Final.BypassThisFrame) return false;
            FrameState.RenderW = primary.Width; FrameState.RenderH = primary.Height;
            FrameState.OutputW = o.X; FrameState.OutputH = o.Y;
            FrameState.Engaged = true;
            PresentCore(primary.ColorTextureIds[0], primary.DepthTextureId, o.X, o.Y);
            return true;
        }

        /// <summary>Resolve → submit → acquire → present → overlay, for a frame whose colour and depth are in these
        /// textures. No game types: the harness runs this as is.</summary>
        internal static void PresentCore(int colorTex, int depthTex, int outW, int outH)
        {
            bool submitted = false;
            if (Prepare.Resolve(depthTex, FrameState.MotionTex) && FrameState.ResolvedMotionTex != 0 && FrameState.ResolvedReactiveTex != 0)
            {
                resolveFailures = 0;
                var inputs = new UpscaleInputs
                {
                    ColorTex = (uint)colorTex, DepthTex = (uint)depthTex,
                    MotionTex = (uint)FrameState.ResolvedMotionTex, ReactiveTex = (uint)FrameState.ResolvedReactiveTex,
                    JitterX = FrameState.JitterPxX, JitterY = FrameState.JitterPxY,
                    Frame = FrameState.Frame,
                };
                submitted = Upscaler.Submit(in inputs); // adds Reset and consumes FrameState.ResetPending
            }
            else if (++resolveFailures >= MaxFailures) Disable($"the motion resolve failed {resolveFailures} frames in a row");
            if (!submitted) Upscaler.Skipped(); // this frame is shown as it is; the next submission is a cut

            // An earlier frame's upscale (or this one's, from an immediate backend), or 0: nothing may be shown yet,
            // and Present draws this frame's own colour, as the game's blit would. Sets FrameState.OutputTex/OutputFrame.
            uint tex = Upscaler.Acquire();
            lastShownUpscaled = tex != 0;
            lastShownFrame = FrameState.OutputFrame;

            BindDefaultFb();
            // A backend may draw its picture into the window itself (IUpscaleBackend.DrawOutput), which saves one
            // full-size copy. Otherwise, and for debug views and frames with nothing to show, Present draws.
            if (tex == 0 || Prepare.Debug != DebugView.Off || !Upscaler.DrawOutput(outW, outH))
                Prepare.Present(tex, Upscaler.OutputIsRectangle, colorTex, outW, outH);
            Final.DrawOverlay(outW, outH);
            // what the game's blit leaves behind (BlitPrimaryToDefault IL_0069 Stop, RenderFullscreenTriangle IL_0025)
            GL.UseProgram(0);
            GL.BindVertexArray(0);
        }

        // ------------------------------------------------------------ the dialog's status line, .mefx stats
        /// <summary>One line for the settings dialog: off, in use with sizes and backend, or why not.</summary>
        public static string Status()
        {
            if (!Core.S.TemporalUpscale) return "Off";
            string why = WhyNot();
            if (why != null) return "Not in use: " + why;
            if (!FrameState.Engaged) return "On (waiting for a world frame)";
            return $"On: {FrameState.RenderW}x{FrameState.RenderH} to {FrameState.OutputW}x{FrameState.OutputH}, {Upscaler.Backend?.Name}";
        }

        public static string Stats()
        {
            if (!Temporal.Active) return null;
            string why = WhyNot();
            string s = why == null
                ? $"Frame: engaged, {FrameState.RenderW}x{FrameState.RenderH} to {FrameState.OutputW}x{FrameState.OutputH}"
                : "Frame: the game's own blit is in use (" + why + ")";
            if (why == null)
            {
                long behind = FrameState.Frame - lastShownFrame;
                s += lastShownUpscaled
                    ? $"\nFrame: on screen is world frame {lastShownFrame}, upscaled, {behind} behind the HUD"
                    : $"\nFrame: on screen is world frame {lastShownFrame}, its own colour stretched (no upscaled frame to show yet)";
                s += $"\nFrame: the debug views (motion, reactive, depth, source) show the current frame; the world picture is {FrameState.Lag} frames behind it";
            }
            var reached = new System.Text.StringBuilder("\nFrame: hooks reached:");
            for (int i = 0; i < hits.Length; i++) reached.Append(' ').Append(hookNames[i]).Append(' ').Append(hits[i]);
            s += reached.ToString();
            s += $"\nFrame: motion target {(FrameState.MotionTex != 0 ? "texture " + FrameState.MotionTex : DepthOnlyMotion ? "none (motion from depth only)" : "none")}, {presented} frames presented, {passedOn} left to the game's blit";
            return s;
        }
    }
}
