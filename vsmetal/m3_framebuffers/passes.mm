// M3: framebuffers to Metal render passes. Lazy passes, attachment mapping, pending clears, completeness,
// readback source.
#include <cstring>
#include <unordered_map>
#include <vector>

#include "m3_framebuffers/m3_internal.h"
#include "m3_framebuffers/passlog.h"
#include "vsm_entrypoints.h"

namespace vsm { namespace m3 {

OpenPass gPass;
uint64_t gPassSerial = 0;
Counters gCounters;
DrawNote gDrawNote = {0, 0, 0, false};
bool gAttachAll = false;

// What the draws of each pass needed, by OpenPass::key (framebuffer and its ordinal in the frame). `prev` is what the
// pass with this key used in the last frame that had it, `cur` what it uses in this frame so far (both: images the
// draws needed plus images cleared while it was open). A pass attaches what its first draw needs plus `prev`, so it
// follows the game frame by frame and never keeps an image attached because of something one old frame did. A key
// that split kMaxSplits times within kSplitMemory frames attaches everything until it has gone that long without one.
struct Learned { uint32_t prev = 0, cur = 0, splits = 0; bool havePrev = false; uint64_t frame = 0, lastSplit = 0; };
static std::unordered_map<uint64_t, Learned> sLearned;
static uint64_t sFrame = 1; // frames ended + 1
static constexpr uint64_t kSplitMemory = 600;
static Learned &learned(uint64_t key) {
    Learned &L = sLearned[key];
    if (L.frame != sFrame) { // first pass with this key in this frame
        if (L.frame) { L.prev = L.cur; L.havePrev = true; }
        L.cur = 0;
        L.frame = sFrame;
        if (L.splits && sFrame - L.lastSplit > kSplitMemory) L.splits = 0;
    }
    return L;
}
static std::unordered_map<const Framebuffer *, uint32_t> sOrdinal; // passes begun on each framebuffer this frame
static constexpr uint32_t kMaxSplits = 8; // a pass that keeps needing more than it learned attaches everything

static std::vector<Pending> sPending;
static std::vector<PassLayout> sLayouts;
static MTLRenderPassDescriptor *sDesc = nil; // reused for every pass (the encoder copies it)

// ---- formats ------------------------------------------------------------------------------------------------------

bool formatHasDepth(MTLPixelFormat f) {
    switch (f) {
    case MTLPixelFormatDepth16Unorm: case MTLPixelFormatDepth32Float: case MTLPixelFormatDepth24Unorm_Stencil8:
    case MTLPixelFormatDepth32Float_Stencil8: return true;
    default: return false;
    }
}
bool formatHasStencil(MTLPixelFormat f) {
    switch (f) {
    case MTLPixelFormatStencil8: case MTLPixelFormatDepth24Unorm_Stencil8: case MTLPixelFormatDepth32Float_Stencil8:
    case MTLPixelFormatX32_Stencil8: case MTLPixelFormatX24_Stencil8: return true;
    default: return false;
    }
}
bool isSrgbFormat(MTLPixelFormat f) { return f == MTLPixelFormatRGBA8Unorm_sRGB || f == MTLPixelFormatBGRA8Unorm_sRGB; }
static double srgbEncode1(double c) { c = c < 0 ? 0 : c > 1 ? 1 : c; return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1.0 / 2.4) - 0.055; }
static double srgbDecode1(double c) { return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4); }
void srgbEncodeClear(double c[4]) { for (int i = 0; i < 3; i++) c[i] = srgbEncode1(c[i]); }
void srgbDecodeClear(double c[4]) { for (int i = 0; i < 3; i++) c[i] = srgbDecode1(c[i]); }

bool formatIsSignedInteger(MTLPixelFormat f) {
    switch (f) {
    case MTLPixelFormatR8Sint: case MTLPixelFormatRG8Sint: case MTLPixelFormatRGBA8Sint: case MTLPixelFormatR16Sint: case MTLPixelFormatRG16Sint:
    case MTLPixelFormatRGBA16Sint: case MTLPixelFormatR32Sint: case MTLPixelFormatRG32Sint: case MTLPixelFormatRGBA32Sint:
        return true;
    default: return false;
    }
}

ClampKind clampKind(MTLPixelFormat f) {
    switch (f) {
    case MTLPixelFormatR16Float: case MTLPixelFormatRG16Float: case MTLPixelFormatRGBA16Float: case MTLPixelFormatR32Float:
    case MTLPixelFormatRG32Float: case MTLPixelFormatRGBA32Float: case MTLPixelFormatRG11B10Float: case MTLPixelFormatRGB9E5Float:
        return ClampKind::Float;
    case MTLPixelFormatR8Snorm: case MTLPixelFormatRG8Snorm: case MTLPixelFormatRGBA8Snorm: case MTLPixelFormatR16Snorm:
    case MTLPixelFormatRG16Snorm: case MTLPixelFormatRGBA16Snorm:
        return ClampKind::Snorm;
    case MTLPixelFormatR8Uint: case MTLPixelFormatR8Sint: case MTLPixelFormatR16Uint: case MTLPixelFormatR16Sint:
    case MTLPixelFormatRG8Uint: case MTLPixelFormatRG8Sint: case MTLPixelFormatR32Uint: case MTLPixelFormatR32Sint:
    case MTLPixelFormatRG16Uint: case MTLPixelFormatRG16Sint: case MTLPixelFormatRGBA8Uint: case MTLPixelFormatRGBA8Sint:
    case MTLPixelFormatRGB10A2Uint: case MTLPixelFormatRG32Uint: case MTLPixelFormatRG32Sint: case MTLPixelFormatRGBA16Uint:
    case MTLPixelFormatRGBA16Sint: case MTLPixelFormatRGBA32Uint: case MTLPixelFormatRGBA32Sint:
        return ClampKind::Integer;
    default: return ClampKind::Unorm;
    }
}

// ---- resolving a framebuffer ----------------------------------------------------------------------------------------

