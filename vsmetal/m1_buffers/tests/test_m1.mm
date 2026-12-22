// M1 unit tests and hot-path measurements. Offscreen context, real Metal device. Run with MTL_DEBUG_LAYER=1.
#include <mach/mach_time.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <algorithm>
#include <vector>

#include "vsm/modules.h"
#include "vsm_entrypoints.h"
#include "m1_buffers/m1_internal.h"

using namespace vsm;
namespace d = vsm::m1::detail;

static int gFailures = 0, gChecks = 0;
#define CHECK(x)                                                                                                     \
    do {                                                                                                             \
        gChecks++;                                                                                                   \
        if (!(x)) {                                                                                                  \
            gFailures++;                                                                                             \
            fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #x);                                             \
        }                                                                                                            \
    } while (0)
#define CHECK_ERR(e) CHECK(gl::GetError() == (GLenum)(e))

static GLuint newBuffer(GLenum target) {
    GLuint n = 0;
    gl::GenBuffers(1, &n);
    gl::BindBuffer(target, n);
    return n;
}
static Buffer *buf(GLuint n) { return g.buffers.get(n); }
// A buffer's storage: the MTLBuffer and where the contents start in it (small buffers are blocks of shared slabs).
struct Sto {
    const void *mtl;
    size_t off;
    bool operator==(const Sto &o) const { return mtl == o.mtl && off == o.off; }
    bool operator!=(const Sto &o) const { return !(*this == o); }
};
static Sto sto(Buffer *b) { return Sto{(__bridge const void *)b->mtl, b->mtlOffset}; }
static uint8_t *cont(Buffer *b) { return (uint8_t *)b->mtl.contents + b->mtlOffset; }
// Pretend the open command buffer reads b (what M6 does via bufferForDraw), without committing.
static void usePending(Buffer *b) { b->lastUseSerial = cmd::serial(); }
// Make everything so far complete: open a command buffer (so the serial is real), commit, wait.
static void gpuCatchUp() {
    (void)cmd::current();
    cmd::commit(cmd::Wait::UntilCompleted);
}
static double nowNs() {
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    return (double)mach_absolute_time() * tb.numer / tb.denom;
}

// GPU copy of `len` bytes of src at srcOff into a new shared buffer (encoded now, executed at commit).
static id<MTLBuffer> gpuCopy(id<MTLBuffer> src, size_t srcOff, size_t len) {
    id<MTLBuffer> dst = [dev.device newBufferWithLength:len options:MTLResourceStorageModeShared];
    id<MTLBlitCommandEncoder> blit = cmd::blitEncoder();
    [blit copyFromBuffer:src sourceOffset:srcOff toBuffer:dst destinationOffset:0 size:len];
    [blit endEncoding];
    return dst;
}

static void testDataRoundTrip() {
    GLuint n = newBuffer(GL_ARRAY_BUFFER);
    uint8_t data[1000];
    for (int i = 0; i < 1000; i++) data[i] = (uint8_t)(i * 7);
    gl::BufferData(GL_ARRAY_BUFFER, 1000, data, GL_STATIC_DRAW);
    CHECK_ERR(GL_NO_ERROR);
    Buffer *b = buf(n);
    CHECK(b->size == 1000 && b->usage == GL_STATIC_DRAW && b->mtl && b->mtl.length >= 1000);
    uint8_t back[1000] = {};
    gl::GetBufferSubData(GL_ARRAY_BUFFER, 0, 1000, back);
    CHECK(memcmp(back, data, 1000) == 0);
    // sub-data at offsets
    uint8_t patch[10] = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10};
    gl::BufferSubData(GL_ARRAY_BUFFER, 990, 10, patch);
    gl::BufferSubData(GL_ARRAY_BUFFER, 0, 10, patch);
    gl::BufferSubData(GL_ARRAY_BUFFER, 500, 10, patch);
    CHECK_ERR(GL_NO_ERROR);
    memcpy(data + 990, patch, 10);
    memcpy(data, patch, 10);
    memcpy(data + 500, patch, 10);
    gl::GetBufferSubData(GL_ARRAY_BUFFER, 0, 1000, back);
    CHECK(memcmp(back, data, 1000) == 0);
    uint8_t part[20];
    gl::GetBufferSubData(GL_ARRAY_BUFFER, 495, 20, part);
    CHECK(memcmp(part, data + 495, 20) == 0);
    // errors
    gl::BufferSubData(GL_ARRAY_BUFFER, 995, 10, patch); CHECK_ERR(GL_INVALID_VALUE);
    gl::BufferSubData(GL_ARRAY_BUFFER, -1, 1, patch); CHECK_ERR(GL_INVALID_VALUE);
    gl::GetBufferSubData(GL_ARRAY_BUFFER, 0, 1001, back); CHECK_ERR(GL_INVALID_VALUE);
    gl::BufferData(GL_ARRAY_BUFFER, -5, nullptr, GL_STATIC_DRAW); CHECK_ERR(GL_INVALID_VALUE);
    gl::BufferData(GL_ARRAY_BUFFER, 5, nullptr, 0x1234); CHECK_ERR(GL_INVALID_ENUM);
    gl::BufferData(0x1234, 5, nullptr, GL_STATIC_DRAW); CHECK_ERR(GL_INVALID_ENUM);
    gl::BindBuffer(GL_ARRAY_BUFFER, 0);
    gl::BufferData(GL_ARRAY_BUFFER, 5, nullptr, GL_STATIC_DRAW); CHECK_ERR(GL_INVALID_OPERATION);
    CHECK(gl::MapBufferRange(GL_ARRAY_BUFFER, 0, 1, GL_MAP_WRITE_BIT) == nullptr); CHECK_ERR(GL_INVALID_OPERATION);
    CHECK(gl::UnmapBuffer(GL_ARRAY_BUFFER) == GL_FALSE); CHECK_ERR(GL_INVALID_OPERATION);
    // re-specify to a different size keeps nothing and resizes
    gl::BindBuffer(GL_ARRAY_BUFFER, n);
    gl::BufferData(GL_ARRAY_BUFFER, 100000, nullptr, GL_DYNAMIC_DRAW);
    CHECK(b->size == 100000 && b->mtl.length == d::sizeClass(100000));
    gl::BufferData(GL_ARRAY_BUFFER, 0, nullptr, GL_DYNAMIC_DRAW);
    CHECK(b->size == 0 && b->mtl == nil);
    CHECK(m1::bufferForDraw(b) == nil);
    CHECK_ERR(GL_NO_ERROR);
    gl::DeleteBuffers(1, &n);
}

