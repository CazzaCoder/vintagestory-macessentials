#if DEBUG_AIDS
using System;
using System.Collections;
using System.IO;
using System.Linq;
using System.Reflection;
using OpenTK.Graphics.OpenGL;
using Vintagestory.API.Client;
using Vintagestory.API.Common;
using Vintagestory.API.Config;

namespace MacDisplay
{
    /// <summary>
    /// NOTICE test aid (debug builds only, never in the release DLL): finds a link in the chat history the game drew
    /// (the real LinkTextComponent of a real chat line) and triggers it as a mouse-up on it does (Trigger), and captures
    /// the front buffer. Uses only the game's API and GL, so the Rosetta notice's test can use it with the rest of the
    /// mod off. Rosetta runs: MACESS_NOTICE_TEST="step;step;..." with steps capture:label, click:href-part, wait:ms, end.
    /// </summary>
    public static class NoticeTest
    {
        static int n;
        const BindingFlags F = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic;

        /// <summary>Every link in every loaded dialog's rich text (the chat history among them), newest last.</summary>
        public static LinkTextComponent[] Links(ICoreClientAPI api)
        {
            var found = new System.Collections.Generic.List<LinkTextComponent>();
            foreach (var g in api.Gui.LoadedGuis)
            {
                if (g?.Composers == null) continue;
                foreach (var kv in g.Composers)
                    foreach (string field in new[] { "interactiveElements", "staticElements" })
                        if (typeof(GuiComposer).GetField(field, F)?.GetValue(kv.Value) is IDictionary els)
                            foreach (var el in els.Values)
                                if (el is GuiElementRichtext rt && typeof(GuiElementRichtext).GetField("Components", F)?.GetValue(rt) is RichTextComponentBase[] comps)
                                    found.AddRange(comps.OfType<LinkTextComponent>());
            }
            return found.ToArray();
        }

        /// <summary>Triggers the newest chat link whose href contains <paramref name="part"/>; logs what it did.</summary>
        public static bool Click(ICoreClientAPI api, string part)
        {
            var all = Links(api);
            var l = all.LastOrDefault(x => (x.Href ?? "").Contains(part));
            api.Logger.Notification("[MacEssentials] NOTICE TEST links on screen: " + string.Join(" | ", all.Select(x => x.Href).Distinct()));
            if (l == null) { api.Logger.Notification("[MacEssentials] NOTICE TEST no link containing " + part); return false; }
            api.Logger.Notification("[MacEssentials] NOTICE TEST click " + l.Href);
            l.Trigger();
            return true;
        }

        public static unsafe void Capture(ICoreClientAPI api, string label)
        {
            int w = api.Render.FrameWidth, h = api.Render.FrameHeight;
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
            string dir = Path.Combine(GamePaths.DataPath, "MacDisplay"); Directory.CreateDirectory(dir);
            string path = Path.Combine(dir, $"capture-n{++n}-{label}.bmp");
            using var f = new BinaryWriter(File.Create(path));
            f.Write((ushort)0x4D42); f.Write(54 + stride * h); f.Write(0); f.Write(54);
            f.Write(40); f.Write(w); f.Write(h); f.Write((ushort)1); f.Write((ushort)24); f.Write(0); f.Write(stride * h);
            f.Write(2835); f.Write(2835); f.Write(0); f.Write(0);
            byte[] pad = new byte[stride - w * 3];
            for (int y = 0; y < h; y++) { f.Write(px, y * w * 3, w * 3); f.Write(pad); }
            api.Logger.Notification("[MacEssentials] NOTICE TEST capture " + path);
        }

        /// <summary>Runs MACESS_NOTICE_TEST's steps, one per callback on the main thread, from a world join.</summary>
        public static void RunEnv(ICoreClientAPI api)
        {
            string steps = Environment.GetEnvironmentVariable("MACESS_NOTICE_TEST");
            if (string.IsNullOrEmpty(steps)) return;
            Run(api, steps.Split(';', StringSplitOptions.RemoveEmptyEntries), 0);
        }

        static void Run(ICoreClientAPI api, string[] steps, int i)
        {
            if (i >= steps.Length) return;
            string s = steps[i]; int c = s.IndexOf(':'); string k = c < 0 ? s : s.Substring(0, c), a = c < 0 ? "" : s.Substring(c + 1);
            int next = 1500;
            try
            {
                switch (k)
                {
                    case "wait": next = int.Parse(a); break;
                    case "capture": Capture(api, a); break;
                    case "click": Click(api, a); break;
                    case "end": api.Logger.Notification("[MacEssentials] MARK END"); return;
                }
            }
            catch (Exception e) { api.Logger.Notification("[MacEssentials] NOTICE TEST step " + s + " failed: " + e); }
            api.Event.RegisterCallback(_ => Run(api, steps, i + 1), next);
        }
    }
}
#endif
