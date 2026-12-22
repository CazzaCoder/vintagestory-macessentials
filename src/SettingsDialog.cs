using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using Vintagestory.API.Client;
using Vintagestory.Client;
using Vintagestory.Client.NoObf;

namespace MacDisplay
{
    /// <summary>
    /// The Ctrl+F9 dialog. four tabs under one status line that every tab shows.
    ///   Display: window modes, notch, Retina, render resolution (as players know them).
    ///   Performance: the "Performance fixes" master switch, Upscaling (one choice), the Metal renderer, and an Advanced
    ///     list (collapsed by default) of each fix and the upscaler's tunables.
    ///   Accessibility: input fixes (scroll, camera jump, macOS shortcuts that take the game's keys).
    ///   General: mod update messages, the boot layer.
    /// Element keys of the switches are kept from earlier versions (the test scripts' "click" step uses them).
    /// </summary>
    public class SettingsDialog : GuiDialog
    {
        public override string ToggleKeyCombinationCode => "macdisplay";

        static readonly float[] Scales = { 1f, 0.875f, 0.75f, 2f / 3f, 0.5f };
        static readonly string[] TabNames = { "Display", "Performance", "Accessibility", "General" };
        List<string> modeKeys = new List<string>();
        bool renderResFixed;
        /// <summary>The tab shown, and whether Performance's Advanced list is open (kept while the game runs).</summary>
        internal static int Tab;
        internal static bool Advanced;
        static int customSeq;

        public SettingsDialog(ICoreClientAPI capi) : base(capi) { }

        public override bool TryOpen()
        {
            Compose();
            return base.TryOpen();
        }

        void Compose() { scroll = false; Compose(34); }

        // Fit : when even the tightest rows are taller than the window (GUI scale 3 in a 1280x800 window, or a
        // 1024x768 one), the status and the tab's rows go into a second composer ("body") shown in a framed area between
        // the fixed tabs and Close, with a scroll bar. The body's picture is only as tall as that area and the dialog draws
        // it under a scissor, so nothing shows outside the area; scrolling moves the body's content and redraws it.
        bool scroll;
        static float scrollPos;   // kept while the same page is rebuilt (a switch flipped), back to the top on another page
        static string scrollPage;
        GuiComposer body;
        ElementBounds scrollArea, scrollContent, scrollRoot;
        double scrollTop, scrollViewH, scrollBodyH;
        const double FitMargin = 52; // below Close: the dialog's bottom padding (20), its top padding (20), and room (12)
        void OnScroll(float v)
        {
            if (!scroll || body == null || scrollContent == null) return;
            scrollPos = v;
            scrollContent.fixedY = -scrollTop - v;
            Recalc(scrollContent);
            body.ReCompose();
        }
        static readonly System.Reflection.FieldInfo ElementsField = typeof(GuiComposer).GetField("interactiveElements",
            System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic);
        static readonly System.Reflection.FieldInfo ListField = typeof(GuiElementDropDown).GetField("listMenu",
            System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic);
        void OpenListsOnTop(float dt)
        {
            if (ElementsField?.GetValue(body) is not Dictionary<string, GuiElement> els || ListField == null) return;
            foreach (var el in els.Values)
                if (el is GuiElementDropDown dd && ListField.GetValue(dd) is GuiElementListMenu list && list.IsOpened)
                    list.RenderInteractiveElements(dt);
        }
        internal void ScrollIntoView(ElementBounds b) // (debug steps): puts b near the top of the scrolling area
        {
            var bar = scroll ? SingleComposer?.GetScrollbar("scroll") : null;
            if (bar == null || scrollArea == null) return;
            float max = (float)Math.Max(0, scrollBodyH - scrollViewH);
            float v = (float)Math.Clamp(scrollPos + (b.absY - scrollArea.absY) / GuiElement.scaled(1) - 8, 0, max);
            bar.CurrentYPosition = v; OnScroll(v);
        }
        internal GuiComposer ActiveBody => scroll && body != null ? body : SingleComposer; // (debug steps)
        static void Recalc(ElementBounds b)
        {
            b.CalcWorldBounds();
            if (b.ChildBounds != null) foreach (var ch in b.ChildBounds.ToArray()) Recalc(ch);
        }
        public override void OnRenderGUI(float deltaTime)
        {
            if (!scroll || body == null || scrollArea == null) { base.OnRenderGUI(deltaTime); return; }
            SingleComposer?.Render(deltaTime);
            if (scrollRoot != null && (Math.Abs(scrollRoot.absX - scrollArea.absX) > 0.5 || Math.Abs(scrollRoot.absY - scrollArea.absY) > 0.5))
            { Recalc(scrollRoot); body.ReCompose(); } // the dialog was dragged by its title bar: the body follows
            MouseOverCursor = SingleComposer?.MouseOverCursor;
            capi.Render.PushScissor(scrollArea, false);
            try { body.Render(deltaTime); }
            finally { capi.Render.PopScissor(); }
            OpenListsOnTop(deltaTime); // an opened dropdown list may reach past the area: draw it whole, on top
            if (body.MouseOverCursor != null) MouseOverCursor = body.MouseOverCursor;
        }

        // content width and columns: 680 wide when the window has room (in GUI units), narrower in a small window or at a
        // large GUI scale, so the dialog never runs off the sides
        double W = 680, LabelW = 320, CtrlX = 330, CtrlW = 340;
        const double MinRowH = 28;
        double lpad; // extra height owed by a label that took two lines (Lbl), paid by the row's advance (Lp)
        /// <summary>A row label in the label column; one too long for one line (the normal font is about 8.5 units a
        /// character) takes two lines, and its row grows by the second line.</summary>
        void Lbl(GuiComposer c, string t, CairoFont font, double y)
        {
            int extra = ExtraLines(t.Length * 8.5, LabelW); // a narrow window can need three lines
            c.AddStaticText(t, font, ElementBounds.Fixed(0, y + 4, LabelW, 25 + 19 * extra));
            lpad = 20 * extra;
        }
        static int ExtraLines(double textW, double colW) => (int)Math.Clamp(Math.Ceiling(textW / Math.Max(1, colW)) - 1, 0, 3);
        double Lp() { double p = lpad; lpad = 0; return p; } // controls are 25 high: rows closer than this overlap

