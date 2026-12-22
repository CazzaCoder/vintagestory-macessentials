// Numbers that several modules must agree on. The reasoning is in CONVENTIONS.md; change both together.
#pragma once
#import <Metal/Metal.h>
#include "vsm/gl.h"

namespace vsm {

// ---- Metal argument-table slots, the same in the vertex and the fragment stage -----------------------------------
// These match the translator when M4 links every program with
// vsm_link_options.uniform_buffer_slot = kSlotDefaultUniforms:
//   Vertex buffers:   GL attribute location i -> buffer slot i, vertex-descriptor layout i, attribute i   (0 .. 15)
//   Default uniforms: the stage's packed block of loose uniforms -> buffer slot kSlotDefaultUniforms       (16)
//   Uniform blocks:   named uniform block number k of the linked program (the translator's block index, NOT the GL
//                     binding point) -> buffer slot kSlotDefaultUniforms + 1 + k                           (17 .. 29)
//                     Which GL buffer is bound there is run-time state: g.uniformBufferBindings[binding of block k].
//   Backend private:  buffer slot kSlotBackendPrivate                                                      (30)
//   Textures:         sampler uniform number s of the linked program -> texture slot and sampler slot s (arrays use
//                     consecutive slots). Which GL texture unit feeds it is run-time state (glUniform1i).
constexpr int kSlotDefaultUniforms = 16;
constexpr int kSlotUniformBlockBase = kSlotDefaultUniforms + 1;
constexpr int kMaxProgramUniformBlocks = 13;    // slots 17..29
constexpr int kSlotBackendPrivate = 30;         // last valid Metal buffer index; M6-private per-draw data if ever needed
constexpr int kMaxProgramSamplers = 16;         // Metal allows 16 sampler states per stage

// ---- orientation and depth (CONVENTIONS.md sections 1-4) ---------------------------------------------------------
// Every vertex function ends with  position.y = -position.y;  position.z = (position.z + position.w) * 0.5;
// (SPIRV-Cross: flip_vert_y and fixup_clipspace). Because of the Y flip, GL's counter-clockwise front faces arrive
// clockwise:
constexpr MTLWinding kFrontFacingWinding = MTLWindingClockwise; // for GL_CCW, the only front face in use
inline MTLWinding frontFacingWindingFor(GLenum glFrontFace) { return glFrontFace == GL_CW ? MTLWindingCounterClockwise : MTLWindingClockwise; }
// glCullFace maps straight through: GL_BACK -> MTLCullModeBack, GL_FRONT -> MTLCullModeFront,
// GL_FRONT_AND_BACK -> nothing is rasterised (skip the draw for triangles).

// GL viewport and scissor rectangles are used as they are (origin = first row of the texture = GL's bottom row).

// ---- formats every module must agree on (CONVENTIONS.md section 7) -----------------------------------------------
constexpr MTLPixelFormat kDefaultColorFormat = MTLPixelFormatRGBA8Unorm;            // framebuffer 0 colour
constexpr MTLPixelFormat kDefaultDepthStencilFormat = MTLPixelFormatDepth32Float_Stencil8;
constexpr MTLPixelFormat kDefaultDepthOnlyFormat = MTLPixelFormatDepth32Float;
constexpr MTLPixelFormat kDrawablePixelFormat = MTLPixelFormatBGRA8Unorm;           // CAMetalLayer

// ---- provoking vertex (CONVENTIONS.md section 5) -----------------------------------------------------------------
// GL: last vertex of the primitive. Metal: first. Programs with flat inputs draw from an index buffer whose
// primitives are rotated so that GL's last vertex comes first: triangles (a, b, c) -> (c, a, b), lines (a, b) -> (b, a).
enum class IndexOrder : uint8_t { AsGiven = 0, LastVertexFirst = 1 };

} // namespace vsm
