using System;
using System.Collections.Generic;
using System.Reflection;
using System.Reflection.Emit;
using HarmonyLib;
using Vintagestory.API.Client;
using Vintagestory.API.MathTools;
using Vintagestory.Client.NoObf;

namespace MacDisplay.Ledger
{
    /// <summary>
    /// scull: shadow casters the camera can't see the shadow of. The game draws every chunk inside the light's box into
    /// the shadow maps. A chunk's shadow falls along the light direction, at most as far as the light box is deep; the
    /// shadow map is only read for pixels on screen. So a chunk whose box, swept along the light direction over the
    /// light box's depth, lies entirely outside the camera frustum (side planes and near plane; the far plane is
    /// left out because Farseer's terrain lies beyond it and may receive shadows), widened by a margin for the shadow
    /// filter's reach and a small angle for the projection, leaves nothing on screen and is skipped.
    ///
    /// The camera frustum of the frame being drawn isn't computed yet when the shadow maps are drawn (the game does it
    /// after them), so it is computed here the same way, from this frame's camera matrix and last frame's projection;
    /// frames where the projection changed since the frame before (a zoom or field-of-view change) cull nothing.
    /// MeshDataPool.FrustumCull is reproduced exactly (the same IsVisible test, the same fields) and only the extra
    /// test is added, only for the two shadow modes.
    /// </summary>
    public static class ShadowCull
    {
        internal static MethodInfo PoolRender, PoolCull;
        static readonly AccessTools.FieldRef<MeshDataPool, List<ModelDataPoolLocation>> locsRef = AccessTools.FieldRefAccess<MeshDataPool, List<ModelDataPoolLocation>>("poolLocations");
        static readonly AccessTools.FieldRef<FrustumCulling, Plane[]> planesRef = AccessTools.FieldRefAccess<FrustumCulling, Plane[]>("frustum");
        internal static bool Transpiled;

        internal static IEnumerable<CodeInstruction> Transpiler(IEnumerable<CodeInstruction> ins)
        {
            var list = new List<CodeInstruction>(ins);
            int n = 0;
            foreach (var i in list)
                if ((i.opcode == OpCodes.Callvirt || i.opcode == OpCodes.Call) && Equals(i.operand, PoolCull))
                { i.opcode = OpCodes.Call; i.operand = AccessTools.Method(typeof(ShadowCull), nameof(Cull)); n++; }
            Transpiled = n == 1;
            return Transpiled ? list : ins;
        }

        // ------------------------------------------------------------ per frame
        static FrustumCulling cam;
        static readonly double[] cp = new double[6 * 4];
        static int farPlane = -1;
        static double[] prevP;
        static double camX, camY, camZ;
        static bool valid, logged, lightLogged;
        static readonly double[] dist = new double[6];
        static long frames;
        public static long Kept, Culled, SkippedFrames;
        /// <summary>Shadow-mode pool culls: [0] with the camera planes ready, [1] without; LightDir refusals: [2] no
        /// planes, [3] no opposite pair, [4] no sun or the sun not along any pair, [5] light box depth out of range.</summary>
        public static readonly long[] Why = new long[6];

        internal sealed class StageHook : IRenderer
        {
            public double RenderOrder => -1;
            public int RenderRange => 0;
            public void OnRenderFrame(float dt, EnumRenderStage stage)
            {
                if (stage == EnumRenderStage.ShadowFar) Begin();
                else valid = false; // Opaque: the shadow maps are done
            }
            public void Dispose() { }
        }

