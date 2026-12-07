using System;
using System.IO;
using OpenTK.Graphics.OpenGL;

namespace MacDisplay
{
#if !DEBUG_AIDS
    /// <summary>Release builds: the test aids compile to nothing (build with DEBUG_AIDS=1 ./build.sh to get them).</summary>
    public static class DebugCapture
    {
        public static void Request(int delayMs, string label) { }
        public static void RunScript() { }
        public static void RunMenuScript() { }
        public static void FrameStart() { }
        public static void FrameEnd() { }
        public static void PatchDebug(HarmonyLib.Harmony h) { }
        public static bool VanillaMode => false;
        public static void AttachVanilla(Vintagestory.API.Client.ICoreClientAPI api) { }
    }
#else
    /// <summary>
    /// Test aid: when &lt;data&gt;/MacDisplay/debug-capture exists, saves what is on screen (the default framebuffer's
    /// front buffer, so exactly what was displayed) to &lt;data&gt;/MacDisplay/capture-N.bmp a few seconds after each
    /// window-mode change and world load. No effect unless that file exists.
    /// </summary>
    public static class DebugCapture
    {
        static int n;

        public static bool Enabled => Core.DataPath != null && File.Exists(Path.Combine(Settings.Dir(Core.DataPath), "debug-capture"));

        public static void Request(int delayMs, string label)
        {
            if (Enabled) Core.Defer(delayMs, () => Capture(label));
        }

        /// <summary>
        /// Test aid: when &lt;data&gt;/MacDisplay/debug-script exists, runs its lines once a world has loaded:
        /// "wait ms", "mode n" (game window mode), "f11", "tabout", "tabin", "dialog", "close", "capture label",
        /// "state label". Lets the window handling be checked end to end without anyone at the keyboard.
        /// </summary>
        public static void RunScript()
        {
            if (Core.DataPath == null) return;
            string p = Path.Combine(Settings.Dir(Core.DataPath), "debug-script");
            if (!File.Exists(p)) return;
            var steps = new System.Collections.Generic.Queue<string>(File.ReadAllLines(p));
            Core.Log("Debug script: " + steps.Count + " steps");
            Next(steps, 1500);
        }

        // ---- frame timing: time between frame starts, and time spent inside the game's render callback
        static readonly System.Diagnostics.Stopwatch clock = System.Diagnostics.Stopwatch.StartNew();
        static System.Collections.Generic.List<double> intervals, inside;
        static double lastStart = -1, curStart;
        static string fpsLabel;

        public static void FrameStart()
        {
            curStart = clock.Elapsed.TotalMilliseconds;
            if (intervals != null && lastStart >= 0) intervals.Add(curStart - lastStart);
            lastStart = curStart;
        }

        public static void FrameEnd()
        {
            if (inside != null) inside.Add(clock.Elapsed.TotalMilliseconds - curStart);
        }

        // "turn <right degrees> [pitch degrees, + is down]", or "turn =<yaw> ..." for an absolute yaw. Sets the angles directly: the game skips mouse look while the window isn't focused.
        static void Turn(string arg)
        {
            var parts = arg.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            float Deg(int i) => i < parts.Length ? float.Parse(parts[i], System.Globalization.CultureInfo.InvariantCulture) * Vintagestory.API.MathTools.GameMath.DEG2RAD : 0f;
            var ep = World.Api.World.Player.Entity;
            bool abs = parts.Length > 0 && parts[0].StartsWith("=");
            if (abs) parts[0] = parts[0].Substring(1);
            float yaw = Vintagestory.API.MathTools.GameMath.Mod(abs ? Deg(0) : ep.Pos.Yaw - Deg(0), Vintagestory.API.MathTools.GameMath.TWOPI);
            float pitch = parts.Length > 1 ? Vintagestory.API.MathTools.GameMath.PI + Deg(1) : ep.Pos.Pitch;
            ep.Pos.Yaw = yaw; ep.BodyYaw = yaw; ep.Pos.Pitch = pitch;
            World.Api.Input.MouseYaw = yaw; World.Api.Input.MousePitch = pitch;
            Core.Log($"Turned to yaw {yaw * Vintagestory.API.MathTools.GameMath.RAD2DEG:0} pitch {(pitch - Vintagestory.API.MathTools.GameMath.PI) * Vintagestory.API.MathTools.GameMath.RAD2DEG:0} at ={ep.Pos.X:0.00} ={ep.Pos.Y:0.00} ={ep.Pos.Z:0.00}");
        }
        static void StartFps(string label) { fpsLabel = label; intervals = new(); inside = new(); lastStart = -1; uploads = new(); }

