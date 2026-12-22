// vsm_shader: GLSL 3.30 (as the game hands it to OpenGL) -> Metal Shading Language, plus the reflection the
// Metal backend needs to emulate glCompileShader, glLinkProgram, glGetUniformLocation, glUniform*, and friends.
//
// Pipeline: glslang ("relaxed Vulkan rules": loose uniforms are packed into one std140 block per stage) -> SPIR-V
// -> SPIRV-Cross -> MSL. Conventions are documented in ("Conventions") and summarised here:
//   * Depth: gl_Position.z is remapped after main() returns, z' = (z + w) / 2, so shaders that read or edit
//     gl_Position in GL clip space (the game's depth bias) behave as on GL. Depth textures hold GL window depth.
//   * Y: gl_Position.y is negated after main() (unless VSM_LINK_NO_Y_FLIP). Every render target, the default
//     framebuffer's stand-in included, therefore keeps OpenGL's row order in memory (row 0 = bottom of the image).
//     gl_FragCoord, texelFetch, dFdy, viewport and scissor rectangles, glReadPixels and texture uploads need no
//     adjustment. The backend flips once, when it copies the final image to the drawable, and it must swap the
//     front-face winding (GL_CCW -> MTLWindingClockwise).
//   * Buffers: the packed loose-uniform block of a stage is Metal buffer index `uniform_buffer_slot`, named
//     uniform blocks follow at `uniform_buffer_slot + 1 + block index`, shader storage blocks after those. Vertex
//     buffers are the backend's to place at higher indices.
//   * Textures: each sampler uniform that reachable code reads has one `slot`, used as texture index and sampler
//     index (arrays: slot..slot+n-1) in every stage that reads it. Which GL texture unit feeds a slot is run-time
//     state (glUniform1i). Shadow samplers are declared as ordinary textures and cast where they are compared, so
//     one Metal texture serves a sampler2DShadow and a sampler2D; the sampler state needs the compare function.
//   * "Active" follows Apple's GL: a uniform is active (has a location) when any function names it, called or
//     not, or when it has an initialiser. The engine asks for every uniform name it finds in the source text;
//     anything else gets -1 and glUniform*(-1, ...) is ignored.
#ifndef VSM_SHADER_H
#define VSM_SHADER_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define VSM_SHADER_VERSION 3   // bump when generated MSL or the reflection layout changes: part of the cache key
                               // 2 (2026-12-20): bool uniforms reported as GL_BOOL*, feeds for integer inputs

enum { VSM_STAGE_VERTEX = 0, VSM_STAGE_FRAGMENT = 1, VSM_STAGE_COUNT = 2 };

typedef struct vsm_shader vsm_shader;
typedef struct vsm_program vsm_program;

// Call once per process before anything else (thread-safe afterwards: objects are independent).
void vsm_init(void);
void vsm_shutdown(void);

// ---------------------------------------------------------------------------------------------------------------
// glCompileShader
// ---------------------------------------------------------------------------------------------------------------

// `source` is the text given to glShaderSource (all strings concatenated). Always returns an object; check
// vsm_shader_ok(). The info log uses the "ERROR: 0:<line>: ..." form GL drivers use.
vsm_shader *vsm_shader_compile(int stage, const char *source, size_t length);
int vsm_shader_ok(const vsm_shader *);
const char *vsm_shader_log(const vsm_shader *);
int vsm_shader_stage(const vsm_shader *);
const uint32_t *vsm_shader_spirv(const vsm_shader *, size_t *word_count);   // for debugging
void vsm_shader_free(vsm_shader *);

// ---------------------------------------------------------------------------------------------------------------
// glLinkProgram
// ---------------------------------------------------------------------------------------------------------------

typedef struct vsm_name_binding { const char *name; int32_t location; } vsm_name_binding;

