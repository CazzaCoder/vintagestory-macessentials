using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using HarmonyLib;
using Vintagestory.API.Client;
using Vintagestory.API.Common;
using Vintagestory.Client.NoObf;

namespace MacDisplay.Ledger
{
    /// <summary>
    /// "Render optimisations": nine changes to how the game's frame is drawn that leave the picture the same, measured
    /// one by one on an M4 Pro at 3456x2234. Each has its own
    /// setting (settings.json "RenderOptimisationOverrides": {"name": false}) under one master switch
    /// ("RenderOptimisations", one dialog row), and `.merender` flips them at run time for A/B.
    ///
    /// Rules every change follows:
    /// - It is applied only when the game's code (an IL hash of each method it depends on) or shader text (exact
    ///   strings, matched once) is what it was written against; otherwise it logs why and leaves that part alone.
    /// - The Farseer change only applies with Farseer installed (its shader and renderer type are checked).
    /// - Nothing is patched while every change is off; the methods patched later are only marked not inlinable at
    ///   start (a patch added after a caller was compiled with the method inlined is never reached).
    /// - While temporal upscaling is engaged every change runs too, except noluma (the upscaler turns FXAA off and
    ///   replaces the final pass); compose2 then also carries the upscaler's motion target (its reactive mask).
    /// - A change with a shader part and a GL part switches both together: the GL part follows the program that was
    ///   actually linked with the edit, so they can never disagree (a flip reloads the shaders).
    /// </summary>
    public static class Ledger
    {
        /// <summary>One change. Evidence: "identical" (same picture by construction), "noise" (same-spot captures
        /// differ no more than two captures of the unchanged game) or "near" (measurably different on a few pixels:
        /// off by default).</summary>
        public sealed class Change
        {
            public string Name, Plain, Evidence;
            public bool DefaultOn = true;       // only "identical" and "noise" changes are on by default
            public bool Upscaler = true;        // also while temporal upscaling is engaged (checked exact there too)
            public bool Shader;                 // has a shader part (flipping it reloads the shaders)
            public string Requires;             // only together with this change
            public string Blocked;               // why it can't apply here (code mismatch, mod missing); null = fine
        }

        public static readonly Change[] All =
        {
            new Change { Name = "cloudearly",  Evidence = "identical", Plain = "draw the cloud map before the transparent pass instead of in the middle of it" },
            new Change { Name = "compose2",    Evidence = "identical", Plain = "transparent compose touches only the two colour targets it writes" },
            new Change { Name = "composeskip", Evidence = "identical", Plain = "transparent compose skips pixels no transparent surface touched", Shader = true, Requires = "compose2" },
            new Change { Name = "noluma",      Evidence = "near", DefaultOn = false, Upscaler = false, Plain = "no separate full-screen luma copy; FXAA computes it per tap", Shader = true },
            new Change { Name = "oitdb6",      Evidence = "identical", Plain = "transparent pass clears and draws in one GPU pass", Requires = "cloudearly" },
            new Change { Name = "ssaoz",       Evidence = "identical", Plain = "SSAO reads depth from a 2-byte copy instead of the 8-byte position buffer", Shader = true },
            new Change { Name = "fbhalf",      Evidence = "identical", Plain = "bloom bright-pass written at the resolution the blur reads it", Shader = true },
            new Change { Name = "pcf4",        Evidence = "identical", Plain = "shadow filter: the same 3x3 filter from 4 taps instead of 9", Shader = true },
            new Change { Name = "scull",       Evidence = "identical", DefaultOn = false, Plain = "shadow maps skip chunks whose shadow can't reach the screen" },
            new Change { Name = "farclip",     Evidence = "noise",     Plain = "Farseer: far-terrain range cut by clip planes instead of discard", Shader = true },
        };

        public static Change Get(string name) => All.FirstOrDefault(c => c.Name == name);

        /// <summary>Dialog note (plain words).</summary>
        public const string DialogHelp = "Ways of drawing the same picture with less GPU work (about 30% more frames at native " +
            "on an M4 Pro). Turn off if anything looks wrong; .merender lists them.";