static void testMapFlags() {
    GLuint n = newBuffer(GL_COPY_WRITE_BUFFER);
    std::vector<uint8_t> ref(4096);
    for (size_t i = 0; i < ref.size(); i++) ref[i] = (uint8_t)i;
    gl::BufferData(GL_COPY_WRITE_BUFFER, 4096, ref.data(), GL_DYNAMIC_DRAW);
    Buffer *b = buf(n);
    const GLbitfield combos[] = {
        GL_MAP_WRITE_BIT,
        GL_MAP_WRITE_BIT | GL_MAP_INVALIDATE_RANGE_BIT,
        GL_MAP_WRITE_BIT | GL_MAP_INVALIDATE_BUFFER_BIT,
        GL_MAP_WRITE_BIT | GL_MAP_UNSYNCHRONIZED_BIT,
        GL_MAP_WRITE_BIT | GL_MAP_INVALIDATE_RANGE_BIT | GL_MAP_UNSYNCHRONIZED_BIT, // Mac Essentials
        GL_MAP_WRITE_BIT | GL_MAP_FLUSH_EXPLICIT_BIT,
        GL_MAP_READ_BIT | GL_MAP_WRITE_BIT,
    };
    for (int pending = 0; pending < 2; pending++) {
        for (GLbitfield a : combos) {
            if (pending) usePending(b);
            Sto before = sto(b);
            id<MTLBuffer> beforeBuf = b->mtl; // keeps the old storage alive
            uint8_t *beforeP = cont(b);
            uint64_t v0 = b->contentVersion;
            uint8_t *p = (uint8_t *)gl::MapBufferRange(GL_COPY_WRITE_BUFFER, 100, 50, a);
            CHECK_ERR(GL_NO_ERROR);
            CHECK(p != nullptr);
            if (!p) continue;
            CHECK(b->mapped && b->mapOffset == 100 && b->mapLength == 50 && b->mapAccess == a);
            bool shouldRename = pending && !(a & GL_MAP_UNSYNCHRONIZED_BIT);
            CHECK((sto(b) != before) == shouldRename);
            CHECK(p == cont(b) + 100);
            // contents outside the range survive unless the whole buffer was invalidated
            if (!(a & GL_MAP_INVALIDATE_BUFFER_BIT)) {
                CHECK(memcmp(cont(b), ref.data(), 100) == 0);
                CHECK(memcmp(cont(b) + 150, ref.data() + 150, 4096 - 150) == 0);
            }
            // the range keeps its contents unless invalidated
            if (!(a & (GL_MAP_INVALIDATE_BUFFER_BIT | GL_MAP_INVALIDATE_RANGE_BIT))) CHECK(memcmp(p, ref.data() + 100, 50) == 0);
            // the old storage is untouched by a renamed map
            if (shouldRename) CHECK(beforeBuf && memcmp(beforeP + 100, ref.data() + 100, 50) == 0);
            for (int i = 0; i < 50; i++) p[i] = (uint8_t)(0xA0 + i + a);
            for (int i = 0; i < 50; i++) ref[100 + i] = (uint8_t)(0xA0 + i + a);
            if (a & GL_MAP_INVALIDATE_BUFFER_BIT) memcpy(ref.data(), cont(b), 4096); // the rest is undefined
            CHECK(gl::MapBufferRange(GL_COPY_WRITE_BUFFER, 0, 1, GL_MAP_WRITE_BIT) == nullptr);
            CHECK_ERR(GL_INVALID_OPERATION); // already mapped
            gl::BufferSubData(GL_COPY_WRITE_BUFFER, 0, 1, ref.data());
            CHECK_ERR(GL_INVALID_OPERATION); // mapped
            CHECK(gl::UnmapBuffer(GL_COPY_WRITE_BUFFER) == GL_TRUE);
            CHECK(!b->mapped);
            CHECK(b->contentVersion > v0);
            std::vector<uint8_t> back(4096);
            gl::GetBufferSubData(GL_COPY_WRITE_BUFFER, 0, 4096, back.data());
            CHECK(memcmp(back.data(), ref.data(), 4096) == 0);
            CHECK_ERR(GL_NO_ERROR);
        }
        gpuCatchUp();
    }
    // read-only map: no rename even when pending, version unchanged at unmap
    usePending(b);
    Sto before = sto(b);
    uint64_t v0 = b->contentVersion;
    const uint8_t *r = (const uint8_t *)gl::MapBufferRange(GL_COPY_WRITE_BUFFER, 0, 4096, GL_MAP_READ_BIT);
    CHECK(r && sto(b) == before && memcmp(r, ref.data(), 4096) == 0);
    CHECK(gl::UnmapBuffer(GL_COPY_WRITE_BUFFER) == GL_TRUE);
    CHECK(b->contentVersion == v0);
    // error cases
    CHECK(gl::MapBufferRange(GL_COPY_WRITE_BUFFER, 0, 0, GL_MAP_WRITE_BIT) == nullptr); CHECK_ERR(GL_INVALID_OPERATION);
    CHECK(gl::MapBufferRange(GL_COPY_WRITE_BUFFER, 4000, 100, GL_MAP_WRITE_BIT) == nullptr); CHECK_ERR(GL_INVALID_VALUE);
    CHECK(gl::MapBufferRange(GL_COPY_WRITE_BUFFER, -1, 10, GL_MAP_WRITE_BIT) == nullptr); CHECK_ERR(GL_INVALID_VALUE);
    CHECK(gl::MapBufferRange(GL_COPY_WRITE_BUFFER, 0, 10, 0x10000) == nullptr); CHECK_ERR(GL_INVALID_VALUE);
    CHECK(gl::MapBufferRange(GL_COPY_WRITE_BUFFER, 0, 10, GL_MAP_INVALIDATE_RANGE_BIT) == nullptr); CHECK_ERR(GL_INVALID_OPERATION);
    CHECK(gl::MapBufferRange(GL_COPY_WRITE_BUFFER, 0, 10, GL_MAP_READ_BIT | GL_MAP_UNSYNCHRONIZED_BIT) == nullptr); CHECK_ERR(GL_INVALID_OPERATION);
    CHECK(gl::MapBufferRange(GL_COPY_WRITE_BUFFER, 0, 10, GL_MAP_READ_BIT | GL_MAP_FLUSH_EXPLICIT_BIT) == nullptr); CHECK_ERR(GL_INVALID_OPERATION);
    // persistent maps need immutable storage with the persistent flag
    CHECK(gl::MapBufferRange(GL_COPY_WRITE_BUFFER, 0, 10, GL_MAP_WRITE_BIT | GL_MAP_PERSISTENT_BIT) == nullptr); CHECK_ERR(GL_INVALID_OPERATION);
    CHECK(gl::UnmapBuffer(GL_COPY_WRITE_BUFFER) == GL_FALSE); CHECK_ERR(GL_INVALID_OPERATION);
    // glBufferData on a mapped buffer unmaps it
    CHECK(gl::MapBufferRange(GL_COPY_WRITE_BUFFER, 0, 10, GL_MAP_WRITE_BIT) != nullptr);
    gl::BufferData(GL_COPY_WRITE_BUFFER, 64, nullptr, GL_DYNAMIC_DRAW);
    CHECK(!b->mapped);
    CHECK_ERR(GL_NO_ERROR);
    gl::DeleteBuffers(1, &n);
    gpuCatchUp();
}

