// M7: glReadPixels and m7::readDefaultFramebuffer.
//
// Rows: textures hold GL row order (CONVENTIONS.md section 1), so memory row r of the result is texture row y + r.
// No flip anywhere here.
//
// Paths, fastest first:
//   A  RGBA/BGRA x UNSIGNED_BYTE (or UNSIGNED_INT_8_8_8_8_REV) from RGBA8/BGRA8 storage: getBytes straight into the
//      destination rows, then (only if the byte orders differ, or the source has no alpha) one NEON pass over the
//      same rows while they are still in cache. The video recorder and the replayer take this path.
//   B  RGB/BGR x UNSIGNED_BYTE from RGBA8/BGRA8 (Mac Essentials' front-buffer capture, PACK_ALIGNMENT 1): getBytes
//      into a small CPU strip, then one NEON de-interleave (vld4/vst3) per row.
//   C  everything else: rows fetched into a strip (getBytes) or a staging MTLBuffer (blit: depth formats, private
//      storage), then a per-pixel decode to float and encode to the requested (format, type) as GL specifies.
#include <arm_neon.h>
#include <math.h>
#include <string.h>
#include <vector>

#include "vsm/modules.h"
#include "vsm_entrypoints.h"
#include "m7_queries/m7_internal.h"

namespace vsm {
namespace m7 {

// ---- NEON helpers -------------------------------------------------------------------------------------------------

void swizzleRB(uint8_t *p, size_t n, bool fa) {
    static const uint8_t kIdx[16] = {2, 1, 0, 3, 6, 5, 4, 7, 10, 9, 8, 11, 14, 13, 12, 15};
    const uint8x16_t idx = vld1q_u8(kIdx);
    const uint8x16_t am = vreinterpretq_u8_u32(vdupq_n_u32(fa ? 0xFF000000u : 0u));
    size_t i = 0;
    for (; i + 16 <= n; i += 16) {
        uint8_t *q = p + i * 4;
        uint8x16_t a = vld1q_u8(q), b = vld1q_u8(q + 16), c = vld1q_u8(q + 32), d = vld1q_u8(q + 48);
        vst1q_u8(q, vorrq_u8(vqtbl1q_u8(a, idx), am));
        vst1q_u8(q + 16, vorrq_u8(vqtbl1q_u8(b, idx), am));
        vst1q_u8(q + 32, vorrq_u8(vqtbl1q_u8(c, idx), am));
        vst1q_u8(q + 48, vorrq_u8(vqtbl1q_u8(d, idx), am));
    }
    for (; i + 4 <= n; i += 4) {
        uint8_t *q = p + i * 4;
        vst1q_u8(q, vorrq_u8(vqtbl1q_u8(vld1q_u8(q), idx), am));
    }
    for (; i < n; i++) {
        uint8_t *q = p + i * 4;
        uint8_t t = q[0];
        q[0] = q[2];
        q[2] = t;
        if (fa) q[3] = 0xFF;
    }
}

void forceAlpha(uint8_t *p, size_t n) {
    const uint8x16_t am = vreinterpretq_u8_u32(vdupq_n_u32(0xFF000000u));
    size_t i = 0;
    for (; i + 4 <= n; i += 4) vst1q_u8(p + i * 4, vorrq_u8(vld1q_u8(p + i * 4), am));
    for (; i < n; i++) p[i * 4 + 3] = 0xFF;
}

void pack3(const uint8_t *s, uint8_t *d, size_t n, bool swapRB) {
    size_t i = 0;
    for (; i + 16 <= n; i += 16) {
        uint8x16x4_t v = vld4q_u8(s + i * 4);
        uint8x16x3_t o;
        o.val[0] = swapRB ? v.val[2] : v.val[0];
        o.val[1] = v.val[1];
        o.val[2] = swapRB ? v.val[0] : v.val[2];
        vst3q_u8(d + i * 3, o);
    }
    for (; i < n; i++) {
        d[i * 3 + 0] = s[i * 4 + (swapRB ? 2 : 0)];
        d[i * 3 + 1] = s[i * 4 + 1];
        d[i * 3 + 2] = s[i * 4 + (swapRB ? 0 : 2)];
    }
}

namespace {

// ---- source formats -------------------------------------------------------------------------------------------------

enum class SK : uint8_t { RGBA8, BGRA8, R8, RG8, RGBA16, R16, RG16, RGBA16F, RG16F, R16F, RGBA32F, RG32F, R32F, Depth32F, Depth16, Integer, Packed, Stencil8, Unknown };

struct SrcFmt {
    SK kind = SK::Unknown;
    int bpp = 0;          // bytes per pixel as fetched (depth+stencil: the depth plane only)
    bool depth = false;
    bool blitOnly = false; // must go through a blit (combined depth/stencil)
    // SK::Integer : `comps` components of `compBytes` bytes, signed or not; read only as *_INTEGER.
    uint8_t comps = 0, compBytes = 0;
    bool isSigned = false;
    uint8_t packed = 0;   // an m2 packed kind (SK::Packed, or SK::Integer for RGB10A2Uint)
};

SrcFmt intFmt(int comps, int bytes, bool isSigned) {
    SrcFmt f;
    f.kind = SK::Integer;
    f.bpp = comps * bytes;
    f.comps = (uint8_t)comps;
    f.compBytes = (uint8_t)bytes;
    f.isSigned = isSigned;
    return f;
}

SrcFmt describe(MTLPixelFormat f) {
    if (int k = m2::packedKindOfFormat(f)) { // 565, 4444, 5551, 10_10_10_2 (normalised or integer), 11-11-10 float
        SrcFmt s;
        s.kind = f == MTLPixelFormatRGB10A2Uint ? SK::Integer : SK::Packed;
        s.bpp = m2::packedBytes(k);
        s.packed = (uint8_t)k;
        return s;
    }
    switch (f) {
    case MTLPixelFormatR8Uint: return intFmt(1, 1, false);
    case MTLPixelFormatRG8Uint: return intFmt(2, 1, false);
    case MTLPixelFormatRGBA8Uint: return intFmt(4, 1, false);
    case MTLPixelFormatR8Sint: return intFmt(1, 1, true);
    case MTLPixelFormatRG8Sint: return intFmt(2, 1, true);
    case MTLPixelFormatRGBA8Sint: return intFmt(4, 1, true);
    case MTLPixelFormatR16Uint: return intFmt(1, 2, false);
    case MTLPixelFormatRG16Uint: return intFmt(2, 2, false);
    case MTLPixelFormatRGBA16Uint: return intFmt(4, 2, false);
    case MTLPixelFormatR16Sint: return intFmt(1, 2, true);
    case MTLPixelFormatRG16Sint: return intFmt(2, 2, true);
    case MTLPixelFormatRGBA16Sint: return intFmt(4, 2, true);
    case MTLPixelFormatR32Uint: return intFmt(1, 4, false);
    case MTLPixelFormatRG32Uint: return intFmt(2, 4, false);
    case MTLPixelFormatRGBA32Uint: return intFmt(4, 4, false);
    case MTLPixelFormatR32Sint: return intFmt(1, 4, true);
    case MTLPixelFormatRG32Sint: return intFmt(2, 4, true);
    case MTLPixelFormatRGBA32Sint: return intFmt(4, 4, true);
    case MTLPixelFormatRGBA8Unorm: return {SK::RGBA8, 4, false, false};
    case MTLPixelFormatBGRA8Unorm: return {SK::BGRA8, 4, false, false};
    case MTLPixelFormatR8Unorm: return {SK::R8, 1, false, false};
    case MTLPixelFormatRG8Unorm: return {SK::RG8, 2, false, false};
    case MTLPixelFormatRGBA16Unorm: return {SK::RGBA16, 8, false, false};
    case MTLPixelFormatR16Unorm: return {SK::R16, 2, false, false};
    case MTLPixelFormatRG16Unorm: return {SK::RG16, 4, false, false};
    case MTLPixelFormatRGBA16Float: return {SK::RGBA16F, 8, false, false};
    case MTLPixelFormatRG16Float: return {SK::RG16F, 4, false, false};
    case MTLPixelFormatR16Float: return {SK::R16F, 2, false, false};
    case MTLPixelFormatRGBA32Float: return {SK::RGBA32F, 16, false, false};
    case MTLPixelFormatRG32Float: return {SK::RG32F, 8, false, false};
    case MTLPixelFormatR32Float: return {SK::R32F, 4, false, false};
    case MTLPixelFormatDepth32Float: return {SK::Depth32F, 4, true, true};
    case MTLPixelFormatDepth32Float_Stencil8: return {SK::Depth32F, 4, true, true};
    case MTLPixelFormatDepth16Unorm: return {SK::Depth16, 2, true, true};
    default: return {};
    }
}

inline float h2f(uint16_t h) {
    __fp16 v;
    memcpy(&v, &h, 2);
    return (float)v;
}

// One pixel to (r, g, b, a) in double precision (so 8- and 16-bit values convert exactly to 32-bit integer
// types); missing channels are GL's (0, 0, 0, 1). Depth goes to r. This is the rare, general path.
inline void decodeInteger(const SrcFmt &f, const uint8_t *p, double o[4]) {
    uint8_t bits[4];
    if (f.packed) return m2::unpackFields(f.packed, true, p, o, bits);
    o[0] = o[1] = o[2] = 0;
    o[3] = 1;
    for (int i = 0; i < f.comps; i++, p += f.compBytes) {
        switch (f.compBytes) {
        case 1: o[i] = f.isSigned ? (double)(int8_t)p[0] : (double)p[0]; break;
        case 2: { uint16_t v; memcpy(&v, p, 2); o[i] = f.isSigned ? (double)(int16_t)v : (double)v; break; }
        default: { uint32_t v; memcpy(&v, p, 4); o[i] = f.isSigned ? (double)(int32_t)v : (double)v; break; }
        }
    }
}

inline void decode(SK k, const uint8_t *p, double o[4]) {
    o[0] = o[1] = o[2] = 0;
    o[3] = 1;
    const uint16_t *s = (const uint16_t *)p;
    const float *f = (const float *)p;
    switch (k) {
    case SK::RGBA8: for (int i = 0; i < 4; i++) o[i] = p[i] / 255.0; break;
    case SK::BGRA8: o[0] = p[2] / 255.0; o[1] = p[1] / 255.0; o[2] = p[0] / 255.0; o[3] = p[3] / 255.0; break;
    case SK::R8: o[0] = p[0] / 255.0; break;
    case SK::RG8: o[0] = p[0] / 255.0; o[1] = p[1] / 255.0; break;
    case SK::RGBA16: for (int i = 0; i < 4; i++) o[i] = s[i] / 65535.0; break;
    case SK::R16: case SK::Depth16: o[0] = s[0] / 65535.0; break;
    case SK::RG16: o[0] = s[0] / 65535.0; o[1] = s[1] / 65535.0; break;
    case SK::RGBA16F: for (int i = 0; i < 4; i++) o[i] = h2f(s[i]); break;
    case SK::RG16F: o[0] = h2f(s[0]); o[1] = h2f(s[1]); break;
    case SK::R16F: o[0] = h2f(s[0]); break;
    case SK::RGBA32F: for (int i = 0; i < 4; i++) o[i] = f[i]; break;
    case SK::RG32F: o[0] = f[0]; o[1] = f[1]; break;
    case SK::R32F: case SK::Depth32F: o[0] = f[0]; break;
    case SK::Stencil8: o[0] = p[0]; break; // the stencil index itself
    case SK::Integer: case SK::Packed: case SK::Unknown: break;
    }
}

// The width of a source kind's unsigned normalised channels (0: float, depth or integer).
inline uint8_t srcUnormBits(SK k) {
    switch (k) {
    case SK::RGBA8: case SK::BGRA8: case SK::R8: case SK::RG8: return 8;
    case SK::RGBA16: case SK::R16: case SK::RG16: return 16;
    default: return 0;
    }
}

// ---- destination formats --------------------------------------------------------------------------------------------

struct DstFmt {
    GLenum format = 0, type = 0;
    GLenum ctype = 0;     // component type after folding the 8_8_8_8 packed types into UNSIGNED_BYTE
    int comps = 0;
    int8_t map[4] = {0, 1, 2, 3}; // destination component i takes source channel map[i]
    int compSize = 0;
    int bpp = 0;
    bool depth = false;
    bool integer = false; // *_INTEGER : values saturated to the type, not normalised
    int packed = 0;       // an m2 packed kind; map[k] is the channel of field k
    bool stencil = false; // GL_STENCIL_INDEX: the index by value (saturated; FLOAT gives the index as a float)
    bool depthStencil = false; // GL_DEPTH_STENCIL (type 24_8 or FLOAT_32_UNSIGNED_INT_24_8_REV)
};

// 0 = ok; otherwise the GL error to raise (or -1 = unsupported, already logged).
int describeDst(GLenum format, GLenum type, DstFmt &d) {
    d.format = format;
    d.type = type;
    static const int8_t kR[] = {0}, kG[] = {1}, kB[] = {2}, kRG[] = {0, 1}, kRGB[] = {0, 1, 2}, kBGR[] = {2, 1, 0},
                        kRGBA[] = {0, 1, 2, 3}, kBGRA[] = {2, 1, 0, 3};
    const int8_t *m = nullptr;
    switch (format) {
    case GL_RED: m = kR; d.comps = 1; break;
    case GL_GREEN: m = kG; d.comps = 1; break;
    case GL_BLUE: m = kB; d.comps = 1; break;
    case GL_RG: m = kRG; d.comps = 2; break;
    case GL_RGB: m = kRGB; d.comps = 3; break;
    case GL_BGR: m = kBGR; d.comps = 3; break;
    case GL_RGBA: m = kRGBA; d.comps = 4; break;
    case GL_BGRA: m = kBGRA; d.comps = 4; break;
    case GL_DEPTH_COMPONENT: m = kR; d.comps = 1; d.depth = true; break;
    case GL_RED_INTEGER: m = kR; d.comps = 1; d.integer = true; break;
    case GL_GREEN_INTEGER: m = kG; d.comps = 1; d.integer = true; break;
    case GL_BLUE_INTEGER: m = kB; d.comps = 1; d.integer = true; break;
    case GL_RG_INTEGER: m = kRG; d.comps = 2; d.integer = true; break;
    case GL_RGB_INTEGER: m = kRGB; d.comps = 3; d.integer = true; break;
    case GL_BGR_INTEGER: m = kBGR; d.comps = 3; d.integer = true; break;
    case GL_RGBA_INTEGER: m = kRGBA; d.comps = 4; d.integer = true; break;
    case GL_BGRA_INTEGER: m = kBGRA; d.comps = 4; d.integer = true; break;
    case GL_STENCIL_INDEX: m = kR; d.comps = 1; d.stencil = true; d.integer = true; break;
    case GL_DEPTH_STENCIL:
        if (type != GL_UNSIGNED_INT_24_8 && type != GL_FLOAT_32_UNSIGNED_INT_24_8_REV) return GL_INVALID_OPERATION;
        d.depthStencil = true;
        d.depth = true;
        d.comps = 1;
        d.ctype = type;
        d.compSize = 4;
        d.bpp = type == GL_UNSIGNED_INT_24_8 ? 4 : 8;
        return 0;
    default: return GL_INVALID_ENUM;
    }
    memcpy(d.map, m, (size_t)d.comps);
    if (d.integer && !d.stencil && (type == GL_FLOAT || type == GL_HALF_FLOAT)) return GL_INVALID_OPERATION;
    if (d.stencil && type != GL_UNSIGNED_BYTE && type != GL_BYTE && type != GL_UNSIGNED_SHORT && type != GL_SHORT && type != GL_UNSIGNED_INT &&
        type != GL_INT && type != GL_FLOAT && type != GL_HALF_FLOAT)
        return GL_INVALID_OPERATION;
    switch (type) {
    case GL_UNSIGNED_BYTE: case GL_BYTE: d.compSize = 1; d.ctype = type; break;
    case GL_UNSIGNED_SHORT: case GL_SHORT: case GL_HALF_FLOAT: d.compSize = 2; d.ctype = type; break;
    case GL_UNSIGNED_INT: case GL_INT: case GL_FLOAT: d.compSize = 4; d.ctype = type; break;
    case GL_UNSIGNED_INT_8_8_8_8_REV: // component 0 in the lowest byte: on a little-endian CPU the same bytes as UNSIGNED_BYTE
    case GL_UNSIGNED_INT_8_8_8_8:     // component 0 in the highest byte: UNSIGNED_BYTE with the components reversed
        if (d.comps != 4 || d.depth) return GL_INVALID_OPERATION;
        d.compSize = 1;
        d.ctype = GL_UNSIGNED_BYTE;
        if (type == GL_UNSIGNED_INT_8_8_8_8) {
            int8_t r[4] = {d.map[3], d.map[2], d.map[1], d.map[0]};
            memcpy(d.map, r, 4);
        }
        break;
    case GL_UNSIGNED_BYTE_3_3_2: case GL_UNSIGNED_BYTE_2_3_3_REV: case GL_UNSIGNED_SHORT_5_6_5: case GL_UNSIGNED_SHORT_5_6_5_REV:
    case GL_UNSIGNED_SHORT_4_4_4_4: case GL_UNSIGNED_SHORT_4_4_4_4_REV: case GL_UNSIGNED_SHORT_5_5_5_1: case GL_UNSIGNED_SHORT_1_5_5_5_REV:
    case GL_UNSIGNED_INT_10_10_10_2: case GL_UNSIGNED_INT_2_10_10_10_REV: case GL_UNSIGNED_INT_10F_11F_11F_REV:
    case GL_UNSIGNED_INT_5_9_9_9_REV: {
        // packed types (M2 packs them, with Apple's rounding: measured)
        const int k = m2::packedKindOf(type);
        const int nf = m2::packedFields(k);
        if (!k || d.depth || nf != d.comps) return GL_INVALID_OPERATION;
        if (d.integer && type != GL_UNSIGNED_INT_2_10_10_10_REV && type != GL_UNSIGNED_INT_10_10_10_2) return GL_INVALID_OPERATION;
        d.packed = k;
        d.ctype = type;
        d.compSize = m2::packedBytes(k);
        d.bpp = d.compSize;
        return 0;
    }
    case GL_UNSIGNED_INT_24_8: case GL_FLOAT_32_UNSIGNED_INT_24_8_REV:
        VSM_UNSUPPORTED(GL_INVALID_OPERATION, "glReadPixels: packed type 0x%x is not supported by vsmetal", type);
        return -1;
    default: return GL_INVALID_ENUM;
    }
    d.bpp = d.compSize * d.comps;
    return 0;
}

inline double clampd(double v, double lo, double hi) { return v < lo ? lo : v > hi ? hi : v; }

// GL's conversion of a component to the destination type: clamp, then round to nearest (GL 4.1 section 4.3.2).
// bits[c] : the width of the unsigned normalised source channel c (0: float or signed). Apple narrows such a
// value to a narrower normalised destination by keeping its top bits (a 10-bit 307 reads as the byte 76).
inline void encode(const DstFmt &d, const double px[4], uint8_t *o, const uint8_t *bits = nullptr) {
    static const uint8_t kNoBits[4] = {0, 0, 0, 0};
    if (!bits) bits = kNoBits;
    if (d.packed) {
        double f[4] = {0, 0, 0, 1};
        uint8_t fb[4] = {0, 0, 0, 0};
        for (int i = 0; i < d.comps; i++) { f[i] = px[d.map[i]]; fb[i] = bits[d.map[i]]; }
        m2::packFields(d.packed, d.integer, f, fb, o);
        return;
    }
    if (!d.integer && (d.ctype == GL_UNSIGNED_BYTE || d.ctype == GL_UNSIGNED_SHORT)) {
        const int b = d.ctype == GL_UNSIGNED_BYTE ? 8 : 16;
        bool narrowing = false;
        for (int i = 0; i < d.comps; i++) narrowing = narrowing || bits[d.map[i]] > b;
        if (narrowing) {
            for (int i = 0; i < d.comps; i++) {
                const int c = d.map[i], sb = bits[c];
                const double v = px[c];
                uint32_t x = sb > b ? (uint32_t)((uint64_t)llround(v * (double)((1ull << sb) - 1)) >> (sb - b)) : (uint32_t)llround(clampd(v, 0, 1) * (double)((1u << b) - 1));
                if (b == 8) o[i] = (uint8_t)x;
                else { uint16_t s = (uint16_t)x; memcpy(o + i * 2, &s, 2); }
            }
            return;
        }
    }
    if (d.integer) { // by value, saturated to the type (Apple's GL, measured)
        for (int i = 0; i < d.comps; i++) {
            const double v = px[d.map[i]];
            switch (d.ctype) {
            case GL_UNSIGNED_BYTE: o[i] = (uint8_t)clampd(v, 0, 255); break;
            case GL_BYTE: ((int8_t *)o)[i] = (int8_t)clampd(v, -128, 127); break;
            case GL_UNSIGNED_SHORT: { uint16_t c = (uint16_t)clampd(v, 0, 65535); memcpy(o + i * 2, &c, 2); break; }
            case GL_SHORT: { int16_t c = (int16_t)clampd(v, -32768, 32767); memcpy(o + i * 2, &c, 2); break; }
            case GL_UNSIGNED_INT: { uint32_t c = (uint32_t)clampd(v, 0, 4294967295.0); memcpy(o + i * 4, &c, 4); break; }
            case GL_INT: { int32_t c = (int32_t)clampd(v, -2147483648.0, 2147483647.0); memcpy(o + i * 4, &c, 4); break; }
            case GL_FLOAT: { float c = (float)v; memcpy(o + i * 4, &c, 4); break; }      // stencil indices only
            case GL_HALF_FLOAT: { __fp16 h = (__fp16)(float)v; memcpy(o + i * 2, &h, 2); break; }
            }
        }
        return;
    }
    for (int i = 0; i < d.comps; i++) {
        double v = px[d.map[i]];
        bool nan = v != v;
        switch (d.ctype) {
        case GL_UNSIGNED_BYTE: o[i] = nan ? 0 : (uint8_t)llround(clampd(v, 0, 1) * 255.0); break;
        case GL_BYTE: ((int8_t *)o)[i] = nan ? 0 : (int8_t)llround(clampd(v, -1, 1) * 127.0); break;
        case GL_UNSIGNED_SHORT: { uint16_t c = nan ? 0 : (uint16_t)llround(clampd(v, 0, 1) * 65535.0); memcpy(o + i * 2, &c, 2); break; }
        case GL_SHORT: { int16_t c = nan ? 0 : (int16_t)llround(clampd(v, -1, 1) * 32767.0); memcpy(o + i * 2, &c, 2); break; }
        case GL_UNSIGNED_INT: { uint32_t c = nan ? 0 : (uint32_t)llround(clampd(v, 0, 1) * 4294967295.0); memcpy(o + i * 4, &c, 4); break; }
        case GL_INT: { int32_t c = nan ? 0 : (int32_t)llround(clampd(v, -1, 1) * 2147483647.0); memcpy(o + i * 4, &c, 4); break; }
        case GL_FLOAT: { float c = (float)v; memcpy(o + i * 4, &c, 4); break; }
        case GL_HALF_FLOAT: { __fp16 h = (__fp16)(float)v; memcpy(o + i * 2, &h, 2); break; }
        }
    }
}

// ---- the source --------------------------------------------------------------------------------------------------

struct Source {
    id<MTLTexture> tex = nil;
    uint32_t level = 0, slice = 0;
    SrcFmt fmt;
    bool alphaIsOne = false;
    int width = 0, height = 0;
    bool defaultFb = false;    // framebuffer 0: "anything pending" decides the wait
    uint64_t lastUse = 0;      // application texture: its lastUseSerial
    MTLBlitOption blitOption = MTLBlitOptionNone;
};

void fillSize(Source &s, int w, int h) {
    s.width = w > 0 ? w : (int)MAX(1, s.tex.width >> s.level);
    s.height = h > 0 ? h : (int)MAX(1, s.tex.height >> s.level);
}

// The GPU must have finished writing the source before the CPU reads it. GL waits here too.
void syncSource(const Source &s) {
    uint64_t done = cmd::completedSerial();
    if (s.defaultFb) {
        if (cmd::isOpen()) cmd::commit(cmd::Wait::UntilCompleted);
        else if (done + 1 < cmd::serial()) {
            cmd::waitForCommitted();
            stats.syncReadbacks++;
        }
        return;
    }
    if (s.lastUse <= done) return;
    if (cmd::isOpen() && s.lastUse >= cmd::serial()) cmd::commit(cmd::Wait::UntilCompleted);
    else {
        cmd::waitForCommitted();
        stats.syncReadbacks++;
    }
}

bool resolveColor(Source &s) {
    Framebuffer *fb = readFramebuffer();
    if (!fb) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, "glReadPixels: framebuffer 0 is bound and there is no current window");
        return false;
    }
    if (fb->readBuffer == GL_NONE) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, "glReadPixels: the read buffer is GL_NONE");
        return false;
    }
    Texture *appTex = nullptr;
    if (!fb->isDefault) {
        unsigned idx = fb->readBuffer - GL_COLOR_ATTACHMENT0;
        if (idx < (unsigned)kMaxColorAttachments) appTex = fb->color[idx].texture.get();
    }
    uint64_t errs = stats.glErrors;
    m2::AttachmentTarget at = m3::readSource();
    if (at.texture) {
        s.tex = at.texture;
        s.level = at.level;
        s.slice = at.slice;
        s.alphaIsOne = at.alphaIsOne;
        fillSize(s, at.width, at.height);
    } else {
        if (stats.glErrors != errs) return false; // M3 said why (incomplete framebuffer ...)
        // Stand-in until M3's readSource exists (its weak default returns nil): resolve the read buffer here.
        m3::endPass(m3::EndReason::Readback);
        m3::flushPendingClears(fb);
        if (fb->isDefault) {
            Window *w = g.current;
            bool front = fb->readBuffer == GL_FRONT || fb->readBuffer == GL_FRONT_LEFT;
            s.tex = front && w->front ? w->front : w->color;
        } else if (appTex) {
            unsigned idx = fb->readBuffer - GL_COLOR_ATTACHMENT0;
            s.tex = appTex->mtl;
            s.level = (uint32_t)fb->color[idx].level;
            s.slice = (uint32_t)fb->color[idx].layer;
            s.alphaIsOne = appTex->alphaIsOne;
        }
        if (!s.tex) {
            VSM_GL_ERROR(GL_INVALID_OPERATION, "glReadPixels: the read buffer has no image");
            return false;
        }
        fillSize(s, 0, 0);
    }
    s.defaultFb = fb->isDefault;
    s.lastUse = appTex ? appTex->lastUseSerial : 0;
    s.fmt = describe(s.tex.pixelFormat);
    return true;
}

