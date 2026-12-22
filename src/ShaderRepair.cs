using System;
using System.Collections.Generic;
using System.Text.RegularExpressions;
using HarmonyLib;
using OpenTK.Graphics.OpenGL;
using Vintagestory.Client.NoObf;

namespace MacDisplay
{
    /// <summary>
    /// Apple's OpenGL refuses to link a shader program when the fragment shader reads a value the vertex shader
    /// never writes. Windows and Linux drivers accept that (the value is just undefined), so it goes unnoticed:
    /// vanilla 1.22 has three such programs (aurora, celestialobject = sun and moon with SSAO on, and survival's
    /// machinegear), and on a Mac they simply don't draw. Every frame the game then uses the broken program,
    /// which raises a GL error that it logs ("after final compo ... InvalidOperation", hundreds of lines a minute).
    ///
    /// When a link fails for that reason, this writes zero to each missing value at the start of the vertex
    /// shader's main() (what other drivers effectively do), recompiles and links again. Works for mod shaders too.
    /// </summary>
    public static class ShaderRepair
    {
        static readonly Regex Missing = new Regex(@"Input of fragment shader '(\w+)' not written by vertex shader");
        public static int Repaired;

        public static void Apply(Harmony h)
        {
            var m = AccessTools.Method(typeof(ClientPlatformWindows), "CreateShaderProgram");
            if (m == null) { Core.Log("Shader repair: CreateShaderProgram not found, skipped"); return; }
            h.Patch(m, prefix: new HarmonyMethod(typeof(ShaderRepair), nameof(Prefix)));
        }

        /// <summary>Same as vanilla's CreateShaderProgram, plus one repair attempt before reporting a link error.</summary>
        static bool Prefix(ShaderProgram program, ref bool __result, Vintagestory.API.Common.ILogger ___logger)
        {
            if (!Fixes.RepairShaders && !Fixes.TrimShaders && !Temporal.Temporal.Active) return true;
            try
            {
                var trim = Fixes.TrimShaders ? ShaderTrim.Apply(program) : null;
                var temporal = Temporal.Temporal.BeforeLink(program); // null unless temporal upscaling is on
                string log = Link(program, out bool ok);
                if (!ok && Fixes.RepairShaders) log = TryRepair(program, log, out ok);
                if (!ok && temporal != null)
                {
                    Core.Log($"Temporal: '{program.PassName}' didn't link with motion output, using it without: {log.Trim()}");
                    var failed = temporal;
                    temporal.Undo();
                    // explicit motion (a mod's edited copy of standard, say) didn't link: try camera motion only
                    temporal = Temporal.Temporal.BeforeLinkStatic(program, failed);
                    if (temporal != null)
                    {
                        log = Link(program, out ok);
                        if (!ok && Fixes.RepairShaders) log = TryRepair(program, log, out ok);
                        if (ok) Core.Log($"Temporal: '{program.PassName}' linked with the static motion output instead");
                        else { temporal.Undo(); temporal = null; }
                    }
                    if (!ok)
                    {
                        log = Link(program, out ok);
                        if (!ok && Fixes.RepairShaders) log = TryRepair(program, log, out ok);
                    }
                }
                if (!ok && trim != null)
                {
                    Core.Log($"Shader trim: '{program.PassName}' didn't link trimmed, using the game's shader: {log.Trim()}");
                    trim.Undo();
                    temporal = Temporal.Temporal.BeforeLink(program); // the game's shader may still take the motion output
                    log = Link(program, out ok);
                    if (!ok && Fixes.RepairShaders) log = TryRepair(program, log, out ok);
                    if (!ok && temporal != null)
                    {
                        temporal.Undo();
                        temporal = null;
                        log = Link(program, out ok);
                        if (!ok && Fixes.RepairShaders) log = TryRepair(program, log, out ok);
                    }
                }
                if (ok) Temporal.Temporal.AfterLink(program, temporal);
                if (ok) ___logger.Notification("Loaded Shaderprogramm for render pass {0}.", program.PassName);
                else ___logger.Error("Link error in shader program for pass {0}: {1}", program.PassName, log.TrimEnd());
                __result = ok;
                return false;
            }
            catch (Exception e)
            {
                Core.Log("Shader repair failed, using the game's own linking: " + e.Message);
                return true;
            }
        }

        static string TryRepair(ShaderProgram program, string log, out bool ok)
        {
            ok = false;
            var names = new List<string>();
            foreach (Match mt in Missing.Matches(log)) if (!names.Contains(mt.Groups[1].Value)) names.Add(mt.Groups[1].Value);
            if (names.Count == 0 || !Patch(program, names)) return log;
            string log2 = Link(program, out ok);
            if (ok) { Repaired++; Core.Log($"Repaired shader '{program.PassName}' (the vertex shader never wrote {string.Join(", ", names)})"); }
            return ok ? log : log2;
        }

        /// <summary>Reloads every shader, mods' included (what the game's ".reload shaders" does), so a changed setting applies now.</summary>
        public static void Reload()
        {
            try { World.Api?.Shader.ReloadShaders(); }
            catch (Exception e) { Core.Log("Shader reload failed: " + e.Message); }
        }

        static string Link(ShaderProgram program, out bool ok)
        {
            if (program.ProgramId != 0) GL.DeleteProgram(program.ProgramId);
            int id = program.ProgramId = GL.CreateProgram();
            GL.AttachShader(id, program.VertexShader.ShaderId);
            GL.AttachShader(id, program.FragmentShader.ShaderId);
            if (program.GeometryShader != null) GL.AttachShader(id, program.GeometryShader.ShaderId);
            foreach (var a in program.attributes) GL.BindAttribLocation(id, a.Key, a.Value);
            GL.LinkProgram(id);
            GL.GetProgram(id, GetProgramParameterName.LinkStatus, out int status);
            ok = status == 1;
            return GL.GetProgramInfoLog(id) ?? "";
        }

        /// <summary>Adds "name = type(0);" at the top of the vertex shader's main() and recompiles it.</summary>
        static bool Patch(ShaderProgram program, List<string> names)
        {
            var vs = program.VertexShader;
            string full = vs.PrefixCode + vs.Code;
            string inits = "";
            foreach (var n in names)
            {
                // the declaration may come from an include; Code has includes already expanded
                var decl = Regex.Match(full, @"\bout\s+(\w+)\s+" + n + @"\s*;");
                if (!decl.Success) return false; // not declared at all: leave it alone
                string type = decl.Groups[1].Value;
                inits += $" {n} = {type}(0);";
            }
            var main = Regex.Match(vs.Code, @"void\s+main\s*\([^)]*\)\s*\{");
            if (!main.Success) return false;
            int oldId = vs.ShaderId;
            vs.Code = vs.Code.Insert(main.Index + main.Length, inits);
            if (!vs.Compile()) return false;
            if (oldId != 0 && oldId != vs.ShaderId) GL.DeleteShader(oldId);
            return true;
        }
    }
}