// Run with a slab-block size (16 KB) and a size with an MTLBuffer of its own (256 KB).
static void testOrphaning(size_t bytes) {
    stats.bufferRenames = 0;
    const size_t words = bytes / 4;
    const bool sub = d::sizeClass(bytes) <= d::kSubAllocMax;
    GLuint n = newBuffer(GL_ARRAY_BUFFER);
    std::vector<uint32_t> a(words, 0x11111111u), bdat(words, 0x22222222u);
    gl::BufferData(GL_ARRAY_BUFFER, (GLsizeiptr)bytes, a.data(), GL_DYNAMIC_DRAW);
    Buffer *b = buf(n);
    CHECK(sub == (b->mtl.length > d::sizeClass(bytes)) || !sub);
    // Encode a real GPU read of the old contents, then orphan.
    id<MTLBuffer> oldBuf = m1::bufferForDraw(b);
    Sto old = sto(b);
    const uint32_t *oldP = (const uint32_t *)cont(b);
    CHECK(b->lastUseSerial == cmd::serial());
    id<MTLBuffer> seen1 = gpuCopy(oldBuf, b->mtlOffset, bytes);
    gl::BufferData(GL_ARRAY_BUFFER, (GLsizeiptr)bytes, bdat.data(), GL_DYNAMIC_DRAW);
    CHECK(sto(b) != old);
    CHECK(stats.bufferRenames == 1);
    CHECK(oldP[0] == 0x11111111u && oldP[words - 1] == 0x11111111u);
    id<MTLBuffer> seen2 = gpuCopy(m1::bufferForDraw(b), b->mtlOffset, bytes);
    // sub-data while pending: rename, keep the outside
    uint32_t three = 0x33333333u;
    Sto old2 = sto(b);
    gl::BufferSubData(GL_ARRAY_BUFFER, 4, 4, &three);
    CHECK(sto(b) != old2 && stats.bufferRenames == 2);
    CHECK(((uint32_t *)cont(b))[0] == 0x22222222u && ((uint32_t *)cont(b))[1] == 0x33333333u &&
          ((uint32_t *)cont(b))[words - 1] == 0x22222222u);
    id<MTLBuffer> seen3 = gpuCopy(m1::bufferForDraw(b), b->mtlOffset, bytes);
    gpuCatchUp();
    CHECK(((uint32_t *)seen1.contents)[0] == 0x11111111u && ((uint32_t *)seen1.contents)[1] == 0x11111111u);
    CHECK(((uint32_t *)seen2.contents)[0] == 0x22222222u && ((uint32_t *)seen2.contents)[1] == 0x22222222u);
    CHECK(((uint32_t *)seen3.contents)[0] == 0x22222222u && ((uint32_t *)seen3.contents)[1] == 0x33333333u);
    // GPU done: writes go in place, no rename
    Sto cur = sto(b);
    gl::BufferSubData(GL_ARRAY_BUFFER, 8, 4, &three);
    gl::BufferData(GL_ARRAY_BUFFER, (GLsizeiptr)bytes, a.data(), GL_DYNAMIC_DRAW);
    CHECK(sto(b) == cur && stats.bufferRenames == 2);
    // pool reuse: retired storage (old, old2) comes back for the next same-size rename
    d::collect();
    d::PoolStats ps = d::poolStats();
    CHECK(ps.retiredBuffers == 0 && ps.retiredBlocks == 0);
    CHECK(sub ? ps.freeBlocks >= 2 : ps.freeBuffers >= 2);
    usePending(b);
    gl::BufferData(GL_ARRAY_BUFFER, (GLsizeiptr)bytes, a.data(), GL_DYNAMIC_DRAW);
    CHECK(sto(b) == old || sto(b) == old2);
    CHECK(sub ? d::poolStats().blockReuses > ps.blockReuses : d::poolStats().poolHits > ps.poolHits);
    // Unsynchronised map on pending storage: same storage, no rename (Mac Essentials chunk uploads)
    usePending(b);
    Sto s0 = sto(b);
    void *p = gl::MapBufferRange(GL_ARRAY_BUFFER, 0, 64, GL_MAP_WRITE_BIT | GL_MAP_INVALIDATE_RANGE_BIT | GL_MAP_UNSYNCHRONIZED_BIT);
    CHECK(p == cont(b) && sto(b) == s0);
    gl::UnmapBuffer(GL_ARRAY_BUFFER);
    CHECK_ERR(GL_NO_ERROR);
    gpuCatchUp();
    gl::DeleteBuffers(1, &n);
}

// Small buffers share slabs: blocks do not overlap, keep their own contents, come back after deletion once the GPU is
// done with them, and many small buffers need few MTLBuffers.
static void testSlabBlocks() {
    d::PoolStats p0 = d::poolStats();
    const int N = 3000;
    std::vector<GLuint> names(N);
    gl::GenBuffers(N, names.data());
    std::vector<std::pair<uintptr_t, size_t>> ranges;
    for (int i = 0; i < N; i++) {
        gl::BindBuffer(GL_ARRAY_BUFFER, names[i]);
        const size_t sz = 16 + (size_t)(i * 37) % 9000;
        std::vector<uint8_t> v(sz, (uint8_t)(i * 7 + 1));
        gl::BufferData(GL_ARRAY_BUFFER, (GLsizeiptr)sz, v.data(), GL_STATIC_DRAW);
        Buffer *b = buf(names[i]);
        CHECK(b->mtlOffset % 256 == 0 && b->mtlOffset + sz <= b->mtl.length);
        ranges.push_back({(uintptr_t)cont(b), d::sizeClass(sz)});
    }
    std::sort(ranges.begin(), ranges.end());
    bool overlap = false;
    for (size_t i = 1; i < ranges.size(); i++) overlap |= ranges[i - 1].first + ranges[i - 1].second > ranges[i].first;
    CHECK(!overlap);
    bool same = true;
    for (int i = 0; i < N; i++) {
        const size_t sz = 16 + (size_t)(i * 37) % 9000;
        const uint8_t *c = cont(buf(names[i]));
        same &= c[0] == (uint8_t)(i * 7 + 1) && c[sz - 1] == (uint8_t)(i * 7 + 1);
    }
    CHECK(same);
    d::PoolStats p1 = d::poolStats();
    CHECK(p1.slabs - p0.slabs < 20); // 3000 buffers, ~13 MB in 4 MB slabs
    // a deleted buffer the GPU still reads: its block is retired, and reused only after the GPU is done
    gl::BindBuffer(GL_ARRAY_BUFFER, names[0]);
    Buffer *b0 = buf(names[0]);
    (void)m1::bufferForDraw(b0);
    Sto s0 = sto(b0);
    const uint32_t cls = (uint32_t)d::sizeClass(16);
    gl::DeleteBuffers(1, &names[0]);
    CHECK(d::poolStats().retiredBlocks >= 1);
    GLuint m = newBuffer(GL_ARRAY_BUFFER);
    gl::BufferData(GL_ARRAY_BUFFER, 16, nullptr, GL_STATIC_DRAW);
    CHECK(sto(buf(m)) != s0); // still pending: not handed out again
    gpuCatchUp();
    d::collect();
    GLuint m2 = newBuffer(GL_ARRAY_BUFFER);
    gl::BufferData(GL_ARRAY_BUFFER, 16, nullptr, GL_STATIC_DRAW);
    CHECK(sto(buf(m2)) == s0 && d::sizeClass(16) == cls);
    gl::DeleteBuffers(1, &m);
    gl::DeleteBuffers(1, &m2);
    gl::DeleteBuffers(N - 1, names.data() + 1);
    // the GPU reads the right bytes from a block at a non-zero offset
    GLuint v = newBuffer(GL_ARRAY_BUFFER);
    gl::BufferData(GL_ARRAY_BUFFER, 300, nullptr, GL_STATIC_DRAW); // a 512-byte block
    GLuint w = newBuffer(GL_ARRAY_BUFFER);
    uint8_t pat[300];
    for (int i = 0; i < 300; i++) pat[i] = (uint8_t)(255 - i);
    gl::BufferData(GL_ARRAY_BUFFER, 300, pat, GL_STATIC_DRAW);
    Buffer *bw = buf(w);
    id<MTLBuffer> gcopy = gpuCopy(m1::bufferForDraw(bw), bw->mtlOffset, 300);
    gpuCatchUp();
    CHECK(memcmp(gcopy.contents, pat, 300) == 0);
    gl::DeleteBuffers(1, &v);
    gl::DeleteBuffers(1, &w);
    gpuCatchUp();
    CHECK_ERR(GL_NO_ERROR);
}

