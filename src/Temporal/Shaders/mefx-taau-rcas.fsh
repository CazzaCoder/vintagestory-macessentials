#version 410 core
// =====================================================================================================================
// TaauBackend.cs. RCAS (robust contrast-adaptive sharpening, after AMD FidelityFX FSR 1) applied to the
// temporal upscaler's output while it is drawn into the window.
// One fullscreen pass at OUTPUT resolution, 5 texelFetch taps.
//
// Drawn with mefx-fullscreen.vsh into the window's framebuffer (IUpscaleBackend.DrawOutput), viewport = output size,
// no blending; the GUI is drawn on top afterwards. The history texture itself stays unsharpened.
//
// Uniforms:
//   uInput      sampler2D  output res  the history texture just written by mefx-taau-resolve.fsh (rgb used)
//   uSharpness  float      0 = no sharpening .. 1 = maximum. AMD's "stops" convention maps as uSharpness = exp2(-stops).
//                          Tuned default: 0.8 at 2x, 1.5x and 1.33x (0.5, 0.65 and 1.0 measured worse).
//   uOrigin     ivec2      pixel offset of the output rectangle inside the target (0,0 for a fullscreen target)
// =====================================================================================================================
uniform sampler2D uInput;
uniform float uSharpness;
uniform ivec2 uOrigin;
// motion-adaptive strength. Pixels the camera moves across get uSharpMoving instead of uSharpness: the speed
// is read from the render-size motion texture the resolve used (rg = motion in UV, the packed or the plain one) at
// this output pixel's render pixel, in output pixels per frame, and the strength goes from uSharpness at uSpeedLo to
// uSharpMoving at uSpeedHi. Gated by speed, not by the history weight: wind-blown foliage has a low weight while the
// camera stands still and must not be sharpened more (-2 dB still stability on grass). uSharpMoving <=
// uSharpness switches it off (no extra read).
uniform sampler2D uMotion;
uniform vec2 uInScale;       // render size / output size
uniform vec2 uOutSize;       // output size in pixels
uniform float uSharpMoving, uSpeedLo, uSpeedHi;
layout(location = 0) out vec4 oColor;

void main() {
    ivec2 p = ivec2(gl_FragCoord.xy) - uOrigin, maxI = textureSize(uInput, 0) - 1;
    vec3 e = texelFetch(uInput, p, 0).rgb;
    float sharp = uSharpness;
    if (uSharpMoving > uSharpness) {
        vec2 mv = texelFetch(uMotion, ivec2((vec2(p) + 0.5) * uInScale), 0).rg;
        sharp = mix(uSharpness, uSharpMoving, smoothstep(uSpeedLo, uSpeedHi, length(mv * uOutSize)));
    }
    if (sharp <= 0.0) { oColor = vec4(e, 1.0); return; }
    vec3 b = texelFetch(uInput, clamp(p + ivec2(0, -1), ivec2(0), maxI), 0).rgb;
    vec3 d = texelFetch(uInput, clamp(p + ivec2(-1, 0), ivec2(0), maxI), 0).rgb;
    vec3 f = texelFetch(uInput, clamp(p + ivec2(1, 0), ivec2(0), maxI), 0).rgb;
    vec3 h = texelFetch(uInput, clamp(p + ivec2(0, 1), ivec2(0), maxI), 0).rgb;
    vec3 mn4 = min(min(b, d), min(f, h)), mx4 = max(max(b, d), max(f, h));
    const float peakC = -4.0, limit = 0.25 - 1.0 / 16.0;
    vec3 hitMin = min(mn4, e) / (4.0 * mx4 + 1e-5);
    vec3 hitMax = (1.0 - max(mx4, e)) / (4.0 * mn4 + peakC);
    vec3 lobeRGB = max(-hitMin, hitMax);
    float lobe = max(-limit, min(max(lobeRGB.r, max(lobeRGB.g, lobeRGB.b)), 0.0)) * sharp;
    vec3 c = (lobe * (b + d + f + h) + e) / (4.0 * lobe + 1.0);
    oColor = vec4(clamp(c, 0.0, 1.0), 1.0);
}