        // ------------------------------------------------------------ settings
        static readonly Dictionary<string, bool> session = new(); // .merender overrides, not saved
        static bool? sessionMaster;                                // .merender ... on with the master switch off
        // under the "Performance fixes" master switch; RenderOptimisations is kept (no row any more) so
        // that an old file that had it off keeps them off until Settings.Migrate turns that into per-change choices.
        static bool Master => sessionMaster ?? (Core.S.PerformanceFixes && Core.S.RenderOptimisations);

        /// <summary>The change is wanted by the settings (master switch, per-change override, session flip) and not blocked.</summary>
        public static bool Wanted(string name)
        {
            var c = Get(name);
            if (c == null || c.Blocked != null || !Master) return false;
            bool on = session.TryGetValue(name, out bool s) ? s
                : Core.S.RenderOptimisationOverrides != null && Core.S.RenderOptimisationOverrides.TryGetValue(name, out bool o) ? o
                : c.DefaultOn;
            if (!on) return false;
            return c.Requires == null || Wanted(c.Requires);
        }

        /// <summary>Wanted and allowed to run now (patched, upscaler not engaged).</summary>
        public static bool Live(string name) => patched && Wanted(name) && (!Temporal.Temporal.Active || Get(name).Upscaler);
        internal static bool StandsAside(string name) => Temporal.Temporal.Active && Get(name)?.Upscaler == false;

        static bool AnyWanted() => All.Any(c => Wanted(c.Name));

        // ------------------------------------------------------------ start-up
        static Harmony h;
        static bool patched;
        internal static long Frame;

        static readonly Type P = typeof(ClientPlatformWindows);
        internal static MethodInfo LoadFb, Merge, Post, Final, Blit, CreateProgram, Use, Stop;

        /// <summary>At game start (Patches.ApplyCore). Patches only if a change is on; always prepares the targets.</summary>
        public static void Apply(Harmony harmony)
        {
            h = harmony;
            try
            {
                LoadFb = AccessTools.Method(P, "LoadFrameBuffer", new[] { typeof(EnumFrameBuffer) });
                Merge = AccessTools.Method(P, "MergeTransparentRenderPass", Type.EmptyTypes);
                Post = AccessTools.Method(P, "RenderPostprocessingEffects");
                Final = AccessTools.Method(P, "RenderFinalComposition", Type.EmptyTypes);
                Blit = AccessTools.Method(P, "BlitPrimaryToDefault", Type.EmptyTypes);
                CreateProgram = AccessTools.Method(P, "CreateShaderProgram");
                Use = AccessTools.Method(typeof(ShaderProgramBase), "Use", Type.EmptyTypes);
                Stop = AccessTools.Method(typeof(ShaderProgramBase), "Stop", Type.EmptyTypes);
                ShadowCull.PoolRender = AccessTools.Method(typeof(MeshDataPoolManager), "Render");
                ShadowCull.PoolCull = AccessTools.Method(typeof(MeshDataPool), "FrustumCull");
                Temporal.History.DisableInlining(LoadFb, Merge, Post, Final, Blit, CreateProgram, Use, Stop, ShadowCull.PoolRender);
                CheckGameCode();
                if (AnyWanted()) EnsurePatched();
                else Core.Log("Render optimisations: all off; nothing patched");
            }
            catch (Exception e) { Core.Log("Render optimisations not applied: " + e.Message); }
        }