// A large buffer sub-data'd every "frame" while the GPU reads it (the game's particle buffers): renames reuse the
// buffer's own spares and copy only what was written since. Contents must equal a full copy at every step, on the CPU
// and on the GPU, also when the writes move around and when some frames are not caught up.
static void testRenameSpares() {
    const size_t N = 300000;
    GLuint n = newBuffer(GL_ARRAY_BUFFER);
    std::vector<uint8_t> ref(N);
    for (size_t i = 0; i < N; i++) ref[i] = (uint8_t)(i * 13 + 5);
    gl::BufferData(GL_ARRAY_BUFFER, (GLsizeiptr)N, ref.data(), GL_DYNAMIC_DRAW);
    Buffer *b = buf(n);
    d::PoolStats p0 = d::poolStats();
    std::vector<id<MTLBuffer>> gpuSeen;
    std::vector<std::vector<uint8_t>> refSeen;
    bool cpuOk = true;
    for (int f = 0; f < 40; f++) {
        // the frame's draw reads the buffer, then the next frame's upload rewrites a part of it
        id<MTLBuffer> mtl = m1::bufferForDraw(b);
        gpuSeen.push_back(gpuCopy(mtl, b->mtlOffset, N));
        refSeen.push_back(ref);
        const size_t off = (size_t)(f % 3 == 2 ? 150000 + f * 1000 : f * 512), len = 6912 + (size_t)(f % 5) * 100;
        std::vector<uint8_t> up(len);
        for (size_t i = 0; i < len; i++) up[i] = (uint8_t)(f * 31 + i);
        gl::BufferSubData(GL_ARRAY_BUFFER, (GLintptr)off, (GLsizeiptr)len, up.data());
        memcpy(ref.data() + off, up.data(), len);
        cpuOk &= memcmp(cont(b), ref.data(), N) == 0;
        if (f % 4 != 3) gpuCatchUp(); // every fourth frame stays in flight
        else { (void)cmd::current(); cmd::commit(); }
    }
    gpuCatchUp();
    CHECK(cpuOk);
    bool gpuOk = true;
    for (size_t i = 0; i < gpuSeen.size(); i++) gpuOk &= memcmp(gpuSeen[i].contents, refSeen[i].data(), N) == 0;
    CHECK(gpuOk);
    d::PoolStats p1 = d::poolStats();
    CHECK(p1.spareReuses - p0.spareReuses >= 30);
    CHECK(p1.spareBytesCopied - p0.spareBytesCopied < (uint64_t)N * 10); // a full copy each time would be 40 x N
    // glBufferData drops the history; a persistent map forbids it
    gl::BufferData(GL_ARRAY_BUFFER, (GLsizeiptr)N, ref.data(), GL_DYNAMIC_DRAW);
    CHECK(memcmp(cont(b), ref.data(), N) == 0);
    gl::DeleteBuffers(1, &n);
    gpuCatchUp();
    CHECK_ERR(GL_NO_ERROR);
}

static void testImmutableAndPersistent() {
    GLuint n = newBuffer(GL_ARRAY_BUFFER);
    Buffer *b = buf(n);
    gl::BufferStorage(GL_ARRAY_BUFFER, 0, nullptr, GL_DYNAMIC_STORAGE_BIT); CHECK_ERR(GL_INVALID_VALUE);
    gl::BufferStorage(GL_ARRAY_BUFFER, 64, nullptr, GL_MAP_COHERENT_BIT | GL_MAP_WRITE_BIT); CHECK_ERR(GL_INVALID_VALUE);
    gl::BufferStorage(GL_ARRAY_BUFFER, 64, nullptr, GL_MAP_PERSISTENT_BIT); CHECK_ERR(GL_INVALID_VALUE);
    // immutable without DYNAMIC_STORAGE: no sub-data
    uint32_t init[16] = {1, 2, 3};
    gl::BufferStorage(GL_ARRAY_BUFFER, 64, init, 0);
    CHECK_ERR(GL_NO_ERROR);
    CHECK(b->immutable && b->size == 64);
    gl::BufferSubData(GL_ARRAY_BUFFER, 0, 4, init); CHECK_ERR(GL_INVALID_OPERATION);
    gl::BufferData(GL_ARRAY_BUFFER, 64, init, GL_STATIC_DRAW); CHECK_ERR(GL_INVALID_OPERATION);
    gl::BufferStorage(GL_ARRAY_BUFFER, 64, init, 0); CHECK_ERR(GL_INVALID_OPERATION);
    CHECK(gl::MapBufferRange(GL_ARRAY_BUFFER, 0, 4, GL_MAP_WRITE_BIT) == nullptr); CHECK_ERR(GL_INVALID_OPERATION);
    gl::DeleteBuffers(1, &n);

    // persistent + coherent, the game's GenArrayBuffer path (unreachable on macOS, implemented anyway)
    n = newBuffer(GL_ELEMENT_ARRAY_BUFFER);
    b = buf(n);
    const GLbitfield f = GL_MAP_WRITE_BIT | GL_MAP_PERSISTENT_BIT | GL_MAP_COHERENT_BIT | GL_DYNAMIC_STORAGE_BIT;
    uint16_t idx[6] = {0, 1, 2, 3, 4, 5};
    gl::BufferStorage(GL_ELEMENT_ARRAY_BUFFER, sizeof idx, idx, f);
    uint16_t *p = (uint16_t *)gl::MapBufferRange(GL_ELEMENT_ARRAY_BUFFER, 0, sizeof idx, GL_MAP_WRITE_BIT | GL_MAP_PERSISTENT_BIT | GL_MAP_COHERENT_BIT);
    CHECK_ERR(GL_NO_ERROR);
    CHECK(p != nullptr);
    id<MTLBuffer> st = b->mtl;
    uint64_t v0 = b->contentVersion;
    CHECK(m1::bufferForDraw(b) == st);
    CHECK(b->contentVersion > v0); // persistent coherent: changed on every query
    bool wid = true;
    id<MTLBuffer> sh = m1::indexBufferForDraw(b, GL_UNSIGNED_SHORT, GL_TRIANGLES, IndexOrder::LastVertexFirst, 0, &wid);
    CHECK(sh && !wid && ((uint16_t *)sh.contents)[0] == 2 && ((uint16_t *)sh.contents)[3] == 5);
    p[3] = 9; p[4] = 10; p[5] = 11; // written through the pointer, no GL call
    sh = m1::indexBufferForDraw(b, GL_UNSIGNED_SHORT, GL_TRIANGLES, IndexOrder::LastVertexFirst, 0, &wid);
    CHECK(((uint16_t *)sh.contents)[3] == 11 && ((uint16_t *)sh.contents)[4] == 9 && ((uint16_t *)sh.contents)[5] == 10);
    // glBufferSubData while the GPU reads it: never renamed (pointer stays valid)
    usePending(b);
    uint16_t seven = 7;
    gl::BufferSubData(GL_ELEMENT_ARRAY_BUFFER, 0, 2, &seven);
    CHECK_ERR(GL_NO_ERROR);
    CHECK(b->mtl == st && p[0] == 7);
    // map while persistently mapped is an error; unmap works
    CHECK(gl::MapBufferRange(GL_ELEMENT_ARRAY_BUFFER, 0, 2, GL_MAP_WRITE_BIT) == nullptr); CHECK_ERR(GL_INVALID_OPERATION);
    CHECK(gl::UnmapBuffer(GL_ELEMENT_ARRAY_BUFFER) == GL_TRUE);
    gl::DeleteBuffers(1, &n);
    gpuCatchUp();
}

