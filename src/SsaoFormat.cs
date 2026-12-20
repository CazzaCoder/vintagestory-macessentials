using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection.Emit;
using HarmonyLib;
using Vintagestory.Client.NoObf;

namespace MacDisplay
{
    /// <summary>
    /// The SSAO framebuffer's colour texture is made as GL_RGB + GL_FLOAT (RGB32F). Metal has no three-channel float
    /// render format, so Apple's GL emulates it, and in the 2026-12-20 profile the driver ended the command buffer
    /// right where that pass hands over to the blur (about 5% of the render thread in submits). RGBA32F draws the
    /// same picture: ssao.fsh writes vec4(occ, occ, occ, 1), the blur sums the vec4 (alpha reads 1 either way) and
    /// final.fsh reads .r. Only that one texture in SetupDefaultFrameBuffers is changed; the setting takes effect the
    /// next time the framebuffers are rebuilt (switching it in the dialog rebuilds them).
    /// </summary>
    public static class SsaoFormat
    {
        const int GL_RGB = 0x1907, GL_RGBA = 0x1908, GL_RGBA32F = 0x8814, GL_FLOAT = 0x1406;
        static bool matched;

        public static void Apply(Harmony h)
        {
            try
            {
                var m = AccessTools.Method(typeof(ClientPlatformWindows), "SetupDefaultFrameBuffers");
                h.Patch(m, transpiler: new HarmonyMethod(typeof(SsaoFormat), nameof(Transpiler)));
                Core.Log(matched ? "SSAO texture format fix ready" : "SSAO texture format fix: setup code didn't match; left alone");
            }
            catch (Exception e) { Core.Log("SSAO texture format fix not applied: " + e.Message); }
        }

        public static int Internal(int orig) => Core.S.SsaoRgba ? GL_RGBA32F : orig;
        public static int Format(int orig) => Core.S.SsaoRgba ? GL_RGBA : orig;

        static bool IsConst(CodeInstruction c, int v) => c.opcode == OpCodes.Ldc_I4 && c.operand is int i && i == v;

        static IEnumerable<CodeInstruction> Transpiler(IEnumerable<CodeInstruction> instructions)
        {
            var code = instructions.ToList();
            var hits = new List<(int internalAt, int formatAt)>();
            for (int i = 0; i < code.Count; i++)
            {
                if (!(code[i].operand is System.Reflection.MethodInfo mi) || mi.Name != "TexImage2D" || mi.IsGenericMethod) continue;
                // ... target, level, INTERNAL, width-load..., height-load..., border, FORMAT, TYPE, pixels, call
                int type = i - 2, format = i - 3;
                if (type < 0 || !IsConst(code[type], GL_FLOAT) || !IsConst(code[format], GL_RGB)) continue;
                int internalAt = -1;
                for (int k = format - 1; k >= Math.Max(0, format - 10); k--) if (IsConst(code[k], GL_RGB)) { internalAt = k; break; }
                if (internalAt >= 0) hits.Add((internalAt, format));
            }
            if (hits.Count != 1) return instructions; // not the code this was written against
            matched = true;
            var (ia, fa) = hits[0];
            code.Insert(fa + 1, new CodeInstruction(OpCodes.Call, AccessTools.Method(typeof(SsaoFormat), nameof(Format))));
            code.Insert(ia + 1, new CodeInstruction(OpCodes.Call, AccessTools.Method(typeof(SsaoFormat), nameof(Internal))));
            return code;
        }
    }
}
