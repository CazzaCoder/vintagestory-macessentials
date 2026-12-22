using System;
using System.Collections.Generic;
using System.IO;
using System.Reflection;
using OpenTK.Mathematics;
using OpenTK.Windowing.Common;
using OpenTK.Windowing.Desktop;
using OpenTK.Windowing.GraphicsLibraryFramework;
using Vintagestory.API.Config;
using Vintagestory.Client;
using Vintagestory.Client.NoObf;

namespace MacDisplay
{
    public enum WinMode { Windowed, NativeFullscreen, Borderless, Exclusive }

    /// <summary>
    /// All display state and window operations. One copy of this class is "active" per process: the boot copy
    /// (MacDisplay.Boot.dll, loaded by the .NET startup hook before the window exists) if installed, otherwise
    /// the mod's own copy, which starts late (when a world loads) and can't do Retina.
    /// </summary>
    public static class Core
    {
        public const string HarmonyId = "local.macdisplay";

        // --- state read by the patched game code (keep these cheap)
        public static bool Initialized;
        public static bool IsBoot;
        public static bool HiDpi;          // GL surface is at Retina density and the game is told pixel sizes
        public static float Backing = 1f;  // NSWindow backingScaleFactor (only used while HiDpi)
        public static float SafeTopPx;     // GUI inset that keeps HUD/dialogs out from under the notch
        public static double NotchLeftPx, NotchRightPx; // window x span (GUI px) the inset applies to
        public static WinMode Mode = WinMode.Windowed;

        /// <summary>Game versions this build was tested on. Retina (which depends on the game's internals) stays
        /// off on others until the mod is updated, unless settings.json has AllowUntestedGameVersion.</summary>
        public const string TestedSeries = "1.22.";
        public static string RetinaBlockedReason;

        static string gameVersion;
        public static string GameVersion => gameVersion ??= ReadGameVersion();
        public static bool GameTested => GameVersion.StartsWith(TestedSeries) || S.AllowUntestedGameVersion;

        static string ReadGameVersion()
        {
#if DEBUG_AIDS
            string fake = Environment.GetEnvironmentVariable("MACDISPLAY_FAKE_GAMEVERSION");
            if (!string.IsNullOrEmpty(fake)) return fake;
#endif
            // Read the value from the loaded assembly; a const would be baked into this DLL at compile time.
            try { return (string)typeof(Vintagestory.API.Config.GameVersion).GetField("ShortGameVersion").GetValue(null); }
            catch { return "unknown"; }
        }

        public static void BlockRetina(string reason)
        {
            RetinaBlockedReason = reason;
            Log("Retina rendering off: " + reason);
        }

        public static string DataPath;
        public static Settings S = new Settings();
        public static NativeWindow Window;
        public static int PendingGameMode = -1; // window mode deferred from startup (boot only)

        static readonly List<(long due, Action act)> deferred = new List<(long, Action)>();
        static Vector2i savedWindowedSize = new Vector2i(1280, 850);
        static Vector2i? savedWindowedPos;
        static bool inResize, waitingForShaders;
        static string bootLog;

        /// <summary>Tells builds of the same version apart in bug reports: the start of this DLL's module id, which the
        /// compiler makes from its content (Deterministic in Directory.Build.props).</summary>
        public static string BuildId => typeof(Core).Module.ModuleVersionId.ToString("N").Substring(0, 8);

        // ---------------------------------------------------------------- logging
        public static void Log(string msg)
        {
            try
            {
                var logger = ScreenManager.Platform?.Logger;
                // msg goes in as an argument: braces in it would otherwise break the format string
                if (logger != null) { logger.Notification("[MacEssentials] {0}", msg); return; }
            }
            catch { }
            try
            {
                if (bootLog == null && DataPath != null) bootLog = Path.Combine(Settings.Dir(DataPath), "boot.log");
                if (bootLog != null)
                {
                    Directory.CreateDirectory(Path.GetDirectoryName(bootLog));
                    File.AppendAllText(bootLog, DateTime.Now.ToString("s") + " " + msg + "\n");
                }
            }
            catch { }
        }