// Reference rotation for checking shadows.
template <class T> static std::vector<uint32_t> rotated(const std::vector<T> &src, int n, size_t phase) {
    std::vector<uint32_t> out(src.begin(), src.end());
    if (n == 1) return out;
    for (size_t i = phase; i + n <= src.size(); i += n) {
        if (n == 3) { out[i] = src[i + 2]; out[i + 1] = src[i]; out[i + 2] = src[i + 1]; }
        else { out[i] = src[i + 1]; out[i + 1] = src[i]; }
    }
    return out;
}
template <class T, class D> static bool shadowMatches(id<MTLBuffer> sh, const std::vector<uint32_t> &want) {
    const D *s = (const D *)sh.contents;
    for (size_t i = 0; i < want.size(); i++)
        if ((uint32_t)s[i] != want[i]) {
            fprintf(stderr, "  shadow[%zu] = %u, want %u\n", i, (unsigned)s[i], want[i]);
            return false;
        }
    return true;
}

template <class T> static void shadowCase(GLenum type, GLenum mode, int n) {
    const size_t count = 3000 * (size_t)n + 1; // plus an incomplete trailing primitive
    std::vector<T> src(count);
    for (size_t i = 0; i < count; i++) src[i] = (T)((i * 31 + 7) % (sizeof(T) == 1 ? 251 : 60000));
    GLuint vao;
    gl::GenVertexArrays(1, &vao);
    gl::BindVertexArray(vao);
    GLuint name = newBuffer(GL_ELEMENT_ARRAY_BUFFER);
    Buffer *b = buf(name);
    gl::BufferData(GL_ELEMENT_ARRAY_BUFFER, (GLsizeiptr)(count * sizeof(T)), src.data(), GL_STATIC_DRAW);
    bool widened = false;
    const bool isByte = sizeof(T) == 1;
    for (size_t phase = 0; phase < (size_t)n; phase++) {
        id<MTLBuffer> sh = m1::indexBufferForDraw(b, type, mode, IndexOrder::LastVertexFirst, phase * sizeof(T), &widened);
        CHECK(sh != nil && sh != b->mtl);
        CHECK(widened == isByte);
        bool ok = isByte ? shadowMatches<T, uint16_t>(sh, rotated(src, n, phase)) : shadowMatches<T, T>(sh, rotated(src, n, phase));
        CHECK(ok);
    }
    CHECK(d::shadowCount(b) == n);
    // AsGiven: the buffer itself (or the widened copy for bytes)
    id<MTLBuffer> asg = m1::indexBufferForDraw(b, type, mode, IndexOrder::AsGiven, 0, &widened);
    if (isByte) CHECK((asg != b->mtl && shadowMatches<T, uint16_t>(asg, rotated(src, 1, 0))));
    else CHECK(asg == b->mtl);
    // Partial update: one primitive in the middle, written while the GPU may still read the shadow
    d::PoolStats before = d::poolStats();
    size_t at = 1500 * (size_t)n + 1; // deliberately not primitive-aligned (phase 0)
    T patch[2] = {(T)5, (T)6};
    gl::BufferSubData(GL_ELEMENT_ARRAY_BUFFER, (GLintptr)(at * sizeof(T)), sizeof patch, patch);
    src[at] = patch[0];
    src[at + 1] = patch[1];
    id<MTLBuffer> sh0 = m1::indexBufferForDraw(b, type, mode, IndexOrder::LastVertexFirst, 0, &widened);
    d::PoolStats after = d::poolStats();
    CHECK(after.shadowPartialBuilds == before.shadowPartialBuilds + 1);
    CHECK(after.shadowFullBuilds == before.shadowFullBuilds);
    CHECK(after.shadowIndicesWritten - before.shadowIndicesWritten <= (uint64_t)(2 * n + n)); // a primitive or two
    CHECK(after.shadowRenames == before.shadowRenames + 1); // the shadow was in use by the open command buffer
    bool ok = isByte ? shadowMatches<T, uint16_t>(sh0, rotated(src, n, 0)) : shadowMatches<T, T>(sh0, rotated(src, n, 0));
    CHECK(ok);
    // Unsynchronised map writes while the open command buffer reads the shadow: updated in place (the application
    // promised no conflict), and two writes far apart rebuild only their own primitives.
    {
        before = d::poolStats();
        size_t far1 = 10 * (size_t)n, far2 = 2900 * (size_t)n;
        for (size_t at2 : {far1, far2}) {
            T *mp = (T *)gl::MapBufferRange(GL_ELEMENT_ARRAY_BUFFER, (GLintptr)(at2 * sizeof(T)), (GLsizeiptr)(n * sizeof(T)),
                                            GL_MAP_WRITE_BIT | GL_MAP_INVALIDATE_RANGE_BIT | GL_MAP_UNSYNCHRONIZED_BIT);
            CHECK(mp != nullptr);
            for (int k = 0; k < n; k++) { mp[k] = (T)(9 + k); src[at2 + k] = (T)(9 + k); }
            CHECK(gl::UnmapBuffer(GL_ELEMENT_ARRAY_BUFFER) == GL_TRUE);
        }
        id<MTLBuffer> shu = m1::indexBufferForDraw(b, type, mode, IndexOrder::LastVertexFirst, 0, &widened);
        after = d::poolStats();
        CHECK(shu == sh0);
        CHECK(after.shadowRenames == before.shadowRenames);
        CHECK(after.shadowIndicesWritten - before.shadowIndicesWritten == (uint64_t)(2 * n));
        ok = isByte ? shadowMatches<T, uint16_t>(shu, rotated(src, n, 0)) : shadowMatches<T, T>(shu, rotated(src, n, 0));
        CHECK(ok);
    }
    // After the GPU catches up, a further update is in place (no shadow rename)
    gpuCatchUp();
    gl::BufferSubData(GL_ELEMENT_ARRAY_BUFFER, 0, sizeof patch, patch);
    src[0] = patch[0];
    src[1] = patch[1];
    before = d::poolStats();
    id<MTLBuffer> sh1 = m1::indexBufferForDraw(b, type, mode, IndexOrder::LastVertexFirst, 0, &widened);
    CHECK(sh1 == sh0 && d::poolStats().shadowRenames == before.shadowRenames);
    ok = isByte ? shadowMatches<T, uint16_t>(sh1, rotated(src, n, 0)) : shadowMatches<T, T>(sh1, rotated(src, n, 0));
    CHECK(ok);
    // The GPU reads the shadow's contents (not just the CPU view)
    id<MTLBuffer> g = gpuCopy(sh1, 0, sh1.length < 4096 ? sh1.length : 4096);
    gpuCatchUp();
    CHECK(memcmp(g.contents, sh1.contents, g.length) == 0);
    // Orphaning resizes the shadow
    gl::BufferData(GL_ELEMENT_ARRAY_BUFFER, (GLsizeiptr)(n * 2 * sizeof(T)), src.data(), GL_STATIC_DRAW);
    src.resize((size_t)n * 2);
    id<MTLBuffer> sh2 = m1::indexBufferForDraw(b, type, mode, IndexOrder::LastVertexFirst, 0, &widened);
    ok = isByte ? shadowMatches<T, uint16_t>(sh2, rotated(src, n, 0)) : shadowMatches<T, T>(sh2, rotated(src, n, 0));
    CHECK(ok);
    CHECK_ERR(GL_NO_ERROR);
    gl::DeleteBuffers(1, &name);
    gl::BindVertexArray(0);
    gl::DeleteVertexArrays(1, &vao);
    gpuCatchUp();
}

