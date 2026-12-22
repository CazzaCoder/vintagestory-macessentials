// "Mod-style" end-to-end test of the any-mod pass. One scene, written once against a
// table of GL function pointers, is run twice in this process:
//   - through Apple's OpenGL (OpenGL.framework, a CGL 4.1 core context with no window; the game's framebuffer is
//     stood in for by an FBO with an RGBA8 colour and DEPTH24_STENCIL8 renderbuffer), and
//   - through libvsmetal.dylib (vsm_get_proc_address, an offscreen context; the game's framebuffer is framebuffer 0).
// The scene is what a rendering mod does with raw GL, beside the game: a second program renders a small 3D scene into
// its own FBO (texture colour, renderbuffer depth) using instanced, ranged, base-vertex and multi draws, a current
// vertex attribute and glProgramUniform*; draws an immediate-mode GUI into the game's framebuffer from a streaming
// vertex buffer (orphaning glBufferData, glMapBufferRange, glMapBuffer, glBufferSubData) with blending, scissor and
// a texture atlas; then post-processes with glBlitFramebuffer (NEAREST and LINEAR) and a fullscreen pass sampling the
// FBO's texture. The two images are compared pixel for pixel.
//   usage: test_mod_e2e <path to libvsmetal.dylib>
// Both libraries are opened with dlopen: vsmetal exports vsm_gl* names, so its symbols never meet Apple's gl*.
#define GL_SILENCE_DEPRECATION
#include <OpenGL/gl3.h>
#include <OpenGL/OpenGL.h>
#include <dlfcn.h>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#define GL_LIST(X)                                                                                                   \
    X(glGetError) X(glViewport) X(glClearColor) X(glClearDepth) X(glClear) X(glEnable) X(glDisable) X(glDepthFunc)   \
    X(glBlendFunc) X(glBlendFuncSeparate) X(glScissor) X(glCreateShader) X(glShaderSource) X(glCompileShader)        \
    X(glGetShaderiv) X(glGetShaderInfoLog) X(glCreateProgram) X(glAttachShader) X(glLinkProgram) X(glGetProgramiv)   \
    X(glGetProgramInfoLog) X(glUseProgram) X(glDeleteShader) X(glDeleteProgram) X(glGetUniformLocation)              \
    X(glUniform1i) X(glUniform1f) X(glUniform2f) X(glUniform2i) X(glProgramUniformMatrix4fv) X(glProgramUniform4f)   \
    X(glGenBuffers) X(glBindBuffer) X(glBufferData) X(glBufferSubData) X(glMapBufferRange) X(glMapBuffer)            \
    X(glUnmapBuffer) X(glDeleteBuffers) X(glGenVertexArrays) X(glBindVertexArray) X(glDeleteVertexArrays)            \
    X(glVertexAttribPointer) X(glEnableVertexAttribArray) X(glDisableVertexAttribArray) X(glVertexAttrib4f)          \
    X(glVertexAttribDivisor) X(glDrawArrays) X(glDrawArraysInstanced) X(glDrawElementsInstancedBaseVertex)           \
    X(glDrawRangeElements) X(glMultiDrawArrays) X(glGenTextures) X(glBindTexture) X(glTexImage2D) X(glTexSubImage2D) \
    X(glTexParameteri) X(glActiveTexture) X(glDeleteTextures) X(glGenFramebuffers) X(glBindFramebuffer)              \
    X(glFramebufferTexture2D) X(glFramebufferRenderbuffer) X(glCheckFramebufferStatus) X(glDeleteFramebuffers)       \
    X(glGenRenderbuffers) X(glBindRenderbuffer) X(glRenderbufferStorage) X(glDeleteRenderbuffers)                    \
    X(glBlitFramebuffer) X(glReadPixels) X(glPixelStorei) X(glFinish) X(glColorMaski) X(glBlendColor)               \
    ANY2_LIST(X)
// Functions the scenes (second any-mod pass) add.
#define ANY2_LIST(X) X(glPointSize) X(glPointParameteri) X(glTexParameteriv) X(glGenerateMipmap) X(glUniform4f) X(glUniform1ui)             \
    X(glClearBufferiv) X(glClearBufferuiv) X(glGetTexImage) X(glDrawBuffers) X(glReadBuffer) X(glGetFramebufferAttachmentParameteriv) X(glUniform4ui)       \
    X(glStencilFunc) X(glStencilOp) X(glClearStencil) X(glStencilMask) X(glClearBufferfv) X(glVertexAttribLPointer) X(glVertexAttribL1d)    \
    X(glVertexAttribL4d) X(glGetVertexAttribLdv) X(glGetVertexAttribiv) X(glVertexAttribIPointer) X(glDrawArraysIndirect)                     \
    X(glDrawElementsIndirect) X(glGetIntegerv) X(glPrimitiveRestartIndex) X(glLogicOp) X(glClampColor) X(glUniform4fv) X(glUniform4i)  \
    X(glRenderbufferStorageMultisample) X(glTexImage2DMultisample) X(glGetMultisamplefv) X(glUniform2fv) X(glGetTexLevelParameteriv)

struct GLT {
#define X(n) decltype(&::n) n;
    GL_LIST(X)
#undef X
};

static bool load(GLT *t, void *(*get)(const char *)) {
#define X(n)                                                                                                         \
    t->n = (decltype(&::n))get(#n);                                                                                  \
    if (!t->n) { printf("missing %s\n", #n); return false; }
    GL_LIST(X)
#undef X
    return true;
}

constexpr int S = 128; // the game's framebuffer
constexpr int M = 64;  // the mod's FBO

static int failures = 0, checks = 0;
#define CHECK(c, ...)                                                                                                \
    do {                                                                                                             \
        checks++;                                                                                                    \
        if (!(c)) { failures++; printf("FAIL line %d: %s: ", __LINE__, #c); printf("" __VA_ARGS__); printf("\n"); } \
    } while (0)

static GLuint shader(const GLT &T, GLenum type, const char *src) {
    GLuint s = T.glCreateShader(type);
    T.glShaderSource(s, 1, &src, nullptr);
    T.glCompileShader(s);
    GLint ok = 0;
    T.glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        char log[2048];
        T.glGetShaderInfoLog(s, sizeof log, nullptr, log);
        printf("compile failed: %s\n", log);
        failures++;
    }
    return s;
}
static GLuint program(const GLT &T, const char *vs, const char *fs) {
    GLuint v = shader(T, GL_VERTEX_SHADER, vs), f = shader(T, GL_FRAGMENT_SHADER, fs), p = T.glCreateProgram();
    T.glAttachShader(p, v);
    T.glAttachShader(p, f);
    T.glLinkProgram(p);
    GLint ok = 0;
    T.glGetProgramiv(p, GL_LINK_STATUS, &ok);
    if (!ok) {
        char log[2048];
        T.glGetProgramInfoLog(p, sizeof log, nullptr, log);
        printf("link failed: %s\n", log);
        failures++;
    }
    T.glDeleteShader(v);
    T.glDeleteShader(f);
    return p;
}

static const char *kGameVS = "#version 330 core\nlayout(location = 0) in vec2 pos;\nlayout(location = 1) in vec3 col;\nout vec3 c;\n"
                             "void main() { c = col; gl_Position = vec4(pos, 0.5, 1.0); }\n";
static const char *kGameFS = "#version 330 core\nin vec3 c;\nout vec4 o;\nvoid main() { o = vec4(c, 1.0); }\n";

static const char *kModVS = "#version 330 core\nlayout(location = 0) in vec3 pos;\nlayout(location = 1) in vec4 col;\nlayout(location = 2) in vec2 ofs;\n"
                            "uniform mat4 uMvp;\nout vec4 c;\n"
                            "void main() { c = col; gl_Position = uMvp * vec4(pos + vec3(ofs, 0.0), 1.0); }\n";
static const char *kModFS = "#version 330 core\nin vec4 c;\nuniform vec4 uTint;\nout vec4 o;\nvoid main() { o = c * uTint; }\n";

static const char *kGuiVS = "#version 330 core\nlayout(location = 0) in vec2 pos;\nlayout(location = 1) in vec2 uv;\nlayout(location = 2) in vec4 col;\n"
                            "uniform vec2 uScreen;\nout vec2 t;\nout vec4 c;\n"
                            "void main() { t = uv; c = col; gl_Position = vec4(pos / uScreen * 2.0 - 1.0, 0.0, 1.0); }\n";
static const char *kGuiFS = "#version 330 core\nin vec2 t;\nin vec4 c;\nuniform sampler2D atlas;\nout vec4 o;\n"
                            "void main() { o = vec4(c.rgb, c.a * texture(atlas, t).r); }\n";

static const char *kPostVS = "#version 330 core\nout vec2 uv;\nvoid main() { vec2 q = vec2((gl_VertexID & 1) * 4 - 1, (gl_VertexID & 2) * 2 - 1);"
                             " uv = q * 0.5 + 0.5; gl_Position = vec4(q, 0.0, 1.0); }\n";
static const char *kPostFS = "#version 330 core\nin vec2 uv;\nuniform sampler2D src;\nuniform float uAmount;\nuniform ivec2 uInvert;\nout vec4 o;\n"
                             "void main() { vec3 s = texture(src, uv).rgb; if (uInvert.x == 1) s = 1.0 - s; o = vec4(s * uAmount, 0.5); }\n";

struct GuiV { float x, y, u, v; uint8_t c[4]; };
static void guiQuad(std::vector<GuiV> &out, float x0, float y0, float x1, float y1, float u0, float v0, float u1, float v1, const uint8_t c[4]) {
    GuiV a{x0, y0, u0, v0, {c[0], c[1], c[2], c[3]}}, b{x1, y0, u1, v0, {c[0], c[1], c[2], c[3]}};
    GuiV d{x0, y1, u0, v1, {c[0], c[1], c[2], c[3]}}, e{x1, y1, u1, v1, {c[0], c[1], c[2], c[3]}};
    out.insert(out.end(), {a, b, e, a, e, d});
}

// The scene. `gameFb`: the framebuffer the game renders to (0 on vsmetal, the stand-in FBO on Apple's GL).
static std::vector<uint8_t> scene(const GLT &T, GLuint gameFb) {
    // ---- the game's frame (a stand-in: clear and a few triangles with depth)
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    T.glViewport(0, 0, S, S);
    T.glClearColor(0.1f, 0.2f, 0.3f, 1.0f);
    T.glClearDepth(1.0);
    T.glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
    T.glEnable(GL_DEPTH_TEST);
    T.glDepthFunc(GL_LESS);
    GLuint gameProg = program(T, kGameVS, kGameFS);
    GLuint vaoGame, vboGame;
    T.glGenVertexArrays(1, &vaoGame);
    T.glBindVertexArray(vaoGame);
    const float gameTri[] = {-0.9f, -0.9f, 0.9f, 0.6f, 0.2f, 0.9f, -0.9f, 0.2f, 0.8f, 0.3f, 0.0f, 0.9f, 0.3f, 0.3f, 0.9f,
                             -0.2f, 0.1f, 0.7f, 0.7f, 0.7f, 0.95f, 0.95f, 0.1f, 0.1f, 0.1f, 0.3f, 0.95f, 0.5f, 0.5f, 0.5f};
    T.glGenBuffers(1, &vboGame);
    T.glBindBuffer(GL_ARRAY_BUFFER, vboGame);
    T.glBufferData(GL_ARRAY_BUFFER, sizeof gameTri, gameTri, GL_STATIC_DRAW);
    T.glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 20, (const void *)0);
    T.glVertexAttribPointer(1, 3, GL_FLOAT, GL_FALSE, 20, (const void *)8);
    T.glEnableVertexAttribArray(0);
    T.glEnableVertexAttribArray(1);
    T.glUseProgram(gameProg);
    T.glDrawArrays(GL_TRIANGLES, 0, 6);
    T.glDisable(GL_DEPTH_TEST);

    // ---- the mod's FBO: texture colour, renderbuffer depth
    GLuint modTex, modDepth, modFb;
    T.glGenTextures(1, &modTex);
    T.glActiveTexture(GL_TEXTURE0);
    T.glBindTexture(GL_TEXTURE_2D, modTex);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, M, M, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    T.glGenRenderbuffers(1, &modDepth);
    T.glBindRenderbuffer(GL_RENDERBUFFER, modDepth);
    T.glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH_COMPONENT24, M, M);
    T.glGenFramebuffers(1, &modFb);
    T.glBindFramebuffer(GL_FRAMEBUFFER, modFb);
    T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, modTex, 0);
    T.glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, modDepth);
    CHECK(T.glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE, "mod FBO incomplete");
    T.glViewport(0, 0, M, M);
    T.glClearColor(0, 0, 0, 0);
    T.glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
    T.glEnable(GL_DEPTH_TEST);
    GLuint modProg = program(T, kModVS, kModFS);
    // an orthographic matrix (column-major), set without the program current
    const float mvp[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
    T.glProgramUniformMatrix4fv(modProg, T.glGetUniformLocation(modProg, "uMvp"), 1, GL_FALSE, mvp);
    T.glProgramUniform4f(modProg, T.glGetUniformLocation(modProg, "uTint"), 1.0f, 1.0f, 1.0f, 1.0f);
    T.glUseProgram(modProg);
    GLuint vaoMod, vboMod, iboMod, vboOfs;
    T.glGenVertexArrays(1, &vaoMod);
    T.glBindVertexArray(vaoMod);
    struct MV { float x, y, z; uint8_t c[4]; };
    const MV mv[] = {
        // quad 0 (z 0.5) red, as two triangles via indices
        {-0.8f, -0.8f, 0.5f, {255, 0, 0, 255}}, {0.4f, -0.8f, 0.5f, {255, 0, 0, 255}}, {0.4f, 0.4f, 0.5f, {255, 64, 0, 255}}, {-0.8f, 0.4f, 0.5f, {255, 0, 64, 255}},
        // quad 1 (z 0.2, in front) green, partly over quad 0
        {-0.2f, -0.2f, 0.2f, {0, 255, 0, 255}}, {0.8f, -0.2f, 0.2f, {0, 200, 50, 255}}, {0.8f, 0.8f, 0.2f, {0, 255, 0, 255}}, {-0.2f, 0.8f, 0.2f, {50, 255, 0, 255}},
        // a small triangle for the instanced draw
        {-0.95f, 0.6f, 0.1f, {255, 255, 0, 255}}, {-0.75f, 0.6f, 0.1f, {255, 255, 0, 255}}, {-0.85f, 0.9f, 0.1f, {255, 128, 0, 255}},
        // two strips for glMultiDrawArrays
        {0.5f, -0.95f, 0.05f, {0, 128, 255, 255}}, {0.95f, -0.95f, 0.05f, {0, 128, 255, 255}}, {0.5f, -0.6f, 0.05f, {0, 128, 255, 255}}, {0.95f, -0.6f, 0.05f, {0, 0, 255, 255}},
        {-0.95f, -0.95f, 0.05f, {255, 0, 255, 255}}, {-0.6f, -0.95f, 0.05f, {255, 0, 255, 255}}, {-0.95f, -0.6f, 0.05f, {255, 0, 255, 255}},
    };
    T.glGenBuffers(1, &vboMod);
    T.glBindBuffer(GL_ARRAY_BUFFER, vboMod);
    T.glBufferData(GL_ARRAY_BUFFER, sizeof mv, mv, GL_STATIC_DRAW);
    T.glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, sizeof(MV), (const void *)0);
    T.glVertexAttribPointer(1, 4, GL_UNSIGNED_BYTE, GL_TRUE, sizeof(MV), (const void *)12);
    T.glEnableVertexAttribArray(0);
    T.glEnableVertexAttribArray(1);
    const float ofs[] = {0.0f, 0.0f, 0.25f, 0.0f, 0.5f, -0.1f};
    T.glGenBuffers(1, &vboOfs);
    T.glBindBuffer(GL_ARRAY_BUFFER, vboOfs);
    T.glBufferData(GL_ARRAY_BUFFER, sizeof ofs, ofs, GL_STATIC_DRAW);
    T.glVertexAttribPointer(2, 2, GL_FLOAT, GL_FALSE, 0, nullptr);
    T.glVertexAttribDivisor(2, 1);
    const uint16_t idx[] = {0, 1, 2, 0, 2, 3, 0, 1, 2};
    T.glGenBuffers(1, &iboMod);
    T.glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, iboMod);
    T.glBufferData(GL_ELEMENT_ARRAY_BUFFER, sizeof idx, idx, GL_STATIC_DRAW);
    // offsets off (current value 0, 0, 0, 1 of a disabled array) for the first draws
    T.glDisableVertexAttribArray(2);
    T.glVertexAttrib4f(2, 0, 0, 0, 1);
    T.glDrawRangeElements(GL_TRIANGLES, 0, 3, 6, GL_UNSIGNED_SHORT, nullptr);           // quad 0
    // quad 1 with its colour array disabled: the current value colours it
    T.glDisableVertexAttribArray(1);
    T.glVertexAttrib4f(1, 0.25f, 0.75f, 0.5f, 1.0f);
    T.glDrawElementsInstancedBaseVertex(GL_TRIANGLES, 6, GL_UNSIGNED_SHORT, nullptr, 1, 4); // quad 1 (vertices 4..7)
    T.glEnableVertexAttribArray(1);
    // the small triangle three times, offset per instance
    T.glEnableVertexAttribArray(2);
    T.glDrawArraysInstanced(GL_TRIANGLES, 8, 3, 3);
    T.glDisableVertexAttribArray(2);
    const GLint firsts[2] = {11, 15};
    const GLsizei counts[2] = {4, 3};
    T.glMultiDrawArrays(GL_TRIANGLE_STRIP, firsts, counts, 2);
    T.glDisable(GL_DEPTH_TEST);

    // ---- an immediate-mode GUI into the game's framebuffer
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    T.glViewport(0, 0, S, S);
    GLuint guiProg = program(T, kGuiVS, kGuiFS);
    T.glUseProgram(guiProg);
    T.glUniform2f(T.glGetUniformLocation(guiProg, "uScreen"), (float)S, (float)S);
    T.glUniform1i(T.glGetUniformLocation(guiProg, "atlas"), 1);
    GLuint atlas;
    T.glGenTextures(1, &atlas);
    T.glActiveTexture(GL_TEXTURE1);
    T.glBindTexture(GL_TEXTURE_2D, atlas);
    T.glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_R8, 16, 16, 0, GL_RED, GL_UNSIGNED_BYTE, nullptr);
    uint8_t glyphs[16 * 16];
    for (int y = 0; y < 16; y++)
        for (int x = 0; x < 16; x++) glyphs[y * 16 + x] = (x < 8) ? 255 : (((x ^ y) & 1) ? 255 : 0); // left half solid, right half checker
    T.glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 16, 16, GL_RED, GL_UNSIGNED_BYTE, glyphs);
    T.glPixelStorei(GL_UNPACK_ALIGNMENT, 4);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    T.glActiveTexture(GL_TEXTURE0);
    GLuint vaoGui, vboGui;
    T.glGenVertexArrays(1, &vaoGui);
    T.glBindVertexArray(vaoGui);
    T.glGenBuffers(1, &vboGui);
    T.glBindBuffer(GL_ARRAY_BUFFER, vboGui);
    T.glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, sizeof(GuiV), (const void *)0);
    T.glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, sizeof(GuiV), (const void *)8);
    T.glVertexAttribPointer(2, 4, GL_UNSIGNED_BYTE, GL_TRUE, sizeof(GuiV), (const void *)16);
    T.glEnableVertexAttribArray(0);
    T.glEnableVertexAttribArray(1);
    T.glEnableVertexAttribArray(2);
    T.glEnable(GL_BLEND);
    T.glBlendFuncSeparate(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA, GL_ONE, GL_ONE_MINUS_SRC_ALPHA);
    // widget 1: a panel and "text" (atlas glyphs), streamed with orphaning + glMapBufferRange
    {
        std::vector<GuiV> v;
        const uint8_t panel[4] = {20, 20, 40, 200}, text[4] = {255, 230, 120, 255};
        guiQuad(v, 4, 70, 60, 120, 0.0f, 0.0f, 0.25f, 0.25f, panel); // the solid part of the atlas
        for (int i = 0; i < 5; i++) guiQuad(v, 8.0f + i * 10, 80, 16.0f + i * 10, 96, 0.5f, 0.0f, 1.0f, 1.0f, text);
        T.glBufferData(GL_ARRAY_BUFFER, (GLsizeiptr)(v.size() * sizeof(GuiV)), nullptr, GL_STREAM_DRAW);
        void *p = T.glMapBufferRange(GL_ARRAY_BUFFER, 0, (GLsizeiptr)(v.size() * sizeof(GuiV)), GL_MAP_WRITE_BIT | GL_MAP_INVALIDATE_BUFFER_BIT);
        if (p) memcpy(p, v.data(), v.size() * sizeof(GuiV));
        T.glUnmapBuffer(GL_ARRAY_BUFFER);
        T.glEnable(GL_SCISSOR_TEST);
        T.glScissor(4, 70, 50, 46); // clips the panel's right edge and top
        T.glDrawArrays(GL_TRIANGLES, 0, (GLsizei)v.size());
        T.glDisable(GL_SCISSOR_TEST);
    }
    // widget 2: a translucent bar, written with glMapBuffer then patched with glBufferSubData
    {
        std::vector<GuiV> v;
        const uint8_t bar[4] = {200, 60, 60, 128};
        guiQuad(v, 70, 100, 124, 110, 0.0f, 0.0f, 0.25f, 0.25f, bar);
        T.glBufferData(GL_ARRAY_BUFFER, (GLsizeiptr)(v.size() * sizeof(GuiV)), nullptr, GL_STREAM_DRAW);
        void *p = T.glMapBuffer(GL_ARRAY_BUFFER, GL_WRITE_ONLY);
        if (p) memcpy(p, v.data(), v.size() * sizeof(GuiV));
        T.glUnmapBuffer(GL_ARRAY_BUFFER);
        const uint8_t bar2[4] = {60, 200, 60, 160};
        for (GuiV &q : v) { memcpy(q.c, bar2, 4); q.x = q.x > 100 ? 124 : 70; }
        T.glBufferSubData(GL_ARRAY_BUFFER, 0, (GLsizeiptr)(3 * sizeof(GuiV)), v.data()); // first triangle recoloured
        T.glColorMaski(0, GL_TRUE, GL_TRUE, GL_TRUE, GL_FALSE);  // keep the framebuffer's alpha
        T.glDrawArrays(GL_TRIANGLES, 0, (GLsizei)v.size());
        T.glColorMaski(0, GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
    }
    T.glDisable(GL_BLEND);

    // ---- post-processing: blits of the mod's image into the game's framebuffer
    T.glBindFramebuffer(GL_READ_FRAMEBUFFER, modFb);
    T.glBindFramebuffer(GL_DRAW_FRAMEBUFFER, gameFb);
    T.glBlitFramebuffer(0, 0, M, M, 8, 8, 40, 40, GL_COLOR_BUFFER_BIT, GL_NEAREST);    // half size
    T.glBlitFramebuffer(0, 0, M, M, 124, 4, 64, 64, GL_COLOR_BUFFER_BIT, GL_NEAREST);  // mirrored in x, scaled
    T.glBlitFramebuffer(16, 16, 48, 48, 44, 8, 60, 24, GL_COLOR_BUFFER_BIT, GL_NEAREST); // a sub-rectangle
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    // a fullscreen pass sampling the mod's texture (LINEAR), blended, scissored to the top-right quarter
    GLuint postProg = program(T, kPostVS, kPostFS);
    T.glUseProgram(postProg);
    T.glUniform1i(T.glGetUniformLocation(postProg, "src"), 0);
    T.glUniform1f(T.glGetUniformLocation(postProg, "uAmount"), 0.75f);
    T.glUniform2i(T.glGetUniformLocation(postProg, "uInvert"), 1, 0);
    T.glBindTexture(GL_TEXTURE_2D, modTex);
    T.glBindVertexArray(vaoGame);
    T.glEnable(GL_SCISSOR_TEST);
    T.glScissor(64, 64, 64, 30);
    T.glEnable(GL_BLEND);
    T.glBlendFunc(GL_CONSTANT_ALPHA, GL_ONE_MINUS_CONSTANT_ALPHA);
    T.glBlendColor(0, 0, 0, 0.5f);
    T.glDrawArrays(GL_TRIANGLES, 0, 3);
    T.glDisable(GL_BLEND);
    T.glDisable(GL_SCISSOR_TEST);
    CHECK(T.glGetError() == GL_NO_ERROR, "a GL error in the scene");

    // ---- read the game's framebuffer
    std::vector<uint8_t> img((size_t)S * S * 4);
    T.glBindFramebuffer(GL_READ_FRAMEBUFFER, gameFb);
    T.glReadPixels(0, 0, S, S, GL_RGBA, GL_UNSIGNED_BYTE, img.data());
    T.glFinish();

    T.glUseProgram(0);
    T.glBindVertexArray(0);
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    GLuint progs[4] = {gameProg, modProg, guiProg, postProg};
    for (GLuint p : progs) T.glDeleteProgram(p);
    GLuint bufs[5] = {vboGame, vboMod, iboMod, vboOfs, vboGui};
    T.glDeleteBuffers(5, bufs);
    GLuint vaos[3] = {vaoGame, vaoMod, vaoGui};
    T.glDeleteVertexArrays(3, vaos);
    GLuint texs[2] = {modTex, atlas};
    T.glDeleteTextures(2, texs);
    T.glDeleteFramebuffers(1, &modFb);
    T.glDeleteRenderbuffers(1, &modDepth);
    return img;
}

