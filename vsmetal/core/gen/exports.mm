// Generated from the list of GL functions the game and its mods call, and OpenTK's list of GL names.
#include <type_traits>
#include "vsm_entrypoints.h"
#include "vsm/log.h"
#include "vsmetal.h"

// Each exported symbol is vsm_<GL name> with the exact OpenGL prototype: OpenTK reaches it with a calli on the
// address vsm_get_proc_address returned, and the replayer through the same lookup.
#define VSM_SAME_AS_GL(name) static_assert(std::is_same<decltype(vsm_##name), decltype(::name)>::value, #name " differs from Apple's header")

extern "C" {
VSM_EXPORT void vsm_glActiveTexture(GLenum texture) { VSM_ENTER(vsm::EP_glActiveTexture); vsm::gl::ActiveTexture(texture); }
VSM_SAME_AS_GL(glActiveTexture);
VSM_EXPORT void vsm_glAttachShader(GLuint program, GLuint shader) { VSM_ENTER(vsm::EP_glAttachShader); vsm::gl::AttachShader(program, shader); }
VSM_SAME_AS_GL(glAttachShader);
VSM_EXPORT void vsm_glBeginQuery(GLenum target, GLuint id) { VSM_ENTER(vsm::EP_glBeginQuery); vsm::gl::BeginQuery(target, id); }
VSM_SAME_AS_GL(glBeginQuery);
VSM_EXPORT void vsm_glBindAttribLocation(GLuint program, GLuint index, const GLchar *name) { VSM_ENTER(vsm::EP_glBindAttribLocation); vsm::gl::BindAttribLocation(program, index, name); }
VSM_SAME_AS_GL(glBindAttribLocation);
VSM_EXPORT void vsm_glBindBuffer(GLenum target, GLuint buffer) { VSM_ENTER(vsm::EP_glBindBuffer); vsm::gl::BindBuffer(target, buffer); }
VSM_SAME_AS_GL(glBindBuffer);
VSM_EXPORT void vsm_glBindBufferBase(GLenum target, GLuint index, GLuint buffer) { VSM_ENTER(vsm::EP_glBindBufferBase); vsm::gl::BindBufferBase(target, index, buffer); }
VSM_SAME_AS_GL(glBindBufferBase);
VSM_EXPORT void vsm_glBindBufferRange(GLenum target, GLuint index, GLuint buffer, GLintptr offset, GLsizeiptr size) { VSM_ENTER(vsm::EP_glBindBufferRange); vsm::gl::BindBufferRange(target, index, buffer, offset, size); }
VSM_SAME_AS_GL(glBindBufferRange);
VSM_EXPORT void vsm_glBindFragDataLocation(GLuint program, GLuint color, const GLchar *name) { VSM_ENTER(vsm::EP_glBindFragDataLocation); vsm::gl::BindFragDataLocation(program, color, name); }
VSM_SAME_AS_GL(glBindFragDataLocation);
VSM_EXPORT void vsm_glBindFragDataLocationIndexed(GLuint program, GLuint colorNumber, GLuint index, const GLchar *name) { VSM_ENTER(vsm::EP_glBindFragDataLocationIndexed); vsm::gl::BindFragDataLocationIndexed(program, colorNumber, index, name); }
VSM_SAME_AS_GL(glBindFragDataLocationIndexed);
VSM_EXPORT void vsm_glBindFramebuffer(GLenum target, GLuint framebuffer) { VSM_ENTER(vsm::EP_glBindFramebuffer); vsm::gl::BindFramebuffer(target, framebuffer); }
VSM_SAME_AS_GL(glBindFramebuffer);
VSM_EXPORT void vsm_glBindRenderbuffer(GLenum target, GLuint renderbuffer) { VSM_ENTER(vsm::EP_glBindRenderbuffer); vsm::gl::BindRenderbuffer(target, renderbuffer); }
VSM_SAME_AS_GL(glBindRenderbuffer);
VSM_EXPORT void vsm_glBindSampler(GLuint unit, GLuint sampler) { VSM_ENTER(vsm::EP_glBindSampler); vsm::gl::BindSampler(unit, sampler); }
VSM_SAME_AS_GL(glBindSampler);
VSM_EXPORT void vsm_glBindTexture(GLenum target, GLuint texture) { VSM_ENTER(vsm::EP_glBindTexture); vsm::gl::BindTexture(target, texture); }
VSM_SAME_AS_GL(glBindTexture);
VSM_EXPORT void vsm_glBindVertexArray(GLuint array) { VSM_ENTER(vsm::EP_glBindVertexArray); vsm::gl::BindVertexArray(array); }
VSM_SAME_AS_GL(glBindVertexArray);
VSM_EXPORT void vsm_glBlendColor(GLfloat red, GLfloat green, GLfloat blue, GLfloat alpha) { VSM_ENTER(vsm::EP_glBlendColor); vsm::gl::BlendColor(red, green, blue, alpha); }
VSM_SAME_AS_GL(glBlendColor);
VSM_EXPORT void vsm_glBlendEquation(GLenum mode) { VSM_ENTER(vsm::EP_glBlendEquation); vsm::gl::BlendEquation(mode); }
VSM_SAME_AS_GL(glBlendEquation);
VSM_EXPORT void vsm_glBlendEquationSeparate(GLenum modeRGB, GLenum modeAlpha) { VSM_ENTER(vsm::EP_glBlendEquationSeparate); vsm::gl::BlendEquationSeparate(modeRGB, modeAlpha); }
VSM_SAME_AS_GL(glBlendEquationSeparate);
VSM_EXPORT void vsm_glBlendEquationSeparatei(GLuint buf, GLenum modeRGB, GLenum modeAlpha) { VSM_ENTER(vsm::EP_glBlendEquationSeparatei); vsm::gl::BlendEquationSeparatei(buf, modeRGB, modeAlpha); }
VSM_SAME_AS_GL(glBlendEquationSeparatei);
VSM_EXPORT void vsm_glBlendEquationi(GLuint buf, GLenum mode) { VSM_ENTER(vsm::EP_glBlendEquationi); vsm::gl::BlendEquationi(buf, mode); }
VSM_SAME_AS_GL(glBlendEquationi);
VSM_EXPORT void vsm_glBlendFunc(GLenum sfactor, GLenum dfactor) { VSM_ENTER(vsm::EP_glBlendFunc); vsm::gl::BlendFunc(sfactor, dfactor); }
VSM_SAME_AS_GL(glBlendFunc);
VSM_EXPORT void vsm_glBlendFuncSeparate(GLenum sfactorRGB, GLenum dfactorRGB, GLenum sfactorAlpha, GLenum dfactorAlpha) { VSM_ENTER(vsm::EP_glBlendFuncSeparate); vsm::gl::BlendFuncSeparate(sfactorRGB, dfactorRGB, sfactorAlpha, dfactorAlpha); }
VSM_SAME_AS_GL(glBlendFuncSeparate);
VSM_EXPORT void vsm_glBlendFuncSeparatei(GLuint buf, GLenum srcRGB, GLenum dstRGB, GLenum srcAlpha, GLenum dstAlpha) { VSM_ENTER(vsm::EP_glBlendFuncSeparatei); vsm::gl::BlendFuncSeparatei(buf, srcRGB, dstRGB, srcAlpha, dstAlpha); }
VSM_SAME_AS_GL(glBlendFuncSeparatei);
VSM_EXPORT void vsm_glBlendFunci(GLuint buf, GLenum src, GLenum dst) { VSM_ENTER(vsm::EP_glBlendFunci); vsm::gl::BlendFunci(buf, src, dst); }
VSM_SAME_AS_GL(glBlendFunci);
VSM_EXPORT void vsm_glBlitFramebuffer(GLint srcX0, GLint srcY0, GLint srcX1, GLint srcY1, GLint dstX0, GLint dstY0, GLint dstX1, GLint dstY1, GLbitfield mask, GLenum filter) { VSM_ENTER(vsm::EP_glBlitFramebuffer); vsm::gl::BlitFramebuffer(srcX0, srcY0, srcX1, srcY1, dstX0, dstY0, dstX1, dstY1, mask, filter); }
VSM_SAME_AS_GL(glBlitFramebuffer);
VSM_EXPORT void vsm_glBufferData(GLenum target, GLsizeiptr size, const GLvoid *data, GLenum usage) { VSM_ENTER(vsm::EP_glBufferData); vsm::gl::BufferData(target, size, data, usage); }
VSM_SAME_AS_GL(glBufferData);
VSM_EXPORT void vsm_glBufferStorage(GLenum target, GLsizeiptr size, const GLvoid *data, GLbitfield flags) { VSM_ENTER(vsm::EP_glBufferStorage); vsm::gl::BufferStorage(target, size, data, flags); }
VSM_EXPORT void vsm_glBufferSubData(GLenum target, GLintptr offset, GLsizeiptr size, const GLvoid *data) { VSM_ENTER(vsm::EP_glBufferSubData); vsm::gl::BufferSubData(target, offset, size, data); }
VSM_SAME_AS_GL(glBufferSubData);
VSM_EXPORT GLenum vsm_glCheckFramebufferStatusEXT(GLenum target) { VSM_ENTER_R(vsm::EP_glCheckFramebufferStatusEXT, 0); return vsm::gl::CheckFramebufferStatusEXT(target); }
VSM_EXPORT void vsm_glClampColor(GLenum target, GLenum clamp) { VSM_ENTER(vsm::EP_glClampColor); vsm::gl::ClampColor(target, clamp); }
VSM_SAME_AS_GL(glClampColor);
VSM_EXPORT void vsm_glClear(GLbitfield mask) { VSM_ENTER(vsm::EP_glClear); vsm::gl::Clear(mask); }
VSM_SAME_AS_GL(glClear);
VSM_EXPORT void vsm_glClearBufferfi(GLenum buffer, GLint drawbuffer, GLfloat depth, GLint stencil) { VSM_ENTER(vsm::EP_glClearBufferfi); vsm::gl::ClearBufferfi(buffer, drawbuffer, depth, stencil); }
VSM_SAME_AS_GL(glClearBufferfi);
VSM_EXPORT void vsm_glClearBufferfv(GLenum buffer, GLint drawbuffer, const GLfloat *value) { VSM_ENTER(vsm::EP_glClearBufferfv); vsm::gl::ClearBufferfv(buffer, drawbuffer, value); }
VSM_SAME_AS_GL(glClearBufferfv);
VSM_EXPORT void vsm_glClearBufferiv(GLenum buffer, GLint drawbuffer, const GLint *value) { VSM_ENTER(vsm::EP_glClearBufferiv); vsm::gl::ClearBufferiv(buffer, drawbuffer, value); }
VSM_SAME_AS_GL(glClearBufferiv);
VSM_EXPORT void vsm_glClearBufferuiv(GLenum buffer, GLint drawbuffer, const GLuint *value) { VSM_ENTER(vsm::EP_glClearBufferuiv); vsm::gl::ClearBufferuiv(buffer, drawbuffer, value); }
VSM_SAME_AS_GL(glClearBufferuiv);
VSM_EXPORT void vsm_glClearColor(GLfloat red, GLfloat green, GLfloat blue, GLfloat alpha) { VSM_ENTER(vsm::EP_glClearColor); vsm::gl::ClearColor(red, green, blue, alpha); }
VSM_SAME_AS_GL(glClearColor);
VSM_EXPORT void vsm_glClearDepth(GLclampd depth) { VSM_ENTER(vsm::EP_glClearDepth); vsm::gl::ClearDepth(depth); }
VSM_SAME_AS_GL(glClearDepth);
VSM_EXPORT void vsm_glClearDepthf(GLclampf d) { VSM_ENTER(vsm::EP_glClearDepthf); vsm::gl::ClearDepthf(d); }
VSM_SAME_AS_GL(glClearDepthf);
VSM_EXPORT void vsm_glClearStencil(GLint s) { VSM_ENTER(vsm::EP_glClearStencil); vsm::gl::ClearStencil(s); }
VSM_SAME_AS_GL(glClearStencil);
VSM_EXPORT GLenum vsm_glClientWaitSync(GLsync sync, GLbitfield flags, GLuint64 timeout) { VSM_ENTER_R(vsm::EP_glClientWaitSync, 0); return vsm::gl::ClientWaitSync(sync, flags, timeout); }
VSM_SAME_AS_GL(glClientWaitSync);
VSM_EXPORT void vsm_glColorMask(GLboolean red, GLboolean green, GLboolean blue, GLboolean alpha) { VSM_ENTER(vsm::EP_glColorMask); vsm::gl::ColorMask(red, green, blue, alpha); }
VSM_SAME_AS_GL(glColorMask);
VSM_EXPORT void vsm_glColorMaski(GLuint index, GLboolean r, GLboolean g, GLboolean b, GLboolean a) { VSM_ENTER(vsm::EP_glColorMaski); vsm::gl::ColorMaski(index, r, g, b, a); }
VSM_SAME_AS_GL(glColorMaski);
VSM_EXPORT void vsm_glCompileShader(GLuint shader) { VSM_ENTER(vsm::EP_glCompileShader); vsm::gl::CompileShader(shader); }
VSM_SAME_AS_GL(glCompileShader);
VSM_EXPORT void vsm_glCopyBufferSubData(GLenum readTarget, GLenum writeTarget, GLintptr readOffset, GLintptr writeOffset, GLsizeiptr size) { VSM_ENTER(vsm::EP_glCopyBufferSubData); vsm::gl::CopyBufferSubData(readTarget, writeTarget, readOffset, writeOffset, size); }
VSM_SAME_AS_GL(glCopyBufferSubData);
VSM_EXPORT void vsm_glCopyTexImage2D(GLenum target, GLint level, GLenum internalformat, GLint x, GLint y, GLsizei width, GLsizei height, GLint border) { VSM_ENTER(vsm::EP_glCopyTexImage2D); vsm::gl::CopyTexImage2D(target, level, internalformat, x, y, width, height, border); }
VSM_SAME_AS_GL(glCopyTexImage2D);
VSM_EXPORT void vsm_glCopyTexSubImage2D(GLenum target, GLint level, GLint xoffset, GLint yoffset, GLint x, GLint y, GLsizei width, GLsizei height) { VSM_ENTER(vsm::EP_glCopyTexSubImage2D); vsm::gl::CopyTexSubImage2D(target, level, xoffset, yoffset, x, y, width, height); }
VSM_SAME_AS_GL(glCopyTexSubImage2D);
VSM_EXPORT void vsm_glCopyTexSubImage3D(GLenum target, GLint level, GLint xoffset, GLint yoffset, GLint zoffset, GLint x, GLint y, GLsizei width, GLsizei height) { VSM_ENTER(vsm::EP_glCopyTexSubImage3D); vsm::gl::CopyTexSubImage3D(target, level, xoffset, yoffset, zoffset, x, y, width, height); }
VSM_SAME_AS_GL(glCopyTexSubImage3D);
VSM_EXPORT GLuint vsm_glCreateProgram(void) { VSM_ENTER_R(vsm::EP_glCreateProgram, 0); return vsm::gl::CreateProgram(); }
VSM_SAME_AS_GL(glCreateProgram);
VSM_EXPORT GLuint vsm_glCreateShader(GLenum type) { VSM_ENTER_R(vsm::EP_glCreateShader, 0); return vsm::gl::CreateShader(type); }
VSM_SAME_AS_GL(glCreateShader);
VSM_EXPORT void vsm_glCullFace(GLenum mode) { VSM_ENTER(vsm::EP_glCullFace); vsm::gl::CullFace(mode); }
VSM_SAME_AS_GL(glCullFace);
VSM_EXPORT void vsm_glDebugMessageCallback(VSMDEBUGPROC callback, const GLvoid *userParam) { VSM_ENTER(vsm::EP_glDebugMessageCallback); vsm::gl::DebugMessageCallback(callback, userParam); }
VSM_EXPORT void vsm_glDeleteBuffers(GLsizei n, const GLuint *buffers) { VSM_ENTER(vsm::EP_glDeleteBuffers); vsm::gl::DeleteBuffers(n, buffers); }
VSM_SAME_AS_GL(glDeleteBuffers);
VSM_EXPORT void vsm_glDeleteFramebuffers(GLsizei n, const GLuint *framebuffers) { VSM_ENTER(vsm::EP_glDeleteFramebuffers); vsm::gl::DeleteFramebuffers(n, framebuffers); }
VSM_SAME_AS_GL(glDeleteFramebuffers);
VSM_EXPORT void vsm_glDeleteProgram(GLuint program) { VSM_ENTER(vsm::EP_glDeleteProgram); vsm::gl::DeleteProgram(program); }
VSM_SAME_AS_GL(glDeleteProgram);
VSM_EXPORT void vsm_glDeleteQueries(GLsizei n, const GLuint *ids) { VSM_ENTER(vsm::EP_glDeleteQueries); vsm::gl::DeleteQueries(n, ids); }
VSM_SAME_AS_GL(glDeleteQueries);
VSM_EXPORT void vsm_glDeleteRenderbuffers(GLsizei n, const GLuint *renderbuffers) { VSM_ENTER(vsm::EP_glDeleteRenderbuffers); vsm::gl::DeleteRenderbuffers(n, renderbuffers); }
VSM_SAME_AS_GL(glDeleteRenderbuffers);
VSM_EXPORT void vsm_glDeleteSamplers(GLsizei count, const GLuint *samplers) { VSM_ENTER(vsm::EP_glDeleteSamplers); vsm::gl::DeleteSamplers(count, samplers); }
VSM_SAME_AS_GL(glDeleteSamplers);
VSM_EXPORT void vsm_glDeleteShader(GLuint shader) { VSM_ENTER(vsm::EP_glDeleteShader); vsm::gl::DeleteShader(shader); }
VSM_SAME_AS_GL(glDeleteShader);
VSM_EXPORT void vsm_glDeleteSync(GLsync sync) { VSM_ENTER(vsm::EP_glDeleteSync); vsm::gl::DeleteSync(sync); }
VSM_SAME_AS_GL(glDeleteSync);
VSM_EXPORT void vsm_glDeleteTextures(GLsizei n, const GLuint *textures) { VSM_ENTER(vsm::EP_glDeleteTextures); vsm::gl::DeleteTextures(n, textures); }
VSM_SAME_AS_GL(glDeleteTextures);
VSM_EXPORT void vsm_glDeleteVertexArrays(GLsizei n, const GLuint *arrays) { VSM_ENTER(vsm::EP_glDeleteVertexArrays); vsm::gl::DeleteVertexArrays(n, arrays); }
VSM_SAME_AS_GL(glDeleteVertexArrays);
VSM_EXPORT void vsm_glDepthFunc(GLenum func) { VSM_ENTER(vsm::EP_glDepthFunc); vsm::gl::DepthFunc(func); }
VSM_SAME_AS_GL(glDepthFunc);
VSM_EXPORT void vsm_glDepthMask(GLboolean flag) { VSM_ENTER(vsm::EP_glDepthMask); vsm::gl::DepthMask(flag); }
VSM_SAME_AS_GL(glDepthMask);
VSM_EXPORT void vsm_glDepthRange(GLclampd near, GLclampd far) { VSM_ENTER(vsm::EP_glDepthRange); vsm::gl::DepthRange(near, far); }
VSM_SAME_AS_GL(glDepthRange);
VSM_EXPORT void vsm_glDepthRangef(GLclampf n, GLclampf f) { VSM_ENTER(vsm::EP_glDepthRangef); vsm::gl::DepthRangef(n, f); }
VSM_SAME_AS_GL(glDepthRangef);
VSM_EXPORT void vsm_glDetachShader(GLuint program, GLuint shader) { VSM_ENTER(vsm::EP_glDetachShader); vsm::gl::DetachShader(program, shader); }
VSM_SAME_AS_GL(glDetachShader);
VSM_EXPORT void vsm_glDisable(GLenum cap) { VSM_ENTER(vsm::EP_glDisable); vsm::gl::Disable(cap); }
VSM_SAME_AS_GL(glDisable);
VSM_EXPORT void vsm_glDisableVertexAttribArray(GLuint index) { VSM_ENTER(vsm::EP_glDisableVertexAttribArray); vsm::gl::DisableVertexAttribArray(index); }
VSM_SAME_AS_GL(glDisableVertexAttribArray);
VSM_EXPORT void vsm_glDisablei(GLenum target, GLuint index) { VSM_ENTER(vsm::EP_glDisablei); vsm::gl::Disablei(target, index); }
VSM_SAME_AS_GL(glDisablei);
VSM_EXPORT void vsm_glDrawArrays(GLenum mode, GLint first, GLsizei count) { VSM_ENTER(vsm::EP_glDrawArrays); vsm::gl::DrawArrays(mode, first, count); }
VSM_SAME_AS_GL(glDrawArrays);
VSM_EXPORT void vsm_glDrawArraysIndirect(GLenum mode, const GLvoid *indirect) { VSM_ENTER(vsm::EP_glDrawArraysIndirect); vsm::gl::DrawArraysIndirect(mode, indirect); }
VSM_SAME_AS_GL(glDrawArraysIndirect);
VSM_EXPORT void vsm_glDrawArraysInstanced(GLenum mode, GLint first, GLsizei count, GLsizei instancecount) { VSM_ENTER(vsm::EP_glDrawArraysInstanced); vsm::gl::DrawArraysInstanced(mode, first, count, instancecount); }
VSM_SAME_AS_GL(glDrawArraysInstanced);
VSM_EXPORT void vsm_glDrawBuffer(GLenum mode) { VSM_ENTER(vsm::EP_glDrawBuffer); vsm::gl::DrawBuffer(mode); }
VSM_SAME_AS_GL(glDrawBuffer);
VSM_EXPORT void vsm_glDrawBuffers(GLsizei n, const GLenum *bufs) { VSM_ENTER(vsm::EP_glDrawBuffers); vsm::gl::DrawBuffers(n, bufs); }
VSM_SAME_AS_GL(glDrawBuffers);
VSM_EXPORT void vsm_glDrawElements(GLenum mode, GLsizei count, GLenum type, const GLvoid *indices) { VSM_ENTER(vsm::EP_glDrawElements); vsm::gl::DrawElements(mode, count, type, indices); }
VSM_SAME_AS_GL(glDrawElements);
VSM_EXPORT void vsm_glDrawElementsBaseVertex(GLenum mode, GLsizei count, GLenum type, const GLvoid *indices, GLint basevertex) { VSM_ENTER(vsm::EP_glDrawElementsBaseVertex); vsm::gl::DrawElementsBaseVertex(mode, count, type, indices, basevertex); }
VSM_SAME_AS_GL(glDrawElementsBaseVertex);
VSM_EXPORT void vsm_glDrawElementsIndirect(GLenum mode, GLenum type, const GLvoid *indirect) { VSM_ENTER(vsm::EP_glDrawElementsIndirect); vsm::gl::DrawElementsIndirect(mode, type, indirect); }
VSM_SAME_AS_GL(glDrawElementsIndirect);
VSM_EXPORT void vsm_glDrawElementsInstanced(GLenum mode, GLsizei count, GLenum type, const GLvoid *indices, GLsizei instancecount) { VSM_ENTER(vsm::EP_glDrawElementsInstanced); vsm::gl::DrawElementsInstanced(mode, count, type, indices, instancecount); }
VSM_SAME_AS_GL(glDrawElementsInstanced);
VSM_EXPORT void vsm_glDrawElementsInstancedBaseVertex(GLenum mode, GLsizei count, GLenum type, const GLvoid *indices, GLsizei instancecount, GLint basevertex) { VSM_ENTER(vsm::EP_glDrawElementsInstancedBaseVertex); vsm::gl::DrawElementsInstancedBaseVertex(mode, count, type, indices, instancecount, basevertex); }
VSM_SAME_AS_GL(glDrawElementsInstancedBaseVertex);
VSM_EXPORT void vsm_glDrawRangeElements(GLenum mode, GLuint start, GLuint end, GLsizei count, GLenum type, const GLvoid *indices) { VSM_ENTER(vsm::EP_glDrawRangeElements); vsm::gl::DrawRangeElements(mode, start, end, count, type, indices); }
VSM_SAME_AS_GL(glDrawRangeElements);
VSM_EXPORT void vsm_glDrawRangeElementsBaseVertex(GLenum mode, GLuint start, GLuint end, GLsizei count, GLenum type, const GLvoid *indices, GLint basevertex) { VSM_ENTER(vsm::EP_glDrawRangeElementsBaseVertex); vsm::gl::DrawRangeElementsBaseVertex(mode, start, end, count, type, indices, basevertex); }
VSM_SAME_AS_GL(glDrawRangeElementsBaseVertex);
VSM_EXPORT void vsm_glEnable(GLenum cap) { VSM_ENTER(vsm::EP_glEnable); vsm::gl::Enable(cap); }
VSM_SAME_AS_GL(glEnable);
VSM_EXPORT void vsm_glEnableVertexAttribArray(GLuint index) { VSM_ENTER(vsm::EP_glEnableVertexAttribArray); vsm::gl::EnableVertexAttribArray(index); }
VSM_SAME_AS_GL(glEnableVertexAttribArray);
VSM_EXPORT void vsm_glEnablei(GLenum target, GLuint index) { VSM_ENTER(vsm::EP_glEnablei); vsm::gl::Enablei(target, index); }
VSM_SAME_AS_GL(glEnablei);
VSM_EXPORT void vsm_glEndQuery(GLenum target) { VSM_ENTER(vsm::EP_glEndQuery); vsm::gl::EndQuery(target); }
VSM_SAME_AS_GL(glEndQuery);
VSM_EXPORT GLsync vsm_glFenceSync(GLenum condition, GLbitfield flags) { VSM_ENTER_R(vsm::EP_glFenceSync, 0); return vsm::gl::FenceSync(condition, flags); }
VSM_SAME_AS_GL(glFenceSync);
VSM_EXPORT void vsm_glFinish(void) { VSM_ENTER(vsm::EP_glFinish); vsm::gl::Finish(); }
VSM_SAME_AS_GL(glFinish);
VSM_EXPORT void vsm_glFlush(void) { VSM_ENTER(vsm::EP_glFlush); vsm::gl::Flush(); }
VSM_SAME_AS_GL(glFlush);
VSM_EXPORT void vsm_glFlushMappedBufferRange(GLenum target, GLintptr offset, GLsizeiptr length) { VSM_ENTER(vsm::EP_glFlushMappedBufferRange); vsm::gl::FlushMappedBufferRange(target, offset, length); }
VSM_SAME_AS_GL(glFlushMappedBufferRange);
VSM_EXPORT void vsm_glFramebufferRenderbuffer(GLenum target, GLenum attachment, GLenum renderbuffertarget, GLuint renderbuffer) { VSM_ENTER(vsm::EP_glFramebufferRenderbuffer); vsm::gl::FramebufferRenderbuffer(target, attachment, renderbuffertarget, renderbuffer); }
VSM_SAME_AS_GL(glFramebufferRenderbuffer);
VSM_EXPORT void vsm_glFramebufferTexture(GLenum target, GLenum attachment, GLuint texture, GLint level) { VSM_ENTER(vsm::EP_glFramebufferTexture); vsm::gl::FramebufferTexture(target, attachment, texture, level); }
VSM_SAME_AS_GL(glFramebufferTexture);
VSM_EXPORT void vsm_glFramebufferTexture2D(GLenum target, GLenum attachment, GLenum textarget, GLuint texture, GLint level) { VSM_ENTER(vsm::EP_glFramebufferTexture2D); vsm::gl::FramebufferTexture2D(target, attachment, textarget, texture, level); }
VSM_SAME_AS_GL(glFramebufferTexture2D);
VSM_EXPORT void vsm_glFramebufferTexture3D(GLenum target, GLenum attachment, GLenum textarget, GLuint texture, GLint level, GLint zoffset) { VSM_ENTER(vsm::EP_glFramebufferTexture3D); vsm::gl::FramebufferTexture3D(target, attachment, textarget, texture, level, zoffset); }
VSM_SAME_AS_GL(glFramebufferTexture3D);
VSM_EXPORT void vsm_glFramebufferTextureLayer(GLenum target, GLenum attachment, GLuint texture, GLint level, GLint layer) { VSM_ENTER(vsm::EP_glFramebufferTextureLayer); vsm::gl::FramebufferTextureLayer(target, attachment, texture, level, layer); }
VSM_SAME_AS_GL(glFramebufferTextureLayer);
VSM_EXPORT void vsm_glFrontFace(GLenum mode) { VSM_ENTER(vsm::EP_glFrontFace); vsm::gl::FrontFace(mode); }
VSM_SAME_AS_GL(glFrontFace);
VSM_EXPORT void vsm_glGenBuffers(GLsizei n, GLuint *buffers) { VSM_ENTER(vsm::EP_glGenBuffers); vsm::gl::GenBuffers(n, buffers); }
VSM_SAME_AS_GL(glGenBuffers);
VSM_EXPORT void vsm_glGenFramebuffers(GLsizei n, GLuint *framebuffers) { VSM_ENTER(vsm::EP_glGenFramebuffers); vsm::gl::GenFramebuffers(n, framebuffers); }
VSM_SAME_AS_GL(glGenFramebuffers);
VSM_EXPORT void vsm_glGenQueries(GLsizei n, GLuint *ids) { VSM_ENTER(vsm::EP_glGenQueries); vsm::gl::GenQueries(n, ids); }
VSM_SAME_AS_GL(glGenQueries);
VSM_EXPORT void vsm_glGenRenderbuffers(GLsizei n, GLuint *renderbuffers) { VSM_ENTER(vsm::EP_glGenRenderbuffers); vsm::gl::GenRenderbuffers(n, renderbuffers); }
VSM_SAME_AS_GL(glGenRenderbuffers);
VSM_EXPORT void vsm_glGenSamplers(GLsizei count, GLuint *samplers) { VSM_ENTER(vsm::EP_glGenSamplers); vsm::gl::GenSamplers(count, samplers); }
VSM_SAME_AS_GL(glGenSamplers);
VSM_EXPORT void vsm_glGenTextures(GLsizei n, GLuint *textures) { VSM_ENTER(vsm::EP_glGenTextures); vsm::gl::GenTextures(n, textures); }
VSM_SAME_AS_GL(glGenTextures);
VSM_EXPORT void vsm_glGenVertexArrays(GLsizei n, GLuint *arrays) { VSM_ENTER(vsm::EP_glGenVertexArrays); vsm::gl::GenVertexArrays(n, arrays); }
VSM_SAME_AS_GL(glGenVertexArrays);
VSM_EXPORT void vsm_glGenerateMipmap(GLenum target) { VSM_ENTER(vsm::EP_glGenerateMipmap); vsm::gl::GenerateMipmap(target); }
VSM_SAME_AS_GL(glGenerateMipmap);
VSM_EXPORT void vsm_glGetActiveAttrib(GLuint program, GLuint index, GLsizei bufSize, GLsizei *length, GLint *size, GLenum *type, GLchar *name) { VSM_ENTER(vsm::EP_glGetActiveAttrib); vsm::gl::GetActiveAttrib(program, index, bufSize, length, size, type, name); }
VSM_SAME_AS_GL(glGetActiveAttrib);
VSM_EXPORT void vsm_glGetActiveUniform(GLuint program, GLuint index, GLsizei bufSize, GLsizei *length, GLint *size, GLenum *type, GLchar *name) { VSM_ENTER(vsm::EP_glGetActiveUniform); vsm::gl::GetActiveUniform(program, index, bufSize, length, size, type, name); }
VSM_SAME_AS_GL(glGetActiveUniform);
VSM_EXPORT void vsm_glGetActiveUniformBlockName(GLuint program, GLuint uniformBlockIndex, GLsizei bufSize, GLsizei *length, GLchar *uniformBlockName) { VSM_ENTER(vsm::EP_glGetActiveUniformBlockName); vsm::gl::GetActiveUniformBlockName(program, uniformBlockIndex, bufSize, length, uniformBlockName); }
VSM_SAME_AS_GL(glGetActiveUniformBlockName);
VSM_EXPORT void vsm_glGetActiveUniformBlockiv(GLuint program, GLuint uniformBlockIndex, GLenum pname, GLint *params) { VSM_ENTER(vsm::EP_glGetActiveUniformBlockiv); vsm::gl::GetActiveUniformBlockiv(program, uniformBlockIndex, pname, params); }
VSM_SAME_AS_GL(glGetActiveUniformBlockiv);
VSM_EXPORT void vsm_glGetActiveUniformName(GLuint program, GLuint uniformIndex, GLsizei bufSize, GLsizei *length, GLchar *uniformName) { VSM_ENTER(vsm::EP_glGetActiveUniformName); vsm::gl::GetActiveUniformName(program, uniformIndex, bufSize, length, uniformName); }
VSM_SAME_AS_GL(glGetActiveUniformName);
VSM_EXPORT void vsm_glGetActiveUniformsiv(GLuint program, GLsizei uniformCount, const GLuint *uniformIndices, GLenum pname, GLint *params) { VSM_ENTER(vsm::EP_glGetActiveUniformsiv); vsm::gl::GetActiveUniformsiv(program, uniformCount, uniformIndices, pname, params); }
VSM_SAME_AS_GL(glGetActiveUniformsiv);
VSM_EXPORT void vsm_glGetAttachedShaders(GLuint program, GLsizei maxCount, GLsizei *count, GLuint *shaders) { VSM_ENTER(vsm::EP_glGetAttachedShaders); vsm::gl::GetAttachedShaders(program, maxCount, count, shaders); }
VSM_SAME_AS_GL(glGetAttachedShaders);
VSM_EXPORT GLint vsm_glGetAttribLocation(GLuint program, const GLchar *name) { VSM_ENTER_R(vsm::EP_glGetAttribLocation, -1); return vsm::gl::GetAttribLocation(program, name); }
VSM_SAME_AS_GL(glGetAttribLocation);
VSM_EXPORT void vsm_glGetBooleani_v(GLenum target, GLuint index, GLboolean *data) { VSM_ENTER(vsm::EP_glGetBooleani_v); vsm::gl::GetBooleani_v(target, index, data); }
VSM_SAME_AS_GL(glGetBooleani_v);
VSM_EXPORT void vsm_glGetBooleanv(GLenum pname, GLboolean *params) { VSM_ENTER(vsm::EP_glGetBooleanv); vsm::gl::GetBooleanv(pname, params); }
VSM_SAME_AS_GL(glGetBooleanv);
VSM_EXPORT void vsm_glGetBufferParameteri64v(GLenum target, GLenum pname, GLint64 *params) { VSM_ENTER(vsm::EP_glGetBufferParameteri64v); vsm::gl::GetBufferParameteri64v(target, pname, params); }
VSM_SAME_AS_GL(glGetBufferParameteri64v);
VSM_EXPORT void vsm_glGetBufferParameteriv(GLenum target, GLenum pname, GLint *params) { VSM_ENTER(vsm::EP_glGetBufferParameteriv); vsm::gl::GetBufferParameteriv(target, pname, params); }
VSM_SAME_AS_GL(glGetBufferParameteriv);
VSM_EXPORT void vsm_glGetBufferPointerv(GLenum target, GLenum pname, GLvoid* *params) { VSM_ENTER(vsm::EP_glGetBufferPointerv); vsm::gl::GetBufferPointerv(target, pname, params); }
VSM_SAME_AS_GL(glGetBufferPointerv);
VSM_EXPORT void vsm_glGetBufferSubData(GLenum target, GLintptr offset, GLsizeiptr size, GLvoid *data) { VSM_ENTER(vsm::EP_glGetBufferSubData); vsm::gl::GetBufferSubData(target, offset, size, data); }
VSM_SAME_AS_GL(glGetBufferSubData);
VSM_EXPORT void vsm_glGetDoublei_v(GLenum target, GLuint index, GLdouble *data) { VSM_ENTER(vsm::EP_glGetDoublei_v); vsm::gl::GetDoublei_v(target, index, data); }
VSM_SAME_AS_GL(glGetDoublei_v);
VSM_EXPORT void vsm_glGetDoublev(GLenum pname, GLdouble *params) { VSM_ENTER(vsm::EP_glGetDoublev); vsm::gl::GetDoublev(pname, params); }
VSM_SAME_AS_GL(glGetDoublev);
VSM_EXPORT GLenum vsm_glGetError(void) { VSM_ENTER_R(vsm::EP_glGetError, 0); return vsm::gl::GetError(); }
VSM_SAME_AS_GL(glGetError);
VSM_EXPORT void vsm_glGetFloati_v(GLenum target, GLuint index, GLfloat *data) { VSM_ENTER(vsm::EP_glGetFloati_v); vsm::gl::GetFloati_v(target, index, data); }
VSM_SAME_AS_GL(glGetFloati_v);
VSM_EXPORT void vsm_glGetFloatv(GLenum pname, GLfloat *params) { VSM_ENTER(vsm::EP_glGetFloatv); vsm::gl::GetFloatv(pname, params); }
VSM_SAME_AS_GL(glGetFloatv);
VSM_EXPORT GLint vsm_glGetFragDataIndex(GLuint program, const GLchar *name) { VSM_ENTER_R(vsm::EP_glGetFragDataIndex, -1); return vsm::gl::GetFragDataIndex(program, name); }
VSM_SAME_AS_GL(glGetFragDataIndex);
VSM_EXPORT GLint vsm_glGetFragDataLocation(GLuint program, const GLchar *name) { VSM_ENTER_R(vsm::EP_glGetFragDataLocation, -1); return vsm::gl::GetFragDataLocation(program, name); }
VSM_SAME_AS_GL(glGetFragDataLocation);
VSM_EXPORT void vsm_glGetFramebufferAttachmentParameteriv(GLenum target, GLenum attachment, GLenum pname, GLint *params) { VSM_ENTER(vsm::EP_glGetFramebufferAttachmentParameteriv); vsm::gl::GetFramebufferAttachmentParameteriv(target, attachment, pname, params); }
VSM_SAME_AS_GL(glGetFramebufferAttachmentParameteriv);
VSM_EXPORT void vsm_glGetInteger64i_v(GLenum target, GLuint index, GLint64 *data) { VSM_ENTER(vsm::EP_glGetInteger64i_v); vsm::gl::GetInteger64i_v(target, index, data); }
VSM_SAME_AS_GL(glGetInteger64i_v);
VSM_EXPORT void vsm_glGetInteger64v(GLenum pname, GLint64 *params) { VSM_ENTER(vsm::EP_glGetInteger64v); vsm::gl::GetInteger64v(pname, params); }
VSM_SAME_AS_GL(glGetInteger64v);
VSM_EXPORT void vsm_glGetIntegeri_v(GLenum target, GLuint index, GLint *data) { VSM_ENTER(vsm::EP_glGetIntegeri_v); vsm::gl::GetIntegeri_v(target, index, data); }
VSM_SAME_AS_GL(glGetIntegeri_v);
VSM_EXPORT void vsm_glGetIntegerv(GLenum pname, GLint *params) { VSM_ENTER(vsm::EP_glGetIntegerv); vsm::gl::GetIntegerv(pname, params); }
VSM_SAME_AS_GL(glGetIntegerv);
VSM_EXPORT void vsm_glGetInternalformativ(GLenum target, GLenum internalformat, GLenum pname, GLsizei bufSize, GLint *params) { VSM_ENTER(vsm::EP_glGetInternalformativ); vsm::gl::GetInternalformativ(target, internalformat, pname, bufSize, params); }
VSM_SAME_AS_GL(glGetInternalformativ);
VSM_EXPORT void vsm_glGetMultisamplefv(GLenum pname, GLuint index, GLfloat *val) { VSM_ENTER(vsm::EP_glGetMultisamplefv); vsm::gl::GetMultisamplefv(pname, index, val); }
VSM_SAME_AS_GL(glGetMultisamplefv);
VSM_EXPORT void vsm_glGetProgramBinary(GLuint program, GLsizei bufSize, GLsizei *length, GLenum *binaryFormat, GLvoid *binary) { VSM_ENTER(vsm::EP_glGetProgramBinary); vsm::gl::GetProgramBinary(program, bufSize, length, binaryFormat, binary); }
VSM_SAME_AS_GL(glGetProgramBinary);
VSM_EXPORT void vsm_glGetProgramInfoLog(GLuint program, GLsizei bufSize, GLsizei *length, GLchar *infoLog) { VSM_ENTER(vsm::EP_glGetProgramInfoLog); vsm::gl::GetProgramInfoLog(program, bufSize, length, infoLog); }
VSM_SAME_AS_GL(glGetProgramInfoLog);
VSM_EXPORT void vsm_glGetProgramiv(GLuint program, GLenum pname, GLint *params) { VSM_ENTER(vsm::EP_glGetProgramiv); vsm::gl::GetProgramiv(program, pname, params); }
VSM_SAME_AS_GL(glGetProgramiv);
VSM_EXPORT void vsm_glGetQueryObjecti64v(GLuint id, GLenum pname, GLint64 *params) { VSM_ENTER(vsm::EP_glGetQueryObjecti64v); vsm::gl::GetQueryObjecti64v(id, pname, params); }
VSM_SAME_AS_GL(glGetQueryObjecti64v);
VSM_EXPORT void vsm_glGetQueryObjectiv(GLuint id, GLenum pname, GLint *params) { VSM_ENTER(vsm::EP_glGetQueryObjectiv); vsm::gl::GetQueryObjectiv(id, pname, params); }
VSM_SAME_AS_GL(glGetQueryObjectiv);
VSM_EXPORT void vsm_glGetQueryObjectui64v(GLuint id, GLenum pname, GLuint64 *params) { VSM_ENTER(vsm::EP_glGetQueryObjectui64v); vsm::gl::GetQueryObjectui64v(id, pname, params); }
VSM_SAME_AS_GL(glGetQueryObjectui64v);
VSM_EXPORT void vsm_glGetQueryObjectuiv(GLuint id, GLenum pname, GLuint *params) { VSM_ENTER(vsm::EP_glGetQueryObjectuiv); vsm::gl::GetQueryObjectuiv(id, pname, params); }
VSM_SAME_AS_GL(glGetQueryObjectuiv);
VSM_EXPORT void vsm_glGetQueryiv(GLenum target, GLenum pname, GLint *params) { VSM_ENTER(vsm::EP_glGetQueryiv); vsm::gl::GetQueryiv(target, pname, params); }
VSM_SAME_AS_GL(glGetQueryiv);
VSM_EXPORT void vsm_glGetRenderbufferParameteriv(GLenum target, GLenum pname, GLint *params) { VSM_ENTER(vsm::EP_glGetRenderbufferParameteriv); vsm::gl::GetRenderbufferParameteriv(target, pname, params); }
VSM_SAME_AS_GL(glGetRenderbufferParameteriv);
VSM_EXPORT void vsm_glGetSamplerParameterIiv(GLuint sampler, GLenum pname, GLint *params) { VSM_ENTER(vsm::EP_glGetSamplerParameterIiv); vsm::gl::GetSamplerParameterIiv(sampler, pname, params); }
VSM_SAME_AS_GL(glGetSamplerParameterIiv);
VSM_EXPORT void vsm_glGetSamplerParameterIuiv(GLuint sampler, GLenum pname, GLuint *params) { VSM_ENTER(vsm::EP_glGetSamplerParameterIuiv); vsm::gl::GetSamplerParameterIuiv(sampler, pname, params); }
VSM_SAME_AS_GL(glGetSamplerParameterIuiv);
VSM_EXPORT void vsm_glGetSamplerParameterfv(GLuint sampler, GLenum pname, GLfloat *params) { VSM_ENTER(vsm::EP_glGetSamplerParameterfv); vsm::gl::GetSamplerParameterfv(sampler, pname, params); }
VSM_SAME_AS_GL(glGetSamplerParameterfv);
VSM_EXPORT void vsm_glGetSamplerParameteriv(GLuint sampler, GLenum pname, GLint *params) { VSM_ENTER(vsm::EP_glGetSamplerParameteriv); vsm::gl::GetSamplerParameteriv(sampler, pname, params); }
VSM_SAME_AS_GL(glGetSamplerParameteriv);
VSM_EXPORT void vsm_glGetShaderInfoLog(GLuint shader, GLsizei bufSize, GLsizei *length, GLchar *infoLog) { VSM_ENTER(vsm::EP_glGetShaderInfoLog); vsm::gl::GetShaderInfoLog(shader, bufSize, length, infoLog); }
VSM_SAME_AS_GL(glGetShaderInfoLog);
VSM_EXPORT void vsm_glGetShaderPrecisionFormat(GLenum shadertype, GLenum precisiontype, GLint *range, GLint *precision) { VSM_ENTER(vsm::EP_glGetShaderPrecisionFormat); vsm::gl::GetShaderPrecisionFormat(shadertype, precisiontype, range, precision); }
VSM_SAME_AS_GL(glGetShaderPrecisionFormat);
VSM_EXPORT void vsm_glGetShaderSource(GLuint shader, GLsizei bufSize, GLsizei *length, GLchar *source) { VSM_ENTER(vsm::EP_glGetShaderSource); vsm::gl::GetShaderSource(shader, bufSize, length, source); }
VSM_SAME_AS_GL(glGetShaderSource);
VSM_EXPORT void vsm_glGetShaderiv(GLuint shader, GLenum pname, GLint *params) { VSM_ENTER(vsm::EP_glGetShaderiv); vsm::gl::GetShaderiv(shader, pname, params); }
VSM_SAME_AS_GL(glGetShaderiv);
VSM_EXPORT const GLubyte * vsm_glGetString(GLenum name) { VSM_ENTER_R(vsm::EP_glGetString, 0); return vsm::gl::GetString(name); }
VSM_SAME_AS_GL(glGetString);
VSM_EXPORT const GLubyte * vsm_glGetStringi(GLenum name, GLuint index) { VSM_ENTER_R(vsm::EP_glGetStringi, 0); return vsm::gl::GetStringi(name, index); }
VSM_SAME_AS_GL(glGetStringi);
VSM_EXPORT void vsm_glGetSynciv(GLsync sync, GLenum pname, GLsizei bufSize, GLsizei *length, GLint *values) { VSM_ENTER(vsm::EP_glGetSynciv); vsm::gl::GetSynciv(sync, pname, bufSize, length, values); }
VSM_SAME_AS_GL(glGetSynciv);
VSM_EXPORT void vsm_glGetTexImage(GLenum target, GLint level, GLenum format, GLenum type, GLvoid *pixels) { VSM_ENTER(vsm::EP_glGetTexImage); vsm::gl::GetTexImage(target, level, format, type, pixels); }
VSM_SAME_AS_GL(glGetTexImage);
VSM_EXPORT void vsm_glGetTexLevelParameterfv(GLenum target, GLint level, GLenum pname, GLfloat *params) { VSM_ENTER(vsm::EP_glGetTexLevelParameterfv); vsm::gl::GetTexLevelParameterfv(target, level, pname, params); }
VSM_SAME_AS_GL(glGetTexLevelParameterfv);
VSM_EXPORT void vsm_glGetTexLevelParameteriv(GLenum target, GLint level, GLenum pname, GLint *params) { VSM_ENTER(vsm::EP_glGetTexLevelParameteriv); vsm::gl::GetTexLevelParameteriv(target, level, pname, params); }
VSM_SAME_AS_GL(glGetTexLevelParameteriv);
VSM_EXPORT void vsm_glGetTexParameterIiv(GLenum target, GLenum pname, GLint *params) { VSM_ENTER(vsm::EP_glGetTexParameterIiv); vsm::gl::GetTexParameterIiv(target, pname, params); }
VSM_SAME_AS_GL(glGetTexParameterIiv);
VSM_EXPORT void vsm_glGetTexParameterIuiv(GLenum target, GLenum pname, GLuint *params) { VSM_ENTER(vsm::EP_glGetTexParameterIuiv); vsm::gl::GetTexParameterIuiv(target, pname, params); }
VSM_SAME_AS_GL(glGetTexParameterIuiv);
VSM_EXPORT void vsm_glGetTexParameterfv(GLenum target, GLenum pname, GLfloat *params) { VSM_ENTER(vsm::EP_glGetTexParameterfv); vsm::gl::GetTexParameterfv(target, pname, params); }
VSM_SAME_AS_GL(glGetTexParameterfv);
VSM_EXPORT void vsm_glGetTexParameteriv(GLenum target, GLenum pname, GLint *params) { VSM_ENTER(vsm::EP_glGetTexParameteriv); vsm::gl::GetTexParameteriv(target, pname, params); }
VSM_SAME_AS_GL(glGetTexParameteriv);
VSM_EXPORT void vsm_glGetTextureSubImage(GLuint texture, GLint level, GLint xoffset, GLint yoffset, GLint zoffset, GLsizei width, GLsizei height, GLsizei depth, GLenum format, GLenum type, GLsizei bufSize, GLvoid *pixels) { VSM_ENTER(vsm::EP_glGetTextureSubImage); vsm::gl::GetTextureSubImage(texture, level, xoffset, yoffset, zoffset, width, height, depth, format, type, bufSize, pixels); }
VSM_EXPORT GLuint vsm_glGetUniformBlockIndex(GLuint program, const GLchar *uniformBlockName) { VSM_ENTER_R(vsm::EP_glGetUniformBlockIndex, 0xFFFFFFFFu); return vsm::gl::GetUniformBlockIndex(program, uniformBlockName); }
VSM_SAME_AS_GL(glGetUniformBlockIndex);
VSM_EXPORT void vsm_glGetUniformIndices(GLuint program, GLsizei uniformCount, const GLchar* const *uniformNames, GLuint *uniformIndices) { VSM_ENTER(vsm::EP_glGetUniformIndices); vsm::gl::GetUniformIndices(program, uniformCount, uniformNames, uniformIndices); }
VSM_SAME_AS_GL(glGetUniformIndices);
VSM_EXPORT GLint vsm_glGetUniformLocation(GLuint program, const GLchar *name) { VSM_ENTER_R(vsm::EP_glGetUniformLocation, -1); return vsm::gl::GetUniformLocation(program, name); }
VSM_SAME_AS_GL(glGetUniformLocation);
VSM_EXPORT void vsm_glGetUniformfv(GLuint program, GLint location, GLfloat *params) { VSM_ENTER(vsm::EP_glGetUniformfv); vsm::gl::GetUniformfv(program, location, params); }
VSM_SAME_AS_GL(glGetUniformfv);
VSM_EXPORT void vsm_glGetUniformiv(GLuint program, GLint location, GLint *params) { VSM_ENTER(vsm::EP_glGetUniformiv); vsm::gl::GetUniformiv(program, location, params); }
VSM_SAME_AS_GL(glGetUniformiv);
VSM_EXPORT void vsm_glGetUniformuiv(GLuint program, GLint location, GLuint *params) { VSM_ENTER(vsm::EP_glGetUniformuiv); vsm::gl::GetUniformuiv(program, location, params); }
VSM_SAME_AS_GL(glGetUniformuiv);
VSM_EXPORT void vsm_glGetVertexAttribIiv(GLuint index, GLenum pname, GLint *params) { VSM_ENTER(vsm::EP_glGetVertexAttribIiv); vsm::gl::GetVertexAttribIiv(index, pname, params); }
VSM_SAME_AS_GL(glGetVertexAttribIiv);
VSM_EXPORT void vsm_glGetVertexAttribIuiv(GLuint index, GLenum pname, GLuint *params) { VSM_ENTER(vsm::EP_glGetVertexAttribIuiv); vsm::gl::GetVertexAttribIuiv(index, pname, params); }
VSM_SAME_AS_GL(glGetVertexAttribIuiv);
VSM_EXPORT void vsm_glGetVertexAttribLdv(GLuint index, GLenum pname, GLdouble *params) { VSM_ENTER(vsm::EP_glGetVertexAttribLdv); vsm::gl::GetVertexAttribLdv(index, pname, params); }
VSM_SAME_AS_GL(glGetVertexAttribLdv);
VSM_EXPORT void vsm_glGetVertexAttribPointerv(GLuint index, GLenum pname, GLvoid* *pointer) { VSM_ENTER(vsm::EP_glGetVertexAttribPointerv); vsm::gl::GetVertexAttribPointerv(index, pname, pointer); }
VSM_SAME_AS_GL(glGetVertexAttribPointerv);
VSM_EXPORT void vsm_glGetVertexAttribdv(GLuint index, GLenum pname, GLdouble *params) { VSM_ENTER(vsm::EP_glGetVertexAttribdv); vsm::gl::GetVertexAttribdv(index, pname, params); }
VSM_SAME_AS_GL(glGetVertexAttribdv);
VSM_EXPORT void vsm_glGetVertexAttribfv(GLuint index, GLenum pname, GLfloat *params) { VSM_ENTER(vsm::EP_glGetVertexAttribfv); vsm::gl::GetVertexAttribfv(index, pname, params); }
VSM_SAME_AS_GL(glGetVertexAttribfv);
VSM_EXPORT void vsm_glGetVertexAttribiv(GLuint index, GLenum pname, GLint *params) { VSM_ENTER(vsm::EP_glGetVertexAttribiv); vsm::gl::GetVertexAttribiv(index, pname, params); }
VSM_SAME_AS_GL(glGetVertexAttribiv);
VSM_EXPORT void vsm_glHint(GLenum target, GLenum mode) { VSM_ENTER(vsm::EP_glHint); vsm::gl::Hint(target, mode); }
VSM_SAME_AS_GL(glHint);
VSM_EXPORT GLboolean vsm_glIsBuffer(GLuint buffer) { VSM_ENTER_R(vsm::EP_glIsBuffer, 0); return vsm::gl::IsBuffer(buffer); }
VSM_SAME_AS_GL(glIsBuffer);
VSM_EXPORT GLboolean vsm_glIsEnabled(GLenum cap) { VSM_ENTER_R(vsm::EP_glIsEnabled, 0); return vsm::gl::IsEnabled(cap); }
VSM_SAME_AS_GL(glIsEnabled);
VSM_EXPORT GLboolean vsm_glIsEnabledi(GLenum target, GLuint index) { VSM_ENTER_R(vsm::EP_glIsEnabledi, 0); return vsm::gl::IsEnabledi(target, index); }
VSM_SAME_AS_GL(glIsEnabledi);
VSM_EXPORT GLboolean vsm_glIsFramebuffer(GLuint framebuffer) { VSM_ENTER_R(vsm::EP_glIsFramebuffer, 0); return vsm::gl::IsFramebuffer(framebuffer); }
VSM_SAME_AS_GL(glIsFramebuffer);
VSM_EXPORT GLboolean vsm_glIsProgram(GLuint program) { VSM_ENTER_R(vsm::EP_glIsProgram, 0); return vsm::gl::IsProgram(program); }
VSM_SAME_AS_GL(glIsProgram);
VSM_EXPORT GLboolean vsm_glIsQuery(GLuint id) { VSM_ENTER_R(vsm::EP_glIsQuery, 0); return vsm::gl::IsQuery(id); }
VSM_SAME_AS_GL(glIsQuery);
VSM_EXPORT GLboolean vsm_glIsRenderbuffer(GLuint renderbuffer) { VSM_ENTER_R(vsm::EP_glIsRenderbuffer, 0); return vsm::gl::IsRenderbuffer(renderbuffer); }
VSM_SAME_AS_GL(glIsRenderbuffer);
VSM_EXPORT GLboolean vsm_glIsSampler(GLuint sampler) { VSM_ENTER_R(vsm::EP_glIsSampler, 0); return vsm::gl::IsSampler(sampler); }
VSM_SAME_AS_GL(glIsSampler);
VSM_EXPORT GLboolean vsm_glIsShader(GLuint shader) { VSM_ENTER_R(vsm::EP_glIsShader, 0); return vsm::gl::IsShader(shader); }
VSM_SAME_AS_GL(glIsShader);
VSM_EXPORT GLboolean vsm_glIsSync(GLsync sync) { VSM_ENTER_R(vsm::EP_glIsSync, 0); return vsm::gl::IsSync(sync); }
VSM_SAME_AS_GL(glIsSync);
VSM_EXPORT GLboolean vsm_glIsTexture(GLuint texture) { VSM_ENTER_R(vsm::EP_glIsTexture, 0); return vsm::gl::IsTexture(texture); }
VSM_SAME_AS_GL(glIsTexture);
VSM_EXPORT GLboolean vsm_glIsVertexArray(GLuint array) { VSM_ENTER_R(vsm::EP_glIsVertexArray, 0); return vsm::gl::IsVertexArray(array); }
VSM_SAME_AS_GL(glIsVertexArray);
VSM_EXPORT void vsm_glLineWidth(GLfloat width) { VSM_ENTER(vsm::EP_glLineWidth); vsm::gl::LineWidth(width); }
VSM_SAME_AS_GL(glLineWidth);
VSM_EXPORT void vsm_glLinkProgram(GLuint program) { VSM_ENTER(vsm::EP_glLinkProgram); vsm::gl::LinkProgram(program); }
VSM_SAME_AS_GL(glLinkProgram);
VSM_EXPORT void vsm_glLogicOp(GLenum opcode) { VSM_ENTER(vsm::EP_glLogicOp); vsm::gl::LogicOp(opcode); }
VSM_SAME_AS_GL(glLogicOp);
VSM_EXPORT GLvoid* vsm_glMapBuffer(GLenum target, GLenum access) { VSM_ENTER_R(vsm::EP_glMapBuffer, 0); return vsm::gl::MapBuffer(target, access); }
VSM_SAME_AS_GL(glMapBuffer);
VSM_EXPORT GLvoid* vsm_glMapBufferRange(GLenum target, GLintptr offset, GLsizeiptr length, GLbitfield access) { VSM_ENTER_R(vsm::EP_glMapBufferRange, 0); return vsm::gl::MapBufferRange(target, offset, length, access); }
VSM_SAME_AS_GL(glMapBufferRange);
VSM_EXPORT void vsm_glMinSampleShading(GLfloat value) { VSM_ENTER(vsm::EP_glMinSampleShading); vsm::gl::MinSampleShading(value); }
VSM_SAME_AS_GL(glMinSampleShading);
VSM_EXPORT void vsm_glMultiDrawArrays(GLenum mode, const GLint *first, const GLsizei *count, GLsizei drawcount) { VSM_ENTER(vsm::EP_glMultiDrawArrays); vsm::gl::MultiDrawArrays(mode, first, count, drawcount); }
VSM_SAME_AS_GL(glMultiDrawArrays);
VSM_EXPORT void vsm_glMultiDrawElements(GLenum mode, const GLsizei *count, GLenum type, const GLvoid* const *indices, GLsizei drawcount) { VSM_ENTER(vsm::EP_glMultiDrawElements); vsm::gl::MultiDrawElements(mode, count, type, indices, drawcount); }
VSM_SAME_AS_GL(glMultiDrawElements);
VSM_EXPORT void vsm_glMultiDrawElementsBaseVertex(GLenum mode, const GLsizei *count, GLenum type, const GLvoid* const *indices, GLsizei drawcount, const GLint *basevertex) { VSM_ENTER(vsm::EP_glMultiDrawElementsBaseVertex); vsm::gl::MultiDrawElementsBaseVertex(mode, count, type, indices, drawcount, basevertex); }
VSM_SAME_AS_GL(glMultiDrawElementsBaseVertex);
VSM_EXPORT void vsm_glPixelStoref(GLenum pname, GLfloat param) { VSM_ENTER(vsm::EP_glPixelStoref); vsm::gl::PixelStoref(pname, param); }
VSM_SAME_AS_GL(glPixelStoref);
VSM_EXPORT void vsm_glPixelStorei(GLenum pname, GLint param) { VSM_ENTER(vsm::EP_glPixelStorei); vsm::gl::PixelStorei(pname, param); }
VSM_SAME_AS_GL(glPixelStorei);
VSM_EXPORT void vsm_glPointParameterf(GLenum pname, GLfloat param) { VSM_ENTER(vsm::EP_glPointParameterf); vsm::gl::PointParameterf(pname, param); }
VSM_SAME_AS_GL(glPointParameterf);
VSM_EXPORT void vsm_glPointParameterfv(GLenum pname, const GLfloat *params) { VSM_ENTER(vsm::EP_glPointParameterfv); vsm::gl::PointParameterfv(pname, params); }
VSM_SAME_AS_GL(glPointParameterfv);
VSM_EXPORT void vsm_glPointParameteri(GLenum pname, GLint param) { VSM_ENTER(vsm::EP_glPointParameteri); vsm::gl::PointParameteri(pname, param); }
VSM_SAME_AS_GL(glPointParameteri);
VSM_EXPORT void vsm_glPointParameteriv(GLenum pname, const GLint *params) { VSM_ENTER(vsm::EP_glPointParameteriv); vsm::gl::PointParameteriv(pname, params); }
VSM_SAME_AS_GL(glPointParameteriv);
VSM_EXPORT void vsm_glPointSize(GLfloat size) { VSM_ENTER(vsm::EP_glPointSize); vsm::gl::PointSize(size); }
VSM_SAME_AS_GL(glPointSize);
VSM_EXPORT void vsm_glPolygonMode(GLenum face, GLenum mode) { VSM_ENTER(vsm::EP_glPolygonMode); vsm::gl::PolygonMode(face, mode); }
VSM_SAME_AS_GL(glPolygonMode);
VSM_EXPORT void vsm_glPolygonOffset(GLfloat factor, GLfloat units) { VSM_ENTER(vsm::EP_glPolygonOffset); vsm::gl::PolygonOffset(factor, units); }
VSM_SAME_AS_GL(glPolygonOffset);
VSM_EXPORT void vsm_glPrimitiveRestartIndex(GLuint index) { VSM_ENTER(vsm::EP_glPrimitiveRestartIndex); vsm::gl::PrimitiveRestartIndex(index); }
VSM_SAME_AS_GL(glPrimitiveRestartIndex);
VSM_EXPORT void vsm_glProgramBinary(GLuint program, GLenum binaryFormat, const GLvoid *binary, GLsizei length) { VSM_ENTER(vsm::EP_glProgramBinary); vsm::gl::ProgramBinary(program, binaryFormat, binary, length); }
VSM_SAME_AS_GL(glProgramBinary);
VSM_EXPORT void vsm_glProgramParameteri(GLuint program, GLenum pname, GLint value) { VSM_ENTER(vsm::EP_glProgramParameteri); vsm::gl::ProgramParameteri(program, pname, value); }
VSM_SAME_AS_GL(glProgramParameteri);
VSM_EXPORT void vsm_glProgramUniform1f(GLuint program, GLint location, GLfloat v0) { VSM_ENTER(vsm::EP_glProgramUniform1f); vsm::gl::ProgramUniform1f(program, location, v0); }
VSM_SAME_AS_GL(glProgramUniform1f);
VSM_EXPORT void vsm_glProgramUniform1fv(GLuint program, GLint location, GLsizei count, const GLfloat *value) { VSM_ENTER(vsm::EP_glProgramUniform1fv); vsm::gl::ProgramUniform1fv(program, location, count, value); }
VSM_SAME_AS_GL(glProgramUniform1fv);
VSM_EXPORT void vsm_glProgramUniform1i(GLuint program, GLint location, GLint v0) { VSM_ENTER(vsm::EP_glProgramUniform1i); vsm::gl::ProgramUniform1i(program, location, v0); }
VSM_SAME_AS_GL(glProgramUniform1i);
VSM_EXPORT void vsm_glProgramUniform1iv(GLuint program, GLint location, GLsizei count, const GLint *value) { VSM_ENTER(vsm::EP_glProgramUniform1iv); vsm::gl::ProgramUniform1iv(program, location, count, value); }
VSM_SAME_AS_GL(glProgramUniform1iv);
VSM_EXPORT void vsm_glProgramUniform1ui(GLuint program, GLint location, GLuint v0) { VSM_ENTER(vsm::EP_glProgramUniform1ui); vsm::gl::ProgramUniform1ui(program, location, v0); }
VSM_SAME_AS_GL(glProgramUniform1ui);
VSM_EXPORT void vsm_glProgramUniform1uiv(GLuint program, GLint location, GLsizei count, const GLuint *value) { VSM_ENTER(vsm::EP_glProgramUniform1uiv); vsm::gl::ProgramUniform1uiv(program, location, count, value); }
VSM_SAME_AS_GL(glProgramUniform1uiv);
VSM_EXPORT void vsm_glProgramUniform2f(GLuint program, GLint location, GLfloat v0, GLfloat v1) { VSM_ENTER(vsm::EP_glProgramUniform2f); vsm::gl::ProgramUniform2f(program, location, v0, v1); }
VSM_SAME_AS_GL(glProgramUniform2f);
VSM_EXPORT void vsm_glProgramUniform2fv(GLuint program, GLint location, GLsizei count, const GLfloat *value) { VSM_ENTER(vsm::EP_glProgramUniform2fv); vsm::gl::ProgramUniform2fv(program, location, count, value); }
VSM_SAME_AS_GL(glProgramUniform2fv);
VSM_EXPORT void vsm_glProgramUniform2i(GLuint program, GLint location, GLint v0, GLint v1) { VSM_ENTER(vsm::EP_glProgramUniform2i); vsm::gl::ProgramUniform2i(program, location, v0, v1); }
VSM_SAME_AS_GL(glProgramUniform2i);
VSM_EXPORT void vsm_glProgramUniform2iv(GLuint program, GLint location, GLsizei count, const GLint *value) { VSM_ENTER(vsm::EP_glProgramUniform2iv); vsm::gl::ProgramUniform2iv(program, location, count, value); }
VSM_SAME_AS_GL(glProgramUniform2iv);
VSM_EXPORT void vsm_glProgramUniform2ui(GLuint program, GLint location, GLuint v0, GLuint v1) { VSM_ENTER(vsm::EP_glProgramUniform2ui); vsm::gl::ProgramUniform2ui(program, location, v0, v1); }
VSM_SAME_AS_GL(glProgramUniform2ui);
VSM_EXPORT void vsm_glProgramUniform2uiv(GLuint program, GLint location, GLsizei count, const GLuint *value) { VSM_ENTER(vsm::EP_glProgramUniform2uiv); vsm::gl::ProgramUniform2uiv(program, location, count, value); }
VSM_SAME_AS_GL(glProgramUniform2uiv);
VSM_EXPORT void vsm_glProgramUniform3f(GLuint program, GLint location, GLfloat v0, GLfloat v1, GLfloat v2) { VSM_ENTER(vsm::EP_glProgramUniform3f); vsm::gl::ProgramUniform3f(program, location, v0, v1, v2); }
VSM_SAME_AS_GL(glProgramUniform3f);
VSM_EXPORT void vsm_glProgramUniform3fv(GLuint program, GLint location, GLsizei count, const GLfloat *value) { VSM_ENTER(vsm::EP_glProgramUniform3fv); vsm::gl::ProgramUniform3fv(program, location, count, value); }
VSM_SAME_AS_GL(glProgramUniform3fv);
VSM_EXPORT void vsm_glProgramUniform3i(GLuint program, GLint location, GLint v0, GLint v1, GLint v2) { VSM_ENTER(vsm::EP_glProgramUniform3i); vsm::gl::ProgramUniform3i(program, location, v0, v1, v2); }
VSM_SAME_AS_GL(glProgramUniform3i);
VSM_EXPORT void vsm_glProgramUniform3iv(GLuint program, GLint location, GLsizei count, const GLint *value) { VSM_ENTER(vsm::EP_glProgramUniform3iv); vsm::gl::ProgramUniform3iv(program, location, count, value); }
VSM_SAME_AS_GL(glProgramUniform3iv);
VSM_EXPORT void vsm_glProgramUniform3ui(GLuint program, GLint location, GLuint v0, GLuint v1, GLuint v2) { VSM_ENTER(vsm::EP_glProgramUniform3ui); vsm::gl::ProgramUniform3ui(program, location, v0, v1, v2); }
VSM_SAME_AS_GL(glProgramUniform3ui);
VSM_EXPORT void vsm_glProgramUniform3uiv(GLuint program, GLint location, GLsizei count, const GLuint *value) { VSM_ENTER(vsm::EP_glProgramUniform3uiv); vsm::gl::ProgramUniform3uiv(program, location, count, value); }
VSM_SAME_AS_GL(glProgramUniform3uiv);
VSM_EXPORT void vsm_glProgramUniform4f(GLuint program, GLint location, GLfloat v0, GLfloat v1, GLfloat v2, GLfloat v3) { VSM_ENTER(vsm::EP_glProgramUniform4f); vsm::gl::ProgramUniform4f(program, location, v0, v1, v2, v3); }
VSM_SAME_AS_GL(glProgramUniform4f);
VSM_EXPORT void vsm_glProgramUniform4fv(GLuint program, GLint location, GLsizei count, const GLfloat *value) { VSM_ENTER(vsm::EP_glProgramUniform4fv); vsm::gl::ProgramUniform4fv(program, location, count, value); }
VSM_SAME_AS_GL(glProgramUniform4fv);
VSM_EXPORT void vsm_glProgramUniform4i(GLuint program, GLint location, GLint v0, GLint v1, GLint v2, GLint v3) { VSM_ENTER(vsm::EP_glProgramUniform4i); vsm::gl::ProgramUniform4i(program, location, v0, v1, v2, v3); }
VSM_SAME_AS_GL(glProgramUniform4i);
VSM_EXPORT void vsm_glProgramUniform4iv(GLuint program, GLint location, GLsizei count, const GLint *value) { VSM_ENTER(vsm::EP_glProgramUniform4iv); vsm::gl::ProgramUniform4iv(program, location, count, value); }
VSM_SAME_AS_GL(glProgramUniform4iv);
VSM_EXPORT void vsm_glProgramUniform4ui(GLuint program, GLint location, GLuint v0, GLuint v1, GLuint v2, GLuint v3) { VSM_ENTER(vsm::EP_glProgramUniform4ui); vsm::gl::ProgramUniform4ui(program, location, v0, v1, v2, v3); }
VSM_SAME_AS_GL(glProgramUniform4ui);
VSM_EXPORT void vsm_glProgramUniform4uiv(GLuint program, GLint location, GLsizei count, const GLuint *value) { VSM_ENTER(vsm::EP_glProgramUniform4uiv); vsm::gl::ProgramUniform4uiv(program, location, count, value); }
VSM_SAME_AS_GL(glProgramUniform4uiv);
VSM_EXPORT void vsm_glProgramUniformMatrix2fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { VSM_ENTER(vsm::EP_glProgramUniformMatrix2fv); vsm::gl::ProgramUniformMatrix2fv(program, location, count, transpose, value); }
VSM_SAME_AS_GL(glProgramUniformMatrix2fv);
VSM_EXPORT void vsm_glProgramUniformMatrix2x3fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { VSM_ENTER(vsm::EP_glProgramUniformMatrix2x3fv); vsm::gl::ProgramUniformMatrix2x3fv(program, location, count, transpose, value); }
VSM_SAME_AS_GL(glProgramUniformMatrix2x3fv);
VSM_EXPORT void vsm_glProgramUniformMatrix2x4fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { VSM_ENTER(vsm::EP_glProgramUniformMatrix2x4fv); vsm::gl::ProgramUniformMatrix2x4fv(program, location, count, transpose, value); }
VSM_SAME_AS_GL(glProgramUniformMatrix2x4fv);
VSM_EXPORT void vsm_glProgramUniformMatrix3fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { VSM_ENTER(vsm::EP_glProgramUniformMatrix3fv); vsm::gl::ProgramUniformMatrix3fv(program, location, count, transpose, value); }
VSM_SAME_AS_GL(glProgramUniformMatrix3fv);
VSM_EXPORT void vsm_glProgramUniformMatrix3x2fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { VSM_ENTER(vsm::EP_glProgramUniformMatrix3x2fv); vsm::gl::ProgramUniformMatrix3x2fv(program, location, count, transpose, value); }
VSM_SAME_AS_GL(glProgramUniformMatrix3x2fv);
VSM_EXPORT void vsm_glProgramUniformMatrix3x4fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { VSM_ENTER(vsm::EP_glProgramUniformMatrix3x4fv); vsm::gl::ProgramUniformMatrix3x4fv(program, location, count, transpose, value); }
VSM_SAME_AS_GL(glProgramUniformMatrix3x4fv);
VSM_EXPORT void vsm_glProgramUniformMatrix4fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { VSM_ENTER(vsm::EP_glProgramUniformMatrix4fv); vsm::gl::ProgramUniformMatrix4fv(program, location, count, transpose, value); }
VSM_SAME_AS_GL(glProgramUniformMatrix4fv);
VSM_EXPORT void vsm_glProgramUniformMatrix4x2fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { VSM_ENTER(vsm::EP_glProgramUniformMatrix4x2fv); vsm::gl::ProgramUniformMatrix4x2fv(program, location, count, transpose, value); }
VSM_SAME_AS_GL(glProgramUniformMatrix4x2fv);
VSM_EXPORT void vsm_glProgramUniformMatrix4x3fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { VSM_ENTER(vsm::EP_glProgramUniformMatrix4x3fv); vsm::gl::ProgramUniformMatrix4x3fv(program, location, count, transpose, value); }
VSM_SAME_AS_GL(glProgramUniformMatrix4x3fv);
VSM_EXPORT void vsm_glProvokingVertex(GLenum mode) { VSM_ENTER(vsm::EP_glProvokingVertex); vsm::gl::ProvokingVertex(mode); }
VSM_SAME_AS_GL(glProvokingVertex);
VSM_EXPORT void vsm_glQueryCounter(GLuint id, GLenum target) { VSM_ENTER(vsm::EP_glQueryCounter); vsm::gl::QueryCounter(id, target); }
VSM_SAME_AS_GL(glQueryCounter);
VSM_EXPORT void vsm_glReadBuffer(GLenum mode) { VSM_ENTER(vsm::EP_glReadBuffer); vsm::gl::ReadBuffer(mode); }
VSM_SAME_AS_GL(glReadBuffer);
VSM_EXPORT void vsm_glReadPixels(GLint x, GLint y, GLsizei width, GLsizei height, GLenum format, GLenum type, GLvoid *pixels) { VSM_ENTER(vsm::EP_glReadPixels); vsm::gl::ReadPixels(x, y, width, height, format, type, pixels); }
VSM_SAME_AS_GL(glReadPixels);
VSM_EXPORT void vsm_glReleaseShaderCompiler(void) { VSM_ENTER(vsm::EP_glReleaseShaderCompiler); vsm::gl::ReleaseShaderCompiler(); }
VSM_SAME_AS_GL(glReleaseShaderCompiler);
VSM_EXPORT void vsm_glRenderbufferStorage(GLenum target, GLenum internalformat, GLsizei width, GLsizei height) { VSM_ENTER(vsm::EP_glRenderbufferStorage); vsm::gl::RenderbufferStorage(target, internalformat, width, height); }
VSM_SAME_AS_GL(glRenderbufferStorage);
VSM_EXPORT void vsm_glRenderbufferStorageMultisample(GLenum target, GLsizei samples, GLenum internalformat, GLsizei width, GLsizei height) { VSM_ENTER(vsm::EP_glRenderbufferStorageMultisample); vsm::gl::RenderbufferStorageMultisample(target, samples, internalformat, width, height); }
VSM_SAME_AS_GL(glRenderbufferStorageMultisample);
VSM_EXPORT void vsm_glSampleCoverage(GLclampf value, GLboolean invert) { VSM_ENTER(vsm::EP_glSampleCoverage); vsm::gl::SampleCoverage(value, invert); }
VSM_SAME_AS_GL(glSampleCoverage);
VSM_EXPORT void vsm_glSampleMaski(GLuint index, GLbitfield mask) { VSM_ENTER(vsm::EP_glSampleMaski); vsm::gl::SampleMaski(index, mask); }
VSM_SAME_AS_GL(glSampleMaski);
VSM_EXPORT void vsm_glSamplerParameterIiv(GLuint sampler, GLenum pname, const GLint *param) { VSM_ENTER(vsm::EP_glSamplerParameterIiv); vsm::gl::SamplerParameterIiv(sampler, pname, param); }
VSM_SAME_AS_GL(glSamplerParameterIiv);
VSM_EXPORT void vsm_glSamplerParameterIuiv(GLuint sampler, GLenum pname, const GLuint *param) { VSM_ENTER(vsm::EP_glSamplerParameterIuiv); vsm::gl::SamplerParameterIuiv(sampler, pname, param); }
VSM_SAME_AS_GL(glSamplerParameterIuiv);
VSM_EXPORT void vsm_glSamplerParameterf(GLuint sampler, GLenum pname, GLfloat param) { VSM_ENTER(vsm::EP_glSamplerParameterf); vsm::gl::SamplerParameterf(sampler, pname, param); }
VSM_SAME_AS_GL(glSamplerParameterf);
VSM_EXPORT void vsm_glSamplerParameterfv(GLuint sampler, GLenum pname, const GLfloat *param) { VSM_ENTER(vsm::EP_glSamplerParameterfv); vsm::gl::SamplerParameterfv(sampler, pname, param); }
VSM_SAME_AS_GL(glSamplerParameterfv);
VSM_EXPORT void vsm_glSamplerParameteri(GLuint sampler, GLenum pname, GLint param) { VSM_ENTER(vsm::EP_glSamplerParameteri); vsm::gl::SamplerParameteri(sampler, pname, param); }
VSM_SAME_AS_GL(glSamplerParameteri);
VSM_EXPORT void vsm_glSamplerParameteriv(GLuint sampler, GLenum pname, const GLint *param) { VSM_ENTER(vsm::EP_glSamplerParameteriv); vsm::gl::SamplerParameteriv(sampler, pname, param); }
VSM_SAME_AS_GL(glSamplerParameteriv);
VSM_EXPORT void vsm_glScissor(GLint x, GLint y, GLsizei width, GLsizei height) { VSM_ENTER(vsm::EP_glScissor); vsm::gl::Scissor(x, y, width, height); }
VSM_SAME_AS_GL(glScissor);
VSM_EXPORT void vsm_glShaderSource(GLuint shader, GLsizei count, const GLchar* const *string, const GLint *length) { VSM_ENTER(vsm::EP_glShaderSource); vsm::gl::ShaderSource(shader, count, string, length); }
VSM_SAME_AS_GL(glShaderSource);
VSM_EXPORT void vsm_glStencilFunc(GLenum func, GLint ref, GLuint mask) { VSM_ENTER(vsm::EP_glStencilFunc); vsm::gl::StencilFunc(func, ref, mask); }
VSM_SAME_AS_GL(glStencilFunc);
VSM_EXPORT void vsm_glStencilFuncSeparate(GLenum face, GLenum func, GLint ref, GLuint mask) { VSM_ENTER(vsm::EP_glStencilFuncSeparate); vsm::gl::StencilFuncSeparate(face, func, ref, mask); }
VSM_SAME_AS_GL(glStencilFuncSeparate);
VSM_EXPORT void vsm_glStencilMask(GLuint mask) { VSM_ENTER(vsm::EP_glStencilMask); vsm::gl::StencilMask(mask); }
VSM_SAME_AS_GL(glStencilMask);
VSM_EXPORT void vsm_glStencilMaskSeparate(GLenum face, GLuint mask) { VSM_ENTER(vsm::EP_glStencilMaskSeparate); vsm::gl::StencilMaskSeparate(face, mask); }
VSM_SAME_AS_GL(glStencilMaskSeparate);
VSM_EXPORT void vsm_glStencilOp(GLenum fail, GLenum zfail, GLenum zpass) { VSM_ENTER(vsm::EP_glStencilOp); vsm::gl::StencilOp(fail, zfail, zpass); }
VSM_SAME_AS_GL(glStencilOp);
VSM_EXPORT void vsm_glStencilOpSeparate(GLenum face, GLenum sfail, GLenum dpfail, GLenum dppass) { VSM_ENTER(vsm::EP_glStencilOpSeparate); vsm::gl::StencilOpSeparate(face, sfail, dpfail, dppass); }
VSM_SAME_AS_GL(glStencilOpSeparate);
VSM_EXPORT void vsm_glTexImage2D(GLenum target, GLint level, GLint internalformat, GLsizei width, GLsizei height, GLint border, GLenum format, GLenum type, const GLvoid *pixels) { VSM_ENTER(vsm::EP_glTexImage2D); vsm::gl::TexImage2D(target, level, internalformat, width, height, border, format, type, pixels); }
VSM_SAME_AS_GL(glTexImage2D);
VSM_EXPORT void vsm_glTexImage2DMultisample(GLenum target, GLsizei samples, GLint internalformat, GLsizei width, GLsizei height, GLboolean fixedsamplelocations) { VSM_ENTER(vsm::EP_glTexImage2DMultisample); vsm::gl::TexImage2DMultisample(target, samples, internalformat, width, height, fixedsamplelocations); }
VSM_SAME_AS_GL(glTexImage2DMultisample);
VSM_EXPORT void vsm_glTexImage3D(GLenum target, GLint level, GLint internalformat, GLsizei width, GLsizei height, GLsizei depth, GLint border, GLenum format, GLenum type, const GLvoid *pixels) { VSM_ENTER(vsm::EP_glTexImage3D); vsm::gl::TexImage3D(target, level, internalformat, width, height, depth, border, format, type, pixels); }
VSM_SAME_AS_GL(glTexImage3D);
VSM_EXPORT void vsm_glTexImage3DMultisample(GLenum target, GLsizei samples, GLint internalformat, GLsizei width, GLsizei height, GLsizei depth, GLboolean fixedsamplelocations) { VSM_ENTER(vsm::EP_glTexImage3DMultisample); vsm::gl::TexImage3DMultisample(target, samples, internalformat, width, height, depth, fixedsamplelocations); }
VSM_SAME_AS_GL(glTexImage3DMultisample);
VSM_EXPORT void vsm_glTexParameterIiv(GLenum target, GLenum pname, const GLint *params) { VSM_ENTER(vsm::EP_glTexParameterIiv); vsm::gl::TexParameterIiv(target, pname, params); }
VSM_SAME_AS_GL(glTexParameterIiv);
VSM_EXPORT void vsm_glTexParameterIuiv(GLenum target, GLenum pname, const GLuint *params) { VSM_ENTER(vsm::EP_glTexParameterIuiv); vsm::gl::TexParameterIuiv(target, pname, params); }
VSM_SAME_AS_GL(glTexParameterIuiv);
VSM_EXPORT void vsm_glTexParameterf(GLenum target, GLenum pname, GLfloat param) { VSM_ENTER(vsm::EP_glTexParameterf); vsm::gl::TexParameterf(target, pname, param); }
VSM_SAME_AS_GL(glTexParameterf);
VSM_EXPORT void vsm_glTexParameterfv(GLenum target, GLenum pname, const GLfloat *params) { VSM_ENTER(vsm::EP_glTexParameterfv); vsm::gl::TexParameterfv(target, pname, params); }
VSM_SAME_AS_GL(glTexParameterfv);
VSM_EXPORT void vsm_glTexParameteri(GLenum target, GLenum pname, GLint param) { VSM_ENTER(vsm::EP_glTexParameteri); vsm::gl::TexParameteri(target, pname, param); }
VSM_SAME_AS_GL(glTexParameteri);
VSM_EXPORT void vsm_glTexParameteriv(GLenum target, GLenum pname, const GLint *params) { VSM_ENTER(vsm::EP_glTexParameteriv); vsm::gl::TexParameteriv(target, pname, params); }
VSM_SAME_AS_GL(glTexParameteriv);
VSM_EXPORT void vsm_glTexStorage2D(GLenum target, GLsizei levels, GLenum internalformat, GLsizei width, GLsizei height) { VSM_ENTER(vsm::EP_glTexStorage2D); vsm::gl::TexStorage2D(target, levels, internalformat, width, height); }
VSM_SAME_AS_GL(glTexStorage2D);
VSM_EXPORT void vsm_glTexStorage3D(GLenum target, GLsizei levels, GLenum internalformat, GLsizei width, GLsizei height, GLsizei depth) { VSM_ENTER(vsm::EP_glTexStorage3D); vsm::gl::TexStorage3D(target, levels, internalformat, width, height, depth); }
VSM_SAME_AS_GL(glTexStorage3D);
VSM_EXPORT void vsm_glTexSubImage2D(GLenum target, GLint level, GLint xoffset, GLint yoffset, GLsizei width, GLsizei height, GLenum format, GLenum type, const GLvoid *pixels) { VSM_ENTER(vsm::EP_glTexSubImage2D); vsm::gl::TexSubImage2D(target, level, xoffset, yoffset, width, height, format, type, pixels); }
VSM_SAME_AS_GL(glTexSubImage2D);
VSM_EXPORT void vsm_glTexSubImage3D(GLenum target, GLint level, GLint xoffset, GLint yoffset, GLint zoffset, GLsizei width, GLsizei height, GLsizei depth, GLenum format, GLenum type, const GLvoid *pixels) { VSM_ENTER(vsm::EP_glTexSubImage3D); vsm::gl::TexSubImage3D(target, level, xoffset, yoffset, zoffset, width, height, depth, format, type, pixels); }
VSM_SAME_AS_GL(glTexSubImage3D);
VSM_EXPORT void vsm_glUniform1f(GLint location, GLfloat v0) { VSM_ENTER(vsm::EP_glUniform1f); vsm::gl::Uniform1f(location, v0); }
VSM_SAME_AS_GL(glUniform1f);
VSM_EXPORT void vsm_glUniform1fv(GLint location, GLsizei count, const GLfloat *value) { VSM_ENTER(vsm::EP_glUniform1fv); vsm::gl::Uniform1fv(location, count, value); }
VSM_SAME_AS_GL(glUniform1fv);
VSM_EXPORT void vsm_glUniform1i(GLint location, GLint v0) { VSM_ENTER(vsm::EP_glUniform1i); vsm::gl::Uniform1i(location, v0); }
VSM_SAME_AS_GL(glUniform1i);
VSM_EXPORT void vsm_glUniform1iv(GLint location, GLsizei count, const GLint *value) { VSM_ENTER(vsm::EP_glUniform1iv); vsm::gl::Uniform1iv(location, count, value); }
VSM_SAME_AS_GL(glUniform1iv);
VSM_EXPORT void vsm_glUniform1ui(GLint location, GLuint v0) { VSM_ENTER(vsm::EP_glUniform1ui); vsm::gl::Uniform1ui(location, v0); }
VSM_SAME_AS_GL(glUniform1ui);
VSM_EXPORT void vsm_glUniform1uiv(GLint location, GLsizei count, const GLuint *value) { VSM_ENTER(vsm::EP_glUniform1uiv); vsm::gl::Uniform1uiv(location, count, value); }
VSM_SAME_AS_GL(glUniform1uiv);
VSM_EXPORT void vsm_glUniform2f(GLint location, GLfloat v0, GLfloat v1) { VSM_ENTER(vsm::EP_glUniform2f); vsm::gl::Uniform2f(location, v0, v1); }
VSM_SAME_AS_GL(glUniform2f);
VSM_EXPORT void vsm_glUniform2fv(GLint location, GLsizei count, const GLfloat *value) { VSM_ENTER(vsm::EP_glUniform2fv); vsm::gl::Uniform2fv(location, count, value); }
VSM_SAME_AS_GL(glUniform2fv);
VSM_EXPORT void vsm_glUniform2i(GLint location, GLint v0, GLint v1) { VSM_ENTER(vsm::EP_glUniform2i); vsm::gl::Uniform2i(location, v0, v1); }
VSM_SAME_AS_GL(glUniform2i);
VSM_EXPORT void vsm_glUniform2iv(GLint location, GLsizei count, const GLint *value) { VSM_ENTER(vsm::EP_glUniform2iv); vsm::gl::Uniform2iv(location, count, value); }
VSM_SAME_AS_GL(glUniform2iv);
VSM_EXPORT void vsm_glUniform2ui(GLint location, GLuint v0, GLuint v1) { VSM_ENTER(vsm::EP_glUniform2ui); vsm::gl::Uniform2ui(location, v0, v1); }
VSM_SAME_AS_GL(glUniform2ui);
VSM_EXPORT void vsm_glUniform2uiv(GLint location, GLsizei count, const GLuint *value) { VSM_ENTER(vsm::EP_glUniform2uiv); vsm::gl::Uniform2uiv(location, count, value); }
VSM_SAME_AS_GL(glUniform2uiv);
VSM_EXPORT void vsm_glUniform3f(GLint location, GLfloat v0, GLfloat v1, GLfloat v2) { VSM_ENTER(vsm::EP_glUniform3f); vsm::gl::Uniform3f(location, v0, v1, v2); }
VSM_SAME_AS_GL(glUniform3f);
VSM_EXPORT void vsm_glUniform3fv(GLint location, GLsizei count, const GLfloat *value) { VSM_ENTER(vsm::EP_glUniform3fv); vsm::gl::Uniform3fv(location, count, value); }
VSM_SAME_AS_GL(glUniform3fv);
VSM_EXPORT void vsm_glUniform3i(GLint location, GLint v0, GLint v1, GLint v2) { VSM_ENTER(vsm::EP_glUniform3i); vsm::gl::Uniform3i(location, v0, v1, v2); }
VSM_SAME_AS_GL(glUniform3i);
VSM_EXPORT void vsm_glUniform3iv(GLint location, GLsizei count, const GLint *value) { VSM_ENTER(vsm::EP_glUniform3iv); vsm::gl::Uniform3iv(location, count, value); }
VSM_SAME_AS_GL(glUniform3iv);
VSM_EXPORT void vsm_glUniform3ui(GLint location, GLuint v0, GLuint v1, GLuint v2) { VSM_ENTER(vsm::EP_glUniform3ui); vsm::gl::Uniform3ui(location, v0, v1, v2); }
VSM_SAME_AS_GL(glUniform3ui);
VSM_EXPORT void vsm_glUniform3uiv(GLint location, GLsizei count, const GLuint *value) { VSM_ENTER(vsm::EP_glUniform3uiv); vsm::gl::Uniform3uiv(location, count, value); }
VSM_SAME_AS_GL(glUniform3uiv);
VSM_EXPORT void vsm_glUniform4f(GLint location, GLfloat v0, GLfloat v1, GLfloat v2, GLfloat v3) { VSM_ENTER(vsm::EP_glUniform4f); vsm::gl::Uniform4f(location, v0, v1, v2, v3); }
VSM_SAME_AS_GL(glUniform4f);
VSM_EXPORT void vsm_glUniform4fv(GLint location, GLsizei count, const GLfloat *value) { VSM_ENTER(vsm::EP_glUniform4fv); vsm::gl::Uniform4fv(location, count, value); }
VSM_SAME_AS_GL(glUniform4fv);
VSM_EXPORT void vsm_glUniform4i(GLint location, GLint v0, GLint v1, GLint v2, GLint v3) { VSM_ENTER(vsm::EP_glUniform4i); vsm::gl::Uniform4i(location, v0, v1, v2, v3); }
VSM_SAME_AS_GL(glUniform4i);
VSM_EXPORT void vsm_glUniform4iv(GLint location, GLsizei count, const GLint *value) { VSM_ENTER(vsm::EP_glUniform4iv); vsm::gl::Uniform4iv(location, count, value); }
VSM_SAME_AS_GL(glUniform4iv);
VSM_EXPORT void vsm_glUniform4ui(GLint location, GLuint v0, GLuint v1, GLuint v2, GLuint v3) { VSM_ENTER(vsm::EP_glUniform4ui); vsm::gl::Uniform4ui(location, v0, v1, v2, v3); }
VSM_SAME_AS_GL(glUniform4ui);
VSM_EXPORT void vsm_glUniform4uiv(GLint location, GLsizei count, const GLuint *value) { VSM_ENTER(vsm::EP_glUniform4uiv); vsm::gl::Uniform4uiv(location, count, value); }
VSM_SAME_AS_GL(glUniform4uiv);
VSM_EXPORT void vsm_glUniformBlockBinding(GLuint program, GLuint uniformBlockIndex, GLuint uniformBlockBinding) { VSM_ENTER(vsm::EP_glUniformBlockBinding); vsm::gl::UniformBlockBinding(program, uniformBlockIndex, uniformBlockBinding); }
VSM_SAME_AS_GL(glUniformBlockBinding);
VSM_EXPORT void vsm_glUniformMatrix2fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { VSM_ENTER(vsm::EP_glUniformMatrix2fv); vsm::gl::UniformMatrix2fv(location, count, transpose, value); }
VSM_SAME_AS_GL(glUniformMatrix2fv);
VSM_EXPORT void vsm_glUniformMatrix2x3fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { VSM_ENTER(vsm::EP_glUniformMatrix2x3fv); vsm::gl::UniformMatrix2x3fv(location, count, transpose, value); }
VSM_SAME_AS_GL(glUniformMatrix2x3fv);
VSM_EXPORT void vsm_glUniformMatrix2x4fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { VSM_ENTER(vsm::EP_glUniformMatrix2x4fv); vsm::gl::UniformMatrix2x4fv(location, count, transpose, value); }
VSM_SAME_AS_GL(glUniformMatrix2x4fv);
VSM_EXPORT void vsm_glUniformMatrix3fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { VSM_ENTER(vsm::EP_glUniformMatrix3fv); vsm::gl::UniformMatrix3fv(location, count, transpose, value); }
VSM_SAME_AS_GL(glUniformMatrix3fv);
VSM_EXPORT void vsm_glUniformMatrix3x2fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { VSM_ENTER(vsm::EP_glUniformMatrix3x2fv); vsm::gl::UniformMatrix3x2fv(location, count, transpose, value); }
VSM_SAME_AS_GL(glUniformMatrix3x2fv);
VSM_EXPORT void vsm_glUniformMatrix3x4fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { VSM_ENTER(vsm::EP_glUniformMatrix3x4fv); vsm::gl::UniformMatrix3x4fv(location, count, transpose, value); }
VSM_SAME_AS_GL(glUniformMatrix3x4fv);
VSM_EXPORT void vsm_glUniformMatrix4fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { VSM_ENTER(vsm::EP_glUniformMatrix4fv); vsm::gl::UniformMatrix4fv(location, count, transpose, value); }
VSM_SAME_AS_GL(glUniformMatrix4fv);
VSM_EXPORT void vsm_glUniformMatrix4x2fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { VSM_ENTER(vsm::EP_glUniformMatrix4x2fv); vsm::gl::UniformMatrix4x2fv(location, count, transpose, value); }
VSM_SAME_AS_GL(glUniformMatrix4x2fv);
VSM_EXPORT void vsm_glUniformMatrix4x3fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { VSM_ENTER(vsm::EP_glUniformMatrix4x3fv); vsm::gl::UniformMatrix4x3fv(location, count, transpose, value); }
VSM_SAME_AS_GL(glUniformMatrix4x3fv);
VSM_EXPORT GLboolean vsm_glUnmapBuffer(GLenum target) { VSM_ENTER_R(vsm::EP_glUnmapBuffer, 0); return vsm::gl::UnmapBuffer(target); }
VSM_SAME_AS_GL(glUnmapBuffer);
VSM_EXPORT void vsm_glUseProgram(GLuint program) { VSM_ENTER(vsm::EP_glUseProgram); vsm::gl::UseProgram(program); }
VSM_SAME_AS_GL(glUseProgram);
VSM_EXPORT void vsm_glValidateProgram(GLuint program) { VSM_ENTER(vsm::EP_glValidateProgram); vsm::gl::ValidateProgram(program); }
VSM_SAME_AS_GL(glValidateProgram);
VSM_EXPORT void vsm_glVertexAttrib1d(GLuint index, GLdouble x) { VSM_ENTER(vsm::EP_glVertexAttrib1d); vsm::gl::VertexAttrib1d(index, x); }
VSM_SAME_AS_GL(glVertexAttrib1d);
VSM_EXPORT void vsm_glVertexAttrib1dv(GLuint index, const GLdouble *v) { VSM_ENTER(vsm::EP_glVertexAttrib1dv); vsm::gl::VertexAttrib1dv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib1dv);
VSM_EXPORT void vsm_glVertexAttrib1f(GLuint index, GLfloat x) { VSM_ENTER(vsm::EP_glVertexAttrib1f); vsm::gl::VertexAttrib1f(index, x); }
VSM_SAME_AS_GL(glVertexAttrib1f);
VSM_EXPORT void vsm_glVertexAttrib1fv(GLuint index, const GLfloat *v) { VSM_ENTER(vsm::EP_glVertexAttrib1fv); vsm::gl::VertexAttrib1fv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib1fv);
VSM_EXPORT void vsm_glVertexAttrib1s(GLuint index, GLshort x) { VSM_ENTER(vsm::EP_glVertexAttrib1s); vsm::gl::VertexAttrib1s(index, x); }
VSM_SAME_AS_GL(glVertexAttrib1s);
VSM_EXPORT void vsm_glVertexAttrib1sv(GLuint index, const GLshort *v) { VSM_ENTER(vsm::EP_glVertexAttrib1sv); vsm::gl::VertexAttrib1sv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib1sv);
VSM_EXPORT void vsm_glVertexAttrib2d(GLuint index, GLdouble x, GLdouble y) { VSM_ENTER(vsm::EP_glVertexAttrib2d); vsm::gl::VertexAttrib2d(index, x, y); }
VSM_SAME_AS_GL(glVertexAttrib2d);
VSM_EXPORT void vsm_glVertexAttrib2dv(GLuint index, const GLdouble *v) { VSM_ENTER(vsm::EP_glVertexAttrib2dv); vsm::gl::VertexAttrib2dv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib2dv);
VSM_EXPORT void vsm_glVertexAttrib2f(GLuint index, GLfloat x, GLfloat y) { VSM_ENTER(vsm::EP_glVertexAttrib2f); vsm::gl::VertexAttrib2f(index, x, y); }
VSM_SAME_AS_GL(glVertexAttrib2f);
VSM_EXPORT void vsm_glVertexAttrib2fv(GLuint index, const GLfloat *v) { VSM_ENTER(vsm::EP_glVertexAttrib2fv); vsm::gl::VertexAttrib2fv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib2fv);
VSM_EXPORT void vsm_glVertexAttrib2s(GLuint index, GLshort x, GLshort y) { VSM_ENTER(vsm::EP_glVertexAttrib2s); vsm::gl::VertexAttrib2s(index, x, y); }
VSM_SAME_AS_GL(glVertexAttrib2s);
VSM_EXPORT void vsm_glVertexAttrib2sv(GLuint index, const GLshort *v) { VSM_ENTER(vsm::EP_glVertexAttrib2sv); vsm::gl::VertexAttrib2sv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib2sv);
VSM_EXPORT void vsm_glVertexAttrib3d(GLuint index, GLdouble x, GLdouble y, GLdouble z) { VSM_ENTER(vsm::EP_glVertexAttrib3d); vsm::gl::VertexAttrib3d(index, x, y, z); }
VSM_SAME_AS_GL(glVertexAttrib3d);
VSM_EXPORT void vsm_glVertexAttrib3dv(GLuint index, const GLdouble *v) { VSM_ENTER(vsm::EP_glVertexAttrib3dv); vsm::gl::VertexAttrib3dv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib3dv);
VSM_EXPORT void vsm_glVertexAttrib3f(GLuint index, GLfloat x, GLfloat y, GLfloat z) { VSM_ENTER(vsm::EP_glVertexAttrib3f); vsm::gl::VertexAttrib3f(index, x, y, z); }
VSM_SAME_AS_GL(glVertexAttrib3f);
VSM_EXPORT void vsm_glVertexAttrib3fv(GLuint index, const GLfloat *v) { VSM_ENTER(vsm::EP_glVertexAttrib3fv); vsm::gl::VertexAttrib3fv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib3fv);
VSM_EXPORT void vsm_glVertexAttrib3s(GLuint index, GLshort x, GLshort y, GLshort z) { VSM_ENTER(vsm::EP_glVertexAttrib3s); vsm::gl::VertexAttrib3s(index, x, y, z); }
VSM_SAME_AS_GL(glVertexAttrib3s);
VSM_EXPORT void vsm_glVertexAttrib3sv(GLuint index, const GLshort *v) { VSM_ENTER(vsm::EP_glVertexAttrib3sv); vsm::gl::VertexAttrib3sv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib3sv);
VSM_EXPORT void vsm_glVertexAttrib4Nbv(GLuint index, const GLbyte *v) { VSM_ENTER(vsm::EP_glVertexAttrib4Nbv); vsm::gl::VertexAttrib4Nbv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib4Nbv);
VSM_EXPORT void vsm_glVertexAttrib4Niv(GLuint index, const GLint *v) { VSM_ENTER(vsm::EP_glVertexAttrib4Niv); vsm::gl::VertexAttrib4Niv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib4Niv);
VSM_EXPORT void vsm_glVertexAttrib4Nsv(GLuint index, const GLshort *v) { VSM_ENTER(vsm::EP_glVertexAttrib4Nsv); vsm::gl::VertexAttrib4Nsv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib4Nsv);
VSM_EXPORT void vsm_glVertexAttrib4Nub(GLuint index, GLubyte x, GLubyte y, GLubyte z, GLubyte w) { VSM_ENTER(vsm::EP_glVertexAttrib4Nub); vsm::gl::VertexAttrib4Nub(index, x, y, z, w); }
VSM_SAME_AS_GL(glVertexAttrib4Nub);
VSM_EXPORT void vsm_glVertexAttrib4Nubv(GLuint index, const GLubyte *v) { VSM_ENTER(vsm::EP_glVertexAttrib4Nubv); vsm::gl::VertexAttrib4Nubv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib4Nubv);
VSM_EXPORT void vsm_glVertexAttrib4Nuiv(GLuint index, const GLuint *v) { VSM_ENTER(vsm::EP_glVertexAttrib4Nuiv); vsm::gl::VertexAttrib4Nuiv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib4Nuiv);
VSM_EXPORT void vsm_glVertexAttrib4Nusv(GLuint index, const GLushort *v) { VSM_ENTER(vsm::EP_glVertexAttrib4Nusv); vsm::gl::VertexAttrib4Nusv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib4Nusv);
VSM_EXPORT void vsm_glVertexAttrib4bv(GLuint index, const GLbyte *v) { VSM_ENTER(vsm::EP_glVertexAttrib4bv); vsm::gl::VertexAttrib4bv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib4bv);
VSM_EXPORT void vsm_glVertexAttrib4d(GLuint index, GLdouble x, GLdouble y, GLdouble z, GLdouble w) { VSM_ENTER(vsm::EP_glVertexAttrib4d); vsm::gl::VertexAttrib4d(index, x, y, z, w); }
VSM_SAME_AS_GL(glVertexAttrib4d);
VSM_EXPORT void vsm_glVertexAttrib4dv(GLuint index, const GLdouble *v) { VSM_ENTER(vsm::EP_glVertexAttrib4dv); vsm::gl::VertexAttrib4dv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib4dv);
VSM_EXPORT void vsm_glVertexAttrib4f(GLuint index, GLfloat x, GLfloat y, GLfloat z, GLfloat w) { VSM_ENTER(vsm::EP_glVertexAttrib4f); vsm::gl::VertexAttrib4f(index, x, y, z, w); }
VSM_SAME_AS_GL(glVertexAttrib4f);
VSM_EXPORT void vsm_glVertexAttrib4fv(GLuint index, const GLfloat *v) { VSM_ENTER(vsm::EP_glVertexAttrib4fv); vsm::gl::VertexAttrib4fv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib4fv);
VSM_EXPORT void vsm_glVertexAttrib4iv(GLuint index, const GLint *v) { VSM_ENTER(vsm::EP_glVertexAttrib4iv); vsm::gl::VertexAttrib4iv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib4iv);
VSM_EXPORT void vsm_glVertexAttrib4s(GLuint index, GLshort x, GLshort y, GLshort z, GLshort w) { VSM_ENTER(vsm::EP_glVertexAttrib4s); vsm::gl::VertexAttrib4s(index, x, y, z, w); }
VSM_SAME_AS_GL(glVertexAttrib4s);
VSM_EXPORT void vsm_glVertexAttrib4sv(GLuint index, const GLshort *v) { VSM_ENTER(vsm::EP_glVertexAttrib4sv); vsm::gl::VertexAttrib4sv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib4sv);
VSM_EXPORT void vsm_glVertexAttrib4ubv(GLuint index, const GLubyte *v) { VSM_ENTER(vsm::EP_glVertexAttrib4ubv); vsm::gl::VertexAttrib4ubv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib4ubv);
VSM_EXPORT void vsm_glVertexAttrib4uiv(GLuint index, const GLuint *v) { VSM_ENTER(vsm::EP_glVertexAttrib4uiv); vsm::gl::VertexAttrib4uiv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib4uiv);
VSM_EXPORT void vsm_glVertexAttrib4usv(GLuint index, const GLushort *v) { VSM_ENTER(vsm::EP_glVertexAttrib4usv); vsm::gl::VertexAttrib4usv(index, v); }
VSM_SAME_AS_GL(glVertexAttrib4usv);
VSM_EXPORT void vsm_glVertexAttribDivisor(GLuint index, GLuint divisor) { VSM_ENTER(vsm::EP_glVertexAttribDivisor); vsm::gl::VertexAttribDivisor(index, divisor); }
VSM_SAME_AS_GL(glVertexAttribDivisor);
VSM_EXPORT void vsm_glVertexAttribI1i(GLuint index, GLint x) { VSM_ENTER(vsm::EP_glVertexAttribI1i); vsm::gl::VertexAttribI1i(index, x); }
VSM_SAME_AS_GL(glVertexAttribI1i);
VSM_EXPORT void vsm_glVertexAttribI1iv(GLuint index, const GLint *v) { VSM_ENTER(vsm::EP_glVertexAttribI1iv); vsm::gl::VertexAttribI1iv(index, v); }
VSM_SAME_AS_GL(glVertexAttribI1iv);
VSM_EXPORT void vsm_glVertexAttribI1ui(GLuint index, GLuint x) { VSM_ENTER(vsm::EP_glVertexAttribI1ui); vsm::gl::VertexAttribI1ui(index, x); }
VSM_SAME_AS_GL(glVertexAttribI1ui);
VSM_EXPORT void vsm_glVertexAttribI1uiv(GLuint index, const GLuint *v) { VSM_ENTER(vsm::EP_glVertexAttribI1uiv); vsm::gl::VertexAttribI1uiv(index, v); }
VSM_SAME_AS_GL(glVertexAttribI1uiv);
VSM_EXPORT void vsm_glVertexAttribI2i(GLuint index, GLint x, GLint y) { VSM_ENTER(vsm::EP_glVertexAttribI2i); vsm::gl::VertexAttribI2i(index, x, y); }
VSM_SAME_AS_GL(glVertexAttribI2i);
VSM_EXPORT void vsm_glVertexAttribI2iv(GLuint index, const GLint *v) { VSM_ENTER(vsm::EP_glVertexAttribI2iv); vsm::gl::VertexAttribI2iv(index, v); }
VSM_SAME_AS_GL(glVertexAttribI2iv);
VSM_EXPORT void vsm_glVertexAttribI2ui(GLuint index, GLuint x, GLuint y) { VSM_ENTER(vsm::EP_glVertexAttribI2ui); vsm::gl::VertexAttribI2ui(index, x, y); }
VSM_SAME_AS_GL(glVertexAttribI2ui);
VSM_EXPORT void vsm_glVertexAttribI2uiv(GLuint index, const GLuint *v) { VSM_ENTER(vsm::EP_glVertexAttribI2uiv); vsm::gl::VertexAttribI2uiv(index, v); }
VSM_SAME_AS_GL(glVertexAttribI2uiv);
VSM_EXPORT void vsm_glVertexAttribI3i(GLuint index, GLint x, GLint y, GLint z) { VSM_ENTER(vsm::EP_glVertexAttribI3i); vsm::gl::VertexAttribI3i(index, x, y, z); }
VSM_SAME_AS_GL(glVertexAttribI3i);
VSM_EXPORT void vsm_glVertexAttribI3iv(GLuint index, const GLint *v) { VSM_ENTER(vsm::EP_glVertexAttribI3iv); vsm::gl::VertexAttribI3iv(index, v); }
VSM_SAME_AS_GL(glVertexAttribI3iv);
VSM_EXPORT void vsm_glVertexAttribI3ui(GLuint index, GLuint x, GLuint y, GLuint z) { VSM_ENTER(vsm::EP_glVertexAttribI3ui); vsm::gl::VertexAttribI3ui(index, x, y, z); }
VSM_SAME_AS_GL(glVertexAttribI3ui);
VSM_EXPORT void vsm_glVertexAttribI3uiv(GLuint index, const GLuint *v) { VSM_ENTER(vsm::EP_glVertexAttribI3uiv); vsm::gl::VertexAttribI3uiv(index, v); }
VSM_SAME_AS_GL(glVertexAttribI3uiv);
VSM_EXPORT void vsm_glVertexAttribI4bv(GLuint index, const GLbyte *v) { VSM_ENTER(vsm::EP_glVertexAttribI4bv); vsm::gl::VertexAttribI4bv(index, v); }
VSM_SAME_AS_GL(glVertexAttribI4bv);
VSM_EXPORT void vsm_glVertexAttribI4i(GLuint index, GLint x, GLint y, GLint z, GLint w) { VSM_ENTER(vsm::EP_glVertexAttribI4i); vsm::gl::VertexAttribI4i(index, x, y, z, w); }
VSM_SAME_AS_GL(glVertexAttribI4i);
VSM_EXPORT void vsm_glVertexAttribI4iv(GLuint index, const GLint *v) { VSM_ENTER(vsm::EP_glVertexAttribI4iv); vsm::gl::VertexAttribI4iv(index, v); }
VSM_SAME_AS_GL(glVertexAttribI4iv);
VSM_EXPORT void vsm_glVertexAttribI4sv(GLuint index, const GLshort *v) { VSM_ENTER(vsm::EP_glVertexAttribI4sv); vsm::gl::VertexAttribI4sv(index, v); }
VSM_SAME_AS_GL(glVertexAttribI4sv);
VSM_EXPORT void vsm_glVertexAttribI4ubv(GLuint index, const GLubyte *v) { VSM_ENTER(vsm::EP_glVertexAttribI4ubv); vsm::gl::VertexAttribI4ubv(index, v); }
VSM_SAME_AS_GL(glVertexAttribI4ubv);
VSM_EXPORT void vsm_glVertexAttribI4ui(GLuint index, GLuint x, GLuint y, GLuint z, GLuint w) { VSM_ENTER(vsm::EP_glVertexAttribI4ui); vsm::gl::VertexAttribI4ui(index, x, y, z, w); }
VSM_SAME_AS_GL(glVertexAttribI4ui);
VSM_EXPORT void vsm_glVertexAttribI4uiv(GLuint index, const GLuint *v) { VSM_ENTER(vsm::EP_glVertexAttribI4uiv); vsm::gl::VertexAttribI4uiv(index, v); }
VSM_SAME_AS_GL(glVertexAttribI4uiv);
VSM_EXPORT void vsm_glVertexAttribI4usv(GLuint index, const GLushort *v) { VSM_ENTER(vsm::EP_glVertexAttribI4usv); vsm::gl::VertexAttribI4usv(index, v); }
VSM_SAME_AS_GL(glVertexAttribI4usv);
VSM_EXPORT void vsm_glVertexAttribIPointer(GLuint index, GLint size, GLenum type, GLsizei stride, const GLvoid *pointer) { VSM_ENTER(vsm::EP_glVertexAttribIPointer); vsm::gl::VertexAttribIPointer(index, size, type, stride, pointer); }
VSM_SAME_AS_GL(glVertexAttribIPointer);
VSM_EXPORT void vsm_glVertexAttribL1d(GLuint index, GLdouble x) { VSM_ENTER(vsm::EP_glVertexAttribL1d); vsm::gl::VertexAttribL1d(index, x); }
VSM_SAME_AS_GL(glVertexAttribL1d);
VSM_EXPORT void vsm_glVertexAttribL1dv(GLuint index, const GLdouble *v) { VSM_ENTER(vsm::EP_glVertexAttribL1dv); vsm::gl::VertexAttribL1dv(index, v); }
VSM_SAME_AS_GL(glVertexAttribL1dv);
VSM_EXPORT void vsm_glVertexAttribL2d(GLuint index, GLdouble x, GLdouble y) { VSM_ENTER(vsm::EP_glVertexAttribL2d); vsm::gl::VertexAttribL2d(index, x, y); }
VSM_SAME_AS_GL(glVertexAttribL2d);
VSM_EXPORT void vsm_glVertexAttribL2dv(GLuint index, const GLdouble *v) { VSM_ENTER(vsm::EP_glVertexAttribL2dv); vsm::gl::VertexAttribL2dv(index, v); }
VSM_SAME_AS_GL(glVertexAttribL2dv);
VSM_EXPORT void vsm_glVertexAttribL3d(GLuint index, GLdouble x, GLdouble y, GLdouble z) { VSM_ENTER(vsm::EP_glVertexAttribL3d); vsm::gl::VertexAttribL3d(index, x, y, z); }
VSM_SAME_AS_GL(glVertexAttribL3d);
VSM_EXPORT void vsm_glVertexAttribL3dv(GLuint index, const GLdouble *v) { VSM_ENTER(vsm::EP_glVertexAttribL3dv); vsm::gl::VertexAttribL3dv(index, v); }
VSM_SAME_AS_GL(glVertexAttribL3dv);
VSM_EXPORT void vsm_glVertexAttribL4d(GLuint index, GLdouble x, GLdouble y, GLdouble z, GLdouble w) { VSM_ENTER(vsm::EP_glVertexAttribL4d); vsm::gl::VertexAttribL4d(index, x, y, z, w); }
VSM_SAME_AS_GL(glVertexAttribL4d);
VSM_EXPORT void vsm_glVertexAttribL4dv(GLuint index, const GLdouble *v) { VSM_ENTER(vsm::EP_glVertexAttribL4dv); vsm::gl::VertexAttribL4dv(index, v); }
VSM_SAME_AS_GL(glVertexAttribL4dv);
VSM_EXPORT void vsm_glVertexAttribLPointer(GLuint index, GLint size, GLenum type, GLsizei stride, const GLvoid *pointer) { VSM_ENTER(vsm::EP_glVertexAttribLPointer); vsm::gl::VertexAttribLPointer(index, size, type, stride, pointer); }
VSM_SAME_AS_GL(glVertexAttribLPointer);
VSM_EXPORT void vsm_glVertexAttribP1ui(GLuint index, GLenum type, GLboolean normalized, GLuint value) { VSM_ENTER(vsm::EP_glVertexAttribP1ui); vsm::gl::VertexAttribP1ui(index, type, normalized, value); }
VSM_SAME_AS_GL(glVertexAttribP1ui);
VSM_EXPORT void vsm_glVertexAttribP1uiv(GLuint index, GLenum type, GLboolean normalized, const GLuint *value) { VSM_ENTER(vsm::EP_glVertexAttribP1uiv); vsm::gl::VertexAttribP1uiv(index, type, normalized, value); }
VSM_SAME_AS_GL(glVertexAttribP1uiv);
VSM_EXPORT void vsm_glVertexAttribP2ui(GLuint index, GLenum type, GLboolean normalized, GLuint value) { VSM_ENTER(vsm::EP_glVertexAttribP2ui); vsm::gl::VertexAttribP2ui(index, type, normalized, value); }
VSM_SAME_AS_GL(glVertexAttribP2ui);
VSM_EXPORT void vsm_glVertexAttribP2uiv(GLuint index, GLenum type, GLboolean normalized, const GLuint *value) { VSM_ENTER(vsm::EP_glVertexAttribP2uiv); vsm::gl::VertexAttribP2uiv(index, type, normalized, value); }
VSM_SAME_AS_GL(glVertexAttribP2uiv);
VSM_EXPORT void vsm_glVertexAttribP3ui(GLuint index, GLenum type, GLboolean normalized, GLuint value) { VSM_ENTER(vsm::EP_glVertexAttribP3ui); vsm::gl::VertexAttribP3ui(index, type, normalized, value); }
VSM_SAME_AS_GL(glVertexAttribP3ui);
VSM_EXPORT void vsm_glVertexAttribP3uiv(GLuint index, GLenum type, GLboolean normalized, const GLuint *value) { VSM_ENTER(vsm::EP_glVertexAttribP3uiv); vsm::gl::VertexAttribP3uiv(index, type, normalized, value); }
VSM_SAME_AS_GL(glVertexAttribP3uiv);
VSM_EXPORT void vsm_glVertexAttribP4ui(GLuint index, GLenum type, GLboolean normalized, GLuint value) { VSM_ENTER(vsm::EP_glVertexAttribP4ui); vsm::gl::VertexAttribP4ui(index, type, normalized, value); }
VSM_SAME_AS_GL(glVertexAttribP4ui);
VSM_EXPORT void vsm_glVertexAttribP4uiv(GLuint index, GLenum type, GLboolean normalized, const GLuint *value) { VSM_ENTER(vsm::EP_glVertexAttribP4uiv); vsm::gl::VertexAttribP4uiv(index, type, normalized, value); }
VSM_SAME_AS_GL(glVertexAttribP4uiv);
VSM_EXPORT void vsm_glVertexAttribPointer(GLuint index, GLint size, GLenum type, GLboolean normalized, GLsizei stride, const GLvoid *pointer) { VSM_ENTER(vsm::EP_glVertexAttribPointer); vsm::gl::VertexAttribPointer(index, size, type, normalized, stride, pointer); }
VSM_SAME_AS_GL(glVertexAttribPointer);
VSM_EXPORT void vsm_glViewport(GLint x, GLint y, GLsizei width, GLsizei height) { VSM_ENTER(vsm::EP_glViewport); vsm::gl::Viewport(x, y, width, height); }
VSM_SAME_AS_GL(glViewport);
VSM_EXPORT void vsm_glWaitSync(GLsync sync, GLbitfield flags, GLuint64 timeout) { VSM_ENTER(vsm::EP_glWaitSync); vsm::gl::WaitSync(sync, flags, timeout); }
VSM_SAME_AS_GL(glWaitSync);
} // extern "C"

