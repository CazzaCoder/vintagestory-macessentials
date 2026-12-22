// The context object, its helpers, and the keys core produces (vertex layout, blend).
#include <cfloat>
#include <cstring>
#include <new>
#include <unordered_map>

#include "vsm/context.h"
#include "vsm/keys.h"
#include "vsm/modules.h"

namespace vsm {

ContextState::ContextState() {
    for (auto &m : colorMask) m[0] = m[1] = m[2] = m[3] = true;
    // GL's initial current generic attribute: (0, 0, 0, 1) as floats.
    for (auto &a : currentAttrib) { a.bits[0] = a.bits[1] = a.bits[2] = 0; a.bits[3] = 0x3F800000u; a.type = GL_FLOAT; a.dbl[0] = a.dbl[1] = a.dbl[2] = 0; a.dbl[3] = 1; }
}

Context::Context() { vertexArrayPtr = &defaultVertexArray; }
Context::~Context() {
    for (SyncObject *s : syncs) delete s;
}

Context g;

namespace cmd { void reset(); }

void resetContext() {
    hooks::contextReset();
    g.~Context();
    new (&g) Context();
}

GLuint *bufferBindingSlot(GLenum target) {
    switch (target) {
    case GL_ARRAY_BUFFER: return &g.arrayBuffer;
    case GL_UNIFORM_BUFFER: return &g.uniformBuffer;
    case GL_COPY_READ_BUFFER: return &g.copyReadBuffer;
    case GL_COPY_WRITE_BUFFER: return &g.copyWriteBuffer;
    case GL_PIXEL_PACK_BUFFER: return &g.pixelPackBuffer;
    case GL_PIXEL_UNPACK_BUFFER: return &g.pixelUnpackBuffer;
    case GL_SHADER_STORAGE_BUFFER: return &g.shaderStorageBuffer;
    case GL_TEXTURE_BUFFER: return &g.textureBuffer;
    case GL_TRANSFORM_FEEDBACK_BUFFER: return &g.transformFeedbackBuffer;
    case GL_DRAW_INDIRECT_BUFFER: return &g.drawIndirectBuffer;
    default: return nullptr;
    }
}

Buffer *boundBuffer(GLenum target, bool reportErrors) {
    if (target == GL_ELEMENT_ARRAY_BUFFER) return g.vertexArrayPtr->elementBuffer.get();
    GLuint *slot = bufferBindingSlot(target);
    if (!slot) {
        if (reportErrors) VSM_GL_ERROR(GL_INVALID_ENUM, "unknown buffer target");
        return nullptr;
    }
    return g.buffers.get(*slot);
}

static GLuint *textureBindingSlot(TextureUnit &u, GLenum target) {
    switch (target) {
    case GL_TEXTURE_2D: return &u.tex2D;
    case GL_TEXTURE_2D_ARRAY: return &u.tex2DArray;
    case GL_TEXTURE_3D: return &u.tex3D;
    case GL_TEXTURE_CUBE_MAP:
    case GL_TEXTURE_CUBE_MAP_POSITIVE_X: case GL_TEXTURE_CUBE_MAP_NEGATIVE_X:
    case GL_TEXTURE_CUBE_MAP_POSITIVE_Y: case GL_TEXTURE_CUBE_MAP_NEGATIVE_Y:
    case GL_TEXTURE_CUBE_MAP_POSITIVE_Z: case GL_TEXTURE_CUBE_MAP_NEGATIVE_Z: return &u.texCube;
    // Bound and queried as on Apple's GL 4.1; no module creates storage for them (see CONVENTIONS.md section 7).
    case GL_TEXTURE_1D: return &u.tex1D;
    case GL_TEXTURE_1D_ARRAY: return &u.tex1DArray;
    case GL_TEXTURE_RECTANGLE: return &u.texRect;
    case GL_TEXTURE_CUBE_MAP_ARRAY: return &u.texCubeArray;
    case GL_TEXTURE_BUFFER: return &u.texBuffer;
    case GL_TEXTURE_2D_MULTISAMPLE: return &u.tex2DMS;
    case GL_TEXTURE_2D_MULTISAMPLE_ARRAY: return &u.tex2DMSArray;
    default: return nullptr;
    }
}
GLuint *textureBindingSlotForUnit(GLuint unit, GLenum target) { return textureBindingSlot(g.units[unit], target); }

// Index into Context::defaultTexture, and the target the default object has. Cube faces map to the cube.
static int defaultTextureIndex(GLenum target, GLenum *canonical) {
    static const GLenum kTargets[] = {GL_TEXTURE_2D, GL_TEXTURE_CUBE_MAP, GL_TEXTURE_2D_ARRAY, GL_TEXTURE_3D, GL_TEXTURE_1D,
                                      GL_TEXTURE_1D_ARRAY, GL_TEXTURE_RECTANGLE, GL_TEXTURE_CUBE_MAP_ARRAY, GL_TEXTURE_BUFFER,
                                      GL_TEXTURE_2D_MULTISAMPLE, GL_TEXTURE_2D_MULTISAMPLE_ARRAY};
    static_assert(sizeof kTargets / sizeof kTargets[0] == sizeof g.defaultTexture / sizeof g.defaultTexture[0], "one default per target");
    if (target >= GL_TEXTURE_CUBE_MAP_POSITIVE_X && target <= GL_TEXTURE_CUBE_MAP_NEGATIVE_Z) target = GL_TEXTURE_CUBE_MAP;
    for (int i = 0; i < (int)(sizeof kTargets / sizeof kTargets[0]); i++)
        if (kTargets[i] == target) {
            *canonical = target;
            return i;
        }
    return -1;
}

Texture *defaultTexture(GLenum target) {
    GLenum t = 0;
    int i = defaultTextureIndex(target, &t);
    if (i < 0) return nullptr;
    if (!g.defaultTexture[i]) {
        g.defaultTexture[i] = std::make_shared<Texture>();
        g.defaultTexture[i]->name = 0;
        g.defaultTexture[i]->target = t;
        if (t == GL_TEXTURE_CUBE_MAP) g.defaultTexture[i]->depth = 6;
    }
    return g.defaultTexture[i].get();
}

Texture *boundTexture(GLenum target, bool reportErrors) {
    GLuint *slot = textureBindingSlot(g.units[g.activeTexture], target);
    if (!slot) {
        if (reportErrors) VSM_GL_ERROR(GL_INVALID_ENUM, "unknown texture target");
        return nullptr;
    }
    if (*slot == 0) return defaultTexture(target);
    return g.textures.get(*slot);
}

Texture *textureOnUnit(GLuint unit, GLenum samplerTarget) {
    if (unit >= (GLuint)kMaxTextureUnits) return nullptr;
    GLuint *slot = textureBindingSlot(g.units[unit], samplerTarget);
    if (!slot) return nullptr;
    if (*slot == 0) {
        GLenum t = 0;
        int i = defaultTextureIndex(samplerTarget, &t);
        Texture *d = i >= 0 ? g.defaultTexture[i].get() : nullptr;
        return d && d->mtl ? d : nullptr;
    }
    return g.textures.get(*slot);
}

Sampler *samplerOnUnit(GLuint unit) { return unit < (GLuint)kMaxTextureUnits ? g.samplers.get(g.units[unit].sampler) : nullptr; }

int framebufferSamples(const Framebuffer *fb) {
    if (!fb || fb->isDefault) return 0;
    int n = 0;
    auto take = [&](const Attachment &a) {
        if (a.texture && a.texture->mtl && (int)a.texture->mtl.sampleCount > n) n = (int)a.texture->mtl.sampleCount;
    };
    for (const Attachment &a : fb->color) take(a);
    take(fb->depth);
    take(fb->stencil);
    return n > 1 ? n : 0;
}

Framebuffer *drawFramebuffer() {
    if (g.drawFramebuffer) return g.framebuffers.get(g.drawFramebuffer);
    return g.current ? &g.current->fb0 : nullptr;
}
Framebuffer *readFramebuffer() {
    if (g.readFramebuffer) return g.framebuffers.get(g.readFramebuffer);
    return g.current ? &g.current->fb0 : nullptr;
}

int queryTargetIndex(GLenum target) {
    switch (target) {
    case GL_SAMPLES_PASSED: return 0;
    case GL_ANY_SAMPLES_PASSED: return 1;
    case GL_TIME_ELAPSED: return 2;
    case GL_PRIMITIVES_GENERATED: return 3;
    default: return -1;
    }
}

int glTypeSize(GLenum type) {
    switch (type) {
    case GL_BYTE: case GL_UNSIGNED_BYTE: return 1;
    case GL_SHORT: case GL_UNSIGNED_SHORT: case GL_HALF_FLOAT: return 2;
    case GL_INT: case GL_UNSIGNED_INT: case GL_FLOAT: case GL_FIXED:
    case GL_INT_2_10_10_10_REV: case GL_UNSIGNED_INT_2_10_10_10_REV: case GL_UNSIGNED_INT_10F_11F_11F_REV: return 4;
    case GL_DOUBLE: return 8;
    default: return 0;
    }
}

// ---- vertex data Metal cannot read  -------------------------------------------------------------------------

VertexConversion vertexConversion(const VertexAttrib &a) {
    if (a.isLong) return VC_Long;
    if (a.integer) return VC_None;
    switch (a.type) {
    case GL_FIXED: case GL_DOUBLE: return VC_Float4;
    case GL_INT: case GL_UNSIGNED_INT: return a.normalized ? VC_Float4 : VC_None;
    case GL_INT_2_10_10_10_REV: case GL_UNSIGNED_INT_2_10_10_10_REV: return (!a.normalized || a.bgra) ? VC_Float4 : VC_None;
    default: return VC_None;
    }
}

float vertexDoubleToFloat(double d) {
    if (d != d) return (float)d;
    if (d > (double)FLT_MAX) return FLT_MAX;
    if (d < -(double)FLT_MAX) return -FLT_MAX;
    if (fabs(d) < (double)FLT_MIN) return d < 0 ? -0.0f : 0.0f;
    return (float)d;
}

void convertVertexElement(const VertexAttrib &a, const uint8_t *p, float o[4]) {
    o[0] = o[1] = o[2] = 0;
    o[3] = a.isLong ? 0.0f : 1.0f;
    const int n = a.bgra ? 4 : a.size;
    switch (a.type) {
    case GL_FIXED: // Apple: c / 65536 whether normalised or not
        for (int i = 0; i < n; i++) { int32_t v; memcpy(&v, p + 4 * i, 4); o[i] = (float)((double)v / 65536.0); }
        break;
    case GL_DOUBLE:
        for (int i = 0; i < n; i++) { double v; memcpy(&v, p + 8 * i, 8); o[i] = vertexDoubleToFloat(v); }
        break;
    case GL_INT: // normalised: max(c / (2^31 - 1), -1)
        for (int i = 0; i < n; i++) { int32_t v; memcpy(&v, p + 4 * i, 4); o[i] = (float)fmax((double)v / 2147483647.0, -1.0); }
        break;
    case GL_UNSIGNED_INT: // Apple: (c >> 1) / (2^31 - 1) (1 reads 0, 2 reads 2^-31)
        for (int i = 0; i < n; i++) { uint32_t v; memcpy(&v, p + 4 * i, 4); o[i] = (float)((double)(v >> 1) / 2147483647.0); }
        break;
    case GL_INT_2_10_10_10_REV: case GL_UNSIGNED_INT_2_10_10_10_REV: {
        uint32_t w;
        memcpy(&w, p, 4);
        const bool s = a.type == GL_INT_2_10_10_10_REV;
        const int bits[4] = {10, 10, 10, 2};
        for (int i = 0; i < 4; i++) {
            const int shift = i * 10, b = bits[i];
            uint32_t f = (w >> shift) & ((1u << b) - 1);
            double v = s ? (double)(((int32_t)(f << (32 - b))) >> (32 - b)) : (double)f;
            if (a.normalized) v = s ? fmax(v / (double)((1 << (b - 1)) - 1), -1.0) : v / (double)((1u << b) - 1);
            o[i] = (float)v;
        }
        break;
    }
    default: break;
    }
    if (a.bgra) { const float t = o[0]; o[0] = o[2]; o[2] = t; }
}

// ---- vertex layout interning -----------------------------------------------------------------------------------

static std::vector<VertexLayout> sLayouts{VertexLayout{}}; // id 0 = "nothing enabled"
static std::unordered_map<uint64_t, std::vector<uint32_t>> sLayoutByHash;

static uint64_t hashBytes(const void *p, size_t n) {
    const uint8_t *b = (const uint8_t *)p;
    uint64_t h = 1469598103934665603ull;
    for (size_t i = 0; i < n; i++) h = (h ^ b[i]) * 1099511628211ull;
    return h;
}

uint32_t vertexLayoutId(VertexArray *vao) {
    if (vao->cachedLayoutVersion == vao->layoutVersion) return vao->cachedLayoutId;
    VertexLayout l;
    memset(&l, 0, sizeof l); // padding too: the struct is hashed and compared as bytes
    l.enabledMask = vao->enabledMask;
    for (int i = 0; i < kMaxVertexAttribs; i++) {
        const VertexAttrib &a = vao->attribs[i];
        if (!a.enabled) continue;
        VertexAttribLayout &o = l.attribs[i];
        o.enabled = 1;
        o.size = (uint8_t)a.size;
        o.normalized = a.normalized;
        o.integer = a.integer;
        o.type = (uint16_t)a.type;
        o.divisor = (uint16_t)(a.divisor > 0xFFFF ? 0xFFFF : a.divisor);
        int elem = glTypeSize(a.type);
        bool packed = a.type == GL_INT_2_10_10_10_REV || a.type == GL_UNSIGNED_INT_2_10_10_10_REV || a.type == GL_UNSIGNED_INT_10F_11F_11F_REV;
        o.stride = a.stride ? (uint32_t)a.stride : (uint32_t)(packed ? elem : elem * a.size);
        o.bgra = a.bgra;
        o.converted = vertexConversion(a);
        if (o.converted) o.stride = 16;
    }
    uint64_t h = hashBytes(&l, sizeof l);
    auto &bucket = sLayoutByHash[h];
    uint32_t id = 0;
    bool found = false;
    for (uint32_t cand : bucket)
        if (!memcmp(&sLayouts[cand], &l, sizeof l)) {
            id = cand;
            found = true;
            break;
        }
    if (!found) {
        id = (uint32_t)sLayouts.size();
        sLayouts.push_back(l);
        bucket.push_back(id);
    }
    vao->cachedLayoutVersion = vao->layoutVersion;
    vao->cachedLayoutId = id;
    return id;
}

const VertexLayout &vertexLayout(uint32_t layoutId) { return sLayouts[layoutId < sLayouts.size() ? layoutId : 0]; }

// ---- blend key -------------------------------------------------------------------------------------------------

void blendKey(BlendKey *out, int colorCount) {
    memset(out, 0, sizeof *out);
    for (int i = 0; i < colorCount && i < kMaxColorAttachments; i++) {
        BlendKey::Target &t = out->target[i];
        const bool *m = g.colorMask[i];
        t.writeMask = (uint8_t)((m[0] ? 1 : 0) | (m[1] ? 2 : 0) | (m[2] ? 4 : 0) | (m[3] ? 8 : 0));
        t.enabled = (g.blendMask >> i) & 1; // glEnablei: per draw buffer
        if (!t.enabled) continue; // funcs are irrelevant when blending is off: keep the key canonical
        const BlendState &b = g.blendState[i];
        t.srcRGB = (uint16_t)b.srcRGB; t.dstRGB = (uint16_t)b.dstRGB;
        t.srcAlpha = (uint16_t)b.srcAlpha; t.dstAlpha = (uint16_t)b.dstAlpha;
        t.eqRGB = (uint16_t)b.eqRGB; t.eqAlpha = (uint16_t)b.eqAlpha;
    }
}

} // namespace vsm
