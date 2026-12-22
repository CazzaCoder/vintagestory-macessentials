// varying trim (translator VSM_LINK_TRIM_VARYINGS, M4 binds the vertex block to the fragment stage): the same
// draws through the same program linked with and without the trim must give bit-identical pixels. Covers both rules:
// an output that copies a uniform (changed between draws inside one pass, so the fragment-side binding must follow it)
// and a float4 output whose fourth component the fragment stage never reads. Perspective-correct interpolation (random
// clip w), RGBA32F target read back as floats, compared bit for bit. Real device, offscreen, real M1-M7.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "m4_shaders/m4_internal.h"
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

constexpr int W = 256, H = 192;

static GLuint shader(GLenum type, const char *src) {
    GLuint s = G::CreateShader(type);
    GLint len = (GLint)strlen(src);
    G::ShaderSource(s, 1, &src, &len);
    G::CompileShader(s);
    GLint ok = 0;
    G::GetShaderiv(s, GL_COMPILE_STATUS, &ok);
    CHECK(ok, "compile");
    return s;
}
static GLuint program(const char *vs, const char *fs) {
    GLuint v = shader(GL_VERTEX_SHADER, vs), f = shader(GL_FRAGMENT_SHADER, fs);
    GLuint p = G::CreateProgram();
    G::AttachShader(p, v);
    G::AttachShader(p, f);
    G::LinkProgram(p);
    GLint ok = 0;
    G::GetProgramiv(p, GL_LINK_STATUS, &ok);
    CHECK(ok, "link");
    G::DeleteShader(v);
    G::DeleteShader(f);
    return p;
}

// Perspective triangles from an attribute stream; fogc copies a uniform; wp is a float4 whose .w is never read.
static const char *kVs =
    "#version 330 core\n"
    "layout(location = 0) in vec4 pos;\n"
    "layout(location = 1) in vec4 val;\n"
    "uniform vec4 fogIn;\n"
    "uniform mat4 m;\n"
    "out vec4 fogc;\n"
    "out vec4 wp;\n"
    "out float s;\n"
    "void main() {\n"
    "    fogc = fogIn;\n"
    "    wp = m * val;\n"
    "    s = val.x * 3.0 - val.y;\n"
    "    gl_Position = pos;\n"
    "}\n";
static const char *kFs =
    "#version 330 core\n"
    "in vec4 fogc;\n"
    "in vec4 wp;\n"
    "in float s;\n"
    "layout(location = 0) out vec4 o;\n"
    "void main() { o = vec4(fogc.x + wp.x, fogc.y * wp.y, fogc.z - wp.z, fogc.w + s); }\n";

static float rnd() { return (float)rand() / (float)RAND_MAX; }

static std::vector<float> render(GLuint prog, GLuint vao, int tris) {
    GLuint t, fb;
    G::GenTextures(1, &t);
    G::BindTexture(GL_TEXTURE_2D, t);
    G::TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA32F, W, H, 0, GL_RGBA, GL_FLOAT, nullptr);
    G::GenFramebuffers(1, &fb);
    G::BindFramebuffer(GL_FRAMEBUFFER, fb);
    G::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, t, 0);
    G::Viewport(0, 0, W, H);
    G::ClearColor(-7, -7, -7, -7);
    G::Clear(GL_COLOR_BUFFER_BIT);
    G::UseProgram(prog);
    G::BindVertexArray(vao);
    const GLint lf = G::GetUniformLocation(prog, "fogIn"), lm = G::GetUniformLocation(prog, "m");
    const float mat[16] = {1.5f, 0.2f, 0, 0, -0.3f, 0.9f, 0.1f, 0, 0.05f, 0, 1.1f, 0, 0.3f, -0.2f, 0.7f, 1};
    G::UniformMatrix4fv(lm, 1, GL_FALSE, mat);
    for (int k = 0; k < tris; k++) {   // one draw per triangle, a new fog colour each: the mirrored block must follow
        const float c[4] = {0.11f * (k % 7), 0.4235f + 0.01f * k, 1.0f / (k + 3), 0.75f};
        G::Uniform4fv(lf, 1, c);
        G::DrawArrays(GL_TRIANGLES, k * 3, 3);
    }
    std::vector<float> px((size_t)W * H * 4);
    G::ReadPixels(0, 0, W, H, GL_RGBA, GL_FLOAT, px.data());
    G::DeleteFramebuffers(1, &fb);
    G::DeleteTextures(1, &t);
    return px;
}

