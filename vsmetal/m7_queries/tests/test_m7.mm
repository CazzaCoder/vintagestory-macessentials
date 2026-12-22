// M7 unit tests: occlusion queries and readback, on the real Metal device, offscreen.
//
// Runs without M1, M2, M3 or M6: the tests stand in for them by filling the fields those modules own
// (Window::color, Texture::mtl, Buffer::mtl ...) with hand-made Metal objects, and by encoding their own render
// passes, calling m7::configurePass / passBegan / passEnded the way M3 will.
//
// Run with MTL_DEBUG_LAYER=1 (the test sets it if unset, before the device is created).
// VSM_M7_BENCH=1 also times the video-recorder path at 3456x2234 (run that through the heavy-suite lock).
#include <mach/mach_time.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vector>

#include "vsm/modules.h"
#include "vsm_entrypoints.h"
#include "m7_queries/m7_internal.h"

using namespace vsm;

static int failures = 0, checks = 0;
#define CHECK(cond)                                                                                                  \
    do {                                                                                                             \
        checks++;                                                                                                    \
        if (!(cond)) {                                                                                               \
            failures++;                                                                                              \
            if (failures < 60) printf("FAIL line %d: %s\n", __LINE__, #cond);                                        \
        }                                                                                                            \
    } while (0)
#define CHECK_ERR(e) CHECK(gl::GetError() == (GLenum)(e))

static double nowMs() {
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    return (double)mach_absolute_time() * tb.numer / tb.denom * 1e-6;
}

// =================================================================================================================
// Helpers
// =================================================================================================================

static id<MTLTexture> makeTex(MTLPixelFormat f, int w, int h, MTLStorageMode sm = MTLStorageModeShared) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:w height:h mipmapped:NO];
    d.storageMode = sm;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    return [dev.device newTextureWithDescriptor:d];
}

static uint8_t pat(int x, int y, int c) { return (uint8_t)((x * 7 + y * 13 + c * 61 + 5) & 255); }

// RGBA8 texture whose texel (x, y) channel c (in RGBA order) is pat(x, y, c); stored as BGRA if bgra.
static id<MTLTexture> patternTex(int w, int h, bool bgra) {
    id<MTLTexture> t = makeTex(bgra ? MTLPixelFormatBGRA8Unorm : MTLPixelFormatRGBA8Unorm, w, h);
    std::vector<uint8_t> px((size_t)w * h * 4);
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++)
            for (int c = 0; c < 4; c++) {
                int mc = bgra ? (c == 0 ? 2 : c == 2 ? 0 : c) : c;
                px[((size_t)y * w + x) * 4 + mc] = pat(x, y, c);
            }
    [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:px.data() bytesPerRow:(NSUInteger)w * 4];
    return t;
}

// Independent reference: GL's conversion of normalised value v (0..1 or float) to one component of `type`.
static void refComponent(double v, GLenum type, uint8_t *o) {
    auto cl = [](double a, double lo, double hi) { return a < lo ? lo : a > hi ? hi : a; };
    switch (type) {
    case GL_UNSIGNED_BYTE: *o = (uint8_t)llround(cl(v, 0, 1) * 255); break;
    case GL_BYTE: *(int8_t *)o = (int8_t)llround(cl(v, -1, 1) * 127); break;
    case GL_UNSIGNED_SHORT: { uint16_t s = (uint16_t)llround(cl(v, 0, 1) * 65535); memcpy(o, &s, 2); break; }
    case GL_SHORT: { int16_t s = (int16_t)llround(cl(v, -1, 1) * 32767); memcpy(o, &s, 2); break; }
    case GL_UNSIGNED_INT: { uint32_t s = (uint32_t)llround(cl(v, 0, 1) * 4294967295.0); memcpy(o, &s, 4); break; }
    case GL_INT: { int32_t s = (int32_t)llround(cl(v, -1, 1) * 2147483647.0); memcpy(o, &s, 4); break; }
    case GL_FLOAT: { float f = (float)v; memcpy(o, &f, 4); break; }
    case GL_HALF_FLOAT: { __fp16 h = (__fp16)(float)v; memcpy(o, &h, 2); break; }
    }
}

static int typeSize(GLenum t) {
    switch (t) {
    case GL_UNSIGNED_BYTE: case GL_BYTE: return 1;
    case GL_UNSIGNED_SHORT: case GL_SHORT: case GL_HALF_FLOAT: return 2;
    default: return 4;
    }
}

struct FmtCase { GLenum format; int comps; int ch[4]; };
static const FmtCase kFormats[] = {
    {GL_RGBA, 4, {0, 1, 2, 3}}, {GL_BGRA, 4, {2, 1, 0, 3}}, {GL_RGB, 3, {0, 1, 2}}, {GL_BGR, 3, {2, 1, 0}},
    {GL_RED, 1, {0}}, {GL_GREEN, 1, {1}}, {GL_BLUE, 1, {2}}, {GL_RG, 2, {0, 1}},
};

// Reads (x, y, w, h) with glReadPixels under the given pack state into a sentinel-filled buffer and checks every
// byte: written pixels against `value(px, py, channel)`, everything else untouched. `pixelValue` returns the
// normalised value of channel ch (0..3 RGBA) of source texel (px, py).
template <class F>
static bool checkRead(int srcW, int srcH, int x, int y, int w, int h, GLenum format, int comps, const int *ch, GLenum type,
                      int align, int rowLength, int skipRows, int skipPixels, F pixelValue, bool packed8888 = false, bool rev = false) {
    gl::PixelStorei(GL_PACK_ALIGNMENT, align);
    gl::PixelStorei(GL_PACK_ROW_LENGTH, rowLength);
    gl::PixelStorei(GL_PACK_SKIP_ROWS, skipRows);
    gl::PixelStorei(GL_PACK_SKIP_PIXELS, skipPixels);
    int cs = packed8888 ? 1 : typeSize(type);
    int bpp = cs * comps;
    size_t rowPix = rowLength > 0 ? (size_t)rowLength : (size_t)w;
    size_t stride = (rowPix * bpp + align - 1) / align * align;
    size_t total = (size_t)(skipRows + h + 1) * stride + (size_t)skipPixels * bpp + 64;
    std::vector<uint8_t> buf(total, 0xCD), want(total, 0xCD);
    for (int r = 0; r < h; r++)
        for (int c = 0; c < w; c++) {
            int sx = x + c, sy = y + r;
            if (sx < 0 || sy < 0 || sx >= srcW || sy >= srcH) continue;
            uint8_t *o = want.data() + (size_t)(skipRows + r) * stride + (size_t)(skipPixels + c) * bpp;
            for (int k = 0; k < comps; k++) {
                int dk = rev ? comps - 1 - k : k;
                refComponent(pixelValue(sx, sy, ch[k]), packed8888 ? GL_UNSIGNED_BYTE : type, o + dk * cs);
            }
        }
    gl::ReadPixels(x, y, w, h, format, type, buf.data());
    GLenum e = gl::GetError();
    gl::PixelStorei(GL_PACK_ALIGNMENT, 4);
    gl::PixelStorei(GL_PACK_ROW_LENGTH, 0);
    gl::PixelStorei(GL_PACK_SKIP_ROWS, 0);
    gl::PixelStorei(GL_PACK_SKIP_PIXELS, 0);
    if (e != GL_NO_ERROR) {
        printf("  glReadPixels error 0x%x (format 0x%x type 0x%x)\n", e, format, type);
        return false;
    }
    if (buf != want) {
        for (size_t i = 0; i < total; i++)
            if (buf[i] != want[i]) {
                printf("  first difference at byte %zu: got %u want %u (format 0x%x type 0x%x align %d rowlen %d rect %d,%d %dx%d)\n", i, buf[i],
                       want[i], format, type, align, rowLength, x, y, w, h);
                break;
            }
        return false;
    }
    return true;
}

