using System;
using OpenTK.Graphics.OpenGL;

namespace MacDisplay.Temporal
{
    // The motion target "C4" on Primary, as raw GL with no game types, so the Frame harness runs this exact
    // code on a framebuffer shaped like Primary. Frame.cs decides when each call is made.
    //
    // C4 is RGBA16F at colour attachment 4 and draw buffer 4 (Mefx.MotionLocation). Draw buffers 2 and 3 are the
    // game's gNormal and gPosition when SSAO is on and GL_NONE otherwise, so the injected shaders' location 4 always
    // lands on C4. Three rules keep its contents what the shaders wrote:
    //  - cleared to (0,0,0,0) with the rest of Primary;
    //  - never blended: the game's glBlendFunc calls set every draw buffer, so buffer 4 is put back to ONE, ZERO
    //    after each of them (under SRC_ALPHA blending an A = 0 write would change nothing);
    //  - the transparent compose may only raise B (reactive): colour mask B only, blend equation MAX.
    internal static class MotionTarget
    {
        const int Index = Mefx.MotionLocation;

        static readonly DrawBuffersEnum[] WithSsao =
        {
            DrawBuffersEnum.ColorAttachment0, DrawBuffersEnum.ColorAttachment1, DrawBuffersEnum.ColorAttachment2,
            DrawBuffersEnum.ColorAttachment3, DrawBuffersEnum.ColorAttachment4,
        };
        static readonly DrawBuffersEnum[] WithoutSsao =
        {
            DrawBuffersEnum.ColorAttachment0, DrawBuffersEnum.ColorAttachment1, DrawBuffersEnum.None,
            DrawBuffersEnum.None, DrawBuffersEnum.ColorAttachment4,
        };
        // what the game itself sets (SetupDefaultFrameBuffers IL_04cd/04ef, RenderFinalComposition IL_02c2/02e1)
        static readonly DrawBuffersEnum[] GameSsao =
        {
            DrawBuffersEnum.ColorAttachment0, DrawBuffersEnum.ColorAttachment1, DrawBuffersEnum.ColorAttachment2, DrawBuffersEnum.ColorAttachment3,
        };
        static readonly DrawBuffersEnum[] GameNoSsao = { DrawBuffersEnum.ColorAttachment0, DrawBuffersEnum.ColorAttachment1 };

