// M1: buffer objects on Metal.
//
// Storage model
//   * Every GL buffer with a data store has shared-storage memory (b->mtl at b->mtlOffset), so contents() is the
//     map pointer and every upload is a memcpy. Buffers up to kSubMax bytes (99% of the game's 434,000) are blocks of
//     4 MB "slab" MTLBuffers: creating a Metal buffer costs tens of microseconds and at least a 16 KB page each, which
//     made world load slow and multiplied the memory of small buffers. Larger buffers own an MTLBuffer from a
//     size-bucketed pool, so its length may exceed b->size.
//   * Writes never wait for the GPU. Before writing b->mtl in place, M1 compares b->lastUseSerial with
//     cmd::completedSerial(); if pending GPU work may read the storage, the buffer is RENAMED: it gets a fresh
//     MTLBuffer, whatever must survive is copied across, and the old one is retired to the pool once its last use has
//     completed. MAP_UNSYNCHRONIZED skips the check. A buffer mapped persistently is never renamed. A large buffer
//     renamed for a partial write reuses its own earlier storage once the GPU is done with it, copying only the ranges
//     written since (History): the game rewrites a few KB of three ~1 MB particle buffers every frame.
//   * The GPU only ever READS M1 storage (vertex, index, uniform, blit source). Nothing in the backend writes a GL
//     buffer on the GPU, so CPU reads (glGetBufferSubData, MAP_READ) never wait. Storage is therefore created with
//     MTLResourceHazardTrackingModeUntracked. A module that wants to write an M1 buffer on the GPU must ask for an
//     interface first.
//   * Rotated / widened index shadows live in the buffer's ModulePriv and are kept up to date incrementally from a
//     dirty byte range.
//   * Scratch: bump allocation out of 4 MB shared chunks; a full chunk is tagged with the serial of the open command
//     buffer (every allocation from it was made at that serial or earlier) and reused once that serial completes.
#include <arm_neon.h>

#include <algorithm>
#include <cstring>
#include <unordered_map>
#include <vector>

#include "vsm/modules.h"
#include "vsm_entrypoints.h"
#include "m1_buffers/m1_internal.h"

