using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.Linq;
using System.Reflection;
using System.Reflection.Emit;
using System.Runtime.InteropServices;
using System.Threading;
using HarmonyLib;
using Vintagestory.API.Client;
using Vintagestory.Client;
using Vintagestory.Client.NoObf;

namespace MacDisplay.Temporal
{
    // Dynamic resolution, the scale presets and upscaler tiers the dialog offers, the self-benchmark, and
    // what the Mac is (chip, display). Temporal.cs calls in; nothing here runs while the feature is off.
    //
    // How the render scale is varied without touching the player's Resolution setting
    // ------------------------------------------------------------------------------------
    // The game reads its Resolution setting (ClientSettings.SSAA) in exactly two places that size the 3D picture
    // (1.22.7): SetupDefaultFrameBuffers IL_0062 (stored in ClientPlatformWindows.ssaaLevel, which every
    // other pass reads: LoadFrameBuffer's viewports, RenderPostprocessingEffects, RenderFinalComposition), and
    // GuiScreenRunningGame.RenderToPrimary IL_000c (the frame's first viewport). Both calls are routed through
    // DynamicRes.Ssaa(), which returns the player's setting unless dynamic resolution (or the benchmark) holds a
    // scale. A change rebuilds the framebuffers through the game's own RebuildFrameBuffers, so every pass, shader
    // and mod sees an ordinary framebuffer set of the new size: no pass needs a sub-rectangle correction.
    //   Why not a sub-rectangle of ceiling-size framebuffers: the game's post passes sample whole textures (SSAO,
    //   its blur, bloom, godrays, final composition, the blit), LoadFrameBuffer mixes fb.Width and window*ssaaLevel
    //   viewports, and mods draw into Primary with their own viewports. Every one of those would need its UVs and
    //   viewport corrected, in game code, for every mod. A rebuild costs one frame and the
    //   controller changes at most about once a second, so that is the route taken. The option of keeping a few
    //   framebuffer sets built and switching between them is written up as a request (Frame.cs owns the setup hook).
    // Mega screenshots set SSAA above 1 and are passed through untouched (the player's own value is returned).
    public static class DynamicRes
    {
        // ------------------------------------------------------------ presets (the dialog's "Render scale" row)
        /// <summary>Fixed scales the player can pick. Picking one sets the game's Resolution setting (and turns
        /// dynamic resolution off); that is the only time the feature writes a game setting.</summary>
        public static readonly (string Code, string Name, float Scale, string Says)[] Presets =
        {
            ("native", "Native (anti-aliasing only)", 1f, "full resolution, edge smoothing only: costs about 3.7 ms a frame, so it is slower than plain native"),
            ("75", "75%", 0.75f, "about 56% of the pixels: close to native, a modest speed-up"),
            ("67", "67%", 2f / 3f, "about 44% of the pixels: slightly softer, faster"),
            ("62", "62%", 0.62f, "about 38% of the pixels: softer, faster"), // Balanced (0.11.0)
            ("58", "58%", 0.58f, "about 34% of the pixels: softer, faster still"),
            ("50", "50%", 0.5f, "a quarter of the pixels: the fastest, the softest"),
        };

        /// <summary>Preset code for a scale, also for the codes saved by earlier builds.</summary>
        public static float? PresetScale(string code)
        {
            switch (code)
            {
                case "quality": return 2f / 3f;
                case "balanced": return 0.58f;
                case "performance": return 0.5f;
            }
            foreach (var p in Presets) if (p.Code == code) return p.Scale;
            // a scale saved by .mefx scale (not one of the presets), e.g. "0.6"
            if (float.TryParse(code, NumberStyles.Float, CultureInfo.InvariantCulture, out float f) && f >= 0.25f && f <= 1f) return f;
            return null;
        }

        /// <summary>The upscaler's own render scale (the Render scale row's choice). While upscaling is on
        /// the game renders at this through the two rerouted read sites; the player's Resolution setting is left as it is
        /// and comes back when upscaling is switched off.</summary>
        public static float FixedScale => PresetScale(Core.S.TemporalPreset) ?? 0.58f;

        /// <summary>The upscaler holds the render size itself (needs both read sites). Otherwise (game code changed) a
        /// preset falls back to setting the Resolution setting, as before 0.11.0.</summary>
        public static bool OwnsScale => !patchedSites || sitesFound >= 2; // before patching: assumed (checked when patched)

        public static int PresetIndexFor(float scale)
        {
            for (int i = 0; i < Presets.Length; i++) if (Math.Abs(Presets[i].Scale - scale) < 0.01f) return i;
            return -1;
        }

        // ------------------------------------------------------------ the scale override
        static float holdScale;            // 0 = the player's Resolution setting
        static readonly Stopwatch clock = Stopwatch.StartNew();
        static long lastStart;
        static double lastRebuildMs, maxRebuildMs, sumRebuildMs;
        static int rebuilds;

        /// <summary>The scale the game renders at: what dynamic resolution or the benchmark holds, else the player's
        /// Resolution setting. Called by the game's code in place of ClientSettings.SSAA (two call sites).</summary>
        public static float Ssaa()
        {
            float own = ClientSettings.SSAA;
            float ab = Temporal.AbScale; // the A/B comparison: A 100%, B a preset while the feature is off
            if (ab > 0f && own <= 1f) return ab;
            if (own > 1f || !Temporal.Active) return own; // mega screenshot (SSAA > 1) or off
            if (holdScale > 0f) return holdScale;           // dynamic resolution, the benchmark
            return OwnsScale ? FixedScale : own;            // the upscaler's fixed scale; the player's setting untouched
        }

