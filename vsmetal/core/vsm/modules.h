// The interfaces between modules. Each namespace below is implemented by the module of that name, in its own
// folder; core/src/module_defaults.mm holds weak fail-safe definitions so the dylib links and runs while a module
// does not exist yet (same mechanism as the weak GL entry-point stubs).
//
// A module calls only what is declared here, in keys.h, device.h and context.h. If it needs something else from
// another module, it asks for it in its report; it does not reach into the other module's files.
//
// Call direction, to keep the dependency graph acyclic:
//
//     M6 draws ──> M3 (pass) ──> M2 (attachment textures), M7 (visibility buffer)
//        │──────> M4 (functions, reflection, uniforms)
//        │──────> M5 (pipeline + dynamic state) ──> M4 (functions for a variant), M3 (pass layout)
//        │──────> M1 (vertex/index/uniform buffers), M2 (textures + samplers for the program's samplers)
//     M7 readback ──> M3 (end pass, resolve source), M2 (texture storage)
//     M8 present  ──> M3 (end pass, framebuffer 0 textures)
//     M1, M2 never call M4, M5, M6.
#pragma once
#import <Metal/Metal.h>
#include "vsm/context.h"
#include "vsm/conventions.h"
#include "vsm/device.h"
#include "vsm/keys.h"

