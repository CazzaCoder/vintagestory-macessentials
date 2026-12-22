// M4 unit tests: the GL shader/program object layer, uniforms, reflection, Metal functions and variants, on a real
// Metal device, offscreen. Also measures the glUniform* and bindUniforms hot paths.
//
// Run with MTL_DEBUG_LAYER=1 (and MTL_SHADER_VALIDATION=1) to have Metal's validation check every encoder call.
// VSMETAL_SHADER_CACHE is pointed at a fresh scratch directory unless the caller set it.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <regex>
#include <string>
#include <vector>

#include "m4_shaders/m4_internal.h"
#include "vsm_entrypoints.h"
#include "vsmetal.h"

using namespace vsm;
namespace G = vsm::gl;

static int gFail = 0, gChecks = 0;
#define CHECK(c)                                                                                                     \
    do {                                                                                                             \
        gChecks++;                                                                                                   \
        if (!(c)) { gFail++; fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #c); }                          \
    } while (0)
#define CHECK_EQ(a, b)                                                                                               \
    do {                                                                                                             \
        gChecks++;                                                                                                   \
        long long va_ = (long long)(a), vb_ = (long long)(b);                                                        \
        if (va_ != vb_) { gFail++; fprintf(stderr, "FAIL %s:%d: %s == %lld, expected %s == %lld\n", __FILE__, __LINE__, #a, va_, #b, vb_); } \
    } while (0)
#define CHECK_ERR(e) CHECK_EQ(G::GetError(), (e))

static double nowNs() {
    using namespace std::chrono;
    return (double)duration_cast<nanoseconds>(steady_clock::now().time_since_epoch()).count();
}

// ---- helpers ---------------------------------------------------------------------------------------------------
static GLuint shader(GLenum type, const std::string &src, bool expectOk = true) {
    GLuint s = G::CreateShader(type);
    const GLchar *p = src.c_str();
    GLint len = (GLint)src.size();
    G::ShaderSource(s, 1, &p, &len);
    G::CompileShader(s);
    GLint ok = 0;
    G::GetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if ((ok != 0) != expectOk) {
        char log[4096];
        G::GetShaderInfoLog(s, sizeof log, nullptr, log);
        fprintf(stderr, "compile status %d unexpected:\n%s\n", ok, log);
        gFail++;
    }
    return s;
}

static std::string programLog(GLuint p) {
    GLint n = 0;
    G::GetProgramiv(p, GL_INFO_LOG_LENGTH, &n);
    std::string s((size_t)(n > 0 ? n : 1), '\0');
    GLsizei got = 0;
    G::GetProgramInfoLog(p, (GLsizei)s.size(), &got, s.data());
    s.resize((size_t)got);
    return s;
}

static GLuint program(GLuint vs, GLuint fs, bool expectOk = true) {
    GLuint p = G::CreateProgram();
    G::AttachShader(p, vs);
    G::AttachShader(p, fs);
    G::LinkProgram(p);
    GLint ok = 0;
    G::GetProgramiv(p, GL_LINK_STATUS, &ok);
    if ((ok != 0) != expectOk) {
        fprintf(stderr, "link status %d unexpected:\n%s\n", ok, programLog(p).c_str());
        gFail++;
    }
    return p;
}

static float rdf(const uint8_t *b, int off) { float f; memcpy(&f, b + off, 4); return f; }
static int32_t rdi(const uint8_t *b, int off) { int32_t v; memcpy(&v, b + off, 4); return v; }

// ---- sources ---------------------------------------------------------------------------------------------------
// Program A: one of every uniform form. The vertex block layout is computed by hand below (std140, declaration order,
// inactive uniforms keep their space: glslang builds the block from the declarations).
static const char *kVsA = R"(#version 330 core
uniform float uF;
uniform vec2 uV2;
uniform vec3 uV3;
uniform vec4 uV4;
uniform int uI;
uniform ivec3 uI3;
uniform mat4 uM4;
uniform mat4x3 uM43;
uniform float uFA[4];
uniform vec3 uV3A[3];
uniform vec4 uV4A[2];
uniform vec2 uV2A[2];
uniform mat4 uM4A[2];
uniform bool uB;
uniform float uInactive;
uniform float uInit = 0.25;
out vec4 vcol;
void main() {
    vec2 p = vec2((gl_VertexID & 1) * 4 - 1, (gl_VertexID & 2) * 2 - 1);
    gl_Position = uM4 * vec4(p, 0.0, 1.0);
    vcol = vec4(uF, uV3) + uV4 + vec4(uV2, float(uI), uFA[2]) + vec4(uM43 * vec4(1.0), 0.0) + vec4(uV3A[1], 0.0) + uV4A[1]
         + vec4(uV2A[1], float(uI3.y), uInit) + uM4A[1][2] + (uB ? vec4(1.0) : vec4(0.0));
}
)";
static const char *kFsA = R"(#version 330 core
uniform vec4 fColor;
uniform float uF;
uniform sampler2D tex0;
uniform sampler2DShadow shadowTex;
uniform sampler2DArray OITaccumulation;
uniform sampler2D texArr[3];
in vec4 vcol;
out vec4 outColor;
void main() {
    outColor = fColor * uF + vcol * 0.0 + texture(tex0, vec2(0.5)) * 0.0 + vec4(texture(shadowTex, vec3(0.5)) * 0.0)
             + texture(OITaccumulation, vec3(0.5, 0.5, 0.0)) * 0.0 + texture(texArr[2], vec2(0.5)) * 0.0;
}
)";
// A fragment shader reading inputs the vertex stage does not write (what Mac Essentials' ShaderRepair fixes).
static const char *kFsMissing = R"(#version 330 core
in vec4 vcol;
in vec3 normal;
in vec2 uvExtra;
out vec4 outColor;
void main() { outColor = vcol + vec4(normal, 1.0) + vec4(uvExtra, 0.0, 0.0); }
)";
// Depth bias and gl_FragCoord: the game's `gl_Position.w += ...` and window-space addressing.
static const char *kVsDepth = R"(#version 330 core
uniform float uZ;
uniform float uBias;
void main() {
    vec2 p = vec2((gl_VertexID & 1) * 4 - 1, (gl_VertexID & 2) * 2 - 1);
    gl_Position = vec4(p * (1.0 + uBias), uZ, 1.0);
    gl_Position.w += uBias;
}
)";
static const char *kFsDepth = R"(#version 330 core
out vec4 outColor;
void main() { outColor = vec4(gl_FragCoord.z, gl_FragCoord.y, gl_FragCoord.x, 1.0); }
)";
// Integer data feeding a float input.
static const char *kVsFeed = R"(#version 330 core
layout(location = 0) in float aValue;
layout(location = 1) in vec2 aPos;
out float vValue;
void main() { gl_Position = vec4(aPos, 0.0, 1.0); vValue = aValue; }
)";
static const char *kFsFeed = R"(#version 330 core
in float vValue;
out vec4 outColor;
void main() { outColor = vec4(vValue / 255.0, 0.0, 0.0, 1.0); }
)";
// A loose-uniform block over 4 KB (goes through the scratch path, not setFragmentBytes).
static const char *kFsBig = R"(#version 330 core
uniform vec4 big[300];
uniform int pick;
out vec4 outColor;
void main() { outColor = big[pick]; }
)";
static const char *kVsQuad = R"(#version 330 core
void main() { vec2 p = vec2((gl_VertexID & 1) * 4 - 1, (gl_VertexID & 2) * 2 - 1); gl_Position = vec4(p, 0.0, 1.0); }
)";

// ---- tests -----------------------------------------------------------------------------------------------------

static void testNamesAndCompile() {
    // Fresh context: shaders and programs share one sequence (shader 1, shader 2, program 3).
    GLuint vs = G::CreateShader(GL_VERTEX_SHADER), fs = G::CreateShader(GL_FRAGMENT_SHADER), p = G::CreateProgram();
    CHECK_EQ(vs, 1);
    CHECK_EQ(fs, 2);
    CHECK_EQ(p, 3);
    GLint v = -1;
    G::GetShaderiv(vs, GL_SHADER_TYPE, &v);
    CHECK_EQ(v, GL_VERTEX_SHADER);
    G::GetShaderiv(vs, GL_SHADER_SOURCE_LENGTH, &v);
    CHECK_EQ(v, 0);
    G::GetShaderiv(vs, GL_COMPILE_STATUS, &v);
    CHECK_EQ(v, GL_FALSE);
    G::GetProgramiv(vs, GL_LINK_STATUS, &v); // a shader name given to a program query
    CHECK_ERR(GL_INVALID_OPERATION);
    G::GetShaderiv(99, GL_COMPILE_STATUS, &v);
    CHECK_ERR(GL_INVALID_VALUE);

    // Explicit length: bytes past it are not part of the source.
    std::string src = std::string(kVsQuad) + "garbage that does not compile {{{";
    const GLchar *ptr = src.c_str();
    GLint len = (GLint)strlen(kVsQuad);
    G::ShaderSource(vs, 1, &ptr, &len);
    G::GetShaderiv(vs, GL_SHADER_SOURCE_LENGTH, &v);
    CHECK_EQ(v, len + 1);
    G::CompileShader(vs);
    G::GetShaderiv(vs, GL_COMPILE_STATUS, &v);
    CHECK_EQ(v, GL_TRUE);
    G::GetShaderiv(vs, GL_INFO_LOG_LENGTH, &v);
    CHECK_EQ(v, 0);
    // Several strings, NUL-terminated (length null) and negative lengths.
    const GLchar *parts[3] = {"#version 330 core\n", "void main() { gl_Position = vec4(0.0); }", "\n// tail"};
    GLint lens[3] = {-1, -1, 4};
    G::ShaderSource(vs, 3, parts, lens);
    G::GetShaderiv(vs, GL_SHADER_SOURCE_LENGTH, &v);
    CHECK_EQ(v, (GLint)(strlen(parts[0]) + strlen(parts[1]) + 4 + 1));
    G::CompileShader(vs);
    G::GetShaderiv(vs, GL_COMPILE_STATUS, &v);
    CHECK_EQ(v, GL_TRUE);

    // A broken shader: status false, a GL-style log, INFO_LOG_LENGTH counts the terminator, truncation.
    const char *bad = "#version 330 core\nvoid main() { undefinedThing = 1; }\n";
    G::ShaderSource(fs, 1, &bad, nullptr);
    G::CompileShader(fs);
    G::GetShaderiv(fs, GL_COMPILE_STATUS, &v);
    CHECK_EQ(v, GL_FALSE);
    GLint loglen = 0;
    G::GetShaderiv(fs, GL_INFO_LOG_LENGTH, &loglen);
    CHECK(loglen > 1);
    std::string log((size_t)loglen, 'x');
    GLsizei got = -1;
    G::GetShaderInfoLog(fs, loglen, &got, log.data());
    CHECK_EQ(got, loglen - 1);
    CHECK_EQ(log[(size_t)loglen - 1], 0);
    CHECK(log.find("ERROR: 0:2:") != std::string::npos);
    char small[8];
    G::GetShaderInfoLog(fs, sizeof small, &got, small);
    CHECK_EQ(got, 7);
    CHECK_EQ(small[7], 0);
    printf("  broken shader log: %s", log.c_str());

    // Linking with a failed shader.
    G::AttachShader(p, vs);
    G::AttachShader(p, fs);
    G::AttachShader(p, fs);
    CHECK_ERR(GL_INVALID_OPERATION); // attached twice
    G::GetProgramiv(p, GL_ATTACHED_SHADERS, &v);
    CHECK_EQ(v, 2);
    G::LinkProgram(p);
    G::GetProgramiv(p, GL_LINK_STATUS, &v);
    CHECK_EQ(v, GL_FALSE);
    CHECK(programLog(p).find("not successfully compiled") != std::string::npos);
    G::GetUniformLocation(p, "x");
    CHECK_ERR(GL_INVALID_OPERATION);
    G::UseProgram(p);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::DeleteProgram(p);
    G::DeleteShader(vs);
    G::DeleteShader(fs);
    CHECK_ERR(GL_NO_ERROR);
    // Names come back.
    GLuint again = G::CreateShader(GL_VERTEX_SHADER);
    CHECK(again >= 1 && again <= 3);
    G::DeleteShader(again);

    // Geometry shaders: created, but the compile fails with a log that says why.
    GLuint gs = G::CreateShader(GL_GEOMETRY_SHADER);
    CHECK_ERR(GL_NO_ERROR);
    const char *gsrc = "#version 330 core\nlayout(points) in; layout(points, max_vertices = 1) out; void main() { EmitVertex(); }\n";
    G::ShaderSource(gs, 1, &gsrc, nullptr);
    G::CompileShader(gs);
    G::GetShaderiv(gs, GL_COMPILE_STATUS, &v);
    CHECK_EQ(v, GL_FALSE);
    char glog[512];
    G::GetShaderInfoLog(gs, sizeof glog, nullptr, glog);
    CHECK(strstr(glog, "geometry shaders are not supported") != nullptr);
    printf("  geometry log: %s", glog);
    G::DeleteShader(gs);
    // #version 430 (the game's SSBO path): rejected like Apple's GL 4.1 does.
    GLuint s430 = G::CreateShader(GL_VERTEX_SHADER);
    const char *src430 = "#version 430 core\nlayout(std430, binding = 3) buffer B { vec4 v[]; };\nvoid main() { gl_Position = v[0]; }\n";
    G::ShaderSource(s430, 1, &src430, nullptr);
    G::CompileShader(s430);
    G::GetShaderiv(s430, GL_COMPILE_STATUS, &v);
    CHECK_EQ(v, GL_FALSE);
    G::GetShaderInfoLog(s430, sizeof glog, nullptr, glog);
    CHECK(strstr(glog, "version '430' is not supported") != nullptr);
    printf("  #version 430 log: %s", glog);
    G::DeleteShader(s430);
    G::CreateShader(0x91B9); // GL_COMPUTE_SHADER (GL 4.3)
    CHECK_ERR(GL_INVALID_ENUM);
    CHECK_ERR(GL_NO_ERROR);
}

