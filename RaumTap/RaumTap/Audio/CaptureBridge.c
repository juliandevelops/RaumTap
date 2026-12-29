#include "CaptureBridge.h"

#include "RTStereoRingBuffer.h"

#include <stdatomic.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

/*
 * CaptureBridge — real-time-safe capture-side bridge.
 *
 * Architecture (spec section 8):
 *   Process Tap -> private Aggregate Device -> IOProc (here) -> SPSC Ring Buffer
 *
 * The callback validates the format, converts to Float32 if needed,
 * and writes to the ring buffer. No allocation, no locks,
 * no Swift/ObjC runtime calls in the callback (NFR-01).
 *
 * The ring buffer is held as an opaque pointer (RTStereoRingBuffer*).
 * Its struct definition (with C11 atomics) is private to
 * RTStereoRingBuffer.c — this is what keeps the bridging header
 * importable by Swift.
 */

typedef enum {
    RTEncodingFloat32,
    RTEncodingInt16,
    RTEncodingInt32
} RTEncoding;

typedef struct {
    uint32_t channels;
    uint32_t bytes_per_sample;
    uint32_t bytes_per_frame;
    RTEncoding encoding;
    bool interleaved;
} RTFormat;

struct CaptureBridge {
    AudioObjectID device;
    AudioDeviceIOProcID io_proc;
    RTFormat format;
    double sample_rate;
    uint32_t maximum_frames;

    /* Pre-allocated conversion buffer (max frames per callback). */
    float *conversion_buffer;

    /* Opaque SPSC ring buffer — created by rt_ring_create. */
    RTStereoRingBuffer *ring;

    atomic_uint is_running;
    atomic_uint has_signal;
    atomic_uint peak_bits; /* float bits of the latest callback peak */
    atomic_uint_fast64_t callback_count;
    atomic_uint_fast64_t captured_frames;
    atomic_uint_fast64_t dropped_frames;
    atomic_uint_fast64_t format_error_count;
};

// MARK: - Static Helpers

static void rt_add(atomic_uint_fast64_t *counter, uint64_t value) {
    atomic_fetch_add_explicit(counter, value, memory_order_relaxed);
}

static uint64_t rt_load(const atomic_uint_fast64_t *counter) {
    return atomic_load_explicit(counter, memory_order_relaxed);
}

/*
 * Validates the ASBD and fills the RTFormat struct.
 * Accepts Float32, Int16, and Int32 (converted to Float32),
 * interleaved and non-interleaved, at least 2 channels (FR-04).
 */
