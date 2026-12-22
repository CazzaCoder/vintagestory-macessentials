// M4: loose uniforms. The location table built at link time, the twelve glUniform* entry points (about 2,000 calls
// a frame: the hot ones are specialised to a bounds check, a compare and a memcpy per stage), and bindUniforms.
#include <cstdlib>
#include <cstring>

#include "m4_shaders/m4_internal.h"
#include "vsm_entrypoints.h"

namespace vsm {
// Fragment buffer index of the vertex stage's block for VSM_PROG_FS_READS_VS_BLOCK programs (translator
// vsm_internal.h kTrimVertexBlockSlot). The fragment stage has no vertex buffers, so 1-15 are free there; 0 is the
// blit and clear pipelines', 16-29 the uniforms (conventions.h), 30 the point variant's .
static constexpr int kTrimVertexBlockSlot = 15;
namespace m4i {

void buildLocations(Exec *e) {
    const vsm_reflection *r = e->r;
    e->locs.assign((size_t)r->location_count, Loc{{-1, -1}, K_NONE, 0, 0, 0, -1});
    for (int i = 0; i < r->location_count; i++) {
        const vsm_location &vl = r->locations[i];
        Loc &l = e->locs[(size_t)i];
        if (vl.uniform_index < 0) continue;
        const vsm_uniform &u = r->uniforms[vl.uniform_index];
        l.off[0] = vl.offset[0];
        l.off[1] = vl.offset[1];
        l.remaining = (uint16_t)(u.array_size - vl.element);
        l.stride = u.array_stride;
        if (u.sampler_index >= 0) {
            l.kind = K_SAMPLER;
            l.unit = r->samplers[u.sampler_index].slot + vl.element;
            l.off[0] = l.off[1] = -1;
            continue;
        }
        l.kind = K_OTHER;
        if (u.base_type == VSM_BASE_FLOAT && u.columns == 1 && u.rows >= 1 && u.rows <= 4) l.kind = (uint8_t)(K_F1 + u.rows - 1);
        else if (u.base_type == VSM_BASE_INT && u.columns == 1 && u.rows >= 1 && u.rows <= 4) l.kind = (uint8_t)(K_I1 + u.rows - 1);
        else if (u.base_type == VSM_BASE_FLOAT && u.columns == 4 && u.rows == 4 && u.matrix_stride == 16) l.kind = K_MAT4;
        else if (u.base_type == VSM_BASE_FLOAT && u.columns == 4 && u.rows == 3 && u.matrix_stride == 16) l.kind = K_MAT4x3;
        // Arrays whose element stride is not what the fast paths assume go through the generic writer.
        if (l.kind == K_MAT4 && u.array_size > 1 && u.array_stride != 64) l.kind = K_OTHER;
    }
}

namespace {

// The executable glUniform* writes to: the current program's. GL_INVALID_OPERATION when no program is current.
inline Exec *current(const char *what) {
    Program *p = g.programPtr;
    if (__builtin_expect(p == nullptr, 0)) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, what);
        return nullptr;
    }
    ProgramPriv *pp = programPriv(p);
    Exec *e = pp ? pp->exec.get() : nullptr;
    VSM_ASSERT(e); // core only makes linked programs current, and a failed relink keeps the old executable
    return e;
}

// A location of the current executable; -1 has been filtered out by the caller.
inline const Loc *locAt(Exec *e, GLint location) {
    if (__builtin_expect((GLuint)location >= e->locs.size(), 0)) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, "glUniform*: location is not a uniform of the current program");
        return nullptr;
    }
    return &e->locs[(size_t)location];
}

// Copies N bytes into each stage that uses the location, if they differ from what is there.
template <size_t N> inline void put(Exec *e, const Loc &l, int32_t extra, const void *src) {
    if (l.off[0] >= 0) {
        uint8_t *d = e->block[0].data() + l.off[0] + extra;
        if (memcmp(d, src, N) != 0) { memcpy(d, src, N); e->changed[0] = true; }
    }
    if (l.off[1] >= 0) {
        uint8_t *d = e->block[1].data() + l.off[1] + extra;
        if (memcmp(d, src, N) != 0) { memcpy(d, src, N); e->changed[1] = true; }
    }
}

