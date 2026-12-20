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
                .WithDescription("Mac Essentials: show status and open its settings (also Ctrl+F9)")
                .HandleWith(_ =>
                {
                    api.Event.EnqueueMainThreadTask(() => dialog.TryOpen(), "macdisplay-open");
                    return TextCommandResult.Success(Core.Describe());
                });

            api.ChatCommands.Create("modupdates")
                .WithDescription("Mac Essentials: check the installed mods for updates on the Mod DB now")
                .HandleWith(_ => { ModUpdates.Run(manual: true); return TextCommandResult.Success("Checking the Mod DB for mod updates..."); });

            api.Event.RegisterGameTickListener(_ => ShortcutGuard.Refresh(), 1000); // picks up keybind changes
            FarseerCull.TryApply(Patches.H); // mods are loaded by now; does nothing without Farseer
            api.Event.LevelFinalize += () =>
            {
                Core.Log("In world: " + Core.Describe());
                DebugCapture.Request(3000, "world");
                KeepBootLayer();
                ShortcutGuard.Announce();
                ModUpdates.OnWorldLoaded();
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
        public static void CloseDialog() => dialog?.TryClose();

        public static void Chat(string msg)
        {
            Core.Log("Chat: " + msg); // also in client-main.log, for bug reports
            Api?.ShowChatMessage("[Mac Essentials] " + msg);
        }

        /// <summary>Re-applies the boot layer after a game update reset it, and updates it when the mod is newer.</summary>
        static void KeepBootLayer()
        {
            if (Core.RetinaBlockedReason != null && Core.S.Retina) Chat("Retina rendering is off: " + Core.RetinaBlockedReason + ".");
            if (!Core.S.BootWanted || BootBytes == null) return;
            if (!Installer.IsInstalled && !Core.GameTested)
            {
                Chat($"The game was updated to {Core.GameVersion}, which this version of Mac Essentials wasn't tested on, so the boot layer " +
                     "wasn't put back. Window modes and the notch still work. Check for a mod update, or use Ctrl+F9 → Install boot layer.");
                Core.S.BootWanted = false;
                Core.S.Save(Core.DataPath);
            }
            else if (!Installer.IsInstalled)
            {
                Chat("The game folder lost the boot layer (a game update?). " + Installer.Install(BootBytes));
            }
            else if (!Installer.BootFileMatches(BootBytes))
            {
                Chat("Updated the boot layer to this mod version. " + Installer.Install(BootBytes));
            }
        }
    }
}