        void Compose(double rowH)
        {
            var S = Core.S;
            double gs = Math.Max(0.5, (double)Vintagestory.API.Config.RuntimeEnv.GUIScale);
            W = Math.Clamp(capi.Render.FrameWidth / gs - 2 * GuiStyle.ElementToDialogPadding - 20 - (scroll ? 24 : 0), 280, 680); // (scroll: room for the bar)
            LabelW = Math.Round(W * 0.47); CtrlX = LabelW + 10; CtrlW = W - CtrlX;
            double y = 30;
            ElementBounds Label() => ElementBounds.Fixed(0, y + 4, LabelW, 25);
            ElementBounds Ctrl(double w = -1) => ElementBounds.Fixed(CtrlX, y, w < 0 ? CtrlW : w, 25);
            ElementBounds Line(double h = 20) => ElementBounds.Fixed(0, y, W, h);

            var bg = ElementBounds.Fill.WithFixedPadding(GuiStyle.ElementToDialogPadding);
            bg.BothSizing = ElementSizing.FitToChildren;
            var dlg = ElementStdBounds.AutosizedMainDialog.WithAlignment(EnumDialogArea.CenterMiddle);
            var font = CairoFont.WhiteSmallText();
            var dim = CairoFont.WhiteDetailText();
            var head = CairoFont.WhiteSmallishText();

            var c = capi.Gui.CreateCompo("macdisplay-settings", dlg)
                .AddShadedDialogBG(bg)
                .AddDialogTitleBar("Mac Essentials", () => TryClose())
                .BeginChildElements(bg);

            // ---- status (every tab)
            double statusH = Math.Max(40, DimH(Status().Replace("\n", " "), W) + 15); // two lines, more when narrow
            if (!scroll)
            {
                c.AddDynamicText(Status(), dim, ElementBounds.Fixed(0, y, W, statusH), "status");
                y += statusH + 4;
            }
            double Dim(string t) { double h = DimH(t, W); c.AddStaticText(t, dim, ElementBounds.Fixed(0, y, W, h)); return h; } // a dim note at y, full width
            var tabs = TabNames.Select((n, i) => new GuiTab { Name = n, DataInt = i, Active = i == Tab }).ToArray();
            c.AddHorizontalTabs(tabs, ElementBounds.Fixed(0, y, W, 28), i => { Tab = i; Core.Log("Settings dialog: tab " + TabNames[Math.Clamp(i, 0, TabNames.Length - 1)]); Refresh(0); },
                CairoFont.WhiteSmallText(), CairoFont.WhiteSmallText().WithColor(GuiStyle.ActiveButtonTextColor), "tabs");
            y += 40;
            var main = c;
            if (scroll)
            {
                string page = Tab + "/" + Advanced + "/" + AdvPage + "/" + FixPage;
                if (page != scrollPage) { scrollPage = page; scrollPos = 0; }
                scrollTop = y;
                scrollViewH = Math.Max(60, capi.Render.FrameHeight / gs - FitMargin - 36 - y);
                scrollArea = ElementBounds.Fixed(0, y, W, scrollViewH);
                c.AddInset(scrollArea, 2);
                // the body: its own composer over that area; its rows keep the dialog's y and are moved up by scrollTop
                var root = scrollRoot = ElementBounds.Fixed(0, 0, W, scrollViewH).WithParent(scrollArea);
                scrollContent = ElementBounds.Fixed(0, -y, W, 10);
                c = capi.Gui.CreateCompo("macdisplay-settings-body", root)
                    .BeginClip(ElementBounds.Fixed(0, 0, W, scrollViewH))
                    .BeginChildElements(scrollContent);
                c.AddDynamicText(Status(), dim, ElementBounds.Fixed(0, y, W, statusH), "status");
                y += statusH + 8;
            }

            var after = new List<Action<GuiComposer>>(); // values set once the composer exists

            if (Tab == 0)
            {
                // ---------------------------------------------------------------- Display
                Lbl(c, "Fullscreen (and F11) opens as", font, y);
                c.AddDropDown(new[] { "borderless", "native" },
                    new[] { "Borderless, whole display", "macOS fullscreen Space (below notch)" },
                    S.FullscreenStyle == "native" ? 1 : 0, (code, _) =>
                    {
                        S.FullscreenStyle = code;
                        Save();
                        if (ClientSettings.GameWindowMode == 1) Core.ApplyGameMode(1);
                    }, Ctrl(), "fsstyle");
                y += Lp() + rowH;

                Lbl(c, "Fill the notch area", font, y);
                c.AddSwitch(on =>
                {
                    S.UseNotchArea = on;
                    Save();
                    if (Core.Mode == WinMode.Borderless) Core.ApplyBorderlessFrame();
                    else if (Core.Mode == WinMode.Exclusive) Core.ApplyGameMode(3);
                    Core.Defer(300, Core.RefreshSafeArea);
                }, Ctrl(30), "notch");
                after.Add(k => k.GetSwitch("notch").On = S.UseNotchArea);
                y += Lp() + rowH;

                Lbl(c, "Keep HUD below the notch", font, y);
                c.AddSwitch(on => { S.HudBelowNotch = on; Save(); Core.RefreshSafeArea(); }, Ctrl(30), "hud");
                after.Add(k => k.GetSwitch("hud").On = S.HudBelowNotch);
                y += Lp() + rowH;

                Lbl(c, Core.ScreenHasNotch ? "Notch padding" : "Top padding (no notch on this display)", font, y);
                c.AddSlider(v => { S.TopPaddingPt = v; Save(); Core.RefreshSafeArea(); return true; }, Ctrl(), "padding");
                after.Add(k =>
                {
                    var pad = k.GetSlider("padding");
                    pad.OnSliderTooltip = PaddingText;
                    pad.OnSliderRestingText = PaddingText;
                    pad.ShowTextWhenResting = true;
                    pad.SetValues(Math.Clamp(S.TopPaddingPt, -1, 80), -1, 80, 1);
                });
                y += Lp() + rowH;

                Lbl(c, "Retina rendering", font, y);
                c.AddSwitch(on =>
                {
                    S.Retina = on;
                    Save();
                    if (Core.IsBoot) Core.RefreshScale(forceResize: true);
                    else if (on && !Installer.IsInstalled && Core.GameTested && World.BootBytes != null)
                    {
                        // Without the boot layer the GL surface is 1x for the whole session: the switch alone did nothing
                        string msg = Installer.Install(World.BootBytes);
                        S.BootWanted = Installer.IsInstalled;
                        Save();
                        World.Chat(Installer.IsInstalled ? "Installed the boot layer. Restart the game to render at the display's full Retina resolution." : msg);
                    }
                    else World.Chat("Saved. Retina rendering needs the boot layer (General tab), then a restart.");
                    Refresh();
                }, Ctrl(30), "retina");
                after.Add(k => k.GetSwitch("retina").On = S.Retina);
                y += Lp() + rowH;

                // Render resolution: the game's SSAA factor, shown as the actual pixel size it renders at.
                var fb = Core.Window?.FramebufferSize ?? default;
                string full = !Core.HiDpi && Core.BackingNow > 1.01 ? " (half: Retina is off)" : " (native)";
                var scaleNames = Scales.Select(s => $"{(int)(fb.X * s)} x {(int)(fb.Y * s)}" + (s == 1f ? full : $" ({s * 100:0}%)")).ToList();
                var scaleCodes = Scales.Select(s => s.ToString("0.####", CultureInfo.InvariantCulture)).ToList();
                int scaleIdx = Array.FindIndex(Scales, s => Math.Abs(s - ClientSettings.SSAA) < 0.01f);
                if (scaleIdx < 0)
                {
                    scaleCodes.Add(ClientSettings.SSAA.ToString("0.####", CultureInfo.InvariantCulture));
                    scaleNames.Add($"{(int)(fb.X * ClientSettings.SSAA)} x {(int)(fb.Y * ClientSettings.SSAA)} (game setting)");
                    scaleIdx = scaleCodes.Count - 1;
                }
                Lbl(c, "Render resolution", font, y);
                // While upscaling is on, the upscaler sets the render size; this row is fixed then and the player's own
                // setting is left as it is until upscaling is off.
                renderResFixed = S.TemporalUpscale && Temporal.DynamicRes.OwnsScale;
                if (renderResFixed)
                {
                    float sc = Temporal.DynamicRes.EffectiveScale;
                    string fixedText = Temporal.DynamicRes.NativeNow ? $"{(int)fb.X} x {(int)fb.Y} (native: Auto upscaling at full size)" // UX (06)
                                     : $"{(int)fb.X} x {(int)fb.Y}, upscaled from {(int)(fb.X * sc)} x {(int)(fb.Y * sc)}";
                    c.AddDropDown(new[] { "fixed" }, new[] { fixedText }, 0, (code, _) => { }, Ctrl(), "renderres");
                    string own = Math.Abs(ClientSettings.SSAA - 1f) < 0.01f ? "100%" : $"{ClientSettings.SSAA * 100:0}%";
                    c.AddHoverText("Upscaling sets the render size while it is on (Performance tab). " +
                                   $"Your own setting ({own}) is kept and comes back when upscaling is off.",
                                   CairoFont.WhiteSmallText(), 360, Ctrl(), "renderreshover");
                    after.Add(k => { var rr = k.GetDropDown("renderres"); if (rr != null) rr.Enabled = false; });
                }
                else
                    c.AddDropDown(scaleCodes.ToArray(), scaleNames.ToArray(), scaleIdx, (code, _) =>
                    {
                        ClientSettings.SSAA = float.Parse(code, CultureInfo.InvariantCulture);
                        (ScreenManager.Platform as ClientPlatformWindows)?.RebuildFrameBuffers();
                        UpscaleHint.NoteChange();
                        Refresh();
                    }, Ctrl(), "renderres");
                y += Lp() + rowH;

                var modes = Core.ListModes();
                modeKeys = modes.Select(Core.ModeKey).ToList();
                var modeNames = modes.Select(m =>
                    $"{m.Width} x {m.Height} @ {m.RefreshRate} Hz" + (Core.ScreenHasNotch && Math.Abs((double)m.Width / m.Height - 1.6) < 0.01 ? " (below notch)" : "")).ToList();
                modeKeys.Insert(0, "");
                modeNames.Insert(0, "Largest available");
                int modeIdx = Math.Max(0, modeKeys.IndexOf(S.ExclusiveMode));
                Lbl(c, "Exclusive fullscreen mode", font, y);
                c.AddDropDown(modeKeys.ToArray(), modeNames.ToArray(), modeIdx, (code, _) =>
                {
                    S.ExclusiveMode = code;
                    Save();
                    if (Core.Mode == WinMode.Exclusive) Core.ApplyGameMode(3);
                }, Ctrl(), "exclusive");
                y += Lp() + rowH + 6;
                y += Dim("Exclusive mode is the game's \"Fullscreen + Always on top\" setting. It switches the display's resolution, so switching to another app (Cmd-Tab) is slower.") + 8;
            }
            else if (Tab == 1) y = PerformanceTab(c, y, rowH, font, dim, head, after);
            else if (Tab == 2)
            {
                // ---------------------------------------------------------------- Accessibility
                y = FixRow(c, y, rowH, font, dim, "input", "Mouse and scroll fixes", S.InputFixes, on => { S.InputFixes = on; Save(); }, after,
                    "One hotbar step per wheel notch with smooth-scrolling mice and trackpads, and no camera jump when a menu closes.", 0, LabelW, CtrlX);
                y += Dim("One hotbar step per scroll-wheel notch, and no camera jump when a menu closes.") + 10;
                y = FixRow(c, y, rowH, font, dim, "shortcuts", "Game keys beat macOS shortcuts", S.BlockMacShortcuts,
                    on => { S.BlockMacShortcuts = on; Save(); ShortcutGuard.Refresh(force: true); }, after,
                    "While the game has focus, macOS shortcuts that use the game's keys (Ctrl+Space for sprint-jump, F11) are paused.", 0, LabelW, CtrlX);
                y += Dim("While the game has focus, macOS shortcuts on the game's keys (Ctrl+Space, F11) are paused. They work again in other apps.") + 8;
            }
            else
            {
                // ---------------------------------------------------------------- General
                Lbl(c, "Mod update messages in chat", font, y);
                c.AddSwitch(on => { S.CheckModUpdates = on; Save(); }, Ctrl(30), "modupdates");
                after.Add(k => k.GetSwitch("modupdates").On = S.CheckModUpdates);
                y += Lp() + rowH;
                y += Dim("Once per game start, chat lists installed mods that have a newer version on the Mod DB. Type .modupdates to check now.") + 12;
                Lbl(c, "Boot layer", font, y);
                c.AddStaticText(BootLine(), dim, ElementBounds.Fixed(CtrlX, y + 4, CtrlW, DimH(BootLine(), CtrlW)));
                y += Lp() + Math.Max(rowH, DimH(BootLine(), CtrlW) + 10);
                y += Dim("A small file in the game's app folder that starts Mac Essentials before the game window opens. Retina rendering, the Metal renderer and shorter garbage-collector pauses need it; window modes and the other fixes work without it.") + 8;
                bool installed = Installer.IsInstalled;
                c.AddSmallButton(installed ? "Remove boot layer" : "Install boot layer", () =>
                {
                    World.Chat(Installer.IsInstalled ? BootAuto.Remove() : BootAuto.Install()); // the same code as the chat links
                    Refresh();
                    return true;
                }, ElementBounds.Fixed(0, y, 200, 30), EnumButtonStyle.Normal, "boot");
                y += 40;
                // the opt-out of the automatic install (Remove turns it off too)
                Lbl(c, "Install the boot layer automatically", font, y);
                c.AddSwitch(on => { S.AutoBootLayer = on; Save(); }, Ctrl(30), "bootauto");
                after.Add(k => k.GetSwitch("bootauto").On = S.AutoBootLayer);
                y += Lp() + rowH;
                y += Dim("When you join a world without it, Mac Essentials installs it and asks for a restart. Off: only the button above installs it.") + 8;
            }

            GuiComposer bodyNew = null;
            if (scroll)
            {
                bodyNew = c.EndChildElements().EndClip();
                scrollBodyH = y - scrollTop;
                c = main;
                c.AddVerticalScrollbar(OnScroll, ElementBounds.Fixed(W + 8, scrollTop, 16, scrollViewH), "scroll");
                y = scrollTop + scrollViewH + 6;
            }
            c.AddSmallButton("Close", () => TryClose(), ElementBounds.Fixed(W - 100, y, 100, 30), EnumButtonStyle.Normal, "close");

            double screenH = capi.Render.FrameHeight / Math.Max(0.5, (double)Vintagestory.API.Config.RuntimeEnv.GUIScale);
            if (!scroll && y + 30 + 90 > screenH && rowH > MinRowH) { c.EndChildElements(); Compose(rowH - 2); return; } // title bar, buttons, padding
            if (!scroll && y + 30 + FitMargin > screenH) { c.EndChildElements(); scroll = true; Compose(MinRowH); return; } // still too tall: scroll
            if (!scroll && body != null) { Composers.Remove("body"); body.Dispose(); body = null; }
            SingleComposer = c.EndChildElements().Compose();
            SingleComposer.GetHorizontalTabs("tabs")?.SetValue(Tab, false);
            if (scroll)
            {
                var old = body;
                body = bodyNew.Compose();
                Composers["body"] = body;
                old?.Dispose(); // its textures; the dialog only disposes the composers it still holds
                var bar = SingleComposer.GetScrollbar("scroll");
                float keep = scrollPos;
                bar.SetHeights((float)scrollViewH, (float)scrollBodyH); // calls OnScroll(0)
                float max = (float)Math.Max(0, scrollBodyH - scrollViewH);
                if (keep > 0 && max > 0) { bar.CurrentYPosition = Math.Min(keep, max); OnScroll(bar.CurrentYPosition); }
                Core.Log($"Settings dialog: scrolls ({scrollBodyH:0} of {scrollViewH:0} units shown, window {screenH:0} units tall, GUI scale {gs:0.##})");
            }
            foreach (var a in after) { try { a(scroll ? body : SingleComposer); } catch (Exception e) { Core.Log("Settings dialog: " + e.Message); } }
        }

