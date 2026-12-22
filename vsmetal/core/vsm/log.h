// Logging, assertions, the per-call entry hook and the unimplemented-call reporter.
#pragma once
#include <stdint.h>
#include "vsm/gl.h"

namespace vsm {

enum LogLevel { LOG_ERROR = 0, LOG_WARN = 1, LOG_INFO = 2, LOG_DEBUG = 3 };
extern int gLogLevel;
void logf(int level, const char *fmt, ...) __attribute__((format(printf, 2, 3)));

#define VSM_LOG(level, ...)                                                                                          \
    do {                                                                                                             \
        if ((level) <= ::vsm::gLogLevel) ::vsm::logf((level), __VA_ARGS__);                                          \
    } while (0)
#define VSM_ERR(...) VSM_LOG(::vsm::LOG_ERROR, __VA_ARGS__)
#define VSM_WARN(...) VSM_LOG(::vsm::LOG_WARN, __VA_ARGS__)
#define VSM_INFO(...) VSM_LOG(::vsm::LOG_INFO, __VA_ARGS__)
#define VSM_DBG(...) VSM_LOG(::vsm::LOG_DEBUG, __VA_ARGS__)

// Logs at most once per call site. Use for "this GL feature is accepted but not reproduced" notes.
#define VSM_LOG_ONCE(level, ...)                                                                                     \
    do {                                                                                                             \
        static bool vsm_once_;                                                                                       \
        if (!vsm_once_) {                                                                                            \
            vsm_once_ = true;                                                                                        \
            VSM_LOG((level), __VA_ARGS__);                                                                           \
        }                                                                                                            \
    } while (0)

// Internal invariants. A failed assert is a backend bug, never a GL usage error (those go through setError).
// Debug builds (VSM_DEBUG) abort; release builds log once per site and continue.
void assertFailed(const char *expr, const char *file, int line);
#ifdef VSM_DEBUG
#define VSM_ASSERT(x) ((x) ? (void)0 : (::vsm::assertFailed(#x, __FILE__, __LINE__), __builtin_trap()))
#else
#define VSM_ASSERT(x)                                                                                                \
    do {                                                                                                             \
        if (__builtin_expect(!(x), 0)) {                                                                             \
            static bool vsm_once_;                                                                                   \
            if (!vsm_once_) {                                                                                        \
                vsm_once_ = true;                                                                                    \
                ::vsm::assertFailed(#x, __FILE__, __LINE__);                                                         \
            }                                                                                                        \
        }                                                                                                            \
    } while (0)
#endif

// GL errors: first error wins until glGetError reads it, as in GL. `what` is logged at debug level (warn level the
// first time each call site reports), so a wrong-usage report names the reason.
void setErrorSlow(GLenum error, const char *what);
// An expression of type void, so `return VSM_GL_ERROR(...);` works in entry points that return nothing.
#define VSM_GL_ERROR(error, what) ::vsm::setErrorSlow((error), (what))

// The entry gate of every exported GL function . One context, one thread: a GL call is executed
// only on the GL thread (the thread that called vsm_context_init, else the first caller) while the context is live.
// A call from any other thread, or after vsm_context_shutdown, does nothing and returns 0 (the game's own SIGTERM
// handler disposes its session from a signal thread while the main thread is still rendering; Apple's GL crashes
// there, the backend must not). The fast path is one system-register read, one load and one predictable branch:
// gEnterKey is the GL thread's TSD base while the context is live and no diagnostic is on, and 0 (never a TSD base)
// otherwise, so every call that is off-thread, after shutdown or under a diagnostic takes enterSlow.
extern uint32_t gDiag; // bit 0 count, bit 1 thread check (log off-thread calls), bit 2 trace
extern uintptr_t gEnterKey;
inline uintptr_t threadKey() {
    uintptr_t v;
    __asm__ volatile("mrs %0, tpidrro_el0" : "=r"(v));
    return v & ~(uintptr_t)7;
}
bool enterSlow(int entryPoint); // false: drop the call
void gateContextInit();         // the calling thread becomes the GL thread; calls are executed again
void gateContextShutdown();     // calls are dropped until the next vsm_context_init
bool onGLThread();              // exact check (pthread), for the vsm_* API functions
void gateRecompute();           // after gDiag changes
#define VSM_ENTER(ep)                                                                                                \
    do {                                                                                                             \
        if (__builtin_expect(::vsm::threadKey() != ::vsm::gEnterKey, 0) && !::vsm::enterSlow(ep)) return;            \
    } while (0)
#define VSM_ENTER_R(ep, dropped)                                                                                     \
    do {                                                                                                             \
        if (__builtin_expect(::vsm::threadKey() != ::vsm::gEnterKey, 0) && !::vsm::enterSlow(ep)) return (dropped);  \
    } while (0)

// Called by the weak stubs: logs the entry point's name the first time, counts every time. No GL error is set
// (a module that is not written yet should not make the game's own error checks fire).
void unimplemented(int entryPoint);

// For module code: a GL feature that is reachable but deliberately not supported (geometry shaders, SSBO path, ...).
// Logs once per call site with the given explanation and sets the GL error.
#define VSM_UNSUPPORTED(error, ...)                                                                                  \
    do {                                                                                                             \
        VSM_LOG_ONCE(::vsm::LOG_WARN, __VA_ARGS__);                                                                  \
        ::vsm::setErrorSlow((error), nullptr);                                                                       \
    } while (0)

} // namespace vsm
