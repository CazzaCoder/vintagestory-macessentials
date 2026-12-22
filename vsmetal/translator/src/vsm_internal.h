// Internal object layouts shared by the translation units of vsm_shader.
#ifndef VSM_INTERNAL_H
#define VSM_INTERNAL_H

#include "../include/vsm_shader.h"
#include "spv_scan.h"

#include <set>
#include <string>
#include <unordered_map>
#include <vector>

struct vsm_shader {
    int stage = VSM_STAGE_VERTEX;
    bool ok = false;
    std::string log;
    std::vector<uint32_t> spirv;   // initialiser carriers already removed
    vsm::StageScan scan;
    // Loose uniforms declared `bool` / `bvecN` in the source. glslang's relaxed mode stores them as uint in the
    // packed block, and the SPIR-V does not say they were bools; the linker reports them as GL_BOOL*.
    std::set<std::string> bool_uniforms;
};

// A table of C structs whose `name` members point into strings owned alongside.
template <typename T> struct NamedTable {
    std::vector<T> items;
    std::vector<std::string> names;
    T &add(const std::string &name)
    {
        items.emplace_back();
        names.push_back(name);
        return items.back();
    }
    void fix_pointers()
    {
        for (size_t i = 0; i < items.size(); i++) items[i].name = names[i].c_str();
    }
    int32_t find(const char *name) const
    {
        for (size_t i = 0; i < names.size(); i++)
            if (names[i] == name) return int32_t(i);
        return -1;
    }
};

struct vsm_program {
    bool ok = false;
    std::string log;
    std::string msl[VSM_STAGE_COUNT];
    uint32_t flags = 0;
    int32_t uniform_buffer_slot = 0;
    int32_t texture_slot_count = 0;
    NamedTable<vsm_uniform> uniforms;
    NamedTable<vsm_sampler> samplers;
    NamedTable<vsm_uniform_block> blocks;
    NamedTable<vsm_storage_block> storage_blocks;
    NamedTable<vsm_attribute> attributes;
    NamedTable<vsm_frag_output> frag_outputs;
    NamedTable<vsm_varying> varyings;
    std::vector<uint8_t> block_data[VSM_STAGE_COUNT];

    // Derived by finish(): never serialised.
    std::vector<vsm_location> locations;
    std::unordered_map<std::string, int32_t> uniform_by_name;   // "name" (and "name[0]" for arrays) -> uniform index
    vsm_reflection view {};

    void finish();   // assigns nothing: builds locations, the name map and the C view from the tables
};

namespace vsm {
uint32_t gl_type_of(TypeShape::Base base, unsigned columns, unsigned rows);

// varying_pack.cpp: rewrites both stages' MSL so smooth float varyings share vectors. Off, Pack (bit-exact)
// and two measurement-only modes. False: the text did not have the expected shape and was left unchanged.
enum class VaryingPackMode { Off, Pack, Half, Extra };
bool pack_varyings(std::string &vertex_msl, std::string &fragment_msl, VaryingPackMode mode);
// varying_pack.cpp: removes unread components and uniform-copy outputs (exact). *forwards: the fragment stage now
// reads the vertex stage's loose-uniform block at buffer kTrimVertexBlockSlot.
constexpr int kTrimVertexBlockSlot = 15; // fragment side: 0 internal passes, 16-29 uniforms, 30 points
bool trim_varyings(std::string &vertex_msl, std::string &fragment_msl, bool *forwards);
}

#endif
