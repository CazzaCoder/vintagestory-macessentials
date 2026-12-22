// M6 unit tests: the five draw entry points on a real Metal device, offscreen, with the real M1-M5 and M7 modules.
// Images are read back with glReadPixels (M7) from framebuffer 0 (64x64, GL row order: row 0 is the bottom row).
//
// Run with MTL_DEBUG_LAYER=1 (and MTL_SHADER_VALIDATION=1): no validation message may appear.
// VSM_M6_NO_BENCH=1 skips the timings.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "m6_draws/m6_internal.h"
#include "vsm/modules.h"
#include "vsm_entrypoints.h"
#include "vsmetal.h"

using namespace vsm;
namespace G = vsm::gl;

static int gFail = 0, gChecks = 0;
#define CHECK(c, ...)                                                                                                \
    do {                                                                                                             \
        gChecks++;                                                                                                   \
        if (!(c)) {                                                                                                  \
            gFail++;                                                                                                 \
            fprintf(stderr, "FAIL %s:%d: %s: ", __FILE__, __LINE__, #c);                                             \
            fprintf(stderr, "" __VA_ARGS__);                                                                         \
            fprintf(stderr, "\n");                                                                                   \
        }                                                                                                            \
    } while (0)
#define CHECK_ERR(e)                                                                                                 \
    do {                                                                                                             \
        GLenum err_ = G::GetError();                                                                                 \
        CHECK(err_ == (GLenum)(e), "GL error 0x%x, expected 0x%x", err_, (unsigned)(e));                             \
    } while (0)

static double nowNs() {
    using namespace std::chrono;
    return (double)duration_cast<nanoseconds>(steady_clock::now().time_since_epoch()).count();
}

constexpr int W = 64, H = 64;

// ---- GL helpers --------------------------------------------------------------------------------------------------
static GLuint shader(GLenum type, const std::string &src) {
    GLuint s = G::CreateShader(type);
    const GLchar *p = src.c_str();
    GLint len = (GLint)src.size();
    G::ShaderSource(s, 1, &p, &len);
    G::CompileShader(s);
    GLint ok = 0;
    G::GetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        char log[4096];
        G::GetShaderInfoLog(s, sizeof log, nullptr, log);
        fprintf(stderr, "compile failed:\n%s\n%s\n", src.c_str(), log);
        gFail++;
    }
    return s;
}
static GLuint program(const std::string &vs, const std::string &fs) {
    GLuint v = shader(GL_VERTEX_SHADER, vs), f = shader(GL_FRAGMENT_SHADER, fs);
    GLuint p = G::CreateProgram();
    G::AttachShader(p, v);
    G::AttachShader(p, f);
    G::LinkProgram(p);
    GLint ok = 0;
    G::GetProgramiv(p, GL_LINK_STATUS, &ok);
    if (!ok) {
        char log[4096];
        G::GetProgramInfoLog(p, sizeof log, nullptr, log);
        fprintf(stderr, "link failed:\n%s\n", log);
        gFail++;
    }
    G::DeleteShader(v);
    G::DeleteShader(f);
    return p;
}
static GLuint buffer(GLenum target, const void *data, size_t size, GLenum usage = GL_STATIC_DRAW) {
    GLuint b;
    G::GenBuffers(1, &b);
    G::BindBuffer(target, b);
    G::BufferData(target, (GLsizeiptr)size, data, usage);
    return b;
}
static GLuint vao() {
    GLuint v;
    G::GenVertexArrays(1, &v);
    G::BindVertexArray(v);
    return v;
}
static void attrib(GLuint loc, GLuint buf, int size, GLenum type, int stride, size_t offset, bool normalized = false) {
    G::BindBuffer(GL_ARRAY_BUFFER, buf);
    G::VertexAttribPointer(loc, size, type, normalized ? GL_TRUE : GL_FALSE, stride, (const void *)offset);
    G::EnableVertexAttribArray(loc);
}

struct Px { int r, g, b, a; };
static std::vector<uint8_t> gImg;
static void clear(float r = 0, float g = 0, float b = 0, float a = 1) {
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    G::ClearColor(r, g, b, a);
    G::Clear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
}
static void read() {
    gImg.assign((size_t)W * H * 4, 0);
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    G::ReadPixels(0, 0, W, H, GL_RGBA, GL_UNSIGNED_BYTE, gImg.data());
}
static Px at(int x, int y) { // GL coordinates (y = 0 bottom)
    const uint8_t *p = &gImg[((size_t)y * W + x) * 4];
    return Px{p[0], p[1], p[2], p[3]};
}
static bool near(Px p, int r, int g, int b, int a = 255, int tol = 1) {
    return std::abs(p.r - r) <= tol && std::abs(p.g - g) <= tol && std::abs(p.b - b) <= tol && std::abs(p.a - a) <= tol;
}
#define CHECK_PX(x, y, R_, G_, B_, A_)                                                                              \
    do {                                                                                                             \
        Px p_ = at((x), (y));                                                                                        \
        CHECK(near(p_, (R_), (G_), (B_), (A_)), "pixel (%d,%d) = (%d,%d,%d,%d), expected (%d,%d,%d,%d)", (x), (y), p_.r, p_.g, p_.b, \
              p_.a, (R_), (G_), (B_), (A_));                                                                         \
    } while (0)
static int countPx(int r, int g, int b) {
    int n = 0;
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++)
            if (near(at(x, y), r, g, b, 255, 1)) n++;
    return n;
}

static const char *kVsPosColor =
    "#version 330 core\nlayout(location = 0) in vec2 pos;\nlayout(location = 1) in vec4 col;\nout vec4 c;\n"
    "void main() { c = col; gl_Position = vec4(pos, 0.0, 1.0); }\n";
static const char *kFsColor = "#version 330 core\nin vec4 c;\nout vec4 o;\nvoid main() { o = c; }\n";
static const char *kVsFlat =
    "#version 330 core\nlayout(location = 0) in vec2 pos;\nlayout(location = 1) in vec4 col;\nflat out vec4 c;\n"
    "void main() { c = col; gl_Position = vec4(pos, 0.0, 1.0); }\n";
static const char *kFsFlat = "#version 330 core\nflat in vec4 c;\nout vec4 o;\nvoid main() { o = c; }\n";

// ---- tests -------------------------------------------------------------------------------------------------------

static void testFullscreenTriangle() {
    GLuint p = program("#version 330 core\nvoid main() { vec2 q = vec2((gl_VertexID & 1) * 4 - 1, (gl_VertexID & 2) * 2 - 1); gl_Position = vec4(q, 0.0, 1.0); }\n",
                       "#version 330 core\nuniform vec4 u;\nout vec4 o;\nvoid main() { o = u; }\n");
    GLuint v = vao();
    clear();
    G::UseProgram(p);
    G::Uniform4f(G::GetUniformLocation(p, "u"), 0.2f, 0.4f, 0.6f, 1.0f);
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    CHECK_ERR(GL_NO_ERROR);
    read();
    CHECK_PX(0, 0, 51, 102, 153, 255);
    CHECK_PX(63, 63, 51, 102, 153, 255);
    CHECK(countPx(51, 102, 153) == W * H, "fullscreen triangle covers %d pixels", countPx(51, 102, 153));
    G::DeleteVertexArrays(1, &v);
    G::DeleteProgram(p);
}

