using System.Collections.Generic;

namespace MacDisplay.Temporal
{
    // Every name, location and encoding that more than one part of the upscaler depends on.

    /// <summary>How a shader program is changed by the injector.</summary>
    public enum Family
    {
        /// <summary>Not touched: GUI, post, shadow, OIT variants, offscreen.</summary>
        None = 0,
        /// <summary>Writes "use depth" (A=0) plus its reactive constant. No varyings.</summary>
        Static,
        /// <summary>Static with MEFX_REACTIVE &gt; 0 (cube particles, instanced in v1, lines, gears, wireframe).</summary>
        Reactive,
        /// <summary>Writes explicit velocity from mefx_prevClip (standard, entityanimated and their copies).</summary>
        Dynamic,
        /// <summary>transparentcompose: writes the OIT coverage into B.</summary>
        Compose,
        /// <summary>v2: explicit velocity from a per-instance previous matrix or position.</summary>
        DynamicInstanced,
    }

    public enum DebugView { Off = 0, Motion, Reactive, Depth, Source, Error }

    public enum JitterMode { On = 0, Off, Freeze }

    /// <summary>Names and constants shared by the C# side and the injected GLSL.</summary>
    public static class Mefx
    {
        // ------------------------------------------------------------ velocity target "C4"
        /// <summary>Fragment output location of the motion target, and its colour-attachment index on Primary.</summary>
        public const int MotionLocation = 4;
        /// <summary>GL_COLOR_ATTACHMENT0 + MotionLocation.</summary>
        public const int MotionAttachmentEnum = 0x8CE0 + MotionLocation;
        /// <summary>GL_RGBA16F. Render size, same as Primary.</summary>
        public const int MotionInternalFormat = 0x881A;
        /// <summary>Clear value: RG 0, B (reactive) 0, A 0 = "derive from depth".</summary>
        public static readonly float[] MotionClear = { 0f, 0f, 0f, 0f };
        /// <summary>A channel: velocity in RG is explicit (written by a Dynamic program).</summary>
        public const float AExplicit = 1f;
        /// <summary>A channel: the resolve computes camera motion from depth.</summary>
        public const float AFromDepth = 0f;
        // RG = prevUV - curUVunjittered, in UV units (0..1 across the render target), GL orientation (y up).
        // B  = reactive 0..1 (raised with MAX by transparentcompose).

        // ------------------------------------------------------------ GLSL identifiers
        public const string MotionOut = "mefx_motion";            // layout(location = 4) out vec4
        public const string PrevClipVarying = "mefx_prevClip";    // vec3: previous clip xyw
        public const string DefReactive = "MEFX_REACTIVE";        // float constant per program
        public const string DefMotionFn = "MEFX_MOTION";          // vec4 MEFX_MOTION() in the FS
        public const string DefInjected = "MEFX_INJECTED";        // defined to the family number in injected shaders

        // shared uniforms, uploaded by ShaderInject's ShaderProgramBase.Use() postfix from FrameState
        public const string UPrevViewProj = "mefx_prevViewProj";  // mat4: Pprev(unjittered, same kind) * Vprev
        public const string UCamDelta = "mefx_camDelta";          // vec3: CameraPos_cur - CameraPos_prev
        public const string UInvRenderSize = "mefx_invRenderSize";// vec2: 1/render size
        public const string UJitterUV = "mefx_jitterUV";          // vec2: this frame's jitter in UV units

        // per draw, uploaded by History
        public const string UPrevModel = "mefx_prevModelMatrix";  // mat4
        public const string UHasPrevModel = "mefx_hasPrevModel";  // int: 1 = mefx_prevModelMatrix valid
        public const string UHasPrevBones = "mefx_hasPrevBones";  // int: 1 = MefxPrevBones valid

        // previous bone matrices: layout(std140) uniform MefxAnimationPrev { mat4 values[MAXANIMATEDELEMENTS]; } MefxPrevBones;
        public const string PrevBonesBlock = "MefxAnimationPrev";
        public const string PrevBonesInstance = "MefxPrevBones";
        /// <summary>Uniform-buffer binding point of MefxAnimationPrev. The game's Animation block uses 0.</summary>
        public const int PrevBonesBinding = 1;

        // the resolve reads these, computed by Jitter
        public const string UReproj = "mefx_reproj";              // mat4: Pprev*Vprev*T(delta)*inverse(Pcur_jit*Vcur)
        public const string UReprojRot = "mefx_reprojRot";        // mat4: same with delta = 0 (sky, depth == 1)

        // ------------------------------------------------------------ embedded resources
        /// <summary>Logical-name prefix of the GLSL files embedded from src/Temporal/Shaders/.</summary>
        public const string ShaderResourcePrefix = "mefx/";
        /// <summary>Logical name of the native library embedded by MacDisplay.csproj (when native/bin/libvsupscale.dylib exists).</summary>
        public const string NativeResource = "libvsupscale.dylib";

