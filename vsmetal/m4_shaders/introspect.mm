// M4, any-mod pass: the uniform setters the game does not use, glProgramUniform*,
// glGetUniform*, program introspection (glGetActive*, glGetUniformIndices, glGetAttribLocation, ...), validation,
// fragment-output bindings and program binaries. Everything goes through the translator's reflection and its generic
// uniform writer (vsm_uniform_write), which already checks every type rule GL has; the game's hot setters keep their
// fast paths in uniforms.mm.
//
// Error choices follow Apple's GL on this Mac where the specification leaves room.
#include <cmath>
#include <cstring>

#include "m4_shaders/m4_internal.h"
#include "vsm_entrypoints.h"

namespace vsm {
namespace m4i {
namespace {

// GL's object rules: a name that is neither kind is GL_INVALID_VALUE, the other kind GL_INVALID_OPERATION.
Program *programArgAny(GLuint name, const char *what) {
    if (Program *p = g.programs.get(name)) return p;
    VSM_GL_ERROR(name && g.shaders.get(name) ? GL_INVALID_OPERATION : GL_INVALID_VALUE, what);
    return nullptr;
}
Shader *shaderArgAny(GLuint name, const char *what) {
    if (Shader *s = g.shaders.get(name)) return s;
    VSM_GL_ERROR(name && g.programs.get(name) ? GL_INVALID_OPERATION : GL_INVALID_VALUE, what);
    return nullptr;
}

// The reflection of the last successful link (null if the last link failed or there was none).
const vsm_reflection *lastReflection(Program *p) {
    ProgramPriv *pp = ensureProgramPriv(p);
    return pp->last ? pp->last->r : nullptr;
}

// Copies `s` into a GL name buffer (bufSize includes the terminator; *length excludes it).
void copyName(const char *s, GLsizei bufSize, GLsizei *length, GLchar *out) {
    GLsizei n = 0;
    if (bufSize > 0 && out) {
        const size_t len = strlen(s);
        n = (GLsizei)len < bufSize - 1 ? (GLsizei)len : bufSize - 1;
        memcpy(out, s, (size_t)n);
        out[n] = 0;
    }
    if (length) *length = n;
}

// ---- writing --------------------------------------------------------------------------------------------------------

// The executable glUniform* / glProgramUniform* write to.
Exec *execOf(Program *p, const char *what) {
    ProgramPriv *pp = p ? programPriv(p) : nullptr;
    Exec *e = pp ? pp->exec.get() : nullptr;
    if (!e) VSM_GL_ERROR(GL_INVALID_OPERATION, what); // never linked successfully
    return e;
}

void setUnitsAny(Exec *e, const Loc &l, GLsizei count, const GLint *v) {
    if (count < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glUniform1iv: count < 0");
    if (count > 1 && l.stride == 0 && l.remaining == 1) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glUniform1iv: count > 1 for a sampler that is not an array");
    if (count > (GLsizei)l.remaining) count = l.remaining;
    for (GLsizei i = 0; i < count; i++)
        if (v[i] < 0 || v[i] >= kMaxTextureUnits) return VSM_GL_ERROR(GL_INVALID_VALUE, "glUniform1i: sampler value is not a texture unit");
    bool changed = false;
    for (GLsizei i = 0; i < count; i++) {
        const int unit = (int)l.unit + (int)i;
        if (unit < 0 || (size_t)unit >= e->units.size()) continue; // a sampler without a Metal slot: nothing to bind
        if (e->units[(size_t)unit] != v[i]) { e->units[(size_t)unit] = v[i]; changed = true; }
    }
    if (changed) g.dirty |= DIRTY_TEXTURES;
}

// One glUniform* or glProgramUniform* call. `components` as vsm_uniform_write (1..4, or columns * 10 + rows).
void writeUniform(Exec *e, GLint location, GLsizei count, int components, int base, bool transpose, const void *data) {
    if (location == -1) return; // GL: silently ignored
    if (location < -1 || (size_t)location >= e->locs.size()) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glUniform*: location is not a uniform of the program");
    if (count < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glUniform*v: count < 0");
    // NULL data with count > 0: undefined in GL (Apple's GL memmoves from it). Ignored, as below.
    if (!data && count > 0) return;
    const Loc &l = e->locs[(size_t)location];
    if (l.kind == K_SAMPLER) {
        if (components != 1 || base != VSM_BASE_INT) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glUniform*: a sampler takes glUniform1i(v) only");
        return setUnitsAny(e, l, count, static_cast<const GLint *>(data));
    }
    if (!data && count > 0) return;
    uint8_t *b0 = e->block[0].empty() ? nullptr : e->block[0].data();
    uint8_t *b1 = e->block[1].empty() ? nullptr : e->block[1].data();
    const int err = vsm_uniform_write(e->prog->p, location, count, components, base, transpose ? 1 : 0, data, b0, b1);
    if (err) return VSM_GL_ERROR((GLenum)err, "glUniform*: the call does not match the uniform's type or size");
    if (l.off[0] >= 0) e->changed[0] = true;
    if (l.off[1] >= 0) e->changed[1] = true;
}

// glUniform* on the current program.
void currentUniform(GLint location, GLsizei count, int components, int base, bool transpose, const void *data) {
    if (!g.programPtr) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glUniform*: no current program");
    if (Exec *e = execOf(g.programPtr, "glUniform*: the current program has no executable")) writeUniform(e, location, count, components, base, transpose, data);
}

// glProgramUniform* on any program (GL 4.1 / ARB_separate_shader_objects).
void programUniform(GLuint program, GLint location, GLsizei count, int components, int base, bool transpose, const void *data) {
    Program *p = programArgAny(program, "glProgramUniform*: not a program object");
    if (!p) return;
    if (!p->linked && location != -1) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glProgramUniform*: program is not linked");
    if (Exec *e = execOf(p, "glProgramUniform*: program has no executable")) writeUniform(e, location, count, components, base, transpose, data);
}

// ---- reading --------------------------------------------------------------------------------------------------------

enum Out { OUT_F, OUT_I, OUT_U };

void readUniform(GLuint program, GLint location, Out kind, void *out, const char *fn) {
    Program *p = programArgAny(program, fn);
    if (!p) return;
    ProgramPriv *pp = ensureProgramPriv(p);
    Exec *e = pp->last ? pp->exec.get() : nullptr;
    if (!p->linked || !e) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetUniform*: program is not linked");
    const vsm_reflection *r = e->r;
    // Apple: -1 and any other location that is not a uniform are GL_INVALID_OPERATION.
    if (location < 0 || location >= r->location_count || r->locations[location].uniform_index < 0)
        return VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetUniform*: location is not a uniform of the program");
    const vsm_location &vl = r->locations[location];
    const vsm_uniform &u = r->uniforms[vl.uniform_index];
    auto put = [&](int i, double asDouble, uint32_t bitsIfInt, bool isInt) {
        if (kind == OUT_F) static_cast<GLfloat *>(out)[i] = (GLfloat)asDouble;
        else if (isInt) static_cast<uint32_t *>(out)[i] = bitsIfInt; // int <-> uint: the bits (Apple: 4e9u reads -294967296)
        else if (kind == OUT_I) static_cast<GLint *>(out)[i] = (GLint)llround(asDouble);
        else static_cast<GLuint *>(out)[i] = (GLuint)llround(asDouble);
    };
    if (u.sampler_index >= 0) {
        const Loc &l = e->locs[(size_t)location];
        const GLint unit = l.unit >= 0 && (size_t)l.unit < e->units.size() ? e->units[(size_t)l.unit] : 0;
        put(0, (double)unit, (uint32_t)unit, true);
        return;
    }
    const int s = vl.offset[0] >= 0 ? 0 : 1;
    const int32_t off = vl.offset[s];
    const uint8_t *base = off >= 0 && !e->block[s].empty() ? e->block[s].data() + off : nullptr;
    const int cols = u.columns ? u.columns : 1, rows = u.rows ? u.rows : 1;
    int i = 0;
    for (int c = 0; c < cols; c++)
        for (int rr = 0; rr < rows; rr++, i++) {
            uint32_t w = 0;
            if (base) memcpy(&w, base + c * u.matrix_stride + rr * 4, 4); // an element no stage reads keeps zeros
            switch (u.base_type) {
            case VSM_BASE_FLOAT: { float f; memcpy(&f, &w, 4); put(i, f, 0, false); break; }
            case VSM_BASE_INT: put(i, (double)(int32_t)w, w, true); break;
            case VSM_BASE_UINT: put(i, (double)w, w, true); break;
            default: put(i, w ? 1.0 : 0.0, w ? 1u : 0u, true); break; // bool: 0 or 1 in every representation
            }
        }
}

// The active uniforms of `p` (the last link's), for the introspection calls. Null if not linked.
const vsm_reflection *activeReflection(Program *p) { return p->linked ? lastReflection(p) : nullptr; }

// "arr" names "arr[0]" (GL: the array may be named without the subscript).
bool nameMatches(const char *query, const char *uniformName) {
    if (!strcmp(query, uniformName)) return true;
    const size_t q = strlen(query), n = strlen(uniformName);
    return n == q + 3 && !strncmp(query, uniformName, q) && !strcmp(uniformName + q, "[0]");
}

} // namespace
} // namespace m4i

using namespace m4i;

namespace gl {

// ---- glUniform* (the forms the game does not call) ------------------------------------------------------------------
void Uniform1iv(GLint location, GLsizei count, const GLint *value) { currentUniform(location, count, 1, VSM_BASE_INT, false, value); }
void Uniform2i(GLint location, GLint v0, GLint v1) { const GLint v[2] = {v0, v1}; currentUniform(location, 1, 2, VSM_BASE_INT, false, v); }
void Uniform2iv(GLint location, GLsizei count, const GLint *value) { currentUniform(location, count, 2, VSM_BASE_INT, false, value); }
void Uniform3iv(GLint location, GLsizei count, const GLint *value) { currentUniform(location, count, 3, VSM_BASE_INT, false, value); }
void Uniform4i(GLint location, GLint v0, GLint v1, GLint v2, GLint v3) { const GLint v[4] = {v0, v1, v2, v3}; currentUniform(location, 1, 4, VSM_BASE_INT, false, v); }
void Uniform4iv(GLint location, GLsizei count, const GLint *value) { currentUniform(location, count, 4, VSM_BASE_INT, false, value); }
void Uniform1ui(GLint location, GLuint v0) { currentUniform(location, 1, 1, VSM_BASE_UINT, false, &v0); }
void Uniform2ui(GLint location, GLuint v0, GLuint v1) { const GLuint v[2] = {v0, v1}; currentUniform(location, 1, 2, VSM_BASE_UINT, false, v); }
void Uniform3ui(GLint location, GLuint v0, GLuint v1, GLuint v2) { const GLuint v[3] = {v0, v1, v2}; currentUniform(location, 1, 3, VSM_BASE_UINT, false, v); }
void Uniform4ui(GLint location, GLuint v0, GLuint v1, GLuint v2, GLuint v3) { const GLuint v[4] = {v0, v1, v2, v3}; currentUniform(location, 1, 4, VSM_BASE_UINT, false, v); }
void Uniform1uiv(GLint location, GLsizei count, const GLuint *value) { currentUniform(location, count, 1, VSM_BASE_UINT, false, value); }
void Uniform2uiv(GLint location, GLsizei count, const GLuint *value) { currentUniform(location, count, 2, VSM_BASE_UINT, false, value); }
void Uniform3uiv(GLint location, GLsizei count, const GLuint *value) { currentUniform(location, count, 3, VSM_BASE_UINT, false, value); }
void Uniform4uiv(GLint location, GLsizei count, const GLuint *value) { currentUniform(location, count, 4, VSM_BASE_UINT, false, value); }

#define VSM_MATRIX(NAME, CR)                                                                                        \
    void UniformMatrix##NAME##fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) {          \
        currentUniform(location, count, CR, VSM_BASE_FLOAT, transpose != 0, value);                                  \
    }                                                                                                                \
    void ProgramUniformMatrix##NAME##fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { \
        programUniform(program, location, count, CR, VSM_BASE_FLOAT, transpose != 0, value);                         \
    }
// columns * 10 + rows (GL's matCxR has C columns and R rows)
VSM_MATRIX(2, 22) VSM_MATRIX(3, 33) VSM_MATRIX(2x3, 23) VSM_MATRIX(3x2, 32) VSM_MATRIX(2x4, 24) VSM_MATRIX(4x2, 42) VSM_MATRIX(3x4, 34)
#undef VSM_MATRIX
void ProgramUniformMatrix4fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) {
    programUniform(program, location, count, 44, VSM_BASE_FLOAT, transpose != 0, value);
}
void ProgramUniformMatrix4x3fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) {
    programUniform(program, location, count, 43, VSM_BASE_FLOAT, transpose != 0, value);
}

