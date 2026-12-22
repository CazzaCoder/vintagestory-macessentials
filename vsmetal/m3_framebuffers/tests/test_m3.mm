// M3 unit tests: render passes, attachment mapping, clears (load actions and clear draws), completeness, framebuffer 0,
// readback source, feedback detection, and timings of the hot paths. Runs offscreen on the real Metal device with
// Metal's API validation on (set below before the device exists).
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

#include "m3_framebuffers/m3_internal.h"
#include "vsm_entrypoints.h"
#include "vsmetal.h"

using namespace vsm;

// ---- stand-in for M2 ------------------------------------------------------------------------------------------------
// Weak, so M2's real definition wins once it has landed. Textures are then made through glTexImage* (see makeTex).
namespace vsm { namespace m2 {
__attribute__((weak)) AttachmentTarget attachmentTarget(Texture *t, GLint level, GLint layer) {
    AttachmentTarget none{nil, 0, 0, MTLPixelFormatInvalid, false, 0, 0};
    if (!t || !t->mtl || level < 0 || level >= t->levels) return none;
    bool layered = t->target == GL_TEXTURE_2D_ARRAY || t->target == GL_TEXTURE_CUBE_MAP;
    if (layered ? (layer < 0 || layer >= t->depth) : layer != 0) return none;
    int w = t->width >> level, h = t->height >> level;
    return AttachmentTarget{t->mtl, (uint32_t)level, (uint32_t)layer, t->mtlFormat, t->alphaIsOne, w ? w : 1, h ? h : 1};
}
}} // namespace vsm::m2

