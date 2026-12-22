using System;
using System.IO;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace MacDisplay
{
    /// <summary>
    /// "Shorter garbage-collector pauses" (Settings.LowPauseGc): the game ships with .NET's server GC
    /// (Vintagestory.runtimeconfig.json, "System.GC.Server": true). On a 14-core Mac that gives every core a heap with
    /// a gen0 budget of up to 200 MB, so the rare young-generation collections have gigabytes to sift and stop the game
    /// for 115-140 ms (measured on Apple's GL and on Metal while chunks stream in). Capping the gen0 budget
    /// at 16 MB per heap ("System.GC.Gen0MaxBudget") keeps the server GC and its parallel marking, but collects about
    /// every 5 s instead of every 30-60 s: each pause 4-16 ms, none over about 16 ms measured, and less memory.
    /// (The workstation concurrent GC also removes the long pauses, but with about 190 collections a minute.)
    ///
    /// .NET reads this file once, at process start, so the switch takes effect at the next start of the game. The file
    /// belongs to the game folder (every data folder that runs this copy of the game shares it). What the game had
    /// before is kept inside the file itself (OriginalKey), so switching off, removing the mod (with the boot layer
    /// installed), or the 'disabled' kill switch puts the game's own values back exactly; a game update replaces the
    /// file and with it our keys, and the next world load writes them again.
    /// </summary>
    public static class GcConfig
    {
        const string ModeKey = "MacEssentials.GC";            // which of our settings the file carries (LowPause)
        const string OriginalKey = "MacEssentials.GC.Original"; // JSON object: the game's own value of each key we set (null = absent)
        const string LowPause = "gen0cap16m"; // a new value here makes older files restore and re-apply

        // Only the GC's public runtimeconfig knob (gcconfig.h: GCGen0MaxBudget, public name System.GC.Gen0MaxBudget,
        // read as a number in bytes, per heap). The two marker keys just become AppContext data.
        static readonly (string Key, long Value)[] LowPauseKeys = { ("System.GC.Gen0MaxBudget", 16L * 1024 * 1024) };

        static string RuntimeConfig => Path.Combine(AppContext.BaseDirectory, "Vintagestory.runtimeconfig.json");

        /// <summary>Brings the file in line with what should run: the GC change is written only while the player has
        /// the boot layer installed (the consent under which Mac Essentials edits this game file at all) and the fix is on
        /// (master switch and its own switch). Without the boot layer it only ever takes our keys out again.
        /// When it is written: at each world load, when the fix or the master switch is flipped, and (removal) at boot
        /// when the mod is gone or disabled and at Installer.Uninstall.</summary>
        public static string Sync() => Apply(!Boot.OlderModOnly && Fixes.LowPauseGc && Core.S.BootWanted && Installer.IsInstalled);

        static string BeforePath => Path.Combine(Settings.Dir(Core.DataPath), "backup", "runtimeconfig.before-gc.json");

        /// <summary>What this process started with, for the dialog: the runtime hands runtimeconfig properties to AppContext.</summary>
        public static string Running => AppContext.GetData(ModeKey) as string == LowPause ? "on" : "off";

        /// <summary>Brings the game's runtimeconfig.json in line with the setting. Returns a message for the player when
        /// the file changed (the new GC applies from the next start), null when nothing had to change.</summary>
        public static string Apply(bool lowPause)
        {
            try
            {
                if (!File.Exists(RuntimeConfig)) return null;
                var root = JsonNode.Parse(File.ReadAllText(RuntimeConfig))?.AsObject();
                if (root == null) return null;
                var opts = (root["runtimeOptions"] ??= new JsonObject()).AsObject();
                var props = (opts["configProperties"] ??= new JsonObject()).AsObject();
                string have = props[ModeKey]?.GetValue<string>();
                string want = lowPause ? LowPause : null;
                if (have == want) return null;

                string before = File.ReadAllText(RuntimeConfig);
                if (have != null) Restore(props);
                if (want == null && Core.DataPath != null && File.Exists(BeforePath))
                {
                    // the exact bytes we found, when nothing else changed the file since (otherwise the key-by-key
                    // restore below stands): switching off gives back the game's file byte for byte
                    string saved = File.ReadAllText(BeforePath);
                    if (JsonNode.DeepEquals(JsonNode.Parse(saved), root))
                    {
                        Installer.WriteAtomicText(RuntimeConfig, saved);
                        File.Delete(BeforePath);
                        Core.Log("GC: runtimeconfig.json restored byte for byte");
                        return "The game's own garbage-collector settings are back: they apply from the next start.";
                    }
                    File.Delete(BeforePath);
                }
                if (want != null)
                {
                    if (Core.DataPath != null) { Directory.CreateDirectory(Path.GetDirectoryName(BeforePath)); Installer.WriteAtomicText(BeforePath, before); }
                    var orig = new JsonObject();
                    foreach (var (k, v) in LowPauseKeys)
                    {
                        orig[k] = props[k]?.DeepClone();
                        props[k] = v;
                    }
                    props[ModeKey] = want;
                    props[OriginalKey] = orig.ToJsonString();
                }
                // (no Installer backup here: the boot layer's install-time copy must stay the game's own file; our exact
                // before-copy is BeforePath)
                Installer.WriteAtomicText(RuntimeConfig, root.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
                Core.Log($"GC: runtimeconfig.json now {(want != null ? "caps the gen0 budget at 16 MB per heap" : "has the game's own GC settings")} " +
                         $"(this start: {Running}, {(System.Runtime.GCSettings.IsServerGC ? "server" : "workstation")} GC)");
                return want != null
                    ? "Shorter garbage-collector pauses: on from the next start of the game."
                    : "The game's own garbage-collector settings are back: they apply from the next start.";
            }
            catch (UnauthorizedAccessException e)
            {
                Core.Log("GC: couldn't write runtimeconfig.json: " + e.Message);
                return "macOS blocked writing to the game folder, so the garbage-collector setting couldn't be changed (" + e.Message + ").";
            }
            catch (Exception e)
            {
                Core.Log("GC: couldn't update runtimeconfig.json: " + e);
                return null;
            }
        }

        static void Restore(JsonObject props)
        {
            JsonObject orig = null;
            try { orig = JsonNode.Parse(props[OriginalKey]?.GetValue<string>() ?? "{}")?.AsObject(); } catch { }
            if (orig != null)
                foreach (var kv in orig)
                {
                    if (kv.Value == null) props.Remove(kv.Key);
                    else props[kv.Key] = kv.Value.DeepClone();
                }
            props.Remove(ModeKey);
            props.Remove(OriginalKey);
        }
    }
}
