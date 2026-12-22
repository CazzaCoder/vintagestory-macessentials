#include "spv_scan.h"

#include <algorithm>
#include <cstring>

namespace vsm {
namespace {

enum Op : uint16_t {
    OpName = 5, OpLine = 8, OpExtInst = 12, OpEntryPoint = 15, OpTypeVoid = 19, OpTypeBool = 20, OpTypeInt = 21,
    OpTypeFloat = 22, OpTypeVector = 23, OpTypeMatrix = 24, OpTypeImage = 25, OpTypeSampler = 26,
    OpTypeSampledImage = 27, OpTypeArray = 28, OpTypeRuntimeArray = 29, OpTypeStruct = 30, OpTypePointer = 32,
    OpConstantTrue = 41, OpConstantFalse = 42, OpConstant = 43, OpConstantComposite = 44, OpConstantNull = 46,
    OpFunction = 54, OpFunctionParameter = 55, OpFunctionEnd = 56, OpFunctionCall = 57, OpVariable = 59,
    OpLoad = 61, OpStore = 62, OpCopyMemory = 63, OpAccessChain = 65, OpInBoundsAccessChain = 66,
    OpDecorate = 71, OpMemberDecorate = 72, OpVectorShuffle = 79, OpCompositeExtract = 81, OpCompositeInsert = 82,
    OpImageSampleImplicitLod = 87, OpImageSampleProjDrefExplicitLod = 94, OpImageFetch = 95, OpImageGather = 96,
    OpImageDrefGather = 97, OpImageRead = 98, OpImageWrite = 99, OpDPdx = 207, OpFwidthCoarse = 215, OpPhi = 245,
    OpLoopMerge = 246, OpSelectionMerge = 247, OpLabel = 248, OpBranch = 249, OpBranchConditional = 250,
    OpSwitch = 251, OpKill = 252, OpReturn = 253, OpReturnValue = 254, OpUnreachable = 255, OpNoLine = 317,
    OpTerminateInvocation = 4416, OpDemoteToHelperInvocation = 5380,
};
enum Decoration : uint32_t { DecBuiltIn = 11, DecNoPerspective = 13, DecFlat = 14, DecCentroid = 16, DecLocation = 30 };
enum Storage : uint32_t { ScUniformConstant = 0, ScInput = 1, ScUniform = 2, ScOutput = 3, ScPrivate = 6, ScFunction = 7 };
enum BuiltIn : uint32_t { BiPointSize = 1, BiClipDistance = 3, BiVertexId = 5, BiInstanceId = 6, BiFragCoord = 15,
                          BiPointCoord = 16, BiFrontFacing = 17, BiFragDepth = 22, BiVertexIndex = 42,
                          BiInstanceIndex = 43 };

const char kInitPrefix[] = "VSMINIT";   // must match compile.cpp

struct Inst {
    uint32_t at;      // word offset of the instruction
    uint16_t op, count;
};

struct IdInfo {
    uint32_t def = 0;            // word offset of the defining instruction (0 = none)
    int32_t builtin = -1, location = -1;
    bool flat = false, noperspective = false, centroid = false;
};

struct Function {
    uint32_t id = 0;
    std::vector<Inst> body;
    std::vector<uint32_t> params, callees;
};

struct Module {
    std::vector<uint32_t> &w;
    std::vector<IdInfo> ids;
    std::vector<std::string> names;
    std::vector<Inst> globals;                    // every instruction outside functions
    std::vector<Function> functions;
    std::unordered_map<uint32_t, uint32_t> function_index;
    std::unordered_map<uint64_t, uint32_t> member_builtin;   // (struct type id << 32 | member) -> builtin
    uint32_t entry = 0, exec_model = 0;
    std::vector<uint32_t> interface;

    explicit Module(std::vector<uint32_t> &words) : w(words) {}
    uint32_t bound() const { return w[3]; }
    uint16_t op(uint32_t at) const { return uint16_t(w[at] & 0xFFFF); }
    uint16_t len(uint32_t at) const { return uint16_t(w[at] >> 16); }

    std::string string_at(uint32_t at, uint32_t end) const
    {
        std::string s;
        for (uint32_t i = at; i < end; i++)
            for (int b = 0; b < 4; b++) {
                char c = char((w[i] >> (8 * b)) & 0xFF);
                if (!c) return s;
                s.push_back(c);
            }
        return s;
    }

