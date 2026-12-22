using System;
using OpenTK.Graphics.OpenGL;

namespace MacDisplay.Temporal
{
    // The stand-in backend: the game's own stretch of the colour, drawn into a GL_TEXTURE_2D at output
    // size. It exists so the frame plumbing can be run and tested without the native library, and as the model of an
    // immediate (Lag 0) backend, which is how a temporal upscaler written in GLSL would plug in. It does not
    // accumulate, so Upscaler never picks it on its own (Upscaler.Force("bilinear") or MEFX_BACKEND=bilinear does).
    //
    // The stretch is the game's blit, redone: the same fullscreen triangle and texture coordinates as blit.vsh, one
    // texture() lookup as in blit.fsh, with the colour texture's own filter. So its picture can be compared with the
    // game's pixel for pixel (checked in the Frame harness against the game's blit shader: identical at every scale).
    // That is NOT a bilinear stretch at Resolution 100% and below: the game gives Primary's colour texture GL_NEAREST
    // there and GL_LINEAR only above 100% (SetupDefaultFrameBuffers IL_022c-0268: ssaaLevel <= 1 ? 9728 : 9729; no
    // other code changes it, and no sampler object is bound at the blit).
    // Linear = true (MEFX_STANDIN_FILTER=linear) makes it a true bilinear stretch, for comparisons.
    //
    // EmulateLag (MEFX_BILINEAR_LAG, 0..OutputLedger.MaxLag) makes it hand back the stretch of an earlier submission,
    // from a ring of textures, the way the pipelined MetalFX backend does. That lets the delayed path (output-frame
    // bookkeeping, cuts, world-projected GUI) be tested without MetalFX.
    public sealed class BilinearBackend : IUpscaleBackend
    {
        // the arithmetic of the game's blit.vsh / blit.fsh, so that the same texels are picked
        internal const string VertexSource = @"#version 330 core
out vec2 texCoord;
void main(void)
{
	float x = -1.0 + float((gl_VertexID & 1) << 2);
	float y = -1.0 + float((gl_VertexID & 2) << 1);
	gl_Position = vec4(x, y, 0, 1);
	texCoord = vec2((x + 1.0) * 0.5, (y + 1.0) * 0.5);
}
";
        internal const string FragmentSource = @"#version 330 core
uniform sampler2D scene;
in vec2 texCoord;
layout(location = 0) out vec4 outColor;
void main(void)
{
	outColor = texture(scene, texCoord);
	outColor.a = 1.0;
}
";

        static int emulateLag = -1;
        static bool? linear, direct;

        /// <summary>True (MEFX_STANDIN_DIRECT=1): DrawOutput draws the output into the window itself, the way a
        /// backend whose last pass writes to the window would. False (the default): Frame draws the output texture.</summary>
        public static bool Direct
        {
            get
            {
                if (direct == null)
                {
                    direct = false;
                    try { direct = Environment.GetEnvironmentVariable("MEFX_STANDIN_DIRECT") == "1"; } catch { }
                }
                return direct.Value;
            }
            set => direct = value;
        }

        /// <summary>Submissions the output trails by. 0 (the default) is the immediate path. Read at Configure.</summary>
        public static int EmulateLag
        {
            get
            {
                if (emulateLag < 0)
                {
                    emulateLag = 0;
                    try { if (int.TryParse(Environment.GetEnvironmentVariable("MEFX_BILINEAR_LAG"), out int v)) emulateLag = v; } catch { }
                }
                return Math.Clamp(emulateLag, 0, OutputLedger.MaxLag);
            }
            set => emulateLag = Math.Clamp(value, 0, OutputLedger.MaxLag);
        }

        /// <summary>True: always GL_LINEAR. False (the default): the colour texture's own filter, as the game's blit.</summary>
        public static bool Linear
        {
            get
            {
                if (linear == null)
                {
                    linear = false;
                    try { linear = string.Equals(Environment.GetEnvironmentVariable("MEFX_STANDIN_FILTER"), "linear", StringComparison.OrdinalIgnoreCase); } catch { }
                }
                return linear.Value;
            }
            set => linear = value;
        }

        int inW, inH, outW, outH;
        int[] tex, fbo;        // Lag + 1 output textures, each with its own framebuffer
        int program, vao, linearSampler;
        int acquired;          // the texture AcquireOutput last returned
        long submits;
        readonly int[] viewport = new int[4];
        readonly bool[] mask = new bool[4];

