// Framebuffer attachment points and draw/read buffer selection. Pure state: M3 builds render passes from it.
#import <Metal/Metal.h>
#include "vsm/context.h"
#include "vsm_entrypoints.h"

namespace vsm {

static Framebuffer *framebufferForTarget(GLenum target, const char *fn) {
    if (target == GL_FRAMEBUFFER || target == GL_DRAW_FRAMEBUFFER) return drawFramebuffer();
    if (target == GL_READ_FRAMEBUFFER) return readFramebuffer();
    VSM_GL_ERROR(GL_INVALID_ENUM, fn);
    return nullptr;
}

static void changed(Framebuffer *f) {
    f->version++;
    if (f == drawFramebuffer()) g.dirty |= DIRTY_FRAMEBUFFER;
}

// The attachment slot(s) for a GL attachment enum. DEPTH_STENCIL names two.
static int attachmentSlots(Framebuffer *f, GLenum attachment, Attachment *out[2]) {
    if (attachment >= GL_COLOR_ATTACHMENT0 && attachment < GL_COLOR_ATTACHMENT0 + (GLenum)kMaxColorAttachments) { out[0] = &f->color[attachment - GL_COLOR_ATTACHMENT0]; return 1; }
    if (attachment == GL_DEPTH_ATTACHMENT) { out[0] = &f->depth; return 1; }
    if (attachment == GL_STENCIL_ATTACHMENT) { out[0] = &f->stencil; return 1; }
    if (attachment == GL_DEPTH_STENCIL_ATTACHMENT) { out[0] = &f->depth; out[1] = &f->stencil; return 2; }
    return 0;
}

static void attach(GLenum target, GLenum attachment, GLuint texture, GLenum textarget, GLint level, GLint layer, bool isLayer, const char *fn) {
    Framebuffer *f = framebufferForTarget(target, fn);
    if (!f) return;
    if (f->isDefault) return VSM_GL_ERROR(GL_INVALID_OPERATION, "cannot attach to the default framebuffer");
    Attachment *slots[2];
    int n = attachmentSlots(f, attachment, slots);
    if (!n) return VSM_GL_ERROR(GL_INVALID_ENUM, "unknown framebuffer attachment point");
    std::shared_ptr<Texture> tex;
    if (texture) {
        tex = g.textures.ref(texture);
        if (!tex) return VSM_GL_ERROR(GL_INVALID_OPERATION, "framebuffer attachment: not a texture object");
        if (level < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "framebuffer attachment: negative level");
    }
    for (int i = 0; i < n; i++) {
        Attachment &a = *slots[i];
        a.texture = tex;
        a.textarget = tex ? textarget : GL_TEXTURE_2D;
        a.level = tex ? level : 0;
        a.layer = tex ? layer : 0;
        a.isLayer = tex ? isLayer : false;
        a.renderbuffer = 0;
    }
    changed(f);
}

// ---- format sizes (any-mod pass; declared in context.h, used by M2's glGetTexLevelParameter* too) ----------------
FormatBits formatBits(MTLPixelFormat f, bool alphaIsOne, GLenum glFormat) {
    FormatBits b{0, 0, 0, 0, 0, 0, GL_UNSIGNED_NORMALIZED};
    switch (f) {
    case MTLPixelFormatR8Unorm: b.r = 8; break;
    case MTLPixelFormatRG8Unorm: b.r = b.g = 8; break;
    case MTLPixelFormatRGBA8Unorm: case MTLPixelFormatBGRA8Unorm: case MTLPixelFormatRGBA8Unorm_sRGB: case MTLPixelFormatBGRA8Unorm_sRGB: b.r = b.g = b.b = b.a = 8; break;
    case MTLPixelFormatR16Unorm: b.r = 16; break;
    case MTLPixelFormatRG16Unorm: b.r = b.g = 16; break;
    case MTLPixelFormatRGBA16Unorm: b.r = b.g = b.b = b.a = 16; break;
    case MTLPixelFormatR16Float: b.r = 16; b.type = GL_FLOAT; break;
    case MTLPixelFormatRG16Float: b.r = b.g = 16; b.type = GL_FLOAT; break;
    case MTLPixelFormatRGBA16Float: b.r = b.g = b.b = b.a = 16; b.type = GL_FLOAT; break;
    case MTLPixelFormatR32Float: b.r = 32; b.type = GL_FLOAT; break;
    case MTLPixelFormatRG32Float: b.r = b.g = 32; b.type = GL_FLOAT; break;
    case MTLPixelFormatRGBA32Float: b.r = b.g = b.b = b.a = 32; b.type = GL_FLOAT; break;
    case MTLPixelFormatRG11B10Float: b.r = b.g = 11; b.b = 10; b.type = GL_FLOAT; break;
    case MTLPixelFormatDepth16Unorm: b.d = 16; break;
    case MTLPixelFormatDepth32Float: b.d = 32; break;
    case MTLPixelFormatDepth32Float_Stencil8: b.d = 32; b.s = 8; break;
    case MTLPixelFormatStencil8: b.s = 8; break;
    // signed normalised, integer, packed formats
    case MTLPixelFormatR8Snorm: b.r = 8; b.type = GL_SIGNED_NORMALIZED; break;
    case MTLPixelFormatRG8Snorm: b.r = b.g = 8; b.type = GL_SIGNED_NORMALIZED; break;
    case MTLPixelFormatRGBA8Snorm: b.r = b.g = b.b = b.a = 8; b.type = GL_SIGNED_NORMALIZED; break;
    case MTLPixelFormatR16Snorm: b.r = 16; b.type = GL_SIGNED_NORMALIZED; break;
    case MTLPixelFormatRG16Snorm: b.r = b.g = 16; b.type = GL_SIGNED_NORMALIZED; break;
    case MTLPixelFormatRGBA16Snorm: b.r = b.g = b.b = b.a = 16; b.type = GL_SIGNED_NORMALIZED; break;
    case MTLPixelFormatR8Uint: b.r = 8; b.type = GL_UNSIGNED_INT; break;
    case MTLPixelFormatRG8Uint: b.r = b.g = 8; b.type = GL_UNSIGNED_INT; break;
    case MTLPixelFormatRGBA8Uint: b.r = b.g = b.b = b.a = 8; b.type = GL_UNSIGNED_INT; break;
    case MTLPixelFormatR16Uint: b.r = 16; b.type = GL_UNSIGNED_INT; break;
    case MTLPixelFormatRG16Uint: b.r = b.g = 16; b.type = GL_UNSIGNED_INT; break;
    case MTLPixelFormatRGBA16Uint: b.r = b.g = b.b = b.a = 16; b.type = GL_UNSIGNED_INT; break;
    case MTLPixelFormatR32Uint: b.r = 32; b.type = GL_UNSIGNED_INT; break;
    case MTLPixelFormatRG32Uint: b.r = b.g = 32; b.type = GL_UNSIGNED_INT; break;
    case MTLPixelFormatRGBA32Uint: b.r = b.g = b.b = b.a = 32; b.type = GL_UNSIGNED_INT; break;
    case MTLPixelFormatR8Sint: b.r = 8; b.type = GL_INT; break;
    case MTLPixelFormatRG8Sint: b.r = b.g = 8; b.type = GL_INT; break;
    case MTLPixelFormatRGBA8Sint: b.r = b.g = b.b = b.a = 8; b.type = GL_INT; break;
    case MTLPixelFormatR16Sint: b.r = 16; b.type = GL_INT; break;
    case MTLPixelFormatRG16Sint: b.r = b.g = 16; b.type = GL_INT; break;
    case MTLPixelFormatRGBA16Sint: b.r = b.g = b.b = b.a = 16; b.type = GL_INT; break;
    case MTLPixelFormatR32Sint: b.r = 32; b.type = GL_INT; break;
    case MTLPixelFormatRG32Sint: b.r = b.g = 32; b.type = GL_INT; break;
    case MTLPixelFormatRGBA32Sint: b.r = b.g = b.b = b.a = 32; b.type = GL_INT; break;
    case MTLPixelFormatRGB10A2Unorm: b.r = b.g = b.b = 10; b.a = 2; break;
    case MTLPixelFormatRGB10A2Uint: b.r = b.g = b.b = 10; b.a = 2; b.type = GL_UNSIGNED_INT; break;
    case MTLPixelFormatB5G6R5Unorm: b.r = 5; b.g = 6; b.b = 5; break;
    case MTLPixelFormatABGR4Unorm: b.r = b.g = b.b = b.a = 4; break;
    case MTLPixelFormatA1BGR5Unorm: case MTLPixelFormatBGR5A1Unorm: b.r = b.g = b.b = 5; b.a = 1; break;
    case MTLPixelFormatRGB9E5Float: b.r = b.g = b.b = 9; b.type = GL_FLOAT; break;
    default: break;
    }
    if (alphaIsOne) b.a = 0;
    if (glFormat == GL_DEPTH24_STENCIL8) b.d = 24; // Apple's storage for it is 24-bit (DEPTH_COMPONENT24 alone reads 32)
    if (glFormat == GL_DEPTH_COMPONENT16) b.d = 16;
    if (b.d && (glFormat == GL_DEPTH_COMPONENT32F || glFormat == GL_DEPTH32F_STENCIL8)) b.type = GL_FLOAT;
    return b;
}

namespace gl {

void FramebufferTexture2D(GLenum target, GLenum attachment, GLenum textarget, GLuint texture, GLint level) {
    GLint layer = 0;
    if (texture) {
        if (textarget >= GL_TEXTURE_CUBE_MAP_POSITIVE_X && textarget <= GL_TEXTURE_CUBE_MAP_NEGATIVE_Z) layer = (GLint)(textarget - GL_TEXTURE_CUBE_MAP_POSITIVE_X);
        else if (textarget == GL_TEXTURE_2D_MULTISAMPLE) {
            // a multisample texture; level must be 0 (GL 4.1 section 9.2.8)
            if (level != 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glFramebufferTexture2D: a multisample texture has only level 0");
        } else if (textarget != GL_TEXTURE_2D) {
            VSM_LOG_ONCE(LOG_ERROR, "glFramebufferTexture2D: textarget 0x%04X is not supported by this backend", textarget);
            return VSM_GL_ERROR(GL_INVALID_ENUM, "glFramebufferTexture2D: unsupported textarget");
        }
    }
    attach(target, attachment, texture, textarget, level, layer, false, "glFramebufferTexture2D: unknown target");
}

void FramebufferTextureLayer(GLenum target, GLenum attachment, GLuint texture, GLint level, GLint layer) {
    if (texture && layer < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glFramebufferTextureLayer: negative layer");
    attach(target, attachment, texture, GL_TEXTURE_2D_ARRAY, level, layer, true, "glFramebufferTextureLayer: unknown target");
}

void DrawBuffers(GLsizei n, const GLenum *bufs) {
    if (n < 0 || n > kMaxColorAttachments) return VSM_GL_ERROR(GL_INVALID_VALUE, "glDrawBuffers: count out of range");
    Framebuffer *f = drawFramebuffer();
    if (!f) return; // framebuffer 0 with no window yet: nothing to record on
    for (GLsizei i = 0; i < n; i++) {
        GLenum b = bufs[i];
        bool ok = b == GL_NONE || (f->isDefault ? (b == GL_BACK || b == GL_FRONT || b == GL_BACK_LEFT || b == GL_FRONT_LEFT)
                                                : (b >= GL_COLOR_ATTACHMENT0 && b < GL_COLOR_ATTACHMENT0 + (GLenum)kMaxColorAttachments));
        if (!ok) return VSM_GL_ERROR(f->isDefault ? GL_INVALID_OPERATION : GL_INVALID_ENUM, "glDrawBuffers: buffer not valid for this framebuffer");
        if (f->isDefault && i > 0 && b != GL_NONE) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glDrawBuffers: the default framebuffer has one colour buffer");
    }
    bool same = f->drawBufferCount == n;
    for (GLsizei i = 0; same && i < n; i++) same = f->drawBuffers[i] == bufs[i];
    if (same) return;
    for (int i = 0; i < kMaxColorAttachments; i++) f->drawBuffers[i] = i < n ? bufs[i] : GL_NONE;
    f->drawBufferCount = n;
    changed(f);
}

void DrawBuffer(GLenum buf) {
    // glDrawBuffer(GL_NONE) and glDrawBuffers(1, {GL_NONE}) are the same state.
    DrawBuffers(1, &buf);
}

void ReadBuffer(GLenum src) {
    Framebuffer *f = readFramebuffer();
    if (!f) return;
    bool ok = src == GL_NONE || (f->isDefault ? (src == GL_BACK || src == GL_FRONT || src == GL_BACK_LEFT || src == GL_FRONT_LEFT)
                                              : (src >= GL_COLOR_ATTACHMENT0 && src < GL_COLOR_ATTACHMENT0 + (GLenum)kMaxColorAttachments));
    if (!ok) return VSM_GL_ERROR(f->isDefault ? GL_INVALID_OPERATION : GL_INVALID_ENUM, "glReadBuffer: buffer not valid for this framebuffer");
    if (f->readBuffer == src) return;
    f->readBuffer = src;
    f->version++;
}


// ---- any-mod pass: renderbuffer attachment, the other attach forms, attachment and
// renderbuffer queries. Answers as Apple's GL on this Mac. ---------------------------

void FramebufferRenderbuffer(GLenum target, GLenum attachment, GLenum renderbuffertarget, GLuint renderbuffer) {
    Framebuffer *f = framebufferForTarget(target, "glFramebufferRenderbuffer: unknown target");
    if (!f) return;
    if (renderbuffertarget != GL_RENDERBUFFER) return VSM_GL_ERROR(GL_INVALID_ENUM, "glFramebufferRenderbuffer: renderbuffertarget must be GL_RENDERBUFFER");
    if (f->isDefault) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glFramebufferRenderbuffer: cannot attach to the default framebuffer");
    Attachment *slots[2];
    const int n = attachmentSlots(f, attachment, slots);
    if (!n) return VSM_GL_ERROR(GL_INVALID_ENUM, "glFramebufferRenderbuffer: unknown attachment point");
    std::shared_ptr<Texture> storage;
    if (renderbuffer) {
        Renderbuffer *rb = g.renderbuffers.get(renderbuffer);
        if (!rb) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glFramebufferRenderbuffer: not a renderbuffer object");
        if (!rb->storage) { // the object M2's glRenderbufferStorage fills (objects.mm)
            rb->storage = std::make_shared<Texture>();
            rb->storage->target = GL_TEXTURE_2D;
        }
        storage = rb->storage;
    }
    for (int i = 0; i < n; i++) {
        Attachment &a = *slots[i];
        a = Attachment();
        a.texture = storage;
        a.renderbuffer = renderbuffer;
    }
    changed(f);
}

// glFramebufferTexture: a whole (layered) texture. Layered rendering needs geometry shaders (not implemented), so a
// layered attachment is refused; a 2D texture attaches as glFramebufferTexture2D would.
void FramebufferTexture(GLenum target, GLenum attachment, GLuint texture, GLint level) {
    if (texture) {
        Texture *t = g.textures.get(texture);
        if (!t) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glFramebufferTexture: not a texture object");
        if (t->target != GL_TEXTURE_2D && t->target != GL_TEXTURE_2D_MULTISAMPLE) { // a 2D multisample texture is not layered
            VSM_UNSUPPORTED(GL_INVALID_OPERATION, "glFramebufferTexture: layered attachments (target 0x%04X) need geometry shaders, which vsmetal does not implement", t->target);
            return;
        }
    }
    attach(target, attachment, texture, GL_TEXTURE_2D, level, 0, false, "glFramebufferTexture: unknown target");
}

void FramebufferTexture3D(GLenum target, GLenum attachment, GLenum textarget, GLuint texture, GLint level, GLint zoffset) {
    if (texture) {
        if (textarget != GL_TEXTURE_3D) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glFramebufferTexture3D: textarget must be GL_TEXTURE_3D");
        if (zoffset < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glFramebufferTexture3D: negative zoffset");
    }
    attach(target, attachment, texture, GL_TEXTURE_3D, level, zoffset, true, "glFramebufferTexture3D: unknown target");
}

namespace {
Window *windowOfDefault(Framebuffer *f) {
    for (auto &w : g.windows)
        if (&w->fb0 == f) return w.get();
    return nullptr;
}
} // namespace

void GetFramebufferAttachmentParameteriv(GLenum target, GLenum attachment, GLenum pname, GLint *params) {
    Framebuffer *f = framebufferForTarget(target, "glGetFramebufferAttachmentParameteriv: unknown target");
    if (!f || !params) return;
    // Which image: (texture object or nil, Metal image for the sizes, kind).
    GLenum objectType = GL_NONE;
    GLuint objectName = 0;
    const Attachment *att = nullptr;
    id<MTLTexture> image = nil;
    bool alphaIsOne = false;
    GLenum glFormat = 0;
    bool depthAspect = false, stencilAspect = false;
    if (f->isDefault) {
        Window *w = windowOfDefault(f);
        switch (attachment) {
        case GL_BACK_LEFT: image = w ? w->color : nil; break;
        case GL_FRONT_LEFT: break; // Apple: GL_NONE (the front buffer is not an attachment)
        case GL_DEPTH: image = w ? w->depthStencil : nil; depthAspect = true; break;
        case GL_STENCIL: image = w && w->depthStencil && w->depthStencil.pixelFormat == MTLPixelFormatDepth32Float_Stencil8 ? w->depthStencil : nil; stencilAspect = true; break;
        case GL_FRONT_RIGHT: case GL_BACK_RIGHT: break; // not stereo: no such buffer
        default: return VSM_GL_ERROR(GL_INVALID_ENUM, "glGetFramebufferAttachmentParameteriv: not an attachment of the default framebuffer");
        }
        if (image) objectType = GL_FRAMEBUFFER_DEFAULT;
    } else {
        if (attachment >= GL_COLOR_ATTACHMENT0 && attachment < GL_COLOR_ATTACHMENT0 + (GLenum)kMaxColorAttachments) att = &f->color[attachment - GL_COLOR_ATTACHMENT0];
        else if (attachment == GL_DEPTH_ATTACHMENT) { att = &f->depth; depthAspect = true; }
        else if (attachment == GL_STENCIL_ATTACHMENT) { att = &f->stencil; stencilAspect = true; }
        else if (attachment == GL_DEPTH_STENCIL_ATTACHMENT) {
            if (f->depth.texture != f->stencil.texture || f->depth.level != f->stencil.level || f->depth.layer != f->stencil.layer)
                return VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetFramebufferAttachmentParameteriv: depth and stencil attachments differ");
            att = &f->depth;
            depthAspect = stencilAspect = true;
        } else if (attachment >= GL_COLOR_ATTACHMENT0 && attachment < GL_COLOR_ATTACHMENT0 + 32) {
            return VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetFramebufferAttachmentParameteriv: colour attachment beyond GL_MAX_COLOR_ATTACHMENTS");
        } else {
            return VSM_GL_ERROR(GL_INVALID_ENUM, "glGetFramebufferAttachmentParameteriv: unknown attachment");
        }
        if (att->texture) {
            objectType = att->renderbuffer ? GL_RENDERBUFFER : GL_TEXTURE;
            objectName = att->renderbuffer ? att->renderbuffer : att->texture->name;
            image = att->texture->mtl;
            alphaIsOne = att->texture->alphaIsOne;
            glFormat = att->texture->internalFormat;
        }
    }
    switch (pname) {
    case GL_FRAMEBUFFER_ATTACHMENT_OBJECT_TYPE: *params = (GLint)objectType; return;
    case GL_FRAMEBUFFER_ATTACHMENT_OBJECT_NAME: *params = (GLint)objectName; return; // 0 for none and the default framebuffer
    default: break;
    }
    if (objectType == GL_NONE) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetFramebufferAttachmentParameteriv: nothing is attached there");
    if (stencilAspect && depthAspect && pname == GL_FRAMEBUFFER_ATTACHMENT_COMPONENT_TYPE)
        return VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetFramebufferAttachmentParameteriv: GL_DEPTH_STENCIL_ATTACHMENT has no single component type");
    const FormatBits b = formatBits(image ? image.pixelFormat : MTLPixelFormatInvalid, alphaIsOne, glFormat);
    switch (pname) {
    case GL_FRAMEBUFFER_ATTACHMENT_RED_SIZE: *params = b.r; return;
    case GL_FRAMEBUFFER_ATTACHMENT_GREEN_SIZE: *params = b.g; return;
    case GL_FRAMEBUFFER_ATTACHMENT_BLUE_SIZE: *params = b.b; return;
    case GL_FRAMEBUFFER_ATTACHMENT_ALPHA_SIZE: *params = b.a; return;
    case GL_FRAMEBUFFER_ATTACHMENT_DEPTH_SIZE: *params = b.d; return;
    case GL_FRAMEBUFFER_ATTACHMENT_STENCIL_SIZE: *params = b.s; return;
    case GL_FRAMEBUFFER_ATTACHMENT_COMPONENT_TYPE: *params = stencilAspect && !depthAspect ? GL_UNSIGNED_NORMALIZED : (GLint)b.type; return; // Apple: stencil reads UNSIGNED_NORMALIZED
    case GL_FRAMEBUFFER_ATTACHMENT_COLOR_ENCODING: // sRGB textures and renderbuffers
        *params = (glFormat == GL_SRGB8 || glFormat == GL_SRGB8_ALPHA8 || glFormat == GL_SRGB || glFormat == GL_SRGB_ALPHA) && !stencilAspect && !depthAspect ? GL_SRGB : GL_LINEAR;
        return;
    default: break;
    }
    if (objectType == GL_TEXTURE) {
        switch (pname) {
        case GL_FRAMEBUFFER_ATTACHMENT_TEXTURE_LEVEL: *params = att->level; return;
        case GL_FRAMEBUFFER_ATTACHMENT_TEXTURE_CUBE_MAP_FACE:
            *params = att->texture->target == GL_TEXTURE_CUBE_MAP && !att->isLayer ? (GLint)(GL_TEXTURE_CUBE_MAP_POSITIVE_X + att->layer) : 0;
            return;
        case GL_FRAMEBUFFER_ATTACHMENT_TEXTURE_LAYER: *params = att->isLayer ? att->layer : 0; return;
        case GL_FRAMEBUFFER_ATTACHMENT_LAYERED: *params = GL_FALSE; return; // layered attachments are refused
        default: break;
        }
    }
    VSM_GL_ERROR(GL_INVALID_ENUM, "glGetFramebufferAttachmentParameteriv: unknown pname");
}

void GetRenderbufferParameteriv(GLenum target, GLenum pname, GLint *params) {
    if (target != GL_RENDERBUFFER) return VSM_GL_ERROR(GL_INVALID_ENUM, "glGetRenderbufferParameteriv: target must be GL_RENDERBUFFER");
    Renderbuffer *rb = g.renderbuffer ? g.renderbuffers.get(g.renderbuffer) : nullptr;
    if (!rb) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetRenderbufferParameteriv: no renderbuffer bound");
    if (!params) return;
    const Texture *t = rb->storage.get();
    const FormatBits b = formatBits(t && t->mtl ? t->mtl.pixelFormat : MTLPixelFormatInvalid, t && t->alphaIsOne, rb->internalFormat);
    switch (pname) {
    case GL_RENDERBUFFER_WIDTH: *params = rb->width; return;
    case GL_RENDERBUFFER_HEIGHT: *params = rb->height; return;
    case GL_RENDERBUFFER_INTERNAL_FORMAT: *params = (GLint)rb->internalFormat; return;
    case GL_RENDERBUFFER_SAMPLES: *params = rb->samples; return; // always 0: no multisampling (see M2)
    case GL_RENDERBUFFER_RED_SIZE: *params = b.r; return;
    case GL_RENDERBUFFER_GREEN_SIZE: *params = b.g; return;
    case GL_RENDERBUFFER_BLUE_SIZE: *params = b.b; return;
    case GL_RENDERBUFFER_ALPHA_SIZE: *params = b.a; return;
    case GL_RENDERBUFFER_DEPTH_SIZE: *params = b.d; return;
    case GL_RENDERBUFFER_STENCIL_SIZE: *params = b.s; return;
    default: VSM_GL_ERROR(GL_INVALID_ENUM, "glGetRenderbufferParameteriv: unknown pname");
    }
}

} // namespace gl
} // namespace vsm