static int gFailures = 0, gChecks = 0;
#define CHECK(cond, ...)                                                                                                \
    do {                                                                                                                \
        gChecks++;                                                                                                      \
        if (!(cond)) {                                                                                                  \
            gFailures++;                                                                                                \
            printf("FAIL %s:%d: %s: ", __FILE__, __LINE__, #cond);                                                      \
            printf(__VA_ARGS__);                                                                                        \
            printf("\n");                                                                                               \
        }                                                                                                               \
    } while (0)
#define CHECK_NO_ERROR(what)                                                                                            \
    do {                                                                                                                \
        GLenum e_ = vsm_glGetError();                                                                                   \
        CHECK(e_ == GL_NO_ERROR, "%s: GL error 0x%04X", what, e_);                                                      \
    } while (0)

extern "C" {
GLenum vsm_glGetError(void);
}

// ---- helpers --------------------------------------------------------------------------------------------------------

struct Fmt { GLenum internal, format, type; MTLPixelFormat mtl; bool alphaIsOne, isDepth; };
static const Fmt kRGBA8 = {GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, MTLPixelFormatRGBA8Unorm, false, false};
static const Fmt kRGB8 = {GL_RGB8, GL_RGB, GL_UNSIGNED_BYTE, MTLPixelFormatRGBA8Unorm, true, false};
static const Fmt kRGBA16F = {GL_RGBA16F, GL_RGBA, GL_FLOAT, MTLPixelFormatRGBA16Float, false, false};
static const Fmt kRGBA32F = {GL_RGBA32F, GL_RGBA, GL_FLOAT, MTLPixelFormatRGBA32Float, false, false};
static const Fmt kDepth = {GL_DEPTH_COMPONENT32, GL_DEPTH_COMPONENT, GL_FLOAT, MTLPixelFormatDepth32Float, false, true};

static bool gM2Present = false;

static GLuint makeTex(const Fmt &f, int w, int h, int layers = 0) {
    GLenum target = layers ? GL_TEXTURE_2D_ARRAY : GL_TEXTURE_2D;
    GLuint n;
    gl::GenTextures(1, &n);
    gl::BindTexture(target, n);
    Texture *t = g.textures.get(n);
    if (layers) gl::TexImage3D(target, 0, (GLint)f.internal, w, h, layers, 0, f.format, f.type, nullptr);
    else gl::TexImage2D(target, 0, (GLint)f.internal, w, h, 0, f.format, f.type, nullptr);
    if (t->mtl) {
        gM2Present = true;
    } else {
        MTLTextureDescriptor *d = [MTLTextureDescriptor new];
        d.textureType = layers ? MTLTextureType2DArray : MTLTextureType2D;
        d.pixelFormat = f.mtl;
        d.width = (NSUInteger)w;
        d.height = (NSUInteger)h;
        d.arrayLength = layers ? (NSUInteger)layers : 1;
        d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        d.storageMode = MTLStorageModePrivate;
        t->mtl = [dev.device newTextureWithDescriptor:d];
        t->mtlFormat = f.mtl;
        t->internalFormat = f.internal;
        t->width = w;
        t->height = h;
        t->depth = layers ? layers : 1;
        t->levels = 1;
        t->alphaIsOne = f.alphaIsOne;
        t->isDepth = f.isDepth;
    }
    gl::BindTexture(target, 0);
    vsm_glGetError();
    return n;
}

static id<MTLTexture> mtlOf(GLuint tex) { return g.textures.get(tex)->mtl; }

// Reads (slice, level 0) of any texture through a blit into a shared buffer. Test-only: waits for the GPU.
static std::vector<uint8_t> readBack(id<MTLTexture> t, uint32_t slice = 0, MTLBlitOption opt = MTLBlitOptionNone) {
    m3::flushPendingOn(t); // like readSource / willUseTexture: an owed clear happens before the read
    m3::endPass(m3::EndReason::Readback);
    int bpp;
    switch (t.pixelFormat) {
    case MTLPixelFormatRGBA8Unorm: case MTLPixelFormatBGRA8Unorm: case MTLPixelFormatDepth32Float: bpp = 4; break;
    case MTLPixelFormatRGBA16Float: bpp = 8; break;
    case MTLPixelFormatRGBA32Float: bpp = 16; break;
    case MTLPixelFormatDepth32Float_Stencil8: bpp = opt == MTLBlitOptionStencilFromDepthStencil ? 1 : 4; break;
    default: bpp = 4;
    }
    size_t row = t.width * (size_t)bpp, size = row * t.height;
    id<MTLBuffer> b = [dev.device newBufferWithLength:size options:MTLResourceStorageModeShared];
    id<MTLBlitCommandEncoder> e = cmd::blitEncoder();
    [e copyFromTexture:t sourceSlice:slice sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(t.width, t.height, 1)
              toBuffer:b destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:size options:opt];
    [e endEncoding];
    cmd::commit(cmd::Wait::UntilCompleted);
    std::vector<uint8_t> out(size);
    memcpy(out.data(), b.contents, size);
    return out;
}

static float half2f(uint16_t h) { return (float)*(const __fp16 *)&h; }

static void px4f(const std::vector<uint8_t> &d, id<MTLTexture> t, int x, int y, float out[4]) {
    size_t i = (size_t)y * t.width + (size_t)x;
    switch (t.pixelFormat) {
    case MTLPixelFormatRGBA8Unorm:
        for (int c = 0; c < 4; c++) out[c] = d[i * 4 + (size_t)c] / 255.0f;
        break;
    case MTLPixelFormatRGBA16Float:
        for (int c = 0; c < 4; c++) out[c] = half2f(((const uint16_t *)d.data())[i * 4 + (size_t)c]);
        break;
    case MTLPixelFormatRGBA32Float:
        for (int c = 0; c < 4; c++) out[c] = ((const float *)d.data())[i * 4 + (size_t)c];
        break;
    default:
        out[0] = ((const float *)d.data())[i];
        out[1] = out[2] = out[3] = 0;
    }
}

static bool near4(const float a[4], const float b[4], float eps = 1.0f / 512) {
    for (int i = 0; i < 4; i++)
        if (fabsf(a[i] - b[i]) > eps) return false;
    return true;
}

static GLuint makeFbo() {
    GLuint f;
    gl::GenFramebuffers(1, &f);
    gl::BindFramebuffer(GL_FRAMEBUFFER, f);
    return f;
}

static void drawBuffers(int n) {
    GLenum b[8];
    for (int i = 0; i < n; i++) b[i] = GL_COLOR_ATTACHMENT0 + (GLenum)i;
    gl::DrawBuffers(n, b);
}

// ---- tests ----------------------------------------------------------------------------------------------------------

static void testDefaultFramebuffer() {
    Window *w = g.current;
    CHECK(w && w->color && w->depthStencil, "fb0 images exist");
    CHECK(w->color.width == 64 && w->color.height == 48, "fb0 colour size %lux%lu", w->color.width, w->color.height);
    CHECK(w->color.pixelFormat == kDefaultColorFormat, "fb0 colour format");
    CHECK(w->depthStencil.pixelFormat == kDefaultDepthStencilFormat, "fb0 depth format");
    CHECK(gl::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE, "fb0 complete");

    // glClear(COLOR|DEPTH) on fb0 waits as pending clears; readSource executes them.
    uint64_t passes = m3::gCounters.passesBegun;
    gl::ClearColor(0.25f, 0.5f, 0.75f, 1.0f);
    gl::Clear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT);
    CHECK_NO_ERROR("glClear fb0");
    CHECK(m3::openEncoder() == nil && m3::gCounters.passesBegun == passes, "a clear alone begins no pass");
    m2::AttachmentTarget src = m3::readSource();
    CHECK(src.texture == w->color, "readSource on fb0 = colour");
    auto px = readBack(w->color);
    uint8_t want[4] = {64, 128, 191, 255};
    CHECK(!memcmp(&px[(10 * 64 + 10) * 4], want, 4), "fb0 clear colour = %d %d %d %d", px[(10 * 64 + 10) * 4], px[(10 * 64 + 10) * 4 + 1],
          px[(10 * 64 + 10) * 4 + 2], px[(10 * 64 + 10) * 4 + 3]);
    // Depth and stencil are still pending (readSource only flushes the read image): present-time flush.
    m3::flushPendingClears(&w->fb0);
    auto dp = readBack(w->depthStencil, 0, MTLBlitOptionDepthFromDepthStencil);
    CHECK(((float *)dp.data())[100] == 1.0f, "fb0 depth cleared to 1 (%f)", ((float *)dp.data())[100]);
    CHECK(!m3::anyPending(), "nothing pending after flush");

    // Stencil clear with a value through glClear (clearStencil is core state without an entry point in the inventory).
    g.clearStencil = 0x5A;
    gl::Clear(GL_STENCIL_BUFFER_BIT);
    m3::flushPendingClears(&w->fb0);
    auto sp = readBack(w->depthStencil, 0, MTLBlitOptionStencilFromDepthStencil);
    CHECK(sp[77] == 0x5A, "fb0 stencil cleared to 0x5A (0x%02X)", sp[77]);
    // Masked stencil clear: clear draw with write mask 0x0F.
    g.stencilFront.writeMask = 0x0F;
    g.clearStencil = 0x03;
    gl::Clear(GL_STENCIL_BUFFER_BIT);
    g.stencilFront.writeMask = 0xFFFFFFFFu;
    sp = readBack(w->depthStencil, 0, MTLBlitOptionStencilFromDepthStencil);
    CHECK(sp[77] == 0x53, "masked stencil clear = 0x53 (0x%02X)", sp[77]);
    g.clearStencil = 0;

    // Resize reallocates.
    vsm_offscreen_resize(80, 60);
    CHECK(w->color.width == 80 && w->color.height == 60 && w->depthStencil.width == 80, "fb0 resized");
    vsm_offscreen_resize(64, 48);
    CHECK_NO_ERROR("fb0");
}

