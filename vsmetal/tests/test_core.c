// Core smoke test: loads libvsmetal.dylib the way the seam and the replayer do (dlopen + name lookup), then calls
// state setters and glGet functions and checks the answers. No window, no drawing.
//   usage: test_core <path to libvsmetal.dylib>
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "vsmetal.h"

static int failures = 0, checks = 0;
#define CHECK(cond)                                                                                                  \
    do {                                                                                                             \
        checks++;                                                                                                    \
        if (!(cond)) {                                                                                               \
            failures++;                                                                                              \
            printf("FAIL line %d: %s\n", __LINE__, #cond);                                                           \
        }                                                                                                            \
    } while (0)

typedef unsigned int GLenum, GLuint;
typedef int GLint, GLsizei;
typedef unsigned char GLboolean, GLubyte;
typedef float GLfloat;

static void *lib;
static void *sym(const char *name) {
    void *p = dlsym(lib, name);
    if (!p) { printf("missing symbol %s\n", name); exit(2); }
    return p;
}

int main(int argc, char **argv) {
    if (argc < 2) { printf("usage: %s libvsmetal.dylib\n", argv[0]); return 2; }
    lib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!lib) { printf("dlopen failed: %s\n", dlerror()); return 2; }

    int (*api_version)(void) = sym("vsm_api_version");
    int (*enabled)(void) = sym("vsm_enabled");
    int (*init)(void) = sym("vsm_context_init");
    void (*shutdown_)(void) = sym("vsm_context_shutdown");
    void *(*get_proc)(const char *) = sym("vsm_get_proc_address");
    int (*offscreen)(int, int, int, int) = sym("vsm_offscreen_attach");
    void (*swap)(void *) = sym("vsm_swap_buffers");
    void (*get_stats)(VsmStats *) = sym("vsm_get_stats");
    int (*call_counts)(const char **, uint64_t *, int) = sym("vsm_get_call_counts");
    void (*set_diag)(const char *, int) = sym("vsm_set_diagnostic");
    int (*set_identity)(const char *, const char *) = sym("vsm_set_identity_string");
    int (*set_limit)(uint32_t, double) = sym("vsm_set_limit");
    const void *(*vsr_backend)(void) = sym("vsr_backend");

    CHECK(api_version() == VSM_API_VERSION);
    CHECK(enabled() == 1);
    CHECK(init() == 0);
    CHECK(vsr_backend() != NULL);

    // Every inventory entry point resolves, and to the exported symbol of the same name.
    const char *names[512];
    int n = call_counts(names, NULL, 512);
    // 119 inventory entry points + glFinish, glFlush and glGen/Delete/Bind/IsRenderbuffer + the any-mod pass's 251
    // + 12 (glVertexAttribL1d..L4dv, glVertexAttribLPointer, glGetVertexAttribLdv, glDraw*Indirect)
    CHECK(n == 390);
    for (int i = 0; i < n; i++) {
        char exported[128];
        snprintf(exported, sizeof exported, "vsm_%s", names[i]);
        void *a = get_proc(names[i]), *b = dlsym(lib, exported);
        if (!a || a != b) { failures++; printf("FAIL: %s resolves to %p, exported symbol is %p\n", names[i], a, b); }
        checks++;
    }
    CHECK(get_proc("glCheckFramebufferStatus") == get_proc("glCheckFramebufferStatusEXT")); // alias
    CHECK(get_proc("glThisIsNotAFunction") == NULL);
    CHECK(get_proc("glBegin") != NULL);                                                     // logging trampoline

#define GL(ret, name, ...) ret (*name)(__VA_ARGS__) = get_proc(#name)
    GL(const GLubyte *, glGetString, GLenum);
    GL(const GLubyte *, glGetStringi, GLenum, GLuint);
    GL(void, glGetIntegerv, GLenum, GLint *);
    GL(void, glGetFloatv, GLenum, GLfloat *);
    GL(void, glGetBooleanv, GLenum, GLboolean *);
    GL(GLenum, glGetError, void);
    GL(void, glEnable, GLenum);
    GL(void, glDisable, GLenum);
    GL(GLboolean, glIsEnabled, GLenum);
    GL(void, glBlendFuncSeparate, GLenum, GLenum, GLenum, GLenum);
    GL(void, glBlendFunci, GLuint, GLenum, GLenum);
    GL(void, glDepthRangef, GLfloat, GLfloat);
    GL(void, glViewport, GLint, GLint, GLsizei, GLsizei);
    GL(void, glGenBuffers, GLsizei, GLuint *);
    GL(void, glBindBuffer, GLenum, GLuint);
    GL(void, glDeleteBuffers, GLsizei, const GLuint *);
    GL(void, glGenVertexArrays, GLsizei, GLuint *);
    GL(void, glBindVertexArray, GLuint);
    GL(void, glVertexAttribPointer, GLuint, GLint, GLenum, GLboolean, GLsizei, const void *);
    GL(void, glEnableVertexAttribArray, GLuint);
    GL(void, glGenTextures, GLsizei, GLuint *);
    GL(void, glActiveTexture, GLenum);
    GL(void, glBindTexture, GLenum, GLuint);
    GL(void, glTexParameteri, GLenum, GLenum, GLint);
    GL(void, glGetTexParameteriv, GLenum, GLenum, GLint *);
    GL(void, glGenFramebuffers, GLsizei, GLuint *);
    GL(void, glBindFramebuffer, GLenum, GLuint);
    GL(void, glFramebufferTexture2D, GLenum, GLenum, GLenum, GLuint, GLint);
    GL(void, glDrawBuffers, GLsizei, const GLenum *);
    GL(void, glPolygonMode, GLenum, GLenum);
    GL(void, glDrawArrays, GLenum, GLint, GLsizei);
    GL(void, glUseProgram, GLuint);
    void (*glBegin)(GLenum) = get_proc("glBegin");

    // Identity, before and after the seam supplies Apple's strings.
    CHECK(!strcmp((const char *)glGetString(0x1F00), "Apple"));                 // GL_VENDOR
    CHECK(strstr((const char *)glGetString(0x1F02), "4.1") != NULL);            // GL_VERSION
    CHECK(strlen((const char *)glGetString(0x1F01)) > 0);                       // GL_RENDERER = device name
    printf("renderer: %s\n", (const char *)glGetString(0x1F01));
    CHECK(set_identity("version", "4.1 Metal - 99.9") == 0 && !strcmp((const char *)glGetString(0x1F02), "4.1 Metal - 99.9"));
    CHECK(set_identity("nonsense", "x") == -1);
    GLint v[4] = {0}, major = 0, minor = 0, next = 0;
    glGetIntegerv(0x821B, &major); glGetIntegerv(0x821C, &minor);               // GL_MAJOR/MINOR_VERSION
    CHECK(major == 4 && minor == 1);
    glGetIntegerv(0x821D, &next);                                               // GL_NUM_EXTENSIONS
    CHECK(next > 10 && glGetStringi(0x1F03, 0) != NULL && glGetStringi(0x1F03, (GLuint)next) == NULL);
    CHECK(glGetError() == 0x0501);                                              // GL_INVALID_VALUE from the line above
    CHECK(set_identity("extensions", "GL_A GL_B") == 0);
    glGetIntegerv(0x821D, &next);
    CHECK(next == 2 && !strcmp((const char *)glGetStringi(0x1F03, 1), "GL_B"));
    glGetIntegerv(0x0D33, v);                                                   // GL_MAX_TEXTURE_SIZE
    CHECK(v[0] == 16384);
    CHECK(set_limit(0x0D33, 8192) == 0);
    glGetIntegerv(0x0D33, v);
    CHECK(v[0] == 8192);
    GLfloat aniso = 0;
    glGetFloatv(0x84FF, &aniso);                                                // GL_MAX_TEXTURE_MAX_ANISOTROPY_EXT
    CHECK(aniso == 16.0f);

    // A window-less context: framebuffer 0 is 640x360, viewport and scissor start at that size.
    CHECK(offscreen(640, 360, 24, 8) == 0);
    glGetIntegerv(0x0BA2, v);                                                   // GL_VIEWPORT
    CHECK(v[0] == 0 && v[1] == 0 && v[2] == 640 && v[3] == 360);
    glGetIntegerv(0x0C10, v);                                                   // GL_SCISSOR_BOX
    CHECK(v[2] == 640 && v[3] == 360);
    CHECK(glGetError() == 0);

    // Capabilities and blend state.
    CHECK(glIsEnabled(0x0BE2) == 0);                                            // GL_BLEND
    glEnable(0x0BE2);
    GLboolean b = 0;
    glGetBooleanv(0x0BE2, &b);
    CHECK(glIsEnabled(0x0BE2) == 1 && b == 1);
    glDisable(0x0BE2);
    CHECK(glIsEnabled(0x0BE2) == 0);
    glBlendFuncSeparate(0x0302, 0x0303, 1, 0);                                  // SRC_ALPHA, ONE_MINUS_SRC_ALPHA, ONE, ZERO
    glGetIntegerv(0x80C9, v); CHECK(v[0] == 0x0302);                            // GL_BLEND_SRC_RGB
    glGetIntegerv(0x80CA, v); CHECK(v[0] == 0);                                 // GL_BLEND_DST_ALPHA
    glBlendFunci(9, 1, 1);
    CHECK(glGetError() == 0x0501);
    glEnable(0xDEAD);
    CHECK(glGetError() == 0x0500 && glGetError() == 0);                         // GL_INVALID_ENUM, then cleared
    glDepthRangef(0.0f, 20000.0f);                                              // the game's 2D mode: clamps to (0, 1)
    GLfloat range[2] = {-1, -1};
    glGetFloatv(0x0B70, range);                                                 // GL_DEPTH_RANGE
    CHECK(range[0] == 0.0f && range[1] == 1.0f);
    glViewport(1, 2, 3, 4);
    glGetIntegerv(0x0BA2, v);
    CHECK(v[0] == 1 && v[1] == 2 && v[2] == 3 && v[3] == 4);
    glPolygonMode(0x0404, 0x1B01);                                              // FRONT, LINE (vsimgui style)
    CHECK(glGetError() == 0x0500);                                              // as Apple's core profile
    glPolygonMode(0x0408, 0x1B01);                                              // FRONT_AND_BACK, LINE
    glGetIntegerv(0x0B40, v);                                                   // GL_POLYGON_MODE
    CHECK(v[0] == 0x1B01 && glGetError() == 0);
    glPolygonMode(0x0408, 0x1B02);
    GL(void, glLineWidth, GLfloat);
    glLineWidth(1.5f);                                                          // the game's start-up call
    CHECK(glGetError() == 0x0501);                                              // forward-compatible: no wide lines
    glLineWidth(0.5f);
    CHECK(glGetError() == 0);
    glLineWidth(1.0f);
    glDisable(0x92E0);                                                          // GL_DEBUG_OUTPUT: not in Apple's 4.1
    CHECK(glGetError() == 0x0500);

    // Object names and bindings.
    GLuint buf[2] = {0, 0}, vao = 0, tex = 0, fbo = 0;
    glGenBuffers(2, buf);
    CHECK(buf[0] != 0 && buf[1] != 0 && buf[0] != buf[1]);
    glBindBuffer(0x8892, buf[0]);                                               // GL_ARRAY_BUFFER
    glGetIntegerv(0x8894, v); CHECK(v[0] == (GLint)buf[0]);                     // GL_ARRAY_BUFFER_BINDING
    glBindBuffer(0x8892, 12345);                                                // never generated: core profile error
    CHECK(glGetError() == 0x0502);
    glGenVertexArrays(1, &vao);
    glBindVertexArray(vao);
    glGetIntegerv(0x85B5, v); CHECK(v[0] == (GLint)vao);                        // GL_VERTEX_ARRAY_BINDING
    glBindBuffer(0x8893, buf[1]);                                               // GL_ELEMENT_ARRAY_BUFFER is VAO state
    glVertexAttribPointer(0, 3, 0x1406, 0, 0, (void *)0);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(99, 3, 0x1406, 0, 0, (void *)0);
    CHECK(glGetError() == 0x0501);
    glBindVertexArray(0);
    glGetIntegerv(0x8895, v); CHECK(v[0] == 0);                                 // element binding belongs to the VAO
    glBindVertexArray(vao);
    glGetIntegerv(0x8895, v); CHECK(v[0] == (GLint)buf[1]);
    glDeleteBuffers(1, &buf[0]);
    glGetIntegerv(0x8894, v); CHECK(v[0] == 0);                                 // deleting unbinds

    glGenTextures(1, &tex);
    glActiveTexture(0x84C0 + 3);
    glBindTexture(0x0DE1, tex);                                                 // GL_TEXTURE_2D
    glGetIntegerv(0x84E0, v); CHECK(v[0] == 0x84C3);                            // GL_ACTIVE_TEXTURE
    glGetIntegerv(0x8069, v); CHECK(v[0] == (GLint)tex);                        // GL_TEXTURE_BINDING_2D
    glTexParameteri(0x0DE1, 0x2801, 0x2600);                                    // MIN_FILTER = NEAREST
    glTexParameteri(0x0DE1, 0x813D, 4);                                         // MAX_LEVEL = 4
    glGetTexParameteriv(0x0DE1, 0x2801, v); CHECK(v[0] == 0x2600);
    glGetTexParameteriv(0x0DE1, 0x813D, v); CHECK(v[0] == 4);
    glBindTexture(0x8513, tex);                                                 // same object as a cube map: error
    CHECK(glGetError() == 0x0502);

    glGenFramebuffers(1, &fbo);
    glBindFramebuffer(0x8D40, fbo);
    glGetIntegerv(0x8CA6, v); CHECK(v[0] == (GLint)fbo);                        // GL_DRAW_FRAMEBUFFER_BINDING
    glFramebufferTexture2D(0x8D40, 0x8CE0, 0x0DE1, tex, 0);
    GLenum bufs[2] = {0x8CE0, 0x8CE1};
    glDrawBuffers(2, bufs);
    glGetIntegerv(0x8826, v); CHECK(v[0] == 0x8CE1);                            // GL_DRAW_BUFFER1
    glDrawBuffers(0, bufs);                                                     // VSSurvivalMod does this
    glGetIntegerv(0x8825, v); CHECK(v[0] == 0);
    glBindFramebuffer(0x8D40, 0);
    glGetIntegerv(0x0C01, v); CHECK(v[0] == 0x0405);                            // GL_DRAW_BUFFER on framebuffer 0 = GL_BACK
    CHECK(glGetError() == 0);

    // ---- ----------------------------------------------------------------------------
    // Exports: only vsm_gl*, the vsm_* of vsmetal.h and vsr_backend (the translator's C API stays hidden).
    CHECK(dlsym(lib, "vsm_set_shader_cache_dir") != NULL);
    CHECK(dlsym(lib, "vsm_shader_compile") == NULL && dlsym(lib, "vsm_program_link") == NULL);
    // Name reuse as Apple's GL ("4.1 Metal - 91.7", probed): one name = lowest free; n names = lowest run of n.
    GL(void, glGenRenderbuffers, GLsizei, GLuint *);
    GL(void, glDeleteRenderbuffers, GLsizei, const GLuint *);
    GL(void, glBindRenderbuffer, GLenum, GLuint);
    GL(GLboolean, glIsRenderbuffer, GLuint);
    GLuint rb[8], one, two[2];
    glGenRenderbuffers(8, rb);
    CHECK(rb[0] == 1 && rb[7] == 8);
    GLuint del1[3] = {6, 2, 4};
    glDeleteRenderbuffers(3, del1);
    glGenRenderbuffers(1, &one); CHECK(one == 2);
    glGenRenderbuffers(1, &one); CHECK(one == 4);
    glGenRenderbuffers(1, &one); CHECK(one == 6);
    glGenRenderbuffers(1, &one); CHECK(one == 9);
    GLuint del2[3] = {3, 5, 7};
    glDeleteRenderbuffers(3, del2);
    glGenRenderbuffers(2, two); CHECK(two[0] == 10 && two[1] == 11);   // no two consecutive free names below 10
    glGenRenderbuffers(1, &one); CHECK(one == 3);
    // Renderbuffer names and binding (the trimmed traces restore glBindRenderbuffer(GL_RENDERBUFFER, 0)).
    glBindRenderbuffer(0x8D41, 0);                                              // GL_RENDERBUFFER
    CHECK(glGetError() == 0);
    CHECK(glIsRenderbuffer(rb[0]) == 0);                                        // generated, never bound
    glBindRenderbuffer(0x8D41, rb[0]);
    glGetIntegerv(0x8CA7, v); CHECK(v[0] == (GLint)rb[0]);                      // GL_RENDERBUFFER_BINDING
    CHECK(glIsRenderbuffer(rb[0]) == 1);
    glBindRenderbuffer(0x8D41, 778);                                            // never generated
    CHECK(glGetError() == 0x0502);
    glBindRenderbuffer(0x0DE1, 0);
    CHECK(glGetError() == 0x0500);
    glDeleteRenderbuffers(1, &rb[0]);
    glGetIntegerv(0x8CA7, v); CHECK(v[0] == 0);
    // Every GL 4.1 texture target binds as on Apple's GL; the target is fixed by the first bind.
    GLuint t1 = 0;
    glGenTextures(1, &t1);
    glBindTexture(0x0DE0, 0);                                                   // GL_TEXTURE_1D
    glBindTexture(0x84F5, 0);                                                   // GL_TEXTURE_RECTANGLE
    glBindTexture(0x9100, 0);                                                   // GL_TEXTURE_2D_MULTISAMPLE
    glBindTexture(0x9009, 0);                                                   // GL_TEXTURE_CUBE_MAP_ARRAY
    glBindTexture(0x8C2A, 0);                                                   // GL_TEXTURE_BUFFER
    glBindTexture(0x8C18, 0);                                                   // GL_TEXTURE_1D_ARRAY
    CHECK(glGetError() == 0);
    glBindTexture(0x0DE0, t1);
    glGetIntegerv(0x8068, v); CHECK(v[0] == (GLint)t1);                         // GL_TEXTURE_BINDING_1D
    glBindTexture(0x0DE1, t1);
    CHECK(glGetError() == 0x0502);
    glBindTexture(0x1234, 0);
    CHECK(glGetError() == 0x0500);
    // Texture object 0 is a real (default) texture: parameters stick to it.
    glBindTexture(0x0DE1, 0);
    glTexParameteri(0x0DE1, 0x2801, 0x2601);                                    // MIN_FILTER = LINEAR on texture 0
    glGetTexParameteriv(0x0DE1, 0x2801, v); CHECK(v[0] == 0x2601);
    CHECK(glGetError() == 0);
    glActiveTexture(0x84C0);

    // Not-yet-implemented module entry points and names outside the inventory must be harmless.
    set_diag("count", 1);
    glDrawArrays(4, 0, 3);
    glDrawArrays(4, 0, 3);
    CHECK(glGetError() == 0);
    glUseProgram(77);
    CHECK(glGetError() == 0x0501);
    glBegin(4);
    CHECK(glGetError() == 0x0502);
    VsmStats st;
    get_stats(&st);
    // glDrawArrays is implemented by M6 now (no weak stub hit); glBegin is outside the inventory (trampoline).
    CHECK(st.unimplementedCalls >= 1 && st.glCalls >= 5);
    uint64_t counts[512];
    call_counts(names, counts, 512);
    for (int i = 0; i < n; i++)
        if (!strcmp(names[i], "glDrawArrays")) CHECK(counts[i] == 2);
    set_diag("count", 0);

    void (*glFinish)(void) = get_proc("glFinish");
    glFinish();
    CHECK(glGetError() == 0);
    swap(NULL);
    get_stats(&st);
    CHECK(st.frames == 1);
    shutdown_();
    CHECK(init() == 0);        // can come back up

    // Per-window GL state: each window keeps its own context-local state over shared objects, as
    // Apple's GL gives every context its own. Offscreen windows stand in for GLFW windows here.
    {
        void (*make_current)(void *) = sym("vsm_make_current");
        void *(*get_current)(void) = sym("vsm_get_current");
        void (*detach)(void *) = sym("vsm_window_detach");
        GLint v[4];
        CHECK(offscreen(64, 48, 24, 8) == 0);
        void *wa = get_current();
        CHECK(wa != NULL);
        glGetIntegerv(0x0BA2 /* GL_VIEWPORT */, v);
        CHECK(v[0] == 0 && v[1] == 0 && v[2] == 64 && v[3] == 48);
        glViewport(1, 2, 3, 4);
        glEnable(0x0BE2 /* GL_BLEND */);
        GLuint tex = 0;
        glGenTextures(1, &tex);
        glActiveTexture(0x84C0 + 3);
        glBindTexture(0x0DE1, tex);
        CHECK(offscreen(32, 16, 24, 8) == 0); // a new window is current: GL defaults, viewport = its size
        void *wb = get_current();
        CHECK(wb != NULL && wb != wa);
        glGetIntegerv(0x0BA2, v);
        CHECK(v[0] == 0 && v[1] == 0 && v[2] == 32 && v[3] == 16);
        CHECK(!glIsEnabled(0x0BE2));
        glGetIntegerv(0x84E0 /* GL_ACTIVE_TEXTURE */, v);
        CHECK(v[0] == 0x84C0);
        glActiveTexture(0x84C0 + 3);
        glGetIntegerv(0x8069 /* GL_TEXTURE_BINDING_2D */, v);
        CHECK(v[0] == 0);
        glBindTexture(0x0DE1, tex); // objects are shared
        CHECK(glGetError() == 0);
        glViewport(5, 6, 7, 8);
        make_current(wa);
        CHECK(get_current() == wa);
        glGetIntegerv(0x0BA2, v);
        CHECK(v[0] == 1 && v[1] == 2 && v[2] == 3 && v[3] == 4);
        CHECK(glIsEnabled(0x0BE2));
        glGetIntegerv(0x8069, v);
        CHECK(v[0] == (GLint)tex);
        make_current(wb);
        glGetIntegerv(0x0BA2, v);
        CHECK(v[0] == 5 && v[1] == 6 && v[2] == 7 && v[3] == 8);
        CHECK(!glIsEnabled(0x0BE2));
        make_current(NULL); // no window current: supported, the state of wb is kept
        CHECK(get_current() == NULL);
        make_current(wb);
        glGetIntegerv(0x0BA2, v);
        CHECK(v[0] == 5 && v[1] == 6 && v[2] == 7 && v[3] == 8);
        detach(wb);
        CHECK(get_current() == NULL);
        make_current(wa);
        glGetIntegerv(0x0BA2, v);
        CHECK(v[0] == 1 && v[1] == 2 && v[2] == 3 && v[3] == 4);
        get_stats(&st);
        CHECK(st.contextSwitches >= 5);
        CHECK(glGetError() == 0);
    }
    shutdown_();

    printf("%d checks, %d failures\n", checks, failures);
    return failures ? 1 : 0;
}
