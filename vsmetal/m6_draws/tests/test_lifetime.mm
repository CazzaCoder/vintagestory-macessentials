// CRASH stress test: object lifetime under deletion, world-unload volume, calls from a
// second thread and after shutdown. Linked with the backend's object files like a module test; every GL call goes
// through the exported entry points (vsm_get_proc_address), as the game's do. Run under MTL_DEBUG_LAYER=1, and in the
// AddressSanitizer / UndefinedBehaviorSanitizer build (tools/build-san.sh).
//   test_crash            all patterns
//   test_crash bench      also time the entry gate
#define GL_SILENCE_DEPRECATION
#include <OpenGL/gl3.h>
#include <mach/mach_time.h>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <thread>
#include <vector>

#include "vsm/modules.h"
#include "vsm_entrypoints.h"
#include "vsmetal.h"
#include "m1_buffers/m1_internal.h"

#define GL_LIST(X)                                                                                                   \
    X(glGetError) X(glViewport) X(glClearColor) X(glClear) X(glCreateShader) X(glShaderSource) X(glCompileShader)    \
    X(glGetShaderiv) X(glCreateProgram) X(glAttachShader) X(glLinkProgram) X(glGetProgramiv) X(glUseProgram)          \
    X(glDeleteShader) X(glDeleteProgram) X(glGetUniformLocation) X(glUniform1i) X(glUniform4f) X(glUniform4fv)       \
    X(glUniform1fv) X(glUniformMatrix4fv) X(glUniform1iv) X(glGenBuffers) X(glBindBuffer) X(glBufferData)            \
    X(glBufferSubData) X(glMapBufferRange) X(glUnmapBuffer) X(glDeleteBuffers) X(glGenVertexArrays)                  \
    X(glBindVertexArray) X(glDeleteVertexArrays) X(glVertexAttribPointer) X(glEnableVertexAttribArray)               \
    X(glDrawArrays) X(glDrawElements) X(glGenTextures) X(glBindTexture) X(glTexImage2D) X(glTexSubImage2D)          \
    X(glTexParameteri) X(glActiveTexture) X(glDeleteTextures) X(glGenFramebuffers) X(glBindFramebuffer)              \
    X(glFramebufferTexture2D) X(glCheckFramebufferStatus) X(glDeleteFramebuffers) X(glGenRenderbuffers)              \
    X(glBindRenderbuffer) X(glRenderbufferStorage) X(glFramebufferRenderbuffer) X(glDeleteRenderbuffers)            \
    X(glReadPixels) X(glFinish) X(glIsTexture) X(glIsBuffer) X(glGenerateMipmap) X(glBlitFramebuffer)               \
    X(glGenQueries) X(glBeginQuery) X(glEndQuery) X(glDeleteQueries) X(glFenceSync) X(glDeleteSync)

struct GLT {
#define X(n) decltype(&::n) n;
    GL_LIST(X)
#undef X
};
static GLT T;

