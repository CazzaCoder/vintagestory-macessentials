using System;
using System.Collections.Generic;
using System.Text;
using HarmonyLib;
using OpenTK.Graphics.OpenGL;
using Vintagestory.Client.NoObf;

namespace MacDisplay.Temporal
{
    // Shader injector. Called from ShaderRepair.Prefix (via Temporal.BeforeLink/AfterLink) on every
    // ClientPlatformWindows.CreateShaderProgram, after ShaderTrim and before linking; Code has includes expanded and
    // the defines are in PrefixCode.. Also patches:
    //  - ShaderProgramBase.Use() postfix: upload the shared uniforms (Mefx.UPrevViewProj, UCamDelta, UInvRenderSize,
    //    UJitterUV) from FrameState to injected programs; History uploads the per-draw ones.
    //
    // This file is the GL and game side. What text goes where is decided in ShaderInjectTemplates.cs, which has no GL
    // in it and is what the offline harness runs over every shader.
    public static class ShaderInject
    {
        /// <summary>An injected program; Undo puts its shaders back (same contract as ShaderTrim.Result).</summary>
        public sealed class Result
        {
            public Family Family;
            public Action Undo;
        }

        /// <summary>A further source transform run after the base template, for packages that extend a family
        /// (Instanced instanced templates, Wind exact wind). Return false to leave vs/fs unchanged. To change the family the
        /// program reports, rewrite the fragment shader's "#define MEFX_INJECTED n" (ShaderInjectTemplates.SetFamily).</summary>
        public delegate bool Transform(ShaderProgram program, Family family, ref string vs, ref string fs);

        static readonly List<(int Order, string Owner, Transform T)> transforms = new();

        /// <summary>Registers an extension transform (call from your package's Patch). Lower order runs first.</summary>
        public static void RegisterTransform(string owner, int order, Transform t)
        {
            transforms.Add((order, owner, t));
            transforms.Sort((a, b) => a.Order.CompareTo(b.Order));
        }

        internal static IReadOnlyList<(int Order, string Owner, Transform T)> Transforms => transforms;

        /// <summary>Uniform locations of an injected, linked program (-1 = not active in it).</summary>
        public sealed class Locations
        {
            public int PrevViewProj = -1, CamDelta = -1, InvRenderSize = -1, JitterUV = -1;
            public int PrevModel = -1, HasPrevModel = -1, HasPrevBones = -1;
            /// <summary>The program has the MefxAnimationPrev block (bound to Mefx.PrevBonesBinding).</summary>
            public bool PrevBonesBlock;
        }

        /// <summary>One program as the injector saw it (a line of .mefx shaders).</summary>
        sealed class Entry
        {
            public ShaderProgramBase Program;
            public ShaderInjectTemplates.Plan Plan;
            public Family Family;
            public string Extensions = "";   // transforms that changed it
            public string Link = "not linked yet";
            public bool Linked;
            public int ProgramId;
            public readonly Locations Loc = new Locations();
            // last values uploaded by the Use() postfix
            public float CdX = float.NaN, CdY, CdZ, IrX = float.NaN, IrY, JuX = float.NaN, JuY;
            /// <summary>Framebuffers this program was in use on while the probe was armed (GL framebuffer ids).</summary>
            public readonly List<int> Targets = new();
        }

        static readonly List<Entry> entries = new();
        static Entry[] byId = new Entry[256];
        static readonly float[] Zero16 = new float[16];
        static int fallbackBones, fallbackBonesSize;
        static bool usePatched;
        static int injectedCount, fallbackCount, linkFailCount, skippedCount;
        /// <summary>.mefx shaders arms this: for that many Use() calls of injected programs, the framebuffer in use is
        /// noted, and the next .mefx shaders shows it. A program that writes location 4 must only draw where location 4
        /// is the motion target or nothing; on the Transparent (OIT) framebuffer it is an accumulation bin.</summary>
        static int probe;
        const int ProbeCalls = 20000;

        internal static void Patch(Harmony h)
        {
            if (usePatched) return;
            var use = AccessTools.Method(typeof(ShaderProgramBase), "Use", Type.EmptyTypes);
            if (use == null) { Core.Log("Temporal: ShaderProgramBase.Use not found, moving things get camera-only motion"); return; }
            h.Patch(use, postfix: new HarmonyMethod(typeof(ShaderInject), nameof(UsePostfix)));
            usePatched = true;
        }

        /// <summary>Injects into the program before link. Null = left alone.</summary>
        public static Result Apply(ShaderProgram program) => Apply(program, Family.DynamicInstanced);