// ---- second any-mod pass : more scenes, each compared on its own ---------------------------------------------
struct Img { std::string name; std::vector<uint8_t> px; int w = S, h = S; };

static std::vector<uint8_t> readGame(const GLT &T, GLuint gameFb) {
    std::vector<uint8_t> img((size_t)S * S * 4);
    T.glBindFramebuffer(GL_READ_FRAMEBUFFER, gameFb);
    T.glReadPixels(0, 0, S, S, GL_RGBA, GL_UNSIGNED_BYTE, img.data());
    return img;
}

// Points: particles and debug markers. glPointSize at sizes that round both ways and clamp, gl_PointSize from an
// attribute with GL_PROGRAM_POINT_SIZE, round sprites from gl_PointCoord (discard + blending) with both origins,
// sub-pixel positions, and the same program drawing triangles after points (the base variant again).
static const char *kPtVS = "#version 330 core\nlayout(location = 0) in vec2 pos;\nlayout(location = 1) in float size;\nlayout(location = 2) in vec4 col;\n"
                           "out vec4 c;\nvoid main() { c = col; gl_Position = vec4(pos, 0.0, 1.0); gl_PointSize = size; }\n";
static const char *kPtFlatFS = "#version 330 core\nin vec4 c;\nout vec4 o;\nvoid main() { o = c; }\n";
static const char *kPtSpriteFS = "#version 330 core\nin vec4 c;\nout vec4 o;\n"
                                 "void main() { vec2 d = gl_PointCoord - vec2(0.5); float r = dot(d, d) * 4.0; if (r > 1.0) discard;"
                                 " o = vec4(c.rgb * (1.0 - 0.5 * r), c.a) + vec4(gl_PointCoord, 0.0, 0.0) * 0.25; }\n";
static const char *kPtNoSizeVS = "#version 330 core\nlayout(location = 0) in vec2 pos;\nlayout(location = 2) in vec4 col;\n"
                                 "out vec4 c;\nvoid main() { c = col; gl_Position = vec4(pos, 0.0, 1.0); }\n";
static const char *kPtCoordFS = "#version 330 core\nout vec4 o;\nvoid main() { o = vec4(gl_PointCoord, 0.5, 1.0); }\n";

static void scenePoints(const GLT &T, GLuint gameFb, std::vector<Img> &out) {
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    T.glViewport(0, 0, S, S);
    T.glClearColor(0.1f, 0.2f, 0.3f, 1.0f);
    T.glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
    struct PV { float x, y, size; uint8_t c[4]; };
    std::vector<PV> pv;
    // a grid of points at sub-pixel positions with sizes 0.3 .. 70
    const float sizes[] = {0.3f, 1.0f, 1.49f, 1.5f, 2.0f, 2.5f, 3.3f, 3.5f, 4.5f, 5.7f, 7.0f, 9.5f, 12.0f, 70.0f};
    int k = 0;
    for (int row = 0; row < 4; row++)
        for (int i = 0; i < 14; i++, k++) {
            const float px = 4.0f + i * 8.7f + row * 0.25f, py = 6.0f + row * 9.3f + i * 0.13f;
            const uint8_t c[4] = {(uint8_t)(40 + i * 15), (uint8_t)(255 - row * 50), (uint8_t)(k * 37), 200};
            pv.push_back(PV{px / S * 2 - 1, py / S * 2 - 1, sizes[i] + row * 0.25f, {c[0], c[1], c[2], c[3]}});
        }
    const int grid = (int)pv.size();
    // sprites
    for (int i = 0; i < 6; i++) {
        const uint8_t c[4] = {255, (uint8_t)(100 + i * 25), 50, 180};
        pv.push_back(PV{(10.0f + i * 19.3f) / S * 2 - 1, (60.0f + (i & 1) * 3.5f) / S * 2 - 1, 6.0f + i * 2.6f, {c[0], c[1], c[2], c[3]}});
    }
    GLuint vao, vbo;
    T.glGenVertexArrays(1, &vao);
    T.glBindVertexArray(vao);
    T.glGenBuffers(1, &vbo);
    T.glBindBuffer(GL_ARRAY_BUFFER, vbo);
    T.glBufferData(GL_ARRAY_BUFFER, (GLsizeiptr)(pv.size() * sizeof(PV)), pv.data(), GL_STATIC_DRAW);
    T.glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, sizeof(PV), (const void *)0);
    T.glVertexAttribPointer(1, 1, GL_FLOAT, GL_FALSE, sizeof(PV), (const void *)8);
    T.glVertexAttribPointer(2, 4, GL_UNSIGNED_BYTE, GL_TRUE, sizeof(PV), (const void *)12);
    T.glEnableVertexAttribArray(0);
    T.glEnableVertexAttribArray(1);
    T.glEnableVertexAttribArray(2);
    GLuint flat = program(T, kPtVS, kPtFlatFS), sprite = program(T, kPtVS, kPtSpriteFS), noSize = program(T, kPtNoSizeVS, kPtCoordFS);
    // 1. gl_PointSize from the attribute (program point size on), first two rows
    T.glEnable(GL_PROGRAM_POINT_SIZE);
    T.glUseProgram(flat);
    T.glDrawArrays(GL_POINTS, 0, 28);
    // 2. the same shader with program point size off: glPointSize decides (rows 3 and 4 in two sizes)
    T.glDisable(GL_PROGRAM_POINT_SIZE);
    T.glPointSize(2.5f);
    T.glDrawArrays(GL_POINTS, 28, 14);
    T.glPointSize(6.4f);
    T.glDrawArrays(GL_POINTS, 42, 14);
    // 3. a shader that does not write gl_PointSize: glPointSize sizes (and clamps to 64), gl_PointCoord as colour
    T.glDisable(GL_PROGRAM_POINT_SIZE);
    T.glUseProgram(noSize);
    T.glDisableVertexAttribArray(1);
    const float big[] = {13.0f, 100.0f};
    for (int i = 0; i < 2; i++) {
        T.glPointSize(big[i]);
        T.glDrawArrays(GL_POINTS, grid + 4 + i, 1);
    }
    T.glPointSize(1.0f);
    // 4. round sprites from gl_PointCoord, blended, upper-left origin then lower-left
    T.glEnable(GL_BLEND);
    T.glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
    T.glEnable(GL_PROGRAM_POINT_SIZE);
    T.glEnableVertexAttribArray(1);
    T.glUseProgram(sprite);
    T.glDrawArrays(GL_POINTS, grid, 3);
    T.glPointParameteri(GL_POINT_SPRITE_COORD_ORIGIN, GL_LOWER_LEFT);
    T.glDrawArrays(GL_POINTS, grid + 3, 3);
    T.glPointParameteri(GL_POINT_SPRITE_COORD_ORIGIN, GL_UPPER_LEFT);
    T.glDisable(GL_BLEND);
    // 5. the flat program drawing a triangle after its point draws (the non-point variant)
    T.glEnableVertexAttribArray(1);
    T.glUseProgram(flat);
    T.glDrawArrays(GL_TRIANGLES, 0, 3);
    CHECK(T.glGetError() == GL_NO_ERROR, "a GL error in the points scene");
    out.push_back(Img{"points", readGame(T, gameFb)});
    T.glUseProgram(0);
    T.glBindVertexArray(0);
    T.glDeleteProgram(flat);
    T.glDeleteProgram(sprite);
    T.glDeleteProgram(noSize);
    T.glDeleteBuffers(1, &vbo);
    T.glDeleteVertexArrays(1, &vao);
}

// Texture swizzle (GL_TEXTURE_SWIZZLE_*): a font or mask mod's R8 texture read as alpha, RGB and depth textures,
// texture() and texelFetch, LINEAR sampling of a mipmapped texture with a base level, and a shadow comparison.
// The image is an 8x8 grid of 16x16 cells, one (texture, swizzle, read) per cell, drawn with the viewport.
static const char *kCellVS = "#version 330 core\nout vec2 uv;\nvoid main() { vec2 q = vec2((gl_VertexID & 1) * 4 - 1, (gl_VertexID & 2) * 2 - 1);"
                             " uv = q * 0.5 + 0.5; gl_Position = vec4(q, 0.0, 1.0); }\n";
static const char *kSwzTexFS = "#version 330 core\nin vec2 uv;\nuniform sampler2D s;\nout vec4 o;\nvoid main() { o = texture(s, uv); }\n";
static const char *kSwzFetchFS = "#version 330 core\nin vec2 uv;\nuniform sampler2D s;\nout vec4 o;\n"
                                 "void main() { o = texelFetch(s, ivec2(uv * vec2(textureSize(s, 0))), 0); }\n";
static const char *kSwzShadowFS = "#version 330 core\nin vec2 uv;\nuniform sampler2DShadow s;\nout vec4 o;\n"
                                  "void main() { o = vec4(texture(s, vec3(uv, 0.4)), uv, 1.0); }\n";

