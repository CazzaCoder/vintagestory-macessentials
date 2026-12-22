// glLinkProgram: match the two stages the way OpenGL does, decide every location and Metal slot, translate each
// stage's SPIR-V to MSL with SPIRV-Cross, and build the reflection tables.
#include "vsm_internal.h"
#include <cstdlib>
#include <cstring>

#include <spirv_cross/spirv_msl.hpp>
#include <spirv_cross/spirv_parser.hpp>

#include <algorithm>
#include <map>
#include <unordered_set>
#include <memory>
#include <set>

using namespace spirv_cross;

namespace vsm {

uint32_t gl_type_of(TypeShape::Base base, unsigned columns, unsigned rows)
{
    if (columns > 1) {
        static const uint32_t mat[3][3] = { { 0x8B5A, 0x8B65, 0x8B66 },     // mat2, mat2x3, mat2x4
                                            { 0x8B67, 0x8B5B, 0x8B68 },     // mat3x2, mat3, mat3x4
                                            { 0x8B69, 0x8B6A, 0x8B5C } };   // mat4x2, mat4x3, mat4
        return columns <= 4 && rows >= 2 && rows <= 4 ? mat[columns - 2][rows - 2] : 0;
    }
    if (rows < 1 || rows > 4) return 0;
    switch (base) {
    case TypeShape::Float: return rows == 1 ? 0x1406 : 0x8B50 + rows - 2;
    case TypeShape::Int: return rows == 1 ? 0x1404 : 0x8B53 + rows - 2;
    case TypeShape::UInt: return rows == 1 ? 0x1405 : 0x8DC6 + rows - 2;
    case TypeShape::Bool: return rows == 1 ? 0x8B56 : 0x8B57 + rows - 2;
    default: return 0;
    }
}

}  // namespace vsm

namespace {

using vsm::InterfaceVar;
using vsm::StageScan;
using vsm::TypeShape;

const char kDefaultBlock[] = "VsmUniforms";

uint8_t base_of(TypeShape::Base b)
{
    switch (b) {
    case TypeShape::Int: return VSM_BASE_INT;
    case TypeShape::UInt: return VSM_BASE_UINT;
    case TypeShape::Bool: return VSM_BASE_BOOL;
    default: return VSM_BASE_FLOAT;
    }
}

TypeShape::Base base_of(SPIRType::BaseType b)
{
    switch (b) {
    case SPIRType::Boolean: return TypeShape::Bool;
    case SPIRType::Int: return TypeShape::Int;
    case SPIRType::UInt: return TypeShape::UInt;
    case SPIRType::Float: return TypeShape::Float;
    case SPIRType::Struct: return TypeShape::Struct;
    default: return TypeShape::Other;
    }
}

uint32_t sampler_gl_type(const SPIRType &t, TypeShape::Base sampled, uint8_t &dimension)
{
    const bool shadow = t.image.depth, arrayed = t.image.arrayed;
    const int cls = sampled == TypeShape::Int ? 1 : sampled == TypeShape::UInt ? 2 : 0;
    switch (t.image.dim) {
    case spv::Dim1D:
        dimension = VSM_TEX_1D;
        return shadow ? 0x8B61 : 0x8B5D;
    case spv::Dim2D:
        if (t.image.ms) { // GL_SAMPLER_2D_MULTISAMPLE(_ARRAY) and the int / uint forms
            dimension = arrayed ? VSM_TEX_2D_MS_ARRAY : VSM_TEX_2D_MS;
            if (arrayed) return cls == 1 ? 0x910C : cls == 2 ? 0x910D : 0x910B;
            return cls == 1 ? 0x9109 : cls == 2 ? 0x910A : 0x9108;
        }
        dimension = arrayed ? VSM_TEX_2D_ARRAY : VSM_TEX_2D;
        if (arrayed) return shadow ? 0x8DC4 : cls == 1 ? 0x8DCF : cls == 2 ? 0x8DD7 : 0x8DC1;
        return shadow ? 0x8B62 : cls == 1 ? 0x8DCA : cls == 2 ? 0x8DD2 : 0x8B5E;
    case spv::Dim3D:
        dimension = VSM_TEX_3D;
        return cls == 1 ? 0x8DCB : cls == 2 ? 0x8DD3 : 0x8B5F;
    case spv::DimCube:
        dimension = arrayed ? VSM_TEX_CUBE_ARRAY : VSM_TEX_CUBE;
        return shadow ? 0x8DC5 : cls == 1 ? 0x8DCC : cls == 2 ? 0x8DD4 : 0x8B60;
    case spv::DimBuffer:
        dimension = VSM_TEX_BUFFER;
        return 0x8DC2;
    default:
        dimension = VSM_TEX_2D;
        return 0;
    }
}

// One leaf of a uniform block, in GL's naming.
struct Leaf {
    std::string name;
    TypeShape::Base base = TypeShape::Float;
    uint8_t columns = 1, rows = 1;
    int32_t array_size = 1, offset = 0, array_stride = 0, matrix_stride = 0;
    bool active = false;
    std::string signature() const
    {
        return std::to_string(int(base)) + ":" + std::to_string(columns) + "x" + std::to_string(rows) + "[" + std::to_string(array_size) + "]";
    }
};

void flatten_block(const Compiler &c, const SPIRType &type, uint32_t base_offset, const std::string &prefix,
                   const std::set<uint32_t> *active_members, std::vector<Leaf> &out)
{
    for (uint32_t i = 0; i < uint32_t(type.member_types.size()); i++) {
        const SPIRType &mt = c.get_type(type.member_types[i]);
        const std::string name = prefix + c.get_member_name(type.self, i);
        const uint32_t offset = base_offset + c.type_struct_member_offset(type, i);
        const bool active = !active_members || active_members->count(i);
        const int32_t count = mt.array.empty() ? 1 : int32_t(mt.array.back());
        const int32_t stride = mt.array.empty() ? 0 : int32_t(c.type_struct_member_array_stride(type, i));
        if (mt.basetype == SPIRType::Struct) {
            std::set<uint32_t> all;
            for (uint32_t m = 0; m < uint32_t(mt.member_types.size()); m++) all.insert(m);
            for (int32_t e = 0; e < count; e++) {
                std::string p = mt.array.empty() ? name + "." : name + "[" + std::to_string(e) + "].";
                flatten_block(c, mt, offset + uint32_t(e * stride), p, active ? &all : nullptr, out);
                if (!active) for (size_t k = out.size(); k-- > 0 && out[k].name.compare(0, p.size(), p) == 0;) out[k].active = false;
            }
            continue;
        }
        Leaf leaf;
        leaf.name = name;
        leaf.base = base_of(mt.basetype);
        leaf.columns = uint8_t(mt.columns);
        leaf.rows = uint8_t(mt.vecsize);
        leaf.array_size = count;
        leaf.offset = int32_t(offset);
        leaf.array_stride = stride;
        leaf.matrix_stride = mt.columns > 1 ? int32_t(c.type_struct_member_matrix_stride(type, i)) : 0;
        leaf.active = active;
        out.push_back(std::move(leaf));
    }
}

struct SamplerInfo {
    uint32_t id = 0;
    std::string name;
    uint32_t gl_type = 0;
    uint8_t dimension = 0, base = 0;
    bool shadow = false;
    bool emitted = false;   // reachable code samples it: it is in the MSL
    int32_t array_size = 1;
};

struct BlockInfo {
    uint32_t id = 0;
    std::string name, prefix;
    int32_t size = 0, binding = 0;
    std::vector<Leaf> leaves;
};

// Everything known about one stage while linking.
struct Stage {
    int index = 0;
    const vsm_shader *shader = nullptr;
    std::vector<uint32_t> spirv;
    std::unique_ptr<CompilerMSL> cross;
    uint32_t default_block_id = 0;
    int32_t default_block_size = 0;
    std::vector<Leaf> loose;
    std::vector<SamplerInfo> samplers;
    std::vector<BlockInfo> blocks, storage;
    spv::ExecutionModel model() const { return index == VSM_STAGE_VERTEX ? spv::ExecutionModelVertex : spv::ExecutionModelFragment; }

