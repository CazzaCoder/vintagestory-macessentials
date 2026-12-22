using System;
using System.Collections.Generic;
using System.Reflection;
using HarmonyLib;
using OpenTK.Graphics.OpenGL;
using Vintagestory.API.Client;
using Vintagestory.Client;
using Vintagestory.Client.NoObf;

namespace MacDisplay.Temporal
{
    // Final-composition split and edge cases. with FinalSource.cs, FinalOverlay.cs and
    // Shaders/mefx-overlay.fsh. What changes in the game's frame while an accumulating upscaler is engaged
    // (game 1.22.7):
    //
    //   ShaderRegistry.LoadShaderProgram → registerDefaultShaderCodePrefixes (373526)   postfix SourcePostfix: for
    //        "final" only, FinalSource's two edits (mefx_finalSplit.x: skip FXAA, .y: stop before ColorGrade). Only
    //        while the feature is on; a shader reload without it gives the game's own final back.
    //   ShaderProgram.Compile()                                    postfix CompilePostfix: if the edited final does not
    //        compile or link, the edit is undone and it is compiled again as the game's.
    //   ScreenManager.Render (288174):
    //     RenderPostprocessingEffects (IL_05dc reads RenderFXAA)   prefix PostPrefix: RenderFXAA = false this frame,
    //        so the Luma pass is skipped (window_RenderFrame recomputes it from the setting every frame, IL_00e1–00f1).
    //     RenderFinalComposition (322136)                          prefix FinalPrefix / finalizer FinalFinalizer:
    //        mefx_finalSplit for this frame; DefaultShaderUniforms.FrostVignetting, DamageVignetting (and
    //        GlitchStrength while the grade is deferred) are 0 for the duration of the call, which is where final's
    //        setters read them (IL_0210–0289), and are put back right after. The values go to the overlay.
    //     stage 11, BlitPrimaryToDefault                           Frame's prefix presents, then calls DrawOverlay;
    //                                                              postfix BlitPostfix draws it if the game's own
    //                                                              blit ran instead (menu frame, failure).
    //   SystemScreenshot.takeMegaScreenshot / the F12 handler      postfix: remember the system; BypassThisFrame while a
    //        mega screenshot runs or a screenshot will read Primary (ScaleScreenshot on: AfterFinalCompo, stage 11).
    //   RiftRenderer.OnRenderFrame (VSSurvival, stage AfterBlit)   prefix/finalizer, patched once the type exists: on
    //        frames with an overlay it samples the picture on screen instead of Primary (which has no overlay).
    //
    // The player's FXAA setting (ClientSettings.FXAA) is never written and its getter is not patched: the game's
    // graphics menu reads it (SetGfxValues) and keeps showing the player's value.
    public static class Final
    {
        /// <summary>Frames the grade stays deferred after the glitch has gone back to 0. Avoids switching the
        /// upscaler's input between graded and ungraded colour (a history reset each time) while the glitch flickers.</summary>
        const int DeferHoldFrames = 60;

        static bool patchedSource, patchedCompile, patchedPost, patchedFinal, patchedBlit, patchedShots, riftTried, riftPatched;
        static Harmony harmony;
        static string overlayTemplate;

        /// <summary>Why upscaling can't run (the game's final shader can't be read); null when it can. Decided each time
        /// that shader is loaded with upscaling on. While set, Temporal.Active is false: the game renders as without it.</summary>
        public static string Unavailable { get; private set; }
        /// <summary>Unavailable changed while shaders were loading; Temporal reloads them at the next frame.</summary>
        internal static bool ReloadPending;

        static AccessTools.FieldRef<ClientPlatformWindows, bool> RenderFxaaField, OffscreenField;
        static AccessTools.FieldRef<ClientPlatformWindows, List<FrameBufferRef>> FrameBuffersField;

        // the final program as last edited (a shader reload makes a new ShaderProgram object)
        static readonly WeakReference<ShaderProgram> editedProgram = new WeakReference<ShaderProgram>(null);
        static FinalSource.Result edit;
        static string editOriginalCode;
        static bool inRecompile;
        static string sourceNote = "not loaded since the feature was switched on";
        static int splitPid, splitLoc = -1;  // program id the location belongs to
        static float splitX, splitY;         // value last set on splitPid
        static int gradePid;
        static int[] gradeLoc = new int[9];

