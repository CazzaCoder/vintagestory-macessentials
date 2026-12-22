// Fixed-function state: every entry point here only records what the application asked for and raises the
// matching DIRTY_* bit when the value really changed. M5 turns the result into Metal state at draw time.
#include <cmath>

#include "vsm/context.h"
#include "vsm/device.h"
#include "vsm/modules.h"
#include "vsm_entrypoints.h"

namespace vsm {

// Sets `field` to `value` and raises `bits` if that changed anything.
template <class T, class U> static inline void set(T &field, U value, uint64_t bits) {
    if (field != (T)value) {
        field = (T)value;
        g.dirty |= bits;
    }
}

static bool *capability(GLenum cap, uint64_t *bits) {
    *bits = 0;
    switch (cap) {
    case GL_BLEND: *bits = DIRTY_BLEND; return &g.blend;
    case GL_DEPTH_TEST: *bits = DIRTY_DEPTH_STENCIL; return &g.depthTest;
    case GL_CULL_FACE: *bits = DIRTY_RASTER; return &g.cullFace;
    case GL_SCISSOR_TEST: *bits = DIRTY_SCISSOR; return &g.scissorTest;
    case GL_STENCIL_TEST: *bits = DIRTY_DEPTH_STENCIL; return &g.stencilTest;
    case GL_LINE_SMOOTH: *bits = DIRTY_LINE; return &g.lineSmooth;
    // GL_DEBUG_OUTPUT and GL_DEBUG_OUTPUT_SYNCHRONOUS (KHR_debug, GL 4.3) and GL_PRIMITIVE_RESTART_FIXED_INDEX (4.3)
    // are GL_INVALID_ENUM on Apple's 4.1, probed 2026-12-20. The game disables the two debug caps at start-up and
    // its first glGetError reads that INVALID_ENUM (the recording's frame-1 error), so they are unknown here too.
    // Outside the inventory: recorded, and reported once by M5 if set to a value that would change the picture.
    case GL_POLYGON_OFFSET_FILL: *bits = DIRTY_RASTER; return &g.polygonOffsetFill;
    case GL_POLYGON_OFFSET_LINE: *bits = DIRTY_RASTER; return &g.polygonOffsetLine;
    case GL_POLYGON_OFFSET_POINT: *bits = DIRTY_RASTER; return &g.polygonOffsetPoint;
    case GL_MULTISAMPLE: return &g.multisample;
    case GL_DITHER: return &g.dither;
    case GL_SAMPLE_ALPHA_TO_COVERAGE: *bits = DIRTY_BLEND; return &g.sampleAlphaToCoverage;
    case GL_SAMPLE_ALPHA_TO_ONE: *bits = DIRTY_BLEND; return &g.sampleAlphaToOne;
    case GL_SAMPLE_COVERAGE: return &g.sampleCoverage;
    case GL_FRAMEBUFFER_SRGB: *bits = DIRTY_FRAMEBUFFER; return &g.framebufferSrgb;
    case GL_DEPTH_CLAMP: *bits = DIRTY_RASTER; return &g.depthClamp;
    case GL_PRIMITIVE_RESTART: return &g.primitiveRestart;
    case GL_COLOR_LOGIC_OP: *bits = DIRTY_BLEND; return &g.colorLogicOp;
    case GL_PROGRAM_POINT_SIZE: return &g.programPointSize;
    case GL_RASTERIZER_DISCARD: *bits = DIRTY_RASTER; return &g.rasterizerDiscard;
    case GL_TEXTURE_CUBE_MAP_SEAMLESS: return &g.seamlessCubeMap;
    case GL_POLYGON_SMOOTH: return &g.polygonSmooth;
    case GL_SAMPLE_SHADING: return &g.sampleShading;
    case GL_SAMPLE_MASK: return &g.sampleMask;
    default:
        if (cap >= GL_CLIP_DISTANCE0 && cap < GL_CLIP_DISTANCE0 + 8) { *bits = DIRTY_RASTER; return &g.clipDistance[cap - GL_CLIP_DISTANCE0]; }
        return nullptr;
    }
}

namespace gl {

// GL_BLEND is per draw buffer (glEnablei); the non-indexed forms set every buffer and read buffer 0.
static void setBlendMask(uint8_t m) {
    if (g.blendMask == m) return;
    g.blendMask = m;
    g.blend = m != 0;
    g.dirty |= DIRTY_BLEND;
}

void Enable(GLenum cap) {
    if (cap == GL_BLEND) return setBlendMask(0xFF);
    uint64_t bits;
    bool *c = capability(cap, &bits);
    if (!c) return VSM_GL_ERROR(GL_INVALID_ENUM, "glEnable: unknown capability");
    set(*c, true, bits);
}

void Disable(GLenum cap) {
    if (cap == GL_BLEND) return setBlendMask(0);
    uint64_t bits;
    bool *c = capability(cap, &bits);
    if (!c) return VSM_GL_ERROR(GL_INVALID_ENUM, "glDisable: unknown capability");
    set(*c, false, bits);
}

GLboolean IsEnabled(GLenum cap) {
    if (cap == GL_BLEND) return (g.blendMask & 1) ? GL_TRUE : GL_FALSE;
    uint64_t bits;
    bool *c = capability(cap, &bits);
    if (!c) {
        VSM_GL_ERROR(GL_INVALID_ENUM, "glIsEnabled: unknown capability");
        return GL_FALSE;
    }
    return *c ? GL_TRUE : GL_FALSE;
}

// ---- blend ------------------------------------------------------------------------------------------------------

static bool validBlendFactor(GLenum f) {
    switch (f) {
    case GL_ZERO: case GL_ONE: case GL_SRC_COLOR: case GL_ONE_MINUS_SRC_COLOR: case GL_DST_COLOR: case GL_ONE_MINUS_DST_COLOR:
    case GL_SRC_ALPHA: case GL_ONE_MINUS_SRC_ALPHA: case GL_DST_ALPHA: case GL_ONE_MINUS_DST_ALPHA:
    case GL_CONSTANT_COLOR: case GL_ONE_MINUS_CONSTANT_COLOR: case GL_CONSTANT_ALPHA: case GL_ONE_MINUS_CONSTANT_ALPHA:
    case GL_SRC_ALPHA_SATURATE: case GL_SRC1_COLOR: case GL_ONE_MINUS_SRC1_COLOR: case GL_SRC1_ALPHA: case GL_ONE_MINUS_SRC1_ALPHA:
        return true;
    default: return false;
    }
}
static bool validBlendEquation(GLenum e) {
    return e == GL_FUNC_ADD || e == GL_FUNC_SUBTRACT || e == GL_FUNC_REVERSE_SUBTRACT || e == GL_MIN || e == GL_MAX;
}
static inline void setFunc(BlendState &b, GLenum srcRGB, GLenum dstRGB, GLenum srcAlpha, GLenum dstAlpha) {
    if (b.srcRGB != srcRGB || b.dstRGB != dstRGB || b.srcAlpha != srcAlpha || b.dstAlpha != dstAlpha) {
        b.srcRGB = srcRGB; b.dstRGB = dstRGB; b.srcAlpha = srcAlpha; b.dstAlpha = dstAlpha;
        g.dirty |= DIRTY_BLEND;
    }
}
static inline void setEquation(BlendState &b, GLenum rgb, GLenum alpha) {
    if (b.eqRGB != rgb || b.eqAlpha != alpha) {
        b.eqRGB = rgb; b.eqAlpha = alpha;
        g.dirty |= DIRTY_BLEND;
    }
}

void BlendFuncSeparate(GLenum sfactorRGB, GLenum dfactorRGB, GLenum sfactorAlpha, GLenum dfactorAlpha) {
    if (!validBlendFactor(sfactorRGB) || !validBlendFactor(dfactorRGB) || !validBlendFactor(sfactorAlpha) || !validBlendFactor(dfactorAlpha))
        return VSM_GL_ERROR(GL_INVALID_ENUM, "glBlendFunc*: unknown factor");
    for (auto &b : g.blendState) setFunc(b, sfactorRGB, dfactorRGB, sfactorAlpha, dfactorAlpha);
}
void BlendFunc(GLenum sfactor, GLenum dfactor) { BlendFuncSeparate(sfactor, dfactor, sfactor, dfactor); }
void BlendFunci(GLuint buf, GLenum src, GLenum dst) {
    if (buf >= (GLuint)kMaxColorAttachments) return VSM_GL_ERROR(GL_INVALID_VALUE, "glBlendFunci: draw buffer index out of range");
    if (!validBlendFactor(src) || !validBlendFactor(dst)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glBlendFunci: unknown factor");
    setFunc(g.blendState[buf], src, dst, src, dst);
}
void BlendEquationSeparate(GLenum modeRGB, GLenum modeAlpha) {
    if (!validBlendEquation(modeRGB) || !validBlendEquation(modeAlpha)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glBlendEquation*: unknown mode");
    for (auto &b : g.blendState) setEquation(b, modeRGB, modeAlpha);
}
void BlendEquation(GLenum mode) { BlendEquationSeparate(mode, mode); }
void BlendEquationi(GLuint buf, GLenum mode) {
    if (buf >= (GLuint)kMaxColorAttachments) return VSM_GL_ERROR(GL_INVALID_VALUE, "glBlendEquationi: draw buffer index out of range");
    if (!validBlendEquation(mode)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glBlendEquationi: unknown mode");
    setEquation(g.blendState[buf], mode, mode);
}

void ColorMask(GLboolean red, GLboolean green, GLboolean blue, GLboolean alpha) {
    for (auto &m : g.colorMask) {
        set(m[0], red != 0, DIRTY_BLEND);
        set(m[1], green != 0, DIRTY_BLEND);
        set(m[2], blue != 0, DIRTY_BLEND);
        set(m[3], alpha != 0, DIRTY_BLEND);
    }
}

// ---- depth and stencil ------------------------------------------------------------------------------------------

static bool validCompare(GLenum f) { return f >= GL_NEVER && f <= GL_ALWAYS; }

void DepthFunc(GLenum func) {
    if (!validCompare(func)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glDepthFunc: unknown function");
    set(g.depthFunc, func, DIRTY_DEPTH_STENCIL);
}
void DepthMask(GLboolean flag) { set(g.depthMask, flag != 0, DIRTY_DEPTH_STENCIL); }

void DepthRangef(GLclampf n, GLclampf f) {
    // GL clamps both to [0, 1]. The game passes (0, 20000) in its 2D mode: that is (0, 1).
    float nn = n < 0 ? 0 : n > 1 ? 1 : n, ff = f < 0 ? 0 : f > 1 ? 1 : f;
    set(g.depthRangeNear, nn, DIRTY_VIEWPORT);
    set(g.depthRangeFar, ff, DIRTY_VIEWPORT);
}

void StencilFunc(GLenum func, GLint ref, GLuint mask) {
    if (!validCompare(func)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glStencilFunc: unknown function");
    for (StencilFace *s : {&g.stencilFront, &g.stencilBack}) {
        set(s->func, func, DIRTY_DEPTH_STENCIL);
        set(s->valueMask, mask, DIRTY_DEPTH_STENCIL);
        set(s->ref, ref, DIRTY_STENCIL_REF);
    }
}
void StencilMask(GLuint mask) {
    set(g.stencilFront.writeMask, mask, DIRTY_DEPTH_STENCIL);
    set(g.stencilBack.writeMask, mask, DIRTY_DEPTH_STENCIL);
}
static bool validStencilOp(GLenum o) {
    switch (o) {
    case GL_KEEP: case GL_ZERO: case GL_REPLACE: case GL_INCR: case GL_INCR_WRAP: case GL_DECR: case GL_DECR_WRAP: case GL_INVERT: return true;
    default: return false;
    }
}
void StencilOp(GLenum fail, GLenum zfail, GLenum zpass) {
    if (!validStencilOp(fail) || !validStencilOp(zfail) || !validStencilOp(zpass)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glStencilOp: unknown operation");
    for (StencilFace *s : {&g.stencilFront, &g.stencilBack}) {
        set(s->sfail, fail, DIRTY_DEPTH_STENCIL);
        set(s->dpfail, zfail, DIRTY_DEPTH_STENCIL);
        set(s->dppass, zpass, DIRTY_DEPTH_STENCIL);
    }
}

// ---- rasteriser -------------------------------------------------------------------------------------------------

void CullFace(GLenum mode) {
    if (mode != GL_FRONT && mode != GL_BACK && mode != GL_FRONT_AND_BACK) return VSM_GL_ERROR(GL_INVALID_ENUM, "glCullFace: unknown face");
    set(g.cullFaceMode, mode, DIRTY_RASTER);
}

void PolygonMode(GLenum face, GLenum mode) {
    if (mode != GL_FILL && mode != GL_LINE && mode != GL_POINT) return VSM_GL_ERROR(GL_INVALID_ENUM, "glPolygonMode: unknown mode");
    // Core profile has one mode for both faces and only accepts GL_FRONT_AND_BACK: GL_FRONT and GL_BACK are
    // GL_INVALID_ENUM and change nothing on Apple's GL (probed 2026-12-20). vsimgui passes them when it restores state;
    // it gets the same errors as on Apple.
    if (face != GL_FRONT_AND_BACK) return VSM_GL_ERROR(GL_INVALID_ENUM, "glPolygonMode: face must be GL_FRONT_AND_BACK in a core profile");
    set(g.polygonMode, mode, DIRTY_RASTER);
}

void LineWidth(GLfloat width) {
    if (!(width > 0)) return VSM_GL_ERROR(GL_INVALID_VALUE, "glLineWidth: width must be positive");
    // A forward-compatible context (the game's) rejects wide lines: Apple's GL gives GL_INVALID_VALUE for any width
    // above 1 and keeps the old width (GL_ALIASED_LINE_WIDTH_RANGE is 1..1; probed 2026-12-20). So the block outline
    // width setting has no effect on Apple's GL either, and one-pixel lines are Apple's picture.
    if (width > 1) return VSM_GL_ERROR(GL_INVALID_VALUE, "glLineWidth: wide lines are not available in a forward-compatible context");
    // Recorded and reported by glGet. Lines are drawn one pixel wide (CONVENTIONS.md section 9).
    set(g.lineWidth, width, DIRTY_LINE);
}

void Hint(GLenum target, GLenum mode) {
    if (mode != GL_FASTEST && mode != GL_NICEST && mode != GL_DONT_CARE) return VSM_GL_ERROR(GL_INVALID_ENUM, "glHint: unknown mode");
    switch (target) {
    case GL_LINE_SMOOTH_HINT: g.lineSmoothHint = mode; break;
    // No effect on Metal; recorded so glGet answers (any-mod pass).
    case GL_POLYGON_SMOOTH_HINT: g.polygonSmoothHint = mode; break;
    case GL_TEXTURE_COMPRESSION_HINT: g.textureCompressionHint = mode; break;
    case GL_FRAGMENT_SHADER_DERIVATIVE_HINT: g.derivativeHint = mode; break;
    default: return VSM_GL_ERROR(GL_INVALID_ENUM, "glHint: unknown target");
    }
}

void Viewport(GLint x, GLint y, GLsizei width, GLsizei height) {
    if (width < 0 || height < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glViewport: negative size");
    const GLint v[4] = {x, y, width, height};
    for (int i = 0; i < 4; i++) set(g.viewport[i], v[i], DIRTY_VIEWPORT);
}

void Scissor(GLint x, GLint y, GLsizei width, GLsizei height) {
    if (width < 0 || height < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glScissor: negative size");
    const GLint v[4] = {x, y, width, height};
    for (int i = 0; i < 4; i++) set(g.scissor[i], v[i], DIRTY_SCISSOR);
}

// ---- clear values, pixel store, debug ---------------------------------------------------------------------------

void ClearColor(GLclampf red, GLclampf green, GLclampf blue, GLclampf alpha) {
    g.clearColor[0] = red; g.clearColor[1] = green; g.clearColor[2] = blue; g.clearColor[3] = alpha;
}

void PixelStorei(GLenum pname, GLint param) {
    switch (pname) {
    case GL_PACK_ALIGNMENT: case GL_UNPACK_ALIGNMENT:
        if (param != 1 && param != 2 && param != 4 && param != 8) return VSM_GL_ERROR(GL_INVALID_VALUE, "glPixelStorei: alignment must be 1, 2, 4 or 8");
        (pname == GL_PACK_ALIGNMENT ? g.pack : g.unpack).alignment = param;
        return;
    case GL_PACK_ROW_LENGTH: g.pack.rowLength = param; break;
    case GL_PACK_SKIP_ROWS: g.pack.skipRows = param; break;
    case GL_PACK_SKIP_PIXELS: g.pack.skipPixels = param; break;
    case GL_PACK_IMAGE_HEIGHT: g.pack.imageHeight = param; break;
    case GL_PACK_SKIP_IMAGES: g.pack.skipImages = param; break;
    case GL_PACK_SWAP_BYTES: g.pack.swapBytes = param != 0; break;
    case GL_PACK_LSB_FIRST: g.pack.lsbFirst = param != 0; break;
    case GL_UNPACK_ROW_LENGTH: g.unpack.rowLength = param; break;
    case GL_UNPACK_SKIP_ROWS: g.unpack.skipRows = param; break;
    case GL_UNPACK_SKIP_PIXELS: g.unpack.skipPixels = param; break;
    case GL_UNPACK_IMAGE_HEIGHT: g.unpack.imageHeight = param; break;
    case GL_UNPACK_SKIP_IMAGES: g.unpack.skipImages = param; break;
    case GL_UNPACK_SWAP_BYTES: g.unpack.swapBytes = param != 0; break;
    case GL_UNPACK_LSB_FIRST: g.unpack.lsbFirst = param != 0; break;
    default: return VSM_GL_ERROR(GL_INVALID_ENUM, "glPixelStorei: unknown parameter");
    }
    if (param < 0) VSM_GL_ERROR(GL_INVALID_VALUE, "glPixelStorei: negative value");
}

// Outside the inventory; the replayer calls glFinish before reading a frame back.
void Flush(void) {
    // Nothing is held back that glFlush could release: the frame command buffer is committed at swap, and whenever a
    // result is needed sooner. Committing here would only split the frame into more command buffers.
}
void Finish(void) {
    m3::endPass(m3::EndReason::Commit);
    cmd::commit(cmd::Wait::UntilCompleted);
}

void DebugMessageCallback(VSMDEBUGPROC callback, const GLvoid *userParam) {
    // GL_KHR_debug is not advertised, so the game never gets here on macOS. Recorded; the backend sends no messages.
    g.debugCallback = callback;
    g.debugUserParam = userParam;
}


// =================================================================================================================
// The any-mod pass: GL 4.1 state outside the inventory. Every error choice below is what
// Apple's GL answers on this Mac where the specification leaves room.
// =================================================================================================================

void BlendColor(GLfloat red, GLfloat green, GLfloat blue, GLfloat alpha) {
    // Not clamped when stored: Apple reports (2, -1, 0.5, 1) back for those values. Metal clamps for unorm targets
    // when blending, as GL does.
    const float c[4] = {red, green, blue, alpha};
    for (int i = 0; i < 4; i++) set(g.blendColor[i], c[i], DIRTY_BLEND);
}

void BlendFuncSeparatei(GLuint buf, GLenum srcRGB, GLenum dstRGB, GLenum srcAlpha, GLenum dstAlpha) {
    if (buf >= (GLuint)kMaxColorAttachments) return VSM_GL_ERROR(GL_INVALID_VALUE, "glBlendFuncSeparatei: draw buffer index out of range");
    if (!validBlendFactor(srcRGB) || !validBlendFactor(dstRGB) || !validBlendFactor(srcAlpha) || !validBlendFactor(dstAlpha))
        return VSM_GL_ERROR(GL_INVALID_ENUM, "glBlendFuncSeparatei: unknown factor");
    setFunc(g.blendState[buf], srcRGB, dstRGB, srcAlpha, dstAlpha);
}

void BlendEquationSeparatei(GLuint buf, GLenum modeRGB, GLenum modeAlpha) {
    if (buf >= (GLuint)kMaxColorAttachments) return VSM_GL_ERROR(GL_INVALID_VALUE, "glBlendEquationSeparatei: draw buffer index out of range");
    if (!validBlendEquation(modeRGB) || !validBlendEquation(modeAlpha)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glBlendEquationSeparatei: unknown mode");
    setEquation(g.blendState[buf], modeRGB, modeAlpha);
}

void ColorMaski(GLuint buf, GLboolean red, GLboolean green, GLboolean blue, GLboolean alpha) {
    if (buf >= (GLuint)kMaxColorAttachments) return VSM_GL_ERROR(GL_INVALID_VALUE, "glColorMaski: draw buffer index out of range");
    bool *m = g.colorMask[buf];
    set(m[0], red != 0, DIRTY_BLEND);
    set(m[1], green != 0, DIRTY_BLEND);
    set(m[2], blue != 0, DIRTY_BLEND);
    set(m[3], alpha != 0, DIRTY_BLEND);
}

// glEnablei / glDisablei / glIsEnabledi: GL_BLEND per draw buffer; GL_SCISSOR_TEST index 0 (viewport arrays, which
// would give it 16 indices, are not implemented). Apple: any other capability is GL_INVALID_ENUM, an index past the
// draw buffers GL_INVALID_VALUE.
static bool indexedCap(GLenum cap, GLuint index, const char *fn) {
    if (cap == GL_BLEND) {
        if (index >= (GLuint)kMaxColorAttachments) { VSM_GL_ERROR(GL_INVALID_VALUE, fn); return false; }
        return true;
    }
    if (cap == GL_SCISSOR_TEST) {
        if (index >= 16) { VSM_GL_ERROR(GL_INVALID_VALUE, fn); return false; }
        if (index > 0) {
            VSM_UNSUPPORTED(GL_INVALID_OPERATION, "glEnablei/glDisablei(GL_SCISSOR_TEST, i > 0): viewport arrays are not implemented by vsmetal");
            return false;
        }
        return true;
    }
    VSM_GL_ERROR(GL_INVALID_ENUM, fn);
    return false;
}

void Enablei(GLenum target, GLuint index) {
    if (!indexedCap(target, index, "glEnablei: bad capability or index")) return;
    if (target == GL_BLEND) setBlendMask((uint8_t)(g.blendMask | (1u << index)));
    else set(g.scissorTest, true, DIRTY_SCISSOR);
}

void Disablei(GLenum target, GLuint index) {
    if (!indexedCap(target, index, "glDisablei: bad capability or index")) return;
    if (target == GL_BLEND) setBlendMask((uint8_t)(g.blendMask & ~(1u << index)));
    else set(g.scissorTest, false, DIRTY_SCISSOR);
}

GLboolean IsEnabledi(GLenum target, GLuint index) {
    if (!indexedCap(target, index, "glIsEnabledi: bad capability or index")) return GL_FALSE;
    if (target == GL_BLEND) return ((g.blendMask >> index) & 1) ? GL_TRUE : GL_FALSE;
    return g.scissorTest ? GL_TRUE : GL_FALSE;
}

void PolygonOffset(GLfloat factor, GLfloat units) {
    // M5 applies it as the encoder's depth bias (dynamic.mm, applyDepthBias) when GL_POLYGON_OFFSET_* is enabled.
    set(g.polygonOffsetFactor, factor, DIRTY_RASTER);
    set(g.polygonOffsetUnits, units, DIRTY_RASTER);
}

static inline float clamp01(double x) { return x < 0 ? 0.0f : x > 1 ? 1.0f : (float)x; }

void ClearDepth(GLdouble depth) { g.clearDepth = clamp01(depth); } // Apple: glClearDepth(2) reads back 1
void ClearDepthf(GLclampf d) { g.clearDepth = clamp01(d); }
void ClearStencil(GLint s) { g.clearStencil = s & 0xFF; } // Apple reads 0x1FF back as 255 (8 stencil bits)

static bool faceArg(GLenum face, StencilFace **a, StencilFace **b) {
    if (face == GL_FRONT) { *a = &g.stencilFront; *b = nullptr; return true; }
    if (face == GL_BACK) { *a = &g.stencilBack; *b = nullptr; return true; }
    if (face == GL_FRONT_AND_BACK) { *a = &g.stencilFront; *b = &g.stencilBack; return true; }
    return false;
}

void StencilFuncSeparate(GLenum face, GLenum func, GLint ref, GLuint mask) {
    StencilFace *a, *b;
    if (!faceArg(face, &a, &b)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glStencilFuncSeparate: unknown face");
    if (!validCompare(func)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glStencilFuncSeparate: unknown function");
    for (StencilFace *s : {a, b}) {
        if (!s) continue;
        set(s->func, func, DIRTY_DEPTH_STENCIL);
        set(s->valueMask, mask, DIRTY_DEPTH_STENCIL);
        set(s->ref, ref, DIRTY_STENCIL_REF);
    }
}

void StencilMaskSeparate(GLenum face, GLuint mask) {
    StencilFace *a, *b;
    if (!faceArg(face, &a, &b)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glStencilMaskSeparate: unknown face");
    for (StencilFace *s : {a, b})
        if (s) set(s->writeMask, mask, DIRTY_DEPTH_STENCIL);
}

void StencilOpSeparate(GLenum face, GLenum sfail, GLenum dpfail, GLenum dppass) {
    StencilFace *a, *b;
    if (!faceArg(face, &a, &b)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glStencilOpSeparate: unknown face");
    if (!validStencilOp(sfail) || !validStencilOp(dpfail) || !validStencilOp(dppass)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glStencilOpSeparate: unknown operation");
    for (StencilFace *s : {a, b}) {
        if (!s) continue;
        set(s->sfail, sfail, DIRTY_DEPTH_STENCIL);
        set(s->dpfail, dpfail, DIRTY_DEPTH_STENCIL);
        set(s->dppass, dppass, DIRTY_DEPTH_STENCIL);
    }
}

void FrontFace(GLenum mode) {
    // M5 maps it through frontFacingWindingFor() (CONVENTIONS.md section 2); M3's full-screen proof reads it too.
    if (mode != GL_CW && mode != GL_CCW) return VSM_GL_ERROR(GL_INVALID_ENUM, "glFrontFace: mode must be GL_CW or GL_CCW");
    set(g.frontFace, mode, DIRTY_RASTER);
}

void DepthRange(GLdouble n, GLdouble f) { DepthRangef((GLfloat)n, (GLfloat)f); }

void ProvokingVertex(GLenum mode) {
    // GL_FIRST_VERTEX_CONVENTION is Metal's own rule: M6 then draws programs with flat varyings as given, without
    // the last-vertex-first rotation (CONVENTIONS.md section 5).
    if (mode != GL_FIRST_VERTEX_CONVENTION && mode != GL_LAST_VERTEX_CONVENTION) return VSM_GL_ERROR(GL_INVALID_ENUM, "glProvokingVertex: unknown mode");
    set(g.provokingVertex, mode, DIRTY_VAO);
}

void LogicOp(GLenum opcode) {
    if (opcode < GL_CLEAR || opcode > GL_SET) return VSM_GL_ERROR(GL_INVALID_ENUM, "glLogicOp: unknown operation");
    set(g.logicOp, opcode, DIRTY_BLEND);
}

void PointSize(GLfloat size) {
    if (!(size > 0)) return VSM_GL_ERROR(GL_INVALID_VALUE, "glPointSize: size must be positive");
    set(g.pointSize, size, DIRTY_RASTER);
}

static void pointParameter(GLenum pname, GLfloat f, GLint i, const char *fn) {
    switch (pname) {
    case GL_POINT_FADE_THRESHOLD_SIZE:
        if (f < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glPointParameter: negative fade threshold");
        g.pointFadeThreshold = f;
        return;
    case GL_POINT_SPRITE_COORD_ORIGIN:
        if (i != GL_LOWER_LEFT && i != GL_UPPER_LEFT) return VSM_GL_ERROR(GL_INVALID_ENUM, "glPointParameter: origin must be GL_LOWER_LEFT or GL_UPPER_LEFT");
        g.pointSpriteCoordOrigin = (GLenum)i;
        return;
    default:
        // Apple accepts the compatibility names (GL_POINT_SIZE_MIN ...) without an error and they do nothing in a
        // core context; so does this backend.
        VSM_LOG_ONCE(LOG_INFO, "%s: parameter 0x%04X has no effect in a core profile; accepted", fn, pname);
        return;
    }
}
void PointParameterf(GLenum pname, GLfloat param) { pointParameter(pname, param, (GLint)param, "glPointParameterf"); }
void PointParameterfv(GLenum pname, const GLfloat *params) { pointParameter(pname, params[0], (GLint)params[0], "glPointParameterfv"); }
void PointParameteri(GLenum pname, GLint param) { pointParameter(pname, (GLfloat)param, param, "glPointParameteri"); }
void PointParameteriv(GLenum pname, const GLint *params) { pointParameter(pname, (GLfloat)params[0], params[0], "glPointParameteriv"); }

void PrimitiveRestartIndex(GLuint index) { g.primitiveRestartIndex = index; } // M6 reads it at draw time

void SampleCoverage(GLfloat value, GLboolean invert) {
    g.sampleCoverageValue = clamp01(value);
    g.sampleCoverageInvert = invert != 0;
}

void SampleMaski(GLuint maskNumber, GLbitfield mask) {
    if (maskNumber >= 1) return VSM_GL_ERROR(GL_INVALID_VALUE, "glSampleMaski: GL_MAX_SAMPLE_MASK_WORDS is 1");
    g.sampleMaskValue = mask;
}

void MinSampleShading(GLfloat value) { g.minSampleShading = clamp01(value); }

void ClampColor(GLenum target, GLenum clamp) {
    // Core profile: only the read colour clamp exists (Apple: GL_CLAMP_VERTEX_COLOR / _FRAGMENT_COLOR are
    // GL_INVALID_ENUM). M7 honours it for float readbacks.
    if (target != GL_CLAMP_READ_COLOR) return VSM_GL_ERROR(GL_INVALID_ENUM, "glClampColor: target must be GL_CLAMP_READ_COLOR");
    if (clamp != GL_TRUE && clamp != GL_FALSE && clamp != GL_FIXED_ONLY) return VSM_GL_ERROR(GL_INVALID_ENUM, "glClampColor: clamp must be GL_TRUE, GL_FALSE or GL_FIXED_ONLY");
    g.clampReadColor = clamp;
}

void PixelStoref(GLenum pname, GLfloat param) {
    // GL: boolean parameters are true for any non-zero value (Apple: 0.4 -> 1); integer ones are rounded, and an
    // alignment that is not 1, 2, 4 or 8 after rounding is GL_INVALID_VALUE (Apple: 2.4 -> error, nothing changes).
    if (pname == GL_PACK_SWAP_BYTES || pname == GL_PACK_LSB_FIRST || pname == GL_UNPACK_SWAP_BYTES || pname == GL_UNPACK_LSB_FIRST)
        return PixelStorei(pname, param != 0 ? 1 : 0);
    if ((pname == GL_PACK_ALIGNMENT || pname == GL_UNPACK_ALIGNMENT) && param != (GLfloat)(GLint)param)
        return VSM_GL_ERROR(GL_INVALID_VALUE, "glPixelStoref: alignment must be 1, 2, 4 or 8");
    PixelStorei(pname, (GLint)lroundf(param));
}

void ReleaseShaderCompiler(void) {} // a hint; the translator keeps nothing worth releasing

void GetShaderPrecisionFormat(GLenum shadertype, GLenum precisiontype, GLint *range, GLint *precision) {
    if (shadertype != GL_VERTEX_SHADER && shadertype != GL_FRAGMENT_SHADER) return VSM_GL_ERROR(GL_INVALID_ENUM, "glGetShaderPrecisionFormat: shader type must be vertex or fragment");
    switch (precisiontype) {
    case GL_LOW_FLOAT: case GL_MEDIUM_FLOAT: case GL_HIGH_FLOAT: range[0] = 127; range[1] = 127; *precision = 23; return; // IEEE single, as Apple
    case GL_LOW_INT: case GL_MEDIUM_INT: case GL_HIGH_INT: range[0] = 31; range[1] = 30; *precision = 0; return;
    default: return VSM_GL_ERROR(GL_INVALID_ENUM, "glGetShaderPrecisionFormat: unknown precision type");
    }
}

void GetMultisamplefv(GLenum pname, GLuint index, GLfloat *val) {
    if (pname != GL_SAMPLE_POSITION) return VSM_GL_ERROR(GL_INVALID_ENUM, "glGetMultisamplefv: pname must be GL_SAMPLE_POSITION");
    // the draw framebuffer's sample positions, Metal's standard ones (Apple's GL gives the same for 4 samples,
    // probe msaa.out). GL's y offset is Metal's: rows are stored in GL order (CONVENTIONS.md section 1).
    // Single-sampled: GL_INVALID_VALUE for any index (GL: index >= GL_SAMPLES).
    const int n = framebufferSamples(drawFramebuffer());
    if (index >= (GLuint)n) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetMultisamplefv: index >= GL_SAMPLES of the draw framebuffer");
    MTLSamplePosition pos[4];
    [dev.device getDefaultSamplePositions:pos count:(NSUInteger)n];
    if (val) { val[0] = pos[index].x; val[1] = pos[index].y; }
}

} // namespace gl
} // namespace vsm
