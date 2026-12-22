using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;

namespace MacDisplay.Metal
{
    /// <summary>One start of the game on the Metal renderer, as remembered in metal.json (the last ten are kept).</summary>
    public class MetalSession
    {
        public string Start { get; set; }
        public string End { get; set; }
        public double Minutes { get; set; }
        /// <summary>How far it got: starting, window, menu, world, running (600 frames in a world).</summary>
        public string Stage { get; set; }
        /// <summary>clean, quit (a quit signal, through the game's exit path), crash (in rendering code or native),
        /// game-crash (the game's crash reporter, not in rendering code), killed (ended with no crash report: force quit,
        /// kill, or a crash macOS did not report), machine (the Mac restarted or lost power), unknown.</summary>
        public string Ended { get; set; }
        /// <summary>This end counted against the Metal renderer (see MetalSwitch.Judge).</summary>
        public bool Counted { get; set; }
        public string Note { get; set; }
        /// <summary>The game's process id, so a crash report written after a clean end can be matched to it.</summary>
        public int Pid { get; set; }
    }

    /// <summary>The player's choice and what happened to it, in &lt;data&gt;/MacDisplay/metal.json (per computer, like settings.json).</summary>
    public class MetalState
    {
        /// <summary>The player turned "Metal renderer (experimental)" on. Default off.</summary>
        public bool Enabled { get; set; }
        /// <summary>A start on Metal failed; the game runs on Apple's GL until the player turns the switch on again.</summary>
        public bool Failed { get; set; }
        public string FailReason { get; set; }
        public string FailedAt { get; set; }
        public string FailedBuild { get; set; }
        /// <summary>The player has been told about the failure (once, in chat).</summary>
        public bool Announced { get; set; }
        /// <summary>A one-line note for the next world load that is not a failure (an unclean end that was forgiven).</summary>
        public string Notice { get; set; }
        /// <summary>The last start failed after the window existed, so the next start uses Apple's OpenGL for
        /// one session (with one chat line), and the start after that tries Metal again. Never set by the player.</summary>
        public bool GlOnce { get; set; }
        public string GlOnceReason { get; set; }
        /// <summary>The last ten sessions on Metal, oldest first.</summary>
        public List<MetalSession> Sessions { get; set; } = new List<MetalSession>();

        static readonly JsonSerializerOptions Opts = new JsonSerializerOptions { WriteIndented = true };
        static string PathFor(string data) => Path.Combine(Settings.Dir(data), "metal.json");

        public static MetalState Load(string data)
        {
            try
            {
                string p = PathFor(data);
                if (File.Exists(p))
                {
                    var s = JsonSerializer.Deserialize<MetalState>(File.ReadAllText(p)) ?? new MetalState();
                    s.Sessions ??= new List<MetalSession>();
                    return s;
                }
            }
            catch (Exception e) { Core.Log("Metal: couldn't read metal.json, treating the renderer as off: " + e.Message); }
            return new MetalState();
        }

        public void Save(string data)
        {
            try
            {
                Directory.CreateDirectory(Settings.Dir(data));
                string p = PathFor(data), tmp = p + ".tmp";
                File.WriteAllText(tmp, JsonSerializer.Serialize(this, Opts));
                File.Move(tmp, p, overwrite: true);
            }
            catch (Exception e) { Core.Log("Metal: couldn't save metal.json: " + e.Message); }
        }
    }

    /// <summary>
    /// The "Metal renderer (experimental)" switch: decides at start-up (boot layer, before any window exists) whether
    /// the game renders through libvsmetal, unpacks the dylib, starts the seam, guards the session and falls back to
    /// Apple's OpenGL when anything fails.
    ///
    /// Platform gate first: anything but Apple-silicon macOS 14 or later returns before any file is read or written
    /// and before the Native class (the only P/Invoke surface of libvsmetal) is touched. (On Windows, Linux and Intel
    /// Macs neither the boot layer nor the mod runs at all: StartupHook.Initialize and MacDisplayMod.ShouldLoad.)
    ///
    /// Fallbacks:
    ///   before the window exists (setting off, VSMETAL_DISABLE, untested game version, a failed start last time,
    ///     dylib missing/corrupt/not loading, API mismatch, no Metal device, a patch that does not apply, backend init):
    ///     nothing is patched, the game starts on Apple's GL in this same process;
    ///   after the window exists (attach failed, an exception in the first frames, nothing reaching the screen): this
    ///     process cannot change renderer any more, so the failure is recorded and the game restarts itself on Apple's GL
    ///     when it was started from its app the ordinary way, otherwise it tells the player to start it again;
    ///   the session guard: metal-guard is written at start-up and kept (with a heartbeat) for the whole session; the
    ///     game's exit path removes it and records a clean session. Found at the next start, the last session is judged
    ///     (Judge): a crash before the world ran 600 frames falls back at once; a later crash falls back unless earlier
    ///     clean sessions outnumber the crashes three to one; an end with no crash report (force quit, kill) counts
    ///     only when the session before it also ended uncleanly; the Mac restarting does not count.
    /// Every fallback: reason in client-main.log (or boot.log), metal.json set to Failed (no retry until the player turns
    /// the switch on again), and one chat message at the next world load.
    /// </summary>
    public static class MetalSwitch
    {
        public const int GuardFramesInWorld = 600;
        public const int KeptSessions = 10;
        static MetalState state;
        /// <summary>Loaded at boot; in a copy that did not boot (mod only), on first use.</summary>
        public static MetalState State { get => state ??= MetalState.Load(data ?? Core.DataPath); set => state = value; }
        public static bool Active;           // the game renders through Metal in this process
        /// <summary>The start-up decision ran in this process (the boot layer is this build and running).</summary>
        public static bool BootRan;
        public static string NotActiveBecause;
        static string data;
        static bool worldLoaded, exiting;
        static long worldSwap0 = -1;
        static volatile bool termRequested;
        static volatile string guardStage;
        static string sessionStart;
        static volatile string endNote;      // set by the crash hooks or a quit signal before the game's exit path runs
        static long lastSwapTicks;
        static volatile bool sessionOpen;
        static readonly object guardLock = new object();
        static readonly List<PosixSignalRegistration> signals = new List<PosixSignalRegistration>();