static void sceneSwizzle(const GLT &T, GLuint gameFb, std::vector<Img> &out) {
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    T.glViewport(0, 0, S, S);
    T.glClearColor(0.1f, 0.2f, 0.3f, 1.0f);
    T.glClear(GL_COLOR_BUFFER_BIT);
    GLuint vao;
    T.glGenVertexArrays(1, &vao);
    T.glBindVertexArray(vao);
    GLuint pTex = program(T, kCellVS, kSwzTexFS), pFetch = program(T, kCellVS, kSwzFetchFS), pShadow = program(T, kCellVS, kSwzShadowFS);
    GLuint tex[5];
    T.glGenTextures(5, tex);
    T.glActiveTexture(GL_TEXTURE0);
    uint8_t rgba[4 * 4 * 4], red[4 * 4];
    for (int i = 0; i < 16; i++) {
        rgba[i * 4] = (uint8_t)(i * 16); rgba[i * 4 + 1] = (uint8_t)(255 - i * 9); rgba[i * 4 + 2] = (uint8_t)(i * 7 + 30); rgba[i * 4 + 3] = (uint8_t)(60 + i * 12);
        red[i] = (uint8_t)(20 + i * 14);
    }
    float depth[16];
    for (int i = 0; i < 16; i++) depth[i] = (float)i / 15.0f;
    T.glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    T.glBindTexture(GL_TEXTURE_2D, tex[0]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 4, 4, 0, GL_RGBA, GL_UNSIGNED_BYTE, rgba);
    T.glBindTexture(GL_TEXTURE_2D, tex[1]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGB8, 4, 4, 0, GL_RGBA, GL_UNSIGNED_BYTE, rgba);
    T.glBindTexture(GL_TEXTURE_2D, tex[2]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_R8, 4, 4, 0, GL_RED, GL_UNSIGNED_BYTE, red);
    T.glBindTexture(GL_TEXTURE_2D, tex[3]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT32F, 4, 4, 0, GL_DEPTH_COMPONENT, GL_FLOAT, depth);
    T.glPixelStorei(GL_UNPACK_ALIGNMENT, 4);
    for (int i = 0; i < 4; i++) {
        T.glBindTexture(GL_TEXTURE_2D, tex[i]);
        T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    }
    // a mipmapped 16x16 texture, LINEAR_MIPMAP_LINEAR, base level 1
    {
        std::vector<uint8_t> big(16 * 16 * 4);
        for (int i = 0; i < 256; i++) { big[i * 4] = (uint8_t)(i); big[i * 4 + 1] = (uint8_t)(i * 3); big[i * 4 + 2] = (uint8_t)(255 - i); big[i * 4 + 3] = (uint8_t)(i * 5); }
        T.glBindTexture(GL_TEXTURE_2D, tex[4]);
        T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 16, 16, 0, GL_RGBA, GL_UNSIGNED_BYTE, big.data());
        T.glGenerateMipmap(GL_TEXTURE_2D);
        T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR_MIPMAP_LINEAR);
        T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_BASE_LEVEL, 1);
    }
    const GLint swz[8][4] = {
        {GL_RED, GL_GREEN, GL_BLUE, GL_ALPHA}, {GL_ALPHA, GL_BLUE, GL_GREEN, GL_RED}, {GL_ONE, GL_ZERO, GL_ALPHA, GL_GREEN},
        {GL_RED, GL_RED, GL_RED, GL_ONE},      {GL_ONE, GL_ONE, GL_ONE, GL_RED},     {GL_ZERO, GL_ONE, GL_RED, GL_ALPHA},
        {GL_BLUE, GL_ALPHA, GL_RED, GL_GREEN}, {GL_GREEN, GL_GREEN, GL_ZERO, GL_ONE},
    };
    // rows 0-4: texture() on tex 0..4; rows 5-6: texelFetch on tex 0..3 (two per row); row 7: shadow compare
    for (int row = 0; row < 8; row++)
        for (int col = 0; col < 8; col++) {
            GLuint t, prog;
            int sw = col;
            if (row < 5) { t = tex[row]; prog = pTex; }
            else if (row < 7) { t = tex[(row - 5) * 2 + col / 4]; prog = pFetch; sw = (col % 4) * 2 + (row - 5); }
            else { t = tex[3]; prog = pShadow; }
            T.glBindTexture(GL_TEXTURE_2D, t);
            if (row == 7) {
                T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_COMPARE_MODE, GL_COMPARE_REF_TO_TEXTURE);
                T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_COMPARE_FUNC, col < 4 ? GL_LEQUAL : GL_GREATER);
            } else if (t == tex[3]) {
                T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_COMPARE_MODE, GL_NONE);
            }
            T.glTexParameteriv(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_RGBA, swz[sw]);
            T.glUseProgram(prog);
            T.glViewport(col * 16, row * 16, 16, 16);
            T.glDrawArrays(GL_TRIANGLES, 0, 3);
        }
    // single-channel setters on the font atlas case: R8 read as (1, 1, 1, r), a mod's text texture
    T.glBindTexture(GL_TEXTURE_2D, tex[2]);
    const GLint white[4] = {GL_RED, GL_GREEN, GL_BLUE, GL_ALPHA};
    T.glTexParameteriv(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_RGBA, white);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_R, GL_ONE);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_G, GL_ONE);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_B, GL_ONE);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_A, GL_RED);
    T.glEnable(GL_BLEND);
    T.glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
    T.glUseProgram(pTex);
    T.glViewport(100, 4, 24, 24);
    T.glDrawArrays(GL_TRIANGLES, 0, 3);
    T.glDisable(GL_BLEND);
    T.glViewport(0, 0, S, S);
    CHECK(T.glGetError() == GL_NO_ERROR, "a GL error in the swizzle scene");
    out.push_back(Img{"swizzle", readGame(T, gameFb)});
    T.glUseProgram(0);
    T.glBindVertexArray(0);
    T.glDeleteProgram(pTex);
    T.glDeleteProgram(pFetch);
    T.glDeleteProgram(pShadow);
    T.glDeleteTextures(5, tex);
    T.glDeleteVertexArrays(1, &vao);
}

// Integer textures and attachments: a GPU-picking pass into an R32UI texture (glClearBufferuiv, `out uint`), with an
// RGBA16I second target cleared by glClearBufferiv under a scissor and colour mask; read back with
// glReadPixels(RED_INTEGER / RGBA_INTEGER); a NEAREST scaled blit between integer images; textures uploaded with
// RGBA_INTEGER / BGRA_INTEGER / RGB_INTEGER data of other widths (saturating), read with isampler / usampler
// (texture and texelFetch) into the game's framebuffer; glGetTexImage of integer data.
static const char *kIdVS = "#version 330 core\nlayout(location = 0) in vec2 pos;\nuniform vec2 uOfs;\nuniform float uScale;\n"
                           "void main() { gl_Position = vec4(pos * uScale + uOfs, 0.0, 1.0); }\n";
static const char *kIdFS = "#version 330 core\nuniform uint uId;\nlayout(location = 0) out uint id;\nlayout(location = 1) out ivec4 extra;\n"
                           "void main() { id = uId; extra = ivec4(int(uId) * 1000 - 70000, -int(gl_FragCoord.x), int(gl_FragCoord.y) * 300, 7); }\n";
static const char *kShowUFS = "#version 330 core\nin vec2 uv;\nuniform usampler2D ids;\nout vec4 o;\n"
                              "void main() { uint v = texture(ids, uv).r; o = vec4(float(v & 7u) / 7.0, float((v >> 3) & 7u) / 7.0, float(v % 5u) / 4.0, 1.0); }\n";
static const char *kShowIFS = "#version 330 core\nin vec2 uv;\nuniform isampler2D v;\nout vec4 o;\n"
                              "void main() { ivec4 x = texelFetch(v, ivec2(uv * vec2(textureSize(v, 0))), 0); o = vec4(x) / vec4(65536.0, 4096.0, 32768.0, 8.0) * 0.5 + 0.5; }\n";
static const char *kShowU4FS = "#version 330 core\nin vec2 uv;\nuniform usampler2D v;\nout vec4 o;\n"
                               "void main() { uvec4 x = texture(v, uv); o = vec4(x) / vec4(255.0, 255.0, 65535.0, 4.0); }\n";

static void sceneInteger(const GLT &T, GLuint gameFb, std::vector<Img> &out) {
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    T.glViewport(0, 0, S, S);
    T.glClearColor(0.1f, 0.2f, 0.3f, 1.0f);
    T.glClear(GL_COLOR_BUFFER_BIT);
    GLuint vao, vbo;
    T.glGenVertexArrays(1, &vao);
    T.glBindVertexArray(vao);
    const float quad[] = {-1, -1, 1, -1, 1, 1, -1, -1, 1, 1, -1, 1};
    T.glGenBuffers(1, &vbo);
    T.glBindBuffer(GL_ARRAY_BUFFER, vbo);
    T.glBufferData(GL_ARRAY_BUFFER, sizeof quad, quad, GL_STATIC_DRAW);
    T.glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 8, nullptr);
    T.glEnableVertexAttribArray(0);
    // the picking framebuffer: R32UI texture + RGBA16I texture + depth
    constexpr int P = 32;
    GLuint tex[6], fb[2], depth;
    T.glGenTextures(6, tex);
    T.glBindTexture(GL_TEXTURE_2D, tex[0]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_R32UI, P, P, 0, GL_RED_INTEGER, GL_UNSIGNED_INT, nullptr);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    T.glBindTexture(GL_TEXTURE_2D, tex[1]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA16I, P, P, 0, GL_RGBA_INTEGER, GL_SHORT, nullptr);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    T.glGenRenderbuffers(1, &depth);
    T.glBindRenderbuffer(GL_RENDERBUFFER, depth);
    T.glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH_COMPONENT24, P, P);
    T.glGenFramebuffers(2, fb);
    T.glBindFramebuffer(GL_FRAMEBUFFER, fb[0]);
    T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex[0], 0);
    T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT1, GL_TEXTURE_2D, tex[1], 0);
    T.glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, depth);
    const GLenum bufs[2] = {GL_COLOR_ATTACHMENT0, GL_COLOR_ATTACHMENT1};
    T.glDrawBuffers(2, bufs);
    CHECK(T.glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE, "integer FBO incomplete");
    T.glViewport(0, 0, P, P);
    const GLuint zero[4] = {0, 0, 0, 0};
    T.glClearBufferuiv(GL_COLOR, 0, zero);
    const GLint fill[4] = {-3, 40000, 7, -40000}; // saturates to RGBA16I
    T.glClearBufferiv(GL_COLOR, 1, fill);
    T.glEnable(GL_SCISSOR_TEST);
    T.glScissor(4, 4, 12, 20);
    T.glColorMaski(1, GL_TRUE, GL_FALSE, GL_TRUE, GL_TRUE);
    const GLint fill2[4] = {111, 222, 333, 444};
    T.glClearBufferiv(GL_COLOR, 1, fill2);
    T.glColorMaski(1, GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
    T.glDisable(GL_SCISSOR_TEST);
    T.glClearDepth(1.0);
    T.glClear(GL_DEPTH_BUFFER_BIT);
    T.glEnable(GL_DEPTH_TEST);
    T.glEnable(GL_BLEND); // GL skips blending for integer buffers
    T.glBlendFunc(GL_ONE, GL_ONE);
    GLuint idProg = program(T, kIdVS, kIdFS);
    T.glUseProgram(idProg);
    const struct { float x, y, sc; GLuint id; } objs[] = {{-0.4f, -0.3f, 0.5f, 17u}, {0.3f, 0.2f, 0.6f, 0xDEADBEEFu}, {0.0f, 0.0f, 0.25f, 4242u}};
    for (const auto &o : objs) {
        T.glUniform2f(T.glGetUniformLocation(idProg, "uOfs"), o.x, o.y);
        T.glUniform1f(T.glGetUniformLocation(idProg, "uScale"), o.sc);
        T.glUniform1ui(T.glGetUniformLocation(idProg, "uId"), o.id);
        T.glDrawArrays(GL_TRIANGLES, 0, 6);
    }
    T.glDisable(GL_BLEND);
    T.glDisable(GL_DEPTH_TEST);
    // read the picking buffer back
    Img rb{"intread", {}, 0, 1};
    {
        std::vector<uint32_t> ids((size_t)P * P);
        T.glReadBuffer(GL_COLOR_ATTACHMENT0);
        T.glReadPixels(0, 0, P, P, GL_RED_INTEGER, GL_UNSIGNED_INT, ids.data());
        std::vector<int32_t> extra((size_t)P * P * 4);
        T.glReadBuffer(GL_COLOR_ATTACHMENT1);
        T.glReadPixels(0, 0, P, P, GL_RGBA_INTEGER, GL_INT, extra.data());
        std::vector<int16_t> extraS((size_t)P * P * 4);
        T.glReadPixels(0, 0, P, P, GL_BGRA_INTEGER, GL_SHORT, extraS.data());
        std::vector<uint8_t> extraUB((size_t)P * P * 4);
        T.glReadPixels(0, 0, P, P, GL_RGBA_INTEGER, GL_UNSIGNED_BYTE, extraUB.data()); // saturating
        const uint8_t *parts[4] = {(const uint8_t *)ids.data(), (const uint8_t *)extra.data(), (const uint8_t *)extraS.data(), extraUB.data()};
        const size_t sizes[4] = {ids.size() * 4, extra.size() * 4, extraS.size() * 2, extraUB.size()};
        for (int i = 0; i < 4; i++) rb.px.insert(rb.px.end(), parts[i], parts[i] + sizes[i]);
        T.glReadBuffer(GL_COLOR_ATTACHMENT0);
    }
    // a NEAREST blit, scaled, from the ids into a second R32UI image
    T.glBindTexture(GL_TEXTURE_2D, tex[2]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_R32UI, 48, 40, 0, GL_RED_INTEGER, GL_UNSIGNED_INT, nullptr);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    T.glBindFramebuffer(GL_FRAMEBUFFER, fb[1]);
    T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex[2], 0);
    T.glClearBufferuiv(GL_COLOR, 0, zero);
    T.glBindFramebuffer(GL_READ_FRAMEBUFFER, fb[0]);
    T.glBindFramebuffer(GL_DRAW_FRAMEBUFFER, fb[1]);
    T.glBlitFramebuffer(0, 0, P, P, 44, 2, 3, 37, GL_COLOR_BUFFER_BIT, GL_NEAREST); // mirrored in x
    // uploaded integer textures
    T.glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    {
        uint8_t bgra[8 * 8 * 4];
        for (int i = 0; i < 64; i++) { bgra[i * 4] = (uint8_t)(i * 3); bgra[i * 4 + 1] = (uint8_t)(255 - i); bgra[i * 4 + 2] = (uint8_t)(i * 4); bgra[i * 4 + 3] = (uint8_t)(i & 3); }
        T.glBindTexture(GL_TEXTURE_2D, tex[3]);
        T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA16UI, 8, 8, 0, GL_BGRA_INTEGER, GL_UNSIGNED_BYTE, bgra);
        T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        int32_t wide[8 * 8 * 3];
        for (int i = 0; i < 64; i++) { wide[i * 3] = i * 10 - 100; wide[i * 3 + 1] = i * 1000; wide[i * 3 + 2] = 70000 - i * 2000; }
        T.glBindTexture(GL_TEXTURE_2D, tex[4]);
        T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGB8UI, 8, 8, 0, GL_RGB_INTEGER, GL_INT, wide); // saturates; alpha reads 1
        T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        // glGetTexImage of integer data, two ways
        std::vector<int32_t> back(8 * 8 * 4);
        T.glGetTexImage(GL_TEXTURE_2D, 0, GL_RGBA_INTEGER, GL_INT, back.data());
        rb.px.insert(rb.px.end(), (const uint8_t *)back.data(), (const uint8_t *)back.data() + back.size() * 4);
        T.glBindTexture(GL_TEXTURE_2D, tex[3]);
        std::vector<int8_t> backB(8 * 8 * 4);
        T.glGetTexImage(GL_TEXTURE_2D, 0, GL_RGBA_INTEGER, GL_BYTE, backB.data());
        rb.px.insert(rb.px.end(), (const uint8_t *)backB.data(), (const uint8_t *)backB.data() + backB.size());
    }
    T.glPixelStorei(GL_UNPACK_ALIGNMENT, 4);
    // show everything in the game's framebuffer
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    GLuint showU = program(T, kCellVS, kShowUFS), showI = program(T, kCellVS, kShowIFS), showU4 = program(T, kCellVS, kShowU4FS);
    T.glActiveTexture(GL_TEXTURE0);
    struct { GLuint prog; GLuint t; int x, y, w, h; } views[] = {
        {showU, tex[0], 0, 0, 64, 64}, {showI, tex[1], 64, 0, 64, 64}, {showU, tex[2], 0, 64, 48, 40}, {showU4, tex[3], 64, 64, 32, 32}, {showU4, tex[4], 96, 64, 32, 32},
    };
    for (const auto &v : views) {
        T.glUseProgram(v.prog);
        T.glBindTexture(GL_TEXTURE_2D, v.t);
        T.glViewport(v.x, v.y, v.w, v.h);
        T.glDrawArrays(GL_TRIANGLES, 0, 3);
    }
    // an integer texture with a LINEAR filter is incomplete: (0, 0, 0, 1)
    T.glBindTexture(GL_TEXTURE_2D, tex[3]);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    T.glUseProgram(showU4);
    T.glViewport(64, 96, 32, 32);
    T.glDrawArrays(GL_TRIANGLES, 0, 3);
    T.glViewport(0, 0, S, S);
    CHECK(T.glGetError() == GL_NO_ERROR, "a GL error in the integer scene");
    out.push_back(Img{"integer", readGame(T, gameFb)});
    while (rb.px.size() % 4) rb.px.push_back(0);
    rb.w = (int)(rb.px.size() / 4);
    out.push_back(rb);
    T.glUseProgram(0);
    T.glBindVertexArray(0);
    T.glDeleteProgram(idProg);
    T.glDeleteProgram(showU);
    T.glDeleteProgram(showI);
    T.glDeleteProgram(showU4);
    T.glDeleteTextures(6, tex);
    T.glDeleteFramebuffers(2, fb);
    T.glDeleteRenderbuffers(1, &depth);
    T.glDeleteBuffers(1, &vbo);
    T.glDeleteVertexArrays(1, &vao);
}

// sRGB: SRGB8_ALPHA8 / SRGB8 textures sampled with LINEAR filtering and texelFetch; an SRGB8_ALPHA8 render target with
// GL_FRAMEBUFFER_SRGB on (glClear whole and scissored, blending in linear space) and off (raw writes); a blit from it
// into an RGBA8 texture (raw copy); glGenerateMipmap of an sRGB texture (linear averaging); readbacks of its bytes.
static const char *kSrgbLodFS = "#version 330 core\nin vec2 uv;\nuniform sampler2D s;\nuniform float lod;\nout vec4 o;\n"
                                "void main() { o = textureLod(s, uv, lod); }\n";
static const char *kSrgbColFS = "#version 330 core\nin vec2 uv;\nuniform vec4 c;\nout vec4 o;\nvoid main() { o = vec4(c.rgb * uv.x, c.a); }\n";