// the read framebuffer's stencil image (a depth-stencil image's stencil plane, or a STENCIL_INDEX8
// renderbuffer), after ending the pass and executing a clear owed to the framebuffer.
bool resolveStencil(Source &s) {
    Framebuffer *fb = readFramebuffer();
    if (!fb) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, "glReadPixels: framebuffer 0 is bound and there is no current window");
        return false;
    }
    m3::endPass(m3::EndReason::Readback);
    m3::flushPendingClears(fb);
    if (fb->isDefault) {
        s.tex = g.current ? g.current->depthStencil : nil;
        s.defaultFb = true;
    } else {
        Attachment &a = fb->stencil;
        Texture *t = a.texture.get();
        if (t) {
            s.tex = t->mtl;
            s.level = (uint32_t)a.level;
            s.slice = (uint32_t)a.layer;
            s.lastUse = t->lastUseSerial;
        }
    }
    const MTLPixelFormat f = s.tex ? s.tex.pixelFormat : MTLPixelFormatInvalid;
    if (f != MTLPixelFormatDepth32Float_Stencil8 && f != MTLPixelFormatStencil8 && f != MTLPixelFormatDepth24Unorm_Stencil8) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, "glReadPixels: GL_STENCIL_INDEX / GL_DEPTH_STENCIL but the read framebuffer has no stencil buffer");
        return false;
    }
    fillSize(s, 0, 0);
    s.fmt.kind = SK::Stencil8;
    s.fmt.bpp = 1;
    s.fmt.blitOnly = true;
    s.blitOption = f == MTLPixelFormatStencil8 ? MTLBlitOptionNone : MTLBlitOptionStencilFromDepthStencil;
    return true;
}