        static string GuardFile => Path.Combine(Settings.Dir(data), "metal-guard");
        /// <summary>The start is still guarded (before 600 frames in a world): exceptions in a frame fall back at once.</summary>
        public static bool Guarding => guardStage != null && guardStage != "running";
        public static string BuildId => ResourceText("vsmetal.sha256")?.Substring(0, 16) ?? "none";

        // ------------------------------------------------------------------------------------------------ platform

        /// <summary>Tests only (set by reflection): pretend to be another platform. Null = the real one.</summary>
        internal static bool? FakeMacOS, FakeArm64;
        internal static Version FakeOsVersion;

        /// <summary>Null when this Mac can run the Metal renderer, else why not, in words for the player. Reads nothing
        /// from disk and calls nothing native.</summary>
        public static string Unavailable()
        {
            bool mac = FakeMacOS ?? OperatingSystem.IsMacOS();
            bool arm = FakeArm64 ?? RuntimeInformation.ProcessArchitecture == Architecture.Arm64;
            if (!mac || !arm) return "needs an Apple silicon Mac";
            Version v = FakeOsVersion ?? Environment.OSVersion.Version;
            if (v.Major < 14) return "needs macOS 14 or later (this Mac has " + v.Major + "." + Math.Max(0, v.Minor) + ")";
            return null;
        }

        // ------------------------------------------------------------------------------------------------ start-up

        /// <summary>Boot layer, after its own early patches: before any window exists. Never throws.</summary>
        public static void OnBoot()
        {
            BootRan = true;
            try
            {
                string unavailable = Unavailable();
                if (unavailable != null)
                {
                    // nothing read, nothing written: a metal.json or guard synced from another Mac stays as it is
                    NotActiveBecause = unavailable;
                    Core.Log("Metal renderer not used: " + unavailable);
                    return;
                }
                data = Core.DataPath;
                State = MetalState.Load(data);
                string why = Decide();
                if (why != null)
                {
                    NotActiveBecause = why;
                    Core.Log("Metal renderer not used: " + why);
                    return;
                }
                OpenSession();
                try
                {
                    Inject("dylib");
                    Native.DylibPath = Unpack();
                    Native.Load();
                    Seam.Log = s => Core.Log("[vsmetal] " + s);
                    string cs = Environment.GetEnvironmentVariable("VSMETAL_COLORSPACE");
                    if (!string.IsNullOrEmpty(cs)) Seam.Colorspace = cs;
                    Seam.Install(int.TryParse(Environment.GetEnvironmentVariable("VSMETAL_LOG_LEVEL"), out int ll) ? ll : 1);
                }
                catch (Exception e)
                {
                    Failed(e is MetalFailure ? e.Message : e is DllNotFoundException || e is BadImageFormatException ? "the Metal library could not be loaded (" + e.Message + ")" : "the Metal renderer could not start: " + e.Message, e, relaunch: false);
                    return;
                }
                Active = true;
                foreach (var sig in new[] { PosixSignal.SIGTERM, PosixSignal.SIGINT, PosixSignal.SIGHUP })
                {
                    try { signals.Add(PosixSignalRegistration.Create(sig, OnQuitSignal)); }
                    catch (Exception e) { Core.Log("Metal: no " + sig + " handler: " + e.Message); }
                }
                AppDomain.CurrentDomain.ProcessExit += (_, _) => EndSession("clean", "process exit");
                AppDomain.CurrentDomain.UnhandledException += (_, a) => NoteCrash(a.ExceptionObject as Exception, "unhandled exception");
                new Thread(Heartbeat) { IsBackground = true, Name = "Metal session heartbeat" }.Start();
                Core.Log($"Metal renderer starting (build {BuildId}, {Native.DylibPath})");
            }
            catch (Exception e)
            {
                Active = false;
                Core.Log("Metal: unexpected error at start-up, using Apple's OpenGL: " + e);
                sessionOpen = false;
                ClearGuard();
            }
        }

        /// <summary>Null if Metal should be tried now, else why not (for the log). Only called on a supported Mac.</summary>
        static string Decide()
        {
            string dis = Environment.GetEnvironmentVariable("VSMETAL_DISABLE");
            if (!State.Enabled) { ClearGuard(); return "the switch is off"; }
            if (!string.IsNullOrEmpty(dis) && dis != "0") { ClearGuard(); return "VSMETAL_DISABLE=" + dis + " (kill switch)"; }
            if (State.Failed) { ClearGuard(); return "turned off automatically: " + State.FailReason + " (Ctrl+F9 has Try again)"; }
            NoteCrashAfterCleanEnd();
            if (File.Exists(GuardFile))
            {
                var last = JudgeLastSession();
                if (last != null) return last;
            }
            if (State.GlOnce)
            {
                // the last start failed after its window opened; this one session runs on Apple's GL, the next tries Metal
                string r = State.GlOnceReason ?? "it couldn't start";
                State.GlOnce = false;
                State.Notice = "The Metal renderer couldn't start last time, so this session uses Apple's OpenGL. It will be tried again at the next start.";
                State.Save(data);
                return "one session on Apple's OpenGL after a failed start (" + r + ")";
            }
            if (!Core.GameTested) return $"game {Core.GameVersion} is newer than this mod was tested on ({Core.TestedSeries}x)";
            if (ResourceStream("vsmetal.dylib") == null) return "this build of Mac Essentials has no Metal library in it";
            return null;
        }

        static string StageWords(string stage) => stage switch
        {
            "starting" => "before the window opened",
            "window" => "after the window opened",
            "menu" => "at the main menu or while loading a world",
            "world" => "in the first seconds in a world",
            "running" => "while playing",
            _ => "stage " + stage,
        };

