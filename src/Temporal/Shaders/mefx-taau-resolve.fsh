#version 410 core
// =====================================================================================================================
// TaauBackend.cs. The temporal upscaler: temporal anti-aliasing + upscaling in one fullscreen pass at
// OUTPUT resolution. The
// algorithm and its arithmetic are unchanged. What differs from the spike's file (each marked "TaauBackend:" below):
//   1. the reprojection of the closest sample comes as one matrix (the game's camera is camera-relative, so there is
//      no world space to pass through): uReproj replaces uPrevViewProj * uInvViewProjJ, same product;
//   2. a sample at depth 1 (sky) uses uReprojRot, the same matrix without the camera translation, as the motion
//      resolve does (mefx-resolve.fsh). The spike's background carried zero motion, so the case did not arise there;
//   3. the reactive mask is on by default, its lookup is clamped to the texture, and uReactiveScale scales it;
//   4. a non-finite result is replaced by this frame's own colour instead of being written into the history.
// #version 410: textureGather needs GLSL 4.00. It links with mefx-fullscreen.vsh (330), which GLSL 4.10 allows.
//
// Drawn with mefx-fullscreen.vsh into a framebuffer whose colour attachment is this frame's history texture (output
// size, RGBA16F), viewport = output size, no blending, no depth test. Two history textures are ping-ponged: last
// frame's is read in uHistory, this frame's is written. mefx-taau-rcas.fsh then draws the new history, sharpened,
// into the window.
//
// Compile-time options (insert "#define NAME value" lines right after the #version line):
//   TAAU_MV_FROM_DEPTH  1 = derive camera-only motion from depth + the matrices (no motion texture needed)
//                       0 = read per-pixel motion from uMotion                                     (default 0)
//   TAAU_HISTORY_ALPHA  1 = history alpha stores the accumulated sample weight (needs RGBA16F history)
//                       0 = no weight stored; a fixed uMaxAccum is assumed                         (default 1)
//   TAAU_REACTIVE       1 = read uReactive (1 = do not trust history at this pixel)               (default 1)
//
// Inputs (all input-resolution textures are read with texelFetch / textureGather; TaauBackend binds its own sampler
// objects, so the game's texture parameters are neither relied on nor changed):
//   uColor        sampler2D  input res   current frame colour, display-referred LDR (Primary C0 after final, before GUI)
//   uDepth        sampler2D  input res   current frame depth, GL window depth (0 = near, 1 = far)
//   uPrevDepth    sampler2D  input res   previous frame's depth (TaauBackend's R32F copy)
//   uMotion       sampler2D  input res   RG16F, (prevUV - curUV) in UV units, GL y-up, from UNjittered matrices
//                                        (Prepare's resolve; only if TAAU_MV_FROM_DEPTH == 0)
//   uReactive     sampler2D  input res   R8, 0..1 (Prepare's resolve; only if TAAU_REACTIVE == 1)
//   uHistory      sampler2D  output res  previous resolve output; GL_LINEAR, GL_CLAMP_TO_EDGE
// Uniforms:
//   uInSize       vec2   input size in pixels
//   uOutSize      vec2   output size in pixels
//   uJitter       vec2   this frame's sub-pixel jitter in INPUT pixels, exactly as applied to the projection:
//                        ndc.xy += 2.0 * uJitter / uInSize   (FrameState.JitterPxX/Y)
//   uReproj       mat4   this frame's JITTERED NDC -> previous frame's UNjittered clip space
//                        (FrameState.Reproj = Pprev * Vprev * T(camera delta) * inverse(Pcur_jittered * Vcur))
//   uReprojRot    mat4   the same without the camera translation, for depth 1 (FrameState.ReprojRot)
//   uNearFar      vec2   near / far plane distances (for linear depth in the disocclusion test)
//   uReset        float  1.0 = drop all history this frame (first frame, teleport, resize, camera cut)
//   uMaxAccum       float  cap on accumulated history weight for still pixels, in frames          (tuned: 12)
//   uMaxAccumMoving float  cap for pixels moving >= 2 output pixels per frame (blended by speed)    (tuned: 2)
//   uSoftKernel     float  width of the fallback (no-history) reconstruction kernel, input pixels   (tuned: 0.75)
//   uClipDamp       float  how strongly a large history clip lowers history weight (anti-ghosting) (tuned: 3)
//   uClipGamma      float  variance-clip box half-size in std. deviations, still pixels             (tuned: 2.0)
//   uClipGammaMoving float same, for pixels moving >= 1 output pixel per frame (blended by speed)  (tuned: 1.0)
//   uDisoccTol      float  relative linear-depth difference treated as disocclusion (tuned: 0.03; 0.01-0.1 equal)
//   uSharpKernel    float  current-frame reconstruction kernel scale, in output pixels (tuned: 1.4 at 2x, 1.2 below)
//   uReactiveScale  float  how much of the reactive mask is applied, 0..1                           (1 = as given)
//   uHistCubic      float  the history read's cubic a, used with TAAU_HIST_KEYS 1      (spike -0.5; game -0.75)
//   uHistUnsharp    float  (1 + k) * cubic - k * bilinear history read                   (spike 0; game 0)
//   uSoftMix        float  cur = mix(soft, sharp, h * uSoftMix)                          (spike 0.5; game 0.5)
//   TaauBackend's defaults differ from the spike's where other values measured better (kernel 1.0, maxaccummoving 1,
//   histcubic -0.75); the TaauBackend harness sets the spike's values to compare.
// Output: rgb = new history colour, a = accumulated weight (TAAU_HISTORY_ALPHA) or 1.
// =====================================================================================================================
#ifndef TAAU_MV_FROM_DEPTH
#define TAAU_MV_FROM_DEPTH 0
#endif
// 0 = no weight stored (uMaxAccum assumed); 1 = alpha holds the weight (RGBA16F);
//        2 = the weight in a 2-bit alpha (RGB10_A2), quantised with per-pixel dither so its average is kept;
//        3 = the weight in a 2-bit alpha (RGB10_A2) on the levels 1, 2, 4 and maxStore, rounded up (a young
//            history climbs 1 -> 2 -> 4 -> full in three frames instead of being trusted fully at once)
#ifndef TAAU_HISTORY_ALPHA
#define TAAU_HISTORY_ALPHA 1
#endif
#ifndef TAAU_REACTIVE
#define TAAU_REACTIVE 1
#endif
// cost options (the tiers in TaauBackend.cs pick them; each is also a compile-time switch here):
//   TAAU_PACKED    1 = uMotion is the packed per-render-pixel texture of mefx-resolve.fsh (MEFX_PACK 1): dilated
//                      motion, expected previous depth with the camera-only flag, reactive; uPrevDepth is linear
//                      depth (R16F) written by that pass. 0 = uMotion/uReactive/uDepth raw, as TaauBackend had it.
//   TAAU_HIST_TAPS 5 = 5-tap Catmull-Rom history read; 1 = one bilinear tap (softer history, 4 fewer reads)
//   TAAU_NEIGH     9 = 3x3 neighbourhood; 5 = the centre and its four edge neighbours
//   TAAU_ALPHA_CR  1 = the history weight comes from the Catmull-Rom read itself (one read fewer)
#ifndef TAAU_PACKED
#define TAAU_PACKED 0
#endif
#ifndef TAAU_HIST_TAPS
#define TAAU_HIST_TAPS 5
#endif
#ifndef TAAU_NEIGH
#define TAAU_NEIGH 9
#endif
#ifndef TAAU_ALPHA_CR
#define TAAU_ALPHA_CR 0
#endif
// TAAU_HIST_KEYS 1 = the history read uses Keys' cubic with a = uHistCubic instead of Catmull-Rom (a = -0.5)
#ifndef TAAU_HIST_KEYS
#define TAAU_HIST_KEYS 0
#endif
//   TAAU_LIGHT     1 = (needs TAAU_PACKED) the current frame is one bilinear read of uColor at this output pixel's
//                      position on the jittered grid, and the clip box comes precomputed per render pixel from
//                      mefx-taau-box.fsh (uBoxMin, uBoxMax): 4 reads per output pixel instead of 9 + the moments
#ifndef TAAU_LIGHT
#define TAAU_LIGHT 0
#endif
#ifndef TAAU_SEPARABLE
#define TAAU_SEPARABLE 0
#endif
// Cost experiments only (leave at 1): TAAU_DILATE 0 = motion from the nearest input pixel instead of the closest-depth
// pixel in the 3x3; TAAU_DISOCC 0 = skip the previous-depth disocclusion test.
#ifndef TAAU_DILATE
#define TAAU_DILATE 1
#endif
#ifndef TAAU_DISOCC
#define TAAU_DISOCC 1
#endif