    bool parse(std::string &error)
    {
        if (w.size() < 5 || w[0] != 0x07230203u) { error = "not SPIR-V"; return false; }
        ids.assign(bound(), IdInfo());
        names.assign(bound(), std::string());
        Function *fn = nullptr;
        for (uint32_t at = 5; at < w.size();) {
            Inst in { at, op(at), len(at) };
            if (in.count == 0 || at + in.count > w.size()) { error = "truncated SPIR-V"; return false; }
            switch (in.op) {
            case OpName: if (w[at + 1] < bound()) names[w[at + 1]] = string_at(at + 2, at + in.count); break;
            case OpEntryPoint: {
                exec_model = w[at + 1]; entry = w[at + 2];
                uint32_t i = at + 3;
                while (i < at + in.count && (w[i] & 0xFF000000u)) i++;   // name: ends in a word with a zero top byte
                for (i++; i < at + in.count; i++) interface.push_back(w[i]);
                break;
            }
            case OpDecorate: {
                uint32_t id = w[at + 1];
                if (id >= bound()) break;
                switch (w[at + 2]) {
                case DecBuiltIn: ids[id].builtin = int32_t(w[at + 3]); break;
                case DecLocation: ids[id].location = int32_t(w[at + 3]); break;
                case DecFlat: ids[id].flat = true; break;
                case DecNoPerspective: ids[id].noperspective = true; break;
                case DecCentroid: ids[id].centroid = true; break;
                }
                break;
            }
            case OpMemberDecorate:
                if (w[at + 3] == DecBuiltIn) member_builtin[(uint64_t(w[at + 1]) << 32) | w[at + 2]] = w[at + 4];
                break;
            case OpFunction:
                functions.emplace_back();
                fn = &functions.back();
                fn->id = w[at + 2];
                function_index[fn->id] = uint32_t(functions.size() - 1);
                ids[fn->id].def = at;
                break;
            case OpFunctionEnd: fn = nullptr; break;
            default: {
                uint32_t result = result_id(in);
                if (result && result < bound()) ids[result].def = at;
                if (fn) {
                    fn->body.push_back(in);
                    if (in.op == OpFunctionParameter) fn->params.push_back(w[at + 2]);
                    if (in.op == OpFunctionCall) fn->callees.push_back(w[at + 3]);
                } else {
                    globals.push_back(in);
                }
            }
            }
            at += in.count;
        }
        return entry != 0;
    }

    static bool has_no_result(uint16_t o)
    {
        switch (o) {
        case OpStore: case OpCopyMemory: case OpImageWrite: case OpLoopMerge: case OpSelectionMerge: case OpBranch:
        case OpBranchConditional: case OpSwitch: case OpKill: case OpReturn: case OpReturnValue: case OpUnreachable:
        case OpLine: case OpNoLine: case OpTerminateInvocation: case OpDemoteToHelperInvocation: case OpFunctionEnd:
        case OpName: case OpDecorate: case OpMemberDecorate: case OpEntryPoint: case 330: case 331: case 332:
            return true;
        default:
            return o < 19 && o != OpExtInst && o != 11 /*OpExtInstImport*/ && o != 1 /*OpUndef*/;
        }
    }

    // Result id of an instruction, 0 when it has none.
    uint32_t result_id(const Inst &in) const
    {
        if (has_no_result(in.op)) return 0;
        if (in.op == OpLabel || in.op == 11 || (in.op >= OpTypeVoid && in.op <= 39)) return w[in.at + 1];
        return in.count > 2 ? w[in.at + 2] : 0;
    }

    // Word offsets (relative to the instruction) of the operands that are ids used as inputs.
    void operand_ids(const Inst &in, std::vector<uint32_t> &out) const
    {
        out.clear();
        auto range = [&](uint32_t from, uint32_t to) { for (uint32_t i = from; i < to && i < in.count; i++) out.push_back(w[in.at + i]); };
        const uint32_t n = in.count;
        switch (in.op) {
        case OpLoad: range(3, 4); break;
        case OpStore: case OpCopyMemory: range(1, 3); break;
        case OpVariable: range(4, 5); break;
        case OpExtInst: range(5, n); break;
        case OpFunctionCall: range(4, n); break;   // the callee is handled by the caller of this function
        case OpCompositeExtract: range(3, 4); break;
        case OpCompositeInsert: case OpVectorShuffle: range(3, 5); break;
        case OpImageWrite: range(1, 4); range(5, n); break;
        case OpBranchConditional: case OpSwitch: case OpReturnValue: range(1, 2); break;
        case OpPhi: for (uint32_t i = 3; i < n; i += 2) out.push_back(w[in.at + i]); break;
        case OpLabel: case OpBranch: case OpLoopMerge: case OpSelectionMerge: case OpFunctionParameter:
        case OpLine: case OpNoLine: case OpKill: case OpReturn: case OpUnreachable: break;
        default:
            if (in.op >= OpImageSampleImplicitLod && in.op <= OpImageRead) {
                // image, coordinate, [dref or component], [image-operands mask], operands...
                bool third = (in.op >= 89 && in.op <= 90) || (in.op >= 93 && in.op <= 94) || in.op == OpImageGather ||
                             in.op == OpImageDrefGather;
                uint32_t fixed = third ? 6 : 5;
                range(3, fixed);
                range(fixed + 1, n);
            } else if (!has_no_result(in.op)) {
                range(3, n);
            }
        }
    }