static void sceneSrgb(const GLT &T, GLuint gameFb, std::vector<Img> &out) {
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    T.glViewport(0, 0, S, S);
    T.glClearColor(0.0f, 0.0f, 0.0f, 1.0f);
    T.glClear(GL_COLOR_BUFFER_BIT);
    GLuint vao;
    T.glGenVertexArrays(1, &vao);
    T.glBindVertexArray(vao);
    GLuint tex[5], fb[2];
    T.glGenTextures(5, tex);
    // gradient textures
    std::vector<uint8_t> grad(32 * 32 * 4);
    for (int y = 0; y < 32; y++)
        for (int x = 0; x < 32; x++) {
            uint8_t *p = &grad[(size_t)(y * 32 + x) * 4];
            p[0] = (uint8_t)(x * 8); p[1] = (uint8_t)(y * 8); p[2] = (uint8_t)((x ^ y) * 8); p[3] = (uint8_t)(255 - x * 4);
        }
    T.glBindTexture(GL_TEXTURE_2D, tex[0]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_SRGB8_ALPHA8, 32, 32, 0, GL_RGBA, GL_UNSIGNED_BYTE, grad.data());
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR_MIPMAP_LINEAR);
    T.glGenerateMipmap(GL_TEXTURE_2D);
    T.glBindTexture(GL_TEXTURE_2D, tex[1]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_SRGB, 32, 32, 0, GL_BGRA, GL_UNSIGNED_BYTE, grad.data()); // unsized, BGRA data, no alpha
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    // the sRGB render target and an RGBA8 copy target
    T.glBindTexture(GL_TEXTURE_2D, tex[2]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_SRGB8_ALPHA8, 32, 32, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    T.glBindTexture(GL_TEXTURE_2D, tex[3]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 32, 32, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    T.glGenFramebuffers(2, fb);
    T.glBindFramebuffer(GL_FRAMEBUFFER, fb[0]);
    T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex[2], 0);
    GLint enc = 0;
    T.glGetFramebufferAttachmentParameteriv(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_FRAMEBUFFER_ATTACHMENT_COLOR_ENCODING, &enc);
    CHECK(enc == GL_SRGB, "sRGB attachment encoding 0x%x", enc);
    T.glViewport(0, 0, 32, 32);
    GLuint col = program(T, kCellVS, kSrgbColFS), lodP = program(T, kCellVS, kSrgbLodFS);
    T.glEnable(GL_FRAMEBUFFER_SRGB);
    T.glClearColor(0.25f, 0.5f, 0.75f, 0.4f);
    T.glClear(GL_COLOR_BUFFER_BIT); // encoded
    T.glEnable(GL_SCISSOR_TEST);
    T.glScissor(20, 0, 12, 12);
    T.glClearColor(0.1f, 0.9f, 0.02f, 1.0f);
    T.glClear(GL_COLOR_BUFFER_BIT); // encoded, scissored
    T.glDisable(GL_SCISSOR_TEST);
    T.glEnable(GL_BLEND);
    T.glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
    T.glUseProgram(col);
    T.glUniform4f(T.glGetUniformLocation(col, "c"), 1.0f, 0.3f, 0.05f, 0.5f);
    T.glViewport(0, 16, 32, 16);
    T.glDrawArrays(GL_TRIANGLES, 0, 3); // blended in linear space
    T.glDisable(GL_FRAMEBUFFER_SRGB);
    T.glViewport(0, 0, 16, 16);
    T.glUniform4f(T.glGetUniformLocation(col, "c"), 0.2f, 1.0f, 0.6f, 0.5f);
    T.glDrawArrays(GL_TRIANGLES, 0, 3); // raw writes, raw blending
    T.glDisable(GL_BLEND);
    T.glClearColor(0.25f, 0.5f, 0.75f, 0.4f);
    T.glEnable(GL_SCISSOR_TEST);
    T.glScissor(24, 24, 8, 8);
    T.glClear(GL_COLOR_BUFFER_BIT); // raw, scissored
    T.glDisable(GL_SCISSOR_TEST);
    Img rb{"srgbread", {}, 0, 1};
    {
        std::vector<uint8_t> px(32 * 32 * 4);
        T.glReadPixels(0, 0, 32, 32, GL_RGBA, GL_UNSIGNED_BYTE, px.data());
        rb.px.insert(rb.px.end(), px.begin(), px.end());
        std::vector<float> f(32 * 4);
        T.glReadPixels(0, 20, 32, 1, GL_RGBA, GL_FLOAT, f.data());
        for (float v : f) { uint8_t b = (uint8_t)(v * 255.0f + 0.5f); rb.px.push_back(b); }
    }
    // the blit (raw) into RGBA8, with GL_FRAMEBUFFER_SRGB on (Apple copies raw either way)
    T.glEnable(GL_FRAMEBUFFER_SRGB);
    T.glBindFramebuffer(GL_FRAMEBUFFER, fb[1]);
    T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex[3], 0);
    T.glBindFramebuffer(GL_READ_FRAMEBUFFER, fb[0]);
    T.glBlitFramebuffer(0, 0, 32, 32, 0, 0, 32, 32, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    T.glDisable(GL_FRAMEBUFFER_SRGB);
    {
        std::vector<uint8_t> px(8 * 4);
        T.glBindTexture(GL_TEXTURE_2D, tex[0]);
        std::vector<uint8_t> lvl(16 * 16 * 4);
        T.glGetTexImage(GL_TEXTURE_2D, 1, GL_RGBA, GL_UNSIGNED_BYTE, lvl.data());
        rb.px.insert(rb.px.end(), lvl.begin(), lvl.end());
    }
    // show: gradient sampled LINEAR at level 0 and 1.5, the SRGB (no alpha) texture, the render target sampled
    // (decoded), the RGBA8 blit copy (raw)
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    T.glUseProgram(lodP);
    T.glActiveTexture(GL_TEXTURE0);
    struct { GLuint t; float lod; int x, y, w, h; } views[] = {
        {tex[0], 0.0f, 0, 0, 64, 64}, {tex[0], 1.5f, 64, 0, 64, 64}, {tex[1], 0.0f, 0, 64, 40, 64}, {tex[2], 0.0f, 40, 64, 44, 64}, {tex[3], 0.0f, 84, 64, 44, 64},
    };
    T.glEnable(GL_BLEND); // the gradient's alpha over black, in the game's RGBA8
    T.glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
    for (const auto &v : views) {
        T.glBindTexture(GL_TEXTURE_2D, v.t);
        T.glUniform1f(T.glGetUniformLocation(lodP, "lod"), v.lod);
        T.glViewport(v.x, v.y, v.w, v.h);
        T.glDrawArrays(GL_TRIANGLES, 0, 3);
    }
    T.glDisable(GL_BLEND);
    T.glViewport(0, 0, S, S);
    CHECK(T.glGetError() == GL_NO_ERROR, "a GL error in the sRGB scene");
    out.push_back(Img{"srgb", readGame(T, gameFb)});
    while (rb.px.size() % 4) rb.px.push_back(0);
    rb.w = (int)(rb.px.size() / 4);
    out.push_back(rb);
    T.glUseProgram(0);
    T.glBindVertexArray(0);
    T.glDeleteProgram(col);
    T.glDeleteProgram(lodP);
    T.glDeleteTextures(5, tex);
    T.glDeleteFramebuffers(2, fb);
    T.glDeleteVertexArrays(1, &vao);
}

// Packed formats: render targets of RGB565, RGBA4, RGB5_A1, RGB10_A2, R11F_G11F_B10F (cleared, drawn with a gradient
// and blended; GL_DITHER off, since Apple's GL dithers 4- to 6-bit targets and Metal never does) and RGB10_A2UI (an
// integer gradient), each sampled into the game's framebuffer; textures uploaded with packed types (5_6_5, 4_4_4_4_REV,
// 1_5_5_5_REV BGRA, 2_10_10_10_REV, 10F_11F_11F_REV, 5_9_9_9_REV into RGB9_E5); glReadPixels of the targets with
// packed types.
static const char *kPkGradFS = "#version 330 core\nin vec2 uv;\nuniform vec4 c;\nout vec4 o;\n"
                               "void main() { o = vec4(uv.x * c.r, uv.y * c.g, (1.0 - uv.x) * c.b, c.a * uv.y + 0.1); }\n";
static const char *kPkUintFS = "#version 330 core\nin vec2 uv;\nout uvec4 o;\nvoid main() { o = uvec4(uint(uv.x * 1100.0), uint(uv.y * 1023.0), 77u, uint(uv.x * 5.0)); }\n";
static const char *kPkShowUFS = "#version 330 core\nin vec2 uv;\nuniform usampler2D s;\nout vec4 o;\n"
                                "void main() { uvec4 v = texture(s, uv); o = vec4(vec3(v.rgb) / 1023.0, float(v.a) / 3.0); }\n";
static const char *kPkShowFS = "#version 330 core\nin vec2 uv;\nuniform sampler2D s;\nuniform float k;\nout vec4 o;\nvoid main() { o = texture(s, uv) * k; }\n";

static void scenePacked(const GLT &T, GLuint gameFb, std::vector<Img> &out) {
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    T.glViewport(0, 0, S, S);
    T.glClearColor(0.05f, 0.05f, 0.05f, 1.0f);
    T.glClear(GL_COLOR_BUFFER_BIT);
    T.glDisable(GL_DITHER);
    GLuint vao;
    T.glGenVertexArrays(1, &vao);
    T.glBindVertexArray(vao);
    const GLenum fmts[6] = {GL_RGB565, GL_RGBA4, GL_RGB5_A1, GL_RGB10_A2, GL_R11F_G11F_B10F, GL_RGB10_A2UI};
    GLuint tex[12], fb[6];
    T.glGenTextures(12, tex);
    T.glGenFramebuffers(6, fb);
    GLuint grad = program(T, kCellVS, kPkGradFS), gradU = program(T, kCellVS, kPkUintFS), show = program(T, kCellVS, kPkShowFS),
           showU = program(T, kCellVS, kPkShowUFS);
    Img rb{"packedread", {}, 0, 1};
    T.glPixelStorei(GL_PACK_ALIGNMENT, 1);
    T.glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    for (int i = 0; i < 6; i++) {
        const bool ui = fmts[i] == GL_RGB10_A2UI;
        T.glBindTexture(GL_TEXTURE_2D, tex[i]);
        T.glTexImage2D(GL_TEXTURE_2D, 0, fmts[i], 24, 24, 0, ui ? GL_RGBA_INTEGER : GL_RGBA, ui ? GL_UNSIGNED_INT : GL_UNSIGNED_BYTE, nullptr);
        T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        T.glBindFramebuffer(GL_FRAMEBUFFER, fb[i]);
        T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex[i], 0);
        CHECK(T.glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE, "packed FBO %d incomplete", i);
        T.glViewport(0, 0, 24, 24);
        if (ui) {
            const GLuint cv[4] = {5, 900, 1, 2};
            T.glClearBufferuiv(GL_COLOR, 0, cv);
            T.glViewport(4, 4, 16, 16);
            T.glUseProgram(gradU);
            T.glDrawArrays(GL_TRIANGLES, 0, 3);
        } else {
            T.glClearColor(0.3f, 0.6f, 0.9f, 0.5f);
            T.glClear(GL_COLOR_BUFFER_BIT);
            T.glViewport(2, 2, 20, 20);
            T.glUseProgram(grad);
            T.glUniform4f(T.glGetUniformLocation(grad, "c"), 1.0f, 0.8f, 0.6f, 0.7f);
            T.glDrawArrays(GL_TRIANGLES, 0, 3);
            T.glEnable(GL_BLEND);
            T.glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
            T.glViewport(8, 0, 16, 24);
            T.glUniform4f(T.glGetUniformLocation(grad, "c"), 0.2f, 1.0f, 0.3f, 0.6f);
            T.glDrawArrays(GL_TRIANGLES, 0, 3);
            T.glDisable(GL_BLEND);
        }
        // readbacks with packed types
        std::vector<uint8_t> px(24 * 24 * 4);
        if (ui) {
            T.glReadPixels(0, 0, 24, 24, GL_RGBA_INTEGER, GL_UNSIGNED_INT_2_10_10_10_REV, px.data());
            rb.px.insert(rb.px.end(), px.begin(), px.end());
        } else {
            T.glReadPixels(0, 0, 24, 24, GL_RGBA, GL_UNSIGNED_BYTE, px.data());
            rb.px.insert(rb.px.end(), px.begin(), px.end());
            const GLenum types[3][2] = {{GL_UNSIGNED_SHORT_5_6_5, GL_RGB}, {GL_UNSIGNED_SHORT_4_4_4_4_REV, GL_RGBA}, {GL_UNSIGNED_INT_10F_11F_11F_REV, GL_RGB}};
            const GLenum *ty = types[i % 3];
            T.glReadPixels(0, 0, 24, 24, ty[1], ty[0], px.data());
            rb.px.insert(rb.px.end(), px.begin(), px.end());
        }
    }
    // uploads with packed types
    std::vector<uint16_t> p16(16 * 16);
    std::vector<uint32_t> p32(16 * 16);
    for (int i = 0; i < 256; i++) p16[(size_t)i] = (uint16_t)(i * 257 + 0x1234);
    T.glBindTexture(GL_TEXTURE_2D, tex[6]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 16, 16, 0, GL_RGB, GL_UNSIGNED_SHORT_5_6_5, p16.data());
    T.glBindTexture(GL_TEXTURE_2D, tex[7]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA4, 16, 16, 0, GL_RGBA, GL_UNSIGNED_SHORT_4_4_4_4_REV, p16.data());
    T.glBindTexture(GL_TEXTURE_2D, tex[8]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGB5_A1, 16, 16, 0, GL_BGRA, GL_UNSIGNED_SHORT_1_5_5_5_REV, p16.data());
    for (int i = 0; i < 256; i++) p32[(size_t)i] = (uint32_t)i * 0x01234567u + 0x89ABCDEFu;
    T.glBindTexture(GL_TEXTURE_2D, tex[9]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGB10_A2, 16, 16, 0, GL_RGBA, GL_UNSIGNED_INT_2_10_10_10_REV, p32.data());
    for (int i = 0; i < 256; i++) p32[(size_t)i] = (uint32_t)(0x3C000000u + (uint32_t)i * 0x00010101u * 3u) & ~0xC0000000u; // small floats
    T.glBindTexture(GL_TEXTURE_2D, tex[10]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_R11F_G11F_B10F, 16, 16, 0, GL_RGB, GL_UNSIGNED_INT_10F_11F_11F_REV, p32.data());
    for (int i = 0; i < 256; i++) p32[(size_t)i] = (14u << 27) | ((uint32_t)(i * 2) << 18) | ((uint32_t)(511 - i) << 9) | (uint32_t)(i ^ 0x55);
    T.glBindTexture(GL_TEXTURE_2D, tex[11]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGB9_E5, 16, 16, 0, GL_RGB, GL_UNSIGNED_INT_5_9_9_9_REV, p32.data());
    for (int i = 6; i < 12; i++) {
        T.glBindTexture(GL_TEXTURE_2D, tex[i]);
        T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    }
    T.glBindFramebuffer(GL_FRAMEBUFFER, fb[0]); // RGB9_E5 cannot be a render target
    T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex[11], 0);
    CHECK(T.glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE, "an RGB9_E5 render target is complete");
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    T.glActiveTexture(GL_TEXTURE0);
    for (int i = 0; i < 12; i++) {
        const bool ui = i == 5;
        T.glUseProgram(ui ? showU : show);
        if (!ui) T.glUniform1f(T.glGetUniformLocation(show, "k"), i == 10 ? 0.5f : i == 11 ? 1.0f / 64.0f : 1.0f);
        T.glBindTexture(GL_TEXTURE_2D, tex[i]);
        T.glViewport((i % 4) * 32, (i / 4) * 40, 32, 40);
        T.glDrawArrays(GL_TRIANGLES, 0, 3);
    }
    T.glViewport(0, 0, S, S);
    T.glEnable(GL_DITHER);
    T.glPixelStorei(GL_PACK_ALIGNMENT, 4);
    T.glPixelStorei(GL_UNPACK_ALIGNMENT, 4);
    CHECK(T.glGetError() == GL_NO_ERROR, "a GL error in the packed scene");
    out.push_back(Img{"packed", readGame(T, gameFb)});
    while (rb.px.size() % 4) rb.px.push_back(0);
    rb.w = (int)(rb.px.size() / 4);
    out.push_back(rb);
    T.glUseProgram(0);
    T.glBindVertexArray(0);
    for (GLuint p : {grad, gradU, show, showU}) T.glDeleteProgram(p);
    T.glDeleteTextures(12, tex);
    T.glDeleteFramebuffers(6, fb);
    T.glDeleteVertexArrays(1, &vao);
}

// Depth-stencil data: DEPTH24_STENCIL8 and DEPTH32F_STENCIL8 textures uploaded with UNSIGNED_INT_24_8 and
// FLOAT_32_UNSIGNED_INT_24_8_REV data and with DEPTH_COMPONENT data (stencil 0), read back with glGetTexImage; used
// as a framebuffer's depth-stencil image by stencil- and depth-tested draws; glReadPixels of STENCIL_INDEX (bytes,
// shorts, floats) and DEPTH_STENCIL; a STENCIL_INDEX8 renderbuffer as a stencil-only attachment (cleared, drawn,
// read); stencil blits: mirrored 1:1, scaled depth+stencil, scaled between two stencil-only images.
static const char *kDsFS = "#version 330 core\nin vec2 uv;\nuniform vec4 c;\nout vec4 o;\nvoid main() { o = vec4(c.rgb * (0.5 + 0.5 * uv.x), 1.0); }\n";
static const char *kDsVS = "#version 330 core\nout vec2 uv;\nuniform float z;\nvoid main() { vec2 q = vec2((gl_VertexID & 1) * 4 - 1, (gl_VertexID & 2) * 2 - 1);"
                           " uv = q * 0.5 + 0.5; gl_Position = vec4(q, z, 1.0); }\n";

