#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Single-Producer-Single-Consumer ring buffer for packed stereo Float32 PCM.
 *
 * OPAQUE TYPE: The struct definition (which uses C11 atomics from
 * <stdatomic.h>) lives exclusively in RTStereoRingBuffer.c. Swift cannot
 * import C11 atomic types — exposing them in this header would break the
 * entire bridging header import. Only the opaque pointer and function
 * declarations are visible to Swift.
 *
 * The producer (Core Audio IOProc) calls only rt_ring_write,
 * the consumer (playback pump) calls only rt_ring_read.
 * Cursors use Acquire/Release semantics (NFR-01).
 */
typedef struct RTStereoRingBuffer RTStereoRingBuffer;

/*
 * Creates a ring buffer with the given capacity in frames.
 * Returns NULL on allocation failure. Must be freed with rt_ring_destroy.
 */
RTStereoRingBuffer *rt_ring_create(size_t capacity_frames);

/* Destroys a ring buffer created by rt_ring_create. NULL-safe. */
void rt_ring_destroy(RTStereoRingBuffer *ring);

/* Resets read/write cursors to zero. Only call when no callback is active. */
void rt_ring_reset(RTStereoRingBuffer *ring);

/* Producer: writes up to `frames` stereo frames. Returns frames written. */
uint32_t rt_ring_write(RTStereoRingBuffer *ring, const float *interleaved_stereo, uint32_t frames);

/* Consumer: reads up to `capacity_frames` stereo frames. Returns frames read. */
uint32_t rt_ring_read(RTStereoRingBuffer *ring, float *interleaved_stereo, uint32_t capacity_frames);

/* Returns the number of frames currently available for reading. */
uint64_t rt_ring_available(const RTStereoRingBuffer *ring);

#ifdef __cplusplus
}
#endif
