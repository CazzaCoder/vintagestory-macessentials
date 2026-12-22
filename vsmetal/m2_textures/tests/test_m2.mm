// M2 unit tests: textures and samplers through the GL entry points and the m2:: interface, on the real Metal device,
// offscreen. Run with Metal API validation on (the test turns it on itself if the environment does not).
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <chrono>
#include <vector>

#include "m2_textures/m2.h"
#include "vsm_entrypoints.h"
#include "vsmetal.h"

using namespace vsm;
using namespace vsm::m2;

static int failures = 0, checks = 0;
#define CHECK(c)                                                                                                      \
    do {                                                                                                              \
        checks++;                                                                                                     \
        if (!(c)) {                                                                                                   \
            fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #c);                                             \
            failures++;                                                                                               \
        }                                                                                                             \
    } while (0)
#define CHECKF(c, ...)                                                                                                \
    do {                                                                                                              \
        checks++;                                                                                                     \
        if (!(c)) {                                                                                                   \
            fprintf(stderr, "FAIL %s:%d: %s: ", __FILE__, __LINE__, #c);                                             \
            fprintf(stderr, __VA_ARGS__);                                                                             \
            fprintf(stderr, "\n");                                                                                    \
            failures++;                                                                                               \
        }                                                                                                             \
    } while (0)

static uint32_t sSeed = 12345;
static uint8_t rnd8() { sSeed = sSeed * 1664525u + 1013904223u; return (uint8_t)(sSeed >> 24); }
static void fillRandom(std::vector<uint8_t> &v) { for (auto &b : v) b = rnd8(); }

static GLuint newTex(GLenum target) {
    GLuint n;
    gl::GenTextures(1, &n);
    gl::BindTexture(target, n);
    return n;
}
static Texture *T(GLuint n) { return g.textures.get(n); }
static GLenum err() { return gl::GetError(); }
static void finishGPU() {
    m3::endPass(m3::EndReason::Other);
    cmd::commit(cmd::Wait::UntilCompleted);
}
static void resetUnpack() {
    gl::PixelStorei(GL_UNPACK_ALIGNMENT, 4);
    gl::PixelStorei(GL_UNPACK_ROW_LENGTH, 0);
    gl::PixelStorei(GL_UNPACK_SKIP_ROWS, 0);
    gl::PixelStorei(GL_UNPACK_SKIP_PIXELS, 0);
    gl::PixelStorei(GL_PACK_ALIGNMENT, 4);
    gl::PixelStorei(GL_PACK_ROW_LENGTH, 0);
}
static size_t alignUp(size_t v, size_t a) { return (v + a - 1) / a * a; }

// Reads the raw storage bytes of (level, slice) of a shared texture.
static std::vector<uint8_t> storageBytes(Texture *t, int level, int slice, int bpp) {
    int w = levelDim(t->width, level), h = levelDim(t->height, level);
    std::vector<uint8_t> v((size_t)w * h * bpp);
    finishGPU();
    [t->mtl getBytes:v.data() bytesPerRow:(NSUInteger)(w * bpp) bytesPerImage:v.size() fromRegion:MTLRegionMake2D(0, 0, (NSUInteger)w, (NSUInteger)h)
         mipmapLevel:(NSUInteger)level slice:(NSUInteger)slice];
    return v;
}

// ---------------------------------------------------------------------------------------------------------------------
// 1. every row: upload a pattern, read it back in the same (format, type): identical, with odd widths and every
//    unpack/pack alignment.
// ---------------------------------------------------------------------------------------------------------------------
struct RoundTrip { GLint internal; GLenum format, type; int bpp; MTLPixelFormat expect; bool alphaIsOne; };
static const RoundTrip kRoundTrips[] = {
    {GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, 4, MTLPixelFormatRGBA8Unorm, false},
    {GL_RGBA8, GL_BGRA, GL_UNSIGNED_BYTE, 4, MTLPixelFormatBGRA8Unorm, false},
    {GL_RGBA, GL_RGBA, GL_UNSIGNED_BYTE, 4, MTLPixelFormatRGBA8Unorm, false},
    {GL_RGBA, GL_BGRA, GL_UNSIGNED_BYTE, 4, MTLPixelFormatBGRA8Unorm, false},
    {GL_RGBA8, GL_BGRA, GL_UNSIGNED_INT_8_8_8_8_REV, 4, MTLPixelFormatBGRA8Unorm, false},
    {GL_RGBA8, GL_RGBA, GL_UNSIGNED_INT_8_8_8_8, 4, MTLPixelFormatRGBA8Unorm, false},
    {GL_RGB8, GL_RGB, GL_UNSIGNED_BYTE, 3, MTLPixelFormatRGBA8Unorm, true},
    {GL_RGB, GL_RGB, GL_UNSIGNED_BYTE, 3, MTLPixelFormatRGBA8Unorm, true},
    {GL_RGB8, GL_BGR, GL_UNSIGNED_BYTE, 3, MTLPixelFormatRGBA8Unorm, true},
    {GL_RG8, GL_RG, GL_UNSIGNED_BYTE, 2, MTLPixelFormatRG8Unorm, false},
    {GL_R8, GL_RED, GL_UNSIGNED_BYTE, 1, MTLPixelFormatR8Unorm, false},
    {GL_RED, GL_RED, GL_UNSIGNED_BYTE, 1, MTLPixelFormatR8Unorm, false},
    {GL_RGBA16, GL_RGBA, GL_UNSIGNED_SHORT, 8, MTLPixelFormatRGBA16Unorm, false},
    {GL_RGBA, GL_RGBA, GL_UNSIGNED_SHORT, 8, MTLPixelFormatRGBA16Unorm, false},
    {GL_RGB16, GL_RGB, GL_UNSIGNED_SHORT, 6, MTLPixelFormatRGBA16Unorm, true},
    {GL_RG16, GL_RG, GL_UNSIGNED_SHORT, 4, MTLPixelFormatRG16Unorm, false},
    {GL_R16, GL_RED, GL_UNSIGNED_SHORT, 2, MTLPixelFormatR16Unorm, false},
    {GL_RGBA16F, GL_RGBA, GL_HALF_FLOAT, 8, MTLPixelFormatRGBA16Float, false},
    {GL_RGBA, GL_RGBA, GL_HALF_FLOAT, 8, MTLPixelFormatRGBA16Float, false},
    {GL_RGB16F, GL_RGB, GL_HALF_FLOAT, 6, MTLPixelFormatRGBA16Float, true},
    {GL_RG16F, GL_RG, GL_HALF_FLOAT, 4, MTLPixelFormatRG16Float, false},
    {GL_R16F, GL_RED, GL_HALF_FLOAT, 2, MTLPixelFormatR16Float, false},
    {GL_RGBA32F, GL_RGBA, GL_FLOAT, 16, MTLPixelFormatRGBA32Float, false},
    {GL_RGBA, GL_RGBA, GL_FLOAT, 16, MTLPixelFormatRGBA32Float, false},
    {GL_RGB32F, GL_RGB, GL_FLOAT, 12, MTLPixelFormatRGBA32Float, true},
    {GL_RGB, GL_RGB, GL_FLOAT, 12, MTLPixelFormatRGBA32Float, true},
    {GL_RGBA32F, GL_BGRA, GL_FLOAT, 16, MTLPixelFormatRGBA32Float, false},
    {GL_RG32F, GL_RG, GL_FLOAT, 8, MTLPixelFormatRG32Float, false},
    {GL_R32F, GL_RED, GL_FLOAT, 4, MTLPixelFormatR32Float, false},
    {GL_RGBA8_SNORM, GL_RGBA, GL_BYTE, 4, MTLPixelFormatRGBA8Snorm, false},
    {GL_RGB8_SNORM, GL_RGB, GL_BYTE, 3, MTLPixelFormatRGBA8Snorm, true},
    {GL_RG8_SNORM, GL_RG, GL_BYTE, 2, MTLPixelFormatRG8Snorm, false},
    {GL_R8_SNORM, GL_RED, GL_BYTE, 1, MTLPixelFormatR8Snorm, false},
    {GL_RGBA16_SNORM, GL_RGBA, GL_SHORT, 8, MTLPixelFormatRGBA16Snorm, false},
    {GL_R16_SNORM, GL_RED, GL_SHORT, 2, MTLPixelFormatR16Snorm, false},
};

static void testRoundTrips() {
    int cases = 0;
    for (const RoundTrip &rt : kRoundTrips)
        for (int w : {1, 3, 5, 7, 16})
            for (int al : {1, 2, 4, 8}) {
                const int h = 3;
                resetUnpack();
                gl::PixelStorei(GL_UNPACK_ALIGNMENT, al);
                gl::PixelStorei(GL_PACK_ALIGNMENT, al);
                size_t stride = alignUp((size_t)w * rt.bpp, (size_t)al);
                std::vector<uint8_t> src(stride * h);
                fillRandom(src);
                GLuint n = newTex(GL_TEXTURE_2D);
                gl::TexImage2D(GL_TEXTURE_2D, 0, rt.internal, w, h, 0, rt.format, rt.type, src.data());
                GLenum e = err();
                CHECKF(e == GL_NO_ERROR, "upload 0x%04X/0x%04X/0x%04X err 0x%04X", rt.internal, rt.format, rt.type, e);
                Texture *t = T(n);
                CHECKF(t->mtlFormat == rt.expect, "0x%04X/0x%04X: storage %d, expected %d", rt.internal, rt.format, (int)t->mtlFormat, (int)rt.expect);
                CHECK(t->alphaIsOne == rt.alphaIsOne);
                std::vector<uint8_t> back(stride * h, 0xCD);
                gl::GetTexImage(GL_TEXTURE_2D, 0, rt.format, rt.type, back.data());
                CHECK(err() == GL_NO_ERROR);
                bool same = true;
                for (int y = 0; y < h; y++)
                    if (memcmp(&src[y * stride], &back[y * stride], (size_t)w * rt.bpp)) same = false;
                CHECKF(same, "round trip 0x%04X/0x%04X/0x%04X w=%d align=%d", rt.internal, rt.format, rt.type, w, al);
                gl::DeleteTextures(1, &n);
                cases++;
            }
    resetUnpack();
    printf("  round trips: %d cases\n", cases);
}

// The storage itself holds what the format table says (getBytes on t->mtl).
static void testStorageBytes() {
    std::vector<uint8_t> src(4 * 4 * 4);
    fillRandom(src);
    GLuint n = newTex(GL_TEXTURE_2D);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 4, 4, 0, GL_BGRA, GL_UNSIGNED_BYTE, src.data());
    CHECK(T(n)->mtlFormat == MTLPixelFormatBGRA8Unorm);
    CHECK(storageBytes(T(n), 0, 0, 4) == src); // BGRA uploads are plain copies into BGRA8Unorm
    // RGB bytes -> RGBA8Unorm with alpha written as 255 (never relied on)
    uint8_t rgb[12] = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12};
    gl::PixelStorei(GL_UNPACK_ALIGNMENT, 1);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGB8, 4, 1, 0, GL_RGB, GL_UNSIGNED_BYTE, rgb);
    auto s = storageBytes(T(n), 0, 0, 4);
    uint8_t want[16] = {1, 2, 3, 255, 4, 5, 6, 255, 7, 8, 9, 255, 10, 11, 12, 255};
    CHECK(memcmp(s.data(), want, 16) == 0);
    // RGB float -> RGBA32F, alpha 1 (SSAO noise)
    float f3[6] = {0.5f, -2.f, 3.f, 1e-3f, 7.f, -0.f};
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA32F, 2, 1, 0, GL_RGB, GL_FLOAT, f3);
    CHECK(T(n)->mtlFormat == MTLPixelFormatRGBA32Float && !T(n)->alphaIsOne);
    auto s2 = storageBytes(T(n), 0, 0, 16);
    float want2[8] = {0.5f, -2.f, 3.f, 1.f, 1e-3f, 7.f, -0.f, 1.f};
    CHECK(memcmp(s2.data(), want2, 32) == 0);
    gl::DeleteTextures(1, &n);
    resetUnpack();
}