        /// <summary>The same, but never more than the static template (for a retry after a Dynamic program failed to link).</summary>
        public static Result ApplyStatic(ShaderProgram program) => Apply(program, Family.Static);

        static Result Apply(ShaderProgram program, Family cap)
        {
            if (Frame.DepthOnlyMotion) return null; // measuring: motion from depth only, nothing is injected
            if (program == null) return null;
            var vs = program.VertexShader; var fs = program.FragmentShader;
            if (vs?.Code == null || fs?.Code == null) return null;
            Forget(program);

            var plan = ShaderInjectTemplates.Build(program.PassName, vs.PrefixCode, vs.Code, fs.PrefixCode, fs.Code, program.GeometryShader != null, cap);
            var entry = new Entry { Program = program, Plan = plan, Family = plan.Family };
            entries.Add(entry);
            if (!plan.Changed)
            {
                // compiled again with the sources from last time (a mod calling Compile() twice): they already hold the
                // injection, so only the after-link work (locations, block binding) is needed again. Nothing to undo to.
                var kept = plan.Reason == ShaderInjectTemplates.AlreadyInjected ? ShaderInjectTemplates.FamilyIn(fs.Code) : Family.None;
                if (kept != Family.None)
                {
                    entry.Family = kept; plan.Reason = "kept from the previous compile";
                    return new Result { Family = kept, Undo = () => { entry.Linked = false; entry.Family = Family.None; entry.Link = "LINK FAILED"; } };
                }
                entry.Link = "-"; skippedCount++;
                return null;
            }

            string oldVs = vs.Code, oldFs = fs.Code;
            int oldVsId = vs.ShaderId, oldFsId = fs.ShaderId;
            string newVs = plan.Vs ?? oldVs, newFs = plan.Fs ?? oldFs;

            // extension transforms (Instanced, Wind): each sees the result of the ones before; false or a throw changes nothing
            foreach (var (_, owner, t) in transforms)
            {
                string tv = newVs, tf = newFs;
                try
                {
                    if (t(program, entry.Family, ref tv, ref tf) && tv != null && tf != null)
                    {
                        newVs = tv; newFs = tf;
                        entry.Extensions += (entry.Extensions.Length > 0 ? "," : "") + owner;
                        var fam = ShaderInjectTemplates.FamilyIn(newFs);
                        if (fam != Family.None) entry.Family = fam;
                    }
                }
                catch (Exception e) { Core.Log($"Temporal: {owner}'s shader transform failed on '{program.PassName}': {e.Message}"); }
            }

            Action restore = () =>
            {
                Restore(vs, oldVs, oldVsId);
                Restore(fs, oldFs, oldFsId);
            };

            if (!Compile(vs, oldVs, newVs) || !Compile(fs, oldFs, newFs))
            {
                restore();
                // a Dynamic edit or an extension that doesn't compile: the plain static template, without extensions,
                // still gives this program a motion output
                if (plan.Family == Family.Dynamic || entry.Extensions.Length > 0)
                {
                    string what = entry.Extensions.Length > 0 ? $"{entry.Family} + {entry.Extensions}" : entry.Family.ToString();
                    Core.Log($"Temporal: '{program.PassName}' didn't compile with the {what} motion template, trying the static one");
                    entries.Remove(entry);
                    return ApplyBase(program, $"{what} didn't compile → static");
                }
                entry.Family = Family.None; entry.Link = "didn't compile, left alone";
                Core.Log($"Temporal: '{program.PassName}' didn't compile with the motion output, left alone");
                return null;
            }

            injectedCount++;
            if (plan.Reason != null) { fallbackCount++; Core.Log($"Temporal: '{Label(entry)}' {plan.Reason}"); }
            return new Result
            {
                Family = entry.Family,
                Undo = () =>
                {
                    restore();
                    injectedCount--; linkFailCount++;
                    entry.Linked = false; entry.Link = "LINK FAILED with the motion output, undone";
                    entry.Family = Family.None;
                    if ((uint)entry.ProgramId < (uint)byId.Length && byId[entry.ProgramId] == entry) byId[entry.ProgramId] = null;
                },
            };
        }

        /// <summary>The base template only, no extension transforms (the retry path).</summary>
        static Result ApplyBase(ShaderProgram program, string reason)
        {
            var saved = new List<(int Order, string Owner, Transform T)>(transforms);
            transforms.Clear();
            try
            {
                var r = Apply(program, Family.Static);
                if (entries.Count > 0 && entries[entries.Count - 1].Program == program)
                {
                    var p = entries[entries.Count - 1].Plan;
                    if (p.Reason == null && r != null) fallbackCount++;
                    p.Reason = reason;
                }
                return r;
            }
            finally { transforms.AddRange(saved); }
        }

