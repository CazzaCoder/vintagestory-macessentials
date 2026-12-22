// M6 private header: counters and profiling hooks for M6's own tests and measurement builds. Other modules must not
// include it.
#pragma once
#include <stddef.h>
#include <stdint.h>

// Measurement build: set to 1 (here, in a clone only) to time every draw entry point and the index-buffer lookups
// with mach_absolute_time. Costs about 40 ns per draw; never on in the shared tree.
#ifndef VSM_M6_PROFILE
#define VSM_M6_PROFILE 0
#endif

namespace vsm {
namespace m6 {
namespace detail {

struct Counters {
    uint64_t draws, subDraws, skippedNoProgram, skippedNoOp, skippedNoPipeline, skippedError, skippedEmpty;
    uint64_t pipelineSets, vertexBufferSets, vertexOffsetSets, textureSets, samplerSets, uniformBufferSets;
    uint64_t generatedIndexDraws, generatedIndices, misalignedIndexCopies, rotatedDraws;
    uint64_t feedbackBindAsIs, feedbackPassBreaks, passRetries;
    // Measurement build only (VSM_M6_PROFILE): mach ticks in the five entry points, in indexBufferForDraw, and in the
    // sub-draw loop of glMultiDrawElements.
    uint64_t ticksEntry, ticksIndexBuffer, ticksMultiLoop;
    uint64_t ticksPass, ticksPipeline, ticksDynamic, ticksTextures, ticksBuffers, ticksUniforms; // parts of prepare()
};
extern Counters gCounters;
void resetCounters();

// Local declarations of interfaces another module defines but core/vsm/modules.h does not declare yet
// (requests in). Remove when modules.h has them.
} // namespace detail
} // namespace m6
} // namespace vsm