// ---------------------------------------------------------------------------------------------------------------------
// 2. conversions, against values measured on Apple's GL
// ---------------------------------------------------------------------------------------------------------------------
static void testConversions() {
    GLuint n = newTex(GL_TEXTURE_2D);
    // RGBA / SHORT -> RGBA16 (the cloud map), Apple GL values
    int16_t s[16] = {-32768, -32767, -1, 0, 1, 2, 3, 100, 16383, 16384, 32766, 32767, -100, 5, 16336, 9};
    uint16_t want[16] = {0, 0, 0, 0, 2, 4, 6, 200, 32767, 32769, 65533, 65535, 0, 10, 32672, 18};
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA16, 4, 1, 0, GL_RGBA, GL_SHORT, s);
    CHECK(T(n)->mtlFormat == MTLPixelFormatRGBA16Unorm);
    uint16_t o[16];
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_UNSIGNED_SHORT, o);
    for (int i = 0; i < 16; i++) CHECKF(o[i] == want[i], "short %d -> %u, Apple GL %u", s[i], o[i], want[i]);
    // and through a sub-upload at an offset
    int16_t s2[4] = {16336, 1, -5, 32767};
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 2, 0, 1, 1, GL_RGBA, GL_SHORT, s2);
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_UNSIGNED_SHORT, o);
    CHECK(o[8] == 32672 && o[9] == 2 && o[10] == 0 && o[11] == 65535);

    // float -> half truncates (Apple GL), overflow above 2^16 -> inf, NaN -> 0x7FFF
    struct { float f; uint16_t h; } fh[] = {{65520.f, 0x7BFF}, {65504.f, 0x7BFF}, {1e10f, 0x7C00}, {-1e10f, 0xFC00}, {INFINITY, 0x7C00},
                                            {NAN, 0x7FFF}, {6e-8f, 0x0001}, {3e-8f, 0x0000}, {-0.f, 0x8000}, {6.1e-5f, 0x03FF}, {6.09e-5f, 0x03FD}};
    for (auto &c : fh) CHECKF(floatToHalfApple(c.f) == c.h, "half(%g) = %04x, Apple GL %04x", c.f, floatToHalfApple(c.f), c.h);
    float f4[4] = {65520.f, 1e10f, 6e-8f, -0.f};
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA16F, 1, 1, 0, GL_RGBA, GL_FLOAT, f4);
    uint16_t h4[4];
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_HALF_FLOAT, h4);
    CHECK(h4[0] == 0x7BFF && h4[1] == 0x7C00 && h4[2] == 0x0001 && h4[3] == 0x8000);

    // unorm8 -> float readback is c * (1/255.f); float -> unorm8 clamps with NaN -> 1, rounds half up
    uint8_t u[4] = {1, 128, 254, 255};
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, u);
    float rf[4];
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_FLOAT, rf);
    for (int i = 0; i < 4; i++) CHECK(rf[i] == (float)u[i] * (1.f / 255.f));
    float ff[4] = {NAN, -1.f, 0.5f / 255.f, 2.f};
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 1, 1, 0, GL_RGBA, GL_FLOAT, ff);
    uint8_t ub[4];
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_UNSIGNED_BYTE, ub);
    CHECK(ub[0] == 255 && ub[1] == 0 && ub[2] == 1 && ub[3] == 255);

    // missing channels: RED into RGBA8 gives (r, 0, 0, 255); R8 read as RGBA gives the same; RGB8 read as BGRA: alpha 255
    uint8_t red[4] = {10, 20, 30, 40};
    gl::PixelStorei(GL_UNPACK_ALIGNMENT, 1);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 4, 1, 0, GL_RED, GL_UNSIGNED_BYTE, red);
    uint8_t o16[16];
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_UNSIGNED_BYTE, o16);
    uint8_t w1[16] = {10, 0, 0, 255, 20, 0, 0, 255, 30, 0, 0, 255, 40, 0, 0, 255};
    CHECK(memcmp(o16, w1, 16) == 0);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_R8, 4, 1, 0, GL_RED, GL_UNSIGNED_BYTE, red);
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_UNSIGNED_BYTE, o16);
    CHECK(memcmp(o16, w1, 16) == 0);
    uint8_t rgb[12] = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12};
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGB8, 4, 1, 0, GL_RGB, GL_UNSIGNED_BYTE, rgb);
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_BGRA, GL_UNSIGNED_BYTE, o16);
    uint8_t w2[16] = {3, 2, 1, 255, 6, 5, 4, 255, 9, 8, 7, 255, 12, 11, 10, 255};
    CHECK(memcmp(o16, w2, 16) == 0);
    // depth readbacks (Apple GL values, GL_DEPTH_COMPONENT32): UNSIGNED_SHORT 0.25 -> 16383, UNSIGNED_BYTE 0.25 -> 64,
    // UNSIGNED_INT 0.75 -> 0xBFFFFFBF and 132/255 -> 0x84848484 (UNSIGNED_INT of 0.25 is 0x3FFFFFFF on Apple: not matched)
    float dz[4] = {0.f, 0.25f, 0.5f, 1.f};
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT32, 4, 1, 0, GL_DEPTH_COMPONENT, GL_FLOAT, dz);
    CHECK(T(n)->mtlFormat == MTLPixelFormatDepth32Float && T(n)->isDepth);
    float df[4];
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT, GL_FLOAT, df);
    CHECK(memcmp(df, dz, 16) == 0);
    uint16_t dus[4];
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT, GL_UNSIGNED_SHORT, dus);
    CHECK(dus[0] == 0 && dus[1] == 16383 && dus[2] == 32767 && dus[3] == 65535);
    uint8_t dub[4];
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT, GL_UNSIGNED_BYTE, dub);
    CHECK(dub[0] == 0 && dub[1] == 64 && dub[2] == 128 && dub[3] == 255);
    float dz2[4] = {0.75f, 132 / 255.f, 1.f, 0.f};
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT32, 4, 1, 0, GL_DEPTH_COMPONENT, GL_FLOAT, dz2);
    uint32_t du[4];
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT, GL_UNSIGNED_INT, du);
    CHECK(du[0] == 0xBFFFFFBFu && du[1] == 0x84848484u && du[2] == 0xFFFFFFFFu && du[3] == 0);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT32F, 4, 1, 0, GL_DEPTH_COMPONENT, GL_FLOAT, dz);
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT, GL_UNSIGNED_SHORT, dus); // 32F rounds: 0.25 -> 0x4000
    CHECK(dus[1] == 0x4000 && dus[2] == 0x8000);
    CHECK(err() == GL_NO_ERROR);
    // depth uploads clamp, for 32F too (Apple GL)
    float dzo[2] = {-0.5f, 1.5f};
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT24, 2, 1, 0, GL_DEPTH_COMPONENT, GL_FLOAT, dzo);
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT, GL_FLOAT, df);
    CHECK(df[0] == 0.f && df[1] == 1.f);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT32F, 2, 1, 0, GL_DEPTH_COMPONENT, GL_FLOAT, dzo);
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT, GL_FLOAT, df);
    CHECK(df[0] == 0.f && df[1] == 1.f);
    gl::DeleteTextures(1, &n);
    resetUnpack();
    // fast paths agree with the generic per-component path
    {
        Layout bgra, rgba, rgb, rgbaA1;
        const char *why;
        clientLayout(GL_BGRA, GL_UNSIGNED_BYTE, &bgra, &why);
        clientLayout(GL_RGBA, GL_UNSIGNED_BYTE, &rgba, &why);
        clientLayout(GL_RGB, GL_UNSIGNED_BYTE, &rgb, &why);
        rgbaA1 = rgba;
        rgbaA1.ch[3] = -1;
        std::vector<uint8_t> a(4 * 37 * 5), b(a.size()), c(a.size());
        fillRandom(a);
        convert(ConstImage{a.data(), 37 * 4, 0}, bgra, Image{b.data(), 37 * 4, 0}, rgba, 37, 5, 1);
        for (size_t i = 0; i < a.size(); i += 4) CHECK(b[i] == a[i + 2] && b[i + 1] == a[i + 1] && b[i + 2] == a[i] && b[i + 3] == a[i + 3]);
        convert(ConstImage{a.data(), 37 * 4, 0}, bgra, Image{c.data(), 37 * 4, 0}, rgbaA1, 37, 5, 1);
        for (size_t i = 0; i < a.size(); i += 4) CHECK(c[i] == a[i + 2] && c[i + 3] == 255);
    }
}