// Left half red quad / right half green quad as indexed triangles, in several index encodings.
static void testIndexed() {
    GLuint p = program(kVsPosColor, kFsColor);
    // 8 vertices: quad A (x -1..0) red, quad B (x 0..1) green, preceded by 3 junk vertices for base-vertex tests.
    struct V { float x, y; uint8_t c[4]; };
    std::vector<V> vs = {{9, 9, {0, 0, 255, 255}}, {9, 9, {0, 0, 255, 255}}, {9, 9, {0, 0, 255, 255}},
                         {-1, -1, {255, 0, 0, 255}}, {0, -1, {255, 0, 0, 255}}, {0, 1, {255, 0, 0, 255}}, {-1, 1, {255, 0, 0, 255}},
                         {0, -1, {0, 255, 0, 255}}, {1, -1, {0, 255, 0, 255}}, {1, 1, {0, 255, 0, 255}}, {0, 1, {0, 255, 0, 255}}};
    GLuint vb = buffer(GL_ARRAY_BUFFER, vs.data(), vs.size() * sizeof(V));
    GLuint v = vao();
    attrib(0, vb, 2, GL_FLOAT, sizeof(V), 0);
    attrib(1, vb, 4, GL_UNSIGNED_BYTE, sizeof(V), 8, true);
    G::UseProgram(p);
    // indices relative to vertex 3 (for base vertex 3) and absolute
    const uint32_t rel[12] = {0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7};
    // 32-bit, offset 0, absolute indices
    {
        uint32_t abs32[12];
        for (int i = 0; i < 12; i++) abs32[i] = rel[i] + 3;
        GLuint ib = buffer(GL_ELEMENT_ARRAY_BUFFER, abs32, sizeof abs32);
        clear();
        G::DrawElements(GL_TRIANGLES, 12, GL_UNSIGNED_INT, nullptr);
        CHECK_ERR(GL_NO_ERROR);
        read();
        CHECK(countPx(255, 0, 0) == W * H / 2 && countPx(0, 255, 0) == W * H / 2, "32-bit: red %d green %d", countPx(255, 0, 0), countPx(0, 255, 0));
        // second quad only, by byte offset 24
        clear();
        G::DrawElements(GL_TRIANGLES, 6, GL_UNSIGNED_INT, (const void *)24);
        read();
        CHECK(countPx(255, 0, 0) == 0 && countPx(0, 255, 0) == W * H / 2, "32-bit offset 24: red %d green %d", countPx(255, 0, 0), countPx(0, 255, 0));
        G::DeleteBuffers(1, &ib);
    }
    // 16-bit, base vertex 3, byte offset 2 (vsimgui: UNSIGNED_SHORT, byte offset, base vertex). Offset 2 is not a
    // multiple of 4.
    {
        uint16_t r16[13] = {7};
        for (int i = 0; i < 12; i++) r16[i + 1] = (uint16_t)rel[i];
        GLuint ib = buffer(GL_ELEMENT_ARRAY_BUFFER, r16, sizeof r16);
        clear();
        G::DrawElementsBaseVertex(GL_TRIANGLES, 12, GL_UNSIGNED_SHORT, (const void *)2, 3);
        CHECK_ERR(GL_NO_ERROR);
        read();
        CHECK(countPx(255, 0, 0) == W * H / 2 && countPx(0, 255, 0) == W * H / 2, "16-bit base vertex: red %d green %d", countPx(255, 0, 0), countPx(0, 255, 0));
        // second quad: offset 2 + 12
        clear();
        G::DrawElementsBaseVertex(GL_TRIANGLES, 6, GL_UNSIGNED_SHORT, (const void *)14, 3);
        read();
        CHECK(countPx(0, 255, 0) == W * H / 2 && countPx(255, 0, 0) == 0, "16-bit offset 14: green %d", countPx(0, 255, 0));
        G::DeleteBuffers(1, &ib);
    }
    // 32-bit at a byte offset that is not a multiple of 4 (GL allows it; Metal does not): copied to scratch.
    {
        uint8_t raw[2 + 48];
        raw[0] = raw[1] = 0xEE;
        uint32_t abs32[12];
        for (int i = 0; i < 12; i++) abs32[i] = rel[i] + 3;
        memcpy(raw + 2, abs32, 48);
        GLuint ib = buffer(GL_ELEMENT_ARRAY_BUFFER, raw, sizeof raw);
        uint64_t before = m6::detail::gCounters.misalignedIndexCopies;
        clear();
        G::DrawElements(GL_TRIANGLES, 12, GL_UNSIGNED_INT, (const void *)2);
        CHECK_ERR(GL_NO_ERROR);
        read();
        CHECK(countPx(255, 0, 0) == W * H / 2 && countPx(0, 255, 0) == W * H / 2, "misaligned 32-bit: red %d green %d", countPx(255, 0, 0), countPx(0, 255, 0));
        CHECK(m6::detail::gCounters.misalignedIndexCopies == before + 1);
        G::DeleteBuffers(1, &ib);
    }
    // 8-bit indices (M1 widens them), with base vertex and an odd byte offset.
    {
        uint8_t r8[13] = {0xAA};
        for (int i = 0; i < 12; i++) r8[i + 1] = (uint8_t)rel[i];
        GLuint ib = buffer(GL_ELEMENT_ARRAY_BUFFER, r8, sizeof r8);
        clear();
        G::DrawElementsBaseVertex(GL_TRIANGLES, 12, GL_UNSIGNED_BYTE, (const void *)1, 3);
        CHECK_ERR(GL_NO_ERROR);
        read();
        CHECK(countPx(255, 0, 0) == W * H / 2 && countPx(0, 255, 0) == W * H / 2, "8-bit: red %d green %d", countPx(255, 0, 0), countPx(0, 255, 0));
        G::DeleteBuffers(1, &ib);
    }
    // Errors.
    {
        G::DrawElements(GL_TRIANGLES, -1, GL_UNSIGNED_INT, nullptr);
        CHECK_ERR(GL_INVALID_VALUE);
        G::DrawElements(GL_TRIANGLES, 3, GL_FLOAT, nullptr);
        CHECK_ERR(GL_INVALID_ENUM);
        G::DrawElements(0x77, 3, GL_UNSIGNED_INT, nullptr);
        CHECK_ERR(GL_INVALID_ENUM);
        G::BindBuffer(GL_ELEMENT_ARRAY_BUFFER, 0); // VAO state: now no element buffer
        G::DrawElements(GL_TRIANGLES, 3, GL_UNSIGNED_INT, nullptr);
        CHECK_ERR(GL_INVALID_OPERATION);
        G::DrawArrays(GL_TRIANGLES, -1, 3);
        CHECK_ERR(GL_INVALID_VALUE);
        G::DrawArrays(GL_TRIANGLES, 0, -3);
        CHECK_ERR(GL_INVALID_VALUE);
        GLsizei c = 3;
        const void *o = nullptr;
        G::MultiDrawElements(GL_TRIANGLES, &c, GL_UNSIGNED_INT, &o, -1);
        CHECK_ERR(GL_INVALID_VALUE);
        G::BindVertexArray(0);
        G::DrawArrays(GL_TRIANGLES, 0, 3);
        CHECK_ERR(GL_INVALID_OPERATION);
        G::BindVertexArray(v);
        // A mapped vertex buffer (not persistent) is GL_INVALID_OPERATION.
        G::BindBuffer(GL_ARRAY_BUFFER, vb);
        void *m = G::MapBufferRange(GL_ARRAY_BUFFER, 0, 16, GL_MAP_READ_BIT);
        CHECK(m != nullptr);
        G::DrawArrays(GL_TRIANGLES, 3, 3);
        CHECK_ERR(GL_INVALID_OPERATION);
        G::UnmapBuffer(GL_ARRAY_BUFFER);
        G::DrawArrays(GL_TRIANGLES, 3, 3);
        CHECK_ERR(GL_NO_ERROR);
        // count 0 and instance count 0 draw nothing, no error
        uint32_t i3[3] = {3, 4, 5};
        GLuint ib = buffer(GL_ELEMENT_ARRAY_BUFFER, i3, sizeof i3);
        clear();
        G::DrawElements(GL_TRIANGLES, 0, GL_UNSIGNED_INT, nullptr);
        G::DrawElementsInstanced(GL_TRIANGLES, 3, GL_UNSIGNED_INT, nullptr, 0);
        G::DrawArrays(GL_TRIANGLES, 3, 0);
        CHECK_ERR(GL_NO_ERROR);
        read();
        CHECK(countPx(0, 0, 0) == W * H);
        // reading past the end of the element buffer: skipped, not a crash
        G::DrawElements(GL_TRIANGLES, 6, GL_UNSIGNED_INT, nullptr);
        CHECK_ERR(GL_NO_ERROR);
        G::DeleteBuffers(1, &ib);
    }
    G::DeleteVertexArrays(1, &v);
    G::DeleteBuffers(1, &vb);
    G::DeleteProgram(p);
}

// Four instances of a quarter-screen quad, offset and coloured per instance through divisor-1 attributes.
static void testInstanced() {
    GLuint p = program("#version 330 core\nlayout(location = 0) in vec2 pos;\nlayout(location = 2) in vec2 ofs;\nlayout(location = 3) in vec4 col;\n"
                       "out vec4 c;\nvoid main() { c = col; gl_Position = vec4(pos + ofs, 0.0, 1.0); }\n",
                       kFsColor);
    const float quad[8] = {0, 0, 1, 0, 1, 1, 0, 1};
    const float ofs[8] = {-1, -1, 0, -1, -1, 0, 0, 0};
    const uint8_t col[16] = {255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255};
    const uint32_t idx[6] = {0, 1, 2, 0, 2, 3};
    GLuint v = vao();
    GLuint b0 = buffer(GL_ARRAY_BUFFER, quad, sizeof quad), b2 = buffer(GL_ARRAY_BUFFER, ofs, sizeof ofs), b3 = buffer(GL_ARRAY_BUFFER, col, sizeof col);
    attrib(0, b0, 2, GL_FLOAT, 0, 0);
    attrib(2, b2, 2, GL_FLOAT, 0, 0);
    G::VertexAttribDivisor(2, 1);
    attrib(3, b3, 4, GL_UNSIGNED_BYTE, 0, 0, true);
    G::VertexAttribDivisor(3, 1);
    GLuint ib = buffer(GL_ELEMENT_ARRAY_BUFFER, idx, sizeof idx);
    G::UseProgram(p);
    clear();
    G::DrawElementsInstanced(GL_TRIANGLES, 6, GL_UNSIGNED_INT, nullptr, 4);
    CHECK_ERR(GL_NO_ERROR);
    read();
    CHECK_PX(10, 10, 255, 0, 0, 255);
    CHECK_PX(50, 10, 0, 255, 0, 255);
    CHECK_PX(10, 50, 0, 0, 255, 255);
    CHECK_PX(50, 50, 255, 255, 255, 255);
    // The same with the colour as a flat varying: it comes from a per-instance attribute, so nothing varies inside a
    // triangle and the draw needs no rotation (Reflection::flatAttribMask).
    GLuint pf = program("#version 330 core\nlayout(location = 0) in vec2 pos;\nlayout(location = 2) in vec2 ofs;\nlayout(location = 3) in vec4 col;\n"
                        "flat out vec4 c;\nvoid main() { c = col; gl_Position = vec4(pos + ofs, 0.0, 1.0); }\n",
                        kFsFlat);
    const m4::Reflection *rf = m4::reflection(g.programs.get(pf));
    CHECK(rf && rf->flatMayDiffer && rf->flatAttribMask == (1u << 3) && !rf->flatUsesVertexId, "flat mask 0x%x", rf ? rf->flatAttribMask : 0);
    G::UseProgram(pf);
    uint64_t rot0 = m6::detail::gCounters.rotatedDraws;
    clear();
    G::DrawElementsInstanced(GL_TRIANGLES, 6, GL_UNSIGNED_INT, nullptr, 4);
    CHECK_ERR(GL_NO_ERROR);
    read();
    CHECK(m6::detail::gCounters.rotatedDraws == rot0, "per-instance flat input: no rotation");
    CHECK_PX(10, 10, 255, 0, 0, 255);
    CHECK_PX(50, 50, 255, 255, 255, 255);
    // per vertex again (divisor 0 on location 3): rotated
    G::VertexAttribDivisor(3, 0);
    G::DrawElementsInstanced(GL_TRIANGLES, 6, GL_UNSIGNED_INT, nullptr, 1);
    CHECK(m6::detail::gCounters.rotatedDraws == rot0 + 1, "per-vertex flat input: rotated");
    G::DeleteProgram(pf);
    G::DeleteVertexArrays(1, &v);
    GLuint bs[4] = {b0, b2, b3, ib};
    G::DeleteBuffers(4, bs);
    G::DeleteProgram(p);
}