// TAAU_MEDIUMP (cost experiment only): desktop GLSL ignores precision qualifiers (GLSL 4.10 section 4.7), and Apple's
// GL compiles every float as 32-bit whatever is written here (measured).
#ifdef TAAU_MEDIUMP
precision mediump float;
precision mediump sampler2D;
#endif
uniform sampler2D uColor, uDepth, uPrevDepth, uMotion, uReactive, uHistory;
uniform vec2  uInSize, uOutSize, uJitter, uNearFar;
uniform mat4  uReproj, uReprojRot;                        // TaauBackend: one product instead of uInvViewProjJ and uPrevViewProj
// the history read's sharpness. uHistCubic = the cubic's 'a' (-0.5 = Catmull-Rom, the spike's; more negative =
// less blur per reprojection), uHistUnsharp = k in (1 + k) * cubic - k * bilinear (0 = off; the bilinear read is the
// weight read the shader does anyway). Both interpolate exactly at whole-pixel offsets, so a still camera is unchanged.
uniform float uHistCubic, uHistUnsharp;
// how fast this frame's reconstruction goes from the soft (no-history) kernel to the sharp one as history builds:
// cur = mix(soft, sharp, h * uSoftMix) (0.5 = the spike's: fully sharp from 2 frames of history)
uniform float uSoftMix;
uniform float uReset, uMaxAccum, uMaxAccumMoving, uClipGamma, uClipGammaMoving, uDisoccTol, uSharpKernel, uSoftKernel, uClipDamp, uReactiveScale;
#if TAAU_LIGHT
uniform sampler2D uBoxMin, uBoxMax;
#endif
layout(location = 0) out vec4 oHistory;

