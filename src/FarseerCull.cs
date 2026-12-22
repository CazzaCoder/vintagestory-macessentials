using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using System.Reflection.Emit;
using HarmonyLib;
using Vintagestory.API.Client;

namespace MacDisplay
{
    /// <summary>
    /// Optional speed-up for the Farseer mod (far terrain), only when Farseer is installed: draw only the far regions
    /// the camera can see. Farseer 1.4's FarRegionRenderer.OnRenderFrame draws every loaded region every frame (about
    /// 200 at a far view distance of 4096), including the ones behind the player; measured 2026-12-20 at about 10% of
    /// the render thread, plus their GPU vertex work.
    ///
    /// The region loop sets modelMat = translate(region position - camera position), then calls RenderMesh. A
    /// transpiler swaps that RenderMesh call for <see cref="RenderIfVisible"/>, which tests the region's box against
    /// the camera frustum's left, right, top, bottom and near planes (not the far plane: the game's far plane sits at
    /// the normal view distance, far closer than Farseer's terrain). The box is conservative: the region's full
    /// width plus a margin, and from below the deepest point Farseer's vertex shader can push the terrain (the fade-in
    /// drop and the globe curvature) to the top of the world. Only geometry that is entirely off screen is skipped.
    ///
    /// Applied once a world loads (Farseer is a mod, so its types don't exist at boot). If Farseer isn't installed,
    /// or its render loop isn't the one this was written against, nothing is patched.
    /// </summary>
    public static class FarseerCull
    {
        const float Margin = 16f;
        static bool tried;
        public static bool Available;      // Farseer is loaded and the patch is in
        public static int DrawnLastFrame, SkippedLastFrame;
        static int drawn, skipped;

        static AccessTools.FieldRef<object, Matrixf> modelMatRef;
        static AccessTools.FieldRef<object, ICoreClientAPI> capiRef;
        static AccessTools.FieldRef<object, int> farViewRef;
        static Func<object, float> globeEffect;
        static readonly float[] planes = new float[5 * 4];
        static readonly float[] clip = new float[16];
        static float distStart, distRange, globe, mapHeight, farView;
        static bool planesValid;

        public static void TryApply(Harmony h)
        {
            if (tried) return;
            tried = true;
            try
            {
                var t = AccessTools.TypeByName("Farseer.Client.FarRegionRenderer");
                if (t == null) return; // Farseer isn't installed: nothing to do
                var render = AccessTools.Method(t, "OnRenderFrame");
                var pmd = t.GetNestedType("PerModelData", BindingFlags.Public | BindingFlags.NonPublic);
                var getSource = pmd == null ? null : AccessTools.PropertyGetter(pmd, "SourceData");
                var regionSize = getSource == null ? null : AccessTools.Field(getSource.ReturnType, "RegionSize");
                if (render == null || getSource == null || regionSize == null) { Core.Log("Farseer culling: Farseer's renderer isn't the expected version; left alone"); return; }

                modelMatRef = AccessTools.FieldRefAccess<object, Matrixf>(AccessTools.Field(t, "modelMat"));
                capiRef = AccessTools.FieldRefAccess<object, ICoreClientAPI>(AccessTools.Field(t, "capi"));
                farViewRef = AccessTools.FieldRefAccess<object, int>(AccessTools.Field(t, "farViewDistance"));
                globeEffect = GlobeEffectReader(t);

                getSourceData = getSource;
                regionSizeField = regionSize;
                h.Patch(render, prefix: new HarmonyMethod(typeof(FarseerCull), nameof(FramePrefix)),
                    transpiler: new HarmonyMethod(typeof(FarseerCull), nameof(Transpiler)));
                if (!transpiled) { h.Unpatch(render, HarmonyPatchType.All, h.Id); Core.Log("Farseer culling: render loop didn't match; left alone"); return; }
                Available = true;
                Core.Log("Farseer culling available" + (Fixes.FarseerCulling ? " and on" : " (switched off in settings)"));
            }
            catch (Exception e) { Core.Log("Farseer culling not applied: " + e.Message); }
        }

        static MethodInfo getSourceData;
        static FieldInfo regionSizeField;
        static bool transpiled;

