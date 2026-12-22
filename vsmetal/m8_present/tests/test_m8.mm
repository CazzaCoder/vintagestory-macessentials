// M8 unit tests, headless (no window): offscreen present, the flip's orientation, the front/back exchange read through
// M7's glReadPixels(GL_FRONT/GL_BACK), the size/scale sync on a window-less view, occluded presents not stalling,
// repeated swap intervals, the pacing ring. With VSM_M8_BENCH=1 also times the flip copy at 3456x2234 (GPU) and the
// CPU side of present.
#import <AppKit/AppKit.h>
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <vector>

#include "m8_present/m8_internal.h"
#include "vsm_entrypoints.h"
#include "vsmetal.h"

using namespace vsm;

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

extern "C" {
GLenum vsm_glGetError(void);
void vsm_glClearColor(GLfloat, GLfloat, GLfloat, GLfloat);
void vsm_glClear(GLbitfield);
void vsm_glEnable(GLenum);
void vsm_glDisable(GLenum);
void vsm_glScissor(GLint, GLint, GLsizei, GLsizei);
void vsm_glReadBuffer(GLenum);
void vsm_glReadPixels(GLint, GLint, GLsizei, GLsizei, GLenum, GLenum, void *);
void vsm_glPixelStorei(GLenum, GLint);
}

static double secs() { return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count(); }

struct RGBA { uint8_t r, g, b, a; };
static RGBA pixelGL(int x, int y) { // glReadPixels of one pixel, GL coordinates
    uint8_t p[4] = {1, 2, 3, 4};
    vsm_glReadPixels(x, y, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, p);
    return {p[0], p[1], p[2], p[3]};
}
static bool same(RGBA a, RGBA b) { return a.r == b.r && a.g == b.g && a.b == b.b && a.a == b.a; }

// Clears a GL rectangle of fb0 (scissored clear, M3).
static void fill(int x, int y, int w, int h, float r, float g, float b, float a) {
    vsm_glEnable(GL_SCISSOR_TEST);
    vsm_glScissor(x, y, w, h);
    vsm_glClearColor(r, g, b, a);
    vsm_glClear(GL_COLOR_BUFFER_BIT);
    vsm_glDisable(GL_SCISSOR_TEST);
}

static id<MTLTexture> sharedTarget(MTLPixelFormat f, int w, int h) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    return [dev.device newTextureWithDescriptor:d];
}

static void testOffscreenPresent() {
    Window *w = g.current;
    VsmStats a, b;
    vsm_get_stats(&a);
    fill(0, 0, 8, 8, 1, 0, 0, 1);
    CHECK(cmd::isOpen(), "work is encoded before the swap");
    id<MTLTexture> colorBefore = w->color;
    vsm_swap_buffers(nullptr);
    vsm_get_stats(&b);
    CHECK(b.frames == a.frames + 1, "frame count %llu -> %llu", (unsigned long long)a.frames, (unsigned long long)b.frames);
    CHECK(!cmd::isOpen(), "the frame command buffer was committed");
    CHECK(w->color == colorBefore && w->front == nil, "offscreen windows keep the weak default: no front/back exchange");
}