        static bool Compile(Shader s, string oldCode, string newCode)
        {
            if (ReferenceEquals(oldCode, newCode) || oldCode == newCode) return true;
            s.Code = newCode;
            return s.Compile(); // makes a new shader object; the old one stays for Undo (another program may share it)
        }

        static void Restore(Shader s, string oldCode, int oldId)
        {
            if (s.ShaderId != oldId && s.ShaderId != 0) GL.DeleteShader(s.ShaderId);
            s.Code = oldCode; s.ShaderId = oldId;
            // ShaderRepair's fix replaces and deletes the vertex shader it finds; if that was the one being restored
            // here (a fragment-only edit leaves the vertex shader as it was), build it again from the restored code
            if (oldId == 0 || !Alive(oldId)) s.Compile();
        }

        static bool Alive(int shaderId)
        {
            if (!GL.IsShader(shaderId)) return false;
            GL.GetShader(shaderId, ShaderParameter.DeleteStatus, out int deleting);
            return deleting == 0;
        }

        /// <summary>After a successful link: glUniformBlockBinding(MefxAnimationPrev → Mefx.PrevBonesBinding), cache locations.</summary>
        public static void AfterLink(ShaderProgram program, Result injected)
        {
            if (program == null || injected == null) return;
            Entry entry = null;
            for (int i = entries.Count - 1; i >= 0; i--) if (entries[i].Program == program) { entry = entries[i]; break; }
            if (entry == null) return;
            int pid = program.ProgramId;
            entry.ProgramId = pid; entry.Linked = true; entry.Link = "linked";

            var l = entry.Loc;
            l.PrevViewProj = GL.GetUniformLocation(pid, Mefx.UPrevViewProj);
            l.CamDelta = GL.GetUniformLocation(pid, Mefx.UCamDelta);
            l.InvRenderSize = GL.GetUniformLocation(pid, Mefx.UInvRenderSize);
            l.JitterUV = GL.GetUniformLocation(pid, Mefx.UJitterUV);
            l.PrevModel = GL.GetUniformLocation(pid, Mefx.UPrevModel);
            l.HasPrevModel = GL.GetUniformLocation(pid, Mefx.UHasPrevModel);
            l.HasPrevBones = GL.GetUniformLocation(pid, Mefx.UHasPrevBones);

            int block = GL.GetUniformBlockIndex(pid, Mefx.PrevBonesBlock);
            if (block >= 0)
            {
                GL.UniformBlockBinding(pid, block, Mefx.PrevBonesBinding);
                GL.GetActiveUniformBlock(pid, block, ActiveUniformBlockParameter.UniformBlockDataSize, out int size);
                EnsureFallbackBones(size);
                l.PrevBonesBlock = true;
            }

            // a Dynamic program whose varying or uniforms didn't survive would write zero motion as "explicit"
            if (entry.Family == Family.Dynamic && (l.PrevViewProj < 0 || l.InvRenderSize < 0))
            {
                entry.Link = "linked, but mefx uniforms are not active";
                Core.Log($"Temporal: '{Label(entry)}' linked without its motion uniforms (prevViewProj {l.PrevViewProj}, invRenderSize {l.InvRenderSize})");
            }

            if (pid >= byId.Length) Array.Resize(ref byId, Math.Max(pid + 64, byId.Length * 2));
            if (pid > 0) byId[pid] = entry;
            Core.Log($"Temporal: '{Label(entry)}' writes motion ({entry.Family}{(l.PrevBonesBlock ? ", previous bones" : "")}{(entry.Extensions.Length > 0 ? ", +" + entry.Extensions : "")})");
        }

        /// <summary>Binding point 1 must never be empty while a program with the previous-bones block draws (a block
        /// with no buffer behind it is undefined behaviour and an error on Apple's GL). History binds its own
        /// buffer there; until it does, this zero-filled one stands in (the shader only reads it when
        /// mefx_hasPrevBones is 1, which nobody sets without binding a real buffer).</summary>
        static void EnsureFallbackBones(int size)
        {
            if (size <= 0) return;
            GL.GetInteger(GetPName.UniformBufferBinding, out int generic);
            if (fallbackBones == 0 || fallbackBonesSize < size || !GL.IsBuffer(fallbackBones))
            {
                if (fallbackBones == 0 || !GL.IsBuffer(fallbackBones)) fallbackBones = GL.GenBuffer();
                GL.BindBuffer(BufferTarget.UniformBuffer, fallbackBones);
                GL.BufferData(BufferTarget.UniformBuffer, size, new byte[size], BufferUsageHint.StaticDraw);
                fallbackBonesSize = size;
            }
            GL.GetInteger((GetIndexedPName)All.UniformBufferBinding, Mefx.PrevBonesBinding, out int bound);
            if (bound == 0 || bound == fallbackBones || !GL.IsBuffer(bound))
                GL.BindBufferBase(BufferRangeTarget.UniformBuffer, Mefx.PrevBonesBinding, fallbackBones);
            GL.BindBuffer(BufferTarget.UniformBuffer, generic);
        }

