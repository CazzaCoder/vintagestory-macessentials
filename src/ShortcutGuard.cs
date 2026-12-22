using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using HarmonyLib;
using Vintagestory.API.Client;
using Vintagestory.Client;

namespace MacDisplay
{
    /// <summary>
    /// macOS system shortcuts that clash with the game's keys, turned off while the game window has focus.
    ///
    /// WindowServer acts on system shortcuts before the game sees the key: with sprint on Ctrl and jump on Space,
    /// Ctrl+Space is "Select the previous input source", so a sprint-jump never jumps. F11 is "Show Desktop", which
    /// the game also uses for fullscreen. A shortcut counts as clashing when its key is bound in the game and each of
    /// its modifiers is either bound on its own (sprint on Ctrl, sneak on Shift) or part of a game binding with that
    /// very key. Shortcuts that use Cmd never clash with the default keys.
    ///
    /// SkyLight's SLSSetSymbolicHotKeyEnabled changes only WindowServer's running state: nothing is written to the
    /// user's preferences, and logging out puts everything back. Shortcuts come back when the game loses focus or
    /// quits. If the game crashes, they are turned back on at the next start: the list is in shortcuts-off.txt in the
    /// data folder, and in a file per process in the user's temporary folder, so that a start with any data folder finds it.
    /// Only shortcuts that were on are turned off, so the user's own choices are never changed.
    /// </summary>
    public static class ShortcutGuard
    {
        const string SkyLight = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight";
        [DllImport(SkyLight)] static extern int SLSGetSymbolicHotKeyValue(int hotKey, out ushort keyEquivalent, out ushort virtualKeyCode, out uint modifiers);
        [DllImport(SkyLight)] [return: MarshalAs(UnmanagedType.I1)] static extern bool SLSIsSymbolicHotKeyEnabled(int hotKey);
        [DllImport(SkyLight)] static extern int SLSSetSymbolicHotKeyEnabled(int hotKey, [MarshalAs(UnmanagedType.I1)] bool enabled);

        const int MaxHotKeyId = 400;
        const uint Shift = 0x20000, Control = 0x40000, Option = 0x80000, Command = 0x100000;
        const uint Modifiers = Shift | Control | Option | Command;
        const uint Fn = 0x800000; // the Globe/Fn key, but also set by itself on F-keys, arrows and the keys above them

        static readonly HashSet<int> turnedOff = new HashSet<int>();
        static string lastSignature;
        static bool focused = true, announced, broken, exiting;
        public static string Summary = "not started";

        const string SharedPrefix = "macessentials-shortcuts-off-";
        static string SharedFile => Path.Combine(Path.GetTempPath(), SharedPrefix + Environment.ProcessId + ".txt");
        static string StateFile => Path.Combine(Settings.Dir(Core.DataPath), "shortcuts-off.txt");

        public static void Apply(Harmony h)
        {
            try
            {
                RestoreAfterCrash();
                h.Patch(AccessTools.Method(typeof(ScreenManager), "onFocusChanged"),
                    postfix: new HarmonyMethod(typeof(ShortcutGuard), nameof(FocusPostfix)));
                // The game's quit path (Quit button, Cmd-Q, SIGTERM) ends the process without running ProcessExit
                // handlers, so put the shortcuts back as it starts. ProcessExit stays as a second chance.
                h.Patch(AccessTools.Method(typeof(Vintagestory.Client.NoObf.ClientPlatformWindows), "WindowExit"),
                    prefix: new HarmonyMethod(typeof(ShortcutGuard), nameof(ExitPrefix)));
                AppDomain.CurrentDomain.ProcessExit += (_, __) => RestoreAll();
                focused = ScreenManager.Platform?.IsFocused ?? true;
                Core.Log("Shortcut guard on: macOS shortcuts that clash with game keys are off while the game has focus");
            }
            catch (Exception e)
            {
                broken = true;
                Core.Log("Shortcut guard not applied: " + e.Message);
            }
        }

        static void FocusPostfix(bool focus)
        {
            focused = focus;
            Refresh(force: true);
        }