        /// <summary>The scale in use for the 3D picture.</summary>
        public static float EffectiveScale => Ssaa();

        public static bool Holding => holdScale > 0f && Temporal.Active;

        static bool patchedSites;
        static int sitesFound;

        public static void Patch(Harmony h)
        {
            if (patchedSites) return;
            patchedSites = true;
            var tr = new HarmonyMethod(typeof(DynamicRes), nameof(Transpiler));
            foreach (var m in PatchTargets())
            {
                if (m == null) { Core.Log("Dynamic resolution: a scale read site was not found; dynamic resolution is unavailable"); continue; }
                h.Patch(m, transpiler: tr);
            }
            h.Patch(AccessTools.Method(typeof(ClientMain), "MainRenderLoop"), postfix: new HarmonyMethod(typeof(DynamicRes), nameof(FrameEnd)));
        }

        /// <summary>The two methods whose SSAA read is rerouted (also prepared at start by Temporal.PrepareEarly).</summary>
        public static MethodBase[] PatchTargets() => new MethodBase[]
        {
            AccessTools.Method(typeof(ClientPlatformWindows), "SetupDefaultFrameBuffers", Type.EmptyTypes),
            AccessTools.Method(typeof(GuiScreenRunningGame), "RenderToPrimary", new[] { typeof(float) }),
        };

        /// <summary>True when both read sites were rerouted, so a held scale reaches the picture.</summary>
        public static bool Available => sitesFound >= 2;

        static IEnumerable<CodeInstruction> Transpiler(IEnumerable<CodeInstruction> instructions, MethodBase original)
        {
            var get = AccessTools.PropertyGetter(typeof(ClientSettings), nameof(ClientSettings.SSAA));
            var mine = AccessTools.Method(typeof(DynamicRes), nameof(Ssaa));
            int n = 0;
            foreach (var c in instructions)
            {
                if ((c.opcode == OpCodes.Call || c.opcode == OpCodes.Callvirt) && c.operand is MethodInfo mi && mi == get)
                {
                    n++;
                    yield return new CodeInstruction(OpCodes.Call, mine).MoveLabelsFrom(c).MoveBlocksFrom(c);
                }
                else yield return c;
            }
            if (n == 1) sitesFound++;
            else Core.Log($"Dynamic resolution: {original?.Name} reads the Resolution setting {n} times (expected 1)");
        }

        /// <summary>Holds a scale (0 = back to the player's setting) and rebuilds the framebuffers if the size changes.</summary>
        static void Hold(float s, string why)
        {
            float before = EffectiveScale;
            holdScale = s;
            if (Math.Abs(EffectiveScale - before) < 0.0005f) return;
            var p = ScreenManager.Platform as ClientPlatformWindows;
            if (p == null) return;
            ownChangeFrame = frames; // the rebuild asks for a reset ("framebuffers"): ours, see OnReset
            long t0 = Stopwatch.GetTimestamp();
            p.RebuildFrameBuffers(); // the game's own path: SetupDefaultFrameBuffers (reads Ssaa()), then the old set is deleted
            lastRebuildMs = (Stopwatch.GetTimestamp() - t0) * 1000.0 / Stopwatch.Frequency;
            maxRebuildMs = Math.Max(maxRebuildMs, lastRebuildMs);
            sumRebuildMs += lastRebuildMs; rebuilds++;
            if (Verbose) Core.Log($"Dynamic resolution: {before * 100:0.#}% -> {EffectiveScale * 100:0.#}% ({why}), rebuild {lastRebuildMs:0.0} ms");
        }

        public static bool Verbose;
        static bool manualHold; // .mefx dyn hold: kept until dynamic resolution is switched on or the hold is 0

        // ------------------------------------------------------------ the controller
        static readonly DynController ctl = new DynController();
        static bool configured;
        static long frames, ownChangeFrame = -100;
        static readonly List<(double t, float s)> trace = new List<(double, float)>(); // scale changes, for stats

        /// <summary>Player's dynamic settings, or the Mac's defaults where the player never chose.</summary>
        /// <summary>Auto aims at the display's refresh rate (Display.RefreshHz) unless the player picked a
        /// target in Advanced. Never below the Performance preset's scale (50%).</summary>
        public static double TargetFps => Core.S.TemporalDynTarget > 0 ? Core.S.TemporalDynTarget : MacInfo.RefreshHz;
        public const float AutoFloorMin = 0.5f;
        public static float Floor => Math.Max(AutoFloorMin, Core.S.TemporalDynFloor > 0 ? Core.S.TemporalDynFloor : MacInfo.DefaultFloor);
        public static float Ceiling => Core.S.TemporalDynCeiling > 0 ? Core.S.TemporalDynCeiling : MacInfo.DefaultCeiling;

        /// <summary>UX (06): Auto's highest upscaled scale. Measured break-even (upscaled frame time = native frame time):
        /// about 87% on Metal (native 11.0 ms; 50% 6.79, 67% 8.42 ms, fixed part 4.7 + 8.4 ms x scale^2) and about 89% on
        /// Apple's GL (native 19.2 ms; 50% 10.3, 75% 15.4 ms, fixed part 6.2 + 16.3 ms x scale^2).
        /// 85%, the ladder rung below both. Above it Auto renders native with the upscaler stepped aside.</summary>
        public const float AutoCap = 0.85f;
        /// <summary>UX (06): the native step can be turned off for a session (.mefx dyn native off) to compare.</summary>
        public static bool NativeSwitch = true;