    // ---- types ------------------------------------------------------------------------------------------------
    uint32_t constant_u32(uint32_t id) const
    {
        uint32_t d = id < bound() ? ids[id].def : 0;
        return d && op(d) == OpConstant ? w[d + 3] : 0;
    }

    TypeShape shape(uint32_t type_id) const
    {
        TypeShape t;
        uint32_t d = type_id < bound() ? ids[type_id].def : 0;
        if (!d) { t.signature = "?"; return t; }
        switch (op(d)) {
        case OpTypeVoid: t.base = TypeShape::Void; t.signature = "v"; break;
        case OpTypeBool: t.base = TypeShape::Bool; t.signature = "b1"; break;
        case OpTypeInt: t.base = w[d + 3] ? TypeShape::Int : TypeShape::UInt; t.signature = w[d + 3] ? "i1" : "u1"; break;
        case OpTypeFloat: t.base = TypeShape::Float; t.signature = "f1"; break;
        case OpTypeVector: {
            t = shape(w[d + 2]);
            t.rows = uint8_t(w[d + 3]);
            t.signature[1] = char('0' + t.rows);
            break;
        }
        case OpTypeMatrix: {
            t = shape(w[d + 2]);
            t.columns = uint8_t(w[d + 3]);
            t.signature = "m" + std::to_string(t.columns) + "x" + std::to_string(t.rows);
            break;
        }
        case OpTypeArray: {
            t = shape(w[d + 2]);
            uint32_t n = constant_u32(w[d + 3]);
            t.array.insert(t.array.begin(), n);
            t.signature += "[" + std::to_string(n) + "]";
            break;
        }
        case OpTypeStruct: {
            t.base = TypeShape::Struct;
            t.signature = "{";
            for (uint32_t i = 2; i < len(d); i++) t.signature += (i > 2 ? "," : "") + shape(w[d + i]).signature;
            t.signature += "}";
            break;
        }
        case OpTypePointer: return shape(w[d + 3]);
        case OpTypeImage: case OpTypeSampledImage: case OpTypeSampler: t.base = TypeShape::Image; t.signature = "img"; break;
        default: t.signature = "?";
        }
        return t;
    }

    uint32_t pointee(uint32_t pointer_type) const
    {
        uint32_t d = pointer_type < bound() ? ids[pointer_type].def : 0;
        return d && op(d) == OpTypePointer ? w[d + 3] : 0;
    }

    // ---- constants --------------------------------------------------------------------------------------------
    bool flatten_constant(uint32_t id, std::vector<uint32_t> &out) const
    {
        uint32_t d = id < bound() ? ids[id].def : 0;
        if (!d) return false;
        switch (op(d)) {
        case OpConstantTrue: out.push_back(1); return true;
        case OpConstantFalse: out.push_back(0); return true;
        case OpConstant: out.push_back(w[d + 3]); return true;
        case OpConstantComposite:
            for (uint32_t i = 3; i < len(d); i++)
                if (!flatten_constant(w[d + i], out)) return false;
            return true;
        case OpConstantNull: {
            TypeShape t = shape(w[d + 1]);
            if (t.base == TypeShape::Struct || t.base == TypeShape::Other) return false;
            size_t n = size_t(t.rows) * t.columns;
            for (uint32_t a : t.array) n *= a;
            out.insert(out.end(), n, 0u);
            return true;
        }
        default: return false;
        }
    }
};

uint32_t slots_of(const TypeShape &t)
{
    uint32_t n = t.columns;
    for (uint32_t a : t.array) n *= a ? a : 1;
    return n;
}

// What each vertex output's value can depend on. Flow-insensitive: an edge a -> b means "b may depend on a".
// Values flow through operands, through stores into variables (and what a pointer parameter is bound to),
// through calls, and, for anything written under a branch, from the branch conditions.
struct Dependencies {
    const Module &m;
    std::vector<uint32_t> mask;
    std::vector<std::vector<uint32_t>> out_edges;
    std::unordered_map<uint32_t, uint32_t> root;   // access-chain result -> variable or parameter it points into

    explicit Dependencies(const Module &module) : m(module)
    {
        size_t n = m.bound() + m.functions.size() * 2;
        mask.assign(n, 0);
        out_edges.assign(n, {});
    }
    void edge(uint32_t from, uint32_t to) { if (from < out_edges.size() && to < out_edges.size() && from != to) out_edges[from].push_back(to); }
    uint32_t root_of(uint32_t pointer) const { auto it = root.find(pointer); return it == root.end() ? pointer : it->second; }
    uint32_t inherited(size_t f) const { return m.bound() + uint32_t(f) * 2; }   // conditions the caller ran under
    uint32_t local(size_t f) const { return m.bound() + uint32_t(f) * 2 + 1; }   // ... plus this function's own

