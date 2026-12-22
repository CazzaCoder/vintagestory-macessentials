using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using System.Reflection.Emit;
using HarmonyLib;
using OpenTK.Mathematics;
using OpenTK.Windowing.Common;
using OpenTK.Windowing.Desktop;
using Vintagestory.API.Client;
using Vintagestory.Client;
using Vintagestory.Client.NoObf;

namespace MacDisplay
{
    /// <summary>Replacements the transpiler swaps in for OpenTK calls inside the game's platform code.</summary>
    public static class Hooks
    {
        // The game sizes framebuffers, viewports and the GUI from ClientSize (screen points). With a Retina
        // surface the real drawable is FramebufferSize (pixels), so the game is told that instead.
        public static Vector2i GetClientSize(NativeWindow w) => Core.HiDpi ? w.FramebufferSize : w.ClientSize;

        public static void SetClientSize(NativeWindow w, Vector2i v) =>
            w.ClientSize = Core.HiDpi ? new Vector2i((int)Math.Round(v.X / Core.Backing), (int)Math.Round(v.Y / Core.Backing)) : v;

        // Vanilla saves the window's outer size (title bar included) as screenWidth/Height but restores it as the
        // inner size, so a windowed game grows by the title bar's height on every launch. Save the inner size.
        public static Vector2i GetSavedSize(NativeWindow w) => w.ClientSize;

        /// <summary>
        /// Layout code that converts window pixels to GUI units divides by this. Vanilla reads the GUI-scale
        /// *setting*, which only matches the real scale at 1x; at Retina the real scale is setting x backing.
        /// </summary>
        public static float LayoutGuiScale() => ClientSettings.GUIScale * (Core.HiDpi ? Core.Backing : 1f);

        public static void SetMousePosition(NativeWindow w, Vector2 v) => w.MousePosition = Core.HiDpi ? v / Core.Backing : v;

        public static float MouseX(ref MouseMoveEventArgs e) => Core.HiDpi ? e.X * Core.Backing : e.X;
        public static float MouseY(ref MouseMoveEventArgs e) => Core.HiDpi ? e.Y * Core.Backing : e.Y;

        // Our fullscreen modes are ordinary windows to GLFW; report them as the game expects so it saves the
        // right window mode and F11 toggles back out.
        public static WindowState GetWindowState(NativeWindow w)
        {
            var s = w.WindowState;
            if (s == WindowState.Minimized) return s;
            switch (Core.Mode)
            {
                case WinMode.NativeFullscreen: return WindowState.Fullscreen;
                case WinMode.Borderless: return ClientSettings.GameWindowMode == 2 ? WindowState.Maximized : WindowState.Fullscreen;
                default: return s;
            }
        }
    }

    public static class Patches
    {
        static Harmony harmony;
        static bool coreApplied;
        internal static Harmony H => harmony ??= new Harmony(Core.HarmonyId);

        // ------------------------------------------------------------ boot-only: before the window exists
        public static void ApplyEarly()
        {
            var ctor = AccessTools.Constructor(typeof(GameWindowNative), new[] { typeof(GameWindowSettings), typeof(NativeWindowSettings) });
            H.Patch(ctor, prefix: new HarmonyMethod(typeof(Patches), nameof(WindowCtorPrefix)),
                          postfix: new HarmonyMethod(typeof(Patches), nameof(WindowCtorPostfix)));
            H.Patch(AccessTools.Method(typeof(ClientPlatformWindows), "Start"),
                postfix: new HarmonyMethod(typeof(Patches), nameof(PlatformStartPostfix)));
            DebugCapture.PatchEarly(H); // debug builds only: test runs start offline
            QuitSignal.Apply(H);        // quit signals on the main thread (both renderers)
        }

        /// <summary>
        /// Every fullscreen-ish mode starts as a plain window: GLFW's exclusive fullscreen would switch the Mac's
        /// display to the nearest low-res mode (1920x1200) first. The real mode is applied once the platform starts.
        /// </summary>
        static void WindowCtorPrefix(NativeWindowSettings nativeWindowSettings)
        {
            try
            {
                if (!Core.Initialized) return;
                int gm = ClientSettings.GameWindowMode;
                if (gm == 0) return;
                Core.PendingGameMode = gm;
                nativeWindowSettings.WindowState = WindowState.Normal;
                nativeWindowSettings.WindowBorder = WindowBorder.Resizable;
                Core.Log($"Startup window mode {gm} deferred until the platform starts");
            }
            catch (Exception e) { Core.Log("WindowCtorPrefix: " + e); }
        }

