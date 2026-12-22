using System;
using System.Collections.Generic;
using System.Text;
using System.Text.RegularExpressions;

namespace MacDisplay.Temporal
{
    // The text side of the final-composition split: what changes in the game's final.fsh while the feature
    // is on, and whether the game's final program is the one mefx-overlay.fsh copies. No GL and no game types, so the
    // offline harness runs it over the real final.fsh.
    //
    // Two edits, each made only when its anchor is found exactly once (otherwise that part is left to the game):
    //  1. FXAA, inside final.fsh's "#if FXAA == 1" branch:
    //       vec4 color = fxaaTexturePixel(primaryScene, texCoord, invFrameSize);
    //     becomes a choice by the uniform mefx_finalSplit.x (1 = the plain texture() read of the "#else" branch).
    //     So the player's FXAA define stays as the game set it, and FXAA can go off and on again from one frame to
    //     the next without a shader reload (engagement changes with Resolution, the backend, a failure, a screenshot).
    //  2. The glitch, right before "vec4 gradedColor = ColorGrade(color);": with mefx_finalSplit.y = 1 final writes the
    //     colour it has at that point (after bloom, SSAO and god rays) and stops; the overlay pass runs the rest of
    //     main() at output size. That is the only exact way: the glitch noise (texCoord * 2000, about one cycle per
    //     output pixel) is multiplied in before ColorGrade's non-linear steps (min(), the brightness limit, the alpha
    //     mix), so it can't be applied to final's output afterwards.
    // With mefx_finalSplit = (0, 0), which is a uniform's initial value, the edited program computes what the game's
    // does (harness: 0 of 255 difference for every FXAA and quality setting).
    //
    // The vignettes need no edit: their strengths are passed as 0 to final, and final.fsh skips them then.
    public static class FinalSource
    {
        public const string SplitUniform = "mefx_finalSplit";
        const string Marker = "Mac Essentials temporal upscaling";

        static readonly Regex FxaaRead = new Regex(@"vec4\s+color\s*=\s*fxaaTexturePixel\s*\(\s*primaryScene\s*,\s*texCoord\s*,\s*invFrameSize\s*\)\s*;");
        static readonly Regex GradeCall = new Regex(@"vec4\s+gradedColor\s*=\s*ColorGrade\s*\(\s*color\s*\)\s*;");
        static readonly Regex MainDecl = new Regex(@"void\s+main\s*\(\s*(void)?\s*\)");

        // final.fsh after the grade call: the mix by the graded alpha, then (blank lines) the vignettes, then this tail.
        // Moving the vignettes behind the upscale is exact only if nothing else touches outColor after them.
        const string MixLine = "outColor = mix(color, gradedColor, gradedColor.a);";
        const string Tail = "//outColor.rgb = mix(outColor.rgb, vec3(0), grayvignette); outColor.a=1; }";

        public sealed class Result
        {
            /// <summary>The fragment code to compile (the input when nothing changed).</summary>
            public string Code;
            /// <summary>Edit 1 is in: FXAA can be switched off by the uniform.</summary>
            public bool Fxaa;
            /// <summary>Edit 2 is in and everything from ColorGrade to the end of main() is the overlay's copy.</summary>
            public bool Defer;
            /// <summary>The vignette blocks (and the noise they use) are the overlay's copy, and nothing follows them.</summary>
            public bool Vignettes;
            /// <summary>Why a part was left to the game (null when everything applies).</summary>
            public string Note;
            public bool Changed => Fxaa || Defer;
        }