// How a vertex shader input is fed. Metal converts normalised and 8/16-bit integer vertex formats to float by
// itself; 32-bit integer data bound to a float input (glVertexAttribPointer with GL_INT/GL_UNSIGNED_INT,
// normalized = false) is not converted, so the shader must declare the input as an integer and convert. Metal also
// refuses 8/16-bit formats of the other signedness for an integer input (UChar into `int`, Short into `uint`): a
// feed of the data's signedness on an int/uint input declares it that way and converts (int(uint): zero-extension;
// uint(int): the sign-extended bits), which is GL's value. A feed equal to the input's own signedness is ignored.
enum { VSM_ATTRIB_FEED_NATIVE = 0, VSM_ATTRIB_FEED_SINT = 1, VSM_ATTRIB_FEED_UINT = 2 };
typedef struct vsm_attrib_feed { int32_t location; int32_t feed; } vsm_attrib_feed;

enum {
    VSM_LINK_NO_Y_FLIP        = 1u << 0,  // do not negate gl_Position.y ( before using)
    VSM_LINK_KEEP_DEAD_OUTPUTS = 1u << 1, // keep vertex outputs the fragment stage never reads
    VSM_LINK_LENIENT_VARYINGS = 1u << 2,  // fragment input never written by the vertex stage: read zero instead
                                          // of failing the link the way Apple's GL does
    // The point-primitive variant: for draws with GL_POINTS. Both stages read a float4 at buffer index
    // `point_buffer_slot`: x = glPointSize's size, y = non-zero when GL_PROGRAM_POINT_SIZE is enabled, z = non-zero
    // for GL_POINT_SPRITE_COORD_ORIGIN = GL_UPPER_LEFT. The vertex function always writes [[point_size]]:
    //     clamp(round(y && the shader writes gl_PointSize ? gl_PointSize : x), 1, 64)
    // (Apple's GL 4.1 on this Mac rounds the size to the nearest integer, halves up, and clamps to its range 1..64;
    // the backend passes x = 1 when program point size is on and the shader does not write gl_PointSize, which is
    // what Apple draws). The fragment function's gl_PointCoord gets GL's origin: Metal's point_coord runs from the
    // first row of the target, which is GL's bottom row here (Y flip), so UPPER_LEFT is 1 - y.
    // Without this flag, a point draw gets Metal's default size and an unadjusted gl_PointCoord.
    VSM_LINK_POINTS           = 1u << 3,
    VSM_LINK_TRIM_VARYINGS    = 1u << 4,  // drop vertex-output components the fragment stage never reads, and
                                          // outputs that copy a uniform (read from the uniform instead); exact. May set
                                          // VSM_PROG_FS_READS_VS_BLOCK
    // The logic-op variant: glLogicOp(logic_op) with GL_COLOR_LOGIC_OP enabled. For each fragment output
    // location i with logic_targets[i].kind != NONE, the fragment function reads the attachment's current value
    // (framebuffer fetch, [[color(i)]]), converts the output and that value to the attachment's fixed-point bits
    // (unorm: rint(saturate(v) * (2^b - 1)) per channel, b = bits[c]; integer: the value's low b bits), applies the
    // operation and writes the result (blending must be off for those attachments). Float attachments: NONE (GL
    // ignores the logic op for them).
    VSM_LINK_LOGIC_OP         = 1u << 5,
};
enum { VSM_LOGIC_NONE = 0, VSM_LOGIC_UNORM = 1, VSM_LOGIC_SINT = 2, VSM_LOGIC_UINT = 3 };
typedef struct vsm_logic_target { uint8_t kind; uint8_t bits[4]; } vsm_logic_target;

typedef struct vsm_link_options {
    const vsm_name_binding *attrib_bindings;     // glBindAttribLocation
    int32_t attrib_binding_count;
    const vsm_name_binding *frag_data_bindings;  // glBindFragDataLocation
    int32_t frag_data_binding_count;
    const vsm_attrib_feed *attrib_feeds;         // per-location integer feeds (part of the pipeline variant key)
    int32_t attrib_feed_count;
    uint32_t flags;
    uint32_t msl_version;          // e.g. 20400 for MSL 2.4; 0 = default (2.4, macOS 12)
    int32_t uniform_buffer_slot;   // Metal buffer index of the packed loose-uniform block; default 0
    int32_t point_buffer_slot;     // VSM_LINK_POINTS: Metal buffer index of the point state (both stages)
    uint32_t logic_op;             // VSM_LINK_LOGIC_OP: GL_CLEAR .. GL_SET
    vsm_logic_target logic_targets[8]; // VSM_LINK_LOGIC_OP: by fragment output location
} vsm_link_options;

