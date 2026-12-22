// M5 internals shared by pipeline.mm, dynamic.mm and the M5 tests. Nothing outside m5_pipeline/ includes this.
//
// Two caches sit behind pipelineForDraw():
//   L1  "what GL said"  : (vertex function, fragment function, vertex layout id, pass layout id, BlendKey,
//                          effective alpha-to-coverage/one)                       -> Entry*
//   L2  "what Metal gets": PipelineDesc, the canonical descriptor content (only the attributes the vertex function
//                          reads, resolved colour attachments after the alphaIsOne / unwritten-output / integer-format
//                          rules)                                                 -> Entry (owns the pipeline state)
// Different GL states that produce the same Metal descriptor (blend funcs of a draw buffer the shader does not write,
// strides of attributes the program does not read, ...) share one MTLRenderPipelineState, so the slow creation
// (19-50 ms cold) happens once per distinct descriptor. In front of L1 a one-entry check returns the previous
// pipeline when program, link, layout, pass and blend are unchanged.
//
// Functions, not (program name, linkVersion, variantId), identify the program part of the key: GL names are
// reused after delete and a fresh program starts at the same linkVersion, so a name-based key can return the
// pipeline of a deleted program. Every Entry retains its two MTLFunction objects, which keeps the pointers in the
// keys unique for as long as the entry exists.
#pragma once
#import <Metal/Metal.h>
#include <stdint.h>
#include <vector>
#include "vsm/modules.h"