Window *windowOf(Framebuffer *fb) {
    if (g.current && &g.current->fb0 == fb) return g.current;
    for (auto &w : g.windows)
        if (&w->fb0 == fb) return w.get();
    return nullptr;
}

bool Resolved::sameTargets(const Resolved &o) const {
    if (status != o.status || w != o.w || h != o.h || colorCount != o.colorCount) return false;
    for (int i = 0; i < colorCount; i++)
        if (!color[i].same(o.color[i]) || color[i].view != o.color[i].view) return false;
    return depth.same(o.depth) && stencil.same(o.stencil);
}

static Img imgFromWindow(Window *w, id<MTLTexture> t) {
    Img r;
    r.tex = t;
    r.fmt = t.pixelFormat;
    r.w = (int)t.width;
    r.h = (int)t.height;
    r.win = w;
    return r;
}

// STAND-IN until M2 lands (delete this function and its call once m2_textures/ defines
// m2::attachmentTarget). Core's weak default of attachmentTarget returns nothing, which would make every FBO
// incomplete for modules (M7's tests) that give textures storage by hand. With M2 present this path is only reached
// for textures M2 refuses as render targets, and the log line says so.
static m2::AttachmentTarget standInTarget(Texture *t, GLint level, GLint layer) {
    m2::AttachmentTarget none{nil, 0, 0, MTLPixelFormatInvalid, false, 0, 0};
    if (!t || !t->mtl || level < 0 || level >= (t->levels ? t->levels : 1)) return none;
    if (!(t->mtl.usage & MTLTextureUsageRenderTarget)) return none; // storage M2 made unrenderable (RGB9_E5)
    bool layered = t->target == GL_TEXTURE_2D_ARRAY || t->target == GL_TEXTURE_CUBE_MAP || t->target == GL_TEXTURE_3D;
    if (layered ? (layer < 0 || layer >= (t->depth ? t->depth : 1)) : layer != 0) return none;
    VSM_LOG_ONCE(LOG_WARN, "M3: m2::attachmentTarget gave nothing for texture %u, which has storage: rendering to its storage directly (M3 stand-in for a missing M2)", t->name);
    int w = (t->width ? t->width : (int)t->mtl.width) >> level, h = (t->height ? t->height : (int)t->mtl.height) >> level;
    MTLPixelFormat f = t->mtlFormat != MTLPixelFormatInvalid ? t->mtlFormat : t->mtl.pixelFormat;
    return m2::AttachmentTarget{t->mtl, (uint32_t)level, (uint32_t)layer, f, t->alphaIsOne, w ? w : 1, h ? h : 1};
}

// Resolves one FBO attachment. Returns false if the attachment is attached but unusable (GL: incomplete attachment).
static bool imgFromAttachment(const Attachment &a, Img *out) {
    *out = Img();
    if (!a.texture) return true;
    m2::AttachmentTarget t = m2::attachmentTarget(a.texture.get(), a.level, a.layer);
    if (!t.texture) t = standInTarget(a.texture.get(), a.level, a.layer);
    if (!t.texture || t.width <= 0 || t.height <= 0) return false;
    out->tex = t.texture;
    out->level = t.level;
    out->slice = t.slice;
    out->fmt = t.format != MTLPixelFormatInvalid ? t.format : t.texture.pixelFormat;
    out->w = t.width;
    out->h = t.height;
    out->alphaIsOne = t.alphaIsOne;
    out->view = t.renderView;
    out->samples = (uint8_t)(t.texture.sampleCount > 1 ? t.texture.sampleCount : 1);
    out->requested = (uint8_t)a.texture->requestedSamples;
    out->obj = a.texture.get();
    out->ref = &a.texture;
    return true;
}

