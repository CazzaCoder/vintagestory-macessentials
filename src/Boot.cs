using System;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;

/// <summary>
/// .NET startup hook. The installed copy (MacDisplay.Boot.dll in the game folder) is named in
/// Vintagestory.runtimeconfig.json as STARTUP_HOOKS, so this runs before the game's Main, before any window exists.
/// The same class is compiled into the mod DLL too, where it is never called.
/// </summary>
internal class StartupHook
{
    public static void Initialize()
    {
        try
        {
            // macOS on Apple Silicon only: the Objective-C bridge assumes the arm64 calling convention, and
            // Intel Macs have no notch anyway.
            if (!OperatingSystem.IsMacOS() || RuntimeInformation.ProcessArchitecture != Architecture.Arm64) return;
            MacDisplay.Boot.Run();
        }
        catch (Exception e)
        {
            try { File.AppendAllText(Path.Combine(Path.GetTempPath(), "macdisplay-boot-error.log"), DateTime.Now + " " + e + "\n"); } catch { }
        }
    }
}

namespace MacDisplay
{
    public static class Boot
    {
        public static void Run()
        {
            // First, before anything touches Core (whose fields use OpenTK types): the game's libraries live in
            // Lib/, which the host doesn't probe until the game registers its own resolver in Main.
            AppDomain.CurrentDomain.AssemblyResolve += ResolveFromLib;
            Start();
        }

        static void Start()
        {
            string data = ResolveDataPath();
            Core.DataPath = data;
            Core.IsBoot = true;

            // Kill switch, and stay out of the way if the mod itself isn't installed for this data folder. Either way,
            // make sure a Retina-enabled Info.plist can't leave the game drawing into a quarter of the window: the
            // safe path keeps the GL surface at 1x and changes nothing else.
            string mods = Path.Combine(data, "Mods");
            bool disabled = File.Exists(Path.Combine(Settings.Dir(data), "disabled"));
            bool modPresent = Directory.Exists(mods) && Directory.EnumerateFiles(mods)
                .Any(f => Path.GetFileName(f).StartsWith("macessentials", StringComparison.OrdinalIgnoreCase)
                       || Path.GetFileName(f).StartsWith("macdisplay", StringComparison.OrdinalIgnoreCase)); // zip name before 0.10
            if (disabled || !modPresent || DebugCapture.VanillaMode)
            {
                Core.S = new Settings { Retina = false };
                Core.Log(disabled ? "Boot layer disabled by the 'disabled' file; keeping the GL surface at 1x."
                                  : "Mac Essentials mod not in " + mods + "; boot layer only keeps the GL surface at 1x.");
                SafeOnly();
                return;
            }
            Core.S = Settings.Load(data);
            Full();
        }

        // Separate methods so the game assemblies are only touched after the resolver is registered.
        static void SafeOnly()
        {
            Patches.ApplyEarly(); // with Core.Initialized false, only the 1x-surface fix runs
        }

        static void Full()
        {
            // Without the window-creation patch nothing can keep the GL surface at 1x, and Info.plist now asks for
            // Retina, so the game would draw into a quarter of the window. Take the boot layer back out so the next
            // start is vanilla. (This start may look wrong; the mod says so once a world loads.)
            try { Patches.ApplyEarly(); }
            catch (Exception e)
            {
                Core.Log("Boot layer can't hook this game version, removing it for the next start: " + e);
                Patches.UnpatchAll();
                Core.S.BootWanted = false;
                Core.S.Save(Core.DataPath);
                Core.Log(Installer.Uninstall());
                return;
            }

            if (!Core.GameTested)
                Core.BlockRetina($"game {Core.GameVersion} is newer than this mod was tested on ({Core.TestedSeries}x)");
            try
            {
                int failed = Patches.ApplyCore();
                if (failed > 0) Core.BlockRetina(failed + " of the game's window methods couldn't be adjusted");
                Core.Initialized = true;
                Core.Log("Boot layer active (" + typeof(Boot).Assembly.GetName().Version + ", game " + Core.GameVersion + ")");
            }
            catch (Exception e)
            {
                // Fall back to the safe path: only the window-creation patch, which keeps the surface at 1x.
                Core.Log("Boot layer couldn't start, running at 1x without it: " + e);
                Patches.UnpatchAll();
                Core.Initialized = false;
                Core.BlockRetina("the boot layer failed to start (see client-main.log)");
                SafeOnly();
            }
        }

        static string ResolveDataPath()
        {
            string[] args = Environment.GetCommandLineArgs();
            for (int i = 0; i < args.Length; i++)
            {
                if (args[i] == "--dataPath" && i + 1 < args.Length) return args[i + 1];
                if (args[i].StartsWith("--dataPath=")) return args[i].Substring("--dataPath=".Length);
            }
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Library", "Application Support", "VintagestoryData");
        }

        static Assembly ResolveFromLib(object sender, ResolveEventArgs e)
        {
            string name = new AssemblyName(e.Name).Name;
            foreach (string dir in new[] { AppContext.BaseDirectory, Path.Combine(AppContext.BaseDirectory, "Lib") })
            {
                string p = Path.Combine(dir, name + ".dll");
                if (File.Exists(p)) return Assembly.LoadFrom(p);
            }
            return null;
        }
    }
}