static void testPassReuse() {
    GLuint a = makeFbo();
    GLuint ca = makeTex(kRGBA8, 32, 32), da = makeTex(kDepth, 32, 32);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, ca, 0);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, da, 0);
    GLuint b = makeFbo();
    GLuint cb = makeTex(kRGBA8, 32, 32);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, cb, 0);

    gl::BindFramebuffer(GL_FRAMEBUFFER, a);
    id<MTLRenderCommandEncoder> e1 = m3::ensurePass();
    uint64_t s1 = m3::passSerial();
    CHECK(e1 != nil, "pass on A");
    CHECK(m3::ensurePass() == e1 && m3::passSerial() == s1, "same encoder for consecutive calls");
    CHECK(!(g.dirty & DIRTY_FRAMEBUFFER), "DIRTY_FRAMEBUFFER cleared");
    // Re-binding the same framebuffer (directly, or after binding another without drawing) keeps the pass.
    gl::BindFramebuffer(GL_FRAMEBUFFER, a);
    CHECK(m3::ensurePass() == e1, "rebind same fb keeps the pass");
    gl::BindFramebuffer(GL_FRAMEBUFFER, b);
    gl::BindFramebuffer(GL_FRAMEBUFFER, a);
    CHECK(m3::ensurePass() == e1, "bind B then A without drawing keeps A's pass");
    // Read buffer change: version bump, same pass.
    gl::ReadBuffer(GL_NONE);
    CHECK(m3::ensurePass() == e1, "read buffer change keeps the pass");
    gl::ReadBuffer(GL_COLOR_ATTACHMENT0);
    // Re-attaching the same image keeps the pass.
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, ca, 0);
    CHECK(m3::ensurePass() == e1, "re-attaching the same image keeps the pass");
    // Framebuffer change.
    gl::BindFramebuffer(GL_FRAMEBUFFER, b);
    id<MTLRenderCommandEncoder> e2 = m3::ensurePass();
    CHECK(e2 && e2 != e1 && m3::passSerial() == s1 + 1, "new pass on B");
    CHECK((g.dirty & DIRTY_ENCODER_ALL) == DIRTY_ENCODER_ALL, "DIRTY_ENCODER_ALL after a new pass");
    // Attachment change.
    GLuint cb2 = makeTex(kRGBA8, 32, 32);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, cb2, 0);
    id<MTLRenderCommandEncoder> e3 = m3::ensurePass();
    CHECK(e3 && e3 != e2, "new pass after re-attachment of colour 0 (atlas / item icon case)");
    // Draw buffers change.
    gl::DrawBuffer(GL_NONE);
    id<MTLRenderCommandEncoder> e4 = m3::ensurePass();
    CHECK(e4 && e4 != e3, "new pass after draw buffer change");
    CHECK(m3::passLayout().colorCount == 0, "GL_NONE: no colour");
    // Window switch / glFinish end the pass.
    gl::Finish();
    CHECK(m3::openEncoder() == nil, "glFinish ends the pass");
    // willUseTexture ends only when attached.
    gl::BindFramebuffer(GL_FRAMEBUFFER, a);
    id<MTLRenderCommandEncoder> e5 = m3::ensurePass();
    m3::willUseTexture(g.textures.get(cb), m3::EndReason::TextureUse);
    CHECK(m3::openEncoder() == e5, "willUseTexture of an unrelated texture keeps the pass");
    CHECK(m3::openPassUse(g.textures.get(da)) == m3::AttachmentUse::Depth, "openPassUse depth");
    CHECK(m3::openPassUse(g.textures.get(ca)) == m3::AttachmentUse::Color, "openPassUse colour");
    CHECK(m3::openPassUse(g.textures.get(cb)) == m3::AttachmentUse::None, "openPassUse none");
    m3::willUseTexture(g.textures.get(ca), m3::EndReason::TextureUse);
    CHECK(m3::openEncoder() == nil, "willUseTexture of an attachment ends the pass");
    // Deleting the framebuffer of the open pass ends it and binds 0.
    gl::BindFramebuffer(GL_FRAMEBUFFER, b);
    m3::ensurePass();
    gl::DeleteFramebuffers(1, &b);
    CHECK(m3::openEncoder() == nil && g.drawFramebuffer == 0, "delete ends the pass");
    gl::BindFramebuffer(GL_FRAMEBUFFER, 0);
    m3::endPass(m3::EndReason::Other);
    CHECK_NO_ERROR("pass reuse");
}

static void testLayouts() {
    // The Primary-like framebuffer: 4 colour (RGBA16F, RGBA8, RGB8, RGBA32F) + depth.
    GLuint f = makeFbo();
    GLuint c[4] = {makeTex(kRGBA16F, 40, 30), makeTex(kRGBA8, 40, 30), makeTex(kRGB8, 40, 30), makeTex(kRGBA32F, 40, 30)};
    GLuint d = makeTex(kDepth, 40, 30);
    for (int i = 0; i < 4; i++) gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0 + (GLenum)i, GL_TEXTURE_2D, c[i], 0);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, d, 0);
    drawBuffers(4);
    CHECK(m3::ensurePass() != nil, "pass");
    PassLayout l4 = m3::passLayout();
    CHECK(l4.colorCount == 4 && l4.color[0] == MTLPixelFormatRGBA16Float && l4.color[1] == MTLPixelFormatRGBA8Unorm &&
              l4.color[2] == MTLPixelFormatRGBA8Unorm && l4.color[3] == MTLPixelFormatRGBA32Float && l4.color[4] == MTLPixelFormatInvalid,
          "4 draw buffers layout");
    CHECK(l4.depth == MTLPixelFormatDepth32Float && l4.stencil == MTLPixelFormatInvalid, "depth only, no stencil");
    CHECK(l4.alphaIsOneMask == 0x4, "alphaIsOne for the RGB8 one (mask %x)", l4.alphaIsOneMask);
    int pw, ph;
    m3::passSize(&pw, &ph);
    CHECK(pw == 40 && ph == 30, "pass size");
    drawBuffers(2);
    m3::ensurePass();
    PassLayout l2 = m3::passLayout();
    CHECK(l2.colorCount == 2 && l2.color[2] == MTLPixelFormatInvalid && l2.id != l4.id, "2 draw buffers layout, new id");
    drawBuffers(4);
    m3::ensurePass();
    CHECK(m3::passLayout().id == l4.id, "layout ids are interned");
    // A hole: {C0, NONE, C2}.
    GLenum hole[3] = {GL_COLOR_ATTACHMENT0, GL_NONE, GL_COLOR_ATTACHMENT2};
    gl::DrawBuffers(3, hole);
    m3::ensurePass();
    PassLayout lh = m3::passLayout();
    CHECK(lh.colorCount == 3 && lh.color[1] == MTLPixelFormatInvalid && lh.color[2] == MTLPixelFormatRGBA8Unorm, "draw-buffer hole");
    // A draw buffer naming an empty attachment point is legal: output discarded.
    GLenum empty[2] = {GL_COLOR_ATTACHMENT0, GL_COLOR_ATTACHMENT6};
    gl::DrawBuffers(2, empty);
    CHECK(gl::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE, "draw buffer at an empty point: complete");
    CHECK(m3::ensurePass() != nil && m3::passLayout().colorCount == 1, "empty point: colour count 1");
    // n = 0: depth-only pass (EntityBehaviorHideWaterSurface).
    gl::DrawBuffers(0, nullptr);
    CHECK(m3::ensurePass() != nil, "depth-only pass");
    CHECK(m3::passLayout().colorCount == 0 && m3::passLayout().depth == MTLPixelFormatDepth32Float, "depth-only layout");
    // Six draw buffers including array layers (Transparent: C0..C2 plain, C3..C5 = OIT array layers 0..2).
    GLuint t = makeFbo();
    GLuint tc[3] = {makeTex(kRGBA16F, 40, 30), makeTex(kRGBA16F, 40, 30), makeTex(kRGBA8, 40, 30)};
    GLuint arr = makeTex(kRGBA16F, 40, 30, 3);
    for (int i = 0; i < 3; i++) gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0 + (GLenum)i, GL_TEXTURE_2D, tc[i], 0);
    for (int i = 0; i < 3; i++) gl::FramebufferTextureLayer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT3 + (GLenum)i, arr, 0, i);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, d, 0); // shares Primary's depth
    drawBuffers(6);
    CHECK(m3::ensurePass() != nil && m3::passLayout().colorCount == 6, "six draw buffers");
    CHECK(m3::openPassUse(g.textures.get(arr)) == m3::AttachmentUse::Color, "array attached");
    CHECK(m3::openPassUse(g.textures.get(d)) == m3::AttachmentUse::Depth, "shared depth attached");
    m3::endPass(m3::EndReason::Other);
    gl::BindFramebuffer(GL_FRAMEBUFFER, 0);
    (void)f; (void)t;
    CHECK_NO_ERROR("layouts");
}

