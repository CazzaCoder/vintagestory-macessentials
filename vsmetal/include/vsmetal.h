// libvsmetal: the public C API (everything that is not a GL entry point).
//
// The GL entry points are exported as vsm_<GL name> (vsm_glBindBuffer, ...) with the exact OpenGL prototypes and are
// normally reached through vsm_get_proc_address. This header is what the Mac Essentials boot layer (the "seam")
// and test tools call. All functions are main-thread only unless they say otherwise.
#ifndef VSMETAL_H
#define VSMETAL_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define VSM_EXPORT __attribute__((visibility("default")))
#define VSM_API_VERSION 2   // 2 (2026-12-20): vsm_set_shader_cache_dir; the settled window API (see below)

// ---- lifetime ---------------------------------------------------------------------------------------------------

// Returns VSM_API_VERSION of the loaded dylib.
VSM_EXPORT int vsm_api_version(void);

// Kill switch. Returns 0 when the backend must not be used for this run: the environment variable VSMETAL_DISABLE
// is set to anything but "0", or no Metal device exists. The seam calls this before redirecting anything; when it
// returns 0 the seam leaves OpenTK pointing at Apple's OpenGL. There is no mixing of GL and Metal within one run.
VSM_EXPORT int vsm_enabled(void);

// Creates the device, the command queue and the GL context state (a fresh OpenGL 4.1 core context). Idempotent.
// (Named vsm_context_* because the shader translator library linked into this dylib exports vsm_init/vsm_shutdown.)
// Returns 0 on success.
VSM_EXPORT int vsm_context_init(void);
VSM_EXPORT void vsm_context_shutdown(void);

// ---- identity (what glGetString and the limits report) ----------------------------------------------------------

// The policy is "report what Apple's OpenGL reports on this machine". The seam reads the real strings from the GL
// context GLFW created (before redirecting) and passes them here; without that, built-in defaults for an Apple
// silicon Mac are used. Keys: "vendor", "renderer", "version", "glsl_version", "extensions" (space separated).
// Call before the game's first GL call. Returns 0 on success, -1 for an unknown key.
VSM_EXPORT int vsm_set_identity_string(const char *key, const char *value);
// Integer answers for glGetIntegerv/glGetFloatv limits, keyed by the GL enum value (for example 0x0D33 for
// GL_MAX_TEXTURE_SIZE). Lets the seam copy Apple's limits. Returns 0 on success, -1 if core does not serve that pname.
VSM_EXPORT int vsm_set_limit(uint32_t pname, double value);

// ---- shader cache -----------------------------------------------------------------------------------------------

// Where translated shaders are cached on disk (one subdirectory per backend build and OS build is made inside it).
// path = a directory: use it (created if missing); "" = no disk cache; NULL = the default ($VSMETAL_SHADER_CACHE if
// set, else ~/Library/Caches/vsmetal/shaders). Call before the game's first glCompileShader (a later call applies
// from the next compile or link on). The seam should pass a folder inside the mod's data directory.
VSM_EXPORT void vsm_set_shader_cache_dir(const char *path);

// ---- binding ----------------------------------------------------------------------------------------------------

// The resolver the seam installs in place of glfwGetProcAddress.
//   an inventory entry point            -> its implementation
//   any other name OpenTK's GL tables ask for -> a trampoline that logs that name once, sets GL_INVALID_OPERATION
//                                          and returns 0
//   anything else                       -> NULL (as Apple's GL answers for a function it does not have)
VSM_EXPORT void *vsm_get_proc_address(const char *glName);

// ---- windows and presentation (implemented by module M8; core provides fail-safe defaults) -----------------------
// Settled 2026-12-20 against the present spike: windows are named by
// the GLFWwindow* the seam already has (so the GLFW.MakeContextCurrent / GetCurrentContext / SwapBuffers guards map
// one to one), the window is described by a struct, and the spike's layer and context modes are fixed decisions,
// not parameters: the layer REPLACES the view's layer (layer-hosting), GLFW creates NO GL context (GLFW_NO_API, so
// nsglContext is NULL; a non-NULL one is detached with clearDrawable), framebuffer 0 is an offscreen texture copied
// to the drawable with the one Y flip. Spike -> here: vsm_init -> vsm_context_init; vsm_surface_create ->
// vsm_window_attach; vsm_surface_destroy -> vsm_window_detach; vsm_set_swap_interval(surface, n) ->
// vsm_window_set_swap_interval(glfwWindow, n); vsm_surface_get_size -> vsm_window_get_framebuffer_size;
// vsm_set_colorspace and vsm_copy_present_intervals unchanged; spike-only and test-support functions dropped.

typedef struct VsmWindowDesc {
    void *nsWindow;      // NSWindow*
    void *nsView;        // GLFW's content view (glfwGetCocoaView / contentView)
    void *nsglContext;   // NSOpenGLContext* GLFW created, or NULL (GLFW_NO_API)
    void *glfwWindow;    // GLFWwindow*: the handle glfwMakeContextCurrent / glfwSwapBuffers will be called with
    int32_t depthBits, stencilBits; // of the default framebuffer the game asked for (24 / 8 unless it says otherwise)
} VsmWindowDesc;

