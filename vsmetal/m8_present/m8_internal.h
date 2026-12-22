// M8 internals: what present.mm shares with its tests. Nothing outside m8_present/ includes this.
#pragma once
#import <QuartzCore/CAMetalLayer.h>
#include <atomic>
#include <memory>
#include <mutex>
#include <string>

#include "vsm/modules.h"

namespace vsm { namespace m8 {

// Written from Metal's presented-handler threads, read on the main thread: guarded by detail::intervalLock().
struct PresentTiming {
    double lastPresented = 0;   // MTLDrawable.presentedTime of this window's previous frame on the glass
    // present() call -> on the glass (presentedTime, same host clock as CACurrentMediaTime): the display latency the
    // backend adds after the frame's work is encoded. Logged at detach.
    double latencySum = 0, latencyMax = 0;
    uint64_t latencyCount = 0;
};

// Per-window state, hung off Window::m8.
struct WinPriv {
    std::shared_ptr<PresentTiming> timing = std::make_shared<PresentTiming>();
    CGColorSpaceRef taggedSpace = nullptr; // what we last assigned to layer.colorspace (not retained: compare only)
    bool namedSpaceApplied = false;        // a fixed CGColorSpace name (vsm_set_colorspace) was applied
    double contentsScale = 0;              // what the layer has
    double lastOccludedSwap = 0;
    // Frame pacing with vsync off (present.mm, sInflight): this window's last frame command buffers, by swap number.
    static constexpr int kPaceRing = 8;
    id<MTLCommandBuffer> paceCb[kPaceRing];
    uint64_t paceFrame = 0;
    // counters, logged at detach (log level 2) and read by tests
    uint64_t swaps = 0, presented = 0, nilDrawables = 0, occludedSkips = 0, resizes = 0, spareAllocs = 0;
};

namespace detail {
WinPriv *priv(Window *w);                  // creates it on first use
// The flip copy: one fullscreen triangle sampling `src` (GL row order) into `dst` (screen order), sizes equal.
// Encodes its own render pass on `cb`. `dst` may be a drawable's texture or any BGRA8/RGBA8 render target.
void encodeFlip(id<MTLCommandBuffer> cb, id<MTLTexture> src, id<MTLTexture> dst);
// Front buffer after a swap: makes sure w->front exists with w->color's descriptor (allocating and clearing it to
// 0,0,0,0 in the frame command buffer if not), then exchanges the two, as Apple's GL does (measured: after a swap
// GL_BACK holds the frame before last, GL_FRONT the frame just presented, and the first swap's GL_BACK is 0,0,0,0).
void swapFrontAndBack(Window *w);
// Recomputes fb0's size and the layer's scale and colour space from the window (main thread). Returns true if
// fbWidth/fbHeight changed; calls hooks::windowResized(w) then if `notify`.
bool syncLayer(Window *w, bool notify);
// Pacing ring (all windows): appended from presented handlers.
void recordInterval(double seconds);
std::mutex &intervalLock();
// The pipeline used by encodeFlip for a destination pixel format (built on first use).
id<MTLRenderPipelineState> flipPipeline(MTLPixelFormat dstFormat);
} // namespace detail

}} // namespace vsm::m8
