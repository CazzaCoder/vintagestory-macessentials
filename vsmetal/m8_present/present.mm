// M8: presentation and windows. One CAMetalLayer per window replaces GLFW's view layer (layer-hosting); framebuffer
// 0 is M3's offscreen texture in GL row order and is copied to the drawable with the one vertical flip at swap; the
// back and front textures are then exchanged, as Apple's GL does.
//
// Threads: everything here runs on the main thread except the presented handlers (Metal's threads), which touch only
// the interval ring and the PresentTiming they captured, under intervalLock().
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <pthread.h>
#include <unistd.h>

#include "m8_present/m8_internal.h"

namespace vsm { namespace m8 {

namespace {

// ---- settings -------------------------------------------------------------------------------------------------
std::string sColorspace = "window"; // vsm_set_colorspace
int sDrawableCount = 3;             // VSMETAL_DRAWABLES=2|3 ( "latency": 3 is the default and the decision)
// Frame pacing with vsync off (measured in): after committing frame N, wait until
// the window's frame N-K+1 has finished on the GPU (K = VSMETAL_INFLIGHT, default 3; 0 = off, the old behaviour).
// At the game's settings the GPU is the limit and, without this, the CPU is held back only by nextDrawable, which
// returns when the frame three back reaches the glass: when the display shows one frame a refresh late, the CPU then
// waits that whole refresh (16.7 ms frames at native resolution, 12-14 ms upscaled) and catches up with short frames.
// Paced by GPU completion the waits follow the GPU's steady cadence instead; K = 3 keeps the GPU queue and the
// present-to-glass latency as they were. K = 2 smooths the CPU more but made the display show ~10% of native frames a
// refresh late (measured), so it is not the default. Not applied with vsync on: there nextDrawable is the pacing.
int sInflight = -1;                 // -1: not read yet

// ---- shared Metal objects -------------------------------------------------------------------------------------
id<MTLLibrary> sLibrary = nil;
id<MTLRenderPipelineState> sFlipBGRA = nil, sFlipRGBA = nil;

// The flip: fragment (x, y) of the destination (Metal's top-left origin) reads source texel (x, H-1-y). The source is
// in GL row order (row 0 = bottom), so the image lands upright. read() with integer coordinates: no filtering, no
// sampler, exact for equal sizes, and the RGBA8 -> BGRA8 swizzle is done by the attachment's format.
const char *kFlipSource = R"MSL(
#include <metal_stdlib>
using namespace metal;
struct V { float4 pos [[position]]; };
vertex V vsm_m8_flip_vs(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);   // (0,0) (2,0) (0,2): one triangle covering the target
    V o; o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return o;
}
fragment float4 vsm_m8_flip_fs(V in [[stage_in]], texture2d<float, access::read> src [[texture(0)]]) {
    uint h = src.get_height();
    uint2 c = uint2(in.pos.xy);
    return src.read(uint2(c.x, h - 1 - c.y));
}
)MSL";

// ---- pacing ring ----------------------------------------------------------------------------------------------
constexpr int kRing = 16384;
double sRing[kRing];
int sRingHead = 0, sRingCount = 0;
std::mutex sIntervalLock;

double now() { return CACurrentMediaTime(); }

void freePriv(void *p) { delete static_cast<WinPriv *>(p); }

bool windowVisible(Window *w) {
    return w->nsWindow && (w->nsWindow.occlusionState & NSWindowOcclusionStateVisible) != 0;
}

// GLFW's NSGL swap for an occluded window with a swap interval: sleep to the next 1/60 s boundary
// (glfw 3.4 src/nsgl_context.m, swapBuffersNSGL), so a vsynced loop does not spin while nothing is shown.
void occludedPacing(Window *w, WinPriv *p) {
    if (w->swapInterval == 0) return;
    const double period = 1.0 / 60.0;
    double t = now();
    double delay = period - fmod(t, period);
    usleep((useconds_t)floor(delay * 1e6));
    p->lastOccludedSwap = t + delay;
}

void applyColorspace(Window *w, WinPriv *p) {
    if (sColorspace == "untagged") return;
    if (sColorspace == "window") {
        // Apple's GL surface is not colour matched: its values go to the panel as they are. An untagged CAMetalLayer
        // is matched as sRGB instead (desaturated on a P3 panel); tagging it with the window's own colour space makes
        // the match a no-op. Re-checked every frame so it follows the window to another display (pointer compare;
        // CFEqual only when the window's space object changed).
        CGColorSpaceRef want = w->nsWindow.colorSpace.CGColorSpace;
        if (!want || want == p->taggedSpace) return;
        CGColorSpaceRef have = w->layer.colorspace;
        if (!have || !CFEqual(have, want)) w->layer.colorspace = want;
        p->taggedSpace = want;
        return;
    }
    if (p->namedSpaceApplied) return;
    CFStringRef name = CFStringCreateWithCString(nullptr, sColorspace.c_str(), kCFStringEncodingUTF8);
    CGColorSpaceRef cs = name ? CGColorSpaceCreateWithName(name) : nullptr;
    if (cs) {
        w->layer.colorspace = cs;
        CGColorSpaceRelease(cs);
    } else {
        VSM_LOG_ONCE(LOG_ERROR, "M8: vsm_set_colorspace(\"%s\") is not a CGColorSpace name; the layer is left as it was", sColorspace.c_str());
    }
    if (name) CFRelease(name);
    p->namedSpaceApplied = true;
}

bool ensureLibrary() {
    if (sLibrary) return true;
    VSM_POOL {
        NSError *err = nil;
        sLibrary = [dev.device newLibraryWithSource:@(kFlipSource) options:nil error:&err];
        if (!sLibrary) VSM_ERR("M8: flip shader failed to compile: %s", err.localizedDescription.UTF8String);
    }
    return sLibrary != nil;
}

} // namespace

