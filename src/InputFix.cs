using System;
using System.Collections.Generic;
using System.Diagnostics;
using HarmonyLib;
using OpenTK.Mathematics;
using OpenTK.Windowing.Common;
using OpenTK.Windowing.Desktop;
using Vintagestory.API.Client;
using Vintagestory.Client;
using Vintagestory.Client.NoObf;

namespace MacDisplay
{
    /// <summary>
    /// Two macOS input fixes in ClientPlatformWindows.
    ///
    /// Scroll: vanilla clamps each wheel event to ±1 on Mac and truncates it to an int, so every event of 1 or more
    /// is one step and anything smaller is nothing. Smooth-scrolling tools (Vorssaint, Mos, Logi Options+ and the
    /// like) turn one wheel notch into a burst of precise, phase-less scroll events, and two or three of them come out
    /// at 1 or more: the hotbar skips slots. Here such a burst is one step per notch: a step at once when the burst
    /// starts, and more only when the burst carries more than one notch's worth of scrolling. A notch's worth is
    /// learned from the smallest recent bursts. Plain wheel events (not precise) and trackpad gestures (which have a
    /// phase) are left to vanilla.
    ///
    /// Camera jump: when a menu closes the game re-grabs the cursor, and GLFW on macOS can report the warp back to the
    /// window's centre as mouse movement a few frames later, after vanilla's two ignored frames. The camera then
    /// snaps sideways. For a short while after a grab this drops any one-frame movement too big for a hand to make.
    /// </summary>
    public static class InputFix
    {
        const long NSEventTypeScrollWheel = 22;
        const double BurstGapMs = 120;         // a pause this long ends a smooth-scroll burst
        const double SettleMs = 100;           // after a grab, drop all movement this long
        const double GuardMs = 600;            // and after that, drop implausible jumps for this long
        const float JumpFraction = 0.25f;      // "implausible": over a quarter of the window's width in one frame

        static AccessTools.FieldRef<ClientPlatformWindows, List<MouseEventHandler>> handlersRef;
        static AccessTools.FieldRef<ClientPlatformWindows, float> prevWheelRef;
        static AccessTools.FieldRef<ClientPlatformWindows, Vector2> prevPosRef;
        static AccessTools.FieldRef<ClientPlatformWindows, GameWindowNative> windowRef;
        static readonly Stopwatch clock = Stopwatch.StartNew();
        static IntPtr nsApp;

        // smooth-scroll burst state
        static double lastScrollMs = -1e9;
        static int burstSign;
        static float burstTotal;
        static int burstSteps;
        static readonly Queue<float> recentBursts = new Queue<float>();

        // grab state
        static double grabbedAtMs = -1e9;
        public static int ScrollEventsMerged, JumpsDropped;
        static int wheelDebug;

        public static void Apply(Harmony h)
        {
            try
            {
                var t = typeof(ClientPlatformWindows);
                handlersRef = AccessTools.FieldRefAccess<ClientPlatformWindows, List<MouseEventHandler>>("mouseEventHandlers");
                prevWheelRef = AccessTools.FieldRefAccess<ClientPlatformWindows, float>("prevWheelValue");
                prevPosRef = AccessTools.FieldRefAccess<ClientPlatformWindows, Vector2>("previousMousePosition");
                windowRef = AccessTools.FieldRefAccess<ClientPlatformWindows, GameWindowNative>("window");
                nsApp = Objc.Send(Objc.Class("NSApplication"), "sharedApplication");

                h.Patch(AccessTools.Method(t, "Mouse_WheelChanged"), prefix: new HarmonyMethod(typeof(InputFix), nameof(WheelPrefix)));
                h.Patch(AccessTools.PropertySetter(t, "MouseGrabbed"), prefix: new HarmonyMethod(typeof(InputFix), nameof(GrabPrefix)));
                h.Patch(AccessTools.Method(t, "UpdateMousePosition"), prefix: new HarmonyMethod(typeof(InputFix), nameof(UpdateMousePrefix)));
                Core.Log("Input fixes on: one scroll step per wheel notch with smooth-scrolling apps, no camera jump when menus close");
            }
            catch (Exception e)
            {
                Core.Log("Input fixes not applied: " + e.Message);
            }
        }

        // ------------------------------------------------------------ scroll