        /// <summary>... ldloc render, ldloca region, call get_MeshRef, callvirt IRenderAPI.RenderMesh → same, but
        /// "ldarg.0, ldloca region, call get_SourceData, ldfld RegionSize, call RenderIfVisible" in place of RenderMesh.</summary>
        static IEnumerable<CodeInstruction> Transpiler(IEnumerable<CodeInstruction> instructions)
        {
            var code = instructions.ToList();
            var renderMesh = AccessTools.Method(typeof(IRenderAPI), nameof(IRenderAPI.RenderMesh), new[] { typeof(MeshRef) });
            int hits = 0;
            for (int i = 2; i < code.Count; i++)
            {
                if (!code[i].Calls(renderMesh)) continue;
                var getMesh = code[i - 1];
                var loadRegion = code[i - 2];
                if (!(getMesh.operand is MethodInfo gm) || gm.Name != "get_MeshRef" || loadRegion.opcode != OpCodes.Ldloca_S && loadRegion.opcode != OpCodes.Ldloca) continue;
                var repl = new List<CodeInstruction>
                {
                    new CodeInstruction(OpCodes.Ldarg_0),
                    new CodeInstruction(loadRegion.opcode, loadRegion.operand),
                    new CodeInstruction(OpCodes.Call, getSourceData),
                    new CodeInstruction(OpCodes.Ldfld, regionSizeField),
                    new CodeInstruction(OpCodes.Call, AccessTools.Method(typeof(FarseerCull), nameof(RenderIfVisible))),
                };
                repl[0].labels.AddRange(code[i].labels);
                code.RemoveAt(i);
                code.InsertRange(i, repl);
                hits++;
            }
            transpiled = hits == 1;
            return transpiled ? code : instructions;
        }

        static void FramePrefix(object __instance)
        {
            DrawnLastFrame = drawn; SkippedLastFrame = skipped;
            drawn = skipped = 0;
            planesValid = false;
            if (!Fixes.FarseerCulling) return;
            try
            {
                var capi = capiRef(__instance);
                var r = capi.Render;
                float[] p = r.CurrentProjectionMatrix, v = r.CameraMatrixOriginf;
                if (p == null || v == null) return;
                for (int c = 0; c < 4; c++)
                    for (int row = 0; row < 4; row++)
                    {
                        float s = 0;
                        for (int k = 0; k < 4; k++) s += p[k * 4 + row] * v[c * 4 + k];
                        clip[c * 4 + row] = s;
                    }
                // Gribb-Hartmann: plane = row3 ± row0 (left/right), row3 ± row1 (bottom/top), row3 + row2 (near)
                SetPlane(0, 0, +1); SetPlane(1, 0, -1); SetPlane(2, 1, +1); SetPlane(3, 1, -1); SetPlane(4, 2, +1);

                // the shader's drop: 5 blocks fading in, plus globeEffect * dist² * farViewDistance
                float viewDist = capi.World.Player.WorldData.DesiredViewDistance;
                float fvd = farViewRef(__instance);
                distStart = viewDist * 0.785f;
                distRange = Math.Max(1f, fvd - distStart - 512f);
                farView = fvd;
                globe = Math.Max(0f, globeEffect?.Invoke(__instance) ?? 0.05f);
                mapHeight = capi.World.BlockAccessor.MapSizeY;
                planesValid = true;
            }
            catch { planesValid = false; }
        }

        static void SetPlane(int idx, int row, float sign)
        {
            for (int j = 0; j < 4; j++) planes[idx * 4 + j] = clip[j * 4 + 3] + sign * clip[j * 4 + row];
        }

        public static void RenderIfVisible(IRenderAPI render, MeshRef mesh, object renderer, int regionSize)
        {
            if (planesValid && !Visible(renderer, regionSize)) { skipped++; return; }
            drawn++;
            render.RenderMesh(mesh);
        }

        static bool Visible(object renderer, int regionSize)
        {
            var m = modelMatRef(renderer).Values; // translation = region position - camera position
            float x0 = m[12] - Margin, z0 = m[14] - Margin, x1 = m[12] + regionSize + Margin, z1 = m[14] + regionSize + Margin;
            float fx = Math.Max(Math.Abs(x0), Math.Abs(x1)), fz = Math.Max(Math.Abs(z0), Math.Abs(z1));
            float d = Math.Max(0f, ((float)Math.Sqrt(fx * fx + fz * fz) - distStart) / distRange);
            float drop = 5f + globe * d * d * farView; // the furthest corner gives the deepest drop
            float y0 = m[13] - drop - Margin, y1 = m[13] + mapHeight + Margin;
            for (int i = 0; i < 5; i++)
            {
                float a = planes[i * 4], b = planes[i * 4 + 1], c = planes[i * 4 + 2], w = planes[i * 4 + 3];
                // the box corner furthest along the plane's normal; if even that is behind the plane, all of it is
                float px = a >= 0 ? x1 : x0, py = b >= 0 ? y1 : y0, pz = c >= 0 ? z1 : z0;
                if (a * px + b * py + c * pz + w < 0) return false;
            }
            return true;
        }

        /// <summary>Reads FarseerClientConfig.GlobeEffect through renderer.modSystem.Client.Config, if that path exists.</summary>
        static Func<object, float> GlobeEffectReader(Type rendererType)
        {
            try
            {
                var ms = AccessTools.Field(rendererType, "modSystem");
                var client = AccessTools.PropertyGetter(ms.FieldType, "Client");
                var config = AccessTools.PropertyGetter(client.ReturnType, "Config");
                var ge = AccessTools.Field(config.ReturnType, "GlobeEffect");
                if (ge == null) return null;
                return r => (float)ge.GetValue(config.Invoke(client.Invoke(ms.GetValue(r), null), null));
            }
            catch { return null; }
        }
    }
}