        /// <summary>Writes the dylib into &lt;data&gt;/MacDisplay/metal/ under a name made from its hash; reuses a good copy.</summary>
        static string Unpack()
        {
            string sha = ResourceText("vsmetal.sha256")?.Trim();
            if (string.IsNullOrEmpty(sha)) throw new MetalFailure("the Metal library's checksum is missing from the mod");
            string dir = Path.Combine(Settings.Dir(data), "metal");
            Directory.CreateDirectory(dir);
            string path = Path.Combine(dir, "libvsmetal-" + sha.Substring(0, 16) + ".dylib");
            byte[] bytes;
            using (var s = ResourceStream("vsmetal.dylib"))
            using (var ms = new MemoryStream()) { s.CopyTo(ms); bytes = ms.ToArray(); }
            // the name says which build; the bytes say whether the copy on disk is intact
            bool good = false;
            try { good = File.Exists(path) && new FileInfo(path).Length == bytes.Length && File.ReadAllBytes(path).AsSpan().SequenceEqual(bytes); } catch { }
            if (!good)
            {
                string tmp = path + ".tmp";
                File.WriteAllBytes(tmp, bytes);
                File.Move(tmp, path, overwrite: true);
                Core.Log("Metal: unpacked " + path);
            }
            try { removexattr(path, "com.apple.quarantine", 0); } catch { }
            foreach (string old in Directory.GetFiles(dir, "libvsmetal-*"))
                if (old != path) { try { File.Delete(old); } catch { } }
            return path;
        }

        [DllImport("libc", SetLastError = true)] static extern int removexattr(string path, string name, int options);
        [DllImport("libc")] static extern void _exit(int status);
        [DllImport("libc")] static extern void abort();
        [DllImport("libc")] static extern nint strlen(IntPtr s);
        [DllImport("libc")] static extern int getppid();
        [DllImport("libc")] static extern unsafe int sysctlbyname(string name, void* oldp, ref nint oldlenp, IntPtr newp, nint newlen);

        static Stream ResourceStream(string name) => typeof(MetalSwitch).Assembly.GetManifestResourceStream(name);
        static string ResourceText(string name)
        {
            using var s = ResourceStream(name);
            if (s == null) return null;
            using var r = new StreamReader(s);
            return r.ReadToEnd().Trim();
        }

        // ------------------------------------------------------------------------------------- the session guard

        static void OpenSession()
        {
            sessionStart = DateTime.Now.ToString("s");
            sessionOpen = true;
            lastSwapTicks = Environment.TickCount64;
            WriteGuard("starting");
        }

        static string GuardText(string stage, long swapAge, string extra = "") =>
            $"stage={stage}\npid={Environment.ProcessId}\nstart={sessionStart}\nbeat={DateTime.Now:s}\n" +
            $"beatunix={DateTimeOffset.UtcNow.ToUnixTimeSeconds()}\nswapage={swapAge}\nbuild={BuildId}\n" +
            (endNote != null ? "ended=" + endNote.Replace('\n', ' ') + "\n" : "") + extra;

        /// <summary>metal-guard: key=value lines. Rewritten at each stage, by the heartbeat every 30 s, and when a crash
        /// hook or a quit signal notes how the session is ending.</summary>
        static void WriteGuard(string stage)
        {
            lock (guardLock)
            {
                if (!sessionOpen) return;
                guardStage = stage;
                try
                {
                    long swapAge = (Environment.TickCount64 - Interlocked.Read(ref lastSwapTicks)) / 1000;
                    string tmp = GuardFile + ".tmp";
                    File.WriteAllText(tmp, GuardText(stage, swapAge));
                    File.Move(tmp, GuardFile, overwrite: true);
                }
                catch (Exception e) { Core.Log("Metal: couldn't write the session guard: " + e.Message); }
            }
        }

        static void ClearGuard()
        {
            lock (guardLock)
            {
                guardStage = null;
                try { if (data != null && File.Exists(GuardFile)) File.Delete(GuardFile); } catch { }
            }
        }

        static void Heartbeat()
        {
            while (sessionOpen)
            {
                Thread.Sleep(30000);
                string st = guardStage;
                if (sessionOpen && st != null) WriteGuard(st);
            }
        }

        /// <summary>The session ends through the game's exit path (or the process exits normally): record it, remove the
        /// guard. A crash the game's own reporter caught also leaves this way, so a noted crash wins over "clean": a
        /// crash in rendering code keeps the guard (with the crash noted) for the next start to judge with the history.</summary>
        static void EndSession(string ended, string note)
        {
            lock (guardLock)
            {
                if (!sessionOpen) return;
                if (endNote == null && pendingCrash != null && Environment.TickCount64 - pendingCrashTicks < 10000)
                {
                    var pc = pendingCrash; pendingCrash = null;
                    NoteCrash(pc, "an exception ended the game loop");
                }
                string n = endNote;
                if (n != null)
                {
                    var p = n.Split('|');
                    ended = p[0];
                    note = p.Length > 1 ? string.Join(": ", p.Skip(1)) : note;
                }
                double minutes = DateTime.TryParse(sessionStart, out var t0) ? Math.Round((DateTime.Now - t0).TotalMinutes, 1) : 0;
                string stage = guardStage ?? "?";
                try
                {
                    if (ended == "crash")
                    {
                        File.WriteAllText(GuardFile + ".tmp", GuardText(stage, 0, "recorded=exit path\n"));
                        File.Move(GuardFile + ".tmp", GuardFile, overwrite: true);
                    }
                    else
                    {
                        var st = MetalState.Load(data);
                        AddSession(st, new MetalSession { Start = sessionStart, End = DateTime.Now.ToString("s"), Stage = stage, Ended = ended, Note = note, Minutes = minutes, Pid = Environment.ProcessId });
                        st.Save(data);
                        State = st;
                        if (File.Exists(GuardFile)) File.Delete(GuardFile);
                    }
                }
                catch (Exception e) { Core.Log("Metal: couldn't record the session: " + e.Message); }
                sessionOpen = false;
                guardStage = null;
                Core.Log($"Metal session ended ({ended}{(note != null ? ", " + note : "")}) after {minutes} min, stage {stage}" +
                         (ended == "crash" ? "; judged at the next start" : ""));
            }
        }

        static void AddSession(MetalState st, MetalSession s)
        {
            st.Sessions.Add(s);
            while (st.Sessions.Count > KeptSessions) st.Sessions.RemoveAt(0);
        }

        /// <summary>A crash is on its way out (the game's crash reporter, an unhandled exception): note it in the guard
        /// before anything else runs, so the next start knows even if the exit path never finishes.</summary>
        public static void NoteCrash(Exception e, string how)
        {
            if (!sessionOpen || e == null || (endNote != null && endNote.Contains("crash|"))) return;
            NoteCrashText(InRenderer(e), how, e.GetType().Name + ": " + e.Message);
        }