        static bool WheelPrefix(ClientPlatformWindows __instance, OpenTK.Windowing.Common.MouseWheelEventArgs e)
        {
            if (!Fixes.InputFixes) return true;
            try
            {
                // GLFW calls the scroll callback from inside -[NSView scrollWheel:], so this is the event itself.
                IntPtr ev = Objc.Send(nsApp, "currentEvent");
#if DEBUG_AIDS
                if (wheelDebug++ < 12)
                    Core.Log($"WHEEL dy {e.OffsetY:0.###} ev {(ev != IntPtr.Zero)} type {Objc.Long(ev, "type")} precise {Objc.Bool(ev, "hasPreciseScrollingDeltas")} phase {Objc.Long(ev, "phase")} mom {Objc.Long(ev, "momentumPhase")}");
#endif
                if (ev == IntPtr.Zero || Objc.Long(ev, "type") != NSEventTypeScrollWheel) return true;
                if (!Objc.Bool(ev, "hasPreciseScrollingDeltas")) return true; // a real wheel notch: vanilla is right
                if (Objc.Long(ev, "phase") != 0 || Objc.Long(ev, "momentumPhase") != 0) return true; // trackpad gesture

                float v = e.OffsetY * ClientSettings.MouseWheelSensivity;
                double now = clock.Elapsed.TotalMilliseconds;
                ScrollEventsMerged++;
                if (v == 0) { lastScrollMs = now; return false; }
                int sign = Math.Sign(v);

                if (now - lastScrollMs > BurstGapMs || sign != burstSign)
                {
                    EndBurst();
                    burstSign = sign;
                    burstTotal = 0;
                    burstSteps = 0;
                }
                lastScrollMs = now;
                burstTotal += Math.Abs(v);

                float notch = NotchSize();
                int want = notch > 0 ? Math.Max(1, (int)Math.Round(burstTotal / notch)) : 1;
                for (; burstSteps < want; burstSteps++) Dispatch(__instance, sign);
                return false;
            }
            catch (Exception ex)
            {
                Core.Log("Scroll fix failed, back to vanilla: " + ex.Message);
                Fixes.MarkBroken("input", ex.Message); // this session only; the saved choice is kept
                return true;
            }
        }

        static void EndBurst()
        {
            if (burstSteps == 0 || burstTotal <= 0) return;
            recentBursts.Enqueue(burstTotal);
            while (recentBursts.Count > 8) recentBursts.Dequeue();
        }

        /// <summary>A notch's worth of smooth scrolling: the smallest of the last few bursts (a lone notch is the
        /// smallest burst there is; fast scrolling merges notches into bigger ones). 0 = not known yet.</summary>
        static float NotchSize()
        {
            float min = 0;
            foreach (var b in recentBursts) if (min == 0 || b < min) min = b;
            return min;
        }

        /// <summary>One wheel step, exactly as vanilla's Mouse_WheelChanged sends it.</summary>
        static void Dispatch(ClientPlatformWindows p, int step)
        {
            foreach (var handler in handlersRef(p))
            {
                prevWheelRef(p) += step;
                var args = new Vintagestory.API.Client.MouseWheelEventArgs
                {
                    delta = step,
                    deltaPrecise = step,
                    value = (int)prevWheelRef(p),
                    valuePrecise = prevWheelRef(p)
                };
                handler.OnMouseWheel(args);
            }
        }

        // ------------------------------------------------------------ camera jump after a grab

        static void GrabPrefix(ClientPlatformWindows __instance, bool value)
        {
            try
            {
                if (value && windowRef(__instance)?.CursorState != CursorState.Grabbed)
                    grabbedAtMs = clock.Elapsed.TotalMilliseconds;
            }
            catch { }
        }

        static void UpdateMousePrefix(ClientPlatformWindows __instance)
        {
            if (!Fixes.InputFixes) return;
            try
            {
                double since = clock.Elapsed.TotalMilliseconds - grabbedAtMs;
                if (since > SettleMs + GuardMs) return;
                var w = windowRef(__instance);
                if (w == null || !w.IsFocused || w.CursorState != CursorState.Grabbed) return;
                Vector2 pos = w.MouseState.Position;
                Vector2 d = pos - prevPosRef(__instance);
                if (d == Vector2.Zero) return;
                float limit = Math.Max(200, w.ClientSize.X * JumpFraction);
                bool drop = since <= SettleMs ? d.Length > 0 : d.Length > limit;
                if (!drop) return;
                // Vanilla returns early when the position hasn't changed, so this frame moves nothing.
                prevPosRef(__instance) = pos;
                JumpsDropped++;
                if (d.Length > 20)
                    Core.Log($"Dropped a {d.X:0},{d.Y:0} mouse jump {since:0} ms after the cursor was grabbed");
            }
            catch { }
        }
    }
}