void resolve(Framebuffer *fb, Resolved *out) {
    *out = Resolved();
    if (!fb) { out->status = GL_FRAMEBUFFER_UNDEFINED; return; }
    int w = INT32_MAX, h = INT32_MAX;
    if (fb->isDefault) {
        Window *win = windowOf(fb);
        if (!win) { out->status = GL_FRAMEBUFFER_UNDEFINED; return; }
        GLenum db = fb->drawBufferCount > 0 ? fb->drawBuffers[0] : GL_NONE;
        if (db == GL_FRONT || db == GL_FRONT_LEFT)
            VSM_LOG_ONCE(LOG_WARN, "M3: drawing to GL_FRONT of the default framebuffer is drawn to the back buffer (single-buffered rendering is not modelled)");
        if (db != GL_NONE && win->color) out->color[0] = imgFromWindow(win, win->color);
        if (win->depthStencil) {
            Img ds = imgFromWindow(win, win->depthStencil);
            if (formatHasDepth(ds.fmt)) out->depth = ds;
            if (formatHasStencil(ds.fmt)) out->stencil = ds;
        }
        out->colorCount = out->color[0].tex ? 1 : 0;
        out->w = win->fbWidth;
        out->h = win->fbHeight;
        // A window with no size yet (or minimised) is complete in GL; nothing can be drawn into it.
        out->status = GL_FRAMEBUFFER_COMPLETE;
        return;
    }
    // Completeness over every attached image (GL 4.1 section 9.4: draw and read buffers do not take part).
    bool any = false;
    Img attachedColor[kMaxColorAttachments];
    for (int i = 0; i < kMaxColorAttachments; i++) {
        if (!imgFromAttachment(fb->color[i], &attachedColor[i])) { out->status = GL_FRAMEBUFFER_INCOMPLETE_ATTACHMENT; return; }
        const Img &c = attachedColor[i];
        if (!c.tex) continue;
        if (formatHasDepth(c.fmt) || formatHasStencil(c.fmt)) { out->status = GL_FRAMEBUFFER_INCOMPLETE_ATTACHMENT; return; }
        any = true;
        if (c.w < w) w = c.w;
        if (c.h < h) h = c.h;
    }
    Img d, s;
    if (!imgFromAttachment(fb->depth, &d) || (d.tex && !formatHasDepth(d.fmt))) { out->status = GL_FRAMEBUFFER_INCOMPLETE_ATTACHMENT; return; }
    if (!imgFromAttachment(fb->stencil, &s) || (s.tex && !formatHasStencil(s.fmt))) { out->status = GL_FRAMEBUFFER_INCOMPLETE_ATTACHMENT; return; }
    for (const Img *x : {&d, &s}) {
        if (!x->tex) continue;
        any = true;
        if (x->w < w) w = x->w;
        if (x->h < h) h = x->h;
    }
    if (d.tex && s.tex && d.tex != s.tex) {
        // Separate depth and stencil textures: Metal allows it; GL lets the implementation refuse. Nothing in the
        // inventory does it (no FBO has stencil). Allowed.
    }
    if (!any) { out->status = GL_FRAMEBUFFER_INCOMPLETE_MISSING_ATTACHMENT; return; }
    // every attached image must have the same sample count (GL 4.1 section 9.4.2; Apple agrees).
    {
        // Apple compares the requested counts: 3 and 4 samples (both stored as 4) are incomplete (e2e scene msread).
        int samples = 0, requested = -1;
        for (int i = 0; i < kMaxColorAttachments + 2; i++) {
            const Img &x = i < kMaxColorAttachments ? attachedColor[i] : i == kMaxColorAttachments ? d : s;
            if (!x.tex) continue;
            if ((samples && samples != x.samples) || (requested >= 0 && requested != x.requested)) {
                out->status = GL_FRAMEBUFFER_INCOMPLETE_MULTISAMPLE;
                return;
            }
            samples = x.samples;
            requested = x.requested;
        }
        out->samples = (uint8_t)(samples ? samples : 1);
    }
    out->depth = d;
    out->stencil = s;
    out->w = w;
    out->h = h;
    // Draw-buffer mapping: output location i -> the image attached at drawBuffers[i].
    int n = fb->drawBufferCount < kMaxColorAttachments ? fb->drawBufferCount : kMaxColorAttachments;
    for (int i = 0; i < n; i++) {
        GLenum b = fb->drawBuffers[i];
        if (b < GL_COLOR_ATTACHMENT0 || b >= GL_COLOR_ATTACHMENT0 + (GLenum)kMaxColorAttachments) continue;
        const Img &c = attachedColor[b - GL_COLOR_ATTACHMENT0];
        if (!c.tex) continue; // legal: that output is discarded
        out->color[i] = c;
        out->colorCount = (uint8_t)(i + 1);
    }
    out->status = GL_FRAMEBUFFER_COMPLETE;
}

// ---- pass layouts ----------------------------------------------------------------------------------------------------

uint32_t internLayout(PassLayout *l) {
    l->id = 0;
    for (size_t i = 0; i < sLayouts.size(); i++)
        if (!memcmp(&sLayouts[i], l, sizeof(PassLayout))) return l->id = (uint32_t)(i + 1);
    sLayouts.push_back(*l);
    return l->id = (uint32_t)sLayouts.size();
}

uint32_t fullMask(const Resolved &r) {
    uint32_t m = 0;
    for (int i = 0; i < r.colorCount; i++)
        if (r.color[i].tex) m |= 1u << i;
    if (r.depth.tex) m |= kAttDepth;
    if (r.stencil.tex) m |= kAttStencil;
    return m;
}

static void layoutFor(const Resolved &r, uint32_t attach, PassLayout *l) {
    memset(l, 0, sizeof(*l));
    uint8_t count = 0;
    for (int i = 0; i < kMaxColorAttachments; i++) {
        const bool on = i < r.colorCount && r.color[i].tex && ((attach >> i) & 1);
        l->color[i] = on ? r.color[i].fmt : MTLPixelFormatInvalid;
        if (on && r.color[i].alphaIsOne) l->alphaIsOneMask |= (uint8_t)(1u << i);
        if (on) count = (uint8_t)(i + 1);
    }
    l->depth = r.depth.tex && (attach & kAttDepth) ? r.depth.fmt : MTLPixelFormatInvalid;
    l->stencil = r.stencil.tex && (attach & kAttStencil) ? r.stencil.fmt : MTLPixelFormatInvalid;
    l->colorCount = count;
    l->sampleCount = r.samples ? r.samples : 1;
    internLayout(l);
}

// ---- pending clears --------------------------------------------------------------------------------------------------

bool anyPending() { return !sPending.empty(); }

int findPending(id<MTLTexture> tex, uint32_t level, uint32_t slice, uint8_t aspect) {
    for (size_t i = 0; i < sPending.size(); i++) {
        const Pending &p = sPending[i];
        if (p.tex == tex && p.level == level && p.slice == slice && p.aspect == aspect) return (int)i;
    }
    return -1;
}

void takePending(int i, Pending *out) {
    *out = sPending[(size_t)i];
    if ((size_t)i != sPending.size() - 1) sPending[(size_t)i] = sPending.back();
    sPending.pop_back();
}

void addPending(const Img &img, Aspect aspect, const double color[4], double depth, uint32_t stencil) {
    int i = findPending(img.tex, img.level, img.slice, aspect);
    if (i < 0) {
        if (sPending.capacity() == 0) sPending.reserve(32);
        sPending.emplace_back();
        i = (int)sPending.size() - 1;
    }
    Pending &p = sPending[(size_t)i];
    p.tex = img.tex;
    p.level = img.level;
    p.slice = img.slice;
    p.aspect = aspect;
    p.w = img.w;
    p.h = img.h;
    if (color) memcpy(p.color, color, sizeof(p.color));
    // a clear of an sRGB image rendered with GL_FRAMEBUFFER_SRGB on stores the encoded (raw) value, so a clear
    // pass on the raw storage and a pass through the sRGB view (which decodes it back) write the same bytes.
    if (color && aspect == AspectColor && img.view && isSrgbFormat(img.fmt)) srgbEncodeClear(p.color);
    p.depth = depth;
    p.stencil = stencil;
    p.obj = img.ref ? *img.ref : std::shared_ptr<Texture>();
    p.objStorage = p.obj ? p.obj->mtl : nil;
}

