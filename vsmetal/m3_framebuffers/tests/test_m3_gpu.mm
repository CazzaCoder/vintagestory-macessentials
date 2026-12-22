// M3 GPU-pass tests: demand-driven attachments (a pass attaches only the images its draws
// need, splits when a later draw needs more, learns for the next frame), don't-care loads for a first draw that
// provably overwrites every pixel, and framebuffer 0's depth store decided at the end of the pass. Every case checks
// the pixels, not only the counters: whatever is not attached or not loaded must come out exactly as GL says.
// Real device, offscreen, with the real M1-M7; run with MTL_DEBUG_LAYER=1 MTL_SHADER_VALIDATION=1.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "m3_framebuffers/m3_internal.h"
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

constexpr int W = 64, H = 48;

static GLuint shader(GLenum type, const std::string &src) {
    GLuint s = G::CreateShader(type);
    const GLchar *p = src.c_str();
    GLint len = (GLint)src.size();
    G::ShaderSource(s, 1, &p, &len);
    G::CompileShader(s);
    GLint ok = 0;
    G::GetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) { fprintf(stderr, "compile failed:\n%s\n", src.c_str()); gFail++; }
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
    if (!ok) { fprintf(stderr, "link failed\n"); gFail++; }
    G::DeleteShader(v);
    G::DeleteShader(f);
    return p;
}

// The game's screen-triangle vertex shader, and a quad-from-gl_VertexID one that is not recognised.
static const char *kVsScreen =
    "#version 330 core\nvoid main(void)\n{\n    float x = -1.0 + float((gl_VertexID & 1) << 2);\n"
    "    float y = -1.0 + float((gl_VertexID & 2) << 1);\n    gl_Position = vec4(x, y, 0, 1);\n}\n";
// A smaller triangle (lower-left quarter of the screen), depth z.
static const char *kVsSmall =
    "#version 330 core\nuniform float z;\nvoid main(void)\n{\n    vec2 q = vec2((gl_VertexID & 1) * 2 - 1, (gl_VertexID & 2) - 1) * 0.5 - 0.5;\n"
    "    gl_Position = vec4(q * 2.0 + 0.5, z, 1.0);\n}\n";
static const char *kFsOut0 = "#version 330 core\nuniform vec4 u;\nlayout(location = 0) out vec4 o0;\nvoid main() { o0 = u; }\n";
static const char *kFsOut1 = "#version 330 core\nuniform vec4 u;\nlayout(location = 1) out vec4 o1;\nvoid main() { o1 = u; }\n";
static const char *kFsDiscard =
    "#version 330 core\nuniform vec4 u;\nlayout(location = 0) out vec4 o0;\nvoid main() { if (gl_FragCoord.x < 8.0) discard; o0 = u; }\n";

static GLuint tex(GLenum ifmt, GLenum fmt, GLenum type) {
    GLuint t;
    G::GenTextures(1, &t);
    G::BindTexture(GL_TEXTURE_2D, t);
    G::TexImage2D(GL_TEXTURE_2D, 0, (GLint)ifmt, W, H, 0, fmt, type, nullptr);
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    return t;
}
static std::vector<uint8_t> readColor(GLuint fb, int index) {
    std::vector<uint8_t> px((size_t)W * H * 4);
    G::BindFramebuffer(GL_READ_FRAMEBUFFER, fb);
    G::ReadBuffer(fb ? GL_COLOR_ATTACHMENT0 + (GLenum)index : GL_BACK);
    G::ReadPixels(0, 0, W, H, GL_RGBA, GL_UNSIGNED_BYTE, px.data());
    return px;
}
static int count(const std::vector<uint8_t> &px, int r, int g, int b, int a) {
    int n = 0;
    for (size_t i = 0; i < px.size(); i += 4)
        if (std::abs(px[i] - r) <= 1 && std::abs(px[i + 1] - g) <= 1 && std::abs(px[i + 2] - b) <= 1 && std::abs(px[i + 3] - a) <= 1) n++;
    return n;
}
static void endFrame() {
    // what a swap does for M3 between frames (the replay's swap would also present; offscreen it only commits)
    vsm_swap_buffers(nullptr);
}