        // ---------------------------------------------------------------------------------------------- Performance
        double PerformanceTab(GuiComposer c, double y, double rowH, CairoFont font, CairoFont dim, CairoFont head, List<Action<GuiComposer>> after)
        {
            var S = Core.S;
            if (Advanced) return AdvancedPage(c, y, rowH, font, dim, head, after);
            ElementBounds Label() => ElementBounds.Fixed(0, y + 4, LabelW, 25);
            ElementBounds Ctrl(double w = -1) => ElementBounds.Fixed(CtrlX, y, w < 0 ? CtrlW : w, 25);

            Lbl(c, "Performance fixes", font, y);
            c.AddSwitch(on => { Fixes.SetMaster(on); UpscaleHint.NoteChange(); Refresh(); }, Ctrl(30), "perffixes");
            after.Add(k => k.GetSwitch("perffixes").On = S.PerformanceFixes);
            string fixesNote = S.PerformanceFixes ? "Same picture, less work for the Mac. Advanced lists each one." : "Off: the game runs as without the mod's speed-ups.";
            c.AddStaticText(fixesNote, dim, ElementBounds.Fixed(CtrlX + 40, y + 4, CtrlW - 40, DimH(fixesNote, CtrlW - 40)));
            y += Math.Max(rowH, DimH(fixesNote, CtrlW - 40) + 10);

            // Upscaling: Off, the presets, Auto (and Custom while an old manual scale is in use)
            string mode = Upscaling.Mode;
            var modes = Upscaling.Modes();
            Lbl(c, "Upscaling", font, y);
            c.AddDropDown(modes, modes.Select(Upscaling.Label).ToArray(), Math.Max(0, Array.IndexOf(modes, mode)), (code, _) =>
            {
                World.Chat(Upscaling.Set(code));
                UpscaleHint.NoteChange();
                Refresh();
            }, Ctrl(), "upscaling");
            y += Lp() + rowH - 4;
            string upLine = UpscalingLine();
            c.AddStaticText(upLine, dim, ElementBounds.Fixed(0, y, W, DimH(upLine, W)));
            y += DimH(upLine, W) + 8;

            // Metal renderer (experimental)
            string unavailable = Metal.MetalSwitch.Unavailable();
            Lbl(c, "Metal renderer (experimental)", font, y);
            if (unavailable == null)
            {
                c.AddSwitch(on =>
                {
                    Metal.MetalSwitch.SetEnabled(on);
                    string msg = on
                        ? "Metal renderer on. It starts the next time you start the game: the renderer is chosen before the game window opens."
                        : "Metal renderer off. The game uses Apple's OpenGL from the next start: the renderer can't change while the game runs.";
                    if (on && !Core.IsBoot && !Installer.IsInstalled && World.BootBytes != null)
                    {
                        string inst = Installer.Install(World.BootBytes); // the renderer is chosen by the boot layer, like Retina
                        S.BootWanted = Installer.IsInstalled;
                        Save();
                        msg += Installer.IsInstalled ? " (Installed the boot layer it needs.)" : " It needs the boot layer, which couldn't be installed: " + inst;
                    }
                    World.Chat(msg);
                    Refresh();
                }, Ctrl(30), "metal");
                after.Add(k => k.GetSwitch("metal").On = Metal.MetalSwitch.SwitchOn);
                if (Metal.MetalSwitch.AutoOff)
                    c.AddSmallButton("Try again", () => { World.Chat(Metal.MetalSwitch.TryAgain()); Refresh(); return true; },
                        ElementBounds.Fixed(CtrlX + 40, y - 2, 110, 28), EnumButtonStyle.Normal, "metalretry");
            }
            y += Lp() + rowH - 4;
            string metalLine = Metal.MetalSwitch.SwitchStatus() + (unavailable == null && !Metal.MetalSwitch.AutoOff ? " Experimental: about 45-50% faster than Apple's OpenGL at native resolution in our tests on one Mac (M4 Pro); yours may differ. Applies after a restart." : "");
            c.AddStaticText(metalLine, dim, ElementBounds.Fixed(0, y, W, DimH(metalLine, W)));
            y += DimH(metalLine, W) + 8;

            c.AddSmallButton("Show advanced", () => { Advanced = true; Refresh(0); return true; },
                ElementBounds.Fixed(0, y, 160, 28), EnumButtonStyle.Normal, "advanced");
            return y + 36;
        }

