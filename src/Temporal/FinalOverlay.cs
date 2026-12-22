using System;
using OpenTK.Graphics.OpenGL;

namespace MacDisplay.Temporal
{
    /// <summary>What the game's final pass would have drawn on top of the picture this frame (captured by Final).</summary>
    public struct OverlayValues
    {
        public float Frost, Damage, DamageSide, Glitch, WindWaveCounter;
        /// <summary>final stopped before ColorGrade: the overlay runs the grade (with the glitch) too.</summary>
        public bool DeferGrade;
        // ColorGrade's uniforms as final had them (only used with DeferGrade)
        public float Gamma, Brightness, Contrast, Sepia, ExtraGamma, MinLight, MaxLight, MinSat, MaxSat;

        /// <summary>final.fsh's own defaults for the uniforms that have one (extraGamma, minlight..maxsat).</summary>
        public void GradeDefaults()
        {
            Gamma = 0; Brightness = 0; Contrast = 0; Sepia = 0;
            ExtraGamma = 1; MinLight = 0; MaxLight = 1; MinSat = 0; MaxSat = 1;
        }
    }

    // The GL side of the overlay pass: draws mefx-overlay.fsh over the picture in the bound draw
    // framebuffer (the window, after the upscaled picture is in it). The pass needs the picture as its input, and the
    // window can't be sampled, so it is first copied (glBlitFramebuffer, 1:1) into a texture of the window's size.
    // That copy and the pass only happen on frames with an overlay. No game types: the harness runs this file as is.
    // Every piece of GL state it changes is put back (PrepareGlState, plus the read framebuffer binding).
    public static class FinalOverlay
    {
        static int program, vao, copyTex, copyFbo, copyW, copyH;
        static bool tried;
        static string failure;
        static int uScene, uDefer, uInvFrame, uGamma, uBright, uContrast, uSepia, uDamage, uDamageSide, uFrost, uExtraGamma,
            uWind, uGlitch, uMinLight, uMaxLight, uMinSat, uMaxSat;
        static readonly PrepareGlState st = new PrepareGlState();
        public static long Drawn, Copies;

        /// <summary>Why the pass is unavailable (null when it is, or has not been tried).</summary>
        public static string Failure => failure;

        static string source;
        /// <summary>The assembled shader (FinalSource.Assemble). Another text than before drops the program (GL thread).</summary>
        public static string Source
        {
            get => source;
            set { if (source == value) return; if (source != null) Dispose(); source = value; }
        }

        /// <summary>Compiles the program the first time (render thread). False if it can't be used.</summary>
        public static bool EnsureProgram()
        {
            if (program != 0) return true;
            if (tried) return false;
            tried = true;
            try
            {
                program = Prepare.CompileProgramText("mefx-fullscreen.vsh", "mefx-overlay.fsh", source, null, out string log);
                if (program == 0) { failure = log ?? "the overlay shader did not compile"; return false; }
                int L(string n) => GL.GetUniformLocation(program, n);
                uScene = L("mefx_scene"); uDefer = L("mefx_deferGrade"); uInvFrame = L("invFrameSize");
                uGamma = L("gammaLevel"); uBright = L("brightnessLevel"); uContrast = L("contrastLevel"); uSepia = L("sepiaLevel");
                uDamage = L("damageVignetting"); uDamageSide = L("damageVignettingSide"); uFrost = L("frostVignetting");
                uExtraGamma = L("extraGamma"); uWind = L("windWaveCounter"); uGlitch = L("glitchEffectStrength");
                uMinLight = L("minlight"); uMaxLight = L("maxlight"); uMinSat = L("minsat"); uMaxSat = L("maxsat");
                vao = GL.GenVertexArray();
                return true;
            }
            catch (Exception e) { failure = e.Message; program = 0; return false; }
        }

        /// <summary>Draws the overlay over the bound draw framebuffer's picture, at outW x outH from (0, 0).</summary>
        public static bool Draw(in OverlayValues v, int outW, int outH)
        {
            if (outW <= 0 || outH <= 0 || !EnsureProgram()) return false;
            GL.GetInteger(GetPName.ReadFramebufferBinding, out int readFb);
            st.Save(1, 1, true);
            try
            {
                st.SetForFullscreenPass();
                GL.GetInteger(GetPName.DrawFramebufferBinding, out int target);
                if (!CopyFrom(target, outW, outH)) return false;

                GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, target);
                GL.Viewport(0, 0, outW, outH);
                GL.UseProgram(program);
                GL.Uniform1(uScene, 0);
                GL.Uniform1(uDefer, v.DeferGrade ? 1 : 0);
                GL.Uniform2(uInvFrame, 1f / outW, 1f / outH);
                GL.Uniform1(uFrost, v.Frost);
                GL.Uniform1(uDamage, v.Damage);
                GL.Uniform1(uDamageSide, v.DamageSide);
                GL.Uniform1(uGlitch, v.DeferGrade ? v.Glitch : 0f);
                GL.Uniform1(uWind, v.WindWaveCounter);
                GL.Uniform1(uGamma, v.Gamma);
                GL.Uniform1(uBright, v.Brightness);
                GL.Uniform1(uContrast, v.Contrast);
                GL.Uniform1(uSepia, v.Sepia);
                GL.Uniform1(uExtraGamma, v.ExtraGamma);
                GL.Uniform1(uMinLight, v.MinLight);
                GL.Uniform1(uMaxLight, v.MaxLight);
                GL.Uniform1(uMinSat, v.MinSat);
                GL.Uniform1(uMaxSat, v.MaxSat);
                GL.ActiveTexture(TextureUnit.Texture0);
                GL.BindTexture(TextureTarget.TextureRectangle, 0);
                GL.BindTexture(TextureTarget.Texture2D, copyTex);
                GL.BindSampler(0, 0);
                GL.BindVertexArray(vao);
                GL.DrawArrays(PrimitiveType.Triangles, 0, 3);
                Drawn++;
                return true;
            }
            finally
            {
                st.Restore();
                GL.BindFramebuffer(FramebufferTarget.ReadFramebuffer, readFb);
            }
        }

