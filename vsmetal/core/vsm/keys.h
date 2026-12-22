// The keys that flow between modules. A pipeline state object is a function of exactly these four things:
//
//     program variant  (M4)  x  vertex layout  (core, from the VAO)  x  pass layout  (M3)  x  blend + masks  (core state)
//
// M5 owns the cache that maps the combined key to an MTLRenderPipelineState; this header fixes what each producer
// hands it.
//   * The program variant is identified by the MTLFunction objects m4::functions returns, NOT by (program name,
//     linkVersion): GL reuses a deleted program's name and the new program starts again at linkVersion 1. The
//     functions change at every relink and per integer-feed variant (M5 report section 1).
//   * The primitive topology class is not part of the key: with inputPrimitiveTopology left unspecified one pipeline
//     draws triangles, lines and points (only layered rendering would need it; M5 report section 5 item 4).
#pragma once
#import <Metal/Metal.h>
#include <stdint.h>
#include "vsm/context.h"

namespace vsm {

// ---- vertex layout (producer: core, vertexLayout(); consumers: M4 for the variant, M5 for the descriptor) --------
// GL-level description of the enabled attribute arrays of a VAO. It does not include buffer objects (rebinding a
// buffer is not a pipeline change) and it is interned: equal layouts get the same id for the life of the process.
struct VertexAttribLayout {
    uint8_t enabled;      // 0/1
    uint8_t size;         // 1..4
    uint8_t normalized;   // 0/1
    uint8_t integer;      // 0/1: glVertexAttribIPointer
    uint16_t type;        // GL_FLOAT, GL_UNSIGNED_BYTE, GL_INT_2_10_10_10_REV ...
    uint16_t divisor;     // 0 = per vertex, n = per n instances
    uint32_t stride;      // effective stride in bytes (the GL "0 = packed" already resolved); 16 when converted
    uint8_t bgra;         // size GL_BGRA (size is 4)
    uint8_t converted;    // a VertexConversion: Metal has no format for the data, M6 binds it converted to float4
    uint16_t pad;
};
// attribute data with no Metal vertex format (GL_FIXED, GL_DOUBLE, normalised 32-bit integers, the
// 2_10_10_10 types not normalised or with size GL_BGRA). M6 converts it on the CPU into a float4 stream (cached on
// the buffer's content version) with Apple's conversions; the pipeline reads Float4.
enum VertexConversion : uint8_t { VC_None = 0, VC_Float4 = 1 /* missing components 0, 0, 1 */, VC_Long = 2 /* L: 0, 0, 0 */ };
VertexConversion vertexConversion(const VertexAttrib &a);
// One element of `a` at `p` as four floats (missing components as the conversion says).
void convertVertexElement(const VertexAttrib &a, const uint8_t *p, float out[4]);
// GL's double -> float for vertex data (Apple: out of range -> +-FLT_MAX, float denormals -> 0).
float vertexDoubleToFloat(double d);
struct VertexLayout {
    uint32_t enabledMask;                        // bit i = attribute i enabled
    VertexAttribLayout attribs[kMaxVertexAttribs]; // zeroed where disabled
};
// The interned layout of a VAO. Cheap when the VAO's layoutVersion has not changed (one compare).
uint32_t vertexLayoutId(VertexArray *vao);
const VertexLayout &vertexLayout(uint32_t layoutId);
// Each enabled attribute gets its own Metal buffer slot (= its location), its descriptor offset is always 0, and the
// attribute's whole GL byte offset is applied as the buffer binding offset by M6 at draw time. So offsets and buffer
// objects are not part of the layout. (One VBO per attribute is the game's normal case; an interleaved buffer is
// simply bound at several slots with different offsets.)

// ---- pass layout (producer: M3; consumers: M4 for fragment output padding, M5 for the descriptor) ----------------
struct PassLayout {
    MTLPixelFormat color[kMaxColorAttachments]; // by GL draw-buffer index (fragment output location); Invalid = none
    MTLPixelFormat depth, stencil;              // Invalid = none. Depth32Float_Stencil8 appears in both.
    uint8_t colorCount;                         // highest used draw buffer + 1
    uint8_t alphaIsOneMask;                     // bit i: draw buffer i is an RGB-only GL format (alpha writes are masked)
    uint8_t sampleCount;                        // always 1 today
    uint8_t reserved;
    uint32_t id;                                // interned by M3: equal layouts have equal ids
};

// ---- blend and write masks (producer: core, blendKey(); consumer: M5) --------------------------------------------
// Hash-ready copy of the blend state for the draw buffers of the current pass. Rebuilt only when DIRTY_BLEND is set.
struct BlendKey {
    struct Target {
        uint8_t enabled;
        uint8_t writeMask;       // bit 0 R, 1 G, 2 B, 3 A (GL order)
        uint16_t srcRGB, dstRGB, srcAlpha, dstAlpha, eqRGB, eqAlpha; // GL enums
    } target[kMaxColorAttachments];
};
void blendKey(BlendKey *out, int colorCount);

// ---- logic operation (producer: M5 from GL_COLOR_LOGIC_OP and the pass formats; consumer: M4's variant) -----
// op = 0: no logic operation. kind[i] / bits[i]: vsm_logic_target of draw buffer i (vsm_shader.h, VSM_LINK_LOGIC_OP).
enum : uint8_t { LK_None = 0, LK_Unorm = 1, LK_Sint = 2, LK_Uint = 3 }; // = VSM_LOGIC_* (checked in m4_shaders/metal.mm)
struct LogicKey {
    uint32_t op;
    uint8_t kind[kMaxColorAttachments];
    uint8_t bits[kMaxColorAttachments][4];
};

// ---- primitive topology ------------------------------------------------------------------------------------------
inline MTLPrimitiveTopologyClass topologyClass(GLenum mode) {
    switch (mode) {
    case GL_POINTS: return MTLPrimitiveTopologyClassPoint;
    case GL_LINES: case GL_LINE_STRIP: case GL_LINE_LOOP: return MTLPrimitiveTopologyClassLine;
    default: return MTLPrimitiveTopologyClassTriangle;
    }
}

} // namespace vsm