int main() {
    @autoreleasepool {
        setenv("VSMETAL_SHADER_CACHE", "off", 1);
        setenv("MTL_DEBUG_LAYER", "1", 0);
        setenv("MTL_SHADER_VALIDATION", "1", 0);
        setenv("MTL_DEBUG_LAYER_ERROR_MODE", "assert", 0);
        if (vsm_offscreen_attach(W, H, 24, 8) != 0) { fprintf(stderr, "vsm_offscreen_attach failed\n"); return 1; }
        G::GetError();
        const int T = 48;
        std::vector<float> data((size_t)T * 3 * 8);
        srand(11);
        for (int i = 0; i < T * 3; i++) {
            float w = 0.3f + 4.0f * rnd();
            float *v = &data[(size_t)i * 8];
            v[0] = (rnd() * 2.2f - 1.1f) * w; v[1] = (rnd() * 2.2f - 1.1f) * w; v[2] = 0.3f * w; v[3] = w;
            v[4] = rnd() * 4 - 2; v[5] = rnd(); v[6] = rnd() * 10; v[7] = 1.0f;
        }
        GLuint vao, vbo;
        G::GenVertexArrays(1, &vao);
        G::BindVertexArray(vao);
        G::GenBuffers(1, &vbo);
        G::BindBuffer(GL_ARRAY_BUFFER, vbo);
        G::BufferData(GL_ARRAY_BUFFER, (GLsizeiptr)(data.size() * 4), data.data(), GL_STATIC_DRAW);
        G::EnableVertexAttribArray(0);
        G::VertexAttribPointer(0, 4, GL_FLOAT, GL_FALSE, 32, (const void *)0);
        G::EnableVertexAttribArray(1);
        G::VertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 32, (const void *)16);

        unsetenv("VSMETAL_TRIM_VARYINGS");
        setenv("VSMETAL_TRIM_VARYINGS", "0", 1);
        m4i::reloadTrimSetting();
        GLuint pOff = program(kVs, kFs);
        setenv("VSMETAL_TRIM_VARYINGS", "1", 1);
        m4i::reloadTrimSetting();
        GLuint pOn = program(kVs, kFs);
        const m4i::Exec *eOn = m4::execForTesting(g.programs.get(pOn));
        const m4i::Exec *eOff = m4::execForTesting(g.programs.get(pOff));
        CHECK(eOn && (eOn->r->flags & VSM_PROG_FS_READS_VS_BLOCK), "trimmed program reads the vertex block");
        CHECK(eOff && !(eOff->r->flags & VSM_PROG_FS_READS_VS_BLOCK), "untrimmed program does not");
        if (eOn) {
            size_t n = 0;
            const char *msl = vsm_program_msl(eOn->prog->p, VSM_STAGE_VERTEX, &n);
            std::string v(msl ? msl : "", n);
            CHECK(v.find("float3 wp [[user(") != std::string::npos, "wp narrowed to float3");
            CHECK(v.find("fogc [[user(") == std::string::npos, "fogc no longer a vertex output");
        }
        std::vector<float> a = render(pOff, vao, T), b = render(pOn, vao, T);
        size_t written = 0, differ = 0;
        for (size_t i = 0; i < a.size(); i += 4) {
            if (a[i] == -7) continue;
            written++;
            if (memcmp(&a[i], &b[i], 16)) differ++;
        }
        CHECK(written > (size_t)W * H / 4, "most of the target was drawn (%zu px)", written);
        CHECK(differ == 0, "%zu of %zu pixels differ between trim on and off", differ, written);
        CHECK(G::GetError() == GL_NO_ERROR, "no GL error");
        printf("test_trim: %zu pixels compared, %zu differ\n", written, differ);
    }
    printf("test_trim: %d checks, %d failures\n", gChecks, gFail);
    return gFail ? 1 : 0;
}
