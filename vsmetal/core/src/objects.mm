// Object names and bindings: buffers, vertex arrays, textures, samplers, framebuffers, queries, the current program.
// These entry points create and look up objects and record bindings; they never touch Metal.
#include "vsm/context.h"
#include "vsm/modules.h"
#include "vsm_entrypoints.h"

namespace vsm {

GLuint *textureBindingSlotForUnit(GLuint unit, GLenum target); // context.mm

namespace gl {

// ---- buffers ----------------------------------------------------------------------------------------------------

void GenBuffers(GLsizei n, GLuint *buffers) {
    if (n < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGenBuffers: negative count");
    g.buffers.genBlock(n, buffers);
}

void DeleteBuffers(GLsizei n, const GLuint *buffers) {
    if (n < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glDeleteBuffers: negative count");
    for (GLsizei i = 0; i < n; i++) {
        GLuint name = buffers[i];
        if (!g.buffers.isReserved(name)) continue; // 0 and unknown names are silently ignored
        Buffer *b = g.buffers.get(name);
        // GL: a deleted buffer is unbound from the context's binding points and from the *current* vertex array.
        // Other vertex arrays keep their reference (shared_ptr) and the storage with it.
        for (GLuint *slot : {&g.arrayBuffer, &g.uniformBuffer, &g.copyReadBuffer, &g.copyWriteBuffer, &g.pixelPackBuffer,
                             &g.pixelUnpackBuffer, &g.shaderStorageBuffer, &g.textureBuffer, &g.transformFeedbackBuffer, &g.drawIndirectBuffer})
            if (*slot == name) *slot = 0;
        for (auto &ib : g.uniformBufferBindings)
            if (ib.buffer == name) { ib = IndexedBufferBinding(); g.dirty |= DIRTY_UNIFORM_BUFFERS; }
        for (auto &ib : g.shaderStorageBindings)
            if (ib.buffer == name) { ib = IndexedBufferBinding(); g.dirty |= DIRTY_UNIFORM_BUFFERS; }
        if (b) {
            VertexArray *vao = g.vertexArrayPtr;
            if (vao->elementBuffer.get() == b) { vao->elementBuffer.reset(); g.dirty |= DIRTY_VAO; }
            for (auto &a : vao->attribs)
                if (a.buffer.get() == b) { a.buffer.reset(); g.dirty |= DIRTY_VAO; }
            hooks::bufferDeleted(b);
        }
        g.buffers.remove(name);
    }
}

void BindBuffer(GLenum target, GLuint buffer) {
    Buffer *b = nullptr;
    if (buffer) {
        b = g.buffers.getOrCreate(buffer);
        if (!b) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBindBuffer: name was not returned by glGenBuffers");
    }
    if (target == GL_ELEMENT_ARRAY_BUFFER) {
        VertexArray *vao = g.vertexArrayPtr;
        if (vao->elementBuffer.get() != b) {
            vao->elementBuffer = g.buffers.ref(buffer);
            if (b) b->everBoundAsIndex = true;
        }
        return;
    }
    GLuint *slot = bufferBindingSlot(target);
    if (!slot) return VSM_GL_ERROR(GL_INVALID_ENUM, "glBindBuffer: unknown target");
    *slot = buffer;
}

void BindBufferBase(GLenum target, GLuint index, GLuint buffer) {
    IndexedBufferBinding *table;
    GLuint limit;
    if (target == GL_UNIFORM_BUFFER) { table = g.uniformBufferBindings; limit = kMaxUniformBufferBindings; }
    else if (target == GL_SHADER_STORAGE_BUFFER) { table = g.shaderStorageBindings; limit = kMaxShaderStorageBindings; }
    else return VSM_GL_ERROR(GL_INVALID_ENUM, "glBindBufferBase: target must be GL_UNIFORM_BUFFER or GL_SHADER_STORAGE_BUFFER");
    if (index >= limit) return VSM_GL_ERROR(GL_INVALID_VALUE, "glBindBufferBase: index out of range");
    if (buffer && !g.buffers.getOrCreate(buffer)) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBindBufferBase: name was not returned by glGenBuffers");
    *bufferBindingSlot(target) = buffer; // the indexed call also sets the generic binding
    IndexedBufferBinding &ib = table[index];
    if (ib.buffer != buffer || ib.offset != 0 || ib.size != 0) {
        ib.buffer = buffer; ib.offset = 0; ib.size = 0;
        g.dirty |= DIRTY_UNIFORM_BUFFERS;
    }
}

// ---- vertex arrays ----------------------------------------------------------------------------------------------

void GenVertexArrays(GLsizei n, GLuint *arrays) {
    if (n < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGenVertexArrays: negative count");
    g.vertexArrays.genBlock(n, arrays);
}

void DeleteVertexArrays(GLsizei n, const GLuint *arrays) {
    if (n < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glDeleteVertexArrays: negative count");
    for (GLsizei i = 0; i < n; i++) {
        GLuint name = arrays[i];
        if (!g.vertexArrays.isReserved(name)) continue;
        if (VertexArray *v = g.vertexArrays.get(name)) hooks::vertexArrayDeleted(v);
        if (g.vertexArray == name) {
            g.vertexArray = 0;
            g.vertexArrayPtr = &g.defaultVertexArray;
            g.dirty |= DIRTY_VAO;
        }
        g.vertexArrays.remove(name);
    }
}

void BindVertexArray(GLuint array) {
    if (array == g.vertexArray) return;
    VertexArray *v = &g.defaultVertexArray;
    if (array) {
        v = g.vertexArrays.getOrCreate(array);
        if (!v) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBindVertexArray: name was not returned by glGenVertexArrays");
    }
    g.vertexArray = array;
    g.vertexArrayPtr = v;
    g.dirty |= DIRTY_VAO;
}

void EnableVertexAttribArray(GLuint index) {
    if (index >= (GLuint)kMaxVertexAttribs) return VSM_GL_ERROR(GL_INVALID_VALUE, "glEnableVertexAttribArray: index out of range");
    VertexArray *v = g.vertexArrayPtr;
    if (v->attribs[index].enabled) return;
    v->attribs[index].enabled = true;
    v->enabledMask |= 1u << index;
    v->layoutVersion++;
    g.dirty |= DIRTY_VAO;
}

// Errors as Apple's GL 4.1: size GL_BGRA only with glVertexAttribPointer,
// normalised, of GL_UNSIGNED_BYTE or a 2_10_10_10 type (else GL_INVALID_VALUE); GL_UNSIGNED_INT_10F_11F_11F_REV
// is not a vertex type in GL 4.1 (GL_INVALID_ENUM).
static void attribPointer(GLuint index, GLint size, GLenum type, bool normalized, bool integer, GLsizei stride, const GLvoid *pointer, const char *fn,
                          bool isLong = false) {
    if (index >= (GLuint)kMaxVertexAttribs) return VSM_GL_ERROR(GL_INVALID_VALUE, "glVertexAttrib*Pointer: index out of range");
    const bool bgra = size == GL_BGRA;
    if ((size < 1 || size > 4) && !bgra) return VSM_GL_ERROR(GL_INVALID_VALUE, "glVertexAttrib*Pointer: size must be 1..4 or GL_BGRA");
    if (stride < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glVertexAttrib*Pointer: negative stride");
    if (!glTypeSize(type) || type == GL_UNSIGNED_INT_10F_11F_11F_REV) return VSM_GL_ERROR(GL_INVALID_ENUM, "glVertexAttrib*Pointer: unknown type");
    if (bgra) {
        if (integer || isLong) return VSM_GL_ERROR(GL_INVALID_VALUE, "glVertexAttribIPointer / LPointer: size GL_BGRA");
        if (type != GL_UNSIGNED_BYTE && type != GL_INT_2_10_10_10_REV && type != GL_UNSIGNED_INT_2_10_10_10_REV)
            return VSM_GL_ERROR(GL_INVALID_VALUE, "glVertexAttribPointer: size GL_BGRA needs GL_UNSIGNED_BYTE or a 2_10_10_10 type");
        if (!normalized) return VSM_GL_ERROR(GL_INVALID_VALUE, "glVertexAttribPointer: size GL_BGRA needs normalized GL_TRUE");
        size = 4;
    }
    if ((type == GL_INT_2_10_10_10_REV || type == GL_UNSIGNED_INT_2_10_10_10_REV) && size != 4)
        return VSM_GL_ERROR(GL_INVALID_OPERATION, "glVertexAttribPointer: packed types need size 4");
    // Core profile: client-side arrays do not exist. A non-null pointer with no ARRAY_BUFFER bound is an error.
    if (!g.arrayBuffer && pointer) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glVertexAttrib*Pointer: no GL_ARRAY_BUFFER bound");
    VertexArray *v = g.vertexArrayPtr;
    VertexAttrib &a = v->attribs[index];
    if (a.size != size || a.type != type || a.normalized != normalized || a.integer != integer || a.stride != stride || a.bgra != bgra ||
        a.isLong != isLong) {
        a.size = size; a.type = type; a.normalized = normalized; a.integer = integer; a.stride = stride; a.bgra = bgra; a.isLong = isLong;
        v->layoutVersion++;
    }
    a.offset = (uintptr_t)pointer;
    a.buffer = g.buffers.ref(g.arrayBuffer);
    g.dirty |= DIRTY_VAO;
}

void VertexAttribPointer(GLuint index, GLint size, GLenum type, GLboolean normalized, GLsizei stride, const GLvoid *pointer) {
    attribPointer(index, size, type, normalized != 0, false, stride, pointer, "glVertexAttribPointer");
}

void VertexAttribIPointer(GLuint index, GLint size, GLenum type, GLsizei stride, const GLvoid *pointer) {
    switch (type) {
    case GL_BYTE: case GL_UNSIGNED_BYTE: case GL_SHORT: case GL_UNSIGNED_SHORT: case GL_INT: case GL_UNSIGNED_INT: break;
    default: return VSM_GL_ERROR(GL_INVALID_ENUM, "glVertexAttribIPointer: type must be an integer type");
    }
    attribPointer(index, size, type, false, true, stride, pointer, "glVertexAttribIPointer");
}

// double vertex inputs. The translator declares them float (Metal has no doubles); the data is converted to
// float as Apple's GL does (it, too, gives the shader float precision: probe vfmt.out).
void VertexAttribLPointer(GLuint index, GLint size, GLenum type, GLsizei stride, const GLvoid *pointer) {
    if (type != GL_DOUBLE) return VSM_GL_ERROR(GL_INVALID_ENUM, "glVertexAttribLPointer: type must be GL_DOUBLE");
    attribPointer(index, size, type, false, false, stride, pointer, "glVertexAttribLPointer", true);
}

void VertexAttribDivisor(GLuint index, GLuint divisor) {
    if (index >= (GLuint)kMaxVertexAttribs) return VSM_GL_ERROR(GL_INVALID_VALUE, "glVertexAttribDivisor: index out of range");
    VertexArray *v = g.vertexArrayPtr;
    if (v->attribs[index].divisor == divisor) return;
    v->attribs[index].divisor = divisor;
    v->layoutVersion++;
    g.dirty |= DIRTY_VAO;
}

// ---- textures and samplers --------------------------------------------------------------------------------------

void GenTextures(GLsizei n, GLuint *textures) {
    if (n < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGenTextures: negative count");
    g.textures.genBlock(n, textures);
}

static void detachTexture(Framebuffer *f, Texture *t) {
    if (!f || f->isDefault) return;
    bool changed = false;
    for (auto &a : f->color)
        if (a.texture.get() == t) { a = Attachment(); changed = true; }
    if (f->depth.texture.get() == t) { f->depth = Attachment(); changed = true; }
    if (f->stencil.texture.get() == t) { f->stencil = Attachment(); changed = true; }
    if (changed) { f->version++; g.dirty |= DIRTY_FRAMEBUFFER; }
}

void DeleteTextures(GLsizei n, const GLuint *textures) {
    if (n < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glDeleteTextures: negative count");
    for (GLsizei i = 0; i < n; i++) {
        GLuint name = textures[i];
        if (!g.textures.isReserved(name)) continue;
        Texture *t = g.textures.get(name);
        for (auto &u : g.units)
            for (GLuint *slot : {&u.tex2D, &u.texCube, &u.tex2DArray, &u.tex3D, &u.tex1D, &u.tex1DArray, &u.texRect, &u.texCubeArray,
                                 &u.texBuffer, &u.tex2DMS, &u.tex2DMSArray})
                if (*slot == name) { *slot = 0; g.dirty |= DIRTY_TEXTURES; }
        if (t) {
            // GL: detached from the currently bound framebuffers only; other framebuffers keep it alive.
            detachTexture(g.framebuffers.get(g.drawFramebuffer), t);
            if (g.readFramebuffer != g.drawFramebuffer) detachTexture(g.framebuffers.get(g.readFramebuffer), t);
            hooks::textureDeleted(t);
        }
        g.textures.remove(name);
    }
}

void ActiveTexture(GLenum texture) {
    if (texture < GL_TEXTURE0 || texture >= GL_TEXTURE0 + (GLenum)kMaxTextureUnits) return VSM_GL_ERROR(GL_INVALID_ENUM, "glActiveTexture: unit out of range");
    g.activeTexture = texture - GL_TEXTURE0;
}

void BindTexture(GLenum target, GLuint texture) {
    GLuint *slot;
    switch (target) { // hot: no helper call for the common case
    case GL_TEXTURE_2D: slot = &g.units[g.activeTexture].tex2D; break;
    case GL_TEXTURE_CUBE_MAP: slot = &g.units[g.activeTexture].texCube; break;
    case GL_TEXTURE_2D_ARRAY: slot = &g.units[g.activeTexture].tex2DArray; break;
    case GL_TEXTURE_3D: slot = &g.units[g.activeTexture].tex3D; break;
    default:
        // The other GL 4.1 targets (1D, 1D array, rectangle, cube array, buffer, multisample) are accepted and
        // recorded exactly as Apple's GL does; nothing can give them storage yet (M2 refuses their uploads).
        slot = textureBindingSlotForUnit(g.activeTexture, target);
        if (!slot) return VSM_GL_ERROR(GL_INVALID_ENUM, "glBindTexture: unknown target");
        if (texture) VSM_LOG_ONCE(LOG_WARN, "glBindTexture: target 0x%04X is bound but not supported for storage or sampling by this backend", target);
    }
    if (*slot == texture) return;
    if (texture) {
        Texture *t = g.textures.getOrCreate(texture);
        if (!t) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBindTexture: name was not returned by glGenTextures");
        if (!t->target) {
            t->target = target;
            if (target == GL_TEXTURE_CUBE_MAP) t->depth = 6;
        } else if (t->target != target) {
            return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBindTexture: texture was created with a different target");
        }
    }
    *slot = texture;
    g.dirty |= DIRTY_TEXTURES;
}

void GenSamplers(GLsizei count, GLuint *samplers) {
    if (count < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGenSamplers: negative count");
    // A sampler object exists as soon as it is generated (glSamplerParameter needs no bind).
    g.samplers.genBlock(count, samplers);
    for (GLsizei i = 0; i < count; i++) g.samplers.getOrCreate(samplers[i]);
}

void DeleteSamplers(GLsizei count, const GLuint *samplers) {
    if (count < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glDeleteSamplers: negative count");
    for (GLsizei i = 0; i < count; i++) {
        GLuint name = samplers[i];
        if (!g.samplers.isReserved(name)) continue;
        for (auto &u : g.units)
            if (u.sampler == name) { u.sampler = 0; g.dirty |= DIRTY_TEXTURES; }
        if (Sampler *s = g.samplers.get(name)) hooks::samplerDeleted(s);
        g.samplers.remove(name);
    }
}

void BindSampler(GLuint unit, GLuint sampler) {
    if (unit >= (GLuint)kMaxTextureUnits) return VSM_GL_ERROR(GL_INVALID_VALUE, "glBindSampler: unit out of range");
    if (g.units[unit].sampler == sampler) return;
    if (sampler && !g.samplers.get(sampler)) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBindSampler: not a sampler object");
    g.units[unit].sampler = sampler;
    g.dirty |= DIRTY_TEXTURES;
}

// ---- framebuffers -----------------------------------------------------------------------------------------------

void GenFramebuffers(GLsizei n, GLuint *framebuffers) {
    if (n < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGenFramebuffers: negative count");
    g.framebuffers.genBlock(n, framebuffers);
}

void DeleteFramebuffers(GLsizei n, const GLuint *framebuffers) {
    if (n < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glDeleteFramebuffers: negative count");
    for (GLsizei i = 0; i < n; i++) {
        GLuint name = framebuffers[i];
        if (!g.framebuffers.isReserved(name)) continue;
        if (Framebuffer *f = g.framebuffers.get(name)) hooks::framebufferDeleted(f);
        // GL: deleting a bound framebuffer binds the default framebuffer in its place.
        if (g.drawFramebuffer == name) { g.drawFramebuffer = 0; g.dirty |= DIRTY_FRAMEBUFFER; }
        if (g.readFramebuffer == name) g.readFramebuffer = 0;
        g.framebuffers.remove(name);
    }
}

void BindFramebuffer(GLenum target, GLuint framebuffer) {
    if (target != GL_FRAMEBUFFER && target != GL_DRAW_FRAMEBUFFER && target != GL_READ_FRAMEBUFFER)
        return VSM_GL_ERROR(GL_INVALID_ENUM, "glBindFramebuffer: unknown target");
    if (framebuffer && !g.framebuffers.getOrCreate(framebuffer))
        return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBindFramebuffer: name was not returned by glGenFramebuffers");
    if (target != GL_READ_FRAMEBUFFER && g.drawFramebuffer != framebuffer) {
        g.drawFramebuffer = framebuffer;
        g.dirty |= DIRTY_FRAMEBUFFER;
    }
    if (target != GL_DRAW_FRAMEBUFFER) g.readFramebuffer = framebuffer;
}

// ---- renderbuffers ----------------------------------------------------------------------------------------------
// Names and the binding, answered as Apple's GL does. Storage (glRenderbufferStorage*, M2) and attachment
// (glFramebufferRenderbuffer, framebuffer.mm) arrived with the any-mod pass: a renderbuffer's storage is a texture
// object of its own (Renderbuffer::storage), created here at first need so that framebuffers attached to the
// renderbuffer before its storage was given see the storage M2 puts into that same object.

void GenRenderbuffers(GLsizei n, GLuint *renderbuffers) {
    if (n < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGenRenderbuffers: negative count");
    g.renderbuffers.genBlock(n, renderbuffers);
}

void DeleteRenderbuffers(GLsizei n, const GLuint *renderbuffers) {
    if (n < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glDeleteRenderbuffers: negative count");
    for (GLsizei i = 0; i < n; i++) {
        GLuint name = renderbuffers[i];
        if (!g.renderbuffers.isReserved(name)) continue;
        if (g.renderbuffer == name) g.renderbuffer = 0;
        if (Renderbuffer *rb = g.renderbuffers.get(name); rb && rb->storage) {
            // GL: detached from the currently bound framebuffers only (as textures).
            detachTexture(g.framebuffers.get(g.drawFramebuffer), rb->storage.get());
            if (g.readFramebuffer != g.drawFramebuffer) detachTexture(g.framebuffers.get(g.readFramebuffer), rb->storage.get());
            hooks::textureDeleted(rb->storage.get());
        }
        g.renderbuffers.remove(name);
    }
}

void BindRenderbuffer(GLenum target, GLuint renderbuffer) {
    if (target != GL_RENDERBUFFER) return VSM_GL_ERROR(GL_INVALID_ENUM, "glBindRenderbuffer: target must be GL_RENDERBUFFER");
    if (renderbuffer && !g.renderbuffers.getOrCreate(renderbuffer))
        return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBindRenderbuffer: name was not returned by glGenRenderbuffers");
    g.renderbuffer = renderbuffer;
}

GLboolean IsRenderbuffer(GLuint renderbuffer) { return g.renderbuffers.get(renderbuffer) ? GL_TRUE : GL_FALSE; }

// ---- queries ----------------------------------------------------------------------------------------------------

void GenQueries(GLsizei n, GLuint *ids) {
    if (n < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGenQueries: negative count");
    g.queries.genBlock(n, ids); // the object is created by glBeginQuery (M7: getOrCreate)
}

void DeleteQueries(GLsizei n, const GLuint *ids) {
    if (n < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glDeleteQueries: negative count");
    for (GLsizei i = 0; i < n; i++) {
        GLuint name = ids[i];
        if (!g.queries.isReserved(name)) continue;
        if (Query *q = g.queries.get(name)) {
            hooks::queryDeleted(q); // M7 ends it if it is active
            for (GLuint &a : g.activeQuery)
                if (a == name) a = 0;
        }
        g.queries.remove(name);
    }
}

// ---- program binding --------------------------------------------------------------------------------------------

void UseProgram(GLuint program) {
    if (program == g.program) return;
    Program *p = nullptr;
    if (program) {
        p = g.programs.get(program);
        if (!p) return VSM_GL_ERROR(g.shaders.get(program) ? GL_INVALID_OPERATION : GL_INVALID_VALUE, "glUseProgram: not a program object");
        if (!p->linked) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glUseProgram: program is not linked");
    }
    Program *old = g.programPtr;
    g.program = program;
    g.programPtr = p;
    g.dirty |= DIRTY_PROGRAM | DIRTY_TEXTURES | DIRTY_UNIFORM_BUFFERS;
    // GL: glDeleteProgram on the current program only flags it; it dies when it stops being current.
    if (old && old->deleteRequested) m4::onProgramUnbound(old);
}

} // namespace gl
} // namespace vsm