        // ---- mesh upload stats (UpdateMesh), per calling method, while an fps phase runs
        class UpStat { public int Calls, Offset0; public double Ms; public long Bytes; public string Kind; }
        static System.Collections.Generic.Dictionary<string, UpStat> uploads;
        static readonly System.Runtime.CompilerServices.ConditionalWeakTable<Vintagestory.API.Client.MeshRef, string> meshKinds = new();
        static void AllocPostfix(Vintagestory.API.Client.MeshRef __result, int xyzSize, int indicesSize, bool staticDraw)
        {
            try { if (__result != null) meshKinds.AddOrUpdate(__result, (staticDraw ? "static " : "dynamic ") + (xyzSize / 1024) + "k/" + (indicesSize / 1024) + "k"); } catch { }
        }
        static void UpdatePrefix(out long __state) { __state = uploads != null ? System.Diagnostics.Stopwatch.GetTimestamp() : 0; }
        static void UboPostfix(long __state, int size)
        {
            if (__state == 0 || uploads == null) return;
            double ms = (System.Diagnostics.Stopwatch.GetTimestamp() - __state) * 1000.0 / System.Diagnostics.Stopwatch.Frequency;
            if (!uploads.TryGetValue("UBO.Update", out var u)) uploads["UBO.Update"] = u = new UpStat();
            u.Calls++; u.Ms += ms; u.Bytes += size;
        }
        static void UpdatePostfix(long __state, Vintagestory.API.Client.MeshRef modelRef, Vintagestory.API.Client.MeshData data)
        {
            if (__state == 0 || uploads == null) return;
            double ms = (System.Diagnostics.Stopwatch.GetTimestamp() - __state) * 1000.0 / System.Diagnostics.Stopwatch.Frequency;
            string who = "?";
            var st = new System.Diagnostics.StackTrace(1, false);
            for (int i = 0; i < st.FrameCount; i++)
            {
                var m = st.GetFrame(i).GetMethod(); var t = m?.DeclaringType;
                if (t == null || t.Name == "ClientPlatformWindows" || t.Name == "RenderAPIBase" || m.Name.Contains("UpdateMesh")) continue;
                while (t.DeclaringType != null && (t.Name.StartsWith("<") || t.Name.Contains("DisplayClass"))) t = t.DeclaringType;
                who = t.Name + "." + m.Name; break;
            }
            if (!uploads.TryGetValue(who, out var u)) uploads[who] = u = new UpStat();
            u.Calls++; u.Ms += ms;
            if (data.XyzOffset == 0 && data.IndicesOffset == 0) u.Offset0++;
            u.Bytes += 4L * (data.XyzCount + data.IndicesCount + data.UvCount) + data.RgbaCount + 4L * (data.CustomFloats?.Count ?? 0) + (data.CustomBytes?.Count ?? 0) + 4L * (data.CustomInts?.Count ?? 0);
            if (u.Kind == null && meshKinds.TryGetValue(modelRef, out var k)) u.Kind = k;
        }

