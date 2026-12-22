// M2: what a draw binds. Sampler states (cached), the texture or texture view to sample, attachment targets for M3,
// the fallback textures for incomplete units, and the notifications from core.
#include <math.h>
#include <string.h>

#include <algorithm>
#include <unordered_map>

#include "m2_textures/m2.h"

namespace vsm {
namespace m2 {

// =================================================================================================================
// Samplers
// =================================================================================================================
namespace {
// Everything a MTLSamplerDescriptor is a function of, normalised (so GL parameter sets that mean the same Metal state
// share one object). Padding is zeroed: the key is hashed and compared as bytes.
struct MKey {
    uint8_t minF, magF, mipF, sA, tA, rA, border, compare, aniso, pad[3];
    float lodMin, lodMax, lodBias;
    bool operator==(const MKey &o) const { return memcmp(this, &o, sizeof *this) == 0; }
};
static_assert(sizeof(MKey) == 24, "MKey must have no implicit padding");
struct MKeyHash {
    size_t operator()(const MKey &k) const {
        const uint8_t *b = (const uint8_t *)&k;
        uint64_t h = 1469598103934665603ull;
        for (size_t i = 0; i < sizeof k; i++) h = (h ^ b[i]) * 1099511628211ull;
        return (size_t)h;
    }
};
std::unordered_map<MKey, id<MTLSamplerState>, MKeyHash> sSamplers;
id<MTLSamplerState> sDefault[2]; // samplerFor(nullptr, nullptr, how)

MTLSamplerAddressMode addressMode(GLenum w, bool *border) {
    switch (w) {
    case GL_CLAMP_TO_EDGE: return MTLSamplerAddressModeClampToEdge;
    case GL_CLAMP_TO_BORDER: *border = true; return MTLSamplerAddressModeClampToBorderColor;
    case GL_MIRRORED_REPEAT: return MTLSamplerAddressModeMirrorRepeat;
    case 0x8742 /* GL_MIRROR_CLAMP_TO_EDGE */: return MTLSamplerAddressModeMirrorClampToEdge;
    default: return MTLSamplerAddressModeRepeat;
    }
}

MTLCompareFunction compareFunction(GLenum f) {
    switch (f) {
    case GL_NEVER: return MTLCompareFunctionNever;
    case GL_LESS: return MTLCompareFunctionLess;
    case GL_EQUAL: return MTLCompareFunctionEqual;
    case GL_LEQUAL: return MTLCompareFunctionLessEqual;
    case GL_GREATER: return MTLCompareFunctionGreater;
    case GL_NOTEQUAL: return MTLCompareFunctionNotEqual;
    case GL_GEQUAL: return MTLCompareFunctionGreaterEqual;
    default: return MTLCompareFunctionAlways;
    }
}

MKey keyFor(const SamplerParams &sp, SampleAs how) {
    MKey k;
    memset(&k, 0, sizeof k);
    switch (sp.minFilter) {
    case GL_NEAREST: k.minF = MTLSamplerMinMagFilterNearest; k.mipF = MTLSamplerMipFilterNotMipmapped; break;
    case GL_LINEAR: k.minF = MTLSamplerMinMagFilterLinear; k.mipF = MTLSamplerMipFilterNotMipmapped; break;
    case GL_NEAREST_MIPMAP_NEAREST: k.minF = MTLSamplerMinMagFilterNearest; k.mipF = MTLSamplerMipFilterNearest; break;
    case GL_LINEAR_MIPMAP_NEAREST: k.minF = MTLSamplerMinMagFilterLinear; k.mipF = MTLSamplerMipFilterNearest; break;
    case GL_NEAREST_MIPMAP_LINEAR: k.minF = MTLSamplerMinMagFilterNearest; k.mipF = MTLSamplerMipFilterLinear; break;
    default: k.minF = MTLSamplerMinMagFilterLinear; k.mipF = MTLSamplerMipFilterLinear; break;
    }
    k.magF = sp.magFilter == GL_NEAREST ? MTLSamplerMinMagFilterNearest : MTLSamplerMinMagFilterLinear;
    bool border = false;
    k.sA = (uint8_t)addressMode(sp.wrapS, &border);
    k.tA = (uint8_t)addressMode(sp.wrapT, &border);
    k.rA = (uint8_t)addressMode(sp.wrapR, &border);
    if (border) {
        const float *c = sp.borderColor;
        static const float kColors[3][4] = {{0, 0, 0, 0}, {0, 0, 0, 1}, {1, 1, 1, 1}};
        static const MTLSamplerBorderColor kMetal[3] = {MTLSamplerBorderColorTransparentBlack, MTLSamplerBorderColorOpaqueBlack, MTLSamplerBorderColorOpaqueWhite};
        int best = 0;
        float bestD = INFINITY;
        for (int i = 0; i < 3; i++) {
            float d = 0;
            for (int j = 0; j < 4; j++) d += (c[j] - kColors[i][j]) * (c[j] - kColors[i][j]);
            if (d < bestD) { bestD = d; best = i; }
        }
        if (bestD != 0)
            VSM_LOG_ONCE(LOG_WARN, "M2: GL_TEXTURE_BORDER_COLOR (%g, %g, %g, %g) is not one of Metal's three border colours; using the nearest (%s). "
                                   "Logged once; see CONVENTIONS.md section 8 (open item)",
                         c[0], c[1], c[2], c[3], best == 0 ? "transparent black" : best == 1 ? "opaque black" : "opaque white");
        k.border = (uint8_t)kMetal[best];
    }
    if (how == SampleAs::DepthCompare) {
        if (sp.compareMode == GL_NONE)
            VSM_LOG_ONCE(LOG_WARN, "M2: a shadow sampler reads a texture whose GL_TEXTURE_COMPARE_MODE is GL_NONE (undefined in GL); using LEQUAL. Logged once");
        k.compare = (uint8_t)(sp.compareMode == GL_NONE ? MTLCompareFunctionLessEqual : compareFunction(sp.compareFunc));
    } else {
        k.compare = (uint8_t)MTLCompareFunctionNever; // Metal's default: no comparison
    }
    float a = sp.maxAnisotropy;
    k.aniso = (uint8_t)(a >= 16.f ? 16 : a <= 1.f ? 1 : (int)a);
    k.lodMin = fmaxf(sp.minLod, 0.f);
    k.lodMax = fmaxf(sp.maxLod, k.lodMin);
    if (sp.lodBias != 0) {
        if (dev.supportsLodBias) k.lodBias = fminf(fmaxf(sp.lodBias, -16.f), 15.99f);
        else VSM_LOG_ONCE(LOG_WARN, "M2: GL_TEXTURE_LOD_BIAS %g ignored: MTLSamplerDescriptor.lodBias needs macOS 26 (CONVENTIONS.md section 8). Logged once", sp.lodBias);
    }
    return k;
}

id<MTLSamplerState> create(const MKey &k) {
    id<MTLSamplerState> st = nil;
    VSM_POOL {
        MTLSamplerDescriptor *d = [MTLSamplerDescriptor new];
        d.minFilter = (MTLSamplerMinMagFilter)k.minF;
        d.magFilter = (MTLSamplerMinMagFilter)k.magF;
        d.mipFilter = (MTLSamplerMipFilter)k.mipF;
        d.sAddressMode = (MTLSamplerAddressMode)k.sA;
        d.tAddressMode = (MTLSamplerAddressMode)k.tA;
        d.rAddressMode = (MTLSamplerAddressMode)k.rA;
        d.borderColor = (MTLSamplerBorderColor)k.border;
        d.compareFunction = (MTLCompareFunction)k.compare;
        d.maxAnisotropy = k.aniso;
        d.lodMinClamp = k.lodMin;
        d.lodMaxClamp = k.lodMax;
        d.normalizedCoordinates = YES;
        if (@available(macOS 26.0, *)) {
            if (k.lodBias != 0) d.lodBias = k.lodBias;
        }
        st = [dev.device newSamplerStateWithDescriptor:d];
    }
    gStats.samplersCreated++;
    if (!st) VSM_ERR("M2: newSamplerStateWithDescriptor failed");
    return st;
}

id<MTLSamplerState> lookup(const SamplerParams &sp, SampleAs how) {
    MKey k = keyFor(sp, how);
    auto it = sSamplers.find(k);
    if (it != sSamplers.end()) return it->second;
    id<MTLSamplerState> st = create(k);
    if (st) sSamplers.emplace(k, st);
    return st;
}
} // namespace

void resetSamplers() {
    sSamplers.clear();
    sDefault[0] = sDefault[1] = nil;
}

} // namespace m2

// The interface (modules.h). Common case: one compare on the object's version.
id<MTLSamplerState> m2::samplerFor(Texture *t, Sampler *s, SampleAs how) {
    const uint32_t flag = how == SampleAs::DepthCompare ? 1u : 0u;
    if (s) {
        uint32_t key = (s->params.version << 1) | flag;
        if (s->cachedSamplerVersion == key) return s->cachedSampler;
        s->cachedSampler = lookup(s->params, how);
        s->cachedSamplerVersion = key;
        return s->cachedSampler;
    }
    if (t) {
        uint32_t key = (t->sampler.version << 1) | flag;
        if (t->cachedSamplerVersion == key) return t->cachedSampler;
        t->cachedSampler = lookup(t->sampler, how);
        t->cachedSamplerVersion = key;
        return t->cachedSampler;
    }
    // No texture: the sampler that goes with fallbackTexture(). A shadow lookup of an incomplete texture returns 0 in
    // GL whatever the reference value: a comparison that never passes.
    int i = (int)flag;
    if (!sDefault[i]) {
        SamplerParams sp;
        sp.minFilter = GL_NEAREST;
        sp.magFilter = GL_NEAREST;
        MKey k = keyFor(sp, SampleAs::Color);
        if (flag) k.compare = (uint8_t)MTLCompareFunctionNever;
        sDefault[i] = create(k);
    }
    return sDefault[i];
}

// =================================================================================================================
// Completeness and the texture to sample
// =================================================================================================================
namespace m2 {

static void effectiveLevels(Texture *t, int *base, int *maxL) {
    int b = t->baseLevel, m = t->maxLevel;
    if (t->immutable) {
        b = std::min(b, t->levels - 1);
        m = std::max(b, std::min(m, t->levels - 1));
    }
    *base = b;
    *maxL = m;
}

static bool isMipFilter(GLenum f) { return f != GL_NEAREST && f != GL_LINEAR; }

bool isComplete(Texture *t, GLenum minFilter) {
    if (!t || !t->mtl) return false;
    TexPriv *p = priv(t);
    int base, maxL;
    effectiveLevels(t, &base, &maxL);
    if (base >= t->levels || base > maxL) return false;
    const uint8_t faces = t->target == GL_TEXTURE_CUBE_MAP ? 0x3F : 0x01;
    if ((p->defined[base] & faces) != faces) return false;
    if (!isMipFilter(minFilter)) return true;
    int bw = levelDim(t->width, base), bh = levelDim(t->height, base), bd = t->target == GL_TEXTURE_3D ? levelDim(t->depth, base) : 1;
    int top = base + fullChainLevels(bw, bh, bd) - 1;
    int q = std::min(top, maxL);
    if (q >= t->levels) return false;
    for (int l = base + 1; l <= q; l++)
        if ((p->defined[l] & faces) != faces) return false;
    return true;
}

namespace {
// GL_TEXTURE_SWIZZLE_* as Metal channels, applied to the texel as GL defines it:
//   - a GL RGB format stored with four channels (alphaIsOne) has alpha 1;
//   - a depth texture read through a non-shadow sampler is (d, 0, 0, 1) in GL, but Metal returns (d, d, d, 1) for a
//     depth format read as texture2d<float> (measured against Apple's GL, swizzle scene), so its green and blue
//     map to zero. Depth textures therefore always sample through a view; a shadow comparison only reads red.
MTLTextureSwizzle swizzleChannel(GLenum gl, const Texture *t) {
    switch (gl) {
    case GL_RED: return MTLTextureSwizzleRed;
    case GL_GREEN: return t->isDepth ? MTLTextureSwizzleZero : MTLTextureSwizzleGreen;
    case GL_BLUE: return t->isDepth ? MTLTextureSwizzleZero : MTLTextureSwizzleBlue;
    case GL_ALPHA: return t->alphaIsOne || t->isDepth ? MTLTextureSwizzleOne : MTLTextureSwizzleAlpha;
    case GL_ZERO: return MTLTextureSwizzleZero;
    default: return MTLTextureSwizzleOne;
    }
}
MTLTextureSwizzleChannels samplingSwizzle(const Texture *t, SampleAs how) {
    // A shadow comparison with GL's identity swizzle reads only red: the storage itself, as before this pass.
    if (how == SampleAs::DepthCompare && t->swizzle[0] == GL_RED && t->swizzle[1] == GL_GREEN && t->swizzle[2] == GL_BLUE && t->swizzle[3] == GL_ALPHA)
        return MTLTextureSwizzleChannelsMake(MTLTextureSwizzleRed, MTLTextureSwizzleGreen, MTLTextureSwizzleBlue, MTLTextureSwizzleAlpha);
    return MTLTextureSwizzleChannelsMake(swizzleChannel(t->swizzle[0], t), swizzleChannel(t->swizzle[1], t), swizzleChannel(t->swizzle[2], t),
                                         swizzleChannel(t->swizzle[3], t));
}

// The textureForSampling cache lives in TexPriv; this is its key.
inline uint64_t sampleKeyFor(Texture *t, TexPriv *p, bool mip, SampleAs how) {
    return ((uint64_t)p->storageGen << 34) ^ ((uint64_t)t->sampler.version << 3) ^ ((uint64_t)mip << 2) ^ (uint64_t)how;
}
} // namespace

id<MTLTexture> textureForSamplingWith(Texture *t, Sampler *s, SampleAs how) {
    if (!t || !t->mtl) return nil;
    TexPriv *p = priv(t);
    if (t->mtl.sampleCount > 1) { // multisample textures: texelFetch only, no filtering, levels or swizzle
        p->everUsed = true;
        const SampleAs cls = samplerClass(p->sf);
        if (how == SampleAs::DepthCompare || cls != how) {
            VSM_LOG_ONCE(LOG_WARN, "M2: multisample texture %u is read by a sampler of another class (undefined in GL); it samples as (0, 0, 0, 1). Logged once", t->name);
            return nil;
        }
        if (!(p->defined[0] & 1)) return nil;
        t->lastUseSerial = cmd::serial();
        return t->mtl;
    }
    const bool mip = isMipFilter(s ? s->params.minFilter : t->sampler.minFilter);
    const uint64_t key = sampleKeyFor(t, p, mip, how) | (1ull << 63);
    if (p->sampleKey != key) {
        p->everUsed = true;
        p->orderDecided = true;
        p->sampleKey = key;
        p->sampleTex = nil;
        const SampleAs cls = samplerClass(p->sf);
        const GLenum minF = s ? s->params.minFilter : t->sampler.minFilter, magF = s ? s->params.magFilter : t->sampler.magFilter;
        if (how == SampleAs::DepthCompare && !t->isDepth) {
            VSM_LOG_ONCE(LOG_WARN, "M2: a shadow sampler reads colour texture %u (undefined in GL); it samples as incomplete. Logged once", t->name);
        } else if (how != SampleAs::DepthCompare && cls != (how == SampleAs::Color ? SampleAs::Color : how)) {
            // GL leaves a sampler of the wrong class undefined (Apple's GL reinterprets the bits); Metal's
            // validation refuses the binding. The fallback of the sampler's class, (0, 0, 0, 1), is bound instead.
            VSM_LOG_ONCE(LOG_WARN, "M2: texture %u (%s) is read by a %s sampler (undefined in GL); it samples as (0, 0, 0, 1). Logged once", t->name,
                         p->sf.name, how == SampleAs::Int ? "isampler" : how == SampleAs::Uint ? "usampler" : "float");
        } else if (p->sf.integer && (magF != GL_NEAREST || (minF != GL_NEAREST && minF != GL_NEAREST_MIPMAP_NEAREST))) {
            // GL 4.1 section 8.17: an integer texture is incomplete unless both filters are NEAREST (Apple: (0, 0, 0, 1)).
        } else if (isComplete(t, mip ? GL_NEAREST_MIPMAP_NEAREST : GL_NEAREST)) {
            int base, maxL;
            effectiveLevels(t, &base, &maxL);
            int top = std::min(maxL, t->levels - 1);
            // The view's swizzle: GL_TEXTURE_SWIZZLE_* applied to the GL texel, whose alpha is 1 for an
            // RGB-only format stored with four channels (alphaIsOne).
            const MTLTextureSwizzleChannels sw = samplingSwizzle(t, how);
            const uint32_t swKey = (uint32_t)sw.red | (uint32_t)sw.green << 8 | (uint32_t)sw.blue << 16 | (uint32_t)sw.alpha << 24;
            const uint32_t identity = (uint32_t)MTLTextureSwizzleRed | (uint32_t)MTLTextureSwizzleGreen << 8 | (uint32_t)MTLTextureSwizzleBlue << 16 |
                                      (uint32_t)MTLTextureSwizzleAlpha << 24;
            // sRGB formats : raw storage, decoded through an RGBA8Unorm_sRGB view.
            const MTLPixelFormat viewFmt = p->sf.srgb ? MTLPixelFormatRGBA8Unorm_sRGB : t->mtlFormat;
            bool needView = swKey != identity || base != 0 || top != t->levels - 1 || viewFmt != t->mtlFormat;
            if (!needView) {
                p->sampleTex = t->mtl;
            } else {
                if (!(p->viewTex && p->viewGen == p->storageGen && p->viewBase == base && p->viewTop == top && p->viewSwizzle == swKey)) {
                    VSM_POOL {
                        NSRange levels = NSMakeRange((NSUInteger)base, (NSUInteger)(top - base + 1));
                        NSUInteger slices = t->target == GL_TEXTURE_CUBE_MAP ? 6 : t->target == GL_TEXTURE_2D_ARRAY ? (NSUInteger)t->depth : 1;
                        if (swKey != identity) {
                            p->viewTex = [t->mtl newTextureViewWithPixelFormat:viewFmt textureType:t->mtl.textureType levels:levels slices:NSMakeRange(0, slices) swizzle:sw];
                        } else {
                            p->viewTex = [t->mtl newTextureViewWithPixelFormat:viewFmt textureType:t->mtl.textureType levels:levels slices:NSMakeRange(0, slices)];
                        }
                    }
                    p->viewGen = p->storageGen;
                    p->viewBase = base;
                    p->viewTop = top;
                    p->viewSwizzle = swKey;
                    gStats.viewsCreated++;
                }
                p->sampleTex = p->viewTex;
            }
        }
    }
    if (p->sampleTex) t->lastUseSerial = cmd::serial();
    return p->sampleTex;
}

} // namespace m2

id<MTLTexture> m2::textureForSampling(Texture *t, SampleAs how) { return textureForSamplingWith(t, nullptr, how); }
// modules.h form with the bound sampler object.
id<MTLTexture> m2::textureForSampling(Texture *t, Sampler *s, SampleAs how) { return textureForSamplingWith(t, s, how); }

// =================================================================================================================
// Attachments
// =================================================================================================================
m2::AttachmentTarget m2::attachmentTarget(Texture *t, GLint level, GLint layer) {
    AttachmentTarget at{nil, 0, 0, MTLPixelFormatInvalid, false, 0, 0};
    if (!t || !t->mtl || level < 0 || level >= t->levels || layer < 0) return at;
    TexPriv *p = priv(t);
    uint8_t bit = 1;
    switch (t->target) {
    case GL_TEXTURE_CUBE_MAP: if (layer > 5) return at; bit = (uint8_t)(1u << layer); break;
    case GL_TEXTURE_2D_ARRAY: case GL_TEXTURE_2D_MULTISAMPLE_ARRAY: if (layer >= t->depth) return at; break;
    case GL_TEXTURE_3D: if (layer >= levelDim(t->depth, level)) return at; break; // M3: `slice` is the depth plane
    default: if (layer != 0) return at; break;
    }
    if (!(p->defined[level] & bit)) return at; // GL: an attachment without an image makes the framebuffer incomplete
    if (!p->sf.renderable) return at;          // RGB9_E5 (Apple's GL: GL_FRAMEBUFFER_UNSUPPORTED)
    p->everAttached = true;
    p->everUsed = true;
    p->orderDecided = true;
    at.texture = t->mtl;
    at.level = (uint32_t)level;
    at.slice = (uint32_t)layer;
    at.format = t->mtlFormat;
    if (p->sf.srgb && g.framebufferSrgb) { // GL_FRAMEBUFFER_SRGB on: encode and blend in linear space
        at.format = MTLPixelFormatRGBA8Unorm_sRGB;
        at.renderView = srgbViewOf(t);
    }
    at.alphaIsOne = t->alphaIsOne;
    at.width = levelDim(t->width, level);
    at.height = levelDim(t->height, level);
    at.object = t;
    return at;
}

// =================================================================================================================
// Fallback textures: what an incomplete unit samples (GL: (0, 0, 0, 1); shadow lookups: 0 with samplerFor(null)).
// =================================================================================================================
namespace m2 {
static id<MTLTexture> sFallback[6][4]; // [target (2D, cube, 2D array, 3D, 2D multisample, 2D multisample array:)][Color, DepthCompare, Int, Uint]

static id<MTLTexture> makeFallback(MTLTextureType type, bool depth, int integer = 0) { // integer: 1 Int, 2 Uint
    id<MTLTexture> tex = nil;
    VSM_POOL {
        MTLTextureDescriptor *td = [MTLTextureDescriptor new];
        td.textureType = type;
        td.pixelFormat = depth ? MTLPixelFormatDepth32Float : integer == 1 ? MTLPixelFormatRGBA8Sint : integer == 2 ? MTLPixelFormatRGBA8Uint : MTLPixelFormatRGBA8Unorm;
        td.width = td.height = 1;
        td.usage = MTLTextureUsageShaderRead;
        td.storageMode = MTLStorageModePrivate;
        if (type == MTLTextureType2DMultisample || type == MTLTextureType2DMultisampleArray) {
            // a 4-sample (0, 0, 0, 1) texture for an unbound sampler2DMS, filled by a render pass clear (blits
            // cannot write multisampled textures).
            td.sampleCount = 4;
            td.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
            tex = [dev.device newTextureWithDescriptor:td];
            if (!tex) return nil;
            tex.label = @"m2 fallback multisample (0,0,0,1)";
            MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
            rp.colorAttachments[0].texture = tex;
            rp.colorAttachments[0].loadAction = MTLLoadActionClear;
            rp.colorAttachments[0].storeAction = MTLStoreActionStore;
            rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
            id<MTLCommandBuffer> cb = [dev.queue commandBuffer];
            [[cb renderCommandEncoderWithDescriptor:rp] endEncoding];
            [cb commit];
            return tex;
        }
        tex = [dev.device newTextureWithDescriptor:td];
        if (!tex) return nil;
        tex.label = depth ? @"m2 fallback depth" : @"m2 fallback (0,0,0,1)";
        // Filled by a blit in its own command buffer, committed now: queue order puts it before any use.
        id<MTLBuffer> src = [dev.device newBufferWithLength:16 options:MTLResourceStorageModeShared];
        if (depth) { float z = 0; memcpy(cpuOf(src), &z, 4); }
        else { uint8_t px[4] = {0, 0, 0, (uint8_t)(integer ? 1 : 255)}; memcpy(cpuOf(src), px, 4); }
        id<MTLCommandBuffer> cb = [dev.queue commandBuffer];
        id<MTLBlitCommandEncoder> enc = [cb blitCommandEncoder];
        NSUInteger slices = type == MTLTextureTypeCube ? 6 : 1;
        for (NSUInteger s = 0; s < slices; s++)
            [enc copyFromBuffer:src sourceOffset:0 sourceBytesPerRow:4 sourceBytesPerImage:4 sourceSize:MTLSizeMake(1, 1, 1) toTexture:tex
               destinationSlice:s destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
        [enc endEncoding];
        [cb commit];
    }
    return tex;
}

void resetFallbacks() {
    for (auto &a : sFallback) a[0] = a[1] = a[2] = a[3] = nil;
}
} // namespace m2

id<MTLTexture> m2::fallbackTexture(GLenum samplerTarget, SampleAs how) {
    int i;
    MTLTextureType type;
    switch (samplerTarget) {
    case GL_TEXTURE_CUBE_MAP: i = 1; type = MTLTextureTypeCube; break;
    case GL_TEXTURE_2D_ARRAY: i = 2; type = MTLTextureType2DArray; break;
    case GL_TEXTURE_3D: i = 3; type = MTLTextureType3D; break;
    case GL_TEXTURE_2D_MULTISAMPLE: i = 4; type = MTLTextureType2DMultisample; break;
    case GL_TEXTURE_2D_MULTISAMPLE_ARRAY: i = 5; type = MTLTextureType2DMultisampleArray; break;
    default: i = 0; type = MTLTextureType2D; break;
    }
    int j = how == SampleAs::DepthCompare ? 1 : how == SampleAs::Int ? 2 : how == SampleAs::Uint ? 3 : 0;
    if (j == 1 && i >= 3) return nil; // no shadow 3D or multisample samplers in GL
    if (!sFallback[i][j]) sFallback[i][j] = makeFallback(type, j == 1, j >= 2 ? j - 1 : 0);
    return sFallback[i][j];
}

// =================================================================================================================
// Notifications
// =================================================================================================================
void m2::onTextureDeleted(Texture *) {
    // Nothing to do: the object (and its storage) may live on as a framebuffer attachment; its private data is freed
    // with it, and command buffers keep the MTLTextures they use alive.
}
void m2::onSamplerDeleted(Sampler *) {}
void m2::onContextReset() {
    resetSamplers();
    resetFallbacks();
    resetStaging();
}
void m2::onFrameEnded(Window *) { frameEndedStaging(); }

} // namespace vsm
