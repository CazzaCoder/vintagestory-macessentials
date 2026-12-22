// M2 tests of the second any-mod pass: texture swizzle views and the formats M2 used to
// refuse. Real modules on an offscreen context. Expected values are Apple's GL on this Mac.
// Run with MTL_DEBUG_LAYER=1.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

#include "vsm/modules.h"
#include "vsm_entrypoints.h"
#include "vsmetal.h"

using namespace vsm;
namespace G = vsm::gl;

static int gFail = 0, gChecks = 0;
#define CHECK(c, ...)                                                                                                \
    do {                                                                                                             \
        gChecks++;                                                                                                   \
        if (!(c)) {                                                                                                  \
            gFail++;                                                                                                 \
            fprintf(stderr, "FAIL %s:%d: %s: ", __FILE__, __LINE__, #c);                                             \
            fprintf(stderr, "" __VA_ARGS__);                                                                         \
            fprintf(stderr, "\n");                                                                                   \
        }                                                                                                            \
    } while (0)
#define CHECK_ERR(e)                                                                                                 \
    do {                                                                                                             \
        GLenum err_ = G::GetError();                                                                                 \
        CHECK(err_ == (GLenum)(e), "GL error 0x%x, expected 0x%x", err_, (unsigned)(e));                             \
    } while (0)


static bool same(MTLTextureSwizzleChannels a, MTLTextureSwizzleChannels b) {
    return a.red == b.red && a.green == b.green && a.blue == b.blue && a.alpha == b.alpha;
}
static MTLTextureSwizzleChannels sw(MTLTextureSwizzle r, MTLTextureSwizzle g, MTLTextureSwizzle b, MTLTextureSwizzle a) {
    return MTLTextureSwizzleChannelsMake(r, g, b, a);
}
static const MTLTextureSwizzleChannels kIdentity = {MTLTextureSwizzleRed, MTLTextureSwizzleGreen, MTLTextureSwizzleBlue, MTLTextureSwizzleAlpha};

// GL_TEXTURE_SWIZZLE_* -> the sampling view's MTLTextureSwizzleChannels (core texparam.mm + M2 sampling.mm).
static void testSwizzleViews() {
    GLuint tex[3];
    G::GenTextures(3, tex);
    const uint8_t px[4] = {1, 2, 3, 4};
    // RGBA8
    G::BindTexture(GL_TEXTURE_2D, tex[0]);
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, px);
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    Texture *t = g.textures.get(tex[0]);
    id<MTLTexture> a = m2::textureForSampling(t, nullptr, m2::SampleAs::Color);
    CHECK(a == t->mtl, "identity samples the storage itself");
    const GLint abgr[4] = {GL_ALPHA, GL_BLUE, GL_GREEN, GL_RED};
    G::TexParameteriv(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_RGBA, abgr);
    CHECK_ERR(GL_NO_ERROR);
    id<MTLTexture> b = m2::textureForSampling(t, nullptr, m2::SampleAs::Color);
    CHECK(b && b != t->mtl && same(b.swizzle, sw(MTLTextureSwizzleAlpha, MTLTextureSwizzleBlue, MTLTextureSwizzleGreen, MTLTextureSwizzleRed)));
    CHECK(m2::textureForSampling(t, nullptr, m2::SampleAs::Color) == b, "cached while nothing changes");
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_G, GL_ZERO);
    id<MTLTexture> c = m2::textureForSampling(t, nullptr, m2::SampleAs::Color);
    CHECK(c != b && same(c.swizzle, sw(MTLTextureSwizzleAlpha, MTLTextureSwizzleZero, MTLTextureSwizzleGreen, MTLTextureSwizzleRed)));
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_G, GL_ZERO); // no change: same view
    CHECK(m2::textureForSampling(t, nullptr, m2::SampleAs::Color) == c);
    const GLint ident[4] = {GL_RED, GL_GREEN, GL_BLUE, GL_ALPHA};
    G::TexParameteriv(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_RGBA, ident);
    CHECK(m2::textureForSampling(t, nullptr, m2::SampleAs::Color) == t->mtl, "back to the storage");
    // Re-specifying the storage keeps the swizzle (texture state), and the view follows the new storage.
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_R, GL_ONE);
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 2, 2, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    id<MTLTexture> d = m2::textureForSampling(t, nullptr, m2::SampleAs::Color);
    CHECK(d && d.width == 2 && d.swizzle.red == MTLTextureSwizzleOne);
    // RGB8 (alpha is one): GL's ALPHA source reads 1
    G::BindTexture(GL_TEXTURE_2D, tex[1]);
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_RGB8, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, px);
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_R, GL_ALPHA);
    Texture *t1 = g.textures.get(tex[1]);
    id<MTLTexture> e = m2::textureForSampling(t1, nullptr, m2::SampleAs::Color);
    CHECK(e && same(e.swizzle, sw(MTLTextureSwizzleOne, MTLTextureSwizzleGreen, MTLTextureSwizzleBlue, MTLTextureSwizzleOne)));
    // Depth: GL reads (d, 0, 0, 1); Metal's depth texel is (d, d, d, 1), so even identity samples through a view
    G::BindTexture(GL_TEXTURE_2D, tex[2]);
    const float dv = 0.5f;
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT32F, 1, 1, 0, GL_DEPTH_COMPONENT, GL_FLOAT, &dv);
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    Texture *t2 = g.textures.get(tex[2]);
    id<MTLTexture> f = m2::textureForSampling(t2, nullptr, m2::SampleAs::Color);
    CHECK(f && same(f.swizzle, sw(MTLTextureSwizzleRed, MTLTextureSwizzleZero, MTLTextureSwizzleZero, MTLTextureSwizzleOne)));
    CHECK(!same(f.swizzle, kIdentity));
    G::DeleteTextures(3, tex);
    CHECK_ERR(GL_NO_ERROR);
}