static int failures = 0, checks = 0;
#define CHECK(c)                                                                                                     \
    do {                                                                                                             \
        checks++;                                                                                                    \
        if (!(c)) { failures++; printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #c); }                                \
    } while (0)
#define NOERR() CHECK(T.glGetError() == GL_NO_ERROR)

static const char *kVS = "#version 330 core\nlayout(location = 0) in vec2 pos;\nuniform vec4 uOfs;\nuniform float uArr[4];\n"
                         "uniform mat4 uMvp;\nout vec2 uv;\n"
                         "void main() { uv = pos * 0.5 + 0.5; gl_Position = uMvp * vec4(pos + uOfs.xy + vec2(uArr[1]), 0.5, 1.0); }\n";
static const char *kFS = "#version 330 core\nin vec2 uv;\nuniform sampler2D tex;\nuniform vec4 uTint;\nout vec4 o;\n"
                         "void main() { o = texture(tex, uv) * uTint; }\n";

static GLuint compile(GLenum type, const char *src) {
    GLuint s = T.glCreateShader(type);
    T.glShaderSource(s, 1, &src, nullptr);
    T.glCompileShader(s);
    GLint ok = 0;
    T.glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    CHECK(ok);
    return s;
}
static GLuint makeProgram() {
    GLuint v = compile(GL_VERTEX_SHADER, kVS), f = compile(GL_FRAGMENT_SHADER, kFS), p = T.glCreateProgram();
    T.glAttachShader(p, v);
    T.glAttachShader(p, f);
    T.glLinkProgram(p);
    GLint ok = 0;
    T.glGetProgramiv(p, GL_LINK_STATUS, &ok);
    CHECK(ok);
    T.glDeleteShader(v);
    T.glDeleteShader(f);
    return p;
}

struct Scene {
    GLuint prog = 0, vao = 0, vbo = 0, ibo = 0, tex = 0;
    GLint uOfs = -1, uTint = -1, uTex = -1, uArr = -1, uMvp = -1;
};
static const float kIdent[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};

static GLuint makeTexture(int w, int h, uint8_t fill) {
    GLuint t = 0;
    T.glGenTextures(1, &t);
    T.glBindTexture(GL_TEXTURE_2D, t);
    std::vector<uint8_t> px((size_t)w * h * 4, fill);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE, px.data());
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    T.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    return t;
}
static GLuint makeVao(GLuint *vboOut, GLuint *iboOut) {
    GLuint vao = 0, vbo = 0, ibo = 0;
    T.glGenVertexArrays(1, &vao);
    T.glBindVertexArray(vao);
    T.glGenBuffers(1, &vbo);
    T.glBindBuffer(GL_ARRAY_BUFFER, vbo);
    const float quad[] = {-1, -1, 1, -1, 1, 1, -1, 1};
    T.glBufferData(GL_ARRAY_BUFFER, sizeof quad, quad, GL_STATIC_DRAW);
    T.glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 8, nullptr);
    T.glEnableVertexAttribArray(0);
    T.glGenBuffers(1, &ibo);
    T.glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, ibo);
    const uint16_t idx[] = {0, 1, 2, 0, 2, 3};
    T.glBufferData(GL_ELEMENT_ARRAY_BUFFER, sizeof idx, idx, GL_STATIC_DRAW);
    if (vboOut) *vboOut = vbo;
    if (iboOut) *iboOut = ibo;
    return vao;
}
static Scene makeScene() {
    Scene s;
    s.prog = makeProgram();
    s.uOfs = T.glGetUniformLocation(s.prog, "uOfs");
    s.uTint = T.glGetUniformLocation(s.prog, "uTint");
    s.uTex = T.glGetUniformLocation(s.prog, "tex");
    s.uArr = T.glGetUniformLocation(s.prog, "uArr");
    s.uMvp = T.glGetUniformLocation(s.prog, "uMvp");
    s.vao = makeVao(&s.vbo, &s.ibo);
    s.tex = makeTexture(16, 16, 200);
    return s;
}
static void use(const Scene &s) {
    T.glUseProgram(s.prog);
    T.glUniform1i(s.uTex, 0);
    T.glUniform4f(s.uTint, 1, 1, 1, 1);
    T.glUniform4f(s.uOfs, 0, 0, 0, 0);
    T.glUniformMatrix4fv(s.uMvp, 1, GL_FALSE, kIdent);
    T.glBindVertexArray(s.vao);
    T.glActiveTexture(GL_TEXTURE0);
    T.glBindTexture(GL_TEXTURE_2D, s.tex);
}
static void draw() { T.glDrawElements(GL_TRIANGLES, 6, GL_UNSIGNED_SHORT, nullptr); }
static void swap() {
    if (getenv("CRASH_POOL_PER_FRAME")) { @autoreleasepool { vsm_swap_buffers(nullptr); } }
    else vsm_swap_buffers(nullptr);
}
extern "C" void _objc_autoreleasePoolPrint(void);
static uint32_t pixel(int x, int y) {
    uint32_t p = 0;
    T.glReadPixels(x, y, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, &p);
    return p;
}

// ---- 1. texture deleted while bound, sampled by an encoded draw of the open pass, then its name reused ----------
static void testDeleteTextureWhileBound(Scene &s) {
    for (int round = 0; round < 50; round++) {
        T.glBindFramebuffer(GL_FRAMEBUFFER, 0);
        T.glClear(GL_COLOR_BUFFER_BIT);
        use(s);
        draw();                                   // pass open, the draw reads s.tex
        GLuint old = s.tex;
        T.glDeleteTextures(1, &s.tex);            // deleted while bound and referenced by the open pass
        CHECK(!T.glIsTexture(old));
        draw();                                   // unit 0 now has texture 0 (GL's default texture)
        if (round % 3 == 0) swap();
        s.tex = makeTexture(16, 16, (uint8_t)(round * 5)); // usually gets the same name back
        T.glBindTexture(GL_TEXTURE_2D, s.tex);
        draw();
        swap();
    }
    NOERR();
}