// Either shader may be NULL or failed: the link then fails with GL's message. Always returns an object.
vsm_program *vsm_program_link(const vsm_shader *vertex, const vsm_shader *fragment, const vsm_link_options *options);
int vsm_program_ok(const vsm_program *);
const char *vsm_program_log(const vsm_program *);
void vsm_program_free(vsm_program *);

// Generated code. The entry point of each stage's source is vsm_program_entry_point() ("main0").
const char *vsm_program_msl(const vsm_program *, int stage, size_t *length);
const char *vsm_program_entry_point(const vsm_program *, int stage);

// ---------------------------------------------------------------------------------------------------------------
// Reflection
// ---------------------------------------------------------------------------------------------------------------

enum { VSM_BASE_FLOAT = 0, VSM_BASE_INT = 1, VSM_BASE_UINT = 2, VSM_BASE_BOOL = 3 };
enum { VSM_TEX_2D = 0, VSM_TEX_3D = 1, VSM_TEX_CUBE = 2, VSM_TEX_2D_ARRAY = 3, VSM_TEX_CUBE_ARRAY = 4,
       VSM_TEX_1D = 5, VSM_TEX_BUFFER = 6, VSM_TEX_2D_MS = 7, VSM_TEX_2D_MS_ARRAY = 8 };
enum { VSM_INTERP_SMOOTH = 0, VSM_INTERP_FLAT = 1, VSM_INTERP_NOPERSPECTIVE = 2 };

// One active uniform, as glGetActiveUniform enumerates them: loose uniforms (block_index = -1), members of named
// uniform blocks (block_index >= 0, location = -1), and samplers (sampler_index >= 0).
typedef struct vsm_uniform {
    const char *name;        // "u", "arr[0]" for arrays, "s.member" for struct members
    uint32_t gl_type;        // GL_FLOAT_VEC3, GL_SAMPLER_2D_SHADOW, ...
    int32_t array_size;      // 1 when not an array
    int32_t location;        // of element 0; element i is location + i. -1 for named-block members
    int32_t block_index;     // -1: loose uniform
    int32_t sampler_index;   // into samplers[], or -1
    // Loose uniforms: byte offset inside each stage's packed block, or -1 when that stage does not use it.
    // Named-block members: std140 offset in the block (same value in both entries).
    int32_t offset[VSM_STAGE_COUNT];
    int32_t array_stride;    // bytes between array elements (0 when not an array)
    int32_t matrix_stride;   // bytes between matrix columns (0 when not a matrix)
    uint8_t base_type;       // VSM_BASE_*: how the value is stored (VSM_BASE_BOOL: a 32-bit uint holding 0 or 1;
                             // gl_type GL_BOOL / GL_BOOL_VECn. Loose uniforms only: a bool inside a named
                             // uniform block is still reported as uint)
    uint8_t columns, rows;   // float 1x1, vec3 1x3, mat4 4x4
    uint8_t reserved;
} vsm_uniform;

typedef struct vsm_sampler {
    const char *name;
    uint32_t gl_type;
    int32_t uniform_index;
    int32_t array_size;
    int32_t slot;            // Metal texture index and sampler index of element 0; -1 when no reachable code
                             // samples it (still an active uniform with a location, as on Apple's GL)
    uint8_t dimension;       // VSM_TEX_*
    uint8_t is_shadow;       // comparison sampler: depth texture type + sample_compare; needs a compare sampler state
    uint8_t base_type;       // VSM_BASE_FLOAT / INT / UINT: must match the bound texture's format class
    uint8_t stage_mask;      // bit VSM_STAGE_x set when that stage reads it
} vsm_sampler;

