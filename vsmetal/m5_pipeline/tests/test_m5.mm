// M5 unit tests: vertex formats, descriptors, the pipeline and depth-stencil caches, dynamic state and no-op
// detection, on a real Metal device, offscreen, with the real M1-M4 and M7 modules. Draws are encoded by a small
// stand-in for M6 (drawTriangle below), which does what M6 will: ensurePass, drawIsNoOp, pipelineForDraw,
// applyDynamicState, vertex buffers / constant attributes, uniforms, draw.
//
// Run with MTL_DEBUG_LAYER=1 (and MTL_SHADER_VALIDATION=1): no validation message may appear.
// VSM_M5_NO_BENCH=1 skips the timings.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "m3_framebuffers/m3_internal.h"
#include "m5_pipeline/m5_internal.h"
#include "vsm_entrypoints.h"
#include "vsmetal.h"

using namespace vsm;
namespace G = vsm::gl;

static int gFail = 0, gChecks = 0;
#define CHECK(c, ...)                                                                                                \
    do {                                                                                                             \
        gChecks++;                                                                                                   \
        if (!(c)) {                                                                                                  \
            gFail++;                                                                                                 \
            fprintf(stderr, "FAIL %s:%d: %s: ", __FILE__, __LINE__, #c);                                             \
            fprintf(stderr, "" __VA_ARGS__);                                                                         \
            fprintf(stderr, "\n");                                                                                   \
        }                                                                                                            \
    } while (0)
#define CHECK_ERR(e) CHECK(G::GetError() == (GLenum)(e), "GL error")

static double nowNs() {
    using namespace std::chrono;
    return (double)duration_cast<nanoseconds>(steady_clock::now().time_since_epoch()).count();
}

// ---- GL helpers --------------------------------------------------------------------------------------------------
static GLuint shader(GLenum type, const std::string &src) {
    GLuint s = G::CreateShader(type);
    const GLchar *p = src.c_str();
    GLint len = (GLint)src.size();
    G::ShaderSource(s, 1, &p, &len);
    G::CompileShader(s);
    GLint ok = 0;
    G::GetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        char log[4096];
        G::GetShaderInfoLog(s, sizeof log, nullptr, log);
        fprintf(stderr, "compile failed:\n%s\n%s\n", src.c_str(), log);
        gFail++;
    }
    return s;
}
static GLuint program(const std::string &vs, const std::string &fs) {
    GLuint v = shader(GL_VERTEX_SHADER, vs), f = shader(GL_FRAGMENT_SHADER, fs);
    GLuint p = G::CreateProgram();
    G::AttachShader(p, v);
    G::AttachShader(p, f);
    G::LinkProgram(p);
    GLint ok = 0;
    G::GetProgramiv(p, GL_LINK_STATUS, &ok);
    if (!ok) {
        char log[4096];
        G::GetProgramInfoLog(p, sizeof log, nullptr, log);
        fprintf(stderr, "link failed:\n%s\n", log);
        gFail++;
    }
    G::DeleteShader(v);
    G::DeleteShader(f);
    return p;
}

// A fullscreen triangle from gl_VertexID (the engine's RenderFullscreenTriangle), plus whatever `body` adds.
static std::string vsFull(const std::string &decl, const std::string &body) {
    return "#version 330 core\n" + decl +
           "\nvoid main() {\n vec2 p = vec2((gl_VertexID & 1) * 4 - 1, (gl_VertexID & 2) * 2 - 1);\n gl_Position = vec4(p, 0.0, 1.0);\n" + body + "\n}\n";
}
static const char *kFsColor = "#version 330 core\nin vec4 v;\nout vec4 o;\nvoid main() { o = v; }\n";
static const char *kFsFlatInt = "#version 330 core\nflat in ivec4 vi;\nout vec4 o;\nvoid main() { o = vec4(vi); }\n";
static const char *kFsFlatUInt = "#version 330 core\nflat in uvec4 vi;\nout vec4 o;\nvoid main() { o = vec4(vi); }\n";

static GLuint makeTex(GLenum internal, GLenum format, GLenum type, int w, int h) {
    GLuint t;
    G::GenTextures(1, &t);
    G::BindTexture(GL_TEXTURE_2D, t);
    G::TexImage2D(GL_TEXTURE_2D, 0, (GLint)internal, w, h, 0, format, type, nullptr);
    G::TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    return t;
}
static GLuint makeFbo(std::vector<GLuint> colors, GLuint depth = 0) {
    GLuint f;
    G::GenFramebuffers(1, &f);
    G::BindFramebuffer(GL_FRAMEBUFFER, f);
    std::vector<GLenum> bufs;
    for (size_t i = 0; i < colors.size(); i++) {
        if (colors[i]) G::FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0 + (GLenum)i, GL_TEXTURE_2D, colors[i], 0);
        bufs.push_back(colors[i] ? GL_COLOR_ATTACHMENT0 + (GLenum)i : GL_NONE);
    }
    if (depth) G::FramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, depth, 0);
    G::DrawBuffers((GLsizei)bufs.size(), bufs.data());
    return f;
}

