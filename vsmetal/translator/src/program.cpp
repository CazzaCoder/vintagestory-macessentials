// The program object after linking: lookups with GL's rules, the glUniform* writer, and the cache blob.
#include "vsm_internal.h"

#include <cstdlib>
#include <cstring>

namespace {

const uint32_t kBlobMagic = 0x504D5356;   // "VSMP"
const int kGlInvalidOperation = 0x0502;

// ---- hashing: XXH64 (Yann Collet), run with two seeds for a 128-bit key -----------------------------------------
const uint64_t P1 = 11400714785074694791ULL, P2 = 14029467366897019727ULL, P3 = 1609587929392839161ULL,
               P4 = 9650029242287828579ULL, P5 = 2870177450012600261ULL;
uint64_t rotl(uint64_t x, int r) { return (x << r) | (x >> (64 - r)); }
uint64_t read64(const uint8_t *p) { uint64_t v; memcpy(&v, p, 8); return v; }
uint32_t read32(const uint8_t *p) { uint32_t v; memcpy(&v, p, 4); return v; }
uint64_t round64(uint64_t acc, uint64_t in) { return rotl(acc + in * P2, 31) * P1; }
uint64_t xxh64(const void *data, size_t len, uint64_t seed)
{
    const uint8_t *p = static_cast<const uint8_t *>(data), *end = p + len;
    uint64_t h;
    if (len >= 32) {
        uint64_t v1 = seed + P1 + P2, v2 = seed + P2, v3 = seed, v4 = seed - P1;
        for (; p + 32 <= end; p += 32) {
            v1 = round64(v1, read64(p)); v2 = round64(v2, read64(p + 8));
            v3 = round64(v3, read64(p + 16)); v4 = round64(v4, read64(p + 24));
        }
        h = rotl(v1, 1) + rotl(v2, 7) + rotl(v3, 12) + rotl(v4, 18);
        for (uint64_t v : { v1, v2, v3, v4 }) h = (h ^ round64(0, v)) * P1 + P4;
    } else {
        h = seed + P5;
    }
    h += len;
    for (; p + 8 <= end; p += 8) h = rotl(h ^ round64(0, read64(p)), 27) * P1 + P4;
    if (p + 4 <= end) { h = rotl(h ^ (read32(p) * P1), 23) * P2 + P3; p += 4; }
    for (; p < end; p++) h = rotl(h ^ (*p * P5), 11) * P1;
    h ^= h >> 33; h *= P2; h ^= h >> 29; h *= P3; h ^= h >> 32;
    return h;
}

// ---- blob writer / reader ---------------------------------------------------------------------------------------
struct Writer {
    std::string out;
    void u32(uint32_t v) { out.append(reinterpret_cast<const char *>(&v), 4); }
    void bytes(const void *p, size_t n) { u32(uint32_t(n)); out.append(static_cast<const char *>(p), n); }
    void str(const std::string &s) { bytes(s.data(), s.size()); }
    template <typename T> void table(const NamedTable<T> &t)
    {
        u32(uint32_t(t.items.size()));
        for (size_t i = 0; i < t.items.size(); i++) {
            T copy = t.items[i];
            copy.name = nullptr;
            out.append(reinterpret_cast<const char *>(&copy), sizeof copy);
            str(t.names[i]);
        }
    }
};

struct Reader {
    const uint8_t *p, *end;
    bool ok = true;
    uint32_t u32()
    {
        if (end - p < 4) { ok = false; return 0; }
        uint32_t v = read32(p);
        p += 4;
        return v;
    }
    std::string str()
    {
        uint32_t n = u32();
        if (!ok || size_t(end - p) < n) { ok = false; return std::string(); }
        std::string s(reinterpret_cast<const char *>(p), n);
        p += n;
        return s;
    }
    template <typename T> void table(NamedTable<T> &t)
    {
        uint32_t n = u32();
        for (uint32_t i = 0; ok && i < n; i++) {
            if (size_t(end - p) < sizeof(T)) { ok = false; return; }
            T item;
            memcpy(&item, p, sizeof item);
            p += sizeof item;
            t.items.push_back(item);
            t.names.push_back(str());
        }
    }
};

}  // namespace

