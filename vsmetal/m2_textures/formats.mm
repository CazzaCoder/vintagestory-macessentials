// M2: the format table and the CPU pixel conversions.
//
// Every rule below that involves rounding was measured against Apple's OpenGL on this Mac ("4.1 Metal - 91.7",
// Apple M4 Pro) with the probes described in, not taken from the GL specification: Apple's GL differs from
// the 4.1 text in several places (float -> half truncates, unsized formats take their precision from the type, NaN
// clamps to 1, signed-to-unsigned uses c * (1/32767) rather than (2c + 1) / 65535).
#include <math.h>
#include <string.h>

#include "m2_textures/m2.h"

namespace vsm {
namespace m2 {

int compSize(Comp c) {
    switch (c) {
    case Comp::U8: case Comp::S8: return 1;
    case Comp::U16: case Comp::S16: case Comp::F16: return 2;
    case Comp::U32: case Comp::S32: case Comp::F32: return 4;
    }
    return 0;
}

bool sameLayout(const Layout &a, const Layout &b) {
    if (a.n != b.n || a.comp != b.comp || a.depth != b.depth || a.integer != b.integer || a.packed != b.packed) return false;
    for (int i = 0; i < a.n; i++)
        if (a.ch[i] != b.ch[i]) return false;
    return !(b.clampDepth && !a.clampDepth);
}

static Layout makeLayout(Comp c, int n, int c0, int c1 = -1, int c2 = -1, int c3 = -1) {
    Layout l;
    l.n = (uint8_t)n;
    l.ch[0] = (int8_t)c0; l.ch[1] = (int8_t)c1; l.ch[2] = (int8_t)c2; l.ch[3] = (int8_t)c3;
    l.comp = c;
    l.bpp = (uint8_t)(n * compSize(c));
    return l;
}

// ---- client (format, type) ---------------------------------------------------------------------------------------

#ifndef GL_UNSIGNED_INT_10F_11F_11F_REV
#define GL_UNSIGNED_INT_10F_11F_11F_REV 0x8C3B
#endif
#ifndef GL_UNSIGNED_INT_5_9_9_9_REV
#define GL_UNSIGNED_INT_5_9_9_9_REV 0x8C3E
#endif

// the packed types. Field k (GL's component order) has size[k] bits; non-REV types put field 0 in the most
// significant bits, REV types in the least significant.
struct PackedDesc { uint8_t bytes, n, size[4]; bool rev; };
static const PackedDesc kPacked[] = {
    {0, 0, {0, 0, 0, 0}, false},  // PK_NONE
    {1, 3, {3, 3, 2, 0}, false},  // 3_3_2
    {1, 3, {3, 3, 2, 0}, true},   // 2_3_3_REV
    {2, 3, {5, 6, 5, 0}, false},  // 5_6_5
    {2, 3, {5, 6, 5, 0}, true},   // 5_6_5_REV
    {2, 4, {4, 4, 4, 4}, false},  // 4_4_4_4
    {2, 4, {4, 4, 4, 4}, true},   // 4_4_4_4_REV
    {2, 4, {5, 5, 5, 1}, false},  // 5_5_5_1
    {2, 4, {5, 5, 5, 1}, true},   // 1_5_5_5_REV
    {4, 4, {10, 10, 10, 2}, false}, // 10_10_10_2
    {4, 4, {10, 10, 10, 2}, true},  // 2_10_10_10_REV
    {4, 3, {11, 11, 10, 0}, true},  // 10F_11F_11F_REV
    {4, 3, {9, 9, 9, 0}, true},     // 5_9_9_9_REV (+ a 5-bit shared exponent in bits 27..31)
    {4, 1, {24, 0, 0, 0}, false},   // 24_8 (depth-stencil; handled apart)
    {8, 1, {32, 0, 0, 0}, false},   // FLOAT_32_UNSIGNED_INT_24_8_REV (depth-stencil; handled apart)
};
static Packed packedKind(GLenum type) {
    switch (type) {
    case GL_UNSIGNED_BYTE_3_3_2: return PK_332;
    case GL_UNSIGNED_BYTE_2_3_3_REV: return PK_233R;
    case GL_UNSIGNED_SHORT_5_6_5: return PK_565;
    case GL_UNSIGNED_SHORT_5_6_5_REV: return PK_565R;
    case GL_UNSIGNED_SHORT_4_4_4_4: return PK_4444;
    case GL_UNSIGNED_SHORT_4_4_4_4_REV: return PK_4444R;
    case GL_UNSIGNED_SHORT_5_5_5_1: return PK_5551;
    case GL_UNSIGNED_SHORT_1_5_5_5_REV: return PK_1555R;
    case GL_UNSIGNED_INT_10_10_10_2: return PK_1010102;
    case GL_UNSIGNED_INT_2_10_10_10_REV: return PK_2101010R;
    case GL_UNSIGNED_INT_10F_11F_11F_REV: return PK_F11F11F10R;
    case GL_UNSIGNED_INT_5_9_9_9_REV: return PK_E5999R;
    default: return PK_NONE;
    }
}
static Layout packedLayout(Packed k, int c0, int c1, int c2, int c3) {
    const PackedDesc &pd = kPacked[k];
    Layout l;
    l.n = pd.n;
    l.ch[0] = (int8_t)c0; l.ch[1] = (int8_t)c1; l.ch[2] = (int8_t)c2; l.ch[3] = (int8_t)(pd.n == 4 ? c3 : -1);
    l.comp = pd.bytes == 1 ? Comp::U8 : pd.bytes == 2 ? Comp::U16 : Comp::U32; // the word (alignment, unpack offsets)
    l.bpp = pd.bytes;
    l.packed = (uint8_t)k;
    return l;
}

static bool isPackedType(GLenum type) {
    switch (type) {
    case GL_UNSIGNED_BYTE_3_3_2: case GL_UNSIGNED_BYTE_2_3_3_REV: case GL_UNSIGNED_SHORT_5_6_5: case GL_UNSIGNED_SHORT_5_6_5_REV:
    case GL_UNSIGNED_SHORT_4_4_4_4: case GL_UNSIGNED_SHORT_4_4_4_4_REV: case GL_UNSIGNED_SHORT_5_5_5_1: case GL_UNSIGNED_SHORT_1_5_5_5_REV:
    case GL_UNSIGNED_INT_10_10_10_2: case GL_UNSIGNED_INT_2_10_10_10_REV: case GL_UNSIGNED_INT_10F_11F_11F_REV: case GL_UNSIGNED_INT_5_9_9_9_REV:
    case GL_UNSIGNED_INT_24_8: case GL_FLOAT_32_UNSIGNED_INT_24_8_REV:
        return true;
    default: return false;
    }
}

GLenum clientLayout(GLenum format, GLenum type, Layout *out, const char **unsupportedWhy) {
    *unsupportedWhy = nullptr;
    int n;
    int8_t ch[4] = {-1, -1, -1, -1};
    bool depth = false, integer = false;
    switch (format) {
    case GL_RED: n = 1; ch[0] = 0; break;
    case GL_GREEN: n = 1; ch[0] = 1; break;
    case GL_BLUE: n = 1; ch[0] = 2; break;
    case GL_RG: n = 2; ch[0] = 0; ch[1] = 1; break;
    case GL_RGB: n = 3; ch[0] = 0; ch[1] = 1; ch[2] = 2; break;
    case GL_BGR: n = 3; ch[0] = 2; ch[1] = 1; ch[2] = 0; break;
    case GL_RGBA: n = 4; ch[0] = 0; ch[1] = 1; ch[2] = 2; ch[3] = 3; break;
    case GL_BGRA: n = 4; ch[0] = 2; ch[1] = 1; ch[2] = 0; ch[3] = 3; break;
    case GL_DEPTH_COMPONENT: n = 1; ch[0] = 0; depth = true; break;
    case GL_DEPTH_STENCIL: { // only with the two depth-stencil types (Apple: GL_INVALID_OPERATION otherwise)
        if (type != GL_UNSIGNED_INT_24_8 && type != GL_FLOAT_32_UNSIGNED_INT_24_8_REV) return GL_INVALID_OPERATION;
        Layout l;
        l.n = 1;
        l.ch[0] = 0;
        l.depth = true;
        l.packed = type == GL_UNSIGNED_INT_24_8 ? PK_D24S8 : PK_D32FS8;
        l.comp = Comp::U32;
        l.bpp = type == GL_UNSIGNED_INT_24_8 ? 4 : 8;
        *out = l;
        return 0;
    }
    case GL_STENCIL_INDEX: return GL_INVALID_ENUM; // no stencil textures in GL 4.1 (Apple: GL_INVALID_ENUM)
    // integer data for integer textures (non-normalised; FLOAT and HALF_FLOAT are GL_INVALID_OPERATION).
    case GL_RED_INTEGER: n = 1; ch[0] = 0; integer = true; break;
    case GL_GREEN_INTEGER: n = 1; ch[0] = 1; integer = true; break;
    case GL_BLUE_INTEGER: n = 1; ch[0] = 2; integer = true; break;
    case GL_RG_INTEGER: n = 2; ch[0] = 0; ch[1] = 1; integer = true; break;
    case GL_RGB_INTEGER: n = 3; ch[0] = 0; ch[1] = 1; ch[2] = 2; integer = true; break;
    case GL_BGR_INTEGER: n = 3; ch[0] = 2; ch[1] = 1; ch[2] = 0; integer = true; break;
    case GL_RGBA_INTEGER: n = 4; ch[0] = 0; ch[1] = 1; ch[2] = 2; ch[3] = 3; integer = true; break;
    case GL_BGRA_INTEGER: n = 4; ch[0] = 2; ch[1] = 1; ch[2] = 0; ch[3] = 3; integer = true; break;
    default: return GL_INVALID_ENUM;
    }
    if (integer && (type == GL_FLOAT || type == GL_HALF_FLOAT)) return GL_INVALID_OPERATION;
    Comp c;
    switch (type) {
    case GL_UNSIGNED_BYTE: c = Comp::U8; break;
    case GL_BYTE: c = Comp::S8; break;
    case GL_UNSIGNED_SHORT: c = Comp::U16; break;
    case GL_SHORT: c = Comp::S16; break;
    case GL_UNSIGNED_INT: c = Comp::U32; break;
    case GL_INT: c = Comp::S32; break;
    case GL_HALF_FLOAT: c = Comp::F16; break;
    case GL_FLOAT: c = Comp::F32; break;
    case GL_UNSIGNED_INT_8_8_8_8_REV:
    case GL_UNSIGNED_INT_8_8_8_8:
        if (format != GL_RGBA && format != GL_BGRA && format != GL_RGBA_INTEGER && format != GL_BGRA_INTEGER) return GL_INVALID_OPERATION;
        c = Comp::U8;
        if (type == GL_UNSIGNED_INT_8_8_8_8) { // most significant byte first = memory bytes reversed (little endian)
            int8_t r[4] = {ch[3], ch[2], ch[1], ch[0]};
            memcpy(ch, r, 4);
        }
        break;
    default:
        if (isPackedType(type)) {
            bool ok3 = type == GL_UNSIGNED_BYTE_3_3_2 || type == GL_UNSIGNED_BYTE_2_3_3_REV || type == GL_UNSIGNED_SHORT_5_6_5 ||
                       type == GL_UNSIGNED_SHORT_5_6_5_REV || type == GL_UNSIGNED_INT_10F_11F_11F_REV || type == GL_UNSIGNED_INT_5_9_9_9_REV;
            bool okDS = type == GL_UNSIGNED_INT_24_8 || type == GL_FLOAT_32_UNSIGNED_INT_24_8_REV;
            const bool rgb = format == GL_RGB, rgba = format == GL_RGBA || format == GL_BGRA || format == GL_RGBA_INTEGER || format == GL_BGRA_INTEGER;
            if (okDS || (ok3 && !rgb) || (!ok3 && !okDS && !rgba)) return GL_INVALID_OPERATION;
            // the packed colour types. *_INTEGER only with the 10_10_10_2 pair (GL 4.1 table 3.5 allows the
            // RGBA_INTEGER / BGRA_INTEGER formats with every four-field type; Apple accepts 2_10_10_10_REV).
            const Packed k = packedKind(type);
            Layout l = packedLayout(k, ch[0], ch[1], ch[2], ch[3]);
            l.integer = integer;
            *out = l;
            return 0;
        }
        return GL_INVALID_ENUM;
    }
    Layout l = makeLayout(c, n, ch[0], ch[1], ch[2], ch[3]);
    l.depth = depth;
    l.integer = integer;
    *out = l;
    return 0;
}

// ---- the format table ----------------------------------------------------------------------------------------------

#ifndef GL_R8_SNORM
#define GL_R8_SNORM 0x8F94
#define GL_RG8_SNORM 0x8F95
#define GL_RGB8_SNORM 0x8F96
#define GL_RGBA8_SNORM 0x8F97
#define GL_R16_SNORM 0x8F98
#define GL_RG16_SNORM 0x8F99
#define GL_RGB16_SNORM 0x8F9A
#define GL_RGBA16_SNORM 0x8F9B
#endif

struct Row {
    GLint internal;
    MTLPixelFormat mtl;
    Comp comp;
    int n;          // stored GL channels (1..4); 3 = four-channel storage with alphaIsOne
    uint8_t flags;  // 1 orderFlexible, 2 depth, 4 clampDepth, 8 stencil
    const char *name;
    uint8_t packed = 0; // the storage is this Packed kind (RGBA field order)
};
enum { F_ORDER = 1, F_DEPTH = 2, F_CLAMPDEPTH = 4, F_STENCIL = 8, F_INT = 16, F_SRGB = 32, F_NORENDER = 64 };

static const Row kRows[] = {
    {GL_RGBA8, MTLPixelFormatRGBA8Unorm, Comp::U8, 4, F_ORDER, "RGBA8"},
    {GL_RGB8, MTLPixelFormatRGBA8Unorm, Comp::U8, 3, 0, "RGB8"},
    {GL_RG8, MTLPixelFormatRG8Unorm, Comp::U8, 2, 0, "RG8"},
    {GL_R8, MTLPixelFormatR8Unorm, Comp::U8, 1, 0, "R8"},
    {GL_RGBA16, MTLPixelFormatRGBA16Unorm, Comp::U16, 4, 0, "RGBA16"},
    {GL_RGB16, MTLPixelFormatRGBA16Unorm, Comp::U16, 3, 0, "RGB16"},
    {GL_RG16, MTLPixelFormatRG16Unorm, Comp::U16, 2, 0, "RG16"},
    {GL_R16, MTLPixelFormatR16Unorm, Comp::U16, 1, 0, "R16"},
    {GL_RGBA16F, MTLPixelFormatRGBA16Float, Comp::F16, 4, 0, "RGBA16F"},
    {GL_RGB16F, MTLPixelFormatRGBA16Float, Comp::F16, 3, 0, "RGB16F"},
    {GL_RG16F, MTLPixelFormatRG16Float, Comp::F16, 2, 0, "RG16F"},
    {GL_R16F, MTLPixelFormatR16Float, Comp::F16, 1, 0, "R16F"},
    {GL_RGBA32F, MTLPixelFormatRGBA32Float, Comp::F32, 4, 0, "RGBA32F"},
    {GL_RGB32F, MTLPixelFormatRGBA32Float, Comp::F32, 3, 0, "RGB32F"},
    {GL_RG32F, MTLPixelFormatRG32Float, Comp::F32, 2, 0, "RG32F"},
    {GL_R32F, MTLPixelFormatR32Float, Comp::F32, 1, 0, "R32F"},
    {GL_RGBA8_SNORM, MTLPixelFormatRGBA8Snorm, Comp::S8, 4, 0, "RGBA8_SNORM"},
    {GL_RGB8_SNORM, MTLPixelFormatRGBA8Snorm, Comp::S8, 3, 0, "RGB8_SNORM"},
    {GL_RG8_SNORM, MTLPixelFormatRG8Snorm, Comp::S8, 2, 0, "RG8_SNORM"},
    {GL_R8_SNORM, MTLPixelFormatR8Snorm, Comp::S8, 1, 0, "R8_SNORM"},
    {GL_RGBA16_SNORM, MTLPixelFormatRGBA16Snorm, Comp::S16, 4, 0, "RGBA16_SNORM"},
    {GL_RGB16_SNORM, MTLPixelFormatRGBA16Snorm, Comp::S16, 3, 0, "RGB16_SNORM"},
    {GL_RG16_SNORM, MTLPixelFormatRG16Snorm, Comp::S16, 2, 0, "RG16_SNORM"},
    {GL_R16_SNORM, MTLPixelFormatR16Snorm, Comp::S16, 1, 0, "R16_SNORM"},
    // packed formats. Metal's packed formats name their fields from the least significant bit, so each matches
    // one of GL's packed types bit for bit: B5G6R5 = 5_6_5 (RGB), ABGR4 = 4_4_4_4, A1BGR5 = 5_5_5_1,
    // RGB10A2 = 2_10_10_10_REV, RG11B10Float = 10F_11F_11F_REV, RGB9E5Float = 5_9_9_9_REV.
    {GL_RGB565, MTLPixelFormatB5G6R5Unorm, Comp::U16, 3, 0, "RGB565", PK_565},
    {GL_RGB5, MTLPixelFormatB5G6R5Unorm, Comp::U16, 3, 0, "RGB5", PK_565}, // Apple stores RGB5 as 5-6-5 (probe packed.out)
    {GL_RGBA4, MTLPixelFormatABGR4Unorm, Comp::U16, 4, 0, "RGBA4", PK_4444},
    {GL_RGB5_A1, MTLPixelFormatA1BGR5Unorm, Comp::U16, 4, 0, "RGB5_A1", PK_5551},
    {GL_RGB10_A2, MTLPixelFormatRGB10A2Unorm, Comp::U32, 4, 0, "RGB10_A2", PK_2101010R},
    {GL_RGB10, MTLPixelFormatRGB10A2Unorm, Comp::U32, 3, 0, "RGB10", PK_2101010R},
    {GL_RGB10_A2UI, MTLPixelFormatRGB10A2Uint, Comp::U32, 4, F_INT, "RGB10_A2UI", PK_2101010R},
    {GL_R11F_G11F_B10F, MTLPixelFormatRG11B10Float, Comp::U32, 3, 0, "R11F_G11F_B10F", PK_F11F11F10R},
    {GL_RGB9_E5, MTLPixelFormatRGB9E5Float, Comp::U32, 3, F_NORENDER, "RGB9_E5", PK_E5999R}, // not renderable in Apple's GL
    {GL_RGB12, MTLPixelFormatRGBA16Unorm, Comp::U16, 3, 0, "RGB12"},   // Apple: 16-bit precision (reports 12 bits)
    {GL_RGBA12, MTLPixelFormatRGBA16Unorm, Comp::U16, 4, 0, "RGBA12"},
    // sRGB. Raw bytes in RGBA8Unorm storage; decoding happens in the sampling view (m2.h, StorageFormat::srgb).
    {GL_SRGB8_ALPHA8, MTLPixelFormatRGBA8Unorm, Comp::U8, 4, F_SRGB, "SRGB8_ALPHA8"},
    {GL_SRGB8, MTLPixelFormatRGBA8Unorm, Comp::U8, 3, F_SRGB, "SRGB8"},
    // integer formats (RGB ones are four-channel storage with alpha 1, as the float RGB formats are).
    {GL_RGBA8UI, MTLPixelFormatRGBA8Uint, Comp::U8, 4, F_INT, "RGBA8UI"},
    {GL_RGB8UI, MTLPixelFormatRGBA8Uint, Comp::U8, 3, F_INT, "RGB8UI"},
    {GL_RG8UI, MTLPixelFormatRG8Uint, Comp::U8, 2, F_INT, "RG8UI"},
    {GL_R8UI, MTLPixelFormatR8Uint, Comp::U8, 1, F_INT, "R8UI"},
    {GL_RGBA8I, MTLPixelFormatRGBA8Sint, Comp::S8, 4, F_INT, "RGBA8I"},
    {GL_RGB8I, MTLPixelFormatRGBA8Sint, Comp::S8, 3, F_INT, "RGB8I"},
    {GL_RG8I, MTLPixelFormatRG8Sint, Comp::S8, 2, F_INT, "RG8I"},
    {GL_R8I, MTLPixelFormatR8Sint, Comp::S8, 1, F_INT, "R8I"},
    {GL_RGBA16UI, MTLPixelFormatRGBA16Uint, Comp::U16, 4, F_INT, "RGBA16UI"},
    {GL_RGB16UI, MTLPixelFormatRGBA16Uint, Comp::U16, 3, F_INT, "RGB16UI"},
    {GL_RG16UI, MTLPixelFormatRG16Uint, Comp::U16, 2, F_INT, "RG16UI"},
    {GL_R16UI, MTLPixelFormatR16Uint, Comp::U16, 1, F_INT, "R16UI"},
    {GL_RGBA16I, MTLPixelFormatRGBA16Sint, Comp::S16, 4, F_INT, "RGBA16I"},
    {GL_RGB16I, MTLPixelFormatRGBA16Sint, Comp::S16, 3, F_INT, "RGB16I"},
    {GL_RG16I, MTLPixelFormatRG16Sint, Comp::S16, 2, F_INT, "RG16I"},
    {GL_R16I, MTLPixelFormatR16Sint, Comp::S16, 1, F_INT, "R16I"},
    {GL_RGBA32UI, MTLPixelFormatRGBA32Uint, Comp::U32, 4, F_INT, "RGBA32UI"},
    {GL_RGB32UI, MTLPixelFormatRGBA32Uint, Comp::U32, 3, F_INT, "RGB32UI"},
    {GL_RG32UI, MTLPixelFormatRG32Uint, Comp::U32, 2, F_INT, "RG32UI"},
    {GL_R32UI, MTLPixelFormatR32Uint, Comp::U32, 1, F_INT, "R32UI"},
    {GL_RGBA32I, MTLPixelFormatRGBA32Sint, Comp::S32, 4, F_INT, "RGBA32I"},
    {GL_RGB32I, MTLPixelFormatRGBA32Sint, Comp::S32, 3, F_INT, "RGB32I"},
    {GL_RG32I, MTLPixelFormatRG32Sint, Comp::S32, 2, F_INT, "RG32I"},
    {GL_R32I, MTLPixelFormatR32Sint, Comp::S32, 1, F_INT, "R32I"},
    // CONVENTIONS.md section 3: every depth format is Depth32Float. Apple's GL clamps depth uploads to [0, 1] for all of them.
    {GL_DEPTH_COMPONENT16, MTLPixelFormatDepth32Float, Comp::F32, 1, F_DEPTH | F_CLAMPDEPTH, "DEPTH_COMPONENT16"},
    {GL_DEPTH_COMPONENT24, MTLPixelFormatDepth32Float, Comp::F32, 1, F_DEPTH | F_CLAMPDEPTH, "DEPTH_COMPONENT24"},
    {GL_DEPTH_COMPONENT32, MTLPixelFormatDepth32Float, Comp::F32, 1, F_DEPTH | F_CLAMPDEPTH, "DEPTH_COMPONENT32"},
    {GL_DEPTH_COMPONENT32F, MTLPixelFormatDepth32Float, Comp::F32, 1, F_DEPTH | F_CLAMPDEPTH, "DEPTH_COMPONENT32F"}, // Apple clamps 32F too (measured)
    // Storage only (render targets): uploads with data are reported as unsupported.
    {GL_DEPTH24_STENCIL8, MTLPixelFormatDepth32Float_Stencil8, Comp::F32, 1, F_DEPTH | F_CLAMPDEPTH | F_STENCIL, "DEPTH24_STENCIL8"},
    {GL_DEPTH32F_STENCIL8, MTLPixelFormatDepth32Float_Stencil8, Comp::F32, 1, F_DEPTH | F_CLAMPDEPTH | F_STENCIL, "DEPTH32F_STENCIL8"},
};

static const char *unsupportedInternal(GLint f) {
    switch (f) {
    case GL_RGB4: case GL_R3_G3_B2: case GL_RGBA2: // Apple's GL quantises these in ways of their own (probe packed.out)
        return "RGB4, R3_G3_B2 and RGBA2";
    case GL_COMPRESSED_RED: case GL_COMPRESSED_RG: case GL_COMPRESSED_RGB: case GL_COMPRESSED_RGBA: case GL_COMPRESSED_SRGB:
    case GL_COMPRESSED_SRGB_ALPHA: case GL_COMPRESSED_RED_RGTC1: case GL_COMPRESSED_SIGNED_RED_RGTC1: case GL_COMPRESSED_RG_RGTC2:
    case GL_COMPRESSED_SIGNED_RG_RGTC2:
        return "compressed formats";
    case GL_DEPTH_STENCIL: return "unsized DEPTH_STENCIL";
    case GL_STENCIL_INDEX8: return "stencil-only textures";
    default: return nullptr;
    }
}

static void fromRow(const Row &r, StorageFormat *out) {
    StorageFormat sf;
    sf.mtl = r.mtl;
    sf.name = r.name;
    sf.alphaIsOne = r.n == 3;
    sf.isDepth = (r.flags & F_DEPTH) != 0;
    sf.renderable = (r.flags & F_NORENDER) == 0;
    sf.hasStencil = (r.flags & F_STENCIL) != 0;
    sf.orderFlexible = (r.flags & F_ORDER) != 0;
    switch (r.n) {
    case 1: sf.layout = makeLayout(r.comp, 1, 0); break;
    case 2: sf.layout = makeLayout(r.comp, 2, 0, 1); break;
    case 3: sf.layout = makeLayout(r.comp, 4, 0, 1, 2, -1); break;
    default: sf.layout = makeLayout(r.comp, 4, 0, 1, 2, 3); break;
    }
    if (r.packed) {
        sf.alphaIsOne = r.n == 3 && kPacked[r.packed].n == 4; // RGB10: an alpha field reads 1 through the sampling view
        sf.layout = packedLayout((Packed)r.packed, 0, 1, 2, r.n == 4 ? 3 : -1);
    }
    sf.layout.depth = sf.isDepth;
    sf.integer = sf.layout.integer = (r.flags & F_INT) != 0;
    sf.srgb = (r.flags & F_SRGB) != 0;
    sf.isSigned = sf.integer && (r.comp == Comp::S8 || r.comp == Comp::S16 || r.comp == Comp::S32);
    sf.layout.clampDepth = (r.flags & F_CLAMPDEPTH) != 0;
    sf.layout.fixedDepth = sf.isDepth && r.internal != GL_DEPTH_COMPONENT32F && r.internal != GL_DEPTH32F_STENCIL8;
    *out = sf;
}

GLenum storageFormat(GLint internalformat, GLenum type, bool sizedOnly, StorageFormat *out, const char **unsupportedWhy) {
    *unsupportedWhy = nullptr;
    GLint f = internalformat;
    // Unsized formats: Apple's GL picks the precision from the type of the data.
    if (f == GL_RGBA || f == GL_RGB || f == GL_RG || f == GL_RED || f == GL_DEPTH_COMPONENT) {
        if (sizedOnly) return GL_INVALID_ENUM;
        int prec; // 8, 16 (unorm), 161 (16F), 32 (32F)
        switch (type) {
        case GL_UNSIGNED_SHORT: case GL_SHORT: case GL_UNSIGNED_INT: case GL_INT: prec = 16; break;
        case GL_HALF_FLOAT: prec = 161; break;
        case GL_FLOAT: prec = 32; break;
        default: prec = 8; break;
        }
        if (f == GL_DEPTH_COMPONENT) f = type == GL_FLOAT ? GL_DEPTH_COMPONENT32F : type == GL_UNSIGNED_SHORT ? GL_DEPTH_COMPONENT16 : GL_DEPTH_COMPONENT24;
        else if (f == GL_RGBA) f = prec == 8 ? GL_RGBA8 : prec == 16 ? GL_RGBA16 : prec == 161 ? GL_RGBA16F : GL_RGBA32F;
        else if (f == GL_RGB) f = prec == 8 ? GL_RGB8 : prec == 16 ? GL_RGB16 : prec == 161 ? GL_RGB16F : GL_RGB32F;
        else if (f == GL_RG) f = prec == 8 ? GL_RG8 : prec == 16 ? GL_RG16 : prec == 161 ? GL_RG16F : GL_RG32F;
        else f = prec == 8 ? GL_R8 : prec == 16 ? GL_R16 : prec == 161 ? GL_R16F : GL_R32F;
    }
    if (f == GL_SRGB || f == GL_SRGB_ALPHA) { // unsized sRGB: Apple stores and reports SRGB8 / SRGB8_ALPHA8 (probe srgb.out)
        if (sizedOnly) return GL_INVALID_ENUM;
        f = f == GL_SRGB ? GL_SRGB8 : GL_SRGB8_ALPHA8;
    }
    for (const Row &r : kRows)
        if (r.internal == f) {
            fromRow(r, out);
            return 0;
        }
    if (const char *why = unsupportedInternal(f)) {
        *unsupportedWhy = why;
        return GL_INVALID_ENUM;
    }
    return GL_INVALID_ENUM;
}

SampleAs samplerClass(const StorageFormat &sf) {
    return !sf.integer ? SampleAs::Color : sf.isSigned ? SampleAs::Int : SampleAs::Uint;
}

Layout storageLayout(const StorageFormat &sf, MTLPixelFormat actual) {
    Layout l = sf.layout;
    if (actual == MTLPixelFormatBGRA8Unorm) {
        l.ch[0] = 2; l.ch[1] = 1; l.ch[2] = 0; // memory B, G, R, A (alpha slot keeps sf's choice)
    }
    return l;
}

// ---- single values ------------------------------------------------------------------------------------------------

// Apple's GL converts float to half by truncation (round toward zero); magnitudes of 2^16 and above become infinity,
// those just below stay at the largest finite value; every NaN becomes sign | 0x7FFF.
uint16_t floatToHalfApple(float f) {
    uint32_t x;
    memcpy(&x, &f, 4);
    uint16_t sign = (uint16_t)((x >> 16) & 0x8000);
    uint32_t ex = (x >> 23) & 0xFF, m = x & 0x7FFFFF;
    if (ex == 0xFF) return m ? (uint16_t)(sign | 0x7FFF) : (uint16_t)(sign | 0x7C00);
    int e = (int)ex - 127;
    if (e >= 16) return (uint16_t)(sign | 0x7C00);
    if (e >= -14) return (uint16_t)(sign | ((uint32_t)(e + 15) << 10) | (m >> 13));
    if (ex == 0) return sign;
    int shift = -(e + 1);
    if (shift > 24) return sign;
    return (uint16_t)(sign | ((m | 0x800000) >> shift));
}

float halfToFloatApple(uint16_t h) {
    uint32_t sign = (uint32_t)(h & 0x8000) << 16, ex = (h >> 10) & 0x1F, m = h & 0x3FF, x;
    if (ex == 0x1F) x = m ? (sign | 0x7FFFFFFF) : (sign | 0x7F800000); // NaN reads back as sign | 0x7FFFFFFF
    else if (ex == 0) {
        if (!m) x = sign;
        else {
            int e = -1;
            do { m <<= 1; e++; } while (!(m & 0x400));
            x = sign | ((uint32_t)(127 - 15 - e) << 23) | ((m & 0x3FF) << 13);
        }
    } else x = sign | ((ex + 112) << 23) | (m << 13);
    float f;
    memcpy(&f, &x, 4);
    return f;
}

// GL's clamps as Apple's GL computes them: fminf first, so NaN becomes the upper bound.
static inline float clamp01(float v) { return fmaxf(fminf(v, 1.f), 0.f); }
static inline float clampS(float v) { return fmaxf(fminf(v, 1.f), -1.f); }

static inline __attribute__((always_inline)) float decodeT(Comp c, const uint8_t *p) {
    switch (c) {
    case Comp::U8: return (float)p[0] * (1.f / 255.f);
    case Comp::S8: return fmaxf((float)(int8_t)p[0] * (1.f / 127.f), -1.f);
    case Comp::U16: { uint16_t v; memcpy(&v, p, 2); return (float)v * (1.f / 65535.f); }
    case Comp::S16: { int16_t v; memcpy(&v, p, 2); return fmaxf((float)v * (1.f / 32767.f), -1.f); }
    case Comp::U32: { uint32_t v; memcpy(&v, p, 4); return (float)v * (1.f / 4294967295.f); }   // in float (measured)
    case Comp::S32: { int32_t v; memcpy(&v, p, 4); return fmaxf((float)v * (1.f / 2147483647.f), -1.f); }
    case Comp::F16: { uint16_t v; memcpy(&v, p, 2); return halfToFloatApple(v); }
    case Comp::F32: { float v; memcpy(&v, p, 4); return v; }
    }
    return 0;
}

static inline __attribute__((always_inline)) void encodeT(Comp c, float v, uint8_t *p, int depthReadback) {
    if ((depthReadback == 1 && c == Comp::U16) || (depthReadback && c == Comp::U32)) {
        // Apple's GL reads depth into 16- and 32-bit integers through a 24-bit value (measured): d24 >> 8 for the
        // fixed-point formats, and d24 replicated into 32 bits (which matches most, not all, values:).
        uint32_t d24 = (uint32_t)((double)clamp01(v) * 16777215.0);
        if (c == Comp::U16) { uint16_t o = (uint16_t)(d24 >> 8); memcpy(p, &o, 2); }
        else { uint32_t o = (d24 << 8) | (d24 >> 16); memcpy(p, &o, 4); }
        return;
    }
    switch (c) {
    case Comp::U8: p[0] = (uint8_t)(clamp01(v) * 255.f + 0.5f); break;
    case Comp::U16: {
        uint16_t o = (uint16_t)(clamp01(v) * 65535.f + 0.5f);
        memcpy(p, &o, 2);
        break;
    }
    case Comp::U32: { uint32_t o = (uint32_t)((double)clamp01(v) * 4294967295.0); memcpy(p, &o, 4); break; } // truncates (measured)
    case Comp::S8: { float x = clampS(v); p[0] = (uint8_t)(int8_t)(x * 127.f + (x >= 0 ? 0.5f : -0.5f)); break; }
    case Comp::S16: { float x = clampS(v); int16_t o = (int16_t)(x * 32767.f + (x >= 0 ? 0.5f : -0.5f)); memcpy(p, &o, 2); break; }
    case Comp::S32: { double x = clampS(v); int32_t o = (int32_t)(x * 2147483647.0); memcpy(p, &o, 4); break; } // truncates (measured)
    case Comp::F16: { uint16_t o = floatToHalfApple(v); memcpy(p, &o, 2); break; }
    case Comp::F32: memcpy(p, &v, 4); break;
    }
}

float decodeComp(Comp c, const uint8_t *p) { return decodeT(c, p); }
void encodeComp(Comp c, float v, uint8_t *p, int depthReadback) { encodeT(c, v, p, depthReadback); }

// The raw encoding of 1 (missing alpha) in each representation.
static void writeOne(Comp c, uint8_t *p) {
    switch (c) {
    case Comp::U8: p[0] = 0xFF; break;
    case Comp::S8: p[0] = 0x7F; break;
    case Comp::U16: p[0] = p[1] = 0xFF; break;
    case Comp::S16: { int16_t v = 32767; memcpy(p, &v, 2); break; }
    case Comp::U32: memset(p, 0xFF, 4); break;
    case Comp::S32: { int32_t v = 0x7FFFFFFF; memcpy(p, &v, 4); break; }
    case Comp::F16: { uint16_t v = 0x3C00; memcpy(p, &v, 2); break; }
    case Comp::F32: { float v = 1.f; memcpy(p, &v, 4); break; }
    }
}

// ---- block conversion ----------------------------------------------------------------------------------------------

// For each destination component j: the source component that carries the same channel, or -1 (write the default:
// 0 for R, G, B; 1 for alpha and for a destination slot that carries nothing).
static void buildMap(const Layout &sl, const Layout &dl, int8_t map[4], bool one[4]) {
    for (int j = 0; j < dl.n; j++) {
        map[j] = -1;
        int c = dl.ch[j];
        one[j] = c == 3 || c < 0;
        if (c < 0) continue;
        for (int i = 0; i < sl.n; i++)
            if (sl.ch[i] == c) { map[j] = (int8_t)i; break; }
    }
}

template <int S>
static void shuffleRaw(ConstImage src, const Layout &sl, Image dst, const Layout &dl, int w, int h, int d, const int8_t *map, const bool *one) {
    uint8_t oneBytes[4][4] = {}, zero[4] = {};
    for (int j = 0; j < dl.n; j++)
        if (one[j]) writeOne(dl.comp, oneBytes[j]);
    const int sb = sl.bpp, db = dl.bpp, dn = dl.n;
    for (int z = 0; z < d; z++)
        for (int y = 0; y < h; y++) {
            const uint8_t *s = src.p + z * src.imageStride + y * src.rowStride;
            uint8_t *o = dst.p + z * dst.imageStride + y * dst.rowStride;
            for (int x = 0; x < w; x++, s += sb, o += db)
                for (int j = 0; j < dn; j++) memcpy(o + j * S, map[j] >= 0 ? s + map[j] * S : one[j] ? oneBytes[j] : zero, S);
        }
}

struct FloatArgs {
    ConstImage src;
    Image dst;
    const Layout *sl, *dl;
    int w, h, d;
    const int8_t *map;
    const bool *one;
    int depthRB;
    bool clampD;
};

// One instantiation per (source, destination) encoding, so the per-component switches fold away.
template <Comp S, Comp D>
static void floatPath(const FloatArgs &a) {
    constexpr int ss = S == Comp::U8 || S == Comp::S8 ? 1 : S == Comp::U16 || S == Comp::S16 || S == Comp::F16 ? 2 : 4;
    constexpr int ds = D == Comp::U8 || D == Comp::S8 ? 1 : D == Comp::U16 || D == Comp::S16 || D == Comp::F16 ? 2 : 4;
    const int sb = a.sl->bpp, db = a.dl->bpp, dn = a.dl->n;
    for (int z = 0; z < a.d; z++)
        for (int y = 0; y < a.h; y++) {
            const uint8_t *s = a.src.p + z * a.src.imageStride + y * a.src.rowStride;
            uint8_t *o = a.dst.p + z * a.dst.imageStride + y * a.dst.rowStride;
            for (int x = 0; x < a.w; x++, s += sb, o += db)
                for (int j = 0; j < dn; j++) {
                    float v = a.map[j] >= 0 ? decodeT(S, s + a.map[j] * ss) : a.one[j] ? 1.f : 0.f;
                    if (a.clampD) v = clamp01(v);
                    encodeT(D, v, o + j * ds, a.depthRB);
                }
        }
}

#define VSM_FP_ROW(S) {floatPath<S, Comp::U8>, floatPath<S, Comp::S8>, floatPath<S, Comp::U16>, floatPath<S, Comp::S16>, \
                       floatPath<S, Comp::U32>, floatPath<S, Comp::S32>, floatPath<S, Comp::F16>, floatPath<S, Comp::F32>}
static void (*const kFloatPaths[8][8])(const FloatArgs &) = {VSM_FP_ROW(Comp::U8), VSM_FP_ROW(Comp::S8), VSM_FP_ROW(Comp::U16), VSM_FP_ROW(Comp::S16),
                                                             VSM_FP_ROW(Comp::U32), VSM_FP_ROW(Comp::S32), VSM_FP_ROW(Comp::F16), VSM_FP_ROW(Comp::F32)};
#undef VSM_FP_ROW

// integer data. Each component is converted by value and saturated to the destination type's range, in uploads
// and readbacks alike (Apple's GL, measured: UINT 300 into RGBA8UI reads 255, INT -5
// into RGBA8UI 0, RGBA32UI 0xFFFFFFF0 read as INT 2147483647). A missing alpha is the integer 1, other missing
// channels 0.
static inline int64_t readInt(Comp c, const uint8_t *p) {
    switch (c) {
    case Comp::U8: return p[0];
    case Comp::S8: return (int8_t)p[0];
    case Comp::U16: { uint16_t v; memcpy(&v, p, 2); return v; }
    case Comp::S16: { int16_t v; memcpy(&v, p, 2); return v; }
    case Comp::U32: { uint32_t v; memcpy(&v, p, 4); return v; }
    case Comp::S32: { int32_t v; memcpy(&v, p, 4); return v; }
    default: return 0;
    }
}
static inline void writeInt(Comp c, int64_t v, uint8_t *p) {
    auto sat = [](int64_t x, int64_t lo, int64_t hi) { return x < lo ? lo : x > hi ? hi : x; };
    switch (c) {
    case Comp::U8: p[0] = (uint8_t)sat(v, 0, 255); break;
    case Comp::S8: p[0] = (uint8_t)(int8_t)sat(v, -128, 127); break;
    case Comp::U16: { uint16_t o = (uint16_t)sat(v, 0, 65535); memcpy(p, &o, 2); break; }
    case Comp::S16: { int16_t o = (int16_t)sat(v, -32768, 32767); memcpy(p, &o, 2); break; }
    case Comp::U32: { uint32_t o = (uint32_t)sat(v, 0, 4294967295ll); memcpy(p, &o, 4); break; }
    case Comp::S32: { int32_t o = (int32_t)sat(v, -2147483648ll, 2147483647ll); memcpy(p, &o, 4); break; }
    default: break;
    }
}
static void convertIntegers(ConstImage src, const Layout &sl, Image dst, const Layout &dl, int w, int h, int d, const int8_t *map, const bool *one) {
    const int ss = compSize(sl.comp), ds = compSize(dl.comp);
    for (int z = 0; z < d; z++)
        for (int y = 0; y < h; y++) {
            const uint8_t *s = src.p + z * src.imageStride + y * src.rowStride;
            uint8_t *o = dst.p + z * dst.imageStride + y * dst.rowStride;
            for (int x = 0; x < w; x++, s += sl.bpp, o += dl.bpp)
                for (int j = 0; j < dl.n; j++) writeInt(dl.comp, map[j] >= 0 ? readInt(sl.comp, s + map[j] * ss) : one[j] ? 1 : 0, o + j * ds);
        }
}

// packed pixels, converted one pixel at a time through RGBA doubles (measured rules, probe
// measured):
// - a normalised value narrowed from a wider normalised one keeps its top bits: RGBA8 200 packs into 5 bits as
//   200 >> 3 = 25, not round(200 * 31 / 255) = 24, and a 10-bit 307 reads as the byte 76, in uploads and readbacks
//   alike (the rule M2 already follows for 16- and 32-bit data); widened, or from a float, it rounds (200 -> 802 of
//   1023; 0.890625 -> 13 of 15); a normalised field reads back as f / (2^bits - 1);
// - 11- and 10-bit floats truncate the mantissa, flush denormals and negatives to 0, and become infinity at 2^16 and
//   above (70000 -> inf, 65000 -> 64512 in the 10-bit field);
// - RGB9_E5 follows EXT_texture_shared_exponent's rounding (200 / 255 -> 402 / 512; 70000 -> 65408).
static double ufloatDecode(uint32_t v, int mbits) {
    const uint32_t e = v >> mbits, m = v & ((1u << mbits) - 1);
    if (e == 0) return ldexp((double)m, -14 - mbits);
    if (e == 31) return m ? NAN : INFINITY;
    return ldexp(1.0 + (double)m / (double)(1u << mbits), (int)e - 15);
}
static uint32_t ufloatEncode(float f, int mbits) {
    if (f != f) return (31u << mbits) | 1u;
    if (!(f > 0)) return 0;
    uint32_t x;
    memcpy(&x, &f, 4);
    const int e = (int)((x >> 23) & 0xFF) - 127;
    if (e < -14) return 0;
    if (e > 15) return 31u << mbits;
    return ((uint32_t)(e + 15) << mbits) | ((x >> (23 - mbits)) & ((1u << mbits) - 1));
}
static uint32_t rgb9e5Encode(const double c[3]) {
    const double maxv = 511.0 / 512.0 * 65536.0;
    double rc[3];
    for (int i = 0; i < 3; i++) rc[i] = c[i] != c[i] ? 0 : c[i] < 0 ? 0 : c[i] > maxv ? maxv : c[i];
    const double m = fmax(rc[0], fmax(rc[1], rc[2]));
    int fl = -16;
    if (m > 0) { int ex; frexp(m, &ex); fl = ex - 1; } // floor(log2(m))
    int e = (fl < -16 ? -16 : fl) + 1 + 15;
    double maxm = floor(m / ldexp(1.0, e - 15 - 9) + 0.5);
    if (maxm >= 512) e++;
    uint32_t out = (uint32_t)e << 27;
    for (int i = 0; i < 3; i++) out |= ((uint32_t)floor(rc[i] / ldexp(1.0, e - 15 - 9) + 0.5) & 0x1FF) << (9 * i);
    return out;
}
static inline uint32_t loadWord(const uint8_t *p, int bytes) {
    if (bytes == 1) return p[0];
    if (bytes == 2) { uint16_t v; memcpy(&v, p, 2); return v; }
    uint32_t v; memcpy(&v, p, 4); return v;
}
static inline void storeWord(uint8_t *p, int bytes, uint32_t v) {
    if (bytes == 1) p[0] = (uint8_t)v;
    else if (bytes == 2) { uint16_t o = (uint16_t)v; memcpy(p, &o, 2); }
    else memcpy(p, &v, 4);
}
static void fieldShifts(const PackedDesc &pd, int shift[4]) {
    int total = pd.bytes * 8, at = 0;
    for (int k = 0; k < pd.n; k++) {
        shift[k] = pd.rev ? at : total - at - pd.size[k];
        at += pd.size[k];
    }
}
// One pixel to RGBA (missing: 0, 0, 0, 1). Integer layouts give integer values. bits[c]: the width of channel c when
// it came from an unsigned normalised integer (its value is then exactly raw / (2^bits - 1)), else 0.
static int unormBits(Comp c) { return c == Comp::U8 ? 8 : c == Comp::U16 ? 16 : c == Comp::U32 ? 32 : 0; }
static void unpackPixel(const Layout &l, const uint8_t *p, double o[4], uint8_t bits[4]) {
    o[0] = o[1] = o[2] = 0;
    o[3] = 1;
    bits[0] = bits[1] = bits[2] = bits[3] = 0;
    if (!l.packed) {
        const int cs = compSize(l.comp);
        for (int i = 0; i < l.n; i++) {
            if (l.ch[i] < 0) continue;
            if (l.integer) { o[l.ch[i]] = (double)readInt(l.comp, p + i * cs); continue; }
            const int b = unormBits(l.comp);
            if (b) {
                uint32_t raw = 0;
                memcpy(&raw, p + i * cs, (size_t)cs);
                o[l.ch[i]] = (double)raw / (double)(b == 32 ? 4294967295.0 : (double)((1u << b) - 1));
                bits[l.ch[i]] = (uint8_t)b;
            } else o[l.ch[i]] = (double)decodeT(l.comp, p + i * cs);
        }
        return;
    }
    const PackedDesc &pd = kPacked[l.packed];
    const uint32_t v = loadWord(p, pd.bytes);
    // 24-bit depth to float as Apple's GL computes it, in float (probe dsdata.out: 1 -> 5.96046519e-08, the float
    // product with 1.0f / 16777215.0f; read back to 24 bits by truncation that gives 0xCFFFF4 for 0xCFFFF3, as Apple's)
    if (l.packed == PK_D24S8) { o[0] = (double)((float)(v >> 8) * (1.0f / 16777215.0f)); return; }
    if (l.packed == PK_D32FS8) { float f; memcpy(&f, p, 4); o[0] = f; return; }
    if (l.packed == PK_E5999R) {
        const int e = (int)(v >> 27);
        for (int i = 0; i < 3; i++) o[l.ch[i]] = ldexp((double)((v >> (9 * i)) & 0x1FF), e - 15 - 9);
        return;
    }
    int shift[4];
    fieldShifts(pd, shift);
    for (int k = 0; k < pd.n; k++) {
        const uint32_t mask = (1u << pd.size[k]) - 1, f = (v >> shift[k]) & mask;
        double x = l.packed == PK_F11F11F10R ? ufloatDecode(f, pd.size[k] - 5) : l.integer ? (double)f : (double)f / (double)mask;
        if (l.ch[k] >= 0) {
            o[l.ch[k]] = x;
            if (l.packed != PK_F11F11F10R && !l.integer) bits[l.ch[k]] = pd.size[k];
        }
    }
}
// A normalised channel into a `b`-bit unsigned normalised field (see the rules above).
static inline uint32_t unormField(double v, int srcBits, int b) {
    const double mask = b == 32 ? 4294967295.0 : (double)((1u << b) - 1);
    if (srcBits > b) {
        const double smask = srcBits == 32 ? 4294967295.0 : (double)((1u << srcBits) - 1);
        return (uint32_t)((uint64_t)llround(v * smask) >> (srcBits - b));
    }
    return (uint32_t)(fmin(fmax(v, 0.0), 1.0) * mask + 0.5);
}
static void packPixel(const Layout &l, const double c[4], const uint8_t bits[4], uint8_t *p) {
    if (!l.packed) {
        const int cs = compSize(l.comp), b = unormBits(l.comp);
        for (int i = 0; i < l.n; i++) {
            const int ch = l.ch[i];
            const double v = ch >= 0 ? c[ch] : 1.0;
            if (l.integer) writeInt(l.comp, (int64_t)v, p + i * cs);
            else if (l.depth && l.clampDepth) encodeT(l.comp, (float)fmin(fmax(v, 0.0), 1.0), p + i * cs, 0);
            else if (b && ch >= 0 && bits[ch] > b) { uint32_t f = unormField(v, bits[ch], b); memcpy(p + i * cs, &f, (size_t)cs); }
            else encodeT(l.comp, (float)v, p + i * cs, 0);
        }
        return;
    }
    const PackedDesc &pd = kPacked[l.packed];
    if (l.packed == PK_E5999R) {
        double rgb[3] = {c[l.ch[0]], c[l.ch[1]], c[l.ch[2]]};
        storeWord(p, 4, rgb9e5Encode(rgb));
        return;
    }
    int shift[4];
    fieldShifts(pd, shift);
    uint32_t v = 0;
    for (int k = 0; k < pd.n; k++) {
        const uint32_t mask = (1u << pd.size[k]) - 1;
        const int ch = l.ch[k];
        const double x = ch >= 0 ? c[ch] : (l.integer ? (double)mask : 1.0); // a field that carries nothing: one
        uint32_t f;
        if (l.packed == PK_F11F11F10R) f = ufloatEncode((float)x, pd.size[k] - 5);
        else if (l.integer) f = x <= 0 ? 0 : x >= (double)mask ? mask : (uint32_t)x;
        else f = unormField(x, ch >= 0 ? bits[ch] : 0, pd.size[k]);
        v |= (f & mask) << shift[k];
    }
    storeWord(p, pd.bytes, v);
}
static void convertPacked(ConstImage src, const Layout &sl, Image dst, const Layout &dl, int w, int h, int d) {
    for (int z = 0; z < d; z++)
        for (int y = 0; y < h; y++) {
            const uint8_t *s = src.p + z * src.imageStride + y * src.rowStride;
            uint8_t *o = dst.p + z * dst.imageStride + y * dst.rowStride;
            for (int x = 0; x < w; x++, s += sl.bpp, o += dl.bpp) {
                double c[4];
                uint8_t bits[4];
                unpackPixel(sl, s, c, bits);
                packPixel(dl, c, bits, o);
            }
        }
}

void splitDepthStencil(ConstImage src, const Layout &sl, int w, int h, int d, float *depth, uint8_t *stencil) {
    for (int z = 0; z < d; z++)
        for (int y = 0; y < h; y++) {
            const uint8_t *s = src.p + z * src.imageStride + y * src.rowStride;
            float *dp = depth + ((size_t)z * h + y) * w;
            uint8_t *sp = stencil + ((size_t)z * h + y) * w;
            if (sl.packed == PK_D24S8 || sl.packed == PK_D32FS8) {
                for (int x = 0; x < w; x++, s += sl.bpp) {
                    double c[4];
                    uint8_t bits[4];
                    unpackPixel(sl, s, c, bits);
                    dp[x] = (float)fmin(fmax(c[0], 0.0), 1.0);
                    uint32_t word = loadWord(s + (sl.packed == PK_D32FS8 ? 4 : 0), 4);
                    sp[x] = (uint8_t)(word & 0xFF);
                }
            } else {
                Layout dl;
                dl.n = 1; dl.ch[0] = 0; dl.comp = Comp::F32; dl.bpp = 4; dl.depth = true; dl.clampDepth = true;
                convert(ConstImage{s, src.rowStride, src.imageStride}, sl, Image{(uint8_t *)dp, (size_t)w * 4, (size_t)w * 4 * h}, dl, w, 1, 1);
                memset(sp, 0, (size_t)w);
            }
        }
}
void joinDepthStencil(const float *depth, const uint8_t *stencil, int w, int h, int d, Image dst, const Layout &dl) {
    for (int z = 0; z < d; z++)
        for (int y = 0; y < h; y++) {
            uint8_t *o = dst.p + z * dst.imageStride + y * dst.rowStride;
            const float *dp = depth + ((size_t)z * h + y) * w;
            const uint8_t *sp = stencil + ((size_t)z * h + y) * w;
            for (int x = 0; x < w; x++, o += dl.bpp) {
                const float f = fminf(fmaxf(dp[x], 0.f), 1.f);
                if (dl.packed == PK_D24S8) storeWord(o, 4, ((uint32_t)((double)f * 16777215.0) << 8) | sp[x]);
                else { memcpy(o, &f, 4); storeWord(o + 4, 4, sp[x]); }
            }
        }
}

int packedKindOf(GLenum type) { return (int)packedKind(type); }
int packedKindOfFormat(MTLPixelFormat f) {
    switch (f) {
    case MTLPixelFormatB5G6R5Unorm: return PK_565;
    case MTLPixelFormatABGR4Unorm: return PK_4444;
    case MTLPixelFormatA1BGR5Unorm: return PK_5551;
    case MTLPixelFormatRGB10A2Unorm: case MTLPixelFormatRGB10A2Uint: return PK_2101010R;
    case MTLPixelFormatRG11B10Float: return PK_F11F11F10R;
    case MTLPixelFormatRGB9E5Float: return PK_E5999R;
    default: return 0;
    }
}
int packedBytes(int kind) { return kind > 0 && kind <= PK_E5999R ? kPacked[kind].bytes : 0; }
int packedFields(int kind) { return kind > 0 && kind <= PK_E5999R ? kPacked[kind].n : 0; }
void packFields(int kind, bool integer, const double f[4], const uint8_t srcBits[4], uint8_t *out) {
    Layout l = packedLayout((Packed)kind, 0, 1, 2, 3);
    l.integer = integer;
    packPixel(l, f, srcBits, out);
}
void unpackFields(int kind, bool integer, const uint8_t *p, double f[4], uint8_t bits[4]) {
    Layout l = packedLayout((Packed)kind, 0, 1, 2, 3);
    l.integer = integer;
    unpackPixel(l, p, f, bits);
}

void convert(ConstImage src, const Layout &sl, Image dst, const Layout &dl, int w, int h, int d) {
    if (w <= 0 || h <= 0 || d <= 0) return;
    if (sameLayout(sl, dl)) {
        size_t rb = (size_t)w * sl.bpp;
        for (int z = 0; z < d; z++)
            for (int y = 0; y < h; y++) memcpy(dst.p + z * dst.imageStride + y * dst.rowStride, src.p + z * src.imageStride + y * src.rowStride, rb);
        return;
    }
    if (sl.packed || dl.packed) {
        convertPacked(src, sl, dst, dl, w, h, d);
        return;
    }
    int8_t map[4];
    bool one[4];
    buildMap(sl, dl, map, one);
    if (sl.integer || dl.integer) { // integers by value (callers refuse an integer / non-integer mix)
        convertIntegers(src, sl, dst, dl, w, h, d, map, one);
        return;
    }
    bool rawOk = sl.comp == dl.comp && !(dl.depth && dl.clampDepth);
    if (rawOk) {
        // Fast forms of the two conversions the game does on every texture: BGRA <-> RGBA and RGB -> RGBA bytes.
        if (sl.comp == Comp::U8 && sl.n == 4 && dl.n == 4 && map[0] == 2 && map[1] == 1 && map[2] == 0 && (map[3] == 3 || (map[3] < 0 && one[3]))) {
            const uint32_t orA = map[3] < 0 ? 0xFF000000u : 0;
            for (int z = 0; z < d; z++)
                for (int y = 0; y < h; y++) {
                    const uint8_t *__restrict s = src.p + z * src.imageStride + y * src.rowStride;
                    uint8_t *__restrict o = dst.p + z * dst.imageStride + y * dst.rowStride;
                    for (int x = 0; x < w; x++) {
                        uint32_t v;
                        memcpy(&v, s + 4 * x, 4);
                        v = (v & 0xFF00FF00u) | ((v >> 16) & 0xFFu) | ((v & 0xFFu) << 16) | orA;
                        memcpy(o + 4 * x, &v, 4);
                    }
                }
            return;
        }
        if (sl.comp == Comp::U8 && sl.n == 3 && dl.n == 4 && map[0] == 0 && map[1] == 1 && map[2] == 2 && map[3] < 0) {
            for (int z = 0; z < d; z++)
                for (int y = 0; y < h; y++) {
                    const uint8_t *s = src.p + z * src.imageStride + y * src.rowStride;
                    uint8_t *o = dst.p + z * dst.imageStride + y * dst.rowStride;
                    for (int x = 0; x < w; x++, s += 3, o += 4) { o[0] = s[0]; o[1] = s[1]; o[2] = s[2]; o[3] = 0xFF; }
                }
            return;
        }
        switch (compSize(sl.comp)) {
        case 1: shuffleRaw<1>(src, sl, dst, dl, w, h, d, map, one); return;
        case 2: shuffleRaw<2>(src, sl, dst, dl, w, h, d, map, one); return;
        default: shuffleRaw<4>(src, sl, dst, dl, w, h, d, map, one); return;
        }
    }
    // Unsigned integers to narrower unsigned integers: Apple's GL keeps the top bits (measured: U16 -> U8 is c >> 8,
    // U32 -> U8 c >> 24, U32 -> U16 c >> 16), in uploads and readbacks alike.
    const int ss = compSize(sl.comp), ds = compSize(dl.comp);
    const bool narrow = (sl.comp == Comp::U16 && dl.comp == Comp::U8) || (sl.comp == Comp::U32 && (dl.comp == Comp::U8 || dl.comp == Comp::U16));
    // Apple rounds through float when expanding non-RGB data into a three-channel format (measured)
    const bool intoAlphaIsOne = dl.n == 4 && dl.ch[3] < 0 && sl.n != 3;
    if (narrow && !sl.depth && !intoAlphaIsOne) {
        const int shift = 8 * (ss - ds);
        for (int z = 0; z < d; z++)
            for (int y = 0; y < h; y++) {
                const uint8_t *s = src.p + z * src.imageStride + y * src.rowStride;
                uint8_t *o = dst.p + z * dst.imageStride + y * dst.rowStride;
                for (int x = 0; x < w; x++, s += sl.bpp, o += dl.bpp)
                    for (int j = 0; j < dl.n; j++) {
                        uint32_t v;
                        if (map[j] >= 0) {
                            uint32_t raw = 0;
                            memcpy(&raw, s + map[j] * ss, (size_t)ss);
                            v = raw >> shift;
                        } else v = one[j] ? 0xFFFFFFFFu : 0;
                        memcpy(o + j * ds, &v, (size_t)ds);
                    }
            }
        return;
    }
    // Through float. The cloud map's RGBA / SHORT -> RGBA16 upload takes this path (one conversion per component).
    FloatArgs fa{src, dst, &sl, &dl, w, h, d, map, one,
                 sl.depth && dl.depth && !dl.clampDepth ? (sl.fixedDepth ? 1 : 2) : 0, // a depth texture read back
                 dl.depth && dl.clampDepth};
    // NaN: becomes the upper bound (1), which is what Apple's GL does for every NaN in the exhaustive half-float
    // tests and for a single-NaN float image; in mixed images Apple's results depend on the position.
    kFloatPaths[(int)sl.comp][(int)dl.comp](fa);
}

ClientAddressing clientAddressing(const PixelStore &ps, const Layout &l, int w, int h, int d, bool threeD) {
    ClientAddressing a{};
    size_t k = ps.rowLength > 0 ? (size_t)ps.rowLength : (size_t)w;
    size_t al = ps.alignment > 0 ? (size_t)ps.alignment : 1;
    a.rowStride = (k * l.bpp + al - 1) / al * al;
    size_t ih = (threeD && ps.imageHeight > 0) ? (size_t)ps.imageHeight : (size_t)h;
    a.imageStride = a.rowStride * ih;
    a.offset = (size_t)ps.skipRows * a.rowStride + (size_t)ps.skipPixels * l.bpp + (threeD ? (size_t)ps.skipImages * a.imageStride : 0);
    a.bytes = (w > 0 && h > 0 && d > 0) ? a.offset + (size_t)(d - 1) * a.imageStride + (size_t)(h - 1) * a.rowStride + (size_t)w * l.bpp : 0;
    return a;
}

} // namespace m2
} // namespace vsm
