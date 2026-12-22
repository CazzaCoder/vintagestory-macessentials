// Core tests for the any-mod pass: the state setters and getters, glIs*, fences, query and
// buffer getters, vertex attribute current values, sampler and texture parameter getters, and the extension list.
// Loads libvsmetal.dylib like the seam (dlopen + vsm_get_proc_address) and runs on an offscreen context. Expected
// values are Apple's GL on this Mac unless a comment says otherwise.
//   usage: test_core_any <path to libvsmetal.dylib>
#define GL_SILENCE_DEPRECATION
#include <OpenGL/gl3.h>
#include <dlfcn.h>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>

static int failures = 0, checks = 0;
#define CHECK(c)                                                                                                     \
    do {                                                                                                             \
        checks++;                                                                                                    \
        if (!(c)) { failures++; printf("FAIL line %d: %s\n", __LINE__, #c); }                                        \
    } while (0)
#define CHECK_ERR(e)                                                                                                 \
    do {                                                                                                             \
        GLenum err_ = p_glGetError();                                                                                \
        checks++;                                                                                                    \
        if (err_ != (GLenum)(e)) { failures++; printf("FAIL line %d: error 0x%x, expected 0x%x\n", __LINE__, err_, (unsigned)(e)); } \
    } while (0)

// GL enums newer than Apple's headers
#define GL_FIRST_VERTEX_CONVENTION_ 0x8E4D
#define GL_SAMPLE_MASK_VALUE_ 0x8E52
#define GL_MIN_SAMPLE_SHADING_VALUE_ 0x8C37
#define GL_INTERNALFORMAT_SUPPORTED_ 0x826F
#define GL_NUM_SAMPLE_COUNTS 0x9380
extern "C" void glGetInternalformativ(GLenum target, GLenum internalformat, GLenum pname, GLsizei bufSize, GLint *params); // GL 4.2: not in Apple's header

static void *gLib;
static void *(*gProc)(const char *);
static void *need(const char *name) {
    void *p = gProc(name);
    if (!p) { printf("missing GL function %s\n", name); exit(2); }
    return p;
}
#define GLF(name) static decltype(&::name) p_##name
#define LOAD(name) p_##name = (decltype(&::name))need(#name)

GLF(glGetError); GLF(glEnable); GLF(glDisable); GLF(glIsEnabled); GLF(glEnablei); GLF(glDisablei); GLF(glIsEnabledi);
GLF(glColorMaski); GLF(glGetBooleani_v); GLF(glGetIntegeri_v); GLF(glGetFloati_v); GLF(glGetInteger64v); GLF(glGetIntegerv);
GLF(glGetFloatv); GLF(glGetBooleanv); GLF(glGetDoublev); GLF(glBlendFunci); GLF(glBlendEquationi); GLF(glPolygonOffset);
GLF(glPointSize); GLF(glPointParameterf); GLF(glClampColor); GLF(glSampleCoverage); GLF(glSampleMaski); GLF(glClearDepth);
GLF(glClearStencil); GLF(glBlendColor); GLF(glProvokingVertex); GLF(glLogicOp); GLF(glFrontFace); GLF(glHint);
GLF(glPrimitiveRestartIndex); GLF(glMinSampleShading); GLF(glGetStringi); GLF(glGetString); GLF(glIsBuffer); GLF(glIsTexture);
GLF(glIsProgram); GLF(glIsShader); GLF(glIsVertexArray); GLF(glIsQuery); GLF(glIsSampler); GLF(glIsFramebuffer); GLF(glIsSync);
GLF(glGenBuffers); GLF(glBindBuffer); GLF(glBufferData); GLF(glDeleteBuffers); GLF(glGenTextures); GLF(glBindTexture);
GLF(glDeleteTextures); GLF(glGenVertexArrays); GLF(glBindVertexArray); GLF(glDeleteVertexArrays); GLF(glGenQueries);
GLF(glDeleteQueries); GLF(glGenSamplers); GLF(glDeleteSamplers); GLF(glCreateProgram); GLF(glDeleteProgram); GLF(glCreateShader);
GLF(glDeleteShader); GLF(glFenceSync); GLF(glClientWaitSync); GLF(glWaitSync); GLF(glDeleteSync); GLF(glGetSynciv);
GLF(glGetQueryiv); GLF(glBindBufferRange); GLF(glGetBufferParameteriv); GLF(glVertexAttrib4f); GLF(glVertexAttrib1f);
GLF(glVertexAttrib4Nub); GLF(glVertexAttribI4i); GLF(glVertexAttribI4ui); GLF(glVertexAttribP4ui); GLF(glVertexAttrib4s);
GLF(glGetVertexAttribfv); GLF(glGetVertexAttribiv); GLF(glGetVertexAttribIiv); GLF(glVertexAttribPointer);
GLF(glVertexAttribIPointer); GLF(glEnableVertexAttribArray); GLF(glDisableVertexAttribArray); GLF(glGetVertexAttribPointerv);
GLF(glSamplerParameteri); GLF(glSamplerParameterf); GLF(glSamplerParameterfv); GLF(glGetSamplerParameteriv);
GLF(glGetSamplerParameterfv); GLF(glTexParameteri); GLF(glTexParameterIiv); GLF(glGetTexParameterfv); GLF(glGetTexParameteriv);
GLF(glGetTexParameterIiv); GLF(glGetInternalformativ); GLF(glGetShaderPrecisionFormat); GLF(glReleaseShaderCompiler);
GLF(glFlush); GLF(glFinish); GLF(glPixelStoref); GLF(glDepthRange); GLF(glStencilFuncSeparate); GLF(glStencilOpSeparate);
GLF(glVertexAttribLPointer); GLF(glVertexAttribL1d); GLF(glVertexAttribL4d); GLF(glGetVertexAttribLdv); GLF(glVertexAttribL2dv);
GLF(glStencilMaskSeparate); GLF(glBlendFuncSeparatei); GLF(glBlendEquationSeparatei); GLF(glGetMultisamplefv);

GLF(glGenRenderbuffers); GLF(glBindRenderbuffer); GLF(glRenderbufferStorage); GLF(glDeleteRenderbuffers); GLF(glGenFramebuffers);
GLF(glBindFramebuffer); GLF(glDeleteFramebuffers); GLF(glFramebufferRenderbuffer); GLF(glFramebufferTexture2D); GLF(glFramebufferTexture);
GLF(glFramebufferTexture3D); GLF(glGetFramebufferAttachmentParameteriv); GLF(glTexImage2D); GLF(glTexImage3D); GLF(glCheckFramebufferStatus);
GLF(glGetRenderbufferParameteriv);

static GLint geti(GLenum pname) { GLint v = -12345; p_glGetIntegerv(pname, &v); return v; }
static GLfloat getf(GLenum pname) { GLfloat v = -12345; p_glGetFloatv(pname, &v); return v; }

static void testState() {
    // per-buffer blend, colour mask
    p_glEnable(GL_BLEND);
    GLboolean b = 0;
    p_glGetBooleani_v(GL_BLEND, 7, &b);
    CHECK(b == GL_TRUE); // glEnable sets every buffer
    p_glDisablei(GL_BLEND, 3);
    CHECK(p_glIsEnabledi(GL_BLEND, 3) == GL_FALSE && p_glIsEnabledi(GL_BLEND, 2) == GL_TRUE);
    CHECK(p_glIsEnabled(GL_BLEND) == GL_TRUE); // buffer 0
    p_glEnablei(GL_BLEND, 8);
    CHECK_ERR(GL_INVALID_VALUE);
    p_glIsEnabledi(GL_BLEND, 8);
    CHECK_ERR(GL_INVALID_VALUE);
    p_glEnablei(GL_DEPTH_TEST, 0);
    CHECK_ERR(GL_INVALID_ENUM);
    p_glDisable(GL_BLEND);
    CHECK(p_glIsEnabledi(GL_BLEND, 2) == GL_FALSE);
    p_glColorMaski(2, GL_TRUE, GL_FALSE, GL_TRUE, GL_FALSE);
    GLint m[4] = {};
    p_glGetIntegeri_v(GL_COLOR_WRITEMASK, 2, m);
    CHECK(m[0] == 1 && m[1] == 0 && m[2] == 1 && m[3] == 0);
    p_glGetIntegeri_v(GL_COLOR_WRITEMASK, 0, m);
    CHECK(m[1] == 1);
    p_glColorMaski(2, 1, 1, 1, 1);
    p_glBlendFunci(1, GL_ONE, GL_SRC_ALPHA);
    p_glBlendEquationi(1, GL_MAX);
    GLint v = 0;
    p_glGetIntegeri_v(GL_BLEND_SRC_RGB, 1, &v);
    CHECK(v == GL_ONE);
    p_glGetIntegeri_v(GL_BLEND_DST_ALPHA, 1, &v);
    CHECK(v == GL_SRC_ALPHA);
    p_glGetIntegeri_v(GL_BLEND_EQUATION_RGB, 1, &v);
    CHECK(v == GL_MAX);
    p_glBlendFuncSeparatei(1, GL_ONE, GL_ZERO, GL_ONE, GL_ZERO);
    p_glBlendEquationSeparatei(1, GL_FUNC_ADD, GL_FUNC_ADD);
    CHECK_ERR(GL_NO_ERROR);
    GLfloat vp[4] = {};
    p_glGetFloati_v(GL_VIEWPORT, 0, vp);
    CHECK(vp[2] == 64 && vp[3] == 32);
    p_glGetFloati_v(GL_VIEWPORT, 16, vp);
    CHECK_ERR(GL_INVALID_VALUE);
    p_glGetIntegeri_v(GL_UNIFORM_BUFFER_BINDING, 80, &v);
    CHECK_ERR(GL_INVALID_VALUE);

    // polygon offset, points, clamp, coverage, sample mask
    p_glPolygonOffset(1.5f, -2.0f);
    CHECK(getf(GL_POLYGON_OFFSET_FACTOR) == 1.5f && getf(GL_POLYGON_OFFSET_UNITS) == -2.0f);
    p_glPointSize(0.0f);
    CHECK_ERR(GL_INVALID_VALUE);
    p_glPointSize(600.0f);
    CHECK_ERR(GL_NO_ERROR);
    CHECK(getf(GL_POINT_SIZE) == 600.0f);
    p_glPointSize(1.0f);
    GLfloat range[2] = {};
    p_glGetFloatv(GL_POINT_SIZE_RANGE, range);
    CHECK(range[0] == 1 && range[1] == 64);
    p_glPointParameterf(GL_POINT_FADE_THRESHOLD_SIZE, -1.0f);
    CHECK_ERR(GL_INVALID_VALUE);
    p_glPointParameterf(GL_POINT_SPRITE_COORD_ORIGIN, (GLfloat)GL_LOWER_LEFT);
    CHECK(geti(GL_POINT_SPRITE_COORD_ORIGIN) == GL_LOWER_LEFT);
    p_glPointParameterf(GL_POINT_SPRITE_COORD_ORIGIN, (GLfloat)GL_UPPER_LEFT);
    CHECK(geti(GL_CLAMP_READ_COLOR) == GL_FIXED_ONLY);
    p_glClampColor(GL_CLAMP_READ_COLOR, GL_FALSE);
    CHECK(geti(GL_CLAMP_READ_COLOR) == GL_FALSE);
    p_glClampColor(0x891A /* GL_CLAMP_VERTEX_COLOR */, GL_FALSE);
    CHECK_ERR(GL_INVALID_ENUM);
    p_glClampColor(GL_CLAMP_READ_COLOR, 7);
    CHECK_ERR(GL_INVALID_ENUM);
    p_glClampColor(GL_CLAMP_READ_COLOR, GL_FIXED_ONLY);
    p_glSampleCoverage(2.0f, GL_TRUE);
    CHECK(getf(GL_SAMPLE_COVERAGE_VALUE) == 1.0f);
    GLboolean inv = 0;
    p_glGetBooleanv(GL_SAMPLE_COVERAGE_INVERT, &inv);
    CHECK(inv == GL_TRUE);
    p_glSampleCoverage(1.0f, GL_FALSE);
    p_glSampleMaski(0, 0x5u);
    p_glGetIntegeri_v(GL_SAMPLE_MASK_VALUE_, 0, &v);
    CHECK(v == 5);
    p_glSampleMaski(1, 0x5u);
    CHECK_ERR(GL_INVALID_VALUE);
    p_glSampleMaski(0, ~0u);
    p_glMinSampleShading(0.5f);
    CHECK(getf(GL_MIN_SAMPLE_SHADING_VALUE_) == 0.5f);
    p_glMinSampleShading(0.0f);
    GLfloat pos[2];
    p_glGetMultisamplefv(GL_SAMPLE_POSITION, 0, pos);
    CHECK_ERR(GL_INVALID_VALUE); // no samples (single-sampled; Apple: INVALID_FRAMEBUFFER_OPERATION on fb 0)

    // clears, blend colour, provoking vertex, logic op, front face, hints, restart index, depth range
    p_glClearDepth(2.0);
    CHECK(getf(GL_DEPTH_CLEAR_VALUE) == 1.0f);
    p_glClearDepth(1.0);
    p_glClearStencil(0x1FF);
    CHECK(geti(GL_STENCIL_CLEAR_VALUE) == 0xFF);
    p_glClearStencil(0);
    p_glBlendColor(2.0f, -1.0f, 0.5f, 0.25f);
    GLfloat bc[4] = {};
    p_glGetFloatv(GL_BLEND_COLOR, bc);
    CHECK(bc[0] == 2.0f && bc[1] == -1.0f && bc[3] == 0.25f); // unclamped
    p_glBlendColor(0, 0, 0, 0);
    CHECK(geti(GL_PROVOKING_VERTEX) == GL_LAST_VERTEX_CONVENTION);
    p_glProvokingVertex(GL_FIRST_VERTEX_CONVENTION_);
    CHECK(geti(GL_PROVOKING_VERTEX) == GL_FIRST_VERTEX_CONVENTION_);
    p_glProvokingVertex(GL_LAST_VERTEX_CONVENTION);
    p_glProvokingVertex(0x1234);
    CHECK_ERR(GL_INVALID_ENUM);
    p_glLogicOp(GL_XOR);
    CHECK(geti(GL_LOGIC_OP_MODE) == GL_XOR);
    p_glLogicOp(0x1234);
    CHECK_ERR(GL_INVALID_ENUM);
    p_glLogicOp(GL_COPY);
    p_glFrontFace(0x1234);
    CHECK_ERR(GL_INVALID_ENUM);
    CHECK(geti(GL_FRAGMENT_SHADER_DERIVATIVE_HINT) == GL_DONT_CARE);
    p_glHint(GL_FRAGMENT_SHADER_DERIVATIVE_HINT, GL_NICEST);
    CHECK(geti(GL_FRAGMENT_SHADER_DERIVATIVE_HINT) == GL_NICEST);
    p_glHint(GL_FRAGMENT_SHADER_DERIVATIVE_HINT, GL_DONT_CARE);
    p_glPrimitiveRestartIndex(77);
    CHECK(geti(GL_PRIMITIVE_RESTART_INDEX) == 77);
    p_glPrimitiveRestartIndex(0);
    p_glDepthRange(0.25, 0.75);
    GLfloat dr[2] = {};
    p_glGetFloatv(GL_DEPTH_RANGE, dr);
    CHECK(dr[0] == 0.25f && dr[1] == 0.75f);
    p_glDepthRange(0, 1);
    p_glStencilFuncSeparate(GL_BACK, GL_LESS, 3, 0x0F);
    p_glStencilOpSeparate(GL_BACK, GL_KEEP, GL_INCR, GL_DECR);
    p_glStencilMaskSeparate(GL_BACK, 0x3);
    CHECK(geti(GL_STENCIL_BACK_FUNC) == GL_LESS && geti(GL_STENCIL_BACK_REF) == 3 && geti(GL_STENCIL_BACK_WRITEMASK) == 3);
    CHECK(geti(GL_STENCIL_BACK_PASS_DEPTH_FAIL) == GL_INCR && geti(GL_STENCIL_FUNC) == GL_ALWAYS);
    p_glStencilFuncSeparate(GL_BACK, GL_ALWAYS, 0, ~0u);
    p_glStencilOpSeparate(GL_BACK, GL_KEEP, GL_KEEP, GL_KEEP);
    p_glStencilMaskSeparate(GL_BACK, ~0u);
    p_glPixelStoref(GL_UNPACK_ALIGNMENT, 2.4f);
    CHECK_ERR(GL_INVALID_VALUE);
    p_glPixelStoref(GL_UNPACK_ALIGNMENT, 2.0f);
    CHECK(geti(GL_UNPACK_ALIGNMENT) == 2);
    p_glPixelStoref(GL_UNPACK_ALIGNMENT, 4.0f);

    GLint64 l = 0;
    p_glGetInteger64v(GL_MAX_SERVER_WAIT_TIMEOUT, &l);
    CHECK(l == -1);
    p_glGetInteger64v(GL_MAX_TEXTURE_SIZE, &l);
    CHECK(l == 16384);
    GLdouble d = 0;
    p_glGetDoublev(GL_POINT_SIZE, &d);
    CHECK(d == 1.0);
    GLint rangeP[2] = {}, prec = 0;
    p_glGetShaderPrecisionFormat(GL_FRAGMENT_SHADER, GL_HIGH_FLOAT, rangeP, &prec);
    CHECK(rangeP[0] == 127 && rangeP[1] == 127 && prec == 23);
    p_glGetShaderPrecisionFormat(GL_FRAGMENT_SHADER, GL_HIGH_INT, rangeP, &prec);
    CHECK(rangeP[0] == 31 && rangeP[1] == 30 && prec == 0);
    p_glGetShaderPrecisionFormat(GL_GEOMETRY_SHADER, GL_HIGH_FLOAT, rangeP, &prec);
    CHECK_ERR(GL_INVALID_ENUM);
    p_glReleaseShaderCompiler();
    CHECK_ERR(GL_NO_ERROR);
}

static void testObjects() {
    GLuint buf, tex, vao, q, smp;
    p_glGenBuffers(1, &buf);
    p_glGenTextures(1, &tex);
    p_glGenVertexArrays(1, &vao);
    p_glGenQueries(1, &q);
    p_glGenSamplers(1, &smp);
    // generated but never bound: not objects yet, except samplers (Apple)
    CHECK(!p_glIsBuffer(buf) && !p_glIsTexture(tex) && !p_glIsVertexArray(vao) && !p_glIsQuery(q) && p_glIsSampler(smp));
    p_glBindBuffer(GL_ARRAY_BUFFER, buf);
    p_glBindTexture(GL_TEXTURE_2D, tex);
    p_glBindVertexArray(vao);
    CHECK(p_glIsBuffer(buf) && p_glIsTexture(tex) && p_glIsVertexArray(vao));
    CHECK(!p_glIsBuffer(0) && !p_glIsTexture(9999) && !p_glIsFramebuffer(0));
    GLuint pr = p_glCreateProgram(), sh = p_glCreateShader(GL_VERTEX_SHADER);
    CHECK(p_glIsProgram(pr) && !p_glIsShader(pr) && p_glIsShader(sh) && !p_glIsProgram(sh));
    p_glDeleteProgram(pr);
    p_glDeleteShader(sh);

    // buffer getters, glBindBufferRange
    p_glBufferData(GL_ARRAY_BUFFER, 1024, nullptr, GL_DYNAMIC_DRAW);
    GLint v = 0;
    p_glGetBufferParameteriv(GL_ARRAY_BUFFER, GL_BUFFER_ACCESS, &v);
    CHECK(v == GL_READ_WRITE);
    p_glGetBufferParameteriv(GL_ARRAY_BUFFER, GL_BUFFER_MAPPED, &v);
    CHECK(v == GL_FALSE);
    p_glBindBufferRange(GL_UNIFORM_BUFFER, 2, buf, 256, 512);
    CHECK_ERR(GL_NO_ERROR);
    GLint64 l = 0;
    GLint i = 0;
    p_glGetIntegeri_v(GL_UNIFORM_BUFFER_BINDING, 2, &i);
    CHECK(i == (GLint)buf);
    p_glGetIntegeri_v(GL_UNIFORM_BUFFER_START, 2, &i);
    CHECK(i == 256);
    p_glGetIntegeri_v(GL_UNIFORM_BUFFER_SIZE, 2, &i);
    CHECK(i == 512);
    (void)l;
    p_glBindBufferRange(GL_UNIFORM_BUFFER, 2, buf, 100, 512);
    CHECK_ERR(GL_INVALID_VALUE); // unaligned
    p_glBindBufferRange(GL_UNIFORM_BUFFER, 2, buf, 0, 0);
    CHECK_ERR(GL_INVALID_VALUE);
    p_glBindBufferRange(GL_ARRAY_BUFFER, 2, buf, 0, 16);
    CHECK_ERR(GL_INVALID_ENUM);

    // vertex attribute current values and getters
    p_glVertexAttrib4f(5, 1, 2, 3, 4);
    GLfloat f[4] = {};
    p_glGetVertexAttribfv(5, GL_CURRENT_VERTEX_ATTRIB, f);
    CHECK(f[0] == 1 && f[3] == 4);
    p_glVertexAttrib1f(5, 7);
    p_glGetVertexAttribfv(5, GL_CURRENT_VERTEX_ATTRIB, f);
    CHECK(f[0] == 7 && f[1] == 0 && f[2] == 0 && f[3] == 1);
    p_glVertexAttrib4Nub(5, 255, 0, 51, 255);
    p_glGetVertexAttribfv(5, GL_CURRENT_VERTEX_ATTRIB, f);
    CHECK(f[0] == 1 && f[1] == 0 && std::fabs(f[2] - 0.2f) < 1e-6f);
    p_glVertexAttrib4s(5, -3, 0, 0, 1); // not normalised: the value itself
    p_glGetVertexAttribfv(5, GL_CURRENT_VERTEX_ATTRIB, f);
    CHECK(f[0] == -3);
    p_glVertexAttribI4i(5, -2, 3, 4, 5);
    GLint iv[4] = {};
    p_glGetVertexAttribIiv(5, GL_CURRENT_VERTEX_ATTRIB, iv);
    CHECK(iv[0] == -2 && iv[3] == 5);
    p_glVertexAttribP4ui(5, GL_UNSIGNED_INT_2_10_10_10_REV, GL_TRUE, 0xFFFFFFFFu);
    p_glGetVertexAttribfv(5, GL_CURRENT_VERTEX_ATTRIB, f);
    CHECK(f[0] == 1 && f[3] == 1);
    p_glVertexAttrib1f(16, 0);
    CHECK_ERR(GL_INVALID_VALUE);
    p_glVertexAttrib4f(5, 0, 0, 0, 1);
    p_glVertexAttribPointer(3, 4, GL_FLOAT, GL_FALSE, 32, (const void *)16);
    p_glEnableVertexAttribArray(3);
    p_glGetVertexAttribiv(3, GL_VERTEX_ATTRIB_ARRAY_ENABLED, iv);
    CHECK(iv[0] == 1);
    p_glGetVertexAttribiv(3, GL_VERTEX_ATTRIB_ARRAY_STRIDE, iv);
    CHECK(iv[0] == 32);
    p_glGetVertexAttribiv(3, GL_VERTEX_ATTRIB_ARRAY_BUFFER_BINDING, iv);
    CHECK(iv[0] == (GLint)buf);
    void *ptr = nullptr;
    p_glGetVertexAttribPointerv(3, GL_VERTEX_ATTRIB_ARRAY_POINTER, &ptr);
    CHECK(ptr == (void *)16);
    p_glDisableVertexAttribArray(3);
    p_glGetVertexAttribiv(3, GL_VERTEX_ATTRIB_ARRAY_ENABLED, iv);
    CHECK(iv[0] == 0);
    p_glVertexAttribIPointer(3, 2, GL_FLOAT, 0, nullptr);
    CHECK_ERR(GL_INVALID_ENUM);
    // Size GL_BGRA (GL 3.2 vertex_array_bgra): accepted normalised, as Apple (testVertexFormats has the rest).
    p_glVertexAttribPointer(4, GL_BGRA, GL_UNSIGNED_BYTE, GL_TRUE, 0, nullptr);
    CHECK_ERR(GL_NO_ERROR);
    p_glBindVertexArray(0);
    p_glGetVertexAttribiv(3, GL_VERTEX_ATTRIB_ARRAY_ENABLED, iv);
    CHECK_ERR(GL_INVALID_OPERATION);

    // sampler and texture parameter getters
    p_glSamplerParameteri(smp, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    p_glSamplerParameterf(smp, GL_TEXTURE_MAX_LOD, 4.5f);
    const GLfloat border[4] = {0.25f, 0.5f, 0.75f, 1.0f};
    p_glSamplerParameterfv(smp, GL_TEXTURE_BORDER_COLOR, border);
    GLint si = 0;
    GLfloat sf[4] = {};
    p_glGetSamplerParameteriv(smp, GL_TEXTURE_MIN_FILTER, &si);
    CHECK(si == GL_NEAREST);
    p_glGetSamplerParameterfv(smp, GL_TEXTURE_MAX_LOD, sf);
    CHECK(sf[0] == 4.5f);
    p_glGetSamplerParameterfv(smp, GL_TEXTURE_BORDER_COLOR, sf);
    CHECK(sf[1] == 0.5f && sf[2] == 0.75f);
    p_glGetSamplerParameteriv(smp, 0x1234, &si);
    CHECK_ERR(GL_INVALID_ENUM);
    p_glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    GLfloat tf = 0;
    p_glGetTexParameterfv(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, &tf);
    CHECK(tf == (GLfloat)GL_CLAMP_TO_EDGE);
    const GLint ib[4] = {7, -2, 3, 1};
    p_glTexParameterIiv(GL_TEXTURE_2D, GL_TEXTURE_BORDER_COLOR, ib);
    GLint ob[4] = {};
    p_glGetTexParameterIiv(GL_TEXTURE_2D, GL_TEXTURE_BORDER_COLOR, ob);
    CHECK(ob[0] == 7 && ob[1] == -2); // stored raw
    GLint sw = 0;
    p_glGetTexParameteriv(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_G, &sw);
    CHECK(sw == GL_GREEN);
    // texture swizzle, with Apple's errors (measured)
    p_glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_R, GL_ZERO);
    CHECK_ERR(GL_NO_ERROR);
    p_glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_A, GL_RGBA); // not a channel: Apple says INVALID_OPERATION
    CHECK_ERR(GL_INVALID_OPERATION);
    p_glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_RGBA, GL_RED); // vector-only pname
    CHECK_ERR(GL_INVALID_OPERATION);
    const GLint abgr[4] = {GL_ALPHA, GL_BLUE, GL_GREEN, GL_RED}, oneBad[4] = {GL_ONE, GL_ONE, 5, GL_ONE};
    p_glTexParameterIiv(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_RGBA, abgr);
    CHECK_ERR(GL_NO_ERROR);
    p_glTexParameterIiv(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_RGBA, oneBad); // all or nothing
    CHECK_ERR(GL_INVALID_OPERATION);
    GLint sw4[4] = {};
    p_glGetTexParameteriv(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_RGBA, sw4);
    CHECK(sw4[0] == GL_ALPHA && sw4[1] == GL_BLUE && sw4[2] == GL_GREEN && sw4[3] == GL_RED);
    p_glGetTexParameterfv(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_G, &tf);
    CHECK(tf == (GLfloat)GL_BLUE);
    p_glSamplerParameteri(smp, GL_TEXTURE_SWIZZLE_R, GL_GREEN); // texture state only
    CHECK_ERR(GL_INVALID_ENUM);
    const GLint ident[4] = {GL_RED, GL_GREEN, GL_BLUE, GL_ALPHA};
    p_glTexParameterIiv(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_RGBA, ident);

    // internal format queries: single-sampled only
    GLint counts = -1;
    p_glGetInternalformativ(GL_RENDERBUFFER, GL_RGBA8, GL_NUM_SAMPLE_COUNTS, 1, &counts);
    CHECK_ERR(GL_NO_ERROR);
    CHECK(counts == 0);
    p_glGetInternalformativ(GL_TEXTURE_2D, GL_RGBA8, GL_NUM_SAMPLE_COUNTS, 1, &counts);
    CHECK_ERR(GL_INVALID_ENUM);
    (void)GL_INTERNALFORMAT_SUPPORTED_;

    GLuint del[1] = {buf};
    p_glDeleteBuffers(1, del);
    p_glDeleteTextures(1, &tex);
    p_glDeleteVertexArrays(1, &vao);
    p_glDeleteQueries(1, &q);
    p_glDeleteSamplers(1, &smp);
    CHECK(!p_glIsSampler(smp));
    CHECK_ERR(GL_NO_ERROR);
}