bool resolveDepth(Source &s) {
    Framebuffer *fb = readFramebuffer();
    if (!fb) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, "glReadPixels: framebuffer 0 is bound and there is no current window");
        return false;
    }
    // M3 resolves the depth image and executes a clear owed to it. Its weak default returns
    // nil without an error; then the attachment is resolved here as before.
    uint64_t errs = stats.glErrors;
    m2::AttachmentTarget at = m3::readDepthSource();
    if (stats.glErrors != errs) return false;
    if (at.texture) {
        s.tex = at.texture;
        s.level = at.level;
        s.slice = at.slice;
        s.defaultFb = fb->isDefault;
        if (at.object) s.lastUse = at.object->lastUseSerial;
        fillSize(s, at.width, at.height);
        s.fmt = describe(s.tex.pixelFormat);
        if (!s.fmt.depth) {
            VSM_GL_ERROR(GL_INVALID_OPERATION, "glReadPixels: GL_DEPTH_COMPONENT but the depth attachment is not a depth format");
            return false;
        }
        if (s.tex.pixelFormat == MTLPixelFormatDepth32Float_Stencil8) s.blitOption = MTLBlitOptionDepthFromDepthStencil;
        return true;
    }
    m3::endPass(m3::EndReason::Readback);
    m3::flushPendingClears(fb);
    if (fb->isDefault) {
        s.tex = g.current->depthStencil;
        s.defaultFb = true;
    } else {
        Attachment &a = fb->depth;
        Texture *t = a.texture.get();
        if (t) {
            s.tex = t->mtl;
            s.level = (uint32_t)a.level;
            s.slice = (uint32_t)a.layer;
            s.lastUse = t->lastUseSerial;
        }
    }
    if (!s.tex) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, "glReadPixels: GL_DEPTH_COMPONENT but the read framebuffer has no depth buffer");
        return false;
    }
    fillSize(s, 0, 0);
    s.fmt = describe(s.tex.pixelFormat);
    if (!s.fmt.depth) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, "glReadPixels: GL_DEPTH_COMPONENT but the depth attachment is not a depth format");
        return false;
    }
    if (s.tex.pixelFormat == MTLPixelFormatDepth32Float_Stencil8) s.blitOption = MTLBlitOptionDepthFromDepthStencil;
    return true;
}