        static void Begin()
        {
            valid = false;
            if (!Ledger.Live("scull") || !Transpiled) return;
            try
            {
                var game = World.Api?.World as ClientMain;
                if (game == null) return;
                double[] P = game.PerspectiveProjectionMat;
                bool same = P != null && P.Length == 16 && prevP != null;
                for (int i = 0; same && i < 16; i++) if (P[i] != prevP[i]) same = false;
                if (P != null && P.Length == 16) { prevP ??= new double[16]; Array.Copy(P, prevP, 16); }
                if (!same) { SkippedFrames++; return; }
                var ep = World.Api.World.Player.Entity;
                cam ??= new FrustumCulling();
                cam.CalcFrustumEquations(ep.Pos.AsBlockPos, (double[])P.Clone(), (double[])game.MainCamera.CameraMatrix.Clone());
                var pl = planesRef(cam);
                if (pl == null || pl.Length != 6) return;
                var c = ep.CameraPos; camX = c.X; camY = c.Y; camZ = c.Z;
                double best = double.MinValue;
                for (int k = 0; k < 6; k++)
                {
                    double nx = pl[k].normalX, ny = pl[k].normalY, nz = pl[k].normalZ, len = Math.Sqrt(nx * nx + ny * ny + nz * nz);
                    if (!(len > 1e-9)) return;
                    cp[k * 4] = nx / len; cp[k * 4 + 1] = ny / len; cp[k * 4 + 2] = nz / len; cp[k * 4 + 3] = pl[k].D / len;
                    // the camera is inside: its distance is ~0 to the side and near planes, the view distance to the far one
                    double d = cp[k * 4] * camX + cp[k * 4 + 1] * camY + cp[k * 4 + 2] * camZ + cp[k * 4 + 3];
                    dist[k] = d;
                    if (d > best) { best = d; farPlane = k; }
                }
                if (!logged) { logged = true; Core.Log("Render optimisations: scull camera planes, camera distance to each: " + string.Join(", ", Array.ConvertAll(dist, x => x.ToString("0.0")))); }
                // In the space the game culls in, the camera sits within a block or two of the side planes (the game builds
                // them from the block position and the camera matrix) and just behind the near plane (first run: -0.3, -0.2,
                // -0.2, 1.0, -1.4, 3000.2). Planes in any other space put it hundreds of thousands of blocks away. The cull
                // margin (8 blocks and more) covers the offsets that are seen here.
                for (int k = 0; k < 6; k++) if (dist[k] < -4) { Ledger.BlockOne("scull", "camera planes are not in the space this was written for"); return; }
                if (++frames % 600 == 0) Core.Log($"Render optimisations: scull kept {Kept}, culled {Culled} shadow-pass chunk draws; {SkippedFrames} frames not culled (projection changing); shadow-mode culls {Why[0]} ready / {Why[1]} not; light refused: no planes {Why[2]}, no opposite pair {Why[3]}, sun {Why[4]}, depth {Why[5]}");
                valid = true;
            }
            catch (Exception e) { Ledger.Fail("scull", e); }
        }

        /// <summary>MeshDataPool.FrustumCull, plus the shadow test for the two shadow modes.</summary>
        public static void Cull(MeshDataPool pool, FrustumCulling culler, EnumFrustumCullMode mode)
        {
            bool shadowMode = mode == EnumFrustumCullMode.CullInstantShadowPassFar || mode == EnumFrustumCullMode.CullInstantShadowPassNear;
            if (shadowMode) Why[valid ? 0 : 1]++;
            bool shadow = valid && shadowMode;
            double dx = 0, dy = 0, dz = 0, T = 0;
            if (shadow && !LightDir(culler, out dx, out dy, out dz, out T)) shadow = false;
            pool.indicesGroupsCount = 0; pool.RenderedTriangles = 0; pool.AllocatedTris = 0;
            var locs = locsRef(pool);
            var starts = pool.indicesStartsByte; var sizes = pool.indicesSizes;
            for (int i = 0; i < locs.Count; i++)
            {
                var loc = locs[i];
                int size = loc.IndicesEnd - loc.IndicesStart;
                if (loc.IsVisible(mode, culler) && (!shadow || Reaches(loc.FrustumCullSphere, dx, dy, dz, T)))
                {
                    starts[pool.indicesGroupsCount * 2] = loc.IndicesStart * 4;
                    sizes[pool.indicesGroupsCount] = size;
                    pool.RenderedTriangles += size / 3;
                    pool.indicesGroupsCount++;
                }
                pool.AllocatedTris += size / 3;
            }
        }

        const double Margin = 8;      // blocks: the shadow filter's reach (a few texels of a ≥ 60-block map at 4096²... far map texels are < 0.15 blocks) with room to spare
        const double AngleMargin = 0.03; // per block of distance (~1.7°)