        static void NoteCrashText(bool renderer, string how, string what)
        {
            if (!sessionOpen || (endNote != null && endNote.Contains("crash|"))) return;
            string msg = what.Replace('|', '/').Replace('\n', ' ');
            if (msg.Length > 200) msg = msg.Substring(0, 200);
            endNote = (renderer ? "crash|" : "game-crash|") + how + "|" + msg;
            Core.Log("Metal: the game is crashing (" + how + (renderer ? ", in rendering code" : ", not in rendering code") + "): " + msg);
            WriteGuard(guardStage ?? "running");
        }


        static Exception pendingCrash;
        static long pendingCrashTicks;

        /// <summary>An exception left a frame (main thread). If the session ends within 10 s, it ended because of it.</summary>
        public static void NotePendingCrash(Exception e)
        {
            pendingCrash = e;
            pendingCrashTicks = Environment.TickCount64;
        }

        /// <summary>Thrown from (or under) the GL bindings, the Metal seam or native code: the renderer's business.</summary>
        internal static bool InRenderer(Exception e)
        {
            for (var x = e; x != null; x = x.InnerException)
            {
                if (x is AccessViolationException || x is SEHException || x is MetalFailure) return true;
                var top = (x.StackTrace ?? "").Split('\n').Select(l => l.Trim()).Where(l => l.StartsWith("at ")).Take(4);
                if (top.Any(l => l.Contains("OpenTK.Graphics.") || l.Contains("MacDisplay.Metal.") || l.Contains("vsm_"))) return true;
            }
            return false;
        }

        // ------------------------------------------------------------------------------- judging the last session

        /// <summary>Tests only (set by reflection): where crash reports are looked for. Null = ~/Library/Logs/DiagnosticReports.</summary>
        internal static string ReportsDirOverride;
        static string ReportsDir => ReportsDirOverride ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Library", "Logs", "DiagnosticReports");

        /// <summary>
        /// The guard of the last session is still there: it did not end through the game's exit path (or it ended with a
        /// crash in rendering code). Works out how it ended, adds it to the history and decides. Returns null to start on
        /// Metal, else the reason it falls back.
        /// </summary>
        static string JudgeLastSession()
        {
            Dictionary<string, string> g;
            try
            {
                g = File.ReadAllLines(GuardFile).Select(l => l.Split('=', 2)).Where(p => p.Length == 2).ToDictionary(p => p[0], p => p[1]);
                if (g.Count == 0) // the guard of builds before this one: one line, the stage first
                    g = new Dictionary<string, string> { ["stage"] = File.ReadAllText(GuardFile).Split(' ')[0].Trim() };
            }
            catch { g = new Dictionary<string, string>(); }
            ClearGuard();
            var s = Classify(g, out string words);
            string verdict = Judge(State, s);
            AddSession(State, s);
            Core.Log($"Metal: the last session did not end cleanly: {words} ({StageWords(s.Stage)}, after {s.Minutes:0.#} min); " +
                     (verdict == null ? (s.Counted ? "counted, " : "not counted, ") + "starting on Metal" : "falling back to Apple's OpenGL"));
            if (verdict != null) Record(verdict); // saves
            else
            {
                // one counted failure keeps Metal on; a crash or a hang is said once (a plain force quit only in the log)
                if (s.Counted && (s.Ended == "crash" || (s.Note ?? "").StartsWith("no frame for")))
                    State.Notice = "Last Metal renderer session: " + What(s) + ". The Metal renderer stays on; if the next session fails too, the game switches to Apple's OpenGL.";
                State.Save(data);
            }
            return verdict;
        }

        /// <summary>
        /// the last session ended through the game's exit path (clean or a quit signal), but macOS wrote a crash
        /// report for that process afterwards: the process crashed while it was quitting. The player's session was over
        /// and saved, so it never counts against Metal; it is written into the session's note and the log, once.
        /// </summary>
        static void NoteCrashAfterCleanEnd()
        {
            try
            {
                var last = State.Sessions.LastOrDefault();
                if (last == null || last.Pid <= 0 || (last.Ended != "clean" && last.Ended != "quit") || (last.Note ?? "").Contains("crashed during exit")) return;
                DateTime.TryParse(last.Start, out var t0);
                string report = FindCrashReport(last.Pid, t0, out string where);
                if (report == null) return;
                // "crashed during exit (Metal)" when the crashed thread is in the renderer,
                // else "(game)". The session was over and saved: never a fallback to Apple's GL. Matched by the process
                // id the session recorded at its end, so a clean exit (no report for that pid) leaves nothing.
                bool ours = where == "in the Metal renderer";
                string what = "crashed during exit (" + (ours ? "Metal" : "game") + ")";
                last.Note = (string.IsNullOrEmpty(last.Note) ? "" : last.Note + "; ") + what + " (" + Path.GetFileName(report) + (where != null ? ", " + where : "") + "), not counted";
                var before = State.Sessions.Count > 1 ? State.Sessions[State.Sessions.Count - 2] : null;
                if (ours && (before?.Note ?? "").Contains("crashed during exit (Metal)"))
                    State.Notice = "The Metal renderer crashed while the game was closing, the last two times. Your game was saved " +
                                   "each time. Please report it, with the crash reports in ~/Library/Logs/DiagnosticReports (Vintagestory-*.ips).";
                State.Save(data);
                Core.Log("Metal: the last session ended normally, then " + what + " (" + Path.GetFileName(report) + (where != null ? ", " + where : "") + "); not counted against Metal");
            }
            catch (Exception e) { Core.Log("Metal: could not check for a crash while quitting: " + e.Message); }
        }

