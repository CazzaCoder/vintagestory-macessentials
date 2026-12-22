// M6: the five draw entry points. Gathers the pass (M3), pipeline and dynamic state (M5), vertex, index and uniform
// buffers (M1), textures and samplers (M2) and loose uniforms (M4) and encodes the draw.
//
// Per draw, in this order (see also passes.mm):
//   errors -> program + reflection -> m3::ensurePass -> m5::drawIsNoOp -> m5::pipelineForDraw -> setRenderPipelineState
//   -> m5::applyDynamicState -> textures and samplers (may end the pass: then everything again on the new encoder)
//   -> vertex buffers / constant inputs -> uniform blocks -> m4::bindUniforms -> index buffer -> draw.
//
// Everything set on the encoder is remembered per encoder (M3's passSerial) and set again only when it differs. The
// MTLBuffer behind a GL buffer can change at any GL call (M1 renames instead of waiting), so vertex and uniform buffers
// are asked from M1 at every draw; only the Metal call is skipped.
//
// Provoking vertex (CONVENTIONS.md section 5): programs whose flat varyings may differ inside a primitive draw
// triangle and line lists from M1's rotated index shadow ((a,b,c) -> (c,a,b), (a,b) -> (b,a)); everything else of
// theirs (non-indexed lists, strips, fans, loops) becomes a generated index list with GL's last vertex first. Fans and
// loops have no Metal primitive and are always converted.
#import <Metal/Metal.h>
#include "m3_framebuffers/passlog.h"
#include <mach/mach_time.h>
#include <objc/runtime.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>

#include "m6_draws/m6_internal.h"
#include "vsm/modules.h"
#include "vsm_entrypoints.h"