        /// <summary>Copies the bound draw framebuffer's picture (outW x outH) into the copy texture and returns it (0 on
        /// failure). For the rift, which samples "Primary" with window coordinates: given this texture, it sees the
        /// picture on screen. The texture stays valid until the next Draw or Copy.</summary>
        public static int CopyCurrent(int outW, int outH)
        {
            if (outW <= 0 || outH <= 0) return 0;
            GL.GetInteger(GetPName.ReadFramebufferBinding, out int readFb);
            GL.GetInteger(GetPName.DrawFramebufferBinding, out int target);
            bool scissor = GL.IsEnabled(EnableCap.ScissorTest);
            var mask = new bool[4];
            GL.GetBoolean(GetIndexedPName.ColorWritemask, 0, mask);
            try
            {
                if (scissor) GL.Disable(EnableCap.ScissorTest);
                if (!(mask[0] && mask[1] && mask[2] && mask[3])) GL.ColorMask(0, true, true, true, true);
                return CopyFrom(target, outW, outH) ? copyTex : 0;
            }
            finally
            {
                if (!(mask[0] && mask[1] && mask[2] && mask[3])) GL.ColorMask(0, mask[0], mask[1], mask[2], mask[3]);
                if (scissor) GL.Enable(EnableCap.ScissorTest);
                GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, target);
                GL.BindFramebuffer(FramebufferTarget.ReadFramebuffer, readFb);
            }
        }

        /// <summary>source → copy texture, 1:1. Leaves the copy framebuffer bound for drawing. Scissor off and colour
        /// mask open are the caller's (glBlitFramebuffer obeys both).</summary>
        static bool CopyFrom(int source, int w, int h)
        {
            if (!EnsureCopy(w, h)) return false;
            GL.BindFramebuffer(FramebufferTarget.ReadFramebuffer, source);
            GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, copyFbo);
            GL.BlitFramebuffer(0, 0, w, h, 0, 0, w, h, ClearBufferMask.ColorBufferBit, BlitFramebufferFilter.Nearest);
            Copies++;
            return true;
        }

        static bool EnsureCopy(int w, int h)
        {
            if (copyTex != 0 && copyW == w && copyH == h) return true;
            FreeCopy();
            GL.GetInteger(GetPName.ActiveTexture, out int active);
            GL.ActiveTexture(TextureUnit.Texture0);
            GL.GetInteger(GetPName.TextureBinding2D, out int bound);
            copyTex = GL.GenTexture();
            GL.BindTexture(TextureTarget.Texture2D, copyTex);
            GL.TexImage2D(TextureTarget.Texture2D, 0, PixelInternalFormat.Rgba8, w, h, 0, PixelFormat.Rgba, PixelType.UnsignedByte, IntPtr.Zero);
            // nearest, as the game's Primary colour at Resolution <= 100% (the rift samples it with texture())
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMinFilter, (int)All.Nearest);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMagFilter, (int)All.Nearest);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapS, (int)All.ClampToEdge);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapT, (int)All.ClampToEdge);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMaxLevel, 0);
            GL.BindTexture(TextureTarget.Texture2D, bound);
            GL.ActiveTexture((TextureUnit)active);

            GL.GetInteger(GetPName.DrawFramebufferBinding, out int drawFb);
            copyFbo = GL.GenFramebuffer();
            GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, copyFbo);
            GL.FramebufferTexture2D(FramebufferTarget.DrawFramebuffer, FramebufferAttachment.ColorAttachment0, TextureTarget.Texture2D, copyTex, 0);
            GL.DrawBuffer(DrawBufferMode.ColorAttachment0);
            var status = GL.CheckFramebufferStatus(FramebufferTarget.DrawFramebuffer);
            GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, drawFb);
            if (status != FramebufferErrorCode.FramebufferComplete)
            {
                failure = "the copy framebuffer is incomplete (" + status + ")";
                FreeCopy();
                return false;
            }
            copyW = w; copyH = h;
            return true;
        }

        static void FreeCopy()
        {
            if (copyFbo != 0) GL.DeleteFramebuffer(copyFbo);
            if (copyTex != 0) GL.DeleteTexture(copyTex);
            copyFbo = copyTex = copyW = copyH = 0;
        }

        /// <summary>Frees everything (the feature was switched off). The next Draw sets up again.</summary>
        public static void Dispose()
        {
            try
            {
                FreeCopy();
                if (program != 0) GL.DeleteProgram(program);
                if (vao != 0) GL.DeleteVertexArray(vao);
            }
            catch { }
            program = vao = 0;
            tried = false;
            failure = null;
        }

        public static bool HasResources => program != 0 || copyTex != 0;
    }
}
