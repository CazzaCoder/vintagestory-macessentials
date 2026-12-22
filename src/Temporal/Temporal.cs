using System;
using System.Globalization;
using System.Linq;
using System.Reflection;
using HarmonyLib;
using Vintagestory.API.Client;
using Vintagestory.API.Common;
using Vintagestory.Client;
using Vintagestory.Client.NoObf;

namespace MacDisplay.Temporal
{
    // This is the only temporal file that the shared Mac Essentials code calls, and the only one
    // that changes shared behaviour (settings, patch list, the ShaderRepair hook, the dialog rows, the .mefx command).
    //
    // Off by default. With Settings.TemporalUpscale off, nothing is patched and nothing is injected: Apply() only
    // remembers the Harmony instance and marks the methods the feature would patch as not inlinable (PrepareEarly,
    // which patches nothing and changes no behaviour). Turning it on in a session patches once; turning it off again
    // leaves the patches inert (every hook checks Temporal.Active), reloads the shaders without injection and rebuilds
    // the framebuffers without the motion target, so the game is back to its own rendering.
    public static class Temporal
    {
        static Harmony harmony;
        static bool patched;
        static int prepared = -1; // methods handed to DisableInlining at start (-1: PrepareEarly has not run)

        /// <summary>True while the feature is switched on and its patches are in place.</summary>
        /// <summary>The feature's patches are in (switched on at least once this session).</summary>
        public static bool Patched => patched;

        public static bool Active => Wanted && Final.Unavailable == null;

        /// <summary>Switched on, whether or not it can run (Final.Unavailable).</summary>
        internal static bool Wanted => patched && (abSide == 0 ? Core.S.TemporalUpscale : abSide == 2);

        /// <summary>The scale the upscaler renders at: the game's Resolution setting, or what dynamic resolution holds
        /// (DynamicRes.cs; the player's setting itself is never changed by it).</summary>
        public static float RenderScale => DynamicRes.EffectiveScale;

        // ------------------------------------------------------------ called from Patches.ApplyCore
        public static void Apply(Harmony h)
        {
            harmony = h;
            PrepareEarly(); // whatever the setting says: switching on later must still reach every patch
            if (Core.S.TemporalUpscale) EnsurePatched();
        }

        /// <summary>
        /// Marks every game method the feature patches as not inlinable, without patching it. A Harmony patch added
        /// after its callers were JIT-compiled with the target inlined is never reached (History measured 0 of 1000 calls
        /// for ShaderProgramBase.UniformMatrix). This runs once at game start, also with the feature off, so that
        /// switching it on in a running world works. It changes no behaviour; each such method costs one call where
        /// the JIT could otherwise have inlined it (History: no difference measurable, 21–24 ns a call either way).
        /// </summary>
        static void PrepareEarly()
        {
            if (prepared >= 0) return;
            prepared = 0;
            try
            {
                History.PrepareEarly(); // UniformMatrix (both overloads), UBO.Update, ShaderProgramBase.Use
                Frame.PrepareEarly();   // the nine frame-plumbing targets (set_Revealage2D is 14 bytes of IL)
                Final.PrepareEarly();   // Final: final composition, FXAA, screenshots
                var others = OtherPatchTargets();
                History.DisableInlining(others);
                prepared = PrepareTargetCount;
            }
            catch (Exception e) { Core.Log("Temporal: preparing for late patching failed: " + e.Message); }
        }

        /// <summary>Distinct game methods PrepareEarly hands over (every package's list and this file's), computed from
        /// the lists themselves; the feature-off check compares the count PrepareEarly reports with this.</summary>
        public static int PrepareTargetCount =>
            History.PatchTargets().Concat(Frame.PatchTargets()).Concat(Final.PatchTargets()).Concat(OtherPatchTargets())
                   .Where(m => m != null).Distinct().Count();

        /// <summary>Patch targets of Jitter, ShaderInject, History's CreateShaderProgram postfix and this
        /// file's own frame-start prefix, which their packages do not list themselves.</summary>
        static MethodBase[] OtherPatchTargets() => new MethodBase[]
        {
            AccessTools.Method(typeof(ClientMain), "MainRenderLoop"),
            AccessTools.Method(typeof(ClientMain), "Set3DProjection", new[] { typeof(float), typeof(float) }),
            AccessTools.Method(typeof(ClientMain), "TriggerRenderStage", new[] { typeof(EnumRenderStage), typeof(float) }),
            AccessTools.Method(typeof(ShaderProgramBase), "Use", Type.EmptyTypes),
            AccessTools.Method(typeof(ClientPlatformWindows), "CreateShaderProgram"),
            // DynamicRes: the two Resolution read sites (SetupDefaultFrameBuffers is in Frame's list too)
            AccessTools.Method(typeof(GuiScreenRunningGame), "RenderToPrimary", new[] { typeof(float) }),
        };

        static void EnsurePatched()
        {
            if (patched || harmony == null) return;
            patched = true;
            try
            {
                harmony.Patch(AccessTools.Method(typeof(ClientMain), "MainRenderLoop"),
                    prefix: new HarmonyMethod(typeof(Temporal), nameof(MainRenderLoopPrefix)) { priority = Priority.First });
            }
            catch (Exception e) { Core.Log("Temporal: frame hook failed: " + e.Message); }
            // one call per work package; each patches only its own patch points
            Try("Jitter", () => Jitter.Patch(harmony));
            Try("ShaderInject", () => ShaderInject.Patch(harmony));
            Try("History", () => History.Patch(harmony));
            Try("Instanced", () => Instanced.Patch(harmony));
            Try("Wind", () => Wind.Patch(harmony));
            Try("Prepare", () => Prepare.Patch(harmony));
            Try("Final", () => Final.Patch(harmony));
            Try("Frame", () => Frame.Patch(harmony));
            Try("DynamicRes", () => DynamicRes.Patch(harmony));
            ApplySettings();
            Core.Log($"Temporal upscaling: patches applied ({prepared} methods were prepared for it at start)");
        }