static void testClears() {
    GLuint f = makeFbo();
    GLuint c0 = makeTex(kRGBA8, 32, 32), c1 = makeTex(kRGBA16F, 32, 32), c2 = makeTex(kRGBA32F, 32, 32), d = makeTex(kDepth, 32, 32);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, c0, 0);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT1, GL_TEXTURE_2D, c1, 0);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT2, GL_TEXTURE_2D, c2, 0);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, d, 0);
    drawBuffers(3);
    // Load-action clears: per draw buffer + depth, then the next pass folds them.
    float v0[4] = {0.5f, 0.2f, 1.0f / 3, 1}, v1[4] = {-2.5f, 1000.0f, 0.125f, 0.5f}, v2[4] = {1e10f, -3.25f, 0.1f, 7};
    float vd[1] = {0.375f};
    uint64_t folded = m3::gCounters.clearsFolded;
    gl::ClearBufferfv(GL_COLOR, 0, v0);
    gl::ClearBufferfv(GL_COLOR, 1, v1);
    gl::ClearBufferfv(GL_COLOR, 2, v2);
    gl::ClearBufferfv(GL_DEPTH, 0, vd);
    CHECK_NO_ERROR("ClearBufferfv");
    CHECK(m3::openEncoder() == nil, "no pass yet");
    m3::ensurePass();
    CHECK(m3::gCounters.clearsFolded == folded + 4, "4 clears folded into the pass (%llu)", (unsigned long long)(m3::gCounters.clearsFolded - folded));
    float got[4];
    auto p0 = readBack(mtlOf(c0));
    px4f(p0, mtlOf(c0), 5, 5, got);
    float want0[4] = {128 / 255.f, 51 / 255.f, 85 / 255.f, 1};
    CHECK(near4(got, want0, 1e-6f), "RGBA8 clear: %f %f %f %f", got[0], got[1], got[2], got[3]);
    auto p1 = readBack(mtlOf(c1));
    px4f(p1, mtlOf(c1), 31, 31, got);
    float want1[4] = {-2.5f, 1000.0f, 0.125f, 0.5f};
    CHECK(near4(got, want1, 1e-6f), "RGBA16F clear (no clamping): %f %f %f %f", got[0], got[1], got[2], got[3]);
    auto p2 = readBack(mtlOf(c2));
    px4f(p2, mtlOf(c2), 0, 0, got);
    CHECK(got[0] == 1e10f && got[1] == -3.25f && got[2] == 0.1f && got[3] == 7, "RGBA32F clear exact");
    auto pd = readBack(mtlOf(d));
    CHECK(((float *)pd.data())[33] == 0.375f, "depth clear %f", ((float *)pd.data())[33]);

    // Clear draws must give the same bytes as load-action clears. Same values, but a pass is open: clear draw.
    float z[4] = {0, 0, 0, 0};
    for (int i = 0; i < 3; i++) gl::ClearBufferfv(GL_COLOR, i, z);
    gl::ClearBufferfv(GL_DEPTH, 0, z);
    m3::ensurePass();
    uint64_t draws = m3::gCounters.clearDraws;
    gl::ClearBufferfv(GL_COLOR, 0, v0);
    gl::ClearBufferfv(GL_COLOR, 1, v1);
    gl::ClearBufferfv(GL_COLOR, 2, v2);
    gl::ClearBufferfv(GL_DEPTH, 0, vd);
    CHECK(m3::gCounters.clearDraws == draws + 4, "4 clear draws in the open pass");
    CHECK(readBack(mtlOf(c0)) == p0, "RGBA8 clear draw == load clear (byte for byte)");
    CHECK(readBack(mtlOf(c1)) == p1, "RGBA16F clear draw == load clear");
    CHECK(readBack(mtlOf(c2)) == p2, "RGBA32F clear draw == load clear");
    CHECK(readBack(mtlOf(d)) == pd, "depth clear draw == load clear");

    // Every RGBA8 value: clear draw vs load action, 256 values per channel.
    {
        makeFbo();
        GLuint t8 = makeTex(kRGBA8, 16, 16);
        gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, t8, 0);
        int mismatches = 0;
        for (int k = 0; k < 64; k++) {
            float v[4] = {(4 * k) / 255.0f + 0.5f / 255, (4 * k + 1) / 255.0f, (4 * k + 2) / 255.0f - 0.49f / 255, (4 * k + 3) / 255.0f};
            for (float &x : v) x = x > 1 ? 1 : x;
            gl::ClearBufferfv(GL_COLOR, 0, v);
            auto la = readBack(mtlOf(t8)); // readBack's flush: an empty clear pass (load action)
            m3::ensurePass();
            gl::ClearBufferfv(GL_COLOR, 0, v); // pass open: clear draw
            auto cd = readBack(mtlOf(t8));
            if (la != cd) mismatches++;
        }
        CHECK(mismatches == 0, "RGBA8 load-action vs clear-draw rounding: %d mismatches of 64", mismatches);
        gl::BindFramebuffer(GL_FRAMEBUFFER, f);
    }

    // Scissored clear: only the box changes. Pass not open: the whole clear is pending, the box is a clear draw.
    float red[4] = {1, 0, 0, 1}, green[4] = {0, 1, 0, 1};
    gl::ClearBufferfv(GL_COLOR, 0, red);
    gl::Enable(GL_SCISSOR_TEST);
    gl::Scissor(4, 6, 10, 3);
    gl::ClearBufferfv(GL_COLOR, 0, green);
    gl::Disable(GL_SCISSOR_TEST);
    auto ps = readBack(mtlOf(c0));
    int inBox = 0, outBox = 0;
    for (int y = 0; y < 32; y++)
        for (int x = 0; x < 32; x++) {
            const uint8_t *q = &ps[(size_t)(y * 32 + x) * 4];
            bool in = x >= 4 && x < 14 && y >= 6 && y < 9;
            if (in && q[0] == 0 && q[1] == 255) inBox++;
            if (!in && q[0] == 255 && q[1] == 0) outBox++;
        }
    CHECK(inBox == 30 && outBox == 32 * 32 - 30, "scissored clear: %d in, %d out", inBox, outBox);
    // Colour-masked clear: only green written.
    gl::ClearBufferfv(GL_COLOR, 0, red);
    gl::ColorMask(GL_FALSE, GL_TRUE, GL_FALSE, GL_FALSE);
    float white[4] = {1, 1, 1, 1};
    gl::ClearBufferfv(GL_COLOR, 0, white);
    gl::ColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
    auto pm = readBack(mtlOf(c0));
    CHECK(pm[0] == 255 && pm[1] == 255 && pm[2] == 0 && pm[3] == 255, "masked clear %d %d %d %d", pm[0], pm[1], pm[2], pm[3]);
    // Depth mask off: depth untouched; ClearBufferfv(GL_DEPTH) clamps to [0, 1].
    float one[1] = {7.0f};
    gl::DepthMask(GL_FALSE);
    gl::ClearBufferfv(GL_DEPTH, 0, one);
    gl::DepthMask(GL_TRUE);
    CHECK(((float *)readBack(mtlOf(d)).data())[0] == 0.375f, "depth mask off: no clear");
    gl::ClearBufferfv(GL_DEPTH, 0, one);
    CHECK(((float *)readBack(mtlOf(d)).data())[0] == 1.0f, "depth clear clamped to 1");
    // RGBA8 clamps.
    float big[4] = {2, -1, 0.5f, 9};
    gl::ClearBufferfv(GL_COLOR, 0, big);
    auto pc = readBack(mtlOf(c0));
    CHECK(pc[0] == 255 && pc[1] == 0 && pc[2] == 128 && pc[3] == 255, "unorm clamp %d %d %d %d", pc[0], pc[1], pc[2], pc[3]);
    // glClear clears every draw buffer with the clear colour; GL_NONE draw buffers are skipped.
    gl::ClearColor(0, 0, 1, 1);
    GLenum skip1[3] = {GL_COLOR_ATTACHMENT0, GL_NONE, GL_COLOR_ATTACHMENT2};
    gl::ClearBufferfv(GL_COLOR, 1, v1);
    gl::DrawBuffers(3, skip1);
    gl::Clear(GL_COLOR_BUFFER_BIT);
    auto q0 = readBack(mtlOf(c0)), q1 = readBack(mtlOf(c1)), q2 = readBack(mtlOf(c2));
    px4f(q1, mtlOf(c1), 3, 3, got);
    CHECK(q0[2] == 255 && q0[0] == 0, "glClear draw buffer 0");
    CHECK(near4(got, want1, 1e-6f), "glClear skipped GL_NONE draw buffer (still the earlier value)");
    px4f(q2, mtlOf(c2), 3, 3, got);
    float blue[4] = {0, 0, 1, 1};
    CHECK(near4(got, blue, 0), "glClear draw buffer 2");
    // Rasterizer discard: no clear.
    g.rasterizerDiscard = true;
    gl::ClearBufferfv(GL_COLOR, 0, red);
    g.rasterizerDiscard = false;
    CHECK(readBack(mtlOf(c0)) == q0, "rasterizer discard: no clear");
    drawBuffers(3);
    // Errors.
    gl::Clear(0x1);
    CHECK(vsm_glGetError() == GL_INVALID_VALUE, "glClear bad bit");
    gl::ClearBufferfv(GL_COLOR, 8, red);
    CHECK(vsm_glGetError() == GL_INVALID_VALUE, "ClearBufferfv index 8");
    gl::ClearBufferfv(GL_DEPTH, 1, red);
    CHECK(vsm_glGetError() == GL_INVALID_VALUE, "ClearBufferfv depth index 1");
    gl::ClearBufferfv(GL_STENCIL, 0, red);
    CHECK(vsm_glGetError() == GL_INVALID_ENUM, "ClearBufferfv stencil");
    // A clear on an image of another framebuffer's open pass ends that pass first (ordering), then is folded.
    GLuint other = makeFbo();
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, d, 0); // shared depth
    gl::DrawBuffers(0, nullptr);
    id<MTLRenderCommandEncoder> eo = m3::ensurePass();
    gl::BindFramebuffer(GL_FRAMEBUFFER, f);
    float half[1] = {0.5f};
    gl::ClearBufferfv(GL_DEPTH, 0, half);
    CHECK(m3::openEncoder() == nil, "pass on the other framebuffer ended (it renders to the cleared image)");
    gl::BindFramebuffer(GL_FRAMEBUFFER, other);
    CHECK(m3::ensurePass() != eo, "new pass on the other framebuffer");
    CHECK(((float *)readBack(mtlOf(d)).data())[5] == 0.5f, "shared depth clear folded into the other framebuffer's pass");
    // A pending clear is executed when the texture is about to be sampled.
    gl::BindFramebuffer(GL_FRAMEBUFFER, f);
    gl::ClearBufferfv(GL_COLOR, 2, v2);
    CHECK(m3::anyPending(), "pending");
    m3::willUseTexture(g.textures.get(c2), m3::EndReason::TextureUse);
    CHECK(!m3::anyPending(), "willUseTexture flushed it");
    CHECK(readBack(mtlOf(c2)) == p2, "flushed clear has the right contents");
    gl::BindFramebuffer(GL_FRAMEBUFFER, 0);
    CHECK_NO_ERROR("clears");
}

