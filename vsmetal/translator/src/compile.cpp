// glCompileShader: GLSL text -> SPIR-V with glslang, one stage at a time.
//
// glslang runs with "relaxed Vulkan rules" (GL_EXT_vulkan_glsl_relaxed): loose uniforms are gathered into one
// std140 block per stage (named VsmUniforms here), gl_VertexID/gl_InstanceID are accepted, and in/out variables
// need no locations (the linker assigns them, see link.cpp; glslang's own IO mapping is not run).
#include "vsm_internal.h"

#include <glslang/Public/ResourceLimits.h>
#include <glslang/Public/ShaderLang.h>
#include <glslang/SPIRV/GlslangToSpv.h>

#include <cctype>
#include <cstring>
#include <mutex>
#include <set>

namespace {

const char kInitPrefix[] = "VSMINIT";   // must match spv_scan.cpp

bool ident_char(char c) { return isalnum(static_cast<unsigned char>(c)) || c == '_'; }

// GLSL lets a loose uniform carry an initialiser (`uniform float alphaTest = 0.01;`), and the game relies on
// them. In relaxed-Vulkan mode glslang drops the initialiser with a warning, so each one is moved to a global
// that only exists to carry the constant through to SPIR-V:
//     uniform float alphaTest; float VSMINITalphaTest = (0.01);
// scan_stage() reads the constant back and removes the carrier. Line numbers are unchanged.
// Metal has no double type. Double-precision types become single precision (double -> float, dvecN -> vecN,
// dmatN[xM] -> matN[xM], the lf / LF literal suffix dropped), so shaders with double inputs (glVertexAttribL*) and
// double arithmetic translate; they compute in float precision (Apple's GL runs such shaders on the CPU in true
// double precision: measured). Comments and preprocessor lines are left alone. Source
// without these tokens is returned unchanged.
std::string demote_doubles(const std::string &in)
{
    const char *src = in.c_str();
    const size_t n = in.size();
    auto ident_char = [](char c) { return c == '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9'); };
    std::string out;
    out.reserve(n);
    bool changed = false;
    size_t i = 0;
    while (i < n) {
        const char c = src[i];
        if (c == '/' && i + 1 < n && src[i + 1] == '/') { size_t e = i; while (e < n && src[e] != '\n') e++; out.append(src + i, e - i); i = e; continue; }
        if (c == '/' && i + 1 < n && src[i + 1] == '*') {
            size_t e = i + 2;
            while (e + 1 < n && !(src[e] == '*' && src[e + 1] == '/')) e++;
            e = e + 2 > n ? n : e + 2;
            out.append(src + i, e - i);
            i = e;
            continue;
        }
        if (c == '#') { size_t e = i; while (e < n && src[e] != '\n') { if (src[e] == '\\' && e + 1 < n && src[e + 1] == '\n') e++; e++; } out.append(src + i, e - i); i = e; continue; }
        const bool digitStart = (c >= '0' && c <= '9') || (c == '.' && i + 1 < n && src[i + 1] >= '0' && src[i + 1] <= '9');
        if (digitStart) { // a number: digits, '.', exponent with sign, suffix letters
            size_t e = i;
            while (e < n && (ident_char(src[e]) || src[e] == '.' || ((src[e] == '+' || src[e] == '-') && (src[e - 1] == 'e' || src[e - 1] == 'E')))) e++;
            std::string num(src + i, e - i);
            const bool hex = num.size() > 1 && num[0] == '0' && (num[1] == 'x' || num[1] == 'X');
            if (!hex && num.size() > 2 && (num.compare(num.size() - 2, 2, "lf") == 0 || num.compare(num.size() - 2, 2, "LF") == 0)) {
                num.resize(num.size() - 2);
                changed = true;
            }
            out += num;
            i = e;
            continue;
        }
        if (!ident_char(c)) { out += c; i++; continue; }
        size_t e = i;
        while (e < n && ident_char(src[e])) e++;
        std::string w(src + i, e - i);
        if (w == "double") { w = "float"; changed = true; }
        else if (w.size() == 5 && w.compare(0, 4, "dvec") == 0 && w[4] >= '2' && w[4] <= '4') { w.erase(0, 1); changed = true; }
        else if ((w.size() == 5 || w.size() == 7) && w.compare(0, 4, "dmat") == 0 && w[4] >= '2' && w[4] <= '4' &&
                 (w.size() == 5 || (w[5] == 'x' && w[6] >= '2' && w[6] <= '4'))) { w.erase(0, 1); changed = true; }
        out += w;
        i = e;
    }
    return changed ? out : in;
}