        // this frame
        static bool fxaaClearedThisFrame;     // PostPrefix cleared RenderFXAA; FinalPrefix pairs mefx_finalSplit.x with it
        static bool fxaaReplacedLast;         // the last world frame replaced FXAA (dialog, stats)
        static bool pending;                  // the overlay still has to be drawn this frame
        static OverlayValues pendingValues;
        static bool overlayOnScreen;          // drawn this frame (rift)
        static int deferHold;
        static bool deferActive, lastBypass, overlayBroken;

        // stats
        static long framesFxaa, framesVignette, framesDefer, drawnByBlit, missed, bypassed, riftSwaps, edits, editsUndone;
        static OverlayValues lastValues;

        static readonly WeakReference<object> screenshotSystem = new WeakReference<object>(null);
        static AccessTools.FieldRef<object, int> MegaCount;
        static AccessTools.FieldRef<object, bool> TakeShot, UsePrimary;

        // ------------------------------------------------------------ patching
        static Type ScreenshotType => AccessTools.TypeByName("Vintagestory.Client.NoObf.SystemScreenshot");

        /// <summary>The game methods Patch patches (null entries for any not found). RiftRenderer is not here: it is in
        /// VSSurvivalMod, which is loaded later, and it is called through IRenderer (never inlined).</summary>
        public static MethodBase[] PatchTargets()
        {
            try
            {
                Type p = typeof(ClientPlatformWindows), shot = ScreenshotType;
                return new MethodBase[]
                {
                    AccessTools.Method(typeof(ShaderRegistry), "registerDefaultShaderCodePrefixes"),
                    AccessTools.Method(typeof(ShaderProgram), "Compile", Type.EmptyTypes),
                    AccessTools.Method(p, "RenderPostprocessingEffects"),
                    AccessTools.Method(p, "RenderFinalComposition", Type.EmptyTypes),
                    AccessTools.Method(p, "BlitPrimaryToDefault", Type.EmptyTypes),
                    shot == null ? null : AccessTools.Method(shot, "takeMegaScreenshot"),
                    shot == null ? null : AccessTools.Method(shot, "<.ctor>b__2_0"),
                };
            }
            catch { return Array.Empty<MethodBase>(); }
        }

        /// <summary>To be called once at game start, whatever the setting says (as History and Frame): marks the
        /// methods above as not inlinable, so callers compiled before the feature is switched on reach the patches.
        /// Patches nothing and changes no behaviour.</summary>
        public static void PrepareEarly()
        {
            try { History.DisableInlining(PatchTargets()); }
            catch (Exception e) { Core.Log("Temporal: could not prepare the final-composition methods for late patching: " + e.Message); }
        }

        internal static void Patch(Harmony h)
        {
            harmony = h;
            if (overlayTemplate == null) overlayTemplate = Prepare.LoadShaderSource("mefx-overlay.fsh");
            Type p = typeof(ClientPlatformWindows);
            RenderFxaaField ??= AccessTools.FieldRefAccess<ClientPlatformWindows, bool>("RenderFXAA");
            OffscreenField ??= AccessTools.FieldRefAccess<ClientPlatformWindows, bool>("OffscreenBuffer");
            FrameBuffersField ??= AccessTools.FieldRefAccess<ClientPlatformWindows, List<FrameBufferRef>>("frameBuffers");

            if (overlayTemplate == null) Core.Log("Temporal: mefx-overlay.fsh is missing from the build; the game's final pass is left as it is");
            else
            {
                patchedSource = patchedSource || TryPatch(AccessTools.Method(typeof(ShaderRegistry), "registerDefaultShaderCodePrefixes"), postfix: nameof(SourcePostfix));
                patchedCompile = patchedCompile || TryPatch(AccessTools.Method(typeof(ShaderProgram), "Compile", Type.EmptyTypes), postfix: nameof(CompilePostfix));
            }
            patchedPost = patchedPost || TryPatch(AccessTools.Method(p, "RenderPostprocessingEffects"), prefix: nameof(PostPrefix));
            patchedFinal = patchedFinal || TryPatch(AccessTools.Method(p, "RenderFinalComposition", Type.EmptyTypes), prefix: nameof(FinalPrefix), finalizer: nameof(FinalFinalizer));
            patchedBlit = patchedBlit || TryPatch(AccessTools.Method(p, "BlitPrimaryToDefault", Type.EmptyTypes), postfix: nameof(BlitPostfix));

            if (!patchedShots)
            {
                Type shot = ScreenshotType;
                if (shot != null)
                {
                    MegaCount = AccessTools.FieldRefAccess<int>(shot, "doTakeMegaScreenshot");
                    TakeShot = AccessTools.FieldRefAccess<bool>(shot, "takeScreenshot");
                    UsePrimary = AccessTools.FieldRefAccess<bool>(shot, "usePrimaryFramebuffer");
                    patchedShots = TryPatch(AccessTools.Method(shot, "takeMegaScreenshot"), postfix: nameof(ShotPostfix))
                                 & TryPatch(AccessTools.Method(shot, "<.ctor>b__2_0"), postfix: nameof(ShotPostfix));
                }
                if (!patchedShots) Core.Log("Temporal: the screenshot hooks were not found; a mega screenshot taken while the upscaler is on may show the low-resolution frame");
            }
        }

