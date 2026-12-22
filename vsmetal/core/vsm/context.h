// The GL context: every piece of state a GL call can set, the object tables, and the objects themselves.
//
// Ownership rule for this file: CORE writes the GL-visible fields (it implements every entry point that only
// records state or manages names). MODULES read them, and write only the fields marked with their module tag
// ("M1:", "M2:" ...) plus their own `priv` pointers. Nobody else writes those.
//
// One context, one thread: everything hangs off the global vsm::g (declared at the end of this file). See device.h
// for threading and lifetime.
#pragma once
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>

#include <map>
#include <memory>
#include <set>
#include <string>
#include <vector>

#include "vsm/gl.h"
#include "vsm/log.h"

@class NSView;
@class NSWindow;

namespace vsm {

// ---- limits (also what glGet reports unless the seam overrides them) -------------------------------------------
constexpr int kMaxVertexAttribs = 16;       // GL_MAX_VERTEX_ATTRIBS on Apple GL
constexpr int kMaxTextureUnits = 80;        // GL_MAX_COMBINED_TEXTURE_IMAGE_UNITS on Apple GL (16 per stage)
constexpr int kMaxColorAttachments = 8;     // GL_MAX_COLOR_ATTACHMENTS / GL_MAX_DRAW_BUFFERS
constexpr int kMaxUniformBufferBindings = 80;    // Apple GL on this Mac
constexpr int kMaxShaderStorageBindings = 8;

// ---- dirty bits --------------------------------------------------------------------------------------------------
// Core sets a bit when the state behind it changes. The module named in the comment clears it after it has consumed
// the change. A new render command encoder starts with Metal's defaults, so M3 sets DIRTY_ENCODER_ALL when it
// begins one.
enum : uint64_t {
    DIRTY_PROGRAM = 1ull << 0,        // glUseProgram                                  (M6 clears)
    DIRTY_VAO = 1ull << 1,            // VAO binding or any attribute array state      (M6 clears)
    DIRTY_FRAMEBUFFER = 1ull << 2,    // draw FBO binding, its attachments, draw buffers (M3 clears)
    DIRTY_BLEND = 1ull << 3,          // blend enable, funcs, equations, colour mask   (M5 clears: pipeline key)
    DIRTY_DEPTH_STENCIL = 1ull << 4,  // depth test/func/mask, stencil test/func/op/mask (M5 clears: MTLDepthStencilState)
    DIRTY_STENCIL_REF = 1ull << 5,    // stencil reference values                      (M5 clears: encoder)
    DIRTY_RASTER = 1ull << 6,         // cull enable/face, polygon mode                (M5 clears: encoder)
    DIRTY_VIEWPORT = 1ull << 7,       // viewport, depth range                         (M5 clears: encoder)
    DIRTY_SCISSOR = 1ull << 8,        // scissor enable/box                            (M5 clears: encoder)
    DIRTY_TEXTURES = 1ull << 9,       // any texture or sampler binding, or sampler-relevant parameter (M6 clears)
    DIRTY_UNIFORM_BUFFERS = 1ull << 10, // glBindBufferBase(GL_UNIFORM_BUFFER / GL_SHADER_STORAGE_BUFFER) (M6 clears)
    DIRTY_LINE = 1ull << 11,          // line width / smooth (recorded only)
    DIRTY_ENCODER_ALL = DIRTY_STENCIL_REF | DIRTY_RASTER | DIRTY_VIEWPORT | DIRTY_SCISSOR | DIRTY_DEPTH_STENCIL |
                        DIRTY_TEXTURES | DIRTY_UNIFORM_BUFFERS | DIRTY_PROGRAM | DIRTY_VAO | DIRTY_BLEND,
    DIRTY_EVERYTHING = ~0ull,
};

// ---- objects ----------------------------------------------------------------------------------------------------

// Module-private data hung off an object. The module sets both fields; core calls privFree when the object dies.
struct ModulePriv {
    void *priv = nullptr;
    void (*privFree)(void *) = nullptr;
    ModulePriv() = default;
    ModulePriv(const ModulePriv &) = delete;
    ModulePriv &operator=(const ModulePriv &) = delete;
    ~ModulePriv() {
        if (priv && privFree) privFree(priv);
    }
};

struct Buffer : ModulePriv {
    GLuint name = 0;
    // GL-visible, written by M1 inside glBufferData / glBufferStorage / glMapBufferRange / glUnmapBuffer.
    size_t size = 0;                 // M1
    GLenum usage = GL_STATIC_DRAW;   // M1
    GLbitfield storageFlags = 0;     // M1 (glBufferStorage)
    bool immutable = false;          // M1
    bool mapped = false;             // M1
    GLintptr mapOffset = 0;          // M1
    GLsizeiptr mapLength = 0;        // M1
    GLbitfield mapAccess = 0;        // M1
    // Metal side.
    id<MTLBuffer> mtl = nil;         // M1: the current backing store (replaced when the buffer is renamed)
    size_t mtlOffset = 0;            // M1: where the contents start in `mtl` (small buffers share larger MTLBuffers);
                                     //   a multiple of 256. Every GL offset into the buffer is relative to it.
    uint64_t lastUseSerial = 0;      // whoever encodes a use sets this to cmd::serial() (see device.h)
    uint64_t contentVersion = 0;     // M1: bumped on every content change; caches derived from the content key on it
    bool everBoundAsIndex = false;   // core: has been an ELEMENT_ARRAY_BUFFER binding
};

struct VertexAttrib {
    bool enabled = false;
    bool normalized = false;
    bool integer = false;            // set with glVertexAttribIPointer: the shader input is an integer type
    bool bgra = false;               // size GL_BGRA (size is then 4; the first and third components swap)
    bool isLong = false;             // set with glVertexAttribLPointer (GL_DOUBLE into a double input)
    GLint size = 4;
    GLenum type = GL_FLOAT;
    GLsizei stride = 0;              // as given (0 = tightly packed)
    uintptr_t offset = 0;
    GLuint divisor = 0;
    std::shared_ptr<Buffer> buffer;  // the ARRAY_BUFFER bound when glVertexAttrib*Pointer was called (may be null)
};

struct VertexArray : ModulePriv {
    GLuint name = 0;
    VertexAttrib attribs[kMaxVertexAttribs];
    uint32_t enabledMask = 0;
    std::shared_ptr<Buffer> elementBuffer; // ELEMENT_ARRAY_BUFFER binding is VAO state
    // Bumped by core whenever anything that affects the vertex layout changes (enable, size, type, normalized,
    // integer, stride, offset, divisor), but NOT when only the buffer object changes. keys.h builds the layout key
    // and caches it here.
    uint32_t layoutVersion = 1;
    uint32_t cachedLayoutVersion = 0;
    uint32_t cachedLayoutId = 0;     // see keys.h: vertexLayoutId()
};

// Everything GL lets a texture or a sampler object say about sampling.
struct SamplerParams {
    GLenum minFilter = GL_NEAREST_MIPMAP_LINEAR, magFilter = GL_LINEAR;
    GLenum wrapS = GL_REPEAT, wrapT = GL_REPEAT, wrapR = GL_REPEAT;
    GLenum compareMode = GL_NONE, compareFunc = GL_LEQUAL;
    float lodBias = 0, minLod = -1000, maxLod = 1000, maxAnisotropy = 1;
    float borderColor[4] = {0, 0, 0, 0};
    // Bumped by core on every change. M2 caches the MTLSamplerState keyed on (params) and revalidates with this.
    uint32_t version = 1;
};

struct Texture : ModulePriv {       // priv: M2's TexPriv
    GLuint name = 0;
    GLenum target = 0;               // core: fixed by the first glBindTexture (GL_TEXTURE_2D, _2D_ARRAY, _CUBE_MAP, _3D;
                                     //   also _1D, _1D_ARRAY, _RECTANGLE, _CUBE_MAP_ARRAY, _BUFFER, _2D_MULTISAMPLE(_ARRAY),
                                     //   which core binds as Apple's GL does but no module gives storage)
    SamplerParams sampler;           // core (glTexParameter*)
    GLint baseLevel = 0, maxLevel = 1000; // core
    GLenum swizzle[4] = {GL_RED, GL_GREEN, GL_BLUE, GL_ALPHA}; // core: GL_TEXTURE_SWIZZLE_R/G/B/A. M2 samples
                                     //   through a view with the matching MTLTextureSwizzleChannels; a change bumps
                                     //   sampler.version like the level range does
    // Storage, written by M2 when the texture is (re)allocated.
    GLenum internalFormat = 0;       // M2: as the application asked (GL_RGB8, GL_RGBA, ...)
    int width = 0, height = 0, depth = 0, levels = 0; // M2: depth = layers for arrays, 6 for cubes
    bool immutable = false;          // M2: glTexStorage2D
    id<MTLTexture> mtl = nil;        // M2: the storage. Rows are in GL order (see CONVENTIONS.md)
    MTLPixelFormat mtlFormat = MTLPixelFormatInvalid; // M2: actual storage format (pipeline keys use this)
    bool alphaIsOne = false;         // M2: GL format has no alpha (RGB8, RGB32F...). Sampling returns a = 1, render
                                     //     passes do not write alpha, readbacks return 1 (CONVENTIONS.md section 7)
    bool isDepth = false;            // M2
    int requestedSamples = 0;        // M2 : the sample count glRenderbufferStorageMultisample / glTexImage*Multisample
                                     //   asked for; M3's completeness compares these, as Apple's GL does (probe: 3 and 4 differ)
    uint64_t lastUseSerial = 0;      // whoever encodes a use (sample or attachment) sets this to cmd::serial()
    uint64_t contentVersion = 0;     // M2/M3: bumped when the contents change (upload, render, mip generation)
    // Sampler state cache for (this texture's own params). M2 only.
    id<MTLSamplerState> cachedSampler = nil;
    uint32_t cachedSamplerVersion = 0;
};

struct Sampler : ModulePriv {
    GLuint name = 0;
    SamplerParams params;            // core (glSamplerParameter*)
    id<MTLSamplerState> cachedSampler = nil; // M2
    uint32_t cachedSamplerVersion = 0;       // M2
};

struct Attachment {
    std::shared_ptr<Texture> texture; // null = nothing attached
    GLenum textarget = GL_TEXTURE_2D; // GL_TEXTURE_2D or a cube face; meaningless when layered
    GLint level = 0;
    GLint layer = 0;                  // array layer (glFramebufferTextureLayer) or cube face index
    bool isLayer = false;             // attached with glFramebufferTextureLayer
    GLuint renderbuffer = 0;          // attached with glFramebufferRenderbuffer: `texture` is that renderbuffer's storage
};

struct Framebuffer : ModulePriv {
    GLuint name = 0;                  // 0 for a window's default framebuffer
    bool isDefault = false;
    Attachment color[kMaxColorAttachments];
    Attachment depth, stencil;
    // glDrawBuffers state: drawBuffers[i] is GL_NONE, GL_COLOR_ATTACHMENTn, or (default framebuffer) GL_BACK.
    GLenum drawBuffers[kMaxColorAttachments] = {GL_COLOR_ATTACHMENT0};
    int drawBufferCount = 1;
    GLenum readBuffer = GL_COLOR_ATTACHMENT0;
    // Bumped by core on every attachment, draw-buffer or read-buffer change. M3 compares it with the version the
    // open render pass was begun with.
    uint32_t version = 1;
};

struct Shader : ModulePriv {         // M4 owns every field
    GLuint name = 0;
    GLenum type = 0;
    std::string source;
    std::string infoLog;
    bool compiled = false;
    bool deleteRequested = false;
    int attachCount = 0;
};

struct Program : ModulePriv {        // M4 owns every field except those marked core
    GLuint name = 0;
    std::vector<GLuint> shaders;
    std::map<GLuint, std::string> attribBindings; // glBindAttribLocation (applies at the next link)
    std::string infoLog;
    bool linked = false;
    bool deleteRequested = false;    // M4 sets; core's glUseProgram finishes the delete when it is unbound
    uint32_t linkVersion = 0;        // bumped at every successful link. NOT a unique key with the name: a deleted
                                     //   program's name is reused and the new program starts again at 1. Pipeline
                                     //   caches key on the MTLFunction objects m4::functions returns (M5 report)
};

struct Renderbuffer : ModulePriv {
    GLuint name = 0;
    // glRenderbufferStorage(Multisample) (any-mod pass): M2 gives the renderbuffer its storage as a texture object of
    // its own (target GL_RENDERBUFFER, never in g.textures), so M3 attaches it exactly like a texture. Null until then.
    std::shared_ptr<struct Texture> storage;
    GLenum internalFormat = GL_RGBA;              // as GL reports it (Apple: an unsized request reads back sized)
    int width = 0, height = 0, samples = 0;
};

// Bit sizes and component type of a stored image, as GL reports them (glGetFramebufferAttachmentParameteriv,
// glGetRenderbufferParameteriv, glGetTexLevelParameter*; any-mod pass, core/src/framebuffer.mm). `glFormat` is the
// sized GL internal format when known (0 otherwise): it decides what Metal's storage cannot tell (DEPTH24_STENCIL8
// reads 24 depth bits on Apple's GL, 32F formats read GL_FLOAT).
struct FormatBits { int r, g, b, a, d, s; GLenum type; };
FormatBits formatBits(MTLPixelFormat f, bool alphaIsOne, GLenum glFormat);

// A fence (glFenceSync, any-mod pass; core). Signalled when the command buffer with `serial` has completed.
struct SyncObject {
    uint64_t serial = 0;
    bool signaled = false;
};

struct Query : ModulePriv {          // M7 owns every field except name
    GLuint name = 0;
    GLenum target = 0;
    bool active = false;
    bool resultAvailable = false;
    uint64_t result = 0;
};

// GL object names index straight into a table; name 0 is never an object (texture 0 is the separate default
// texture, Context::defaultTexture). glGen* reserves a name (slot present, object null); the object is created by
// the first bind (or by glCreateShader/Program). Names are reused after delete the way Apple's GL does it (probed
// 2026-12-20 on "4.1 Metal - 91.7", CONVENTIONS.md section 12): one name is the lowest free name; a glGen* of n > 1
// names is the lowest run of n consecutive free names (extending past the highest name if needed).
template <class T> struct NameTable {
    std::vector<std::shared_ptr<T>> items{1};
    std::vector<bool> reserved{false};
    std::set<GLuint> freeNames;      // free names below items.size()
    GLuint gen() {
        GLuint n;
        if (!freeNames.empty()) {
            n = *freeNames.begin();
            freeNames.erase(freeNames.begin());
        } else {
            n = (GLuint)items.size();
            items.emplace_back();
            reserved.push_back(false);
        }
        reserved[n] = true;
        return n;
    }
    // n consecutive names (glGen*(n, ...)), first fit from the bottom.
    void genBlock(GLsizei count, GLuint *out) {
        if (count <= 0) return;
        if (count == 1) { out[0] = gen(); return; }
        GLuint start = 0, run = 0, prev = 0;
        for (GLuint f : freeNames) {
            if (run && f == prev + 1) run++;
            else { start = f; run = 1; }
            prev = f;
            if (run == (GLuint)count) break;
        }
        // A run that reaches the top of the table may continue with new names.
        if (run < (GLuint)count && !(run && prev == items.size() - 1)) { start = (GLuint)items.size(); run = 0; }
        for (GLsizei i = 0; i < count; i++) {
            GLuint n = start + (GLuint)i;
            if (n >= items.size()) { items.emplace_back(); reserved.push_back(false); }
            else freeNames.erase(n);
            reserved[n] = true;
            out[i] = n;
        }
    }
    bool isReserved(GLuint n) const { return n != 0 && n < items.size() && reserved[n]; }
    T *get(GLuint n) const { return n < items.size() ? items[n].get() : nullptr; }
    const std::shared_ptr<T> &ref(GLuint n) const {
        static const std::shared_ptr<T> none;
        return n < items.size() ? items[n] : none;
    }
    // The object for a reserved name, created on first use. Core profile: a name that was never generated is an
    // error (returns null).
    T *getOrCreate(GLuint n) {
        if (!isReserved(n)) return nullptr;
        if (!items[n]) {
            items[n] = std::make_shared<T>();
            items[n]->name = n;
        }
        return items[n].get();
    }
    GLuint create() {
        GLuint n = gen();
        getOrCreate(n);
        return n;
    }
    // Creates the object under a specific name (which must not be in use in this table). For M4: GL has one name
    // space for shaders and programs, so it draws every name from g.programs.gen() and creates a shader with
    // g.shaders.createAt(name), a program with g.programs.getOrCreate(name).
    T *createAt(GLuint n) {
        if (n == 0) return nullptr;
        while (items.size() <= n) {
            if (items.size() != n) freeNames.insert((GLuint)items.size());
            items.emplace_back();
            reserved.push_back(false);
        }
        if (items[n]) return nullptr;
        freeNames.erase(n);
        reserved[n] = true;
        items[n] = std::make_shared<T>();
        items[n]->name = n;
        return items[n].get();
    }
    // The opposite of createAt for a name that was not drawn from this table's own gen(): forgets the object
    // without putting the name on this table's free list.
    void removeAt(GLuint n) {
        if (n == 0 || n >= items.size()) return;
        items[n].reset();
        reserved[n] = false;
        freeNames.erase(n);
    }
    // Drops the table's reference. The object lives on while something else (a VAO, an FBO attachment) holds it.
    void remove(GLuint n) {
        if (!isReserved(n)) return;
        items[n].reset();
        reserved[n] = false;
        freeNames.insert(n);
    }
};

// ---- fixed-function state ----------------------------------------------------------------------------------------

struct BlendState {
    GLenum srcRGB = GL_ONE, dstRGB = GL_ZERO, srcAlpha = GL_ONE, dstAlpha = GL_ZERO;
    GLenum eqRGB = GL_FUNC_ADD, eqAlpha = GL_FUNC_ADD;
};

struct StencilFace {
    GLenum func = GL_ALWAYS;
    GLint ref = 0;
    GLuint valueMask = 0xFFFFFFFFu, writeMask = 0xFFFFFFFFu;
    GLenum sfail = GL_KEEP, dpfail = GL_KEEP, dppass = GL_KEEP;
};

struct PixelStore {
    GLint alignment = 4, rowLength = 0, skipRows = 0, skipPixels = 0, imageHeight = 0, skipImages = 0;
    bool swapBytes = false, lsbFirst = false;
};

struct TextureUnit {
    GLuint tex2D = 0, texCube = 0, tex2DArray = 0, tex3D = 0;
    GLuint sampler = 0;
    // Targets Apple's GL 4.1 binds that no shipped shader samples: bound and queried like Apple, no storage.
    GLuint tex1D = 0, tex1DArray = 0, texRect = 0, texCubeArray = 0, texBuffer = 0, tex2DMS = 0, tex2DMSArray = 0;
};

struct IndexedBufferBinding {
    GLuint buffer = 0;
    GLintptr offset = 0;
    GLsizeiptr size = 0; // 0 = whole buffer (glBindBufferBase)
};

// Everything GL keeps per context (state and bindings; not the objects). `g` holds the current window's copy;
// vsm_make_current saves it into the old window (Window::state) and loads the new window's (core, api.mm).
struct ContextState {
    // ---- errors and identity
    GLenum error = GL_NO_ERROR;
    VSMDEBUGPROC debugCallback = nullptr;
    const void *debugUserParam = nullptr;

