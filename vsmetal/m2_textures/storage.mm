// M2: texture storage, uploads, mipmap generation and readbacks.
//
// ORDERING (device.h, "USE SERIALS"). A write into a texture the GPU may still use must not change what already
// encoded work sees. Uploads therefore go one of four ways:
//   1. in place (replaceRegion) when the storage is CPU-visible and the GPU is done with it;
//   2. a blit from staging memory in the frame command buffer, after ending the open render pass, when the open
//      command buffer already uses the texture (that pass split is GL's ordering, nothing cheaper reproduces it);
//   3. a blit in an "early" command buffer, committed at once, when a render pass is open but the open command
//      buffer does not use the texture at all: it runs after every committed use and before the open command
//      buffer, so the open pass is not split. (The common case: a GUI texture redrawn while the GUI pass is open,
//      last sampled in the previous frame.)
//   4. a fresh MTLTexture filled in place, when the upload covers the whole of a single-level texture that the open
//      command buffer uses (avoids the pass split of case 2).
// Never a wait for the GPU, except for readbacks of something the GPU still owes (stats.syncReadbacks).
#include <math.h>
#include <string.h>

#include <algorithm>
#include <atomic>
#include <memory>
#include <vector>

#include "m2_textures/m2.h"
#include "vsm_entrypoints.h"

