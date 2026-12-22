using System;
using System.IO;
using System.Text.Json;

namespace MacDisplay
{
    /// <summary>
    /// Per-computer settings, stored in &lt;data&gt;/MacDisplay/settings.json. Deliberately outside ModConfig,
    /// which modpack sync tools often copy between computers.
    /// </summary>
    public class Settings
    {
        /// <summary>
        /// What the game's "Fullscreen" window mode (and F11) does: "borderless" (covers the whole panel, notch
        /// strips included) or "native" (macOS fullscreen Space; macOS keeps that below the notch).
        /// </summary>
        public string FullscreenStyle { get; set; } = "borderless";
        /// <summary>Borderless and exclusive fullscreen extend into the strips beside the notch.</summary>
        public bool UseNotchArea { get; set; } = true;
        /// <summary>Move top-anchored HUD and dialogs below the notch when the picture covers it.</summary>
        public bool HudBelowNotch { get; set; } = true;
        /// <summary>How far to push dialogs down, in points. -1 = automatic: the notch's height on a display with
        /// a notch (only dialogs in line with the notch move), nothing elsewhere. 0 or more = this much; on a
        /// display without a notch it then applies across the whole top edge.</summary>
        public int TopPaddingPt { get; set; } = -1;
        /// <summary>Render at the panel's real pixel density (needs the boot layer).</summary>
        public bool Retina { get; set; } = true;
        /// <summary>Display mode for "Fullscreen + Always on top" (true exclusive fullscreen), "WxH@Hz". Empty = largest.</summary>
        public string ExclusiveMode { get; set; } = "";
        /// <summary>The user asked for the boot layer; re-applied after a game update resets it.</summary>
        public bool BootWanted { get; set; }
        /// <summary>"Install the boot layer automatically": at a world join without the boot layer (tested game
        /// version, no 'disabled' file), install it as the Install button does (see BootAuto). Turned off by the Remove button
        /// (removed on purpose) and, for settings from before 0.11, when the boot layer was installed once and later removed.</summary>
        public bool AutoBootLayer { get; set; } = true;
        /// <summary>The boot layer removed itself at start because it couldn't hook the game's window (Boot.Full):
        /// 1 = not yet said in chat, 2 = said. While set it is never installed automatically; a manual install clears it.</summary>
        public int BootSelfRemoved { get; set; }
        /// <summary>The "Performance fixes" master switch over every safe, picture-neutral fix (see Fixes). Off
        /// turns them all off without forgetting each one's own setting below.</summary>
        public bool PerformanceFixes { get; set; } = true;
        /// <summary>Suggest upscaling once when the frame rate stays low (see UpscaleHint).</summary>
        public bool SuggestUpscaling { get; set; } = true;
        /// <summary>The suggestion was answered: "" (not yet), "accepted" or "dismissed". Never shown again after either.</summary>
        public string UpscaleSuggestion { get; set; } = "";
        /// <summary>The version whose one-time "what is on" line has been shown.</summary>
        public string GreetedVersion { get; set; } = "";
        /// <summary>The layout of this file. 0 = written before 0.11.0 (see Migrate).</summary>
        public int SettingsVersion { get; set; }
        /// <summary>Handle quit signals (SIGTERM at logout or shutdown, SIGINT, SIGHUP) on the main thread at the next frame
        /// instead of the game's own handler, which tears the game down from a signal thread while the main thread is
        /// still rendering (a native crash on Apple's GL and on Metal). See QuitSignal.</summary>
        public bool QuitOnMainThread { get; set; } = true;
        /// <summary>Repair shaders that Apple's stricter OpenGL refuses to link (see ShaderRepair).</summary>
        public bool FixShaders { get; set; } = true;
        /// <summary>Rebuild 15 of the terrain shaders' per-vertex values per pixel instead (see ShaderTrim): same
        /// picture, about 1.4 ms less GPU vertex time per frame on an M4 Pro.</summary>
        public bool TrimChunkShaders { get; set; } = true;
        /// <summary>Replace whole uniform buffers instead of patching them in place (see Uploads).</summary>
        public bool FastUniformUploads { get; set; } = true;
        /// <summary>Shorter garbage-collector pauses: a 16 MB-per-heap gen0 budget for the game's server GC, written into the
        /// game's runtimeconfig.json and used from the next start (see GcConfig).</summary>
        public bool LowPauseGc { get; set; } = true;
        /// <summary>Write new chunk meshes straight into the pooled buffers (see Uploads).</summary>
        public bool FastChunkUploads { get; set; } = true;
        /// <summary>Mac input fixes (see InputFix): one scroll step per wheel notch with smooth-scrolling apps, and no
        /// camera jump when a menu closes.</summary>
        public bool InputFixes { get; set; } = true;
        /// <summary>Turn off macOS shortcuts that clash with game keys (Ctrl+Space with sprint and jump, F11) while the
        /// game has focus (see ShortcutGuard).</summary>
        public bool BlockMacShortcuts { get; set; } = true;
        /// <summary>With the Farseer mod installed: draw only the far-terrain regions on screen (see FarseerCull).</summary>
        public bool CullFarseer { get; set; } = true;
        /// <summary>Once per game start, say in chat which installed mods have a newer release on the Mod DB (see ModUpdates).</summary>
        public bool CheckModUpdates { get; set; } = true;
        /// <summary>The game version for which chat last said that some render savings are off because the game's code
        /// differs (said once per game version; see Ledger.CodeNotice).</summary>
        public string RenderCodeNoticeFor { get; set; }
        /// <summary>Make the SSAO texture RGBA32F instead of RGB32F, which Metal has to emulate (see SsaoFormat).</summary>
        public bool SsaoRgba { get; set; } = true;
        /// <summary>Draw the liquid depth buffer at full render size instead of the game's quarter size: removes the dark
        /// strips beside falling water and at shorelines (see LiquidDepthRes).</summary>
        public bool FullResLiquidDepth { get; set; } = true;
        /// <summary>Render optimisations (see Ledger/): the same picture with less GPU work; per-change overrides by name.</summary>
        public bool RenderOptimisations { get; set; } = true;
        public System.Collections.Generic.Dictionary<string, bool> RenderOptimisationOverrides { get; set; } = new();
        /// <summary>Temporal upscaling (see Temporal/): a GLSL temporal upscaler by default. Off by default; while off,
        /// nothing of it is patched (the methods it would patch are only marked not inlinable at start).</summary>
        public bool TemporalUpscale { get; set; }
        /// <summary>Which upscaler backend: "auto" (the first temporal one that works: taau, then metalfx), or a code
        /// (taau, metalfx, bilinear = test stand-in). No UI; .mefx backend. Read by Upscaler.Forced.</summary>
        public string TemporalBackend { get; set; } = "auto";
        /// <summary>Sharpening after the temporal upscaler (RCAS strength 0..1, the spike's tuned 0.8).</summary>
        public float TemporalSharpness { get; set; } = 0.8f;
        /// <summary>Sharpen strength follows the render scale (TaauBackend.AutoSharpness) until the player moves the slider.</summary>
        public bool TemporalSharpnessAuto { get; set; } = true;
        /// <summary>The last upscaling preset the player picked (it only ever sets the game's own Resolution setting).</summary>
        public string TemporalPreset { get; set; } = "62"; // Balanced (Upscaling.Presets); was 58 before // 58% when first switched on (67% passes as native in motion, 50% is the fastest)
        /// <summary>Dynamic resolution (Temporal/DynamicRes.cs): the render scale moves between TemporalDynFloor and
        /// TemporalDynCeiling to hold TemporalDynTarget. It never changes the Resolution setting.</summary>
        public bool TemporalDynamic { get; set; }
        /// <summary>Frame rate dynamic resolution holds: fps, 0 = the display's refresh rate, -1 = this Mac's default.</summary>
        public int TemporalDynTarget { get; set; } = -1;
        /// <summary>Lowest and highest render scale dynamic resolution uses (0 = this Mac's default).</summary>
        public float TemporalDynFloor { get; set; }
        public float TemporalDynCeiling { get; set; }
        /// <summary>Upscaler quality tier by name ("auto" = the upscaler's default).</summary>
        public string TemporalTier { get; set; } = "auto";
        /// <summary>Motion from depth only (ShaderInject.SetDepthOnly): nothing injected, no motion buffer; a
        /// little faster, but creatures, the hand and held items lose their own motion. Off; not part of any preset.</summary>
        public bool TemporalDepthOnlyMotion { get; set; }
        /// <summary>The self-benchmark has run once (it runs the first time the feature is switched on in a world).</summary>
        public bool TemporalBenchDone { get; set; }
        /// <summary>Exact motion for wind-swayed plants. Costs vertex time; off until measured.</summary>
        public bool TemporalExactWind { get; set; }
        /// <summary>Frames a pipelined backend's picture trails the GL frame (MetalFX): 2 (measured default) or 1 (no UI;
        /// .mefx lag). The default GLSL upscaler is immediate and ignores it.</summary>
        public int TemporalLag { get; set; } = 2;
        /// <summary>Allow Retina on game versions newer than this mod was tested on (no UI; edit the file).</summary>
        public bool AllowUntestedGameVersion { get; set; }