    // ---- capabilities (glEnable / glDisable)
    bool blend = false, depthTest = false, cullFace = false, scissorTest = false, stencilTest = false;
    bool lineSmooth = false, debugOutput = false, debugOutputSynchronous = false;
    // Recorded so that glIsEnabled answers and so a mod that sets them is not an error; each one that would change
    // the picture is reported once by whoever would have to honour it (M5).
    bool polygonOffsetFill = false, polygonOffsetLine = false, polygonOffsetPoint = false;
    bool multisample = true, dither = true, sampleAlphaToCoverage = false, sampleAlphaToOne = false, sampleCoverage = false;
    bool framebufferSrgb = false, depthClamp = false, primitiveRestart = false, primitiveRestartFixedIndex = false;
    bool programPointSize = false, rasterizerDiscard = false, seamlessCubeMap = false, polygonSmooth = false;
    bool sampleShading = false, sampleMask = false;
    bool clipDistance[8] = {};
    bool colorLogicOp = false;                   // GL_COLOR_LOGIC_OP (any-mod pass: recorded; M5 reports a non-COPY op once)
    // GL_BLEND per draw buffer (glEnablei / glDisablei, any-mod pass). glEnable(GL_BLEND) sets every bit. `blend`
    // above is kept equal to (blendMask != 0): "some draw buffer blends", which is what M3 asks; glIsEnabled(GL_BLEND)
    // answers bit 0, as GL does.
    uint8_t blendMask = 0;