        static void ExitPrefix()
        {
            exiting = true;
            RestoreAll();
        }

        /// <summary>Brings the turned-off set in line with the setting, the focus and the current keybinds.</summary>
        public static void Refresh(bool force = false)
        {
            if (broken) return;
            try
            {
                var platform = ScreenManager.Platform;
                if (platform != null) focused = platform.IsFocused; // the focus event alone can be missed
                if (exiting || !Core.S.BlockMacShortcuts || !focused || platform?.IsShuttingDown == true)
                {
                    RestoreAll(); lastSignature = null; return;
                }
                var keys = ScreenManager.hotkeyManager?.HotKeys;
                if (keys == null) return;
                var mappings = keys.Values.Select(k => k.CurrentMapping).Where(m => m != null).ToList();
                string sig = string.Join("|", mappings.Select(m => $"{m.KeyCode},{m.SecondKeyCode},{m.Ctrl},{m.Alt},{m.Shift}"));
                if (!force && sig == lastSignature) return;
                lastSignature = sig;

                var want = Clashing(mappings);
                foreach (int id in turnedOff.Where(id => !want.ContainsKey(id)).ToList())
                {
                    SLSSetSymbolicHotKeyEnabled(id, true);
                    turnedOff.Remove(id);
                }
                foreach (var kv in want)
                {
                    if (turnedOff.Contains(kv.Key) || !SLSIsSymbolicHotKeyEnabled(kv.Key)) continue; // off already, or the user's choice
                    turnedOff.Add(kv.Key);
                    SaveState(); // before turning it off, so a crash can't lose it
                    SLSSetSymbolicHotKeyEnabled(kv.Key, false);
                }
                SaveState();
                string now = turnedOff.Count == 0 ? "none clash with your keys"
                    : string.Join(", ", turnedOff.OrderBy(i => i).Select(i => want.TryGetValue(i, out var d) ? d : "#" + i));
                if (now != Summary) Core.Log("macOS shortcuts off while the game has focus: " + now);
                Summary = now;
            }
            catch (Exception e)
            {
                broken = true;
                Core.Log("Shortcut guard failed, putting shortcuts back: " + e.Message);
                RestoreAll();
            }
        }

        /// <summary>Called once in a world: says in chat which shortcuts are off, so it is never a surprise.</summary>
        public static void Announce()
        {
            Refresh(force: true);
            if (announced || turnedOff.Count == 0) return;
            announced = true;
            World.Chat("While the game has focus, these macOS shortcuts are off so the game gets the keys: " + Summary +
                       ". Switch to another app and they work again. Turn this off in Ctrl+F9 (Accessibility tab).");
        }

        public static void RestoreAll()
        {
            try
            {
                foreach (int id in turnedOff) SLSSetSymbolicHotKeyEnabled(id, true);
                if (turnedOff.Count > 0) Core.Log("macOS shortcuts back on");
                turnedOff.Clear();
                Summary = "none off right now";
                if (Core.DataPath != null && File.Exists(StateFile)) File.Delete(StateFile);
                File.Delete(SharedFile); // no error when there is none
            }
            catch (Exception e) { Core.Log("Couldn't put macOS shortcuts back: " + e.Message); }
        }

        static void RestoreAfterCrash()
        {
            var files = new List<string>();
            if (Core.DataPath != null && File.Exists(StateFile)) files.Add(StateFile);
            try { files.AddRange(LeftByEndedGames(Path.GetTempPath(), GameIsRunning)); }
            catch (Exception e) { Core.Log("Shortcut guard: couldn't look for shortcuts left off by another game: " + e.Message); }
            var ids = new HashSet<int>();
            foreach (string f in files)
            {
                foreach (int id in ReadIds(f)) { SLSSetSymbolicHotKeyEnabled(id, true); ids.Add(id); }
                File.Delete(f);
            }
            if (ids.Count > 0) Core.Log($"Turned {ids.Count} macOS shortcuts back on that a previous run left off");
        }

