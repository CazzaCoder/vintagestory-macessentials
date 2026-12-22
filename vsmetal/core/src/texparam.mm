// Texture and sampler-object parameters. Pure state: M2 turns SamplerParams into MTLSamplerState when a draw
// needs it (the params carry a version number for its cache).
#include <cmath>

#include "vsm/context.h"
#include "vsm_entrypoints.h"

namespace vsm {

static bool validWrap(GLenum w) {
    return w == GL_REPEAT || w == GL_CLAMP_TO_EDGE || w == GL_CLAMP_TO_BORDER || w == GL_MIRRORED_REPEAT || w == 0x8742 /* GL_MIRROR_CLAMP_TO_EDGE */;
}
static bool validMinFilter(GLenum f) {
    return f == GL_NEAREST || f == GL_LINEAR || (f >= GL_NEAREST_MIPMAP_NEAREST && f <= GL_LINEAR_MIPMAP_LINEAR);
}

// Returns false (with the GL error set) if the parameter was rejected, true otherwise. `fparam` and `iparam` carry
// the same value in both representations for the scalar forms.
static bool setSamplerParam(SamplerParams &sp, GLenum pname, GLint iparam, GLfloat fparam, const char *fn) {
    bool changed = false;
#define VSM_SET(field, value)                                                                                        \
    do {                                                                                                             \
        if (sp.field != (value)) { sp.field = (value); changed = true; }                                             \
    } while (0)
    switch (pname) {
    case GL_TEXTURE_MIN_FILTER:
        if (!validMinFilter((GLenum)iparam)) { VSM_GL_ERROR(GL_INVALID_ENUM, "unknown min filter"); return false; }
        VSM_SET(minFilter, (GLenum)iparam); break;
    case GL_TEXTURE_MAG_FILTER:
        if (iparam != GL_NEAREST && iparam != GL_LINEAR) { VSM_GL_ERROR(GL_INVALID_ENUM, "unknown mag filter"); return false; }
        VSM_SET(magFilter, (GLenum)iparam); break;
    case GL_TEXTURE_WRAP_S: case GL_TEXTURE_WRAP_T: case GL_TEXTURE_WRAP_R:
        if (!validWrap((GLenum)iparam)) { VSM_GL_ERROR(GL_INVALID_ENUM, "unknown wrap mode"); return false; }
        if (pname == GL_TEXTURE_WRAP_S) VSM_SET(wrapS, (GLenum)iparam);
        else if (pname == GL_TEXTURE_WRAP_T) VSM_SET(wrapT, (GLenum)iparam);
        else VSM_SET(wrapR, (GLenum)iparam);
        break;
    case GL_TEXTURE_COMPARE_MODE:
        if (iparam != GL_NONE && iparam != GL_COMPARE_REF_TO_TEXTURE) { VSM_GL_ERROR(GL_INVALID_ENUM, "unknown compare mode"); return false; }
        VSM_SET(compareMode, (GLenum)iparam); break;
    case GL_TEXTURE_COMPARE_FUNC:
        if (iparam < GL_NEVER || iparam > GL_ALWAYS) { VSM_GL_ERROR(GL_INVALID_ENUM, "unknown compare function"); return false; }
        VSM_SET(compareFunc, (GLenum)iparam); break;
    case GL_TEXTURE_LOD_BIAS: VSM_SET(lodBias, fparam); break;
    case GL_TEXTURE_MIN_LOD: VSM_SET(minLod, fparam); break;
    case GL_TEXTURE_MAX_LOD: VSM_SET(maxLod, fparam); break;
    case GL_TEXTURE_MAX_ANISOTROPY_EXT:
        if (fparam < 1) { VSM_GL_ERROR(GL_INVALID_VALUE, "anisotropy below 1"); return false; }
        VSM_SET(maxAnisotropy, fparam); break;
    default:
        VSM_LOG_ONCE(LOG_ERROR, "%s: parameter 0x%04X is not supported by this backend", fn, pname);
        VSM_GL_ERROR(GL_INVALID_ENUM, "unknown texture/sampler parameter");
        return false;
    }
#undef VSM_SET
    if (changed) {
        sp.version++;
        g.dirty |= DIRTY_TEXTURES;
    }
    return true;
}

static void setBorderColor(SamplerParams &sp, const GLfloat *c) {
    if (sp.borderColor[0] == c[0] && sp.borderColor[1] == c[1] && sp.borderColor[2] == c[2] && sp.borderColor[3] == c[3]) return;
    for (int i = 0; i < 4; i++) sp.borderColor[i] = c[i];
    sp.version++;
    g.dirty |= DIRTY_TEXTURES;
}

// GL_TEXTURE_SWIZZLE_*: channels first..first+n-1. Apple's GL answers a value that is not RED, GREEN, BLUE, ALPHA,
// ZERO or ONE with GL_INVALID_OPERATION (the specification says GL_INVALID_ENUM) and changes nothing, not even the
// valid entries of an RGBA vector (measured).
static bool validSwizzle(GLint v) { return v == GL_RED || v == GL_GREEN || v == GL_BLUE || v == GL_ALPHA || v == GL_ZERO || v == GL_ONE; }
static void setSwizzle(Texture *t, int first, int n, const GLint *v) {
    for (int i = 0; i < n; i++)
        if (!validSwizzle(v[i])) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexParameter: texture swizzle value is not RED, GREEN, BLUE, ALPHA, ZERO or ONE");
    bool changed = false;
    for (int i = 0; i < n; i++)
        if (t->swizzle[first + i] != (GLenum)v[i]) { t->swizzle[first + i] = (GLenum)v[i]; changed = true; }
    if (changed) {
        t->sampler.version++; // M2's sampling view depends on it
        g.dirty |= DIRTY_TEXTURES;
    }
}

// Parameters that exist on textures only. Returns true if `pname` was one of them.
static bool setTextureOnlyParam(Texture *t, GLenum pname, GLint iparam) {
    switch (pname) {
    case GL_TEXTURE_BASE_LEVEL: case GL_TEXTURE_MAX_LEVEL:
        if (iparam < 0) { VSM_GL_ERROR(GL_INVALID_VALUE, "negative texture level"); return true; }
        if ((pname == GL_TEXTURE_BASE_LEVEL ? t->baseLevel : t->maxLevel) != iparam) {
            (pname == GL_TEXTURE_BASE_LEVEL ? t->baseLevel : t->maxLevel) = iparam;
            t->sampler.version++; // M2's sampler / view cache depends on the level range too
            g.dirty |= DIRTY_TEXTURES;
        }
        return true;
    case GL_TEXTURE_SWIZZLE_R: case GL_TEXTURE_SWIZZLE_G: case GL_TEXTURE_SWIZZLE_B: case GL_TEXTURE_SWIZZLE_A: {
        const GLint v[1] = {iparam};
        setSwizzle(t, (int)(pname - GL_TEXTURE_SWIZZLE_R), 1, v);
        return true;
    }
    case GL_TEXTURE_SWIZZLE_RGBA: // only the vector setters take it (Apple: GL_INVALID_OPERATION from the scalar ones)
        VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexParameter: GL_TEXTURE_SWIZZLE_RGBA needs the vector form");
        return true;
    default: return false;
    }
}

// The vector setters' GL_TEXTURE_SWIZZLE_RGBA. True if `pname` was it.
static bool setSwizzleVector(Texture *t, GLenum pname, const GLint v[4]) {
    if (pname != GL_TEXTURE_SWIZZLE_RGBA) return false;
    setSwizzle(t, 0, 4, v);
    return true;
}

namespace gl {

void TexParameteri(GLenum target, GLenum pname, GLint param) {
    Texture *t = boundTexture(target);
    if (!t) return g.error == GL_NO_ERROR ? VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexParameteri: no texture bound to target") : (void)0;
    if (setTextureOnlyParam(t, pname, param)) return;
    setSamplerParam(t->sampler, pname, param, (GLfloat)param, "glTexParameteri");
}

void TexParameterf(GLenum target, GLenum pname, GLfloat param) {
    Texture *t = boundTexture(target);
    if (!t) return g.error == GL_NO_ERROR ? VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexParameterf: no texture bound to target") : (void)0;
    if (setTextureOnlyParam(t, pname, (GLint)param)) return;
    setSamplerParam(t->sampler, pname, (GLint)param, param, "glTexParameterf");
}

void TexParameterfv(GLenum target, GLenum pname, const GLfloat *params) {
    Texture *t = boundTexture(target);
    if (!t) return g.error == GL_NO_ERROR ? VSM_GL_ERROR(GL_INVALID_OPERATION, "glTexParameterfv: no texture bound to target") : (void)0;
    if (pname == GL_TEXTURE_BORDER_COLOR) return setBorderColor(t->sampler, params);
    if (pname == GL_TEXTURE_SWIZZLE_RGBA) {
        const GLint v[4] = {(GLint)params[0], (GLint)params[1], (GLint)params[2], (GLint)params[3]};
        setSwizzleVector(t, pname, v);
        return;
    }
    if (setTextureOnlyParam(t, pname, (GLint)params[0])) return;
    setSamplerParam(t->sampler, pname, (GLint)params[0], params[0], "glTexParameterfv");
}

void SamplerParameteri(GLuint sampler, GLenum pname, GLint param) {
    Sampler *s = g.samplers.get(sampler);
    if (!s) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glSamplerParameteri: not a sampler object");
    setSamplerParam(s->params, pname, param, (GLfloat)param, "glSamplerParameteri");
}

void GetTexParameteriv(GLenum target, GLenum pname, GLint *params) {
    Texture *t = boundTexture(target);
    if (!t) return g.error == GL_NO_ERROR ? VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetTexParameteriv: no texture bound to target") : (void)0;
    const SamplerParams &sp = t->sampler;
    switch (pname) {
    case GL_TEXTURE_MIN_FILTER: *params = (GLint)sp.minFilter; break;
    case GL_TEXTURE_MAG_FILTER: *params = (GLint)sp.magFilter; break;
    case GL_TEXTURE_WRAP_S: *params = (GLint)sp.wrapS; break;
    case GL_TEXTURE_WRAP_T: *params = (GLint)sp.wrapT; break;
    case GL_TEXTURE_WRAP_R: *params = (GLint)sp.wrapR; break;
    case GL_TEXTURE_COMPARE_MODE: *params = (GLint)sp.compareMode; break;
    case GL_TEXTURE_COMPARE_FUNC: *params = (GLint)sp.compareFunc; break;
    case GL_TEXTURE_BASE_LEVEL: *params = t->baseLevel; break;
    case GL_TEXTURE_MAX_LEVEL: *params = t->maxLevel; break;
    case GL_TEXTURE_LOD_BIAS: *params = (GLint)sp.lodBias; break;
    case GL_TEXTURE_MIN_LOD: *params = (GLint)sp.minLod; break;
    case GL_TEXTURE_MAX_LOD: *params = (GLint)sp.maxLod; break;
    case GL_TEXTURE_MAX_ANISOTROPY_EXT: *params = (GLint)sp.maxAnisotropy; break;
    case GL_TEXTURE_IMMUTABLE_FORMAT: *params = t->immutable ? 1 : 0; break;
    case GL_TEXTURE_SWIZZLE_R: case GL_TEXTURE_SWIZZLE_G: case GL_TEXTURE_SWIZZLE_B: case GL_TEXTURE_SWIZZLE_A:
        *params = (GLint)t->swizzle[pname - GL_TEXTURE_SWIZZLE_R];
        break;
    case GL_TEXTURE_SWIZZLE_RGBA: for (int i = 0; i < 4; i++) params[i] = (GLint)t->swizzle[i]; break;
    case GL_TEXTURE_BORDER_COLOR: // GL: floats map to integers as signed normalised values
        for (int i = 0; i < 4; i++) params[i] = (GLint)std::lround(std::fmin(1.0, std::fmax(-1.0, (double)sp.borderColor[i])) * 2147483647.0);
        break;
    default: VSM_GL_ERROR(GL_INVALID_ENUM, "glGetTexParameteriv: unknown parameter");
    }
}


// ---- any-mod pass: the remaining parameter setters and getters ------------------------

// Sampler-object and texture parameters as GL values, for the getters. Returns 0 (with GL_INVALID_ENUM) for an
// unknown pname, else the number of values (4 for the border colour).
static int samplerParamValue(const SamplerParams &sp, GLenum pname, double v[4]) {
    switch (pname) {
    case GL_TEXTURE_MIN_FILTER: v[0] = sp.minFilter; return 1;
    case GL_TEXTURE_MAG_FILTER: v[0] = sp.magFilter; return 1;
    case GL_TEXTURE_WRAP_S: v[0] = sp.wrapS; return 1;
    case GL_TEXTURE_WRAP_T: v[0] = sp.wrapT; return 1;
    case GL_TEXTURE_WRAP_R: v[0] = sp.wrapR; return 1;
    case GL_TEXTURE_COMPARE_MODE: v[0] = sp.compareMode; return 1;
    case GL_TEXTURE_COMPARE_FUNC: v[0] = sp.compareFunc; return 1;
    case GL_TEXTURE_LOD_BIAS: v[0] = sp.lodBias; return 1;
    case GL_TEXTURE_MIN_LOD: v[0] = sp.minLod; return 1;
    case GL_TEXTURE_MAX_LOD: v[0] = sp.maxLod; return 1;
    case GL_TEXTURE_MAX_ANISOTROPY_EXT: v[0] = sp.maxAnisotropy; return 1;
    case GL_TEXTURE_BORDER_COLOR: for (int i = 0; i < 4; i++) v[i] = sp.borderColor[i]; return 4;
    default: VSM_GL_ERROR(GL_INVALID_ENUM, "glGet*Parameter*: unknown parameter"); return 0;
    }
}

static int textureParamValue(Texture *t, GLenum pname, double v[4]) {
    switch (pname) {
    case GL_TEXTURE_BASE_LEVEL: v[0] = t->baseLevel; return 1;
    case GL_TEXTURE_MAX_LEVEL: v[0] = t->maxLevel; return 1;
    case GL_TEXTURE_IMMUTABLE_FORMAT: v[0] = t->immutable ? 1 : 0; return 1;
    case GL_TEXTURE_SWIZZLE_R: case GL_TEXTURE_SWIZZLE_G: case GL_TEXTURE_SWIZZLE_B: case GL_TEXTURE_SWIZZLE_A:
        v[0] = t->swizzle[pname - GL_TEXTURE_SWIZZLE_R];
        return 1;
    case GL_TEXTURE_SWIZZLE_RGBA: for (int i = 0; i < 4; i++) v[i] = t->swizzle[i]; return 4;
    default: return samplerParamValue(t->sampler, pname, v);
    }
}

static Texture *paramTexture(GLenum target, const char *fn) {
    Texture *t = boundTexture(target);
    if (!t && g.error == GL_NO_ERROR) VSM_GL_ERROR(GL_INVALID_OPERATION, fn);
    return t;
}

void TexParameteriv(GLenum target, GLenum pname, const GLint *params) {
    Texture *t = paramTexture(target, "glTexParameteriv: no texture bound to target");
    if (!t) return;
    if (pname == GL_TEXTURE_BORDER_COLOR) {
        // Integer colours are normalised (GL: as a signed normalised value, 2^31 - 1 -> 1).
        GLfloat c[4];
        for (int i = 0; i < 4; i++) c[i] = (GLfloat)((double)params[i] / 2147483647.0);
        return setBorderColor(t->sampler, c);
    }
    if (setSwizzleVector(t, pname, params)) return;
    if (setTextureOnlyParam(t, pname, params[0])) return;
    setSamplerParam(t->sampler, pname, params[0], (GLfloat)params[0], "glTexParameteriv");
}

// glTexParameterIiv / Iuiv: as glTexParameteriv, except that the border colour is stored unconverted (it is meant for
// integer textures). Metal has three fixed border colours, so the colour is matched against them as floats
// (CONVENTIONS.md section 8); the raw values are what GL returns for the I getters, and are kept for them.
void TexParameterIiv(GLenum target, GLenum pname, const GLint *params) {
    Texture *t = paramTexture(target, "glTexParameterIiv: no texture bound to target");
    if (!t) return;
    if (pname == GL_TEXTURE_BORDER_COLOR) {
        GLfloat c[4];
        for (int i = 0; i < 4; i++) c[i] = (GLfloat)params[i];
        return setBorderColor(t->sampler, c);
    }
    if (setSwizzleVector(t, pname, params)) return;
    if (setTextureOnlyParam(t, pname, params[0])) return;
    setSamplerParam(t->sampler, pname, params[0], (GLfloat)params[0], "glTexParameterIiv");
}

void TexParameterIuiv(GLenum target, GLenum pname, const GLuint *params) {
    Texture *t = paramTexture(target, "glTexParameterIuiv: no texture bound to target");
    if (!t) return;
    if (pname == GL_TEXTURE_BORDER_COLOR) {
        GLfloat c[4];
        for (int i = 0; i < 4; i++) c[i] = (GLfloat)params[i];
        return setBorderColor(t->sampler, c);
    }
    if (setSwizzleVector(t, pname, (const GLint *)params)) return;
    if (setTextureOnlyParam(t, pname, (GLint)params[0])) return;
    setSamplerParam(t->sampler, pname, (GLint)params[0], (GLfloat)params[0], "glTexParameterIuiv");
}

void GetTexParameterfv(GLenum target, GLenum pname, GLfloat *params) {
    Texture *t = paramTexture(target, "glGetTexParameterfv: no texture bound to target");
    double v[4];
    int n = t ? textureParamValue(t, pname, v) : 0;
    for (int i = 0; i < n; i++) params[i] = (GLfloat)v[i];
}

void GetTexParameterIiv(GLenum target, GLenum pname, GLint *params) {
    Texture *t = paramTexture(target, "glGetTexParameterIiv: no texture bound to target");
    double v[4];
    int n = t ? textureParamValue(t, pname, v) : 0;
    for (int i = 0; i < n; i++) params[i] = (GLint)v[i];
}

void GetTexParameterIuiv(GLenum target, GLenum pname, GLuint *params) {
    Texture *t = paramTexture(target, "glGetTexParameterIuiv: no texture bound to target");
    double v[4];
    int n = t ? textureParamValue(t, pname, v) : 0;
    for (int i = 0; i < n; i++) params[i] = (GLuint)(int64_t)v[i];
}

static Sampler *samplerArg(GLuint sampler, const char *fn) {
    Sampler *s = g.samplers.get(sampler);
    if (!s) VSM_GL_ERROR(GL_INVALID_OPERATION, fn);
    return s;
}

void SamplerParameterf(GLuint sampler, GLenum pname, GLfloat param) {
    if (Sampler *s = samplerArg(sampler, "glSamplerParameterf: not a sampler object")) setSamplerParam(s->params, pname, (GLint)param, param, "glSamplerParameterf");
}
void SamplerParameterfv(GLuint sampler, GLenum pname, const GLfloat *params) {
    Sampler *s = samplerArg(sampler, "glSamplerParameterfv: not a sampler object");
    if (!s) return;
    if (pname == GL_TEXTURE_BORDER_COLOR) return setBorderColor(s->params, params);
    setSamplerParam(s->params, pname, (GLint)params[0], params[0], "glSamplerParameterfv");
}
void SamplerParameteriv(GLuint sampler, GLenum pname, const GLint *params) {
    Sampler *s = samplerArg(sampler, "glSamplerParameteriv: not a sampler object");
    if (!s) return;
    if (pname == GL_TEXTURE_BORDER_COLOR) {
        GLfloat c[4];
        for (int i = 0; i < 4; i++) c[i] = (GLfloat)((double)params[i] / 2147483647.0);
        return setBorderColor(s->params, c);
    }
    setSamplerParam(s->params, pname, params[0], (GLfloat)params[0], "glSamplerParameteriv");
}
void SamplerParameterIiv(GLuint sampler, GLenum pname, const GLint *params) {
    Sampler *s = samplerArg(sampler, "glSamplerParameterIiv: not a sampler object");
    if (!s) return;
    if (pname == GL_TEXTURE_BORDER_COLOR) {
        GLfloat c[4];
        for (int i = 0; i < 4; i++) c[i] = (GLfloat)params[i];
        return setBorderColor(s->params, c);
    }
    setSamplerParam(s->params, pname, params[0], (GLfloat)params[0], "glSamplerParameterIiv");
}
void SamplerParameterIuiv(GLuint sampler, GLenum pname, const GLuint *params) {
    Sampler *s = samplerArg(sampler, "glSamplerParameterIuiv: not a sampler object");
    if (!s) return;
    if (pname == GL_TEXTURE_BORDER_COLOR) {
        GLfloat c[4];
        for (int i = 0; i < 4; i++) c[i] = (GLfloat)params[i];
        return setBorderColor(s->params, c);
    }
    setSamplerParam(s->params, pname, (GLint)params[0], (GLfloat)params[0], "glSamplerParameterIuiv");
}

void GetSamplerParameterfv(GLuint sampler, GLenum pname, GLfloat *params) {
    Sampler *s = samplerArg(sampler, "glGetSamplerParameterfv: not a sampler object");
    double v[4];
    int n = s ? samplerParamValue(s->params, pname, v) : 0;
    for (int i = 0; i < n; i++) params[i] = (GLfloat)v[i];
}
void GetSamplerParameteriv(GLuint sampler, GLenum pname, GLint *params) {
    Sampler *s = samplerArg(sampler, "glGetSamplerParameteriv: not a sampler object");
    double v[4];
    int n = s ? samplerParamValue(s->params, pname, v) : 0;
    for (int i = 0; i < n; i++) params[i] = pname == GL_TEXTURE_BORDER_COLOR ? (GLint)llround(v[i] * 2147483647.0) : (GLint)v[i];
}
void GetSamplerParameterIiv(GLuint sampler, GLenum pname, GLint *params) {
    Sampler *s = samplerArg(sampler, "glGetSamplerParameterIiv: not a sampler object");
    double v[4];
    int n = s ? samplerParamValue(s->params, pname, v) : 0;
    for (int i = 0; i < n; i++) params[i] = (GLint)v[i];
}
void GetSamplerParameterIuiv(GLuint sampler, GLenum pname, GLuint *params) {
    Sampler *s = samplerArg(sampler, "glGetSamplerParameterIuiv: not a sampler object");
    double v[4];
    int n = s ? samplerParamValue(s->params, pname, v) : 0;
    for (int i = 0; i < n; i++) params[i] = (GLuint)(int64_t)v[i];
}

} // namespace gl
} // namespace vsm