void vsm_program::finish()
{
    uniforms.fix_pointers(); samplers.fix_pointers(); blocks.fix_pointers(); storage_blocks.fix_pointers();
    attributes.fix_pointers(); frag_outputs.fix_pointers(); varyings.fix_pointers();

    locations.clear();
    uniform_by_name.clear();
    int32_t max_name = 0;
    for (size_t i = 0; i < uniforms.items.size(); i++) {
        const vsm_uniform &u = uniforms.items[i];
        const std::string &name = uniforms.names[i];
        uniform_by_name[name] = int32_t(i);
        if (name.size() > 3 && name.compare(name.size() - 3, 3, "[0]") == 0) uniform_by_name[name.substr(0, name.size() - 3)] = int32_t(i);
        if (int32_t(name.size()) + 1 > max_name) max_name = int32_t(name.size()) + 1;
        if (u.location < 0) continue;
        if (locations.size() < size_t(u.location + u.array_size)) locations.resize(size_t(u.location + u.array_size), vsm_location { -1, 0, { -1, -1 } });
        for (int32_t e = 0; e < u.array_size; e++) {
            vsm_location &l = locations[size_t(u.location + e)];
            l.uniform_index = int32_t(i);
            l.element = e;
            for (int s = 0; s < VSM_STAGE_COUNT; s++) l.offset[s] = u.offset[s] < 0 || u.sampler_index >= 0 ? -1 : u.offset[s] + e * u.array_stride;
        }
    }

    view = vsm_reflection();
    view.flags = flags;
    view.uniform_count = int32_t(uniforms.items.size());       view.uniforms = uniforms.items.data();
    view.location_count = int32_t(locations.size());           view.locations = locations.data();
    view.sampler_count = int32_t(samplers.items.size());       view.samplers = samplers.items.data();
    view.texture_slot_count = texture_slot_count;
    view.uniform_block_count = int32_t(blocks.items.size());   view.uniform_blocks = blocks.items.data();
    view.storage_block_count = int32_t(storage_blocks.items.size()); view.storage_blocks = storage_blocks.items.data();
    view.attribute_count = int32_t(attributes.items.size());   view.attributes = attributes.items.data();
    view.frag_output_count = int32_t(frag_outputs.items.size()); view.frag_outputs = frag_outputs.items.data();
    view.varying_count = int32_t(varyings.items.size());       view.varyings = varyings.items.data();
    for (int s = 0; s < VSM_STAGE_COUNT; s++) {
        view.block_size[s] = int32_t(block_data[s].size());
        view.block_data[s] = block_data[s].empty() ? nullptr : block_data[s].data();
    }
    view.uniform_buffer_slot = uniform_buffer_slot;
    view.max_uniform_name_length = max_name;
}

