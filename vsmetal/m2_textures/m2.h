// M2 internal header: the format table, pixel conversions, per-texture private state and the ordered-write helpers.
// Only m2_textures/*.mm and m2_textures/tests include this.
#pragma once
#import <Metal/Metal.h>
#include <stddef.h>
#include <stdint.h>

#include "vsm/context.h"
#include "vsm/device.h"
#include "vsm/modules.h"

namespace vsm {
namespace m2 {

// =================================================================================================================
// Pixel layouts. A layout describes `n` components per pixel in memory, each of encoding `comp`, and which RGBA
// channel each memory component carries (ch[i]; -1 = carries nothing: ignored when read, written as "one" when
// written). The depth component is channel 0.
// =================================================================================================================
enum class Comp : uint8_t { U8, S8, U16, S16, U32, S32, F16, F32 };
int compSize(Comp c);

struct Layout {
    uint8_t n = 0;
    int8_t ch[4] = {-1, -1, -1, -1};
    Comp comp = Comp::U8;
    uint8_t bpp = 0;          // n * compSize(comp)
    bool depth = false;       // a depth layout (DEPTH_COMPONENT client data, or a depth texture's storage)
    bool clampDepth = false;  // storage only: depth values are clamped to [0, 1] on upload (every GL depth format on Apple)
    bool fixedDepth = false;  // storage only: a fixed-point GL depth format (16, 24, 32): changes integer readbacks
    bool integer = false;     // non-normalised integers (*_INTEGER client data, or an integer texture's storage):
                              //   converted by value with saturation, never through float; a missing alpha is 1
    // a packed pixel (a Packed kind; 0 = none). Then one pixel is one bpp-byte word (comp = U8 / U16 / U32 of that
    // size), n is the number of fields in GL's component order, and ch[k] the RGBA channel of field k as above.
    uint8_t packed = 0;
};
// GL's packed pixel types (and the storage of the packed internal formats, which use the same bits).
enum Packed : uint8_t {
    PK_NONE, PK_332, PK_233R, PK_565, PK_565R, PK_4444, PK_4444R, PK_5551, PK_1555R, PK_1010102, PK_2101010R, PK_F11F11F10R, PK_E5999R,
    PK_D24S8,   // DEPTH_STENCIL / UNSIGNED_INT_24_8: depth (24-bit fixed point) << 8 | stencil
    PK_D32FS8,  // DEPTH_STENCIL / FLOAT_32_UNSIGNED_INT_24_8_REV: a float depth, then a word with the stencil in its low byte
};
bool sameLayout(const Layout &a, const Layout &b);

// The client-side layout for a (format, type) pair of glTexImage* / glTexSubImage* / glGetTexImage. Returns 0, or the
// GL error to raise (GL_INVALID_ENUM for an unknown value, GL_INVALID_OPERATION for a combination GL forbids).
// `unsupportedWhy` is set when the pair is legal GL that this backend does not convert (packed 5-6-5 types,
// integer formats ...): the caller logs it once and raises GL_INVALID_ENUM.
GLenum clientLayout(GLenum format, GLenum type, Layout *out, const char **unsupportedWhy);

// =================================================================================================================
// The format table (CONVENTIONS.md section 7). GL internal format (+ the type of the first upload, which Apple's GL
// uses to choose the precision of an unsized format) -> Metal storage.
// =================================================================================================================
struct StorageFormat {
    MTLPixelFormat mtl = MTLPixelFormatInvalid; // for the RGBA8 class: RGBA8Unorm; BGRA8Unorm is chosen per texture
    Layout layout;            // the storage's memory layout (alphaIsOne formats have ch[3] = -1)
    bool alphaIsOne = false;
    bool isDepth = false;
    bool hasStencil = false;
    bool orderFlexible = false; // RGBA8 class: storage byte order (RGBA8Unorm / BGRA8Unorm) chosen by the first upload
    bool integer = false;     // an integer format (R8I ... RGBA32UI): sampled by isampler / usampler only
    bool isSigned = false;    //   with integer: signed (I) rather than unsigned (UI)
    bool renderable = true;   // false for RGB9_E5 (Apple's GL: GL_FRAMEBUFFER_UNSUPPORTED); no render-target usage
    bool srgb = false;        // SRGB8 / SRGB8_ALPHA8. Stored as RGBA8Unorm (raw bytes, as GL uploads, reads, blits
                              //   and renders them with GL_FRAMEBUFFER_SRGB off); sampled through an RGBA8Unorm_sRGB view,
                              //   rendered through one while GL_FRAMEBUFFER_SRGB is on.
    const char *name = "";
};
// the sampler class a texture needs (Color for float and normalised formats, Int / Uint for integer formats).
SampleAs samplerClass(const StorageFormat &sf);
// Returns 0 or the GL error. `unsupportedWhy` as for clientLayout. `type` may be 0 (glTexStorage*: sized only).
GLenum storageFormat(GLint internalformat, GLenum type, bool sizedOnly, StorageFormat *out, const char **unsupportedWhy);
// The storage layout of an actual Metal format chosen by storageFormat (adjusts for BGRA8Unorm).
Layout storageLayout(const StorageFormat &sf, MTLPixelFormat actual);

// =================================================================================================================
// Conversions (CPU). GL's rules as Apple's GL applies them; for how each was verified.
// =================================================================================================================
struct Image {
    uint8_t *p;               // first pixel of the first row of the first image
    size_t rowStride, imageStride;
};
struct ConstImage {
    const uint8_t *p;
    size_t rowStride, imageStride;
};
// Converts a w x h x d block. Same layouts: row copies. Otherwise per component, raw when both sides have the same
// encoding (no rounding), through float otherwise. Missing RGB channels are 0, missing alpha is 1.
void convert(ConstImage src, const Layout &sl, Image dst, const Layout &dl, int w, int h, int d);
// depth-stencil client data <-> the two planes of Depth32Float_Stencil8 storage (float depth, byte stencil).
// split: from a DEPTH_STENCIL layout (or any depth layout: stencil 0, as Apple's glTexSubImage writes), depth clamped
// to [0, 1]. join: into a DEPTH_STENCIL layout (24-bit depth truncated, as Apple's GL reads it).
void splitDepthStencil(ConstImage src, const Layout &sl, int w, int h, int d, float *depth, uint8_t *stencil);
void joinDepthStencil(const float *depth, const uint8_t *stencil, int w, int h, int d, Image dst, const Layout &dl);

// Single-value helpers (exported for the tests).
float decodeComp(Comp c, const uint8_t *p);
void encodeComp(Comp c, float v, uint8_t *p, int depthReadback); // 0 colour, 1 fixed-point depth, 2 float depth
uint16_t floatToHalfApple(float f);
float halfToFloatApple(uint16_t h);

// Client memory addressing from a PixelStore (GL 4.1 section 8.4.4.1). `bytes` = bytes the block touches from the
// start pointer (for buffer-object bounds checks).
struct ClientAddressing {
    size_t offset;            // skips applied
    size_t rowStride, imageStride;
    size_t bytes;             // from the start pointer (offset included) to the end of the last pixel touched
};
ClientAddressing clientAddressing(const PixelStore &ps, const Layout &l, int w, int h, int d, bool threeD);

// =================================================================================================================
// Per-texture private state (hung off Texture::priv).
// =================================================================================================================
constexpr int kMaxLevels = 16;
struct TexPriv {
    // Which (level, face) images are defined. Bit f of defined[l]: face f of a cube, bit 0 for every other target
    // (all layers / slices of a level are defined together).
    uint8_t defined[kMaxLevels] = {};
    StorageFormat sf;         // what the storage was created for
    bool orderDecided = true; // RGBA8 class: false until the first upload with data (or first use) fixes the order
    bool everAttached = false; // attachmentTarget was asked for it: GPU writes we do not see may be pending
    bool everUsed = false;    // sampled, attached or read back (freezes the byte order)
    uint64_t lastWriteSerial = 0; // last frame command buffer in which M2 wrote it on the GPU
    id<MTLCommandBuffer> earlyCB = nil; // last "early" upload command buffer (see storage.mm), nil once seen complete
    uint32_t storageGen = 1;  // bumped when t->mtl is replaced or definedness changes
    // textureForSampling cache
    uint64_t sampleKey = 0;
    id<MTLTexture> sampleTex = nil;
    id<MTLTexture> viewTex = nil; // the view sampleTex may point at
    uint32_t viewGen = 0; int viewBase = -1, viewTop = -1;
    uint32_t viewSwizzle = 0;     // the MTLTextureSwizzleChannels of viewTex, packed (GL_TEXTURE_SWIZZLE_*)
    // attachmentTarget: the RGBA8Unorm_sRGB view of an sRGB texture's storage (whole texture; level/slice go in the
    // descriptor), made for GL_FRAMEBUFFER_SRGB rendering and sRGB mipmap generation .
    id<MTLTexture> srgbView = nil;
    uint32_t srgbViewGen = 0;
    bool fixedSampleLocations = true; // glTexImage*Multisample's fixedsamplelocations (reported back)
};
TexPriv *priv(Texture *t);    // created on first use
id<MTLTexture> srgbViewOf(Texture *t); // the cached sRGB view of an sRGB texture's storage (nil otherwise)

// Storage creation. Replaces t->mtl (the old texture lives on in any command buffer that uses it).
// samples : > 1 makes multisampled storage (2D or 2D array, one level, private).
bool allocateStorage(Texture *t, const StorageFormat &sf, MTLPixelFormat actual, int w, int h, int d, int levels, int samples = 0);
// GL's sample count request -> what Apple's GL makes (probe msaa.out: 1 -> 2, 3 -> 4; 0 = single-sampled).
inline int roundSamples(int samples) { return samples <= 0 ? 0 : samples <= 2 ? 2 : 4; }
MTLTextureType metalTypeFor(GLenum target);
int fullChainLevels(int w, int h, int d);
inline int levelDim(int base, int level) { int v = base >> level; return v < 1 ? 1 : v; }

// True while the GPU may still read or write t's storage.
bool gpuBusy(Texture *t);
// True if GPU writes to t that the CPU has not seen may be pending (readbacks wait for these only).
bool gpuWritePending(Texture *t);
// Makes every GPU write to t visible to the CPU (ends the pass and waits if needed). Counts stats.syncReadbacks.
void syncForCpuRead(Texture *t);

// Encoder placement for GPU work on texture t that must come after everything already encoded and before anything
// encoded later. See storage.mm for the rules (current frame command buffer, or an "early" command buffer that runs
// before it when the open command buffer does not use t at all).
struct OrderedBlit {
    id<MTLCommandBuffer> cb = nil;
    id<MTLBlitCommandEncoder> enc = nil;
    bool early = false;
};
OrderedBlit beginOrderedBlit(Texture *t);
void endOrderedBlit(Texture *t, OrderedBlit &ob);

// Staging memory for blits: valid until the command buffer `cb` completes.
struct Staging { id<MTLBuffer> buffer; size_t offset; uint8_t *cpu; };
Staging stagingFor(id<MTLCommandBuffer> cb, size_t bytes);

// Writes a block of client pixels into (level, slice .. slice + d - 1) at (x, y, z) of t, converting from `sl` to the
// storage layout, honouring the use serials. `src` addresses the client memory.
void writePixels(Texture *t, int level, int slice, int x, int y, int z, int w, int h, int d, ConstImage src, const Layout &sl);

// Copies the defined levels of `oldTex` into t's (new) storage on the GPU, in order.
void copyDefinedLevels(Texture *t, id<MTLTexture> oldTex, int oldLevels, const uint8_t *oldDefined);

// Reusable CPU scratch (grows; trimmed at frame end).
uint8_t *cpuScratch(size_t bytes);

// For tests: force private storage for textures created from now on.
extern bool gForcePrivateStorage;
// For tests: behave as if M3 had a render pass open (exercises the early-upload path without M3).
extern bool gTestPassOpen;
// For tests and stats.
struct M2Stats { uint64_t inPlaceUploads, blitUploads, earlyUploads, wholeReplacements, reallocations, viewsCreated, samplersCreated, mipGenerations; };
extern M2Stats gStats;

// Sampling with an explicit sampler object (completeness depends on the effective min filter). modules.h's
// textureForSampling(t, how) uses the texture's own parameters;
id<MTLTexture> textureForSamplingWith(Texture *t, Sampler *s, SampleAs how);
// Texture completeness (GL 4.1 section 8.17) for the given min filter.
bool isComplete(Texture *t, GLenum minFilter);

void resetSamplers();
void resetFallbacks();
void resetStaging();
void frameEndedStaging();

} // namespace m2
} // namespace vsm
