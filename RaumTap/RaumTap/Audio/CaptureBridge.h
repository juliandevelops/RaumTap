#pragma once

#include <AudioToolbox/AudioToolbox.h>
#include <CoreAudio/CoreAudio.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * CaptureBridge — real-time-safe C bridge between the Core Audio IOProc
 * (on the private aggregate device) and the SPSC ring buffer.
 *
 * The IOProc callback does not allocate, lock, or call any
 * Swift/Objective-C runtime (NFR-01). It only copies
 * Float32 stereo frames into the pre-allocated ring buffer.
 *
 * NOTE: This header deliberately does NOT include RTStereoRingBuffer.h.
 * That header's struct definition uses C11 atomics which Swift cannot
 * import. CaptureBridge is an opaque type — the ring buffer is an
 * internal implementation detail visible only in CaptureBridge.c.
 */

typedef struct CaptureBridge CaptureBridge;

typedef struct {
    uint64_t callback_count;
    uint64_t captured_frames;
    uint64_t dropped_frames;
    uint64_t format_error_count;
    uint64_t ring_frames_available;
    uint32_t is_running;
    /* 1 once any non-silent sample has been captured since start. */
    uint32_t tap_has_signal;
    /* Peak absolute sample value of the most recent IOProc callback. */
    float tap_peak;
} CaptureBridgeSnapshot;

/*
 * Creates the bridge on the given aggregate device.
 * `format` must be packed stereo Float32 PCM in native byte order (FR-04).
 * `ring_capacity_frames` should be a power of two (step 4).
 */
OSStatus capture_bridge_create(
    AudioObjectID aggregate_device,
    AudioStreamBasicDescription format,
    uint32_t maximum_frames_per_callback,
    size_t ring_capacity_frames,
    CaptureBridge **out_bridge
);

/* Destroys the bridge. Stops and destroys the IOProc first. */
void capture_bridge_destroy(CaptureBridge *bridge);

/* Starts the IOProc on the aggregate device. */
OSStatus capture_bridge_start(CaptureBridge *bridge);

/* Stops the IOProc. Releases the source app's direct playback. */
OSStatus capture_bridge_stop(CaptureBridge *bridge);

/* Point-in-time snapshot of counters for diagnostics (FR-09). */
CaptureBridgeSnapshot capture_bridge_snapshot(CaptureBridge *bridge);

/*
 * Reads up to `capacity_frames` stereo frames from the ring buffer.
 * Called from the playback pump (not from the real-time callback).
 * Returns the number of frames actually read.
 */
uint32_t capture_bridge_read(
    CaptureBridge *bridge,
    float *interleaved_stereo,
    uint32_t capacity_frames
);

/* Resets the ring buffer. Only call when the IOProc is stopped. */
void capture_bridge_reset(CaptureBridge *bridge);

/*
 * Resets the diagnostic counters (callbacks, captured/dropped frames,
 * format errors) to zero. Safe while the IOProc is running: each counter
 * is an independent atomic, and ring buffer cursors as well as the
 * signal/peak state are deliberately left untouched (NFR-01).
 */
void capture_bridge_reset_counters(CaptureBridge *bridge);

#ifdef __cplusplus
}
#endif