// ---- 2. texture deleted during an upload: the upload has to go through an ordered blit (texture read by the open
//         pass and by command buffers in flight), then the texture goes before the command buffer commits ---------
static void testDeleteTextureDuringUpload(Scene &s) {
    std::vector<uint8_t> px(64 * 64 * 4, 77);
    for (int round = 0; round < 60; round++) {
        GLuint t = makeTexture(64, 64, 10);
        use(s);
        T.glBindTexture(GL_TEXTURE_2D, t);
        draw();                                                            // GPU use in the open pass
        T.glTexSubImage2D(GL_TEXTURE_2D, 0, 8, 8, 16, 16, GL_RGBA, GL_UNSIGNED_BYTE, px.data()); // ordered blit
        draw();
        if (round & 1) T.glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 64, 64, GL_RGBA, GL_UNSIGNED_BYTE, px.data()); // whole
        T.glDeleteTextures(1, &t);                                         // before the upload's command buffer runs
        T.glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 4, 4, GL_RGBA, GL_UNSIGNED_BYTE, px.data()); // into texture 0
        CHECK(T.glGetError() == GL_INVALID_OPERATION);                    // texture 0 has no level 0 (as on Apple)
        draw();
        if (round % 4 == 3) swap();                                        // several frames in flight
    }
    swap();
    T.glFinish();
    NOERR();
}

// ---- 3. framebuffer objects: attachment deleted while the FBO is bound and its pass is open; FBO deleted while
//         bound; renderbuffer deleted while attached to an unbound FBO that is drawn later --------------------------
static void testDeleteFramebufferObjects(Scene &s) {
    for (int round = 0; round < 40; round++) {
        GLuint fbo = 0, ct = makeTexture(32, 32, 0), rb = 0;
        T.glGenRenderbuffers(1, &rb);
        T.glBindRenderbuffer(GL_RENDERBUFFER, rb);
        T.glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH_COMPONENT24, 32, 32);
        T.glGenFramebuffers(1, &fbo);
        T.glBindFramebuffer(GL_FRAMEBUFFER, fbo);
        T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, ct, 0);
        T.glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, rb);
        CHECK(T.glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
        T.glViewport(0, 0, 32, 32);
        T.glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
        use(s);
        draw();                                              // pass on the FBO open
        if (round % 3 == 0) {
            T.glDeleteRenderbuffers(1, &rb);                 // attached to the bound FBO: detached (GL)
            T.glDeleteTextures(1, &ct);                      // likewise
            draw();                                          // incomplete FBO now: GL_INVALID_FRAMEBUFFER_OPERATION
            (void)T.glGetError();
            T.glDeleteFramebuffers(1, &fbo);                 // deleted while bound: framebuffer 0 is bound
        } else if (round % 3 == 1) {
            T.glDeleteFramebuffers(1, &fbo);                 // FBO goes first, attachments still named
            draw();                                          // into framebuffer 0
            T.glDeleteTextures(1, &ct);
            T.glDeleteRenderbuffers(1, &rb);
        } else {
            T.glBindFramebuffer(GL_FRAMEBUFFER, 0);
            T.glDeleteRenderbuffers(1, &rb);                 // FBO not bound: it keeps the renderbuffer alive
            T.glDeleteTextures(1, &ct);
            T.glBindFramebuffer(GL_READ_FRAMEBUFFER, fbo);
            T.glBlitFramebuffer(0, 0, 32, 32, 0, 0, 32, 32, GL_COLOR_BUFFER_BIT, GL_NEAREST); // reads the orphan
            T.glBindFramebuffer(GL_FRAMEBUFFER, fbo);
            draw();
            T.glBindFramebuffer(GL_FRAMEBUFFER, 0);
            T.glDeleteFramebuffers(1, &fbo);
        }
        T.glViewport(0, 0, 64, 64);
        T.glBindFramebuffer(GL_FRAMEBUFFER, 0);
        draw();
        if (round & 1) swap();
    }
    swap();
    NOERR();
}

