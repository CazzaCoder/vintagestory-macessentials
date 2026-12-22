// M3 tests of the any-mod pass: glBlitFramebuffer (scaled, mirrored, LINEAR, depth,
// into framebuffer 0, scissored, errors), glCopyTexSubImage2D/3D, glCopyTexImage2D, glClearBufferfi/iv. Real M1-M7 on
// an offscreen context; images read back with glReadPixels / glGetTexImage. Expected errors are Apple's GL on this
// Mac. Run with MTL_DEBUG_LAYER=1 MTL_SHADER_VALIDATION=1.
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

constexpr int W = 64, H = 64;

struct Px { int r, g, b, a; };
static Px readPx(int x, int y) {
    uint8_t p[4] = {};
    G::ReadPixels(x, y, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, p);
    return Px{p[0], p[1], p[2], p[3]};
}
static bool near(Px p, int r, int g, int b, int a = 255, int tol = 1) {
    return std::abs(p.r - r) <= tol && std::abs(p.g - g) <= tol && std::abs(p.b - b) <= tol && std::abs(p.a - a) <= tol;
}
#define CHECK_PX(x, y, R_, G_, B_, A_)                                                                              \
    do {                                                                                                             \
        Px p_ = readPx((x), (y));                                                                                    \
        CHECK(near(p_, (R_), (G_), (B_), (A_)), "pixel (%d,%d) = (%d,%d,%d,%d), expected (%d,%d,%d,%d)", (x), (y), p_.r, p_.g, p_.b, \
              p_.a, (R_), (G_), (B_), (A_));                                                                         \
    } while (0)

static GLuint tex2D(GLenum ifmt, int w, int h, GLenum fmt = GL_RGBA, GLenum type = GL_UNSIGNED_BYTE) {
    GLuint t;
    G::GenTextures(1, &t);
    G::BindTexture(GL_TEXTURE_2D, t);
    G::TexImage2D(GL_TEXTURE_2D, 0, (GLint)ifmt, w, h, 0, fmt, type, nullptr);
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    return t;
}
static GLuint rb(GLenum ifmt, int w, int h) {
    GLuint r;
    G::GenRenderbuffers(1, &r);
    G::BindRenderbuffer(GL_RENDERBUFFER, r);
    G::RenderbufferStorage(GL_RENDERBUFFER, ifmt, w, h);
    return r;
}
static GLuint fbo(GLuint colorTex, GLuint colorRb, GLuint depthTex, GLuint depthRb) {
    GLuint f;
    G::GenFramebuffers(1, &f);
    G::BindFramebuffer(GL_FRAMEBUFFER, f);
    if (colorTex) G::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, colorTex, 0);
    if (colorRb) G::FramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, colorRb);
    if (depthTex) G::FramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, depthTex, 0);
    if (depthRb) G::FramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, depthRb);
    return f;
}
// Fills the bound draw framebuffer's quadrants (size w x h): bottom-left red, bottom-right green, top-left blue,
// top-right white (scissored clears).
static void quadrants(int w, int h) {
    G::Enable(GL_SCISSOR_TEST);
    const float c[4][3] = {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}, {1, 1, 1}};
    for (int q = 0; q < 4; q++) {
        G::Scissor((q & 1) ? w / 2 : 0, (q & 2) ? h / 2 : 0, w / 2, h / 2);
        G::ClearColor(c[q][0], c[q][1], c[q][2], 1);
        G::Clear(GL_COLOR_BUFFER_BIT);
    }
    G::Disable(GL_SCISSOR_TEST);
}

