namespace MacDisplay.Temporal
{
    // Read-only shape. Work packages assign the fields they are listed as writers of, and
    // read the rest. Never add or rename fields; request it in your report.
    //
    // All matrices are column-major float[16], GL convention, same as the game's float[] matrices.
    public static class FrameState
    {
        // ------------------------------------------------------------ written by Jitter, MainRenderLoop prefix
        /// <summary>Incremented once per world frame (MainRenderLoop prefix).</summary>
        public static long Frame;
        /// <summary>This frame's jitter in render pixels, in (-0.5, 0.5), exactly as added to the projection.</summary>
        public static float JitterPxX, JitterPxY;
        /// <summary>JitterPx / render size (what the shaders subtract from gl_FragCoord-derived UVs).</summary>
        public static float JitterUvX, JitterUvY;

        /// <summary>Main perspective: jittered (as uploaded by the game), unjittered, and last frame's unjittered.</summary>
        public static readonly float[] ProjMainJit = new float[16], ProjMainUnjit = new float[16], ProjMainUnjitPrev = new float[16];
        /// <summary>First-person hand perspective (EntityPlayerShapeRenderer, hand FOV). Valid flags below.</summary>
        public static readonly float[] ProjHandJit = new float[16], ProjHandUnjit = new float[16], ProjHandUnjitPrev = new float[16];
        public static bool HandValid, HandPrevValid;

        /// <summary>Camera view at the origin (CameraMatrixOriginf): this frame and last frame.</summary>
        public static readonly float[] ViewCur = new float[16], ViewPrev = new float[16];
        /// <summary>EntityPlayer.CameraPos, this and last frame (doubles: world coordinates are large).</summary>
        public static double CamX, CamY, CamZ, PrevCamX, PrevCamY, PrevCamZ;
        /// <summary>CameraPos_cur - CameraPos_prev as floats (the mefx_camDelta uniform).</summary>
        public static readonly float[] CamDelta = new float[3];

        /// <summary>Pprev_unjit * Vprev for the main and the hand projection (the mefx_prevViewProj uniform).</summary>
        public static readonly float[] PrevViewProjMain = new float[16], PrevViewProjHand = new float[16];
        /// <summary>For the resolve: Pprev*Vprev*T(delta)*inverse(Pcur_jit*Vcur), and the same with delta = 0.</summary>
        public static readonly float[] Reproj = new float[16], ReprojRot = new float[16];
        /// <summary>True when last frame's camera history is valid. Judged at the Opaque stage (false before it in every
        /// frame). False on the first frame, on a cut (camera, FOV or warp jump, new world) and on a frame whose reset
        /// was requested before it was judged. The frame after a reset is valid: its history is the reset frame.
        /// While false, every consumer computes zero motion: ShaderInject uploads a zero mefx_prevViewProj, Prepare writes zero
        /// motion, TaauBackend drops its history for the frame.</summary>
        public static bool HistoryValid;

        public static float ZNear, ZFar;

        /// <summary>Last frame's values of the vertexwarp.vsh uniforms (DefaultShaderUniforms), for exact warps.</summary>
        public static float PrevTimeCounter, PrevWindWaveCounter, PrevWindWaveCounterHighFreq, PrevWaterWaveCounter,
                            PrevWindSpeed, PrevGlobalWarpIntensity, PrevGlitchWaviness;
        public static readonly float[] PrevPlayerPos = new float[3];

        // ------------------------------------------------------------ written by Frame
        /// <summary>Render size (Primary) and output size (window framebuffer) in pixels. Written at framebuffer setup
        /// (before the first frame) and again at every blit.</summary>
        public static int RenderW, RenderH, OutputW, OutputH;
        /// <summary>True while the upscaler replaces this frame's BlitPrimaryToDefault. Written every frame at the blit,
        /// before the Ortho stage, false included.</summary>
        public static bool Engaged;
        /// <summary>GL texture id of Primary's motion attachment (C4), 0 if not attached.</summary>
        public static int MotionTex;
        /// <summary>Pipelining depth in use (submit of frame N is displayed at frame N + Lag). 0 with an immediate
        /// backend (the default GLSL upscaler); set by Upscaler when a backend is configured.</summary>
        public static int Lag = Mefx.DefaultLag;
        /// <summary>Upscaled output acquired this frame (output size), from Lag frames ago. GL_TEXTURE_RECTANGLE or
        /// GL_TEXTURE_2D: Upscaler.OutputIsRectangle says which. With the GLSL upscaler it is the history before
        /// sharpening, RGBA16F with the accumulated weight in alpha: sample rgb only.
        /// 0 = none (nothing ready yet, or made before the last cut): present this frame's low-res colour through its
        /// own filter, as the game's blit does. Written every frame at the blit (Frame/Upscaler.Acquire).</summary>
        public static uint OutputTex;
        /// <summary>Number of the world frame (FrameState.Frame) whose upscale OutputTex holds.</summary>
        public static long OutputFrame;

        // ------------------------------------------------------------ written by Prepare
        /// <summary>The resolve pass outputs for this frame (GL_TEXTURE_2D, render size): RG16F motion, R8 reactive.</summary>
        public static int ResolvedMotionTex, ResolvedReactiveTex;

        // ------------------------------------------------------------ written through Temporal.RequestReset
        /// <summary>Set by anyone (Temporal.RequestReset); consumed by Upscaler at the next submit (Reset = 1).</summary>
        public static bool ResetPending;
        public static string ResetReason;
    }
}
