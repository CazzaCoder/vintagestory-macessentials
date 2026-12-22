using System;
using System.Reflection;
using HarmonyLib;
using OpenTK.Graphics.OpenGL;
using OpenTK.Windowing.Desktop;

namespace MacDisplay
{
    /// <summary>
    /// VSImGui (used by Config lib and others) lays its windows out in window points and draws them through the game's
    /// viewport, which is right at Retina too, but it sets its clip rectangles (glScissor) in points as well. glScissor
    /// takes framebuffer pixels, so at Retina every ImGui window was clipped to a quarter of where it should be: only a
    /// strip of the Config lib window showed. This scales the clip rectangle to pixels. Patched when VSImGui's renderer
    /// assembly loads; does nothing at 1x.
    /// </summary>
    public static class ImGuiFix
    {
        const string AsmName = "ImGuiController_OpenTK";
        static Harmony h;
        static bool done;

        public static void Apply(Harmony harmony)
        {
            h = harmony;
            AppDomain.CurrentDomain.AssemblyLoad += (_, e) => TryPatch(e.LoadedAssembly);
            foreach (var a in AppDomain.CurrentDomain.GetAssemblies()) TryPatch(a);
        }

        static void TryPatch(Assembly a)
        {
            string name = a.GetName().Name;
            if (name == "VSImGui") CacheMonitorLookups(a.GetType("VSImGui.Controller"), "Update");
            if (name == AsmName) CacheMonitorLookups(a.GetType("ImGuiController_OpenTK.ImGuiController"), "Render");
            if (done || name != AsmName) return;
            done = true;
            try
            {
                var t = a.GetType("ImGuiController_OpenTK.ImGuiRenderer");
                var m = t == null ? null : AccessTools.Method(t, "SetupScissor", new[] { typeof(NativeWindow), typeof(System.Numerics.Vector4) });
                if (m == null) { Core.Log("VSImGui found, but not its SetupScissor; ImGui windows may be clipped at Retina"); return; }
                h.Patch(m, prefix: new HarmonyMethod(typeof(ImGuiFix), nameof(ScissorPrefix)));
                Core.Log("VSImGui found: its clip rectangles will be scaled to pixels while Retina is on");
            }
            catch (Exception e) { Core.Log("VSImGui patch failed: " + e.Message); }
        }

        // ------------------------------------------------------------ monitor lookups

        // VSImGui asks OpenTK which monitor each ImGui window is on, every frame, in two places. OpenTK answers by
        // building a MonitorInfo for every display (work area and video mode through GLFW/NSScreen): about 0.65% of
        // the render thread in the 2026-12-20 profile. The answer only changes when the window moves or resizes, or
        // a display changes, so it is reused for up to a second while the window's position and size stay the same.
        static readonly System.Collections.Generic.Dictionary<NativeWindow, (MonitorInfo info, OpenTK.Mathematics.Vector2i loc, OpenTK.Mathematics.Vector2i size, long ms)> monitorCache = new();
        static readonly System.Diagnostics.Stopwatch clock = System.Diagnostics.Stopwatch.StartNew();

        public static MonitorInfo CachedMonitor(NativeWindow w)
        {
            if (w == null) return Monitors.GetMonitorFromWindow(w);
            var loc = w.ClientLocation; var size = w.ClientSize; long now = clock.ElapsedMilliseconds;
            if (monitorCache.TryGetValue(w, out var c) && c.info != null && c.loc == loc && c.size == size && now - c.ms < 1000) return c.info;
            var info = Monitors.GetMonitorFromWindow(w);
            monitorCache[w] = (info, loc, size, now);
            if (monitorCache.Count > 16) monitorCache.Clear(); // windows come and go with ImGui viewports
            return info;
        }

        static void CacheMonitorLookups(Type t, string method)
        {
            try
            {
                var m = t == null ? null : AccessTools.Method(t, method);
                if (m == null) { Core.Log($"VSImGui monitor cache: {t?.Name}.{method} not found; left alone"); return; }
                h.Patch(m, transpiler: new HarmonyMethod(typeof(ImGuiFix), nameof(MonitorTranspiler)));
                Core.Log($"VSImGui monitor lookups cached in {t.Name}.{method}");
            }
            catch (Exception e) { Core.Log("VSImGui monitor cache not applied: " + e.Message); }
        }

        static System.Collections.Generic.IEnumerable<HarmonyLib.CodeInstruction> MonitorTranspiler(System.Collections.Generic.IEnumerable<HarmonyLib.CodeInstruction> code)
        {
            var original = AccessTools.Method(typeof(Monitors), nameof(Monitors.GetMonitorFromWindow), new[] { typeof(NativeWindow) });
            var cached = AccessTools.Method(typeof(ImGuiFix), nameof(CachedMonitor));
            foreach (var c in code)
            {
                if (c.Calls(original)) { c.opcode = System.Reflection.Emit.OpCodes.Call; c.operand = cached; }
                yield return c;
            }
        }

        static bool ScissorPrefix(NativeWindow window, System.Numerics.Vector4 clip)
        {
            if (!Core.HiDpi) return true;
            var cs = window.ClientSize; var fb = window.FramebufferSize;
            if (cs.X <= 0 || cs.Y <= 0) return true;
            float sx = fb.X / (float)cs.X, sy = fb.Y / (float)cs.Y;
            var loc = window.ClientLocation;
            int x = (int)Math.Floor((clip.X - loc.X) * sx);
            int y = (int)Math.Floor((loc.Y + cs.Y - clip.W) * sy);
            int w = (int)Math.Ceiling((clip.Z - clip.X) * sx);
            int ht = (int)Math.Ceiling((clip.W - clip.Y) * sy);
            GL.Scissor(x, y, Math.Max(0, w), Math.Max(0, ht));
            return false;
        }
    }
}