// ---- fetching rows ---------------------------------------------------------------------------------------------------

std::vector<uint8_t> sStrip;           // CPU strip for paths B and C (grow-only)
id<MTLBuffer> sStaging = nil;          // blit staging (grow-only)
constexpr size_t kStripBytes = 512 * 1024;

inline void getRows(const Source &s, int x, int y, int w, int h, void *dst, size_t stride) {
    MTLRegion r = MTLRegionMake2D((NSUInteger)x, (NSUInteger)y, (NSUInteger)w, (NSUInteger)h);
    if (s.tex.textureType == MTLTextureType3D) {
        r.origin.z = s.slice;
        [s.tex getBytes:dst bytesPerRow:stride bytesPerImage:stride * (size_t)h fromRegion:r mipmapLevel:s.level slice:0];
    } else if (s.slice == 0 && s.tex.textureType == MTLTextureType2D) {
        [s.tex getBytes:dst bytesPerRow:stride fromRegion:r mipmapLevel:s.level];
    } else {
        [s.tex getBytes:dst bytesPerRow:stride bytesPerImage:stride * (size_t)h fromRegion:r mipmapLevel:s.level slice:s.slice];
    }
}

bool needsBlit(const Source &s) { return s.fmt.blitOnly || s.tex.storageMode == MTLStorageModePrivate || s.tex.storageMode == MTLStorageModeMemoryless; }

