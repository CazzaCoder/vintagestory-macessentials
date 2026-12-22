using System;
using System.Collections.Generic;
using OpenTK.Graphics.OpenGL;
using Vintagestory.API.Client;
using Vintagestory.Client.NoObf;

namespace MacDisplay.Ledger
{
    /// <summary>
    /// Post-processing: SSAO depth taps (ssaoz), the bloom bright pass (fbhalf) and the luma copy before FXAA
    /// (noluma). Each GL part runs only while the program it goes with was linked with its shader edit
    /// (LedgerShaders.Holds), so the two halves can't disagree.
    /// </summary>
    public static class PostChanges
    {
        static List<FrameBufferRef> Fbs => Ledger.Platform?.FrameBuffers;

        internal static void FrameStart()
        {
            if (lumaSwapped) LumaRestore(); // the blit didn't run last frame (left the world, a menu): put it back
            FbHalfRestore();
        }

        // ------------------------------------------------------------ fullscreen helper (own program, no vertex input)
        static int vao;
        static int MakeProgram(string fs)
        {
            const string vs = "#version 330 core\nvoid main(){ float x = -1.0 + float((gl_VertexID & 1) << 2); float y = -1.0 + float((gl_VertexID & 2) << 1); gl_Position = vec4(x, y, 0, 1); }\n";
            int v = GL.CreateShader(ShaderType.VertexShader); GL.ShaderSource(v, vs); GL.CompileShader(v);
            int f = GL.CreateShader(ShaderType.FragmentShader); GL.ShaderSource(f, fs); GL.CompileShader(f);
            int p = GL.CreateProgram(); GL.AttachShader(p, v); GL.AttachShader(p, f); GL.LinkProgram(p);
            GL.GetProgram(p, GetProgramParameterName.LinkStatus, out int ok);
            GL.DeleteShader(v); GL.DeleteShader(f);
            if (ok == 0) throw new InvalidOperationException("helper program didn't link: " + GL.GetProgramInfoLog(p));
            if (vao == 0) vao = GL.GenVertexArray();
            return p;
        }

        static void Fullscreen(int prog, int fbo, int w, int h, int tex0)
        {
            GL.GetInteger(GetPName.CurrentProgram, out int oldProg);
            GL.GetInteger(GetPName.VertexArrayBinding, out int oldVao);
            GL.GetInteger(GetPName.ActiveTexture, out int oldUnit);
            bool depth = GL.IsEnabled(EnableCap.DepthTest), blend = GL.IsEnabled(EnableCap.Blend);
            GL.BindFramebuffer(FramebufferTarget.Framebuffer, fbo);
            GL.DrawBuffers(1, new[] { DrawBuffersEnum.ColorAttachment0 });
            GL.Viewport(0, 0, w, h); GL.Disable(EnableCap.DepthTest); GL.Disable(EnableCap.Blend);
            GL.UseProgram(prog); GL.BindVertexArray(vao);
            GL.ActiveTexture(TextureUnit.Texture0); GL.GetInteger(GetPName.TextureBinding2D, out int old0); GL.BindTexture(TextureTarget.Texture2D, tex0);
            GL.Uniform1(GL.GetUniformLocation(prog, "t0"), 0);
            GL.DrawArrays(PrimitiveType.Triangles, 0, 3);
            GL.BindTexture(TextureTarget.Texture2D, old0);
            GL.ActiveTexture((TextureUnit)oldUnit);
            GL.BindVertexArray(oldVao); GL.UseProgram(oldProg);
            if (depth) GL.Enable(EnableCap.DepthTest);
            if (blend) GL.Enable(EnableCap.Blend);
        }