// ---------------------------------------------------------------------------------------------------------------------
// 3. sub-uploads at offsets, unpack parameters, BGRA then RGBA into one texture, byte-order choice
// ---------------------------------------------------------------------------------------------------------------------
static void testSubUploads() {
    const int W = 9, H = 7;
    std::vector<uint8_t> model((size_t)W * H * 4);
    fillRandom(model);
    GLuint n = newTex(GL_TEXTURE_2D);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, W, H, 0, GL_BGRA, GL_UNSIGNED_BYTE, model.data()); // model is in BGRA order
    CHECK(T(n)->mtlFormat == MTLPixelFormatBGRA8Unorm);
    // BGRA sub-upload at (2, 3), 4 x 3
    std::vector<uint8_t> sub(4 * 3 * 4);
    fillRandom(sub);
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 2, 3, 4, 3, GL_BGRA, GL_UNSIGNED_BYTE, sub.data());
    for (int y = 0; y < 3; y++) memcpy(&model[((3 + y) * W + 2) * 4], &sub[y * 16], 16);
    // RGBA sub-upload at (6, 0), 3 x 2: converted into the BGRA storage
    uint8_t rgba[3 * 2 * 4];
    for (auto &b : rgba) b = rnd8();
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 6, 0, 3, 2, GL_RGBA, GL_UNSIGNED_BYTE, rgba);
    for (int y = 0; y < 2; y++)
        for (int x = 0; x < 3; x++) {
            uint8_t *m = &model[(y * W + 6 + x) * 4];
            const uint8_t *s = &rgba[(y * 3 + x) * 4];
            m[0] = s[2]; m[1] = s[1]; m[2] = s[0]; m[3] = s[3];
        }
    // unpack row length and skips: a 2 x 2 block out of a 5-pixel-wide client image, skipping 1 row and 2 pixels
    uint8_t big[5 * 4 * 4];
    for (auto &b : big) b = rnd8();
    gl::PixelStorei(GL_UNPACK_ROW_LENGTH, 5);
    gl::PixelStorei(GL_UNPACK_SKIP_ROWS, 1);
    gl::PixelStorei(GL_UNPACK_SKIP_PIXELS, 2);
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 0, 5, 2, 2, GL_BGRA, GL_UNSIGNED_BYTE, big);
    for (int y = 0; y < 2; y++) memcpy(&model[((5 + y) * W) * 4], &big[((1 + y) * 5 + 2) * 4], 8);
    resetUnpack();
    CHECK(err() == GL_NO_ERROR);
    std::vector<uint8_t> back(model.size());
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_BGRA, GL_UNSIGNED_BYTE, back.data());
    CHECK(back == model);
    // the same through an RGBA readback with pack row length 11 and alignment 8
    gl::PixelStorei(GL_PACK_ROW_LENGTH, 11);
    gl::PixelStorei(GL_PACK_ALIGNMENT, 8);
    std::vector<uint8_t> back2(11 * 4 * H + 64, 0xEE);
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_UNSIGNED_BYTE, back2.data());
    bool ok = true;
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) {
            const uint8_t *m = &model[(y * W + x) * 4], *b = &back2[(size_t)y * 48 + x * 4];
            if (b[0] != m[2] || b[1] != m[1] || b[2] != m[0] || b[3] != m[3]) ok = false;
        }
    CHECK(ok);
    CHECK(back2[(size_t)0 * 48 + W * 4] == 0xEE); // padding untouched
    resetUnpack();

    // RGBA first, then BGRA sub-upload: RGBA8Unorm storage, converted
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 2, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, rgba);
    CHECK(T(n)->mtlFormat == MTLPixelFormatRGBA8Unorm);
    uint8_t bg[4] = {1, 2, 3, 4};
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 1, 0, 1, 1, GL_BGRA, GL_UNSIGNED_BYTE, bg);
    uint8_t o[8];
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_UNSIGNED_BYTE, o);
    CHECK(o[4] == 3 && o[5] == 2 && o[6] == 1 && o[7] == 4 && memcmp(o, rgba, 4) == 0);

    // byte order chosen by the first upload: no data, then BGRA -> BGRA8Unorm
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 4, 4, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    CHECK(T(n)->mtlFormat == MTLPixelFormatRGBA8Unorm);
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 1, 1, GL_BGRA, GL_UNSIGNED_BYTE, bg);
    CHECK(T(n)->mtlFormat == MTLPixelFormatBGRA8Unorm);
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 1, 0, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, bg);
    CHECK(T(n)->mtlFormat == MTLPixelFormatBGRA8Unorm);
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_BGRA, GL_UNSIGNED_BYTE, o); // first two pixels
    CHECK(o[0] == 1 && o[1] == 2 && o[2] == 3 && o[3] == 4 && o[4] == 3 && o[5] == 2 && o[6] == 1 && o[7] == 4);
    // ... but not once the texture was used (attached / sampled): it stays RGBA8Unorm
    gl::DeleteTextures(1, &n);
    n = newTex(GL_TEXTURE_2D);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 4, 4, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    CHECK(attachmentTarget(T(n), 0, 0).texture != nil);
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 1, 1, GL_BGRA, GL_UNSIGNED_BYTE, bg);
    CHECK(T(n)->mtlFormat == MTLPixelFormatRGBA8Unorm);
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_BGRA, GL_UNSIGNED_BYTE, o);
    CHECK(o[0] == 1 && o[1] == 2 && o[2] == 3 && o[3] == 4);
    CHECK(err() == GL_NO_ERROR);
    gl::DeleteTextures(1, &n);
}