// =================================================================================================================
// detail (shared with the tests)
// =================================================================================================================
namespace detail {

WinPriv *priv(Window *w) {
    if (!w->m8.priv) {
        w->m8.priv = new WinPriv();
        w->m8.privFree = freePriv;
    }
    return static_cast<WinPriv *>(w->m8.priv);
}

std::mutex &intervalLock() { return sIntervalLock; }

void recordInterval(double seconds) {
    // caller holds intervalLock()
    sRing[sRingHead] = seconds;
    sRingHead = (sRingHead + 1) % kRing;
    if (sRingCount < kRing) sRingCount++;
}

id<MTLRenderPipelineState> flipPipeline(MTLPixelFormat fmt) {
    id<MTLRenderPipelineState> __strong *slot = fmt == MTLPixelFormatBGRA8Unorm ? &sFlipBGRA : fmt == MTLPixelFormatRGBA8Unorm ? &sFlipRGBA : nullptr;
    if (!slot) {
        VSM_LOG_ONCE(LOG_ERROR, "M8: no flip pipeline for destination pixel format %d", (int)fmt);
        return nil;
    }
    if (*slot) return *slot;
    if (!ensureLibrary()) return nil;
    VSM_POOL {
        MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
        pd.label = @"vsm m8 flip";
        pd.vertexFunction = [sLibrary newFunctionWithName:@"vsm_m8_flip_vs"];
        pd.fragmentFunction = [sLibrary newFunctionWithName:@"vsm_m8_flip_fs"];
        pd.colorAttachments[0].pixelFormat = fmt;
        NSError *err = nil;
        *slot = [dev.device newRenderPipelineStateWithDescriptor:pd error:&err];
        if (!*slot) VSM_ERR("M8: flip pipeline: %s", err.localizedDescription.UTF8String);
    }
    return *slot;
}

void encodeFlip(id<MTLCommandBuffer> cb, id<MTLTexture> src, id<MTLTexture> dst) {
    id<MTLRenderPipelineState> pso = flipPipeline(dst.pixelFormat);
    if (!pso || !src || !dst) return;
    if (src.width != dst.width || src.height != dst.height)
        VSM_LOG_ONCE(LOG_WARN, "M8: framebuffer 0 is %lux%lu but the drawable is %lux%lu (one frame during a resize)",
                     (unsigned long)src.width, (unsigned long)src.height, (unsigned long)dst.width, (unsigned long)dst.height);
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = dst;
    d.colorAttachments[0].loadAction = MTLLoadActionDontCare; // every pixel is written
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:d];
    enc.label = @"vsm m8 present flip";
    [enc setRenderPipelineState:pso];
    [enc setFragmentTexture:src atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc endEncoding];
}