        /// <summary>Which Advanced page is shown: 0 the performance fixes, 1 the upscaler's settings.</summary>
        internal static int AdvPage;
        /// <summary>Which page of the fixes list (only when the window is too short for all of them).</summary>
        internal static int FixPage;

        /// <summary>Advanced replaces the Performance rows (Back returns), in two pages, so it fits a small window or a
        /// large GUI scale without rows squeezed into each other.</summary>
        double AdvancedPage(GuiComposer c, double y, double rowH, CairoFont font, CairoFont dim, CairoFont head, List<Action<GuiComposer>> after)
        {
            var S = Core.S;
            c.AddSmallButton("Back", () => { Advanced = false; Refresh(0); return true; }, ElementBounds.Fixed(0, y, 90, 28), EnumButtonStyle.Normal, "advanced");
            var pages = new[] { new GuiTab { Name = "Performance fixes", DataInt = 0, Active = AdvPage == 0 }, new GuiTab { Name = "Upscaling", DataInt = 1, Active = AdvPage == 1 } };
            c.AddHorizontalTabs(pages, ElementBounds.Fixed(110, y, W - 110, 28), i => { AdvPage = i; Core.Log("Settings dialog: advanced page " + i); Refresh(0); },
                CairoFont.WhiteSmallText(), CairoFont.WhiteSmallText().WithColor(GuiStyle.ActiveButtonTextColor), "advtabs");
            after.Add(k => k.GetHorizontalTabs("advtabs")?.SetValue(AdvPage, false));
            y += 40;
            double rh = Math.Max(MinRowH, Math.Min(rowH, 30));
            if (AdvPage == 0)
            {
                // the fixes, in two columns when there is room
                bool two = W >= 600;
                double fcolW = two ? W / 2 - 10 : W;
                c.AddStaticText(S.PerformanceFixes ? "Each fix (the Performance fixes switch turns them all on or off)" : "All off: the Performance fixes switch is off",
                    dim, ElementBounds.Fixed(0, y, W, 20));
                y += 26;
                var rows = new List<Func<double, double, double>>();
                foreach (var f in Fixes.All)
                {
                    if (f.Shown != null && !f.Shown()) continue;
                    var fx = f;
                    rows.Add((x, yy) => FixRow(c, yy, rh, font, dim, fx.Key, fx.Label, fx.Get(S), on => { Fixes.SetOne(fx.Key, on); UpscaleHint.NoteChange(); Refresh(); }, after, fx.Tip, x, fcolW - 50, fcolW - 40));
                }
                foreach (var ch in Ledger.Ledger.Shown())
                {
                    var name = ch.Name;
                    var req = ch.Requires;
                    var (label, tip) = SavingText(name);
                    rows.Add((x, yy) => FixRow(c, yy, rh, font, dim, "ledger-" + name, label, Ledger.Ledger.Choice(name),
                        on => { Ledger.Ledger.SetChoice(name, on); UpscaleHint.NoteChange(); Refresh(); }, after, tip, x, fcolW - 50, fcolW - 40,
                        req != null && !Ledger.Ledger.Choice(req) ? "needs \"" + SavingText(req).label + "\"" : null));
                }
                // as many rows per column as the window has room for (GUI units); the rest on further pages
                double screenH = capi.Render.FrameHeight / Math.Max(0.5, (double)Vintagestory.API.Config.RuntimeEnv.GUIScale);
                int cols = two ? 2 : 1;
                int perCol = Math.Max(3, (int)((screenH - y - 36 - 30 - 90) / (rh + 4)));
                int perPage = scroll ? rows.Count : Math.Min(rows.Count, perCol * cols); // a scrolling dialog shows them all
                int pagesN = (rows.Count + perPage - 1) / perPage;
                FixPage = Math.Clamp(FixPage, 0, pagesN - 1);
                int first = FixPage * perPage, count = Math.Min(perPage, rows.Count - first);
                int half = two ? (count + 1) / 2 : count;
                double yl = y, yBottom = y;
                for (int i = 0; i < count; i++)
                {
                    if (i == half) yl = y;
                    yl = rows[first + i](i < half ? 0 : fcolW + 20, yl);
                    yBottom = Math.Max(yBottom, yl);
                }
                if (pagesN > 1)
                {
                    yBottom += 4;
                    c.AddSmallButton(FixPage + 1 < pagesN ? $"More ({FixPage + 2} of {pagesN})" : "Back to the first",
                        () => { FixPage = (FixPage + 1) % pagesN; Refresh(0); return true; }, ElementBounds.Fixed(0, yBottom, 200, 28), EnumButtonStyle.Normal, "fixpage");
                    yBottom += 34;
                }
                return yBottom + 6;
            }

            // the upscaler's settings, one column
            double rx = 0, rLabelW = LabelW, rCtrlX = CtrlX, rCtrlW = Math.Min(CtrlW, 300), colW = W;
            double yr = y;
            double pad = 0; // a right-column label too long for one line takes two, and its row grows
            void RLabel(string t)
            {
                bool two = t.Length * 8.5 > rLabelW; // the game's normal font: about 8.5 units a character
                c.AddStaticText(t, font, ElementBounds.Fixed(rx, yr + 4, rLabelW, two ? 44 : 25));
                if (two) pad = 18;
            }
            ElementBounds RL() => ElementBounds.Fixed(rx, yr + 4, rLabelW, 25);
            ElementBounds RC(double w = -1) => ElementBounds.Fixed(rCtrlX, yr, w < 0 ? rCtrlW : w, 25);
            if (!S.TemporalUpscale) { c.AddStaticText("Upscaling is off; these apply when it is on (the Upscaling row on the Performance tab).", dim, ElementBounds.Fixed(rx, yr, colW, DimH("Upscaling is off; these apply when it is on (the Upscaling row on the Performance tab).", colW))); yr += DimH("Upscaling is off; these apply when it is on (the Upscaling row on the Performance tab).", colW) + 8; }
            var tiers = Temporal.DynamicRes.TierNames;
            if (tiers != null)
            {
                string curTier = Temporal.DynamicRes.CurrentTier ?? S.TemporalTier;
                if (curTier == null || !tiers.Contains(curTier)) curTier = tiers[0];
                RLabel("Upscaler quality");
                c.AddDropDown(tiers, tiers.Select(TierName).ToArray(), Math.Max(0, Array.IndexOf(tiers, curTier)),
                    (code, _) => { Temporal.Temporal.SetTier(code); UpscaleHint.NoteChange(); Refresh(); }, RC(), "taautier");
                c.AddHoverText("Full keeps the most detail. Light is the fastest and a little softer while moving.", CairoFont.WhiteSmallText(), 300, RL(), "taautierhover");
                yr += rh + pad; pad = 0;
            }
            RLabel("Faster motion tracking");
            c.AddSwitch(on => { Temporal.Temporal.SetDepthOnlyMotion(on); Refresh(); }, RC(30), "depthonly");
            c.AddHoverText("Off by default. A little quicker, but creatures and a held item can smear while turning.", CairoFont.WhiteSmallText(), 300, RL(), "depthonlyhover");
            after.Add(k => k.GetSwitch("depthonly").On = S.TemporalDepthOnlyMotion);
            yr += rh + pad; pad = 0;
            RLabel("Sharpening");
            c.AddSwitch(on => { Temporal.Temporal.SetSharpnessAuto(on); Refresh(); }, RC(30), "sharpauto");
            c.AddStaticText("Auto", dim, ElementBounds.Fixed(rCtrlX + 34, yr + 4, 36, 25));
            c.AddSlider(v => { Temporal.Temporal.SetSharpness(v); var sw = SingleComposer?.GetSwitch("sharpauto"); if (sw != null) sw.On = false; return true; },
                ElementBounds.Fixed(rCtrlX + 72, yr, rCtrlW - 72, 25), "temporalsharp");
            c.AddHoverText("Higher is crisper but shimmers more in motion. Auto follows the render scale; moving the slider sets your own value.",
                CairoFont.WhiteSmallText(), 300, RL(), "sharphover");
            after.Add(k =>
            {
                k.GetSwitch("sharpauto").On = S.TemporalSharpnessAuto;
                var sharp = k.GetSlider("temporalsharp");
                sharp.OnSliderTooltip = v => v == 0 ? "Off" : $"{v}%";
                float shown = S.TemporalSharpnessAuto ? Temporal.TaauBackend.AutoSharpness(Temporal.DynamicRes.EffectiveScale < 1f ? Temporal.DynamicRes.EffectiveScale : Temporal.DynamicRes.FixedScale) : S.TemporalSharpness;
                sharp.SetValues((int)Math.Round(Math.Clamp(shown, 0f, 1f) * 100), 0, 100, 5);
            });
            yr += rh + pad; pad = 0;
            // a free render scale (fixed modes), shown as Custom in the Upscaling control
            RLabel("Render scale");
            c.AddSlider(v =>
            {
                // applied once the slider rests (each change rebuilds the framebuffers)
                int mine = ++customSeq;
                capi.Event.RegisterCallback(_ =>
                {
                    if (mine != customSeq) return;
                    World.Chat(Upscaling.SetCustom(v / 100f));
                    UpscaleHint.NoteChange();
                    Refresh();
                }, 600);
                return true;
            }, RC(), "customscale");
            c.AddHoverText("Your own render scale for upscaling (used instead of a preset). The presets are in the Upscaling row on the Performance tab.",
                CairoFont.WhiteSmallText(), 300, RL(), "customscalehover");
            after.Add(k =>
            {
                var sl = k.GetSlider("customscale");
                sl.OnSliderTooltip = v => v + "%";
                sl.OnSliderRestingText = v => v + "%";
                sl.ShowTextWhenResting = true;
                float cur = S.TemporalDynamic ? Temporal.DynamicRes.FixedScale : Temporal.DynamicRes.PresetScale(S.TemporalPreset) ?? 0.62f;
                sl.SetValues((int)Math.Round(cur * 100), 50, 100, 1);
            });
            yr += rh + pad; pad = 0;
            // Auto: target and range
            int hz = Temporal.MacInfo.RefreshHz;
            var targets = Temporal.MacInfo.Targets();
            var tCodes = new List<string> { "0" };
            var tNames = new List<string> { $"Display ({hz} fps)" };
            foreach (int t in targets) if (t != hz) { tCodes.Add(t.ToString()); tNames.Add($"{t} fps"); }
            int ti = S.TemporalDynTarget <= 0 ? 0 : tCodes.IndexOf(S.TemporalDynTarget.ToString());
            if (ti < 0) { tCodes.Add(S.TemporalDynTarget.ToString()); tNames.Add($"{S.TemporalDynTarget} fps"); ti = tCodes.Count - 1; }
            RLabel("Auto: aim at");
            c.AddDropDown(tCodes.ToArray(), tNames.ToArray(), ti, (code, _) => { Temporal.Temporal.SetDynamicLimits(int.Parse(code) == 0 ? -1 : int.Parse(code), 0, 0); Refresh(); }, RC(), "dyntarget");
            yr += rh + pad; pad = 0;
            float[] lows = { 0.5f, 0.62f, 0.75f };
            float[] highs = { 0.75f, 0.85f, 1f };
            string Pct(float v) => $"{v * 100:0}%";
            string Code(float v) => v.ToString("0.##", CultureInfo.InvariantCulture);
            if (Temporal.DynamicRes.NativeSwitch && Temporal.DynamicRes.Ceiling >= 0.999f)
            {
                // UX (06): Auto's top is fixed (85%, then native), so only the lowest scale is a choice
                RLabel("Auto: never below");
                c.AddDropDown(lows.Select(Code).ToArray(), lows.Select(Pct).ToArray(), Nearest(lows, Temporal.DynamicRes.Floor),
                    (code, _) => { Temporal.Temporal.SetDynamicLimits(int.MinValue, float.Parse(code, CultureInfo.InvariantCulture), 0); Refresh(); },
                    RC(), "dynfloor");
                c.AddHoverText($"Auto never draws fewer pixels than this. Above {Temporal.DynamicRes.AutoCap * 100:0}% it goes straight to full native resolution when the frame rate allows.",
                    CairoFont.WhiteSmallText(), 300, ElementBounds.Fixed(rx, yr + 4, rLabelW, 25), "dynfloorhover");
            }
            else
            {
                RLabel("Auto: scale range");
                c.AddDropDown(lows.Select(Code).ToArray(), lows.Select(Pct).ToArray(), Nearest(lows, Temporal.DynamicRes.Floor),
                    (code, _) => { Temporal.Temporal.SetDynamicLimits(int.MinValue, float.Parse(code, CultureInfo.InvariantCulture), 0); Refresh(); },
                    ElementBounds.Fixed(rCtrlX, yr, rCtrlW / 2 - 4, 25), "dynfloor");
                c.AddDropDown(highs.Select(Code).ToArray(), highs.Select(Pct).ToArray(), Nearest(highs, Temporal.DynamicRes.Ceiling),
                    (code, _) => { Temporal.Temporal.SetDynamicLimits(int.MinValue, 0, float.Parse(code, CultureInfo.InvariantCulture)); Refresh(); },
                    ElementBounds.Fixed(rCtrlX + rCtrlW / 2 + 4, yr, rCtrlW / 2 - 4, 25), "dynceiling");
            }
            yr += rh + pad; pad = 0;
            RLabel("Suggest when slow");
            c.AddSwitch(on => { S.SuggestUpscaling = on; if (on && S.UpscaleSuggestion == "dismissed") S.UpscaleSuggestion = ""; Save(); }, RC(30), "suggest");
            c.AddHoverText("Once, if the frame rate stays low for a minute of play with upscaling off, chat offers to turn it on.", CairoFont.WhiteSmallText(), 300, RL(), "suggesthover");
            after.Add(k => k.GetSwitch("suggest").On = S.SuggestUpscaling && S.UpscaleSuggestion != "dismissed");
            yr += rh + pad; pad = 0;
            if (S.TemporalUpscale)
            {
                var rep = Temporal.DynamicRes.LastReport;
                c.AddSmallButton(Temporal.DynamicRes.BenchRunning ? "Measuring..." : "Measure this Mac", () => { World.Chat(Temporal.DynamicRes.StartBench()); return true; },
                    ElementBounds.Fixed(rx, yr, 160, 28), EnumButtonStyle.Normal, "dynbench");
                if (rep != null && rep.Pick >= 0 && !rep.Applied)
                    c.AddSmallButton("Apply", () => { World.Chat(Temporal.DynamicRes.ApplyRecommendation()); Refresh(); return true; },
                        ElementBounds.Fixed(rx + 170, yr, 100, 28), EnumButtonStyle.Normal, "dynapply");
                else c.AddStaticText("About 12 s; changes nothing by itself.", dim, ElementBounds.Fixed(rx + 170, yr + 6, colW - 170, 20));
                yr += 34;
                if (rep != null)
                {
                    c.AddStaticText(rep.Text() + (rep.Applied ? " (applied)" : ""), dim, ElementBounds.Fixed(rx, yr, colW, 45));
                    yr += 48;
                }
            }
            return yr + 6;
        }

