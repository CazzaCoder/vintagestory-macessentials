using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;
using HarmonyLib;
using OpenTK.Graphics.OpenGL;
using Vintagestory.Client.NoObf;

namespace MacDisplay.Ledger
{
    /// <summary>
    /// The shader parts of the render optimisations: text edits made to a program's shaders just before it is linked
    /// (a prefix on CreateShaderProgram that runs before ShaderRepair/ShaderTrim). Every edit of a change must find
    /// exactly the text it was written against (once) in that program, or the program is left as the game made it.
    /// If the edited program doesn't link, the edits are undone and the program is linked again unedited.
    /// Which programs hold which edit is recorded: the GL parts follow that, never the settings directly.
    /// </summary>
    public static class LedgerShaders
    {
        sealed class Edit
        {
            public string Change, Pass;   // Pass null = every program (pcf4)
            public bool Vs;               // vertex shader (else fragment)
            public Regex Find;            // must match exactly once (pcf4: once in each shader that has it)
            public string Repl;
            public string[] MustHave = Array.Empty<string>(); // other exact text the argument for "same picture" relies on
        }

        static Regex Lit(string s) => new Regex(Regex.Escape(s));
        static Regex Ws(string s) => new Regex(string.Join(@"\s*", s.Split(' ', StringSplitOptions.RemoveEmptyEntries).Select(Regex.Escape)));

        const string PcfRepl = "{ vec2 pcfTs = vec2(shadowMapWidthInv, shadowMapHeightInv); vec2 pcfTc = shadowCoordsFar.xy / pcfTs - 0.5; " +
            "vec2 pcfFl = floor(pcfTc); vec2 pcfF = pcfTc - pcfFl; vec2 pcfWA = 2.0 - pcfF; vec2 pcfWB = 1.0 + pcfF; " +
            "vec2 pcfA = (pcfFl - 0.5 + 1.0 / pcfWA) * pcfTs; vec2 pcfB = (pcfFl + 1.5 + pcfF / pcfWB) * pcfTs; float pcfZ = shadowCoordsFar.z - 0.0009; " +
            "totalFar -= pcfWA.x * pcfWA.y * texture(shadowMapFar, vec3(pcfA.x, pcfA.y, pcfZ)) + pcfWB.x * pcfWA.y * texture(shadowMapFar, vec3(pcfB.x, pcfA.y, pcfZ)) " +
            "+ pcfWA.x * pcfWB.y * texture(shadowMapFar, vec3(pcfA.x, pcfB.y, pcfZ)) + pcfWB.x * pcfWB.y * texture(shadowMapFar, vec3(pcfB.x, pcfB.y, pcfZ)); }";

        static readonly Regex PcfLoop = new Regex(
            @"for \(int x = -1; x <= 1; x\+\+\) \{\s*for \(int y = -1; y <= 1; y\+\+\) \{\s*" +
            @"totalFar -= texture \(shadowMapFar, vec3\(shadowCoordsFar\.xy \+ vec2\(x \* shadowMapWidthInv, y \* shadowMapHeightInv\), shadowCoordsFar\.z - 0\.0009\)\);\s*\}\s*\}");

        static readonly Regex FindBrightMain = new Regex(
            @"void\s+main\s*\(\s*void\s*\)\s*\{\s*vec4 color = texture\(colorTex, texcoord\);\s*" +
            @"float glowLevel = texture\(glowTex, texcoord\)\.r \* color\.a;\s*" +
            @"float bloomIntensity = ambientBloomLevel \+ 3\*glowLevel \+ extraBloom;\s*" +
            @"outColor = color \* bloomIntensity;\s*(//[^\n]*\n\s*)*\}");

