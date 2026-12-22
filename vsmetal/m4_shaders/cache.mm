// M4: the translation caches.
//
//   compile cache   (stage, source text)           -> status + log          memory (shared objects) and disk
//   link cache      vsm_cache_key_for(sources, options) -> translator program memory (shared objects) and disk
//   library cache   MSL text                        -> MTLLibrary            memory
//
// Keys are content hashes of the final source text, never names: a settings change makes the engine recompile
// every program (ShaderRegistry::ReloadShaders) with new #defines, and switching back finds the old entries.
//
// Disk layout: <base>/<OS build>-<UUID of the image that contains the translator>/{c,l}-<key>.bin, written to a
// temporary name and renamed into place. The image UUID changes with every build of the backend, so a translator
// change can never be served stale results even if VSM_SHADER_VERSION was not bumped. <base> is
// $VSMETAL_SHADER_CACHE ("off" or "0" disables the disk cache), else ~/Library/Caches/vsmetal/shaders.
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>

#include <chrono>
#include <cstdio>
#include <cstring>
#include <unordered_map>

#include "m4_shaders/m4_internal.h"

namespace vsm {
namespace m4i {

CacheStats cstats;

namespace {

double nowMs() {
    using namespace std::chrono;
    return duration<double, std::milli>(steady_clock::now().time_since_epoch()).count();
}

struct Key {
    uint64_t hi, lo;
    bool operator==(const Key &o) const { return hi == o.hi && lo == o.lo; }
};
struct KeyHash {
    size_t operator()(const Key &k) const { return (size_t)(k.hi ^ (k.lo * 0x9E3779B97F4A7C15ull)); }
};
Key keyOf(vsm_cache_key k) { return Key{k.hi, k.lo}; }

// Compile keys put the source in the vertex or the fragment position of the link key, so the two stages never
// collide and no compile key equals a link key of real programs (those have both sources).
Key compileKey(int stage, const std::string &src) {
    if (stage == VSM_STAGE_VERTEX) return keyOf(vsm_cache_key_for(src.data(), src.size(), "", 0, nullptr));
    return keyOf(vsm_cache_key_for("", 0, src.data(), src.size(), nullptr));
}

std::unordered_map<Key, std::weak_ptr<CompiledSource>, KeyHash> sCompiled;
std::unordered_map<Key, std::weak_ptr<ProgramHandle>, KeyHash> sLinked;
std::unordered_map<Key, id<MTLLibrary>, KeyHash> sLibraries;
std::unordered_map<Key, std::string, KeyHash> sLibraryErrors;

// ---- disk -------------------------------------------------------------------------------------------------------
std::string sDir;
bool sDirKnown = false;
const char *sDirOverride = nullptr;
bool sDirOverridden = false;

std::string imageTag() {
    char build[64] = "unknown";
    size_t n = sizeof build;
    if (sysctlbyname("kern.osversion", build, &n, nullptr, 0) != 0) strcpy(build, "unknown");
    // UUID of the Mach-O image the translator is linked into (libvsmetal.dylib, or a test executable).
    std::string uuid = "nouuid";
    Dl_info info;
    if (dladdr((const void *)&vsm_program_link, &info) && info.dli_fbase) {
        const mach_header_64 *h = (const mach_header_64 *)info.dli_fbase;
        const uint8_t *lc = (const uint8_t *)(h + 1);
        for (uint32_t i = 0; i < h->ncmds; i++) {
            const load_command *cmd = (const load_command *)lc;
            if (cmd->cmd == LC_UUID) {
                const uint8_t *u = ((const uuid_command *)cmd)->uuid;
                char s[33];
                for (int j = 0; j < 16; j++) snprintf(s + j * 2, 3, "%02x", u[j]);
                uuid = s;
                break;
            }
            lc += cmd->cmdsize;
        }
    }
    return std::string(build) + "-" + uuid;
}

bool mkdirs(const std::string &path) {
    std::string cur;
    for (size_t i = 0; i <= path.size(); i++) {
        if (i == path.size() || path[i] == '/') {
            if (!cur.empty() && mkdir(cur.c_str(), 0755) != 0 && errno != EEXIST) return false;
        }
        if (i < path.size()) cur += path[i];
    }
    return true;
}

std::string pathFor(char kind, const Key &k) {
    char name[64];
    snprintf(name, sizeof name, "/%c-%016llx%016llx.bin", kind, (unsigned long long)k.hi, (unsigned long long)k.lo);
    return cacheDirectory() + name;
}

bool readFile(const std::string &path, std::string *out) {
    int fd = open(path.c_str(), O_RDONLY);
    if (fd < 0) return false;
    struct stat st;
    bool ok = fstat(fd, &st) == 0 && st.st_size > 0 && st.st_size < (64 << 20);
    if (ok) {
        out->resize((size_t)st.st_size);
        ok = read(fd, out->data(), out->size()) == (ssize_t)out->size();
    }
    close(fd);
    return ok;
}

// Writes go to a serial background queue (they cost about 1 ms each, mostly the file system): the main thread only
// copies the bytes. The worker touches nothing but the file and its own copy; a write still pending when the same
// key is read again only means a cache miss.
dispatch_queue_t writeQueue() {
    static dispatch_queue_t q = dispatch_queue_create("vsmetal.m4.shader-cache", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    return q;
}

void writeFile(const std::string &path, const void *data, size_t size) {
    std::string *bytes = new std::string((const char *)data, size);
    std::string *dest = new std::string(path);
    cstats.diskWrites++;
    dispatch_async(writeQueue(), ^{
        std::string tmp = *dest + ".tmp." + std::to_string(getpid());
        int fd = open(tmp.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
        if (fd >= 0) {
            bool ok = write(fd, bytes->data(), bytes->size()) == (ssize_t)bytes->size();
            close(fd);
            if (!ok || rename(tmp.c_str(), dest->c_str()) != 0) unlink(tmp.c_str());
        }
        delete bytes;
        delete dest;
    });
}

const uint32_t kCompileMagic = 0x43534D56; // "VSMC"

} // namespace

const std::string &cacheDirectory() {
    if (sDirKnown) return sDir;
    sDirKnown = true;
    sDir.clear();
    const char *env = sDirOverridden ? sDirOverride : getenv("VSMETAL_SHADER_CACHE");
    std::string base;
    if (env && *env) {
        if (!strcmp(env, "off") || !strcmp(env, "0")) return sDir;
        base = env;
    } else {
        VSM_POOL {
            NSArray *dirs = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
            if (dirs.count) base = std::string([dirs[0] UTF8String]) + "/vsmetal/shaders";
        }
    }
    if (base.empty()) return sDir;
    std::string dir = base + "/" + imageTag();
    if (!mkdirs(dir)) {
        VSM_WARN("M4: cannot create the shader cache directory %s; the disk cache is off", dir.c_str());
        return sDir;
    }
    sDir = dir;
    VSM_INFO("M4: shader cache %s", sDir.c_str());
    return sDir;
}

void setCacheDirectoryForTesting(const char *dir) {
    sDirOverridden = dir != nullptr;
    sDirOverride = dir;
    sDirKnown = false;
}
} // namespace m4i

namespace m4 {
// vsm_set_shader_cache_dir: "" = off, null = the default (environment, then ~/Library/Caches).
void setCacheDirectory(const char *dirOrNull) {
    static std::string sChosen;
    if (!dirOrNull) return m4i::setCacheDirectoryForTesting(nullptr);
    sChosen = *dirOrNull ? dirOrNull : "off";
    m4i::setCacheDirectoryForTesting(sChosen.c_str());
}
} // namespace m4

namespace m4i {

// ---- compile ----------------------------------------------------------------------------------------------------

CompiledSource::~CompiledSource() {
    if (sh) vsm_shader_free(sh);
}

const vsm_shader *CompiledSource::get() {
    if (!sh && stage >= 0) {
        double t = nowMs();
        sh = vsm_shader_compile(stage, source.data(), source.size());
        cstats.compileMs += nowMs() - t;
        cstats.lazyCompiles++;
        if ((vsm_shader_ok(sh) != 0) != ok)
            VSM_ERR("M4: shader cache entry disagrees with the translator (cached %s, now %s); using the translator's result", ok ? "ok" : "failed", vsm_shader_ok(sh) ? "ok" : "failed");
    }
    return sh;
}

std::shared_ptr<CompiledSource> compileShared(int stage, const std::string &source) {
    const Key k = compileKey(stage, source);
    auto it = sCompiled.find(k);
    if (it != sCompiled.end()) {
        if (auto c = it->second.lock()) {
            if (c->stage == stage && c->source == source) { cstats.compileCacheHits++; return c; }
        }
    }
    auto c = std::make_shared<CompiledSource>();
    c->stage = stage;
    c->source = source;
    const std::string &dir = cacheDirectory();
    bool hit = false;
    if (!dir.empty()) {
        double t = nowMs();
        std::string blob;
        if (readFile(pathFor('c', k), &blob)) {
            uint32_t magic = 0, ok = 0;
            if (blob.size() >= 8) { memcpy(&magic, blob.data(), 4); memcpy(&ok, blob.data() + 4, 4); }
            if (magic == kCompileMagic && ok <= 1) {
                c->ok = ok != 0;
                c->log.assign(blob.data() + 8, blob.size() - 8);
                hit = true;
                cstats.compileCacheHits++;
            } else {
                cstats.diskReadFailures++;
            }
        }
        cstats.diskMs += nowMs() - t;
    }
    if (!hit) {
        double t = nowMs();
        c->sh = vsm_shader_compile(stage, source.data(), source.size());
        cstats.compileMs += nowMs() - t;
        cstats.compiles++;
        stats.shaderTranslations++;
        c->ok = vsm_shader_ok(c->sh) != 0;
        c->log = vsm_shader_log(c->sh);
        if (!dir.empty()) {
            double t2 = nowMs();
            std::string blob(8, '\0');
            uint32_t ok = c->ok ? 1 : 0;
            memcpy(blob.data(), &kCompileMagic, 4);
            memcpy(blob.data() + 4, &ok, 4);
            blob += c->log;
            writeFile(pathFor('c', k), blob.data(), blob.size());
            cstats.diskMs += nowMs() - t2;
        }
    } else {
        stats.shaderCacheHits++;
    }
    sCompiled[k] = c;
    return c;
}

// ---- link -------------------------------------------------------------------------------------------------------

ProgramRef linkCached(CompiledSource *vs, CompiledSource *fs, const vsm_link_options &opt) {
    auto ref = std::make_shared<ProgramHandle>();
    if (!vs || !fs) { // nothing to cache: the translator writes GL's message for a missing stage
        ref->p = vsm_program_link(vs ? vs->get() : nullptr, fs ? fs->get() : nullptr, &opt);
        return ref;
    }
    const Key k = keyOf(vsm_cache_key_for(vs->source.data(), vs->source.size(), fs->source.data(), fs->source.size(), &opt));
    auto it = sLinked.find(k);
    if (it != sLinked.end()) {
        if (auto p = it->second.lock()) { cstats.linkMemoryHits++; stats.shaderCacheHits++; return p; }
    }
    const std::string &dir = cacheDirectory();
    if (!dir.empty()) {
        double t = nowMs();
        std::string blob;
        if (readFile(pathFor('l', k), &blob)) {
            ref->p = vsm_program_deserialize((const uint8_t *)blob.data(), blob.size());
            if (!ref->p) cstats.diskReadFailures++;
        }
        cstats.diskMs += nowMs() - t;
        if (ref->p) {
            cstats.linkDiskHits++;
            stats.shaderCacheHits++;
            sLinked[k] = ref;
            return ref;
        }
    }
    double t = nowMs();
    ref->p = vsm_program_link(vs->get(), fs->get(), &opt);
    cstats.linkMs += nowMs() - t;
    cstats.links++;
    stats.shaderTranslations++;
    if (!dir.empty()) {
        double t2 = nowMs();
        size_t size = 0;
        uint8_t *blob = vsm_program_serialize(ref->p, &size);
        if (blob) {
            writeFile(pathFor('l', k), blob, size);
            free(blob);
        }
        cstats.diskMs += nowMs() - t2;
    }
    sLinked[k] = ref;
    return ref;
}

// ---- Metal libraries ----------------------------------------------------------------------------------------------

id<MTLLibrary> libraryFor(const char *msl, size_t length, std::string *error) {
    const Key k = keyOf(vsm_cache_key_for(msl, length, nullptr, 0, nullptr));
    auto it = sLibraries.find(k);
    if (it != sLibraries.end()) {
        cstats.metalLibraryHits++;
        if (!it->second && error) *error = sLibraryErrors[k];
        return it->second;
    }
    id<MTLLibrary> lib = nil;
    std::string err;
    double t = nowMs();
    VSM_POOL {
        MTLCompileOptions *o = [MTLCompileOptions new];
        o.languageVersion = MTLLanguageVersion2_4; // what the translator generates (vsm_link_options.msl_version 0)
        // Fast math stays on (Metal's default): the translator's image comparisons against Apple's GL were made
        // with it.
        if (memmem(msl, length, "[[invariant]]", 13)) o.preserveInvariance = YES;
        NSString *src = [[NSString alloc] initWithBytes:msl length:length encoding:NSUTF8StringEncoding];
        NSError *e = nil;
        lib = src ? [dev.device newLibraryWithSource:src options:o error:&e] : nil;
        if (!lib) err = e ? [[e localizedDescription] UTF8String] : "the MSL is not valid UTF-8";
    }
    cstats.metalMs += nowMs() - t;
    cstats.metalLibraries++;
    sLibraries[k] = lib;
    if (!lib) sLibraryErrors[k] = err;
    if (error) *error = err;
    return lib;
}

void resetCaches() {
    const CacheStats &c = cstats;
    if (c.compiles + c.compileCacheHits + c.links + c.linkMemoryHits + c.linkDiskHits)
        VSM_INFO("M4: translator %llu compiles (%.0f ms) + %llu lazy, %llu links (%.0f ms); cache hits %llu compile, %llu link memory, "
                 "%llu link disk (disk I/O %.0f ms, %llu writes); %llu Metal libraries (%.0f ms), %llu library hits",
                 (unsigned long long)c.compiles, c.compileMs, (unsigned long long)c.lazyCompiles, (unsigned long long)c.links, c.linkMs,
                 (unsigned long long)c.compileCacheHits, (unsigned long long)c.linkMemoryHits, (unsigned long long)c.linkDiskHits, c.diskMs,
                 (unsigned long long)c.diskWrites, (unsigned long long)c.metalLibraries, c.metalMs, (unsigned long long)c.metalLibraryHits);
    dispatch_sync(writeQueue(), ^{}); // pending cache writes land before anyone looks again
    sCompiled.clear();
    sLinked.clear();
    sLibraries.clear();
    sLibraryErrors.clear();
}

} // namespace m4i
} // namespace vsm