// Reads a whole level-0 image of a texture (after the frame has completed).
static std::vector<uint8_t> readTex(GLuint name, int bpp) {
    m3::endPass(m3::EndReason::Readback);
    cmd::commit(cmd::Wait::UntilCompleted);
    Texture *t = g.textures.get(name);
    std::vector<uint8_t> out;
    if (!t || !t->mtl) return out;
    const NSUInteger w = t->mtl.width, h = t->mtl.height;
    out.resize(w * h * bpp);
    if (t->mtl.storageMode == MTLStorageModeShared) {
        [t->mtl getBytes:out.data() bytesPerRow:w * bpp fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    } else {
        id<MTLBuffer> b = [dev.device newBufferWithLength:out.size() options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> cb = [dev.queue commandBuffer];
        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
        [be copyFromTexture:t->mtl sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1) toBuffer:b
            destinationOffset:0 destinationBytesPerRow:w * bpp destinationBytesPerImage:w * h * bpp];
        [be endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        memcpy(out.data(), b.contents, out.size());
    }
    return out;
}

// The stand-in for M6: one non-indexed draw of `count` vertices (and `instances` instances) with the current state.
// Returns false if M5 said the draw cannot or need not be made.
static bool draw(GLenum mode = GL_TRIANGLES, int count = 3, int instances = 1) {
    id<MTLRenderCommandEncoder> enc = m3::ensurePass();
    if (!enc) return false;
    if (m5::drawIsNoOp(mode)) return false;
    id<MTLRenderPipelineState> pso = m5::pipelineForDraw(topologyClass(mode));
    if (!pso) return false;
    [enc setRenderPipelineState:pso];
    m5::applyDynamicState(enc);
    Program *p = g.programPtr;
    const m4::Reflection *r = m4::reflection(p);
    VertexArray *vao = g.vertexArrayPtr;
    for (int ai = 0; ai < r->attribCount; ai++) {
        const m4::AttribInfo &a = r->attribs[ai];
        for (int c = 0; c < (a.columns ? a.columns : 1); c++) {
            const int loc = a.location + c;
            if (vao->attribs[loc].enabled) {
                Buffer *gb = vao->attribs[loc].buffer.get();
                id<MTLBuffer> b = m1::bufferForDraw(gb);
                [enc setVertexBuffer:b offset:gb->mtlOffset + vao->attribs[loc].offset atIndex:(NSUInteger)loc];
            } else {
                size_t off;
                id<MTLBuffer> b = m5::constantAttribute(a.base, &off);
                [enc setVertexBuffer:b offset:off atIndex:(NSUInteger)loc];
            }
        }
    }
    m4::bindUniforms(p, enc, true);
    MTLPrimitiveType pt = mode == GL_LINES ? MTLPrimitiveTypeLine : mode == GL_LINE_STRIP ? MTLPrimitiveTypeLineStrip : mode == GL_POINTS ? MTLPrimitiveTypePoint : MTLPrimitiveTypeTriangle;
    [enc drawPrimitives:pt vertexStart:0 vertexCount:(NSUInteger)count instanceCount:(NSUInteger)instances];
    g.dirty &= ~(uint64_t)(DIRTY_PROGRAM | DIRTY_VAO | DIRTY_TEXTURES | DIRTY_UNIFORM_BUFFERS); // M6's bits
    return true;
}

// ---- 1. vertex formats ----------------------------------------------------------------------------------------------

struct Row {
    GLenum type;
    int size;
    bool norm, ipointer;
    m4::AttribInfo::Base base;
};
static const char *tn(GLenum t) {
    switch (t) {
    case GL_FLOAT: return "FLOAT"; case GL_HALF_FLOAT: return "HALF"; case GL_UNSIGNED_BYTE: return "UBYTE"; case GL_BYTE: return "BYTE";
    case GL_UNSIGNED_SHORT: return "USHORT"; case GL_SHORT: return "SHORT"; case GL_INT: return "INT"; case GL_UNSIGNED_INT: return "UINT";
    case GL_INT_2_10_10_10_REV: return "INT_2_10_10_10_REV"; case GL_UNSIGNED_INT_2_10_10_10_REV: return "UINT_2_10_10_10_REV";
    case GL_UNSIGNED_INT_10F_11F_11F_REV: return "10F_11F_11F_REV"; default: return "?";
    }
}

static uint16_t toHalf(float f) {
    __fp16 h = (__fp16)f;
    uint16_t u;
    memcpy(&u, &h, 2);
    return u;
}

// Raw component values per type and what GL gives the shader for them (GL 4.4 rules for signed normalised:
// max(c / (2^(b-1) - 1), -1); `old` = GL 4.1's (2c + 1) / (2^b - 1)).
struct Data {
    uint8_t bytes[16];
    int elemSize;      // bytes per vertex
    float expect[4];   // what the shader input holds (missing components (0, 0, 0, 1))
    float old[4];      // GL 4.1 rule where it differs (signed normalised), else = expect
};
static Data dataFor(const Row &r) {
    Data d;
    memset(&d, 0, sizeof d);
    const float def[4] = {0, 0, 0, 1};
    for (int i = 0; i < 4; i++) d.expect[i] = d.old[i] = def[i];
    const int n = r.size;
    switch (r.type) {
    case GL_FLOAT: {
        const float v[4] = {1.5f, -2.25f, 3.0f, 0.125f};
        memcpy(d.bytes, v, 4 * n);
        d.elemSize = 4 * n;
        for (int i = 0; i < n; i++) d.expect[i] = d.old[i] = v[i];
        break;
    }
    case GL_HALF_FLOAT: {
        const float v[4] = {1.5f, -2.25f, 3.0f, 0.125f};
        for (int i = 0; i < n; i++) {
            uint16_t h = toHalf(v[i]);
            memcpy(d.bytes + 2 * i, &h, 2);
            d.expect[i] = d.old[i] = v[i];
        }
        d.elemSize = 2 * n;
        break;
    }
    case GL_UNSIGNED_BYTE: {
        const uint8_t v[4] = {0, 255, 128, 37};
        memcpy(d.bytes, v, n);
        d.elemSize = n;
        for (int i = 0; i < n; i++) d.expect[i] = d.old[i] = r.norm ? v[i] / 255.0f : (float)v[i];
        break;
    }
    case GL_BYTE: {
        const int8_t v[4] = {-128, 127, -1, 37};
        memcpy(d.bytes, v, n);
        d.elemSize = n;
        for (int i = 0; i < n; i++) {
            d.expect[i] = r.norm ? fmaxf(v[i] / 127.0f, -1.0f) : (float)v[i];
            d.old[i] = r.norm ? (2.0f * v[i] + 1.0f) / 255.0f : (float)v[i];
            if (r.base == m4::AttribInfo::UInt) d.expect[i] = d.old[i] = (float)(uint32_t)(int32_t)v[i]; // sign-extended bits
        }
        break;
    }
    case GL_UNSIGNED_SHORT: {
        const uint16_t v[4] = {0, 65535, 32768, 1234};
        memcpy(d.bytes, v, 2 * n);
        d.elemSize = 2 * n;
        for (int i = 0; i < n; i++) d.expect[i] = d.old[i] = r.norm ? v[i] / 65535.0f : (float)v[i];
        break;
    }
    case GL_SHORT: {
        const int16_t v[4] = {-32768, 32767, -1, 1234};
        memcpy(d.bytes, v, 2 * n);
        d.elemSize = 2 * n;
        for (int i = 0; i < n; i++) {
            d.expect[i] = r.norm ? fmaxf(v[i] / 32767.0f, -1.0f) : (float)v[i];
            d.old[i] = r.norm ? (2.0f * v[i] + 1.0f) / 65535.0f : (float)v[i];
            if (r.base == m4::AttribInfo::UInt) d.expect[i] = d.old[i] = (float)(uint32_t)(int32_t)v[i]; // sign-extended bits
        }
        break;
    }
    case GL_INT: {
        const int32_t v[4] = {-100000, 7, -1, 123456};
        memcpy(d.bytes, v, 4 * n);
        d.elemSize = 4 * n;
        // For a uint input the same bits are read as uint.
        for (int i = 0; i < n; i++) d.expect[i] = d.old[i] = r.base == m4::AttribInfo::UInt ? (float)(uint32_t)v[i] : (float)v[i];
        break;
    }
    case GL_UNSIGNED_INT: {
        // For an int input the same bits are read as int (the game feeds `in int renderFlags` with UNSIGNED_INT data).
        const uint32_t v[4] = {0, 4000000000u, 1, 123456};
        memcpy(d.bytes, v, 4 * n);
        d.elemSize = 4 * n;
        for (int i = 0; i < n; i++) d.expect[i] = d.old[i] = r.base == m4::AttribInfo::Int ? (float)(int32_t)v[i] : (float)v[i];
        break;
    }
    case GL_INT_2_10_10_10_REV: {
        const int c[4] = {-512, 511, -1, 1};
        uint32_t p = (uint32_t)(c[0] & 1023) | (uint32_t)(c[1] & 1023) << 10 | (uint32_t)(c[2] & 1023) << 20 | (uint32_t)(c[3] & 3) << 30;
        memcpy(d.bytes, &p, 4);
        d.elemSize = 4;
        const float m[4] = {511, 511, 511, 1};
        const float mm[4] = {1023, 1023, 1023, 3};
        for (int i = 0; i < 4; i++) {
            d.expect[i] = fmaxf(c[i] / m[i], -1.0f);
            d.old[i] = (2.0f * c[i] + 1.0f) / mm[i];
        }
        break;
    }
    case GL_UNSIGNED_INT_2_10_10_10_REV: {
        const uint32_t c[4] = {1023, 0, 512, 2};
        uint32_t p = c[0] | c[1] << 10 | c[2] << 20 | c[3] << 30;
        memcpy(d.bytes, &p, 4);
        d.elemSize = 4;
        const float m[4] = {1023, 1023, 1023, 3};
        for (int i = 0; i < 4; i++) d.expect[i] = d.old[i] = c[i] / m[i];
        break;
    }
    case GL_UNSIGNED_INT_10F_11F_11F_REV: {
        // r = 1.0 (11-bit: exponent 15 << 6), g = 0.5 (exponent 14), b = 2.0 (10-bit: exponent 16 << 5)
        uint32_t p = (15u << 6) | (14u << 6) << 11 | (16u << 5) << 22;
        memcpy(d.bytes, &p, 4);
        d.elemSize = 4;
        d.expect[0] = d.old[0] = 1.0f;
        d.expect[1] = d.old[1] = 0.5f;
        d.expect[2] = d.old[2] = 2.0f;
        break;
    }
    }
    return d;
}

static void testFormatTable() {
    char why[256];
    auto f = [&](GLenum type, int size, bool norm, bool integer, m4::AttribInfo::Base b) {
        VertexAttribLayout a{};
        a.enabled = 1;
        a.size = (uint8_t)size;
        a.normalized = norm;
        a.integer = integer;
        a.type = (uint16_t)type;
        why[0] = 0;
        return m5i::vertexFormat(a, b, why, sizeof why);
    };
    using B = m4::AttribInfo;
    CHECK(f(GL_FLOAT, 3, false, false, B::Float) == MTLVertexFormatFloat3);
    CHECK(f(GL_UNSIGNED_BYTE, 4, true, false, B::Float) == MTLVertexFormatUChar4Normalized);
    CHECK(f(GL_UNSIGNED_BYTE, 1, true, false, B::Float) == MTLVertexFormatUCharNormalized);
    CHECK(f(GL_SHORT, 2, false, false, B::Float) == MTLVertexFormatShort2);
    CHECK(f(GL_INT, 4, false, false, B::Float) == MTLVertexFormatInt4);
    CHECK(f(GL_UNSIGNED_INT, 1, false, true, B::Int) == MTLVertexFormatInt, "UNSIGNED_INT into an int input is read as Int");
    CHECK(f(GL_INT, 2, false, true, B::UInt) == MTLVertexFormatUInt2);
    CHECK(f(GL_INT_2_10_10_10_REV, 4, true, false, B::Float) == MTLVertexFormatInt1010102Normalized);
    CHECK(f(GL_HALF_FLOAT, 2, false, false, B::Float) == MTLVertexFormatHalf2);
    CHECK(f(GL_UNSIGNED_INT_10F_11F_11F_REV, 3, false, false, B::Float) == MTLVertexFormatFloatRG11B10);
    // Unsupported, with a reason naming the combination.
    CHECK(f(GL_DOUBLE, 3, false, false, B::Float) == MTLVertexFormatInvalid && strstr(why, "GL_DOUBLE"), "%s", why);
    CHECK(f(GL_FIXED, 2, false, false, B::Float) == MTLVertexFormatInvalid && strstr(why, "GL_FIXED"), "%s", why);
    CHECK(f(GL_INT, 4, true, false, B::Float) == MTLVertexFormatInvalid && strstr(why, "normalised 32-bit"), "%s", why);
    CHECK(f(GL_INT_2_10_10_10_REV, 4, false, false, B::Float) == MTLVertexFormatInvalid, "%s", why);
    // 8/16-bit data of the other signedness into an integer input: the data's format, with M4's feed variant
    //.
    CHECK(f(GL_UNSIGNED_BYTE, 4, false, true, B::Int) == MTLVertexFormatUChar4, "%s", why);
    CHECK(f(GL_SHORT, 1, false, true, B::UInt) == MTLVertexFormatShort, "%s", why);
    CHECK(f(GL_FLOAT, 1, false, false, B::Int) == MTLVertexFormatInvalid, "%s", why);
    CHECK(f(GL_UNSIGNED_INT_10F_11F_11F_REV, 4, false, false, B::Float) == MTLVertexFormatInvalid, "%s", why);
}

// Every supported row through a real pipeline and a real draw: the value the shader receives, read back from an
// RGBA32F target, against GL's conversion. Twice: tightly packed and misaligned (odd offset, odd stride), which is
// how Metal's alignment rules for vertex fetch are checked.
static int gRowsOk = 0, gRowsTotal = 0, gRowsOldRuleDiffer = 0;
static void testFormatRows() {
    GLuint target = makeTex(GL_RGBA32F, GL_RGBA, GL_FLOAT, 4, 4);
    GLuint fbo = makeFbo({target});
    G::Viewport(0, 0, 4, 4);
    std::vector<Row> rows;
    using B = m4::AttribInfo;
    for (int n = 1; n <= 4; n++) {
        rows.push_back({GL_FLOAT, n, false, false, B::Float});
        rows.push_back({GL_HALF_FLOAT, n, false, false, B::Float});
        for (GLenum t : {GL_UNSIGNED_BYTE, GL_BYTE, GL_UNSIGNED_SHORT, GL_SHORT}) {
            rows.push_back({t, n, true, false, B::Float});
            rows.push_back({t, n, false, false, B::Float});
        }
        rows.push_back({GL_INT, n, false, false, B::Float});
        rows.push_back({GL_UNSIGNED_INT, n, false, false, B::Float});
        for (GLenum t : {GL_BYTE, GL_SHORT, GL_INT, GL_UNSIGNED_INT, GL_UNSIGNED_BYTE, GL_UNSIGNED_SHORT}) rows.push_back({t, n, false, true, B::Int});
        for (GLenum t : {GL_UNSIGNED_BYTE, GL_UNSIGNED_SHORT, GL_UNSIGNED_INT, GL_INT, GL_BYTE, GL_SHORT}) rows.push_back({t, n, false, true, B::UInt});
    }
    rows.push_back({GL_INT_2_10_10_10_REV, 4, true, false, B::Float});
    rows.push_back({GL_UNSIGNED_INT_2_10_10_10_REV, 4, true, false, B::Float});
    // GL_UNSIGNED_INT_10F_11F_11F_REV: M5 maps it (checked above), but it is not a vertex type in Apple's GL 4.1
    // (GL_INVALID_ENUM, measured), so core refuses it and it is not drawn here.

    GLuint progF = program(vsFull("layout(location = 1) in vec4 a;\nout vec4 v;", " v = a;"), kFsColor);
    GLuint progI = program(vsFull("layout(location = 1) in ivec4 a;\nflat out ivec4 vi;", " vi = a;"), kFsFlatInt);
    GLuint progU = program(vsFull("layout(location = 1) in uvec4 a;\nflat out uvec4 vi;", " vi = a;"), kFsFlatUInt);
    GLuint vao, vbo;
    G::GenVertexArrays(1, &vao);
    G::BindVertexArray(vao);
    G::GenBuffers(1, &vbo);
    G::BindBuffer(GL_ARRAY_BUFFER, vbo);
    for (const Row &r : rows) {
        for (int misaligned = 0; misaligned < 2; misaligned++) {
            gRowsTotal++;
            Data d = dataFor(r);
            const int offset = misaligned ? 1 : 0, stride = misaligned ? d.elemSize + 1 : d.elemSize;
            uint8_t buf[256] = {};
            for (int v = 0; v < 3; v++) memcpy(buf + offset + v * stride, d.bytes, d.elemSize);
            G::BufferData(GL_ARRAY_BUFFER, sizeof buf, buf, GL_STATIC_DRAW);
            const GLint glSize = r.size;
            if (r.ipointer) G::VertexAttribIPointer(1, glSize, r.type, misaligned ? stride : 0, (const void *)(uintptr_t)offset);
            else G::VertexAttribPointer(1, glSize, r.type, r.norm, misaligned ? stride : 0, (const void *)(uintptr_t)offset);
            G::EnableVertexAttribArray(1);
            G::UseProgram(r.base == B::Float ? progF : r.base == B::Int ? progI : progU);
            CHECK_ERR(GL_NO_ERROR);
            G::BindFramebuffer(GL_FRAMEBUFFER, fbo);
            bool drawn = draw();
            CHECK(drawn, "%s x%d%s%s into %d: no pipeline", tn(r.type), r.size, r.norm ? " norm" : "", r.ipointer ? " I" : "", (int)r.base);
            std::vector<uint8_t> px = readTex(target, 16);
            float got[4];
            memcpy(got, px.data() + 16 * 5, 16); // pixel (1, 1)
            bool ok = drawn, okOld = drawn;
            for (int i = 0; i < 4; i++) {
                if (fabsf(got[i] - d.expect[i]) > 1e-6f * fmaxf(1.0f, fabsf(d.expect[i]))) ok = false;
                if (fabsf(got[i] - d.old[i]) > 1e-6f * fmaxf(1.0f, fabsf(d.old[i]))) okOld = false;
            }
            if (memcmp(d.expect, d.old, sizeof d.old) && ok && !okOld) gRowsOldRuleDiffer += !misaligned;
            gRowsOk += ok;
            CHECK(ok, "%s x%d%s%s base %d %s: got (%g %g %g %g) expected (%g %g %g %g)", tn(r.type), r.size, r.norm ? " norm" : "",
                  r.ipointer ? " IPointer" : "", (int)r.base, misaligned ? "misaligned" : "packed", got[0], got[1], got[2], got[3], d.expect[0],
                  d.expect[1], d.expect[2], d.expect[3]);
        }
    }
    printf("  vertex formats: %d of %d rows (packed and misaligned) give GL's value; signed normalised rows follow GL 4.2+ (c/max), "
           "not GL 4.1's (2c+1)/(2^b-1): %d rows would differ under the old rule\n",
           gRowsOk, gRowsTotal, gRowsOldRuleDiffer);

    // Unsupported combinations: no pipeline, GL_INVALID_OPERATION once, the draw skipped.
    // (normalised GL_INT, GL_FIXED and GL_DOUBLE are drawn now, converted by M6; converted data into an integer
    // input stays refused.)
    G::UseProgram(progI);
    G::VertexAttribPointer(1, 4, GL_FIXED, GL_FALSE, 0, nullptr);
    CHECK(!draw(), "GL_FIXED data into an int input");
    CHECK_ERR(GL_INVALID_OPERATION);
    CHECK(!draw(), "still skipped");
    CHECK_ERR(GL_NO_ERROR); // the error is raised once per distinct state, not at every draw
    G::UseProgram(progI);
    G::VertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 0, nullptr);
    CHECK(!draw(), "float data into an int input");
    CHECK_ERR(GL_INVALID_OPERATION);

    // A float input the vertex array does not enable reads (0, 0, 0, 1); an int input too.
    GLuint vao2; // glDisableVertexAttribArray is not in the inventory: a fresh VAO has nothing enabled
    G::GenVertexArrays(1, &vao2);
    G::BindVertexArray(vao2);
    for (GLuint p : {progF, progI, progU}) {
        G::UseProgram(p);
        CHECK(draw(), "constant attribute draw");
        std::vector<uint8_t> px = readTex(target, 16);
        float got[4];
        memcpy(got, px.data() + 16 * 5, 16);
        CHECK(got[0] == 0 && got[1] == 0 && got[2] == 0 && got[3] == 1, "disabled attribute: got (%g %g %g %g)", got[0], got[1], got[2], got[3]);
        uint32_t im;
        CHECK(m5::constantInputMask(&im) == 0x2u && im == (p == progF ? 0u : 0x2u), "constantInputMask");
    }
    G::UseProgram(0);
    G::DeleteProgram(progF);
    G::DeleteProgram(progI);
    G::DeleteProgram(progU);
    G::DeleteBuffers(1, &vbo);
    G::DeleteVertexArrays(1, &vao);
    G::DeleteVertexArrays(1, &vao2);
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    G::DeleteFramebuffers(1, &fbo);
    G::DeleteTextures(1, &target);
    CHECK_ERR(GL_NO_ERROR);
}

// The instanced mat4 of the `instanced` program: four consecutive locations, divisor 1.
static void testMat4Instanced() {
    GLuint target = makeTex(GL_RGBA32F, GL_RGBA, GL_FLOAT, 4, 4);
    GLuint fbo = makeFbo({target});
    G::Viewport(0, 0, 4, 4);
    GLuint p = program(vsFull("layout(location = 2) in mat4 m;\nlayout(location = 1) in vec4 c;\nout vec4 v;", " v = m * c;"), kFsColor);
    GLuint vao, vb[2];
    G::GenVertexArrays(1, &vao);
    G::BindVertexArray(vao);
    G::GenBuffers(2, vb);
    // Per-instance matrix (column major): scale x by 2, translate y by 3.
    const float m[16] = {2, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 3, 0, 1};
    G::BindBuffer(GL_ARRAY_BUFFER, vb[0]);
    G::BufferData(GL_ARRAY_BUFFER, sizeof m, m, GL_STATIC_DRAW);
    for (int c = 0; c < 4; c++) {
        G::VertexAttribPointer(2 + c, 4, GL_FLOAT, GL_FALSE, 64, (const void *)(uintptr_t)(16 * c));
        G::VertexAttribDivisor(2 + c, 1);
        G::EnableVertexAttribArray(2 + c);
    }
    const float cv[12] = {1, 1, 0, 1, 1, 1, 0, 1, 1, 1, 0, 1};
    G::BindBuffer(GL_ARRAY_BUFFER, vb[1]);
    G::BufferData(GL_ARRAY_BUFFER, sizeof cv, cv, GL_STATIC_DRAW);
    G::VertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 0, nullptr);
    G::EnableVertexAttribArray(1);
    G::UseProgram(p);
    CHECK(draw(GL_TRIANGLES, 3, 1), "instanced mat4");
    std::vector<uint8_t> px = readTex(target, 16);
    float got[4];
    memcpy(got, px.data() + 16 * 5, 16);
    CHECK(got[0] == 2 && got[1] == 4 && got[2] == 0 && got[3] == 1, "mat4 per instance: got (%g %g %g %g)", got[0], got[1], got[2], got[3]);
    const m5i::Entry *e = m5i::currentEntry();
    CHECK(e && e->desc.attr[3].step == MTLVertexStepFunctionPerInstance && e->desc.attr[3].rate == 1 && e->desc.attr[5].stride == 64, "descriptor");
    G::UseProgram(0);
    G::DeleteProgram(p);
    G::DeleteBuffers(2, vb);
    G::DeleteVertexArrays(1, &vao);
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    G::DeleteFramebuffers(1, &fbo);
    G::DeleteTextures(1, &target);
    CHECK_ERR(GL_NO_ERROR);
}