        /// <summary>Turns a guard file into a session record. words: how it ended, for the log.</summary>
        internal static MetalSession Classify(Dictionary<string, string> g, out string words)
        {
            string V(string k) => g.TryGetValue(k, out string v) ? v : null;
            var s = new MetalSession { Start = V("start"), End = V("beat"), Stage = V("stage") ?? "?" };
            DateTime.TryParse(V("start"), out var t0);
            if (DateTime.TryParse(V("beat"), out var t1) && t0 != default) s.Minutes = Math.Round((t1 - t0).TotalMinutes, 1);
            string ended = V("ended");
            if (ended != null)
            {
                var p = ended.Split('|');
                s.Ended = p[0] == "quit" ? "quit" : p[0] == "crash" ? "crash" : p[0] == "game-crash" ? "game-crash" : "unknown";
                s.Note = string.Join(": ", p.Skip(1));
                words = s.Ended == "quit" ? "it was quitting (" + s.Note + ")"
                      : s.Ended == "crash" ? "it crashed in rendering code (" + s.Note + ")"
                      : s.Ended == "game-crash" ? "it crashed outside rendering code (" + s.Note + ")" : "unknown (" + ended + ")";
                return s;
            }
            int.TryParse(V("pid"), out int pid);
            string where = null;
            string report = pid > 0 ? FindCrashReport(pid, t0, out where) : null;
            if (report != null)
            {
                s.Ended = "crash";
                s.Note = "crash report " + Path.GetFileName(report) + (where != null ? ", " + where : "");
                words = "it crashed (" + s.Note + ")";
                return s;
            }
            if (long.TryParse(V("beatunix"), out long beat) && BootTimeUnix() is long boot && boot > beat)
            {
                s.Ended = "machine";
                words = "the Mac restarted or lost power";
                return s;
            }
            s.Ended = "killed";
            bool stuck = long.TryParse(V("swapage"), out long age) && age >= 20;
            s.Note = stuck ? $"no frame for {age} s before it ended" : "no crash report";
            words = stuck ? $"it stopped responding (no frame for {age} s) and was ended" : "it was ended without a crash report (force quit, killed, or a crash macOS did not report)";
            return s;
        }

        /// <summary>
        /// UX (0.11.0), the rule. Null = start on Metal, else the reason it turns itself off. Sets s.Counted.
        /// A failed session: it couldn't start ("failed"), it crashed in rendering code or with a macOS crash report
        /// ("crash"), or it ended without closing normally ("killed": a hang, a force quit, a crash macOS did not report).
        /// Never counted: quitting (any way the game's exit path runs), a crash while quitting, the Mac restarting, a crash
        /// the game's own reporter caught outside rendering code.
        /// Metal turns itself off after two failed sessions in a row (clean sessions break a run; uncounted ends do not),
        /// or three failed sessions among the last ten. One failure alone never turns it off.
        /// </summary>
        internal static string Judge(MetalState st, MetalSession s)
        {
            s.Counted = s.Ended == "crash" || s.Ended == "killed" || s.Ended == "failed";
            return s.Counted ? TurnOffReason(st, s) : null;
        }

        /// <summary>The history with s added says turn off: why, in words for the player; else null.</summary>
        internal static string TurnOffReason(MetalState st, MetalSession s)
        {
            var seq = st.Sessions.Concat(new[] { s }).ToList();
            seq = seq.Skip(Math.Max(0, seq.Count - KeptSessions)).ToList();
            var decisive = seq.Where(x => x.Counted || x.Ended == "clean" || x.Ended == "quit").ToList();
            bool twoInARow = decisive.Count >= 2 && decisive[decisive.Count - 1].Counted && decisive[decisive.Count - 2].Counted;
            int failed = seq.Count(x => x.Counted);
            if (twoInARow) return "the game failed on it two sessions in a row (last time " + What(s) + ")";
            if (failed >= 3) return $"the game failed on it in {failed} of its last {seq.Count} sessions (last time " + What(s) + ")";
            return null;
        }

        /// <summary>How a failed session ended, in a few words.</summary>
        internal static string What(MetalSession s) => s.Ended switch
        {
            "crash" => "it crashed " + StageWords(s.Stage),
            "failed" => "it couldn't start: " + (s.Note ?? "unknown"),
            "killed" when (s.Note ?? "").StartsWith("no frame for") => "it stopped responding " + StageWords(s.Stage),
            "killed" => "it did not close normally " + StageWords(s.Stage),
            _ => "it ended " + StageWords(s.Stage),
        };

        /// <summary>A macOS crash report (.ips) for this process id written after the session started. where: the
        /// library at the top of the crashed thread when it is the renderer or the graphics driver.</summary>
        internal static string FindCrashReport(int pid, DateTime since, out string where)
        {
            where = null;
            try
            {
                var rx = new Regex("\"pid\"\\s*:\\s*" + pid + "\\b");
                foreach (var f in new DirectoryInfo(ReportsDir).EnumerateFiles("Vintagestory*.ips").OrderByDescending(f => f.LastWriteTime).Take(20))
                {
                    if (since != default && f.LastWriteTime < since.AddMinutes(-1)) continue;
                    string text = File.ReadAllText(f.FullName);
                    if (!rx.IsMatch(text)) continue;
                    try
                    {
                        using var doc = JsonDocument.Parse(text.Substring(text.IndexOf('\n') + 1));
                        var r = doc.RootElement;
                        var imgs = r.GetProperty("usedImages");
                        var frames = r.GetProperty("threads")[r.GetProperty("faultingThread").GetInt32()].GetProperty("frames");
                        foreach (var fr in frames.EnumerateArray().Take(6))
                        {
                            if (!fr.TryGetProperty("imageIndex", out var ii)) continue;
                            string name = imgs[ii.GetInt32()].TryGetProperty("name", out var n) ? n.GetString() : null;
                            if (name == null) continue;
                            if (name.StartsWith("libvsmetal")) { where = "in the Metal renderer"; break; }
                            if (name.StartsWith("AGX") || name == "Metal" || name.StartsWith("IOGPU") || name == "libGL.dylib" || name.StartsWith("GLEngine"))
                            { where = "in the graphics driver (" + name + ")"; break; }
                        }
                    }
                    catch { }
                    return f.FullName;
                }
            }
            catch { }
            return null;
        }

        static unsafe long? BootTimeUnix()
        {
            try
            {
                long* tv = stackalloc long[2];
                nint len = 16;
                if (sysctlbyname("kern.boottime", tv, ref len, IntPtr.Zero, 0) == 0) return tv[0];
            }
            catch { }
            return null;
        }

        // ------------------------------------------------------------------------------------------ while running