        /// <summary>The IL of every game method a change depends on, as hashed on the game builds the changes were checked
        /// on: 1.22.7, then 1.22.8. 1.22.8 is a rebuild, so every raw hash differs (metadata
        /// tokens), but the code of all eight is instruction for instruction the same as 1.22.7's with every operand resolved
        /// by name; a game build not listed here leaves the changes off, as before.</summary>
        static readonly Dictionary<string, string[]> Expected = new()
        {
            ["LoadFrameBuffer"] = new[] { "911-6cb889f97527c6bc", "911-7dd41ca38ed580f5" },
            ["MergeTransparentRenderPass"] = new[] { "184-d0d51c8828581c48", "184-ec693ded755cfe85" },
            ["RenderPostprocessingEffects"] = new[] { "1660-1e308cca9f464fb1", "1660-c31eea80c75544b1" },
            ["RenderFinalComposition"] = new[] { "743-6a3bfa91b1ed50e6", "743-6db8c4d9bb055adc" },
            ["BlitPrimaryToDefault"] = new[] { "111-17513f08c241af13", "111-f6131a90284f29ae" },
            ["CloudRendererMap.OnRenderFrame"] = new[] { "1328-83e6f4887828f5a8", "1328-4cfde7fa02b3da4d" },
            ["MeshDataPoolManager.Render"] = new[] { "704-7a2ec5538373d9a3", "704-def8278e2df69c16" },
            ["MeshDataPool.FrustumCull"] = new[] { "167-1bdd2ce03c336ffc", "167-8091ff206d30e784" },
        };
        /// <summary>The same eight as IlShape hashes (instructions with operands by name), equal on 1.22.7 and 1.22.8.
        /// Used when the raw hash doesn't match: a rebuilt game with the same code keeps the
        /// changes, a changed method still leaves them off.</summary>
        static readonly Dictionary<string, string> ExpectedShape = new()
        {
            ["LoadFrameBuffer"] = "s294-2d9529ab3b2a2e2d",
            ["MergeTransparentRenderPass"] = "s58-5af0b3edf257bbd2",
            ["RenderPostprocessingEffects"] = "s594-42e48738d7936973",
            ["RenderFinalComposition"] = "s253-606d97d9db65fabb",
            ["BlitPrimaryToDefault"] = "s38-2c91be1747124e21",
            ["CloudRendererMap.OnRenderFrame"] = "s383-1c05d570f1965743",
            ["MeshDataPoolManager.Render"] = "s233-e2066b4f1ae5027d",
            ["MeshDataPool.FrustumCull"] = "s77-e45ab3032c8d7a4d",
        };
        static readonly Dictionary<string, bool> codeOk = new();

        public static string IlHash(MethodBase m)
        {
            var il = m?.GetMethodBody()?.GetILAsByteArray();
            if (il == null) return "none";
            ulong x = 14695981039346656037UL; // FNV-1a 64 over the IL bytes (tokens included: a rebuilt game DLL differs)
            foreach (byte b in il) { x ^= b; x *= 1099511628211UL; }
            return il.Length + "-" + x.ToString("x16");
        }

        static bool CodeMatches(string key, MethodBase m)
        {
            string got = IlHash(m);
            bool ok = Expected.TryGetValue(key, out string[] want) && Array.IndexOf(want, got) >= 0;
            if (!ok && m != null)
            {
                string shape = IlShape.Hash(m);
                ok = ExpectedShape.TryGetValue(key, out string ws) && ws == shape;
                if (ok) Core.Log($"Render optimisations: {key} is a rebuild of the code they were written against (IL {got}, same instructions {shape})");
                else Core.Log($"Render optimisations: {key} is not the code they were written against (IL {got}, {shape}); the changes that need it are left off");
            }
            else if (!ok) Core.Log($"Render optimisations: {key} not found in the game; the changes that need it are left off");
            codeOk[key] = ok;
            return ok;
        }

        static void Block(string name, string why) { var c = Get(name); if (c != null && c.Blocked == null) c.Blocked = why; }

        static void CheckGameCode()
        {
            bool load = CodeMatches("LoadFrameBuffer", LoadFb);
            bool merge = CodeMatches("MergeTransparentRenderPass", Merge);
            bool post = CodeMatches("RenderPostprocessingEffects", Post);
            bool fin = CodeMatches("RenderFinalComposition", Final);
            bool blit = CodeMatches("BlitPrimaryToDefault", Blit);
            if (!load) foreach (var n in new[] { "cloudearly", "oitdb6", "noluma", "ssaoz", "fbhalf" }) Block(n, "game code differs");
            if (!merge) Block("compose2", "game code differs");
            if (!post) { Block("noluma", "game code differs"); Block("fbhalf", "game code differs"); }
            if (!fin || !blit) Block("noluma", "game code differs");
            if (!CodeMatches("MeshDataPoolManager.Render", ShadowCull.PoolRender) | !CodeMatches("MeshDataPool.FrustumCull", ShadowCull.PoolCull)) Block("scull", "game code differs");
            if (Use == null || Stop == null || CreateProgram == null) foreach (var c in All) Block(c.Name, "game code differs");
        }

