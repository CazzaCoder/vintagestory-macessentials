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
            if (done || a.GetName().Name != AsmName) return;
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