// ---- 2. descriptor contents with fake inputs -----------------------------------------------------------------------

static id<MTLFunction> mslFunction(NSString *src, NSString *name) {
    NSError *e = nil;
    id<MTLLibrary> l = [dev.device newLibraryWithSource:src options:nil error:&e];
    if (!l) fprintf(stderr, "MSL: %s\n", e.localizedDescription.UTF8String);
    return [l newFunctionWithName:name];
}

static void testDescriptor() {
    // Fake reflection: float vec3 at 0, int at 1, mat4 at 4..7; fragment writes outputs 0 and 2.
    m4::AttribInfo attribs[3] = {{0, 3, 1, m4::AttribInfo::Float}, {1, 1, 1, m4::AttribInfo::Int}, {4, 4, 4, m4::AttribInfo::Float}};
    m4::Reflection r{};
    r.attribs = attribs;
    r.attribCount = 3;
    r.fragmentOutputMask = 0b101;
    VertexLayout l;
    memset(&l, 0, sizeof l);
    l.enabledMask = 0b11 | 0b10000; // 0, 1, 4 enabled; 5..7 not
    l.attribs[0] = {1, 3, 0, 0, GL_FLOAT, 0, 12};
    l.attribs[1] = {1, 1, 0, 1, GL_UNSIGNED_INT, 0, 4};
    l.attribs[4] = {1, 4, 0, 0, GL_FLOAT, 1, 64};
    l.attribs[9] = {1, 2, 0, 0, GL_FLOAT, 0, 8}; // enabled in the layout struct but not read: must not appear
    l.enabledMask |= 1u << 9;
    PassLayout pass;
    memset(&pass, 0, sizeof pass);
    pass.color[0] = MTLPixelFormatRGBA8Unorm;
    pass.color[1] = MTLPixelFormatRGBA16Float;
    pass.color[2] = MTLPixelFormatRGBA8Unorm;
    pass.color[3] = MTLPixelFormatR32Uint;
    pass.colorCount = 4;
    pass.alphaIsOneMask = 0b100;
    pass.depth = MTLPixelFormatDepth32Float;
    pass.sampleCount = 1;
    pass.id = 999;
    BlendKey bk;
    memset(&bk, 0, sizeof bk);
    for (int i = 0; i < 4; i++) {
        bk.target[i] = {1, 0xF, GL_SRC_ALPHA, GL_ONE_MINUS_DST_ALPHA, GL_DST_ALPHA, GL_SRC_ALPHA_SATURATE, GL_FUNC_ADD, GL_FUNC_ADD};
    }
    bk.target[1].eqRGB = GL_MAX;
    m5i::PipelineDesc d;
    char why[256];
    id<MTLFunction> fake = mslFunction(@"#include <metal_stdlib>\nvertex float4 v0() { return float4(0); }", @"v0");
    CHECK(m5i::describe(r, fake, fake, l, pass, bk, false, false, &d, why, sizeof why), "%s", why);
    CHECK(d.attrMask == (0b11u | 0xF0u), "read locations only: 0x%x", d.attrMask);
    CHECK(d.constantMask == 0xE0u, "mat4 columns 5..7 constant: 0x%x", d.constantMask);
    CHECK(d.attr[0].format == MTLVertexFormatFloat3 && d.attr[0].stride == 12 && d.attr[0].step == MTLVertexStepFunctionPerVertex && d.attr[0].rate == 1);
    CHECK(d.attr[1].format == MTLVertexFormatInt, "uint data into int input");
    CHECK(d.attr[4].step == MTLVertexStepFunctionPerInstance && d.attr[4].rate == 1 && d.attr[4].stride == 64);
    CHECK(d.attr[5].step == MTLVertexStepFunctionConstant && d.attr[5].format == MTLVertexFormatFloat4 && d.attr[5].stride == 16 && d.attr[5].rate == 0);
    CHECK(d.attr[9].format == 0);
    // colour 0: blend as given
    CHECK(d.color[0].blend && d.color[0].writeMask == MTLColorWriteMaskAll && d.color[0].srcRGB == MTLBlendFactorSourceAlpha &&
          d.color[0].dstRGB == MTLBlendFactorOneMinusDestinationAlpha && d.color[0].srcA == MTLBlendFactorDestinationAlpha &&
          d.color[0].dstA == MTLBlendFactorSourceAlphaSaturated);
    // colour 1: not written by the fragment function -> mask 0, no blending
    CHECK(d.color[1].format == MTLPixelFormatRGBA16Float && d.color[1].writeMask == 0 && !d.color[1].blend);
    // colour 2: RGB-only -> no alpha write; destination-alpha factors rewritten
    CHECK(d.color[2].writeMask == (MTLColorWriteMaskRed | MTLColorWriteMaskGreen | MTLColorWriteMaskBlue));
    CHECK(d.color[2].dstRGB == MTLBlendFactorZero && d.color[2].srcA == MTLBlendFactorOne && d.color[2].dstA == MTLBlendFactorOne,
          "alphaIsOne factors %u %u %u", d.color[2].dstRGB, d.color[2].srcA, d.color[2].dstA);
    // colour 3: integer format, not written -> mask 0 (and integer formats never blend)
    CHECK(!d.color[3].blend);
    CHECK(d.depthFormat == MTLPixelFormatDepth32Float && d.stencilFormat == 0 && d.sampleCount == 1);
    // MIN/MAX canonical factors
    r.fragmentOutputMask = 0b1111;
    CHECK(m5i::describe(r, fake, fake, l, pass, bk, false, false, &d, why, sizeof why));
    CHECK(d.color[1].blend && d.color[1].opRGB == MTLBlendOperationMax && d.color[1].srcRGB == MTLBlendFactorOne && d.color[1].dstRGB == MTLBlendFactorOne);
    CHECK(!d.color[3].blend && d.color[3].writeMask == MTLColorWriteMaskAll, "integer attachment: written, not blended (GL)");
    // vertex input beyond location 15
    m4::AttribInfo far[1] = {{14, 4, 4, m4::AttribInfo::Float}};
    r.attribs = far;
    r.attribCount = 1;
    CHECK(!m5i::describe(r, fake, fake, l, pass, bk, false, false, &d, why, sizeof why) && strstr(why, "beyond"));
}