namespace vsm {
namespace m5i {

// ---- vertex formats ------------------------------------------------------------------------------------------------
// The Metal vertex format for GL attribute data `a` feeding a shader input of base type `base`. Invalid when there is
// none; *why then names the combination. Rules (CONVENTIONS.md section 6, plus what Metal accepts, measured):
//   float input:   FLOAT, HALF_FLOAT; (UNSIGNED_)BYTE / SHORT normalised or not (Metal converts); (UNSIGNED_)INT not
//                  normalised -> Int/UInt formats (M4 links the integer-feed variant); INT_2_10_10_10_REV and
//                  UNSIGNED_INT_2_10_10_10_REV normalised; UNSIGNED_INT_10F_11F_11F_REV (size 3).
//   int input:     BYTE, SHORT, INT; UNSIGNED_INT as Int (same bits: Metal refuses UInt formats for int inputs).
//   uint input:    UNSIGNED_BYTE, UNSIGNED_SHORT, UNSIGNED_INT; INT as UInt (same bits).
//   8/16-bit data of the other signedness into an integer input: the data's own format; M4 links a variant that
//   declares the input with the data's signedness and converts.
//   GL_BGRA normalised bytes -> UChar4Normalized_BGRA; data core marks `converted` (GL_DOUBLE, GL_FIXED,
//   normalised 32-bit integers, the 2_10_10_10 types not normalised or with size GL_BGRA, glVertexAttribLPointer)
//   -> Float4, M6 binding the converted stream.
MTLVertexFormat vertexFormat(const VertexAttribLayout &a, m4::AttribInfo::Base base, char *why, size_t whyLen);
int vertexFormatSize(MTLVertexFormat f); // bytes one element occupies

// ---- canonical pipeline description (L2 key) -----------------------------------------------------------------------
struct AttrDesc {           // per attribute location = vertex buffer slot
    uint16_t format;        // MTLVertexFormat
    uint8_t step;           // MTLVertexStepFunction
    uint8_t constantBase;   // for step == Constant: m4::AttribInfo::Base (which constantAttribute() M6 binds)
    uint32_t stride;
    uint32_t rate;
};
struct ColorDesc {
    uint16_t format;        // MTLPixelFormat; 0 = no attachment
    uint8_t writeMask;      // MTLColorWriteMask
    uint8_t blend;          // 0/1
    uint8_t srcRGB, dstRGB, srcA, dstA, opRGB, opA; // MTLBlendFactor / MTLBlendOperation (zero when blend == 0)
};
struct PipelineDesc {       // memcmp-able: always memset to 0 before filling
    void *vertexFn, *fragmentFn;
    uint32_t attrMask;      // locations present in the vertex descriptor
    uint32_t constantMask;  // of those, the ones with MTLVertexStepFunctionConstant (shader reads, array disabled)
    AttrDesc attr[kMaxVertexAttribs];
    ColorDesc color[kMaxColorAttachments];
    uint16_t depthFormat, stencilFormat;
    uint8_t sampleCount, alphaToCoverage, alphaToOne, reserved;
};

// Fills `out` from the inputs. Returns false (and *why) when a vertex input cannot be fed.
bool describe(const m4::Reflection &r, id<MTLFunction> vfn, id<MTLFunction> ffn, const VertexLayout &layout,
              const PassLayout &pass, const BlendKey &blend, bool alphaToCoverage, bool alphaToOne, PipelineDesc *out,
              char *why, size_t whyLen);
// The descriptor `d` stands for (for tests and for creation).
MTLRenderPipelineDescriptor *descriptorFor(const PipelineDesc &d, id<MTLFunction> vfn, id<MTLFunction> ffn);
bool usesBlendConstant(const PipelineDesc &d);
bool formatCanBlend(MTLPixelFormat f);
bool formatIsInteger(MTLPixelFormat f);

// A cache entry: one Metal pipeline (nil = creation failed; logged once, never retried until the context resets).
struct Entry {
    PipelineDesc desc;
    id<MTLRenderPipelineState> pso = nil;
    id<MTLFunction> vfn = nil, ffn = nil; // keep desc.vertexFn / fragmentFn unique while the entry lives
    uint64_t lastUsedFrame = 0;
    bool usesBlendColor = false;
    double createMs = 0;
};

// The full slow path, with explicit inputs (pipelineForDraw gathers them from g, M3 and M4). Tests call it with
// fake pass layouts and blend keys.
Entry *lookup(const m4::Reflection &r, const m4::Functions &f, uint32_t layoutId, const PassLayout &pass,
              const BlendKey &blend, bool alphaToCoverage, bool alphaToOne);

// The entry the last pipelineForDraw returned (null if it returned nil without one). For applyDynamicState: blend
// colour is set only when that pipeline reads it.
Entry *currentEntry();
MTLPrimitiveTopologyClass currentTopology();

// ---- depth-stencil -------------------------------------------------------------------------------------------------
// 61-bit canonical key of the depth-stencil state for the current GL state in a pass with layout `pass`.
uint64_t depthStencilKey(const PassLayout &pass);
id<MTLDepthStencilState> depthStencilFor(uint64_t key);

// Scissor rectangle for the current GL state in a pass of w x h. Returns false if it is empty.
bool scissorRect(int w, int h, MTLScissorRect *out);

// ---- counters (tests, report) --------------------------------------------------------------------------------------
struct Counters {
    uint64_t calls = 0, fastHits = 0, slowPaths = 0, l1Hits = 0, l2Hits = 0, created = 0, failed = 0, pruned = 0;
    uint64_t dsCreated = 0, dsSets = 0, dynamicApplies = 0;
    double createMsTotal = 0, createMsMax = 0;
};
extern Counters gCounters;
size_t l1Size();
size_t l2Size();
size_t dsSize();
void entries(std::vector<const Entry *> *out); // every L2 entry (diagnostics)
void dropCaches();                 // onContextReset
void resetDynamicState();          // onContextReset: forget what was set on encoders, drop depth-stencil states
void pruneUnused(uint64_t olderThanFrames);
extern uint64_t gFrame;

} // namespace m5i

// Proposed addition to modules.h (defined in pipeline.mm): the vertex-buffer slots of the
// pipeline the last pipelineForDraw returned that use MTLVertexStepFunctionConstant, i.e. where M6 binds
// constantAttribute(). Bit i = slot i; *intMask (if not null) gets the slots whose input is an integer type.
namespace m5 {
uint32_t constantInputMask(uint32_t *intMask);
}
} // namespace vsm