// A shader input with no enabled array reads GL's default (0, 0, 0, 1).
static void testMissingAttribute() {
    GLuint p = program(kVsPosColor, kFsColor);
    const float tri[6] = {-1, -1, 3, -1, -1, 3};
    GLuint v = vao();
    GLuint b = buffer(GL_ARRAY_BUFFER, tri, sizeof tri);
    attrib(0, b, 2, GL_FLOAT, 0, 0);
    G::UseProgram(p);
    clear(0.5f, 0.5f, 0.5f, 0.5f);
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    CHECK_ERR(GL_NO_ERROR);
    read();
    CHECK_PX(32, 32, 0, 0, 0, 255);
    // an integer input with no array: (0, 0, 0, 1) as integers
    GLuint pi = program("#version 330 core\nlayout(location = 0) in vec2 pos;\nlayout(location = 1) in ivec4 iv;\nflat out ivec4 c;\n"
                        "void main() { c = iv; gl_Position = vec4(pos, 0.0, 1.0); }\n",
                        "#version 330 core\nflat in ivec4 c;\nout vec4 o;\nvoid main() { o = vec4(c) * 0.5 + 0.25; }\n");
    G::UseProgram(pi);
    clear(0.5f, 0.5f, 0.5f, 0.5f);
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    CHECK_ERR(GL_NO_ERROR);
    read();
    CHECK_PX(32, 32, 64, 64, 64, 191);
    G::DeleteVertexArrays(1, &v);
    G::DeleteBuffers(1, &b);
    G::DeleteProgram(p);
    G::DeleteProgram(pi);
}

// Lines: one-pixel horizontal lines through pixel centres.
static void testLines() {
    GLuint p = program(kVsPosColor, kFsColor);
    // y = row 10 centre: ndc = (10.5 / 32) - 1
    auto ny = [](float row) { return (row + 0.5f) / 32.0f - 1.0f; };
    struct V { float x, y; uint8_t c[4]; };
    std::vector<V> vs = {{-1, ny(10), {255, 0, 0, 255}}, {1, ny(10), {255, 0, 0, 255}}, {-1, ny(20), {0, 255, 0, 255}}, {1, ny(20), {0, 255, 0, 255}}};
    GLuint v = vao();
    GLuint b = buffer(GL_ARRAY_BUFFER, vs.data(), vs.size() * sizeof(V));
    attrib(0, b, 2, GL_FLOAT, sizeof(V), 0);
    attrib(1, b, 4, GL_UNSIGNED_BYTE, sizeof(V), 8, true);
    G::UseProgram(p);
    clear();
    G::DrawArrays(GL_LINES, 0, 4);
    CHECK_ERR(GL_NO_ERROR);
    read();
    int red = countPx(255, 0, 0), green = countPx(0, 255, 0);
    CHECK(red == W && green == W, "GL_LINES: red %d green %d (expected %d each)", red, green, W);
    CHECK_PX(5, 10, 255, 0, 0, 255);
    CHECK_PX(5, 20, 0, 255, 0, 255);
    CHECK_PX(5, 11, 0, 0, 0, 255);
    // indexed lines and a line strip through an element buffer
    const uint32_t li[4] = {0, 1, 2, 3};
    GLuint ib = buffer(GL_ELEMENT_ARRAY_BUFFER, li, sizeof li);
    clear();
    G::DrawElements(GL_LINES, 4, GL_UNSIGNED_INT, nullptr);
    read();
    CHECK(countPx(255, 0, 0) == W && countPx(0, 255, 0) == W);
    // line strip 0-1-2-3: two horizontal lines and a diagonal
    clear();
    G::DrawArrays(GL_LINE_STRIP, 0, 4);
    CHECK_ERR(GL_NO_ERROR);
    read();
    CHECK(countPx(255, 0, 0) >= W - 4, "line strip red %d", countPx(255, 0, 0));
    // line loop: the closing line 3 -> 0 makes a second diagonal
    clear();
    G::DrawArrays(GL_LINE_LOOP, 0, 4);
    CHECK_ERR(GL_NO_ERROR);
    read();
    int loopPixels = W * H - countPx(0, 0, 0);
    clear();
    G::DrawArrays(GL_LINE_STRIP, 0, 4);
    read();
    int stripPixels = W * H - countPx(0, 0, 0);
    CHECK(loopPixels > stripPixels + 5, "line loop %d pixels vs strip %d", loopPixels, stripPixels);
    G::DeleteVertexArrays(1, &v);
    GLuint bs[2] = {b, ib};
    G::DeleteBuffers(2, bs);
    G::DeleteProgram(p);
}

// Flat varyings take GL's last vertex (CONVENTIONS.md section 5) for every primitive shape and draw call.
static void testFlat() {
    GLuint p = program(kVsFlat, kFsFlat);
    GLint flat = m4::reflection(g.programs.get(p)) ? m4::reflection(g.programs.get(p))->flatMayDiffer : -1;
    CHECK(flat == 1, "flat program reports flatMayDiffer = %d", flat);
    // A fullscreen triangle whose three vertices carry red, green, blue: GL shows blue (the last).
    struct V { float x, y; uint8_t c[4]; };
    V tri[3] = {{-1, -1, {255, 0, 0, 255}}, {3, -1, {0, 255, 0, 255}}, {-1, 3, {0, 0, 255, 255}}};
    GLuint v = vao();
    GLuint b = buffer(GL_ARRAY_BUFFER, tri, sizeof tri);
    attrib(0, b, 2, GL_FLOAT, sizeof(V), 0);
    attrib(1, b, 4, GL_UNSIGNED_BYTE, sizeof(V), 8, true);
    G::UseProgram(p);
    clear();
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    CHECK_ERR(GL_NO_ERROR);
    read();
    CHECK(countPx(0, 0, 255) == W * H, "DrawArrays flat: blue %d of %d (pixel 32,32 = %d,%d,%d)", countPx(0, 0, 255), W * H, at(32, 32).r, at(32, 32).g, at(32, 32).b);
    // Indexed, 32 and 16 bit: indices (0, 1, 2) and (1, 2, 0): last vertex 2 then 0.
    for (GLenum type : {GL_UNSIGNED_INT, GL_UNSIGNED_SHORT, GL_UNSIGNED_BYTE}) {
        uint32_t i32[6] = {0, 1, 2, 1, 2, 0};
        uint16_t i16[6] = {0, 1, 2, 1, 2, 0};
        uint8_t i8[6] = {0, 1, 2, 1, 2, 0};
        const void *data = type == GL_UNSIGNED_INT ? (const void *)i32 : type == GL_UNSIGNED_SHORT ? (const void *)i16 : (const void *)i8;
        size_t es = type == GL_UNSIGNED_INT ? 4 : type == GL_UNSIGNED_SHORT ? 2 : 1;
        GLuint ib = buffer(GL_ELEMENT_ARRAY_BUFFER, data, 6 * es);
        clear();
        G::DrawElements(GL_TRIANGLES, 3, type, nullptr);
        read();
        CHECK(countPx(0, 0, 255) == W * H, "DrawElements flat type 0x%x: blue %d", type, countPx(0, 0, 255));
        clear();
        G::DrawElements(GL_TRIANGLES, 3, type, (const void *)(3 * es));
        read();
        CHECK(countPx(255, 0, 0) == W * H, "DrawElements flat type 0x%x offset 3: red %d", type, countPx(255, 0, 0));
        // instanced and base vertex go through the same rotated shadow
        clear();
        G::DrawElementsInstanced(GL_TRIANGLES, 3, type, nullptr, 2);
        read();
        CHECK(countPx(0, 0, 255) == W * H);
        G::DeleteBuffers(1, &ib);
    }
    // A first index that is not a multiple of 3 (phase 1): indices x, 0, 1, 2
    {
        uint32_t i32[4] = {1, 0, 1, 2};
        GLuint ib = buffer(GL_ELEMENT_ARRAY_BUFFER, i32, sizeof i32);
        clear();
        G::DrawElements(GL_TRIANGLES, 3, GL_UNSIGNED_INT, (const void *)4);
        read();
        CHECK(countPx(0, 0, 255) == W * H, "phase 1: blue %d", countPx(0, 0, 255));
        G::DeleteBuffers(1, &ib);
    }
    // Strip and fan: a quad of 4 vertices v0 (-1,-1) red, v1 (1,-1) green, v2 (-1,1) blue, v3 (1,1) white.
    // Strip: triangle 0 (v0 v1 v2) -> blue (lower left), triangle 1 (v2 v1 v3 in GL order) -> white (upper right).
    V quad[4] = {{-1, -1, {255, 0, 0, 255}}, {1, -1, {0, 255, 0, 255}}, {-1, 1, {0, 0, 255, 255}}, {1, 1, {255, 255, 255, 255}}};
    G::BindBuffer(GL_ARRAY_BUFFER, b);
    G::BufferData(GL_ARRAY_BUFFER, sizeof quad, quad, GL_STATIC_DRAW);
    clear();
    G::DrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    CHECK_ERR(GL_NO_ERROR);
    read();
    CHECK_PX(5, 5, 0, 0, 255, 255);
    CHECK_PX(58, 58, 255, 255, 255, 255);
    {
        uint16_t si[4] = {0, 1, 2, 3};
        GLuint ib = buffer(GL_ELEMENT_ARRAY_BUFFER, si, sizeof si);
        clear();
        G::DrawElements(GL_TRIANGLE_STRIP, 4, GL_UNSIGNED_SHORT, nullptr);
        read();
        CHECK_PX(5, 5, 0, 0, 255, 255);
        CHECK_PX(58, 58, 255, 255, 255, 255);
        G::DeleteBuffers(1, &ib);
    }
    // Fan v0 v1 v3 v2: triangles (v0 v1 v3) -> white (lower right), (v0 v3 v2) -> blue (upper left)
    V fan[4] = {quad[0], quad[1], quad[3], quad[2]};
    G::BufferData(GL_ARRAY_BUFFER, sizeof fan, fan, GL_STATIC_DRAW);
    clear();
    G::DrawArrays(GL_TRIANGLE_FAN, 0, 4);
    CHECK_ERR(GL_NO_ERROR);
    read();
    CHECK_PX(58, 5, 255, 255, 255, 255);
    CHECK_PX(5, 58, 0, 0, 255, 255);
    // Flat lines: two horizontal lines (v0->v1 red->green, v2->v3 blue->white): GL colours them green and white.
    auto ny = [](float row) { return (row + 0.5f) / 32.0f - 1.0f; };
    V lines[4] = {{-1, ny(10), {255, 0, 0, 255}}, {1, ny(10), {0, 255, 0, 255}}, {-1, ny(20), {0, 0, 255, 255}}, {1, ny(20), {255, 255, 255, 255}}};
    G::BufferData(GL_ARRAY_BUFFER, sizeof lines, lines, GL_STATIC_DRAW);
    clear();
    G::DrawArrays(GL_LINES, 0, 4);
    read();
    CHECK(countPx(0, 255, 0) == W && countPx(255, 255, 255) == W, "flat lines: green %d white %d", countPx(0, 255, 0), countPx(255, 255, 255));
    {
        uint32_t li[4] = {0, 1, 2, 3};
        GLuint ib = buffer(GL_ELEMENT_ARRAY_BUFFER, li, sizeof li);
        clear();
        G::DrawElements(GL_LINES, 4, GL_UNSIGNED_INT, nullptr);
        read();
        CHECK(countPx(0, 255, 0) == W && countPx(255, 255, 255) == W, "flat indexed lines: green %d white %d", countPx(0, 255, 0), countPx(255, 255, 255));
        G::DeleteBuffers(1, &ib);
    }
    // Flat line strip 0-1-2-3: line 1->2 is the diagonal (provoking v2: blue); line 2->3 white; line 0->1 green.
    clear();
    G::DrawArrays(GL_LINE_STRIP, 0, 4);
    read();
    CHECK(countPx(0, 255, 0) >= W - 4 && countPx(255, 255, 255) >= W - 4 && countPx(255, 0, 0) == 0, "flat line strip: green %d white %d red %d",
          countPx(0, 255, 0), countPx(255, 255, 255), countPx(255, 0, 0));
    // Flat line loop: closing line 3->0 takes v0 (red)
    clear();
    G::DrawArrays(GL_LINE_LOOP, 0, 4);
    read();
    CHECK(countPx(255, 0, 0) > 0, "flat line loop: the closing line is red (%d)", countPx(255, 0, 0));
    G::DeleteVertexArrays(1, &v);
    G::DeleteBuffers(1, &b);
    G::DeleteProgram(p);
}