// ---------------------------------------------------------------------------------------------------------------------
// 4. cube maps: faces land in the right slice
// ---------------------------------------------------------------------------------------------------------------------
static void testCube() {
    GLuint n = newTex(GL_TEXTURE_CUBE_MAP);
    gl::TexParameteri(GL_TEXTURE_CUBE_MAP, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    std::vector<uint8_t> faces[6];
    for (int f = 0; f < 6; f++) {
        faces[f].resize(4 * 4 * 4);
        fillRandom(faces[f]);
        CHECK(f == 0 || textureForSampling(T(n), SampleAs::Color) == nil); // not cube complete yet
        gl::TexImage2D(GL_TEXTURE_CUBE_MAP_POSITIVE_X + f, 0, GL_RGBA, 4, 4, 0, GL_BGRA, GL_UNSIGNED_BYTE, faces[f].data());
    }
    Texture *t = T(n);
    CHECK(t->mtl.textureType == MTLTextureTypeCube && t->depth == 6);
    for (int f = 0; f < 6; f++) CHECKF(storageBytes(t, 0, f, 4) == faces[f], "face %d", f);
    std::vector<uint8_t> back(64);
    gl::GetTexImage(GL_TEXTURE_CUBE_MAP_NEGATIVE_Y, 0, GL_BGRA, GL_UNSIGNED_BYTE, back.data());
    CHECK(back == faces[3]);
    CHECK(textureForSampling(t, SampleAs::Color) == t->mtl);
    CHECK(err() == GL_NO_ERROR);
    gl::TexImage2D(GL_TEXTURE_CUBE_MAP_POSITIVE_X, 0, GL_RGBA, 4, 2, 0, GL_BGRA, GL_UNSIGNED_BYTE, nullptr);
    CHECK(err() == GL_INVALID_VALUE); // faces must be square
    gl::DeleteTextures(1, &n);
}

// ---------------------------------------------------------------------------------------------------------------------
// 5. mipmaps
// ---------------------------------------------------------------------------------------------------------------------
static void testMipmaps() {
    const int W = 16, H = 8;
    std::vector<uint8_t> px((size_t)W * H * 4);
    fillRandom(px);
    GLuint n = newTex(GL_TEXTURE_2D);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, W, H, 0, GL_RGBA, GL_UNSIGNED_BYTE, px.data());
    Texture *t = T(n);
    CHECK(t->levels == 1);
    CHECK(textureForSampling(t, SampleAs::Color) == nil); // default min filter needs mipmaps: incomplete -> black
    gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    CHECK(textureForSampling(t, SampleAs::Color) == t->mtl);
    gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST_MIPMAP_LINEAR);
    gl::GenerateMipmap(GL_TEXTURE_2D);
    CHECK(err() == GL_NO_ERROR);
    CHECK(t->levels == 5 && t->mtl.mipmapLevelCount == 5);
    CHECK(textureForSampling(t, SampleAs::Color) == t->mtl);
    // level 1 is the 2x2 box filter of level 0
    std::vector<uint8_t> l1(8 * 4 * 4);
    gl::GetTexImage(GL_TEXTURE_2D, 1, GL_RGBA, GL_UNSIGNED_BYTE, l1.data());
    int maxDiff = 0;
    for (int y = 0; y < 4; y++)
        for (int x = 0; x < 8; x++)
            for (int c = 0; c < 4; c++) {
                int s = px[((2 * y) * W + 2 * x) * 4 + c] + px[((2 * y) * W + 2 * x + 1) * 4 + c] + px[((2 * y + 1) * W + 2 * x) * 4 + c] +
                        px[((2 * y + 1) * W + 2 * x + 1) * 4 + c];
                maxDiff = std::max(maxDiff, abs(l1[(y * 8 + x) * 4 + c] - (int)lround(s / 4.0)));
            }
    CHECKF(maxDiff <= 1, "level 1 differs from the box filter by %d", maxDiff);
    printf("  mip level 1 vs box filter: max difference %d\n", maxDiff);
    // GL_TEXTURE_MAX_LEVEL limits what is sampled: a view of levels 0..2
    gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAX_LEVEL, 2);
    id<MTLTexture> v = textureForSampling(t, SampleAs::Color);
    CHECK(v != nil && v != t->mtl && v.mipmapLevelCount == 3 && v.parentTexture == t->mtl);
    CHECK(textureForSampling(t, SampleAs::Color) == v); // cached
    gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_BASE_LEVEL, 1);
    id<MTLTexture> v2 = textureForSampling(t, SampleAs::Color);
    CHECK(v2 != nil && v2.mipmapLevelCount == 2 && v2.parentRelativeLevel == 1);
    gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_BASE_LEVEL, 0);
    gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAX_LEVEL, 1000);
    // an atlas insert followed by glGenerateMipmap (travelling): storage keeps its levels
    id<MTLTexture> before = t->mtl;
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 4, 4, 2, 2, GL_RGBA, GL_UNSIGNED_BYTE, px.data());
    gl::GenerateMipmap(GL_TEXTURE_2D);
    CHECK(t->mtl == before);
    // MAX_LEVEL 2 at generation (Apple GL, measured): levels 1..2 become defined, level 3 stays undefined, and a
    // level above MAX_LEVEL that was defined (4) is regenerated from the chain anyway.
    {
        GLuint m[2];
        gl::GenTextures(2, m);
        gl::BindTexture(GL_TEXTURE_2D, m[0]);
        gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, W, W, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
        gl::TexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, W, H, GL_RGBA, GL_UNSIGNED_BYTE, px.data());
        gl::TexSubImage2D(GL_TEXTURE_2D, 0, 0, H, W, H, GL_RGBA, GL_UNSIGNED_BYTE, px.data());
        gl::GenerateMipmap(GL_TEXTURE_2D); // reference: full chain
        uint8_t ref4[4];
        gl::GetTexImage(GL_TEXTURE_2D, 4, GL_RGBA, GL_UNSIGNED_BYTE, ref4);
        gl::BindTexture(GL_TEXTURE_2D, m[1]);
        gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, W, W, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
        gl::TexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, W, H, GL_RGBA, GL_UNSIGNED_BYTE, px.data());
        gl::TexSubImage2D(GL_TEXTURE_2D, 0, 0, H, W, H, GL_RGBA, GL_UNSIGNED_BYTE, px.data());
        uint8_t l4[4] = {9, 9, 9, 9};
        gl::TexImage2D(GL_TEXTURE_2D, 4, GL_RGBA, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, l4);
        gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAX_LEVEL, 2);
        gl::GenerateMipmap(GL_TEXTURE_2D);
        uint8_t o4[4] = {}, o3[16] = {1, 2, 3};
        gl::GetTexImage(GL_TEXTURE_2D, 4, GL_RGBA, GL_UNSIGNED_BYTE, o4);
        CHECK(memcmp(o4, ref4, 4) == 0 && memcmp(o4, l4, 4) != 0);
        gl::GetTexImage(GL_TEXTURE_2D, 3, GL_RGBA, GL_UNSIGNED_BYTE, o3); // undefined: nothing written
        CHECK(o3[0] == 1 && o3[1] == 2 && o3[2] == 3);
        gl::TexSubImage2D(GL_TEXTURE_2D, 3, 0, 0, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, l4);
        CHECK(err() == GL_INVALID_OPERATION); // as on Apple's GL
        gl::DeleteTextures(2, m);
    }
    CHECK(err() == GL_NO_ERROR);
    gl::DeleteTextures(1, &n);

    // the vsimgui font atlas: glTexStorage2D with a full chain, BGRA sub-upload, glGenerateMipmap
    n = newTex(GL_TEXTURE_2D);
    int levels = fullChainLevels(64, 32, 1);
    gl::TexStorage2D(GL_TEXTURE_2D, levels, GL_RGBA8, 64, 32);
    t = T(n);
    CHECK(t->immutable && t->levels == levels && t->mtlFormat == MTLPixelFormatRGBA8Unorm);
    std::vector<uint8_t> atlas(64 * 32 * 4);
    fillRandom(atlas);
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 64, 32, GL_BGRA, GL_UNSIGNED_BYTE, atlas.data());
    CHECK(t->mtlFormat == MTLPixelFormatBGRA8Unorm); // order chosen by the first upload
    gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAX_LEVEL, levels - 1);
    gl::GenerateMipmap(GL_TEXTURE_2D);
    CHECK(textureForSampling(t, SampleAs::Color) == t->mtl);
    std::vector<uint8_t> back(atlas.size());
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_BGRA, GL_UNSIGNED_BYTE, back.data());
    CHECK(back == atlas);
    GLint ml = -1;
    gl::GetTexParameteriv(GL_TEXTURE_2D, GL_TEXTURE_MAX_LEVEL, &ml);
    CHECK(ml == levels - 1);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 64, 32, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    CHECK(err() == GL_INVALID_OPERATION); // immutable
    gl::TexStorage2D(GL_TEXTURE_2D, 1, GL_RGBA8, 4, 4);
    CHECK(err() == GL_INVALID_OPERATION);
    gl::DeleteTextures(1, &n);

    // manual mip uploads (level 0, then 1, 2 ...): storage grows once, all levels kept
    n = newTex(GL_TEXTURE_2D);
    std::vector<uint8_t> lv[4];
    for (int l = 0; l < 4; l++) {
        int s = 8 >> l;
        lv[l].resize((size_t)s * s * 4);
        fillRandom(lv[l]);
        gl::TexImage2D(GL_TEXTURE_2D, l, GL_RGBA8, s, s, 0, GL_RGBA, GL_UNSIGNED_BYTE, lv[l].data());
    }
    t = T(n);
    CHECK(t->levels == 4);
    CHECK(textureForSampling(t, SampleAs::Color) == t->mtl); // complete: 8, 4, 2, 1
    for (int l = 0; l < 4; l++) {
        std::vector<uint8_t> b(lv[l].size());
        gl::GetTexImage(GL_TEXTURE_2D, l, GL_RGBA, GL_UNSIGNED_BYTE, b.data());
        CHECKF(b == lv[l], "manual level %d", l);
    }
    // a level whose size does not follow level 0 makes the texture mipmap-incomplete
    gl::TexImage2D(GL_TEXTURE_2D, 2, GL_RGBA8, 3, 3, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    CHECK(err() == GL_NO_ERROR);
    CHECK(textureForSampling(t, SampleAs::Color) == nil);
    gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    CHECK(textureForSampling(t, SampleAs::Color) != nil);
    gl::DeleteTextures(1, &n);
}

