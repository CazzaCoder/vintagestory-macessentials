// Logging, assertions, diagnostics counters, the unimplemented and unknown-call reporters.
#include <atomic>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <pthread.h>

#include "vsm/context.h"
#include "vsm/device.h"
#include "vsm/log.h"
#include "vsm_entrypoints.h"
#include "vsmetal.h"

namespace vsm {

int gLogLevel = LOG_WARN;
uint32_t gDiag = 0;
uintptr_t gEnterKey = 0;
VsmStats stats = {};

static std::mutex sLogMutex;
static FILE *sLogFile = nullptr;
static VsmLogCallback sLogCallback = nullptr;
static void *sLogUser = nullptr;
static uint64_t sCallCounts[EP_COUNT];
static bool sUnimplementedSeen[EP_COUNT];
static pthread_t sGLThread;
static std::atomic<bool> sHaveGLThread{false};
static std::atomic<bool> sShut{false};
static std::atomic<uint64_t> sDroppedOffThread{0}, sDroppedAfterShutdown{0};

static const char *const sUnknownNames[] = {
#include "unknown_names.inc"
};
static const int sUnknownCount = (int)(sizeof(sUnknownNames) / sizeof(sUnknownNames[0]));
static std::vector<bool> sUnknownSeen;

int unknownNameCount() { return sUnknownCount; }
const char *unknownName(int i) { return i >= 0 && i < sUnknownCount ? sUnknownNames[i] : "?"; }

__attribute__((constructor)) static void logInit() {
    if (const char *e = getenv("VSMETAL_LOG_LEVEL")) gLogLevel = atoi(e);
    if (const char *e = getenv("VSMETAL_LOG_FILE")) sLogFile = fopen(e, "a");
    if (const char *e = getenv("VSMETAL_COUNT")) { if (atoi(e)) gDiag |= 1; }
    if (const char *e = getenv("VSMETAL_THREADCHECK")) { if (atoi(e)) gDiag |= 2; }
    if (const char *e = getenv("VSMETAL_TRACE")) { if (atoi(e)) gDiag |= 4; }
}

void logf(int level, const char *fmt, ...) {
    char line[2048];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line, sizeof line, fmt, ap);
    va_end(ap);
    static const char *const tag[] = {"error", "warn", "info", "debug"};
    std::lock_guard<std::mutex> lock(sLogMutex);
    // stderr only when nobody else takes the line: with the seam's callback installed every line reached the game's
    // stderr twice.
    if (!sLogCallback) fprintf(stderr, "[vsmetal %s] %s\n", tag[level < 0 ? 0 : level > 3 ? 3 : level], line);
    if (sLogFile) {
        fprintf(sLogFile, "[%s] %s\n", tag[level < 0 ? 0 : level > 3 ? 3 : level], line);
        fflush(sLogFile);
    }
    if (sLogCallback) sLogCallback(level, line, sLogUser);
}

void assertFailed(const char *expr, const char *file, int line) {
    const char *base = strrchr(file, '/');
    logf(LOG_ERROR, "assertion failed: %s (%s:%d)", expr, base ? base + 1 : file, line);
}

static const char *errorName(GLenum e) {
    switch (e) {
    case GL_INVALID_ENUM: return "GL_INVALID_ENUM";
    case GL_INVALID_VALUE: return "GL_INVALID_VALUE";
    case GL_INVALID_OPERATION: return "GL_INVALID_OPERATION";
    case GL_OUT_OF_MEMORY: return "GL_OUT_OF_MEMORY";
    case GL_INVALID_FRAMEBUFFER_OPERATION: return "GL_INVALID_FRAMEBUFFER_OPERATION";
    default: return "GL error";
    }
}

void setErrorSlow(GLenum error, const char *what) {
    setError(error);
    stats.glErrors++;
    // The first few are worth seeing at the default level; after that only when debugging.
    int level = stats.glErrors <= 32 ? LOG_WARN : LOG_DEBUG;
    if (what) VSM_LOG(level, "%s: %s", errorName(error), what);
}

bool onGLThread() { return !sHaveGLThread.load(std::memory_order_acquire) || pthread_equal(sGLThread, pthread_self()); }

void gateRecompute() {
    // Only the GL thread may install its own key (threadKey() reads the calling thread's register).
    gEnterKey = (gDiag == 0 && !sShut.load() && sHaveGLThread.load() && pthread_equal(sGLThread, pthread_self())) ? threadKey() : 0;
}

