using System;
using System.Collections.Generic;
using System.Reflection;
using HarmonyLib;
using Vintagestory.API.Client;
using Vintagestory.API.Common;
using Vintagestory.API.Config;
using Vintagestory.Client;

namespace MacDisplay
{
    /// <summary>
    /// The main menu's Credits screen puts its ~450-line contributor list into one GuiElementRichtext, which draws
    /// the whole text into a single Cairo surface and uploads it as one GL texture. At an effective GUI scale of 2
    /// that texture is far taller than GL_MAX_TEXTURE_SIZE (16384 on Apple Silicon), glTexImage2D fails, and the
    /// screen shows an empty black box. This swaps the element InitGui creates for one that lays the text out
    /// exactly as vanilla does, then spreads the laid-out components over several textures of at most ~4096 px
    /// and draws them stacked. Same element, key, bounds and scrolling, so the screen looks and behaves as vanilla.
    /// </summary>
    public static class CreditsFix
    {
        static MethodInfo vanillaAdd, replacementAdd;
        static int replaced;

        public static void Apply(Harmony h)
        {
            try
            {
                vanillaAdd = AccessTools.Method(typeof(GuiComposerHelpers), nameof(GuiComposerHelpers.AddRichtext), new[]
                {
                    typeof(GuiComposer), typeof(string), typeof(CairoFont), typeof(ElementBounds), typeof(Action<LinkTextComponent>), typeof(string)
                });
                replacementAdd = AccessTools.Method(typeof(CreditsFix), nameof(AddCreditsRichtext));
                var target = AccessTools.Method(typeof(GuiScreenCredits), "InitGui");
                if (vanillaAdd == null || replacementAdd == null || target == null)
                {
                    Core.Log("Credits fix not applied: GuiScreenCredits.InitGui or GuiComposerHelpers.AddRichtext not found");
                    return;
                }
                replaced = 0;
                h.Patch(target, transpiler: new HarmonyMethod(typeof(CreditsFix), nameof(Transpiler)));
                Core.Log(replaced > 0
                    ? "Credits screen: contributor list split across several textures"
                    : "Credits fix not applied: no AddRichtext call in GuiScreenCredits.InitGui");
            }
            catch (Exception e)
            {
                Core.Log("Couldn't patch the Credits screen: " + e.Message);
            }
        }

        static IEnumerable<CodeInstruction> Transpiler(IEnumerable<CodeInstruction> instructions)
        {
            foreach (var ins in instructions)
            {
                if (ins.Calls(vanillaAdd))
                {
                    ins.operand = replacementAdd;
                    replaced++;
                }
                yield return ins;
            }
        }

        /// <summary>Same signature and behaviour as GuiComposerHelpers.AddRichtext, but adds a <see cref="TiledRichtext"/>.</summary>
        public static GuiComposer AddCreditsRichtext(GuiComposer composer, string vtmlCode, CairoFont baseFont, ElementBounds bounds,
            Action<LinkTextComponent> didClickLink, string key)
        {
            if (composer.Composed) return composer;
            GuiElement element;
            try
            {
                element = new TiledRichtext(composer.Api, VtmlUtil.Richtextify(composer.Api, vtmlCode, baseFont, didClickLink), bounds);
            }
            catch (Exception e)
            {
                Core.Log("Credits fix fell back to vanilla: " + e.Message);
                return composer.AddRichtext(vtmlCode, baseFont, bounds, didClickLink, key);
            }
            composer.AddInteractiveElement(element, key);
            return composer;
        }

        /// <summary>
        /// A richtext that, when its text is taller than <see cref="TileTarget"/> pixels, keeps only the first slice
        /// of components for its own texture (capped with MaxHeight) and composes the rest into extra textures it
        /// renders below itself. Layout is done once over the whole text, so line positions match vanilla exactly;
        /// each slice's lines are shifted up by a whole number of pixels, so the glyphs land on the same pixels too.
        /// </summary>
        sealed class TiledRichtext : GuiElementRichtext
        {
            const int TileTarget = 4096; // px per texture; safe on any GPU, well under Apple Silicon's 16384
            const int Pad = 4;           // px of slack around each component's line boxes

            readonly RichTextComponentBase[] all;
            readonly List<(GuiElementRichtext el, int top)> extra = new List<(GuiElementRichtext, int)>();