static void markPendingUsed(const Pending &p) {
    if (p.obj) {
        p.obj->lastUseSerial = cmd::serial();
        p.obj->contentVersion++;
        return;
    }
    for (auto &w : g.windows)
        if (w->color == p.tex) w->colorContentVersion++;
}

// Executes `n` whole-image clears with as few empty passes as possible (same size, <= 8 colour, 1 depth, 1 stencil
// per pass). No pass may be open. Clear-only passes draw nothing, so the query hooks are not called for them.
static void runClearPasses(Pending *list, int n) {
    std::vector<bool> done;
    bool doneSmall[64] = {};
    bool *isDone = doneSmall;
    if (n > 64) { done.assign((size_t)n, false); isDone = nullptr; }
    auto getDone = [&](int i) { return isDone ? isDone[i] : (bool)done[(size_t)i]; };
    auto setDone = [&](int i) { if (isDone) isDone[i] = true; else done[(size_t)i] = true; };
    VSM_POOL {
        for (int first = 0; first < n; first++) {
            if (getDone(first)) continue;
            MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
            int colors = 0;
            bool haveDepth = false, haveStencil = false;
            int w = list[first].w, h = list[first].h;
            for (int i = first; i < n; i++) {
                if (getDone(i)) continue;
                const Pending &p = list[i];
                if (p.w != w || p.h != h) continue;
                if (p.aspect == AspectColor) {
                    if (colors == kMaxColorAttachments) continue;
                    MTLRenderPassColorAttachmentDescriptor *a = d.colorAttachments[colors++];
                    a.texture = p.tex; a.level = p.level; a.slice = p.slice;
                    a.loadAction = MTLLoadActionClear;
                    a.clearColor = MTLClearColorMake(p.color[0], p.color[1], p.color[2], p.color[3]);
                    a.storeAction = MTLStoreActionStore;
                } else if (p.aspect == AspectDepth) {
                    if (haveDepth) continue;
                    haveDepth = true;
                    d.depthAttachment.texture = p.tex; d.depthAttachment.level = p.level; d.depthAttachment.slice = p.slice;
                    d.depthAttachment.loadAction = MTLLoadActionClear;
                    d.depthAttachment.clearDepth = p.depth;
                    d.depthAttachment.storeAction = MTLStoreActionStore;
                } else {
                    if (haveStencil) continue;
                    haveStencil = true;
                    d.stencilAttachment.texture = p.tex; d.stencilAttachment.level = p.level; d.stencilAttachment.slice = p.slice;
                    d.stencilAttachment.loadAction = MTLLoadActionClear;
                    d.stencilAttachment.clearStencil = p.stencil;
                    d.stencilAttachment.storeAction = MTLStoreActionStore;
                }
                setDone(i);
                markPendingUsed(p);
                gCounters.clearsInClearPasses++;
            }
            {
                Texture *objs[kMaxColorAttachments + 2] = {};
                passlog::beginPass(d, 0, objs, "clearpass");
            }
            id<MTLRenderCommandEncoder> e = [cmd::current() renderCommandEncoderWithDescriptor:d];
            e.label = @"vsm clear";
            [e endEncoding];
            gCounters.clearPasses++;
            stats.renderPasses++;
        }
    }
}

int flushPendingOn(id<MTLTexture> tex, Texture *obj) {
    if (sPending.empty() || (!tex && !obj)) return 0;
    Pending local[16];
    std::vector<Pending> more;
    int n = 0;
    for (size_t i = 0; i < sPending.size();) {
        if ((tex && sPending[i].tex == tex) || (obj && sPending[i].obj.get() == obj)) {
            Pending p;
            takePending((int)i, &p);
            if (n < 16) local[n++] = p;
            else more.push_back(p);
        } else {
            i++;
        }
    }
    if (!n) return 0;
    endPass(EndReason::Other);
    if (more.empty()) {
        runClearPasses(local, n);
        return n;
    }
    for (int i = 0; i < n; i++) more.push_back(local[i]);
    runClearPasses(more.data(), (int)more.size());
    return (int)more.size();
}

// ---- the open pass ---------------------------------------------------------------------------------------------------

bool imageInOpenPass(id<MTLTexture> tex) {
    if (!gPass.enc) return false;
    for (int i = 0; i < gPass.mtlCount; i++)
        if (gPass.mtl[i] == tex) return true;
    return false;
}

void markUsed(const Img &img) {
    if (img.obj) {
        img.obj->lastUseSerial = cmd::serial();
        img.obj->contentVersion++;
    } else if (img.win && img.tex == img.win->color) {
        img.win->colorContentVersion++;
    }
}

bool openPassMatches(Framebuffer *fb) {
    if (!gPass.enc || !fb || gPass.fb != fb) return false;
    if (fb->version == gPass.fbVersion && g.framebufferSrgb == gPass.srgb) return true;
    // Something about the framebuffer changed. Only a change of what the pass renders to needs a new pass (the read
    // buffer, or re-attaching the same image, does not).
    Resolved r;
    resolve(fb, &r);
    if (!r.sameTargets(gPass.res)) return false;
    gPass.fbVersion = fb->version;
    gPass.srgb = g.framebufferSrgb;
    gCounters.keptOnRebind++;
    return true;
}

static void setAttachment(MTLRenderPassAttachmentDescriptor *a, const Img &img, uint8_t aspect, bool *cleared, Pending *p,
                          bool dontCareLoad = false) {
    a.texture = img.view ? img.view : img.tex;
    a.level = img.level;
    a.slice = img.slice;
    a.depthPlane = 0;
    a.storeAction = MTLStoreActionStore;
    int i = findPending(img.tex, img.level, img.slice, aspect);
    if (i >= 0) {
        takePending(i, p);
        a.loadAction = MTLLoadActionClear;
        *cleared = true;
        gCounters.clearsFolded++;
    } else {
        a.loadAction = dontCareLoad ? MTLLoadActionDontCare : MTLLoadActionLoad;
        if (dontCareLoad) gCounters.dontCareLoads++;
        *cleared = false;
    }
}

