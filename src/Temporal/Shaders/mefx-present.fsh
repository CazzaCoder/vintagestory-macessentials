#version 330 core
// The present pass, drawn into the default framebuffer at output size. Compiled three ways:
//   MEFX_PRESENT 0  rectangle output (IOSurface): texelFetch at gl_FragCoord.xy, 1:1, no flip (interop spike, measured upright)
//   MEFX_PRESENT 1  GL_TEXTURE_2D output: 1:1 when it has the target's size, filtered otherwise
//   MEFX_PRESENT 2  no output yet: the low-res colour, sampled exactly as the game's blit.fsh does
#ifndef MEFX_PRESENT
#define MEFX_PRESENT 0
#endif
layout(location = 0) out vec4 outColor;

#if MEFX_PRESENT == 0
uniform sampler2DRect upscaled;
void main(void)
{
	outColor = vec4(texelFetch(upscaled, ivec2(gl_FragCoord.xy)).rgb, 1.0);
}
#elif MEFX_PRESENT == 1
uniform sampler2D upscaled2D;
uniform vec2 targetSize;
void main(void)
{
	ivec2 ts = textureSize(upscaled2D, 0);
	vec3 c = ts == ivec2(targetSize) ? texelFetch(upscaled2D, ivec2(gl_FragCoord.xy), 0).rgb
	                                 : texture(upscaled2D, gl_FragCoord.xy / targetSize).rgb;
	outColor = vec4(c, 1.0);
}
#else
uniform sampler2D scene;
in vec2 uv;
void main(void)
{
	outColor = texture(scene, uv);
	outColor.a = 1.0;
}
#endif
