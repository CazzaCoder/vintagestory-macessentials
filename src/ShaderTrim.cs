using System;
using System.Collections.Generic;
using System.Text;
using System.Text.RegularExpressions;
using OpenTK.Graphics.OpenGL;
using Vintagestory.Client.NoObf;

namespace MacDisplay
{
    /// <summary>
    /// The terrain shaders (chunkopaque, chunktopsoil) hand 48 values per vertex from the vertex to the fragment shader.
    /// On Apple GPUs (tile-based) the vertex stage writes every one of them to memory for every vertex before any pixel
    /// is drawn; in a typical view the outputs cost about 2 ms of GPU time per frame (measured with Instruments:
    /// MetalBackend/opaque). 15 of them (topsoil: 15) are either a uniform the fragment shader can read itself or an
    /// exact linear function of values it already gets: the fog colour (a uniform), the camera-space position
    /// (modelView * worldPos), worldPos.w (always 1), the shadow-map position (affine in worldPos) and the SSAO normal
    /// (modelView * normal). This rebuilds those in the fragment shader instead. Interpolating a linear function of a
    /// value gives the same as applying it to the interpolated value, so the picture is the same (checked with in-game
    /// captures, same session, trim on/off/on).
    ///
    /// Each piece is applied only when the exact lines it expects are there, so mod-edited shaders are either left alone
    /// or trimmed partly; if anything fails to compile or link, the game's own shaders are used.
    /// </summary>
    public static class ShaderTrim
    {
        public static int Trimmed;
        /// <summary>Parts to leave alone (test aid: fog, wpos, campos, shadow, gnormal).</summary>
        public static readonly HashSet<string> Skip = new();
        static bool On(string part) => !Skip.Contains(part);

        sealed class Edit
        {
            public string Vs, Fs;
            public readonly List<string> FsDecl = new(), FsMain = new(), VsDecl = new(), VsEnd = new(), Parts = new();

            public bool Both(string vsOld, string vsNew, string fsOld, string fsNew)
            {
                if (Vs.IndexOf(vsOld, StringComparison.Ordinal) < 0 || Fs.IndexOf(fsOld, StringComparison.Ordinal) < 0) return false;
                if (Count(Vs, vsOld) != 1 || Count(Fs, fsOld) != 1) return false;
                Vs = Vs.Replace(vsOld, vsNew); Fs = Fs.Replace(fsOld, fsNew);
                return true;
            }

            static int Count(string s, string sub)
            {
                int n = 0;
                for (int i = s.IndexOf(sub, StringComparison.Ordinal); i >= 0; i = s.IndexOf(sub, i + sub.Length, StringComparison.Ordinal)) n++;
                return n;
            }
        }

        static readonly Regex MainOpen = new Regex(@"void\s+main\s*\(\s*(void)?\s*\)\s*\{");
        // leading #version / #extension / #define lines, comments and blank lines: declarations go after these
        static readonly Regex Header = new Regex(@"^(?:[ \t]*#(?:version|extension|define)\b[^\n]*\n|[ \t]*//[^\n]*\n|[ \t]*\r?\n)*");

        /// <summary>A trimmed program; Undo puts the game's shaders back.</summary>
        public sealed class Result
        {
            public Action Undo;
        }