        /// <summary>UX (06): Auto is at native: the frame is the game's own (no jitter, the game's FXAA, the game's blit);
        /// Final.BypassThisFrame reads this. Never while the benchmark or the A/B comparison holds a scale.</summary>
        public static bool NativeNow => DynamicOn && Temporal.Active && bench == null && !Temporal.Comparing && ctl.AtNative && holdScale >= 0.999f;

        public static bool DynamicOn => Core.S.TemporalDynamic && Available && failedThisSession == null;
        /// <summary>Dynamic resolution stopped after an error this session (the saved choice is kept).</summary>
        static string failedThisSession;

        /// <summary>Settings changed (dialog, .mefx): re-read target and limits.</summary>
        public static void Reconfigure()
        {
            float start = Holding ? holdScale : Math.Clamp(OwnsScale ? FixedScale : ClientSettings.SSAA, 0.4f, 1f);
            if (DynamicOn) manualHold = false;
            ctl.NativeAbove = Core.S.TemporalDynamic && NativeSwitch ? AutoCap : 0f; // UX (06): Auto goes from AutoCap straight to native
            ctl.Configure(TargetFps, Floor, Ceiling, start);
            configured = true;
            if (DynamicOn && bench == null) Hold(ctl.Scale, "dynamic resolution settings");
            else if (!DynamicOn && bench == null) Hold(0f, "dynamic resolution off");
        }

        /// <summary>A history reset was asked for (Temporal.RequestReset). Our own rebuild asks for one too ("framebuffers").</summary>
        public static void OnReset(string reason)
        {
            if (frames - ownChangeFrame <= 2 && reason == "framebuffers") return; // ours; the controller already waits
            ctl.Cut();
            bench?.Cut(reason);
        }

        /// <summary>Stops a running benchmark (the A/B comparison is starting), putting back what it changed.</summary>
        public static void AbortBench(string why) { bench?.Abort(why); startAfter = null; }

        /// <summary>The feature was switched off: let go of any held scale before the framebuffers are rebuilt.</summary>
        public static void OnFeatureOff()
        {
            if (bench != null) { bench.Abort("the feature was switched off", restore: false); }
            holdScale = 0f;
        }

        /// <summary>A world finished loading: a benchmark from the last world is over; the controller starts afresh.</summary>
        public static void OnWorldReady()
        {
            bench?.Abort("a new world was loaded");
            ctl.Cut();
            if (DynamicOn && !configured) Reconfigure();
        }

        // Frame start (Temporal's MainRenderLoop prefix): time since the previous frame start.
        public static void FrameStart()
        {
            long t = Stopwatch.GetTimestamp();
            double ms = lastStart == 0 ? 0 : (t - lastStart) * 1000.0 / Stopwatch.Frequency;
            lastStart = t;
            frames++;
            lastMs = ms;
            lastCounted = ms > 0 && Countable(out lastSkip);
            if (Record && ms > 0)
            {
                rec.Append(ms.ToString("0.00", CultureInfo.InvariantCulture)).Append(lastCounted ? " " : "x ");
                if (++recN >= 60) { Core.Log("DYNREC " + rec); rec.Clear(); recN = 0; }
            }
        }

        /// <summary>Test aid (.mefx dyn record on): every frame's duration goes to the log, 60 to a "DYNREC" line
        /// ("x" after a frame that was not counted), for the offline harness to replay.</summary>
        public static bool Record;
        static readonly System.Text.StringBuilder rec = new System.Text.StringBuilder();
        static int recN;

        static double lastMs;
        static bool lastCounted;
        static string lastSkip = "";

        /// <summary>Whether the last frame says something about the scene's cost: a world frame through the upscaler,
        /// no dialog over it, not paused.</summary>
        static bool Countable(out string why)
        {
            why = "";
            var api = World.Api;
            if (api == null) { why = "no world"; return false; }
            if (!FrameState.Engaged && !NativeNow) { why = "upscaler not engaged"; return false; } // UX (06): at native the frames still count
            // Focus is not a condition: the game renders the same frames behind another window (the scripted
            // scores run that way: 90.6 fps unfocused). The benchmark stops on losing focus instead (alt-tab).
            try
            {
                if (api.IsGamePaused) { why = "paused"; return false; }
                foreach (var g in api.Gui.OpenedGuis) if (g != null && g.DialogType == EnumDialogType.Dialog && g.IsOpened()) { why = "a dialog is open"; return false; }
            }
            catch { }
            return true;
        }

        // Frame end (MainRenderLoop postfix): feed the frame to the benchmark or the controller and apply a change
        // between frames, so the next frame starts with the new framebuffers and its jitter is for the new size.
        static void FrameEnd()
        {
            if (!Temporal.Active || Temporal.AbScale > 0f) return;
            try
            {
                if (bench != null) { bench.Frame(lastMs, lastCounted, lastSkip); return; }
                if (!DynamicOn) { if (holdScale > 0f && !manualHold) Hold(0f, "dynamic resolution off"); return; }
                if (!configured) Reconfigure();
                if (!lastCounted) return;
                if (ctl.Feed(lastMs))
                {
                    Hold(ctl.Scale, ctl.LastWhy);
                    trace.Add((clock.Elapsed.TotalSeconds, ctl.Scale));
                    if (trace.Count > 64) trace.RemoveAt(0);
                }
                else if (Math.Abs(holdScale - ctl.Scale) > 0.0005f) Hold(ctl.Scale, "dynamic resolution");
            }
            catch (Exception e) { Core.Log("Dynamic resolution stopped for this session (your setting is unchanged): " + e.Message); failedThisSession = e.Message; holdScale = 0f; }
        }