static void noteAttached(Texture *obj, id<MTLTexture> tex, AttachmentUse use) {
    for (int i = 0; i < gPass.mtlCount; i++)
        if (gPass.mtl[i] == tex) goto haveMtl;
    gPass.mtl[gPass.mtlCount++] = tex;
haveMtl:
    if (!obj) return;
    for (int i = 0; i < gPass.attachedCount; i++)
        if (gPass.attached[i] == obj) return;
    gPass.attached[gPass.attachedCount] = obj;
    gPass.attachedUse[gPass.attachedCount++] = use;
}

id<MTLRenderCommandEncoder> beginPass(Framebuffer *fb, const Resolved &r, bool queryHooks, uint32_t attach, uint32_t dontCareLoad,
                                      uint64_t key, bool fromDraw) {
    VSM_POOL {
        if (!sDesc) sDesc = [MTLRenderPassDescriptor new];
        MTLRenderPassDescriptor *d = sDesc;
        gPass.res = r;
        gPass.attachedCount = 0;
        gPass.mtlCount = 0;
        const uint32_t full = fullMask(r);
        attach &= full;
        gPass.attachMask = attach;
        gPass.usedMask = 0;
        gPass.key = key;
        gPass.fromDraw = fromDraw;
        if (attach != full) {
            gCounters.reducedPasses++;
            gCounters.imagesNotAttached += (uint64_t)__builtin_popcount(full & ~attach);
        }
        Pending p;
        bool cleared;
        for (int i = 0; i < kMaxColorAttachments; i++) {
            MTLRenderPassColorAttachmentDescriptor *a = d.colorAttachments[i];
            const Img &c = r.color[i];
            if (i >= r.colorCount || !c.tex || !((attach >> i) & 1)) {
                a.texture = nil;
                continue;
            }
            setAttachment(a, c, AspectColor, &cleared, &p, (dontCareLoad >> i) & 1);
            if (cleared && c.view && isSrgbFormat(c.fmt)) srgbDecodeClear(p.color); // pending colours are raw (addPending)
            a.clearColor = cleared ? MTLClearColorMake(p.color[0], p.color[1], p.color[2], p.color[3]) : MTLClearColorMake(0, 0, 0, 0);
            noteAttached(c.obj, c.tex, AttachmentUse::Color);
            markUsed(c);
        }
        // Framebuffer 0's depth and stencil: the store action is decided when the pass ends (endPass): nothing needs
        // them after the frame is presented (see lateStore).
        gPass.lateStore = false;
        if (r.depth.tex && (attach & kAttDepth)) {
            setAttachment(d.depthAttachment, r.depth, AspectDepth, &cleared, &p);
            if (r.depth.win && g.windows.size() == 1) { d.depthAttachment.storeAction = MTLStoreActionUnknown; gPass.lateStore = true; }
            d.depthAttachment.clearDepth = cleared ? p.depth : 1.0;
            noteAttached(r.depth.obj, r.depth.tex, AttachmentUse::Depth);
            markUsed(r.depth);
        } else {
            d.depthAttachment.texture = nil;
            d.depthAttachment.storeAction = MTLStoreActionDontCare; // the descriptor is reused: no Unknown left over
        }
        if (r.stencil.tex && (attach & kAttStencil)) {
            setAttachment(d.stencilAttachment, r.stencil, AspectStencil, &cleared, &p);
            if (r.stencil.win && g.windows.size() == 1) { d.stencilAttachment.storeAction = MTLStoreActionUnknown; gPass.lateStore = true; }
            d.stencilAttachment.clearStencil = cleared ? p.stencil : 0;
            noteAttached(r.stencil.obj, r.stencil.tex, AttachmentUse::Depth);
            if (r.stencil.tex != r.depth.tex) markUsed(r.stencil);
        } else {
            d.stencilAttachment.texture = nil;
            d.stencilAttachment.storeAction = MTLStoreActionDontCare;
        }
        // The render area is the intersection of all attached images (GL). Metal renders to it when attachments
        // differ in size; with no attachment in the pass at all (every draw buffer GL_NONE and no depth) it needs it
        // to rasterise at all.
        d.renderTargetWidth = (NSUInteger)r.w;
        d.renderTargetHeight = (NSUInteger)r.h;
        d.defaultRasterSampleCount = r.samples ? r.samples : 1;
        d.visibilityResultBuffer = nil;
        layoutFor(r, attach, &gPass.layout);
        gPass.queryHooks = queryHooks;
        if (queryHooks) m7::configurePass(d);
        {
            Texture *objs[kMaxColorAttachments + 2] = {};
            for (int i = 0; i < kMaxColorAttachments; i++) objs[i] = i < r.colorCount ? r.color[i].obj : nullptr;
            objs[kMaxColorAttachments] = r.depth.obj;
            objs[kMaxColorAttachments + 1] = r.stencil.obj;
            passlog::beginPass(d, fb ? fb->name : 0u, objs, !queryHooks ? "clearonly" : attach != full ? "reduced" : "pass");
        }
        gPass.enc = [cmd::current() renderCommandEncoderWithDescriptor:d];
        passlog::afterEncoderCreated(d);
        if (!gPass.enc) {
            VSM_ERR("M3: could not create a render command encoder (%dx%d, %d colour attachments)", r.w, r.h, r.colorCount);
            return nil;
        }
        gPass.fb = fb;
        gPass.fbVersion = fb->version;
        gPass.srgb = g.framebufferSrgb;
        gPassSerial++;
        gCounters.passesBegun++;
        stats.renderPasses++;
        g.dirty |= DIRTY_ENCODER_ALL;
        g.dirty &= ~(uint64_t)DIRTY_FRAMEBUFFER;
        if (queryHooks) m7::passBegan(gPass.enc);
    }
    return gPass.enc;
}