        /// <summary>Switches Frame.DepthOnlyMotion ("motion from depth only") and, if the feature is in use,
        /// reloads the shaders (the injection follows the mode) and rebuilds the framebuffers (C4 follows it).</summary>
        public static void SetDepthOnly(bool on)
        {
            if (Frame.DepthOnlyMotion == on) return;
            Frame.DepthOnlyMotion = on;
            if (!Temporal.Active) return;
            Temporal.RequestReset("motion source");
            ShaderRepair.Reload();
            Frame.Rebuild();
        }

        /// <summary>Family of a linked program by GL program id (None if not injected).</summary>
        public static Family FamilyOf(int programId)
        {
            var t = byId;
            if ((uint)programId >= (uint)t.Length) return Family.None;
            var e = t[programId];
            return e != null && e.Linked && e.Program.ProgramId == programId && !e.Program.Disposed ? e.Family : Family.None;
        }

        /// <summary>The cached uniform locations of an injected, linked program (for History, History). False if not injected.</summary>
        public static bool TryGetLocations(int programId, out Locations locations)
        {
            locations = null;
            var t = byId;
            if ((uint)programId >= (uint)t.Length) return false;
            var e = t[programId];
            if (e == null || !e.Linked || e.Program.ProgramId != programId || e.Program.Disposed) return false;
            locations = e.Loc;
            return true;
        }

        /// <summary>The GLSL of MEFX_MOTION() for Dynamic programs, for reuse by Instanced: the
        /// "in vec3 mefx_prevClip" and uniform declarations plus the function. In a Static/Reactive fragment shader it
        /// replaces the line <see cref="ShaderInjectTemplates.StaticMotionDefine"/>.</summary>
        public static string DynamicMotionFunction => ShaderInjectTemplates.DynamicMotionFunction;

        // ------------------------------------------------------------ shared uniforms, on every Use() of an injected program
        static void UsePostfix(ShaderProgramBase __instance)
        {
            if (!Temporal.Active || CostSwitch.NoUniforms) return;
            var t = byId;
            int id = __instance.ProgramId;
            if ((uint)id >= (uint)t.Length) return;
            var e = t[id];
            if (e == null || !ReferenceEquals(e.Program, __instance)) return;
            if (probe > 0)
            {
                probe--;
                GL.GetInteger(GetPName.DrawFramebufferBinding, out int fb);
                if (!e.Targets.Contains(fb) && e.Targets.Count < 8) e.Targets.Add(fb);
            }
            var l = e.Loc;
            if (l.PrevViewProj < 0 && l.InvRenderSize < 0) return; // static families have no uniforms

            // without a valid previous camera (first frame, after a reset) or a render size, a zero matrix makes the
            // shader write "derive from depth" instead of an explicit vector
            bool valid = FrameState.HistoryValid && FrameState.RenderW > 0 && FrameState.RenderH > 0;
            // History may replace this per draw (first-person hand projection), so it is set on every Use()
            if (l.PrevViewProj >= 0) GL.UniformMatrix4(l.PrevViewProj, 1, false, valid ? FrameState.PrevViewProjMain : Zero16);
            if (l.CamDelta >= 0)
            {
                float x = FrameState.CamDelta[0], y = FrameState.CamDelta[1], z = FrameState.CamDelta[2];
                if (x != e.CdX || y != e.CdY || z != e.CdZ) { GL.Uniform3(l.CamDelta, x, y, z); e.CdX = x; e.CdY = y; e.CdZ = z; }
            }
            if (l.InvRenderSize >= 0)
            {
                float x = valid ? 1f / FrameState.RenderW : 0f, y = valid ? 1f / FrameState.RenderH : 0f;
                if (x != e.IrX || y != e.IrY) { GL.Uniform2(l.InvRenderSize, x, y); e.IrX = x; e.IrY = y; }
            }
            if (l.JitterUV >= 0)
            {
                float x = FrameState.JitterUvX, y = FrameState.JitterUvY;
                if (x != e.JuX || y != e.JuY) { GL.Uniform2(l.JitterUV, x, y); e.JuX = x; e.JuY = y; }
            }
            // mefx_hasPrevModel / mefx_hasPrevBones / mefx_prevModelMatrix are History's: it keeps track of what
            // the program holds, so they are not touched here.
        }