// ---- 4. program deleted while current: GL keeps it until it stops being current; uniforms still go to it ---------
static void testDeleteProgramWhileCurrent(Scene &s) {
    for (int round = 0; round < 30; round++) {
        Scene t = s;
        t.prog = makeProgram();
        t.uOfs = T.glGetUniformLocation(t.prog, "uOfs");
        t.uTint = T.glGetUniformLocation(t.prog, "uTint");
        t.uArr = T.glGetUniformLocation(t.prog, "uArr");
        use(t);
        draw();
        T.glDeleteProgram(t.prog);                           // still current: lives on (flagged for deletion)
        const float v[4] = {0.5f, 0.5f, 0.5f, 1};
        T.glUniform4fv(t.uTint, 1, v);
        T.glUniform4f(t.uOfs, 0.01f, 0, 0, 0);
        const float arr[4] = {0, 0.001f, 0, 0};
        T.glUniform1fv(t.uArr, 4, arr);
        NOERR();
        draw();
        if (round & 1) swap();                               // swap while the deleted program is current
        draw();
        T.glUseProgram(0);                                   // now it really goes
        T.glUniform4fv(t.uTint, 1, v);                       // no current program
        CHECK(T.glGetError() == GL_INVALID_OPERATION);
        draw();                                              // no program: nothing drawn, no crash
        (void)T.glGetError();
        use(s);
        draw();
    }
    swap();
    NOERR();
}

// ---- 5. NULL value pointers (crash 2): ignored, no error -----------------------------------------------------------
static void testNullUniformPointers(Scene &s) {
    use(s);
    T.glUniform4fv(s.uTint, 1, nullptr);
    T.glUniform4fv(s.uOfs, 4, nullptr);
    T.glUniform1fv(s.uArr, 4, nullptr);
    T.glUniformMatrix4fv(s.uMvp, 1, GL_FALSE, nullptr);
    T.glUniformMatrix4fv(s.uMvp, 1, GL_TRUE, nullptr);
    T.glUniform1iv(s.uTex, 1, nullptr);
    T.glUniform4fv(s.uTint, 0, nullptr);
    NOERR();
    draw();
    swap();
}

// ---- 6. vertex array and buffers deleted while bound and drawn ------------------------------------------------------
static void testDeleteVaoAndBuffersWhileBound(Scene &s) {
    for (int round = 0; round < 40; round++) {
        GLuint vbo = 0, ibo = 0, vao = makeVao(&vbo, &ibo);
        use(s);
        T.glBindVertexArray(vao);
        draw();
        if (round & 1) {
            T.glDeleteBuffers(1, &vbo);                      // unbound from GL_ARRAY_BUFFER and from the bound VAO
            T.glDeleteBuffers(1, &ibo);
            T.glDrawArrays(GL_TRIANGLES, 0, 3);              // attribute 0 has no buffer now
            (void)T.glGetError();
            T.glDeleteVertexArrays(1, &vao);
        } else {
            T.glBindVertexArray(0);
            T.glDeleteBuffers(1, &vbo);                      // the VAO keeps them
            T.glDeleteBuffers(1, &ibo);
            T.glBindVertexArray(vao);
            draw();                                          // draws from the orphaned buffers
            T.glDeleteVertexArrays(1, &vao);                 // deleted while bound: VAO 0 is bound
            T.glDrawArrays(GL_TRIANGLES, 0, 3);
            (void)T.glGetError();
        }
        if (round % 4 == 0) swap();
    }
    swap();
    NOERR();
}