namespace vsm {
namespace m2 {

bool gForcePrivateStorage = false;
bool gTestPassOpen = false;
M2Stats gStats;

constexpr int kMaxTextureSize = 16384;   // GL_MAX_TEXTURE_SIZE on Apple GL (M-series)
constexpr int kMax3DTextureSize = 2048;
constexpr int kMaxArrayLayers = 2048;

static void freePriv(void *p) { delete static_cast<TexPriv *>(p); }

TexPriv *priv(Texture *t) {
    if (!t->priv) {
        t->priv = new TexPriv();
        t->privFree = freePriv;
    }
    return static_cast<TexPriv *>(t->priv);
}

MTLTextureType metalTypeFor(GLenum target) {
    switch (target) {
    case GL_TEXTURE_CUBE_MAP: return MTLTextureTypeCube;
    case GL_TEXTURE_2D_ARRAY: return MTLTextureType2DArray;
    case GL_TEXTURE_3D: return MTLTextureType3D;
    default: return MTLTextureType2D;
    }
}

int fullChainLevels(int w, int h, int d) {
    int m = std::max(w, std::max(h, d)), n = 1;
    while (m > 1) { m >>= 1; n++; }
    return n;
}

static int sliceCount(Texture *t) {
    if (t->target == GL_TEXTURE_CUBE_MAP) return 6;
    if (t->target == GL_TEXTURE_2D_ARRAY) return t->depth;
    return 1;
}
static uint8_t allFaces(Texture *t) { return t->target == GL_TEXTURE_CUBE_MAP ? 0x3F : 0x01; }

id<MTLTexture> srgbViewOf(Texture *t) {
    TexPriv *p = priv(t);
    if (!t->mtl || !p->sf.srgb) return nil;
    if (!p->srgbView || p->srgbViewGen != p->storageGen || p->srgbView.parentTexture != t->mtl) {
        VSM_POOL {
            p->srgbView = [t->mtl newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB];
        }
        p->srgbViewGen = p->storageGen;
    }
    return p->srgbView;
}

bool allocateStorage(Texture *t, const StorageFormat &sf, MTLPixelFormat actual, int w, int h, int d, int levels, int samples) {
    TexPriv *p = priv(t);
    t->requestedSamples = 0;
    id<MTLTexture> tex = nil;
    VSM_POOL {
        MTLTextureDescriptor *td = [MTLTextureDescriptor new];
        td.textureType = metalTypeFor(t->target);
        if (samples > 1) td.textureType = t->target == GL_TEXTURE_2D_MULTISAMPLE_ARRAY ? MTLTextureType2DMultisampleArray : MTLTextureType2DMultisample;
        td.pixelFormat = actual;
        td.width = (NSUInteger)w;
        td.height = (NSUInteger)h;
        if (t->target == GL_TEXTURE_3D) td.depth = (NSUInteger)d;
        else if (t->target == GL_TEXTURE_2D_ARRAY || t->target == GL_TEXTURE_2D_MULTISAMPLE_ARRAY) td.arrayLength = (NSUInteger)d;
        td.mipmapLevelCount = (NSUInteger)levels;
        // In GL any texture can be attached to a framebuffer, so every texture is a render target.
        MTLTextureUsage usage = MTLTextureUsageShaderRead | (sf.renderable ? MTLTextureUsageRenderTarget : 0);
        if (sf.alphaIsOne || sf.srgb) usage |= MTLTextureUsagePixelFormatView; // swizzled sampling view (alpha = 1); sRGB views
        if (sf.hasStencil && sf.isDepth) usage |= MTLTextureUsagePixelFormatView; // the X32_Stencil8 view of stencil blits
        td.usage = usage;
        td.storageMode = (dev.device.hasUnifiedMemory && !gForcePrivateStorage) ? MTLStorageModeShared : MTLStorageModePrivate;
        if (samples > 1) {
            td.sampleCount = (NSUInteger)samples;
            td.mipmapLevelCount = 1;
            td.storageMode = MTLStorageModePrivate; // Metal: multisampled textures cannot be shared
        }
        tex = [dev.device newTextureWithDescriptor:td];
        if (tex) tex.label = [NSString stringWithFormat:@"gl texture %u %s", t->name, sf.name];
    }
    if (!tex) {
        VSM_ERR("M2: could not create a %dx%dx%d %s texture with %d levels", w, h, d, sf.name, levels);
        VSM_GL_ERROR(GL_OUT_OF_MEMORY, "texture allocation failed");
        return false;
    }
    t->mtl = tex;
    t->mtlFormat = actual;
    t->width = w;
    t->height = h;
    t->depth = t->target == GL_TEXTURE_CUBE_MAP ? 6 : d;
    t->levels = levels;
    t->alphaIsOne = sf.alphaIsOne;
    t->isDepth = sf.isDepth;
    t->lastUseSerial = 0; // fresh storage: no GPU work uses it (the old storage lives on in its command buffers)
    p->sf = sf;
    memset(p->defined, 0, sizeof p->defined);
    p->lastWriteSerial = 0;
    p->earlyCB = nil;
    p->everUsed = false; // this storage has not been sampled, attached or read yet
    p->storageGen++;
    return true;
}

// ---- CPU scratch ----------------------------------------------------------------------------------------------------

static std::unique_ptr<uint8_t[]> sScratch;
static size_t sScratchSize = 0;
uint8_t *cpuScratch(size_t bytes) {
    if (bytes > sScratchSize) {
        size_t n = std::max(bytes, sScratchSize * 2);
        sScratch.reset(new uint8_t[n]);
        sScratchSize = n;
    }
    return sScratch.get();
}

// ---- staging memory ------------------------------------------------------------------------------------------------
// Chunks of shared MTLBuffer memory. A chunk is handed to one command buffer at a time; its completion handler marks
// it free again. Allocations from the chunk of the current command buffer are bump allocations.

namespace {
struct Chunk {
    id<MTLBuffer> buffer = nil;
    size_t size = 0, used = 0;
    __weak id<MTLCommandBuffer> owner = nil;    // weak: identity check only
    std::shared_ptr<std::atomic<int>> pending = std::make_shared<std::atomic<int>>(0);
    uint64_t lastFrameUsed = 0;
};
std::vector<std::unique_ptr<Chunk>> sChunks;
Chunk *sCurrent = nullptr;
uint64_t sFrame = 0;
constexpr size_t kChunkSize = 4u << 20;
} // namespace

Staging stagingFor(id<MTLCommandBuffer> cb, size_t bytes) {
    bytes = (bytes + 255) & ~(size_t)255;
    Chunk *c = sCurrent;
    if (!(c && c->owner == cb && c->used + bytes <= c->size)) {
        c = nullptr;
        for (auto &k : sChunks)
            if (k->pending->load(std::memory_order_acquire) == 0 && k->size >= bytes && (!c || k->size < c->size)) c = k.get();
        if (!c) {
            auto k = std::make_unique<Chunk>();
            k->size = std::max(kChunkSize, bytes);
            VSM_POOL { k->buffer = [dev.device newBufferWithLength:k->size options:MTLResourceStorageModeShared | MTLResourceCPUCacheModeWriteCombined]; }
            if (!k->buffer) return Staging{nil, 0, nullptr};
            k->buffer.label = @"m2 staging";
            c = k.get();
            sChunks.push_back(std::move(k));
        }
        c->used = 0;
        c->owner = cb;
        c->pending->fetch_add(1, std::memory_order_acq_rel);
        std::shared_ptr<std::atomic<int>> pend = c->pending;
        [cb addCompletedHandler:^(id<MTLCommandBuffer>) { pend->fetch_sub(1, std::memory_order_acq_rel); }];
        sCurrent = c;
    }
    c->lastFrameUsed = sFrame;
    Staging s{c->buffer, c->used, (uint8_t *)cpuOf(c->buffer) + c->used};
    c->used += bytes;
    return s;
}

void frameEndedStaging() {
    sFrame++;
    // Keep a few idle chunks; drop big or long-unused ones.
    size_t kept = 0;
    for (size_t i = 0; i < sChunks.size();) {
        Chunk *c = sChunks[i].get();
        bool idle = c->pending->load(std::memory_order_acquire) == 0;
        bool drop = idle && c != sCurrent && (c->size > kChunkSize || kept >= 4 || sFrame - c->lastFrameUsed > 600);
        if (drop) {
            sChunks[i] = std::move(sChunks.back());
            sChunks.pop_back();
        } else {
            if (idle) kept++;
            i++;
        }
    }
    if (sScratchSize > (64u << 20)) {
        sScratch.reset();
        sScratchSize = 0;
    }
}

void resetStaging() {
    sCurrent = nullptr;
    sChunks.clear(); // command buffers keep their buffers alive; handlers hold the counters
    sScratch.reset();
    sScratchSize = 0;
}

// ---- GPU use ----------------------------------------------------------------------------------------------------------

static bool earlyPending(TexPriv *p) {
    if (!p->earlyCB) return false;
    if (p->earlyCB.status >= MTLCommandBufferStatusCompleted) {
        p->earlyCB = nil;
        return false;
    }
    return true;
}

bool gpuBusy(Texture *t) {
    TexPriv *p = priv(t);
    return t->lastUseSerial > cmd::completedSerial() || earlyPending(p);
}

bool gpuWritePending(Texture *t) {
    TexPriv *p = priv(t);
    uint64_t s = p->everAttached ? t->lastUseSerial : p->lastWriteSerial;
    return s > cmd::completedSerial() || earlyPending(p);
}

void syncForCpuRead(Texture *t) {
    TexPriv *p = priv(t);
    m3::willUseTexture(t, m3::EndReason::Readback);
    if (earlyPending(p)) {
        [p->earlyCB waitUntilCompleted];
        p->earlyCB = nil;
        stats.syncReadbacks++;
    }
    uint64_t s = p->everAttached ? t->lastUseSerial : p->lastWriteSerial;
    if (s <= cmd::completedSerial()) return;
    if (s >= cmd::serial() && cmd::isOpen()) {
        m3::endPass(m3::EndReason::Readback);
        cmd::commit(cmd::Wait::UntilCompleted); // counts stats.syncReadbacks
    } else {
        cmd::waitForCommitted();
        stats.syncReadbacks++;
    }
}

OrderedBlit beginOrderedBlit(Texture *t) {
    OrderedBlit ob;
    bool usedInOpen = cmd::isOpen() && t->lastUseSerial >= cmd::serial();
    if ((m3::openEncoder() != nil || gTestPassOpen) && !usedInOpen) {
        ob.cb = [dev.queue commandBuffer];
        ob.cb.label = @"m2 early upload";
        ob.early = true;
        stats.commandBuffers++;
    } else {
        m3::endPass(m3::EndReason::Upload);
        ob.cb = cmd::current();
    }
    ob.enc = [ob.cb blitCommandEncoder];
    return ob;
}

void endOrderedBlit(Texture *t, OrderedBlit &ob) {
    TexPriv *p = priv(t);
    [ob.enc endEncoding];
    ob.enc = nil;
    if (ob.early) {
        [ob.cb commit];
        p->earlyCB = ob.cb;
        gStats.earlyUploads++;
    } else {
        t->lastUseSerial = cmd::serial();
        p->lastWriteSerial = cmd::serial();
    }
    ob.cb = nil;
}

// ---- writes ---------------------------------------------------------------------------------------------------------

static void replaceInPlace(id<MTLTexture> tex, bool is3D, int level, int slice, int x, int y, int z, int w, int h, int d,
                           const uint8_t *bytes, size_t rowStride, size_t imageStride) {
    if (is3D) {
        [tex replaceRegion:MTLRegionMake3D((NSUInteger)x, (NSUInteger)y, (NSUInteger)z, (NSUInteger)w, (NSUInteger)h, (NSUInteger)d)
               mipmapLevel:(NSUInteger)level slice:0 withBytes:bytes bytesPerRow:rowStride bytesPerImage:imageStride];
        return;
    }
    for (int s = 0; s < d; s++)
        [tex replaceRegion:MTLRegionMake2D((NSUInteger)x, (NSUInteger)y, (NSUInteger)w, (NSUInteger)h) mipmapLevel:(NSUInteger)level
                     slice:(NSUInteger)(slice + s) withBytes:bytes + s * imageStride bytesPerRow:rowStride bytesPerImage:imageStride];
}

// depth-stencil storage (Depth32Float_Stencil8) is written plane by plane with blits from staging memory
// (Metal does not replace bytes of a combined depth-stencil texture from the CPU).
static void writeDepthStencil(Texture *t, int level, int slice, int x, int y, int w, int h, int d, ConstImage src, const Layout &sl) {
    const size_t depthBytes = (size_t)w * h * 4 * d, stencilBytes = (size_t)w * h * d;
    stats.textureBytesUploaded += depthBytes + stencilBytes;
    t->contentVersion++;
    m3::willUseTexture(t, m3::EndReason::Upload);
    VSM_POOL {
        OrderedBlit ob = beginOrderedBlit(t);
        Staging st = stagingFor(ob.cb, depthBytes + stencilBytes);
        if (!st.buffer) {
            VSM_ERR("M2: no staging memory for a %zu-byte depth-stencil upload", depthBytes + stencilBytes);
            endOrderedBlit(t, ob);
            return;
        }
        splitDepthStencil(src, sl, w, h, d, (float *)st.cpu, st.cpu + depthBytes);
        for (int s = 0; s < d; s++) {
            [ob.enc copyFromBuffer:st.buffer sourceOffset:st.offset + (size_t)s * w * h * 4 sourceBytesPerRow:(NSUInteger)w * 4 sourceBytesPerImage:(NSUInteger)w * h * 4
                        sourceSize:MTLSizeMake((NSUInteger)w, (NSUInteger)h, 1) toTexture:t->mtl destinationSlice:(NSUInteger)(slice + s)
                  destinationLevel:(NSUInteger)level destinationOrigin:MTLOriginMake((NSUInteger)x, (NSUInteger)y, 0) options:MTLBlitOptionDepthFromDepthStencil];
            [ob.enc copyFromBuffer:st.buffer sourceOffset:st.offset + depthBytes + (size_t)s * w * h sourceBytesPerRow:(NSUInteger)w sourceBytesPerImage:(NSUInteger)w * h
                        sourceSize:MTLSizeMake((NSUInteger)w, (NSUInteger)h, 1) toTexture:t->mtl destinationSlice:(NSUInteger)(slice + s)
                  destinationLevel:(NSUInteger)level destinationOrigin:MTLOriginMake((NSUInteger)x, (NSUInteger)y, 0) options:MTLBlitOptionStencilFromDepthStencil];
        }
        if (!ob.early) gStats.blitUploads++;
        endOrderedBlit(t, ob);
    }
}

void writePixels(Texture *t, int level, int slice, int x, int y, int z, int w, int h, int d, ConstImage src, const Layout &sl) {
    if (w <= 0 || h <= 0 || d <= 0 || !t->mtl) return;
    TexPriv *p = priv(t);
    if (p->sf.hasStencil) return writeDepthStencil(t, level, slice, x, y, w, h, d, src, sl);
    const Layout dl = storageLayout(p->sf, t->mtlFormat);
    const bool direct = sameLayout(sl, dl);
    const bool is3D = t->target == GL_TEXTURE_3D;
    const size_t rowBytes = (size_t)w * dl.bpp, imgBytes = rowBytes * (size_t)h, total = imgBytes * (size_t)d;
    stats.textureBytesUploaded += total;
    t->contentVersion++;
    m3::willUseTexture(t, m3::EndReason::Upload);
    const bool shared = t->mtl.storageMode == MTLStorageModeShared;

    if (shared && !gpuBusy(t)) { // 1. in place
        if (direct) {
            replaceInPlace(t->mtl, is3D, level, slice, x, y, z, w, h, d, src.p, src.rowStride, src.imageStride);
        } else {
            uint8_t *tmp = cpuScratch(total);
            convert(src, sl, Image{tmp, rowBytes, imgBytes}, dl, w, h, d);
            replaceInPlace(t->mtl, is3D, level, slice, x, y, z, w, h, d, tmp, rowBytes, imgBytes);
        }
        gStats.inPlaceUploads++;
        return;
    }

    const bool usedInOpen = cmd::isOpen() && t->lastUseSerial >= cmd::serial();
    const bool whole = t->levels == 1 && level == 0 && x == 0 && y == 0 && z == 0 && w == t->width && h == t->height &&
                       (is3D ? d == t->depth : (slice == 0 && d == sliceCount(t))) && (t->target != GL_TEXTURE_CUBE_MAP);
    if (shared && whole && usedInOpen && (m3::openEncoder() != nil || gTestPassOpen)) { // 4. a fresh texture instead of a pass split
        uint8_t defined[kMaxLevels];
        memcpy(defined, p->defined, sizeof defined);
        StorageFormat sf = p->sf;
        if (allocateStorage(t, sf, t->mtlFormat, t->width, t->height, is3D ? t->depth : (t->target == GL_TEXTURE_2D_ARRAY ? t->depth : 1), 1)) {
            memcpy(p->defined, defined, sizeof defined);
            if (direct) replaceInPlace(t->mtl, is3D, 0, 0, 0, 0, 0, w, h, d, src.p, src.rowStride, src.imageStride);
            else {
                uint8_t *tmp = cpuScratch(total);
                convert(src, sl, Image{tmp, rowBytes, imgBytes}, dl, w, h, d);
                replaceInPlace(t->mtl, is3D, 0, 0, 0, 0, 0, w, h, d, tmp, rowBytes, imgBytes);
            }
            gStats.wholeReplacements++;
        }
        return;
    }

    // 2. / 3. ordered blit from staging memory
    VSM_POOL {
        OrderedBlit ob = beginOrderedBlit(t);
        Staging st = stagingFor(ob.cb, total);
        if (!st.buffer) {
            VSM_ERR("M2: no staging memory for a %zu-byte upload", total);
            endOrderedBlit(t, ob);
            return;
        }
        convert(src, sl, Image{st.cpu, rowBytes, imgBytes}, dl, w, h, d);
        if (is3D) {
            [ob.enc copyFromBuffer:st.buffer sourceOffset:st.offset sourceBytesPerRow:rowBytes sourceBytesPerImage:imgBytes
                        sourceSize:MTLSizeMake((NSUInteger)w, (NSUInteger)h, (NSUInteger)d) toTexture:t->mtl destinationSlice:0
                  destinationLevel:(NSUInteger)level destinationOrigin:MTLOriginMake((NSUInteger)x, (NSUInteger)y, (NSUInteger)z)];
        } else {
            for (int s = 0; s < d; s++)
                [ob.enc copyFromBuffer:st.buffer sourceOffset:st.offset + s * imgBytes sourceBytesPerRow:rowBytes sourceBytesPerImage:imgBytes
                            sourceSize:MTLSizeMake((NSUInteger)w, (NSUInteger)h, 1) toTexture:t->mtl destinationSlice:(NSUInteger)(slice + s)
                      destinationLevel:(NSUInteger)level destinationOrigin:MTLOriginMake((NSUInteger)x, (NSUInteger)y, 0)];
        }
        if (!ob.early) gStats.blitUploads++;
        endOrderedBlit(t, ob);
    }
}

void copyDefinedLevels(Texture *t, id<MTLTexture> oldTex, int oldLevels, const uint8_t *oldDefined) {
    // Called after t->mtl was replaced; t's use serials describe the new storage (unused), so order against the old
    // texture's uses explicitly: a blit in the frame command buffer after ending the pass is always correct.
    TexPriv *p = priv(t);
    VSM_POOL {
        m3::endPass(m3::EndReason::Upload);
        id<MTLBlitCommandEncoder> enc = cmd::blitEncoder();
        int n = std::min(oldLevels, t->levels);
        for (int l = 0; l < n; l++) {
            if (!oldDefined[l]) continue;
            [enc copyFromTexture:oldTex sourceSlice:0 sourceLevel:(NSUInteger)l toTexture:t->mtl destinationSlice:0
                destinationLevel:(NSUInteger)l sliceCount:(NSUInteger)sliceCount(t) levelCount:1];
            p->defined[l] = oldDefined[l];
        }
        [enc endEncoding];
    }
    t->lastUseSerial = cmd::serial();
    p->lastWriteSerial = cmd::serial();
    gStats.reallocations++;
}

// Gives t storage with at least `levels` levels (same format, same level-0 size), keeping the defined levels.
static bool growLevels(Texture *t, int levels) {
    TexPriv *p = priv(t);
    id<MTLTexture> old = t->mtl;
    int oldLevels = t->levels;
    uint8_t oldDefined[kMaxLevels];
    memcpy(oldDefined, p->defined, sizeof oldDefined);
    m3::willUseTexture(t, m3::EndReason::Upload);
    int d = t->target == GL_TEXTURE_CUBE_MAP ? 1 : t->depth;
    if (!allocateStorage(t, p->sf, t->mtlFormat, t->width, t->height, d, levels)) return false;
    copyDefinedLevels(t, old, oldLevels, oldDefined); // a frame-buffer blit: runs after any early upload of `old`
    return true;
}

// ---- client data --------------------------------------------------------------------------------------------------

// Resolves the client pointer (or the bound pixel unpack buffer) for an upload of w x h x d pixels of layout l.
// Returns false (error set) if the call must stop.
static bool unpackSource(const Layout &l, int w, int h, int d, bool threeD, const void *pixels, ConstImage *out, bool *hasData, const char *fn) {
    *hasData = false;
    if (g.unpack.swapBytes || g.unpack.lsbFirst) {
        VSM_UNSUPPORTED(GL_INVALID_OPERATION, "%s: GL_UNPACK_SWAP_BYTES / GL_UNPACK_LSB_FIRST are not implemented", fn);
        return false;
    }
    ClientAddressing a = clientAddressing(g.unpack, l, w, h, d, threeD);
    if (g.pixelUnpackBuffer) {
        Buffer *b = g.buffers.get(g.pixelUnpackBuffer);
        uintptr_t off = (uintptr_t)pixels;
        if (!b || !b->size) { VSM_GL_ERROR(GL_INVALID_OPERATION, "pixel unpack buffer has no storage"); return false; }
        if (b->mapped) { VSM_GL_ERROR(GL_INVALID_OPERATION, "pixel unpack buffer is mapped"); return false; }
        if (off % (uintptr_t)compSize(l.comp)) { VSM_GL_ERROR(GL_INVALID_OPERATION, "unpack buffer offset not a multiple of the component size"); return false; }
        if (off + a.bytes > b->size) { VSM_GL_ERROR(GL_INVALID_OPERATION, "upload reads past the end of the pixel unpack buffer"); return false; }
        const uint8_t *base = (const uint8_t *)m1::cpuContents(b, false);
        if (!base) { VSM_GL_ERROR(GL_INVALID_OPERATION, "pixel unpack buffer has no CPU contents"); return false; }
        *out = ConstImage{base + off + a.offset, a.rowStride, a.imageStride};
        *hasData = true;
        return true;
    }
    if (!pixels) return true;
    *out = ConstImage{(const uint8_t *)pixels + a.offset, a.rowStride, a.imageStride};
    *hasData = true;
    return true;
}

static bool isBGRA8(const Layout &l) { return !l.packed && l.comp == Comp::U8 && l.n == 4 && l.ch[0] == 2 && l.ch[1] == 1 && l.ch[2] == 0; }

static bool formatClassEqual(const StorageFormat &a, const StorageFormat &b) {
    return a.mtl == b.mtl && a.alphaIsOne == b.alphaIsOne && a.layout.clampDepth == b.layout.clampDepth && a.layout.fixedDepth == b.layout.fixedDepth && a.hasStencil == b.hasStencil;
}

static bool reportFormatError(GLenum err, const char *why, const char *fn, GLint internalformat, GLenum format, GLenum type) {
    if (!err) return false;
    if (why) {
        VSM_LOG_ONCE(LOG_WARN, "%s: %s are not supported by this backend (internalformat 0x%04X, format 0x%04X, type 0x%04X)", fn, why,
                     (unsigned)internalformat, format, type);
        VSM_GL_ERROR(err, "unsupported texture format");
    } else {
        VSM_LOG_ONCE(LOG_WARN, "%s: (internalformat 0x%04X, format 0x%04X, type 0x%04X) is not a valid combination", fn, (unsigned)internalformat, format, type);
        VSM_GL_ERROR(err, "invalid texture format combination");
    }
    return true;
}

// glTexImage2D / glTexImage3D for one (level, face).
static void specifyImage(Texture *t, int face, GLint level, GLint internalformat, int w, int h, int d, const StorageFormat &sf,
                         const Layout &sl, ConstImage src, bool hasData) {
    TexPriv *p = priv(t);
    const uint8_t faceBit = t->target == GL_TEXTURE_CUBE_MAP ? (uint8_t)(1u << face) : 1;
    const bool is3D = t->target == GL_TEXTURE_3D;
    m3::willUseTexture(t, m3::EndReason::Upload);

    MTLPixelFormat want = sf.mtl;
    if (sf.orderFlexible) want = hasData && isBGRA8(sl) ? MTLPixelFormatBGRA8Unorm : MTLPixelFormatRGBA8Unorm;

    // Level-0 size implied by this image.
    int w0 = w << level, h0 = h << level, d0 = is3D ? d << level : d;
    bool have = t->mtl != nil;
    bool consistent = have && formatClassEqual(p->sf, sf) && w == levelDim(t->width, level) && h == levelDim(t->height, level) &&
                      (is3D ? d == levelDim(t->depth, level) : (t->target != GL_TEXTURE_2D_ARRAY || d == t->depth));
    if (w == 0 || h == 0 || d == 0) {
        // A zero-sized image: GL-legal, makes the texture incomplete. Metal cannot hold it.
        if (level == 0) {
            t->mtl = nil;
            t->width = w; t->height = h; t->depth = d; t->levels = 0;
            t->internalFormat = (GLenum)internalformat;
            p->sf = sf;
            memset(p->defined, 0, sizeof p->defined);
            p->storageGen++;
        }
        return;
    }
    if (!consistent) {
        if (have && level > 0) {
            // GL keeps such an image, and the texture is mipmap-incomplete. We do not store it; sampling (black when a
            // mipmapped filter is used, level 0 otherwise) is the same. Only a readback of that level would differ.
            VSM_LOG_ONCE(LOG_WARN, "M2: texture %u: level %d (%dx%d) does not match level 0 (%dx%d); stored as undefined (the texture is mipmap-incomplete, as in GL)",
                          t->name, level, w, h, t->width, t->height);
            p->defined[level < kMaxLevels ? level : kMaxLevels - 1] &= (uint8_t)~faceBit;
            p->storageGen++;
            return;
        }
        if (!allocateStorage(t, sf, want, w0, h0, d0, level + 1)) return;
        p->orderDecided = !sf.orderFlexible || hasData;
        if (level == 0) t->internalFormat = (GLenum)internalformat;
    } else {
        if (level >= t->levels) {
            if (!growLevels(t, std::max(level + 1, fullChainLevels(t->width, t->height, is3D ? t->depth : 1)))) return;
        }
        if (sf.orderFlexible && !p->orderDecided && hasData) {
            if (want != t->mtlFormat && !p->everUsed && !gpuBusy(t)) {
                uint8_t defined[kMaxLevels];
                memcpy(defined, p->defined, sizeof defined);
                if (!allocateStorage(t, p->sf, want, t->width, t->height, t->target == GL_TEXTURE_CUBE_MAP ? 1 : t->depth, t->levels)) return;
                memcpy(p->defined, defined, sizeof defined);
            }
            p->orderDecided = true;
        }
        if (level == 0) t->internalFormat = (GLenum)internalformat;
    }
    p->defined[level] |= faceBit;
    p->storageGen++;
    t->contentVersion++;
    if (hasData) writePixels(t, level, is3D ? 0 : face, 0, 0, 0, w, h, is3D ? d : (t->target == GL_TEXTURE_2D_ARRAY ? d : 1), src, sl);
}

static bool isCubeFace(GLenum target) { return target >= GL_TEXTURE_CUBE_MAP_POSITIVE_X && target <= GL_TEXTURE_CUBE_MAP_NEGATIVE_Z; }

static Texture *targetTexture(GLenum target, const char *fn) {
    Texture *t = boundTexture(target, true);
    if (!t && g.error == GL_NO_ERROR) VSM_GL_ERROR(GL_INVALID_OPERATION, "no texture object bound to the target (texture 0 is not supported)");
    (void)fn;
    return t;
}

} // namespace m2

// =================================================================================================================
// entry points
// =================================================================================================================
namespace gl {
using namespace m2;

void TexImage2D(GLenum target, GLint level, GLint internalformat, GLsizei width, GLsizei height, GLint border, GLenum format, GLenum type, const GLvoid *pixels) {
    const bool cube = isCubeFace(target);
    if (target != GL_TEXTURE_2D && !cube) return VSM_GL_ERROR(GL_INVALID_ENUM, "glTexImage2D: target");
    if (level < 0 || level >= kMaxLevels - 1) return VSM_GL_ERROR(GL_INVALID_VALUE, "glTexImage2D: level");
    if (width < 0 || height < 0 || width > kMaxTextureSize || height > kMaxTextureSize) return VSM_GL_ERROR(GL_INVALID_VALUE, "glTexImage2D: size");
    if (border != 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glTexImage2D: border must be 0");
    if (cube && width != height) return VSM_GL_ERROR(GL_INVALID_VALUE, "glTexImage2D: cube faces must be square");
    Layout sl;
    StorageFormat sf;
    const char *why = nullptr;
    if (reportFormatError(clientLayout(format, type, &sl, &why), why, "glTexImage2D", internalformat, format, type)) return;
    if (reportFormatError(storageFormat(internalformat, type, false, &sf, &why), why, "glTexImage2D", internalformat, format, type)) return;
    if (sf.isDepth != sl.depth) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexImage2D: depth and colour formats mixed");
    if (sf.integer != sl.integer) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexImage2D: integer and non-integer formats mixed");
    Texture *t = targetTexture(target, "glTexImage2D");
    if (!t) return;
    if (t->immutable) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexImage2D: immutable texture");
    VSM_POOL {
        ConstImage src{};
        bool hasData;
        if (!unpackSource(sl, width, height, 1, false, pixels, &src, &hasData, "glTexImage2D")) return;
        specifyImage(t, cube ? (int)(target - GL_TEXTURE_CUBE_MAP_POSITIVE_X) : 0, level, internalformat, width, height, 1, sf, sl, src, hasData);
    }
}

void TexImage3D(GLenum target, GLint level, GLint internalformat, GLsizei width, GLsizei height, GLsizei depth, GLint border, GLenum format, GLenum type, const GLvoid *pixels) {
    if (target != GL_TEXTURE_2D_ARRAY && target != GL_TEXTURE_3D) return VSM_GL_ERROR(GL_INVALID_ENUM, "glTexImage3D: target");
    if (level < 0 || level >= kMaxLevels - 1) return VSM_GL_ERROR(GL_INVALID_VALUE, "glTexImage3D: level");
    int maxWH = target == GL_TEXTURE_3D ? kMax3DTextureSize : kMaxTextureSize, maxD = target == GL_TEXTURE_3D ? kMax3DTextureSize : kMaxArrayLayers;
    if (width < 0 || height < 0 || depth < 0 || width > maxWH || height > maxWH || depth > maxD) return VSM_GL_ERROR(GL_INVALID_VALUE, "glTexImage3D: size");
    if (border != 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glTexImage3D: border must be 0");
    Layout sl;
    StorageFormat sf;
    const char *why = nullptr;
    if (reportFormatError(clientLayout(format, type, &sl, &why), why, "glTexImage3D", internalformat, format, type)) return;
    if (reportFormatError(storageFormat(internalformat, type, false, &sf, &why), why, "glTexImage3D", internalformat, format, type)) return;
    if (sf.isDepth != sl.depth) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexImage3D: depth and colour formats mixed");
    if (sf.integer != sl.integer) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexImage3D: integer and non-integer formats mixed");
    if (target == GL_TEXTURE_3D && sf.isDepth) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexImage3D: depth formats need a 2D array");
    Texture *t = targetTexture(target, "glTexImage3D");
    if (!t) return;
    if (t->immutable) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexImage3D: immutable texture");
    VSM_POOL {
        ConstImage src{};
        bool hasData;
        if (!unpackSource(sl, width, height, depth, true, pixels, &src, &hasData, "glTexImage3D")) return;
        specifyImage(t, 0, level, internalformat, width, height, depth, sf, sl, src, hasData);
    }
}

void TexStorage2D(GLenum target, GLsizei levels, GLenum internalformat, GLsizei width, GLsizei height) {
    if (target != GL_TEXTURE_2D && target != GL_TEXTURE_CUBE_MAP) return VSM_GL_ERROR(GL_INVALID_ENUM, "glTexStorage2D: target");
    StorageFormat sf;
    const char *why = nullptr;
    if (reportFormatError(storageFormat((GLint)internalformat, 0, true, &sf, &why), why, "glTexStorage2D", (GLint)internalformat, 0, 0)) return;
    if (levels < 1 || width < 1 || height < 1 || width > kMaxTextureSize || height > kMaxTextureSize) return VSM_GL_ERROR(GL_INVALID_VALUE, "glTexStorage2D: size or levels");
    if (target == GL_TEXTURE_CUBE_MAP && width != height) return VSM_GL_ERROR(GL_INVALID_VALUE, "glTexStorage2D: cube faces must be square");
    if (levels > fullChainLevels(width, height, 1)) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexStorage2D: too many levels");
    Texture *t = targetTexture(target, "glTexStorage2D");
    if (!t) return;
    if (t->immutable) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexStorage2D: texture is already immutable");
    VSM_POOL {
        m3::willUseTexture(t, m3::EndReason::Upload);
        if (!allocateStorage(t, sf, sf.mtl, width, height, 1, levels)) return;
        TexPriv *p = priv(t);
        for (int l = 0; l < levels; l++) p->defined[l] = allFaces(t);
        p->orderDecided = !sf.orderFlexible;
        t->immutable = true;
        t->internalFormat = internalformat;
        t->contentVersion++;
    }
}

void TexSubImage2D(GLenum target, GLint level, GLint xoffset, GLint yoffset, GLsizei width, GLsizei height, GLenum format, GLenum type, const GLvoid *pixels) {
    const bool cube = isCubeFace(target);
    if (target != GL_TEXTURE_2D && !cube) return VSM_GL_ERROR(GL_INVALID_ENUM, "glTexSubImage2D: target");
    Layout sl;
    const char *why = nullptr;
    if (reportFormatError(clientLayout(format, type, &sl, &why), why, "glTexSubImage2D", 0, format, type)) return;
    Texture *t = targetTexture(target, "glTexSubImage2D");
    if (!t) return;
    if (level < 0 || level >= kMaxLevels) return VSM_GL_ERROR(GL_INVALID_VALUE, "glTexSubImage2D: level");
    TexPriv *p = priv(t);
    const int face = cube ? (int)(target - GL_TEXTURE_CUBE_MAP_POSITIVE_X) : 0;
    const uint8_t faceBit = cube ? (uint8_t)(1u << face) : 1;
    // CRASH 2026-12-21 ("after final compo - OpenGL threw an error: InvalidOperation", first world frame on Metal only):
    // the game specifies a texture of 1800x0 (and 5x0) and then sub-uploads 1800x0 into it. Metal cannot make a
    // zero-height texture, so there is no storage, but in GL level 0 exists with that size and an empty sub-upload
    // inside it is valid and does nothing (Apple's GL raises nothing).
    if (level == 0 && !cube && (t->width == 0 || t->height == 0) && !t->mtl && xoffset >= 0 && yoffset >= 0 && width >= 0 && height >= 0 &&
        xoffset + width <= t->width && yoffset + height <= t->height && (width == 0 || height == 0))
        return;
    if (!t->mtl || level >= t->levels || !(p->defined[level] & faceBit)) {
        // First game run (RUN, 2026-12-20): two of these per --openWorld start where Apple's GL raised nothing. The
        // details say which texture and level, for the next look.
        static int sLogged = 0;
        if (sLogged++ < 8)
            VSM_WARN("M2: glTexSubImage2D into texture %u level %d (%dx%d at %d,%d): storage %s, %d levels of %dx%d, defined mask 0x%x, base %d max %d",
                     t->name, level, width, height, xoffset, yoffset, t->mtl ? "yes" : "none", t->levels, t->width, t->height,
                     level < kMaxLevels ? p->defined[level] : 0, t->baseLevel, t->maxLevel);
        return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexSubImage2D: the level has no image");
    }
    if (xoffset < 0 || yoffset < 0 || width < 0 || height < 0 || xoffset + width > levelDim(t->width, level) || yoffset + height > levelDim(t->height, level))
        return VSM_GL_ERROR(GL_INVALID_VALUE, "glTexSubImage2D: region outside the image");
    if (p->sf.isDepth != sl.depth) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexSubImage2D: depth and colour formats mixed");
    if (p->sf.integer != sl.integer) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexSubImage2D: integer and non-integer formats mixed");
    if (width == 0 || height == 0) return;
    VSM_POOL {
        ConstImage src{};
        bool hasData;
        if (!unpackSource(sl, width, height, 1, false, pixels, &src, &hasData, "glTexSubImage2D") || !hasData) return;
        if (p->sf.orderFlexible && !p->orderDecided) {
            MTLPixelFormat want = isBGRA8(sl) ? MTLPixelFormatBGRA8Unorm : MTLPixelFormatRGBA8Unorm;
            if (want != t->mtlFormat && !p->everUsed && !gpuBusy(t)) {
                uint8_t defined[kMaxLevels];
                memcpy(defined, p->defined, sizeof defined);
                StorageFormat sf = p->sf;
                if (!allocateStorage(t, sf, want, t->width, t->height, cube ? 1 : t->depth, t->levels)) return;
                memcpy(p->defined, defined, sizeof defined);
            }
            p->orderDecided = true;
        }
        writePixels(t, level, face, xoffset, yoffset, 0, width, height, 1, src, sl);
    }
}

void GenerateMipmap(GLenum target) {
    if (target != GL_TEXTURE_2D && target != GL_TEXTURE_CUBE_MAP && target != GL_TEXTURE_2D_ARRAY && target != GL_TEXTURE_3D)
        return VSM_GL_ERROR(GL_INVALID_ENUM, "glGenerateMipmap: target");
    Texture *t = targetTexture(target, "glGenerateMipmap");
    if (!t) return;
    TexPriv *p = priv(t);
    int base = t->baseLevel;
    if (t->immutable) base = std::min(base, t->levels - 1);
    if (!t->mtl || base >= t->levels || (p->defined[base] & allFaces(t)) != allFaces(t))
        return VSM_GL_ERROR(GL_INVALID_OPERATION, "glGenerateMipmap: the base level has no image (or the cube map is not cube complete)");
    if (p->sf.isDepth) { VSM_UNSUPPORTED(GL_INVALID_OPERATION, "glGenerateMipmap: mipmaps of depth textures are not implemented"); return; }
    if (!p->sf.renderable) { // RGB9_E5: Metal generates mipmaps only for renderable formats
        VSM_LOG_ONCE(LOG_WARN, "glGenerateMipmap: texture %u (%s): no levels generated (not implemented for this format). Logged once", t->name, p->sf.name);
        return;
    }
    if (p->sf.integer) { // Apple's GL accepts it without an error; Metal cannot filter integer formats
        VSM_LOG_ONCE(LOG_WARN, "glGenerateMipmap: texture %u has an integer format (%s): no levels generated (Apple raises no error either). Logged once", t->name, p->sf.name);
        return;
    }
    p->everUsed = true;
    p->orderDecided = true;
    const bool is3D = t->target == GL_TEXTURE_3D;
    int full = fullChainLevels(t->width, t->height, is3D ? t->depth : 1); // levels of the chain from level 0
    int q = std::min(full - 1, t->maxLevel);
    if (t->immutable) q = std::min(q, t->levels - 1);
    if (q <= base) return;
    VSM_POOL {
        if (!t->immutable && t->levels < q + 1 && !growLevels(t, full)) return;
        m3::willUseTexture(t, m3::EndReason::Upload);
        OrderedBlit ob = beginOrderedBlit(t);
        // Apple's GL regenerates every level it stores below the base level's chain, including defined levels above
        // GL_TEXTURE_MAX_LEVEL, but only levels base+1 .. min(p, MAX_LEVEL) become defined.
        id<MTLTexture> tex = t->mtl;
        // sRGB: Apple's GL averages in linear space (probe srgb.out: black and white make 188), as Metal does for an
        // sRGB format, so the levels are generated through the sRGB view .
        const MTLPixelFormat genFmt = p->sf.srgb ? MTLPixelFormatRGBA8Unorm_sRGB : t->mtlFormat;
        if (p->sf.srgb && base == 0) tex = srgbViewOf(t);
        if (base != 0)
            tex = [t->mtl newTextureViewWithPixelFormat:genFmt textureType:t->mtl.textureType
                                                 levels:NSMakeRange((NSUInteger)base, (NSUInteger)(t->levels - base))
                                                 slices:NSMakeRange(0, (NSUInteger)sliceCount(t))];
        [ob.enc generateMipmapsForTexture:tex];
        endOrderedBlit(t, ob);
    }
    for (int l = base + 1; l <= q; l++) p->defined[l] = allFaces(t);
    p->storageGen++;
    t->contentVersion++;
    gStats.mipGenerations++;
}

} // namespace gl

// ---- readbacks --------------------------------------------------------------------------------------------------------
namespace m2 {

// Reads (x, y, z) w x h x d of `level` (z = slice for arrays and cubes, depth for 3D) into client memory as `dl`.
static void readPixels(Texture *t, int level, int x, int y, int z, int w, int h, int d, const Layout &dl, void *pixels, GLsizei bufSize, const char *fn) {
    TexPriv *p = priv(t);
    const bool is3D = t->target == GL_TEXTURE_3D;
    ClientAddressing a = clientAddressing(g.pack, dl, w, h, d, is3D || t->target == GL_TEXTURE_2D_ARRAY || d > 1);
    uint8_t *dst;
    if (g.pixelPackBuffer) {
        Buffer *b = g.buffers.get(g.pixelPackBuffer);
        uintptr_t off = (uintptr_t)pixels;
        if (!b || !b->size || b->mapped) return VSM_GL_ERROR(GL_INVALID_OPERATION, "pixel pack buffer has no storage or is mapped");
        if (off + a.bytes > b->size) return VSM_GL_ERROR(GL_INVALID_OPERATION, "readback writes past the end of the pixel pack buffer");
        uint8_t *base = (uint8_t *)m1::cpuContents(b, true);
        if (!base) return VSM_GL_ERROR(GL_INVALID_OPERATION, "pixel pack buffer has no CPU contents");
        dst = base + off;
    } else {
        if (bufSize >= 0 && a.bytes > (size_t)bufSize) return VSM_GL_ERROR(GL_INVALID_OPERATION, "readback larger than bufSize");
        if (!pixels) return;
        dst = (uint8_t *)pixels;
    }
    if (w <= 0 || h <= 0 || d <= 0) return;
    p->everUsed = true;
    p->orderDecided = true;
    if (p->sf.hasStencil) { // both planes through staging memory, then joined (or the depth plane alone)
        Image out{dst + a.offset, a.rowStride, a.imageStride};
        VSM_POOL {
            m3::willUseTexture(t, m3::EndReason::Readback);
            m3::endPass(m3::EndReason::Readback);
            id<MTLCommandBuffer> cb = cmd::current();
            const size_t depthBytes = (size_t)w * h * 4 * d, stencilBytes = (size_t)w * h * d;
            Staging st = stagingFor(cb, depthBytes + stencilBytes);
            if (!st.buffer) return;
            id<MTLBlitCommandEncoder> enc = [cb blitCommandEncoder];
            for (int s = 0; s < d; s++) {
                [enc copyFromTexture:t->mtl sourceSlice:(NSUInteger)(z + s) sourceLevel:(NSUInteger)level sourceOrigin:MTLOriginMake((NSUInteger)x, (NSUInteger)y, 0)
                          sourceSize:MTLSizeMake((NSUInteger)w, (NSUInteger)h, 1) toBuffer:st.buffer destinationOffset:st.offset + (size_t)s * w * h * 4
                 destinationBytesPerRow:(NSUInteger)w * 4 destinationBytesPerImage:(NSUInteger)w * h * 4 options:MTLBlitOptionDepthFromDepthStencil];
                [enc copyFromTexture:t->mtl sourceSlice:(NSUInteger)(z + s) sourceLevel:(NSUInteger)level sourceOrigin:MTLOriginMake((NSUInteger)x, (NSUInteger)y, 0)
                          sourceSize:MTLSizeMake((NSUInteger)w, (NSUInteger)h, 1) toBuffer:st.buffer destinationOffset:st.offset + depthBytes + (size_t)s * w * h
                 destinationBytesPerRow:(NSUInteger)w destinationBytesPerImage:(NSUInteger)w * h options:MTLBlitOptionStencilFromDepthStencil];
            }
            [enc endEncoding];
            if (p->earlyCB) { [p->earlyCB waitUntilCompleted]; p->earlyCB = nil; }
            cmd::commit(cmd::Wait::UntilCompleted);
            if (dl.packed == PK_D24S8 || dl.packed == PK_D32FS8) joinDepthStencil((const float *)st.cpu, st.cpu + depthBytes, w, h, d, out, dl);
            else convert(ConstImage{st.cpu, (size_t)w * 4, (size_t)w * h * 4}, storageLayout(p->sf, t->mtlFormat), out, dl, w, h, d);
        }
        return;
    }
    const Layout sl = storageLayout(p->sf, t->mtlFormat);
    const size_t rowBytes = (size_t)w * sl.bpp, imgBytes = rowBytes * (size_t)h;
    Image out{dst + a.offset, a.rowStride, a.imageStride};
    VSM_POOL {
        if (t->mtl.storageMode == MTLStorageModeShared) {
            syncForCpuRead(t);
            const bool direct = sameLayout(sl, dl);
            uint8_t *tmp = direct ? out.p : cpuScratch(imgBytes * (size_t)d);
            size_t rs = direct ? out.rowStride : rowBytes, is = direct ? out.imageStride : imgBytes;
            if (is3D)
                [t->mtl getBytes:tmp bytesPerRow:rs bytesPerImage:is fromRegion:MTLRegionMake3D((NSUInteger)x, (NSUInteger)y, (NSUInteger)z, (NSUInteger)w, (NSUInteger)h, (NSUInteger)d)
                     mipmapLevel:(NSUInteger)level slice:0];
            else
                for (int s = 0; s < d; s++)
                    [t->mtl getBytes:tmp + s * is bytesPerRow:rs bytesPerImage:is fromRegion:MTLRegionMake2D((NSUInteger)x, (NSUInteger)y, (NSUInteger)w, (NSUInteger)h)
                         mipmapLevel:(NSUInteger)level slice:(NSUInteger)(z + s)];
            if (!direct) convert(ConstImage{tmp, rowBytes, imgBytes}, sl, out, dl, w, h, d);
        } else {
            // Private storage: copy into staging on the GPU, in order, and wait.
            m3::willUseTexture(t, m3::EndReason::Readback);
            m3::endPass(m3::EndReason::Readback);
            id<MTLCommandBuffer> cb = cmd::current();
            Staging st = stagingFor(cb, imgBytes * (size_t)d);
            if (!st.buffer) return;
            id<MTLBlitCommandEncoder> enc = [cb blitCommandEncoder];
            if (is3D)
                [enc copyFromTexture:t->mtl sourceSlice:0 sourceLevel:(NSUInteger)level sourceOrigin:MTLOriginMake((NSUInteger)x, (NSUInteger)y, (NSUInteger)z)
                          sourceSize:MTLSizeMake((NSUInteger)w, (NSUInteger)h, (NSUInteger)d) toBuffer:st.buffer destinationOffset:st.offset
                 destinationBytesPerRow:rowBytes destinationBytesPerImage:imgBytes];
            else
                for (int s = 0; s < d; s++)
                    [enc copyFromTexture:t->mtl sourceSlice:(NSUInteger)(z + s) sourceLevel:(NSUInteger)level sourceOrigin:MTLOriginMake((NSUInteger)x, (NSUInteger)y, 0)
                              sourceSize:MTLSizeMake((NSUInteger)w, (NSUInteger)h, 1) toBuffer:st.buffer destinationOffset:st.offset + s * imgBytes
                     destinationBytesPerRow:rowBytes destinationBytesPerImage:imgBytes];
            [enc endEncoding];
            if (p->earlyCB) { [p->earlyCB waitUntilCompleted]; p->earlyCB = nil; }
            cmd::commit(cmd::Wait::UntilCompleted);
            convert(ConstImage{st.cpu, rowBytes, imgBytes}, sl, out, dl, w, h, d);
        }
    }
}

static bool readFormat(Texture *t, GLenum format, GLenum type, Layout *dl, const char *fn) {
    const char *why = nullptr;
    GLenum err = clientLayout(format, type, dl, &why);
    if (err) {
        if (why) VSM_UNSUPPORTED(err, "%s: %s are not supported by this backend (format 0x%04X, type 0x%04X)", fn, why, format, type);
        else VSM_GL_ERROR(err, "readback format / type");
        return false;
    }
    if (dl->depth != priv(t)->sf.isDepth) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, "readback: depth and colour formats mixed");
        return false;
    }
    if (dl->integer != priv(t)->sf.integer) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, "readback: integer and non-integer formats mixed");
        return false;
    }
    if ((dl->packed == PK_D24S8 || dl->packed == PK_D32FS8) && !priv(t)->sf.hasStencil) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, "readback: GL_DEPTH_STENCIL from a texture without stencil");
        return false;
    }
    return true;
}

} // namespace m2