    void open()
    {
        Parser parser(spirv);
        parser.parse();
        // GLSL functions may be called anything Metal's standard library also defines (the game has its own
        // atan2, Farseer a bias): give every user function a name the library cannot have.
        ParsedIR &ir = parser.get_parsed_ir();
        ir.for_each_typed_id<SPIRFunction>([&](uint32_t id, SPIRFunction &) {
            std::string name = ir.get_name(id);
            name.resize(std::min(name.size(), name.find('(')));   // glslang appends the mangled parameter list
            if (id != ir.default_entry_point && !name.empty()) ir.set_name(id, name + "_fn");
        });
        cross.reset(new CompilerMSL(std::move(ir)));
        // SPIRV-Cross only emits what reachable code uses. "Active" in the GL sense is wider (see StageScan), so
        // the uniform tables are built from every resource the shader text names.
        auto reachable = cross->get_active_interface_variables();
        ShaderResources res = cross->get_shader_resources();
        const vsm::StageScan &scan = shader->scan;

        for (const Resource &r : res.uniform_buffers) {
            const SPIRType &type = cross->get_type(r.base_type_id);
            std::set<uint32_t> used;
            auto members = scan.named_members.find(r.id);
            if (members != scan.named_members.end()) used.insert(members->second.begin(), members->second.end());
            const bool emitted = reachable.count(r.id) != 0;
            if (r.name == kDefaultBlock) {
                default_block_id = emitted ? uint32_t(r.id) : 0;
                // Metal sizes the struct to a multiple of its alignment: 16 bytes for any std140 block.
                default_block_size = (int32_t(cross->get_declared_struct_size(type)) + 15) & ~15;
                flatten_block(*cross, type, 0, "", &used, loose);
                // Apple's GL also keeps a uniform active when all that mentions it is its own initialiser.
                for (const vsm::InitValue &init : scan.initialisers)
                    for (Leaf &leaf : loose) if (leaf.name == init.name) leaf.active = true;
            } else {
                if (!emitted) continue;
                BlockInfo b;
                b.id = r.id;
                b.name = r.name;
                b.size = int32_t(cross->get_declared_struct_size(type));
                b.binding = cross->has_decoration(r.id, spv::DecorationBinding) ? int32_t(cross->get_decoration(r.id, spv::DecorationBinding)) : 0;
                // GL names members of a block that has an instance name "Block.member".
                b.prefix = cross->get_name(r.id).empty() ? "" : r.name + ".";
                flatten_block(*cross, type, 0, b.prefix, &used, b.leaves);
                blocks.push_back(std::move(b));
            }
        }
        for (const Resource &r : res.storage_buffers) {   // GLSL 4.30 `buffer` blocks: the game's USESSBO path
            if (!reachable.count(r.id)) continue;
            BlockInfo b;
            b.id = r.id;
            b.name = r.name;
            b.binding = cross->has_decoration(r.id, spv::DecorationBinding) ? int32_t(cross->get_decoration(r.id, spv::DecorationBinding)) : 0;
            storage.push_back(std::move(b));
        }
        for (const Resource &r : res.sampled_images) {
            if (!scan.named_globals.count(r.id)) continue;
            const SPIRType &type = cross->get_type(r.type_id);
            SamplerInfo s;
            s.id = r.id;
            s.emitted = reachable.count(r.id) != 0;
            s.name = r.name;
            TypeShape::Base sampled = base_of(cross->get_type(type.image.type).basetype);
            s.gl_type = sampler_gl_type(type, sampled, s.dimension);
            s.base = base_of(sampled);
            s.shadow = type.image.depth;
            s.array_size = type.array.empty() ? 1 : int32_t(type.array.back());
            samplers.push_back(std::move(s));
        }
        cross->set_enabled_interface_variables(std::move(reachable));
    }
};

struct Linker {
    vsm_program &prog;
    const vsm_link_options &opt;
    Stage stage[VSM_STAGE_COUNT];
    bool failed = false;

    Linker(vsm_program &p, const vsm_link_options &o) : prog(p), opt(o) {}
    void error(const std::string &text) { prog.log += "ERROR: " + text + "\n"; failed = true; }
    void warning(const std::string &text) { prog.log += "WARNING: " + text + "\n"; }

    static const InterfaceVar *by_name(const std::vector<InterfaceVar> &list, const std::string &name)
    {
        for (const InterfaceVar &v : list) if (v.name == name) return &v;
        return nullptr;
    }
    static int32_t bound_location(const vsm_name_binding *b, int32_t n, const std::string &name)
    {
        int32_t found = -1;
        for (int32_t i = 0; i < n; i++) if (b[i].name && name == b[i].name) found = b[i].location;   // last call wins
        return found;
    }

    // Variables without a location get the lowest free ones in name order. GL leaves the order to the driver
    // (Apple's follows neither declaration nor name order), so a program that depends on it must ask for the
    // locations, and then any deterministic order will do.
    static std::vector<size_t> by_name_order(const std::vector<InterfaceVar> &list)
    {
        std::vector<size_t> order(list.size());
        for (size_t i = 0; i < order.size(); i++) order[i] = i;
        std::sort(order.begin(), order.end(), [&](size_t a, size_t b) { return list[a].name < list[b].name; });
        return order;
    }

    // Lowest run of `slots` free locations.
    static int32_t take_free(std::vector<bool> &used, uint32_t slots)
    {
        for (uint32_t at = 0;; at++) {
            if (used.size() < at + slots) used.resize(at + slots, false);
            bool free_run = true;
            for (uint32_t i = 0; i < slots; i++) free_run = free_run && !used[at + i];
            if (!free_run) continue;
            for (uint32_t i = 0; i < slots; i++) used[at + i] = true;
            return int32_t(at);
        }
    }
    static void mark(std::vector<bool> &used, int32_t at, uint32_t slots)
    {
        if (used.size() < size_t(at) + slots) used.resize(size_t(at) + slots, false);
        for (uint32_t i = 0; i < slots; i++) used[size_t(at) + i] = true;
    }