        public static string Stats()
        {
            var c = CultureInfo.InvariantCulture;
            string mode = bench != null ? "benchmark running (" + bench.Phase + ")" : DynamicOn ? "on" : Core.S.TemporalDynamic ? "on but unavailable (the scale read sites were not found)" : "off";
            string s = $"Dynamic resolution: {mode}; render scale {EffectiveScale * 100:0.#}%" +
                       (Holding ? " (held" : OwnsScale && Temporal.Active ? " (the upscaler's fixed scale" : " (your Resolution setting") +
                       (OwnsScale && Temporal.Active ? "; your Resolution setting " + (ClientSettings.SSAA * 100).ToString("0.#", c) + "% is unchanged)" : ")");
            if (DynamicOn) s += "\n  " + ctl.Describe();
            if (rebuilds > 0) s += string.Format(c, "\n  framebuffer rebuilds {0}, last {1:0.0} ms, average {2:0.0} ms, worst {3:0.0} ms", rebuilds, lastRebuildMs, sumRebuildMs / rebuilds, maxRebuildMs);
            if (trace.Count > 0) s += "\n  changes: " + string.Join(", ", trace.Skip(Math.Max(0, trace.Count - 12)).Select(x => string.Format(c, "{0:0.0}s {1:0}%", x.t, x.s * 100)));
            if (!string.IsNullOrEmpty(lastSkip) && !lastCounted) s += "\n  frames not counted now: " + lastSkip;
            s += "\n  " + MacInfo.Describe();
            return s;
        }

        /// <summary>For the dialog status line: "dynamic 62%" or "".</summary>
        public static string Short() => bench != null ? "measuring" : DynamicOn ? (NativeNow ? $"Auto: native, target {TargetFps:0} fps" : $"Auto: {EffectiveScale * 100:0}%, target {TargetFps:0} fps") : "";

        // ------------------------------------------------------------ .mefx dyn
        public static string Command(string[] w)
        {
            var c = CultureInfo.InvariantCulture;
            if (w.Length == 0) return Stats();
            switch (w[0])
            {
                case "on":
                case "off":
                    Core.S.TemporalDynamic = w[0] == "on";
                    Core.S.Save(Core.DataPath);
                    Reconfigure();
                    return Stats();
                case "native": // UX (06): Auto's native step on/off for this session (to compare)
                    NativeSwitch = !(w.Length > 1 && w[1] == "off");
                    Reconfigure();
                    return "Auto's native step " + (NativeSwitch ? "on (above " + AutoCap * 100 + "% Auto renders native)" : "off for this session (every rung used)") + ". " + Short();
                case "target":
                    if (w.Length < 2) return "Usage: .mefx dyn target <fps>|display";
                    if (w[1] == "display") Core.S.TemporalDynTarget = 0;
                    else if (w[1] == "default") Core.S.TemporalDynTarget = -1;
                    else if (int.TryParse(w[1], out int fps) && fps >= 15 && fps <= 500) Core.S.TemporalDynTarget = fps;
                    else return "Usage: .mefx dyn target <15-500>|display";
                    Core.S.Save(Core.DataPath); Reconfigure();
                    return $"Target {TargetFps:0} fps. " + Short();
                case "floor":
                case "ceiling":
                    if (w.Length < 2 || !float.TryParse(w[1], NumberStyles.Float, c, out float v) || v < 0.4f || v > 1f) return "Usage: .mefx dyn floor|ceiling <0.4-1>";
                    if (w[0] == "floor") Core.S.TemporalDynFloor = v; else Core.S.TemporalDynCeiling = v;
                    Core.S.Save(Core.DataPath); Reconfigure();
                    return ctl.Describe();
                case "record":
                    Record = w.Length < 2 || w[1] == "on";
                    return "Frame-time recording " + (Record ? "on (DYNREC lines in the log)" : "off");
                case "verbose":
                    Verbose = w.Length < 2 || w[1] == "on";
                    return "Dynamic resolution log lines " + (Verbose ? "on" : "off");
                case "hold": // test aid: hold a scale without the controller (dynamic off)
                    {
                        if (w.Length < 2 || !float.TryParse(w[1], NumberStyles.Float, c, out float hs) || hs < 0f || hs > 1f) return "Usage: .mefx dyn hold <0.4-1>|0";
                        Core.S.TemporalDynamic = false;
                        manualHold = hs > 0f;
                        Hold(hs, "held by command");
                        return $"Holding {EffectiveScale * 100:0.#}% (rebuild {lastRebuildMs:0.0} ms)";
                    }
                case "set":
                    {
                        if (w.Length < 3 || !double.TryParse(w[2], NumberStyles.Float, c, out double pv)) return "Usage: .mefx dyn set <" + ParamNames + "> <value>";
                        var f = typeof(DynController).GetField(w[1], BindingFlags.Public | BindingFlags.Instance | BindingFlags.IgnoreCase);
                        if (f == null) return "Unknown: " + w[1] + ". Names: " + ParamNames;
                        f.SetValue(ctl, Convert.ChangeType(pv, f.FieldType, c));
                        return $"{f.Name} = {f.GetValue(ctl)}";
                    }
                default:
                    return "Usage: .mefx dyn [on|off|target <fps>|display|floor <s>|ceiling <s>|hold <s>|verbose on|off|set <name> <value>]";
            }
        }

        static string ParamNames => string.Join("|", typeof(DynController).GetFields(BindingFlags.Public | BindingFlags.Instance).Where(f => f.FieldType == typeof(double) || f.FieldType == typeof(int)).Select(f => f.Name));

