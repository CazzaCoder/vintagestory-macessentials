using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace MacDisplay
{
    /// <summary>
    /// Installs the boot layer into the game folder: MacDisplay.Boot.dll next to the game, a STARTUP_HOOKS entry
    /// in Vintagestory.runtimeconfig.json, and NSHighResolutionCapable=true in Info.plist (so macOS gives the
    /// game a Retina surface). Originals are backed up once to &lt;data&gt;/MacDisplay/backup. A game update
    /// replaces both files, which simply turns the boot layer off until the mod re-applies it.
    /// </summary>
    public static class Installer
    {
        static string AppDir => AppContext.BaseDirectory;
        public static string HookPath => Path.Combine(AppDir, "MacDisplay.Boot.dll");
        static string RuntimeConfig => Path.Combine(AppDir, "Vintagestory.runtimeconfig.json");
        static string Plist => Path.Combine(AppDir, "Info.plist");
        static string BackupDir => Path.Combine(Settings.Dir(Core.DataPath), "backup");

        static readonly Regex HiDpiKey = new Regex(@"(<key>NSHighResolutionCapable</key>\s*)<(true|false)\s*/>");

        public static bool HookRegistered()
        {
            try { return ReadHooks().Contains(HookPath); } catch { return false; }
        }

        public static bool PlistHiDpi()
        {
            try
            {
                var m = HiDpiKey.Match(File.ReadAllText(Plist));
                return !m.Success || m.Groups[2].Value == "true"; // no key at all means capable
            }
            catch { return false; }
        }

        public static bool IsInstalled => File.Exists(HookPath) && HookRegistered() && PlistHiDpi();

        public static bool BootFileMatches(byte[] boot)
        {
            // compared in 64 KB pieces (same answer) instead of reading the whole 7 MB file into a new array
            // on the main thread at every world load: that array lands on the large-object heap and counts towards
            // the next full (gen2) collection
            try
            {
                var fi = new FileInfo(HookPath);
                if (!fi.Exists || fi.Length != boot.Length) return false;
                using var f = new FileStream(HookPath, FileMode.Open, FileAccess.Read, FileShare.Read, 1, FileOptions.SequentialScan);
                var buf = new byte[65536];
                int at = 0;
                while (at < boot.Length)
                {
                    int n = f.Read(buf, 0, Math.Min(buf.Length, boot.Length - at));
                    if (n <= 0 || !buf.AsSpan(0, n).SequenceEqual(boot.AsSpan(at, n))) return false;
                    at += n;
                }
                return f.Read(buf, 0, 1) == 0;
            }
            catch { return false; }
        }

        static string[] ReadHooks()
        {
            var root = JsonNode.Parse(File.ReadAllText(RuntimeConfig));
            string v = root?["runtimeOptions"]?["configProperties"]?["STARTUP_HOOKS"]?.GetValue<string>();
            return string.IsNullOrEmpty(v) ? Array.Empty<string>() : v.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries);
        }

        static void WriteHooks(string[] hooks)
        {
            var root = JsonNode.Parse(File.ReadAllText(RuntimeConfig)).AsObject();
            var opts = (root["runtimeOptions"] ??= new JsonObject()).AsObject();
            var props = (opts["configProperties"] ??= new JsonObject()).AsObject();
            if (hooks.Length == 0) props.Remove("STARTUP_HOOKS");
            else props["STARTUP_HOOKS"] = string.Join(Path.PathSeparator, hooks);
            WriteAtomic(RuntimeConfig, root.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
        }

        static void SetPlistHiDpi(bool on)
        {
            string text = File.ReadAllText(Plist);
            string val = on ? "<true/>" : "<false/>";
            string updated = HiDpiKey.IsMatch(text)
                ? HiDpiKey.Replace(text, "${1}" + val)
                : text.Replace("</dict>", "\t<key>NSHighResolutionCapable</key>\n\t" + val + "\n</dict>");
            if (updated != text) WriteAtomic(Plist, updated);
        }

        static void Backup(string path)
        {
            Directory.CreateDirectory(BackupDir);
            string dest = Path.Combine(BackupDir, Path.GetFileName(path) + ".orig");
            if (!File.Exists(dest)) File.Copy(path, dest);
        }

        internal static void WriteAtomicText(string path, string text) => WriteAtomic(path, text);

        static void WriteAtomic(string path, string text)
        {
            string tmp = path + ".macdisplay-tmp";
            File.WriteAllText(tmp, text);
            File.Move(tmp, path, overwrite: true);
        }

        /// <summary>Tells LaunchServices the Info.plist changed, so the next launch reads the new Retina flag.</summary>
        static void Reregister()
        {
            try
            {
                const string ls = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister";
                using var p = Process.Start(new ProcessStartInfo(ls, $"-f \"{AppDir.TrimEnd('/')}\"") { UseShellExecute = false, CreateNoWindow = true });
                p?.WaitForExit(10000);
            }
            catch (Exception e) { Core.Log("lsregister failed: " + e.Message); }
        }

        /// <summary>Chat lines are VTML. A bare '>' (the old "System Settings > Privacy & Security > ...") is a markup
        /// error that blanks the whole chat history, so the hint has none (a bare &, as in "Privacy & Security", is fine: checked in game).</summary>
        public const string AppManagementHint = "Allow it in System Settings, under Privacy & Security, then App Management, and try again.";

        /// <summary>Text from an exception, safe inside a chat line (no markup characters).</summary>
        internal static string ChatSafe(string t) => (t ?? "").Replace("<", "(").Replace(">", ")").Replace("&", "and");

        public static string Install(byte[] boot)
        {
            if (boot == null || boot.Length == 0) return "The mod's boot layer is missing from the mod file.";
            try
            {
                Backup(RuntimeConfig);
                Backup(Plist);
                File.WriteAllBytes(HookPath + ".tmp", boot);
                File.Move(HookPath + ".tmp", HookPath, overwrite: true);
                var hooks = ReadHooks();
                if (!hooks.Contains(HookPath)) WriteHooks(hooks.Append(HookPath).ToArray());
                SetPlistHiDpi(true);
                Reregister();
                Core.Log("Boot layer installed into " + AppDir);
                return "Boot layer installed. Restart the game to start it (Retina rendering, the Metal renderer and shorter garbage-collector pauses need it).";
            }
            catch (UnauthorizedAccessException e)
            {
                return "macOS blocked writing to the game folder (" + ChatSafe(e.Message) + "). " + AppManagementHint;
            }
            catch (Exception e)
            {
                Core.Log("Install failed: " + e);
                return "Couldn't install the boot layer: " + ChatSafe(e.Message);
            }
        }

        public static string Uninstall()
        {
            try
            {
                GcConfig.Apply(false); // the GC change goes with the boot layer (byte for byte when nothing else changed)
                WriteHooks(ReadHooks().Where(h => h != HookPath).ToArray());
                // the game's own file byte for byte when what is left equals the backup taken at install
                try
                {
                    string orig = Path.Combine(BackupDir, Path.GetFileName(RuntimeConfig) + ".orig");
                    if (File.Exists(orig) && JsonNode.DeepEquals(JsonNode.Parse(File.ReadAllText(orig)), JsonNode.Parse(File.ReadAllText(RuntimeConfig))))
                        WriteAtomic(RuntimeConfig, File.ReadAllText(orig));
                }
                catch (Exception e) { Core.Log("Uninstall: byte-exact restore skipped: " + e.Message); }
                SetPlistHiDpi(false);
                Reregister();
                // the DLL goes too, so the app folder is the game's own again (macOS keeps a loaded file's contents
                // for the running process after it is deleted); if that fails, an unreferenced file is harmless.
                try { if (File.Exists(HookPath)) File.Delete(HookPath); } catch (Exception e) { Core.Log("Uninstall: boot file left in place: " + e.Message); }
                Core.Log("Boot layer removed from " + AppDir);
                return "Boot layer removed. Restart Vintage Story to go back to the game's normal startup.";
            }
            catch (Exception e)
            {
                Core.Log("Uninstall failed: " + e);
                return "Couldn't remove the boot layer: " + ChatSafe(e.Message);
            }
        }
    }
}