    // ---- blend, colour mask
    BlendState blendState[kMaxColorAttachments]; // glBlendFunc/Equation set all; the *i forms set one draw buffer
    float blendColor[4] = {0, 0, 0, 0};          // as given (not clamped: Apple's GL reports 2, -1 back)
    GLenum logicOp = GL_COPY;
    bool colorMask[kMaxColorAttachments][4];     // glColorMask sets all draw buffers

    // ---- depth, stencil
    GLenum depthFunc = GL_LESS;
    bool depthMask = true;
    float depthRangeNear = 0, depthRangeFar = 1; // already clamped to [0, 1]
    StencilFace stencilFront, stencilBack;
    float polygonOffsetFactor = 0, polygonOffsetUnits = 0;
    float sampleCoverageValue = 1;               // glSampleCoverage, clamped to [0, 1]
    bool sampleCoverageInvert = false;
    GLbitfield sampleMaskValue = ~0u;            // glSampleMaski(0, ...) (one word on Apple)
    float minSampleShading = 0;                  // glMinSampleShading, clamped to [0, 1]

    // ---- rasteriser
    GLenum cullFaceMode = GL_BACK;
    GLenum frontFace = GL_CCW;                   // never changed by the inventory's callers
    GLenum polygonMode = GL_FILL;                // one mode for both faces (core profile)
    float lineWidth = 1;
    GLenum lineSmoothHint = GL_DONT_CARE;
    float pointSize = 1;
    GLenum pointSpriteCoordOrigin = GL_UPPER_LEFT; // glPointParameteri (recorded; see the any-mod report)
    float pointFadeThreshold = 1;
    GLenum provokingVertex = GL_LAST_VERTEX_CONVENTION; // glProvokingVertex: FIRST lets M6 draw flat programs as given
    GLuint primitiveRestartIndex = 0;            // glPrimitiveRestartIndex (GL_PRIMITIVE_RESTART is above)
    GLenum clampReadColor = GL_FIXED_ONLY;       // glClampColor(GL_CLAMP_READ_COLOR, ...)
    GLenum polygonSmoothHint = GL_DONT_CARE, textureCompressionHint = GL_DONT_CARE, derivativeHint = GL_DONT_CARE;
    GLint viewport[4] = {0, 0, 0, 0};            // x, y, width, height, GL coordinates
    GLint scissor[4] = {0, 0, 0, 0};

