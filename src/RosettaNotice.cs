using System;
using System.IO;
using System.Runtime.InteropServices;
using Vintagestory.API.Client;
using Vintagestory.API.Common;
using Vintagestory.API.Config;

namespace MacDisplay
{
    /// <summary>
    /// the Intel (osx-x64) game running through Rosetta on an Apple silicon Mac. The main mod stays off
    /// there (MacDisplayMod.ShouldLoad wants arm64), so this tells the player once per world join, with a link to the
    /// account page and one to stop the notice on this computer. Self-contained on purpose: only the game's API and
    /// sysctlbyname, no Core, Settings, World or patches (those are written for arm64 and the boot layer). Nothing on a
    /// real Intel Mac (not translated), on Apple silicon builds, other systems or servers.
    /// </summary>
    public class RosettaNotice : ModSystem
    {
        public const string OffFile = "rosetta-notice-off"; // in <data>/MacDisplay/, per computer; settings.json untouched
        const string Protocol = "macessentials";             // the main mod's link protocol; it is not loaded here
        public const string AccountUrl = "https://account.vintagestory.at/";

        ICoreClientAPI capi;

        public override bool ShouldLoad(EnumAppSide side)
        {
            try
            {
#if DEBUG_AIDS
                if (FakeRosetta) return side == EnumAppSide.Client; // test builds only: as if translated, on an arm64 copy
#endif
                return side == EnumAppSide.Client && RuntimeEnv.OS == OS.Mac
                    && RuntimeInformation.ProcessArchitecture == Architecture.X64 && Translated();
            }
            catch { return false; }
        }

#if DEBUG_AIDS
        /// <summary>Test builds only (absent from the release DLL): MACESS_FAKE_ROSETTA=1 makes an arm64 game behave as the
        /// Intel build under Rosetta for Mac Essentials: this notice loads and the main mod stays off.</summary>
        public static bool FakeRosetta => Environment.GetEnvironmentVariable("MACESS_FAKE_ROSETTA") == "1";
#endif

        /// <summary>sysctl.proc_translated: 1 under Rosetta, 0 native, missing on older macOS; any error = not translated.</summary>
        public static bool Translated()
        {
            try
            {
                int v = 0;
                IntPtr len = (IntPtr)sizeof(int);
                return sysctlbyname("sysctl.proc_translated", ref v, ref len, IntPtr.Zero, IntPtr.Zero) == 0 && v == 1;
            }
            catch { return false; }
        }

        [DllImport("libc", SetLastError = true)]
        static extern int sysctlbyname(string name, ref int oldp, ref IntPtr oldlenp, IntPtr newp, IntPtr newlen);

        public static string Message =>
            "This is the Intel version of Vintage Story: it runs slower, through Rosetta, and Mac Essentials is off. " +
            $"For the Apple silicon version, open your <a href=\"{AccountUrl}\">account page</a>, click 'Show all available downloads' and pick the latest version's Apple silicon build. · " +
            $"<a href=\"{Protocol}://rosetta-never\">Don't show again</a>";

        static string FlagPath => Path.Combine(GamePaths.DataPath, "MacDisplay", OffFile);

        public static bool Off()
        {
            try { return File.Exists(FlagPath); } catch { return false; }
        }

        public override void StartClientSide(ICoreClientAPI api)
        {
            try
            {
                capi = api;
                if (api.LinkProtocols == null || !api.LinkProtocols.ContainsKey(Protocol)) api.RegisterLinkProtocol(Protocol, OnLink);
                api.Event.LevelFinalize += OnWorld;
                api.Logger.Notification("[MacEssentials] Intel build of the game running through Rosetta: Mac Essentials stays off" + (Off() ? " (notice switched off)" : ""));
            }
            catch (Exception e) { try { api?.Logger.Warning("[MacEssentials] Rosetta notice: " + e.Message); } catch { } }
        }

        void OnWorld()
        {
            try
            {
                bool off = Off();
                if (!off) capi?.ShowChatMessage("[Mac Essentials] " + Message);
                capi?.Logger.Notification("[MacEssentials] Rosetta notice " + (off ? "not shown (switched off on this Mac)" : "shown in chat"));
#if DEBUG_AIDS
                NoticeTest.RunEnv(capi); // test builds only
#endif
            }
            catch (Exception e) { try { capi?.Logger.Warning("[MacEssentials] Rosetta notice: " + e.Message); } catch { } }
        }

        void OnLink(LinkTextComponent link)
        {
            try
            {
                if (!(link?.Href ?? "").EndsWith("://rosetta-never", StringComparison.Ordinal)) return;
                Directory.CreateDirectory(Path.GetDirectoryName(FlagPath));
                File.WriteAllText(FlagPath, "The Rosetta notice was switched off with \"Don't show again\". Delete this file to see it again.\n");
                capi?.Logger.Notification("[MacEssentials] Rosetta notice switched off: " + FlagPath);
                capi?.ShowChatMessage("[Mac Essentials] OK, this notice won't be shown again on this Mac.");
            }
            catch (Exception e) { try { capi?.ShowChatMessage("[Mac Essentials] Couldn't save that: " + (e.Message ?? "").Replace("<", "&lt;").Replace(">", "&gt;")); } catch { } } // the exception text as VTML-safe text
        }

        public override void Dispose()
        {
            try { if (capi != null) capi.Event.LevelFinalize -= OnWorld; } catch { }
            capi = null;
        }
    }
}