        /// <summary>After every swap of the main window (main thread). Cheap unless the start is still guarded.</summary>
        public static void OnMainSwap(long swaps)
        {
            Interlocked.Exchange(ref lastSwapTicks, Environment.TickCount64);
            if (termRequested && !exiting) { exiting = true; ExitThroughGame("quit signal"); return; }
#if DEBUG_AIDS
            if (swaps == 30) { Inject("crash"); Inject("abort"); Inject("hang"); }
            if (worldSwap0 >= 0 && swaps - worldSwap0 == GuardFramesInWorld + 300) { Inject("latecrash"); Inject("lateabort"); Inject("latesegv"); Inject("lateexception"); Inject("latehang"); }
#endif
            string g = guardStage;
            if (g == null || g == "running") return;
            if (swaps == 1 && g == "starting") WriteGuard("window");
            if (swaps == 120 && g == "window") WriteGuard("menu");
            if (swaps == 300 || swaps == 1200) CheckPresenting(swaps);
            if (worldLoaded && worldSwap0 < 0) worldSwap0 = swaps;
            if (worldSwap0 >= 0 && swaps - worldSwap0 >= GuardFramesInWorld)
            {
                Native.vsm_get_stats(out Native.VsmStats st);
                Core.Log($"Metal renderer running: {GuardFramesInWorld} frames in a world, {st.Presented} presented, {st.NilDrawables} nil drawables, {st.UnimplementedCalls} unimplemented calls; start guard passed, session guard kept until the game exits");
                WriteGuard("running");
            }
        }

        /// <summary>A black window: frames are swapped but none reaches the screen although the window is visible.</summary>
        static void CheckPresenting(long swaps)
        {
            Native.vsm_get_stats(out Native.VsmStats st);
#if DEBUG_AIDS
            if (Environment.GetEnvironmentVariable("MACESS_METAL_FAIL") == "black") st.Presented = 0;
#endif
            ulong shown = st.Presented, hidden = st.OccludedSkips;
            if (shown == 0 && hidden < (ulong)swaps / 2)
                Failed($"nothing reached the screen in the first {swaps} frames on Metal ({st.NilDrawables} drawables missing)", null, relaunch: true);
        }

        public static void OnWorldLoaded()
        {
            if (Active && Guarding) { WriteGuard("world"); worldLoaded = true; }
            if (State.Failed && !State.Announced)
            {
                World.Chat("Metal renderer turned off " + ShortReason(State.FailReason) + "; using Apple's OpenGL. " +
                           "<a href=\"macessentials://metal-retry\">Try the Metal renderer again</a>");
                State.Announced = true;
                State.Save(data ?? Core.DataPath);
            }
            else if (State.Notice != null)
            {
                World.Chat(State.Notice);
                State.Notice = null;
                State.Save(data ?? Core.DataPath);
            }
        }

        /// <summary>The game's WindowExit (its quit, its own SIGTERM/SIGINT handler, its crash reporter): it ends with
        /// Environment.Exit, so the session is recorded here, before the window or the backend goes.</summary>
        public static void OnGameExit(string reason)
        {
            if (!sessionOpen) return;
            if (endNote == null && reason != null && (reason.Contains("SIGTERM") || reason.Contains("SIGINT"))) endNote = "quit|" + reason;
            if (endNote == null && reason != null && reason.Contains("crash", StringComparison.OrdinalIgnoreCase)) NoteCrashFromLog();
            EndSession("clean", reason);
        }

        /// <summary>The game's crash reporter writes Logs/client-crash.log and then calls WindowExit("Game crashed"): the
        /// exception and its stack are read from there (newest entry).</summary>
        static void NoteCrashFromLog()
        {
            string text = null;
            try
            {
                string f = Path.Combine(Vintagestory.API.Config.GamePaths.Logs, "client-crash.log");
                if (File.Exists(f) && (DateTime.Now - File.GetLastWriteTime(f)).TotalSeconds < 120) text = File.ReadAllText(f);
            }
            catch { }
            if (text == null) { endNote = "game-crash|the game's crash reporter|no crash log found"; WriteGuard(guardStage ?? "running"); return; }
            // the newest exception: the last "Type: message" line followed by "   at" lines
            var lines = text.Replace("\r", "").Split('\n');
            int first = -1;
            for (int i = lines.Length - 2; i >= 0; i--)
                if (!lines[i].StartsWith(" ") && lines[i].Contains("Exception") && lines[i + 1].TrimStart().StartsWith("at ")) { first = i; break; }
            string head = first >= 0 ? lines[first].Trim() : "unknown exception";
            var top = first >= 0 ? lines.Skip(first + 1).TakeWhile(l => l.TrimStart().StartsWith("at ")).Take(4).ToList() : new List<string>();
            bool renderer = head.StartsWith("System.AccessViolationException") || head.StartsWith("System.Runtime.InteropServices.SEHException") ||
                            head.Contains("MacDisplay.Metal.MetalFailure") ||
                            top.Any(l => l.Contains("OpenTK.Graphics.") || l.Contains("MacDisplay.Metal.") || l.Contains("vsm_"));
            NoteCrashText(renderer, "the game's crash reporter", head);
        }

        /// <summary>The game's exit path (the last window closed): a clean end unless a crash or a quit signal was noted first.</summary>
        public static void OnCleanExit() => EndSession("clean", null);

        /// <summary>Core.RefreshScale's decision (Retina on or off), for framebuffer 0.</summary>
        public static void OnScale(bool hiDpi)
        {
            if (Active) Seam.SetBackingScale(hiDpi);
        }

        // -------------------------------------------------------------------------------------- failure, fallback

        static void Record(string reason)
        {
            State.Failed = true;
            State.FailReason = reason;
            State.FailedAt = DateTime.Now.ToString("s");
            State.FailedBuild = BuildId;
            State.Announced = false;
            State.Notice = null;
            State.GlOnce = false;
            State.Save(data);
            Core.Log("Metal renderer turned off automatically: " + reason);
        }