        /// <summary>Settings the packages read from their own statics (TaauBackend's sharpen strength).</summary>
        static void ApplySettings()
        {
            Try("Settings", () =>
            {
                TaauBackend.SharpnessAuto = Core.S.TemporalSharpnessAuto; // by render scale unless the player set one
                if (!Core.S.TemporalSharpnessAuto) TaauBackend.Sharpness = Math.Clamp(Core.S.TemporalSharpness, 0f, 1f);
            });
            Try("Tier", DynamicRes.ApplySavedTier);
            Try("Motion", () => Frame.DepthOnlyMotion = Core.S.TemporalDepthOnlyMotion); // before the shaders are (re)loaded
        }

        static void Try(string what, Action a)
        {
            try { a(); }
            catch (Exception e) { Core.Log($"Temporal: {what} patches failed: {e.Message}"); }
        }

        /// <summary>Switches the feature on or off now (dialog and .mefx). Rebuilds what depends on it.</summary>
        public static void SetEnabled(bool on, bool fromDialog = false)
        {
            if (abSide != 0) AbEnd("the feature was switched " + (on ? "on" : "off"));
            if (Core.S.TemporalUpscale == on && (!on || patched)) return;
            // switched on from the dialog at Resolution 100% with no dynamic resolution, the upscaler would only
            // smooth edges (slower than native): start at the preset (58% unless the player picked another)
            presetOnEnable = on && fromDialog && !Core.S.TemporalDynamic && ClientSettings.SSAA >= 0.999f;
            // The first switch-on from the dialog in a world measures the game's own picture for 1.5 s, switches on, then measures
            // the scales and tiers (DynamicRes). Results are shown; nothing is applied without the player.
            // no automatic measurement when switched on (it took 15 s of the player's game the first time);
            // "Measure this Mac" in Advanced still runs it, and debug builds' ".mefx firstrun" the old first switch-on.
#if DEBUG_AIDS
            if (on && fromDialog && firstRunTest && World.Api != null && !benchStarting && DynamicRes.MeasureNativeThenEnable(() => { benchStarting = false; SetEnabledNow(true); }))
            { benchStarting = true; firstRunTest = false; return; }
#endif
            SetEnabledNow(on);
        }

        static bool benchStarting, presetOnEnable;
#if DEBUG_AIDS
        static bool firstRunTest;
#endif

        static void SetEnabledNow(bool on)
        {
            if (Core.S.TemporalUpscale == on && (!on || patched)) return;
            if (!on) DynamicRes.OnFeatureOff(); // let go of a held scale before the framebuffers are rebuilt
            Core.S.TemporalUpscale = on;
            Core.S.Save(Core.DataPath);
            if (on) EnsurePatched();
            if (on && presetOnEnable)
            {
                presetOnEnable = false;
                string code = DynamicRes.PresetScale(Core.S.TemporalPreset) is float ps && ps < 0.999f ? Core.S.TemporalPreset : "58";
                if (DynamicRes.OwnsScale) { Core.S.TemporalPreset = code; Core.S.Save(Core.DataPath); } // held by the upscaler, Resolution untouched
                else ApplyPreset(code);
                World.Chat("Upscaling on at " + Math.Round((DynamicRes.OwnsScale ? DynamicRes.FixedScale : ClientSettings.SSAA) * 100) + "% render scale (Ctrl+F9 changes it).");
            }
            if (!on) { Upscaler.Shutdown(); Prepare.Dispose(); Try("FinalOverlay", FinalOverlay.Dispose); } // the patches stay but pass through (Active is false)
            RequestReset(on ? "switched on" : "switched off");
            ReloadForFeature(on ? "switched on" : "switched off");
        }

        /// <summary>Shaders and framebuffers follow the feature: CreateShaderProgram injects (or not), and the
        /// framebuffer setup attaches the motion target (or not). Needs a world (World.Api) for the shader reload.</summary>
        static void ReloadForFeature(string why)
        {
            pendingReload = World.Api == null;
            ShaderRepair.Reload(); // re-runs CreateShaderProgram, so the injection follows the setting
            (ScreenManager.Platform as ClientPlatformWindows)?.RebuildFrameBuffers(); // motion target follows too
            if (!pendingReload) Core.Log("Temporal upscaling: shaders reloaded and framebuffers rebuilt (" + why + ")");
        }

        static bool pendingReload;

        /// <summary>
        /// Called by World when a world has finished loading (LevelFinalize). The late start (no boot layer) patches
        /// while the world loads, after the game has already compiled its shaders: those carry no motion output, and
        /// ShaderRepair.Reload() could not run then (no World.Api yet). Frame then keeps the game's own blit. A reload
        /// now makes the feature engage without the player doing anything. Does nothing while the feature is off.
        /// </summary>
        public static void OnWorldReady()
        {
            if (abReloadOnWorld)
            {
                // a comparison was running when the last world closed: the shaders may still be the other side's
                abReloadOnWorld = false;
                if (!Active) { ReloadForFeature("comparison ended with the world"); pendingReload = false; return; }
                pendingReload = true;
            }
            if (!Active) { pendingReload = false; return; }
            DynamicRes.OnWorldReady();
            bool terrainInjected;
            try
            {
                var terrain = ShaderPrograms.Chunkopaque;
                terrainInjected = terrain != null && terrain.ProgramId != 0 && ShaderInject.FamilyOf(terrain.ProgramId) != Family.None;
            }
            catch { terrainInjected = false; }
            if (terrainInjected && !pendingReload) return;
            Core.Log("Temporal upscaling: the shaders were loaded before the feature was patched in; reloading them");
            RequestReset("late start");
            ReloadForFeature("late start");
        }

        /// <summary>Asks the upscaler to drop its history on the next frame (resize, teleport, settings...).
        /// Every reset is treated as a cut (Frame: there is no soft reset; with the immediate backend it costs nothing).</summary>
        public static void RequestReset(string reason)
        {
            FrameState.ResetPending = true;
            FrameState.ResetReason = reason;
            if (patched) DynamicRes.OnReset(reason);
        }