// ---- interface -------------------------------------------------------------------------------------------------------

// ---- demand-driven attachments and don't-care loads --------------------------------------------------------------
//
// What the current draw needs attached (it reads the GL state of the draw about to be encoded):
//   colour draw buffer i  if the program's fragment function writes output i. Metal leaves an attachment whose
//                         output the function does not write unchanged, and GL leaves it unchanged or undefined, so
//                         an image that no draw of the pass writes has the same contents whether attached or not;
//   depth and stencil     if the depth test or the stencil test is enabled (GL neither tests nor writes depth or
//                         stencil otherwise; occlusion counts are the same: without a test every fragment passes).
// No program (or one that cannot draw): everything.
static uint32_t drawNeed(const Resolved &r, const m4::Reflection *rf) {
    if (!rf) return fullMask(r);
    uint32_t m = 0;
    for (int i = 0; i < r.colorCount; i++)
        if (r.color[i].tex && ((rf->fragmentOutputMask >> i) & 1)) m |= 1u << i;
    if ((g.depthTest && r.depth.tex) || (g.stencilTest && r.stencil.tex)) {
        if (r.depth.tex) m |= kAttDepth;
        if (r.stencil.tex) m |= kAttStencil;
    }
    return m;
}

// Colour attachments of `attach` that the draw described by gDrawNote overwrites at every pixel of the render area,
// so their old contents are never observed (see modules.h at DrawNote). Every condition is required:
//   glDrawArrays(GL_TRIANGLES, 0, 3) with the screen-triangle vertex function (vertices (-1,-1), (3,-1), (-1,3),
//   z = 0, w = 1: inside the clip volume, covering the clip square), not culled (that order is counter-clockwise in
//   GL), polygon mode fill, no rasterizer discard, the viewport and (if enabled) the scissor box covering the render
//   area, no depth or stencil test, no alpha-to-coverage / sample coverage / sample mask, a fragment function
//   without discard; and per attachment: the function writes that output (Metal writes every member of the output
//   struct), all four channels writable (RGB for an RGB-only format) and blending off.
static uint32_t dontCareLoads(const Resolved &r, const m4::Reflection *rf, uint32_t attach) {
    const DrawNote &n = gDrawNote;
    if (!rf || !n.arrays || n.mode != GL_TRIANGLES || n.first != 0 || n.count != 3) return 0;
    if (!rf->screenTriangle || rf->usesDiscard) return 0;
    // (GL: with no depth or stencil image the tests always pass.)
    if (g.rasterizerDiscard || g.polygonMode != GL_FILL || (g.depthTest && r.depth.tex) || (g.stencilTest && r.stencil.tex) ||
        g.sampleAlphaToCoverage || g.sampleCoverage || g.sampleMask || g.blend)
        return 0;
    if (g.cullFace) {
        const bool front = g.frontFace == GL_CCW;
        if (g.cullFaceMode == GL_FRONT_AND_BACK || (g.cullFaceMode == GL_FRONT && front) || (g.cullFaceMode == GL_BACK && !front)) return 0;
    }
    const int64_t vx = g.viewport[0], vy = g.viewport[1], vw = g.viewport[2], vh = g.viewport[3];
    if (vx > 0 || vy > 0 || vx + vw < r.w || vy + vh < r.h) return 0;
    if (g.scissorTest) {
        const int64_t sx = g.scissor[0], sy = g.scissor[1], sw = g.scissor[2], sh = g.scissor[3];
        if (sx > 0 || sy > 0 || sx + sw < r.w || sy + sh < r.h) return 0;
    }
    uint32_t m = 0;
    for (int i = 0; i < r.colorCount; i++) {
        if (!r.color[i].tex || !((attach >> i) & 1) || !((rf->fragmentOutputMask >> i) & 1)) continue;
        const bool *cm = g.colorMask[i];
        if (!(cm[0] && cm[1] && cm[2] && (cm[3] || r.color[i].alphaIsOne))) continue;
        m |= 1u << i;
    }
    return m;
}

// The images of r that have a clear waiting (sPending).
static uint32_t pendingMask(const Resolved &r) {
    if (sPending.empty()) return 0;
    uint32_t m = 0;
    for (int i = 0; i < r.colorCount; i++)
        if (r.color[i].tex && findPending(r.color[i].tex, r.color[i].level, r.color[i].slice, AspectColor) >= 0) m |= 1u << i;
    if (r.depth.tex && findPending(r.depth.tex, r.depth.level, r.depth.slice, AspectDepth) >= 0) m |= kAttDepth;
    if (r.stencil.tex && findPending(r.stencil.tex, r.stencil.level, r.stencil.slice, AspectStencil) >= 0) m |= kAttStencil;
    return m;
}

static uint64_t passKey(const Framebuffer *fb) {
    uint32_t ord = sOrdinal[fb]++;
    return ((uint64_t)(uintptr_t)fb * 0x9E3779B97F4A7C15ull) ^ ((uint64_t)ord + 1);
}

void noteClearOfOpenPass(uint32_t images) {
    if (gPass.key) learned(gPass.key).cur |= images;
}

static void learnFromOpenPass() {
    if (gPass.key) learned(gPass.key).cur |= gPass.usedMask;
}

// A draw of the open pass needs an image the pass did not attach: end it and continue in a pass with everything.
static id<MTLRenderCommandEncoder> splitPass(uint32_t need) {
    Learned &L = learned(gPass.key);
    L.cur |= gPass.usedMask | need;
    L.splits++;
    L.lastSplit = sFrame;
    gCounters.splits++;
    Framebuffer *fb = gPass.fb;
    Resolved r = gPass.res;
    const uint64_t key = gPass.key;
    endPass(EndReason::DrawBuffersChange);
    id<MTLRenderCommandEncoder> e = beginPass(fb, r, true, fullMask(r), 0, key, true);
    if (e) gPass.usedMask = need;
    return e;
}