    // ---- varyings ---------------------------------------------------------------------------------------------
    // Rules and wording follow Apple's GL (probed with the macOS 27 driver): a fragment input counts as read, and
    // a vertex output as written, when code reachable from main() names it at all.
    std::map<uint32_t, int32_t> vs_out_location, fs_in_location;   // variable id -> location
    std::unordered_set<uint32_t> vs_dead, fs_orphans;

    void match_varyings()
    {
        const StageScan &vs = stage[0].shader->scan, &fs = stage[1].shader->scan;
        const bool lenient = (opt.flags & VSM_LINK_LENIENT_VARYINGS) != 0;
        for (const InterfaceVar &out : vs.outputs) {
            const InterfaceVar *in = by_name(fs.inputs, out.name);
            if (out.used && !(in && in->used)) warning("Output of vertex shader '" + out.name + "' not read by fragment shader");
        }
        for (const InterfaceVar &in : fs.inputs) {
            if (!in.used) continue;
            const InterfaceVar *out = by_name(vs.outputs, in.name);
            bool mismatch = out && (out->type.signature != in.type.signature || out->flat != in.flat ||
                                    out->noperspective != in.noperspective);
            if (mismatch) error("Input of fragment shader '" + in.name + "' differs in type/qualifiers to that written by vertex shader");
            if (mismatch || !out || !out->used) {
                if (lenient && !mismatch) {
                    warning("Input of fragment shader '" + in.name + "' not written by vertex shader: reads zero");
                    fs_orphans.insert(in.id);
                } else {
                    error("Input of fragment shader '" + in.name + "' not written by vertex shader");
                }
            }
        }
        if (failed) return;

        std::vector<bool> used;
        for (const InterfaceVar &out : vs.outputs) {
            if (!out.used) continue;   // SPIRV-Cross leaves unused interface variables out
            const InterfaceVar *in = by_name(fs.inputs, out.name);
            const bool read = in && in->used && !fs_orphans.count(in->id);
            vsm_varying &v = prog.varyings.add(out.name);
            v.gl_type = vsm::gl_type_of(out.type.base, out.type.columns, out.type.rows);
            v.array_size = out.type.array.empty() ? 1 : int32_t(out.type.array[0]);
            v.interpolation = out.flat ? VSM_INTERP_FLAT : out.noperspective ? VSM_INTERP_NOPERSPECTIVE : VSM_INTERP_SMOOTH;
            v.read_by_fragment = read;
            v.location = -1;
            v.flat_attrib_mask = out.deps;   // stage-input bits for now: translated in assign_attributes()
            v.flat_uses_vertex_id = (out.deps & vsm::kDepVertexId) != 0;
            v.flat_uses_instance_id = (out.deps & vsm::kDepInstanceId) != 0;
            if (!read && !(opt.flags & VSM_LINK_KEEP_DEAD_OUTPUTS)) {
                v.dropped = 1;
                vs_dead.insert(out.id);
                continue;
            }
            v.location = take_free(used, out.type.slots());
            vs_out_location[out.id] = v.location;
            if (read) fs_in_location[in->id] = v.location;
        }
    }

    // ---- vertex attributes ------------------------------------------------------------------------------------
    std::map<uint32_t, int32_t> attrib_location;

    void assign_attributes()
    {
        const StageScan &vs = stage[0].shader->scan;
        std::vector<bool> used;
        std::vector<int32_t> location(vs.inputs.size(), -1);
        for (size_t i = 0; i < vs.inputs.size(); i++) {   // explicit and bound locations first, as GL does
            const InterfaceVar &in = vs.inputs[i];
            if (!in.used) continue;
            int32_t loc = in.location >= 0 ? in.location : bound_location(opt.attrib_bindings, opt.attrib_binding_count, in.name);
            if (loc < 0) continue;
            location[i] = loc;
            mark(used, loc, in.type.slots());
        }
        for (size_t i : by_name_order(vs.inputs))
            if (vs.inputs[i].used && location[i] < 0) location[i] = take_free(used, vs.inputs[i].type.slots());
        for (size_t i = 0; i < vs.inputs.size(); i++) {
            const InterfaceVar &in = vs.inputs[i];
            if (!in.used) continue;
            if (location[i] + int32_t(in.type.slots()) > 31) { error("Too many vertex attributes"); return; }
            attrib_location[in.id] = location[i];
            vsm_attribute &a = prog.attributes.add(in.name);
            a.gl_type = vsm::gl_type_of(in.type.base, in.type.columns, in.type.rows);
            a.location = location[i];
            a.base_type = base_of(in.type.base);
            a.columns = in.type.columns;
            a.rows = in.type.rows;
            // Feeds: a float input fed with 32-bit integer data is declared int/uint; an integer input fed with 8/16-bit
            // data of the other signedness is declared with the data's signedness (Metal refuses the format otherwise).
            // A feed that names the input's own signedness changes nothing.
            a.feed = VSM_ATTRIB_FEED_NATIVE;
            for (int32_t f = 0; f < opt.attrib_feed_count; f++) {
                if (opt.attrib_feeds[f].location != a.location) continue;
                const int32_t feed = opt.attrib_feeds[f].feed;
                if (a.base_type == VSM_BASE_FLOAT || (a.base_type == VSM_BASE_INT && feed == VSM_ATTRIB_FEED_UINT) ||
                    (a.base_type == VSM_BASE_UINT && feed == VSM_ATTRIB_FEED_SINT))
                    a.feed = uint8_t(feed);
            }
        }
        // Flat dependencies: stage-input bits -> attribute-location bits.
        for (vsm_varying &v : prog.varyings.items) {
            uint32_t bits = v.flat_attrib_mask, mask = 0;
            for (size_t i = 0; i < vs.inputs.size() && i < 30; i++)
                if ((bits >> i) & 1u)
                    for (uint32_t s = 0; s < vs.inputs[i].type.slots(); s++)
                        if (location[i] >= 0 && location[i] + int32_t(s) < 32) mask |= 1u << (location[i] + s);
            v.flat_attrib_mask = mask;
            if (v.interpolation == VSM_INTERP_FLAT && v.read_by_fragment) {
                prog.flags |= VSM_PROG_HAS_FLAT_VARYINGS;
                if (mask || v.flat_uses_vertex_id) prog.flags |= VSM_PROG_FLAT_MAY_DIFFER;
            }
        }
    }

    // ---- fragment outputs -------------------------------------------------------------------------------------
    std::map<uint32_t, int32_t> frag_location;