        /// <summary>Installs every patch (each one checks its own switch every call). Idempotent.</summary>
        static void EnsurePatched()
        {
            if (patched || h == null) return;
            patched = true;
            try
            {
                h.Patch(CreateProgram, prefix: new HarmonyMethod(typeof(LedgerShaders), nameof(LedgerShaders.CreatePrefix)) { priority = Priority.First },
                    postfix: new HarmonyMethod(typeof(LedgerShaders), nameof(LedgerShaders.CreatePostfix)) { priority = Priority.Last });
                h.Patch(Use, postfix: new HarmonyMethod(typeof(PostChanges), nameof(PostChanges.UsePostfix)));
                h.Patch(Stop, postfix: new HarmonyMethod(typeof(FarseerClip), nameof(FarseerClip.StopPostfix)));
                if (codeOk.GetValueOrDefault("LoadFrameBuffer"))
                    h.Patch(LoadFb, prefix: new HarmonyMethod(typeof(Ledger), nameof(LoadFbPrefix)) { priority = Priority.First },
                        postfix: new HarmonyMethod(typeof(Ledger), nameof(LoadFbPostfix)) { priority = Priority.Last });
                if (codeOk.GetValueOrDefault("MergeTransparentRenderPass"))
                    h.Patch(Merge, prefix: new HarmonyMethod(typeof(OitChanges), nameof(OitChanges.MergePrefix)) { priority = Priority.First });
                if (codeOk.GetValueOrDefault("RenderPostprocessingEffects"))
                    h.Patch(Post, postfix: new HarmonyMethod(typeof(PostChanges), nameof(PostChanges.PostPostfix)) { priority = Priority.First });
                if (codeOk.GetValueOrDefault("RenderFinalComposition") && codeOk.GetValueOrDefault("BlitPrimaryToDefault"))
                {
                    h.Patch(Final, prefix: new HarmonyMethod(typeof(PostChanges), nameof(PostChanges.FinalPrefix)) { priority = Priority.First });
                    h.Patch(Blit, postfix: new HarmonyMethod(typeof(PostChanges), nameof(PostChanges.BlitPostfix)) { priority = Priority.Last });
                }
                if (Get("scull").Blocked == null)
                {
                    h.Patch(ShadowCull.PoolRender, transpiler: new HarmonyMethod(typeof(ShadowCull), nameof(ShadowCull.Transpiler)));
                    if (!ShadowCull.Transpiled) { h.Unpatch(ShadowCull.PoolRender, HarmonyPatchType.Transpiler, h.Id); Block("scull", "render loop differs"); }
                }
                Core.Log("Render optimisations patched; on: " + string.Join(", ", All.Where(c => Wanted(c.Name)).Select(c => c.Name)));
            }
            catch (Exception e)
            {
                Core.Log("Render optimisations: patching failed, all left off: " + e.Message);
                foreach (var c in All) Block(c.Name, "patch failed");
            }
            if (World.Api != null) AttachWorld(World.Api);
        }

        // ------------------------------------------------------------ in a world
        static ICoreClientAPI api, hookedApi;
        static readonly HashSet<MethodBase> worldPatched = new();

        /// <summary>World.Attach: chat command; mod types (clouds are in VSEssentials, Farseer is a mod) exist now.</summary>
        public static void OnWorld(ICoreClientAPI capi)
        {
            api = capi;
            OitChanges.Reset(); // the cloud renderer instance belongs to the last world
            capi.ChatCommands.Create("merender")
                .WithDescription("Mac Essentials: render optimisations; .merender [name|all on|off|default]")
                .WithArgs(capi.ChatCommands.Parsers.OptionalAll("args"))
                .HandleWith(a => TextCommandResult.Success(World.Vtml(Command(a[0] as string ?? "")))); // the usage text has <name>
            CheckModCode();
            if (patched) AttachWorld(capi);
        }