// Blits the region to the staging buffer (tight rows) and waits. Returns its CPU address or null.
const uint8_t *blitRegion(const Source &s, int x, int y, int w, int h) {
    size_t stride = (size_t)w * s.fmt.bpp, need = stride * (size_t)h;
    VSM_POOL {
        if (!sStaging || sStaging.length < need) {
            sStaging = [dev.device newBufferWithLength:MAX(need, (size_t)65536) options:MTLResourceStorageModeShared];
            sStaging.label = @"vsm readback staging";
        }
        if (!sStaging) return nullptr;
        m3::endPass(m3::EndReason::Readback);
        id<MTLBlitCommandEncoder> b = cmd::blitEncoder();
        MTLOrigin o = {(NSUInteger)x, (NSUInteger)y, 0};
        uint32_t slice = s.slice;
        if (s.tex.textureType == MTLTextureType3D) {
            o.z = slice;
            slice = 0;
        }
        [b copyFromTexture:s.tex sourceSlice:slice sourceLevel:s.level sourceOrigin:o sourceSize:MTLSizeMake((NSUInteger)w, (NSUInteger)h, 1)
                  toBuffer:sStaging destinationOffset:0 destinationBytesPerRow:stride destinationBytesPerImage:need options:s.blitOption];
        [b endEncoding];
        cmd::commit(cmd::Wait::UntilCompleted);
    }
    return (const uint8_t *)cpuOf(sStaging);
}