    void assign_frag_outputs()
    {
        const StageScan &fs = stage[1].shader->scan;
        std::vector<bool> used;
        std::vector<int32_t> location(fs.outputs.size(), -1);
        for (size_t i = 0; i < fs.outputs.size(); i++) {
            const InterfaceVar &o = fs.outputs[i];
            int32_t loc = o.location >= 0 ? o.location : bound_location(opt.frag_data_bindings, opt.frag_data_binding_count, o.name);
            if (loc < 0) continue;
            location[i] = loc;
            mark(used, loc, o.type.slots());
        }
        for (size_t i : by_name_order(fs.outputs))
            if (location[i] < 0) location[i] = take_free(used, fs.outputs[i].type.slots());
        for (size_t i = 0; i < fs.outputs.size(); i++) {
            const InterfaceVar &o = fs.outputs[i];
            if (location[i] > 7) { error("Fragment output '" + o.name + "' is beyond colour attachment 7"); return; }
            frag_location[o.id] = location[i];
            if (!o.used) continue;   // declared but never written: not an active output
            vsm_frag_output &f = prog.frag_outputs.add(o.name);
            f.gl_type = vsm::gl_type_of(o.type.base, o.type.columns, o.type.rows);
            f.location = location[i];
            f.base_type = base_of(o.type.base);
            f.components = o.type.rows;
        }
    }

    // ---- uniforms ---------------------------------------------------------------------------------------------
    void merge_uniforms()
    {
        int32_t next_location = 0;
        // Loose uniforms: one entry per name, with the offset in each stage's own block.
        for (int s = 0; s < VSM_STAGE_COUNT; s++) {
            for (const Leaf &stored : stage[s].loose) {
                // A bool is stored as a 32-bit uint; report it as GL_BOOL* (glUniform* then stores 0 or 1).
                Leaf leaf = stored;
                if (leaf.base == TypeShape::UInt && leaf.columns <= 1 && stage[s].shader->bool_uniforms.count(leaf.name)) leaf.base = TypeShape::Bool;
                int32_t at = prog.uniforms.find(leaf.name.c_str());
                const Leaf *other = nullptr;
                if (s == 1) for (const Leaf &l : stage[0].loose) if (l.name == leaf.name) other = &l;
                if (other && other->signature() != stored.signature()) { error("Uniform type mismatch '" + leaf.name + "'"); continue; }
                if (!leaf.active) continue;
                if (at < 0) {
                    vsm_uniform &u = prog.uniforms.add(leaf.name);
                    at = int32_t(prog.uniforms.items.size() - 1);
                    u.gl_type = vsm::gl_type_of(leaf.base, leaf.columns, leaf.rows);
                    u.array_size = leaf.array_size;
                    u.location = next_location;
                    next_location += leaf.array_size;
                    u.block_index = -1;
                    u.sampler_index = -1;
                    u.offset[0] = u.offset[1] = -1;
                    u.array_stride = leaf.array_stride;
                    u.matrix_stride = leaf.matrix_stride;
                    u.base_type = base_of(leaf.base);
                    u.columns = leaf.columns;
                    u.rows = leaf.rows;
                }
                prog.uniforms.items[at].offset[s] = leaf.offset;
            }
        }
        // Samplers: one program-wide slot per sampler, used as texture and sampler index in both stages. A sampler
        // that only uncalled functions name is an active uniform with a location but no slot (slot -1).
        for (int s = 0; s < VSM_STAGE_COUNT; s++) {
            for (const SamplerInfo &info : stage[s].samplers) {
                int32_t at = prog.samplers.find(info.name.c_str());
                if (at >= 0) {
                    if (prog.samplers.items[at].gl_type != info.gl_type) { error("Uniform type mismatch '" + info.name + "'"); continue; }
                    if (info.emitted) prog.samplers.items[at].stage_mask |= uint8_t(1u << s);
                    continue;
                }
                vsm_uniform &u = prog.uniforms.add(info.name);
                u.gl_type = info.gl_type;
                u.array_size = info.array_size;
                u.location = next_location;
                next_location += info.array_size;
                u.block_index = -1;
                u.sampler_index = int32_t(prog.samplers.items.size());
                u.offset[0] = u.offset[1] = -1;
                u.base_type = VSM_BASE_INT;
                u.columns = u.rows = 1;
                vsm_sampler &smp = prog.samplers.add(info.name);
                smp.gl_type = info.gl_type;
                smp.uniform_index = int32_t(prog.uniforms.items.size() - 1);
                smp.array_size = info.array_size;
                smp.slot = -1;
                smp.dimension = info.dimension;
                smp.is_shadow = info.shadow;
                smp.base_type = info.base;
                smp.stage_mask = info.emitted ? uint8_t(1u << s) : 0;
            }
        }
        int32_t next_slot = 0;
        for (vsm_sampler &smp : prog.samplers.items) {
            if (!smp.stage_mask) continue;
            smp.slot = next_slot;
            next_slot += smp.array_size;
        }
        prog.texture_slot_count = next_slot;
        if (next_slot > 16) error("Too many samplers: " + std::to_string(next_slot) + " (Metal allows 16 sampler states per stage)");

        // Named uniform blocks.
        for (int s = 0; s < VSM_STAGE_COUNT; s++) {
            for (const BlockInfo &b : stage[s].blocks) {
                int32_t at = prog.blocks.find(b.name.c_str());
                if (at >= 0) {
                    if (prog.blocks.items[at].data_size != b.size) error("Uniform block '" + b.name + "' differs between the shaders");
                    prog.blocks.items[at].stage_mask |= uint8_t(1u << s);
                } else {
                    vsm_uniform_block &blk = prog.blocks.add(b.name);
                    at = int32_t(prog.blocks.items.size() - 1);
                    blk.data_size = b.size;
                    blk.initial_binding = b.binding;
                    blk.buffer_slot = prog.uniform_buffer_slot + 1 + at;
                    blk.stage_mask = uint8_t(1u << s);
                }
                for (const Leaf &leaf : b.leaves) {
                    if (!leaf.active || prog.uniforms.find(leaf.name.c_str()) >= 0) continue;
                    vsm_uniform &u = prog.uniforms.add(leaf.name);
                    u.gl_type = vsm::gl_type_of(leaf.base, leaf.columns, leaf.rows);
                    u.array_size = leaf.array_size;
                    u.location = -1;
                    u.block_index = at;
                    u.sampler_index = -1;
                    u.offset[0] = u.offset[1] = leaf.offset;
                    u.array_stride = leaf.array_stride;
                    u.matrix_stride = leaf.matrix_stride;
                    u.base_type = base_of(leaf.base);
                    u.columns = leaf.columns;
                    u.rows = leaf.rows;
                }
            }
        }
    }