// ---------------------------------------------------------------------------------------------------------------------
// 6. sampler cache
// ---------------------------------------------------------------------------------------------------------------------
static void testSamplers() {
    GLuint n = newTex(GL_TEXTURE_2D);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 2, 2, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    Texture *t = T(n);
    id<MTLSamplerState> s0 = samplerFor(t, nullptr, SampleAs::Color);
    CHECK(s0 != nil && samplerFor(t, nullptr, SampleAs::Color) == s0);
    struct { GLenum pname; GLint v; } changes[] = {
        {GL_TEXTURE_MIN_FILTER, GL_LINEAR}, {GL_TEXTURE_MIN_FILTER, GL_NEAREST}, {GL_TEXTURE_MIN_FILTER, GL_LINEAR_MIPMAP_LINEAR},
        {GL_TEXTURE_MIN_FILTER, GL_NEAREST_MIPMAP_NEAREST}, {GL_TEXTURE_MIN_FILTER, GL_LINEAR_MIPMAP_NEAREST}, {GL_TEXTURE_MAG_FILTER, GL_NEAREST},
        {GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE}, {GL_TEXTURE_WRAP_T, GL_CLAMP_TO_BORDER}, {GL_TEXTURE_WRAP_R, GL_MIRRORED_REPEAT},
        {GL_TEXTURE_WRAP_S, 0x8742}, {GL_TEXTURE_COMPARE_MODE, GL_COMPARE_REF_TO_TEXTURE},
    };
    std::vector<id<MTLSamplerState>> seen{s0};
    for (auto &c : changes) {
        GLint old = 0;
        gl::GetTexParameteriv(GL_TEXTURE_2D, c.pname, &old);
        id<MTLSamplerState> prev = samplerFor(t, nullptr, SampleAs::Color);
        gl::TexParameteri(GL_TEXTURE_2D, c.pname, c.v);
        CHECK(err() == GL_NO_ERROR);
        id<MTLSamplerState> s = samplerFor(t, nullptr, SampleAs::Color);
        bool isNew = true;
        for (auto x : seen) if (x == s) isNew = false;
        // the compare mode does not change a colour sampler (only shadow samplers compare)
        if (c.pname == GL_TEXTURE_COMPARE_MODE) CHECK(!isNew);
        else CHECKF(isNew, "pname 0x%04X value 0x%04X gave a cached sampler", c.pname, c.v);
        seen.push_back(s);
        gl::TexParameteri(GL_TEXTURE_2D, c.pname, old);
        CHECK(samplerFor(t, nullptr, SampleAs::Color) == prev); // back to the same parameters: the same object
        gl::TexParameteri(GL_TEXTURE_2D, c.pname, c.v);
    }
    for (GLenum pn : {(GLenum)GL_TEXTURE_MIN_LOD, (GLenum)GL_TEXTURE_MAX_LOD, (GLenum)GL_TEXTURE_MAX_ANISOTROPY_EXT}) {
        id<MTLSamplerState> before = samplerFor(t, nullptr, SampleAs::Color);
        gl::TexParameterf(GL_TEXTURE_2D, pn, pn == GL_TEXTURE_MAX_ANISOTROPY_EXT ? 16.f : 2.f);
        CHECK(samplerFor(t, nullptr, SampleAs::Color) != before);
    }
    // shadow samplers depend on the compare function
    id<MTLSamplerState> c1 = samplerFor(t, nullptr, SampleAs::DepthCompare);
    gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_COMPARE_FUNC, GL_GREATER);
    id<MTLSamplerState> c2 = samplerFor(t, nullptr, SampleAs::DepthCompare);
    CHECK(c1 != c2 && c2 != samplerFor(t, nullptr, SampleAs::Color));
    // border colours
    float white[4] = {1, 1, 1, 1}, odd[4] = {0.2f, 0.4f, 0.6f, 1};
    gl::TexParameterfv(GL_TEXTURE_2D, GL_TEXTURE_BORDER_COLOR, white);
    id<MTLSamplerState> bw = samplerFor(t, nullptr, SampleAs::Color);
    gl::TexParameterfv(GL_TEXTURE_2D, GL_TEXTURE_BORDER_COLOR, odd); // logs once; nearest = opaque black
    id<MTLSamplerState> bo = samplerFor(t, nullptr, SampleAs::Color);
    CHECK(bw != bo);
    // sampler objects override the texture; the game's two (GenSampler(linear))
    GLuint so[2];
    gl::GenSamplers(2, so);
    gl::SamplerParameteri(so[0], GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    gl::SamplerParameteri(so[0], GL_TEXTURE_MIN_FILTER, GL_NEAREST_MIPMAP_LINEAR);
    gl::SamplerParameteri(so[1], GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    gl::SamplerParameteri(so[1], GL_TEXTURE_MIN_FILTER, GL_NEAREST_MIPMAP_LINEAR);
    Sampler *sa = g.samplers.get(so[0]), *sb = g.samplers.get(so[1]);
    id<MTLSamplerState> ss0 = samplerFor(t, sa, SampleAs::Color), ss1 = samplerFor(t, sb, SampleAs::Color);
    CHECK(ss0 && ss1 && ss0 != ss1 && samplerFor(t, sa, SampleAs::Color) == ss0);
    // a fresh texture with default parameters shares the default-parameter state with the sampler object path
    GLuint n2 = newTex(GL_TEXTURE_2D);
    SamplerParams def;
    def.magFilter = GL_NEAREST;
    (void)def;
    CHECK(samplerFor(T(n2), nullptr, SampleAs::Color) == s0);
    CHECK(samplerFor(nullptr, nullptr, SampleAs::Color) != nil && samplerFor(nullptr, nullptr, SampleAs::DepthCompare) != nil);
    CHECK(err() == GL_NO_ERROR);
    gl::DeleteSamplers(2, so);
    gl::DeleteTextures(1, &n);
    gl::DeleteTextures(1, &n2);
}

// ---------------------------------------------------------------------------------------------------------------------
// 7. ordering against pending GPU work
// ---------------------------------------------------------------------------------------------------------------------
static id<MTLBuffer> encodeRead(Texture *t, id<MTLCommandBuffer> cb, int w, int h) {
    // stands in for a draw that samples t: a blit that copies it, encoded before the upload
    id<MTLBuffer> b = [dev.device newBufferWithLength:(NSUInteger)(w * h * 4) options:MTLResourceStorageModeShared];
    id<MTLBlitCommandEncoder> enc = [cb blitCommandEncoder];
    [enc copyFromTexture:t->mtl sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake((NSUInteger)w, (NSUInteger)h, 1)
                toBuffer:b destinationOffset:0 destinationBytesPerRow:(NSUInteger)(w * 4) destinationBytesPerImage:(NSUInteger)(w * h * 4)];
    [enc endEncoding];
    return b;
}

static void testOrdering() {
    const int W = 8, H = 8;
    std::vector<uint8_t> a(W * H * 4), b(W * H * 4), c(W * H * 4);
    fillRandom(a);
    fillRandom(b);
    fillRandom(c);
    GLuint n = newTex(GL_TEXTURE_2D);
    finishGPU();
    M2Stats s0 = gStats;
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, W, H, 0, GL_RGBA, GL_UNSIGNED_BYTE, a.data());
    Texture *t = T(n);
    CHECK(gStats.inPlaceUploads == s0.inPlaceUploads + 1); // idle: in place

    // (a) a use in the open command buffer, then a sub-upload: the earlier use still sees A
    id<MTLBuffer> r1 = encodeRead(t, cmd::current(), W, H);
    t->lastUseSerial = cmd::serial();
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, W, H, GL_RGBA, GL_UNSIGNED_BYTE, b.data());
    CHECK(gStats.blitUploads == s0.blitUploads + 1);
    finishGPU();
    CHECK(memcmp(r1.contents, a.data(), a.size()) == 0);
    CHECK(storageBytes(t, 0, 0, 4) == b);

    // (b) re-specification with a new size while in use: a new MTLTexture; the old one is alive and untouched
    id<MTLTexture> old = t->mtl;
    id<MTLBuffer> r2 = encodeRead(t, cmd::current(), W, H);
    t->lastUseSerial = cmd::serial();
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 4, 4, 0, GL_RGBA, GL_UNSIGNED_BYTE, c.data());
    CHECK(t->mtl != old && t->width == 4);
    finishGPU();
    CHECK(memcmp(r2.contents, b.data(), b.size()) == 0);
    std::vector<uint8_t> ob(W * H * 4);
    [old getBytes:ob.data() bytesPerRow:W * 4 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
    CHECK(ob == b);
    std::vector<uint8_t> c16(c.begin(), c.begin() + 64);
    CHECK(storageBytes(t, 0, 0, 4) == c16);

    // (c) the early path: the texture's last use is in a committed command buffer the GPU has not finished (held by
    //     an event), and a render pass is open that does not use it: the upload goes in its own command buffer and
    //     does not end the pass.
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, W, H, 0, GL_RGBA, GL_UNSIGNED_BYTE, a.data());
    id<MTLSharedEvent> ev = [dev.device newSharedEvent];
    [cmd::current() encodeWaitForEvent:ev value:1];
    id<MTLBuffer> r3 = encodeRead(t, cmd::current(), W, H);
    t->lastUseSerial = cmd::serial();
    cmd::commit();
    CHECK(gpuBusy(t));
    gTestPassOpen = true;
    M2Stats s1 = gStats;
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, W, H, GL_RGBA, GL_UNSIGNED_BYTE, b.data());
    CHECK(gStats.earlyUploads == s1.earlyUploads + 1);
    CHECK(!cmd::isOpen() || t->lastUseSerial < cmd::serial()); // nothing went into the open command buffer
    gTestPassOpen = false;
    ev.signaledValue = 1;
    std::vector<uint8_t> back(W * H * 4);
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_UNSIGNED_BYTE, back.data()); // waits for the early buffer
    CHECK(back == b);
    finishGPU();
    CHECK(memcmp(r3.contents, a.data(), a.size()) == 0);

    // (d) whole-image upload into a single-level texture the open command buffer uses, with a pass open: a fresh
    //     MTLTexture rather than a pass split
    id<MTLBuffer> r4 = encodeRead(t, cmd::current(), W, H);
    t->lastUseSerial = cmd::serial();
    gTestPassOpen = true;
    old = t->mtl;
    s1 = gStats;
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, W, H, GL_RGBA, GL_UNSIGNED_BYTE, c.data());
    CHECK(gStats.wholeReplacements == s1.wholeReplacements + 1 && t->mtl != old);
    gTestPassOpen = false;
    finishGPU();
    CHECK(memcmp(r4.contents, b.data(), b.size()) == 0);
    CHECK(storageBytes(t, 0, 0, 4) == c);
    CHECK(err() == GL_NO_ERROR);
    gl::DeleteTextures(1, &n);
}