// =================================================================================================================
// Readback tests
// =================================================================================================================

static void testDefaultFramebufferReadback(Window *w) {
    printf("readback: framebuffer 0\n");
    const int W = w->fbWidth, H = w->fbHeight;
    for (int bgra = 0; bgra < 2; bgra++) {
        w->color = patternTex(W, H, bgra);
        std::vector<uint8_t> out((size_t)W * H * 4, 0);
        CHECK(m7::readDefaultFramebuffer(w, W, H, out.data()) == 0);
        bool ok = true;
        for (int y = 0; y < H && ok; y++)
            for (int x = 0; x < W && ok; x++)
                for (int c = 0; c < 4; c++)
                    if (out[((size_t)y * W + x) * 4 + c] != pat(x, y, c)) ok = false;
        CHECK(ok);
        CHECK(m7::readDefaultFramebuffer(w, W + 1, H, out.data()) != 0); // size mismatch fails
    }

    // Every (format, type, alignment, row length, skip) combination from RGBA8 and BGRA8 storage, byte for byte.
    static const GLenum kTypes[] = {GL_UNSIGNED_BYTE, GL_BYTE, GL_UNSIGNED_SHORT, GL_SHORT, GL_UNSIGNED_INT, GL_INT, GL_FLOAT, GL_HALF_FLOAT};
    auto val = [](int x, int y, int c) { return pat(x, y, c) / 255.0; };
    int combos = 0, bad = 0;
    for (int bgra = 0; bgra < 2; bgra++) {
        w->color = patternTex(W, H, bgra);
        for (const FmtCase &f : kFormats)
            for (GLenum type : kTypes)
                for (int align : {1, 2, 4, 8})
                    for (int rl : {0, W + 3}) {
                        combos++;
                        if (!checkRead(W, H, 0, 0, W, H, f.format, f.comps, f.ch, type, align, rl, 0, 0, val)) bad++;
                    }
        // packed 8_8_8_8 types
        for (int k = 0; k < 2; k++) {
            const FmtCase &f = kFormats[k];
            for (int align : {1, 4, 8}) {
                combos += 2;
                if (!checkRead(W, H, 0, 0, W, H, f.format, 4, f.ch, GL_UNSIGNED_INT_8_8_8_8_REV, align, 0, 0, 0, val, true, false)) bad++;
                if (!checkRead(W, H, 0, 0, W, H, f.format, 4, f.ch, GL_UNSIGNED_INT_8_8_8_8, align, 0, 0, 0, val, true, true)) bad++;
            }
        }
        // sub-rectangles, skips, odd widths
        for (const FmtCase &f : kFormats)
            for (int align : {1, 4, 8}) {
                combos += 2;
                if (!checkRead(W, H, 3, 2, 11, 7, f.format, f.comps, f.ch, GL_UNSIGNED_BYTE, align, 19, 3, 5, val)) bad++;
                if (!checkRead(W, H, 1, 1, 5, 3, f.format, f.comps, f.ch, GL_FLOAT, align, 0, 1, 2, val)) bad++;
            }
        // clipping: rectangles hanging off every side; outside pixels stay untouched
        for (const FmtCase &f : {kFormats[0], kFormats[1], kFormats[3]})
            for (int r = 0; r < 5; r++) {
                static const int rects[5][4] = {{-4, -3, 12, 9}, {W - 5, H - 4, 12, 9}, {-2, 5, W + 4, 3}, {W + 2, 0, 4, 4}, {-10, -10, 5, 5}};
                combos++;
                if (!checkRead(W, H, rects[r][0], rects[r][1], rects[r][2], rects[r][3], f.format, f.comps, f.ch, GL_UNSIGNED_BYTE, 4, 0, 0, 0, val)) bad++;
            }
    }
    printf("  %d combinations, %d wrong\n", combos, bad);
    CHECK(bad == 0);

    // Front buffer (Mac Essentials: BGR, alignment 1, GL_FRONT on framebuffer 0).
    w->color = patternTex(W, H, false);
    id<MTLTexture> back = w->color;
    w->front = patternTex(W, H, true);
    // make the front differ from the back: front holds pat(x+1, y, c)
    {
        std::vector<uint8_t> px((size_t)W * H * 4);
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
                for (int c = 0; c < 4; c++) px[((size_t)y * W + x) * 4 + (c == 0 ? 2 : c == 2 ? 0 : c)] = pat(x + 1, y, c);
        [w->front replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:px.data() bytesPerRow:(NSUInteger)W * 4];
    }
    gl::ReadBuffer(GL_FRONT);
    CHECK_ERR(GL_NO_ERROR);
    CHECK(checkRead(W, H, 0, 0, W, H, GL_BGR, 3, kFormats[3].ch, GL_UNSIGNED_BYTE, 1, 0, 0, 0, [](int x, int y, int c) { return pat(x + 1, y, c) / 255.0; }));
    gl::ReadBuffer(GL_BACK);
    CHECK(checkRead(W, H, 0, 0, W, H, GL_BGR, 3, kFormats[3].ch, GL_UNSIGNED_BYTE, 1, 0, 0, 0, val));
    w->front = nil;
    w->color = back;
}

// An application framebuffer whose colour attachment 0 is `mtl` (hand-made: stands in for M2's storage).
struct AppFbo {
    GLuint fbo = 0, tex = 0;
    Texture *t = nullptr;
};
static AppFbo makeFbo(id<MTLTexture> mtl, bool alphaIsOne, GLenum attachment = GL_COLOR_ATTACHMENT0) {
    AppFbo a;
    gl::GenTextures(1, &a.tex);
    gl::BindTexture(GL_TEXTURE_2D, a.tex);
    a.t = g.textures.get(a.tex);
    a.t->mtl = mtl;
    a.t->mtlFormat = mtl.pixelFormat;
    a.t->width = (int)mtl.width;
    a.t->height = (int)mtl.height;
    a.t->levels = 1;
    a.t->alphaIsOne = alphaIsOne;
    a.t->isDepth = attachment == GL_DEPTH_ATTACHMENT;
    gl::GenFramebuffers(1, &a.fbo);
    gl::BindFramebuffer(GL_FRAMEBUFFER, a.fbo);
    gl::FramebufferTexture2D(GL_FRAMEBUFFER, attachment, GL_TEXTURE_2D, a.tex, 0);
    CHECK_ERR(GL_NO_ERROR);
    return a;
}
static void dropFbo(AppFbo &a) {
    gl::BindFramebuffer(GL_FRAMEBUFFER, 0);
    gl::DeleteFramebuffers(1, &a.fbo);
    gl::DeleteTextures(1, &a.tex);
}