    // ---- clear values
    float clearColor[4] = {0, 0, 0, 0};
    float clearDepth = 1;
    GLint clearStencil = 0;

    // ---- pixel store
    PixelStore pack, unpack;

    // ---- bindings
    GLuint arrayBuffer = 0, uniformBuffer = 0, copyReadBuffer = 0, copyWriteBuffer = 0;
    GLuint pixelPackBuffer = 0, pixelUnpackBuffer = 0, shaderStorageBuffer = 0, textureBuffer = 0, transformFeedbackBuffer = 0;
    GLuint drawIndirectBuffer = 0; // GL_DRAW_INDIRECT_BUFFER (read by M6's glDraw*Indirect)
    IndexedBufferBinding uniformBufferBindings[kMaxUniformBufferBindings];
    IndexedBufferBinding shaderStorageBindings[kMaxShaderStorageBindings];
    GLuint vertexArray = 0;
    VertexArray *vertexArrayPtr = nullptr;       // never null after init: name 0 maps to a private default object
    GLuint program = 0;
    Program *programPtr = nullptr;
    GLuint drawFramebuffer = 0, readFramebuffer = 0;
    GLuint renderbuffer = 0;                     // GL_RENDERBUFFER binding (names only; no renderbuffer storage yet)
    GLuint activeTexture = 0;                    // unit index, not the GL_TEXTURE0 + n enum
    TextureUnit units[kMaxTextureUnits];
    GLuint activeQuery[4] = {};                  // by QueryTargetIndex (see queryTargetIndex())