// With the real M3 (skipped while only core's weak default exists): an upload into a texture the open command buffer
// does not use leaves the open render pass alone; one the open command buffer uses ends it first; an upload into an
// attachment of the open pass ends it (m3::willUseTexture).
static void testWithRealPasses() {
    finishGPU();
    if (!m3::ensurePass()) {
        printf("  (M3 not linked: real-pass ordering test skipped)\n");
        return;
    }
    finishGPU();
    const int W = 8;
    std::vector<uint8_t> a(W * W * 4), b(W * W * 4);
    fillRandom(a);
    fillRandom(b);
    GLuint tn[2];
    gl::GenTextures(2, tn);
    gl::BindTexture(GL_TEXTURE_2D, tn[0]);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, W, W, 0, GL_RGBA, GL_UNSIGNED_BYTE, a.data());
    gl::BindTexture(GL_TEXTURE_2D, tn[1]);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, W, W, 0, GL_RGBA, GL_UNSIGNED_BYTE, a.data());
    Texture *t0 = T(tn[0]), *t1 = T(tn[1]);
    // t0: last used by a committed command buffer that is held on the GPU by an event
    id<MTLSharedEvent> ev = [dev.device newSharedEvent];
    [cmd::current() encodeWaitForEvent:ev value:1];
    id<MTLBuffer> r0 = encodeRead(t0, cmd::current(), W, W);
    t0->lastUseSerial = cmd::serial();
    cmd::commit();
    id<MTLRenderCommandEncoder> enc = m3::ensurePass();
    CHECK(enc != nil);
    uint64_t ps = m3::passSerial();
    // t1: used by the open command buffer (stands in for a draw that sampled it in this pass)
    t1->lastUseSerial = cmd::serial();
    M2Stats s0 = gStats;
    gl::BindTexture(GL_TEXTURE_2D, tn[0]);
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 1, 1, 4, 4, GL_RGBA, GL_UNSIGNED_BYTE, b.data());
    CHECK(gStats.earlyUploads == s0.earlyUploads + 1);
    CHECK(m3::openEncoder() == enc && m3::passSerial() == ps); // the pass is still open
    gl::BindTexture(GL_TEXTURE_2D, tn[1]);
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 1, 1, 4, 4, GL_RGBA, GL_UNSIGNED_BYTE, b.data());
    CHECK(gStats.blitUploads == s0.blitUploads + 1);
    CHECK(m3::openEncoder() == nil); // ended for the in-order blit
    ev.signaledValue = 1;
    finishGPU();
    CHECK(memcmp(r0.contents, a.data(), a.size()) == 0);
    std::vector<uint8_t> back(a.size());
    gl::BindTexture(GL_TEXTURE_2D, tn[0]);
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_UNSIGNED_BYTE, back.data());
    std::vector<uint8_t> want = a;
    for (int y = 0; y < 4; y++) memcpy(&want[((1 + y) * W + 1) * 4], &b[y * 16], 16);
    CHECK(back == want);
    // an attachment of the open pass
    GLuint fb;
    gl::GenFramebuffers(1, &fb);
    gl::BindFramebuffer(GL_FRAMEBUFFER, fb);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tn[1], 0);
    enc = m3::ensurePass();
    CHECK(enc != nil && m3::openPassUse(t1) == m3::AttachmentUse::Color);
    gl::BindTexture(GL_TEXTURE_2D, tn[1]);
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, b.data());
    CHECK(m3::openEncoder() == nil);
    gl::BindFramebuffer(GL_FRAMEBUFFER, 0);
    gl::DeleteFramebuffers(1, &fb);
    CHECK(err() == GL_NO_ERROR);
    finishGPU();
    gl::DeleteTextures(2, tn);
}

// ---------------------------------------------------------------------------------------------------------------------
// 8. 2D arrays (OIT layers), attachments, fallbacks, private storage, buffer objects, errors
// ---------------------------------------------------------------------------------------------------------------------
static void testArraysAndAttachments() {
    GLuint n = newTex(GL_TEXTURE_2D_ARRAY);
    gl::TexImage3D(GL_TEXTURE_2D_ARRAY, 0, GL_RGBA16F, 8, 6, 3, 0, GL_RGBA, GL_FLOAT, nullptr);
    CHECK(err() == GL_NO_ERROR);
    Texture *t = T(n);
    CHECK(t->mtl.textureType == MTLTextureType2DArray && t->mtl.arrayLength == 3 && t->mtlFormat == MTLPixelFormatRGBA16Float && t->depth == 3);
    AttachmentTarget at = attachmentTarget(t, 0, 2);
    CHECK(at.texture == t->mtl && at.slice == 2 && at.level == 0 && at.format == MTLPixelFormatRGBA16Float && at.width == 8 && at.height == 6 && !at.alphaIsOne);
    CHECK((t->mtl.usage & MTLTextureUsageRenderTarget) != 0);
    CHECK(attachmentTarget(t, 0, 3).texture == nil && attachmentTarget(t, 1, 0).texture == nil);
    // data per layer, read back one layer with glGetTextureSubImage
    std::vector<uint16_t> layers(8 * 6 * 3 * 4);
    for (auto &h : layers) h = (uint16_t)(rnd8() | (rnd8() & 0x3B) << 8); // finite halves
    gl::TexImage3D(GL_TEXTURE_2D_ARRAY, 0, GL_RGBA16F, 8, 6, 3, 0, GL_RGBA, GL_HALF_FLOAT, layers.data());
    std::vector<uint16_t> one(8 * 6 * 4);
    gl::GetTextureSubImage(n, 0, 0, 0, 1, 8, 6, 1, GL_RGBA, GL_HALF_FLOAT, (GLsizei)(one.size() * 2), one.data());
    CHECK(err() == GL_NO_ERROR);
    CHECK(memcmp(one.data(), &layers[8 * 6 * 4], one.size() * 2) == 0);
    gl::GetTextureSubImage(n, 0, 0, 0, 1, 8, 6, 1, GL_RGBA, GL_HALF_FLOAT, 10, one.data());
    CHECK(err() == GL_INVALID_OPERATION); // bufSize too small
    gl::DeleteTextures(1, &n);

    // RGB8 render target (OIT reveal): alphaIsOne attachment; RGB / FLOAT (SSAO): RGBA32F alphaIsOne
    n = newTex(GL_TEXTURE_2D);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGB8, 16, 16, 0, GL_RGB, GL_UNSIGNED_BYTE, nullptr);
    at = attachmentTarget(T(n), 0, 0);
    CHECK(at.texture && at.alphaIsOne && at.format == MTLPixelFormatRGBA8Unorm);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGB, 16, 16, 0, GL_RGB, GL_FLOAT, nullptr);
    CHECK(T(n)->mtlFormat == MTLPixelFormatRGBA32Float && T(n)->alphaIsOne);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT32, 16, 16, 0, GL_DEPTH_COMPONENT, GL_FLOAT, nullptr);
    at = attachmentTarget(T(n), 0, 0);
    CHECK(at.texture && at.format == MTLPixelFormatDepth32Float && T(n)->isDepth);
    CHECK(textureForSampling(T(n), SampleAs::Color) == nil); // default min filter, no mipmaps
    gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    CHECK(textureForSampling(T(n), SampleAs::DepthCompare) == T(n)->mtl);
    // read as colour, GL's depth texel is (d, 0, 0, 1) and Metal's (d, d, d, 1): a view zeroes green and blue
    CHECK(textureForSampling(T(n), SampleAs::Color) != T(n)->mtl && textureForSampling(T(n), SampleAs::Color).swizzle.green == MTLTextureSwizzleZero);
    gl::DeleteTextures(1, &n);

    // fallbacks
    for (GLenum tg : {GL_TEXTURE_2D, GL_TEXTURE_CUBE_MAP, GL_TEXTURE_2D_ARRAY, GL_TEXTURE_3D}) {
        id<MTLTexture> f = fallbackTexture(tg, SampleAs::Color);
        CHECK(f != nil && f.textureType == metalTypeFor(tg) && fallbackTexture(tg, SampleAs::Color) == f);
    }
    id<MTLTexture> fd = fallbackTexture(GL_TEXTURE_2D, SampleAs::DepthCompare);
    CHECK(fd && fd.pixelFormat == MTLPixelFormatDepth32Float);
    {
        id<MTLTexture> f = fallbackTexture(GL_TEXTURE_CUBE_MAP, SampleAs::Color);
        id<MTLBuffer> b = [dev.device newBufferWithLength:4 * 6 options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> cb = [dev.queue commandBuffer];
        id<MTLBlitCommandEncoder> e = [cb blitCommandEncoder];
        for (int s = 0; s < 6; s++)
            [e copyFromTexture:f sourceSlice:(NSUInteger)s sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(1, 1, 1) toBuffer:b
                destinationOffset:(NSUInteger)(4 * s) destinationBytesPerRow:4 destinationBytesPerImage:4];
        [e endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        const uint8_t *p = (const uint8_t *)b.contents;
        bool ok = true;
        for (int s = 0; s < 6; s++) ok = ok && p[4 * s] == 0 && p[4 * s + 1] == 0 && p[4 * s + 2] == 0 && p[4 * s + 3] == 255;
        CHECK(ok);
    }
}

static void testPrivateStorageAndBuffers() {
    gForcePrivateStorage = true;
    GLuint n = newTex(GL_TEXTURE_2D);
    std::vector<uint8_t> px(13 * 5 * 4);
    fillRandom(px);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 13, 5, 0, GL_BGRA, GL_UNSIGNED_BYTE, px.data());
    CHECK(T(n)->mtl.storageMode == MTLStorageModePrivate);
    std::vector<uint8_t> back(px.size());
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_BGRA, GL_UNSIGNED_BYTE, back.data());
    CHECK(back == px);
    gl::GenerateMipmap(GL_TEXTURE_2D);
    std::vector<uint8_t> l3(1 * 1 * 4);
    gl::GetTexImage(GL_TEXTURE_2D, 3, GL_BGRA, GL_UNSIGNED_BYTE, l3.data());
    CHECK(err() == GL_NO_ERROR && T(n)->levels == 4);
    gl::DeleteTextures(1, &n);
    gForcePrivateStorage = false;

    // pixel unpack / pack buffers (the buffer's storage is set up by hand: M1 is not needed for this test)
    GLuint bn[2];
    gl::GenBuffers(2, bn);
    gl::BindBuffer(GL_PIXEL_UNPACK_BUFFER, bn[0]);
    Buffer *ub = g.buffers.get(bn[0]);
    CHECK(ub != nullptr);
    ub->size = 4096;
    ub->mtl = [dev.device newBufferWithLength:4096 options:MTLResourceStorageModeShared];
    uint8_t *up = (uint8_t *)ub->mtl.contents;
    for (int i = 0; i < 4096; i++) up[i] = (uint8_t)(i * 7);
    n = newTex(GL_TEXTURE_2D);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 4, 4, 0, GL_RGBA, GL_UNSIGNED_BYTE, (const void *)(uintptr_t)256);
    CHECK(err() == GL_NO_ERROR);
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 4, 4, GL_RGBA, GL_UNSIGNED_BYTE, (const void *)(uintptr_t)4090);
    CHECK(err() == GL_INVALID_OPERATION); // past the end
    gl::BindBuffer(GL_PIXEL_UNPACK_BUFFER, 0);
    gl::BindBuffer(GL_PIXEL_PACK_BUFFER, bn[1]);
    Buffer *pb = g.buffers.get(bn[1]);
    pb->size = 4096;
    pb->mtl = [dev.device newBufferWithLength:4096 options:MTLResourceStorageModeShared];
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_UNSIGNED_BYTE, (void *)(uintptr_t)100);
    CHECK(err() == GL_NO_ERROR);
    CHECK(memcmp((uint8_t *)pb->mtl.contents + 100, up + 256, 64) == 0);
    gl::BindBuffer(GL_PIXEL_PACK_BUFFER, 0);
    gl::DeleteTextures(1, &n);
    gl::DeleteBuffers(2, bn);
}