// ---- 7. a world unload: hundreds of thousands of objects created and used, then deleted in a few frames while frames
//         are in flight, the names re-created, five times. Storage must come back (slab blocks reused, not grown). --
static void testWorldUnloadVolume(Scene &s, int buffersPerWorld, int texturesPerWorld) {
    namespace d = vsm::m1::detail;
    std::vector<GLuint> bufs((size_t)buffersPerWorld), texs((size_t)texturesPerWorld), vaos(256);
    std::vector<uint8_t> data(3000, 1);
    size_t slabsAfterFirst = 0, slabsAfterLast = 0;
    double allocAfterFirst = 0, allocAfterLast = 0; // MTLDevice.currentAllocatedSize, MB
    for (int world = 0; world < 5; world++) {
        // load
        T.glGenBuffers((GLsizei)bufs.size(), bufs.data());
        for (size_t i = 0; i < bufs.size(); i++) {
            T.glBindBuffer(GL_ARRAY_BUFFER, bufs[i]);
            T.glBufferData(GL_ARRAY_BUFFER, (GLsizeiptr)(256 + (i % 11) * 256), data.data(), GL_STATIC_DRAW);
        }
        // a few large rewritten buffers (the particle buffers: rename history)
        GLuint big[3];
        T.glGenBuffers(3, big);
        std::vector<uint8_t> bigData(400000, 3);
        for (GLuint b : big) {
            T.glBindBuffer(GL_ARRAY_BUFFER, b);
            T.glBufferData(GL_ARRAY_BUFFER, (GLsizeiptr)bigData.size(), bigData.data(), GL_DYNAMIC_DRAW);
        }
        for (size_t i = 0; i < texs.size(); i++) texs[i] = makeTexture(16, 16, (uint8_t)i);
        // render targets and large pooled buffers, as a world's renderer makes them
        GLuint rt[6], fbo[3], lbuf[8];
        T.glGenTextures(6, rt);
        for (int i = 0; i < 6; i++) {
            T.glBindTexture(GL_TEXTURE_2D, rt[i]);
            T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA16F, 1728 + world * 8, 1117, 0, GL_RGBA, GL_HALF_FLOAT, nullptr);
        }
        T.glGenFramebuffers(3, fbo);
        for (int i = 0; i < 3; i++) {
            T.glBindFramebuffer(GL_FRAMEBUFFER, fbo[i]);
            T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, rt[i * 2], 0);
            T.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT1, GL_TEXTURE_2D, rt[i * 2 + 1], 0);
            T.glViewport(0, 0, 64, 64);
            T.glClear(GL_COLOR_BUFFER_BIT);
            use(s);
            draw();
        }
        T.glBindFramebuffer(GL_FRAMEBUFFER, 0);
        T.glGenBuffers(8, lbuf);
        for (int i = 0; i < 8; i++) {
            T.glBindBuffer(GL_ARRAY_BUFFER, lbuf[i]);
            T.glBufferData(GL_ARRAY_BUFFER, (GLsizeiptr)((1 + i) << 20) + world * 4096, nullptr, GL_DYNAMIC_DRAW);
        }
        T.glGenVertexArrays((GLsizei)vaos.size(), vaos.data());
        // play a few frames: draw from a sample of them
        use(s);
        for (int f = 0; f < 6; f++) {
            for (size_t k = 0; k < vaos.size(); k++) {
                T.glBindVertexArray(vaos[k]);
                T.glBindBuffer(GL_ARRAY_BUFFER, bufs[(k * 977 + (size_t)f) % bufs.size()]);
                T.glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 8, nullptr);
                T.glEnableVertexAttribArray(0);
                T.glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, s.ibo);
                T.glBindTexture(GL_TEXTURE_2D, texs[(k * 31 + (size_t)f) % texs.size()]);
                draw();
            }
            for (GLuint b : big) {
                T.glBindBuffer(GL_ARRAY_BUFFER, b);
                T.glBindVertexArray(s.vao);
                T.glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 8, nullptr);
                draw();
                T.glBufferSubData(GL_ARRAY_BUFFER, 0, 4096, bigData.data()); // rename while in flight
            }
            T.glBindVertexArray(s.vao);
            T.glBindBuffer(GL_ARRAY_BUFFER, s.vbo);
            T.glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 8, nullptr);
            swap();
        }
        // unload over three frames, no wait for the GPU
        use(s);
        for (int part = 0; part < 3; part++) {
            size_t lo = bufs.size() * (size_t)part / 3, hi = bufs.size() * (size_t)(part + 1) / 3;
            T.glDeleteBuffers((GLsizei)(hi - lo), bufs.data() + lo);
            size_t tlo = texs.size() * (size_t)part / 3, thi = texs.size() * (size_t)(part + 1) / 3;
            T.glDeleteTextures((GLsizei)(thi - tlo), texs.data() + tlo);
            if (part == 0) { T.glDeleteBuffers(3, big); T.glDeleteBuffers(8, lbuf); T.glDeleteFramebuffers(3, fbo); T.glDeleteTextures(6, rt); }
            if (part == 1) T.glDeleteVertexArrays((GLsizei)vaos.size(), vaos.data());
            T.glBindVertexArray(s.vao);
            T.glBindTexture(GL_TEXTURE_2D, s.tex);
            draw();
            swap();
        }
        for (int f = 0; f < 4; f++) { draw(); swap(); }
        T.glFinish();
        for (int f = 0; f < 2; f++) swap();
        const d::PoolStats st = d::poolStats();
        // a quiet menu: frames with nothing in them, as at the main menu after leaving
        for (int f = 0; f < 300; f++) swap();
        T.glFinish();
        for (int f = 0; f < 2; f++) swap();
        printf("  world %d unloaded: Metal allocated %.1f MB, slabs %zu, pool free %zu MB, retired %zu\n", world + 1,
               (double)vsm::dev.device.currentAllocatedSize / 1048576.0, d::poolStats().slabCount, d::poolStats().freeBytes >> 20, d::poolStats().retiredBuffers);
        if ((world == 1 || world == 3) && getenv("CRASH_POOL_PRINT")) _objc_autoreleasePoolPrint();
        allocAfterLast = (double)vsm::dev.device.currentAllocatedSize / 1048576.0;
        if (world == 0) { slabsAfterFirst = st.slabCount; allocAfterFirst = allocAfterLast; }
        slabsAfterLast = st.slabCount;
        CHECK(d::historyCount() == 0);
    }
    printf("  world unload x5 (%d buffers, %d textures each): slabs after world 1: %zu, after world 5: %zu\n",
           buffersPerWorld, texturesPerWorld, slabsAfterFirst, slabsAfterLast);
    CHECK(slabsAfterLast <= slabsAfterFirst + 1); // blocks are reused, not leaked
    // A deleted world gives its Metal memory back, here where (as on the game's GL thread) no autorelease pool drains
    // between frames: autoreleased MTLBuffers (ARC's -contents inner-pointer rule, a failed return handshake) were kept
    // for good, 48.5 MB per world in this test before the fix of 2026-12-21.
    printf("  Metal allocated after world 1: %.1f MB, after world 5: %.1f MB\n", allocAfterFirst, allocAfterLast);
    CHECK(allocAfterLast <= allocAfterFirst + 8.0);
    NOERR();
}