        static bool TryPatch(MethodBase target, string prefix = null, string postfix = null, string finalizer = null)
        {
            if (target == null) { Core.Log($"Temporal: final composition: a game method was not found ({prefix ?? postfix})"); return false; }
            try
            {
                HarmonyMethod M(string n) => n == null ? null : new HarmonyMethod(AccessTools.Method(typeof(Final), n));
                harmony.Patch(target, prefix: M(prefix), postfix: M(postfix), finalizer: M(finalizer));
                return true;
            }
            catch (Exception e) { Core.Log($"Temporal: final composition: patching {target.Name} failed: {e.Message}"); return false; }
        }

        /// <summary>VSSurvival's rift renderer, once its assembly is loaded (it is not at game start).</summary>
        static void TryPatchRift()
        {
            if (riftTried || harmony == null || World.Api == null) return; // mods (VSSurvival) are loaded with the world
            riftTried = true;
            try
            {
                Type t = AccessTools.TypeByName("Vintagestory.GameContent.RiftRenderer");
                if (t == null) return; // no VSSurvival
                var m = AccessTools.Method(t, "OnRenderFrame", new[] { typeof(float), typeof(EnumRenderStage) });
                riftPatched = TryPatch(m, prefix: nameof(RiftPrefix), finalizer: nameof(RiftFinalizer));
            }
            catch (Exception e) { Core.Log("Temporal: rift hook skipped: " + e.Message); }
        }

        // ------------------------------------------------------------ the final program's source
        // registerDefaultShaderCodePrefixes(ShaderProgram, bool) is the last step of LoadShaderProgram: Code has its
        // includes expanded and PrefixCode its defines; ShaderProgram.Compile() follows (loadRegisteredShaderPrograms).
        static void SourcePostfix(ShaderProgram __0)
        {
            if (!Temporal.Wanted || __0 == null || __0.PassName != "final") return;
            try
            {
                var fs = __0.FragmentShader;
                if (fs?.Code == null) { sourceNote = "final has no fragment code"; SetUnavailable("the game's final shader could not be read"); return; }
                string overlayCode = fs.Code;
#if DEBUG_AIDS
                // test aid: MACESS_FAIL_OVERLAY=1: nothing to assemble from; another value: that name is changed all through
                // the game's shader, as if a mod had rewritten that block
                string fail = Environment.GetEnvironmentVariable("MACESS_FAIL_OVERLAY");
                if (fail == "1") overlayCode = null; else if (!string.IsNullOrEmpty(fail)) overlayCode = fs.Code = fs.Code.Replace(fail, "changed_");
#endif
                string overlay = FinalSource.Assemble(overlayTemplate, overlayCode, out string missing);
#if DEBUG_AIDS
                if (overlay != null) System.IO.File.WriteAllText(System.IO.Path.Combine(Settings.Dir(Core.DataPath), "overlay-assembled.fsh"), overlay);
#endif
                SetUnavailable(overlay != null ? null : "the game's final shader could not be read");
                if (overlay == null) { edit = null; editOriginalCode = null; return; }
                if (missing != null) Core.Log("Upscaling: the game's final shader was changed by a mod or a game update (not found: " + missing + "); the game draws that effect itself");
                FinalOverlay.Source = overlay;
                var r = FinalSource.Apply(fs.Code, overlay);
                sourceNote = r.Note;
                editedProgram.SetTarget(__0);
                edit = r;
                editOriginalCode = r.Changed ? fs.Code : null;
                if (r.Changed) { fs.Code = r.Code; edits++; }
                splitPid = 0; gradePid = 0;
            }
            catch (Exception e) { sourceNote = "edit failed: " + e.Message; edit = null; }
        }