    // Shader storage blocks take the buffer slots after the uniform blocks.
    void merge_storage_blocks()
    {
        for (int s = 0; s < VSM_STAGE_COUNT; s++)
            for (const BlockInfo &b : stage[s].storage) {
                int32_t at = prog.storage_blocks.find(b.name.c_str());
                if (at < 0) {
                    vsm_storage_block &blk = prog.storage_blocks.add(b.name);
                    at = int32_t(prog.storage_blocks.items.size() - 1);
                    blk.binding = b.binding;
                    blk.buffer_slot = prog.uniform_buffer_slot + 1 + int32_t(prog.blocks.items.size()) + at;
                }
                prog.storage_blocks.items[at].stage_mask |= uint8_t(1u << s);
            }
    }

    // Initial contents of each stage's packed block: zero, then the GLSL initialisers.
    void fill_block_defaults()
    {
        for (int s = 0; s < VSM_STAGE_COUNT; s++) {
            prog.block_data[s].assign(size_t(stage[s].default_block_size), 0);
            for (const vsm::InitValue &init : stage[s].shader->scan.initialisers) {
                for (const Leaf &leaf : stage[s].loose) {
                    if (leaf.name != init.name) continue;
                    size_t k = 0;
                    for (int32_t e = 0; e < leaf.array_size; e++)
                        for (int col = 0; col < leaf.columns; col++)
                            for (int row = 0; row < leaf.rows && k < init.scalars.size(); row++, k++) {
                                size_t at = size_t(leaf.offset) + size_t(e) * size_t(leaf.array_stride) +
                                            size_t(col) * size_t(leaf.matrix_stride) + size_t(row) * 4;
                                if (at + 4 <= prog.block_data[s].size()) memcpy(&prog.block_data[s][at], &init.scalars[k], 4);
                            }
                }
            }
        }
    }

    // ---- MSL --------------------------------------------------------------------------------------------------
    void translate(int s)
    {
        Stage &st = stage[s];
        CompilerMSL &c = *st.cross;
        CompilerGLSL::Options common = c.get_common_options();
        common.vertex.fixup_clipspace = true;                             // z' = (z + w) / 2, after main()
        common.vertex.flip_vert_y = !(opt.flags & VSM_LINK_NO_Y_FLIP);    // keep GL's row order in every target
        c.set_common_options(common);
        CompilerMSL::Options msl = c.get_msl_options();
        msl.platform = CompilerMSL::Options::macOS;
        msl.msl_version = opt.msl_version ? opt.msl_version : CompilerMSL::Options::make_msl_version(2, 4);
        msl.pad_fragment_output_components = true;   // a colour output narrower than its attachment is an error in Metal
        msl.enable_decoration_binding = false;
        c.set_msl_options(msl);

        if (s == VSM_STAGE_VERTEX) {
            for (const auto &kv : attrib_location) c.set_decoration(kv.first, spv::DecorationLocation, uint32_t(kv.second));
            for (const auto &kv : vs_out_location) c.set_decoration(kv.first, spv::DecorationLocation, uint32_t(kv.second));
        } else {
            for (const auto &kv : fs_in_location) c.set_decoration(kv.first, spv::DecorationLocation, uint32_t(kv.second));
            for (const auto &kv : frag_location) c.set_decoration(kv.first, spv::DecorationLocation, uint32_t(kv.second));
        }

        uint32_t binding = 0;
        auto bind = [&](uint32_t id, SPIRType::BaseType type, uint32_t count, uint32_t buffer, uint32_t texture) {
            c.set_decoration(id, spv::DecorationDescriptorSet, 0);
            c.set_decoration(id, spv::DecorationBinding, binding);
            MSLResourceBinding b;
            b.stage = st.model();
            b.basetype = type;
            b.desc_set = 0;
            b.binding = binding;
            b.count = count;
            b.msl_buffer = buffer;
            b.msl_texture = texture;
            b.msl_sampler = texture;
            c.add_msl_resource_binding(b);
            binding += count ? count : 1;
        };
        if (st.default_block_id) bind(st.default_block_id, SPIRType::Struct, 1, uint32_t(prog.uniform_buffer_slot), 0);
        for (const BlockInfo &b : st.blocks)
            bind(b.id, SPIRType::Struct, 1, uint32_t(prog.blocks.items[prog.blocks.find(b.name.c_str())].buffer_slot), 0);
        for (const BlockInfo &b : st.storage)
            bind(b.id, SPIRType::Struct, 1, uint32_t(prog.storage_blocks.items[prog.storage_blocks.find(b.name.c_str())].buffer_slot), 0);
        for (const SamplerInfo &info : st.samplers) {
            if (!info.emitted) continue;
            const vsm_sampler &smp = prog.samplers.items[prog.samplers.find(info.name.c_str())];
            bind(info.id, SPIRType::SampledImage, uint32_t(smp.array_size), 0, uint32_t(smp.slot));
        }
        std::unordered_set<uint32_t> position_fns;
        if (s == VSM_STAGE_VERTEX) position_fns = vsm::position_functions(st.spirv);
        prog.msl[s] = c.compile();
        if (s == VSM_STAGE_VERTEX) {
            apply_attribute_feeds(prog.msl[s]);
            std::vector<std::string> names;
            for (uint32_t id : position_fns) names.push_back(c.get_name(id));
            no_reassociation(prog.msl[s], names);
        }
        if (opt.flags & VSM_LINK_POINTS) {
            if (!(s == VSM_STAGE_VERTEX ? apply_point_size(prog.msl[s]) : apply_point_coord(prog.msl[s])))
                error(std::string("internal: the point variant could not be applied to the ") + (s == VSM_STAGE_VERTEX ? "vertex" : "fragment") + " stage");
        }
        if ((opt.flags & VSM_LINK_LOGIC_OP) && s == VSM_STAGE_FRAGMENT && !apply_logic_op(prog.msl[s]))
            error("internal: the logic-op variant could not be applied to the fragment stage");
    }

    // ---- the point variant (VSM_LINK_POINTS) ----------------------------------------------------------
    // Adds `constant float4& vsm_point [[buffer(point_buffer_slot)]]` to main0's parameters. The signature is one
    // line, `<stage> <type> main0(<params>)`.
    bool add_point_param(std::string &msl, const char *stage_word, size_t *body_begin)
    {
        const std::string head = std::string(stage_word) + " ";
        size_t at = msl.find(head);
        while (at != std::string::npos && at != 0 && msl[at - 1] != '\n') at = msl.find(head, at + 1);
        if (at == std::string::npos) return false;
        size_t open = msl.find(" main0(", at), eol = msl.find('\n', at);
        if (open == std::string::npos || eol == std::string::npos || open > eol) return false;
        open += 7;   // after "main0("
        const std::string param = "constant float4& vsm_point [[buffer(" + std::to_string(opt.point_buffer_slot) + ")]]";
        const bool empty = msl[open] == ')';
        msl.insert(open, empty ? param : param + ", ");
        size_t brace = msl.find("\n{\n", open);
        if (brace == std::string::npos) return false;
        *body_begin = brace + 3;
        return true;
    }