        /// <summary>A label with a one-line tooltip and a switch; "(not working this session)" when a fix failed this session.</summary>
        double FixRow(GuiComposer c, double y, double rowH, CairoFont font, CairoFont dim, string key, string label, bool on, Action<bool> set,
                      List<Action<GuiComposer>> after, string tip, double x, double labelW, double switchX, string note = null)
        {
            string broken = Fixes.BrokenReason(key);
            string text = label + (broken != null ? " (not working this session)" : note != null ? " (" + note + ")" : "");
            int extra = ExtraLines(text.Length * (broken != null || note != null ? 7.0 : 8.5), labelW);
            c.AddStaticText(text, broken != null || note != null ? dim : font, ElementBounds.Fixed(x, y + 4, labelW, 25 + 19 * extra));
            c.AddHoverText(tip + (broken != null ? " Stopped this session: " + broken + ". It is tried again at the next start; your setting is unchanged." : ""),
                CairoFont.WhiteSmallText(), 320, ElementBounds.Fixed(x, y + 4, labelW, 25), key + "hover");
            c.AddSwitch(set, ElementBounds.Fixed(x + switchX, y, 30, 25), key);
            after.Add(k => { var sw = k.GetSwitch(key); if (sw != null) sw.On = on; });
            return y + rowH + 20 * extra;
        }