    void build()
    {
        std::vector<uint32_t> ops;
        for (size_t f = 0; f < m.functions.size(); f++) {
            const Function &fn = m.functions[f];
            edge(inherited(f), local(f));
            std::vector<uint32_t> merges;
            bool early_exit = false;
            for (const Inst &in : fn.body) {
                const uint32_t *w = &m.w[in.at];
                bool conditional = !merges.empty() || early_exit;
                uint32_t ctrl = conditional ? local(f) : inherited(f);
                switch (in.op) {
                case OpLabel:
                    while (!merges.empty() && merges.back() == w[1]) merges.pop_back();
                    continue;
                case OpSelectionMerge: merges.push_back(w[1]); continue;
                case OpLoopMerge: merges.push_back(w[1]); continue;
                case OpBranchConditional: case OpSwitch: edge(w[1], local(f)); continue;
                case OpKill: case OpReturn: case OpTerminateInvocation:
                    if (!merges.empty()) early_exit = true;
                    continue;
                case OpReturnValue:
                    edge(w[1], fn.id); edge(ctrl, fn.id);
                    if (!merges.empty()) early_exit = true;
                    continue;
                case OpAccessChain: case OpInBoundsAccessChain:
                    root[w[2]] = root_of(w[3]);
                    break;
                case OpStore: {
                    uint32_t target = root_of(w[1]);
                    edge(w[2], target); edge(ctrl, target);
                    if (target != w[1]) edge(w[1], target);   // indices of the chain written through
                    continue;
                }
                case OpCopyMemory: edge(root_of(w[2]), root_of(w[1])); edge(ctrl, root_of(w[1])); continue;
                case OpFunctionCall: {
                    auto it = m.function_index.find(w[3]);
                    edge(w[3], w[2]);
                    if (it != m.function_index.end()) {
                        const Function &callee = m.functions[it->second];
                        edge(ctrl, inherited(it->second));
                        for (uint32_t i = 4; i < in.count && i - 4 < callee.params.size(); i++) {
                            uint32_t arg = root_of(w[i]), param = callee.params[i - 4];
                            edge(arg, param);
                            edge(param, arg);   // out and inout parameters are pointers to the caller's variable
                        }
                    }
                    break;
                }
                default: break;
                }
                uint32_t result = m.result_id(in);
                if (!result) continue;
                m.operand_ids(in, ops);
                for (uint32_t id : ops) edge(id, result);
            }
        }
    }