        // ---------------------------------------------------------------- main-thread scheduling
        public static void Defer(int ms, Action a) { lock (deferred) deferred.Add((Environment.TickCount64 + ms, a)); }

        /// <summary>Called every rendered frame on the main thread.</summary>
        public static void Tick()
        {
            UpscaleHint.Tick(); // the one-time low-frame-rate suggestion (cheap unless a window of play is due)
            if (Initialized) { try { CheckScreen(); } catch (Exception e) { Log("CheckScreen: " + e.Message); nextScreenCheck = long.MaxValue; } }
            if (deferred.Count == 0) return;
            List<Action> due = null;
            lock (deferred)
            {
                long now = Environment.TickCount64;
                for (int i = deferred.Count - 1; i >= 0; i--)
                {
                    if (deferred[i].due > now) continue;
                    (due ??= new List<Action>()).Insert(0, deferred[i].act);
                    deferred.RemoveAt(i);
                }
            }
            if (due == null) return;
            foreach (var a in due)
            {
                try { a(); } catch (Exception e) { Log("Deferred action failed: " + e); }
            }
        }

        // ---------------------------------------------------------------- native handles
        public static unsafe IntPtr NSWindow =>
            Window == null || Window.WindowPtr == null ? IntPtr.Zero : GLFW.GetCocoaWindow(Window.WindowPtr);
        static IntPtr NSView => Objc.Send(NSWindow, "contentView");
        static IntPtr NSScreen => Objc.Send(NSWindow, "screen");
        static IntPtr NSApp => Objc.Send(Objc.Class("NSApplication"), "sharedApplication");
        const ulong StyleFullScreen = 1UL << 14;

        public static bool InNativeFullscreen => (Objc.Long(NSWindow, "styleMask") & (long)StyleFullScreen) != 0;
        public static unsafe bool InExclusive => Window != null && GLFW.GetWindowMonitor(Window.WindowPtr) != null;

        public static CGRect ScreenFrame => Objc.Rect(NSScreen, "frame");
        public static double NotchInsetPt => Objc.Insets(NSScreen, "safeAreaInsets").Top;
        public static double BackingNow => Objc.Double(NSWindow, "backingScaleFactor");

        // ---------------------------------------------------------------- scale (Retina)
        /// <summary>Puts the GL surface at the density the settings ask for, and tells the game.</summary>
        public static void RefreshScale(bool forceResize = false)
        {
            if (NSWindow == IntPtr.Zero) return;
            double backing = BackingNow;
            bool want = S.Retina && RetinaBlockedReason == null && backing > 1.01;
            IntPtr view = NSView;
            if (Objc.Bool(view, "wantsBestResolutionOpenGLSurface") != want)
            {
                Objc.Call(view, "setWantsBestResolutionOpenGLSurface:", want);
                Objc.Call(Objc.Send(Objc.Class("NSOpenGLContext"), "currentContext"), "update");
            }
            bool changed = want != HiDpi || (want && Math.Abs(Backing - backing) > 0.01);
            HiDpi = want;
            Backing = want ? (float)backing : 1f;
            Metal.MetalSwitch.OnScale(HiDpi); // under Metal, framebuffer 0's density is the backend's
            if (changed)
            {
                Log($"Retina rendering {(HiDpi ? "on" : "off")} (backing {backing}x, framebuffer {Window.FramebufferSize})");
                ApplyGuiScale();
            }
            if (changed || forceResize) Defer(0, ForceResize);
        }

        /// <summary>Re-lays out every dialog: the main menu's and, in a world, the game's own (a separate list).</summary>
        public static void RecomposeAll()
        {
            try { ScreenManager.GuiComposers?.MarkAllDialogsForRecompose(); } catch { }
            try { (World.Api?.World as ClientMain)?.GuiComposers?.MarkAllDialogsForRecompose(); } catch { }
        }

        public static void ApplyGuiScale()
        {
            RuntimeEnv.GUIScale = ClientSettings.GUIScale * (HiDpi ? Backing : 1f);
            RecomposeAll();
        }