        // ------------------------------------------------------------ upscaler tiers
        // The tiers (TaauBackend.Tier, TierNames "full|balanced|light", TierHelp()), looked up by name so this
        // file also builds against a TaauBackend without them (then there is one tier, and the dialog says so).
        static PropertyInfo TierProp => typeof(TaauBackend).GetProperty("Tier", BindingFlags.Public | BindingFlags.Static);

        public static string[] TierNames
        {
            get
            {
                try
                {
                    object v = typeof(TaauBackend).GetField("TierNames", BindingFlags.Public | BindingFlags.Static)?.GetValue(null)
                               ?? typeof(TaauBackend).GetProperty("TierNames", BindingFlags.Public | BindingFlags.Static)?.GetValue(null);
                    if (v is string[] a && a.Length > 0 && TierProp != null) return a;
                    if (v is string j && j.Length > 0 && TierProp != null) return j.Split('|', StringSplitOptions.RemoveEmptyEntries); // "full|balanced|light"
                }
                catch { }
                return null; // one tier in this build
            }
        }

        public static bool TiersAvailable => TierNames != null;

        public static string CurrentTier
        {
            get
            {
                try { var v = TierProp?.GetValue(null); return v?.ToString(); } catch { return null; }
            }
        }

        /// <summary>Sets the upscaler's tier (by name). False if this build has no tiers or the name is unknown.</summary>
        public static bool SetTier(string name)
        {
            var names = TierNames;
            if (names == null || name == null || !names.Contains(name)) return false;
            try
            {
                var p = TierProp;
                if (p.PropertyType == typeof(string)) p.SetValue(null, name);
                else if (p.PropertyType == typeof(int)) p.SetValue(null, Array.IndexOf(names, name));
                else if (p.PropertyType.IsEnum) p.SetValue(null, Enum.Parse(p.PropertyType, name, true));
                else return false;
                return true;
            }
            catch (Exception e) { Core.Log("Upscaler tier not set: " + e.Message); return false; }
        }

        /// <summary>The saved tier, put in place when the feature is patched in (Temporal.ApplySettings).</summary>
        public static void ApplySavedTier()
        {
            if (!string.IsNullOrEmpty(Core.S.TemporalTier) && Core.S.TemporalTier != "auto") SetTier(Core.S.TemporalTier);
        }

        public static string TierSays(string name)
        {
            switch (name)
            {
                case "full": case "quality": return "sharpest, steadiest";
                case "balanced": return "a little faster, very slightly softer";
                case "light": case "fast": case "performance": return "fastest, softer while moving";
                default: return "";
            }
        }

        // ------------------------------------------------------------ the self-benchmark
        static Bench bench;
        public static bool BenchRunning => bench != null;
        public static BenchReport LastReport { get; private set; }

        /// <summary>Starts the benchmark in the current scene. withNativeOff: the feature was just switched on for the
        /// first time, and the frames before it are the game's own native picture (measured first, see Temporal).</summary>
        public static string StartBench(BenchResult? nativeOff = null)
        {
            if (bench != null) return "A measurement is already running";
            if (!Available) return "Dynamic resolution is unavailable in this game version; nothing measured";
            if (World.Api == null) return "Measure in a world";
            bench = new Bench(nativeOff);
            World.CloseDialog(); // the dialog would be in the picture and cost GPU time
            World.Chat("Measuring this Mac for about 12 seconds. Stand still and look at a typical view; opening a menu or switching apps stops it.");
            return "Measuring for about 12 s";
        }

        public static string ApplyRecommendation()
        {
            var r = LastReport;
            if (r == null || r.Pick < 0) return "Nothing to apply";
            var p = r.Results[r.Pick];
            if (p.Tier != null) { SetTier(p.Tier); Core.S.TemporalTier = p.Tier; }
            if (r.SuggestDynamic)
            {
                Core.S.TemporalDynamic = true;
                Core.S.TemporalDynTarget = (int)Math.Round(r.TargetFps);
                Core.S.Save(Core.DataPath);
                Reconfigure();
                r.Applied = true;
                return $"Dynamic resolution on, holding {r.TargetFps:0} fps";
            }
            Core.S.Save(Core.DataPath);
            int pi = PresetIndexFor(p.Scale);
            r.Applied = true;
            if (pi >= 0) { Temporal.ApplyPreset(Presets[pi].Code); return "Applied " + p.Label; }
            return "Applied";
        }

        public sealed class BenchReport
        {
            public List<BenchResult> Results = new List<BenchResult>();
            public int Pick = -1;
            public string Why = "";
            public double TargetFps;
            public bool SuggestDynamic, Applied;
            public DateTime When = DateTime.Now;

            public string Text()
            {
                var c = CultureInfo.InvariantCulture;
                var sb = new System.Text.StringBuilder();
                sb.Append(string.Format(c, "Measured {0:HH:mm} (target {1:0} fps): ", When, TargetFps));
                sb.Append(string.Join(", ", Results.Select(x => string.Format(c, "{0} {1:0} fps", x.Label, x.Fps))));
                if (Pick >= 0)
                {
                    var p = Results[Pick];
                    sb.Append(SuggestDynamic && p.Fps < TargetFps * 1.10
                        ? string.Format(c, ". Nothing measured holds {0:0} fps with room to spare here; the fastest is {1} at {2:0} fps. Recommended: Auto upscaling, which goes as low as its lowest scale", TargetFps, p.Label, p.Fps)
                        : SuggestDynamic
                        ? string.Format(c, ". Recommended: Auto upscaling, holding {0:0} fps (the best fixed choice is {1} at {2:0} fps, and a sharper scale nearly holds it)", TargetFps, p.Label, p.Fps)
                        : string.Format(c, ". Recommended: {0} at {1:0} fps ({2})", p.Label, p.Fps, Why));
                }
                return sb.ToString();
            }
        }