void swapFrontAndBack(Window *w) {
    id<MTLTexture> c = w->color;
    if (!c) return;
    id<MTLTexture> f = w->front;
    if (!f || f.width != c.width || f.height != c.height || f.pixelFormat != c.pixelFormat || f.usage != c.usage ||
        f.storageMode != c.storageMode) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:c.pixelFormat width:c.width
                                                                                   height:c.height mipmapped:NO];
        d.usage = c.usage;
        d.storageMode = c.storageMode;
        f = [dev.device newTextureWithDescriptor:d];
        if (!f) {
            VSM_ERR("M8: could not allocate the front buffer (%lux%lu)", (unsigned long)c.width, (unsigned long)c.height);
            return; // GL_FRONT then reads the back buffer; nothing else changes
        }
        f.label = @"vsm fb0 color";
        // Apple's first swap leaves 0,0,0,0 in the new back buffer (measured); Metal does not promise zeroed memory.
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture = f;
        rp.colorAttachments[0].loadAction = MTLLoadActionClear;
        rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
        rp.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> enc = [cmd::current() renderCommandEncoderWithDescriptor:rp];
        enc.label = @"vsm m8 clear new back buffer";
        [enc endEncoding];
        priv(w)->spareAllocs++;
    }
    w->front = c;
    w->color = f;
    w->colorContentVersion++;
    g.dirty |= DIRTY_FRAMEBUFFER;
}

bool syncLayer(Window *w, bool notify) {
    if (w->offscreen || !w->layer || !w->nsView) return false;
    WinPriv *p = priv(w);
    NSView *v = w->nsView;
    NSSize pts = v.bounds.size;
    double scale;
    int pw, ph;
    if (w->backingScaleOverride > 0) {
        // The Retina switch under Metal (present spike section 9): fb0 and the drawable at the chosen scale, the
        // layer stretches the drawable over its bounds.
        scale = w->backingScaleOverride;
        pw = (int)lround(pts.width * scale);
        ph = (int)lround(pts.height * scale);
    } else {
        // The same computation GLFW does for glfwGetFramebufferSize.
        NSSize px = [v convertSizeToBacking:pts];
        scale = w->nsWindow ? w->nsWindow.backingScaleFactor : (pts.width > 0 ? px.width / pts.width : 1.0);
        pw = (int)lround(px.width);
        ph = (int)lround(px.height);
    }
    if (pw < 1) pw = 1;
    if (ph < 1) ph = 1;
    bool resized = pw != w->fbWidth || ph != w->fbHeight;
    if (resized || scale != p->contentsScale) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        w->layer.contentsScale = scale;
        w->layer.drawableSize = CGSizeMake(pw, ph);
        [CATransaction commit];
        p->contentsScale = scale;
    }
    applyColorspace(w, p);
    if (!resized) return false;
    w->fbWidth = pw;
    w->fbHeight = ph;
    p->resizes++;
    if (notify) {
        m3::endPass(m3::EndReason::Other);
        hooks::windowResized(w);
    }
    return true;
}

} // namespace detail

using namespace detail;

// =================================================================================================================
// the interface core calls (vsm/modules.h)
// =================================================================================================================

