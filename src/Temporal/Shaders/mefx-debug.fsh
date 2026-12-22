#version 330 core
// Debug views (.mefx debug ...), drawn in place of the output by the present pass at output size.
// mode follows Contracts.DebugView: 1 motion, 2 reactive, 3 depth, 4 source, 5 error.
//   motion    texA = resolved motion (RG16F, render size), texB = C4 (A = explicit flag)
//   reactive  texA = resolved reactive (R8, render size)
//   depth     texA = Primary's depth texture
//   source    texA = Primary's colour (this frame's low-res image), nearest
//   error     texA = resolved motion of the DISPLAYED frame, texB = copy of the previously displayed output,
//             out2D / outRect = the output displayed now
uniform int mode;
uniform sampler2D texA;
uniform sampler2D texB;
uniform sampler2D out2D;
#ifndef MEFX_NO_RECT
uniform sampler2DRect outRect;
#endif
uniform vec2 renderSize;   // texA's size in the render-size views
uniform vec2 targetSize;   // the framebuffer drawn into (output size)
uniform float motionGain;  // motion view: brightness per render pixel of motion
uniform vec2 zNearFar;
uniform vec3 flags;        // x: 1 = texB is bound; y: 1 = current output is a rectangle texture; z: 1 = error view has its inputs

layout(location = 0) out vec4 outColor;

vec3 hsv2rgb(float h, float s, float v)
{
	vec3 k = clamp(abs(fract(h + vec3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0) - 1.0, 0.0, 1.0);
	return v * mix(vec3(1.0), k, s);
}

vec3 motionColor(vec2 px)
{
	float mag = length(px);
	float hue = mag > 0.0 ? atan(px.y, px.x) / 6.2831853 : 0.0;
	return hsv2rgb(hue, 1.0, clamp(mag * motionGain, 0.0, 1.0));
}

// 3x5 digits, rows top to bottom, 3 bits each
int glyph(int d)
{
	if (d == 0) return 31599; if (d == 1) return 11415; if (d == 2) return 29671; if (d == 3) return 29647;
	if (d == 4) return 23497; if (d == 5) return 31183; if (d == 6) return 31215; if (d == 7) return 29257;
	if (d == 8) return 31727; if (d == 9) return 31695;
	return 0;
}

// 1 inside a lit cell of "<value with one decimal>" drawn from `origin` (bottom left), `cell` pixels per font cell
float number(vec2 frag, vec2 origin, float cell, float value)
{
	vec2 q = (frag - origin) / cell;
	if (q.x < 0.0 || q.y < 0.0 || q.y >= 5.0) return 0.0;
	int tenths = int(clamp(value, 0.0, 9999.9) * 10.0 + 0.5);
	int digits = tenths >= 10000 ? 5 : tenths >= 1000 ? 4 : tenths >= 100 ? 3 : 2;
	int slot = int(q.x) / 4;                   // 3 columns + 1 gap per character; the point takes a slot of its own
	int col = int(q.x) - slot * 4;
	int row = 4 - int(q.y);
	if (slot > digits || col > 2) return 0.0;
	if (slot == digits - 1) return (row == 4 && col == 1) ? 1.0 : 0.0;   // decimal point before the last digit
	int index = slot < digits - 1 ? slot : slot - 1;
	int p = 1;
	for (int i = index; i < digits - 1; i++) p *= 10;
	int d = (tenths / p) % 10;
	return float((glyph(d) >> ((4 - row) * 3 + (2 - col))) & 1);
}

void main(void)
{
	vec2 frag = gl_FragCoord.xy;
	vec2 uvOut = frag / targetSize;
	ivec2 rp = ivec2(uvOut * renderSize);      // nearest render pixel under this output pixel
	vec3 c = vec3(0.0);

	if (mode == 1)
	{
		c = motionColor(texelFetch(texA, rp, 0).rg * renderSize);
		// explicit vectors (C4.A = 1): a thin dot pattern over the colour
		if (flags.x > 0.5 && texelFetch(texB, rp, 0).a >= 0.5)
		{
			ivec2 f = ivec2(frag) % 8;
			if (f.x < 2 && f.y < 2) c = mix(c, vec3(1.0), 0.8);
		}
		// legend, bottom left: direction wheel (rim = full brightness) and the motion, in render pixels per
		// frame, that gives full brightness
		float r = max(24.0, targetSize.y * 0.05);
		vec2 lc = vec2(r * 1.4);
		vec2 dl = frag - lc;
		if (length(dl) <= r) c = motionColor(dl / r / max(motionGain, 1e-6));
		else if (length(dl) <= r + 2.0) c = vec3(1.0);
		float cell = max(2.0, floor(targetSize.y / 360.0));
		vec2 no = vec2(lc.x + r * 1.4, lc.y - cell * 2.5);
		vec2 nq = (frag - no) / cell;
		if (nq.x >= -2.0 && nq.x < 26.0 && nq.y >= -2.0 && nq.y < 7.0)
			c = mix(vec3(0.0), vec3(1.0), number(frag, no, cell, 1.0 / max(motionGain, 1e-6)));
	}
	else if (mode == 2)
	{
		c = vec3(texelFetch(texA, rp, 0).r);
	}
	else if (mode == 3)
	{
		float d = texelFetch(texA, rp, 0).r;
		float n = zNearFar.x, f = zNearFar.y;
		float z = 2.0 * n * f / (f + n - (d * 2.0 - 1.0) * (f - n));   // linear eye distance
		// log scale: equal brightness steps are equal ratios of distance, so nearby terrain isn't all black
		c = d >= 1.0 ? vec3(0.10, 0.20, 0.45) : vec3(clamp(log(z / n) / log(f / n), 0.0, 1.0));
	}
	else if (mode == 4)
	{
		c = texelFetch(texA, rp, 0).rgb;
	}
	else if (mode == 5)
	{
		if (flags.z < 0.5)
		{
			// not enough history yet (first frames, a skipped frame): a pattern that can't be mistaken for "consistent"
			ivec2 f = ivec2(frag) / 16;
			c = ((f.x + f.y) & 1) == 0 ? vec3(0.20, 0.0, 0.20) : vec3(0.10, 0.0, 0.10);
		}
		else
		{
#ifdef MEFX_NO_RECT
			vec3 cur = texture(out2D, uvOut).rgb;   // no rectangle textures (the Metal renderer's translator)
#else
			vec3 cur = flags.y > 0.5 ? texelFetch(outRect, ivec2(frag)).rgb : texture(out2D, uvOut).rgb;
#endif
			vec2 puv = uvOut + texture(texA, uvOut).rg;   // where this pixel was in the previously displayed frame
			if (puv.x < 0.0 || puv.y < 0.0 || puv.x > 1.0 || puv.y > 1.0) c = vec3(0.0, 0.0, 0.25);   // came from off screen
			else c = abs(cur - texture(texB, puv).rgb) * 8.0;
		}
	}
	outColor = vec4(c, 1.0);
}