static void testBlitColor() {
    GLuint ta = tex2D(GL_RGBA8, 64, 64);
    GLuint fa = fbo(ta, 0, 0, 0);
    CHECK(G::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
    quadrants(64, 64);
    GLuint rbB = rb(GL_RGBA8, 32, 32);
    GLuint fb = fbo(0, rbB, 0, 0);
    CHECK(G::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
    CHECK_ERR(GL_NO_ERROR);

    // scaled down, NEAREST, into a renderbuffer
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, fa);
    G::BindFramebuffer(GL_DRAW_FRAMEBUFFER, fb);
    G::BlitFramebuffer(0, 0, 64, 64, 0, 0, 32, 32, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    CHECK_ERR(GL_NO_ERROR);
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, fb);
    CHECK_PX(4, 4, 255, 0, 0, 255);
    CHECK_PX(28, 4, 0, 255, 0, 255);
    CHECK_PX(4, 28, 0, 0, 255, 255);
    CHECK_PX(28, 28, 255, 255, 255, 255);
    CHECK_PX(15, 15, 255, 0, 0, 255);
    CHECK_PX(16, 16, 255, 255, 255, 255);

    // mirrored in x and y (source corners reversed): quadrants swap diagonally
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, fa);
    G::BlitFramebuffer(64, 64, 0, 0, 0, 0, 32, 32, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    CHECK_ERR(GL_NO_ERROR);
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, fb);
    CHECK_PX(4, 4, 255, 255, 255, 255);
    CHECK_PX(28, 28, 255, 0, 0, 255);
    CHECK_PX(28, 4, 0, 0, 255, 255);

    // unscaled 1:1 copy of a sub-rectangle to an offset (the blit-encoder path); the rest stays
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, fa);
    G::BlitFramebuffer(32, 0, 48, 16, 0, 16, 16, 32, GL_COLOR_BUFFER_BIT, GL_NEAREST); // green into the top-left of B
    CHECK_ERR(GL_NO_ERROR);
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, fb);
    CHECK_PX(8, 24, 0, 255, 0, 255);
    CHECK_PX(24, 24, 255, 0, 0, 255); // untouched (the mirrored blit's red)

    // scissor applies to blits
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, fa);
    G::Enable(GL_SCISSOR_TEST);
    G::Scissor(0, 0, 8, 8);
    G::BlitFramebuffer(32, 32, 64, 64, 0, 0, 32, 32, GL_COLOR_BUFFER_BIT, GL_NEAREST); // white, only into [0,8)^2
    G::Disable(GL_SCISSOR_TEST);
    CHECK_ERR(GL_NO_ERROR);
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, fb);
    CHECK_PX(2, 2, 255, 255, 255, 255);
    CHECK_PX(12, 2, 255, 255, 255, 255); // the mirrored blit's white was there already
    CHECK_PX(8, 24, 0, 255, 0, 255);     // outside the scissor: kept

    // LINEAR: a 2x1 black/white source stretched to 4 pixels: 0, 1/4, 3/4, 1 (clamp to edge)
    {
        const uint8_t two[8] = {0, 0, 0, 255, 255, 255, 255, 255};
        GLuint t2 = tex2D(GL_RGBA8, 2, 1);
        G::TexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 2, 1, GL_RGBA, GL_UNSIGNED_BYTE, two);
        GLuint f2 = fbo(t2, 0, 0, 0);
        G::BindFramebuffer(GL_READ_FRAMEBUFFER, f2);
        G::BindFramebuffer(GL_DRAW_FRAMEBUFFER, fb);
        G::BlitFramebuffer(0, 0, 2, 1, 0, 0, 4, 1, GL_COLOR_BUFFER_BIT, GL_LINEAR);
        CHECK_ERR(GL_NO_ERROR);
        G::BindFramebuffer(GL_READ_FRAMEBUFFER, fb);
        Px p0 = readPx(0, 0), p1 = readPx(1, 0), p2 = readPx(2, 0), p3 = readPx(3, 0);
        CHECK(near(p0, 0, 0, 0, 255, 1) && near(p1, 64, 64, 64, 255, 2) && near(p2, 191, 191, 191, 255, 2) && near(p3, 255, 255, 255, 255, 1),
              "linear: %d %d %d %d", p0.r, p1.r, p2.r, p3.r);
        G::DeleteFramebuffers(1, &f2);
        G::DeleteTextures(1, &t2);
    }

    // into framebuffer 0, scaled up, then read framebuffer 0
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, fa);
    G::BindFramebuffer(GL_DRAW_FRAMEBUFFER, 0);
    G::BlitFramebuffer(0, 0, 32, 32, 0, 0, W, H, GL_COLOR_BUFFER_BIT, GL_NEAREST); // the red quadrant, whole screen
    CHECK_ERR(GL_NO_ERROR);
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, 0);
    CHECK_PX(1, 1, 255, 0, 0, 255);
    CHECK_PX(62, 62, 255, 0, 0, 255);
    // and from framebuffer 0 back into a texture (fb0 as the source)
    G::BindFramebuffer(GL_DRAW_FRAMEBUFFER, fa);
    G::BlitFramebuffer(0, 0, W, H, 0, 0, 16, 16, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    CHECK_ERR(GL_NO_ERROR);
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, fa);
    CHECK_PX(8, 8, 255, 0, 0, 255);
    CHECK_PX(40, 8, 0, 255, 0, 255);

    // errors
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, fa);
    G::BindFramebuffer(GL_DRAW_FRAMEBUFFER, fb);
    G::BlitFramebuffer(0, 0, 1, 1, 0, 0, 1, 1, 0x8000, GL_NEAREST);
    CHECK_ERR(GL_INVALID_VALUE);
    G::BlitFramebuffer(0, 0, 1, 1, 0, 0, 1, 1, GL_COLOR_BUFFER_BIT, 0x1234);
    CHECK_ERR(GL_INVALID_ENUM);
    G::BlitFramebuffer(0, 0, 1, 1, 0, 0, 1, 1, GL_DEPTH_BUFFER_BIT, GL_LINEAR);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::ReadBuffer(GL_NONE);
    G::BlitFramebuffer(0, 0, 1, 1, 0, 0, 1, 1, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    CHECK_ERR(GL_NO_ERROR); // read buffer NONE: nothing, no error (Apple)
    G::ReadBuffer(GL_COLOR_ATTACHMENT0);
    GLuint fEmpty;
    G::GenFramebuffers(1, &fEmpty);
    G::BindFramebuffer(GL_DRAW_FRAMEBUFFER, fEmpty);
    G::BlitFramebuffer(0, 0, 1, 1, 0, 0, 1, 1, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    CHECK_ERR(GL_INVALID_FRAMEBUFFER_OPERATION);
    G::DeleteFramebuffers(1, &fEmpty);
    // same framebuffer, non-overlapping halves: allowed
    G::BindFramebuffer(GL_FRAMEBUFFER, fa);
    G::BlitFramebuffer(0, 0, 32, 32, 32, 32, 64, 64, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    CHECK_ERR(GL_NO_ERROR);
    CHECK_PX(40, 40, 255, 0, 0, 255);

    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    G::DeleteFramebuffers(1, &fa);
    G::DeleteFramebuffers(1, &fb);
    G::DeleteTextures(1, &ta);
    G::DeleteRenderbuffers(1, &rbB);
    CHECK_ERR(GL_NO_ERROR);
}

static float readDepth(int x, int y) {
    float d = -1;
    G::ReadPixels(x, y, 1, 1, GL_DEPTH_COMPONENT, GL_FLOAT, &d);
    return d;
}

static void testBlitDepth() {
    GLuint ca = tex2D(GL_RGBA8, 32, 32), da = tex2D(GL_DEPTH_COMPONENT24, 32, 32, GL_DEPTH_COMPONENT, GL_FLOAT);
    GLuint fa = fbo(ca, 0, da, 0);
    CHECK(G::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
    G::ClearDepth(0.25);
    G::Clear(GL_DEPTH_BUFFER_BIT);
    G::Enable(GL_SCISSOR_TEST);
    G::Scissor(16, 0, 16, 32);
    G::ClearDepth(0.75);
    G::Clear(GL_DEPTH_BUFFER_BIT);
    G::Disable(GL_SCISSOR_TEST);
    G::ClearDepth(1.0);
    GLuint cb = rb(GL_RGBA8, 64, 64), dbr = rb(GL_DEPTH_COMPONENT24, 64, 64);
    GLuint fb = fbo(0, cb, 0, dbr);
    CHECK(G::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
    G::Clear(GL_DEPTH_BUFFER_BIT);
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, fa);
    G::BindFramebuffer(GL_DRAW_FRAMEBUFFER, fb);
    // 1:1 (copy path), into the lower-left 32x32
    G::BlitFramebuffer(0, 0, 32, 32, 0, 0, 32, 32, GL_DEPTH_BUFFER_BIT, GL_NEAREST);
    CHECK_ERR(GL_NO_ERROR);
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, fb);
    CHECK(std::fabs(readDepth(4, 4) - 0.25f) < 1e-6f && std::fabs(readDepth(20, 4) - 0.75f) < 1e-6f && readDepth(40, 40) == 1.0f,
          "1:1 depth %f %f %f", readDepth(4, 4), readDepth(20, 4), readDepth(40, 40));
    // scaled (draw path with [[depth(any)]]), whole destination
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, fa);
    G::BlitFramebuffer(0, 0, 32, 32, 0, 0, 64, 64, GL_DEPTH_BUFFER_BIT, GL_NEAREST);
    CHECK_ERR(GL_NO_ERROR);
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, fb);
    CHECK(std::fabs(readDepth(10, 50) - 0.25f) < 1e-6f && std::fabs(readDepth(50, 10) - 0.75f) < 1e-6f, "scaled depth %f %f", readDepth(10, 50),
          readDepth(50, 10));
    // depth formats must match (Apple: DEPTH_COMPONENT24 -> DEPTH_COMPONENT32F is GL_INVALID_OPERATION)
    GLuint d32 = rb(GL_DEPTH_COMPONENT32F, 64, 64);
    G::BindFramebuffer(GL_DRAW_FRAMEBUFFER, fb);
    G::FramebufferRenderbuffer(GL_DRAW_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, d32);
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, fa);
    G::BlitFramebuffer(0, 0, 32, 32, 0, 0, 64, 64, GL_DEPTH_BUFFER_BIT, GL_NEAREST);
    CHECK_ERR(GL_INVALID_OPERATION);
    // colour and depth in one call into framebuffer 0 (fb0's depth is Depth32Float_Stencil8: the formats differ)
    G::BindFramebuffer(GL_DRAW_FRAMEBUFFER, 0);
    G::BlitFramebuffer(0, 0, 32, 32, 0, 0, 32, 32, GL_DEPTH_BUFFER_BIT, GL_NEAREST);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    G::DeleteFramebuffers(1, &fa);
    G::DeleteFramebuffers(1, &fb);
    G::DeleteTextures(1, &ca);
    G::DeleteTextures(1, &da);
    GLuint rbs[3] = {cb, dbr, d32};
    G::DeleteRenderbuffers(3, rbs);
    CHECK_ERR(GL_NO_ERROR);
}