        static void CheckModCode()
        {
            var cloud = FindType("VSEssentials", "CloudRendererMap");
            OitChanges.CloudRender = cloud == null ? null : AccessTools.Method(cloud, "OnRenderFrame", new[] { typeof(float), typeof(EnumRenderStage) });
            if (OitChanges.CloudRender == null) Block("cloudearly", "cloud renderer not found");
            else if (!CodeMatches("CloudRendererMap.OnRenderFrame", OitChanges.CloudRender)) Block("cloudearly", "cloud renderer differs");
            var far = AccessTools.TypeByName("Farseer.Client.FarRegionRenderer");
            FarseerClip.Render = far == null ? null : AccessTools.Method(far, "OnRenderFrame");
            if (FarseerClip.Render == null) Block("farclip", "Farseer not installed");
            // The clip planes are switched on only while Farseer's edited program is in use (Use/Stop), so its renderer
            // isn't patched: its shader is what is checked (exact lines, LedgerShaders); the IL hash is for the record.
            else Core.Log($"Render optimisations: Farseer renderer IL {IlHash(FarseerClip.Render)}");
        }

        static void AttachWorld(ICoreClientAPI capi)
        {
            try
            {
                var cr = OitChanges.CloudRender;
                if (cr != null && Get("cloudearly").Blocked == null && worldPatched.Add(cr))
                    h.Patch(cr, prefix: new HarmonyMethod(typeof(OitChanges), nameof(OitChanges.CloudPrefix)) { priority = Priority.First });
                if (hookedApi != capi)
                {
                    hookedApi = capi;
                    capi.Event.RegisterRenderer(new FrameHook(), EnumRenderStage.Before, "macessentials-ledger");
                    var sh = new ShadowCull.StageHook();
                    capi.Event.RegisterRenderer(sh, EnumRenderStage.ShadowFar, "macessentials-ledger-scull");
                    capi.Event.RegisterRenderer(sh, EnumRenderStage.Opaque, "macessentials-ledger-scull");
                }
            }
            catch (Exception e) { Core.Log("Render optimisations: world patches failed: " + e.Message); Block("cloudearly", "patch failed"); Block("farclip", "patch failed"); }
        }

        static Type FindType(string asmPrefix, string name)
        {
            foreach (var asm in AppDomain.CurrentDomain.GetAssemblies())
            {
                if (!(asm.GetName().Name ?? "").StartsWith(asmPrefix)) continue;
                try { foreach (var t in asm.GetTypes()) if (t.Name == name) return t; } catch { }
            }
            return null;
        }

        /// <summary>Once a frame (Before stage): frame counter; reload the shaders when what they should hold changed
        /// (a flip, the upscaler engaging); restore anything left swapped.</summary>
        sealed class FrameHook : IRenderer
        {
            public double RenderOrder => -1;
            public int RenderRange => 0;
            public void OnRenderFrame(float dt, EnumRenderStage stage)
            {
                Frame++;
                PostChanges.FrameStart();
                int g = Signature();
                if (g != checkedSig && !reloadQueued)
                {
                    checkedSig = g;
                    if (!LedgerShaders.Stale()) return;
                    reloadQueued = true;
                    api?.Event.EnqueueMainThreadTask(() => { reloadQueued = false; ReloadShaders("settings changed"); }, "macessentials-ledger-reload");
                }
            }
            public void Dispose() { }
        }
        static bool reloadQueued;
        static int checkedSig = -1;
        /// <summary>Everything the shader edits depend on, packed: when it changes, the linked programs are checked.</summary>
        static int Signature()
        {
            int m = (Temporal.Temporal.Active ? 1 : 0) | (Failed ? 2 : 0);
            for (int i = 0; i < All.Length; i++) if (Wanted(All[i].Name)) m |= 4 << i;
            return m;
        }

        static void ReloadShaders(string why)
        {
            Core.Log("Render optimisations: reloading shaders (" + why + ")");
            ShaderRepair.Reload();
        }

        /// <summary>The dialog's switch.</summary>
        public static void SetMaster(bool on)
        {
            Core.S.RenderOptimisations = on;
            sessionMaster = null;
            Core.S.Save(Core.DataPath);
            Changed();
        }

        /// <summary>The master switch or a per-change choice changed (Fixes, the Advanced page).</summary>
        public static void SettingsChanged() { sessionMaster = null; Changed(); }

        /// <summary>The changes the Advanced page lists: on by default and possible here (Farseer's only with Farseer).</summary>
        public static System.Collections.Generic.IEnumerable<Change> Shown() => All.Where(c => c.DefaultOn && c.Blocked == null);