        static readonly JsonSerializerOptions Opts = new JsonSerializerOptions { WriteIndented = true };

        public static string Dir(string dataPath) => Path.Combine(dataPath, "MacDisplay");

        public static Settings Load(string dataPath)
        {
            try
            {
                string p = Path.Combine(Dir(dataPath), "settings.json");
                if (File.Exists(p))
                {
                    var s = JsonSerializer.Deserialize<Settings>(File.ReadAllText(p)) ?? new Settings();
                    // a file from before 0.11 whose boot layer was installed once (its install-time backup exists) and is
                    // not wanted now was removed on purpose (or by a failed game update): don't install it automatically
                    if (s.SettingsVersion < CurrentVersion && !s.BootWanted && File.Exists(Path.Combine(Dir(dataPath), "backup", "Vintagestory.runtimeconfig.json.orig")))
                        s.AutoBootLayer = false;
                    return Migrate(s).WarmSerializer();
                }
            }
            catch (Exception e) { Core.Log("Couldn't read settings, using defaults: " + e.Message); }
            return new Settings().WarmSerializer();
        }

        /// <summary>Builds the serializer's metadata for this type (reflection and JIT, the first Save's cost) on a
        /// background thread, so the first Save on the main thread (a dialog switch, a .mefx command) is only the write.
        /// Writes nothing.</summary>
        public Settings WarmSerializer()
        {
            try { new System.Threading.Thread(() => { try { JsonSerializer.Serialize(this, Opts); } catch { } }) { IsBackground = true, Name = "Mac Essentials settings warm-up" }.Start(); }
            catch { }
            return this;
        }

