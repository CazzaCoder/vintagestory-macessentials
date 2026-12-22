#version 330 core
// The screen-locked overlays of the game's final.fsh (frost and damage vignettes, and the colour grade
// with the glitch noise), drawn at output size after the upscale instead of at render size before it.
//
// The input is the picture already in the window (copied to mefx_scene by FinalOverlay.cs). Two modes:
//  - mefx_deferGrade = 0: the window holds final.fsh's output with the vignettes left out (their strengths were 0 in
//    final). This draws the two vignette blocks over it: exactly final.fsh's last step, a mix of the finished colour.
//  - mefx_deferGrade = 1 (while the glitch is on): final stopped just before ColorGrade() and wrote that colour (the
//    scene after bloom, SSAO and god rays). This runs the rest of final.fsh's main(): ColorGrade (gamma, brightness,
//    sepia, contrast, the glitch noise and rust tint, the brightness limit), the mix by its alpha, the vignettes.
//
// Everything between "mefx-verbatim" markers is copied from the game's files without a change (final.fsh lines 37-99
// and 152-196, colorutil.ash 22-59 and 65-103, noise3d.ash 132-176). At run time FinalSource checks that the game's
// own final program contains each block (whitespace aside); a block that differs (a mod changed final.fsh) keeps that
// overlay in the game's final pass. The uniforms have final.fsh's names and get the values final would have used.

uniform sampler2D mefx_scene;   // the window's picture, output size
uniform int mefx_deferGrade;

uniform vec2 invFrameSize;      // 1 / output size (final.fsh: 1 / render size, an input from final.vsh)
uniform float gammaLevel;
uniform float brightnessLevel;
uniform float contrastLevel;
uniform float sepiaLevel;
uniform float damageVignetting;
uniform float damageVignettingSide;
uniform float frostVignetting;
uniform float extraGamma;
uniform float windWaveCounter;
uniform float glitchEffectStrength;
uniform float minlight;
uniform float maxlight;
uniform float minsat;
uniform float maxsat;

vec2 texCoord;                  // final.vsh's texCoord at this pixel's centre (set first thing in main)

layout(location = 0) out vec4 outColor;

// mefx-verbatim-begin colorutil.ash hue2rgb, hsl2rgb
//@game float hue2rgb( | vec3 hsl2rgb(vec3 hsl)
// mefx-verbatim-end

// mefx-verbatim-begin colorutil.ash rgb2hsl
//@game vec3 rgb2hsl( | vec3 rgb2hsl(
// mefx-verbatim-end

// mefx-verbatim-begin noise3d.ash gnoise(vec3)
//@game const vec3 vn1 | float gnoise( in vec3 p )
// mefx-verbatim-end

// mefx-verbatim-begin final.fsh ColorGrade
//@game float SmoothStep( | vec4 ColorGrade(
// mefx-verbatim-end

void main(void)
{
	texCoord = gl_FragCoord.xy * invFrameSize;
	vec4 color = texelFetch(mefx_scene, ivec2(gl_FragCoord.xy), 0);
	if (mefx_deferGrade != 0) {
		// final.fsh main(): color.a = 1 before ColorGrade; then
		color.a = 1;
		vec4 gradedColor = ColorGrade(color);
		outColor = mix(color, gradedColor, gradedColor.a);
	} else {
		outColor = color;
	}

// mefx-verbatim-begin final.fsh vignettes
//@game // Vignetting | if (damageVignetting > 0)
// mefx-verbatim-end

	outColor.a=1;
}
