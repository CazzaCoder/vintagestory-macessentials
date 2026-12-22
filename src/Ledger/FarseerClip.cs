using OpenTK.Graphics.OpenGL;
using System.Reflection;
using Vintagestory.Client.NoObf;

namespace MacDisplay.Ledger
{
    /// <summary>
    /// farclip (Farseer only): Farseer's far-terrain fragment shader discards pixels outside its distance band
    /// (dist &lt; 0 or &gt; 1), and any discard turns off the GPU's hidden-surface removal for the whole draw. The
    /// edited vertex shader writes the same band as two clip distances (dist and 1 − dist) and the discard goes.
    /// The clip planes are enabled exactly while that edited program is in use (from its Use to the next Use or
    /// Stop), so no other shader ever runs with them on.
    /// </summary>
    public static class FarseerClip
    {
        internal static MethodInfo Render; // Farseer's FarRegionRenderer.OnRenderFrame, if Farseer is installed
        static bool on;

        internal static void OnUse(ShaderProgramBase p)
        {
            bool want = LedgerShaders.Holds("farclip", p);
            if (want == on) return;
            on = want;
            if (want) { GL.Enable(EnableCap.ClipDistance0); GL.Enable(EnableCap.ClipDistance1); }
            else { GL.Disable(EnableCap.ClipDistance0); GL.Disable(EnableCap.ClipDistance1); }
        }

        internal static void StopPostfix()
        {
            if (!on) return;
            on = false;
            GL.Disable(EnableCap.ClipDistance0); GL.Disable(EnableCap.ClipDistance1);
        }
    }
}