            public TiledRichtext(ICoreClientAPI capi, RichTextComponentBase[] components, ElementBounds bounds)
                : base(capi, components, bounds)
            {
                all = components;
            }

            public override void BeforeCalcBounds()
            {
                Reset();
                base.BeforeCalcBounds(); // lays out the whole text and sets Bounds.fixedHeight to its full height
                try
                {
                    Split();
                }
                catch (Exception e)
                {
                    Core.Log("Credits fix fell back to one texture: " + e.Message);
                    Reset();
                    base.BeforeCalcBounds(); // Split may have shifted lines; lay out again from scratch
                }
            }

            void Reset()
            {
                foreach (var (el, _) in extra) el.Dispose();
                extra.Clear();
                Components = all;
                MaxHeight = int.MaxValue;
            }

            void Split()
            {
                double scale = RuntimeEnv.GUIScale;
                int totalPx = (int)Math.Ceiling(Bounds.fixedHeight * scale);
                if (totalPx <= TileTarget) return;

                // Greedily group components (in layout order) into slices no taller than TileTarget. A component is
                // never cut in two; one taller than TileTarget gets a slice of its own.
                var groups = new List<(int top, int bottom, List<RichTextComponentBase> comps)>();
                var cur = new List<RichTextComponentBase>();
                int curTop = 0, curBottom = 0;
                bool curHasLines = false;
                foreach (var comp in all)
                {
                    var lines = comp.BoundsPerLine;
                    if (lines == null || lines.Length == 0) { cur.Add(comp); continue; }
                    double minY = double.MaxValue, maxY = double.MinValue;
                    foreach (var l in lines) { minY = Math.Min(minY, l.Y); maxY = Math.Max(maxY, l.Y + l.Height); }
                    int cTop = (int)Math.Floor(minY) - Pad, cBottom = (int)Math.Ceiling(maxY) + Pad;

                    if (curHasLines && cBottom - curTop > TileTarget)
                    {
                        groups.Add((curTop, curBottom, cur));
                        cur = new List<RichTextComponentBase>();
                        curTop = Math.Max(0, cTop);
                        curBottom = cBottom;
                    }
                    else
                    {
                        // The first slice is this element's own texture, drawn at the element's origin: keep it at 0.
                        if (groups.Count > 0) curTop = Math.Max(0, Math.Min(curTop, cTop));
                        curBottom = Math.Max(curBottom, cBottom);
                    }
                    cur.Add(comp);
                    curHasLines = true;
                }
                groups.Add((curTop, curBottom, cur));
                if (groups.Count <= 1) return;

                // Build the extra slices first; only then trim this element, so a failure leaves it whole.
                var built = new List<(GuiElementRichtext, int)>();
                try
                {
                    for (int i = 1; i < groups.Count; i++)
                    {
                        var (top, bottom, comps) = groups[i];
                        foreach (var comp in comps)
                        {
                            if (comp.BoundsPerLine == null) continue;
                            foreach (var l in comp.BoundsPerLine) l.Y -= top;
                        }
                        var b = Bounds.CopyOnlySize();
                        b.fixedPaddingX = 0;
                        b.fixedPaddingY = 0;
                        b.fixedHeight = (bottom - top + 0.5) / scale;
                        var el = new GuiElementRichtext(api, comps.ToArray(), b);
                        built.Add((el, top));
                        el.Compose(); // components are already laid out; this only draws and uploads
                    }
                }
                catch
                {
                    foreach (var (el, _) in built) el.Dispose();
                    throw;
                }

                extra.AddRange(built);
                Components = groups[0].comps.ToArray();
                MaxHeight = groups[0].bottom;
            }

            public override void RenderInteractiveElements(float deltaTime)
            {
                base.RenderInteractiveElements(deltaTime);
                if (extra.Count == 0) return;
                int x = (int)Bounds.renderX, y = (int)Bounds.renderY;
                foreach (var (el, top) in extra)
                {
                    var tex = el.richtTextTexture;
                    if (tex == null || tex.TextureId == 0) continue;
                    Render2DTexture(tex.TextureId, (float)x, (float)(y + top), (float)tex.Width, (float)tex.Height, zPos, RenderColor);
                }
            }

            public override void Dispose()
            {
                foreach (var (el, _) in extra) el.Dispose();
                extra.Clear();
                base.Dispose();
            }
        }
    }
}