        /// <summary>The render savings (Ledger/), in plain words for the Advanced list.</summary>
        internal static (string label, string tip) SavingText(string name) => name switch
        {
            "cloudearly" => ("Clouds prepared earlier", "The cloud map is drawn before the see-through pass instead of in the middle of it."),
            "compose2" => ("Lighter see-through blending", "Blending water, glass and leaves writes only the two pictures it changes."),
            "composeskip" => ("Skip empty see-through pixels", "Blending skips pixels that nothing see-through covers."),
            "oitdb6" => ("See-through pass in one go", "The see-through pass clears and draws in one GPU pass instead of two."),
            "ssaoz" => ("Lighter ambient occlusion", "Ambient occlusion reads a small depth copy instead of the full position picture."),
            "fbhalf" => ("Lighter bloom", "The bloom bright-pass is drawn at the size the blur reads it."),
            "pcf4" => ("Lighter shadow edges", "The same shadow-edge filter from 4 samples instead of 9."),
            "farclip" => ("Farseer: cheaper far-terrain edge", "Farseer's distant terrain is cut at its range by the GPU's clip planes."),
            "scull" => ("Skip unseen shadow casters", "Shadow maps skip chunks whose shadow can't reach the screen."),
            "noluma" => ("No separate brightness copy", "Edge smoothing works out brightness itself instead of from a copy."),
            _ => (name, ""),
        };