        static void WindowCtorPostfix(GameWindowNative __instance)
        {
            try { Core.OnWindowCreated(__instance); }
            catch (Exception e) { Core.Log("WindowCtorPostfix: " + e); }
        }

        static void PlatformStartPostfix()
        {
            if (!Core.Initialized) return;
            try { Core.OnPlatformStarted(); }
            catch (Exception e) { Core.Log("PlatformStartPostfix: " + e); }
        }

        // ------------------------------------------------------------ everything else (boot or late)
        /// <summary>Returns how many platform methods couldn't be transpiled (Retina sizing is unsafe if any).</summary>
        public static int ApplyCore()
        {
            QuitSignal.Apply(H); // no-op if ApplyEarly did it (no boot layer: patched here)
            if (coreApplied) return 0;
            coreApplied = true;

            var transpiler = new HarmonyMethod(typeof(Patches), nameof(SwapWindowCalls));
            int n = 0, failed = 0;
            foreach (var m in TranspileTargets())
            {
                try { H.Patch(m, transpiler: transpiler); n++; }
                catch (Exception e) { failed++; Core.Log($"Couldn't transpile {m.DeclaringType?.Name}.{m.Name}: {e.Message}"); }
            }
            Core.Log($"Transpiled {n} platform methods for Retina sizing and window-state reporting");

            // Main-menu screens, the settings screen and a few HUD bits size themselves with the GUI-scale setting
            // instead of the effective scale: at Retina every menu came out twice the window's size.
            var guiScaleT = new HarmonyMethod(typeof(Patches), nameof(SwapGuiScale));
            int gs = 0;
            foreach (var m in GuiScaleReaders())
            {
                try { H.Patch(m, transpiler: guiScaleT); gs++; }
                catch (Exception e) { failed++; Core.Log($"Couldn't transpile {m.DeclaringType?.Name}.{m.Name}: {e.Message}"); }
            }
            Core.Log($"Transpiled {gs} GUI layout methods to use the effective GUI scale");
            DebugCapture.PatchDebug(H); // test aids only; empty in release builds
            ShaderRepair.Apply(H); // Apple's GL rejects three vanilla shaders that other drivers accept
            Uploads.Apply(H); // Apple's GL stalls on in-place buffer updates; chunk streaming and animated entities hit that
            CreditsFix.Apply(H); // vanilla bug at high GUI scales, hit at Retina: the credits list is one over-tall texture
            InputFix.Apply(H); // smooth-scroll apps step the hotbar twice per notch; camera jumps when menus close
            LiquidDepthRes.Apply(H); // vanilla: quarter-size liquid depth darkens sky beside falling water
            SsaoFormat.Apply(H); // Metal has no RGB32F render format; the SSAO pass ends a command buffer early
            CursorFix.Apply(H); // vanilla throws and catches an exception every frame for a cursor that was never loaded
            ShortcutGuard.Apply(H); // macOS takes Ctrl+Space (sprint + jump) and F11 before the game sees them
            ImGuiFix.Apply(H); // VSImGui (Config lib) clips its windows in points; at Retina the framebuffer is pixels
            Temporal.Temporal.Apply(H); // temporal upscaling: off by default, patches nothing until switched on
            Ledger.Ledger.Apply(H); // render optimisations: same picture, less GPU work (patches nothing while all are off)

            H.Patch(AccessTools.Method(typeof(ClientPlatformWindows), "Window_Resize"),
                prefix: new HarmonyMethod(typeof(Patches), nameof(ResizePrefix)));
            H.Patch(AccessTools.Method(typeof(ClientPlatformWindows), "window_RenderFrame"),
                prefix: new HarmonyMethod(typeof(Patches), nameof(RenderFramePrefix)),
                postfix: new HarmonyMethod(typeof(Patches), nameof(RenderFramePostfix)));
            var dm = AccessTools.Method(typeof(ClientPlatformWindows), "SetDirectMouseMode");
            if (dm != null) H.Patch(dm, prefix: new HarmonyMethod(typeof(Patches), nameof(DirectMousePrefix)));
            H.Patch(AccessTools.Method(typeof(GuiCompositeSettings), "SetWindowMode"),
                prefix: new HarmonyMethod(typeof(Patches), nameof(SetWindowModePrefix)));

            windowBoundsType = AccessTools.TypeByName("Vintagestory.Client.ElementWindowBounds");
            if (windowBoundsType != null)
            {
                var shorter = new HarmonyMethod(typeof(Patches), nameof(Shorter));
                foreach (var g in new[] { "OuterHeight", "InnerHeight" }) H.Patch(AccessTools.PropertyGetter(windowBoundsType, g), postfix: shorter);
                H.Patch(AccessTools.PropertyGetter(windowBoundsType, "OuterHeightInt"), postfix: new HarmonyMethod(typeof(Patches), nameof(ShorterInt)));
                H.Patch(AccessTools.Method(typeof(ElementBounds), nameof(ElementBounds.CalcWorldBounds)),
                    postfix: new HarmonyMethod(typeof(Patches), nameof(CalcWorldBoundsPostfix)));
            }
            else Core.Log("ElementWindowBounds not found; notch safe area unavailable");
            return failed;
        }