static void testSyncAndQueries() {
    GLsync s = p_glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0);
    CHECK(s != nullptr && p_glIsSync(s));
    GLint v = 0;
    GLsizei len = 0;
    p_glGetSynciv(s, GL_OBJECT_TYPE, 1, &len, &v);
    CHECK(len == 1 && v == GL_SYNC_FENCE);
    p_glGetSynciv(s, GL_SYNC_CONDITION, 1, &len, &v);
    CHECK(v == GL_SYNC_GPU_COMMANDS_COMPLETE);
    GLenum r = p_glClientWaitSync(s, GL_SYNC_FLUSH_COMMANDS_BIT, 1000000000ull);
    CHECK(r == GL_CONDITION_SATISFIED || r == GL_ALREADY_SIGNALED);
    r = p_glClientWaitSync(s, 0, 0);
    CHECK(r == GL_ALREADY_SIGNALED);
    p_glGetSynciv(s, GL_SYNC_STATUS, 1, &len, &v);
    CHECK(v == GL_SIGNALED);
    CHECK(p_glClientWaitSync(s, 0x10, 0) == GL_WAIT_FAILED);
    CHECK_ERR(GL_INVALID_VALUE);
    p_glWaitSync(s, 0, 5);
    CHECK_ERR(GL_INVALID_VALUE); // timeout must be GL_TIMEOUT_IGNORED
    p_glWaitSync(s, 0, GL_TIMEOUT_IGNORED);
    CHECK_ERR(GL_NO_ERROR);
    CHECK(p_glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 1) == nullptr);
    CHECK_ERR(GL_INVALID_VALUE);
    CHECK(p_glFenceSync(0x1234, 0) == nullptr);
    CHECK_ERR(GL_INVALID_ENUM);
    p_glDeleteSync(s);
    CHECK(!p_glIsSync(s));
    p_glDeleteSync(nullptr);
    CHECK_ERR(GL_NO_ERROR);
    p_glDeleteSync((GLsync)(uintptr_t)0x1234);
    CHECK_ERR(GL_INVALID_VALUE);
    p_glFinish();

    GLint bits = -1;
    p_glGetQueryiv(GL_SAMPLES_PASSED, GL_QUERY_COUNTER_BITS, &bits);
    CHECK(bits == 32);
    p_glGetQueryiv(GL_ANY_SAMPLES_PASSED, GL_QUERY_COUNTER_BITS, &bits);
    CHECK(bits == 1);
    // GL_TIME_ELAPSED: accepted, always 0, so the honest answer is 0 bits (Apple says 32 and answers 0)
    p_glGetQueryiv(GL_TIME_ELAPSED, GL_QUERY_COUNTER_BITS, &bits);
    CHECK(bits == 0);
    p_glGetQueryiv(GL_SAMPLES_PASSED, GL_CURRENT_QUERY, &bits);
    CHECK(bits == 0);
    p_glGetQueryiv(0x1234, GL_CURRENT_QUERY, &bits);
    CHECK_ERR(GL_INVALID_ENUM);
}

