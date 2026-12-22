// Weak fail-safe definitions of every inter-module interface function in vsm/modules.h. A module replaces one by
// defining the same function (without the weak attribute) in its own folder. With only these, the dylib loads,
// records state and answers queries, and draws nothing.
#include "vsm/modules.h"

#define VSM_WEAK __attribute__((weak))
#define VSM_MISSING(module, what) VSM_LOG_ONCE(::vsm::LOG_WARN, "%s: module " module " is not implemented yet", what)

namespace vsm {

namespace m1 {
VSM_WEAK id<MTLBuffer> bufferForDraw(Buffer *b) { VSM_MISSING("M1", "bufferForDraw"); return b ? b->mtl : nil; }
VSM_WEAK id<MTLBuffer> indexBufferForDraw(Buffer *b, GLenum, GLenum, IndexOrder, size_t, bool *widened, size_t *baseOffset) { if (widened) *widened = false; if (baseOffset) *baseOffset = b ? b->mtlOffset : 0; VSM_MISSING("M1", "indexBufferForDraw"); return b ? b->mtl : nil; }
VSM_WEAK Scratch scratch(size_t, size_t) { VSM_MISSING("M1", "scratch"); return Scratch{nil, 0, nullptr}; }
VSM_WEAK void *cpuContents(Buffer *b, bool) { VSM_MISSING("M1", "cpuContents"); return b && b->mtl ? (uint8_t *)cpuOf(b->mtl) + b->mtlOffset : nullptr; }
VSM_WEAK void onBufferDeleted(Buffer *) {}
VSM_WEAK void onContextReset() {}
VSM_WEAK void onFrameEnded(Window *) {}
} // namespace m1

namespace m2 {
VSM_WEAK id<MTLTexture> textureForSampling(Texture *t, SampleAs) { VSM_MISSING("M2", "textureForSampling"); return t ? t->mtl : nil; }
VSM_WEAK id<MTLTexture> textureForSampling(Texture *t, Sampler *, SampleAs how) { return textureForSampling(t, how); }
VSM_WEAK id<MTLSamplerState> samplerFor(Texture *, Sampler *, SampleAs) { VSM_MISSING("M2", "samplerFor"); return nil; }
VSM_WEAK AttachmentTarget attachmentTarget(Texture *, GLint, GLint) { VSM_MISSING("M2", "attachmentTarget"); return AttachmentTarget{nil, 0, 0, MTLPixelFormatInvalid, false, 0, 0}; }
VSM_WEAK id<MTLTexture> fallbackTexture(GLenum, SampleAs) { VSM_MISSING("M2", "fallbackTexture"); return nil; }
VSM_WEAK int packedKindOf(GLenum) { return 0; }
VSM_WEAK int packedKindOfFormat(MTLPixelFormat) { return 0; }
VSM_WEAK int packedBytes(int) { return 0; }
VSM_WEAK int packedFields(int) { return 0; }
VSM_WEAK void packFields(int, bool, const double *, const uint8_t *, uint8_t *) {}
VSM_WEAK void unpackFields(int, bool, const uint8_t *, double *f, uint8_t *bits) { f[0] = f[1] = f[2] = 0; f[3] = 1; bits[0] = bits[1] = bits[2] = bits[3] = 0; }
VSM_WEAK void onTextureDeleted(Texture *) {}
VSM_WEAK void onSamplerDeleted(Sampler *) {}
VSM_WEAK void onContextReset() {}
VSM_WEAK void onFrameEnded(Window *) {}
} // namespace m2

namespace m3 {
static PassLayout sNoLayout = {};
VSM_WEAK id<MTLRenderCommandEncoder> ensurePass() { VSM_MISSING("M3", "ensurePass"); return nil; }
VSM_WEAK id<MTLRenderCommandEncoder> openEncoder() { return nil; }
VSM_WEAK uint64_t passSerial() { return 0; }
VSM_WEAK const PassLayout &passLayout() { return sNoLayout; }
VSM_WEAK void passSize(int *width, int *height) { *width = 0; *height = 0; }
VSM_WEAK void endPass(EndReason) {}
VSM_WEAK void willUseTexture(Texture *, EndReason) {}
VSM_WEAK AttachmentUse openPassUse(Texture *) { return AttachmentUse::None; }
VSM_WEAK void flushPendingClears(Framebuffer *) {}
VSM_WEAK void ensureDefaultFramebuffer(Window *) { VSM_MISSING("M3", "ensureDefaultFramebuffer"); }
VSM_WEAK m2::AttachmentTarget readSource() { VSM_MISSING("M3", "readSource"); return m2::AttachmentTarget{nil, 0, 0, MTLPixelFormatInvalid, false, 0, 0}; }
VSM_WEAK m2::AttachmentTarget readDepthSource() { return m2::AttachmentTarget{nil, 0, 0, MTLPixelFormatInvalid, false, 0, 0}; }
VSM_WEAK void onTextureDeleted(Texture *) {}
VSM_WEAK void onFramebufferDeleted(Framebuffer *) {}
VSM_WEAK void onWindowResized(Window *w) { ensureDefaultFramebuffer(w); }
VSM_WEAK void onContextReset() {}
VSM_WEAK void onFrameEnded(Window *) {}
} // namespace m3

namespace m4 {
VSM_WEAK const Reflection *reflection(Program *) { VSM_MISSING("M4", "reflection"); return nullptr; }
VSM_WEAK Functions functions(Program *, uint32_t, const PassLayout &, bool, bool, const LogicKey *) { VSM_MISSING("M4", "functions"); return Functions{nil, nil, 0}; }
VSM_WEAK void bindUniforms(Program *, id<MTLRenderCommandEncoder>, bool) { VSM_MISSING("M4", "bindUniforms"); }
VSM_WEAK void setCacheDirectory(const char *) { VSM_MISSING("M4", "setCacheDirectory"); }
VSM_WEAK void onProgramUnbound(Program *) {}
VSM_WEAK void onContextReset() {}
VSM_WEAK void onFrameEnded(Window *) {}
} // namespace m4

namespace m5 {
VSM_WEAK id<MTLRenderPipelineState> pipelineForDraw(MTLPrimitiveTopologyClass) { VSM_MISSING("M5", "pipelineForDraw"); return nil; }
VSM_WEAK void applyDynamicState(id<MTLRenderCommandEncoder>) { VSM_MISSING("M5", "applyDynamicState"); }
VSM_WEAK id<MTLBuffer> constantAttribute(m4::AttribInfo::Base, size_t *offset) { *offset = 0; return nil; }
VSM_WEAK bool drawIsNoOp(GLenum) { return false; }
VSM_WEAK uint32_t constantInputMask(uint32_t *intMask) { if (intMask) *intMask = 0; return 0; }
VSM_WEAK void onContextReset() {}
VSM_WEAK void onFrameEnded(Window *) {}
} // namespace m5

namespace m6 {
VSM_WEAK void onBufferDeleted(Buffer *) {}
VSM_WEAK void onVertexArrayDeleted(VertexArray *) {}
VSM_WEAK void onTextureDeleted(Texture *) {}
VSM_WEAK void onSamplerDeleted(Sampler *) {}
VSM_WEAK void onContextReset() {}
VSM_WEAK void onFrameEnded(Window *) {}
} // namespace m6

namespace m7 {
VSM_WEAK void configurePass(MTLRenderPassDescriptor *) {}
VSM_WEAK void passBegan(id<MTLRenderCommandEncoder>) {}
VSM_WEAK void passEnded() {}
VSM_WEAK int readDefaultFramebuffer(Window *, int, int, uint8_t *) { VSM_MISSING("M7", "readDefaultFramebuffer"); return -1; }
VSM_WEAK void onQueryDeleted(Query *) {}
VSM_WEAK void onContextReset() {}
VSM_WEAK void onFrameEnded(Window *) {}
} // namespace m7

namespace m8 {
// Without M8 an offscreen "window" still works (present = commit), which is all the replayer needs.
VSM_WEAK int attach(Window *w, const VsmWindowDesc *) {
    if (w->offscreen) return 0;
    VSM_MISSING("M8", "attach (real windows)");
    return -1;
}
VSM_WEAK void detach(Window *) {}
VSM_WEAK void present(Window *w) {
    if (!w->offscreen) VSM_MISSING("M8", "present");
    cmd::commit();
}
VSM_WEAK void setSwapInterval(Window *w, int interval) { w->swapInterval = interval; }
VSM_WEAK void setBackingScale(Window *w, double scale) { w->backingScaleOverride = scale; }
VSM_WEAK void framebufferSize(Window *w, int32_t *width, int32_t *height, double *contentsScale) {
    if (width) *width = w->fbWidth;
    if (height) *height = w->fbHeight;
    if (contentsScale) *contentsScale = 1;
}
VSM_WEAK void setColorspace(const char *) {}
VSM_WEAK int copyPresentIntervals(double *, int) { return 0; }
VSM_WEAK void onWindowResized(Window *) {}
VSM_WEAK void onContextReset() {}
} // namespace m8

} // namespace vsm