    void solve()
    {
        std::vector<uint32_t> work;
        for (uint32_t i = 0; i < mask.size(); i++) if (mask[i]) work.push_back(i);
        while (!work.empty()) {
            uint32_t from = work.back();
            work.pop_back();
            for (uint32_t to : out_edges[from]) {
                uint32_t merged = mask[to] | mask[from];
                if (merged != mask[to]) { mask[to] = merged; work.push_back(to); }
            }
        }
    }
};

// Rebuilds the module without the instructions `drop` selects.
template <typename Pred> void remove_instructions(std::vector<uint32_t> &w, Pred drop)
{
    std::vector<uint32_t> out(w.begin(), w.begin() + 5);
    out.reserve(w.size());
    for (uint32_t at = 5; at < w.size();) {
        uint32_t n = w[at] >> 16;
        if (!drop(at)) out.insert(out.end(), w.begin() + at, w.begin() + at + n);
        at += n;
    }
    w.swap(out);
}

}  // namespace

uint32_t TypeShape::slots() const { return slots_of(*this); }

void scan_stage(std::vector<uint32_t> &spirv, StageScan &out)
{
    out = StageScan();
    // Pass 1: find and remove the initialiser carriers, so every later id-based fact describes the final module.
    {
        Module m(spirv);
        if (!m.parse(out.error)) return;
        std::unordered_set<uint32_t> carriers;
        for (const Inst &in : m.globals)
            if (in.op == OpVariable && m.names[spirv[in.at + 2]].compare(0, sizeof kInitPrefix - 1, kInitPrefix) == 0)
                carriers.insert(spirv[in.at + 2]);
        if (!carriers.empty()) {
            auto record = [&](uint32_t var, uint32_t value) {
                InitValue v;
                v.name = m.names[var].substr(sizeof kInitPrefix - 1);
                TypeShape t = m.shape(m.pointee(spirv[m.ids[var].def + 1]));
                v.base = t.base;
                if (m.flatten_constant(value, v.scalars)) out.initialisers.push_back(std::move(v));
            };
            for (const Inst &in : m.globals)
                if (in.op == OpVariable && in.count > 4 && carriers.count(spirv[in.at + 2])) record(spirv[in.at + 2], spirv[in.at + 4]);
            for (const Function &fn : m.functions)
                for (const Inst &in : fn.body)
                    if (in.op == OpStore && carriers.count(spirv[in.at + 1])) record(spirv[in.at + 1], spirv[in.at + 2]);
            remove_instructions(spirv, [&](uint32_t at) {
                uint16_t o = uint16_t(spirv[at] & 0xFFFF);
                if (o == OpName || o == OpDecorate || o == OpStore) return carriers.count(spirv[at + 1]) != 0;
                if (o == OpVariable) return carriers.count(spirv[at + 2]) != 0;
                return false;
            });
        }
    }

    Module m(spirv);
    if (!m.parse(out.error)) return;

    // Functions reachable from main().
    std::vector<char> reachable(m.functions.size(), 0);
    {
        std::vector<uint32_t> work;
        auto it = m.function_index.find(m.entry);
        if (it == m.function_index.end()) { out.error = "entry point has no body"; return; }
        reachable[it->second] = 1;
        work.push_back(it->second);
        while (!work.empty()) {
            uint32_t f = work.back();
            work.pop_back();
            for (uint32_t callee : m.functions[f].callees) {
                auto c = m.function_index.find(callee);
                if (c != m.function_index.end() && !reachable[c->second]) { reachable[c->second] = 1; work.push_back(c->second); }
            }
        }
    }

    // Global variables and which of them reachable code names.
    std::unordered_map<uint32_t, uint32_t> global_storage;
    for (const Inst &in : m.globals)
        if (in.op == OpVariable) global_storage[spirv[in.at + 2]] = spirv[in.at + 3];
    std::vector<uint32_t> ops;
    for (size_t f = 0; f < m.functions.size(); f++) {
        for (const Inst &in : m.functions[f].body) {
            m.operand_ids(in, ops);
            for (uint32_t id : ops)
                if (global_storage.count(id)) out.named_globals.insert(id);
            if ((in.op == OpAccessChain || in.op == OpInBoundsAccessChain) && in.count > 4 && global_storage.count(spirv[in.at + 3]))
                out.named_members[spirv[in.at + 3]].insert(m.constant_u32(spirv[in.at + 4]));
        }
        if (!reachable[f]) continue;
        for (const Inst &in : m.functions[f].body) {
            if (in.op == OpKill || in.op == OpTerminateInvocation || in.op == OpDemoteToHelperInvocation) out.uses_discard = true;
            if (in.op >= OpDPdx && in.op <= OpFwidthCoarse) out.uses_derivatives = true;
            m.operand_ids(in, ops);
            for (uint32_t id : ops)
                if (global_storage.count(id)) out.used_globals.insert(id);
            // Writes to members of gl_PerVertex: gl_PointSize, gl_ClipDistance.
            if ((in.op == OpAccessChain || in.op == OpInBoundsAccessChain) && in.count > 4 && global_storage.count(spirv[in.at + 3])) {
                uint32_t struct_type = m.pointee(spirv[m.ids[spirv[in.at + 3]].def + 1]);
                auto b = m.member_builtin.find((uint64_t(struct_type) << 32) | m.constant_u32(spirv[in.at + 4]));
                if (b != m.member_builtin.end()) {
                    if (b->second == BiPointSize) out.writes_point_size = true;
                    if (b->second == BiClipDistance) out.uses_clip_distance = true;
                }
            }
        }
    }

    for (const Inst &in : m.globals) {
        if (in.op != OpVariable) continue;
        uint32_t id = spirv[in.at + 2], storage = spirv[in.at + 3];
        const IdInfo &info = m.ids[id];
        bool used = out.used_globals.count(id) != 0;
        if (info.builtin >= 0) {
            if (!used) continue;
            switch (uint32_t(info.builtin)) {
            case BiFragCoord: out.uses_frag_coord = true; break;
            case BiPointCoord: out.uses_point_coord = true; break;
            case BiFrontFacing: out.uses_front_facing = true; break;
            case BiFragDepth: out.writes_frag_depth = true; break;
            case BiVertexId: case BiVertexIndex: out.uses_vertex_id = true; break;
            case BiInstanceId: case BiInstanceIndex: out.uses_instance_id = true; break;
            case BiClipDistance: out.uses_clip_distance = true; break;
            }
            continue;
        }
        if (storage != ScInput && storage != ScOutput) continue;
        InterfaceVar v;
        v.id = id;
        v.name = m.names[id];
        v.type = m.shape(m.pointee(spirv[in.at + 1]));
        if (v.type.base == TypeShape::Struct) continue;   // gl_PerVertex and interface blocks (none in GLSL 3.30)
        v.location = info.location;
        v.flat = info.flat; v.noperspective = info.noperspective; v.centroid = info.centroid;
        v.used = used;
        (storage == ScInput ? out.inputs : out.outputs).push_back(std::move(v));
    }

    if (m.exec_model == 0 /*Vertex*/ && !out.outputs.empty()) {
        Dependencies deps(m);
        for (size_t i = 0; i < out.inputs.size() && i < 30; i++) deps.mask[out.inputs[i].id] = 1u << i;
        for (const Inst &in : m.globals) {
            if (in.op != OpVariable) continue;
            int32_t b = m.ids[spirv[in.at + 2]].builtin;
            if (b == BiVertexId || b == BiVertexIndex) deps.mask[spirv[in.at + 2]] = kDepVertexId;
            if (b == BiInstanceId || b == BiInstanceIndex) deps.mask[spirv[in.at + 2]] = kDepInstanceId;
        }
        deps.build();
        deps.solve();
        for (InterfaceVar &v : out.outputs) v.deps = deps.mask[v.id];
    }
    out.valid = true;
}

void demote_variables(std::vector<uint32_t> &spirv, const std::unordered_set<uint32_t> &vars, bool zero_initialise)
{
    if (vars.empty()) return;
    std::string error;
    Module m(spirv);
    if (!m.parse(error)) return;

    // Pointer types: (storage class, pointee) -> id. New Private pointer types are created on demand and inserted
    // just before the first demoted variable (every pointee type is defined before that point).
    uint32_t first_var = 0;
    for (const Inst &in : m.globals)
        if (in.op == OpVariable && vars.count(spirv[in.at + 2])) { first_var = in.at; break; }
    if (!first_var) return;
    std::unordered_map<uint64_t, uint32_t> pointer_types;
    for (const Inst &in : m.globals)
        if (in.op == OpTypePointer && in.at < first_var)
            pointer_types[(uint64_t(spirv[in.at + 2]) << 32) | spirv[in.at + 3]] = spirv[in.at + 1];
    std::vector<uint32_t> new_types;
    uint32_t bound = spirv[3];
    auto private_pointer = [&](uint32_t old_pointer_type) {
        uint32_t pointee = m.pointee(old_pointer_type);
        uint64_t key = (uint64_t(ScPrivate) << 32) | pointee;
        auto it = pointer_types.find(key);
        if (it != pointer_types.end()) return it->second;
        uint32_t id = bound++;
        new_types.insert(new_types.end(), { (4u << 16) | OpTypePointer, id, uint32_t(ScPrivate), pointee });
        pointer_types[key] = id;
        return id;
    };

    std::unordered_set<uint32_t> derived(vars.begin(), vars.end());   // the variables and pointers into them
    std::unordered_map<uint32_t, uint32_t> null_constant;   // variable -> OpConstantNull of its type
    for (const Inst &in : m.globals) {
        if (in.op != OpVariable || !vars.count(spirv[in.at + 2])) continue;
        if (zero_initialise) {
            uint32_t id = bound++;
            new_types.insert(new_types.end(), { (3u << 16) | OpConstantNull, m.pointee(spirv[in.at + 1]), id });
            null_constant[spirv[in.at + 2]] = id;
        }
        spirv[in.at + 1] = private_pointer(spirv[in.at + 1]);
        spirv[in.at + 3] = ScPrivate;
    }
    for (const Function &fn : m.functions)
        for (const Inst &in : fn.body)
            if ((in.op == OpAccessChain || in.op == OpInBoundsAccessChain) && derived.count(spirv[in.at + 3])) {
                spirv[in.at + 1] = private_pointer(spirv[in.at + 1]);
                derived.insert(spirv[in.at + 2]);
            }

    std::vector<uint32_t> out(spirv.begin(), spirv.begin() + 5);
    out.reserve(spirv.size() + new_types.size());
    for (uint32_t at = 5; at < spirv.size();) {
        uint32_t n = spirv[at] >> 16;
        uint16_t o = uint16_t(spirv[at] & 0xFFFF);
        if (at == first_var) out.insert(out.end(), new_types.begin(), new_types.end());
        if (o == OpDecorate && vars.count(spirv[at + 1])) {
            // location, flat and so on only apply to interface variables
        } else if (o == OpVariable && null_constant.count(spirv[at + 2])) {
            out.insert(out.end(), { (5u << 16) | OpVariable, spirv[at + 1], spirv[at + 2], spirv[at + 3], null_constant[spirv[at + 2]] });
        } else if (o == OpEntryPoint) {
            uint32_t i = at + 3;
            while (i < at + n && (spirv[i] & 0xFF000000u)) i++;
            size_t start = out.size();
            out.insert(out.end(), spirv.begin() + at, spirv.begin() + i + 1);
            for (i++; i < at + n; i++)
                if (!vars.count(spirv[i])) out.push_back(spirv[i]);
            out[start] = (uint32_t(out.size() - start) << 16) | OpEntryPoint;
        } else {
            out.insert(out.end(), spirv.begin() + at, spirv.begin() + at + n);
        }
        at += n;
    }
    out[3] = bound;
    spirv.swap(out);
}


// Apple's GL evaluates a matrix product column by column as a chain of fused multiply-adds,
// M * v = fma(M[3], v.w, fma(M[2], v.z, fma(M[1], v.y, M[0] * v.x))), and does not reassociate it. Metal's compiler,
// given the product as an operator (or as the sum SPIRV-Cross writes), reassociates it under fast-math once it can
// see a constant component, typically the w = 1 of a position, and then rounds differently in about a quarter of the
// vertices. Writing the chain out with explicit Fma instructions gives Apple's result bit for bit (measured on this
// Mac for mat4 x vec4 with general, w = 1 and w = 0 vectors, mat3 x vec3 and mat4 x mat4).
void expand_matrix_products(std::vector<uint32_t> &spirv)
{
    std::string error;
    Module m(spirv);
    if (!m.parse(error)) return;
    enum : uint16_t { OpExtInstImport = 11, OpCompositeConstruct = 80, OpVectorTimesScalar = 142,
                      OpMatrixTimesVector = 145, OpMatrixTimesMatrix = 146 };
    const uint32_t kFma = 50;   // GLSL.std.450 Fma
    uint32_t glsl = 0;
    struct Ty { uint16_t op = 0; uint32_t a = 0, b = 0; };   // vector: a = component, b = count; matrix: a = column type, b = count
    std::unordered_map<uint32_t, Ty> types;
    std::unordered_map<uint32_t, uint32_t> type_of;
    for (const Inst &in : m.globals) {
        if (in.op == OpExtInstImport && m.string_at(in.at + 2, in.at + in.count) == "GLSL.std.450") glsl = spirv[in.at + 1];
        if (in.op == OpTypeVector || in.op == OpTypeMatrix) types[spirv[in.at + 1]] = { in.op, spirv[in.at + 2], spirv[in.at + 3] };
        if (in.op == OpTypeFloat) types[spirv[in.at + 1]] = { in.op, spirv[in.at + 2], 0 };
    }
    if (!glsl) return;
    bool any = false;
    for (const Function &fn : m.functions)
        for (const Inst &in : fn.body) {
            if (in.op == OpMatrixTimesVector || in.op == OpMatrixTimesMatrix) any = true;
            if (in.count >= 3 && !Module::has_no_result(in.op) && in.op != OpLabel) type_of[spirv[in.at + 2]] = spirv[in.at + 1];
        }
    if (!any) return;
    for (const Inst &in : m.globals)
        if (in.count >= 3 && (in.op == OpConstant || in.op == OpConstantComposite || in.op == OpConstantNull || in.op == OpVariable || in.op == 1))
            type_of[spirv[in.at + 2]] = spirv[in.at + 1];

    uint32_t bound = spirv[3];
    std::vector<uint32_t> out(spirv.begin(), spirv.begin() + 5);
    out.reserve(spirv.size() + spirv.size() / 8);
    auto is_f32_vector = [&](uint32_t t) {
        auto it = types.find(t);
        if (it == types.end() || it->second.op != OpTypeVector) return false;
        auto c = types.find(it->second.a);
        return c != types.end() && c->second.op == OpTypeFloat && c->second.a == 32;
    };
    // Emits M * v, M with `cols` columns of type `vec_r`; v's components are scalars `s[i]`. Returns the result id
    // (`result` if non-zero).
    auto emit_mxv = [&](uint32_t vec_r, uint32_t rows, const std::vector<uint32_t> &col, const std::vector<uint32_t> &s, uint32_t result) {
        uint32_t acc = 0;
        for (size_t i = 0; i < col.size(); i++) {
            uint32_t id = (i + 1 == col.size() && result) ? result : bound++;
            if (i == 0) {
                out.insert(out.end(), { (5u << 16) | OpVectorTimesScalar, vec_r, id, col[0], s[0] });
            } else {
                uint32_t splat = bound++;
                out.push_back(((3u + rows) << 16) | OpCompositeConstruct);
                out.push_back(vec_r); out.push_back(splat);
                for (uint32_t r = 0; r < rows; r++) out.push_back(s[i]);
                out.insert(out.end(), { (8u << 16) | OpExtInst, vec_r, id, glsl, kFma, col[i], splat, acc });
            }
            acc = id;
        }
        return acc;
    };
    auto extract = [&](uint32_t type, uint32_t from, uint32_t index) {
        uint32_t id = bound++;
        out.insert(out.end(), { (5u << 16) | OpCompositeExtract, type, id, from, index });
        return id;
    };
    for (uint32_t at = 5; at < spirv.size();) {
        const uint32_t n = spirv[at] >> 16;
        const uint16_t o = uint16_t(spirv[at] & 0xFFFF);
        bool done = false;
        if ((o == OpMatrixTimesVector || o == OpMatrixTimesMatrix) && n == 5) {
            const uint32_t rtype = spirv[at + 1], result = spirv[at + 2], lhs = spirv[at + 3], rhs = spirv[at + 4];
            auto lt = types.find(type_of.count(lhs) ? type_of[lhs] : 0);
            auto rt = types.find(type_of.count(rhs) ? type_of[rhs] : 0);
            if (lt != types.end() && lt->second.op == OpTypeMatrix && is_f32_vector(lt->second.a) && rt != types.end()) {
                const uint32_t vec_r = lt->second.a, cols = lt->second.b, rows = types[vec_r].b, f32 = types[vec_r].a;
                if (o == OpMatrixTimesVector && rt->second.op == OpTypeVector && rt->second.b == cols) {
                    std::vector<uint32_t> col, s;
                    for (uint32_t i = 0; i < cols; i++) col.push_back(extract(vec_r, lhs, i));
                    for (uint32_t i = 0; i < cols; i++) s.push_back(extract(f32, rhs, i));
                    emit_mxv(vec_r, rows, col, s, result);
                    done = true;
                } else if (o == OpMatrixTimesMatrix && rt->second.op == OpTypeMatrix && types.count(rt->second.a) &&
                           types[rt->second.a].b == cols) {
                    const uint32_t vec_c = rt->second.a, k = rt->second.b;
                    std::vector<uint32_t> col, parts;
                    for (uint32_t i = 0; i < cols; i++) col.push_back(extract(vec_r, lhs, i));
                    for (uint32_t j = 0; j < k; j++) {
                        uint32_t rj = extract(vec_c, rhs, j);
                        std::vector<uint32_t> s;
                        for (uint32_t i = 0; i < cols; i++) s.push_back(extract(f32, rj, i));
                        parts.push_back(emit_mxv(vec_r, rows, col, s, 0));
                    }
                    out.push_back(((3u + k) << 16) | OpCompositeConstruct);
                    out.push_back(rtype); out.push_back(result);
                    out.insert(out.end(), parts.begin(), parts.end());
                    done = true;
                }
            }
        }
        if (!done) out.insert(out.end(), spirv.begin() + at, spirv.begin() + at + n);
        at += n;
    }
    out[3] = bound;
    spirv.swap(out);
}


// The functions (other than the entry point) whose return values or out parameters the vertex position depends on,
// directly or through other functions: the backward slice of the stores to gl_Position, built on the same
// dependency graph as the flat-output analysis.
std::unordered_set<uint32_t> position_functions(std::vector<uint32_t> &spirv)
{
    std::unordered_set<uint32_t> result;
    std::string error;
    Module m(spirv);
    if (!m.parse(error)) return result;
    uint32_t position = 0;
    for (const Inst &in : m.globals) {
        if (in.op != OpVariable || spirv[in.at + 3] != ScOutput) continue;
        const uint32_t var = spirv[in.at + 2], type = m.pointee(spirv[in.at + 1]);
        if (m.ids[var].builtin == 0 /* Position */ || (m.member_builtin.count((uint64_t(type) << 32) | 0) && m.member_builtin.at((uint64_t(type) << 32) | 0) == 0))
            position = var;
    }
    if (!position) return result;
    Dependencies deps(m);
    deps.build();
    std::vector<std::vector<uint32_t>> in_edges(deps.out_edges.size());
    for (uint32_t from = 0; from < deps.out_edges.size(); from++)
        for (uint32_t to : deps.out_edges[from]) in_edges[to].push_back(from);
    std::vector<uint8_t> seen(in_edges.size(), 0);
    std::vector<uint32_t> work { position };
    seen[position] = 1;
    while (!work.empty()) {
        uint32_t to = work.back();
        work.pop_back();
        for (uint32_t from : in_edges[to])
            if (!seen[from]) { seen[from] = 1; work.push_back(from); }
    }
    for (const Function &fn : m.functions)
        if (fn.id != m.entry && fn.id < seen.size() && seen[fn.id]) result.insert(fn.id);
    // everything a slice function calls computes part of its result
    for (bool grew = true; grew;) {
        grew = false;
        for (const Function &fn : m.functions)
            if (result.count(fn.id))
                for (uint32_t callee : fn.callees)
                    if (callee != m.entry && result.insert(callee).second) grew = true;
    }
    return result;
}

}  // namespace vsm