// Copies the clipped rectangle (x, y, w, h) of `s` to `dst` (address of the first destination pixel), rows `stride`
// bytes apart, converting to `d`. Returns false if the source format is not readable.
bool copyOut(const Source &s, int x, int y, int w, int h, uint8_t *dst, size_t stride, const DstFmt &d) {
    const SrcFmt &f = s.fmt;
    bool src8 = f.kind == SK::RGBA8 || f.kind == SK::BGRA8;
    bool blit = needsBlit(s);

    // Path A: 4 x 8 bits from 4 x 8 bits.
    if (src8 && !d.depth && d.ctype == GL_UNSIGNED_BYTE && d.comps == 4 && (d.format == GL_RGBA || d.format == GL_BGRA) &&
        d.type != GL_UNSIGNED_INT_8_8_8_8 && stride >= (size_t)w * 4) {
        bool srcBGRA = f.kind == SK::BGRA8, dstBGRA = d.format == GL_BGRA;
        bool swap = srcBGRA != dstBGRA;
        size_t rowBytes = (size_t)w * 4;
        if (blit) {
            const uint8_t *src = blitRegion(s, x, y, w, h);
            if (!src) return false;
            for (int r = 0; r < h; r++) {
                uint8_t *o = dst + (size_t)r * stride;
                memcpy(o, src + (size_t)r * rowBytes, rowBytes);
                if (swap) swizzleRB(o, (size_t)w, s.alphaIsOne);
                else if (s.alphaIsOne) forceAlpha(o, (size_t)w);
            }
            return true;
        }
        if (!swap && !s.alphaIsOne) {
            getRows(s, x, y, w, h, dst, stride); // a plain copy
            return true;
        }
        int strip = (int)MAX((size_t)1, kStripBytes / MAX(stride, (size_t)1));
        for (int r0 = 0; r0 < h; r0 += strip) {
            int n = MIN(strip, h - r0);
            uint8_t *o = dst + (size_t)r0 * stride;
            getRows(s, x, y + r0, w, n, o, stride);
            for (int r = 0; r < n; r++) {
                if (swap) swizzleRB(o + (size_t)r * stride, (size_t)w, s.alphaIsOne);
                else forceAlpha(o + (size_t)r * stride, (size_t)w);
            }
        }
        return true;
    }

    if (f.kind == SK::Unknown) return false;
    if (f.depth != d.depth) return false; // callers resolve depth and colour separately; never reached

    // Path B: 3 x 8 bits from 4 x 8 bits.
    bool pathB = src8 && d.ctype == GL_UNSIGNED_BYTE && d.comps == 3 && (d.format == GL_RGB || d.format == GL_BGR);
    bool swapB = pathB && ((f.kind == SK::BGRA8) != (d.format == GL_BGR));

    size_t srcRow = (size_t)w * f.bpp;
    auto convertRows = [&](const uint8_t *src, int r0, int n) {
        for (int r = 0; r < n; r++) {
            const uint8_t *sp = src + (size_t)r * srcRow;
            uint8_t *o = dst + (size_t)(r0 + r) * stride;
            if (pathB) {
                pack3(sp, o, (size_t)w, swapB);
                continue;
            }
            double px[4];
            uint8_t bits[4] = {0, 0, 0, 0};
            const uint8_t kb = srcUnormBits(f.kind);
            for (int i = 0; i < w; i++, sp += f.bpp, o += d.bpp) {
                if (f.kind == SK::Integer) decodeInteger(f, sp, px);
                else if (f.kind == SK::Packed) m2::unpackFields(f.packed, false, sp, px, bits);
                else { decode(f.kind, sp, px); bits[0] = bits[1] = bits[2] = bits[3] = kb; }
                if (s.alphaIsOne) { px[3] = 1; bits[3] = 0; }
                encode(d, px, o, bits);
            }
        }
    };
    if (blit) {
        const uint8_t *src = blitRegion(s, x, y, w, h);
        if (!src) return false;
        convertRows(src, 0, h);
        return true;
    }
    int strip = (int)MAX((size_t)1, kStripBytes / MAX(srcRow, (size_t)1));
    size_t need = srcRow * (size_t)MIN(strip, h);
    if (sStrip.size() < need) sStrip.resize(need);
    for (int r0 = 0; r0 < h; r0 += strip) {
        int n = MIN(strip, h - r0);
        getRows(s, x, y + r0, w, n, sStrip.data(), srcRow);
        convertRows(sStrip.data(), r0, n);
    }
    return true;
}

} // namespace

