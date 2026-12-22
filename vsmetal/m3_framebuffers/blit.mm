// M3, any-mod pass: glBlitFramebuffer, glCopyTexSubImage2D/3D, glCopyTexImage2D and the
// integer glClearBuffer forms.
//
// One copy routine serves all of them. An unscaled, unflipped, unscissored copy between images of the same Metal
// format is a blit-encoder copy; anything else (scaling, flipping, a format conversion, the scissor) is a draw of one
// triangle that reads the source: NEAREST picks the texel GL's rule picks (floor of the mapped pixel centre), LINEAR
// samples with clamp-to-edge. Depth is copied by a fragment function writing [[depth(any)]].
//
// Error choices follow Apple's GL on this Mac. Images are in GL row order
// (CONVENTIONS.md section 1), so GL pixel coordinates are Metal texel coordinates: no flip anywhere.
//
// Stencil: a stencil blit that is not one blit-encoder copy is a draw whose fragment function exports
// the source's stencil index ([[stencil]], REPLACE), so stencil-only images, scaled and mirrored stencil blits work.
// A 1:1 depth-only blit between two depth-stencil images is still one blit-encoder copy, which copies the stencil
// too (kept: it is the game's path).
//
// Not implemented (logged once, GL_INVALID_OPERATION, nothing copied): a scaled or converting depth or stencil blit
// whose source cannot be sampled (framebuffer 0's depth buffer is not shader-readable),
// and a 3D texture as a blit source. Multisampling does not exist in this backend (every image has one sample), so
// the multisample rules of glBlitFramebuffer never apply.
#include <cmath>
#include <unordered_map>

#include "m3_framebuffers/m3_internal.h"
#include "vsm_entrypoints.h"

