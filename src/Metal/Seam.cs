using System;
using System.Collections.Generic;
using System.Reflection;
using System.Runtime.InteropServices;
using HarmonyLib;
using OpenTK;
using OpenTK.Windowing.Common;
using OpenTK.Windowing.Desktop;
using OpenTK.Windowing.GraphicsLibraryFramework;

namespace MacDisplay.Metal
{
    /// <summary>
    /// Makes OpenTK (and so the game and every mod) render through libvsmetal instead of Apple's OpenGL. Run
    /// from the boot layer (MetalSwitch.OnBoot).
    /// The backend is initialised in the window constructor's PREFIX, before
    /// GLFW creates the window, so a backend that cannot start (no device, context init, identity, bindings) is undone
    /// there and the window is made with Apple's GL as if the feature were off; the Retina switch is a direct call from
    /// Core.RefreshScale (no compat patch); failures go to MetalSwitch, which records them and falls back.
    ///
    /// Patches (all on the game's own OpenTK 4.9.4 / GLFW 3.4 binaries, Harmony id "macdisplay.metal"):
    ///   NativeWindow..ctor(NativeWindowSettings)   prefix: backend init, bindings, API = NoAPI, SharedContext = null
    ///                                             postfix: vsm_window_attach, our Context, VSync
    ///   NativeWindow.Dispose(bool)                 prefix: vsm_window_detach; the last window also shuts the backend down
    ///   GLFW.GetProcAddress(string), GetProcAddressRaw(byte*)   prefix: vsm_get_proc_address, never GLFW
    ///   GLFW.SwapBuffers, SwapInterval, MakeContextCurrent, GetCurrentContext   prefix: the backend (vsimgui calls them)
    ///   GLFW.GetFramebufferSize, NativeWindow.FramebufferSizeCallback           the backend's framebuffer 0 size
    ///   ClientPlatformWindows.window_RenderFrame   finalizer: an exception while the start is still guarded -> fall back
    /// </summary>
    public static unsafe class Seam
    {
        public const string HarmonyId = "macdisplay.metal";
        public static bool Installed, Active, WindowAttached;
        public static readonly Dictionary<IntPtr, MetalGraphicsContext> Contexts = new Dictionary<IntPtr, MetalGraphicsContext>();
        public static MetalGraphicsContext MainContext;
        public static int BoundOurs, BoundNull;
        public static Action<string> Log = _ => { };
        public static string Colorspace;   // null = the backend's default ("window")
        static Native.LogCallback logCallback; // kept alive for the dylib
        static Harmony harmony;
        static bool backendReady, shutDown;
        static readonly FieldInfo ContextField =
            typeof(NativeWindow).GetField("<Context>k__BackingField", BindingFlags.Instance | BindingFlags.NonPublic);
        static readonly string[] GlClasses = { "ES11", "ES20", "ES30", "OpenGL", "OpenGL4" };