namespace vsm {

namespace m6 {
namespace detail {
Counters gCounters;
void resetCounters() { memset(&gCounters, 0, sizeof gCounters); }
} // namespace detail
} // namespace m6

namespace {
using m6::detail::gCounters;

#if VSM_M6_PROFILE
struct ProfileScope {
    uint64_t t0, *acc;
    explicit ProfileScope(uint64_t *a) : t0(mach_absolute_time()), acc(a) {}
    ~ProfileScope() { *acc += mach_absolute_time() - t0; }
};
#define M6_CAT2(a, b) a##b
#define M6_CAT(a, b) M6_CAT2(a, b)
#define M6_PROFILE(acc) ProfileScope M6_CAT(m6_prof_, __LINE__)(&gCounters.acc)
#else
#define M6_PROFILE(acc) do {} while (0)
#endif

constexpr int kStages = 2;

// What has been set on the current encoder (raw pointers: the command buffer retains everything bound to it, so an
// address cannot be reused while the encoder lives).
struct EncCache {
    uint64_t serial = ~0ull;
    const void *pso = nullptr;
    const void *vbuf[kMaxVertexAttribs];
    size_t voff[kMaxVertexAttribs];
    const void *tex[kStages][kMaxProgramSamplers];
    const void *smp[kStages][kMaxProgramSamplers];
    const void *ubuf[kStages][kMaxProgramUniformBlocks];
    size_t uoff[kStages][kMaxProgramUniformBlocks];
    bool drew = false;          // a draw has been encoded in this pass
    bool depthWritten = false;  // a draw with depth test and depth writes on was encoded into a pass with depth
    void reset(uint64_t s) {
        serial = s;
        pso = nullptr;
        memset(vbuf, 0, sizeof vbuf);
        memset(tex, 0, sizeof tex);
        memset(smp, 0, sizeof smp);
        memset(ubuf, 0, sizeof ubuf);
        drew = depthWritten = false;
    }
};

// What the program's sampler slots resolved to (valid while the program and its executable stay the same).
struct TexRec {
    Texture *t;
    Sampler *s;
    uint64_t contentVersion;
    uint32_t texSamplerVersion, samplerVersion;
    bool valid;
};

struct State {
    EncCache enc;
    Program *program = nullptr;
    uint32_t programLink = 0;
    const m4::Reflection *refl = nullptr;
    uint32_t intInputMask = 0;     // attribute locations of refl whose shader input is int/uint
    TexRec tex[kMaxProgramSamplers];
    uint32_t feedbackSlots = 0;    // sampler slots whose texture is an attachment of the open pass
    bool fullTexturesNext = true;  // something happened (framebuffer change) that makes the next draw re-resolve all
    const void *maskPso = nullptr; // the pipeline constMask/constIntMask were asked for
    uint32_t constMask = 0, constIntMask = 0; // m5::constantInputMask() of that pipeline
    const VertexArray *flatVao = nullptr;     // per-vertex enabled locations of this VAO at this layout version
    uint32_t flatVaoVersion = 0, perVertexMask = 0;
    id<MTLBuffer> constBuf = nil;  // M5's constant attribute buffer
    size_t constOff[2] = {0, 0};   // float, int
} S;

typedef void (*DrawIndexedFn)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id, NSUInteger);

inline bool validMode(GLenum mode) { return mode <= GL_TRIANGLE_FAN; }

inline size_t indexSize(GLenum type) {
    switch (type) {
    case GL_UNSIGNED_INT: return 4;
    case GL_UNSIGNED_SHORT: return 2;
    case GL_UNSIGNED_BYTE: return 1;
    default: return 0;
    }
}

inline bool mappedForbidden(const Buffer *b) { return b->mapped && !(b->mapAccess & GL_MAP_PERSISTENT_BIT); }

MTLPrimitiveType nativeType(GLenum mode) {
    switch (mode) {
    case GL_POINTS: return MTLPrimitiveTypePoint;
    case GL_LINES: return MTLPrimitiveTypeLine;
    case GL_LINE_STRIP: return MTLPrimitiveTypeLineStrip;
    case GL_TRIANGLE_STRIP: return MTLPrimitiveTypeTriangleStrip;
    default: return MTLPrimitiveTypeTriangle;
    }
}

// The primitive type a converted (generated index list) draw uses.
MTLPrimitiveType listType(GLenum mode) {
    switch (mode) {
    case GL_POINTS: return MTLPrimitiveTypePoint;
    case GL_LINES: case GL_LINE_STRIP: case GL_LINE_LOOP: return MTLPrimitiveTypeLine;
    default: return MTLPrimitiveTypeTriangle;
    }
}

// Does this draw need a generated index list? `order` as buildList (0 as given, 1 last vertex first, 2 first vertex
// convention: only triangle strips need it then; line strips and lists already start with their provoking vertex).
inline bool needsList(GLenum mode, int order, bool indexed) {
    switch (mode) {
    case GL_TRIANGLE_FAN: case GL_LINE_LOOP: return true;
    case GL_TRIANGLE_STRIP: return order != 0;
    case GL_LINE_STRIP: return order == 1;
    case GL_TRIANGLES: case GL_LINES: return order == 1 && !indexed; // indexed: M1's rotated shadow
    default: return false;
    }
}

size_t listCapacity(GLenum mode, size_t n) {
    switch (mode) {
    case GL_TRIANGLE_STRIP: case GL_TRIANGLE_FAN: return n >= 3 ? 3 * (n - 2) : 0;
    case GL_LINE_STRIP: return n >= 2 ? 2 * (n - 1) : 0;
    case GL_LINE_LOOP: return n >= 2 ? 2 * n : 0;
    case GL_TRIANGLES: return n / 3 * 3;
    case GL_LINES: return n / 2 * 2;
    default: return n;
    }
}

// GL's primitives of `mode` over the vertex sequence v(0..n-1) as an independent list. `order` 1 (flat): GL's provoking
// vertex under GL_LAST_VERTEX_CONVENTION first; 2 (any-mod pass, glProvokingVertex(GL_FIRST_VERTEX_CONVENTION)): the
// provoking vertex of that convention first, which differs from the plain list only for strips and fans (GL 4.1
// table 2.15: strip triangle i -> vertex i, fan triangle i -> vertex i + 1); always a rotation, so the winding is
// kept. Returns the number of indices written to `out` (at most listCapacity()).
template <class V> size_t buildList(GLenum mode, size_t n, int order, V v, uint32_t *out) {
    const bool flat = order == 1, first = order == 2;
    size_t k = 0;
    switch (mode) {
    case GL_TRIANGLES:
        for (size_t i = 0; i + 3 <= n; i += 3) {
            uint32_t a = v(i), b = v(i + 1), c = v(i + 2);
            if (flat) { out[k++] = c; out[k++] = a; out[k++] = b; }
            else { out[k++] = a; out[k++] = b; out[k++] = c; }
        }
        break;
    case GL_TRIANGLE_STRIP:
        // Triangle i is (i, i+1, i+2) for even i and (i+1, i, i+2) for odd i (GL 4.1 section 10.1.7); provoking i+2.
        for (size_t i = 0; i + 3 <= n; i++) {
            uint32_t a = (i & 1) ? v(i + 1) : v(i), b = (i & 1) ? v(i) : v(i + 1), c = v(i + 2);
            if (flat) { out[k++] = c; out[k++] = a; out[k++] = b; }
            else if (first && (i & 1)) { out[k++] = b; out[k++] = c; out[k++] = a; } // (i, i+2, i+1): vertex i first
            else { out[k++] = a; out[k++] = b; out[k++] = c; }
        }
        break;
    case GL_TRIANGLE_FAN:
        // Triangle i is (0, i, i+1); provoking i+1.
        if (n >= 3) {
            uint32_t z = v(0);
            for (size_t i = 1; i + 2 <= n; i++) {
                uint32_t b = v(i), c = v(i + 1);
                if (flat) { out[k++] = c; out[k++] = z; out[k++] = b; }
                else if (first) { out[k++] = b; out[k++] = c; out[k++] = z; } // vertex i + 1 of GL's numbering first
                else { out[k++] = z; out[k++] = b; out[k++] = c; }
            }
        }
        break;
    case GL_LINES:
        for (size_t i = 0; i + 2 <= n; i += 2) {
            uint32_t a = v(i), b = v(i + 1);
            if (flat) { out[k++] = b; out[k++] = a; }
            else { out[k++] = a; out[k++] = b; }
        }
        break;
    case GL_LINE_STRIP:
    case GL_LINE_LOOP: {
        if (n < 2) break;
        const size_t lines = mode == GL_LINE_LOOP ? n : n - 1;
        for (size_t i = 0; i < lines; i++) {
            uint32_t a = v(i), b = v(i + 1 == n ? 0 : i + 1); // the loop's last line ends at vertex 0 (its provoking vertex)
            if (flat) { out[k++] = b; out[k++] = a; }
            else { out[k++] = a; out[k++] = b; }
        }
        break;
    }
    default:
        for (size_t i = 0; i < n; i++) out[k++] = v(i);
    }
    return k;
}

// ---- program -----------------------------------------------------------------------------------------------------

// Returns the reflection of the current program (null: skip the draw). Notes a program or executable change.
const m4::Reflection *currentProgram(bool *changed) {
    Program *p = g.programPtr;
    if (__builtin_expect(p == S.program && p && p->linkVersion == S.programLink && !(g.dirty & DIRTY_PROGRAM) && S.refl, 1)) {
        *changed = false;
        return S.refl;
    }
    *changed = true;
    S.program = p;
    S.programLink = p ? p->linkVersion : 0;
    S.refl = p ? m4::reflection(p) : nullptr;
    memset(S.tex, 0, sizeof S.tex);
    S.feedbackSlots = 0;
    S.intInputMask = 0;
    if (S.refl) {
        for (int i = 0; i < S.refl->attribCount; i++) {
            const m4::AttribInfo &a = S.refl->attribs[i];
            if (a.base == m4::AttribInfo::Float) continue;
            for (int c = 0; c < (a.columns ? a.columns : 1); c++)
                if (a.location + c < 32) S.intInputMask |= 1u << (a.location + c);
        }
    }
    return S.refl;
}

// ---- textures and samplers ---------------------------------------------------------------------------------------

inline void bindTexture(id<MTLRenderCommandEncoder> enc, uint8_t stages, int slot, id<MTLTexture> tex, id<MTLSamplerState> smp) {
    const void *tp = (__bridge const void *)tex, *sp = (__bridge const void *)smp;
    if (stages & 1) {
        if (S.enc.tex[0][slot] != tp) { [enc setVertexTexture:tex atIndex:(NSUInteger)slot]; S.enc.tex[0][slot] = tp; gCounters.textureSets++; }
        if (S.enc.smp[0][slot] != sp) { [enc setVertexSamplerState:smp atIndex:(NSUInteger)slot]; S.enc.smp[0][slot] = sp; gCounters.samplerSets++; }
    }
    if (stages & 2) {
        if (S.enc.tex[1][slot] != tp) { [enc setFragmentTexture:tex atIndex:(NSUInteger)slot]; S.enc.tex[1][slot] = tp; gCounters.textureSets++; }
        if (S.enc.smp[1][slot] != sp) { [enc setFragmentSamplerState:smp atIndex:(NSUInteger)slot]; S.enc.smp[1][slot] = sp; gCounters.samplerSets++; }
    }
}

// Binds the program's textures and samplers. Returns false if the open pass had to end (sampling a texture the pass
// renders to after it was written, or a clear owed to a sampled texture): the caller starts the draw again on the
// new encoder. passes.mm has the rule for sampling an attachment of the open pass.
bool bindTextures(id<MTLRenderCommandEncoder> enc, const m4::Reflection *r, bool full, bool drawWritesDepth) {
    for (int k = 0; k < r->samplerCount; k++) {
        const m4::SamplerInfo &si = r->samplers[k];
        for (int e = 0; e < si.count; e++) {
            const int slot = si.slot + e;
            if (slot >= kMaxProgramSamplers) continue;
            const GLint unit = si.units[e];
            Texture *t = unit >= 0 ? textureOnUnit((GLuint)unit, si.target) : nullptr;
            Sampler *s = unit >= 0 ? samplerOnUnit((GLuint)unit) : nullptr;
            TexRec &rec = S.tex[slot];
            const uint32_t bit = 1u << slot;
            const bool same = rec.valid && rec.t == t && rec.s == s &&
                              (!t || (rec.contentVersion == t->contentVersion && rec.texSamplerVersion == t->sampler.version)) &&
                              (!s || rec.samplerVersion == s->params.version);
            if (same && !full && !(S.feedbackSlots & bit)) continue;
            id<MTLTexture> tex = nil;
            if (t) {
                const m3::AttachmentUse use = m3::openPassUse(t);
                if (use != m3::AttachmentUse::None) {
                    // Bind as it is while what the pass loaded is still what GL would read: nothing has written depth
                    // yet (depth), nothing has been drawn yet (colour). Otherwise end the pass first so the next one
                    // loads what was rendered so far. A fresh pass always binds as it is, so this cannot loop.
                    const bool asIs = use == m3::AttachmentUse::Depth ? (!S.enc.depthWritten && (!drawWritesDepth || !S.enc.drew)) : !S.enc.drew;
                    if (!asIs) {
                        if (use == m3::AttachmentUse::Depth && drawWritesDepth)
                            VSM_LOG_ONCE(LOG_WARN, "M6: a draw samples the depth texture it also writes (undefined in GL); the pass is broken before it. Logged once");
                        else if (use == m3::AttachmentUse::Color)
                            VSM_LOG_ONCE(LOG_WARN, "M6: a draw samples a colour texture its own pass renders to (undefined in GL); the pass is broken before it. Logged once");
                        gCounters.feedbackPassBreaks++;
                        m3::willUseTexture(t, m3::EndReason::TextureUse);
                        return false;
                    }
                    if (!(S.feedbackSlots & bit)) gCounters.feedbackBindAsIs++;
                    S.feedbackSlots |= bit;
                } else {
                    S.feedbackSlots &= ~bit;
                    m3::willUseTexture(t, m3::EndReason::TextureUse); // executes a clear still owed to t
                    if (__builtin_expect(m3::openEncoder() != enc, 0)) return false;
                }
                tex = m2::textureForSampling(t, s, si.how);
            } else {
                S.feedbackSlots &= ~bit;
            }
            id<MTLSamplerState> smp;
            if (tex) {
                smp = m2::samplerFor(t, s, si.how);
            } else {
                tex = m2::fallbackTexture(si.target, si.how);
                smp = m2::samplerFor(nullptr, nullptr, si.how);
            }
            rec.t = t;
            rec.s = s;
            rec.contentVersion = t ? t->contentVersion : 0;
            rec.texSamplerVersion = t ? t->sampler.version : 0;
            rec.samplerVersion = s ? s->params.version : 0;
            rec.valid = true;
            if (tex && smp) bindTexture(enc, si.stages, slot, tex, smp);
        }
    }
    return true;
}

// ---- vertex buffers ----------------------------------------------------------------------------------------------

// Binds a buffer for every location the vertex function reads: the enabled array's buffer at the attribute's byte
// offset (CONVENTIONS.md section 6: descriptor offset 0), or M5's constant (0, 0, 0, 1) for a location the vertex
// array does not enable (M5 uses the constant step function for exactly those: attribMask & ~enabledMask).
// ---- converted vertex data  --------------------------------------------------------------------------------
// Attribute data Metal has no vertex format for (core vertexConversion): converted on the CPU into a float4 stream
// from the attribute's offset to the end of the buffer, cached on (buffer, content version, layout). M1 storage is
// never written by the GPU, so the CPU copy is current. A changed buffer gets a new stream object (the old one may
// still be read by an encoded draw).
namespace {
struct ConvKey {
    const Buffer *b; uint64_t version; uintptr_t offset; GLenum type; GLint size; GLsizei stride; uint8_t normalized, bgra, isLong;
    bool operator==(const ConvKey &o) const {
        return b == o.b && version == o.version && offset == o.offset && type == o.type && size == o.size && stride == o.stride &&
               normalized == o.normalized && bgra == o.bgra && isLong == o.isLong;
    }
};
struct ConvEntry { ConvKey key; std::weak_ptr<Buffer> owner; id<MTLBuffer> mtl; };
std::vector<ConvEntry> sConv; // few: only mods with unusual vertex data reach here
} // namespace

static id<MTLBuffer> convertedStream(const VertexAttrib &a, Buffer *b) {
    const ConvKey k{b, b->contentVersion, a.offset, a.type, a.size, a.stride, a.normalized, a.bgra, a.isLong};
    for (auto it = sConv.begin(); it != sConv.end();) {
        if (it->owner.expired()) { it = sConv.erase(it); continue; }
        if (it->key == k && it->owner.lock().get() == b) return it->mtl;
        ++it;
    }
    const int elem = glTypeSize(a.type);
    const bool packed = a.type == GL_INT_2_10_10_10_REV || a.type == GL_UNSIGNED_INT_2_10_10_10_REV;
    const size_t elemBytes = packed ? 4 : (size_t)elem * (size_t)a.size;
    const size_t stride = a.stride ? (size_t)a.stride : elemBytes;
    const size_t count = b->size >= a.offset + elemBytes ? (b->size - a.offset - elemBytes) / stride + 1 : 0;
    const uint8_t *src = (const uint8_t *)m1::cpuContents(b, false);
    if (!src || !count) return nil;
    id<MTLBuffer> out = [dev.device newBufferWithLength:count * 16 options:MTLResourceStorageModeShared];
    if (!out) return nil;
    out.label = @"vsm converted vertex data";
    float *o = (float *)cpuOf(out);
    for (size_t i = 0; i < count; i++) convertVertexElement(a, src + a.offset + i * stride, o + 4 * i);
    for (auto it = sConv.begin(); it != sConv.end(); ++it)
        if (it->key.b == b && it->key.offset == a.offset && it->key.type == a.type) { sConv.erase(it); break; } // the stale version
    if (sConv.size() >= 64) sConv.erase(sConv.begin());
    sConv.push_back(ConvEntry{k, a.buffer, out});
    static bool logged = false;
    if (!logged) {
        logged = true;
        VSM_LOG(LOG_INFO, "M6: vertex data with no Metal format (type 0x%x) is converted to float on the CPU (cached per buffer contents). Logged once", a.type);
    }
    return out;
}

bool bindVertexBuffers(id<MTLRenderCommandEncoder> enc, const m4::Reflection *r, VertexArray *vao) {
    // M5's constant slots (modules.h: bind constantAttribute at exactly those); a location the shader reads that the
    // VAO does not enable is one of them by M5's construction, so the fallback below never fires in practice.
    uint32_t mask = (r->attribMask | S.constMask) & ((1u << kMaxVertexAttribs) - 1);
    const uint32_t constant = S.constMask | (mask & ~vao->enabledMask);
    while (mask) {
        const int loc = __builtin_ctz(mask);
        mask &= mask - 1;
        const void *bp;
        size_t off;
        id<MTLBuffer> mtl;
        if ((constant >> loc) & 1) {
            if (__builtin_expect((g.currentAttribSet >> loc) & 1, 0)) {
                // glVertexAttrib* gave this location a current value (any-mod pass): bind its 16 bytes. The pipeline's
                // constant step function reads them as the input's type (float4 / int4 / uint4), which is GL's rule.
                [enc setVertexBytes:g.currentAttrib[loc].bits length:16 atIndex:(NSUInteger)loc];
                S.enc.vbuf[loc] = nullptr; // the next draw binds this slot again, whatever it needs
                continue;
            }
            const int k = ((S.constIntMask | S.intInputMask) >> loc) & 1;
            if (!S.constBuf) {
                S.constBuf = m5::constantAttribute(m4::AttribInfo::Float, &S.constOff[0]);
                (void)m5::constantAttribute(m4::AttribInfo::Int, &S.constOff[1]);
            }
            mtl = S.constBuf;
            off = S.constOff[k];
        } else {
            const VertexAttrib &a = vao->attribs[loc];
            Buffer *b = a.buffer.get();
            if (__builtin_expect(!b, 0)) {
                VSM_GL_ERROR(GL_INVALID_OPERATION, "draw: an enabled vertex attribute array has no buffer object (client-side arrays are not core profile)");
                return false;
            }
            if (__builtin_expect(mappedForbidden(b), 0)) {
                VSM_GL_ERROR(GL_INVALID_OPERATION, "draw: a vertex buffer is mapped");
                return false;
            }
            if (__builtin_expect(vertexConversion(a) != VC_None, 0)) {
                mtl = convertedStream(a, b);
                off = 0;
                if (!mtl) {
                    VSM_LOG_ONCE(LOG_WARN, "M6: converted vertex data: the buffer has no storage or no whole element after the offset; draw skipped. Logged once");
                    return false;
                }
                m1::bufferForDraw(b); // marks the buffer used, as a direct binding would
            } else {
                mtl = m1::bufferForDraw(b);
                if (__builtin_expect(!mtl, 0)) {
                    VSM_LOG_ONCE(LOG_WARN, "M6: a draw reads a vertex buffer with no storage (glBufferData never called or size 0); draw skipped. Logged once");
                    return false;
                }
                off = b->mtlOffset + a.offset;
            }
        }
        bp = (__bridge const void *)mtl;
        if (S.enc.vbuf[loc] != bp) {
            [enc setVertexBuffer:mtl offset:off atIndex:(NSUInteger)loc];
            S.enc.vbuf[loc] = bp;
            S.enc.voff[loc] = off;
            gCounters.vertexBufferSets++;
        } else if (S.enc.voff[loc] != off) {
            [enc setVertexBufferOffset:off atIndex:(NSUInteger)loc];
            S.enc.voff[loc] = off;
            gCounters.vertexOffsetSets++;
        }
    }
    return true;
}

// ---- uniform blocks ----------------------------------------------------------------------------------------------

void bindUniformBlocks(id<MTLRenderCommandEncoder> enc, const m4::Reflection *r) {
    for (int k = 0; k < r->blockCount; k++) {
        const m4::UniformBlockInfo &u = r->blocks[k];
        const int idx = u.slot - kSlotUniformBlockBase;
        if (idx < 0 || idx >= kMaxProgramUniformBlocks) continue;
        const GLuint binding = *u.binding;
        Buffer *b = nullptr;
        size_t off = 0;
        if (binding < (GLuint)kMaxUniformBufferBindings) {
            const IndexedBufferBinding &ib = g.uniformBufferBindings[binding];
            b = ib.buffer ? g.buffers.get(ib.buffer) : nullptr;
            off = (size_t)ib.offset;
        }
        id<MTLBuffer> mtl = b ? m1::bufferForDraw(b) : nil;
        if (mtl && off + u.size > b->size)
            VSM_LOG_ONCE(LOG_WARN, "M6: a uniform block is %u bytes but its buffer holds fewer from the bound offset (undefined in GL). Logged once", u.size);
        if (mtl) off += b->mtlOffset;
        if (!mtl) {
            // GL: undefined. Bind zeros so the shader reads something defined (and Metal's validation is satisfied).
            VSM_LOG_ONCE(LOG_WARN, "M6: a program reads uniform block %d with no buffer bound at its binding point %u; it reads zeros. Logged once", k, binding);
            m1::Scratch sc = m1::scratch(u.size ? u.size : 16, 256);
            if (!sc.buffer) continue;
            memset(sc.cpu, 0, u.size ? u.size : 16);
            mtl = sc.buffer;
            off = sc.offset;
        }
        const void *bp = (__bridge const void *)mtl;
        for (int st = 0; st < kStages; st++) {
            if (!((u.stages >> st) & 1)) continue;
            if (S.enc.ubuf[st][idx] == bp && S.enc.uoff[st][idx] == off) continue;
            const bool sameBuf = S.enc.ubuf[st][idx] == bp;
            if (st == 0) {
                if (sameBuf) [enc setVertexBufferOffset:off atIndex:u.slot];
                else [enc setVertexBuffer:mtl offset:off atIndex:u.slot];
            } else {
                if (sameBuf) [enc setFragmentBufferOffset:off atIndex:u.slot];
                else [enc setFragmentBuffer:mtl offset:off atIndex:u.slot];
            }
            S.enc.ubuf[st][idx] = bp;
            S.enc.uoff[st][idx] = off;
            gCounters.uniformBufferSets++;
        }
    }
}

// ---- the common part of every draw -------------------------------------------------------------------------------

struct Prepared {
    id<MTLRenderCommandEncoder> enc;
    const m4::Reflection *refl;
    VertexArray *vao;
    bool flat; // draw with GL's last vertex first (CONVENTIONS.md section 5)
    int order; // buildList order: 1 = flat, 2 = flat values under GL_FIRST_VERTEX_CONVENTION (glProvokingVertex), else 0
};

// A program with flatMayDiffer needs the rotation only if a flat value can really differ inside a primitive: it
// depends on gl_VertexID or on an attribute that is per vertex in this VAO (enabled, divisor 0). Flat values fed
// only by per-instance or constant inputs are the same for every vertex (modules.h, Reflection::flatAttribMask).
bool mustRotate(const m4::Reflection *r, const VertexArray *vao) {
    if (r->flatUsesVertexId) return true;
    if (S.flatVao != vao || S.flatVaoVersion != vao->layoutVersion) {
        uint32_t m = 0;
        for (int i = 0; i < kMaxVertexAttribs; i++)
            if (((vao->enabledMask >> i) & 1) && vao->attribs[i].divisor == 0) m |= 1u << i;
        S.flatVao = vao;
        S.flatVaoVersion = vao->layoutVersion;
        S.perVertexMask = m;
    }
    return (r->flatAttribMask & S.perVertexMask) != 0;
}

// Before a new pass begins: execute clears still owed to the textures the program samples (m3::willUseTexture),
// except for attachments of the open pass, which bindTextures handles with M3's rule.
void preflightTextures(const m4::Reflection *r) {
    for (int k = 0; k < r->samplerCount; k++) {
        const m4::SamplerInfo &si = r->samplers[k];
        for (int e = 0; e < si.count; e++) {
            const GLint unit = si.units[e];
            Texture *t = unit >= 0 ? textureOnUnit((GLuint)unit, si.target) : nullptr;
            if (t && m3::openPassUse(t) == m3::AttachmentUse::None) m3::willUseTexture(t, m3::EndReason::TextureUse);
        }
    }
}

// Steps 1-8 of the brief. False: skip the draw (the reason has been logged or the GL error set).
bool prepare(GLenum mode, Prepared *out) {
    bool programChanged;
    const m4::Reflection *r = currentProgram(&programChanged);
    if (__builtin_expect(!r, 0)) {
        if (!g.programPtr) VSM_LOG_ONCE(LOG_INFO, "M6: draw with no program in use (undefined in GL); skipped. Logged once");
        else VSM_LOG_ONCE(LOG_WARN, "M6: draw with a program that cannot be drawn with (not linked or not translated); skipped. Logged once");
        gCounters.skippedNoProgram++;
        return false;
    }
    if (__builtin_expect(g.vertexArray == 0, 0)) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, "draw: no vertex array object is bound (core profile)");
        gCounters.skippedError++;
        return false;
    }
    VertexArray *vao = g.vertexArrayPtr;
    for (int attempt = 0; attempt < 4; attempt++) {
        if (g.dirty & DIRTY_FRAMEBUFFER) S.fullTexturesNext = true;
        // modules.h call order: sampled-texture checks that may end the pass come before ensurePass. When a new pass
        // is about to begin, execute clears still owed to sampled textures now, so the new pass is not begun and
        // broken again for them. (Attachments of the open pass are left to bindTextures and M3's feedback rule.)
        if (r->samplerCount && ((g.dirty & DIRTY_FRAMEBUFFER) || !m3::openEncoder())) {
            M6_PROFILE(ticksTextures);
            preflightTextures(r);
        }
        id<MTLRenderCommandEncoder> enc;
        {
            M6_PROFILE(ticksPass);
            enc = m3::ensurePass();
        }
        if (!enc) {
            gCounters.skippedError++;
            return false;
        }
        const uint64_t serial = m3::passSerial();
        const bool newEncoder = serial != S.enc.serial;
        if (newEncoder) S.enc.reset(serial);
        if (m5::drawIsNoOp(mode)) {
            gCounters.skippedNoOp++;
            return false;
        }
        id<MTLRenderPipelineState> pso;
        {
            M6_PROFILE(ticksPipeline);
            pso = m5::pipelineForDraw(topologyClass(mode));
        }
        if (!pso) {
            gCounters.skippedNoPipeline++;
            return false;
        }
        const void *pp = (__bridge const void *)pso;
        if (S.maskPso != pp) {
            S.constMask = m5::constantInputMask(&S.constIntMask);
            S.maskPso = pp;
        }
        if (S.enc.pso != pp) {
            [enc setRenderPipelineState:pso];
            S.enc.pso = pp;
            gCounters.pipelineSets++;
        }
        {
            M6_PROFILE(ticksDynamic);
            m5::applyDynamicState(enc);
        }
        // DIRTY_TEXTURES alone does not force a full pass: each slot compares (texture, sampler object, their versions,
        // the texture's contentVersion), which catches every binding, unit, parameter and storage change.
        const bool full = newEncoder || programChanged || S.fullTexturesNext;
        if (r->samplerCount) { // every draw: the per-slot check is a few compares (M2 can replace storage without a dirty bit)
            const bool writesDepth = g.depthTest && g.depthMask && m3::passLayout().depth != MTLPixelFormatInvalid;
            bool ok;
            {
                M6_PROFILE(ticksTextures);
                ok = bindTextures(enc, r, full, writesDepth);
            }
            if (!ok) {
                gCounters.passRetries++;
                continue; // the pass ended: start over on the next encoder
            }
        }
        S.fullTexturesNext = false;
        {
            M6_PROFILE(ticksBuffers);
            if (!bindVertexBuffers(enc, r, vao)) {
                gCounters.skippedError++;
                return false;
            }
            if (r->blockCount) bindUniformBlocks(enc, r);
        }
        {
            M6_PROFILE(ticksUniforms);
            m4::bindUniforms(g.programPtr, enc, newEncoder || programChanged);
        }
        if (__builtin_expect(mode == GL_POINTS, 0)) {
            // The point variant's state (vsm_shader.h, VSM_LINK_POINTS): x = glPointSize, or 1 when program point
            // size is on (what Apple's GL draws when the shader does not write gl_PointSize); y = program point
            // size; z = gl_PointCoord origin is GL_UPPER_LEFT.
            const float ps[4] = {g.programPointSize ? 1.0f : g.pointSize, g.programPointSize ? 1.0f : 0.0f,
                                 g.pointSpriteCoordOrigin == GL_UPPER_LEFT ? 1.0f : 0.0f, 0.0f};
            [enc setVertexBytes:ps length:sizeof ps atIndex:kSlotBackendPrivate];
            if (r->usesPointCoord) [enc setFragmentBytes:ps length:sizeof ps atIndex:kSlotBackendPrivate];
        }
        g.dirty &= ~(uint64_t)(DIRTY_PROGRAM | DIRTY_VAO | DIRTY_TEXTURES | DIRTY_UNIFORM_BUFFERS);
        out->enc = enc;
        out->refl = r;
        out->vao = vao;
        const bool flatMatters = r->flatMayDiffer && mustRotate(r, vao);
        // glProvokingVertex(GL_FIRST_VERTEX_CONVENTION) is Metal's own rule for lists: no rotation (any-mod pass).
        out->flat = flatMatters && g.provokingVertex == GL_LAST_VERTEX_CONVENTION;
#if VSM_M6_PROFILE
        static const bool noRotate = getenv("VSM_M6_NO_ROTATE") != nullptr; // measurement: what the rotation changes
        if (noRotate) out->flat = false;
#endif
        out->order = out->flat ? 1 : flatMatters ? 2 : 0;
        return true;
    }
    VSM_LOG_ONCE(LOG_ERROR, "M6: a draw could not get a stable render pass after 4 attempts; skipped. Logged once");
    gCounters.skippedError++;
    return false;
}