        public const int CurrentVersion = 1;
        /// <summary>The render savings on by default (Ledger.All's DefaultOn ones; uxcheck keeps the two lists equal). Listed
        /// here so loading settings at start-up never touches the Ledger class, whose statics name game types.</summary>
        public static readonly string[] LedgerDefaultOn = { "cloudearly", "compose2", "composeskip", "oitdb6", "ssaoz", "fbhalf", "pcf4", "farclip" };

        /// <summary>
        /// a file from 0.10.x or an earlier 0.11 test build. Every value is kept as the player's choice; the
        /// only change: the old "Render optimisations" switch has no row any more, so if it was off, each render saving
        /// is set off on its own (same effect, now visible in Advanced) and the hidden switch goes back on. Missing new
        /// settings take their defaults (Performance fixes on, suggestions on). Upscaling settings are read as they are:
        /// on at 50% stays on and shows as Performance; a scale that is not a preset (58%, 67%) shows as Custom.
        /// </summary>
        public static Settings Migrate(Settings s)
        {
            if (s.SettingsVersion >= CurrentVersion) return s;
            s.RenderOptimisationOverrides ??= new System.Collections.Generic.Dictionary<string, bool>();
            if (!s.RenderOptimisations)
            {
                foreach (string n in LedgerDefaultOn)
                    if (!s.RenderOptimisationOverrides.ContainsKey(n)) s.RenderOptimisationOverrides[n] = false;
                s.RenderOptimisations = true;
            }
            s.SettingsVersion = CurrentVersion;
            return s;
        }

        public void Save(string dataPath)
        {
            try
            {
                Directory.CreateDirectory(Dir(dataPath));
                File.WriteAllText(Path.Combine(Dir(dataPath), "settings.json"), JsonSerializer.Serialize(this, Opts));
            }
            catch (Exception e) { Core.Log("Couldn't save settings: " + e.Message); }
        }
    }
}
