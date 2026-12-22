// M5: GL state -> MTLRenderPipelineState. Vertex formats, colour attachments and blending, the two-level pipeline
// cache and pipelineForDraw(). See m5_internal.h for the cache design.
#include <chrono>
#include <cstdio>
#include <cstring>
#include <memory>
#include <unordered_map>

#include "m5_pipeline/m5_internal.h"

#ifndef GL_FIXED
#define GL_FIXED 0x140C
#endif

namespace vsm {
namespace m5i {

Counters gCounters;
uint64_t gFrame = 0;

// ---- vertex formats --------------------------------------------------------------------------------------------------

static const char *glTypeName(GLenum t) {
    switch (t) {
    case GL_BYTE: return "GL_BYTE";
    case GL_UNSIGNED_BYTE: return "GL_UNSIGNED_BYTE";
    case GL_SHORT: return "GL_SHORT";
    case GL_UNSIGNED_SHORT: return "GL_UNSIGNED_SHORT";
    case GL_INT: return "GL_INT";
    case GL_UNSIGNED_INT: return "GL_UNSIGNED_INT";
    case GL_FLOAT: return "GL_FLOAT";
    case GL_HALF_FLOAT: return "GL_HALF_FLOAT";
    case GL_DOUBLE: return "GL_DOUBLE";
    case GL_FIXED: return "GL_FIXED";
    case GL_INT_2_10_10_10_REV: return "GL_INT_2_10_10_10_REV";
    case GL_UNSIGNED_INT_2_10_10_10_REV: return "GL_UNSIGNED_INT_2_10_10_10_REV";
    case GL_UNSIGNED_INT_10F_11F_11F_REV: return "GL_UNSIGNED_INT_10F_11F_11F_REV";
    default: return "unknown type";
    }
}
static const char *baseName(m4::AttribInfo::Base b) { return b == m4::AttribInfo::Float ? "float" : b == m4::AttribInfo::Int ? "int" : "uint"; }

// Index = size - 1.
#define F4(a, b, c, d) { MTLVertexFormat##a, MTLVertexFormat##b, MTLVertexFormat##c, MTLVertexFormat##d }
static const MTLVertexFormat kFloat[4] = F4(Float, Float2, Float3, Float4);
static const MTLVertexFormat kHalf[4] = F4(Half, Half2, Half3, Half4);
static const MTLVertexFormat kUChar[4] = F4(UChar, UChar2, UChar3, UChar4);
static const MTLVertexFormat kUCharN[4] = F4(UCharNormalized, UChar2Normalized, UChar3Normalized, UChar4Normalized);
static const MTLVertexFormat kChar[4] = F4(Char, Char2, Char3, Char4);
static const MTLVertexFormat kCharN[4] = F4(CharNormalized, Char2Normalized, Char3Normalized, Char4Normalized);
static const MTLVertexFormat kUShort[4] = F4(UShort, UShort2, UShort3, UShort4);
static const MTLVertexFormat kUShortN[4] = F4(UShortNormalized, UShort2Normalized, UShort3Normalized, UShort4Normalized);
static const MTLVertexFormat kShort[4] = F4(Short, Short2, Short3, Short4);
static const MTLVertexFormat kShortN[4] = F4(ShortNormalized, Short2Normalized, Short3Normalized, Short4Normalized);
static const MTLVertexFormat kInt[4] = F4(Int, Int2, Int3, Int4);
static const MTLVertexFormat kUInt[4] = F4(UInt, UInt2, UInt3, UInt4);
#undef F4

MTLVertexFormat vertexFormat(const VertexAttribLayout &a, m4::AttribInfo::Base base, char *why, size_t whyLen) {
    const int n = a.size;
    auto fail = [&](const char *reason) {
        if (why) snprintf(why, whyLen, "%s x%d%s%s into a %s input: %s", glTypeName(a.type), n, a.normalized ? " normalised" : "",
                          a.integer ? " (glVertexAttribIPointer)" : "", baseName(base), reason);
        return MTLVertexFormatInvalid;
    };
    if (n < 1 || n > 4) return fail("size must be 1 to 4");
    const int i = n - 1;
    // data M6 converts to float4 on the CPU (core vertexConversion), and GL_BGRA bytes.
    if (a.converted) return base == m4::AttribInfo::Float ? MTLVertexFormatFloat4 : fail("converted (GL_FIXED / GL_DOUBLE / ...) data into an integer input");
    if (a.bgra && base == m4::AttribInfo::Float && a.type == GL_UNSIGNED_BYTE && a.normalized) return MTLVertexFormatUChar4Normalized_BGRA;
    if (base == m4::AttribInfo::Float) {
        switch (a.type) {
        case GL_FLOAT: return kFloat[i];
        case GL_HALF_FLOAT: return kHalf[i];
        case GL_UNSIGNED_BYTE: return a.normalized ? kUCharN[i] : kUChar[i];
        case GL_BYTE: return a.normalized ? kCharN[i] : kChar[i];
        case GL_UNSIGNED_SHORT: return a.normalized ? kUShortN[i] : kUShort[i];
        case GL_SHORT: return a.normalized ? kShortN[i] : kShort[i];
        // Not normalised: Metal does not convert 32-bit integers to float; M4's integer-feed variant declares the
        // input as an integer and converts, so the descriptor carries the integer format.
        case GL_INT: return a.normalized ? fail("Metal has no normalised 32-bit integer vertex format") : kInt[i];
        case GL_UNSIGNED_INT: return a.normalized ? fail("Metal has no normalised 32-bit integer vertex format") : kUInt[i];
        case GL_INT_2_10_10_10_REV:
            if (n != 4) return fail("packed types need size 4");
            return a.normalized ? MTLVertexFormatInt1010102Normalized : fail("Metal has no non-normalised 10/10/10/2 vertex format");
        case GL_UNSIGNED_INT_2_10_10_10_REV:
            if (n != 4) return fail("packed types need size 4");
            return a.normalized ? MTLVertexFormatUInt1010102Normalized : fail("Metal has no non-normalised 10/10/10/2 vertex format");
        case GL_UNSIGNED_INT_10F_11F_11F_REV:
            if (n != 3) return fail("GL_UNSIGNED_INT_10F_11F_11F_REV needs size 3");
            return MTLVertexFormatFloatRG11B10;
        default: return fail("no Metal vertex format");
        }
    }
    // Integer inputs. GL leaves a pointer of the wrong kind undefined; integer data is read as integers either way.
    if (!a.integer) VSM_LOG_ONCE(LOG_WARN, "M5: an integer vertex shader input is fed by glVertexAttribPointer (not IPointer): GL leaves the value undefined; reading the data as integers");
    if (base == m4::AttribInfo::Int) {
        switch (a.type) {
        case GL_BYTE: return kChar[i];
        case GL_SHORT: return kShort[i];
        case GL_INT: return kInt[i];
        case GL_UNSIGNED_INT: return kInt[i]; // same 32 bits; Metal refuses UInt formats for int inputs
        // Unsigned 8/16-bit data: M4 links a variant that declares the input unsigned and converts with int()
        // (zero-extension, GL's rule), so the descriptor carries the data's own format.
        case GL_UNSIGNED_BYTE: return kUChar[i];
        case GL_UNSIGNED_SHORT: return kUShort[i];
        default: return fail("no integer vertex format");
        }
    }
    switch (a.type) {
    case GL_UNSIGNED_BYTE: return kUChar[i];
    case GL_UNSIGNED_SHORT: return kUShort[i];
    case GL_UNSIGNED_INT: return kUInt[i];
    case GL_INT: return kUInt[i]; // same 32 bits
    // Signed 8/16-bit data: M4's variant declares the input signed and converts with uint() (sign-extended bits).
    case GL_BYTE: return kChar[i];
    case GL_SHORT: return kShort[i];
    default: return fail("no integer vertex format");
    }
}

int vertexFormatSize(MTLVertexFormat f) {
    switch (f) {
    case MTLVertexFormatUChar: case MTLVertexFormatChar: case MTLVertexFormatUCharNormalized: case MTLVertexFormatCharNormalized: return 1;
    case MTLVertexFormatUChar2: case MTLVertexFormatChar2: case MTLVertexFormatUChar2Normalized: case MTLVertexFormatChar2Normalized:
    case MTLVertexFormatUShort: case MTLVertexFormatShort: case MTLVertexFormatUShortNormalized: case MTLVertexFormatShortNormalized:
    case MTLVertexFormatHalf: return 2;
    case MTLVertexFormatUChar3: case MTLVertexFormatChar3: case MTLVertexFormatUChar3Normalized: case MTLVertexFormatChar3Normalized: return 3;
    case MTLVertexFormatUChar4: case MTLVertexFormatChar4: case MTLVertexFormatUChar4Normalized: case MTLVertexFormatChar4Normalized:
    case MTLVertexFormatUShort2: case MTLVertexFormatShort2: case MTLVertexFormatUShort2Normalized: case MTLVertexFormatShort2Normalized:
    case MTLVertexFormatHalf2: case MTLVertexFormatFloat: case MTLVertexFormatInt: case MTLVertexFormatUInt: case MTLVertexFormatUChar4Normalized_BGRA:
    case MTLVertexFormatInt1010102Normalized: case MTLVertexFormatUInt1010102Normalized: case MTLVertexFormatFloatRG11B10: return 4;
    case MTLVertexFormatUShort3: case MTLVertexFormatShort3: case MTLVertexFormatUShort3Normalized: case MTLVertexFormatShort3Normalized:
    case MTLVertexFormatHalf3: return 6;
    case MTLVertexFormatUShort4: case MTLVertexFormatShort4: case MTLVertexFormatUShort4Normalized: case MTLVertexFormatShort4Normalized:
    case MTLVertexFormatHalf4: case MTLVertexFormatFloat2: case MTLVertexFormatInt2: case MTLVertexFormatUInt2: return 8;
    case MTLVertexFormatFloat3: case MTLVertexFormatInt3: case MTLVertexFormatUInt3: return 12;
    case MTLVertexFormatFloat4: case MTLVertexFormatInt4: case MTLVertexFormatUInt4: return 16;
    default: return 0;
    }
}

// ---- colour formats and blending ------------------------------------------------------------------------------------

bool formatIsInteger(MTLPixelFormat f) {
    switch (f) {
    case MTLPixelFormatR8Uint: case MTLPixelFormatR8Sint: case MTLPixelFormatR16Uint: case MTLPixelFormatR16Sint:
    case MTLPixelFormatRG8Uint: case MTLPixelFormatRG8Sint: case MTLPixelFormatR32Uint: case MTLPixelFormatR32Sint:
    case MTLPixelFormatRG16Uint: case MTLPixelFormatRG16Sint: case MTLPixelFormatRGBA8Uint: case MTLPixelFormatRGBA8Sint:
    case MTLPixelFormatRGB10A2Uint: case MTLPixelFormatRG32Uint: case MTLPixelFormatRG32Sint: case MTLPixelFormatRGBA16Uint:
    case MTLPixelFormatRGBA16Sint: case MTLPixelFormatRGBA32Uint: case MTLPixelFormatRGBA32Sint:
        return true;
    default: return false;
    }
}
// Measured on this device (tests): every float and normalised colour format the backend creates blends, including
// RGBA32Float and R32Float. GL never blends integer formats (it skips the blend stage), and neither may Metal.
bool formatCanBlend(MTLPixelFormat f) { return !formatIsInteger(f); }


static uint8_t blendFactor(GLenum f) {
    switch (f) {
    case GL_ZERO: return MTLBlendFactorZero;
    case GL_ONE: return MTLBlendFactorOne;
    case GL_SRC_COLOR: return MTLBlendFactorSourceColor;
    case GL_ONE_MINUS_SRC_COLOR: return MTLBlendFactorOneMinusSourceColor;
    case GL_DST_COLOR: return MTLBlendFactorDestinationColor;
    case GL_ONE_MINUS_DST_COLOR: return MTLBlendFactorOneMinusDestinationColor;
    case GL_SRC_ALPHA: return MTLBlendFactorSourceAlpha;
    case GL_ONE_MINUS_SRC_ALPHA: return MTLBlendFactorOneMinusSourceAlpha;
    case GL_DST_ALPHA: return MTLBlendFactorDestinationAlpha;
    case GL_ONE_MINUS_DST_ALPHA: return MTLBlendFactorOneMinusDestinationAlpha;
    case GL_CONSTANT_COLOR: return MTLBlendFactorBlendColor;
    case GL_ONE_MINUS_CONSTANT_COLOR: return MTLBlendFactorOneMinusBlendColor;
    case GL_CONSTANT_ALPHA: return MTLBlendFactorBlendAlpha;
    case GL_ONE_MINUS_CONSTANT_ALPHA: return MTLBlendFactorOneMinusBlendAlpha;
    case GL_SRC_ALPHA_SATURATE: return MTLBlendFactorSourceAlphaSaturated;
    case GL_SRC1_COLOR: return MTLBlendFactorSource1Color;
    case GL_ONE_MINUS_SRC1_COLOR: return MTLBlendFactorOneMinusSource1Color;
    case GL_SRC1_ALPHA: return MTLBlendFactorSource1Alpha;
    case GL_ONE_MINUS_SRC1_ALPHA: return MTLBlendFactorOneMinusSource1Alpha;
    default: VSM_ASSERT(!"core accepted an unknown blend factor"); return MTLBlendFactorOne;
    }
}
static uint8_t blendOp(GLenum e) {
    switch (e) {
    case GL_FUNC_ADD: return MTLBlendOperationAdd;
    case GL_FUNC_SUBTRACT: return MTLBlendOperationSubtract;
    case GL_FUNC_REVERSE_SUBTRACT: return MTLBlendOperationReverseSubtract;
    case GL_MIN: return MTLBlendOperationMin;
    case GL_MAX: return MTLBlendOperationMax;
    default: VSM_ASSERT(!"core accepted an unknown blend equation"); return MTLBlendOperationAdd;
    }
}
// Destination alpha of an RGB-only GL format reads as 1 (CONVENTIONS.md section 7).
static uint8_t alphaIsOneFactor(uint8_t f, bool alphaSlot) {
    switch (f) {
    case MTLBlendFactorDestinationAlpha: return MTLBlendFactorOne;
    case MTLBlendFactorOneMinusDestinationAlpha: return MTLBlendFactorZero;
    // min(As, 1 - Ad) = 0 for the colour channels; GL defines the alpha channel's factor as 1.
    case MTLBlendFactorSourceAlphaSaturated: return alphaSlot ? MTLBlendFactorOne : MTLBlendFactorZero;
    default: return f;
    }
}
static bool isConstantFactor(uint8_t f) {
    return f == MTLBlendFactorBlendColor || f == MTLBlendFactorOneMinusBlendColor || f == MTLBlendFactorBlendAlpha ||
           f == MTLBlendFactorOneMinusBlendAlpha;
}
bool usesBlendConstant(const PipelineDesc &d) {
    for (const ColorDesc &c : d.color)
        if (c.blend && (isConstantFactor(c.srcRGB) || isConstantFactor(c.dstRGB) || isConstantFactor(c.srcA) || isConstantFactor(c.dstA)))
            return true;
    return false;
}

// ---- descriptor -----------------------------------------------------------------------------------------------------

bool describe(const m4::Reflection &r, id<MTLFunction> vfn, id<MTLFunction> ffn, const VertexLayout &layout, const PassLayout &pass,
              const BlendKey &blend, bool alphaToCoverage, bool alphaToOne, PipelineDesc *out, char *why, size_t whyLen) {
    memset(out, 0, sizeof *out);
    out->vertexFn = (__bridge void *)vfn;
    out->fragmentFn = (__bridge void *)ffn;
    for (int ai = 0; ai < r.attribCount; ai++) {
        const m4::AttribInfo &a = r.attribs[ai];
        const int cols = a.columns ? a.columns : 1;
        for (int c = 0; c < cols; c++) {
            const int loc = a.location + c;
            if (loc >= kMaxVertexAttribs) {
                if (why) snprintf(why, whyLen, "vertex input at location %d is beyond the 16 attribute slots", loc);
                return false;
            }
            AttrDesc &d = out->attr[loc];
            out->attrMask |= 1u << loc;
            if ((layout.enabledMask >> loc) & 1u) {
                const VertexAttribLayout &l = layout.attribs[loc];
                MTLVertexFormat f = vertexFormat(l, a.base, why, whyLen);
                if (f == MTLVertexFormatInvalid) return false;
                d.format = (uint16_t)f;
                d.step = l.divisor ? MTLVertexStepFunctionPerInstance : MTLVertexStepFunctionPerVertex;
                d.stride = l.stride;
                d.rate = l.divisor ? l.divisor : 1;
            } else {
                // GL's current generic attribute (0, 0, 0, 1) from constantAttribute(); a mat4 column gets one too.
                d.format = (uint16_t)(a.base == m4::AttribInfo::Float ? MTLVertexFormatFloat4 : a.base == m4::AttribInfo::Int ? MTLVertexFormatInt4 : MTLVertexFormatUInt4);
                d.step = MTLVertexStepFunctionConstant;
                d.constantBase = (uint8_t)a.base;
                d.stride = 16; // Metal refuses a layout without a stride even for constant data
                d.rate = 0;
                out->constantMask |= 1u << loc;
            }
        }
    }
    for (int i = 0; i < kMaxColorAttachments; i++) {
        const MTLPixelFormat pf = pass.color[i];
        if (pf == MTLPixelFormatInvalid) continue;
        ColorDesc &c = out->color[i];
        c.format = (uint16_t)pf;
        const BlendKey::Target &t = blend.target[i];
        uint8_t m = (uint8_t)(((t.writeMask & 1) ? MTLColorWriteMaskRed : 0) | ((t.writeMask & 2) ? MTLColorWriteMaskGreen : 0) |
                              ((t.writeMask & 4) ? MTLColorWriteMaskBlue : 0) | ((t.writeMask & 8) ? MTLColorWriteMaskAlpha : 0));
        const bool alphaIsOne = (pass.alphaIsOneMask >> i) & 1u;
        if (alphaIsOne) m &= (uint8_t)~MTLColorWriteMaskAlpha;
        if (!((r.fragmentOutputMask >> i) & 1u)) m = 0; // the shader does not write it: GL leaves it undefined, keep it
        // An sRGB attachment format reaches here only with GL_FRAMEBUFFER_SRGB on (M2's attachmentTarget).
        c.writeMask = m;
        if (!t.enabled || !m) continue;
        if (!formatCanBlend(pf)) continue; // GL skips blending for integer formats and writes the value
        c.blend = 1;
        c.opRGB = blendOp(t.eqRGB);
        c.opA = blendOp(t.eqAlpha);
        // MIN and MAX ignore the factors (GL and Metal): canonical ones so equal results share a pipeline.
        if (c.opRGB == MTLBlendOperationMin || c.opRGB == MTLBlendOperationMax) {
            c.srcRGB = c.dstRGB = MTLBlendFactorOne;
        } else {
            c.srcRGB = blendFactor(t.srcRGB);
            c.dstRGB = blendFactor(t.dstRGB);
        }
        if (c.opA == MTLBlendOperationMin || c.opA == MTLBlendOperationMax) {
            c.srcA = c.dstA = MTLBlendFactorOne;
        } else {
            c.srcA = blendFactor(t.srcAlpha);
            c.dstA = blendFactor(t.dstAlpha);
        }
        if (alphaIsOne) {
            c.srcRGB = alphaIsOneFactor(c.srcRGB, false);
            c.dstRGB = alphaIsOneFactor(c.dstRGB, false);
            c.srcA = alphaIsOneFactor(c.srcA, true);
            c.dstA = alphaIsOneFactor(c.dstA, true);
        }
    }
    out->depthFormat = (uint16_t)pass.depth;
    out->stencilFormat = (uint16_t)pass.stencil;
    out->sampleCount = pass.sampleCount ? pass.sampleCount : 1;
    out->alphaToCoverage = alphaToCoverage;
    out->alphaToOne = alphaToOne;
    return true;
}

MTLRenderPipelineDescriptor *descriptorFor(const PipelineDesc &p, id<MTLFunction> vfn, id<MTLFunction> ffn) {
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = vfn;
    d.fragmentFunction = ffn;
    if (p.attrMask) {
        MTLVertexDescriptor *vd = [MTLVertexDescriptor vertexDescriptor];
        for (int i = 0; i < kMaxVertexAttribs; i++) {
            if (!((p.attrMask >> i) & 1u)) continue;
            const AttrDesc &a = p.attr[i];
            vd.attributes[i].format = (MTLVertexFormat)a.format;
            vd.attributes[i].offset = 0;
            vd.attributes[i].bufferIndex = (NSUInteger)i;
            vd.layouts[i].stride = a.stride;
            vd.layouts[i].stepFunction = (MTLVertexStepFunction)a.step;
            vd.layouts[i].stepRate = a.rate;
        }
        d.vertexDescriptor = vd;
    }
    for (int i = 0; i < kMaxColorAttachments; i++) {
        const ColorDesc &c = p.color[i];
        if (!c.format) continue;
        MTLRenderPipelineColorAttachmentDescriptor *a = d.colorAttachments[i];
        a.pixelFormat = (MTLPixelFormat)c.format;
        a.writeMask = c.writeMask;
        a.blendingEnabled = c.blend != 0;
        if (c.blend) {
            a.sourceRGBBlendFactor = (MTLBlendFactor)c.srcRGB;
            a.destinationRGBBlendFactor = (MTLBlendFactor)c.dstRGB;
            a.sourceAlphaBlendFactor = (MTLBlendFactor)c.srcA;
            a.destinationAlphaBlendFactor = (MTLBlendFactor)c.dstA;
            a.rgbBlendOperation = (MTLBlendOperation)c.opRGB;
            a.alphaBlendOperation = (MTLBlendOperation)c.opA;
        }
    }
    d.depthAttachmentPixelFormat = (MTLPixelFormat)p.depthFormat;
    d.stencilAttachmentPixelFormat = (MTLPixelFormat)p.stencilFormat;
    d.rasterSampleCount = p.sampleCount;
    d.alphaToCoverageEnabled = p.alphaToCoverage != 0;
    d.alphaToOneEnabled = p.alphaToOne != 0;
    // inputPrimitiveTopology stays Unspecified: only layered rendering needs it, so one pipeline serves triangles,
    // lines and points and the topology class is not part of the key.
    return d;
}

// ---- caches ---------------------------------------------------------------------------------------------------------

static inline uint64_t hashWords(const void *p, size_t n) {
    // n is a multiple of 8 for both key types (static_asserts below).
    const uint64_t *w = (const uint64_t *)p;
    uint64_t h = 0x9E3779B97F4A7C15ull ^ n;
    for (size_t i = 0; i < n / 8; i++) {
        h ^= w[i];
        h *= 0xFF51AFD7ED558CCDull;
        h ^= h >> 32;
    }
    return h;
}

struct L1Key {
    void *vertexFn, *fragmentFn;
    uint32_t layoutId, passId;
    BlendKey blend;
    uint8_t alphaToCoverage, alphaToOne, reserved[6];
};
static_assert(sizeof(L1Key) % 8 == 0, "L1Key is hashed in words");
static_assert(sizeof(PipelineDesc) % 8 == 0, "PipelineDesc is hashed in words");

template <class K> struct BytesHash {
    size_t operator()(const K &k) const { return (size_t)hashWords(&k, sizeof k); }
};
template <class K> struct BytesEq {
    bool operator()(const K &a, const K &b) const { return !memcmp(&a, &b, sizeof a); }
};

static std::unordered_map<PipelineDesc, std::unique_ptr<Entry>, BytesHash<PipelineDesc>, BytesEq<PipelineDesc>> sL2;
static std::unordered_map<L1Key, Entry *, BytesHash<L1Key>, BytesEq<L1Key>> sL1;

size_t l1Size() { return sL1.size(); }
size_t l2Size() { return sL2.size(); }
void entries(std::vector<const Entry *> *out) {
    out->clear();
    for (auto &kv : sL2) out->push_back(kv.second.get());
}

static void describeForLog(const PipelineDesc &d, char *buf, size_t n) {
    int at = snprintf(buf, n, "inputs");
    for (int i = 0; i < kMaxVertexAttribs && at < (int)n; i++)
        if ((d.attrMask >> i) & 1u)
            at += snprintf(buf + at, n - at, " %d:fmt%u/%s/stride%u", i, d.attr[i].format,
                           d.attr[i].step == MTLVertexStepFunctionConstant ? "const" : d.attr[i].step == MTLVertexStepFunctionPerInstance ? "inst" : "vtx",
                           d.attr[i].stride);
    for (int i = 0; i < kMaxColorAttachments && at < (int)n; i++)
        if (d.color[i].format)
            at += snprintf(buf + at, n - at, "; colour %d: pf%u mask%x blend%d(%u,%u,%u,%u,%u,%u)", i, d.color[i].format, d.color[i].writeMask,
                           d.color[i].blend, d.color[i].srcRGB, d.color[i].dstRGB, d.color[i].srcA, d.color[i].dstA, d.color[i].opRGB, d.color[i].opA);
    if (at < (int)n) snprintf(buf + at, n - at, "; depth pf%u stencil pf%u samples %u", d.depthFormat, d.stencilFormat, d.sampleCount);
}

static Entry *create(const PipelineDesc &d, id<MTLFunction> vfn, id<MTLFunction> ffn) {
    auto e = std::make_unique<Entry>();
    e->desc = d;
    e->vfn = vfn;
    e->ffn = ffn;
    e->usesBlendColor = usesBlendConstant(d);
    const auto t0 = std::chrono::steady_clock::now();
    NSError *err = nil;
    VSM_POOL {
        MTLRenderPipelineDescriptor *desc = descriptorFor(d, vfn, ffn);
        e->pso = [dev.device newRenderPipelineStateWithDescriptor:desc error:&err];
        if (!e->pso) {
            char buf[1536];
            describeForLog(d, buf, sizeof buf);
            VSM_ERR("M5: render pipeline creation failed (vertex %s, fragment %s): %s\n  key: %s; draws with this state are skipped",
                    vfn.name.UTF8String ?: "?", ffn.name.UTF8String ?: "?", err.localizedDescription.UTF8String ?: "unknown error", buf);
        }
    }
    e->createMs = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    if (e->pso) {
        stats.pipelineStatesCreated++;
        gCounters.created++;
        gCounters.createMsTotal += e->createMs;
        if (e->createMs > gCounters.createMsMax) gCounters.createMsMax = e->createMs;
    } else {
        gCounters.failed++;
    }
    Entry *raw = e.get();
    sL2.emplace(d, std::move(e));
    return raw;
}

// Cached failures of describe() (an unfeedable vertex input), so the reason is logged and the GL error set once per
// distinct state, not at every draw.
struct FailKey {
    void *vertexFn;
    uint32_t layoutId, reserved;
};
static std::unordered_map<FailKey, int, BytesHash<FailKey>, BytesEq<FailKey>> sDescribeFailures;

static Entry sUnfeedable; // shared "cannot draw" entry: pso nil

Entry *lookup(const m4::Reflection &r, const m4::Functions &f, uint32_t layoutId, const PassLayout &pass, const BlendKey &blend,
              bool alphaToCoverage, bool alphaToOne) {
    L1Key k;
    memset(&k, 0, sizeof k);
    k.vertexFn = (__bridge void *)f.vertex;
    k.fragmentFn = (__bridge void *)f.fragment;
    k.layoutId = layoutId;
    k.passId = pass.id;
    k.blend = blend;
    k.alphaToCoverage = alphaToCoverage;
    k.alphaToOne = alphaToOne;
    auto it = sL1.find(k);
    if (it != sL1.end()) {
        gCounters.l1Hits++;
        it->second->lastUsedFrame = gFrame;
        return it->second;
    }
    PipelineDesc d;
    char why[256] = "";
    Entry *e;
    if (!describe(r, f.vertex, f.fragment, vertexLayout(layoutId), pass, blend, alphaToCoverage, alphaToOne, &d, why, sizeof why)) {
        FailKey fk{k.vertexFn, layoutId, 0};
        if (sDescribeFailures.emplace(fk, 1).second) {
            VSM_WARN("M5: vertex function %s cannot be fed by the bound vertex array: %s; draws with it are skipped", f.vertex.name.UTF8String ?: "?", why);
            setErrorSlow(GL_INVALID_OPERATION, nullptr);
        }
        return &sUnfeedable;
    }
    auto it2 = sL2.find(d);
    if (it2 != sL2.end()) {
        gCounters.l2Hits++;
        e = it2->second.get();
    } else {
        e = create(d, f.vertex, f.fragment);
    }
    e->lastUsedFrame = gFrame;
    sL1.emplace(k, e);
    return e;
}

void pruneUnused(uint64_t olderThan) {
    for (auto it = sL1.begin(); it != sL1.end();) {
        if (it->second != &sUnfeedable && gFrame - it->second->lastUsedFrame >= olderThan) it = sL1.erase(it);
        else ++it;
    }
    for (auto it = sL2.begin(); it != sL2.end();) {
        if (gFrame - it->second->lastUsedFrame >= olderThan) {
            it = sL2.erase(it);
            gCounters.pruned++;
        } else {
            ++it;
        }
    }
}

// ---- pipelineForDraw ------------------------------------------------------------------------------------------------

// What the last call returned and why, for the one-entry check.
struct Last {
    Program *prog = nullptr;
    std::shared_ptr<Program> progRef;   // keeps `prog` from being freed and its address reused
    uint32_t linkVersion = 0, layoutId = ~0u, passId = ~0u;
    Entry *entry = nullptr;
    id<MTLRenderPipelineState> pso = nil;
    MTLPrimitiveTopologyClass topology = MTLPrimitiveTopologyClassTriangle;
    bool points = false;                // the pipeline was made for GL_POINTS (M4's point variant)
    BlendKey blend;
    int blendColorCount = -1;
    bool alphaToCoverage = false, alphaToOne = false;
};
static Last sLast;

Entry *currentEntry() { return sLast.entry; }
MTLPrimitiveTopologyClass currentTopology() { return sLast.topology; }

void dropCaches() {
    sLast = Last();
    sL1.clear();
    sL2.clear();
    sDescribeFailures.clear();
}

// States core records that this module must at least notice (CONVENTIONS.md section 9). Checked on the slow path,
// which runs whenever program, layout, pass or blend change.
static void noticeUnhonoured(const PassLayout &pass) {
    if (__builtin_expect(g.primitiveRestart || g.primitiveRestartFixedIndex, 0))
        VSM_LOG_ONCE(LOG_INFO, "M5: GL_PRIMITIVE_RESTART is enabled: M6 restarts at GL's index (a custom index or a list draw goes through a generated index list)");
    // any-mod pass: recorded by core, not reproduced; reported once so a picture
    // difference can be traced.
    if (__builtin_expect((g.sampleAlphaToCoverage || g.sampleAlphaToOne || g.sampleCoverage || g.sampleShading || g.sampleMask) && pass.sampleCount <= 1, 0))
        VSM_LOG_ONCE(LOG_INFO, "M5: a multisample operation (alpha to coverage / one, sample coverage, shading or mask) is enabled with single-sample attachments: no effect, as in GL");
    if (__builtin_expect((g.sampleCoverage || g.sampleShading || g.sampleMask) && pass.sampleCount > 1, 0))
        VSM_LOG_ONCE(LOG_WARN, "M5: GL_SAMPLE_COVERAGE / GL_SAMPLE_SHADING / GL_SAMPLE_MASK on a multisampled pass: not reproduced");
}

// GL_COLOR_LOGIC_OP. The fixed-point layout of each attachment the operation applies to (unsigned normalised
// and integer formats; GL ignores it for float ones). Apple's GL applies it exactly and skips blending for those
// attachments; the translator's logic-op variant reads the attachment
// (framebuffer fetch) and computes it. Signed normalised and sRGB-encoding attachments are left out (logged once).
static bool logicTarget(MTLPixelFormat f, uint8_t *kind, uint8_t bits[4]) {
    auto set = [&](uint8_t k, int r, int g_, int b, int a) { *kind = k; bits[0] = (uint8_t)r; bits[1] = (uint8_t)g_; bits[2] = (uint8_t)b; bits[3] = (uint8_t)a; return true; };
    switch (f) {
    case MTLPixelFormatR8Unorm: case MTLPixelFormatRG8Unorm: case MTLPixelFormatRGBA8Unorm: case MTLPixelFormatBGRA8Unorm:
        return set(LK_Unorm, 8, 8, 8, 8);
    case MTLPixelFormatR16Unorm: case MTLPixelFormatRG16Unorm: case MTLPixelFormatRGBA16Unorm: return set(LK_Unorm, 16, 16, 16, 16);
    case MTLPixelFormatRGB10A2Unorm: return set(LK_Unorm, 10, 10, 10, 2);
    case MTLPixelFormatB5G6R5Unorm: return set(LK_Unorm, 5, 6, 5, 8);
    case MTLPixelFormatABGR4Unorm: return set(LK_Unorm, 4, 4, 4, 4);
    case MTLPixelFormatA1BGR5Unorm: return set(LK_Unorm, 5, 5, 5, 1);
    case MTLPixelFormatR8Uint: case MTLPixelFormatRG8Uint: case MTLPixelFormatRGBA8Uint: return set(LK_Uint, 8, 8, 8, 8);
    case MTLPixelFormatR16Uint: case MTLPixelFormatRG16Uint: case MTLPixelFormatRGBA16Uint: return set(LK_Uint, 16, 16, 16, 16);
    case MTLPixelFormatR32Uint: case MTLPixelFormatRG32Uint: case MTLPixelFormatRGBA32Uint: return set(LK_Uint, 32, 32, 32, 32);
    case MTLPixelFormatRGB10A2Uint: return set(LK_Uint, 10, 10, 10, 2);
    case MTLPixelFormatR8Sint: case MTLPixelFormatRG8Sint: case MTLPixelFormatRGBA8Sint: return set(LK_Sint, 8, 8, 8, 8);
    case MTLPixelFormatR16Sint: case MTLPixelFormatRG16Sint: case MTLPixelFormatRGBA16Sint: return set(LK_Sint, 16, 16, 16, 16);
    case MTLPixelFormatR32Sint: case MTLPixelFormatRG32Sint: case MTLPixelFormatRGBA32Sint: return set(LK_Sint, 32, 32, 32, 32);
    case MTLPixelFormatR8Snorm: case MTLPixelFormatRG8Snorm: case MTLPixelFormatRGBA8Snorm: case MTLPixelFormatR16Snorm: case MTLPixelFormatRG16Snorm:
    case MTLPixelFormatRGBA16Snorm: case MTLPixelFormatRGBA8Unorm_sRGB: case MTLPixelFormatBGRA8Unorm_sRGB:
        VSM_LOG_ONCE(LOG_WARN, "M5: GL_COLOR_LOGIC_OP on a signed normalised or sRGB-encoding attachment is not applied (drawn as GL_COPY). Logged once");
        return false;
    default: return false; // float formats: GL ignores the logic operation
    }
}

static void logicKeyFor(const PassLayout &pass, LogicKey *k) {
    memset(k, 0, sizeof *k);
    if (!g.colorLogicOp || g.logicOp == GL_COPY) return; // GL_COPY is the plain write (blending is still skipped)
    bool any = false;
    for (int i = 0; i < pass.colorCount && i < kMaxColorAttachments; i++) {
        if (pass.color[i] == MTLPixelFormatInvalid) continue;
        any |= logicTarget(pass.color[i], &k->kind[i], k->bits[i]);
    }
    if (any) k->op = g.logicOp;
}

} // namespace m5i

using namespace m5i;

namespace m5 {

static id<MTLRenderPipelineState> slowPath(Program *p, MTLPrimitiveTopologyClass topology) {
    gCounters.slowPaths++;
    VertexArray *vao = g.vertexArrayPtr;
    const uint32_t layoutId = vertexLayoutId(vao);
    const PassLayout &pass = m3::passLayout();
    Last &L = sLast;
    L.topology = topology;
    L.points = topology == MTLPrimitiveTopologyClassPoint;
    if ((g.dirty & DIRTY_BLEND) || L.blendColorCount != pass.colorCount) {
        blendKey(&L.blend, pass.colorCount);
        L.blendColorCount = pass.colorCount;
        const bool ms = pass.sampleCount > 1 && g.multisample; // GL: no effect without multisample buffers
        L.alphaToCoverage = ms && g.sampleAlphaToCoverage;
        L.alphaToOne = ms && g.sampleAlphaToOne;
        g.dirty &= ~(uint64_t)DIRTY_BLEND;
    }
    noticeUnhonoured(pass);
    // Remember the inputs even when we return nil, so a draw that cannot be made does not redo this work.
    if (p != L.prog) L.progRef = g.programs.ref(g.program);
    L.prog = L.progRef.get() == p ? p : nullptr; // not in the name table (deleted while current): no one-entry check
    L.linkVersion = p->linkVersion;
    L.layoutId = layoutId;
    L.passId = pass.id;
    L.entry = nullptr;
    L.pso = nil;
    const m4::Reflection *r = m4::reflection(p);
    if (!r) return nil; // not linked or Metal rejected it: M4 has logged why
    LogicKey logic;
    logicKeyFor(pass, &logic);
    const m4::Functions f = m4::functions(p, layoutId, pass, false, L.points, logic.op ? &logic : nullptr);
    if (!f.vertex || !f.fragment) return nil;
    BlendKey blend = L.blend;
    if (g.colorLogicOp) // Apple: no blending on any attachment while GL_COLOR_LOGIC_OP is enabled (float ones too: probe logicop)
        for (int i = 0; i < kMaxColorAttachments; i++) blend.target[i].enabled = 0;
    Entry *e = lookup(*r, f, layoutId, pass, blend, L.alphaToCoverage, L.alphaToOne);
    L.entry = e;
    L.pso = e->pso;
    return L.pso;
}

id<MTLRenderPipelineState> pipelineForDraw(MTLPrimitiveTopologyClass topology) {
    gCounters.calls++;
    stats.pipelineLookups++;
    Program *p = g.programPtr;
    if (__builtin_expect(!p, 0)) {
        sLast.prog = nullptr;
        sLast.entry = nullptr;
        return nil;
    }
    // One-entry check. DIRTY_PROGRAM and DIRTY_VAO are not read (M6 owns and clears them, and DIRTY_VAO is also
    // raised for buffer rebinding): comparing the program, its link and the interned layout id is as cheap and does
    // not depend on the order in which M6 clears its bits.
    Last &L = sLast;
    if (__builtin_expect(p == L.prog && !(g.dirty & DIRTY_BLEND) && p->linkVersion == L.linkVersion, 1) &&
        __builtin_expect((topology == MTLPrimitiveTopologyClassPoint) == L.points, 1) &&
        __builtin_expect(vertexLayoutId(g.vertexArrayPtr) == L.layoutId && m3::passLayout().id == L.passId, 1)) {
        gCounters.fastHits++;
        L.topology = topology;
        return L.pso;
    }
    return slowPath(p, topology);
}

uint32_t constantInputMask(uint32_t *intMask) {
    const Entry *e = sLast.entry;
    if (!e || !e->pso) {
        if (intMask) *intMask = 0;
        return 0;
    }
    if (intMask) {
        uint32_t m = 0;
        for (int i = 0; i < kMaxVertexAttribs; i++)
            if (((e->desc.constantMask >> i) & 1u) && e->desc.attr[i].constantBase != (uint8_t)m4::AttribInfo::Float) m |= 1u << i;
        *intMask = m;
    }
    return e->desc.constantMask;
}

void onContextReset() {
    dropCaches();
    resetDynamicState();
}

void onFrameEnded(Window *) {
    gFrame++;
    if (sLast.entry) sLast.entry->lastUsedFrame = gFrame;
    // Entries unused for about a minute are dropped (programs relinked by a settings change leave their old
    // pipelines behind). Recreating one later hits Metal's own pipeline cache (about 0.2 ms).
    if ((gFrame & 1023) == 0) pruneUnused(4096);
}

} // namespace m5
} // namespace vsm