        /// <summary>The per-process lists in this folder whose game has ended (or whose process number is now this game's).</summary>
        public static List<string> LeftByEndedGames(string dir, Func<int, bool> running) =>
            Directory.GetFiles(dir, SharedPrefix + "*.txt").Where(f =>
                int.TryParse(Path.GetFileNameWithoutExtension(f).Substring(SharedPrefix.Length), out int pid)
                && (pid == Environment.ProcessId || !running(pid))).ToList();

        static bool GameIsRunning(int pid)
        {
            try { using (var p = System.Diagnostics.Process.GetProcessById(pid)) return p.ProcessName.StartsWith("Vintagestory"); }
            catch (ArgumentException) { return false; } // no such process
        }

        static List<int> ReadIds(string file) =>
            File.ReadAllLines(file).Select(l => int.TryParse(l.Trim(), out int i) ? i : -1).Where(i => i >= 0 && i <= MaxHotKeyId).ToList();

        static void SaveState()
        {
            var lines = turnedOff.Select(i => i.ToString()).ToArray();
            if (lines.Length == 0) File.Delete(SharedFile); else File.WriteAllLines(SharedFile, lines);
            if (Core.DataPath == null) return;
            if (lines.Length == 0) { if (File.Exists(StateFile)) File.Delete(StateFile); return; }
            Directory.CreateDirectory(Path.GetDirectoryName(StateFile));
            File.WriteAllLines(StateFile, lines);
        }

        // ------------------------------------------------------------ which shortcuts clash

        /// <summary>Enabled-or-not system shortcuts that clash with these game bindings, with a description of each.</summary>
        static Dictionary<int, string> Clashing(List<KeyCombination> mappings)
        {
            var boundKeys = new HashSet<ushort>();
            var combos = new HashSet<(ushort, uint)>();
            uint soloMods = 0;
            foreach (var m in mappings)
            {
                uint solo = ModifierOf(m.KeyCode);
                if (solo != 0 && m.SecondKeyCode == null) { soloMods |= solo; continue; }
                foreach (int code in new[] { m.KeyCode, m.SecondKeyCode ?? -1 })
                {
                    if (!MacKey.TryGetValue(code, out ushort vk)) continue;
                    boundKeys.Add(vk);
                    combos.Add((vk, (m.Ctrl ? Control : 0) | (m.Alt ? Option : 0) | (m.Shift ? Shift : 0)));
                }
            }

            var result = new Dictionary<int, string>();
            for (int id = 0; id <= MaxHotKeyId; id++)
            {
                if (SLSGetSymbolicHotKeyValue(id, out _, out ushort vk, out uint mods) != 0 || vk == 0xFFFF) continue;
                if ((mods & Fn) != 0 && !FnByItself(vk)) continue; // Globe+letter: the game can't bind Globe
                mods &= Modifiers;
                if (!boundKeys.Contains(vk)) continue;
                bool clash = (mods & ~soloMods) == 0 || combos.Contains((vk, mods));
                if (clash) result[id] = Describe(id, vk, mods);
            }
            return result;
        }

        /// <summary>Keys that macOS always reports with the Fn flag: F1-F20, arrows, Home/End/Page/Forward Delete/Help.</summary>
        static bool FnByItself(ushort vk) =>
            (vk >= 96 && vk <= 126 && vk != 102 && vk != 104 && vk != 108 && vk != 110 && vk != 112) || vk == 64 || vk == 79 || vk == 80 || vk == 90;

        static uint ModifierOf(int glKey)
        {
            switch ((GlKeys)glKey)
            {
                case GlKeys.ShiftLeft: case GlKeys.ShiftRight: return Shift;
                case GlKeys.ControlLeft: case GlKeys.ControlRight: return Control;
                case GlKeys.AltLeft: case GlKeys.AltRight: return Option;
                case GlKeys.WinLeft: case GlKeys.WinRight: return Command;
                default: return 0;
            }
        }