static void testFramebufferObjects() {
    printf("readback: framebuffer objects (alphaIsOne, float, 16-bit, depth)\n");
    const int W = 13, H = 9;
    auto val = [](int x, int y, int c) { return pat(x, y, c) / 255.0; };

    // RGB8 stored as RGBA8 with alphaIsOne: alpha reads as 1 whatever is stored.
    {
        AppFbo a = makeFbo(patternTex(W, H, false), true);
        auto v1 = [](int x, int y, int c) { return c == 3 ? 1.0 : pat(x, y, c) / 255.0; };
        CHECK(checkRead(W, H, 0, 0, W, H, GL_RGBA, 4, kFormats[0].ch, GL_UNSIGNED_BYTE, 4, 0, 0, 0, v1));
        CHECK(checkRead(W, H, 0, 0, W, H, GL_BGRA, 4, kFormats[1].ch, GL_UNSIGNED_BYTE, 4, 0, 0, 0, v1));
        CHECK(checkRead(W, H, 0, 0, W, H, GL_RGBA, 4, kFormats[0].ch, GL_FLOAT, 4, 0, 0, 0, v1));
        dropFbo(a);
        AppFbo b = makeFbo(patternTex(W, H, true), true);
        CHECK(checkRead(W, H, 0, 0, W, H, GL_BGRA, 4, kFormats[1].ch, GL_UNSIGNED_BYTE, 4, 0, 0, 0, v1));
        CHECK(checkRead(W, H, 2, 1, 7, 5, GL_RGBA, 4, kFormats[0].ch, GL_UNSIGNED_BYTE, 4, 0, 0, 0, v1));
        dropFbo(b);
        (void)val;
    }
    // Float formats: values outside [0, 1] survive FLOAT reads and clamp for UNSIGNED_BYTE.
    auto fval = [](int x, int y, int c) { return (double)(float)((x * 3 + y * 5 + c * 7) % 23 * 0.0625 - 0.25); }; // exact in half and float
    struct F { MTLPixelFormat f; int ch; int bytes; bool half; };
    for (F f : {F{MTLPixelFormatRGBA32Float, 4, 4, false}, F{MTLPixelFormatRGBA16Float, 4, 2, true}, F{MTLPixelFormatR16Float, 1, 2, true},
                F{MTLPixelFormatRG32Float, 2, 4, false}}) {
        id<MTLTexture> t = makeTex(f.f, W, H);
        std::vector<uint8_t> px((size_t)W * H * f.ch * f.bytes);
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
                for (int c = 0; c < f.ch; c++) {
                    uint8_t *o = px.data() + (((size_t)y * W + x) * f.ch + c) * f.bytes;
                    float v = (float)fval(x, y, c);
                    if (f.half) { __fp16 h = (__fp16)v; memcpy(o, &h, 2); } else memcpy(o, &v, 4);
                }
        [t replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:px.data() bytesPerRow:(NSUInteger)W * f.ch * f.bytes];
        AppFbo a = makeFbo(t, false);
        int nch = f.ch;
        auto v = [&](int x, int y, int c) { return c < nch ? fval(x, y, c) : c == 3 ? 1.0 : 0.0; };
        CHECK(checkRead(W, H, 0, 0, W, H, GL_RGBA, 4, kFormats[0].ch, GL_FLOAT, 4, 0, 0, 0, v));
        CHECK(checkRead(W, H, 0, 0, W, H, GL_RGB, 3, kFormats[2].ch, GL_FLOAT, 4, 0, 0, 0, v));
        CHECK(checkRead(W, H, 0, 0, W, H, GL_RED, 1, kFormats[4].ch, GL_FLOAT, 4, 0, 0, 0, v));
        CHECK(checkRead(W, H, 0, 0, W, H, GL_RGBA, 4, kFormats[0].ch, GL_UNSIGNED_BYTE, 4, 0, 0, 0, v));
        CHECK(checkRead(W, H, 1, 2, 9, 5, GL_BGRA, 4, kFormats[1].ch, GL_HALF_FLOAT, 2, 0, 0, 0, v));
        dropFbo(a);
    }
    // RGBA16Unorm
    {
        id<MTLTexture> t = makeTex(MTLPixelFormatRGBA16Unorm, W, H);
        std::vector<uint16_t> px((size_t)W * H * 4);
        for (size_t i = 0; i < px.size(); i++) px[i] = (uint16_t)(i * 2654435761u >> 16);
        [t replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:px.data() bytesPerRow:(NSUInteger)W * 8];
        AppFbo a = makeFbo(t, false);
        auto v = [&](int x, int y, int c) { return px[((size_t)y * W + x) * 4 + c] / 65535.0; };
        CHECK(checkRead(W, H, 0, 0, W, H, GL_RGBA, 4, kFormats[0].ch, GL_UNSIGNED_SHORT, 4, 0, 0, 0, v));
        // Apple's GL keeps the top 8 bits (measured: 0x80FF reads 0x80, not 0x81)
        auto v8 = [&](int x, int y, int c) { return (px[((size_t)y * W + x) * 4 + c] >> 8) / 255.0; };
        CHECK(checkRead(W, H, 0, 0, W, H, GL_RGBA, 4, kFormats[0].ch, GL_UNSIGNED_BYTE, 4, 0, 0, 0, v8));
        dropFbo(a);
    }
    // Private storage colour texture (blit path)
    {
        id<MTLTexture> src = patternTex(W, H, false);
        id<MTLTexture> t = makeTex(MTLPixelFormatRGBA8Unorm, W, H, MTLStorageModePrivate);
        id<MTLBlitCommandEncoder> b = cmd::blitEncoder();
        [b copyFromTexture:src toTexture:t];
        [b endEncoding];
        AppFbo a = makeFbo(t, false);
        a.t->lastUseSerial = cmd::serial();
        CHECK(checkRead(W, H, 0, 0, W, H, GL_BGRA, 4, kFormats[1].ch, GL_UNSIGNED_BYTE, 4, 0, 0, 0, val));
        CHECK(checkRead(W, H, 0, 0, W, H, GL_BGR, 3, kFormats[3].ch, GL_UNSIGNED_BYTE, 1, 0, 0, 0, val));
        dropFbo(a);
    }
    // Depth: Depth32Float attachment of an FBO, and framebuffer 0's Depth32Float_Stencil8.
    auto dval = [](int x, int y, int) { return (double)(float)((x * 17 + y * 29) % 97 / 128.0); };
    for (int fb0 = 0; fb0 < 2; fb0++) {
        MTLPixelFormat df = fb0 ? MTLPixelFormatDepth32Float_Stencil8 : MTLPixelFormatDepth32Float;
        int dw = fb0 ? g.current->fbWidth : W, dh = fb0 ? g.current->fbHeight : H;
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:df width:dw height:dh mipmapped:NO];
        d.storageMode = MTLStorageModePrivate;
        d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        id<MTLTexture> t = [dev.device newTextureWithDescriptor:d];
        id<MTLBuffer> up = [dev.device newBufferWithLength:(NSUInteger)dw * dh * 4 options:MTLResourceStorageModeShared];
        float *f = (float *)up.contents;
        for (int y = 0; y < dh; y++)
            for (int x = 0; x < dw; x++) f[y * dw + x] = (float)dval(x, y, 0);
        id<MTLBlitCommandEncoder> b = cmd::blitEncoder();
        [b copyFromBuffer:up sourceOffset:0 sourceBytesPerRow:(NSUInteger)dw * 4 sourceBytesPerImage:(NSUInteger)dw * dh * 4
               sourceSize:MTLSizeMake(dw, dh, 1) toTexture:t destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)
                  options:fb0 ? MTLBlitOptionDepthFromDepthStencil : MTLBlitOptionNone];
        [b endEncoding];
        static const int one[1] = {0};
        if (fb0) {
            id<MTLTexture> keep = g.current->depthStencil;
            g.current->depthStencil = t;
            CHECK(checkRead(dw, dh, 0, 0, dw, dh, GL_DEPTH_COMPONENT, 1, one, GL_FLOAT, 4, 0, 0, 0, dval));
            CHECK(checkRead(dw, dh, 2, 3, 7, 4, GL_DEPTH_COMPONENT, 1, one, GL_UNSIGNED_SHORT, 2, 0, 0, 0, dval));
            g.current->depthStencil = keep;
        } else {
            AppFbo a = makeFbo(t, false, GL_DEPTH_ATTACHMENT);
            a.t->lastUseSerial = cmd::serial();
            CHECK(checkRead(dw, dh, 0, 0, dw, dh, GL_DEPTH_COMPONENT, 1, one, GL_FLOAT, 4, 0, 0, 0, dval));
            CHECK(checkRead(dw, dh, -1, 1, dw, 4, GL_DEPTH_COMPONENT, 1, one, GL_UNSIGNED_INT, 4, 0, 0, 0, dval));
            // colour read of a depth-only FBO: the read buffer has no image
            std::vector<uint8_t> tmp(64);
            gl::ReadPixels(0, 0, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, tmp.data());
            CHECK_ERR(GL_INVALID_OPERATION);
            dropFbo(a);
        }
    }
    // Depth read of an FBO without depth
    {
        AppFbo a = makeFbo(patternTex(W, H, false), false);
        float tmp[4];
        gl::ReadPixels(0, 0, 1, 1, GL_DEPTH_COMPONENT, GL_FLOAT, tmp);
        CHECK_ERR(GL_INVALID_OPERATION);
        gl::ReadBuffer(GL_NONE);
        CHECK_ERR(GL_NO_ERROR);
        uint8_t px[4];
        gl::ReadPixels(0, 0, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
        CHECK_ERR(GL_INVALID_OPERATION);
        dropFbo(a);
    }
}