// ---- the replayer's entry -----------------------------------------------------------------------------------------

int readDefaultFramebuffer(Window *w, int width, int height, uint8_t *rgba) {
    if (!w || !rgba) return -1;
    if (width != w->fbWidth || height != w->fbHeight) {
        VSM_WARN("readDefaultFramebuffer: asked for %dx%d, framebuffer 0 is %dx%d", width, height, w->fbWidth, w->fbHeight);
        return -1;
    }
    m3::endPass(m3::EndReason::Readback);
    m3::flushPendingClears(&w->fb0);
    Source s;
    s.tex = w->color;
    if (!s.tex) {
        VSM_WARN("readDefaultFramebuffer: framebuffer 0 has no colour texture (M3 has not created it)");
        return -1;
    }
    fillSize(s, 0, 0);
    if (s.width != width || s.height != height) {
        VSM_WARN("readDefaultFramebuffer: colour texture is %dx%d, window framebuffer %dx%d", s.width, s.height, width, height);
        return -1;
    }
    s.defaultFb = true;
    s.fmt = describe(s.tex.pixelFormat);
    DstFmt d;
    describeDst(GL_RGBA, GL_UNSIGNED_BYTE, d);
    if (!needsBlit(s)) syncSource(s);
    return copyOut(s, 0, 0, width, height, rgba, (size_t)width * 4, d) ? 0 : -1;
}

} // namespace m7