        /// <summary>Applies the patches. Throws (with everything undone) when the backend must not be used.</summary>
        public static void Install(int logLevel)
        {
            if (Installed) return;
            Installed = true;
            if (Native.vsm_api_version() != Native.ExpectedApiVersion)
                throw new MetalFailure($"the Metal library has API version {Native.vsm_api_version()}, this boot layer expects {Native.ExpectedApiVersion}");
            MetalSwitch.Inject("device");
            if (Native.vsm_enabled() == 0) throw new MetalFailure("no Metal device is available (or VSMETAL_DISABLE is set)");

            harmony = new Harmony(HarmonyId);
            try
            {
                MetalSwitch.Inject("patch");
                var ctor = AccessTools.Constructor(typeof(NativeWindow), new[] { typeof(NativeWindowSettings) });
                harmony.Patch(ctor, prefix: M(nameof(WindowCtorPrefix)), postfix: M(nameof(WindowCtorPostfix)));
                harmony.Patch(AccessTools.Method(typeof(NativeWindow), "Dispose", new[] { typeof(bool) }), prefix: M(nameof(WindowDisposePrefix)));
                harmony.Patch(AccessTools.Method(typeof(GLFW), nameof(GLFW.GetProcAddress)), prefix: M(nameof(GetProcPrefix)));
                harmony.Patch(AccessTools.Method(typeof(GLFW), nameof(GLFW.GetProcAddressRaw)), prefix: M(nameof(GetProcRawPrefix)));
                harmony.Patch(AccessTools.Method(typeof(GLFW), nameof(GLFW.SwapBuffers)), prefix: M(nameof(GlfwSwapBuffersPrefix)));
                harmony.Patch(AccessTools.Method(typeof(GLFW), nameof(GLFW.SwapInterval)), prefix: M(nameof(GlfwSwapIntervalPrefix)));
                harmony.Patch(AccessTools.Method(typeof(GLFW), nameof(GLFW.MakeContextCurrent)), prefix: M(nameof(GlfwMakeContextCurrentPrefix)));
                harmony.Patch(AccessTools.Method(typeof(GLFW), nameof(GLFW.GetCurrentContext)), prefix: M(nameof(GlfwGetCurrentContextPrefix)));
                harmony.Patch(AccessTools.Method(typeof(GLFW), nameof(GLFW.GetFramebufferSize)), prefix: M(nameof(GlfwGetFramebufferSizePrefix)));
                harmony.Patch(AccessTools.Method(typeof(NativeWindow), "FramebufferSizeCallback"), prefix: M(nameof(FramebufferSizeCallbackPrefix)));
                var rf = AccessTools.Method(typeof(Vintagestory.Client.NoObf.ClientPlatformWindows), "window_RenderFrame");
                if (rf == null) throw new MissingMethodException("ClientPlatformWindows.window_RenderFrame");
                harmony.Patch(rf, finalizer: M(nameof(RenderFrameFinalizer)));
#if DEBUG_AIDS
                harmony.Patch(rf, prefix: M(nameof(RenderFrameTestPrefix)));
#endif
                if (ContextField == null) throw new MissingFieldException("NativeWindow.<Context>k__BackingField");
            }
            catch (Exception e)
            {
                Undo();
                throw new MetalFailure("a game method could not be patched (" + e.Message + ")");
            }
            // the game's crash reporter leaves through WindowExit (the clean exit path); note the crash first so
            // the session guard does not take it for a clean end. Optional: without it a caught crash looks clean.
            try
            {
                var crash = AccessTools.Method(AccessTools.TypeByName("Vintagestory.ClientNative.CrashReporter"), "Crash", new[] { typeof(Exception) });
                if (crash != null) harmony.Patch(crash, prefix: M(nameof(CrashPrefix)));
                else Log("warn: CrashReporter.Crash not found; a crash the game catches is recorded as a clean end");
            }
            catch (Exception e) { Log("warn: CrashReporter.Crash not patched (" + e.Message + ")"); }
            // WindowExit is where the game's own quit, its SIGTERM/SIGINT handler and its crash reporter all end
            // (Environment.Exit, no window Dispose): the session is recorded there
            try
            {
                var we = AccessTools.Method(typeof(Vintagestory.Client.NoObf.ClientPlatformWindows), "WindowExit");
                if (we != null) harmony.Patch(we, prefix: M(nameof(WindowExitPrefix)));
                else Log("warn: ClientPlatformWindows.WindowExit not found; a quit by signal may look like a kill");
            }
            catch (Exception e) { Log("warn: WindowExit not patched (" + e.Message + ")"); }
            Native.vsm_set_log_level(logLevel);
            logCallback = (level, line, user) => Log((level == 0 ? "error: " : level == 1 ? "warn: " : "") + Marshal.PtrToStringUTF8(line));
            Native.vsm_set_log_callback(Marshal.GetFunctionPointerForDelegate(logCallback), IntPtr.Zero);
            Active = true;
        }

        /// <summary>Removes every patch of the seam (before the first window: Apple's GL is then fully in place).</summary>
        static void Undo()
        {
            try { harmony?.UnpatchAll(HarmonyId); } catch { }
            Active = false;
        }

        static HarmonyMethod M(string name) => new HarmonyMethod(typeof(Seam), name);

        // ------------------------------------------------------------------------------------------- the window