struct Fbo { GLuint fb, c0, c1, d; };
static Fbo makeFbo() {
    Fbo f;
    f.c0 = tex(GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE);
    f.c1 = tex(GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE);
    f.d = tex(GL_DEPTH_COMPONENT32F, GL_DEPTH_COMPONENT, GL_FLOAT);
    G::GenFramebuffers(1, &f.fb);
    G::BindFramebuffer(GL_FRAMEBUFFER, f.fb);
    G::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, f.c0, 0);
    G::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT1, GL_TEXTURE_2D, f.c1, 0);
    G::FramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, f.d, 0);
    const GLenum bufs[2] = {GL_COLOR_ATTACHMENT0, GL_COLOR_ATTACHMENT1};
    G::DrawBuffers(2, bufs);
    return f;
}
static void fillBoth(const Fbo &f, float r0, float r1) {
    // contents for the images the next pass may not attach, written by a pass of their own and stored
    G::BindFramebuffer(GL_FRAMEBUFFER, f.fb);
    const float a[4] = {r0, 0, 0, 1}, b[4] = {0, r1, 0, 1}, one = 1.0f;
    G::ClearBufferfv(GL_COLOR, 0, a);
    G::ClearBufferfv(GL_COLOR, 1, b);
    G::ClearBufferfv(GL_DEPTH, 0, &one);
    m3::flushPendingClears(drawFramebuffer());
}

static void testReducedAndSplit() {
    Fbo f = makeFbo();
    GLuint p0 = program(kVsSmall, kFsOut0), p1 = program(kVsSmall, kFsOut1);
    GLuint vao;
    G::GenVertexArrays(1, &vao);
    G::BindVertexArray(vao);
    G::Viewport(0, 0, W, H);
    G::Disable(GL_DEPTH_TEST);
    G::Disable(GL_BLEND);
    for (int frame = 0; frame < 3; frame++) {
        fillBoth(f, 1.0f, 1.0f); // c0 red, c1 green, depth 1
        const uint64_t splits0 = m3::gCounters.splits, reduced0 = m3::gCounters.reducedPasses;
        G::BindFramebuffer(GL_FRAMEBUFFER, f.fb);
        G::UseProgram(p0);
        G::Uniform1f(G::GetUniformLocation(p0, "z"), 0.0f);
        G::Uniform4f(G::GetUniformLocation(p0, "u"), 0, 0, 1, 1);
        G::DrawArrays(GL_TRIANGLES, 0, 3); // writes c0 only, no depth test: c1 and depth need not be attached
        if (frame == 0) {
            CHECK(m3::passLayout().color[1] == MTLPixelFormatInvalid && m3::passLayout().depth == MTLPixelFormatInvalid,
                  "first frame: c1 and depth not attached (c1 %d, depth %d)", (int)m3::passLayout().color[1], (int)m3::passLayout().depth);
        }
        G::UseProgram(p1);
        G::Uniform1f(G::GetUniformLocation(p1, "z"), 0.0f);
        G::Uniform4f(G::GetUniformLocation(p1, "u"), 1, 1, 1, 1);
        G::DrawArrays(GL_TRIANGLES, 0, 3); // writes c1: the first frame splits, later frames attached it from the start
        G::Enable(GL_DEPTH_TEST);
        G::DepthFunc(GL_LESS);
        G::UseProgram(p0);
        G::Uniform1f(G::GetUniformLocation(p0, "z"), 1.5f);  // behind the cleared depth (window z 1.25 > 1: clipped anyway)
        G::Uniform4f(G::GetUniformLocation(p0, "u"), 1, 1, 0, 1);
        G::DrawArrays(GL_TRIANGLES, 0, 3); // depth test on: needs depth
        G::Disable(GL_DEPTH_TEST);
        const uint64_t splits = m3::gCounters.splits - splits0;
        if (frame == 0) CHECK(splits >= 1, "frame 0 splits %llu", (unsigned long long)splits);
        else CHECK(splits == 0, "frame %d: learned, no split (%llu)", frame, (unsigned long long)splits);
        if (frame == 2) CHECK(m3::gCounters.reducedPasses == reduced0, "frame 2: the learned pass attaches everything it uses");
        std::vector<uint8_t> c0 = readColor(f.fb, 0), c1 = readColor(f.fb, 1);
        // the small triangle covers the lower-left half of a quarter: some pixels blue in c0, white in c1, the rest
        // keep the colours the fill pass stored (red, green)
        const int blue = count(c0, 0, 0, 255, 255), red = count(c0, 255, 0, 0, 255), white = count(c1, 255, 255, 255, 255),
                  green = count(c1, 0, 255, 0, 255), yellow = count(c0, 255, 255, 0, 255);
        CHECK(blue > 0 && blue + red == W * H && yellow == 0, "frame %d c0: blue %d red %d yellow %d", frame, blue, red, yellow);
        CHECK(white == blue && white + green == W * H, "frame %d c1: white %d green %d", frame, white, green);
        endFrame();
    }
    G::DeleteProgram(p0);
    G::DeleteProgram(p1);
    G::DeleteVertexArrays(1, &vao);
    G::DeleteFramebuffers(1, &f.fb);
}

