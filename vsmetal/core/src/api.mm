// The exported non-GL API (vsmetal.h): lifetime, the resolver, windows, statistics. Window functions do the
// bookkeeping here and hand the Metal work to M8 / M3 through vsm/modules.h.
#include <cstdlib>
#include <cstring>

#include "vsm/modules.h"
#include "vsm_entrypoints.h"
#include "vsmetal.h"
#include "m1_buffers/m1_internal.h" // VSMETAL_LIVE diagnostic only

namespace vsm {
bool createDevice();
namespace cmd { void reset(); }
int unknownNameCount();
const char *unknownName(int i);

static bool sInitialised = false;

// VSMETAL_LIVE=<frames> (diagnostic): every <frames> swaps, log the live GL objects, M1's storage and the Metal
// device's allocated bytes, to see whether a world unload gives everything back.
static const uint64_t sLiveEvery = getenv("VSMETAL_LIVE") ? strtoull(getenv("VSMETAL_LIVE"), nullptr, 10) : 0;
template <class T> static size_t liveCount(const NameTable<T> &t) {
    size_t n = 0;
    for (const auto &p : t.items) n += p != nullptr;
    return n;
}
static void logLive() {
    const m1::detail::PoolStats p = m1::detail::poolStats();
    VSM_LOG(LOG_WARN, "LIVE frame %llu: buffers %zu, textures %zu, programs %zu, shaders %zu, VAOs %zu, FBOs %zu, renderbuffers %zu, "
            "queries %zu | M1 slabs %zu, free blocks %zu, retired blocks %zu, pool free %zu (%zu MB), retired %zu, spares %zu | "
            "Metal allocated %.1f MB",
            (unsigned long long)stats.frames, liveCount(g.buffers), liveCount(g.textures), liveCount(g.programs), liveCount(g.shaders),
            liveCount(g.vertexArrays), liveCount(g.framebuffers), liveCount(g.renderbuffers), liveCount(g.queries), p.slabCount,
            p.freeBlocks, p.retiredBlocks, p.freeBuffers, p.freeBytes >> 20, p.retiredBuffers, p.spareBuffers,
            (double)dev.device.currentAllocatedSize / 1048576.0);
}

static Window *findWindow(void *glfwWindow) {
    if (!glfwWindow) return g.current;
    for (auto &w : g.windows)
        if (w->glfwWindow == glfwWindow) return w.get();
    return nullptr;
}

// Per-context state (Apple's GL gives every context its own state over shared objects; vsimgui's platform windows
// rely on it): the leaving window keeps its ContextState, the arriving one gets its own back. A window made current for
// the first time starts from GL's defaults with viewport and scissor = its size, except the very first window of the
// context, which adopts whatever was set before it (the replayer and the tests set state before attaching).
static void loadState(Window *w) {
    if (w->state) {
        static_cast<ContextState &>(g) = *w->state;
        w->state.reset();
        // Raw pointers in the state: re-resolve them, the objects may have gone while this window was not current.
        g.programPtr = g.program ? g.programs.get(g.program) : nullptr;
        if (g.program && !g.programPtr) g.program = 0;
        g.vertexArrayPtr = g.vertexArray ? g.vertexArrays.get(g.vertexArray) : nullptr;
        if (!g.vertexArrayPtr) {
            g.vertexArray = 0;
            g.vertexArrayPtr = &g.defaultVertexArray;
        }
        return;
    }
    if (g.anyWindowCurrent) {
        static_cast<ContextState &>(g) = ContextState();
        g.vertexArrayPtr = &g.defaultVertexArray;
    }
    g.viewport[0] = g.viewport[1] = g.scissor[0] = g.scissor[1] = 0;
    g.viewport[2] = g.scissor[2] = w->fbWidth;
    g.viewport[3] = g.scissor[3] = w->fbHeight;
}

static void makeCurrent(Window *w) {
    if (g.current == w) return;
    // Framebuffer 0 means a different set of textures from now on: no pass may straddle the switch.
    m3::endPass(m3::EndReason::Other);
    if (g.current) g.current->state.reset(new ContextState(static_cast<const ContextState &>(g)));
    g.current = w;
    if (w) {
        loadState(w);
        g.anyWindowCurrent = true;
        stats.contextSwitches++;
    }
    // Everything the modules derived from the state may be stale.
    g.dirty = DIRTY_EVERYTHING;
}

static Window *newWindow() {
    g.windows.emplace_back(new Window());
    Window *w = g.windows.back().get();
    w->fb0.isDefault = true;
    w->fb0.drawBuffers[0] = GL_BACK;
    w->fb0.readBuffer = GL_BACK;
    return w;
}

static void removeWindow(Window *w) {
    if (g.current == w) makeCurrent(nullptr);
    for (size_t i = 0; i < g.windows.size(); i++)
        if (g.windows[i].get() == w) {
            g.windows.erase(g.windows.begin() + (long)i);
            break;
        }
}

} // namespace vsm

