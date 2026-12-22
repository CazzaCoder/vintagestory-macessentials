// M5: depth-stencil states, the encoder's dynamic state, draw no-op detection and the constant attribute buffer.
#include <cstring>
#include <unordered_map>

#include "m5_pipeline/m5_internal.h"

namespace vsm {
namespace m5i {

// ---- depth-stencil --------------------------------------------------------------------------------------------------
// Key bits: 0-2 depth compare (MTLCompareFunction), 3 depth write, 4 stencil on, 5-32 front face, 33-60 back face.
// Face: 0-2 compare, 3-5 stencil-fail op, 6-8 depth-fail op, 9-11 pass op, 12-19 read mask, 20-27 write mask.
// GL's compare enums NEVER..ALWAYS (0x200..0x207) are in the same order as MTLCompareFunction.

static inline uint64_t cmpOf(GLenum f) { return (uint64_t)(f - GL_NEVER) & 7u; }
static inline uint64_t stencilOp(GLenum o) {
    switch (o) {
    case GL_KEEP: return MTLStencilOperationKeep;
    case GL_ZERO: return MTLStencilOperationZero;
    case GL_REPLACE: return MTLStencilOperationReplace;
    case GL_INCR: return MTLStencilOperationIncrementClamp;
    case GL_DECR: return MTLStencilOperationDecrementClamp;
    case GL_INVERT: return MTLStencilOperationInvert;
    case GL_INCR_WRAP: return MTLStencilOperationIncrementWrap;
    case GL_DECR_WRAP: return MTLStencilOperationDecrementWrap;
    default: VSM_ASSERT(!"core accepted an unknown stencil op"); return MTLStencilOperationKeep;
    }
}
static inline uint64_t faceKey(const StencilFace &s) {
    return cmpOf(s.func) | stencilOp(s.sfail) << 3 | stencilOp(s.dpfail) << 6 | stencilOp(s.dppass) << 9 | (uint64_t)(s.valueMask & 0xFF) << 12 |
           (uint64_t)(s.writeMask & 0xFF) << 20;
}

uint64_t depthStencilKey(const PassLayout &pass) {
    uint64_t k;
    // No depth attachment, or the test off: as if the test always passes, and nothing is written (GL).
    if (g.depthTest && pass.depth != MTLPixelFormatInvalid) k = cmpOf(g.depthFunc) | (g.depthMask ? 8u : 0u);
    else k = MTLCompareFunctionAlways;
    // No stencil attachment, or the test off: no stencil test and no stencil writes.
    if (g.stencilTest && pass.stencil != MTLPixelFormatInvalid) k |= 16u | faceKey(g.stencilFront) << 5 | faceKey(g.stencilBack) << 33;
    return k;
}

static std::unordered_map<uint64_t, id<MTLDepthStencilState>> sDS;
size_t dsSize() { return sDS.size(); }

static void faceFromKey(MTLStencilDescriptor *s, uint64_t f) {
    s.stencilCompareFunction = (MTLCompareFunction)(f & 7);
    s.stencilFailureOperation = (MTLStencilOperation)((f >> 3) & 7);
    s.depthFailureOperation = (MTLStencilOperation)((f >> 6) & 7);
    s.depthStencilPassOperation = (MTLStencilOperation)((f >> 9) & 7);
    s.readMask = (uint32_t)((f >> 12) & 0xFF);
    s.writeMask = (uint32_t)((f >> 20) & 0xFF);
}

id<MTLDepthStencilState> depthStencilFor(uint64_t key) {
    auto it = sDS.find(key);
    if (__builtin_expect(it != sDS.end(), 1)) return it->second;
    id<MTLDepthStencilState> s = nil;
    VSM_POOL {
        MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
        d.depthCompareFunction = (MTLCompareFunction)(key & 7);
        d.depthWriteEnabled = (key & 8) != 0;
        if (key & 16) {
            MTLStencilDescriptor *f = [MTLStencilDescriptor new], *b = [MTLStencilDescriptor new];
            faceFromKey(f, (key >> 5) & 0xFFFFFFF);
            faceFromKey(b, (key >> 33) & 0xFFFFFFF);
            d.frontFaceStencil = f;
            d.backFaceStencil = b;
        }
        s = [dev.device newDepthStencilStateWithDescriptor:d];
    }
    gCounters.dsCreated++;
    sDS.emplace(key, s);
    return s;
}

// ---- scissor --------------------------------------------------------------------------------------------------------

bool scissorRect(int w, int h, MTLScissorRect *out) {
    if (!g.scissorTest) {
        *out = MTLScissorRect{0, 0, (NSUInteger)(w > 0 ? w : 0), (NSUInteger)(h > 0 ? h : 0)};
        return w > 0 && h > 0;
    }
    // GL rectangle, used as it is (CONVENTIONS.md section 1); Metal requires it inside the render target.
    int64_t x0 = g.scissor[0], y0 = g.scissor[1];
    int64_t x1 = x0 + g.scissor[2], y1 = y0 + g.scissor[3];
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > w) x1 = w;
    if (y1 > h) y1 = h;
    if (x1 <= x0 || y1 <= y0) {
        *out = MTLScissorRect{0, 0, 0, 0};
        return false;
    }
    *out = MTLScissorRect{(NSUInteger)x0, (NSUInteger)y0, (NSUInteger)(x1 - x0), (NSUInteger)(y1 - y0)};
    return true;
}

// ---- what is set on the open encoder ---------------------------------------------------------------------------------

struct EncState {
    uint64_t serial = ~0ull;                         // m3::passSerial() of the encoder this describes
    __unsafe_unretained id<MTLDepthStencilState> ds = nil; // states live in sDS until the context resets
    float blendColor[4] = {};
    bool blendColorSet = false;
    bool offsetActive = false;                       // polygon offset enabled for some fill mode
    int biasTopology = -1;                           // topology class the depth bias was set for
};
static EncState sEnc;
static id<MTLBuffer> sConstant;

void resetDynamicState() {
    sEnc = EncState();
    sDS.clear();
    sConstant = nil;
}

static void applyDepthBias(id<MTLRenderCommandEncoder> enc, MTLPrimitiveTopologyClass topo) {
    // GL offsets polygons only, in the mode they are rasterised in; lines and points as primitives never.
    bool on = false;
    if (topo == MTLPrimitiveTopologyClassTriangle)
        on = g.polygonMode == GL_LINE ? g.polygonOffsetLine : g.polygonMode == GL_POINT ? g.polygonOffsetPoint : g.polygonOffsetFill;
    // Metal's bias is D3D's: units x the format's minimum resolvable difference + slope x the depth slope, which is
    // GL's factor x DZ + r x units for the 32-bit float depth every pass uses.
    if (on) [enc setDepthBias:g.polygonOffsetUnits slopeScale:g.polygonOffsetFactor clamp:0];
    else [enc setDepthBias:0 slopeScale:0 clamp:0];
    sEnc.biasTopology = (int)topo;
}

} // namespace m5i

