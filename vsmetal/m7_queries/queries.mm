// M7: occlusion queries (glBeginQuery / glEndQuery / glGetQueryObjectiv) on Metal visibility results.
//
// Design:
//   * Shared-storage visibility buffers ("chunks") of 8-byte slots. configurePass() attaches the current chunk to
//     EVERY render pass descriptor, so a query can begin in the middle of any pass.
//   * A "segment" is one slot written by one stretch of one pass. A segment is opened when a pass begins while an
//     occlusion query is active, when a query begins inside an open pass, and when the set of active occlusion
//     queries changes inside a pass (GL allows SAMPLES_PASSED and ANY_SAMPLES_PASSED to be active at once; Metal has
//     one visibility mode and offset per encoder, so both queries are credited with the same slots).
//   * A query's result is the sum of its segments' slots. It is available when the command buffer holding its last
//     segment has completed (cmd::completedSerial() >= that serial): the game polls availability and never waits.
//     GL_QUERY_RESULT on an unavailable query is GL's blocking path: end the pass, commit, wait.
//     (cmd::serial() is taken at glEndQuery, as the brief says; it is >= the last segment's serial.)
//   * Slots are reference counted (a segment can be shared) and go back to the free list only when the GPU is done
//     with them: when the result has been read, or (deleted / restarted query with work in flight) through
//     cmd::whenCompleted. A slot is zeroed when it is handed out again.
//
// M7 tracks the open pass itself from passBegan()/passEnded() (M3 calls both), so it never needs m3::openEncoder().
#include <limits.h>
#include <string.h>
#include <vector>

#include "vsm/modules.h"
#include "vsm_entrypoints.h"
#include "m7_queries/m7_internal.h"