static void sceneDepthStencil(const GLT &T, GLuint gameFb, std::vector<Img> &out) {
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    T.glViewport(0, 0, S, S);
    T.glClearColor(0.0f, 0.0f, 0.0f, 1.0f);
    T.glClear(GL_COLOR_BUFFER_BIT);
    T.glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    T.glPixelStorei(GL_PACK_ALIGNMENT, 1);
    GLuint vao;
    T.glGenVertexArrays(1, &vao);
    T.glBindVertexArray(vao);
    constexpr int N = 16;
    Img rb{"dsread", {}, 0, 1};
    auto put = [&](const void *p, size_t n) { rb.px.insert(rb.px.end(), (const uint8_t *)p, (const uint8_t *)p + n); };
    GLuint tex[4], fb[4], rbo[2];
    T.glGenTextures(4, tex);
    T.glGenFramebuffers(4, fb);
    T.glGenRenderbuffers(2, rbo);
    // 0: D24S8 from 24_8 data: depth a ramp, stencil a pattern
    std::vector<uint32_t> d24((size_t)N * N);
    for (int y = 0; y < N; y++)
        for (int x = 0; x < N; x++) d24[(size_t)(y * N + x)] = ((uint32_t)(x * 1048575 + y * 7919) << 8) | (uint32_t)((x * 5 + y * 3) & 7);
    T.glBindTexture(GL_TEXTURE_2D, tex[0]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH24_STENCIL8, N, N, 0, GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, d24.data());
    uint32_t one = (0xABCDEFu << 8) | 0x5A;
    T.glTexSubImage2D(GL_TEXTURE_2D, 0, 3, 4, 1, 1, GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, &one);
    const float half = 0.5f;
    T.glTexSubImage2D(GL_TEXTURE_2D, 0, 5, 5, 1, 1, GL_DEPTH_COMPONENT, GL_FLOAT, &half); // stencil there becomes 0
    {
        std::vector<uint32_t> back((size_t)N * N);
        T.glGetTexImage(GL_TEXTURE_2D, 0, GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, back.data());
        put(back.data(), back.size() * 4);
    }
    // 1: D32FS8 from FLOAT_32_UNSIGNED_INT_24_8_REV
    struct F8 { float d; uint32_t s; };
    std::vector<F8> f8((size_t)N * N);
    for (int i = 0; i < N * N; i++) f8[(size_t)i] = {(float)i / 200.0f - 0.1f, 0xABCD00u | (uint32_t)(i & 0xFF)};
    T.glBindTexture(GL_TEXTURE_2D, tex[1]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH32F_STENCIL8, N, N, 0, GL_DEPTH_STENCIL, GL_FLOAT_32_UNSIGNED_INT_24_8_REV, f8.data());
    {
        std::vector<F8> back((size_t)N * N);
        T.glGetTexImage(GL_TEXTURE_2D, 0, GL_DEPTH_STENCIL, GL_FLOAT_32_UNSIGNED_INT_24_8_REV, back.data());
        put(back.data(), back.size() * 8);
        std::vector<uint32_t> b24((size_t)N * N);
        T.glGetTexImage(GL_TEXTURE_2D, 0, GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, b24.data());
        put(b24.data(), b24.size() * 4);
    }
    // the D24S8 texture as a framebuffer's depth-stencil image; draws tested against the uploaded values
    T.glBindTexture(GL_TEXTURE_2D, tex[2]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, N, N, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    T.glBindFramebuffer(GL_FRAMEBUFFER, fb[0]);
    T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex[2], 0);
    T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT, GL_TEXTURE_2D, tex[0], 0);
    CHECK(T.glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE, "depth-stencil FBO incomplete");
    T.glViewport(0, 0, N, N);
    T.glClearColor(0.1f, 0.1f, 0.1f, 1.0f);
    T.glClear(GL_COLOR_BUFFER_BIT);
    GLuint prog = program(T, kDsVS, kDsFS);
    T.glUseProgram(prog);
    T.glEnable(GL_STENCIL_TEST);
    const float cols[4][3] = {{1, 0.2f, 0.2f}, {0.2f, 1, 0.2f}, {0.2f, 0.2f, 1}, {1, 1, 0.2f}};
    for (int k = 0; k < 4; k++) {
        T.glStencilFunc(GL_EQUAL, k, 0x07);
        T.glStencilOp(GL_KEEP, GL_KEEP, GL_INCR);
        T.glUniform4f(T.glGetUniformLocation(prog, "c"), cols[k][0], cols[k][1], cols[k][2], 1.0f);
        T.glUniform1f(T.glGetUniformLocation(prog, "z"), 0.0f);
        T.glDrawArrays(GL_TRIANGLES, 0, 3);
    }
    T.glDisable(GL_STENCIL_TEST);
    T.glEnable(GL_DEPTH_TEST);
    T.glDepthFunc(GL_LESS);
    T.glUniform4f(T.glGetUniformLocation(prog, "c"), 1.0f, 1.0f, 1.0f, 1.0f);
    T.glUniform1f(T.glGetUniformLocation(prog, "z"), -0.37f); // depth 0.315: passes where the uploaded depth is larger
    T.glDrawArrays(GL_TRIANGLES, 0, 3);
    T.glDisable(GL_DEPTH_TEST);
    {
        std::vector<uint8_t> st8((size_t)N * N);
        T.glReadPixels(0, 0, N, N, GL_STENCIL_INDEX, GL_UNSIGNED_BYTE, st8.data());
        put(st8.data(), st8.size());
        std::vector<uint16_t> st16((size_t)N * N);
        T.glReadPixels(0, 0, N, N, GL_STENCIL_INDEX, GL_UNSIGNED_SHORT, st16.data());
        put(st16.data(), st16.size() * 2);
        std::vector<float> stf((size_t)N * N);
        T.glReadPixels(2, 3, 8, 8, GL_STENCIL_INDEX, GL_FLOAT, stf.data());
        put(stf.data(), 64 * 4);
        std::vector<uint32_t> ds((size_t)N * N);
        T.glReadPixels(0, 0, N, N, GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, ds.data());
        put(ds.data(), ds.size() * 4);
    }
    // a stencil-only framebuffer (STENCIL_INDEX8 renderbuffer)
    T.glBindRenderbuffer(GL_RENDERBUFFER, rbo[0]);
    T.glRenderbufferStorage(GL_RENDERBUFFER, GL_STENCIL_INDEX8, N, N);
    T.glBindTexture(GL_TEXTURE_2D, tex[3]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, N, N, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    T.glBindFramebuffer(GL_FRAMEBUFFER, fb[1]);
    T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex[3], 0);
    T.glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_STENCIL_ATTACHMENT, GL_RENDERBUFFER, rbo[0]);
    CHECK(T.glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE, "stencil-only FBO incomplete");
    T.glClearStencil(0x21);
    T.glClearColor(0.0f, 0.0f, 0.3f, 1.0f);
    T.glClear(GL_COLOR_BUFFER_BIT | GL_STENCIL_BUFFER_BIT);
    T.glEnable(GL_STENCIL_TEST);
    T.glStencilFunc(GL_ALWAYS, 0x99, 0xFF);
    T.glStencilOp(GL_KEEP, GL_KEEP, GL_REPLACE);
    T.glViewport(0, 0, N / 2, N);
    T.glUniform4f(T.glGetUniformLocation(prog, "c"), 0.0f, 0.0f, 0.0f, 1.0f);
    T.glUniform1f(T.glGetUniformLocation(prog, "z"), 0.0f);
    T.glDrawArrays(GL_TRIANGLES, 0, 3);
    // stencil blit, scaled, from the depth-stencil texture's stencil into a second stencil-only image... formats
    // must match, so first a scaled blit between two stencil-only renderbuffers
    T.glBindRenderbuffer(GL_RENDERBUFFER, rbo[1]);
    T.glRenderbufferStorage(GL_RENDERBUFFER, GL_STENCIL_INDEX8, N, N);
    T.glBindFramebuffer(GL_FRAMEBUFFER, fb[2]);
    T.glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_STENCIL_ATTACHMENT, GL_RENDERBUFFER, rbo[1]);
    T.glClearStencil(0x02);
    T.glDisable(GL_STENCIL_TEST);
    T.glClear(GL_STENCIL_BUFFER_BIT);
    T.glBindFramebuffer(GL_READ_FRAMEBUFFER, fb[1]);
    T.glBlitFramebuffer(0, 0, N, N, 3, 1, 13, 15, GL_STENCIL_BUFFER_BIT, GL_NEAREST);
    {
        T.glBindFramebuffer(GL_READ_FRAMEBUFFER, fb[2]);
        std::vector<uint8_t> st8((size_t)N * N);
        T.glReadPixels(0, 0, N, N, GL_STENCIL_INDEX, GL_UNSIGNED_BYTE, st8.data());
        put(st8.data(), st8.size());
    }
    // depth-stencil blits: mirrored 1:1 stencil only, then scaled depth + stencil, into a fresh D24S8 image
    GLuint dsDst;
    T.glGenTextures(1, &dsDst);
    T.glBindTexture(GL_TEXTURE_2D, dsDst);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH24_STENCIL8, N, N, 0, GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, nullptr);
    T.glBindFramebuffer(GL_FRAMEBUFFER, fb[3]);
    T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT, GL_TEXTURE_2D, dsDst, 0);
    T.glClearStencil(0);
    T.glClearDepth(0.75);
    T.glClear(GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT);
    T.glBindFramebuffer(GL_READ_FRAMEBUFFER, fb[0]);
    T.glBindFramebuffer(GL_DRAW_FRAMEBUFFER, fb[3]);
    T.glBlitFramebuffer(N, 0, 0, N, 0, 0, N, N, GL_STENCIL_BUFFER_BIT, GL_NEAREST);
    T.glBlitFramebuffer(0, 0, N - 1, N - 1, 2, 3, 9, 14, GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT, GL_NEAREST);
    {
        T.glBindFramebuffer(GL_READ_FRAMEBUFFER, fb[3]);
        std::vector<uint32_t> ds((size_t)N * N);
        T.glReadPixels(0, 0, N, N, GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, ds.data());
        put(ds.data(), ds.size() * 4);
    }
    // which source texel scaled depth and stencil blits pick (measured)
    {
        std::vector<uint32_t> src((size_t)N * N);
        for (int y = 0; y < N; y++)
            for (int x = 0; x < N; x++) src[(size_t)(y * N + x)] = ((uint32_t)(x * 1000000 + y * 1000) << 8) | (uint32_t)(y * 16 + x);
        T.glBindTexture(GL_TEXTURE_2D, tex[0]);
        T.glTexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH24_STENCIL8, N, N, 0, GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, src.data());
        // Odd source sizes: no destination pixel centre maps exactly onto a texel edge. Where one does (16 -> 7), Apple's
        // GL picks either neighbour depending on the axis (its depth / stencil blits interpolate a coordinate); vsmetal
        // always takes the upper one.
        const int rects[5][8] = {{0, 0, 15, 15, 2, 3, 9, 14}, {0, 0, 15, 15, 0, 0, 7, 7}, {0, 0, 15, 15, 0, 0, 5, 13}, {3, 1, 14, 15, 1, 2, 15, 6}, {15, 0, 0, 15, 0, 0, 7, 16}};
        for (const auto &q : rects)
            for (int m = 0; m < 2; m++) {
                T.glBindFramebuffer(GL_FRAMEBUFFER, fb[3]);
                T.glClearDepth(0.0);
                T.glClearStencil(255);
                T.glClear(GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT);
                T.glBindFramebuffer(GL_READ_FRAMEBUFFER, fb[0]);
                T.glBindFramebuffer(GL_DRAW_FRAMEBUFFER, fb[3]);
                T.glBlitFramebuffer(q[0], q[1], q[2], q[3], q[4], q[5], q[6], q[7], m ? GL_STENCIL_BUFFER_BIT : (GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT), GL_NEAREST);
                T.glBindFramebuffer(GL_READ_FRAMEBUFFER, fb[3]);
                std::vector<uint32_t> ds((size_t)N * N);
                T.glReadPixels(0, 0, N, N, GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, ds.data());
                put(ds.data(), ds.size() * 4);
            }
    }
    // show the two colour targets
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    GLuint show = program(T, kCellVS, kSwzTexFS);
    T.glUseProgram(show);
    T.glActiveTexture(GL_TEXTURE0);
    T.glBindTexture(GL_TEXTURE_2D, tex[2]);
    T.glViewport(0, 0, 64, 64);
    T.glDrawArrays(GL_TRIANGLES, 0, 3);
    T.glBindTexture(GL_TEXTURE_2D, tex[3]);
    T.glViewport(64, 0, 64, 64);
    T.glDrawArrays(GL_TRIANGLES, 0, 3);
    T.glViewport(0, 0, S, S);
    T.glPixelStorei(GL_UNPACK_ALIGNMENT, 4);
    T.glPixelStorei(GL_PACK_ALIGNMENT, 4);
    T.glClearStencil(0);
    T.glClearDepth(1.0);
    CHECK(T.glGetError() == GL_NO_ERROR, "a GL error in the depth-stencil scene");
    out.push_back(Img{"depthstencil", readGame(T, gameFb)});
    while (rb.px.size() % 4) rb.px.push_back(0);
    rb.w = (int)(rb.px.size() / 4);
    out.push_back(rb);
    T.glUseProgram(0);
    T.glBindVertexArray(0);
    T.glDeleteProgram(prog);
    T.glDeleteProgram(show);
    T.glDeleteTextures(4, tex);
    T.glDeleteTextures(1, &dsDst);
    T.glDeleteFramebuffers(4, fb);
    T.glDeleteRenderbuffers(2, rbo);
    T.glDeleteVertexArrays(1, &vao);
}

