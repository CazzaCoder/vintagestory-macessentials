using System;
using System.Globalization;
using System.Linq;
using MacDisplay.Temporal;

namespace MacDisplay
{
    /// <summary>
    /// the dialog's one "Upscaling" control. Off (default), the fixed presets in <see cref="Presets"/>, and
    /// Auto (dynamic resolution aiming at the display's refresh rate). Stored in the settings the upscaler already reads
    /// (TemporalUpscale, TemporalPreset, TemporalDynamic), so nothing migrates: an old file's manual scale that is not a
    /// preset (58%, 67%, a .mefx scale) shows as "Custom (58%)" and keeps its value until the player picks something.
    /// </summary>
    public static class Upscaling
    {
        /// <summary>The fixed presets, one line each: mode code, name, the TemporalPreset code it stores, scale.
        /// Evenly spaced in pixels rendered (56%, 38%, 25% of native).</summary>
        public static readonly (string Mode, string Name, string Preset, float Scale)[] Presets =
        {
            ("quality", "Quality", "75", 0.75f),
            ("balanced", "Balanced", "62", 0.62f),
            ("performance", "Performance", "50", 0.5f),
        };

        public const string Off = "off", Auto = "auto", Custom = "custom";

        /// <summary>What the low-frame-rate suggestion's link turns on.</summary>
        public const string SuggestedMode = "balanced";

        /// <summary>The mode the saved settings describe.</summary>
        public static string Mode
        {
            get
            {
                var s = Core.S;
                if (!s.TemporalUpscale) return Off;
                if (s.TemporalDynamic) return Auto;
                var p = Presets.FirstOrDefault(x => x.Preset == s.TemporalPreset);
                return p.Mode ?? Custom;
            }
        }

        static string Pct(float s) => (s * 100).ToString("0", CultureInfo.InvariantCulture) + "%";

        /// <summary>The scale a custom setting holds (for its label).</summary>
        public static float CustomScale => DynamicRes.PresetScale(Core.S.TemporalPreset) ?? 0.58f;

        /// <summary>Label for a mode, as the control and chat show it: "Balanced (62%)", "Auto: aims at 120 fps".</summary>
        public static string Label(string mode)
        {
            if (mode == Off) return "Off";
            if (mode == Auto) return $"Auto: aims at {DynamicRes.TargetFps:0} fps";
            if (mode == Custom) return $"Custom ({Pct(CustomScale)})";
            var p = Presets.FirstOrDefault(x => x.Mode == mode);
            return p.Mode == null ? mode : $"{p.Name} ({Pct(p.Scale)})";
        }

        /// <summary>The control's choices, in order (Custom only while it is the current one).</summary>
        public static string[] Modes()
        {
            var l = new System.Collections.Generic.List<string> { Off };
            l.AddRange(Presets.Select(p => p.Mode));
            if (DynamicRes.Available || !Temporal.Temporal.Patched) l.Add(Auto);
            if (Mode == Custom) l.Add(Custom);
            return l.ToArray();
        }

        /// <summary>Advanced's free render scale (0.5..1): a preset when it matches one, else Custom. Turns upscaling on.</summary>
        public static string SetCustom(float scale)
        {
            scale = Math.Clamp(scale, 0.5f, 1f);
            var p = Presets.FirstOrDefault(x => Math.Abs(x.Scale - scale) < 0.005f);
            if (p.Mode != null) return Set(p.Mode);
            string code = scale.ToString("0.###", CultureInfo.InvariantCulture);
            var s = Core.S;
            if (s.TemporalUpscale) Temporal.Temporal.ApplyPreset(code);
            else
            {
                s.TemporalPreset = code; s.TemporalDynamic = false; s.Save(Core.DataPath);
                Temporal.Temporal.SetEnabled(true);
                if (!DynamicRes.OwnsScale) Temporal.Temporal.ApplyPreset(code);
            }
            return "Upscaling: " + Label(Custom) + ".";
        }

        /// <summary>The player picked a mode (dialog, the suggestion's link). Applies now; returns a line for chat.</summary>
        public static string Set(string mode)
        {
            string said = SetMode(mode);
            return mode != Off && Final.Unavailable is string why ? "Upscaling is unavailable: " + why + "." : said;
        }

        static string SetMode(string mode)
        {
            var s = Core.S;
            if (mode == Off)
            {
                Temporal.Temporal.SetEnabled(false);
                return "Upscaling off.";
            }
            if (mode == Custom) return Label(Custom);
            if (mode == Auto)
            {
                bool wasOn = s.TemporalUpscale;
                s.TemporalDynamic = true;
                s.Save(Core.DataPath);
                if (wasOn) Temporal.Temporal.SetDynamic(true);
                else Temporal.Temporal.SetEnabled(true);
                return DynamicRes.NativeSwitch && DynamicRes.Ceiling >= 0.999f // UX (06)
                    ? $"Upscaling: Auto. It draws between {Pct(DynamicRes.Floor)} and {Pct(DynamicRes.AutoCap)} of the size, or full native size when that holds {DynamicRes.TargetFps:0} fps, your display's refresh rate."
                    : $"Upscaling: Auto. The render scale moves between {Pct(DynamicRes.Floor)} and {Pct(DynamicRes.Ceiling)} to hold {DynamicRes.TargetFps:0} fps, your display's refresh rate.";
            }
            var p = Presets.FirstOrDefault(x => x.Mode == mode);
            if (p.Mode == null) return "Unknown upscaling mode: " + mode;
            if (s.TemporalUpscale) Temporal.Temporal.ApplyPreset(p.Preset); // rebuilds now; dynamic off
            else
            {
                s.TemporalPreset = p.Preset;
                s.TemporalDynamic = false;
                s.Save(Core.DataPath);
                Temporal.Temporal.SetEnabled(true);
                if (!DynamicRes.OwnsScale) Temporal.Temporal.ApplyPreset(p.Preset); // game code changed: the old way, through the Resolution setting
            }
            return $"Upscaling: {Label(mode)}. The game draws {Pct(p.Scale * p.Scale)} of the pixels and rebuilds a full-size picture; " +
                   "your Resolution setting is unchanged.";
        }
    }
}