        static string TierName(string t) => t switch
        {
            "full" => "Full (default)",
            "balanced" => "Medium",
            "light" => "Light (fastest)",
            _ => char.ToUpperInvariant(t[0]) + t.Substring(1),
        };

        /// <summary>Height of a dim (small) text block of this width: about 7 units per character, 15 per line
        /// (measured on the game's small font at GUI scale 1 and 1.25; a long status no longer runs into the next row).</summary>
        static double DimH(string text, double width) => 15 * Math.Max(1, Math.Ceiling(text.Length / (width / 7.0))) + 2;

        static string UpscalingLine()
        {
            var S = Core.S;
            if (!S.TemporalUpscale) return "Off. When on, the game draws fewer pixels and the mod rebuilds a full-size picture from several frames: a higher frame rate, with distant detail a little softer.";
            if (Temporal.Final.Unavailable is string un) return "Unavailable: " + un + ".";
            var fb = Core.Window?.FramebufferSize ?? default;
            float sc = Temporal.DynamicRes.EffectiveScale;
            string now = Temporal.DynamicRes.NativeNow ? $"Auto: native now ({fb.X} x {fb.Y}, the upscaler steps aside; it comes back if the frame rate drops)."
                       : Temporal.Temporal.Active ? $"Now drawing {(int)(fb.X * sc)} x {(int)(fb.Y * sc)}, shown at {fb.X} x {fb.Y}." : "On.";
            if (S.TemporalDynamic) now += Temporal.DynamicRes.Ceiling >= 0.999f && Temporal.DynamicRes.NativeSwitch // UX (06)
                ? $" Auto keeps it between {Temporal.DynamicRes.Floor * 100:0}% and {Temporal.DynamicRes.AutoCap * 100:0}%, or native when that holds the frame rate."
                : $" Auto keeps it between {Temporal.DynamicRes.Floor * 100:0}% and {Temporal.DynamicRes.Ceiling * 100:0}%.";
            return now + " Replaces the game's edge smoothing (your settings are kept).";
        }

