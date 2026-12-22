// Fan-out of core's notifications to the modules (see the end of vsm/modules.h).
#include "vsm/modules.h"

namespace vsm { namespace hooks {

void bufferDeleted(Buffer *b) { m6::onBufferDeleted(b); m1::onBufferDeleted(b); }
// M6 first: its per-slot cache compares object addresses, and the next object can get the same address .
void textureDeleted(Texture *t) { m6::onTextureDeleted(t); m3::onTextureDeleted(t); m2::onTextureDeleted(t); }
void samplerDeleted(Sampler *s) { m6::onSamplerDeleted(s); m2::onSamplerDeleted(s); }
void framebufferDeleted(Framebuffer *f) { m3::onFramebufferDeleted(f); }
void vertexArrayDeleted(VertexArray *v) { m6::onVertexArrayDeleted(v); }
void queryDeleted(Query *q) { m7::onQueryDeleted(q); }
void windowResized(Window *w) { m3::onWindowResized(w); m8::onWindowResized(w); }
// Users before owners: modules that cache other modules' objects drop them first.
void contextReset() { m6::onContextReset(); m5::onContextReset(); m7::onContextReset(); m4::onContextReset(); m3::onContextReset(); m2::onContextReset(); m1::onContextReset(); m8::onContextReset(); }
void frameEnded(Window *w) { m6::onFrameEnded(w); m5::onFrameEnded(w); m7::onFrameEnded(w); m4::onFrameEnded(w); m3::onFrameEnded(w); m2::onFrameEnded(w); m1::onFrameEnded(w); }

}} // namespace vsm::hooks
