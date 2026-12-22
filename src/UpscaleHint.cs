using System;
using System.Diagnostics;
using System.Linq;
using Vintagestory.API.Client;
using Vintagestory.Client.NoObf;

namespace MacDisplay
{
    /// <summary>
    /// the rule behind the low-frame-rate suggestion, with no game types in it (the offline checks feed it).
    /// Frames are counted only while the player is really playing (Feed's active flag); a minute of that is one window.
    /// A window whose average is under the threshold fires; one at or above it starts the next window. Frames longer
    /// than a second (loading, a hitch, the Mac waking) are not counted. A recent change (Disturb) starts again.
    /// </summary>
    public sealed class LowFpsRule
    {
        public double WindowSeconds = 60;
        public double Threshold;
        public double Seconds { get; private set; }
        public int Frames { get; private set; }
        public double LastAverage { get; private set; }

        /// <summary>Low: under 75% of the display's refresh rate, and never above 50 fps (45 at 60 Hz, 50 at 120 Hz or more).</summary>
        public static double ThresholdFor(int hz) => Math.Min(0.75 * Math.Max(24, hz), 50.0);

        public LowFpsRule(int hz) { Threshold = ThresholdFor(hz); }

        /// <summary>One frame. Returns true when a full window of play averaged under the threshold.</summary>
        public bool Feed(double dtSeconds, bool active)
        {
            if (!active || dtSeconds <= 0 || dtSeconds > 1.0) return false;
            Seconds += dtSeconds;
            Frames++;
            if (Seconds < WindowSeconds) return false;
            LastAverage = Frames / Seconds;
            bool low = LastAverage < Threshold;
            Seconds = 0; Frames = 0;
            return low;
        }

        /// <summary>Something just changed that can explain a dip (a setting, a renderer change): start the window again.</summary>
        public void Disturb() { Seconds = 0; Frames = 0; }
    }

    /// <summary>
    /// once, when the frame rate stays low with upscaling off, one chat line suggesting it, with a link that
    /// turns on Upscaling.SuggestedMode and one that stops the suggestion for good. At most once per session; never
    /// again after either link; never while a dialog is open, a menu is up, the game is paused or unfocused, in the first
    /// minute in a world, within 15 s of a settings change, with a frame-rate cap below the threshold, or in macOS Low
    /// Power Mode. Switched off with "Suggest upscaling when the frame rate is low" (Advanced).
    /// </summary>
    public static class UpscaleHint
    {
        public const string Protocol = "macessentials";
        public const double WarmupSeconds = 60, QuietAfterChangeSeconds = 15;

        static LowFpsRule rule;
        static readonly Stopwatch clock = Stopwatch.StartNew();
        static double last = -1, worldAt = -1, changedAt = -1e9;
        static bool shownThisSession;

        /// <summary>Why the suggestion is not being looked for now (null: it is). For the log and the checks.</summary>
        public static string NotLooking()
        {
            var s = Core.S;
            if (!s.SuggestUpscaling) return "suggestions are off";
            if (s.UpscaleSuggestion == "accepted" || s.UpscaleSuggestion == "dismissed") return "already answered (" + s.UpscaleSuggestion + ")";
            if (shownThisSession) return "shown this session";
            if (s.TemporalUpscale) return "upscaling is on";
            return null;
        }

        /// <summary>World loaded (LevelFinalize): the warm-up minute starts now.</summary>
        public static void OnWorldReady()
        {
            worldAt = clock.Elapsed.TotalSeconds;
            rule = new LowFpsRule(Display.RefreshHz);
        }

        public static void OnLeaveWorld() { worldAt = -1; rule = null; }

        /// <summary>A setting changed (dialog, a link, a renderer choice): a dip right after it is not the player's normal frame rate.</summary>
        public static void NoteChange()
        {
            changedAt = clock.Elapsed.TotalSeconds;
            rule?.Disturb();
        }