        /// <summary>
        /// a start on Metal failed. It is one failed session in the history (see Judge); only two in a row,
        /// or three in ten, turn Metal off. relaunch=false: before the window exists, Apple's GL takes over in this
        /// process and this session says so once in chat. relaunch=true: the window exists without a GL context, so this
        /// process can't go on: the game does NOT restart itself (lost launch arguments, a launcher waiting for it, two
        /// copies); it asks the player to start it again, and that next start uses Apple's GL for one session.
        /// </summary>
        public static void Failed(string reason, Exception e, bool relaunch)
        {
            Active = false;
            NotActiveBecause = reason;
            if (e != null && !(e is MetalFailure)) Core.Log("Metal: " + e);
            var s = new MetalSession { Start = sessionStart, End = DateTime.Now.ToString("s"), Stage = guardStage ?? "starting", Ended = "failed",
                                       Counted = true, Note = reason, Pid = Environment.ProcessId };
            sessionOpen = false;
            string off = TurnOffReason(State, s);
            AddSession(State, s);
            Core.Log("Metal renderer couldn't start: " + reason + (off != null ? "; turning it off" : relaunch ? "; the next start uses Apple's OpenGL once" : "; using Apple's OpenGL for this session"));
            if (off != null) Record(off); // saves
            else
            {
                if (relaunch) { State.GlOnce = true; State.GlOnceReason = reason; State.Notice = null; }
                else State.Notice = "The Metal renderer couldn't start, so this session uses Apple's OpenGL. It will be tried again at the next start.";
                State.Save(data);
            }
            ClearGuard();
            if (!relaunch) return;
            try { Seam.Shutdown("falling back"); } catch { }
            TellPlayerToRestart(reason, off != null);
            Environment.Exit(0);
        }

        /// <summary>Null when restarting the game with `open -n -a` gives the player what they had: the game is its own
        /// app bundle, macOS started it (parent launchd: Finder, the Dock, Spotlight, `open`), and no launcher is waiting
        /// for it to quit (a launcher using `open -W`, such as a sync script, would take the first quit as the end of
        /// the game). Else why not.</summary>
        internal static string RestartBlocker()
        {
            if (Environment.GetEnvironmentVariable("MACESS_METAL_NO_RESTART") is string nr && nr != "" && nr != "0") return "MACESS_METAL_NO_RESTART is set";
            string bundle = AppContext.BaseDirectory.TrimEnd('/');
            if (!bundle.EndsWith(".app", StringComparison.OrdinalIgnoreCase) || !File.Exists(Path.Combine(bundle, "Info.plist")))
                return "the game was not started from its app bundle (" + bundle + ")";
            int ppid = getppid();
            if (ppid != 1) return "the game was started by another program (" + ProcessName(ppid) + ", pid " + ppid + "), not by macOS";
            string waiter = WaitingLauncher(bundle);
            if (waiter != null) return "a launcher is waiting for the game to quit (" + waiter + ")";
            return null;
        }

        static string ProcessName(int pid)
        {
            try { return Process.GetProcessById(pid).ProcessName; } catch { return "?"; }
        }

        /// <summary>An `open -W` (or `--wait-apps`) process naming this app, e.g. a launcher script's `open -W -a "Vintage Story"`.</summary>
        internal static string WaitingLauncher(string bundle)
        {
            try
            {
                string name = Path.GetFileNameWithoutExtension(bundle);
                var psi = new ProcessStartInfo("/bin/ps", "-axww -o pid=,command=") { RedirectStandardOutput = true, UseShellExecute = false };
                using var p = Process.Start(psi);
                string all = p.StandardOutput.ReadToEnd();
                p.WaitForExit(3000);
                return WaiterIn(all, name);
            }
            catch (Exception e) { return "could not check: " + e.Message; } // can't tell: don't restart
        }

        internal static string WaiterIn(string psOutput, string appName)
        {
            foreach (string line in psOutput.Split('\n'))
            {
                string l = line.Trim();
                int sp = l.IndexOf(' ');
                if (sp < 0) continue;
                string cmd = l.Substring(sp + 1).Trim();
                if (!(cmd.StartsWith("/usr/bin/open ") || cmd.StartsWith("open "))) continue;
                if (!(Regex.IsMatch(cmd, @"\s-[a-zA-Z]*W") || cmd.Contains("--wait-apps"))) continue;
                if (cmd.Contains(appName) || cmd.Contains("at.vintagestory")) return cmd.Length > 120 ? cmd.Substring(0, 120) : cmd;
            }
            return null;
        }

        /// <summary>A macOS alert from a separate process (it outlives this one): the game is closing, start it again.</summary>
        static void TellPlayerToRestart(string reason, bool turnedOff)
        {
            string title = "Vintage Story has to be started again";
            string msg = "The Metal renderer couldn't start (" + reason + "). Start the game again the way you usually do: " +
                         (turnedOff ? "it will use Apple's OpenGL. The Metal renderer failed twice and is off for now; Ctrl+F9 (Performance tab) has Try again."
                                    : "it will use Apple's OpenGL this once, and try Metal again the time after.");
            string E(string s) => s.Replace("\\", "\\\\").Replace("\"", "\\\"");
            string script = $"display alert \"{E(title)}\" message \"{E(msg)}\" giving up after 600";
            if (Environment.GetEnvironmentVariable("MACESS_METAL_NO_ALERT") is string na && na != "" && na != "0")
            {
                Core.Log("Metal: alert not shown (MACESS_METAL_NO_ALERT): " + script);
                return;
            }
            try
            {
                var psi = new ProcessStartInfo("/usr/bin/osascript") { UseShellExecute = false };
                psi.ArgumentList.Add("-e");
                psi.ArgumentList.Add(script);
                Process.Start(psi);
                Core.Log("Metal: asked the player to start the game again");
            }
            catch (Exception e) { Core.Log("Metal: couldn't show the restart alert: " + e.Message); }
        }

        // ---------------------------------------------------------------------------------------- quit signals

        /// <summary>
        /// SIGTERM (logout, `kill`, a script's watchdog), SIGINT (Ctrl-C in a terminal), SIGHUP (the terminal closed):
        /// instead of dying mid-frame with GPU work in flight, leave through the game's own exit path at the next frame,
        /// which closes the window and shuts the backend down. The session counts as a quit, never as a crash. If no
        /// frame comes within 10 s, the process ends anyway (the guard says it was quitting).
        /// </summary>
        static void OnQuitSignal(PosixSignalContext ctx)
        {
            if (!Active || exiting) return;
            ctx.Cancel = true;
            if (endNote == null) endNote = "quit|" + ctx.Signal;
            string st = guardStage;
            if (st != null) WriteGuard(st);
            if (QuitSignal.Handles) return; // QuitSignal leaves through WindowExit at the next frame (both renderers)
            termRequested = true;
            new Thread(() => { Thread.Sleep(10000); EndSession("quit", ctx.Signal + ", no frame within 10 s"); Environment.Exit(143); }) { IsBackground = true }.Start();
        }