        static void EndFps()
        {
            var iv = intervals; var ins = inside; intervals = null; inside = null;
            var up = uploads; uploads = null;
            if (iv == null || iv.Count < 5) { Core.Log($"PERF [{fpsLabel}] too few frames"); return; }
            iv.Sort(); ins.Sort();
            double P(System.Collections.Generic.List<double> l, double q) => l[Math.Min(l.Count - 1, (int)(q * l.Count))];
            double sum = 0; foreach (var v in iv) sum += v;
            double insSum = 0; foreach (var v in ins) insSum += v;
            var fb = Core.Window.FramebufferSize;
            Core.Log($"PERF [{fpsLabel}] frames {iv.Count}, avg {1000.0 * iv.Count / sum:0.0} fps, " +
                     $"frame ms p50 {P(iv, .5):0.00} p90 {P(iv, .9):0.00} p99 {P(iv, .99):0.00}; " +
                     $"in render callback ms avg {insSum / ins.Count:0.00} p50 {P(ins, .5):0.00}; " +
                     $"render {(int)(fb.X * Vintagestory.Client.NoObf.ClientSettings.SSAA)}x{(int)(fb.Y * Vintagestory.Client.NoObf.ClientSettings.SSAA)}, " +
                     $"view {Vintagestory.Client.NoObf.ClientSettings.ViewDistance}, {Core.Describe()}");
            if (up != null)
            {
                double tot = 0; foreach (var u in up.Values) tot += u.Ms;
                Core.Log($"UPLOADS [{fpsLabel}] modes: chunks {(Core.S.FastChunkUploads ? "unsync" : "vanilla")}, uniforms {(Core.S.FastUniformUploads ? "orphan" : "vanilla")}, shaders repaired {ShaderRepair.Repaired}");
                Core.Log($"UPLOADS [{fpsLabel}] UpdateMesh+UBO total {tot / iv.Count:0.000} ms/frame ({100 * tot / sum:0.0}% of frame time)");
                foreach (var kv in System.Linq.Enumerable.OrderByDescending(up, x => x.Value.Ms))
                    Core.Log($"UPLOADS [{fpsLabel}]   {kv.Key}: {kv.Value.Calls / (double)iv.Count:0.0} calls/frame, {kv.Value.Ms / iv.Count:0.000} ms/frame, " +
                             $"{kv.Value.Bytes / iv.Count / 1024.0:0.0} KB/frame, offset0 {kv.Value.Offset0}/{kv.Value.Calls}, mesh {kv.Value.Kind ?? "(made before tracking)"}");
            }
        }

        /// <summary>
        /// Test aid: when &lt;data&gt;/MacDisplay/debug-menu-script exists, runs its lines once the main menu is up
        /// (same steps as debug-script, plus "screen TypeName", "tab Graphics|Mouse|Controls|Accessibility|Sound|Interface|Developer"
        /// and "mainmenu"). Used for the menu tour: every main-menu screen and settings tab, captured.
        /// </summary>
        public static void RunMenuScript()
        {
            if (Core.DataPath == null) return;
            string p = Path.Combine(Settings.Dir(Core.DataPath), "debug-menu-script");
            if (!File.Exists(p)) return;
            var steps = new System.Collections.Generic.Queue<string>(File.ReadAllLines(p));
            void WaitForMenu()
            {
                if (CurrentScreenName() == "GuiScreenMainRight") { Core.Log("Menu script: " + steps.Count + " steps"); Next(steps, 2000); }
                else Core.Defer(500, WaitForMenu);
            }
            Core.Defer(500, WaitForMenu);
        }

        static object CurrentScreen() =>
            typeof(Vintagestory.Client.ScreenManager).GetField("CurrentScreen", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Public)
                ?.GetValue(Vintagestory.Client.ClientProgram.screenManager);
        static string CurrentScreenName() => CurrentScreen()?.GetType().Name;

