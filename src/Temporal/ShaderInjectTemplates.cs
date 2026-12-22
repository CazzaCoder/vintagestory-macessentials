using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace MacDisplay.Temporal
{
    // The text side of the shader injector. No GL and no game types in this file, so the offline harness
    // compiles it as it is and runs it over the game's and the mods' GLSL.
    //
    // What it does to a program :
    //  - every family: declares "layout(location = 4) out vec4 mefx_motion;" right before the fragment shader's main()
    //    and writes it as main()'s first statement, so discard and early returns are covered;
    //  - Static / Reactive: mefx_motion = vec4(0, 0, MEFX_REACTIVE, 0)  (A = 0: the resolve derives motion from depth);
    //  - Dynamic: the vertex shader also computes last frame's clip position into "out vec3 mefx_prevClip" and the
    //    fragment shader writes vec4(prevUV - curUVunjittered, MEFX_REACTIVE, 1);
    //  - Compose (transparentcompose): mefx_motion = vec4(0, 0, OIT coverage, 0); Frame masks it to B with MAX.
    //
    // Which variant of a program is an OIT one is decided HERE from the program's real defines, not with an
    // "#if USEOIT == 0" in the GLSL: ShaderProgramBase's constructor sets Oit = true (ShaderProgramBase::.ctor),
    // so every fragment shader except the two entityanimated variants with Oit = false is compiled with
    // "#define USEOIT 1" whether it uses it or not. A program is left alone when, with its own defines applied, its
    // fragment shader already has an output at location 4 or higher (that is what oit.fsh declares under USEOIT > 0).
    public static class ShaderInjectTemplates
    {
        // ------------------------------------------------------------ the GLSL that gets inserted
        /// <summary>Static and Reactive: the motion value. Extensions replace this one line with
        /// <see cref="DynamicMotionFunction"/> when they add a mefx_prevClip varying to the vertex shader.</summary>
        public const string StaticMotionDefine = "#define MEFX_MOTION() vec4(0.0, 0.0, MEFX_REACTIVE, 0.0)";

        /// <summary>Dynamic: declarations plus vec4 MEFX_MOTION(). RG = prevUV - curUV with both unjittered (the
        /// measured MetalFX convention), B = reactive, A = 1 (explicit).
        /// A previous position at or behind the previous camera plane (or a zero mefx_prevViewProj, which is what is
        /// uploaded while there is no valid history) can't be projected: those pixels say "derive from depth".</summary>
        public const string DynamicMotionFunction =
            "in vec3 mefx_prevClip;\n" +
            "uniform vec2 mefx_invRenderSize;\n" +
            "uniform vec2 mefx_jitterUV;\n" +
            "vec4 MEFX_MOTION() {\n" +
            "\tif (mefx_prevClip.z <= 0.000001) return vec4(0.0, 0.0, MEFX_REACTIVE, 0.0); // mefx: no usable previous position\n" +
            "\tvec2 mefx_cur = gl_FragCoord.xy * mefx_invRenderSize - mefx_jitterUV;\n" +
            "\tvec2 mefx_prv = mefx_prevClip.xy / mefx_prevClip.z * 0.5 + 0.5;\n" +
            "\treturn vec4(mefx_prv - mefx_cur, MEFX_REACTIVE, 1.0); // mefx\n" +
            "} // mefx";

        /// <summary>Plan.Reason when the sources already carry mefx names (a program compiled a second time without
        /// its sources being reloaded): nothing is added again.</summary>
        public const string AlreadyInjected = "already has mefx names";

        public const string MotionOutDecl = "layout(location = 4) out vec4 mefx_motion;";
        public const string MotionWrite = "mefx_motion = MEFX_MOTION();";
        /// <summary>transparentcompose: coverage of everything drawn into the OIT buffers (the shader's own "anet").</summary>
        public const string ComposeWrite = "mefx_motion = vec4(0.0, 0.0, 1.0 - texelFetch(revealage, ivec2(gl_FragCoord.xy), 0).r, 0.0);";

        // Dynamic vertex shader. mefx_base is the position before the wind/glitch warps, mefx_prev4 the previous clip
        // position, mefx_clip0 gl_Position as projected: what the shader adds to gl_Position afterwards (standard.vsh:
        // "gl_Position.w += extraZOffset") is added to the previous position too, so a thing that didn't move gets
        // exactly zero motion.
        public const string VsGlobals = "vec4 mefx_base; vec4 mefx_clip0; vec4 mefx_prev4;";
        public const string VsCaptureBase = "mefx_base = worldPos;";
        /// <summary>Previous world position (camera-relative to the previous camera), no bones. Wind replaces the
        /// "(worldPos - mefx_base)" term (this frame's warp offset) with the previous frame's.</summary>
        public const string VsPrevWorldPlain =
            "vec4 mefx_wPrev = (mefx_hasPrevModel == 1) ? mefx_prevModelMatrix * vec4(vertexPositionIn, 1.0) + (worldPos - mefx_base) : vec4(worldPos.xyz + mefx_camDelta, 1.0);";
        public const string VsProject = "mefx_prev4 = mefx_prevViewProj * mefx_wPrev; mefx_clip0 = gl_Position;";
        public const string VsWriteEnd = "mefx_prevClip = (mefx_prev4 + (gl_Position - mefx_clip0)).xyw;";
        public const string VsWriteNow = "mefx_prevClip = mefx_prev4.xyw;";

        /// <summary>Previous world position with bones. {0} = the Animation block's instance name, {1} = the joint index.</summary>
        static string VsPrevWorldBones(string instance, string joint) =>
            "vec4 mefx_wPrev = vec4(worldPos.xyz + mefx_camDelta, 1.0);\n" +
            "\tif (mefx_hasPrevModel + mefx_hasPrevBones > 0) {\n" +
            "\t\tvec4 mefx_l = vec4(vertexPositionIn, 1.0);\n" +
            $"\t\tif (mefx_hasPrevBones == 1) mefx_l = {Mefx.PrevBonesInstance}.values[{joint}] * mefx_l; else mefx_l = {instance}.values[{joint}] * mefx_l; // mefx\n" +
            "\t\tif (mefx_hasPrevModel == 1) mefx_wPrev = mefx_prevModelMatrix * mefx_l; else mefx_wPrev = modelMatrix * mefx_l + vec4(mefx_camDelta, 0.0);\n" +
            "\t\tmefx_wPrev += worldPos - mefx_base;\n" +
            "\t} // mefx";

        // ------------------------------------------------------------ result of planning one program
        public sealed class Insertion
        {
            /// <summary>Offset in the ORIGINAL source.</summary>
            public int Pos;
            public string Text;
        }

        public sealed class Plan
        {
            public string PassName;
            /// <summary>What was applied. None = the program is left alone.</summary>
            public Family Family;
            /// <summary>What the table or the pattern asked for, before any fallback.</summary>
            public Family Wanted;
            /// <summary>"table", "pattern" or "-".</summary>
            public string Source = "-";
            /// <summary>New sources; null = that shader is unchanged.</summary>
            public string Vs, Fs;
            public List<Insertion> VsInsertions = new(), FsInsertions = new();
            /// <summary>Anchors that were found, for the report ("-" = none needed).</summary>
            public string VsAnchors = "-", FsAnchors = "-";
            /// <summary>Why it was skipped, or why it fell back to a lesser family. Null = as wanted.</summary>
            public string Reason;
            public float Reactive;
            public bool PrevBones;
            /// <summary>Extra defines this variant was compiled with (ALLOWDEPTHOFFSET, GLOWSUB, USEOIT 0...).</summary>
            public string Variant = "";

            public bool Changed => Vs != null || Fs != null;
        }

        // ------------------------------------------------------------ planning
        static readonly Regex MainOpen = new Regex(@"\bvoid\s+main\s*\(\s*(?:void)?\s*\)\s*\{");
        static readonly Regex OutDecl = new Regex(
            @"(?<![\w.])(?:layout\s*\((?<lay>[^)]*)\)\s*)?(?:(?:flat|smooth|noperspective|centroid|sample|invariant|highp|mediump|lowp)\s+)*out\s+(?:(?:highp|mediump|lowp)\s+)?(?<type>\w+)\s+(?<name>\w+)\s*(?:\[[^\]]*\]\s*)?;");
        static readonly Regex LocationQ = new Regex(@"\blocation\s*=\s*(\d+)");
        static readonly Regex Legacy = new Regex(@"\bgl_Frag(?:Color|Data)\b");
        static readonly Regex OursAlready = new Regex(@"\b(?:mefx_|MEFX_|Mefx)\w*");
        static readonly Regex ProjPattern = new Regex(@"\bgl_Position\s*=\s*projectionMatrix\s*\*\s*\w+\s*;");
        static readonly Regex ProjAnchor = new Regex(@"\bgl_Position\s*=\s*projectionMatrix\s*\*\s*[^;{}]+;");
        static readonly Regex GlPosAssign = new Regex(@"\bgl_Position\s*=(?!=)");
        static readonly Regex ViewTimesWorld = new Regex(@"=\s*viewMatrix\s*\*\s*worldPos\s*;");
        static readonly Regex AnimBlock = new Regex(@"\buniform\s+Animation\s*\{\s*mat4\s+values\s*\[\s*(?<size>[^\]]+?)\s*\]\s*;\s*\}\s*(?<inst>\w+)\s*;");
        static readonly Regex AnimModelMat = new Regex(@"\bmat4\s+(?<mat>\w+)\s*=\s*modelMatrix\s*\*\s*(?<inst>\w+)\s*\.\s*values\s*\[\s*(?<joint>\w+)\s*\]\s*;");
        static readonly Regex Return = new Regex(@"\breturn\b");
        const string LocalPos = @"vec4\s*\(\s*vertexPositionIn\s*,\s*1(?:\.0*)?\s*\)";

        static string Num(float f) => f.ToString("0.0###", CultureInfo.InvariantCulture);

        /// <summary>Plans the injection for one program. Pure: nothing is compiled here.</summary>
        /// <param name="cap">Highest family allowed (Static caps a Dynamic program to the static template).</param>
        public static Plan Build(string passName, string vsPrefix, string vsCode, string fsPrefix, string fsCode,
                                 bool hasGeometryShader, Family cap = Family.DynamicInstanced)
        {
            var plan = new Plan { PassName = passName ?? "?", Variant = VariantOf(vsPrefix, fsPrefix) };
            if (vsCode == null || fsCode == null) { plan.Reason = "no source"; return plan; }

            bool known = Mefx.KnownFamilies.TryGetValue(plan.PassName, out Family wanted);
            if (known && wanted == Family.None) { plan.Source = "table"; plan.Reason = "not a Primary world pass"; return plan; }

            var fsPre = new Preprocessor(); string fsMask = fsPre.Mask(fsPrefix, fsCode);
            var vsPre = new Preprocessor(); string vsMask = vsPre.Mask(vsPrefix, vsCode);

            if (!known)
            {
                // a program nobody listed (a mod's world shader): only the plain "projects with projectionMatrix,
                // writes the G-buffer outputs" shape is taken
                if (!ProjPattern.IsMatch(vsMask)) { plan.Reason = "unknown program, no 'gl_Position = projectionMatrix * x;'"; return plan; }
                if (fsPre.Uncertain || vsPre.Uncertain) { plan.Reason = "unknown program, preprocessor conditions not understood"; return plan; }
                wanted = Family.Static;
                plan.Source = "pattern";
            }
            else plan.Source = "table";
            if (wanted == Family.DynamicInstanced) wanted = Family.Reactive; // v2 programs start from the reactive template; Instanced's transform upgrades them
            plan.Wanted = wanted;

            // ---- fragment shader: every family
            if (OursAlready.IsMatch(fsCode) || OursAlready.IsMatch(vsCode)) { plan.Reason = AlreadyInjected; return plan; }
            var fsMain = MainOpen.Match(fsMask);
            if (!fsMain.Success) { plan.Reason = "fragment main() not found"; return plan; }
            if (Legacy.IsMatch(fsMask)) { plan.Reason = "writes gl_FragColor/gl_FragData"; return plan; }
            int outs = 0, unlocated = 0, maxLoc = -1;
            int scanned = 0, depth = 0;
            foreach (Match m in OutDecl.Matches(fsMask))
            {
                depth += Depth(fsMask, scanned, m.Index); scanned = m.Index;
                if (depth != 0) continue; // only global declarations
                outs++;
                var lq = LocationQ.Match(m.Groups["lay"].Value);
                if (lq.Success) maxLoc = Math.Max(maxLoc, int.Parse(lq.Groups[1].Value, CultureInfo.InvariantCulture)); else unlocated++;
            }
            if (maxLoc >= Mefx.MotionLocation)
            {
                plan.Reason = $"fragment output at location {maxLoc} (OIT variant or own MRT layout)";
                return plan;
            }
            if (!known && (outs == 0 || unlocated > 0)) { plan.Reason = "unknown program, fragment outputs without explicit locations"; return plan; }

            float reactive = Mefx.ReactiveDefaults.TryGetValue(plan.PassName, out float rv) ? rv : 0f;
            plan.Reactive = reactive;

            if (wanted == Family.Compose)
            {
                if (!Regex.IsMatch(fsMask, @"\buniform\s+sampler2D\s+revealage\s*;")) { plan.Reason = "compose: 'uniform sampler2D revealage' not found"; return plan; }
                var fe = new Editor(fsCode);
                fe.BeforeLine(fsMain.Index, $"#define {Mefx.DefInjected} {(int)Family.Compose}\n{MotionOutDecl}");
                fe.After(fsMain.Index + fsMain.Length, ComposeWrite);
                plan.Fs = fe.Apply(plan.FsInsertions);
                plan.Family = Family.Compose; plan.FsAnchors = "main,revealage";
                return plan;
            }

            // ---- vertex shader: Dynamic only. Both halves or neither (ShaderRepair would quietly zero an unwritten input).
            string vsNew = null; bool bones = false; string vsAnchors = "-";
            Family family = wanted;
            if (wanted == Family.Dynamic)
            {
                string why = null;
                if (cap < Family.Dynamic) why = "capped to static";
                else if (hasGeometryShader) why = "has a geometry shader";
                else vsNew = DynamicVertex(vsCode, vsMask, plan.VsInsertions, out bones, out vsAnchors, out why);
                if (vsNew == null) { family = reactive > 0 ? Family.Reactive : Family.Static; plan.Reason = "dynamic → static: " + why; plan.VsInsertions.Clear(); }
            }
            plan.VsAnchors = vsAnchors;

            var e = new Editor(fsCode);
            var decl = new StringBuilder();
            decl.Append("#define ").Append(Mefx.DefInjected).Append(' ').Append((int)family).Append('\n');
            decl.Append("#define ").Append(Mefx.DefReactive).Append(' ').Append(Num(reactive)).Append('\n');
            decl.Append(MotionOutDecl).Append('\n');
            decl.Append(family == Family.Dynamic ? DynamicMotionFunction : StaticMotionDefine);
            e.BeforeLine(fsMain.Index, decl.ToString());
            if (!(family == Family.Static && CostSwitch.NoStaticWrite)) e.After(fsMain.Index + fsMain.Length, MotionWrite); // cost switch
            plan.Fs = e.Apply(plan.FsInsertions);
            plan.Vs = vsNew;
            plan.Family = family;
            plan.PrevBones = bones;
            plan.FsAnchors = "main,out4";
            return plan;
        }

        /// <summary>The Dynamic vertex template. Null (with the reason) when an anchor is missing.</summary>
        static string DynamicVertex(string code, string mask, List<Insertion> record, out bool bones, out string anchors, out string why)
        {
            bones = false; anchors = "-"; why = null;
            var main = MainOpen.Match(mask);
            if (!main.Success) { why = "vertex main() not found"; return null; }
            int bodyStart = main.Index + main.Length;
            int close = MatchBrace(mask, bodyStart);
            if (close < 0) { why = "vertex main() has no closing brace"; return null; }
            if (!Regex.IsMatch(mask, @"\buniform\s+mat4\s+modelMatrix\s*;") || !Regex.IsMatch(mask, @"\buniform\s+mat4\s+projectionMatrix\s*;"))
            { why = "no modelMatrix/projectionMatrix uniforms"; return null; }
            if (!Regex.IsMatch(mask, @"\bin\s+vec3\s+vertexPositionIn\s*;")) { why = "no 'in vec3 vertexPositionIn'"; return null; }

            // gl_Position = projectionMatrix * X;  exactly one assignment, straight in main's block
            var assigns = GlPosAssign.Matches(mask, bodyStart);
            int nAssign = 0; foreach (Match a in assigns) if (a.Index < close) nAssign++;
            var proj = ProjAnchor.Match(mask, bodyStart);
            if (!proj.Success || proj.Index > close || nAssign != 1) { why = "anchor 'gl_Position = projectionMatrix * x;' not found exactly once"; return null; }
            if (Depth(mask, bodyStart, proj.Index) != 0) { why = "gl_Position is assigned inside a nested block"; return null; }
            if (!ViewTimesWorld.IsMatch(mask.Substring(bodyStart, close - bodyStart))) { why = "anchor '= viewMatrix * worldPos;' not found"; return null; }

            // worldPos = modelMatrix * vec4(vertexPositionIn, 1.0);   or the same through  mat4 m = modelMatrix * Bones.values[joint];
            Match world; string prevWorld; var list = new List<string> { "glpos", "view" };
            var anim = AnimBlock.Match(mask);
            var amat = AnimModelMat.Match(mask, bodyStart);
            if (anim.Success && amat.Success && amat.Index < close && amat.Groups["inst"].Value == anim.Groups["inst"].Value)
            {
                world = new Regex(@"\bworldPos\s*=\s*" + Regex.Escape(amat.Groups["mat"].Value) + @"\s*\*\s*" + LocalPos + @"\s*;").Match(mask, bodyStart);
                prevWorld = VsPrevWorldBones(anim.Groups["inst"].Value, amat.Groups["joint"].Value);
                bones = true; list.Add("bones");
            }
            else
            {
                world = new Regex(@"\bworldPos\s*=\s*modelMatrix\s*\*\s*" + LocalPos + @"\s*;").Match(mask, bodyStart);
                prevWorld = VsPrevWorldPlain;
            }
            if (!world.Success || world.Index > proj.Index) { why = "anchor 'worldPos = modelMatrix * vec4(vertexPositionIn, 1.0);' not found before gl_Position"; bones = false; return null; }
            if (Depth(mask, bodyStart, world.Index) != 0) { why = "worldPos is assigned inside a nested block"; bones = false; return null; }
            list.Add("world");

            // the previous position is finished at the end of main (after anything added to gl_Position); if main can
            // return early, right after the projection instead
            bool atEnd = !Return.IsMatch(mask.Substring(bodyStart, close - bodyStart));
            list.Add(atEnd ? "end" : "noend");

            var decl = new StringBuilder();
            decl.Append("#define ").Append(Mefx.DefInjected).Append(' ').Append((int)Family.Dynamic).Append('\n');
            decl.Append("out vec3 mefx_prevClip;\n");
            decl.Append("uniform mat4 mefx_prevViewProj;\n");
            decl.Append("uniform vec3 mefx_camDelta;\n");
            decl.Append("uniform mat4 mefx_prevModelMatrix;\n");
            decl.Append("uniform int mefx_hasPrevModel;\n");
            if (bones)
            {
                decl.Append("uniform int mefx_hasPrevBones;\n");
                decl.Append("layout(std140) uniform ").Append(Mefx.PrevBonesBlock).Append(" { mat4 values[").Append(anim.Groups["size"].Value)
                    .Append("]; } ").Append(Mefx.PrevBonesInstance).Append("; // mefx\n");
            }
            decl.Append(VsGlobals);

            var e = new Editor(code);
            e.BeforeLine(main.Index, decl.ToString());
            e.After(world.Index + world.Length, VsCaptureBase);
            e.After(proj.Index + proj.Length, prevWorld + "\n\t" + VsProject + (atEnd ? "" : "\n\t" + VsWriteNow));
            if (atEnd) e.BeforeClose(close, VsWriteEnd);
            anchors = string.Join(",", list);
            return e.Apply(record);
        }

        // ------------------------------------------------------------ helpers shared with the extension transforms (Instanced, Wind)
        /// <summary>Changes the family a transformed fragment shader reports (its "#define MEFX_INJECTED n" line).
        /// ShaderInject reads the family back from that line after the transforms have run.</summary>
        public static bool SetFamily(ref string fs, Family family)
        {
            var m = InjectedDefine.Match(fs);
            if (!m.Success) return false;
            fs = fs.Substring(0, m.Groups[1].Index) + ((int)family).ToString(CultureInfo.InvariantCulture) + fs.Substring(m.Groups[1].Index + m.Groups[1].Length);
            return true;
        }

        /// <summary>The family written in a shader's "#define MEFX_INJECTED n" line; None when there is none.</summary>
        public static Family FamilyIn(string code)
        {
            var m = code == null ? Match.Empty : InjectedDefine.Match(code);
            return m.Success && int.TryParse(m.Groups[1].Value, out int n) && Enum.IsDefined(typeof(Family), n) ? (Family)n : Family.None;
        }

        static readonly Regex InjectedDefine = new Regex(@"^[ \t]*#define[ \t]+" + Mefx.DefInjected + @"[ \t]+(\d+)", RegexOptions.Multiline);

        /// <summary>Inserts global declarations right before main() (comments and inactive #if branches are not looked at;
        /// pass the shader's PrefixCode so its defines count). False when main() isn't found.</summary>
        public static bool InsertBeforeMain(ref string code, string prefix, string declarations)
        {
            string mask = new Preprocessor().Mask(prefix, code);
            var m = MainOpen.Match(mask); if (!m.Success) return false;
            var e = new Editor(code); e.BeforeLine(m.Index, declarations); code = e.Apply(null); return true;
        }

        /// <summary>Inserts statements as the first thing in main().</summary>
        public static bool InsertAtMainStart(ref string code, string prefix, string statements)
        {
            string mask = new Preprocessor().Mask(prefix, code);
            var m = MainOpen.Match(mask); if (!m.Success) return false;
            var e = new Editor(code); e.After(m.Index + m.Length, statements); code = e.Apply(null); return true;
        }

        /// <summary>Inserts statements as the last thing in main(). False when main() can return early or isn't found.</summary>
        public static bool InsertAtMainEnd(ref string code, string prefix, string statements)
        {
            string mask = new Preprocessor().Mask(prefix, code);
            var m = MainOpen.Match(mask); if (!m.Success) return false;
            int start = m.Index + m.Length, close = MatchBrace(mask, start);
            if (close < 0 || Return.IsMatch(mask.Substring(start, close - start))) return false;
            var e = new Editor(code); e.BeforeClose(close, statements); code = e.Apply(null); return true;
        }

        /// <summary>The source with comments, preprocessor lines and inactive #if branches blanked (same length and
        /// line structure), for the defines in <paramref name="prefix"/>. Search this, edit the original.</summary>
        public static string ActiveText(string prefix, string code) => new Preprocessor().Mask(prefix, code);

        // ------------------------------------------------------------ internals
        static string VariantOf(string vsPrefix, string fsPrefix)
        {
            // the defines that tell copies of one pass apart; the settings-driven ones are the same for every program
            var sb = new StringBuilder();
            foreach (var d in new[] { "ALLOWDEPTHOFFSET", "GLOWSUB", "VEC3SCALE" })
                if (Regex.IsMatch((vsPrefix ?? "") + "\n" + (fsPrefix ?? ""), @"#define\s+" + d + @"\b")) sb.Append(sb.Length > 0 ? "," : "").Append(d);
            if (Regex.IsMatch(fsPrefix ?? "", @"#define\s+USEOIT\s+0\b")) sb.Append(sb.Length > 0 ? "," : "").Append("USEOIT=0");
            return sb.ToString();
        }

        static int MatchBrace(string mask, int from)
        {
            int depth = 1;
            for (int i = from; i < mask.Length; i++)
            {
                char c = mask[i];
                if (c == '{') depth++;
                else if (c == '}' && --depth == 0) return i;
            }
            return -1;
        }

        static int Depth(string mask, int from, int to)
        {
            int depth = 0;
            for (int i = from; i < to && i < mask.Length; i++) { if (mask[i] == '{') depth++; else if (mask[i] == '}') depth--; }
            return depth;
        }

        /// <summary>Collects insertions against the original text and applies them back to front.</summary>
        sealed class Editor
        {
            readonly string code;
            readonly List<(int Pos, int Seq, string Text)> ins = new();
            public Editor(string code) { this.code = code; }

            int LineStart(int i) { int n = i <= 0 ? -1 : code.LastIndexOf('\n', i - 1); return n + 1; }
            int LineEnd(int i) { int n = code.IndexOf('\n', i); return n < 0 ? code.Length : n; }
            static bool Blank(string s, int a, int b) { for (int i = a; i < b; i++) if (!char.IsWhiteSpace(s[i])) return false; return true; }

            /// <summary>Whole lines before the line that holds offset i (global declarations before "void main").</summary>
            public void BeforeLine(int i, string lines)
            {
                int ls = LineStart(i);
                if (Blank(code, ls, i)) ins.Add((ls, ins.Count, lines + "\n"));
                else ins.Add((i, ins.Count, "\n" + lines + "\n"));
            }

            /// <summary>Statements on their own line(s) right after offset i (after a ';' or main's '{').</summary>
            public void After(int i, string statements)
            {
                // nothing else on the line: go after its end (keeps a CR of a CRLF file with its own line)
                int le = LineEnd(i);
                if (Blank(code, i, le)) ins.Add((le, ins.Count, "\n\t" + statements));
                else ins.Add((i, ins.Count, "\n\t" + statements + "\n"));
            }

            /// <summary>Statements on their own line(s) right before main's closing brace at offset i.</summary>
            public void BeforeClose(int i, string statements)
            {
                int ls = LineStart(i);
                if (Blank(code, ls, i)) ins.Add((ls, ins.Count, "\t" + statements + "\n"));
                else ins.Add((i, ins.Count, "\n\t" + statements + "\n"));
            }

            public string Apply(List<Insertion> record)
            {
                ins.Sort((a, b) => a.Pos != b.Pos ? b.Pos.CompareTo(a.Pos) : b.Seq.CompareTo(a.Seq));
                var sb = new StringBuilder(code);
                foreach (var (pos, _, text) in ins) sb.Insert(pos, text);
                if (record != null)
                {
                    var asc = new List<(int Pos, int Seq, string Text)>(ins);
                    asc.Sort((a, b) => a.Pos != b.Pos ? a.Pos.CompareTo(b.Pos) : a.Seq.CompareTo(b.Seq));
                    foreach (var (pos, _, text) in asc) record.Add(new Insertion { Pos = pos, Text = text });
                }
                return sb.ToString();
            }
        }

        /// <summary>Just enough of the GLSL preprocessor to know which lines are compiled: #define/#undef of plain
        /// macros and #if/#ifdef/#ifndef/#elif/#else/#endif with integer expressions and defined().</summary>
        public sealed class Preprocessor
        {
            readonly Dictionary<string, string> macros = new(StringComparer.Ordinal);
            readonly List<(bool ParentActive, bool Taken, bool Active)> stack = new();
            /// <summary>True when a condition used something this can't evaluate (the affected branch is treated as off).</summary>
            public bool Uncertain;

            bool Active => stack.Count == 0 || stack[stack.Count - 1].Active;

            /// <summary>Returns code with comments, directive lines and inactive lines replaced by spaces.</summary>
            public string Mask(string prefix, string code)
            {
                if (!string.IsNullOrEmpty(prefix)) Run(StripComments(prefix), null);
                string stripped = StripComments(code ?? "");
                var o = stripped.ToCharArray();
                Run(stripped, o);
                return new string(o);
            }

            public static string StripComments(string s)
            {
                var o = s.ToCharArray();
                int n = o.Length;
                for (int i = 0; i < n; i++)
                {
                    if (o[i] != '/' || i + 1 >= n) continue;
                    if (o[i + 1] == '/')
                    {
                        while (i < n && o[i] != '\n') { if (o[i] != '\r') o[i] = ' '; i++; }
                    }
                    else if (o[i + 1] == '*')
                    {
                        int end = s.IndexOf("*/", i + 2, StringComparison.Ordinal);
                        int stop = end < 0 ? n : end + 2;
                        for (; i < stop; i++) if (o[i] != '\n' && o[i] != '\r') o[i] = ' ';
                        i--;
                    }
                }
                return new string(o);
            }

            void Run(string text, char[] o)
            {
                int pos = 0, n = text.Length;
                while (pos <= n)
                {
                    int nl = text.IndexOf('\n', pos); if (nl < 0) nl = n;
                    int a = pos; while (a < nl && (text[a] == ' ' || text[a] == '\t')) a++;
                    bool directive = a < nl && text[a] == '#';
                    bool wasActive = Active;
                    if (directive) Directive(text.Substring(a + 1, nl - a - 1));
                    if (o != null && (directive || !wasActive))
                        for (int i = pos; i < nl; i++) if (o[i] != '\r') o[i] = ' ';
                    pos = nl + 1;
                }
            }

            void Directive(string d)
            {
                d = d.Trim();
                if (d.EndsWith("\\", StringComparison.Ordinal)) Uncertain = true; // continued lines aren't joined
                int k = 0; while (k < d.Length && char.IsLetter(d[k])) k++;
                string name = d.Substring(0, k), rest = d.Substring(k).Trim();
                switch (name)
                {
                    case "define":
                        if (!Active) break;
                        int j = 0; while (j < rest.Length && (char.IsLetterOrDigit(rest[j]) || rest[j] == '_')) j++;
                        if (j == 0) break;
                        string id = rest.Substring(0, j);
                        macros[id] = j < rest.Length && rest[j] == '(' ? null : rest.Substring(j).Trim(); // function-like: defined, no value
                        break;
                    case "undef": if (Active) macros.Remove(rest); break;
                    case "if": { bool pa = Active; bool on = pa && Eval(rest); stack.Add((pa, on, on)); break; }
                    case "ifdef": { bool pa = Active; bool on = pa && macros.ContainsKey(rest); stack.Add((pa, on, on)); break; }
                    case "ifndef": { bool pa = Active; bool on = pa && !macros.ContainsKey(rest); stack.Add((pa, on, on)); break; }
                    case "elif":
                        if (stack.Count == 0) { Uncertain = true; break; }
                        {
                            var t = stack[stack.Count - 1];
                            bool on = t.ParentActive && !t.Taken && Eval(rest);
                            stack[stack.Count - 1] = (t.ParentActive, t.Taken || on, on);
                        }
                        break;
                    case "else":
                        if (stack.Count == 0) { Uncertain = true; break; }
                        {
                            var t = stack[stack.Count - 1];
                            bool on = t.ParentActive && !t.Taken;
                            stack[stack.Count - 1] = (t.ParentActive, true, on);
                        }
                        break;
                    case "endif":
                        if (stack.Count == 0) Uncertain = true; else stack.RemoveAt(stack.Count - 1);
                        break;
                }
            }

            // ---- #if expressions
            bool Eval(string expr)
            {
                try { return new Expr(this, expr, 0).Value() != 0; }
                catch (FormatException) { Uncertain = true; return false; }
            }

            sealed class Expr
            {
                readonly Preprocessor pp; readonly string s; readonly int depth; int i;
                public Expr(Preprocessor pp, string s, int depth) { this.pp = pp; this.s = s; this.depth = depth; if (depth > 16) throw new FormatException(); }

                public double Value() { double v = Or(); Ws(); if (i < s.Length) throw new FormatException(); return v; }

                void Ws() { while (i < s.Length && char.IsWhiteSpace(s[i])) i++; }
                bool Op(string op)
                {
                    Ws();
                    if (string.CompareOrdinal(s, i, op, 0, op.Length) != 0) return false;
                    // don't take "&" from "&&", "<" from "<<" or "<=", and so on
                    char next = i + op.Length < s.Length ? s[i + op.Length] : '\0';
                    if (op.Length == 1 && ((op == "&" && next == '&') || (op == "|" && next == '|') || (op == "<" && (next == '<' || next == '=')) ||
                                           (op == ">" && (next == '>' || next == '=')) || (op == "!" && next == '='))) return false;
                    i += op.Length; return true;
                }

                // the side that && or || doesn't need may name undefined macros ("defined(X) && X > 0"): it is parsed, not judged
                int skip;
                double Or() { double v = And(); while (Op("||")) { bool known = v != 0; if (known) skip++; double r = And(); if (known) skip--; v = (known || r != 0) ? 1 : 0; } return v; }
                double And() { double v = BitOr(); while (Op("&&")) { bool known = v == 0; if (known) skip++; double r = BitOr(); if (known) skip--; v = (!known && r != 0) ? 1 : 0; } return v; }
                double BitOr() { double v = BitXor(); while (Op("|")) v = (long)v | (long)BitXor(); return v; }
                double BitXor() { double v = BitAnd(); while (Op("^")) v = (long)v ^ (long)BitAnd(); return v; }
                double BitAnd() { double v = Eq(); while (Op("&")) v = (long)v & (long)Eq(); return v; }
                double Eq()
                {
                    double v = Rel();
                    for (;;)
                    {
                        if (Op("==")) v = v == Rel() ? 1 : 0;
                        else if (Op("!=")) v = v != Rel() ? 1 : 0;
                        else return v;
                    }
                }
                double Rel()
                {
                    double v = Shift();
                    for (;;)
                    {
                        if (Op("<=")) v = v <= Shift() ? 1 : 0;
                        else if (Op(">=")) v = v >= Shift() ? 1 : 0;
                        else if (Op("<")) v = v < Shift() ? 1 : 0;
                        else if (Op(">")) v = v > Shift() ? 1 : 0;
                        else return v;
                    }
                }
                double Shift()
                {
                    double v = Add();
                    for (;;)
                    {
                        if (Op("<<")) v = (long)v << (int)Add();
                        else if (Op(">>")) v = (long)v >> (int)Add();
                        else return v;
                    }
                }
                double Add()
                {
                    double v = Mul();
                    for (;;)
                    {
                        if (Op("+")) v += Mul();
                        else if (Op("-")) v -= Mul();
                        else return v;
                    }
                }
                double Mul()
                {
                    double v = Unary();
                    for (;;)
                    {
                        if (Op("*")) v *= Unary();
                        else if (Op("/")) { double r = Unary(); if (r == 0) { if (skip > 0) { v = 0; continue; } throw new FormatException(); } v = Math.Truncate(v / r); }
                        else if (Op("%")) { double r = Unary(); if ((long)r == 0) { if (skip > 0) { v = 0; continue; } throw new FormatException(); } v = (long)v % (long)r; }
                        else return v;
                    }
                }
                double Unary()
                {
                    if (Op("!")) return Unary() == 0 ? 1 : 0;
                    if (Op("-")) return -Unary();
                    if (Op("+")) return Unary();
                    if (Op("~")) return ~(long)Unary();
                    return Primary();
                }
                double Primary()
                {
                    Ws();
                    if (i >= s.Length) throw new FormatException();
                    char c = s[i];
                    if (c == '(') { i++; double v = Or(); Ws(); if (i >= s.Length || s[i] != ')') throw new FormatException(); i++; return v; }
                    if (char.IsDigit(c) || c == '.')
                    {
                        int a = i;
                        if (c == '0' && i + 1 < s.Length && (s[i + 1] == 'x' || s[i + 1] == 'X'))
                        {
                            i += 2; int h = i; while (i < s.Length && Uri.IsHexDigit(s[i])) i++;
                            long hv = long.Parse(s.Substring(h, i - h), NumberStyles.HexNumber, CultureInfo.InvariantCulture);
                            while (i < s.Length && (s[i] == 'u' || s[i] == 'U')) i++;
                            return hv;
                        }
                        while (i < s.Length && (char.IsDigit(s[i]) || s[i] == '.' || s[i] == 'e' || s[i] == 'E' ||
                               ((s[i] == '+' || s[i] == '-') && (s[i - 1] == 'e' || s[i - 1] == 'E')))) i++;
                        string num = s.Substring(a, i - a);
                        while (i < s.Length && (s[i] == 'u' || s[i] == 'U' || s[i] == 'f' || s[i] == 'F')) i++;
                        return double.Parse(num, NumberStyles.Float, CultureInfo.InvariantCulture);
                    }
                    if (char.IsLetter(c) || c == '_')
                    {
                        int a = i; while (i < s.Length && (char.IsLetterOrDigit(s[i]) || s[i] == '_')) i++;
                        string id = s.Substring(a, i - a);
                        if (id == "defined")
                        {
                            Ws(); bool paren = i < s.Length && s[i] == '('; if (paren) i++;
                            Ws(); int b = i; while (i < s.Length && (char.IsLetterOrDigit(s[i]) || s[i] == '_')) i++;
                            if (i == b) throw new FormatException();
                            string what = s.Substring(b, i - b);
                            if (paren) { Ws(); if (i >= s.Length || s[i] != ')') throw new FormatException(); i++; }
                            return pp.macros.ContainsKey(what) ? 1 : 0;
                        }
                        if (!pp.macros.TryGetValue(id, out string val) || string.IsNullOrWhiteSpace(val))
                        {
                            if (skip > 0) return 0;
                            throw new FormatException(); // undefined or valueless in an expression that counts
                        }
                        return new Expr(pp, val, depth + 1).Value();
                    }
                    throw new FormatException();
                }
            }
        }
    }
}