// ---- glReadPixels ---------------------------------------------------------------------------------------------------
namespace gl {

void ReadPixels(GLint x, GLint y, GLsizei width, GLsizei height, GLenum format, GLenum type, GLvoid *pixels) {
    using namespace m7;
    if (width < 0 || height < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glReadPixels: negative width or height");
    DstFmt d;
    int e = describeDst(format, type, d);
    if (e == -1) return;
    if (e) return VSM_GL_ERROR((GLenum)e, "glReadPixels: invalid format or type");
    {   // a multisampled read framebuffer cannot be read (GL 4.1 section 18.2; Apple: GL_INVALID_OPERATION)
        Framebuffer *rf = readFramebuffer();
        if (rf && !rf->isDefault) {
            bool ms = false;
            for (int i = 0; i < kMaxColorAttachments; i++) ms = ms || (rf->color[i].texture && rf->color[i].texture->mtl.sampleCount > 1);
            ms = ms || (rf->depth.texture && rf->depth.texture->mtl.sampleCount > 1) || (rf->stencil.texture && rf->stencil.texture->mtl.sampleCount > 1);
            if (ms) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glReadPixels: the read framebuffer is multisampled (resolve it with glBlitFramebuffer)");
        }
    }

    // Destination layout from the pack state (GL 4.1 section 4.3.2 / 3.7.5): row stride is the row length rounded up
    // to the alignment; skips move the start.
    const PixelStore &ps = g.pack;
    size_t rowPixels = (size_t)(ps.rowLength > 0 ? ps.rowLength : width);
    size_t align = (size_t)(ps.alignment > 0 ? ps.alignment : 1);
    size_t stride = (rowPixels * (size_t)d.bpp + align - 1) / align * align;
    size_t skip = (size_t)ps.skipRows * stride + (size_t)ps.skipPixels * (size_t)d.bpp;
    if (ps.swapBytes && d.compSize > 1) VSM_LOG_ONCE(LOG_WARN, "glReadPixels: GL_PACK_SWAP_BYTES is not supported; bytes are not swapped");

    uint8_t *base = (uint8_t *)pixels;
    if (g.pixelPackBuffer) {
        Buffer *b = g.buffers.get(g.pixelPackBuffer);
        if (!b) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glReadPixels: pixel pack buffer has no object");
        if (b->mapped) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glReadPixels: pixel pack buffer is mapped");
        size_t off = (size_t)(uintptr_t)pixels;
        if (width > 0 && height > 0) {
            size_t end = off + skip + (size_t)(height - 1) * stride + (size_t)width * d.bpp;
            if (end > b->size) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glReadPixels: the pixels do not fit in the pixel pack buffer");
        }
        if (d.compSize > 1 && off % (size_t)d.compSize) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glReadPixels: pack buffer offset not a multiple of the type size");
        if (width == 0 || height == 0) return;
        uint8_t *cpu = (uint8_t *)m1::cpuContents(b, true);
        if (!cpu) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glReadPixels: pixel pack buffer has no storage");
        base = cpu + off;
    } else if (!pixels) {
        if (width == 0 || height == 0) return;
        return VSM_GL_ERROR(GL_INVALID_VALUE, "glReadPixels: null pointer");
    }

    if (d.depthStencil) { // the two planes, read separately and joined (24-bit depth truncated, as Apple's GL)
        Source sd, ss;
        if (!resolveDepth(sd) || !resolveStencil(ss)) return;
        if (sd.width != ss.width || sd.height != ss.height) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glReadPixels: depth and stencil images differ in size");
        int x0 = MAX(x, 0), y0 = MAX(y, 0);
        int x1 = (int)MIN((int64_t)x + width, (int64_t)sd.width), y1 = (int)MIN((int64_t)y + height, (int64_t)sd.height);
        if (x1 <= x0 || y1 <= y0) return;
        const int w = x1 - x0, h = y1 - y0;
        std::vector<float> depth((size_t)w * h);
        std::vector<uint8_t> sten((size_t)w * h);
        DstFmt df, sf;
        describeDst(GL_DEPTH_COMPONENT, GL_FLOAT, df);
        describeDst(GL_STENCIL_INDEX, GL_UNSIGNED_BYTE, sf);
        if (!copyOut(sd, x0, y0, w, h, (uint8_t *)depth.data(), (size_t)w * 4, df) || !copyOut(ss, x0, y0, w, h, sten.data(), (size_t)w, sf)) return;
        uint8_t *first = base + skip + (size_t)(y0 - y) * stride + (size_t)(x0 - x) * d.bpp;
        for (int r = 0; r < h; r++) {
            uint8_t *o = first + (size_t)r * stride;
            for (int i = 0; i < w; i++, o += d.bpp) {
                const float f = fminf(fmaxf(depth[(size_t)r * w + i], 0.f), 1.f);
                const uint8_t st = sten[(size_t)r * w + i];
                if (d.type == GL_UNSIGNED_INT_24_8) { uint32_t v = ((uint32_t)((double)f * 16777215.0) << 8) | st; memcpy(o, &v, 4); }
                else { uint32_t v = st; memcpy(o, &f, 4); memcpy(o + 4, &v, 4); }
            }
        }
        return;
    }
    Source s;
    if (!(d.stencil ? resolveStencil(s) : d.depth ? resolveDepth(s) : resolveColor(s))) return;
    if (s.fmt.kind == SK::Unknown) {
        VSM_UNSUPPORTED(GL_INVALID_OPERATION, "glReadPixels: source pixel format %d is not readable by vsmetal", (int)s.tex.pixelFormat);
        return;
    }
    if (!d.stencil && (s.fmt.kind == SK::Integer) != d.integer)
        return VSM_GL_ERROR(GL_INVALID_OPERATION, "glReadPixels: an integer read needs an integer colour buffer and the reverse");
    // Clip to the source; destination pixels outside it are left as they are.
    int x0 = MAX(x, 0), y0 = MAX(y, 0);
    int x1 = (int)MIN((int64_t)x + width, (int64_t)s.width), y1 = (int)MIN((int64_t)y + height, (int64_t)s.height);
    if (x1 <= x0 || y1 <= y0) return;
    uint8_t *first = base + skip + (size_t)(y0 - y) * stride + (size_t)(x0 - x) * d.bpp;
    if (!needsBlit(s)) syncSource(s);
    if (!copyOut(s, x0, y0, x1 - x0, y1 - y0, first, stride, d)) return;
    // glClampColor(GL_CLAMP_READ_COLOR, GL_TRUE) clamps colour read as FLOAT / HALF_FLOAT to [0, 1] (Apple, probe
    // measured: -0.5, 2 read 0, 1); GL_FIXED_ONLY and GL_FALSE leave float buffers as they are.
    if (__builtin_expect(g.clampReadColor == GL_TRUE, 0) && !d.depth && !d.stencil && !d.integer && !d.packed &&
        (d.type == GL_FLOAT || d.type == GL_HALF_FLOAT)) {
        const size_t n = (size_t)(x1 - x0) * (size_t)d.comps;
        for (int r = 0; r < y1 - y0; r++) {
            uint8_t *row = first + (size_t)r * stride;
            if (d.type == GL_FLOAT) {
                for (size_t i = 0; i < n; i++) {
                    float f;
                    memcpy(&f, row + 4 * i, 4);
                    if (f < 0.f || f > 1.f) { f = f < 0.f ? 0.f : 1.f; memcpy(row + 4 * i, &f, 4); }
                }
            } else {
                for (size_t i = 0; i < n; i++) {
                    __fp16 h;
                    memcpy(&h, row + 2 * i, 2);
                    const float f = (float)h;
                    if (f < 0.f || f > 1.f) { h = (__fp16)(f < 0.f ? 0.f : 1.f); memcpy(row + 2 * i, &h, 2); }
                }
            }
        }
    }
}

} // namespace gl
} // namespace vsm