        static FieldInfo currentScreen, shadersLoaded;
        /// <summary>
        /// True while the startup loading screen hasn't finished loading shaders. A resize in that window makes the
        /// game rebuild its framebuffers and then draw with a half-initialised GUI shader, which crashes vanilla
        /// (KeyNotFoundException 'lightPosition'), so window changes wait until it's over.
        /// </summary>
        public static bool ShadersPending
        {
            get
            {
                try
                {
                    var sm = ClientProgram.screenManager;
                    if (sm == null) return false;
                    currentScreen ??= typeof(ScreenManager).GetField("CurrentScreen", BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public);
                    object cur = currentScreen?.GetValue(sm);
                    if (cur == null || cur.GetType().Name != "GuiScreenLoadingGame") return false;
                    shadersLoaded ??= cur.GetType().GetField("shadersLoaded", BindingFlags.Instance | BindingFlags.NonPublic);
                    return shadersLoaded != null && !(bool)shadersLoaded.GetValue(cur);
                }
                catch { return false; }
            }
        }

        static MethodInfo windowResize;
        /// <summary>Runs the game's own resize handling (rebuilds framebuffers, re-lays out the GUI).</summary>
        public static void ForceResize()
        {
            if (ShadersPending) { Defer(200, ForceResize); return; }
            var plat = ScreenManager.Platform as ClientPlatformWindows;
            if (plat == null) return;
            windowResize ??= typeof(ClientPlatformWindows).GetMethod("Window_Resize", BindingFlags.Instance | BindingFlags.NonPublic);
            windowResize?.Invoke(plat, null);
        }

        /// <summary>Called by the patched Window_Resize before the game reads the new size.</summary>
        public static void OnResize()
        {
            if (inResize) return;
            inResize = true;
            try
            {
                RefreshScale();
                RefreshSafeArea();
                if (Mode == WinMode.NativeFullscreen && !InNativeFullscreen && !InExclusive)
                    Mode = WinMode.Windowed; // left fullscreen through the green button / Ctrl-Cmd-F
                if (Mode == WinMode.Windowed && InNativeFullscreen)
                    Mode = WinMode.NativeFullscreen; // entered through the green button
            }
            finally { inResize = false; }
        }

        // ---------------------------------------------------------------- notch safe area
        /// <summary>
        /// Works out how far dialogs that would sit under the notch get pushed down, and which horizontal span
        /// counts as "under the notch". Only applies while the picture reaches the top of the screen.
        /// Displays without a notch (external monitors, older Macs) report no safe-area inset, so nothing moves
        /// unless the player set their own top padding.
        /// </summary>
        public static void RefreshSafeArea()
        {
            float px = 0;
            double left = 0, right = 0;
            if (S.HudBelowNotch && NSWindow != IntPtr.Zero)
            {
                CGRect wf = Objc.Rect(NSWindow, "frame"), sf = ScreenFrame;
                bool atTop = wf.MaxY >= sf.MaxY - 0.5;
                double notch = NotchInsetPt;
                double pt = S.TopPaddingPt >= 0 ? S.TopPaddingPt : notch;
                if (atTop && pt > 0)
                {
                    float scale = HiDpi ? Backing : 1f;
                    px = (float)Math.Ceiling(pt * scale);
                    if (notch > 0 && NotchSpanPt(out double l, out double r))
                    {
                        const double margin = 8; // a little clearance either side of the notch
                        left = (l - margin + sf.X - wf.X) * scale;
                        right = (r + margin + sf.X - wf.X) * scale;
                    }
                    else { left = double.NegativeInfinity; right = double.PositiveInfinity; }
                }
            }
            if (Math.Abs(px - SafeTopPx) > 0.1f || left != NotchLeftPx || right != NotchRightPx)
            {
                SafeTopPx = px;
                NotchLeftPx = left;
                NotchRightPx = right;
                Log(px <= 0 ? "GUI safe area: none"
                    : double.IsInfinity(left) ? $"GUI safe area: {px} px across the whole top edge"
                    : $"GUI safe area: {px} px for dialogs between x {left:0} and {right:0} px");
                RecomposeAll();
            }
        }