// Vertex formats: every attribute type and size the probe covers, each drawn as eight
// points into a row of an RGBA32F image and read back as floats (bit-exact against Apple's GL): normalised and
// not normalised 8/16/32-bit integers, GL_FIXED, GL_DOUBLE by glVertexAttribPointer and glVertexAttribLPointer into
// a dvec4 input, the 2_10_10_10 types normalised or not, size GL_BGRA, and glVertexAttribL* constants. Then a
// visible part: triangles whose positions are GL_FIXED / GL_DOUBLE and colours GL_BGRA bytes, in the game image.
static void sceneVertexFormats(const GLT &T, GLuint gameFb, std::vector<Img> &out) {
    constexpr int W = 8, R = 24;
    GLuint tex, fb, vao, vbo;
    T.glGenTextures(1, &tex);
    T.glBindTexture(GL_TEXTURE_2D, tex);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA32F, W, R, 0, GL_RGBA, GL_FLOAT, nullptr);
    T.glGenFramebuffers(1, &fb);
    T.glBindFramebuffer(GL_FRAMEBUFFER, fb);
    T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex, 0);
    const float clear[4] = {-99, -99, -99, -99};
    T.glClearBufferfv(GL_COLOR, 0, clear);
    T.glGenVertexArrays(1, &vao);
    T.glBindVertexArray(vao);
    T.glGenBuffers(1, &vbo);
    const char *vs = "#version 410\nlayout(location = 0) in vec4 a;\nout vec4 v;\nvoid main() { v = a; gl_Position = vec4((float(gl_VertexID) + 0.5) / 8.0 * 2.0 - 1.0, 0.0, 0.0, 1.0); gl_PointSize = 1.0; }\n";
    const char *vsd = "#version 410\nlayout(location = 0) in dvec4 a;\nout vec4 v;\nvoid main() { v = vec4(a); gl_Position = vec4((float(gl_VertexID) + 0.5) / 8.0 * 2.0 - 1.0, 0.0, 0.0, 1.0); gl_PointSize = 1.0; }\n";
    const char *fs = "#version 410\nin vec4 v;\nout vec4 o;\nvoid main() { o = v; }\n";
    GLuint p = program(T, vs, fs), pd = program(T, vsd, fs);
    int row = 0;
    auto run = [&](bool dbl, GLint size, GLenum type, GLboolean norm, int stride, const void *data, int bytes, int count) {
        T.glBindBuffer(GL_ARRAY_BUFFER, vbo);
        T.glBufferData(GL_ARRAY_BUFFER, bytes, data, GL_STATIC_DRAW);
        if (dbl) T.glVertexAttribLPointer(0, size, type, stride, nullptr);
        else T.glVertexAttribPointer(0, size, type, norm, stride, nullptr);
        T.glEnableVertexAttribArray(0);
        T.glUseProgram(dbl ? pd : p);
        T.glViewport(0, row++, W, 1);
        T.glDrawArrays(GL_POINTS, 0, count);
    };
    auto p2101010 = [](int x, int y, int z, int w) { return (uint32_t)(x & 1023) | ((uint32_t)(y & 1023) << 10) | ((uint32_t)(z & 1023) << 20) | ((uint32_t)(w & 3) << 30); };
    { int8_t d[] = {-128, -127, -1, 0, 1, 64, 127, 0}; run(false, 1, GL_BYTE, 1, 1, d, 8, 8); }
    { int16_t d[] = {-32768, -32767, -1, 0, 1, 16384, 32767, 0}; run(false, 1, GL_SHORT, 1, 2, d, 16, 8); }
    { int32_t d[] = {INT32_MIN, -2147483647, -1, 0, 1, 1073741824, 2147483647, 12345678}; run(false, 1, GL_INT, 1, 4, d, 32, 8); }
    { uint32_t d[] = {0, 1, 2, 0x7fffffff, 0x80000000u, 0xfffffffeu, 0xffffffffu, 12345678}; run(false, 1, GL_UNSIGNED_INT, 1, 4, d, 32, 8); }
    { int32_t d[] = {INT32_MIN, -16777217, -1, 0, 1, 16777217, 2147483647, 123456789}; run(false, 1, GL_INT, 0, 4, d, 32, 8); }
    { int32_t d[] = {0x10000, 0x8000, -0x10000, 1, -1, 0x7fffffff, (int32_t)0x80000000, 0x18000}; run(false, 1, GL_FIXED, 0, 4, d, 32, 8); }
    { int32_t d[] = {0x10000, 0x8000, -0x10000, 1, -1, 0x7fffffff, (int32_t)0x80000000, 0x18000}; run(false, 2, GL_FIXED, 1, 4, d, 32, 7); }
    { double d[] = {1.5, 0.1, -2.0, 1e40, -1e-50, 3.0000001, 1e-40, 16777217.0}; run(false, 1, GL_DOUBLE, 0, 8, d, 64, 8); }
    { double d[32]; for (int i = 0; i < 32; i++) d[i] = i * 0.25 - 1.0; run(false, 4, GL_DOUBLE, 0, 32, d, 256, 8); }
    { double d[24]; for (int i = 0; i < 24; i++) d[i] = i * 0.5 + 1e-3; run(false, 3, GL_DOUBLE, 0, 24, d, 192, 8); }
    { uint32_t d[] = {p2101010(-512, 511, -1, -2), p2101010(1, 2, 3, 1), p2101010(-511, 0, 256, -1), 0}; run(false, 4, GL_INT_2_10_10_10_REV, 0, 4, d, 16, 4); }
    { uint32_t d[] = {p2101010(-512, 511, -1, -2), p2101010(1, 2, 3, 1), p2101010(-511, 0, 256, -1), 0}; run(false, 4, GL_INT_2_10_10_10_REV, 1, 4, d, 16, 4); }
    { uint32_t d[] = {p2101010(1023, 511, 1, 3), p2101010(1, 2, 3, 1), p2101010(0, 1000, 256, 2), 0}; run(false, 4, GL_UNSIGNED_INT_2_10_10_10_REV, 0, 4, d, 16, 4); }
    { uint32_t d[] = {p2101010(1023, 511, 1, 3), p2101010(1, 2, 3, 1), p2101010(0, 1000, 256, 2), 0}; run(false, 4, GL_UNSIGNED_INT_2_10_10_10_REV, 1, 4, d, 16, 4); }
    { uint8_t d[] = {10, 20, 30, 40, 255, 0, 128, 1, 7, 9, 11, 13}; run(false, GL_BGRA, GL_UNSIGNED_BYTE, 1, 4, d, 12, 3); }
    { uint32_t d[] = {p2101010(-512, 511, -1, -2), p2101010(1, 2, 3, 1)}; run(false, GL_BGRA, GL_INT_2_10_10_10_REV, 1, 4, d, 8, 2); }
    { uint32_t d[] = {p2101010(1023, 511, 1, 3), p2101010(1, 2, 3, 1)}; run(false, GL_BGRA, GL_UNSIGNED_INT_2_10_10_10_REV, 1, 4, d, 8, 2); }
    { double d[] = {1.5, 0.1, -2.0, 1e40, -1e-50, 3.0000001, 1e-40, 16777217.0}; run(true, 1, GL_DOUBLE, 0, 8, d, 64, 8); }
    { double d[32]; for (int i = 0; i < 32; i++) d[i] = i * 0.25 - 1.0; run(true, 4, GL_DOUBLE, 0, 32, d, 256, 8); }
    { double d[16]; for (int i = 0; i < 16; i++) d[i] = i * 1.5 - 7; run(true, 4, GL_DOUBLE, 40, 40, d, 128, 3); } // stride larger than the data (an L size below the
    // input's leaves the rest undefined: Apple reads stale values)
    // interleaved: a byte offset into the buffer, FIXED x3 after 4 bytes of something else
    { int32_t d[16]; for (int i = 0; i < 16; i++) d[i] = (i - 5) * 0x6000; T.glBindBuffer(GL_ARRAY_BUFFER, vbo); T.glBufferData(GL_ARRAY_BUFFER, 64, d, GL_STATIC_DRAW);
      T.glVertexAttribPointer(0, 3, GL_FIXED, 0, 16, (const void *)4); T.glUseProgram(p); T.glViewport(0, row++, W, 1); T.glDrawArrays(GL_POINTS, 0, 4); }
    // the buffer changed after a draw: the converted copy follows
    { int32_t d[8]; for (int i = 0; i < 8; i++) d[i] = i * 0x4000; T.glBufferSubData(GL_ARRAY_BUFFER, 0, 32, d);
      T.glVertexAttribPointer(0, 1, GL_FIXED, 0, 4, nullptr); T.glViewport(0, row++, W, 1); T.glDrawArrays(GL_POINTS, 0, 8); }
    // L constants (array disabled)
    T.glDisableVertexAttribArray(0);
    T.glUseProgram(pd);
    T.glVertexAttribL4d(0, 1.25, 2.5, -3.0, 4.0);
    T.glVertexAttribL1d(0, 0.1);
    T.glViewport(0, row++, W, 1);
    T.glDrawArrays(GL_POINTS, 0, 1);
    T.glVertexAttribL4d(0, 1e40, -1e40, 1e-40, 5.0);
    T.glDrawArrays(GL_POINTS, 1, 1);
    Img rb{"vtxfmt", {}, W, R};
    rb.px.resize((size_t)W * R * 16);
    T.glReadPixels(0, 0, W, R, GL_RGBA, GL_FLOAT, rb.px.data());
    rb.w = W * 4; // floats compared as 4-byte words
    // queries
    {
        GLdouble d[4] = {};
        T.glVertexAttribL4d(1, 0.1, -0.2, 1e40, 7.0);
        T.glVertexAttribL1d(1, 0.3);
        T.glGetVertexAttribLdv(1, GL_CURRENT_VERTEX_ATTRIB, d);
        rb.px.insert(rb.px.end(), (const uint8_t *)d, (const uint8_t *)d + sizeof d);
        T.glVertexAttribPointer(2, GL_BGRA, GL_UNSIGNED_BYTE, GL_TRUE, 0, nullptr);
        GLint q[3] = {};
        T.glGetVertexAttribiv(2, GL_VERTEX_ATTRIB_ARRAY_SIZE, &q[0]);
        T.glGetVertexAttribiv(2, GL_VERTEX_ATTRIB_ARRAY_STRIDE, &q[1]);
        T.glVertexAttribLPointer(3, 3, GL_DOUBLE, 0, nullptr);
        T.glGetVertexAttribiv(3, GL_VERTEX_ATTRIB_ARRAY_TYPE, &q[2]);
        rb.px.insert(rb.px.end(), (const uint8_t *)q, (const uint8_t *)q + sizeof q);
        GLint e[8];
        T.glVertexAttribPointer(4, GL_BGRA, GL_UNSIGNED_BYTE, GL_FALSE, 0, nullptr); e[0] = (GLint)T.glGetError();
        T.glVertexAttribPointer(4, GL_BGRA, GL_BYTE, GL_TRUE, 0, nullptr); e[1] = (GLint)T.glGetError();
        T.glVertexAttribIPointer(4, GL_BGRA, GL_UNSIGNED_BYTE, 0, nullptr); e[2] = (GLint)T.glGetError();
        T.glVertexAttribLPointer(4, 4, GL_FLOAT, 0, nullptr); e[3] = (GLint)T.glGetError();
        T.glVertexAttribLPointer(4, GL_BGRA, GL_DOUBLE, 0, nullptr); e[4] = (GLint)T.glGetError();
        T.glVertexAttribPointer(4, 3, GL_UNSIGNED_INT_10F_11F_11F_REV, GL_FALSE, 0, nullptr); e[5] = (GLint)T.glGetError();
        T.glVertexAttribPointer(4, 3, GL_INT_2_10_10_10_REV, GL_TRUE, 0, nullptr); e[6] = (GLint)T.glGetError();
        T.glVertexAttribL1d(16, 1.0); e[7] = (GLint)T.glGetError();
        rb.px.insert(rb.px.end(), (const uint8_t *)e, (const uint8_t *)e + sizeof e);
        rb.w = (int)(rb.px.size() / 4);
        rb.h = 1;
    }
    // visible part
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    T.glViewport(0, 0, S, S);
    T.glClearColor(0.05f, 0.05f, 0.1f, 1.0f);
    T.glClear(GL_COLOR_BUFFER_BIT);
    const char *vs2 = "#version 410\nlayout(location = 0) in vec2 pos;\nlayout(location = 1) in vec4 col;\nlayout(location = 2) in dvec2 off;\nout vec4 v;\n"
                      "void main() { v = col; gl_Position = vec4(pos + vec2(off), 0.0, 1.0); }\n";
    GLuint p2 = program(T, vs2, fs);
    T.glUseProgram(p2);
    GLuint b3[3];
    T.glGenBuffers(3, b3);
    int32_t pos[12] = {-0x10000, -0x10000, 0x8000, -0x10000, -0x10000, 0x8000, 0x10000, 0x10000, -0x8000, 0x10000, 0x10000, -0x8000};
    uint8_t col[24] = {255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 40, 200, 120, 255, 200, 40, 250, 128, 90, 90, 90, 255};
    double off[12] = {0.05, 0.02, 0.05, 0.02, 0.05, 0.02, -0.03, -0.01, -0.03, -0.01, -0.03, -0.01};
    T.glBindBuffer(GL_ARRAY_BUFFER, b3[0]);
    T.glBufferData(GL_ARRAY_BUFFER, sizeof pos, pos, GL_STATIC_DRAW);
    T.glVertexAttribPointer(0, 2, GL_FIXED, GL_FALSE, 0, nullptr);
    T.glEnableVertexAttribArray(0);
    T.glBindBuffer(GL_ARRAY_BUFFER, b3[1]);
    T.glBufferData(GL_ARRAY_BUFFER, sizeof col, col, GL_STATIC_DRAW);
    T.glVertexAttribPointer(1, GL_BGRA, GL_UNSIGNED_BYTE, GL_TRUE, 0, nullptr);
    T.glEnableVertexAttribArray(1);
    T.glBindBuffer(GL_ARRAY_BUFFER, b3[2]);
    T.glBufferData(GL_ARRAY_BUFFER, sizeof off, off, GL_STATIC_DRAW);
    T.glVertexAttribLPointer(2, 2, GL_DOUBLE, 0, nullptr);
    T.glEnableVertexAttribArray(2);
    T.glDrawArrays(GL_TRIANGLES, 0, 6);
    CHECK(T.glGetError() == GL_NO_ERROR, "a GL error in the vertex format scene");
    out.push_back(Img{"vtxformats", readGame(T, gameFb)});
    out.push_back(rb);
    for (int i = 0; i < 5; i++) T.glDisableVertexAttribArray((GLuint)i);
    T.glVertexAttrib4f(0, 0, 0, 0, 1);
    T.glVertexAttrib4f(1, 0, 0, 0, 1);
    T.glUseProgram(0);
    T.glBindVertexArray(0);
    T.glDeleteProgram(p);
    T.glDeleteProgram(pd);
    T.glDeleteProgram(p2);
    T.glDeleteBuffers(3, b3);
    T.glDeleteBuffers(1, &vbo);
    T.glDeleteVertexArrays(1, &vao);
    T.glDeleteFramebuffers(1, &fb);
    T.glDeleteTextures(1, &tex);
}

// Indirect draws (measured): glDrawArraysIndirect / glDrawElementsIndirect commands
// with instance counts, base vertices and nonzero base instances (Apple adds them to gl_InstanceID and to instanced
// attribute fetches), byte indices, primitive restart, a mapped indirect buffer, the errors; points summed by
// additive blending into an RGBA32F row each, read back as floats. Then instanced triangles in the game image.
static void sceneIndirect(const GLT &T, GLuint gameFb, std::vector<Img> &out) {
    constexpr int W = 16, R = 32;
    GLuint tex, fb, vao, ib, eb, vb, kb;
    T.glGenTextures(1, &tex);
    T.glBindTexture(GL_TEXTURE_2D, tex);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA32F, W, R, 0, GL_RGBA, GL_FLOAT, nullptr);
    T.glGenFramebuffers(1, &fb);
    T.glBindFramebuffer(GL_FRAMEBUFFER, fb);
    T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex, 0);
    const float zero[4] = {0, 0, 0, 0};
    T.glClearBufferfv(GL_COLOR, 0, zero);
    T.glEnable(GL_BLEND);
    T.glBlendFunc(GL_ONE, GL_ONE);
    const char *vs = "#version 410\nlayout(location=0) in float x;\nlayout(location=1) in float k;\nout float v;\n"
                     "void main(){ v = 1.0 + float(gl_InstanceID) * 16.0 + float(gl_VertexID) * 1000.0 + k * 100000.0;"
                     " gl_Position = vec4((x + 0.5) / 16.0 * 2.0 - 1.0, 0.0, 0.0, 1.0); gl_PointSize = 1.0; }\n";
    const char *fs = "#version 410\nin float v;\nout vec4 o;\nvoid main(){ o = vec4(v, 0.0, 0.0, 1.0); }\n";
    GLuint p = program(T, vs, fs);
    T.glUseProgram(p);
    T.glGenVertexArrays(1, &vao);
    T.glBindVertexArray(vao);
    T.glGenBuffers(1, &ib);
    T.glGenBuffers(1, &eb);
    T.glGenBuffers(1, &vb);
    T.glGenBuffers(1, &kb);
    float xs[16], ks[16];
    for (int i = 0; i < 16; i++) { xs[i] = (float)i; ks[i] = (float)(i % 5); }
    T.glBindBuffer(GL_ARRAY_BUFFER, vb);
    T.glBufferData(GL_ARRAY_BUFFER, sizeof xs, xs, GL_STATIC_DRAW);
    T.glVertexAttribPointer(0, 1, GL_FLOAT, GL_FALSE, 0, nullptr);
    T.glEnableVertexAttribArray(0);
    T.glBindBuffer(GL_ARRAY_BUFFER, kb);
    T.glBufferData(GL_ARRAY_BUFFER, sizeof ks, ks, GL_STATIC_DRAW);
    T.glVertexAttribPointer(1, 1, GL_FLOAT, GL_FALSE, 0, nullptr);
    T.glVertexAttrib4f(1, 0, 0, 0, 1);
    const uint16_t idx[8] = {3, 5, 7, 9, 0xFFFF, 11, 2, 1};
    T.glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, eb);
    T.glBufferData(GL_ELEMENT_ARRAY_BUFFER, sizeof idx, idx, GL_STATIC_DRAW);
    const uint32_t cmds[32] = {3, 2, 4, 0,   2, 1, 10, 0,   0, 5, 1, 0,   4, 3, 1, 7,
                               4, 2, 0, 2, 0,   3, 1, 5, (uint32_t)-1, 0,   6, 1, 0, 0, 3,   0};
    T.glBindBuffer(GL_DRAW_INDIRECT_BUFFER, ib);
    T.glBufferData(GL_DRAW_INDIRECT_BUFFER, sizeof cmds, cmds, GL_STATIC_DRAW);
    Img rb{"indirectread", {}, 0, 1};
    auto put = [&](const void *d, size_t n) { rb.px.insert(rb.px.end(), (const uint8_t *)d, (const uint8_t *)d + n); };
    GLint bind = -1;
    T.glGetIntegerv(GL_DRAW_INDIRECT_BUFFER_BINDING, &bind);
    put(&bind, 4);
    int row = 0;
    std::vector<GLint> errs;
    auto next = [&]() { T.glViewport(0, row++, W, 1); };
    auto err = [&]() { errs.push_back((GLint)T.glGetError()); };
    next(); T.glDrawArraysIndirect(GL_POINTS, (const void *)0); err();
    next(); T.glDrawArraysIndirect(GL_POINTS, (const void *)16); err();
    next(); T.glDrawArraysIndirect(GL_POINTS, (const void *)32); err();
    next(); T.glDrawArraysIndirect(GL_POINTS, (const void *)48); err();
    next(); T.glDrawArraysIndirect(GL_POINTS, (const void *)2); err();
    next(); T.glDrawArraysIndirect(GL_POINTS, (const void *)120); err();
    next(); T.glDrawArraysIndirect(GL_POINTS, (const void *)(intptr_t)-16); err();
    next(); T.glDrawArraysIndirect(0x99, (const void *)0); err();
    next(); T.glDrawElementsIndirect(GL_POINTS, GL_UNSIGNED_SHORT, (const void *)64); err();
    next(); T.glDrawElementsIndirect(GL_POINTS, GL_UNSIGNED_SHORT, (const void *)84); err();
    T.glEnable(GL_PRIMITIVE_RESTART);
    T.glPrimitiveRestartIndex(0xFFFF);
    next(); T.glDrawElementsIndirect(GL_POINTS, GL_UNSIGNED_SHORT, (const void *)104); err();
    next(); T.glDrawElementsIndirect(GL_TRIANGLE_STRIP, GL_UNSIGNED_SHORT, (const void *)104); err(); // nothing visible, no error
    T.glDisable(GL_PRIMITIVE_RESTART);
    next(); T.glDrawElementsIndirect(GL_POINTS, GL_UNSIGNED_BYTE, (const void *)64); err();
    next(); T.glDrawElementsIndirect(GL_POINTS, GL_FLOAT, (const void *)64); err();
    next(); T.glDrawElementsIndirect(GL_POINTS, GL_UNSIGNED_SHORT, (const void *)66); err();
    next(); T.glDrawElementsIndirect(GL_POINTS, GL_UNSIGNED_SHORT, (const void *)112); err();
    // instanced attribute with divisors 1 and 2 and base instances
    T.glEnableVertexAttribArray(1);
    for (int d = 1; d <= 2; d++) {
        T.glVertexAttribDivisor(1, (GLuint)d);
        for (uint32_t base : {0u, 2u, 5u}) {
            const uint32_t c[4] = {2, 3, 6, base};
            T.glBufferSubData(GL_DRAW_INDIRECT_BUFFER, 0, 16, c);
            next(); T.glDrawArraysIndirect(GL_POINTS, (const void *)0); err();
            const uint32_t e[5] = {3, 2, 0, 1, base};
            T.glBufferSubData(GL_DRAW_INDIRECT_BUFFER, 108, 20, e);
            next(); T.glDrawElementsIndirect(GL_POINTS, GL_UNSIGNED_SHORT, (const void *)108); err();
        }
    }
    T.glDisableVertexAttribArray(1);
    // a mapped indirect buffer is read (Apple), the element buffer unbound, VAO 0, no indirect buffer
    T.glBufferSubData(GL_DRAW_INDIRECT_BUFFER, 0, 16, cmds);
    void *m = T.glMapBufferRange(GL_DRAW_INDIRECT_BUFFER, 0, 16, GL_MAP_READ_BIT);
    next(); T.glDrawArraysIndirect(GL_POINTS, (const void *)0); err();
    T.glUnmapBuffer(GL_DRAW_INDIRECT_BUFFER);
    (void)m;
    T.glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, 0);
    next(); T.glDrawElementsIndirect(GL_POINTS, GL_UNSIGNED_SHORT, (const void *)64); err();
    T.glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, eb);
    T.glBindVertexArray(0);
    next(); T.glDrawArraysIndirect(GL_POINTS, (const void *)0); err();
    T.glBindVertexArray(vao);
    T.glBindBuffer(GL_DRAW_INDIRECT_BUFFER, 0);
    next(); T.glDrawArraysIndirect(GL_POINTS, (const void *)0); err();
    T.glGetIntegerv(GL_DRAW_INDIRECT_BUFFER_BINDING, &bind);
    put(&bind, 4);
    std::vector<float> f((size_t)W * R * 4);
    T.glReadPixels(0, 0, W, R, GL_RGBA, GL_FLOAT, f.data());
    put(f.data(), f.size() * 4);
    put(errs.data(), errs.size() * 4);
    rb.w = (int)(rb.px.size() / 4);
    T.glDisable(GL_BLEND);
    // visible: a 4 x 4 grid of instanced triangles from one indirect command with a base instance
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    T.glViewport(0, 0, S, S);
    T.glClearColor(0.1f, 0.1f, 0.12f, 1.0f);
    T.glClear(GL_COLOR_BUFFER_BIT);
    const char *vs2 = "#version 410\nlayout(location=0) in vec2 pos;\nlayout(location=1) in vec3 col;\nout vec3 c;\n"
                      "void main(){ int i = gl_InstanceID; vec2 cell = vec2(i % 4, (i / 4) % 4); c = col;"
                      " gl_Position = vec4((pos * 0.2 + cell * 0.45 - 0.7), 0.0, 1.0); }\n";
    const char *fs2 = "#version 410\nin vec3 c;\nout vec4 o;\nvoid main(){ o = vec4(c, 1.0); }\n";
    GLuint p2 = program(T, vs2, fs2);
    T.glUseProgram(p2);
    const float tri[6] = {-1, -1, 1, -1, 0, 1};
    float cols[24 * 3];
    for (int i = 0; i < 24; i++) { cols[i * 3] = (float)(i % 3) * 0.5f; cols[i * 3 + 1] = (float)(i % 5) * 0.25f; cols[i * 3 + 2] = 1.0f - (float)i / 24.0f; }
    GLuint b2[3];
    T.glGenBuffers(3, b2);
    T.glBindBuffer(GL_ARRAY_BUFFER, b2[0]);
    T.glBufferData(GL_ARRAY_BUFFER, sizeof tri, tri, GL_STATIC_DRAW);
    T.glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, nullptr);
    T.glBindBuffer(GL_ARRAY_BUFFER, b2[1]);
    T.glBufferData(GL_ARRAY_BUFFER, sizeof cols, cols, GL_STATIC_DRAW);
    T.glVertexAttribPointer(1, 3, GL_FLOAT, GL_FALSE, 0, nullptr);
    T.glEnableVertexAttribArray(1);
    T.glVertexAttribDivisor(1, 1);
    const uint32_t draw[4] = {3, 13, 0, 3}; // 13 instances from base instance 3
    T.glBindBuffer(GL_DRAW_INDIRECT_BUFFER, b2[2]);
    T.glBufferData(GL_DRAW_INDIRECT_BUFFER, sizeof draw, draw, GL_STATIC_DRAW);
    T.glDrawArraysIndirect(GL_TRIANGLES, nullptr);
    CHECK(T.glGetError() == GL_NO_ERROR, "a GL error in the indirect scene");
    out.push_back(Img{"indirect", readGame(T, gameFb)});
    out.push_back(rb);
    T.glVertexAttribDivisor(1, 0);
    T.glDisableVertexAttribArray(0);
    T.glDisableVertexAttribArray(1);
    T.glBindBuffer(GL_DRAW_INDIRECT_BUFFER, 0);
    T.glUseProgram(0);
    T.glBindVertexArray(0);
    T.glDeleteProgram(p);
    T.glDeleteProgram(p2);
    T.glDeleteBuffers(3, b2);
    GLuint bs[4] = {ib, eb, vb, kb};
    T.glDeleteBuffers(4, bs);
    T.glDeleteVertexArrays(1, &vao);
    T.glDeleteFramebuffers(1, &fb);
    T.glDeleteTextures(1, &tex);
}

