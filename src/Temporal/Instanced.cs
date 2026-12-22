using HarmonyLib;

namespace MacDisplay.Temporal
{
    // V2: instanced and particle velocity. rows "Mechanical power", "Cube particles",
    // "Ropes and chains", "storm gears". Registers its GLSL changes through ShaderInject.RegisterTransform (never edit
    // ShaderInject.cs) and patches (game 1.22.7):
    //  - MechBlockRenderer.UpdateCustomFloatBuffer / UpdateLightAndTransformMatrix (VSSurvivalMod): previous per-instance matrix per BlockPos
    //  - ParticleGeneric.UpdateBuffers (VintagestoryLib): previous particle position
    //  - ClothManager (VSEssentials), GearRenderer (VSSurvivalMod)
    // Until it is done these programs stay Family.Reactive (Contracts: Mefx.KnownFamilies).
    public static class Instanced
    {
        internal static void Patch(Harmony h) { } // Instanced

        public static void BeginFrame() { } // Instanced

        public static void Reset() { } // Instanced

        public static string Stats() => null; // Instanced
    }
}
