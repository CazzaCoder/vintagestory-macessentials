using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection.Emit;
using HarmonyLib;
using Vintagestory.API.Client;
using Vintagestory.Client.NoObf;

namespace MacDisplay
{
    /// <summary>
    /// Dark fringes beside falling water (vanilla, every renderer). The game draws a depth-only copy of the liquids
    /// into its LiquidDepth framebuffer at a quarter of the render size (SetupDefaultFrameBuffers: Width = w / 4,
    /// Height = h / 4, linear filtering) and the sky, clouds and sun/moon read it in getSkyMurkiness()
    /// (shaderincludes/underwatereffects.fsh) to tint sky that is behind water toward the murk colour. Beside the
    /// vertical edge of a water column, a sky pixel samples a quarter-res texel that the water partly covers, so it is
    /// darkened too: a near-black strip 0–4 render pixels wide that changes width as the 4-pixel grid slides past the
    /// edge while the camera moves (the "stair-step" bars that fade to nothing and back). With temporal upscaling the
    /// render pixels are bigger, so the strip is wider on screen. The same buffer feeds getUnderwaterMurkiness() (the
    /// game's own comment there notes black lines at shores from the quarter resolution).
    /// Fix: make that framebuffer full render size. ClearFrameBuffer(LiquidDepth) already sets the viewport from the
    /// framebuffer's own Width/Height, and every reader samples it by gl_FragCoord / frameSize, so nothing else changes.
    /// Takes effect when the framebuffers are rebuilt (the setting switch rebuilds them).
    /// </summary>
    public static class LiquidDepthRes
    {
        const int LiquidDepthIndex = 5; // EnumFrameBuffer.LiquidDepth
        static bool matched;

        public static void Apply(Harmony h)
        {
            try
            {
                var m = AccessTools.Method(typeof(ClientPlatformWindows), "SetupDefaultFrameBuffers");
                h.Patch(m, transpiler: new HarmonyMethod(typeof(LiquidDepthRes), nameof(Transpiler)));
                h.Patch(AccessTools.Method(typeof(Shader), "Compile", Type.EmptyTypes), prefix: new HarmonyMethod(typeof(LiquidDepthRes), nameof(CompilePrefix)));
                Core.Log(matched ? "Full-resolution liquid depth ready" : "Full-resolution liquid depth: setup code didn't match; left alone");
            }
            catch (Exception e) { Core.Log("Full-resolution liquid depth not applied: " + e.Message); }
        }

        /// <summary>Divisor for the LiquidDepth framebuffer's size (the game's is 4).</summary>
        public static int Divisor(int orig) => !Fixes.LiquidDepth ? orig : DebugDivisor > 0 ? DebugDivisor : 1;
        /// <summary>Test aid (DebugCapture "liquiddepth 2"): 2 = half size; 0 = the setting's own (1).</summary>
        public static int DebugDivisor;

        // cloudvolumetric.fsh (the volumetric clouds, cloudRenderMode 1) is the one reader that assumes the quarter size:
        //   texelFetch(liquidDepth, ivec2(gl_FragCoord / 4.0), 0)
        // At full size that reads the wrong texel (a quarter of the screen position), so clouds behind water lose their
        // occlusion by it and show through falling water. While the setting is on, the texel is scaled by the real
        // sizes instead (liquid depth size / scene depth size; the pass runs at render size and reads depthTex at
        // gl_FragCoord). Exact text match only, so a mod's own version of the shader is left alone.
        const string QuarterFetch = "texelFetch(liquidDepth, ivec2(gl_FragCoord / 4.0), 0)";
        const string ScaledFetch = "texelFetch(liquidDepth, ivec2(gl_FragCoord.xy * vec2(textureSize(liquidDepth, 0)) / vec2(textureSize(depthTex, 0))), 0)";
        public static int CloudShadersAdjusted;
        static void CompilePrefix(Shader __instance)
        {
            try
            {
                if (!Fixes.LiquidDepth || !matched) return;
                string code = __instance.Code;
                if (code == null || !code.Contains(QuarterFetch) || !code.Contains("uniform sampler2D depthTex")) return;
                __instance.Code = code.Replace(QuarterFetch, ScaledFetch);
                CloudShadersAdjusted++;
            }
            catch (Exception e) { Core.Log("Full-resolution liquid depth: cloud shader not adjusted: " + e.Message); }
        }

        static IEnumerable<CodeInstruction> Transpiler(IEnumerable<CodeInstruction> instructions)
        {
            var code = instructions.ToList();
            var ctor = AccessTools.Constructor(typeof(FrameBufferRef), Type.EmptyTypes);
            var width = AccessTools.Field(typeof(FrameBufferRef), "Width");
            var height = AccessTools.Field(typeof(FrameBufferRef), "Height");
            var hits = new List<int>();
            for (int i = 1; i < code.Count; i++)
            {
                // frameBuffers[5] = new FrameBufferRef { FboId = GenFramebuffer(), Width = w / 4, Height = h / 4 }
                if (!(code[i].opcode == OpCodes.Newobj && Equals(code[i].operand, ctor))) continue;
                var idx = code[i - 1];
                bool five = idx.opcode == OpCodes.Ldc_I4_5 || (idx.opcode == OpCodes.Ldc_I4_S && Convert.ToInt32(idx.operand) == LiquidDepthIndex);
                if (!five) continue;
                for (int k = i + 1; k < Math.Min(code.Count, i + 16); k++)
                {
                    if (code[k].opcode == OpCodes.Stfld && (Equals(code[k].operand, width) || Equals(code[k].operand, height))
                        && code[k - 1].opcode == OpCodes.Div && code[k - 2].opcode == OpCodes.Ldc_I4_4) hits.Add(k - 2);
                }
            }
            if (hits.Count != 2) return instructions; // not the code this was written against
            matched = true;
            var div = AccessTools.Method(typeof(LiquidDepthRes), nameof(Divisor));
            foreach (int at in hits.OrderByDescending(x => x)) code.Insert(at + 1, new CodeInstruction(OpCodes.Call, div));
            return code;
        }
    }
}
