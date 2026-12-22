// The Metal device, the command stream, and the threading and ownership rules. Implemented in core/src/device.mm.
//
// THREADS
//   * Every GL entry point and every vsm_* function arrives on ONE thread: the game's main thread (GLFW's thread).
//     The game enforces this itself ("we only have one OpenGL context"). Core state has no locks. With the "thread"
//     diagnostic on, a call from another thread is counted and logged; it is still executed.
//   * Backend-owned worker threads are allowed only behind a module's own interface (shader translation and pipeline
//     compilation in M4/M5). They never touch vsm::g, never encode into the frame command buffer, and hand results
//     back to the main thread (poll at a draw or at swap).
//   * Metal completion handlers run on Metal's threads: they may only touch atomics (see completedSerial) and
//     their own captured objects.
//
// AUTORELEASE POOLS
//   The calling thread is a .NET thread with no pool of its own, and GL calls can also arrive inside GLFW's
//   event-polling pool. So pools must be scoped: a function that calls an Objective-C method returning an object
//   (creating resources, descriptors, encoders, command buffers, presenting) wraps that work in VSM_POOL { ... }.
//   Never hold a pool open across two GL calls. Objects that must outlive the call are stored in strong (ARC) fields.
//   Hot paths that only call encoder setters and draw methods need no pool.
//
// COMMAND STREAM
//   One MTLCommandQueue. At any time at most one "frame command buffer" is open (cmd::current()). Encoders are
//   opened on it one after another, never two at once:
//     - M3 owns the render command encoder (m3::ensurePass / m3::endPass, see modules.h);
//     - anyone needing a blit encoder calls m3::endPass(...) first, then cmd::blitEncoder(), and ends it before
//       returning.
//   cmd::commit() ends the frame command buffer; the next cmd::current() starts a new one. It is called at swap, for
//   synchronous readbacks (commit + wait), and when a module must make the GPU catch up.
//
// USE SERIALS (how CPU writes stay ordered with GPU reads without stalling)
//   Every frame command buffer has a serial (1, 2, 3 ...). Whoever encodes a command that reads or writes a
//   Buffer or Texture stores cmd::serial() in its lastUseSerial. cmd::completedSerial() is the highest serial whose
//   command buffer has finished on the GPU. So for a resource R:
//       R.lastUseSerial <= cmd::completedSerial()  -> the GPU is done with R; the CPU may write its storage in place
//       otherwise                                   -> pending GPU work still reads the old contents:
//           buffers:  rename (give R a fresh MTLBuffer, M1) - never wait;
//           textures: write through the command stream in order (staging buffer + blit), or commit first if the
//                     pending use is in the open command buffer and the caller needs it flushed anyway.
//   The GPU never writes M1's buffer storage (modules.h, m1::scratch): CPU reads of buffers never wait. Textures are
//   written by the GPU (render targets, mip generation): CPU reads of those wait for lastUseSerial (M7, M2).
//   cmd::waitForCommitted() does not count stats.syncReadbacks; callers that wait for a readback count it.
#pragma once
#import <Metal/Metal.h>
#include <stdint.h>
#include "vsmetal.h"

#define VSM_POOL @autoreleasepool

#import <objc/message.h>
namespace vsm {
// CPU address of a shared MTLBuffer. Use this, never buffer.contents: -contents is marked as returning an inner
// pointer, so ARC retains and AUTORELEASES the buffer at every `.contents`, and the game's GL thread has no pool that
// ever drains. Each read kept the buffer alive until the process exited (a deleted world's buffers never went back:
// memory item, 2026-12-21) and added a pool entry (RSS). A direct message send has no such attribute: no
// retain, no autorelease, the same single objc_msgSend.
inline void *cpuOf(id<MTLBuffer> b) { return ((void *(*)(id, SEL))objc_msgSend)(b, @selector(contents)); }
} // namespace vsm

namespace vsm {

struct Device {
    id<MTLDevice> device = nil;
    id<MTLCommandQueue> queue = nil;
    bool supportsLodBias = false;        // MTLSamplerDescriptor.lodBias (macOS 26+)
    bool supportsBorderColor = true;     // MTLSamplerAddressModeClampToBorderColor (always on macOS)
    uint64_t maxBufferLength = 0;
};
extern Device dev;

extern VsmStats stats; // plain counters, main thread; gpuSeconds is accumulated through an atomic in device.mm

namespace cmd {

// The open frame command buffer, created on demand. Never nil after vsm_context_init succeeded.
id<MTLCommandBuffer> current();
// True if a frame command buffer is open (something has been encoded since the last commit).
bool isOpen();
// Serial of the open (or next) frame command buffer.
uint64_t serial();
// Highest serial known to have completed on the GPU. Safe from any thread.
uint64_t completedSerial();

// A blit encoder on the frame command buffer. The caller must have ended the render pass (m3::endPass) and must
// call endEncoding before returning to GL.
id<MTLBlitCommandEncoder> blitEncoder();

enum class Wait { No, UntilScheduled, UntilCompleted };
// Ends the frame command buffer and submits it. The caller must have ended every encoder (m3::endPass).
// With Wait::UntilCompleted the call returns after the GPU has finished everything submitted so far.
void commit(Wait wait = Wait::No);
// Blocks until everything already committed has completed (does not commit the open buffer).
void waitForCommitted();

// Runs `block` on the main thread at the next vsm_swap_buffers (or the next commit(UntilCompleted)), after the
// command buffer with serial `afterSerial` has completed. For deferred frees and query results.
void whenCompleted(uint64_t afterSerial, void (^block)(void));

} // namespace cmd
} // namespace vsm