// Every blend factor in every slot and every equation creates a pipeline (RGBA8 and RGBA16F; SRC1 factors with a
// dual-source fragment function), and the inventory's combinations create pipelines through the full GL path.
static void testAllBlendFactorsCreate() {
    NSString *src = @"#include <metal_stdlib>\nusing namespace metal;\nstruct VO { float4 p [[position]]; };\n"
                     "vertex VO vmain(uint id [[vertex_id]]) { VO o; o.p = float4(0, 0, 0, 1); return o; }\n"
                     "struct FO { float4 c [[color(0), index(0)]]; float4 c1 [[color(0), index(1)]]; };\n"
                     "fragment FO fdual() { FO o; o.c = float4(1); o.c1 = float4(0.5); return o; }\n"
                     "fragment float4 fone() { return float4(1); }\n";
    id<MTLFunction> v = mslFunction(src, @"vmain"), fd = mslFunction(src, @"fdual"), f1 = mslFunction(src, @"fone");
    const GLenum factors[19] = {GL_ZERO, GL_ONE, GL_SRC_COLOR, GL_ONE_MINUS_SRC_COLOR, GL_DST_COLOR, GL_ONE_MINUS_DST_COLOR, GL_SRC_ALPHA,
                                GL_ONE_MINUS_SRC_ALPHA, GL_DST_ALPHA, GL_ONE_MINUS_DST_ALPHA, GL_CONSTANT_COLOR, GL_ONE_MINUS_CONSTANT_COLOR,
                                GL_CONSTANT_ALPHA, GL_ONE_MINUS_CONSTANT_ALPHA, GL_SRC_ALPHA_SATURATE, GL_SRC1_COLOR, GL_ONE_MINUS_SRC1_COLOR,
                                GL_SRC1_ALPHA, GL_ONE_MINUS_SRC1_ALPHA};
    const GLenum eqs[5] = {GL_FUNC_ADD, GL_FUNC_SUBTRACT, GL_FUNC_REVERSE_SUBTRACT, GL_MIN, GL_MAX};
    m4::Reflection r{};
    r.fragmentOutputMask = 1;
    VertexLayout l;
    memset(&l, 0, sizeof l);
    int made = 0, failedN = 0;
    for (MTLPixelFormat pf : {MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA16Float, MTLPixelFormatRGBA32Float}) {
        PassLayout pass;
        memset(&pass, 0, sizeof pass);
        pass.color[0] = pf;
        pass.colorCount = 1;
        pass.sampleCount = 1;
        for (int slot = 0; slot < 4; slot++)
            for (int fi = 0; fi < 19; fi++)
                for (int ei = 0; ei < 5; ei++) {
                    BlendKey bk;
                    memset(&bk, 0, sizeof bk);
                    bk.target[0] = {1, 0xF, GL_ONE, GL_ZERO, GL_ONE, GL_ZERO, (uint16_t)eqs[ei], (uint16_t)eqs[ei]};
                    uint16_t *s = slot == 0 ? &bk.target[0].srcRGB : slot == 1 ? &bk.target[0].dstRGB : slot == 2 ? &bk.target[0].srcAlpha : &bk.target[0].dstAlpha;
                    *s = (uint16_t)factors[fi];
                    m5i::PipelineDesc d;
                    char why[256];
                    const bool dual = fi >= 15;
                    id<MTLFunction> f = dual ? fd : f1;
                    m5i::describe(r, v, f, l, pass, bk, false, false, &d, why, sizeof why);
                    NSError *err = nil;
                    id<MTLRenderPipelineState> p = [dev.device newRenderPipelineStateWithDescriptor:m5i::descriptorFor(d, v, f) error:&err];
                    if (p) made++;
                    else {
                        failedN++;
                        fprintf(stderr, "blend factor %d slot %d eq %d pf %d: %s\n", fi, slot, ei, (int)pf, err.localizedDescription.UTF8String);
                    }
                }
    }
    CHECK(failedN == 0, "%d of %d", failedN, made + failedN);
    printf("  blend: all 19 factors x 4 slots x 5 equations on RGBA8, RGBA16F, RGBA32F: %d pipelines created, %d failed\n", made, failedN);
}

// ---- 3. cache identity through the full GL path ------------------------------------------------------------------