    // ---- current generic vertex attributes (glVertexAttrib*, any-mod pass). Context state, not VAO state. Stored as
    // GL keeps them: four 32-bit words and the type they were last given as (Apple's GL answers glGetVertexAttribfv
    // with the raw words, see core/src/attribs.mm). currentAttribSet bit i: attribute i differs from (0, 0, 0, 1),
    // so M6 must bind its value instead of M5's constant buffer for a location the vertex array does not enable.
    // bits: the value M6 binds for a draw (four 32-bit words of `type`). dbl : the value as doubles, what
    // glVertexAttribL* set (components it leaves out keep theirs) and glGetVertexAttribLdv returns; after a
    // non-L call it holds that call's value as doubles.
    struct CurrentAttrib { uint32_t bits[4]; GLenum type; double dbl[4]; };
    CurrentAttrib currentAttrib[kMaxVertexAttribs];
    uint32_t currentAttribSet = 0;

    ContextState();
};

// One per attached window (or one offscreen). Holds GL framebuffer 0 for that window.
struct Window {
    void *glfwWindow = nullptr;      // identity used by vsm_make_current / vsm_swap_buffers
    NSWindow *nsWindow = nil;
    NSView *nsView = nil;
    void *nsglContext = nullptr;
    CAMetalLayer *layer = nil;       // M8
    bool offscreen = false;
    int swapInterval = 1;            // M8
    double backingScaleOverride = 0; // M8 (0 = follow the screen)
    // Framebuffer 0. M3 creates and resizes the textures (m3::ensureDefaultFramebuffer); M8 presents `color` and
    // keeps `front`. All in GL row order like every other render target.
    Framebuffer fb0;                 // isDefault = true; no Attachments; drawBuffers[0] = GL_BACK
    int fbWidth = 0, fbHeight = 0;   // pixels. M8 updates these from the drawable size; offscreen: the given size
    int depthBits = 24, stencilBits = 8;
    id<MTLTexture> color = nil;         // M3: RGBA8Unorm, the back buffer
    id<MTLTexture> depthStencil = nil;  // M3: Depth32Float_Stencil8 (or Depth32Float when stencilBits == 0)
    id<MTLTexture> front = nil;         // M8: what was last presented (glReadBuffer(GL_FRONT) reads it); may be nil.
                                        //     Same descriptor as `color` (M8 swaps the two; M3 renders into `color`)
    uint64_t colorContentVersion = 0;
    ModulePriv m3, m8;
    // core: this window's context-local GL state while another window (or none) is current; null until it is first
    // made current, and while it is current (then the state is in g).
    std::unique_ptr<ContextState> state;
};

// The GL context of every window shares the objects below; each window's context-local state (ContextState) is
// swapped in and out of `g` by vsm_make_current, as Apple's GL gives every context its own state over shared objects.
struct Context : ContextState {
    // ---- what changed since the consumers last looked
    uint64_t dirty = DIRTY_EVERYTHING;