        /// <summary>Every frame (Core.Tick, main thread).</summary>
        public static void Tick()
        {
            double now = clock.Elapsed.TotalSeconds;
            double dt = last < 0 ? 0 : now - last;
            last = now;
            var api = World.Api;
            if (api == null || rule == null || worldAt < 0 || Core.S == null || NotLooking() != null) return;
            rule.Threshold = LowFpsRule.ThresholdFor(Display.RefreshHz); // follows the window between displays
            bool active;
            try { active = Playing(api, now); } catch { active = false; }
            if (!rule.Feed(dt, active)) return;
            string skip = SkipNow();
            if (skip != null) { Core.Log($"Low frame rate ({rule.LastAverage:0} fps over a minute of play), no suggestion: {skip}"); return; }
            Show(api, rule.LastAverage);
        }

        static bool Playing(ICoreClientAPI api, double now)
        {
            if (now - worldAt < WarmupSeconds || now - changedAt < QuietAfterChangeSeconds) return false;
            if (api.IsGamePaused || !api.Input.MouseGrabbed) return false;
            if (Core.Window != null && !Core.Window.IsFocused) return false;
            if (api.Gui.OpenedGuis.Any(g => g != null && g.DialogType == EnumDialogType.Dialog)) return false;
            return true;
        }

        /// <summary>Reasons a low window still does not explain itself as "the Mac is too slow at these settings".</summary>
        static string SkipNow()
        {
            int cap = ClientSettings.MaxFPS;
            if (cap > 0 && cap < rule.Threshold + 5) return $"the game's frame-rate limit is {cap}";
            if (Display.LowPowerMode) return "macOS Low Power Mode is on";
            return null;
        }

        static void Show(ICoreClientAPI api, double fps)
        {
            shownThisSession = true;
            string mode = Upscaling.Label(Upscaling.SuggestedMode);
            string msg = $"About {fps:0} fps for the last minute. Upscaling can raise it, with distant detail a little softer: " +
                         $"<a href=\"{Protocol}://upscale\">Turn on {mode}</a> or <a href=\"{Protocol}://upscale-never\">Don't suggest again</a>";
            Core.Log($"Upscaling suggested: {fps:0} fps over a minute of play, threshold {rule.Threshold:0}, display {Display.RefreshHz} Hz");
            World.Chat(msg);
        }

#if DEBUG_AIDS
        /// <summary>Test builds: show the suggestion now (the "uxhint" script step), as the rule would.</summary>
        public static void DebugShow() { rule ??= new LowFpsRule(Display.RefreshHz); Show(World.Api, 31); }
#endif

        /// <summary>A click on one of Mac Essentials' chat links (registered by World.Attach).</summary>
        public static void OnLink(LinkTextComponent link)
        {
            string what = link?.Href ?? "";
            int i = what.IndexOf("://", StringComparison.Ordinal);
            what = i >= 0 ? what.Substring(i + 3) : what;
            World.Api?.Event.EnqueueMainThreadTask(() => Handle(what), "macessentials-link");
        }

        public static void Handle(string what)
        {
            switch (what)
            {
                case "upscale":
                    if (Core.S.UpscaleSuggestion != "") return; // a second click on an old line
                    Core.S.UpscaleSuggestion = "accepted";
                    Core.S.Save(Core.DataPath);
                    NoteChange();
                    World.Chat(Upscaling.Set(Upscaling.SuggestedMode) + " Ctrl+F9 (Performance tab) changes or turns it off.");
                    break;
                case "upscale-never":
                    if (Core.S.UpscaleSuggestion != "") return;
                    Core.S.UpscaleSuggestion = "dismissed";
                    Core.S.Save(Core.DataPath);
                    World.Chat("OK, no more suggestions. Upscaling is in Ctrl+F9 (Performance tab) if you want it later.");
                    break;
                case "metal-retry":
                    World.Chat(Metal.MetalSwitch.TryAgain());
                    break;
                case "settings":
                    World.OpenDialog();
                    break;
                case "boot-install":
                case "boot-remove":
                case "boot-what":
                    BootAuto.Handle(what); // the boot layer's chat links
                    break;
            }
        }
    }
}
