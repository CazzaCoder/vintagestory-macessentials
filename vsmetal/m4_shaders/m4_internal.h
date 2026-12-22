// M4 internals: shader and program objects on top of the translator.
//
// Object model
//   Shader::priv  -> ShaderPriv: the result of the last glCompileShader (a shared CompiledSource).
//   Program::priv -> ProgramPriv: `exec`, the executable draws and glUniform* use, and `last`, what the last
//                    glLinkProgram produced (for glGetProgramiv). They differ only when a program in use is
//                    relinked unsuccessfully: GL keeps drawing with the old executable then.
//   Exec          -> one successful link: the translator's program (shared, immutable), the CPU uniform blocks, the
//                    sampler units, the uniform block bindings, the backend reflection and the Metal functions
//                    (created on first use) with their integer-feed variants.
#pragma once
#import <Metal/Metal.h>

#include <map>
#include <memory>
#include <string>
#include <vector>

#include "vsm/modules.h"
#include "translator/include/vsm_shader.h"

namespace vsm {
namespace m4i {

// ---- compiled shader sources ------------------------------------------------------------------------------------
// What glCompileShader produced for one source text. The status and log are always known; the translator object
// itself may be absent when the result came from the cache, and is then compiled when a link needs it.
struct CompiledSource {
    int stage = VSM_STAGE_VERTEX;    // VSM_STAGE_*, or -1 for a stage the translator does not have (geometry)
    std::string source;              // the text as compiled
    bool ok = false;
    std::string log;
    vsm_shader *sh = nullptr;
    const vsm_shader *get();         // the translator object, compiling it now if needed (null for stage -1)
    ~CompiledSource();
};

struct ShaderPriv {
    std::shared_ptr<CompiledSource> compiled; // null until the first glCompileShader
};

// ---- translator programs (shared between executables with the same sources and options) ------------------------
struct ProgramHandle {
    vsm_program *p = nullptr;
    ~ProgramHandle() { if (p) vsm_program_free(p); }
};
using ProgramRef = std::shared_ptr<ProgramHandle>;

// ---- the glUniform* fast path --------------------------------------------------------------------------------
enum Kind : uint8_t {
    K_NONE = 0,                       // no uniform at this location
    K_F1, K_F2, K_F3, K_F4,           // float, vec2..vec4
    K_I1, K_I2, K_I3, K_I4,           // int, ivec2..ivec4
    K_MAT4,                           // mat4, column stride 16
    K_MAT4x3,                         // mat4x3 (4 columns of vec3), column stride 16
    K_SAMPLER,                        // sampler: the value is a texture unit
    K_OTHER,                          // anything else (bool, uint, mat2, mat3 ...): the translator's generic writer
};
struct Loc {
    int32_t off[2];                   // byte offset in the vertex / fragment block, -1 if that stage does not use it
    uint8_t kind;
    uint8_t pad;
    uint16_t remaining;               // array elements from this location to the end of the array (>= 1)
    int32_t stride;                   // bytes between array elements (16 for float[] in std140; 0 when not an array)
    int32_t unit;                     // K_SAMPLER: index into Exec::units
};

struct Variant {
    uint32_t feedKey = 0;             // bits 0-15: SINT feed at that location, bits 16-31: UINT feed
    bool points = false;              // the point-primitive variant (VSM_LINK_POINTS), for GL_POINTS draws
    LogicKey logic{};                 // the logic-op variant (VSM_LINK_LOGIC_OP) when logic.op != 0
    ProgramRef prog;                  // the variant's link (only the vertex MSL differs from the base, and for
                                      // points the fragment MSL when it reads gl_PointCoord)
    id<MTLFunction> vertex = nil;
    id<MTLFunction> fragment = nil;   // nil: the base link's (Exec::fragment)
    bool failed = false;
};

struct Exec {
    ProgramRef prog;                  // base link
    const vsm_reflection *r = nullptr;
    // What a variant link needs: the compiled sources and the options of this link.
    std::shared_ptr<CompiledSource> vs, fs;
    std::vector<std::string> bindingNames;
    std::vector<vsm_name_binding> bindings;
    uint32_t linkFlags = 0;           // vsm_link_options.flags of the base link (variants link with the same)
    std::vector<std::string> fragNames;           // glBindFragDataLocation at link time (any-mod pass)
    std::vector<vsm_name_binding> fragBindings;
    // Loose uniforms: one CPU block per stage, plus whether it changed since it was last bound.
    std::vector<uint8_t> block[2];
    bool changed[2] = {true, true};
    std::vector<Loc> locs;
    std::vector<GLint> units;         // texture slot s -> GL texture unit (glUniform1i on the sampler)
    std::vector<GLuint> blockBindings; // uniform block k -> GL binding point (glUniformBlockBinding)
    // Backend reflection.
    std::vector<m4::AttribInfo> attribs;
    std::vector<m4::SamplerInfo> samplers;
    std::vector<m4::UniformBlockInfo> blocks;
    m4::Reflection refl{};
    uint16_t floatAttribMask = 0;     // base locations of float-typed inputs (candidates for integer feeds)
    uint16_t intAttribMask = 0, uintAttribMask = 0; // int / uint inputs (feeds for 8/16-bit data of the other signedness)
    // Metal.
    bool metalTried = false, metalFailed = false;
    id<MTLFunction> fragment = nil;
    std::vector<Variant> variants;    // [0] = the base link (feedKey 0); variantId = index
    uint64_t lastFeedKey = ~0ull;     // feed key | points << 32 of the last functions() call
    uint32_t lastVariant = 0;
};

struct ProgramPriv {
    std::shared_ptr<Exec> exec;       // drawn with; null when never linked successfully
    std::shared_ptr<Exec> last;       // result of the last link (null: it failed)
    bool validateStatus = false;
    // any-mod pass (introspect.mm): glBindFragDataLocation (applies at the next link), glProgramParameteri.
    std::map<std::string, GLuint> fragDataBindings;
    bool separable = false, binaryRetrievableHint = false;
};

inline ShaderPriv *shaderPriv(Shader *s) { return static_cast<ShaderPriv *>(s->priv); }
inline ProgramPriv *programPriv(Program *p) { return static_cast<ProgramPriv *>(p->priv); }
ShaderPriv *ensureShaderPriv(Shader *s);
ProgramPriv *ensureProgramPriv(Program *p);

// ---- caches (cache.mm) ---------------------------------------------------------------------------------------------
struct CacheStats {
    uint64_t compiles = 0, compileCacheHits = 0;           // glCompileShader: translator runs / served from cache
    uint64_t lazyCompiles = 0;                              // translator compiles deferred to a link that missed
    uint64_t links = 0, linkMemoryHits = 0, linkDiskHits = 0; // glLinkProgram + variants
    uint64_t diskWrites = 0, diskReadFailures = 0;
    uint64_t metalLibraries = 0, metalLibraryHits = 0;
    double compileMs = 0, linkMs = 0, metalMs = 0, diskMs = 0;
};
extern CacheStats cstats;

// glCompileShader through the cache. Identical (stage, source) pairs share one immutable CompiledSource while it
// is alive; a disk hit gives status and log without running the translator (it runs later if a link needs it).
std::shared_ptr<CompiledSource> compileShared(int stage, const std::string &source);
// glLinkProgram through the cache.
ProgramRef linkCached(CompiledSource *vs, CompiledSource *fs, const vsm_link_options &opt);
// A Metal library for MSL text, cached by content. nil + *error on failure.
id<MTLLibrary> libraryFor(const char *msl, size_t length, std::string *error);
void resetCaches();                   // context reset: drop the in-memory caches
// Disk cache directory in use ("" = disabled). Env VSMETAL_SHADER_CACHE: a directory, or "off".
const std::string &cacheDirectory();
void setCacheDirectoryForTesting(const char *dir); // null = re-read the environment

// ---- metal.mm ---------------------------------------------------------------------------------------------------
// Creates the base Metal functions of a link (normally on the first m4::functions call). Sets metalFailed on error.
void prepareMetal(Exec *e, GLuint program);
extern bool gEagerMetal; // VSMETAL_M4_EAGER_METAL=1: create them at glLinkProgram (diagnostics, replays without draws)

// varying trim (translator VSM_LINK_TRIM_VARYINGS): on unless VSMETAL_TRIM_VARYINGS=0
// or vsm_set_diagnostic("trim_varyings", 0). Takes effect at the next glLinkProgram. Part of the cache key (link flags).
extern bool gTrimVaryings;
void reloadTrimSetting();             // re-read the environment (tests)

// ---- screentri.mm -------------------------------------------------------------------------------------------------
// True if the vertex source's gl_Position is provably the screen-covering triangle from gl_VertexID (see the file).
bool vertexIsScreenTriangle(const std::string &source);

// ---- uniforms.mm -------------------------------------------------------------------------------------------------
void buildLocations(Exec *e);
void forgetBindings();               // context reset: what bindUniforms last bound is unknown
extern size_t gBytesLimit;            // blocks up to this size are bound with set*Bytes
extern uint64_t gBindCount, gBindSkipped;

} // namespace m4i

namespace m4 {
// Test hooks (not part of modules.h).
m4i::Exec *execForTesting(Program *p);
}
} // namespace vsm