std::string hoist_uniform_initialisers(const char *src, size_t n)
{
    std::string out;
    out.reserve(n + 256);
    size_t copied = 0, i = 0;
    auto skip_space = [&](size_t p) { while (p < n && isspace(static_cast<unsigned char>(src[p]))) p++; return p; };
    auto ident_end = [&](size_t p) { while (p < n && ident_char(src[p])) p++; return p; };
    while (i < n) {
        char c = src[i];
        if (c == '/' && i + 1 < n && src[i + 1] == '/') { while (i < n && src[i] != '\n') i++; continue; }
        if (c == '/' && i + 1 < n && src[i + 1] == '*') {
            i += 2;
            while (i + 1 < n && !(src[i] == '*' && src[i + 1] == '/')) i++;
            i += 2;
            continue;
        }
        if (c == '#') { while (i < n && src[i] != '\n') i++; continue; }   // preprocessor line
        if (!ident_char(c)) { i++; continue; }
        size_t word = i, end = ident_end(i);
        i = end;
        if (end - word != 7 || memcmp(src + word, "uniform", 7) != 0) continue;

        size_t type_begin = skip_space(end), type_end = ident_end(type_begin);
        if (type_end == type_begin) continue;
        std::string first(src + type_begin, type_end - type_begin);
        if (first == "lowp" || first == "mediump" || first == "highp") {
            size_t t = skip_space(type_end);
            type_end = ident_end(t);
            if (type_end == t) continue;
        }
        size_t name_begin = skip_space(type_end), name_end = ident_end(name_begin);
        if (name_end == name_begin) continue;   // a block: `uniform Name {`
        size_t p = skip_space(name_end), array_end = name_end;
        while (p < n && src[p] == '[') {
            while (p < n && src[p] != ']') p++;
            if (p < n) p++;
            array_end = p;
            p = skip_space(p);
        }
        if (p >= n || src[p] != '=') continue;
        size_t expr_begin = p + 1, q = expr_begin;
        int depth = 0;
        bool simple = true;
        for (; q < n && src[q] != ';'; q++) {
            if (src[q] == '(' || src[q] == '[') depth++;
            else if (src[q] == ')' || src[q] == ']') depth--;
            else if ((src[q] == ',' && depth == 0) || src[q] == '{') simple = false;
        }
        if (q >= n || !simple) continue;   // several declarators or a brace initialiser: left to glslang

        std::string type(src + type_begin, type_end - type_begin), name(src + name_begin, name_end - name_begin);
        std::string array(src + name_end, array_end - name_end);
        out.append(src + copied, p - copied);
        out += "; " + type + " " + kInitPrefix + name + array + " = (";
        out.append(src + expr_begin, q - expr_begin);
        out += ");";
        copied = i = q + 1;
    }
    out.append(src + copied, n - copied);
    return out;
}

// Names of loose uniforms declared with a boolean type: `uniform bool b;`, `uniform bvec3 a, c[2];`, with or without a
// precision qualifier or an initialiser. Declarations inside blocks (`uniform Name { ... }`) are not loose uniforms.
// Comments and preprocessor lines are skipped; a declaration in an inactive #if branch can only name a uniform that
// does not exist in the SPIR-V, so it does no harm.
std::set<std::string> collect_bool_uniforms(const std::string &text)
{
    std::set<std::string> out;
    const char *src = text.data();
    const size_t n = text.size();
    auto skip_space = [&](size_t p) { while (p < n && isspace(static_cast<unsigned char>(src[p]))) p++; return p; };
    auto ident_end = [&](size_t p) { while (p < n && ident_char(src[p])) p++; return p; };
    size_t i = 0;
    while (i < n) {
        char c = src[i];
        if (c == '/' && i + 1 < n && src[i + 1] == '/') { while (i < n && src[i] != '\n') i++; continue; }
        if (c == '/' && i + 1 < n && src[i + 1] == '*') {
            i += 2;
            while (i + 1 < n && !(src[i] == '*' && src[i + 1] == '/')) i++;
            i += 2;
            continue;
        }
        if (c == '#') { while (i < n && src[i] != '\n') i++; continue; }
        if (!ident_char(c)) { i++; continue; }
        size_t word = i, end = ident_end(i);
        i = end;
        if (end - word != 7 || memcmp(src + word, "uniform", 7) != 0) continue;
        size_t t = skip_space(end), te = ident_end(t);
        std::string type(src + t, te - t);
        if (type == "lowp" || type == "mediump" || type == "highp") {
            t = skip_space(te);
            te = ident_end(t);
            type.assign(src + t, te - t);
        }
        if (type != "bool" && type != "bvec2" && type != "bvec3" && type != "bvec4") continue;
        size_t p = te;
        for (;;) {   // declarator list: name [array] [= init] {, name ...} ;
            size_t nb = skip_space(p), ne = ident_end(nb);
            if (ne == nb) break;
            out.insert(std::string(src + nb, ne - nb));
            int depth = 0;
            for (p = ne; p < n; p++) {
                if (src[p] == '(' || src[p] == '[' || src[p] == '{') depth++;
                else if (src[p] == ')' || src[p] == ']' || src[p] == '}') depth--;
                else if (depth == 0 && (src[p] == ',' || src[p] == ';')) break;
            }
            if (p >= n || src[p] == ';') break;
            p++;   // past ','
        }
        i = p;
    }
    return out;
}

