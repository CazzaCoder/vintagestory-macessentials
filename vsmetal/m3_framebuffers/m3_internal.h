// M3 internals shared by the files of this folder (passes.mm, clears.mm, default_fb.mm) and by the M3 tests.
// Nothing outside m3_framebuffers/ includes this.
#pragma once
#import <Metal/Metal.h>
#include <memory>
#include "vsm/modules.h"

namespace vsm { namespace m3 {

// One resolved image of a framebuffer: what a Metal attachment descriptor needs.
struct Img {
    id<MTLTexture> tex = nil;
    uint32_t level = 0, slice = 0;
    MTLPixelFormat fmt = MTLPixelFormatInvalid;
    int w = 0, h = 0;
    bool alphaIsOne = false;
    Texture *obj = nullptr;                       // null for framebuffer 0's images
    const std::shared_ptr<Texture> *ref = nullptr; // the attachment's reference (valid during the call only)
    Window *win = nullptr;                        // framebuffer 0: its window
    id<MTLTexture> view = nil;                    // what a render pass attaches when not tex (fmt differs: sRGB)
    uint8_t samples = 1;                          // the storage's sample count (1, 2 or 4)
    uint8_t requested = 0;                        // the count GL asked for (Texture::requestedSamples)
    bool same(const Img &o) const { return tex == o.tex && level == o.level && slice == o.slice; }
};

// A framebuffer resolved against its current attachments and draw buffers.
struct Resolved {
    GLenum status = 0;                 // GL_FRAMEBUFFER_COMPLETE or the incompleteness reason
    Img color[kMaxColorAttachments];   // by GL draw-buffer index (= fragment output = Metal colour attachment)
    Img depth, stencil;
    int w = 0, h = 0;                  // the render area: intersection of every attached image (GL rule)
    uint8_t colorCount = 0;            // highest draw buffer with an image + 1
    uint8_t samples = 1;               // every attached image's sample count (completeness makes them agree)
    bool sameTargets(const Resolved &o) const;
};
// Resolves `fb`. Fills `out` even when incomplete (status says why).
void resolve(Framebuffer *fb, Resolved *out);
Window *windowOf(Framebuffer *fb);

enum Aspect : uint8_t { AspectColor = 0, AspectDepth = 1, AspectStencil = 2 };

// A clear GL has performed but Metal has not yet: always of a WHOLE image (level, slice). Partial clears never wait;
// they are drawn at once. Becomes the load action of the next pass that attaches the image, or an empty pass of its
// own when someone needs the contents first.
struct Pending {
    id<MTLTexture> tex = nil;
    uint32_t level = 0, slice = 0;
    uint8_t aspect = AspectColor;
    int w = 0, h = 0;
    double color[4] = {0, 0, 0, 0};
    double depth = 1;
    uint32_t stencil = 0;
    std::shared_ptr<Texture> obj;      // keeps the GL object alive while its clear is owed; null for framebuffer 0
    id<MTLTexture> objStorage = nil;   // obj->mtl when the clear was recorded (a re-specification makes it unobservable)
};
void addPending(const Img &img, Aspect aspect, const double color[4], double depth, uint32_t stencil);
int findPending(id<MTLTexture> tex, uint32_t level, uint32_t slice, uint8_t aspect);
void takePending(int index, Pending *out); // removes it
// Executes every pending clear whose image is on `tex` or belongs to GL texture `obj` (any level, slice, aspect).
// Ends the open pass first if there is anything to execute. Returns the number executed.
int flushPendingOn(id<MTLTexture> tex, Texture *obj = nullptr);
bool anyPending();

// The open pass.
struct OpenPass {
    id<MTLRenderCommandEncoder> enc = nil;
    Framebuffer *fb = nullptr;
    uint32_t fbVersion = 0;
    bool srgb = false;            // GL_FRAMEBUFFER_SRGB when the pass began (it picks sRGB views of sRGB images)
    Resolved res;
    PassLayout layout = {};
    Texture *attached[kMaxColorAttachments + 2] = {};      // GL objects attached (for willUseTexture / openPassUse)
    AttachmentUse attachedUse[kMaxColorAttachments + 2] = {};
    int attachedCount = 0;
    id<MTLTexture> mtl[kMaxColorAttachments + 2] = {};      // every Metal texture of the pass (including fb0's)
    int mtlCount = 0;
    bool queryHooks = true;  // M7's configurePass / passBegan were called (passEnded will be)
    // Demand-driven attachments : the pass attaches only the images its draws need. Bits 0-7
    // colour draw buffers, kAttDepth, kAttStencil. A draw that needs more ends the pass and continues in one with
    // every image (a "split"); what the pass's draws needed is learned for the same pass of the next frame.
    uint32_t attachMask = 0;  // what is attached
    uint32_t usedMask = 0;    // what the draws encoded so far needed
    uint64_t key = 0;         // (framebuffer, how many passes it had begun before in this frame); 0 = not learned
    bool fromDraw = false;    // begun by a draw (M6); passes begun for clears attach everything
    bool lateStore = false;   // depth/stencil store action left Unknown, set in endPass (framebuffer 0)
};
constexpr uint32_t kAttDepth = 1u << 8, kAttStencil = 1u << 9;
// Every image of `r` that a pass on it can attach.
uint32_t fullMask(const Resolved &r);
// A clear of these images (bits as attachMask) while the pass is open on its framebuffer: the same pass of the next
// frame attaches them from the start, so the clear can be drawn into it (as when every image is attached).
void noteClearOfOpenPass(uint32_t images);
extern OpenPass gPass;
// Begins a pass on `fb` (resolved as `r`, complete). queryHooks = false: a pass that only clears, outside any
// occlusion query's count.
// attach: which images (fullMask(r) for all); dontCareLoad: colour attachments whose contents the first draw
// provably overwrites everywhere (load action DontCare unless a clear is pending). key: see OpenPass.
id<MTLRenderCommandEncoder> beginPass(Framebuffer *fb, const Resolved &r, bool queryHooks, uint32_t attach,
                                      uint32_t dontCareLoad = 0, uint64_t key = 0, bool fromDraw = false);
// ensurePass() for a clear draw: a pass with every image of the draw framebuffer attached.
id<MTLRenderCommandEncoder> ensurePassAll();
extern uint64_t gPassSerial;
// True if the open pass is the one ensurePass() would return for `fb` (adopts a new fb->version when only
// something that does not change the pass changed, e.g. the read buffer).
bool openPassMatches(Framebuffer *fb);
bool imageInOpenPass(id<MTLTexture> tex);
void markUsed(const Img &img);

// Interned pass layouts.
uint32_t internLayout(PassLayout *layout);

// clears.mm: encodes a clear draw into the open pass (which must be on the draw framebuffer).
struct ClearDraw {
    uint8_t colorMask[kMaxColorAttachments] = {}; // per draw buffer: GL RGBA bits (bit 0 R .. bit 3 A); 0 = not cleared
    float color[kMaxColorAttachments][4] = {};
    bool depth = false;
    float depthValue = 1;
    uint8_t stencilMask = 0;                     // 0 = stencil not cleared
    uint32_t stencilValue = 0;
    int sx = 0, sy = 0, sw = 0, sh = 0;          // scissor rectangle in the pass (already clamped)
};
void encodeClearDraw(const ClearDraw &c);
void resetClearCaches();

// Format helpers.
bool formatHasDepth(MTLPixelFormat f);
bool formatHasStencil(MTLPixelFormat f);
enum class ClampKind : uint8_t { Float, Unorm, Snorm, Integer };
ClampKind clampKind(MTLPixelFormat f);

// Counters for tests and the report.
struct Counters {
    uint64_t passesBegun = 0, passesEnded = 0, clearsFolded = 0, clearPasses = 0, clearsInClearPasses = 0, clearDraws = 0,
             keptOnRebind = 0, reducedPasses = 0, imagesNotAttached = 0, splits = 0, dontCareLoads = 0;
};
extern Counters gCounters;
// Tests of other modules that depend on a fixed pass layout set this: every pass attaches every image of its
// framebuffer, and no load is don't-care (the behaviour before the GPU pass).
extern bool gAttachAll;

// integer colour formats. Signed (Sint) or not; only meaningful when clampKind() is Integer.
bool formatIsSignedInteger(MTLPixelFormat f);
// sRGB attachments (GL_FRAMEBUFFER_SRGB on). Pending clear colours are kept raw (encoded).
bool isSrgbFormat(MTLPixelFormat f);
void srgbEncodeClear(double c[4]);
void srgbDecodeClear(double c[4]);
// glClearBufferiv / uiv on GL_COLOR (blit.mm).
void clearIntegerColor(GLint drawbuffer, const GLint *value, bool isSigned, const char *fn);

}} // namespace vsm::m3