static void testCacheIdentity() {
    GLuint c0 = makeTex(GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, 8, 8), c1 = makeTex(GL_RGBA16F, GL_RGBA, GL_FLOAT, 8, 8);
    GLuint c2 = makeTex(GL_RGB8, GL_RGB, GL_UNSIGNED_BYTE, 8, 8);
    GLuint d0 = makeTex(GL_DEPTH_COMPONENT32, GL_DEPTH_COMPONENT, GL_FLOAT, 8, 8);
    GLuint fbA = makeFbo({c0, c1}, d0), fbB = makeFbo({c1}), fbC = makeFbo({c2});
    GLuint pA = program(vsFull("layout(location = 0) in vec3 pos;\nlayout(location = 1) in vec4 col;\nout vec4 v;", " v = col + vec4(pos, 0.0);"),
                        "#version 330 core\nin vec4 v;\nlayout(location = 0) out vec4 o0;\nlayout(location = 1) out vec4 o1;\nvoid main() { o0 = v; o1 = v * 2.0; }\n");
    GLuint pB = program(vsFull("layout(location = 0) in vec3 pos;\nlayout(location = 1) in vec4 col;\nout vec4 v;", " v = col - vec4(pos, 0.0);"),
                        "#version 330 core\nin vec4 v;\nlayout(location = 0) out vec4 o0;\nvoid main() { o0 = v; }\n");
    GLuint vao, vb[3];
    G::GenVertexArrays(1, &vao);
    G::BindVertexArray(vao);
    G::GenBuffers(3, vb);
    for (int i = 0; i < 3; i++) {
        G::BindBuffer(GL_ARRAY_BUFFER, vb[i]);
        G::BufferData(GL_ARRAY_BUFFER, 256, nullptr, GL_STATIC_DRAW);
    }
    G::BindBuffer(GL_ARRAY_BUFFER, vb[0]);
    G::VertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 0, nullptr);
    G::BindBuffer(GL_ARRAY_BUFFER, vb[1]);
    G::VertexAttribPointer(1, 4, GL_UNSIGNED_BYTE, GL_TRUE, 0, nullptr);
    G::BindBuffer(GL_ARRAY_BUFFER, vb[2]);
    G::VertexAttribPointer(5, 2, GL_FLOAT, GL_FALSE, 0, nullptr); // not read by either program
    G::EnableVertexAttribArray(0);
    G::EnableVertexAttribArray(1);
    G::EnableVertexAttribArray(5);
    G::UseProgram(pA);
    G::BindFramebuffer(GL_FRAMEBUFFER, fbA);
    G::Enable(GL_BLEND);
    G::BlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
    G::Viewport(0, 0, 8, 8);
    auto pso = []() -> id<MTLRenderPipelineState> {
        if (!m3::ensurePass()) return nil;
        return m5::pipelineForDraw(MTLPrimitiveTopologyClassTriangle);
    };
    // M3 normally attaches only the images a pass's draws need, so a depth-test change can change the pass layout
    // (part of the pipeline key). This test is about the key alone: every pass attaches everything.
    m3::gAttachAll = true;
    const uint64_t created0 = m5i::gCounters.created;
    id<MTLRenderPipelineState> base = pso();
    CHECK(base != nil);
    CHECK(pso() == base, "equal state, same pipeline");
    const uint64_t fast0 = m5i::gCounters.fastHits;
    CHECK(pso() == base && m5i::gCounters.fastHits == fast0 + 1, "one-entry check");

    struct Change { const char *what; void (*apply)(); void (*restore)(); bool splits; };
    static GLuint sA, sB, sFbA, sFbB, sVb2;
    sA = pA; sB = pB; sFbA = fbA; sFbB = fbB; sVb2 = vb[2];
    const Change changes[] = {
        {"program", [] { G::UseProgram(sB); }, [] { G::UseProgram(sA); }, true},
        {"read attribute type", [] { G::VertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 0, nullptr); },
         [] { G::VertexAttribPointer(1, 4, GL_UNSIGNED_BYTE, GL_TRUE, 0, nullptr); }, true},
        {"read attribute stride", [] { G::VertexAttribPointer(1, 4, GL_UNSIGNED_BYTE, GL_TRUE, 8, nullptr); },
         [] { G::VertexAttribPointer(1, 4, GL_UNSIGNED_BYTE, GL_TRUE, 0, nullptr); }, true},
        {"read attribute divisor", [] { G::VertexAttribDivisor(1, 1); }, [] { G::VertexAttribDivisor(1, 0); }, true},
        {"framebuffer formats", [] { G::BindFramebuffer(GL_FRAMEBUFFER, sFbB); }, [] { G::BindFramebuffer(GL_FRAMEBUFFER, sFbA); }, true},
        {"blend off", [] { G::Disable(GL_BLEND); }, [] { G::Enable(GL_BLEND); }, true},
        {"blend func", [] { G::BlendFunc(GL_ONE, GL_ONE); }, [] { G::BlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA); }, true},
        {"blend func of draw buffer 1", [] { G::BlendFunci(1, GL_DST_COLOR, GL_ZERO); }, [] { G::BlendFunci(1, GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA); }, true},
        {"blend equation", [] { G::BlendEquation(GL_FUNC_REVERSE_SUBTRACT); }, [] { G::BlendEquation(GL_FUNC_ADD); }, true},
        {"colour mask", [] { G::ColorMask(1, 1, 1, 0); }, [] { G::ColorMask(1, 1, 1, 1); }, true},
        // These must not split.
        {"stride of an unread attribute", [] { G::BindBuffer(GL_ARRAY_BUFFER, sVb2); G::VertexAttribPointer(5, 2, GL_FLOAT, GL_FALSE, 16, nullptr); },
         [] { G::BindBuffer(GL_ARRAY_BUFFER, sVb2); G::VertexAttribPointer(5, 2, GL_FLOAT, GL_FALSE, 0, nullptr); }, false},
        {"buffer rebinding", [] { G::BindBuffer(GL_ARRAY_BUFFER, sVb2); G::VertexAttribPointer(1, 4, GL_UNSIGNED_BYTE, GL_TRUE, 0, nullptr); },
         [] { G::BindBuffer(GL_ARRAY_BUFFER, 0); }, false},
        {"depth state", [] { G::Enable(GL_DEPTH_TEST); G::DepthFunc(GL_LEQUAL); }, [] { G::Disable(GL_DEPTH_TEST); G::DepthFunc(GL_LESS); }, false},
        {"blend of draw buffer 7 (not in the pass)", [] { G::BlendFunci(7, GL_ONE, GL_ONE); }, [] { G::BlendFunci(7, GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA); }, false},
    };
    for (const Change &c : changes) {
        c.apply();
        id<MTLRenderPipelineState> p = pso();
        CHECK(p != nil, "%s", c.what);
        CHECK((p != base) == c.splits, "%s: %s", c.what, c.splits ? "must give another pipeline" : "must give the same pipeline");
        c.restore();
        CHECK(pso() == base, "%s: change and restore gives the first pipeline again", c.what);
        if (c.splits) {
            c.apply();
            CHECK(pso() == p, "%s: the second state is cached too", c.what);
            c.restore();
            pso();
        }
    }
    // Blend funcs of a draw buffer the fragment function does not write share the pipeline (L2), though L1 differs.
    G::UseProgram(pB); // writes output 0 only
    id<MTLRenderPipelineState> b0 = pso();
    const uint64_t l2 = m5i::gCounters.l2Hits;
    G::BlendFunci(1, GL_ONE, GL_ONE);
    CHECK(pso() == b0 && m5i::gCounters.l2Hits == l2 + 1, "unwritten draw buffer: same pipeline through the canonical key");
    G::BlendFunci(1, GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
    G::UseProgram(pA);
    // RGB-only attachment: different pipeline from RGBA8 with the same GL state (alpha not written).
    G::BindFramebuffer(GL_FRAMEBUFFER, fbC);
    id<MTLRenderPipelineState> pc = pso();
    CHECK(pc != nil && m5i::currentEntry()->desc.color[0].writeMask == 0xE, "alphaIsOne write mask");
    G::BindFramebuffer(GL_FRAMEBUFFER, fbA);
    CHECK(pso() == base);
    // Topology does not split pipelines.
    CHECK(m5::pipelineForDraw(MTLPrimitiveTopologyClassLine) == base, "lines use the same pipeline");
    // A relink gives new functions and so a new pipeline; deleting and recreating a program at the same name and
    // link version must not return the deleted one's pipeline.
    GLuint name = pB;
    GLuint vs2 = shader(GL_VERTEX_SHADER, vsFull("layout(location = 0) in vec3 pos;\nlayout(location = 1) in vec4 col;\nout vec4 v;", " v = col * vec4(pos, 1.0);"));
    GLuint fs2 = shader(GL_FRAGMENT_SHADER, "#version 330 core\nin vec4 v;\nlayout(location = 0) out vec4 o0;\nvoid main() { o0 = v.yxzw; }\n");
    G::UseProgram(0);
    G::DeleteProgram(pB);
    // Names are reused lowest-free-first, as on Apple's GL, and deleting pB also freed its
    // flagged shaders' names: take the free names below pB's until pB's own comes back.
    std::vector<GLuint> fillers;
    GLuint pB2;
    for (;;) {
        pB2 = G::CreateProgram();
        if (pB2 >= name) break;
        fillers.push_back(pB2);
    }
    for (GLuint x : fillers) G::DeleteProgram(x);
    G::AttachShader(pB2, vs2);
    G::AttachShader(pB2, fs2);
    G::LinkProgram(pB2);
    G::DeleteShader(vs2);
    G::DeleteShader(fs2);
    CHECK(pB2 == name, "name reused: %u, %u", pB2, name);
    printf("  program name reuse: deleted %u, new %u (link version %u)\n", name, pB2, g.programs.get(pB2)->linkVersion);
    G::UseProgram(pB2);
    id<MTLRenderPipelineState> nb = pso();
    CHECK(nb != nil && nb != b0, "recreated program gets its own pipeline");
    printf("  cache identity: %llu pipelines created, L1 %zu entries, L2 %zu\n", (unsigned long long)(m5i::gCounters.created - created0), m5i::l1Size(),
           m5i::l2Size());
    m3::endPass(m3::EndReason::Other);
    G::UseProgram(0);
    G::DeleteProgram(pA);
    G::DeleteProgram(pB2);
    G::DeleteBuffers(3, vb);
    G::DeleteVertexArrays(1, &vao);
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    G::Disable(GL_BLEND);
    G::BlendFunc(GL_ONE, GL_ZERO);
    GLuint fbs[3] = {fbA, fbB, fbC}, ts[4] = {c0, c1, c2, d0};
    G::DeleteFramebuffers(3, fbs);
    G::DeleteTextures(4, ts);
    CHECK_ERR(GL_NO_ERROR);
}

// ---- 4. depth-stencil -------------------------------------------------------------------------------------------

