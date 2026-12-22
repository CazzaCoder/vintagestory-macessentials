// M7-private declarations: shared between the module's files and its tests. Not part of the module interface.
#pragma once
#include <stddef.h>
#include <stdint.h>

namespace vsm {
namespace m7 {

// Visibility-slot bookkeeping, for tests (leak checks).
struct DebugCounts {
    int chunks;
    uint32_t capacity, freeSlots;
    bool segmentOpen;
};
DebugCounts debugCounts();

// In-place byte swizzles used by the readback fast paths (exposed for tests and the benchmark).
// Swaps bytes 0 and 2 of every 4-byte pixel (RGBA <-> BGRA); with forceAlpha, byte 3 becomes 0xFF.
void swizzleRB(uint8_t *p, size_t pixels, bool forceAlpha);
// Sets byte 3 of every 4-byte pixel to 0xFF.
void forceAlpha(uint8_t *p, size_t pixels);
// 4-byte pixels to 3-byte pixels; swapRB exchanges bytes 0 and 2 (RGBA -> BGR).
void pack3(const uint8_t *src, uint8_t *dst, size_t pixels, bool swapRB);

} // namespace m7
} // namespace vsm