// After a draw was encoded: what the feedback rule needs to know about the pass.
inline void encoded(const Prepared &p) {
    S.enc.drew = true;
    if (g.depthTest && g.depthMask && !S.enc.depthWritten && m3::passLayout().depth != MTLPixelFormatInvalid) S.enc.depthWritten = true;
}

// Index data of an element buffer for a generated list (CPU read of the GL buffer's contents).
const void *cpuIndices(Buffer *b, size_t offset, size_t bytes) {
    if (offset + bytes > b->size) return nullptr;
    const uint8_t *base = (const uint8_t *)m1::cpuContents(b, false);
    return base ? base + offset : nullptr;
}

// the base instance of the draw being encoded (glDraw*Indirect sets it around its draw; 0 otherwise).
// Metal adds it to [[instance_id]] (the translator's gl_InstanceID) and to per-instance attribute fetches
// (baseInstance + instance / divisor), which is Apple's GL behaviour.
NSUInteger sBaseInstance = 0;

// Encodes `count` indices of `type` read from CPU memory `src` (or the sequence first.. if src is null) as a
// generated list. baseVertex / instances as for drawIndexedPrimitives.
void drawGenerated(const Prepared &p, GLenum mode, int flat, const void *src, GLenum type, size_t first, size_t count, NSInteger baseVertex,
                   NSUInteger instances) {
    const size_t cap = listCapacity(mode, count);
    if (!cap) return;
    m1::Scratch sc = m1::scratch(cap * 4, 4);
    if (!sc.buffer) return;
    uint32_t *out = (uint32_t *)sc.cpu;
    size_t n;
    switch (src ? type : 0) {
    case GL_UNSIGNED_INT: { const uint32_t *s = (const uint32_t *)src; n = buildList(mode, count, flat, [s](size_t i) { return s[i]; }, out); break; }
    case GL_UNSIGNED_SHORT: { const uint16_t *s = (const uint16_t *)src; n = buildList(mode, count, flat, [s](size_t i) { return (uint32_t)s[i]; }, out); break; }
    case GL_UNSIGNED_BYTE: { const uint8_t *s = (const uint8_t *)src; n = buildList(mode, count, flat, [s](size_t i) { return (uint32_t)s[i]; }, out); break; }
    default: n = buildList(mode, count, flat, [first](size_t i) { return (uint32_t)(first + i); }, out); break;
    }
    if (!n) return;
    gCounters.generatedIndexDraws++;
    gCounters.generatedIndices += n;
    [p.enc drawIndexedPrimitives:listType(mode) indexCount:n indexType:MTLIndexTypeUInt32 indexBuffer:sc.buffer indexBufferOffset:sc.offset
                   instanceCount:instances baseVertex:baseVertex baseInstance:sBaseInstance];
}