        /// <summary>The player's own choice for one change (the Advanced page). Saved.</summary>
        public static bool Choice(string name)
        {
            var c = Get(name);
            return c != null && (Core.S.RenderOptimisationOverrides != null && Core.S.RenderOptimisationOverrides.TryGetValue(name, out bool o) ? o : c.DefaultOn);
        }

        public static void SetChoice(string name, bool on)
        {
            var c = Get(name);
            if (c == null) return;
            Core.S.RenderOptimisationOverrides ??= new Dictionary<string, bool>();
            if (on == c.DefaultOn) Core.S.RenderOptimisationOverrides.Remove(name); else Core.S.RenderOptimisationOverrides[name] = on;
            Core.S.Save(Core.DataPath);
            Changed();
        }

        static void Changed()
        {
            if (AnyWanted()) EnsurePatched();
            if (!Wanted("fbhalf")) PostChanges.FbHalfRestore();
            if (World.Api != null && LedgerShaders.Stale()) ReloadShaders("settings changed");
            checkedSig = Signature();
            Core.Log("Render optimisations now: " + Status());
        }

        /// <summary>Once per game version, when the performance fixes are on but some default-on render savings are
        /// off because the game's code isn't what they were written against (a new game version): one chat line, so it
        /// isn't silent. Null when nothing to say.</summary>
        public static string CodeNotice()
        {
            try
            {
                if (!Master) return null;
                var off = All.Where(c => c.DefaultOn && c.Blocked != null && c.Blocked.Contains("differs")).ToList();
                if (off.Count == 0 || Core.S.RenderCodeNoticeFor == Core.GameVersion) return null;
                Core.S.RenderCodeNoticeFor = Core.GameVersion;
                Core.S.Save(Core.DataPath);
                Core.Log("Render optimisations off because the game code differs: " + string.Join(", ", off.Select(c => c.Name)));
                return $"On game {Core.GameVersion}, {off.Count} of the render savings in Performance fixes are off: this game version's code " +
                       "differs from what they were made for, so they stay off to be safe. Everything else works; a Mac Essentials update will bring them back.";
            }
            catch (Exception e) { Core.Log("Render optimisations notice: " + e.Message); return null; }
        }

        public static string Status() => string.Join(", ", All.Select(c =>
            c.Name + "=" + (c.Blocked != null ? "n/a (" + c.Blocked + ")" : Live(c.Name) ? "on" : Wanted(c.Name) ? "on (standing aside while upscaling)" : "off")));

        // ------------------------------------------------------------ .merender
        public static string Command(string args)
        {
            var w = args.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (w.Length == 0 || w[0] == "status" || w[0] == "list")
                return "Render optimisations " + (Master ? "on" : "off") + ": " + Status() +
                       ". Session flips: .merender <name|all> on|off|default (not saved).";
            if (w.Length < 2) return "Usage: .merender [<name>|all on|off|default]";
            var names = w[0] == "all" ? All.Select(c => c.Name).ToArray() : new[] { w[0] };
            foreach (var n in names)
            {
                if (Get(n) == null) return "No such change: " + n + ". Names: " + string.Join(", ", All.Select(c => c.Name));
                if (w[1] == "default") session.Remove(n);
                else if (w[1] == "on" || w[1] == "off") session[n] = w[1] == "on";
                else return "Usage: .merender [<name>|all on|off|default]";
            }
            if (w[1] == "on" && !Core.S.RenderOptimisations) sessionMaster = true; // a session flip on wins over the master switch (not saved)
            if (w[1] == "default" && w[0] == "all") sessionMaster = null;
            Changed();
            return "Render optimisations: " + Status();
        }