        /// <summary>The notch's left and right edges in screen-local points, from the usable strips beside it (macOS 12+).</summary>
        static bool NotchSpanPt(out double left, out double right)
        {
            left = right = 0;
            IntPtr scr = NSScreen;
            if (!Objc.Responds(scr, "auxiliaryTopLeftArea")) return false;
            CGRect l = Objc.Rect(scr, "auxiliaryTopLeftArea"), r = Objc.Rect(scr, "auxiliaryTopRightArea"), sf = ScreenFrame;
            if (l.W <= 0 || r.W <= 0) return false;
            double off = Math.Abs(r.X + r.W - sf.W) < 0.5 ? 0 : sf.X; // accept screen-local or global coordinates
            left = l.X + l.W - off;
            right = r.X - off;
            return right > left;
        }

        static string lastScreen;
        static long nextScreenCheck;

        /// <summary>Moving the window to another display changes density and whether there's a notch.</summary>
        static void CheckScreen()
        {
            long now = Environment.TickCount64;
            if (now < nextScreenCheck || NSWindow == IntPtr.Zero) return;
            nextScreenCheck = now + 500;
            Display.Poll(); // the refresh rate of the window's display (Display.RefreshHz)
            // compare what matters, not the NSScreen object (macOS hands out new ones for the same display)
            string scr = $"{ScreenFrame} {Objc.Double(NSScreen, "backingScaleFactor")} {NotchInsetPt}";
            if (scr == lastScreen) return;
            bool first = lastScreen == null;
            lastScreen = scr;
            if (first) return;
            Log($"Window is now on another display: {ScreenFrame}, notch inset {NotchInsetPt} pt");
            RefreshScale(forceResize: true);
            RefreshSafeArea();
        }

        // ---------------------------------------------------------------- window modes
        public static WinMode TargetFor(int gameMode) => gameMode switch
        {
            1 => S.FullscreenStyle == "borderless" ? WinMode.Borderless : WinMode.NativeFullscreen,
            2 => WinMode.Borderless,
            3 => WinMode.Exclusive,
            _ => WinMode.Windowed,
        };

        /// <summary>Entry point for the game's own window-mode setting (settings screen and F11).</summary>
        public static void ApplyGameMode(int gameMode)
        {
            ClientSettings.GameWindowMode = gameMode;
            TransitionTo(TargetFor(gameMode));
        }

        public static WinMode Detect()
        {
            if (InExclusive) return WinMode.Exclusive;
            if (InNativeFullscreen) return WinMode.NativeFullscreen;
            return Mode == WinMode.Borderless ? WinMode.Borderless : WinMode.Windowed;
        }

        public static void TransitionTo(WinMode target)
        {
            if (Window == null) return;
            if (ShadersPending)
            {
                if (!waitingForShaders) Log($"Waiting for the game to finish loading shaders before switching to {target}");
                waitingForShaders = true;
                Defer(200, () => TransitionTo(target));
                return;
            }
            waitingForShaders = false;
            WinMode cur = Detect();
            Log($"Window mode {cur} -> {target}");
            if (cur == WinMode.Windowed) SaveWindowedFrame();

            if (cur == WinMode.NativeFullscreen && target != WinMode.NativeFullscreen)
            {
                Objc.CallPtr(NSWindow, "toggleFullScreen:", IntPtr.Zero);
                Defer(900, () => Enter(target)); // let the exit animation finish first
                return;
            }
            if (cur == WinMode.Exclusive && target != WinMode.Exclusive)
            {
                LeaveExclusive();
                Defer(400, () => Enter(target)); // display mode switch back to the desktop
                return;
            }
            if (cur == WinMode.Borderless && target != WinMode.Borderless) LeaveBorderless();
            Enter(target);
        }