// ---- 8. calls from a second thread while the main thread renders: ignored, never executed -------------------------
static void testSecondThread(Scene &s) {
    VsmStats st0{};
    vsm_get_stats(&st0);
    std::vector<GLuint> keep(64);
    for (auto &t : keep) t = makeTexture(8, 8, 9);
    std::atomic<bool> stop{false};
    std::atomic<int> rounds{0};
    std::thread th([&] {
        std::vector<uint8_t> px(64, 1);
        while (!stop.load()) {
            T.glDeleteTextures((GLsizei)keep.size(), keep.data());   // the game's session dispose on its signal thread
            GLuint n[4] = {0, 0, 0, 0};
            T.glGenBuffers(4, n);
            T.glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 4, 4, GL_RGBA, GL_UNSIGNED_BYTE, px.data());
            T.glUniform4f(s.uTint, 1, 0, 0, 1);
            (void)T.glGetError();
            (void)T.glGetUniformLocation(s.prog, "uTint");
            vsm_swap_buffers(nullptr);
            vsm_context_shutdown();                                   // must not tear down under the main thread
            rounds++;
        }
    });
    for (int f = 0; f < 200 || rounds.load() < 50; f++) {
        use(s);
        T.glBindTexture(GL_TEXTURE_2D, keep[(size_t)f % keep.size()]);
        draw();
        if (f % 10 == 9) swap();
    }
    stop = true;
    th.join();
    for (GLuint t : keep) CHECK(T.glIsTexture(t));                   // nothing the other thread did happened
    VsmStats st1{};
    vsm_get_stats(&st1);
    CHECK(vsm_get_current() != nullptr);                              // still attached
    swap();
    draw();
    NOERR();
    T.glDeleteTextures((GLsizei)keep.size(), keep.data());
    (void)st1;
    printf("  second thread: %d rounds of calls ignored\n", rounds.load());
}

// ---- 9. calls after vsm_context_shutdown are ignored; a new context works --------------------------------------------
static void testAfterShutdown(Scene &s) {
    use(s);
    draw();
    vsm_context_shutdown();                                           // frames in flight
    GLuint n = 0;
    T.glGenBuffers(1, &n);
    CHECK(n == 0);
    std::vector<uint8_t> px(64, 1);
    T.glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 4, 4, GL_RGBA, GL_UNSIGNED_BYTE, px.data());
    T.glUniform4fv(s.uTint, 1, nullptr);
    T.glUniform4f(s.uTint, 1, 1, 1, 1);
    T.glDeleteTextures(1, &s.tex);
    T.glDeleteProgram(s.prog);
    draw();
    T.glClear(GL_COLOR_BUFFER_BIT);
    CHECK(T.glGetError() == GL_NO_ERROR);
    CHECK(T.glGetUniformLocation(s.prog, "uTint") == -1);
    vsm_swap_buffers(nullptr);
    vsm_make_current(nullptr);
    vsm_window_detach(nullptr);
    CHECK(vsm_offscreen_attach(64, 64, 24, 8) == 0);
    Scene t = makeScene();
    use(t);
    T.glClearColor(0, 0, 0, 1);
    T.glClear(GL_COLOR_BUFFER_BIT);
    draw();
    T.glFinish();
    CHECK(pixel(32, 32) != 0xFF000000u);                              // the quad was drawn
    swap();
    NOERR();
    s = t;
}

