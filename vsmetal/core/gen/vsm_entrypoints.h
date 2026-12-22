// Generated from the list of GL functions the game and its mods call, and OpenTK's list of GL names.
#pragma once
#include "vsm/gl.h"

namespace vsm {

enum EntryPoint : int {
    EP_glActiveTexture,
    EP_glAttachShader,
    EP_glBeginQuery,
    EP_glBindAttribLocation,
    EP_glBindBuffer,
    EP_glBindBufferBase,
    EP_glBindBufferRange,
    EP_glBindFragDataLocation,
    EP_glBindFragDataLocationIndexed,
    EP_glBindFramebuffer,
    EP_glBindRenderbuffer,
    EP_glBindSampler,
    EP_glBindTexture,
    EP_glBindVertexArray,
    EP_glBlendColor,
    EP_glBlendEquation,
    EP_glBlendEquationSeparate,
    EP_glBlendEquationSeparatei,
    EP_glBlendEquationi,
    EP_glBlendFunc,
    EP_glBlendFuncSeparate,
    EP_glBlendFuncSeparatei,
    EP_glBlendFunci,
    EP_glBlitFramebuffer,
    EP_glBufferData,
    EP_glBufferStorage,
    EP_glBufferSubData,
    EP_glCheckFramebufferStatusEXT,
    EP_glClampColor,
    EP_glClear,
    EP_glClearBufferfi,
    EP_glClearBufferfv,
    EP_glClearBufferiv,
    EP_glClearBufferuiv,
    EP_glClearColor,
    EP_glClearDepth,
    EP_glClearDepthf,
    EP_glClearStencil,
    EP_glClientWaitSync,
    EP_glColorMask,
    EP_glColorMaski,
    EP_glCompileShader,
    EP_glCopyBufferSubData,
    EP_glCopyTexImage2D,
    EP_glCopyTexSubImage2D,
    EP_glCopyTexSubImage3D,
    EP_glCreateProgram,
    EP_glCreateShader,
    EP_glCullFace,
    EP_glDebugMessageCallback,
    EP_glDeleteBuffers,
    EP_glDeleteFramebuffers,
    EP_glDeleteProgram,
    EP_glDeleteQueries,
    EP_glDeleteRenderbuffers,
    EP_glDeleteSamplers,
    EP_glDeleteShader,
    EP_glDeleteSync,
    EP_glDeleteTextures,
    EP_glDeleteVertexArrays,
    EP_glDepthFunc,
    EP_glDepthMask,
    EP_glDepthRange,
    EP_glDepthRangef,
    EP_glDetachShader,
    EP_glDisable,
    EP_glDisableVertexAttribArray,
    EP_glDisablei,
    EP_glDrawArrays,
    EP_glDrawArraysIndirect,
    EP_glDrawArraysInstanced,
    EP_glDrawBuffer,
    EP_glDrawBuffers,
    EP_glDrawElements,
    EP_glDrawElementsBaseVertex,
    EP_glDrawElementsIndirect,
    EP_glDrawElementsInstanced,
    EP_glDrawElementsInstancedBaseVertex,
    EP_glDrawRangeElements,
    EP_glDrawRangeElementsBaseVertex,
    EP_glEnable,
    EP_glEnableVertexAttribArray,
    EP_glEnablei,
    EP_glEndQuery,
    EP_glFenceSync,
    EP_glFinish,
    EP_glFlush,
    EP_glFlushMappedBufferRange,
    EP_glFramebufferRenderbuffer,
    EP_glFramebufferTexture,
    EP_glFramebufferTexture2D,
    EP_glFramebufferTexture3D,
    EP_glFramebufferTextureLayer,
    EP_glFrontFace,
    EP_glGenBuffers,
    EP_glGenFramebuffers,
    EP_glGenQueries,
    EP_glGenRenderbuffers,
    EP_glGenSamplers,
    EP_glGenTextures,
    EP_glGenVertexArrays,
    EP_glGenerateMipmap,
    EP_glGetActiveAttrib,
    EP_glGetActiveUniform,
    EP_glGetActiveUniformBlockName,
    EP_glGetActiveUniformBlockiv,
    EP_glGetActiveUniformName,
    EP_glGetActiveUniformsiv,
    EP_glGetAttachedShaders,
    EP_glGetAttribLocation,
    EP_glGetBooleani_v,
    EP_glGetBooleanv,
    EP_glGetBufferParameteri64v,
    EP_glGetBufferParameteriv,
    EP_glGetBufferPointerv,
    EP_glGetBufferSubData,
    EP_glGetDoublei_v,
    EP_glGetDoublev,
    EP_glGetError,
    EP_glGetFloati_v,
    EP_glGetFloatv,
    EP_glGetFragDataIndex,
    EP_glGetFragDataLocation,
    EP_glGetFramebufferAttachmentParameteriv,
    EP_glGetInteger64i_v,
    EP_glGetInteger64v,
    EP_glGetIntegeri_v,
    EP_glGetIntegerv,
    EP_glGetInternalformativ,
    EP_glGetMultisamplefv,
    EP_glGetProgramBinary,
    EP_glGetProgramInfoLog,
    EP_glGetProgramiv,
    EP_glGetQueryObjecti64v,
    EP_glGetQueryObjectiv,
    EP_glGetQueryObjectui64v,
    EP_glGetQueryObjectuiv,
    EP_glGetQueryiv,
    EP_glGetRenderbufferParameteriv,
    EP_glGetSamplerParameterIiv,
    EP_glGetSamplerParameterIuiv,
    EP_glGetSamplerParameterfv,
    EP_glGetSamplerParameteriv,
    EP_glGetShaderInfoLog,
    EP_glGetShaderPrecisionFormat,
    EP_glGetShaderSource,
    EP_glGetShaderiv,
    EP_glGetString,
    EP_glGetStringi,
    EP_glGetSynciv,
    EP_glGetTexImage,
    EP_glGetTexLevelParameterfv,
    EP_glGetTexLevelParameteriv,
    EP_glGetTexParameterIiv,
    EP_glGetTexParameterIuiv,
    EP_glGetTexParameterfv,
    EP_glGetTexParameteriv,
    EP_glGetTextureSubImage,
    EP_glGetUniformBlockIndex,
    EP_glGetUniformIndices,
    EP_glGetUniformLocation,
    EP_glGetUniformfv,
    EP_glGetUniformiv,
    EP_glGetUniformuiv,
    EP_glGetVertexAttribIiv,
    EP_glGetVertexAttribIuiv,
    EP_glGetVertexAttribLdv,
    EP_glGetVertexAttribPointerv,
    EP_glGetVertexAttribdv,
    EP_glGetVertexAttribfv,
    EP_glGetVertexAttribiv,
    EP_glHint,
    EP_glIsBuffer,
    EP_glIsEnabled,
    EP_glIsEnabledi,
    EP_glIsFramebuffer,
    EP_glIsProgram,
    EP_glIsQuery,
    EP_glIsRenderbuffer,
    EP_glIsSampler,
    EP_glIsShader,
    EP_glIsSync,
    EP_glIsTexture,
    EP_glIsVertexArray,
    EP_glLineWidth,
    EP_glLinkProgram,
    EP_glLogicOp,
    EP_glMapBuffer,
    EP_glMapBufferRange,
    EP_glMinSampleShading,
    EP_glMultiDrawArrays,
    EP_glMultiDrawElements,
    EP_glMultiDrawElementsBaseVertex,
    EP_glPixelStoref,
    EP_glPixelStorei,
    EP_glPointParameterf,
    EP_glPointParameterfv,
    EP_glPointParameteri,
    EP_glPointParameteriv,
    EP_glPointSize,
    EP_glPolygonMode,
    EP_glPolygonOffset,
    EP_glPrimitiveRestartIndex,
    EP_glProgramBinary,
    EP_glProgramParameteri,
    EP_glProgramUniform1f,
    EP_glProgramUniform1fv,
    EP_glProgramUniform1i,
    EP_glProgramUniform1iv,
    EP_glProgramUniform1ui,
    EP_glProgramUniform1uiv,
    EP_glProgramUniform2f,
    EP_glProgramUniform2fv,
    EP_glProgramUniform2i,
    EP_glProgramUniform2iv,
    EP_glProgramUniform2ui,
    EP_glProgramUniform2uiv,
    EP_glProgramUniform3f,
    EP_glProgramUniform3fv,
    EP_glProgramUniform3i,
    EP_glProgramUniform3iv,
    EP_glProgramUniform3ui,
    EP_glProgramUniform3uiv,
    EP_glProgramUniform4f,
    EP_glProgramUniform4fv,
    EP_glProgramUniform4i,
    EP_glProgramUniform4iv,
    EP_glProgramUniform4ui,
    EP_glProgramUniform4uiv,
    EP_glProgramUniformMatrix2fv,
    EP_glProgramUniformMatrix2x3fv,
    EP_glProgramUniformMatrix2x4fv,
    EP_glProgramUniformMatrix3fv,
    EP_glProgramUniformMatrix3x2fv,
    EP_glProgramUniformMatrix3x4fv,
    EP_glProgramUniformMatrix4fv,
    EP_glProgramUniformMatrix4x2fv,
    EP_glProgramUniformMatrix4x3fv,
    EP_glProvokingVertex,
    EP_glQueryCounter,
    EP_glReadBuffer,
    EP_glReadPixels,
    EP_glReleaseShaderCompiler,
    EP_glRenderbufferStorage,
    EP_glRenderbufferStorageMultisample,
    EP_glSampleCoverage,
    EP_glSampleMaski,
    EP_glSamplerParameterIiv,
    EP_glSamplerParameterIuiv,
    EP_glSamplerParameterf,
    EP_glSamplerParameterfv,
    EP_glSamplerParameteri,
    EP_glSamplerParameteriv,
    EP_glScissor,
    EP_glShaderSource,
    EP_glStencilFunc,
    EP_glStencilFuncSeparate,
    EP_glStencilMask,
    EP_glStencilMaskSeparate,
    EP_glStencilOp,
    EP_glStencilOpSeparate,
    EP_glTexImage2D,
    EP_glTexImage2DMultisample,
    EP_glTexImage3D,
    EP_glTexImage3DMultisample,
    EP_glTexParameterIiv,
    EP_glTexParameterIuiv,
    EP_glTexParameterf,
    EP_glTexParameterfv,
    EP_glTexParameteri,
    EP_glTexParameteriv,
    EP_glTexStorage2D,
    EP_glTexStorage3D,
    EP_glTexSubImage2D,
    EP_glTexSubImage3D,
    EP_glUniform1f,
    EP_glUniform1fv,
    EP_glUniform1i,
    EP_glUniform1iv,
    EP_glUniform1ui,
    EP_glUniform1uiv,
    EP_glUniform2f,
    EP_glUniform2fv,
    EP_glUniform2i,
    EP_glUniform2iv,
    EP_glUniform2ui,
    EP_glUniform2uiv,
    EP_glUniform3f,
    EP_glUniform3fv,
    EP_glUniform3i,
    EP_glUniform3iv,
    EP_glUniform3ui,
    EP_glUniform3uiv,
    EP_glUniform4f,
    EP_glUniform4fv,
    EP_glUniform4i,
    EP_glUniform4iv,
    EP_glUniform4ui,
    EP_glUniform4uiv,
    EP_glUniformBlockBinding,
    EP_glUniformMatrix2fv,
    EP_glUniformMatrix2x3fv,
    EP_glUniformMatrix2x4fv,
    EP_glUniformMatrix3fv,
    EP_glUniformMatrix3x2fv,
    EP_glUniformMatrix3x4fv,
    EP_glUniformMatrix4fv,
    EP_glUniformMatrix4x2fv,
    EP_glUniformMatrix4x3fv,
    EP_glUnmapBuffer,
    EP_glUseProgram,
    EP_glValidateProgram,
    EP_glVertexAttrib1d,
    EP_glVertexAttrib1dv,
    EP_glVertexAttrib1f,
    EP_glVertexAttrib1fv,
    EP_glVertexAttrib1s,
    EP_glVertexAttrib1sv,
    EP_glVertexAttrib2d,
    EP_glVertexAttrib2dv,
    EP_glVertexAttrib2f,
    EP_glVertexAttrib2fv,
    EP_glVertexAttrib2s,
    EP_glVertexAttrib2sv,
    EP_glVertexAttrib3d,
    EP_glVertexAttrib3dv,
    EP_glVertexAttrib3f,
    EP_glVertexAttrib3fv,
    EP_glVertexAttrib3s,
    EP_glVertexAttrib3sv,
    EP_glVertexAttrib4Nbv,
    EP_glVertexAttrib4Niv,
    EP_glVertexAttrib4Nsv,
    EP_glVertexAttrib4Nub,
    EP_glVertexAttrib4Nubv,
    EP_glVertexAttrib4Nuiv,
    EP_glVertexAttrib4Nusv,
    EP_glVertexAttrib4bv,
    EP_glVertexAttrib4d,
    EP_glVertexAttrib4dv,
    EP_glVertexAttrib4f,
    EP_glVertexAttrib4fv,
    EP_glVertexAttrib4iv,
    EP_glVertexAttrib4s,
    EP_glVertexAttrib4sv,
    EP_glVertexAttrib4ubv,
    EP_glVertexAttrib4uiv,
    EP_glVertexAttrib4usv,
    EP_glVertexAttribDivisor,
    EP_glVertexAttribI1i,
    EP_glVertexAttribI1iv,
    EP_glVertexAttribI1ui,
    EP_glVertexAttribI1uiv,
    EP_glVertexAttribI2i,
    EP_glVertexAttribI2iv,
    EP_glVertexAttribI2ui,
    EP_glVertexAttribI2uiv,
    EP_glVertexAttribI3i,
    EP_glVertexAttribI3iv,
    EP_glVertexAttribI3ui,
    EP_glVertexAttribI3uiv,
    EP_glVertexAttribI4bv,
    EP_glVertexAttribI4i,
    EP_glVertexAttribI4iv,
    EP_glVertexAttribI4sv,
    EP_glVertexAttribI4ubv,
    EP_glVertexAttribI4ui,
    EP_glVertexAttribI4uiv,
    EP_glVertexAttribI4usv,
    EP_glVertexAttribIPointer,
    EP_glVertexAttribL1d,
    EP_glVertexAttribL1dv,
    EP_glVertexAttribL2d,
    EP_glVertexAttribL2dv,
    EP_glVertexAttribL3d,
    EP_glVertexAttribL3dv,
    EP_glVertexAttribL4d,
    EP_glVertexAttribL4dv,
    EP_glVertexAttribLPointer,
    EP_glVertexAttribP1ui,
    EP_glVertexAttribP1uiv,
    EP_glVertexAttribP2ui,
    EP_glVertexAttribP2uiv,
    EP_glVertexAttribP3ui,
    EP_glVertexAttribP3uiv,
    EP_glVertexAttribP4ui,
    EP_glVertexAttribP4uiv,
    EP_glVertexAttribPointer,
    EP_glViewport,
    EP_glWaitSync,
    EP_COUNT
};

enum Owner : unsigned char { OWNER_CORE, OWNER_M1, OWNER_M2, OWNER_M3, OWNER_M4, OWNER_M5, OWNER_M6, OWNER_M7, OWNER_M8 };
struct EntryPointInfo { const char *name; void *address; Owner owner; char heat; /* h, w, c */ };
extern const EntryPointInfo gEntryPoints[EP_COUNT]; // sorted by name
struct EntryPointAlias { const char *alias; EntryPoint target; };
extern const EntryPointAlias gEntryPointAliases[];
extern const int gEntryPointAliasCount;

// The implementations. Core-owned ones are defined in core/src; module-owned ones have a weak default in
// core/gen/weak_stubs.mm that logs once, and the owning module provides the real (strong) definition.
namespace gl {
void ActiveTexture(GLenum texture); // core, hot
void AttachShader(GLuint program, GLuint shader); // m4, cold
void BeginQuery(GLenum target, GLuint id); // m7, warm
void BindAttribLocation(GLuint program, GLuint index, const GLchar *name); // m4, cold
void BindBuffer(GLenum target, GLuint buffer); // core, hot
void BindBufferBase(GLenum target, GLuint index, GLuint buffer); // core, hot
void BindBufferRange(GLenum target, GLuint index, GLuint buffer, GLintptr offset, GLsizeiptr size); // core, cold
void BindFragDataLocation(GLuint program, GLuint color, const GLchar *name); // m4, cold
void BindFragDataLocationIndexed(GLuint program, GLuint colorNumber, GLuint index, const GLchar *name); // m4, cold
void BindFramebuffer(GLenum target, GLuint framebuffer); // core, hot
void BindRenderbuffer(GLenum target, GLuint renderbuffer); // core, cold
void BindSampler(GLuint unit, GLuint sampler); // core, hot
void BindTexture(GLenum target, GLuint texture); // core, hot
void BindVertexArray(GLuint array); // core, hot
void BlendColor(GLfloat red, GLfloat green, GLfloat blue, GLfloat alpha); // core, cold
void BlendEquation(GLenum mode); // core, warm
void BlendEquationSeparate(GLenum modeRGB, GLenum modeAlpha); // core, warm
void BlendEquationSeparatei(GLuint buf, GLenum modeRGB, GLenum modeAlpha); // core, cold
void BlendEquationi(GLuint buf, GLenum mode); // core, hot
void BlendFunc(GLenum sfactor, GLenum dfactor); // core, hot
void BlendFuncSeparate(GLenum sfactorRGB, GLenum dfactorRGB, GLenum sfactorAlpha, GLenum dfactorAlpha); // core, warm
void BlendFuncSeparatei(GLuint buf, GLenum srcRGB, GLenum dstRGB, GLenum srcAlpha, GLenum dstAlpha); // core, cold
void BlendFunci(GLuint buf, GLenum src, GLenum dst); // core, hot
void BlitFramebuffer(GLint srcX0, GLint srcY0, GLint srcX1, GLint srcY1, GLint dstX0, GLint dstY0, GLint dstX1, GLint dstY1, GLbitfield mask, GLenum filter); // m3, cold
void BufferData(GLenum target, GLsizeiptr size, const GLvoid *data, GLenum usage); // m1, hot
void BufferStorage(GLenum target, GLsizeiptr size, const GLvoid *data, GLbitfield flags); // m1, cold
void BufferSubData(GLenum target, GLintptr offset, GLsizeiptr size, const GLvoid *data); // m1, warm
GLenum CheckFramebufferStatusEXT(GLenum target); // m3, warm
void ClampColor(GLenum target, GLenum clamp); // core, cold
void Clear(GLbitfield mask); // m3, warm
void ClearBufferfi(GLenum buffer, GLint drawbuffer, GLfloat depth, GLint stencil); // m3, cold
void ClearBufferfv(GLenum buffer, GLint drawbuffer, const GLfloat *value); // m3, hot
void ClearBufferiv(GLenum buffer, GLint drawbuffer, const GLint *value); // m3, cold
void ClearBufferuiv(GLenum buffer, GLint drawbuffer, const GLuint *value); // m3, cold
void ClearColor(GLfloat red, GLfloat green, GLfloat blue, GLfloat alpha); // core, warm
void ClearDepth(GLclampd depth); // core, cold
void ClearDepthf(GLclampf d); // core, cold
void ClearStencil(GLint s); // core, cold
GLenum ClientWaitSync(GLsync sync, GLbitfield flags, GLuint64 timeout); // core, cold
void ColorMask(GLboolean red, GLboolean green, GLboolean blue, GLboolean alpha); // core, warm
void ColorMaski(GLuint index, GLboolean r, GLboolean g, GLboolean b, GLboolean a); // core, cold
void CompileShader(GLuint shader); // m4, cold
void CopyBufferSubData(GLenum readTarget, GLenum writeTarget, GLintptr readOffset, GLintptr writeOffset, GLsizeiptr size); // m1, cold
void CopyTexImage2D(GLenum target, GLint level, GLenum internalformat, GLint x, GLint y, GLsizei width, GLsizei height, GLint border); // m3, cold
void CopyTexSubImage2D(GLenum target, GLint level, GLint xoffset, GLint yoffset, GLint x, GLint y, GLsizei width, GLsizei height); // m3, cold
void CopyTexSubImage3D(GLenum target, GLint level, GLint xoffset, GLint yoffset, GLint zoffset, GLint x, GLint y, GLsizei width, GLsizei height); // m3, cold
GLuint CreateProgram(void); // m4, cold
GLuint CreateShader(GLenum type); // m4, cold
void CullFace(GLenum mode); // core, warm
void DebugMessageCallback(VSMDEBUGPROC callback, const GLvoid *userParam); // core, cold
void DeleteBuffers(GLsizei n, const GLuint *buffers); // core, warm
void DeleteFramebuffers(GLsizei n, const GLuint *framebuffers); // core, warm
void DeleteProgram(GLuint program); // m4, cold
void DeleteQueries(GLsizei n, const GLuint *ids); // core, cold
void DeleteRenderbuffers(GLsizei n, const GLuint *renderbuffers); // core, cold
void DeleteSamplers(GLsizei count, const GLuint *samplers); // core, cold
void DeleteShader(GLuint shader); // m4, cold
void DeleteSync(GLsync sync); // core, cold
void DeleteTextures(GLsizei n, const GLuint *textures); // core, warm
void DeleteVertexArrays(GLsizei n, const GLuint *arrays); // core, warm
void DepthFunc(GLenum func); // core, warm
void DepthMask(GLboolean flag); // core, hot
void DepthRange(GLclampd near, GLclampd far); // core, cold
void DepthRangef(GLclampf n, GLclampf f); // core, warm
void DetachShader(GLuint program, GLuint shader); // m4, cold
void Disable(GLenum cap); // core, hot
void DisableVertexAttribArray(GLuint index); // core, cold
void Disablei(GLenum target, GLuint index); // core, cold
void DrawArrays(GLenum mode, GLint first, GLsizei count); // m6, hot
void DrawArraysIndirect(GLenum mode, const GLvoid *indirect); // m6, cold
void DrawArraysInstanced(GLenum mode, GLint first, GLsizei count, GLsizei instancecount); // m6, cold
void DrawBuffer(GLenum mode); // core, warm
void DrawBuffers(GLsizei n, const GLenum *bufs); // core, warm
void DrawElements(GLenum mode, GLsizei count, GLenum type, const GLvoid *indices); // m6, hot
void DrawElementsBaseVertex(GLenum mode, GLsizei count, GLenum type, const GLvoid *indices, GLint basevertex); // m6, warm
void DrawElementsIndirect(GLenum mode, GLenum type, const GLvoid *indirect); // m6, cold
void DrawElementsInstanced(GLenum mode, GLsizei count, GLenum type, const GLvoid *indices, GLsizei instancecount); // m6, warm
void DrawElementsInstancedBaseVertex(GLenum mode, GLsizei count, GLenum type, const GLvoid *indices, GLsizei instancecount, GLint basevertex); // m6, cold
void DrawRangeElements(GLenum mode, GLuint start, GLuint end, GLsizei count, GLenum type, const GLvoid *indices); // m6, cold
void DrawRangeElementsBaseVertex(GLenum mode, GLuint start, GLuint end, GLsizei count, GLenum type, const GLvoid *indices, GLint basevertex); // m6, cold
void Enable(GLenum cap); // core, hot
void EnableVertexAttribArray(GLuint index); // core, warm
void Enablei(GLenum target, GLuint index); // core, cold
void EndQuery(GLenum target); // m7, warm
GLsync FenceSync(GLenum condition, GLbitfield flags); // core, cold
void Finish(void); // core, cold
void Flush(void); // core, cold
void FlushMappedBufferRange(GLenum target, GLintptr offset, GLsizeiptr length); // m1, cold
void FramebufferRenderbuffer(GLenum target, GLenum attachment, GLenum renderbuffertarget, GLuint renderbuffer); // core, cold
void FramebufferTexture(GLenum target, GLenum attachment, GLuint texture, GLint level); // core, cold
void FramebufferTexture2D(GLenum target, GLenum attachment, GLenum textarget, GLuint texture, GLint level); // core, warm
void FramebufferTexture3D(GLenum target, GLenum attachment, GLenum textarget, GLuint texture, GLint level, GLint zoffset); // core, cold
void FramebufferTextureLayer(GLenum target, GLenum attachment, GLuint texture, GLint level, GLint layer); // core, cold
void FrontFace(GLenum mode); // core, cold
void GenBuffers(GLsizei n, GLuint *buffers); // core, warm
void GenFramebuffers(GLsizei n, GLuint *framebuffers); // core, warm
void GenQueries(GLsizei n, GLuint *ids); // core, cold
void GenRenderbuffers(GLsizei n, GLuint *renderbuffers); // core, cold
void GenSamplers(GLsizei count, GLuint *samplers); // core, cold
void GenTextures(GLsizei n, GLuint *textures); // core, warm
void GenVertexArrays(GLsizei n, GLuint *arrays); // core, warm
void GenerateMipmap(GLenum target); // m2, warm
void GetActiveAttrib(GLuint program, GLuint index, GLsizei bufSize, GLsizei *length, GLint *size, GLenum *type, GLchar *name); // m4, cold
void GetActiveUniform(GLuint program, GLuint index, GLsizei bufSize, GLsizei *length, GLint *size, GLenum *type, GLchar *name); // m4, cold
void GetActiveUniformBlockName(GLuint program, GLuint uniformBlockIndex, GLsizei bufSize, GLsizei *length, GLchar *uniformBlockName); // m4, cold
void GetActiveUniformBlockiv(GLuint program, GLuint uniformBlockIndex, GLenum pname, GLint *params); // m4, cold
void GetActiveUniformName(GLuint program, GLuint uniformIndex, GLsizei bufSize, GLsizei *length, GLchar *uniformName); // m4, cold
void GetActiveUniformsiv(GLuint program, GLsizei uniformCount, const GLuint *uniformIndices, GLenum pname, GLint *params); // m4, cold
void GetAttachedShaders(GLuint program, GLsizei maxCount, GLsizei *count, GLuint *shaders); // m4, cold
GLint GetAttribLocation(GLuint program, const GLchar *name); // m4, cold
void GetBooleani_v(GLenum target, GLuint index, GLboolean *data); // core, cold
void GetBooleanv(GLenum pname, GLboolean *params); // core, warm
void GetBufferParameteri64v(GLenum target, GLenum pname, GLint64 *params); // core, cold
void GetBufferParameteriv(GLenum target, GLenum pname, GLint *params); // core, cold
void GetBufferPointerv(GLenum target, GLenum pname, GLvoid* *params); // core, cold
void GetBufferSubData(GLenum target, GLintptr offset, GLsizeiptr size, GLvoid *data); // m1, warm
void GetDoublei_v(GLenum target, GLuint index, GLdouble *data); // core, cold
void GetDoublev(GLenum pname, GLdouble *params); // core, cold
GLenum GetError(void); // core, warm
void GetFloati_v(GLenum target, GLuint index, GLfloat *data); // core, cold
void GetFloatv(GLenum pname, GLfloat *params); // core, cold
GLint GetFragDataIndex(GLuint program, const GLchar *name); // m4, cold
GLint GetFragDataLocation(GLuint program, const GLchar *name); // m4, cold
void GetFramebufferAttachmentParameteriv(GLenum target, GLenum attachment, GLenum pname, GLint *params); // core, cold
void GetInteger64i_v(GLenum target, GLuint index, GLint64 *data); // core, cold
void GetInteger64v(GLenum pname, GLint64 *params); // core, cold
void GetIntegeri_v(GLenum target, GLuint index, GLint *data); // core, cold
void GetIntegerv(GLenum pname, GLint *params); // core, warm
void GetInternalformativ(GLenum target, GLenum internalformat, GLenum pname, GLsizei bufSize, GLint *params); // core, cold
void GetMultisamplefv(GLenum pname, GLuint index, GLfloat *val); // core, cold
void GetProgramBinary(GLuint program, GLsizei bufSize, GLsizei *length, GLenum *binaryFormat, GLvoid *binary); // m4, cold
void GetProgramInfoLog(GLuint program, GLsizei bufSize, GLsizei *length, GLchar *infoLog); // m4, cold
void GetProgramiv(GLuint program, GLenum pname, GLint *params); // m4, cold
void GetQueryObjecti64v(GLuint id, GLenum pname, GLint64 *params); // m7, cold
void GetQueryObjectiv(GLuint id, GLenum pname, GLint *params); // m7, warm
void GetQueryObjectui64v(GLuint id, GLenum pname, GLuint64 *params); // m7, cold
void GetQueryObjectuiv(GLuint id, GLenum pname, GLuint *params); // m7, cold
void GetQueryiv(GLenum target, GLenum pname, GLint *params); // core, cold
void GetRenderbufferParameteriv(GLenum target, GLenum pname, GLint *params); // core, cold
void GetSamplerParameterIiv(GLuint sampler, GLenum pname, GLint *params); // core, cold
void GetSamplerParameterIuiv(GLuint sampler, GLenum pname, GLuint *params); // core, cold
void GetSamplerParameterfv(GLuint sampler, GLenum pname, GLfloat *params); // core, cold
void GetSamplerParameteriv(GLuint sampler, GLenum pname, GLint *params); // core, cold
void GetShaderInfoLog(GLuint shader, GLsizei bufSize, GLsizei *length, GLchar *infoLog); // m4, cold
void GetShaderPrecisionFormat(GLenum shadertype, GLenum precisiontype, GLint *range, GLint *precision); // core, cold
void GetShaderSource(GLuint shader, GLsizei bufSize, GLsizei *length, GLchar *source); // m4, cold
void GetShaderiv(GLuint shader, GLenum pname, GLint *params); // m4, cold
const GLubyte * GetString(GLenum name); // core, cold
const GLubyte * GetStringi(GLenum name, GLuint index); // core, cold
void GetSynciv(GLsync sync, GLenum pname, GLsizei bufSize, GLsizei *length, GLint *values); // core, cold
void GetTexImage(GLenum target, GLint level, GLenum format, GLenum type, GLvoid *pixels); // m2, cold
void GetTexLevelParameterfv(GLenum target, GLint level, GLenum pname, GLfloat *params); // m2, cold
void GetTexLevelParameteriv(GLenum target, GLint level, GLenum pname, GLint *params); // m2, cold
void GetTexParameterIiv(GLenum target, GLenum pname, GLint *params); // core, cold
void GetTexParameterIuiv(GLenum target, GLenum pname, GLuint *params); // core, cold
void GetTexParameterfv(GLenum target, GLenum pname, GLfloat *params); // core, cold
void GetTexParameteriv(GLenum target, GLenum pname, GLint *params); // core, warm
void GetTextureSubImage(GLuint texture, GLint level, GLint xoffset, GLint yoffset, GLint zoffset, GLsizei width, GLsizei height, GLsizei depth, GLenum format, GLenum type, GLsizei bufSize, GLvoid *pixels); // m2, cold
GLuint GetUniformBlockIndex(GLuint program, const GLchar *uniformBlockName); // m4, cold
void GetUniformIndices(GLuint program, GLsizei uniformCount, const GLchar* const *uniformNames, GLuint *uniformIndices); // m4, cold
GLint GetUniformLocation(GLuint program, const GLchar *name); // m4, warm
void GetUniformfv(GLuint program, GLint location, GLfloat *params); // m4, cold
void GetUniformiv(GLuint program, GLint location, GLint *params); // m4, cold
void GetUniformuiv(GLuint program, GLint location, GLuint *params); // m4, cold
void GetVertexAttribIiv(GLuint index, GLenum pname, GLint *params); // core, cold
void GetVertexAttribIuiv(GLuint index, GLenum pname, GLuint *params); // core, cold
void GetVertexAttribLdv(GLuint index, GLenum pname, GLdouble *params); // core, cold
void GetVertexAttribPointerv(GLuint index, GLenum pname, GLvoid* *pointer); // core, cold
void GetVertexAttribdv(GLuint index, GLenum pname, GLdouble *params); // core, cold
void GetVertexAttribfv(GLuint index, GLenum pname, GLfloat *params); // core, cold
void GetVertexAttribiv(GLuint index, GLenum pname, GLint *params); // core, cold
void Hint(GLenum target, GLenum mode); // core, warm
GLboolean IsBuffer(GLuint buffer); // core, cold
GLboolean IsEnabled(GLenum cap); // core, warm
GLboolean IsEnabledi(GLenum target, GLuint index); // core, cold
GLboolean IsFramebuffer(GLuint framebuffer); // core, cold
GLboolean IsProgram(GLuint program); // core, cold
GLboolean IsQuery(GLuint id); // core, cold
GLboolean IsRenderbuffer(GLuint renderbuffer); // core, cold
GLboolean IsSampler(GLuint sampler); // core, cold
GLboolean IsShader(GLuint shader); // core, cold
GLboolean IsSync(GLsync sync); // core, cold
GLboolean IsTexture(GLuint texture); // core, cold
GLboolean IsVertexArray(GLuint array); // core, cold
void LineWidth(GLfloat width); // core, warm
void LinkProgram(GLuint program); // m4, cold
void LogicOp(GLenum opcode); // core, cold
GLvoid* MapBuffer(GLenum target, GLenum access); // m1, cold
GLvoid* MapBufferRange(GLenum target, GLintptr offset, GLsizeiptr length, GLbitfield access); // m1, hot
void MinSampleShading(GLfloat value); // core, cold
void MultiDrawArrays(GLenum mode, const GLint *first, const GLsizei *count, GLsizei drawcount); // m6, cold
void MultiDrawElements(GLenum mode, const GLsizei *count, GLenum type, const GLvoid* const *indices, GLsizei drawcount); // m6, hot
void MultiDrawElementsBaseVertex(GLenum mode, const GLsizei *count, GLenum type, const GLvoid* const *indices, GLsizei drawcount, const GLint *basevertex); // m6, cold
void PixelStoref(GLenum pname, GLfloat param); // core, cold
void PixelStorei(GLenum pname, GLint param); // core, cold
void PointParameterf(GLenum pname, GLfloat param); // core, cold
void PointParameterfv(GLenum pname, const GLfloat *params); // core, cold
void PointParameteri(GLenum pname, GLint param); // core, cold
void PointParameteriv(GLenum pname, const GLint *params); // core, cold
void PointSize(GLfloat size); // core, cold
void PolygonMode(GLenum face, GLenum mode); // core, warm
void PolygonOffset(GLfloat factor, GLfloat units); // core, cold
void PrimitiveRestartIndex(GLuint index); // core, cold
void ProgramBinary(GLuint program, GLenum binaryFormat, const GLvoid *binary, GLsizei length); // m4, cold
void ProgramParameteri(GLuint program, GLenum pname, GLint value); // m4, cold
void ProgramUniform1f(GLuint program, GLint location, GLfloat v0); // m4, cold
void ProgramUniform1fv(GLuint program, GLint location, GLsizei count, const GLfloat *value); // m4, cold
void ProgramUniform1i(GLuint program, GLint location, GLint v0); // m4, cold
void ProgramUniform1iv(GLuint program, GLint location, GLsizei count, const GLint *value); // m4, cold
void ProgramUniform1ui(GLuint program, GLint location, GLuint v0); // m4, cold
void ProgramUniform1uiv(GLuint program, GLint location, GLsizei count, const GLuint *value); // m4, cold
void ProgramUniform2f(GLuint program, GLint location, GLfloat v0, GLfloat v1); // m4, cold
void ProgramUniform2fv(GLuint program, GLint location, GLsizei count, const GLfloat *value); // m4, cold
void ProgramUniform2i(GLuint program, GLint location, GLint v0, GLint v1); // m4, cold
void ProgramUniform2iv(GLuint program, GLint location, GLsizei count, const GLint *value); // m4, cold
void ProgramUniform2ui(GLuint program, GLint location, GLuint v0, GLuint v1); // m4, cold
void ProgramUniform2uiv(GLuint program, GLint location, GLsizei count, const GLuint *value); // m4, cold
void ProgramUniform3f(GLuint program, GLint location, GLfloat v0, GLfloat v1, GLfloat v2); // m4, cold
void ProgramUniform3fv(GLuint program, GLint location, GLsizei count, const GLfloat *value); // m4, cold
void ProgramUniform3i(GLuint program, GLint location, GLint v0, GLint v1, GLint v2); // m4, cold
void ProgramUniform3iv(GLuint program, GLint location, GLsizei count, const GLint *value); // m4, cold
void ProgramUniform3ui(GLuint program, GLint location, GLuint v0, GLuint v1, GLuint v2); // m4, cold
void ProgramUniform3uiv(GLuint program, GLint location, GLsizei count, const GLuint *value); // m4, cold
void ProgramUniform4f(GLuint program, GLint location, GLfloat v0, GLfloat v1, GLfloat v2, GLfloat v3); // m4, cold
void ProgramUniform4fv(GLuint program, GLint location, GLsizei count, const GLfloat *value); // m4, cold
void ProgramUniform4i(GLuint program, GLint location, GLint v0, GLint v1, GLint v2, GLint v3); // m4, cold
void ProgramUniform4iv(GLuint program, GLint location, GLsizei count, const GLint *value); // m4, cold
void ProgramUniform4ui(GLuint program, GLint location, GLuint v0, GLuint v1, GLuint v2, GLuint v3); // m4, cold
void ProgramUniform4uiv(GLuint program, GLint location, GLsizei count, const GLuint *value); // m4, cold
void ProgramUniformMatrix2fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value); // m4, cold
void ProgramUniformMatrix2x3fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value); // m4, cold
void ProgramUniformMatrix2x4fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value); // m4, cold
void ProgramUniformMatrix3fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value); // m4, cold
void ProgramUniformMatrix3x2fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value); // m4, cold
void ProgramUniformMatrix3x4fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value); // m4, cold
void ProgramUniformMatrix4fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value); // m4, cold
void ProgramUniformMatrix4x2fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value); // m4, cold
void ProgramUniformMatrix4x3fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value); // m4, cold
void ProvokingVertex(GLenum mode); // core, cold
void QueryCounter(GLuint id, GLenum target); // m7, cold
void ReadBuffer(GLenum mode); // core, cold
void ReadPixels(GLint x, GLint y, GLsizei width, GLsizei height, GLenum format, GLenum type, GLvoid *pixels); // m7, warm
void ReleaseShaderCompiler(void); // core, cold
void RenderbufferStorage(GLenum target, GLenum internalformat, GLsizei width, GLsizei height); // m2, cold
void RenderbufferStorageMultisample(GLenum target, GLsizei samples, GLenum internalformat, GLsizei width, GLsizei height); // m2, cold
void SampleCoverage(GLclampf value, GLboolean invert); // core, cold
void SampleMaski(GLuint index, GLbitfield mask); // core, cold
void SamplerParameterIiv(GLuint sampler, GLenum pname, const GLint *param); // core, cold
void SamplerParameterIuiv(GLuint sampler, GLenum pname, const GLuint *param); // core, cold
void SamplerParameterf(GLuint sampler, GLenum pname, GLfloat param); // core, cold
void SamplerParameterfv(GLuint sampler, GLenum pname, const GLfloat *param); // core, cold
void SamplerParameteri(GLuint sampler, GLenum pname, GLint param); // core, cold
void SamplerParameteriv(GLuint sampler, GLenum pname, const GLint *param); // core, cold
void Scissor(GLint x, GLint y, GLsizei width, GLsizei height); // core, warm
void ShaderSource(GLuint shader, GLsizei count, const GLchar* const *string, const GLint *length); // m4, cold
void StencilFunc(GLenum func, GLint ref, GLuint mask); // core, warm
void StencilFuncSeparate(GLenum face, GLenum func, GLint ref, GLuint mask); // core, cold
void StencilMask(GLuint mask); // core, warm
void StencilMaskSeparate(GLenum face, GLuint mask); // core, cold
void StencilOp(GLenum fail, GLenum zfail, GLenum zpass); // core, warm
void StencilOpSeparate(GLenum face, GLenum sfail, GLenum dpfail, GLenum dppass); // core, cold
void TexImage2D(GLenum target, GLint level, GLint internalformat, GLsizei width, GLsizei height, GLint border, GLenum format, GLenum type, const GLvoid *pixels); // m2, warm
void TexImage2DMultisample(GLenum target, GLsizei samples, GLint internalformat, GLsizei width, GLsizei height, GLboolean fixedsamplelocations); // m2, cold
void TexImage3D(GLenum target, GLint level, GLint internalformat, GLsizei width, GLsizei height, GLsizei depth, GLint border, GLenum format, GLenum type, const GLvoid *pixels); // m2, cold
void TexImage3DMultisample(GLenum target, GLsizei samples, GLint internalformat, GLsizei width, GLsizei height, GLsizei depth, GLboolean fixedsamplelocations); // m2, cold
void TexParameterIiv(GLenum target, GLenum pname, const GLint *params); // core, cold
void TexParameterIuiv(GLenum target, GLenum pname, const GLuint *params); // core, cold
void TexParameterf(GLenum target, GLenum pname, GLfloat param); // core, warm
void TexParameterfv(GLenum target, GLenum pname, const GLfloat *params); // core, cold
void TexParameteri(GLenum target, GLenum pname, GLint param); // core, warm
void TexParameteriv(GLenum target, GLenum pname, const GLint *params); // core, cold
void TexStorage2D(GLenum target, GLsizei levels, GLenum internalformat, GLsizei width, GLsizei height); // m2, cold
void TexStorage3D(GLenum target, GLsizei levels, GLenum internalformat, GLsizei width, GLsizei height, GLsizei depth); // m2, cold
void TexSubImage2D(GLenum target, GLint level, GLint xoffset, GLint yoffset, GLsizei width, GLsizei height, GLenum format, GLenum type, const GLvoid *pixels); // m2, warm
void TexSubImage3D(GLenum target, GLint level, GLint xoffset, GLint yoffset, GLint zoffset, GLsizei width, GLsizei height, GLsizei depth, GLenum format, GLenum type, const GLvoid *pixels); // m2, cold
void Uniform1f(GLint location, GLfloat v0); // m4, hot
void Uniform1fv(GLint location, GLsizei count, const GLfloat *value); // m4, hot
void Uniform1i(GLint location, GLint v0); // m4, hot
void Uniform1iv(GLint location, GLsizei count, const GLint *value); // m4, cold
void Uniform1ui(GLint location, GLuint v0); // m4, cold
void Uniform1uiv(GLint location, GLsizei count, const GLuint *value); // m4, cold
void Uniform2f(GLint location, GLfloat v0, GLfloat v1); // m4, hot
void Uniform2fv(GLint location, GLsizei count, const GLfloat *value); // m4, warm
void Uniform2i(GLint location, GLint v0, GLint v1); // m4, cold
void Uniform2iv(GLint location, GLsizei count, const GLint *value); // m4, cold
void Uniform2ui(GLint location, GLuint v0, GLuint v1); // m4, cold
void Uniform2uiv(GLint location, GLsizei count, const GLuint *value); // m4, cold
void Uniform3f(GLint location, GLfloat v0, GLfloat v1, GLfloat v2); // m4, hot
void Uniform3fv(GLint location, GLsizei count, const GLfloat *value); // m4, hot
void Uniform3i(GLint location, GLint v0, GLint v1, GLint v2); // m4, warm
void Uniform3iv(GLint location, GLsizei count, const GLint *value); // m4, cold
void Uniform3ui(GLint location, GLuint v0, GLuint v1, GLuint v2); // m4, cold
void Uniform3uiv(GLint location, GLsizei count, const GLuint *value); // m4, cold
void Uniform4f(GLint location, GLfloat v0, GLfloat v1, GLfloat v2, GLfloat v3); // m4, hot
void Uniform4fv(GLint location, GLsizei count, const GLfloat *value); // m4, warm
void Uniform4i(GLint location, GLint v0, GLint v1, GLint v2, GLint v3); // m4, cold
void Uniform4iv(GLint location, GLsizei count, const GLint *value); // m4, cold
void Uniform4ui(GLint location, GLuint v0, GLuint v1, GLuint v2, GLuint v3); // m4, cold
void Uniform4uiv(GLint location, GLsizei count, const GLuint *value); // m4, cold
void UniformBlockBinding(GLuint program, GLuint uniformBlockIndex, GLuint uniformBlockBinding); // m4, cold
void UniformMatrix2fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value); // m4, cold
void UniformMatrix2x3fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value); // m4, cold
void UniformMatrix2x4fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value); // m4, cold
void UniformMatrix3fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value); // m4, cold
void UniformMatrix3x2fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value); // m4, cold
void UniformMatrix3x4fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value); // m4, cold
void UniformMatrix4fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value); // m4, hot
void UniformMatrix4x2fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value); // m4, cold
void UniformMatrix4x3fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value); // m4, warm
GLboolean UnmapBuffer(GLenum target); // m1, hot
void UseProgram(GLuint program); // core, hot
void ValidateProgram(GLuint program); // m4, cold
void VertexAttrib1d(GLuint index, GLdouble x); // core, cold
void VertexAttrib1dv(GLuint index, const GLdouble *v); // core, cold
void VertexAttrib1f(GLuint index, GLfloat x); // core, cold
void VertexAttrib1fv(GLuint index, const GLfloat *v); // core, cold
void VertexAttrib1s(GLuint index, GLshort x); // core, cold
void VertexAttrib1sv(GLuint index, const GLshort *v); // core, cold
void VertexAttrib2d(GLuint index, GLdouble x, GLdouble y); // core, cold
void VertexAttrib2dv(GLuint index, const GLdouble *v); // core, cold
void VertexAttrib2f(GLuint index, GLfloat x, GLfloat y); // core, cold
void VertexAttrib2fv(GLuint index, const GLfloat *v); // core, cold
void VertexAttrib2s(GLuint index, GLshort x, GLshort y); // core, cold
void VertexAttrib2sv(GLuint index, const GLshort *v); // core, cold
void VertexAttrib3d(GLuint index, GLdouble x, GLdouble y, GLdouble z); // core, cold
void VertexAttrib3dv(GLuint index, const GLdouble *v); // core, cold
void VertexAttrib3f(GLuint index, GLfloat x, GLfloat y, GLfloat z); // core, cold
void VertexAttrib3fv(GLuint index, const GLfloat *v); // core, cold
void VertexAttrib3s(GLuint index, GLshort x, GLshort y, GLshort z); // core, cold
void VertexAttrib3sv(GLuint index, const GLshort *v); // core, cold
void VertexAttrib4Nbv(GLuint index, const GLbyte *v); // core, cold
void VertexAttrib4Niv(GLuint index, const GLint *v); // core, cold
void VertexAttrib4Nsv(GLuint index, const GLshort *v); // core, cold
void VertexAttrib4Nub(GLuint index, GLubyte x, GLubyte y, GLubyte z, GLubyte w); // core, cold
void VertexAttrib4Nubv(GLuint index, const GLubyte *v); // core, cold
void VertexAttrib4Nuiv(GLuint index, const GLuint *v); // core, cold
void VertexAttrib4Nusv(GLuint index, const GLushort *v); // core, cold
void VertexAttrib4bv(GLuint index, const GLbyte *v); // core, cold
void VertexAttrib4d(GLuint index, GLdouble x, GLdouble y, GLdouble z, GLdouble w); // core, cold
void VertexAttrib4dv(GLuint index, const GLdouble *v); // core, cold
void VertexAttrib4f(GLuint index, GLfloat x, GLfloat y, GLfloat z, GLfloat w); // core, cold
void VertexAttrib4fv(GLuint index, const GLfloat *v); // core, cold
void VertexAttrib4iv(GLuint index, const GLint *v); // core, cold
void VertexAttrib4s(GLuint index, GLshort x, GLshort y, GLshort z, GLshort w); // core, cold
void VertexAttrib4sv(GLuint index, const GLshort *v); // core, cold
void VertexAttrib4ubv(GLuint index, const GLubyte *v); // core, cold
void VertexAttrib4uiv(GLuint index, const GLuint *v); // core, cold
void VertexAttrib4usv(GLuint index, const GLushort *v); // core, cold
void VertexAttribDivisor(GLuint index, GLuint divisor); // core, cold
void VertexAttribI1i(GLuint index, GLint x); // core, cold
void VertexAttribI1iv(GLuint index, const GLint *v); // core, cold
void VertexAttribI1ui(GLuint index, GLuint x); // core, cold
void VertexAttribI1uiv(GLuint index, const GLuint *v); // core, cold
void VertexAttribI2i(GLuint index, GLint x, GLint y); // core, cold
void VertexAttribI2iv(GLuint index, const GLint *v); // core, cold
void VertexAttribI2ui(GLuint index, GLuint x, GLuint y); // core, cold
void VertexAttribI2uiv(GLuint index, const GLuint *v); // core, cold
void VertexAttribI3i(GLuint index, GLint x, GLint y, GLint z); // core, cold
void VertexAttribI3iv(GLuint index, const GLint *v); // core, cold
void VertexAttribI3ui(GLuint index, GLuint x, GLuint y, GLuint z); // core, cold
void VertexAttribI3uiv(GLuint index, const GLuint *v); // core, cold
void VertexAttribI4bv(GLuint index, const GLbyte *v); // core, cold
void VertexAttribI4i(GLuint index, GLint x, GLint y, GLint z, GLint w); // core, cold
void VertexAttribI4iv(GLuint index, const GLint *v); // core, cold
void VertexAttribI4sv(GLuint index, const GLshort *v); // core, cold
void VertexAttribI4ubv(GLuint index, const GLubyte *v); // core, cold
void VertexAttribI4ui(GLuint index, GLuint x, GLuint y, GLuint z, GLuint w); // core, cold
void VertexAttribI4uiv(GLuint index, const GLuint *v); // core, cold
void VertexAttribI4usv(GLuint index, const GLushort *v); // core, cold
void VertexAttribIPointer(GLuint index, GLint size, GLenum type, GLsizei stride, const GLvoid *pointer); // core, warm
void VertexAttribL1d(GLuint index, GLdouble x); // core, cold
void VertexAttribL1dv(GLuint index, const GLdouble *v); // core, cold
void VertexAttribL2d(GLuint index, GLdouble x, GLdouble y); // core, cold
void VertexAttribL2dv(GLuint index, const GLdouble *v); // core, cold
void VertexAttribL3d(GLuint index, GLdouble x, GLdouble y, GLdouble z); // core, cold
void VertexAttribL3dv(GLuint index, const GLdouble *v); // core, cold
void VertexAttribL4d(GLuint index, GLdouble x, GLdouble y, GLdouble z, GLdouble w); // core, cold
void VertexAttribL4dv(GLuint index, const GLdouble *v); // core, cold
void VertexAttribLPointer(GLuint index, GLint size, GLenum type, GLsizei stride, const GLvoid *pointer); // core, cold
void VertexAttribP1ui(GLuint index, GLenum type, GLboolean normalized, GLuint value); // core, cold
void VertexAttribP1uiv(GLuint index, GLenum type, GLboolean normalized, const GLuint *value); // core, cold
void VertexAttribP2ui(GLuint index, GLenum type, GLboolean normalized, GLuint value); // core, cold
void VertexAttribP2uiv(GLuint index, GLenum type, GLboolean normalized, const GLuint *value); // core, cold
void VertexAttribP3ui(GLuint index, GLenum type, GLboolean normalized, GLuint value); // core, cold
void VertexAttribP3uiv(GLuint index, GLenum type, GLboolean normalized, const GLuint *value); // core, cold
void VertexAttribP4ui(GLuint index, GLenum type, GLboolean normalized, GLuint value); // core, cold
void VertexAttribP4uiv(GLuint index, GLenum type, GLboolean normalized, const GLuint *value); // core, cold
void VertexAttribPointer(GLuint index, GLint size, GLenum type, GLboolean normalized, GLsizei stride, const GLvoid *pointer); // core, warm
void Viewport(GLint x, GLint y, GLsizei width, GLsizei height); // core, hot
void WaitSync(GLsync sync, GLbitfield flags, GLuint64 timeout); // core, cold
} // namespace gl
} // namespace vsm