        static void Next(System.Collections.Generic.Queue<string> steps, int delay)
        {
            Core.Defer(delay, () =>
            {
                if (steps.Count == 0) { Core.Log("Debug script done"); return; }
                string line = steps.Dequeue().Trim();
                string[] a = line.Split(' ', 2);
                string arg = a.Length > 1 ? a[1] : "";
                int wait = 300;
                try
                {
                    switch (a[0])
                    {
                        case "wait": wait = int.Parse(arg); break;
                        case "mode": Core.ApplyGameMode(int.Parse(arg)); break;
                        case "f11": World.Api.Input.HotKeys["togglefullscreen"].Handler(null); break;
                        case "tabout":
                            // what Cmd-Tab does: another app becomes active
                            IntPtr apps = Objc.Send(Objc.Class("NSRunningApplication"), "runningApplicationsWithBundleIdentifier:",
                                Objc.NSString("com.apple.finder"));
                            Objc.Call(Objc.Send(apps, "firstObject"), "activateWithOptions:", 0UL);
                            break;
                        case "tabin":
                            Objc.Call(Objc.Send(Objc.Class("NSApplication"), "sharedApplication"), "activateIgnoringOtherApps:", true);
                            break;
                        case "fps":
                            {
                                string[] f = arg.Split(' ');
                                StartFps(f[0]);
                                int ms = int.Parse(f[1]) * 1000;
                                Core.Defer(ms, EndFps);
                                wait = ms + 300;
                                break;
                            }
                        case "screen":
                            {
                                var sm = Vintagestory.Client.ClientProgram.screenManager;
                                var t = typeof(Vintagestory.Client.ScreenManager).Assembly.GetType(arg, true);
                                sm.LoadAndCacheScreen(t);
                                break;
                            }
                        case "mainmenu":
                            typeof(Vintagestory.Client.ScreenManager).GetMethod("StartMainMenu", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)
                                .Invoke(Vintagestory.Client.ClientProgram.screenManager, null);
                            break;
                        case "tab":
                            {
                                const System.Reflection.BindingFlags any = System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Public;
                                object scr = CurrentScreen();
                                object menu = scr.GetType().GetField("gameSettingsMenu", any).GetValue(scr);
                                menu.GetType().GetMethod("On" + arg + "Options", any).Invoke(menu, new object[] { true });
                                break;
                            }
                        case "invoke":
                            {
                                // invoke <Method> [int]: call a method on the current screen (e.g. OnCustomize, selectTab 2)
                                const System.Reflection.BindingFlags any = System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Public;
                                string[] f = arg.Split(' ');
                                object scr = CurrentScreen();
                                var m = scr.GetType().GetMethod(f[0], any);
                                var pars = m.GetParameters();
                                object[] args = new object[pars.Length];
                                for (int i = 0; i < pars.Length; i++)
                                    args[i] = i + 1 < f.Length ? Convert.ChangeType(f[i + 1], pars[i].ParameterType) : pars[i].DefaultValue;
                                m.Invoke(scr, args);
                                break;
                            }
                        case "tabs":
                            {
                                // tabs <label>: select and capture every tab of the current screen's "tabs" (GuiTab[]) in turn
                                const System.Reflection.BindingFlags any = System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Public;
                                object scr = CurrentScreen();
                                int n = ((Array)scr.GetType().GetField("tabs", any).GetValue(scr)).Length;
                                var rest = steps.ToArray();
                                steps.Clear();
                                for (int i = 0; i < n; i++)
                                {
                                    steps.Enqueue("invoke selectTab " + i);
                                    steps.Enqueue("wait 1200");
                                    steps.Enqueue("capture " + arg + "-" + i);
                                }
                                foreach (var r in rest) steps.Enqueue(r);
                                Core.Log($"Menu script: {n} tabs");
                                break;
                            }
                        case "modify":
                            {
                                var sm = Vintagestory.Client.ClientProgram.screenManager;
                                string file = Path.Combine(Vintagestory.API.Config.GamePaths.Saves, arg);
                                var scrn = Activator.CreateInstance(typeof(Vintagestory.Client.GuiScreenSingleplayerModify), file, sm, CurrentScreen());
                                sm.GetType().GetMethod("LoadScreen").Invoke(sm, new[] { scrn });
                                break;
                            }
                        case "testdialogs":
                            if (arg == "close") { foreach (var t in testDialogs) t.TryClose(); testDialogs.Clear(); break; }
                            foreach (var area in new[] { Vintagestory.API.Client.EnumDialogArea.LeftTop, Vintagestory.API.Client.EnumDialogArea.CenterTop, Vintagestory.API.Client.EnumDialogArea.RightTop })
                            {
                                var t = new TestDialog(World.Api, area);
                                t.TryOpen();
                                testDialogs.Add(t);
                            }
                            break;
                        case "pitch": World.Api.Input.MousePitch = float.Parse(arg, System.Globalization.CultureInfo.InvariantCulture); break;
                        case "turn": Turn(arg); break;
                        case "fpsbegin": StartFps(arg); break;
                        case "fpsend": EndFps(); break;
                        case "hotkey": World.Api.Input.HotKeys[arg].Handler(null); break;
                        case "padding": Core.S.TopPaddingPt = int.Parse(arg); Core.RefreshSafeArea(); break;
                        case "mark": Core.Log("MARK " + arg); break;
                        case "ssaa":
                            Vintagestory.Client.NoObf.ClientSettings.SSAA = float.Parse(arg, System.Globalization.CultureInfo.InvariantCulture);
                            (Vintagestory.Client.ScreenManager.Platform as Vintagestory.Client.NoObf.ClientPlatformWindows)?.RebuildFrameBuffers();
                            break;
                        case "retina": Core.S.Retina = arg == "1"; Core.RefreshScale(forceResize: true); break;
                        case "view": Vintagestory.Client.NoObf.ClientSettings.ViewDistance = int.Parse(arg); break;
                        case "chat": World.Api.SendChatMessage(arg); break;
                        case "style": Core.S.FullscreenStyle = arg; break;
                        case "dialog": World.OpenDialog(); break;
                        case "close": World.CloseDialog(); break;
                        case "capture": Capture(arg); break;
                        case "state": LogState(arg); break;
                    }
                }
                catch (Exception e) { Core.Log("Debug step '" + line + "' failed: " + e); }
                Next(steps, wait);
            });
        }