// ---- primitive restart (any-mod pass) ------------------------------------------------------------------------------
// Metal restarts strips at the all-ones index of the index type whether GL_PRIMITIVE_RESTART is enabled or not, and
// list primitives never. So the native path is right only for (a) restart enabled, a strip, the all-ones index, 16 or
// 32-bit indices, or (b) restart disabled and no all-ones index in a strip draw. Every other indexed draw with restart
// enabled, and a strip draw whose indices contain the all-ones value with restart disabled, is converted on the CPU
// into an independent list with GL's rule: the restart index ends the current primitive (an incomplete one is
// dropped) and the next index starts a new one.
inline uint32_t allOnes(GLenum type) { return type == GL_UNSIGNED_INT ? 0xFFFFFFFFu : type == GL_UNSIGNED_SHORT ? 0xFFFFu : 0xFFu; }
inline uint32_t indexAt(const void *src, GLenum type, size_t i) {
    return type == GL_UNSIGNED_INT ? ((const uint32_t *)src)[i] : type == GL_UNSIGNED_SHORT ? ((const uint16_t *)src)[i] : ((const uint8_t *)src)[i];
}

inline bool restartOn() { return g.primitiveRestart || g.primitiveRestartFixedIndex; }
inline uint32_t restartIndex(GLenum type) { return g.primitiveRestartFixedIndex ? allOnes(type) : g.primitiveRestartIndex; }