// Logic operations (measured): the 16 operations on RGBA8, a sweep of source values
// for the float -> fixed-point rounding, RGB565 / RGB10_A2 / RGBA16 / R8 / RGBA4 attachments, blending on (skipped),
// a float attachment (ignored), integer attachments, two draw buffers at once; read back raw. Then
// glClampColor(GL_CLAMP_READ_COLOR) reads of a float buffer, and a visible XOR pattern in the game image.
static void sceneLogicOp(const GLT &T, GLuint gameFb, std::vector<Img> &out) {
    constexpr int W = 16;
    GLuint vao;
    T.glGenVertexArrays(1, &vao);
    T.glBindVertexArray(vao);
    const char *vs = "#version 410\nvoid main(){ vec2 q = vec2((gl_VertexID & 1) * 4 - 1, (gl_VertexID & 2) * 2 - 1); gl_Position = vec4(q, 0.0, 1.0); }\n";
    const char *fs = "#version 410\nuniform vec4 c[16];\nlayout(location = 0) out vec4 o;\nlayout(location = 1) out vec4 o1;\n"
                     "void main(){ int i = int(gl_FragCoord.x) & 15; o = c[i]; o1 = c[15 - i]; }\n";
    const char *fsi = "#version 410\nuniform uvec4 c;\nout uvec4 o;\nvoid main(){ o = c + uvec4(uint(gl_FragCoord.x)); }\n";
    const char *fss = "#version 410\nuniform ivec4 c;\nout ivec4 o;\nvoid main(){ o = c - ivec4(int(gl_FragCoord.x) * 37); }\n";
    GLuint p = program(T, vs, fs), pi = program(T, vs, fsi), ps = program(T, vs, fss);
    float cs[16 * 4];
    for (int i = 0; i < 16 * 4; i++) cs[i] = (float)((i * 37 + 11) % 97) / 96.0f * 1.2f - 0.1f; // includes values outside [0, 1]
    cs[0] = 0x33 / 255.0f; cs[1] = 0xf0 / 255.0f; cs[2] = 0.5f; cs[3] = 1.0f;
    for (int i = 4; i < 16; i++) cs[i * 4 + 1] = ((float)(i * 16) + 0.5f) / 255.0f; // ties
    T.glUseProgram(p);
    T.glUniform4fv(T.glGetUniformLocation(p, "c"), 16, cs);
    T.glDisable(GL_DITHER); // Apple dithers 4/5/6-bit targets (vsmetal never does:)
    Img rb{"logicread", {}, 0, 1};
    auto put = [&](const void *d, size_t n) { rb.px.insert(rb.px.end(), (const uint8_t *)d, (const uint8_t *)d + n); };
    GLuint tex[3], fb;
    T.glGenTextures(3, tex);
    T.glGenFramebuffers(1, &fb);
    T.glBindFramebuffer(GL_FRAMEBUFFER, fb);
    T.glViewport(0, 0, W, 1);
    struct Fmt { GLenum internal, format, type; int bytes; };
    // Not RGB565 / RGBA4 / RGB5_A1 / RGB10_A2: Apple's logic operation on them behaves as if on 8-bit values (the
    // destination keeps its 8-bit clear value); vsmetal applies GL's rule on the stored bits.
    const Fmt fmts[] = {{GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, 4}, {GL_RGBA16, GL_RGBA, GL_UNSIGNED_SHORT, 8}, {GL_R8, GL_RED, GL_UNSIGNED_BYTE, 1},
                        {GL_RG8, GL_RG, GL_UNSIGNED_BYTE, 2}};
    const GLenum ops[16] = {GL_CLEAR, GL_AND, GL_AND_REVERSE, GL_COPY, GL_AND_INVERTED, GL_NOOP, GL_XOR, GL_OR, GL_NOR, GL_EQUIV, GL_INVERT, GL_OR_REVERSE,
                            GL_COPY_INVERTED, GL_OR_INVERTED, GL_NAND, GL_SET};
    for (const Fmt &f : fmts) {
        T.glBindTexture(GL_TEXTURE_2D, tex[0]);
        T.glTexImage2D(GL_TEXTURE_2D, 0, f.internal, W, 1, 0, f.format, f.type, nullptr);
        T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex[0], 0);
        const bool all = f.internal == GL_RGBA8;
        for (int k = 0; k < 16; k++) {
            if (!all && ops[k] != GL_XOR && ops[k] != GL_AND_REVERSE && ops[k] != GL_INVERT) continue;
            T.glClearColor(0x5a / 255.0f, 0xc3 / 255.0f, 0x0f / 255.0f, 0x81 / 255.0f);
            T.glClear(GL_COLOR_BUFFER_BIT);
            T.glEnable(GL_COLOR_LOGIC_OP);
            T.glLogicOp(ops[k]);
            T.glDrawArrays(GL_TRIANGLES, 0, 3);
            T.glDisable(GL_COLOR_LOGIC_OP);
            std::vector<uint8_t> px((size_t)W * f.bytes);
            T.glReadPixels(0, 0, W, 1, f.format, f.type, px.data());
            put(px.data(), px.size());
        }
    }
    // blending on (skipped for the logic attachment), a float attachment (logic op ignored, blending applies), MRT
    T.glBindTexture(GL_TEXTURE_2D, tex[0]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, W, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    T.glBindTexture(GL_TEXTURE_2D, tex[1]);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA16F, W, 1, 0, GL_RGBA, GL_FLOAT, nullptr);
    T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex[0], 0);
    T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT1, GL_TEXTURE_2D, tex[1], 0);
    const GLenum bufs[2] = {GL_COLOR_ATTACHMENT0, GL_COLOR_ATTACHMENT1};
    T.glDrawBuffers(2, bufs);
    T.glClearColor(0x5a / 255.0f, 0xc3 / 255.0f, 0x0f / 255.0f, 0x81 / 255.0f);
    T.glClear(GL_COLOR_BUFFER_BIT);
    T.glEnable(GL_BLEND);
    T.glBlendFunc(GL_ONE, GL_ONE);
    T.glEnable(GL_COLOR_LOGIC_OP);
    T.glLogicOp(GL_XOR);
    T.glDrawArrays(GL_TRIANGLES, 0, 3);
    T.glLogicOp(GL_OR_INVERTED);
    T.glDrawArrays(GL_TRIANGLES, 0, 3);
    T.glDisable(GL_COLOR_LOGIC_OP);
    T.glDisable(GL_BLEND);
    {
        std::vector<uint8_t> a((size_t)W * 4);
        T.glReadBuffer(GL_COLOR_ATTACHMENT0);
        T.glReadPixels(0, 0, W, 1, GL_RGBA, GL_UNSIGNED_BYTE, a.data());
        put(a.data(), a.size());
        std::vector<float> b((size_t)W * 4);
        T.glReadBuffer(GL_COLOR_ATTACHMENT1);
        T.glReadPixels(0, 0, W, 1, GL_RGBA, GL_FLOAT, b.data());
        put(b.data(), b.size() * 4);
        T.glReadBuffer(GL_COLOR_ATTACHMENT0);
    }
    const GLenum one[1] = {GL_COLOR_ATTACHMENT0};
    T.glDrawBuffers(1, one);
    T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT1, GL_TEXTURE_2D, 0, 0);
    // integer attachments
    const GLenum iops[3] = {GL_XOR, GL_INVERT, GL_NAND};
    for (int u = 0; u < 2; u++) {
        for (GLenum internal : {u ? GL_RGBA8UI : GL_RGBA8I, u ? GL_RGBA16UI : GL_RGBA16I}) {
            T.glBindTexture(GL_TEXTURE_2D, tex[2]);
            T.glTexImage2D(GL_TEXTURE_2D, 0, internal, W, 1, 0, GL_RGBA_INTEGER, u ? GL_UNSIGNED_BYTE : GL_BYTE, nullptr);
            T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex[2], 0);
            for (GLenum op : iops) {
                const GLint ci[4] = {0x5a, -61, 0x0f, -127};
                const GLuint cu[4] = {0x5a, 0xc3, 0x0f, 0x81};
                if (u) T.glClearBufferuiv(GL_COLOR, 0, cu);
                else T.glClearBufferiv(GL_COLOR, 0, ci);
                if (u) { T.glUseProgram(pi); T.glUniform4ui(T.glGetUniformLocation(pi, "c"), 0x33, 0xf0, 0x80, 0xff); }
                else { T.glUseProgram(ps); T.glUniform4i(T.glGetUniformLocation(ps, "c"), 0x33, -16, 100, -1); }
                T.glEnable(GL_COLOR_LOGIC_OP);
                T.glLogicOp(op);
                T.glDrawArrays(GL_TRIANGLES, 0, 3);
                T.glDisable(GL_COLOR_LOGIC_OP);
                std::vector<GLint> px((size_t)W * 4);
                T.glReadPixels(0, 0, W, 1, GL_RGBA_INTEGER, GL_INT, px.data());
                put(px.data(), px.size() * 4);
            }
        }
    }
    // glClampColor(GL_CLAMP_READ_COLOR)
    T.glBindTexture(GL_TEXTURE_2D, tex[1]);
    T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex[1], 0);
    T.glClearColor(-0.5f, 0.5f, 2.0f, 1.0f);
    T.glClear(GL_COLOR_BUFFER_BIT);
    for (GLenum m : {GL_FIXED_ONLY, GL_TRUE, GL_FALSE}) {
        T.glClampColor(GL_CLAMP_READ_COLOR, m);
        float f4[4];
        uint16_t h4[4];
        T.glReadPixels(1, 0, 1, 1, GL_RGBA, GL_FLOAT, f4);
        T.glReadPixels(1, 0, 1, 1, GL_RGBA, GL_HALF_FLOAT, h4);
        put(f4, 16);
        put(h4, 8);
    }
    T.glClampColor(GL_CLAMP_READ_COLOR, GL_FIXED_ONLY);
    while (rb.px.size() % 4) rb.px.push_back(0);
    rb.w = (int)(rb.px.size() / 4);
    // visible: stripes drawn with XOR over a gradient in the game image
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    T.glViewport(0, 0, S, S);
    T.glClearColor(0.2f, 0.4f, 0.6f, 1.0f);
    T.glClear(GL_COLOR_BUFFER_BIT);
    T.glUseProgram(p);
    T.glEnable(GL_COLOR_LOGIC_OP);
    T.glLogicOp(GL_XOR);
    T.glViewport(8, 8, 16, 112);
    T.glDrawArrays(GL_TRIANGLES, 0, 3);
    T.glLogicOp(GL_INVERT);
    T.glViewport(40, 20, 48, 48);
    T.glDrawArrays(GL_TRIANGLES, 0, 3);
    T.glLogicOp(GL_AND);
    T.glViewport(64, 64, 56, 40);
    T.glDrawArrays(GL_TRIANGLES, 0, 3);
    T.glDisable(GL_COLOR_LOGIC_OP);
    T.glEnable(GL_DITHER);
    T.glViewport(0, 0, S, S);
    CHECK(T.glGetError() == GL_NO_ERROR, "a GL error in the logic-op scene");
    out.push_back(Img{"logicop", readGame(T, gameFb)});
    out.push_back(rb);
    T.glUseProgram(0);
    T.glBindVertexArray(0);
    T.glDeleteProgram(p);
    T.glDeleteProgram(pi);
    T.glDeleteProgram(ps);
    T.glDeleteTextures(3, tex);
    T.glDeleteFramebuffers(1, &fb);
    T.glDeleteVertexArrays(1, &vao);
}