int attach(Window *w, const VsmWindowDesc *desc) {
    if (w->offscreen) return 0; // size given by vsm_offscreen_attach; present = commit
    if (!pthread_main_np()) {
        VSM_ERR("M8: vsm_window_attach must be called on the main thread (AppKit)");
        return -1;
    }
    if (!desc || !w->nsView || !w->nsWindow) {
        VSM_ERR("M8: vsm_window_attach needs nsWindow and nsView");
        return -1;
    }
    if (const char *e = getenv("VSMETAL_DRAWABLES")) {
        int n = atoi(e);
        if (n == 2 || n == 3) sDrawableCount = n;
    }
    if (!flipPipeline(MTLPixelFormatBGRA8Unorm)) return -1;
    VSM_POOL {
        // A GL context GLFW made anyway must let go of the view first, or its surface covers our layer (spike: the
        // window stays black). Under GLFW_NO_API this is NULL.
        if (desc->nsglContext) {
            id ctx = (__bridge id)desc->nsglContext;
            SEL clear = NSSelectorFromString(@"clearDrawable");
            if ([ctx respondsToSelector:clear]) ((void (*)(id, SEL))[ctx methodForSelector:clear])(ctx, clear);
            VSM_WARN("M8: the window has an NSOpenGLContext; it was detached from the view (expected GLFW_NO_API)");
        }
        CAMetalLayer *layer = [CAMetalLayer layer];
        layer.device = dev.device;
        layer.pixelFormat = MTLPixelFormatBGRA8Unorm; // not sRGB: the game's default framebuffer is not sRGB-capable
        layer.opaque = YES;
        layer.framebufferOnly = YES;                  // the drawable is only ever the flip's target
        layer.maximumDrawableCount = (NSUInteger)sDrawableCount;
        layer.displaySyncEnabled = w->swapInterval != 0;
        layer.allowsNextDrawableTimeout = YES;
        // 1x rendering (a drawable smaller than the layer): Apple's GL surface is enlarged without filtering (measured:
        // the 1x screenshot is the framebuffer with every pixel doubled). The default, linear, blurs the edges.
        layer.magnificationFilter = kCAFilterNearest;
        layer.minificationFilter = kCAFilterNearest;
        w->layer = layer;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        // Layer first, then wantsLayer: that order makes the view layer-hosting (what GLFW itself does for Vulkan).
        w->nsView.layer = layer;
        w->nsView.wantsLayer = YES;
        [CATransaction commit];
        priv(w);
        w->fbWidth = w->fbHeight = 0;
        syncLayer(w, false); // core calls m3::ensureDefaultFramebuffer next
    }
    VSM_INFO("M8: window %p attached: %dx%d px, scale %.2f, %d drawables", w->glfwWindow, w->fbWidth, w->fbHeight,
             priv(w)->contentsScale, sDrawableCount);
    return 0;
}

void detach(Window *w) {
    if (w->offscreen) return;
    if (WinPriv *p = static_cast<WinPriv *>(w->m8.priv)) {
        double latMean = 0, latMax = 0;
        {
            std::lock_guard<std::mutex> lock(sIntervalLock);
            if (p->timing->latencyCount) latMean = p->timing->latencySum / (double)p->timing->latencyCount;
            latMax = p->timing->latencyMax;
        }
        VSM_INFO("M8: window %p detached: %llu swaps, %llu presented, %llu nil drawables, %llu occluded, %llu resizes; "
                 "present-to-glass mean %.2f ms, max %.2f ms",
                 w->glfwWindow, (unsigned long long)p->swaps, (unsigned long long)p->presented,
                 (unsigned long long)p->nilDrawables, (unsigned long long)p->occludedSkips, (unsigned long long)p->resizes,
                 latMean * 1e3, latMax * 1e3);
    }
    VSM_POOL {
        // The NSView is GLFW's and normally dies with the window right after this; give it back a plain backing layer
        // only if it is still ours, so a view that outlives us (a kill switch flipped at run time) shows nothing stale.
        if (w->nsView && w->layer && w->nsView.layer == w->layer) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            w->nsView.layer = nil;
            [CATransaction commit];
        }
    }
    w->layer = nil;
    w->front = nil;
}

