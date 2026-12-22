using System;
using System.Globalization;
using System.IO;
using HarmonyLib;
using OpenTK.Graphics.OpenGL;

namespace MacDisplay.Temporal
{
    // Resolve, present, debug views. its shaders in src/Temporal/Shaders/ (mefx-fullscreen.vsh,
    // mefx-resolve.fsh, mefx-present.fsh, mefx-debug.fsh). mefx-overlay.fsh belongs to Final.
    // Helpers: PrepareGlState.cs (GL state save/restore), PrepareRing.cs (frame bookkeeping for the error view).
    //
    // Mac Essentials' own GL passes at the BlitPrimaryToDefault point. Own GL programs, compiled here with raw GL
    // (not through the game's ShaderRegistry, so they are never injected, trimmed or repaired).
    //   Resolve (render size): Primary depth + C4 -> RG16F motion (prevUV - curUV, GL y-up, unjittered) + R8 reactive,
    //                          exactly what the upscaler consumes (Contracts.cs, measured).
    //   Present (output size): the upscaled output 1:1 into the default framebuffer, or the low-res colour bilinear
    //                          while there is no output yet, or the active debug view.
    // Both leave the GL state as they found it. All calls are on the render thread with the game's context current.
    // Nothing here runs unless Frame calls it, so with the feature off this file does nothing at all.
    public static class Prepare
    {
        /// <summary>Debug view for the present pass (.mefx debug ...).</summary>
        public static DebugView Debug { get; set; } = DebugView.Off;

        /// <summary>Motion debug view: brightness per render pixel of motion per frame (0.125 = full brightness at 8 px).
        /// The view's legend prints 1 / gain.</summary>
        public static float MotionGain
        {
            get => motionGain;
            set => motionGain = float.IsFinite(value) && value > 0f ? Math.Clamp(value, 1e-3f, 1e3f) : DefaultMotionGain;
        }

        /// <summary>True once the programs are compiled and the resolve targets exist: Resolve and Present will draw.
        /// When false after EnsureResources, the caller must fall back to the game's own blit.</summary>
        public static bool Ready => programsOk && resW > 0 && fbo[0] != 0;

        internal static void Patch(Harmony h) { } // no patch points: Frame calls Resolve and Present

        // ------------------------------------------------------------ the packed resolve for TaauBackend
        // While TaauBackend is set up it sets PackForTaau. Resolve then runs mefx-resolve.fsh's MEFX_PACK variant (unless
        // a debug view is on, which needs the plain targets): per render pixel it does the depth dilation, the camera-only
        // test and the expected previous depth that the upscaler did per OUTPUT pixel, and writes this frame's linear
        // depth, which the upscaler reads next frame instead of making its own depth copy. FrameState.ResolvedMotionTex
        // and ResolvedReactiveTex are then both the packed texture: only TaauBackend reads them on such a frame.
        /// <summary>Set by TaauBackend while it is configured: resolve into the packed layout for it.</summary>
        public static bool PackForTaau { get; set; }
        /// <summary>The packed resolve's motion dilation. 0 = always take the motion of the closest-depth pixel of
        /// the 3x3; above 0 = only where the 3x3 holds a depth edge, i.e. the closest pixel is more than this
        /// fraction nearer in linear depth. On a continuous surface the pixel's own motion is right; the closest
        /// pixel's differs by the motion gradient and smears the history when walking.
        /// TaauBackend sets it from its 'dilatetol' tunable.</summary>
        public static float PackDilateTol { get; set; }
        /// <summary>FrameState.Frame of the last packed resolve, -1 if none.</summary>
        public static long PackedFrame { get; private set; } = -1;
        /// <summary>The packed texture (RGBA16F, render size) of the last packed resolve.</summary>
        public static int PackedTex => packedTex;
        /// <summary>The previous packed resolve's linear depth (R16F, render size), 0 if the resolve before the last one
        /// was not packed at this size: the upscaler then has no previous depth and starts over.</summary>
        public static int PackedPrevDepthTex { get; private set; }
        static int packedTex, packedCur = -1, packedPrevW, packedPrevH;
        static readonly int[] packedLin = new int[2], packedFbo = new int[2];
        static int pPackId, pPackReproj, pPackReprojRot, pPackJitterUv, pPackFlags, pPackOutSize, pPackNearFar, pPackDepth, pPackC4, pPackDilateTol;
        static bool packTried;
        static long packedResolves;

        // ------------------------------------------------------------ GL objects
        const float DefaultMotionGain = 0.125f;
        static float motionGain = DefaultMotionGain;

        struct ResolveProgram { public int Id, Depth, C4, Reproj, ReprojRot, JitterUv, Flags; }
        struct PresentProgram { public int Id, Tex, TargetSize; }
        struct DebugProgram { public int Id, Mode, TexA, TexB, Out2D, OutRect, RenderSize, TargetSize, Gain, ZNearFar, Flags; }

        static bool programsTried, programsOk;
        static string failure;
        static ResolveProgram pResolve;
        static PresentProgram pRect, p2D, pScene;
        static DebugProgram pDebug;
        static int vao, samplerNearest, samplerLinear;
        static int dummyRect;                                          // debug views: a complete texture for the unused rectangle sampler

        static int resW, resH;                                         // size of the resolve targets
        static readonly int[] motionTex = new int[PrepareRing.Size];   // RG16F; slots 1.. exist only for the error view
        static readonly int[] fbo = new int[PrepareRing.Size];         // one per motion slot, sharing the reactive texture
        static int reactiveTex;                                        // R8
        static readonly PrepareRing ring = new PrepareRing();

        static int prevOutTex, prevOutFbo, prevOutW, prevOutH;         // error view: copy of the last displayed output