static void testLinkLog() {
    GLuint vs = shader(GL_VERTEX_SHADER, kVsA), fs = shader(GL_FRAGMENT_SHADER, kFsMissing);
    GLuint p = program(vs, fs, false);
    std::string log = programLog(p);
    printf("  missing-varying link log:\n%s", log.c_str());
    // Mac Essentials ShaderRepair.cs line 22: one match per input the vertex stage does not write.
    std::regex re("Input of fragment shader '(\\w+)' not written by vertex shader");
    std::vector<std::string> names;
    for (auto it = std::sregex_iterator(log.begin(), log.end(), re); it != std::sregex_iterator(); ++it) names.push_back((*it)[1]);
    CHECK_EQ(names.size(), 2);
    CHECK(names.size() == 2 && ((names[0] == "normal" && names[1] == "uvExtra") || (names[0] == "uvExtra" && names[1] == "normal")));
    // ShaderRepair's fix: give the input a value in the fragment stage... it patches and relinks the same program.
    G::DetachShader(p, fs);
    G::DeleteShader(fs);
    GLuint fs2 = shader(GL_FRAGMENT_SHADER, kFsA);
    G::AttachShader(p, fs2);
    G::LinkProgram(p);
    GLint ok = 0;
    G::GetProgramiv(p, GL_LINK_STATUS, &ok);
    CHECK_EQ(ok, GL_TRUE);
    G::DeleteProgram(p);
    G::DeleteShader(vs);
    G::DeleteShader(fs2);
    CHECK_ERR(GL_NO_ERROR);
}

static void testUniformsA() {
    GLuint vs = shader(GL_VERTEX_SHADER, kVsA), fs = shader(GL_FRAGMENT_SHADER, kFsA);
    GLuint p = program(vs, fs);
    Program *P = g.programs.get(p);
    m4i::Exec *e = m4::execForTesting(P);
    CHECK(e != nullptr);
    if (!e) return;

    // Hand-computed std140 layout of the vertex block (declaration order).
    struct { const char *name; int off; } vsLayout[] = {
        {"uF", 0}, {"uV2", 8}, {"uV3", 16}, {"uV4", 32}, {"uI", 48}, {"uI3", 64}, {"uM4", 80}, {"uM43", 144},
        {"uFA", 208}, {"uV3A", 272}, {"uV4A", 320}, {"uV2A", 352}, {"uM4A", 384}, {"uB", 512}, {"uInit", 520},
    };
    const int kVsSize = 528;
    CHECK_EQ(e->block[0].size(), kVsSize);
    CHECK_EQ(e->block[1].size(), 32); // fColor at 0, uF at 16
    for (auto &l : vsLayout) {
        GLint loc = G::GetUniformLocation(p, l.name);
        CHECK(loc >= 0);
        if (loc < 0) continue;
        CHECK_EQ(e->locs[(size_t)loc].off[0], l.off);
    }
    GLint locF = G::GetUniformLocation(p, "uF"), locFColor = G::GetUniformLocation(p, "fColor");
    CHECK_EQ(e->locs[(size_t)locF].off[1], 16);
    CHECK_EQ(e->locs[(size_t)locFColor].off[1], 0);
    CHECK_EQ(e->locs[(size_t)locFColor].off[0], -1);
    // Initialiser and defaults.
    CHECK(rdf(e->block[0].data(), 520) == 0.25f);
    CHECK(rdf(e->block[0].data(), 0) == 0.0f);

    // Lookups: arrays by "name", "name[0]", "name[3]"; out of range, inactive, unknown, block members: -1.
    GLint fa = G::GetUniformLocation(p, "uFA");
    CHECK(fa >= 0);
    CHECK_EQ(G::GetUniformLocation(p, "uFA[0]"), fa);
    CHECK_EQ(G::GetUniformLocation(p, "uFA[3]"), fa + 3);
    CHECK_EQ(G::GetUniformLocation(p, "uFA[4]"), -1);
    CHECK_EQ(G::GetUniformLocation(p, "uInactive"), -1);
    CHECK_EQ(G::GetUniformLocation(p, "noSuchUniform"), -1);
    CHECK_EQ(G::GetUniformLocation(p, "gl_ModelViewMatrix"), -1);
    CHECK_EQ(G::GetUniformLocation(p, "uF[0]"), -1);
    CHECK_ERR(GL_NO_ERROR);

    GLint v = 0;
    G::GetProgramiv(p, GL_ACTIVE_UNIFORMS, &v);
    CHECK_EQ(v, 20);
    G::GetProgramiv(p, GL_ACTIVE_ATTRIBUTES, &v);
    CHECK_EQ(v, 0);
    G::GetProgramiv(p, GL_ACTIVE_UNIFORM_BLOCKS, &v);
    CHECK_EQ(v, 0);
    G::GetProgramiv(p, GL_ACTIVE_UNIFORM_MAX_LENGTH, &v);
    CHECK_EQ(v, (GLint)strlen("OITaccumulation") + 1);
    G::GetProgramiv(p, GL_VALIDATE_STATUS, &v);
    CHECK_EQ(v, GL_FALSE);
    G::GetProgramiv(p, GL_DELETE_STATUS, &v);
    CHECK_EQ(v, GL_FALSE);
    G::GetProgramiv(p, 0x1234, &v);
    CHECK_ERR(GL_INVALID_ENUM);

    // No program: every glUniform* is GL_INVALID_OPERATION, even for -1.
    G::UseProgram(0);
    G::Uniform1f(-1, 1.0f);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::Uniform1f(locF, 1.0f);
    CHECK_ERR(GL_INVALID_OPERATION);

    G::UseProgram(p);
    const uint8_t *vb = e->block[0].data(), *fb = e->block[1].data();
    G::Uniform1f(locF, 1.5f);
    CHECK(rdf(vb, 0) == 1.5f && rdf(fb, 16) == 1.5f);
    G::Uniform2f(G::GetUniformLocation(p, "uV2"), 2, 3);
    CHECK(rdf(vb, 8) == 2 && rdf(vb, 12) == 3);
    G::Uniform3f(G::GetUniformLocation(p, "uV3"), 4, 5, 6);
    CHECK(rdf(vb, 16) == 4 && rdf(vb, 20) == 5 && rdf(vb, 24) == 6);
    G::Uniform4f(G::GetUniformLocation(p, "uV4"), 7, 8, 9, 10);
    CHECK(rdf(vb, 32) == 7 && rdf(vb, 44) == 10);
    G::Uniform1i(G::GetUniformLocation(p, "uI"), -42);
    CHECK_EQ(rdi(vb, 48), -42);
    G::Uniform3i(G::GetUniformLocation(p, "uI3"), 1, 2, 3);
    CHECK(rdi(vb, 64) == 1 && rdi(vb, 68) == 2 && rdi(vb, 72) == 3);
    float m[16];
    for (int i = 0; i < 16; i++) m[i] = (float)(i + 1);
    G::UniformMatrix4fv(G::GetUniformLocation(p, "uM4"), 1, GL_FALSE, m);
    CHECK(memcmp(vb + 80, m, 64) == 0);
    G::UniformMatrix4fv(G::GetUniformLocation(p, "uM4"), 1, GL_TRUE, m); // transposed: column c = row c of m
    CHECK(rdf(vb, 80 + 4) == m[4] && rdf(vb, 80 + 16) == m[1] && rdf(vb, 80 + 60) == m[15]);
    float m43[12];
    for (int i = 0; i < 12; i++) m43[i] = (float)(100 + i);
    G::UniformMatrix4x3fv(G::GetUniformLocation(p, "uM43"), 1, GL_FALSE, m43);
    bool ok43 = true;
    for (int c = 0; c < 4; c++)
        for (int r = 0; r < 3; r++) ok43 = ok43 && rdf(vb, 144 + c * 16 + r * 4) == m43[c * 3 + r];
    CHECK(ok43);
    // Arrays: std140 stride 16 for float[] and vec2[] / vec3[]; count clamps to the array; an element location.
    float fa6[6] = {11, 12, 13, 14, 15, 16};
    G::Uniform1fv(fa, 6, fa6);
    CHECK_ERR(GL_NO_ERROR);
    CHECK(rdf(vb, 208) == 11 && rdf(vb, 224) == 12 && rdf(vb, 240) == 13 && rdf(vb, 256) == 14);
    CHECK(rdf(vb, 272) == 0); // the clamp did not spill into uV3A
    G::Uniform1fv(fa + 2, 1, fa6 + 5);
    CHECK(rdf(vb, 240) == 16);
    float v3a[9] = {1, 2, 3, 4, 5, 6, 7, 8, 9};
    G::Uniform3fv(G::GetUniformLocation(p, "uV3A[1]"), 2, v3a);
    CHECK(rdf(vb, 288) == 1 && rdf(vb, 296) == 3 && rdf(vb, 304) == 4 && rdf(vb, 312) == 6 && rdf(vb, 272) == 0);
    float v4a[8] = {1, 2, 3, 4, 5, 6, 7, 8};
    G::Uniform4fv(G::GetUniformLocation(p, "uV4A"), 2, v4a);
    CHECK(memcmp(vb + 320, v4a, 32) == 0);
    float v2a[4] = {21, 22, 23, 24};
    G::Uniform2fv(G::GetUniformLocation(p, "uV2A"), 2, v2a);
    CHECK(rdf(vb, 352) == 21 && rdf(vb, 356) == 22 && rdf(vb, 368) == 23 && rdf(vb, 372) == 24);
    float m2[32];
    for (int i = 0; i < 32; i++) m2[i] = (float)(200 + i);
    G::UniformMatrix4fv(G::GetUniformLocation(p, "uM4A"), 2, GL_FALSE, m2);
    CHECK(memcmp(vb + 384, m2, 128) == 0);
    // bool takes i and f and stores GL's TRUE (1) for any non-zero value.
    G::Uniform1i(G::GetUniformLocation(p, "uB"), 5);
    CHECK_EQ(rdi(vb, 512), 1);
    G::Uniform1f(G::GetUniformLocation(p, "uB"), 0.0f);
    CHECK_EQ(rdi(vb, 512), 0);
    G::Uniform1f(G::GetUniformLocation(p, "uB"), 0.5f);
    CHECK_EQ(rdi(vb, 512), 1);
    CHECK_ERR(GL_NO_ERROR);

    // Type and size mismatches, bad locations, negative counts, count > 1 on a non-array.
    G::Uniform1i(locF, 1);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::Uniform2f(locF, 1, 2);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::Uniform1f(G::GetUniformLocation(p, "uI"), 1);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::Uniform1f(9999, 1);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::Uniform1f(-7, 1);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::Uniform1fv(locF, 2, fa6);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::Uniform1fv(fa, -1, fa6);
    CHECK_ERR(GL_INVALID_VALUE);
    G::UniformMatrix4fv(locF, 1, GL_FALSE, m);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::Uniform1f(-1, 3.0f); // -1: silently ignored
    CHECK_ERR(GL_NO_ERROR);
    CHECK(rdf(vb, 0) == 1.5f);

    // Samplers: glUniform1i records a texture unit (not stored in a block) and raises DIRTY_TEXTURES.
    const m4::Reflection *rf = m4::reflection(P);
    CHECK(rf && rf->samplerCount == 4);
    if (rf && rf->samplerCount == 4) {
        CHECK(rf->samplers[0].slot == 0 && rf->samplers[0].count == 1 && rf->samplers[0].target == GL_TEXTURE_2D && rf->samplers[0].how == m2::SampleAs::Color);
        CHECK(rf->samplers[1].how == m2::SampleAs::DepthCompare && rf->samplers[1].target == GL_TEXTURE_2D);
        CHECK(rf->samplers[2].target == GL_TEXTURE_2D_ARRAY && rf->samplers[2].slot == 2);
        CHECK(rf->samplers[3].count == 3 && rf->samplers[3].slot == 3 && rf->samplers[3].stages == 2);
        CHECK_EQ(rf->samplers[0].units[0], 0);
        g.dirty = 0;
        GLint oit = G::GetUniformLocation(p, "OITaccumulation");
        G::Uniform1i(oit, 7); // the engine's hand-set unit for the OIT array
        CHECK_EQ(rf->samplers[2].units[0], 7);
        CHECK(g.dirty & DIRTY_TEXTURES);
        g.dirty = 0;
        G::Uniform1i(oit, 7);
        CHECK(!(g.dirty & DIRTY_TEXTURES)); // unchanged value: nothing to re-bind
        G::Uniform1i(G::GetUniformLocation(p, "texArr[2]"), 5);
        CHECK(rf->samplers[3].units[0] == 0 && rf->samplers[3].units[2] == 5);
        G::Uniform1i(G::GetUniformLocation(p, "tex0"), kMaxTextureUnits);
        CHECK_ERR(GL_INVALID_VALUE);
        G::Uniform1f(G::GetUniformLocation(p, "tex0"), 1.0f);
        CHECK_ERR(GL_INVALID_OPERATION);
        CHECK(e->block[1].size() == 32);
        CHECK(!rf->flatMayDiffer && !rf->writesFragDepth && !rf->usesDiscard && rf->fragmentOutputMask == 1);
    }

    // Relink resets the values (initialisers come back), and the program stays current.
    uint32_t lv = P->linkVersion;
    G::LinkProgram(p);
    CHECK_EQ(P->linkVersion, lv + 1);
    m4i::Exec *e2 = m4::execForTesting(P);
    CHECK(e2 && e2 != e);
    if (e2) {
        CHECK(rdf(e2->block[0].data(), 0) == 0.0f && rdf(e2->block[0].data(), 520) == 0.25f);
        CHECK_EQ(m4::reflection(P)->samplers[2].units[0], 0);
    }
    G::Uniform1f(locF, 9.0f);
    CHECK_ERR(GL_NO_ERROR);

    // Relinking the program in use and failing: LINK_STATUS false, but drawing and glUniform* keep using the old
    // executable (GL), lookups are errors.
    GLuint fsBad = shader(GL_FRAGMENT_SHADER, kFsMissing);
    G::DetachShader(p, fs);
    G::AttachShader(p, fsBad);
    G::LinkProgram(p);
    G::GetProgramiv(p, GL_LINK_STATUS, &v);
    CHECK_EQ(v, GL_FALSE);
    CHECK(m4::reflection(P) != nullptr);
    CHECK(m4::execForTesting(P) == e2);
    G::Uniform1f(locF, 10.0f);
    CHECK_ERR(GL_NO_ERROR);
    if (e2) CHECK(rdf(e2->block[0].data(), 0) == 10.0f);
    G::GetUniformLocation(p, "uF");
    CHECK_ERR(GL_INVALID_OPERATION);
    G::GetProgramiv(p, GL_ACTIVE_UNIFORMS, &v);
    CHECK_EQ(v, 0);
    G::DetachShader(p, fsBad);
    G::AttachShader(p, fs);
    G::LinkProgram(p);
    G::GetProgramiv(p, GL_LINK_STATUS, &v);
    CHECK_EQ(v, GL_TRUE);

    // Deferred deletes: an attached shader lives until detached; the current program until unbound.
    G::DeleteShader(fsBad); // not attached: gone now
    G::GetShaderiv(fsBad, GL_COMPILE_STATUS, &v);
    CHECK_ERR(GL_INVALID_VALUE);
    G::DeleteShader(vs);
    G::GetShaderiv(vs, GL_DELETE_STATUS, &v);
    CHECK_EQ(v, GL_TRUE);
    CHECK_ERR(GL_NO_ERROR);
    G::DeleteProgram(p);
    G::GetProgramiv(p, GL_DELETE_STATUS, &v);
    CHECK_EQ(v, GL_TRUE);
    CHECK_ERR(GL_NO_ERROR);
    G::Uniform1f(locF, 1.0f); // still current, still works
    CHECK_ERR(GL_NO_ERROR);
    G::UseProgram(0);         // now it dies, and its shaders with it (vs was flagged; fs was not)
    G::GetProgramiv(p, GL_DELETE_STATUS, &v);
    CHECK_ERR(GL_INVALID_VALUE);
    G::GetShaderiv(vs, GL_DELETE_STATUS, &v);
    CHECK_ERR(GL_INVALID_VALUE);
    G::GetShaderiv(fs, GL_DELETE_STATUS, &v);
    CHECK_ERR(GL_NO_ERROR);
    CHECK_EQ(v, GL_FALSE);
    G::DeleteShader(fs);
    CHECK_ERR(GL_NO_ERROR);
}