        /// <summary>Creates the texture, attaches it to the framebuffer and sets the draw buffers. Leaves the
        /// framebuffer and texture bindings as it found them. 0 on failure, with the framebuffer as the game made it.</summary>
        public static int Create(int fboId, int width, int height, bool ssao, out string error)
        {
            error = null;
            GL.GetInteger(GetPName.MaxDrawBuffers, out int maxDraw);
            GL.GetInteger(GetPName.MaxColorAttachments, out int maxAttach);
            if (maxDraw <= Index || maxAttach <= Index) { error = $"this GL has {maxDraw} draw buffers and {maxAttach} colour attachments"; return 0; }

            GL.GetInteger(GetPName.TextureBinding2D, out int prevTex);
            GL.GetInteger(GetPName.DrawFramebufferBinding, out int prevDraw);
            GL.GetInteger(GetPName.ReadFramebufferBinding, out int prevRead);

            int tex = GL.GenTexture();
            GL.BindTexture(TextureTarget.Texture2D, tex);
            if (!C4FormatOf(CostSwitch.C4Format, out int ifmt, out PixelFormat pf, out PixelType pt)) { ifmt = Mefx.MotionInternalFormat; pf = PixelFormat.Rgba; pt = PixelType.HalfFloat; }
            GL.TexImage2D(TextureTarget.Texture2D, 0, (PixelInternalFormat)ifmt, width, height, 0, pf, pt, IntPtr.Zero);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMinFilter, (int)TextureMinFilter.Nearest);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMagFilter, (int)TextureMagFilter.Nearest);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapS, (int)TextureWrapMode.ClampToEdge);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapT, (int)TextureWrapMode.ClampToEdge);

            GL.BindFramebuffer(FramebufferTarget.Framebuffer, fboId);
            // cost switch: the texture exists (the resolve reads it, cleared) but Primary stays the game's
            if (!CostSwitch.NoC4) GL.FramebufferTexture2D(FramebufferTarget.Framebuffer, (FramebufferAttachment)Mefx.MotionAttachmentEnum, TextureTarget.Texture2D, tex, 0);
            DrawBuffers(ssao);
            var status = GL.CheckFramebufferStatus(FramebufferTarget.Framebuffer);
            if (status != FramebufferErrorCode.FramebufferComplete)
            {
                GL.FramebufferTexture2D(FramebufferTarget.Framebuffer, (FramebufferAttachment)Mefx.MotionAttachmentEnum, TextureTarget.Texture2D, 0, 0);
                GameDrawBuffers(ssao);
                GL.DeleteTexture(tex);
                tex = 0;
                error = "Primary is not complete with the motion target: " + status;
            }
            else if (!CostSwitch.NoC4)
            {
                ResetBlend();
                Clear();
            }
            else
            {
                // cleared once through a framebuffer of its own, so that the resolve reads "from depth, reactive 0"
                int tmp = GL.GenFramebuffer();
                GL.BindFramebuffer(FramebufferTarget.Framebuffer, tmp);
                GL.FramebufferTexture2D(FramebufferTarget.Framebuffer, FramebufferAttachment.ColorAttachment0, TextureTarget.Texture2D, tex, 0);
                GL.DrawBuffer(DrawBufferMode.ColorAttachment0);
                GL.ClearBuffer(ClearBuffer.Color, 0, Mefx.MotionClear);
                GL.BindFramebuffer(FramebufferTarget.Framebuffer, 0);
                GL.DeleteFramebuffer(tmp);
            }

            GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, prevDraw);
            GL.BindFramebuffer(FramebufferTarget.ReadFramebuffer, prevRead);
            GL.BindTexture(TextureTarget.Texture2D, prevTex);
            return tex;
        }

        /// <summary>Measuring cost test: the internal format, format and type for a C4 format code.</summary>
        public static bool C4FormatOf(string code, out int internalFormat, out PixelFormat format, out PixelType type)
        {
            format = PixelFormat.Rgba; type = PixelType.HalfFloat;
            switch (code)
            {
                case "rgba16f": internalFormat = 0x881A; return true;
                case "rg16f": internalFormat = 0x822F; format = PixelFormat.Rg; return true;
                case "r32f": internalFormat = 0x822E; format = PixelFormat.Red; type = PixelType.Float; return true;
                case "rgba8": internalFormat = 0x8058; type = PixelType.UnsignedByte; return true;
                case "rg8": internalFormat = 0x822B; format = PixelFormat.Rg; type = PixelType.UnsignedByte; return true;
                case "r8": internalFormat = 0x8229; format = PixelFormat.Red; type = PixelType.UnsignedByte; return true;
                default: internalFormat = 0; return false;
            }
        }

        /// <summary>Primary's draw buffers with C4 at index 4 (Primary must be bound).</summary>
        public static void DrawBuffers(bool ssao)
        {
            if (CostSwitch.NoC4) { GameDrawBuffers(ssao); return; }
            GL.DrawBuffers(5, ssao ? WithSsao : WithoutSsao);
        }

        /// <summary>Primary's draw buffers as the game sets them, without C4.</summary>
        public static void GameDrawBuffers(bool ssao)
        {
            if (ssao) GL.DrawBuffers(4, GameSsao);
            else GL.DrawBuffers(2, GameNoSsao);
        }

        /// <summary>Clears C4 to "no reactive, derive the motion from depth" (Primary must be bound).</summary>
        public static void Clear()
        {
            if (!CostSwitch.NoC4) GL.ClearBuffer(ClearBuffer.Color, Index, Mefx.MotionClear);
        }

        /// <summary>After the game set a blend function for every draw buffer: buffer 4 writes what the shader wrote.</summary>
        public static void NeverBlend()
        {
            if (!CostSwitch.NoC4) GL.BlendFunc(Index, BlendingFactorSrc.One, BlendingFactorDest.Zero);
        }

        /// <summary>Buffer 4's own state back to normal: all channels written, no blending.</summary>
        public static void ResetBlend()
        {
            GL.ColorMask(Index, true, true, true, true);
            GL.BlendEquation(Index, BlendEquationMode.FuncAdd);
            GL.BlendFunc(Index, BlendingFactorSrc.One, BlendingFactorDest.Zero);
        }

        /// <summary>Before the transparent compose draws (blending is on, the game's glBlendFunc has just been set for
        /// every buffer). With the injected compose shader, which writes its coverage to B, only B is written and only
        /// raised. With the game's own compose shader, which writes nothing defined to location 4, C4 is left alone.</summary>
        public static void ComposeBegin(bool composeWritesReactive)
        {
            if (CostSwitch.NoC4) return;
            if (composeWritesReactive)
            {
                GL.ColorMask(Index, false, false, true, false);
                GL.BlendEquation(Index, BlendEquationMode.Max);
                GL.BlendFunc(Index, BlendingFactorSrc.One, BlendingFactorDest.One);
            }
            else GL.ColorMask(Index, false, false, false, false);
        }

        /// <summary>After the transparent compose.</summary>
        public static void ComposeEnd() => ResetBlend();

        public static void Delete(int tex)
        {
            if (tex != 0) GL.DeleteTexture(tex);
        }
    }
}