        /// <summary>
        /// Runs through the scales (and tiers) for about 12 s. Each phase: hold the scale, wait 0.5 s for the new
        /// framebuffers and the history to settle, then count 1.2 s of frames. A frame that is not countable (menu,
        /// alt-tab, a dialog, paused) stops the whole run and puts everything back; a cut (teleport) repeats the
        /// phase once. Whatever happens, the scale and tier in use before are restored.
        /// </summary>
        sealed class Bench
        {
            readonly List<(string label, float scale, string tier)> phases = new List<(string, float, string)>();
            readonly List<double> ms = new List<double>();
            readonly BenchResult? nativeOff;
            readonly float heldBefore;
            readonly string tierBefore;
            readonly BenchReport report = new BenchReport();
            int index = -1, retries;
            double phaseElapsed, total;
            bool settling;
            const double SettleMs = 500, MeasureMs = 1200, TimeoutMs = 30000;

            public string Phase => index >= 0 && index < phases.Count ? phases[index].label : "starting";

            public Bench(BenchResult? nativeOff)
            {
                this.nativeOff = nativeOff;
                heldBefore = holdScale;
                tierBefore = CurrentTier;
                string def = TiersAvailable ? (CurrentTier ?? TierNames[0]) : null;
                foreach (var p in Presets) phases.Add((p.Name, p.Scale, def));
                if (TiersAvailable)
                    foreach (var t in TierNames) if (t != def) phases.Add(("50% " + t, 0.5f, t));
                Next();
            }

            void Next()
            {
                index++;
                retries = 0;
                if (index >= phases.Count) { Finish(); return; }
                StartPhase();
            }

            void StartPhase()
            {
                var p = phases[index];
                if (p.tier != null) SetTier(p.tier);
                Hold(p.scale, "benchmark " + p.label);
                ms.Clear();
                phaseElapsed = 0;
                settling = true;
            }

            public void Cut(string reason)
            {
                if (reason == "framebuffers") return;
                if (++retries > 1) { Abort("the view was cut (" + reason + ") twice"); return; }
                ms.Clear(); phaseElapsed = 0; settling = true;
            }

            readonly bool focusedAtStart = ScreenManager.Platform?.IsFocused ?? true;

            public void Frame(double frameMs, bool counted, string skip)
            {
                if (!(frameMs > 0)) return;
                if (focusedAtStart && !(ScreenManager.Platform?.IsFocused ?? true)) { Abort("the game lost focus"); return; }
                total += frameMs;
                if (total > TimeoutMs) { Abort("it took longer than 30 s"); return; }
                if (!counted)
                {
                    // the upscaler is briefly not engaged right after a rebuild; anything else stops the run
                    if (skip == "upscaler not engaged" && settling) return;
                    if (total < 800 && settling) return; // the chat or dialog that started it is still closing
                    Abort(skip);
                    return;
                }
                phaseElapsed += frameMs;
                if (settling) { if (phaseElapsed >= SettleMs) { settling = false; phaseElapsed = 0; } return; }
                ms.Add(frameMs);
                if (phaseElapsed < MeasureMs) return;
                var p = phases[index];
                report.Results.Add(Summarise(p.label, p.scale, p.tier, ms));
                Next();
            }

            void Finish()
            {
                Restore();
                if (nativeOff.HasValue) report.Results.Insert(0, nativeOff.Value);
                report.TargetFps = TargetFps;
                // estimate the other tiers at every scale from their difference at 50% (the tier changes the
                // upscaler's own work, which does not depend on the render scale)
                var est = new List<BenchResult>(report.Results);
                var base50 = report.Results.FirstOrDefault(r => r.Scale == 0.5f && r.Label == "50%");
                foreach (var t in report.Results.Where(r => r.Label.StartsWith("50% ") && r.Frames > 0).ToList())
                {
                    double delta = 1000.0 / t.Fps - 1000.0 / base50.Fps;
                    foreach (var r in report.Results.Where(r => r.Scale > 0.5f && r.Tier != t.Tier && !r.Label.StartsWith("50% ")))
                        est.Add(new BenchResult { Label = r.Label + " " + t.Tier + " (estimated)", Scale = r.Scale, Tier = t.Tier, Fps = 1000.0 / (1000.0 / r.Fps + delta), Frames = r.Frames });
                }
                int pick = BenchPick.Recommend(est, report.TargetFps, TierNames, out string why);
                if (pick >= 0)
                {
                    var chosen = est[pick];
                    int at = report.Results.FindIndex(r => r.Label == chosen.Label);
                    if (at < 0) { report.Results.Add(chosen); at = report.Results.Count - 1; }
                    report.Pick = at;
                    // nothing holds the target at a fixed scale, or the target lies between two scales: dynamic
                    // resolution uses the room between them
                    report.SuggestDynamic = chosen.Fps < report.TargetFps * 1.10 || chosen.Scale < 1f && est.Any(r => r.Scale > chosen.Scale && r.Fps >= report.TargetFps * 0.95);
                }
                report.Why = why;
                LastReport = report;
                bench = null;
                Core.S.TemporalBenchDone = true;
                Core.S.Save(Core.DataPath);
                Core.Log("Temporal benchmark: " + report.Text());
                World.Chat(report.Text() + ". Nothing was changed; Apply is in Ctrl+F9 (Performance tab, Show advanced, Upscaling).");
                World.OpenDialog();
            }