static void logNeed(const char *what, uint32_t need) {
    if (__builtin_expect(!passlog::gOn, 1)) return;
    char b[96];
    snprintf(b, sizeof b, "  %s need 0x%x (program %u)", what, need, g.programPtr ? g.programPtr->name : 0u);
    passlog::note(b);
}

static id<MTLRenderCommandEncoder> checkNeed() {
    const uint32_t need = drawNeed(gPass.res, g.programPtr ? m4::reflection(g.programPtr) : nullptr);
    logNeed("draw", need);
    if (__builtin_expect(need & ~gPass.attachMask, 0)) return splitPass(need);
    gPass.usedMask |= need;
    return gPass.enc;
}

id<MTLRenderCommandEncoder> ensurePass() {
    if (__builtin_expect(gPass.enc != nil && !(g.dirty & DIRTY_FRAMEBUFFER), 1)) {
        if (__builtin_expect(!gPass.fromDraw || !(g.dirty & (DIRTY_PROGRAM | DIRTY_DEPTH_STENCIL)), 1)) return gPass.enc;
        return checkNeed();
    }
    Framebuffer *fb = drawFramebuffer();
    if (gPass.enc) {
        if (openPassMatches(fb)) {
            g.dirty &= ~(uint64_t)DIRTY_FRAMEBUFFER;
            return gPass.fromDraw ? checkNeed() : gPass.enc;
        }
        endPass(fb == gPass.fb ? EndReason::DrawBuffersChange : EndReason::FramebufferChange);
    }
    Resolved r;
    resolve(fb, &r);
    if (r.status != GL_FRAMEBUFFER_COMPLETE) {
        VSM_GL_ERROR(GL_INVALID_FRAMEBUFFER_OPERATION, "draw: the draw framebuffer is not complete");
        return nil;
    }
    if (r.w <= 0 || r.h <= 0) return nil; // a window with no size: nothing to draw into, and no GL error
    const m4::Reflection *rf = g.programPtr ? m4::reflection(g.programPtr) : nullptr;
    const uint32_t full = fullMask(r);
    const uint32_t need = drawNeed(r, rf);
    const uint64_t key = passKey(fb);
    uint32_t attach = full;
    const Learned &L = learned(key);
    // images with a clear waiting are attached too: the clear folds into the load action instead of a pass of its own
    if (L.splits < kMaxSplits) attach = need | pendingMask(r) | (L.havePrev ? L.prev : 0);
    // a packed depth-stencil image is attached as a whole
    if ((attach & (kAttDepth | kAttStencil)) && r.depth.tex && r.depth.tex == r.stencil.tex) attach |= (kAttDepth | kAttStencil) & full;
    if (gAttachAll) attach = full;
    id<MTLRenderCommandEncoder> e = beginPass(fb, r, true, attach, gAttachAll ? 0 : dontCareLoads(r, rf, attach & full), key, true);
    if (e) gPass.usedMask = need;
    logNeed("first draw", need);
    return e;
}

id<MTLRenderCommandEncoder> ensurePassAll() {
    Framebuffer *fb = drawFramebuffer();
    if (gPass.enc) {
        if (openPassMatches(fb) && gPass.attachMask == fullMask(gPass.res)) {
            g.dirty &= ~(uint64_t)DIRTY_FRAMEBUFFER;
            return gPass.enc;
        }
        endPass(fb == gPass.fb ? EndReason::DrawBuffersChange : EndReason::FramebufferChange);
    }
    Resolved r;
    resolve(fb, &r);
    if (r.status != GL_FRAMEBUFFER_COMPLETE) {
        VSM_GL_ERROR(GL_INVALID_FRAMEBUFFER_OPERATION, "draw: the draw framebuffer is not complete");
        return nil;
    }
    if (r.w <= 0 || r.h <= 0) return nil;
    return beginPass(fb, r, true, fullMask(r));
}

id<MTLRenderCommandEncoder> openEncoder() { return gPass.enc; }
uint64_t passSerial() { return gPassSerial; }
const PassLayout &passLayout() { return gPass.layout; }
void passSize(int *width, int *height) {
    *width = gPass.enc ? gPass.res.w : 0;
    *height = gPass.enc ? gPass.res.h : 0;
}

void endPass(EndReason why) {
    if (!gPass.enc) return;
    // M7 first, while the encoder can still take setVisibilityResultMode.
    if (gPass.queryHooks) m7::passEnded();
    learnFromOpenPass();
    if (gPass.lateStore) {
        // Framebuffer 0's depth and stencil after the frame is presented: GL makes no promise about the back buffer's
        // contents after a swap (the game clears colour and depth at the start of every frame), so nothing can read
        // them: not stored. Any other end (a framebuffer change, a readback): stored as usual.
        const MTLStoreAction a = why == EndReason::Present ? MTLStoreActionDontCare : MTLStoreActionStore;
        const int W = gPass.res.w, H = gPass.res.h;
        if (gPass.attachMask & kAttDepth) {
            [gPass.enc setDepthStoreAction:a];
            passlog::storeResolved(-1, a, (uint64_t)W * H * 4);
        }
        if ((gPass.attachMask & kAttStencil) && gPass.res.stencil.tex) {
            [gPass.enc setStencilStoreAction:a];
            passlog::storeResolved(-2, a, (uint64_t)W * H);
        }
        gPass.lateStore = false;
    }
    passlog::endPass((int)why);
    [gPass.enc endEncoding];
    gPass.enc = nil;
    gPass.fb = nullptr;
    gPass.attachedCount = 0;
    gPass.mtlCount = 0;
    gCounters.passesEnded++;
}

void willUseTexture(Texture *t, EndReason why) {
    if (!t) return;
    if (__builtin_expect(passlog::gOn, 0)) passlog::read(t, (int)why);
    if (gPass.enc) {
        for (int i = 0; i < gPass.attachedCount; i++)
            if (gPass.attached[i] == t) {
                endPass(why);
                break;
            }
    }
    if (__builtin_expect(!sPending.empty(), 0)) flushPendingOn(t->mtl, t);
}