// glMultiDrawElements equals the same ranges drawn one by one (plain and flat programs, several phases).
static void testMultiDraw() {
    for (int flatProg = 0; flatProg < 2; flatProg++) {
        GLuint p = program(flatProg ? kVsFlat : kVsPosColor, flatProg ? kFsFlat : kFsColor);
        // 8x8 grid of cells, each 2 triangles with its own colours per vertex
        struct V { float x, y; uint8_t c[4]; };
        std::vector<V> vs;
        std::vector<uint32_t> idx;
        for (int cy = 0; cy < 8; cy++)
            for (int cx = 0; cx < 8; cx++) {
                float x0 = -1 + cx * 0.25f, y0 = -1 + cy * 0.25f;
                uint32_t base = (uint32_t)vs.size();
                for (int k = 0; k < 4; k++) {
                    float x = x0 + ((k == 1 || k == 2) ? 0.25f : 0), y = y0 + (k >= 2 ? 0.25f : 0);
                    vs.push_back({x, y, {(uint8_t)(cx * 30 + k * 7), (uint8_t)(cy * 30 + k * 11), (uint8_t)(k * 60), 255}});
                }
                uint32_t q[6] = {base, base + 1, base + 2, base, base + 2, base + 3};
                idx.insert(idx.end(), q, q + 6);
            }
        // one extra leading index so offsets of 1 index (phase 1) occur
        idx.insert(idx.begin(), 0);
        GLuint v = vao();
        GLuint b = buffer(GL_ARRAY_BUFFER, vs.data(), vs.size() * sizeof(V));
        attrib(0, b, 2, GL_FLOAT, sizeof(V), 0);
        attrib(1, b, 4, GL_UNSIGNED_BYTE, sizeof(V), 8, true);
        GLuint ib = buffer(GL_ELEMENT_ARRAY_BUFFER, idx.data(), idx.size() * 4);
        G::UseProgram(p);
        // ranges: cells 0-9, 12, 20-30, 40, 63 (byte offsets of whole cells, all phase 1 because of the leading index)
        std::vector<GLsizei> counts = {60, 6, 66, 6, 6, 0};
        std::vector<const void *> offs = {(const void *)(4 * 1), (const void *)(4 * (1 + 12 * 6)), (const void *)(4 * (1 + 20 * 6)),
                                          (const void *)(4 * (1 + 40 * 6)), (const void *)(4 * (1 + 63 * 6)), (const void *)(4 * 1)};
        clear();
        G::MultiDrawElements(GL_TRIANGLES, counts.data(), GL_UNSIGNED_INT, offs.data(), (GLsizei)counts.size());
        CHECK_ERR(GL_NO_ERROR);
        read();
        std::vector<uint8_t> multi = gImg;
        clear();
        for (size_t i = 0; i < counts.size(); i++) G::DrawElements(GL_TRIANGLES, counts[i], GL_UNSIGNED_INT, offs[i]);
        read();
        CHECK(multi == gImg, "multi-draw differs from single draws (flat %d)", flatProg);
        int drawn = W * H - countPx(0, 0, 0);
        CHECK(drawn == 23 * 64 - (flatProg ? 0 : 0) || drawn > 0, "drawn %d", drawn);
        // mixed phases: an offset of 1 index and of 0 (indices 0 0 1 2: first triangle degenerate)
        std::vector<GLsizei> c2 = {6, 6};
        std::vector<const void *> o2 = {(const void *)(4 * 1), (const void *)(4 * 0)};
        clear();
        G::MultiDrawElements(GL_TRIANGLES, c2.data(), GL_UNSIGNED_INT, o2.data(), 2);
        read();
        multi = gImg;
        clear();
        G::DrawElements(GL_TRIANGLES, 6, GL_UNSIGNED_INT, o2[0]);
        G::DrawElements(GL_TRIANGLES, 6, GL_UNSIGNED_INT, o2[1]);
        read();
        CHECK(multi == gImg, "multi-draw with two phases differs (flat %d)", flatProg);
        G::DeleteVertexArrays(1, &v);
        GLuint bs[2] = {b, ib};
        G::DeleteBuffers(2, bs);
        G::DeleteProgram(p);
    }
}

// Textures: sampling, a sampler object, an incomplete texture (black), a re-upload between draws, a texture the
// previous pass rendered.
static void testTextures() {
    GLuint p = program("#version 330 core\nvoid main() { vec2 q = vec2((gl_VertexID & 1) * 4 - 1, (gl_VertexID & 2) * 2 - 1); gl_Position = vec4(q, 0.0, 1.0); }\n",
                       "#version 330 core\nuniform sampler2D tex;\nout vec4 o;\nvoid main() { o = texture(tex, gl_FragCoord.xy / 64.0); }\n");
    GLuint v = vao();
    G::UseProgram(p);
    G::Uniform1i(G::GetUniformLocation(p, "tex"), 3);
    GLuint t;
    G::GenTextures(1, &t);
    G::ActiveTexture(GL_TEXTURE3);
    G::BindTexture(GL_TEXTURE_2D, t);
    uint8_t px[4 * 4] = {10, 20, 30, 255, 10, 20, 30, 255, 10, 20, 30, 255, 10, 20, 30, 255};
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 2, 2, 0, GL_RGBA, GL_UNSIGNED_BYTE, px);
    // default min filter needs mipmaps: incomplete -> black (0, 0, 0, 1)
    clear(1, 1, 1, 1);
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    CHECK_ERR(GL_NO_ERROR);
    read();
    CHECK_PX(10, 10, 0, 0, 0, 255);
    // a sampler object with a non-mip filter makes it complete
    GLuint s;
    G::GenSamplers(1, &s);
    G::SamplerParameteri(s, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    G::BindSampler(3, s);
    clear();
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    read();
    CHECK_PX(10, 10, 10, 20, 30, 255);
    G::BindSampler(3, 0);
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    // re-upload (new size: new storage) between two draws, no rebinding in between
    clear();
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    uint8_t px2[4] = {200, 100, 50, 255};
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, px2);
    G::Enable(GL_SCISSOR_TEST);
    G::Scissor(32, 0, 32, 64);
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    G::Disable(GL_SCISSOR_TEST);
    CHECK_ERR(GL_NO_ERROR);
    read();
    CHECK_PX(10, 10, 10, 20, 30, 255);
    CHECK_PX(50, 10, 200, 100, 50, 255);
    // render into a texture, then sample it in framebuffer 0
    GLuint rt;
    G::GenTextures(1, &rt);
    G::BindTexture(GL_TEXTURE_2D, rt);
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 64, 64, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    GLuint fb;
    G::GenFramebuffers(1, &fb);
    G::BindFramebuffer(GL_FRAMEBUFFER, fb);
    G::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, rt, 0);
    G::ClearColor(0.0f, 1.0f, 0.0f, 1.0f);
    G::Clear(GL_COLOR_BUFFER_BIT);
    GLuint pc = program("#version 330 core\nvoid main() { vec2 q = vec2((gl_VertexID & 1) * 4 - 1, (gl_VertexID & 2) * 2 - 1); gl_Position = vec4(q, 0.0, 1.0); }\n",
                        "#version 330 core\nout vec4 o;\nvoid main() { o = vec4(1.0, 0.0, 1.0, 1.0); }\n");
    G::UseProgram(pc);
    G::Enable(GL_SCISSOR_TEST);
    G::Scissor(0, 0, 16, 64);
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    G::Disable(GL_SCISSOR_TEST);
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    G::UseProgram(p);
    clear();
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    read();
    CHECK_PX(8, 30, 255, 0, 255, 255);
    CHECK_PX(40, 30, 0, 255, 0, 255);
    // clear the texture again (recorded as a pending clear while framebuffer 0's pass stays open) and sample it
    // without touching the texture unit: the draw must see the clear.
    G::BindFramebuffer(GL_FRAMEBUFFER, fb);
    G::ClearColor(0.0f, 0.0f, 1.0f, 1.0f);
    G::Clear(GL_COLOR_BUFFER_BIT);
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    read();
    CHECK_PX(8, 30, 0, 0, 255, 255);
    G::DeleteFramebuffers(1, &fb);
    GLuint ts[2] = {t, rt};
    G::DeleteTextures(2, ts);
    G::DeleteSamplers(1, &s);
    G::DeleteVertexArrays(1, &v);
    G::DeleteProgram(p);
    G::DeleteProgram(pc);
    G::ActiveTexture(GL_TEXTURE0);
}