static void testClearOfUnattached() {
    Fbo f = makeFbo();
    GLuint p0 = program(kVsSmall, kFsOut0);
    GLuint vao;
    G::GenVertexArrays(1, &vao);
    G::BindVertexArray(vao);
    G::Disable(GL_DEPTH_TEST);
    for (int frame = 0; frame < 2; frame++) {
        fillBoth(f, 1.0f, 1.0f);
        G::BindFramebuffer(GL_FRAMEBUFFER, f.fb);
        G::UseProgram(p0);
        G::Uniform1f(G::GetUniformLocation(p0, "z"), 0.0f);
        G::Uniform4f(G::GetUniformLocation(p0, "u"), 0, 0, 1, 1);
        G::DrawArrays(GL_TRIANGLES, 0, 3);
        const float k[4] = {0, 0, 0.5f, 1};
        G::ClearBufferfv(GL_COLOR, 1, k); // an image the open pass (frame 0) did not attach
        G::DrawArrays(GL_TRIANGLES, 0, 3);
        std::vector<uint8_t> c0 = readColor(f.fb, 0), c1 = readColor(f.fb, 1);
        CHECK(count(c1, 0, 0, 128, 255) == W * H, "frame %d: the clear of c1 reached every pixel (%d)", frame, count(c1, 0, 0, 128, 255));
        CHECK(count(c0, 0, 0, 255, 255) > 0 && count(c0, 0, 0, 255, 255) + count(c0, 255, 0, 0, 255) == W * H, "frame %d: c0 kept", frame);
        endFrame();
    }
    G::DeleteProgram(p0);
    G::DeleteVertexArrays(1, &vao);
    G::DeleteFramebuffers(1, &f.fb);
}

// What a pass attaches follows the last frame: a pass that needed c1 once attaches it the next frame only, and a clear
// waiting on an image the first draw does not need folds into the pass (no clear pass of its own).
static void testFollowsLastFrame() {
    Fbo f = makeFbo();
    GLuint p0 = program(kVsSmall, kFsOut0), p1 = program(kVsSmall, kFsOut1);
    GLuint vao;
    G::GenVertexArrays(1, &vao);
    G::BindVertexArray(vao);
    G::Disable(GL_DEPTH_TEST);
    for (int frame = 0; frame < 4; frame++) {
        fillBoth(f, 1.0f, 1.0f);
        G::BindFramebuffer(GL_FRAMEBUFFER, f.fb);
        G::UseProgram(p0);
        G::Uniform1f(G::GetUniformLocation(p0, "z"), 0.0f);
        G::Uniform4f(G::GetUniformLocation(p0, "u"), 0, 0, 1, 1);
        G::DrawArrays(GL_TRIANGLES, 0, 3);
        const bool c1Attached = m3::passLayout().color[1] != MTLPixelFormatInvalid;
        if (frame == 0) {
            G::UseProgram(p1);
            G::Uniform1f(G::GetUniformLocation(p1, "z"), 0.0f);
            G::Uniform4f(G::GetUniformLocation(p1, "u"), 1, 1, 1, 1);
            G::DrawArrays(GL_TRIANGLES, 0, 3);
        }
        if (frame == 1) CHECK(c1Attached, "frame 1: c1 attached (frame 0 needed it)");
        if (frame == 2) CHECK(!c1Attached, "frame 2: c1 not attached (frame 1 did not need it)");
        std::vector<uint8_t> c1 = readColor(f.fb, 1);
        const int white = count(c1, 255, 255, 255, 255), green = count(c1, 0, 255, 0, 255);
        if (frame == 0) CHECK(white > 0 && white + green == W * H, "frame 0 c1: white %d green %d", white, green);
        else CHECK(green == W * H, "frame %d c1 kept: green %d", frame, green);
        endFrame();
    }
    // a waiting clear of c1 with a first draw that writes c0 only: one pass, both images right
    for (int frame = 0; frame < 2; frame++) {
        fillBoth(f, 1.0f, 1.0f);
        G::BindFramebuffer(GL_FRAMEBUFFER, f.fb);
        const float k[4] = {0, 0, 0.5f, 1};
        G::ClearBufferfv(GL_COLOR, 1, k);
        const uint64_t clearPasses0 = m3::gCounters.clearPasses, begun0 = m3::gCounters.passesBegun;
        G::UseProgram(p0);
        G::Uniform1f(G::GetUniformLocation(p0, "z"), 0.0f);
        G::Uniform4f(G::GetUniformLocation(p0, "u"), 0, 0, 1, 1);
        G::DrawArrays(GL_TRIANGLES, 0, 3);
        std::vector<uint8_t> c0 = readColor(f.fb, 0), c1 = readColor(f.fb, 1);
        CHECK(m3::gCounters.clearPasses == clearPasses0 && m3::gCounters.passesBegun == begun0 + 1,
              "clear folded into the draw's pass (clear passes +%llu, passes +%llu)", (unsigned long long)(m3::gCounters.clearPasses - clearPasses0),
              (unsigned long long)(m3::gCounters.passesBegun - begun0));
        CHECK(count(c1, 0, 0, 128, 255) == W * H, "c1 cleared everywhere (%d)", count(c1, 0, 0, 128, 255));
        CHECK(count(c0, 0, 0, 255, 255) > 0 && count(c0, 0, 0, 255, 255) + count(c0, 255, 0, 0, 255) == W * H, "c0 drawn over the kept red");
        endFrame();
    }
    G::DeleteProgram(p0);
    G::DeleteProgram(p1);
    G::DeleteVertexArrays(1, &vao);
    G::DeleteFramebuffers(1, &f.fb);
}