        // ------------------------------------------------------------ frame lifecycle
        static void MainRenderLoopPrefix()
        {
            if (Final.ReloadPending && World.Api != null)
            {
                Final.ReloadPending = false;
                if (!Active) { DynamicRes.OnFeatureOff(); Upscaler.Shutdown(); Prepare.Dispose(); Try("FinalOverlay", FinalOverlay.Dispose); }
                ReloadForFeature(Active ? "available again" : "unavailable");
            }
            if (!Active) return;
            try
            {
                Jitter.BeginFrame();    // Jitter: history snapshot, next jitter, Reset3DProjection
                History.BeginFrame();   // History
                Instanced.BeginFrame(); // Instanced
                DynamicRes.FrameStart(); // frame time for dynamic resolution and the benchmark
                DynamicRes.Tick();
            }
            catch (Exception e) { Core.Log("Temporal frame start: " + e.Message); }
        }

        /// <summary>Drops every package's history (called by Upscaler when it consumes a reset).</summary>
        public static void ResetHistories()
        {
            Jitter.Reset();
            History.Reset();
            Instanced.Reset();
        }

        // ------------------------------------------------------------ the ShaderRepair hook (CreateShaderProgram)
        /// <summary>Called by ShaderRepair.Prefix after ShaderTrim and before linking. Null when nothing changed.</summary>
        public static ShaderInject.Result BeforeLink(ShaderProgram program)
        {
            if (!Active) return null;
            try { return ShaderInject.Apply(program); }
            catch (Exception e) { Core.Log($"Temporal injection skipped for '{program?.PassName}': {e.Message}"); return null; }
        }

        /// <summary>The retry after a program with explicit motion (Dynamic) did not link: the static template only
        /// (camera motion from depth). Null when that does not apply or nothing changed.</summary>
        public static ShaderInject.Result BeforeLinkStatic(ShaderProgram program, ShaderInject.Result failed)
        {
            if (!Active || failed == null || (failed.Family != Family.Dynamic && failed.Family != Family.DynamicInstanced)) return null;
            try { return ShaderInject.ApplyStatic(program); }
            catch (Exception e) { Core.Log($"Temporal static retry skipped for '{program?.PassName}': {e.Message}"); return null; }
        }

        /// <summary>Called by ShaderRepair.Prefix after a successful link (uniform-block bindings and so on).</summary>
        public static void AfterLink(ShaderProgram program, ShaderInject.Result injected)
        {
            if (!Active || injected == null) return;
            try { ShaderInject.AfterLink(program, injected); }
            catch (Exception e) { Core.Log($"Temporal after-link failed for '{program?.PassName}': {e.Message}"); }
        }

        // ------------------------------------------------------------ the dialog (SettingsDialog calls these)
        public const string DialogLabel = "Upscaling";

        /// <summary>The help text under the switch. Says what replaces FXAA, and when the Resolution setting changes.</summary>
        public static string DialogHelp
        {
            get
            {
                string s = "Renders fewer pixels, then rebuilds a sharp picture from several frames. Its anti-aliasing replaces FXAA " +
                           "(your setting is kept); it sets the render size itself, and your Resolution setting comes back when it is off.";
                string lag = Core.S.TemporalUpscale ? Upscaler.LatencyNote : "";
                return string.IsNullOrEmpty(lag) ? s : s + " " + lag;
            }
        }

        /// <summary>The status line next to the switch: off, in use (sizes, backend), or why not (Frame, Frame).</summary>
        public static string DialogStatus()
        {
            try { string d = Active ? DynamicRes.Short() : ""; return Frame.Status() + (d.Length > 0 ? "; " + d : ""); }
            catch (Exception e) { return "Unavailable: " + e.Message; }
        }

        /// <summary>A preset the player picked: sets the game's own Resolution setting, as the Render resolution row does.
        /// This is the only place the feature changes a game setting, and only because the player asked for it.
        /// A fixed scale also turns dynamic resolution off: the player chose one scale.</summary>
        public static void ApplyPreset(string code)
        {
            float? scale = DynamicRes.PresetScale(code);
            if (scale == null) return;
            float before = DynamicRes.EffectiveScale; // the render scale in use before the pick
            Core.S.TemporalPreset = code;
            bool wasDynamic = Core.S.TemporalDynamic;
            Core.S.TemporalDynamic = false;
            Core.S.Save(Core.DataPath);
            if (wasDynamic) DynamicRes.OnFeatureOff(); // drop the held scale; the rebuild below uses the new setting
            if (!DynamicRes.OwnsScale) ClientSettings.SSAA = scale.Value; // only when the upscaler can't hold the size itself
            // the upscaler holds the scale itself and the picked one is the size already in use (the upscaler is
            // off, so the game renders at the player's Resolution, or the same scale was picked again): nothing to
            // rebuild. The next switch-on rebuilds at the new scale anyway (ReloadForFeature).
            if (DynamicRes.OwnsScale && Math.Abs(DynamicRes.EffectiveScale - before) < 0.0005f) return;
            (ScreenManager.Platform as ClientPlatformWindows)?.RebuildFrameBuffers();
            RequestReset("preset " + code);
        }

        /// <summary>Index into DynamicRes.Presets of the player's Resolution setting, or -1.</summary>
        public static int PresetIndex() => DynamicRes.PresetIndexFor(DynamicRes.OwnsScale ? DynamicRes.FixedScale : ClientSettings.SSAA);

        /// <summary>The dialog's "Dynamic" choice: dynamic resolution on (the Resolution setting is left as it is).</summary>
        public static void SetDynamic(bool on)
        {
            Core.S.TemporalDynamic = on;
            Core.S.Save(Core.DataPath);
            if (patched) DynamicRes.Reconfigure();
        }