static void testErrors() {
    GLuint n = newTex(GL_TEXTURE_2D);
    uint8_t px[64] = {};
    gl::TexImage2D(GL_TEXTURE_3D, 0, GL_RGBA8, 2, 2, 0, GL_RGBA, GL_UNSIGNED_BYTE, px);
    CHECK(err() == GL_INVALID_ENUM);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 2, 2, 0, GL_DEPTH_COMPONENT, GL_FLOAT, px);
    CHECK(err() == GL_INVALID_OPERATION);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 2, 2, 0, GL_RGBA, GL_UNSIGNED_SHORT_5_6_5, px);
    CHECK(err() == GL_INVALID_OPERATION);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGB4, 2, 2, 0, GL_RGBA, GL_UNSIGNED_BYTE, px); // unsupported: logged once (RGB10_A2 works now)
    CHECK(err() == GL_INVALID_ENUM);
    gl::TexImage2D(GL_TEXTURE_2D, 0, 0x1234, 2, 2, 0, GL_RGBA, GL_UNSIGNED_BYTE, px);
    CHECK(err() == GL_INVALID_ENUM);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 2, 2, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
    CHECK(err() == GL_INVALID_VALUE);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, -1, 2, 0, GL_RGBA, GL_UNSIGNED_BYTE, px);
    CHECK(err() == GL_INVALID_VALUE);
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
    CHECK(err() == GL_INVALID_OPERATION); // no image yet
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 2, 2, 0, GL_RGBA, GL_UNSIGNED_BYTE, px);
    gl::TexSubImage2D(GL_TEXTURE_2D, 0, 1, 1, 2, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
    CHECK(err() == GL_INVALID_VALUE);
    gl::TexSubImage2D(GL_TEXTURE_2D, 1, 0, 0, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
    CHECK(err() == GL_INVALID_OPERATION);
    gl::GenerateMipmap(GL_TEXTURE_2D);
    CHECK(err() == GL_NO_ERROR);
    gl::TexStorage2D(GL_TEXTURE_2D, 1, GL_RGBA, 4, 4); // unsized
    CHECK(err() == GL_INVALID_ENUM);
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT, GL_FLOAT, px);
    CHECK(err() == GL_INVALID_OPERATION);
    gl::GetTextureSubImage(9999, 0, 0, 0, 0, 1, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, 64, px);
    CHECK(err() == GL_INVALID_VALUE);
    gl::BindTexture(GL_TEXTURE_2D, 0);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 2, 2, 0, GL_RGBA, GL_UNSIGNED_BYTE, px);
    CHECK(err() == GL_NO_ERROR); // texture object 0 is a real default texture, as on Apple's GL
    // zero-sized images are legal and incomplete
    gl::BindTexture(GL_TEXTURE_2D, n);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 0, 0, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    CHECK(err() == GL_NO_ERROR && T(n)->mtl == nil && textureForSampling(T(n), SampleAs::Color) == nil);
    gl::DeleteTextures(1, &n);
}

// ---------------------------------------------------------------------------------------------------------------------
// 9. shaders: a Depth32Float texture bound as depth2d (compare) and as texture2d (texelFetch) in the same draw; the
//    alpha-is-one view; a border colour; under Metal's validation layer.
// ---------------------------------------------------------------------------------------------------------------------
static const char *kShader = R"(
#include <metal_stdlib>
using namespace metal;
struct V { float4 p [[position]]; };
vertex V vs(uint id [[vertex_id]]) { V v; float2 uv = float2((id << 1) & 2, id & 2); v.p = float4(uv * 2 - 1, 0, 1); return v; }
fragment float4 fs(V in [[stage_in]], depth2d<float> shadow [[texture(0)]], texture2d<float> depthAsColor [[texture(1)]],
                   texture2d<float> rgb [[texture(2)]], texture2d<float> bordered [[texture(3)]],
                   sampler cmp [[sampler(0)]], sampler s [[sampler(1)]], sampler sb [[sampler(3)]]) {
    float a = shadow.sample_compare(cmp, float2(0.25, 0.5), 0.5);       // texel 0: depth 0.25 -> 0.5 <= 0.25 false -> 0
    float a2 = shadow.sample_compare(cmp, float2(0.75, 0.5), 0.5);      // texel 1: depth 0.75 -> 1
    float b = depthAsColor.read(uint2(1, 0)).r;                          // 0.75
    float c = rgb.sample(s, float2(0.5, 0.5)).a;                         // alpha forced to 1
    float d = bordered.sample(sb, float2(-0.5, 0.5)).g;                  // outside: opaque white border -> 1
    return float4(a + 2 * a2, b, c, d);
}
)";

static void testShaders() {
    VSM_POOL {
        NSError *e = nil;
        id<MTLLibrary> lib = [dev.device newLibraryWithSource:@(kShader) options:nil error:&e];
        CHECKF(lib != nil, "%s", e.localizedDescription.UTF8String);
        if (!lib) return;
        MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
        pd.vertexFunction = [lib newFunctionWithName:@"vs"];
        pd.fragmentFunction = [lib newFunctionWithName:@"fs"];
        pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
        id<MTLRenderPipelineState> ps = [dev.device newRenderPipelineStateWithDescriptor:pd error:&e];
        CHECKF(ps != nil, "%s", e.localizedDescription.UTF8String);
        if (!ps) return;

        GLuint tn[3];
        gl::GenTextures(3, tn);
        gl::BindTexture(GL_TEXTURE_2D, tn[0]);
        float dz[2] = {0.25f, 0.75f};
        gl::TexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT32, 2, 1, 0, GL_DEPTH_COMPONENT, GL_FLOAT, dz);
        gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_COMPARE_MODE, GL_COMPARE_REF_TO_TEXTURE);
        gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_COMPARE_FUNC, GL_LEQUAL);
        gl::BindTexture(GL_TEXTURE_2D, tn[1]);
        uint8_t rgb[3] = {10, 20, 30};
        gl::PixelStorei(GL_UNPACK_ALIGNMENT, 1);
        gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGB8, 1, 1, 0, GL_RGB, GL_UNSIGNED_BYTE, rgb);
        resetUnpack();
        gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        gl::BindTexture(GL_TEXTURE_2D, tn[2]);
        uint8_t blk[4] = {0, 0, 0, 0};
        gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, blk);
        gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_BORDER);
        float white[4] = {1, 1, 1, 1};
        gl::TexParameterfv(GL_TEXTURE_2D, GL_TEXTURE_BORDER_COLOR, white);
        CHECK(err() == GL_NO_ERROR);
        Texture *dt = T(tn[0]), *ct = T(tn[1]), *bt = T(tn[2]);
        id<MTLTexture> view = textureForSampling(ct, SampleAs::Color);
        CHECK(view != nil && view != ct->mtl && view.swizzle.alpha == MTLTextureSwizzleOne);

        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:1 height:1 mipmapped:NO];
        td.usage = MTLTextureUsageRenderTarget;
        td.storageMode = MTLStorageModeShared;
        id<MTLTexture> rt = [dev.device newTextureWithDescriptor:td];
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture = rt;
        rp.colorAttachments[0].loadAction = MTLLoadActionClear;
        rp.colorAttachments[0].storeAction = MTLStoreActionStore;
        finishGPU();
        id<MTLCommandBuffer> cb = cmd::current();
        id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
        [enc setRenderPipelineState:ps];
        [enc setFragmentTexture:textureForSampling(dt, SampleAs::DepthCompare) atIndex:0];
        [enc setFragmentTexture:textureForSampling(dt, SampleAs::Color) atIndex:1];
        [enc setFragmentTexture:view atIndex:2];
        [enc setFragmentTexture:textureForSampling(bt, SampleAs::Color) atIndex:3];
        [enc setFragmentSamplerState:samplerFor(dt, nullptr, SampleAs::DepthCompare) atIndex:0];
        [enc setFragmentSamplerState:samplerFor(ct, nullptr, SampleAs::Color) atIndex:1];
        [enc setFragmentSamplerState:samplerFor(bt, nullptr, SampleAs::Color) atIndex:3];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc endEncoding];
        cmd::commit(cmd::Wait::UntilCompleted);
        float out[4];
        [rt getBytes:out bytesPerRow:16 fromRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0];
        CHECKF(out[0] == 2.f && out[1] == 0.75f && out[2] == 1.f && out[3] == 1.f, "shader result %g %g %g %g", out[0], out[1], out[2], out[3]);
        gl::DeleteTextures(3, tn);
    }
}