static void testFlipOrientation() {
    Window *w = g.current;
    int W = w->fbWidth, H = w->fbHeight; // 64 x 48
    // GL coordinates: bottom half red, top half blue, bottom-left 8x8 green, top-right 8x8 white.
    fill(0, 0, W, H / 2, 1, 0, 0, 1);
    fill(0, H / 2, W, H - H / 2, 0, 0, 1, 1);
    fill(0, 0, 8, 8, 0, 1, 0, 1);
    fill(W - 8, H - 8, 8, 8, 1, 1, 1, 1);
    CHECK(same(pixelGL(1, 1), RGBA{0, 255, 0, 255}), "GL bottom-left is green");
    CHECK(same(pixelGL(W - 2, H - 2), RGBA{255, 255, 255, 255}), "GL top-right is white");
    m3::endPass(m3::EndReason::Other);
    m3::flushPendingClears(&w->fb0);
    for (MTLPixelFormat f : {MTLPixelFormatBGRA8Unorm, MTLPixelFormatRGBA8Unorm}) {
        id<MTLTexture> dst = sharedTarget(f, W, H);
        m8::detail::encodeFlip(cmd::current(), w->color, dst);
        cmd::commit(cmd::Wait::UntilCompleted);
        std::vector<uint8_t> px((size_t)W * H * 4);
        [dst getBytes:px.data() bytesPerRow:W * 4 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
        bool bgra = f == MTLPixelFormatBGRA8Unorm;
        auto at = [&](int x, int row) { // screen order: row 0 is the top of the window
            const uint8_t *p = &px[((size_t)row * W + x) * 4];
            return bgra ? RGBA{p[2], p[1], p[0], p[3]} : RGBA{p[0], p[1], p[2], p[3]};
        };
        const char *fn = bgra ? "BGRA8" : "RGBA8";
        CHECK(same(at(1, H - 2), RGBA{0, 255, 0, 255}), "%s: green lands bottom-left on screen", fn);
        CHECK(same(at(W - 2, 1), RGBA{255, 255, 255, 255}), "%s: white lands top-right on screen", fn);
        CHECK(same(at(W / 2, 2), RGBA{0, 0, 255, 255}), "%s: blue is the top half", fn);
        CHECK(same(at(W / 2, H - 3), RGBA{255, 0, 0, 255}), "%s: red is the bottom half", fn);
        // Every row is exactly GL's row H-1-y (exact copy, no filtering).
        std::vector<uint8_t> gl((size_t)W * H * 4);
        vsm_glReadPixels(0, 0, W, H, bgra ? GL_BGRA : GL_RGBA, GL_UNSIGNED_BYTE, gl.data());
        int bad = 0;
        for (int y = 0; y < H; y++)
            if (memcmp(&gl[(size_t)y * W * 4], &px[(size_t)(H - 1 - y) * W * 4], (size_t)W * 4)) bad++;
        CHECK(bad == 0, "%s: %d rows differ from glReadPixels flipped", fn, bad);
    }
    CHECK(vsm_glGetError() == GL_NO_ERROR, "no GL error");
}

static void testFrontBack() {
    Window *w = g.current;
    w->front = nil;
    fill(0, 0, w->fbWidth, w->fbHeight, 1, 0, 0, 1); // frame 0: red
    m3::endPass(m3::EndReason::Present);
    m3::flushPendingClears(&w->fb0);
    MTLTextureDescriptor *before = nil;
    id<MTLTexture> c0 = w->color;
    m8::detail::swapFrontAndBack(w);
    cmd::commit();
    CHECK(w->front == c0, "the presented image became the front buffer (no copy)");
    CHECK(w->color && w->color != c0, "a new back buffer");
    CHECK(w->color.pixelFormat == c0.pixelFormat && w->color.width == c0.width && w->color.height == c0.height &&
              w->color.usage == c0.usage && w->color.storageMode == c0.storageMode,
          "front and back have the same descriptor");
    (void)before;
    vsm_glReadBuffer(GL_FRONT);
    CHECK(same(pixelGL(3, 3), RGBA{255, 0, 0, 255}), "after swap 1, GL_FRONT = frame 0 (red)");
    vsm_glReadBuffer(GL_BACK);
    CHECK(same(pixelGL(3, 3), RGBA{0, 0, 0, 0}), "after swap 1, GL_BACK = 0,0,0,0 (as Apple's GL)");

    fill(0, 0, w->fbWidth, w->fbHeight, 0, 1, 0, 1); // frame 1: green
    m3::endPass(m3::EndReason::Present);
    m3::flushPendingClears(&w->fb0);
    m8::detail::swapFrontAndBack(w);
    cmd::commit();
    vsm_glReadBuffer(GL_FRONT);
    CHECK(same(pixelGL(3, 3), RGBA{0, 255, 0, 255}), "after swap 2, GL_FRONT = frame 1 (green)");
    vsm_glReadBuffer(GL_BACK);
    CHECK(same(pixelGL(3, 3), RGBA{255, 0, 0, 255}), "after swap 2, GL_BACK = frame 0 (red), as Apple's GL");
    // Mac Essentials' capture: GL_FRONT, BGR, alignment 1.
    vsm_glReadBuffer(GL_FRONT);
    vsm_glPixelStorei(GL_PACK_ALIGNMENT, 1);
    uint8_t bgr[3] = {};
    vsm_glReadPixels(5, 5, 1, 1, GL_BGR, GL_UNSIGNED_BYTE, bgr);
    CHECK(bgr[0] == 0 && bgr[1] == 255 && bgr[2] == 0, "GL_FRONT BGR capture %d %d %d", bgr[0], bgr[1], bgr[2]);
    vsm_glPixelStorei(GL_PACK_ALIGNMENT, 4);
    vsm_glReadBuffer(GL_BACK);
    // A draw after the exchange goes to the new back buffer.
    fill(0, 0, 4, 4, 0, 0, 1, 1);
    CHECK(same(pixelGL(1, 1), RGBA{0, 0, 255, 255}), "drawing after the exchange lands in the back buffer");
    vsm_glReadBuffer(GL_FRONT);
    CHECK(same(pixelGL(1, 1), RGBA{0, 255, 0, 255}), "... and not in the front buffer");
    vsm_glReadBuffer(GL_BACK);
    CHECK(vsm_glGetError() == GL_NO_ERROR, "no GL error");
    w->front = nil;
}

// A window-less NSView + CAMetalLayer stands in for GLFW's view: the size sync, the backing-scale override, resize
// notifications (M3 reallocates color) and the occluded present (nsWindow nil = not visible) without a window.
static void testLayerSyncAndOccluded() {
    VsmWindowDesc dummy = {};
    (void)dummy;
    Window *w = g.current;
    NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 100, 50)];
    w->offscreen = false;
    w->nsView = view;
    w->layer = [CAMetalLayer layer];
    w->layer.device = dev.device;
    w->layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    // Without a window, convertSizeToBacking uses the main screen's scale (2 on this Mac).
    int S = (int)lround([view convertSizeToBacking:NSMakeSize(1, 1)].width);
    bool resized = m8::detail::syncLayer(w, true);
    CHECK(resized && w->fbWidth == 100 * S && w->fbHeight == 50 * S, "view size -> fb0 %dx%d", w->fbWidth, w->fbHeight);
    CHECK(w->color && (int)w->color.width == 100 * S && (int)w->color.height == 50 * S, "M3 reallocated colour on the resize hook");
    CHECK(w->layer.drawableSize.width == 100 * S && w->layer.drawableSize.height == 50 * S, "drawable size follows");
    CHECK(w->layer.contentsScale == S, "contentsScale %.1f", w->layer.contentsScale);
    CHECK(!m8::detail::syncLayer(w, true), "no change, no resize");
    vsm_window_set_backing_scale(w->glfwWindow, 2.0);
    CHECK(w->fbWidth == 200 && w->fbHeight == 100 && w->color.width == 200, "backing scale 2 -> %dx%d", w->fbWidth, w->fbHeight);
    CHECK(w->layer.contentsScale == 2.0, "contentsScale 2");
    int32_t fw = 0, fh = 0;
    double sc = 0;
    vsm_window_get_framebuffer_size(w->glfwWindow, &fw, &fh, &sc);
    CHECK(fw == 200 && fh == 100 && sc == 2.0, "vsm_window_get_framebuffer_size %dx%d %.1f", fw, fh, sc);
    view.frame = NSMakeRect(0, 0, 120, 60);
    vsm_window_get_framebuffer_size(w->glfwWindow, &fw, &fh, &sc);
    CHECK(fw == 240 && fh == 120 && w->color.width == 240, "a view resize is seen by the size query at once: %dx%d", fw, fh);
    vsm_window_set_backing_scale(w->glfwWindow, 1.0);
    CHECK(w->fbWidth == 120 && w->fbHeight == 60, "backing scale 1 (Retina off) -> %dx%d", w->fbWidth, w->fbHeight);
    vsm_window_set_backing_scale(w->glfwWindow, 0);
    CHECK(w->fbWidth == 120 * S, "scale 0 follows the screen again -> %d", w->fbWidth);

    // Occluded (no NSWindow = never visible): no nextDrawable, the frame still swaps, and nothing blocks.
    m8::setSwapInterval(w, 0);
    CHECK(!w->layer.displaySyncEnabled, "interval 0 -> displaySyncEnabled NO");
    fill(0, 0, 10, 10, 1, 1, 0, 1);
    id<MTLTexture> c0 = w->color;
    double t0 = secs();
    for (int i = 0; i < 10; i++) vsm_swap_buffers(w->glfwWindow);
    double dt = (secs() - t0) / 10;
    CHECK(dt < 0.005, "occluded swap, vsync off: %.3f ms (must not block)", dt * 1e3);
    CHECK(w->front != nil && (w->front == c0 || w->color == c0), "occluded swaps still exchange front and back");
    m8::setSwapInterval(w, 1);
    CHECK(w->layer.displaySyncEnabled, "interval 1 -> displaySyncEnabled YES");
    t0 = secs();
    for (int i = 0; i < 6; i++) vsm_swap_buffers(w->glfwWindow);
    dt = (secs() - t0) / 6;
    CHECK(dt > 0.010 && dt < 0.020, "occluded swap, vsync on: paced at 60 Hz like GLFW's NSGL swap: %.2f ms", dt * 1e3);
    m8::WinPriv *p = m8::detail::priv(w);
    CHECK(p->occludedSkips == 16 && p->presented == 0 && p->nilDrawables == 0, "16 occluded, none presented: %llu %llu",
          (unsigned long long)p->occludedSkips, (unsigned long long)p->presented);
    // Repeated interval: free (no layer write).
    w->layer.displaySyncEnabled = NO; // a write behind our back is not repeated when the value is unchanged
    m8::setSwapInterval(w, 1);
    CHECK(!w->layer.displaySyncEnabled, "same interval again does nothing");
    w->layer.displaySyncEnabled = YES;
    m8::setSwapInterval(w, -1);
    CHECK(w->swapInterval == 1, "adaptive (-1) is treated as 1");
    // Back to an offscreen window for the remaining tests.
    w->layer = nil;
    w->nsView = nil;
    w->offscreen = true;
    w->front = nil;
    vsm_offscreen_resize(64, 48);
    m8::setSwapInterval(w, 1);
    CHECK(vsm_glGetError() == GL_NO_ERROR, "no GL error");
}