static void testBlocksAndAttribs() {
    const char *vsrc = R"(#version 330 core
layout(location = 2) in vec3 aPos;
in vec4 aColor;
in ivec2 aIds;
in mat4 aInstance;
uniform Animation { mat4 values[8]; };
uniform Other { vec4 x; } other;
flat out int vFlags;
out vec4 vColor;
void main() { gl_Position = aInstance * values[aIds.x] * vec4(aPos, 1.0) + other.x; vFlags = aIds.y; vColor = aColor; }
)";
    const char *fsrc = R"(#version 330 core
flat in int vFlags;
in vec4 vColor;
layout(location = 0) out vec4 o0;
layout(location = 2) out vec4 o2;
void main() { if (vFlags == 3) discard; o0 = vColor; o2 = vColor * 2.0; gl_FragDepth = 0.5; }
)";
    GLuint vs = shader(GL_VERTEX_SHADER, vsrc), fs = shader(GL_FRAGMENT_SHADER, fsrc);
    GLuint p = G::CreateProgram();
    G::AttachShader(p, vs);
    G::AttachShader(p, fs);
    G::BindAttribLocation(p, 7, "aColor");
    G::BindAttribLocation(p, 3, "aIds");
    G::BindAttribLocation(p, 16, "aIds");
    CHECK_ERR(GL_INVALID_VALUE);
    G::BindAttribLocation(p, 1, "gl_Vertex");
    CHECK_ERR(GL_INVALID_OPERATION);
    G::BindAttribLocation(p, 8, "aInstance");
    G::LinkProgram(p);
    GLint v = 0;
    G::GetProgramiv(p, GL_LINK_STATUS, &v);
    CHECK_EQ(v, GL_TRUE);
    Program *P = g.programs.get(p);
    const m4::Reflection *rf = m4::reflection(P);
    CHECK(rf != nullptr);
    if (!rf) return;
    CHECK_EQ(rf->attribCount, 4);
    uint32_t expectMask = (1u << 2) | (1u << 7) | (1u << 3) | (0xFu << 8);
    CHECK_EQ(rf->attribMask, expectMask);
    for (int i = 0; i < rf->attribCount; i++) {
        const m4::AttribInfo &a = rf->attribs[i];
        if (a.location == 3) CHECK(a.base == m4::AttribInfo::Int && a.rows == 2 && a.columns == 1);
        if (a.location == 8) CHECK(a.base == m4::AttribInfo::Float && a.rows == 4 && a.columns == 4);
        if (a.location == 2) CHECK(a.rows == 3);
    }
    G::GetProgramiv(p, GL_ACTIVE_ATTRIBUTES, &v);
    CHECK_EQ(v, 4);
    G::GetProgramiv(p, GL_ACTIVE_ATTRIBUTE_MAX_LENGTH, &v);
    CHECK_EQ(v, (GLint)strlen("aInstance") + 1);
    CHECK(rf->flatMayDiffer && rf->usesDiscard && rf->writesFragDepth);
    CHECK_EQ(rf->fragmentOutputMask, 0x5);
    // Uniform blocks: index by name, Metal slots 17 + k, binding points.
    GLuint anim = G::GetUniformBlockIndex(p, "Animation"), oth = G::GetUniformBlockIndex(p, "Other");
    CHECK(anim != GL_INVALID_INDEX && oth != GL_INVALID_INDEX && anim != oth);
    CHECK_EQ(G::GetUniformBlockIndex(p, "Nope"), GL_INVALID_INDEX);
    CHECK_EQ(rf->blockCount, 2);
    G::GetProgramiv(p, GL_ACTIVE_UNIFORM_BLOCKS, &v);
    CHECK_EQ(v, 2);
    if (rf->blockCount == 2) {
        CHECK_EQ(rf->blocks[anim].slot, kSlotUniformBlockBase + (int)anim);
        CHECK_EQ(rf->blocks[anim].size, 8 * 64);
        CHECK_EQ(rf->blocks[oth].size, 16);
        CHECK_EQ(*rf->blocks[anim].binding, 0);
        G::UniformBlockBinding(p, anim, 0);
        G::UniformBlockBinding(p, oth, 5);
        CHECK_EQ(*rf->blocks[oth].binding, 5);
        G::UniformBlockBinding(p, 9, 0);
        CHECK_ERR(GL_INVALID_VALUE);
        G::UniformBlockBinding(p, anim, kMaxUniformBufferBindings);
        CHECK_ERR(GL_INVALID_VALUE);
        G::UseProgram(p);
        g.dirty = 0;
        G::UniformBlockBinding(p, anim, 3);
        CHECK(g.dirty & DIRTY_UNIFORM_BUFFERS);
        CHECK_EQ(*rf->blocks[anim].binding, 3);
        G::LinkProgram(p); // bindings go back to their initial values
        CHECK_EQ(*m4::reflection(P)->blocks[anim].binding, 0);
        G::UseProgram(0);
    }
    CHECK_EQ(G::GetUniformLocation(p, "values"), -1); // block members have no location
    CHECK_ERR(GL_NO_ERROR);
    G::DeleteProgram(p);
    G::DeleteShader(vs);
    G::DeleteShader(fs);
    CHECK_ERR(GL_NO_ERROR);
}