        static string Describe(int id, ushort vk, uint mods)
        {
            var sb = new StringBuilder();
            if ((mods & Control) != 0) sb.Append("Ctrl+");
            if ((mods & Option) != 0) sb.Append("Option+");
            if ((mods & Shift) != 0) sb.Append("Shift+");
            if ((mods & Command) != 0) sb.Append("Cmd+");
            sb.Append(KeyName.TryGetValue(vk, out string n) ? n : "key " + vk);
            if (Names.TryGetValue(id, out string what)) sb.Append(" (").Append(what).Append(')');
            return sb.ToString();
        }

        static readonly Dictionary<int, string> Names = new Dictionary<int, string>
        {
            [7] = "focus menu bar", [8] = "focus Dock", [9] = "focus active window", [10] = "focus window toolbar",
            [11] = "focus floating window", [12] = "keyboard navigation", [13] = "change Tab focus", [27] = "next window",
            [32] = "Mission Control", [33] = "App windows", [36] = "Show Desktop", [37] = "Show Desktop",
            [57] = "focus status menus", [60] = "previous input source", [61] = "next input source",
            [64] = "Spotlight", [65] = "Finder search", [79] = "space left", [80] = "space left",
            [81] = "space right", [82] = "space right",
        };

        /// <summary>Game key (GlKeys) → macOS virtual key code (US layout positions, as GLFW reports them).</summary>
        // KeyName first: static fields start in this order, and BuildMacKeys fills both
        static readonly Dictionary<ushort, string> KeyName = new Dictionary<ushort, string>();
        static readonly Dictionary<int, ushort> MacKey = BuildMacKeys();

        static Dictionary<int, ushort> BuildMacKeys()
        {
            var d = new Dictionary<int, ushort>();
            void K(GlKeys k, ushort vk, string name = null) { d[(int)k] = vk; KeyName[vk] = name ?? k.ToString(); }
            ushort[] letters = { 0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6 }; // A..Z
            for (int i = 0; i < 26; i++) K(GlKeys.A + i, letters[i]);
            ushort[] digits = { 29, 18, 19, 20, 21, 23, 22, 26, 28, 25 }; // 0..9
            for (int i = 0; i < 10; i++) K(GlKeys.Number0 + i, digits[i], i.ToString());
            ushort[] fkeys = { 122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90 }; // F1..F20
            for (int i = 0; i < fkeys.Length; i++) K(GlKeys.F1 + i, fkeys[i]);
            ushort[] pad = { 82, 83, 84, 85, 86, 87, 88, 89, 91, 92 }; // Keypad0..9
            for (int i = 0; i < 10; i++) K(GlKeys.Keypad0 + i, pad[i]);
            K(GlKeys.Space, 49); K(GlKeys.Enter, 36, "Return"); K(GlKeys.Tab, 48); K(GlKeys.Escape, 53, "Esc");
            K(GlKeys.BackSpace, 51, "Delete"); K(GlKeys.Delete, 117, "Forward Delete"); K(GlKeys.Insert, 114, "Help");
            K(GlKeys.Home, 115); K(GlKeys.End, 119); K(GlKeys.PageUp, 116); K(GlKeys.PageDown, 121);
            K(GlKeys.Left, 123); K(GlKeys.Right, 124); K(GlKeys.Down, 125); K(GlKeys.Up, 126);
            K(GlKeys.Tilde, 50, "`"); K(GlKeys.Minus, 27, "-"); K(GlKeys.Plus, 24, "="); K(GlKeys.BracketLeft, 33, "[");
            K(GlKeys.BracketRight, 30, "]"); K(GlKeys.Semicolon, 41, ";"); K(GlKeys.Quote, 39, "'"); K(GlKeys.Comma, 43, ",");
            K(GlKeys.Period, 47, "."); K(GlKeys.Slash, 44, "/"); K(GlKeys.BackSlash, 42, "\\");
            K(GlKeys.KeypadDecimal, 65); K(GlKeys.KeypadMultiply, 67); K(GlKeys.KeypadPlus, 69); K(GlKeys.KeypadDivide, 75);
            K(GlKeys.KeypadEnter, 76); K(GlKeys.KeypadMinus, 78); K(GlKeys.NumLock, 71, "Clear");
            return d;
        }
    }
}