static void testShadows() {
    shadowCase<uint16_t>(GL_UNSIGNED_SHORT, GL_TRIANGLES, 3);
    shadowCase<uint32_t>(GL_UNSIGNED_INT, GL_TRIANGLES, 3);
    shadowCase<uint16_t>(GL_UNSIGNED_SHORT, GL_LINES, 2);
    shadowCase<uint32_t>(GL_UNSIGNED_INT, GL_LINES, 2);
    shadowCase<uint8_t>(GL_UNSIGNED_BYTE, GL_TRIANGLES, 3);
    // Points: nothing to rotate
    GLuint vao;
    gl::GenVertexArrays(1, &vao);
    gl::BindVertexArray(vao);
    GLuint name = newBuffer(GL_ELEMENT_ARRAY_BUFFER);
    uint32_t idx[3] = {1, 2, 3};
    gl::BufferData(GL_ELEMENT_ARRAY_BUFFER, sizeof idx, idx, GL_STATIC_DRAW);
    bool w = true;
    CHECK(m1::indexBufferForDraw(buf(name), GL_UNSIGNED_INT, GL_POINTS, IndexOrder::LastVertexFirst, 0, &w) == buf(name)->mtl && !w);
    gl::DeleteBuffers(1, &name);
    gl::BindVertexArray(0);
    gl::DeleteVertexArrays(1, &vao);
}

static void testScratch() {
    // alignment, no overlap within one command buffer, recycling after completion
    struct A { id<MTLBuffer> b; size_t off, len; };
    std::vector<A> allocs;
    size_t total = 0;
    const size_t want = d::kScratchChunkSize * 3 + 12345; // wraps into several chunks
    while (total < want) {
        size_t len = 16 + (allocs.size() * 37) % 600;
        m1::Scratch s = m1::scratch(len, 256);
        CHECK(s.buffer != nil && s.cpu != nullptr && (s.offset % 256) == 0);
        CHECK(s.offset + len <= s.buffer.length);
        CHECK((uint8_t *)s.buffer.contents + s.offset == s.cpu);
        memset(s.cpu, 0xCD, len);
        allocs.push_back({s.buffer, s.offset, len});
        total += len;
    }
    // No two allocations overlap
    bool overlap = false;
    for (size_t i = 1; i < allocs.size() && !overlap; i++)
        if (allocs[i].b == allocs[i - 1].b && allocs[i].off < allocs[i - 1].off + allocs[i - 1].len) overlap = true;
    CHECK(!overlap);
    d::PoolStats ps = d::poolStats();
    CHECK(ps.scratchChunksInFlight >= 4);
    // Nothing completed yet: a new chunk is needed, the old ones are not reused
    gpuCatchUp();
    // Exhaust the current chunk: the next one must be a recycled chunk, not a new one
    size_t chunksBefore = ps.scratchChunksInFlight + ps.scratchChunksFree;
    bool sawFirst = false;
    for (int i = 0; i < 3 * 4096 && !sawFirst; i++) { // 12 MB: fits in the completed chunks
        m1::Scratch s = m1::scratch(1024, 16);
        for (auto &a : allocs) if (a.b == s.buffer && a.b != allocs.back().b) { sawFirst = true; break; }
    }
    d::PoolStats ps2 = d::poolStats();
    CHECK(sawFirst);
    CHECK(ps2.scratchChunksInFlight + ps2.scratchChunksFree == chunksBefore);
    // Large allocation
    m1::Scratch big = m1::scratch(16u << 20, 256);
    CHECK(big.buffer && big.buffer.length >= (16u << 20) && big.offset == 0);
    CHECK(d::poolStats().retiredBuffers >= 1);
    gpuCatchUp();
    d::collect();
    // GPU sees what the CPU wrote into scratch
    m1::Scratch s = m1::scratch(64, 16);
    for (int i = 0; i < 64; i++) ((uint8_t *)s.cpu)[i] = (uint8_t)i;
    id<MTLBuffer> gcopy = gpuCopy(s.buffer, s.offset, 64);
    gpuCatchUp();
    CHECK(memcmp(gcopy.contents, s.cpu, 64) == 0);
}

static void testCpuContents() {
    GLuint n = newBuffer(GL_PIXEL_UNPACK_BUFFER);
    uint8_t data[256];
    for (int i = 0; i < 256; i++) data[i] = (uint8_t)i;
    gl::BufferData(GL_PIXEL_UNPACK_BUFFER, 256, data, GL_STREAM_READ);
    Buffer *b = buf(n);
    CHECK(m1::cpuContents(b, false) == cont(b));
    usePending(b);
    Sto old = sto(b);
    uint64_t v = b->contentVersion;
    uint8_t *w = (uint8_t *)m1::cpuContents(b, true);
    CHECK(sto(b) != old && w == cont(b) && memcmp(w, data, 256) == 0 && b->contentVersion > v);
    gl::DeleteBuffers(1, &n);
    gpuCatchUp();
}

// Buffer kept alive by a VAO after its name is deleted still draws.
static void testDeletedButInVao() {
    GLuint vao;
    gl::GenVertexArrays(1, &vao);
    gl::BindVertexArray(vao);
    GLuint n = newBuffer(GL_ELEMENT_ARRAY_BUFFER);
    uint16_t idx[3] = {0, 1, 2};
    gl::BufferData(GL_ELEMENT_ARRAY_BUFFER, sizeof idx, idx, GL_STATIC_DRAW);
    std::shared_ptr<Buffer> keep = g.buffers.ref(n);
    gl::DeleteBuffers(1, &n);
    CHECK(keep->mtl != nil && m1::bufferForDraw(keep.get()) == keep->mtl);
    gl::BindVertexArray(0);
    gl::DeleteVertexArrays(1, &vao);
}

