// glGetError, glGetString(i), glGetIntegerv / Floatv / Booleanv, and the identity policy:
// report what Apple's OpenGL reports on this machine (strings and limits can be supplied by the seam, see vsmetal.h).
#include <cmath>
#include <cstring>
#include <string>
#include <unordered_map>
#include <vector>

#include "vsm/context.h"
#include "vsm/device.h"
#include "vsm_entrypoints.h"
#include "vsmetal.h"

namespace vsm {

// ---- identity ---------------------------------------------------------------------------------------------------
// Defaults for an Apple silicon Mac. The extension list is Apple's 4.1 core list as remembered, NOT recorded on
// this machine: the seam should pass the real strings (vsm_set_identity_string), and is
// to supply the recorded values for the defaults. On macOS the game does not read the extension list at all
// (LogAndTestHardwareInfosStage2 skips that block when RuntimeEnv.OS is Mac), but mods may.
static std::string sVendor = "Apple";
static std::string sRenderer;                       // empty = the Metal device's name, which is what Apple GL reports
static std::string sVersion = "4.1 Metal - 91.7";   // recorded on this Mac (macOS 27.0) in the phase 0.3 trace
static std::string sGlslVersion = "4.10";
static std::vector<std::string> sExtensions;
static std::string sExtensionString;
static const char *const kDefaultExtensions =
    "GL_ARB_blend_func_extended GL_ARB_draw_buffers_blend GL_ARB_draw_indirect GL_ARB_ES2_compatibility "
    "GL_ARB_explicit_attrib_location GL_ARB_gpu_shader_fp64 GL_ARB_gpu_shader5 GL_ARB_instanced_arrays "
    "GL_ARB_internalformat_query GL_ARB_occlusion_query2 GL_ARB_sample_shading GL_ARB_sampler_objects "
    "GL_ARB_separate_shader_objects GL_ARB_shader_bit_encoding GL_ARB_shader_subroutine GL_ARB_shading_language_include "
    "GL_ARB_tessellation_shader GL_ARB_texture_buffer_object_rgb32 GL_ARB_texture_cube_map_array GL_ARB_texture_gather "
    "GL_ARB_texture_query_lod GL_ARB_texture_rgb10_a2ui GL_ARB_texture_storage GL_ARB_texture_swizzle GL_ARB_timer_query "
    "GL_ARB_transform_feedback2 GL_ARB_transform_feedback3 GL_ARB_vertex_attrib_64bit GL_ARB_vertex_type_2_10_10_10_rev "
    "GL_ARB_viewport_array GL_EXT_debug_label GL_EXT_debug_marker GL_EXT_framebuffer_multisample_blit_scaled "
    "GL_EXT_texture_compression_s3tc GL_EXT_texture_filter_anisotropic GL_EXT_texture_sRGB_decode GL_APPLE_client_storage "
    "GL_APPLE_container_object_shareable GL_APPLE_flush_render GL_APPLE_rgb_422 GL_APPLE_row_bytes "
    "GL_APPLE_texture_range GL_NV_texture_barrier";
// ^ the 43 names, in order, that Apple's GL reports on this Mac (measured, recorded
// 2026-12-20; the earlier list from memory had two extra). The seam should still pass the live list.

// Extensions withheld (any-mod pass; the list's contents are owned by that pass): Apple's GL
// advertises them, but this backend does not implement what they promise, so they are dropped from the default list
// and from any list the seam passes in (Mac Essentials passes Apple's live list). A mod that checks for one of them
// then takes its fallback instead of calling functions that fail. Neither the game nor the 37 inventoried mods read
// the extension list on macOS (the game's LogAndTestHardwareInfosStage2 looks for
// GL_ARB_explicit_attrib_location, which is kept). Each line says what is missing. Kept, 14 of Apple's 43:
// draw_buffers_blend, explicit_attrib_location, instanced_arrays, internalformat_query, occlusion_query2,
// sampler_objects, shader_bit_encoding, texture_gather, texture_query_lod, vertex_type_2_10_10_10_rev, and
// EXT_texture_filter_anisotropic; and, from the second pass,
// texture_swizzle, texture_rgb10_a2ui and draw_indirect.
static const char *const kWithheldExtensions[] = {
    "GL_ARB_blend_func_extended",        // dual-source blending (glBindFragDataLocationIndexed index 1, SRC1 factors)
    "GL_ARB_ES2_compatibility",          // glShaderBinary (no binary formats; not an entry point)
    "GL_ARB_gpu_shader_fp64",            // double-precision shader types: Metal has none; the translator demotes them to float
    "GL_ARB_gpu_shader5",                // not verified feature by feature through the translator
    "GL_ARB_vertex_attrib_64bit",        // glVertexAttribL* work  but reach the shader as float, not double
    "GL_ARB_sample_shading",             // glMinSampleShading is recorded, not applied (multisampling itself works)
    "GL_ARB_separate_shader_objects",    // program pipelines (glGenProgramPipelines, glUseProgramStages); glProgramUniform* works
    "GL_ARB_shader_subroutine",          // subroutine uniforms
    "GL_ARB_shading_language_include",   // glNamedStringARB, #include
    "GL_ARB_tessellation_shader",        // no tessellation stage
    "GL_ARB_texture_buffer_object_rgb32",// buffer textures (glTexBuffer)
    "GL_ARB_texture_cube_map_array",     // cube map array textures
    "GL_ARB_texture_storage",            // glTexStorage1D (2D and 3D are implemented)
    "GL_ARB_timer_query",                // GL_TIME_ELAPSED / GL_TIMESTAMP are accepted but always 0 (as Apple's)
    "GL_ARB_transform_feedback2",        // transform feedback
    "GL_ARB_transform_feedback3",
    "GL_ARB_viewport_array",             // viewport/scissor index > 0
    "GL_EXT_debug_label",                // glLabelObjectEXT
    "GL_EXT_debug_marker",               // glPushGroupMarkerEXT, glInsertEventMarkerEXT
    "GL_EXT_framebuffer_multisample_blit_scaled", // scaled resolves are GL_INVALID_OPERATION (GL 4.1's rule; 1:1 resolves work)
    "GL_EXT_texture_compression_s3tc",   // compressed texture uploads
    "GL_EXT_texture_sRGB_decode",        // GL_TEXTURE_SRGB_DECODE_EXT
    "GL_APPLE_client_storage", "GL_APPLE_container_object_shareable", "GL_APPLE_flush_render", "GL_APPLE_rgb_422",
    "GL_APPLE_row_bytes", "GL_APPLE_texture_range", // Apple-specific entry points and pixel-store parameters
    "GL_NV_texture_barrier",             // glTextureBarrierNV
};

static void setExtensions(const char *list) {
    sExtensions.clear();
    sExtensionString.clear();
    const char *p = list;
    while (*p) {
        while (*p == ' ') p++;
        const char *e = p;
        while (*e && *e != ' ') e++;
        if (e > p) {
            std::string name(p, e - p);
            bool withheld = false;
            for (const char *w : kWithheldExtensions) withheld = withheld || name == w;
            if (!withheld) {
                if (!sExtensionString.empty()) sExtensionString += ' ';
                sExtensionString += name;
                sExtensions.push_back(std::move(name));
            }
        }
        p = e;
    }
    if (sExtensionString.empty()) sExtensionString = " "; // set (and possibly empty): do not fall back to the default
}
static const std::vector<std::string> &extensions() {
    if (sExtensions.empty() && sExtensionString.empty()) setExtensions(kDefaultExtensions);
    return sExtensions;
}
static void versionNumbers(int *major, int *minor) {
    *major = 4; *minor = 1;
    sscanf(sVersion.c_str(), "%d.%d", major, minor);
}

// ---- limits -----------------------------------------------------------------------------------------------------
// Apple GL 4.1 values on Apple silicon as remembered; the tracer's recorded glGet answers are the
// reference, and the seam can override any of them with vsm_set_limit.
struct Limit { GLenum pname; double value; };
static const Limit kLimits[] = {
    {GL_MAX_TEXTURE_SIZE, 16384}, {GL_MAX_3D_TEXTURE_SIZE, 2048}, {GL_MAX_CUBE_MAP_TEXTURE_SIZE, 16384},
    {GL_MAX_ARRAY_TEXTURE_LAYERS, 2048}, {GL_MAX_RENDERBUFFER_SIZE, 16384}, {GL_MAX_RECTANGLE_TEXTURE_SIZE, 16384},
    {GL_MAX_TEXTURE_BUFFER_SIZE, 268435456},    // Apple GL on this Mac (any-mod probe, measured)
    {GL_MAX_VERTEX_ATTRIBS, kMaxVertexAttribs}, {GL_MAX_VERTEX_UNIFORM_COMPONENTS, 4096}, {GL_MAX_FRAGMENT_UNIFORM_COMPONENTS, 4096},
    // GL_MAX_VARYING_COMPONENTS is GL_INVALID_ENUM on Apple's core profile (present spike): not served.
    {GL_MAX_VERTEX_OUTPUT_COMPONENTS, 128}, {GL_MAX_FRAGMENT_INPUT_COMPONENTS, 128},
    {GL_MAX_UNIFORM_BLOCK_SIZE, 65536}, {GL_MAX_UNIFORM_BUFFER_BINDINGS, kMaxUniformBufferBindings},
    {GL_MAX_VERTEX_UNIFORM_BLOCKS, 14}, {GL_MAX_FRAGMENT_UNIFORM_BLOCKS, 14}, {GL_MAX_COMBINED_UNIFORM_BLOCKS, 80},
    {GL_UNIFORM_BUFFER_OFFSET_ALIGNMENT, 256},   // Apple GL on this Mac (apple-gl-strings.txt)
    {GL_MAX_TEXTURE_IMAGE_UNITS, 16}, {GL_MAX_VERTEX_TEXTURE_IMAGE_UNITS, 16}, {GL_MAX_COMBINED_TEXTURE_IMAGE_UNITS, kMaxTextureUnits},
    {GL_MAX_DRAW_BUFFERS, kMaxColorAttachments}, {GL_MAX_COLOR_ATTACHMENTS, kMaxColorAttachments}, {GL_MAX_DUAL_SOURCE_DRAW_BUFFERS, 1},
    {GL_MAX_SAMPLES, 4}, {GL_MAX_ELEMENTS_VERTICES, 1048575}, {GL_MAX_ELEMENTS_INDICES, 150000},
    {GL_MAX_TEXTURE_LOD_BIAS, 16}, {GL_MAX_TEXTURE_MAX_ANISOTROPY_EXT, 16}, {GL_MAX_CLIP_DISTANCES, 8},
    {GL_SUBPIXEL_BITS, 8}, {GL_NUM_COMPRESSED_TEXTURE_FORMATS, 0},
    {GL_NUM_SHADER_BINARY_FORMATS, 0}, {GL_NUM_PROGRAM_BINARY_FORMATS, 0}, {GL_MAX_VIEWPORTS, 16},
    {GL_MAX_SHADER_STORAGE_BUFFER_BINDINGS, 0},
    // Added by the any-mod pass, all as Apple's GL answers on this Mac (probe/any1.out). Geometry, tessellation,
    // subroutine and transform-feedback limits are Apple's too: they are GL 4.1 core numbers that a mod may print or
    // compare; the features themselves are not implemented (see the any-mod report).
    {GL_MAX_INTEGER_SAMPLES, 1}, {GL_MAX_COLOR_TEXTURE_SAMPLES, 4}, {GL_MAX_DEPTH_TEXTURE_SAMPLES, 4}, {GL_MAX_SAMPLE_MASK_WORDS, 1},
    {GL_MAX_GEOMETRY_OUTPUT_VERTICES, 1024}, {GL_MAX_TESS_GEN_LEVEL, 64}, {GL_MAX_SUBROUTINES, 4096},
    {GL_MAX_TRANSFORM_FEEDBACK_BUFFERS, 4}, {GL_MAX_TRANSFORM_FEEDBACK_SEPARATE_ATTRIBS, 4}, {GL_MAX_VERTEX_STREAMS, 4},
    {GL_MAX_PROGRAM_TEXEL_OFFSET, 7}, {GL_MIN_PROGRAM_TEXEL_OFFSET, -8}, {GL_VIEWPORT_SUBPIXEL_BITS, 0},
    {GL_MAX_VERTEX_UNIFORM_VECTORS, 1024}, {GL_MAX_FRAGMENT_UNIFORM_VECTORS, 1024}, {GL_MAX_VARYING_VECTORS, 31},
    {GL_MAX_GEOMETRY_UNIFORM_COMPONENTS, 4096}, {GL_MAX_GEOMETRY_INPUT_COMPONENTS, 64},
    {GL_MAX_COMBINED_VERTEX_UNIFORM_COMPONENTS, 266240}, {GL_MAX_COMBINED_FRAGMENT_UNIFORM_COMPONENTS, 266240},
    {GL_MAX_GEOMETRY_TEXTURE_IMAGE_UNITS, 16}, {GL_MAX_GEOMETRY_UNIFORM_BLOCKS, 16},
    {GL_MAX_SERVER_WAIT_TIMEOUT, -1},            // Apple: -1 through both glGetIntegerv and glGetInteger64v
};
static std::unordered_map<GLenum, double> sLimitOverride;
static bool limit(GLenum pname, double *out) {
    auto it = sLimitOverride.find(pname);
    if (it != sLimitOverride.end()) { *out = it->second; return true; }
    for (const Limit &l : kLimits)
        if (l.pname == pname) { *out = l.value; return true; }
    return false;
}

// ---- one getter behind the three typed entry points -------------------------------------------------------------
enum ValueKind { KIND_INT, KIND_ENUM = KIND_INT, KIND_BOOL, KIND_FLOAT, KIND_COLOR /* float in [0,1]: scales to int range */ };

// Writes up to 16 values and returns how many, or 0 with GL_INVALID_ENUM set.
static int getState(GLenum pname, double v[16], ValueKind *kind) {
    *kind = KIND_INT;
#define ONE(x) do { v[0] = (double)(x); return 1; } while (0)
#define ONE_BOOL(x) do { *kind = KIND_BOOL; v[0] = (x) ? 1 : 0; return 1; } while (0)
    if (limit(pname, &v[0])) {
        if (pname == GL_MAX_TEXTURE_LOD_BIAS || pname == GL_MAX_TEXTURE_MAX_ANISOTROPY_EXT) *kind = KIND_FLOAT;
        return 1;
    }
    Framebuffer *dfb;
    switch (pname) {
    // identity
    case GL_MAJOR_VERSION: case GL_MINOR_VERSION: { int ma, mi; versionNumbers(&ma, &mi); ONE(pname == GL_MAJOR_VERSION ? ma : mi); }
    case GL_CONTEXT_PROFILE_MASK: ONE(GL_CONTEXT_CORE_PROFILE_BIT);
    case GL_CONTEXT_FLAGS: ONE(GL_CONTEXT_FLAG_FORWARD_COMPATIBLE_BIT);
    case GL_NUM_EXTENSIONS: ONE(extensions().size());
    // of the draw framebuffer (Apple, probe msaa.out: 2 or 4 with a multisampled renderbuffer, 0 otherwise).
    case GL_SAMPLES: ONE(framebufferSamples(drawFramebuffer()));
    case GL_SAMPLE_BUFFERS: ONE(framebufferSamples(drawFramebuffer()) ? 1 : 0);
    case GL_MAX_VIEWPORT_DIMS: v[0] = v[1] = 16384; return 2;
    case GL_ALIASED_LINE_WIDTH_RANGE: case GL_SMOOTH_LINE_WIDTH_RANGE: *kind = KIND_FLOAT; v[0] = v[1] = 1; return 2;
    case GL_SMOOTH_LINE_WIDTH_GRANULARITY: *kind = KIND_FLOAT; ONE(1);
    case GL_POINT_SIZE_RANGE: *kind = KIND_FLOAT; v[0] = 1; v[1] = 64; return 2; // Apple GL (Metal itself allows 511)
    case GL_POINT_SIZE_GRANULARITY: *kind = KIND_FLOAT; ONE(0.0001);
    // bindings
    case GL_ARRAY_BUFFER_BINDING: ONE(g.arrayBuffer);
    case GL_ELEMENT_ARRAY_BUFFER_BINDING: ONE(g.vertexArrayPtr->elementBuffer ? g.vertexArrayPtr->elementBuffer->name : 0);
    case GL_UNIFORM_BUFFER_BINDING: ONE(g.uniformBuffer);
    case GL_COPY_READ_BUFFER: ONE(g.copyReadBuffer);   // (the binding enums of these two targets are the targets themselves)
    case GL_COPY_WRITE_BUFFER: ONE(g.copyWriteBuffer);
    case GL_PIXEL_PACK_BUFFER_BINDING: ONE(g.pixelPackBuffer);
    case GL_PIXEL_UNPACK_BUFFER_BINDING: ONE(g.pixelUnpackBuffer);
    case GL_DRAW_INDIRECT_BUFFER_BINDING: ONE(g.drawIndirectBuffer);
    case GL_VERTEX_ARRAY_BINDING: ONE(g.vertexArray);
    case GL_CURRENT_PROGRAM: ONE(g.program);
    case GL_DRAW_FRAMEBUFFER_BINDING: ONE(g.drawFramebuffer); // == GL_FRAMEBUFFER_BINDING
    case GL_READ_FRAMEBUFFER_BINDING: ONE(g.readFramebuffer);
    case GL_RENDERBUFFER_BINDING: ONE(g.renderbuffer);
    case GL_ACTIVE_TEXTURE: ONE(GL_TEXTURE0 + g.activeTexture);
    case GL_TEXTURE_BINDING_2D: ONE(g.units[g.activeTexture].tex2D);
    case GL_TEXTURE_BINDING_CUBE_MAP: ONE(g.units[g.activeTexture].texCube);
    case GL_TEXTURE_BINDING_2D_ARRAY: ONE(g.units[g.activeTexture].tex2DArray);
    case GL_TEXTURE_BINDING_3D: ONE(g.units[g.activeTexture].tex3D);
    case GL_TEXTURE_BINDING_1D: ONE(g.units[g.activeTexture].tex1D);
    case GL_TEXTURE_BINDING_1D_ARRAY: ONE(g.units[g.activeTexture].tex1DArray);
    case GL_TEXTURE_BINDING_RECTANGLE: ONE(g.units[g.activeTexture].texRect);
    case GL_TEXTURE_BINDING_CUBE_MAP_ARRAY: ONE(g.units[g.activeTexture].texCubeArray);
    case GL_TEXTURE_BINDING_BUFFER: ONE(g.units[g.activeTexture].texBuffer);
    case GL_TEXTURE_BINDING_2D_MULTISAMPLE: ONE(g.units[g.activeTexture].tex2DMS);
    case GL_TEXTURE_BINDING_2D_MULTISAMPLE_ARRAY: ONE(g.units[g.activeTexture].tex2DMSArray);
    case GL_SAMPLER_BINDING: ONE(g.units[g.activeTexture].sampler);
    // capabilities readable as values
    case GL_BLEND: ONE_BOOL(g.blendMask & 1);
    case GL_DEPTH_TEST: ONE_BOOL(g.depthTest);
    case GL_CULL_FACE: ONE_BOOL(g.cullFace);
    case GL_SCISSOR_TEST: ONE_BOOL(g.scissorTest);
    case GL_STENCIL_TEST: ONE_BOOL(g.stencilTest);
    case GL_LINE_SMOOTH: ONE_BOOL(g.lineSmooth);
    case GL_MULTISAMPLE: ONE_BOOL(g.multisample);
    case GL_DITHER: ONE_BOOL(g.dither);
    case GL_POLYGON_OFFSET_FILL: ONE_BOOL(g.polygonOffsetFill);
    case GL_FRAMEBUFFER_SRGB: ONE_BOOL(g.framebufferSrgb);
    case GL_DEPTH_CLAMP: ONE_BOOL(g.depthClamp);
    case GL_PRIMITIVE_RESTART: ONE_BOOL(g.primitiveRestart);
    case GL_PROGRAM_POINT_SIZE: ONE_BOOL(g.programPointSize);
    case GL_RASTERIZER_DISCARD: ONE_BOOL(g.rasterizerDiscard);
    case GL_SAMPLE_ALPHA_TO_COVERAGE: ONE_BOOL(g.sampleAlphaToCoverage);
    // any-mod pass: every capability glEnable accepts is readable through glGet as well (GL 4.1 table 6.x)
    case GL_SAMPLE_ALPHA_TO_ONE: ONE_BOOL(g.sampleAlphaToOne);
    case GL_SAMPLE_COVERAGE: ONE_BOOL(g.sampleCoverage);
    case GL_SAMPLE_SHADING: ONE_BOOL(g.sampleShading);
    case GL_SAMPLE_MASK: ONE_BOOL(g.sampleMask);
    case GL_POLYGON_OFFSET_LINE: ONE_BOOL(g.polygonOffsetLine);
    case GL_POLYGON_OFFSET_POINT: ONE_BOOL(g.polygonOffsetPoint);
    case GL_POLYGON_SMOOTH: ONE_BOOL(g.polygonSmooth);
    case GL_TEXTURE_CUBE_MAP_SEAMLESS: ONE_BOOL(g.seamlessCubeMap);
    case GL_COLOR_LOGIC_OP: ONE_BOOL(g.colorLogicOp);
    case GL_SHADER_COMPILER: ONE_BOOL(true);
    case GL_LOGIC_OP_MODE: ONE(g.logicOp);
    case GL_PRIMITIVE_RESTART_INDEX: ONE(g.primitiveRestartIndex);
    case GL_PROVOKING_VERTEX: ONE(g.provokingVertex);
    case GL_LAYER_PROVOKING_VERTEX: case GL_VIEWPORT_INDEX_PROVOKING_VERTEX: ONE(GL_UNDEFINED_VERTEX); // Apple's answer
    case GL_CLAMP_READ_COLOR: ONE(g.clampReadColor);
    case GL_SAMPLE_COVERAGE_VALUE: *kind = KIND_FLOAT; ONE(g.sampleCoverageValue);
    case GL_SAMPLE_COVERAGE_INVERT: ONE_BOOL(g.sampleCoverageInvert);
    case GL_MIN_SAMPLE_SHADING_VALUE: *kind = KIND_FLOAT; ONE(g.minSampleShading);
    case GL_POINT_FADE_THRESHOLD_SIZE: *kind = KIND_FLOAT; ONE(g.pointFadeThreshold);
    case GL_POINT_SPRITE_COORD_ORIGIN: ONE(g.pointSpriteCoordOrigin);
    case GL_POLYGON_SMOOTH_HINT: ONE(g.polygonSmoothHint);
    case GL_TEXTURE_COMPRESSION_HINT: ONE(g.textureCompressionHint);
    case GL_FRAGMENT_SHADER_DERIVATIVE_HINT: ONE(g.derivativeHint);
    case GL_TIMESTAMP: ONE(0);                    // Apple's GL answers 0 too; no GPU clock is exposed (any-mod report)
    case GL_TRANSFORM_FEEDBACK_BUFFER_BINDING: ONE(g.transformFeedbackBuffer);
    case GL_PROGRAM_PIPELINE_BINDING: ONE(0);
    // Lists with no entries: no compressed formats are implemented, and there are no binary formats (Apple has none
    // either). GL_NUM_COMPRESSED_TEXTURE_FORMATS is 0 in the limits above.
    case GL_COMPRESSED_TEXTURE_FORMATS: case GL_SHADER_BINARY_FORMATS: case GL_PROGRAM_BINARY_FORMATS: return -1;
    case GL_DOUBLEBUFFER: ONE_BOOL(true);
    case GL_STEREO: ONE_BOOL(false);
    // blend (draw buffer 0, as the non-indexed query answers)
    case GL_BLEND_SRC_RGB: ONE(g.blendState[0].srcRGB);
    case GL_BLEND_DST_RGB: ONE(g.blendState[0].dstRGB);
    case GL_BLEND_SRC_ALPHA: ONE(g.blendState[0].srcAlpha);
    case GL_BLEND_DST_ALPHA: ONE(g.blendState[0].dstAlpha);
    case GL_BLEND_EQUATION_RGB: ONE(g.blendState[0].eqRGB); // == GL_BLEND_EQUATION
    case GL_BLEND_EQUATION_ALPHA: ONE(g.blendState[0].eqAlpha);
    case GL_BLEND_COLOR: *kind = KIND_COLOR; for (int i = 0; i < 4; i++) v[i] = g.blendColor[i]; return 4;
    case GL_COLOR_WRITEMASK: *kind = KIND_BOOL; for (int i = 0; i < 4; i++) v[i] = g.colorMask[0][i]; return 4;
    // depth and stencil
    case GL_DEPTH_FUNC: ONE(g.depthFunc);
    case GL_DEPTH_WRITEMASK: ONE_BOOL(g.depthMask);
    case GL_DEPTH_RANGE: *kind = KIND_COLOR; v[0] = g.depthRangeNear; v[1] = g.depthRangeFar; return 2;
    case GL_DEPTH_CLEAR_VALUE: *kind = KIND_COLOR; ONE(g.clearDepth);
    case GL_STENCIL_CLEAR_VALUE: ONE(g.clearStencil);
    case GL_STENCIL_FUNC: ONE(g.stencilFront.func);
    case GL_STENCIL_REF: ONE(g.stencilFront.ref);
    case GL_STENCIL_VALUE_MASK: ONE(g.stencilFront.valueMask);
    case GL_STENCIL_WRITEMASK: ONE(g.stencilFront.writeMask);
    case GL_STENCIL_FAIL: ONE(g.stencilFront.sfail);
    case GL_STENCIL_PASS_DEPTH_FAIL: ONE(g.stencilFront.dpfail);
    case GL_STENCIL_PASS_DEPTH_PASS: ONE(g.stencilFront.dppass);
    case GL_STENCIL_BACK_FUNC: ONE(g.stencilBack.func);
    case GL_STENCIL_BACK_REF: ONE(g.stencilBack.ref);
    case GL_STENCIL_BACK_VALUE_MASK: ONE(g.stencilBack.valueMask);
    case GL_STENCIL_BACK_WRITEMASK: ONE(g.stencilBack.writeMask);
    case GL_STENCIL_BACK_FAIL: ONE(g.stencilBack.sfail);
    case GL_STENCIL_BACK_PASS_DEPTH_FAIL: ONE(g.stencilBack.dpfail);
    case GL_STENCIL_BACK_PASS_DEPTH_PASS: ONE(g.stencilBack.dppass);
    // rasteriser
    case GL_CULL_FACE_MODE: ONE(g.cullFaceMode);
    case GL_FRONT_FACE: ONE(g.frontFace);
    case GL_POLYGON_MODE: v[0] = v[1] = g.polygonMode; return 2; // front and back, as the compatibility query; core reads [0]
    case GL_LINE_WIDTH: *kind = KIND_FLOAT; ONE(g.lineWidth);
    case GL_POINT_SIZE: *kind = KIND_FLOAT; ONE(g.pointSize);
    case GL_LINE_SMOOTH_HINT: ONE(g.lineSmoothHint);
    case GL_POLYGON_OFFSET_FACTOR: *kind = KIND_FLOAT; ONE(g.polygonOffsetFactor);
    case GL_POLYGON_OFFSET_UNITS: *kind = KIND_FLOAT; ONE(g.polygonOffsetUnits);
    case GL_VIEWPORT: for (int i = 0; i < 4; i++) v[i] = g.viewport[i]; return 4;
    case GL_SCISSOR_BOX: for (int i = 0; i < 4; i++) v[i] = g.scissor[i]; return 4;
    case GL_COLOR_CLEAR_VALUE: *kind = KIND_COLOR; for (int i = 0; i < 4; i++) v[i] = g.clearColor[i]; return 4;
    // pixel store
    case GL_PACK_ALIGNMENT: ONE(g.pack.alignment);
    case GL_UNPACK_ALIGNMENT: ONE(g.unpack.alignment);
    case GL_PACK_ROW_LENGTH: ONE(g.pack.rowLength);
    case GL_UNPACK_ROW_LENGTH: ONE(g.unpack.rowLength);
    case GL_PACK_SKIP_ROWS: ONE(g.pack.skipRows);
    case GL_PACK_SKIP_PIXELS: ONE(g.pack.skipPixels);
    case GL_PACK_IMAGE_HEIGHT: ONE(g.pack.imageHeight);
    case GL_PACK_SKIP_IMAGES: ONE(g.pack.skipImages);
    case GL_PACK_SWAP_BYTES: ONE_BOOL(g.pack.swapBytes);
    case GL_PACK_LSB_FIRST: ONE_BOOL(g.pack.lsbFirst);
    case GL_UNPACK_SKIP_ROWS: ONE(g.unpack.skipRows);
    case GL_UNPACK_SKIP_PIXELS: ONE(g.unpack.skipPixels);
    case GL_UNPACK_IMAGE_HEIGHT: ONE(g.unpack.imageHeight);
    case GL_UNPACK_SKIP_IMAGES: ONE(g.unpack.skipImages);
    case GL_UNPACK_SWAP_BYTES: ONE_BOOL(g.unpack.swapBytes);
    case GL_UNPACK_LSB_FIRST: ONE_BOOL(g.unpack.lsbFirst);
    // framebuffer selection
    case GL_DRAW_BUFFER: dfb = drawFramebuffer(); ONE(dfb ? dfb->drawBuffers[0] : GL_BACK);
    case GL_READ_BUFFER: dfb = readFramebuffer(); ONE(dfb ? dfb->readBuffer : GL_BACK);
    case GL_IMPLEMENTATION_COLOR_READ_FORMAT: ONE(GL_RGBA);
    case GL_IMPLEMENTATION_COLOR_READ_TYPE: ONE(GL_UNSIGNED_BYTE);
    default:
        if (pname >= GL_DRAW_BUFFER0 && pname < GL_DRAW_BUFFER0 + (GLenum)kMaxColorAttachments) {
            dfb = drawFramebuffer();
            ONE(dfb ? dfb->drawBuffers[pname - GL_DRAW_BUFFER0] : (pname == GL_DRAW_BUFFER0 ? GL_BACK : GL_NONE));
        }
        if (pname >= GL_CLIP_DISTANCE0 && pname < GL_CLIP_DISTANCE0 + 8) ONE_BOOL(g.clipDistance[pname - GL_CLIP_DISTANCE0]);
        VSM_LOG_ONCE(LOG_ERROR, "glGet*: parameter 0x%04X is not served by this backend", pname);
        VSM_GL_ERROR(GL_INVALID_ENUM, "glGet*: unknown parameter");
        return 0;
    }
#undef ONE
#undef ONE_BOOL
}

// The indexed forms (glGetIntegeri_v and friends, any-mod pass). Writes up to 4 values and returns how many, or 0
// with the GL error set: GL_INVALID_ENUM for a pname that has no indexed form, GL_INVALID_VALUE for an index out of
// range (both as Apple's GL answers, probe/any1.out).
static int getIndexed(GLenum pname, GLuint index, double v[4], ValueKind *kind) {
    *kind = KIND_INT;
    auto bad = [](const char *why) { VSM_GL_ERROR(GL_INVALID_VALUE, why); return 0; };
    switch (pname) {
    case GL_BLEND:
        if (index >= (GLuint)kMaxColorAttachments) return bad("glGet*i_v: draw buffer index out of range");
        *kind = KIND_BOOL; v[0] = (g.blendMask >> index) & 1; return 1;
    case GL_COLOR_WRITEMASK:
        if (index >= (GLuint)kMaxColorAttachments) return bad("glGet*i_v: draw buffer index out of range");
        *kind = KIND_BOOL; for (int i = 0; i < 4; i++) v[i] = g.colorMask[index][i]; return 4;
    case GL_BLEND_SRC_RGB: case GL_BLEND_DST_RGB: case GL_BLEND_SRC_ALPHA: case GL_BLEND_DST_ALPHA:
    case GL_BLEND_EQUATION_RGB: case GL_BLEND_EQUATION_ALPHA: {
        if (index >= (GLuint)kMaxColorAttachments) return bad("glGet*i_v: draw buffer index out of range");
        const BlendState &b = g.blendState[index];
        v[0] = pname == GL_BLEND_SRC_RGB ? b.srcRGB : pname == GL_BLEND_DST_RGB ? b.dstRGB : pname == GL_BLEND_SRC_ALPHA ? b.srcAlpha
             : pname == GL_BLEND_DST_ALPHA ? b.dstAlpha : pname == GL_BLEND_EQUATION_RGB ? b.eqRGB : b.eqAlpha;
        return 1;
    }
    case GL_UNIFORM_BUFFER_BINDING: case GL_UNIFORM_BUFFER_START: case GL_UNIFORM_BUFFER_SIZE: {
        if (index >= (GLuint)kMaxUniformBufferBindings) return bad("glGet*i_v: uniform buffer binding out of range");
        const IndexedBufferBinding &ib = g.uniformBufferBindings[index];
        v[0] = pname == GL_UNIFORM_BUFFER_BINDING ? ib.buffer : pname == GL_UNIFORM_BUFFER_START ? (double)ib.offset : (double)ib.size;
        return 1;
    }
    case GL_SAMPLE_MASK_VALUE:
        if (index >= 1) return bad("glGet*i_v: sample mask word out of range");
        v[0] = g.sampleMaskValue; return 1;
    // One viewport and one scissor box: viewport arrays are not implemented (GL_ARB_viewport_array is not advertised,
    // see the any-mod report). Index 0 is the ordinary state; GL_MAX_VIEWPORTS is Apple's 16, so 1..15 are errors
    // that say "not implemented" rather than "out of range"; logged once.
    case GL_VIEWPORT: case GL_SCISSOR_BOX: case GL_DEPTH_RANGE:
        if (index >= 16) return bad("glGet*i_v: viewport index out of range");
        if (index > 0) {
            VSM_UNSUPPORTED(GL_INVALID_OPERATION, "glGet*i_v: viewport arrays are not implemented by vsmetal; only index 0 exists");
            return 0;
        }
        if (pname == GL_DEPTH_RANGE) { *kind = KIND_COLOR; v[0] = g.depthRangeNear; v[1] = g.depthRangeFar; return 2; }
        for (int i = 0; i < 4; i++) v[i] = pname == GL_VIEWPORT ? g.viewport[i] : g.scissor[i];
        if (pname == GL_VIEWPORT) *kind = KIND_FLOAT;
        return 4;
    default:
        VSM_LOG_ONCE(LOG_WARN, "glGet*i_v: parameter 0x%04X has no indexed form in this backend", pname);
        VSM_GL_ERROR(GL_INVALID_ENUM, "glGet*i_v: unknown parameter");
        return 0;
    }
}

static inline GLint toInt(double x, ValueKind kind) {
    if (kind == KIND_COLOR) return (GLint)llround(x * 2147483647.0);
    if (kind == KIND_FLOAT) return (GLint)llround(x);
    return (GLint)(int64_t)x;
}
static inline GLint64 toInt64(double x, ValueKind kind) {
    if (kind == KIND_COLOR) return (GLint64)llround(x * 2147483647.0);
    if (kind == KIND_FLOAT) return (GLint64)llround(x);
    return (GLint64)x;
}

namespace gl {

GLenum GetError(void) {
    GLenum e = g.error;
    g.error = GL_NO_ERROR;
    return e;
}

const GLubyte *GetString(GLenum name) {
    switch (name) {
    case GL_VENDOR: return (const GLubyte *)sVendor.c_str();
    case GL_RENDERER:
        if (sRenderer.empty()) sRenderer = dev.device ? std::string(dev.device.name.UTF8String) : std::string("Apple GPU");
        return (const GLubyte *)sRenderer.c_str();
    case GL_VERSION: return (const GLubyte *)sVersion.c_str();
    case GL_SHADING_LANGUAGE_VERSION: return (const GLubyte *)sGlslVersion.c_str();
    case GL_EXTENSIONS: // not valid in a core profile context
    default:
        VSM_GL_ERROR(GL_INVALID_ENUM, "glGetString: unknown name");
        return nullptr;
    }
}

const GLubyte *GetStringi(GLenum name, GLuint index) {
    if (name != GL_EXTENSIONS) {
        VSM_GL_ERROR(GL_INVALID_ENUM, "glGetStringi: unknown name");
        return nullptr;
    }
    const auto &ext = extensions();
    if (index >= ext.size()) {
        VSM_GL_ERROR(GL_INVALID_VALUE, "glGetStringi: index out of range");
        return nullptr;
    }
    return (const GLubyte *)ext[index].c_str();
}

void GetIntegerv(GLenum pname, GLint *params) {
    double v[16];
    ValueKind kind;
    int n = getState(pname, v, &kind);
    // GL: floats are rounded to the nearest integer; colours, depths and other [0,1] values map 1.0 to INT_MAX.
    for (int i = 0; i < n; i++) params[i] = toInt(v[i], kind);
}

// ---- any-mod pass: the 64-bit, double and indexed getters over the same state -------------------------------------

void GetInteger64v(GLenum pname, GLint64 *params) {
    double v[16];
    ValueKind kind;
    int n = getState(pname, v, &kind);
    for (int i = 0; i < n; i++) params[i] = toInt64(v[i], kind);
}

void GetDoublev(GLenum pname, GLdouble *params) {
    double v[16];
    ValueKind kind;
    int n = getState(pname, v, &kind);
    for (int i = 0; i < n; i++) params[i] = v[i];
}

void GetIntegeri_v(GLenum target, GLuint index, GLint *data) {
    double v[4];
    ValueKind kind;
    int n = getIndexed(target, index, v, &kind);
    for (int i = 0; i < n; i++) data[i] = toInt(v[i], kind);
}

void GetInteger64i_v(GLenum target, GLuint index, GLint64 *data) {
    double v[4];
    ValueKind kind;
    int n = getIndexed(target, index, v, &kind);
    for (int i = 0; i < n; i++) data[i] = toInt64(v[i], kind);
}

void GetBooleani_v(GLenum target, GLuint index, GLboolean *data) {
    double v[4];
    ValueKind kind;
    int n = getIndexed(target, index, v, &kind);
    for (int i = 0; i < n; i++) data[i] = v[i] != 0 ? GL_TRUE : GL_FALSE;
}

void GetFloati_v(GLenum target, GLuint index, GLfloat *data) {
    double v[4];
    ValueKind kind;
    int n = getIndexed(target, index, v, &kind);
    for (int i = 0; i < n; i++) data[i] = (GLfloat)v[i];
}

void GetDoublei_v(GLenum target, GLuint index, GLdouble *data) {
    double v[4];
    ValueKind kind;
    int n = getIndexed(target, index, v, &kind);
    for (int i = 0; i < n; i++) data[i] = v[i];
}

void GetFloatv(GLenum pname, GLfloat *params) {
    double v[16];
    ValueKind kind;
    int n = getState(pname, v, &kind);
    for (int i = 0; i < n; i++) params[i] = (GLfloat)v[i];
}

void GetBooleanv(GLenum pname, GLboolean *params) {
    double v[16];
    ValueKind kind;
    int n = getState(pname, v, &kind);
    for (int i = 0; i < n; i++) params[i] = v[i] != 0 ? GL_TRUE : GL_FALSE;
}

} // namespace gl
} // namespace vsm

extern "C" {

int vsm_set_identity_string(const char *key, const char *value) {
    using namespace vsm;
    if (!key || !value) return -1;
    if (!strcmp(key, "vendor")) sVendor = value;
    else if (!strcmp(key, "renderer")) sRenderer = value;
    else if (!strcmp(key, "version")) sVersion = value;
    else if (!strcmp(key, "glsl_version")) sGlslVersion = value;
    else if (!strcmp(key, "extensions")) setExtensions(value);
    else return -1;
    return 0;
}

int vsm_set_limit(uint32_t pname, double value) {
    double dummy;
    if (!vsm::limit(pname, &dummy)) return -1;
    vsm::sLimitOverride[pname] = value;
    return 0;
}

} // extern "C"
