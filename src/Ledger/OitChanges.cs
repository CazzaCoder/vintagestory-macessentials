using System;
using System.Collections.Generic;
using System.Reflection;
using HarmonyLib;
using OpenTK.Graphics.OpenGL;
using Vintagestory.API.Client;
using Vintagestory.Client.NoObf;

namespace MacDisplay.Ledger
{
    /// <summary>
    /// The transparent (OIT) pass and its compose. On Apple's GPUs each framebuffer bind is a render pass that loads
    /// and stores every attachment it has (Apple's GL and the Metal renderer alike); these keep the pass whole and
    /// small. Ledger rows 1, 2 and 5 (cloudearly, compose2, oitdb6; composeskip is the shader half of compose2).
    /// </summary>
    public static class OitChanges
    {
        // ------------------------------------------------------------ cloudearly
        // FluffyClouds.CloudRendererMap draws the 40x40 cloud-density map (its own framebuffer, then binds back) in the
        // OIT stage, after the Transparent framebuffer was bound and cleared: that splits the transparent pass in two,
        // so all six attachments are stored and loaded once more. Drawn just before the Transparent bind instead: same
        // frame, same inputs (player position, weather, dt), so the same map; the OIT draws come after it either way.
        internal static MethodInfo CloudRender;
        static object cloudMap; static float cloudDt; static long seenFrame = -10;
        static bool inEarly, drewEarly;

        public static void Reset() { cloudMap = null; drewEarly = false; seenFrame = -10; }

        internal static bool CloudPrefix(object __instance, float __0, EnumRenderStage __1)
        {
            if (__1 != EnumRenderStage.OIT || inEarly) return true;
            cloudMap = __instance; cloudDt = __0; seenFrame = Ledger.Frame;
            if (!drewEarly) return true;
            drewEarly = false;
            return false; // already drawn this frame, just before the Transparent bind
        }

        internal static void BeforeTransparent()
        {
            drewEarly = false;
            // only with the renderer seen in the last frame (a new world brings a new instance)
            if (!Ledger.Live("cloudearly") || cloudMap == null || Ledger.Frame - seenFrame > 1) return;
            inEarly = true;
            try { CloudRender.Invoke(cloudMap, new object[] { cloudDt, EnumRenderStage.OIT }); drewEarly = true; }
            catch (Exception e) { Ledger.Fail("cloudearly", e); }
            finally { inEarly = false; }
        }

        // ------------------------------------------------------------ oitdb6
        // The game binds Transparent with 3 draw buffers and clears them, then 5 more, then draws: with all six
        // enabled from the bind the clears and draws merge into one pass (every buffer still holds its clear value
        // before the first draw; the game sets the draw buffers it draws with itself).
        static readonly DrawBuffersEnum[] six =
        {
            DrawBuffersEnum.ColorAttachment0, DrawBuffersEnum.ColorAttachment1, DrawBuffersEnum.ColorAttachment2,
            DrawBuffersEnum.ColorAttachment3, DrawBuffersEnum.ColorAttachment4, DrawBuffersEnum.ColorAttachment5,
        };

        internal static void AfterTransparent()
        {
            if (!Ledger.Live("oitdb6")) return;
            var tr = Ledger.Platform?.FrameBuffers?[(int)EnumFrameBuffer.Transparent];
            if (tr?.ColorTextureIds == null || tr.ColorTextureIds.Length != 6) return; // not the layout this was written for
            GL.DrawBuffers(6, six);
        }

        // ------------------------------------------------------------ compose2
        // MergeTransparentRenderPass binds the whole Primary framebuffer (4 colour targets + depth) to blend the
        // transparent result over colour 0 and 1; it doesn't test depth and the compose shader writes only outputs 0
        // and 1. Drawing into a framebuffer that holds just those two textures gives the same two textures, without
        // loading and storing the G-buffer and depth. Same draw, same shader, same blend; the game's Primary
        // framebuffer is bound again afterwards, as the game leaves it.
        static int composeFbo, composeTex0, composeTex1, composeMotion;
        // FINAL's fix: the game's Primary framebuffer the compose framebuffer was made for. A rebuild (resolution change,
        // the upscaler switching on or off, the A/B key) makes new textures that can get the very same GL names, so the
        // ids alone can't tell: the cached framebuffer kept the deleted textures and the transparent pass was lost.
        static FrameBufferRef composeFor;
        static readonly DrawBuffersEnum[] withMotion = MotionDrawBuffers();
        static DrawBuffersEnum[] MotionDrawBuffers()
        {
            var b = new DrawBuffersEnum[Temporal.Mefx.MotionLocation + 1];
            for (int i = 0; i < b.Length; i++) b[i] = DrawBuffersEnum.None;
            b[0] = DrawBuffersEnum.ColorAttachment0; b[1] = DrawBuffersEnum.ColorAttachment1;
            b[Temporal.Mefx.MotionLocation] = DrawBuffersEnum.ColorAttachment0 + Temporal.Mefx.MotionLocation;
            return b;
        }
        static readonly DrawBuffersEnum[] two = { DrawBuffersEnum.ColorAttachment0, DrawBuffersEnum.ColorAttachment1 };
        static MethodInfo fullscreen, keepVw;