        public static void SetDynamicLimits(int targetFps, float floor, float ceiling)
        {
            if (targetFps != int.MinValue) Core.S.TemporalDynTarget = targetFps;
            if (floor > 0) Core.S.TemporalDynFloor = floor;
            if (ceiling > 0) Core.S.TemporalDynCeiling = ceiling;
            Core.S.Save(Core.DataPath);
            if (patched) DynamicRes.Reconfigure();
        }

        /// <summary>The dialog's "Faster motion tracking" switch (motion from depth only): saved, and applied
        /// now (a shader reload and a rebuild while the feature is on).</summary>
        public static void SetDepthOnlyMotion(bool on)
        {
            Core.S.TemporalDepthOnlyMotion = on;
            Core.S.Save(Core.DataPath);
            if (patched) ShaderInject.SetDepthOnly(on);
        }

        static bool SetTierNoSave(string name) => DynamicRes.SetTier(name);

        public static void SetTier(string name)
        {
            Core.S.TemporalTier = name;
            Core.S.Save(Core.DataPath);
            if (patched) DynamicRes.SetTier(name);
        }

        /// <summary>The sharpen slider (0..100). Saved, and handed to the upscaler at once.</summary>
        public static void SetSharpness(int percent)
        {
            Core.S.TemporalSharpness = Math.Clamp(percent, 0, 100) / 100f;
            Core.S.TemporalSharpnessAuto = false; // the player's own value from now on
            Core.S.Save(Core.DataPath);
            if (patched) ApplySettings();
        }

        /// <summary>The dialog's "Automatic sharpening" switch. Saved.</summary>
        public static void SetSharpnessAuto(bool on)
        {
            Core.S.TemporalSharpnessAuto = on;
            Core.S.Save(Core.DataPath);
            if (patched) ApplySettings();
        }

        // ------------------------------------------------------------ A/B comparison (.mefx ab, the dialog's button)
        // the hotkeys stay registered but are not advertised: vanilla's DevTool "tickprofiler" is also Ctrl+F10 and
        // comes first in HotkeyManager's ordered list, which stops at the first match with a handler, so ours never runs.
        // Ctrl+Shift+F10 (the label) does reach its handler. A free default (Ctrl+F5, Ctrl+F7, Ctrl+F11) would fix it.
        // A = native: the feature off and the render scale 100%. B = the upscaler as the player set it up (their
        // Resolution setting or dynamic resolution, their tier); with the feature off, B uses the last preset picked
        // (50% if none). Neither side writes a setting: the feature switch is read through abSide (Active), and the
        // scale is held through DynamicRes.Ssaa() (AbScale), so the player's Resolution setting, the feature switch
        // and settings.json are exactly as they were when the comparison ends, whenever and however it ends.
        // A flip is the feature's own switch-on/off path: the shaders are reloaded with or without the motion output
        // (that is what makes A the true native picture and cost) and the framebuffers rebuilt; the history is reset.
        static int abSide;                 // 0 no comparison, 1 = A native, 2 = B upscaler
        static float abBScale;             // B's held scale, 0 = the player's own (Resolution setting / dynamic)
        static bool abLabelHidden, abReloadOnWorld;
        static double abLastFlipMs, abMaxFlipMs;
        static int abFlips;
        static AbLabel abHud;
        static ICoreClientAPI abApi;
        internal static readonly double[] AbFps = new double[3];   // last average per side (index 1, 2)
        public const string AbHotkey = "macessentials-ab", AbLabelHotkey = "macessentials-ablabel";

        public static bool Comparing => abSide != 0;

        /// <summary>The scale the comparison holds (0 = none): A 100%, B the preset when the feature is off.</summary>
        internal static float AbScale => abSide == 1 ? 1f : abSide == 2 ? abBScale : 0f;

        static void RegisterAb(ICoreClientAPI api)
        {
            abApi = api;
            try
            {
#if DEBUG_AIDS // the A/B keys are a test aid (Ctrl+F10 is also the game's Tick Profiler); release builds keep only ".mefx ab"
                api.Input.RegisterHotKey(AbHotkey, "Mac Essentials: compare the upscaler with native (A/B)", GlKeys.F10, HotkeyType.GUIOrOtherControls, ctrlPressed: true);
                api.Input.SetHotKeyHandler(AbHotkey, _ => { World.Api?.Event.EnqueueMainThreadTask(() => Core.Log("A/B: " + AbToggle()), "mefx-ab"); return true; });
                api.Input.RegisterHotKey(AbLabelHotkey, "Mac Essentials: hide/show the A/B label", GlKeys.F10, HotkeyType.GUIOrOtherControls, ctrlPressed: true, shiftPressed: true);
                api.Input.SetHotKeyHandler(AbLabelHotkey, _ => { abLabelHidden = !abLabelHidden; Core.Log("A/B label " + (abLabelHidden ? "hidden" : "shown") + " (key)"); return true; });
#endif
                api.Event.LeaveWorld += () =>
                {
                    if (abSide == 0) return;
                    bool shown = Active;
                    abSide = 0;
                    abReloadOnWorld = shown != Active; // the next world's OnWorldReady puts the shaders right
                    try { abHud?.TryClose(); } catch { }
                    abHud = null;
                    Core.Log("A/B comparison ended (the world closed); nothing was changed");
                };
            }
            catch (Exception e) { Core.Log("A/B comparison keys not registered: " + e.Message); }
        }

        /// <summary>The key as the player has bound it, for the dialog and chat.</summary>
        public static string AbKeyText(string code = AbHotkey)
        {
            try { return World.Api?.Input.HotKeys[code]?.CurrentMapping?.ToString() ?? "Ctrl+F10"; } catch { return "Ctrl+F10"; }
        }

        /// <summary>The hotkey: starts the comparison on the other side from what is on screen now, then flips.</summary>
        public static string AbToggle()
        {
            if (World.Api == null) return "Compare in a world";
            if (abSide == 0) return AbFlip(Active && Engaged() ? 1 : 2);
            return AbFlip(abSide == 1 ? 2 : 1);
        }