        static readonly Edit[] Edits =
        {
            // pcf4: 3x3 bilinear compare taps → 4 weighted taps covering the same 4x4 texels with the same weights
            new Edit { Change = "pcf4", Pass = null, Vs = false, Find = PcfLoop, Repl = PcfRepl },
            new Edit { Change = "pcf4", Pass = null, Vs = true, Find = PcfLoop, Repl = PcfRepl },

            // composeskip: where nothing transparent was drawn (revealage 1 → outColor alpha 0) and glow alpha is 0, the
            // blend (SrcAlpha, OneMinusSrcAlpha) leaves both targets unchanged; discard says the same without the work
            new Edit { Change = "composeskip", Pass = "transparentcompose", Find = Lit("void main(){"),
                Repl = "void main(){\n    if (texelFetch(revealage, ivec2(gl_FragCoord), 0).r == 1.0 && texture(inGlow, v_texcoord).a == 0.0) discard;\n",
                MustHave = new[] { "float anet = 1.0 - texelFetch(revealage, ivec2(gl_FragCoord), 0).r;", "outColor = vec4(unproject(k), anet);", "outGlow = texture(inGlow, v_texcoord);" } },

            // noluma: FXAA reads the scene texture and makes the luma (alpha) itself, the formula luma.fsh stores
            new Edit { Change = "noluma", Pass = "final", Find = Lit("#define FxaaTexTop(t, p) textureLod(t, p, 0.0)"),
                // as the luma pass stores it: luma = dot(rgb) from the scene, then all four channels rounded to half
                // floats (RGBA16F target, round to nearest even; every non-zero value here is a normal half)
                Repl = "float fxaaH16(float x) { uint u = floatBitsToUint(x); u += 0xFFFu + ((u >> 13) & 1u); return uintBitsToFloat(u & ~0x1FFFu); }\n" +
                       "    vec4 fxaaRgbL(vec4 c) { float l = dot(c.rgb, vec3(0.299, 0.587, 0.114)); return vec4(fxaaH16(c.r), fxaaH16(c.g), fxaaH16(c.b), fxaaH16(l)); }\n" +
                       "    #define FxaaTexTop(t, p) fxaaRgbL(textureLod(t, p, 0.0))",
                MustHave = new[] { "#define FXAA_GATHER4_ALPHA 0", "uniform sampler2D primaryScene" } },
            new Edit { Change = "noluma", Pass = "final", Find = Lit("#define FxaaTexOff(t, p, o, r) textureLodOffset(t, p, 0.0, o)"),
                Repl = "#define FxaaTexOff(t, p, o, r) fxaaRgbL(textureLodOffset(t, p, 0.0, o))" },

            // ssaoz: the kernel's depth taps read a copy of gPosition.z (same half floats, same sampler state)
            new Edit { Change = "ssaoz", Pass = "ssao", Find = Lit("uniform sampler2D gPosition;"), Repl = "uniform sampler2D gPosition;\nuniform sampler2D gDepthZ;" },
            new Edit { Change = "ssaoz", Pass = "ssao", Find = Lit("texture(gPosition, offset.xy).z"), Repl = "texture(gDepthZ, offset.xy).r" },

            // fbhalf: each half-resolution texel holds the mean of the 2x2 full-resolution bright values, which is what the
            // first blur's bilinear tap at the 2x2 block's centre read before
            new Edit { Change = "fbhalf", Pass = "findbright", Find = FindBrightMain,
                Repl = "void main(void)\n{\n\tivec2 p0 = ivec2(gl_FragCoord.xy) * 2; vec4 acc = vec4(0.0);\n" +
                       "\tfor (int i = 0; i < 4; i++) { ivec2 p = p0 + ivec2(i & 1, i >> 1); vec4 color = texelFetch(colorTex, p, 0); " +
                       "float glowLevel = texelFetch(glowTex, p, 0).r * color.a; float bloomIntensity = ambientBloomLevel + 3*glowLevel + extraBloom; acc += color * bloomIntensity; }\n" +
                       "\toutColor = acc * 0.25;\n}\n" },

            // farclip (Farseer): the same distance range cut by clip planes in the vertex shader instead of a discard
            new Edit { Change = "farclip", Pass = "region", Vs = true,
                Find = new Regex(@"(dist = \(length\(worldPos\.xz\) - distStart\) / \(farViewDistance - distStart - 512\);)"),
                Repl = "$1 gl_ClipDistance[0] = dist; gl_ClipDistance[1] = 1.0 - dist;" },
            new Edit { Change = "farclip", Pass = "region", Find = Lit("if (dist < 0.0 || dist > 1.0) discard;"), Repl = "" },
        };

        static readonly string[] ShaderChanges = Ledger.All.Where(c => c.Shader).Select(c => c.Name).ToArray();
        static bool Relevant(string change, string pass) => Edits.Any(e => e.Change == change && (e.Pass == null || e.Pass == pass));

        /// <summary>Should this program get the change's edits now?</summary>
        static bool Desired(string change, string pass)
        {
            if (Ledger.Failed || Ledger.StandsAside(change) || !Ledger.Wanted(change)) return false;
            if (change == "farclip" && (pass != "region" || AccessTools.TypeByName("Farseer.Client.FarRegionRenderer") == null)) return false;
            return true;
        }

        static int Mask(string pass)
        {
            int m = 0;
            for (int i = 0; i < ShaderChanges.Length; i++) if (Relevant(ShaderChanges[i], pass) && Desired(ShaderChanges[i], pass)) m |= 1 << i;
            return m;
        }

        // what each linked program was built with, and which programs hold which change
        static readonly Dictionary<string, int> linkedMask = new();
        static readonly Dictionary<string, HashSet<ShaderProgram>> applied = new();
        public static bool Holds(string change, ShaderProgramBase p) => p != null && !Ledger.Failed && applied.TryGetValue(change, out var s) && p is ShaderProgram sp && s.Contains(sp);