        internal static bool MergePrefix(ClientPlatformWindows __instance, MeshRef ___screenQuad, List<FrameBufferRef> ___frameBuffers, bool ___OffscreenBuffer)
        {
            if (!___OffscreenBuffer || !Ledger.Live("compose2")) return true;
            try
            {
                var prim = ___frameBuffers[0]; var tr = ___frameBuffers[1];
                if (prim?.ColorTextureIds == null || prim.ColorTextureIds.Length < 2 || tr?.ColorTextureIds == null || tr.ColorTextureIds.Length < 3) return true;
                fullscreen ??= AccessTools.Method(typeof(ClientPlatformWindows), "RenderFullscreenTriangle");
                keepVw ??= AccessTools.PropertySetter(typeof(ClientPlatformWindows), "CurrentFrameBufferKeepVw");
                if (fullscreen == null || keepVw == null) return true;
                if (composeFbo == 0 || !ReferenceEquals(composeFor, prim) || composeTex0 != prim.ColorTextureIds[0] || composeTex1 != prim.ColorTextureIds[1])
                {
                    if (composeFbo == 0) composeFbo = GL.GenFramebuffer();
                    GL.BindFramebuffer(FramebufferTarget.Framebuffer, composeFbo);
                    GL.FramebufferTexture2D(FramebufferTarget.Framebuffer, FramebufferAttachment.ColorAttachment0, TextureTarget.Texture2D, prim.ColorTextureIds[0], 0);
                    GL.FramebufferTexture2D(FramebufferTarget.Framebuffer, FramebufferAttachment.ColorAttachment1, TextureTarget.Texture2D, prim.ColorTextureIds[1], 0);
                    var st = GL.CheckFramebufferStatus(FramebufferTarget.Framebuffer);
                    composeTex0 = prim.ColorTextureIds[0]; composeTex1 = prim.ColorTextureIds[1]; composeFor = prim;
                    composeMotion = -1; // the motion texture is rebuilt with Primary (and may reuse its name too): attach again
                    if (st != FramebufferErrorCode.FramebufferComplete)
                    {
                        Core.Log("Render optimisations: compose framebuffer incomplete (" + st + "); compose2 off");
                        keepVw.Invoke(__instance, new object[] { prim });
                        throw new InvalidOperationException("compose framebuffer " + st);
                    }
                }
                else GL.BindFramebuffer(FramebufferTarget.Framebuffer, composeFbo);
                // With temporal upscaling, Primary also carries the motion target (C4) and the upscaler's compose writes
                // the OIT coverage into its B channel (MAX blend, other channels masked): attach it here too and set
                // the same per-buffer state the upscaler sets around the game's compose (Frame.ComposePrefix/MergePostfix).
                int motion = Temporal.Temporal.Active ? Temporal.FrameState.MotionTex : 0;
                if (motion != composeMotion)
                {
                    GL.FramebufferTexture2D(FramebufferTarget.Framebuffer, (FramebufferAttachment)Temporal.Mefx.MotionAttachmentEnum, TextureTarget.Texture2D, motion, 0);
                    composeMotion = motion;
                }
                if (motion != 0) GL.DrawBuffers(withMotion.Length, withMotion); else GL.DrawBuffers(2, two);
                GL.Viewport(0, 0, prim.Width, prim.Height);
                GL.Disable(EnableCap.DepthTest);
                GL.Enable(EnableCap.Blend);
                GL.BlendFunc(BlendingFactor.SrcAlpha, BlendingFactor.OneMinusSrcAlpha);
                var sp = ShaderPrograms.Transparentcompose;
                sp.Use();
                sp.Revealage2D = tr.ColorTextureIds[1];
                sp.Accumulation2D = tr.ColorTextureIds[0];
                sp.InGlow2D = tr.ColorTextureIds[2];
                if (motion != 0)
                {
                    bool injected = false;
                    try { injected = Temporal.ShaderInject.FamilyOf(sp.ProgramId) == Temporal.Family.Compose; } catch { }
                    Temporal.MotionTarget.ComposeBegin(injected);
                }
                fullscreen.Invoke(__instance, new object[] { ___screenQuad });
                if (motion != 0) Temporal.MotionTarget.ComposeEnd();
                sp.Stop();
                keepVw.Invoke(__instance, new object[] { prim }); // the AfterOIT stage draws into Primary, as after the game's merge
                return false;
            }
            catch (Exception e) { Ledger.Fail("compose2", e); return true; }
        }
    }
}
