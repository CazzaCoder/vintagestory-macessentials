// The any-mod pass, core part: glIs*, fences, glGetQueryiv, buffer parameters and
// glBindBufferRange, glGetInternalformativ. Pure state and names, as the rest of core. Error choices are what Apple's
// GL answers on this Mac where the specification leaves room.
#include <time.h>

#include "vsm/context.h"
#include "vsm/modules.h"
#include "vsm_entrypoints.h"

namespace vsm {
namespace gl {

// ---- glIs* --------------------------------------------------------------------------------------------------------
// GL: a name is an object once it has been bound (or created by glCreate* / glGenSamplers). A name that was only
// generated is not, which is what the tables' null slots mean. Apple agrees for every type (probe): generated but
// unbound buffers, textures, framebuffers, VAOs, queries and renderbuffers are GL_FALSE; a generated sampler is GL_TRUE.

GLboolean IsBuffer(GLuint buffer) { return g.buffers.get(buffer) ? GL_TRUE : GL_FALSE; }
GLboolean IsTexture(GLuint texture) { return g.textures.get(texture) ? GL_TRUE : GL_FALSE; }
GLboolean IsFramebuffer(GLuint framebuffer) { return g.framebuffers.get(framebuffer) ? GL_TRUE : GL_FALSE; }
GLboolean IsVertexArray(GLuint array) { return g.vertexArrays.get(array) ? GL_TRUE : GL_FALSE; }
GLboolean IsSampler(GLuint sampler) { return g.samplers.get(sampler) ? GL_TRUE : GL_FALSE; }
GLboolean IsQuery(GLuint id) { return g.queries.get(id) ? GL_TRUE : GL_FALSE; } // created by glBeginQuery (M7)
GLboolean IsShader(GLuint shader) { return g.shaders.get(shader) ? GL_TRUE : GL_FALSE; }
GLboolean IsProgram(GLuint program) { return g.programs.get(program) ? GL_TRUE : GL_FALSE; }

// ---- fences ---------------------------------------------------------------------------------------------------------
// A fence covers every GL command issued before it. Everything this backend encodes goes into the open frame command
// buffer (cmd::serial()), and everything before that into earlier ones, so the fence is signalled once the command
// buffer that was open at glFenceSync (or the last committed one, if none was open) has completed on the GPU.

static SyncObject *syncArg(GLsync sync) {
    SyncObject *s = (SyncObject *)sync;
    return g.syncs.count(s) ? s : nullptr;
}

static bool signaled(SyncObject *s) {
    if (!s->signaled && cmd::completedSerial() >= s->serial) s->signaled = true;
    return s->signaled;
}

GLsync FenceSync(GLenum condition, GLbitfield flags) {
    if (condition != GL_SYNC_GPU_COMMANDS_COMPLETE) { VSM_GL_ERROR(GL_INVALID_ENUM, "glFenceSync: condition must be GL_SYNC_GPU_COMMANDS_COMPLETE"); return nullptr; }
    if (flags != 0) { VSM_GL_ERROR(GL_INVALID_VALUE, "glFenceSync: flags must be 0"); return nullptr; }
    SyncObject *s = new SyncObject();
    s->serial = cmd::isOpen() ? cmd::serial() : cmd::serial() - 1;
    g.syncs.insert(s);
    return (GLsync)s;
}

GLboolean IsSync(GLsync sync) { return syncArg(sync) ? GL_TRUE : GL_FALSE; }

void DeleteSync(GLsync sync) {
    if (!sync) return;                         // GL: 0 is silently ignored
    SyncObject *s = syncArg(sync);
    if (!s) return VSM_GL_ERROR(GL_INVALID_VALUE, "glDeleteSync: not a sync object");
    g.syncs.erase(s);
    delete s;
}

GLenum ClientWaitSync(GLsync sync, GLbitfield flags, GLuint64 timeout) {
    SyncObject *s = syncArg(sync);
    if (!s) { VSM_GL_ERROR(GL_INVALID_VALUE, "glClientWaitSync: not a sync object"); return GL_WAIT_FAILED; }
    if (flags & ~(GLbitfield)GL_SYNC_FLUSH_COMMANDS_BIT) { VSM_GL_ERROR(GL_INVALID_VALUE, "glClientWaitSync: unknown flag"); return GL_WAIT_FAILED; }
    if (signaled(s)) return GL_ALREADY_SIGNALED;
    // The fence's command buffer may still be open. GL lets a wait without GL_SYNC_FLUSH_COMMANDS_BIT never return
    // in that case; this backend commits it whenever the caller is prepared to wait at all, so the wait can end
    // (with a zero timeout only if the flush bit asks for it, as GL says).
    const bool mustCommit = cmd::isOpen() && s->serial >= cmd::serial();
    if (mustCommit && (timeout > 0 || (flags & GL_SYNC_FLUSH_COMMANDS_BIT))) {
        m3::endPass(m3::EndReason::Commit);
        cmd::commit(cmd::Wait::No);
    }
    if (timeout == 0) return signaled(s) ? GL_CONDITION_SATISFIED : GL_TIMEOUT_EXPIRED;
    // The application asked to block (the one place core waits for the GPU on purpose). Poll the completed serial;
    // completion handlers update it from Metal's threads.
    struct timespec t0;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    for (;;) {
        if (signaled(s)) { stats.syncReadbacks++; return GL_CONDITION_SATISFIED; }
        struct timespec now;
        clock_gettime(CLOCK_MONOTONIC, &now);
        const uint64_t elapsed = (uint64_t)(now.tv_sec - t0.tv_sec) * 1000000000ull + (uint64_t)(now.tv_nsec - t0.tv_nsec);
        if (elapsed >= timeout) return GL_TIMEOUT_EXPIRED;
        struct timespec nap = {0, 20000}; // 20 us
        nanosleep(&nap, nullptr);
    }
}

void WaitSync(GLsync sync, GLbitfield flags, GLuint64 timeout) {
    if (!syncArg(sync)) return VSM_GL_ERROR(GL_INVALID_VALUE, "glWaitSync: not a sync object");
    if (flags != 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glWaitSync: flags must be 0");
    if (timeout != GL_TIMEOUT_IGNORED) return VSM_GL_ERROR(GL_INVALID_VALUE, "glWaitSync: timeout must be GL_TIMEOUT_IGNORED");
    // One command queue, executed in order: the GPU never runs later commands before the fenced ones. Nothing to do.
}

void GetSynciv(GLsync sync, GLenum pname, GLsizei bufSize, GLsizei *length, GLint *values) {
    SyncObject *s = syncArg(sync);
    if (!s) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetSynciv: not a sync object");
    GLint v;
    switch (pname) {
    case GL_OBJECT_TYPE: v = GL_SYNC_FENCE; break;
    case GL_SYNC_STATUS: v = signaled(s) ? GL_SIGNALED : GL_UNSIGNALED; break;
    case GL_SYNC_CONDITION: v = GL_SYNC_GPU_COMMANDS_COMPLETE; break;
    case GL_SYNC_FLAGS: v = 0; break;
    default: return VSM_GL_ERROR(GL_INVALID_ENUM, "glGetSynciv: unknown pname");
    }
    if (bufSize < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetSynciv: negative bufSize");
    if (bufSize >= 1 && values) values[0] = v;
    if (length) *length = bufSize >= 1 ? 1 : 0;
}

// ---- glGetQueryiv -----------------------------------------------------------------------------------------------------

void GetQueryiv(GLenum target, GLenum pname, GLint *params) {
    // GL_QUERY_COUNTER_BITS: 32 for samples (Apple), 1 for the boolean query. The timer and primitive counters have
    // no counter here: M7 accepts those queries and answers 0, as Apple's GL does (it reports 32 bits and returns 0;
    // see the any-mod report), and 0 bits is GL's way to say the counter carries no information.
    GLint bits;
    switch (target) {
    case GL_SAMPLES_PASSED: bits = 32; break;
    case GL_ANY_SAMPLES_PASSED: bits = 1; break;
    case GL_TIME_ELAPSED: case GL_TIMESTAMP: case GL_PRIMITIVES_GENERATED: case GL_TRANSFORM_FEEDBACK_PRIMITIVES_WRITTEN: bits = 0; break;
    default: return VSM_GL_ERROR(GL_INVALID_ENUM, "glGetQueryiv: unknown target");
    }
    if (pname == GL_QUERY_COUNTER_BITS) { *params = bits; return; }
    if (pname == GL_CURRENT_QUERY) {
        const int idx = queryTargetIndex(target);
        *params = idx >= 0 ? (GLint)g.activeQuery[idx] : 0; // GL_TIMESTAMP has no active query
        return;
    }
    VSM_GL_ERROR(GL_INVALID_ENUM, "glGetQueryiv: unknown pname");
}

// ---- buffers ----------------------------------------------------------------------------------------------------------

void BindBufferRange(GLenum target, GLuint index, GLuint buffer, GLintptr offset, GLsizeiptr size) {
    if (target != GL_UNIFORM_BUFFER) {
        // GL_TRANSFORM_FEEDBACK_BUFFER is accepted by Apple; transform feedback is not implemented here (any-mod
        // report), so its binding points are GL_INVALID_ENUM like glBindBufferBase's.
        if (target == GL_TRANSFORM_FEEDBACK_BUFFER) VSM_LOG_ONCE(LOG_WARN, "glBindBufferRange(GL_TRANSFORM_FEEDBACK_BUFFER): transform feedback is not implemented by vsmetal");
        return VSM_GL_ERROR(GL_INVALID_ENUM, "glBindBufferRange: target must be GL_UNIFORM_BUFFER");
    }
    if (index >= (GLuint)kMaxUniformBufferBindings) return VSM_GL_ERROR(GL_INVALID_VALUE, "glBindBufferRange: index out of range");
    if (buffer) {
        if (size <= 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glBindBufferRange: size must be positive");
        if (offset < 0 || offset % 256 != 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glBindBufferRange: offset must be a multiple of GL_UNIFORM_BUFFER_OFFSET_ALIGNMENT (256)");
        if (!g.buffers.getOrCreate(buffer)) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBindBufferRange: name was not returned by glGenBuffers");
    }
    g.uniformBuffer = buffer;
    IndexedBufferBinding &ib = g.uniformBufferBindings[index];
    const GLintptr off = buffer ? offset : 0;
    const GLsizeiptr sz = buffer ? size : 0;
    if (ib.buffer != buffer || ib.offset != off || ib.size != sz) {
        ib.buffer = buffer; ib.offset = off; ib.size = sz;
        g.dirty |= DIRTY_UNIFORM_BUFFERS;
    }
}

// The buffer bound to `target` for a parameter query, or null with the error set.
static Buffer *queryBuffer(GLenum target, const char *fn) {
    if (target != GL_ELEMENT_ARRAY_BUFFER && !bufferBindingSlot(target)) { VSM_GL_ERROR(GL_INVALID_ENUM, fn); return nullptr; }
    Buffer *b = boundBuffer(target, false);
    if (!b) VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetBufferParameter*: no buffer bound to the target");
    return b;
}

static bool bufferParam(Buffer *b, GLenum pname, GLint64 *out) {
    // GL_BUFFER_ACCESS is the glMapBuffer-style enum of the current (or last) mapping: Apple answers GL_READ_WRITE
    // for a buffer never mapped and GL_WRITE_ONLY after glMapBuffer(GL_WRITE_ONLY) (probe).
    const GLbitfield rw = b->mapAccess & (GL_MAP_READ_BIT | GL_MAP_WRITE_BIT);
    switch (pname) {
    case GL_BUFFER_SIZE: *out = (GLint64)b->size; return true;
    case GL_BUFFER_USAGE: *out = b->usage; return true;
    case GL_BUFFER_ACCESS: *out = !b->mapped || rw == (GL_MAP_READ_BIT | GL_MAP_WRITE_BIT) ? GL_READ_WRITE : rw == GL_MAP_READ_BIT ? GL_READ_ONLY : GL_WRITE_ONLY; return true;
    case GL_BUFFER_ACCESS_FLAGS: *out = b->mapped ? b->mapAccess : 0; return true;
    case GL_BUFFER_MAPPED: *out = b->mapped ? GL_TRUE : GL_FALSE; return true;
    case GL_BUFFER_MAP_OFFSET: *out = b->mapped ? b->mapOffset : 0; return true;
    case GL_BUFFER_MAP_LENGTH: *out = b->mapped ? b->mapLength : 0; return true;
    case 0x821F: *out = b->immutable ? GL_TRUE : GL_FALSE; return true;   // GL_BUFFER_IMMUTABLE_STORAGE (4.4; glBufferStorage exists here)
    case 0x8220: *out = b->storageFlags; return true;                      // GL_BUFFER_STORAGE_FLAGS
    default: VSM_GL_ERROR(GL_INVALID_ENUM, "glGetBufferParameter*: unknown pname"); return false;
    }
}

void GetBufferParameteriv(GLenum target, GLenum pname, GLint *params) {
    Buffer *b = queryBuffer(target, "glGetBufferParameteriv: unknown target");
    GLint64 v;
    if (b && bufferParam(b, pname, &v)) *params = (GLint)v;
}

void GetBufferParameteri64v(GLenum target, GLenum pname, GLint64 *params) {
    Buffer *b = queryBuffer(target, "glGetBufferParameteri64v: unknown target");
    GLint64 v;
    if (b && bufferParam(b, pname, &v)) *params = v;
}

void GetBufferPointerv(GLenum target, GLenum pname, GLvoid **params) {
    Buffer *b = queryBuffer(target, "glGetBufferPointerv: unknown target");
    if (!b) return;
    if (pname != GL_BUFFER_MAP_POINTER) return VSM_GL_ERROR(GL_INVALID_ENUM, "glGetBufferPointerv: pname must be GL_BUFFER_MAP_POINTER");
    // M1 maps the current storage in place (buffers are shared memory): the pointer is the contents plus the offset.
    *params = b->mapped ? (uint8_t *)m1::cpuContents(b, false) + b->mapOffset : nullptr;
}

// ---- glGetInternalformativ ------------------------------------------------------------------------------------------

void GetInternalformativ(GLenum target, GLenum internalformat, GLenum pname, GLsizei bufSize, GLint *params) {
    if (target != GL_RENDERBUFFER && target != GL_TEXTURE_2D_MULTISAMPLE && target != GL_TEXTURE_2D_MULTISAMPLE_ARRAY)
        return VSM_GL_ERROR(GL_INVALID_ENUM, "glGetInternalformativ: target must be GL_RENDERBUFFER or a multisample texture target"); // Apple: TEXTURE_2D is INVALID_ENUM
    if (bufSize < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetInternalformativ: negative bufSize");
    (void)internalformat;
    // Apple's GL writes nothing here for any format (measured: the buffer keeps -1), though
    // its renderbuffers take 2 and 4 samples. vsmetal (multisampling since) answers zero counts: a mod that trusts
    // the query renders single-sampled, which is defined behaviour on both.
    if (pname == GL_NUM_SAMPLE_COUNTS) { if (bufSize >= 1) params[0] = 0; return; }
    if (pname == GL_SAMPLES) return;
    VSM_GL_ERROR(GL_INVALID_ENUM, "glGetInternalformativ: pname must be GL_NUM_SAMPLE_COUNTS or GL_SAMPLES");
}

} // namespace gl
} // namespace vsm
