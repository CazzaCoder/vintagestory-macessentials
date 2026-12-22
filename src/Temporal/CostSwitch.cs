namespace MacDisplay.Temporal
{
    // For measuring: switches that take one part of the feature out of the frame so that its cost can be
    // measured by frame time (".mefx cost <name> on|off"). Each one is a test aid: it may make the picture wrong
    // (motion, blending of C4), never the game's own picture outside C4. All false = the feature as designed.
    // Plain static fields, read once per hook call; nothing here runs while the feature is off.
    internal static class CostSwitch
    {
        /// <summary>C4 is not attached to Primary and Primary's draw buffers are the game's own (location 4 goes
        /// nowhere). The resolve then sees the cleared texture: motion from depth everywhere, reactive 0.</summary>
        public static bool NoC4;
        /// <summary>The per-binding / per-blend-change hooks (Clear, Load, Unload, Blend, Final, Compose) make no GL calls.</summary>
        public static bool NoHooks;
        public static bool NoClearHook, NoBlendHook, NoLoadHook, NoFinalHook; // finer: clear; GlToggleBlend; Load/Unload; Final + compose
        /// <summary>ShaderInject's per-Use uniform uploads are skipped.</summary>
        public static bool NoUniforms;
        /// <summary>History's per-draw hooks (model matrices, bones, hand projection) are skipped.</summary>
        public static bool NoHistory;
        /// <summary>Prepare.Resolve draws nothing (the last resolved textures are reused).</summary>
        public static bool NoResolve;
        /// <summary>TAAU's resolve pass and depth copy draw nothing (the history is not updated).</summary>
        public static bool NoTaauResolve;
        /// <summary>TAAU's sharpen pass draws nothing into the window.</summary>
        public static bool NoTaauSharpen;
        /// <summary>The atlas textures' LOD bias is not toggled (the sampler objects still get it).</summary>
        public static bool NoAtlasBias;
        /// <summary>Static programs (terrain, sky...) declare location 4 but write nothing there (C4 keeps its clear
        /// value under them, or whatever an earlier draw left). Needs a shader reload.</summary>
        public static bool NoStaticWrite;
        /// <summary>C4's internal format (cost test: the picture is only right with RGBA16F). Needs a rebuild.</summary>
        public static string C4Format = "rgba16f";

        public static string Names => "c4, hooks, uniforms, history, resolve, taauresolve, taausharpen, atlasbias, staticwrite";

        /// <summary>"on" means the part is IN the frame (normal), "off" takes it out. Returns false for an unknown name.
        /// rebuild: Primary has to be rebuilt for the change to take effect.</summary>
        public static bool Set(string name, bool partOn, out bool rebuild)
        {
            rebuild = false;
            bool off = !partOn;
            switch (name)
            {
                case "c4": rebuild = NoC4 != off; NoC4 = off; return true;
                case "hooks": NoHooks = off; return true;
                case "clearhook": NoClearHook = off; return true;
                case "blendhook": NoBlendHook = off; return true;
                case "loadhook": NoLoadHook = off; return true;
                case "finalhook": NoFinalHook = off; return true;
                case "uniforms": NoUniforms = off; return true;
                case "history": NoHistory = off; return true;
                case "resolve": NoResolve = off; return true;
                case "taauresolve": NoTaauResolve = off; return true;
                case "taausharpen": NoTaauSharpen = off; return true;
                case "atlasbias": NoAtlasBias = off; return true;
                case "staticwrite": NoStaticWrite = off; return true;
                default: return false;
            }
        }

        public static string State() =>
            $"Cost switches (off = taken out): c4 {On(!NoC4)}, hooks {On(!NoHooks)} (clear {On(!NoClearHook)}, blend {On(!NoBlendHook)}, load {On(!NoLoadHook)}, final {On(!NoFinalHook)}), uniforms {On(!NoUniforms)}, history {On(!NoHistory)}, " +
            $"resolve {On(!NoResolve)}, taauresolve {On(!NoTaauResolve)}, taausharpen {On(!NoTaauSharpen)}, atlasbias {On(!NoAtlasBias)}, staticwrite {On(!NoStaticWrite)}, C4 format {C4Format}";

        static string On(bool b) => b ? "on" : "off";
    }
}