// Registers a window: creates its default framebuffer (GL framebuffer 0) and its CAMetalLayer. The first window
// attached becomes current. Returns 0 on success.
VSM_EXPORT int vsm_window_attach(const VsmWindowDesc *desc);
VSM_EXPORT void vsm_window_detach(void *glfwWindow);
// glfwMakeContextCurrent(window) / glfwGetCurrentContext(). Each window has its own context-local GL state (viewport,
// enables, bindings ...) over shared objects, as on Apple's GL: switching saves the old window's and restores the new
// one's; a window made current for the first time starts from GL's defaults with viewport = its size. NULL makes no
// window current (vsm_get_current then answers NULL; GL calls until the next make_current are dropped with the state).
VSM_EXPORT void vsm_make_current(void *glfwWindow);
VSM_EXPORT void *vsm_get_current(void);
// glfwSwapBuffers(window): present that window's framebuffer 0.
VSM_EXPORT void vsm_swap_buffers(void *glfwWindow);
// glfwSwapInterval(interval) for the current window.
VSM_EXPORT void vsm_set_swap_interval(int interval);
// OpenTK's per-context SwapInterval (NativeWindow.VSync): the given window, current or not. NULL = the current one.
VSM_EXPORT void vsm_window_set_swap_interval(void *glfwWindow, int interval);
// The size of the window's framebuffer 0 in pixels and its layer's contentsScale, after syncing fb0 with the view
// (main thread). The seam answers glfwGetFramebufferSize and the framebuffer-size callback from this, always: GLFW
// computes its answer from the view at call time while fb0 follows at the next present, and with a CAMetalLayer GLFW
// keeps reporting the full backing size whatever Mac Essentials' Retina switch says (present spike section 9).
// Returns 0 on success, -1 for an unknown window.
VSM_EXPORT int vsm_window_get_framebuffer_size(void *glfwWindow, int32_t *width, int32_t *height, double *contentsScale);
// How the layers' pixels are interpreted; call before the first window. "window" (default): each layer is tagged with
// its window's colour space, so nothing is converted and the picture is the one Apple's GL puts on screen;
// "untagged": never set (the system then treats the content as sRGB, visibly desaturated on a P3 panel); anything
// else is a CGColorSpace name such as "kCGColorSpaceSRGB".
VSM_EXPORT void vsm_set_colorspace(const char *mode);
// Pacing diagnostics: on-glass intervals between consecutive presented drawables (seconds, MTLDrawable
// presentedTime), newest last, all windows. Returns the number copied (at most max).
VSM_EXPORT int vsm_copy_present_intervals(double *out, int max);
// Retina switch: what Mac Essentials does today with wantsBestResolutionOpenGLSurface. scale <= 0 = follow the screen.
VSM_EXPORT void vsm_window_set_backing_scale(void *glfwWindow, double scale);

// Test and replay use: a window-less context whose framebuffer 0 is width x height pixels. Returns 0 on success.
VSM_EXPORT int vsm_offscreen_attach(int width, int height, int depthBits, int stencilBits);
VSM_EXPORT void vsm_offscreen_resize(int width, int height);

// ---- statistics and diagnostics ---------------------------------------------------------------------------------

typedef struct VsmStats {
    uint64_t frames;                 // swaps of any window
    uint64_t glCalls;                // counted only while call counting is on
    uint64_t glCallsOffMainThread;   // counted only while thread checking is on
    uint64_t unimplementedCalls;     // calls that reached a weak stub or an unknown-name trampoline
    uint64_t glErrors;               // errors recorded with setError
    uint64_t commandBuffers, renderPasses, draws, subDraws;
    uint64_t pipelineStatesCreated, pipelineLookups;
    uint64_t bufferRenames, bufferBytesUploaded, textureBytesUploaded;
    uint64_t syncReadbacks;          // ReadPixels / GetTexImage style waits
    uint64_t shaderTranslations, shaderCacheHits;
    double gpuSeconds;               // sum over completed command buffers
    double nextDrawableSeconds;
    // Added 2026-12-20 (API version 2 still: appended, the seam's copy of the struct is updated with it).
    uint64_t presented;              // drawables presented (all windows)
    uint64_t nilDrawables;           // nextDrawable returned nil (frame not shown)
    uint64_t occludedSkips;          // swaps of an occluded window (no drawable asked for)
    uint64_t contextSwitches;        // vsm_make_current to another window (each swaps the per-window GL state)
} VsmStats;
// Any thread. Copies the counters.
VSM_EXPORT void vsm_get_stats(VsmStats *out);
VSM_EXPORT void vsm_reset_stats(void);

// Per-entry-point call counts since the last reset (only while counting is on). Returns the number of entry points;
// names[i] and counts[i] are filled for i < min(max, that number). Either array may be NULL.
VSM_EXPORT int vsm_get_call_counts(const char **names, uint64_t *counts, int max);

// Diagnostics switches. Each costs one predictable branch per GL call when off.
//   "count"   count calls per entry point           (env VSMETAL_COUNT=1)
//   "thread"  check every call is on the main thread (env VSMETAL_THREADCHECK=1)
//   "trace"   log every call's name                  (env VSMETAL_TRACE=1; very slow)
//   "trim_varyings"  vertex-output trim, on by default (env VSMETAL_TRIM_VARYINGS=0 turns it off); a shader
//            switch, not a diagnostic: it applies to programs linked after the call
VSM_EXPORT void vsm_set_diagnostic(const char *what, int enabled);

// Log level: 0 errors, 1 warnings (default), 2 info, 3 debug. Env VSMETAL_LOG_LEVEL; VSMETAL_LOG_FILE=path adds a file.
VSM_EXPORT void vsm_set_log_level(int level);
// The seam can route log lines into the game's own log. Called on whatever thread logs.
typedef void (*VsmLogCallback)(int level, const char *line, void *user);
VSM_EXPORT void vsm_set_log_callback(VsmLogCallback cb, void *user);

#ifdef __cplusplus
}
#endif
#endif