        static readonly System.Collections.Generic.List<TestDialog> testDialogs = new();

        /// <summary>
        /// Test aid for benchmarks: when &lt;data&gt;/MacDisplay/debug-worldgen.json exists, a *new* singleplayer world
        /// (e.g. from --openWorld) is created with its seed, mapSizeY and worldgen config overrides:
        /// {"seed": "123", "mapSizeY": 512, "config": {"upheavelCommonness": "1"}}.
        /// </summary>
        /// <summary>
        /// Test aid for "before" screenshots: with MACDISPLAY_VANILLA=1 the mod and boot layer change nothing
        /// (stock 1x window handling); only the debug script and front-buffer captures run.
        /// </summary>
        public static bool VanillaMode => Environment.GetEnvironmentVariable("MACDISPLAY_VANILLA") == "1";

        public static void AttachVanilla(Vintagestory.API.Client.ICoreClientAPI api)
        {
            Core.DataPath ??= Vintagestory.API.Config.GamePaths.DataPath;
            Core.Window = (Vintagestory.Client.ScreenManager.Platform as Vintagestory.Client.NoObf.ClientPlatformWindows)?.window;
            World.Api = api;
            api.Event.RegisterGameTickListener(_ => Core.Tick(), 20);
            api.Event.LevelFinalize += RunScript;
            Core.Log("Vanilla mode (test aid): no display changes, script and captures only");
        }

        public static void PatchDebug(HarmonyLib.Harmony h)
        {
            var m = HarmonyLib.AccessTools.Method(typeof(Vintagestory.Client.ScreenManager), "ConnectToSingleplayer");
            if (m != null) h.Patch(m, prefix: new HarmonyLib.HarmonyMethod(typeof(DebugCapture), nameof(WorldgenPrefix)));
            var cpw = typeof(Vintagestory.Client.NoObf.ClientPlatformWindows);
            var um = HarmonyLib.AccessTools.Method(cpw, "UpdateMesh");
            if (um != null) h.Patch(um, prefix: new HarmonyLib.HarmonyMethod(typeof(DebugCapture), nameof(UpdatePrefix)) { priority = HarmonyLib.Priority.First }, postfix: new HarmonyLib.HarmonyMethod(typeof(DebugCapture), nameof(UpdatePostfix)));
            var ub = HarmonyLib.AccessTools.Method(typeof(Vintagestory.Client.NoObf.UBO), "Update", new[] { typeof(object), typeof(int), typeof(int) });
            if (ub != null) h.Patch(ub, prefix: new HarmonyLib.HarmonyMethod(typeof(DebugCapture), nameof(UpdatePrefix)) { priority = HarmonyLib.Priority.First }, postfix: new HarmonyLib.HarmonyMethod(typeof(DebugCapture), nameof(UboPostfix)));
            var am = HarmonyLib.AccessTools.Method(cpw, "AllocateEmptyMesh");
            if (am != null) h.Patch(am, postfix: new HarmonyLib.HarmonyMethod(typeof(DebugCapture), nameof(AllocPostfix)));
        }

        static void WorldgenPrefix(Vintagestory.Common.StartServerArgs serverargs)
        {
            try
            {
                if (Core.DataPath == null) return;
                string p = Path.Combine(Settings.Dir(Core.DataPath), "debug-worldgen.json");
                if (!File.Exists(p) || File.Exists(serverargs.SaveFileLocation)) return;
                var j = System.Text.Json.Nodes.JsonNode.Parse(File.ReadAllText(p)).AsObject();
                if (j["seed"] != null) serverargs.Seed = j["seed"].ToString();
                if (j["mapSizeY"] != null) serverargs.MapSizeY = (int)j["mapSizeY"];
                if (j["config"] is System.Text.Json.Nodes.JsonObject c)
                {
                    string existing = serverargs.WorldConfiguration?.ToString();
                    var wc = string.IsNullOrWhiteSpace(existing) ? new System.Text.Json.Nodes.JsonObject()
                        : System.Text.Json.Nodes.JsonNode.Parse(existing).AsObject();
                    foreach (var kv in c) wc[kv.Key] = kv.Value?.DeepClone();
                    serverargs.WorldConfiguration = Vintagestory.API.Datastructures.JsonObject.FromJson(wc.ToJsonString());
                }
                Core.Log($"Debug worldgen: new world {serverargs.WorldName}, playstyle {serverargs.PlayStyle}, seed {serverargs.Seed}, " +
                         $"height {serverargs.MapSizeY}, config {serverargs.WorldConfiguration}");
            }
            catch (Exception e) { Core.Log("Debug worldgen failed: " + e); }
        }