// ---- Metal: render with the functions and bindUniforms, read back ------------------------------------------------
struct Target {
    id<MTLTexture> color;
    int w, h;
};
static Target makeTarget(int w, int h, MTLPixelFormat f) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:(NSUInteger)w height:(NSUInteger)h mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    return Target{[dev.device newTextureWithDescriptor:d], w, h};
}

static id<MTLRenderPipelineState> pipelineFor(m4::Functions f, MTLPixelFormat format, MTLVertexDescriptor *vd = nil) {
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = f.vertex;
    d.fragmentFunction = f.fragment;
    d.colorAttachments[0].pixelFormat = format;
    d.vertexDescriptor = vd;
    NSError *err = nil;
    id<MTLRenderPipelineState> ps = [dev.device newRenderPipelineStateWithDescriptor:d error:&err];
    if (!ps) fprintf(stderr, "pipeline: %s\n", err.localizedDescription.UTF8String);
    return ps;
}

static void draw(Target &t, id<MTLRenderPipelineState> ps, Program *P, void (^extra)(id<MTLRenderCommandEncoder>), int vertexCount = 3) {
    id<MTLCommandQueue> q = dev.queue;
    id<MTLCommandBuffer> cb = [q commandBuffer];
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = t.color;
    rp.colorAttachments[0].loadAction = MTLLoadActionClear;
    rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
    [enc setRenderPipelineState:ps];
    [enc setFrontFacingWinding:kFrontFacingWinding];
    m4::bindUniforms(P, enc, true);
    if (extra) extra(enc);
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:(NSUInteger)vertexCount];
    [enc endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    CHECK(cb.status == MTLCommandBufferStatusCompleted);
}

static void testRenderUniforms() {
    @autoreleasepool {
        GLuint vs = shader(GL_VERTEX_SHADER, kVsA), fs = shader(GL_FRAGMENT_SHADER, kFsA);
        GLuint p = program(vs, fs);
        Program *P = g.programs.get(p);
        G::UseProgram(p);
        float ident[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
        G::UniformMatrix4fv(G::GetUniformLocation(p, "uM4"), 1, GL_FALSE, ident);
        G::Uniform4f(G::GetUniformLocation(p, "fColor"), 0.2f, 0.4f, 0.6f, 1.0f);
        G::Uniform1f(G::GetUniformLocation(p, "uF"), 0.5f);
        m4::Functions f = m4::functions(P, vertexLayoutId(g.vertexArrayPtr), m3::passLayout(), false);
        CHECK(f.vertex && f.fragment && f.variantId == 0);
        if (!f.vertex) return;
        Target t = makeTarget(16, 16, MTLPixelFormatRGBA8Unorm);
        id<MTLRenderPipelineState> ps = pipelineFor(f, MTLPixelFormatRGBA8Unorm);
        CHECK(ps != nil);
        if (!ps) return;
        draw(t, ps, P, nil);
        uint8_t px[16 * 16 * 4];
        [t.color getBytes:px bytesPerRow:16 * 4 fromRegion:MTLRegionMake2D(0, 0, 16, 16) mipmapLevel:0];
        // fColor * uF = (0.1, 0.2, 0.3, 0.5); the sampled textures are unbound and read zero.
        printf("  uniform render pixel: %d %d %d %d\n", px[0], px[1], px[2], px[3]);
        CHECK(std::abs(px[0] - 26) <= 1 && std::abs(px[1] - 51) <= 1 && std::abs(px[2] - 77) <= 1 && std::abs(px[3] - 128) <= 1);
        CHECK(memcmp(px, px + (16 * 16 - 1) * 4, 4) == 0);

        // bindUniforms binds only what changed since the last bind on the encoder.
        uint64_t binds = m4i::gBindCount, skipped = m4i::gBindSkipped;
        id<MTLCommandBuffer> cb = [dev.queue commandBuffer];
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture = t.color;
        rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
        rp.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
        [enc setRenderPipelineState:ps];
        m4::bindUniforms(P, enc, false); // new encoder: both stages
        CHECK_EQ(m4i::gBindCount - binds, 2);
        m4::bindUniforms(P, enc, false); // nothing changed
        CHECK_EQ(m4i::gBindCount - binds, 2);
        CHECK_EQ(m4i::gBindSkipped - skipped, 2);
        G::Uniform4f(G::GetUniformLocation(p, "fColor"), 0.2f, 0.4f, 0.6f, 1.0f); // same value: still nothing
        m4::bindUniforms(P, enc, false);
        CHECK_EQ(m4i::gBindCount - binds, 2);
        G::Uniform4f(G::GetUniformLocation(p, "fColor"), 0.3f, 0.4f, 0.6f, 1.0f); // fragment only
        m4::bindUniforms(P, enc, false);
        CHECK_EQ(m4i::gBindCount - binds, 3);
        m4::bindUniforms(P, enc, true); // forced
        CHECK_EQ(m4i::gBindCount - binds, 5);
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        G::UseProgram(0);
        G::DeleteProgram(p);
        G::DeleteShader(vs);
        G::DeleteShader(fs);

        // > 4 KB fragment block: through the scratch path (M1's ring, or a one-off buffer while M1 is missing).
        GLuint vq = shader(GL_VERTEX_SHADER, kVsQuad), fb = shader(GL_FRAGMENT_SHADER, kFsBig);
        GLuint pb = program(vq, fb);
        Program *PB = g.programs.get(pb);
        G::UseProgram(pb);
        CHECK(m4::execForTesting(PB)->block[1].size() > 4096);
        std::vector<float> big(300 * 4, 0.0f);
        big[299 * 4 + 0] = 1.0f;
        big[299 * 4 + 2] = 0.5f;
        big[299 * 4 + 3] = 1.0f;
        G::Uniform4fv(G::GetUniformLocation(pb, "big"), 300, big.data());
        G::Uniform1i(G::GetUniformLocation(pb, "pick"), 299);
        m4::Functions fb2 = m4::functions(PB, vertexLayoutId(g.vertexArrayPtr), m3::passLayout(), false);
        id<MTLRenderPipelineState> psb = fb2.vertex ? pipelineFor(fb2, MTLPixelFormatRGBA8Unorm) : nil;
        CHECK(psb != nil);
        if (psb) {
            draw(t, psb, PB, nil);
            [t.color getBytes:px bytesPerRow:16 * 4 fromRegion:MTLRegionMake2D(0, 0, 16, 16) mipmapLevel:0];
            printf("  big-block render pixel: %d %d %d %d\n", px[0], px[1], px[2], px[3]);
            CHECK(px[0] == 255 && px[1] == 0 && std::abs(px[2] - 128) <= 1 && px[3] == 255);
        }
        G::UseProgram(0);
        G::DeleteProgram(pb);
        G::DeleteShader(vq);
        G::DeleteShader(fb);
    }
}

static void testDepthAndFragCoord() {
    @autoreleasepool {
        GLuint vs = shader(GL_VERTEX_SHADER, kVsDepth), fs = shader(GL_FRAGMENT_SHADER, kFsDepth);
        GLuint p = program(vs, fs);
        Program *P = g.programs.get(p);
        G::UseProgram(p);
        G::Uniform1f(G::GetUniformLocation(p, "uZ"), 0.5f);
        G::Uniform1f(G::GetUniformLocation(p, "uBias"), 0.25f);
        m4::Functions f = m4::functions(P, vertexLayoutId(g.vertexArrayPtr), m3::passLayout(), false);
        Target t = makeTarget(8, 8, MTLPixelFormatRGBA32Float);
        id<MTLRenderPipelineState> ps = f.vertex ? pipelineFor(f, MTLPixelFormatRGBA32Float) : nil;
        CHECK(ps != nil);
        if (!ps) return;
        draw(t, ps, P, nil);
        float px[8 * 8 * 4];
        [t.color getBytes:px bytesPerRow:8 * 16 fromRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0];
        // GL: z_ndc = 0.5 / 1.25 = 0.4, window depth (0.4 + 1) / 2 = 0.7. Memory row 0 is GL's bottom row:
        // gl_FragCoord.y = 0.5 there, 7.5 in the last row.
        printf("  depth-bias pixel: z %.6f  fragcoord (%.2f, %.2f) / last row y %.2f\n", px[0], px[2], px[1], px[(7 * 8) * 4 + 1]);
        CHECK(std::fabs(px[0] - 0.7f) < 1e-5f);
        CHECK(px[1] == 0.5f && px[2] == 0.5f);
        CHECK(px[(7 * 8) * 4 + 1] == 7.5f);
        CHECK(px[(0 * 8 + 7) * 4 + 2] == 7.5f);
        G::UseProgram(0);
        G::DeleteProgram(p);
        G::DeleteShader(vs);
        G::DeleteShader(fs);
    }
}

static void testVariants() {
    @autoreleasepool {
        GLuint vs = shader(GL_VERTEX_SHADER, kVsFeed), fs = shader(GL_FRAGMENT_SHADER, kFsFeed);
        GLuint p = program(vs, fs);
        Program *P = g.programs.get(p);
        G::UseProgram(p);
        GLuint vao[2], buf[2];
        G::GenVertexArrays(2, vao);
        G::GenBuffers(2, buf);
        // VAO 0: GL_INT data (not normalised) for the float input at location 0. VAO 1: float data.
        G::BindVertexArray(vao[0]);
        G::BindBuffer(GL_ARRAY_BUFFER, buf[0]);
        G::VertexAttribPointer(0, 1, GL_INT, GL_FALSE, 4, nullptr);
        G::EnableVertexAttribArray(0);
        G::BindBuffer(GL_ARRAY_BUFFER, buf[1]);
        G::VertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 8, nullptr);
        G::EnableVertexAttribArray(1);
        uint32_t layoutInt = vertexLayoutId(g.vertexArrayPtr);
        G::BindVertexArray(vao[1]);
        G::BindBuffer(GL_ARRAY_BUFFER, buf[0]);
        G::VertexAttribPointer(0, 1, GL_FLOAT, GL_FALSE, 4, nullptr);
        G::EnableVertexAttribArray(0);
        G::BindBuffer(GL_ARRAY_BUFFER, buf[1]);
        G::VertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 8, nullptr);
        G::EnableVertexAttribArray(1);
        uint32_t layoutFloat = vertexLayoutId(g.vertexArrayPtr);
        // Normalised 32-bit and 16-bit integers are converted by Metal: no variant.
        G::VertexAttribPointer(0, 1, GL_SHORT, GL_FALSE, 4, nullptr);
        uint32_t layoutShort = vertexLayoutId(g.vertexArrayPtr);
        G::BindVertexArray(0);
        CHECK_ERR(GL_NO_ERROR);
        CHECK(layoutInt != layoutFloat);

        m4::Functions fInt = m4::functions(P, layoutInt, m3::passLayout(), false);
        m4::Functions fFloat = m4::functions(P, layoutFloat, m3::passLayout(), false);
        m4::Functions fShort = m4::functions(P, layoutShort, m3::passLayout(), false);
        m4::Functions fInt2 = m4::functions(P, layoutInt, m3::passLayout(), false);
        CHECK(fInt.vertex && fFloat.vertex);
        CHECK_EQ(fFloat.variantId, 0);
        CHECK_EQ(fShort.variantId, 0);
        CHECK_EQ(fInt.variantId, 1);
        CHECK_EQ(fInt2.variantId, 1);
        CHECK(fInt.vertex != fFloat.vertex && fInt.fragment == fFloat.fragment && fInt2.vertex == fInt.vertex);
        CHECK(fInt.vertex.vertexAttributes[0].attributeType == MTLDataTypeInt);
        CHECK(fFloat.vertex.vertexAttributes[0].attributeType == MTLDataTypeFloat);

        // Draw with the integer feed: the shader sees 128.0.
        if (fInt.vertex) {
            MTLVertexDescriptor *vd = [MTLVertexDescriptor vertexDescriptor];
            vd.attributes[0].format = MTLVertexFormatInt;
            vd.attributes[0].bufferIndex = 0;
            vd.attributes[1].format = MTLVertexFormatFloat2;
            vd.attributes[1].bufferIndex = 1;
            vd.layouts[0].stride = 4;
            vd.layouts[1].stride = 8;
            id<MTLRenderPipelineState> ps = pipelineFor(fInt, MTLPixelFormatRGBA8Unorm, vd);
            CHECK(ps != nil);
            if (ps) {
                int32_t values[3] = {128, 128, 128};
                float pos[6] = {-1, -1, 3, -1, -1, 3};
                id<MTLBuffer> b0 = [dev.device newBufferWithBytes:values length:sizeof values options:MTLResourceStorageModeShared];
                id<MTLBuffer> b1 = [dev.device newBufferWithBytes:pos length:sizeof pos options:MTLResourceStorageModeShared];
                Target t = makeTarget(4, 4, MTLPixelFormatRGBA8Unorm);
                draw(t, ps, P, ^(id<MTLRenderCommandEncoder> enc) {
                    [enc setVertexBuffer:b0 offset:0 atIndex:0];
                    [enc setVertexBuffer:b1 offset:0 atIndex:1];
                });
                uint8_t px[4];
                [t.color getBytes:px bytesPerRow:16 fromRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0];
                printf("  integer-feed pixel: %d (expected 128)\n", px[0]);
                CHECK(px[0] == 128);
            }
        }
        // A relink drops the variants (new linkVersion; ids restart).
        G::LinkProgram(p);
        m4::Functions fAfter = m4::functions(P, layoutInt, m3::passLayout(), false);
        CHECK_EQ(fAfter.variantId, 1);
        G::DeleteVertexArrays(2, vao);
        G::DeleteBuffers(2, buf);
        G::UseProgram(0);
        G::DeleteProgram(p);
        G::DeleteShader(vs);
        G::DeleteShader(fs);
        CHECK_ERR(GL_NO_ERROR);
    }
}

