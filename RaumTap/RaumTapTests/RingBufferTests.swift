import Testing
import Foundation
@testable import RaumTap

/// Tests for the SPSC ring buffer per spec section 12 (unit tests).
/// Covers: empty, full, wrap-around, overflow, concurrent read/write access.
///
/// Uses the opaque pointer API (rt_ring_create / rt_ring_destroy) since
/// RTStereoRingBuffer is an opaque type — its struct definition with C11
/// atomics is private to RTStereoRingBuffer.c and not visible to Swift.
struct RingBufferTests {

    // MARK: - Initialization

    @Test func createWithValidCapacity() {
        let ring = rt_ring_create(1024)
        #expect(ring != nil)
        rt_ring_destroy(ring)
    }

    @Test func createWithZeroCapacityFails() {
        let ring = rt_ring_create(0)
        #expect(ring == nil)
    }

    @Test func createWithOneCapacityFails() {
        let ring = rt_ring_create(1)
        #expect(ring == nil)
    }

    // MARK: - Empty / Full

    @Test func emptyRingHasZeroAvailable() {
        let ring = rt_ring_create(256)!
        defer { rt_ring_destroy(ring) }

        #expect(rt_ring_available(ring) == 0)
    }

    @Test func readFromEmptyRingReturnsZero() {
        let ring = rt_ring_create(256)!
        defer { rt_ring_destroy(ring) }

        var output = [Float](repeating: 0, count: 512)
        let read = rt_ring_read(ring, &output, 256)
        #expect(read == 0)
    }

    @Test func fillRingCompletely() {
        let ring = rt_ring_create(256)!
        defer { rt_ring_destroy(ring) }

        let input = [Float](repeating: 1.0, count: 512) // 256 stereo frames
        let written = rt_ring_write(ring, input, 256)

        #expect(written == 256)
        #expect(rt_ring_available(ring) == 256)
    }

    // MARK: - Wrap-around

    @Test func wrapAroundPreservesData() {
        let ring = rt_ring_create(8)!
        defer { rt_ring_destroy(ring) }

        // Write 6 frames.
        let input1 = (0..<12).map { Float($0) } // 6 frames
        var written = rt_ring_write(ring, input1, 6)
        #expect(written == 6)

        // Read 4 frames.
        var output = [Float](repeating: 0, count: 16)
        var read = rt_ring_read(ring, &output, 4)
        #expect(read == 4)
        #expect(output[0] == 0.0)  // Frame 0, channel L
        #expect(output[1] == 1.0)  // Frame 0, channel R
        #expect(output[6] == 6.0)  // Frame 3, channel L
        #expect(output[7] == 7.0)  // Frame 3, channel R

        // Write 6 more frames (wrap-around).
        let input2 = (100..<112).map { Float($0) } // 6 frames
        written = rt_ring_write(ring, input2, 6)
        #expect(written == 6)

        // Read remaining 8 frames.
        read = rt_ring_read(ring, &output, 8)
        #expect(read == 8)

        // Frames 4-5 from input1, then 0-5 from input2.
        #expect(output[0] == 8.0)    // Frame 4 from input1, L
        #expect(output[1] == 9.0)    // Frame 4 from input1, R
        #expect(output[2] == 10.0)   // Frame 5 from input1, L
        #expect(output[3] == 11.0)   // Frame 5 from input1, R
        #expect(output[4] == 100.0)  // Frame 0 from input2, L
        #expect(output[5] == 101.0)  // Frame 0 from input2, R
    }

    // MARK: - Overflow

    @Test func overflowDropsExcessFrames() {
        let ring = rt_ring_create(4)!
        defer { rt_ring_destroy(ring) }

        // Try to write 8 frames into a 4-frame ring.
        let input = [Float](repeating: 1.0, count: 16)
        let written = rt_ring_write(ring, input, 8)

        #expect(written == 4) // Only 4 fit.
        #expect(rt_ring_available(ring) == 4)
    }

    @Test func writeToFullRingReturnsZero() {
        let ring = rt_ring_create(4)!
        defer { rt_ring_destroy(ring) }

        let input = [Float](repeating: 1.0, count: 8)
        _ = rt_ring_write(ring, input, 4)

        // Ring is full — further writes return 0.
        let written = rt_ring_write(ring, input, 4)
        #expect(written == 0)
    }

    // MARK: - Reset

    @Test func resetClearsRing() {
        let ring = rt_ring_create(256)!
        defer { rt_ring_destroy(ring) }

        let input = [Float](repeating: 1.0, count: 512)
        _ = rt_ring_write(ring, input, 256)
        #expect(rt_ring_available(ring) == 256)

        rt_ring_reset(ring)
        #expect(rt_ring_available(ring) == 0)
    }

    // MARK: - Concurrent Read/Write Access

    @Test func concurrentReadWrite() async {
        let ring = rt_ring_create(4096)!
        defer { rt_ring_destroy(ring) }

        let frameCount: UInt32 = 4096
        let input = (0..<(frameCount * 2)).map { Float($0 % 1000) }

        // Producer: write all frames in blocks.
        async let producer: Void = Task.detached {
            var offset: UInt32 = 0
            while offset < frameCount {
                let blockSize: UInt32 = 64
                let remaining = frameCount - offset
                let count = min(blockSize, remaining)

                let written = input.withUnsafeBufferPointer { ptr in
                    rt_ring_write(ring, ptr.baseAddress! + Int(offset * 2), count)
                }
                offset += written
                if written == 0 {
                    // Ring full — brief wait.
                    try? await Task.sleep(for: .milliseconds(1))
                }
            }
        }

        // Consumer: read all frames in blocks.
        async let consumer: [Float] = Task.detached {
            var result: [Float] = []
            result.reserveCapacity(Int(frameCount * 2))
            var totalRead: UInt32 = 0

            while totalRead < frameCount {
                var buffer = [Float](repeating: 0, count: 128)
                let read = rt_ring_read(ring, &buffer, 64)
                if read > 0 {
                    result.append(contentsOf: buffer.prefix(Int(read * 2)))
                    totalRead += read
                } else {
                    try? await Task.sleep(for: .milliseconds(1))
                }
            }
            return result
        }

        let (_, consumed) = await (producer, consumer)
        #expect(consumed.count == Int(frameCount * 2))
    }

    // MARK: - Null Safety

    @Test func nullRingIsSafe() {
        #expect(rt_ring_available(nil) == 0)

        var output: [Float] = [0]
        #expect(rt_ring_read(nil, &output, 1) == 0)

        let input: [Float] = [0]
        #expect(rt_ring_write(nil, input, 1) == 0)

        // These calls must not crash.
        rt_ring_reset(nil)
        rt_ring_destroy(nil)
    }
}