// The scene depth texture is the depth attachment and is read with texelFetch in the same pass
// (see passes.mm). With depth writes off the pass stays open; after a draw wrote depth, the pass is broken first.
static void testDepthFeedback() {
    GLuint col, dep;
    G::GenTextures(1, &col);
    G::BindTexture(GL_TEXTURE_2D, col);
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 64, 64, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    G::GenTextures(1, &dep);
    G::BindTexture(GL_TEXTURE_2D, dep);
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT32F, 64, 64, 0, GL_DEPTH_COMPONENT, GL_FLOAT, nullptr);
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    GLuint fb;
    G::GenFramebuffers(1, &fb);
    G::BindFramebuffer(GL_FRAMEBUFFER, fb);
    G::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, col, 0);
    G::FramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, dep, 0);
    GLuint v = vao();
    const char *vs = "#version 330 core\nuniform float z;\nvoid main() { vec2 q = vec2((gl_VertexID & 1) * 4 - 1, (gl_VertexID & 2) * 2 - 1); gl_Position = vec4(q, z, 1.0); }\n";
    GLuint pz = program(vs, "#version 330 core\nout vec4 o;\nvoid main() { o = vec4(0.0); }\n");
    GLuint pr = program(vs, "#version 330 core\nuniform sampler2D depthTex;\nout vec4 o;\nvoid main() { o = vec4(texelFetch(depthTex, ivec2(gl_FragCoord.xy), 0).r); }\n");
    G::UseProgram(pr);
    G::Uniform1i(G::GetUniformLocation(pr, "depthTex"), 1);
    G::ActiveTexture(GL_TEXTURE1);
    G::BindTexture(GL_TEXTURE_2D, dep);
    G::ActiveTexture(GL_TEXTURE0);
    // 1. depth cleared to 0.25; a read-only draw in the same pass sees 0.25 (64 when stored as bytes)
    G::ClearColor(1, 1, 1, 1);
    G::Clear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT); // depth 1
    G::Enable(GL_DEPTH_TEST);
    G::DepthFunc(GL_ALWAYS);
    G::UseProgram(pz);
    G::Uniform1f(G::GetUniformLocation(pz, "z"), -0.5f); // window depth 0.25
    G::DepthMask(GL_TRUE);
    uint64_t breaks0 = m6::detail::gCounters.feedbackPassBreaks;
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    G::UseProgram(pr);
    G::Uniform1f(G::GetUniformLocation(pr, "z"), 0.0f);
    G::DepthMask(GL_FALSE);
    G::DrawArrays(GL_TRIANGLES, 0, 3); // must see 0.25: the pass is broken because depth was written in it
    CHECK(m6::detail::gCounters.feedbackPassBreaks == breaks0 + 1, "one pass break (%llu)", (unsigned long long)(m6::detail::gCounters.feedbackPassBreaks - breaks0));
    uint64_t serial = m3::passSerial();
    G::DrawArrays(GL_TRIANGLES, 0, 3); // read-only again: same pass
    CHECK(m3::passSerial() == serial, "the second read-only draw keeps the pass");
    G::Disable(GL_DEPTH_TEST);
    G::DepthMask(GL_TRUE);
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, fb);
    std::vector<uint8_t> img(64 * 64 * 4);
    G::ReadPixels(0, 0, 64, 64, GL_RGBA, GL_UNSIGNED_BYTE, img.data());
    CHECK(std::abs(img[0] - 64) <= 1 && std::abs(img[(64 * 30 + 30) * 4] - 64) <= 1, "read depth 0.25 -> %d", img[0]);
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    CHECK_ERR(GL_NO_ERROR);
    G::DeleteFramebuffers(1, &fb);
    GLuint ts[2] = {col, dep};
    G::DeleteTextures(2, ts);
    G::DeleteVertexArrays(1, &v);
    G::DeleteProgram(pz);
    G::DeleteProgram(pr);
}

// A uniform block fed from a buffer; glBufferSubData between draws (M1 renames the storage) is seen by each draw.
static void testUniformBlocks() {
    GLuint p = program("#version 330 core\nlayout(std140) uniform Blk { vec4 colour; vec4 pad; };\n"
                       "void main() { vec2 q = vec2((gl_VertexID & 1) * 4 - 1, (gl_VertexID & 2) * 2 - 1); gl_Position = vec4(q, 0.0, 1.0); }\n",
                       "#version 330 core\nlayout(std140) uniform Blk { vec4 colour; vec4 pad; };\nout vec4 o;\nvoid main() { o = colour; }\n");
    GLuint v = vao();
    GLuint blk = G::GetUniformBlockIndex(p, "Blk");
    G::UniformBlockBinding(p, blk, 5);
    float data[16] = {1, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0};
    GLuint ub = buffer(GL_UNIFORM_BUFFER, data, sizeof data, GL_DYNAMIC_DRAW);
    G::BindBufferBase(GL_UNIFORM_BUFFER, 5, ub);
    G::UseProgram(p);
    clear();
    G::Enable(GL_SCISSOR_TEST);
    G::Scissor(0, 0, 32, 64);
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    float blue[4] = {0, 0, 1, 1};
    G::BufferSubData(GL_UNIFORM_BUFFER, 0, sizeof blue, blue); // the GPU still reads the old storage: renamed
    G::Scissor(32, 0, 32, 64);
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    G::Disable(GL_SCISSOR_TEST);
    CHECK_ERR(GL_NO_ERROR);
    read();
    CHECK_PX(10, 10, 255, 0, 0, 255);
    CHECK_PX(50, 10, 0, 0, 255, 255);
    // no buffer bound at the binding point: zeros, no crash
    G::BindBufferBase(GL_UNIFORM_BUFFER, 5, 0);
    clear(1, 1, 1, 1);
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    read();
    CHECK_PX(10, 10, 0, 0, 0, 0);
    G::DeleteBuffers(1, &ub);
    G::DeleteVertexArrays(1, &v);
    G::DeleteProgram(p);
}

