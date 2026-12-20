using System;
using System.Collections.Generic;
using HarmonyLib;
using OpenTK.Windowing.Common.Input;
using Vintagestory.Client.NoObf;

namespace MacDisplay
{
    /// <summary>
    /// Vanilla bug, every platform: UseMouseCursor looks the name up in preLoadedCursors with the indexer. A name
    /// that isn't there (some mods and GUI elements ask for cursors that were never loaded) throws
    /// KeyNotFoundException, the catch falls back to the default cursor, CurrentMouseCursor is never updated, and
    /// the next frame throws again. Measured 2026-12-20: about 1% of the render thread in normal play.
    /// This gives the same result (the default cursor) without the exception, and logs each missing name once.
    /// </summary>
    public static class CursorFix
    {
        static AccessTools.FieldRef<ClientPlatformWindows, Dictionary<string, MouseCursor>> cursorsRef;
        static AccessTools.FieldRef<ClientPlatformWindows, GameWindowNative> windowRef;
        static string missingNow;
        static readonly HashSet<string> logged = new HashSet<string>();

        public static void Apply(Harmony h)
        {
            try
            {
                cursorsRef = AccessTools.FieldRefAccess<ClientPlatformWindows, Dictionary<string, MouseCursor>>("preLoadedCursors");
                windowRef = AccessTools.FieldRefAccess<ClientPlatformWindows, GameWindowNative>("window");
                h.Patch(AccessTools.Method(typeof(ClientPlatformWindows), "UseMouseCursor"),
                    prefix: new HarmonyMethod(typeof(CursorFix), nameof(Prefix)));
            }
            catch (Exception e) { Core.Log("Cursor fix not applied: " + e.Message); }
        }

        static bool Prefix(ClientPlatformWindows __instance, string cursorCode, bool forceUpdate)
        {
            try
            {
                if (cursorCode == null) return true;
                var cursors = cursorsRef(__instance);
                if (cursors == null || cursors.ContainsKey(cursorCode)) { missingNow = null; return true; }
                if (cursorCode == missingNow && !forceUpdate) return false; // already on the default cursor
                missingNow = cursorCode;
                windowRef(__instance).Cursor = MouseCursor.Default; // what vanilla's catch does
                if (logged.Add(cursorCode)) Core.Log($"Mouse cursor '{cursorCode}' was never loaded; using the default cursor (vanilla threw an exception every frame here)");
                return false;
            }
            catch { return true; }
        }
    }
}