        /// <summary>The blocks of mefx-overlay.fsh between "// mefx-verbatim-begin name" and "// mefx-verbatim-end".</summary>
        public static Dictionary<string, string> VerbatimBlocks(string overlaySource)
        {
            var blocks = new Dictionary<string, string>();
            if (overlaySource == null) return blocks;
            string[] lines = overlaySource.Replace("\r", "").Split('\n');
            string name = null; var sb = new StringBuilder();
            foreach (string line in lines)
            {
                string t = line.Trim();
                if (t.StartsWith("// mefx-verbatim-begin", StringComparison.Ordinal)) { name = t.Substring("// mefx-verbatim-begin".Length).Trim(); sb.Clear(); continue; }
                if (t.StartsWith("// mefx-verbatim-end", StringComparison.Ordinal))
                {
                    if (name != null) blocks[name] = sb.ToString();
                    name = null; continue;
                }
                if (name != null) sb.Append(line).Append('\n');
            }
            return blocks;
        }

        /// <summary>The overlay shader: the template with each "//@game start | last" line replaced by the game's own code,
        /// taken from the final program's source as the game loaded it. That code belongs to the game, so the mod doesn't
        /// carry it. A block is the lines from the one with `start` to the closing brace of the first definition of `last`
        /// after it. When a mod or another game version changed the shader and a block isn't there, missing names it and a
        /// comment stands in for it, so Apply leaves that effect to the game. Without one of the colour grade's blocks the
        /// grade is a stub (never run: Apply doesn't defer it then), so the vignettes can still be drawn here.
        /// Null when there is nothing to assemble from.</summary>
        public static string Assemble(string template, string gameCode, out string missing)
        {
            missing = null;
            if (string.IsNullOrEmpty(template) || string.IsNullOrWhiteSpace(gameCode)) return null;
            string game = gameCode.Replace("\r\n", "\n");
            string[] lines = template.Replace("\r\n", "\n").Split('\n');
            bool gradeLost = false;
            var found = new Dictionary<int, string>();
            for (int i = 0; i < lines.Length; i++)
            {
                if (!lines[i].StartsWith(GameLine, StringComparison.Ordinal)) continue;
                string[] a = lines[i].Substring(GameLine.Length).Split(" | ");
                found[i] = a.Length == 2 ? Block(game, a[0].Trim(), a[1].Trim()) : null;
                if (found[i] != null) continue;
                missing = (missing == null ? "" : missing + ", ") + a[a.Length - 1].Trim().TrimEnd('(');
                gradeLost |= IsGrade(lines[i]);
            }
            foreach (int i in new List<int>(found.Keys))
            {
                if (found[i] != null && !(gradeLost && IsGrade(lines[i]))) continue;
                found[i] = "// mefx: left to the game" + (lines[i].Contains("vec4 ColorGrade(") ? "\nvec4 ColorGrade(vec4 color) { return color; }" : "");
            }
            for (int i = 0; i < lines.Length; i++) if (found.TryGetValue(i, out string block)) lines[i] = block;
            return string.Join("\n", lines);
        }

        const string GameLine = "//@game ";
        static bool IsGrade(string line) => line.Contains("hue2rgb") || line.Contains("rgb2hsl") || line.Contains("ColorGrade");

        static string Block(string game, string start, string last)
        {
            int s = game.IndexOf(start, StringComparison.Ordinal);
            int l = s < 0 ? -1 : game.IndexOf(last, s, StringComparison.Ordinal);
            int i = l < 0 ? -1 : game.IndexOf('{', l);
            if (i < 0) return null;
            int depth = 0;
            for (; i < game.Length; i++)
            {
                if (game[i] == '/' && i + 1 < game.Length && game[i + 1] == '/')
                {
                    i = game.IndexOf('\n', i); // braces in a comment don't count
                    if (i < 0) return null;
                }
                else if (game[i] == '{') depth++;
                else if (game[i] == '}' && --depth == 0)
                {
                    int from = game.LastIndexOf('\n', s) + 1, to = game.IndexOf('\n', i);
                    return game.Substring(from, (to < 0 ? game.Length : to) - from);
                }
            }
            return null;
        }

        /// <summary>Whitespace runs to one space, trimmed (CRLF game files against an LF copy, indentation).</summary>
        public static string Normalize(string s)
        {
            if (s == null) return "";
            var sb = new StringBuilder(s.Length);
            bool space = false;
            foreach (char c in s)
            {
                if (char.IsWhiteSpace(c)) { space = sb.Length > 0; continue; }
                if (space) { sb.Append(' '); space = false; }
                sb.Append(c);
            }
            return sb.ToString();
        }