using namespace vsm;

extern "C" {
extern const char vsm_unknown_stub_base[]; // core/gen/unknown_stubs.S: 8 bytes per name

int vsm_api_version(void) { return VSM_API_VERSION; }

int vsm_enabled(void) {
    const char *e = getenv("VSMETAL_DISABLE");
    if (e && strcmp(e, "0") != 0 && *e) return 0;
    return createDevice() ? 1 : 0;
}

int vsm_context_init(void) {
    if (sInitialised) return 0;
    if (!vsm_enabled()) return -1;
    resetContext();
    sInitialised = true;
    gateContextInit();
    VSM_INFO("initialised (api %d, %d entry points)", VSM_API_VERSION, (int)EP_COUNT);
    return 0;
}

// Off the GL thread the vsm_* window functions do nothing (CRASH 2026-12-21: the game's SIGTERM handler runs its exit
// on a signal thread while the main thread renders; tearing the context down under it is a use-after-free).
static bool apiOnGLThread(const char *what) {
    if (onGLThread()) return true;
    VSM_LOG_ONCE(LOG_ERROR, "%s called off the GL thread: ignored", what);
    return false;
}

void vsm_context_shutdown(void) {
    if (!sInitialised) return;
    if (!apiOnGLThread("vsm_context_shutdown")) return;
    gateContextShutdown();
    m3::endPass(m3::EndReason::Other);
    cmd::reset();
    for (auto &w : g.windows) m8::detach(w.get());
    resetContext();
    sInitialised = false;
}

void *vsm_get_proc_address(const char *glName) {
    if (!glName) return nullptr;
    int lo = 0, hi = EP_COUNT - 1;
    while (lo <= hi) {
        int mid = (lo + hi) / 2, c = strcmp(glName, gEntryPoints[mid].name);
        if (c == 0) return gEntryPoints[mid].address;
        if (c < 0) hi = mid - 1; else lo = mid + 1;
    }
    for (int i = 0; i < gEntryPointAliasCount; i++)
        if (!strcmp(glName, gEntryPointAliases[i].alias)) return gEntryPoints[gEntryPointAliases[i].target].address;
    lo = 0; hi = unknownNameCount() - 1;
    while (lo <= hi) {
        int mid = (lo + hi) / 2, c = strcmp(glName, unknownName(mid));
        if (c == 0) return (void *)(vsm_unknown_stub_base + 8 * mid);
        if (c < 0) hi = mid - 1; else lo = mid + 1;
    }
    return nullptr;
}

// ---- windows ----------------------------------------------------------------------------------------------------

int vsm_window_attach(const VsmWindowDesc *desc) {
    if (!apiOnGLThread("vsm_window_attach")) return -1;
    if (!desc || vsm_context_init() != 0) return -1;
    if (findWindow(desc->glfwWindow) && desc->glfwWindow) return 0;
    Window *w = newWindow();
    w->glfwWindow = desc->glfwWindow;
    w->nsWindow = (__bridge NSWindow *)desc->nsWindow;
    w->nsView = (__bridge NSView *)desc->nsView;
    w->nsglContext = desc->nsglContext;
    if (desc->depthBits > 0) w->depthBits = desc->depthBits;
    w->stencilBits = desc->stencilBits >= 0 ? desc->stencilBits : 8;
    if (m8::attach(w, desc) != 0) {
        removeWindow(w);
        return -1;
    }
    m3::ensureDefaultFramebuffer(w);
    if (!g.current) makeCurrent(w);
    return 0;
}

void vsm_window_detach(void *glfwWindow) {
    if (!apiOnGLThread("vsm_window_detach")) return;
    Window *w = findWindow(glfwWindow);
    if (!w) return;
    if (g.current == w) m3::endPass(m3::EndReason::Other);
    m8::detach(w);
    removeWindow(w);
}

void vsm_make_current(void *glfwWindow) {
    if (!apiOnGLThread("vsm_make_current")) return;
    if (!glfwWindow) return makeCurrent(nullptr);
    Window *w = findWindow(glfwWindow);
    if (!w) {
        VSM_LOG_ONCE(LOG_ERROR, "vsm_make_current: window %p was never attached", glfwWindow);
        return;
    }
    makeCurrent(w);
}

void *vsm_get_current(void) { return g.current ? g.current->glfwWindow : nullptr; }

void vsm_swap_buffers(void *glfwWindow) {
    if (!apiOnGLThread("vsm_swap_buffers")) return;
    Window *w = findWindow(glfwWindow);
    if (!w) return;
    VSM_POOL {
        m3::endPass(m3::EndReason::Present);
        m3::flushPendingClears(&w->fb0);
        m8::present(w); // commits the frame command buffer
        stats.frames++;
        hooks::frameEnded(w);
        if (sLiveEvery && stats.frames % sLiveEvery == 0) logLive();
    }
}

void vsm_set_swap_interval(int interval) {
    if (g.current) m8::setSwapInterval(g.current, interval);
}

void vsm_window_set_swap_interval(void *glfwWindow, int interval) {
    if (Window *w = findWindow(glfwWindow)) m8::setSwapInterval(w, interval);
}

int vsm_window_get_framebuffer_size(void *glfwWindow, int32_t *width, int32_t *height, double *contentsScale) {
    Window *w = findWindow(glfwWindow);
    if (!w) return -1;
    m8::framebufferSize(w, width, height, contentsScale);
    return 0;
}

void vsm_set_colorspace(const char *mode) { m8::setColorspace(mode); }

int vsm_copy_present_intervals(double *out, int max) { return out && max > 0 ? m8::copyPresentIntervals(out, max) : 0; }

void vsm_window_set_backing_scale(void *glfwWindow, double scale) {
    if (Window *w = findWindow(glfwWindow)) m8::setBackingScale(w, scale);
}

int vsm_offscreen_attach(int width, int height, int depthBits, int stencilBits) {
    if (width <= 0 || height <= 0 || vsm_context_init() != 0) return -1;
    Window *w = newWindow();
    w->offscreen = true;
    w->glfwWindow = w; // any unique non-null handle
    w->fbWidth = width;
    w->fbHeight = height;
    if (depthBits > 0) w->depthBits = depthBits;
    w->stencilBits = stencilBits >= 0 ? stencilBits : 8;
    if (m8::attach(w, nullptr) != 0) {
        removeWindow(w);
        return -1;
    }
    m3::ensureDefaultFramebuffer(w);
    makeCurrent(w);
    return 0;
}

void vsm_offscreen_resize(int width, int height) {
    Window *w = g.current;
    if (!w || !w->offscreen || width <= 0 || height <= 0 || (w->fbWidth == width && w->fbHeight == height)) return;
    m3::endPass(m3::EndReason::Other);
    w->fbWidth = width;
    w->fbHeight = height;
    hooks::windowResized(w);
    g.dirty |= DIRTY_FRAMEBUFFER;
}

void vsm_set_shader_cache_dir(const char *path) { m4::setCacheDirectory(path); }

void vsm_get_stats(VsmStats *out) {
    if (out) *out = stats;
}

} // extern "C"