        // ------------------------------------------------------------ what the upscaler consumes (interop, measured)
        // Prepare's resolve pass turns C4 + depth into exactly these, at render size:
        /// <summary>GL_RG16F GL_TEXTURE_2D: (prevNDC - curNDC) * 0.5 = prevUV - curUV, GL y-up, from UNJITTERED matrices.
        /// MetalFX: motionVectorScale = (+inputW, +inputH), jitteredMotionVectorsEnabled = NO.</summary>
        public const int ResolvedMotionFormat = 0x822F;
        /// <summary>GL_R8 GL_TEXTURE_2D reactive mask, 0..1.</summary>
        public const int ResolvedReactiveFormat = 0x8229;
        /// <summary>Frames between submit and display for a pipelined backend (MetalFX; interop: lag 2 with 3 buffer sets).
        /// Only the initial value of FrameState.Lag: the backend in use sets it (the default GLSL upscaler, TaauBackend, is
        /// immediate: lag 0). Backend order (Upscaler): taau, metalfx; bilinear only when forced.</summary>
        public const int DefaultLag = 2;
        // Jitter: k = frame % phases + 1; jx = Halton(k,2) - 0.5, jy = Halton(k,3) - 0.5 (input pixels);
        // phases = max(8, ceil(8 * (outW/inW)^2)). Applied as an NDC translation after the projection:
        // for every column c: P[c*4+0] += (2*jx/inW) * P[c*4+3]; P[c*4+1] += (2*jy/inH) * P[c*4+3].
        // MetalFX jitterOffset = (+jx, +jy), no sign change. Texture LOD bias = log2(inW/outW).
        // FrameState.JitterUvX/Y = +JitterPx / render size (Primary's live size); Reproj/ReprojRot are composed in doubles.
        // Depth: standard GL depth copied to R32F, depthReversed = NO. autoExposure off, preExposure 1.

        // ------------------------------------------------------------ presets
        // The game's own Resolution setting (ClientSettings.SSAA) stays the render scale. A preset is only a shortcut
        // the player picks to set it; nothing changes the player's setting on its own.
        public static readonly (string Code, string Name, float Scale)[] Presets =
        {
            ("native", "Native resolution, temporal anti-aliasing", 1f),
            ("quality", "Quality (67%)", 2f / 3f),
            ("balanced", "Balanced (58%)", 0.58f),
            ("performance", "Performance (50%)", 0.5f),
        };

        // ------------------------------------------------------------ reactive constants
        /// <summary>Default MEFX_REACTIVE per pass name for Static/Reactive programs. measuring tunes these values.</summary>
        public static readonly IReadOnlyDictionary<string, float> ReactiveDefaults = new Dictionary<string, float>
        {
            ["particlescube"] = 0.8f,
            ["instanced"] = 1f,
            ["lines"] = 1f,
            ["machinegear"] = 1f,
            ["wireframe"] = 0.5f,
        };

        /// <summary>Family per pass name for the programs the report lists. Unknown names are
        /// classified by ShaderInject's pattern rules.</summary>
        public static readonly IReadOnlyDictionary<string, Family> KnownFamilies = new Dictionary<string, Family>
        {
            ["chunkopaque"] = Family.Static,
            ["chunktopsoil"] = Family.Static,
            ["sky"] = Family.Static,
            ["nightsky"] = Family.Static,
            ["celestialobject"] = Family.Static,
            ["decals"] = Family.Static,
            ["autocamera"] = Family.Static,
            ["region"] = Family.Static,          // Farseer
            ["wireframe"] = Family.Reactive,
            ["lines"] = Family.Reactive,
            ["particlescube"] = Family.Reactive, // v2: DynamicInstanced
            ["instanced"] = Family.Reactive,     // v2: DynamicInstanced
            ["machinegear"] = Family.Reactive,
            ["standard"] = Family.Dynamic,
            ["entityanimated"] = Family.Dynamic,  // only the USEOIT=0 variants: the OIT variant (and Primitive Survival's
                                                  // copy, registered with Oit = true) has outputs at location 4+ and is
                                                  // skipped by the injector's location rule
            ["transparentcompose"] = Family.Compose,
            // untouched (listed so pattern rules never pick them up)
            ["chunkliquid"] = Family.None, ["chunktransparent"] = Family.None, ["chunkliquiddepth"] = Family.None,
            ["chunkshadowmap"] = Family.None, ["shadowmapentityanimated"] = Family.None,
            ["particlesquad"] = Family.None, ["particlesquad2d"] = Family.None,
            ["clouds"] = Family.None, ["cloudvolumetric"] = Family.None, ["cloudmap"] = Family.None, ["aurora"] = Family.None,
            ["blockhighlights"] = Family.None, ["helditem"] = Family.None, ["colorgrade"] = Family.None,
            ["final"] = Family.None, ["blit"] = Family.None, ["luma"] = Family.None, ["findbright"] = Family.None,
            ["blur"] = Family.None, ["godrays"] = Family.None, ["ssao"] = Family.None, ["bilateralblur"] = Family.None,
            ["gui"] = Family.None, ["guigear"] = Family.None, ["guitopsoil"] = Family.None, ["texture2texture"] = Family.None,
            ["debugdepthbuffer"] = Family.None, ["woittest"] = Family.None, ["rift"] = Family.None,
            ["sleepoverlay"] = Family.None, ["poison"] = Family.None,
        };
    }
}