            void Restore()
            {
                if (tierBefore != null) SetTier(tierBefore);
                Hold(DynamicOn ? ctl.Scale : heldBefore, "benchmark finished");
                ctl.Cut();
            }

            public void Abort(string why, bool restore = true)
            {
                if (restore) Restore(); else if (tierBefore != null) SetTier(tierBefore);
                bench = null;
                Core.Log("Temporal benchmark stopped: " + why + "; everything is as it was");
                World.Chat("Measurement stopped (" + why + "). Nothing was changed; you can run it again from Ctrl+F9.");
            }
        }

        internal static BenchResult Summarise(string label, float scale, string tier, List<double> ms)
        {
            if (ms.Count == 0) return new BenchResult { Label = label, Scale = scale, Tier = tier };
            double sum = ms.Sum();
            var s = ms.OrderBy(x => x).ToList();
            return new BenchResult { Label = label, Scale = scale, Tier = tier, Fps = 1000.0 * ms.Count / sum, P99Ms = s[Math.Min(s.Count - 1, (int)(0.99 * s.Count))], Frames = ms.Count };
        }

        // ------------------------------------------------------------ the frames before the first switch-on
        /// <summary>
        /// The first time the feature is switched on in a world, the game's own picture at the player's settings is
        /// measured for 1.5 s first (with a plain renderer the API offers, registered only for those 1.5 s; nothing
        /// is patched), then the feature is switched on and the benchmark runs. Returns false if that can't start.
        /// </summary>
        public static bool MeasureNativeThenEnable(Action enable)
        {
            var api = World.Api;
            if (api == null || bench != null) return false;
            var probe = new NativeProbe(enable);
            api.Event.RegisterRenderer(probe, EnumRenderStage.Done, "macessentials-bench");
            World.CloseDialog();
            World.Chat("Measuring this Mac before and after (about 15 s). Stand still; opening a menu or switching apps stops it.");
            return true;
        }

        sealed class NativeProbe : IRenderer
        {
            readonly Action enable;
            readonly List<double> ms = new List<double>();
            long last;
            double elapsed;
            bool done, first = true, focusedAtStart;
            public NativeProbe(Action enable) { this.enable = enable; }
            public double RenderOrder => 1.0;
            public int RenderRange => 0;
            public void Dispose() { }

            public void OnRenderFrame(float deltaTime, EnumRenderStage stage)
            {
                if (done) return;
                long t = Stopwatch.GetTimestamp();
                double d = last == 0 ? 0 : (t - last) * 1000.0 / Stopwatch.Frequency;
                last = t;
                if (d <= 0) return;
                var api = World.Api;
                bool focus = ScreenManager.Platform?.IsFocused ?? true;
                if (first) { focusedAtStart = focus; first = false; }
                bool ok = api != null && (focus || !focusedAtStart) && !api.IsGamePaused &&
                          !api.Gui.OpenedGuis.Any(g => g != null && g.DialogType == EnumDialogType.Dialog && g.IsOpened());
                if (!ok) { Stop(false); return; }
                elapsed += d;
                if (elapsed < 300) return; // the dialog closing
                ms.Add(d);
                if (elapsed < 1800) return;
                Stop(true);
            }

            void Stop(bool measured)
            {
                done = true;
                try { World.Api?.Event.UnregisterRenderer(this, EnumRenderStage.Done); } catch { }
                enable(); // the player asked for the feature: switch it on whatever happened here
                if (!measured) { World.Chat("Measurement stopped (a menu, a dialog or another app came in front). Upscaling is on; you can measure from Ctrl+F9."); return; }
                var r = Summarise("Native, upscaling off", 0f, null, ms);
                startAfter = r;
                startAfterFrames = 40; // let the shader reload and the first frames pass
            }
        }

        static BenchResult? startAfter;
        static int startAfterFrames;

        /// <summary>Called every frame while the feature is on (Temporal's prefix): starts a benchmark queued by the
        /// native probe once the switched-on feature has settled.</summary>
        public static void Tick()
        {
            if (startAfter == null) return;
            if (--startAfterFrames > 0) return;
            var r = startAfter; startAfter = null;
            if (Temporal.Active) StartBench(r);
        }
    }

    // ------------------------------------------------------------ what this Mac is
    /// <summary>The chip and display, read once. Used for defaults and the frame-rate targets offered.</summary>
    public static class MacInfo
    {
        static bool read;
        static string chip = "?";
        static int pCores, eCores, gpuCores;
        static long memBytes;

        [DllImport("libc", EntryPoint = "sysctlbyname")]
        static extern int sysctlbyname(string name, byte[] oldp, ref IntPtr oldlenp, IntPtr newp, IntPtr newlen);

        static byte[] Sysctl(string name)
        {
            try
            {
                IntPtr len = IntPtr.Zero;
                if (sysctlbyname(name, null, ref len, IntPtr.Zero, IntPtr.Zero) != 0 || len == IntPtr.Zero) return null;
                var buf = new byte[(int)len];
                if (sysctlbyname(name, buf, ref len, IntPtr.Zero, IntPtr.Zero) != 0) return null;
                return buf;
            }
            catch { return null; }
        }

        static long SysctlLong(string name)
        {
            var b = Sysctl(name);
            if (b == null) return 0;
            return b.Length >= 8 ? BitConverter.ToInt64(b, 0) : b.Length >= 4 ? BitConverter.ToInt32(b, 0) : 0;
        }

        static readonly object readLock = new object();