static void testDepthStencilCache() {
    PassLayout pass;
    memset(&pass, 0, sizeof pass);
    pass.depth = MTLPixelFormatDepth32Float_Stencil8;
    pass.stencil = MTLPixelFormatDepth32Float_Stencil8;
    PassLayout noDepth;
    memset(&noDepth, 0, sizeof noDepth);
    G::Disable(GL_DEPTH_TEST);
    G::Disable(GL_STENCIL_TEST);
    const uint64_t off = m5i::depthStencilKey(pass);
    G::DepthFunc(GL_GREATER);
    G::DepthMask(GL_FALSE);
    CHECK(m5i::depthStencilKey(pass) == off, "depth test off: func and mask do not matter");
    G::Enable(GL_DEPTH_TEST);
    CHECK(m5i::depthStencilKey(noDepth) == off, "no depth attachment: as if off");
    const uint64_t k1 = m5i::depthStencilKey(pass);
    CHECK(k1 != off);
    G::DepthMask(GL_TRUE);
    const uint64_t k2 = m5i::depthStencilKey(pass);
    CHECK(k2 != k1);
    G::DepthFunc(GL_LEQUAL);
    CHECK(m5i::depthStencilKey(pass) != k2);
    G::DepthFunc(GL_GREATER);
    CHECK(m5i::depthStencilKey(pass) == k2, "change and restore");
    id<MTLDepthStencilState> s2 = m5i::depthStencilFor(k2);
    CHECK(s2 && m5i::depthStencilFor(k2) == s2, "cached");
    CHECK(m5i::depthStencilFor(k1) != s2);
    G::Enable(GL_STENCIL_TEST);
    const uint64_t st = m5i::depthStencilKey(pass);
    CHECK(st != k2);
    G::StencilFunc(GL_EQUAL, 3, 0x0F);
    const uint64_t st2 = m5i::depthStencilKey(pass);
    CHECK(st2 != st);
    G::StencilFunc(GL_EQUAL, 9, 0x0F);
    CHECK(m5i::depthStencilKey(pass) == st2, "reference is dynamic state, not in the key");
    G::StencilOp(GL_KEEP, GL_INCR_WRAP, GL_REPLACE);
    const uint64_t st3 = m5i::depthStencilKey(pass);
    CHECK(st3 != st2);
    G::StencilMask(0x3);
    CHECK(m5i::depthStencilKey(pass) != st3);
    PassLayout depthOnly = pass;
    depthOnly.stencil = MTLPixelFormatInvalid;
    depthOnly.depth = MTLPixelFormatDepth32Float;
    CHECK(m5i::depthStencilKey(depthOnly) == k2, "no stencil attachment: stencil off");
    m5i::depthStencilFor(m5i::depthStencilKey(pass));
    G::StencilMask(0xFFFFFFFF);
    G::StencilOp(GL_KEEP, GL_KEEP, GL_KEEP);
    G::StencilFunc(GL_ALWAYS, 0, 0xFFFFFFFF);
    G::Disable(GL_STENCIL_TEST);
    G::Disable(GL_DEPTH_TEST);
    G::DepthFunc(GL_LESS);
    G::DepthMask(GL_TRUE);
    CHECK_ERR(GL_NO_ERROR);
}

// ---- 5. rendering checks of dynamic state -------------------------------------------------------------------------

struct Px { uint8_t r, g, b, a; };
static Px at(const std::vector<uint8_t> &img, int w, int x, int y) {
    Px p;
    memcpy(&p, img.data() + 4 * (y * w + x), 4);
    return p;
}

// GL_COLOR_LOGIC_OP through M4's logic-op variant (framebuffer fetch), values from Apple's GL
//; blending is off while it is enabled; a
// float attachment ignores the operation.
static void testLogicOp() {
    const int W = 4, H = 4;
    GLuint col = makeTex(GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, W, H);
    GLuint flt = makeTex(GL_RGBA16F, GL_RGBA, GL_FLOAT, W, H);
    GLuint fbo = makeFbo({col, flt});
    GLuint vao;
    G::GenVertexArrays(1, &vao);
    G::BindVertexArray(vao);
    GLuint p = program(vsFull("uniform vec4 uC;\nout vec4 v;", " v = uC;"),
                       "#version 330 core\nin vec4 v;\nlayout(location = 0) out vec4 o;\nlayout(location = 1) out vec4 o1;\nvoid main() { o = v; o1 = v; }\n");
    G::UseProgram(p);
    G::Uniform4f(G::GetUniformLocation(p, "uC"), 0x33 / 255.0f, 0xf0 / 255.0f, 0.5f, 1.0f);
    G::BindFramebuffer(GL_FRAMEBUFFER, fbo);
    G::Viewport(0, 0, W, H);
    struct R { GLenum op; uint8_t v[4]; };
    const R rows[] = {{GL_CLEAR, {0x00, 0x00, 0x00, 0x00}}, {GL_AND, {0x12, 0xc0, 0x00, 0x81}}, {GL_AND_REVERSE, {0x21, 0x30, 0x80, 0x7e}},
                      {GL_XOR, {0x69, 0x33, 0x8f, 0x7e}}, {GL_NOR, {0x84, 0x0c, 0x70, 0x00}}, {GL_INVERT, {0xa5, 0x3c, 0xf0, 0x7e}},
                      {GL_NAND, {0xed, 0x3f, 0xff, 0x7e}}, {GL_SET, {0xff, 0xff, 0xff, 0xff}}, {GL_NOOP, {0x5a, 0xc3, 0x0f, 0x81}}};
    G::Enable(GL_BLEND);
    G::BlendFunc(GL_ONE, GL_ONE);
    for (const R &r : rows) {
        G::ClearColor(0x5a / 255.0f, 0xc3 / 255.0f, 0x0f / 255.0f, 0x81 / 255.0f);
        G::Clear(GL_COLOR_BUFFER_BIT);
        G::Enable(GL_COLOR_LOGIC_OP);
        G::LogicOp(r.op);
        CHECK(draw(), "logic op 0x%x: drawn", r.op);
        G::Disable(GL_COLOR_LOGIC_OP);
        std::vector<uint8_t> img = readTex(col, 4);
        const uint8_t *px = img.data() + 4 * (1 * W + 1);
        CHECK(!memcmp(px, r.v, 4), "logic op 0x%x: %02x %02x %02x %02x", r.op, px[0], px[1], px[2], px[3]);
        std::vector<uint8_t> f = readTex(flt, 8);
        __fp16 h[4];
        memcpy(h, f.data() + 8 * (1 * W + 1), 8);
        CHECK(fabsf((float)h[1] - 0xf0 / 255.0f) < 1e-3f && (float)h[3] == 1.0f, "float attachment: the source, not blended (%g %g)", (float)h[1], (float)h[3]);
    }
    G::Disable(GL_BLEND);
    G::DeleteProgram(p);
    G::DeleteVertexArrays(1, &vao);
    G::DeleteFramebuffers(1, &fbo);
    GLuint ts[2] = {col, flt};
    G::DeleteTextures(2, ts);
    CHECK_ERR(GL_NO_ERROR);
}