        /// <summary>Trims the program's shaders before it's linked. Returns null if nothing changed.</summary>
        public static Result Apply(ShaderProgram p)
        {
            bool top = p.PassName == "chunktopsoil";
            if (!top && p.PassName != "chunkopaque") return null;
            var vs = p.VertexShader; var fs = p.FragmentShader;
            if (vs?.Code == null || fs?.Code == null || p.GeometryShader != null) return null;
            if (!MainOpen.IsMatch(vs.Code) || !MainOpen.IsMatch(fs.Code)) return null;
            // already declared by someone else: leave the program alone
            foreach (var n in new[] { "rgbaFogIn", "modelViewMatrix", "toShadowMapSpaceMatrixFar", "worldPosXyz", "shadowCoordsFarW", "rgbaFogA", "gnormalW" })
                if (Regex.IsMatch(fs.Code, @"\b" + n + @"\b")) return null;

            var e = new Edit { Vs = vs.Code, Fs = fs.Code };
            bool mv = false;

            // fog colour: a uniform passed through (topsoil changes only its alpha)
            if (!On("fog")) { }
            else if (top)
            {
                if (e.Both("out vec4 rgbaFog;", "vec4 rgbaFog;\nout float rgbaFogA;", "in vec4 rgbaFog;", "in float rgbaFogA;\nvec4 rgbaFog;"))
                { e.VsEnd.Add("rgbaFogA = rgbaFog.a;"); e.FsDecl.Add("uniform vec4 rgbaFogIn;"); e.FsMain.Add("rgbaFog = vec4(rgbaFogIn.rgb, rgbaFogA);"); e.Parts.Add("fog"); }
            }
            else if (e.Vs.Contains("rgbaFog = rgbaFogIn;") && e.Both("out vec4 rgbaFog;", "vec4 rgbaFog;", "in vec4 rgbaFog;", "vec4 rgbaFog;"))
            { e.FsDecl.Add("uniform vec4 rgbaFogIn;"); e.FsMain.Add("rgbaFog = rgbaFogIn;"); e.Parts.Add("fog"); }

            // worldPos: w is always 1 (the warp functions only move xyz)
            bool wpos = On("wpos") && e.Both("out vec4 worldPos;", "vec4 worldPos;\nout vec3 worldPosXyz;", "in vec4 worldPos;", "in vec3 worldPosXyz;\nvec4 worldPos;");
            if (wpos) { e.VsEnd.Add("worldPosXyz = worldPos.xyz;"); e.FsMain.Add("worldPos = vec4(worldPosXyz, 1.0);"); e.Parts.Add("worldPos.w"); }

            // camera-space position = modelViewMatrix * worldPos (affine, so interpolating either gives the same)
            if (wpos && On("campos"))
            {
                if (!top && e.Vs.Contains("camPos = modelViewMatrix * worldPos;") && e.Both("out vec4 camPos;", "vec4 camPos;", "in vec4 camPos;", "vec4 camPos;"))
                { mv = true; e.FsMain.Add("camPos = modelViewMatrix * worldPos;"); e.Parts.Add("camPos"); }
                if (top && e.Vs.Contains("fragPosition = cameraPos;") && e.Vs.Contains("vec4 cameraPos = modelViewMatrix * worldPos;")
                    && e.Both("out vec4 fragPosition;", "vec4 fragPosition;", "in vec4 fragPosition;", "vec4 fragPosition;"))
                { mv = true; e.FsMain.Add("#if SSAOLEVEL > 0\n\tfragPosition = modelViewMatrix * worldPos;\n#endif"); e.Parts.Add("fragPosition"); }
            }

            // shadow-map position: xyz = toShadowMapSpaceMatrixFar * worldPos (affine); only w is non-linear
            if (wpos && On("shadow") && e.Vs.Contains("shadowCoordsFar = toShadowMapSpaceMatrixFar * worldPos;")
                && e.Both("out vec4 shadowCoordsFar;", "vec4 shadowCoordsFar;\nout float shadowCoordsFarW;", "in vec4 shadowCoordsFar;", "in float shadowCoordsFarW;\nvec4 shadowCoordsFar;"))
            {
                e.VsEnd.Add("#if SHADOWQUALITY > 0\n\tshadowCoordsFarW = shadowCoordsFar.w;\n#endif");
                e.FsDecl.Add("uniform mat4 toShadowMapSpaceMatrixFar;");
                e.FsMain.Add("#if SHADOWQUALITY > 0\n\tshadowCoordsFar = vec4((toShadowMapSpaceMatrixFar * worldPos).xyz, shadowCoordsFarW);\n#endif");
                e.Parts.Add("shadowCoordsFar.xyz");
            }

            // SSAO normal = modelViewMatrix * normal: linear, so it can be rebuilt from the interpolated normal. Its w
            // (leaves flag) is per vertex (grass has wind bits only on its top corners), so that one float stays.
            // Not trimmed, on purpose: normal, glow level and the shading factor nb. They look derivable from the flat
            // renderFlags, but those come from one corner only and in-game captures showed foliage shading change.
            string gnVs = top ? "gnormal = modelViewMatrix * vec4(normal, 0);" : "gnormal = modelViewMatrix * vec4(normal.xyz, 0);";
            string gwVs = top ? "gnormal.w=0;" : "gnormal.w = isLeaves ? 1 : 0;";
            if (On("gnormal") && Regex.IsMatch(e.Fs, @"\bin\s+vec3\s+normal;") && e.Vs.Contains("normal = unpackNormal(renderFlags);")
                && e.Vs.Contains(gnVs) && e.Vs.Contains(gwVs))
            {
                if (top && e.Both("out vec4 gnormal;", "vec4 gnormal;", "in vec4 gnormal;", "vec4 gnormal;"))
                {
                    mv = true; e.Parts.Add("gnormal");
                    e.FsMain.Add("gnormal = vec4((modelViewMatrix * vec4(normal, 0.0)).xyz, 0.0);");
                }
                else if (!top && e.Both("out vec4 gnormal;", "vec4 gnormal;", "in vec4 gnormal;", "in float gnormalW;\nvec4 gnormal;"))
                {
                    mv = true; e.Parts.Add("gnormal.xyz");
                    e.VsDecl.Add("out float gnormalW;");
                    e.VsEnd.Add("#if SSAOLEVEL > 0\n\tgnormalW = gnormal.w;\n#else\n\tgnormalW = 0.0;\n#endif");
                    e.FsMain.Add("gnormal = vec4((modelViewMatrix * vec4(normal, 0.0)).xyz, gnormalW);");
                }
            }

            if (e.Parts.Count == 0) return null;
            if (mv) e.FsDecl.Add("uniform mat4 modelViewMatrix;");

            var hm = Header.Match(e.Fs);
            e.Fs = e.Fs.Insert(hm.Length, string.Join("\n", e.FsDecl) + "\n");
            var mm = MainOpen.Match(e.Fs);
            e.Fs = e.Fs.Insert(mm.Index + mm.Length, "\n\t" + string.Join("\n\t", e.FsMain) + "\n");
            if (e.VsDecl.Count > 0) e.Vs = e.Vs.Insert(Header.Match(e.Vs).Length, string.Join("\n", e.VsDecl) + "\n");
            if (e.VsEnd.Count > 0)
            {
                // main() is the last function in both shaders; append before its closing brace
                int end = e.Vs.LastIndexOf('}');
                if (end < MainOpen.Match(e.Vs).Index) return null;
                e.Vs = e.Vs.Insert(end, "\n\t" + string.Join("\n\t", e.VsEnd) + "\n");
            }

            string oldVs = vs.Code, oldFs = fs.Code;
            int oldVsId = vs.ShaderId, oldFsId = fs.ShaderId;
            vs.Code = e.Vs; fs.Code = e.Fs;
            bool ok = vs.Compile() && fs.Compile();
            Action undo = () =>
            {
                if (vs.ShaderId != oldVsId && vs.ShaderId != 0) GL.DeleteShader(vs.ShaderId);
                if (fs.ShaderId != oldFsId && fs.ShaderId != 0) GL.DeleteShader(fs.ShaderId);
                vs.Code = oldVs; fs.Code = oldFs;
                vs.ShaderId = oldVsId; fs.ShaderId = oldFsId;
            };
            if (!ok)
            {
                undo();
                Core.Log($"Shader trim: '{p.PassName}' didn't compile trimmed, using the game's shader");
                return null;
            }
            Trimmed++;
            Core.Log($"Trimmed shader '{p.PassName}': {string.Join(", ", e.Parts)} rebuilt in the fragment shader instead of passed per vertex");
            return new Result
            {
                // the game's own shader objects are left alone (a few KB): another program could share them
                Undo = () => { undo(); Trimmed--; },
            };
        }
    }
}