static GLint fap(GLenum target, GLenum att, GLenum pname) {
    GLint v = -12345;
    p_glGetFramebufferAttachmentParameteriv(target, att, pname, &v);
    return v;
}

static void testFramebufferQueries() {
    // framebuffer 0 (24 depth bits and 8 stencil asked at attach): as Apple's answers
    p_glBindFramebuffer(GL_FRAMEBUFFER, 0);
    CHECK(fap(GL_FRAMEBUFFER, GL_BACK_LEFT, GL_FRAMEBUFFER_ATTACHMENT_OBJECT_TYPE) == GL_FRAMEBUFFER_DEFAULT);
    CHECK(fap(GL_FRAMEBUFFER, GL_BACK_LEFT, GL_FRAMEBUFFER_ATTACHMENT_RED_SIZE) == 8 && fap(GL_FRAMEBUFFER, GL_BACK_LEFT, GL_FRAMEBUFFER_ATTACHMENT_ALPHA_SIZE) == 8);
    CHECK(fap(GL_FRAMEBUFFER, GL_BACK_LEFT, GL_FRAMEBUFFER_ATTACHMENT_COMPONENT_TYPE) == GL_UNSIGNED_NORMALIZED);
    CHECK(fap(GL_FRAMEBUFFER, GL_BACK_LEFT, GL_FRAMEBUFFER_ATTACHMENT_COLOR_ENCODING) == GL_LINEAR);
    CHECK(fap(GL_FRAMEBUFFER, GL_FRONT_LEFT, GL_FRAMEBUFFER_ATTACHMENT_OBJECT_TYPE) == GL_NONE);
    CHECK(fap(GL_FRAMEBUFFER, GL_DEPTH, GL_FRAMEBUFFER_ATTACHMENT_DEPTH_SIZE) == 32);
    CHECK(fap(GL_FRAMEBUFFER, GL_STENCIL, GL_FRAMEBUFFER_ATTACHMENT_STENCIL_SIZE) == 8);
    CHECK(fap(GL_FRAMEBUFFER, GL_STENCIL, GL_FRAMEBUFFER_ATTACHMENT_COMPONENT_TYPE) == GL_UNSIGNED_NORMALIZED);
    fap(GL_FRAMEBUFFER, GL_BACK, GL_FRAMEBUFFER_ATTACHMENT_OBJECT_TYPE);
    CHECK_ERR(GL_INVALID_ENUM);
    fap(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_FRAMEBUFFER_ATTACHMENT_OBJECT_TYPE);
    CHECK_ERR(GL_INVALID_ENUM);

    GLuint r[2], t[2], f;
    p_glGenRenderbuffers(2, r);
    p_glBindRenderbuffer(GL_RENDERBUFFER, r[0]);
    p_glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA16F, 16, 16);
    p_glBindRenderbuffer(GL_RENDERBUFFER, r[1]);
    p_glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH24_STENCIL8, 16, 16);
    GLint v = 0;
    p_glGetRenderbufferParameteriv(GL_RENDERBUFFER, GL_RENDERBUFFER_STENCIL_SIZE, &v);
    CHECK(v == 8);
    p_glGenTextures(2, t);
    p_glBindTexture(GL_TEXTURE_2D, t[0]);
    p_glTexImage2D(GL_TEXTURE_2D, 0, GL_RGB8, 16, 16, 0, GL_RGB, GL_UNSIGNED_BYTE, nullptr);
    p_glGenFramebuffers(1, &f);
    p_glBindFramebuffer(GL_FRAMEBUFFER, f);
    p_glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, r[0]);
    p_glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT1, GL_TEXTURE_2D, t[0], 0);
    p_glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT, GL_RENDERBUFFER, r[1]);
    CHECK_ERR(GL_NO_ERROR);
    CHECK(p_glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
    CHECK(fap(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_FRAMEBUFFER_ATTACHMENT_OBJECT_TYPE) == GL_RENDERBUFFER);
    CHECK(fap(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_FRAMEBUFFER_ATTACHMENT_OBJECT_NAME) == (GLint)r[0]);
    CHECK(fap(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_FRAMEBUFFER_ATTACHMENT_RED_SIZE) == 16);
    CHECK(fap(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_FRAMEBUFFER_ATTACHMENT_COMPONENT_TYPE) == GL_FLOAT);
    CHECK(fap(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT1, GL_FRAMEBUFFER_ATTACHMENT_OBJECT_TYPE) == GL_TEXTURE);
    CHECK(fap(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT1, GL_FRAMEBUFFER_ATTACHMENT_OBJECT_NAME) == (GLint)t[0]);
    CHECK(fap(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT1, GL_FRAMEBUFFER_ATTACHMENT_ALPHA_SIZE) == 0); // RGB8
    CHECK(fap(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT1, GL_FRAMEBUFFER_ATTACHMENT_TEXTURE_LEVEL) == 0);
    CHECK(fap(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_FRAMEBUFFER_ATTACHMENT_DEPTH_SIZE) == 24);
    CHECK(fap(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT, GL_FRAMEBUFFER_ATTACHMENT_STENCIL_SIZE) == 8);
    fap(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT, GL_FRAMEBUFFER_ATTACHMENT_COMPONENT_TYPE);
    CHECK_ERR(GL_INVALID_OPERATION);
    CHECK(fap(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT2, GL_FRAMEBUFFER_ATTACHMENT_OBJECT_TYPE) == GL_NONE);
    CHECK(fap(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT2, GL_FRAMEBUFFER_ATTACHMENT_OBJECT_NAME) == 0);
    fap(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT2, GL_FRAMEBUFFER_ATTACHMENT_RED_SIZE);
    CHECK_ERR(GL_INVALID_OPERATION); // nothing attached
    fap(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT1, 0x1234);
    CHECK_ERR(GL_INVALID_ENUM);
    p_glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, 4242);
    CHECK_ERR(GL_INVALID_OPERATION);
    p_glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, r[0]);
    CHECK_ERR(GL_INVALID_ENUM);
    // glFramebufferTexture with a 2D texture, glFramebufferTexture3D into a 3D texture's slice
    p_glFramebufferTexture(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT2, t[0], 0);
    CHECK_ERR(GL_NO_ERROR);
    CHECK(fap(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT2, GL_FRAMEBUFFER_ATTACHMENT_OBJECT_NAME) == (GLint)t[0]);
    p_glBindTexture(GL_TEXTURE_3D, t[1]);
    p_glTexImage3D(GL_TEXTURE_3D, 0, GL_RGBA8, 16, 16, 4, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    p_glFramebufferTexture3D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT3, GL_TEXTURE_3D, t[1], 0, 2);
    CHECK_ERR(GL_NO_ERROR);
    CHECK(fap(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT3, GL_FRAMEBUFFER_ATTACHMENT_TEXTURE_LAYER) == 2);
    p_glFramebufferTexture(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT3, t[1], 0); // layered: not implemented
    CHECK_ERR(GL_INVALID_OPERATION);
    p_glFramebufferTexture3D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT3, GL_TEXTURE_2D, t[1], 0, 0);
    CHECK_ERR(GL_INVALID_OPERATION);
    p_glBindFramebuffer(GL_FRAMEBUFFER, 0);
    p_glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, r[0]);
    CHECK_ERR(GL_INVALID_OPERATION); // the default framebuffer
    p_glDeleteFramebuffers(1, &f);
    p_glDeleteRenderbuffers(2, r);
    p_glDeleteTextures(2, t);
    p_glGetRenderbufferParameteriv(GL_RENDERBUFFER, GL_RENDERBUFFER_WIDTH, &v);
    CHECK_ERR(GL_INVALID_OPERATION); // the bound one was deleted: nothing bound
    CHECK_ERR(GL_NO_ERROR);
}

