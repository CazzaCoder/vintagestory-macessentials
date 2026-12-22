// Generated from the list of GL functions the game and its mods call, and OpenTK's list of GL names.
#include "vsm_entrypoints.h"
#include "vsm/log.h"

// Default bodies for entry points owned by modules M1..M7. A module replaces one by defining the same
// function (vsm::gl::Name) without the weak attribute in its own folder; the linker then drops the stub.
#define VSM_WEAK __attribute__((weak))

namespace vsm { namespace gl {
VSM_WEAK void AttachShader(GLuint program, GLuint shader) { (void)program; (void)shader; vsm::unimplemented(EP_glAttachShader);  }
VSM_WEAK void BeginQuery(GLenum target, GLuint id) { (void)target; (void)id; vsm::unimplemented(EP_glBeginQuery);  }
VSM_WEAK void BindAttribLocation(GLuint program, GLuint index, const GLchar *name) { (void)program; (void)index; (void)name; vsm::unimplemented(EP_glBindAttribLocation);  }
VSM_WEAK void BindFragDataLocation(GLuint program, GLuint color, const GLchar *name) { (void)program; (void)color; (void)name; vsm::unimplemented(EP_glBindFragDataLocation);  }
VSM_WEAK void BindFragDataLocationIndexed(GLuint program, GLuint colorNumber, GLuint index, const GLchar *name) { (void)program; (void)colorNumber; (void)index; (void)name; vsm::unimplemented(EP_glBindFragDataLocationIndexed);  }
VSM_WEAK void BlitFramebuffer(GLint srcX0, GLint srcY0, GLint srcX1, GLint srcY1, GLint dstX0, GLint dstY0, GLint dstX1, GLint dstY1, GLbitfield mask, GLenum filter) { (void)srcX0; (void)srcY0; (void)srcX1; (void)srcY1; (void)dstX0; (void)dstY0; (void)dstX1; (void)dstY1; (void)mask; (void)filter; vsm::unimplemented(EP_glBlitFramebuffer);  }
VSM_WEAK void BufferData(GLenum target, GLsizeiptr size, const GLvoid *data, GLenum usage) { (void)target; (void)size; (void)data; (void)usage; vsm::unimplemented(EP_glBufferData);  }
VSM_WEAK void BufferStorage(GLenum target, GLsizeiptr size, const GLvoid *data, GLbitfield flags) { (void)target; (void)size; (void)data; (void)flags; vsm::unimplemented(EP_glBufferStorage);  }
VSM_WEAK void BufferSubData(GLenum target, GLintptr offset, GLsizeiptr size, const GLvoid *data) { (void)target; (void)offset; (void)size; (void)data; vsm::unimplemented(EP_glBufferSubData);  }
VSM_WEAK GLenum CheckFramebufferStatusEXT(GLenum target) { (void)target; vsm::unimplemented(EP_glCheckFramebufferStatusEXT); return 0x8CDD; /* GL_FRAMEBUFFER_UNSUPPORTED */ }
VSM_WEAK void Clear(GLbitfield mask) { (void)mask; vsm::unimplemented(EP_glClear);  }
VSM_WEAK void ClearBufferfi(GLenum buffer, GLint drawbuffer, GLfloat depth, GLint stencil) { (void)buffer; (void)drawbuffer; (void)depth; (void)stencil; vsm::unimplemented(EP_glClearBufferfi);  }
VSM_WEAK void ClearBufferfv(GLenum buffer, GLint drawbuffer, const GLfloat *value) { (void)buffer; (void)drawbuffer; (void)value; vsm::unimplemented(EP_glClearBufferfv);  }
VSM_WEAK void ClearBufferiv(GLenum buffer, GLint drawbuffer, const GLint *value) { (void)buffer; (void)drawbuffer; (void)value; vsm::unimplemented(EP_glClearBufferiv);  }
VSM_WEAK void ClearBufferuiv(GLenum buffer, GLint drawbuffer, const GLuint *value) { (void)buffer; (void)drawbuffer; (void)value; vsm::unimplemented(EP_glClearBufferuiv);  }
VSM_WEAK void CompileShader(GLuint shader) { (void)shader; vsm::unimplemented(EP_glCompileShader);  }
VSM_WEAK void CopyBufferSubData(GLenum readTarget, GLenum writeTarget, GLintptr readOffset, GLintptr writeOffset, GLsizeiptr size) { (void)readTarget; (void)writeTarget; (void)readOffset; (void)writeOffset; (void)size; vsm::unimplemented(EP_glCopyBufferSubData);  }
VSM_WEAK void CopyTexImage2D(GLenum target, GLint level, GLenum internalformat, GLint x, GLint y, GLsizei width, GLsizei height, GLint border) { (void)target; (void)level; (void)internalformat; (void)x; (void)y; (void)width; (void)height; (void)border; vsm::unimplemented(EP_glCopyTexImage2D);  }
VSM_WEAK void CopyTexSubImage2D(GLenum target, GLint level, GLint xoffset, GLint yoffset, GLint x, GLint y, GLsizei width, GLsizei height) { (void)target; (void)level; (void)xoffset; (void)yoffset; (void)x; (void)y; (void)width; (void)height; vsm::unimplemented(EP_glCopyTexSubImage2D);  }
VSM_WEAK void CopyTexSubImage3D(GLenum target, GLint level, GLint xoffset, GLint yoffset, GLint zoffset, GLint x, GLint y, GLsizei width, GLsizei height) { (void)target; (void)level; (void)xoffset; (void)yoffset; (void)zoffset; (void)x; (void)y; (void)width; (void)height; vsm::unimplemented(EP_glCopyTexSubImage3D);  }
VSM_WEAK GLuint CreateProgram(void) {  vsm::unimplemented(EP_glCreateProgram); return 0; }
VSM_WEAK GLuint CreateShader(GLenum type) { (void)type; vsm::unimplemented(EP_glCreateShader); return 0; }
VSM_WEAK void DeleteProgram(GLuint program) { (void)program; vsm::unimplemented(EP_glDeleteProgram);  }
VSM_WEAK void DeleteShader(GLuint shader) { (void)shader; vsm::unimplemented(EP_glDeleteShader);  }
VSM_WEAK void DetachShader(GLuint program, GLuint shader) { (void)program; (void)shader; vsm::unimplemented(EP_glDetachShader);  }
VSM_WEAK void DrawArrays(GLenum mode, GLint first, GLsizei count) { (void)mode; (void)first; (void)count; vsm::unimplemented(EP_glDrawArrays);  }
VSM_WEAK void DrawArraysIndirect(GLenum mode, const GLvoid *indirect) { (void)mode; (void)indirect; vsm::unimplemented(EP_glDrawArraysIndirect);  }
VSM_WEAK void DrawArraysInstanced(GLenum mode, GLint first, GLsizei count, GLsizei instancecount) { (void)mode; (void)first; (void)count; (void)instancecount; vsm::unimplemented(EP_glDrawArraysInstanced);  }
VSM_WEAK void DrawElements(GLenum mode, GLsizei count, GLenum type, const GLvoid *indices) { (void)mode; (void)count; (void)type; (void)indices; vsm::unimplemented(EP_glDrawElements);  }
VSM_WEAK void DrawElementsBaseVertex(GLenum mode, GLsizei count, GLenum type, const GLvoid *indices, GLint basevertex) { (void)mode; (void)count; (void)type; (void)indices; (void)basevertex; vsm::unimplemented(EP_glDrawElementsBaseVertex);  }
VSM_WEAK void DrawElementsIndirect(GLenum mode, GLenum type, const GLvoid *indirect) { (void)mode; (void)type; (void)indirect; vsm::unimplemented(EP_glDrawElementsIndirect);  }
VSM_WEAK void DrawElementsInstanced(GLenum mode, GLsizei count, GLenum type, const GLvoid *indices, GLsizei instancecount) { (void)mode; (void)count; (void)type; (void)indices; (void)instancecount; vsm::unimplemented(EP_glDrawElementsInstanced);  }
VSM_WEAK void DrawElementsInstancedBaseVertex(GLenum mode, GLsizei count, GLenum type, const GLvoid *indices, GLsizei instancecount, GLint basevertex) { (void)mode; (void)count; (void)type; (void)indices; (void)instancecount; (void)basevertex; vsm::unimplemented(EP_glDrawElementsInstancedBaseVertex);  }
VSM_WEAK void DrawRangeElements(GLenum mode, GLuint start, GLuint end, GLsizei count, GLenum type, const GLvoid *indices) { (void)mode; (void)start; (void)end; (void)count; (void)type; (void)indices; vsm::unimplemented(EP_glDrawRangeElements);  }
VSM_WEAK void DrawRangeElementsBaseVertex(GLenum mode, GLuint start, GLuint end, GLsizei count, GLenum type, const GLvoid *indices, GLint basevertex) { (void)mode; (void)start; (void)end; (void)count; (void)type; (void)indices; (void)basevertex; vsm::unimplemented(EP_glDrawRangeElementsBaseVertex);  }
VSM_WEAK void EndQuery(GLenum target) { (void)target; vsm::unimplemented(EP_glEndQuery);  }
VSM_WEAK void FlushMappedBufferRange(GLenum target, GLintptr offset, GLsizeiptr length) { (void)target; (void)offset; (void)length; vsm::unimplemented(EP_glFlushMappedBufferRange);  }
VSM_WEAK void GenerateMipmap(GLenum target) { (void)target; vsm::unimplemented(EP_glGenerateMipmap);  }
VSM_WEAK void GetActiveAttrib(GLuint program, GLuint index, GLsizei bufSize, GLsizei *length, GLint *size, GLenum *type, GLchar *name) { (void)program; (void)index; (void)bufSize; (void)length; (void)size; (void)type; (void)name; vsm::unimplemented(EP_glGetActiveAttrib);  }
VSM_WEAK void GetActiveUniform(GLuint program, GLuint index, GLsizei bufSize, GLsizei *length, GLint *size, GLenum *type, GLchar *name) { (void)program; (void)index; (void)bufSize; (void)length; (void)size; (void)type; (void)name; vsm::unimplemented(EP_glGetActiveUniform);  }
VSM_WEAK void GetActiveUniformBlockName(GLuint program, GLuint uniformBlockIndex, GLsizei bufSize, GLsizei *length, GLchar *uniformBlockName) { (void)program; (void)uniformBlockIndex; (void)bufSize; (void)length; (void)uniformBlockName; vsm::unimplemented(EP_glGetActiveUniformBlockName);  }
VSM_WEAK void GetActiveUniformBlockiv(GLuint program, GLuint uniformBlockIndex, GLenum pname, GLint *params) { (void)program; (void)uniformBlockIndex; (void)pname; (void)params; vsm::unimplemented(EP_glGetActiveUniformBlockiv);  }
VSM_WEAK void GetActiveUniformName(GLuint program, GLuint uniformIndex, GLsizei bufSize, GLsizei *length, GLchar *uniformName) { (void)program; (void)uniformIndex; (void)bufSize; (void)length; (void)uniformName; vsm::unimplemented(EP_glGetActiveUniformName);  }
VSM_WEAK void GetActiveUniformsiv(GLuint program, GLsizei uniformCount, const GLuint *uniformIndices, GLenum pname, GLint *params) { (void)program; (void)uniformCount; (void)uniformIndices; (void)pname; (void)params; vsm::unimplemented(EP_glGetActiveUniformsiv);  }
VSM_WEAK void GetAttachedShaders(GLuint program, GLsizei maxCount, GLsizei *count, GLuint *shaders) { (void)program; (void)maxCount; (void)count; (void)shaders; vsm::unimplemented(EP_glGetAttachedShaders);  }
VSM_WEAK GLint GetAttribLocation(GLuint program, const GLchar *name) { (void)program; (void)name; vsm::unimplemented(EP_glGetAttribLocation); return -1; }
VSM_WEAK void GetBufferSubData(GLenum target, GLintptr offset, GLsizeiptr size, GLvoid *data) { (void)target; (void)offset; (void)size; (void)data; vsm::unimplemented(EP_glGetBufferSubData);  }
VSM_WEAK GLint GetFragDataIndex(GLuint program, const GLchar *name) { (void)program; (void)name; vsm::unimplemented(EP_glGetFragDataIndex); return -1; }
VSM_WEAK GLint GetFragDataLocation(GLuint program, const GLchar *name) { (void)program; (void)name; vsm::unimplemented(EP_glGetFragDataLocation); return -1; }
VSM_WEAK void GetProgramBinary(GLuint program, GLsizei bufSize, GLsizei *length, GLenum *binaryFormat, GLvoid *binary) { (void)program; (void)bufSize; (void)length; (void)binaryFormat; (void)binary; vsm::unimplemented(EP_glGetProgramBinary);  }
VSM_WEAK void GetProgramInfoLog(GLuint program, GLsizei bufSize, GLsizei *length, GLchar *infoLog) { (void)program; (void)bufSize; (void)length; (void)infoLog; vsm::unimplemented(EP_glGetProgramInfoLog); if (length) *length = 0; if (infoLog && bufSize > 0) infoLog[0] = 0; }
VSM_WEAK void GetProgramiv(GLuint program, GLenum pname, GLint *params) { (void)program; (void)pname; (void)params; vsm::unimplemented(EP_glGetProgramiv); if (params) *params = 0; }
VSM_WEAK void GetQueryObjecti64v(GLuint id, GLenum pname, GLint64 *params) { (void)id; (void)pname; (void)params; vsm::unimplemented(EP_glGetQueryObjecti64v);  }
VSM_WEAK void GetQueryObjectiv(GLuint id, GLenum pname, GLint *params) { (void)id; (void)pname; (void)params; vsm::unimplemented(EP_glGetQueryObjectiv); if (params) *params = 0; }
VSM_WEAK void GetQueryObjectui64v(GLuint id, GLenum pname, GLuint64 *params) { (void)id; (void)pname; (void)params; vsm::unimplemented(EP_glGetQueryObjectui64v);  }
VSM_WEAK void GetQueryObjectuiv(GLuint id, GLenum pname, GLuint *params) { (void)id; (void)pname; (void)params; vsm::unimplemented(EP_glGetQueryObjectuiv);  }
VSM_WEAK void GetShaderInfoLog(GLuint shader, GLsizei bufSize, GLsizei *length, GLchar *infoLog) { (void)shader; (void)bufSize; (void)length; (void)infoLog; vsm::unimplemented(EP_glGetShaderInfoLog); if (length) *length = 0; if (infoLog && bufSize > 0) infoLog[0] = 0; }
VSM_WEAK void GetShaderSource(GLuint shader, GLsizei bufSize, GLsizei *length, GLchar *source) { (void)shader; (void)bufSize; (void)length; (void)source; vsm::unimplemented(EP_glGetShaderSource);  }
VSM_WEAK void GetShaderiv(GLuint shader, GLenum pname, GLint *params) { (void)shader; (void)pname; (void)params; vsm::unimplemented(EP_glGetShaderiv); if (params) *params = 0; }
VSM_WEAK void GetTexImage(GLenum target, GLint level, GLenum format, GLenum type, GLvoid *pixels) { (void)target; (void)level; (void)format; (void)type; (void)pixels; vsm::unimplemented(EP_glGetTexImage);  }
VSM_WEAK void GetTexLevelParameterfv(GLenum target, GLint level, GLenum pname, GLfloat *params) { (void)target; (void)level; (void)pname; (void)params; vsm::unimplemented(EP_glGetTexLevelParameterfv);  }
VSM_WEAK void GetTexLevelParameteriv(GLenum target, GLint level, GLenum pname, GLint *params) { (void)target; (void)level; (void)pname; (void)params; vsm::unimplemented(EP_glGetTexLevelParameteriv);  }
VSM_WEAK void GetTextureSubImage(GLuint texture, GLint level, GLint xoffset, GLint yoffset, GLint zoffset, GLsizei width, GLsizei height, GLsizei depth, GLenum format, GLenum type, GLsizei bufSize, GLvoid *pixels) { (void)texture; (void)level; (void)xoffset; (void)yoffset; (void)zoffset; (void)width; (void)height; (void)depth; (void)format; (void)type; (void)bufSize; (void)pixels; vsm::unimplemented(EP_glGetTextureSubImage);  }
VSM_WEAK GLuint GetUniformBlockIndex(GLuint program, const GLchar *uniformBlockName) { (void)program; (void)uniformBlockName; vsm::unimplemented(EP_glGetUniformBlockIndex); return 0xFFFFFFFFu; /* GL_INVALID_INDEX */ }
VSM_WEAK void GetUniformIndices(GLuint program, GLsizei uniformCount, const GLchar* const *uniformNames, GLuint *uniformIndices) { (void)program; (void)uniformCount; (void)uniformNames; (void)uniformIndices; vsm::unimplemented(EP_glGetUniformIndices);  }
VSM_WEAK GLint GetUniformLocation(GLuint program, const GLchar *name) { (void)program; (void)name; vsm::unimplemented(EP_glGetUniformLocation); return -1; }
VSM_WEAK void GetUniformfv(GLuint program, GLint location, GLfloat *params) { (void)program; (void)location; (void)params; vsm::unimplemented(EP_glGetUniformfv);  }
VSM_WEAK void GetUniformiv(GLuint program, GLint location, GLint *params) { (void)program; (void)location; (void)params; vsm::unimplemented(EP_glGetUniformiv);  }
VSM_WEAK void GetUniformuiv(GLuint program, GLint location, GLuint *params) { (void)program; (void)location; (void)params; vsm::unimplemented(EP_glGetUniformuiv);  }
VSM_WEAK void LinkProgram(GLuint program) { (void)program; vsm::unimplemented(EP_glLinkProgram);  }
VSM_WEAK GLvoid* MapBuffer(GLenum target, GLenum access) { (void)target; (void)access; vsm::unimplemented(EP_glMapBuffer); return 0; }
VSM_WEAK GLvoid* MapBufferRange(GLenum target, GLintptr offset, GLsizeiptr length, GLbitfield access) { (void)target; (void)offset; (void)length; (void)access; vsm::unimplemented(EP_glMapBufferRange); return 0; }
VSM_WEAK void MultiDrawArrays(GLenum mode, const GLint *first, const GLsizei *count, GLsizei drawcount) { (void)mode; (void)first; (void)count; (void)drawcount; vsm::unimplemented(EP_glMultiDrawArrays);  }
VSM_WEAK void MultiDrawElements(GLenum mode, const GLsizei *count, GLenum type, const GLvoid* const *indices, GLsizei drawcount) { (void)mode; (void)count; (void)type; (void)indices; (void)drawcount; vsm::unimplemented(EP_glMultiDrawElements);  }
VSM_WEAK void MultiDrawElementsBaseVertex(GLenum mode, const GLsizei *count, GLenum type, const GLvoid* const *indices, GLsizei drawcount, const GLint *basevertex) { (void)mode; (void)count; (void)type; (void)indices; (void)drawcount; (void)basevertex; vsm::unimplemented(EP_glMultiDrawElementsBaseVertex);  }
VSM_WEAK void ProgramBinary(GLuint program, GLenum binaryFormat, const GLvoid *binary, GLsizei length) { (void)program; (void)binaryFormat; (void)binary; (void)length; vsm::unimplemented(EP_glProgramBinary);  }
VSM_WEAK void ProgramParameteri(GLuint program, GLenum pname, GLint value) { (void)program; (void)pname; (void)value; vsm::unimplemented(EP_glProgramParameteri);  }
VSM_WEAK void ProgramUniform1f(GLuint program, GLint location, GLfloat v0) { (void)program; (void)location; (void)v0; vsm::unimplemented(EP_glProgramUniform1f);  }
VSM_WEAK void ProgramUniform1fv(GLuint program, GLint location, GLsizei count, const GLfloat *value) { (void)program; (void)location; (void)count; (void)value; vsm::unimplemented(EP_glProgramUniform1fv);  }
VSM_WEAK void ProgramUniform1i(GLuint program, GLint location, GLint v0) { (void)program; (void)location; (void)v0; vsm::unimplemented(EP_glProgramUniform1i);  }
VSM_WEAK void ProgramUniform1iv(GLuint program, GLint location, GLsizei count, const GLint *value) { (void)program; (void)location; (void)count; (void)value; vsm::unimplemented(EP_glProgramUniform1iv);  }
VSM_WEAK void ProgramUniform1ui(GLuint program, GLint location, GLuint v0) { (void)program; (void)location; (void)v0; vsm::unimplemented(EP_glProgramUniform1ui);  }
VSM_WEAK void ProgramUniform1uiv(GLuint program, GLint location, GLsizei count, const GLuint *value) { (void)program; (void)location; (void)count; (void)value; vsm::unimplemented(EP_glProgramUniform1uiv);  }
VSM_WEAK void ProgramUniform2f(GLuint program, GLint location, GLfloat v0, GLfloat v1) { (void)program; (void)location; (void)v0; (void)v1; vsm::unimplemented(EP_glProgramUniform2f);  }
VSM_WEAK void ProgramUniform2fv(GLuint program, GLint location, GLsizei count, const GLfloat *value) { (void)program; (void)location; (void)count; (void)value; vsm::unimplemented(EP_glProgramUniform2fv);  }
VSM_WEAK void ProgramUniform2i(GLuint program, GLint location, GLint v0, GLint v1) { (void)program; (void)location; (void)v0; (void)v1; vsm::unimplemented(EP_glProgramUniform2i);  }
VSM_WEAK void ProgramUniform2iv(GLuint program, GLint location, GLsizei count, const GLint *value) { (void)program; (void)location; (void)count; (void)value; vsm::unimplemented(EP_glProgramUniform2iv);  }
VSM_WEAK void ProgramUniform2ui(GLuint program, GLint location, GLuint v0, GLuint v1) { (void)program; (void)location; (void)v0; (void)v1; vsm::unimplemented(EP_glProgramUniform2ui);  }
VSM_WEAK void ProgramUniform2uiv(GLuint program, GLint location, GLsizei count, const GLuint *value) { (void)program; (void)location; (void)count; (void)value; vsm::unimplemented(EP_glProgramUniform2uiv);  }
VSM_WEAK void ProgramUniform3f(GLuint program, GLint location, GLfloat v0, GLfloat v1, GLfloat v2) { (void)program; (void)location; (void)v0; (void)v1; (void)v2; vsm::unimplemented(EP_glProgramUniform3f);  }
VSM_WEAK void ProgramUniform3fv(GLuint program, GLint location, GLsizei count, const GLfloat *value) { (void)program; (void)location; (void)count; (void)value; vsm::unimplemented(EP_glProgramUniform3fv);  }
VSM_WEAK void ProgramUniform3i(GLuint program, GLint location, GLint v0, GLint v1, GLint v2) { (void)program; (void)location; (void)v0; (void)v1; (void)v2; vsm::unimplemented(EP_glProgramUniform3i);  }
VSM_WEAK void ProgramUniform3iv(GLuint program, GLint location, GLsizei count, const GLint *value) { (void)program; (void)location; (void)count; (void)value; vsm::unimplemented(EP_glProgramUniform3iv);  }
VSM_WEAK void ProgramUniform3ui(GLuint program, GLint location, GLuint v0, GLuint v1, GLuint v2) { (void)program; (void)location; (void)v0; (void)v1; (void)v2; vsm::unimplemented(EP_glProgramUniform3ui);  }
VSM_WEAK void ProgramUniform3uiv(GLuint program, GLint location, GLsizei count, const GLuint *value) { (void)program; (void)location; (void)count; (void)value; vsm::unimplemented(EP_glProgramUniform3uiv);  }
VSM_WEAK void ProgramUniform4f(GLuint program, GLint location, GLfloat v0, GLfloat v1, GLfloat v2, GLfloat v3) { (void)program; (void)location; (void)v0; (void)v1; (void)v2; (void)v3; vsm::unimplemented(EP_glProgramUniform4f);  }
VSM_WEAK void ProgramUniform4fv(GLuint program, GLint location, GLsizei count, const GLfloat *value) { (void)program; (void)location; (void)count; (void)value; vsm::unimplemented(EP_glProgramUniform4fv);  }
VSM_WEAK void ProgramUniform4i(GLuint program, GLint location, GLint v0, GLint v1, GLint v2, GLint v3) { (void)program; (void)location; (void)v0; (void)v1; (void)v2; (void)v3; vsm::unimplemented(EP_glProgramUniform4i);  }
VSM_WEAK void ProgramUniform4iv(GLuint program, GLint location, GLsizei count, const GLint *value) { (void)program; (void)location; (void)count; (void)value; vsm::unimplemented(EP_glProgramUniform4iv);  }
VSM_WEAK void ProgramUniform4ui(GLuint program, GLint location, GLuint v0, GLuint v1, GLuint v2, GLuint v3) { (void)program; (void)location; (void)v0; (void)v1; (void)v2; (void)v3; vsm::unimplemented(EP_glProgramUniform4ui);  }
VSM_WEAK void ProgramUniform4uiv(GLuint program, GLint location, GLsizei count, const GLuint *value) { (void)program; (void)location; (void)count; (void)value; vsm::unimplemented(EP_glProgramUniform4uiv);  }
VSM_WEAK void ProgramUniformMatrix2fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { (void)program; (void)location; (void)count; (void)transpose; (void)value; vsm::unimplemented(EP_glProgramUniformMatrix2fv);  }
VSM_WEAK void ProgramUniformMatrix2x3fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { (void)program; (void)location; (void)count; (void)transpose; (void)value; vsm::unimplemented(EP_glProgramUniformMatrix2x3fv);  }
VSM_WEAK void ProgramUniformMatrix2x4fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { (void)program; (void)location; (void)count; (void)transpose; (void)value; vsm::unimplemented(EP_glProgramUniformMatrix2x4fv);  }
VSM_WEAK void ProgramUniformMatrix3fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { (void)program; (void)location; (void)count; (void)transpose; (void)value; vsm::unimplemented(EP_glProgramUniformMatrix3fv);  }
VSM_WEAK void ProgramUniformMatrix3x2fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { (void)program; (void)location; (void)count; (void)transpose; (void)value; vsm::unimplemented(EP_glProgramUniformMatrix3x2fv);  }
VSM_WEAK void ProgramUniformMatrix3x4fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { (void)program; (void)location; (void)count; (void)transpose; (void)value; vsm::unimplemented(EP_glProgramUniformMatrix3x4fv);  }
VSM_WEAK void ProgramUniformMatrix4fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { (void)program; (void)location; (void)count; (void)transpose; (void)value; vsm::unimplemented(EP_glProgramUniformMatrix4fv);  }
VSM_WEAK void ProgramUniformMatrix4x2fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { (void)program; (void)location; (void)count; (void)transpose; (void)value; vsm::unimplemented(EP_glProgramUniformMatrix4x2fv);  }
VSM_WEAK void ProgramUniformMatrix4x3fv(GLuint program, GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { (void)program; (void)location; (void)count; (void)transpose; (void)value; vsm::unimplemented(EP_glProgramUniformMatrix4x3fv);  }
VSM_WEAK void QueryCounter(GLuint id, GLenum target) { (void)id; (void)target; vsm::unimplemented(EP_glQueryCounter);  }
VSM_WEAK void ReadPixels(GLint x, GLint y, GLsizei width, GLsizei height, GLenum format, GLenum type, GLvoid *pixels) { (void)x; (void)y; (void)width; (void)height; (void)format; (void)type; (void)pixels; vsm::unimplemented(EP_glReadPixels);  }
VSM_WEAK void RenderbufferStorage(GLenum target, GLenum internalformat, GLsizei width, GLsizei height) { (void)target; (void)internalformat; (void)width; (void)height; vsm::unimplemented(EP_glRenderbufferStorage);  }
VSM_WEAK void RenderbufferStorageMultisample(GLenum target, GLsizei samples, GLenum internalformat, GLsizei width, GLsizei height) { (void)target; (void)samples; (void)internalformat; (void)width; (void)height; vsm::unimplemented(EP_glRenderbufferStorageMultisample);  }
VSM_WEAK void ShaderSource(GLuint shader, GLsizei count, const GLchar* const *string, const GLint *length) { (void)shader; (void)count; (void)string; (void)length; vsm::unimplemented(EP_glShaderSource);  }
VSM_WEAK void TexImage2D(GLenum target, GLint level, GLint internalformat, GLsizei width, GLsizei height, GLint border, GLenum format, GLenum type, const GLvoid *pixels) { (void)target; (void)level; (void)internalformat; (void)width; (void)height; (void)border; (void)format; (void)type; (void)pixels; vsm::unimplemented(EP_glTexImage2D);  }
VSM_WEAK void TexImage2DMultisample(GLenum target, GLsizei samples, GLint internalformat, GLsizei width, GLsizei height, GLboolean fixedsamplelocations) { (void)target; (void)samples; (void)internalformat; (void)width; (void)height; (void)fixedsamplelocations; vsm::unimplemented(EP_glTexImage2DMultisample);  }
VSM_WEAK void TexImage3D(GLenum target, GLint level, GLint internalformat, GLsizei width, GLsizei height, GLsizei depth, GLint border, GLenum format, GLenum type, const GLvoid *pixels) { (void)target; (void)level; (void)internalformat; (void)width; (void)height; (void)depth; (void)border; (void)format; (void)type; (void)pixels; vsm::unimplemented(EP_glTexImage3D);  }
VSM_WEAK void TexImage3DMultisample(GLenum target, GLsizei samples, GLint internalformat, GLsizei width, GLsizei height, GLsizei depth, GLboolean fixedsamplelocations) { (void)target; (void)samples; (void)internalformat; (void)width; (void)height; (void)depth; (void)fixedsamplelocations; vsm::unimplemented(EP_glTexImage3DMultisample);  }
VSM_WEAK void TexStorage2D(GLenum target, GLsizei levels, GLenum internalformat, GLsizei width, GLsizei height) { (void)target; (void)levels; (void)internalformat; (void)width; (void)height; vsm::unimplemented(EP_glTexStorage2D);  }
VSM_WEAK void TexStorage3D(GLenum target, GLsizei levels, GLenum internalformat, GLsizei width, GLsizei height, GLsizei depth) { (void)target; (void)levels; (void)internalformat; (void)width; (void)height; (void)depth; vsm::unimplemented(EP_glTexStorage3D);  }
VSM_WEAK void TexSubImage2D(GLenum target, GLint level, GLint xoffset, GLint yoffset, GLsizei width, GLsizei height, GLenum format, GLenum type, const GLvoid *pixels) { (void)target; (void)level; (void)xoffset; (void)yoffset; (void)width; (void)height; (void)format; (void)type; (void)pixels; vsm::unimplemented(EP_glTexSubImage2D);  }
VSM_WEAK void TexSubImage3D(GLenum target, GLint level, GLint xoffset, GLint yoffset, GLint zoffset, GLsizei width, GLsizei height, GLsizei depth, GLenum format, GLenum type, const GLvoid *pixels) { (void)target; (void)level; (void)xoffset; (void)yoffset; (void)zoffset; (void)width; (void)height; (void)depth; (void)format; (void)type; (void)pixels; vsm::unimplemented(EP_glTexSubImage3D);  }
VSM_WEAK void Uniform1f(GLint location, GLfloat v0) { (void)location; (void)v0; vsm::unimplemented(EP_glUniform1f);  }
VSM_WEAK void Uniform1fv(GLint location, GLsizei count, const GLfloat *value) { (void)location; (void)count; (void)value; vsm::unimplemented(EP_glUniform1fv);  }
VSM_WEAK void Uniform1i(GLint location, GLint v0) { (void)location; (void)v0; vsm::unimplemented(EP_glUniform1i);  }
VSM_WEAK void Uniform1iv(GLint location, GLsizei count, const GLint *value) { (void)location; (void)count; (void)value; vsm::unimplemented(EP_glUniform1iv);  }
VSM_WEAK void Uniform1ui(GLint location, GLuint v0) { (void)location; (void)v0; vsm::unimplemented(EP_glUniform1ui);  }
VSM_WEAK void Uniform1uiv(GLint location, GLsizei count, const GLuint *value) { (void)location; (void)count; (void)value; vsm::unimplemented(EP_glUniform1uiv);  }
VSM_WEAK void Uniform2f(GLint location, GLfloat v0, GLfloat v1) { (void)location; (void)v0; (void)v1; vsm::unimplemented(EP_glUniform2f);  }
VSM_WEAK void Uniform2fv(GLint location, GLsizei count, const GLfloat *value) { (void)location; (void)count; (void)value; vsm::unimplemented(EP_glUniform2fv);  }
VSM_WEAK void Uniform2i(GLint location, GLint v0, GLint v1) { (void)location; (void)v0; (void)v1; vsm::unimplemented(EP_glUniform2i);  }
VSM_WEAK void Uniform2iv(GLint location, GLsizei count, const GLint *value) { (void)location; (void)count; (void)value; vsm::unimplemented(EP_glUniform2iv);  }
VSM_WEAK void Uniform2ui(GLint location, GLuint v0, GLuint v1) { (void)location; (void)v0; (void)v1; vsm::unimplemented(EP_glUniform2ui);  }
VSM_WEAK void Uniform2uiv(GLint location, GLsizei count, const GLuint *value) { (void)location; (void)count; (void)value; vsm::unimplemented(EP_glUniform2uiv);  }
VSM_WEAK void Uniform3f(GLint location, GLfloat v0, GLfloat v1, GLfloat v2) { (void)location; (void)v0; (void)v1; (void)v2; vsm::unimplemented(EP_glUniform3f);  }
VSM_WEAK void Uniform3fv(GLint location, GLsizei count, const GLfloat *value) { (void)location; (void)count; (void)value; vsm::unimplemented(EP_glUniform3fv);  }
VSM_WEAK void Uniform3i(GLint location, GLint v0, GLint v1, GLint v2) { (void)location; (void)v0; (void)v1; (void)v2; vsm::unimplemented(EP_glUniform3i);  }
VSM_WEAK void Uniform3iv(GLint location, GLsizei count, const GLint *value) { (void)location; (void)count; (void)value; vsm::unimplemented(EP_glUniform3iv);  }
VSM_WEAK void Uniform3ui(GLint location, GLuint v0, GLuint v1, GLuint v2) { (void)location; (void)v0; (void)v1; (void)v2; vsm::unimplemented(EP_glUniform3ui);  }
VSM_WEAK void Uniform3uiv(GLint location, GLsizei count, const GLuint *value) { (void)location; (void)count; (void)value; vsm::unimplemented(EP_glUniform3uiv);  }
VSM_WEAK void Uniform4f(GLint location, GLfloat v0, GLfloat v1, GLfloat v2, GLfloat v3) { (void)location; (void)v0; (void)v1; (void)v2; (void)v3; vsm::unimplemented(EP_glUniform4f);  }
VSM_WEAK void Uniform4fv(GLint location, GLsizei count, const GLfloat *value) { (void)location; (void)count; (void)value; vsm::unimplemented(EP_glUniform4fv);  }
VSM_WEAK void Uniform4i(GLint location, GLint v0, GLint v1, GLint v2, GLint v3) { (void)location; (void)v0; (void)v1; (void)v2; (void)v3; vsm::unimplemented(EP_glUniform4i);  }
VSM_WEAK void Uniform4iv(GLint location, GLsizei count, const GLint *value) { (void)location; (void)count; (void)value; vsm::unimplemented(EP_glUniform4iv);  }
VSM_WEAK void Uniform4ui(GLint location, GLuint v0, GLuint v1, GLuint v2, GLuint v3) { (void)location; (void)v0; (void)v1; (void)v2; (void)v3; vsm::unimplemented(EP_glUniform4ui);  }
VSM_WEAK void Uniform4uiv(GLint location, GLsizei count, const GLuint *value) { (void)location; (void)count; (void)value; vsm::unimplemented(EP_glUniform4uiv);  }
VSM_WEAK void UniformBlockBinding(GLuint program, GLuint uniformBlockIndex, GLuint uniformBlockBinding) { (void)program; (void)uniformBlockIndex; (void)uniformBlockBinding; vsm::unimplemented(EP_glUniformBlockBinding);  }
VSM_WEAK void UniformMatrix2fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { (void)location; (void)count; (void)transpose; (void)value; vsm::unimplemented(EP_glUniformMatrix2fv);  }
VSM_WEAK void UniformMatrix2x3fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { (void)location; (void)count; (void)transpose; (void)value; vsm::unimplemented(EP_glUniformMatrix2x3fv);  }
VSM_WEAK void UniformMatrix2x4fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { (void)location; (void)count; (void)transpose; (void)value; vsm::unimplemented(EP_glUniformMatrix2x4fv);  }
VSM_WEAK void UniformMatrix3fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { (void)location; (void)count; (void)transpose; (void)value; vsm::unimplemented(EP_glUniformMatrix3fv);  }
VSM_WEAK void UniformMatrix3x2fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { (void)location; (void)count; (void)transpose; (void)value; vsm::unimplemented(EP_glUniformMatrix3x2fv);  }
VSM_WEAK void UniformMatrix3x4fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { (void)location; (void)count; (void)transpose; (void)value; vsm::unimplemented(EP_glUniformMatrix3x4fv);  }
VSM_WEAK void UniformMatrix4fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { (void)location; (void)count; (void)transpose; (void)value; vsm::unimplemented(EP_glUniformMatrix4fv);  }
VSM_WEAK void UniformMatrix4x2fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { (void)location; (void)count; (void)transpose; (void)value; vsm::unimplemented(EP_glUniformMatrix4x2fv);  }
VSM_WEAK void UniformMatrix4x3fv(GLint location, GLsizei count, GLboolean transpose, const GLfloat *value) { (void)location; (void)count; (void)transpose; (void)value; vsm::unimplemented(EP_glUniformMatrix4x3fv);  }
VSM_WEAK GLboolean UnmapBuffer(GLenum target) { (void)target; vsm::unimplemented(EP_glUnmapBuffer); return 0; }
VSM_WEAK void ValidateProgram(GLuint program) { (void)program; vsm::unimplemented(EP_glValidateProgram);  }
}} // namespace vsm::gl