    // ---- objects
    NameTable<Buffer> buffers;
    NameTable<VertexArray> vertexArrays;
    NameTable<Texture> textures;
    NameTable<Sampler> samplers;
    NameTable<Framebuffer> framebuffers;
    NameTable<Shader> shaders;       // M4 allocates. GL has one name space for shaders and programs: M4 must never
    NameTable<Program> programs;     //   hand out the same number from both tables
    NameTable<Query> queries;
    NameTable<Renderbuffer> renderbuffers;
    std::set<SyncObject *> syncs;    // live fences (GLsync values are these pointers); owned here
    // Texture object 0 of each target (GL's default textures: binding 0 and uploading gives them storage).
    // Created on first use by boundTexture(); index = defaultTextureIndex(target).
    std::shared_ptr<Texture> defaultTexture[11];
    VertexArray defaultVertexArray;  // stands in for VAO 0 (illegal to draw with in core profile; state still lands somewhere)

    // ---- windows
    std::vector<std::unique_ptr<Window>> windows;
    Window *current = nullptr;       // set by vsm_make_current; framebuffer 0 means current->fb0
    bool anyWindowCurrent = false;   // core: a window has been made current since the last reset (the first one adopts
                                     //   the state set before it; later new windows start from GL's defaults)

    // ---- per-module context-wide private data
    ModulePriv m1, m2, m3, m4, m5, m6, m7, m8;

