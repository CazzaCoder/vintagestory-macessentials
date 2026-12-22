// M4: shader and program objects. glCreateShader .. glDeleteProgram, the info logs and the glGet*iv queries, the
// name lookups, and the GL bookkeeping around them (one name space, attach counts, deferred deletes, relinking a
// program in use).
#include <cstdlib>
#include <cstring>

#include "m4_shaders/m4_internal.h"
#include "vsm_entrypoints.h"

namespace vsm {
namespace m4i {

bool gEagerMetal = getenv("VSMETAL_M4_EAGER_METAL") && strcmp(getenv("VSMETAL_M4_EAGER_METAL"), "0") != 0;
bool gTrimVaryings = !(getenv("VSMETAL_TRIM_VARYINGS") && strcmp(getenv("VSMETAL_TRIM_VARYINGS"), "0") == 0);
} // namespace m4i
namespace m4 { void setTrimVaryings(bool on) { m4i::gTrimVaryings = on; } }
namespace m4i {
void reloadTrimSetting() { gTrimVaryings = !(getenv("VSMETAL_TRIM_VARYINGS") && strcmp(getenv("VSMETAL_TRIM_VARYINGS"), "0") == 0); }

ShaderPriv *ensureShaderPriv(Shader *s) {
    if (!s->priv) {
        s->priv = new ShaderPriv();
        s->privFree = [](void *p) { delete static_cast<ShaderPriv *>(p); };
    }
    return shaderPriv(s);
}

ProgramPriv *ensureProgramPriv(Program *p) {
    if (!p->priv) {
        p->priv = new ProgramPriv();
        p->privFree = [](void *q) { delete static_cast<ProgramPriv *>(q); };
    }
    return programPriv(p);
}

namespace {

// ---- object lookup with GL's errors ------------------------------------------------------------------------------
// A name that is neither a shader nor a program: GL_INVALID_VALUE. The other kind of object: GL_INVALID_OPERATION.
Shader *shaderArg(GLuint name, const char *what) {
    if (Shader *s = g.shaders.get(name)) return s;
    if (name && g.programs.get(name)) VSM_GL_ERROR(GL_INVALID_OPERATION, what);
    else VSM_GL_ERROR(GL_INVALID_VALUE, what);
    return nullptr;
}

Program *programArg(GLuint name, const char *what) {
    if (Program *p = g.programs.get(name)) return p;
    if (name && g.shaders.get(name)) VSM_GL_ERROR(GL_INVALID_OPERATION, what);
    else VSM_GL_ERROR(GL_INVALID_VALUE, what);
    return nullptr;
}

void destroyShader(Shader *s) {
    GLuint n = s->name;
    g.shaders.removeAt(n);     // the object dies here (nothing else holds a Shader)
    g.programs.remove(n);      // the name goes back to the shared sequence
}

void detach(Program *p, size_t index) {
    GLuint sn = p->shaders[index];
    p->shaders.erase(p->shaders.begin() + (ptrdiff_t)index);
    if (Shader *s = g.shaders.get(sn)) {
        s->attachCount--;
        if (s->deleteRequested && s->attachCount <= 0) destroyShader(s);
    }
}

void destroyProgram(Program *p) {
    while (!p->shaders.empty()) detach(p, p->shaders.size() - 1);
    g.programs.remove(p->name);
}

// The #version of a source, or 0 if it has none. Only a directive at the start of a line counts.
int glslVersion(const std::string &src, int *line) {
    size_t i = 0;
    int ln = 1;
    while (i < src.size()) {
        size_t j = i;
        while (j < src.size() && (src[j] == ' ' || src[j] == '\t')) j++;
        if (src.compare(j, 8, "#version") == 0) {
            *line = ln;
            return atoi(src.c_str() + j + 8);
        }
        size_t e = src.find('\n', i);
        if (e == std::string::npos) break;
        i = e + 1;
        ln++;
    }
    return 0;
}

int stageOf(GLenum type) {
    switch (type) {
    case GL_VERTEX_SHADER: return VSM_STAGE_VERTEX;
    case GL_FRAGMENT_SHADER: return VSM_STAGE_FRAGMENT;
    default: return -1;
    }
}

std::shared_ptr<Exec> buildExec(ProgramRef ref, std::shared_ptr<CompiledSource> vs, std::shared_ptr<CompiledSource> fs,
                                const vsm_link_options &opt) {
    auto e = std::make_shared<Exec>();
    e->prog = std::move(ref);
    e->r = vsm_program_reflection(e->prog->p);
    e->vs = std::move(vs);
    e->fs = std::move(fs);
    e->linkFlags = opt.flags;
    for (int i = 0; i < opt.attrib_binding_count; i++) e->bindingNames.emplace_back(opt.attrib_bindings[i].name);
    for (int i = 0; i < opt.attrib_binding_count; i++)
        e->bindings.push_back(vsm_name_binding{e->bindingNames[(size_t)i].c_str(), opt.attrib_bindings[i].location});
    for (int i = 0; i < opt.frag_data_binding_count; i++) e->fragNames.emplace_back(opt.frag_data_bindings[i].name);
    for (int i = 0; i < opt.frag_data_binding_count; i++)
        e->fragBindings.push_back(vsm_name_binding{e->fragNames[(size_t)i].c_str(), opt.frag_data_bindings[i].location});

    const vsm_reflection *r = e->r;
    // CPU blocks, initialised with the GLSL initialisers.
    for (int s = 0; s < 2; s++) {
        e->block[s].assign((size_t)r->block_size[s], 0);
        if (r->block_size[s] && r->block_data[s]) memcpy(e->block[s].data(), r->block_data[s], (size_t)r->block_size[s]);
    }
    // Sampler units default to 0, block bindings to their initial value.
    e->units.assign((size_t)(r->texture_slot_count > 0 ? r->texture_slot_count : 0), 0);
    e->blockBindings.resize((size_t)r->uniform_block_count);
    for (int k = 0; k < r->uniform_block_count; k++) e->blockBindings[(size_t)k] = (GLuint)r->uniform_blocks[k].initial_binding;
    buildLocations(e.get());

    // Backend reflection.
    for (int i = 0; i < r->attribute_count; i++) {
        const vsm_attribute &a = r->attributes[i];
        m4::AttribInfo ai{};
        ai.location = (uint8_t)a.location;
        ai.rows = a.rows;
        ai.columns = a.columns;
        ai.base = a.base_type == VSM_BASE_INT ? m4::AttribInfo::Int : a.base_type == VSM_BASE_UINT ? m4::AttribInfo::UInt : m4::AttribInfo::Float;
        e->attribs.push_back(ai);
        for (int c = 0; c < (a.columns ? a.columns : 1); c++)
            if (a.location + c < 32) e->refl.attribMask |= 1u << (a.location + c);
        if (a.location < 16) {
            if (ai.base == m4::AttribInfo::Float) e->floatAttribMask |= (uint16_t)(1u << a.location);
            else if (ai.base == m4::AttribInfo::Int) e->intAttribMask |= (uint16_t)(1u << a.location);
            else e->uintAttribMask |= (uint16_t)(1u << a.location);
        }
        if (a.location + (a.columns ? a.columns : 1) > kMaxVertexAttribs)
            VSM_LOG_ONCE(LOG_WARN, "M4: a program uses vertex attribute location %d, beyond the %d Metal vertex buffer slots reserved for attributes", a.location, kMaxVertexAttribs);
    }
    for (int i = 0; i < r->sampler_count; i++) {
        const vsm_sampler &s = r->samplers[i];
        if (s.slot < 0) continue; // declared, read by no reachable code: nothing to bind (glUniform1i still accepted)
        m4::SamplerInfo si{};
        si.slot = (uint8_t)s.slot;
        si.count = (uint8_t)s.array_size;
        si.stages = s.stage_mask;
        si.how = s.is_shadow ? m2::SampleAs::DepthCompare
                 : s.base_type == VSM_BASE_INT ? m2::SampleAs::Int
                 : s.base_type == VSM_BASE_UINT ? m2::SampleAs::Uint : m2::SampleAs::Color;
        switch (s.dimension) {
        case VSM_TEX_2D: si.target = GL_TEXTURE_2D; break;
        case VSM_TEX_3D: si.target = GL_TEXTURE_3D; break;
        case VSM_TEX_CUBE: si.target = GL_TEXTURE_CUBE_MAP; break;
        case VSM_TEX_2D_ARRAY: si.target = GL_TEXTURE_2D_ARRAY; break;
        case VSM_TEX_2D_MS: si.target = GL_TEXTURE_2D_MULTISAMPLE; break;
        case VSM_TEX_2D_MS_ARRAY: si.target = GL_TEXTURE_2D_MULTISAMPLE_ARRAY; break;
        default:
            si.target = 0;
            VSM_LOG_ONCE(LOG_WARN, "M4: sampler '%s' has a texture dimension (%d) the backend's texture units do not model; it samples the fallback texture", s.name, s.dimension);
        }
        si.units = e->units.empty() ? nullptr : &e->units[(size_t)s.slot];
        e->samplers.push_back(si);
    }
    if (r->texture_slot_count > kMaxProgramSamplers)
        VSM_LOG_ONCE(LOG_WARN, "M4: a program uses %d texture slots; Metal has %d sampler slots per stage", r->texture_slot_count, kMaxProgramSamplers);
    for (int k = 0; k < r->uniform_block_count; k++) {
        const vsm_uniform_block &b = r->uniform_blocks[k];
        m4::UniformBlockInfo bi{};
        bi.slot = (uint8_t)b.buffer_slot;
        bi.stages = b.stage_mask;
        bi.size = (uint32_t)b.data_size;
        bi.binding = &e->blockBindings[(size_t)k];
        e->blocks.push_back(bi);
    }
    if (r->uniform_block_count > kMaxProgramUniformBlocks)
        VSM_LOG_ONCE(LOG_WARN, "M4: a program has %d uniform blocks; only %d Metal buffer slots are reserved for them", r->uniform_block_count, kMaxProgramUniformBlocks);
    uint8_t outMask = 0;
    for (int i = 0; i < r->frag_output_count; i++)
        if (r->frag_outputs[i].location >= 0 && r->frag_outputs[i].location < 8) outMask |= (uint8_t)(1u << r->frag_outputs[i].location);

    m4::Reflection &rf = e->refl;
    rf.attribs = e->attribs.data();
    rf.attribCount = (int)e->attribs.size();
    rf.samplers = e->samplers.data();
    rf.samplerCount = (int)e->samplers.size();
    rf.blocks = e->blocks.data();
    rf.blockCount = (int)e->blocks.size();
    rf.flatMayDiffer = (r->flags & VSM_PROG_FLAT_MAY_DIFFER) != 0;
    rf.writesFragDepth = (r->flags & VSM_PROG_WRITES_FRAG_DEPTH) != 0;
    rf.usesDiscard = (r->flags & VSM_PROG_USES_DISCARD) != 0;
    rf.usesPointCoord = (r->flags & VSM_PROG_USES_POINT_COORD) != 0;
    rf.fragmentOutputMask = outMask;
    rf.screenTriangle = e->vs && vertexIsScreenTriangle(e->vs->source);
    rf.flatAttribMask = 0;
    rf.flatUsesVertexId = false;
    for (int i = 0; i < r->varying_count; i++) {
        const vsm_varying &v = r->varyings[i];
        if (v.interpolation != VSM_INTERP_FLAT || !v.read_by_fragment) continue;
        rf.flatAttribMask |= v.flat_attrib_mask;
        rf.flatUsesVertexId |= v.flat_uses_vertex_id != 0;
    }
    if (r->flags & VSM_PROG_USES_CLIP_DISTANCE)
        VSM_LOG_ONCE(LOG_WARN, "M4: a program writes gl_ClipDistance; Metal clips with it whether or not GL_CLIP_DISTANCEi is enabled");
    return e;
}

void copyLog(const std::string &log, GLsizei bufSize, GLsizei *length, GLchar *out) {
    if (bufSize < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glGet*InfoLog: bufSize < 0");
    GLsizei n = 0;
    if (bufSize > 0 && out) {
        n = (GLsizei)log.size() < bufSize - 1 ? (GLsizei)log.size() : bufSize - 1;
        memcpy(out, log.data(), (size_t)n);
        out[n] = 0;
    }
    if (length) *length = n;
}

} // namespace
} // namespace m4i

using namespace m4i;

// ---- m4 interface -------------------------------------------------------------------------------------------------
namespace m4 {
void onProgramUnbound(Program *p) {
    if (p && p->deleteRequested && g.programPtr != p) destroyProgram(p);
}
void onContextReset() { resetCaches(); forgetBindings(); }
void onFrameEnded(Window *) {}
m4i::Exec *execForTesting(Program *p) { return p && p->priv ? programPriv(p)->exec.get() : nullptr; }
} // namespace m4

// ---- entry points ---------------------------------------------------------------------------------------------------
namespace gl {

GLuint CreateShader(GLenum type) {
    switch (type) {
    case GL_VERTEX_SHADER: case GL_FRAGMENT_SHADER: case GL_GEOMETRY_SHADER:
    case GL_TESS_CONTROL_SHADER: case GL_TESS_EVALUATION_SHADER: break;
    default: VSM_GL_ERROR(GL_INVALID_ENUM, "glCreateShader: unknown shader type"); return 0;
    }
    GLuint n = g.programs.gen();
    Shader *s = g.shaders.createAt(n);
    VSM_ASSERT(s);
    if (!s) return 0;
    s->type = type;
    ensureShaderPriv(s);
    return n;
}

void ShaderSource(GLuint shader, GLsizei count, const GLchar *const *string, const GLint *length) {
    Shader *s = shaderArg(shader, "glShaderSource: not a shader object");
    if (!s) return;
    if (count < 0) return VSM_GL_ERROR(GL_INVALID_VALUE, "glShaderSource: count < 0");
    std::string src;
    for (GLsizei i = 0; i < count; i++) {
        const char *str = string ? string[i] : nullptr;
        if (!str) continue;
        if (length && length[i] >= 0) src.append(str, (size_t)length[i]);
        else src.append(str);
    }
    s->source = std::move(src);
}

void CompileShader(GLuint shader) {
    Shader *s = shaderArg(shader, "glCompileShader: not a shader object");
    if (!s) return;
    std::shared_ptr<CompiledSource> c;
    const int stage = stageOf(s->type);
    int line = 1, version = glslVersion(s->source, &line);
    if (stage >= 0 && version <= 410) {
        c = compileShared(stage, s->source);
    } else {
        c = std::make_shared<CompiledSource>();
        c->stage = -1;
        c->source = s->source;
    }
    if (stage < 0) {
        const char *what = s->type == GL_GEOMETRY_SHADER ? "geometry" : "tessellation";
        c->ok = false;
        c->log = std::string("ERROR: 0:0: ") + what + " shaders are not supported by the Metal backend (Metal has no " + what + " stage)\n";
        VSM_LOG_ONCE(LOG_WARN, "M4: a %s shader was compiled; it fails to compile (no such stage in Metal)", what);
    } else if (version > 410) {
        // Apple's GL is 4.1: it rejects newer versions the same way (the game's SSBO path asks for 430).
        c->ok = false;
        c->log = "ERROR: 0:" + std::to_string(line) + ": '' :  version '" + std::to_string(version) + "' is not supported\n";
    }
    s->compiled = c->ok;
    s->infoLog = c->log;
    ensureShaderPriv(s)->compiled = std::move(c);
}

void GetShaderiv(GLuint shader, GLenum pname, GLint *params) {
    Shader *s = shaderArg(shader, "glGetShaderiv: not a shader object");
    if (!s || !params) return;
    switch (pname) {
    case GL_SHADER_TYPE: *params = (GLint)s->type; break;
    case GL_DELETE_STATUS: *params = s->deleteRequested ? GL_TRUE : GL_FALSE; break;
    case GL_COMPILE_STATUS: *params = s->compiled ? GL_TRUE : GL_FALSE; break;
    case GL_INFO_LOG_LENGTH: *params = s->infoLog.empty() ? 0 : (GLint)s->infoLog.size() + 1; break;
    case GL_SHADER_SOURCE_LENGTH: *params = s->source.empty() ? 0 : (GLint)s->source.size() + 1; break;
    default: VSM_GL_ERROR(GL_INVALID_ENUM, "glGetShaderiv: unknown pname");
    }
}

void GetShaderInfoLog(GLuint shader, GLsizei bufSize, GLsizei *length, GLchar *infoLog) {
    Shader *s = shaderArg(shader, "glGetShaderInfoLog: not a shader object");
    if (s) copyLog(s->infoLog, bufSize, length, infoLog);
}

void DeleteShader(GLuint shader) {
    if (shader == 0) return;
    Shader *s = shaderArg(shader, "glDeleteShader: not a shader object");
    if (!s) return;
    if (s->attachCount > 0) s->deleteRequested = true;
    else destroyShader(s);
}

GLuint CreateProgram(void) {
    GLuint n = g.programs.gen();
    Program *p = g.programs.getOrCreate(n);
    VSM_ASSERT(p);
    if (!p) return 0;
    ensureProgramPriv(p);
    return n;
}

void AttachShader(GLuint program, GLuint shader) {
    Program *p = programArg(program, "glAttachShader: not a program object");
    if (!p) return;
    Shader *s = shaderArg(shader, "glAttachShader: not a shader object");
    if (!s) return;
    for (GLuint n : p->shaders)
        if (n == shader) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glAttachShader: already attached");
    p->shaders.push_back(shader);
    s->attachCount++;
}

void DetachShader(GLuint program, GLuint shader) {
    Program *p = programArg(program, "glDetachShader: not a program object");
    if (!p) return;
    Shader *s = shaderArg(shader, "glDetachShader: not a shader object");
    if (!s) return;
    for (size_t i = 0; i < p->shaders.size(); i++)
        if (p->shaders[i] == shader) return detach(p, i);
    VSM_GL_ERROR(GL_INVALID_OPERATION, "glDetachShader: not attached");
}

void BindAttribLocation(GLuint program, GLuint index, const GLchar *name) {
    Program *p = programArg(program, "glBindAttribLocation: not a program object");
    if (!p || !name) return;
    if (index >= (GLuint)kMaxVertexAttribs) return VSM_GL_ERROR(GL_INVALID_VALUE, "glBindAttribLocation: index >= GL_MAX_VERTEX_ATTRIBS");
    if (strncmp(name, "gl_", 3) == 0) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glBindAttribLocation: name starts with gl_");
    for (auto it = p->attribBindings.begin(); it != p->attribBindings.end();) // a name has one binding: the last one
        it = it->second == name ? p->attribBindings.erase(it) : std::next(it);
    p->attribBindings[index] = name;
}

void LinkProgram(GLuint program) {
    Program *p = programArg(program, "glLinkProgram: not a program object");
    if (!p) return;
    ProgramPriv *pp = ensureProgramPriv(p);
    pp->validateStatus = false;

    std::shared_ptr<CompiledSource> vs, fs;
    std::string early;   // a reason to fail before the translator is asked
    int nv = 0, nf = 0;
    for (GLuint sn : p->shaders) {
        Shader *s = g.shaders.get(sn);
        if (!s) continue;
        ShaderPriv *sp = ensureShaderPriv(s);
        if (!s->compiled || !sp->compiled || !sp->compiled->ok) { early = "ERROR: One or more attached shaders not successfully compiled\n"; continue; }
        if (s->type == GL_VERTEX_SHADER) { vs = sp->compiled; nv++; }
        else if (s->type == GL_FRAGMENT_SHADER) { fs = sp->compiled; nf++; }
    }
    if (early.empty() && (nv > 1 || nf > 1))
        early = "ERROR: more than one shader of a stage is attached; linking several shaders per stage is not supported by the Metal backend\n";

    std::vector<vsm_name_binding> bindings;
    for (auto &kv : p->attribBindings) bindings.push_back(vsm_name_binding{kv.second.c_str(), (int32_t)kv.first});
    vsm_link_options opt{};
    opt.attrib_bindings = bindings.data();
    opt.attrib_binding_count = (int32_t)bindings.size();
    // glBindFragDataLocation (any-mod pass): outputs without layout(location) take the bound colour number.
    std::vector<vsm_name_binding> fragBindings;
    for (auto &kv : pp->fragDataBindings) fragBindings.push_back(vsm_name_binding{kv.first.c_str(), (int32_t)kv.second});
    opt.frag_data_bindings = fragBindings.data();
    opt.frag_data_binding_count = (int32_t)fragBindings.size();
    opt.uniform_buffer_slot = kSlotDefaultUniforms;
    if (gTrimVaryings) opt.flags |= VSM_LINK_TRIM_VARYINGS;

    ProgramRef ref;
    bool ok = false;
    if (early.empty()) {
        ref = linkCached(vs.get(), fs.get(), opt);
        ok = ref && vsm_program_ok(ref->p);
        p->infoLog = ref ? vsm_program_log(ref->p) : "ERROR: internal: link failed\n";
    } else {
        p->infoLog = early;
    }
    p->linked = ok;
    if (const char *dump = getenv("VSMETAL_M4_LOGDUMP")) { // debugging: every link log, to compare with a recording
        if (FILE *f = fopen(dump, "a")) {
            fprintf(f, "program %u link %s, %zu bytes:\n%s", program, ok ? "ok" : "FAILED", p->infoLog.size(), p->infoLog.c_str());
            fclose(f);
        }
    }
    const bool current = g.programPtr == p;
    if (ok) {
        pp->last = pp->exec = buildExec(std::move(ref), vs, fs, opt);
        p->linkVersion++;
        if (gEagerMetal) prepareMetal(pp->exec.get(), program);
        if (current) g.dirty |= DIRTY_PROGRAM | DIRTY_TEXTURES | DIRTY_UNIFORM_BUFFERS;
    } else {
        pp->last.reset();
        if (!current) pp->exec.reset(); // a program in use keeps drawing with its old executable, as in GL
    }
}

void GetProgramiv(GLuint program, GLenum pname, GLint *params) {
    Program *p = programArg(program, "glGetProgramiv: not a program object");
    if (!p || !params) return;
    ProgramPriv *pp = ensureProgramPriv(p);
    const vsm_reflection *r = pp->last ? pp->last->r : nullptr;
    switch (pname) {
    case GL_DELETE_STATUS: *params = p->deleteRequested ? GL_TRUE : GL_FALSE; break;
    case GL_LINK_STATUS: *params = p->linked ? GL_TRUE : GL_FALSE; break;
    case GL_VALIDATE_STATUS: *params = pp->validateStatus ? GL_TRUE : GL_FALSE; break;
    case GL_INFO_LOG_LENGTH: *params = p->infoLog.empty() ? 0 : (GLint)p->infoLog.size() + 1; break;
    case GL_ATTACHED_SHADERS: *params = (GLint)p->shaders.size(); break;
    case GL_ACTIVE_UNIFORMS: *params = r ? r->uniform_count : 0; break;
    case GL_ACTIVE_UNIFORM_MAX_LENGTH: *params = r ? r->max_uniform_name_length : 0; break;
    case GL_ACTIVE_ATTRIBUTES: *params = r ? r->attribute_count : 0; break;
    case GL_ACTIVE_ATTRIBUTE_MAX_LENGTH: {
        GLint m = 0;
        for (int i = 0; r && i < r->attribute_count; i++) m = std::max(m, (GLint)strlen(r->attributes[i].name) + 1);
        *params = m;
        break;
    }
    case GL_ACTIVE_UNIFORM_BLOCKS: *params = r ? r->uniform_block_count : 0; break;
    case GL_ACTIVE_UNIFORM_BLOCK_MAX_NAME_LENGTH: {
        GLint m = 0;
        for (int i = 0; r && i < r->uniform_block_count; i++) m = std::max(m, (GLint)strlen(r->uniform_blocks[i].name) + 1);
        *params = m;
        break;
    }
    case GL_TRANSFORM_FEEDBACK_VARYINGS: case GL_TRANSFORM_FEEDBACK_VARYING_MAX_LENGTH: *params = 0; break;
    case GL_TRANSFORM_FEEDBACK_BUFFER_MODE: *params = GL_INTERLEAVED_ATTRIBS; break;
    case GL_PROGRAM_BINARY_RETRIEVABLE_HINT: *params = pp->binaryRetrievableHint ? GL_TRUE : GL_FALSE; break;
    case GL_PROGRAM_BINARY_LENGTH: *params = 0; break;   // no binary formats (any-mod pass; Apple answers 0)
    case GL_PROGRAM_SEPARABLE: *params = pp->separable ? GL_TRUE : GL_FALSE; break;
    default: VSM_GL_ERROR(GL_INVALID_ENUM, "glGetProgramiv: unknown or unsupported pname");
    }
}

void GetProgramInfoLog(GLuint program, GLsizei bufSize, GLsizei *length, GLchar *infoLog) {
    Program *p = programArg(program, "glGetProgramInfoLog: not a program object");
    if (p) copyLog(p->infoLog, bufSize, length, infoLog);
}

void DeleteProgram(GLuint program) {
    if (program == 0) return;
    Program *p = programArg(program, "glDeleteProgram: not a program object");
    if (!p) return;
    if (g.programPtr == p) p->deleteRequested = true; // finished by onProgramUnbound when it stops being current
    else destroyProgram(p);
}

GLint GetUniformLocation(GLuint program, const GLchar *name) {
    Program *p = programArg(program, "glGetUniformLocation: not a program object");
    if (!p) return -1;
    ProgramPriv *pp = ensureProgramPriv(p);
    if (!pp->last) { VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetUniformLocation: program not linked"); return -1; }
    if (!name) return -1;
    int32_t loc = vsm_program_uniform_location(pp->last->prog->p, name);
    if (loc >= 0 && strchr(name, '[')) {
        // "x[0]" names an element only when x is an array (the translator also accepts it for a plain uniform).
        const vsm_reflection *r = pp->last->r;
        const vsm_uniform &u = r->uniforms[r->locations[loc].uniform_index];
        if (u.array_size == 1 && u.array_stride == 0 && !strchr(u.name, '[')) return -1;
    }
    return loc;
}

GLuint GetUniformBlockIndex(GLuint program, const GLchar *uniformBlockName) {
    Program *p = programArg(program, "glGetUniformBlockIndex: not a program object");
    if (!p) return GL_INVALID_INDEX;
    ProgramPriv *pp = ensureProgramPriv(p);
    if (!pp->last) { VSM_GL_ERROR(GL_INVALID_OPERATION, "glGetUniformBlockIndex: program not linked"); return GL_INVALID_INDEX; }
    if (!uniformBlockName) return GL_INVALID_INDEX;
    int32_t i = vsm_program_uniform_block_index(pp->last->prog->p, uniformBlockName);
    return i < 0 ? GL_INVALID_INDEX : (GLuint)i;
}

void UniformBlockBinding(GLuint program, GLuint uniformBlockIndex, GLuint uniformBlockBinding) {
    Program *p = programArg(program, "glUniformBlockBinding: not a program object");
    if (!p) return;
    ProgramPriv *pp = ensureProgramPriv(p);
    if (!pp->last) return VSM_GL_ERROR(GL_INVALID_OPERATION, "glUniformBlockBinding: program not linked");
    Exec *e = pp->last.get();
    if (uniformBlockIndex >= e->blockBindings.size()) return VSM_GL_ERROR(GL_INVALID_VALUE, "glUniformBlockBinding: no such block");
    if (uniformBlockBinding >= (GLuint)kMaxUniformBufferBindings) return VSM_GL_ERROR(GL_INVALID_VALUE, "glUniformBlockBinding: binding >= GL_MAX_UNIFORM_BUFFER_BINDINGS");
    if (e->blockBindings[uniformBlockIndex] != uniformBlockBinding) {
        e->blockBindings[uniformBlockIndex] = uniformBlockBinding;
        if (g.programPtr == p) g.dirty |= DIRTY_UNIFORM_BUFFERS;
    }
}

} // namespace gl
} // namespace vsm