        static bool Engaged() => FrameState.Engaged || FrameState.MotionTex != 0;

        static string AbFlip(int side)
        {
            if (World.Api == null) return "Compare in a world";
            if (side == abSide) return AbStats();
            bool wasActive = Active;
            float scaleBefore = DynamicRes.EffectiveScale;
            if (abSide == 0)
            {
                float own = ClientSettings.SSAA;
                abBScale = !Core.S.TemporalUpscale && (own >= 0.999f || DynamicRes.OwnsScale) ? DynamicRes.FixedScale : 0f; // B is the upscaler's own scale
                if (abBScale >= 0.999f) abBScale = 0.5f; // the "native" preset with the feature off would compare native with native
                AbFps[1] = AbFps[2] = 0;
            }
            long t0 = System.Diagnostics.Stopwatch.GetTimestamp();
            abSide = side;
            if (side == 2 && !patched) EnsurePatched();
            bool nowActive = Active;
            AbApply(wasActive, nowActive, scaleBefore, "a/b " + (side == 1 ? "A" : "B"));
            abLastFlipMs = (System.Diagnostics.Stopwatch.GetTimestamp() - t0) * 1000.0 / System.Diagnostics.Stopwatch.Frequency;
            abMaxFlipMs = Math.Max(abMaxFlipMs, abLastFlipMs);
            abFlips++;
            EnsureAbHud();
            abHud?.Flipped();
            string r = $"A/B: showing {SideName(side)} (flip took {abLastFlipMs:0} ms). .mefx ab flips, .mefx ab label hides this label, .mefx ab off ends."; // the key isn't advertised (vanilla's tick profiler owns Ctrl+F10)
            Core.Log(r);
            return r;
        }

        /// <summary>Makes the frame follow Active and the held scale: the feature's own switch path.</summary>
        static void AbApply(bool wasActive, bool nowActive, float scaleBefore, string why)
        {
            if (wasActive && !nowActive) { DynamicRes.AbortBench("a comparison started"); Upscaler.Shutdown(); Prepare.Dispose(); Try("FinalOverlay", FinalOverlay.Dispose); }
            RequestReset(why);
            if (wasActive != nowActive) ReloadForFeature(why); // shaders with or without motion, framebuffers rebuilt
            else if (Math.Abs(DynamicRes.EffectiveScale - scaleBefore) > 0.0005f) (ScreenManager.Platform as ClientPlatformWindows)?.RebuildFrameBuffers();
        }

        public static string AbEnd(string why)
        {
            if (abSide == 0) return "No comparison running";
            bool wasActive = Active;
            float scaleBefore = DynamicRes.EffectiveScale;
            abSide = 0; abBScale = 0;
            AbApply(wasActive, Active, scaleBefore, "a/b ended");
            try { abHud?.TryClose(); } catch { }
            abHud = null;
            string r = $"A/B comparison ended ({why}); everything is as before. Last: A {AbFps[1]:0.0} fps, B {AbFps[2]:0.0} fps; {abFlips} flips, the last took {abLastFlipMs:0} ms, the slowest {abMaxFlipMs:0} ms";
            Core.Log(r);
            return r;
        }

        internal static string SideName(int side)
        {
            if (side == 1) return "A: native 100%";
            float sc = DynamicRes.EffectiveScale;
            string tier = DynamicRes.CurrentTier;
            return $"B: upscaler {sc * 100:0}%" + (DynamicRes.DynamicOn ? " (dynamic)" : "") + (tier != null ? ", " + tier : "") +
                   (Frame.DepthOnlyMotion ? ", depth-only motion" : "");
        }

        static string AbStats() => abSide == 0 ? "No comparison running" :
            $"A/B: showing {SideName(abSide)}; A {AbFps[1]:0.0} fps, B {AbFps[2]:0.0} fps (each the last 2 s shown); {abFlips} flips, last {abLastFlipMs:0} ms, slowest {abMaxFlipMs:0} ms";

        static void EnsureAbHud()
        {
            if (abHud != null || abApi == null) return;
            try { abHud = new AbLabel(abApi); abHud.TryOpen(); }
            catch (Exception e) { Core.Log("A/B label not shown: " + e.Message); abHud = null; }
        }

        /// <summary>The on-screen label: the side shown and the frame rate of each side, from the game's own GUI.
        /// It times frames itself (OnRenderGUI runs every frame on both sides); the first 0.5 s after a flip are
        /// not counted, then the average of the last 2 s is shown.</summary>
        sealed class AbLabel : HudElement
        {
            readonly System.Collections.Generic.Queue<(double t, double ms)> win = new System.Collections.Generic.Queue<(double, double)>();
            readonly System.Diagnostics.Stopwatch sw = System.Diagnostics.Stopwatch.StartNew();
            double last, sinceFlip, lastText;
            public AbLabel(ICoreClientAPI capi) : base(capi) { Compose(); }
            public override string ToggleKeyCombinationCode => null;
            public override bool Focusable => false;
            public override double DrawOrder => 0.9;

            void Compose()
            {
                var bounds = ElementBounds.Fixed(EnumDialogArea.LeftTop, 12, 80, 460, 34);
                var text = ElementBounds.Fixed(8, 6, 444, 24);
                var bg = ElementBounds.Fill.WithFixedPadding(0);
                SingleComposer = capi.Gui.CreateCompo("mefx-ab-label", bounds)
                    .AddGameOverlay(bg)
                    .AddDynamicText(SideName(abSide), CairoFont.WhiteSmallText(), text, "t")
                    .Compose();
            }

            public void Flipped() { win.Clear(); sinceFlip = 0; lastText = -1; }