        struct Target { public int Fbo, Tex, W, H; }
        static Target Ensure(Target t, int w, int h, PixelInternalFormat fmt, PixelFormat pf, PixelType pt)
        {
            if (t.Fbo != 0 && t.W == w && t.H == h) return t;
            if (t.Fbo == 0) { t.Fbo = GL.GenFramebuffer(); t.Tex = GL.GenTexture(); }
            GL.BindTexture(TextureTarget.Texture2D, t.Tex);
            GL.TexImage2D(TextureTarget.Texture2D, 0, fmt, w, h, 0, pf, pt, IntPtr.Zero);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMinFilter, (int)TextureMinFilter.Linear);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMagFilter, (int)TextureMagFilter.Linear);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapS, (int)TextureWrapMode.ClampToEdge);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapT, (int)TextureWrapMode.ClampToEdge);
            GL.BindTexture(TextureTarget.Texture2D, 0);
            GL.BindFramebuffer(FramebufferTarget.Framebuffer, t.Fbo);
            GL.FramebufferTexture2D(FramebufferTarget.Framebuffer, FramebufferAttachment.ColorAttachment0, TextureTarget.Texture2D, t.Tex, 0);
            var st = GL.CheckFramebufferStatus(FramebufferTarget.Framebuffer);
            if (st != FramebufferErrorCode.FramebufferComplete) throw new InvalidOperationException($"target {w}x{h} {fmt}: {st}");
            t.W = w; t.H = h;
            return t;
        }

        static void CopySampler(int dst, int src)
        {
            GL.BindTexture(TextureTarget.Texture2D, src);
            GL.GetTexParameter(TextureTarget.Texture2D, GetTextureParameter.TextureMinFilter, out int mi);
            GL.GetTexParameter(TextureTarget.Texture2D, GetTextureParameter.TextureMagFilter, out int ma);
            GL.GetTexParameter(TextureTarget.Texture2D, GetTextureParameter.TextureWrapS, out int ws);
            GL.GetTexParameter(TextureTarget.Texture2D, GetTextureParameter.TextureWrapT, out int wt);
            GL.BindTexture(TextureTarget.Texture2D, dst);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMinFilter, mi);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMagFilter, ma);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapS, ws);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapT, wt);
            GL.BindTexture(TextureTarget.Texture2D, 0);
        }

        // ------------------------------------------------------------ ssaoz
        // The SSAO kernel reads gPosition (RGBA16F, 8 bytes) 16+ times per pixel only for .z. A copy of .z into an R16F
        // texture (the same half floats, the same filter and wrap) is read instead: 2 bytes a tap, plus one copy pass.
        static int zProg, zLoc = -1, zLocProg; static Target zT; static int zSamplerFrom; static FrameBufferRef zSamplerFor;
        static ShaderProgramBase zLocFor;
        /// <summary>A program was (re)linked: cached uniform locations may be stale even if the program name is reused.</summary>
        internal static void ProgramsRelinked() { zLocProg = 0; zLocFor = null; }
        const int ZUnit = 14;

        internal static void BeforeSsao()
        {
            if (!LedgerShaders.Holds("ssaoz", ShaderPrograms.Ssao)) return;
            try
            {
                var prim = Fbs?[0];
                if (prim?.ColorTextureIds == null || prim.ColorTextureIds.Length < 4) return;
                if (zProg == 0) zProg = MakeProgram("#version 330 core\nuniform sampler2D t0; out float z; void main(){ z = texelFetch(t0, ivec2(gl_FragCoord.xy), 0).z; }\n");
                int oldFbo = zT.Fbo; int ow = zT.W, oh = zT.H;
                zT = Ensure(zT, prim.Width, prim.Height, PixelInternalFormat.R16f, PixelFormat.Red, PixelType.HalfFloat);
                // keyed on the Primary object too: a rebuilt gPosition can reuse the old texture's GL name
                if (zT.W != ow || zT.H != oh || zT.Fbo != oldFbo || zSamplerFrom != prim.ColorTextureIds[3] || !ReferenceEquals(zSamplerFor, prim))
                { CopySampler(zT.Tex, prim.ColorTextureIds[3]); zSamplerFrom = prim.ColorTextureIds[3]; zSamplerFor = prim; }
                Fullscreen(zProg, zT.Fbo, prim.Width, prim.Height, prim.ColorTextureIds[3]);
            }
            catch (Exception e) { Ledger.Fail("ssaoz", e); }
        }

        /// <summary>ShaderProgramBase.Use: the SSAO program gets the depth copy; Farseer's edited program gets its clip planes.</summary>
        internal static void UsePostfix(ShaderProgramBase __instance)
        {
            FarseerClip.OnUse(__instance);
            if (zT.Tex == 0 || !LedgerShaders.Holds("ssaoz", __instance)) return;
            try
            {
                GL.GetInteger(GetPName.ActiveTexture, out int u);
                GL.ActiveTexture(TextureUnit.Texture0 + ZUnit); GL.BindTexture(TextureTarget.Texture2D, zT.Tex);
                GL.ActiveTexture((TextureUnit)u);
                if (zLocProg != __instance.ProgramId || !ReferenceEquals(zLocFor, __instance)) { zLoc = GL.GetUniformLocation(__instance.ProgramId, "gDepthZ"); zLocProg = __instance.ProgramId; zLocFor = __instance; }
                if (zLoc >= 0) GL.Uniform1(zLoc, ZUnit);
            }
            catch (Exception e) { Ledger.Fail("ssaoz bind", e); }
        }

        // ------------------------------------------------------------ fbhalf
        // FindBright normally writes a full-resolution target that the first bloom blur (half resolution) samples
        // bilinearly at the centre of each 2x2 block: the mean of those four. The edited bright pass writes that mean
        // directly into a half-resolution target, swapped into the FindBright framebuffer only between its bind and the
        // end of post-processing (so the game's own objects are back in place before anything rebuilds them).
        static Target fbT; static bool fbSwapped; static int fbOrigFbo, fbOrigTex, fbOrigW, fbOrigH; static FrameBufferRef fbRef;

        internal static void BeforeFindBright()
        {
            if (fbSwapped || !LedgerShaders.Holds("fbhalf", ShaderPrograms.Findbright)) return;
            try
            {
                var fbs = Fbs; var fb = fbs?[(int)EnumFrameBuffer.FindBright]; var prim = fbs?[0];
                if (fb?.ColorTextureIds == null || fb.ColorTextureIds.Length < 1 || prim == null) return;
                if (fb.Width != prim.Width || fb.Height != prim.Height)
                {
                    // the edited bright pass assumes a full-resolution FindBright target
                    Ledger.BlockOne("fbhalf", $"FindBright is {fb.Width}x{fb.Height}, not the scene's {prim.Width}x{prim.Height}");
                    return;
                }
                fbT = Ensure(fbT, fb.Width / 2, fb.Height / 2, PixelInternalFormat.Rgba16f, PixelFormat.Rgba, PixelType.HalfFloat);
                fbRef = fb; fbOrigFbo = fb.FboId; fbOrigTex = fb.ColorTextureIds[0]; fbOrigW = fb.Width; fbOrigH = fb.Height;
                fb.FboId = fbT.Fbo; fb.ColorTextureIds[0] = fbT.Tex; fb.Width = fbT.W; fb.Height = fbT.H;
                fbSwapped = true;
            }
            catch (Exception e) { Ledger.Fail("fbhalf", e); }
        }

        internal static void AfterFindBright()
        {
            if (fbSwapped) GL.Viewport(0, 0, fbT.W, fbT.H);
        }

        internal static void PostPostfix() => FbHalfRestore();

        public static void FbHalfRestore()
        {
            if (!fbSwapped) return;
            fbSwapped = false;
            if (fbRef == null) return;
            fbRef.FboId = fbOrigFbo; fbRef.ColorTextureIds[0] = fbOrigTex; fbRef.Width = fbOrigW; fbRef.Height = fbOrigH;
            fbRef = null;
        }

        // ------------------------------------------------------------ noluma
        // Before FXAA the game copies the whole scene into an RGBA16F "luma" texture whose alpha holds the luma, and
        // the final pass reads that. Here the luma pass draws into a 1x1 target instead, the final pass reads the scene
        // texture itself (with the luma texture's filter and wrap for the duration) and its edited FXAA computes the
        // same luma per tap. The final pass can't write the texture it reads, so it writes a spare RGBA8 texture that
        // stands in as Primary colour 0 until the blit to the screen, which reads it.
        static Target dummyT; static int l8Tex, l8W, l8H, savedA, savedLuma, aMin, aMag, aWs, aWt;
        static bool lumaSwapped, lumaSkipped;
        static FrameBufferRef lumaPrim, lumaRef;

        static bool NolumaOn => LedgerShaders.Holds("noluma", ShaderPrograms.Final);

        internal static void AfterLuma()
        {
            lumaSkipped = false;
            if (!NolumaOn) return;
            try
            {
                dummyT = Ensure(dummyT, 1, 1, PixelInternalFormat.Rgba16f, PixelFormat.Rgba, PixelType.HalfFloat);
                GL.BindFramebuffer(FramebufferTarget.Framebuffer, dummyT.Fbo);
                GL.Viewport(0, 0, 1, 1);
                lumaSkipped = true;
            }
            catch (Exception e) { Ledger.Fail("noluma", e); }
        }

        internal static void FinalPrefix(List<FrameBufferRef> ___frameBuffers, bool ___OffscreenBuffer)
        {
            if (lumaSwapped || !lumaSkipped || !___OffscreenBuffer) return;
            lumaSkipped = false;
            try
            {
                var prim = ___frameBuffers[0]; var luma = ___frameBuffers[(int)EnumFrameBuffer.Luma];
                if (prim?.ColorTextureIds == null || luma?.ColorTextureIds == null) return;
                if (l8Tex == 0 || l8W != prim.Width || l8H != prim.Height)
                {
                    if (l8Tex == 0) l8Tex = GL.GenTexture();
                    GL.BindTexture(TextureTarget.Texture2D, l8Tex);
                    GL.TexImage2D(TextureTarget.Texture2D, 0, PixelInternalFormat.Rgba8, prim.Width, prim.Height, 0, PixelFormat.Rgba, PixelType.UnsignedByte, IntPtr.Zero);
                    GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMinFilter, (int)TextureMinFilter.Linear);
                    GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMagFilter, (int)TextureMagFilter.Linear);
                    GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapS, (int)TextureWrapMode.ClampToEdge);
                    GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapT, (int)TextureWrapMode.ClampToEdge);
                    GL.BindTexture(TextureTarget.Texture2D, 0);
                    l8W = prim.Width; l8H = prim.Height;
                }
                savedA = prim.ColorTextureIds[0]; savedLuma = luma.ColorTextureIds[0];
                GL.BindTexture(TextureTarget.Texture2D, savedLuma);
                GL.GetTexParameter(TextureTarget.Texture2D, GetTextureParameter.TextureMinFilter, out int lMin);
                GL.GetTexParameter(TextureTarget.Texture2D, GetTextureParameter.TextureMagFilter, out int lMag);
                GL.GetTexParameter(TextureTarget.Texture2D, GetTextureParameter.TextureWrapS, out int lWs);
                GL.GetTexParameter(TextureTarget.Texture2D, GetTextureParameter.TextureWrapT, out int lWt);
                GL.BindTexture(TextureTarget.Texture2D, savedA);
                GL.GetTexParameter(TextureTarget.Texture2D, GetTextureParameter.TextureMinFilter, out aMin);
                GL.GetTexParameter(TextureTarget.Texture2D, GetTextureParameter.TextureMagFilter, out aMag);
                GL.GetTexParameter(TextureTarget.Texture2D, GetTextureParameter.TextureWrapS, out aWs);
                GL.GetTexParameter(TextureTarget.Texture2D, GetTextureParameter.TextureWrapT, out aWt);
                GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMinFilter, lMin);
                GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMagFilter, lMag);
                GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapS, lWs);
                GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapT, lWt);
                GL.BindTexture(TextureTarget.Texture2D, 0);
                luma.ColorTextureIds[0] = savedA; // the final pass samples the scene directly
                GL.BindFramebuffer(FramebufferTarget.Framebuffer, prim.FboId);
                GL.FramebufferTexture2D(FramebufferTarget.Framebuffer, FramebufferAttachment.ColorAttachment0, TextureTarget.Texture2D, l8Tex, 0);
                prim.ColorTextureIds[0] = l8Tex; // the blit (and anything after the final pass) reads the final image
                lumaPrim = prim; lumaRef = luma;
                lumaSwapped = true;
            }
            catch (Exception e) { Ledger.Fail("noluma", e); }
        }

        internal static void BlitPostfix()
        {
            if (lumaSwapped) LumaRestore();
        }

        static void LumaRestore()
        {
            lumaSwapped = false;
            try
            {
                var prim = lumaPrim; var luma = lumaRef;
                lumaPrim = lumaRef = null;
                if (prim == null || luma == null) return;
                GL.GetInteger(GetPName.DrawFramebufferBinding, out int cur);
                GL.BindFramebuffer(FramebufferTarget.Framebuffer, prim.FboId);
                GL.FramebufferTexture2D(FramebufferTarget.Framebuffer, FramebufferAttachment.ColorAttachment0, TextureTarget.Texture2D, savedA, 0);
                GL.BindFramebuffer(FramebufferTarget.Framebuffer, cur);
                prim.ColorTextureIds[0] = savedA; luma.ColorTextureIds[0] = savedLuma;
                GL.BindTexture(TextureTarget.Texture2D, savedA);
                GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMinFilter, aMin);
                GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMagFilter, aMag);
                GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapS, aWs);
                GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapT, aWt);
                GL.BindTexture(TextureTarget.Texture2D, 0);
            }
            catch (Exception e) { Ledger.Fail("noluma restore", e); }
        }
    }
}