    // Vertex stage: [[point_size]] is always written, from glPointSize or gl_PointSize as GL selects, rounded and
    // clamped as Apple's GL does (vsm_shader.h, VSM_LINK_POINTS).
    bool apply_point_size(std::string &msl)
    {
        size_t s_begin = msl.find("struct main0_out\n{"), s_end = s_begin == std::string::npos ? s_begin : msl.find("};", s_begin);
        if (s_end == std::string::npos) return false;
        const bool writes = msl.substr(s_begin, s_end - s_begin).find("[[point_size]]") != std::string::npos;
        if (!writes) msl.insert(s_end, "    float gl_PointSize [[point_size]];\n");
        size_t body = 0;
        if (!add_point_param(msl, "vertex", &body)) return false;
        const std::string fix = writes
            ? "out.gl_PointSize = clamp(round(vsm_point.y != 0.0 ? out.gl_PointSize : vsm_point.x), 1.0, 64.0); "
            : "out.gl_PointSize = clamp(round(vsm_point.x), 1.0, 64.0); ";
        const std::string ret = "return out;";
        int n = 0;
        for (size_t at = msl.find(ret, body); at != std::string::npos; at = msl.find(ret, at + fix.size() + ret.size())) {
            msl.insert(at, fix);
            n++;
        }
        return n > 0;
    }

    // ---- the logic-op variant (VSM_LINK_LOGIC_OP) ----------------------------------------------------------
    // Each `TYPE NAME [[color(i)]];` member of main0_out with a logic target gets a framebuffer-fetch parameter
    // `TYPE vsm_fb<i> [[color(i)]]` on main0, and every `return out;` of main0 first runs the operation on it.
    static std::string logic_expr(uint32_t op)
    {
        switch (op) {
        case 0x1500: return "uint4(0u)";        // GL_CLEAR
        case 0x1501: return "(s & d)";          // GL_AND
        case 0x1502: return "(s & ~d)";         // GL_AND_REVERSE
        case 0x1503: return "s";                // GL_COPY
        case 0x1504: return "(~s & d)";         // GL_AND_INVERTED
        case 0x1505: return "d";                // GL_NOOP
        case 0x1506: return "(s ^ d)";          // GL_XOR
        case 0x1507: return "(s | d)";          // GL_OR
        case 0x1508: return "~(s | d)";         // GL_NOR
        case 0x1509: return "~(s ^ d)";         // GL_EQUIV
        case 0x150A: return "~d";               // GL_INVERT
        case 0x150B: return "(s | ~d)";         // GL_OR_REVERSE
        case 0x150C: return "~s";               // GL_COPY_INVERTED
        case 0x150D: return "(~s | d)";         // GL_OR_INVERTED
        case 0x150E: return "~(s & d)";         // GL_NAND
        case 0x150F: return "uint4(0xFFFFFFFFu)"; // GL_SET
        default: return "";
        }
    }

    bool apply_logic_op(std::string &msl)
    {
        const std::string expr = logic_expr(opt.logic_op);
        if (expr.empty()) return false;
        size_t s_begin = msl.find("struct main0_out\n{"), s_end = s_begin == std::string::npos ? s_begin : msl.find("};", s_begin);
        if (s_end == std::string::npos) return true;   // no colour outputs: nothing to do
        std::string params, code;
        for (int i = 0; i < 8; i++) {
            const vsm_logic_target &t = opt.logic_targets[i];
            if (t.kind == VSM_LOGIC_NONE) continue;
            const std::string tag = " [[color(" + std::to_string(i) + ")]];";
            size_t at = msl.find(tag, s_begin);
            if (at == std::string::npos || at > s_end) continue;   // the shader does not write this location
            size_t bol = msl.rfind('\n', at) + 1;
            std::string decl = msl.substr(bol, at - bol);           // "    float4 o"
            size_t b = decl.find_first_not_of(' '), sp = decl.rfind(' ');
            if (b == std::string::npos || sp == std::string::npos || sp <= b) return false;
            const std::string type = decl.substr(b, sp - b), name = decl.substr(sp + 1);
            const std::string fb = "vsm_fb" + std::to_string(i);
            params += (params.empty() ? "" : ", ") + type + " " + fb + " [[color(" + std::to_string(i) + ")]]";
            std::string mask = "uint4(", scale = "float4(";
            for (int c = 0; c < 4; c++) {
                const unsigned bits = t.bits[c] ? t.bits[c] : 8;
                const uint32_t m = bits >= 32 ? 0xFFFFFFFFu : ((1u << bits) - 1u);
                mask += std::to_string(m) + "u" + (c < 3 ? ", " : ")");
                scale += std::to_string(m) + ".0" + (c < 3 ? ", " : ")");
            }
            code += "        {\n";
            std::string bitsv = "uint4(", lo = "int4(", hi = "int4(";
            for (int c = 0; c < 4; c++) {
                const unsigned bits = t.bits[c] ? (t.bits[c] > 32 ? 32 : t.bits[c]) : 8;
                bitsv += std::to_string(bits) + "u" + (c < 3 ? ", " : ")");
                lo += (bits >= 32 ? std::string("int(0x80000000u)") : std::to_string(-(int64_t(1) << (bits - 1)))) + (c < 3 ? ", " : ")");
                hi += (bits >= 32 ? std::string("0x7FFFFFFF") : std::to_string((int64_t(1) << (bits - 1)) - 1)) + (c < 3 ? ", " : ")");
            }
            if (t.kind == VSM_LOGIC_UNORM) {
                // The source as GL converts it (round half up of the exact product, as Apple's GL), the destination
                // (an exact k / (2^b - 1)) back to k, and the result back to float, which Metal stores as k again.
                code += "            const uint4 b = " + bitsv + ";\n";
                code += "            const float4 o_ = float4(out." + name + "), f_ = float4(" + fb + ");\n";
                code += "            const uint4 s = uint4(vsm_unorm(o_.x, b.x), vsm_unorm(o_.y, b.y), vsm_unorm(o_.z, b.z), vsm_unorm(o_.w, b.w));\n";
                code += "            const uint4 d = uint4(vsm_unorm(f_.x, b.x), vsm_unorm(f_.y, b.y), vsm_unorm(f_.z, b.z), vsm_unorm(f_.w, b.w));\n";
                code += "            out." + name + " = decltype(out." + name + ")(float4(" + expr + " & " + mask + ") / " + scale + ");\n";
            } else if (t.kind == VSM_LOGIC_UINT) {   // the source saturated to the format first (Apple)
                code += "            const uint4 s = min(as_type<uint4>(out." + name + "), " + mask + "), d = as_type<uint4>(" + fb + ");\n";
                code += "            out." + name + " = as_type<decltype(out." + name + ")>(" + expr + " & " + mask + ");\n";
            } else {   // SINT: the source saturated, the low bits operated on and sign-extended back
                std::string sh = "uint4(";
                for (int c = 0; c < 4; c++) sh += std::to_string(32 - (t.bits[c] ? (t.bits[c] > 32 ? 32 : t.bits[c]) : 8)) + "u" + (c < 3 ? ", " : ")");
                code += "            const uint4 s = as_type<uint4>(clamp(as_type<int4>(out." + name + "), " + lo + ", " + hi + ")), d = as_type<uint4>(" + fb + ");\n";
                code += "            const uint4 k = " + sh + ";\n";
                code += "            out." + name + " = as_type<decltype(out." + name + ")>(as_type<int4>((" + expr + ") << k) >> int4(k));\n";
            }
            code += "        }\n";
        }
        if (params.empty()) return true;
        // main0's parameters
        size_t at = msl.find("fragment main0_out main0(");
        if (at == std::string::npos) return false;
        // v (saturated) * (2^b - 1) rounded half up, exactly: in 64-bit integers from v's bits, which fast-math cannot
        // reassociate (b <= 16: there is no wider normalised format).
        const std::string helper =
            "static inline uint vsm_unorm(float v, uint b)\n{\n"
            "    const uint bits = as_type<uint>(saturate(v));\n"
            "    if (bits < 0x00800000u) return 0u;\n"
            "    const int sh = 23 - (int(bits >> 23) - 127);\n"
            "    if (sh >= 63) return 0u;\n"
            "    const ulong n = ulong((bits & 0x7FFFFFu) | 0x800000u) * ulong((1u << b) - 1u);\n"
            "    return uint((n + (1ul << ulong(sh - 1))) >> ulong(sh));\n}\n\n";
        msl.insert(at, helper);
        at += helper.size();
        size_t open = at + std::string("fragment main0_out main0(").size();
        const bool empty = msl[open] == ')';
        msl.insert(open, empty ? params : params + ", ");
        size_t body = msl.find("\n{\n", open);
        if (body == std::string::npos) return false;
        const std::string ret = "return out;";
        const std::string pre = "{\n" + code + "        ";
        int n = 0;
        for (size_t r = msl.find(ret, body); r != std::string::npos; r = msl.find(ret, r + pre.size() + ret.size() + 2)) {
            msl.insert(r + ret.size(), "\n    }");
            msl.insert(r, pre);
            n++;
        }
        return n > 0;
    }