// A screen-triangle draw that overwrites c0: don't-care load, and every pixel has the draw's colour. Each variation
// that leaves some pixel to the old contents must load.
static void testDontCareLoads() {
    Fbo f = makeFbo();
    GLuint ps = program(kVsScreen, kFsOut0), pd = program(kVsScreen, kFsDiscard);
    GLuint vao;
    G::GenVertexArrays(1, &vao);
    G::BindVertexArray(vao);
    struct Case { const char *what; bool expectDc; int expectDrawn; };
    for (int c = 0; c < 9; c++) {
        fillBoth(f, 1.0f, 1.0f); // c0 red
        G::BindFramebuffer(GL_FRAMEBUFFER, f.fb);
        const GLenum one[1] = {GL_COLOR_ATTACHMENT0};
        G::DrawBuffers(1, one);
        G::Viewport(0, 0, W, H);
        G::Disable(GL_DEPTH_TEST);
        G::Disable(GL_BLEND);
        G::Disable(GL_SCISSOR_TEST);
        G::Disable(GL_CULL_FACE);
        G::ColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
        GLuint p = ps;
        int first = 0, n = 3;
        bool dc = true;
        int drawn = W * H;
        const char *what = "plain";
        switch (c) {
        case 0: break;
        case 1: what = "blend"; G::Enable(GL_BLEND); G::BlendFunc(GL_ZERO, GL_ONE); dc = false; drawn = 0; break;
        case 2: what = "scissor"; G::Enable(GL_SCISSOR_TEST); G::Scissor(0, 0, W / 2, H); dc = false; drawn = W * H / 2; break;
        case 3: what = "viewport"; G::Viewport(0, 0, W, H / 2); dc = false; drawn = W * H / 2; break;
        case 4: what = "colour mask"; G::ColorMask(GL_FALSE, GL_TRUE, GL_TRUE, GL_TRUE); dc = false; drawn = -1; break;
        case 5: what = "discard"; p = pd; dc = false; drawn = (W - 8) * H; break;
        case 6: what = "cull front"; G::Enable(GL_CULL_FACE); G::CullFace(GL_FRONT); dc = false; drawn = 0; break;
        case 7: what = "first 1"; first = 1; dc = false; drawn = -1; break;
        case 8: what = "depth test with a depth image"; {
            const GLenum two[2] = {GL_COLOR_ATTACHMENT0, GL_NONE};
            G::DrawBuffers(2, two);
            G::Enable(GL_DEPTH_TEST); G::DepthFunc(GL_ALWAYS); dc = false; drawn = W * H; } break;
        }
        G::UseProgram(p);
        G::Uniform4f(G::GetUniformLocation(p, "u"), 0, 0, 1, 1);
        const uint64_t dc0 = m3::gCounters.dontCareLoads;
        G::DrawArrays(GL_TRIANGLES, first, n);
        const bool gotDc = m3::gCounters.dontCareLoads != dc0;
        CHECK(gotDc == dc, "%s: don't-care load %d, expected %d", what, gotDc ? 1 : 0, dc ? 1 : 0);
        G::Disable(GL_SCISSOR_TEST);
        G::Disable(GL_CULL_FACE);
        G::Disable(GL_BLEND);
        G::ColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
        std::vector<uint8_t> c0 = readColor(f.fb, 0);
        const int blue = count(c0, 0, 0, 255, 255), red = count(c0, 255, 0, 0, 255);
        if (drawn >= 0) CHECK(blue == drawn && red == W * H - drawn, "%s: blue %d red %d, expected %d drawn", what, blue, red, drawn);
        else if (c == 4) CHECK(count(c0, 255, 0, 255, 255) == W * H, "%s: red kept, blue written everywhere (%d)", what, count(c0, 255, 0, 255, 255));
        else CHECK(blue + red == W * H && red > 0, "%s: blue %d red %d", what, blue, red);
        endFrame();
    }
    const GLenum both[2] = {GL_COLOR_ATTACHMENT0, GL_COLOR_ATTACHMENT1};
    G::BindFramebuffer(GL_FRAMEBUFFER, f.fb);
    G::DrawBuffers(2, both);
    G::Disable(GL_DEPTH_TEST);
    G::DeleteProgram(ps);
    G::DeleteProgram(pd);
    G::DeleteVertexArrays(1, &vao);
    G::DeleteFramebuffers(1, &f.fb);
}