// ---- replayer backend ------------------------------------------------------------
// The struct layouts below are those of a GL call replayer used in development (not in this repository).
extern "C" {
typedef struct VSRContextInfo {
    int fb_width, fb_height;
    int red, green, blue, alpha;
    int depth, stencil;
    int srgb;
    int samples;
} VSRContextInfo;
typedef struct VSRBackend {
    const char *name;
    int (*init)(const VSRContextInfo *info);
    void (*resize)(int width, int height);
    void *(*get_proc)(const char *gl_name);
    void (*swap)(void);
    int (*read_default)(int width, int height, uint8_t *rgba);
    void (*shutdown)(void);
} VSRBackend;

static int vsrInit(const VSRContextInfo *info) {
    if (info->srgb || info->samples > 1) VSM_WARN("replay: the trace's default framebuffer is sRGB or multisampled, which this backend does not model");
    return vsm_offscreen_attach(info->fb_width, info->fb_height, info->depth, info->stencil);
}
static void vsrSwap(void) { vsm_swap_buffers(nullptr); }
static int vsrReadDefault(int width, int height, uint8_t *rgba) {
    if (!g.current) return -1;
    return m7::readDefaultFramebuffer(g.current, width, height, rgba);
}

VSM_EXPORT const VSRBackend *vsr_backend(void) {
    static const VSRBackend backend = {"vsmetal", vsrInit, vsm_offscreen_resize, vsm_get_proc_address, vsrSwap, vsrReadDefault, vsm_context_shutdown};
    return &backend;
}
} // extern "C"
