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
        public static void PatchEarly(HarmonyLib.Harmony h) { }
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
        /// <summary>UX test aid: puts the Metal switch's saved state into one of the dialog's cases (saved in the test data).</summary>
        static void UxMetal(string what)
        {
            var st = Metal.MetalSwitch.State;
            switch (what)
            {
                case "off": Metal.MetalSwitch.SetEnabled(false); break;
                case "on": Metal.MetalSwitch.SetEnabled(true); break;
                case "auto":
                    Metal.MetalSwitch.SetEnabled(true);
                    st = Metal.MetalSwitch.State;
                    st.Failed = true; st.FailedAt = DateTime.Now.ToString("s");
                    st.FailReason = "the game failed on it two sessions in a row (last time it crashed while playing)";
                    st.Save(Core.DataPath);
                    break;
                case "announce": st.Announced = false; Metal.MetalSwitch.OnWorldLoaded(); break;
            }
        }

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
            Motion();
            curStart = clock.Elapsed.TotalMilliseconds;
            if (intervals != null && lastStart >= 0) intervals.Add(curStart - lastStart);
            lastStart = curStart;
        }

        public static void FrameEnd()
        {
            if (inside != null) inside.Add(clock.Elapsed.TotalMilliseconds - curStart);
        }

        // ---- repeatable camera motion (the "spin", made repeatable for walking)
        // "spin <yaw degrees per frame> <frames> <label>": turns by a fixed step on every rendered frame, then captures the
        // frame rendered after the last step. "walk <blocks per frame> <frames> <label> [yaw degrees per frame]": moves the
        // camera along its horizontal view direction, setting the ABSOLUTE position start + i * step on frame i (no drift
        // from physics; use spectator mode so gravity and collisions don't move it between frames), optionally turning
        // too, then captures. "pose save|load <name>" stores and restores the exact position and angles, so a walk can be
        // repeated from the same start for native and for the upscaler. Each capture logs the pose it was taken at (POSE).
        static float motYawStep, motMove; static int motLeft, motDone; static string motLabel;
        static double motX, motY, motZ; static float motYaw0;
        static readonly System.Collections.Generic.Dictionary<string, double[]> poses = new();
        static Vintagestory.API.Common.EntityPlayer Me => World.Api?.World?.Player?.Entity;
        static float Num(string s) => float.Parse(s, System.Globalization.CultureInfo.InvariantCulture);

        static void StartMotion(string arg, bool walk)
        {
            var f = arg.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            var ep = Me; if (ep == null) return;
            if (walk) { motMove = Num(f[0]); motYawStep = f.Length > 3 ? Num(f[3]) * Vintagestory.API.MathTools.GameMath.DEG2RAD : 0f; }
            else { motYawStep = Num(f[0]) * Vintagestory.API.MathTools.GameMath.DEG2RAD; motMove = f.Length > 3 ? Num(f[3]) : 0f; }
            motLeft = int.Parse(f[1]); motDone = 0; motLabel = f[2];
            motX = ep.Pos.X; motY = ep.Pos.Y; motZ = ep.Pos.Z; motYaw0 = ep.Pos.Yaw;
        }

        static int capLeft; static string capLabel;   // "ssaa <scale> <frames> <label>": a capture that many frames later
        static void Motion()
        {
            if (capLabel != null && --capLeft < 0) { string l = capLabel; capLabel = null; Capture(l); }
            if (motLabel == null) return;
            if (motLeft <= 0) { string l = motLabel; motLabel = null; if (l != "-") Capture(l); return; } // label "-": no capture
            motLeft--; motDone++;
            var ep = Me; if (ep == null) return;
            float yaw = Vintagestory.API.MathTools.GameMath.Mod(motYaw0 - motYawStep * motDone, Vintagestory.API.MathTools.GameMath.TWOPI);
            if (motMove != 0f)
            {
                // the horizontal view direction of the START yaw, from the game's own convention
                var v = new Vintagestory.API.Common.Entities.EntityPos { Yaw = motYaw0, Pitch = Vintagestory.API.MathTools.GameMath.PI }.GetViewVector();
                double len = Math.Sqrt(v.X * v.X + v.Z * v.Z); if (len < 1e-6) len = 1;
                SetPose(motX + v.X / len * motMove * motDone, motY, motZ + v.Z / len * motMove * motDone, yaw, ep.Pos.Pitch);
            }
            else { ep.Pos.Yaw = yaw; ep.BodyYaw = yaw; World.Api.Input.MouseYaw = yaw; }
        }

        static void SetPose(double x, double y, double z, float yaw, float pitch)
        {
            var ep = Me; if (ep == null) return;
            ep.Pos.SetPos(x, y, z); ep.Pos.Motion.Set(0, 0, 0);
            ep.ServerPos.SetPos(x, y, z); ep.PreviousServerPos.SetPos(x, y, z);
            ep.Pos.Yaw = yaw; ep.BodyYaw = yaw; ep.Pos.Pitch = pitch;
            World.Api.Input.MouseYaw = yaw; World.Api.Input.MousePitch = pitch;
        }

        static string PoseText()
        {
            var ep = Me; if (ep == null) return "no player";
            var c = System.Globalization.CultureInfo.InvariantCulture;
            return string.Format(c, "{0:0.000} {1:0.000} {2:0.000} yaw {3:0.00} pitch {4:0.00}", ep.Pos.X, ep.Pos.Y, ep.Pos.Z,
                ep.Pos.Yaw * Vintagestory.API.MathTools.GameMath.RAD2DEG, (ep.Pos.Pitch - Vintagestory.API.MathTools.GameMath.PI) * Vintagestory.API.MathTools.GameMath.RAD2DEG);
        }

        // "pose save <name>", "pose load <name>", "pose <x> <y> <z> <yaw deg> <pitch deg, + is down>"
        static void Pose(string arg)
        {
            var f = arg.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            var ep = Me; if (ep == null || f.Length == 0) return;
            if (f[0] == "save" && f.Length > 1) { poses[f[1]] = new double[] { ep.Pos.X, ep.Pos.Y, ep.Pos.Z, ep.Pos.Yaw, ep.Pos.Pitch }; Core.Log($"POSE saved {f[1]}: {PoseText()}"); return; }
            if (f[0] == "load" && f.Length > 1)
            {
                if (!poses.TryGetValue(f[1], out var q)) { Core.Log("POSE unknown " + f[1]); return; }
                SetPose(q[0], q[1], q[2], (float)q[3], (float)q[4]); Core.Log($"POSE loaded {f[1]}: {PoseText()}"); return;
            }
            if (f.Length >= 5)
            {
                SetPose(Num(f[0]), Num(f[1]), Num(f[2]), Vintagestory.API.MathTools.GameMath.Mod(Num(f[3]) * Vintagestory.API.MathTools.GameMath.DEG2RAD, Vintagestory.API.MathTools.GameMath.TWOPI),
                        Vintagestory.API.MathTools.GameMath.PI + Num(f[4]) * Vintagestory.API.MathTools.GameMath.DEG2RAD);
                Core.Log($"POSE set: {PoseText()}");
            }
        }

        // "aim <x> <y> <z>": turns the camera to look at this point (yaw and pitch found with the game's own view vector).
        static void AimAt(double tx, double ty, double tz)
        {
            var ep = Me; if (ep == null) return;
            double ex = ep.Pos.X, ey = ep.Pos.Y + ep.LocalEyePos.Y, ez = ep.Pos.Z;
            double dx = tx - ex, dy = ty - ey, dz = tz - ez, d = Math.Sqrt(dx * dx + dy * dy + dz * dz);
            if (d < 1e-6) return;
            dx /= d; dy /= d; dz /= d;
            float bestYaw = 0, bestPitch = Vintagestory.API.MathTools.GameMath.PI; double best = -2;
            var t = new Vintagestory.API.Common.Entities.EntityPos();
            for (int py = -80; py <= 80; py += 1)
                for (int yw = 0; yw < 360; yw += 1)
                {
                    t.Yaw = yw * Vintagestory.API.MathTools.GameMath.DEG2RAD; t.Pitch = Vintagestory.API.MathTools.GameMath.PI + py * Vintagestory.API.MathTools.GameMath.DEG2RAD;
                    var v = t.GetViewVector(); double dot = v.X * dx + v.Y * dy + v.Z * dz;
                    if (dot > best) { best = dot; bestYaw = t.Yaw; bestPitch = t.Pitch; }
                }
            SetPose(ep.Pos.X, ep.Pos.Y, ep.Pos.Z, bestYaw, bestPitch);
            Core.Log($"POSE aimed at {tx:0.0} {ty:0.0} {tz:0.0}: {PoseText()}");
        }

        // "findwater <radius> <back> <up> <name>": finds the largest body of surface water near the player (rain-map
        // columns whose top is water, counted in an 11x11 window), puts the camera <back> blocks from its centre towards
        // where the player stands and <up> blocks above the water, looks at the centre, and saves the pose as <name>.
        static void FindWater(string arg)
        {
            var f = arg.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            int r = int.Parse(f[0]); double back = Num(f[1]), up = Num(f[2]); string name = f.Length > 3 ? f[3] : "water";
            var ep = Me; if (ep == null) return;
            var ba = World.Api.World.BlockAccessor;
            int px = (int)ep.Pos.X, pz = (int)ep.Pos.Z, n = 2 * r + 1;
            var wy = new int[n, n];
            int found = 0;
            for (int i = 0; i < n; i++)
                for (int j = 0; j < n; j++)
                {
                    int x = px - r + i, z = pz - r + j;
                    int h = ba.GetRainMapHeightAt(x, z);
                    wy[i, j] = -1;
                    for (int y = h + 1; y >= h - 1 && y > 0; y--)
                    {
                        var b = ba.GetBlock(x, y, z, Vintagestory.API.Common.BlockLayersAccess.Fluid);
                        if (b != null && b.Id != 0 && b.Code?.Path?.StartsWith("water") == true) { wy[i, j] = y; found++; break; }
                    }
                }
            int bi = -1, bj = -1; double bestScore = double.MinValue; int bestCount = 0;
            for (int i = 5; i < n - 5; i++)
                for (int j = 5; j < n - 5; j++)
                {
                    if (wy[i, j] < 0) continue;
                    int c = 0;
                    for (int a = -5; a <= 5; a++) for (int b2 = -5; b2 <= 5; b2++) if (wy[i + a, j + b2] >= 0) c++;
                    double dist = Math.Sqrt((i - r) * (i - r) + (j - r) * (j - r));
                    double score = Math.Min(c, 100) - dist / 8.0;
                    if (score > bestScore) { bestScore = score; bi = i; bj = j; bestCount = c; }
                }
            if (bi < 0) { Core.Log($"WATER none within {r} blocks ({found} water columns)"); return; }
            double cx = px - r + bi + 0.5, cz = pz - r + bj + 0.5, cy = wy[bi, bj] + 1;
            double dx = ep.Pos.X - cx, dz = ep.Pos.Z - cz, dl = Math.Sqrt(dx * dx + dz * dz);
            if (dl < 1e-3) { dx = 1; dz = 0; dl = 1; }
            double camX = cx + dx / dl * back, camZ = cz + dz / dl * back;
            double ground = ba.GetRainMapHeightAt((int)Math.Floor(camX), (int)Math.Floor(camZ)) + 1;
            double camY = Math.Max(cy, ground) + up;
            SetPose(camX, camY, camZ, ep.Pos.Yaw, ep.Pos.Pitch);
            AimAt(cx, cy, cz);
            poses[name] = new double[] { ep.Pos.X, ep.Pos.Y, ep.Pos.Z, ep.Pos.Yaw, ep.Pos.Pitch };
            Core.Log($"WATER {name}: centre {cx:0.0} {cy:0.0} {cz:0.0}, {bestCount} of 121 water columns around it, {found} in all; camera {PoseText()}");
        }

        // "depthonly on|off": the "motion from depth only" mode (shader reload and framebuffer rebuild when switched).
        // "slot <n>": selects hotbar slot n (0-based). "held <label>": logs the item in the active slot.
        static void Held(string label)
        {
            var inv = World.Api.World.Player.InventoryManager;
            var st = inv.ActiveHotbarSlot?.Itemstack;
            Core.Log($"HELD {label}: slot {inv.ActiveHotbarSlotNumber}, {(st == null ? "empty" : st.Collectible?.Code + " x" + st.StackSize)}");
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
            // 1% and 0.1% lows = fps over the slowest 1% / 0.1% of frames (at least one frame), as games report them
            double Low(double frac) { int n = Math.Max(1, (int)Math.Ceiling(frac * iv.Count)); double t = 0; for (int i = iv.Count - n; i < iv.Count; i++) t += iv[i]; return 1000.0 * n / t; }
            float rs = Temporal.DynamicRes.Ssaa();
            Core.Log($"LOWS [{fpsLabel}] avg {1000.0 * iv.Count / sum:0.0} fps, 1% low {Low(0.01):0.0} fps, 0.1% low {Low(0.001):0.0} fps ({Math.Max(1, (int)Math.Ceiling(0.001 * iv.Count))} frame(s)), worst frame {iv[iv.Count - 1]:0.0} ms, {iv.Count} frames, render scale {rs:0.00}");
            Core.Log($"PERF [{fpsLabel}] frames {iv.Count}, avg {1000.0 * iv.Count / sum:0.0} fps, " +
                     $"frame ms p50 {P(iv, .5):0.00} p90 {P(iv, .9):0.00} p99 {P(iv, .99):0.00} max {iv[iv.Count - 1]:0.0}, >50ms {System.Linq.Enumerable.Count(iv, x => x > 50)}; " +
                     $"in render callback ms avg {insSum / ins.Count:0.00} p50 {P(ins, .5):0.00}; " +
                     $"render {(int)(fb.X * rs)}x{(int)(fb.Y * rs)}, " +
                     $"view {Vintagestory.Client.NoObf.ClientSettings.ViewDistance}, {Core.Describe()}");
            if (up != null)
            {
                double tot = 0; foreach (var u in up.Values) tot += u.Ms;
                Core.Log($"UPLOADS [{fpsLabel}] modes: chunks {(Core.S.FastChunkUploads ? "unsync" : "vanilla")}, uniforms {(Core.S.FastUniformUploads ? "orphan" : "vanilla")}, shaders repaired {ShaderRepair.Repaired}, trimmed {ShaderTrim.Trimmed}");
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
                        case "leaveonly": LeaveQuit(quit: false); break; // Leave world and stay at the main menu
                        case "leavequit": LeaveQuit(); break; // Leave world, then the main menu's Quit button (WindowExit on the main thread)
                        case "quitnow": QuitNow("CRASH quitnow step (in the world)"); break; // the game's own quit path from inside the world
                        case "queries": Queries(arg); break; // the game's sun occlusion query and the upscaler's timers, with GL errors
                        case "reenter": Reenter(steps); break; // leave to the main menu, then open the same world again; the rest of the script runs there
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
                        case "spin": StartMotion(arg, walk: false); break;   // spin <deg/frame> <frames> <label>
                        case "walk": StartMotion(arg, walk: true); break;    // walk <blocks/frame> <frames> <label> [deg/frame]
                        case "pose": Pose(arg); break;
                        case "aim": { var q = arg.Split(' ', StringSplitOptions.RemoveEmptyEntries); AimAt(Num(q[0]), Num(q[1]), Num(q[2])); } break;
                        case "findwater": FindWater(arg); break;
                        case "depthonly": Temporal.ShaderInject.SetDepthOnly(arg == "on"); Core.Log("Depth-only motion " + (Temporal.Frame.DepthOnlyMotion ? "on" : "off")); break;
                        case "slot": World.Api.World.Player.InventoryManager.ActiveHotbarSlotNumber = int.Parse(arg); break;
                        case "held": Held(arg); break;
                        case "logpose": Core.Log($"POSE {arg}: {PoseText()}"); break;
                        case "fpsbegin": StartFps(arg); break;
                        case "fpsend": EndFps(); break;
                        case "hotkey": World.Api.Input.HotKeys[arg].Handler(null); break;
                        case "padding": Core.S.TopPaddingPt = int.Parse(arg); Core.RefreshSafeArea(); break;
                        case "mark": Core.Log("MARK " + arg); break;
                case "vignette": // vignette <frost> <damage> <glitch> | vignette off
                    Temporal.Final.DebugEffects = arg == "off" ? null : Array.ConvertAll(arg.Split(' ', StringSplitOptions.RemoveEmptyEntries), x => float.Parse(x, System.Globalization.CultureInfo.InvariantCulture)); break;
                        case "vsmstats": // per-window swaps under Metal (vsimgui's extra OS windows)
                            if (Metal.MetalSwitch.Active)
                            {
                                Metal.Native.vsm_get_stats(out Metal.Native.VsmStats vst);
                                Core.Log($"VSMSTATS {arg}: windows {Metal.Seam.Contexts.Count}, " +
                                         string.Join(", ", System.Linq.Enumerable.Select(Metal.Seam.Contexts.Values, cx => $"0x{cx.WindowPtr.ToInt64():x}{(cx == Metal.Seam.MainContext ? " (main)" : "")} swaps {cx.Swaps}")) +
                                         $"; backend frames {vst.Frames}, presented {vst.Presented}, nil drawables {vst.NilDrawables}, occluded skips {vst.OccludedSkips}, unimplemented {vst.UnimplementedCalls}, GL errors {vst.GlErrors}");
                            }
                            break;
                        case "cmdq": // what Cmd-Q does (the app menu's Quit sends terminate: to NSApp)
                            Core.Log("Debug step: [NSApp terminate:]");
                            Objc.CallPtr(Objc.Send(Objc.Class("NSApplication"), "sharedApplication"), "terminate:", IntPtr.Zero);
                            break;
                        case "modupdates": ModUpdates.Run(manual: true); break; // the check is skipped in scripted runs unless asked for
                        case "look": // look <label>: camera yaw/pitch and hotbar slot, for the scroll and camera-jump tests
                            Core.Log($"LOOK {arg}: yaw {World.Api.Input.MouseYaw:0.000} pitch {World.Api.Input.MousePitch:0.000} slot {World.Api.World.Player.InventoryManager.ActiveHotbarSlotNumber} merged {InputFix.ScrollEventsMerged} jumps {InputFix.JumpsDropped} shortcuts [{ShortcutGuard.Summary}]");
                            break;
                        case "ssaa": // ssaa <scale> [<frames> <label>]: optionally captures the frame rendered <frames> frames after the rebuild (1 = the first one)
                            {
                                var sa = arg.Split(' ', StringSplitOptions.RemoveEmptyEntries);
                                Vintagestory.Client.NoObf.ClientSettings.SSAA = float.Parse(sa[0], System.Globalization.CultureInfo.InvariantCulture);
                                (Vintagestory.Client.ScreenManager.Platform as Vintagestory.Client.NoObf.ClientPlatformWindows)?.RebuildFrameBuffers();
                                if (sa.Length >= 3) { capLeft = int.Parse(sa[1]); capLabel = sa[2]; }
                                break;
                            }
                        case "capafter": { var ca = arg.Split(' ', StringSplitOptions.RemoveEmptyEntries); capLeft = int.Parse(ca[0]); capLabel = ca[1]; } break; // capafter <frames> <label>
                        case "keephistory": Temporal.TaauBackend.KeepHistoryOnResize = arg == "on"; Core.Log("Keep history on resize " + arg); break;
                        case "retina": Core.S.Retina = arg == "1"; Core.RefreshScale(forceResize: true); break;
                        case "view": Vintagestory.Client.NoObf.ClientSettings.ViewDistance = int.Parse(arg); break;
                        case "chat": World.Api.SendChatMessage(arg); break;
                        case "style": Core.S.FullscreenStyle = arg; break;
                        // the dialog's tabs and Advanced list, Metal status lines, the suggestion, a faked refresh rate
                        case "uxtab": SettingsDialog.Tab = int.Parse(arg); World.CloseDialog(); World.OpenDialog(); Core.Log("UX tab " + arg); break;
                        case "uxadvanced": SettingsDialog.Advanced = arg == "on"; World.CloseDialog(); World.OpenDialog(); Core.Log("UX advanced " + arg); break;
                        case "uxmetal": UxMetal(arg); World.CloseDialog(); World.OpenDialog(); Core.Log("UX metal state " + arg + ": " + Metal.MetalSwitch.SwitchStatus()); break;
                        case "uxhint": UpscaleHint.DebugShow(); break;
                        case "linkclick": NoticeTest.Click(World.Api, arg); break;
                        case "button": // button <key>: the open Mac Essentials dialog's button's own click handler (e.g. "button boot")
                            {
                                var dlg = (Vintagestory.API.Client.GuiDialog)typeof(World).GetField("dialog", System.Reflection.BindingFlags.Static | System.Reflection.BindingFlags.NonPublic).GetValue(null);
                                if (dlg == null || !dlg.IsOpened()) { Core.Log("Button: the dialog isn't open"); break; }
                                var b = Vintagestory.API.Client.GuiComposerHelpers.GetButton(dlg.SingleComposer, arg);
                                var h = (Vintagestory.API.Common.ActionConsumable)typeof(Vintagestory.API.Client.GuiElementTextButton).GetField("onClick", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Public).GetValue(b);
                                Core.Log($"Button '{arg}' pressed; boot layer installed {Installer.IsInstalled}");
                                h?.Invoke();
                                Core.Log($"Button '{arg}' done; boot layer installed {Installer.IsInstalled}, BootWanted {Core.S.BootWanted}, AutoBootLayer {Core.S.AutoBootLayer}");
                                break;
                            } // trigger the newest chat link whose href contains arg (the real chat line's link)
                        case "uxlink": UpscaleHint.Handle(arg); Core.Log("UX link " + arg + ": suggestion " + Core.S.UpscaleSuggestion + ", upscaling " + Upscaling.Mode); break;
                        case "uxmode": Core.Log("UX mode " + arg + ": " + Upscaling.Set(arg)); break;
                        case "uxhz": Display.TestHz = int.Parse(arg); Core.Log("UX faked refresh rate " + arg); break;
                        case "uxadvpage": SettingsDialog.AdvPage = int.Parse(arg); SettingsDialog.Advanced = true; World.CloseDialog(); World.OpenDialog(); Core.Log("UX advanced page " + arg); break;
                        case "uxgui": // GUI scale, as the game's own setting would (the dialog recomposes)
                            Vintagestory.Client.NoObf.ClientSettings.GUIScale = float.Parse(arg, System.Globalization.CultureInfo.InvariantCulture);
                            Core.Log("UX GUI scale " + arg + "; window " + Core.Window?.ClientSize); break;
                        case "uxmaster": Fixes.SetMaster(arg == "on"); Core.Log("UX master " + arg + ": " + Fixes.Summary()); break;
                        case "uxsize": // uxsize <w> <h>: the game window's size in points (windowed mode)
                            {
                                var wh = arg.Split(' ', StringSplitOptions.RemoveEmptyEntries);
                                Core.Window.ClientSize = new OpenTK.Mathematics.Vector2i(int.Parse(wh[0]), int.Parse(wh[1]));
                                Core.Log("UX window size " + arg + ": now " + Core.Window.ClientSize + ", framebuffer " + Core.Window.FramebufferSize);
                                break;
                            }
                        case "uxwheel": // uxwheel <notches>: the mouse wheel over the settings dialog (negative scrolls down)
                            {
                                var d = World.Dialog; int n = int.Parse(arg);
                                var ev = new Vintagestory.API.Client.MouseWheelEventArgs { delta = n, deltaPrecise = n };
                                d?.OnMouseWheel(ev);
                                var bar = d?.SingleComposer == null ? null : Vintagestory.API.Client.GuiComposerHelpers.GetScrollbar(d.SingleComposer, "scroll");
                                Core.Log($"UX wheel {n}: handled {ev.IsHandled}, scroll bar {(bar == null ? "none" : bar.CurrentYPosition.ToString("0"))}");
                                break;
                            }
                        case "uxdrop": // uxdrop open | uxdrop pick <n>: mouse clicks on the dialog's first dropdown, then on its n-th list row
                            {
                                var d = World.Dialog as SettingsDialog; var body = d?.ActiveBody;
                                var els = body == null ? null : (System.Collections.Generic.Dictionary<string, Vintagestory.API.Client.GuiElement>)typeof(Vintagestory.API.Client.GuiComposer)
                                    .GetField("interactiveElements", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic).GetValue(body);
                                Vintagestory.API.Client.GuiElementDropDown dd = null;
                                if (els != null) foreach (var el in els.Values) if (el is Vintagestory.API.Client.GuiElementDropDown x && (dd == null || x.Bounds.absY < dd.Bounds.absY)) dd = x;
                                if (dd == null) { Core.Log("UX drop: no dropdown"); break; }
                                var q = arg.Split(' ', StringSplitOptions.RemoveEmptyEntries);
                                if (q[0] == "show") { d.ScrollIntoView(dd.Bounds); Core.Log($"UX drop show: box now at {dd.Bounds.absX:0},{dd.Bounds.absY:0}"); break; }
                                var b = dd.Bounds;
                                int row = q[0] == "pick" ? int.Parse(q[1]) + 1 : 0;
                                int mx = (int)(b.absX + b.OuterWidth / 2), my = (int)(b.absY + b.OuterHeight * (row + 0.5));
                                d.OnMouseMove(new Vintagestory.API.Client.MouseEvent(mx, my, 0, 0)); // lists pick the row under the pointer
                                var down = new Vintagestory.API.Client.MouseEvent(mx, my, Vintagestory.API.Common.EnumMouseButton.Left, 0);
                                d.OnMouseDown(down);
                                var up = new Vintagestory.API.Client.MouseEvent(mx, my, Vintagestory.API.Common.EnumMouseButton.Left, 0);
                                d.OnMouseUp(up);
                                Core.Log($"UX drop {arg}: clicked {mx},{my} (box {b.absX:0},{b.absY:0} {b.OuterWidth:0}x{b.OuterHeight:0}), handled {down.Handled}/{up.Handled}, upscaling {Upscaling.Label(Upscaling.Mode)}");
                                break;
                            }
                        case "uxstatus": Core.Log("UX STATUS " + SettingsDialog.Status().Replace("\n", " // ") + " // CHAT " + SettingsDialog.ChatStatus().Replace("\n", " // ")); break;
                        case "uxtabclick": // click a tab by index through the tab element itself (mouse path)
                            {
                                var dlg0 = (Vintagestory.API.Client.GuiDialog)typeof(World).GetField("dialog", System.Reflection.BindingFlags.Static | System.Reflection.BindingFlags.NonPublic).GetValue(null);
                                var tabs = Vintagestory.API.Client.GuiComposerHelpers.GetHorizontalTabs(dlg0.SingleComposer, "tabs");
                                tabs.SetValue(int.Parse(arg), true);
                                Core.Log("UX tab clicked " + arg + " -> " + SettingsDialog.Tab);
                                break;
                            }
                        case "dialog": World.OpenDialog(); break;
                        case "uxfocus": // uxfocus <label>: the settings dialog's keyboard state (after keypress steps)
                            {
                                var d = World.Dialog; var sc = d?.SingleComposer; var el = sc?.CurrentTabIndexElement;
                                Core.Log($"UX FOCUS [{arg}]: open {d?.IsOpened()}, dialog focused {d?.Focused}, tab {SettingsDialog.Tab}, advanced {SettingsDialog.Advanced}, " +
                                         $"element {(el == null ? "none" : el.GetType().Name + " #" + el.TabIndex)} of {sc?.MaxTabIndex}, outline {SettingsDialog.FocusHighlight(sc)}, " +
                                         $"Performance fixes {Core.S.PerformanceFixes}");
                                break;
                            }
                        case "close": World.CloseDialog(); break;
                        case "capture": Capture(arg); break;
                        case "state": LogState(arg); break;
                        case "trim": Core.S.TrimChunkShaders = arg == "1"; ShaderRepair.Reload(); break; // A/B the shader trim in one session
                        case "mefx": Temporal.Temporal.ScriptStep(arg); break; // mefx <sub> <rest>: a .mefx command, answer in the log (MEFX lines)
                        case "ledger": Ledger.Ledger.ScriptStep(arg); break; // ledger <name|all> on|off|default, or status (LEDGER lines)
                        case "hotkeys": // every registered hotkey with its current mapping (the A/B key's choice)
                            foreach (var kv in World.Api.Input.HotKeys)
                                Core.Log($"HOTKEY {kv.Key} | {kv.Value?.Name} | {kv.Value?.CurrentMapping} | handler {(kv.Value?.Handler != null ? "yes" : "no")} | type {kv.Value?.KeyCombinationType}");
                            break;
                        case "ledgerbreak": LedgerBreak(arg); break; // ledgerbreak <change> compile|link, or restore: break one shader edit on purpose, then reload
                        case "liquiddepth": // liquiddepth 1|0 = full-res liquid depth on/off (rebuilds framebuffers)
                            if (arg.Trim() == "?") { var f5 = Vintagestory.Client.ScreenManager.Platform.FrameBuffers[5]; var f0 = Vintagestory.Client.ScreenManager.Platform.FrameBuffers[0]; Core.Log($"LIQUIDDEPTH now {f5.Width}x{f5.Height}, primary {f0.Width}x{f0.Height}, full {Core.S.FullResLiquidDepth}"); break; }
                            Core.S.FullResLiquidDepth = arg.Trim() != "0"; LiquidDepthRes.DebugDivisor = arg.Trim() == "2" ? 2 : 0;
                            (Vintagestory.Client.ScreenManager.Platform as Vintagestory.Client.NoObf.ClientPlatformWindows)?.RebuildFrameBuffers();
                            ShaderRepair.Reload();
                            { var fb = Vintagestory.Client.ScreenManager.Platform.FrameBuffers[5]; Core.Log($"LIQUIDDEPTH cloud shaders adjusted so far: {LiquidDepthRes.CloudShadersAdjusted}"); Core.Log($"LIQUIDDEPTH full {Core.S.FullResLiquidDepth}: {fb.Width}x{fb.Height}"); }
                            break;
                        case "click":
                            {
                                // click <switch>: what a mouse click on a switch of the open Mac Essentials dialog does (e.g. "click trim")
                                var dlg = (Vintagestory.API.Client.GuiDialog)typeof(World).GetField("dialog", System.Reflection.BindingFlags.Static | System.Reflection.BindingFlags.NonPublic).GetValue(null);
                                if (dlg == null || !dlg.IsOpened()) { Core.Log("Click: the dialog isn't open"); break; }
                                var sw = Vintagestory.API.Client.GuiComposerHelpers.GetSwitch(dlg.SingleComposer, arg);
                                bool before = sw.On;
                                sw.OnMouseDownOnElement(World.Api, new Vintagestory.API.Client.MouseEvent((int)sw.Bounds.absX + 2, (int)sw.Bounds.absY + 2, Vintagestory.API.Common.EnumMouseButton.Left, 0));
                                Core.Log($"Clicked switch '{arg}': {before} -> {sw.On}; settings now trim {Core.S.TrimChunkShaders}, shaders {Core.S.FixShaders}, chunkup {Core.S.FastChunkUploads}, uboup {Core.S.FastUniformUploads}");
                                break;
                            }
                        case "keypress":
                            {
                                // keypress <GlKeys name> [ctrl] [shift] [alt]: a key press through the game's own in-world key handling
                                // (ClientMain.OnKeyDown/OnKeyUp, which picks the hotkey), to see which hotkey really gets it
                                string[] f = arg.Split(' ', StringSplitOptions.RemoveEmptyEntries);
                                var ev = new Vintagestory.API.Client.KeyEvent
                                {
                                    KeyCode = (int)Enum.Parse<Vintagestory.API.Client.GlKeys>(f[0]),
                                    CtrlPressed = Array.IndexOf(f, "ctrl") > 0, ShiftPressed = Array.IndexOf(f, "shift") > 0, AltPressed = Array.IndexOf(f, "alt") > 0,
                                };
                                var cm = World.Api.World as Vintagestory.Client.NoObf.ClientMain;
                                var dlg = (Vintagestory.API.Client.GuiDialog)typeof(World).GetField("dialog", System.Reflection.BindingFlags.Static | System.Reflection.BindingFlags.NonPublic).GetValue(null);
                                bool before = dlg?.IsOpened() == true;
                                if (!keyListening) { keyListening = true; Vintagestory.Client.ScreenManager.hotkeyManager.AddHotkeyListener((code, _) => keyFired = (keyFired == null ? "" : keyFired + ",") + code); }
                                keyFired = null;
                                cm.OnKeyDown(ev);
                                var up = new Vintagestory.API.Client.KeyEvent { KeyCode = ev.KeyCode, CtrlPressed = ev.CtrlPressed, ShiftPressed = ev.ShiftPressed, AltPressed = ev.AltPressed };
                                cm.OnKeyUp(up);
                                Core.Log($"Key press {arg}: handled {ev.Handled}, hotkeys fired [{keyFired}], Mac Essentials dialog open {before} -> {dlg?.IsOpened()}");
                                break;
                            }
                        case "cursor": SetCursor(arg); break;   // cursor <x> <y>: move the real mouse cursor to this point in the window (points, top-left origin)
                        case "mousebtn": MouseBtn(arg == "down"); break;
                        case "hoverdialog": HoverDialog(arg); break; // hoverdialog <element key>: cursor over that settings-dialog element, and a mouse move into the game // mousebtn down|up: a left-button event through GLFW's callback into the window
                        case "patchinfo":
                            {
                                // patchinfo: every method Mac Essentials patches that another Harmony owner patches too
                                int ours = 0, shared = 0;
                                foreach (var m in HarmonyLib.Harmony.GetAllPatchedMethods())
                                {
                                    var pi = HarmonyLib.Harmony.GetPatchInfo(m);
                                    if (pi == null || !pi.Owners.Contains(Core.HarmonyId)) continue;
                                    ours++;
                                    if (pi.Owners.Count < 2) continue;
                                    shared++;
                                    string Who(System.Collections.Generic.IEnumerable<HarmonyLib.Patch> ps) => string.Join(",", System.Linq.Enumerable.Select(ps, x => x.owner + "/" + x.priority));
                                    Core.Log($"Patch info: {m.DeclaringType?.FullName}.{m.Name} shared: prefixes [{Who(pi.Prefixes)}] postfixes [{Who(pi.Postfixes)}] transpilers [{Who(pi.Transpilers)}] finalizers [{Who(pi.Finalizers)}]");
                                }
                                Core.Log($"Patch info: Mac Essentials patches {ours} methods, {shared} also patched by others");
                                break;
                            }
                        case "dialogstate":
                            {
                                var dlg = (Vintagestory.API.Client.GuiDialog)typeof(World).GetField("dialog", System.Reflection.BindingFlags.Static | System.Reflection.BindingFlags.NonPublic).GetValue(null);
                                var hk = World.Api.Input.HotKeys["macdisplay"];
                                var same = System.Linq.Enumerable.Where(World.Api.Input.HotKeys.Values, k => k != hk && k.CurrentMapping != null && hk.CurrentMapping != null && k.CurrentMapping.ToString() == hk.CurrentMapping.ToString()); var sameCodes = System.Linq.Enumerable.Select(same, k => k.Code);
                                Core.Log($"Dialog [{arg}]: open {dlg?.IsOpened()}, hotkey {hk.CurrentMapping}, other hotkeys on the same keys: [{string.Join(", ", sameCodes)}]; trim switch {(dlg?.SingleComposer == null ? "-" : Vintagestory.API.Client.GuiComposerHelpers.GetSwitch(dlg.SingleComposer, "trim")?.On.ToString())}");
                                break;
                            }
                        case "trimskip": // trimskip <part,part|->: leave these parts of the shader trim out (bisecting)
                            ShaderTrim.Skip.Clear();
                            foreach (var t in arg.Split(',', StringSplitOptions.RemoveEmptyEntries)) if (t != "-") ShaderTrim.Skip.Add(t.Trim());
                            ShaderRepair.Reload(); break;
                    }
                }
                catch (Exception e) { Core.Log("Debug step '" + line + "' failed: " + e); }
                Next(steps, wait);
            });
        }


        static unsafe void SetCursor(string arg)
        {
            string[] f = arg.Split(' ');
            double x = double.Parse(f[0], System.Globalization.CultureInfo.InvariantCulture), y = double.Parse(f[1], System.Globalization.CultureInfo.InvariantCulture);
            OpenTK.Windowing.GraphicsLibraryFramework.GLFW.SetCursorPos(Core.Window.WindowPtr, x, y);
            OpenTK.Windowing.GraphicsLibraryFramework.GLFW.GetCursorPos(Core.Window.WindowPtr, out double gx, out double gy);
            Core.Log($"Cursor set to {x:0},{y:0} pt; GLFW reports {gx:0},{gy:0}; client {Core.Window.ClientSize}, framebuffer {Core.Window.FramebufferSize}");
        }

        static void Queries(string label)
        {
            const System.Reflection.BindingFlags F = System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Public;
            var sb = new System.Text.StringBuilder("QUERIES " + label + ": pending GL error " + GL.GetError());
            try
            {
                var game = World.Api?.World;
                var systems = (Array)game.GetType().GetField("clientSystems", F).GetValue(game);
                foreach (var sys in systems)
                {
                    if (sys?.GetType().Name != "SystemRenderSunMoon") continue;
                    var t = sys.GetType();
                    int id = (int)t.GetField("occlQueryId", F).GetValue(sys);
                    sb.Append($"; sun query {id} isQuery {GL.IsQuery(id)} nowQuerying {t.GetField("nowQuerying", F).GetValue(sys)} firstTickDone {t.GetField("firstTickDone", F).GetValue(sys)}");
                    GL.GetQueryObject(id, GetQueryObjectParam.QueryResultAvailable, out int avail);
                    sb.Append($" available {avail} -> error {GL.GetError()}");
                }
                var tb = typeof(Temporal.TaauBackend);
                var cur = tb.GetField("current", System.Reflection.BindingFlags.Static | System.Reflection.BindingFlags.NonPublic)?.GetValue(null);
                foreach (var name in new[] { "timerResolve", "timerSharpen" })
                {
                    var tm = cur == null ? null : tb.GetField(name, F).GetValue(cur);
                    if (tm == null) { sb.Append($"; {name} none"); continue; }
                    var tt = tm.GetType();
                    int q = (int)tt.GetField("query", F).GetValue(tm);
                    sb.Append($"; {name} query {q} isQuery {(q != 0 && GL.IsQuery(q))} created {tt.GetField("created", F).GetValue(tm)} pending {tt.GetField("pending", F).GetValue(tm)} samples {tt.GetField("Samples").GetValue(tm)}");
                }
            }
            catch (Exception e) { sb.Append("; failed: " + e.Message); }
            Core.Log(sb.ToString());
        }

        // what the main menu's Quit button does (GuiCompositeMainMenuLeft.OnQuit ends in WindowExit on the main thread).
        static void QuitNow(string why)
        {
            Core.Log("QUIT " + why);
            var plat = Vintagestory.Client.ScreenManager.Platform;
            var m = System.Linq.Enumerable.First(plat.GetType().GetMethods(System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic), x => x.Name == "WindowExit");
            var args = System.Linq.Enumerable.ToArray(System.Linq.Enumerable.Select(m.GetParameters(), p => p.ParameterType == typeof(string) ? (object)why : p.ParameterType.IsEnum ? Enum.ToObject(p.ParameterType, 0) : p.DefaultValue));
            m.Invoke(plat, args);
        }

        static void LeaveQuit(bool quit = true)
        {
            string p = Path.Combine(Settings.Dir(Core.DataPath), "debug-script");
            try { File.Delete(p); } catch { }
            Core.Log("LEAVEQUIT leaving the world");
            const System.Reflection.BindingFlags F = System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Public;
            try
            {
                object game = World.Api?.World;
                var t = game.GetType();
                t.GetMethod("SendLeave", F)?.Invoke(game, new object[] { 0 });
                var d = System.Linq.Enumerable.First(t.GetMethods(F), m => m.Name == "DestroyGameSession" && m.GetParameters().Length == 2);
                d.Invoke(game, new object[] { false, Enum.ToObject(d.GetParameters()[1].ParameterType, 1) });
            }
            catch (Exception e) { Core.Log("LEAVEQUIT leave failed: " + (e.InnerException?.Message ?? e.Message)); }
            int tries = 0;
            void WaitMenu()
            {
                if (CurrentScreenName() == "GuiScreenMainRight")
                {
                    Core.Log($"LEAVEQUIT at the main menu after {tries * 0.5:0.0} s" + (quit ? "; quitting from the menu in 3 s" : "; staying"));
                    if (quit) Core.Defer(3000, () => QuitNow("Main screen quit button was pressed (CRASH leavequit step)"));
                    else Core.Defer(5000, () => Core.Log("MARK END"));
                }
                else if (++tries < 240) Core.Defer(500, WaitMenu);
                else Core.Log("LEAVEQUIT the main menu never came");
            }
            Core.Defer(500, WaitMenu);
        }

        static void Reenter(System.Collections.Generic.Queue<string> steps)
        {
            string p = Path.Combine(Settings.Dir(Core.DataPath), "debug-script");
            File.WriteAllLines(p, steps.ToArray());
            int left = steps.Count; steps.Clear();
            Core.Log($"REENTER leaving the world ({left} steps saved for the next world)");
            var sm = Vintagestory.Client.ClientProgram.screenManager;
            const System.Reflection.BindingFlags F = System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Public;
            // what the pause menu's "Leave world" button does (GuiDialogEscapeMenu.OnLeaveWorld): SendLeave(0), then
            // DestroyGameSession(false, (EnumExitMode)1)
            try
            {
                object game = World.Api?.World;
                var t = game.GetType();
                t.GetMethod("SendLeave", F)?.Invoke(game, new object[] { 0 });
                var d = System.Linq.Enumerable.First(t.GetMethods(F), m => m.Name == "DestroyGameSession" && m.GetParameters().Length == 2);
                d.Invoke(game, new object[] { false, Enum.ToObject(d.GetParameters()[1].ParameterType, 1) });
                Core.Log("REENTER left via " + t.Name + ".DestroyGameSession, as the Leave world button does");
            }
            catch (Exception e) { Core.Log("REENTER leave failed: " + (e.InnerException?.Message ?? e.Message)); }
            int tries = 0;
            void WaitMenu()
            {
                if (CurrentScreenName() == "GuiScreenMainRight")
                {
                    Core.Log($"REENTER at the main menu after {tries * 0.5:0.0} s; opening the world again");
                    Core.Defer(3000, () => typeof(Vintagestory.Client.ScreenManager).GetMethod("openWorldFromArgs", F).Invoke(sm, null));
                }
                else if (++tries < 240) Core.Defer(500, WaitMenu);
                else Core.Log("REENTER the main menu never came (screen " + CurrentScreenName() + ")");
            }
            Core.Defer(500, WaitMenu);
        }

        static unsafe void HoverDialog(string key)
        {
            var el = World.Dialog?.SingleComposer?.GetElement(key);
            if (el == null) { Core.Log("HOVER no element " + key); return; }
            var b = el.Bounds;
            double fx = b.absX + b.OuterWidth / 2, fy = b.absY + b.OuterHeight / 2;              // framebuffer pixels
            double sx = Core.Window.ClientSize.X / (double)Core.Window.FramebufferSize.X;         // to window points
            double sy = Core.Window.ClientSize.Y / (double)Core.Window.FramebufferSize.Y;
            SetCursor(string.Format(System.Globalization.CultureInfo.InvariantCulture, "{0} {1}", fx * sx, fy * sy));
            var cb = typeof(OpenTK.Windowing.Desktop.NativeWindow).GetMethod("CursorPosCallback", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic);
            object wp = System.Reflection.Pointer.Box(Core.Window.WindowPtr, typeof(OpenTK.Windowing.GraphicsLibraryFramework.Window*));
            if (cb != null) cb.Invoke(Core.Window, new object[] { wp, fx * sx, fy * sy });
            Core.Log($"HOVER {key}: element at {b.absX:0},{b.absY:0} {b.OuterWidth:0}x{b.OuterHeight:0} px; mouse move {(cb != null ? "sent" : "not found")}");
        }

        static unsafe void MouseBtn(bool down)
        {
            var cb = typeof(OpenTK.Windowing.Desktop.NativeWindow).GetMethod("MouseButtonCallback", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic);
            object wp = System.Reflection.Pointer.Box(Core.Window.WindowPtr, typeof(OpenTK.Windowing.GraphicsLibraryFramework.Window*));
            cb.Invoke(Core.Window, new object[] { wp, OpenTK.Windowing.GraphicsLibraryFramework.MouseButton.Left,
                down ? OpenTK.Windowing.GraphicsLibraryFramework.InputAction.Press : OpenTK.Windowing.GraphicsLibraryFramework.InputAction.Release,
                (OpenTK.Windowing.GraphicsLibraryFramework.KeyModifiers)0 });
            Core.Log("Mouse button " + (down ? "down" : "up") + " sent");
        }

        static readonly System.Collections.Generic.List<TestDialog> testDialogs = new();
        static bool keyListening; static string keyFired;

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

        /// <summary>
        /// Test aid: debug builds never contact the account server. The startup session check is answered "offline"
        /// (singleplayer still works), so automated test runs can't affect the account's real sessions while the
        /// player is playing on another computer. Installed by the boot layer, before the check runs.
        /// </summary>
        public static void PatchEarly(HarmonyLib.Harmony h)
        {
            var sm = HarmonyLib.AccessTools.TypeByName("Vintagestory.Client.MaxObf.SessionManager");
            var m = sm == null ? null : HarmonyLib.AccessTools.Method(sm, "ValidateSessionKeyWithServer");
            if (m == null) { Core.Log("Debug build: session check not found, NOT forcing offline mode"); return; }
            h.Patch(m, prefix: new HarmonyLib.HarmonyMethod(typeof(DebugCapture), nameof(OfflinePrefix)));
            Core.Log("Debug build: account server check skipped, the game will start in offline mode");
        }

        static bool OfflinePrefix(object __0)
        {
            if (__0 is not Delegate done) return true;
            done.DynamicInvoke(Enum.ToObject(done.GetType().GetGenericArguments()[0], 2)); // EnumAuthServerResponse.Offline
            return false;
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

        // FINAL test aid: make one render-optimisation shader edit fail on purpose (compile: a #error line; link, ssaoz
        // only: a call to a function that is declared but never defined), then reload the shaders, to see the edit
        // backed out and the game's own shader linked. "restore" puts the edits back as built.
        static readonly System.Collections.Generic.Dictionary<object, string> ledgerBroken = new();
        static void LedgerBreak(string arg)
        {
            var q = arg.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            const System.Reflection.BindingFlags F = System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Static;
            var edits = (Array)typeof(Ledger.LedgerShaders).GetField("Edits", F).GetValue(null);
            int n = 0;
            foreach (var e in edits)
            {
                var t = e.GetType(); var repl = t.GetField("Repl");
                if (q[0] == "restore") { if (ledgerBroken.TryGetValue(e, out var r0)) { repl.SetValue(e, r0); n++; } continue; }
                if ((string)t.GetField("Change").GetValue(e) != q[0]) continue;
                string r = (string)repl.GetValue(e);
                if (!ledgerBroken.ContainsKey(e)) ledgerBroken[e] = r;
                if (q.Length > 1 && q[1] == "link")
                {
                    if (r.Contains("uniform sampler2D gDepthZ;")) repl.SetValue(e, r + "\nfloat ledgerBreakMissing(float x);");
                    else if (r.Contains("texture(gDepthZ")) repl.SetValue(e, "ledgerBreakMissing(" + r + ")");
                    else continue;
                }
                else if (n == 0) repl.SetValue(e, r + "\n#error ledgerbreak\n");
                else continue;
                n++;
            }
            if (q[0] == "restore") ledgerBroken.Clear();
            Core.Log($"LEDGERBREAK {arg}: {n} edit(s) changed; reloading shaders");
            ShaderRepair.Reload();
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
            Core.Log($"POSE capture {label}: {PoseText()}");
            Core.Log($"Debug capture {path}: {Core.Describe()}, window frame {Objc.Rect(Core.NSWindow, "frame")}, screen {Core.ScreenFrame}, notch inset {Core.NotchInsetPt} pt");
        }
    }
#endif
}