        static void SetUnavailable(string why)
        {
            if (why == Unavailable) return;
            Unavailable = why;
            ReloadPending = true; // the shaders loaded before this one were made for the other case
            Core.Log(why == null ? "Upscaling is available again" : "Upscaling unavailable: " + why);
        }

        static void CompilePostfix(ShaderProgram __instance, ref bool __result)
        {
            if (__result || inRecompile || editOriginalCode == null) return;
            if (!editedProgram.TryGetTarget(out var p) || !ReferenceEquals(p, __instance)) return;
            try
            {
                Core.Log("Temporal: the game's final shader did not compile with the upscaler's changes; using it unchanged");
                __instance.FragmentShader.Code = editOriginalCode;
                editOriginalCode = null;
                edit = new FinalSource.Result { Code = __instance.FragmentShader.Code, Note = "the edited shader did not compile" };
                sourceNote = edit.Note;
                editsUndone++;
                inRecompile = true;
                __result = __instance.Compile();
            }
            catch (Exception e) { Core.Log("Temporal: recompiling final failed: " + e.Message); }
            finally { inRecompile = false; }
        }

        /// <summary>What the current final program allows. False parts: the game keeps doing them itself.</summary>
        static bool CurrentFinal(out bool fxaa, out bool defer, out bool vignettes, out int pid)
        {
            fxaa = defer = vignettes = false; pid = 0;
            var fp = ShaderPrograms.Final;
            if (fp == null || edit == null || !editedProgram.TryGetTarget(out var p) || !ReferenceEquals(p, fp)) return false;
            pid = fp.ProgramId;
            if (pid == 0) return false;
            vignettes = edit.Vignettes;
            if (edit.Changed)
            {
                if (pid != splitPid) { splitPid = pid; splitLoc = GL.GetUniformLocation(pid, FinalSource.SplitUniform); splitX = splitY = 0; }
                fxaa = edit.Fxaa && splitLoc >= 0;
                defer = edit.Defer && splitLoc >= 0;
            }
            return true;
        }

        static void SetSplit(int pid, float x, float y)
        {
            if (pid == 0 || pid != splitPid || splitLoc < 0 || (x == splitX && y == splitY)) return;
            GL.ProgramUniform2(pid, splitLoc, x, y);
            splitX = x; splitY = y;
        }

        // ------------------------------------------------------------ the frame
        /// <summary>An accumulating upscaler takes this frame (Frame decides; it already includes BypassThisFrame).</summary>
        static bool Accumulating() => Frame.ShouldEngage() && Upscaler.Accumulates;

        // RenderPostprocessingEffects(float[]): the Luma pass (IL_05db–0620) runs when RenderFXAA is set.
        static void PostPrefix(ClientPlatformWindows __instance)
        {
            fxaaClearedThisFrame = false;
            if (!Temporal.Active) return;
            try
            {
                if (!RenderFxaaField(__instance)) return; // FXAA off in the settings (or no post-processing this frame)
                if (!CurrentFinal(out bool fxaa, out _, out _, out _) || !fxaa || !Accumulating()) return;
                RenderFxaaField(__instance) = false;     // this frame only: window_RenderFrame sets it again next frame
                fxaaClearedThisFrame = true;
            }
            catch (Exception e) { Fail("FXAA", e); }
        }