        /// <summary>Debug-script step: ledger &lt;args&gt; (same words as .merender), answer in the log.</summary>
        public static void ScriptStep(string arg)
        {
            // test aid: "ledger pause 1|0" freezes the world (same-spot captures), as the game's pause menu does
            // test aids: "ledger rebuild" rebuilds the game's framebuffers (what a resolution change or the upscaler's
            // switch does), "ledger reload" reloads every shader
            if (arg == "rebuild") { AccessTools.Method(typeof(ClientPlatformWindows), "RebuildFrameBuffers")?.Invoke(Platform, null); Core.Log("LEDGER framebuffers rebuilt"); return; }
            if (arg == "reload") { ShaderRepair.Reload(); Core.Log("LEDGER shaders reloaded"); return; }
            if (arg.StartsWith("pause ")) { api?.PauseGame(arg.EndsWith("1")); Core.Log("LEDGER paused " + api?.IsGamePaused); return; }
            // test aid on Metal: "ledger gpustat <label> <s>": GPU busy (sum of command buffers' GPU time), time blocked
            // waiting for a drawable, and wall time per frame over the window, from the backend's own counters
            if (arg.StartsWith("gpustat ") && Metal.MetalSwitch.Active)
            {
                var w = arg.Split(' ', StringSplitOptions.RemoveEmptyEntries);
                string label = w.Length > 1 ? w[1] : "gpu"; int secs = w.Length > 2 ? int.Parse(w[2]) : 6;
                Metal.Native.vsm_get_stats(out Metal.Native.VsmStats a);
                long f0 = Frame; var sw = System.Diagnostics.Stopwatch.StartNew();
                Core.Defer(secs * 1000, () =>
                {
                    Metal.Native.vsm_get_stats(out Metal.Native.VsmStats b);
                    long n = Math.Max(1, Frame - f0); double wall = sw.Elapsed.TotalMilliseconds / n;
                    double gpu = (b.GpuSeconds - a.GpuSeconds) * 1000 / n, wait = (b.NextDrawableSeconds - a.NextDrawableSeconds) * 1000 / n;
                    double cbs = (double)(b.CommandBuffers - a.CommandBuffers) / n, passes = (double)(b.RenderPasses - a.RenderPasses) / n;
                    Core.Log($"LEDGER GPU [{label}] frames {n}, wall {wall:0.000} ms/frame, GPU busy {gpu:0.000} ms/frame ({100 * gpu / wall:0.0}%), " +
                             $"drawable wait {wait:0.000} ms/frame, {cbs:0.00} command buffers and {passes:0.0} passes per frame");
                });
                return;
            }
            Core.Log("LEDGER " + Command(arg));
        }

        // ------------------------------------------------------------ LoadFrameBuffer (several changes share it)
        static void LoadFbPrefix(EnumFrameBuffer framebuffer)
        {
            try
            {
                switch (framebuffer)
                {
                    case EnumFrameBuffer.Transparent: OitChanges.BeforeTransparent(); break;
                    case EnumFrameBuffer.SSAO: PostChanges.BeforeSsao(); break;
                    case EnumFrameBuffer.FindBright: PostChanges.BeforeFindBright(); break;
                }
            }
            catch (Exception e) { Fail("LoadFrameBuffer prefix", e); }
        }

        static void LoadFbPostfix(EnumFrameBuffer framebuffer)
        {
            try
            {
                switch (framebuffer)
                {
                    case EnumFrameBuffer.Transparent: OitChanges.AfterTransparent(); break;
                    case EnumFrameBuffer.Luma: PostChanges.AfterLuma(); break;
                    case EnumFrameBuffer.FindBright: PostChanges.AfterFindBright(); break;
                }
            }
            catch (Exception e) { Fail("LoadFrameBuffer postfix", e); }
        }

        /// <summary>Something threw in a render hook: block every change (the game's own path from the next call on).</summary>
        /// <summary>One change can't run here after all (found out while rendering): off, shaders follow next frame.</summary>
        internal static void BlockOne(string name, string why)
        {
            if (Get(name)?.Blocked != null) return;
            Block(name, why);
            Core.Log($"Render optimisations: {name} off for this session: {why}");
        }

        internal static bool Failed;
        internal static void Fail(string where, Exception e)
        {
            if (Failed) return;
            Failed = true;
            Core.Log($"Render optimisations: {where} failed, all switched off for this session: {e}");
            foreach (var c in All) Block(c.Name, "failed: " + where);
            try { PostChanges.FbHalfRestore(); } catch { }
        }

        internal static ClientPlatformWindows Platform => Vintagestory.Client.ScreenManager.Platform as ClientPlatformWindows;
    }
}
