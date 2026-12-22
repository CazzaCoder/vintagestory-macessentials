// M3: framebuffer 0's images. Each window owns a colour texture (the back buffer, kDefaultColorFormat) and a
// depth/stencil texture, in GL row order like every other render target (CONVENTIONS.md section 1). M8 presents
// `color` and may swap it with `front`, so passes read Window::color afresh each time they begin.
#include "m3_framebuffers/m3_internal.h"

namespace vsm { namespace m3 {

static MTLPixelFormat depthFormatFor(const Window *w) {
    if (w->depthBits <= 0 && w->stencilBits <= 0) return MTLPixelFormatInvalid;
    if (w->stencilBits <= 0) return kDefaultDepthOnlyFormat;
    if (w->depthBits <= 0) return MTLPixelFormatStencil8;
    return kDefaultDepthStencilFormat;
}

void ensureDefaultFramebuffer(Window *w) {
    if (!w) return;
    int W = w->fbWidth, H = w->fbHeight;
    MTLPixelFormat df = depthFormatFor(w);
    bool colorOk = W > 0 && H > 0 && w->color && (int)w->color.width == W && (int)w->color.height == H &&
                   w->color.pixelFormat == kDefaultColorFormat;
    bool depthOk = df == MTLPixelFormatInvalid ? w->depthStencil == nil
                                               : (W > 0 && H > 0 && w->depthStencil && (int)w->depthStencil.width == W &&
                                                  (int)w->depthStencil.height == H && w->depthStencil.pixelFormat == df);
    if (W <= 0 || H <= 0) {
        if (gPass.enc && gPass.fb == &w->fb0) endPass(EndReason::Other);
        w->color = nil;
        w->depthStencil = nil;
        return;
    }
    if (colorOk && depthOk) return;
    if (gPass.enc && gPass.fb == &w->fb0) endPass(EndReason::Other);
    VSM_POOL {
        if (!colorOk) {
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:kDefaultColorFormat width:(NSUInteger)W
                                                                                       height:(NSUInteger)H mipmapped:NO];
            d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            // Shared on unified memory (CONVENTIONS.md section 7) so M7 can read it without a blit.
            d.storageMode = dev.device.hasUnifiedMemory ? MTLStorageModeShared : MTLStorageModePrivate;
            w->color = [dev.device newTextureWithDescriptor:d];
            w->color.label = @"vsm fb0 color";
            w->colorContentVersion++;
            if (!w->color) VSM_ERR("M3: could not allocate framebuffer 0 colour (%dx%d)", W, H);
        }
        if (!depthOk) {
            if (df == MTLPixelFormatInvalid) {
                w->depthStencil = nil;
            } else {
                MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:df width:(NSUInteger)W
                                                                                           height:(NSUInteger)H mipmapped:NO];
                d.usage = MTLTextureUsageRenderTarget;
                d.storageMode = MTLStorageModePrivate;
                w->depthStencil = [dev.device newTextureWithDescriptor:d];
                w->depthStencil.label = @"vsm fb0 depth/stencil";
                if (!w->depthStencil) VSM_ERR("M3: could not allocate framebuffer 0 depth/stencil (%dx%d)", W, H);
            }
        }
    }
    g.dirty |= DIRTY_FRAMEBUFFER;
}

void onWindowResized(Window *w) { ensureDefaultFramebuffer(w); }

}} // namespace vsm::m3
