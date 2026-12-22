using System;
using System.Collections.Generic;
using System.Linq;
using Vintagestory.Client;
using Vintagestory.Client.NoObf;

namespace MacDisplay
{
    /// <summary>
    /// one master switch, "Performance fixes" (Settings.PerformanceFixes, default on), over the safe,
    /// picture-neutral fixes; each also has its own switch (the player's choice, kept when the master is off).
    ///
    /// Three things are kept apart here and never mixed:
    ///   - the player's choice (settings.json: the master and each fix's own setting);
    ///   - what runs now: the choice, the master, and whether the fix still works this session;
    ///   - a fix that failed this session (MarkBroken): it stops for the session, says why in the log once and in the
    ///     Advanced row, and the saved choice is never touched (the next start tries it again).
    /// </summary>
    public static class Fixes
    {
        /// <summary>One fix under the master switch: key, dialog label, one-line tooltip, the saved choice.</summary>
        public sealed class Fix
        {
            public string Key, Label, Tip;
            public Func<Settings, bool> Get;
            public Action<Settings, bool> Set;
            public Action Apply;          // what to rebuild when it changes now (null: nothing, it is read every call)
            public Func<bool> Shown;      // null: always shown; otherwise only when this is true (e.g. Farseer installed)
        }

        static void Shaders() => ShaderRepair.Reload();
        /// <summary>The GC setting lives in the game's runtimeconfig.json, so it is (un)written now and used from the next start.</summary>
        public static void GcApply() { try { if (GcConfig.Sync() is string m) World.Chat(m); } catch (Exception e) { Core.Log("GC setting: " + e.Message); } }
        static void Framebuffers() => (ScreenManager.Platform as ClientPlatformWindows)?.RebuildFrameBuffers();

        /// <summary>The fixes under "Performance fixes", in the order the Advanced page lists them (the render savings of
        /// Ledger/ follow them there, from Ledger.All).</summary>
        public static readonly Fix[] All =
        {
            new Fix { Key = "chunkup", Label = "Faster chunk loading", Tip = "New terrain goes straight into the chunk buffers instead of through a call that stalls on macOS.",
                      Get = s => s.FastChunkUploads, Set = (s, v) => s.FastChunkUploads = v },
            new Fix { Key = "uboup", Label = "Faster animated creatures", Tip = "Creature animation data is replaced whole, which Apple's driver handles without waiting.",
                      Get = s => s.FastUniformUploads, Set = (s, v) => s.FastUniformUploads = v },
            new Fix { Key = "shaders", Label = "Repair shaders macOS rejects", Tip = "Loads game and mod shaders that Apple's stricter OpenGL refuses (aurora, gears and others).",
                      Get = s => s.FixShaders, Set = (s, v) => s.FixShaders = v, Apply = Shaders },
            new Fix { Key = "trim", Label = "Lighter terrain shaders", Tip = "Terrain shaders pass less data from each corner to each pixel, which Apple's driver handles faster. Same picture.",
                      Get = s => s.TrimChunkShaders, Set = (s, v) => s.TrimChunkShaders = v, Apply = Shaders },
            new Fix { Key = "liquiddepth", Label = "Clean edges on falling water", Tip = "Removes the flickering dark bars the game draws beside waterfalls and at shorelines.",
                      Get = s => s.FullResLiquidDepth, Set = (s, v) => s.FullResLiquidDepth = v, Apply = () => { Framebuffers(); Shaders(); } },
            new Fix { Key = "ssao", Label = "Faster ambient occlusion texture", Tip = "Uses a texture format the Mac's GPU draws into directly. Same picture.",
                      Get = s => s.SsaoRgba, Set = (s, v) => s.SsaoRgba = v, Apply = Framebuffers },
            new Fix { Key = "quit", Label = "Safe quit on logout or Ctrl-C", Tip = "Quits on the game's own thread when macOS asks it to, instead of crashing mid-frame.",
                      Get = s => s.QuitOnMainThread, Set = (s, v) => s.QuitOnMainThread = v },
            new Fix { Key = "gc", Label = "Shorter garbage-collector pauses", Tip = "The game's memory clean-up (the garbage collector) freezes the game for up to about 140 ms now and then while terrain loads. This keeps each pause short: about 16 ms at most in our tests. Applies from the next start of the game; needs the boot layer.",
                      Get = s => s.LowPauseGc, Set = (s, v) => s.LowPauseGc = v, Apply = GcApply, Shown = () => Installer.IsInstalled },
            new Fix { Key = "farseer", Label = "Farseer: draw only what's on screen", Tip = "Skips Farseer's far-terrain regions that are behind you or off screen.",
                      Get = s => s.CullFarseer, Set = (s, v) => s.CullFarseer = v, Shown = () => FarseerCull.Available },
        };