static void testExtensions() {
    GLint n = geti(GL_NUM_EXTENSIONS);
    CHECK(n == 14); // Apple's 43 less the withheld ones (core/src/get.mm; + texture_swizzle, texture_rgb10_a2ui, draw_indirect)
    bool sawExplicit = false, sawTimer = false;
    for (GLint i = 0; i < n; i++) {
        const char *e = (const char *)p_glGetStringi(GL_EXTENSIONS, (GLuint)i);
        CHECK(e != nullptr);
        if (!e) continue;
        sawExplicit = sawExplicit || !strcmp(e, "GL_ARB_explicit_attrib_location");
        sawTimer = sawTimer || !strcmp(e, "GL_ARB_timer_query");
    }
    CHECK(sawExplicit && !sawTimer);
    CHECK(p_glGetStringi(GL_EXTENSIONS, (GLuint)n) == nullptr);
    CHECK_ERR(GL_INVALID_VALUE);
}

// size GL_BGRA, glVertexAttribLPointer and the L current values.
static void testVertexFormats() {
    GLuint vao, b;
    p_glGenVertexArrays(1, &vao);
    p_glBindVertexArray(vao);
    p_glGenBuffers(1, &b);
    p_glBindBuffer(GL_ARRAY_BUFFER, b);
    p_glBufferData(GL_ARRAY_BUFFER, 64, nullptr, GL_STATIC_DRAW);
    GLint v = 0;
    p_glVertexAttribPointer(1, GL_BGRA, GL_UNSIGNED_BYTE, GL_TRUE, 0, nullptr);
    CHECK_ERR(GL_NO_ERROR);
    p_glGetVertexAttribiv(1, GL_VERTEX_ATTRIB_ARRAY_SIZE, &v);
    CHECK(v == GL_BGRA);
    p_glGetVertexAttribiv(1, GL_VERTEX_ATTRIB_ARRAY_STRIDE, &v);
    CHECK(v == 4);
    p_glVertexAttribPointer(1, GL_BGRA, GL_UNSIGNED_INT_2_10_10_10_REV, GL_TRUE, 8, nullptr);
    CHECK_ERR(GL_NO_ERROR);
    p_glVertexAttribPointer(1, GL_BGRA, GL_UNSIGNED_BYTE, GL_FALSE, 0, nullptr);
    CHECK_ERR(GL_INVALID_VALUE);
    p_glVertexAttribPointer(1, GL_BGRA, GL_SHORT, GL_TRUE, 0, nullptr);
    CHECK_ERR(GL_INVALID_VALUE);
    p_glVertexAttribIPointer(1, GL_BGRA, GL_UNSIGNED_BYTE, 0, nullptr);
    CHECK_ERR(GL_INVALID_VALUE);
    p_glVertexAttribPointer(1, 3, GL_UNSIGNED_INT_10F_11F_11F_REV, GL_FALSE, 0, nullptr);
    CHECK_ERR(GL_INVALID_ENUM);
    p_glVertexAttribPointer(1, 2, GL_FIXED, GL_FALSE, 0, nullptr);
    CHECK_ERR(GL_NO_ERROR);
    p_glVertexAttribPointer(1, 3, GL_DOUBLE, GL_TRUE, 0, nullptr);
    CHECK_ERR(GL_NO_ERROR);
    p_glVertexAttribLPointer(2, 3, GL_DOUBLE, 0, nullptr);
    CHECK_ERR(GL_NO_ERROR);
    p_glGetVertexAttribiv(2, GL_VERTEX_ATTRIB_ARRAY_TYPE, &v);
    CHECK(v == GL_DOUBLE);
    p_glGetVertexAttribiv(2, GL_VERTEX_ATTRIB_ARRAY_INTEGER, &v);
    CHECK(v == 0);
    GLdouble d[4];
    p_glGetVertexAttribLdv(2, GL_VERTEX_ATTRIB_ARRAY_SIZE, d);
    CHECK(d[0] == 3);
    p_glVertexAttribLPointer(2, 4, GL_FLOAT, 0, nullptr);
    CHECK_ERR(GL_INVALID_ENUM);
    p_glVertexAttribLPointer(2, GL_BGRA, GL_DOUBLE, 0, nullptr);
    CHECK_ERR(GL_INVALID_VALUE);
    p_glVertexAttribL4d(3, 1.25, 2.5, -3.0, 4.0);
    p_glVertexAttribL1d(3, 0.1);
    p_glGetVertexAttribLdv(3, GL_CURRENT_VERTEX_ATTRIB, d);
    CHECK(d[0] == 0.1 && d[1] == 2.5 && d[2] == -3.0 && d[3] == 4.0);
    const GLdouble two[2] = {1e40, -7};
    p_glVertexAttribL2dv(3, two);
    p_glGetVertexAttribLdv(3, GL_CURRENT_VERTEX_ATTRIB, d);
    CHECK(d[0] == 1e40 && d[1] == -7 && d[2] == -3.0);
    p_glVertexAttrib4f(3, 1, 2, 3, 4);
    p_glGetVertexAttribLdv(3, GL_CURRENT_VERTEX_ATTRIB, d); // vsmetal: the float value (Apple: its bits read as doubles; undefined in GL)
    CHECK(d[0] == 1 && d[3] == 4);
    p_glVertexAttrib4f(3, 0, 0, 0, 1);
    p_glVertexAttribL1d(16, 1.0);
    CHECK_ERR(GL_INVALID_VALUE);
    p_glBindVertexArray(0);
    p_glDeleteVertexArrays(1, &vao);
    p_glDeleteBuffers(1, &b);
    CHECK_ERR(GL_NO_ERROR);
}