bool restartNeedsCpu(GLenum mode, GLenum type, int order, Buffer *eb, size_t offset, size_t count) {
    const bool strip = mode == GL_TRIANGLE_STRIP || mode == GL_LINE_STRIP;
    if (restartOn()) {
        if (strip && !needsList(mode, order, true) && type != GL_UNSIGNED_BYTE && restartIndex(type) == allOnes(type)) return false;
        return true;
    }
    if (!strip || needsList(mode, order, true) || type == GL_UNSIGNED_BYTE) return false; // generated lists and widened bytes never restart
    const void *src = cpuIndices(eb, offset, count * indexSize(type));
    if (!src) return false;
    const uint32_t ones = allOnes(type);
    for (size_t i = 0; i < count; i++)
        if (indexAt(src, type, i) == ones) {
            VSM_LOG_ONCE(LOG_INFO, "M6: a strip draw contains the all-ones index with GL_PRIMITIVE_RESTART disabled; drawn through a generated list so Metal does not restart it. Logged once");
            return true;
        }
    return false;
}

void drawGeneratedRestart(const Prepared &p, GLenum mode, const void *src, GLenum type, size_t count, NSInteger baseVertex, NSUInteger instances) {
    const size_t cap = listCapacity(mode, count) + count; // segments never need more than the whole run (+ slack for points/loops)
    m1::Scratch sc = m1::scratch(cap * 4 + 4, 4);
    if (!sc.buffer) return;
    uint32_t *out = (uint32_t *)sc.cpu;
    const bool restart = restartOn();
    const uint32_t ri = restartIndex(type);
    size_t n = 0, start = 0;
    for (size_t i = 0; i <= count; i++) {
        if (i < count && !(restart && indexAt(src, type, i) == ri)) continue;
        const size_t len = i - start;
        if (len) n += buildList(mode, len, p.order, [src, type, start](size_t j) { return indexAt(src, type, start + j); }, out + n);
        start = i + 1;
    }
    if (!n) return;
    gCounters.generatedIndexDraws++;
    gCounters.generatedIndices += n;
    [p.enc drawIndexedPrimitives:listType(mode) indexCount:n indexType:MTLIndexTypeUInt32 indexBuffer:sc.buffer indexBufferOffset:sc.offset
                   instanceCount:instances baseVertex:baseVertex baseInstance:sBaseInstance];
}

// Common validation of the indexed entry points. Returns the element buffer or null (error set / nothing to draw).
inline bool checkIndexed(GLenum mode, GLsizei count, GLenum type) {
    if (__builtin_expect(!validMode(mode), 0)) {
        VSM_GL_ERROR(GL_INVALID_ENUM, "draw: unknown primitive mode");
        return false;
    }
    if (__builtin_expect(count < 0, 0)) {
        VSM_GL_ERROR(GL_INVALID_VALUE, "draw: negative count");
        return false;
    }
    if (__builtin_expect(!indexSize(type), 0)) {
        VSM_GL_ERROR(GL_INVALID_ENUM, "draw: index type is not UNSIGNED_BYTE, UNSIGNED_SHORT or UNSIGNED_INT");
        return false;
    }
    return true;
}