            public override void OnRenderGUI(float deltaTime)
            {
                double now = sw.Elapsed.TotalMilliseconds, ms = last == 0 ? 0 : now - last;
                last = now;
                if (ms > 0 && ms < 500)
                {
                    sinceFlip += ms;
                    if (sinceFlip > 500) { win.Enqueue((now, ms)); while (win.Count > 0 && now - win.Peek().t > 2000) win.Dequeue(); }
                }
                if (win.Count > 10 && abSide != 0)
                {
                    double sum = 0; foreach (var x in win) sum += x.ms;
                    AbFps[abSide] = 1000.0 * win.Count / sum;
                }
                if (now - lastText > 250 || lastText < 0)
                {
                    lastText = now;
                    string a = AbFps[1] > 0 ? $"{AbFps[1]:0}" : "-", b = AbFps[2] > 0 ? $"{AbFps[2]:0}" : "-";
                    SingleComposer?.GetDynamicText("t")?.SetNewText($"{SideName(abSide)}    A {a} fps · B {b} fps");
                }
                if (abLabelHidden) return; // timing goes on; nothing drawn
                base.OnRenderGUI(deltaTime);
            }
        }

        // ------------------------------------------------------------ .mefx
        // the description players see in .help is plain; the full list is for testers (debug builds).
        const string Usage =
#if DEBUG_AIDS
            "Mac Essentials upscaling (TEST BUILD): on | off | stats | shaders | reset | scale <0.25-1> | lag 1|2 | backend auto|taau|metalfx|bilinear | " +
            "jitter on|off|freeze|flipx|flipy|flipxy|noflip | lodbias <value>|auto | debug off|motion|reactive|depth|source|error [gain] | taau [<name> <value>|default] | taau reset | " +
            "history stream|skipbones on|off | standin lag 0|1|2 | standin linear|direct on|off | " +
            "dyn [on|off|target <fps>|display|floor|ceiling <s>|hold <s>|set <name> <v>] | bench [apply] | tier [<name>] | ab [a|b|off|label|stats] | cost ...";
#else
            "Mac Essentials upscaling: .mefx on, off or stats. The settings are in Ctrl+F9.";
#endif

        public static void RegisterCommands(ICoreClientAPI api)
        {
            RegisterAb(api);
            var p = api.ChatCommands.Parsers;
            api.ChatCommands.Create("mefx")
                .WithDescription(Usage)
                .WithArgs(p.OptionalWord("sub"), p.OptionalAll("rest"))
                .HandleWith(args =>
                {
                    string sub = (args[0] as string ?? "stats").ToLowerInvariant();
                    string rest = (args[1] as string ?? "").Trim().ToLowerInvariant();
                    try { return TextCommandResult.Success(World.Vtml(Command(sub, rest))); } // usage texts have <scale> etc.
                    catch (Exception e) { return TextCommandResult.Error(World.Vtml(e.Message)); }
                });
        }

#if DEBUG_AIDS
        /// <summary>Test builds: the debug script's "mefx &lt;sub&gt; &lt;rest&gt;" step. Runs the command as typed in chat
        /// and writes the answer to the log, one "MEFX" line per line of it.</summary>
        public static void ScriptStep(string arg)
        {
            string[] a = (arg ?? "").Trim().Split(' ', 2);
            string sub = a[0].Length > 0 ? a[0].ToLowerInvariant() : "stats";
            string rest = a.Length > 1 ? a[1].Trim().ToLowerInvariant() : "";
            string answer;
            try { answer = Command(sub, rest); }
            catch (Exception e) { answer = "ERROR " + e.Message; }
            foreach (var line in (answer ?? "").Split('\n')) Core.Log($"MEFX {sub} {rest}: {line}");
        }
#endif

        static bool OnOff(string s, out bool v)
        {
            v = s == "on" || s == "1" || s == "true";
            return v || s == "off" || s == "0" || s == "false";
        }