void present(Window *w) {
    if (w->offscreen) {
        // Replayer and tests: no screen, no front/back exchange (the replayer reads fb0 after its swap).
        cmd::commit();
        return;
    }
    WinPriv *p = priv(w);
    p->swaps++;
    id<CAMetalDrawable> drawable = nil;
    bool visible = windowVisible(w);
    if (!visible) {
        // An occluded or not yet visible window gets no drawable: nextDrawable would block for its one-second timeout
        // and return nil. Skip the copy (the frame still swaps, as on GL).
        p->occludedSkips++;
        stats.occludedSkips++;
    } else if (w->color) {
        double t0 = now();
        drawable = [w->layer nextDrawable]; // as late as possible: the frame's work is already encoded
        stats.nextDrawableSeconds += now() - t0;
        if (!drawable) { p->nilDrawables++; stats.nilDrawables++; }
    }
    id<MTLCommandBuffer> cb = cmd::current();
    if (drawable) {
        encodeFlip(cb, w->color, drawable.texture);
        std::shared_ptr<PresentTiming> timing = p->timing;
        double presentCall = now();
        [drawable addPresentedHandler:^(id<MTLDrawable> d) {
            CFTimeInterval at = d.presentedTime; // 0 when the frame never reached the glass
            if (at <= 0) return;
            std::lock_guard<std::mutex> lock(sIntervalLock);
            if (timing->lastPresented > 0) recordInterval(at - timing->lastPresented);
            timing->lastPresented = at;
            double lat = at - presentCall;
            timing->latencySum += lat;
            timing->latencyCount++;
            if (lat > timing->latencyMax) timing->latencyMax = lat;
        }];
        if (w->swapInterval >= 2) {
            // GL swap interval n: at most one new image every n refreshes.
            NSInteger fps = w->nsWindow.screen.maximumFramesPerSecond;
            [cb presentDrawable:drawable afterMinimumDuration:(CFTimeInterval)w->swapInterval / (double)(fps > 0 ? fps : 60)];
        } else {
            [cb presentDrawable:drawable];
        }
        p->presented++;
        stats.presented++;
    }
    swapFrontAndBack(w); // encoded after the flip read `color`
    id<MTLCommandBuffer> frameCb = cmd::current();
    cmd::commit();
    drawable = nil;
    if (sInflight < 0) {
        sInflight = 3;
        if (const char *e = getenv("VSMETAL_INFLIGHT")) sInflight = atoi(e);
        if (sInflight < 0 || sInflight >= WinPriv::kPaceRing) sInflight = 0;
        VSM_INFO("M8: frame pacing with vsync off: %d frames in flight%s", sInflight, sInflight ? "" : " (off)");
    }
    if (sInflight > 0 && w->swapInterval == 0) {
        uint64_t f = p->paceFrame++;
        p->paceCb[f % WinPriv::kPaceRing] = frameCb;
        if (f + 1 >= (uint64_t)sInflight) {
            id<MTLCommandBuffer> older = p->paceCb[(f + 1 - sInflight) % WinPriv::kPaceRing];
            if (older && older.status < MTLCommandBufferStatusCompleted) [older waitUntilCompleted];
        }
        p->paceCb[(f + 1) % WinPriv::kPaceRing] = nil; // not kept alive longer than needed
    }
    if (!visible) occludedPacing(w, p);
    // Size, scale and colour space for the next frame (the window may have been resized or moved during the frame).
    syncLayer(w, true);
}

void setSwapInterval(Window *w, int interval) {
    if (interval < 0) {
        VSM_LOG_ONCE(LOG_WARN, "M8: swap interval %d (adaptive vsync) is not supported on macOS; using 1", interval);
        interval = 1;
    }
    if (interval == w->swapInterval) return; // free when repeated
    w->swapInterval = interval;
    if (w->layer) w->layer.displaySyncEnabled = interval != 0;
}

void setBackingScale(Window *w, double scale) {
    double s = scale > 0 ? scale : 0;
    if (s == w->backingScaleOverride) return;
    w->backingScaleOverride = s;
    syncLayer(w, true);
}

void framebufferSize(Window *w, int32_t *width, int32_t *height, double *contentsScale) {
    // What the seam reports to the game (glfwGetFramebufferSize, the framebuffer-size callback): synced on the spot so
    // the game's viewport, fb0 and the drawable agree even when GLFW reports a resize between two swaps.
    if (!w->offscreen && pthread_main_np()) VSM_POOL { syncLayer(w, true); }
    if (width) *width = w->fbWidth;
    if (height) *height = w->fbHeight;
    if (contentsScale) *contentsScale = w->offscreen ? 1.0 : priv(w)->contentsScale;
}

void setColorspace(const char *mode) {
    sColorspace = mode && *mode ? mode : "window";
    for (auto &w : g.windows)
        if (WinPriv *p = static_cast<WinPriv *>(w->m8.priv)) {
            p->namedSpaceApplied = false;
            p->taggedSpace = nullptr;
        }
}

int copyPresentIntervals(double *out, int max) {
    std::lock_guard<std::mutex> lock(sIntervalLock);
    int n = sRingCount < max ? sRingCount : max;
    int start = (sRingHead - n + kRing) % kRing;
    for (int i = 0; i < n; i++) out[i] = sRing[(start + i) % kRing];
    return n;
}

void onWindowResized(Window *w) {
    // M3 has reallocated `color`; the old front no longer matches and GL_FRONT is undefined after a resize anyway.
    // It is reallocated (cleared) at the next swap. Until then a GL_FRONT read returns the back buffer (M3/M7 rule).
    if (w->front && w->color && (w->front.width != w->color.width || w->front.height != w->color.height)) w->front = nil;
}

void onContextReset() {
    std::lock_guard<std::mutex> lock(sIntervalLock);
    sRingHead = sRingCount = 0;
}

}} // namespace vsm::m8