// ---- glProgramUniform* ------------------------------------------------------------------------------------------------
#define VSM_PU(N, SUF, T, BASE)                                                                                     \
    void ProgramUniform##N##SUF##v(GLuint program, GLint location, GLsizei count, const T *value) {                  \
        programUniform(program, location, count, N, BASE, false, value);                                             \
    }
VSM_PU(1, f, GLfloat, VSM_BASE_FLOAT) VSM_PU(2, f, GLfloat, VSM_BASE_FLOAT) VSM_PU(3, f, GLfloat, VSM_BASE_FLOAT) VSM_PU(4, f, GLfloat, VSM_BASE_FLOAT)
VSM_PU(1, i, GLint, VSM_BASE_INT) VSM_PU(2, i, GLint, VSM_BASE_INT) VSM_PU(3, i, GLint, VSM_BASE_INT) VSM_PU(4, i, GLint, VSM_BASE_INT)
VSM_PU(1, ui, GLuint, VSM_BASE_UINT) VSM_PU(2, ui, GLuint, VSM_BASE_UINT) VSM_PU(3, ui, GLuint, VSM_BASE_UINT) VSM_PU(4, ui, GLuint, VSM_BASE_UINT)
#undef VSM_PU
void ProgramUniform1f(GLuint p, GLint l, GLfloat a) { ProgramUniform1fv(p, l, 1, &a); }
void ProgramUniform2f(GLuint p, GLint l, GLfloat a, GLfloat b) { const GLfloat v[2] = {a, b}; ProgramUniform2fv(p, l, 1, v); }
void ProgramUniform3f(GLuint p, GLint l, GLfloat a, GLfloat b, GLfloat c) { const GLfloat v[3] = {a, b, c}; ProgramUniform3fv(p, l, 1, v); }
void ProgramUniform4f(GLuint p, GLint l, GLfloat a, GLfloat b, GLfloat c, GLfloat d) { const GLfloat v[4] = {a, b, c, d}; ProgramUniform4fv(p, l, 1, v); }
void ProgramUniform1i(GLuint p, GLint l, GLint a) { ProgramUniform1iv(p, l, 1, &a); }
void ProgramUniform2i(GLuint p, GLint l, GLint a, GLint b) { const GLint v[2] = {a, b}; ProgramUniform2iv(p, l, 1, v); }
void ProgramUniform3i(GLuint p, GLint l, GLint a, GLint b, GLint c) { const GLint v[3] = {a, b, c}; ProgramUniform3iv(p, l, 1, v); }
void ProgramUniform4i(GLuint p, GLint l, GLint a, GLint b, GLint c, GLint d) { const GLint v[4] = {a, b, c, d}; ProgramUniform4iv(p, l, 1, v); }
void ProgramUniform1ui(GLuint p, GLint l, GLuint a) { ProgramUniform1uiv(p, l, 1, &a); }
void ProgramUniform2ui(GLuint p, GLint l, GLuint a, GLuint b) { const GLuint v[2] = {a, b}; ProgramUniform2uiv(p, l, 1, v); }
void ProgramUniform3ui(GLuint p, GLint l, GLuint a, GLuint b, GLuint c) { const GLuint v[3] = {a, b, c}; ProgramUniform3uiv(p, l, 1, v); }
void ProgramUniform4ui(GLuint p, GLint l, GLuint a, GLuint b, GLuint c, GLuint d) { const GLuint v[4] = {a, b, c, d}; ProgramUniform4uiv(p, l, 1, v); }