        public string Name => (linearSampler != 0 ? "Stand-in (bilinear stretch)" : "Stand-in (the game's own stretch)") + (Lag == 0 ? "" : $", {Lag} frames late");
        public bool Supported => true;
        public string Reason { get; private set; }
        public bool Accumulates => false;
        public int Lag { get; private set; }
        public bool OutputIsRectangle => false;

        /// <summary>The wanted lag is ignored: this backend is immediate unless EmulateLag says otherwise.</summary>
        public bool Configure(int inW, int inH, int outW, int outH, int lag)
        {
            Destroy();
            this.inW = inW; this.inH = inH; this.outW = outW; this.outH = outH;
            Lag = EmulateLag;
            int n = Lag + 1;
            GL.GetInteger(GetPName.TextureBinding2D, out int prevTex);
            GL.GetInteger(GetPName.DrawFramebufferBinding, out int prevDraw);
            GL.GetInteger(GetPName.ReadFramebufferBinding, out int prevRead);
            bool ok = true;
            Reason = null;
            try
            {
                program = Compile(out string log);
                if (program == 0) { ok = false; Reason = "stand-in shader: " + log; }
                vao = GL.GenVertexArray();
                if (Linear)
                {
                    linearSampler = GL.GenSampler();
                    GL.SamplerParameter(linearSampler, SamplerParameterName.TextureMinFilter, (int)TextureMinFilter.Linear);
                    GL.SamplerParameter(linearSampler, SamplerParameterName.TextureMagFilter, (int)TextureMagFilter.Linear);
                    GL.SamplerParameter(linearSampler, SamplerParameterName.TextureWrapS, (int)TextureWrapMode.ClampToEdge);
                    GL.SamplerParameter(linearSampler, SamplerParameterName.TextureWrapT, (int)TextureWrapMode.ClampToEdge);
                }
                tex = new int[n];
                fbo = new int[n];
                for (int i = 0; i < n && ok; i++)
                {
                    tex[i] = GL.GenTexture();
                    GL.BindTexture(TextureTarget.Texture2D, tex[i]);
                    GL.TexImage2D(TextureTarget.Texture2D, 0, PixelInternalFormat.Rgba8, outW, outH, 0, PixelFormat.Rgba, PixelType.UnsignedByte, IntPtr.Zero);
                    GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMinFilter, (int)TextureMinFilter.Nearest);
                    GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMagFilter, (int)TextureMagFilter.Nearest);
                    GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapS, (int)TextureWrapMode.ClampToEdge);
                    GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapT, (int)TextureWrapMode.ClampToEdge);
                    fbo[i] = GL.GenFramebuffer();
                    GL.BindFramebuffer(FramebufferTarget.Framebuffer, fbo[i]);
                    GL.FramebufferTexture2D(FramebufferTarget.Framebuffer, FramebufferAttachment.ColorAttachment0, TextureTarget.Texture2D, tex[i], 0);
                    var st = GL.CheckFramebufferStatus(FramebufferTarget.Framebuffer);
                    if (st != FramebufferErrorCode.FramebufferComplete) { ok = false; Reason = "output framebuffer incomplete: " + st; }
                }
            }
            catch (Exception e) { ok = false; Reason = e.Message; }
            GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, prevDraw);
            GL.BindFramebuffer(FramebufferTarget.ReadFramebuffer, prevRead);
            GL.BindTexture(TextureTarget.Texture2D, prevTex);
            submits = 0;
            if (!ok) { string why = Reason; Destroy(); Reason = why; }
            return ok;
        }

        static int Compile(out string log)
        {
            log = null;
            int p = GL.CreateProgram();
            foreach (var (type, src) in new[] { (ShaderType.VertexShader, VertexSource), (ShaderType.FragmentShader, FragmentSource) })
            {
                int s = GL.CreateShader(type);
                GL.ShaderSource(s, src);
                GL.CompileShader(s);
                GL.GetShader(s, ShaderParameter.CompileStatus, out int ok);
                if (ok == 0) log = GL.GetShaderInfoLog(s);
                GL.AttachShader(p, s);
                GL.DeleteShader(s); // freed with the program
            }
            if (log == null)
            {
                GL.LinkProgram(p);
                GL.GetProgram(p, GetProgramParameterName.LinkStatus, out int linked);
                if (linked == 0) log = GL.GetProgramInfoLog(p);
            }
            if (log != null) { GL.DeleteProgram(p); return 0; }
            return p;
        }

        public void JitterFor(uint frameIndex, out float jx, out float jy) =>
            Jitter.Sequence(frameIndex, Jitter.PhaseCount(inW, outW), out jx, out jy);

        /// <summary>One fullscreen triangle into this submission's output texture. Everything it changes is put back.</summary>
        public bool Submit(in UpscaleInputs f)
        {
            if (fbo == null || program == 0 || f.ColorTex == 0) return false;
            Draw((int)f.ColorTex, linearSampler, fbo[submits % fbo.Length]); // sampler 0: the texture's own filter, as the game's blit
            submits++;
            return true;
        }

        /// <summary>The picture AcquireOutput last returned, 1:1 into the bound framebuffer (the caller set the viewport).</summary>
        public bool DrawOutput(int outW, int outH)
        {
            if (!Direct || acquired == 0 || program == 0 || outW != this.outW || outH != this.outH) return false;
            Draw(acquired, 0, -1); // same size and GL_NEAREST: texel for pixel
            return true;
        }

        /// <summary>The game's blit, with this texture: one fullscreen triangle into `target` (-1: the bound
        /// framebuffer, with the viewport as it is). Saves what it changes and puts it back.</summary>
        void Draw(int source, int sampler, int target)
        {
            int prevDraw = 0;
            if (target >= 0)
            {
                GL.GetInteger(GetPName.DrawFramebufferBinding, out prevDraw);
                GL.GetInteger(GetPName.Viewport, viewport);
            }
            GL.GetInteger(GetPName.CurrentProgram, out int prevProgram);
            GL.GetInteger(GetPName.VertexArrayBinding, out int prevVao);
            GL.GetInteger(GetPName.ActiveTexture, out int prevUnit);
            GL.GetBoolean(GetPName.ColorWritemask, mask); // draw buffer 0's
            bool blend = GL.IsEnabled(EnableCap.Blend), scissor = GL.IsEnabled(EnableCap.ScissorTest),
                 cull = GL.IsEnabled(EnableCap.CullFace), depth = GL.IsEnabled(EnableCap.DepthTest);
            GL.ActiveTexture(TextureUnit.Texture0);
            GL.GetInteger(GetPName.TextureBinding2D, out int prevTex);
            GL.GetInteger(GetPName.SamplerBinding, out int prevSampler);

            if (target >= 0)
            {
                GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, target);
                GL.Viewport(0, 0, outW, outH);
            }
            if (blend) GL.Disable(EnableCap.Blend);
            if (scissor) GL.Disable(EnableCap.ScissorTest);
            if (cull) GL.Disable(EnableCap.CullFace);
            if (depth) GL.Disable(EnableCap.DepthTest);
            GL.ColorMask(0, true, true, true, true);
            GL.UseProgram(program); // the sampler uniform stays at its default, unit 0
            GL.BindTexture(TextureTarget.Texture2D, source);
            GL.BindSampler(0, sampler);
            GL.BindVertexArray(vao);
            GL.DrawArrays(PrimitiveType.Triangles, 0, 3);

            GL.BindVertexArray(prevVao);
            GL.BindSampler(0, prevSampler);
            GL.BindTexture(TextureTarget.Texture2D, prevTex);
            GL.ActiveTexture((TextureUnit)prevUnit);
            GL.UseProgram(prevProgram);
            GL.ColorMask(0, mask[0], mask[1], mask[2], mask[3]);
            if (depth) GL.Enable(EnableCap.DepthTest);
            if (cull) GL.Enable(EnableCap.CullFace);
            if (scissor) GL.Enable(EnableCap.ScissorTest);
            if (blend) GL.Enable(EnableCap.Blend);
            if (target >= 0)
            {
                GL.Viewport(viewport[0], viewport[1], viewport[2], viewport[3]);
                GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, prevDraw);
            }
        }

        public uint AcquireOutput()
        {
            long s = submits - 1 - Lag;
            acquired = tex == null || s < 0 ? 0 : tex[s % tex.Length];
            return (uint)acquired;
        }

        public void Cost(out float waitMs, out float gpuMs, out int inFlight)
        {
            waitMs = 0; gpuMs = 0;
            inFlight = (int)Math.Min(submits, Lag);
        }

        public void Destroy()
        {
            try
            {
                if (fbo != null) foreach (int f in fbo) if (f != 0) GL.DeleteFramebuffer(f);
                if (tex != null) foreach (int t in tex) if (t != 0) GL.DeleteTexture(t);
                if (program != 0) GL.DeleteProgram(program);
                if (vao != 0) GL.DeleteVertexArray(vao);
                if (linearSampler != 0) GL.DeleteSampler(linearSampler);
            }
            catch { }
            fbo = tex = null;
            program = vao = linearSampler = acquired = 0;
            submits = 0;
        }
    }
}