void gateContextInit() {
    sGLThread = pthread_self();
    sHaveGLThread.store(true, std::memory_order_release);
    sShut.store(false);
    gateRecompute();
}

void gateContextShutdown() {
    sShut.store(true);
    gEnterKey = 0;
}

bool enterSlow(int ep) {
    if (!sHaveGLThread.load(std::memory_order_acquire)) {
        // GL calls before vsm_context_init (core's tests, tools): the first caller's thread is the GL thread.
        sGLThread = pthread_self();
        sHaveGLThread.store(true, std::memory_order_release);
    }
    if (!pthread_equal(sGLThread, pthread_self())) {
        // Do not touch the context. Only atomics and the (locked) logger from here.
        uint64_t n = sDroppedOffThread.fetch_add(1);
        if (n < 16) logf(LOG_ERROR, "%s called off the GL thread: ignored", gEntryPoints[ep].name);
        else if (n == 16) logf(LOG_ERROR, "more GL calls off the GL thread: ignored, no longer logged");
        return false;
    }
    if (sShut.load()) {
        uint64_t n = sDroppedAfterShutdown.fetch_add(1);
        if (n < 4) logf(LOG_WARN, "%s called after vsm_context_shutdown: ignored", gEntryPoints[ep].name);
        return false;
    }
    stats.glCallsOffMainThread = sDroppedOffThread.load();
    if (gDiag & 1) {
        sCallCounts[ep]++;
        stats.glCalls++;
    }
    if (gDiag & 4) logf(LOG_INFO, "call %s", gEntryPoints[ep].name);
    if (!gDiag) gateRecompute(); // on the GL thread with no diagnostic: install the fast-path key
    return true;
}

uint64_t droppedOffThread() { return sDroppedOffThread.load(); }
uint64_t droppedAfterShutdown() { return sDroppedAfterShutdown.load(); }

void unimplemented(int ep) {
    stats.unimplementedCalls++;
    if (!sUnimplementedSeen[ep]) {
        sUnimplementedSeen[ep] = true;
        logf(LOG_WARN, "%s is not implemented yet (module M%d); calls are ignored", gEntryPoints[ep].name, (int)gEntryPoints[ep].owner);
    }
}

} // namespace vsm

// Reached from the trampolines in core/gen/unknown_stubs.S.
extern "C" void vsm_unknown_called(uint32_t index) {
    using namespace vsm;
    stats.unimplementedCalls++;
    if (sUnknownSeen.empty()) sUnknownSeen.resize(sUnknownCount);
    if (index < (uint32_t)sUnknownCount && !sUnknownSeen[index]) {
        sUnknownSeen[index] = true;
        logf(LOG_ERROR, "%s was called but is outside the inventory of GL functions this backend implements "
                        "(phase0/inventory/gl-calls.csv); the call did nothing and returned 0", sUnknownNames[index]);
    }
    setError(GL_INVALID_OPERATION);
}

namespace vsm { namespace m4 { void setTrimVaryings(bool on); } } // modules.h (log.mm does not include it)

extern "C" {

void vsm_set_diagnostic(const char *what, int enabled) {
    if (!strcmp(what, "trim_varyings")) { vsm::m4::setTrimVaryings(enabled != 0); return; } // shader switch
    uint32_t bit = !strcmp(what, "count") ? 1 : !strcmp(what, "thread") ? 2 : !strcmp(what, "trace") ? 4 : 0;
    if (enabled) vsm::gDiag |= bit; else vsm::gDiag &= ~bit;
    if (vsm::gDiag) vsm::gEnterKey = 0; else vsm::gateRecompute();
}
void vsm_set_log_level(int level) { vsm::gLogLevel = level; }
void vsm_set_log_callback(VsmLogCallback cb, void *user) {
    std::lock_guard<std::mutex> lock(vsm::sLogMutex);
    vsm::sLogCallback = cb;
    vsm::sLogUser = user;
}
int vsm_get_call_counts(const char **names, uint64_t *counts, int max) {
    for (int i = 0; i < vsm::EP_COUNT && i < max; i++) {
        if (names) names[i] = vsm::gEntryPoints[i].name;
        if (counts) counts[i] = vsm::sCallCounts[i];
    }
    return vsm::EP_COUNT;
}
void vsm_reset_stats(void) {
    double gpu = vsm::stats.gpuSeconds; (void)gpu;
    memset(&vsm::stats, 0, sizeof vsm::stats);
    memset(vsm::sCallCounts, 0, sizeof vsm::sCallCounts);
}

} // extern "C"
