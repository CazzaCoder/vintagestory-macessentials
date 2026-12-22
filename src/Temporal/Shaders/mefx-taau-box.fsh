#version 410 core
// TaauBackend.cs, light tier. The upscaler's clip box, once per RENDER pixel instead of once per output
// pixel: the 3x3 neighbourhood's mean +- gamma * standard deviation in YCoCg, intersected with its min/max, exactly
// as mefx-taau-resolve.fsh computes it for the input pixel 'base' (gamma by that pixel's motion, from Prepare's packed
// texture). Drawn at input size into two RGBA16F targets, before the resolve; the light resolve reads one texel of each.
uniform sampler2D uColor;    // this frame's colour, input size
uniform sampler2D uMotion;   // Prepare's packed texture (rg = dilated motion, UV units)
uniform vec2 uOutSize;
uniform float uClipGamma, uClipGammaMoving;
layout(location = 0) out vec4 oMin;
layout(location = 1) out vec4 oMax;
vec3 toYCoCg(vec3 c) { return vec3(dot(c, vec3(0.25, 0.5, 0.25)), dot(c, vec3(0.5, 0.0, -0.5)), dot(c, vec3(-0.25, 0.5, -0.25))); }
void main() {
    ivec2 p = ivec2(gl_FragCoord.xy), maxI = textureSize(uColor, 0) - 1;
    vec3 m1 = vec3(0.0), m2 = vec3(0.0), mn = vec3(1e9), mx = vec3(-1e9);
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        vec3 c = toYCoCg(texelFetch(uColor, clamp(p + ivec2(x, y), ivec2(0), maxI), 0).rgb);
        m1 += c; m2 += c * c; mn = min(mn, c); mx = max(mx, c);
    }
    float speed = length(texelFetch(uMotion, p, 0).xy * uOutSize);
    vec3 mu = m1 / 9.0, sigma = sqrt(max(m2 / 9.0 - mu * mu, 0.0));
    float gamma = mix(uClipGamma, uClipGammaMoving, clamp(speed, 0.0, 1.0));
    oMin = vec4(max(mu - gamma * sigma, mn), 0.0);
    oMax = vec4(min(mu + gamma * sigma, mx), 0.0);
}