// ---------------------------------------------------------------------------------------------------------------------
// 10. costs of the hot paths
// ---------------------------------------------------------------------------------------------------------------------
static double nowNs() { return (double)std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now().time_since_epoch()).count(); }

static void measure() {
    GLuint n = newTex(GL_TEXTURE_2D);
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 256, 256, 0, GL_BGRA, GL_UNSIGNED_BYTE, nullptr);
    gl::GenerateMipmap(GL_TEXTURE_2D);
    gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAX_LEVEL, 4);
    Texture *t = T(n);
    GLuint so;
    gl::GenSamplers(1, &so);
    Sampler *s = g.samplers.get(so);
    const int N = 2000000;
    volatile uintptr_t sink = 0;
    textureForSampling(t, SampleAs::Color);
    samplerFor(t, nullptr, SampleAs::Color);
    samplerFor(t, s, SampleAs::Color);
    double t0 = nowNs();
    for (int i = 0; i < N; i++) sink += (uintptr_t)(__bridge void *)samplerFor(t, nullptr, SampleAs::Color);
    double t1 = nowNs();
    for (int i = 0; i < N; i++) sink += (uintptr_t)(__bridge void *)samplerFor(t, s, SampleAs::Color);
    double t2 = nowNs();
    for (int i = 0; i < N; i++) sink += (uintptr_t)(__bridge void *)textureForSampling(t, SampleAs::Color);
    double t3 = nowNs();
    // a parameter change between draws (the bind-time wrap re-set of ClampTexturesToEdge programs)
    for (int i = 0; i < N / 10; i++) {
        gl::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, (i & 1) ? GL_CLAMP_TO_EDGE : GL_REPEAT);
        sink += (uintptr_t)(__bridge void *)samplerFor(t, nullptr, SampleAs::Color);
    }
    double t4 = nowNs();
    printf("  samplerFor (texture params, cached): %.1f ns\n", (t1 - t0) / N);
    printf("  samplerFor (sampler object, cached): %.1f ns\n", (t2 - t1) / N);
    printf("  textureForSampling (cached view):    %.1f ns\n", (t3 - t2) / N);
    printf("  glTexParameteri(WRAP) + samplerFor (global cache hit): %.1f ns\n", (t4 - t3) / (N / 10));
    gl::DeleteSamplers(1, &so);
    gl::DeleteTextures(1, &n);

    // uploads: a 2048x2048 BGRA atlas (in place) and 256x256 inserts (in place, and ordered through the blit path)
    n = newTex(GL_TEXTURE_2D);
    std::vector<uint8_t> big(2048 * 2048 * 4), ins(256 * 256 * 4);
    fillRandom(big);
    fillRandom(ins);
    finishGPU();
    double a0 = nowNs();
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 2048, 2048, 0, GL_BGRA, GL_UNSIGNED_BYTE, big.data());
    double a1 = nowNs();
    t = T(n);
    const int K = 50;
    for (int i = 0; i < K; i++) gl::TexSubImage2D(GL_TEXTURE_2D, 0, (i % 8) * 256, (i / 8 % 8) * 256, 256, 256, GL_BGRA, GL_UNSIGNED_BYTE, ins.data());
    double a2 = nowNs();
    for (int i = 0; i < K; i++) {
        t->lastUseSerial = cmd::serial(); // pretend a draw in the open command buffer samples it
        gl::TexSubImage2D(GL_TEXTURE_2D, 0, (i % 8) * 256, (i / 8 % 8) * 256, 256, 256, GL_BGRA, GL_UNSIGNED_BYTE, ins.data());
    }
    double a3 = nowNs();
    finishGPU();
    for (int i = 0; i < K; i++) gl::TexSubImage2D(GL_TEXTURE_2D, 0, (i % 8) * 256, (i / 8 % 8) * 256, 256, 256, GL_RGBA, GL_UNSIGNED_BYTE, ins.data());
    double a4 = nowNs();
    double g0 = nowNs();
    gl::GenerateMipmap(GL_TEXTURE_2D);
    double g1 = nowNs();
    finishGPU();
    double g2 = nowNs();
    gl::GenerateMipmap(GL_TEXTURE_2D);
    finishGPU();
    double g3 = nowNs();
    std::vector<uint8_t> rb(big.size());
    double r0 = nowNs();
    gl::GetTexImage(GL_TEXTURE_2D, 0, GL_BGRA, GL_UNSIGNED_BYTE, rb.data());
    double r1 = nowNs();
    printf("  glTexImage2D 2048x2048 BGRA (in place): %.2f ms (%.1f GB/s)\n", (a1 - a0) * 1e-6, big.size() / (a1 - a0));
    printf("  glTexSubImage2D 256x256 BGRA, idle texture (in place): %.1f us\n", (a2 - a1) / K * 1e-3);
    printf("  glTexSubImage2D 256x256 BGRA, used by the open command buffer (staging + blit, CPU side): %.1f us\n", (a3 - a2) / K * 1e-3);
    printf("  glTexSubImage2D 256x256 RGBA into BGRA storage (converted, in place): %.1f us\n", (a4 - a3) / K * 1e-3);
    printf("  glGenerateMipmap 2048x2048, first (grows storage, copies level 0): CPU %.1f us, GPU total %.2f ms\n", (g1 - g0) * 1e-3, (g2 - g0) * 1e-6);
    printf("  glGenerateMipmap 2048x2048 again (CPU + GPU): %.2f ms\n", (g3 - g2) * 1e-6);
    printf("  glGetTexImage 2048x2048 BGRA (CarryOn): %.2f ms\n", (r1 - r0) * 1e-6);
    CHECK(rb != big); // inserts landed
    gl::DeleteTextures(1, &n);

    // the cloud map conversion (RGBA / SHORT -> RGBA16), the generic path
    n = newTex(GL_TEXTURE_2D);
    std::vector<int16_t> cl(512 * 512 * 4);
    for (auto &v : cl) v = (int16_t)(rnd8() << 8 | rnd8());
    double c0 = nowNs();
    gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA16, 512, 512, 0, GL_RGBA, GL_SHORT, cl.data());
    double c1 = nowNs();
    printf("  RGBA/SHORT -> RGBA16 512x512 upload: %.2f ms\n", (c1 - c0) * 1e-6);
    gl::DeleteTextures(1, &n);
    (void)sink;
}

int main() {
    if (!getenv("MTL_DEBUG_LAYER")) setenv("MTL_DEBUG_LAYER", "1", 1);
    setenv("MTL_DEBUG_LAYER_ERROR_MODE", "assert", 0);
    @autoreleasepool {
        if (vsm_offscreen_attach(64, 64, 24, 8) != 0) {
            fprintf(stderr, "no context\n");
            return 1;
        }
        printf("M2 tests on %s (validation %s)\n", dev.device.name.UTF8String, getenv("MTL_DEBUG_LAYER"));
        testRoundTrips();
        testStorageBytes();
        testConversions();
        testSubUploads();
        testCube();
        testMipmaps();
        testSamplers();
        testOrdering();
        testWithRealPasses();
        testArraysAndAttachments();
        testPrivateStorageAndBuffers();
        testErrors();
        testShaders();
        finishGPU();
        if (!getenv("M2_SKIP_PERF")) measure();
        finishGPU();
        printf("M2: %d checks, %d failures; stats: in place %llu, blit %llu, early %llu, whole %llu, regrow %llu, views %llu, samplers %llu, mipgen %llu\n", checks,
               failures, (unsigned long long)gStats.inPlaceUploads, (unsigned long long)gStats.blitUploads, (unsigned long long)gStats.earlyUploads,
               (unsigned long long)gStats.wholeReplacements, (unsigned long long)gStats.reallocations, (unsigned long long)gStats.viewsCreated,
               (unsigned long long)gStats.samplersCreated, (unsigned long long)gStats.mipGenerations);
    }
    return failures ? 1 : 0;
}
