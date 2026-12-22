// A small reader for the SPIR-V glslang produces: just enough structure for the link-time questions SPIRV-Cross
// does not answer (static use per stage, GLSL uniform initialisers, what a flat output depends on), and for two
// rewrites done before SPIRV-Cross runs (dropping the initialiser carriers, demoting unread vertex outputs).
#ifndef VSM_SPV_SCAN_H
#define VSM_SPV_SCAN_H

#include <cstdint>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace vsm {

enum : uint32_t { kDepVertexId = 1u << 30, kDepInstanceId = 1u << 31 };  // bits 0..29: index into Stage::inputs

// Shape of a GLSL type as far as interface matching and GL type reporting need it.
struct TypeShape {
    enum Base : uint8_t { Void, Bool, Int, UInt, Float, Struct, Image, Other } base = Other;
    uint8_t rows = 1;        // vector size
    uint8_t columns = 1;     // matrix columns
    std::vector<uint32_t> array;   // outermost first; empty when not an array
    std::string signature;         // canonical text, equal for equal types ("f3", "m4x4", "i1[2]", "{f3,f1}")
    uint32_t slots() const;        // interface locations consumed
};

struct InterfaceVar {
    uint32_t id = 0;
    std::string name;
    TypeShape type;
    int32_t location = -1;       // explicit layout(location) only
    bool flat = false, noperspective = false, centroid = false;
    bool used = false;           // statically referenced by code reachable from main()
    uint32_t deps = 0;           // vertex outputs: what the stored values depend on (kDep* and Stage::inputs bits)
};

struct InitValue {                // one `uniform T name = constant;`
    std::string name;
    TypeShape::Base base = TypeShape::Float;
    std::vector<uint32_t> scalars;   // flattened: array elements, then columns, then rows
};

struct StageScan {
    bool valid = false;
    std::string error;
    std::vector<InterfaceVar> inputs;    // user in variables (vertex: attributes, fragment: varyings)
    std::vector<InterfaceVar> outputs;   // user out variables (vertex: varyings, fragment: colour outputs)
    std::vector<InitValue> initialisers;
    std::unordered_set<uint32_t> used_globals;   // ids of every global variable referenced by reachable code
    // Referenced by any function body, called or not. Apple's GL reports a uniform as active on this basis
    // (glGetUniformLocation answers for a uniform that only an uncalled function reads).
    std::unordered_set<uint32_t> named_globals;
    std::unordered_map<uint32_t, std::unordered_set<uint32_t>> named_members;   // block variable id -> member indices
    bool uses_frag_coord = false, uses_point_coord = false, uses_front_facing = false, writes_frag_depth = false;
    bool uses_vertex_id = false, uses_instance_id = false, writes_point_size = false, uses_clip_distance = false;
    bool uses_discard = false, uses_derivatives = false;
};

// Reads `spirv`, fills `out`, and removes the uniform-initialiser carrier variables (see compile.cpp) in place.
void scan_stage(std::vector<uint32_t> &spirv, StageScan &out);

// Turns the given interface variables into module-private globals, so SPIRV-Cross does not emit them as stage
// inputs or outputs. For vertex outputs nobody reads, the Metal compiler then deletes whatever only fed them;
// for fragment inputs nobody writes, `zero_initialise` makes them read as zero.
void demote_variables(std::vector<uint32_t> &spirv, const std::unordered_set<uint32_t> &variable_ids, bool zero_initialise);

// Writes every float matrix x vector and matrix x matrix product out as the column-by-column chain of fused
// multiply-adds Apple's GL evaluates (see the definition).
void expand_matrix_products(std::vector<uint32_t> &spirv);

// Vertex stage: the ids of the functions the vertex position depends on (not the entry point).
std::unordered_set<uint32_t> position_functions(std::vector<uint32_t> &spirv);

}  // namespace vsm
#endif