// ---- 10. a second window detached while current and while frames are in flight; calls with no current window -----
static void testWindowDetach(Scene &s) {
    void *first = vsm_get_current();
    for (int round = 0; round < 10; round++) {
        CHECK(vsm_offscreen_attach(48, 48, 24, 8) == 0);            // becomes current
        void *second = vsm_get_current();
        use(s);
        draw();
        swap();
        draw();
        vsm_window_detach(second);                                    // detached while current, pass open
        CHECK(vsm_get_current() == nullptr);
        draw();                                                       // no current window
        T.glClear(GL_COLOR_BUFFER_BIT);
        std::vector<uint8_t> px(64, 1);
        T.glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 4, 4, GL_RGBA, GL_UNSIGNED_BYTE, px.data());
        vsm_swap_buffers(nullptr);
        (void)T.glGetError();
        vsm_make_current(first);
        draw();
        swap();
    }
    NOERR();
}

// ---- 11. a deleted texture's address reused by the next one (M6's per-slot cache compares addresses) ---------------
static void testTextureAddressReuse(Scene &s) {
    int reused = 0, wrong = 0;
    for (int round = 0; round < 40; round++) {
        T.glBindFramebuffer(GL_FRAMEBUFFER, 0);
        T.glViewport(0, 0, 64, 64);
        T.glClearColor(0, 0, 0, 1);
        T.glClear(GL_COLOR_BUFFER_BIT);
        GLuint a = makeTexture(4, 4, 0);       // black...
        uint8_t red[4 * 4 * 4];
        for (int i = 0; i < 16; i++) { red[i * 4] = 255; red[i * 4 + 1] = 0; red[i * 4 + 2] = 0; red[i * 4 + 3] = 255; }
        T.glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 4, 4, GL_RGBA, GL_UNSIGNED_BYTE, red); // ... then red (version 2)
        use(s);
        T.glBindTexture(GL_TEXTURE_2D, a);
        draw();                                 // M6 records (slot 0 -> a, a's versions)
        const void *addrA = vsm::g.textures.get(a);
        T.glDeleteTextures(1, &a);              // freed: nothing else holds it
        GLuint b = makeTexture(4, 4, 0);
        uint8_t green[4 * 4 * 4];
        for (int i = 0; i < 16; i++) { green[i * 4] = 0; green[i * 4 + 1] = 255; green[i * 4 + 2] = 0; green[i * 4 + 3] = 255; }
        T.glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 4, 4, GL_RGBA, GL_UNSIGNED_BYTE, green); // same versions as a had
        if ((const void *)vsm::g.textures.get(b) == addrA) reused++;
        T.glBindTexture(GL_TEXTURE_2D, b);
        draw();                                 // must sample b (green)
        T.glFinish();
        const uint32_t p = pixel(32, 32);
        if ((p & 0xFF) != 0 || ((p >> 8) & 0xFF) != 255) wrong++;
        T.glDeleteTextures(1, &b);
        swap();
    }
    printf("  texture address reuse: %d of 40 rounds reused the address, %d drew the deleted texture\n", reused, wrong);
    CHECK(wrong == 0);
    NOERR();
}

// ---- 12. queries deleted while active, fences deleted while pending ------------------------------------------------
static void testQueriesAndSyncs(Scene &s) {
    for (int round = 0; round < 30; round++) {
        GLuint q[2] = {0, 0};
        T.glGenQueries(2, q);
        use(s);
        T.glBeginQuery(GL_SAMPLES_PASSED, q[0]);
        draw();
        if (round & 1) {
            T.glDeleteQueries(2, q);                // deleted while active
            (void)T.glGetError();
        } else {
            T.glEndQuery(GL_SAMPLES_PASSED);
            T.glDeleteQueries(2, q);                // deleted with its result pending
        }
        GLsync f = T.glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0);
        draw();
        if (round % 3 == 0) swap();
        T.glDeleteSync(f);                          // deleted while the GPU has not reached it
        draw();
        if (round % 3 == 1) swap();
    }
    swap();
    T.glFinish();
    NOERR();
}