// multisampling. A 4x renderbuffer framebuffer (colour + depth) with edges, depth testing and alpha to
// coverage, resolved by glBlitFramebuffer into the game framebuffer; a 4x texture rendered with per-sample values
// (gl_SampleID) and read back with texelFetch(sampler2DMS) sample by sample; the queries ("msread").
static void sceneMsaa(const GLT &T, GLuint gameFb, std::vector<Img> &out) {
    GLuint vao;
    T.glGenVertexArrays(1, &vao);
    T.glBindVertexArray(vao);
    const char *vsTri = "#version 410\nuniform vec2 v[3];\nuniform float z;\nvoid main(){ gl_Position = vec4(v[gl_VertexID], z, 1.0); }\n";
    const char *fsCol = "#version 410\nuniform vec4 c;\nout vec4 o;\nvoid main(){ o = c; }\n";
    const char *fsAlpha = "#version 410\nuniform vec4 c;\nout vec4 o;\nvoid main(){ o = vec4(c.rgb, fract(gl_FragCoord.x / 64.0)); }\n";
    const char *fsSample = "#version 410\nout vec4 o;\nvoid main(){ o = vec4(float(gl_SampleID) / 3.0, gl_SamplePosition, 1.0); }\n";
    const char *vsFull = "#version 410\nvoid main(){ vec2 q = vec2((gl_VertexID & 1) * 4 - 1, (gl_VertexID & 2) * 2 - 1); gl_Position = vec4(q, 0.0, 1.0); }\n";
    const char *fsFetch = "#version 410\nuniform sampler2DMS t;\nuniform int s;\nout vec4 o;\n"
                          "void main(){ ivec2 p = ivec2(gl_FragCoord.xy) % 64; o = s < 4 ? texelFetch(t, p, s)"
                          " : (texelFetch(t, p, 0) + texelFetch(t, p, 1) + texelFetch(t, p, 2) + texelFetch(t, p, 3)) * 0.25; }\n";
    GLuint pc = program(T, vsTri, fsCol), pa = program(T, vsTri, fsAlpha), psmp = program(T, vsFull, fsSample), pf = program(T, vsFull, fsFetch);
    Img rd{"msread", {}, 0, 1};
    auto put = [&](const void *d, size_t n) { rd.px.insert(rd.px.end(), (const uint8_t *)d, (const uint8_t *)d + n); };
    auto putInt = [&](GLint v) { put(&v, 4); };

    GLuint rb[2], fb[2], tex;
    T.glGenRenderbuffers(2, rb);
    T.glBindRenderbuffer(GL_RENDERBUFFER, rb[0]);
    T.glGenFramebuffers(2, fb);
    T.glBindFramebuffer(GL_FRAMEBUFFER, fb[0]);
    // Completeness of mixed requests: colour asks for c samples, depth for d (Apple stores 1 -> 2, 3 -> 4).
    const int mix[][2] = {{3, 4}, {4, 3}, {1, 2}, {3, 3}, {2, 4}};
    for (const auto &m : mix) {
        T.glBindRenderbuffer(GL_RENDERBUFFER, rb[0]);
        T.glRenderbufferStorageMultisample(GL_RENDERBUFFER, m[0], GL_RGBA8, S, S);
        T.glBindRenderbuffer(GL_RENDERBUFFER, rb[1]);
        T.glRenderbufferStorageMultisample(GL_RENDERBUFFER, m[1], GL_DEPTH_COMPONENT24, S, S);
        T.glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, rb[0]);
        T.glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, rb[1]);
        putInt((GLint)T.glCheckFramebufferStatus(GL_FRAMEBUFFER));
    }
    T.glBindRenderbuffer(GL_RENDERBUFFER, rb[0]);
    T.glRenderbufferStorageMultisample(GL_RENDERBUFFER, 4, GL_RGBA8, S, S);
    T.glBindRenderbuffer(GL_RENDERBUFFER, rb[1]);
    T.glRenderbufferStorageMultisample(GL_RENDERBUFFER, 4, GL_DEPTH_COMPONENT24, S, S);
    putInt((GLint)T.glCheckFramebufferStatus(GL_FRAMEBUFFER));
    GLint n = -1;
    T.glGetIntegerv(GL_SAMPLES, &n);
    putInt(n);
    for (GLuint i = 0; i < 4; i++) {
        float pos[2] = {-1, -1};
        T.glGetMultisamplefv(GL_SAMPLE_POSITION, i, pos);
        put(pos, 8);
    }
    T.glViewport(0, 0, S, S);
    T.glClearColor(0.1f, 0.1f, 0.2f, 1.0f);
    T.glClearDepth(1.0);
    T.glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
    T.glEnable(GL_DEPTH_TEST);
    T.glDepthFunc(GL_LESS);
    struct Tri { float v[6]; float z; float c[4]; };
    const Tri tris[] = {{{-0.9f, -0.8f, 0.85f, -0.3f, -0.2f, 0.9f}, 0.2f, {1.0f, 0.3f, 0.1f, 1}},
                        {{-0.7f, 0.6f, 0.9f, 0.85f, 0.1f, -0.95f}, 0.0f, {0.2f, 0.9f, 0.4f, 1}},
                        {{-0.95f, 0.05f, 0.95f, 0.12f, 0.0f, 0.13f}, -0.5f, {0.9f, 0.9f, 0.9f, 1}}}; // a thin sliver
    T.glUseProgram(pc);
    for (const Tri &t : tris) {
        T.glUniform2fv(T.glGetUniformLocation(pc, "v"), 3, t.v);
        T.glUniform1f(T.glGetUniformLocation(pc, "z"), t.z);
        T.glUniform4f(T.glGetUniformLocation(pc, "c"), t.c[0], t.c[1], t.c[2], t.c[3]);
        T.glDrawArrays(GL_TRIANGLES, 0, 3);
    }
    // Alpha to coverage across a band (alpha ramps along x).
    T.glUseProgram(pa);
    const float band[6] = {-1.0f, -1.0f, 1.0f, -1.0f, 1.0f, -0.6f};
    T.glUniform2fv(T.glGetUniformLocation(pa, "v"), 3, band);
    T.glUniform1f(T.glGetUniformLocation(pa, "z"), -0.9f);
    T.glUniform4f(T.glGetUniformLocation(pa, "c"), 0.3f, 0.5f, 1.0f, 1.0f);
    T.glEnable(GL_SAMPLE_ALPHA_TO_COVERAGE);
    T.glDrawArrays(GL_TRIANGLES, 0, 3);
    T.glDisable(GL_SAMPLE_ALPHA_TO_COVERAGE);
    T.glDisable(GL_DEPTH_TEST);
    uint8_t px[4];
    T.glReadPixels(0, 0, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
    putInt((GLint)T.glGetError()); // GL_INVALID_OPERATION: a multisampled read framebuffer
    T.glBindFramebuffer(GL_READ_FRAMEBUFFER, fb[0]);
    T.glBindFramebuffer(GL_DRAW_FRAMEBUFFER, gameFb);
    T.glBlitFramebuffer(0, 0, S, S, 0, 0, S / 2, S / 2, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    putInt((GLint)T.glGetError()); // GL_INVALID_OPERATION: a scaled resolve
    T.glBlitFramebuffer(0, 0, S, S, 0, 0, S, S, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    putInt((GLint)T.glGetError());
    out.push_back(Img{"msaa", readGame(T, gameFb)});

    // A 4x multisample texture: per-sample values, then each sample (and their average) fetched into a quadrant.
    T.glGenTextures(1, &tex);
    T.glBindTexture(GL_TEXTURE_2D_MULTISAMPLE, tex);
    T.glTexImage2DMultisample(GL_TEXTURE_2D_MULTISAMPLE, 4, GL_RGBA8, 64, 64, GL_TRUE);
    GLint ts = -1;
    T.glGetTexLevelParameteriv(GL_TEXTURE_2D_MULTISAMPLE, 0, GL_TEXTURE_SAMPLES, &ts);
    putInt(ts);
    T.glBindFramebuffer(GL_FRAMEBUFFER, fb[1]);
    T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D_MULTISAMPLE, tex, 0);
    putInt((GLint)T.glCheckFramebufferStatus(GL_FRAMEBUFFER));
    T.glViewport(0, 0, 64, 64);
    T.glClearColor(0, 0, 0, 1);
    T.glClear(GL_COLOR_BUFFER_BIT);
    T.glUseProgram(psmp);
    T.glDrawArrays(GL_TRIANGLES, 0, 3);
    T.glUseProgram(pc); // and an edge over it
    const float edge[6] = {-1.0f, -1.0f, 0.9f, -1.0f, -1.0f, 0.75f};
    T.glUniform2fv(T.glGetUniformLocation(pc, "v"), 3, edge);
    T.glUniform1f(T.glGetUniformLocation(pc, "z"), 0.0f);
    T.glUniform4f(T.glGetUniformLocation(pc, "c"), 1.0f, 1.0f, 0.0f, 1.0f);
    T.glDrawArrays(GL_TRIANGLES, 0, 3);
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    T.glClearColor(0, 0, 0, 1);
    T.glClear(GL_COLOR_BUFFER_BIT);
    T.glUseProgram(pf);
    T.glActiveTexture(GL_TEXTURE0);
    T.glBindTexture(GL_TEXTURE_2D_MULTISAMPLE, tex);
    T.glUniform1i(T.glGetUniformLocation(pf, "t"), 0);
    for (int q = 0; q < 5; q++) {
        T.glUniform1i(T.glGetUniformLocation(pf, "s"), q);
        if (q < 4) T.glViewport((q & 1) * 64, (q >> 1) * 64, 64, 64);
        else T.glViewport(32, 32, 64, 64);
        T.glDrawArrays(GL_TRIANGLES, 0, 3);
    }
    T.glViewport(0, 0, S, S);
    putInt((GLint)T.glGetError());
    out.push_back(Img{"mstexture", readGame(T, gameFb)});
    // Alpha to coverage into the texture, each sample fetched (what the samples hold, not only their average).
    T.glBindFramebuffer(GL_FRAMEBUFFER, fb[1]);
    T.glViewport(0, 0, 64, 64);
    T.glClearColor(0.1f, 0.1f, 0.2f, 1.0f);
    T.glClear(GL_COLOR_BUFFER_BIT);
    T.glUseProgram(pa);
    const float full[6] = {-1.0f, -1.0f, 3.0f, -1.0f, -1.0f, 3.0f};
    T.glUniform2fv(T.glGetUniformLocation(pa, "v"), 3, full);
    T.glUniform1f(T.glGetUniformLocation(pa, "z"), 0.0f);
    T.glUniform4f(T.glGetUniformLocation(pa, "c"), 0.3f, 0.5f, 1.0f, 1.0f);
    T.glEnable(GL_SAMPLE_ALPHA_TO_COVERAGE);
    T.glDrawArrays(GL_TRIANGLES, 0, 3);
    T.glDisable(GL_SAMPLE_ALPHA_TO_COVERAGE);
    T.glBindFramebuffer(GL_FRAMEBUFFER, gameFb);
    T.glClear(GL_COLOR_BUFFER_BIT);
    T.glUseProgram(pf);
    for (int q = 0; q < 4; q++) {
        T.glUniform1i(T.glGetUniformLocation(pf, "s"), q);
        T.glViewport((q & 1) * 64, (q >> 1) * 64, 64, 64);
        T.glDrawArrays(GL_TRIANGLES, 0, 3);
    }
    T.glViewport(0, 0, S, S);
    out.push_back(Img{"msalpha", readGame(T, gameFb)});
    out.push_back(rd);
    T.glUseProgram(0);
    T.glBindVertexArray(0);
    T.glDeleteProgram(pc);
    T.glDeleteProgram(pa);
    T.glDeleteProgram(psmp);
    T.glDeleteProgram(pf);
    T.glDeleteTextures(1, &tex);
    T.glDeleteFramebuffers(2, fb);
    T.glDeleteRenderbuffers(2, rb);
    T.glDeleteVertexArrays(1, &vao);
}

static void any2Scenes(const GLT &T, GLuint gameFb, std::vector<Img> &out) {
    scenePoints(T, gameFb, out);
    sceneSwizzle(T, gameFb, out);
    sceneInteger(T, gameFb, out);
    sceneSrgb(T, gameFb, out);
    scenePacked(T, gameFb, out);
    sceneDepthStencil(T, gameFb, out);
    sceneVertexFormats(T, gameFb, out);
    sceneIndirect(T, gameFb, out);
    sceneLogicOp(T, gameFb, out);
    sceneMsaa(T, gameFb, out);
}

// ---- Apple's GL --------------------------------------------------------------------------------------------------
static void *gApple;
static void *appleProc(const char *name) { return dlsym(gApple, name); }

static bool runApple(std::vector<uint8_t> *out, std::vector<Img> *more) {
    gApple = dlopen("/System/Library/Frameworks/OpenGL.framework/OpenGL", RTLD_NOW | RTLD_LOCAL);
    if (!gApple) { printf("cannot open OpenGL.framework\n"); return false; }
    auto choose = (CGLError(*)(const CGLPixelFormatAttribute *, CGLPixelFormatObj *, GLint *))dlsym(gApple, "CGLChoosePixelFormat");
    auto create = (CGLError(*)(CGLPixelFormatObj, CGLContextObj, CGLContextObj *))dlsym(gApple, "CGLCreateContext");
    auto setCur = (CGLError(*)(CGLContextObj))dlsym(gApple, "CGLSetCurrentContext");
    auto destroy = (CGLError(*)(CGLContextObj))dlsym(gApple, "CGLDestroyContext");
    auto destroyPf = (CGLError(*)(CGLPixelFormatObj))dlsym(gApple, "CGLDestroyPixelFormat");
    if (!choose || !create || !setCur) return false;
    CGLPixelFormatAttribute a[] = {kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)kCGLOGLPVersion_GL4_Core, kCGLPFAAccelerated,
                                   kCGLPFAColorSize, (CGLPixelFormatAttribute)24, kCGLPFAAlphaSize, (CGLPixelFormatAttribute)8,
                                   kCGLPFADepthSize, (CGLPixelFormatAttribute)24, kCGLPFAStencilSize, (CGLPixelFormatAttribute)8,
                                   (CGLPixelFormatAttribute)0};
    CGLPixelFormatObj pf = nullptr;
    GLint n = 0;
    if (choose(a, &pf, &n) != kCGLNoError || !pf) { printf("no Apple GL pixel format\n"); return false; }
    CGLContextObj c = nullptr;
    create(pf, nullptr, &c);
    if (!c) return false;
    setCur(c);
    GLT T;
    if (!load(&T, appleProc)) return false;
    // the game's framebuffer stand-in
    GLuint rb[2], fb;
    T.glGenRenderbuffers(2, rb);
    T.glBindRenderbuffer(GL_RENDERBUFFER, rb[0]);
    T.glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, S, S);
    T.glBindRenderbuffer(GL_RENDERBUFFER, rb[1]);
    T.glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH24_STENCIL8, S, S);
    T.glGenFramebuffers(1, &fb);
    T.glBindFramebuffer(GL_FRAMEBUFFER, fb);
    T.glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, rb[0]);
    T.glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT, GL_RENDERBUFFER, rb[1]);
    *out = scene(T, fb);
    any2Scenes(T, fb, *more);
    T.glDeleteFramebuffers(1, &fb);
    T.glDeleteRenderbuffers(2, rb);
    setCur(nullptr);
    if (destroy) destroy(c);
    if (destroyPf) destroyPf(pf);
    return true;
}

// ---- vsmetal -----------------------------------------------------------------------------------------------------
static bool runVsmetal(const char *path, std::vector<uint8_t> *out, std::vector<Img> *more) {
    void *lib = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!lib) { printf("dlopen failed: %s\n", dlerror()); return false; }
    auto proc = (void *(*)(const char *))dlsym(lib, "vsm_get_proc_address");
    auto offscreen = (int (*)(int, int, int, int))dlsym(lib, "vsm_offscreen_attach");
    auto shutdown_ = (void (*)(void))dlsym(lib, "vsm_context_shutdown");
    if (!proc || !offscreen || !shutdown_) return false;
    if (offscreen(S, S, 24, 8) != 0) { printf("offscreen attach failed\n"); return false; }
    GLT T;
    if (!load(&T, proc)) return false;
    T.glGetError();
    *out = scene(T, 0);
    any2Scenes(T, 0, *more);
    shutdown_();
    return true;
}

static void writePPM(const char *path, const std::vector<uint8_t> &img, int w = S, int h = S) {
    FILE *f = fopen(path, "wb");
    if (!f) return;
    fprintf(f, "P6\n%d %d\n255\n", w, h);
    for (int y = h - 1; y >= 0; y--)
        for (int x = 0; x < w; x++) fwrite(&img[((size_t)y * w + x) * 4], 1, 3, f);
    fclose(f);
}

// One scene: Apple's bytes against vsmetal's, pixel for pixel (4 bytes per pixel).
static void compareMore(const Img &a, const Img &m) {
    const size_t n = a.px.size() / 4;
    int differing = 0, maxDiff = 0, first = -1;
    for (size_t p = 0; p < n && p * 4 + 3 < m.px.size(); p++) {
        bool d = false;
        for (int ch = 0; ch < 4; ch++) {
            const int x = std::abs((int)a.px[p * 4 + ch] - (int)m.px[p * 4 + ch]);
            if (x > maxDiff) maxDiff = x;
            if (x) d = true;
        }
        if (d) { differing++; if (first < 0) first = (int)p; }
    }
    int touched = 0;   // pixels that differ from the first one (sanity: the scene drew something)
    for (size_t p = 0; p < n; p++) if (memcmp(&a.px[p * 4], &a.px[0], 4)) touched++;
    printf("test_mod_e2e: scene %-12s %d of %zu pixels differ (max channel difference %d); %d pixels differ from pixel 0\n", a.name.c_str(), differing, n,
           maxDiff, touched);
    if (getenv("VSM_E2E_DUMP_ALL")) writePPM((std::string(getenv("VSM_E2E_DUMP_ALL")) + "/e2e_" + a.name + "_apple.ppm").c_str(), a.px, a.w, a.h);
    if (first >= 0) {
        const size_t i = (size_t)first * 4;
        printf("  first difference at (%d,%d): Apple %d,%d,%d,%d vsmetal %d,%d,%d,%d\n", first % a.w, first / a.w, a.px[i], a.px[i + 1], a.px[i + 2],
               a.px[i + 3], m.px[i], m.px[i + 1], m.px[i + 2], m.px[i + 3]);
        const char *dir = getenv("VSM_E2E_DUMP");
        if (dir) {
            writePPM((std::string(dir) + "/e2e_" + a.name + "_apple.ppm").c_str(), a.px, a.w, a.h);
            writePPM((std::string(dir) + "/e2e_" + a.name + "_vsmetal.ppm").c_str(), m.px, m.w, m.h);
            for (int k = 0; k < 2; k++) { // the raw bytes too (alpha, readback scenes)
                const Img &x = k ? m : a;
                if (FILE *f = fopen((std::string(dir) + "/e2e_" + a.name + (k ? "_vsmetal.raw" : "_apple.raw")).c_str(), "wb")) {
                    fwrite(x.px.data(), 1, x.px.size(), f);
                    fclose(f);
                }
            }
        }
    }
    CHECK(a.px.size() == m.px.size() && differing == 0, "scene %s: %d pixels differ from Apple's GL (max %d)", a.name.c_str(), differing, maxDiff);
}

int main(int argc, char **argv) {
    if (argc < 2) { printf("usage: %s libvsmetal.dylib\n", argv[0]); return 2; }
    std::vector<uint8_t> apple, metal;
    std::vector<Img> appleMore, metalMore;
    if (!runApple(&apple, &appleMore)) { printf("Apple's GL run failed\n"); return 2; }
    if (!runVsmetal(argv[1], &metal, &metalMore)) { printf("vsmetal run failed\n"); return 2; }
    CHECK(appleMore.size() == metalMore.size(), "scene count");
    for (size_t i = 0; i < appleMore.size() && i < metalMore.size(); i++) compareMore(appleMore[i], metalMore[i]);
    int differing = 0, maxDiff = 0, firstX = -1, firstY = -1;
    for (int y = 0; y < S; y++)
        for (int x = 0; x < S; x++)
            for (int ch = 0; ch < 4; ch++) {
                const size_t i = ((size_t)y * S + x) * 4 + ch;
                const int d = std::abs((int)apple[i] - (int)metal[i]);
                if (d > maxDiff) maxDiff = d;
                if (d && firstX < 0) { firstX = x; firstY = y; }
            }
    for (int p = 0; p < S * S; p++)
        if (memcmp(&apple[(size_t)p * 4], &metal[(size_t)p * 4], 4)) differing++;
    // How much of the image the scene touched (sanity: the comparison is not of two blank images).
    int nonBackground = 0;
    for (int p = 0; p < S * S; p++)
        if (!(apple[(size_t)p * 4] == 26 && apple[(size_t)p * 4 + 1] == 51 && apple[(size_t)p * 4 + 2] == 77)) nonBackground++;
    printf("test_mod_e2e: %d of %d pixels differ (max channel difference %d); %d pixels are not the game's clear colour\n", differing, S * S,
           maxDiff, nonBackground);
    if (differing) {
        const size_t i = ((size_t)firstY * S + firstX) * 4;
        printf("  first difference at (%d,%d): Apple %d,%d,%d,%d vsmetal %d,%d,%d,%d\n", firstX, firstY, apple[i], apple[i + 1], apple[i + 2],
               apple[i + 3], metal[i], metal[i + 1], metal[i + 2], metal[i + 3]);
        const char *dir = getenv("VSM_E2E_DUMP");
        if (dir) {
            writePPM((std::string(dir) + "/e2e_apple.ppm").c_str(), apple);
            writePPM((std::string(dir) + "/e2e_vsmetal.ppm").c_str(), metal);
        }
    }
    CHECK(nonBackground > S * S / 4, "the scene drew too little (%d pixels)", nonBackground);
    CHECK(differing == 0, "%d pixels differ from Apple's GL (max %d)", differing, maxDiff);
    printf("test_mod_e2e: %d checks, %d failures\n", checks, failures);
    return failures ? 1 : 0;
}