        static string Command(string sub, string rest)
        {
            var c = CultureInfo.InvariantCulture;
            string[] w = rest.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            switch (sub)
            {
                case "on": SetEnabled(true); return "Upscaling on. " + DialogStatus();
#if DEBUG_AIDS
                case "firstrun": // TEST: the dialog's first switch-on (native measured, then on, then the benchmark)
                    Core.S.TemporalBenchDone = false;
                    firstRunTest = true;
                    SetEnabled(true, fromDialog: true);
                    return "First switch-on as from the dialog";
#endif
                case "off": SetEnabled(false); return "Upscaling off.";
                case "scale":
                    if (!float.TryParse(rest, NumberStyles.Float, c, out float s) || s < 0.25f || s > 1f)
                        return "Usage: .mefx scale <0.25-1> (the upscaler's render scale)";
                    {
                        var pi = DynamicRes.PresetIndexFor(s);
                        ApplyPreset(pi >= 0 ? DynamicRes.Presets[pi].Code : s.ToString("0.####", c)); // the upscaler's scale; Resolution untouched
                    }
                    return $"Upscaler render scale {s * 100:0}%" + (DynamicRes.OwnsScale ? " (your Resolution setting is unchanged)" : " (Resolution setting)");
                case "backend":
                    {
                        string want = w.Length > 0 ? w[0] : "";
#if !DEBUG_AIDS
                        if (want == "bilinear") return "The bilinear stand-in is in test builds only";
#endif
                        if (want == "") return "Backend: " + (Upscaler.Backend?.Name ?? "none") + (Upscaler.Forced != null ? " (forced " + Upscaler.Forced + ")" : " (automatic)") +
                                               ". Usage: .mefx backend auto|" + Upscaler.BackendCodes;
                        if (!Upscaler.Force(want)) return "Unknown backend '" + want + "'. Usage: .mefx backend auto|" + Upscaler.BackendCodes;
                        Core.S.TemporalBackend = Upscaler.Forced ?? "auto";
                        Core.S.Save(Core.DataPath);
                        RequestReset("backend " + Core.S.TemporalBackend);
                        Frame.Rebuild();
                        return "Backend: " + Core.S.TemporalBackend + ". " + DialogStatus();
                    }
                case "jitter":
                    switch (rest)
                    {
#if DEBUG_AIDS
                        case "flipx": Jitter.DebugFlip(true, false); return "Jitter sign flipped in x (TEST: the upscaler is still told +x)";
                        case "flipy": Jitter.DebugFlip(false, true); return "Jitter sign flipped in y (TEST: the upscaler is still told +y)";
                        case "flipxy": Jitter.DebugFlip(true, true); return "Jitter sign flipped in x and y (TEST)";
                        case "noflip": Jitter.DebugFlip(false, false); return "Jitter sign as the contract says";
#endif
                        case "off": Jitter.Mode = JitterMode.Off; break;
                        case "freeze": Jitter.Mode = JitterMode.Freeze; break;
                        case "on": Jitter.Mode = JitterMode.On; break;
                        default: return "Usage: .mefx jitter on|off|freeze" +
#if DEBUG_AIDS
                                        "|flipx|flipy|flipxy|noflip" +
#endif
                                        " (now " + Jitter.Mode + ")";
                    }
                    return "Jitter " + Jitter.Mode;
                case "lodbias":
                    if (rest == "auto" || rest == "") { Jitter.LodBiasOverride = float.NaN; return "LOD bias: automatic, log2(render/output width) - 0.5"; }
                    if (!float.TryParse(rest, NumberStyles.Float, c, out float lb) || lb < -4f || lb > 4f) return "Usage: .mefx lodbias <-4..4>|auto";
                    Jitter.LodBiasOverride = lb;
                    return string.Format(c, "LOD bias {0:0.###} while an accumulating upscaler is engaged", lb);
#if DEBUG_AIDS // debug views, the stand-in backend and the bone-history switches are test aids
                case "debug":
                    {
                        if (w.Length == 0 || !Enum.TryParse(w[0], true, out DebugView v)) return "Usage: .mefx debug off|motion|reactive|depth|source|error [gain]";
                        if (w.Length > 1)
                        {
                            if (!float.TryParse(w[1], NumberStyles.Float, c, out float gain) || !(gain > 0f)) return "Usage: .mefx debug motion <gain> (gain > 0; 0.125 = full brightness at 8 px per frame)";
                            Prepare.MotionGain = gain;
                        }
                        Prepare.Debug = v;
                        return "Debug view: " + v + (Prepare.Stats() is string ps ? "\n" + ps : "");
                    }
#endif
                case "shaders": return ShaderInject.Report();
                case "dyn": return DynamicRes.Command(w);
                case "ab":
                    if (w.Length > 0 && w[0] == "off") return abSide == 0 ? "No comparison running" : AbEnd("command");
                    if (w.Length > 0 && w[0] == "label") { abLabelHidden = !abLabelHidden; return "Comparison label " + (abLabelHidden ? "hidden" : "shown"); }
                    if (w.Length > 0 && (w[0] == "a" || w[0] == "b")) return AbFlip(w[0] == "a" ? 1 : 2);
                    if (w.Length > 0 && w[0] == "stats") return AbStats();
                    return AbToggle();
                case "bench":
                    if (w.Length > 0 && w[0] == "apply") return DynamicRes.ApplyRecommendation();
                    if (w.Length > 0 && w[0] == "show") return DynamicRes.LastReport?.Text() ?? "No measurement yet";
                    if (!Active) return "Switch the feature on first (.mefx on)";
                    return DynamicRes.StartBench();
                case "tier":
                    {
                        var names = DynamicRes.TierNames;
                        if (names == null) return "Upscaler tiers: this build has one tier (TAAU2's tiers are not in it)";
                        if (w.Length == 0) return "Upscaler tier: " + (DynamicRes.CurrentTier ?? "?") + ". Usage: .mefx tier " + string.Join("|", names);
                        if (!names.Contains(w[0])) return "Unknown tier. Usage: .mefx tier " + string.Join("|", names);
                        SetTier(w[0]);
                        return "Upscaler tier: " + DynamicRes.CurrentTier;
                    }
                case "reset": RequestReset("command"); return "History reset requested";
                case "lag":
                    if (rest != "1" && rest != "2") return "Usage: .mefx lag 1|2 (frames a pipelined backend's image trails; the default temporal upscaler has none)";
                    Core.S.TemporalLag = rest == "1" ? 1 : 2;
                    Core.S.Save(Core.DataPath);
                    (ScreenManager.Platform as ClientPlatformWindows)?.RebuildFrameBuffers();
                    RequestReset("lag");
                    return "Lag " + Core.S.TemporalLag + (Upscaler.Lag == 0 ? " (the backend in use has no lag; this applies to pipelined backends)" : "");
                case "taau":
                    {
                        if (w.Length == 0) return TaauBackend.Params();
                        if (w[0] == "reset") { TaauBackend.ResetParams(); TaauBackend.SharpnessAuto = Core.S.TemporalSharpnessAuto; return "TAAU tunables back to the tuned defaults"; }
                        if (w[0] == "sharpness" && w.Length > 1 && (w[1] == "auto" || w[1] == "default"))
                        {
                            TaauBackend.SharpnessAuto = true;
                            return "TAAU sharpness: automatic, by render scale (0.65 at 50%, 0.62 at 62%, 0.50 at 75%; not saved)";
                        }
                        if (w.Length < 2) return "Usage: .mefx taau <" + TaauBackend.ParamNames + "> <value>|default, or .mefx taau reset";
                        if (w[0] == "tier" && !float.TryParse(w[1], NumberStyles.Float, c, out _))
                            return DynamicRes.TierNames != null && DynamicRes.TierNames.Contains(w[1]) ? (SetTierNoSave(w[1]) ? "TAAU tier " + DynamicRes.CurrentTier + " (from the next frame; not saved)" : "Tier not set")
                                                                     : "Unknown tier. Names: " + string.Join("|", DynamicRes.TierNames ?? new string[0]);
                        float val;
                        if (w[1] == "default") val = float.NaN;
                        else if (!float.TryParse(w[1], NumberStyles.Float, c, out val) || !float.IsFinite(val)) return "Not a number: " + w[1];
                        if (!TaauBackend.SetParam(w[0], val)) return "Unknown tunable '" + w[0] + "'. Names: " + TaauBackend.ParamNames;
                        if (w[0] == "sharpness") TaauBackend.SharpnessAuto = false; // a value of the player's own for this session
                        TaauBackend.TryGetParam(w[0], out float now);
                        return string.Format(c, "TAAU {0} = {1:0.###} (from the next frame; not saved)", w[0], now);
                    }
#if DEBUG_AIDS
                case "history":
                    {
                        if (w.Length < 2 || !OnOff(w[1], out bool v)) return $"Usage: .mefx history stream|skipbones on|off (now stream {History.StreamBones}, skipbones {History.SkipUnchangedBones})";
                        if (w[0] == "stream") History.StreamBones = v;
                        else if (w[0] == "skipbones") History.SkipUnchangedBones = v;
                        else return "Usage: .mefx history stream|skipbones on|off";
                        return $"History: stream {History.StreamBones}, skipbones {History.SkipUnchangedBones} (from the next frame)";
                    }
                case "standin":
                    {
                        if (w.Length < 2) return $"Usage: .mefx standin lag 0|1|2 | linear on|off | direct on|off (now lag {BilinearBackend.EmulateLag}, linear {BilinearBackend.Linear}, direct {BilinearBackend.Direct}); select it with .mefx backend bilinear";
                        if (w[0] == "lag" && int.TryParse(w[1], out int sl)) BilinearBackend.EmulateLag = sl;
                        else if (w[0] == "linear" && OnOff(w[1], out bool li)) BilinearBackend.Linear = li;
                        else if (w[0] == "direct" && OnOff(w[1], out bool di)) BilinearBackend.Direct = di;
                        else return "Usage: .mefx standin lag 0|1|2 | linear on|off | direct on|off";
                        RequestReset("stand-in settings");
                        Frame.Rebuild(); // the stand-in reads these at Configure
                        return $"Stand-in: lag {BilinearBackend.EmulateLag}, linear {BilinearBackend.Linear}, direct {BilinearBackend.Direct}";
                    }
#endif
#if DEBUG_AIDS
                // cost switches (test builds only: "fxaa" writes the game's FXAA setting)
                case "cost":
                    {
                        if (w.Length == 0) return CostSwitch.State();
                        if (w[0] == "depthonly" && w.Length > 1 && OnOff(w[1], out bool dOnly))
                        {
                            ShaderInject.SetDepthOnly(dOnly); // test aid, not saved; the setting is TemporalDepthOnlyMotion (dialog)
                            return "Motion from depth only: " + (dOnly ? "on" : "off");
                        }
                        if (w[0] == "fxaa" && w.Length > 1 && OnOff(w[1], out bool fx))
                        {
                            // test aid for the cost table only: the game's own FXAA setting, then a shader reload
                            ClientSettings.FXAA = fx; ShaderRepair.Reload(); RequestReset("cost switch");
                            return "Game FXAA setting " + (fx ? "on" : "off") + " (TEST)";
                        }
                        if (w[0] == "c4fmt" && w.Length > 1)
                        {
                            if (!MotionTarget.C4FormatOf(w[1], out _, out _, out _)) return "Usage: .mefx cost c4fmt rgba16f|rg16f|r32f|rgba8|rg8|r8";
                            CostSwitch.C4Format = w[1]; RequestReset("cost switch"); Frame.Rebuild(); return CostSwitch.State();
                        }
                        if (w.Length < 2 || !OnOff(w[1], out bool partOn) || !CostSwitch.Set(w[0], partOn, out bool rebuildFb))
                            return "Usage: .mefx cost <" + CostSwitch.Names + "> on|off (off takes the part out of the frame; test aid)";
                        if (rebuildFb) { RequestReset("cost switch"); Frame.Rebuild(); }
                        if (w[0] == "staticwrite") { RequestReset("cost switch"); ShaderRepair.Reload(); }
                        return CostSwitch.State();
                    }
#endif
                case "stats":
                default:
                    if (abSide != 0) return AbStats() + "\n" + (Active ? "" : "Temporal: off for side A");
                    string head = "Temporal: " + DialogStatus() + (prepared >= 0 ? $" ({prepared} methods prepared at start{(patched ? ", patched" : ", nothing patched")})" : "");
                    if (!Active) return head; // off: no package is asked anything (nothing of theirs has run)
                    return string.Join("\n", new[]
                    {
                        head,
                        NativeLine(),
                        FxaaLine(),
                        SafeStats(DynamicRes.Stats),
                        Upscaler.Stats(), SafeStats(TaauBackend.Stats), Frame.Stats(), Prepare.Stats(), Jitter.Stats(), ShaderInject.Stats(), History.Stats(),
                        Instanced.Stats(), Wind.Stats(), Final.Stats(),
                    }.Where(x => !string.IsNullOrEmpty(x)));
            }
        }

        /// <summary>Until Final (Final.cs) is in, the game's FXAA still runs on the render-size picture while the
        /// upscaler is on. Said here so a test run is not judged against the dialog's promise by mistake.</summary>
        static string FxaaLine()
        {
            if (Final.FxaaReplaced) return "FXAA: replaced by the upscaler's anti-aliasing (your FXAA setting is kept)";
            return ClientSettings.FXAA ? "FXAA: the game's FXAA runs this frame (the upscaler is not engaged, or a screenshot is being taken)" : null;
        }

        static string SafeStats(Func<string> f)
        {
            try { return f(); } catch (Exception e) { return "stats failed: " + e.Message; }
        }

        /// <summary>The native MetalFX library only matters when that backend is chosen; the default backend is GLSL.</summary>
        static string NativeLine()
        {
            if (Upscaler.Backend is MetalFxBackend || Upscaler.Forced == "metalfx" || Native.Available)
                return "Native: " + (Native.Available ? "loaded" : Native.Reason);
            return null;
        }
    }
}
