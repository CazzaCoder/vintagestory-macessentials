// M3 diagnostics (passlog.mm): per-frame pass log and per-pass GPU times. Off unless VSMETAL_PASS_LOG is set.
#pragma once
#import <Metal/Metal.h>
#include "vsm/modules.h"

namespace vsm { namespace m3 { namespace passlog {
extern bool gOn;
void init();
// objs: GL texture per colour attachment, then depth, then stencil (null = framebuffer 0 or unknown).
void beginPass(MTLRenderPassDescriptor *d, GLuint fbName, Texture *const objs[kMaxColorAttachments + 2], const char *kind);
void afterEncoderCreated(MTLRenderPassDescriptor *d);
void storeResolved(int slot, MTLStoreAction a, uint64_t bytes); // slot -1 = depth/stencil
void endPass(int why);
void read(Texture *t, int why);
void note(const char *s);
void frameEnded();
// VSMETAL_DRAW_STATS: one GL draw about to be encoded on enc (M6 calls it after prepare()).
// Returns false when the draw is to be skipped (VSM_GPU2_SKIPZERO measurement).
bool drawStat(id<MTLRenderCommandEncoder> enc, uint64_t indices, uint32_t instances);
}}} // namespace vsm::m3::passlog