namespace vsm {
namespace m1 {

using detail::kScratchChunkSize;

namespace {

constexpr MTLResourceOptions kStorageOptions = MTLResourceStorageModeShared | MTLResourceHazardTrackingModeUntracked |
                                               MTLResourceCPUCacheModeDefaultCache;
constexpr GLbitfield kMutableStorageFlags = GL_MAP_READ_BIT | GL_MAP_WRITE_BIT | GL_DYNAMIC_STORAGE_BIT;
constexpr GLbitfield kAllMapBits = GL_MAP_READ_BIT | GL_MAP_WRITE_BIT | GL_MAP_INVALIDATE_RANGE_BIT |
                                   GL_MAP_INVALIDATE_BUFFER_BIT | GL_MAP_FLUSH_EXPLICIT_BIT | GL_MAP_UNSYNCHRONIZED_BIT |
                                   GL_MAP_PERSISTENT_BIT | GL_MAP_COHERENT_BIT;
constexpr GLbitfield kAllStorageBits = GL_MAP_READ_BIT | GL_MAP_WRITE_BIT | GL_MAP_PERSISTENT_BIT | GL_MAP_COHERENT_BIT |
                                       GL_DYNAMIC_STORAGE_BIT | GL_CLIENT_STORAGE_BIT;
constexpr uint64_t kPoolIdleFrames = 240;      // free storage unused this many frames is released
constexpr size_t kPoolKeepBytes = 64u << 20;   // ... but this much is kept regardless of age
constexpr size_t kPoolMaxBytes = 512u << 20;   // free storage above this is released oldest first at frame end
constexpr size_t kSubMax = detail::kSubAllocMax; // buffers whose size class is at most this are slab blocks
constexpr size_t kSlabSize = 4u << 20;         // one slab MTLBuffer
constexpr int kSubClasses = 32;                // size classes up to kSubMax (see subClassIndex)
constexpr uint64_t kNoBlock = ~0ull;

struct PoolEntry { id<MTLBuffer> buf; uint64_t frame; };
struct Retired { id<MTLBuffer> buf; uint64_t serial; };
struct Chunk { id<MTLBuffer> buf; uint8_t *cpu; uint64_t serial; uint64_t frame; };

// A slab block: slab index << 32 | byte offset in the slab.
struct SubClass {
    std::vector<uint64_t> free;   // blocks whose last GPU use has completed
    uint32_t slab = ~0u;          // slab being carved for this class
    size_t carve = 0;             // next unused offset in it
};
struct RetiredBlock { uint64_t block; uint64_t serial; uint8_t cls; };

struct State {
    // Pool of free storage by size class.
    std::unordered_map<size_t, std::vector<PoolEntry>> pool;
    size_t poolBuffers = 0, poolBytes = 0;
    std::vector<Retired> retired;
    // Slabs for small buffers. Slabs are never released (their free blocks are reused), except at context reset.
    std::vector<id<MTLBuffer>> slabs;
    SubClass sub[kSubClasses];
    std::vector<RetiredBlock> retiredBlocks;
    uint32_t gen = 1;             // bumped at context reset: blocks of an older generation are not returned
    // Scratch ring.
    Chunk cur{nil, nullptr, 0, 0};
    size_t curOff = 0;
    std::vector<Chunk> inFlight; // non-decreasing serials
    std::vector<Chunk> freeChunks;
    uint64_t frame = 0;
    detail::PoolStats counters{};
};
// Never destroyed: Buffer objects (and their privFree) may die during static destruction of vsm::g.
State &S = *new State;

inline size_t typeBytes(GLenum type) {
    switch (type) {
    case GL_UNSIGNED_INT: return 4;
    case GL_UNSIGNED_SHORT: return 2;
    case GL_UNSIGNED_BYTE: return 1;
    default: return 0;
    }
}

// ---- pool ------------------------------------------------------------------------------------------------------

size_t sizeClassOf(size_t n) {
    if (n <= 4096) return n <= 256 ? 256 : (n + 255) & ~(size_t)255;
    int msb = 63 - __builtin_clzll((unsigned long long)(n - 1)); // floor(log2(n - 1)), n - 1 >= 4096
    size_t step = ((size_t)1 << msb) / 4;                        // 4 classes per octave: at most 25% slack
    return (n + step - 1) / step * step;
}

void collectRetiredBlocks(uint64_t done) {
    for (size_t i = 0; i < S.retiredBlocks.size();) {
        if (S.retiredBlocks[i].serial <= done) {
            S.sub[S.retiredBlocks[i].cls].free.push_back(S.retiredBlocks[i].block);
            S.retiredBlocks[i] = S.retiredBlocks.back();
            S.retiredBlocks.pop_back();
        } else {
            i++;
        }
    }
}

void collectRetired() {
    if (!S.retiredBlocks.empty()) collectRetiredBlocks(cmd::completedSerial());
    if (S.retired.empty()) return;
    uint64_t done = cmd::completedSerial();
    for (size_t i = 0; i < S.retired.size();) {
        if (S.retired[i].serial <= done) {
            id<MTLBuffer> buf = S.retired[i].buf;
            S.retired[i] = S.retired.back();
            S.retired.pop_back();
            size_t len = buf.length;
            S.pool[len].push_back({buf, S.frame});
            S.poolBuffers++;
            S.poolBytes += len;
        } else {
            i++;
        }
    }
}

// ns_returns_retained: +1, never autoreleased (see cpuOf in device.h: the GL thread has no pool that drains).
__attribute__((ns_returns_retained)) id<MTLBuffer> popPool(size_t cls) {
    auto it = S.pool.find(cls);
    if (it == S.pool.end() || it->second.empty()) return nil;
    id<MTLBuffer> buf = it->second.back().buf;
    it->second.pop_back();
    S.poolBuffers--;
    S.poolBytes -= cls;
    return buf;
}

// Storage of at least n bytes (n > 0) that no pending GPU work uses. nil only if Metal refuses.
__attribute__((ns_returns_retained)) id<MTLBuffer> acquire(size_t n) {
    size_t cls = sizeClassOf(n);
    id<MTLBuffer> buf = popPool(cls);
    if (!buf && !S.retired.empty()) {
        collectRetired();
        buf = popPool(cls);
    }
    if (buf) {
        S.counters.poolHits++;
        return buf;
    }
    S.counters.poolMisses++;
    VSM_POOL {
        buf = [dev.device newBufferWithLength:cls options:kStorageOptions];
    }
    if (!buf) VSM_ERR("M1: newBufferWithLength:%zu failed", cls);
    return buf;
}

// ---- slab blocks ------------------------------------------------------------------------------------------------

// Index of a size class up to kSubMax: 256 .. 4096 in steps of 256 (0..15), then four per octave up to 64 KB (16..31).
inline int subClassIndex(size_t cls) {
    if (cls <= 4096) return (int)(cls / 256) - 1;
    int msb = 63 - __builtin_clzll((unsigned long long)(cls - 1));
    size_t step = ((size_t)1 << msb) / 4;
    return 16 + (msb - 12) * 4 + (int)((cls - ((size_t)1 << msb)) / step) - 1;
}
inline size_t subClassBytes(int idx) {
    if (idx < 16) return (size_t)(idx + 1) * 256;
    int k = idx - 16, msb = 12 + k / 4;
    return ((size_t)1 << msb) + (size_t)(k % 4 + 1) * (((size_t)1 << msb) / 4);
}
inline bool isSubClass(size_t cls) { return cls <= kSubMax; }

// A free block of class `idx` (no pending GPU use). Sets *buf / *off. False only if Metal refuses a new slab.
bool acquireBlock(int idx, uint64_t *block, id<MTLBuffer> __strong *buf, size_t *off) {
    SubClass &c = S.sub[idx];
    if (c.free.empty() && !S.retiredBlocks.empty()) collectRetiredBlocks(cmd::completedSerial());
    uint64_t b;
    if (!c.free.empty()) {
        b = c.free.back();
        c.free.pop_back();
        S.counters.blockReuses++;
    } else {
        const size_t bytes = subClassBytes(idx);
        if (c.slab == ~0u || c.carve + bytes > kSlabSize) {
            id<MTLBuffer> slab;
            VSM_POOL {
                slab = [dev.device newBufferWithLength:kSlabSize options:kStorageOptions];
            }
            if (!slab) {
                VSM_ERR("M1: newBufferWithLength:%zu (slab) failed", kSlabSize);
                return false;
            }
            slab.label = @"vsm small buffers";
            S.slabs.push_back(slab);
            c.slab = (uint32_t)(S.slabs.size() - 1);
            c.carve = 0;
            S.counters.slabs++;
        }
        b = (uint64_t)c.slab << 32 | (uint64_t)c.carve;
        c.carve += bytes;
        S.counters.blocksCarved++;
    }
    *block = b;
    *buf = S.slabs[(size_t)(b >> 32)];
    *off = (size_t)(b & 0xFFFFFFFFu);
    return true;
}

void releaseBlock(uint64_t block, int idx, uint64_t lastUse) {
    if (lastUse > cmd::completedSerial()) S.retiredBlocks.push_back({block, lastUse, (uint8_t)idx});
    else S.sub[idx].free.push_back(block);
}

// Gives storage back. If the GPU may still read it (lastUse not completed), it waits in the retired list.
void release(id<MTLBuffer> buf, uint64_t lastUse) {
    if (!buf) return;
    if (lastUse > cmd::completedSerial()) {
        S.retired.push_back({buf, lastUse});
    } else {
        size_t len = buf.length;
        S.pool[len].push_back({buf, S.frame});
        S.poolBuffers++;
        S.poolBytes += len;
    }
}

void trimPool() {
    // Age-based release beyond kPoolKeepBytes, then size cap.
    if (S.poolBytes <= kPoolKeepBytes) return;
    for (auto &[cls, v] : S.pool) {
        // Entries are pushed in time order, so the oldest are at the front.
        size_t drop = 0;
        while (drop < v.size() && S.frame - v[drop].frame > kPoolIdleFrames && S.poolBytes > kPoolKeepBytes) {
            S.poolBytes -= cls;
            S.poolBuffers--;
            drop++;
        }
        if (drop) v.erase(v.begin(), v.begin() + (ptrdiff_t)drop);
    }
    while (S.poolBytes > kPoolMaxBytes) {
        // Release the oldest entry of the largest class first.
        size_t bestCls = 0;
        for (auto &[cls, v] : S.pool)
            if (!v.empty() && cls > bestCls) bestCls = cls;
        if (!bestCls) break;
        auto &v = S.pool[bestCls];
        v.erase(v.begin());
        S.poolBytes -= bestCls;
        S.poolBuffers--;
    }
}

// ---- per-buffer private data: index shadows ---------------------------------------------------------------------

// Dirty source byte ranges of a shadow since its last build: up to kMaxRanges disjoint ranges, merged at the smallest
// gap when there are more, so scattered small writes into a multi-megabyte index buffer rebuild only what changed.
constexpr int kMaxRanges = 8;
struct Range { size_t lo, hi; };

struct Shadow {
    GLenum type = 0;           // source index type
    uint8_t n = 1;             // primitive size: 3 triangles, 2 lines, 1 = widen only
    uint8_t phase = 0;         // (first index of the draw) mod n
    bool dirtySync = false;    // some dirty range came from a synchronised write (pending draws may read the old
                               //   indices there). Writes through UNSYNCHRONIZED or persistent maps carry the
                               //   application's promise that pending GPU work does not read them.
    int nr = 0;
    Range r[kMaxRanges];
    id<MTLBuffer> mtl = nil;
    size_t srcSize = 0;        // b->size the shadow was built for
    uint64_t lastUse = 0;      // serial of the last command buffer that may read mtl
};
// Rename history of a large buffer (own MTLBuffer) written with glBufferSubData or a map while the GPU reads it.
// A rename normally copies everything outside the written range into fresh storage: the game sub-datas a few KB at the
// start of three particle buffers of 0.3-1.3 MB every frame, which copied 2.5 MB a frame. Instead the buffer keeps
// the storage it was renamed away from ("spares", tagged with the contentVersion they hold), and a log of the byte
// ranges written since. Once a spare's last GPU use has completed it becomes current again after copying only the
// ranges written since its version. Same contents as a full copy, by construction.
constexpr int kMaxSpares = 3;
constexpr int kLogSize = 16;
struct Spare { id<MTLBuffer> buf; uint64_t lastUse, version, frame; };
struct WriteRec { uint64_t version; size_t lo, hi; };
struct History {
    std::vector<Spare> spares;
    WriteRec log[kLogSize];
    int logN = 0, logHead = 0;   // ring: the oldest entry is log[logHead]
    uint64_t floor = 0;          // every write with a version above this is in the log
    int reg = -1;                // index in S.histories
};
std::vector<History *> &histories() { static std::vector<History *> *h = new std::vector<History *>; return *h; }
void dropHistory(History *h) {
    if (!h) return;
    for (Spare &sp : h->spares) release(sp.buf, sp.lastUse);
    auto &v = histories();
    if (h->reg >= 0 && h->reg < (int)v.size() && v[(size_t)h->reg] == h) {
        v[(size_t)h->reg] = v.back();
        v[(size_t)h->reg]->reg = h->reg;
        v.pop_back();
    }
    delete h;
}

struct BufPriv {
    std::vector<Shadow> shadows;
    uint64_t block = kNoBlock;   // the buffer's storage is this slab block (b->mtl is the slab), of class `cls`
    uint8_t cls = 0;
    bool noSpares = false;       // persistently mapped once: writes need not go through a call, so no history
    uint32_t gen = 0;
    History *hist = nullptr;
};
void freePriv(void *p) {
    // Called when the Buffer dies (possibly at static destruction, when M1's state still exists: it is never
    // destroyed). ARC releases the shadows; Metal keeps them alive for any command buffer that still references them.
    // A slab block goes back once the open command buffer has completed: every GPU use of the buffer was encoded at
    // that serial or earlier (the Buffer, and its lastUseSerial, are already gone).
    BufPriv *bp = (BufPriv *)p;
    if (bp->block != kNoBlock && bp->gen == S.gen) S.retiredBlocks.push_back({bp->block, cmd::serial(), bp->cls});
    if (bp->hist) {
        // Its spares may still be read by pending command buffers, which retain them: just drop them.
        bp->hist->spares.clear();
        // Always unregister (dropHistory checks that the registry slot really holds this History, so a History left
        // over from before a context reset is just deleted). Keying this on bp->gen was the "Leave world" crash of
        // 2026-12-21: gen is only set for slab blocks, so every large buffer's History was deleted while still listed
        // in histories(), and the next onFrameEnded read freed memory.
        dropHistory(bp->hist);
    }
    delete bp;
}
inline BufPriv *privOf(const Buffer *b) { return (BufPriv *)b->priv; }
BufPriv *ensurePriv(Buffer *b) {
    if (!b->priv) {
        b->priv = new BufPriv;
        privOf(b)->gen = S.gen;
        b->privFree = freePriv;
    }
    return privOf(b);
}

inline uint8_t *bytesOf(const Buffer *b) { return (uint8_t *)cpuOf(b->mtl) + b->mtlOffset; }

// Bytes actually allocated for the buffer's current storage (0: none).
size_t currentClass(const Buffer *b) {
    if (!b->mtl) return 0;
    const BufPriv *p = privOf(b);
    if (p && p->block != kNoBlock) return subClassBytes(p->cls);
    return b->mtl.length;
}

// Fresh storage of at least n bytes that no pending GPU work uses: a slab block for small sizes.
struct Fresh { id<MTLBuffer> buf; size_t off = 0; uint64_t block = kNoBlock; int cls = 0; };
bool acquireFresh(size_t n, Fresh *f) {
    const size_t cls = sizeClassOf(n);
    if (isSubClass(cls)) {
        f->cls = subClassIndex(cls);
        return acquireBlock(f->cls, &f->block, &f->buf, &f->off);
    }
    f->buf = acquire(n);
    return f->buf != nil;
}

// Gives the buffer's current storage back (it is reused once b->lastUseSerial has completed) and detaches it.
void releaseStorage(Buffer *b) {
    BufPriv *p = privOf(b);
    if (p && p->block != kNoBlock) {
        releaseBlock(p->block, p->cls, b->lastUseSerial);
        p->block = kNoBlock;
    } else {
        release(b->mtl, b->lastUseSerial);
    }
    b->mtl = nil;
    b->mtlOffset = 0;
}

void install(Buffer *b, Fresh &f) {
    b->mtl = f.buf;
    b->mtlOffset = f.off;
    if (f.block != kNoBlock) {
        BufPriv *p = ensurePriv(b);
        p->block = f.block;
        p->cls = (uint8_t)f.cls;
        p->gen = S.gen;
    }
}

void addRange(Shadow &s, size_t lo, size_t hi) {
    if (lo >= hi) return;
    // Merge with every range it overlaps or touches.
    for (int i = 0; i < s.nr;) {
        if (lo <= s.r[i].hi && s.r[i].lo <= hi) {
            lo = std::min(lo, s.r[i].lo);
            hi = std::max(hi, s.r[i].hi);
            s.r[i] = s.r[--s.nr];
            i = 0;
        } else {
            i++;
        }
    }
    if (s.nr == kMaxRanges) {
        // Full: merge the new range into the nearest one.
        int best = 0;
        size_t bestGap = SIZE_MAX;
        for (int i = 0; i < s.nr; i++) {
            size_t gap = s.r[i].hi < lo ? lo - s.r[i].hi : s.r[i].lo - hi;
            if (gap < bestGap) { bestGap = gap; best = i; }
        }
        lo = std::min(lo, s.r[best].lo);
        hi = std::max(hi, s.r[best].hi);
        s.r[best] = s.r[--s.nr];
        return addRange(s, lo, hi); // may now touch others
    }
    s.r[s.nr++] = Range{lo, hi};
}

inline void markDirty(Buffer *b, size_t lo, size_t hi, bool sync) {
    BufPriv *p = privOf(b);
    if (!p) return;
    for (Shadow &s : p->shadows) {
        addRange(s, lo, hi);
        s.dirtySync |= sync;
    }
}
void logWrite(History *h, uint64_t version, size_t lo, size_t hi) {
    if (h->logN == kLogSize) {
        h->floor = h->log[h->logHead].version; // that write is no longer in the log
        h->logHead = (h->logHead + 1) % kLogSize;
        h->logN--;
    }
    h->log[(h->logHead + h->logN) % kLogSize] = WriteRec{version, lo, hi};
    h->logN++;
}
inline void contentChanged(Buffer *b, size_t lo, size_t hi, bool sync = true) {
    b->contentVersion++;
    if (b->priv) {
        markDirty(b, lo, hi, sync);
        if (History *h = privOf(b)->hist) logWrite(h, b->contentVersion, lo, hi);
    }
}

inline bool persistentWriteMapped(const Buffer *b) {
    return b->mapped && (b->mapAccess & GL_MAP_PERSISTENT_BIT) && (b->mapAccess & GL_MAP_WRITE_BIT);
}
inline bool gpuMayRead(const Buffer *b) { return b->lastUseSerial > cmd::completedSerial(); }

// Rotated copy of source elements [start, end) of a buffer of `count` elements. Primitives start at `phase` mod N.
// NEON: 4 (32-bit) or 8 (16-bit) whole primitives per step, de-interleaved by vld3/vld2 and stored rotated. 3-7x
// faster than the scalar loop (M6 report section 3), about the cost of a memcpy.
template <class T, int N> inline size_t rotateNeon(const T *src, T *dst, size_t i, size_t end) {
    if constexpr (sizeof(T) == 4 && N == 3) {
        for (; i + 12 <= end; i += 12) {
            uint32x4x3_t v = vld3q_u32((const uint32_t *)src + i);
            uint32x4x3_t r = {{v.val[2], v.val[0], v.val[1]}};
            vst3q_u32((uint32_t *)dst + i, r);
        }
    } else if constexpr (sizeof(T) == 2 && N == 3) {
        for (; i + 24 <= end; i += 24) {
            uint16x8x3_t v = vld3q_u16((const uint16_t *)src + i);
            uint16x8x3_t r = {{v.val[2], v.val[0], v.val[1]}};
            vst3q_u16((uint16_t *)dst + i, r);
        }
    } else if constexpr (sizeof(T) == 4 && N == 2) {
        for (; i + 8 <= end; i += 8) {
            uint32x4x2_t v = vld2q_u32((const uint32_t *)src + i);
            uint32x4x2_t r = {{v.val[1], v.val[0]}};
            vst2q_u32((uint32_t *)dst + i, r);
        }
    } else if constexpr (sizeof(T) == 2 && N == 2) {
        for (; i + 16 <= end; i += 16) {
            uint16x8x2_t v = vld2q_u16((const uint16_t *)src + i);
            uint16x8x2_t r = {{v.val[1], v.val[0]}};
            vst2q_u16((uint16_t *)dst + i, r);
        }
    }
    return i;
}

template <class Src, class Dst, int N>
void rotateRange(const Src *src, Dst *dst, size_t start, size_t end, size_t phase) {
    size_t i = start;
    if (N > 1) {
        for (; i < end && i < phase; i++) dst[i] = (Dst)src[i];
        // align to a group boundary (start is already aligned by the caller unless start < phase)
        if constexpr (sizeof(Src) == sizeof(Dst)) i = rotateNeon<Src, N>(src, dst, i, end);
        for (; i + N <= end; i += N) {
            if (N == 3) {
                dst[i] = (Dst)src[i + 2];
                dst[i + 1] = (Dst)src[i];
                dst[i + 2] = (Dst)src[i + 1];
            } else {
                dst[i] = (Dst)src[i + 1];
                dst[i + 1] = (Dst)src[i];
            }
        }
    }
    for (; i < end; i++) dst[i] = (Dst)src[i]; // widen-only, or an incomplete trailing primitive
}

template <class Src, class Dst>
void rotateDispatch(int n, const void *src, void *dst, size_t start, size_t end, size_t phase) {
    if (n == 3) rotateRange<Src, Dst, 3>((const Src *)src, (Dst *)dst, start, end, phase);
    else if (n == 2) rotateRange<Src, Dst, 2>((const Src *)src, (Dst *)dst, start, end, phase);
    else rotateRange<Src, Dst, 1>((const Src *)src, (Dst *)dst, start, end, phase);
}

void buildShadowRange(Buffer *b, Shadow &s, size_t loByte, size_t hiByte) {
    size_t es = typeBytes(s.type);
    size_t count = b->size / es;
    size_t e0 = loByte / es, e1 = std::min(count, (hiByte + es - 1) / es);
    if (e0 >= e1) return;
    size_t n = s.n, phase = s.phase;
    size_t start = e0, end = e1;
    if (n > 1) {
        if (start >= phase) start = phase + (start - phase) / n * n;
        else start = 0;
        if (end > phase) end = std::min(count, phase + (end - phase + n - 1) / n * n);
    }
    const void *src = bytesOf(b);
    void *dst = cpuOf(s.mtl);
    switch (s.type) {
    case GL_UNSIGNED_INT: rotateDispatch<uint32_t, uint32_t>((int)n, src, dst, start, end, phase); break;
    case GL_UNSIGNED_SHORT: rotateDispatch<uint16_t, uint16_t>((int)n, src, dst, start, end, phase); break;
    case GL_UNSIGNED_BYTE: rotateDispatch<uint8_t, uint16_t>((int)n, src, dst, start, end, phase); break;
    }
    S.counters.shadowIndicesWritten += end - start;
}

// Brings the shadow up to date with b's contents. Returns its storage (nil if the buffer holds no whole index).
id<MTLBuffer> updateShadow(Buffer *b, Shadow &s) {
    size_t es = typeBytes(s.type);
    size_t dstEs = s.type == GL_UNSIGNED_BYTE ? 2 : es;
    size_t count = b->size / es;
    if (count == 0) return nil;
    if (persistentWriteMapped(b)) {
        // Coherent persistent maps can change at any time without a call: the mapped range is always dirty. The
        // application synchronises those writes itself, so they do not force a rename.
        addRange(s, (size_t)b->mapOffset, (size_t)b->mapOffset + (size_t)b->mapLength);
    }
    if (!s.mtl || s.srcSize != b->size) {
        id<MTLBuffer> old = s.mtl;
        uint64_t oldUse = s.lastUse;
        s.mtl = acquire(count * dstEs);
        release(old, oldUse);
        if (!s.mtl) return nil;
        s.srcSize = b->size;
        s.lastUse = 0;
        buildShadowRange(b, s, 0, b->size);
        S.counters.shadowFullBuilds++;
    } else if (s.nr) {
        if (s.dirtySync && s.lastUse > cmd::completedSerial()) {
            // Pending draws read the shadow and a synchronised write changed it: rename the shadow too (the source
            // was renamed for the same reason). Copy the unchanged part, rebuild the dirty part.
            id<MTLBuffer> fresh = acquire(count * dstEs);
            if (!fresh) return nil;
            memcpy(cpuOf(fresh), cpuOf(s.mtl), count * dstEs);
            release(s.mtl, s.lastUse);
            s.mtl = fresh;
            s.lastUse = 0;
            S.counters.shadowRenames++;
        }
        for (int i = 0; i < s.nr; i++) buildShadowRange(b, s, s.r[i].lo, s.r[i].hi);
        S.counters.shadowPartialBuilds++;
    }
    s.nr = 0;
    s.dirtySync = false;
    return s.mtl;
}

// ---- renaming ---------------------------------------------------------------------------------------------------

// Gives b fresh storage of b->size bytes. keepLo/keepHi: copy all old bytes except [skipLo, skipHi). Returns false if
// Metal refused (b keeps its old storage).
// The spare path of rename(): see History. False if no spare can be used (then rename copies everything).
bool renameFromSpare(Buffer *b) {
    BufPriv *p = ensurePriv(b);
    if (p->noSpares) return false;
    if (!p->hist) {
        p->hist = new History;
        p->hist->floor = b->contentVersion; // writes before now are not logged
        p->hist->reg = (int)histories().size();
        histories().push_back(p->hist);
    }
    History *h = p->hist;
    const uint64_t done = cmd::completedSerial();
    int pick = -1;
    for (int i = 0; i < (int)h->spares.size(); i++) {
        const Spare &sp = h->spares[(size_t)i];
        if (sp.lastUse <= done && sp.buf.length == b->mtl.length && sp.version >= h->floor && (pick < 0 || sp.version > h->spares[(size_t)pick].version)) pick = i;
    }
    // The current storage becomes a spare whatever happens (at most kMaxSpares; the oldest goes to the pool).
    Spare cur{b->mtl, b->lastUseSerial, b->contentVersion, S.frame};
    if (pick < 0) {
        if ((int)h->spares.size() >= kMaxSpares) {
            size_t oldest = 0;
            for (size_t i = 1; i < h->spares.size(); i++) if (h->spares[i].version < h->spares[oldest].version) oldest = i;
            release(h->spares[oldest].buf, h->spares[oldest].lastUse);
            h->spares.erase(h->spares.begin() + (ptrdiff_t)oldest);
        }
        id<MTLBuffer> fresh = acquire(b->size);
        if (!fresh) return false;
        memcpy(cpuOf(fresh), cpuOf(b->mtl), b->size);
        S.counters.spareMisses++;
        S.counters.spareBytesCopied += b->size;
        h->spares.push_back(cur);
        b->mtl = fresh;
        return true;
    }
    Spare sp = h->spares[(size_t)pick];
    // Bring the spare up to date: every write logged after its version, from the current storage.
    const uint8_t *src = (const uint8_t *)cpuOf(b->mtl);
    uint8_t *dst = (uint8_t *)cpuOf(sp.buf);
    for (int k = 0; k < h->logN; k++) {
        const WriteRec &w = h->log[(h->logHead + k) % kLogSize];
        if (w.version <= sp.version) continue;
        const size_t hi = std::min(w.hi, b->size);
        if (w.lo < hi) {
            memcpy(dst + w.lo, src + w.lo, hi - w.lo);
            S.counters.spareBytesCopied += hi - w.lo;
        }
    }
    h->spares[(size_t)pick] = cur;
    b->mtl = sp.buf;
    S.counters.spareReuses++;
    return true;
}

bool rename(Buffer *b, size_t skipLo, size_t skipHi, bool keepAny) {
    if (keepAny && b->mtl && b->size > kSubMax && b->mtlOffset == 0 && !(privOf(b) && privOf(b)->block != kNoBlock)) {
        if (renameFromSpare(b)) {
            b->lastUseSerial = 0;
            b->contentVersion++;
            stats.bufferRenames++;
            return true;
        }
    }
    Fresh fresh;
    if (!acquireFresh(b->size, &fresh)) return false;
    if (keepAny && b->mtl) {
        const uint8_t *o = bytesOf(b);
        uint8_t *nw = (uint8_t *)cpuOf(fresh.buf) + fresh.off;
        if (skipLo > 0) memcpy(nw, o, skipLo);
        if (skipHi < b->size) memcpy(nw + skipHi, o + skipHi, b->size - skipHi);
    }
    releaseStorage(b);
    install(b, fresh);
    b->lastUseSerial = 0;
    b->contentVersion++;
    stats.bufferRenames++;
    return true;
}

// Makes [lo, hi) of b's storage safe to write from the CPU; bytes outside it keep their values.
bool prepareWrite(Buffer *b, size_t lo, size_t hi) {
    if (!gpuMayRead(b)) return true;
    if (b->mapped && (b->mapAccess & GL_MAP_PERSISTENT_BIT)) {
        // The persistent pointer must stay valid, so no rename: let the GPU catch up instead. Unreachable for the game
        // on macOS (no GL_ARB_buffer_storage); a mod using persistent maps plus glBufferSubData would hit it.
        VSM_LOG_ONCE(LOG_WARN, "M1: glBufferSubData on a persistently mapped buffer the GPU is reading: waiting for the GPU");
        m3::endPass(m3::EndReason::Upload);
        cmd::commit(cmd::Wait::UntilCompleted);
        S.counters.syncWaits++;
        return true;
    }
    return rename(b, lo, hi, true);
}

// Allocates (or reuses) storage for a whole new data store of `size` bytes whose old contents do not matter.
bool newDataStore(Buffer *b, size_t size) {
    if (BufPriv *p = privOf(b); p && p->hist) {
        dropHistory(p->hist); // a new data store: the old contents (and their versions) do not matter
        p->hist = nullptr;
    }
    if (size == 0) {
        releaseStorage(b);
        b->lastUseSerial = 0;
        b->size = 0;
        return true;
    }
    if (size > dev.maxBufferLength) {
        VSM_GL_ERROR(GL_OUT_OF_MEMORY, "glBufferData: larger than the Metal device's maxBufferLength");
        return false;
    }
    bool fits = b->mtl && currentClass(b) == sizeClassOf(size);
    if (fits && !gpuMayRead(b)) {
        b->size = size; // reuse in place
        return true;
    }
    Fresh fresh;
    if (!acquireFresh(size, &fresh)) {
        VSM_GL_ERROR(GL_OUT_OF_MEMORY, "glBufferData: Metal could not allocate the buffer");
        return false;
    }
    if (b->mtl && gpuMayRead(b)) stats.bufferRenames++;
    releaseStorage(b);
    install(b, fresh);
    b->lastUseSerial = 0;
    b->size = size;
    return true;
}

void implicitUnmap(Buffer *b) {
    b->mapped = false;
    b->mapOffset = 0;
    b->mapLength = 0;
    b->mapAccess = 0;
}

// Buffer for a target with GL's errors for "unknown target" and "nothing bound".
Buffer *targetBuffer(GLenum target, const char *what) {
    if (target != GL_ELEMENT_ARRAY_BUFFER && !bufferBindingSlot(target)) {
        VSM_GL_ERROR(GL_INVALID_ENUM, what);
        return nullptr;
    }
    Buffer *b = boundBuffer(target, false);
    if (!b) VSM_GL_ERROR(GL_INVALID_OPERATION, what);
    return b;
}

bool validUsage(GLenum u) {
    switch (u) {
    case GL_STREAM_DRAW: case GL_STREAM_READ: case GL_STREAM_COPY:
    case GL_STATIC_DRAW: case GL_STATIC_READ: case GL_STATIC_COPY:
    case GL_DYNAMIC_DRAW: case GL_DYNAMIC_READ: case GL_DYNAMIC_COPY: return true;
    default: return false;
    }
}

} // namespace

// =================================================================================================================
// Interface (core/vsm/modules.h)
// =================================================================================================================

id<MTLBuffer> bufferForDraw(Buffer *b) {
    if (!b || !b->mtl) return nil;
    if (__builtin_expect(persistentWriteMapped(b), 0)) b->contentVersion++;
    b->lastUseSerial = cmd::serial();
    return b->mtl;
}

id<MTLBuffer> indexBufferForDraw(Buffer *b, GLenum type, GLenum mode, IndexOrder order, size_t firstIndexOffset, bool *widened,
                                 size_t *baseOffset) {
    bool widen = type == GL_UNSIGNED_BYTE;
    if (widened) *widened = widen;
    if (baseOffset) *baseOffset = 0;
    if (!b || !b->mtl) return nil;
    size_t es = typeBytes(type);
    if (!es) {
        VSM_LOG_ONCE(LOG_ERROR, "M1: indexBufferForDraw: index type 0x%x is not an index type", type);
        return nil;
    }
    int n = 1;
    if (order == IndexOrder::LastVertexFirst) {
        switch (mode) {
        case GL_TRIANGLES: n = 3; break;
        case GL_LINES: n = 2; break;
        case GL_POINTS: n = 1; break;
        default:
            // CONVENTIONS.md section 5: M6 turns strips, fans and loops of such programs into generated lists.
            VSM_LOG_ONCE(LOG_ERROR, "M1: indexBufferForDraw: LastVertexFirst for primitive mode 0x%x (M6 must convert it to a list first); drawing unrotated", mode);
            n = 1;
        }
    }
    if (n == 1 && !widen) {
        if (baseOffset) *baseOffset = b->mtlOffset;
        return bufferForDraw(b);
    }
    if (__builtin_expect(persistentWriteMapped(b), 0)) b->contentVersion++;
    uint8_t phase = (uint8_t)((firstIndexOffset / es) % (size_t)n);
    BufPriv *p = ensurePriv(b);
    Shadow *s = nullptr;
    for (Shadow &x : p->shadows)
        if (x.type == type && x.n == n && x.phase == phase) { s = &x; break; }
    if (!s) {
        p->shadows.emplace_back();
        s = &p->shadows.back();
        s->type = type;
        s->n = (uint8_t)n;
        s->phase = phase;
    }
    id<MTLBuffer> out = updateShadow(b, *s);
    if (out) s->lastUse = cmd::serial();
    return out;
}

Scratch scratch(size_t length, size_t alignment) {
    if (alignment == 0) alignment = 1;
    size_t off = (S.curOff + alignment - 1) & ~(alignment - 1);
    if (__builtin_expect(S.cur.buf != nil && off + length <= kScratchChunkSize, 1)) {
        S.curOff = off + length;
        return Scratch{S.cur.buf, off, S.cur.cpu + off};
    }
    // Slow path.
    if (length == 0) length = 1;
    if (length > kScratchChunkSize / 4) {
        // Large request (texture upload staging): dedicated storage, retired at once to the current serial.
        S.counters.scratchLarge++;
        id<MTLBuffer> buf = acquire(length);
        if (!buf) return Scratch{nil, 0, nullptr};
        S.retired.push_back({buf, cmd::serial()});
        return Scratch{buf, 0, cpuOf(buf)};
    }
    uint64_t serialNow = cmd::serial();
    if (S.cur.buf) {
        S.cur.serial = serialNow;
        S.inFlight.push_back(S.cur);
        S.cur = Chunk{nil, nullptr, 0, 0};
    }
    uint64_t done = cmd::completedSerial();
    size_t ready = 0;
    while (ready < S.inFlight.size() && S.inFlight[ready].serial <= done) ready++;
    if (ready) {
        for (size_t i = 0; i < ready; i++) {
            S.inFlight[i].frame = S.frame;
            S.freeChunks.push_back(S.inFlight[i]);
        }
        S.inFlight.erase(S.inFlight.begin(), S.inFlight.begin() + (ptrdiff_t)ready);
    }
    if (!S.freeChunks.empty()) {
        S.cur = S.freeChunks.back();
        S.freeChunks.pop_back();
    } else {
        id<MTLBuffer> buf;
        VSM_POOL {
            buf = [dev.device newBufferWithLength:kScratchChunkSize options:kStorageOptions];
        }
        if (!buf) {
            VSM_ERR("M1: could not allocate a scratch chunk");
            return Scratch{nil, 0, nullptr};
        }
        buf.label = @"vsm scratch";
        S.cur = Chunk{buf, (uint8_t *)cpuOf(buf), 0, S.frame};
    }
    S.curOff = length;
    return Scratch{S.cur.buf, 0, S.cur.cpu};
}

void *cpuContents(Buffer *b, bool forWrite) {
    if (!b || !b->mtl) return nullptr;
    if (forWrite) {
        if (!prepareWrite(b, 0, 0)) return nullptr; // skip range empty: everything is kept
        contentChanged(b, 0, b->size);
    }
    return bytesOf(b);
}

void onBufferDeleted(Buffer *) {
    // The object may live on in a VAO; its storage and shadows go when the object dies (freePriv / ARC).
}

void onContextReset() {
    S.pool.clear();
    S.poolBuffers = S.poolBytes = 0;
    S.retired.clear();
    S.slabs.clear();
    for (SubClass &c : S.sub) c = SubClass{};
    S.retiredBlocks.clear();
    histories().clear(); // the History objects belong to their buffers, which delete them (older generation)
    S.gen++;
    S.cur = Chunk{nil, nullptr, 0, 0};
    S.curOff = 0;
    S.inFlight.clear();
    S.freeChunks.clear();
}

void onFrameEnded(Window *) {
    S.frame++;
    collectRetired();
    // Spares of buffers that stopped being rewritten go back to the pool after a while.
    for (History *h : histories())
        for (size_t i = 0; i < h->spares.size();) {
            if (S.frame - h->spares[i].frame > kPoolIdleFrames) {
                release(h->spares[i].buf, h->spares[i].lastUse);
                h->spares.erase(h->spares.begin() + (ptrdiff_t)i);
            } else {
                i++;
            }
        }
    trimPool();
    uint64_t done = cmd::completedSerial();
    size_t ready = 0;
    while (ready < S.inFlight.size() && S.inFlight[ready].serial <= done) ready++;
    for (size_t i = 0; i < ready; i++) {
        S.inFlight[i].frame = S.frame;
        S.freeChunks.push_back(S.inFlight[i]);
    }
    if (ready) S.inFlight.erase(S.inFlight.begin(), S.inFlight.begin() + (ptrdiff_t)ready);
    // Keep scratch chunks a recent frame needed; release the rest after a while.
    for (size_t i = 0; i < S.freeChunks.size();) {
        if (S.frame - S.freeChunks[i].frame > kPoolIdleFrames && S.freeChunks.size() > 1) {
            S.freeChunks[i] = S.freeChunks.back();
            S.freeChunks.pop_back();
        } else {
            i++;
        }
    }
}

namespace detail {
PoolStats poolStats() {
    PoolStats p = S.counters;
    p.freeBuffers = S.poolBuffers;
    p.freeBytes = S.poolBytes;
    p.retiredBuffers = S.retired.size();
    p.scratchChunksInFlight = S.inFlight.size() + (S.cur.buf ? 1 : 0);
    p.scratchChunksFree = S.freeChunks.size();
    p.scratchChunkBytes = kScratchChunkSize;
    p.slabCount = S.slabs.size();
    p.freeBlocks = 0;
    for (const SubClass &c : S.sub) p.freeBlocks += c.free.size();
    p.retiredBlocks = S.retiredBlocks.size();
    p.spareBuffers = 0;
    for (History *h : histories()) p.spareBuffers += h->spares.size();
    return p;
}
void resetCounters() { S.counters = PoolStats{}; }
size_t sizeClass(size_t n) { return sizeClassOf(n); }
void collect() { collectRetired(); }
size_t historyCount() { return histories().size(); }
int shadowCount(Buffer *b) { return b && b->priv ? (int)privOf(b)->shadows.size() : 0; }
} // namespace detail

} // namespace m1

// =================================================================================================================
// GL entry points
// =================================================================================================================
namespace gl {
using namespace m1;

void BufferData(GLenum target, GLsizeiptr size, const GLvoid *data, GLenum usage) {
    Buffer *b = targetBuffer(target, "glBufferData: no buffer bound to the target (or unknown target)");
    if (!b) return;
    if (size < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glBufferData: negative size");
    if (!validUsage(usage)) return VSM_GL_ERROR(GL_INVALID_ENUM, "glBufferData: invalid usage");
    if (b->immutable) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBufferData: buffer has immutable storage");
    if (b->mapped) implicitUnmap(b); // a new data store unmaps the old one
    if (!newDataStore(b, (size_t)size)) return;
    b->usage = usage;
    b->storageFlags = kMutableStorageFlags;
    if (data && size) {
        memcpy(bytesOf(b), data, (size_t)size);
        stats.bufferBytesUploaded += (uint64_t)size;
    }
    contentChanged(b, 0, (size_t)size);
}

void BufferStorage(GLenum target, GLsizeiptr size, const GLvoid *data, GLbitfield flags) {
    Buffer *b = targetBuffer(target, "glBufferStorage: no buffer bound to the target (or unknown target)");
    if (!b) return;
    if (size <= 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glBufferStorage: size must be positive");
    if (flags & ~kAllStorageBits) return VSM_GL_ERROR(GL_INVALID_VALUE, "glBufferStorage: unknown flag bits");
    if ((flags & GL_MAP_PERSISTENT_BIT) && !(flags & (GL_MAP_READ_BIT | GL_MAP_WRITE_BIT)))
        return VSM_GL_ERROR(GL_INVALID_VALUE, "glBufferStorage: MAP_PERSISTENT without MAP_READ or MAP_WRITE");
    if ((flags & GL_MAP_COHERENT_BIT) && !(flags & GL_MAP_PERSISTENT_BIT))
        return VSM_GL_ERROR(GL_INVALID_VALUE, "glBufferStorage: MAP_COHERENT without MAP_PERSISTENT");
    if (b->immutable) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBufferStorage: buffer already has immutable storage");
    if (b->mapped) implicitUnmap(b);
    if (!newDataStore(b, (size_t)size)) return;
    b->immutable = true;
    b->storageFlags = flags;
    b->usage = GL_DYNAMIC_DRAW; // GL: BUFFER_USAGE of immutable storage is DYNAMIC_DRAW
    if (data) {
        memcpy(bytesOf(b), data, (size_t)size);
        stats.bufferBytesUploaded += (uint64_t)size;
    }
    contentChanged(b, 0, (size_t)size);
}

void BufferSubData(GLenum target, GLintptr offset, GLsizeiptr size, const GLvoid *data) {
    Buffer *b = targetBuffer(target, "glBufferSubData: no buffer bound to the target (or unknown target)");
    if (!b) return;
    if (offset < 0 || size < 0 || (size_t)offset + (size_t)size > b->size)
        return VSM_GL_ERROR(GL_INVALID_VALUE, "glBufferSubData: range outside the buffer");
    if (b->mapped && !(b->mapAccess & GL_MAP_PERSISTENT_BIT))
        return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBufferSubData: buffer is mapped");
    if (b->immutable && !(b->storageFlags & GL_DYNAMIC_STORAGE_BIT))
        return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBufferSubData: immutable storage without DYNAMIC_STORAGE_BIT");
    if (size == 0 || !data) return;
    size_t lo = (size_t)offset, hi = lo + (size_t)size;
    if (!prepareWrite(b, lo, hi)) return VSM_GL_ERROR(GL_OUT_OF_MEMORY, "glBufferSubData: could not allocate new storage");
    memcpy(bytesOf(b) + lo, data, (size_t)size);
    stats.bufferBytesUploaded += (uint64_t)size;
    contentChanged(b, lo, hi);
}

void GetBufferSubData(GLenum target, GLintptr offset, GLsizeiptr size, GLvoid *data) {
    Buffer *b = targetBuffer(target, "glGetBufferSubData: no buffer bound to the target (or unknown target)");
    if (!b) return;
    if (offset < 0 || size < 0 || (size_t)offset + (size_t)size > b->size)
        return VSM_GL_ERROR(GL_INVALID_VALUE, "glGetBufferSubData: range outside the buffer");
    if (b->mapped && !(b->mapAccess & GL_MAP_PERSISTENT_BIT))
        return VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetBufferSubData: buffer is mapped");
    if (size == 0 || !data) return;
    // The GPU never writes M1 storage, so the CPU copy is current: no wait.
    memcpy(data, bytesOf(b) + offset, (size_t)size);
}

GLvoid *MapBufferRange(GLenum target, GLintptr offset, GLsizeiptr length, GLbitfield access) {
    Buffer *b = targetBuffer(target, "glMapBufferRange: no buffer bound to the target (or unknown target)");
    if (!b) return nullptr;
    if (offset < 0 || length < 0 || (size_t)offset + (size_t)length > b->size || (access & ~kAllMapBits)) {
        VSM_GL_ERROR(GL_INVALID_VALUE, "glMapBufferRange: range outside the buffer or unknown access bits");
        return nullptr;
    }
    const char *bad = nullptr;
    if (length == 0) bad = "glMapBufferRange: zero length";
    else if (b->mapped) bad = "glMapBufferRange: buffer is already mapped";
    else if (!(access & (GL_MAP_READ_BIT | GL_MAP_WRITE_BIT))) bad = "glMapBufferRange: neither MAP_READ nor MAP_WRITE";
    else if ((access & GL_MAP_READ_BIT) && (access & (GL_MAP_INVALIDATE_RANGE_BIT | GL_MAP_INVALIDATE_BUFFER_BIT | GL_MAP_UNSYNCHRONIZED_BIT)))
        bad = "glMapBufferRange: MAP_READ with an INVALIDATE or UNSYNCHRONIZED bit";
    else if ((access & GL_MAP_FLUSH_EXPLICIT_BIT) && !(access & GL_MAP_WRITE_BIT)) bad = "glMapBufferRange: FLUSH_EXPLICIT without MAP_WRITE";
    else {
        GLbitfield need = access & (GL_MAP_READ_BIT | GL_MAP_WRITE_BIT | GL_MAP_PERSISTENT_BIT | GL_MAP_COHERENT_BIT);
        if (need & ~b->storageFlags) bad = "glMapBufferRange: access bit not in the buffer's storage flags";
    }
    if (bad) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, bad);
        return nullptr;
    }
    size_t lo = (size_t)offset, hi = lo + (size_t)length;
    if (access & GL_MAP_PERSISTENT_BIT) {
        // Writes through a persistent pointer need no call, so they cannot be logged: no rename history.
        BufPriv *p = ensurePriv(b);
        p->noSpares = true;
        if (p->hist) {
            dropHistory(p->hist);
            p->hist = nullptr;
        }
    }
    if ((access & GL_MAP_WRITE_BIT) && !(access & GL_MAP_UNSYNCHRONIZED_BIT) && gpuMayRead(b)) {
        // Pending GPU reads: rename instead of waiting. Persistent maps are not mapped yet here, so renaming is fine:
        // the pointer handed out below is the one that stays valid.
        bool ok;
        if (access & GL_MAP_INVALIDATE_BUFFER_BIT) ok = rename(b, 0, b->size, false);
        else if (access & GL_MAP_INVALIDATE_RANGE_BIT) ok = rename(b, lo, hi, true);
        else ok = rename(b, 0, 0, true);
        if (!ok) {
            VSM_GL_ERROR(GL_OUT_OF_MEMORY, "glMapBufferRange: could not allocate new storage");
            return nullptr;
        }
        if (access & GL_MAP_INVALIDATE_BUFFER_BIT) markDirty(b, 0, b->size, true);
    }
    b->mapped = true;
    b->mapOffset = offset;
    b->mapLength = length;
    b->mapAccess = access;
    return bytesOf(b) + lo;
}

GLboolean UnmapBuffer(GLenum target) {
    Buffer *b = targetBuffer(target, "glUnmapBuffer: no buffer bound to the target (or unknown target)");
    if (!b) return GL_FALSE;
    if (!b->mapped) {
        VSM_GL_ERROR(GL_INVALID_OPERATION, "glUnmapBuffer: buffer is not mapped");
        return GL_FALSE;
    }
    if (b->mapAccess & GL_MAP_WRITE_BIT) {
        size_t lo = (size_t)b->mapOffset, hi = lo + (size_t)b->mapLength;
        stats.bufferBytesUploaded += (uint64_t)b->mapLength;
        // A synchronised map was made safe (renamed) when it was mapped; an unsynchronised or persistent one carries
        // the application's promise that pending GPU work does not read the range.
        contentChanged(b, lo, hi, !(b->mapAccess & (GL_MAP_UNSYNCHRONIZED_BIT | GL_MAP_PERSISTENT_BIT)));
    }
    implicitUnmap(b);
    return GL_TRUE;
}


// ---- any-mod pass: glMapBuffer, glFlushMappedBufferRange, glCopyBufferSubData --------------
// Error choices as Apple's GL on this Mac.

GLvoid *MapBuffer(GLenum target, GLenum access) {
    GLbitfield bits;
    switch (access) {
    case GL_READ_ONLY: bits = GL_MAP_READ_BIT; break;
    case GL_WRITE_ONLY: bits = GL_MAP_WRITE_BIT; break;
    case GL_READ_WRITE: bits = GL_MAP_READ_BIT | GL_MAP_WRITE_BIT; break;
    default: VSM_GL_ERROR(GL_INVALID_ENUM, "glMapBuffer: access must be GL_READ_ONLY, GL_WRITE_ONLY or GL_READ_WRITE"); return nullptr;
    }
    Buffer *b = targetBuffer(target, "glMapBuffer: no buffer bound to the target (or unknown target)");
    if (!b) return nullptr;
    if (b->mapped) { VSM_GL_ERROR(GL_INVALID_OPERATION, "glMapBuffer: buffer is already mapped"); return nullptr; }
    if (b->size == 0) { VSM_GL_ERROR(GL_OUT_OF_MEMORY, "glMapBuffer: the buffer has no data store"); return nullptr; }
    // The whole buffer, synchronised: the same as glMapBufferRange(0, size, bits) (pending GPU reads rename it).
    return MapBufferRange(target, 0, (GLsizeiptr)b->size, bits);
}

void FlushMappedBufferRange(GLenum target, GLintptr offset, GLsizeiptr length) {
    Buffer *b = targetBuffer(target, "glFlushMappedBufferRange: no buffer bound to the target (or unknown target)");
    if (!b) return;
    if (offset < 0 || length < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glFlushMappedBufferRange: negative offset or length");
    if (!b->mapped || !(b->mapAccess & GL_MAP_FLUSH_EXPLICIT_BIT))
        return VSM_GL_ERROR(GL_INVALID_OPERATION, "glFlushMappedBufferRange: buffer is not mapped with GL_MAP_FLUSH_EXPLICIT_BIT");
    if (offset + length > b->mapLength) return VSM_GL_ERROR(GL_INVALID_VALUE, "glFlushMappedBufferRange: range outside the mapped range");
    // The mapping is the storage itself (shared memory): the bytes are already where the GPU reads them. glUnmapBuffer
    // records the change for the whole mapped range; a persistent mapping is never unmapped, so its flushed range is
    // recorded here (no rename: the application promised that pending GPU work does not read it).
    if (b->mapAccess & GL_MAP_PERSISTENT_BIT) {
        const size_t lo = (size_t)(b->mapOffset + offset), hi = lo + (size_t)length;
        if (hi > lo) contentChanged(b, lo, hi, false);
    }
}

void CopyBufferSubData(GLenum readTarget, GLenum writeTarget, GLintptr readOffset, GLintptr writeOffset, GLsizeiptr size) {
    Buffer *src = targetBuffer(readTarget, "glCopyBufferSubData: no buffer bound to the read target (or unknown target)");
    if (!src) return;
    Buffer *dst = targetBuffer(writeTarget, "glCopyBufferSubData: no buffer bound to the write target (or unknown target)");
    if (!dst) return;
    if (readOffset < 0 || writeOffset < 0 || size < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glCopyBufferSubData: negative offset or size");
    if ((size_t)readOffset + (size_t)size > src->size || (size_t)writeOffset + (size_t)size > dst->size)
        return VSM_GL_ERROR(GL_INVALID_VALUE, "glCopyBufferSubData: range outside a buffer");
    if (src == dst && readOffset < writeOffset + size && writeOffset < readOffset + size)
        return VSM_GL_ERROR(GL_INVALID_VALUE, "glCopyBufferSubData: overlapping ranges in one buffer");
    if ((src->mapped && !(src->mapAccess & GL_MAP_PERSISTENT_BIT)) || (dst->mapped && !(dst->mapAccess & GL_MAP_PERSISTENT_BIT)))
        return VSM_GL_ERROR(GL_INVALID_OPERATION, "glCopyBufferSubData: a buffer is mapped");
    if (size == 0) return;
    const size_t lo = (size_t)writeOffset, hi = lo + (size_t)size;
    // The GPU never writes M1 storage, so the source's CPU copy is current; the destination is made safe to write
    // (renamed if pending GPU work reads it), as glBufferSubData does. No GPU copy, no wait.
    if (!prepareWrite(dst, lo, hi)) return VSM_GL_ERROR(GL_OUT_OF_MEMORY, "glCopyBufferSubData: could not allocate new storage");
    memmove(bytesOf(dst) + lo, bytesOf(src) + readOffset, (size_t)size); // prepareWrite may have renamed dst (src == dst: same object)
    stats.bufferBytesUploaded += (uint64_t)size;
    contentChanged(dst, lo, hi);
}

} // namespace gl
} // namespace vsm