        static string BootLine()
        {
            string boot = Installer.IsInstalled
                ? (Core.IsBoot ? "Installed and running." : "Installed; restart the game to start it.")
                : "Not installed.";
            if (Core.RetinaBlockedReason != null) boot += " Retina is off: " + Core.RetinaBlockedReason + ".";
            return boot;
        }

        static int Nearest(float[] a, float v)
        {
            int best = 0;
            for (int i = 1; i < a.Length; i++) if (Math.Abs(a[i] - v) < Math.Abs(a[best] - v)) best = i;
            return best;
        }

        static string PaddingText(int v) =>
            v < 0 ? (Core.ScreenHasNotch ? $"Auto ({Core.NotchInsetPt:0} pt, the notch)" : "Auto (none)") : $"{v} pt";

        static void Save() => Core.S.Save(Core.DataPath);

        void Refresh(int ms = 300)
        {
            capi.Event.RegisterCallback(_ =>
            {
                if (!IsOpened()) return;
                // Keyboard : a rebuild makes new elements, which dropped the keyboard focus after every arrow key on
                // the tabs or Space on a switch. The element at the same tab position gets it back (the tab bar is always
                // the first), with its highlight if the player was using Tab.
                int focus = SingleComposer?.CurrentTabIndexElement?.TabIndex ?? -1;
                bool lit = focus >= 0 && FocusHighlight(SingleComposer);
                Compose();
                if (focus >= 0 && SingleComposer != null && SingleComposer.MaxTabIndex >= 0 && SingleComposer.FocusElement(Math.Min(focus, SingleComposer.MaxTabIndex)))
                    FocusHighlight(SingleComposer, lit);
            }, Math.Max(1, ms));
        }

        static readonly System.Reflection.FieldInfo focusLit = typeof(GuiComposer).GetField("renderFocusHighlight",
            System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Public);
        /// <summary>Whether the composer draws the focus outline (set by the game when Tab is pressed); with a value, sets it.</summary>
        internal static bool FocusHighlight(GuiComposer c, bool? set = null)
        {
            try
            {
                if (focusLit == null || c == null) return false;
                if (set.HasValue) focusLit.SetValue(c, set.Value);
                return (bool)focusLit.GetValue(c);
            }
            catch { return false; }
        }

        /// <summary>The status every tab shows: display, renderer, upscaling, boot layer.</summary>
        internal static string Status()
        {
            var fb = Core.Window?.FramebufferSize ?? default;
            string boot = Installer.IsInstalled ? (Core.IsBoot ? "Boot layer: running" : "Boot layer: restart to start it") : "Boot layer: not installed";
            string line1 = $"Display: {Display.RefreshHz} Hz, {fb.X} x {fb.Y}{(Core.HiDpi ? " (Retina)" : "")}   |   {Metal.MetalSwitch.StatusLine()}   |   {boot}";
            string up = Upscaling.Label(Upscaling.Mode);
            if (Upscaling.Mode == Upscaling.Auto && Temporal.DynamicRes.DynamicOn && Temporal.Temporal.Active) // UX (06): where Auto is now
                up = Temporal.DynamicRes.NativeNow ? "Auto: native" : $"Auto: {Temporal.DynamicRes.EffectiveScale * 100:0}%";
            if (Core.S.TemporalUpscale && Temporal.Final.Unavailable != null) up = "unavailable";
            string line2 = $"Performance fixes: {Fixes.Summary()}   |   Upscaling: {up}";
            if (Core.RetinaBlockedReason != null && Core.S.Retina) line2 += "   |   Retina is off: " + Core.RetinaBlockedReason;
            return line1 + "\n" + line2;
        }

        /// <summary>.macessentials with no arguments: the same, in one compact block for chat.</summary>
        public static string ChatStatus() =>
            $"{Metal.MetalSwitch.StatusLine()}; Metal switch: {Metal.MetalSwitch.SwitchStatus()}\n" +
            $"Upscaling: {Upscaling.Label(Upscaling.Mode)}; Performance fixes: {Fixes.Summary()}; Display: {Display.RefreshHz} Hz\n" +
            $"Build {Core.BuildId}. Settings: Ctrl+F9.";
    }
}
