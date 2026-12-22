using System;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using HarmonyLib;

namespace MacDisplay
{
    /// <summary>
    /// Quit signals (SIGTERM from a logout, a shutdown, `kill` or a launcher; SIGINT; SIGHUP) handled on the main thread.
    ///
    /// The game registers its own handler, <c>ClientProgram.OnExit</c>, which runs on a signal thread and calls
    /// <c>WindowExit</c> there: that disposes the game session (shaders, textures, buffers, the GL objects behind them) and
    /// then ends the process, while the main thread is still rendering frames. On Apple's GL the signal thread has no GL
    /// context and the process dies in <c>glDeleteTextures</c>; or the main thread's next frame dies in
    /// <c>glUniform4fv</c> on a disposed array (21 macOS crash reports in one night of test runs, 2026-12-20). On Metal the
    /// same race crashed the renderer, or threw "Can't use a disposed shader!" into the game's crash reporter.
    ///
    /// Instead: the game's handler is skipped and the signal cancelled; the next rendered frame (menu, loading screen or
    /// world) calls the same <c>WindowExit</c>, with the same reason and exit mode, on the main thread. If no frame comes
    /// within <see cref="FallbackMs"/> (the main thread is stuck), the game's own path runs from the signal thread as before.
    /// Setting <c>QuitOnMainThread</c> = false turns this off (the game's handler runs unchanged).
    /// </summary>
    public static class QuitSignal
    {
        public const int FallbackMs = 2000;
        const string Reason = "SIGTERM or SIGINT received"; // the game's own text (the session guard looks for it)

        static bool patched;
        static int requested;               // 0 none, 1 waiting for a frame, 2 handled
        static long requestedTicks;

        /// <summary>True when quit signals are handled here (MetalSwitch then only records the session).</summary>
        /// <summary>Patches.UnpatchAll removed the prefix; a later Apply patches again.</summary>
        internal static void Unpatched() => patched = false;

        public static bool Handles => patched && (Core.S == null || Fixes.SafeQuit);

        public static void Apply(Harmony h)
        {
            if (patched) return;
            try
            {
                var m = AccessTools.Method(typeof(Vintagestory.Client.ClientProgram), "OnExit", new[] { typeof(PosixSignalContext) });
                if (m == null) { Core.Log("Quit signals: ClientProgram.OnExit not found; the game's own handler runs on its signal thread"); return; }
                h.Patch(m, prefix: new HarmonyMethod(typeof(QuitSignal), nameof(OnExitPrefix)));
                patched = true;
            }
            catch (Exception e) { Core.Log("Quit signals: not patched (" + e.Message + "); the game's own handler runs on its signal thread"); }
        }

        static bool OnExitPrefix(PosixSignalContext __0)
        {
            if (!Handles) return true;
            try { __0.Cancel = true; } catch { }
            if (Interlocked.CompareExchange(ref requested, 1, 0) != 0) return false; // already on its way out
            Interlocked.Exchange(ref requestedTicks, Environment.TickCount64);
            Core.Log($"Quit signal ({__0.Signal}): leaving through the game's exit path at the next frame, on the main thread");
            new Thread(() =>
            {
                Thread.Sleep(FallbackMs);
                if (Interlocked.CompareExchange(ref requested, 2, 1) != 1) return; // a frame took it
                Core.Log($"Quit signal: no frame within {FallbackMs} ms; running the game's own exit path from this thread");
                GameExit();
            }) { IsBackground = true, Name = "Quit signal fallback" }.Start();
            return false;
        }

        /// <summary>Every rendered frame, main thread (Patches.RenderFramePostfix).</summary>
        public static void OnFrame()
        {
            if (Volatile.Read(ref requested) != 1) return;
            if (Interlocked.CompareExchange(ref requested, 2, 1) != 1) return;
            Core.Log($"Quit signal: exiting on the main thread {Environment.TickCount64 - Interlocked.Read(ref requestedTicks)} ms after the signal");
            GameExit();
        }

        /// <summary>What ClientProgram.OnExit does after cancelling the signal: UriHandler.Dispose(), WindowExit(reason, 2).</summary>
        static void GameExit()
        {
            try { Vintagestory.Client.UriHandler.Instance?.Dispose(); } catch { }
            try
            {
                var plat = Vintagestory.Client.ScreenManager.Platform;
                var m = plat.GetType().GetMethods(BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic)
                    .First(x => x.Name == "WindowExit" && x.GetParameters().Length == 2);
                var p = m.GetParameters();
                m.Invoke(plat, new object[] { Reason, Enum.ToObject(p[1].ParameterType, 2) });
            }
            catch (Exception e)
            {
                Core.Log("Quit signal: the game's exit path failed (" + (e.InnerException?.Message ?? e.Message) + "); exiting");
                Environment.Exit(143);
            }
        }
    }
}