        static void WindowCtorPrefix(NativeWindowSettings __0)
        {
            if (!Active) return;
            if (!backendReady)
            {
                // Everything that can fail without a window happens here, while falling back is still free: the window
                // is not made yet, and OpenTK will load Apple's GL tables itself if we leave the API alone.
                try
                {
                    MetalSwitch.Inject("init");
                    if (Native.vsm_context_init() != 0) throw new MetalFailure("the Metal renderer could not create its device and context");
                    Identity.Apply(null, Log);
                    if (Colorspace != null) Native.vsm_set_colorspace(Colorspace);
                    LoadAllBindings();
                    backendReady = true;
                }
                catch (Exception e)
                {
                    Undo();
                    try { Native.vsm_context_shutdown(); } catch { }
                    MetalSwitch.Failed(e is MetalFailure ? e.Message : "starting the Metal renderer failed: " + e.Message, e, relaunch: false);
                    return; // the window is made with Apple's GL
                }
            }
            __0.API = ContextAPI.NoAPI;   // GLFW makes a plain window; OpenGL.framework is never initialised
            __0.SharedContext = null;     // GLFW refuses a share window without a context; every window shares our objects anyway
        }

        static void WindowCtorPostfix(NativeWindow __instance, NativeWindowSettings __0)
        {
            if (!Active || __0.API != ContextAPI.NoAPI) return;
            try { OnWindowCreated(__instance, __0); }
            catch (Exception e)
            {
                // The window exists without a GL context: this process cannot switch to Apple's GL any more.
                MetalSwitch.Failed(e is MetalFailure ? e.Message : "the game window could not be set up for Metal: " + e.Message, e, relaunch: true);
            }
        }

        static void OnWindowCreated(NativeWindow window, NativeWindowSettings settings)
        {
            Window* w = window.WindowPtr;
            bool first = MainContext == null;
            if (first) MetalSwitch.Inject("attach");
            var desc = new Native.VsmWindowDesc
            {
                NsWindow = GLFW.GetCocoaWindow(w),
                NsView = GLFW.GetCocoaView(w),
                NsglContext = IntPtr.Zero,
                GlfwWindow = (IntPtr)w,
                DepthBits = settings.DepthBits ?? 24,
                StencilBits = settings.StencilBits ?? 8,
            };
            if (Native.vsm_window_attach(ref desc) != 0) throw new MetalFailure("the Metal renderer could not attach to the game window");
            Native.vsm_make_current((IntPtr)w);
            var context = new MetalGraphicsContext((IntPtr)w);
            Contexts[(IntPtr)w] = context;
            if (first) { MainContext = context; WindowAttached = true; }
            ContextField.SetValue(window, context);
            window.VSync = settings.Vsync; // NoAPI skipped it
            Native.vsm_window_get_framebuffer_size((IntPtr)w, out int fw, out int fh, out double scale);
            Log($"window {Contexts.Count} attached: {fw}x{fh} px, scale {scale}, vsync {settings.Vsync}; GL tables ours={BoundOurs} null={BoundNull}");
        }

        static void LoadAllBindings()
        {
            Assembly graphics = typeof(OpenTK.Graphics.OpenGL.GL).Assembly;
            foreach (string ns in GlClasses)
            {
                Type t = graphics.GetType("OpenTK.Graphics." + ns + ".GL");
                MethodInfo load = t?.GetMethod("LoadBindings", BindingFlags.Static | BindingFlags.Public, null, new[] { typeof(IBindingsContext) }, null);
                if (load == null) continue;
                var ctx = new MetalBindingsContext();
                load.Invoke(null, new object[] { ctx });
                BoundOurs += ctx.Ours;
                BoundNull += ctx.Null;
            }
        }

        static void WindowDisposePrefix(NativeWindow __instance)
        {
            IntPtr w = (IntPtr)__instance.WindowPtr;
            if (w == IntPtr.Zero || !Contexts.Remove(w)) return;
            try
            {
                Native.vsm_window_detach(w);
                if (Contexts.Count == 0) Shutdown("the last window closed");
            }
            catch (Exception e) { Log("detach: " + e.Message); }
        }

        /// <summary>
        /// Waits for the GPU and releases every Metal object before the process goes (main thread). Called when the
        /// last window is disposed, from the game's own exit path, and when a SIGTERM is turned into the game's exit.
        /// </summary>
        public static void Shutdown(string why)
        {
            if (shutDown || !backendReady) return;
            shutDown = true;
            var t0 = System.Diagnostics.Stopwatch.StartNew();
            try
            {
                Native.vsm_get_stats(out Native.VsmStats st);
                Native.vsm_context_shutdown();
                Log($"shut down ({why}) in {t0.Elapsed.TotalMilliseconds:0} ms: {st.Frames} frames, {st.Presented} presented, {st.NilDrawables} nil drawables, {st.UnimplementedCalls} unimplemented calls, {st.GlErrors} GL errors");
            }
            catch (Exception e) { Log("shutdown: " + e.Message); }
            MetalSwitch.OnCleanExit();
        }