        /// <summary>True when some linked program was built with other edits than it should have now (a reload is due).</summary>
        public static bool Stale()
        {
            foreach (var kv in linkedMask) if (Mask(kv.Key) != kv.Value) return true;
            return false;
        }

        // ------------------------------------------------------------ the link hook
        sealed class Undo { public Shader Sh; public string Code; public int Id; }
        [ThreadStatic] static List<Undo> pending;
        [ThreadStatic] static bool retrying;

        internal static void CreatePrefix(ShaderProgram program)
        {
            pending = null;
            PostChanges.ProgramsRelinked();
            if (retrying || program?.PassName == null) return;
            try
            {
                string pass = program.PassName;
                int mask = Mask(pass);
                linkedMask[pass] = mask;
                foreach (var set in applied.Values) set.Remove(program);
                if (mask == 0) return;
                var undo = new List<Undo>();
                var got = new List<string>();
                for (int i = 0; i < ShaderChanges.Length; i++)
                {
                    if ((mask & (1 << i)) == 0) continue;
                    string ch = ShaderChanges[i];
                    if (TryChange(program, ch, undo)) got.Add(ch);
                }
                if (undo.Count == 0) return;
                foreach (var u in undo.GroupBy(u => u.Sh).Select(g => g.First()))
                {
                    if (!u.Sh.Compile())
                    {
                        Core.Log($"Render optimisations: '{pass}' didn't compile with {string.Join(", ", got)}; using the game's shader");
                        Revert(undo);
                        return;
                    }
                }
                pending = undo;
                foreach (var ch in got) { if (!applied.TryGetValue(ch, out var s)) applied[ch] = s = new(); s.Add(program); }
                LogOnce(pass + string.Join(",", got), $"Render optimisations: '{pass}' built with {string.Join(", ", got)}");
            }
            catch (Exception e) { Core.Log("Render optimisations: shader edit failed: " + e.Message); }
        }

        /// <summary>Applies every edit of one change to the program, or none of them.</summary>
        static bool TryChange(ShaderProgram p, string change, List<Undo> undo)
        {
            var mine = Edits.Where(e => e.Change == change && (e.Pass == null || e.Pass == p.PassName)).ToList();
            var work = new Dictionary<Shader, string>();
            bool any = false;
            foreach (var e in mine)
            {
                var sh = e.Vs ? (Shader)p.VertexShader : p.FragmentShader;
                if (sh?.Code == null) { if (e.Pass == null) continue; return false; }
                string code = work.TryGetValue(sh, out var c) ? c : sh.Code;
                string flat = code.Replace("\r\n", "\n");
                int n = e.Find.Matches(flat).Count;
                if (e.Pass == null) { if (n == 0) continue; } // pcf4: only shaders that include the shadow code
                else if (n != 1) { LogOnce(change + p.PassName + "miss", $"Render optimisations: {change}: '{p.PassName}' isn't the shader it was written against; left alone"); return false; }
                foreach (var must in e.MustHave)
                    if (!flat.Contains(must)) { LogOnce(change + p.PassName + "must", $"Render optimisations: {change}: '{p.PassName}' lacks \"{must}\"; left alone"); return false; }
                work[sh] = e.Find.Replace(flat, e.Repl);
                any = true;
            }
            if (!any) return false;
            foreach (var kv in work)
            {
                if (!undo.Any(u => u.Sh == kv.Key)) undo.Add(new Undo { Sh = kv.Key, Code = kv.Key.Code, Id = kv.Key.ShaderId });
                kv.Key.Code = kv.Value;
            }
            return true;
        }

        static void Revert(List<Undo> undo)
        {
            foreach (var u in undo)
            {
                if (u.Sh.ShaderId != u.Id && u.Sh.ShaderId != 0) GL.DeleteShader(u.Sh.ShaderId);
                u.Sh.Code = u.Code; u.Sh.ShaderId = u.Id;
            }
        }

        /// <summary>The program didn't link with the edits: link it again as the game made it.</summary>
        internal static void CreatePostfix(ShaderProgram program, ref bool __result, ClientPlatformWindows __instance)
        {
            var undo = pending; pending = null;
            if (__result || undo == null || retrying) return;
            try
            {
                Core.Log($"Render optimisations: '{program.PassName}' didn't link with its edits; linking the game's shader");
                Revert(undo);
                foreach (var set in applied.Values) set.Remove(program);
                retrying = true;
                __result = (bool)Ledger.CreateProgram.Invoke(__instance, new object[] { program });
            }
            catch (Exception e) { Core.Log("Render optimisations: relink failed: " + e.Message); }
            finally { retrying = false; }
        }

        static readonly HashSet<string> logged = new();
        static void LogOnce(string key, string msg) { if (logged.Add(key)) Core.Log(msg); }
    }
}