using namespace m5i;

namespace m5 {

static constexpr uint64_t kMine = DIRTY_DEPTH_STENCIL | DIRTY_STENCIL_REF | DIRTY_RASTER | DIRTY_VIEWPORT | DIRTY_SCISSOR | DIRTY_LINE;

void applyDynamicState(id<MTLRenderCommandEncoder> enc) {
    const uint64_t serial = m3::passSerial();
    uint64_t d = g.dirty & kMine;
    if (__builtin_expect(serial != sEnc.serial, 0)) {
        // A new encoder starts with Metal's defaults (M3 also raises DIRTY_ENCODER_ALL; do not depend on it).
        sEnc.serial = serial;
        sEnc.ds = nil;
        sEnc.blendColorSet = false;
        sEnc.biasTopology = -1;
        d = kMine;
    }
    Entry *e = currentEntry();
    if (__builtin_expect(e && e->usesBlendColor, 0) &&
        (!sEnc.blendColorSet || memcmp(sEnc.blendColor, g.blendColor, sizeof sEnc.blendColor))) {
        [enc setBlendColorRed:g.blendColor[0] green:g.blendColor[1] blue:g.blendColor[2] alpha:g.blendColor[3]];
        memcpy(sEnc.blendColor, g.blendColor, sizeof sEnc.blendColor);
        sEnc.blendColorSet = true;
    }
    if (__builtin_expect(sEnc.offsetActive, 0) && (int)currentTopology() != sEnc.biasTopology) applyDepthBias(enc, currentTopology());
    if (__builtin_expect(!d, 1)) return;
    gCounters.dynamicApplies++;

    if (d & DIRTY_DEPTH_STENCIL) {
        id<MTLDepthStencilState> s = depthStencilFor(depthStencilKey(m3::passLayout()));
        if (s != sEnc.ds) {
            [enc setDepthStencilState:s];
            sEnc.ds = s;
            gCounters.dsSets++;
        }
    }
    if (d & DIRTY_STENCIL_REF) {
        // GL clamps the reference to [0, 2^bits - 1]; every stencil attachment has 8 bits.
        auto clampRef = [](GLint r) { return (uint32_t)(r < 0 ? 0 : r > 255 ? 255 : r); };
        [enc setStencilFrontReferenceValue:clampRef(g.stencilFront.ref) backReferenceValue:clampRef(g.stencilBack.ref)];
    }
    if (d & DIRTY_RASTER) {
        // GL_FRONT_AND_BACK culls every triangle: drawIsNoOp() skips those draws; lines are never culled.
        MTLCullMode cull = MTLCullModeNone;
        if (g.cullFace) cull = g.cullFaceMode == GL_FRONT ? MTLCullModeFront : g.cullFaceMode == GL_BACK ? MTLCullModeBack : MTLCullModeNone;
        [enc setCullMode:cull];
        [enc setFrontFacingWinding:frontFacingWindingFor(g.frontFace)];
        // GL_POINT has no Metal equivalent: drawIsNoOp() reports it and skips triangle draws.
        [enc setTriangleFillMode:g.polygonMode == GL_LINE ? MTLTriangleFillModeLines : MTLTriangleFillModeFill];
        [enc setDepthClipMode:g.depthClamp ? MTLDepthClipModeClamp : MTLDepthClipModeClip];
        sEnc.offsetActive = g.polygonOffsetFill || g.polygonOffsetLine || g.polygonOffsetPoint;
        applyDepthBias(enc, currentTopology()); // later topology changes re-apply it only while an offset is enabled
        for (bool c : g.clipDistance)
            if (c) VSM_LOG_ONCE(LOG_INFO, "M5: GL_CLIP_DISTANCEn enabled: Metal clips against every clip distance the vertex function writes, enabled or not");
    }
    if (d & DIRTY_VIEWPORT) {
        // Rectangle as given (CONVENTIONS.md section 1), depth range already clamped by core (section 3).
        MTLViewport v{(double)g.viewport[0], (double)g.viewport[1], (double)g.viewport[2], (double)g.viewport[3], (double)g.depthRangeNear,
                      (double)g.depthRangeFar};
        [enc setViewport:v];
    }
    if (d & DIRTY_SCISSOR) {
        int w, h;
        m3::passSize(&w, &h);
        MTLScissorRect r;
        scissorRect(w, h, &r); // an empty box is a zero rectangle; drawIsNoOp() skips the draw
        [enc setScissorRect:r];
    }
    if (d & DIRTY_LINE) {
        if (g.lineWidth != 1.0f) VSM_LOG_ONCE(LOG_INFO, "M5: glLineWidth(%g): lines are drawn one pixel wide (CONVENTIONS.md section 9)", g.lineWidth);
        if (g.lineSmooth) VSM_LOG_ONCE(LOG_INFO, "M5: GL_LINE_SMOOTH: not reproduced, lines are not antialiased (CONVENTIONS.md section 9)");
    }
    g.dirty &= ~kMine;
}

bool drawIsNoOp(GLenum mode) {
    if (__builtin_expect(g.rasterizerDiscard, 0)) return true; // no transform feedback: nothing observable remains
    const bool tri = topologyClass(mode) == MTLPrimitiveTopologyClassTriangle;
    if (tri) {
        if (__builtin_expect(g.cullFace && g.cullFaceMode == GL_FRONT_AND_BACK, 0)) return true;
        if (__builtin_expect(g.polygonMode == GL_POINT, 0)) {
            VSM_UNSUPPORTED(GL_INVALID_OPERATION, "M5: glPolygonMode(GL_POINT): Metal cannot rasterise triangles as points; those draws are skipped");
            return true;
        }
        if (__builtin_expect(g.viewport[2] == 0 || g.viewport[3] == 0, 0)) return true; // zero area
    }
    if (__builtin_expect(g.scissorTest, 0)) {
        if (g.scissor[2] == 0 || g.scissor[3] == 0) return true;
        int w, h;
        m3::passSize(&w, &h);
        MTLScissorRect r;
        if (w > 0 && h > 0 && !scissorRect(w, h, &r)) return true; // entirely outside the pass
    }
    return false;
}

id<MTLBuffer> constantAttribute(m4::AttribInfo::Base base, size_t *offset) {
    if (__builtin_expect(!sConstant, 0)) {
        VSM_POOL {
            // GL's initial current generic attribute (0, 0, 0, 1): as floats at 0, as integers at 16 (int and uint
            // have the same bits).
            const uint8_t init[32] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x80, 0x3F, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0};
            sConstant = [dev.device newBufferWithBytes:init length:sizeof init options:MTLResourceStorageModeShared];
            sConstant.label = @"vsm.m5.constantAttribute";
        }
    }
    *offset = base == m4::AttribInfo::Float ? 0 : 16;
    return sConstant;
}

} // namespace m5
} // namespace vsm