        static void Enter(WinMode target)
        {
            Mode = target;
            switch (target)
            {
                case WinMode.Windowed:
                    SetPresentation(0);
                    Window.WindowBorder = WindowBorder.Resizable;
                    RestoreWindowedFrame();
                    break;

                case WinMode.NativeFullscreen:
                    SetPresentation(0);
                    Window.WindowBorder = WindowBorder.Resizable;
                    // FullScreenPrimary | Managed: makes the window eligible for its own fullscreen Space
                    Objc.Call(NSWindow, "setCollectionBehavior:", (ulong)Objc.Long(NSWindow, "collectionBehavior") | (1UL << 7) | (1UL << 2));
                    if (!InNativeFullscreen) Objc.CallPtr(NSWindow, "toggleFullScreen:", IntPtr.Zero);
                    break;

                case WinMode.Borderless:
                    Window.WindowBorder = WindowBorder.Hidden;
                    // HideDock | HideMenuBar: only while the game is the active app; macOS restores them on Cmd-Tab
                    SetPresentation((1UL << 1) | (1UL << 3));
                    ApplyBorderlessFrame();
                    Defer(150, ApplyBorderlessFrame); // AppKit re-constrains once the menu bar is gone
                    break;

                case WinMode.Exclusive:
                    EnterExclusive();
                    break;
            }
            Defer(250, () => { RefreshScale(forceResize: true); RefreshSafeArea(); });
            DebugCapture.Request(2500, target.ToString());
        }

        static void SetPresentation(ulong opts) => Objc.Call(NSApp, "setPresentationOptions:", opts);

        public static void ApplyBorderlessFrame()
        {
            if (Mode != WinMode.Borderless) return;
            CGRect sf = ScreenFrame;
            double cut = S.UseNotchArea ? 0 : NotchInsetPt;
            Objc.Call(NSWindow, "setFrame:display:", new CGRect(sf.X, sf.Y, sf.W, sf.H - cut), true);
        }

        static void LeaveBorderless()
        {
            SetPresentation(0);
            Window.WindowBorder = WindowBorder.Resizable;
        }

        static void SaveWindowedFrame()
        {
            if (Window == null || Window.WindowState != WindowState.Normal || Mode != WinMode.Windowed) return;
            savedWindowedSize = Window.ClientSize;
            savedWindowedPos = Window.ClientLocation;
        }

        static void RestoreWindowedFrame()
        {
            Window.ClientSize = savedWindowedSize;
            if (savedWindowedPos.HasValue) Window.ClientLocation = savedWindowedPos.Value;
            else Window.CenterWindow();
        }

        /// <summary>The display the game window is on (the one it's fullscreen on, or the one under its centre).</summary>
        static unsafe Monitor* WindowMonitor()
        {
            var cur = GLFW.GetWindowMonitor(Window.WindowPtr);
            if (cur != null) return cur;
            GLFW.GetWindowPos(Window.WindowPtr, out int wx, out int wy);
            GLFW.GetWindowSize(Window.WindowPtr, out int ww, out int wh);
            int cx = wx + ww / 2, cy = wy + wh / 2;
            foreach (var m in GLFW.GetMonitors())
            {
                GLFW.GetMonitorPos(m, out int mx, out int my);
                var vm = GLFW.GetVideoMode(m);
                // monitor position is in points; the current mode is in pixels, so convert with the content scale
                GLFW.GetMonitorContentScale(m, out float sx, out float sy);
                int mw = (int)(vm->Width / Math.Max(sx, 1f)), mh = (int)(vm->Height / Math.Max(sy, 1f));
                if (cx >= mx && cx < mx + mw && cy >= my && cy < my + mh) return m;
            }
            return GLFW.GetPrimaryMonitor();
        }

        /// <summary>True if the display the window is on has a camera notch.</summary>
        public static bool ScreenHasNotch => NotchInsetPt > 0;

        public static unsafe List<VideoMode> ListModes()
        {
            var result = new List<VideoMode>();
            if (Window == null) return result;
            var mon = WindowMonitor();
            foreach (var m in GLFW.GetVideoModes(mon))
            {
                int i = result.FindIndex(x => x.Width == m.Width && x.Height == m.Height);
                if (i < 0) result.Add(m);
                else if (m.RefreshRate > result[i].RefreshRate) result[i] = m;
            }
            result.Sort((a, b) => (b.Width * b.Height).CompareTo(a.Width * a.Height));
            return result;
        }