static void testDynamicRendering() {
    const int W = 16, H = 16;
    GLuint col = makeTex(GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, W, H);
    GLuint rgb = makeTex(GL_RGB8, GL_RGB, GL_UNSIGNED_BYTE, W, H);
    GLuint fbo = makeFbo({col});
    GLuint fbRgb = makeFbo({rgb});
    GLuint vao;
    G::GenVertexArrays(1, &vao);
    G::BindVertexArray(vao);
    // A uniform colour on the fullscreen triangle (winding: vertex ids 0,1,2 = (-1,-1) (3,-1) (-1,3): CCW in GL).
    GLuint p = program(vsFull("uniform vec4 uC;\nuniform float uS = 1.0;\nout vec4 v;", " v = uC;\n gl_Position.xy *= uS;"), kFsColor);
    GLint locS = G::GetUniformLocation(p, "uS");
    GLint loc = G::GetUniformLocation(p, "uC");
    G::UseProgram(p);
    G::BindFramebuffer(GL_FRAMEBUFFER, fbo);
    G::Viewport(0, 0, W, H);
    auto clear = [&](float r, float gg, float b, float a) {
        G::ClearColor(r, gg, b, a);
        G::Clear(GL_COLOR_BUFFER_BIT);
    };
    // Scissor: GL's box (2, 3, 5, 4) is memory rows 3..6, columns 2..6 (GL row order, CONVENTIONS.md section 1).
    clear(0, 0, 0, 0);
    G::Enable(GL_SCISSOR_TEST);
    G::Scissor(2, 3, 5, 4);
    G::Uniform4f(loc, 1, 0, 0, 1);
    CHECK(draw());
    std::vector<uint8_t> img = readTex(col, 4);
    int inside = 0, outside = 0;
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) {
            bool in = x >= 2 && x < 7 && y >= 3 && y < 7;
            Px q = at(img, W, x, y);
            if (in && q.r == 255) inside++;
            if (!in && q.r != 0) outside++;
        }
    CHECK(inside == 20 && outside == 0, "scissor box: %d inside, %d outside", inside, outside);
    // A box partly outside the target is clamped (Metal refuses one that is not inside).
    G::Disable(GL_SCISSOR_TEST); // glClear is scissored too
    clear(0, 0, 0, 0);
    G::Enable(GL_SCISSOR_TEST);
    G::Scissor(-4, 12, 100, 100);
    CHECK(draw());
    img = readTex(col, 4);
    inside = 0;
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) inside += at(img, W, x, y).r == 255;
    CHECK(inside == 16 * 4, "clamped scissor: %d", inside);
    // Empty boxes: the draw is skipped.
    G::Scissor(2, 2, 0, 5);
    CHECK(m5::drawIsNoOp(GL_TRIANGLES));
    G::Scissor(100, 100, 4, 4);
    m3::ensurePass();
    CHECK(m5::drawIsNoOp(GL_TRIANGLES), "box outside the pass");
    G::Scissor(-10, -10, 5, 5);
    CHECK(m5::drawIsNoOp(GL_LINES));
    G::Disable(GL_SCISSOR_TEST);
    CHECK(!m5::drawIsNoOp(GL_TRIANGLES));

    // Viewport: the left half (GL x 0..7) only.
    clear(0, 0, 0, 0);
    G::Viewport(0, 0, W / 2, H);
    CHECK(draw());
    img = readTex(col, 4);
    CHECK(at(img, W, 3, 8).r == 255 && at(img, W, 12, 8).r == 0, "viewport");
    // A viewport larger than the target and with a negative origin is passed through (no clamping, GL's transform).
    G::Viewport(-W, -H, 2 * W, 2 * H); // the target is GL's upper-right quarter of the viewport
    clear(0, 0, 0, 0);
    CHECK(draw());
    img = readTex(col, 4);
    CHECK(at(img, W, 0, 0).r == 255 && at(img, W, W - 1, H - 1).r == 255, "oversized viewport");
    G::Viewport(0, 0, W, H);

    // Culling: the triangle is CCW in GL, so GL_BACK keeps it, GL_FRONT removes it; FRONT_AND_BACK is a no-op.
    G::Enable(GL_CULL_FACE);
    G::CullFace(GL_BACK);
    clear(0, 0, 0, 0);
    CHECK(draw());
    img = readTex(col, 4);
    CHECK(at(img, W, 8, 8).r == 255, "cull back keeps a CCW triangle");
    G::CullFace(GL_FRONT);
    clear(0, 0, 0, 0);
    CHECK(draw());
    img = readTex(col, 4);
    CHECK(at(img, W, 8, 8).r == 0, "cull front removes it");
    G::CullFace(GL_FRONT_AND_BACK);
    CHECK(m5::drawIsNoOp(GL_TRIANGLES) && !m5::drawIsNoOp(GL_LINES), "FRONT_AND_BACK: triangles only");
    G::CullFace(GL_BACK);
    G::Disable(GL_CULL_FACE);

    // Polygon mode GL_LINE draws the edges only.
    G::PolygonMode(GL_FRONT_AND_BACK, GL_LINE);
    G::Uniform1f(locS, 0.5f); // edges at x = -0.5, y = -0.5, x + y = 1: inside the target
    clear(0, 0, 0, 0);
    CHECK(draw());
    G::Uniform1f(locS, 1.0f);
    img = readTex(col, 4);
    int lit = 0;
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) lit += at(img, W, x, y).r == 255;
    CHECK(lit > 0 && lit < W * H / 2, "wireframe: %d pixels", lit);
    G::PolygonMode(GL_FRONT_AND_BACK, GL_POINT);
    CHECK(m5::drawIsNoOp(GL_TRIANGLES));
    CHECK_ERR(GL_INVALID_OPERATION);
    G::PolygonMode(GL_FRONT_AND_BACK, GL_FILL);
    G::Enable(GL_RASTERIZER_DISCARD);
    CHECK(m5::drawIsNoOp(GL_TRIANGLES) && m5::drawIsNoOp(GL_LINES));
    G::Disable(GL_RASTERIZER_DISCARD);

    // Blending, against GL's arithmetic: dst (0.2, 0.4, 0.6, 0.5), src (1, 0.5, 0, 0.25).
    struct BlendCase { GLenum s, d, sa, da; const char *what; };
    const BlendCase cases[] = {
        {GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA, GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA, "alpha"},
        {GL_DST_COLOR, GL_ONE, GL_DST_COLOR, GL_ONE, "(DST_COLOR, ONE)"},
        {GL_ZERO, GL_ONE_MINUS_SRC_ALPHA, GL_ONE, GL_ONE_MINUS_SRC_ALPHA, "separate (ZERO, 1-SA, ONE, 1-SA)"},
        {GL_DST_ALPHA, GL_ONE_MINUS_DST_ALPHA, GL_ONE, GL_ZERO, "destination alpha"},
    };
    const float dst[4] = {0.2f, 0.4f, 0.6f, 0.5f}, src[4] = {1, 0.5f, 0, 0.25f};
    auto factor = [](GLenum f, const float *s, const float *d, int ch, bool rgbOnly) {
        float da = rgbOnly ? 1.0f : d[3];
        switch (f) {
        case GL_ZERO: return 0.0f; case GL_ONE: return 1.0f; case GL_SRC_ALPHA: return s[3]; case GL_ONE_MINUS_SRC_ALPHA: return 1 - s[3];
        case GL_DST_COLOR: return ch < 3 ? d[ch] : da; case GL_DST_ALPHA: return da; case GL_ONE_MINUS_DST_ALPHA: return 1 - da;
        default: return -1.0f;
        }
    };
    G::Enable(GL_BLEND);
    for (int rgbOnly = 0; rgbOnly < 2; rgbOnly++) {
        G::BindFramebuffer(GL_FRAMEBUFFER, rgbOnly ? fbRgb : fbo);
        for (const BlendCase &c : cases) {
            G::Disable(GL_BLEND);
            clear(dst[0], dst[1], dst[2], dst[3]);
            G::Enable(GL_BLEND);
            G::BlendFuncSeparate(c.s, c.d, c.sa, c.da);
            G::Uniform4f(loc, src[0], src[1], src[2], src[3]);
            CHECK(draw());
            img = readTex(rgbOnly ? rgb : col, 4);
            Px q = at(img, W, 8, 8);
            const uint8_t gotc[4] = {q.r, q.g, q.b, q.a};
            float dq[4];
            for (int i = 0; i < 4; i++) dq[i] = roundf(dst[i] * 255) / 255; // the stored destination
            for (int ch = 0; ch < (rgbOnly ? 3 : 4); ch++) {
                GLenum sf = ch < 3 ? c.s : c.sa, df = ch < 3 ? c.d : c.da;
                float e = src[ch] * factor(sf, src, dq, ch, rgbOnly) + dq[ch] * factor(df, src, dq, ch, rgbOnly);
                e = fminf(fmaxf(e, 0), 1) * 255;
                CHECK(fabsf(gotc[ch] - e) <= 1.0f, "%s%s channel %d: got %u expected %.2f", c.what, rgbOnly ? " (RGB8)" : "", ch, gotc[ch], e);
            }
        }
    }
    G::Disable(GL_BLEND);
    G::BlendFunc(GL_ONE, GL_ZERO);

    // Stencil on framebuffer 0 (Depth32Float_Stencil8): write 5 where drawn, then test EQUAL / NOTEQUAL.
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    G::Viewport(0, 0, 64, 64);
    g.clearStencil = 0; // glClearStencil is not in the inventory
    G::ClearColor(0, 0, 0, 0);
    G::Clear(GL_COLOR_BUFFER_BIT | GL_STENCIL_BUFFER_BIT);
    G::Enable(GL_STENCIL_TEST);
    G::StencilFunc(GL_ALWAYS, 5, 0xFF);
    G::StencilOp(GL_KEEP, GL_KEEP, GL_REPLACE);
    G::Enable(GL_SCISSOR_TEST);
    G::Scissor(0, 0, 32, 64); // left half gets stencil 5
    G::Uniform4f(loc, 0, 0, 1, 1);
    CHECK(draw());
    G::Disable(GL_SCISSOR_TEST);
    G::StencilOp(GL_KEEP, GL_KEEP, GL_KEEP);
    G::StencilFunc(GL_EQUAL, 5, 0xFF);
    G::Uniform4f(loc, 0, 1, 0, 1);
    CHECK(draw());
    std::vector<uint8_t> fb(64 * 64 * 4);
    G::ReadPixels(0, 0, 64, 64, GL_RGBA, GL_UNSIGNED_BYTE, fb.data());
    CHECK(at(fb, 64, 10, 10).g == 255 && at(fb, 64, 50, 10).g == 0, "stencil EQUAL 5: left (%u) yes, right (%u) no", at(fb, 64, 10, 10).g, at(fb, 64, 50, 10).g);
    G::StencilFunc(GL_NOTEQUAL, 5, 0xFF);
    G::Uniform4f(loc, 1, 0, 0, 1);
    CHECK(draw());
    G::ReadPixels(0, 0, 64, 64, GL_RGBA, GL_UNSIGNED_BYTE, fb.data());
    CHECK(at(fb, 64, 10, 10).r == 0 && at(fb, 64, 50, 10).r == 255, "stencil NOTEQUAL 5");
    G::StencilFunc(GL_EQUAL, 0x105, 0xFF); // reference clamped to 255, so nothing passes
    G::Uniform4f(loc, 1, 1, 1, 1);
    CHECK(draw());
    G::ReadPixels(0, 0, 64, 64, GL_RGBA, GL_UNSIGNED_BYTE, fb.data());
    CHECK(at(fb, 64, 10, 10).b != 255 || at(fb, 64, 10, 10).r != 255, "reference 0x105 clamps to 255");
    G::Disable(GL_STENCIL_TEST);
    G::StencilFunc(GL_ALWAYS, 0, 0xFFFFFFFF);

    // Depth: LESS against a cleared 0.25 depth; z = 0 maps to window depth 0.5, so nothing passes; GL_GREATER does.
    GLuint dt = makeTex(GL_DEPTH_COMPONENT32, GL_DEPTH_COMPONENT, GL_FLOAT, W, H);
    GLuint fbD = makeFbo({col}, dt);
    G::BindFramebuffer(GL_FRAMEBUFFER, fbD);
    G::Viewport(0, 0, W, H);
    g.clearDepth = 0.25f; // glClearDepth is not in the inventory
    clear(0, 0, 0, 0);
    G::Clear(GL_DEPTH_BUFFER_BIT);
    G::Enable(GL_DEPTH_TEST);
    G::DepthFunc(GL_LESS);
    G::Uniform4f(loc, 1, 0, 0, 1);
    CHECK(draw());
    img = readTex(col, 4);
    CHECK(at(img, W, 8, 8).r == 0, "depth LESS fails");
    G::DepthFunc(GL_GREATER);
    CHECK(draw());
    img = readTex(col, 4);
    CHECK(at(img, W, 8, 8).r == 255, "depth GREATER passes");
    G::DepthRangef(0.0f, 0.4f); // window depth 0.2 < 0.25 now: LESS passes
    G::DepthFunc(GL_LESS);
    G::Uniform4f(loc, 0, 1, 0, 1);
    CHECK(draw());
    img = readTex(col, 4);
    CHECK(at(img, W, 8, 8).g == 255, "depth range");
    G::DepthRangef(0, 1);
    G::Disable(GL_DEPTH_TEST);
    g.clearDepth = 1;

    G::UseProgram(0);
    G::DeleteProgram(p);
    G::DeleteVertexArrays(1, &vao);
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    GLuint fbs[3] = {fbo, fbRgb, fbD}, ts[3] = {col, rgb, dt};
    G::DeleteFramebuffers(3, fbs);
    G::DeleteTextures(3, ts);
    CHECK_ERR(GL_NO_ERROR);
}

