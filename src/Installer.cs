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
            try { return File.Exists(HookPath) && File.ReadAllBytes(HookPath).AsSpan().SequenceEqual(boot); }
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
                return "Boot layer installed. Quit and restart Vintage Story to turn on Retina rendering and the startup window fixes.";
            }
            catch (UnauthorizedAccessException e)
            {
                return "macOS blocked writing to the game folder (" + e.Message + "). Allow it under System Settings → Privacy & Security → App Management, then try again.";
            }
            catch (Exception e)
            {
                Core.Log("Install failed: " + e);
                return "Install failed: " + e.Message;
            }
        }

        public static string Uninstall()
        {
            try
            {
                WriteHooks(ReadHooks().Where(h => h != HookPath).ToArray());
                SetPlistHiDpi(false);
                Reregister();
                // The DLL stays until the next start (it's loaded now); an unreferenced file is harmless.
                Core.Log("Boot layer removed from " + AppDir);
                return "Boot layer removed. Restart Vintage Story to go back to the game's normal startup.";
            }
            catch (Exception e)
            {
                Core.Log("Uninstall failed: " + e);
                return "Removing the boot layer failed: " + e.Message;
            }
        }
    }
}
