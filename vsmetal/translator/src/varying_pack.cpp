// Vertex-output packing: rewrites the generated MSL of a linked program so that the smooth float
// varyings travel in fewer, fuller vectors. The values are moved, not changed: each component is interpolated on its
// own by the GPU, so a component in .w of a float4 gets the same bits it would get as a scalar.
//
// Only edits the text SPIRV-Cross produced (like apply_attribute_feeds in link.cpp):
//   vertex   struct main0_out { TYPE name [[user(locnN)]]; ... float4 gl_Position [[position]]; };
//            vertex main0_out main0(...) { main0_out out = {}; ... return out; }
//   fragment struct main0_in { TYPE name [[user(locnN)]]; ... };
//            fragment ... main0(main0_in in [[stage_in]], ...) { ... }
// The original structs stay as the shader's local variables (main0_out_u / main0_in_u), so every use of out.x and
// in.x, including passing them by reference, is untouched; a pack function builds the real output at each return
// and an unpack function rebuilds `in` at the top of the fragment function.
//
// Modes (vsm::VaryingPackMode): pack only (bit-exact); and two measurement-only modes that change the picture
// or the cost on purpose (half: every packed group as half; extra: 16 more output components).
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>
#include <vector>

#include "vsm_internal.h"

namespace vsm {
namespace {

struct Member {
    std::string line;     // the original line, without the newline
    std::string type;     // float, float2, ...
    std::string name;
    std::string attrs;    // everything from the first [[ to the ;
    int width = 0;        // 1..4 for float types that can be packed, 0 otherwise
    std::string interp;   // attributes other than [[user(...)]]: must be equal inside a group
    std::string user;     // the user(...) name, empty for builtins
};

int float_width(const std::string &t) {
    if (t == "float") return 1;
    if (t == "float2") return 2;
    if (t == "float3") return 3;
    if (t == "float4") return 4;
    return 0;
}

bool parse_struct(const std::string &msl, const char *name, size_t &begin, size_t &end, std::vector<Member> &out) {
    std::string head = std::string("struct ") + name + "\n{\n";
    begin = msl.find(head);
    if (begin == std::string::npos) return false;
    size_t body = begin + head.size();
    end = msl.find("\n};", body);
    if (end == std::string::npos) return false;
    end += 3;  // past "\n};"
    for (size_t at = body; at < end - 3;) {
        size_t eol = msl.find('\n', at);
        if (eol == std::string::npos || eol > end - 3) eol = end - 3;
        std::string line = msl.substr(at, eol - at);
        at = eol + 1;
        if (line.find_first_not_of(' ') == std::string::npos) continue;
        Member m;
        m.line = line;
        size_t t0 = line.find_first_not_of(' ');
        size_t t1 = line.find(' ', t0);
        size_t n1 = t1 == std::string::npos ? t1 : line.find_first_of(" ;[", t1 + 1);
        if (t1 == std::string::npos || n1 == std::string::npos) return false;
        m.type = line.substr(t0, t1 - t0);
        m.name = line.substr(t1 + 1, n1 - t1 - 1);
        size_t a = line.find("[[");
        size_t semi = line.rfind(';');
        if (a != std::string::npos && semi != std::string::npos && semi > a) m.attrs = line.substr(a, semi - a);
        // split attributes
        for (size_t p = m.attrs.find("[["); p != std::string::npos; p = m.attrs.find("[[", p + 2)) {
            size_t q = m.attrs.find("]]", p);
            if (q == std::string::npos) return false;
            std::string one = m.attrs.substr(p + 2, q - p - 2);
            if (one.compare(0, 5, "user(") == 0) m.user = one.substr(5, one.size() - 6);
            else m.interp += "[[" + one + "]]";
        }
        if (m.name.find('[') != std::string::npos) m.width = 0;  // arrays: left alone
        else m.width = m.user.empty() ? 0 : float_width(m.type);
        out.push_back(m);
    }
    return true;
}

struct Slot { int member; int comp; int width; };   // member index, first component in the group, width
struct Group { std::string interp; int used = 0; std::vector<Slot> parts; };

const char *kSwz = "xyzw";
std::string comps(int first, int width) { return std::string(kSwz + first, kSwz + first + width); }

// Groups the packable members (largest first, first fit). Members of width 4 are left as they are.
std::vector<Group> make_groups(const std::vector<Member> &ms, const std::vector<int> &packable) {
    std::vector<int> order = packable;
    std::stable_sort(order.begin(), order.end(), [&](int a, int b) { return ms[a].width > ms[b].width; });
    std::vector<Group> gs;
    for (int i : order) {
        const Member &m = ms[i];
        Group *fit = nullptr;
        for (Group &g : gs)
            if (g.interp == m.interp && g.used + m.width <= 4) { fit = &g; break; }
        if (!fit) { gs.push_back(Group{m.interp, 0, {}}); fit = &gs.back(); }
        fit->parts.push_back({i, fit->used, m.width});
        fit->used += m.width;
    }
    return gs;
}

std::string vec_type(bool half, int n) {
    std::string t = half ? "half" : "float";
    return n == 1 ? t : t + std::to_string(n);
}

}  // namespace

// Returns false (and leaves both texts unchanged) when the text does not have the expected shape.
bool pack_varyings(std::string &vs, std::string &fs, VaryingPackMode mode) {
    std::vector<Member> vo, fi;
    size_t vb, ve, fb, fe;
    if (!parse_struct(vs, "main0_out", vb, ve, vo)) return false;
    if (!parse_struct(fs, "main0_in", fb, fe, fi)) return false;
    // The vertex function and the fragment function's stage_in parameter.
    const std::string vsig = "vertex main0_out main0(";
    size_t vf = vs.find(vsig);
    if (vf == std::string::npos) return false;
    size_t fsig = fs.find("main0(main0_in in [[stage_in]]");
    if (fsig == std::string::npos) return false;

    // Packable: smooth float members read by the fragment stage (same user name on both sides, same type).
    std::map<std::string, int> fByUser;
    for (size_t i = 0; i < fi.size(); i++)
        if (!fi[i].user.empty()) fByUser[fi[i].user] = (int)i;
    std::vector<int> packable;      // indices into fi
    std::map<int, int> vOfF;        // fi index -> vo index
    for (size_t i = 0; i < vo.size(); i++) {
        if (!vo[i].width || (vo[i].width == 4 && mode != VaryingPackMode::Half)) continue;
        auto it = fByUser.find(vo[i].user);
        if (it == fByUser.end()) continue;
        const Member &f = fi[it->second];
        if (f.type != vo[i].type || f.width != vo[i].width) continue;
        packable.push_back(it->second);
        vOfF[it->second] = (int)i;
    }
    if (packable.size() < 2 && mode == VaryingPackMode::Pack) return false;
    std::vector<Group> groups = make_groups(fi, packable);
    const bool half = mode == VaryingPackMode::Half;
    const bool extra = mode == VaryingPackMode::Extra;
    std::vector<bool> fPacked(fi.size()), vPacked(vo.size());
    for (int i : packable) { fPacked[i] = true; vPacked[vOfF[i]] = true; }

    // ---- vertex
    std::string vstruct = "struct main0_out_u\n{\n";
    for (const Member &m : vo) {
        std::string l = m.line;
        size_t a = l.find(" [[");
        if (a != std::string::npos) l = l.substr(0, a) + ";";
        vstruct += l + "\n";
    }
    vstruct += "};\n\nstruct main0_out\n{\n";
    for (size_t i = 0; i < vo.size(); i++)
        if (!vPacked[i]) vstruct += vo[i].line + "\n";
    for (size_t g = 0; g < groups.size(); g++)
        vstruct += "    " + vec_type(half, groups[g].used) + " vsm_pk" + std::to_string(g) + " [[user(vsmpk" + std::to_string(g) + ")]]" + groups[g].interp + ";\n";
    if (extra)
        for (int k = 0; k < 4; k++) vstruct += "    float4 vsm_x" + std::to_string(k) + " [[user(vsmx" + std::to_string(k) + ")]];\n";
    vstruct += "};\n\nstatic inline __attribute__((always_inline))\nmain0_out vsm_pack(thread const main0_out_u& u)\n{\n    main0_out o;\n";
    for (size_t i = 0; i < vo.size(); i++)
        if (!vPacked[i]) vstruct += "    o." + vo[i].name + " = u." + vo[i].name + ";\n";
    for (size_t g = 0; g < groups.size(); g++) {
        std::string args;
        for (const Slot &s : groups[g].parts) args += (args.empty() ? "" : ", ") + std::string("u.") + vo[vOfF[s.member]].name;
        vstruct += "    o.vsm_pk" + std::to_string(g) + " = " + vec_type(half, groups[g].used) + "(" + (half ? vec_type(false, groups[g].used) + "(" + args + ")" : args) + ");\n";
    }
    if (extra)
        for (int k = 0; k < 4; k++) vstruct += "    o.vsm_x" + std::to_string(k) + " = u.gl_Position * " + std::to_string(k + 2) + ".0;\n";
    vstruct += "    return o;\n}\n";
    std::string vbody = vs.substr(ve);
    size_t vfb = vbody.find(vsig);
    size_t decl = vbody.find("    main0_out out = {};", vfb);
    if (decl == std::string::npos) return false;
    vbody.replace(decl, strlen("    main0_out out = {};"), "    main0_out_u out = {};");
    for (size_t at = vbody.find("return out;", vfb); at != std::string::npos; at = vbody.find("return out;", at))
        vbody.replace(at, strlen("return out;"), "return vsm_pack(out);");

    // ---- fragment
    std::string fstruct = "struct main0_in_u\n{\n";
    for (const Member &m : fi) {
        std::string l = m.line;
        size_t a = l.find(" [[");
        if (a != std::string::npos) l = l.substr(0, a) + ";";
        fstruct += l + "\n";
    }
    fstruct += "};\n\nstruct main0_in\n{\n";
    for (size_t i = 0; i < fi.size(); i++)
        if (!fPacked[i]) fstruct += fi[i].line + "\n";
    for (size_t g = 0; g < groups.size(); g++)
        fstruct += "    " + vec_type(half, groups[g].used) + " vsm_pk" + std::to_string(g) + " [[user(vsmpk" + std::to_string(g) + ")]]" + groups[g].interp + ";\n";
    if (extra)
        for (int k = 0; k < 4; k++) fstruct += "    float4 vsm_x" + std::to_string(k) + " [[user(vsmx" + std::to_string(k) + ")]];\n";
    fstruct += "};\n\nstatic inline __attribute__((always_inline))\nmain0_in_u vsm_unpack(thread const main0_in& i)\n{\n    main0_in_u u;\n";
    for (size_t i = 0; i < fi.size(); i++)
        if (!fPacked[i]) fstruct += "    u." + fi[i].name + " = i." + fi[i].name + ";\n";
    for (size_t g = 0; g < groups.size(); g++)
        for (const Slot &s : groups[g].parts) {
            std::string src = "i.vsm_pk" + std::to_string(g) + (groups[g].used == 1 ? "" : "." + comps(s.comp, s.width));
            fstruct += "    u." + fi[s.member].name + " = " + (half ? vec_type(false, s.width) + "(" + src + ")" : src) + ";\n";
        }
    fstruct += "    return u;\n}\n";
    std::string fbody = fs.substr(fe);
    size_t fsb = fbody.find("main0(main0_in in [[stage_in]]");
    fbody.replace(fsb, strlen("main0(main0_in in [[stage_in]]"), "main0(main0_in vsm_in [[stage_in]]");
    size_t open = fbody.find("\n{\n", fsb);
    if (open == std::string::npos) return false;
    std::string first = "    main0_in_u in = vsm_unpack(vsm_in);\n";
    if (extra) first += "    if (vsm_in.vsm_x0.x == 1234567.0 && vsm_in.vsm_x1.y == 7654321.0 && vsm_in.vsm_x2.z == 1.5 && vsm_in.vsm_x3.w == 2.5) discard_fragment();\n";
    fbody.insert(open + 3, first);

    vs = vs.substr(0, vb) + vstruct + vbody;
    fs = fs.substr(0, fb) + fstruct + fbody;
    return true;
}

}  // namespace vsm