Buffer *elementBuffer() {
    Buffer *b = g.vertexArrayPtr ? g.vertexArrayPtr->elementBuffer.get() : nullptr;
    if (__builtin_expect(!b, 0)) {
        if (g.vertexArray != 0) VSM_GL_ERROR(GL_INVALID_OPERATION, "draw: indexed draw with no GL_ELEMENT_ARRAY_BUFFER bound");
        return nullptr;
    }
    if (__builtin_expect(mappedForbidden(b), 0)) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, "draw: the element buffer is mapped");
        return nullptr;
    }
    return b;
}

// One indexed draw (glDrawElements, ...BaseVertex, ...Instanced) after prepare().
void drawIndexed(const Prepared &p, GLenum mode, GLsizei count, GLenum type, size_t offset, NSInteger baseVertex, NSUInteger instances, Buffer *eb) {
    const size_t es = indexSize(type);
    const bool flat = p.flat;
    if (offset + (size_t)count * es > eb->size) {
        VSM_LOG_ONCE(LOG_WARN, "M6: an indexed draw reads past the end of its element buffer (undefined in GL); draw skipped. Logged once");
        gCounters.skippedError++;
        return;
    }
    if (__builtin_expect(restartNeedsCpu(mode, type, p.order, eb, offset, (size_t)count), 0)) {
        const void *src = cpuIndices(eb, offset, (size_t)count * es);
        if (src) drawGeneratedRestart(p, mode, src, type, (size_t)count, baseVertex, instances);
        return;
    }
    if (needsList(mode, p.order, true)) {
        const void *src = cpuIndices(eb, offset, (size_t)count * es);
        if (src) drawGenerated(p, mode, p.order, src, type, 0, (size_t)count, baseVertex, instances);
        return;
    }
    bool widened = false;
    size_t ibBase = 0;
    id<MTLBuffer> ib;
    {
        M6_PROFILE(ticksIndexBuffer);
        ib = m1::indexBufferForDraw(eb, type, mode, flat ? IndexOrder::LastVertexFirst : IndexOrder::AsGiven, offset, &widened, &ibBase);
    }
    if (!ib) return;
    if (flat && (mode == GL_TRIANGLES || mode == GL_LINES)) gCounters.rotatedDraws++;
    MTLIndexType it = (type == GL_UNSIGNED_INT) ? MTLIndexTypeUInt32 : MTLIndexTypeUInt16;
    size_t mOff = ibBase + (widened ? offset * 2 : offset);
    const size_t mEs = it == MTLIndexTypeUInt32 ? 4 : 2;
    if (__builtin_expect(mOff & (mEs - 1), 0)) {
        // Metal needs the index offset to be a multiple of the index size: copy the indices to aligned scratch.
        m1::Scratch sc = m1::scratch((size_t)count * mEs, 4);
        if (!sc.buffer) return;
        memcpy(sc.cpu, (const uint8_t *)cpuOf(ib) + mOff, (size_t)count * mEs);
        ib = sc.buffer;
        mOff = sc.offset;
        gCounters.misalignedIndexCopies++;
    }
    const MTLPrimitiveType pt = nativeType(mode);
    if (instances == 1 && baseVertex == 0 && !sBaseInstance)
        [p.enc drawIndexedPrimitives:pt indexCount:(NSUInteger)count indexType:it indexBuffer:ib indexBufferOffset:mOff];
    else
        [p.enc drawIndexedPrimitives:pt indexCount:(NSUInteger)count indexType:it indexBuffer:ib indexBufferOffset:mOff instanceCount:instances
                          baseVertex:baseVertex baseInstance:sBaseInstance];
}

void elementsCommon(GLenum mode, GLsizei count, GLenum type, const GLvoid *indices, NSInteger baseVertex, GLsizei instances) {
    M6_PROFILE(ticksEntry);
    gCounters.draws++;
    stats.draws++;
    if (!checkIndexed(mode, count, type)) return;
    if (__builtin_expect(instances < 0, 0)) return VSM_GL_ERROR(GL_INVALID_VALUE, "glDrawElementsInstanced: negative instance count");
    Buffer *eb = elementBuffer();
    if (!eb) return;
    if (count == 0 || instances == 0) {
        gCounters.skippedEmpty++;
        return;
    }
    stats.subDraws++;
    gCounters.subDraws++;
    m3::noteDraw(mode, 0, count, false);
    Prepared p;
    if (!prepare(mode, &p)) return;
    if (__builtin_expect(m3::passlog::gOn, 0) && !m3::passlog::drawStat(p.enc, (uint64_t)count, (uint32_t)instances)) return;
    drawIndexed(p, mode, count, type, (size_t)(uintptr_t)indices, baseVertex, (NSUInteger)instances, eb);
    encoded(p);
}

} // namespace

