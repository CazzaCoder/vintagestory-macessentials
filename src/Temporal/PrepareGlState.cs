using OpenTK.Graphics.OpenGL;

namespace MacDisplay.Temporal
{
    // Saves and puts back every piece of GL state the resolve and present passes change, so the game
    // (and every mod drawing after us) sees the state it left. One static instance per pass, reused each frame:
    // nothing is allocated per frame. Render thread only.
    internal sealed class PrepareGlState
    {
        public const int MaxUnits = 4;
        const int MaxBuffers = 2;

        int units, buffers;
        bool withFbo;
        int drawFbo, program, vao, activeTexture;
        readonly int[] tex2D = new int[MaxUnits], texRect = new int[MaxUnits], sampler = new int[MaxUnits];
        readonly int[] viewport = new int[4];
        readonly bool[] blend = new bool[MaxBuffers];
        readonly bool[][] mask = { new bool[4], new bool[4] };
        bool depthTest, scissor, stencil, cull;

        /// <summary>Records the state. `units` texture units (from 0) and `buffers` draw buffers (from 0) will be used;
        /// `withFbo` if the draw-framebuffer binding will change.</summary>
        public void Save(int units, int buffers, bool withFbo)
        {
            this.units = units;
            this.buffers = buffers;
            this.withFbo = withFbo;
            if (withFbo) GL.GetInteger(GetPName.DrawFramebufferBinding, out drawFbo);
            GL.GetInteger(GetPName.CurrentProgram, out program);
            GL.GetInteger(GetPName.VertexArrayBinding, out vao);
            GL.GetInteger(GetPName.ActiveTexture, out activeTexture);
            for (int u = 0; u < units; u++)
            {
                GL.ActiveTexture(TextureUnit.Texture0 + u);
                GL.GetInteger(GetPName.TextureBinding2D, out tex2D[u]);
                GL.GetInteger(GetPName.TextureBindingRectangle, out texRect[u]);
                GL.GetInteger(GetPName.SamplerBinding, out sampler[u]);
            }
            GL.GetInteger(GetPName.Viewport, viewport);
            for (int b = 0; b < buffers; b++)
            {
                blend[b] = GL.IsEnabled(IndexedEnableCap.Blend, b);
                GL.GetBoolean(GetIndexedPName.ColorWritemask, b, mask[b]);
            }
            depthTest = GL.IsEnabled(EnableCap.DepthTest);
            scissor = GL.IsEnabled(EnableCap.ScissorTest);
            stencil = GL.IsEnabled(EnableCap.StencilTest);
            cull = GL.IsEnabled(EnableCap.CullFace);
        }

        /// <summary>The state a fullscreen pass needs: no blending or masking on the buffers used, no depth, scissor,
        /// stencil or culling. (Depth and stencil writes can't happen with their tests off.)</summary>
        public void SetForFullscreenPass()
        {
            for (int b = 0; b < buffers; b++)
            {
                if (blend[b]) GL.Disable(IndexedEnableCap.Blend, b);
                if (!(mask[b][0] && mask[b][1] && mask[b][2] && mask[b][3])) GL.ColorMask(b, true, true, true, true);
            }
            if (depthTest) GL.Disable(EnableCap.DepthTest);
            if (scissor) GL.Disable(EnableCap.ScissorTest);
            if (stencil) GL.Disable(EnableCap.StencilTest);
            if (cull) GL.Disable(EnableCap.CullFace);
        }

        public void Restore()
        {
            for (int b = 0; b < buffers; b++)
            {
                if (blend[b]) GL.Enable(IndexedEnableCap.Blend, b);
                if (!(mask[b][0] && mask[b][1] && mask[b][2] && mask[b][3])) GL.ColorMask(b, mask[b][0], mask[b][1], mask[b][2], mask[b][3]);
            }
            if (depthTest) GL.Enable(EnableCap.DepthTest);
            if (scissor) GL.Enable(EnableCap.ScissorTest);
            if (stencil) GL.Enable(EnableCap.StencilTest);
            if (cull) GL.Enable(EnableCap.CullFace);
            GL.Viewport(viewport[0], viewport[1], viewport[2], viewport[3]);
            for (int u = 0; u < units; u++)
            {
                GL.ActiveTexture(TextureUnit.Texture0 + u);
                GL.BindTexture(TextureTarget.Texture2D, tex2D[u]);
                GL.BindTexture(TextureTarget.TextureRectangle, texRect[u]);
                GL.BindSampler(u, sampler[u]);
            }
            GL.ActiveTexture((TextureUnit)activeTexture);
            GL.BindVertexArray(vao);
            GL.UseProgram(program);
            if (withFbo) GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, drawFbo);
        }
    }
}