namespace vsm {

// ---- trim (the kept mode) -------------------------------------------------------------------------------
// Removes vertex-output components without changing a bit of what the fragment stage computes:
//   1. Components the fragment stage never reads: a float2/3/4 input that the fragment function only ever reads
//      through swizzles (`in.worldPos.xyz`, never `in.worldPos` whole or by reference) is narrowed to the components
//      it reads. The others were never used.
//   2. Outputs that are one uniform at every vertex: a vertex output written exactly once, by the statement
//      `    out.X = U.Y;` at the top level of main (U the vertex stage's loose-uniform block, Y a plain member), and not
//      touched anywhere else, is not output at all; the fragment stage reads U.Y from the vertex stage's block, which
//      the backend binds to the fragment stage too (buffer kTrimVertexBlockSlot, flag VSM_PROG_FS_READS_VS_BLOCK). On
//      Apple's GPU the interpolation of a value that is the same at all three vertices returns exactly that value
//     , so the fragment stage sees the same bits.
namespace {
bool builtin_type(const std::string &t) {
    static const char *ok[] = {"float", "float2", "float3", "float4", "int", "int2", "int3", "int4", "uint", "uint2", "uint3", "uint4",
                               "float2x2", "float3x3", "float4x4", "float2x3", "float2x4", "float3x2", "float3x4", "float4x2", "float4x3",
                               "packed_float3", "packed_float2", "packed_float4", "half", "half2", "half3", "half4", "char", "uchar", "short", "ushort"};
    for (const char *o : ok) if (t == o) return true;
    return false;
}
size_t count_word(const std::string &s, const std::string &w) {
    size_t n = 0;
    for (size_t at = s.find(w); at != std::string::npos; at = s.find(w, at + 1)) {
        char next = at + w.size() < s.size() ? s[at + w.size()] : ' ';
        char prev = at ? s[at - 1] : ' ';
        if ((isalnum((unsigned char)next) || next == '_') || isalnum((unsigned char)prev) || prev == '_' || prev == '.') continue;
        n++;
    }
    return n;
}
}  // namespace

bool trim_varyings(std::string &vs, std::string &fs, bool *forwards) {
    *forwards = false;
    std::vector<Member> vo, fi;
    size_t vb, ve, fb, fe;
    if (!parse_struct(vs, "main0_out", vb, ve, vo)) return false;
    if (!parse_struct(fs, "main0_in", fb, fe, fi)) return false;
    const std::string vsig = "vertex main0_out main0(";
    size_t vf = vs.find(vsig);
    if (vf == std::string::npos) return false;
    const std::string fsigText = "main0(main0_in in [[stage_in]]";
    size_t fsig = fs.find(fsigText);
    if (fsig == std::string::npos) return false;
    std::string vmain = vs.substr(vf);
    std::string fbodyAll = fs.substr(fsig);

    // The vertex stage's loose-uniform block parameter, if any: `constant VsmUniforms& _N [[buffer(`
    std::string uvar;
    {
        size_t eol = vmain.find('\n');
        std::string sig = vmain.substr(0, eol);
        size_t p = sig.find("constant VsmUniforms& ");
        if (p != std::string::npos) {
            size_t q = p + strlen("constant VsmUniforms& ");
            size_t r = sig.find(' ', q);
            if (r != std::string::npos) uvar = sig.substr(q, r - q);
        }
    }
    // The vertex block's struct text, if every member has a builtin type (it is copied into the fragment source).
    std::string ustruct;
    if (!uvar.empty()) {
        size_t a = vs.find("struct VsmUniforms\n{\n");
        size_t b = a == std::string::npos ? a : vs.find("\n};", a);
        if (b != std::string::npos) {
            std::string body = vs.substr(a, b + 3 - a);
            bool ok = true;
            size_t lineStart = body.find("{\n") + 2;
            while (ok && lineStart < body.size()) {
                size_t eol = body.find('\n', lineStart);
                if (eol == std::string::npos) break;
                std::string line = body.substr(lineStart, eol - lineStart);
                lineStart = eol + 1;
                if (line == "};") break;
                size_t t0 = line.find_first_not_of(' ');
                if (t0 == std::string::npos) continue;
                size_t t1 = line.find(' ', t0);
                if (t1 == std::string::npos || !builtin_type(line.substr(t0, t1 - t0))) ok = false;
            }
            if (ok) { ustruct = body; ustruct.replace(0, strlen("struct VsmUniforms"), "struct VsmUniformsVS"); }
        }
    }

    // Measurement: VSM_GPU2_TRIM_RULES bit 1 = unread components, bit 2 = uniform copies (default both).
    static const int rules = getenv("VSM_GPU2_TRIM_RULES") ? atoi(getenv("VSM_GPU2_TRIM_RULES")) : 3;
    if (!(rules & 2)) ustruct.clear();
    enum Kind { Keep, Narrow, Forward };
    struct Plan { Kind kind = Keep; std::string comps; std::string umember; };
    std::map<std::string, Plan> byUser;   // keyed by user(...) name
    bool any = false;
    for (const Member &f : fi) {
        if (f.user.empty()) continue;
        const Member *v = nullptr;
        for (const Member &m : vo) if (m.user == f.user) v = &m;
        if (!v || v->type != f.type) continue;
        Plan p;
        // 2. uniform copy
        if (!ustruct.empty()) {
            const std::string w = "out." + v->name;
            std::string pat = "\n    " + w + " = " + uvar + ".";
            size_t at = vmain.find(pat);
            if (at != std::string::npos && count_word(vs, w) == 1) {
                size_t s = at + pat.size();
                size_t e = vmain.find(";\n", s);
                std::string mem = e == std::string::npos ? "" : vmain.substr(s, e - s);
                bool plain = !mem.empty() && std::all_of(mem.begin(), mem.end(), [](char c) { return isalnum((unsigned char)c) || c == '_'; });
                if (plain) { p.kind = Forward; p.umember = mem; }
            }
        }
        // 1. unread components
        if (p.kind == Keep && f.width >= 2 && (rules & 1)) {
            const std::string w = "in." + f.name;
            std::string comps;
            bool whole = false;
            for (size_t at = fbodyAll.find(w); at != std::string::npos; at = fbodyAll.find(w, at + 1)) {
                char prev = at ? fbodyAll[at - 1] : ' ';
                size_t end = at + w.size();
                char next = end < fbodyAll.size() ? fbodyAll[end] : ' ';
                if (isalnum((unsigned char)prev) || prev == '_' || prev == '.') continue;
                if (isalnum((unsigned char)next) || next == '_') continue;
                if (next != '.') { whole = true; break; }
                size_t k = end + 1;
                while (k < fbodyAll.size() && strchr("xyzw", fbodyAll[k])) comps += fbodyAll[k++];
                if (k == end + 1 || isalnum((unsigned char)fbodyAll[k]) || fbodyAll[k] == '_') { whole = true; break; }
            }
            if (!whole) {
                std::string used;
                for (char c : std::string("xyzw").substr(0, f.width)) if (comps.find(c) != std::string::npos) used += c;
                if (!used.empty() && (int)used.size() < f.width) { p.kind = Narrow; p.comps = used; }
            }
        }
        if (p.kind != Keep) { byUser[f.user] = p; any = true; if (p.kind == Forward) *forwards = true; }
    }
    if (!any) return false;

    auto narrowType = [](size_t n) { return n == 1 ? std::string("float") : "float" + std::to_string(n); };
    auto stripAttrs = [](const std::string &l) { size_t a = l.find(" [["); return a == std::string::npos ? l : l.substr(0, a) + ";"; };

    // ---- vertex
    std::string vstruct = "struct main0_out_u\n{\n";
    for (const Member &m : vo) vstruct += stripAttrs(m.line) + "\n";
    vstruct += "};\n\nstruct main0_out\n{\n";
    for (const Member &m : vo) {
        auto it = byUser.find(m.user);
        if (m.user.empty() || it == byUser.end()) { vstruct += m.line + "\n"; continue; }
        if (it->second.kind == Forward) continue;
        vstruct += "    " + narrowType(it->second.comps.size()) + " " + m.name + " " + m.attrs + ";\n";
    }
    vstruct += "};\n\nstatic inline __attribute__((always_inline))\nmain0_out vsm_pack(thread const main0_out_u& u)\n{\n    main0_out o;\n";
    for (const Member &m : vo) {
        auto it = byUser.find(m.user);
        if (m.user.empty() || it == byUser.end()) vstruct += "    o." + m.name + " = u." + m.name + ";\n";
        else if (it->second.kind == Narrow) vstruct += "    o." + m.name + " = u." + m.name + "." + it->second.comps + ";\n";
    }
    vstruct += "    return o;\n}\n";
    std::string vbody = vs.substr(ve);
    size_t vfb = vbody.find(vsig);
    size_t decl = vbody.find("    main0_out out = {};", vfb);
    if (decl == std::string::npos) return false;
    vbody.replace(decl, strlen("    main0_out out = {};"), "    main0_out_u out = {};");
    for (size_t at = vbody.find("return out;", vfb); at != std::string::npos; at = vbody.find("return out;", at))
        vbody.replace(at, strlen("return out;"), "return vsm_pack(out);");

    // ---- fragment
    std::string fstruct = (*forwards ? ustruct + "\n\n" : std::string()) + "struct main0_in_u\n{\n";
    for (const Member &m : fi) fstruct += stripAttrs(m.line) + "\n";
    fstruct += "};\n\nstruct main0_in\n{\n";
    for (const Member &m : fi) {
        auto it = byUser.find(m.user);
        if (m.user.empty() || it == byUser.end()) { fstruct += m.line + "\n"; continue; }
        if (it->second.kind == Forward) continue;
        fstruct += "    " + narrowType(it->second.comps.size()) + " " + m.name + " " + m.attrs + ";\n";
    }
    fstruct += "};\n\nstatic inline __attribute__((always_inline))\nmain0_in_u vsm_unpack(thread const main0_in& i";
    if (*forwards) fstruct += ", constant VsmUniformsVS& vsu";
    fstruct += ")\n{\n    main0_in_u u;\n";
    for (const Member &m : fi) {
        auto it = byUser.find(m.user);
        if (m.user.empty() || it == byUser.end()) { fstruct += "    u." + m.name + " = i." + m.name + ";\n"; continue; }
        const Plan &p = it->second;
        if (p.kind == Forward) { fstruct += "    u." + m.name + " = vsu." + p.umember + ";\n"; continue; }
        fstruct += "    u." + m.name + " = " + m.type + "(0.0);\n";
        for (size_t j = 0; j < p.comps.size(); j++)
            fstruct += "    u." + m.name + "." + p.comps[j] + " = i." + m.name + (p.comps.size() == 1 ? "" : std::string(".") + "xyzw"[j]) + ";\n";
    }
    fstruct += "    return u;\n}\n";
    std::string fbody = fs.substr(fe);
    size_t fsb = fbody.find(fsigText);
    std::string repl = "main0(main0_in vsm_in [[stage_in]]";
    if (*forwards) repl += ", constant VsmUniformsVS& vsm_vsu [[buffer(" + std::to_string(kTrimVertexBlockSlot) + ")]]";
    fbody.replace(fsb, fsigText.size(), repl);
    size_t open = fbody.find("\n{\n", fsb);
    if (open == std::string::npos) return false;
    fbody.insert(open + 3, std::string("    main0_in_u in = vsm_unpack(vsm_in") + (*forwards ? ", vsm_vsu" : "") + ");\n");

    vs = vs.substr(0, vb) + vstruct + vbody;
    fs = fs.substr(0, fb) + fstruct + fbody;
    return true;
}

}  // namespace vsm