// ---- measurements ------------------------------------------------------------------------------------------------
static void bench() {
    printf("hot paths (ns per call, this machine):\n");
    GLuint n = newBuffer(GL_ARRAY_BUFFER);
    std::vector<uint8_t> data(14 * 1024, 1);
    gl::BufferData(GL_ARRAY_BUFFER, (GLsizeiptr)data.size(), data.data(), GL_DYNAMIC_DRAW);
    Buffer *b = buf(n);
    const int N = 200000;
    double t0 = nowNs();
    uintptr_t sink = 0;
    for (int i = 0; i < N; i++) sink += (uintptr_t)(__bridge void *)m1::bufferForDraw(b);
    double t1 = nowNs();
    printf("  bufferForDraw                         %7.1f\n", (t1 - t0) / N);

    t0 = nowNs();
    for (int i = 0; i < N; i++) sink += m1::scratch(256, 256).offset;
    t1 = nowNs();
    printf("  scratch(256, 256)                     %7.1f   (incl. chunk turnover every %zu calls)\n", (t1 - t0) / N, d::kScratchChunkSize / 256);
    gpuCatchUp();

    // glBufferData 14 KB on a buffer the open command buffer uses (orphaning, the 39-a-frame case)
    const int M = 20000;
    t0 = nowNs();
    for (int i = 0; i < M; i++) {
        usePending(b);
        gl::BufferData(GL_ARRAY_BUFFER, (GLsizeiptr)data.size(), data.data(), GL_DYNAMIC_DRAW);
        if ((i & 63) == 63) gpuCatchUp(); // a "frame"
    }
    t1 = nowNs();
    printf("  glBufferData 14 KB, pending (rename)  %7.1f   (includes the 14 KB memcpy and a commit every 64)\n", (t1 - t0) / M);
    gpuCatchUp();
    t0 = nowNs();
    for (int i = 0; i < M; i++) gl::BufferData(GL_ARRAY_BUFFER, (GLsizeiptr)data.size(), data.data(), GL_DYNAMIC_DRAW);
    t1 = nowNs();
    printf("  glBufferData 14 KB, idle (in place)   %7.1f\n", (t1 - t0) / M);

    // UBO::Update-sized sub-data while pending
    t0 = nowNs();
    for (int i = 0; i < M; i++) {
        usePending(b);
        gl::BufferSubData(GL_ARRAY_BUFFER, 64, 64, data.data());
        if ((i & 63) == 63) gpuCatchUp();
    }
    t1 = nowNs();
    printf("  glBufferSubData 64 B of 14 KB, pending %6.1f   (rename copies the other 14 KB)\n", (t1 - t0) / M);
    gpuCatchUp();

    // Mac Essentials chunk upload map
    t0 = nowNs();
    for (int i = 0; i < M; i++) {
        void *p = gl::MapBufferRange(GL_ARRAY_BUFFER, 0, 4096, GL_MAP_WRITE_BIT | GL_MAP_INVALIDATE_RANGE_BIT | GL_MAP_UNSYNCHRONIZED_BIT);
        sink += (uintptr_t)p;
        gl::UnmapBuffer(GL_ARRAY_BUFFER);
    }
    t1 = nowNs();
    printf("  map unsync + unmap (no copy)          %7.1f\n", (t1 - t0) / M);
    gl::DeleteBuffers(1, &n);

    // Shadows: a 4 MB u32 chunk index buffer, full build and a 1 KB partial update
    GLuint vao;
    gl::GenVertexArrays(1, &vao);
    gl::BindVertexArray(vao);
    GLuint e = newBuffer(GL_ELEMENT_ARRAY_BUFFER);
    std::vector<uint32_t> idx(1u << 20);
    for (size_t i = 0; i < idx.size(); i++) idx[i] = (uint32_t)i;
    idx.resize(idx.size() / 3 * 3);
    gl::BufferData(GL_ELEMENT_ARRAY_BUFFER, (GLsizeiptr)(idx.size() * 4), idx.data(), GL_STATIC_DRAW);
    Buffer *eb = buf(e);
    bool w;
    t0 = nowNs();
    m1::indexBufferForDraw(eb, GL_UNSIGNED_INT, GL_TRIANGLES, IndexOrder::LastVertexFirst, 0, &w);
    t1 = nowNs();
    printf("  shadow full build, 4 MB u32           %7.0f   (%.2f GB/s)\n", t1 - t0, idx.size() * 4 / (t1 - t0));
    gpuCatchUp();
    const int P = 2000;
    auto off = [&](int i) { return (GLintptr)(((size_t)i * 3000) % (idx.size() * 4 - 1200)) / 12 * 12; };
    // Source and shadow idle (the GPU finished the draws that used them).
    t0 = nowNs();
    for (int i = 0; i < P; i++) {
        gl::BufferSubData(GL_ELEMENT_ARRAY_BUFFER, off(i), 1200, idx.data());
        m1::indexBufferForDraw(eb, GL_UNSIGNED_INT, GL_TRIANGLES, IndexOrder::LastVertexFirst, 0, &w);
        eb->lastUseSerial = 0;
        if (i % 16 == 15) gpuCatchUp();
    }
    t1 = nowNs();
    printf("  1.2 KB sub-data + shadow update, idle %7.1f   (16 updates per commit+wait)\n", (t1 - t0) / P);
    // Unsynchronised map of 1.2 KB while the open command buffer reads the shadow (Mac Essentials uploads).
    t0 = nowNs();
    for (int i = 0; i < P; i++) {
        void *mp = gl::MapBufferRange(GL_ELEMENT_ARRAY_BUFFER, off(i), 1200, GL_MAP_WRITE_BIT | GL_MAP_INVALIDATE_RANGE_BIT | GL_MAP_UNSYNCHRONIZED_BIT);
        memcpy(mp, idx.data(), 1200);
        gl::UnmapBuffer(GL_ELEMENT_ARRAY_BUFFER);
        m1::indexBufferForDraw(eb, GL_UNSIGNED_INT, GL_TRIANGLES, IndexOrder::LastVertexFirst, 0, &w);
    }
    t1 = nowNs();
    printf("  1.2 KB unsync map + shadow, pending   %7.1f\n", (t1 - t0) / P);
    // Synchronised sub-data while both are pending: source and shadow are renamed (two 4 MB copies).
    const int Q = 200;
    t0 = nowNs();
    for (int i = 0; i < Q; i++) {
        usePending(eb);
        gl::BufferSubData(GL_ELEMENT_ARRAY_BUFFER, off(i), 1200, idx.data());
        m1::indexBufferForDraw(eb, GL_UNSIGNED_INT, GL_TRIANGLES, IndexOrder::LastVertexFirst, 0, &w);
        if (i % 16 == 15) gpuCatchUp();
    }
    t1 = nowNs();
    printf("  1.2 KB sub-data, 4 MB buffer pending  %7.1f   (source + shadow renamed)\n", (t1 - t0) / Q);
    gpuCatchUp();
    t0 = nowNs();
    for (int i = 0; i < N; i++) sink += (uintptr_t)(__bridge void *)m1::indexBufferForDraw(eb, GL_UNSIGNED_INT, GL_TRIANGLES, IndexOrder::LastVertexFirst, 0, &w);
    t1 = nowNs();
    printf("  indexBufferForDraw, shadow current    %7.1f\n", (t1 - t0) / N);
    gl::DeleteBuffers(1, &e);
    gl::BindVertexArray(0);
    gl::DeleteVertexArrays(1, &vao);
    gpuCatchUp();
    d::PoolStats ps = d::poolStats();
    printf("  pool: %zu free (%zu KB), %zu retired, hits %llu misses %llu; scratch chunks %zu in flight %zu free\n",
           ps.freeBuffers, ps.freeBytes / 1024, ps.retiredBuffers, (unsigned long long)ps.poolHits,
           (unsigned long long)ps.poolMisses, ps.scratchChunksInFlight, ps.scratchChunksFree);
    if (sink == 42) printf(" ");
}