// Integer formats (measured): Apple's errors, saturating conversions both ways,
// completeness with filters, the sampler-class check.
static void testIntegerFormats() {
    GLuint t;
    G::GenTextures(1, &t);
    G::BindTexture(GL_TEXTURE_2D, t);
    const uint8_t b4[4] = {1, 2, 3, 4};
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8UI, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, b4);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 1, 1, 0, GL_RGBA_INTEGER, GL_UNSIGNED_BYTE, b4);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8UI, 1, 1, 0, GL_RGBA_INTEGER, GL_FLOAT, b4);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8UI, 1, 1, 0, GL_BGRA_INTEGER, GL_UNSIGNED_BYTE, b4);
    CHECK_ERR(GL_NO_ERROR);
    G::TexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, b4);
    CHECK_ERR(GL_INVALID_OPERATION);
    Texture *tx = g.textures.get(t);
    CHECK(tx->mtlFormat == MTLPixelFormatRGBA8Uint);
    uint8_t ub[4] = {};
    G::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA_INTEGER, GL_UNSIGNED_BYTE, ub);
    CHECK(ub[0] == 3 && ub[1] == 2 && ub[2] == 1 && ub[3] == 4, "BGRA_INTEGER upload reads %u %u %u %u", ub[0], ub[1], ub[2], ub[3]);
    G::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_UNSIGNED_BYTE, ub);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::GenerateMipmap(GL_TEXTURE_2D); // Apple: no error
    CHECK_ERR(GL_NO_ERROR);
    struct Up { GLenum ifmt, fmt, type; int32_t in[4]; int32_t asInt[4]; uint32_t asUint[4]; } ups[] = {
        {GL_RGBA8UI, GL_RGBA_INTEGER, GL_UNSIGNED_INT, {5, 300, 70000, -1}, {5, 255, 255, 255}, {5, 255, 255, 255}},
        {GL_RGBA8I, GL_RGBA_INTEGER, GL_INT, {-5, 300, -300, 127}, {-5, 127, -128, 127}, {0, 127, 0, 127}},
        {GL_RGBA16UI, GL_RGBA_INTEGER, GL_INT, {-5, 1000, 70000, 65535}, {0, 1000, 65535, 65535}, {0, 1000, 65535, 65535}},
        {GL_RGB32UI, GL_RGB_INTEGER, GL_UNSIGNED_INT, {7, 8, 9, 0}, {7, 8, 9, 1}, {7, 8, 9, 1}},
        {GL_R32I, GL_RGBA_INTEGER, GL_INT, {-9, 8, 7, 6}, {-9, 0, 0, 1}, {0, 0, 0, 1}},
    };
    for (const Up &u : ups) {
        G::TexImage2D(GL_TEXTURE_2D, 0, u.ifmt, 1, 1, 0, u.fmt, u.type, u.in);
        CHECK_ERR(GL_NO_ERROR);
        int32_t oi[4] = {-77, -77, -77, -77};
        uint32_t ou[4] = {};
        G::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA_INTEGER, GL_INT, oi);
        G::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA_INTEGER, GL_UNSIGNED_INT, ou);
        CHECK(!memcmp(oi, u.asInt, 16) && !memcmp(ou, u.asUint, 16), "0x%x: int %d %d %d %d, uint %u %u %u %u", u.ifmt, oi[0], oi[1], oi[2], oi[3], ou[0], ou[1], ou[2], ou[3]);
    }
    // completeness and class
    const uint32_t uv[4] = {11, 22, 33, 44};
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA32UI, 1, 1, 0, GL_RGBA_INTEGER, GL_UNSIGNED_INT, uv);
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    tx = g.textures.get(t);
    CHECK(m2::textureForSampling(tx, nullptr, m2::SampleAs::Uint) == nil, "default LINEAR magnification: incomplete");
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    CHECK(m2::textureForSampling(tx, nullptr, m2::SampleAs::Uint) != nil);
    CHECK(m2::textureForSampling(tx, nullptr, m2::SampleAs::Int) == nil, "isampler on an unsigned texture: fallback");
    CHECK(m2::textureForSampling(tx, nullptr, m2::SampleAs::Color) == nil, "sampler2D on an integer texture: fallback");
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    CHECK(m2::textureForSampling(tx, nullptr, m2::SampleAs::Uint) == nil, "LINEAR magnification: incomplete");
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST_MIPMAP_NEAREST); // allowed for integer textures (1x1: complete)
    CHECK(m2::textureForSampling(tx, nullptr, m2::SampleAs::Uint) != nil);
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR_MIPMAP_NEAREST);
    CHECK(m2::textureForSampling(tx, nullptr, m2::SampleAs::Uint) == nil, "LINEAR minification: incomplete");
    id<MTLTexture> fb = m2::fallbackTexture(GL_TEXTURE_2D, m2::SampleAs::Uint);
    CHECK(fb && fb.pixelFormat == MTLPixelFormatRGBA8Uint);
    // renderbuffer storage
    GLuint r;
    G::GenRenderbuffers(1, &r);
    G::BindRenderbuffer(GL_RENDERBUFFER, r);
    G::RenderbufferStorage(GL_RENDERBUFFER, GL_R32UI, 4, 4);
    CHECK_ERR(GL_NO_ERROR);
    G::DeleteRenderbuffers(1, &r);
    G::DeleteTextures(1, &t);
    CHECK_ERR(GL_NO_ERROR);
}