// ---- timings -----------------------------------------------------------------------------------------------------
static void bench() {
    // The terrain pattern: a chunk-like VAO (position, uv, colour, int flags), a flat program, one big index buffer;
    // per frame 37 glMultiDrawElements with ~52 sub-draws each (1,914 sub-draws).
    GLuint p = program("#version 330 core\nlayout(location = 0) in vec3 pos;\nlayout(location = 1) in vec2 uv;\nlayout(location = 2) in vec4 col;\n"
                       "layout(location = 3) in int flags;\nuniform mat4 mvp;\nout vec2 tc;\nout vec4 c;\nflat out int f;\n"
                       "void main() { tc = uv; c = col; f = flags; gl_Position = mvp * vec4(pos, 1.0); }\n",
                       "#version 330 core\nin vec2 tc;\nin vec4 c;\nflat in int f;\nuniform sampler2D atlas;\nout vec4 o;\n"
                       "void main() { o = texture(atlas, tc) * c * float(f & 1); }\n");
    const int kVerts = 4 * 2000, kQuads = 2000;
    std::vector<float> pos(kVerts * 3, 0.0f), uv(kVerts * 2, 0.0f);
    std::vector<uint8_t> col(kVerts * 4, 255);
    std::vector<int32_t> flags(kVerts, 1);
    std::vector<uint32_t> idx;
    for (int q = 0; q < kQuads; q++) {
        uint32_t b = (uint32_t)q * 4;
        uint32_t t[6] = {b, b + 1, b + 2, b, b + 2, b + 3};
        idx.insert(idx.end(), t, t + 6);
    }
    GLuint v = vao();
    GLuint bp = buffer(GL_ARRAY_BUFFER, pos.data(), pos.size() * 4), bu = buffer(GL_ARRAY_BUFFER, uv.data(), uv.size() * 4),
           bc = buffer(GL_ARRAY_BUFFER, col.data(), col.size()), bf = buffer(GL_ARRAY_BUFFER, flags.data(), flags.size() * 4);
    attrib(0, bp, 3, GL_FLOAT, 0, 0);
    attrib(1, bu, 2, GL_FLOAT, 0, 0);
    attrib(2, bc, 4, GL_UNSIGNED_BYTE, 0, 0, true);
    G::BindBuffer(GL_ARRAY_BUFFER, bf);
    G::VertexAttribIPointer(3, 1, GL_INT, 0, nullptr);
    G::EnableVertexAttribArray(3);
    GLuint ib = buffer(GL_ELEMENT_ARRAY_BUFFER, idx.data(), idx.size() * 4);
    GLuint t;
    G::GenTextures(1, &t);
    G::BindTexture(GL_TEXTURE_2D, t);
    uint8_t px[4] = {255, 255, 255, 255};
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, px);
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    G::UseProgram(p);
    float m[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
    G::UniformMatrix4fv(G::GetUniformLocation(p, "mvp"), 1, GL_FALSE, m);
    // sub-draws: 52 per call, offsets spread over the buffer
    const int kSub = 52;
    std::vector<GLsizei> counts(kSub, 6 * 18);
    std::vector<const void *> offs(kSub);
    for (int i = 0; i < kSub; i++) offs[i] = (const void *)(uintptr_t)(i * 36 * 6 * 4);
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    // warm up
    for (int k = 0; k < 50; k++) G::MultiDrawElements(GL_TRIANGLES, counts.data(), GL_UNSIGNED_INT, offs.data(), kSub);
    for (int pass = 0; pass < 2; pass++) {
        const int iters = 400;
        m3::endPass(m3::EndReason::Other);
        cmd::commit(cmd::Wait::UntilCompleted);
        G::MultiDrawElements(GL_TRIANGLES, counts.data(), GL_UNSIGNED_INT, offs.data(), kSub); // open the pass
        double t0 = nowNs();
        for (int k = 0; k < iters; k++) G::MultiDrawElements(GL_TRIANGLES, counts.data(), GL_UNSIGNED_INT, offs.data(), kSub);
        double t1 = nowNs();
        double perSub = (t1 - t0) / (iters * kSub);
        double perCall = (t1 - t0) / iters;
        // the same sub-draws as one glDrawElements each
        double t2 = nowNs();
        for (int k = 0; k < iters / 8; k++)
            for (int i = 0; i < kSub; i++) G::DrawElements(GL_TRIANGLES, counts[i], GL_UNSIGNED_INT, offs[i]);
        double t3 = nowNs();
        double perDE = (t3 - t2) / (iters / 8 * kSub);
        // bare Metal: the encoder call alone, same buffer and counts
        id<MTLRenderCommandEncoder> enc = m3::openEncoder();
        Buffer *eb = g.vertexArrayPtr->elementBuffer.get();
        id<MTLBuffer> rot = m1::indexBufferForDraw(eb, GL_UNSIGNED_INT, GL_TRIANGLES, IndexOrder::LastVertexFirst, 0, nullptr);
        double t4 = nowNs();
        for (int k = 0; k < iters; k++)
            for (int i = 0; i < kSub; i++)
                [enc drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:(NSUInteger)counts[i] indexType:MTLIndexTypeUInt32 indexBuffer:rot
                         indexBufferOffset:(NSUInteger)(uintptr_t)offs[i]];
        double t5 = nowNs();
        double bare = (t5 - t4) / (iters * kSub);
        printf("  bench pass %d: glMultiDrawElements %.0f ns per call of %d sub-draws = %.1f ns per sub-draw (bare Metal drawIndexedPrimitives %.1f ns); "
               "glDrawElements (state unchanged) %.1f ns\n",
               pass, perCall, kSub, perSub, bare, perDE);
        if (pass == 1) {
            printf("  -> a recorded world frame's 37 calls / 1,914 sub-draws: %.1f us (bare Metal calls %.1f us)\n", (perCall - kSub * perSub) * 37 / 1000 + perSub * 1914 / 1000,
                   bare * 1914 / 1000);
        }
        m3::endPass(m3::EndReason::Other);
        cmd::commit(cmd::Wait::UntilCompleted);
    }
    // glDrawElements with a VAO + program switch between draws (the game's non-terrain pattern)
    {
        GLuint p2 = program(kVsPosColor, kFsColor);
        GLuint v2 = vao();
        const float tri[6] = {-1, -1, 3, -1, -1, 3};
        GLuint b2 = buffer(GL_ARRAY_BUFFER, tri, sizeof tri);
        attrib(0, b2, 2, GL_FLOAT, 0, 0);
        const uint32_t i3[3] = {0, 1, 2};
        GLuint ib2 = buffer(GL_ELEMENT_ARRAY_BUFFER, i3, sizeof i3);
        for (int pass = 0; pass < 2; pass++) {
            m3::endPass(m3::EndReason::Other);
            cmd::commit(cmd::Wait::UntilCompleted);
            const int iters = 4000;
            G::BindVertexArray(v2);
            G::UseProgram(p2);
            G::DrawElements(GL_TRIANGLES, 3, GL_UNSIGNED_INT, nullptr);
            double t0 = nowNs();
            for (int k = 0; k < iters; k++) G::DrawElements(GL_TRIANGLES, 3, GL_UNSIGNED_INT, nullptr);
            double t1 = nowNs();
            for (int k = 0; k < iters; k++) {
                G::BindVertexArray((k & 1) ? v2 : v);
                G::UseProgram((k & 1) ? p2 : p);
                if (k & 1) G::DrawElements(GL_TRIANGLES, 3, GL_UNSIGNED_INT, nullptr);
                else G::DrawElements(GL_TRIANGLES, 6, GL_UNSIGNED_INT, nullptr);
            }
            double t2 = nowNs();
            printf("  bench pass %d: glDrawElements nothing changed %.1f ns; alternating VAO + program (incl. glBindVertexArray, glUseProgram) %.1f ns\n", pass,
                   (t1 - t0) / iters, (t2 - t1) / iters);
        }
        G::DeleteVertexArrays(1, &v2);
        GLuint bs[2] = {b2, ib2};
        G::DeleteBuffers(2, bs);
        G::DeleteProgram(p2);
    }
    // The provoking-vertex rotation: M1 builds the rotated shadow at the first flat draw after each index upload.
    {
        m3::endPass(m3::EndReason::Other);
        cmd::commit(cmd::Wait::UntilCompleted);
        G::BindVertexArray(v);
        G::UseProgram(p);
        for (int size : {6 * 1000, 6 * 20000, 6 * 200000}) {
            std::vector<uint32_t> big((size_t)size);
            for (int i = 0; i < size; i++) big[i] = (uint32_t)(i % kVerts);
            double best = 1e30, bestUpload = 1e30;
            for (int rep = 0; rep < 7; rep++) {
                double t0 = nowNs();
                G::BufferData(GL_ELEMENT_ARRAY_BUFFER, size * 4, big.data(), GL_STATIC_DRAW);
                double t1 = nowNs();
                Buffer *eb = g.vertexArrayPtr->elementBuffer.get();
                id<MTLBuffer> r = m1::indexBufferForDraw(eb, GL_UNSIGNED_INT, GL_TRIANGLES, IndexOrder::LastVertexFirst, 0, nullptr);
                double t2 = nowNs();
                (void)r;
                if (t2 - t1 < best) best = t2 - t1;
                if (t1 - t0 < bestUpload) bestUpload = t1 - t0;
                m3::endPass(m3::EndReason::Other);
                cmd::commit(cmd::Wait::UntilCompleted);
            }
            printf("  bench rotation: %d indices: glBufferData %.2f us (%.2f ns/index), rotated shadow build %.2f us = %.2f ns per index\n", size,
                   bestUpload / 1000, bestUpload / size, best / 1000, best / size);
        }
        // 16-bit
        std::vector<uint16_t> b16(6 * 20000);
        for (size_t i = 0; i < b16.size(); i++) b16[i] = (uint16_t)(i % 4000);
        double best = 1e30;
        for (int rep = 0; rep < 7; rep++) {
            G::BufferData(GL_ELEMENT_ARRAY_BUFFER, (GLsizeiptr)(b16.size() * 2), b16.data(), GL_STATIC_DRAW);
            double t1 = nowNs();
            (void)m1::indexBufferForDraw(g.vertexArrayPtr->elementBuffer.get(), GL_UNSIGNED_SHORT, GL_TRIANGLES, IndexOrder::LastVertexFirst, 0, nullptr);
            double t2 = nowNs();
            if (t2 - t1 < best) best = t2 - t1;
            m3::endPass(m3::EndReason::Other);
            cmd::commit(cmd::Wait::UntilCompleted);
        }
        printf("  bench rotation: %zu 16-bit indices: %.2f ns per index\n", b16.size(), best / (double)b16.size());
    }
    G::DeleteVertexArrays(1, &v);
    GLuint bs[5] = {bp, bu, bc, bf, ib};
    G::DeleteBuffers(5, bs);
    G::DeleteTextures(1, &t);
    G::DeleteProgram(p);
}

// ---- any-mod pass ------------------------------------------------------------------------
// Quad helpers: quadrant q (0 bottom-left, 1 bottom-right, 2 top-left, 3 top-right) as 4 vertices (strip order).
struct QV { float x, y; uint8_t c[4]; };
static void quadrant(std::vector<QV> &v, int q, uint8_t r, uint8_t gr, uint8_t b) {
    const float x0 = (q & 1) ? 0.f : -1.f, y0 = (q & 2) ? 0.f : -1.f;
    v.push_back({x0, y0, {r, gr, b, 255}});
    v.push_back({x0 + 1, y0, {r, gr, b, 255}});
    v.push_back({x0, y0 + 1, {r, gr, b, 255}});
    v.push_back({x0 + 1, y0 + 1, {r, gr, b, 255}});
}