// count elements of N bytes each, N bytes apart in the source and l.stride apart in the block.
template <size_t N> inline void putArray(Exec *e, const Loc &l, GLsizei count, const void *src) {
    if (count < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glUniform*v: count < 0");
    if (count > 1 && l.stride == 0) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glUniform*v: count > 1 for a uniform that is not an array");
    if (count > (GLsizei)l.remaining) count = l.remaining;   // GL ignores elements past the end of the array
    const uint8_t *s = static_cast<const uint8_t *>(src);
    for (GLsizei i = 0; i < count; i++) put<N>(e, l, (int32_t)i * l.stride, s + (size_t)i * N);
}

// Everything the fast paths do not cover: other types, wrong types (the translator returns the GL error), transpose.
void generic(Exec *e, GLint location, GLsizei count, int components, int base, bool transpose, const void *data) {
    if (count < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glUniform*v: count < 0");
    // CRASH 2026-12-21 (crash 2): the game calls glUniform4fv(loc, n, NULL) while its SIGTERM handler tears the session
    // down; the NULL reached vsm_uniform_write's memmove. GL does not define it (Apple's GL crashes the same way):
    // nothing is written and no error is set (a spurious error would be logged by the game).
    if (__builtin_expect(!data, 0)) {
        if (count > 0) VSM_LOG_ONCE(LOG_WARN, "M4: glUniform*v with a NULL value pointer: ignored");
        return;
    }
    uint8_t *b0 = e->block[0].empty() ? nullptr : e->block[0].data();
    uint8_t *b1 = e->block[1].empty() ? nullptr : e->block[1].data();
    int err = vsm_uniform_write(e->prog->p, location, count, components, base, transpose ? 1 : 0, data, b0, b1);
    if (err) return VSM_GL_ERROR((GLenum)err, "glUniform*: the call does not match the uniform's type or size");
    const Loc &l = e->locs[(size_t)location];
    if (l.off[0] >= 0) e->changed[0] = true;
    if (l.off[1] >= 0) e->changed[1] = true;
}

// glUniform1i(v) on a sampler: the value is a texture unit, kept outside the blocks.
void setUnits(Exec *e, const Loc &l, GLsizei count, const GLint *v) {
    if (count < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glUniform1iv: count < 0");
    if (count > (GLsizei)l.remaining) count = l.remaining;
    for (GLsizei i = 0; i < count; i++)
        if (v[i] < 0 || v[i] >= kMaxTextureUnits) return VSM_GL_ERROR(GL_INVALID_VALUE, "glUniform1i: sampler value is not a texture unit");
    bool changed = false;
    for (GLsizei i = 0; i < count; i++) {
        // A sampler the Metal functions do not use has no slot (unit < 0; found at the first game run, where the
        // game sets every declared sampler of a program): the value is accepted and has nothing to bind.
        int unit = (int)l.unit + (int)i;
        if (unit < 0 || (size_t)unit >= e->units.size()) {
            VSM_LOG_ONCE(LOG_INFO, "M4: glUniform1i on a sampler with no Metal slot (unit %d of %zu); accepted, nothing to bind", unit, e->units.size());
            continue;
        }
        GLint &u = e->units[(size_t)unit];
        if (u != v[i]) { u = v[i]; changed = true; }
    }
    if (changed) g.dirty |= DIRTY_TEXTURES;
}

#define VSM_UNIFORM_PROLOGUE(what)                                                                                   \
    Exec *e = current(what);                                                                                         \
    if (!e || location == -1) return;                                                                                \
    const Loc *l = locAt(e, location);                                                                               \
    if (!l) return;

} // namespace
} // namespace m4i

using namespace m4i;

namespace gl {

void Uniform1f(GLint location, GLfloat v0) {
    VSM_UNIFORM_PROLOGUE("glUniform1f: no current program");
    if (__builtin_expect(l->kind == K_F1, 1)) return put<4>(e, *l, 0, &v0);
    generic(e, location, 1, 1, VSM_BASE_FLOAT, false, &v0);
}

void Uniform2f(GLint location, GLfloat v0, GLfloat v1) {
    VSM_UNIFORM_PROLOGUE("glUniform2f: no current program");
    const float v[2] = {v0, v1};
    if (__builtin_expect(l->kind == K_F2, 1)) return put<8>(e, *l, 0, v);
    generic(e, location, 1, 2, VSM_BASE_FLOAT, false, v);
}

void Uniform3f(GLint location, GLfloat v0, GLfloat v1, GLfloat v2) {
    VSM_UNIFORM_PROLOGUE("glUniform3f: no current program");
    const float v[3] = {v0, v1, v2};
    if (__builtin_expect(l->kind == K_F3, 1)) return put<12>(e, *l, 0, v);
    generic(e, location, 1, 3, VSM_BASE_FLOAT, false, v);
}

void Uniform4f(GLint location, GLfloat v0, GLfloat v1, GLfloat v2, GLfloat v3) {
    VSM_UNIFORM_PROLOGUE("glUniform4f: no current program");
    const float v[4] = {v0, v1, v2, v3};
    if (__builtin_expect(l->kind == K_F4, 1)) return put<16>(e, *l, 0, v);
    generic(e, location, 1, 4, VSM_BASE_FLOAT, false, v);
}

void Uniform1i(GLint location, GLint v0) {
    VSM_UNIFORM_PROLOGUE("glUniform1i: no current program");
    if (l->kind == K_I1) return put<4>(e, *l, 0, &v0);
    if (l->kind == K_SAMPLER) return setUnits(e, *l, 1, &v0);
    generic(e, location, 1, 1, VSM_BASE_INT, false, &v0);
}

void Uniform3i(GLint location, GLint v0, GLint v1, GLint v2) {
    VSM_UNIFORM_PROLOGUE("glUniform3i: no current program");
    const GLint v[3] = {v0, v1, v2};
    if (l->kind == K_I3) return put<12>(e, *l, 0, v);
    generic(e, location, 1, 3, VSM_BASE_INT, false, v);
}

void Uniform1fv(GLint location, GLsizei count, const GLfloat *value) {
    VSM_UNIFORM_PROLOGUE("glUniform1fv: no current program");
    if (l->kind == K_F1 && value) return putArray<4>(e, *l, count, value);
    generic(e, location, count, 1, VSM_BASE_FLOAT, false, value);
}

void Uniform2fv(GLint location, GLsizei count, const GLfloat *value) {
    VSM_UNIFORM_PROLOGUE("glUniform2fv: no current program");
    if (l->kind == K_F2 && value) return putArray<8>(e, *l, count, value);
    generic(e, location, count, 2, VSM_BASE_FLOAT, false, value);
}

void Uniform3fv(GLint location, GLsizei count, const GLfloat *value) {
    VSM_UNIFORM_PROLOGUE("glUniform3fv: no current program");
    if (l->kind == K_F3 && value) return putArray<12>(e, *l, count, value);
    generic(e, location, count, 3, VSM_BASE_FLOAT, false, value);
}

void Uniform4fv(GLint location, GLsizei count, const GLfloat *value) {
    VSM_UNIFORM_PROLOGUE("glUniform4fv: no current program");
    if (l->kind == K_F4 && value) return putArray<16>(e, *l, count, value);
    generic(e, location, count, 4, VSM_BASE_FLOAT, false, value);
}

void UniformMatrix4fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) {
    VSM_UNIFORM_PROLOGUE("glUniformMatrix4fv: no current program");
    if (__builtin_expect(l->kind == K_MAT4 && !transpose && value, 1)) {
        if (count == 1) return put<64>(e, *l, 0, value);
        return putArray<64>(e, *l, count, value);
    }
    generic(e, location, count, 44, VSM_BASE_FLOAT, transpose != 0, value);
}

void UniformMatrix4x3fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) {
    VSM_UNIFORM_PROLOGUE("glUniformMatrix4x3fv: no current program");
    if (l->kind == K_MAT4x3 && !transpose && value && count >= 0) {
        if (count > 1 && l->stride == 0) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glUniformMatrix4x3fv: count > 1 for a uniform that is not an array");
        if (count > (GLsizei)l->remaining) count = l->remaining;
        for (GLsizei i = 0; i < count; i++) // four vec3 columns, 16 bytes apart in std140
            for (int c = 0; c < 4; c++) put<12>(e, *l, (int32_t)i * l->stride + c * 16, value + i * 12 + c * 3);
        return;
    }
    generic(e, location, count, 43, VSM_BASE_FLOAT, transpose != 0, value);
}

} // namespace gl