int main(int argc, char **argv) {
    if (argc < 2) { printf("usage: %s libvsmetal.dylib\n", argv[0]); return 2; }
    gLib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!gLib) { printf("dlopen failed: %s\n", dlerror()); return 2; }
    gProc = (void *(*)(const char *))dlsym(gLib, "vsm_get_proc_address");
    int (*offscreen)(int, int, int, int) = (int (*)(int, int, int, int))dlsym(gLib, "vsm_offscreen_attach");
    int (*set_identity)(const char *, const char *) = (int (*)(const char *, const char *))dlsym(gLib, "vsm_set_identity_string");
    void (*shutdown_)(void) = (void (*)(void))dlsym(gLib, "vsm_context_shutdown");
    if (!gProc || !offscreen || !set_identity || !shutdown_) { printf("missing vsm_* symbols\n"); return 2; }
    if (offscreen(64, 32, 24, 8) != 0) { printf("offscreen attach failed\n"); return 2; }
    LOAD(glGetError); LOAD(glEnable); LOAD(glDisable); LOAD(glIsEnabled); LOAD(glEnablei); LOAD(glDisablei); LOAD(glIsEnabledi);
    LOAD(glColorMaski); LOAD(glGetBooleani_v); LOAD(glGetIntegeri_v); LOAD(glGetFloati_v); LOAD(glGetInteger64v); LOAD(glGetIntegerv);
    LOAD(glGetFloatv); LOAD(glGetBooleanv); LOAD(glGetDoublev); LOAD(glBlendFunci); LOAD(glBlendEquationi); LOAD(glPolygonOffset);
    LOAD(glPointSize); LOAD(glPointParameterf); LOAD(glClampColor); LOAD(glSampleCoverage); LOAD(glSampleMaski); LOAD(glClearDepth);
    LOAD(glClearStencil); LOAD(glBlendColor); LOAD(glProvokingVertex); LOAD(glLogicOp); LOAD(glFrontFace); LOAD(glHint);
    LOAD(glPrimitiveRestartIndex); LOAD(glMinSampleShading); LOAD(glGetStringi); LOAD(glGetString); LOAD(glIsBuffer); LOAD(glIsTexture);
    LOAD(glIsProgram); LOAD(glIsShader); LOAD(glIsVertexArray); LOAD(glIsQuery); LOAD(glIsSampler); LOAD(glIsFramebuffer); LOAD(glIsSync);
    LOAD(glGenBuffers); LOAD(glBindBuffer); LOAD(glBufferData); LOAD(glDeleteBuffers); LOAD(glGenTextures); LOAD(glBindTexture);
    LOAD(glDeleteTextures); LOAD(glGenVertexArrays); LOAD(glBindVertexArray); LOAD(glDeleteVertexArrays); LOAD(glGenQueries);
    LOAD(glDeleteQueries); LOAD(glGenSamplers); LOAD(glDeleteSamplers); LOAD(glCreateProgram); LOAD(glDeleteProgram); LOAD(glCreateShader);
    LOAD(glDeleteShader); LOAD(glFenceSync); LOAD(glClientWaitSync); LOAD(glWaitSync); LOAD(glDeleteSync); LOAD(glGetSynciv);
    LOAD(glGetQueryiv); LOAD(glBindBufferRange); LOAD(glGetBufferParameteriv); LOAD(glVertexAttrib4f); LOAD(glVertexAttrib1f);
    LOAD(glVertexAttrib4Nub); LOAD(glVertexAttribI4i); LOAD(glVertexAttribI4ui); LOAD(glVertexAttribP4ui); LOAD(glVertexAttrib4s);
    LOAD(glGetVertexAttribfv); LOAD(glGetVertexAttribiv); LOAD(glGetVertexAttribIiv); LOAD(glVertexAttribPointer);
    LOAD(glVertexAttribIPointer); LOAD(glEnableVertexAttribArray); LOAD(glDisableVertexAttribArray); LOAD(glGetVertexAttribPointerv);
    LOAD(glSamplerParameteri); LOAD(glSamplerParameterf); LOAD(glSamplerParameterfv); LOAD(glGetSamplerParameteriv);
    LOAD(glGetSamplerParameterfv); LOAD(glTexParameteri); LOAD(glTexParameterIiv); LOAD(glGetTexParameterfv); LOAD(glGetTexParameteriv);
    LOAD(glGetTexParameterIiv); LOAD(glGetInternalformativ); LOAD(glGetShaderPrecisionFormat); LOAD(glReleaseShaderCompiler);
    LOAD(glFlush); LOAD(glFinish); LOAD(glPixelStoref); LOAD(glDepthRange); LOAD(glStencilFuncSeparate); LOAD(glStencilOpSeparate);
    LOAD(glVertexAttribLPointer); LOAD(glVertexAttribL1d); LOAD(glVertexAttribL4d); LOAD(glGetVertexAttribLdv); LOAD(glVertexAttribL2dv);
    LOAD(glStencilMaskSeparate); LOAD(glBlendFuncSeparatei); LOAD(glBlendEquationSeparatei); LOAD(glGetMultisamplefv);
    LOAD(glGenRenderbuffers); LOAD(glBindRenderbuffer); LOAD(glRenderbufferStorage); LOAD(glDeleteRenderbuffers); LOAD(glGenFramebuffers);
    LOAD(glBindFramebuffer); LOAD(glDeleteFramebuffers); LOAD(glFramebufferRenderbuffer); LOAD(glFramebufferTexture2D); LOAD(glFramebufferTexture);
    LOAD(glFramebufferTexture3D); LOAD(glGetFramebufferAttachmentParameteriv); LOAD(glTexImage2D); LOAD(glTexImage3D); LOAD(glCheckFramebufferStatus);
    LOAD(glGetRenderbufferParameteriv);
    p_glGetError();
    testState();
    testObjects();
    testSyncAndQueries();
    testFramebufferQueries();
    testExtensions();
    testVertexFormats();
    // A list from the seam is filtered the same way.
    set_identity("extensions", "GL_ARB_timer_query GL_X_mine GL_APPLE_row_bytes");
    CHECK(geti(GL_NUM_EXTENSIONS) == 1);
    CHECK(!strcmp((const char *)p_glGetStringi(GL_EXTENSIONS, 0), "GL_X_mine"));
    CHECK_ERR(GL_NO_ERROR);
    shutdown_();
    printf("test_core_any: %d checks, %d failures\n", checks, failures);
    return failures ? 1 : 0;
}