namespace vsm {
namespace m7 {

namespace {

constexpr uint32_t kFirstChunkSlots = 4096;   // 32 KiB; the game uses one query and about two segments a frame
constexpr uint32_t kMinFreeAtPassStart = 64;  // a pass that starts with fewer free slots in the chunk gets a new chunk

struct SlotRef {
    uint32_t chunk;
    uint32_t slot;
};

struct Chunk {
    id<MTLBuffer> buffer = nil;
    uint64_t *cpu = nullptr;
    uint32_t capacity = 0;
    std::vector<uint32_t> freeSlots;  // LIFO
    std::vector<uint16_t> refs;       // per slot: segments x queries that still need it
};

struct QState {
    std::vector<SlotRef> segs;        // capacity is kept: no allocation per frame after the first use
    uint64_t lastSegSerial = 0;       // command buffer of the most recent segment
    uint64_t endSerial = 0;           // set at glEndQuery: the result exists once this command buffer completed
};

std::vector<Chunk> sChunks;
int sCurChunk = -1;                   // chunk attached to new pass descriptors
int sPassChunk = -1;                  // chunk attached to the pass being begun / open
id<MTLRenderCommandEncoder> sEnc = nil; // the open pass (between passBegan and passEnded)
bool sSegOpen = false;
SlotRef sSeg{};
Query *sActive[2] = {nullptr, nullptr}; // [0] GL_SAMPLES_PASSED, [1] GL_ANY_SAMPLES_PASSED
uint64_t sGeneration = 1;             // bumped by onContextReset: deferred releases from before are dropped

QState *stateOf(Query *q) {
    if (!q->priv) {
        q->priv = new QState();
        q->privFree = [](void *p) { delete (QState *)p; };
    }
    return (QState *)q->priv;
}

int newChunk(uint32_t capacity) {
    Chunk c;
    VSM_POOL {
        c.buffer = [dev.device newBufferWithLength:(NSUInteger)capacity * 8 options:MTLResourceStorageModeShared];
        c.buffer.label = @"vsm visibility results";
    }
    if (!c.buffer) return -1;
    c.cpu = (uint64_t *)cpuOf(c.buffer);
    c.capacity = capacity;
    c.freeSlots.reserve(capacity);
    for (uint32_t i = capacity; i-- > 0;) c.freeSlots.push_back(i);
    c.refs.assign(capacity, 0);
    memset(c.cpu, 0, (size_t)capacity * 8);
    sChunks.push_back(std::move(c));
    return (int)sChunks.size() - 1;
}

void releaseSlot(SlotRef r) {
    if (r.chunk >= sChunks.size()) return;
    Chunk &c = sChunks[r.chunk];
    VSM_ASSERT(c.refs[r.slot] > 0);
    if (c.refs[r.slot] > 0 && --c.refs[r.slot] == 0) c.freeSlots.push_back(r.slot);
}

// Gives the query's slots back: now if the GPU is done with them, otherwise once it is.
void releaseSegments(QState *s) {
    if (s->segs.empty()) return;
    if (cmd::completedSerial() >= s->lastSegSerial) {
        for (SlotRef r : s->segs) releaseSlot(r);
    } else {
        std::vector<SlotRef> later = s->segs; // rare path (delete or restart with work in flight)
        uint64_t gen = sGeneration;
        cmd::whenCompleted(s->lastSegSerial, ^{
            if (gen != sGeneration) return;
            for (SlotRef r : later) releaseSlot(r);
        });
    }
    s->segs.clear();
}

bool anyActive() { return sActive[0] || sActive[1]; }

void closeSegment(bool passStillOpen) {
    if (!sSegOpen) return;
    if (passStillOpen && sEnc) [sEnc setVisibilityResultMode:MTLVisibilityResultModeDisabled offset:0];
    sSegOpen = false;
}

void openSegment() {
    VSM_ASSERT(!sSegOpen);
    if (!sEnc || !anyActive()) return;
    if (sPassChunk < 0 || sPassChunk >= (int)sChunks.size()) {
        VSM_ASSERT(!"m7: pass began without configurePass");
        return;
    }
    Chunk &c = sChunks[sPassChunk];
    if (c.freeSlots.empty()) {
        // Only reachable with thousands of unread results inside one pass. The pass's descriptor names this chunk,
        // so nothing else can be used: the samples of this stretch are not counted.
        VSM_LOG_ONCE(LOG_ERROR, "m7: visibility result slots exhausted within one pass; an occlusion query result will be too low");
        return;
    }
    uint32_t slot = c.freeSlots.back();
    c.freeSlots.pop_back();
    c.cpu[slot] = 0;
    sSeg = SlotRef{(uint32_t)sPassChunk, slot};
    uint16_t refs = 0;
    uint64_t serial = cmd::serial();
    for (Query *q : sActive) {
        if (!q) continue;
        QState *s = stateOf(q);
        s->segs.push_back(sSeg);
        s->lastSegSerial = serial;
        refs++;
    }
    c.refs[slot] = refs;
    // Counting whenever GL_SAMPLES_PASSED is active (it needs the number);
    // boolean mode when only GL_ANY_SAMPLES_PASSED is.
    MTLVisibilityResultMode mode = sActive[0] ? MTLVisibilityResultModeCounting : MTLVisibilityResultModeBoolean;
    [sEnc setVisibilityResultMode:mode offset:(NSUInteger)slot * 8];
    sSegOpen = true;
}

// The set of active occlusion queries changed: inside an open pass, the current stretch ends and a new one begins.
void rearm() {
    closeSegment(true);
    openSegment();
}

uint64_t sumSlots(const QState *s) {
    uint64_t sum = 0;
    for (SlotRef r : s->segs)
        if (r.chunk < sChunks.size()) sum += sChunks[r.chunk].cpu[r.slot];
    return sum;
}

// Collects the result once the GPU is done (or unconditionally when `known_complete`).
bool harvest(Query *q, bool knownComplete) {
    if (q->resultAvailable) return true;
    QState *s = stateOf(q);
    if (!knownComplete && cmd::completedSerial() < s->endSerial) return false;
    uint64_t sum = sumSlots(s);
    q->result = q->target == GL_ANY_SAMPLES_PASSED ? (sum != 0 ? 1 : 0) : sum;
    q->resultAvailable = true;
    for (SlotRef r : s->segs) releaseSlot(r);
    s->segs.clear();
    return true;
}

int activeIndex(GLenum target) { return target == GL_SAMPLES_PASSED ? 0 : target == GL_ANY_SAMPLES_PASSED ? 1 : -1; }

} // namespace

// ---- interface used by M3 ---------------------------------------------------------------------------------------

void configurePass(MTLRenderPassDescriptor *desc) {
    if (!desc || !dev.device) return;
    if (sCurChunk < 0 || sChunks[sCurChunk].freeSlots.size() < kMinFreeAtPassStart) {
        uint32_t cap = sCurChunk < 0 ? kFirstChunkSlots : sChunks[sCurChunk].capacity * 2;
        // Reuse an older chunk that has room again before growing.
        int pick = -1;
        for (int i = 0; i < (int)sChunks.size(); i++)
            if (sChunks[i].freeSlots.size() >= kMinFreeAtPassStart) { pick = i; break; }
        if (pick < 0) pick = newChunk(cap);
        if (pick >= 0) sCurChunk = pick;
    }
    if (sCurChunk < 0) return;
    desc.visibilityResultBuffer = sChunks[sCurChunk].buffer;
    sPassChunk = sCurChunk;
}

void passBegan(id<MTLRenderCommandEncoder> enc) {
    sEnc = enc;
    sSegOpen = false;
    if (anyActive()) openSegment();
}

void passEnded() {
    closeSegment(false);
    sEnc = nil;
    sPassChunk = -1;
}

// ---- notifications ----------------------------------------------------------------------------------------------

void onQueryDeleted(Query *q) {
    if (!q) return;
    bool wasActive = false;
    for (int i = 0; i < 2; i++)
        if (sActive[i] == q) {
            sActive[i] = nullptr;
            wasActive = true;
        }
    if (wasActive) {
        int idx = queryTargetIndex(q->target);
        if (idx >= 0 && g.activeQuery[idx] == q->name) g.activeQuery[idx] = 0;
        q->active = false;
        if (sSegOpen) rearm();
    }
    if (q->priv) releaseSegments((QState *)q->priv);
}

void onContextReset() {
    sGeneration++;
    sChunks.clear();
    sCurChunk = sPassChunk = -1;
    sEnc = nil;
    sSegOpen = false;
    sActive[0] = sActive[1] = nullptr;
}

void onFrameEnded(Window *) {}

// ---- test and diagnostics hooks (m7_internal.h) -----------------------------------------------------------------

DebugCounts debugCounts() {
    DebugCounts d{};
    d.chunks = (int)sChunks.size();
    for (const Chunk &c : sChunks) {
        d.capacity += c.capacity;
        d.freeSlots += (uint32_t)c.freeSlots.size();
    }
    d.segmentOpen = sSegOpen;
    return d;
}

} // namespace m7

// ---- GL entry points ----------------------------------------------------------------------------------------------
namespace gl {

// GL_TIME_ELAPSED and GL_PRIMITIVES_GENERATED (any-mod pass): command-buffer GPU times cannot
// time an arbitrary stretch of GL calls and Metal has no primitive counter, so neither is measured. Apple's GL on this
// Mac accepts both and always answers 0 (probe/any1.out); this backend does the same, and glGetQueryiv reports
// GL_QUERY_COUNTER_BITS 0 for them, GL's way of saying the counter carries no information. Logged once.
static bool counterless(GLenum target) { return target == GL_TIME_ELAPSED || target == GL_PRIMITIVES_GENERATED || target == GL_TIMESTAMP; }

void BeginQuery(GLenum target, GLuint id) {
    int idx = queryTargetIndex(target);
    if (idx < 0) return VSM_GL_ERROR(GL_INVALID_ENUM, "glBeginQuery: unknown target");
    int act = m7::activeIndex(target);
    if (g.activeQuery[idx] != 0) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBeginQuery: a query is already active for this target");
    if (act < 0) {
        VSM_LOG_ONCE(LOG_WARN, "glBeginQuery(0x%x): GL_TIME_ELAPSED / GL_PRIMITIVES_GENERATED are accepted and always give 0 (as on Apple's GL); vsmetal has no such counter", target);
        if (id == 0) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBeginQuery: query name 0");
        Query *q = g.queries.getOrCreate(id);
        if (!q) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBeginQuery: not a name returned by glGenQueries");
        if (q->active) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBeginQuery: query is already active");
        if (q->target != 0 && q->target != target) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBeginQuery: query object has a different target");
        q->target = target;
        q->active = true;
        q->resultAvailable = false;
        q->result = 0;
        g.activeQuery[idx] = id;
        return;
    }
    if (id == 0) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBeginQuery: query name 0");
    Query *q = g.queries.getOrCreate(id);
    if (!q) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBeginQuery: not a name returned by glGenQueries");
    if (q->active) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBeginQuery: query is already active");
    if (q->target != 0 && q->target != target) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBeginQuery: query object has a different target");
    m7::QState *s = m7::stateOf(q);
    m7::releaseSegments(s); // a previous result nobody read is discarded, as in GL
    q->target = target;
    q->active = true;
    q->resultAvailable = false;
    q->result = 0;
    s->lastSegSerial = 0;
    s->endSerial = 0;
    g.activeQuery[idx] = id;
    m7::sActive[act] = q;
    if (m7::sEnc) m7::rearm();
}

void EndQuery(GLenum target) {
    int idx = queryTargetIndex(target);
    if (idx < 0) return VSM_GL_ERROR(GL_INVALID_ENUM, "glEndQuery: unknown target");
    int act = m7::activeIndex(target);
    if (g.activeQuery[idx] == 0) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glEndQuery: no query is active for this target");
    if (act < 0) { // counterless (see BeginQuery): the result, 0, is available at once
        Query *q = g.queries.get(g.activeQuery[idx]);
        g.activeQuery[idx] = 0;
        if (q) { q->active = false; q->resultAvailable = true; q->result = 0; }
        return;
    }
    Query *q = g.queries.get(g.activeQuery[idx]);
    g.activeQuery[idx] = 0;
    m7::sActive[act] = nullptr;
    if (m7::sEnc) m7::rearm();
    if (!q) return;
    q->active = false;
    m7::QState *s = m7::stateOf(q);
    // The result exists once the command buffer that is open now (or the next one, if none is open) has completed,
    // which is never earlier than the last segment's. A query with no pass at all thus becomes available after the
    // next command buffer completes, as GL's does after the next flush, rather than at once.
    s->endSerial = cmd::serial();
}

void GetQueryObjectiv(GLuint id, GLenum pname, GLint *params) {
    Query *q = g.queries.get(id);
    if (!q || q->target == 0) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetQueryObjectiv: not a query object");
    if (q->active) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetQueryObjectiv: query is active");
    if (!params) return;
    if (counterless(q->target)) {
        if (pname == GL_QUERY_RESULT_AVAILABLE) { *params = GL_TRUE; return; }
        if (pname == GL_QUERY_RESULT) { *params = 0; return; }
    }
    switch (pname) {
    case GL_QUERY_RESULT_AVAILABLE:
        *params = m7::harvest(q, false) ? GL_TRUE : GL_FALSE;
        return;
    case GL_QUERY_RESULT:
        if (!m7::harvest(q, false)) {
            // GL blocks here. The game never gets here (it polls availability first).
            m7::QState *s = m7::stateOf(q);
            if (cmd::isOpen() && s->endSerial >= cmd::serial()) {
                m3::endPass(m3::EndReason::Readback);
                cmd::commit(cmd::Wait::UntilCompleted);
            } else {
                cmd::waitForCommitted();
                stats.syncReadbacks++;
            }
            m7::harvest(q, true);
        }
        *params = q->result > (uint64_t)INT_MAX ? INT_MAX : (GLint)q->result;
        return;
    default:
        return VSM_GL_ERROR(GL_INVALID_ENUM, "glGetQueryObjectiv: unknown pname");
    }
}


// ---- any-mod pass: the other result types and glQueryCounter ---------------------------------------------------------
// One getter for all four types: GL_QUERY_RESULT_AVAILABLE as 0/1, GL_QUERY_RESULT as the 64-bit count (the 32-bit
// forms saturate, as glGetQueryObjectiv does).
static bool queryResult64(GLuint id, GLenum pname, uint64_t *out, const char *fn) {
    if (pname != GL_QUERY_RESULT && pname != GL_QUERY_RESULT_AVAILABLE) { VSM_GL_ERROR(GL_INVALID_ENUM, "glGetQueryObject*: unknown pname"); return false; }
    Query *q = g.queries.get(id);
    if (!q || q->target == 0) { VSM_GL_ERROR(GL_INVALID_OPERATION, fn); return false; } // Apple: never begun is an error too
    if (q->active) { VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetQueryObject*: query is active"); return false; }
    if (counterless(q->target)) { *out = pname == GL_QUERY_RESULT_AVAILABLE ? 1 : 0; return true; }
    GLint avail = 0;
    GetQueryObjectiv(id, GL_QUERY_RESULT_AVAILABLE, &avail);
    if (pname == GL_QUERY_RESULT_AVAILABLE) { *out = avail ? 1 : 0; return true; }
    GLint r32 = 0;
    GetQueryObjectiv(id, GL_QUERY_RESULT, &r32); // waits if needed, harvests q->result
    *out = q->result;
    return true;
}

void GetQueryObjectuiv(GLuint id, GLenum pname, GLuint *params) {
    uint64_t v;
    if (params && queryResult64(id, pname, &v, "glGetQueryObjectuiv: not a query object")) *params = v > 0xFFFFFFFFull ? 0xFFFFFFFFu : (GLuint)v;
}
void GetQueryObjecti64v(GLuint id, GLenum pname, GLint64 *params) {
    uint64_t v;
    if (params && queryResult64(id, pname, &v, "glGetQueryObjecti64v: not a query object")) *params = (GLint64)v;
}
void GetQueryObjectui64v(GLuint id, GLenum pname, GLuint64 *params) {
    uint64_t v;
    if (params && queryResult64(id, pname, &v, "glGetQueryObjectui64v: not a query object")) *params = v;
}

void QueryCounter(GLuint id, GLenum target) {
    if (target != GL_TIMESTAMP) return VSM_GL_ERROR(GL_INVALID_ENUM, "glQueryCounter: target must be GL_TIMESTAMP");
    Query *q = g.queries.getOrCreate(id);
    if (!q) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glQueryCounter: not a name returned by glGenQueries");
    if (q->active) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glQueryCounter: query is active");
    if (q->target == GL_SAMPLES_PASSED || q->target == GL_ANY_SAMPLES_PASSED)
        return VSM_GL_ERROR(GL_INVALID_OPERATION, "glQueryCounter: the query object is an occlusion query");
    // Apple lets a query that was a GL_TIME_ELAPSED query become a timestamp (probe). The value is 0, as Apple's
    // (GL_TIMESTAMP reads 0 there too); see counterless().
    VSM_LOG_ONCE(LOG_WARN, "glQueryCounter(GL_TIMESTAMP): accepted and always 0 (as on Apple's GL); vsmetal exposes no GPU clock");
    q->target = GL_TIMESTAMP;
    q->resultAvailable = true;
    q->result = 0;
}

} // namespace gl
} // namespace vsm
