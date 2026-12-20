using System;
using System.Collections.Generic;
using System.Linq;
using Vintagestory.API.Client;
using Vintagestory.Client;
using Vintagestory.Client.NoObf;

namespace MacDisplay
{
    public class SettingsDialog : GuiDialog
    {
        public override string ToggleKeyCombinationCode => "macdisplay";

        static readonly float[] Scales = { 1f, 0.875f, 0.75f, 2f / 3f, 0.5f };
        List<string> modeKeys = new List<string>();

        public SettingsDialog(ICoreClientAPI capi) : base(capi) { }

        public override bool TryOpen()
        {
            Compose();
            return base.TryOpen();
        }

        void Compose()
        {
            var S = Core.S;
            const double labelW = 300, ctrlX = 310, ctrlW = 330, rowH = 34;
            double y = 30;

            ElementBounds Label() => ElementBounds.Fixed(0, y + 4, labelW, 25);
            ElementBounds Ctrl(double w = ctrlW) => ElementBounds.Fixed(ctrlX, y, w, 25);

            var bg = ElementBounds.Fill.WithFixedPadding(GuiStyle.ElementToDialogPadding);
            bg.BothSizing = ElementSizing.FitToChildren;
            var dlg = ElementStdBounds.AutosizedMainDialog.WithAlignment(EnumDialogArea.CenterMiddle);
            var font = CairoFont.WhiteSmallText();
            var dim = CairoFont.WhiteDetailText();

            var c = capi.Gui.CreateCompo("macdisplay-settings", dlg)
                .AddShadedDialogBG(bg)
                .AddDialogTitleBar("Mac Essentials", () => TryClose())
                .BeginChildElements(bg);

            c.AddDynamicText(Status(), dim, ElementBounds.Fixed(0, y, labelW + ctrlW + 10, 80), "status");
            y += 90;

            c.AddStaticText("Fullscreen (and F11) opens as", font, Label());
            c.AddDropDown(new[] { "borderless", "native" },
                new[] { "Borderless, whole display", "macOS fullscreen Space (below notch)" },
                S.FullscreenStyle == "native" ? 1 : 0, (code, _) =>
                {
                    S.FullscreenStyle = code;
                    Save();
                    if (ClientSettings.GameWindowMode == 1) Core.ApplyGameMode(1);
                }, Ctrl(), "fsstyle");
            y += rowH;

            c.AddStaticText("Fill the notch area", font, Label());
            c.AddSwitch(on =>
            {
                S.UseNotchArea = on;
                Save();
                if (Core.Mode == WinMode.Borderless) Core.ApplyBorderlessFrame();
                else if (Core.Mode == WinMode.Exclusive) Core.ApplyGameMode(3);
                Core.Defer(300, Core.RefreshSafeArea);
            }, Ctrl(30), "notch");
            y += rowH;

            c.AddStaticText("Keep HUD below the notch", font, Label());
            c.AddSwitch(on => { S.HudBelowNotch = on; Save(); Core.RefreshSafeArea(); }, Ctrl(30), "hud");
            y += rowH;

            c.AddStaticText(Core.ScreenHasNotch ? "Notch padding" : "Top padding (no notch on this display)", font, Label());
            c.AddSlider(v =>
            {
                S.TopPaddingPt = v;
                Save();
                Core.RefreshSafeArea();
                return true;
            }, Ctrl(), "padding");
            y += rowH;

            c.AddStaticText("Retina rendering", font, Label());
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
                else World.Chat("Saved. Retina rendering needs the boot layer (button below), then a restart.");
                Refresh();
            }, Ctrl(30), "retina");
            y += rowH;

            // Render resolution: the game's SSAA factor, shown as the actual pixel size it renders at.
            var fb = Core.Window?.FramebufferSize ?? default;
            // at 1x on a Retina display the framebuffer is the point size: half the panel each way
            string full = !Core.HiDpi && Core.BackingNow > 1.01 ? " (half: Retina is off)" : " (native)";
            var scaleNames = Scales.Select(s => $"{(int)(fb.X * s)} x {(int)(fb.Y * s)}" + (s == 1f ? full : $" ({s * 100:0}%)")).ToList();
            var scaleCodes = Scales.Select(s => s.ToString("0.####")).ToList();
            int scaleIdx = Array.FindIndex(Scales, s => Math.Abs(s - ClientSettings.SSAA) < 0.01f);
            if (scaleIdx < 0)
            {
                scaleCodes.Add(ClientSettings.SSAA.ToString("0.####"));
                scaleNames.Add($"{(int)(fb.X * ClientSettings.SSAA)} x {(int)(fb.Y * ClientSettings.SSAA)} (game setting)");
                scaleIdx = scaleCodes.Count - 1;
            }
            c.AddStaticText("Render resolution", font, Label());
            c.AddDropDown(scaleCodes.ToArray(), scaleNames.ToArray(), scaleIdx, (code, _) =>
            {
                ClientSettings.SSAA = float.Parse(code, System.Globalization.CultureInfo.InvariantCulture);
                (ScreenManager.Platform as ClientPlatformWindows)?.RebuildFrameBuffers();
                Refresh();
            }, Ctrl(), "renderres");
            y += rowH;

            var modes = Core.ListModes();
            modeKeys = modes.Select(Core.ModeKey).ToList();
            var modeNames = modes.Select(m =>
                $"{m.Width} x {m.Height} @ {m.RefreshRate} Hz" + (Core.ScreenHasNotch && Math.Abs((double)m.Width / m.Height - 1.6) < 0.01 ? " (below notch)" : "")).ToList();
            modeKeys.Insert(0, "");
            modeNames.Insert(0, "Largest available");
            int modeIdx = Math.Max(0, modeKeys.IndexOf(S.ExclusiveMode));
            c.AddStaticText("Exclusive fullscreen mode", font, Label());
            c.AddDropDown(modeKeys.ToArray(), modeNames.ToArray(), modeIdx, (code, _) =>
            {
                S.ExclusiveMode = code;
                Save();
                if (Core.Mode == WinMode.Exclusive) Core.ApplyGameMode(3);
            }, Ctrl(), "exclusive");
            y += rowH + 6;