// ---- bindUniforms ---------------------------------------------------------------------------------------------------
namespace m4i {
// Blocks up to this size go through set{Vertex,Fragment}Bytes (Metal copies them into its own ring), larger ones
// through M1's scratch ring. Chosen by measurement.
size_t gBytesLimit = getenv("VSMETAL_M4_BYTES_LIMIT") ? (size_t)strtoul(getenv("VSMETAL_M4_BYTES_LIMIT"), nullptr, 10) : 4096;
uint64_t gBindCount = 0, gBindSkipped = 0;
namespace {
struct LastBound {
    const Exec *exec = nullptr;
    const void *enc = nullptr;
    uint64_t pass = ~0ull;
    const void *buffer = nullptr;     // scratch buffer bound at the slot (setBuffer vs setBufferOffset)
};
LastBound sLast[2];
} // namespace
void forgetBindings() { sLast[0] = sLast[1] = LastBound{}; }
} // namespace m4i

namespace m4 {
void bindUniforms(Program *p, id<MTLRenderCommandEncoder> enc, bool force) {
    if (!p || !p->priv || !enc) return;
    Exec *e = programPriv(p)->exec.get();
    if (!e) return;
    const uint64_t pass = m3::passSerial();
    const void *encp = (__bridge const void *)enc;
    for (int s = 0; s < 2; s++) {
        const size_t size = e->block[s].size();
        if (!size) continue;
        LastBound &lb = sLast[s];
        const bool same = lb.exec == e && lb.enc == encp && lb.pass == pass;
        if (!force && !e->changed[s] && same) { gBindSkipped++; continue; }
        if (lb.enc != encp || lb.pass != pass) lb.buffer = nullptr;
        gBindCount++;
        const uint8_t *data = e->block[s].data();
        // varying trim: the fragment function reads uniform copies straight from the vertex stage's block, so
        // the vertex block is bound to the fragment stage too, every time it is bound to the vertex stage.
        const bool mirror = s == 0 && e->r && (e->r->flags & VSM_PROG_FS_READS_VS_BLOCK);
        if (size <= gBytesLimit) {
            if (mirror) [enc setFragmentBytes:data length:size atIndex:kTrimVertexBlockSlot];
            if (s == 0) [enc setVertexBytes:data length:size atIndex:kSlotDefaultUniforms];
            else [enc setFragmentBytes:data length:size atIndex:kSlotDefaultUniforms];
            lb.buffer = nullptr;
        } else {
            m1::Scratch sc = m1::scratch(size, 256);
            id<MTLBuffer> buf = sc.buffer;
            size_t off = sc.offset;
            if (buf && sc.cpu) {
                memcpy(sc.cpu, data, size);
            } else if (size <= 4096) { // no scratch ring (M1 missing): set*Bytes still takes up to 4 KB
                if (mirror) [enc setFragmentBytes:data length:size atIndex:kTrimVertexBlockSlot];
                if (s == 0) [enc setVertexBytes:data length:size atIndex:kSlotDefaultUniforms];
                else [enc setFragmentBytes:data length:size atIndex:kSlotDefaultUniforms];
                lb.buffer = nullptr;
                e->changed[s] = false;
                lb.exec = e;
                lb.enc = encp;
                lb.pass = pass;
                continue;
            } else {
                VSM_LOG_ONCE(LOG_WARN, "M4: m1::scratch is not available; large uniform blocks get a buffer of their own per bind");
                VSM_POOL { buf = [dev.device newBufferWithBytes:data length:size options:MTLResourceStorageModeShared]; }
                off = 0;
            }
            const void *bp = (__bridge const void *)buf;
            if (mirror) [enc setFragmentBuffer:buf offset:off atIndex:kTrimVertexBlockSlot];
            if (s == 0) {
                if (lb.buffer == bp) [enc setVertexBufferOffset:off atIndex:kSlotDefaultUniforms];
                else [enc setVertexBuffer:buf offset:off atIndex:kSlotDefaultUniforms];
            } else {
                if (lb.buffer == bp) [enc setFragmentBufferOffset:off atIndex:kSlotDefaultUniforms];
                else [enc setFragmentBuffer:buf offset:off atIndex:kSlotDefaultUniforms];
            }
            lb.buffer = sc.buffer ? bp : nullptr; // a one-off fallback buffer is never reused
        }
        e->changed[s] = false;
        lb.exec = e;
        lb.enc = encp;
        lb.pass = pass;
    }
}
} // namespace m4
} // namespace vsm