        static void ExitThroughGame(string why)
        {
            try
            {
                Core.Log("Metal: " + why + ", leaving through the game's exit path");
                var plat = Vintagestory.Client.ScreenManager.Platform;
                var m = plat.GetType().GetMethods(BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic).First(x => x.Name == "WindowExit");
                var args = m.GetParameters().Select(p => p.ParameterType == typeof(string) ? (object)why : p.ParameterType.IsEnum ? Enum.ToObject(p.ParameterType, 0) : p.DefaultValue).ToArray();
                m.Invoke(plat, args);
            }
            catch (Exception e)
            {
                Core.Log("Metal: game exit path failed (" + e.Message + "); shutting down directly");
                Seam.Shutdown(why);
                Environment.Exit(143);
            }
        }

        // ------------------------------------------------------------------------------------------- test aids

        /// <summary>Debug builds only: MACESS_METAL_FAIL=&lt;stage&gt; makes that stage fail, to test each fallback.</summary>
        public static void Inject(string stage)
        {
#if DEBUG_AIDS
            if (Environment.GetEnvironmentVariable("MACESS_METAL_FAIL") != stage) return;
            Core.Log("Metal: test failure injected at " + stage);
            if (stage == "crash" || stage == "latecrash") _exit(134);       // dies at once, like a kill (no handlers, no crash report)
            if (stage == "abort" || stage == "lateabort") abort();          // SIGABRT (the .NET runtime ends the process; no macOS report seen)
            if (stage == "latesegv") strlen(IntPtr.Zero);                     // SIGSEGV in native code, like a driver crash: macOS writes a crash report
            if (stage == "hang" || stage == "latehang")                     // stops responding, then is killed
            {
                lock (guardLock) { lastSwapTicks = Environment.TickCount64 - 30000; }
                WriteGuard(guardStage ?? "running"); Thread.Sleep(2000); _exit(137);
            }
            if (stage == "lateexception") throw new AccessViolationException("test: renderer exception late in the session");
            if (stage == "dylib") throw new DllNotFoundException("test: dylib not loadable");
            throw new MetalFailure("test failure at " + stage);
#endif
        }

        // ----------------------------------------------------------------------------------------- for the dialog

        /// <summary>The top status line's renderer part: "Renderer: Metal" or "Renderer: Apple's OpenGL".</summary>
        public static string StatusLine() => "Renderer: " + (Active ? "Metal (experimental)" : "Apple's OpenGL");

        static string When(string iso) => DateTime.TryParse(iso, out var t) ? t.ToString("d MMM HH:mm", System.Globalization.CultureInfo.InvariantCulture) : "an earlier start";

        /// <summary>The Metal row's one plain status line.</summary>
        public static string SwitchStatus()
        {
            string un = Unavailable();
            if (un != null) return "Not available on this Mac (" + un + ").";
            if (Active) return State.Enabled ? "Active now." : "Active now; Apple's OpenGL from the next start.";
            if (!State.Enabled) return "Off.";
            if (State.Failed) return "Using Apple's OpenGL. The Metal renderer turned itself off on " + When(State.FailedAt) + " " + ShortReason(State.FailReason) + ". Try again (or the switch) uses it from the next start.";
            if (!Installer.IsInstalled) return "Needs the boot layer: press Install boot layer on the General tab, then restart the game.";
            if (!BootRan || NotActiveBecause == null || NotActiveBecause == "the switch is off") return "Will be active after you restart the game.";
            return "Not active this session: " + NotActiveBecause + ".";
        }

        /// <summary>The switch was flipped in the dialog. Applies at the next start; the player's choice clears any
        /// automatic state (an automatic turn-off, a pending one-session OpenGL start, the failure history).</summary>
        public static void SetEnabled(bool on)
        {
            if (Unavailable() != null) return;
            string d = data ?? Core.DataPath;
            State = MetalState.Load(d);
            State.Enabled = on;
            ClearAutomatic();
            State.Save(d);
            Core.Log("Metal renderer switch " + (on ? "on" : "off") + " (applies at the next start)");
        }

        static void ClearAutomatic()
        {
            State.Failed = false; State.FailReason = null; State.FailedAt = null; State.Announced = false;
            State.GlOnce = false; State.GlOnceReason = null; State.Notice = null;
            State.Sessions.Clear();
        }

        /// <summary>"Try again" after an automatic turn-off (dialog button, chat link): on again from the next start.</summary>
        public static string TryAgain()
        {
            if (Unavailable() != null) return "The Metal renderer is not available on this Mac.";
            string d = data ?? Core.DataPath;
            State = MetalState.Load(d);
            State.Enabled = true;
            ClearAutomatic();
            State.Save(d);
            Core.Log("Metal renderer: try again (the player); from the next start");
            return "The Metal renderer will be tried again the next time you start the game.";
        }

        /// <summary>The switch shows the player's choice (an automatic turn-off is shown in the status line, with Try again).</summary>
        public static bool SwitchOn => Unavailable() == null && State.Enabled && !State.Failed; // shows what is true: off once it turned itself off

        /// <summary>"after two failed sessions in a row" / "after failing in 3 of its last 10 sessions", from a TurnOffReason.</summary>
        internal static string ShortReason(string reason)
        {
            if (string.IsNullOrEmpty(reason)) return "after failed sessions";
            if (reason.Contains("two sessions in a row")) return "after two failed sessions in a row";
            var m = System.Text.RegularExpressions.Regex.Match(reason, @"in (\d+) of its last (\d+) sessions");
            return m.Success ? $"after failing in {m.Groups[1].Value} of its last {m.Groups[2].Value} sessions" : "after failed sessions";
        }
        public static bool AutoOff => Unavailable() == null && State.Enabled && State.Failed;
    }
}