vec3 toYCoCg(vec3 c) { return vec3(dot(c, vec3(0.25, 0.5, 0.25)), dot(c, vec3(0.5, 0.0, -0.5)), dot(c, vec3(-0.25, 0.5, -0.25))); }
vec3 fromYCoCg(vec3 c) { return vec3(c.x + c.y - c.z, c.x + c.z, c.x - c.y - c.z); }
float linearDepth(float d) { float z = d * 2.0 - 1.0; return 2.0 * uNearFar.x * uNearFar.y / (uNearFar.y + uNearFar.x - z * (uNearFar.y - uNearFar.x)); }

// Clip q towards the centre of [bmin, bmax] (Playdead / INSIDE style).
vec3 clipAABB(vec3 q, vec3 bmin, vec3 bmax) {
    vec3 c = 0.5 * (bmax + bmin), e = 0.5 * (bmax - bmin) + 1e-5, v = q - c, a = abs(v / e);
    float m = max(a.x, max(a.y, a.z));
    return m > 1.0 ? c + v / m : q;
}

// 5-tap Catmull-Rom using bilinear taps (corners dropped), normalised. Returns rgba.
vec4 historyCatmullRom(vec2 uv) {
    vec2 pos = uv * uOutSize, tc1 = floor(pos - 0.5) + 0.5, f = pos - tc1;
    vec2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
    vec2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
    vec2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
    vec2 w3 = f * f * (-0.5 + 0.5 * f);
    // Keys' cubic with a = uHistCubic (TAAU_HIST_KEYS 1; TaauBackend compiles it whenever histcubic is not
    // -0.5). Its weights are linear in a: the Catmull-Rom ones above plus (a + 0.5) times their derivative in a.
#if TAAU_HIST_KEYS
    float k = uHistCubic + 0.5; vec2 g = 1.0 - f;
    w0 += k * f * g * g; w1 -= k * f * f * g; w2 -= k * g * g * f; w3 += k * g * f * f;
#endif
    vec2 w12 = w1 + w2;
    vec2 t0 = (tc1 - 1.0) / uOutSize, t3 = (tc1 + 2.0) / uOutSize, t12 = (tc1 + w2 / w12) / uOutSize;
    float a = w12.x * w0.y, b = w0.x * w12.y, c = w12.x * w12.y, d = w3.x * w12.y, e = w12.x * w3.y;
    vec4 r = textureLod(uHistory, vec2(t12.x, t0.y), 0.0) * a + textureLod(uHistory, vec2(t0.x, t12.y), 0.0) * b
           + textureLod(uHistory, t12, 0.0) * c + textureLod(uHistory, vec2(t3.x, t12.y), 0.0) * d
           + textureLod(uHistory, vec2(t12.x, t3.y), 0.0) * e;
    return max(r / (a + b + c + d + e), vec4(0.0));
}