        // ----------------------------------------------------------------------------------------------- binding

        static bool GetProcPrefix(string procName, ref IntPtr __result)
        {
            if (!Active) return true;
            __result = procName == null ? IntPtr.Zero : Native.vsm_get_proc_address(procName);
            return false;
        }

        static bool GetProcRawPrefix(byte* procName, ref IntPtr __result)
        {
            if (!Active) return true;
            __result = procName == null ? IntPtr.Zero : Native.vsm_get_proc_address(procName);
            return false;
        }

        // --------------------------------------------------------------- direct GLFW context calls (vsimgui, mods)

        static bool GlfwSwapBuffersPrefix(Window* window)
        {
            if (!WindowAttached) return true;
            if (Contexts.TryGetValue((IntPtr)window, out MetalGraphicsContext c)) c.SwapBuffers();
            return false;
        }

        static bool GlfwSwapIntervalPrefix(int interval)
        {
            if (!WindowAttached) return true;
            if (Contexts.TryGetValue(Native.vsm_get_current(), out MetalGraphicsContext c)) c.SwapInterval = interval;
            return false;
        }

        static bool GlfwMakeContextCurrentPrefix(Window* window)
        {
            if (!WindowAttached) return true;
            if (window == null) Native.vsm_make_current(IntPtr.Zero);
            else if (Contexts.TryGetValue((IntPtr)window, out MetalGraphicsContext c)) c.MakeCurrent();
            return false;
        }

        static bool GlfwGetCurrentContextPrefix(ref Window* __result)
        {
            if (!WindowAttached) return true;
            __result = (Window*)Native.vsm_get_current();
            return false;
        }

        // ------------------------------------------------------------------------------------- framebuffer size

        static bool GlfwGetFramebufferSizePrefix(Window* window, ref int width, ref int height)
        {
            if (Contexts.ContainsKey((IntPtr)window) && Native.vsm_window_get_framebuffer_size((IntPtr)window, out int w, out int h, out _) == 0)
            {
                width = w;
                height = h;
                return false;
            }
            return true;
        }

        static void FramebufferSizeCallbackPrefix(Window* window, ref int width, ref int height)
        {
            if (Contexts.ContainsKey((IntPtr)window) && Native.vsm_window_get_framebuffer_size((IntPtr)window, out int w, out int h, out _) == 0)
            {
                width = w;
                height = h;
            }
        }

        // ------------------------------------------------------------------------------------- first frames guard

#if DEBUG_AIDS
        static int testFrames;
        static void RenderFrameTestPrefix()
        {
            if (WindowAttached && ++testFrames == 30) MetalSwitch.Inject("frame");
        }
#endif

        static void WindowExitPrefix(string __0)
        {
            try { MetalSwitch.OnGameExit(__0); } catch { }
        }

        static void CrashPrefix(Exception __0)
        {
            try { MetalSwitch.NoteCrash(__0, "the game's crash reporter"); } catch { }
        }

        static Exception RenderFrameFinalizer(Exception __exception)
        {
            if (__exception == null || !WindowAttached) return __exception;
            // past the start guard, an exception out of a frame ends the game (it unwinds through the window's
            // Dispose before the crash reporter sees it): remembered so that end is not recorded as clean
            if (!MetalSwitch.Guarding) { try { MetalSwitch.NotePendingCrash(__exception); } catch { } return __exception; }
            MetalSwitch.Failed("the game hit an error in its first frames on Metal: " + __exception.GetType().Name + ": " + __exception.Message, __exception, relaunch: true);
            return null; // we are restarting on Apple's GL
        }

        // ----------------------------------------------------------------------------------- for Mac Essentials

        /// <summary>The Retina switch under Metal (Core.RefreshScale): framebuffer 0 at the screen's density or at 1x.</summary>
        public static void SetBackingScale(bool hiDpi)
        {
            if (MainContext == null) return;
            Native.vsm_window_set_backing_scale(MainContext.WindowPtr, hiDpi ? 0 : 1.0);
        }
    }

    /// <summary>A reason the Metal renderer cannot be used, in words for the player.</summary>
    public class MetalFailure : Exception
    {
        public MetalFailure(string msg) : base(msg) { }
    }
}