        public static Fix Get(string key) => All.FirstOrDefault(f => f.Key == key);

        static readonly Dictionary<string, string> broken = new Dictionary<string, string>();

        /// <summary>Tests and the offline checks: forget this session's failures.</summary>
        public static void ResetSession() { lock (broken) broken.Clear(); }

        /// <summary>A fix failed this session: it stops until the next start. Logged once; the saved choice is kept.</summary>
        public static void MarkBroken(string key, string why)
        {
            lock (broken)
            {
                if (broken.ContainsKey(key)) return;
                broken[key] = why;
            }
            Core.Log($"'{(Get(key)?.Label ?? key)}' stopped working this session and is off until the next start: {why} (your setting is unchanged)");
        }

        public static string BrokenReason(string key) { lock (broken) return broken.TryGetValue(key, out string w) ? w : null; }

        /// <summary>The master switch (the player's choice).</summary>
        public static bool Master => Core.S.PerformanceFixes;

        /// <summary>The fix runs now: master on, its own switch on, and it has not failed this session.</summary>
        public static bool On(string key)
        {
            var f = Get(key);
            return f != null && Core.S.PerformanceFixes && f.Get(Core.S) && BrokenReason(key) == null;
        }

        // the call sites (each reads one of these every call)
        public static bool ChunkUploads => On("chunkup");
        public static bool UniformUploads => On("uboup");
        public static bool RepairShaders => On("shaders");
        public static bool TrimShaders => On("trim");
        public static bool LiquidDepth => On("liquiddepth");
        public static bool SsaoRgba => On("ssao");
        public static bool SafeQuit => On("quit");
        public static bool FarseerCulling => On("farseer");
        public static bool LowPauseGc => On("gc");

        /// <summary>Controls (not under the master switch: they change how input behaves, not how the game draws).</summary>
        public static bool InputFixes => Core.S.InputFixes && BrokenReason("input") == null;

        /// <summary>The master switch flipped (dialog): saved, and everything that depends on it rebuilt now.</summary>
        public static void SetMaster(bool on)
        {
            if (Core.S.PerformanceFixes == on) return;
            Core.S.PerformanceFixes = on;
            Core.S.Save(Core.DataPath);
            Core.Log("Performance fixes " + (on ? "on" : "off") + " (master switch; individual choices kept)");
            ApplyAll();
        }

        /// <summary>One fix flipped in Advanced: saved, and applied now.</summary>
        public static void SetOne(string key, bool on)
        {
            var f = Get(key);
            if (f == null || f.Get(Core.S) == on) return;
            f.Set(Core.S, on);
            Core.S.Save(Core.DataPath);
            if (Core.S.PerformanceFixes || key == "gc") f.Apply?.Invoke(); // gc: also when the master is off (its own choice off must still be written)
        }

        static void ApplyAll()
        {
            try { Ledger.Ledger.SettingsChanged(); } catch (Exception e) { Core.Log("Render savings: " + e.Message); }
            GcApply();
            try { Framebuffers(); } catch (Exception e) { Core.Log("Rebuilding framebuffers: " + e.Message); }
            if (World.Api != null) { try { Shaders(); } catch (Exception e) { Core.Log("Reloading shaders: " + e.Message); } }
        }

        /// <summary>How many fixes and render savings run now, of those shown: "on (14 of 14)", "off".</summary>
        public static string Summary()
        {
            if (!Core.S.PerformanceFixes) return "off";
            var shown = All.Where(f => f.Shown == null || f.Shown()).ToList();
            int on = shown.Count(f => On(f.Key));
            var savings = Ledger.Ledger.Shown().ToList();
            int son = savings.Count(c => Ledger.Ledger.Wanted(c.Name));
            int total = shown.Count + savings.Count;
            return on + son == total ? "on" : $"on ({on + son} of {total})";
        }
    }
}