static void testArrayLayers() {
    GLuint f = makeFbo();
    GLuint arr = makeTex(kRGBA16F, 16, 16, 3);
    float a[4] = {1, 2, 3, 4}, b[4] = {5, 6, 7, 8}, zero[4] = {0, 0, 0, 0};
    for (int i = 0; i < 3; i++) {
        gl::FramebufferTextureLayer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, arr, 0, i);
        gl::ClearBufferfv(GL_COLOR, 0, zero);
    }
    gl::FramebufferTextureLayer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, arr, 0, 1);
    gl::ClearBufferfv(GL_COLOR, 0, a);          // pending on slice 1
    m3::ensurePass();
    gl::ClearBufferfv(GL_COLOR, 0, b);          // clear draw into slice 1... then
    gl::ClearBufferfv(GL_COLOR, 0, a);          // ...back to a
    float got[4];
    id<MTLTexture> t = mtlOf(arr);
    for (int s = 0; s < 3; s++) {
        auto p = readBack(t, (uint32_t)s);
        px4f(p, t, 7, 7, got);
        CHECK(near4(got, s == 1 ? a : zero, 0), "slice %d: %f %f %f %f", s, got[0], got[1], got[2], got[3]);
    }
    gl::BindFramebuffer(GL_FRAMEBUFFER, 0);
    (void)f;
    CHECK_NO_ERROR("array layers");
}