namespace vsm { namespace m3 {
namespace {

const char *kBlitSource = R"MSL(
#include <metal_stdlib>
using namespace metal;
struct V { float4 p [[position]]; };
vertex V vsm_blit_vs(uint vid [[vertex_id]]) {
    V o;
    float2 q = float2((vid << 1) & 2, vid & 2);
    o.p = float4(q * 2.0 - 1.0, 0.0, 1.0);
    return o;
}
// The source position of a destination pixel centre, per axis (GL 4.1 section 18.3.1), computed as Apple's GL does
// (measured: a mirrored NEAREST blit picks the mirrored index of the unmirrored pick): t = (frag - dstLow) * scale
// with a positive scale; a texel index is base + dir * floor(t), a sampling position base + dir * t.
struct P { float2 dstLow; float2 scale; float2 base; float2 dir; float2 baseLinear; float2 invSize; int2 maxTexel; };
int2 nearestTexel(float2 frag, constant P &p) {
    float2 t = floor((frag - p.dstLow) * p.scale);
    return clamp(int2(p.base + p.dir * t), int2(0), p.maxTexel);
}
fragment float4 vsm_blit_nearest(V in [[stage_in]], texture2d<float> t [[texture(0)]], constant P &p [[buffer(0)]]) {
    return t.read(uint2(nearestTexel(in.p.xy, p)));
}
fragment float4 vsm_blit_linear(V in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant P &p [[buffer(0)]]) {
    float2 u = p.baseLinear + p.dir * ((in.p.xy - p.dstLow) * p.scale);
    return t.sample(s, u * p.invSize, level(0.0));
}
struct D { float d [[depth(any)]]; };
fragment D vsm_blit_depth(V in [[stage_in]], depth2d<float> t [[texture(0)]], constant P &p [[buffer(0)]]) {
    int2 c = nearestTexel(in.p.xy, p);
    D o;
    o.d = t.read(uint2(c));
    return o;
}
// glClearBufferiv / uiv into an integer image (ANY2: integer formats exist now).
fragment int4 vsm_clear_int(V in [[stage_in]], constant int4 &v [[buffer(0)]]) { return v; }
fragment uint4 vsm_clear_uint(V in [[stage_in]], constant uint4 &v [[buffer(0)]]) { return v; }
// Stencil (ANY2): the source stencil index exported as the fragment's stencil reference, written with REPLACE.
struct SO { uint s [[stencil]]; };
fragment SO vsm_blit_stencil(V in [[stage_in]], texture2d<uint> t [[texture(0)]], constant P &p [[buffer(0)]]) {
    SO o;
    o.s = t.read(uint2(nearestTexel(in.p.xy, p))).r;
    return o;
}
// NEAREST blits between integer images (GL allows only NEAREST for them).
fragment int4 vsm_blit_nearest_int(V in [[stage_in]], texture2d<int> t [[texture(0)]], constant P &p [[buffer(0)]]) {
    return t.read(uint2(nearestTexel(in.p.xy, p)));
}
fragment uint4 vsm_blit_nearest_uint(V in [[stage_in]], texture2d<uint> t [[texture(0)]], constant P &p [[buffer(0)]]) {
    return t.read(uint2(nearestTexel(in.p.xy, p)));
}
// ANY2: a multisample colour resolve as Apple's GL computes it (measured, e2e scene msaa): the samples summed in
// order in float, times 1 / n, converted on store. Metal's hardware resolve rounds some ties the other way.
fragment float4 vsm_resolve(V in [[stage_in]], texture2d_ms<float> t [[texture(0)]]) {
    uint2 c = uint2(in.p.xy);
    uint n = t.get_num_samples();
    float4 s = t.read(c, 0);
    for (uint i = 1; i < n; i++) s += t.read(c, i);
    return s * (1.0 / float(n));
}
)MSL";

struct BlitParams { float dstLow[2], scale[2], base[2], dir[2], baseLinear[2], invSize[2]; int32_t maxTexel[2]; };

enum Kind : uint32_t { KNearest = 0, KLinear = 1, KDepth = 2, KClearInt = 3, KClearUint = 4, KNearestInt = 6, KNearestUint = 7, KStencil = 8, KResolve = 9 }; // 5: the vertex function

id<MTLLibrary> sLib = nil;
id<MTLFunction> sFn[10] = {};
std::unordered_map<uint64_t, id<MTLRenderPipelineState>> sPipes;
id<MTLDepthStencilState> sDepthAlways = nil, sNoDepth = nil, sStencilReplace = nil;
id<MTLSamplerState> sLinear = nil;

bool ensureLibrary() {
    if (sLib) return true;
    VSM_POOL {
        NSError *err = nil;
        sLib = [dev.device newLibraryWithSource:@(kBlitSource) options:nil error:&err];
        if (!sLib) {
            VSM_ERR("M3: the blit shader library did not compile: %s", err.localizedDescription.UTF8String);
            return false;
        }
        const char *names[] = {"vsm_blit_nearest", "vsm_blit_linear", "vsm_blit_depth", "vsm_clear_int", "vsm_clear_uint", "vsm_blit_vs",
                               "vsm_blit_nearest_int", "vsm_blit_nearest_uint", "vsm_blit_stencil", "vsm_resolve"};
        for (int i = 0; i < 10; i++) sFn[i] = [sLib newFunctionWithName:@(names[i])];
        MTLDepthStencilDescriptor *sd = [MTLDepthStencilDescriptor new];
        sd.depthCompareFunction = MTLCompareFunctionAlways;
        sd.depthWriteEnabled = NO;
        MTLStencilDescriptor *st = [MTLStencilDescriptor new];
        st.stencilCompareFunction = MTLCompareFunctionAlways;
        st.depthStencilPassOperation = MTLStencilOperationReplace;
        st.readMask = st.writeMask = 0xFF;
        sd.frontFaceStencil = st;
        sd.backFaceStencil = st;
        sStencilReplace = [dev.device newDepthStencilStateWithDescriptor:sd];
        MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
        d.depthCompareFunction = MTLCompareFunctionAlways;
        d.depthWriteEnabled = YES;
        sDepthAlways = [dev.device newDepthStencilStateWithDescriptor:d];
        sNoDepth = [dev.device newDepthStencilStateWithDescriptor:[MTLDepthStencilDescriptor new]];
        MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
        s.minFilter = s.magFilter = MTLSamplerMinMagFilterLinear;
        s.sAddressMode = s.tAddressMode = MTLSamplerAddressModeClampToEdge;
        sLinear = [dev.device newSamplerStateWithDescriptor:s];
    }
    return true;
}

// The pipeline for `kind` into `fmt` (colour, or depth for KDepth; `stencilFmt` is the attachment's stencil format).
// `colorMask` (integer clears): the MTLColorWriteMask to use instead of all / RGB.
// `samples` : the destination's sample count (a blit from a single-sampled image into a multisampled one).
id<MTLRenderPipelineState> pipeline(Kind kind, MTLPixelFormat fmt, MTLPixelFormat stencilFmt, bool writeAlpha, int colorMask = -1, int samples = 1) {
    const uint64_t key = (uint64_t)kind | (uint64_t)fmt << 4 | (uint64_t)stencilFmt << 20 | (uint64_t)writeAlpha << 36 | (uint64_t)(colorMask + 1) << 40 |
                         (uint64_t)samples << 52;
    auto it = sPipes.find(key);
    if (it != sPipes.end()) return it->second;
    id<MTLRenderPipelineState> ps = nil;
    VSM_POOL {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = sFn[5];
        d.fragmentFunction = sFn[kind];
        if (kind == KDepth) {
            d.depthAttachmentPixelFormat = fmt;
            d.stencilAttachmentPixelFormat = stencilFmt;
        } else if (kind == KStencil) {
            d.depthAttachmentPixelFormat = formatHasDepth(fmt) ? fmt : MTLPixelFormatInvalid;
            d.stencilAttachmentPixelFormat = fmt;
        } else {
            d.colorAttachments[0].pixelFormat = fmt;
            d.colorAttachments[0].writeMask = colorMask >= 0 ? (MTLColorWriteMask)colorMask
                                              : writeAlpha ? MTLColorWriteMaskAll : (MTLColorWriteMaskRed | MTLColorWriteMaskGreen | MTLColorWriteMaskBlue);
        }
        d.rasterSampleCount = (NSUInteger)(samples > 1 ? samples : 1);
        NSError *err = nil;
        ps = [dev.device newRenderPipelineStateWithDescriptor:d error:&err];
        if (!ps) VSM_ERR("M3: blit pipeline for format %d failed: %s", (int)fmt, err.localizedDescription.UTF8String);
    }
    sPipes[key] = ps;
    return ps;
}

// One image a copy reads or writes.
struct Surf {
    id<MTLTexture> tex = nil;
    uint32_t level = 0, slice = 0, plane = 0; // plane: the z of a 3D texture (slice is 0 then)
    MTLPixelFormat fmt = MTLPixelFormatInvalid;
    int w = 0, h = 0;
    bool alphaIsOne = false;
    Texture *obj = nullptr;
    Window *win = nullptr;
    GLenum internalFormat = 0;  // the GL format when known (format-match rules)
    bool is3D = false;
    int samples = 1;            // the storage's sample count
};

Surf fromImg(const Img &i) {
    Surf s;
    s.tex = i.tex; s.level = i.level; s.slice = i.slice; s.fmt = i.fmt; s.w = i.w; s.h = i.h; s.alphaIsOne = i.alphaIsOne;
    if (i.view) s.fmt = i.tex.pixelFormat; // blits copy sRGB images raw, GL_FRAMEBUFFER_SRGB or not (Apple, probe srgb.out)
    s.obj = i.obj; s.win = i.win;
    s.internalFormat = i.obj ? i.obj->internalFormat : 0;
    s.samples = i.samples;
    return s;
}

Surf fromTarget(const m2::AttachmentTarget &t, Texture *obj) {
    Surf s;
    s.tex = t.texture; s.level = t.level; s.slice = t.slice; s.fmt = t.format != MTLPixelFormatInvalid && !t.renderView ? t.format : t.texture.pixelFormat;
    s.w = t.width; s.h = t.height; s.alphaIsOne = t.alphaIsOne; s.obj = obj;
    s.internalFormat = obj ? obj->internalFormat : 0;
    s.samples = t.texture.sampleCount > 1 ? (int)t.texture.sampleCount : 1;
    return s;
}

// The colour image a read framebuffer reads (its read buffer). Empty: GL_NONE or nothing attached there.
Surf readColor(Framebuffer *fb) {
    Surf s;
    if (!fb || fb->readBuffer == GL_NONE) return s;
    if (fb->isDefault) {
        Window *w = windowOf(fb);
        if (!w || !w->color) return s;
        const bool front = fb->readBuffer == GL_FRONT || fb->readBuffer == GL_FRONT_LEFT;
        id<MTLTexture> t = front && w->front ? w->front : w->color;
        s.tex = t; s.fmt = t.pixelFormat; s.w = (int)t.width; s.h = (int)t.height; s.win = w;
        return s;
    }
    const GLenum rb = fb->readBuffer;
    if (rb < GL_COLOR_ATTACHMENT0 || rb >= GL_COLOR_ATTACHMENT0 + (GLenum)kMaxColorAttachments) return s;
    const Attachment &a = fb->color[rb - GL_COLOR_ATTACHMENT0];
    if (!a.texture) return s;
    m2::AttachmentTarget t = m2::attachmentTarget(a.texture.get(), a.level, a.layer);
    if (!t.texture) return s;
    s = fromTarget(t, a.texture.get());
    s.is3D = a.texture->target == GL_TEXTURE_3D;
    return s;
}


// Makes both images safe to use outside a render pass: no open pass, no pending clear owed on them.
void prepareImages(const Surf &a, const Surf &b) {
    endPass(EndReason::Other);
    flushPendingOn(a.tex, a.obj);
    if (b.tex != a.tex) flushPendingOn(b.tex, b.obj);
}

void noteWritten(const Surf &s) {
    if (s.obj) {
        s.obj->lastUseSerial = cmd::serial();
        s.obj->contentVersion++;
    } else if (s.win && s.tex == s.win->color) {
        s.win->colorContentVersion++;
    }
}
void noteRead(const Surf &s) {
    if (s.obj) s.obj->lastUseSerial = cmd::serial();
}

struct Rect { int x0, y0, x1, y1; }; // GL corners: x0 may be > x1 (a mirrored blit)

// a multisampled image resolved into a single-sampled scratch texture of the same format and size (Metal's
// resolve: the average of the samples for colour, sample 0 for depth and stencil), which the copy then reads. The
// scratch textures are kept per format and size; GPU order makes reusing one safe.
static Surf resolvedSurf(const Surf &ms, bool depth, bool stencil) {
    static std::unordered_map<uint64_t, id<MTLTexture>> sScratch;
    const uint64_t key = (uint64_t)ms.fmt | (uint64_t)ms.w << 16 | (uint64_t)ms.h << 40;
    __strong id<MTLTexture> &tmp = sScratch[key];
    VSM_POOL {
        if (!tmp) {
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:ms.fmt width:(NSUInteger)ms.w height:(NSUInteger)ms.h mipmapped:NO];
            td.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget | (formatHasStencil(ms.fmt) ? MTLTextureUsagePixelFormatView : 0);
            td.storageMode = MTLStorageModePrivate;
            tmp = [dev.device newTextureWithDescriptor:td];
            tmp.label = @"vsm multisample resolve";
        }
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        auto set = [&](MTLRenderPassAttachmentDescriptor *a) {
            a.texture = ms.tex; a.level = ms.level; a.slice = ms.slice;
            a.loadAction = MTLLoadActionLoad;
            a.storeAction = MTLStoreActionStoreAndMultisampleResolve;
            a.resolveTexture = tmp;
        };
        if (depth || stencil) {
            if (formatHasDepth(ms.fmt)) {
                set(rp.depthAttachment);
                rp.depthAttachment.depthResolveFilter = MTLMultisampleDepthResolveFilterSample0;
            }
            if (formatHasStencil(ms.fmt)) {
                set(rp.stencilAttachment);
                rp.stencilAttachment.stencilResolveFilter = MTLMultisampleStencilResolveFilterSample0;
            }
        }
        if (depth || stencil) {
            id<MTLRenderCommandEncoder> e = [cmd::current() renderCommandEncoderWithDescriptor:rp];
            e.label = @"vsm resolve";
            [e endEncoding];
        } else {
            id<MTLRenderPipelineState> ps = pipeline(KResolve, ms.fmt, MTLPixelFormatInvalid, true);
            rp.colorAttachments[0].texture = tmp;
            rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
            rp.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLTexture> src = ms.tex.textureType == MTLTextureType2DMultisample && ms.slice == 0 ? ms.tex
                                 : [ms.tex newTextureViewWithPixelFormat:ms.tex.pixelFormat textureType:MTLTextureType2DMultisample
                                                                  levels:NSMakeRange(0, 1) slices:NSMakeRange(ms.slice, 1)];
            id<MTLRenderCommandEncoder> e = [cmd::current() renderCommandEncoderWithDescriptor:rp];
            e.label = @"vsm resolve";
            if (ps) {
                [e setRenderPipelineState:ps];
                [e setDepthStencilState:sNoDepth];
                [e setFragmentTexture:src atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            }
            [e endEncoding];
        }
    }
    Surf r = ms;
    r.tex = tmp; r.level = 0; r.slice = 0; r.plane = 0; r.samples = 1; r.obj = nullptr; r.win = nullptr; r.is3D = false;
    return r;
}

// Copies src rectangle -> dst rectangle (GL corner pairs). depth: the depth aspect (src and dst are depth images);
// withStencil: the stencil aspect too (only through the plain copy). scissor: GL's scissor box applies (x, y, w, h).
// Returns false and sets the GL error when the copy cannot be done (nothing is written then).
// stencilAspect : copy the stencil aspect alone, through a fragment function that exports the stencil value
// (a plain blit-encoder copy only between two stencil-only images; Metal copies a depth-stencil texel whole).
bool copy(const Surf &src, Rect sr, const Surf &dst, Rect dr, bool linear, bool depth, bool withStencil, const int *scissor, const char *fn,
          bool stencilAspect = false) {
    if (!ensureLibrary()) { VSM_GL_ERROR(GL_OUT_OF_MEMORY, fn); return false; }
    if (src.samples > 1 && dst.samples == 1) { // resolve first (the caller checked GL's rules for it)
        if (sr.x0 == sr.x1 || sr.y0 == sr.y1) return true;
        prepareImages(src, dst);
        const Surf r = resolvedSurf(src, depth || withStencil, stencilAspect || withStencil);
        noteRead(src);
        return copy(r, sr, dst, dr, linear, depth, withStencil, scissor, fn, stencilAspect);
    }
    const int sw = sr.x1 - sr.x0, sh = sr.y1 - sr.y0, dw = dr.x1 - dr.x0, dh = dr.y1 - dr.y0;
    if (!sw || !sh || !dw || !dh) return true; // an empty rectangle: nothing to do (GL)
    // Destination pixels that will be written: the destination rectangle within the image (and the scissor box).
    int cx0 = std::max(0, std::min(dr.x0, dr.x1)), cy0 = std::max(0, std::min(dr.y0, dr.y1));
    int cx1 = std::min(dst.w, std::max(dr.x0, dr.x1)), cy1 = std::min(dst.h, std::max(dr.y0, dr.y1));
    if (scissor) {
        cx0 = std::max(cx0, scissor[0]); cy0 = std::max(cy0, scissor[1]);
        cx1 = std::min(cx1, scissor[0] + scissor[2]); cy1 = std::min(cy1, scissor[1] + scissor[3]);
    }
    if (cx0 >= cx1 || cy0 >= cy1) return true;
    const bool unscaled = sw == dw && sh == dh; // same size and same direction
    const bool sameFormat = src.fmt == dst.fmt;
    const bool scissorFree = !scissor || (cx0 == std::max(0, std::min(dr.x0, dr.x1)) && cy0 == std::max(0, std::min(dr.y0, dr.y1)) &&
                                          cx1 == std::min(dst.w, std::max(dr.x0, dr.x1)) && cy1 == std::min(dst.h, std::max(dr.y0, dr.y1)));
    const bool sameImage = src.tex == dst.tex && src.level == dst.level && src.slice == dst.slice && src.plane == dst.plane;
    const bool plain = unscaled && sameFormat && scissorFree && !sameImage && (!stencilAspect || src.fmt == MTLPixelFormatStencil8) &&
                       src.samples == dst.samples;
    if (!plain && src.samples > 1) {
        VSM_UNSUPPORTED(GL_INVALID_OPERATION, "%s: a multisampled source into a multisampled destination is copied only 1:1 in the same format, unscissored", fn);
        return false;
    }
    if (!plain && (depth || stencilAspect) && !(src.tex.usage & MTLTextureUsageShaderRead)) {
        VSM_UNSUPPORTED(GL_INVALID_OPERATION, "%s: this depth source (framebuffer 0's depth buffer) can only be copied 1:1 into the same format", fn);
        return false;
    }
    if (!plain && src.is3D) {
        VSM_UNSUPPORTED(GL_INVALID_OPERATION, "%s: a 3D texture layer as the source of a scaled or converting copy is not implemented", fn);
        return false;
    }
    if (!plain && sameImage) VSM_LOG_ONCE(LOG_WARN, "%s: source and destination overlap in one image (undefined in GL); copied through the GPU as one draw", fn);
    prepareImages(src, dst);
    id<MTLCommandBuffer> cb = cmd::current();
    if (plain) {
        // The source region of the written pixels (the same offset in both), clipped to the source image.
        int x0 = cx0, y0 = cy0, x1 = cx1, y1 = cy1;
        const int ox = sr.x0 - dr.x0, oy = sr.y0 - dr.y0; // src = dst + o
        x0 = std::max(x0, -ox); y0 = std::max(y0, -oy);
        x1 = std::min(x1, src.w - ox); y1 = std::min(y1, src.h - oy);
        if (x0 < x1 && y0 < y1) {
            VSM_POOL {
                id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
                [b copyFromTexture:src.tex sourceSlice:src.slice sourceLevel:src.level sourceOrigin:MTLOriginMake((NSUInteger)(x0 + ox), (NSUInteger)(y0 + oy), src.plane)
                        sourceSize:MTLSizeMake((NSUInteger)(x1 - x0), (NSUInteger)(y1 - y0), 1)
                         toTexture:dst.tex destinationSlice:dst.slice destinationLevel:dst.level
                 destinationOrigin:MTLOriginMake((NSUInteger)x0, (NSUInteger)y0, dst.plane)];
                [b endEncoding];
            }
        }
    } else {
        BlitParams p;
        const int sLo[2] = {std::min(sr.x0, sr.x1), std::min(sr.y0, sr.y1)}, sHi[2] = {std::max(sr.x0, sr.x1), std::max(sr.y0, sr.y1)};
        const bool mirror[2] = {(sw < 0) != (dw < 0), (sh < 0) != (dh < 0)};
        p.dstLow[0] = (float)std::min(dr.x0, dr.x1);
        p.dstLow[1] = (float)std::min(dr.y0, dr.y1);
        p.scale[0] = (float)std::abs(sw) / (float)std::abs(dw);
        p.scale[1] = (float)std::abs(sh) / (float)std::abs(dh);
        for (int a = 0; a < 2; a++) {
            p.dir[a] = mirror[a] ? -1.0f : 1.0f;
            p.base[a] = mirror[a] ? (float)(sHi[a] - 1) : (float)sLo[a];
            p.baseLinear[a] = mirror[a] ? (float)sHi[a] : (float)sLo[a];
        }
        p.invSize[0] = 1.0f / (float)src.w;
        p.invSize[1] = 1.0f / (float)src.h;
        p.maxTexel[0] = src.w - 1;
        p.maxTexel[1] = src.h - 1;
        const bool intDst = clampKind(dst.fmt) == ClampKind::Integer;
        const Kind kind = stencilAspect ? KStencil : depth ? KDepth : linear ? KLinear : intDst ? (formatIsSignedInteger(dst.fmt) ? KNearestInt : KNearestUint) : KNearest;
        const MTLPixelFormat stencilFmt = depth && formatHasStencil(dst.fmt) ? dst.fmt : MTLPixelFormatInvalid;
        id<MTLRenderPipelineState> ps = pipeline(kind, dst.fmt, stencilFmt, !dst.alphaIsOne, -1, dst.samples);
        if (!ps) { VSM_GL_ERROR(GL_INVALID_OPERATION, fn); return false; }
        VSM_POOL {
            const MTLPixelFormat viewFmt = stencilAspect && src.fmt == MTLPixelFormatDepth32Float_Stencil8 ? MTLPixelFormatX32_Stencil8 : src.fmt;
            id<MTLTexture> view = [src.tex newTextureViewWithPixelFormat:viewFmt textureType:MTLTextureType2D
                                                                   levels:NSMakeRange(src.level, 1) slices:NSMakeRange(src.slice, 1)];
            MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
            if (stencilAspect) {
                rp.stencilAttachment.texture = dst.tex;
                rp.stencilAttachment.level = dst.level;
                rp.stencilAttachment.slice = dst.slice;
                rp.stencilAttachment.loadAction = MTLLoadActionLoad;
                rp.stencilAttachment.storeAction = MTLStoreActionStore;
                if (formatHasDepth(dst.fmt)) {
                    rp.depthAttachment.texture = dst.tex;
                    rp.depthAttachment.level = dst.level;
                    rp.depthAttachment.slice = dst.slice;
                    rp.depthAttachment.loadAction = MTLLoadActionLoad;
                    rp.depthAttachment.storeAction = MTLStoreActionStore;
                }
            } else if (depth) {
                rp.depthAttachment.texture = dst.tex;
                rp.depthAttachment.level = dst.level;
                rp.depthAttachment.slice = dst.slice;
                rp.depthAttachment.loadAction = MTLLoadActionLoad;
                rp.depthAttachment.storeAction = MTLStoreActionStore;
                if (stencilFmt != MTLPixelFormatInvalid) {
                    rp.stencilAttachment.texture = dst.tex;
                    rp.stencilAttachment.level = dst.level;
                    rp.stencilAttachment.slice = dst.slice;
                    rp.stencilAttachment.loadAction = MTLLoadActionLoad;
                    rp.stencilAttachment.storeAction = MTLStoreActionStore;
                }
            } else {
                rp.colorAttachments[0].texture = dst.tex;
                rp.colorAttachments[0].level = dst.level;
                rp.colorAttachments[0].slice = dst.slice;
                rp.colorAttachments[0].depthPlane = dst.plane;
                rp.colorAttachments[0].loadAction = MTLLoadActionLoad;
                rp.colorAttachments[0].storeAction = MTLStoreActionStore;
            }
            id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:rp];
            e.label = @"vsm blit";
            [e setRenderPipelineState:ps];
            [e setDepthStencilState:stencilAspect ? sStencilReplace : depth ? sDepthAlways : sNoDepth];
            [e setViewport:MTLViewport{0, 0, (double)dst.w, (double)dst.h, 0, 1}];
            [e setScissorRect:MTLScissorRect{(NSUInteger)cx0, (NSUInteger)cy0, (NSUInteger)(cx1 - cx0), (NSUInteger)(cy1 - cy0)}];
            [e setFragmentTexture:view atIndex:0];
            if (linear) [e setFragmentSamplerState:sLinear atIndex:0];
            [e setFragmentBytes:&p length:sizeof p atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e endEncoding];
        }
    }
    noteRead(src);
    noteWritten(dst);
    // A combined depth-stencil copy that could not be one blit-encoder copy: the stencil aspect follows .
    if (withStencil && !plain && depth) return copy(src, sr, dst, dr, false, false, false, scissor, fn, true);
    return true;
}

const int *scissorBox(int box[4]) {
    if (!g.scissorTest) return nullptr;
    box[0] = g.scissor[0]; box[1] = g.scissor[1]; box[2] = std::max(0, g.scissor[2]); box[3] = std::max(0, g.scissor[3]);
    return box;
}

bool depthFormatsMatch(const Surf &a, const Surf &b) {
    if (a.fmt != b.fmt) return false;
    // GL compares the internal formats (Apple: DEPTH_COMPONENT24 into DEPTH_COMPONENT32F is GL_INVALID_OPERATION,
    // although both are Depth32Float here). Framebuffer 0's depth buffer has no GL format: Metal's decides.
    if (a.internalFormat && b.internalFormat && a.internalFormat != b.internalFormat) return false;
    return true;
}

} // namespace

