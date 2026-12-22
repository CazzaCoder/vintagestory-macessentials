// M4: reflection() and functions(): the Metal functions of a linked program, created on first use, and the
// integer-feed variants of its vertex function (CONVENTIONS.md section 6).
#include <cstring>
#include <vector>

#include "m4_shaders/m4_internal.h"

namespace vsm {
namespace m4i {
namespace {

// Per interned vertex layout, which enabled attributes may need an integer feed (CONVENTIONS.md section 6):
//   s32 / u32: non-normalised GL_INT / GL_UNSIGNED_INT data (a float input must declare it as int / uint);
//   s816 / u816: GL_BYTE, GL_SHORT / GL_UNSIGNED_BYTE, GL_UNSIGNED_SHORT data (an integer input of the other
//                signedness must declare it with the data's signedness: Metal refuses the format otherwise).
// Layout ids are small and stable for the life of the process.
struct LayoutFeeds { uint16_t s32 = 0, u32 = 0, s816 = 0, u816 = 0; bool known = false; };
std::vector<LayoutFeeds> sLayoutFeeds;

const LayoutFeeds &layoutFeeds(uint32_t layoutId) {
    if (layoutId < sLayoutFeeds.size() && sLayoutFeeds[layoutId].known) return sLayoutFeeds[layoutId];
    const VertexLayout &l = vertexLayout(layoutId);
    LayoutFeeds f;
    for (int i = 0; i < kMaxVertexAttribs; i++) {
        if (!((l.enabledMask >> i) & 1u)) continue;
        const VertexAttribLayout &a = l.attribs[i];
        const uint16_t bit = (uint16_t)(1u << i);
        switch (a.type) {
        case GL_INT: if (!a.normalized) f.s32 |= bit; break;
        case GL_UNSIGNED_INT: if (!a.normalized) f.u32 |= bit; break;
        case GL_BYTE: case GL_SHORT: f.s816 |= bit; break;
        case GL_UNSIGNED_BYTE: case GL_UNSIGNED_SHORT: f.u816 |= bit; break;
        default: break;
        }
    }
    f.known = true;
    if (layoutId >= sLayoutFeeds.size()) sLayoutFeeds.resize(layoutId + 1);
    sLayoutFeeds[layoutId] = f;
    return sLayoutFeeds[layoutId];
}

std::string firstLines(const std::string &s, int n) {
    size_t at = 0;
    for (int i = 0; i < n && at != std::string::npos; i++) {
        at = s.find('\n', at);
        if (at != std::string::npos) at++;
    }
    return at == std::string::npos ? s : s.substr(0, at);
}

id<MTLFunction> functionFor(const vsm_program *p, int stage, GLuint program, std::string *error) {
    size_t len = 0;
    const char *msl = vsm_program_msl(p, stage, &len);
    id<MTLLibrary> lib = libraryFor(msl, len, error);
    if (!lib) return nil;
    id<MTLFunction> f = nil;
    VSM_POOL {
        f = [lib newFunctionWithName:[NSString stringWithUTF8String:vsm_program_entry_point(p, stage)]];
    }
    if (!f && error) *error = "entry point not found in the generated library";
    return f;
}

} // namespace

void prepareMetal(Exec *e, GLuint program) {
    e->metalTried = true;
    std::string err;
    id<MTLFunction> v = functionFor(e->prog->p, VSM_STAGE_VERTEX, program, &err);
    id<MTLFunction> f = v ? functionFor(e->prog->p, VSM_STAGE_FRAGMENT, program, &err) : nil;
    if (!v || !f) {
        e->metalFailed = true;
        VSM_ERR("M4: program %u: Metal rejected the translated %s shader; draws with it are skipped:\n%s", program, v ? "fragment" : "vertex",
                firstLines(err, 12).c_str());
        return;
    }
    e->fragment = f;
    Variant base;
    base.feedKey = 0;
    base.prog = e->prog;
    base.vertex = v;
    e->variants.clear();
    e->variants.push_back(std::move(base));
    e->lastFeedKey = 0;
    e->lastVariant = 0;
}

namespace {

static_assert((int)LK_None == (int)VSM_LOGIC_NONE && (int)LK_Unorm == (int)VSM_LOGIC_UNORM && (int)LK_Sint == (int)VSM_LOGIC_SINT &&
                  (int)LK_Uint == (int)VSM_LOGIC_UINT,
              "LogicKey kinds");

uint32_t variantFor(Exec *e, uint32_t key, bool points, const LogicKey &logic, GLuint program) {
    for (size_t i = 0; i < e->variants.size(); i++)
        if (e->variants[i].feedKey == key && e->variants[i].points == points && !memcmp(&e->variants[i].logic, &logic, sizeof logic)) return (uint32_t)i;
    Variant v;
    v.feedKey = key;
    v.points = points;
    v.logic = logic;
    std::vector<vsm_attrib_feed> feeds;
    for (int i = 0; i < 16; i++) {
        if ((key >> i) & 1u) feeds.push_back(vsm_attrib_feed{i, VSM_ATTRIB_FEED_SINT});
        if ((key >> (16 + i)) & 1u) feeds.push_back(vsm_attrib_feed{i, VSM_ATTRIB_FEED_UINT});
    }
    vsm_link_options opt{};
    opt.attrib_bindings = e->bindings.data();
    opt.attrib_binding_count = (int32_t)e->bindings.size();
    opt.frag_data_bindings = e->fragBindings.data();
    opt.frag_data_binding_count = (int32_t)e->fragBindings.size();
    opt.attrib_feeds = feeds.data();
    opt.attrib_feed_count = (int32_t)feeds.size();
    opt.uniform_buffer_slot = kSlotDefaultUniforms;
    opt.flags = e->linkFlags; // the variant's vertex outputs must match the base link's fragment function
    if (points) {
        opt.flags |= VSM_LINK_POINTS;
        opt.point_buffer_slot = kSlotBackendPrivate; // M6 binds the point state there for GL_POINTS draws
    }
    if (logic.op) {
        opt.flags |= VSM_LINK_LOGIC_OP;
        opt.logic_op = logic.op;
        for (int i = 0; i < 8 && i < kMaxColorAttachments; i++) {
            opt.logic_targets[i].kind = logic.kind[i];
            memcpy(opt.logic_targets[i].bits, logic.bits[i], 4);
        }
    }
    v.prog = linkCached(e->vs.get(), e->fs.get(), opt);
    std::string err;
    if (!v.prog || !vsm_program_ok(v.prog->p)) {
        err = v.prog ? vsm_program_log(v.prog->p) : "no result";
    } else {
        const vsm_reflection *a = e->r, *b = vsm_program_reflection(v.prog->p);
        // Only the vertex inputs may differ: the uniform blocks and slots the executable binds must be identical.
        if (a->block_size[0] != b->block_size[0] || a->block_size[1] != b->block_size[1] || a->texture_slot_count != b->texture_slot_count ||
            a->uniform_block_count != b->uniform_block_count)
            err = "the variant's uniform layout differs from the base link";
        else
            v.vertex = functionFor(v.prog->p, VSM_STAGE_VERTEX, program, &err);
        // The point variant's fragment function differs from the base only when it reads gl_PointCoord; the
        // logic-op variant's always.
        if (v.vertex && ((points && (b->flags & VSM_PROG_USES_POINT_COORD)) || logic.op)) {
            v.fragment = functionFor(v.prog->p, VSM_STAGE_FRAGMENT, program, &err);
            if (!v.fragment) v.vertex = nil;
        }
    }
    if (!v.vertex) {
        v.failed = true;
        VSM_ERR("M4: program %u: the %svariant (integer feeds: sint 0x%04x, uint 0x%04x) failed; draws with it are skipped:\n%s", program,
                points ? "point " : "", key & 0xFFFF, key >> 16, firstLines(err, 12).c_str());
    }
    e->variants.push_back(std::move(v));
    return (uint32_t)(e->variants.size() - 1);
}

} // namespace
} // namespace m4i

using namespace m4i;

namespace m4 {

const Reflection *reflection(Program *p) {
    if (!p || !p->priv) return nullptr;
    Exec *e = programPriv(p)->exec.get();
    if (!e || e->metalFailed) return nullptr;
    return &e->refl;
}

Functions functions(Program *p, uint32_t vertexLayoutId, const PassLayout &pass, bool allowAsync, bool points, const LogicKey *logic) {
    (void)pass;
    (void)allowAsync; // synchronous for now: translation and newLibraryWithSource run on the calling thread
    Functions out{nil, nil, 0};
    if (!p || !p->priv) return out;
    Exec *e = programPriv(p)->exec.get();
    if (!e) return out;
    if (!e->metalTried) prepareMetal(e, p->name);
    if (e->metalFailed) return out;
    // Feed key: bit i = declare location i as a signed integer, bit 16 + i = as an unsigned integer.
    const LayoutFeeds &lf = layoutFeeds(vertexLayoutId);
    const uint32_t sint = (uint32_t)((lf.s32 & e->floatAttribMask) | (lf.s816 & e->uintAttribMask));
    const uint32_t unsig = (uint32_t)((lf.u32 & e->floatAttribMask) | (lf.u816 & e->intAttribMask));
    const uint32_t key = sint | (unsig << 16);
    const uint64_t fullKey = key | ((uint64_t)points << 32);
    uint32_t vi;
    if (logic && logic->op) { // rare; not through the one-entry cache
        vi = variantFor(e, key, points, *logic, p->name);
    } else if (fullKey == e->lastFeedKey) {
        vi = e->lastVariant;
    } else {
        vi = variantFor(e, key, points, LogicKey{}, p->name);
        e->lastFeedKey = fullKey;
        e->lastVariant = vi;
    }
    const Variant &v = e->variants[vi];
    if (v.failed) return out;
    out.vertex = v.vertex;
    out.fragment = v.fragment ? v.fragment : e->fragment;
    out.variantId = vi;
    return out;
}

} // namespace m4
} // namespace vsm