AttachmentUse openPassUse(Texture *t) {
    if (!gPass.enc || !t) return AttachmentUse::None;
    for (int i = 0; i < gPass.attachedCount; i++)
        if (gPass.attached[i] == t) return gPass.attachedUse[i];
    return AttachmentUse::None;
}

void flushPendingClears(Framebuffer *fb) {
    if (sPending.empty() || !fb) return;
    if (fb->isDefault) {
        Window *w = windowOf(fb);
        if (!w) return;
        flushPendingOn(w->color);
        flushPendingOn(w->depthStencil);
        return;
    }
    for (const Attachment *a : {&fb->color[0], &fb->color[1], &fb->color[2], &fb->color[3], &fb->color[4], &fb->color[5],
                                &fb->color[6], &fb->color[7], &fb->depth, &fb->stencil}) {
        if (!a->texture || sPending.empty()) continue;
        Img img;
        if (imgFromAttachment(*a, &img) && img.tex) flushPendingOn(img.tex, a->texture.get());
    }
}

m2::AttachmentTarget readSource() {
    m2::AttachmentTarget none{nil, 0, 0, MTLPixelFormatInvalid, false, 0, 0};
    Framebuffer *fb = readFramebuffer();
    if (!fb) {
        VSM_GL_ERROR(GL_INVALID_FRAMEBUFFER_OPERATION, "read: no framebuffer (no current window)");
        return none;
    }
    endPass(EndReason::Readback);
    if (fb->readBuffer == GL_NONE) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, "read: the read buffer is GL_NONE");
        return none;
    }
    if (fb->isDefault) {
        Window *w = windowOf(fb);
        if (!w || !w->color) {
            VSM_GL_ERROR(GL_INVALID_FRAMEBUFFER_OPERATION, "read: the default framebuffer has no image");
            return none;
        }
        bool front = fb->readBuffer == GL_FRONT || fb->readBuffer == GL_FRONT_LEFT;
        id<MTLTexture> t = front && w->front ? w->front : w->color;
        flushPendingOn(t);
        return m2::AttachmentTarget{t, 0, 0, t.pixelFormat, false, (int)t.width, (int)t.height};
    }
    Resolved r;
    resolve(fb, &r);
    if (r.status != GL_FRAMEBUFFER_COMPLETE) {
        VSM_GL_ERROR(GL_INVALID_FRAMEBUFFER_OPERATION, "read: the read framebuffer is not complete");
        return none;
    }
    GLenum rb = fb->readBuffer;
    if (rb < GL_COLOR_ATTACHMENT0 || rb >= GL_COLOR_ATTACHMENT0 + (GLenum)kMaxColorAttachments) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, "read: read buffer is not a colour attachment");
        return none;
    }
    const Attachment &a = fb->color[rb - GL_COLOR_ATTACHMENT0];
    if (!a.texture) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, "read: nothing is attached at the read buffer");
        return none;
    }
    m2::AttachmentTarget t = m2::attachmentTarget(a.texture.get(), a.level, a.layer);
    if (!t.texture) t = standInTarget(a.texture.get(), a.level, a.layer);
    if (!t.texture) {
        VSM_GL_ERROR(GL_INVALID_FRAMEBUFFER_OPERATION, "read: the read buffer's attachment has no storage");
        return none;
    }
    if (!sPending.empty()) {
        int i = findPending(t.texture, t.level, t.slice, AspectColor);
        if (i >= 0) {
            Pending p;
            takePending(i, &p);
            runClearPasses(&p, 1);
        }
    }
    return t;
}

// ---- notifications ---------------------------------------------------------------------------------------------------

void onTextureDeleted(Texture *t) {
    // Core has already detached it from the bound framebuffers (which marks them changed). If the open pass renders
    // to it, the pass keeps its own reference to the Metal texture; a later ensurePass sees the change.
    (void)t;
}

void onFramebufferDeleted(Framebuffer *f) {
    if (gPass.enc && gPass.fb == f) endPass(EndReason::FramebufferChange);
}

void onContextReset() {
    if (gPass.enc) {
        [gPass.enc endEncoding];
        gPass.enc = nil;
    }
    gPass = OpenPass();
    sPending.clear();
    sLearned.clear();
    sOrdinal.clear();
    resetClearCaches();
    // Pass layout ids stay valid for the life of the process (keys.h), so the table is kept.
}

void onFrameEnded(Window *) {
    passlog::frameEnded();
    sOrdinal.clear();
    sFrame++;
    // Drop clears nobody can ever observe: the image's GL object is gone (only this list still holds it) or its
    // storage was replaced by a re-specification.
    for (size_t i = 0; i < sPending.size();) {
        const Pending &p = sPending[i];
        bool dead;
        if (p.obj) {
            dead = p.obj.use_count() == 1 || p.obj->mtl != p.objStorage;
        } else {
            dead = true; // framebuffer 0: alive only while some window still owns the image
            for (auto &w : g.windows)
                if (w->color == p.tex || w->depthStencil == p.tex) dead = false;
        }
        if (dead) {
            Pending x;
            takePending((int)i, &x);
        } else {
            i++;
        }
    }
}

} // namespace m3

// ---- GL entry point ------------------------------------------------------------------------------------------------

namespace gl {
GLenum CheckFramebufferStatusEXT(GLenum target) {
    Framebuffer *fb;
    if (target == GL_FRAMEBUFFER || target == GL_DRAW_FRAMEBUFFER) fb = drawFramebuffer();
    else if (target == GL_READ_FRAMEBUFFER) fb = readFramebuffer();
    else {
        VSM_GL_ERROR(GL_INVALID_ENUM, "glCheckFramebufferStatus: unknown target");
        return 0;
    }
    if (!fb) return GL_FRAMEBUFFER_UNDEFINED;
    m3::Resolved r;
    m3::resolve(fb, &r);
    return r.status;
}
} // namespace gl

} // namespace vsm
