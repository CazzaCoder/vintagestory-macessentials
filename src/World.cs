using System;
using Vintagestory.API.Client;
using Vintagestory.API.Common;

namespace MacDisplay
{
    /// <summary>In-world part: settings dialog, hotkey, chat command, boot-layer upkeep. Runs in the active copy.</summary>
    public static class World
    {
        public static ICoreClientAPI Api;
        public static byte[] BootBytes;
        static SettingsDialog dialog;

        public static void Attach(ICoreClientAPI api, byte[] bootBytes)
        {
            Api = api;
            BootBytes = bootBytes;
            dialog = new SettingsDialog(api);

            api.Input.RegisterHotKey("macdisplay", "Mac Essentials settings", GlKeys.F9, HotkeyType.GUIOrOtherControls, ctrlPressed: true);
            api.Input.SetHotKeyHandler("macdisplay", _ => { dialog.Toggle(); return true; });
            api.ChatCommands.Create("macessentials")
                .WithAlias("macdisplay") // the mod's name until 0.10
                .WithDescription("Mac Essentials: show what is on and open its settings (also Ctrl+F9)")
                .HandleWith(_ =>
                {
                    api.Event.EnqueueMainThreadTask(() => dialog.TryOpen(), "macdisplay-open");
                    return TextCommandResult.Success(Vtml(SettingsDialog.ChatStatus())); // renderer, upscaling, fixes, display Hz
                });
            api.RegisterLinkProtocol(UpscaleHint.Protocol, UpscaleHint.OnLink); // the chat links (suggestion, Metal's Try again)
            api.Event.LeaveWorld += UpscaleHint.OnLeaveWorld;

            api.ChatCommands.Create("modupdates")
                .WithDescription("Mac Essentials: check the installed mods for updates on the Mod DB now")
                .HandleWith(_ => { ModUpdates.Run(manual: true); return TextCommandResult.Success("Checking the Mod DB for mod updates..."); });

            Temporal.Temporal.RegisterCommands(api); // .mefx
            Temporal.MacInfo.Prefetch(); // chip info off the main thread (dynamic resolution's first use)
            Ledger.Ledger.OnWorld(api); // .merender; the cloud renderer and Farseer exist now
            api.Event.RegisterGameTickListener(_ => ShortcutGuard.Refresh(), 1000); // picks up keybind changes
            FarseerCull.TryApply(Patches.H); // mods are loaded by now; does nothing without Farseer
            api.Event.LevelFinalize += () =>
            {
                Core.Log("In world: build " + Core.BuildId + ", " + Core.Describe());
                DebugCapture.Request(3000, "world");
                string bootLine = KeepBootLayer(out bool bootJustInstalled); // may install it (BootAuto)
                // next start; see GcConfig (only with the boot layer installed). not said after an install just now,
                // whose line already asks for the restart
                if (GcConfig.Sync() is string gcMsg && !bootJustInstalled) Chat(gcMsg);
                ShortcutGuard.Announce();
                ModUpdates.OnWorldLoaded();
                Metal.MetalSwitch.OnWorldLoaded();
                Greet(bootLine); // the first-run line and the boot layer's line as one message
                if (Ledger.Ledger.CodeNotice() is string codeMsg) Chat(codeMsg); // render savings off on an unrecognised game build
                UpscaleHint.OnWorldReady();
                Temporal.Temporal.OnWorldReady(); // late start with the feature on: reload the shaders it missed
                DebugCapture.RunScript();
            };
        }

        public static void Detach()
        {
            dialog?.TryClose();
            dialog = null;
            Api = null;
        }

        public static void OpenDialog() => dialog?.TryOpen();
        internal static Vintagestory.API.Client.GuiDialog Dialog => dialog; // FINAL test aid: dialog captures
        public static void CloseDialog() => dialog?.TryClose();

        public static void Chat(string msg)
        {
            Core.Log("Chat: " + msg); // also in client-main.log, for bug reports
            Api?.ShowChatMessage("[Mac Essentials] " + Vtml(msg));
        }

        // chat lines and command replies are VTML. A bare '<' or '>' outside a tag makes the game log "Found closing
        // tag char >" and can blank the whole chat (NOTICE's App Management hint; the mod update line's "->"; ".merender
        // <name>"). Vtml keeps the mod's own tags (links, fonts) and writes every other '<' and '>' as "&lt;" / "&gt;", which
        // the game turns back into the characters. '&' is left alone: a bare '&' shows as it is, and the game doesn't
        // decode "&amp;".
        static readonly System.Text.RegularExpressions.Regex Tag =
            new(@"</?(?:a|font|strong|i|br)\b[^<>]*>", System.Text.RegularExpressions.RegexOptions.CultureInvariant);

        public static string Vtml(string s)
        {
            if (string.IsNullOrEmpty(s) || (s.IndexOf('<') < 0 && s.IndexOf('>') < 0)) return s;
            var sb = new System.Text.StringBuilder(s.Length + 16);
            int at = 0;
            foreach (System.Text.RegularExpressions.Match m in Tag.Matches(s))
            {
                sb.Append(Plain(s.Substring(at, m.Index - at))).Append(m.Value);
                at = m.Index + m.Length;
            }
            return sb.Append(Plain(s.Substring(at))).ToString();
        }

        static string Plain(string t) => t.Replace("<", "&lt;").Replace(">", "&gt;");

        /// <summary>Once per new version, after the first world load: what is on, and where the settings are.</summary>
        static void Greet(string bootLine = null)
        {
            string v = typeof(World).Assembly.GetName().Version?.ToString(3) ?? "?";
            if (Core.S.GreetedVersion == v) { if (bootLine != null) Chat(bootLine); return; }
            Core.S.GreetedVersion = v;
            Core.S.Save(Core.DataPath);
            string metal = Metal.MetalSwitch.Active ? "on (experimental)" : Metal.MetalSwitch.SwitchOn ? "on from the next start" : "off";
            string fixes = $"Version {v}: performance fixes {(Core.S.PerformanceFixes ? "on" : "off")}, upscaling {Upscaling.Label(Upscaling.Mode).ToLowerInvariant()}";
            // with the boot layer's line, one message of three lines at most (the Metal renderer needs the boot layer anyway)
            Chat(bootLine != null ? fixes + ". Settings: Ctrl+F9. " + bootLine : fixes + $", Metal renderer {metal}. Settings: Ctrl+F9.");
        }

        /// <summary>Re-applies the boot layer after a game update reset it, updates it when the mod is newer, and  installs
        /// it by itself when it was never installed (BootAuto). Returns the boot layer's chat line, or null.</summary>
        static string KeepBootLayer(out bool justInstalled)
        {
            justInstalled = false;
            if (Core.RetinaBlockedReason != null && Core.S.Retina) Chat("Retina rendering is off: " + Core.RetinaBlockedReason + ".");
            if (BootBytes == null) return null;
            if (Core.S.BootWanted && !Installer.IsInstalled && !Core.GameTested)
            {
                Chat($"The game was updated to {Core.GameVersion}, which this version of Mac Essentials wasn't tested on, so the boot layer " +
                     "wasn't put back. Window modes and the notch still work. Check for a mod update, or press Install boot layer in Ctrl+F9 (General tab).");
                Core.S.BootWanted = false;
                Core.S.Save(Core.DataPath);
                return null;
            }
            if (Installer.IsInstalled)
            {
                if (Core.S.BootWanted && !Installer.BootFileMatches(BootBytes))
                    Chat("Updated the boot layer to this version of Mac Essentials. " + Installer.Install(BootBytes));
                return null;
            }
            return BootAuto.OnWorld(out justInstalled);
        }
    }
}