// sRGB (measured): raw bytes in and out, decoded by sampling, encoded only when rendered
// with GL_FRAMEBUFFER_SRGB on.
static void testSrgb() {
    GLuint t;
    G::GenTextures(1, &t);
    G::BindTexture(GL_TEXTURE_2D, t);
    const uint8_t px[4] = {64, 128, 188, 100};
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_SRGB8_ALPHA8, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, px);
    CHECK_ERR(GL_NO_ERROR);
    uint8_t back[4] = {};
    G::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_UNSIGNED_BYTE, back);
    CHECK(!memcmp(back, px, 4), "raw readback %u %u %u %u", back[0], back[1], back[2], back[3]);
    const float f[4] = {0.25f, 0.5f, 0.75f, 0.4f};
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_SRGB8_ALPHA8, 1, 1, 0, GL_RGBA, GL_FLOAT, f); // no encoding: 64 128 191 102
    G::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_UNSIGNED_BYTE, back);
    CHECK(back[0] == 64 && back[1] == 128 && back[2] == 191 && back[3] == 102, "float upload %u %u %u %u", back[0], back[1], back[2], back[3]);
    Texture *tx = g.textures.get(t);
    CHECK(tx->mtlFormat == MTLPixelFormatRGBA8Unorm);
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    id<MTLTexture> v = m2::textureForSampling(tx, nullptr, m2::SampleAs::Color);
    CHECK(v && v.pixelFormat == MTLPixelFormatRGBA8Unorm_sRGB, "sampled through an sRGB view");
    m2::AttachmentTarget at = m2::attachmentTarget(tx, 0, 0);
    CHECK(at.texture == tx->mtl && at.format == MTLPixelFormatRGBA8Unorm && !at.renderView, "FRAMEBUFFER_SRGB off: raw storage");
    g.framebufferSrgb = true;
    at = m2::attachmentTarget(tx, 0, 0);
    CHECK(at.texture == tx->mtl && at.format == MTLPixelFormatRGBA8Unorm_sRGB && at.renderView && at.renderView.pixelFormat == MTLPixelFormatRGBA8Unorm_sRGB,
          "FRAMEBUFFER_SRGB on: an sRGB view to render through");
    m2::AttachmentTarget at2 = m2::attachmentTarget(tx, 0, 0);
    CHECK(at2.renderView == at.renderView, "the view is cached");
    g.framebufferSrgb = false;
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_SRGB, 1, 1, 0, GL_RGB, GL_UNSIGNED_BYTE, px); // unsized: SRGB8
    CHECK_ERR(GL_NO_ERROR);
    tx = g.textures.get(t);
    CHECK(tx->alphaIsOne && tx->mtlFormat == MTLPixelFormatRGBA8Unorm);
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_SRGB_ALPHA, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, px);
    CHECK_ERR(GL_NO_ERROR);
    G::TexStorage2D(GL_TEXTURE_2D, 1, GL_SRGB, 1, 1); // TexStorage takes sized formats only
    CHECK_ERR(GL_INVALID_ENUM);
    GLuint r;
    G::GenRenderbuffers(1, &r);
    G::BindRenderbuffer(GL_RENDERBUFFER, r);
    G::RenderbufferStorage(GL_RENDERBUFFER, GL_SRGB8_ALPHA8, 4, 4);
    CHECK_ERR(GL_NO_ERROR);
    G::DeleteRenderbuffers(1, &r);
    G::DeleteTextures(1, &t);
}