// =================================================================================================================
// Entry points
// =================================================================================================================
namespace gl {

void DrawArrays(GLenum mode, GLint first, GLsizei count) {
    M6_PROFILE(ticksEntry);
    gCounters.draws++;
    stats.draws++;
    if (__builtin_expect(!validMode(mode), 0)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glDrawArrays: unknown primitive mode");
    if (__builtin_expect(first < 0 || count < 0, 0)) return VSM_GL_ERROR(GL_INVALID_VALUE, "glDrawArrays: negative first or count");
    if (count == 0) {
        gCounters.skippedEmpty++;
        return;
    }
    stats.subDraws++;
    gCounters.subDraws++;
    m3::noteDraw(mode, first, count, true);
    Prepared p;
    if (!prepare(mode, &p)) return;
    if (__builtin_expect(m3::passlog::gOn, 0) && !m3::passlog::drawStat(p.enc, (uint64_t)count, 1)) return;
    if (needsList(mode, p.order, false)) {
        drawGenerated(p, mode, p.order, nullptr, 0, (size_t)first, (size_t)count, 0, 1);
    } else {
        [p.enc drawPrimitives:nativeType(mode) vertexStart:(NSUInteger)first vertexCount:(NSUInteger)count];
    }
    encoded(p);
}

// ---- any-mod pass: the other GL 4.1 draw calls --------------------------------------------

void DrawArraysInstanced(GLenum mode, GLint first, GLsizei count, GLsizei instancecount) {
    M6_PROFILE(ticksEntry);
    gCounters.draws++;
    stats.draws++;
    if (__builtin_expect(!validMode(mode), 0)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glDrawArraysInstanced: unknown primitive mode");
    if (first < 0 || count < 0 || instancecount < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glDrawArraysInstanced: negative first, count or instance count");
    if (count == 0 || instancecount == 0) {
        gCounters.skippedEmpty++;
        return;
    }
    stats.subDraws++;
    gCounters.subDraws++;
    m3::noteDraw(mode, first, count, instancecount == 1);
    Prepared p;
    if (!prepare(mode, &p)) return;
    if (needsList(mode, p.order, false)) {
        drawGenerated(p, mode, p.order, nullptr, 0, (size_t)first, (size_t)count, 0, (NSUInteger)instancecount);
    } else if (sBaseInstance) {
        [p.enc drawPrimitives:nativeType(mode) vertexStart:(NSUInteger)first vertexCount:(NSUInteger)count instanceCount:(NSUInteger)instancecount
                 baseInstance:sBaseInstance];
    } else {
        [p.enc drawPrimitives:nativeType(mode) vertexStart:(NSUInteger)first vertexCount:(NSUInteger)count instanceCount:(NSUInteger)instancecount];
    }
    encoded(p);
}

// ---- glDrawArraysIndirect / glDrawElementsIndirect (GL 4.0; glMultiDraw*Indirect is not in Apple's GL 4.1) --
// The command is read on the CPU (M1 storage is never written by the GPU) and drawn as the matching instanced
// draw with its base instance. Errors as Apple's (probe indirect.out): vertex array 0, no GL_DRAW_INDIRECT_BUFFER
// (client memory is not accepted), an offset not a multiple of 4, or a command past the end of the buffer:
// GL_INVALID_OPERATION. As Apple, a mapped indirect buffer is read without an error, and an offset whose wrapped
// end is in range but which itself is not (a negative pointer) draws nothing without an error.
static const uint8_t *indirectCommand(const void *indirect, size_t bytes) {
    if (g.vertexArray == 0) { VSM_GL_ERROR(GL_INVALID_OPERATION, "glDraw*Indirect: vertex array object 0 is bound"); return nullptr; }
    Buffer *b = g.buffers.get(g.drawIndirectBuffer);
    if (!b) { VSM_GL_ERROR(GL_INVALID_OPERATION, "glDraw*Indirect: no GL_DRAW_INDIRECT_BUFFER bound"); return nullptr; }
    const uintptr_t off = (uintptr_t)indirect;
    if (off & 3) { VSM_GL_ERROR(GL_INVALID_OPERATION, "glDraw*Indirect: the offset is not a multiple of 4"); return nullptr; }
    if (off + bytes > b->size) { VSM_GL_ERROR(GL_INVALID_OPERATION, "glDraw*Indirect: the command reads past the end of the buffer"); return nullptr; }
    if (off > b->size) return nullptr;
    const uint8_t *base = (const uint8_t *)m1::cpuContents(b, false);
    return base ? base + off : nullptr;
}

void DrawArraysIndirect(GLenum mode, const GLvoid *indirect) {
    if (!validMode(mode)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glDrawArraysIndirect: unknown primitive mode");
    const uint8_t *c = indirectCommand(indirect, 16);
    if (!c) return;
    uint32_t cmd[4]; // count, instanceCount, first, baseInstance
    memcpy(cmd, c, sizeof cmd);
    if (cmd[0] > (uint32_t)INT32_MAX || cmd[1] > (uint32_t)INT32_MAX || cmd[2] > (uint32_t)INT32_MAX) return; // nothing GL could draw
    sBaseInstance = cmd[3];
    DrawArraysInstanced(mode, (GLint)cmd[2], (GLsizei)cmd[0], (GLsizei)cmd[1]);
    sBaseInstance = 0;
}

void DrawElementsIndirect(GLenum mode, GLenum type, const GLvoid *indirect) {
    if (!validMode(mode)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glDrawElementsIndirect: unknown primitive mode");
    if (!indexSize(type)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glDrawElementsIndirect: index type is not UNSIGNED_BYTE, UNSIGNED_SHORT or UNSIGNED_INT");
    const uint8_t *c = indirectCommand(indirect, 20);
    if (!c) return;
    uint32_t cmd[5]; // count, instanceCount, firstIndex, baseVertex (signed), baseInstance
    memcpy(cmd, c, sizeof cmd);
    if (cmd[0] > (uint32_t)INT32_MAX || cmd[1] > (uint32_t)INT32_MAX) return;
    sBaseInstance = cmd[4];
    elementsCommon(mode, (GLsizei)cmd[0], type, (const GLvoid *)((uintptr_t)cmd[2] * indexSize(type)), (NSInteger)(int32_t)cmd[3], (GLsizei)cmd[1]);
    sBaseInstance = 0;
}

void DrawElementsInstancedBaseVertex(GLenum mode, GLsizei count, GLenum type, const GLvoid *indices, GLsizei instancecount, GLint basevertex) {
    elementsCommon(mode, count, type, indices, basevertex, instancecount);
}

// The range is a promise about the indices, not a constraint GL checks (Apple draws an index outside it without an
// error): only end < start is an error.
void DrawRangeElements(GLenum mode, GLuint start, GLuint end, GLsizei count, GLenum type, const GLvoid *indices) {
    if (end < start) return VSM_GL_ERROR(GL_INVALID_VALUE, "glDrawRangeElements: end < start");
    elementsCommon(mode, count, type, indices, 0, 1);
}

void DrawRangeElementsBaseVertex(GLenum mode, GLuint start, GLuint end, GLsizei count, GLenum type, const GLvoid *indices, GLint basevertex) {
    if (end < start) return VSM_GL_ERROR(GL_INVALID_VALUE, "glDrawRangeElementsBaseVertex: end < start");
    elementsCommon(mode, count, type, indices, basevertex, 1);
}

void MultiDrawArrays(GLenum mode, const GLint *first, const GLsizei *count, GLsizei drawcount) {
    if (drawcount < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glMultiDrawArrays: negative drawcount");
    if (!validMode(mode)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glMultiDrawArrays: unknown primitive mode");
    for (GLsizei i = 0; i < drawcount; i++)
        if (first[i] < 0 || count[i] < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glMultiDrawArrays: negative first or count");
    // GL: the same as one glDrawArrays per element (state does not change in between).
    for (GLsizei i = 0; i < drawcount; i++) DrawArrays(mode, first[i], count[i]);
}

void MultiDrawElementsBaseVertex(GLenum mode, const GLsizei *count, GLenum type, const GLvoid *const *indices, GLsizei drawcount, const GLint *basevertex) {
    if (drawcount < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glMultiDrawElementsBaseVertex: negative drawcount");
    if (!checkIndexed(mode, 0, type)) return;
    for (GLsizei i = 0; i < drawcount; i++)
        if (count[i] < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glMultiDrawElementsBaseVertex: negative count");
    for (GLsizei i = 0; i < drawcount; i++) elementsCommon(mode, count[i], type, indices[i], basevertex ? basevertex[i] : 0, 1);
}

void DrawElements(GLenum mode, GLsizei count, GLenum type, const GLvoid *indices) { elementsCommon(mode, count, type, indices, 0, 1); }

void DrawElementsBaseVertex(GLenum mode, GLsizei count, GLenum type, const GLvoid *indices, GLint basevertex) {
    elementsCommon(mode, count, type, indices, basevertex, 1);
}

void DrawElementsInstanced(GLenum mode, GLsizei count, GLenum type, const GLvoid *indices, GLsizei instancecount) {
    elementsCommon(mode, count, type, indices, 0, instancecount);
}

void MultiDrawElements(GLenum mode, const GLsizei *count, GLenum type, const GLvoid *const *indices, GLsizei drawcount) {
    M6_PROFILE(ticksEntry);
    gCounters.draws++;
    stats.draws++;
    if (__builtin_expect(drawcount < 0, 0)) return VSM_GL_ERROR(GL_INVALID_VALUE, "glMultiDrawElements: negative drawcount");
    if (!checkIndexed(mode, 0, type)) return;
    if (drawcount == 0) return;
    if (!count || !indices) return VSM_GL_ERROR(GL_INVALID_VALUE, "glMultiDrawElements: null count or indices array");
    size_t total = 0;
    for (GLsizei i = 0; i < drawcount; i++) {
        if (__builtin_expect(count[i] < 0, 0)) return VSM_GL_ERROR(GL_INVALID_VALUE, "glMultiDrawElements: negative count");
        total += (size_t)count[i];
    }
    Buffer *eb = elementBuffer();
    if (!eb) return;
    if (total == 0) {
        gCounters.skippedEmpty++;
        return;
    }
    stats.subDraws += (uint64_t)drawcount;
    gCounters.subDraws += (uint64_t)drawcount;
    m3::noteDraw(mode, 0, 0, false);
    Prepared p;
    if (!prepare(mode, &p)) return;
    if (__builtin_expect(m3::passlog::gOn, 0) && !m3::passlog::drawStat(p.enc, (uint64_t)total, 1)) return;
    const size_t es = indexSize(type);
    const bool flat = p.flat;
    const size_t ebSize = eb->size;
    const bool restartCase = restartOn() || mode == GL_TRIANGLE_STRIP || mode == GL_LINE_STRIP; // drawIndexed checks restart
    if (needsList(mode, p.order, true) || type == GL_UNSIGNED_BYTE || restartCase) {
        // Rare shapes (strips, fans, loops of any program; 8-bit indices): one draw per sub-draw through the general path.
        for (GLsizei i = 0; i < drawcount; i++)
            if (count[i] > 0) drawIndexed(p, mode, count[i], type, (size_t)(uintptr_t)indices[i], 0, 1, eb);
        encoded(p);
        return;
    }
    // The hot loop: list or native strip primitives, 16/32-bit indices. Rotated programs draw from M1's shadow, which
    // depends on the first index modulo the primitive size: asked again only when that phase changes.
    const MTLPrimitiveType pt = nativeType(mode);
    const MTLIndexType it = type == GL_UNSIGNED_INT ? MTLIndexTypeUInt32 : MTLIndexTypeUInt16;
    const IndexOrder order = flat ? IndexOrder::LastVertexFirst : IndexOrder::AsGiven;
    const size_t prim = (flat && mode == GL_TRIANGLES) ? 3 : (flat && mode == GL_LINES) ? 2 : 1;
    size_t phase = ~(size_t)0;
    size_t ibBase = 0;
    id<MTLBuffer> ib = nil;
    id<MTLRenderCommandEncoder> enc = p.enc;
    if (flat && prim > 1) gCounters.rotatedDraws++;
    // The Metal call through a cached IMP: about 7 % cheaper than a message send per sub-draw (measured).
    static Class impClass = nil;
    static DrawIndexedFn drawFn = nullptr;
    const SEL drawSel = @selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:);
    if (__builtin_expect(object_getClass(enc) != impClass, 0)) {
        impClass = object_getClass(enc);
        drawFn = (DrawIndexedFn)[(id)enc methodForSelector:drawSel];
    }
    M6_PROFILE(ticksMultiLoop);
    static const int reverse = getenv("VSM_GPU2_REVERSE") ? atoi(getenv("VSM_GPU2_REVERSE")) : 0; // measurement only
    for (GLsizei j = 0; j < drawcount; j++) {
        const GLsizei i = reverse ? drawcount - 1 - j : j;
        const NSUInteger n = (NSUInteger)count[i];
        if (!n) continue;
        const size_t off = (size_t)(uintptr_t)indices[i];
        if (__builtin_expect((off & (es - 1)) != 0 || off + n * es > ebSize, 0)) {
            drawIndexed(p, mode, count[i], type, off, 0, 1, eb); // misaligned copy or the out-of-range check
            continue;
        }
        const size_t ph = prim > 1 ? (off / es) % prim : 0;
        if (__builtin_expect(ph != phase, 0)) {
            phase = ph;
            M6_PROFILE(ticksIndexBuffer);
            ib = m1::indexBufferForDraw(eb, type, mode, order, off, nullptr, &ibBase);
            if (!ib) return;
        }
        drawFn(enc, drawSel, pt, n, it, ib, off + ibBase);
    }
    encoded(p);
}

} // namespace gl

#if VSM_M6_PROFILE
// Measurement build only: one line per frame into $VSM_M6_PROFILE_LOG (M6 time, index-buffer lookups including M1's
// rotated-shadow builds, the multi-draw loop, and M1's shadow counters, which this build reads from M1's private
// header for the measurement).
} // namespace vsm
#include "m1_buffers/m1_internal.h"
#include <stdio.h>
#include <stdlib.h>
namespace vsm {
namespace {
void profileFrame() {
    static FILE *f = nullptr;
    static bool opened = false;
    static uint64_t frame = 0, lastWall = 0;
    static m6::detail::Counters last{};
    static m1::detail::PoolStats lastM1{};
    if (!opened) {
        opened = true;
        if (const char *p = getenv("VSM_M6_PROFILE_LOG")) f = fopen(p, "w");
        if (f) fprintf(f, "frame\twall_us\tdraws\tsub_draws\tm6_us\tpass_us\tpipeline_us\tdynamic_us\ttextures_us\tbuffers_us\tuniforms_us\tindexbuf_us\tmultiloop_us\tshadow_indices\tshadow_full\tshadow_partial\tshadow_renames\trotated_draws\tgenerated_indices\n");
    }
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    auto us = [&](uint64_t t) { return (double)t * tb.numer / tb.denom / 1000.0; };
    const uint64_t now = mach_absolute_time();
    const m6::detail::Counters &c = gCounters;
    const m1::detail::PoolStats m1s = m1::detail::poolStats();
    if (f)
        fprintf(f, "%llu\t%.1f\t%llu\t%llu\t%.1f\t%.1f\t%.1f\t%.1f\t%.1f\t%.1f\t%.1f\t%.1f\t%.1f\t%llu\t%llu\t%llu\t%llu\t%llu\t%llu\n", (unsigned long long)frame, lastWall ? us(now - lastWall) : 0.0,
                (unsigned long long)(c.draws - last.draws), (unsigned long long)(c.subDraws - last.subDraws), us(c.ticksEntry - last.ticksEntry), us(c.ticksPass - last.ticksPass), us(c.ticksPipeline - last.ticksPipeline), us(c.ticksDynamic - last.ticksDynamic),
                us(c.ticksTextures - last.ticksTextures), us(c.ticksBuffers - last.ticksBuffers), us(c.ticksUniforms - last.ticksUniforms),
                us(c.ticksIndexBuffer - last.ticksIndexBuffer), us(c.ticksMultiLoop - last.ticksMultiLoop),
                (unsigned long long)(m1s.shadowIndicesWritten - lastM1.shadowIndicesWritten), (unsigned long long)(m1s.shadowFullBuilds - lastM1.shadowFullBuilds),
                (unsigned long long)(m1s.shadowPartialBuilds - lastM1.shadowPartialBuilds), (unsigned long long)(m1s.shadowRenames - lastM1.shadowRenames),
                (unsigned long long)(c.rotatedDraws - last.rotatedDraws), (unsigned long long)(c.generatedIndices - last.generatedIndices));
    if (f && (frame % 64) == 0) fflush(f);
    last = c;
    lastM1 = m1s;
    lastWall = now;
    frame++;
}
} // namespace
#endif

// =================================================================================================================
// Notifications
// =================================================================================================================
namespace m6 {
void onBufferDeleted(Buffer *) {
    // Nothing: the encoder cache holds MTLBuffer addresses that the command buffer keeps alive, never Buffer pointers.
}
void onVertexArrayDeleted(VertexArray *v) {
    if (S.flatVao == v) S.flatVao = nullptr; // the address may be reused by the next VAO
}
// CRASH 2026-12-21: TexRec compares (address, versions). A texture deleted and the next one created at the same
// address with the same versions (every world unload and reload) made the next draw skip the bind and sample the
// deleted texture (test_crash pattern 11: 40 of 40 rounds). Forget every slot that recorded it.
void onTextureDeleted(Texture *t) {
    for (TexRec &rec : S.tex)
        if (rec.t == t) rec.valid = false;
}
void onSamplerDeleted(Sampler *s) {
    for (TexRec &rec : S.tex)
        if (rec.s == s) rec.valid = false;
}
void onContextReset() {
    sConv.clear();
#if VSM_M6_PROFILE
    if (gCounters.draws) {
        const auto &c = gCounters;
        fprintf(stderr,
                "M6PROFILE draws %llu sub-draws %llu | skipped: no program %llu, no-op %llu, no pipeline %llu, error %llu, empty %llu | sets: pipeline %llu, "
                "vertex buffer %llu (+%llu offset only), texture %llu, sampler %llu, uniform buffer %llu | generated lists %llu (%llu indices), "
                "misaligned index copies %llu, rotated draws %llu | sampled attachments bound as is %llu, pass breaks %llu, retries %llu\n",
                (unsigned long long)c.draws, (unsigned long long)c.subDraws, (unsigned long long)c.skippedNoProgram, (unsigned long long)c.skippedNoOp,
                (unsigned long long)c.skippedNoPipeline, (unsigned long long)c.skippedError, (unsigned long long)c.skippedEmpty, (unsigned long long)c.pipelineSets,
                (unsigned long long)c.vertexBufferSets, (unsigned long long)c.vertexOffsetSets, (unsigned long long)c.textureSets, (unsigned long long)c.samplerSets,
                (unsigned long long)c.uniformBufferSets, (unsigned long long)c.generatedIndexDraws, (unsigned long long)c.generatedIndices,
                (unsigned long long)c.misalignedIndexCopies, (unsigned long long)c.rotatedDraws, (unsigned long long)c.feedbackBindAsIs,
                (unsigned long long)c.feedbackPassBreaks, (unsigned long long)c.passRetries);
    }
#endif
    S.enc.reset(~0ull);
    S.maskPso = nullptr;
    S.constMask = S.constIntMask = 0;
    S.flatVao = nullptr;
    S.program = nullptr;
    S.programLink = 0;
    S.refl = nullptr;
    memset(S.tex, 0, sizeof S.tex);
    S.feedbackSlots = 0;
    S.fullTexturesNext = true;
    S.constBuf = nil;
}
void onFrameEnded(Window *) {
#if VSM_M6_PROFILE
    profileFrame();
#endif
}
} // namespace m6

} // namespace vsm
