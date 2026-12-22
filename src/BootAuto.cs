using System;
using System.IO;

namespace MacDisplay
{
    /// <summary>
    /// the boot layer installs itself at a world join, with the same code as the Install button, unless
    /// the player turned "Install the boot layer automatically" off (or removed it on purpose, which turns that off), the
    /// game version is outside the tested series, the 'disabled' file exists, or the boot layer removed itself after a
    /// failed window hook. At most one attempt per game start (a failure is not retried in the same session); a failed
    /// write leaves one chat line with the reason and an Install link. When the player had it installed (BootWanted) and a
    /// game update wiped it, it is put back as before, setting or not.
    /// </summary>
    public static class BootAuto
    {
        public enum Act { None, Reinstall, AutoInstall }

        /// <summary>One automatic attempt per game start (this process).</summary>
        public static bool Attempted;

        /// <summary>What to do at this world join, and why not. No game types, for the offline checks.</summary>
        public static (Act act, string why) Decide(Settings s, bool installed, bool disabledFile, bool gameTested, bool haveBootBytes, bool attempted)
        {
            if (s == null) return (Act.None, "no settings");
            if (installed) return (Act.None, "installed");
            if (disabledFile) return (Act.None, "the 'disabled' file is present");
            if (!haveBootBytes) return (Act.None, "no boot file in the mod");
            if (!gameTested) return (Act.None, "game version not tested");
            if (attempted) return (Act.None, "already tried at this game start");
            if (s.BootWanted) return (Act.Reinstall, null);
            if (!s.AutoBootLayer) return (Act.None, "automatic install is off (setting, or removed on purpose)");
            if (s.BootSelfRemoved != 0) return (Act.None, "it removed itself after a failed start");
            return (Act.AutoInstall, null);
        }

        public static bool DisabledFile()
        {
            try { return Core.DataPath != null && File.Exists(Path.Combine(Settings.Dir(Core.DataPath), "disabled")); } catch { return false; }
        }

        static string P => UpscaleHint.Protocol;
        public static string InstalledText =>
            "Installed the boot layer (Retina, shorter pauses, safe quit, Metal). Restart the game to use it. " +
            $"<a href=\"{P}://boot-remove\">Remove</a> · <a href=\"{P}://boot-what\">What it changes</a>";
        public const string WhatText =
            "In the game's app folder it adds MacDisplay.Boot.dll, names it as a startup hook in Vintagestory.runtimeconfig.json, and " +
            "turns on Retina in Info.plist. The original files are kept in VintagestoryData/MacDisplay/backup; Remove puts them back.";
        public const string SelfRemovedText =
            "The boot layer couldn't start with this game and removed itself, so it won't be installed automatically. " +
            "Install boot layer in Ctrl+F9 (General tab) tries again.";

        /// <summary>The line after a failed write: the reason (with the App Management hint), and a link to try again.</summary>
        public static string FailedText(string reason)
        {
            // the full reason is in the log (Installer); chat gets it without the path and without repeating the first words
            reason = System.Text.RegularExpressions.Regex.Replace(reason ?? "", @" \((Access to the path|Read-only file system|Permission denied)[^)]*\)", "");
            if (reason.StartsWith("Couldn't install the boot layer: ")) reason = reason.Substring("Couldn't install the boot layer: ".Length);
            string t = "Couldn't install the boot layer automatically: " + reason.TrimEnd('.') + ".";
            if ((AppContext.BaseDirectory ?? "").Contains("/AppTranslocation/"))
                t += " macOS is running the game from a temporary read-only copy: move Vintage Story to the Applications folder and start it from there.";
            return t + $" <a href=\"{P}://boot-install\">Install boot layer</a>";
        }

        /// <summary>World join (after the untested-version notice). Returns the line to show (for the first-run merge), or null.
        /// Lines that must stand alone are shown here.</summary>
        public static string OnWorld(out bool installedNow)
        {
            installedNow = false;
            try
            {
                var S = Core.S;
                var (act, why) = Decide(S, Installer.IsInstalled, DisabledFile(), Core.GameTested, World.BootBytes != null && World.BootBytes.Length > 0, Attempted);
                if (act == Act.None)
                {
                    if (why != "installed") Core.Log("Boot layer not installed automatically: " + why);
                    if (S != null && S.BootSelfRemoved == 1 && !Installer.IsInstalled)
                    {
                        S.BootSelfRemoved = 2; S.Save(Core.DataPath);
                        return SelfRemovedText;
                    }
                    return null;
                }
                Attempted = true;
                string msg = Installer.Install(World.BootBytes);
                bool ok = Installer.IsInstalled;
                Core.Log($"Boot layer {(act == Act.Reinstall ? "put back" : "installed automatically")}: {(ok ? "done" : "failed: " + msg)}");
                if (act == Act.Reinstall) // as before 0.11: said at once, before the GC line
                {
                    World.Chat(ok ? "The boot layer was missing from the game folder, probably after a game update. " + msg : FailedText(msg));
                    return null;
                }
                // a failed write leaves the install-time backup behind: save now, so the file is in 0.11's layout and the
                // pre-0.11 "installed once, then removed" reading (Settings.Load) can't take this for a removal next start
                if (!ok) { S.Save(Core.DataPath); return FailedText(msg); }
                S.BootWanted = true;
                S.Save(Core.DataPath);
                installedNow = true;
                return InstalledText;
            }
            catch (Exception e) { Core.Log("Automatic boot layer install: " + e); return null; }
        }

        /// <summary>The dialog's Install button and the chat link (the player's own choice, any number of times).</summary>
        public static string Install()
        {
            if (Installer.IsInstalled) return "The boot layer is already installed." + (Core.IsBoot ? "" : " Restart the game to start it.");
            string msg = Installer.Install(World.BootBytes);
            Core.S.BootWanted = Installer.IsInstalled;
            if (Installer.IsInstalled) Core.S.BootSelfRemoved = 0;
            Core.S.Save(Core.DataPath);
            return msg;
        }

        /// <summary>The dialog's Remove button and the chat link: removed on purpose, so it never comes back by itself.</summary>
        public static string Remove()
        {
            string msg = Installer.Uninstall();
            Core.S.BootWanted = false;
            Core.S.AutoBootLayer = false;
            Core.S.Save(Core.DataPath);
            return msg + " It won't be installed again by itself (Ctrl+F9, General tab).";
        }

        public static void Handle(string what)
        {
            switch (what)
            {
                case "boot-install": World.Chat(Install()); break;
                case "boot-remove": World.Chat(Installer.IsInstalled ? Remove() : "The boot layer isn't installed."); break;
                case "boot-what": World.Chat(WhatText); break;
            }
        }
    }
}