// Framebuffer 0's depth is kept across a switch to an FBO and back in the same frame (store when the pass does not
// end with the present).
static void testDefaultDepthKept() {
    Fbo f = makeFbo();
    GLuint p0 = program(kVsScreen, kFsOut0);
    GLuint vao;
    G::GenVertexArrays(1, &vao);
    G::BindVertexArray(vao);
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    G::Viewport(0, 0, W, H);
    G::ClearColor(0, 0, 0, 1);
    G::Clear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
    G::Enable(GL_DEPTH_TEST);
    G::DepthFunc(GL_ALWAYS);
    G::DepthMask(GL_TRUE);
    G::UseProgram(p0);
    G::Uniform4f(G::GetUniformLocation(p0, "u"), 0, 1, 0, 1);
    G::DrawArrays(GL_TRIANGLES, 0, 3); // depth 0.5 everywhere, green
    G::BindFramebuffer(GL_FRAMEBUFFER, f.fb);
    G::Disable(GL_DEPTH_TEST);
    G::Uniform4f(G::GetUniformLocation(p0, "u"), 1, 1, 1, 1);
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    G::Enable(GL_DEPTH_TEST);
    G::DepthFunc(GL_LESS); // 0.5 < 0.5 fails: nothing drawn if the depth was kept
    G::Uniform4f(G::GetUniformLocation(p0, "u"), 1, 0, 0, 1);
    G::DrawArrays(GL_TRIANGLES, 0, 3);
    std::vector<uint8_t> px = readColor(0, 0);
    CHECK(count(px, 0, 255, 0, 255) == W * H, "framebuffer 0 depth kept across an FBO pass: green %d red %d", count(px, 0, 255, 0, 255),
          count(px, 255, 0, 0, 255));
    G::Disable(GL_DEPTH_TEST);
    G::DepthFunc(GL_LESS);
    endFrame();
    G::DeleteProgram(p0);
    G::DeleteVertexArrays(1, &vao);
    G::DeleteFramebuffers(1, &f.fb);
}

int main() {
    @autoreleasepool {
        if (!getenv("VSMETAL_SHADER_CACHE")) setenv("VSMETAL_SHADER_CACHE", "off", 1);
        setenv("MTL_DEBUG_LAYER", "1", 0);
        setenv("MTL_SHADER_VALIDATION", "1", 0);
        setenv("MTL_DEBUG_LAYER_ERROR_MODE", "assert", 0);
        if (vsm_offscreen_attach(W, H, 24, 8) != 0) { fprintf(stderr, "vsm_offscreen_attach failed\n"); return 1; }
        G::GetError();
        testReducedAndSplit();
        testClearOfUnattached();
        testFollowsLastFrame();
        testDontCareLoads();
        testDefaultDepthKept();
        GLenum e = G::GetError();
        CHECK(e == GL_NO_ERROR, "GL error 0x%x", e);
        const auto &c = m3::gCounters;
        printf("test_m3_gpu: %d checks, %d failures (reduced passes %llu, images not attached %llu, splits %llu, don't-care loads %llu)\n", gChecks,
               gFail, (unsigned long long)c.reducedPasses, (unsigned long long)c.imagesNotAttached, (unsigned long long)c.splits,
               (unsigned long long)c.dontCareLoads);
    }
    return gFail ? 1 : 0;
}
