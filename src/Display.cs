using System;

namespace MacDisplay
{
    /// <summary>
    /// the refresh rate of the display the game window is on, for everything that aims at it (Auto
    /// upscaling, the low-frame-rate suggestion, the dialog's status line, the renderer's frame pacing).
    ///
    /// Read from NSScreen.maximumFramesPerSecond of the window's screen (ProMotion panels report 120, a 60 Hz external
    /// 60, a high-refresh external its top rate). Polled every 500 ms by Core.Tick on the main thread, so moving the
    /// window to another display is picked up; Changed fires then. Safe to read from any thread. Nothing here changes
    /// vsync, the max-fps setting or the display mode.
    /// </summary>
    public static class Display
    {
        static volatile int hz;
        static volatile bool adaptive;

        /// <summary>Tests only (set by reflection or directly): a faked refresh rate. 0 = the real one.</summary>
        public static int TestHz;

        /// <summary>The display's highest refresh rate in Hz; 60 until it has been read (or when it can't be).</summary>
        public static int RefreshHz => TestHz > 0 ? TestHz : hz > 0 ? hz : 60;

        /// <summary>True once the rate has been read from the window's display (false: RefreshHz is the 60 Hz guess).</summary>
        public static bool Known => TestHz > 0 || hz > 0;

        /// <summary>The display varies its refresh rate with the content (ProMotion, adaptive sync).</summary>
        public static bool Adaptive => adaptive;

        /// <summary>Fired on the main thread with the new rate when the window's display (or its rate) changes.</summary>
        public static event Action<int> Changed;

        /// <summary>Main thread only (Objective-C). Reads the window's screen, or the main screen before a window exists.</summary>
        public static void Poll()
        {
            if (TestHz > 0) return;
            try
            {
                IntPtr screen = Objc.Send(Core.NSWindow, "screen");
                if (screen == IntPtr.Zero) screen = Objc.Send(Objc.Class("NSScreen"), "mainScreen");
                if (screen == IntPtr.Zero) return;
                long v = Objc.Responds(screen, "maximumFramesPerSecond") ? Objc.Long(screen, "maximumFramesPerSecond") : 0;
                int now = v >= 24 && v <= 1000 ? (int)v : 60;
                if (Objc.Responds(screen, "minimumRefreshInterval"))
                {
                    double mn = Objc.Double(screen, "minimumRefreshInterval"), mx = Objc.Double(screen, "maximumRefreshInterval");
                    adaptive = mn > 0 && mx > mn * 1.5;
                }
                if (now == hz) return;
                bool first = hz == 0;
                hz = now;
                Core.Log($"Display refresh rate: {now} Hz{(adaptive ? " (adaptive)" : "")}{(first ? "" : " (the window moved to another display)")}");
                try { Changed?.Invoke(now); } catch (Exception e) { Core.Log("Display.Changed handler: " + e.Message); }
            }
            catch (Exception e) { Core.Log("Couldn't read the display's refresh rate: " + e.Message); }
        }

        /// <summary>True when macOS Low Power Mode is on (NSProcessInfo.isLowPowerModeEnabled, macOS 12+). Main thread.</summary>
        public static bool LowPowerMode
        {
            get
            {
                try
                {
                    IntPtr pi = Objc.Send(Objc.Class("NSProcessInfo"), "processInfo");
                    return Objc.Responds(pi, "isLowPowerModeEnabled") && Objc.Bool(pi, "isLowPowerModeEnabled");
                }
                catch { return false; }
            }
        }
    }
}