// any-mod pass: glMapBuffer, glFlushMappedBufferRange, glCopyBufferSubData, the buffer
// getters; error choices as Apple's GL.
static void testAnyMod() {
    GLuint a = newBuffer(GL_ARRAY_BUFFER);
    uint8_t init[256];
    for (int i = 0; i < 256; i++) init[i] = (uint8_t)i;
    gl::BufferData(GL_ARRAY_BUFFER, 256, init, GL_DYNAMIC_DRAW);
    GLint v = -1;
    gl::GetBufferParameteriv(GL_ARRAY_BUFFER, GL_BUFFER_ACCESS, &v);
    CHECK(v == GL_READ_WRITE);
    usePending(buf(a)); // a pending GPU read: glMapBuffer must not hand out the storage it reads
    const Sto before = sto(buf(a));
    uint8_t *m = (uint8_t *)gl::MapBuffer(GL_ARRAY_BUFFER, GL_WRITE_ONLY);
    CHECK_ERR(GL_NO_ERROR);
    CHECK(m && m[10] == 10); // the whole buffer, contents kept
    CHECK(sto(buf(a)) != before);
    gl::GetBufferParameteriv(GL_ARRAY_BUFFER, GL_BUFFER_ACCESS, &v);
    CHECK(v == GL_WRITE_ONLY);
    gl::GetBufferParameteriv(GL_ARRAY_BUFFER, GL_BUFFER_ACCESS_FLAGS, &v);
    CHECK(v == GL_MAP_WRITE_BIT);
    gl::GetBufferParameteriv(GL_ARRAY_BUFFER, GL_BUFFER_MAPPED, &v);
    CHECK(v == GL_TRUE);
    void *ptr = nullptr;
    gl::GetBufferPointerv(GL_ARRAY_BUFFER, GL_BUFFER_MAP_POINTER, &ptr);
    CHECK(ptr == m);
    CHECK(gl::MapBuffer(GL_ARRAY_BUFFER, GL_READ_ONLY) == nullptr);
    CHECK_ERR(GL_INVALID_OPERATION);
    if (m) m[10] = 99;
    gl::FlushMappedBufferRange(GL_ARRAY_BUFFER, 0, 4);
    CHECK_ERR(GL_INVALID_OPERATION); // not mapped with FLUSH_EXPLICIT
    CHECK(gl::UnmapBuffer(GL_ARRAY_BUFFER) == GL_TRUE);
    uint8_t back[4];
    gl::GetBufferSubData(GL_ARRAY_BUFFER, 9, 3, back);
    CHECK(back[0] == 9 && back[1] == 99 && back[2] == 11);
    CHECK(gl::MapBuffer(GL_ARRAY_BUFFER, 0x1234) == nullptr);
    CHECK_ERR(GL_INVALID_ENUM);
    CHECK(gl::MapBuffer(0x1234, GL_READ_ONLY) == nullptr);
    CHECK_ERR(GL_INVALID_ENUM);

    // explicit flush
    m = (uint8_t *)gl::MapBufferRange(GL_ARRAY_BUFFER, 64, 64, GL_MAP_WRITE_BIT | GL_MAP_FLUSH_EXPLICIT_BIT);
    CHECK(m != nullptr);
    if (m) m[0] = 7;
    gl::FlushMappedBufferRange(GL_ARRAY_BUFFER, 0, 16);
    CHECK_ERR(GL_NO_ERROR);
    gl::FlushMappedBufferRange(GL_ARRAY_BUFFER, 60, 8);
    CHECK_ERR(GL_INVALID_VALUE); // outside the mapped range
    gl::FlushMappedBufferRange(GL_ARRAY_BUFFER, -1, 8);
    CHECK_ERR(GL_INVALID_VALUE);
    gl::UnmapBuffer(GL_ARRAY_BUFFER);
    gl::GetBufferSubData(GL_ARRAY_BUFFER, 64, 1, back);
    CHECK(back[0] == 7);

    // copies
    GLuint c = newBuffer(GL_COPY_WRITE_BUFFER);
    gl::BufferData(GL_COPY_WRITE_BUFFER, 128, nullptr, GL_STATIC_DRAW);
    gl::BindBuffer(GL_COPY_READ_BUFFER, a);
    usePending(buf(c));
    gl::CopyBufferSubData(GL_COPY_READ_BUFFER, GL_COPY_WRITE_BUFFER, 100, 8, 20);
    CHECK_ERR(GL_NO_ERROR);
    gl::GetBufferSubData(GL_COPY_WRITE_BUFFER, 8, 20, back);
    CHECK(back[0] == 100 && back[3] == 103);
    CHECK(buf(c)->contentVersion > 0);
    gl::CopyBufferSubData(GL_COPY_READ_BUFFER, GL_COPY_WRITE_BUFFER, 250, 0, 10);
    CHECK_ERR(GL_INVALID_VALUE); // past the source's end
    gl::CopyBufferSubData(GL_COPY_READ_BUFFER, GL_COPY_WRITE_BUFFER, 0, 120, 10);
    CHECK_ERR(GL_INVALID_VALUE); // past the destination's end
    gl::CopyBufferSubData(GL_COPY_READ_BUFFER, GL_COPY_WRITE_BUFFER, -1, 0, 10);
    CHECK_ERR(GL_INVALID_VALUE);
    gl::CopyBufferSubData(GL_COPY_READ_BUFFER, GL_COPY_READ_BUFFER, 0, 10, 20);
    CHECK_ERR(GL_INVALID_VALUE); // overlap in one buffer
    gl::CopyBufferSubData(GL_COPY_READ_BUFFER, GL_COPY_READ_BUFFER, 0, 20, 20);
    CHECK_ERR(GL_NO_ERROR); // adjacent ranges in one buffer
    gl::GetBufferSubData(GL_COPY_READ_BUFFER, 20, 2, back);
    CHECK(back[0] == 0 && back[1] == 1);
    gl::CopyBufferSubData(0x1234, GL_COPY_WRITE_BUFFER, 0, 0, 1);
    CHECK_ERR(GL_INVALID_ENUM);
    gl::MapBuffer(GL_COPY_WRITE_BUFFER, GL_READ_ONLY);
    gl::CopyBufferSubData(GL_COPY_READ_BUFFER, GL_COPY_WRITE_BUFFER, 0, 0, 1);
    CHECK_ERR(GL_INVALID_OPERATION); // mapped
    gl::UnmapBuffer(GL_COPY_WRITE_BUFFER);
    gl::BindBuffer(GL_COPY_READ_BUFFER, 0);
    gl::CopyBufferSubData(GL_COPY_READ_BUFFER, GL_COPY_WRITE_BUFFER, 0, 0, 1);
    CHECK_ERR(GL_INVALID_OPERATION); // nothing bound
    GLint64 sz = 0;
    gl::GetBufferParameteri64v(GL_COPY_WRITE_BUFFER, GL_BUFFER_SIZE, &sz);
    CHECK(sz == 128);
    GLuint del[2] = {a, c};
    gl::DeleteBuffers(2, del);
    gpuCatchUp();
    CHECK_ERR(GL_NO_ERROR);
}

// Crash 1 of 2026-12-21 ("Leave world"): a large buffer renamed through its spares and then deleted (no glBufferData
// first) left its History in the frame-end registry; onFrameEnded then walked freed memory.
static void testDeleteBufferWithHistory() {
    const size_t N = 300000;
    const size_t h0 = d::historyCount();
    std::vector<uint8_t> data(N, 7);
    GLuint names[8];
    for (GLuint &n : names) {
        n = newBuffer(GL_ARRAY_BUFFER);
        gl::BufferData(GL_ARRAY_BUFFER, (GLsizeiptr)N, data.data(), GL_DYNAMIC_DRAW);
        for (int f = 0; f < 3; f++) {
            usePending(buf(n));
            gl::BufferSubData(GL_ARRAY_BUFFER, 0, 4096, data.data()); // rename while the GPU may read it
            (void)cmd::current();
            cmd::commit();
        }
    }
    CHECK(d::historyCount() == h0 + 8);
    gl::DeleteBuffers(8, names); // world unload: deleted while frames are still in flight
    CHECK(d::historyCount() == h0);
    // The frame-end walk over the registry (it touches every History) must not reach the deleted ones.
    for (int f = 0; f < 300; f++) m1::onFrameEnded(nullptr);
    gpuCatchUp();
    for (int f = 0; f < 3; f++) m1::onFrameEnded(nullptr);
    CHECK_ERR(GL_NO_ERROR);
}

int main() {
    if (vsm_offscreen_attach(64, 64, 24, 8) != 0) {
        fprintf(stderr, "no offscreen context\n");
        return 1;
    }
    @autoreleasepool {
        testDataRoundTrip();
        testMapFlags();
        testOrphaning(16384);
        testOrphaning(262144);
        testSlabBlocks();
        testRenameSpares();
        testDeleteBufferWithHistory();
        testImmutableAndPersistent();
        testShadows();
        testScratch();
        testCpuContents();
        testDeletedButInVao();
        testAnyMod();
        CHECK(gl::GetError() == GL_NO_ERROR);
        if (getenv("VSM_M1_BENCH")) bench();
    }
    vsm_context_shutdown();
    printf("m1: %d checks, %d failures\n", gChecks, gFailures);
    return gFailures ? 1 : 0;
}