typedef struct vsm_uniform_block {
    const char *name;        // block name: glGetUniformBlockIndex
    int32_t data_size;       // GL_UNIFORM_BLOCK_DATA_SIZE (std140)
    int32_t initial_binding; // layout(binding = n) or 0; glUniformBlockBinding changes it at run time
    int32_t buffer_slot;     // Metal buffer index in every stage that uses it
    uint8_t stage_mask;
} vsm_uniform_block;

// A GLSL 4.30 shader storage block (`buffer`). The game only uses these with allowSSBOs, which Apple's GL 4.1
// cannot run; they translate, so the backend can offer the path later.
typedef struct vsm_storage_block {
    const char *name;
    int32_t binding;         // layout(binding = n): the GL_SHADER_STORAGE_BUFFER binding point
    int32_t buffer_slot;     // Metal buffer index
    uint8_t stage_mask;
} vsm_storage_block;

typedef struct vsm_attribute {
    const char *name;
    uint32_t gl_type;
    int32_t location;        // Metal [[attribute(n)]]; matrices use `columns` consecutive locations
    uint8_t base_type;       // VSM_BASE_INT/UINT inputs need integer vertex formats (glVertexAttribIPointer)
    uint8_t columns, rows;
    uint8_t feed;            // VSM_ATTRIB_FEED_* this variant was linked with
} vsm_attribute;

typedef struct vsm_frag_output {
    const char *name;
    uint32_t gl_type;
    int32_t location;        // colour attachment index, Metal [[color(n)]]
    uint8_t base_type;
    uint8_t components;      // as declared; the MSL output is always padded to four
} vsm_frag_output;

typedef struct vsm_varying {
    const char *name;
    uint32_t gl_type;
    int32_t array_size;
    int32_t location;        // [[user(locnN)]]; -1 when dropped
    uint8_t interpolation;   // VSM_INTERP_*
    uint8_t read_by_fragment;
    uint8_t dropped;         // written by the vertex stage, never read: removed from the vertex output
    uint8_t reserved;
    // Only meaningful when interpolation == VSM_INTERP_FLAT. Metal takes a flat value from the first vertex of a
    // primitive, OpenGL from the last. The value can only differ between the two when it depends on something
    // that varies inside a primitive:
    uint32_t flat_attrib_mask;      // bit n: depends on the vertex attribute at location n (data or control flow)
    uint8_t flat_uses_vertex_id;    // depends on gl_VertexID
    uint8_t flat_uses_instance_id;  // depends on gl_InstanceID (constant inside a primitive: harmless)
    uint8_t reserved2[2];
} vsm_varying;

enum {
    VSM_PROG_USES_FRAG_COORD   = 1u << 0,
    VSM_PROG_WRITES_FRAG_DEPTH = 1u << 1,   // no early depth test
    VSM_PROG_USES_DISCARD      = 1u << 2,
    VSM_PROG_USES_VERTEX_ID    = 1u << 3,   // Metal's vertex_id includes the base vertex, like gl_VertexID
    VSM_PROG_USES_INSTANCE_ID  = 1u << 4,   // Metal's instance_id includes the base instance, gl_InstanceID does not
    VSM_PROG_USES_DERIVATIVES  = 1u << 5,
    VSM_PROG_WRITES_POINT_SIZE = 1u << 6,
    VSM_PROG_USES_POINT_COORD  = 1u << 7,   // would need a Y fix-up; reported as a link warning
    VSM_PROG_USES_FRONT_FACING = 1u << 8,
    VSM_PROG_USES_CLIP_DISTANCE = 1u << 9,  // Metal always clips; GL only when GL_CLIP_DISTANCEi is enabled
    VSM_PROG_HAS_FLAT_VARYINGS = 1u << 10,
    VSM_PROG_FLAT_MAY_DIFFER   = 1u << 11,  // some flat varying depends on per-vertex data: provoking vertex matters
    VSM_PROG_Y_FLIPPED         = 1u << 12,
    VSM_PROG_FS_READS_VS_BLOCK = 1u << 13,  // the fragment function reads the VERTEX stage's loose-uniform block at
                                            // buffer index 30 (VSM_LINK_TRIM_VARYINGS): bind it there too
};