        public static string ModeKey(VideoMode m) => $"{m.Width}x{m.Height}@{m.RefreshRate}";

        static FieldInfo otkWindowState;
        static unsafe void EnterExclusive()
        {
            var modes = ListModes();
            if (modes.Count == 0) return;
            VideoMode pick = modes[0];
            foreach (var m in modes) if (ModeKey(m) == S.ExclusiveMode) pick = m;
            if (!S.UseNotchArea && ScreenHasNotch && string.IsNullOrEmpty(S.ExclusiveMode))
            {
                // prefer the largest mode that stops below the notch (16:10 on the 16" panel)
                foreach (var m in modes) if (Math.Abs((double)m.Width / m.Height - 1.6) < 0.01) { pick = m; break; }
            }
            var mon = WindowMonitor();
            Window.WindowBorder = WindowBorder.Resizable;
            GLFW.SetWindowAttrib(Window.WindowPtr, WindowAttribute.AutoIconify, false);
            GLFW.SetWindowMonitor(Window.WindowPtr, mon, 0, 0, pick.Width, pick.Height, pick.RefreshRate);
            otkWindowState ??= typeof(NativeWindow).GetField("_windowState", BindingFlags.Instance | BindingFlags.NonPublic);
            otkWindowState?.SetValue(Window, WindowState.Fullscreen);
            Log($"Exclusive fullscreen at {ModeKey(pick)}");
        }

        static void LeaveExclusive()
        {
            // OpenTK's setter detaches from the monitor and restores the desktop display mode
            Window.WindowState = WindowState.Normal;
        }

        // ---------------------------------------------------------------- startup
        /// <summary>Boot only: the window has just been created (before the main menu draws).</summary>
        public static void OnWindowCreated(NativeWindow w)
        {
            Window = w;
            RefreshScale();
            Log($"Window created: client {w.ClientSize}, framebuffer {w.FramebufferSize}, backing {BackingNow}x");
        }

        /// <summary>Boot only: the platform is started; apply the deferred window mode and GUI scale.</summary>
        public static void OnPlatformStarted()
        {
            try
            {
                ClientSettings.Inst.AddWatcher<float>("guiScale", _ => ApplyGuiScale());
            }
            catch (Exception e) { Log("Couldn't watch guiScale: " + e.Message); }
            ApplyGuiScale();
            if (PendingGameMode > 0)
            {
                int gm = PendingGameMode;
                PendingGameMode = -1;
                Defer(50, () => ApplyGameMode(gm));
            }
            Defer(100, () => { RefreshScale(forceResize: true); RefreshSafeArea(); });
            DebugCapture.RunMenuScript();
        }

        /// <summary>No boot layer: started from the mod once a world loads.</summary>
        public static void InitLate()
        {
            DataPath = GamePaths.DataPath;
            S = Settings.Load(DataPath);
            Window = (ScreenManager.Platform as ClientPlatformWindows)?.window;
            try { Patches.ApplyCore(); }
            catch
            {
                Patches.UnpatchAll();
                throw;
            }
            Initialized = true;
            RefreshScale();
            Log("Started late (no boot layer): window modes and notch handling on, Retina needs the boot layer.");
            int gm = ClientSettings.GameWindowMode;
            if (gm != 0) Defer(300, () => ApplyGameMode(gm));
            else RefreshSafeArea();
        }

        public static string Describe()
        {
            if (Window == null) return "no window";
            var fb = Window.FramebufferSize;
            return $"{Mode}, {fb.X}x{fb.Y} px framebuffer, {(HiDpi ? $"Retina {Backing}x" : "1x")}, " +
                   $"render scale {ClientSettings.SSAA:0.###} ({(int)(fb.X * ClientSettings.SSAA)}x{(int)(fb.Y * ClientSettings.SSAA)}), " +
                   $"notch inset {SafeTopPx} px, {(IsBoot ? "boot layer active" : "no boot layer")}";
        }
    }
}