namespace vsm {
const EntryPointInfo gEntryPoints[EP_COUNT] = {
    {"glActiveTexture", (void *)&vsm_glActiveTexture, OWNER_CORE, 'h'},
    {"glAttachShader", (void *)&vsm_glAttachShader, OWNER_M4, 'c'},
    {"glBeginQuery", (void *)&vsm_glBeginQuery, OWNER_M7, 'w'},
    {"glBindAttribLocation", (void *)&vsm_glBindAttribLocation, OWNER_M4, 'c'},
    {"glBindBuffer", (void *)&vsm_glBindBuffer, OWNER_CORE, 'h'},
    {"glBindBufferBase", (void *)&vsm_glBindBufferBase, OWNER_CORE, 'h'},
    {"glBindBufferRange", (void *)&vsm_glBindBufferRange, OWNER_CORE, 'c'},
    {"glBindFragDataLocation", (void *)&vsm_glBindFragDataLocation, OWNER_M4, 'c'},
    {"glBindFragDataLocationIndexed", (void *)&vsm_glBindFragDataLocationIndexed, OWNER_M4, 'c'},
    {"glBindFramebuffer", (void *)&vsm_glBindFramebuffer, OWNER_CORE, 'h'},
    {"glBindRenderbuffer", (void *)&vsm_glBindRenderbuffer, OWNER_CORE, 'c'},
    {"glBindSampler", (void *)&vsm_glBindSampler, OWNER_CORE, 'h'},
    {"glBindTexture", (void *)&vsm_glBindTexture, OWNER_CORE, 'h'},
    {"glBindVertexArray", (void *)&vsm_glBindVertexArray, OWNER_CORE, 'h'},
    {"glBlendColor", (void *)&vsm_glBlendColor, OWNER_CORE, 'c'},
    {"glBlendEquation", (void *)&vsm_glBlendEquation, OWNER_CORE, 'w'},
    {"glBlendEquationSeparate", (void *)&vsm_glBlendEquationSeparate, OWNER_CORE, 'w'},
    {"glBlendEquationSeparatei", (void *)&vsm_glBlendEquationSeparatei, OWNER_CORE, 'c'},
    {"glBlendEquationi", (void *)&vsm_glBlendEquationi, OWNER_CORE, 'h'},
    {"glBlendFunc", (void *)&vsm_glBlendFunc, OWNER_CORE, 'h'},
    {"glBlendFuncSeparate", (void *)&vsm_glBlendFuncSeparate, OWNER_CORE, 'w'},
    {"glBlendFuncSeparatei", (void *)&vsm_glBlendFuncSeparatei, OWNER_CORE, 'c'},
    {"glBlendFunci", (void *)&vsm_glBlendFunci, OWNER_CORE, 'h'},
    {"glBlitFramebuffer", (void *)&vsm_glBlitFramebuffer, OWNER_M3, 'c'},
    {"glBufferData", (void *)&vsm_glBufferData, OWNER_M1, 'h'},
    {"glBufferStorage", (void *)&vsm_glBufferStorage, OWNER_M1, 'c'},
    {"glBufferSubData", (void *)&vsm_glBufferSubData, OWNER_M1, 'w'},
    {"glCheckFramebufferStatusEXT", (void *)&vsm_glCheckFramebufferStatusEXT, OWNER_M3, 'w'},
    {"glClampColor", (void *)&vsm_glClampColor, OWNER_CORE, 'c'},
    {"glClear", (void *)&vsm_glClear, OWNER_M3, 'w'},
    {"glClearBufferfi", (void *)&vsm_glClearBufferfi, OWNER_M3, 'c'},
    {"glClearBufferfv", (void *)&vsm_glClearBufferfv, OWNER_M3, 'h'},
    {"glClearBufferiv", (void *)&vsm_glClearBufferiv, OWNER_M3, 'c'},
    {"glClearBufferuiv", (void *)&vsm_glClearBufferuiv, OWNER_M3, 'c'},
    {"glClearColor", (void *)&vsm_glClearColor, OWNER_CORE, 'w'},
    {"glClearDepth", (void *)&vsm_glClearDepth, OWNER_CORE, 'c'},
    {"glClearDepthf", (void *)&vsm_glClearDepthf, OWNER_CORE, 'c'},
    {"glClearStencil", (void *)&vsm_glClearStencil, OWNER_CORE, 'c'},
    {"glClientWaitSync", (void *)&vsm_glClientWaitSync, OWNER_CORE, 'c'},
    {"glColorMask", (void *)&vsm_glColorMask, OWNER_CORE, 'w'},
    {"glColorMaski", (void *)&vsm_glColorMaski, OWNER_CORE, 'c'},
    {"glCompileShader", (void *)&vsm_glCompileShader, OWNER_M4, 'c'},
    {"glCopyBufferSubData", (void *)&vsm_glCopyBufferSubData, OWNER_M1, 'c'},
    {"glCopyTexImage2D", (void *)&vsm_glCopyTexImage2D, OWNER_M3, 'c'},
    {"glCopyTexSubImage2D", (void *)&vsm_glCopyTexSubImage2D, OWNER_M3, 'c'},
    {"glCopyTexSubImage3D", (void *)&vsm_glCopyTexSubImage3D, OWNER_M3, 'c'},
    {"glCreateProgram", (void *)&vsm_glCreateProgram, OWNER_M4, 'c'},
    {"glCreateShader", (void *)&vsm_glCreateShader, OWNER_M4, 'c'},
    {"glCullFace", (void *)&vsm_glCullFace, OWNER_CORE, 'w'},
    {"glDebugMessageCallback", (void *)&vsm_glDebugMessageCallback, OWNER_CORE, 'c'},
    {"glDeleteBuffers", (void *)&vsm_glDeleteBuffers, OWNER_CORE, 'w'},
    {"glDeleteFramebuffers", (void *)&vsm_glDeleteFramebuffers, OWNER_CORE, 'w'},
    {"glDeleteProgram", (void *)&vsm_glDeleteProgram, OWNER_M4, 'c'},
    {"glDeleteQueries", (void *)&vsm_glDeleteQueries, OWNER_CORE, 'c'},
    {"glDeleteRenderbuffers", (void *)&vsm_glDeleteRenderbuffers, OWNER_CORE, 'c'},
    {"glDeleteSamplers", (void *)&vsm_glDeleteSamplers, OWNER_CORE, 'c'},
    {"glDeleteShader", (void *)&vsm_glDeleteShader, OWNER_M4, 'c'},
    {"glDeleteSync", (void *)&vsm_glDeleteSync, OWNER_CORE, 'c'},
    {"glDeleteTextures", (void *)&vsm_glDeleteTextures, OWNER_CORE, 'w'},
    {"glDeleteVertexArrays", (void *)&vsm_glDeleteVertexArrays, OWNER_CORE, 'w'},
    {"glDepthFunc", (void *)&vsm_glDepthFunc, OWNER_CORE, 'w'},
    {"glDepthMask", (void *)&vsm_glDepthMask, OWNER_CORE, 'h'},
    {"glDepthRange", (void *)&vsm_glDepthRange, OWNER_CORE, 'c'},
    {"glDepthRangef", (void *)&vsm_glDepthRangef, OWNER_CORE, 'w'},
    {"glDetachShader", (void *)&vsm_glDetachShader, OWNER_M4, 'c'},
    {"glDisable", (void *)&vsm_glDisable, OWNER_CORE, 'h'},
    {"glDisableVertexAttribArray", (void *)&vsm_glDisableVertexAttribArray, OWNER_CORE, 'c'},
    {"glDisablei", (void *)&vsm_glDisablei, OWNER_CORE, 'c'},
    {"glDrawArrays", (void *)&vsm_glDrawArrays, OWNER_M6, 'h'},
    {"glDrawArraysIndirect", (void *)&vsm_glDrawArraysIndirect, OWNER_M6, 'c'},
    {"glDrawArraysInstanced", (void *)&vsm_glDrawArraysInstanced, OWNER_M6, 'c'},
    {"glDrawBuffer", (void *)&vsm_glDrawBuffer, OWNER_CORE, 'w'},
    {"glDrawBuffers", (void *)&vsm_glDrawBuffers, OWNER_CORE, 'w'},
    {"glDrawElements", (void *)&vsm_glDrawElements, OWNER_M6, 'h'},
    {"glDrawElementsBaseVertex", (void *)&vsm_glDrawElementsBaseVertex, OWNER_M6, 'w'},
    {"glDrawElementsIndirect", (void *)&vsm_glDrawElementsIndirect, OWNER_M6, 'c'},
    {"glDrawElementsInstanced", (void *)&vsm_glDrawElementsInstanced, OWNER_M6, 'w'},
    {"glDrawElementsInstancedBaseVertex", (void *)&vsm_glDrawElementsInstancedBaseVertex, OWNER_M6, 'c'},
    {"glDrawRangeElements", (void *)&vsm_glDrawRangeElements, OWNER_M6, 'c'},
    {"glDrawRangeElementsBaseVertex", (void *)&vsm_glDrawRangeElementsBaseVertex, OWNER_M6, 'c'},
    {"glEnable", (void *)&vsm_glEnable, OWNER_CORE, 'h'},
    {"glEnableVertexAttribArray", (void *)&vsm_glEnableVertexAttribArray, OWNER_CORE, 'w'},
    {"glEnablei", (void *)&vsm_glEnablei, OWNER_CORE, 'c'},
    {"glEndQuery", (void *)&vsm_glEndQuery, OWNER_M7, 'w'},
    {"glFenceSync", (void *)&vsm_glFenceSync, OWNER_CORE, 'c'},
    {"glFinish", (void *)&vsm_glFinish, OWNER_CORE, 'c'},
    {"glFlush", (void *)&vsm_glFlush, OWNER_CORE, 'c'},
    {"glFlushMappedBufferRange", (void *)&vsm_glFlushMappedBufferRange, OWNER_M1, 'c'},
    {"glFramebufferRenderbuffer", (void *)&vsm_glFramebufferRenderbuffer, OWNER_CORE, 'c'},
    {"glFramebufferTexture", (void *)&vsm_glFramebufferTexture, OWNER_CORE, 'c'},
    {"glFramebufferTexture2D", (void *)&vsm_glFramebufferTexture2D, OWNER_CORE, 'w'},
    {"glFramebufferTexture3D", (void *)&vsm_glFramebufferTexture3D, OWNER_CORE, 'c'},
    {"glFramebufferTextureLayer", (void *)&vsm_glFramebufferTextureLayer, OWNER_CORE, 'c'},
    {"glFrontFace", (void *)&vsm_glFrontFace, OWNER_CORE, 'c'},
    {"glGenBuffers", (void *)&vsm_glGenBuffers, OWNER_CORE, 'w'},
    {"glGenFramebuffers", (void *)&vsm_glGenFramebuffers, OWNER_CORE, 'w'},
    {"glGenQueries", (void *)&vsm_glGenQueries, OWNER_CORE, 'c'},
    {"glGenRenderbuffers", (void *)&vsm_glGenRenderbuffers, OWNER_CORE, 'c'},
    {"glGenSamplers", (void *)&vsm_glGenSamplers, OWNER_CORE, 'c'},
    {"glGenTextures", (void *)&vsm_glGenTextures, OWNER_CORE, 'w'},
    {"glGenVertexArrays", (void *)&vsm_glGenVertexArrays, OWNER_CORE, 'w'},
    {"glGenerateMipmap", (void *)&vsm_glGenerateMipmap, OWNER_M2, 'w'},
    {"glGetActiveAttrib", (void *)&vsm_glGetActiveAttrib, OWNER_M4, 'c'},
    {"glGetActiveUniform", (void *)&vsm_glGetActiveUniform, OWNER_M4, 'c'},
    {"glGetActiveUniformBlockName", (void *)&vsm_glGetActiveUniformBlockName, OWNER_M4, 'c'},
    {"glGetActiveUniformBlockiv", (void *)&vsm_glGetActiveUniformBlockiv, OWNER_M4, 'c'},
    {"glGetActiveUniformName", (void *)&vsm_glGetActiveUniformName, OWNER_M4, 'c'},
    {"glGetActiveUniformsiv", (void *)&vsm_glGetActiveUniformsiv, OWNER_M4, 'c'},
    {"glGetAttachedShaders", (void *)&vsm_glGetAttachedShaders, OWNER_M4, 'c'},
    {"glGetAttribLocation", (void *)&vsm_glGetAttribLocation, OWNER_M4, 'c'},
    {"glGetBooleani_v", (void *)&vsm_glGetBooleani_v, OWNER_CORE, 'c'},
    {"glGetBooleanv", (void *)&vsm_glGetBooleanv, OWNER_CORE, 'w'},
    {"glGetBufferParameteri64v", (void *)&vsm_glGetBufferParameteri64v, OWNER_CORE, 'c'},
    {"glGetBufferParameteriv", (void *)&vsm_glGetBufferParameteriv, OWNER_CORE, 'c'},
    {"glGetBufferPointerv", (void *)&vsm_glGetBufferPointerv, OWNER_CORE, 'c'},
    {"glGetBufferSubData", (void *)&vsm_glGetBufferSubData, OWNER_M1, 'w'},
    {"glGetDoublei_v", (void *)&vsm_glGetDoublei_v, OWNER_CORE, 'c'},
    {"glGetDoublev", (void *)&vsm_glGetDoublev, OWNER_CORE, 'c'},
    {"glGetError", (void *)&vsm_glGetError, OWNER_CORE, 'w'},
    {"glGetFloati_v", (void *)&vsm_glGetFloati_v, OWNER_CORE, 'c'},
    {"glGetFloatv", (void *)&vsm_glGetFloatv, OWNER_CORE, 'c'},
    {"glGetFragDataIndex", (void *)&vsm_glGetFragDataIndex, OWNER_M4, 'c'},
    {"glGetFragDataLocation", (void *)&vsm_glGetFragDataLocation, OWNER_M4, 'c'},
    {"glGetFramebufferAttachmentParameteriv", (void *)&vsm_glGetFramebufferAttachmentParameteriv, OWNER_CORE, 'c'},
    {"glGetInteger64i_v", (void *)&vsm_glGetInteger64i_v, OWNER_CORE, 'c'},
    {"glGetInteger64v", (void *)&vsm_glGetInteger64v, OWNER_CORE, 'c'},
    {"glGetIntegeri_v", (void *)&vsm_glGetIntegeri_v, OWNER_CORE, 'c'},
    {"glGetIntegerv", (void *)&vsm_glGetIntegerv, OWNER_CORE, 'w'},
    {"glGetInternalformativ", (void *)&vsm_glGetInternalformativ, OWNER_CORE, 'c'},
    {"glGetMultisamplefv", (void *)&vsm_glGetMultisamplefv, OWNER_CORE, 'c'},
    {"glGetProgramBinary", (void *)&vsm_glGetProgramBinary, OWNER_M4, 'c'},
    {"glGetProgramInfoLog", (void *)&vsm_glGetProgramInfoLog, OWNER_M4, 'c'},
    {"glGetProgramiv", (void *)&vsm_glGetProgramiv, OWNER_M4, 'c'},
    {"glGetQueryObjecti64v", (void *)&vsm_glGetQueryObjecti64v, OWNER_M7, 'c'},
    {"glGetQueryObjectiv", (void *)&vsm_glGetQueryObjectiv, OWNER_M7, 'w'},
    {"glGetQueryObjectui64v", (void *)&vsm_glGetQueryObjectui64v, OWNER_M7, 'c'},
    {"glGetQueryObjectuiv", (void *)&vsm_glGetQueryObjectuiv, OWNER_M7, 'c'},
    {"glGetQueryiv", (void *)&vsm_glGetQueryiv, OWNER_CORE, 'c'},
    {"glGetRenderbufferParameteriv", (void *)&vsm_glGetRenderbufferParameteriv, OWNER_CORE, 'c'},
    {"glGetSamplerParameterIiv", (void *)&vsm_glGetSamplerParameterIiv, OWNER_CORE, 'c'},
    {"glGetSamplerParameterIuiv", (void *)&vsm_glGetSamplerParameterIuiv, OWNER_CORE, 'c'},
    {"glGetSamplerParameterfv", (void *)&vsm_glGetSamplerParameterfv, OWNER_CORE, 'c'},
    {"glGetSamplerParameteriv", (void *)&vsm_glGetSamplerParameteriv, OWNER_CORE, 'c'},
    {"glGetShaderInfoLog", (void *)&vsm_glGetShaderInfoLog, OWNER_M4, 'c'},
    {"glGetShaderPrecisionFormat", (void *)&vsm_glGetShaderPrecisionFormat, OWNER_CORE, 'c'},
    {"glGetShaderSource", (void *)&vsm_glGetShaderSource, OWNER_M4, 'c'},
    {"glGetShaderiv", (void *)&vsm_glGetShaderiv, OWNER_M4, 'c'},
    {"glGetString", (void *)&vsm_glGetString, OWNER_CORE, 'c'},
    {"glGetStringi", (void *)&vsm_glGetStringi, OWNER_CORE, 'c'},
    {"glGetSynciv", (void *)&vsm_glGetSynciv, OWNER_CORE, 'c'},
    {"glGetTexImage", (void *)&vsm_glGetTexImage, OWNER_M2, 'c'},
    {"glGetTexLevelParameterfv", (void *)&vsm_glGetTexLevelParameterfv, OWNER_M2, 'c'},
    {"glGetTexLevelParameteriv", (void *)&vsm_glGetTexLevelParameteriv, OWNER_M2, 'c'},
    {"glGetTexParameterIiv", (void *)&vsm_glGetTexParameterIiv, OWNER_CORE, 'c'},
    {"glGetTexParameterIuiv", (void *)&vsm_glGetTexParameterIuiv, OWNER_CORE, 'c'},
    {"glGetTexParameterfv", (void *)&vsm_glGetTexParameterfv, OWNER_CORE, 'c'},
    {"glGetTexParameteriv", (void *)&vsm_glGetTexParameteriv, OWNER_CORE, 'w'},
    {"glGetTextureSubImage", (void *)&vsm_glGetTextureSubImage, OWNER_M2, 'c'},
    {"glGetUniformBlockIndex", (void *)&vsm_glGetUniformBlockIndex, OWNER_M4, 'c'},
    {"glGetUniformIndices", (void *)&vsm_glGetUniformIndices, OWNER_M4, 'c'},
    {"glGetUniformLocation", (void *)&vsm_glGetUniformLocation, OWNER_M4, 'w'},
    {"glGetUniformfv", (void *)&vsm_glGetUniformfv, OWNER_M4, 'c'},
    {"glGetUniformiv", (void *)&vsm_glGetUniformiv, OWNER_M4, 'c'},
    {"glGetUniformuiv", (void *)&vsm_glGetUniformuiv, OWNER_M4, 'c'},
    {"glGetVertexAttribIiv", (void *)&vsm_glGetVertexAttribIiv, OWNER_CORE, 'c'},
    {"glGetVertexAttribIuiv", (void *)&vsm_glGetVertexAttribIuiv, OWNER_CORE, 'c'},
    {"glGetVertexAttribLdv", (void *)&vsm_glGetVertexAttribLdv, OWNER_CORE, 'c'},
    {"glGetVertexAttribPointerv", (void *)&vsm_glGetVertexAttribPointerv, OWNER_CORE, 'c'},
    {"glGetVertexAttribdv", (void *)&vsm_glGetVertexAttribdv, OWNER_CORE, 'c'},
    {"glGetVertexAttribfv", (void *)&vsm_glGetVertexAttribfv, OWNER_CORE, 'c'},
    {"glGetVertexAttribiv", (void *)&vsm_glGetVertexAttribiv, OWNER_CORE, 'c'},
    {"glHint", (void *)&vsm_glHint, OWNER_CORE, 'w'},
    {"glIsBuffer", (void *)&vsm_glIsBuffer, OWNER_CORE, 'c'},
    {"glIsEnabled", (void *)&vsm_glIsEnabled, OWNER_CORE, 'w'},
    {"glIsEnabledi", (void *)&vsm_glIsEnabledi, OWNER_CORE, 'c'},
    {"glIsFramebuffer", (void *)&vsm_glIsFramebuffer, OWNER_CORE, 'c'},
    {"glIsProgram", (void *)&vsm_glIsProgram, OWNER_CORE, 'c'},
    {"glIsQuery", (void *)&vsm_glIsQuery, OWNER_CORE, 'c'},
    {"glIsRenderbuffer", (void *)&vsm_glIsRenderbuffer, OWNER_CORE, 'c'},
    {"glIsSampler", (void *)&vsm_glIsSampler, OWNER_CORE, 'c'},
    {"glIsShader", (void *)&vsm_glIsShader, OWNER_CORE, 'c'},
    {"glIsSync", (void *)&vsm_glIsSync, OWNER_CORE, 'c'},
    {"glIsTexture", (void *)&vsm_glIsTexture, OWNER_CORE, 'c'},
    {"glIsVertexArray", (void *)&vsm_glIsVertexArray, OWNER_CORE, 'c'},
    {"glLineWidth", (void *)&vsm_glLineWidth, OWNER_CORE, 'w'},
    {"glLinkProgram", (void *)&vsm_glLinkProgram, OWNER_M4, 'c'},
    {"glLogicOp", (void *)&vsm_glLogicOp, OWNER_CORE, 'c'},
    {"glMapBuffer", (void *)&vsm_glMapBuffer, OWNER_M1, 'c'},
    {"glMapBufferRange", (void *)&vsm_glMapBufferRange, OWNER_M1, 'h'},
    {"glMinSampleShading", (void *)&vsm_glMinSampleShading, OWNER_CORE, 'c'},
    {"glMultiDrawArrays", (void *)&vsm_glMultiDrawArrays, OWNER_M6, 'c'},
    {"glMultiDrawElements", (void *)&vsm_glMultiDrawElements, OWNER_M6, 'h'},
    {"glMultiDrawElementsBaseVertex", (void *)&vsm_glMultiDrawElementsBaseVertex, OWNER_M6, 'c'},
    {"glPixelStoref", (void *)&vsm_glPixelStoref, OWNER_CORE, 'c'},
    {"glPixelStorei", (void *)&vsm_glPixelStorei, OWNER_CORE, 'c'},
    {"glPointParameterf", (void *)&vsm_glPointParameterf, OWNER_CORE, 'c'},
    {"glPointParameterfv", (void *)&vsm_glPointParameterfv, OWNER_CORE, 'c'},
    {"glPointParameteri", (void *)&vsm_glPointParameteri, OWNER_CORE, 'c'},
    {"glPointParameteriv", (void *)&vsm_glPointParameteriv, OWNER_CORE, 'c'},
    {"glPointSize", (void *)&vsm_glPointSize, OWNER_CORE, 'c'},
    {"glPolygonMode", (void *)&vsm_glPolygonMode, OWNER_CORE, 'w'},
    {"glPolygonOffset", (void *)&vsm_glPolygonOffset, OWNER_CORE, 'c'},
    {"glPrimitiveRestartIndex", (void *)&vsm_glPrimitiveRestartIndex, OWNER_CORE, 'c'},
    {"glProgramBinary", (void *)&vsm_glProgramBinary, OWNER_M4, 'c'},
    {"glProgramParameteri", (void *)&vsm_glProgramParameteri, OWNER_M4, 'c'},
    {"glProgramUniform1f", (void *)&vsm_glProgramUniform1f, OWNER_M4, 'c'},
    {"glProgramUniform1fv", (void *)&vsm_glProgramUniform1fv, OWNER_M4, 'c'},
    {"glProgramUniform1i", (void *)&vsm_glProgramUniform1i, OWNER_M4, 'c'},
    {"glProgramUniform1iv", (void *)&vsm_glProgramUniform1iv, OWNER_M4, 'c'},
    {"glProgramUniform1ui", (void *)&vsm_glProgramUniform1ui, OWNER_M4, 'c'},
    {"glProgramUniform1uiv", (void *)&vsm_glProgramUniform1uiv, OWNER_M4, 'c'},
    {"glProgramUniform2f", (void *)&vsm_glProgramUniform2f, OWNER_M4, 'c'},
    {"glProgramUniform2fv", (void *)&vsm_glProgramUniform2fv, OWNER_M4, 'c'},
    {"glProgramUniform2i", (void *)&vsm_glProgramUniform2i, OWNER_M4, 'c'},
    {"glProgramUniform2iv", (void *)&vsm_glProgramUniform2iv, OWNER_M4, 'c'},
    {"glProgramUniform2ui", (void *)&vsm_glProgramUniform2ui, OWNER_M4, 'c'},
    {"glProgramUniform2uiv", (void *)&vsm_glProgramUniform2uiv, OWNER_M4, 'c'},
    {"glProgramUniform3f", (void *)&vsm_glProgramUniform3f, OWNER_M4, 'c'},
    {"glProgramUniform3fv", (void *)&vsm_glProgramUniform3fv, OWNER_M4, 'c'},
    {"glProgramUniform3i", (void *)&vsm_glProgramUniform3i, OWNER_M4, 'c'},
    {"glProgramUniform3iv", (void *)&vsm_glProgramUniform3iv, OWNER_M4, 'c'},
    {"glProgramUniform3ui", (void *)&vsm_glProgramUniform3ui, OWNER_M4, 'c'},
    {"glProgramUniform3uiv", (void *)&vsm_glProgramUniform3uiv, OWNER_M4, 'c'},
    {"glProgramUniform4f", (void *)&vsm_glProgramUniform4f, OWNER_M4, 'c'},
    {"glProgramUniform4fv", (void *)&vsm_glProgramUniform4fv, OWNER_M4, 'c'},
    {"glProgramUniform4i", (void *)&vsm_glProgramUniform4i, OWNER_M4, 'c'},
    {"glProgramUniform4iv", (void *)&vsm_glProgramUniform4iv, OWNER_M4, 'c'},
    {"glProgramUniform4ui", (void *)&vsm_glProgramUniform4ui, OWNER_M4, 'c'},
    {"glProgramUniform4uiv", (void *)&vsm_glProgramUniform4uiv, OWNER_M4, 'c'},
    {"glProgramUniformMatrix2fv", (void *)&vsm_glProgramUniformMatrix2fv, OWNER_M4, 'c'},
    {"glProgramUniformMatrix2x3fv", (void *)&vsm_glProgramUniformMatrix2x3fv, OWNER_M4, 'c'},
    {"glProgramUniformMatrix2x4fv", (void *)&vsm_glProgramUniformMatrix2x4fv, OWNER_M4, 'c'},
    {"glProgramUniformMatrix3fv", (void *)&vsm_glProgramUniformMatrix3fv, OWNER_M4, 'c'},
    {"glProgramUniformMatrix3x2fv", (void *)&vsm_glProgramUniformMatrix3x2fv, OWNER_M4, 'c'},
    {"glProgramUniformMatrix3x4fv", (void *)&vsm_glProgramUniformMatrix3x4fv, OWNER_M4, 'c'},
    {"glProgramUniformMatrix4fv", (void *)&vsm_glProgramUniformMatrix4fv, OWNER_M4, 'c'},
    {"glProgramUniformMatrix4x2fv", (void *)&vsm_glProgramUniformMatrix4x2fv, OWNER_M4, 'c'},
    {"glProgramUniformMatrix4x3fv", (void *)&vsm_glProgramUniformMatrix4x3fv, OWNER_M4, 'c'},
    {"glProvokingVertex", (void *)&vsm_glProvokingVertex, OWNER_CORE, 'c'},
    {"glQueryCounter", (void *)&vsm_glQueryCounter, OWNER_M7, 'c'},
    {"glReadBuffer", (void *)&vsm_glReadBuffer, OWNER_CORE, 'c'},
    {"glReadPixels", (void *)&vsm_glReadPixels, OWNER_M7, 'w'},
    {"glReleaseShaderCompiler", (void *)&vsm_glReleaseShaderCompiler, OWNER_CORE, 'c'},
    {"glRenderbufferStorage", (void *)&vsm_glRenderbufferStorage, OWNER_M2, 'c'},
    {"glRenderbufferStorageMultisample", (void *)&vsm_glRenderbufferStorageMultisample, OWNER_M2, 'c'},
    {"glSampleCoverage", (void *)&vsm_glSampleCoverage, OWNER_CORE, 'c'},
    {"glSampleMaski", (void *)&vsm_glSampleMaski, OWNER_CORE, 'c'},
    {"glSamplerParameterIiv", (void *)&vsm_glSamplerParameterIiv, OWNER_CORE, 'c'},
    {"glSamplerParameterIuiv", (void *)&vsm_glSamplerParameterIuiv, OWNER_CORE, 'c'},
    {"glSamplerParameterf", (void *)&vsm_glSamplerParameterf, OWNER_CORE, 'c'},
    {"glSamplerParameterfv", (void *)&vsm_glSamplerParameterfv, OWNER_CORE, 'c'},
    {"glSamplerParameteri", (void *)&vsm_glSamplerParameteri, OWNER_CORE, 'c'},
    {"glSamplerParameteriv", (void *)&vsm_glSamplerParameteriv, OWNER_CORE, 'c'},
    {"glScissor", (void *)&vsm_glScissor, OWNER_CORE, 'w'},
    {"glShaderSource", (void *)&vsm_glShaderSource, OWNER_M4, 'c'},
    {"glStencilFunc", (void *)&vsm_glStencilFunc, OWNER_CORE, 'w'},
    {"glStencilFuncSeparate", (void *)&vsm_glStencilFuncSeparate, OWNER_CORE, 'c'},
    {"glStencilMask", (void *)&vsm_glStencilMask, OWNER_CORE, 'w'},
    {"glStencilMaskSeparate", (void *)&vsm_glStencilMaskSeparate, OWNER_CORE, 'c'},
    {"glStencilOp", (void *)&vsm_glStencilOp, OWNER_CORE, 'w'},
    {"glStencilOpSeparate", (void *)&vsm_glStencilOpSeparate, OWNER_CORE, 'c'},
    {"glTexImage2D", (void *)&vsm_glTexImage2D, OWNER_M2, 'w'},
    {"glTexImage2DMultisample", (void *)&vsm_glTexImage2DMultisample, OWNER_M2, 'c'},
    {"glTexImage3D", (void *)&vsm_glTexImage3D, OWNER_M2, 'c'},
    {"glTexImage3DMultisample", (void *)&vsm_glTexImage3DMultisample, OWNER_M2, 'c'},
    {"glTexParameterIiv", (void *)&vsm_glTexParameterIiv, OWNER_CORE, 'c'},
    {"glTexParameterIuiv", (void *)&vsm_glTexParameterIuiv, OWNER_CORE, 'c'},
    {"glTexParameterf", (void *)&vsm_glTexParameterf, OWNER_CORE, 'w'},
    {"glTexParameterfv", (void *)&vsm_glTexParameterfv, OWNER_CORE, 'c'},
    {"glTexParameteri", (void *)&vsm_glTexParameteri, OWNER_CORE, 'w'},
    {"glTexParameteriv", (void *)&vsm_glTexParameteriv, OWNER_CORE, 'c'},
    {"glTexStorage2D", (void *)&vsm_glTexStorage2D, OWNER_M2, 'c'},
    {"glTexStorage3D", (void *)&vsm_glTexStorage3D, OWNER_M2, 'c'},
    {"glTexSubImage2D", (void *)&vsm_glTexSubImage2D, OWNER_M2, 'w'},
    {"glTexSubImage3D", (void *)&vsm_glTexSubImage3D, OWNER_M2, 'c'},
    {"glUniform1f", (void *)&vsm_glUniform1f, OWNER_M4, 'h'},
    {"glUniform1fv", (void *)&vsm_glUniform1fv, OWNER_M4, 'h'},
    {"glUniform1i", (void *)&vsm_glUniform1i, OWNER_M4, 'h'},
    {"glUniform1iv", (void *)&vsm_glUniform1iv, OWNER_M4, 'c'},
    {"glUniform1ui", (void *)&vsm_glUniform1ui, OWNER_M4, 'c'},
    {"glUniform1uiv", (void *)&vsm_glUniform1uiv, OWNER_M4, 'c'},
    {"glUniform2f", (void *)&vsm_glUniform2f, OWNER_M4, 'h'},
    {"glUniform2fv", (void *)&vsm_glUniform2fv, OWNER_M4, 'w'},
    {"glUniform2i", (void *)&vsm_glUniform2i, OWNER_M4, 'c'},
    {"glUniform2iv", (void *)&vsm_glUniform2iv, OWNER_M4, 'c'},
    {"glUniform2ui", (void *)&vsm_glUniform2ui, OWNER_M4, 'c'},
    {"glUniform2uiv", (void *)&vsm_glUniform2uiv, OWNER_M4, 'c'},
    {"glUniform3f", (void *)&vsm_glUniform3f, OWNER_M4, 'h'},
    {"glUniform3fv", (void *)&vsm_glUniform3fv, OWNER_M4, 'h'},
    {"glUniform3i", (void *)&vsm_glUniform3i, OWNER_M4, 'w'},
    {"glUniform3iv", (void *)&vsm_glUniform3iv, OWNER_M4, 'c'},
    {"glUniform3ui", (void *)&vsm_glUniform3ui, OWNER_M4, 'c'},
    {"glUniform3uiv", (void *)&vsm_glUniform3uiv, OWNER_M4, 'c'},
    {"glUniform4f", (void *)&vsm_glUniform4f, OWNER_M4, 'h'},
    {"glUniform4fv", (void *)&vsm_glUniform4fv, OWNER_M4, 'w'},
    {"glUniform4i", (void *)&vsm_glUniform4i, OWNER_M4, 'c'},
    {"glUniform4iv", (void *)&vsm_glUniform4iv, OWNER_M4, 'c'},
    {"glUniform4ui", (void *)&vsm_glUniform4ui, OWNER_M4, 'c'},
    {"glUniform4uiv", (void *)&vsm_glUniform4uiv, OWNER_M4, 'c'},
    {"glUniformBlockBinding", (void *)&vsm_glUniformBlockBinding, OWNER_M4, 'c'},
    {"glUniformMatrix2fv", (void *)&vsm_glUniformMatrix2fv, OWNER_M4, 'c'},
    {"glUniformMatrix2x3fv", (void *)&vsm_glUniformMatrix2x3fv, OWNER_M4, 'c'},
    {"glUniformMatrix2x4fv", (void *)&vsm_glUniformMatrix2x4fv, OWNER_M4, 'c'},
    {"glUniformMatrix3fv", (void *)&vsm_glUniformMatrix3fv, OWNER_M4, 'c'},
    {"glUniformMatrix3x2fv", (void *)&vsm_glUniformMatrix3x2fv, OWNER_M4, 'c'},
    {"glUniformMatrix3x4fv", (void *)&vsm_glUniformMatrix3x4fv, OWNER_M4, 'c'},
    {"glUniformMatrix4fv", (void *)&vsm_glUniformMatrix4fv, OWNER_M4, 'h'},
    {"glUniformMatrix4x2fv", (void *)&vsm_glUniformMatrix4x2fv, OWNER_M4, 'c'},
    {"glUniformMatrix4x3fv", (void *)&vsm_glUniformMatrix4x3fv, OWNER_M4, 'w'},
    {"glUnmapBuffer", (void *)&vsm_glUnmapBuffer, OWNER_M1, 'h'},
    {"glUseProgram", (void *)&vsm_glUseProgram, OWNER_CORE, 'h'},
    {"glValidateProgram", (void *)&vsm_glValidateProgram, OWNER_M4, 'c'},
    {"glVertexAttrib1d", (void *)&vsm_glVertexAttrib1d, OWNER_CORE, 'c'},
    {"glVertexAttrib1dv", (void *)&vsm_glVertexAttrib1dv, OWNER_CORE, 'c'},
    {"glVertexAttrib1f", (void *)&vsm_glVertexAttrib1f, OWNER_CORE, 'c'},
    {"glVertexAttrib1fv", (void *)&vsm_glVertexAttrib1fv, OWNER_CORE, 'c'},
    {"glVertexAttrib1s", (void *)&vsm_glVertexAttrib1s, OWNER_CORE, 'c'},
    {"glVertexAttrib1sv", (void *)&vsm_glVertexAttrib1sv, OWNER_CORE, 'c'},
    {"glVertexAttrib2d", (void *)&vsm_glVertexAttrib2d, OWNER_CORE, 'c'},
    {"glVertexAttrib2dv", (void *)&vsm_glVertexAttrib2dv, OWNER_CORE, 'c'},
    {"glVertexAttrib2f", (void *)&vsm_glVertexAttrib2f, OWNER_CORE, 'c'},
    {"glVertexAttrib2fv", (void *)&vsm_glVertexAttrib2fv, OWNER_CORE, 'c'},
    {"glVertexAttrib2s", (void *)&vsm_glVertexAttrib2s, OWNER_CORE, 'c'},
    {"glVertexAttrib2sv", (void *)&vsm_glVertexAttrib2sv, OWNER_CORE, 'c'},
    {"glVertexAttrib3d", (void *)&vsm_glVertexAttrib3d, OWNER_CORE, 'c'},
    {"glVertexAttrib3dv", (void *)&vsm_glVertexAttrib3dv, OWNER_CORE, 'c'},
    {"glVertexAttrib3f", (void *)&vsm_glVertexAttrib3f, OWNER_CORE, 'c'},
    {"glVertexAttrib3fv", (void *)&vsm_glVertexAttrib3fv, OWNER_CORE, 'c'},
    {"glVertexAttrib3s", (void *)&vsm_glVertexAttrib3s, OWNER_CORE, 'c'},
    {"glVertexAttrib3sv", (void *)&vsm_glVertexAttrib3sv, OWNER_CORE, 'c'},
    {"glVertexAttrib4Nbv", (void *)&vsm_glVertexAttrib4Nbv, OWNER_CORE, 'c'},
    {"glVertexAttrib4Niv", (void *)&vsm_glVertexAttrib4Niv, OWNER_CORE, 'c'},
    {"glVertexAttrib4Nsv", (void *)&vsm_glVertexAttrib4Nsv, OWNER_CORE, 'c'},
    {"glVertexAttrib4Nub", (void *)&vsm_glVertexAttrib4Nub, OWNER_CORE, 'c'},
    {"glVertexAttrib4Nubv", (void *)&vsm_glVertexAttrib4Nubv, OWNER_CORE, 'c'},
    {"glVertexAttrib4Nuiv", (void *)&vsm_glVertexAttrib4Nuiv, OWNER_CORE, 'c'},
    {"glVertexAttrib4Nusv", (void *)&vsm_glVertexAttrib4Nusv, OWNER_CORE, 'c'},
    {"glVertexAttrib4bv", (void *)&vsm_glVertexAttrib4bv, OWNER_CORE, 'c'},
    {"glVertexAttrib4d", (void *)&vsm_glVertexAttrib4d, OWNER_CORE, 'c'},
    {"glVertexAttrib4dv", (void *)&vsm_glVertexAttrib4dv, OWNER_CORE, 'c'},
    {"glVertexAttrib4f", (void *)&vsm_glVertexAttrib4f, OWNER_CORE, 'c'},
    {"glVertexAttrib4fv", (void *)&vsm_glVertexAttrib4fv, OWNER_CORE, 'c'},
    {"glVertexAttrib4iv", (void *)&vsm_glVertexAttrib4iv, OWNER_CORE, 'c'},
    {"glVertexAttrib4s", (void *)&vsm_glVertexAttrib4s, OWNER_CORE, 'c'},
    {"glVertexAttrib4sv", (void *)&vsm_glVertexAttrib4sv, OWNER_CORE, 'c'},
    {"glVertexAttrib4ubv", (void *)&vsm_glVertexAttrib4ubv, OWNER_CORE, 'c'},
    {"glVertexAttrib4uiv", (void *)&vsm_glVertexAttrib4uiv, OWNER_CORE, 'c'},
    {"glVertexAttrib4usv", (void *)&vsm_glVertexAttrib4usv, OWNER_CORE, 'c'},
    {"glVertexAttribDivisor", (void *)&vsm_glVertexAttribDivisor, OWNER_CORE, 'c'},
    {"glVertexAttribI1i", (void *)&vsm_glVertexAttribI1i, OWNER_CORE, 'c'},
    {"glVertexAttribI1iv", (void *)&vsm_glVertexAttribI1iv, OWNER_CORE, 'c'},
    {"glVertexAttribI1ui", (void *)&vsm_glVertexAttribI1ui, OWNER_CORE, 'c'},
    {"glVertexAttribI1uiv", (void *)&vsm_glVertexAttribI1uiv, OWNER_CORE, 'c'},
    {"glVertexAttribI2i", (void *)&vsm_glVertexAttribI2i, OWNER_CORE, 'c'},
    {"glVertexAttribI2iv", (void *)&vsm_glVertexAttribI2iv, OWNER_CORE, 'c'},
    {"glVertexAttribI2ui", (void *)&vsm_glVertexAttribI2ui, OWNER_CORE, 'c'},
    {"glVertexAttribI2uiv", (void *)&vsm_glVertexAttribI2uiv, OWNER_CORE, 'c'},
    {"glVertexAttribI3i", (void *)&vsm_glVertexAttribI3i, OWNER_CORE, 'c'},
    {"glVertexAttribI3iv", (void *)&vsm_glVertexAttribI3iv, OWNER_CORE, 'c'},
    {"glVertexAttribI3ui", (void *)&vsm_glVertexAttribI3ui, OWNER_CORE, 'c'},
    {"glVertexAttribI3uiv", (void *)&vsm_glVertexAttribI3uiv, OWNER_CORE, 'c'},
    {"glVertexAttribI4bv", (void *)&vsm_glVertexAttribI4bv, OWNER_CORE, 'c'},
    {"glVertexAttribI4i", (void *)&vsm_glVertexAttribI4i, OWNER_CORE, 'c'},
    {"glVertexAttribI4iv", (void *)&vsm_glVertexAttribI4iv, OWNER_CORE, 'c'},
    {"glVertexAttribI4sv", (void *)&vsm_glVertexAttribI4sv, OWNER_CORE, 'c'},
    {"glVertexAttribI4ubv", (void *)&vsm_glVertexAttribI4ubv, OWNER_CORE, 'c'},
    {"glVertexAttribI4ui", (void *)&vsm_glVertexAttribI4ui, OWNER_CORE, 'c'},
    {"glVertexAttribI4uiv", (void *)&vsm_glVertexAttribI4uiv, OWNER_CORE, 'c'},
    {"glVertexAttribI4usv", (void *)&vsm_glVertexAttribI4usv, OWNER_CORE, 'c'},
    {"glVertexAttribIPointer", (void *)&vsm_glVertexAttribIPointer, OWNER_CORE, 'w'},
    {"glVertexAttribL1d", (void *)&vsm_glVertexAttribL1d, OWNER_CORE, 'c'},
    {"glVertexAttribL1dv", (void *)&vsm_glVertexAttribL1dv, OWNER_CORE, 'c'},
    {"glVertexAttribL2d", (void *)&vsm_glVertexAttribL2d, OWNER_CORE, 'c'},
    {"glVertexAttribL2dv", (void *)&vsm_glVertexAttribL2dv, OWNER_CORE, 'c'},
    {"glVertexAttribL3d", (void *)&vsm_glVertexAttribL3d, OWNER_CORE, 'c'},
    {"glVertexAttribL3dv", (void *)&vsm_glVertexAttribL3dv, OWNER_CORE, 'c'},
    {"glVertexAttribL4d", (void *)&vsm_glVertexAttribL4d, OWNER_CORE, 'c'},
    {"glVertexAttribL4dv", (void *)&vsm_glVertexAttribL4dv, OWNER_CORE, 'c'},
    {"glVertexAttribLPointer", (void *)&vsm_glVertexAttribLPointer, OWNER_CORE, 'c'},
    {"glVertexAttribP1ui", (void *)&vsm_glVertexAttribP1ui, OWNER_CORE, 'c'},
    {"glVertexAttribP1uiv", (void *)&vsm_glVertexAttribP1uiv, OWNER_CORE, 'c'},
    {"glVertexAttribP2ui", (void *)&vsm_glVertexAttribP2ui, OWNER_CORE, 'c'},
    {"glVertexAttribP2uiv", (void *)&vsm_glVertexAttribP2uiv, OWNER_CORE, 'c'},
    {"glVertexAttribP3ui", (void *)&vsm_glVertexAttribP3ui, OWNER_CORE, 'c'},
    {"glVertexAttribP3uiv", (void *)&vsm_glVertexAttribP3uiv, OWNER_CORE, 'c'},
    {"glVertexAttribP4ui", (void *)&vsm_glVertexAttribP4ui, OWNER_CORE, 'c'},
    {"glVertexAttribP4uiv", (void *)&vsm_glVertexAttribP4uiv, OWNER_CORE, 'c'},
    {"glVertexAttribPointer", (void *)&vsm_glVertexAttribPointer, OWNER_CORE, 'w'},
    {"glViewport", (void *)&vsm_glViewport, OWNER_CORE, 'h'},
    {"glWaitSync", (void *)&vsm_glWaitSync, OWNER_CORE, 'c'},
};

const EntryPointAlias gEntryPointAliases[] = {
    {"glBlendEquationSeparateiARB", EP_glBlendEquationSeparatei},
    {"glBlendEquationiARB", EP_glBlendEquationi},
    {"glBlendFuncSeparateiARB", EP_glBlendFuncSeparatei},
    {"glBlendFunciARB", EP_glBlendFunci},
    {"glCheckFramebufferStatus", EP_glCheckFramebufferStatusEXT},
    {"glMinSampleShadingARB", EP_glMinSampleShading},
    {"glVertexAttribDivisorARB", EP_glVertexAttribDivisor},
};
const int gEntryPointAliasCount = 7;
} // namespace vsm