// glUniform* fast path: one entry per uniform location (index = location).
typedef struct vsm_location {
    int32_t uniform_index;
    int32_t element;                    // array element this location addresses
    int32_t offset[VSM_STAGE_COUNT];    // byte offset of this element in each stage's block, -1 if unused there
} vsm_location;

typedef struct vsm_reflection {
    uint32_t flags;                     // VSM_PROG_*
    int32_t uniform_count;       const vsm_uniform *uniforms;
    int32_t location_count;      const vsm_location *locations;
    int32_t sampler_count;       const vsm_sampler *samplers;
    int32_t texture_slot_count;         // slots 0..n-1 are used (sum of sampler array sizes)
    int32_t uniform_block_count; const vsm_uniform_block *uniform_blocks;
    int32_t storage_block_count; const vsm_storage_block *storage_blocks;
    int32_t attribute_count;     const vsm_attribute *attributes;
    int32_t frag_output_count;   const vsm_frag_output *frag_outputs;
    int32_t varying_count;       const vsm_varying *varyings;
    // The packed loose-uniform block of each stage. block_data is its initial content: zero except for GLSL
    // uniform initialisers (`uniform float alphaTest = 0.01;`). The backend copies it when the program is linked
    // and binds its own copy at Metal buffer index uniform_buffer_slot.
    int32_t block_size[VSM_STAGE_COUNT];          // bytes; 0 when the stage has no loose uniforms
    const uint8_t *block_data[VSM_STAGE_COUNT];
    int32_t uniform_buffer_slot;
    int32_t max_uniform_name_length;    // GL_ACTIVE_UNIFORM_MAX_LENGTH (includes the terminator)
} vsm_reflection;

const vsm_reflection *vsm_program_reflection(const vsm_program *);

// Name lookups with GL's rules ("arr", "arr[0]", "arr[3]"; -1 when not active).
int32_t vsm_program_uniform_location(const vsm_program *, const char *name);
int32_t vsm_program_attrib_location(const vsm_program *, const char *name);
int32_t vsm_program_frag_data_location(const vsm_program *, const char *name);
int32_t vsm_program_uniform_block_index(const vsm_program *, const char *name);

// glUniform{1,2,3,4}{f,i,ui}v and glUniformMatrix*fv. Writes `count` elements starting at `location` into the
// caller's copies of the packed blocks (either pointer may be NULL). `components` is the vector size of the call
// (1..4) or columns*10 + rows for matrices (44 for glUniformMatrix4fv); `src_base` is VSM_BASE_FLOAT/INT/UINT.
// Returns 0 on success, or a GL error code (GL_INVALID_OPERATION = 0x0502) when the call does not fit the uniform.
// A location of -1 is ignored, as in GL. Samplers are not stored in the blocks: for them the function returns 0
// and writes nothing, and the caller records the texture unit (see vsm_location.uniform_index -> sampler_index).
int vsm_uniform_write(const vsm_program *, int32_t location, int32_t count, int components, int src_base,
                      int transpose, const void *data, uint8_t *vertex_block, uint8_t *fragment_block);

// ---------------------------------------------------------------------------------------------------------------
// Disk cache support
// ---------------------------------------------------------------------------------------------------------------

// 128-bit key over everything that determines the link result: both sources, the options, VSM_SHADER_VERSION.
// (The backend appends the OS build when it also caches Metal binaries.)
typedef struct vsm_cache_key { uint64_t hi, lo; } vsm_cache_key;
vsm_cache_key vsm_cache_key_for(const char *vertex_source, size_t vertex_length, const char *fragment_source,
                                size_t fragment_length, const vsm_link_options *options);

// A successful or failed link result as one relocatable blob (MSL, logs, reflection). free() the result.
uint8_t *vsm_program_serialize(const vsm_program *, size_t *size);
// Returns NULL when the blob is damaged or from another VSM_SHADER_VERSION.
vsm_program *vsm_program_deserialize(const uint8_t *blob, size_t size);

#ifdef __cplusplus
}
#endif
#endif