void main() {
    vec2 uv = gl_FragCoord.xy / uOutSize;          // unjittered UV of this output pixel's centre
    vec2 inPos = uv * uInSize;                      // same point in input-pixel units
    // Input pixel i was shaded at unjittered position i + 0.5 - uJitter; the nearest one to inPos:
    ivec2 base = ivec2(floor(inPos + uJitter));
    ivec2 maxI = ivec2(uInSize) - 1;
    float ratio = uOutSize.x / uInSize.x;

#if TAAU_LIGHT == 2
    // light, 2x2: the four input samples around this output pixel, weighted by the same kernels as the 3x3
    ivec2 q0 = ivec2(floor(inPos + uJitter - 0.5));
    vec3 sumSharp = vec3(0.0), sumSoft = vec3(0.0); float wSharp = 0.0, wSoft = 0.0;
    for (int y = 0; y < 2; y++) for (int x = 0; x < 2; x++) {
        ivec2 q = q0 + ivec2(x, y);
        vec3 c = toYCoCg(texelFetch(uColor, clamp(q, ivec2(0), maxI), 0).rgb);
        vec2 dd = vec2(q) + 0.5 - uJitter - inPos; float r2 = dot(dd, dd);
        float ws = exp(-2.29 * r2 * ratio * ratio / (uSharpKernel * uSharpKernel)), wf = exp(-2.29 * r2 / (uSoftKernel * uSoftKernel));
        sumSharp += c * ws; wSharp += ws; sumSoft += c * wf; wSoft += wf;
    }
    vec3 sharp = sumSharp / max(wSharp, 1e-6), soft = sumSoft / wSoft;
    float conf = clamp(wSharp, 0.0, 1.0);
#elif TAAU_LIGHT
    // light: this frame's colour where the jittered grid puts it at this output pixel, by the hardware filter
    vec3 sharp = toYCoCg(textureLod(uColor, (inPos + uJitter) / uInSize, 0.0).rgb), soft = sharp;
    float conf = 1.0;
#else
    // ---- current frame: neighbourhood -> sharp + soft reconstruction, moments, (closest depth)
    // the Blackman-Harris approximation exp(-k r^2) is separable, exp(-k dx^2) * exp(-k dy^2): 3 + 3 exps per
    // kernel instead of 9 with TAAU_SEPARABLE 1 (same weights up to float rounding; off by default, see below).
    vec2 d0 = vec2(base) + 0.5 - uJitter - inPos;   // offset of the centre sample, input pixels
    float ks = -2.29 * ratio * ratio / (uSharpKernel * uSharpKernel), kf = -2.29 / (uSoftKernel * uSoftKernel);
    vec3 dx = vec3(d0.x - 1.0, d0.x, d0.x + 1.0), dy = vec3(d0.y - 1.0, d0.y, d0.y + 1.0);
#if TAAU_SEPARABLE
    vec3 sx = exp(ks * dx * dx), sy = exp(ks * dy * dy), fx = exp(kf * dx * dx), fy = exp(kf * dy * dy);
#endif
    vec3 sumSharp = vec3(0.0), sumSoft = vec3(0.0), m1 = vec3(0.0), m2 = vec3(0.0), mn = vec3(1e9), mx = vec3(-1e9);
    float wSharp = 0.0, wSoft = 0.0;
#if !TAAU_PACKED
    float closest = 2.0; ivec2 closestP = base;
#endif
    for (int y = 0; y < 3; y++) for (int x = 0; x < 3; x++) {
#if TAAU_NEIGH == 5
        if (x != 1 && y != 1) continue;
#endif
        ivec2 q = base + ivec2(x - 1, y - 1), p = clamp(q, ivec2(0), maxI);
        vec3 c = toYCoCg(texelFetch(uColor, p, 0).rgb);
#if TAAU_SEPARABLE
        float ws = sx[x] * sy[y], wf = fx[x] * fy[y];
#else
        // the spike's form, kept as the default: the separable product above differs from it by float rounding,
        // which the threshold tests (clip damping, disocclusion) amplify into a few 3/255 differences (TaauBackend checks)
        vec2 dd = vec2(q) + 0.5 - uJitter - inPos; float r2 = dot(dd, dd);   // exactly the spike's arithmetic
        float ws = exp(-2.29 * r2 * ratio * ratio / (uSharpKernel * uSharpKernel)), wf = exp(-2.29 * r2 / (uSoftKernel * uSoftKernel));
#endif
        sumSharp += c * ws; wSharp += ws; sumSoft += c * wf; wSoft += wf;
        m1 += c; m2 += c * c; mn = min(mn, c); mx = max(mx, c);
#if !TAAU_PACKED && TAAU_DILATE
        float z = texelFetch(uDepth, p, 0).r;
        if (z < closest) { closest = z; closestP = p; }
#endif
    }
    const float nN = float(TAAU_NEIGH);
    vec3 sharp = sumSharp / max(wSharp, 1e-6), soft = sumSoft / wSoft;
    float conf = clamp(wSharp, 0.0, 1.0);          // how well this frame's samples cover this output pixel

#endif
#if TAAU_PACKED
    // everything that depends only on the input pixel was done once per render pixel by mefx-resolve.fsh
    ivec2 bc = clamp(base, ivec2(0), maxI);
    vec4 pk = texelFetch(uMotion, bc, 0);
    vec2 mv = pk.xy;
    bool cameraOnly = pk.z >= 0.0;
    float expectedLin = abs(pk.z), reactiveHere = pk.w;
#else
#if !TAAU_DILATE
    closestP = clamp(base, ivec2(0), maxI); closest = texelFetch(uDepth, closestP, 0).r;
#endif
    // ---- motion of the closest surface in the neighbourhood (depth-dilated), and where it was last frame
    vec2 sNdc = (vec2(closestP) + 0.5) / uInSize * 2.0 - 1.0;   // jittered NDC of that sample
    // TaauBackend: straight to the previous frame's clip space; depth 1 (sky) is a direction, so rotation only
    vec4 pc = (closest >= 1.0 ? uReprojRot : uReproj) * vec4(sNdc, closest * 2.0 - 1.0, 1.0);
    vec2 camMv = (pc.xy / pc.w * 0.5 + 0.5) - (vec2(closestP) + 0.5 - uJitter) / uInSize;   // camera-only motion
#if TAAU_MV_FROM_DEPTH
    vec2 mv = camMv;
#else
    vec2 mv = texelFetch(uMotion, closestP, 0).rg;
#endif
    bool cameraOnly = length((mv - camMv) * uOutSize) < 0.5;                 // static geometry: depth test is valid
    float expectedLin = linearDepth(clamp(pc.z / pc.w * 0.5 + 0.5, 0.0, 1.0));
    float reactiveHere = texelFetch(uReactive, clamp(base, ivec2(0), maxI), 0).r;   // TaauBackend: clamped (base can be -1)
#endif
    float speed = length(mv * uOutSize);                                    // output pixels per frame
    vec2 prevUV = uv + mv;

    // ---- history weight: offscreen, reset, disocclusion (something was in front last frame), reactive
    float h = 0.0;
    vec4 hist = vec4(0.0);
    float maxStore = max(uMaxAccum, uMaxAccumMoving);
    bool inside = all(greaterThanEqual(prevUV, vec2(0.0))) && all(lessThanEqual(prevUV, vec2(1.0)));
    if (inside && uReset < 0.5) {
#if TAAU_HIST_TAPS == 1
        hist = textureLod(uHistory, prevUV, 0.0);
#else
        hist = historyCatmullRom(prevUV);
#endif
#if TAAU_HISTORY_ALPHA == 0
        h = uMaxAccum;
#else
#if TAAU_ALPHA_CR || TAAU_HIST_TAPS == 1
        float ha = hist.a;
#else
        vec4 hb = textureLod(uHistory, prevUV, 0.0);
        float ha = hb.a;
        if (uHistUnsharp > 0.0) hist.rgb = max(hist.rgb + uHistUnsharp * (hist.rgb - hb.rgb), vec3(0.0));
#endif
#if TAAU_HISTORY_ALPHA == 2
        h = ha * maxStore;
#elif TAAU_HISTORY_ALPHA == 3
        float a3 = ha * 3.0;   // piecewise linear between the levels, so the bilinear blend of neighbours stays sensible
        h = a3 < 1.0 ? 1.0 + a3 : a3 < 2.0 ? 2.0 + 2.0 * (a3 - 1.0) : 4.0 + (maxStore - 4.0) * (a3 - 2.0);
#else
        h = ha;
#endif
#endif
#if TAAU_DISOCC
        vec4 pd = textureGather(uPrevDepth, prevUV, 0);
#if TAAU_PACKED
        float prevFar = max(max(pd.x, pd.y), max(pd.z, pd.w));               // already linear (R16F)
#else
        float prevFar = linearDepth(max(max(pd.x, pd.y), max(pd.z, pd.w)));
#endif
        float occl = (expectedLin - prevFar) / expectedLin;      // > 0: last frame had something closer here
        if (cameraOnly) h *= 1.0 - smoothstep(uDisoccTol, 2.0 * uDisoccTol, occl);
#endif
#if TAAU_REACTIVE
        h *= 1.0 - uReactiveScale * reactiveHere;                // TaauBackend: scaled
#endif
        h = min(h, mix(uMaxAccum, uMaxAccumMoving, clamp(speed * 0.5, 0.0, 1.0)));
    }

    // ---- neighbourhood (variance) clip of the history in YCoCg
#if TAAU_LIGHT
    ivec2 bb = clamp(base, ivec2(0), maxI);
    vec3 bmin = texelFetch(uBoxMin, bb, 0).xyz, bmax = texelFetch(uBoxMax, bb, 0).xyz;
#else
    vec3 mu = m1 / nN, sigma = sqrt(max(m2 / nN - mu * mu, 0.0));
    float gamma = mix(uClipGamma, uClipGammaMoving, clamp(speed, 0.0, 1.0));
    vec3 bmin = max(mu - gamma * sigma, mn), bmax = min(mu + gamma * sigma, mx);
#endif
    vec3 hy0 = toYCoCg(hist.rgb), hy = clipAABB(hy0, bmin, bmax);
    // anti-ghosting: history that had to be pulled far into the box is less trustworthy
    float clipDist = length((hy0 - hy) / (bmax - bmin + 0.02));
    h *= clamp(1.0 - clipDist * uClipDamp, 0.0, 1.0);

    // ---- blend: sharp reconstruction once history exists, soft when starting over; luminance-weighted
    vec3 cur = mix(soft, sharp, clamp(h * uSoftMix, 0.0, 1.0));
    float kc = conf / (1.0 + cur.x), kh = h / (1.0 + hy.x);
    vec3 res = h > 0.0 ? (hy * kh + cur * kc) / (kh + kc) : cur;
    float newH = min(h + conf, maxStore);
    // TaauBackend: the history feeds itself, so one non-finite value would stay and spread through the history taps.
    // Nothing the game supplies can produce one (8-bit colour, guarded motion); this is the backstop. 'soft' is
    // built from this frame's colour samples alone, so it is finite whatever the history held.
    if (any(isnan(res)) || any(isinf(res)) || isnan(newH) || isinf(newH)) { res = soft; newH = 0.0; }
#if TAAU_HISTORY_ALPHA == 1
    oHistory = vec4(fromYCoCg(res), newH);
#elif TAAU_HISTORY_ALPHA == 2
    // 2-bit weight, dithered per pixel and frame (the bilinear read of four texels averages the dither out)
    float n = fract(52.9829189 * fract(dot(gl_FragCoord.xy + uJitter * 17.0, vec2(0.06711056, 0.00583715))));
    oHistory = vec4(fromYCoCg(res), floor(newH / maxStore * 3.0 + n) / 3.0);
#elif TAAU_HISTORY_ALPHA == 3
    oHistory = vec4(fromYCoCg(res), newH <= 1.0 ? 0.0 : newH <= 2.0 ? 1.0 / 3.0 : newH <= 4.0 ? 2.0 / 3.0 : 1.0);
#else
    oHistory = vec4(fromYCoCg(res), 1.0);
#endif
}
