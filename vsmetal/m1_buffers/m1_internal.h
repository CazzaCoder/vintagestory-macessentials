// M1 private header: introspection for M1's own tests and benchmarks. Other modules must not include it; they use
// vsm::m1 in core/vsm/modules.h.
#pragma once
#include <stddef.h>
#include <stdint.h>

namespace vsm {
struct Buffer;
namespace m1 {
namespace detail {

struct PoolStats {
    size_t freeBuffers, freeBytes;       // storage waiting in the size-bucketed pool
    size_t retiredBuffers;               // storage waiting for its last GPU use to complete
    size_t scratchChunksInFlight, scratchChunksFree, scratchChunkBytes;
    uint64_t poolHits, poolMisses;       // acquisitions served from the pool / by a new MTLBuffer
    uint64_t shadowFullBuilds, shadowPartialBuilds, shadowRenames, shadowIndicesWritten;
    uint64_t scratchLarge;               // scratch requests too big for a chunk (dedicated buffer)
    uint64_t syncWaits;                  // times M1 had to wait for the GPU (persistently mapped buffer written
                                         //   with glBufferSubData while the GPU may read it)
    uint64_t slabs, blocksCarved, blockReuses; // small buffers: slab MTLBuffers made, blocks cut from them, reused
    size_t slabCount, freeBlocks, retiredBlocks;
    uint64_t spareReuses, spareMisses, spareBytesCopied; // renames of large buffers through their own spares
    size_t spareBuffers;
};

// Buffers whose size class is at most this are blocks of shared 4 MB slabs (b->mtl is the slab, b->mtlOffset the block).
constexpr size_t kSubAllocMax = 64u << 10;
PoolStats poolStats();
void resetCounters();

// The size class (bytes actually allocated) for a request of `n` bytes.
size_t sizeClass(size_t n);
// Moves retired storage whose last use has completed into the pool (normally done lazily and at frame end).
void collect();
// Number of shadows the buffer currently has.
int shadowCount(Buffer *b);
// Large buffers with a rename history (registered for the frame-end walk). Must drop when they are deleted.
size_t historyCount();

constexpr size_t kScratchChunkSize = 4u << 20;

} // namespace detail
} // namespace m1
} // namespace vsm