static void testCopyTex() {
    GLuint ta = tex2D(GL_RGBA8, 64, 64);
    GLuint fa = fbo(ta, 0, 0, 0);
    quadrants(64, 64);
    GLuint dst = tex2D(GL_RGBA8, 16, 16);
    // the green quadrant's corner into dst at (4, 4)
    G::CopyTexSubImage2D(GL_TEXTURE_2D, 0, 4, 4, 32, 0, 8, 8);
    CHECK_ERR(GL_NO_ERROR);
    std::vector<uint8_t> img(16 * 16 * 4);
    G::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_UNSIGNED_BYTE, img.data());
    auto at = [&](int x, int y) { const uint8_t *p = &img[((size_t)y * 16 + x) * 4]; return Px{p[0], p[1], p[2], p[3]}; };
    CHECK(near(at(5, 5), 0, 255, 0) && near(at(11, 11), 0, 255, 0), "copied %d,%d,%d", at(5, 5).r, at(5, 5).g, at(5, 5).b);
    CHECK(at(2, 2).a == 0 || at(2, 2).r == 0); // outside: untouched (undefined contents of a fresh image, never green)
    CHECK(!near(at(12, 12), 0, 255, 0));
    G::CopyTexSubImage2D(GL_TEXTURE_2D, 0, 12, 12, 0, 0, 8, 8);
    CHECK_ERR(GL_INVALID_VALUE); // outside the texture
    G::CopyTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 60, 60, 8, 8);
    CHECK_ERR(GL_NO_ERROR); // source past the framebuffer's edge: allowed (those pixels are undefined)
    G::CopyTexSubImage2D(GL_TEXTURE_2D, 1, 0, 0, 0, 0, 2, 2);
    CHECK_ERR(GL_INVALID_OPERATION); // level 1 has no image
    // glCopyTexImage2D: a new 8x8 RGB8 image from the white quadrant
    GLuint t2;
    G::GenTextures(1, &t2);
    G::BindTexture(GL_TEXTURE_2D, t2);
    G::CopyTexImage2D(GL_TEXTURE_2D, 0, GL_RGB8, 40, 40, 8, 8, 0);
    CHECK_ERR(GL_NO_ERROR);
    GLint w = 0, ifmt = 0;
    G::GetTexLevelParameteriv(GL_TEXTURE_2D, 0, GL_TEXTURE_WIDTH, &w);
    G::GetTexLevelParameteriv(GL_TEXTURE_2D, 0, GL_TEXTURE_INTERNAL_FORMAT, &ifmt);
    CHECK(w == 8 && ifmt == GL_RGB8);
    std::vector<uint8_t> i2(8 * 8 * 4);
    G::GetTexImage(GL_TEXTURE_2D, 0, GL_RGBA, GL_UNSIGNED_BYTE, i2.data());
    CHECK(i2[0] == 255 && i2[1] == 255 && i2[2] == 255 && i2[3] == 255);
    G::CopyTexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT24, 0, 0, 8, 8, 0);
    CHECK_ERR(GL_INVALID_OPERATION); // no depth in the read framebuffer
    G::CopyTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 0, 0, 8, 8, 1);
    CHECK_ERR(GL_INVALID_VALUE);
    // glCopyTexSubImage3D into layer 2 of an array
    GLuint ar;
    G::GenTextures(1, &ar);
    G::BindTexture(GL_TEXTURE_2D_ARRAY, ar);
    G::TexStorage3D(GL_TEXTURE_2D_ARRAY, 1, GL_RGBA8, 8, 8, 3);
    G::CopyTexSubImage3D(GL_TEXTURE_2D_ARRAY, 0, 0, 0, 2, 0, 32, 8, 8); // blue quadrant
    CHECK_ERR(GL_NO_ERROR);
    std::vector<uint8_t> i3(8 * 8 * 3 * 4);
    G::GetTexImage(GL_TEXTURE_2D_ARRAY, 0, GL_RGBA, GL_UNSIGNED_BYTE, i3.data());
    const uint8_t *l2 = &i3[(size_t)2 * 8 * 8 * 4];
    CHECK(l2[0] == 0 && l2[1] == 0 && l2[2] == 255, "layer 2: %d %d %d", l2[0], l2[1], l2[2]);
    G::CopyTexSubImage3D(GL_TEXTURE_2D_ARRAY, 0, 0, 0, 3, 0, 0, 8, 8);
    CHECK_ERR(GL_INVALID_VALUE);
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    G::DeleteFramebuffers(1, &fa);
    GLuint ts[4] = {ta, dst, t2, ar};
    G::DeleteTextures(4, ts);
    CHECK_ERR(GL_NO_ERROR);
}