static void testPackBufferAndErrors(Window *w) {
    printf("readback: pixel pack buffer, errors\n");
    const int W = w->fbWidth, H = w->fbHeight;
    w->color = patternTex(W, H, false);
    GLuint pb;
    gl::GenBuffers(1, &pb);
    gl::BindBuffer(GL_PIXEL_PACK_BUFFER, pb);
    Buffer *b = g.buffers.get(pb);
    const size_t N = (size_t)W * H * 4 + 256;
    gl::BufferData(GL_PIXEL_PACK_BUFFER, (GLsizeiptr)N, nullptr, GL_STREAM_READ); // M1, when linked
    if (!b->mtl) { // M1 not linked: stand in for its storage
        b->mtl = [dev.device newBufferWithLength:N options:MTLResourceStorageModeShared];
        b->size = N;
    }
    CHECK_ERR(GL_NO_ERROR);
    memset(b->mtl.contents, 0xCD, N);
    gl::ReadPixels(0, 0, W, H, GL_BGRA, GL_UNSIGNED_BYTE, (void *)(uintptr_t)128);
    CHECK_ERR(GL_NO_ERROR);
    const uint8_t *p = (const uint8_t *)b->mtl.contents;
    bool ok = p[127] == 0xCD && p[128 + (size_t)W * H * 4] == 0xCD;
    for (int y = 0; y < H && ok; y++)
        for (int x = 0; x < W && ok; x++) {
            const uint8_t *q = p + 128 + ((size_t)y * W + x) * 4;
            ok = q[0] == pat(x, y, 2) && q[1] == pat(x, y, 1) && q[2] == pat(x, y, 0) && q[3] == pat(x, y, 3);
        }
    CHECK(ok);
    gl::ReadPixels(0, 0, W, H, GL_BGRA, GL_UNSIGNED_BYTE, (void *)(uintptr_t)512); // does not fit
    CHECK_ERR(GL_INVALID_OPERATION);
    gl::ReadPixels(0, 0, 2, 2, GL_RGBA, GL_FLOAT, (void *)(uintptr_t)2); // misaligned for float
    CHECK_ERR(GL_INVALID_OPERATION);
    gl::BindBuffer(GL_PIXEL_PACK_BUFFER, 0);
    gl::DeleteBuffers(1, &pb);

    uint8_t px[64];
    gl::ReadPixels(0, 0, -1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
    CHECK_ERR(GL_INVALID_VALUE);
    gl::ReadPixels(0, 0, 1, 1, 0x1234, GL_UNSIGNED_BYTE, px);
    CHECK_ERR(GL_INVALID_ENUM);
    gl::ReadPixels(0, 0, 1, 1, GL_RGBA, 0x1234, px);
    CHECK_ERR(GL_INVALID_ENUM);
    gl::ReadPixels(0, 0, 1, 1, GL_RGB, GL_UNSIGNED_INT_8_8_8_8_REV, px);
    CHECK_ERR(GL_INVALID_OPERATION);
    gl::ReadPixels(0, 0, 1, 1, GL_RGBA, GL_UNSIGNED_SHORT_5_6_5, px); // valid GL, not supported: logged
    CHECK_ERR(GL_INVALID_OPERATION);
    gl::ReadPixels(0, 0, 0, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    CHECK_ERR(GL_NO_ERROR);
}

// GPU work still owed on the source: glReadPixels must wait for it (and count the wait).
static void testSync(Window *w) {
    printf("readback: waits for pending GPU work\n");
    const int W = w->fbWidth, H = w->fbHeight;
    w->color = makeTex(MTLPixelFormatRGBA8Unorm, W, H);
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = w->color;
    d.colorAttachments[0].loadAction = MTLLoadActionClear;
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    d.colorAttachments[0].clearColor = MTLClearColorMake(0.2, 0.4, 0.6, 0.8);
    id<MTLRenderCommandEncoder> e = [cmd::current() renderCommandEncoderWithDescriptor:d];
    [e endEncoding];
    uint64_t before = stats.syncReadbacks;
    std::vector<uint8_t> out((size_t)W * H * 4);
    gl::ReadPixels(0, 0, W, H, GL_RGBA, GL_UNSIGNED_BYTE, out.data());
    CHECK_ERR(GL_NO_ERROR);
    CHECK(stats.syncReadbacks == before + 1);
    CHECK(!cmd::isOpen());
    bool ok = true;
    for (size_t i = 0; i < out.size(); i += 4) ok = ok && out[i] == 51 && out[i + 1] == 102 && out[i + 2] == 153 && out[i + 3] == 204;
    CHECK(ok);
    // Nothing pending: no wait.
    before = stats.syncReadbacks;
    gl::ReadPixels(0, 0, W, H, GL_RGBA, GL_UNSIGNED_BYTE, out.data());
    CHECK(stats.syncReadbacks == before);
}

// =================================================================================================================
// Query tests
// =================================================================================================================

static id<MTLRenderPipelineState> sPipe;
static id<MTLTexture> sTarget; // 64 x 64

static void makePipeline() {
    NSString *src = @"#include <metal_stdlib>\nusing namespace metal;\n"
                     "struct V { float4 p [[position]]; };\n"
                     "vertex V vs(uint vid [[vertex_id]], constant float2 *pos [[buffer(0)]]) { V o; o.p = float4(pos[vid], 0, 1); return o; }\n"
                     "fragment float4 fs() { return float4(1, 0, 0, 1); }\n";
    NSError *err = nil;
    id<MTLLibrary> lib = [dev.device newLibraryWithSource:src options:nil error:&err];
    if (!lib) { printf("shader: %s\n", err.localizedDescription.UTF8String); exit(2); }
    MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
    pd.vertexFunction = [lib newFunctionWithName:@"vs"];
    pd.fragmentFunction = [lib newFunctionWithName:@"fs"];
    pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    sPipe = [dev.device newRenderPipelineStateWithDescriptor:pd error:&err];
    if (!sPipe) { printf("pipeline: %s\n", err.localizedDescription.UTF8String); exit(2); }
    sTarget = makeTex(MTLPixelFormatRGBA8Unorm, 64, 64, MTLStorageModePrivate);
}

// How M3 will drive M7.
static id<MTLRenderCommandEncoder> beginPass() {
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = sTarget;
    d.colorAttachments[0].loadAction = MTLLoadActionClear;
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    m7::configurePass(d);
    id<MTLRenderCommandEncoder> e = [cmd::current() renderCommandEncoderWithDescriptor:d];
    m7::passBegan(e);
    [e setRenderPipelineState:sPipe];
    return e;
}
static void endPass(id<MTLRenderCommandEncoder> e) {
    m7::passEnded();
    [e endEncoding];
}
// Pixel-aligned rectangle [x0, x1) x [y0, y1) on the 64 x 64 target: exactly (x1-x0)*(y1-y0) samples.
static void drawRect(id<MTLRenderCommandEncoder> e, int x0, int y0, int x1, int y1) {
    auto cx = [](int x) { return x / 32.0f - 1; };
    float v[12] = {cx(x0), cx(y0), cx(x1), cx(y0), cx(x1), cx(y1), cx(x0), cx(y0), cx(x1), cx(y1), cx(x0), cx(y1)};
    [e setVertexBytes:v length:sizeof v atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
}
static void drawFull(id<MTLRenderCommandEncoder> e) { drawRect(e, 0, 0, 64, 64); }

static GLint get(GLuint q, GLenum pname) {
    GLint v = -7;
    gl::GetQueryObjectiv(q, pname, &v);
    return v;
}

static void testQueries() {
    printf("queries\n");
    makePipeline();
    GLuint q[3];
    gl::GenQueries(3, q);
    m7::DebugCounts dc0;

    // Draw nothing -> 0. Availability false before commit, true after completion.
    gl::BeginQuery(GL_SAMPLES_PASSED, q[0]);
    CHECK_ERR(GL_NO_ERROR);
    id<MTLRenderCommandEncoder> e = beginPass();
    endPass(e);
    gl::EndQuery(GL_SAMPLES_PASSED);
    CHECK(get(q[0], GL_QUERY_RESULT_AVAILABLE) == GL_FALSE);
    cmd::commit(cmd::Wait::UntilCompleted);
    CHECK(get(q[0], GL_QUERY_RESULT_AVAILABLE) == GL_TRUE);
    CHECK(get(q[0], GL_QUERY_RESULT) == 0);
    dc0 = m7::debugCounts();
    CHECK(dc0.freeSlots == dc0.capacity);

    // A known rectangle -> its exact sample count; the full target -> 4096.
    gl::BeginQuery(GL_SAMPLES_PASSED, q[0]);
    e = beginPass();
    drawRect(e, 8, 8, 40, 24);
    endPass(e);
    gl::EndQuery(GL_SAMPLES_PASSED);
    cmd::commit(cmd::Wait::UntilCompleted);
    CHECK(get(q[0], GL_QUERY_RESULT_AVAILABLE) == GL_TRUE);
    CHECK(get(q[0], GL_QUERY_RESULT) == 32 * 16);

    // Spanning two passes sums; begun before any pass, so the first segment opens in passBegan.
    gl::BeginQuery(GL_SAMPLES_PASSED, q[0]);
    e = beginPass();
    drawRect(e, 8, 8, 40, 24);
    endPass(e);
    e = beginPass();
    drawFull(e);
    endPass(e);
    gl::EndQuery(GL_SAMPLES_PASSED);
    cmd::commit(cmd::Wait::UntilCompleted);
    CHECK(get(q[0], GL_QUERY_RESULT) == 512 + 4096);

    // Begun and ended in the middle of a pass: draws outside the query are not counted.
    e = beginPass();
    drawFull(e);
    gl::BeginQuery(GL_SAMPLES_PASSED, q[0]);
    drawRect(e, 0, 0, 10, 10);
    gl::EndQuery(GL_SAMPLES_PASSED);
    drawFull(e);
    endPass(e);
    cmd::commit(cmd::Wait::UntilCompleted);
    CHECK(get(q[0], GL_QUERY_RESULT) == 100);

    // GL_SAMPLES_PASSED and GL_ANY_SAMPLES_PASSED active at the same time, overlapping.
    e = beginPass();
    gl::BeginQuery(GL_SAMPLES_PASSED, q[0]);
    drawRect(e, 0, 0, 10, 10);               // S only
    gl::BeginQuery(GL_ANY_SAMPLES_PASSED, q[1]);
    CHECK_ERR(GL_NO_ERROR);
    drawRect(e, 0, 0, 5, 4);                 // both
    gl::EndQuery(GL_SAMPLES_PASSED);
    drawRect(e, 0, 0, 3, 3);                 // ANY only
    gl::EndQuery(GL_ANY_SAMPLES_PASSED);
    gl::BeginQuery(GL_ANY_SAMPLES_PASSED, q[2]); // nothing drawn
    gl::EndQuery(GL_ANY_SAMPLES_PASSED);
    endPass(e);
    cmd::commit(cmd::Wait::UntilCompleted);
    CHECK(get(q[0], GL_QUERY_RESULT) == 120);
    CHECK(get(q[1], GL_QUERY_RESULT) == 1);
    CHECK(get(q[2], GL_QUERY_RESULT) == 0);
    // A query object keeps its target.
    gl::BeginQuery(GL_SAMPLES_PASSED, q[1]);
    CHECK_ERR(GL_INVALID_OPERATION);

    // A query with no pass at all: result 0, available once the next command buffer has completed.
    gl::BeginQuery(GL_SAMPLES_PASSED, q[0]);
    gl::EndQuery(GL_SAMPLES_PASSED);
    CHECK(get(q[0], GL_QUERY_RESULT_AVAILABLE) == GL_FALSE);
    cmd::current();
    cmd::commit(cmd::Wait::UntilCompleted);
    CHECK(get(q[0], GL_QUERY_RESULT_AVAILABLE) == GL_TRUE);
    CHECK(get(q[0], GL_QUERY_RESULT) == 0);
    // ... and GL_QUERY_RESULT right away does not hang when nothing is open.
    gl::BeginQuery(GL_SAMPLES_PASSED, q[0]);
    gl::EndQuery(GL_SAMPLES_PASSED);
    CHECK(get(q[0], GL_QUERY_RESULT) == 0);

    // GL_QUERY_RESULT before the result exists: GL blocks; here: commit and wait.
    gl::BeginQuery(GL_SAMPLES_PASSED, q[0]);
    e = beginPass();
    drawRect(e, 0, 0, 7, 3);
    endPass(e);
    gl::EndQuery(GL_SAMPLES_PASSED);
    uint64_t waits = stats.syncReadbacks;
    CHECK(cmd::isOpen());
    CHECK(get(q[0], GL_QUERY_RESULT) == 21);
    CHECK(stats.syncReadbacks == waits + 1);
    CHECK(get(q[0], GL_QUERY_RESULT_AVAILABLE) == GL_TRUE);

    // Committed but maybe not complete: RESULT waits for the committed buffer.
    gl::BeginQuery(GL_SAMPLES_PASSED, q[0]);
    e = beginPass();
    drawRect(e, 0, 0, 9, 9);
    endPass(e);
    gl::EndQuery(GL_SAMPLES_PASSED);
    cmd::commit(cmd::Wait::No);
    CHECK(get(q[0], GL_QUERY_RESULT) == 81);

    // The game's pattern: every frame, read the result if available, then begin/draw/end, then swap (commit, no
    // wait). Never waits; every result that arrives is the right one.
    {
        uint64_t w0 = stats.syncReadbacks;
        int got = 0, wrong = 0;
        bool pending = false;
        int lastSize = 0;
        for (int frame = 0; frame < 200; frame++) {
            if (pending && get(q[0], GL_QUERY_RESULT_AVAILABLE)) {
                got++;
                if (get(q[0], GL_QUERY_RESULT) != lastSize * lastSize) wrong++;
                pending = false;
            }
            e = beginPass();
            drawFull(e);
            if (!pending) {
                lastSize = 1 + frame % 50;
                gl::BeginQuery(GL_SAMPLES_PASSED, q[0]);
                drawRect(e, 0, 0, lastSize, lastSize);
                gl::EndQuery(GL_SAMPLES_PASSED);
                pending = true;
            }
            endPass(e);
            cmd::commit(cmd::Wait::No);
        }
        cmd::waitForCommitted();
        printf("  game pattern: 200 frames, %d results read, %d wrong, %llu waits\n", got, wrong, (unsigned long long)(stats.syncReadbacks - w0));
        // Results arrive a few frames late in this tight loop (no frame pacing); how many arrive depends on how busy
        // the GPU is (43 on a quiet machine, 6-9 under load), so only "some arrive, all right, no waits" is checked.
        CHECK(got >= 1);
        CHECK(wrong == 0);
        CHECK(stats.syncReadbacks == w0);
        if (pending) get(q[0], GL_QUERY_RESULT);
    }

    // Restarting a query whose result was never read discards it (slots come back once the GPU is done).
    gl::BeginQuery(GL_SAMPLES_PASSED, q[0]);
    e = beginPass();
    drawFull(e);
    endPass(e);
    gl::EndQuery(GL_SAMPLES_PASSED);
    gl::BeginQuery(GL_SAMPLES_PASSED, q[0]);
    e = beginPass();
    drawRect(e, 0, 0, 2, 2);
    endPass(e);
    gl::EndQuery(GL_SAMPLES_PASSED);
    cmd::commit(cmd::Wait::UntilCompleted);
    CHECK(get(q[0], GL_QUERY_RESULT) == 4);

    // Delete while active, inside a pass: the pass goes on; the name and the target are free again.
    gl::BeginQuery(GL_SAMPLES_PASSED, q[0]);
    e = beginPass();
    drawFull(e);
    gl::DeleteQueries(1, &q[0]);
    CHECK(g.activeQuery[0] == 0);
    drawFull(e);
    CHECK(!m7::debugCounts().segmentOpen);
    endPass(e);
    cmd::commit(cmd::Wait::UntilCompleted);
    cmd::commit(cmd::Wait::UntilCompleted); // runs the deferred slot release
    gl::BeginQuery(GL_SAMPLES_PASSED, q[2]);
    CHECK_ERR(GL_INVALID_OPERATION);         // q[2] is an ANY_SAMPLES_PASSED query object
    GLuint q3;
    gl::GenQueries(1, &q3);
    CHECK(q3 == q[0]);                       // lowest free name reused
    gl::BeginQuery(GL_SAMPLES_PASSED, q3);
    CHECK_ERR(GL_NO_ERROR);
    gl::EndQuery(GL_SAMPLES_PASSED);
    CHECK(get(q3, GL_QUERY_RESULT) == 0);

    // Errors.
    gl::BeginQuery(GL_SAMPLES_PASSED, q3);
    gl::BeginQuery(GL_SAMPLES_PASSED, q[1]);
    CHECK_ERR(GL_INVALID_OPERATION);         // target already has an active query
    GLint v = -7;
    gl::GetQueryObjectiv(q3, GL_QUERY_RESULT, &v);
    CHECK_ERR(GL_INVALID_OPERATION);         // result of an active query
    CHECK(v == -7);
    gl::BeginQuery(GL_ANY_SAMPLES_PASSED, q3);
    CHECK_ERR(GL_INVALID_OPERATION);         // already active on another target
    gl::EndQuery(GL_SAMPLES_PASSED);
    gl::EndQuery(GL_SAMPLES_PASSED);
    CHECK_ERR(GL_INVALID_OPERATION);         // none active
    gl::BeginQuery(GL_SAMPLES_PASSED, 999);
    CHECK_ERR(GL_INVALID_OPERATION);         // never generated
    gl::BeginQuery(GL_SAMPLES_PASSED, 0);
    CHECK_ERR(GL_INVALID_OPERATION);
    gl::BeginQuery(0x1234, q3);
    CHECK_ERR(GL_INVALID_ENUM);
    {
        // any-mod pass: GL_TIME_ELAPSED and GL_PRIMITIVES_GENERATED are accepted and answer 0, as Apple's GL does
        //; they used to be GL_INVALID_ENUM here.
        GLuint tq[2];
        gl::GenQueries(2, tq);
        gl::BeginQuery(GL_TIME_ELAPSED, tq[0]);
        CHECK_ERR(GL_NO_ERROR);
        gl::BeginQuery(GL_TIME_ELAPSED, tq[1]);
        CHECK_ERR(GL_INVALID_OPERATION);     // one active per target
        gl::EndQuery(GL_TIME_ELAPSED);
        gl::BeginQuery(GL_PRIMITIVES_GENERATED, tq[0]);
        CHECK_ERR(GL_INVALID_OPERATION);     // tq[0] is a TIME_ELAPSED query now
        gl::DeleteQueries(2, tq);
    }
    gl::GetQueryObjectiv(q3, 0x1234, &v);
    CHECK_ERR(GL_INVALID_ENUM);
    GLuint fresh;
    gl::GenQueries(1, &fresh);
    gl::GetQueryObjectiv(fresh, GL_QUERY_RESULT_AVAILABLE, &v);
    CHECK_ERR(GL_INVALID_OPERATION);         // generated but never begun: not a query object yet

    // No slot leaks after all of the above.
    cmd::commit(cmd::Wait::UntilCompleted);
    m7::DebugCounts dc = m7::debugCounts();
    printf("  visibility slots: %u of %u free in %d chunk(s)\n", dc.freeSlots, dc.capacity, dc.chunks);
    CHECK(dc.freeSlots == dc.capacity);
    CHECK(dc.chunks == 1);
    gl::DeleteQueries(1, &q3);
    gl::DeleteQueries(1, &fresh);
    gl::DeleteQueries(2, &q[1]);
}

// =================================================================================================================
// With the real M3 linked: framebuffer 0 from M3, a clear through glClear, a query through m3::ensurePass
// =================================================================================================================

// any-mod pass: the other result getters, glQueryCounter, counterless targets.
static void testAnyModQueries() {
    printf("any-mod: query getters, glQueryCounter, GL_TIME_ELAPSED\n");
    makePipeline();
    GLuint q[3];
    gl::GenQueries(3, q);
    gl::BeginQuery(GL_SAMPLES_PASSED, q[0]);
    id<MTLRenderCommandEncoder> e = beginPass();
    drawRect(e, 0, 0, 16, 8);
    endPass(e);
    gl::EndQuery(GL_SAMPLES_PASSED);
    GLuint u = 0;
    GLint64 i64 = 0;
    GLuint64 u64 = 0;
    gl::GetQueryObjectuiv(q[0], GL_QUERY_RESULT, &u); // waits
    CHECK_ERR(GL_NO_ERROR);
    CHECK(u == 128);
    gl::GetQueryObjecti64v(q[0], GL_QUERY_RESULT, &i64);
    gl::GetQueryObjectui64v(q[0], GL_QUERY_RESULT, &u64);
    CHECK(i64 == 128 && u64 == 128);
    gl::GetQueryObjectuiv(q[0], GL_QUERY_RESULT_AVAILABLE, &u);
    CHECK(u == GL_TRUE);
    gl::GetQueryObjectuiv(q[0], 0x1234, &u);
    CHECK_ERR(GL_INVALID_ENUM);
    gl::GetQueryObjectuiv(q[1], GL_QUERY_RESULT, &u);
    CHECK_ERR(GL_INVALID_OPERATION); // never begun
    gl::GetQueryObjecti64v(9999, GL_QUERY_RESULT, &i64);
    CHECK_ERR(GL_INVALID_OPERATION);
    // GL_TIME_ELAPSED and GL_TIMESTAMP: 0, at once (Apple's answers)
    gl::BeginQuery(GL_TIME_ELAPSED, q[1]);
    gl::GetQueryObjectuiv(q[1], GL_QUERY_RESULT, &u);
    CHECK_ERR(GL_INVALID_OPERATION); // active
    gl::EndQuery(GL_TIME_ELAPSED);
    u64 = 77;
    gl::GetQueryObjectui64v(q[1], GL_QUERY_RESULT, &u64);
    CHECK(u64 == 0);
    gl::GetQueryObjectuiv(q[1], GL_QUERY_RESULT_AVAILABLE, &u);
    CHECK(u == GL_TRUE);
    gl::BeginQuery(GL_PRIMITIVES_GENERATED, q[2]);
    gl::EndQuery(GL_PRIMITIVES_GENERATED);
    GLint iv = 5;
    gl::GetQueryObjectiv(q[2], GL_QUERY_RESULT, &iv);
    CHECK(iv == 0);
    gl::QueryCounter(q[1], GL_TIMESTAMP);
    CHECK_ERR(GL_NO_ERROR);
    i64 = 5;
    gl::GetQueryObjecti64v(q[1], GL_QUERY_RESULT, &i64);
    CHECK(i64 == 0);
    gl::QueryCounter(q[1], GL_TIME_ELAPSED);
    CHECK_ERR(GL_INVALID_ENUM);
    gl::QueryCounter(q[0], GL_TIMESTAMP);
    CHECK_ERR(GL_INVALID_OPERATION); // an occlusion query object
    gl::QueryCounter(4242, GL_TIMESTAMP);
    CHECK_ERR(GL_INVALID_OPERATION); // not generated
    gl::DeleteQueries(3, q);
    CHECK_ERR(GL_NO_ERROR);
}

static void testWithM3(Window *w) {
    printf("with M3: glClear + glReadPixels / readDefaultFramebuffer, query in an M3 pass\n");
    const int W = w->fbWidth, H = w->fbHeight;
    gl::BindFramebuffer(GL_FRAMEBUFFER, 0);
    gl::ClearColor(0.2f, 0.4f, 0.6f, 0.8f);
    gl::Clear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
    CHECK_ERR(GL_NO_ERROR);
    std::vector<uint8_t> out((size_t)W * H * 4, 0);
    CHECK(m7::readDefaultFramebuffer(w, W, H, out.data()) == 0);
    bool ok = true;
    for (size_t i = 0; i < out.size(); i += 4) ok = ok && out[i] == 51 && out[i + 1] == 102 && out[i + 2] == 153 && out[i + 3] == 204;
    CHECK(ok);
    gl::ClearColor(1, 0, 0.5f, 1);
    gl::Clear(GL_COLOR_BUFFER_BIT); // pending clear: glReadPixels must see it
    std::vector<uint8_t> bgr((size_t)W * H * 3, 0);
    gl::PixelStorei(GL_PACK_ALIGNMENT, 1);
    gl::ReadPixels(0, 0, W, H, GL_BGR, GL_UNSIGNED_BYTE, bgr.data());
    gl::PixelStorei(GL_PACK_ALIGNMENT, 4);
    CHECK_ERR(GL_NO_ERROR);
    ok = true;
    for (size_t i = 0; i < bgr.size(); i += 3) ok = ok && bgr[i] == 128 && bgr[i + 1] == 0 && bgr[i + 2] == 255;
    CHECK(ok);

    // glClampColor(GL_CLAMP_READ_COLOR, GL_TRUE) clamps FLOAT / HALF_FLOAT reads of a float buffer to [0, 1]
    // (Apple, measured); GL_FIXED_ONLY and GL_FALSE do not.
    {
        GLuint t, f;
        gl::GenTextures(1, &t);
        gl::BindTexture(GL_TEXTURE_2D, t);
        gl::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA16F, 4, 4, 0, GL_RGBA, GL_FLOAT, nullptr);
        gl::GenFramebuffers(1, &f);
        gl::BindFramebuffer(GL_FRAMEBUFFER, f);
        gl::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, t, 0);
        gl::ClearColor(-0.5f, 0.5f, 2.0f, 1.0f);
        gl::Clear(GL_COLOR_BUFFER_BIT);
        float px[4];
        __fp16 h[4];
        gl::ClampColor(GL_CLAMP_READ_COLOR, GL_TRUE);
        gl::ReadPixels(1, 1, 1, 1, GL_RGBA, GL_FLOAT, px);
        CHECK(px[0] == 0.0f && px[1] == 0.5f && px[2] == 1.0f && px[3] == 1.0f);
        gl::ReadPixels(1, 1, 1, 1, GL_RGBA, GL_HALF_FLOAT, h);
        CHECK((float)h[0] == 0.0f && (float)h[2] == 1.0f);
        gl::ClampColor(GL_CLAMP_READ_COLOR, GL_FIXED_ONLY);
        gl::ReadPixels(1, 1, 1, 1, GL_RGBA, GL_FLOAT, px);
        CHECK(px[0] == -0.5f && px[2] == 2.0f);
        gl::ClampColor(GL_CLAMP_READ_COLOR, GL_FALSE);
        gl::ReadPixels(1, 1, 1, 1, GL_RGBA, GL_FLOAT, px);
        CHECK(px[0] == -0.5f && px[2] == 2.0f);
        gl::ClampColor(GL_CLAMP_READ_COLOR, GL_FIXED_ONLY);
        CHECK_ERR(GL_NO_ERROR);
        gl::BindFramebuffer(GL_FRAMEBUFFER, 0);
        gl::DeleteFramebuffers(1, &f);
        gl::DeleteTextures(1, &t);
    }

    // Occlusion query inside a pass M3 begins (it calls configurePass / passBegan / passEnded).
    MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
    NSString *src = @"#include <metal_stdlib>\nusing namespace metal;\nstruct V { float4 p [[position]]; };\n"
                     "vertex V vs(uint vid [[vertex_id]], constant float2 *pos [[buffer(0)]]) { V o; o.p = float4(pos[vid], 0, 1); return o; }\n"
                     "fragment float4 fs() { return float4(1, 0, 0, 1); }\n";
    id<MTLLibrary> lib = [dev.device newLibraryWithSource:src options:nil error:nil];
    pd.vertexFunction = [lib newFunctionWithName:@"vs"];
    pd.fragmentFunction = [lib newFunctionWithName:@"fs"];
    pd.colorAttachments[0].pixelFormat = w->color.pixelFormat;
    MTLPixelFormat dsf = w->depthStencil ? w->depthStencil.pixelFormat : MTLPixelFormatInvalid;
    pd.depthAttachmentPixelFormat = dsf;
    if (dsf == MTLPixelFormatDepth32Float_Stencil8) pd.stencilAttachmentPixelFormat = dsf;
    id<MTLRenderPipelineState> pipe = [dev.device newRenderPipelineStateWithDescriptor:pd error:nil];
    CHECK(pipe != nil);
    GLuint q;
    gl::GenQueries(1, &q);
    id<MTLRenderCommandEncoder> e = m3::ensurePass();
    CHECK(e != nil);
    if (!e || !pipe) return;
    gl::BeginQuery(GL_SAMPLES_PASSED, q); // mid-pass
    [e setRenderPipelineState:pipe];
    float v[12] = {-1, -1, 1, -1, 1, 1, -1, -1, 1, 1, -1, 1};
    [e setVertexBytes:v length:sizeof v atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    m3::endPass(m3::EndReason::Other);   // spans into a second M3 pass
    e = m3::ensurePass();
    [e setRenderPipelineState:pipe];
    [e setVertexBytes:v length:sizeof v atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    gl::EndQuery(GL_SAMPLES_PASSED);
    CHECK(get(q, GL_QUERY_RESULT_AVAILABLE) == GL_FALSE);
    CHECK(get(q, GL_QUERY_RESULT) == 2 * W * H); // blocking path: M3 ends the pass, commit, wait
    gl::DeleteQueries(1, &q);
    CHECK_ERR(GL_NO_ERROR);
}

// =================================================================================================================
// Benchmark: the video-recorder path (glReadPixels BGRA / UNSIGNED_BYTE of framebuffer 0 every frame)
// =================================================================================================================

static void bench(Window *w) {
    const int W = 3456, H = 2234;
    vsm_offscreen_resize(W, H);
    std::vector<uint8_t> out((size_t)W * H * 4);
    struct Case { const char *name; bool bgraStore; GLenum format; int align; } cases[] = {
        {"BGRA ubyte from RGBA8 (swizzle)", false, GL_BGRA, 4},
        {"BGRA ubyte from BGRA8 (plain copy)", true, GL_BGRA, 4},
        {"RGBA ubyte from RGBA8 (plain copy)", false, GL_RGBA, 4},
        {"BGR ubyte align 1 from RGBA8 (Mac Essentials)", false, GL_BGR, 1},
    };
    printf("bench %dx%d (%.1f MB per frame), CPU time per glReadPixels with nothing pending on the GPU:\n", W, H, W * H * 4 / 1e6);
    for (Case &c : cases) {
        w->color = patternTex(W, H, c.bgraStore);
        gl::PixelStorei(GL_PACK_ALIGNMENT, c.align);
        gl::ReadPixels(0, 0, W, H, c.format, GL_UNSIGNED_BYTE, out.data()); // warm
        const int N = 30;
        double best = 1e9, sum = 0;
        for (int i = 0; i < N; i++) {
            double t0 = nowMs();
            gl::ReadPixels(0, 0, W, H, c.format, GL_UNSIGNED_BYTE, out.data());
            double t = nowMs() - t0;
            sum += t;
            best = t < best ? t : best;
        }
        printf("  %-48s mean %.2f ms, best %.2f ms\n", c.name, sum / N, best);
        gl::PixelStorei(GL_PACK_ALIGNMENT, 4);
    }
    // The same with the frame's GPU work pending (one clear pass), i.e. including commit + wait.
    w->color = makeTex(MTLPixelFormatRGBA8Unorm, W, H);
    double sum = 0;
    const int N = 20;
    for (int i = 0; i < N; i++) {
        MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
        d.colorAttachments[0].texture = w->color;
        d.colorAttachments[0].loadAction = MTLLoadActionClear;
        d.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> e = [cmd::current() renderCommandEncoderWithDescriptor:d];
        [e endEncoding];
        double t0 = nowMs();
        gl::ReadPixels(0, 0, W, H, GL_BGRA, GL_UNSIGNED_BYTE, out.data());
        sum += nowMs() - t0;
    }
    printf("  %-48s mean %.2f ms (includes commit + wait for a full-screen clear)\n", "BGRA from RGBA8 with a pending clear pass", sum / N);
    double t0 = nowMs();
    for (int i = 0; i < N; i++) m7::readDefaultFramebuffer(w, W, H, out.data());
    printf("  %-48s mean %.2f ms\n", "readDefaultFramebuffer (RGBA8, replayer)", (nowMs() - t0) / N);
    // The swizzle alone, in cache-cold memory.
    t0 = nowMs();
    for (int i = 0; i < N; i++) m7::swizzleRB(out.data(), (size_t)W * H, false);
    printf("  %-48s mean %.2f ms\n", "NEON swizzle alone (30.9 MB in place)", (nowMs() - t0) / N);
}

int main() {
    setenv("MTL_DEBUG_LAYER", "1", 0);
    @autoreleasepool {
        if (vsm_offscreen_attach(37, 23, 24, 8) != 0) { printf("offscreen attach failed\n"); return 2; }
        Window *w = g.current;
        printf("device %s, framebuffer 0 %dx%d (color %s: %s)\n", dev.device.name.UTF8String, w->fbWidth, w->fbHeight,
               w->color ? "from M3" : "none (M3 not linked), tests supply it", getenv("MTL_DEBUG_LAYER"));
        if (!w->depthStencil) {
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float_Stencil8 width:w->fbWidth height:w->fbHeight mipmapped:NO];
            d.storageMode = MTLStorageModePrivate;
            d.usage = MTLTextureUsageRenderTarget;
            w->depthStencil = [dev.device newTextureWithDescriptor:d];
        }
        id<MTLTexture> m3color = w->color;
        testDefaultFramebufferReadback(w);
        testFramebufferObjects();
        testPackBufferAndErrors(w);
        testSync(w);
        testQueries();
        testAnyModQueries();
        if (m3color) {
            w->color = m3color;
            testWithM3(w);
        }
        CHECK(gl::GetError() == GL_NO_ERROR);
        if (getenv("VSM_M7_BENCH")) bench(w);
        w->color = m3color;
        cmd::commit(cmd::Wait::UntilCompleted);
    }
    printf("m7: %d checks, %d failures\n", checks, failures);
    return failures ? 1 : 0;
}