            c.AddStaticText("Exclusive mode is the game's \"Fullscreen + Always on top\" setting. It switches the display's resolution, so tabbing out is slower.",
                dim, ElementBounds.Fixed(0, y, labelW + ctrlW + 10, 40));
            y += 48;

            c.AddStaticText("Performance and fixes", CairoFont.WhiteSmallishText(), ElementBounds.Fixed(0, y, labelW + ctrlW + 10, 30));
            y += 36;
            c.AddStaticText("Faster chunk loading", font, Label());
            c.AddSwitch(on => { S.FastChunkUploads = on; Save(); }, Ctrl(30), "chunkup");
            y += rowH;
            c.AddStaticText("Faster animated creatures", font, Label());
            c.AddSwitch(on => { S.FastUniformUploads = on; Save(); }, Ctrl(30), "uboup");
            y += rowH;
            c.AddStaticText("Repair shaders macOS rejects", font, Label());
            c.AddSwitch(on => { S.FixShaders = on; Save(); ShaderRepair.Reload(); }, Ctrl(30), "shaders");
            y += rowH;
            c.AddStaticText("Lighter terrain shaders", font, Label());
            c.AddSwitch(on => { S.TrimChunkShaders = on; Save(); ShaderRepair.Reload(); }, Ctrl(30), "trim");
            y += rowH;
            c.AddStaticText("Mouse and scroll fixes", font, Label());
            c.AddSwitch(on => { S.InputFixes = on; Save(); }, Ctrl(30), "input");
            y += rowH;
            c.AddStaticText("Game keys beat macOS shortcuts", font, Label());
            c.AddSwitch(on => { S.BlockMacShortcuts = on; Save(); ShortcutGuard.Refresh(force: true); }, Ctrl(30), "shortcuts");
            y += rowH;
            c.AddStaticText("Mod update messages in chat", font, Label());
            c.AddSwitch(on => { S.CheckModUpdates = on; Save(); }, Ctrl(30), "modupdates");
            y += rowH;
            if (FarseerCull.Available) // only with the Farseer mod installed
            {
                c.AddStaticText("Farseer: draw only what's on screen", font, Label());
                c.AddSwitch(on => { S.CullFarseer = on; Save(); }, Ctrl(30), "farseer");
                y += rowH;
            }
            y += 6;

            bool installed = Installer.IsInstalled;
            c.AddSmallButton(installed ? "Remove boot layer" : "Install boot layer", () =>
            {
                bool nowInstalled = Installer.IsInstalled;
                string msg = nowInstalled ? Installer.Uninstall() : Installer.Install(World.BootBytes);
                S.BootWanted = !nowInstalled && Installer.IsInstalled;
                Save();
                World.Chat(msg);
                Refresh();
                return true;
            }, ElementBounds.Fixed(0, y, 200, 30), EnumButtonStyle.Normal, "boot");
            c.AddSmallButton("Close", () => TryClose(), ElementBounds.Fixed(labelW + ctrlW + 10 - 100, y, 100, 30),
                EnumButtonStyle.Normal, "close");

            SingleComposer = c.EndChildElements().Compose();
            SingleComposer.GetSwitch("notch").On = S.UseNotchArea;
            SingleComposer.GetSwitch("hud").On = S.HudBelowNotch;
            SingleComposer.GetSwitch("retina").On = S.Retina;
            SingleComposer.GetSwitch("chunkup").On = S.FastChunkUploads;
            SingleComposer.GetSwitch("uboup").On = S.FastUniformUploads;
            SingleComposer.GetSwitch("shaders").On = S.FixShaders;
            SingleComposer.GetSwitch("trim").On = S.TrimChunkShaders;
            SingleComposer.GetSwitch("input").On = S.InputFixes;
            SingleComposer.GetSwitch("shortcuts").On = S.BlockMacShortcuts;
            SingleComposer.GetSwitch("modupdates").On = S.CheckModUpdates;
            if (FarseerCull.Available) SingleComposer.GetSwitch("farseer").On = S.CullFarseer;
            var pad = SingleComposer.GetSlider("padding");
            pad.OnSliderTooltip = PaddingText;
            pad.OnSliderRestingText = PaddingText;
            pad.ShowTextWhenResting = true;
            pad.SetValues(Math.Clamp(S.TopPaddingPt, -1, 80), -1, 80, 1);
        }

        static string PaddingText(int v) =>
            v < 0 ? (Core.ScreenHasNotch ? $"Auto ({Core.NotchInsetPt:0} pt, the notch)" : "Auto (none)") : $"{v} pt";

        static void Save() => Core.S.Save(Core.DataPath);

        void Refresh()
        {
            capi.Event.RegisterCallback(_ => { if (IsOpened()) Compose(); }, 300);
        }

        static string Status()
        {
            string boot = Installer.IsInstalled
                ? (Core.IsBoot ? "Boot layer: installed and running." : "Boot layer: installed, restart the game to start it.")
                : "Boot layer: not installed (window modes work, Retina needs it).";
            if (Core.RetinaBlockedReason != null) boot += "\nRetina is off: " + Core.RetinaBlockedReason + ".";
            return "Now: " + Core.Describe() + "\n" + boot;
        }
    }
}