static OSStatus rt_format_from_asbd(
    AudioStreamBasicDescription asbd,
    RTFormat *format
) {
    if (asbd.mFormatID != kAudioFormatLinearPCM ||
        asbd.mChannelsPerFrame < 2 ||
        asbd.mSampleRate < 1.0 ||
        (asbd.mFormatFlags & kAudioFormatFlagIsBigEndian) != 0) {
        return kAudioHardwareBadDeviceError;
    }

    const uint32_t bits = asbd.mBitsPerChannel;
    if ((asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0) {
        if (bits != 32) { return kAudioHardwareBadDeviceError; }
        format->encoding = RTEncodingFloat32;
    } else if ((asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0) {
        if (bits == 16) {
            format->encoding = RTEncodingInt16;
        } else if (bits == 32) {
            format->encoding = RTEncodingInt32;
        } else {
            return kAudioHardwareBadDeviceError;
        }
    } else {
        return kAudioHardwareBadDeviceError;
    }

    format->channels = asbd.mChannelsPerFrame;
    format->bytes_per_sample = bits / 8;
    format->interleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0;
    format->bytes_per_frame = asbd.mBytesPerFrame;
    if (format->bytes_per_frame == 0) {
        format->bytes_per_frame = format->bytes_per_sample *
            (format->interleaved ? format->channels : 1);
    }
    return noErr;
}

static uint32_t rt_buffer_bytes_per_frame(
    const AudioBuffer *buffer,
    const RTFormat *format
) {
    const uint32_t channels = buffer->mNumberChannels > 0
        ? buffer->mNumberChannels
        : format->channels;
    return channels * format->bytes_per_sample;
}

/* Determines the frame count of an AudioBufferList. */
static uint32_t rt_buffer_list_frames(
    const AudioBufferList *list,
    const RTFormat *format
) {
    if (list == NULL || list->mNumberBuffers == 0) {
        return 0;
    }

    if (format->interleaved) {
        const AudioBuffer *buffer = &list->mBuffers[0];
        const uint32_t bpf = rt_buffer_bytes_per_frame(buffer, format);
        if (buffer->mData == NULL || bpf == 0 || buffer->mNumberChannels < 2) {
            return 0;
        }
        return buffer->mDataByteSize / bpf;
    }

    const uint32_t required = format->channels < list->mNumberBuffers
        ? format->channels
        : list->mNumberBuffers;
    if (required < 2) {
        return 0;
    }

    uint32_t frames = UINT32_MAX;
    for (uint32_t i = 0; i < required; ++i) {
        const AudioBuffer *buffer = &list->mBuffers[i];
        const uint32_t bpf = rt_buffer_bytes_per_frame(buffer, format);
        if (buffer->mData == NULL || bpf == 0) {
            return 0;
        }
        const uint32_t buf_frames = buffer->mDataByteSize / bpf;
        if (buf_frames < frames) {
            frames = buf_frames;
        }
    }
    return frames == UINT32_MAX ? 0 : frames;
}

/* Reads a single sample and converts to Float32. */
static float rt_read_sample(
    const AudioBufferList *list,
    const RTFormat *format,
    uint32_t channel,
    uint32_t frame
) {
    const uint32_t buffer_index = format->interleaved ? 0 : channel;
    const AudioBuffer *buffer = &list->mBuffers[buffer_index];
    const uint32_t channel_in_buffer = format->interleaved ? channel : 0;
    const size_t offset = (size_t)frame * rt_buffer_bytes_per_frame(buffer, format) +
        channel_in_buffer * format->bytes_per_sample;
    const uint8_t *bytes = (const uint8_t *)buffer->mData + offset;

    switch (format->encoding) {
        case RTEncodingFloat32: {
            float value;
            memcpy(&value, bytes, sizeof(value));
            return value;
        }
        case RTEncodingInt16: {
            int16_t value;
            memcpy(&value, bytes, sizeof(value));
            return (float)value / 32768.0f;
        }
        case RTEncodingInt32: {
            int32_t value;
            memcpy(&value, bytes, sizeof(value));
            return (float)((double)value / 2147483648.0);
        }
    }
}

// MARK: - IOProc Callback (real-time safe, NFR-01)

static OSStatus rt_capture_io_proc(
    AudioObjectID device,
    const AudioTimeStamp *now,
    const AudioBufferList *input_data,
    const AudioTimeStamp *input_time,
    AudioBufferList *output_data,
    const AudioTimeStamp *output_time,
    void *client_data
) {
    (void)device;
    (void)now;
    (void)input_time;
    (void)output_data;
    (void)output_time;

    CaptureBridge *bridge = (CaptureBridge *)client_data;
    rt_add(&bridge->callback_count, 1);

    if (input_data == NULL) {
        return noErr;
    }

    uint32_t frames = rt_buffer_list_frames(input_data, &bridge->format);
    if (frames == 0) {
        return noErr;
    }

    if (frames > bridge->maximum_frames) {
        rt_add(&bridge->format_error_count, 1);
        frames = bridge->maximum_frames;
    }

    /* Convert to interleaved stereo Float32 in the pre-allocated buffer. */
    float *dest = bridge->conversion_buffer;
    uint32_t signal = 0;
    float peak = 0.0f;
    for (uint32_t frame = 0; frame < frames; ++frame) {
        const float left = rt_read_sample(input_data, &bridge->format, 0, frame);
        const float right = rt_read_sample(input_data, &bridge->format, 1, frame);
        dest[frame * 2] = left;
        dest[frame * 2 + 1] = right;
        const float magnitude = fmaxf(fabsf(left), fabsf(right));
        if (magnitude > 1e-6f) {
            signal = 1;
        }
        if (magnitude > peak) {
            peak = magnitude;
        }
    }
    if (signal) {
        atomic_store_explicit(&bridge->has_signal, 1, memory_order_relaxed);
    }
    uint32_t peakBits;
    memcpy(&peakBits, &peak, sizeof(peakBits));
    atomic_store_explicit(&bridge->peak_bits, peakBits, memory_order_relaxed);

    /* Write to the SPSC ring buffer. */
    const uint32_t written = rt_ring_write(bridge->ring, dest, frames);
    rt_add(&bridge->captured_frames, written);
    if (written < frames) {
        rt_add(&bridge->dropped_frames, frames - written);
    }

    return noErr;
}

// MARK: - Public API

OSStatus capture_bridge_create(
    AudioObjectID aggregate_device,
    AudioStreamBasicDescription format,
    uint32_t maximum_frames_per_callback,
    size_t ring_capacity_frames,
    CaptureBridge **out_bridge
) {
    if (out_bridge == NULL ||
        aggregate_device == kAudioObjectUnknown ||
        maximum_frames_per_callback == 0 ||
        maximum_frames_per_callback > 16384) {
        return kAudioHardwareBadDeviceError;
    }
    *out_bridge = NULL;

    CaptureBridge *bridge = (CaptureBridge *)calloc(1, sizeof(CaptureBridge));
    if (bridge == NULL) {
        return kAudioHardwareUnspecifiedError;
    }

    OSStatus status = rt_format_from_asbd(format, &bridge->format);
    if (status != noErr) {
        free(bridge);
        return status;
    }

    bridge->device = aggregate_device;
    bridge->sample_rate = format.mSampleRate;
    bridge->maximum_frames = maximum_frames_per_callback;

    /* Pre-allocated conversion buffer. */
    const size_t sample_values = (size_t)maximum_frames_per_callback * 2;
    bridge->conversion_buffer = (float *)calloc(sample_values, sizeof(float));
    if (bridge->conversion_buffer == NULL) {
        free(bridge);
        return kAudioHardwareUnspecifiedError;
    }

    /* Create the opaque ring buffer. */
    bridge->ring = rt_ring_create(ring_capacity_frames);
    if (bridge->ring == NULL) {
        free(bridge->conversion_buffer);
        free(bridge);
        return kAudioHardwareUnspecifiedError;
    }

    /* Initialize atomics. */
    atomic_init(&bridge->is_running, 0);
    atomic_init(&bridge->has_signal, 0);
    atomic_init(&bridge->peak_bits, 0);
    atomic_init(&bridge->callback_count, 0);
    atomic_init(&bridge->captured_frames, 0);
    atomic_init(&bridge->dropped_frames, 0);
    atomic_init(&bridge->format_error_count, 0);

    /* Register IOProc on the aggregate device. */
    status = AudioDeviceCreateIOProcID(
        aggregate_device,
        rt_capture_io_proc,
        bridge,
        &bridge->io_proc
    );
    if (status != noErr) {
        capture_bridge_destroy(bridge);
        return status;
    }

    *out_bridge = bridge;
    return noErr;
}

void capture_bridge_destroy(CaptureBridge *bridge) {
    if (bridge == NULL) {
        return;
    }

    if (bridge->io_proc != NULL) {
        if (atomic_load_explicit(&bridge->is_running, memory_order_acquire) != 0) {
            AudioDeviceStop(bridge->device, bridge->io_proc);
        }
        AudioDeviceDestroyIOProcID(bridge->device, bridge->io_proc);
        bridge->io_proc = NULL;
    }

    free(bridge->conversion_buffer);
    rt_ring_destroy(bridge->ring);
    bridge->ring = NULL;
    free(bridge);
}

OSStatus capture_bridge_start(CaptureBridge *bridge) {
    if (bridge == NULL || bridge->io_proc == NULL) {
        return kAudioHardwareBadDeviceError;
    }

    rt_ring_reset(bridge->ring);
    atomic_store_explicit(&bridge->has_signal, 0, memory_order_relaxed);
    atomic_store_explicit(&bridge->peak_bits, 0, memory_order_relaxed);
    const OSStatus status = AudioDeviceStart(bridge->device, bridge->io_proc);
    atomic_store_explicit(
        &bridge->is_running,
        status == noErr ? 1 : 0,
        memory_order_release
    );
    return status;
}

OSStatus capture_bridge_stop(CaptureBridge *bridge) {
    if (bridge == NULL || bridge->io_proc == NULL) {
        return kAudioHardwareBadDeviceError;
    }
    if (atomic_load_explicit(&bridge->is_running, memory_order_acquire) == 0) {
        return noErr;
    }

    const OSStatus status = AudioDeviceStop(bridge->device, bridge->io_proc);
    if (status == noErr) {
        atomic_store_explicit(&bridge->is_running, 0, memory_order_release);
    }
    return status;
}

CaptureBridgeSnapshot capture_bridge_snapshot(CaptureBridge *bridge) {
    CaptureBridgeSnapshot snapshot;
    memset(&snapshot, 0, sizeof(snapshot));
    if (bridge == NULL) {
        return snapshot;
    }

    snapshot.callback_count = rt_load(&bridge->callback_count);
    snapshot.captured_frames = rt_load(&bridge->captured_frames);
    snapshot.dropped_frames = rt_load(&bridge->dropped_frames);
    snapshot.format_error_count = rt_load(&bridge->format_error_count);
    snapshot.ring_frames_available = rt_ring_available(bridge->ring);
    snapshot.is_running = atomic_load_explicit(&bridge->is_running, memory_order_acquire);
    snapshot.tap_has_signal = atomic_load_explicit(&bridge->has_signal, memory_order_acquire);
    const uint32_t peakBits = atomic_load_explicit(&bridge->peak_bits, memory_order_relaxed);
    memcpy(&snapshot.tap_peak, &peakBits, sizeof(float));
    return snapshot;
}

uint32_t capture_bridge_read(
    CaptureBridge *bridge,
    float *interleaved_stereo,
    uint32_t capacity_frames
) {
    if (bridge == NULL) {
        return 0;
    }
    return rt_ring_read(bridge->ring, interleaved_stereo, capacity_frames);
}

void capture_bridge_reset(CaptureBridge *bridge) {
    if (bridge == NULL) {
        return;
    }
    rt_ring_reset(bridge->ring);
}

void capture_bridge_reset_counters(CaptureBridge *bridge) {
    if (bridge == NULL) {
        return;
    }
    atomic_store_explicit(&bridge->callback_count, 0, memory_order_relaxed);
    atomic_store_explicit(&bridge->captured_frames, 0, memory_order_relaxed);
    atomic_store_explicit(&bridge->dropped_frames, 0, memory_order_relaxed);
    atomic_store_explicit(&bridge->format_error_count, 0, memory_order_relaxed);
}