        struct Saved { public bool Set; public DefaultShaderUniforms U; public float Frost, Damage, Glitch; public int Pid; public bool ReadGrade; }

#if DEBUG_AIDS
        /// <summary>Test aid (script step "vignette"): frost, damage and glitch strengths to draw instead of the game's.</summary>
        public static float[] DebugEffects;
#endif

        static void FinalPrefix(ClientPlatformWindows __instance, out Saved __state)
        {
            __state = default;
#if DEBUG_AIDS
            if (DebugEffects is float[] fx) { var du = __instance.ShaderUniforms; du.FrostVignetting = fx[0]; du.DamageVignetting = fx[1]; du.GlitchStrength = fx[2]; }
#endif
            bool fxaaOff = fxaaClearedThisFrame;
            fxaaClearedThisFrame = false;
            pending = false;
            overlayOnScreen = false;
            if (!Temporal.Active) { Idle(); return; }
            try
            {
                TryPatchRift();
                bool bypass = BypassThisFrame;
                if (bypass) bypassed++;
                if (lastBypass && !bypass) Temporal.RequestReset("screenshot");
                lastBypass = bypass;

                bool known = CurrentFinal(out _, out bool canDefer, out bool canVignettes, out int pid);
                bool engaged = OffscreenField(__instance) && Accumulating();
                var u = __instance.ShaderUniforms;
                float frost = u.FrostVignetting, damage = u.DamageVignetting, glitch = u.GlitchStrength;

                bool split = known && engaged && canVignettes && !overlayBroken && patchedBlit && Prepare.Debug == DebugView.Off;
                if (split && !FinalOverlay.EnsureProgram())
                {
                    overlayBroken = true; split = false;
                    Core.Log("Temporal: the overlay pass is unavailable, the vignettes stay in the game's final pass: " + FinalOverlay.Failure);
                }

                // the glitch: the grade moves behind the upscale while it is on, and for a moment after
                if (!split || !canDefer) deferHold = 0;
                else if (glitch > 0) deferHold = DeferHoldFrames;
                else if (deferHold > 0) deferHold--;
                bool defer = deferHold > 0;
                if (defer != deferActive)
                {
                    deferActive = defer;
                    Temporal.RequestReset(defer ? "glitch effect" : "glitch effect over"); // the upscaler's input changes colour space
                }
                bool vignette = split && (frost > 0 || damage > 0);

                fxaaReplacedLast = fxaaOff;
                if (fxaaOff) framesFxaa++;
                if (known) SetSplit(pid, fxaaOff ? 1 : 0, defer ? 1 : 0);
                if (!vignette && !defer) return;

                pendingValues = new OverlayValues
                {
                    Frost = frost, Damage = damage, DamageSide = u.DamageVignettingSide,
                    Glitch = defer ? glitch : 0, WindWaveCounter = u.WindWaveCounter, DeferGrade = defer,
                };
                pendingValues.GradeDefaults();
                __state = new Saved { Set = true, U = u, Frost = frost, Damage = damage, Glitch = glitch, Pid = pid, ReadGrade = defer };
                u.FrostVignetting = 0;
                u.DamageVignetting = 0;
                if (defer) u.GlitchStrength = 0;
                pending = true;
                if (defer) framesDefer++; else framesVignette++;
            }
            catch (Exception e) { Fail("final composition", e); }
        }

        static Exception FinalFinalizer(Saved __state, Exception __exception)
        {
            if (!__state.Set) return __exception;
            var u = __state.U;
            u.FrostVignetting = __state.Frost;
            u.DamageVignetting = __state.Damage;
            u.GlitchStrength = __state.Glitch;
            if (__exception != null) { pending = false; return __exception; }
            if (__state.ReadGrade)
            {
                try { ReadGrade(__state.Pid, ref pendingValues); }
                catch (Exception e) { pending = false; Fail("reading the colour grade", e); }
            }
            return null;
        }

        static readonly string[] gradeNames = { "gammaLevel", "brightnessLevel", "contrastLevel", "sepiaLevel", "extraGamma", "minlight", "maxlight", "minsat", "maxsat" };