// Packed formats and types: Apple's numbers from measured.
static bool nearf(float a, float b) { return a == b || (isinf(a) && isinf(b)) || fabsf(a - b) <= 2e-6f * fmaxf(1.f, fabsf(b)); }
static void testPacked() {
    GLuint t;
    G::GenTextures(1, &t);
    G::BindTexture(GL_TEXTURE_2D, t);
    G::PixelStorei(GL_UNPACK_ALIGNMENT, 1);
    G::PixelStorei(GL_PACK_ALIGNMENT, 1);
    const uint8_t px[16] = {200, 100, 50, 180, 255, 0, 128, 64, 17, 34, 51, 68, 1, 2, 3, 4};
    struct U { GLenum f; uint8_t back[16]; } ups[] = {
        {GL_RGB565, {206, 101, 49, 255, 255, 0, 132, 255, 16, 32, 49, 255, 0, 0, 0, 255}},
        {GL_RGBA4, {204, 102, 51, 187, 255, 0, 136, 68, 17, 34, 51, 68, 0, 0, 0, 0}},
        {GL_RGB5_A1, {206, 99, 49, 255, 255, 0, 132, 0, 16, 33, 49, 0, 0, 0, 0, 0}},
        {GL_R11F_G11F_B10F, {199, 100, 50, 255, 255, 0, 128, 255, 17, 34, 51, 255, 1, 2, 3, 255}},
        {GL_RGB9_E5, {200, 100, 50, 255, 255, 0, 128, 255, 17, 34, 51, 255, 1, 2, 3, 255}},
        {GL_RGB10_A2, {200, 100, 50, 170, 255, 0, 128, 85, 17, 34, 51, 85, 1, 2, 3, 0}},
        {GL_RGB10, {200, 100, 50, 255, 255, 0, 128, 255, 17, 34, 51, 255, 1, 2, 3, 255}},
        {GL_RGB5, {206, 101, 49, 255, 255, 0, 132, 255, 16, 32, 49, 255, 0, 0, 0, 255}},
    };
    for (const U &u : ups) {
        G::TexImage2D(GL_TEXTURE_2D, 0, u.f, 4, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, px);
        CHECK_ERR(GL_NO_ERROR);
        uint8_t o[16] = {};
        G::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_UNSIGNED_BYTE, o);
        CHECK(!memcmp(o, u.back, 16), "0x%x: %u %u %u %u  %u %u %u %u  %u %u %u %u  %u %u %u %u", u.f, o[0], o[1], o[2], o[3], o[4], o[5], o[6], o[7], o[8],
              o[9], o[10], o[11], o[12], o[13], o[14], o[15]);
    }
    const float hf[8] = {1.0f / 3, 70000.0f, -2.0f, 0.5f, 1e-6f, 3.0f, 65000.0f, 1.0f};
    struct FU { GLenum f; float back[8]; } fups[] = {
        {GL_RGB565, {0.3225806f, 1, 0, 1, 0, 1, 1, 1}},
        {GL_RGBA4, {0.3333333f, 1, 0, 0.5333334f, 0, 1, 1, 1}},
        {GL_R11F_G11F_B10F, {0.3320312f, INFINITY, 0, 1, 0, 3, 64512, 1}},
        {GL_RGB9_E5, {0, 65408, 0, 1, 0, 0, 65024, 1}},
        {GL_RGB10_A2, {0.3333333f, 1, 0, 0.6666667f, 0, 1, 1, 1}},
    };
    for (const FU &u : fups) {
        G::TexImage2D(GL_TEXTURE_2D, 0, u.f, 2, 1, 0, GL_RGBA, GL_FLOAT, hf);
        float o[8] = {};
        G::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_FLOAT, o);
        bool ok = true;
        for (int i = 0; i < 8; i++) ok = ok && nearf(o[i], u.back[i]);
        CHECK(ok, "0x%x float: %g %g %g %g | %g %g %g %g", u.f, o[0], o[1], o[2], o[3], o[4], o[5], o[6], o[7]);
    }
    // RGB10_A2UI: saturating to the field widths
    const uint32_t pu[16] = {200, 100, 50, 3, 1023, 0, 1500, 7, 1, 2, 3, 1, 0, 0, 0, 0};
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_RGB10_A2UI, 4, 1, 0, GL_RGBA_INTEGER, GL_UNSIGNED_INT, pu);
    CHECK_ERR(GL_NO_ERROR);
    uint32_t ou[16] = {};
    G::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA_INTEGER, GL_UNSIGNED_INT, ou);
    const uint32_t wantU[16] = {200, 100, 50, 3, 1023, 0, 1023, 3, 1, 2, 3, 1, 0, 0, 0, 0};
    CHECK(!memcmp(ou, wantU, sizeof wantU), "RGB10_A2UI %u %u %u %u %u %u %u %u", ou[0], ou[1], ou[2], ou[3], ou[4], ou[5], ou[6], ou[7]);
    uint32_t pk[4] = {};
    G::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA_INTEGER, GL_UNSIGNED_INT_2_10_10_10_REV, pk);
    CHECK(pk[0] == 0xc32190c8u && pk[1] == 0xfff003ffu && pk[2] == 0x40300801u, "RGB10_A2UI packed %08x %08x %08x", pk[0], pk[1], pk[2]);
    // packed client types
    struct T { GLenum type, fmt, ifmt; uint32_t v; float want[4]; GLenum err; } ts[] = {
        {GL_UNSIGNED_BYTE_3_3_2, GL_RGB, GL_RGBA8, 0xB5, {0.7137255f, 0.7137255f, 0.3333333f, 1}, 0},
        {GL_UNSIGNED_BYTE_2_3_3_REV, GL_RGB, GL_RGBA8, 0xB5, {0.7137255f, 0.8588236f, 0.6666667f, 1}, 0},
        {GL_UNSIGNED_SHORT_5_6_5, GL_RGB, GL_RGBA8, 0xA5F3, {0.6470588f, 0.7450981f, 0.6117647f, 1}, 0},
        {GL_UNSIGNED_SHORT_5_6_5_REV, GL_RGB, GL_RGBA8, 0xA5F3, {0.6117647f, 0.7450981f, 0.6470588f, 1}, 0},
        {GL_UNSIGNED_SHORT_5_6_5, GL_RGBA, GL_RGBA8, 0xA5F3, {}, GL_INVALID_OPERATION},
        {GL_UNSIGNED_SHORT_5_6_5, GL_BGR, GL_RGBA8, 0xA5F3, {}, GL_INVALID_OPERATION}, // Apple refuses BGR with 5_6_5
        {GL_UNSIGNED_SHORT_4_4_4_4, GL_RGBA, GL_RGBA8, 0x1E9C, {0.06666667f, 0.9333334f, 0.6f, 0.8000001f}, 0},
        {GL_UNSIGNED_SHORT_4_4_4_4_REV, GL_RGBA, GL_RGBA8, 0x1E9C, {0.8000001f, 0.6f, 0.9333334f, 0.06666667f}, 0},
        {GL_UNSIGNED_SHORT_4_4_4_4, GL_BGRA, GL_RGBA8, 0x1E9C, {0.6f, 0.9333334f, 0.06666667f, 0.8000001f}, 0},
        {GL_UNSIGNED_SHORT_4_4_4_4, GL_RGB, GL_RGBA8, 0x1E9C, {}, GL_INVALID_OPERATION},
        {GL_UNSIGNED_SHORT_5_5_5_1, GL_RGBA, GL_RGBA8, 0x8A53, {0.5490196f, 0.2901961f, 0.2901961f, 1}, 0},
        {GL_UNSIGNED_SHORT_1_5_5_5_REV, GL_RGBA, GL_RGBA8, 0x8A53, {0.6117647f, 0.5803922f, 0.0627451f, 1}, 0},
        {GL_UNSIGNED_SHORT_1_5_5_5_REV, GL_BGRA, GL_RGBA8, 0x8A53, {0.0627451f, 0.5803922f, 0.6117647f, 1}, 0},
        {GL_UNSIGNED_INT_10_10_10_2, GL_RGBA, GL_RGBA16, 0x8123456B, {0.5044022f, 0.5513237f, 0.3382162f, 1}, 0},
        {GL_UNSIGNED_INT_2_10_10_10_REV, GL_RGBA, GL_RGBA16, 0x8123456B, {0.3548333f, 0.204303f, 0.01759365f, 0.6666667f}, 0},
        {GL_UNSIGNED_INT_5_9_9_9_REV, GL_RGB, GL_RGBA32F, 0x8000C180u, {1.5f, 0.375f, 0, 1}, 0},
        {GL_UNSIGNED_SHORT_5_6_5, GL_RGB, GL_RGB565, 0xA5F3, {0.6451613f, 0.7460318f, 0.6129032f, 1}, 0},
        {GL_UNSIGNED_SHORT_5_5_5_1, GL_RGBA, GL_RGB5_A1, 0x8A53, {0.5483871f, 0.2903226f, 0.2903226f, 1}, 0},
        {GL_UNSIGNED_INT_2_10_10_10_REV, GL_RGBA, GL_RGB10_A2, 0x8123456B, {0.3548387f, 0.2043011f, 0.01759531f, 0.6666667f}, 0},
    };
    for (const T &x : ts) {
        G::TexImage2D(GL_TEXTURE_2D, 0, x.ifmt, 1, 1, 0, x.fmt, x.type, &x.v);
        GLenum e = G::GetError();
        CHECK(e == x.err, "type 0x%x format 0x%x: error 0x%x", x.type, x.fmt, e);
        if (e) continue;
        float o[4] = {};
        G::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_FLOAT, o);
        CHECK(nearf(o[0], x.want[0]) && nearf(o[1], x.want[1]) && nearf(o[2], x.want[2]) && nearf(o[3], x.want[3]), "type 0x%x into 0x%x: %.7g %.7g %.7g %.7g",
              x.type, x.ifmt, o[0], o[1], o[2], o[3]);
        uint32_t back = 0;
        G::GetTexImage(GL_TEXTURE_2D, 0, x.fmt, x.type, &back);
        CHECK(back == x.v, "type 0x%x same-type readback %x", x.type, back);
    }
    uint32_t v = 0x8123456B;
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA16UI, 1, 1, 0, GL_RGBA_INTEGER, GL_UNSIGNED_INT_2_10_10_10_REV, &v);
    G::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA_INTEGER, GL_UNSIGNED_INT, ou);
    CHECK(ou[0] == 363 && ou[1] == 209 && ou[2] == 18 && ou[3] == 2, "2_10_10_10_REV integer %u %u %u %u", ou[0], ou[1], ou[2], ou[3]);
    // RGBA8 storage read back as packed types (glGetTexImage; M7 does the same for glReadPixels)
    const uint8_t one[4] = {200, 100, 50, 180};
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, one);
    struct R { GLenum type, fmt; uint32_t want; } rs[] = {
        {GL_UNSIGNED_SHORT_5_6_5, GL_RGB, 0xcb26}, {GL_UNSIGNED_SHORT_4_4_4_4, GL_RGBA, 0xc63b}, {GL_UNSIGNED_SHORT_1_5_5_5_REV, GL_BGRA, 0xe586},
        {GL_UNSIGNED_INT_2_10_10_10_REV, GL_RGBA, 0x8c964722}, {GL_UNSIGNED_BYTE_3_3_2, GL_RGB, 0xcc}, {GL_UNSIGNED_INT_10F_11F_11F_REV, GL_RGB, 0x649b23a4},
        {GL_UNSIGNED_INT_5_9_9_9_REV, GL_RGB, 0x79919392},
    };
    for (const R &r : rs) {
        uint32_t o = 0;
        G::GetTexImage(GL_TEXTURE_2D, 0, r.fmt, r.type, &o);
        CHECK(o == r.want, "RGBA8 as type 0x%x: %08x, Apple %08x", r.type, o, r.want);
    }
    GLuint rb;
    G::GenRenderbuffers(1, &rb);
    G::BindRenderbuffer(GL_RENDERBUFFER, rb);
    G::RenderbufferStorage(GL_RENDERBUFFER, GL_R11F_G11F_B10F, 4, 4);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::RenderbufferStorage(GL_RENDERBUFFER, GL_RGB565, 4, 4);
    CHECK_ERR(GL_NO_ERROR);
    G::DeleteRenderbuffers(1, &rb);
    G::PixelStorei(GL_UNPACK_ALIGNMENT, 4);
    G::PixelStorei(GL_PACK_ALIGNMENT, 4);
    G::DeleteTextures(1, &t);
}

