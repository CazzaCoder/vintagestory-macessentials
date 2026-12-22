using System;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using Vintagestory.API.Client;
using Vintagestory.API.Common;
using Vintagestory.API.Config;

namespace MacDisplay
{
    /// <summary>
    /// The mod entry point. Loads on Apple Silicon macOS clients only (does nothing on Windows, Linux, Intel Macs or servers). If the boot layer
    /// (MacDisplay.Boot.dll) started with the game, everything is handed to that copy; otherwise this copy starts
    /// the display handling late, now that a world is loading.
    /// </summary>
    public class MacDisplayMod : ModSystem
    {
        Type activeWorld;

        public override bool ShouldLoad(EnumAppSide side) => side == EnumAppSide.Client && RuntimeEnv.OS == OS.Mac
            && RuntimeInformation.ProcessArchitecture == Architecture.Arm64 // see StartupHook; under Rosetta, RosettaNotice says so
#if DEBUG_AIDS
            && !RosettaNotice.FakeRosetta // test builds only
#endif
            ;

        public override void StartClientSide(ICoreClientAPI api)
        {
            if (DebugCapture.VanillaMode) { DebugCapture.AttachVanilla(api); return; } // test builds only
            byte[] boot = ReadEmbeddedBoot();
            var bootAsm = AppDomain.CurrentDomain.GetAssemblies().FirstOrDefault(a => a.GetName().Name == "MacDisplay.Boot");
            var bootCore = bootAsm?.GetType("MacDisplay.Core");
            bool bootActive = bootCore != null && (bool)bootCore.GetField("Initialized").GetValue(null);

            try
            {
                if (bootActive)
                {
                    activeWorld = bootAsm.GetType("MacDisplay.World");
                }
                else
                {
                    if (!Core.Initialized) Core.InitLate();
                    activeWorld = typeof(World);
                }
                activeWorld.GetMethod("Attach").Invoke(null, new object[] { api, boot });
            }
            catch (Exception e)
            {
                api.Logger.Error("[MacEssentials] Couldn't start: {0}", e);
            }
        }

        public override void Dispose()
        {
            try { activeWorld?.GetMethod("Detach")?.Invoke(null, null); } catch { }
        }

        static byte[] ReadEmbeddedBoot()
        {
            using var s = typeof(MacDisplayMod).Assembly.GetManifestResourceStream("MacDisplay.Boot.dll");
            if (s == null) return null;
            using var ms = new MemoryStream();
            s.CopyTo(ms);
            return ms.ToArray();
        }
    }
}