        /// <summary>Edits the game's final fragment code (includes already expanded, as ShaderRegistry leaves it in
        /// Shader.Code before compiling). overlaySource is what Assemble made. Never throws.</summary>
        public static Result Apply(string code, string overlaySource)
        {
            var r = new Result { Code = code };
            try { Build(code, overlaySource, r); }
            catch (Exception e) { r = new Result { Code = code, Note = "the edit failed: " + e.Message }; }
            return r;
        }

        static void Build(string code, string overlaySource, Result r)
        {
            if (string.IsNullOrEmpty(code)) { r.Note = "no fragment code"; return; }
            if (code.Contains(SplitUniform)) { r.Note = "already edited"; r.Fxaa = code.Contains(SplitUniform + ".x"); r.Defer = code.Contains(SplitUniform + ".y"); r.Vignettes = r.Defer; return; }
            var notes = new List<string>();

            string norm = Normalize(code);
            var blocks = VerbatimBlocks(overlaySource);
            bool Has(string block) => blocks.TryGetValue(block, out string b) && norm.Contains(Normalize(b));
            string vignettes = blocks.TryGetValue("final.fsh vignettes", out string v) ? Normalize(v) : null;

            // the vignettes, as the last thing final does
            r.Vignettes = vignettes != null && Has("noise3d.ash gnoise(vec3)") && norm.Contains(vignettes + " " + Tail);
            if (!r.Vignettes) notes.Add("the vignettes differ from the game's own final.fsh");

            // everything from ColorGrade to the end is the overlay's copy
            bool gradeChain = r.Vignettes && Has("final.fsh ColorGrade") && Has("colorutil.ash hue2rgb, hsl2rgb") && Has("colorutil.ash rgb2hsl")
                && norm.Contains("vec4 gradedColor = ColorGrade(color); " + MixLine + " " + vignettes);
            var grade = GradeCall.Matches(code);
            bool defer = gradeChain && grade.Count == 1;
            if (!defer) notes.Add("the colour grade differs from the game's own final.fsh, the glitch stays at render size");

            var fxaa = FxaaRead.Matches(code);
            bool fx = fxaa.Count == 1;
            if (!fx) notes.Add("no single FXAA read to switch");

            var main = MainDecl.Match(code);
            if (!main.Success) { r.Note = "no main()"; r.Vignettes = false; return; }
            if (!fx && !defer) { r.Note = string.Join("; ", notes); return; }

            // edits from the back, so earlier indices stay valid
            var edits = new List<(int At, int Len, string With)>();
            if (defer)
                edits.Add((grade[0].Index, 0,
                    "if (" + SplitUniform + ".y > 0.5) { outColor = vec4(color.rgb, 1.0); return; } // " + Marker + ": the rest of main() runs after the upscale\n\t"));
            if (fx)
                edits.Add((fxaa[0].Index, fxaa[0].Length,
                    "vec4 color = " + SplitUniform + ".x > 0.5 ? texture(primaryScene, texCoord) : fxaaTexturePixel(primaryScene, texCoord, invFrameSize); // " + Marker + ": the upscaler's anti-aliasing replaces FXAA\n"));
            edits.Add((main.Index, 0, "uniform vec2 " + SplitUniform + "; // " + Marker + ": x = skip FXAA, y = stop before ColorGrade (overlay pass)\n\n"));
            edits.Sort((a, b) => b.At.CompareTo(a.At));
            var sb = new StringBuilder(code);
            foreach (var (at, len, with) in edits) { sb.Remove(at, len); sb.Insert(at, with); }

            r.Code = sb.ToString();
            r.Fxaa = fx;
            r.Defer = defer;
            r.Note = notes.Count > 0 ? string.Join("; ", notes) : null;
        }
    }
}
