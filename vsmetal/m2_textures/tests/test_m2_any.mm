// M2 tests of the any-mod pass: glRenderbufferStorage(Multisample), glTexStorage3D,
// glTexSubImage3D, glGetTexLevelParameteriv/fv. Real modules on an offscreen context. Expected values and errors are
// Apple's GL on this Mac. Run with MTL_DEBUG_LAYER=1.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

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

static GLint rbParam(GLenum pname) {
    GLint v = -1;
    G::GetRenderbufferParameteriv(GL_RENDERBUFFER, pname, &v);
    return v;
}

static void testRenderbuffers() {
    GLuint r;
    G::GenRenderbuffers(1, &r);
    G::RenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, 4, 4);
    CHECK_ERR(GL_INVALID_OPERATION); // nothing bound
    G::BindRenderbuffer(GL_RENDERBUFFER, r);
    CHECK(rbParam(GL_RENDERBUFFER_INTERNAL_FORMAT) == GL_RGBA && rbParam(GL_RENDERBUFFER_WIDTH) == 0); // fresh
    struct Case { GLenum asked, reads; int red, depth, stencil; } cases[] = {
        {GL_RGBA8, GL_RGBA8, 8, 0, 0}, {GL_RGBA, GL_RGBA8, 8, 0, 0}, {GL_RGB8, GL_RGB8, 8, 0, 0}, {GL_RGBA16F, GL_RGBA16F, 16, 0, 0},
        {GL_R8, GL_R8, 8, 0, 0}, {GL_DEPTH_COMPONENT24, GL_DEPTH_COMPONENT24, 0, 32, 0}, {GL_DEPTH_COMPONENT, GL_DEPTH_COMPONENT24, 0, 32, 0},
        {GL_DEPTH_COMPONENT32F, GL_DEPTH_COMPONENT32F, 0, 32, 0}, {GL_DEPTH24_STENCIL8, GL_DEPTH24_STENCIL8, 0, 24, 8},
        {GL_DEPTH32F_STENCIL8, GL_DEPTH32F_STENCIL8, 0, 32, 8}, {GL_STENCIL_INDEX8, GL_STENCIL_INDEX8, 0, 0, 8},
        {GL_DEPTH_COMPONENT16, GL_DEPTH_COMPONENT16, 0, 16, 0},
    };
    for (const Case &c : cases) {
        G::RenderbufferStorage(GL_RENDERBUFFER, c.asked, 64, 32);
        CHECK_ERR(GL_NO_ERROR);
        CHECK(rbParam(GL_RENDERBUFFER_WIDTH) == 64 && rbParam(GL_RENDERBUFFER_HEIGHT) == 32 && rbParam(GL_RENDERBUFFER_SAMPLES) == 0);
        CHECK(rbParam(GL_RENDERBUFFER_INTERNAL_FORMAT) == (GLint)c.reads, "0x%x reads 0x%x", c.asked, rbParam(GL_RENDERBUFFER_INTERNAL_FORMAT));
        CHECK(rbParam(GL_RENDERBUFFER_RED_SIZE) == c.red && rbParam(GL_RENDERBUFFER_DEPTH_SIZE) == c.depth && rbParam(GL_RENDERBUFFER_STENCIL_SIZE) == c.stencil,
              "0x%x: red %d depth %d stencil %d", c.asked, rbParam(GL_RENDERBUFFER_RED_SIZE), rbParam(GL_RENDERBUFFER_DEPTH_SIZE),
              rbParam(GL_RENDERBUFFER_STENCIL_SIZE));
    }
    CHECK(rbParam(GL_RENDERBUFFER_ALPHA_SIZE) == 0);
    G::RenderbufferStorage(GL_RENDERBUFFER, GL_RGB8, 4, 4);
    CHECK(rbParam(GL_RENDERBUFFER_ALPHA_SIZE) == 0 && rbParam(GL_RENDERBUFFER_BLUE_SIZE) == 8);
    // errors
    G::RenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, 16385, 4);
    CHECK_ERR(GL_INVALID_VALUE);
    G::RenderbufferStorage(GL_RENDERBUFFER, 0x8040 /* GL_LUMINANCE8 */, 4, 4);
    CHECK_ERR(GL_INVALID_ENUM);
    G::RenderbufferStorage(GL_TEXTURE_2D, GL_RGBA8, 4, 4);
    CHECK_ERR(GL_INVALID_ENUM);
    // multisample (real 4x storage): reads 4 samples; more than 4 is an error (Apple)
    G::RenderbufferStorageMultisample(GL_RENDERBUFFER, 4, GL_RGBA8, 16, 16);
    CHECK_ERR(GL_NO_ERROR);
    CHECK(rbParam(GL_RENDERBUFFER_SAMPLES) == 4 && rbParam(GL_RENDERBUFFER_WIDTH) == 16);
    G::RenderbufferStorageMultisample(GL_RENDERBUFFER, 5, GL_RGBA8, 16, 16);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::RenderbufferStorageMultisample(GL_RENDERBUFFER, -1, GL_RGBA8, 16, 16);
    CHECK_ERR(GL_INVALID_VALUE);
    GLint junk = 0;
    G::GetRenderbufferParameteriv(GL_RENDERBUFFER, 0x1234, &junk);
    CHECK_ERR(GL_INVALID_ENUM);
    // the storage is a render target: a framebuffer with it is complete and clears read back
    GLuint f;
    G::GenFramebuffers(1, &f);
    G::BindFramebuffer(GL_FRAMEBUFFER, f);
    G::RenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, 8, 8);
    G::FramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, r);
    CHECK(G::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
    G::ClearColor(0.2f, 0.4f, 0.6f, 0.8f);
    G::Clear(GL_COLOR_BUFFER_BIT);
    uint8_t px[4] = {};
    G::ReadPixels(3, 3, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
    CHECK(px[0] == 51 && px[1] == 102 && px[2] == 153 && px[3] == 204, "%d %d %d %d", px[0], px[1], px[2], px[3]);
    // re-storage while attached: the framebuffer sees the new image
    G::RenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, 32, 32);
    G::Clear(GL_COLOR_BUFFER_BIT);
    G::ReadPixels(30, 30, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
    CHECK(px[0] == 51 && px[3] == 204);
    CHECK_ERR(GL_NO_ERROR);
    // deleting the renderbuffer detaches it from the bound framebuffer
    G::DeleteRenderbuffers(1, &r);
    CHECK(G::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_INCOMPLETE_MISSING_ATTACHMENT);
    CHECK(G::IsRenderbuffer(r) == GL_FALSE);
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    G::DeleteFramebuffers(1, &f);
    CHECK_ERR(GL_NO_ERROR);
}

static GLint lp(GLenum target, GLint level, GLenum pname) {
    GLint v = -1;
    G::GetTexLevelParameteriv(target, level, pname, &v);
    return v;
}

static void testTexStorage3DAndLevels() {
    GLuint t;
    G::GenTextures(1, &t);
    G::BindTexture(GL_TEXTURE_2D_ARRAY, t);
    G::TexStorage3D(GL_TEXTURE_2D_ARRAY, 3, GL_RGBA8, 8, 8, 4);
    CHECK_ERR(GL_NO_ERROR);
    GLint imm = 0;
    G::GetTexParameteriv(GL_TEXTURE_2D_ARRAY, GL_TEXTURE_IMMUTABLE_FORMAT, &imm);
    CHECK(imm == 1);
    CHECK(lp(GL_TEXTURE_2D_ARRAY, 2, GL_TEXTURE_WIDTH) == 2 && lp(GL_TEXTURE_2D_ARRAY, 2, GL_TEXTURE_DEPTH) == 4);
    G::TexStorage3D(GL_TEXTURE_2D_ARRAY, 1, GL_RGBA8, 8, 8, 4);
    CHECK_ERR(GL_INVALID_OPERATION); // immutable
    G::TexImage3D(GL_TEXTURE_2D_ARRAY, 0, GL_RGBA8, 8, 8, 4, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    CHECK_ERR(GL_INVALID_OPERATION);
    // glTexSubImage3D: layers 1..2 of level 0, read back with glGetTexImage
    std::vector<uint8_t> two(8 * 8 * 2 * 4);
    for (size_t i = 0; i < two.size(); i += 4) { two[i] = i < two.size() / 2 ? 10 : 20; two[i + 1] = 30; two[i + 2] = 40; two[i + 3] = 255; }
    G::TexSubImage3D(GL_TEXTURE_2D_ARRAY, 0, 0, 0, 1, 8, 8, 2, GL_RGBA, GL_UNSIGNED_BYTE, two.data());
    CHECK_ERR(GL_NO_ERROR);
    std::vector<uint8_t> all(8 * 8 * 4 * 4);
    G::GetTexImage(GL_TEXTURE_2D_ARRAY, 0, GL_RGBA, GL_UNSIGNED_BYTE, all.data());
    CHECK(all[(size_t)1 * 256] == 10 && all[(size_t)2 * 256] == 20 && all[(size_t)2 * 256 + 1] == 30, "layers %d %d", all[256], all[512]);
    G::TexSubImage3D(GL_TEXTURE_2D_ARRAY, 0, 0, 0, 3, 8, 8, 2, GL_RGBA, GL_UNSIGNED_BYTE, two.data());
    CHECK_ERR(GL_INVALID_VALUE); // past the last layer
    G::TexSubImage3D(GL_TEXTURE_2D_ARRAY, 0, 0, 0, 0, 8, 8, 1, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    CHECK_ERR(GL_NO_ERROR); // no data: nothing (Apple crashes here)
    G::TexSubImage3D(GL_TEXTURE_2D, 0, 0, 0, 0, 1, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, two.data());
    CHECK_ERR(GL_INVALID_ENUM);
    // 3D texture: storage, a sub-image in the middle of its depth
    GLuint t3;
    G::GenTextures(1, &t3);
    G::BindTexture(GL_TEXTURE_3D, t3);
    G::TexStorage3D(GL_TEXTURE_3D, 1, GL_RGBA8, 4, 4, 4);
    CHECK_ERR(GL_NO_ERROR);
    const uint8_t one[4] = {7, 8, 9, 255};
    G::TexSubImage3D(GL_TEXTURE_3D, 0, 1, 2, 3, 1, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, one);
    CHECK_ERR(GL_NO_ERROR);
    std::vector<uint8_t> vol(4 * 4 * 4 * 4);
    G::GetTexImage(GL_TEXTURE_3D, 0, GL_RGBA, GL_UNSIGNED_BYTE, vol.data());
    const uint8_t *v = &vol[(((size_t)3 * 4 + 2) * 4 + 1) * 4];
    CHECK(v[0] == 7 && v[1] == 8 && v[2] == 9, "voxel %d %d %d", v[0], v[1], v[2]);
    // TexStorage3D errors (Apple)
    GLuint t4;
    G::GenTextures(1, &t4);
    G::BindTexture(GL_TEXTURE_2D_ARRAY, t4);
    G::TexStorage3D(GL_TEXTURE_2D_ARRAY, 5, GL_RGBA8, 8, 8, 2);
    CHECK_ERR(GL_INVALID_OPERATION); // too many levels
    G::TexStorage3D(GL_TEXTURE_2D_ARRAY, 1, GL_RGBA, 8, 8, 2);
    CHECK_ERR(GL_INVALID_ENUM); // unsized
    G::TexStorage3D(GL_TEXTURE_2D, 1, GL_RGBA8, 8, 8, 2);
    CHECK_ERR(GL_INVALID_ENUM);
    G::TexStorage3D(GL_TEXTURE_2D_ARRAY, 0, GL_RGBA8, 8, 8, 2);
    CHECK_ERR(GL_INVALID_VALUE);

    // level parameters (Apple's table)
    GLuint t2;
    G::GenTextures(1, &t2);
    G::BindTexture(GL_TEXTURE_2D, t2);
    struct Case { GLenum ifmt, fmt, type, reads; int r, a, d, s; GLenum rtype, dtype; } cases[] = {
        {GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, GL_RGBA8, 8, 8, 0, 0, GL_UNSIGNED_NORMALIZED, GL_NONE},
        {GL_RGBA, GL_RGBA, GL_UNSIGNED_BYTE, GL_RGBA8, 8, 8, 0, 0, GL_UNSIGNED_NORMALIZED, GL_NONE},
        {GL_RGB, GL_RGB, GL_UNSIGNED_BYTE, GL_RGB8, 8, 0, 0, 0, GL_UNSIGNED_NORMALIZED, GL_NONE},
        {GL_RGBA16F, GL_RGBA, GL_FLOAT, GL_RGBA16F, 16, 16, 0, 0, GL_FLOAT, GL_NONE},
        {GL_RGB16F, GL_RGB, GL_FLOAT, GL_RGB16F, 16, 0, 0, 0, GL_FLOAT, GL_NONE},
        {GL_RGBA32F, GL_RGBA, GL_FLOAT, GL_RGBA32F, 32, 32, 0, 0, GL_FLOAT, GL_NONE},
        {GL_DEPTH_COMPONENT24, GL_DEPTH_COMPONENT, GL_FLOAT, GL_DEPTH_COMPONENT24, 0, 0, 32, 0, GL_NONE, GL_UNSIGNED_NORMALIZED},
        {GL_DEPTH_COMPONENT32, GL_DEPTH_COMPONENT, GL_FLOAT, GL_DEPTH_COMPONENT24, 0, 0, 32, 0, GL_NONE, GL_UNSIGNED_NORMALIZED},
        {GL_DEPTH_COMPONENT32F, GL_DEPTH_COMPONENT, GL_FLOAT, GL_DEPTH_COMPONENT32F, 0, 0, 32, 0, GL_NONE, GL_FLOAT},
        {GL_DEPTH_COMPONENT, GL_DEPTH_COMPONENT, GL_FLOAT, GL_DEPTH_COMPONENT32F, 0, 0, 32, 0, GL_NONE, GL_FLOAT},
        {GL_R16F, GL_RED, GL_FLOAT, GL_R16F, 16, 0, 0, 0, GL_FLOAT, GL_NONE},
        {GL_RGBA16, GL_RGBA, GL_UNSIGNED_SHORT, GL_RGBA16, 16, 16, 0, 0, GL_UNSIGNED_NORMALIZED, GL_NONE},
        {GL_RGBA, GL_RGBA, GL_FLOAT, GL_RGBA32F, 32, 32, 0, 0, GL_FLOAT, GL_NONE},
    };
    for (const Case &c : cases) {
        G::TexImage2D(GL_TEXTURE_2D, 0, (GLint)c.ifmt, 8, 4, 0, c.fmt, c.type, nullptr);
        CHECK_ERR(GL_NO_ERROR);
        CHECK(lp(GL_TEXTURE_2D, 0, GL_TEXTURE_WIDTH) == 8 && lp(GL_TEXTURE_2D, 0, GL_TEXTURE_HEIGHT) == 4 && lp(GL_TEXTURE_2D, 0, GL_TEXTURE_DEPTH) == 1);
        CHECK(lp(GL_TEXTURE_2D, 0, GL_TEXTURE_INTERNAL_FORMAT) == (GLint)c.reads, "0x%x reads 0x%x", c.ifmt, lp(GL_TEXTURE_2D, 0, GL_TEXTURE_INTERNAL_FORMAT));
        CHECK(lp(GL_TEXTURE_2D, 0, GL_TEXTURE_RED_SIZE) == c.r && lp(GL_TEXTURE_2D, 0, GL_TEXTURE_ALPHA_SIZE) == c.a &&
                  lp(GL_TEXTURE_2D, 0, GL_TEXTURE_DEPTH_SIZE) == c.d && lp(GL_TEXTURE_2D, 0, GL_TEXTURE_STENCIL_SIZE) == c.s,
              "0x%x: r %d a %d d %d", c.ifmt, lp(GL_TEXTURE_2D, 0, GL_TEXTURE_RED_SIZE), lp(GL_TEXTURE_2D, 0, GL_TEXTURE_ALPHA_SIZE),
              lp(GL_TEXTURE_2D, 0, GL_TEXTURE_DEPTH_SIZE));
        CHECK(lp(GL_TEXTURE_2D, 0, GL_TEXTURE_RED_TYPE) == (GLint)c.rtype && lp(GL_TEXTURE_2D, 0, GL_TEXTURE_DEPTH_TYPE) == (GLint)c.dtype,
              "0x%x: rtype 0x%x dtype 0x%x", c.ifmt, lp(GL_TEXTURE_2D, 0, GL_TEXTURE_RED_TYPE), lp(GL_TEXTURE_2D, 0, GL_TEXTURE_DEPTH_TYPE));
        CHECK(lp(GL_TEXTURE_2D, 0, GL_TEXTURE_COMPRESSED) == 0 && lp(GL_TEXTURE_2D, 0, GL_TEXTURE_SAMPLES) == 0 && lp(GL_TEXTURE_2D, 0, GL_TEXTURE_SHARED_SIZE) == 0);
    }
    // an undefined level: width 0, the texture's format (Apple), no error
    CHECK(lp(GL_TEXTURE_2D, 1, GL_TEXTURE_WIDTH) == 0);
    CHECK_ERR(GL_NO_ERROR);
    GLfloat fw = -1;
    G::GetTexLevelParameterfv(GL_TEXTURE_2D, 0, GL_TEXTURE_WIDTH, &fw);
    CHECK(fw == 8.0f);
    lp(GL_TEXTURE_2D, 15, GL_TEXTURE_WIDTH);
    CHECK_ERR(GL_INVALID_VALUE);
    lp(GL_TEXTURE_2D, -1, GL_TEXTURE_WIDTH);
    CHECK_ERR(GL_INVALID_VALUE);
    lp(GL_TEXTURE_CUBE_MAP, 0, GL_TEXTURE_WIDTH);
    CHECK_ERR(GL_INVALID_ENUM); // a face is needed
    lp(GL_TEXTURE_2D, 0, 0x1234);
    CHECK_ERR(GL_INVALID_ENUM);
    lp(GL_TEXTURE_2D, 0, GL_TEXTURE_COMPRESSED_IMAGE_SIZE);
    CHECK_ERR(GL_INVALID_OPERATION);
    GLuint ts[4] = {t, t2, t3, t4};
    G::DeleteTextures(4, ts);
    CHECK_ERR(GL_NO_ERROR);
}

int main() {
    @autoreleasepool {
        if (vsm_offscreen_attach(64, 64, 24, 8) != 0) {
            fprintf(stderr, "vsm_offscreen_attach failed\n");
            return 1;
        }
        G::GetError();
        testRenderbuffers();
        testTexStorage3DAndLevels();
        CHECK_ERR(GL_NO_ERROR);
        vsm_context_shutdown();
        printf("test_m2_any: %d checks, %d failures\n", gChecks, gFail);
        return gFail ? 1 : 0;
    }
}
