#include "RTStereoRingBuffer.h"

#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

/*
 * Struct definition — visible ONLY in this .c file.
 * Uses C11 atomics which Swift cannot import. Keeping this out of the
 * header is what makes the bridging header import work.
 */
struct RTStereoRingBuffer {
    float *samples;
    size_t capacity_frames;
    atomic_uint_fast64_t read_counter;
    atomic_uint_fast64_t write_counter;
};

RTStereoRingBuffer *rt_ring_create(size_t capacity_frames) {
    if (capacity_frames < 2 || capacity_frames > SIZE_MAX / (2 * sizeof(float))) {
        return NULL;
    }

    RTStereoRingBuffer *ring = (RTStereoRingBuffer *)calloc(1, sizeof(RTStereoRingBuffer));
    if (ring == NULL) {
        return NULL;
    }

    ring->samples = (float *)calloc(capacity_frames * 2, sizeof(float));
    if (ring->samples == NULL) {
        free(ring);
        return NULL;
    }

    ring->capacity_frames = capacity_frames;
    atomic_init(&ring->read_counter, 0);
    atomic_init(&ring->write_counter, 0);
    return ring;
}

void rt_ring_destroy(RTStereoRingBuffer *ring) {
    if (ring == NULL) {
        return;
    }
    free(ring->samples);
    ring->samples = NULL;
    ring->capacity_frames = 0;
    free(ring);
}

void rt_ring_reset(RTStereoRingBuffer *ring) {
    if (ring == NULL) {
        return;
    }
    atomic_store_explicit(&ring->read_counter, 0, memory_order_release);
    atomic_store_explicit(&ring->write_counter, 0, memory_order_release);
}

uint32_t rt_ring_write(RTStereoRingBuffer *ring, const float *interleaved_stereo, uint32_t frames) {
    if (ring == NULL || ring->samples == NULL || interleaved_stereo == NULL || frames == 0) {
        return 0;
    }

    const uint64_t write = atomic_load_explicit(&ring->write_counter, memory_order_relaxed);
    const uint64_t read = atomic_load_explicit(&ring->read_counter, memory_order_acquire);
    const uint64_t available = (uint64_t)ring->capacity_frames - (write - read);
    const uint32_t writable = (uint32_t)(available < frames ? available : frames);

    for (uint32_t frame = 0; frame < writable; ++frame) {
        const size_t index = (size_t)((write + frame) % ring->capacity_frames) * 2;
        ring->samples[index] = interleaved_stereo[frame * 2];
        ring->samples[index + 1] = interleaved_stereo[frame * 2 + 1];
    }

    atomic_store_explicit(&ring->write_counter, write + writable, memory_order_release);
    return writable;
}

uint32_t rt_ring_read(RTStereoRingBuffer *ring, float *interleaved_stereo, uint32_t capacity_frames) {
    if (ring == NULL || ring->samples == NULL || interleaved_stereo == NULL || capacity_frames == 0) {
        return 0;
    }

    const uint64_t read = atomic_load_explicit(&ring->read_counter, memory_order_relaxed);
    const uint64_t write = atomic_load_explicit(&ring->write_counter, memory_order_acquire);
    const uint64_t available = write - read;
    const uint32_t readable = (uint32_t)(available < capacity_frames ? available : capacity_frames);

    for (uint32_t frame = 0; frame < readable; ++frame) {
        const size_t index = (size_t)((read + frame) % ring->capacity_frames) * 2;
        interleaved_stereo[frame * 2] = ring->samples[index];
        interleaved_stereo[frame * 2 + 1] = ring->samples[index + 1];
    }

    atomic_store_explicit(&ring->read_counter, read + readable, memory_order_release);
    return readable;
}

uint64_t rt_ring_available(const RTStereoRingBuffer *ring) {
    if (ring == NULL) {
        return 0;
    }
    const uint64_t write = atomic_load_explicit(&ring->write_counter, memory_order_acquire);
    const uint64_t read = atomic_load_explicit(&ring->read_counter, memory_order_acquire);
    return write - read;
}