static void testCompleteness() {
    GLuint f = makeFbo();
    CHECK(gl::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_INCOMPLETE_MISSING_ATTACHMENT, "no attachments");
    CHECK(m3::ensurePass() == nil && vsm_glGetError() == GL_INVALID_FRAMEBUFFER_OPERATION, "draw into incomplete: error");
    float red[4] = {1, 0, 0, 1};
    gl::ClearBufferfv(GL_COLOR, 0, red);
    CHECK(vsm_glGetError() == GL_INVALID_FRAMEBUFFER_OPERATION, "clear into incomplete: error");
    // An attachment with no storage.
    GLuint nostore;
    gl::GenTextures(1, &nostore);
    gl::BindTexture(GL_TEXTURE_2D, nostore);
    gl::BindTexture(GL_TEXTURE_2D, 0);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, nostore, 0);
    CHECK(gl::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_INCOMPLETE_ATTACHMENT, "no storage");
    // A depth texture at a colour point.
    GLuint d = makeTex(kDepth, 16, 16);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, d, 0);
    CHECK(gl::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_INCOMPLETE_ATTACHMENT, "depth at colour");
    // A colour texture at the depth point.
    GLuint c = makeTex(kRGBA8, 16, 16);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, c, 0);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, c, 0);
    CHECK(gl::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_INCOMPLETE_ATTACHMENT, "colour at depth");
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, 0, 0);
    // A layer out of range.
    GLuint arr = makeTex(kRGBA16F, 16, 16, 3);
    gl::FramebufferTextureLayer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT1, arr, 0, 3);
    CHECK(gl::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_INCOMPLETE_ATTACHMENT, "layer out of range");
    gl::FramebufferTextureLayer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT1, arr, 0, 2);
    CHECK(gl::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE, "complete");
    CHECK(gl::CheckFramebufferStatusEXT(GL_READ_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE, "read target");
    CHECK(gl::CheckFramebufferStatusEXT(0x1234) == 0 && vsm_glGetError() == GL_INVALID_ENUM, "bad target");
    // Draw buffers that name no image do not make it incomplete; neither does the read buffer.
    gl::DrawBuffer(GL_COLOR_ATTACHMENT5);
    gl::ReadBuffer(GL_COLOR_ATTACHMENT7);
    CHECK(gl::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE, "draw/read buffers do not matter (GL 4.1)");
    gl::DrawBuffer(GL_COLOR_ATTACHMENT0);
    gl::ReadBuffer(GL_COLOR_ATTACHMENT0);
    // Mismatched sizes: complete; the render area is the intersection; whole-image clears of the bigger image are
    // limited to the intersection like GL does.
    GLuint big = makeTex(kRGBA8, 24, 20), small = makeTex(kRGBA8, 10, 12), dsm = makeTex(kDepth, 16, 8);
    GLuint m = makeFbo();
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, big, 0);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT1, GL_TEXTURE_2D, small, 0);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, dsm, 0);
    drawBuffers(2);
    CHECK(gl::CheckFramebufferStatusEXT(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE, "mismatched sizes are complete");
    float blackA[4] = {0, 0, 0, 1};
    // Pre-fill big and small through single-attachment framebuffers.
    GLuint pre = makeFbo();
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, big, 0);
    gl::ClearBufferfv(GL_COLOR, 0, blackA);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, small, 0);
    gl::ClearBufferfv(GL_COLOR, 0, blackA);
    m3::flushPendingClears(g.framebuffers.get(pre));
    gl::BindFramebuffer(GL_FRAMEBUFFER, m);
    gl::ClearBufferfv(GL_COLOR, 0, red);
    gl::ClearBufferfv(GL_COLOR, 1, red);
    int pw, ph;
    m3::ensurePass();
    m3::passSize(&pw, &ph);
    CHECK(pw == 10 && ph == 8, "intersection %dx%d", pw, ph);
    auto pb = readBack(mtlOf(big)), ps = readBack(mtlOf(small));
    int redIn = 0, redOut = 0;
    for (int y = 0; y < 20; y++)
        for (int x = 0; x < 24; x++) {
            bool isRed = pb[(size_t)(y * 24 + x) * 4] == 255;
            if (x < 10 && y < 8) redIn += isRed;
            else redOut += isRed;
        }
    CHECK(redIn == 80 && redOut == 0, "big image cleared in the intersection only (%d in, %d outside)", redIn, redOut);
    int sRed = 0;
    for (int y = 0; y < 12; y++)
        for (int x = 0; x < 10; x++) sRed += ps[(size_t)(y * 10 + x) * 4] == 255 && y < 8;
    CHECK(sRed == 80 && ps[(size_t)(10 * 10 + 5) * 4] == 0, "small image: rows above the area untouched");
    gl::BindFramebuffer(GL_FRAMEBUFFER, 0);
    (void)f;
    CHECK_NO_ERROR("completeness");
}