        static void Read()
        {
            if (Volatile.Read(ref read)) return;
            lock (readLock) // Prefetch may be reading on its own thread; wait for it rather than read twice
            {
                if (read) return;
                var b = Sysctl("machdep.cpu.brand_string");
                if (b != null) chip = System.Text.Encoding.UTF8.GetString(b).TrimEnd('\0');
                pCores = (int)SysctlLong("hw.perflevel0.physicalcpu");
                eCores = (int)SysctlLong("hw.perflevel1.physicalcpu");
                memBytes = SysctlLong("hw.memsize");
                gpuCores = GpuCores();
                Volatile.Write(ref read, true);
            }
        }

        /// <summary>Reads the chip (sysctl, and ioreg for the GPU core count: a process start, the Process and
        /// Regex code's first use) on a background thread when a world loads, so the first use on the main thread
        /// (dynamic resolution's defaults, its status text) finds it done. Measured: that first use was a 295 ms frame on
        /// Apple's GL. Same values, read once, as before.</summary>
        public static void Prefetch()
        {
            if (Volatile.Read(ref read)) return;
            try { new System.Threading.Thread(() => { try { Read(); } catch { } }) { IsBackground = true, Name = "Mac Essentials chip info" }.Start(); }
            catch { }
        }

        // gpu-core-count of the AGX accelerator in the IORegistry (Apple silicon only)
        static int GpuCores()
        {
            try
            {
                var psi = new ProcessStartInfo("/usr/sbin/ioreg", "-rc AGXAccelerator -d1") { RedirectStandardOutput = true, UseShellExecute = false, CreateNoWindow = true };
                using var p = Process.Start(psi);
                string o = p.StandardOutput.ReadToEnd();
                p.WaitForExit(2000);
                var m = System.Text.RegularExpressions.Regex.Match(o, "\"gpu-core-count\"\\s*=\\s*(\\d+)");
                return m.Success ? int.Parse(m.Groups[1].Value) : 0;
            }
            catch { return 0; }
        }

        static IntPtr Screen => Objc.Send(Core.NSWindow, "screen") is IntPtr s && s != IntPtr.Zero ? s : Objc.Send(Objc.Class("NSScreen"), "mainScreen");

        /// <summary>The display's highest refresh rate (Hz); 60 when it can't be read.</summary>
        public static int RefreshHz => Display.RefreshHz; // one accessor for the whole mod (polled by Core.Tick)

        /// <summary>The display changes its refresh rate with the content (ProMotion, or adaptive sync on an external display).</summary>
        public static bool AdaptiveRefresh
        {
            get
            {
                try
                {
                    var s = Screen;
                    if (!Objc.Responds(s, "minimumRefreshInterval")) return false;
                    double mn = Objc.Double(s, "minimumRefreshInterval"), mx = Objc.Double(s, "maximumRefreshInterval");
                    return mn > 0 && mx > mn * 1.5;
                }
                catch { return false; }
            }
        }

        public static (int w, int h) NativePixels
        {
            get
            {
                try { var f = Objc.Rect(Screen, "frame"); double k = Objc.Double(Screen, "backingScaleFactor"); return ((int)(f.W * k), (int)(f.H * k)); }
                catch { return (0, 0); }
            }
        }

        public static int GpuCoreCount { get { Read(); return gpuCores; } }
        public static string Chip { get { Read(); return chip; } }

        /// <summary>Frame-rate targets worth offering on this display: the refresh rate, then rates that divide it
        /// evenly (no judder with vsync), plus in-between rates on an adaptive display.</summary>
        public static int[] Targets()
        {
            int hz = RefreshHz;
            var l = new List<int> { hz };
            if (AdaptiveRefresh) { foreach (int t in new[] { 90, 72 }) if (t < hz) l.Add(t); }
            foreach (int d in new[] { 2, 3, 4 }) { int t = hz / d; if (t >= 30 && hz % d == 0) l.Add(t); }
            if (!l.Contains(30) && hz >= 60) l.Add(30);
            return l.Distinct().OrderByDescending(x => x).ToArray();
        }

        /// <summary>Lowest scale by default: 50% on a high-density display (above 5 megapixels, where 50% is still
        /// sharper than a 1440p panel), 58% on smaller ones.</summary>
        public static float DefaultFloor { get { var (w, h) = NativePixels; return (long)w * h > 5_000_000 || w == 0 ? 0.5f : 0.58f; } }

        /// <summary>Highest scale by default: native. On a base chip (10 GPU cores or fewer) at above 5 megapixels,
        /// 85%: native there costs more than the upscaler's anti-aliasing gives back.</summary>
        public static float DefaultCeiling { get { var (w, h) = NativePixels; return GpuCoreCount > 0 && GpuCoreCount <= 10 && (long)w * h > 5_000_000 ? 0.85f : 1f; } }

        /// <summary>Default target: the display's rate up to 60 Hz; on faster displays 60, unless the chip has 30 or
        /// more GPU cores (Max, Ultra), which can hold more at Retina sizes.</summary>
        public static int DefaultTarget { get { int hz = RefreshHz; return hz <= 60 || GpuCoreCount >= 30 ? hz : 60; } }

        public static string Describe()
        {
            Read();
            var (w, h) = NativePixels;
            return $"Mac: {chip}, {pCores} performance + {eCores} efficiency cores, {gpuCores} GPU cores, {memBytes / (1L << 30)} GB; " +
                   $"display {w}x{h} at {RefreshHz} Hz{(AdaptiveRefresh ? " (adaptive refresh / ProMotion)" : "")}; targets offered {string.Join("/", Targets())} fps";
        }
    }
}
