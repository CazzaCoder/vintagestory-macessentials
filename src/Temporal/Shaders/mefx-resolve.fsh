#version 330 core
// The resolve: Primary's depth + C4 -> what the upscaler consumes, at render size.
// C4 (Mefx contract): RG = explicit prevUV - curUV, B = reactive, A = 1 explicit / 0 derive from depth.
// Same convention as the interop spike's "--mv reproject" prep pass (measured against MetalFX):
//   (prevNDC.xy - curNDC.xy) * 0.5 with motionVectorScale = (+W, +H), no flip, no sign change.
//
// Two variants (Prepare.cs picks one per frame):
//   MEFX_PACK 0 (any backend, and every debug view):
//     location 0 (RG16F): motion = prevUV - curUV, UV units, GL y-up, both positions from UNJITTERED matrices
//     location 1 (R8):    reactive 0..1
//   MEFX_PACK 1 (TaauBackend only): the upscaler's per-input-pixel work, done here once per render pixel
//   instead of once per output pixel (4x fewer at 50% scale), and the previous-depth copy folded in:
//     location 0 (RGBA16F): rg = motion of the closest-depth pixel of this pixel's 3x3 (depth dilation), already
//                           resolved as above; b = expected linear depth of that surface in the previous frame,
//                           negated when the pixel is not camera-only (moving object: no disocclusion test);
//                           a = this pixel's reactive value
//     location 1 (R16F):    this pixel's linear depth, which the upscaler reads next frame as "previous depth"
//   The upscaler's resolve (mefx-taau-resolve.fsh, TAAU_PACKED 1) reads one texel of location 0 instead of nine
//   depth texels, one motion texel and one reactive texel, and needs no depth-copy pass of its own.
#ifndef MEFX_PACK
#define MEFX_PACK 0
#endif
uniform sampler2D primaryDepth;
uniform sampler2D motionC4;
// Pprev_unjittered * Vprev * T(camPos_cur - camPos_prev) * inverse(Pcur_JITTERED * Vcur): jittered NDC of this frame
// -> unjittered clip space of the previous frame. mefx_reprojRot is the same without the translation (sky).
uniform mat4 mefx_reproj;
uniform mat4 mefx_reprojRot;
// this frame's jitter / render size: the pixel centre's unjittered UV is uv - mefx_jitterUV
uniform vec2 mefx_jitterUV;
// x: 1 = camera history valid, 0 = write zero motion. y: 1 = motionC4 is bound, 0 = no C4 (everything from depth).
uniform vec2 mefx_resolveFlags;

#if MEFX_PACK
// motion dilation. 0 = always the motion of the closest-depth pixel of the 3x3; above 0 = only across
// a depth edge: when the closest pixel is no more than this fraction nearer (relative linear depth) the 3x3 is one
// continuous surface and this pixel's own motion is the right one (the closest pixel's differs from it by the motion
// gradient, which smears the history when walking forward over the ground). Prepare.PackDilateTol.
uniform float mefx_dilateTol;
uniform vec2 mefx_outSize;   // the upscaler's output size: "camera-only" means within 0.5 output pixels of camera motion
uniform vec2 mefx_nearFar;   // near / far plane distances, for linear depth
layout(location = 0) out vec4 outPacked;
layout(location = 1) out float outLinDepth;
float linearDepth(float d) { float z = d * 2.0 - 1.0; return 2.0 * mefx_nearFar.x * mefx_nearFar.y / (mefx_nearFar.y + mefx_nearFar.x - z * (mefx_nearFar.y - mefx_nearFar.x)); }

void main(void)
{
	ivec2 p = ivec2(gl_FragCoord.xy), size = textureSize(primaryDepth, 0), maxI = size - 1;
	// closest depth of the 3x3 (the same scan order and tie rule as the upscaler's own loop had)
	float closest = 2.0; ivec2 cp = p;
	for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
		ivec2 q = clamp(p + ivec2(x, y), ivec2(0), maxI);
		float z = texelFetch(primaryDepth, q, 0).r;
		if (z < closest) { closest = z; cp = q; }
	}
	if (mefx_dilateTol > 0.0)
	{
		float d0 = texelFetch(primaryDepth, p, 0).r, l0 = linearDepth(d0);
		if (d0 < 1.0 && l0 - linearDepth(closest) <= mefx_dilateTol * l0) { cp = p; closest = d0; }
	}
	vec4 c4 = texelFetch(motionC4, cp, 0) * mefx_resolveFlags.y;
	// jittered NDC of that pixel's centre, and where its surface was in the previous frame if only the camera moved
	vec2 ndc = (vec2(cp) + 0.5) / vec2(size) * 2.0 - 1.0;
	vec4 pc = (closest >= 1.0 ? mefx_reprojRot : mefx_reproj) * vec4(ndc, closest * 2.0 - 1.0, 1.0);
	vec2 camMv = (pc.xy / pc.w - ndc) * 0.5 + mefx_jitterUV;
	vec2 m = c4.a >= 0.5 ? c4.rg : (pc.w > 1e-6 ? camMv : vec2(2.0));
	if (any(isnan(m)) || any(isinf(m))) m = vec2(0.0);
	m = clamp(m, vec2(-4.0), vec2(4.0)) * mefx_resolveFlags.x;
	bool cameraOnly = length((m - camMv) * mefx_outSize) < 0.5;
	float expected = linearDepth(clamp(pc.z / pc.w * 0.5 + 0.5, 0.0, 1.0));
	if (isnan(expected) || isinf(expected)) { expected = 1.0; cameraOnly = false; }
	float reactive = clamp(texelFetch(motionC4, p, 0).b * mefx_resolveFlags.y, 0.0, 1.0);
	outPacked = vec4(m, cameraOnly ? expected : -expected, reactive);
	outLinDepth = linearDepth(texelFetch(primaryDepth, p, 0).r);
}
#else
layout(location = 0) out vec2 outMotion;
layout(location = 1) out float outReactive;

void main(void)
{
	ivec2 p = ivec2(gl_FragCoord.xy);
	vec4 c4 = texelFetch(motionC4, p, 0) * mefx_resolveFlags.y;
	vec2 m;
	if (c4.a >= 0.5)
	{
		m = c4.rg;
	}
	else
	{
		float d = texelFetch(primaryDepth, p, 0).r;
		// jittered NDC of this pixel centre (the scene was rasterised with the jittered projection)
		vec2 ndc = gl_FragCoord.xy / vec2(textureSize(primaryDepth, 0)) * 2.0 - 1.0;
		vec4 prev = (d >= 1.0 ? mefx_reprojRot : mefx_reproj) * vec4(ndc, d * 2.0 - 1.0, 1.0);
		// prevUV - (uv - jitterUV), with the 0.5 offsets cancelled; a point that was behind the previous
		// camera gets a vector that leaves the screen (it has no history)
		m = prev.w > 1e-6 ? (prev.xy / prev.w - ndc) * 0.5 + mefx_jitterUV : vec2(2.0);
	}
	// never hand NaN or Inf to the upscaler; +-4 UV is far outside the screen either way
	if (any(isnan(m)) || any(isinf(m))) m = vec2(0.0);
	outMotion = clamp(m, vec2(-4.0), vec2(4.0)) * mefx_resolveFlags.x;
	outReactive = clamp(c4.b, 0.0, 1.0);
}
#endif