extern "C" {

int vsm_program_ok(const vsm_program *p) { return p && p->ok; }
const char *vsm_program_log(const vsm_program *p) { return p ? p->log.c_str() : ""; }
void vsm_program_free(vsm_program *p) { delete p; }
const vsm_reflection *vsm_program_reflection(const vsm_program *p) { return p ? &p->view : nullptr; }
const char *vsm_program_entry_point(const vsm_program *, int) { return "main0"; }

const char *vsm_program_msl(const vsm_program *p, int stage, size_t *length)
{
    if (!p || stage < 0 || stage >= VSM_STAGE_COUNT) { if (length) *length = 0; return ""; }
    if (length) *length = p->msl[stage].size();
    return p->msl[stage].c_str();
}

int32_t vsm_program_uniform_location(const vsm_program *p, const char *name)
{
    if (!p || !name) return -1;
    auto it = p->uniform_by_name.find(name);
    int32_t element = 0;
    if (it == p->uniform_by_name.end()) {
        // "name[N]": an element of an array uniform
        size_t n = strlen(name);
        if (n < 4 || name[n - 1] != ']') return -1;
        size_t open = n - 1;
        while (open > 0 && name[open] != '[') open--;
        if (open == 0 || open + 2 > n - 1) return -1;
        for (size_t i = open + 1; i < n - 1; i++) {
            if (name[i] < '0' || name[i] > '9') return -1;
            element = element * 10 + (name[i] - '0');
        }
        it = p->uniform_by_name.find(std::string(name, open));
        if (it == p->uniform_by_name.end()) return -1;
        // "x[N]" names an element only when x is an array (its uniform is listed as "x[0]"); GL: -1 otherwise.
        const std::string &listed = p->uniforms.names[size_t(it->second)];
        if (listed.size() < 3 || listed.compare(listed.size() - 3, 3, "[0]") != 0) return -1;
    }
    const vsm_uniform &u = p->uniforms.items[size_t(it->second)];
    return u.location >= 0 && element < u.array_size ? u.location + element : -1;
}

int32_t vsm_program_attrib_location(const vsm_program *p, const char *name)
{
    int32_t i = p && name ? p->attributes.find(name) : -1;
    return i < 0 ? -1 : p->attributes.items[size_t(i)].location;
}

int32_t vsm_program_frag_data_location(const vsm_program *p, const char *name)
{
    int32_t i = p && name ? p->frag_outputs.find(name) : -1;
    return i < 0 ? -1 : p->frag_outputs.items[size_t(i)].location;
}

int32_t vsm_program_uniform_block_index(const vsm_program *p, const char *name)
{
    return p && name ? p->blocks.find(name) : -1;
}

int vsm_uniform_write(const vsm_program *p, int32_t location, int32_t count, int components, int src_base,
                      int transpose, const void *data, uint8_t *vertex_block, uint8_t *fragment_block)
{
    if (location == -1) return 0;
    if (!p || location < 0 || size_t(location) >= p->locations.size() || count < 0) return kGlInvalidOperation;
    const vsm_location &first = p->locations[size_t(location)];
    if (first.uniform_index < 0) return kGlInvalidOperation;
    const vsm_uniform &u = p->uniforms.items[size_t(first.uniform_index)];
    const bool matrix = u.columns > 1;
    if (u.sampler_index >= 0) return components == 1 && src_base == VSM_BASE_INT ? 0 : kGlInvalidOperation;
    if (components != (matrix ? u.columns * 10 + u.rows : u.rows)) return kGlInvalidOperation;
    // GL: the call's type must match, except that a bool uniform takes any of f, i, ui (and stores 0 or 1: any
    // non-zero value is true). Bools are stored in the block as 32-bit uints.
    const bool flexible = u.base_type == VSM_BASE_BOOL;
    if (!flexible && src_base != u.base_type) return kGlInvalidOperation;
    if (count > 1 && u.array_size == 1 && u.array_stride == 0) return kGlInvalidOperation;
    if (count > u.array_size - first.element) count = u.array_size - first.element;   // extra elements are ignored

    const int rows = u.rows, columns = u.columns;
    const size_t source_stride = size_t(rows) * size_t(columns) * 4;
    uint8_t *blocks[VSM_STAGE_COUNT] = { vertex_block, fragment_block };
    for (int32_t e = 0; e < count; e++) {
        const vsm_location &l = p->locations[size_t(location + e)];
        const uint8_t *src = static_cast<const uint8_t *>(data) + size_t(e) * source_stride;
        uint32_t converted[4];
        if (flexible && !matrix) {
            for (int r = 0; r < rows; r++) {
                if (src_base == VSM_BASE_FLOAT) { float f; memcpy(&f, src + r * 4, 4); converted[r] = u.base_type == VSM_BASE_BOOL ? f != 0.0f : uint32_t(f); }
                else { uint32_t v; memcpy(&v, src + r * 4, 4); converted[r] = u.base_type == VSM_BASE_BOOL ? v != 0 : v; }
            }
            src = reinterpret_cast<const uint8_t *>(converted);
        }
        for (int s = 0; s < VSM_STAGE_COUNT; s++) {
            if (!blocks[s] || l.offset[s] < 0) continue;
            uint8_t *dst = blocks[s] + l.offset[s];
            if (!matrix) {
                memcpy(dst, src, size_t(rows) * 4);
            } else if (!transpose) {
                for (int c = 0; c < columns; c++) memcpy(dst + c * u.matrix_stride, src + size_t(c) * size_t(rows) * 4, size_t(rows) * 4);
            } else {
                for (int c = 0; c < columns; c++)
                    for (int r = 0; r < rows; r++) memcpy(dst + c * u.matrix_stride + r * 4, src + (size_t(r) * size_t(columns) + size_t(c)) * 4, 4);
            }
        }
    }
    return 0;
}

vsm_cache_key vsm_cache_key_for(const char *vs, size_t vs_len, const char *fs, size_t fs_len, const vsm_link_options *o)
{
    Writer w;
    w.u32(VSM_SHADER_VERSION);
    if (o) {
        w.u32(o->flags); w.u32(o->msl_version); w.u32(uint32_t(o->uniform_buffer_slot));
        w.u32(uint32_t(o->attrib_binding_count));
        for (int32_t i = 0; i < o->attrib_binding_count; i++) { w.str(o->attrib_bindings[i].name ? o->attrib_bindings[i].name : ""); w.u32(uint32_t(o->attrib_bindings[i].location)); }
        w.u32(uint32_t(o->frag_data_binding_count));
        for (int32_t i = 0; i < o->frag_data_binding_count; i++) { w.str(o->frag_data_bindings[i].name ? o->frag_data_bindings[i].name : ""); w.u32(uint32_t(o->frag_data_bindings[i].location)); }
        w.u32(uint32_t(o->attrib_feed_count));
        for (int32_t i = 0; i < o->attrib_feed_count; i++) { w.u32(uint32_t(o->attrib_feeds[i].location)); w.u32(uint32_t(o->attrib_feeds[i].feed)); }
        if (o->flags & VSM_LINK_POINTS) w.u32(uint32_t(o->point_buffer_slot));   // only then: other keys unchanged
        if (o->flags & VSM_LINK_LOGIC_OP) {                                        // likewise
            w.u32(o->logic_op);
            for (int i = 0; i < 8; i++) {
                w.u32(o->logic_targets[i].kind);
                for (int c = 0; c < 4; c++) w.u32(o->logic_targets[i].bits[c]);
            }
        }
    } else {
        for (int i = 0; i < 6; i++) w.u32(0);
    }
    w.bytes(vs ? vs : "", vs ? vs_len : 0);
    w.bytes(fs ? fs : "", fs ? fs_len : 0);
    vsm_cache_key k;
    k.hi = xxh64(w.out.data(), w.out.size(), 0x56534D31u);
    k.lo = xxh64(w.out.data(), w.out.size(), 0x9E3779B97F4A7C15ULL);
    return k;
}

uint8_t *vsm_program_serialize(const vsm_program *p, size_t *size)
{
    if (size) *size = 0;
    if (!p) return nullptr;
    Writer w;
    w.u32(kBlobMagic); w.u32(VSM_SHADER_VERSION);
    w.u32(p->ok); w.u32(p->flags); w.u32(uint32_t(p->uniform_buffer_slot)); w.u32(uint32_t(p->texture_slot_count));
    w.str(p->log);
    for (int s = 0; s < VSM_STAGE_COUNT; s++) { w.str(p->msl[s]); w.bytes(p->block_data[s].data(), p->block_data[s].size()); }
    w.table(p->uniforms); w.table(p->samplers); w.table(p->blocks); w.table(p->storage_blocks);
    w.table(p->attributes); w.table(p->frag_outputs); w.table(p->varyings);
    w.u32(uint32_t(xxh64(w.out.data(), w.out.size(), 0)));
    uint8_t *blob = static_cast<uint8_t *>(malloc(w.out.size()));
    if (!blob) return nullptr;
    memcpy(blob, w.out.data(), w.out.size());
    if (size) *size = w.out.size();
    return blob;
}

vsm_program *vsm_program_deserialize(const uint8_t *blob, size_t size)
{
    if (!blob || size < 28) return nullptr;
    if (read32(blob + size - 4) != uint32_t(xxh64(blob, size - 4, 0))) return nullptr;
    Reader r { blob, blob + size - 4 };
    if (r.u32() != kBlobMagic || r.u32() != VSM_SHADER_VERSION) return nullptr;
    vsm_program *p = new vsm_program;
    p->ok = r.u32() != 0;
    p->flags = r.u32();
    p->uniform_buffer_slot = int32_t(r.u32());
    p->texture_slot_count = int32_t(r.u32());
    p->log = r.str();
    for (int s = 0; s < VSM_STAGE_COUNT; s++) {
        p->msl[s] = r.str();
        std::string data = r.str();
        p->block_data[s].assign(data.begin(), data.end());
    }
    r.table(p->uniforms); r.table(p->samplers); r.table(p->blocks); r.table(p->storage_blocks);
    r.table(p->attributes); r.table(p->frag_outputs); r.table(p->varyings);
    if (!r.ok || r.p != r.end) { delete p; return nullptr; }
    p->finish();
    return p;
}

}  // extern "C"