static void testClearBuffer() {
    GLuint c = rb(GL_RGBA8, 16, 16), ds = rb(GL_DEPTH24_STENCIL8, 16, 16);
    GLuint f;
    G::GenFramebuffers(1, &f);
    G::BindFramebuffer(GL_FRAMEBUFFER, f);
    G::FramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, c);
    G::FramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT, GL_RENDERBUFFER, ds);
    CHECK(G::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
    G::ClearBufferfi(GL_DEPTH_STENCIL, 0, 0.5f, 7);
    CHECK_ERR(GL_NO_ERROR);
    CHECK(std::fabs(readDepth(3, 3) - 0.5f) < 1e-6f, "depth %f", readDepth(3, 3));
    GLint cd = 0;
    G::GetIntegerv(GL_STENCIL_CLEAR_VALUE, &cd);
    CHECK(cd == 0); // the clear value state is not changed
    const GLint st = 3;
    G::ClearBufferiv(GL_STENCIL, 0, &st);
    CHECK_ERR(GL_NO_ERROR);
    G::ClearBufferiv(GL_STENCIL, 1, &st);
    CHECK_ERR(GL_INVALID_VALUE);
    G::ClearBufferfi(GL_DEPTH, 0, 0.5f, 0);
    CHECK_ERR(GL_INVALID_ENUM);
    const GLuint u[4] = {1, 2, 3, 4};
    G::ClearBufferuiv(GL_DEPTH, 0, u);
    CHECK_ERR(GL_INVALID_ENUM);
    // a depth blit with stencil from a combined image into the same format: the copy path carries both
    GLuint c2 = rb(GL_RGBA8, 16, 16), ds2 = rb(GL_DEPTH24_STENCIL8, 16, 16);
    GLuint f2;
    G::GenFramebuffers(1, &f2);
    G::BindFramebuffer(GL_FRAMEBUFFER, f2);
    G::FramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, c2);
    G::FramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT, GL_RENDERBUFFER, ds2);
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, f);
    G::BlitFramebuffer(0, 0, 16, 16, 0, 0, 16, 16, GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT, GL_NEAREST);
    CHECK_ERR(GL_NO_ERROR);
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, f2);
    CHECK(std::fabs(readDepth(3, 3) - 0.5f) < 1e-6f);
    // scaled with stencil : a draw for depth, then one exporting the stencil index
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, f);
    G::BlitFramebuffer(0, 0, 16, 16, 0, 0, 8, 8, GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT, GL_NEAREST);
    CHECK_ERR(GL_NO_ERROR);
    // stencil with LINEAR stays an error (Apple: GL_INVALID_OPERATION)
    G::BlitFramebuffer(0, 0, 16, 16, 0, 0, 8, 8, GL_STENCIL_BUFFER_BIT, GL_LINEAR);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    GLuint fs[2] = {f, f2};
    G::DeleteFramebuffers(2, fs);
    GLuint rbs[4] = {c, ds, c2, ds2};
    G::DeleteRenderbuffers(4, rbs);
    CHECK_ERR(GL_NO_ERROR);
}