// ---- glGetUniform* ------------------------------------------------------------------------------------------------------
void GetUniformfv(GLuint program, GLint location, GLfloat *params) { readUniform(program, location, OUT_F, params, "glGetUniformfv: not a program object"); }
void GetUniformiv(GLuint program, GLint location, GLint *params) { readUniform(program, location, OUT_I, params, "glGetUniformiv: not a program object"); }
void GetUniformuiv(GLuint program, GLint location, GLuint *params) { readUniform(program, location, OUT_U, params, "glGetUniformuiv: not a program object"); }

// ---- introspection ------------------------------------------------------------------------------------------------------
void GetActiveUniform(GLuint program, GLuint index, GLsizei bufSize, GLsizei *length, GLint *size, GLenum *type, GLchar *name) {
    Program *p = programArgAny(program, "glGetActiveUniform: not a program object");
    if (!p) return;
    const vsm_reflection *r = activeReflection(p);
    if (!r || index >= (GLuint)r->uniform_count) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetActiveUniform: index out of range");
    if (bufSize < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetActiveUniform: bufSize < 0");
    const vsm_uniform &u = r->uniforms[index];
    if (size) *size = u.array_size;
    if (type) *type = u.gl_type;
    copyName(u.name, bufSize, length, name);
}

void GetActiveUniformName(GLuint program, GLuint uniformIndex, GLsizei bufSize, GLsizei *length, GLchar *uniformName) {
    Program *p = programArgAny(program, "glGetActiveUniformName: not a program object");
    if (!p) return;
    const vsm_reflection *r = activeReflection(p);
    if (!r || uniformIndex >= (GLuint)r->uniform_count) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetActiveUniformName: index out of range");
    if (bufSize < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetActiveUniformName: bufSize < 0");
    copyName(r->uniforms[uniformIndex].name, bufSize, length, uniformName);
}

void GetActiveUniformsiv(GLuint program, GLsizei uniformCount, const GLuint *uniformIndices, GLenum pname, GLint *params) {
    Program *p = programArgAny(program, "glGetActiveUniformsiv: not a program object");
    if (!p) return;
    if (uniformCount < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetActiveUniformsiv: count < 0");
    const vsm_reflection *r = activeReflection(p);
    const GLint n = r ? r->uniform_count : 0;
    for (GLsizei i = 0; i < uniformCount; i++)
        if (uniformIndices[i] >= (GLuint)n) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetActiveUniformsiv: index out of range");
    switch (pname) {
    case GL_UNIFORM_TYPE: case GL_UNIFORM_SIZE: case GL_UNIFORM_NAME_LENGTH: case GL_UNIFORM_BLOCK_INDEX: case GL_UNIFORM_OFFSET:
    case GL_UNIFORM_ARRAY_STRIDE: case GL_UNIFORM_MATRIX_STRIDE: case GL_UNIFORM_IS_ROW_MAJOR: break;
    default: return VSM_GL_ERROR(GL_INVALID_ENUM, "glGetActiveUniformsiv: unknown pname");
    }
    for (GLsizei i = 0; i < uniformCount; i++) {
        const vsm_uniform &u = r->uniforms[uniformIndices[i]];
        const bool inBlock = u.block_index >= 0;
        GLint v = 0;
        switch (pname) {
        case GL_UNIFORM_TYPE: v = (GLint)u.gl_type; break;
        case GL_UNIFORM_SIZE: v = u.array_size; break;
        case GL_UNIFORM_NAME_LENGTH: v = (GLint)strlen(u.name) + 1; break;
        case GL_UNIFORM_BLOCK_INDEX: v = u.block_index; break;
        // Loose uniforms: -1 (GL; Apple agrees). Block members: their std140 layout.
        case GL_UNIFORM_OFFSET: v = inBlock ? u.offset[0] : -1; break;
        case GL_UNIFORM_ARRAY_STRIDE: v = inBlock ? (u.array_size > 1 ? u.array_stride : 0) : -1; break;
        case GL_UNIFORM_MATRIX_STRIDE: v = inBlock ? (u.columns > 1 ? u.matrix_stride : 0) : -1; break;
        case GL_UNIFORM_IS_ROW_MAJOR: v = 0; break;
        }
        params[i] = v;
    }
}

void GetUniformIndices(GLuint program, GLsizei uniformCount, const GLchar *const *uniformNames, GLuint *uniformIndices) {
    Program *p = programArgAny(program, "glGetUniformIndices: not a program object");
    if (!p) return;
    if (uniformCount < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetUniformIndices: count < 0");
    const vsm_reflection *r = activeReflection(p);
    for (GLsizei i = 0; i < uniformCount; i++) {
        uniformIndices[i] = GL_INVALID_INDEX;
        for (int k = 0; r && uniformNames[i] && k < r->uniform_count; k++)
            if (nameMatches(uniformNames[i], r->uniforms[k].name)) { uniformIndices[i] = (GLuint)k; break; }
    }
}

void GetActiveUniformBlockiv(GLuint program, GLuint uniformBlockIndex, GLenum pname, GLint *params) {
    Program *p = programArgAny(program, "glGetActiveUniformBlockiv: not a program object");
    if (!p) return;
    ProgramPriv *pp = ensureProgramPriv(p);
    const vsm_reflection *r = activeReflection(p);
    if (!r || uniformBlockIndex >= (GLuint)r->uniform_block_count) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetActiveUniformBlockiv: index out of range");
    const vsm_uniform_block &b = r->uniform_blocks[uniformBlockIndex];
    switch (pname) {
    case GL_UNIFORM_BLOCK_BINDING: *params = (GLint)pp->last->blockBindings[uniformBlockIndex]; return;
    case GL_UNIFORM_BLOCK_DATA_SIZE: *params = b.data_size; return;
    case GL_UNIFORM_BLOCK_NAME_LENGTH: *params = (GLint)strlen(b.name) + 1; return;
    case GL_UNIFORM_BLOCK_ACTIVE_UNIFORMS: case GL_UNIFORM_BLOCK_ACTIVE_UNIFORM_INDICES: {
        GLint n = 0;
        for (int k = 0; k < r->uniform_count; k++)
            if (r->uniforms[k].block_index == (int32_t)uniformBlockIndex) {
                if (pname == GL_UNIFORM_BLOCK_ACTIVE_UNIFORM_INDICES) params[n] = k;
                n++;
            }
        if (pname == GL_UNIFORM_BLOCK_ACTIVE_UNIFORMS) *params = n;
        return;
    }
    case GL_UNIFORM_BLOCK_REFERENCED_BY_VERTEX_SHADER: *params = (b.stage_mask >> VSM_STAGE_VERTEX) & 1; return;
    case GL_UNIFORM_BLOCK_REFERENCED_BY_FRAGMENT_SHADER: *params = (b.stage_mask >> VSM_STAGE_FRAGMENT) & 1; return;
    case GL_UNIFORM_BLOCK_REFERENCED_BY_GEOMETRY_SHADER: *params = 0; return;
    default: return VSM_GL_ERROR(GL_INVALID_ENUM, "glGetActiveUniformBlockiv: unknown pname");
    }
}

void GetActiveUniformBlockName(GLuint program, GLuint uniformBlockIndex, GLsizei bufSize, GLsizei *length, GLchar *uniformBlockName) {
    Program *p = programArgAny(program, "glGetActiveUniformBlockName: not a program object");
    if (!p) return;
    const vsm_reflection *r = activeReflection(p);
    if (!r || uniformBlockIndex >= (GLuint)r->uniform_block_count) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetActiveUniformBlockName: index out of range");
    if (bufSize < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetActiveUniformBlockName: bufSize < 0");
    copyName(r->uniform_blocks[uniformBlockIndex].name, bufSize, length, uniformBlockName);
}

void GetActiveAttrib(GLuint program, GLuint index, GLsizei bufSize, GLsizei *length, GLint *size, GLenum *type, GLchar *name) {
    Program *p = programArgAny(program, "glGetActiveAttrib: not a program object");
    if (!p) return;
    const vsm_reflection *r = activeReflection(p);
    if (!r || index >= (GLuint)r->attribute_count) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetActiveAttrib: index out of range");
    if (bufSize < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetActiveAttrib: bufSize < 0");
    const vsm_attribute &a = r->attributes[index];
    if (size) *size = 1; // GLSL 4.10 vertex inputs are never arrays here (matrices count as one attribute of their type)
    if (type) *type = a.gl_type;
    copyName(a.name, bufSize, length, name);
}

GLint GetAttribLocation(GLuint program, const GLchar *name) {
    Program *p = programArgAny(program, "glGetAttribLocation: not a program object");
    if (!p) return -1;
    if (!p->linked || !lastReflection(p)) { VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetAttribLocation: program is not linked"); return -1; }
    if (!name || !strncmp(name, "gl_", 3)) return -1;
    return vsm_program_attrib_location(ensureProgramPriv(p)->last->prog->p, name);
}

GLint GetFragDataLocation(GLuint program, const GLchar *name) {
    Program *p = programArgAny(program, "glGetFragDataLocation: not a program object");
    if (!p) return -1;
    if (!p->linked || !lastReflection(p)) { VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetFragDataLocation: program is not linked"); return -1; }
    if (!name || !strncmp(name, "gl_", 3)) return -1;
    return vsm_program_frag_data_location(ensureProgramPriv(p)->last->prog->p, name);
}

GLint GetFragDataIndex(GLuint program, const GLchar *name) {
    // Dual-source blending outputs (index 1) are not implemented: every output has index 0.
    return GetFragDataLocation(program, name) >= 0 ? 0 : -1;
}

void BindFragDataLocation(GLuint program, GLuint color, const GLchar *name) {
    Program *p = programArgAny(program, "glBindFragDataLocation: not a program object");
    if (!p) return;
    if (color >= (GLuint)kMaxColorAttachments) return VSM_GL_ERROR(GL_INVALID_VALUE, "glBindFragDataLocation: color number out of range");
    if (!name) return;
    if (!strncmp(name, "gl_", 3)) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBindFragDataLocation: names starting with gl_ are reserved");
    ensureProgramPriv(p)->fragDataBindings[name] = color; // takes effect at the next glLinkProgram (objects.mm)
}

void BindFragDataLocationIndexed(GLuint program, GLuint colorNumber, GLuint index, const GLchar *name) {
    if (index > 1) return VSM_GL_ERROR(GL_INVALID_VALUE, "glBindFragDataLocationIndexed: index must be 0 or 1");
    if (index == 1) {
        // The second source of dual-source blending: the translator has no second colour output per location.
        VSM_UNSUPPORTED(GL_INVALID_OPERATION, "glBindFragDataLocationIndexed(index 1): dual-source blending is not implemented by vsmetal");
        return;
    }
    BindFragDataLocation(program, colorNumber, name);
}

void GetAttachedShaders(GLuint program, GLsizei maxCount, GLsizei *count, GLuint *shaders) {
    Program *p = programArgAny(program, "glGetAttachedShaders: not a program object");
    if (!p) return;
    if (maxCount < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetAttachedShaders: maxCount < 0");
    GLsizei n = 0;
    for (GLuint s : p->shaders) {
        if (n >= maxCount) break;
        if (shaders) shaders[n] = s;
        n++;
    }
    if (count) *count = n;
}

void GetShaderSource(GLuint shader, GLsizei bufSize, GLsizei *length, GLchar *source) {
    Shader *s = shaderArgAny(shader, "glGetShaderSource: not a shader object");
    if (!s) return;
    if (bufSize < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetShaderSource: bufSize < 0");
    copyName(s->source.c_str(), bufSize, length, source);
}

void ValidateProgram(GLuint program) {
    Program *p = programArgAny(program, "glValidateProgram: not a program object");
    if (!p) return;
    ProgramPriv *pp = ensureProgramPriv(p);
    // What GL validation can find with this state: the program is linked, and no two samplers of different types
    // read the same texture unit (GL 4.1 section 2.11.12). Apple also fails it for an incomplete draw framebuffer.
    std::string why;
    if (!p->linked || !pp->exec) why = "Validation Failed: Program is not successfully linked.\n";
    else {
        const Exec *e = pp->exec.get();
        GLenum typeOnUnit[kMaxTextureUnits] = {};
        for (int k = 0; k < e->r->sampler_count && why.empty(); k++) {
            const vsm_sampler &smp = e->r->samplers[k];
            for (int el = 0; el < smp.array_size && smp.slot >= 0; el++) {
                const size_t slot = (size_t)(smp.slot + el);
                if (slot >= e->units.size()) continue;
                const GLint unit = e->units[slot];
                if (unit < 0 || unit >= kMaxTextureUnits) continue;
                if (typeOnUnit[unit] && typeOnUnit[unit] != smp.gl_type) { why = "Validation Failed: Sampler error:\n    Samplers of different types use the same texture image unit.\n"; break; }
                typeOnUnit[unit] = smp.gl_type;
            }
        }
        if (why.empty()) {
            Framebuffer *f = drawFramebuffer();
            if (!f) why = "Validation Failed: Current draw framebuffer is invalid.\n";
        }
    }
    pp->validateStatus = why.empty();
    if (!why.empty()) p->infoLog = why; // Apple writes the reason into the program's info log
}

// ---- program binaries and parameters ------------------------------------------------------------------------------
// GL_NUM_PROGRAM_BINARY_FORMATS is 0, as on Apple's GL: there is no binary format to get or give.

void GetProgramBinary(GLuint program, GLsizei bufSize, GLsizei *length, GLenum *binaryFormat, GLvoid *binary) {
    (void)bufSize; (void)binaryFormat; (void)binary;
    Program *p = programArgAny(program, "glGetProgramBinary: not a program object");
    if (length) *length = 0;
    if (!p) return;
    VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetProgramBinary: GL_NUM_PROGRAM_BINARY_FORMATS is 0"); // Apple: the same error
}

void ProgramBinary(GLuint program, GLenum binaryFormat, const GLvoid *binary, GLsizei length) {
    (void)binaryFormat; (void)binary; (void)length;
    if (!programArgAny(program, "glProgramBinary: not a program object")) return;
    VSM_GL_ERROR(GL_INVALID_ENUM, "glProgramBinary: no binary formats are supported"); // Apple: GL_INVALID_ENUM
}

void ProgramParameteri(GLuint program, GLenum pname, GLint value) {
    Program *p = programArgAny(program, "glProgramParameteri: not a program object");
    if (!p) return;
    if (value != GL_TRUE && value != GL_FALSE) return VSM_GL_ERROR(GL_INVALID_VALUE, "glProgramParameteri: value must be GL_TRUE or GL_FALSE");
    ProgramPriv *pp = ensureProgramPriv(p);
    if (pname == GL_PROGRAM_BINARY_RETRIEVABLE_HINT) { pp->binaryRetrievableHint = value != 0; return; }
    if (pname == GL_PROGRAM_SEPARABLE) {
        // Recorded and reported; program pipelines (glUseProgramStages ...) are not implemented, so a separable
        // program is still used whole with glUseProgram.
        pp->separable = value != 0;
        return;
    }
    VSM_GL_ERROR(GL_INVALID_ENUM, "glProgramParameteri: unknown pname");
}

} // namespace gl
} // namespace vsm