namespace vsm {

// =================================================================================================================
// M1  buffers
// =================================================================================================================
namespace m1 {
// The MTLBuffer holding the buffer's current contents, for binding as a vertex, uniform or (unrotated) index
// buffer in the open render pass. The contents start at b->mtlOffset in it (M1 sub-allocates small buffers from
// larger MTLBuffers): bind at b->mtlOffset + the GL offset. Marks the buffer used by the current command buffer.
// Returns nil if the buffer has no storage. A buffer that is currently mapped persistently is legal to draw from.
id<MTLBuffer> bufferForDraw(Buffer *b);

// The index buffer to draw `mode` primitives of index type `type` (GL_UNSIGNED_INT / GL_UNSIGNED_SHORT /
// GL_UNSIGNED_BYTE) with. For IndexOrder::AsGiven this is bufferForDraw(b). For IndexOrder::LastVertexFirst it is a
// shadow copy in which every primitive is rotated so GL's provoking (last) vertex comes first; byte offsets and
// counts are unchanged, so the caller draws with the same offset. `firstIndexOffset` is the byte offset of the
// draw's first index: primitives are counted from there, so the rotation depends on it modulo one primitive. M1
// keeps the shadows up to date with the buffer's contentVersion. GL_UNSIGNED_BYTE indices have no Metal type: the
// returned buffer then holds 16-bit indices and *widened is set (the caller doubles its offset). The indices start at
// *baseOffset in the returned buffer (b->mtlOffset for AsGiven, 0 for a shadow): draw at *baseOffset + the (doubled)
// GL offset. Returns nil if `b` has no storage.
id<MTLBuffer> indexBufferForDraw(Buffer *b, GLenum type, GLenum mode, IndexOrder order, size_t firstIndexOffset, bool *widened,
                                 size_t *baseOffset = nullptr);

// A scratch allocation valid until the current frame command buffer completes: `length` bytes with the given
// alignment out of a ring of shared-storage buffers. Used for per-draw uniform data and generated index buffers.
// Never returns nil for sane sizes (grows the ring).
// Contract (M1 report): `alignment` must be a power of two. The memory is CPU-writable shared storage that the GPU
// only reads; write it before encoding the command that reads it. Requests over 1 MB get dedicated storage.
// Measured: about 100 ns more per call than a bare ring + setVertexBufferOffset (M4 report section 5), so M4 uses
// set*Bytes up to 4 KB.
//
// THE GPU NEVER WRITES M1 STORAGE (buffers, index shadows, scratch): it is created shared and untracked, which is why
// CPU reads never wait and hazard tracking is off. A module that wants the GPU to write a GL buffer (an asynchronous
// glReadPixels into a GL_PIXEL_PACK_BUFFER by blit, transform feedback, ...) must first get a GPU-write interface
// from M1 (a write serial that MAP_READ and glGetBufferSubData wait on). Until then such readbacks are synchronous and
// copy into cpuContents(b, true).
//
// Buffer::mtl.length may be larger than Buffer::size (pool size classes, or a shared MTLBuffer the buffer is a part
// of): always use Buffer::size, and Buffer::mtlOffset for where the contents start.
struct Scratch { id<MTLBuffer> buffer; size_t offset; void *cpu; };
Scratch scratch(size_t length, size_t alignment);

// CPU address of the buffer's current contents (mtl.contents + mtlOffset), for modules that must read or write through a bound pixel buffer
// object (glReadPixels / glTexImage with GL_PIXEL_PACK_BUFFER / GL_PIXEL_UNPACK_BUFFER bound: the "pointer" argument
// is then a byte offset into that buffer). With forWrite, M1 first makes the storage safe to write (renames it if
// the GPU may still read it) and bumps contentVersion. null if the buffer has no storage.
void *cpuContents(Buffer *b, bool forWrite);
} // namespace m1

// =================================================================================================================
// M2  textures and samplers
// =================================================================================================================
namespace m2 {
// The texture object to bind for a sampler of the given kind. Usually t->mtl; a cached texture view when the
// sampler needs a different interpretation (alpha forced to one for RGB-only formats, a depth texture read as a
// colour sampler, level range clamps). Marks the texture used by the current command buffer. nil if incomplete.
// Int / Uint: isampler* / usampler*, which only integer textures of that signedness satisfy (GL leaves a
// mismatch undefined; the backend binds the fallback texture of the sampler's class, (0, 0, 0, 1), and logs once).
enum class SampleAs : uint8_t { Color, DepthCompare, Int, Uint };
// Completeness depends on the effective minification filter, which comes from the sampler object bound on the unit
// when there is one: M6 passes samplerOnUnit(unit) (null = the texture's own parameters). The two-argument form is
// the same with s == null and is kept for source compatibility.
id<MTLTexture> textureForSampling(Texture *t, Sampler *s, SampleAs how);
id<MTLTexture> textureForSampling(Texture *t, SampleAs how);

// The sampler state for sampling `t` on a unit where sampler object `s` is bound (s == null: the texture's own
// parameters). `how` decides whether the comparison function is set. Cached; cheap when nothing changed.
id<MTLSamplerState> samplerFor(Texture *t, Sampler *s, SampleAs how);

// The texture to use as a render-target attachment for (level, layer) of `t`, and the slice to set in the
// attachment descriptor. nil if the texture has no storage or the format cannot be rendered to.
// For 3D textures `slice` is the depth plane. Never cache `texture` across passes: re-specification, mip growth and
// the lazy BGRA/RGBA order swap replace t->mtl. `object` is the GL texture (null for
// framebuffer 0's images and when the producer does not know it).
struct AttachmentTarget {
    id<MTLTexture> texture; uint32_t level, slice; MTLPixelFormat format; bool alphaIsOne; int width, height;
    Texture *object = nullptr;
    // when set, the texture a render pass attaches instead of `texture` (a view of it in `format`, which then
    // differs from texture.pixelFormat: an sRGB texture with GL_FRAMEBUFFER_SRGB on). Everything else (hazards,
    // pending clears, blits, readbacks) uses `texture`, whose bytes are the raw GL values.
    id<MTLTexture> renderView = nil;
};
AttachmentTarget attachmentTarget(Texture *t, GLint level, GLint layer);

// What a texture will sample when nothing valid is bound (GL: incomplete texture samples as opaque black). M6 binds
// it with samplerFor(nullptr, nullptr, how) for every unit whose texture is missing or incomplete.
id<MTLTexture> fallbackTexture(GLenum samplerTarget, SampleAs how);

// GL's packed pixel types, for M7's glReadPixels. packedKindOf(type): 0 if `type` is not a packed colour type,
// else a kind whose word is packedBytes(kind) bytes with packedFields(kind) fields. packFields writes fields f[0..n-1]
// (GL's component order) with Apple's rounding; unpackFields reads them (normalised, or by value when integer).
// packedKindOfFormat: the kind of a Metal packed pixel format (its fields in R, G, B, A order), 0 if none.
// bits / srcBits: per field, the width of the unsigned normalised integer the value came from (0: a float), which
// decides Apple's narrowing rule (a narrower field keeps the top bits; formats.mm).
int packedKindOf(GLenum type);
int packedKindOfFormat(MTLPixelFormat f);
int packedBytes(int kind);
int packedFields(int kind);
void packFields(int kind, bool integer, const double f[4], const uint8_t srcBits[4], uint8_t *out);
void unpackFields(int kind, bool integer, const uint8_t *p, double f[4], uint8_t bits[4]);
} // namespace m2

// =================================================================================================================
// M3  framebuffers and render passes
// =================================================================================================================
namespace m3 {
// Why a pass is being ended (statistics, and later the load/store optimiser).
enum class EndReason : uint8_t { FramebufferChange, DrawBuffersChange, Readback, TextureUse, Upload, Present, Commit, Other };

// The render command encoder for the bound draw framebuffer, beginning a pass if none is open or if the open one
// no longer matches (different framebuffer, attachments, draw buffers). Pending clears are folded into the load
// actions. Returns nil if the framebuffer is incomplete (GL_INVALID_FRAMEBUFFER_OPERATION is set). When a new
// encoder was begun, g.dirty has DIRTY_ENCODER_ALL set so M5/M6 re-apply everything.
id<MTLRenderCommandEncoder> ensurePass();
// The open encoder or nil. Does not begin a pass.
id<MTLRenderCommandEncoder> openEncoder();
// Goes up by one each time a new encoder is begun, and after M3 has encoded its own clear draw into the open encoder
// (that draw overwrote the pipeline, depth-stencil state, viewport, scissor and cull mode). Modules that cache what
// they last set on the encoder (M4, M5, M6) compare it instead of the encoder pointer.
uint64_t passSerial();
// The layout of the pass ensurePass() returned (valid until the pass ends).
const PassLayout &passLayout();
// Size in pixels of the open pass's attachments (for scissor clamping).
void passSize(int *width, int *height);

// Ends the open render pass, if any. Clears recorded but not yet executed stay pending on their framebuffer.
void endPass(EndReason why);
// Must be called by any module before it reads `t` on the CPU, samples it in a draw, uploads into it or generates
// its mipmaps: ends the open pass if `t` is one of its attachments, so the contents are defined and no texture is
// read and written by the same pass, and executes a clear still owed to `t`. Cheap when `t` is not attached to the
// open pass. It may end the open pass: call it before ensurePass() for the draw, or call ensurePass() again after.
// Exception for sampling (M3 report section 2): a depth attachment of the open pass that no draw of the pass has
// written, sampled by a draw that does not write depth, is bound as it is WITHOUT calling willUseTexture.
void willUseTexture(Texture *t, EndReason why);
// How `t` is used by the open pass, so M6 can deal with a draw that samples a texture its own pass renders to
// (the game samples the scene depth texture while that texture is the depth attachment, with depth writes off).
// The rule M6 applies (M3 report section 2): Depth and nothing in this pass has written depth and this draw does
// not write depth -> bind as is; Depth after a depth-writing draw of this pass, Depth written by this draw (GL:
// undefined, logged once), or Color -> willUseTexture(t, TextureUse) before ensurePass(); None -> willUseTexture.
// "Has written depth" = a draw with depth test and depth mask on was encoded since passSerial() last changed.
enum class AttachmentUse : uint8_t { None, Color, Depth };
AttachmentUse openPassUse(Texture *t);
// Executes any clear that is still only recorded for `fb` (a clear nobody drew after still has to happen before a
// readback, a present, or sampling of an attachment).
void flushPendingClears(Framebuffer *fb);

// Framebuffer 0 of a window: creates or resizes w->color and w->depthStencil to w->fbWidth x w->fbHeight.
void ensureDefaultFramebuffer(Window *w);

// For readbacks: the colour texture (and level/slice) that glReadPixels reads for the current read framebuffer and
// its read buffer, after ending the pass and executing a clear still owed to that image. `front` is honoured for
// framebuffer 0 with GL_FRONT. Returns a nil texture AFTER SETTING THE GL ERROR: no framebuffer or incomplete ->
// GL_INVALID_FRAMEBUFFER_OPERATION; read buffer GL_NONE or nothing attached there -> GL_INVALID_OPERATION.
m2::AttachmentTarget readSource();
// The depth counterpart (glReadPixels with GL_DEPTH_COMPONENT): the read framebuffer's depth image (framebuffer 0:
// w->depthStencil), with any clear owed to it executed. Nil after setting the error: no framebuffer or incomplete ->
// GL_INVALID_FRAMEBUFFER_OPERATION; no depth image -> GL_INVALID_OPERATION. (The weak default returns nil without an
// error; callers fall back to resolving the attachment themselves.)
m2::AttachmentTarget readDepthSource();

// What the draw that is about to call ensurePass() is. M6 sets it in every draw entry point before prepare(); M3
// reads it only when that ensurePass() begins a pass, to prove that the pass's first draw overwrites every pixel of
// some targets (glDrawArrays(GL_TRIANGLES, 0, 3) with a program whose m4::Reflection::screenTriangle is set), whose
// load action is then "don't care". arrays = false for every other kind of draw.
struct DrawNote { GLenum mode; GLint first; GLsizei count; bool arrays; };
extern DrawNote gDrawNote;
inline void noteDraw(GLenum mode, GLint first, GLsizei count, bool arrays) { gDrawNote = DrawNote{mode, first, count, arrays}; }
} // namespace m3

// =================================================================================================================
// M4  shaders and uniforms
// =================================================================================================================
namespace m4 {
// What the rest of the backend needs to know about a linked program. M4 builds it at link time from the
// translator's reflection (vsm_reflection in translator/include/vsm_shader.h); the fields below are the subset
// other modules read, in backend terms. Pointers stay valid until the program is relinked or deleted, and
// Program::linkVersion changes when they do.
struct AttribInfo {
    uint8_t location;             // GL attribute location = Metal attribute index = vertex buffer slot
    uint8_t rows, columns;        // vec3: 3 x 1; mat4: 4 x 4 (uses `columns` consecutive locations)
    enum Base : uint8_t { Float, Int, UInt } base; // Int/UInt inputs need integer vertex formats (glVertexAttribIPointer)
};
struct SamplerInfo {
    uint8_t slot;                 // Metal texture slot and sampler slot of element 0 (same in every stage)
    uint8_t count;                // array size, 1 if not an array: uses slots slot .. slot + count - 1
    uint8_t stages;               // bit 0 vertex, bit 1 fragment
    m2::SampleAs how;             // DepthCompare for shadow samplers
    GLenum target;                // GL_TEXTURE_2D, GL_TEXTURE_CUBE_MAP, GL_TEXTURE_2D_ARRAY, GL_TEXTURE_3D
    const GLint *units;           // `count` current values of the sampler uniform = GL texture units (glUniform1i)
};
struct UniformBlockInfo {
    uint8_t slot;                 // Metal buffer slot (kSlotUniformBlockBase + block index)
    uint8_t stages;
    uint32_t size;                // bytes the shader reads (std140 data size)
    const GLuint *binding;        // current GL binding point of the block (glUniformBlockBinding); index into
                                  //   g.uniformBufferBindings
};
struct Reflection {
    const AttribInfo *attribs; int attribCount;
    uint32_t attribMask;          // locations the vertex function reads
    const SamplerInfo *samplers; int samplerCount;
    const UniformBlockInfo *blocks; int blockCount;
    bool flatMayDiffer;           // a flat varying depends on per-vertex data (translator: VSM_PROG_FLAT_MAY_DIFFER):
                                  //   the draw must use IndexOrder::LastVertexFirst (CONVENTIONS.md section 5)
    bool writesFragDepth;
    bool usesDiscard;
    uint8_t fragmentOutputMask;   // colour locations the fragment function writes
    // Union of vsm_varying::flat_attrib_mask over the flat varyings the fragment stage reads: the attribute locations
    // the flat values depend on. If every one of them is per-instance (divisor > 0) or constant (not enabled) in the
    // current vertex layout, and !flatUsesVertexId, nothing varies inside a primitive and M6 may draw AsGiven even
    // when flatMayDiffer is set (translator report section 6.7).
    uint32_t flatAttribMask;
    bool flatUsesVertexId;
    // The vertex function's gl_Position is provably the screen-covering triangle of gl_VertexID 0, 1, 2 (the
    // idiom `x = -1 + ((id & 1) << 2), y = -1 + ((id & 2) << 1), gl_Position = vec4(x, y, 0, 1)`, recognised by
    // m4_shaders/screentri.mm): glDrawArrays(GL_TRIANGLES, 0, 3) with it covers every pixel of the viewport.
    // M3 uses it to give such a pass's first draw's targets a don't-care load action.
    bool screenTriangle;
    // The fragment stage reads gl_PointCoord (translator VSM_PROG_USES_POINT_COORD): a GL_POINTS draw binds the point
    // state for the fragment stage too.
    bool usesPointCoord;
};
// null = the program cannot be drawn with (not linked, or its translation failed): the draw is skipped.
const Reflection *reflection(Program *p);

// The Metal functions for this program. The vertex function depends on the vertex layout only through "integer
// feeds": 32-bit integer data (GL_INT / GL_UNSIGNED_INT, not normalised, set with glVertexAttribPointer) feeding a
// float input, which Metal does not convert and the translator handles by linking a variant
// (vsm_link_options.attrib_feeds). M4 derives the feeds from the layout, caches the variants and returns an id
// for the pair that M5 uses in its pipeline key. `pass` is there for future per-attachment output typing; today the
// translator pads every fragment output to four components, so it does not create variants.
// Returns nil functions while a variant is still compiling only if `allowAsync`; otherwise it blocks. Also returns
// nil functions when Metal rejected the program or the variant (logged once by M4): the caller skips the draw.
struct Functions { id<MTLFunction> vertex, fragment; uint32_t variantId; };
// `points`: the draw is GL_POINTS. The result is then the point variant (VSM_LINK_POINTS), whose functions
// read the point state M6 binds at kSlotBackendPrivate in both stages (m6 pointState).
// `logic`: non-null with op != 0 when GL_COLOR_LOGIC_OP applies to an attachment: the fragment function
// is then the logic-op variant's (VSM_LINK_LOGIC_OP), which reads the attachments it applies to.
Functions functions(Program *p, uint32_t vertexLayoutId, const PassLayout &pass, bool allowAsync, bool points = false,
                    const LogicKey *logic = nullptr);

// Binds the program's loose-uniform data for the next draw on `enc`: for each stage that has a block, makes the
// current contents visible at buffer slot kSlotDefaultUniforms if they changed since they were last bound on this
// encoder, or if `force` (new encoder or new program).
void bindUniforms(Program *p, id<MTLRenderCommandEncoder> enc, bool force);

// Where the shader disk cache lives (vsm_set_shader_cache_dir): a directory, "" = no disk cache, null = the default
// ($VSMETAL_SHADER_CACHE, else ~/Library/Caches/vsmetal/shaders). Takes effect at the next compile or link.
void setCacheDirectory(const char *dirOrNull);

// varying trim on or off (vsm_set_diagnostic("trim_varyings", on); env VSMETAL_TRIM_VARYINGS=0 turns it off).
// Takes effect at the next glLinkProgram; a switch for bisecting a picture problem.
void setTrimVaryings(bool on);
} // namespace m4

// =================================================================================================================
// M5  state to pipeline objects
// =================================================================================================================
// Call order for a draw (M6):
//     m3::ensurePass()  ->  m5::drawIsNoOp(mode)  ->  m5::pipelineForDraw(class)  ->  setRenderPipelineState
//     ->  m5::applyDynamicState(enc)  ->  vertex buffers (m1::bufferForDraw; constantAttribute() at the slots
//     constantInputMask() reports)  ->  m4::bindUniforms  ->  textures, samplers, uniform blocks  ->  draw
// Sampled-texture checks that may end the pass (m3::willUseTexture) come BEFORE ensurePass. drawIsNoOp uses the open
// pass's size. M5 reads neither DIRTY_PROGRAM nor DIRTY_VAO (it compares program, link version, layout id and pass
// layout id itself), so M6 may clear those bits whenever it likes. The pipeline does not depend on the topology:
// one pipelineForDraw per glMultiDrawElements is enough.
namespace m5 {
// The pipeline state for drawing `topology` primitives with the current program, VAO, pass and blend state.
// nil = cannot draw (skip the draw; the reason has been logged once).
id<MTLRenderPipelineState> pipelineForDraw(MTLPrimitiveTopologyClass topology);
// Applies depth-stencil state, stencil reference, cull mode, winding, fill mode, viewport and scissor to `enc` for
// whatever DIRTY_* bits are set, and clears those bits.
void applyDynamicState(id<MTLRenderCommandEncoder> enc);
// The buffer and offset M6 binds at the slot of a vertex input the shader reads but the vertex array does not
// enable. It holds GL's default generic attribute (0, 0, 0, 1) in the representation of `base`; the pipeline's
// vertex descriptor uses MTLVertexStepFunctionConstant for that slot.
id<MTLBuffer> constantAttribute(m4::AttribInfo::Base base, size_t *offset);
// True if the current state makes the draw a no-op that must be skipped rather than encoded: GL_RASTERIZER_DISCARD;
// triangles with cull GL_FRONT_AND_BACK, with polygon mode GL_POINT (unsupported, logged), or with a zero-area
// viewport; any primitive with the scissor test on and an empty box or one entirely outside the open pass.
// Colour-masked draws are NOT no-ops: the game's occlusion-query draws are exactly that (all colour writes off,
// depth writes off, GL_SAMPLES_PASSED active), and they must be encoded so the samples are counted.
bool drawIsNoOp(GLenum mode);
// The vertex buffer slots of the current pipeline (the one pipelineForDraw last returned) that use the constant
// step function, i.e. inputs the shader reads but the VAO does not enable. *intMask (may be null) gets the subset
// that is an int or uint input. M6 binds constantAttribute(base, &off) at exactly these slots.
uint32_t constantInputMask(uint32_t *intMask);
} // namespace m5

// =================================================================================================================
// M7  queries and readback
// =================================================================================================================
namespace m7 {
// Called by M3 for every pass it begins: attaches the visibility result buffer to the descriptor (always, so a
// query can begin mid-pass), and after the encoder exists re-arms the active query's visibility mode and offset.
void configurePass(MTLRenderPassDescriptor *desc);
void passBegan(id<MTLRenderCommandEncoder> enc);
// Called by M3 when a pass ends, BEFORE endEncoding (M7 may still set the visibility mode), so a query spanning
// several passes can accumulate. It does not touch the encoder's other state.
void passEnded();
// Reads framebuffer 0 of `w` (the back buffer) as RGBA8, bottom row first, width*height*4 bytes. Used by the
// replayer and by tests. Returns 0 on success.
int readDefaultFramebuffer(Window *w, int width, int height, uint8_t *rgba);
} // namespace m7

// =================================================================================================================
// M8  presentation and windows  (the exported vsm_window_* / vsm_swap_buffers / vsm_make_current functions)
// =================================================================================================================
namespace m8 {
// Core calls these from the exported functions after it has done the bookkeeping that is not presentation
// (finding or creating the Window record, switching g.current, counting the frame, draining deferred work).
int attach(Window *w, const VsmWindowDesc *desc);   // create the CAMetalLayer, size fb0; 0 on success
void detach(Window *w);
void present(Window *w);                            // copy w->color to the drawable (flipped), keep `front`, commit
void setSwapInterval(Window *w, int interval);
void setBackingScale(Window *w, double scale);
// vsm_window_get_framebuffer_size: fb0's size and the layer's contentsScale (weak default: fbWidth/fbHeight, 1).
void framebufferSize(Window *w, int32_t *width, int32_t *height, double *contentsScale);
void setColorspace(const char *mode);                // vsm_set_colorspace (before the first attach)
int copyPresentIntervals(double *out, int max);     // vsm_copy_present_intervals (weak default: 0)
} // namespace m8

// =================================================================================================================
// Notifications. Core calls hooks::* (core/src/hooks.mm), which fans out to every module's on* function below.
// Each on* has a weak no-op default; a module defines the ones it needs.
// =================================================================================================================
namespace hooks {
void bufferDeleted(Buffer *b);            // the name was deleted; the object may live on inside a VAO
void textureDeleted(Texture *t);
void samplerDeleted(Sampler *s);
void framebufferDeleted(Framebuffer *f);
void vertexArrayDeleted(VertexArray *v);
void queryDeleted(Query *q);
void contextReset();                      // vsm_context_init / vsm_context_shutdown dropped every object
void windowResized(Window *w);            // fbWidth / fbHeight changed
void frameEnded(Window *w);               // after present: ring buffers advance, deferred frees run
} // namespace hooks

namespace m1 { void onBufferDeleted(Buffer *b); void onContextReset(); void onFrameEnded(Window *w); }
namespace m2 { void onTextureDeleted(Texture *t); void onSamplerDeleted(Sampler *s); void onContextReset(); void onFrameEnded(Window *w); }
namespace m3 { void onTextureDeleted(Texture *t); void onFramebufferDeleted(Framebuffer *f); void onWindowResized(Window *w); void onContextReset(); void onFrameEnded(Window *w); }
namespace m4 { void onProgramUnbound(Program *p); /* was current with deleteRequested set: finish the delete */ void onContextReset(); void onFrameEnded(Window *w); }
namespace m5 { void onContextReset(); void onFrameEnded(Window *w); }
namespace m6 { void onBufferDeleted(Buffer *b); void onVertexArrayDeleted(VertexArray *v); void onTextureDeleted(Texture *t); void onSamplerDeleted(Sampler *s); void onContextReset(); void onFrameEnded(Window *w); }
namespace m7 { void onQueryDeleted(Query *q); void onContextReset(); void onFrameEnded(Window *w); }
namespace m8 { void onWindowResized(Window *w); void onContextReset(); }

} // namespace vsm