    Context();
    ~Context();                      // frees the fences (core/src/context.mm)
};

// The one context. Constructed at load time in its GL-default state; vsm_context_init() resets it (resetContext) and
// creates the device. Module code writes `g.blend`, `g.buffers.get(name)` and so on.
extern Context g;
void resetContext();

// ---- small helpers every module uses ---------------------------------------------------------------------------

inline void setError(GLenum e) {
    if (g.error == GL_NO_ERROR) g.error = e;
}

// The buffer name bound to a (non-indexed) target, or null for a target core does not know. For
// GL_ELEMENT_ARRAY_BUFFER use boundBuffer(), which knows it is VAO state.
GLuint *bufferBindingSlot(GLenum target);
// The buffer object bound to `target` (including GL_ELEMENT_ARRAY_BUFFER), or null. Sets GL_INVALID_ENUM for an
// unknown target when `reportErrors`.
Buffer *boundBuffer(GLenum target, bool reportErrors = true);
// The texture bound to `target` on the active unit, or null for an unknown target. `target` may be a cube face
// (resolves to the cube). With name 0 bound this is the target's default texture object (name 0), created on demand,
// so uploads and glTexParameter on texture 0 work as on Apple's GL.
Texture *boundTexture(GLenum target, bool reportErrors = true);
// The texture a sampler of GL type `samplerTarget` (GL_TEXTURE_2D, GL_TEXTURE_CUBE_MAP, GL_TEXTURE_2D_ARRAY,
// GL_TEXTURE_3D) reads on `unit`, and the sampler object bound there (null = use the texture's own parameters).
// Name 0 bound: the default texture if it has storage, else null (both sample as incomplete).
Texture *textureOnUnit(GLuint unit, GLenum samplerTarget);
Sampler *samplerOnUnit(GLuint unit);
// The framebuffer object draws go to / reads come from: an application FBO, or the current window's fb0.
// Null when framebuffer 0 is bound and there is no current window.
Framebuffer *drawFramebuffer();
Framebuffer *readFramebuffer();
// the largest sample count of the framebuffer's attached images (0 when single-sampled or framebuffer 0):
// GL_SAMPLES of a complete framebuffer, whose images all agree (M3's completeness).
int framebufferSamples(const Framebuffer *fb);
// Index for Context::activeQuery; -1 for a target core does not know.
int queryTargetIndex(GLenum target);
// Bytes per element of a GL data type (GL_FLOAT, GL_UNSIGNED_SHORT, GL_INT_2_10_10_10_REV ...); 0 if unknown.
int glTypeSize(GLenum type);

} // namespace vsm