        public static void UnpatchAll()
        {
            try { H.UnpatchAll(Core.HarmonyId); } catch { }
            QuitSignal.Unpatched(); // its prefix went with the others
        }

        static void ResizePrefix()
        {
            try { Core.OnResize(); } catch (Exception e) { Core.Log("OnResize: " + e); }
        }

        static void RenderFramePrefix() => DebugCapture.FrameStart();
        static void RenderFramePostfix() { DebugCapture.FrameEnd(); QuitSignal.OnFrame(); Core.Tick(); }

        static bool SetWindowModePrefix(int mode)
        {
            if (!Core.Initialized || Core.Window == null) return true;
            try { Core.ApplyGameMode(mode); return false; }
            catch (Exception e) { Core.Log("SetWindowMode: " + e); return true; }
        }

        /// <summary>
        /// "Direct mouse mode" asks GLFW for raw mouse motion, which macOS doesn't have: GLFW just logs
        /// "Raw mouse motion is not supported on this system" every time. Skip it and keep the setting off.
        /// </summary>
        static bool DirectMousePrefix(bool enabled)
        {
            try
            {
                if (enabled && ClientSettings.DirectMouseMode)
                {
                    ClientSettings.DirectMouseMode = false;
                    Core.Log("Direct mouse mode isn't available on macOS; turned it off");
                }
            }
            catch { }
            return false;
        }

        // ------------------------------------------------------------ notch safe area
        // Each top-level dialog is laid out as normal first. Only one that reaches into the top strip *and*
        // overlaps the notch horizontally is laid out again in the window minus the strip and moved down, so
        // things beside the notch (the main menu's sidebar, corner HUD) keep the full height of the screen.
        static Type windowBoundsType;
        [ThreadStatic] static bool belowNotchLayout;

        static void Shorter(ref double __result) { if (belowNotchLayout) __result -= Core.SafeTopPx; }
        static void ShorterInt(ref int __result) { if (belowNotchLayout) __result -= (int)Core.SafeTopPx; }

        static void CalcWorldBoundsPostfix(ElementBounds __instance)
        {
            if (belowNotchLayout || Core.SafeTopPx <= 0) return;
            var parent = __instance.ParentBounds;
            if (parent == null || parent.GetType() != windowBoundsType) return;
            try
            {
                double top = __instance.absFixedY + __instance.absMarginY + __instance.absOffsetY;
                if (top >= Core.SafeTopPx) return;
                double x = __instance.absFixedX + __instance.absMarginX + __instance.absOffsetX;
                if (x + __instance.OuterWidth <= Core.NotchLeftPx || x >= Core.NotchRightPx) return;
                belowNotchLayout = true;
                __instance.MarkDirtyRecursive();
                __instance.CalcWorldBounds();
            }
            catch (Exception e) { Core.Log("Notch layout: " + e.Message); }
            finally { belowNotchLayout = false; }
            __instance.absOffsetY += Core.SafeTopPx;
        }

        // ------------------------------------------------------------ transpiler
        static readonly MethodInfo
            getClientSize = AccessTools.PropertyGetter(typeof(NativeWindow), nameof(NativeWindow.ClientSize)),
            setClientSize = AccessTools.PropertySetter(typeof(NativeWindow), nameof(NativeWindow.ClientSize)),
            getSize = AccessTools.PropertyGetter(typeof(NativeWindow), nameof(NativeWindow.Size)),
            setMousePos = AccessTools.PropertySetter(typeof(NativeWindow), nameof(NativeWindow.MousePosition)),
            getWindowState = AccessTools.PropertyGetter(typeof(NativeWindow), nameof(NativeWindow.WindowState)),
            getMouseX = AccessTools.PropertyGetter(typeof(MouseMoveEventArgs), nameof(MouseMoveEventArgs.X)),
            getMouseY = AccessTools.PropertyGetter(typeof(MouseMoveEventArgs), nameof(MouseMoveEventArgs.Y));