        /// <summary>A small top-anchored box, to check which dialogs the notch safe area moves.</summary>
        class TestDialog : Vintagestory.API.Client.GuiDialog
        {
            public override string ToggleKeyCombinationCode => null;
            public TestDialog(Vintagestory.API.Client.ICoreClientAPI capi, Vintagestory.API.Client.EnumDialogArea area) : base(capi)
            {
                var bg = Vintagestory.API.Client.ElementBounds.Fixed(0, 0, 260, 40);
                var dlg = Vintagestory.API.Client.ElementBounds.Fixed(area, 0, 0, 260, 40);
                var c = capi.Gui.CreateCompo("macdisplay-test-" + area, dlg);
                Vintagestory.API.Client.GuiComposerHelpers.AddShadedDialogBG(c, bg, false);
                Vintagestory.API.Client.GuiComposerHelpers.AddStaticText(c, area.ToString(), Vintagestory.API.Client.CairoFont.WhiteSmallText(), Vintagestory.API.Client.ElementBounds.Fixed(10, 8, 240, 25));
                SingleComposer = c.Compose();
            }
        }

        static unsafe void LogState(string label)
        {
            IntPtr w = Core.NSWindow;
            IntPtr app = Objc.Send(Objc.Class("NSApplication"), "sharedApplication");
            Core.Log($"State [{label}]: {Core.Describe()}; gameWindowMode {Vintagestory.Client.NoObf.ClientSettings.GameWindowMode}; " +
                     $"frame {Objc.Rect(w, "frame")}; miniaturized {Objc.Bool(w, "isMiniaturized")}; visible {Objc.Bool(w, "isVisible")}; " +
                     $"appActive {Objc.Bool(app, "isActive")}; presentation {Objc.Long(app, "presentationOptions")}; " +
                     $"glfwIconified {OpenTK.Windowing.GraphicsLibraryFramework.GLFW.GetWindowAttrib(Core.Window.WindowPtr, OpenTK.Windowing.GraphicsLibraryFramework.WindowAttributeGetBool.Iconified)}; " +
                     $"otkState {Core.Window.WindowState}; platformState {Vintagestory.Client.ScreenManager.Platform.GetWindowState()}");
        }

        static unsafe void Capture(string label)
        {
            var fb = Core.Window.FramebufferSize;
            int w = fb.X, h = fb.Y;
            if (w <= 0 || h <= 0) return;
            GL.GetInteger(GetPName.ReadFramebufferBinding, out int prevFbo);
            GL.BindFramebuffer(FramebufferTarget.ReadFramebuffer, 0);
            GL.ReadBuffer(ReadBufferMode.Front);
            GL.PixelStore(PixelStoreParameter.PackAlignment, 1);
            byte[] px = new byte[w * h * 3];
            fixed (byte* p = px) GL.ReadPixels(0, 0, w, h, PixelFormat.Bgr, PixelType.UnsignedByte, (IntPtr)p);
            GL.ReadBuffer(ReadBufferMode.Back);
            GL.BindFramebuffer(FramebufferTarget.ReadFramebuffer, prevFbo);

            int stride = (w * 3 + 3) & ~3;
            string path = Path.Combine(Settings.Dir(Core.DataPath), $"capture-{++n}-{label}.bmp");
            using var f = new BinaryWriter(File.Create(path));
            f.Write((ushort)0x4D42); f.Write(54 + stride * h); f.Write(0); f.Write(54);
            f.Write(40); f.Write(w); f.Write(h); f.Write((ushort)1); f.Write((ushort)24); f.Write(0); f.Write(stride * h);
            f.Write(2835); f.Write(2835); f.Write(0); f.Write(0);
            byte[] pad = new byte[stride - w * 3];
            for (int y = 0; y < h; y++) { f.Write(px, y * w * 3, w * 3); f.Write(pad); }
            Core.Log($"Debug capture {path}: {Core.Describe()}, window frame {Objc.Rect(Core.NSWindow, "frame")}, screen {Core.ScreenFrame}, notch inset {Core.NotchInsetPt} pt");
        }
    }
#endif
}