        // ------------------------------------------------------------ bookkeeping and the report
        /// <summary>Drops what is known about programs that are gone, and any earlier attempt on this one.</summary>
        static void Forget(ShaderProgramBase current)
        {
            for (int i = entries.Count - 1; i >= 0; i--)
            {
                var e = entries[i];
                if (e.Program != current && !e.Program.Disposed) continue;
                if ((uint)e.ProgramId < (uint)byId.Length && byId[e.ProgramId] == e) byId[e.ProgramId] = null;
                entries.RemoveAt(i);
            }
        }

        static string Label(Entry e) => e.Plan.Variant.Length > 0 ? $"{e.Plan.PassName} [{e.Plan.Variant}]" : e.Plan.PassName;

        /// <summary>Table for .mefx shaders: pass name, family, anchors hit, link result.</summary>
        public static string Report()
        {
            if (!Temporal.Active) return "Shader injection: off (temporal upscaling is off)";
            var sb = new StringBuilder();
            var untouched = new List<string>();
            int injected = 0, fallbacks = 0, failed = 0;
            foreach (var e in entries)
            {
                if (e.Program.Disposed) continue;
                var p = e.Plan;
                bool interesting = p.Changed || e.Linked || p.Source == "pattern" || (p.Wanted != Family.None && p.Family == Family.None);
                if (!interesting) { untouched.Add(Label(e)); continue; }
                if (e.Linked) injected++;
                if (p.Reason != null && p.Changed) fallbacks++;
                if (p.Changed && !e.Linked) failed++;
                sb.Append(Label(e)).Append(": ").Append(e.Family);
                if (e.Family != p.Wanted && p.Wanted != Family.None && e.Extensions.Length == 0) sb.Append(" (wanted ").Append(p.Wanted).Append(')');
                if (p.Reactive > 0 && e.Family != Family.None) sb.Append(" reactive ").Append(p.Reactive.ToString("0.##", System.Globalization.CultureInfo.InvariantCulture));
                sb.Append(", by ").Append(p.Source);
                sb.Append(", VS ").Append(p.VsAnchors).Append(", FS ").Append(p.FsAnchors);
                if (e.Extensions.Length > 0) sb.Append(", +").Append(e.Extensions);
                if (p.Reason != null) sb.Append(", ").Append(p.Reason);
                sb.Append(", ").Append(e.Link);
                if (e.Targets.Count > 0) sb.Append(", used on ").Append(TargetNames(e.Targets));
                sb.Append('\n');
                e.Targets.Clear();
            }
            sb.Append(probe > 0 ? "(Still noting which framebuffers these draw into; run .mefx shaders again in a moment.)\n"
                                : "(Run .mefx shaders again after a few frames to see which framebuffers these draw into.)\n");
            probe = ProbeCalls;
            sb.Insert(0, $"Shader injection: {injected} programs write motion, {fallbacks} fallbacks, {failed} not linked, {untouched.Count} untouched\n");
            if (untouched.Count > 0) sb.Append("Untouched: ").Append(string.Join(", ", untouched));
            return sb.ToString().TrimEnd();
        }

        static string TargetNames(List<int> fboIds)
        {
            var names = new List<string>();
            var fbs = Vintagestory.Client.ScreenManager.Platform?.FrameBuffers;
            foreach (int id in fboIds)
            {
                string name = id == 0 ? "Default" : "fbo " + id;
                if (fbs != null)
                    for (int i = 0; i < fbs.Count; i++)
                        if (fbs[i] != null && fbs[i].FboId == id) { name = ((Vintagestory.API.Client.EnumFrameBuffer)i).ToString(); break; }
                // the OIT framebuffer has six colour attachments: location 4 there is OITaccumulation1 (oit.fsh)
                if (name == "Transparent") name += " (!! location 4 is an OIT bin there)";
                names.Add(name);
            }
            return string.Join("/", names);
        }

        public static string Stats()
        {
            if (!Temporal.Active) return null;
            int live = 0, dyn = 0;
            foreach (var e in entries) if (e.Linked && !e.Program.Disposed) { live++; if (e.Family == Family.Dynamic || e.Family == Family.DynamicInstanced) dyn++; }
            return $"Shaders: {live} write motion ({dyn} with explicit velocity), {fallbackCount} fallbacks, {linkFailCount} link failures since start";
        }
    }
}
