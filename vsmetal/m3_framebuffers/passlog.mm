// M3 diagnostics: a per-frame log of the render passes (attachments, load and store actions, texture reads between
// passes) and, optionally, each pass's GPU time from Metal's stage-boundary timestamp counters.
//
//   VSMETAL_PASS_LOG=<path>   after every frame, <path> is rewritten with that frame's passes (text, one line per event)
//   VSMETAL_PASS_TIMES=1      also sample GPU timestamps at the start and end of each pass's vertex and fragment stages
//                             (waits for the GPU at the end of each frame: diagnostics only, never for timing a frame)
//
// Off (both unset), every hook is one predictable branch on a static flag.
#include <cstdio>
#include <cstdlib>
#include <string>
#include <unistd.h>
#include <mach/mach_time.h>
#include <vector>
#include <unordered_set>

#include "m3_framebuffers/m3_internal.h"
#include "m3_framebuffers/passlog.h"
#include "m4_shaders/m4_internal.h"
#include <unordered_map>
#include <sys/stat.h>

namespace vsm { namespace m3 { namespace passlog {

bool gOn = false;
static bool sInit = false, sTimes = false;
static std::string sPath, sFrame;
static int sPassIndex = 0;
static id<MTLCounterSampleBuffer> sSamples = nil;
static const int kMaxTimedPasses = 512;
struct TimedPass { int index; std::string what; };
static std::vector<TimedPass> sTimed;
static uint64_t sBytesStored = 0, sBytesLoaded = 0, sBytesMemoryless = 0, sAttachmentBytes = 0;
static int sLoads[3], sStores[3];
static std::unordered_set<void *> sSeen; // load: clear, load, dontcare; store: store, dontcare, memoryless

// VSMETAL_DRAW_STATS=1 (with VSMETAL_PASS_LOG): per draw, the program, indices, vertex output components and the
// samples that passed the depth/stencil tests (a counting visibility buffer of this diagnostic's own, which replaces
// M7's on every pass: occlusion queries give wrong answers while it is on). Diagnostics only.
static bool sStats = false;
static id<MTLBuffer> sVis = nil;
static const int kMaxDrawStats = 16384;
struct DrawRec { int pass; uint32_t prog; uint64_t indices; uint32_t instances; uint8_t depthTest, depthWrite, blend; };
static std::vector<DrawRec> sDraws;
// VSM_GPU2_SKIPZERO=1 (measurement only, breaks the picture in general): skip draw k of the frame if draw k of the
// previous frame passed no samples. In a replay loop of one frame that removes exactly the draws that are invisible.
static std::vector<uint64_t> sPrevCounts;
static int sSkipZero = -1;
struct ProgInfo { uint32_t hash; int outComps; int outVaryings; bool discard; bool fragDepth; };
static std::unordered_map<const void *, ProgInfo> sProgs;
static std::string sDumpDir;
static int sPassW[kMaxTimedPasses], sPassH[kMaxTimedPasses];
static int compsOf(uint32_t t) {
    switch (t) {
    case 0x1406: case 0x1404: case 0x1405: case 0x8B56: return 1;  // float int uint bool
    case 0x8B50: case 0x8B53: case 0x8DC6: return 2;
    case 0x8B51: case 0x8B54: case 0x8DC7: return 3;
    case 0x8B52: case 0x8B55: case 0x8DC8: case 0x8B5A: return 4; // vec4, mat2
    case 0x8B5B: return 9; case 0x8B5C: return 16;
    default: return 4;
    }
}

void init() {
    if (sInit) return;
    sInit = true;
    const char *p = getenv("VSMETAL_PASS_LOG");
    if (p && *p) { sPath = p; gOn = true; }
    const char *t = getenv("VSMETAL_PASS_TIMES");
    if (gOn && t && *t == '1') {
        for (id<MTLCounterSet> cs in dev.device.counterSets) {
            if (![cs.name isEqualToString:MTLCommonCounterSetTimestamp]) continue;
            if (![dev.device supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary]) break;
            MTLCounterSampleBufferDescriptor *d = [MTLCounterSampleBufferDescriptor new];
            d.counterSet = cs;
            d.storageMode = MTLStorageModeShared;
            d.sampleCount = kMaxTimedPasses * 4;
            NSError *err = nil;
            sSamples = [dev.device newCounterSampleBufferWithDescriptor:d error:&err];
            if (sSamples) sTimes = true;
            else fprintf(stderr, "[passlog] no counter sample buffer: %s\n", err.localizedDescription.UTF8String);
        }
        if (!sTimes) fprintf(stderr, "[passlog] stage-boundary timestamps are not available\n");
    }
    const char *ds = getenv("VSMETAL_DRAW_STATS");
    if (gOn && ds && *ds == '1') {
        sVis = [dev.device newBufferWithLength:kMaxDrawStats * 8 options:MTLResourceStorageModeShared];
        memset(cpuOf(sVis), 0, kMaxDrawStats * 8);
        sStats = sVis != nil;
        if (const char *dd = getenv("VSMETAL_DRAW_STATS_DUMP")) { sDumpDir = dd; mkdir(dd, 0755); }
    }
}

static const char *fmtName(MTLPixelFormat f) {
    switch (f) {
    case MTLPixelFormatRGBA8Unorm: return "RGBA8";
    case MTLPixelFormatBGRA8Unorm: return "BGRA8";
    case MTLPixelFormatRGBA16Float: return "RGBA16F";
    case MTLPixelFormatRGBA32Float: return "RGBA32F";
    case MTLPixelFormatR16Float: return "R16F";
    case MTLPixelFormatR32Float: return "R32F";
    case MTLPixelFormatRG16Float: return "RG16F";
    case MTLPixelFormatRGBA16Unorm: return "RGBA16";
    case MTLPixelFormatDepth32Float: return "D32F";
    case MTLPixelFormatDepth32Float_Stencil8: return "D32FS8";
    case MTLPixelFormatStencil8: return "S8";
    default: { static char b[32]; snprintf(b, sizeof b, "fmt%d", (int)f); return b; }
    }
}
static size_t bpp(MTLPixelFormat f) {
    switch (f) {
    case MTLPixelFormatRGBA16Float: case MTLPixelFormatRGBA16Unorm: return 8;
    case MTLPixelFormatRGBA32Float: return 16;
    case MTLPixelFormatR16Float: return 2;
    case MTLPixelFormatDepth32Float_Stencil8: return 5;
    case MTLPixelFormatStencil8: return 1;
    default: return 4;
    }
}

static std::string texId(id<MTLTexture> tex, Texture *obj) {
    char b[64];
    if (obj) snprintf(b, sizeof b, "t%u", obj->name);
    else {
        const char *k = "?";
        for (auto &w : g.windows) {
            if (w->color == tex) k = "fb0c";
            else if (w->depthStencil == tex) k = "fb0d";
        }
        snprintf(b, sizeof b, "%s", k);
    }
    return b;
}

static void line(const char *s) { sFrame += s; sFrame += '\n'; }

static void attLine(std::string &o, const char *slot, MTLRenderPassAttachmentDescriptor *a, Texture *obj, int w, int h) {
    if (!a.texture) return;
    char b[256];
    const char *ld = a.loadAction == MTLLoadActionClear ? "C" : a.loadAction == MTLLoadActionLoad ? "L" : "D";
    bool memless = a.texture.storageMode == MTLStorageModeMemoryless;
    const char *st = memless ? "M" : a.storeAction == MTLStoreActionStore ? "S" : a.storeAction == MTLStoreActionUnknown ? "?" : "D";
    size_t bytes = (size_t)w * (size_t)h * bpp(a.texture.pixelFormat);
    if (sSeen.insert((__bridge void *)a.texture).second) sAttachmentBytes += a.texture.allocatedSize;
    if (!memless) {
        if (a.loadAction == MTLLoadActionLoad) sBytesLoaded += bytes;
        if (a.storeAction == MTLStoreActionStore) sBytesStored += bytes;
    } else sBytesMemoryless += bytes;
    sLoads[a.loadAction == MTLLoadActionClear ? 0 : a.loadAction == MTLLoadActionLoad ? 1 : 2]++;
    if (a.storeAction != MTLStoreActionUnknown) sStores[memless ? 2 : a.storeAction == MTLStoreActionStore ? 0 : 1]++;
    snprintf(b, sizeof b, " %s=%s[%s %dx%d L%u/S%u %s%s]", slot, texId(a.texture, obj).c_str(), fmtName(a.texture.pixelFormat),
             (int)a.texture.width, (int)a.texture.height, (unsigned)a.level, (unsigned)a.slice, ld, st);
    o += b;
}

void beginPass(MTLRenderPassDescriptor *d, GLuint fbName, Texture *const objs[kMaxColorAttachments + 2], const char *kind) {
    if (!sInit) init();
    if (!gOn) return;
    std::string o;
    char b[160];
    snprintf(b, sizeof b, "P%d %s fb%u %dx%d", sPassIndex, kind, fbName, (int)d.renderTargetWidth, (int)d.renderTargetHeight);
    o = b;
    for (int i = 0; i < kMaxColorAttachments; i++) {
        MTLRenderPassColorAttachmentDescriptor *a = d.colorAttachments[i];
        if (!a.texture) continue;
        char s[8]; snprintf(s, sizeof s, "c%d", i);
        attLine(o, s, a, objs ? objs[i] : nullptr, (int)d.renderTargetWidth, (int)d.renderTargetHeight);
    }
    attLine(o, "d", d.depthAttachment, objs ? objs[kMaxColorAttachments] : nullptr, (int)d.renderTargetWidth, (int)d.renderTargetHeight);
    if (d.stencilAttachment.texture && d.stencilAttachment.texture != d.depthAttachment.texture)
        attLine(o, "s", d.stencilAttachment, objs ? objs[kMaxColorAttachments + 1] : nullptr, (int)d.renderTargetWidth, (int)d.renderTargetHeight);
    if (sTimes && (int)sTimed.size() < kMaxTimedPasses) {
        int k = (int)sTimed.size();
        MTLRenderPassSampleBufferAttachmentDescriptor *sa = d.sampleBufferAttachments[0];
        sa.sampleBuffer = sSamples;
        sa.startOfVertexSampleIndex = (NSUInteger)(4 * k);
        sa.endOfVertexSampleIndex = (NSUInteger)(4 * k + 1);
        sa.startOfFragmentSampleIndex = (NSUInteger)(4 * k + 2);
        sa.endOfFragmentSampleIndex = (NSUInteger)(4 * k + 3);
        sTimed.push_back({sPassIndex, o});
    } else if (sTimes) {
        d.sampleBufferAttachments[0].sampleBuffer = nil;
    }
    if (sStats) d.visibilityResultBuffer = sVis;
    if (sPassIndex < kMaxTimedPasses) { sPassW[sPassIndex] = (int)d.renderTargetWidth; sPassH[sPassIndex] = (int)d.renderTargetHeight; }
    line(o.c_str());
    sPassIndex++;
}

bool drawStat(id<MTLRenderCommandEncoder> enc, uint64_t indices, uint32_t instances) {
    if (sSkipZero < 0) sSkipZero = getenv("VSM_GPU2_SKIPZERO") && *getenv("VSM_GPU2_SKIPZERO") == '1';
    if (!sStats || (int)sDraws.size() >= kMaxDrawStats) return true;
    if (sSkipZero && sDraws.size() < sPrevCounts.size() && sPrevCounts[sDraws.size()] == 0 && g.depthTest) {
        sDraws.push_back({sPassIndex - 1, 0, 0, 0, 0, 0, 0});
        return false;
    }
    Program *p = g.programPtr;
    m4i::Exec *e = m4::execForTesting(p);
    if (!e) return true;
    auto it = sProgs.find(e);
    if (it == sProgs.end()) {
        ProgInfo pi{};
        std::string src = (e->vs ? e->vs->source : std::string()) + "\n//FS\n" + (e->fs ? e->fs->source : std::string());
        pi.hash = (uint32_t)std::hash<std::string>{}(src);
        pi.outComps = 4; // gl_Position
        if (e->r)
            for (int i = 0; i < e->r->varying_count; i++) {
                const vsm_varying &v = e->r->varyings[i];
                if (v.dropped || v.location < 0) continue;
                pi.outComps += compsOf(v.gl_type) * (v.array_size > 0 ? v.array_size : 1);
                pi.outVaryings++;
            }
        pi.discard = e->refl.usesDiscard;
        pi.fragDepth = e->refl.writesFragDepth;
        if (!sDumpDir.empty()) {
            char fn[512]; snprintf(fn, sizeof fn, "%s/%08x.glsl", sDumpDir.c_str(), pi.hash);
            if (FILE *f = fopen(fn, "w")) { fwrite(src.data(), 1, src.size(), f); fclose(f); }
            for (int st = 0; st < 2 && e->prog && e->prog->p; st++) {
                size_t n = 0; const char *m = vsm_program_msl(e->prog->p, st, &n);
                snprintf(fn, sizeof fn, "%s/%08x.%s.metal", sDumpDir.c_str(), pi.hash, st ? "frag" : "vert");
                if (m) if (FILE *f = fopen(fn, "w")) { fwrite(m, 1, n, f); fclose(f); }
            }
        }
        it = sProgs.emplace(e, pi).first;
    }
    const int k = (int)sDraws.size();
    [enc setVisibilityResultMode:MTLVisibilityResultModeCounting offset:(NSUInteger)k * 8];
    sDraws.push_back({sPassIndex - 1, it->second.hash, indices, instances, (uint8_t)g.depthTest, (uint8_t)(g.depthTest && g.depthMask), (uint8_t)g.blend});
    return true;
}

// Clears the sample-buffer attachment of a reused descriptor (the next pass may not be timed).
void afterEncoderCreated(MTLRenderPassDescriptor *d) {
    if (sTimes) d.sampleBufferAttachments[0].sampleBuffer = nil;
}

void storeResolved(int slot, MTLStoreAction a, uint64_t bytes) {
    if (!gOn) return;
    char b[96];
    snprintf(b, sizeof b, "  store %s -> %s", slot == -1 ? "d" : slot == -2 ? "s" : ("c" + std::to_string(slot)).c_str(), a == MTLStoreActionStore ? "S" : "D");
    if (a == MTLStoreActionStore) { sBytesStored += bytes; sStores[0]++; } else sStores[1]++;
    line(b);
}

void endPass(int why) {
    if (!gOn) return;
    static const char *names[] = {"fbchange", "drawbuffers", "readback", "textureuse", "upload", "present", "commit", "other"};
    char b[64]; snprintf(b, sizeof b, "  end %s", why >= 0 && why < 8 ? names[why] : "?");
    line(b);
}

void read(Texture *t, int why) {
    if (!gOn || !t) return;
    static const char *names[] = {"fbchange", "drawbuffers", "readback", "sample", "upload", "present", "commit", "other"};
    char b[96]; snprintf(b, sizeof b, "  read t%u %s", t->name, why >= 0 && why < 8 ? names[why] : "?");
    line(b);
}
void note(const char *s) {
    if (!gOn) return;
    line(s);
}

void frameEnded() {
    if (!gOn) return;
    char b[512];
    snprintf(b, sizeof b, "FRAME passes %d loads clear/load/dontcare %d/%d/%d stores store/dontcare/memoryless %d/%d/%d bytes loaded %.1f MB stored %.1f MB memoryless %.1f MB attachment memory %.1f MB",
             sPassIndex, sLoads[0], sLoads[1], sLoads[2], sStores[0], sStores[1], sStores[2], sBytesLoaded / 1048576.0, sBytesStored / 1048576.0,
             sBytesMemoryless / 1048576.0, sAttachmentBytes / 1048576.0);
    std::string out = sFrame;
    out += b;
    out += '\n';
    if (sTimes && !sTimed.empty()) {
        cmd::waitForCommitted();
        NSData *data = [sSamples resolveCounterRange:NSMakeRange(0, sTimed.size() * 4)];
        const MTLCounterResultTimestamp *ts = (const MTLCounterResultTimestamp *)data.bytes;
        // GPU timestamp ticks to ns: calibrate against the CPU clock (mach ticks are ns-scaled with timebase)
        static double nsPerTick = 0;
        if (nsPerTick == 0) {
            MTLTimestamp c0, g0, c1, g1;
            [dev.device sampleTimestamps:&c0 gpuTimestamp:&g0];
            usleep(20000);
            [dev.device sampleTimestamps:&c1 gpuTimestamp:&g1];
            // sampleTimestamps gives the CPU time in nanoseconds (measured: 20 ms of usleep = 2e7 CPU units)
            nsPerTick = g1 > g0 ? (double)(c1 - c0) / (double)(g1 - g0) : 1.0;
            fprintf(stderr, "[passlog] GPU timestamp: %.4f ns per tick (cpu %llu, gpu %llu over 20 ms)\n", nsPerTick, (unsigned long long)(c1 - c0), (unsigned long long)(g1 - g0));
        }
        double total = 0;
        uint64_t first = UINT64_MAX, lastT = 0;
        for (size_t i = 0; i < sTimed.size() && data; i++) {
            uint64_t sv = ts[4 * i].timestamp, ev = ts[4 * i + 1].timestamp, sf = ts[4 * i + 2].timestamp, ef = ts[4 * i + 3].timestamp;
            auto ok = [](uint64_t x) { return x != MTLCounterErrorValue && x != 0; };
            double v = ok(sv) && ok(ev) && ev >= sv ? (ev - sv) * nsPerTick * 1e-6 : -1;
            double f = ok(sf) && ok(ef) && ef >= sf ? (ef - sf) * nsPerTick * 1e-6 : -1;
            uint64_t s0 = ok(sv) ? sv : sf, e0 = ok(ef) ? ef : ev;
            double span = ok(s0) && ok(e0) && e0 >= s0 ? (e0 - s0) * nsPerTick * 1e-6 : -1;
            if (span > 0) total += span;
            if (ok(s0) && s0 < first) first = s0;
            if (ok(e0) && e0 > lastT) lastT = e0;
            snprintf(b, sizeof b, "T P%d span %.3f vtx %.3f frag %.3f | %s", sTimed[i].index, span, v, f, sTimed[i].what.c_str());
            out += b;
            out += '\n';
        }
        snprintf(b, sizeof b, "TIMES sum-of-pass-spans %.3f ms, first-to-last %.3f ms", total, lastT > first ? (lastT - first) * nsPerTick * 1e-6 : 0.0);
        out += b;
        out += '\n';
    }
    if (sStats && !sDraws.empty()) {
        cmd::waitForCommitted();
        const uint64_t *cnt = (const uint64_t *)cpuOf(sVis);
        struct Agg { uint64_t draws = 0, idx = 0, outBytes = 0, frags = 0; std::string progs; };
        std::vector<Agg> agg(sPassIndex > 0 ? sPassIndex : 1);
        std::unordered_map<uint32_t, ProgInfo> byHash;
        for (auto &kv : sProgs) byHash[kv.second.hash] = kv.second;
        for (size_t i = 0; i < sDraws.size(); i++) {
            const DrawRec &r = sDraws[i];
            const ProgInfo &pi = byHash[r.prog];
            snprintf(b, sizeof b, "D P%d prog %08x idx %llu inst %u outc %d discard %d fdepth %d dt %d dw %d blend %d samples %llu", r.pass, r.prog,
                     (unsigned long long)r.indices, r.instances, pi.outComps, (int)pi.discard, (int)pi.fragDepth, r.depthTest, r.depthWrite, r.blend,
                     (unsigned long long)cnt[i]);
            out += b; out += '\n';
            if (r.pass >= 0 && r.pass < (int)agg.size()) {
                Agg &a = agg[r.pass];
                a.draws++; a.idx += r.indices * r.instances; a.outBytes += r.indices * r.instances * (uint64_t)pi.outComps * 4; a.frags += cnt[i];
                char h[12]; snprintf(h, sizeof h, "%08x", r.prog);
                if (a.progs.find(h) == std::string::npos) { if (!a.progs.empty()) a.progs += ","; a.progs += h; }
            }
        }
        for (size_t p = 0; p < agg.size(); p++) {
            const Agg &a = agg[p];
            if (!a.draws) continue;
            double px = p < (size_t)kMaxTimedPasses ? (double)sPassW[p] * sPassH[p] : 0;
            snprintf(b, sizeof b, "S P%zu draws %llu indices %llu outMB %.1f samples %llu pixels %.0f depth-passing/pixel %.2f progs %s", p,
                     (unsigned long long)a.draws, (unsigned long long)a.idx, a.outBytes / 1048576.0, (unsigned long long)a.frags, px, px > 0 ? a.frags / px : 0.0,
                     a.progs.c_str());
            out += b; out += '\n';
        }
        if (sSkipZero && sPrevCounts.empty()) sPrevCounts.assign(cnt, cnt + sDraws.size()); // learn once (warm-up frame)
        memset(cpuOf(sVis), 0, std::min<size_t>(sDraws.size(), kMaxDrawStats) * 8);
        sDraws.clear();
    }
    FILE *f = fopen((sPath + ".tmp").c_str(), "w");
    if (f) {
        fwrite(out.data(), 1, out.size(), f);
        fclose(f);
        rename((sPath + ".tmp").c_str(), sPath.c_str());
    }
    sFrame.clear();
    sTimed.clear();
    sPassIndex = 0;
    sSeen.clear();
    sBytesLoaded = sBytesStored = sBytesMemoryless = sAttachmentBytes = 0;
    for (int i = 0; i < 3; i++) sLoads[i] = sStores[i] = 0;
}

}}} // namespace vsm::m3::passlog