        /// <summary>Light travel direction and the light box's depth, from the shadow culler's near and far planes.</summary>
        static bool LightDir(FrustumCulling culler, out double dx, out double dy, out double dz, out double T)
        {
            dx = dy = dz = T = 0;
            var lp = planesRef(culler);
            if (lp == null || lp.Length != 6) { Why[2]++; return false; }
            var sun = World.Api?.World?.Calendar?.SunPositionNormalized;
            if (sun == null) { Why[4]++; return false; }
            if (!lightLogged)
            {
                lightLogged = true;
                var sb = new System.Text.StringBuilder("Render optimisations: scull shadow culler planes (normal; D):");
                for (int k = 0; k < 6; k++) sb.Append($" [{k}] {lp[k].normalX:0.###},{lp[k].normalY:0.###},{lp[k].normalZ:0.###}; {lp[k].D:0.#}");
                sb.Append($"; sun {sun.X:0.###},{sun.Y:0.###},{sun.Z:0.###}; culler {culler.GetType().Name}");
                Core.Log(sb.ToString());
            }
            // of the three pairs of opposite planes, the one whose normals lie along the sun: the light box's near and far
            int best = -1; double bestA = 0, ax = 0, ay = 0, az = 0, la = 0, lb = 0; bool anyPair = false;
            // (the game's shadow culler orders them 0/5, 1/2, 3/4, with 0 and 5 along the sun: first run, 21 Dec)
            int other = -1;
            for (int k = 0; k < 6; k++)
            for (int q = k + 1; q < 6; q++)
            {
                double x1 = lp[k].normalX, y1 = lp[k].normalY, z1 = lp[k].normalZ, x2 = lp[q].normalX, y2 = lp[q].normalY, z2 = lp[q].normalZ;
                double l1 = Math.Sqrt(x1 * x1 + y1 * y1 + z1 * z1), l2 = Math.Sqrt(x2 * x2 + y2 * y2 + z2 * z2);
                if (!(l1 > 1e-9) || !(l2 > 1e-9)) continue;
                x1 /= l1; y1 /= l1; z1 /= l1;
                if ((x1 * x2 + y1 * y2 + z1 * z2) / l2 > -0.999) continue; // not opposite
                anyPair = true;
                double a = x1 * sun.X + y1 * sun.Y + z1 * sun.Z;
                if (Math.Abs(a) > Math.Abs(bestA)) { bestA = a; best = k; other = q; ax = x1; ay = y1; az = z1; la = l1; lb = l2; }
            }
            if (!anyPair) { Why[3]++; return false; }
            if (best < 0 || Math.Abs(bestA) < 0.9) { Why[4]++; return false; } // the sun only picks the pair and the sign; the sweep follows the plane normal itself
            // light travels away from the sun: of the two normals, the one pointing away from the sun
            if (bestA > 0) { dx = -ax; dy = -ay; dz = -az; } else { dx = ax; dy = ay; dz = az; }
            T = lp[best].D / la + lp[other].D / lb; // distance between the two planes
            if (!(T > 0 && T < 100000)) { Why[5]++; return false; }
            return true;
        }

        static bool Reaches(Sphere s, double dx, double dy, double dz, double T)
        {
            double r = Math.Max(s.radius, Math.Max(s.radiusY, s.radiusZ));
            double ox = s.x - camX, oy = s.y - camY, oz = s.z - camZ;
            double m = Margin + AngleMargin * (Math.Sqrt(ox * ox + oy * oy + oz * oz) + T);
            for (int k = 0; k < 6; k++)
            {
                if (k == farPlane) continue;
                double nx = cp[k * 4], ny = cp[k * 4 + 1], nz = cp[k * 4 + 2];
                double v = nx * s.x + ny * s.y + nz * s.z + cp[k * 4 + 3] + r * (Math.Abs(nx) + Math.Abs(ny) + Math.Abs(nz));
                double along = nx * dx + ny * dy + nz * dz;
                if (along > 0) v += T * along;
                if (v < -m) { Culled++; return false; }
            }
            Kept++;
            return true;
        }
    }
}