// glClearBufferiv / uiv (GL_COLOR, drawbuffer): the value, saturated to the image's integer type as Apple's GL does
// (probe intfmt.out: 40000 into RGBA16I reads 32767), drawn into the draw buffer's image with GL's scissor and that
// buffer's colour mask. A float or normalised image, or one of the other signedness: undefined in GL, nothing done.
void clearIntegerColor(GLint drawbuffer, const GLint *value, bool isSigned, const char *fn) {
    Framebuffer *fb = drawFramebuffer();
    if (!fb) return;
    Resolved r;
    resolve(fb, &r);
    if (r.status != GL_FRAMEBUFFER_COMPLETE) return VSM_GL_ERROR(GL_INVALID_FRAMEBUFFER_OPERATION, "glClearBuffer: the draw framebuffer is not complete");
    if (drawbuffer >= r.colorCount || !r.color[drawbuffer].tex) return; // GL_NONE or nothing attached: nothing to do
    if (g.rasterizerDiscard) return;
    const Img &img = r.color[drawbuffer];
    if (clampKind(img.fmt) != ClampKind::Integer || formatIsSignedInteger(img.fmt) != isSigned) {
        VSM_LOG_ONCE(LOG_WARN, "%s(GL_COLOR, %d): the buffer is not a %s integer buffer (undefined in GL); nothing cleared. Logged once", fn, drawbuffer,
                     isSigned ? "signed" : "unsigned");
        return;
    }
    const bool *cm = g.colorMask[drawbuffer];
    int mask = (cm[0] ? MTLColorWriteMaskRed : 0) | (cm[1] ? MTLColorWriteMaskGreen : 0) | (cm[2] ? MTLColorWriteMaskBlue : 0) | (cm[3] ? MTLColorWriteMaskAlpha : 0);
    if (img.alphaIsOne) mask &= ~MTLColorWriteMaskAlpha;
    if (!mask) return;
    int box[4];
    const int *sc = scissorBox(box);
    int x0 = 0, y0 = 0, x1 = img.w, y1 = img.h;
    if (sc) { x0 = std::max(x0, sc[0]); y0 = std::max(y0, sc[1]); x1 = std::min(x1, sc[0] + sc[2]); y1 = std::min(y1, sc[1] + sc[3]); }
    if (x0 >= x1 || y0 >= y1) return;
    if (!ensureLibrary()) return;
    // Saturate to the component type (Metal's integer render target conversion is not relied on).
    int bits = 32;
    switch (img.fmt) {
    case MTLPixelFormatR8Uint: case MTLPixelFormatRG8Uint: case MTLPixelFormatRGBA8Uint: case MTLPixelFormatR8Sint: case MTLPixelFormatRG8Sint:
    case MTLPixelFormatRGBA8Sint: bits = 8; break;
    case MTLPixelFormatR16Uint: case MTLPixelFormatRG16Uint: case MTLPixelFormatRGBA16Uint: case MTLPixelFormatR16Sint: case MTLPixelFormatRG16Sint:
    case MTLPixelFormatRGBA16Sint: bits = 16; break;
    default: break;
    }
    int32_t v[4];
    for (int i = 0; i < 4; i++) {
        if (isSigned) {
            const int64_t lo = -(1ll << (bits - 1)), hi = (1ll << (bits - 1)) - 1, x = value[i];
            v[i] = (int32_t)(x < lo ? lo : x > hi ? hi : x);
        } else {
            const uint64_t hi = img.fmt == MTLPixelFormatRGB10A2Uint ? (i == 3 ? 3 : 1023) : bits == 32 ? 0xFFFFFFFFull : (1ull << bits) - 1,
                           x = (uint32_t)value[i];
            v[i] = (int32_t)(uint32_t)(x > hi ? hi : x);
        }
    }
    id<MTLRenderPipelineState> ps = pipeline(isSigned ? KClearInt : KClearUint, img.fmt, MTLPixelFormatInvalid, true, mask);
    if (!ps) return;
    Surf dst = fromImg(img);
    prepareImages(dst, dst);
    id<MTLCommandBuffer> cb = cmd::current();
    VSM_POOL {
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture = img.tex;
        rp.colorAttachments[0].level = img.level;
        rp.colorAttachments[0].slice = img.slice;
        rp.colorAttachments[0].loadAction = MTLLoadActionLoad;
        rp.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:rp];
        e.label = @"vsm integer clear";
        [e setRenderPipelineState:ps];
        [e setDepthStencilState:sNoDepth];
        [e setViewport:MTLViewport{0, 0, (double)img.w, (double)img.h, 0, 1}];
        [e setScissorRect:MTLScissorRect{(NSUInteger)x0, (NSUInteger)y0, (NSUInteger)(x1 - x0), (NSUInteger)(y1 - y0)}];
        [e setFragmentBytes:v length:sizeof v atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
    }
    noteWritten(dst);
}

}} // namespace vsm::m3

