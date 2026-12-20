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
        /// <summary>Repair shaders that Apple's stricter OpenGL refuses to link (see ShaderRepair).</summary>
        public bool FixShaders { get; set; } = true;
        /// <summary>Rebuild 15 of the terrain shaders' per-vertex values per pixel instead (see ShaderTrim): same
        /// picture, about 1.4 ms less GPU vertex time per frame on an M4 Pro.</summary>
        public bool TrimChunkShaders { get; set; } = true;
        /// <summary>Replace whole uniform buffers instead of patching them in place (see Uploads).</summary>
        public bool FastUniformUploads { get; set; } = true;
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
        /// <summary>Make the SSAO texture RGBA32F instead of RGB32F, which Metal has to emulate (see SsaoFormat).</summary>
        public bool SsaoRgba { get; set; } = true;
        /// <summary>Allow Retina on game versions newer than this mod was tested on (no UI; edit the file).</summary>
        public bool AllowUntestedGameVersion { get; set; }

        static readonly JsonSerializerOptions Opts = new JsonSerializerOptions { WriteIndented = true };

        public static string Dir(string dataPath) => Path.Combine(dataPath, "MacDisplay");

        public static Settings Load(string dataPath)
        {
            try
            {
                string p = Path.Combine(Dir(dataPath), "settings.json");
                if (File.Exists(p)) return JsonSerializer.Deserialize<Settings>(File.ReadAllText(p)) ?? new Settings();
            }
            catch (Exception e) { Core.Log("Couldn't read settings, using defaults: " + e.Message); }
            return new Settings();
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