static void testAnyModDraws() {
    GLuint p = program(kVsPosColor, kFsColor);
    std::vector<QV> vs;
    quadrant(vs, 0, 255, 0, 0);
    quadrant(vs, 1, 0, 255, 0);
    quadrant(vs, 2, 0, 0, 255);
    quadrant(vs, 3, 255, 255, 255);
    GLuint v = vao();
    GLuint b = buffer(GL_ARRAY_BUFFER, vs.data(), vs.size() * sizeof(QV));
    attrib(0, b, 2, GL_FLOAT, sizeof(QV), 0);
    attrib(1, b, 4, GL_UNSIGNED_BYTE, sizeof(QV), 8, true);
    G::UseProgram(p);

    // glMultiDrawArrays: quadrants 0 and 3 as strips
    {
        const GLint first[2] = {0, 12};
        const GLsizei count[2] = {4, 4};
        clear();
        G::MultiDrawArrays(GL_TRIANGLE_STRIP, first, count, 2);
        CHECK_ERR(GL_NO_ERROR);
        read();
        CHECK_PX(10, 10, 255, 0, 0, 255);
        CHECK_PX(50, 50, 255, 255, 255, 255);
        CHECK_PX(50, 10, 0, 0, 0, 255);
        G::MultiDrawArrays(GL_TRIANGLE_STRIP, first, count, -1);
        CHECK_ERR(GL_INVALID_VALUE);
        const GLsizei bad[2] = {4, -1};
        G::MultiDrawArrays(GL_TRIANGLE_STRIP, first, bad, 2);
        CHECK_ERR(GL_INVALID_VALUE);
    }
    // glDrawArraysInstanced with no instanced attribute: N copies of the same quad (the picture of one)
    {
        clear();
        G::DrawArraysInstanced(GL_TRIANGLE_STRIP, 4, 4, 3);
        CHECK_ERR(GL_NO_ERROR);
        read();
        CHECK_PX(50, 10, 0, 255, 0, 255);
        CHECK(countPx(0, 255, 0) == W * H / 4, "instanced quad covers %d", countPx(0, 255, 0));
        G::DrawArraysInstanced(GL_TRIANGLE_STRIP, 0, 4, -1);
        CHECK_ERR(GL_INVALID_VALUE);
        G::DrawArraysInstanced(0x77, 0, 4, 1);
        CHECK_ERR(GL_INVALID_ENUM);
        G::DrawArraysInstanced(GL_TRIANGLE_FAN, 8, 4, 2); // generated list, instanced (fan 0,1,3,2 is not a quad: two of its triangles)
        CHECK_ERR(GL_NO_ERROR);
    }
    // indexed forms: indices of quadrant 1 relative to vertex 4 (base vertex) as two triangles
    {
        const uint16_t idx[12] = {0, 1, 3, 0, 3, 2, 4, 5, 7, 4, 7, 6};
        GLuint ib = buffer(GL_ELEMENT_ARRAY_BUFFER, idx, sizeof idx);
        clear();
        G::DrawElementsInstancedBaseVertex(GL_TRIANGLES, 6, GL_UNSIGNED_SHORT, nullptr, 2, 4);
        CHECK_ERR(GL_NO_ERROR);
        read();
        CHECK_PX(50, 10, 0, 255, 0, 255);
        CHECK(countPx(0, 255, 0) == W * H / 4, "base vertex 4: %d green", countPx(0, 255, 0));
        clear();
        G::DrawRangeElements(GL_TRIANGLES, 4, 7, 6, GL_UNSIGNED_SHORT, (const void *)(6 * 2)); // vertices 4..7
        CHECK_ERR(GL_NO_ERROR);
        read();
        CHECK_PX(50, 10, 0, 255, 0, 255);
        G::DrawRangeElements(GL_TRIANGLES, 7, 4, 6, GL_UNSIGNED_SHORT, nullptr);
        CHECK_ERR(GL_INVALID_VALUE);
        clear();
        G::DrawRangeElementsBaseVertex(GL_TRIANGLES, 8, 11, 6, GL_UNSIGNED_SHORT, nullptr, 8);
        CHECK_ERR(GL_NO_ERROR);
        read();
        CHECK_PX(10, 50, 0, 0, 255, 255);
        // glMultiDrawElementsBaseVertex: quadrant 0 (base 0) and quadrant 3 (base 12)
        const GLsizei counts[2] = {6, 6};
        const void *offs[2] = {nullptr, nullptr};
        const GLint bases[2] = {0, 12};
        clear();
        G::MultiDrawElementsBaseVertex(GL_TRIANGLES, counts, GL_UNSIGNED_SHORT, offs, 2, bases);
        CHECK_ERR(GL_NO_ERROR);
        read();
        CHECK_PX(10, 10, 255, 0, 0, 255);
        CHECK_PX(50, 50, 255, 255, 255, 255);
        CHECK_PX(10, 50, 0, 0, 0, 255);
        G::MultiDrawElementsBaseVertex(GL_TRIANGLES, counts, GL_FLOAT, offs, 2, bases);
        CHECK_ERR(GL_INVALID_ENUM);
        G::DeleteBuffers(1, &ib);
    }
    // primitive restart: two quads in one strip draw
    {
        const uint16_t strip16[9] = {0, 1, 2, 3, 0xFFFF, 12, 13, 14, 15};
        const uint32_t strip7[9] = {0, 1, 2, 3, 7777, 12, 13, 14, 15};
        const uint8_t strip8[9] = {0, 1, 2, 3, 200, 12, 13, 14, 15};
        GLuint ib = buffer(GL_ELEMENT_ARRAY_BUFFER, strip16, sizeof strip16);
        G::Enable(GL_PRIMITIVE_RESTART);
        G::PrimitiveRestartIndex(0xFFFF);
        clear();
        G::DrawElements(GL_TRIANGLE_STRIP, 9, GL_UNSIGNED_SHORT, nullptr); // native Metal restart
        CHECK_ERR(GL_NO_ERROR);
        read();
        CHECK_PX(10, 10, 255, 0, 0, 255);
        CHECK_PX(50, 50, 255, 255, 255, 255);
        CHECK(countPx(0, 0, 0) == W * H / 2, "restart 0xFFFF: %d black (expected half)", countPx(0, 0, 0));
        G::DeleteBuffers(1, &ib);
        ib = buffer(GL_ELEMENT_ARRAY_BUFFER, strip7, sizeof strip7);
        G::PrimitiveRestartIndex(7777);
        const uint64_t gen0 = m6::detail::gCounters.generatedIndexDraws;
        clear();
        G::DrawElements(GL_TRIANGLE_STRIP, 9, GL_UNSIGNED_INT, nullptr); // custom index: CPU list
        CHECK_ERR(GL_NO_ERROR);
        read();
        CHECK(m6::detail::gCounters.generatedIndexDraws == gen0 + 1, "custom restart index draws through a list");
        CHECK_PX(10, 10, 255, 0, 0, 255);
        CHECK_PX(50, 50, 255, 255, 255, 255);
        CHECK(countPx(0, 0, 0) == W * H / 2, "restart 7777: %d black", countPx(0, 0, 0));
        G::DeleteBuffers(1, &ib);
        ib = buffer(GL_ELEMENT_ARRAY_BUFFER, strip8, sizeof strip8);
        G::PrimitiveRestartIndex(200);
        clear();
        G::DrawElements(GL_TRIANGLE_STRIP, 9, GL_UNSIGNED_BYTE, nullptr);
        CHECK_ERR(GL_NO_ERROR);
        read();
        CHECK(countPx(0, 0, 0) == W * H / 2, "restart byte 200: %d black", countPx(0, 0, 0));
        // a triangle list with a restart index in it: the triangle containing it is dropped, the rest kept
        const uint16_t list[7] = {0, 1, 3, 9, 12, 13, 15};
        G::DeleteBuffers(1, &ib);
        ib = buffer(GL_ELEMENT_ARRAY_BUFFER, list, sizeof list);
        G::PrimitiveRestartIndex(9);
        clear();
        G::DrawElements(GL_TRIANGLES, 7, GL_UNSIGNED_SHORT, nullptr);
        CHECK_ERR(GL_NO_ERROR);
        read();
        CHECK_PX(30, 2, 255, 0, 0, 255);    // (0,1,3): the lower-right half of quadrant 0
        CHECK_PX(62, 34, 255, 255, 255, 255); // (12,13,15) after the restart: the lower-right half of quadrant 3
        CHECK_PX(2, 30, 0, 0, 0, 255);
        G::Disable(GL_PRIMITIVE_RESTART);
        // restart disabled, all-ones index inside a strip (Metal would restart; GL draws through it): CPU list
        G::DeleteBuffers(1, &ib);
        const uint16_t ones[5] = {0, 1, 2, 3, 0xFFFF};
        ib = buffer(GL_ELEMENT_ARRAY_BUFFER, ones, sizeof ones);
        const uint64_t gen1 = m6::detail::gCounters.generatedIndexDraws;
        clear();
        G::DrawElements(GL_TRIANGLE_STRIP, 4, GL_UNSIGNED_SHORT, nullptr); // the 0xFFFF is outside the count: native
        CHECK(m6::detail::gCounters.generatedIndexDraws == gen1, "no all-ones in range: native");
        G::DeleteBuffers(1, &ib);
    }
    G::DeleteVertexArrays(1, &v);
    G::DeleteBuffers(1, &b);
    G::DeleteProgram(p);
}

// glVertexAttrib* current values feed inputs whose array is disabled; glProvokingVertex(FIRST).
static void testAnyModAttribsProvoking() {
    GLuint p = program(kVsPosColor, kFsColor);
    const float tri[6] = {-1, -1, 3, -1, -1, 3};
    GLuint v = vao();
    GLuint b = buffer(GL_ARRAY_BUFFER, tri, sizeof tri);
    attrib(0, b, 2, GL_FLOAT, 0, 0);
    G::DisableVertexAttribArray(1);
    G::UseProgram(p);
    G::VertexAttrib4f(1, 0.2f, 0.4f, 0.6f, 1.0f);
    clear();
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    CHECK_ERR(GL_NO_ERROR);
    read();
    CHECK(countPx(51, 102, 153) == W * H, "glVertexAttrib4f current value: %d px (32,32 = %d,%d,%d)", countPx(51, 102, 153), at(32, 32).r, at(32, 32).g, at(32, 32).b);
    G::VertexAttrib3f(1, 1, 0, 0); // w = 1
    clear();
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    read();
    CHECK_PX(32, 32, 255, 0, 0, 255);
    G::VertexAttrib4Nub(1, 0, 255, 0, 255);
    clear();
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    read();
    CHECK_PX(32, 32, 0, 255, 0, 255);
    // an integer input reads glVertexAttribI4i's value
    GLuint pi = program("#version 330 core\nlayout(location = 0) in vec2 pos;\nlayout(location = 3) in ivec4 k;\nflat out vec4 c;\n"
                        "void main() { c = vec4(k) / 255.0; gl_Position = vec4(pos, 0.0, 1.0); }\n",
                        kFsFlat);
    G::UseProgram(pi);
    G::VertexAttribI4i(3, 255, 0, 255, 255);
    clear();
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    CHECK_ERR(GL_NO_ERROR);
    read();
    CHECK_PX(32, 32, 255, 0, 255, 255);
    G::DeleteProgram(pi);
    // provoking vertex: the flat colour of a fullscreen triangle with red, green, blue vertices
    GLuint pf = program(kVsFlat, kFsFlat);
    struct V { float x, y; uint8_t c[4]; };
    V t3[4] = {{-1, -1, {255, 0, 0, 255}}, {3, -1, {0, 255, 0, 255}}, {-1, 3, {0, 0, 255, 255}}, {3, 3, {255, 255, 0, 255}}};
    GLuint bf = buffer(GL_ARRAY_BUFFER, t3, sizeof t3);
    attrib(0, bf, 2, GL_FLOAT, sizeof(V), 0);
    attrib(1, bf, 4, GL_UNSIGNED_BYTE, sizeof(V), 8, true);
    G::UseProgram(pf);
    G::ProvokingVertex(GL_FIRST_VERTEX_CONVENTION);
    clear();
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    read();
    CHECK(countPx(255, 0, 0) == W * H, "first vertex convention: red %d", countPx(255, 0, 0));
    const uint32_t idx[3] = {1, 2, 0};
    GLuint ib = buffer(GL_ELEMENT_ARRAY_BUFFER, idx, sizeof idx);
    clear();
    G::DrawElements(GL_TRIANGLES, 3, GL_UNSIGNED_INT, nullptr);
    read();
    CHECK(countPx(0, 255, 0) == W * H, "first vertex convention, indexed: green %d", countPx(0, 255, 0));
    // a strip of two triangles over the screen: (0,1,2) provoked by 0, (2,1,3) by 1 under FIRST
    V q4[4] = {{-1, -1, {255, 0, 0, 255}}, {1, -1, {0, 255, 0, 255}}, {-1, 1, {0, 0, 255, 255}}, {1, 1, {255, 255, 0, 255}}};
    G::BindBuffer(GL_ARRAY_BUFFER, bf);
    G::BufferData(GL_ARRAY_BUFFER, sizeof q4, q4, GL_STATIC_DRAW);
    clear();
    G::DrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    read();
    CHECK(countPx(255, 0, 0) + countPx(0, 255, 0) == W * H && countPx(0, 255, 0) > 0 && countPx(255, 0, 0) > 0, "strip under FIRST: red %d green %d",
          countPx(255, 0, 0), countPx(0, 255, 0));
    G::ProvokingVertex(GL_LAST_VERTEX_CONVENTION);
    clear();
    G::DrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    read();
    CHECK(countPx(0, 0, 255) + countPx(255, 255, 0) == W * H && countPx(255, 255, 0) > 0, "strip under LAST: blue %d yellow %d", countPx(0, 0, 255),
          countPx(255, 255, 0));
    G::ProvokingVertex(0x1234);
    CHECK_ERR(GL_INVALID_ENUM);
    G::DeleteBuffers(1, &ib);
    G::DeleteBuffers(1, &bf);
    G::DeleteProgram(pf);
    G::DeleteVertexArrays(1, &v);
    G::DeleteBuffers(1, &b);
    G::DeleteProgram(p);
    G::VertexAttrib4f(1, 0, 0, 0, 1);
}