#define CHECKM(c, ...)                                                                                               \
    do {                                                                                                             \
        gChecks++;                                                                                                   \
        if (!(c)) { gFail++; fprintf(stderr, "FAIL %s:%d: %s: ", __FILE__, __LINE__, #c); fprintf(stderr, __VA_ARGS__); fprintf(stderr, "\n"); } \
    } while (0)
// the point variant (VSM_LINK_POINTS). For GL_POINTS draws M4 links a variant whose vertex function always
// writes [[point_size]] from the point state at kSlotBackendPrivate (glPointSize, or gl_PointSize when program point
// size is on; rounded and clamped to 1..64 as Apple's GL), and whose fragment function, when it reads gl_PointCoord,
// applies GL's origin.
static int litPixels(Target &t, uint8_t *firstLit = nullptr, int *minX = nullptr, int *minY = nullptr) {
    std::vector<uint8_t> px((size_t)t.w * t.h * 4);
    [t.color getBytes:px.data() bytesPerRow:(NSUInteger)t.w * 4 fromRegion:MTLRegionMake2D(0, 0, (NSUInteger)t.w, (NSUInteger)t.h) mipmapLevel:0];
    int n = 0, mx = t.w, my = t.h;
    for (int y = 0; y < t.h; y++)
        for (int x = 0; x < t.w; x++)
            if (px[((size_t)y * t.w + x) * 4 + 3]) {
                if (!n && firstLit) memcpy(firstLit, &px[((size_t)y * t.w + x) * 4], 4);
                n++;
                if (x < mx) mx = x;
                if (y < my) my = y;
            }
    if (minX) *minX = mx;
    if (minY) *minY = my;
    return n;
}

static void drawPoint(Target &t, id<MTLRenderPipelineState> ps, Program *P, const float state[4]) {
    id<MTLCommandBuffer> cb = [dev.queue commandBuffer];
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = t.color;
    rp.colorAttachments[0].loadAction = MTLLoadActionClear;
    rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
    [enc setRenderPipelineState:ps];
    m4::bindUniforms(P, enc, true);
    [enc setVertexBytes:state length:16 atIndex:kSlotBackendPrivate];
    [enc setFragmentBytes:state length:16 atIndex:kSlotBackendPrivate];
    [enc drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:1];
    [enc endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    CHECK(cb.status == MTLCommandBufferStatusCompleted);
}

static void testPointVariant() {
    @autoreleasepool {
        // centre of a 16x16 target: pixel boundary 8,8 (GL picks pixels 5..7 / 5..8 for odd / even sizes there)
        const char *vsW = "#version 330 core\nuniform float ps;\nvoid main() { gl_Position = vec4(0.0, 0.0, 0.0, 1.0); gl_PointSize = ps; }\n";
        const char *vsN = "#version 330 core\nvoid main() { gl_Position = vec4(0.0, 0.0, 0.0, 1.0); }\n";
        const char *fsW = "#version 330 core\nout vec4 o;\nvoid main() { o = vec4(1.0); }\n";
        const char *fsC = "#version 330 core\nout vec4 o;\nvoid main() { o = vec4(gl_PointCoord, 0.0, 1.0); }\n";
        GLuint vw = shader(GL_VERTEX_SHADER, vsW), vn = shader(GL_VERTEX_SHADER, vsN), fw = shader(GL_FRAGMENT_SHADER, fsW), fc = shader(GL_FRAGMENT_SHADER, fsC);
        GLuint pW = program(vw, fw), pC = program(vn, fc);
        Program *PW = g.programs.get(pW), *PC = g.programs.get(pC);
        const uint32_t lid = vertexLayoutId(g.vertexArrayPtr);
        m4::Functions b = m4::functions(PW, lid, m3::passLayout(), false);
        m4::Functions pt = m4::functions(PW, lid, m3::passLayout(), false, true);
        m4::Functions pt2 = m4::functions(PW, lid, m3::passLayout(), false, true);
        m4::Functions b2 = m4::functions(PW, lid, m3::passLayout(), false);
        CHECK(b.vertex && pt.vertex && b.variantId == 0 && pt.variantId == 1 && pt2.variantId == 1 && b2.variantId == 0);
        CHECKM(pt.vertex != b.vertex && pt.fragment == b.fragment, "no gl_PointCoord: the base fragment function is shared");
        m4::Functions cb = m4::functions(PC, lid, m3::passLayout(), false), cp = m4::functions(PC, lid, m3::passLayout(), false, true);
        CHECKM(cb.fragment && cp.fragment && cp.fragment != cb.fragment, "gl_PointCoord: the point variant has its own fragment function");
        CHECK(m4::reflection(PC) && m4::reflection(PC)->usesPointCoord && !m4::reflection(PW)->usesPointCoord);
        if (!pt.vertex || !cp.vertex) return;
        Target t = makeTarget(16, 16, MTLPixelFormatRGBA8Unorm);
        id<MTLRenderPipelineState> psW = pipelineFor(pt, MTLPixelFormatRGBA8Unorm), psC = pipelineFor(cp, MTLPixelFormatRGBA8Unorm);
        CHECK(psW && psC);
        if (!psW || !psC) return;
        G::UseProgram(pW);
        const GLint loc = G::GetUniformLocation(pW, "ps");
        // {glPointSize or 1, program point size, origin upper-left}: expected side of the square (Apple's GL, probe
        // measured): round to nearest, halves up, clamp 1..64.
        struct { float state[4]; float shaderSize; int side; } cases[] = {
            {{3.3f, 0, 1, 0}, 9, 3},  {{2.5f, 0, 1, 0}, 9, 3},  {{1.49f, 0, 1, 0}, 9, 1}, {{0.25f, 0, 1, 0}, 9, 1},
            {{4, 1, 1, 0}, 5.5f, 6},  {{4, 1, 1, 0}, -3, 1},    {{4, 1, 1, 0}, 3.5f, 4}, {{2, 0, 1, 0}, 7, 2},
        };
        for (auto &c : cases) {
            G::Uniform1f(loc, c.shaderSize);
            drawPoint(t, psW, PW, c.state);
            const int n = litPixels(t);
            CHECKM(n == c.side * c.side, "point size %g/%g (program %g): %d pixels lit, expected %d", c.state[0], c.shaderSize, c.state[1], n, c.side * c.side);
        }
        // A shader that does not write gl_PointSize: x decides (M6 passes 1 when program point size is on).
        {
            const float st[4] = {4, 1, 1, 0};
            drawPoint(t, psC, PC, st);
            uint8_t first[4];
            int x0 = 0, y0 = 0;
            const int n = litPixels(t, first, &x0, &y0);
            CHECKM(n == 16, "glPointSize 4 with gl_PointCoord: %d lit", n);
            // first lit pixel = lowest row = GL's bottom-left pixel of the point: s = 1/8, t (upper-left origin) = 7/8
            CHECKM(first[0] == 32 && first[1] == 223, "UPPER_LEFT bottom-left texel %d,%d (Apple: 32,223 for 1/8, 7/8)", first[0], first[1]);
            const float ll[4] = {4, 1, 0, 0};
            drawPoint(t, psC, PC, ll);
            litPixels(t, first);
            CHECKM(first[0] == 32 && first[1] == 32, "LOWER_LEFT bottom-left texel %d,%d (expected 32,32)", first[0], first[1]);
        }
        G::UseProgram(0);
        G::DeleteProgram(pW);
        G::DeleteProgram(pC);
        G::DeleteShader(vw);
        G::DeleteShader(vn);
        G::DeleteShader(fw);
        G::DeleteShader(fc);
        CHECK_ERR(GL_NO_ERROR);
    }
}

static void testCache() {
    // The same sources compiled and linked again: served from memory; after the objects are gone, from disk.
    const m4i::CacheStats before = m4i::cstats;
    GLuint vs = shader(GL_VERTEX_SHADER, kVsA), fs = shader(GL_FRAGMENT_SHADER, kFsA);
    GLuint p = program(vs, fs);
    G::DeleteProgram(p);
    G::DeleteShader(vs);
    G::DeleteShader(fs);
    m4i::resetCaches();
    const m4i::CacheStats mid = m4i::cstats;
    vs = shader(GL_VERTEX_SHADER, kVsA);
    fs = shader(GL_FRAGMENT_SHADER, kFsA);
    p = program(vs, fs);
    const m4i::CacheStats after = m4i::cstats;
    printf("  cache: dir %s\n", m4i::cacheDirectory().c_str());
    if (!m4i::cacheDirectory().empty()) {
        CHECK_EQ(after.compiles - mid.compiles, 0);
        CHECK_EQ(after.compileCacheHits - mid.compileCacheHits, 2);
        CHECK_EQ(after.links - mid.links, 0);
        CHECK_EQ(after.linkDiskHits - mid.linkDiskHits, 1);
    }
    (void)before;
    // A disk-cached program has no translator shaders until something needs them: a variant link compiles them.
    Program *P = g.programs.get(p);
    m4i::Exec *e = m4::execForTesting(P);
    // Only when the disk cache is on (it may have no folder).
    if (!m4i::cacheDirectory().empty()) CHECK(e && e->vs && e->vs->sh == nullptr);
    else CHECK(e && e->vs);
    GLint loc = G::GetUniformLocation(p, "uFA[3]");
    CHECK(loc >= 0);
    // A different #define is a different program (settings change): a miss.
    std::string vs2src = std::string(kVsA);
    vs2src.insert(vs2src.find('\n') + 1, "#define SSAOLEVEL 2\n");
    GLuint vs2 = shader(GL_VERTEX_SHADER, vs2src);
    GLuint p2 = program(vs2, fs);
    CHECK_EQ(m4i::cstats.links - after.links, 1);
    G::DeleteProgram(p);
    G::DeleteProgram(p2);
    G::DeleteShader(vs);
    G::DeleteShader(vs2);
    G::DeleteShader(fs);
    CHECK_ERR(GL_NO_ERROR);
}

// ---- measurements --------------------------------------------------------------------------------------------------
static void bench() {
    @autoreleasepool {
        GLuint vs = shader(GL_VERTEX_SHADER, kVsA), fs = shader(GL_FRAGMENT_SHADER, kFsA);
        GLuint p = program(vs, fs);
        Program *P = g.programs.get(p);
        G::UseProgram(p);
        // Through the exported entry points, as the game reaches them (OpenTK calli on vsm_get_proc_address).
        auto u1f = (void (*)(GLint, GLfloat))vsm_get_proc_address("glUniform1f");
        auto u1i = (void (*)(GLint, GLint))vsm_get_proc_address("glUniform1i");
        auto u3f = (void (*)(GLint, GLfloat, GLfloat, GLfloat))vsm_get_proc_address("glUniform3f");
        auto u4f = (void (*)(GLint, GLfloat, GLfloat, GLfloat, GLfloat))vsm_get_proc_address("glUniform4f");
        auto um4 = (void (*)(GLint, GLsizei, GLboolean, const GLfloat *))vsm_get_proc_address("glUniformMatrix4fv");
        auto u3fv = (void (*)(GLint, GLsizei, const GLfloat *))vsm_get_proc_address("glUniform3fv");
        GLint lF = G::GetUniformLocation(p, "uF"), lI = G::GetUniformLocation(p, "uI"), lV3 = G::GetUniformLocation(p, "uV3"),
              lV4 = G::GetUniformLocation(p, "fColor"), lM = G::GetUniformLocation(p, "uM4"), lS = G::GetUniformLocation(p, "tex0");
        const int N = 4000000;
        float m[16] = {};
        double t;
        auto report = [](const char *what, double ns, int n) { printf("  bench %-34s %6.2f ns/call\n", what, ns / n); };
        t = nowNs(); for (int i = 0; i < N; i++) u1f(lF, (float)(i & 7)); report("glUniform1f (value changes)", nowNs() - t, N);
        t = nowNs(); for (int i = 0; i < N; i++) u1f(lF, 1.0f); report("glUniform1f (same value)", nowNs() - t, N);
        t = nowNs(); for (int i = 0; i < N; i++) u1i(lI, i & 7); report("glUniform1i (int)", nowNs() - t, N);
        t = nowNs(); for (int i = 0; i < N; i++) u1i(lS, i & 7); report("glUniform1i (sampler unit)", nowNs() - t, N);
        t = nowNs(); for (int i = 0; i < N; i++) u3f(lV3, (float)i, 1, 2); report("glUniform3f", nowNs() - t, N);
        t = nowNs(); for (int i = 0; i < N; i++) u4f(lV4, (float)i, 1, 2, 3); report("glUniform4f", nowNs() - t, N);
        t = nowNs(); for (int i = 0; i < N; i++) { m[0] = (float)i; um4(lM, 1, GL_FALSE, m); } report("glUniformMatrix4fv", nowNs() - t, N);
        t = nowNs(); for (int i = 0; i < N; i++) { m[0] = (float)i; u3fv(lV3, 1, m); } report("glUniform3fv (count 1)", nowNs() - t, N);
        t = nowNs(); for (int i = 0; i < N; i++) u1f(-1, 1.0f); report("glUniform1f (location -1)", nowNs() - t, N);
        // A frame's mix from the recording: 866 1f, 567 1i, 240 Matrix4fv, 143 4f, 106 3f, 41 3fv ...
        const int F = 2000;
        t = nowNs();
        for (int f = 0; f < F; f++) {
            for (int i = 0; i < 866; i++) u1f(lF, (float)(i & 3));
            for (int i = 0; i < 567; i++) u1i(i & 1 ? lI : lS, i & 3);
            for (int i = 0; i < 240; i++) { m[5] = (float)(i & 3); um4(lM, 1, GL_FALSE, m); }
            for (int i = 0; i < 143; i++) u4f(lV4, (float)(i & 3), 0, 0, 1);
            for (int i = 0; i < 147; i++) u3f(lV3, (float)(i & 3), 0, 0);
        }
        double frameUs = (nowNs() - t) / F / 1000.0;
        printf("  bench one frame's uniform calls (1,963 calls)      %6.2f us/frame\n", frameUs);

        // bindUniforms: per draw with one stage changed, through set*Bytes. And raw Metal for the alternatives.
        m4::Functions fn = m4::functions(P, vertexLayoutId(g.vertexArrayPtr), m3::passLayout(), false);
        {
            const uint32_t lid = vertexLayoutId(g.vertexArrayPtr);
            const PassLayout &pl = m3::passLayout();
            uintptr_t sink = 0;
            const int M = 4000000;
            t = nowNs();
            for (int i = 0; i < M; i++) sink += (uintptr_t)(__bridge void *)m4::functions(P, lid, pl, false).vertex;
            report("m4::functions (same layout)", nowNs() - t, M);
            t = nowNs();
            for (int i = 0; i < M; i++) sink += (uintptr_t)m4::reflection(P);
            report("m4::reflection", nowNs() - t, M);
            if (sink == 1) printf("\n");
        }
        Target tg = makeTarget(8, 8, MTLPixelFormatRGBA8Unorm);
        id<MTLRenderPipelineState> ps = pipelineFor(fn, MTLPixelFormatRGBA8Unorm);
        if (!ps) return;
        const int D = 20000;
        auto encodeRun = [&](const char *what, void (^body)(id<MTLRenderCommandEncoder>, int)) {
          for (int pass = 0; pass < 2; pass++) { // the first pass warms Metal's internal buffers up; report the second
            id<MTLCommandBuffer> cb = [dev.queue commandBuffer];
            MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
            rp.colorAttachments[0].texture = tg.color;
            rp.colorAttachments[0].loadAction = MTLLoadActionClear;
            rp.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
            [enc setRenderPipelineState:ps];
            m4::bindUniforms(P, enc, true);
            double t0 = nowNs();
            for (int i = 0; i < D; i++) {
                body(enc, i);
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            }
            double ns = nowNs() - t0;
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            if (pass == 1) printf("  bench %-48s %7.1f ns/draw (incl. draw call)\n", what, ns / D);
          }
        };
        encodeRun("draw only", ^(id<MTLRenderCommandEncoder>, int) {});
        encodeRun("bindUniforms, nothing changed", ^(id<MTLRenderCommandEncoder> enc, int) { m4::bindUniforms(P, enc, false); });
        encodeRun("glUniform4f + bindUniforms (32 B fragment)", ^(id<MTLRenderCommandEncoder> enc, int i) {
            G::Uniform4f(lV4, (float)i, 0, 0, 1);
            m4::bindUniforms(P, enc, false);
        });
        encodeRun("glUniform1f + bindUniforms (528 B + 32 B)", ^(id<MTLRenderCommandEncoder> enc, int i) {
            G::Uniform1f(lF, (float)i);
            m4::bindUniforms(P, enc, false);
        });
        static uint8_t blob[8192];
        if (getenv("VSM_M4_BENCH_DIAG")) {
            m4i::Exec *ex = m4::execForTesting(P);
            encodeRun("diag: raw setFragmentBytes from the block", ^(id<MTLRenderCommandEncoder> enc, int i) {
                [enc setFragmentBytes:ex->block[1].data() length:32 atIndex:kSlotDefaultUniforms];
            });
            encodeRun("diag: glUniform4f only", ^(id<MTLRenderCommandEncoder> enc, int i) { G::Uniform4f(lV4, (float)i, 0, 0, 1); });
            encodeRun("diag: bindUniforms forced", ^(id<MTLRenderCommandEncoder> enc, int i) { m4::bindUniforms(P, enc, true); });
            encodeRun("diag: changed flag + bindUniforms", ^(id<MTLRenderCommandEncoder> enc, int i) { ex->changed[1] = true; m4::bindUniforms(P, enc, false); });
            encodeRun("diag: write + changed flag + bindUniforms", ^(id<MTLRenderCommandEncoder> enc, int i) {
                float f = (float)i; memcpy(ex->block[1].data(), &f, 4); ex->changed[1] = true; m4::bindUniforms(P, enc, false); });
            encodeRun("diag: glUniform4f + bindUniforms again", ^(id<MTLRenderCommandEncoder> enc, int i) {
                G::Uniform4f(lV4, (float)i, 0, 0, 1);
                m4::bindUniforms(P, enc, false);
            });
            encodeRun("diag: glUniform4f(i&255) + bindUniforms", ^(id<MTLRenderCommandEncoder> enc, int i) {
                G::Uniform4f(lV4, (float)(i & 255), 0, 0, 1);
                m4::bindUniforms(P, enc, false);
            });
            encodeRun("diag: write block + raw setFragmentBytes", ^(id<MTLRenderCommandEncoder> enc, int i) {
                float f = (float)i; memcpy(ex->block[1].data(), &f, 4);
                [enc setFragmentBytes:ex->block[1].data() length:32 atIndex:kSlotDefaultUniforms];
            });
        }
        encodeRun("raw setFragmentBytes 32 B", ^(id<MTLRenderCommandEncoder> enc, int i) {
            static uint8_t b32[32];
            b32[0] = (uint8_t)i;
            [enc setFragmentBytes:b32 length:32 atIndex:kSlotDefaultUniforms];
        });
        encodeRun("raw setVertexBytes 528 B + setFragmentBytes 32 B", ^(id<MTLRenderCommandEncoder> enc, int i) {
            static uint8_t b[528];
            b[0] = (uint8_t)i;
            [enc setVertexBytes:b length:528 atIndex:kSlotDefaultUniforms];
            [enc setFragmentBytes:b length:32 atIndex:kSlotDefaultUniforms];
        });
        for (size_t size : {64, 512, 1024, 1536, 2048, 4096}) {
            char name[96];
            snprintf(name, sizeof name, "raw setVertexBytes %zu B", size);
            encodeRun(name, ^(id<MTLRenderCommandEncoder> enc, int i) {
                blob[0] = (uint8_t)i;
                [enc setVertexBytes:blob length:size atIndex:kSlotDefaultUniforms];
            });
            // What the scratch path costs: memcpy into a shared ring + setVertexBufferOffset (same buffer).
            id<MTLBuffer> ring = [dev.device newBufferWithLength:(NSUInteger)(D + 1) * ((size + 255) & ~(size_t)255) options:MTLResourceStorageModeShared];
            uint8_t *cpu = (uint8_t *)ring.contents;
            snprintf(name, sizeof name, "raw ring memcpy + setVertexBufferOffset %zu B", size);
            const size_t stride = (size + 255) & ~(size_t)255;
            encodeRun(name, ^(id<MTLRenderCommandEncoder> enc, int i) {
                blob[0] = (uint8_t)i;
                memcpy(cpu + (size_t)i * stride, blob, size);
                if (i == 0) [enc setVertexBuffer:ring offset:0 atIndex:kSlotDefaultUniforms];
                else [enc setVertexBufferOffset:(NSUInteger)i * stride atIndex:kSlotDefaultUniforms];
            });
        }
        // A 2.3 KB vertex block (the largest in the corpus's user programs): set*Bytes against the scratch path.
        {
            std::string vsrc = "#version 330 core\nuniform vec4 rows[144];\nuniform mat4 mvp;\nvoid main() {\n"
                               "    vec2 p = vec2((gl_VertexID & 1) * 4 - 1, (gl_VertexID & 2) * 2 - 1);\n"
                               "    gl_Position = mvp * vec4(p, 0.0, 1.0) + rows[gl_VertexID] * 0.0;\n}\n";
            GLuint v2 = shader(GL_VERTEX_SHADER, vsrc), f2 = shader(GL_FRAGMENT_SHADER, kFsDepth);
            GLuint p2 = program(v2, f2);
            Program *P2 = g.programs.get(p2);
            G::UseProgram(p2);
            GLint lmvp = G::GetUniformLocation(p2, "mvp");
            m4::Functions f2n = m4::functions(P2, vertexLayoutId(g.vertexArrayPtr), m3::passLayout(), false);
            id<MTLRenderPipelineState> ps2 = f2n.vertex ? pipelineFor(f2n, MTLPixelFormatRGBA8Unorm) : nil;
            if (ps2) {
                ps = ps2;
                P = P2;
                const size_t keep = m4i::gBytesLimit;
                char name[96];
                for (size_t limit : {(size_t)4096, (size_t)1024}) {
                    m4i::gBytesLimit = limit;
                    snprintf(name, sizeof name, "glUniformMatrix4fv + bind, %zu B block, %s", m4::execForTesting(P2)->block[0].size(),
                             limit >= m4::execForTesting(P2)->block[0].size() ? "set*Bytes" : "scratch");
                    encodeRun(name, ^(id<MTLRenderCommandEncoder> enc, int i) {
                        float mm[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
                        mm[12] = (float)(i & 1) * 0.0f + (float)i * 1e-9f;
                        G::UniformMatrix4fv(lmvp, 1, GL_FALSE, mm);
                        m4::bindUniforms(P2, enc, false);
                    });
                }
                m4i::gBytesLimit = keep;
            }
            G::UseProgram(0);
            G::DeleteProgram(p2);
            G::DeleteShader(v2);
            G::DeleteShader(f2);
        }
        G::UseProgram(0);
        G::DeleteProgram(p);
        G::DeleteShader(vs);
        G::DeleteShader(fs);
    }
}

// ---- any-mod pass: the other setters, glProgramUniform*, glGetUniform*, introspection ----
// Expected values follow Apple's GL on this Mac.
static const char *kVsAny = R"(#version 330 core
layout(location = 0) in vec3 pos;
layout(location = 2) in ivec2 ids;
uniform ivec2 uI2;
uniform uvec3 uU3;
uniform uint uU;
uniform mat2 uM2;
uniform mat2x3 uM23;
uniform float arr[3];
uniform bool uB;
layout(std140) uniform Blk { vec4 a; float b; vec3 c[2]; };
flat out ivec2 vids;
out vec4 v;
void main() {
    vids = ids + uI2;
    v = vec4(vec3(uU3) + vec3(float(uU)), 1.0) + vec4(uM2 * vec2(1.0), 0.0, 0.0) + vec4(uM23 * vec2(1.0), 0.0) + vec4(arr[2]) + a + vec4(b)
      + vec4(c[1], 0.0) + (uB ? vec4(1.0) : vec4(0.0));
    gl_Position = vec4(pos, 1.0);
}
)";
static const char *kFsAny = R"(#version 330 core
flat in ivec2 vids;
in vec4 v;
uniform sampler2D s0;
out vec4 colorA;
out vec4 colorB;
void main() { colorA = v + texture(s0, vec2(0.5)) * 0.0 + vec4(vids, 0.0, 0.0) * 0.0; colorB = v * 2.0; }
)";

static void testAnyModUniforms() {
    GLuint vs = shader(GL_VERTEX_SHADER, kVsAny), fs = shader(GL_FRAGMENT_SHADER, kFsAny);
    GLuint p = G::CreateProgram();
    G::AttachShader(p, vs);
    G::AttachShader(p, fs);
    G::BindFragDataLocation(p, 1, "colorA");
    G::BindFragDataLocation(p, 0, "colorB");
    CHECK_ERR(GL_NO_ERROR);
    G::BindFragDataLocation(p, 8, "colorA");
    CHECK_ERR(GL_INVALID_VALUE);
    G::BindFragDataLocation(p, 0, "gl_FragColor");
    CHECK_ERR(GL_INVALID_OPERATION);
    G::BindFragDataLocationIndexed(p, 0, 2, "colorA");
    CHECK_ERR(GL_INVALID_VALUE);
    // a query before the first link: not linked
    CHECK_EQ(G::GetFragDataLocation(p, "colorA"), -1);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::LinkProgram(p);
    GLint ok = 0;
    G::GetProgramiv(p, GL_LINK_STATUS, &ok);
    CHECK_EQ(ok, 1);
    if (!ok) { fprintf(stderr, "%s\n", programLog(p).c_str()); return; }
    CHECK_EQ(G::GetFragDataLocation(p, "colorA"), 1);
    CHECK_EQ(G::GetFragDataLocation(p, "colorB"), 0);
    CHECK_EQ(G::GetFragDataLocation(p, "nope"), -1);
    CHECK_EQ(G::GetFragDataIndex(p, "colorA"), 0);
    CHECK_EQ(G::GetAttribLocation(p, "pos"), 0);
    CHECK_EQ(G::GetAttribLocation(p, "ids"), 2);
    CHECK_EQ(G::GetAttribLocation(p, "gl_VertexID"), -1);
    CHECK_ERR(GL_NO_ERROR);

    // ---- setters through the generic writer, read back with glGetUniform* ----
    G::UseProgram(p);
    GLint lI2 = G::GetUniformLocation(p, "uI2"), lU3 = G::GetUniformLocation(p, "uU3"), lU = G::GetUniformLocation(p, "uU");
    GLint lM2 = G::GetUniformLocation(p, "uM2"), lM23 = G::GetUniformLocation(p, "uM23"), lArr = G::GetUniformLocation(p, "arr");
    GLint lArr2 = G::GetUniformLocation(p, "arr[2]"), lB = G::GetUniformLocation(p, "uB"), lS = G::GetUniformLocation(p, "s0");
    CHECK(lI2 >= 0 && lU3 >= 0 && lU >= 0 && lM2 >= 0 && lM23 >= 0 && lArr >= 0 && lArr2 >= 0 && lB >= 0 && lS >= 0);
    G::Uniform2i(lI2, -3, 7);
    G::Uniform3ui(lU3, 1, 2, 4000000000u);
    G::Uniform1ui(lU, 9);
    const float m2[4] = {1, 2, 3, 4};
    G::UniformMatrix2fv(lM2, 1, GL_TRUE, m2); // transposed: stored column-major {1,3,2,4}
    const float m23[6] = {1, 2, 3, 4, 5, 6};
    G::UniformMatrix2x3fv(lM23, 1, GL_FALSE, m23);
    const float arrv[2] = {0.5f, 0.75f};
    G::Uniform1fv(lArr2 - 1, 2, arrv); // arr[1], arr[2]
    G::Uniform1i(lB, 5);
    CHECK_ERR(GL_NO_ERROR);
    GLint iv[8] = {};
    GLuint uv[8] = {};
    GLfloat fv[8] = {};
    G::GetUniformiv(p, lI2, iv);
    CHECK(iv[0] == -3 && iv[1] == 7);
    G::GetUniformuiv(p, lU3, uv);
    CHECK(uv[0] == 1 && uv[1] == 2 && uv[2] == 4000000000u);
    G::GetUniformiv(p, lU3, iv);
    CHECK_EQ(iv[2], -294967296); // the bits, as Apple
    G::GetUniformfv(p, lU3, fv);
    CHECK(fv[2] == 4000000000.0f);
    G::GetUniformfv(p, lM2, fv);
    CHECK(fv[0] == 1 && fv[1] == 3 && fv[2] == 2 && fv[3] == 4);
    G::GetUniformfv(p, lM23, fv);
    CHECK(fv[0] == 1 && fv[2] == 3 && fv[3] == 4 && fv[5] == 6);
    G::GetUniformfv(p, lArr2, fv);
    CHECK(fv[0] == 0.75f);
    G::GetUniformfv(p, lArr, fv);
    CHECK(fv[0] == 0.0f);
    G::GetUniformiv(p, lB, iv);
    CHECK_EQ(iv[0], 1); // bool reads 1
    G::GetUniformfv(p, lB, fv);
    CHECK(fv[0] == 1.0f);
    G::Uniform1i(lS, 3);
    G::GetUniformiv(p, lS, iv);
    CHECK_EQ(iv[0], 3);
    G::GetUniformfv(p, lS, fv);
    CHECK(fv[0] == 3.0f);
    CHECK_ERR(GL_NO_ERROR);
    // type rules
    G::Uniform1i(lU, 1);
    CHECK_ERR(GL_INVALID_OPERATION); // int setter on a uint
    G::Uniform1ui(lB, 1);
    CHECK_ERR(GL_NO_ERROR); // any scalar setter on a bool
    G::Uniform3i(lI2, 1, 2, 3);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::Uniform2iv(lI2, 2, iv);
    CHECK_ERR(GL_INVALID_OPERATION); // count > 1 on a non-array
    G::Uniform2iv(lI2, -1, iv);
    CHECK_ERR(GL_INVALID_VALUE);
    G::UniformMatrix3fv(lM2, 1, GL_FALSE, m23);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::Uniform4ui(-1, 1, 2, 3, 4);
    CHECK_ERR(GL_NO_ERROR); // -1 ignored
    G::Uniform4ui(9999, 1, 2, 3, 4);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::Uniform1i(lS, 99);
    CHECK_ERR(GL_INVALID_VALUE); // not a texture unit
    G::GetUniformfv(p, -1, fv);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::GetUniformfv(p, 9999, fv);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::GetUniformfv(vs, lI2, fv);
    CHECK_ERR(GL_INVALID_OPERATION); // a shader name
    G::GetUniformfv(7777, lI2, fv);
    CHECK_ERR(GL_INVALID_VALUE);

    // ---- glProgramUniform* without the program current ----
    G::UseProgram(0);
    G::ProgramUniform2i(p, lI2, 11, 12);
    G::ProgramUniform1f(p, lArr, 2.5f);
    const float m2b[4] = {5, 6, 7, 8};
    G::ProgramUniformMatrix2fv(p, lM2, 1, GL_FALSE, m2b);
    G::ProgramUniform1ui(p, lU, 77);
    G::ProgramUniform1i(p, lS, 2);
    CHECK_ERR(GL_NO_ERROR);
    G::GetUniformiv(p, lI2, iv);
    CHECK(iv[0] == 11 && iv[1] == 12);
    G::GetUniformfv(p, lArr, fv);
    CHECK(fv[0] == 2.5f);
    G::GetUniformfv(p, lM2, fv);
    CHECK(fv[0] == 5 && fv[3] == 8);
    G::GetUniformuiv(p, lU, uv);
    CHECK_EQ(uv[0], 77);
    G::GetUniformiv(p, lS, iv);
    CHECK_EQ(iv[0], 2);
    G::Uniform1f(lArr, 1.0f);
    CHECK_ERR(GL_INVALID_OPERATION); // no current program
    G::ProgramUniform1f(7777, lArr, 1.0f);
    CHECK_ERR(GL_INVALID_VALUE);
    G::ProgramUniform1i(p, lU, 1);
    CHECK_ERR(GL_INVALID_OPERATION);
    // the values reached the uniform storage the draws use
    m4i::Exec *e = m4::execForTesting(g.programs.get(p));
    CHECK(e && e->changed[0]);

    // ---- introspection ----
    GLint n = 0;
    G::GetProgramiv(p, GL_ACTIVE_UNIFORMS, &n);
    CHECK_EQ(n, 11); // uI2 uU3 uU uM2 uM23 arr uB a b c s0
    bool sawArr = false, sawBlkC = false, sawS = false;
    for (GLint i = 0; i < n; i++) {
        char name[64];
        GLsizei len = 0;
        GLint size = 0;
        GLenum type = 0;
        G::GetActiveUniform(p, (GLuint)i, sizeof name, &len, &size, &type, name);
        CHECK_EQ((GLsizei)strlen(name), len);
        if (!strcmp(name, "arr[0]")) { sawArr = true; CHECK(size == 3 && type == GL_FLOAT); }
        if (!strcmp(name, "c[0]")) { sawBlkC = true; CHECK(size == 2 && type == GL_FLOAT_VEC3); }
        if (!strcmp(name, "s0")) { sawS = true; CHECK(size == 1 && type == GL_SAMPLER_2D); }
        char n2[64];
        G::GetActiveUniformName(p, (GLuint)i, sizeof n2, nullptr, n2);
        CHECK(!strcmp(name, n2));
    }
    CHECK(sawArr && sawBlkC && sawS);
    {
        char small[4];
        GLsizei len = 0;
        G::GetActiveUniform(p, 0, sizeof small, &len, nullptr, nullptr, small);
        CHECK(len <= 3 && small[len] == 0); // truncated to bufSize - 1
    }
    G::GetActiveUniform(p, (GLuint)n, 8, nullptr, nullptr, nullptr, nullptr);
    CHECK_ERR(GL_INVALID_VALUE);
    const char *names[5] = {"arr", "arr[1]", "c", "nope", "uM23"};
    GLuint idx[5];
    G::GetUniformIndices(p, 5, names, idx);
    CHECK(idx[0] != GL_INVALID_INDEX && idx[1] == GL_INVALID_INDEX && idx[2] != GL_INVALID_INDEX && idx[3] == GL_INVALID_INDEX && idx[4] != GL_INVALID_INDEX);
    GLint offs[3], strides[3], mstrides[3], blocks[3];
    const GLuint q[3] = {idx[0], idx[2], idx[4]};
    G::GetActiveUniformsiv(p, 3, q, GL_UNIFORM_OFFSET, offs);
    G::GetActiveUniformsiv(p, 3, q, GL_UNIFORM_ARRAY_STRIDE, strides);
    G::GetActiveUniformsiv(p, 3, q, GL_UNIFORM_MATRIX_STRIDE, mstrides);
    G::GetActiveUniformsiv(p, 3, q, GL_UNIFORM_BLOCK_INDEX, blocks);
    CHECK_ERR(GL_NO_ERROR);
    CHECK(offs[0] == -1 && strides[0] == -1 && blocks[0] == -1); // loose uniforms: -1, as Apple
    CHECK(offs[1] == 32 && strides[1] == 16 && mstrides[1] == 0 && blocks[1] == 0); // c in Blk (std140)
    CHECK(mstrides[2] == -1);
    G::GetActiveUniformsiv(p, 1, q, 0x1234, offs);
    CHECK_ERR(GL_INVALID_ENUM);
    GLint nb = 0;
    G::GetProgramiv(p, GL_ACTIVE_UNIFORM_BLOCKS, &nb);
    CHECK_EQ(nb, 1);
    GLint bsize = 0, bcount = 0, bidx[8] = {}, bvs = 0, bfs = 0, blen = 0;
    G::GetActiveUniformBlockiv(p, 0, GL_UNIFORM_BLOCK_DATA_SIZE, &bsize);
    G::GetActiveUniformBlockiv(p, 0, GL_UNIFORM_BLOCK_ACTIVE_UNIFORMS, &bcount);
    G::GetActiveUniformBlockiv(p, 0, GL_UNIFORM_BLOCK_ACTIVE_UNIFORM_INDICES, bidx);
    G::GetActiveUniformBlockiv(p, 0, GL_UNIFORM_BLOCK_REFERENCED_BY_VERTEX_SHADER, &bvs);
    G::GetActiveUniformBlockiv(p, 0, GL_UNIFORM_BLOCK_REFERENCED_BY_FRAGMENT_SHADER, &bfs);
    G::GetActiveUniformBlockiv(p, 0, GL_UNIFORM_BLOCK_NAME_LENGTH, &blen);
    CHECK_ERR(GL_NO_ERROR);
    CHECK_EQ(bsize, 64);
    CHECK_EQ(bcount, 3);
    CHECK(bvs == 1 && bfs == 0 && blen == 4);
    char bname[16];
    G::GetActiveUniformBlockName(p, 0, sizeof bname, nullptr, bname);
    CHECK(!strcmp(bname, "Blk"));
    G::GetActiveUniformBlockiv(p, 1, GL_UNIFORM_BLOCK_DATA_SIZE, &bsize);
    CHECK_ERR(GL_INVALID_VALUE);
    GLint na = 0;
    G::GetProgramiv(p, GL_ACTIVE_ATTRIBUTES, &na);
    CHECK_EQ(na, 2);
    bool sawIds = false;
    for (GLint i = 0; i < na; i++) {
        char name[32];
        GLint size = 0;
        GLenum type = 0;
        G::GetActiveAttrib(p, (GLuint)i, sizeof name, nullptr, &size, &type, name);
        if (!strcmp(name, "ids")) { sawIds = true; CHECK(type == GL_INT_VEC2 && size == 1); }
    }
    CHECK(sawIds);
    G::GetActiveAttrib(p, 5, 8, nullptr, nullptr, nullptr, nullptr);
    CHECK_ERR(GL_INVALID_VALUE);
    GLuint att[4] = {};
    GLsizei natt = 0;
    G::GetAttachedShaders(p, 4, &natt, att);
    CHECK(natt == 2 && ((att[0] == vs && att[1] == fs) || (att[0] == fs && att[1] == vs)));
    G::GetAttachedShaders(p, 1, &natt, att);
    CHECK_EQ(natt, 1);
    char src[32];
    GLsizei slen = 0;
    G::GetShaderSource(vs, sizeof src, &slen, src);
    CHECK(slen == 31 && !strncmp(src, "#version 330 core", 17));
    G::GetShaderSource(p, sizeof src, &slen, src);
    CHECK_ERR(GL_INVALID_OPERATION);

    // ---- validation, binaries, parameters ----
    G::ValidateProgram(p);
    GLint vstat = -1;
    G::GetProgramiv(p, GL_VALIDATE_STATUS, &vstat);
    CHECK_EQ(vstat, 1);
    G::ProgramUniform1i(p, lS, 0); // s0 (sampler2D) and ... a second sampler type on unit 0 would fail; one sampler here
    G::GetProgramiv(p, GL_PROGRAM_BINARY_LENGTH, &vstat);
    CHECK_EQ(vstat, 0);
    GLsizei blenOut = 7;
    GLenum fmt = 0;
    char bin[16];
    G::GetProgramBinary(p, sizeof bin, &blenOut, &fmt, bin);
    CHECK_ERR(GL_INVALID_OPERATION);
    CHECK_EQ(blenOut, 0);
    G::ProgramBinary(p, 0, bin, 4);
    CHECK_ERR(GL_INVALID_ENUM);
    G::ProgramParameteri(p, GL_PROGRAM_SEPARABLE, GL_TRUE);
    G::ProgramParameteri(p, GL_PROGRAM_BINARY_RETRIEVABLE_HINT, GL_TRUE);
    CHECK_ERR(GL_NO_ERROR);
    G::GetProgramiv(p, GL_PROGRAM_SEPARABLE, &vstat);
    CHECK_EQ(vstat, 1);
    G::ProgramParameteri(p, 0x1234, GL_TRUE);
    CHECK_ERR(GL_INVALID_ENUM);
    G::ProgramParameteri(p, GL_PROGRAM_SEPARABLE, 3);
    CHECK_ERR(GL_INVALID_VALUE);
    // a relink keeps the bound output locations
    G::LinkProgram(p);
    CHECK_EQ(G::GetFragDataLocation(p, "colorA"), 1);
    G::DeleteProgram(p);
    G::DeleteShader(vs);
    G::DeleteShader(fs);
    CHECK_ERR(GL_NO_ERROR);
}

int main() {
    @autoreleasepool {
        std::string cacheDir;
        if (!getenv("VSMETAL_SHADER_CACHE")) {
            std::string tmpl = std::string(getenv("TMPDIR") ? getenv("TMPDIR") : "/tmp/") + "/vsmetal-m4-XXXXXX";
            const char *d = mkdtemp(tmpl.data());
            if (!d) { // no temporary folder: no disk cache
                setenv("VSMETAL_SHADER_CACHE", "off", 1);
            } else {
                cacheDir = d;
                setenv("VSMETAL_SHADER_CACHE", d, 1);
            }
        }
        if (vsm_offscreen_attach(64, 64, 24, 8) != 0) {
            fprintf(stderr, "vsm_offscreen_attach failed\n");
            return 1;
        }
        G::GetError();
        printf("test_m4: device %s\n", dev.device.name.UTF8String);
        testNamesAndCompile();
        testLinkLog();
        testUniformsA();
        testBlocksAndAttribs();
        testRenderUniforms();
        testDepthAndFragCoord();
        testVariants();
        testPointVariant();
        testCache();
        testAnyModUniforms();
        if (!getenv("VSM_M4_NO_BENCH")) bench();
        const m4i::CacheStats &c = m4i::cstats;
        printf("  translator: %llu compiles (%.1f ms), %llu lazy, %llu links (%.1f ms); cache hits: %llu compile, %llu link (memory), %llu link (disk); "
               "%llu Metal libraries (%.1f ms), %llu library hits; disk %.1f ms\n",
               (unsigned long long)c.compiles, c.compileMs, (unsigned long long)c.lazyCompiles, (unsigned long long)c.links, c.linkMs,
               (unsigned long long)c.compileCacheHits, (unsigned long long)c.linkMemoryHits, (unsigned long long)c.linkDiskHits,
               (unsigned long long)c.metalLibraries, c.metalMs, (unsigned long long)c.metalLibraryHits, c.diskMs);
        CHECK_ERR(GL_NO_ERROR);
        vsm_context_shutdown();
        if (!cacheDir.empty()) {
            std::string cmd = "rm -rf '" + cacheDir + "'";
            (void)system(cmd.c_str());
        }
        printf("test_m4: %d checks, %d failures\n", gChecks, gFail);
        return gFail ? 1 : 0;
    }
}