        static Dictionary<MethodInfo, MethodInfo> swaps;
        static Dictionary<MethodInfo, MethodInfo> Swaps => swaps ??= new Dictionary<MethodInfo, MethodInfo>
        {
            [getClientSize] = AccessTools.Method(typeof(Hooks), nameof(Hooks.GetClientSize)),
            [setClientSize] = AccessTools.Method(typeof(Hooks), nameof(Hooks.SetClientSize)),
            [getSize] = AccessTools.Method(typeof(Hooks), nameof(Hooks.GetSavedSize)),
            [setMousePos] = AccessTools.Method(typeof(Hooks), nameof(Hooks.SetMousePosition)),
            [getWindowState] = AccessTools.Method(typeof(Hooks), nameof(Hooks.GetWindowState)),
            [getMouseX] = AccessTools.Method(typeof(Hooks), nameof(Hooks.MouseX)),
            [getMouseY] = AccessTools.Method(typeof(Hooks), nameof(Hooks.MouseY)),
        };

        static IEnumerable<MethodBase> TranspileTargets()
        {
            var types = new List<Type> { typeof(ClientPlatformWindows) };
            var shot = AccessTools.TypeByName("Vintagestory.ClientNative.Screenshot");
            if (shot != null) types.Add(shot);
            types.AddRange(typeof(ClientPlatformWindows).GetNestedTypes(BindingFlags.Public | BindingFlags.NonPublic));

            const BindingFlags all = BindingFlags.Instance | BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly;
            foreach (var t in types)
            {
                foreach (MethodBase m in t.GetMethods(all).Cast<MethodBase>().Concat(t.GetConstructors(all)))
                {
                    if (m.IsAbstract || m.ContainsGenericParameters || m.GetMethodBody() == null) continue;
                    bool hit;
                    try { hit = PatchProcessor.GetOriginalInstructions(m).Any(i => i.operand is MethodInfo mi && Swaps.ContainsKey(mi)); }
                    catch { continue; }
                    if (hit) yield return m;
                }
            }
        }

        static readonly MethodInfo getGuiScaleSetting = AccessTools.PropertyGetter(typeof(ClientSettings), nameof(ClientSettings.GUIScale));
        static readonly MethodInfo layoutGuiScale = AccessTools.Method(typeof(Hooks), nameof(Hooks.LayoutGuiScale));

        // Readers that really mean the setting: the GUI-scale slider shows the user's value, and macOS sizes
        // mouse cursors in points, so the cursor keeps the setting's size.
        static readonly HashSet<string> KeepSettingIn = new HashSet<string> { "OnInterfaceOptions", "LoadMouseCursor" };

        /// <summary>Every method in the game library that calls ClientSettings.get_GUIScale, found by scanning IL bytes.</summary>
        static IEnumerable<MethodBase> GuiScaleReaders()
        {
            var asm = typeof(ClientSettings).Assembly;
            int token = getGuiScaleSetting.MetadataToken;
            byte[] pat = { 0x28, (byte)token, (byte)(token >> 8), (byte)(token >> 16), (byte)(token >> 24) }; // call <token>
            const BindingFlags all = BindingFlags.Instance | BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly;
            Type[] types;
            try { types = asm.GetTypes(); } catch (ReflectionTypeLoadException e) { types = e.Types.Where(t => t != null).ToArray(); }
            foreach (var t in types)
            {
                if (t == typeof(ClientSettings) || t.DeclaringType == typeof(ClientSettings)) continue;
                if (t.IsGenericTypeDefinition) continue;
                foreach (MethodBase m in t.GetMethods(all).Cast<MethodBase>().Concat(t.GetConstructors(all)))
                {
                    if (m.IsAbstract || m.ContainsGenericParameters || KeepSettingIn.Contains(m.Name)) continue;
                    byte[] il;
                    try { il = m.GetMethodBody()?.GetILAsByteArray(); } catch { continue; }
                    if (il == null || il.Length < 5) continue;
                    if (il.AsSpan().IndexOf(pat) >= 0) yield return m;
                }
            }
        }

        static IEnumerable<CodeInstruction> SwapGuiScale(IEnumerable<CodeInstruction> instructions)
        {
            foreach (var ins in instructions)
            {
                if (ins.opcode == OpCodes.Call && ins.operand is MethodInfo mi && mi == getGuiScaleSetting) ins.operand = layoutGuiScale;
                yield return ins;
            }
        }

        static IEnumerable<CodeInstruction> SwapWindowCalls(IEnumerable<CodeInstruction> instructions)
        {
            foreach (var ins in instructions)
            {
                if ((ins.opcode == OpCodes.Call || ins.opcode == OpCodes.Callvirt) && ins.operand is MethodInfo mi && Swaps.TryGetValue(mi, out var repl))
                {
                    ins.opcode = OpCodes.Call;
                    ins.operand = repl;
                }
                yield return ins;
            }
        }
    }
}
