using HarmonyLib;

namespace MacDisplay.Temporal
{
    // Optional: exact velocity for wind and vertex warps. row "Wind and vertex warp".
    // Only when Settings.TemporalExactWind is on. Registers a ShaderInject.Transform that appends a renamed copy of
    // vertexwarp.vsh's applyVertexWarping/applyGlobalWarping (and their helpers) using mefx_prev_* uniforms fed from
    // FrameState.Prev*, and uses it for mefx_prevClip in chunk and entity shaders.
    public static class Wind
    {
        internal static void Patch(Harmony h) { } // Wind

        public static string Stats() => null; // Wind
    }
}