std::once_flag g_init;

}  // namespace

extern "C" {

void vsm_init(void) { std::call_once(g_init, [] { glslang::InitializeProcess(); }); }
void vsm_shutdown(void) { glslang::FinalizeProcess(); }

vsm_shader *vsm_shader_compile(int stage, const char *source, size_t length)
{
    vsm_init();
    vsm_shader *sh = new vsm_shader;
    sh->stage = stage;
    if (stage != VSM_STAGE_VERTEX && stage != VSM_STAGE_FRAGMENT) {
        sh->log = "ERROR: unsupported shader stage (only vertex and fragment shaders are translated)\n";
        return sh;
    }
    std::string text = demote_doubles(hoist_uniform_initialisers(source ? source : "", source ? length : 0));
    sh->bool_uniforms = collect_bool_uniforms(text);

    const EShLanguage lang = stage == VSM_STAGE_VERTEX ? EShLangVertex : EShLangFragment;
    glslang::TShader shader(lang);
    const char *strings[1] = { text.c_str() };
    const int lengths[1] = { int(text.size()) };
    shader.setStringsWithLengths(strings, lengths, 1);
    shader.setEnvInput(glslang::EShSourceGlsl, lang, glslang::EShClientVulkan, 100);
    shader.setEnvClient(glslang::EShClientVulkan, glslang::EShTargetVulkan_1_0);
    shader.setEnvTarget(glslang::EShTargetSpv, glslang::EShTargetSpv_1_0);
    shader.setEnvInputVulkanRulesRelaxed();
    shader.setGlobalUniformBlockName("VsmUniforms");
    shader.setGlobalUniformSet(0);
    shader.setGlobalUniformBinding(0);
    shader.setAutoMapLocations(true);   // only lifts the "needs a location" checks: mapIO() is never run
    shader.setAutoMapBindings(true);

    // KeepUncalled: uncalled functions stay in the SPIR-V (SPIRV-Cross does not emit them), because what they
    // reference decides which uniforms are active (see StageScan::named_globals).
    const EShMessages messages = EShMessages(EShMsgSpvRules | EShMsgVulkanRules | EShMsgKeepUncalled);
    bool parsed = shader.parse(GetDefaultResources(), 330, ECoreProfile, false, false, messages);
    sh->log = shader.getInfoLog();
    if (parsed) {
        glslang::TProgram program;
        program.addShader(&shader);
        if (program.link(messages)) {
            spv::SpvBuildLogger logger;
            glslang::SpvOptions options;
            options.disableOptimizer = true;
            options.validate = false;
            glslang::GlslangToSpv(*program.getIntermediate(lang), sh->spirv, &logger, &options);
            vsm::scan_stage(sh->spirv, sh->scan);
            if (sh->scan.valid) sh->ok = true;
            else sh->log += "ERROR: internal: " + sh->scan.error + "\n";
        } else {
            sh->log += program.getInfoLog();
        }
    }
    while (!sh->log.empty() && (sh->log.back() == '\n' || sh->log.back() == ' ')) sh->log.pop_back();
    if (!sh->log.empty()) sh->log += "\n";
    return sh;
}

int vsm_shader_ok(const vsm_shader *s) { return s && s->ok; }
const char *vsm_shader_log(const vsm_shader *s) { return s ? s->log.c_str() : ""; }
int vsm_shader_stage(const vsm_shader *s) { return s ? s->stage : -1; }
const uint32_t *vsm_shader_spirv(const vsm_shader *s, size_t *word_count)
{
    if (word_count) *word_count = s ? s->spirv.size() : 0;
    return s && !s->spirv.empty() ? s->spirv.data() : nullptr;
}
void vsm_shader_free(vsm_shader *s) { delete s; }

}  // extern "C"