// glDrawArraysIndirect / glDrawElementsIndirect with base instances, and vertex data M6 converts (GL_FIXED,
// GL_DOUBLE, size GL_BGRA) through the instanced quad layout of testInstanced.
static void testIndirectAndConverted() {
    GLuint p = program("#version 330 core\nlayout(location = 0) in vec2 pos;\nlayout(location = 2) in vec2 ofs;\nlayout(location = 3) in vec4 col;\n"
                       "out vec4 c;\nvoid main() { c = col; gl_Position = vec4(pos + ofs, 0.0, 1.0); }\n",
                       kFsColor);
    const int32_t quad[8] = {0, 0, 0x10000, 0, 0x10000, 0x10000, 0, 0x10000}; // GL_FIXED
    const double ofs[8] = {-1, -1, 0, -1, -1, 0, 0, 0};                         // GL_DOUBLE
    const uint8_t col[16] = {0, 0, 255, 255, 0, 255, 0, 255, 255, 0, 0, 255, 255, 255, 255, 255}; // BGRA: red, green, blue, white
    const uint32_t idx[6] = {0, 1, 2, 0, 2, 3};
    GLuint v = vao();
    GLuint b0 = buffer(GL_ARRAY_BUFFER, quad, sizeof quad), b2 = buffer(GL_ARRAY_BUFFER, ofs, sizeof ofs), b3 = buffer(GL_ARRAY_BUFFER, col, sizeof col);
    attrib(0, b0, 2, GL_FIXED, 0, 0);
    attrib(2, b2, 2, GL_DOUBLE, 0, 0);
    G::VertexAttribDivisor(2, 1);
    G::BindBuffer(GL_ARRAY_BUFFER, b3);
    G::VertexAttribPointer(3, GL_BGRA, GL_UNSIGNED_BYTE, GL_TRUE, 0, nullptr);
    G::EnableVertexAttribArray(3);
    G::VertexAttribDivisor(3, 1);
    GLuint ib = buffer(GL_ELEMENT_ARRAY_BUFFER, idx, sizeof idx);
    G::UseProgram(p);
    clear();
    G::DrawElementsInstanced(GL_TRIANGLES, 6, GL_UNSIGNED_INT, nullptr, 4);
    CHECK_ERR(GL_NO_ERROR);
    read();
    CHECK_PX(10, 10, 255, 0, 0, 255);
    CHECK_PX(50, 10, 0, 255, 0, 255);
    CHECK_PX(10, 50, 0, 0, 255, 255);
    CHECK_PX(50, 50, 255, 255, 255, 255);
    // indirect: elements {6 indices, 2 instances, first 0, base vertex 0, base instance 2}; arrays (fan) {4, 1, 0, 1}
    const uint32_t cmds[9] = {6, 2, 0, 0, 2, 4, 1, 0, 1};
    GLuint db = buffer(GL_DRAW_INDIRECT_BUFFER, cmds, sizeof cmds);
    clear();
    G::DrawElementsIndirect(GL_TRIANGLES, GL_UNSIGNED_INT, nullptr);
    CHECK_ERR(GL_NO_ERROR);
    G::DrawArraysIndirect(GL_TRIANGLE_FAN, (const void *)20);
    CHECK_ERR(GL_NO_ERROR);
    read();
    CHECK_PX(10, 10, 0, 0, 0, 255);
    CHECK_PX(50, 10, 0, 255, 0, 255);
    CHECK_PX(10, 50, 0, 0, 255, 255);
    CHECK_PX(50, 50, 255, 255, 255, 255);
    // the converted stream follows a buffer change
    const double ofs2[8] = {-1, -1, -1, -1, -1, -1, -1, -1};
    G::BindBuffer(GL_ARRAY_BUFFER, b2);
    G::BufferSubData(GL_ARRAY_BUFFER, 0, sizeof ofs2, ofs2);
    clear();
    G::DrawElementsInstanced(GL_TRIANGLES, 6, GL_UNSIGNED_INT, nullptr, 1);
    read();
    CHECK_PX(10, 10, 255, 0, 0, 255);
    CHECK_PX(50, 50, 0, 0, 0, 255);
    // errors (Apple): misaligned, past the end, no indirect buffer, VAO 0
    G::DrawArraysIndirect(GL_TRIANGLES, (const void *)2);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::DrawElementsIndirect(GL_TRIANGLES, GL_UNSIGNED_INT, (const void *)20);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::DrawElementsIndirect(GL_TRIANGLES, GL_FLOAT, nullptr);
    CHECK_ERR(GL_INVALID_ENUM);
    G::BindBuffer(GL_DRAW_INDIRECT_BUFFER, 0);
    G::DrawArraysIndirect(GL_TRIANGLES, nullptr);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::BindBuffer(GL_DRAW_INDIRECT_BUFFER, db);
    G::BindVertexArray(0);
    G::DrawArraysIndirect(GL_TRIANGLES, nullptr);
    CHECK_ERR(GL_INVALID_OPERATION);
    G::BindBuffer(GL_DRAW_INDIRECT_BUFFER, 0);
    G::DeleteVertexArrays(1, &v);
    GLuint bs[5] = {b0, b2, b3, ib, db};
    G::DeleteBuffers(5, bs);
    G::DeleteProgram(p);
    CHECK_ERR(GL_NO_ERROR);
}

int main() {
    @autoreleasepool {
        if (!getenv("VSMETAL_SHADER_CACHE")) setenv("VSMETAL_SHADER_CACHE", "off", 1);
        if (vsm_offscreen_attach(W, H, 24, 8) != 0) {
            fprintf(stderr, "vsm_offscreen_attach failed\n");
            return 1;
        }
        G::GetError();
        printf("test_m6: device %s\n", dev.device.name.UTF8String);
        testFullscreenTriangle();
        testIndexed();
        testInstanced();
        testMissingAttribute();
        testLines();
        testFlat();
        testMultiDraw();
        testTextures();
        testDepthFeedback();
        testUniformBlocks();
        testAnyModDraws();
        testAnyModAttribsProvoking();
        testIndirectAndConverted();
        CHECK_ERR(GL_NO_ERROR);
        if (!getenv("VSM_M6_NO_BENCH")) bench();
        const auto &c = m6::detail::gCounters;
        printf("  counters: draws %llu, sub-draws %llu, skipped (no program %llu, no-op %llu, no pipeline %llu, error %llu, empty %llu); pipeline sets %llu, "
               "vertex buffer sets %llu + offset-only %llu, textures %llu, samplers %llu, uniform buffers %llu; generated lists %llu (%llu indices), "
               "misaligned copies %llu, rotated draws %llu; feedback as-is %llu, pass breaks %llu, retries %llu\n",
               (unsigned long long)c.draws, (unsigned long long)c.subDraws, (unsigned long long)c.skippedNoProgram, (unsigned long long)c.skippedNoOp,
               (unsigned long long)c.skippedNoPipeline, (unsigned long long)c.skippedError, (unsigned long long)c.skippedEmpty, (unsigned long long)c.pipelineSets,
               (unsigned long long)c.vertexBufferSets, (unsigned long long)c.vertexOffsetSets, (unsigned long long)c.textureSets, (unsigned long long)c.samplerSets,
               (unsigned long long)c.uniformBufferSets, (unsigned long long)c.generatedIndexDraws, (unsigned long long)c.generatedIndices,
               (unsigned long long)c.misalignedIndexCopies, (unsigned long long)c.rotatedDraws, (unsigned long long)c.feedbackBindAsIs,
               (unsigned long long)c.feedbackPassBreaks, (unsigned long long)c.passRetries);
        vsm_context_shutdown();
        printf("test_m6: %d checks, %d failures\n", gChecks, gFail);
        return gFail ? 1 : 0;
    }
}
