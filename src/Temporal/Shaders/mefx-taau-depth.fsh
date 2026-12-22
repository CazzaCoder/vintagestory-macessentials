#version 410 core
// TaauBackend.cs. Keeps this frame's depth for the next frame's disocclusion test: Primary has one
// depth texture, which the game overwrites every frame. One pass at INPUT resolution into an R32F texture
// (R16F is too coarse for the game's depth range), drawn with mefx-fullscreen.vsh after the upscale.
uniform sampler2D uDepth;   // this frame's depth, GL window depth (0 = near, 1 = far)
layout(location = 0) out float oDepth;
void main() {
    oDepth = texelFetch(uDepth, ivec2(gl_FragCoord.xy), 0).r;
}