static void testReadSource() {
    Window *w = g.current;
    GLuint f = makeFbo();
    GLuint c0 = makeTex(kRGBA8, 8, 8), c1 = makeTex(kRGBA8, 8, 8);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, c0, 0);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT1, GL_TEXTURE_2D, c1, 0);
    drawBuffers(2);
    float v[4] = {0, 1, 0, 1};
    gl::ClearBufferfv(GL_COLOR, 1, v);
    gl::ReadBuffer(GL_COLOR_ATTACHMENT1);
    m2::AttachmentTarget t = m3::readSource();
    CHECK(t.texture == mtlOf(c1) && t.width == 8, "readSource = colour 1");
    CHECK(readBack(t.texture)[1] == 255, "its pending clear was executed");
    gl::ReadBuffer(GL_NONE);
    t = m3::readSource();
    CHECK(!t.texture && vsm_glGetError() == GL_INVALID_OPERATION, "read buffer NONE");
    gl::BindFramebuffer(GL_FRAMEBUFFER, 0);
    gl::ReadBuffer(GL_FRONT);
    t = m3::readSource();
    CHECK(t.texture == (w->front ? w->front : w->color), "GL_FRONT falls back to colour without M8");
    id<MTLTexture> fake = w->color;
    w->front = [dev.device newTextureWithDescriptor:[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:kDefaultColorFormat width:64 height:48 mipmapped:NO]];
    t = m3::readSource();
    CHECK(t.texture == w->front && t.texture != fake, "GL_FRONT = front");
    w->front = nil;
    gl::ReadBuffer(GL_BACK);
    (void)f;
    CHECK_NO_ERROR("readSource");
}

// The game's water-surface trick and the depth feedback: Transparent framebuffer uses Primary's depth, draw buffers 6
// -> 0 -> 6. Checks that pass boundaries fall where they must.
static void testTransparentSequence() {
    GLuint primary = makeFbo();
    GLuint p0 = makeTex(kRGBA16F, 32, 32), depth = makeTex(kDepth, 32, 32);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, p0, 0);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, depth, 0);
    GLuint trans = makeFbo();
    GLuint t0 = makeTex(kRGBA16F, 32, 32);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, t0, 0);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, depth, 0);
    uint64_t begun = m3::gCounters.passesBegun;
    gl::BindFramebuffer(GL_FRAMEBUFFER, primary);
    float z[4] = {0, 0, 0, 0}, one[1] = {1};
    gl::ClearBufferfv(GL_COLOR, 0, z);
    gl::ClearBufferfv(GL_DEPTH, 0, one);
    m3::ensurePass(); // opaque draws
    gl::BindFramebuffer(GL_FRAMEBUFFER, trans);
    gl::ClearBufferfv(GL_COLOR, 0, z);
    m3::ensurePass(); // transparent draws (sample depth while attached: openPassUse says Depth)
    CHECK(m3::openPassUse(g.textures.get(depth)) == m3::AttachmentUse::Depth, "feedback detected");
    gl::DrawBuffers(0, nullptr);
    m3::ensurePass(); // depth-only water surface
    gl::DrawBuffer(GL_COLOR_ATTACHMENT0);
    m3::ensurePass();
    gl::BindFramebuffer(GL_FRAMEBUFFER, primary);
    m3::ensurePass();
    m3::endPass(m3::EndReason::Other);
    CHECK(m3::gCounters.passesBegun - begun == 5, "5 passes for 5 stretches (%llu)", (unsigned long long)(m3::gCounters.passesBegun - begun));
    gl::BindFramebuffer(GL_FRAMEBUFFER, 0);
    CHECK_NO_ERROR("transparent sequence");
}

// Clears nobody can observe any more are dropped at the end of the frame instead of being executed.
static void testPrune() {
    GLuint f = makeFbo();
    GLuint c = makeTex(kRGBA8, 8, 8), keep = makeTex(kRGBA8, 8, 8);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, c, 0);
    float v[4] = {1, 1, 1, 1};
    gl::ClearBufferfv(GL_COLOR, 0, v);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, keep, 0);
    gl::ClearBufferfv(GL_COLOR, 0, v);
    gl::BindFramebuffer(GL_FRAMEBUFFER, 0);
    gl::DeleteTextures(1, &c); // c is no longer attached anywhere: its clear can never be seen
    uint64_t execd = m3::gCounters.clearsInClearPasses;
    vsm_swap_buffers(nullptr);
    CHECK(m3::anyPending(), "the clear of a texture still attached stays pending");
    CHECK(m3::findPending(mtlOf(keep), 0, 0, m3::AspectColor) >= 0, "kept");
    CHECK(m3::gCounters.clearsInClearPasses == execd, "the dead clear was dropped, not executed");
    // Re-specification (new storage) makes the old clear unobservable too.
    g.textures.get(keep)->mtl = [dev.device newTextureWithDescriptor:[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:8 height:8 mipmapped:NO]];
    vsm_swap_buffers(nullptr);
    CHECK(!m3::anyPending(), "clear on replaced storage dropped");
    gl::DeleteFramebuffers(1, &f);
    CHECK_NO_ERROR("prune");
}

// A clear draw during an occlusion query is not counted (GL clears never are). Needs M7; skipped without it.
static void testClearDuringQuery() {
    GLuint f = makeFbo();
    GLuint c = makeTex(kRGBA8, 16, 16);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, c, 0);
    GLuint q;
    gl::GenQueries(1, &q);
    m3::ensurePass();
    gl::BeginQuery(GL_SAMPLES_PASSED, q);
    if (vsm_glGetError() != GL_NO_ERROR || !g.activeQuery[queryTargetIndex(GL_SAMPLES_PASSED)]) {
        printf("skip clear-during-query (M7 not present)\n");
        gl::BindFramebuffer(GL_FRAMEBUFFER, 0);
        return;
    }
    float v[4] = {1, 0, 1, 1};
    gl::ClearBufferfv(GL_COLOR, 0, v);           // pass open: a clear draw, isolated from the query
    gl::Enable(GL_SCISSOR_TEST);
    gl::Scissor(2, 2, 4, 4);
    gl::ClearBufferfv(GL_COLOR, 0, v);           // scissored: a clear draw
    gl::Disable(GL_SCISSOR_TEST);
    gl::EndQuery(GL_SAMPLES_PASSED);
    m3::endPass(m3::EndReason::Other);
    cmd::commit(cmd::Wait::UntilCompleted);
    GLint result = -1;
    gl::GetQueryObjectiv(q, GL_QUERY_RESULT, &result);
    CHECK(result == 0, "clears are not counted by GL_SAMPLES_PASSED (%d)", result);
    CHECK(readBack(mtlOf(c))[0] == 255, "the clear happened");
    gl::DeleteQueries(1, &q);
    gl::BindFramebuffer(GL_FRAMEBUFFER, 0);
    (void)f;
    CHECK_NO_ERROR("clear during query");
}