        static int lastDepthTex, lastC4Tex;                            // what the last Resolve read (for the debug views)
        static long lastResolveFrame = -1;                             // the world frame those belong to
        static int checkedDepthTex, checkedW, checkedH;                // size check of the depth texture, on change only
        static bool sizeMismatchLogged;

        static readonly PrepareGlState stResolve = new PrepareGlState(), stPresent = new PrepareGlState();
        static readonly DrawBuffersEnum[] twoBuffers = { DrawBuffersEnum.ColorAttachment0, DrawBuffersEnum.ColorAttachment1 };

        // counters for Stats()
        static long resolves, presentsOutput, presentsBilinear, presentsDebug;
        static string lastPresent = "none";
        static long errorShownFrame = -1;                              // error view: the output frame last compared (-1: no data)

        // ------------------------------------------------------------ resources
        /// <summary>Compiles the programs and creates the resolve FBO/textures for the render size.</summary>
        public static bool EnsureResources(int renderW, int renderH)
        {
            if (renderW <= 0 || renderH <= 0) return false;
            if (!programsTried)
            {
                programsTried = true;
                try { programsOk = CompilePrograms(); }
                catch (Exception e) { programsOk = false; failure = e.Message; }
                if (!programsOk) Core.Log("Temporal: resolve/present shaders unavailable, the game's own blit stays in use: " + failure);
            }
            if (!programsOk) return false;
            if (renderW == resW && renderH == resH && fbo[0] != 0) return true;
            try
            {
                DeleteTargets();
                resW = renderW;
                resH = renderH;
                if (!CreateSlot(0)) return TargetsFailed("framebuffer incomplete");
                targetFailureLogged = false;
                return true;
            }
            catch (Exception e) { return TargetsFailed(e.Message); }
        }

        /// <summary>Called again every frame while the failure lasts, so it logs once.</summary>
        static bool TargetsFailed(string why)
        {
            failure = $"resolve targets {resW}x{resH}: {why}";
            if (!targetFailureLogged) Core.Log("Temporal: " + failure);
            targetFailureLogged = true;
            DeleteTargets();
            return false;
        }
        static bool targetFailureLogged;

        static bool CompilePrograms()
        {
            pResolve.Id = CompileProgram("mefx-fullscreen.vsh", "mefx-resolve.fsh", out string log);
            if (pResolve.Id == 0) { failure = "mefx-resolve: " + log; return false; }
            pResolve.Depth = GL.GetUniformLocation(pResolve.Id, "primaryDepth");
            pResolve.C4 = GL.GetUniformLocation(pResolve.Id, "motionC4");
            pResolve.Reproj = GL.GetUniformLocation(pResolve.Id, Mefx.UReproj);
            pResolve.ReprojRot = GL.GetUniformLocation(pResolve.Id, Mefx.UReprojRot);
            pResolve.JitterUv = GL.GetUniformLocation(pResolve.Id, Mefx.UJitterUV);
            pResolve.Flags = GL.GetUniformLocation(pResolve.Id, "mefx_resolveFlags");

            // the rectangle variant is only for rectangle outputs (the MetalFX bridge); the Metal renderer's shader
            // translator has no sampler2DRect (Vulkan GLSL rules), so without it the 2D upscalers still run
            if (!CompilePresent(0, "upscaled", ref pRect, out log))
            {
                pRect.Id = 0;
                if (!rectLogged) Core.Log("Temporal: the rectangle present pass is not available here (only rectangle outputs need it): " + FirstLine(log));
                rectLogged = true;
            }
            if (!CompilePresent(1, "upscaled2D", ref p2D, out log)) { failure = "mefx-present (2D): " + log; return false; }
            if (!CompilePresent(2, "scene", ref pScene, out log)) { failure = "mefx-present (bilinear): " + log; return false; }

            pDebug.Id = CompileProgram("mefx-fullscreen.vsh", "mefx-debug.fsh", null, out log);
            if (pDebug.Id == 0) pDebug.Id = CompileProgram("mefx-fullscreen.vsh", "mefx-debug.fsh", "#define MEFX_NO_RECT 1", out log); // as above
            if (pDebug.Id == 0) { failure = "mefx-debug: " + log; return false; }
            pDebug.Mode = GL.GetUniformLocation(pDebug.Id, "mode");
            pDebug.TexA = GL.GetUniformLocation(pDebug.Id, "texA");
            pDebug.TexB = GL.GetUniformLocation(pDebug.Id, "texB");
            pDebug.Out2D = GL.GetUniformLocation(pDebug.Id, "out2D");
            pDebug.OutRect = GL.GetUniformLocation(pDebug.Id, "outRect");
            pDebug.RenderSize = GL.GetUniformLocation(pDebug.Id, "renderSize");
            pDebug.TargetSize = GL.GetUniformLocation(pDebug.Id, "targetSize");
            pDebug.Gain = GL.GetUniformLocation(pDebug.Id, "motionGain");
            pDebug.ZNearFar = GL.GetUniformLocation(pDebug.Id, "zNearFar");
            pDebug.Flags = GL.GetUniformLocation(pDebug.Id, "flags");

            vao = GL.GenVertexArray(); // attribute-less triangle: the core profile still needs a bound VAO
            samplerNearest = MakeSampler(false);
            samplerLinear = MakeSampler(true);
            failure = null;
            return true;
        }

        static bool rectLogged;
        static string FirstLine(string s) { if (s == null) return ""; int i = s.IndexOf('\n'); return i < 0 ? s : s.Substring(0, i); }

        static bool CompilePresent(int kind, string samplerName, ref PresentProgram p, out string log)
        {
            p.Id = CompileProgram("mefx-fullscreen.vsh", "mefx-present.fsh", "#define MEFX_PRESENT " + kind, out log);
            if (p.Id == 0) return false;
            p.Tex = GL.GetUniformLocation(p.Id, samplerName);
            p.TargetSize = GL.GetUniformLocation(p.Id, "targetSize");
            return true;
        }