    // Fragment stage: gl_PointCoord with GL's origin.
    bool apply_point_coord(std::string &msl)
    {
        const std::string raw = "float2 gl_PointCoord [[point_coord]]";
        size_t at = msl.find(raw);
        if (at == std::string::npos) return true;   // the program does not read it: nothing to do
        msl.replace(at, raw.size(), "float2 vsm_point_coord [[point_coord]]");
        size_t body = 0;
        if (!add_point_param(msl, "fragment", &body)) return false;
        msl.insert(body, "    float2 gl_PointCoord = float2(vsm_point_coord.x, vsm_point.z != 0.0 ? 1.0 - vsm_point_coord.y : vsm_point_coord.y);\n");
        return true;
    }

    // Metal's fast-math lets the compiler reassociate floating-point expressions; Apple's GL compiler, measured on the
    // game's vertex warping (wind, water waves), keeps their order much more often. A different order moves a vertex by
    // an ulp or more, which moves texel and alpha-test edges by a pixel. The functions the vertex position depends on
    // are therefore compiled with reassociation off (`#pragma clang fp reassociate(off)` at the top of their body;
    // contraction into fused multiply-adds and the other fast-math rules stay on). Everything else keeps fast-math as
    // it is: elsewhere (lighting, fog) Apple's results match Metal's reassociated ones, and turning it off there
    // makes them differ (PIX report).
    static void no_reassociation(std::string &msl, std::vector<std::string> names)
    {
        std::sort(names.begin(), names.end());   // overloads share a name: one pragma per definition
        names.erase(std::unique(names.begin(), names.end()), names.end());
        for (const std::string &name : names) {
            if (name.empty()) continue;
            const std::string needle = " " + name + "(";
            for (size_t at = msl.find(needle); at != std::string::npos; at = msl.find(needle, at + needle.size())) {
                size_t bol = msl.rfind('\n', at);
                size_t eol = msl.find('\n', at);
                if (bol == std::string::npos || eol == std::string::npos || eol + 2 >= msl.size()) continue;
                if (msl[bol + 1] == ' ' || msl[bol + 1] == '\t' || msl.compare(eol + 1, 2, "{\n") != 0) continue;   // not a definition
                msl.insert(eol + 3, "#pragma clang fp reassociate(off)\n");
            }
        }
    }

    // Inputs with a feed: declare the stage input with the feed's integer type and convert where it is read, to
    // float (float inputs fed 32-bit integers) or to the input's own integer type (integer inputs fed 8/16-bit data
    // of the other signedness: int(uint) zero-extends, uint(int) keeps the sign-extended bits, as GL does).
    // SPIRV-Cross has no option for this, so the generated text is edited: the members of main0_in are one per line,
    // `    float4 name [[attribute(n)]];`, and are only ever read as `in.name`.
    void apply_attribute_feeds(std::string &msl)
    {
        std::map<int32_t, uint8_t> feeds;
        for (const vsm_attribute &a : prog.attributes.items)
            if (a.feed != VSM_ATTRIB_FEED_NATIVE)
                for (int c = 0; c < a.columns; c++) feeds[a.location + c] = a.feed;
        if (feeds.empty()) return;
        size_t begin = msl.find("struct main0_in\n{"), end = begin == std::string::npos ? begin : msl.find("};", begin);
        if (end == std::string::npos) return;
        std::vector<std::pair<std::string, std::string>> casts;   // member name -> float type
        std::string members = msl.substr(begin, end - begin), rebuilt;
        for (size_t at = 0; at < members.size();) {
            size_t eol = members.find('\n', at);
            if (eol == std::string::npos) eol = members.size();
            std::string line = members.substr(at, eol - at);
            at = eol + 1;
            size_t attr = line.find("[[attribute("), type = line.find_first_not_of(' ');
            const bool known_type = type != std::string::npos &&
                (line.compare(type, 5, "float") == 0 || line.compare(type, 3, "int") == 0 || line.compare(type, 4, "uint") == 0);
            if (attr != std::string::npos && known_type && type < attr) {
                auto feed = feeds.find(atoi(line.c_str() + attr + 12));
                size_t type_end = line.find(' ', type);
                size_t name_end = line.find(' ', type_end + 1);
                if (feed != feeds.end() && type_end != std::string::npos && name_end != std::string::npos) {
                    std::string own_type = line.substr(type, type_end - type);            // float3, int4, uint ...
                    const size_t scalar = own_type.compare(0, 4, "uint") == 0 ? 4 : own_type.compare(0, 3, "int") == 0 ? 3 : 5;
                    casts.emplace_back(line.substr(type_end + 1, name_end - type_end - 1), own_type);
                    line.replace(type, scalar, feed->second == VSM_ATTRIB_FEED_UINT ? "uint" : "int");
                }
            }
            rebuilt += line + "\n";
        }
        rebuilt.pop_back();
        std::string body = msl.substr(end);
        for (const auto &cast : casts) {
            const std::string use = "in." + cast.first;
            for (size_t at = body.find(use); at != std::string::npos; at = body.find(use, at)) {
                char next = at + use.size() < body.size() ? body[at + use.size()] : ' ';
                bool whole = !(isalnum(static_cast<unsigned char>(next)) || next == '_') && (at == 0 || !(isalnum(static_cast<unsigned char>(body[at - 1])) || body[at - 1] == '_' || body[at - 1] == '.'));
                if (!whole) { at += use.size(); continue; }
                std::string replacement = cast.second + "(" + use + ")";
                body.replace(at, use.size(), replacement);
                at += replacement.size();
            }
        }
        msl = msl.substr(0, begin) + rebuilt + body;
    }