static void testScissorRect() {
    G::Enable(GL_SCISSOR_TEST);
    MTLScissorRect r;
    G::Scissor(10, 20, 30, 40);
    CHECK(m5i::scissorRect(100, 100, &r) && r.x == 10 && r.y == 20 && r.width == 30 && r.height == 40);
    CHECK(m5i::scissorRect(25, 50, &r) && r.width == 15 && r.height == 30, "clamped %lu %lu", (unsigned long)r.width, (unsigned long)r.height);
    G::Scissor(-5, -5, 10, 10);
    CHECK(m5i::scissorRect(100, 100, &r) && r.x == 0 && r.y == 0 && r.width == 5 && r.height == 5);
    G::Scissor(0x7FFFFFF0, 0, 0x7FFFFFF0, 10); // no overflow
    CHECK(!m5i::scissorRect(100, 100, &r));
    G::Disable(GL_SCISSOR_TEST);
    CHECK(m5i::scissorRect(64, 32, &r) && r.width == 64 && r.height == 32 && r.x == 0);
    G::Scissor(0, 0, 0, 0);
    CHECK_ERR(GL_NO_ERROR);
}

// ---- 6. timings -------------------------------------------------------------------------------------------------------

static void bench() {
    GLuint col = makeTex(GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, 16, 16), col2 = makeTex(GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, 16, 16);
    GLuint fbo = makeFbo({col, col2});
    GLuint vao, vb;
    G::GenVertexArrays(1, &vao);
    G::BindVertexArray(vao);
    G::GenBuffers(1, &vb);
    G::BindBuffer(GL_ARRAY_BUFFER, vb);
    G::BufferData(GL_ARRAY_BUFFER, 1024, nullptr, GL_STATIC_DRAW);
    G::VertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 0, nullptr);
    G::EnableVertexAttribArray(0);
    GLuint p = program(vsFull("layout(location = 0) in vec3 pos;\nout vec4 v;", " v = vec4(pos, 1.0);"),
                       "#version 330 core\nin vec4 v;\nlayout(location = 0) out vec4 o0;\nlayout(location = 1) out vec4 o1;\nvoid main() { o0 = v; o1 = v; }\n");
    G::UseProgram(p);
    G::BindFramebuffer(GL_FRAMEBUFFER, fbo);
    G::Viewport(0, 0, 16, 16);
    G::Enable(GL_BLEND);
    id<MTLRenderCommandEncoder> enc = m3::ensurePass();
    m5::pipelineForDraw(MTLPrimitiveTopologyClassTriangle);
    m5::applyDynamicState(enc);
    const int N = 2000000;
    volatile uintptr_t sink = 0;
    for (int pass = 0; pass < 2; pass++) {
        double t0 = nowNs();
        for (int i = 0; i < N; i++) {
            id<MTLRenderPipelineState> s = m5::pipelineForDraw(MTLPrimitiveTopologyClassTriangle);
            m5::applyDynamicState(enc);
            sink += (uintptr_t)(__bridge void *)s;
        }
        double t1 = nowNs();
        // Only a blend change: the game's glBlendFunci / glBlendEquationi between draws (both states cached).
        const int M = N / 10;
        for (int i = 0; i < M; i++) {
            G::BlendFunci(1, (i & 1) ? GL_ONE : GL_SRC_ALPHA, (i & 1) ? GL_ONE : GL_ONE_MINUS_SRC_ALPHA);
            id<MTLRenderPipelineState> s = m5::pipelineForDraw(MTLPrimitiveTopologyClassTriangle);
            m5::applyDynamicState(enc);
            sink += (uintptr_t)(__bridge void *)s;
        }
        double t2 = nowNs();
        for (int i = 0; i < M; i++) G::BlendFunci(1, (i & 1) ? GL_ONE : GL_SRC_ALPHA, (i & 1) ? GL_ONE : GL_ONE_MINUS_SRC_ALPHA);
        double t3 = nowNs();
        // A depth-state change: new MTLDepthStencilState set on the encoder (both cached).
        G::Enable(GL_DEPTH_TEST);
        for (int i = 0; i < M; i++) {
            G::DepthMask((i & 1) ? GL_TRUE : GL_FALSE);
            id<MTLRenderPipelineState> s = m5::pipelineForDraw(MTLPrimitiveTopologyClassTriangle);
            m5::applyDynamicState(enc);
            sink += (uintptr_t)(__bridge void *)s;
        }
        double t4 = nowNs();
        G::Disable(GL_DEPTH_TEST);
        // A viewport change.
        for (int i = 0; i < M; i++) {
            G::Viewport(0, 0, 16 - (i & 1), 16);
            id<MTLRenderPipelineState> s = m5::pipelineForDraw(MTLPrimitiveTopologyClassTriangle);
            m5::applyDynamicState(enc);
            sink += (uintptr_t)(__bridge void *)s;
        }
        double t5 = nowNs();
        // drawIsNoOp, scissor on (the GUI's case).
        G::Enable(GL_SCISSOR_TEST);
        G::Scissor(1, 1, 8, 8);
        int noops = 0;
        for (int i = 0; i < N; i++) noops += m5::drawIsNoOp(GL_TRIANGLES);
        double t6 = nowNs();
        G::Disable(GL_SCISSOR_TEST);
        if (pass == 1) {
            printf("  timing (release, real encoder):\n");
            printf("    pipelineForDraw + applyDynamicState, nothing dirty:            %6.2f ns\n", (t1 - t0) / N);
            printf("    glBlendFunci + pipelineForDraw + applyDynamicState (L1 hit):   %6.2f ns (glBlendFunci alone %.2f ns -> M5 %.2f ns)\n",
                   (t2 - t1) / M, (t3 - t2) / M, (t2 - t1) / M - (t3 - t2) / M);
            printf("    glDepthMask + pipelineForDraw + applyDynamicState (DS change):  %6.2f ns\n", (t4 - t3) / M);
            printf("    glViewport + pipelineForDraw + applyDynamicState:              %6.2f ns\n", (t5 - t4) / M);
            printf("    drawIsNoOp with the scissor test on:                           %6.2f ns (%d)\n", (t6 - t5) / N, noops);
        }
    }
    // Cost per new pass: re-applying everything after ensurePass began an encoder.
    {
        const int P = 2000;
        double tp = 0;
        for (int i = 0; i < P; i++) {
            m3::endPass(m3::EndReason::Other);
            G::BindFramebuffer(GL_FRAMEBUFFER, fbo);
            id<MTLRenderCommandEncoder> e = m3::ensurePass();
            double a = nowNs();
            m5::pipelineForDraw(MTLPrimitiveTopologyClassTriangle);
            m5::applyDynamicState(e);
            tp += nowNs() - a;
            if ((i & 63) == 63) {
                m3::endPass(m3::EndReason::Other);
                cmd::commit(cmd::Wait::No);
            }
        }
        printf("    first draw state of a new pass (slow path + all dynamic state): %6.2f ns\n", tp / P);
    }
    m3::endPass(m3::EndReason::Other);
    cmd::commit(cmd::Wait::UntilCompleted);
    (void)sink;
    G::Disable(GL_BLEND);
    G::UseProgram(0);
    G::DeleteProgram(p);
    G::DeleteBuffers(1, &vb);
    G::DeleteVertexArrays(1, &vao);
    G::BindFramebuffer(GL_FRAMEBUFFER, 0);
    G::DeleteFramebuffers(1, &fbo);
    GLuint ts[2] = {col, col2};
    G::DeleteTextures(2, ts);
    CHECK_ERR(GL_NO_ERROR);
}

static void testPruneAndReset() {
    const size_t before = m5i::l2Size();
    CHECK(before > 0);
    for (int i = 0; i < 5000; i++) m5::onFrameEnded(nullptr); // prunes entries unused for 4096 frames (sweeps every 1024)
    CHECK(m5i::l2Size() < before, "pruned %zu -> %zu", before, m5i::l2Size());
    m5::onContextReset();
    CHECK(m5i::l1Size() == 0 && m5i::l2Size() == 0 && m5i::dsSize() == 0);
}

int main() {
    @autoreleasepool {
        if (!getenv("VSMETAL_SHADER_CACHE")) setenv("VSMETAL_SHADER_CACHE", "off", 1);
        if (vsm_offscreen_attach(64, 64, 24, 8) != 0) {
            fprintf(stderr, "vsm_offscreen_attach failed\n");
            return 1;
        }
        G::GetError();
        printf("test_m5: device %s\n", dev.device.name.UTF8String);
        testFormatTable();
        testDescriptor();
        testAllBlendFactorsCreate();
        testFormatRows();
        testMat4Instanced();
        testCacheIdentity();
        testDepthStencilCache();
        testScissorRect();
        testDynamicRendering();
        testLogicOp();
        if (!getenv("VSM_M5_NO_BENCH")) bench();
        const m5i::Counters &c = m5i::gCounters;
        printf("  counters: %llu calls, %llu one-entry hits, %llu slow paths (%llu L1 hits, %llu L2 hits), %llu pipelines created (%.1f ms, max %.1f ms), "
               "%llu failed; %llu depth-stencil states, %llu set\n",
               (unsigned long long)c.calls, (unsigned long long)c.fastHits, (unsigned long long)c.slowPaths, (unsigned long long)c.l1Hits,
               (unsigned long long)c.l2Hits, (unsigned long long)c.created, c.createMsTotal, c.createMsMax, (unsigned long long)c.failed,
               (unsigned long long)c.dsCreated, (unsigned long long)c.dsSets);
        testPruneAndReset();
        CHECK_ERR(GL_NO_ERROR);
        vsm_context_shutdown();
        printf("test_m5: %d checks, %d failures\n", gChecks, gFail);
        return gFail ? 1 : 0;
    }
}