static void testIntervals() {
    double out[8];
    {
        std::lock_guard<std::mutex> lock(m8::detail::intervalLock());
        for (int i = 0; i < 20000; i++) m8::detail::recordInterval(i);
    }
    int n = vsm_copy_present_intervals(out, 8);
    CHECK(n == 8 && out[0] == 19992 && out[7] == 19999, "newest last, ring wraps: n=%d first=%.0f last=%.0f", n, out[0], out[7]);
}

static void bench() {
    const int W = 3456, H = 2234, N = 240;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:W height:H mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> src = [dev.device newTextureWithDescriptor:d];
    d.pixelFormat = MTLPixelFormatBGRA8Unorm;
    d.usage = MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModePrivate; // a drawable's texture is private (framebufferOnly)
    id<MTLTexture> dst = [dev.device newTextureWithDescriptor:d];
    std::vector<double> gpu, cpu;
    for (int i = 0; i < N + 10; i++) {
        VSM_POOL {
            id<MTLCommandBuffer> cb = [dev.queue commandBuffer];
            double t0 = secs();
            m8::detail::encodeFlip(cb, src, dst);
            double t1 = secs();
            [cb commit];
            [cb waitUntilCompleted];
            if (i >= 10) {
                gpu.push_back((cb.GPUEndTime - cb.GPUStartTime) * 1e3);
                cpu.push_back((t1 - t0) * 1e6);
            }
        }
    }
    std::sort(gpu.begin(), gpu.end());
    std::sort(cpu.begin(), cpu.end());
    printf("BENCH flip copy 3456x2234 GPU ms: min %.3f median %.3f p90 %.3f max %.3f (command buffer start-to-end, alone)\n",
           gpu[0], gpu[N / 2], gpu[N * 9 / 10], gpu[N - 1]);
    printf("BENCH flip copy encode CPU us: median %.1f p90 %.1f\n", cpu[N / 2], cpu[N * 9 / 10]);
    // Several flips back to back in one command buffer: the marginal cost (no command-buffer overhead).
    VSM_POOL {
        id<MTLCommandBuffer> cb = [dev.queue commandBuffer];
        for (int i = 0; i < 50; i++) m8::detail::encodeFlip(cb, src, dst);
        [cb commit];
        [cb waitUntilCompleted];
        printf("BENCH flip copy 3456x2234, 50 in one command buffer: %.3f ms each\n", (cb.GPUEndTime - cb.GPUStartTime) * 1e3 / 50);
    }
    // CPU side of a whole offscreen-window swap through core (end pass, flush clears, present = commit, hooks).
    Window *w = g.current;
    (void)w;
    std::vector<double> sw;
    for (int i = 0; i < 2000; i++) {
        fill(0, 0, 4, 4, 1, 0, 0, 1);
        double t0 = secs();
        vsm_swap_buffers(nullptr);
        sw.push_back((secs() - t0) * 1e6);
    }
    std::sort(sw.begin(), sw.end());
    printf("BENCH vsm_swap_buffers (offscreen window, one clear) CPU us: median %.1f p90 %.1f\n", sw[1000], sw[1800]);
}

int main() {
    setenv("MTL_DEBUG_LAYER", "1", 0);
    @autoreleasepool {
        // A process with AppKit and no visible window is napped: its timers are coalesced and a 7 ms usleep took
        // 200 ms (measured). The occluded-pacing check needs real timers. (GLFW's NSGL sleep in the game is subject to
        // the same App Nap behaviour while the game's window is hidden.)
        id activity = [[NSProcessInfo processInfo] beginActivityWithOptions:NSActivityUserInitiated | NSActivityLatencyCritical
                                                                      reason:@"vsmetal M8 tests"];
        (void)activity;
        if (vsm_offscreen_attach(64, 48, 24, 8) != 0) {
            printf("no Metal device\n");
            return 1;
        }
        printf("renderer: %s\n", dev.device.name.UTF8String);
        testOffscreenPresent();
        testFlipOrientation();
        testFrontBack();
        testLayerSyncAndOccluded();
        testIntervals();
        if (getenv("VSM_M8_BENCH")) bench();
        vsm_context_shutdown();
    }
    printf("%d checks, %d failures\n", gChecks, gFailures);
    return gFailures ? 1 : 0;
}
