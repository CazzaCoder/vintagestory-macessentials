// M3: glClear and glClearBufferfv. A clear of a whole image waits as a pending clear and becomes the next pass's
// load action; a clear GL limits (scissor, colour/depth/stencil masks, an image larger than the render area) or a
// clear into a pass that is already open is drawn at once with a fullscreen triangle through M3's own pipeline.
#include <cstring>
#include <unordered_map>

#include "m3_framebuffers/m3_internal.h"
#include "m3_framebuffers/passlog.h"
#include "vsm_entrypoints.h"

namespace vsm { namespace m3 {

// ---- the clear-draw pipeline -----------------------------------------------------------------------------------------

static const char *kClearSource = R"MSL(
#include <metal_stdlib>
using namespace metal;
constant bool has0 [[function_constant(0)]];
constant bool has1 [[function_constant(1)]];
constant bool has2 [[function_constant(2)]];
constant bool has3 [[function_constant(3)]];
constant bool has4 [[function_constant(4)]];
constant bool has5 [[function_constant(5)]];
constant bool has6 [[function_constant(6)]];
constant bool has7 [[function_constant(7)]];
constant bool writesDepth [[function_constant(8)]];
struct V { float4 p [[position]]; };
vertex V vsm_clear_vs(uint vid [[vertex_id]]) {
    V o;
    float2 q = float2((vid << 1) & 2, vid & 2);
    o.p = float4(q * 2.0 - 1.0, 0.0, 1.0);
    return o;
}
struct Params { float4 color[8]; float depth; };
struct F {
    float4 c0 [[color(0), function_constant(has0)]];
    float4 c1 [[color(1), function_constant(has1)]];
    float4 c2 [[color(2), function_constant(has2)]];
    float4 c3 [[color(3), function_constant(has3)]];
    float4 c4 [[color(4), function_constant(has4)]];
    float4 c5 [[color(5), function_constant(has5)]];
    float4 c6 [[color(6), function_constant(has6)]];
    float4 c7 [[color(7), function_constant(has7)]];
    float d [[depth(any), function_constant(writesDepth)]];
};
fragment F vsm_clear_fs(constant Params &p [[buffer(0)]]) {
    F o;
    if (has0) o.c0 = p.color[0];
    if (has1) o.c1 = p.color[1];
    if (has2) o.c2 = p.color[2];
    if (has3) o.c3 = p.color[3];
    if (has4) o.c4 = p.color[4];
    if (has5) o.c5 = p.color[5];
    if (has6) o.c6 = p.color[6];
    if (has7) o.c7 = p.color[7];
    if (writesDepth) o.d = p.depth;
    return o;
}
)MSL";

struct Params { float color[8][4]; float depth; float pad[3]; };

static id<MTLLibrary> sLib = nil;
static id<MTLFunction> sVertex = nil;
static std::unordered_map<uint32_t, id<MTLFunction>> sFragments;          // key: output bits | writesDepth << 8
static std::unordered_map<uint64_t, id<MTLRenderPipelineState>> sPipelines; // key: layout id, colour masks, depth
static std::unordered_map<uint32_t, id<MTLDepthStencilState>> sDepthStencil; // key: depth write, stencil mask

void resetClearCaches() {
    // Pipelines depend only on the device and on pass layout ids (process lifetime): keep them.
}

static id<MTLFunction> fragmentFor(uint32_t key) {
    auto it = sFragments.find(key);
    if (it != sFragments.end()) return it->second;
    MTLFunctionConstantValues *cv = [MTLFunctionConstantValues new];
    for (int i = 0; i < 9; i++) {
        bool v = (key >> i) & 1;
        [cv setConstantValue:&v type:MTLDataTypeBool atIndex:(NSUInteger)i];
    }
    NSError *err = nil;
    id<MTLFunction> f = [sLib newFunctionWithName:@"vsm_clear_fs" constantValues:cv error:&err];
    if (!f) VSM_ERR("M3: clear fragment function: %s", err.localizedDescription.UTF8String);
    sFragments[key] = f;
    return f;
}

static id<MTLRenderPipelineState> pipelineFor(const PassLayout &l, const ClearDraw &c) {
    uint32_t masks = 0, outputs = 0;
    for (int i = 0; i < kMaxColorAttachments; i++) {
        if (!c.colorMask[i] || l.color[i] == MTLPixelFormatInvalid) continue;
        masks |= (uint32_t)c.colorMask[i] << (4 * i);
        outputs |= 1u << i;
    }
    bool depth = c.depth && l.depth != MTLPixelFormatInvalid;
    uint64_t key = (uint64_t)l.id << 33 | (uint64_t)depth << 32 | masks;
    auto it = sPipelines.find(key);
    if (it != sPipelines.end()) return it->second;
    id<MTLRenderPipelineState> ps = nil;
    VSM_POOL {
        if (!sLib) {
            NSError *err = nil;
            MTLCompileOptions *o = [MTLCompileOptions new];
            sLib = [dev.device newLibraryWithSource:@(kClearSource) options:o error:&err];
            if (!sLib) {
                VSM_ERR("M3: clear shader library: %s", err.localizedDescription.UTF8String);
                return nil;
            }
            sVertex = [sLib newFunctionWithName:@"vsm_clear_vs"];
        }
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.label = @"vsm clear";
        d.vertexFunction = sVertex;
        d.fragmentFunction = fragmentFor(outputs | (depth ? 1u << 8 : 0u));
        for (int i = 0; i < kMaxColorAttachments; i++) {
            d.colorAttachments[i].pixelFormat = l.color[i];
            uint8_t m = (outputs >> i) & 1 ? c.colorMask[i] : 0;
            MTLColorWriteMask wm = MTLColorWriteMaskNone;
            if (m & 1) wm |= MTLColorWriteMaskRed;
            if (m & 2) wm |= MTLColorWriteMaskGreen;
            if (m & 4) wm |= MTLColorWriteMaskBlue;
            if (m & 8) wm |= MTLColorWriteMaskAlpha;
            d.colorAttachments[i].writeMask = wm;
            d.colorAttachments[i].blendingEnabled = NO;
        }
        d.depthAttachmentPixelFormat = l.depth;
        d.stencilAttachmentPixelFormat = l.stencil;
        d.rasterSampleCount = l.sampleCount ? l.sampleCount : 1; // multisampled passes
        NSError *err = nil;
        ps = [dev.device newRenderPipelineStateWithDescriptor:d error:&err];
        if (!ps) VSM_ERR("M3: clear pipeline: %s", err.localizedDescription.UTF8String);
        stats.pipelineStatesCreated++;
    }
    sPipelines[key] = ps;
    return ps;
}

static id<MTLDepthStencilState> depthStencilFor(bool depthWrite, uint8_t stencilMask) {
    uint32_t key = (uint32_t)depthWrite | (uint32_t)stencilMask << 1;
    auto it = sDepthStencil.find(key);
    if (it != sDepthStencil.end()) return it->second;
    id<MTLDepthStencilState> s = nil;
    VSM_POOL {
        MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
        d.depthCompareFunction = MTLCompareFunctionAlways;
        d.depthWriteEnabled = depthWrite;
        if (stencilMask) {
            MTLStencilDescriptor *st = [MTLStencilDescriptor new];
            st.stencilCompareFunction = MTLCompareFunctionAlways;
            st.stencilFailureOperation = MTLStencilOperationReplace;
            st.depthFailureOperation = MTLStencilOperationReplace;
            st.depthStencilPassOperation = MTLStencilOperationReplace;
            st.readMask = 0xFF;
            st.writeMask = stencilMask;
            d.frontFaceStencil = st;
            d.backFaceStencil = st;
        }
        s = [dev.device newDepthStencilStateWithDescriptor:d];
    }
    sDepthStencil[key] = s;
    return s;
}

static bool anyQueryActive() {
    for (GLuint q : g.activeQuery)
        if (q) return true;
    return false;
}

void encodeClearDraw(const ClearDraw &c) {
    id<MTLRenderCommandEncoder> enc = gPass.enc;
    VSM_ASSERT(enc != nil);
    if (!enc || c.sw <= 0 || c.sh <= 0) return;
    const PassLayout &l = gPass.layout;
    id<MTLRenderPipelineState> ps = pipelineFor(l, c);
    if (!ps) return;
    bool depth = c.depth && l.depth != MTLPixelFormatInvalid;
    uint8_t stencilMask = l.stencil != MTLPixelFormatInvalid ? c.stencilMask : 0;
    Params p;
    memset(&p, 0, sizeof(p));
    memcpy(p.color, c.color, sizeof(p.color));
    p.depth = c.depthValue;
    [enc setRenderPipelineState:ps];
    [enc setDepthStencilState:depthStencilFor(depth, stencilMask)];
    [enc setStencilReferenceValue:c.stencilValue];
    [enc setCullMode:MTLCullModeNone];
    [enc setTriangleFillMode:MTLTriangleFillModeFill];
    [enc setDepthBias:0 slopeScale:0 clamp:0];
    [enc setDepthClipMode:MTLDepthClipModeClip];
    MTLViewport vp = {0, 0, (double)gPass.res.w, (double)gPass.res.h, 0, 1};
    [enc setViewport:vp];
    MTLScissorRect sr = {(NSUInteger)c.sx, (NSUInteger)c.sy, (NSUInteger)c.sw, (NSUInteger)c.sh};
    [enc setScissorRect:sr];
    [enc setFragmentBytes:&p length:sizeof(p) atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    gCounters.clearDraws++;
    stats.draws++;
    // The encoder's state is no longer what M5/M6 set: make them set everything again, and make per-encoder caches
    // (keyed on passSerial) start over.
    g.dirty |= DIRTY_ENCODER_ALL;
    gPassSerial++;
}

// ---- recording a clear -----------------------------------------------------------------------------------------------

struct ClearRequest {
    uint8_t colorBuffers = 0;                     // bit i: clear draw buffer i
    float color[kMaxColorAttachments][4] = {};
    bool depth = false, stencil = false;
    float depthValue = 1;
    uint32_t stencilValue = 0;
};

static void clampColor(MTLPixelFormat f, const float in[4], float out[4]) {
    ClampKind k = clampKind(f);
    for (int j = 0; j < 4; j++) {
        float v = in[j];
        if (k == ClampKind::Unorm) v = v < 0 ? 0 : v > 1 ? 1 : v;
        else if (k == ClampKind::Snorm) v = v < -1 ? -1 : v > 1 ? 1 : v;
        out[j] = v;
    }
}

static void doClear(const ClearRequest &rq) {
    if (g.rasterizerDiscard) return; // GL: clears are discarded too
    Framebuffer *fb = drawFramebuffer();
    if (!fb) return;
    bool open = openPassMatches(fb);
    if (open && gPass.attachMask != fullMask(gPass.res)) {
        // The open pass attaches only what its draws needed. If this clear touches an image it did not attach, end
        // it (the clear is then recorded for whole images, or drawn into a pass with every image), and let the same
        // pass of the next frame attach that image from the start.
        uint32_t touched = 0;
        for (int i = 0; i < gPass.res.colorCount; i++)
            if (((rq.colorBuffers >> i) & 1) && gPass.res.color[i].tex) touched |= 1u << i;
        if (rq.depth && gPass.res.depth.tex) touched |= kAttDepth | (gPass.res.stencil.tex == gPass.res.depth.tex && gPass.res.stencil.tex ? kAttStencil : 0);
        if (rq.stencil && gPass.res.stencil.tex) touched |= kAttStencil | (gPass.res.stencil.tex == gPass.res.depth.tex && gPass.res.depth.tex ? kAttDepth : 0);
        noteClearOfOpenPass(touched);
        if (touched & ~gPass.attachMask) {
            endPass(EndReason::Other);
            open = false;
        }
    }
    Resolved local;
    const Resolved *r = &gPass.res;
    if (!open) {
        resolve(fb, &local);
        r = &local;
    }
    if (r->status != GL_FRAMEBUFFER_COMPLETE) return VSM_GL_ERROR(GL_INVALID_FRAMEBUFFER_OPERATION, "clear: the draw framebuffer is not complete");
    const int W = r->w, H = r->h;
    if (W <= 0 || H <= 0) return;
    int sx = 0, sy = 0, sw = W, sh = H;
    if (g.scissorTest) {
        int x0 = g.scissor[0], y0 = g.scissor[1];
        int64_t x1 = (int64_t)x0 + g.scissor[2], y1 = (int64_t)y0 + g.scissor[3];
        if (x0 < 0) x0 = 0;
        if (y0 < 0) y0 = 0;
        if (x1 > W) x1 = W;
        if (y1 > H) y1 = H;
        if (x1 <= x0 || y1 <= y0) return; // nothing inside the scissor box
        sx = x0; sy = y0; sw = (int)(x1 - x0); sh = (int)(y1 - y0);
    }
    const bool wholeArea = sx == 0 && sy == 0 && sw == W && sh == H;

    // What each image needs: a whole-image clear (pending), a clear draw, or nothing.
    ClearDraw draw;
    draw.sx = sx; draw.sy = sy; draw.sw = sw; draw.sh = sh;
    bool needDraw = false;
    struct Whole { const Img *img; Aspect aspect; double color[4]; double depth; uint32_t stencil; } whole[kMaxColorAttachments + 2];
    int wholeCount = 0;

    for (int i = 0; i < kMaxColorAttachments; i++) {
        if (!((rq.colorBuffers >> i) & 1)) continue;
        if (i >= r->colorCount || !r->color[i].tex) continue;
        const Img &img = r->color[i];
        uint8_t m = (uint8_t)((g.colorMask[i][0] ? 1 : 0) | (g.colorMask[i][1] ? 2 : 0) | (g.colorMask[i][2] ? 4 : 0) | (g.colorMask[i][3] ? 8 : 0));
        if (img.alphaIsOne && (m & 7) == 7) m |= 8; // alpha of an RGB-only format is never observed
        if (!m) continue;
        if (clampKind(img.fmt) == ClampKind::Integer) {
            // Undefined in GL; Apple's GL raises no error (it writes the float's bits, saturated: probe
            // measured). Nothing is written here, and no error is raised .
            VSM_LOG_ONCE(LOG_WARN, "M3: glClear of an integer colour buffer (undefined in GL; use glClearBufferiv / uiv): not cleared. Logged once");
            continue;
        }
        float c[4];
        clampColor(img.fmt, rq.color[i], c);
        if (m == 15 && wholeArea && img.w == W && img.h == H && !open) {
            Whole &x = whole[wholeCount++];
            x.img = &img; x.aspect = AspectColor;
            for (int j = 0; j < 4; j++) x.color[j] = c[j];
        } else {
            draw.colorMask[i] = m;
            memcpy(draw.color[i], c, sizeof(c));
            needDraw = true;
        }
    }
    if (rq.depth && r->depth.tex && g.depthMask) {
        float d = rq.depthValue < 0 ? 0 : rq.depthValue > 1 ? 1 : rq.depthValue;
        if (rq.depthValue != rq.depthValue) d = 0;
        const Img &img = r->depth;
        if (wholeArea && img.w == W && img.h == H && !open) {
            Whole &x = whole[wholeCount++];
            x.img = &img; x.aspect = AspectDepth; x.depth = d;
        } else {
            draw.depth = true;
            draw.depthValue = d;
            needDraw = true;
        }
    }
    if (rq.stencil && r->stencil.tex) {
        uint8_t wm = (uint8_t)(g.stencilFront.writeMask & 0xFF);
        uint32_t v = rq.stencilValue & 0xFF;
        const Img &img = r->stencil;
        if (wm == 0xFF && wholeArea && img.w == W && img.h == H && !open) {
            Whole &x = whole[wholeCount++];
            x.img = &img; x.aspect = AspectStencil; x.stencil = v;
        } else if (wm) {
            draw.stencilMask = wm;
            draw.stencilValue = v;
            needDraw = true;
        }
    }
    // Whole-image clears wait for the next pass on their image. If another framebuffer's open pass renders to the
    // image, that pass must end first so its later draws do not land after a clear that GL performed before them.
    for (int i = 0; i < wholeCount; i++) {
        const Whole &x = whole[i];
        if (imageInOpenPass(x.img->tex)) endPass(EndReason::Other);
        addPending(*x.img, x.aspect, x.color, x.depth, x.stencil);
    }
    if (!needDraw) return;
    // GL clears are not counted by occlusion queries. While one is active the clear draw gets a pass of its own that
    // M7 does not count (the query's count simply continues in the next pass).
    bool isolate = anyQueryActive();
    if (isolate) {
        endPass(EndReason::Other);
        Resolved rr;
        resolve(fb, &rr);
        if (!beginPass(fb, rr, false, fullMask(rr))) return;
    } else if (open) {
        // the open pass (possibly with only some images attached) has every image this clear draws into
    } else if (!ensurePassAll()) {
        return; // (ensurePass begins the pass, folding the whole-image clears just recorded)
    }
    passlog::note("  cleardraw");
    encodeClearDraw(draw);
    if (draw.depth) markUsed(gPass.res.depth);
    if (draw.stencilMask && gPass.res.stencil.tex != gPass.res.depth.tex) markUsed(gPass.res.stencil);
    for (int i = 0; i < kMaxColorAttachments; i++)
        if (draw.colorMask[i]) markUsed(gPass.res.color[i]);
    if (isolate) endPass(EndReason::Other);
}

} // namespace m3

namespace gl {

void Clear(GLbitfield mask) {
    if (mask & ~(GLbitfield)(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT))
        return VSM_GL_ERROR(GL_INVALID_VALUE, "glClear: unknown bits in mask");
    if (!mask) return;
    m3::ClearRequest rq;
    if (mask & GL_COLOR_BUFFER_BIT) {
        rq.colorBuffers = 0xFF; // every draw buffer of the framebuffer (resolve drops the unused ones)
        for (int i = 0; i < kMaxColorAttachments; i++) memcpy(rq.color[i], g.clearColor, sizeof(g.clearColor));
    }
    rq.depth = (mask & GL_DEPTH_BUFFER_BIT) != 0;
    rq.depthValue = g.clearDepth;
    rq.stencil = (mask & GL_STENCIL_BUFFER_BIT) != 0;
    rq.stencilValue = (uint32_t)g.clearStencil;
    m3::doClear(rq);
}

void ClearBufferfv(GLenum buffer, GLint drawbuffer, const GLfloat *value) {
    m3::ClearRequest rq;
    switch (buffer) {
    case GL_COLOR:
        if (drawbuffer < 0 || drawbuffer >= kMaxColorAttachments) return VSM_GL_ERROR(GL_INVALID_VALUE, "glClearBufferfv: draw buffer out of range");
        if (!value) return;
        rq.colorBuffers = (uint8_t)(1u << drawbuffer);
        memcpy(rq.color[drawbuffer], value, 4 * sizeof(float));
        break;
    case GL_DEPTH:
        if (drawbuffer != 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glClearBufferfv: GL_DEPTH needs draw buffer 0");
        if (!value) return;
        rq.depth = true;
        rq.depthValue = value[0];
        break;
    case GL_STENCIL:
    case GL_DEPTH_STENCIL:
        return VSM_GL_ERROR(GL_INVALID_ENUM, "glClearBufferfv: stencil needs glClearBufferiv / glClearBufferfi");
    default:
        return VSM_GL_ERROR(GL_INVALID_ENUM, "glClearBufferfv: unknown buffer");
    }
    m3::doClear(rq);
}

} // namespace gl
} // namespace vsm