namespace gl {
using namespace m2;

void GetTexImage(GLenum target, GLint level, GLenum format, GLenum type, GLvoid *pixels) {
    const bool cube = isCubeFace(target);
    if (target != GL_TEXTURE_2D && target != GL_TEXTURE_2D_ARRAY && target != GL_TEXTURE_3D && !cube) return VSM_GL_ERROR(GL_INVALID_ENUM, "glGetTexImage: target");
    if (level < 0 || level >= kMaxLevels) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetTexImage: level");
    Texture *t = targetTexture(target, "glGetTexImage");
    if (!t) return;
    Layout dl;
    if (!t->mtl || level >= t->levels) return; // no image: nothing is written (GL leaves the memory alone)
    if (!readFormat(t, format, type, &dl, "glGetTexImage")) return;
    int face = cube ? (int)(target - GL_TEXTURE_CUBE_MAP_POSITIVE_X) : 0;
    if (!(priv(t)->defined[level] & (cube ? (1u << face) : 1u))) return;
    int w = levelDim(t->width, level), h = levelDim(t->height, level);
    int d = t->target == GL_TEXTURE_3D ? levelDim(t->depth, level) : t->target == GL_TEXTURE_2D_ARRAY ? t->depth : 1;
    readPixels(t, level, 0, 0, face, w, h, d, dl, pixels, -1, "glGetTexImage");
}

void GetTextureSubImage(GLuint texture, GLint level, GLint xoffset, GLint yoffset, GLint zoffset, GLsizei width, GLsizei height, GLsizei depth,
                        GLenum format, GLenum type, GLsizei bufSize, GLvoid *pixels) {
    Texture *t = g.textures.get(texture);
    if (!t || !t->target) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetTextureSubImage: not a texture");
    if (level < 0 || level >= kMaxLevels) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetTextureSubImage: level");
    if (!t->mtl || level >= t->levels) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetTextureSubImage: the level has no image");
    int lw = levelDim(t->width, level), lh = levelDim(t->height, level);
    int ld = t->target == GL_TEXTURE_3D ? levelDim(t->depth, level) : sliceCount(t);
    if (xoffset < 0 || yoffset < 0 || zoffset < 0 || width < 0 || height < 0 || depth < 0 || xoffset + width > lw || yoffset + height > lh || zoffset + depth > ld)
        return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetTextureSubImage: region outside the image");
    if (t->target == GL_TEXTURE_2D && (zoffset != 0 || depth != 1)) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetTextureSubImage: 2D textures have one slice");
    Layout dl;
    if (!readFormat(t, format, type, &dl, "glGetTextureSubImage")) return;
    readPixels(t, level, xoffset, yoffset, zoffset, width, height, depth, dl, pixels, bufSize, "glGetTextureSubImage");
}


// =================================================================================================================
// any-mod pass: renderbuffer storage, glTexStorage3D, glTexSubImage3D, level queries.
// Answers and errors as Apple's GL on this Mac.
// =================================================================================================================

static void renderbufferStorage(GLsizei samples, GLenum internalformat, GLsizei width, GLsizei height, const char *fn) {
    Renderbuffer *rb = g.renderbuffer ? g.renderbuffers.get(g.renderbuffer) : nullptr;
    if (!rb) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glRenderbufferStorage*: no renderbuffer bound");
    if (samples < 0 || width < 0 || height < 0 || width > kMaxTextureSize || height > kMaxTextureSize)
        return VSM_GL_ERROR(GL_INVALID_VALUE, "glRenderbufferStorage*: size or samples out of range");
    if (samples > 4) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glRenderbufferStorageMultisample: more samples than GL_MAX_SAMPLES (4)");
    // Unsized requests read back sized, as on Apple (RGBA -> RGBA8, DEPTH_COMPONENT -> DEPTH_COMPONENT24, ...).
    GLenum sized = internalformat;
    switch (internalformat) {
    case GL_RGBA: sized = GL_RGBA8; break;
    case GL_RGB: sized = GL_RGB8; break;
    case GL_RG: sized = GL_RG8; break;
    case GL_RED: sized = GL_R8; break;
    case GL_DEPTH_COMPONENT: sized = GL_DEPTH_COMPONENT24; break;
    case GL_DEPTH_STENCIL: sized = GL_DEPTH24_STENCIL8; break;
    case GL_DEPTH_COMPONENT32: sized = GL_DEPTH_COMPONENT24; break; // Apple reports it so
    default: break;
    }
    // Apple's GL refuses an R11F_G11F_B10F renderbuffer (GL_INVALID_OPERATION; the texture renders: probe packed.out)
    if (sized == GL_R11F_G11F_B10F) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glRenderbufferStorage*: R11F_G11F_B10F renderbuffers are refused (as by Apple's GL)");
    StorageFormat sf;
    if (sized == GL_STENCIL_INDEX8) {
        sf.mtl = MTLPixelFormatStencil8;
        sf.hasStencil = true;
        sf.name = "STENCIL_INDEX8";
    } else {
        const char *why = nullptr;
        if (reportFormatError(storageFormat((GLint)sized, 0, true, &sf, &why), why, fn, (GLint)internalformat, 0, 0)) return;
    }
    // multisampled storage (Apple: 1 -> 2, 3 -> 4 samples; integer formats cannot be multisampled,
    // GL_MAX_INTEGER_SAMPLES 1: GL_INVALID_OPERATION; probe msaa.out).
    if (samples > 0 && sf.integer) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glRenderbufferStorageMultisample: integer formats cannot be multisampled (GL_MAX_INTEGER_SAMPLES 1)");
    const int rounded = roundSamples(samples);
    if (!rb->storage) {
        rb->storage = std::make_shared<Texture>();
        rb->storage->target = GL_TEXTURE_2D;
    }
    Texture *t = rb->storage.get();
    VSM_POOL {
        m3::willUseTexture(t, m3::EndReason::Upload);
        if (width == 0 || height == 0) {
            t->mtl = nil;
            t->width = width; t->height = height; t->levels = 0;
            TexPriv *p = priv(t);
            memset(p->defined, 0, sizeof p->defined);
            p->storageGen++;
        } else {
            if (!allocateStorage(t, sf, sf.mtl, width, height, 1, 1, rounded)) return;
            t->requestedSamples = samples;
            TexPriv *p = priv(t);
            p->defined[0] = 1;
            p->orderDecided = true;
        }
        t->immutable = true;
        t->internalFormat = sized;
        t->contentVersion++;
    }
    rb->internalFormat = sized;
    rb->width = width;
    rb->height = height;
    rb->samples = rounded;
}

void RenderbufferStorage(GLenum target, GLenum internalformat, GLsizei width, GLsizei height) {
    if (target != GL_RENDERBUFFER) return VSM_GL_ERROR(GL_INVALID_ENUM, "glRenderbufferStorage: target must be GL_RENDERBUFFER");
    renderbufferStorage(0, internalformat, width, height, "glRenderbufferStorage");
}

void RenderbufferStorageMultisample(GLenum target, GLsizei samples, GLenum internalformat, GLsizei width, GLsizei height) {
    if (target != GL_RENDERBUFFER) return VSM_GL_ERROR(GL_INVALID_ENUM, "glRenderbufferStorageMultisample: target must be GL_RENDERBUFFER");
    renderbufferStorage(samples, internalformat, width, height, "glRenderbufferStorageMultisample");
}

// multisample textures (GL 3.2), sampled with texelFetch(sampler2DMS) and attached like 2D textures. Errors as
// GL 4.1 / Apple: samples 0 GL_INVALID_VALUE, more than 4 GL_INVALID_OPERATION, integer formats GL_INVALID_OPERATION
// (GL_MAX_INTEGER_SAMPLES 1), sizes as glTexImage2D. The sample count is rounded as Apple's (1 -> 2, 3 -> 4).
static void texImageMultisample(GLenum target, GLsizei samples, GLenum internalformat, GLsizei width, GLsizei height, GLsizei depth,
                                GLboolean fixed, const char *fn) {
    if (samples <= 0 || width < 0 || height < 0 || depth < 0 || width > kMaxTextureSize || height > kMaxTextureSize || depth > kMaxArrayLayers)
        return VSM_GL_ERROR(GL_INVALID_VALUE, "glTexImage*Multisample: samples, size or depth out of range");
    if (samples > 4) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexImage*Multisample: more samples than GL_MAX_COLOR_TEXTURE_SAMPLES (4)");
    StorageFormat sf;
    const char *why = nullptr;
    if (reportFormatError(storageFormat((GLint)internalformat, 0, true, &sf, &why), why, fn, (GLint)internalformat, 0, 0)) return;
    if (sf.integer) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexImage*Multisample: integer formats cannot be multisampled (GL_MAX_INTEGER_SAMPLES 1)");
    if (!sf.renderable) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexImage*Multisample: the format is not renderable");
    Texture *t = targetTexture(target, fn);
    if (!t) return;
    if (t->immutable) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexImage*Multisample: texture is immutable");
    VSM_POOL {
        m3::willUseTexture(t, m3::EndReason::Upload);
        if (width == 0 || height == 0 || depth == 0) {
            t->mtl = nil;
            t->width = width; t->height = height; t->levels = 0;
            TexPriv *p = priv(t);
            memset(p->defined, 0, sizeof p->defined);
            p->storageGen++;
        } else {
            if (!allocateStorage(t, sf, sf.mtl, width, height, depth, 1, roundSamples(samples))) return;
            t->requestedSamples = samples;
            TexPriv *p = priv(t);
            p->defined[0] = 1;
            p->orderDecided = true;
        }
        priv(t)->fixedSampleLocations = fixed != GL_FALSE;
        t->internalFormat = internalformat;
        t->contentVersion++;
    }
}

void TexImage2DMultisample(GLenum target, GLsizei samples, GLint internalformat, GLsizei width, GLsizei height, GLboolean fixedsamplelocations) {
    if (target != GL_TEXTURE_2D_MULTISAMPLE) return VSM_GL_ERROR(GL_INVALID_ENUM, "glTexImage2DMultisample: target must be GL_TEXTURE_2D_MULTISAMPLE");
    texImageMultisample(target, samples, (GLenum)internalformat, width, height, 1, fixedsamplelocations, "glTexImage2DMultisample");
}

void TexImage3DMultisample(GLenum target, GLsizei samples, GLint internalformat, GLsizei width, GLsizei height, GLsizei depth,
                           GLboolean fixedsamplelocations) {
    if (target != GL_TEXTURE_2D_MULTISAMPLE_ARRAY) return VSM_GL_ERROR(GL_INVALID_ENUM, "glTexImage3DMultisample: target must be GL_TEXTURE_2D_MULTISAMPLE_ARRAY");
    texImageMultisample(target, samples, (GLenum)internalformat, width, height, depth, fixedsamplelocations, "glTexImage3DMultisample");
}

void TexStorage3D(GLenum target, GLsizei levels, GLenum internalformat, GLsizei width, GLsizei height, GLsizei depth) {
    if (target != GL_TEXTURE_2D_ARRAY && target != GL_TEXTURE_3D) {
        if (target == GL_TEXTURE_CUBE_MAP_ARRAY) {
            VSM_UNSUPPORTED(GL_INVALID_ENUM, "glTexStorage3D: cube map array textures are not implemented by vsmetal");
            return;
        }
        return VSM_GL_ERROR(GL_INVALID_ENUM, "glTexStorage3D: target");
    }
    StorageFormat sf;
    const char *why = nullptr;
    if (reportFormatError(storageFormat((GLint)internalformat, 0, true, &sf, &why), why, "glTexStorage3D", (GLint)internalformat, 0, 0)) return;
    const bool is3D = target == GL_TEXTURE_3D;
    const int maxWH = is3D ? kMax3DTextureSize : kMaxTextureSize, maxD = is3D ? kMax3DTextureSize : kMaxArrayLayers;
    if (levels < 1 || width < 1 || height < 1 || depth < 1 || width > maxWH || height > maxWH || depth > maxD)
        return VSM_GL_ERROR(GL_INVALID_VALUE, "glTexStorage3D: size or levels");
    if (levels > fullChainLevels(width, height, is3D ? depth : 1)) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexStorage3D: too many levels");
    if (is3D && sf.isDepth) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexStorage3D: depth formats need a 2D array");
    Texture *t = targetTexture(target, "glTexStorage3D");
    if (!t) return;
    if (t->immutable) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexStorage3D: texture is already immutable");
    VSM_POOL {
        m3::willUseTexture(t, m3::EndReason::Upload);
        if (!allocateStorage(t, sf, sf.mtl, width, height, depth, levels)) return;
        TexPriv *p = priv(t);
        for (int l = 0; l < levels; l++) p->defined[l] = 1;
        p->orderDecided = !sf.orderFlexible;
        t->immutable = true;
        t->internalFormat = internalformat;
        t->contentVersion++;
    }
}

void TexSubImage3D(GLenum target, GLint level, GLint xoffset, GLint yoffset, GLint zoffset, GLsizei width, GLsizei height, GLsizei depth,
                   GLenum format, GLenum type, const GLvoid *pixels) {
    if (target != GL_TEXTURE_2D_ARRAY && target != GL_TEXTURE_3D) return VSM_GL_ERROR(GL_INVALID_ENUM, "glTexSubImage3D: target");
    Layout sl;
    const char *why = nullptr;
    if (reportFormatError(clientLayout(format, type, &sl, &why), why, "glTexSubImage3D", 0, format, type)) return;
    Texture *t = targetTexture(target, "glTexSubImage3D");
    if (!t) return;
    if (level < 0 || level >= kMaxLevels) return VSM_GL_ERROR(GL_INVALID_VALUE, "glTexSubImage3D: level");
    TexPriv *p = priv(t);
    if (!t->mtl || level >= t->levels || !(p->defined[level] & 1)) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexSubImage3D: the level has no image");
    const bool is3D = target == GL_TEXTURE_3D;
    const int ld = is3D ? levelDim(t->depth, level) : t->depth;
    if (xoffset < 0 || yoffset < 0 || zoffset < 0 || width < 0 || height < 0 || depth < 0 || xoffset + width > levelDim(t->width, level) ||
        yoffset + height > levelDim(t->height, level) || zoffset + depth > ld)
        return VSM_GL_ERROR(GL_INVALID_VALUE, "glTexSubImage3D: region outside the image");
    if (p->sf.isDepth != sl.depth) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexSubImage3D: depth and colour formats mixed");
    if (p->sf.integer != sl.integer) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexSubImage3D: integer and non-integer formats mixed");
    if (width == 0 || height == 0 || depth == 0) return;
    VSM_POOL {
        ConstImage src{};
        bool hasData;
        // No data and no unpack buffer: nothing to copy (Apple's GL crashes on this call; GL leaves it undefined).
        if (!unpackSource(sl, width, height, depth, true, pixels, &src, &hasData, "glTexSubImage3D") || !hasData) return;
        if (p->sf.orderFlexible && !p->orderDecided) {
            MTLPixelFormat want = isBGRA8(sl) ? MTLPixelFormatBGRA8Unorm : MTLPixelFormatRGBA8Unorm;
            if (want != t->mtlFormat && !p->everUsed && !gpuBusy(t)) {
                uint8_t defined[kMaxLevels];
                memcpy(defined, p->defined, sizeof defined);
                StorageFormat sf = p->sf;
                if (!allocateStorage(t, sf, want, t->width, t->height, t->depth, t->levels)) return;
                memcpy(p->defined, defined, sizeof defined);
            }
            p->orderDecided = true;
        }
        // writePixels takes (slice, z): array layers are slices, 3D depth is z.
        if (is3D) writePixels(t, level, 0, xoffset, yoffset, zoffset, width, height, depth, src, sl);
        else writePixels(t, level, zoffset, xoffset, yoffset, 0, width, height, depth, src, sl);
    }
}

// The sized GL format a texture's storage reads back as (Apple reports sized formats for unsized requests).
static GLenum sizedFormatOf(Texture *t) {
    const GLenum f = t->internalFormat;
    switch (f) {
    case GL_RGBA: case GL_RGB: case GL_RG: case GL_RED: case GL_DEPTH_COMPONENT: case 0: break;
    case GL_DEPTH_COMPONENT32: return GL_DEPTH_COMPONENT24; // Apple
    default: return f;
    }
    const bool a1 = t->alphaIsOne;
    switch (t->mtlFormat) {
    case MTLPixelFormatRGBA8Unorm: case MTLPixelFormatBGRA8Unorm: return a1 ? GL_RGB8 : GL_RGBA8;
    case MTLPixelFormatRGBA16Unorm: return a1 ? GL_RGB16 : GL_RGBA16;
    case MTLPixelFormatRGBA16Float: return a1 ? GL_RGB16F : GL_RGBA16F;
    case MTLPixelFormatRGBA32Float: return a1 ? GL_RGB32F : GL_RGBA32F;
    case MTLPixelFormatRG8Unorm: return GL_RG8;
    case MTLPixelFormatRG16Unorm: return GL_RG16;
    case MTLPixelFormatRG16Float: return GL_RG16F;
    case MTLPixelFormatRG32Float: return GL_RG32F;
    case MTLPixelFormatR8Unorm: return GL_R8;
    case MTLPixelFormatR16Unorm: return GL_R16;
    case MTLPixelFormatR16Float: return GL_R16F;
    case MTLPixelFormatR32Float: return GL_R32F;
    case MTLPixelFormatDepth32Float: return priv(t)->sf.layout.fixedDepth ? GL_DEPTH_COMPONENT24 : GL_DEPTH_COMPONENT32F;
    default: return f ? f : GL_RGBA;
    }
}

static bool levelParam(GLenum target, GLint level, GLenum pname, double *v, const char *fn) {
    GLenum bindTarget = target;
    int face = 0;
    switch (target) {
    case GL_TEXTURE_2D: case GL_TEXTURE_2D_ARRAY: case GL_TEXTURE_3D: case GL_TEXTURE_1D: case GL_TEXTURE_1D_ARRAY: case GL_TEXTURE_RECTANGLE:
    case GL_TEXTURE_2D_MULTISAMPLE: case GL_TEXTURE_2D_MULTISAMPLE_ARRAY: case GL_TEXTURE_BUFFER: case GL_TEXTURE_CUBE_MAP_ARRAY:
        break;
    case GL_PROXY_TEXTURE_2D: case GL_PROXY_TEXTURE_3D: case GL_PROXY_TEXTURE_2D_ARRAY: case GL_PROXY_TEXTURE_CUBE_MAP:
        VSM_UNSUPPORTED(GL_INVALID_ENUM, "%s: proxy textures are not implemented by vsmetal", fn);
        return false;
    default:
        if (target >= GL_TEXTURE_CUBE_MAP_POSITIVE_X && target <= GL_TEXTURE_CUBE_MAP_NEGATIVE_Z) {
            bindTarget = GL_TEXTURE_CUBE_MAP;
            face = (int)(target - GL_TEXTURE_CUBE_MAP_POSITIVE_X);
            break;
        }
        VSM_GL_ERROR(GL_INVALID_ENUM, "glGetTexLevelParameter*: target (GL_TEXTURE_CUBE_MAP needs a face)");
        return false;
    }
    if (level < 0 || level >= kMaxLevels - 1) { VSM_GL_ERROR(GL_INVALID_VALUE, "glGetTexLevelParameter*: level out of range"); return false; }
    Texture *t = boundTexture(bindTarget, true);
    if (!t) {
        if (g.error == GL_NO_ERROR) VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetTexLevelParameter*: no texture bound");
        return false;
    }
    TexPriv *p = priv(t);
    const uint8_t faceBit = bindTarget == GL_TEXTURE_CUBE_MAP ? (uint8_t)(1u << face) : 1;
    const bool defined = t->mtl && level < t->levels && (p->defined[level] & faceBit);
    const GLenum sized = sizedFormatOf(t);
    const FormatBits b = formatBits(defined ? t->mtlFormat : MTLPixelFormatInvalid, t->alphaIsOne, sized);
    const bool is3D = t->target == GL_TEXTURE_3D;
    switch (pname) {
    case GL_TEXTURE_WIDTH: *v = defined ? levelDim(t->width, level) : 0; return true;
    case GL_TEXTURE_HEIGHT: *v = defined ? levelDim(t->height, level) : 0; return true;
    case GL_TEXTURE_DEPTH: *v = defined ? (is3D ? levelDim(t->depth, level) : t->target == GL_TEXTURE_2D_ARRAY ? t->depth : 1) : 0; return true;
    case GL_TEXTURE_INTERNAL_FORMAT: *v = sized; return true; // Apple: an undefined level reports the texture's format too
    case GL_TEXTURE_RED_SIZE: *v = b.r; return true;
    case GL_TEXTURE_GREEN_SIZE: *v = b.g; return true;
    case GL_TEXTURE_BLUE_SIZE: *v = b.b; return true;
    case GL_TEXTURE_ALPHA_SIZE: *v = b.a; return true;
    case GL_TEXTURE_DEPTH_SIZE: *v = b.d; return true;
    case GL_TEXTURE_STENCIL_SIZE: *v = b.s; return true;
    case GL_TEXTURE_SHARED_SIZE: *v = 0; return true;
    case GL_TEXTURE_RED_TYPE: *v = b.r ? b.type : GL_NONE; return true;
    case GL_TEXTURE_GREEN_TYPE: *v = b.g ? b.type : GL_NONE; return true;
    case GL_TEXTURE_BLUE_TYPE: *v = b.b ? b.type : GL_NONE; return true;
    case GL_TEXTURE_ALPHA_TYPE: *v = b.a ? b.type : GL_NONE; return true;
    case GL_TEXTURE_DEPTH_TYPE: *v = b.d ? b.type : GL_NONE; return true;
    case GL_TEXTURE_COMPRESSED: *v = GL_FALSE; return true;
    case GL_TEXTURE_COMPRESSED_IMAGE_SIZE: VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetTexLevelParameter*: the image is not compressed"); return false;
    case GL_TEXTURE_SAMPLES: *v = defined && t->mtl.sampleCount > 1 ? (double)t->mtl.sampleCount : 0; return true;
    case GL_TEXTURE_FIXED_SAMPLE_LOCATIONS: *v = p->fixedSampleLocations ? GL_TRUE : GL_FALSE; return true;
    case GL_TEXTURE_BUFFER_DATA_STORE_BINDING: *v = 0; return true;
    default: VSM_GL_ERROR(GL_INVALID_ENUM, "glGetTexLevelParameter*: unknown pname"); return false;
    }
}

void GetTexLevelParameteriv(GLenum target, GLint level, GLenum pname, GLint *params) {
    double v;
    if (levelParam(target, level, pname, &v, "glGetTexLevelParameteriv") && params) *params = (GLint)v;
}

void GetTexLevelParameterfv(GLenum target, GLint level, GLenum pname, GLfloat *params) {
    double v;
    if (levelParam(target, level, pname, &v, "glGetTexLevelParameterfv") && params) *params = (GLfloat)v;
}

} // namespace gl
} // namespace vsm