        static int MakeSampler(bool linear)
        {
            int s = GL.GenSampler();
            int f = (int)(linear ? All.Linear : All.Nearest);
            GL.SamplerParameter(s, SamplerParameterName.TextureMinFilter, f);
            GL.SamplerParameter(s, SamplerParameterName.TextureMagFilter, f);
            GL.SamplerParameter(s, SamplerParameterName.TextureWrapS, (int)All.ClampToEdge);
            GL.SamplerParameter(s, SamplerParameterName.TextureWrapT, (int)All.ClampToEdge);
            return s;
        }

        /// <summary>Creates motion slot `i` (RG16F) and its framebuffer; slot 0 also creates the shared reactive texture.
        /// Puts the texture and framebuffer bindings back.</summary>
        static bool CreateSlot(int i)
        {
            GL.GetInteger(GetPName.TextureBinding2D, out int prevTex);
            GL.GetInteger(GetPName.DrawFramebufferBinding, out int prevFbo);
            try
            {
                if (reactiveTex == 0) reactiveTex = MakeTexture(resW, resH, (PixelInternalFormat)Mefx.ResolvedReactiveFormat, PixelFormat.Red, PixelType.UnsignedByte);
                motionTex[i] = MakeTexture(resW, resH, (PixelInternalFormat)Mefx.ResolvedMotionFormat, PixelFormat.Rg, PixelType.HalfFloat);
                fbo[i] = GL.GenFramebuffer();
                GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, fbo[i]);
                GL.FramebufferTexture2D(FramebufferTarget.DrawFramebuffer, FramebufferAttachment.ColorAttachment0, TextureTarget.Texture2D, motionTex[i], 0);
                GL.FramebufferTexture2D(FramebufferTarget.DrawFramebuffer, FramebufferAttachment.ColorAttachment1, TextureTarget.Texture2D, reactiveTex, 0);
                GL.DrawBuffers(2, twoBuffers);
                return GL.CheckFramebufferStatus(FramebufferTarget.DrawFramebuffer) == FramebufferErrorCode.FramebufferComplete;
            }
            finally
            {
                GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, prevFbo);
                GL.BindTexture(TextureTarget.Texture2D, prevTex);
            }
        }

        /// <summary>Allocates a GL_TEXTURE_2D (nearest, clamped, one level). Leaves it bound on the active unit.</summary>
        static int MakeTexture(int w, int h, PixelInternalFormat internalFormat, PixelFormat format, PixelType type)
        {
            int t = GL.GenTexture();
            GL.BindTexture(TextureTarget.Texture2D, t);
            GL.TexImage2D(TextureTarget.Texture2D, 0, internalFormat, w, h, 0, format, type, IntPtr.Zero);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMinFilter, (int)All.Nearest);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMagFilter, (int)All.Nearest);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapS, (int)All.ClampToEdge);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureWrapT, (int)All.ClampToEdge);
            GL.TexParameter(TextureTarget.Texture2D, TextureParameterName.TextureMaxLevel, 0);
            return t;
        }

        static void DeleteSlot(int i)
        {
            if (fbo[i] != 0) { GL.DeleteFramebuffer(fbo[i]); fbo[i] = 0; }
            if (motionTex[i] != 0) { GL.DeleteTexture(motionTex[i]); motionTex[i] = 0; }
            ring.Drop(i);
        }

        static void DeletePrevOutput()
        {
            if (prevOutFbo != 0) { GL.DeleteFramebuffer(prevOutFbo); prevOutFbo = 0; }
            if (prevOutTex != 0) { GL.DeleteTexture(prevOutTex); prevOutTex = 0; }
            prevOutW = prevOutH = 0;
            ring.PrevOutputFrame = -1;
        }

        static void DeletePacked()
        {
            for (int i = 0; i < 2; i++)
            {
                if (packedFbo[i] != 0) { GL.DeleteFramebuffer(packedFbo[i]); packedFbo[i] = 0; }
                if (packedLin[i] != 0) { GL.DeleteTexture(packedLin[i]); packedLin[i] = 0; }
            }
            if (packedTex != 0) { GL.DeleteTexture(packedTex); packedTex = 0; }
            packedCur = -1;
            PackedFrame = -1;
            PackedPrevDepthTex = 0;
        }

        static void DeleteTargets()
        {
            DeletePacked();
            for (int i = 0; i < PrepareRing.Size; i++) DeleteSlot(i);
            if (reactiveTex != 0) { GL.DeleteTexture(reactiveTex); reactiveTex = 0; }
            DeletePrevOutput();
            ring.Clear();
            resW = resH = 0;
            checkedDepthTex = 0;
            FrameState.ResolvedMotionTex = 0;
            FrameState.ResolvedReactiveTex = 0;
        }

        /// <summary>Frees everything the error view allocated (extra motion slots, the output copy).</summary>
        static void TrimDebugResources()
        {
            for (int i = 1; i < PrepareRing.Size; i++) if (fbo[i] != 0 || motionTex[i] != 0) DeleteSlot(i);
            if (prevOutTex != 0 || prevOutFbo != 0) DeletePrevOutput();
        }

        /// <summary>Deletes every GL object (feature switched off). EnsureResources builds them again.</summary>
        public static void Dispose()
        {
            try
            {
                DeleteTargets();
                DeleteProgram(ref pResolve.Id);
                DeleteProgram(ref pPackId);
                DeleteProgram(ref pRect.Id);
                DeleteProgram(ref p2D.Id);
                DeleteProgram(ref pScene.Id);
                DeleteProgram(ref pDebug.Id);
                if (vao != 0) { GL.DeleteVertexArray(vao); vao = 0; }
                if (samplerNearest != 0) { GL.DeleteSampler(samplerNearest); samplerNearest = 0; }
                if (samplerLinear != 0) { GL.DeleteSampler(samplerLinear); samplerLinear = 0; }
                if (dummyRect != 0) { GL.DeleteTexture(dummyRect); dummyRect = 0; }
            }
            catch (Exception e) { Core.Log("Temporal: Prepare.Dispose: " + e.Message); }
            programsTried = programsOk = false;
            packTried = false;
            lastDepthTex = lastC4Tex = 0;
            lastResolveFrame = -1;
            sizeMismatchLogged = targetFailureLogged = false;
            errorShownFrame = -1;
        }

        static void DeleteProgram(ref int id)
        {
            if (id != 0) GL.DeleteProgram(id);
            id = 0;
        }

        // ------------------------------------------------------------ the resolve
        /// <summary>At render size: Primary depth + C4 → FrameState.ResolvedMotionTex (RG16F) and ResolvedReactiveTex (R8),
        /// using FrameState.Reproj/ReprojRot for A == 0 pixels. motionTex = 0 (no C4): everything from depth, reactive 0.
        /// Leaves GL state as it found it. False (and both FrameState textures 0) if it could not run.</summary>
        public static bool Resolve(int primaryDepthTex, int motionTex)
        {
            if (primaryDepthTex == 0) return Unresolved();
            int w = FrameState.RenderW > 0 ? FrameState.RenderW : resW, h = FrameState.RenderH > 0 ? FrameState.RenderH : resH;
            CheckDepthSize(primaryDepthTex, ref w, ref h);
            if (!EnsureResources(w, h)) return Unresolved();

            if (PackForTaau && Debug == DebugView.Off && ResolvePacked(primaryDepthTex, motionTex)) return true;
            if (packedTex != 0 && !PackForTaau) DeletePacked();
            PackedFrame = -1;
            packedCur = -1;          // the packed linear depth is no longer the previous frame's
            PackedPrevDepthTex = 0;

            bool errorView = Debug == DebugView.Error;
            if (!errorView) TrimDebugResources();
            if (Debug == DebugView.Off && dummyRect != 0) { GL.DeleteTexture(dummyRect); dummyRect = 0; }
            int slot = PrepareRing.SlotFor(FrameState.Frame, errorView);
            if (fbo[slot] == 0 && !CreateSlot(slot)) { DeleteSlot(slot); slot = 0; }

            // zero motion while there is no camera history (first frame, after a reset) or the matrices aren't filled
            // in yet; the upscaler's reset flag does the rest
            float[] m = FrameState.Reproj, r = FrameState.ReprojRot;
            bool history = FrameState.HistoryValid && HasW(m) && HasW(r);

            stResolve.Save(2, 2, true);
            try
            {
                GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, fbo[slot]);
                GL.Viewport(0, 0, resW, resH);
                stResolve.SetForFullscreenPass();
                GL.UseProgram(pResolve.Id);
                GL.UniformMatrix4(pResolve.Reproj, 1, false, m);
                GL.UniformMatrix4(pResolve.ReprojRot, 1, false, r);
                GL.Uniform2(pResolve.JitterUv, FrameState.JitterUvX, FrameState.JitterUvY);
                GL.Uniform2(pResolve.Flags, history ? 1f : 0f, motionTex != 0 ? 1f : 0f);
                GL.Uniform1(pResolve.Depth, 0);
                GL.Uniform1(pResolve.C4, 1);
                Bind2D(0, primaryDepthTex, samplerNearest);
                Bind2D(1, motionTex != 0 ? motionTex : primaryDepthTex, samplerNearest);
                GL.BindVertexArray(vao);
                GL.DrawArrays(PrimitiveType.Triangles, 0, 3);
            }
            finally { stResolve.Restore(); }

            ring.Store(slot, FrameState.Frame);
            lastDepthTex = primaryDepthTex;
            lastC4Tex = motionTex;
            lastResolveFrame = FrameState.Frame;
            FrameState.ResolvedMotionTex = Prepare.motionTex[slot];
            FrameState.ResolvedReactiveTex = reactiveTex;
            resolves++;
            return true;
        }

        /// <summary>The MEFX_PACK resolve (see PackForTaau). False if its program or targets can't be made;
        /// the plain resolve then runs, and TaauBackend reads that frame the unpacked way.</summary>
        static bool ResolvePacked(int primaryDepthTex, int motionTex)
        {
            if (!EnsurePacked()) return false;
            TrimDebugResources();
            if (dummyRect != 0) { GL.DeleteTexture(dummyRect); dummyRect = 0; }
            float[] m = FrameState.Reproj, r = FrameState.ReprojRot;
            bool history = FrameState.HistoryValid && HasW(m) && HasW(r);
            // the linear depth written last time is this frame's "previous depth" if it was written at this size
            int cur = packedCur == 0 ? 1 : 0;
            int prev = packedCur >= 0 && packedPrevW == resW && packedPrevH == resH ? packedLin[packedCur] : 0;

            stResolve.Save(2, 2, true);
            try
            {
                GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, packedFbo[cur]);
                GL.Viewport(0, 0, resW, resH);
                stResolve.SetForFullscreenPass();
                GL.UseProgram(pPackId);
                GL.UniformMatrix4(pPackReproj, 1, false, m);
                GL.UniformMatrix4(pPackReprojRot, 1, false, r);
                GL.Uniform2(pPackJitterUv, FrameState.JitterUvX, FrameState.JitterUvY);
                GL.Uniform2(pPackFlags, history ? 1f : 0f, motionTex != 0 ? 1f : 0f);
                GL.Uniform2(pPackOutSize, (float)Math.Max(1, FrameState.OutputW), (float)Math.Max(1, FrameState.OutputH));
                GL.Uniform2(pPackNearFar, FrameState.ZNear > 0f ? FrameState.ZNear : 0.1f,
                                          FrameState.ZFar > FrameState.ZNear && FrameState.ZFar > 0f ? FrameState.ZFar : 1000f);
                GL.Uniform1(pPackDepth, 0);
                GL.Uniform1(pPackC4, 1);
                GL.Uniform1(pPackDilateTol, PackDilateTol);
                Bind2D(0, primaryDepthTex, samplerNearest);
                Bind2D(1, motionTex != 0 ? motionTex : primaryDepthTex, samplerNearest);
                GL.BindVertexArray(vao);
                GL.DrawArrays(PrimitiveType.Triangles, 0, 3);
            }
            finally { stResolve.Restore(); }

            packedCur = cur;
            packedPrevW = resW; packedPrevH = resH;
            PackedPrevDepthTex = prev;
            PackedFrame = FrameState.Frame;
            lastDepthTex = primaryDepthTex;
            lastC4Tex = motionTex;
            lastResolveFrame = FrameState.Frame;
            FrameState.ResolvedMotionTex = packedTex;
            FrameState.ResolvedReactiveTex = packedTex;
            resolves++;
            packedResolves++;
            return true;
        }

        /// <summary>The packed program (once) and targets (per render size): RGBA16F packed + two R16F linear depths.</summary>
        static bool EnsurePacked()
        {
            if (pPackId == 0)
            {
                if (packTried) return false;
                packTried = true;
                pPackId = CompileProgram("mefx-fullscreen.vsh", "mefx-resolve.fsh", "#define MEFX_PACK 1", out string log);
                if (pPackId == 0) { Core.Log("Temporal: packed resolve unavailable, the plain one stays in use: " + log); return false; }
                pPackReproj = GL.GetUniformLocation(pPackId, Mefx.UReproj);
                pPackReprojRot = GL.GetUniformLocation(pPackId, Mefx.UReprojRot);
                pPackJitterUv = GL.GetUniformLocation(pPackId, Mefx.UJitterUV);
                pPackFlags = GL.GetUniformLocation(pPackId, "mefx_resolveFlags");
                pPackOutSize = GL.GetUniformLocation(pPackId, "mefx_outSize");
                pPackNearFar = GL.GetUniformLocation(pPackId, "mefx_nearFar");
                pPackDilateTol = GL.GetUniformLocation(pPackId, "mefx_dilateTol");
                pPackDepth = GL.GetUniformLocation(pPackId, "primaryDepth");
                pPackC4 = GL.GetUniformLocation(pPackId, "motionC4");
            }
            if (packedTex != 0) return true;
            GL.GetInteger(GetPName.TextureBinding2D, out int prevTex);
            GL.GetInteger(GetPName.DrawFramebufferBinding, out int prevFbo);
            bool ok = true;
            try
            {
                packedTex = MakeTexture(resW, resH, PixelInternalFormat.Rgba16f, PixelFormat.Rgba, PixelType.HalfFloat);
                for (int i = 0; i < 2 && ok; i++)
                {
                    packedLin[i] = MakeTexture(resW, resH, PixelInternalFormat.R16f, PixelFormat.Red, PixelType.HalfFloat);
                    packedFbo[i] = GL.GenFramebuffer();
                    GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, packedFbo[i]);
                    GL.FramebufferTexture2D(FramebufferTarget.DrawFramebuffer, FramebufferAttachment.ColorAttachment0, TextureTarget.Texture2D, packedTex, 0);
                    GL.FramebufferTexture2D(FramebufferTarget.DrawFramebuffer, FramebufferAttachment.ColorAttachment1, TextureTarget.Texture2D, packedLin[i], 0);
                    GL.DrawBuffers(2, twoBuffers);
                    ok = GL.CheckFramebufferStatus(FramebufferTarget.DrawFramebuffer) == FramebufferErrorCode.FramebufferComplete;
                }
            }
            catch (Exception e) { ok = false; Core.Log("Temporal: packed resolve targets: " + e.Message); }
            finally
            {
                GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, prevFbo);
                GL.BindTexture(TextureTarget.Texture2D, prevTex);
            }
            if (!ok) { DeletePacked(); GL.DeleteProgram(pPackId); pPackId = 0; } // packTried stays set: not tried again
            return ok;
        }

        static bool Unresolved()
        {
            PackedFrame = -1;
            packedCur = -1;
            PackedPrevDepthTex = 0;
            FrameState.ResolvedMotionTex = 0;
            FrameState.ResolvedReactiveTex = 0;
            lastDepthTex = lastC4Tex = 0;
            lastResolveFrame = -1;
            return false;
        }

        /// <summary>A projective matrix that was never filled in has an empty w row.</summary>
        static bool HasW(float[] m) => m[3] != 0f || m[7] != 0f || m[11] != 0f || m[15] != 0f;

        /// <summary>The resolve works per texel of Primary, so its targets must have Primary's real size. Checked
        /// against the depth texture itself, only when the texture or the announced size changes.</summary>
        static void CheckDepthSize(int depthTex, ref int w, ref int h)
        {
            if (depthTex != checkedDepthTex || w != checkedW || h != checkedH)
            {
                GL.GetInteger(GetPName.TextureBinding2D, out int prev);
                GL.BindTexture(TextureTarget.Texture2D, depthTex);
                GL.GetTexLevelParameter(TextureTarget.Texture2D, 0, GetTextureParameter.TextureWidth, out int tw);
                GL.GetTexLevelParameter(TextureTarget.Texture2D, 0, GetTextureParameter.TextureHeight, out int th);
                GL.BindTexture(TextureTarget.Texture2D, prev);
                checkedDepthTex = depthTex;
                checkedW = w;
                checkedH = h;
                if (tw > 0 && th > 0 && (tw != w || th != h))
                {
                    if (!sizeMismatchLogged) Core.Log($"Temporal: render size {w}x{h} announced, Primary's depth is {tw}x{th}; resolving at the texture's size");
                    sizeMismatchLogged = true;
                    actualW = tw;
                    actualH = th;
                }
                else actualW = actualH = 0;
            }
            if (actualW > 0) { w = actualW; h = actualH; }
        }
        static int actualW, actualH;

        static void Bind2D(int unit, int tex, int sampler)
        {
            GL.ActiveTexture(TextureUnit.Texture0 + unit);
            GL.BindTexture(TextureTarget.Texture2D, tex);
            GL.BindSampler(unit, sampler);
        }

        // ------------------------------------------------------------ the present
        /// <summary>Draws the output (rectangle or 2D) 1:1 into the bound draw framebuffer at output size, or the
        /// active debug view instead. outputTex = 0: draw the low-res colour bilinear (the game's own blit result).
        /// The caller binds the default framebuffer first (as LoadFrameBuffer(Default) does); the viewport and every
        /// other piece of state are put back as found. Does nothing if EnsureResources failed (check Ready).</summary>
        public static void Present(uint outputTex, bool rectangle, int primaryColorTex, int outW, int outH)
        {
            if (!programsOk || outW <= 0 || outH <= 0) return;
            DebugView view = Debug;
            if (view != DebugView.Off && !DebugInputsReady(view, primaryColorTex)) view = DebugView.Off;
            if (view == DebugView.Off && outputTex == 0 && primaryColorTex == 0) return;

            bool error = view == DebugView.Error;
            stPresent.Save(view == DebugView.Off ? 1 : PrepareGlState.MaxUnits, 1, error);
            try
            {
                GL.Viewport(0, 0, outW, outH);
                stPresent.SetForFullscreenPass();
                GL.BindVertexArray(vao);
                if (view == DebugView.Off) DrawOutput(outputTex, rectangle, primaryColorTex, outW, outH);
                else DrawDebug(view, outputTex, rectangle, primaryColorTex, outW, outH);
            }
            finally { stPresent.Restore(); }
        }

        /// <summary>The normal picture: output 1:1, or the low-res colour through the texture's own filter (as blit.fsh).</summary>
        static void DrawOutput(uint outputTex, bool rectangle, int primaryColorTex, int outW, int outH)
        {
            if (outputTex != 0 && rectangle && pRect.Id == 0) outputTex = 0; // no rectangle program here: the low-res colour as the game's blit
            if (outputTex != 0 && rectangle)
            {
                GL.UseProgram(pRect.Id);
                GL.Uniform1(pRect.Tex, 0);
                BindRect(0, (int)outputTex);
                presentsOutput++;
                lastPresent = "upscaled output (rectangle, 1:1)";
            }
            else if (outputTex != 0)
            {
                GL.UseProgram(p2D.Id);
                GL.Uniform1(p2D.Tex, 0);
                GL.Uniform2(p2D.TargetSize, (float)outW, (float)outH);
                Bind2D(0, (int)outputTex, samplerLinear);
                presentsOutput++;
                lastPresent = "upscaled output (2D)";
            }
            else
            {
                GL.UseProgram(pScene.Id);
                GL.Uniform1(pScene.Tex, 0);
                Bind2D(0, primaryColorTex, 0); // no sampler object: the texture's own filtering, exactly as the game's blit
                presentsBilinear++;
                lastPresent = "low-res colour, bilinear (no upscaled output yet)";
            }
            GL.DrawArrays(PrimitiveType.Triangles, 0, 3);
        }

        static int DummyRect()
        {
            if (dummyRect != 0) return dummyRect;
            dummyRect = GL.GenTexture();
            GL.ActiveTexture(TextureUnit.Texture3);
            GL.BindTexture(TextureTarget.TextureRectangle, dummyRect);
            GL.TexImage2D(TextureTarget.TextureRectangle, 0, PixelInternalFormat.Rgba8, 1, 1, 0, PixelFormat.Rgba, PixelType.UnsignedByte, IntPtr.Zero);
            GL.TexParameter(TextureTarget.TextureRectangle, TextureParameterName.TextureMinFilter, (int)All.Nearest);
            GL.TexParameter(TextureTarget.TextureRectangle, TextureParameterName.TextureMagFilter, (int)All.Nearest);
            return dummyRect;
        }

        static void BindRect(int unit, int tex)
        {
            GL.ActiveTexture(TextureUnit.Texture0 + unit);
            GL.BindTexture(TextureTarget.TextureRectangle, tex);
            GL.BindSampler(unit, 0);
        }

        // ------------------------------------------------------------ debug views
        /// <summary>The current-frame views read what this frame's Resolve read and wrote. Without a resolve this
        /// frame (the game's textures may have been rebuilt since the last one) the normal picture is drawn.</summary>
        static bool DebugInputsReady(DebugView view, int primaryColorTex)
        {
            bool resolved = lastResolveFrame == FrameState.Frame;
            switch (view)
            {
                case DebugView.Motion: return resolved && FrameState.ResolvedMotionTex != 0;
                case DebugView.Reactive: return resolved && FrameState.ResolvedReactiveTex != 0;
                case DebugView.Depth: return resolved && lastDepthTex != 0;
                case DebugView.Source: return primaryColorTex != 0;
                default: return reactiveTex != 0; // error: draws a pattern until it has its data
            }
        }

        static void DrawDebug(DebugView view, uint outputTex, bool rectangle, int primaryColorTex, int outW, int outH)
        {
            GL.UseProgram(pDebug.Id);
            GL.Uniform1(pDebug.Mode, (int)view);
            GL.Uniform1(pDebug.TexA, 0);
            GL.Uniform1(pDebug.TexB, 1);
            GL.Uniform1(pDebug.Out2D, 2);
            GL.Uniform1(pDebug.OutRect, 3);
            GL.Uniform2(pDebug.RenderSize, (float)resW, (float)resH);
            GL.Uniform2(pDebug.TargetSize, (float)outW, (float)outH);
            GL.Uniform1(pDebug.Gain, motionGain);
            GL.Uniform2(pDebug.ZNearFar, FrameState.ZNear > 0f ? FrameState.ZNear : 0.1f, FrameState.ZFar > 0f ? FrameState.ZFar : 1000f);

            // texA, texB (2D), the current output as 2D or as a rectangle; 0 = not used by this view
            int a = 0, b = 0, o2 = 0, oRect = 0, sa = samplerNearest, sb = samplerNearest;
            float isRect = rectangle ? 1f : 0f, errorReady = 0f;
            switch (view)
            {
                case DebugView.Motion:
                    a = FrameState.ResolvedMotionTex;
                    b = lastC4Tex;
                    break;
                case DebugView.Reactive:
                    a = FrameState.ResolvedReactiveTex;
                    break;
                case DebugView.Depth:
                    a = lastDepthTex;
                    break;
                case DebugView.Source:
                    a = primaryColorTex;
                    break;
                case DebugView.Error:
                    errorShownFrame = -1;
                    if (ring.ErrorInputs(outputTex != 0 && prevOutTex != 0, FrameState.OutputFrame, out int slot))
                    {
                        errorReady = 1f;
                        errorShownFrame = FrameState.OutputFrame;
                        a = motionTex[slot];
                        b = prevOutTex;
                        sa = sb = samplerLinear;
                        if (rectangle) oRect = (int)outputTex;
                        else o2 = (int)outputTex;
                    }
                    break;
            }
            float hasB = b != 0 ? 1f : 0f;
            // every sampler of the program gets a complete texture of its own kind, used or not: whatever the game
            // left on these units (a shadow map with depth comparison, say) must not be what the driver validates
            if (a == 0) a = reactiveTex;
            if (b == 0) b = a;
            if (o2 == 0) o2 = a;
            if (oRect == 0) oRect = DummyRect();
            Bind2D(0, a, sa);
            Bind2D(1, b, sb);
            Bind2D(2, o2, samplerLinear);
            BindRect(3, oRect);
            GL.Uniform3(pDebug.Flags, hasB, isRect, errorReady);
            GL.DrawArrays(PrimitiveType.Triangles, 0, 3);
            presentsDebug++;
            lastPresent = "debug view " + view.ToString().ToLowerInvariant();

            if (view == DebugView.Error && outputTex != 0) CopyOutput(outputTex, rectangle, outW, outH);
        }

        /// <summary>Error view only: keeps a GL_TEXTURE_2D copy of the output just displayed, to compare the next one with.
        /// Called inside Present's saved state (the framebuffer binding is restored by the caller).</summary>
        static void CopyOutput(uint outputTex, bool rectangle, int outW, int outH)
        {
            if (ring.PrevOutputFrame == FrameState.OutputFrame && prevOutTex != 0) return; // same output shown again: keep the older copy
            if (prevOutTex == 0 || prevOutW != outW || prevOutH != outH)
            {
                DeletePrevOutput();
                GL.ActiveTexture(TextureUnit.Texture1);
                prevOutTex = MakeTexture(outW, outH, PixelInternalFormat.Rgba8, PixelFormat.Rgba, PixelType.UnsignedByte);
                prevOutFbo = GL.GenFramebuffer();
                GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, prevOutFbo);
                GL.FramebufferTexture2D(FramebufferTarget.DrawFramebuffer, FramebufferAttachment.ColorAttachment0, TextureTarget.Texture2D, prevOutTex, 0);
                GL.DrawBuffer(DrawBufferMode.ColorAttachment0);
                if (GL.CheckFramebufferStatus(FramebufferTarget.DrawFramebuffer) != FramebufferErrorCode.FramebufferComplete) { DeletePrevOutput(); return; }
                prevOutW = outW;
                prevOutH = outH;
            }
            // the copy must not be bound for sampling while it is the render target
            GL.ActiveTexture(TextureUnit.Texture1);
            GL.BindTexture(TextureTarget.Texture2D, 0);
            GL.BindFramebuffer(FramebufferTarget.DrawFramebuffer, prevOutFbo);
            if (rectangle)
            {
                GL.UseProgram(pRect.Id);
                GL.Uniform1(pRect.Tex, 0);
                Bind2D(0, 0, 0);
                BindRect(0, (int)outputTex);
            }
            else
            {
                GL.UseProgram(p2D.Id);
                GL.Uniform1(p2D.Tex, 0);
                GL.Uniform2(p2D.TargetSize, (float)outW, (float)outH);
                Bind2D(0, (int)outputTex, samplerLinear);
            }
            GL.DrawArrays(PrimitiveType.Triangles, 0, 3);
            ring.PrevOutputFrame = FrameState.OutputFrame;
        }

        // ------------------------------------------------------------ programs
        /// <summary>Compiles a program from two embedded shader files (helper for Final's overlay). 0 on failure.</summary>
        public static int CompileProgram(string vsName, string fsName, out string log) => CompileProgram(vsName, fsName, null, out log);

        /// <summary>As above, with lines (for example "#define X 1") inserted after the fragment shader's #version line.</summary>
        public static int CompileProgram(string vsName, string fsName, string fragmentDefines, out string log)
        {
            return CompileProgramText(vsName, fsName, LoadShaderSource(fsName), fragmentDefines, out log);
        }

        /// <summary>As above, with the fragment shader's text given (fsName is only its name in messages).</summary>
        public static int CompileProgramText(string vsName, string fsName, string fsSrc, string fragmentDefines, out string log)
        {
            log = null;
            string vsSrc = LoadShaderSource(vsName);
            if (vsSrc == null) { log = "missing shader " + Mefx.ShaderResourcePrefix + vsName; return 0; }
            if (fsSrc == null) { log = "missing shader " + Mefx.ShaderResourcePrefix + fsName; return 0; }
            if (!string.IsNullOrEmpty(fragmentDefines)) fsSrc = InsertAfterVersion(fsSrc, fragmentDefines);

            int vs = CompileShader(ShaderType.VertexShader, vsSrc, vsName, ref log);
            if (vs == 0) return 0;
            int fs = CompileShader(ShaderType.FragmentShader, fsSrc, fsName, ref log);
            if (fs == 0) { GL.DeleteShader(vs); return 0; }

            int id = GL.CreateProgram();
            GL.AttachShader(id, vs);
            GL.AttachShader(id, fs);
            GL.LinkProgram(id);
            GL.GetProgram(id, GetProgramParameterName.LinkStatus, out int ok);
            string info = GL.GetProgramInfoLog(id);
            GL.DetachShader(id, vs);
            GL.DetachShader(id, fs);
            GL.DeleteShader(vs);
            GL.DeleteShader(fs);
            if (ok == 0)
            {
                log = $"link {vsName} + {fsName}: {info}";
                GL.DeleteProgram(id);
                return 0;
            }
            log = string.IsNullOrWhiteSpace(info) ? null : info;
            return id;
        }

        static int CompileShader(ShaderType type, string src, string name, ref string log)
        {
            int s = GL.CreateShader(type);
            GL.ShaderSource(s, src);
            GL.CompileShader(s);
            GL.GetShader(s, ShaderParameter.CompileStatus, out int ok);
            if (ok != 0) return s;
            log = $"compile {name}: {GL.GetShaderInfoLog(s)}";
            GL.DeleteShader(s);
            return 0;
        }

        /// <summary>Puts `lines` on the line after "#version ..." (GLSL wants #version first), or first if there is none.</summary>
        internal static string InsertAfterVersion(string src, string lines)
        {
            int v = src.IndexOf("#version", StringComparison.Ordinal);
            if (v < 0) return lines + "\n" + src;
            int eol = src.IndexOf('\n', v);
            if (eol < 0) return src + "\n" + lines + "\n";
            return src.Substring(0, eol + 1) + lines + "\n" + src.Substring(eol + 1);
        }

        /// <summary>Reads an embedded GLSL file (Mefx.ShaderResourcePrefix + name) from this assembly. Null if missing.</summary>
        public static string LoadShaderSource(string name)
        {
            using var s = typeof(Prepare).Assembly.GetManifestResourceStream(Mefx.ShaderResourcePrefix + name);
            if (s == null) return null;
            using var r = new StreamReader(s);
            return r.ReadToEnd();
        }

        // ------------------------------------------------------------ report
        public static string Stats()
        {
            if (!programsTried && Debug == DebugView.Off) return null;
            if (!programsOk) return "Prepare: shaders unavailable (" + (failure ?? "not compiled yet") + ")";
            if (!Ready) return "Prepare: no resolve targets (" + (failure ?? "not created yet") + ")";
            var c = CultureInfo.InvariantCulture;
            string s = string.Format(c, "Prepare: resolve {0}x{1} ({2}), {3} resolves ({7} packed for TAAU); present: {4} ({5} upscaled, {6} bilinear, {8} debug)",
                resW, resH, PackedFrame == FrameState.Frame && PackedFrame >= 0 ? "packed for TAAU: RGBA16F dilated motion/expected depth/reactive + R16F linear depth" : "RG16F motion + R8 reactive",
                resolves, lastPresent, presentsOutput, presentsBilinear, packedResolves, presentsDebug);
            if (Debug == DebugView.Off) return s;
            s += "\nDebug view " + Debug.ToString().ToLowerInvariant() + ": ";
            switch (Debug)
            {
                case DebugView.Motion:
                    s += string.Format(c, "hue = direction of prevUV - curUV (where the pixel came from, y up), full brightness at {0:0.#} render px per frame (gain {1:0.###}; the legend shows wheel and number); dots = explicit vectors (C4.A = 1), plain = derived from depth.", 1f / motionGain, motionGain);
                    break;
                case DebugView.Reactive: s += "the reactive mask the upscaler gets (C4.B), white = 1."; break;
                case DebugView.Depth: s += string.Format(c, "linear distance on a log scale: black = ZNear ({0:0.###}), white = ZFar ({1:0.#}), each step of brightness the same ratio of distance; blue = depth 1 (sky).", FrameState.ZNear, FrameState.ZFar); break;
                case DebugView.Source: s += "this frame's low-res colour, nearest-upsampled."; break;
                case DebugView.Error:
                    s += "|displayed output - previous displayed output warped by that frame's motion| x8. Black = consistent, dark blue = came from off screen, purple checks = no data yet. " +
                         (errorShownFrame >= 0 ? $"Comparing frames {errorShownFrame - 1} and {errorShownFrame} (now rendering {FrameState.Frame})." : "Waiting for two consecutive outputs.");
                    break;
            }
            if (Debug != DebugView.Error)
                s += $" This view shows the frame being rendered now; the world image (and the error view) are {FrameState.Lag} frame(s) older.";
            return s;
        }
    }
}