// ---- 13. zero-height textures (the game's 1800x0 at world start): an empty sub-upload is valid ----------------------
static void testZeroSizeTexture(Scene &) {
    GLuint t = 0;
    T.glGenTextures(1, &t);
    T.glBindTexture(GL_TEXTURE_2D, t);
    T.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 1800, 0, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    NOERR();
    uint8_t px[16] = {};
    T.glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 1800, 0, GL_RGBA, GL_UNSIGNED_BYTE, px);
    NOERR();
    T.glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 1800, 1, GL_RGBA, GL_UNSIGNED_BYTE, px); // outside the image
    CHECK(T.glGetError() != GL_NO_ERROR);
    T.glDeleteTextures(1, &t);
}

// ---- the entry gate's cost ------------------------------------------------------------------------------------------
static double nowNs() {
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    return (double)mach_absolute_time() * tb.numer / tb.denom;
}
static void bench(Scene &s) {
    use(s);
    const int N = 20000000;
    for (int rep = 0; rep < 3; rep++) {
        double t0 = nowNs();
        for (int i = 0; i < N; i++) T.glUniform4f(-1, 0, 0, 0, 0);    // through the exported thunk + gate
        double t1 = nowNs();
        for (int i = 0; i < N; i++) vsm::gl::Uniform4f(-1, 0, 0, 0, 0); // the same work without the thunk
        double t2 = nowNs();
        printf("  bench glUniform4f(-1): exported %.2f ns/call, internal %.2f ns/call\n", (t1 - t0) / N, (t2 - t1) / N);
    }
#ifndef CRASH_BASE
    CHECK(vsm::gEnterKey == vsm::threadKey()); // the main thread is on the fast path
#endif
}

int main(int argc, char **argv) {
    if (vsm_offscreen_attach(64, 64, 24, 8) != 0) { printf("no offscreen context\n"); return 1; }
#define X(n)                                                                                                         \
    T.n = (decltype(&::n))vsm_get_proc_address(#n);                                                                  \
    if (!T.n) { printf("missing %s\n", #n); return 1; }
    GL_LIST(X)
#undef X
    const bool quick = getenv("CRASH_QUICK") != nullptr;
    const char *only = getenv("CRASH_ONLY"); // e.g. "1,2,8": run only these patterns
    auto on = [&](const char *n) { if (!only) return true; char b[64]; snprintf(b, sizeof b, ",%s,", only); char k[8]; snprintf(k, sizeof k, ",%s,", n); return strstr(b, k) != nullptr; };
    @autoreleasepool {
        Scene s = makeScene();
        T.glViewport(0, 0, 64, 64);
        if (on("1")) { printf("  1 delete texture while bound\n"); testDeleteTextureWhileBound(s); }
        if (on("2")) { printf("  2 delete texture during upload\n"); testDeleteTextureDuringUpload(s); }
        if (on("3")) { printf("  3 delete framebuffer objects\n"); testDeleteFramebufferObjects(s); }
        if (on("4")) { printf("  4 delete program while current\n"); testDeleteProgramWhileCurrent(s); }
        if (on("5")) { printf("  5 NULL uniform pointers\n"); testNullUniformPointers(s); }
        if (on("6")) { printf("  6 delete VAO and buffers\n"); testDeleteVaoAndBuffersWhileBound(s); }
        if (on("7")) { printf("  7 world unload volume\n"); testWorldUnloadVolume(s, quick ? 20000 : 150000, quick ? 300 : 2000); }
        if (on("11")) { printf("  11 texture address reuse\n"); testTextureAddressReuse(s); }
        if (on("12")) { printf("  12 queries and syncs\n"); testQueriesAndSyncs(s); }
        if (on("13")) { printf("  13 zero-size texture\n"); testZeroSizeTexture(s); }
        if (on("8")) { printf("  8 second thread\n"); testSecondThread(s); }
        if (on("10")) { printf("  10 window detach\n"); testWindowDetach(s); }
        if (on("9")) { printf("  9 after shutdown\n"); testAfterShutdown(s); }
        if (argc > 1 && !strcmp(argv[1], "bench")) bench(s);
    }
    vsm_context_shutdown();
    printf("test_crash: %d checks, %d failures\n", checks, failures);
    return failures ? 1 : 0;
}