// ---- timings ---------------------------------------------------------------------------------------------------------

static double nsPer(std::chrono::steady_clock::time_point a, std::chrono::steady_clock::time_point b, int n) {
    return std::chrono::duration<double, std::nano>(b - a).count() / n;
}

static void timings() {
    using clk = std::chrono::steady_clock;
    GLuint a = makeFbo();
    GLuint ca[4] = {makeTex(kRGBA16F, 64, 64), makeTex(kRGBA8, 64, 64), makeTex(kRGBA8, 64, 64), makeTex(kRGBA16F, 64, 64)};
    GLuint d = makeTex(kDepth, 64, 64);
    for (int i = 0; i < 4; i++) gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0 + (GLenum)i, GL_TEXTURE_2D, ca[i], 0);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, d, 0);
    drawBuffers(4);
    GLuint b = makeFbo();
    GLuint cb = makeTex(kRGBA8, 64, 64);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, cb, 0);
    gl::BindFramebuffer(GL_FRAMEBUFFER, a);
    m3::ensurePass();
    const int N = 10000000;
    auto t0 = clk::now();
    uintptr_t sink = 0;
    for (int i = 0; i < N; i++) sink += (uintptr_t)(__bridge void *)m3::ensurePass();
    auto t1 = clk::now();
    Texture *other = g.textures.get(cb), *att = g.textures.get(d);
    for (int i = 0; i < N; i++) sink += (uintptr_t)m3::openPassUse(other) + (uintptr_t)m3::openPassUse(att);
    auto t2 = clk::now();
    for (int i = 0; i < N; i++) m3::willUseTexture(other, m3::EndReason::TextureUse);
    auto t3 = clk::now();
    const int M = 200000;
    for (int i = 0; i < M; i++) {
        gl::BindFramebuffer(GL_FRAMEBUFFER, b);
        gl::BindFramebuffer(GL_FRAMEBUFFER, a);
        sink += (uintptr_t)(__bridge void *)m3::ensurePass();
    }
    auto t4 = clk::now();
    printf("time ensurePass (pass open, nothing changed): %.2f ns\n", nsPer(t0, t1, N));
    printf("time openPassUse (5 attachments, miss + hit): %.2f ns per pair\n", nsPer(t1, t2, N));
    printf("time willUseTexture (not attached, nothing pending): %.2f ns\n", nsPer(t2, t3, N));
    printf("time bind B, bind A, ensurePass (keeps A's pass): %.2f ns\n", nsPer(t3, t4, M));
    // Pass begin + end, 4 colour + depth, alternating framebuffers; commit every 100 passes.
    const int P = 20000;
    auto t5 = clk::now();
    for (int i = 0; i < P; i++) {
        gl::BindFramebuffer(GL_FRAMEBUFFER, (i & 1) ? b : a);
        sink += (uintptr_t)(__bridge void *)m3::ensurePass();
        if (i % 100 == 99) {
            m3::endPass(m3::EndReason::Commit);
            cmd::commit();
        }
    }
    auto t6 = clk::now();
    printf("time pass switch (end + begin, 4 colour + depth / 1 colour): %.2f us\n", nsPer(t5, t6, P) / 1000);
    // Recording a whole-image clear (pending) and folding it: 5 clears + pass begin.
    m3::endPass(m3::EndReason::Other);
    cmd::commit(cmd::Wait::UntilCompleted);
    float z[4] = {0, 0, 0, 0};
    gl::BindFramebuffer(GL_FRAMEBUFFER, a);
    auto t7 = clk::now();
    for (int i = 0; i < P; i++) {
        for (int k = 0; k < 4; k++) gl::ClearBufferfv(GL_COLOR, k, z);
        gl::ClearBufferfv(GL_DEPTH, 0, z);
        m3::ensurePass();
        m3::endPass(m3::EndReason::Other);
        if (i % 100 == 99) cmd::commit();
    }
    auto t8 = clk::now();
    printf("time 5 x glClearBufferfv + pass begin/end (Primary-like): %.2f us\n", nsPer(t7, t8, P) / 1000);
    m3::ensurePass();
    auto t9 = clk::now();
    for (int i = 0; i < P; i++) {
        gl::ClearBufferfv(GL_COLOR, 1, z);
        if (i % 1000 == 999) {
            m3::endPass(m3::EndReason::Other);
            cmd::commit();
            m3::ensurePass();
        }
    }
    auto t10 = clk::now();
    printf("time glClearBufferfv as a clear draw (pass open): %.2f us\n", nsPer(t9, t10, P) / 1000);
    m3::endPass(m3::EndReason::Other);
    cmd::commit(cmd::Wait::UntilCompleted);
    gl::BindFramebuffer(GL_FRAMEBUFFER, 0);
    if (sink == 42) printf(" ");
    vsm_glGetError();
}

int main() {
    setenv("MTL_DEBUG_LAYER", "1", 0);
    setenv("MTL_SHADER_VALIDATION", "1", 0);
    setenv("MTL_DEBUG_LAYER_ERROR_MODE", "assert", 0);
    if (vsm_offscreen_attach(64, 48, 24, 8) != 0) {
        printf("FAIL: no offscreen context\n");
        return 1;
    }
    testDefaultFramebuffer();
    testPassReuse();
    testLayouts();
    testClears();
    testArrayLayers();
    testCompleteness();
    testReadSource();
    testTransparentSequence();
    testPrune();
    testClearDuringQuery();
    if (!getenv("M3_NO_TIMINGS")) timings();
    m3::endPass(m3::EndReason::Other);
    cmd::commit(cmd::Wait::UntilCompleted);
    printf("m3: %d checks, %d failures (M2 %s; passes begun %llu, clears folded %llu, clear passes %llu, clear draws %llu)\n", gChecks,
           gFailures, gM2Present ? "real" : "stand-in", (unsigned long long)m3::gCounters.passesBegun,
           (unsigned long long)m3::gCounters.clearsFolded, (unsigned long long)m3::gCounters.clearPasses,
           (unsigned long long)m3::gCounters.clearDraws);
    vsm_context_shutdown();
    return gFailures ? 1 : 0;
}