        /// <summary>ColorGrade's uniforms as the game's final pass had them this frame (set by its setters, or by a mod:
        /// read back, not recomputed). A uniform final doesn't use keeps final.fsh's default.</summary>
        static void ReadGrade(int pid, ref OverlayValues v)
        {
            if (pid != gradePid)
            {
                for (int i = 0; i < gradeNames.Length; i++) gradeLoc[i] = GL.GetUniformLocation(pid, gradeNames[i]);
                gradePid = pid;
            }
            float G(int i, float def)
            {
                if (gradeLoc[i] < 0) return def;
                GL.GetUniform(pid, gradeLoc[i], out float f);
                return f;
            }
            v.Gamma = G(0, v.Gamma); v.Brightness = G(1, v.Brightness); v.Contrast = G(2, v.Contrast); v.Sepia = G(3, v.Sepia);
            v.ExtraGamma = G(4, v.ExtraGamma); v.MinLight = G(5, v.MinLight); v.MaxLight = G(6, v.MaxLight);
            v.MinSat = G(7, v.MinSat); v.MaxSat = G(8, v.MaxSat);
        }

        /// <summary>Draws the captured screen-locked overlays (vignettes, glitch) at output size after Present. Frame
        /// calls it with the window bound and the upscaled picture in it.</summary>
        public static void DrawOverlay(int outW, int outH)
        {
            if (!pending) return;
            pending = false;
            if (!Temporal.Active) return;
            Draw(outW, outH);
        }

        // The game's own blit drew the frame after all (Frame left it: not a world frame, a failure): the overlay goes
        // on top of that, at the window size the blit used. Its viewport is still set (BlitPrimaryToDefault IL_0029).
        static void BlitPostfix()
        {
            if (!pending) return;
            pending = false;
            if (!Temporal.Active) return;
            try
            {
                var vp = new int[4];
                GL.GetInteger(GetPName.Viewport, vp);
                if (Draw(vp[2], vp[3])) drawnByBlit++;
            }
            catch (Exception e) { Fail("overlay after the game's blit", e); }
        }

        static bool Draw(int w, int h)
        {
            try
            {
                if (FinalOverlay.Draw(in pendingValues, w, h)) { overlayOnScreen = true; lastValues = pendingValues; return true; }
                missed++;
                if (!overlayBroken) { overlayBroken = true; Core.Log("Temporal: the overlay pass failed, the vignettes go back to the game's final pass: " + FinalOverlay.Failure); }
            }
            catch (Exception e) { missed++; Fail("overlay", e); }
            return false;
        }

        /// <summary>The feature is off: the edited final (if it is still loaded) behaves as the game's, and nothing
        /// of ours stays allocated.</summary>
        static void Idle()
        {
            fxaaReplacedLast = false;
            deferHold = 0; deferActive = false;
            try
            {
                if (splitPid != 0 && (splitX != 0 || splitY != 0) && ShaderPrograms.Final?.ProgramId == splitPid) SetSplit(splitPid, 0, 0);
                if (FinalOverlay.HasResources) FinalOverlay.Dispose();
                overlayBroken = false;
            }
            catch { }
        }

        static void Fail(string what, Exception e)
        {
            overlayBroken = true;
            Core.Log($"Temporal: {what} hook failed, left to the game from now on: {e.Message}");
        }

        // ------------------------------------------------------------ screenshots
        static void ShotPostfix(object __instance) => screenshotSystem.SetTarget(__instance);

        /// <summary>True when this frame must use the game's own path: a mega screenshot is under way (it sets SSAA to
        /// MegaScreenshotSizeMul, rebuilds the framebuffers and reads Primary), or a screenshot will be read from
        /// Primary at stage AfterFinalComposition (ScaleScreenshot on). Cheap; never calls Frame.ShouldEngage().</summary>
        public static bool BypassThisFrame
        {
            get
            {
                if (DynamicRes.NativeNow) return true; // UX (06): Auto at native: the game's own frame, the upscaler steps aside
                if (!patchedShots || !screenshotSystem.TryGetTarget(out object s) || s == null) return false;
                try { return MegaCount(s) > 0 || (TakeShot(s) && UsePrimary(s)); }
                catch { return false; }
            }
        }