// Depth-stencil data (measured).
static void testDepthStencilData() {
    GLuint t;
    G::GenTextures(1, &t);
    G::BindTexture(GL_TEXTURE_2D, t);
    const uint32_t d24[4] = {(0x123456u << 8) | 0x7F, (0xFFFFFFu << 8) | 0x01, (0x000001u << 8) | 0xFE, (0x800000u << 8) | 0x80};
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH24_STENCIL8, 2, 2, 0, GL_DEPTH_STENCIL, GL_UNSIGNED_INT, d24);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 2, 2, 0, GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, d24);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH24_STENCIL8, 2, 2, 0, GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, d24);
    CHECK_ERR(GL_NO_ERROR);
    uint32_t o[4] = {};
    G::GetTexImage(GL_TEXTURE_2D, 0, GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, o);
    CHECK(!memcmp(o, d24, 16), "24_8 round trip %08x %08x %08x %08x", o[0], o[1], o[2], o[3]);
    float f[4] = {};
    G::GetTexImage(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT, GL_FLOAT, f);
    CHECK(f[0] == 0.0711110905f && f[1] == 1.0f && f[2] == 5.96046519e-08f && f[3] == 0.50000006f, "depth %.9g %.9g %.9g %.9g", f[0], f[1], f[2], f[3]);
    uint8_t st[4];
    G::GetTexImage(GL_TEXTURE_2D, 0, GL_STENCIL_INDEX, GL_UNSIGNED_BYTE, st);
    CHECK_ERR(GL_INVALID_ENUM);
    const uint32_t one = (0xABCDEFu << 8) | 0x5A;
    const float quarter = 0.25f;
    G::TexSubImage2D(GL_TEXTURE_2D, 0, 1, 1, 1, 1, GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, &one);
    G::TexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 1, 1, GL_DEPTH_COMPONENT, GL_FLOAT, &quarter);
    G::GetTexImage(GL_TEXTURE_2D, 0, GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, o);
    CHECK(o[0] == 0x3fffff00u && o[1] == 0xffffff01u && o[2] == 0x000001feu && o[3] == 0xabcdef5au, "sub-uploads %08x %08x %08x %08x", o[0], o[1], o[2], o[3]);
    struct F8 { float d; uint32_t s; } f8[4] = {{0.25f, 0x11}, {2.0f, 0xFF22}, {-1.0f, 0x33}, {0.7f, 0xABCDEF44}}, g8[4];
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH32F_STENCIL8, 2, 2, 0, GL_DEPTH_STENCIL, GL_FLOAT_32_UNSIGNED_INT_24_8_REV, f8);
    CHECK_ERR(GL_NO_ERROR);
    memset(g8, 0xEE, sizeof g8);
    G::GetTexImage(GL_TEXTURE_2D, 0, GL_DEPTH_STENCIL, GL_FLOAT_32_UNSIGNED_INT_24_8_REV, g8);
    CHECK(g8[0].d == 0.25f && g8[0].s == 0x11 && g8[1].d == 1.0f && g8[1].s == 0x22 && g8[2].d == 0.0f && g8[2].s == 0x33 && g8[3].d == 0.7f && g8[3].s == 0x44,
          "D32FS8 round trip");
    G::GetTexImage(GL_TEXTURE_2D, 0, GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, o);
    CHECK(o[0] == 0x3fffff11u && o[1] == 0xffffff22u && o[2] == 0x00000033u && o[3] == 0xb3333244u, "D32FS8 as 24_8 %08x %08x %08x %08x", o[0], o[1], o[2], o[3]);
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT24, 2, 2, 0, GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, d24); // Apple: accepted, depth used
    CHECK_ERR(GL_NO_ERROR);
    G::GetTexImage(GL_TEXTURE_2D, 0, GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, o); // no stencil to read
    CHECK_ERR(GL_INVALID_OPERATION);
    G::DeleteTextures(1, &t);
}

int main() {
    @autoreleasepool {
        if (vsm_offscreen_attach(64, 64, 24, 8) != 0) {
            fprintf(stderr, "vsm_offscreen_attach failed\n");
            return 1;
        }
        G::GetError();
        testSwizzleViews();
        testIntegerFormats();
        testSrgb();
        testPacked();
        testDepthStencilData();
        CHECK_ERR(GL_NO_ERROR);
        vsm_context_shutdown();
        printf("test_m2_any2: %d checks, %d failures\n", gChecks, gFail);
        return gFail ? 1 : 0;
    }
}
