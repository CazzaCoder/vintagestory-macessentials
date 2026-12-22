// The Metal device and the frame command stream. See vsm/device.h for the rules.
#include <atomic>
#include <mutex>
#include <vector>

#include "vsm/context.h"
#include "vsm/device.h"
#include "vsm/log.h"

namespace vsm {

Device dev;

namespace cmd {

static id<MTLCommandBuffer> sOpen = nil;      // the frame command buffer being recorded
static id<MTLCommandBuffer> sLastCommitted = nil;
static uint64_t sSerial = 1;                   // serial of sOpen (or of the next one)
static std::atomic<uint64_t> sCompleted{0};
static std::atomic<uint64_t> sGpuNanos{0};
struct Deferred { uint64_t after; void (^block)(void); };
static std::vector<Deferred> sDeferred;        // main thread only

id<MTLCommandBuffer> current() {
    if (!sOpen) {
        VSM_POOL {
            sOpen = [dev.queue commandBuffer];
            stats.commandBuffers++;
        }
    }
    return sOpen;
}

bool isOpen() { return sOpen != nil; }
uint64_t serial() { return sSerial; }
uint64_t completedSerial() { return sCompleted.load(std::memory_order_acquire); }

id<MTLBlitCommandEncoder> blitEncoder() { return [current() blitCommandEncoder]; }

static void runDeferred() {
    uint64_t done = completedSerial();
    for (size_t i = 0; i < sDeferred.size();) {
        if (sDeferred[i].after <= done) {
            void (^b)(void) = sDeferred[i].block;
            sDeferred[i] = sDeferred.back();
            sDeferred.pop_back();
            b();
        } else {
            i++;
        }
    }
}

void commit(Wait wait) {
    VSM_POOL {
        if (sOpen) {
            uint64_t serial = sSerial++;
            [sOpen addCompletedHandler:^(id<MTLCommandBuffer> cb) {
                // Metal's thread: atomics only.
                uint64_t prev = sCompleted.load(std::memory_order_relaxed);
                while (prev < serial && !sCompleted.compare_exchange_weak(prev, serial)) {}
                double t = cb.GPUEndTime - cb.GPUStartTime;
                if (t > 0) sGpuNanos.fetch_add((uint64_t)(t * 1e9), std::memory_order_relaxed);
                if (cb.status == MTLCommandBufferStatusError)
                    logf(LOG_ERROR, "command buffer %llu failed: %s", (unsigned long long)serial, cb.error.localizedDescription.UTF8String);
            }];
            [sOpen commit];
            sLastCommitted = sOpen;
            sOpen = nil;
        }
        if (wait == Wait::UntilCompleted && sLastCommitted) {
            [sLastCommitted waitUntilCompleted];
            stats.syncReadbacks++;
        } else if (wait == Wait::UntilScheduled && sLastCommitted) {
            [sLastCommitted waitUntilScheduled];
        }
    }
    stats.gpuSeconds = (double)sGpuNanos.load(std::memory_order_relaxed) * 1e-9;
    runDeferred();
}

void waitForCommitted() {
    VSM_POOL {
        if (sLastCommitted) [sLastCommitted waitUntilCompleted];
    }
    runDeferred();
}

void whenCompleted(uint64_t afterSerial, void (^block)(void)) { sDeferred.push_back({afterSerial, [block copy]}); }

// vsm_context_shutdown / context reset.
void reset() {
    commit(Wait::UntilCompleted);
    sLastCommitted = nil;
    sDeferred.clear();
}

} // namespace cmd

bool createDevice() {
    if (dev.device) return true;
    VSM_POOL {
        dev.device = MTLCreateSystemDefaultDevice();
        if (!dev.device) {
            VSM_ERR("no Metal device");
            return false;
        }
        dev.queue = [dev.device newCommandQueue];
        dev.queue.label = @"vsmetal";
        dev.maxBufferLength = dev.device.maxBufferLength;
        if (@available(macOS 26.0, *)) dev.supportsLodBias = true;
        VSM_INFO("device: %s", dev.device.name.UTF8String);
    }
    return dev.queue != nil;
}

} // namespace vsm