        // ------------------------------------------------------------ the rift (VSSurvival, stage AfterBlit)
        // RiftRenderer.OnRenderFrame binds FrameBuffers[0].ColorTextureIds[0] as primaryFb and samples it at
        // gl_FragCoord / FrameWidth (the window size), so any texture covering the window works. Vanilla Primary holds
        // final's whole output; while the overlay is drawn after the upscale, Primary lacks it (and holds ungraded
        // colour while the glitch is deferred). On those frames only, the rift gets a copy of the picture on screen.
        // On other frames it samples Primary, as in vanilla at Resolution below 100%.
        static void RiftPrefix(out int __state)
        {
            __state = 0;
            if (!Temporal.Active || !overlayOnScreen) return;
            try
            {
                var plat = ScreenManager.Platform as ClientPlatformWindows;
                var list = plat == null ? null : FrameBuffersField(plat);
                var primary = list != null && list.Count > 0 ? list[0] : null;
                if (primary?.ColorTextureIds == null || primary.ColorTextureIds.Length == 0) return;
                int tex = FinalOverlay.CopyCurrent(FrameState.OutputW, FrameState.OutputH);
                if (tex == 0) return;
                __state = primary.ColorTextureIds[0];
                primary.ColorTextureIds[0] = tex;
                riftSwaps++;
            }
            catch (Exception e) { __state = 0; Core.Log("Temporal: rift hook: " + e.Message); }
        }

        static Exception RiftFinalizer(int __state, Exception __exception)
        {
            if (__state == 0) return __exception;
            try
            {
                var plat = ScreenManager.Platform as ClientPlatformWindows;
                var list = plat == null ? null : FrameBuffersField(plat);
                if (list != null && list.Count > 0 && list[0]?.ColorTextureIds != null) list[0].ColorTextureIds[0] = __state;
            }
            catch { }
            return __exception;
        }

        // ------------------------------------------------------------ status
        /// <summary>True while FXAA is being replaced by the upscaler (shown in the dialog): the player has FXAA on, and
        /// the last world frame went through an accumulating upscaler with the Luma pass and FXAA read skipped.</summary>
        public static bool FxaaReplaced => Temporal.Active && fxaaReplacedLast;

        public static string Stats()
        {
            if (!Temporal.Active) return null;
            string fx = FxaaReplaced ? "replaced by the upscaler's anti-aliasing (the FXAA setting is kept)"
                : !ClientSettings.FXAA ? "off in the game's settings"
                : edit != null && !edit.Fxaa ? "the game's FXAA runs (" + (sourceNote ?? "final could not be changed") + ")"
                : "the game's FXAA runs (the upscaler is not in use for this frame)";
            string s = "Final: FXAA " + fx + $"; {framesFxaa} frames without FXAA";
            s += $"\nFinal: overlays drawn at output size: {framesVignette} frames vignettes, {framesDefer} frames colour grade and glitch, "
               + $"{FinalOverlay.Drawn} drawn ({drawnByBlit} after the game's blit, {missed} missed), {FinalOverlay.Copies} window copies";
            if (framesVignette + framesDefer > 0)
                s += string.Format(System.Globalization.CultureInfo.InvariantCulture, "; last: frost {0:0.###}, damage {1:0.###} (side {2:0.##}), glitch {3:0.###}{4}",
                    lastValues.Frost, lastValues.Damage, lastValues.DamageSide, lastValues.Glitch, lastValues.DeferGrade ? ", grade deferred" : "");
            string prog = edit == null ? "not loaded since the feature was switched on (reload shaders)"
                : $"FXAA switch {(edit.Fxaa ? "in" : "no")}, grade split {(edit.Defer ? "in" : "no")}, vignettes {(edit.Vignettes ? "moved" : "left in final")}"
                  + (sourceNote != null ? " (" + sourceNote + ")" : "") + (editsUndone > 0 ? $", {editsUndone} edits undone" : "");
            s += "\nFinal: game's final program: " + prog + (overlayBroken ? "; overlay pass off: " + (FinalOverlay.Failure ?? "a hook failed") : "");
            s += $"\nFinal: screenshots: {bypassed} frames left to the game; rift: {(riftPatched ? $"given the picture on screen {riftSwaps} times" : riftTried ? "no VSSurvival rift renderer" : "not looked for yet")}";
            return s;
        }
    }
}