// multisampled renderbuffers and textures (Apple's answers: measured).
static GLuint msRb(GLenum ifmt, int samples, int w, int h) {
    GLuint r;
    G::GenRenderbuffers(1, &r);
    G::BindRenderbuffer(GL_RENDERBUFFER, r);
    G::RenderbufferStorageMultisample(GL_RENDERBUFFER, samples, ifmt, w, h);
    return r;
}
static void testMultisample() {
    // Sample counts as Apple rounds them; the errors.
    const int want[6] = {0, 2, 2, 4, 4, 0};
    for (int n = 0; n <= 5; n++) {
        GLuint r = msRb(GL_RGBA8, n, 8, 8);
        CHECK_ERR(n <= 4 ? GL_NO_ERROR : GL_INVALID_OPERATION);
        GLint got = -1;
        G::GetRenderbufferParameteriv(GL_RENDERBUFFER, GL_RENDERBUFFER_SAMPLES, &got);
        CHECK(got == want[n], "%d samples requested: GL_RENDERBUFFER_SAMPLES %d", n, got);
        G::DeleteRenderbuffers(1, &r);
    }
    GLuint ri = msRb(GL_RGBA8UI, 4, 8, 8);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::DeleteRenderbuffers(1, &ri);

    // A 4x colour + depth framebuffer: GL_SAMPLES, positions, scissored clears, the resolve, the errors.
    GLuint mc = msRb(GL_RGBA8, 4, W, H), md = msRb(GL_DEPTH_COMPONENT24, 4, W, H);
    GLuint mf = fbo(0, mc, 0, md);
    CHECK(G::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
    GLint samples = 0, buffers = 0;
    G::GetIntegerv(GL_SAMPLES, &samples);
    G::GetIntegerv(GL_SAMPLE_BUFFERS, &buffers);
    CHECK(samples == 4 && buffers == 1, "GL_SAMPLES %d GL_SAMPLE_BUFFERS %d", samples, buffers);
    const float pos[4][2] = {{0.375f, 0.125f}, {0.875f, 0.375f}, {0.125f, 0.625f}, {0.625f, 0.875f}};
    for (int i = 0; i < 4; i++) {
        float v[2] = {-1, -1};
        G::GetMultisamplefv(GL_SAMPLE_POSITION, (GLuint)i, v);
        CHECK(v[0] == pos[i][0] && v[1] == pos[i][1], "sample %d at %g %g", i, v[0], v[1]);
    }
    float v[2];
    G::GetMultisamplefv(GL_SAMPLE_POSITION, 4, v);
    CHECK_ERR(GL_INVALID_VALUE);
    quadrants(W, H);
    G::ClearDepth(0.25);
    G::Clear(GL_DEPTH_BUFFER_BIT);
    uint8_t px[4];
    G::ReadPixels(0, 0, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
    CHECK_ERR(GL_INVALID_OPERATION);
    GLuint rt = tex2D(GL_RGBA8, W, H), rd = tex2D(GL_DEPTH_COMPONENT24, W, H, GL_DEPTH_COMPONENT, GL_FLOAT);
    GLuint rf = fbo(rt, 0, rd, 0);
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, mf);
    G::BindFramebuffer(GL_DRAW_FRAMEBUFFER, rf);
    G::BlitFramebuffer(0, 0, W, H, 0, 0, W / 2, H / 2, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    CHECK_ERR(GL_INVALID_OPERATION); // a scaled resolve
    G::BlitFramebuffer(0, 0, W, H, 0, 0, W, H, GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT, GL_NEAREST);
    CHECK_ERR(GL_NO_ERROR);
    G::BindFramebuffer(GL_FRAMEBUFFER, rf);
    CHECK_PX(1, 1, 255, 0, 0, 255);
    CHECK_PX(W - 2, 1, 0, 255, 0, 255);
    CHECK_PX(1, H - 2, 0, 0, 255, 255);
    CHECK_PX(W - 2, H - 2, 255, 255, 255, 255);
    float d = -1;
    G::ReadPixels(5, 5, 1, 1, GL_DEPTH_COMPONENT, GL_FLOAT, &d);
    CHECK(fabsf(d - 0.25f) < 1e-6f, "resolved depth %g", d);
    G::CopyTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 0, 0, 4, 4); // from rf: allowed
    CHECK_ERR(GL_NO_ERROR);
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, mf);
    G::CopyTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 0, 0, 4, 4);
    CHECK_ERR(GL_INVALID_OPERATION);

    // A single-sampled image blitted into the multisampled one (every sample), then resolved back.
    GLuint st = tex2D(GL_RGBA8, W, H);
    GLuint sf = fbo(st, 0, 0, 0);
    G::ClearColor(0.2f, 0.4f, 0.6f, 1);
    G::Clear(GL_COLOR_BUFFER_BIT);
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, sf);
    G::BindFramebuffer(GL_DRAW_FRAMEBUFFER, mf);
    G::BlitFramebuffer(0, 0, W / 2, H / 2, W / 2, H / 2, W, H, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    CHECK_ERR(GL_NO_ERROR);
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, mf);
    G::BindFramebuffer(GL_DRAW_FRAMEBUFFER, rf);
    G::BlitFramebuffer(0, 0, W, H, 0, 0, W, H, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    G::BindFramebuffer(GL_FRAMEBUFFER, rf);
    CHECK_PX(W - 2, H - 2, 51, 102, 153, 255);
    CHECK_PX(1, 1, 255, 0, 0, 255);

    // Completeness: mixed sample counts; a 2-sample multisample texture attached with a 2-sample renderbuffer.
    GLuint m2c = msRb(GL_RGBA8, 2, W, H);
    G::BindFramebuffer(GL_FRAMEBUFFER, mf);
    G::FramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, m2c);
    CHECK(G::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_INCOMPLETE_MULTISAMPLE);
    GLuint mt;
    G::GenTextures(1, &mt);
    G::BindTexture(GL_TEXTURE_2D_MULTISAMPLE, mt);
    G::TexImage2DMultisample(GL_TEXTURE_2D_MULTISAMPLE, 0, GL_RGBA8, W, H, GL_TRUE);
    CHECK_ERR(GL_INVALID_VALUE);
    G::TexImage2DMultisample(GL_TEXTURE_2D_MULTISAMPLE, 5, GL_RGBA8, W, H, GL_TRUE);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::TexImage2DMultisample(GL_TEXTURE_2D_MULTISAMPLE, 4, GL_RGBA8I, W, H, GL_TRUE);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::TexImage2DMultisample(GL_TEXTURE_2D_MULTISAMPLE, 1, GL_RGBA8, W, H, GL_FALSE); // stored with 2 samples
    CHECK_ERR(GL_NO_ERROR);
    GLint ts = 0, fixed = -1;
    G::GetTexLevelParameteriv(GL_TEXTURE_2D_MULTISAMPLE, 0, GL_TEXTURE_SAMPLES, &ts);
    G::GetTexLevelParameteriv(GL_TEXTURE_2D_MULTISAMPLE, 0, GL_TEXTURE_FIXED_SAMPLE_LOCATIONS, &fixed);
    CHECK(ts == 2 && fixed == GL_FALSE, "TEXTURE_SAMPLES %d FIXED %d", ts, fixed);
    G::FramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, 0);
    G::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT1, GL_TEXTURE_2D_MULTISAMPLE, mt, 0);
    CHECK_ERR(GL_NO_ERROR);
    // Requested 1 and 2 (both stored as 2): incomplete, as Apple compares the requests (e2e scene msread).
    CHECK(G::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_INCOMPLETE_MULTISAMPLE);
    G::BindTexture(GL_TEXTURE_2D_MULTISAMPLE, mt);
    G::TexImage2DMultisample(GL_TEXTURE_2D_MULTISAMPLE, 2, GL_RGBA8, W, H, GL_TRUE);
    CHECK(G::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
    G::GetIntegerv(GL_SAMPLES, &samples);
    CHECK(samples == 2, "GL_SAMPLES %d", samples);
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    G::GetIntegerv(GL_SAMPLES, &samples);
    CHECK(samples == 0);
    CHECK_ERR(GL_NO_ERROR);
    GLuint rbs[4] = {mc, md, m2c, 0};
    G::DeleteRenderbuffers(3, rbs);
    GLuint ts4[4] = {rt, rd, st, mt};
    G::DeleteTextures(4, ts4);
    GLuint fs[3] = {mf, rf, sf};
    G::DeleteFramebuffers(3, fs);
    CHECK_ERR(GL_NO_ERROR);
}

int main() {
    @autoreleasepool {
        if (!getenv("VSMETAL_SHADER_CACHE")) setenv("VSMETAL_SHADER_CACHE", "off", 1);
        if (vsm_offscreen_attach(W, H, 24, 8) != 0) {
            fprintf(stderr, "vsm_offscreen_attach failed\n");
            return 1;
        }
        G::GetError();
        testBlitColor();
        testBlitDepth();
        testCopyTex();
        testClearBuffer();
        testMultisample();
        CHECK_ERR(GL_NO_ERROR);
        vsm_context_shutdown();
        printf("test_m3_any: %d checks, %d failures\n", gChecks, gFail);
        return gFail ? 1 : 0;
    }
}
