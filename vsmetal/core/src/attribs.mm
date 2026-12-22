// The any-mod pass: current generic vertex attributes (glVertexAttrib*), glDisableVertexAttribArray and the
// glGetVertexAttrib* queries. Pure state; M6 binds a current value at draw time for every location the program reads
// and the vertex array does not enable (m6_draws/draws.mm, bindVertexBuffers).
//
// Conversions are Apple's: the normalised forms use GL 4.2's signed rule
// max(c / (2^(b-1) - 1), -1) (4Nbv(-128) and 4Nbv(-127) both read -1) and c / (2^b - 1) for unsigned data; the
// packed forms likewise. Values are stored as four 32-bit words with the type they were given as: glGetVertexAttribfv
// returns the words as floats (Apple returns an integer value's bits that way), glGetVertexAttribiv converts that
// float to an integer by truncation, glGetVertexAttribIiv/Iuiv return the words.
#include <cmath>
#include <cstring>
#include <limits>
#include <type_traits>

#include "vsm/context.h"
#include "vsm/keys.h"
#include "vsm_entrypoints.h"

namespace vsm {

static inline uint32_t fbits(float f) { uint32_t u; memcpy(&u, &f, 4); return u; }
static inline float bitsf(uint32_t u) { float f; memcpy(&f, &u, 4); return f; }

static bool validIndex(GLuint index, const char *fn) {
    if (index < (GLuint)kMaxVertexAttribs) return true;
    VSM_GL_ERROR(GL_INVALID_VALUE, fn);
    return false;
}

static void store(GLuint index, const uint32_t w[4], GLenum type) {
    ContextState::CurrentAttrib &a = g.currentAttrib[index];
    for (int i = 0; i < 4; i++) {
        float f;
        memcpy(&f, &w[i], 4);
        a.dbl[i] = type == GL_FLOAT ? (double)f : type == GL_INT ? (double)(int32_t)w[i] : (double)w[i];
    }
    if (memcmp(a.bits, w, 16) == 0 && a.type == type) return;
    memcpy(a.bits, w, 16);
    a.type = type;
    // Default = (0, 0, 0, 1) as floats: M5's constant buffer already holds it.
    const bool isDefault = type == GL_FLOAT && w[0] == 0 && w[1] == 0 && w[2] == 0 && w[3] == 0x3F800000u;
    if (isDefault) g.currentAttribSet &= ~(1u << index);
    else g.currentAttribSet |= 1u << index;
    g.dirty |= DIRTY_VAO;
}

// n components given (the rest default to 0, 0, 1), as floats.
static void setFloat(GLuint index, int n, const float *v, const char *fn) {
    if (!validIndex(index, fn)) return;
    float f[4] = {0, 0, 0, 1};
    for (int i = 0; i < n; i++) f[i] = v[i];
    const uint32_t w[4] = {fbits(f[0]), fbits(f[1]), fbits(f[2]), fbits(f[3])};
    store(index, w, GL_FLOAT);
}

template <class T> static void setConv(GLuint index, int n, const T *v, const char *fn) {
    float f[4];
    for (int i = 0; i < n; i++) f[i] = (float)v[i];
    setFloat(index, n, f, fn);
}

// Normalised: signed max(c / (2^(b-1) - 1), -1), unsigned c / (2^b - 1).
template <class T> static void setNorm(GLuint index, const T *v, const char *fn) {
    float f[4];
    for (int i = 0; i < 4; i++) {
        if (std::is_signed<T>::value) {
            const double m = (double)std::numeric_limits<T>::max();
            const double x = (double)v[i] / m;
            f[i] = (float)(x < -1 ? -1 : x);
        } else {
            f[i] = (float)((double)v[i] / (double)std::numeric_limits<T>::max());
        }
    }
    setFloat(index, 4, f, fn);
}

template <class T> static void setInt(GLuint index, int n, const T *v, GLenum type, const char *fn) {
    if (!validIndex(index, fn)) return;
    uint32_t w[4] = {0, 0, 0, 1};
    for (int i = 0; i < n; i++) w[i] = (uint32_t)(int64_t)v[i];
    store(index, w, type);
}

// glVertexAttribP*: GL_INT_2_10_10_10_REV / GL_UNSIGNED_INT_2_10_10_10_REV, `n` components.
static void setPacked(GLuint index, int n, GLenum type, bool normalized, GLuint value, const char *fn) {
    if (type != GL_INT_2_10_10_10_REV && type != GL_UNSIGNED_INT_2_10_10_10_REV) return VSM_GL_ERROR(GL_INVALID_ENUM, "glVertexAttribP*: type must be a 2_10_10_10_REV type");
    if (!validIndex(index, fn)) return;
    const int bits[4] = {10, 10, 10, 2};
    float f[4];
    int shift = 0;
    for (int i = 0; i < 4; i++) {
        uint32_t c = (value >> shift) & ((1u << bits[i]) - 1);
        shift += bits[i];
        if (type == GL_INT_2_10_10_10_REV) {
            int32_t sc = (int32_t)(c << (32 - bits[i])) >> (32 - bits[i]); // sign-extend
            if (normalized) { const float m = (float)((1 << (bits[i] - 1)) - 1); f[i] = std::fmax((float)sc / m, -1.0f); }
            else f[i] = (float)sc;
        } else {
            f[i] = normalized ? (float)c / (float)((1u << bits[i]) - 1) : (float)c;
        }
    }
    setFloat(index, n, f, fn);
}

namespace gl {

void DisableVertexAttribArray(GLuint index) {
    if (!validIndex(index, "glDisableVertexAttribArray: index out of range")) return;
    VertexArray *v = g.vertexArrayPtr;
    if (!v->attribs[index].enabled) return;
    v->attribs[index].enabled = false;
    v->enabledMask &= ~(1u << index);
    v->layoutVersion++;
    g.dirty |= DIRTY_VAO;
}

#define VSM_ATTR_F(N, SUFFIX, T)                                                                                    \
    void VertexAttrib##N##SUFFIX##v(GLuint index, const T *v) { setConv<T>(index, N, v, "glVertexAttrib" #N #SUFFIX "v: index out of range"); }
VSM_ATTR_F(1, f, GLfloat) VSM_ATTR_F(2, f, GLfloat) VSM_ATTR_F(3, f, GLfloat) VSM_ATTR_F(4, f, GLfloat)
VSM_ATTR_F(1, s, GLshort) VSM_ATTR_F(2, s, GLshort) VSM_ATTR_F(3, s, GLshort) VSM_ATTR_F(4, s, GLshort)
VSM_ATTR_F(1, d, GLdouble) VSM_ATTR_F(2, d, GLdouble) VSM_ATTR_F(3, d, GLdouble) VSM_ATTR_F(4, d, GLdouble)
VSM_ATTR_F(4, b, GLbyte) VSM_ATTR_F(4, i, GLint) VSM_ATTR_F(4, ub, GLubyte) VSM_ATTR_F(4, ui, GLuint) VSM_ATTR_F(4, us, GLushort)
#undef VSM_ATTR_F

void VertexAttrib1f(GLuint index, GLfloat x) { VertexAttrib1fv(index, &x); }
void VertexAttrib2f(GLuint index, GLfloat x, GLfloat y) { const GLfloat v[2] = {x, y}; VertexAttrib2fv(index, v); }
void VertexAttrib3f(GLuint index, GLfloat x, GLfloat y, GLfloat z) { const GLfloat v[3] = {x, y, z}; VertexAttrib3fv(index, v); }
void VertexAttrib4f(GLuint index, GLfloat x, GLfloat y, GLfloat z, GLfloat w) { const GLfloat v[4] = {x, y, z, w}; VertexAttrib4fv(index, v); }
void VertexAttrib1s(GLuint index, GLshort x) { VertexAttrib1sv(index, &x); }
void VertexAttrib2s(GLuint index, GLshort x, GLshort y) { const GLshort v[2] = {x, y}; VertexAttrib2sv(index, v); }
void VertexAttrib3s(GLuint index, GLshort x, GLshort y, GLshort z) { const GLshort v[3] = {x, y, z}; VertexAttrib3sv(index, v); }
void VertexAttrib4s(GLuint index, GLshort x, GLshort y, GLshort z, GLshort w) { const GLshort v[4] = {x, y, z, w}; VertexAttrib4sv(index, v); }
void VertexAttrib1d(GLuint index, GLdouble x) { VertexAttrib1dv(index, &x); }
void VertexAttrib2d(GLuint index, GLdouble x, GLdouble y) { const GLdouble v[2] = {x, y}; VertexAttrib2dv(index, v); }
void VertexAttrib3d(GLuint index, GLdouble x, GLdouble y, GLdouble z) { const GLdouble v[3] = {x, y, z}; VertexAttrib3dv(index, v); }
void VertexAttrib4d(GLuint index, GLdouble x, GLdouble y, GLdouble z, GLdouble w) { const GLdouble v[4] = {x, y, z, w}; VertexAttrib4dv(index, v); }

void VertexAttrib4Nbv(GLuint index, const GLbyte *v) { setNorm<GLbyte>(index, v, "glVertexAttrib4Nbv: index out of range"); }
void VertexAttrib4Nsv(GLuint index, const GLshort *v) { setNorm<GLshort>(index, v, "glVertexAttrib4Nsv: index out of range"); }
void VertexAttrib4Niv(GLuint index, const GLint *v) { setNorm<GLint>(index, v, "glVertexAttrib4Niv: index out of range"); }
void VertexAttrib4Nubv(GLuint index, const GLubyte *v) { setNorm<GLubyte>(index, v, "glVertexAttrib4Nubv: index out of range"); }
void VertexAttrib4Nusv(GLuint index, const GLushort *v) { setNorm<GLushort>(index, v, "glVertexAttrib4Nusv: index out of range"); }
void VertexAttrib4Nuiv(GLuint index, const GLuint *v) { setNorm<GLuint>(index, v, "glVertexAttrib4Nuiv: index out of range"); }
void VertexAttrib4Nub(GLuint index, GLubyte x, GLubyte y, GLubyte z, GLubyte w) { const GLubyte v[4] = {x, y, z, w}; VertexAttrib4Nubv(index, v); }

#define VSM_ATTR_I(N, SUFFIX, T, TYPE)                                                                              \
    void VertexAttribI##N##SUFFIX##v(GLuint index, const T *v) { setInt<T>(index, N, v, TYPE, "glVertexAttribI" #N #SUFFIX "v: index out of range"); }
VSM_ATTR_I(1, i, GLint, GL_INT) VSM_ATTR_I(2, i, GLint, GL_INT) VSM_ATTR_I(3, i, GLint, GL_INT) VSM_ATTR_I(4, i, GLint, GL_INT)
VSM_ATTR_I(1, ui, GLuint, GL_UNSIGNED_INT) VSM_ATTR_I(2, ui, GLuint, GL_UNSIGNED_INT) VSM_ATTR_I(3, ui, GLuint, GL_UNSIGNED_INT) VSM_ATTR_I(4, ui, GLuint, GL_UNSIGNED_INT)
VSM_ATTR_I(4, b, GLbyte, GL_INT) VSM_ATTR_I(4, s, GLshort, GL_INT) VSM_ATTR_I(4, ub, GLubyte, GL_UNSIGNED_INT) VSM_ATTR_I(4, us, GLushort, GL_UNSIGNED_INT)
#undef VSM_ATTR_I

void VertexAttribI1i(GLuint index, GLint x) { VertexAttribI1iv(index, &x); }
void VertexAttribI2i(GLuint index, GLint x, GLint y) { const GLint v[2] = {x, y}; VertexAttribI2iv(index, v); }
void VertexAttribI3i(GLuint index, GLint x, GLint y, GLint z) { const GLint v[3] = {x, y, z}; VertexAttribI3iv(index, v); }
void VertexAttribI4i(GLuint index, GLint x, GLint y, GLint z, GLint w) { const GLint v[4] = {x, y, z, w}; VertexAttribI4iv(index, v); }
void VertexAttribI1ui(GLuint index, GLuint x) { VertexAttribI1uiv(index, &x); }
void VertexAttribI2ui(GLuint index, GLuint x, GLuint y) { const GLuint v[2] = {x, y}; VertexAttribI2uiv(index, v); }
void VertexAttribI3ui(GLuint index, GLuint x, GLuint y, GLuint z) { const GLuint v[3] = {x, y, z}; VertexAttribI3uiv(index, v); }
void VertexAttribI4ui(GLuint index, GLuint x, GLuint y, GLuint z, GLuint w) { const GLuint v[4] = {x, y, z, w}; VertexAttribI4uiv(index, v); }

void VertexAttribP1ui(GLuint index, GLenum type, GLboolean normalized, GLuint value) { setPacked(index, 1, type, normalized, value, "glVertexAttribP1ui: index out of range"); }
void VertexAttribP2ui(GLuint index, GLenum type, GLboolean normalized, GLuint value) { setPacked(index, 2, type, normalized, value, "glVertexAttribP2ui: index out of range"); }
void VertexAttribP3ui(GLuint index, GLenum type, GLboolean normalized, GLuint value) { setPacked(index, 3, type, normalized, value, "glVertexAttribP3ui: index out of range"); }
void VertexAttribP4ui(GLuint index, GLenum type, GLboolean normalized, GLuint value) { setPacked(index, 4, type, normalized, value, "glVertexAttribP4ui: index out of range"); }
void VertexAttribP1uiv(GLuint index, GLenum type, GLboolean normalized, const GLuint *value) { VertexAttribP1ui(index, type, normalized, *value); }
void VertexAttribP2uiv(GLuint index, GLenum type, GLboolean normalized, const GLuint *value) { VertexAttribP2ui(index, type, normalized, *value); }
void VertexAttribP3uiv(GLuint index, GLenum type, GLboolean normalized, const GLuint *value) { VertexAttribP3ui(index, type, normalized, *value); }
void VertexAttribP4uiv(GLuint index, GLenum type, GLboolean normalized, const GLuint *value) { VertexAttribP4ui(index, type, normalized, *value); }

// glVertexAttribL*: components not given keep their value (Apple, probe vfmt.out: L1d(0.1) after
// L4d(1.25, 2.5, -3, 4) reads 0.1, 2.5, -3, 4); the shader reads the doubles as floats (out of range -> +-FLT_MAX).
static void setLong(GLuint index, int n, const GLdouble *v) {
    if (!validIndex(index, "glVertexAttribL*: index out of range")) return;
    ContextState::CurrentAttrib &a = g.currentAttrib[index];
    double d[4];
    memcpy(d, a.dbl, sizeof d);
    for (int i = 0; i < n; i++) d[i] = v[i];
    const uint32_t w[4] = {fbits(vertexDoubleToFloat(d[0])), fbits(vertexDoubleToFloat(d[1])), fbits(vertexDoubleToFloat(d[2])), fbits(vertexDoubleToFloat(d[3]))};
    store(index, w, GL_FLOAT);
    memcpy(a.dbl, d, sizeof d);
}
void VertexAttribL1d(GLuint index, GLdouble x) { setLong(index, 1, &x); }
void VertexAttribL2d(GLuint index, GLdouble x, GLdouble y) { const GLdouble v[2] = {x, y}; setLong(index, 2, v); }
void VertexAttribL3d(GLuint index, GLdouble x, GLdouble y, GLdouble z) { const GLdouble v[3] = {x, y, z}; setLong(index, 3, v); }
void VertexAttribL4d(GLuint index, GLdouble x, GLdouble y, GLdouble z, GLdouble w) { const GLdouble v[4] = {x, y, z, w}; setLong(index, 4, v); }
void VertexAttribL1dv(GLuint index, const GLdouble *v) { setLong(index, 1, v); }
void VertexAttribL2dv(GLuint index, const GLdouble *v) { setLong(index, 2, v); }
void VertexAttribL3dv(GLuint index, const GLdouble *v) { setLong(index, 3, v); }
void VertexAttribL4dv(GLuint index, const GLdouble *v) { setLong(index, 4, v); }

// ---- queries ----------------------------------------------------------------------------------------------------------

// The array state of `index` in the bound VAO as a GL value, or false with the error set. Apple: these pnames are
// GL_INVALID_OPERATION with vertex array object 0 bound (core profile).
static bool arrayParam(GLuint index, GLenum pname, double *out) {
    if (g.vertexArray == 0) { VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetVertexAttrib*: no vertex array object is bound"); return false; }
    const VertexAttrib &a = g.vertexArrayPtr->attribs[index];
    switch (pname) {
    case GL_VERTEX_ATTRIB_ARRAY_ENABLED: *out = a.enabled; return true;
    case GL_VERTEX_ATTRIB_ARRAY_SIZE: *out = a.bgra ? GL_BGRA : a.size; return true;
    case GL_VERTEX_ATTRIB_ARRAY_STRIDE: *out = (a.bgra && !a.stride) ? 4 : a.stride; return true; // Apple: BGRA reads 4
    case GL_VERTEX_ATTRIB_ARRAY_TYPE: *out = a.type; return true;
    case GL_VERTEX_ATTRIB_ARRAY_NORMALIZED: *out = a.normalized; return true;
    case GL_VERTEX_ATTRIB_ARRAY_INTEGER: *out = a.integer; return true;
    case GL_VERTEX_ATTRIB_ARRAY_DIVISOR: *out = a.divisor; return true;
    case GL_VERTEX_ATTRIB_ARRAY_BUFFER_BINDING: *out = a.buffer ? a.buffer->name : 0; return true;
    default: VSM_GL_ERROR(GL_INVALID_ENUM, "glGetVertexAttrib*: unknown pname"); return false;
    }
}

void GetVertexAttribfv(GLuint index, GLenum pname, GLfloat *params) {
    if (!validIndex(index, "glGetVertexAttribfv: index out of range")) return;
    if (pname == GL_CURRENT_VERTEX_ATTRIB) {
        for (int i = 0; i < 4; i++) params[i] = bitsf(g.currentAttrib[index].bits[i]);
        return;
    }
    double v;
    if (arrayParam(index, pname, &v)) *params = (GLfloat)v;
}

void GetVertexAttribdv(GLuint index, GLenum pname, GLdouble *params) {
    if (!validIndex(index, "glGetVertexAttribdv: index out of range")) return;
    if (pname == GL_CURRENT_VERTEX_ATTRIB) {
        for (int i = 0; i < 4; i++) params[i] = bitsf(g.currentAttrib[index].bits[i]);
        return;
    }
    double v;
    if (arrayParam(index, pname, &v)) *params = v;
}

void GetVertexAttribLdv(GLuint index, GLenum pname, GLdouble *params) {
    if (!validIndex(index, "glGetVertexAttribLdv: index out of range")) return;
    if (pname == GL_CURRENT_VERTEX_ATTRIB) {
        for (int i = 0; i < 4; i++) params[i] = g.currentAttrib[index].dbl[i];
        return;
    }
    double v;
    if (arrayParam(index, pname, &v)) *params = v;
}

void GetVertexAttribiv(GLuint index, GLenum pname, GLint *params) {
    if (!validIndex(index, "glGetVertexAttribiv: index out of range")) return;
    if (pname == GL_CURRENT_VERTEX_ATTRIB) {
        // Apple: the float view truncated (4f(1.5, 2.5, 3.5, 4.5) -> 1 2 3 4; an integer value's bits -> 0).
        for (int i = 0; i < 4; i++) {
            const float f = bitsf(g.currentAttrib[index].bits[i]);
            params[i] = std::isfinite(f) && std::fabs(f) < 2147483648.0f ? (GLint)f : 0;
        }
        return;
    }
    double v;
    if (arrayParam(index, pname, &v)) *params = (GLint)v;
}

void GetVertexAttribIiv(GLuint index, GLenum pname, GLint *params) {
    if (!validIndex(index, "glGetVertexAttribIiv: index out of range")) return;
    if (pname == GL_CURRENT_VERTEX_ATTRIB) {
        for (int i = 0; i < 4; i++) params[i] = (GLint)g.currentAttrib[index].bits[i];
        return;
    }
    double v;
    if (arrayParam(index, pname, &v)) *params = (GLint)v;
}

void GetVertexAttribIuiv(GLuint index, GLenum pname, GLuint *params) {
    if (!validIndex(index, "glGetVertexAttribIuiv: index out of range")) return;
    if (pname == GL_CURRENT_VERTEX_ATTRIB) {
        for (int i = 0; i < 4; i++) params[i] = g.currentAttrib[index].bits[i];
        return;
    }
    double v;
    if (arrayParam(index, pname, &v)) *params = (GLuint)v;
}

void GetVertexAttribPointerv(GLuint index, GLenum pname, GLvoid **pointer) {
    if (!validIndex(index, "glGetVertexAttribPointerv: index out of range")) return;
    if (pname != GL_VERTEX_ATTRIB_ARRAY_POINTER) return VSM_GL_ERROR(GL_INVALID_ENUM, "glGetVertexAttribPointerv: pname must be GL_VERTEX_ATTRIB_ARRAY_POINTER");
    *pointer = (GLvoid *)g.vertexArrayPtr->attribs[index].offset;
}

} // namespace gl
} // namespace vsm