    // vertex-output packing (varying_pack.cpp). Measurement modes come from VSM_GPU2_EXP (pack, half,
    // extra, off), which is not part of the cache key: use it only with the shader cache off.
    void pack_stage_varyings()
    {
        vsm::VaryingPackMode mode = vsm::VaryingPackMode::Off;
        if (const char *e = getenv("VSM_GPU2_EXP")) {
            if (!strcmp(e, "pack")) mode = vsm::VaryingPackMode::Pack;
            else if (!strcmp(e, "half")) mode = vsm::VaryingPackMode::Half;
            else if (!strcmp(e, "extra")) mode = vsm::VaryingPackMode::Extra;
        }
        if (const char *nd = getenv("VSM_GPU2_NODISCARD"); nd && *nd == '1') {   // measurement only: changes the picture
            std::string &f = prog.msl[VSM_STAGE_FRAGMENT];
            for (size_t at = f.find("discard_fragment();"); at != std::string::npos; at = f.find("discard_fragment();", at)) f.replace(at, 19, ";");
        }
        const char *ex = getenv("VSM_GPU2_EXP");
        // Not with the point variant : its [[point_size]] output and extra main0 parameter are outside what the
        // trim's text rewrite was checked on; GL_POINTS programs are rare (particle mods), so they stay untrimmed.
        if (((opt.flags & VSM_LINK_TRIM_VARYINGS) || (ex && !strcmp(ex, "trim"))) && !(opt.flags & VSM_LINK_POINTS)) {
            std::string v = prog.msl[VSM_STAGE_VERTEX], f = prog.msl[VSM_STAGE_FRAGMENT];
            bool forwards = false;
            if (vsm::trim_varyings(v, f, &forwards)) {
                prog.msl[VSM_STAGE_VERTEX] = v; prog.msl[VSM_STAGE_FRAGMENT] = f;
                if (forwards) prog.flags |= VSM_PROG_FS_READS_VS_BLOCK;
            }
        }
        if (mode == vsm::VaryingPackMode::Off) return;
        std::string v = prog.msl[VSM_STAGE_VERTEX], f = prog.msl[VSM_STAGE_FRAGMENT];
        if (vsm::pack_varyings(v, f, mode)) { prog.msl[VSM_STAGE_VERTEX] = v; prog.msl[VSM_STAGE_FRAGMENT] = f; }
    }

    void run(const vsm_shader *vs, const vsm_shader *fs)
    {
        if (!vs || !fs) { error("A program needs a vertex shader and a fragment shader"); return; }
        if (!vs->ok || !fs->ok) { error("One or more attached shaders not successfully compiled"); return; }
        if (vs->stage != VSM_STAGE_VERTEX || fs->stage != VSM_STAGE_FRAGMENT) { error("Shaders attached in the wrong stages"); return; }
        stage[0].index = 0; stage[0].shader = vs; stage[0].spirv = vs->spirv;
        stage[1].index = 1; stage[1].shader = fs; stage[1].spirv = fs->spirv;
        prog.uniform_buffer_slot = opt.uniform_buffer_slot;

        match_varyings();
        if (failed) return;
        vsm::demote_variables(stage[0].spirv, vs_dead, false);
        vsm::demote_variables(stage[1].spirv, fs_orphans, true);
        vsm::expand_matrix_products(stage[0].spirv);
        vsm::expand_matrix_products(stage[1].spirv);
        assign_attributes();
        assign_frag_outputs();
        if (failed) return;
        try {
            stage[0].open();
            stage[1].open();
            merge_uniforms();
            merge_storage_blocks();
            if (failed) return;
            fill_block_defaults();
            translate(0);
            translate(1);
            pack_stage_varyings();
        } catch (const std::exception &e) {
            error(std::string("internal: SPIR-V to MSL translation failed: ") + e.what());
            return;
        }

        const StageScan &v = vs->scan, &f = fs->scan;
        if (f.uses_frag_coord) prog.flags |= VSM_PROG_USES_FRAG_COORD;
        if (f.writes_frag_depth) prog.flags |= VSM_PROG_WRITES_FRAG_DEPTH;
        if (f.uses_discard) prog.flags |= VSM_PROG_USES_DISCARD;
        if (f.uses_derivatives) prog.flags |= VSM_PROG_USES_DERIVATIVES;
        if (f.uses_front_facing) prog.flags |= VSM_PROG_USES_FRONT_FACING;
        if (v.uses_vertex_id) prog.flags |= VSM_PROG_USES_VERTEX_ID;
        if (v.uses_instance_id) prog.flags |= VSM_PROG_USES_INSTANCE_ID;
        if (v.writes_point_size) prog.flags |= VSM_PROG_WRITES_POINT_SIZE;
        if (v.uses_clip_distance || f.uses_clip_distance) prog.flags |= VSM_PROG_USES_CLIP_DISTANCE;
        if (!(opt.flags & VSM_LINK_NO_Y_FLIP)) prog.flags |= VSM_PROG_Y_FLIPPED;
        if (f.uses_point_coord) {
            prog.flags |= VSM_PROG_USES_POINT_COORD;
            if (!(opt.flags & VSM_LINK_POINTS))   // the point variant adjusts it
                warning("gl_PointCoord is not adjusted for the flipped image: its y runs the other way");
        }
    }
};

}  // namespace

extern "C" {

vsm_program *vsm_program_link(const vsm_shader *vertex, const vsm_shader *fragment, const vsm_link_options *options)
{
    static const vsm_link_options defaults = {};
    vsm_program *p = new vsm_program;
    Linker linker(*p, options ? *options : defaults);
    linker.run(vertex, fragment);
    p->ok = !linker.failed;
    // glGetActiveUniform reports arrays as "name[0]".
    for (size_t i = 0; i < p->uniforms.items.size(); i++)
        if (p->uniforms.items[i].array_stride != 0 || p->uniforms.items[i].array_size > 1) p->uniforms.names[i] += "[0]";
    if (!p->ok) {
        // A failed program has no active resources, as in GL.
        std::string log = p->log;
        *p = vsm_program();
        p->log = log;
    }
    p->finish();
    return p;
}

}  // extern "C"