namespace vsm { namespace gl {
using namespace m3;

// GL's "same format" for a resolve: framebuffer 0's BGRA8 storage is GL's RGBA8.
static bool sameResolveFormat(MTLPixelFormat a, MTLPixelFormat b) {
    auto canon = [](MTLPixelFormat f) { return f == MTLPixelFormatBGRA8Unorm ? MTLPixelFormatRGBA8Unorm : f; };
    return canon(a) == canon(b);
}

void BlitFramebuffer(GLint srcX0, GLint srcY0, GLint srcX1, GLint srcY1, GLint dstX0, GLint dstY0, GLint dstX1, GLint dstY1, GLbitfield mask, GLenum filter) {
    if (mask & ~(GLbitfield)(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT))
        return VSM_GL_ERROR(GL_INVALID_VALUE, "glBlitFramebuffer: unknown mask bits");
    if (filter != GL_NEAREST && filter != GL_LINEAR) return VSM_GL_ERROR(GL_INVALID_ENUM, "glBlitFramebuffer: filter must be GL_NEAREST or GL_LINEAR");
    if ((mask & (GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT)) && filter == GL_LINEAR)
        return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBlitFramebuffer: depth and stencil blits must use GL_NEAREST");
    Framebuffer *rf = readFramebuffer(), *df = drawFramebuffer();
    Resolved rr, dr;
    resolve(rf, &rr);
    resolve(df, &dr);
    if (rr.status != GL_FRAMEBUFFER_COMPLETE || dr.status != GL_FRAMEBUFFER_COMPLETE)
        return VSM_GL_ERROR(GL_INVALID_FRAMEBUFFER_OPERATION, "glBlitFramebuffer: the read or draw framebuffer is not complete");
    if (!mask) return;
    const Rect sr{srcX0, srcY0, srcX1, srcY1}, dstR{dstX0, dstY0, dstX1, dstY1};
    // Validate everything before writing anything (an error means nothing was copied).
    Surf color = (mask & GL_COLOR_BUFFER_BIT) ? readColor(rf) : Surf();
    Surf sd, ss, dd, ds;
    if (mask & GL_DEPTH_BUFFER_BIT) {
        if (rr.depth.tex && dr.depth.tex) {
            sd = fromImg(rr.depth);
            dd = fromImg(dr.depth);
            if (!depthFormatsMatch(sd, dd)) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBlitFramebuffer: depth formats differ");
        }
    }
    if (mask & GL_STENCIL_BUFFER_BIT) {
        if (rr.stencil.tex && dr.stencil.tex) {
            ss = fromImg(rr.stencil);
            ds = fromImg(dr.stencil);
            if (ss.fmt != ds.fmt) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBlitFramebuffer: stencil formats differ");
        }
    }
    if (color.tex) {
        const bool srcInt = clampKind(color.fmt) == ClampKind::Integer;
        for (int i = 0; i < dr.colorCount; i++) {
            if (!dr.color[i].tex) continue;
            const bool dstInt = clampKind(dr.color[i].fmt) == ClampKind::Integer;
            if (srcInt != dstInt) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBlitFramebuffer: integer and non-integer colour buffers");
            if (srcInt && filter == GL_LINEAR) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBlitFramebuffer: GL_LINEAR with integer colour buffers");
            if (srcInt && formatIsSignedInteger(color.fmt) != formatIsSignedInteger(dr.color[i].fmt))
                return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBlitFramebuffer: signed and unsigned integer colour buffers");
        }
    }
    // ANY2, multisampling (GL 4.1 section 18.3.1; Apple, probe msaa.out): a multisampled read framebuffer needs the
    // same source and destination rectangles, and for colour the same format; both multisampled need the same count.
    if (rr.samples > 1 || dr.samples > 1) {
        const bool usesRead = color.tex || sd.tex || ss.tex;
        if (usesRead && rr.samples > 1 && dr.samples > 1 && rr.samples != dr.samples)
            return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBlitFramebuffer: read and draw framebuffers have different sample counts");
        if (usesRead && rr.samples > 1) {
            if (srcX0 != dstX0 || srcY0 != dstY0 || srcX1 != dstX1 || srcY1 != dstY1)
                return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBlitFramebuffer: a multisampled read framebuffer needs identical rectangles");
            if (color.tex)
                for (int i = 0; i < dr.colorCount; i++)
                    if (dr.color[i].tex && !sameResolveFormat(fromImg(dr.color[i]).fmt, color.fmt))
                        return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBlitFramebuffer: a multisample resolve needs the same colour format");
        }
    }
    // Stencil goes with depth when both are one image (Metal copies a depth-stencil texel whole).
    const bool combined = sd.tex && ss.tex && sd.tex == ss.tex && dd.tex == ds.tex;

    int box[4];
    const int *sc = scissorBox(box);
    if (color.tex) {
        for (int i = 0; i < dr.colorCount; i++) {
            if (!dr.color[i].tex) continue;
            Surf d = fromImg(dr.color[i]);
            if (!copy(color, sr, d, dstR, filter == GL_LINEAR, false, false, sc, "glBlitFramebuffer")) return;
        }
    }
    if (sd.tex) copy(sd, sr, dd, dstR, false, true, combined, sc, "glBlitFramebuffer");
    if (ss.tex && !combined) copy(ss, sr, ds, dstR, false, false, false, sc, "glBlitFramebuffer", true); // ANY2: stencil alone
}

// ---- glCopyTexSubImage* / glCopyTexImage2D: a framebuffer region into a texture image -----------------------------------

static void copyToTexture(GLenum target, GLint level, GLint xoffset, GLint yoffset, GLint zoffset, GLint x, GLint y, GLsizei width, GLsizei height,
                          bool threeD, const char *fn) {
    Texture *t = boundTexture(threeD ? target : (target >= GL_TEXTURE_CUBE_MAP_POSITIVE_X && target <= GL_TEXTURE_CUBE_MAP_NEGATIVE_Z ? GL_TEXTURE_CUBE_MAP : target), true);
    if (!t) {
        if (g.error == GL_NO_ERROR) VSM_GL_ERROR(GL_INVALID_OPERATION, "glCopyTexSubImage*: no texture bound");
        return;
    }
    if (level < 0 || level >= 16) return VSM_GL_ERROR(GL_INVALID_VALUE, "glCopyTexSubImage*: level out of range");
    if (width < 0 || height < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glCopyTexSubImage*: negative size");
    const bool cube = t->target == GL_TEXTURE_CUBE_MAP;
    const bool is3D = t->target == GL_TEXTURE_3D;
    const int layer = threeD ? zoffset : cube ? (int)(target - GL_TEXTURE_CUBE_MAP_POSITIVE_X) : 0;
    if (!t->mtl || level >= t->levels) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glCopyTexSubImage*: the level has no image");
    const int lw = std::max(1, t->width >> level), lh = std::max(1, t->height >> level);
    const int ld = is3D ? std::max(1, t->depth >> level) : (t->target == GL_TEXTURE_2D_ARRAY ? t->depth : 1);
    if (xoffset < 0 || yoffset < 0 || xoffset + width > lw || yoffset + height > lh || (threeD && (zoffset < 0 || zoffset >= ld)))
        return VSM_GL_ERROR(GL_INVALID_VALUE, "glCopyTexSubImage*: region outside the texture image");
    Framebuffer *rf = readFramebuffer();
    Resolved rr;
    resolve(rf, &rr);
    if (rr.status != GL_FRAMEBUFFER_COMPLETE) return VSM_GL_ERROR(GL_INVALID_FRAMEBUFFER_OPERATION, "glCopyTexSubImage*: the read framebuffer is not complete");
    if (rr.samples > 1) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glCopyTexSubImage*: the read framebuffer is multisampled (ANY2; GL 4.1 section 8.6)");
    if (t->mtl.sampleCount > 1) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glCopyTexSubImage*: a multisample texture");
    m2::AttachmentTarget at = m2::attachmentTarget(t, level, is3D ? 0 : layer);
    if (!at.texture) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glCopyTexSubImage*: the level has no image");
    Surf dst = fromTarget(at, t);
    if (is3D) { dst.slice = 0; dst.plane = (uint32_t)zoffset; }
    Surf src;
    const bool depth = t->isDepth;
    if (depth) {
        if (!rr.depth.tex) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glCopyTexSubImage*: a depth texture needs a read framebuffer with depth");
        src = fromImg(rr.depth);
    } else {
        src = readColor(rf);
        if (!src.tex) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glCopyTexSubImage*: the read buffer is GL_NONE or has no image");
        if (clampKind(src.fmt) == ClampKind::Integer || clampKind(dst.fmt) == ClampKind::Integer)
            return VSM_GL_ERROR(GL_INVALID_OPERATION, "glCopyTexSubImage*: integer formats");
    }
    if (!width || !height) return;
    // Copies are not affected by the scissor test (GL 4.1 section 8.6).
    copy(src, Rect{x, y, x + width, y + height}, dst, Rect{xoffset, yoffset, xoffset + width, yoffset + height}, false, depth, false, nullptr, "glCopyTexSubImage*");
}

void CopyTexSubImage2D(GLenum target, GLint level, GLint xoffset, GLint yoffset, GLint x, GLint y, GLsizei width, GLsizei height) {
    if (target != GL_TEXTURE_2D && !(target >= GL_TEXTURE_CUBE_MAP_POSITIVE_X && target <= GL_TEXTURE_CUBE_MAP_NEGATIVE_Z))
        return VSM_GL_ERROR(GL_INVALID_ENUM, "glCopyTexSubImage2D: target");
    copyToTexture(target, level, xoffset, yoffset, 0, x, y, width, height, false, "glCopyTexSubImage2D");
}

void CopyTexSubImage3D(GLenum target, GLint level, GLint xoffset, GLint yoffset, GLint zoffset, GLint x, GLint y, GLsizei width, GLsizei height) {
    if (target != GL_TEXTURE_3D && target != GL_TEXTURE_2D_ARRAY) return VSM_GL_ERROR(GL_INVALID_ENUM, "glCopyTexSubImage3D: target");
    copyToTexture(target, level, xoffset, yoffset, zoffset, x, y, width, height, true, "glCopyTexSubImage3D");
}

void CopyTexImage2D(GLenum target, GLint level, GLenum internalformat, GLint x, GLint y, GLsizei width, GLsizei height, GLint border) {
    if (target != GL_TEXTURE_2D && !(target >= GL_TEXTURE_CUBE_MAP_POSITIVE_X && target <= GL_TEXTURE_CUBE_MAP_NEGATIVE_Z))
        return VSM_GL_ERROR(GL_INVALID_ENUM, "glCopyTexImage2D: target");
    if (border != 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glCopyTexImage2D: border must be 0");
    Framebuffer *rf = readFramebuffer();
    Resolved rr;
    resolve(rf, &rr);
    if (rr.status != GL_FRAMEBUFFER_COMPLETE) return VSM_GL_ERROR(GL_INVALID_FRAMEBUFFER_OPERATION, "glCopyTexImage2D: the read framebuffer is not complete");
    const bool depth = internalformat == GL_DEPTH_COMPONENT || internalformat == GL_DEPTH_COMPONENT16 || internalformat == GL_DEPTH_COMPONENT24 ||
                       internalformat == GL_DEPTH_COMPONENT32 || internalformat == GL_DEPTH_COMPONENT32F;
    if (depth && !rr.depth.tex) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glCopyTexImage2D: a depth format needs a read framebuffer with depth");
    if (internalformat == GL_DEPTH_STENCIL || internalformat == GL_DEPTH24_STENCIL8 || internalformat == GL_DEPTH32F_STENCIL8) {
        VSM_UNSUPPORTED(GL_INVALID_OPERATION, "glCopyTexImage2D: depth-stencil formats are not implemented by vsmetal");
        return;
    }
    // Specify the image (as glTexImage2D with no data), then copy into it.
    const GLenum err0 = g.error;
    g.error = GL_NO_ERROR;
    TexImage2D(target, level, (GLint)internalformat, width, height, 0, depth ? GL_DEPTH_COMPONENT : GL_RGBA, depth ? GL_FLOAT : GL_UNSIGNED_BYTE, nullptr);
    const GLenum err = g.error;
    g.error = err0 != GL_NO_ERROR ? err0 : err;
    if (err != GL_NO_ERROR) return;
    copyToTexture(target, level, 0, 0, 0, x, y, width, height, false, "glCopyTexImage2D");
}

// ---- glClearBufferiv / uiv / fi ----------------------------------------------------------------------------------------
// glClearBufferfi is glClearBufferfv for depth plus a stencil clear. The integer colour forms  draw the value
// into the integer image of that draw buffer (m3::clearIntegerColor); into a float or normalised buffer they are
// undefined in GL and do nothing here (logged once). The stencil form of glClearBufferiv goes through glClear.

void ClearBufferiv(GLenum buffer, GLint drawbuffer, const GLint *value) {
    if (buffer == GL_STENCIL) {
        if (drawbuffer != 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glClearBufferiv: drawbuffer must be 0 for GL_STENCIL");
        const GLint saved = g.clearStencil;
        g.clearStencil = value[0] & 0xFF;
        // glClear with only the stencil bit: the same scissor and stencil write mask rules as glClearBuffer.
        Clear(GL_STENCIL_BUFFER_BIT);
        g.clearStencil = saved;
        return;
    }
    if (buffer == GL_COLOR) {
        if (drawbuffer < 0 || drawbuffer >= kMaxColorAttachments) return VSM_GL_ERROR(GL_INVALID_VALUE, "glClearBufferiv: drawbuffer out of range");
        m3::clearIntegerColor(drawbuffer, value, true, "glClearBufferiv");
        return;
    }
    VSM_GL_ERROR(GL_INVALID_ENUM, "glClearBufferiv: buffer must be GL_COLOR or GL_STENCIL");
}

void ClearBufferuiv(GLenum buffer, GLint drawbuffer, const GLuint *value) {
    (void)value;
    if (buffer != GL_COLOR) return VSM_GL_ERROR(GL_INVALID_ENUM, "glClearBufferuiv: buffer must be GL_COLOR");
    if (drawbuffer < 0 || drawbuffer >= kMaxColorAttachments) return VSM_GL_ERROR(GL_INVALID_VALUE, "glClearBufferuiv: drawbuffer out of range");
    m3::clearIntegerColor(drawbuffer, (const GLint *)value, false, "glClearBufferuiv");
}

void ClearBufferfi(GLenum buffer, GLint drawbuffer, GLfloat depth, GLint stencil) {
    if (buffer != GL_DEPTH_STENCIL) return VSM_GL_ERROR(GL_INVALID_ENUM, "glClearBufferfi: buffer must be GL_DEPTH_STENCIL");
    if (drawbuffer != 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glClearBufferfi: drawbuffer must be 0");
    const float savedDepth = g.clearDepth;
    const GLint savedStencil = g.clearStencil;
    g.clearDepth = depth < 0 ? 0 : depth > 1 ? 1 : depth;
    g.clearStencil = stencil & 0xFF;
    Clear(GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT);
    g.clearDepth = savedDepth;
    g.clearStencil = savedStencil;
}

}} // namespace vsm::gl
