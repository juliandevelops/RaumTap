import Testing
import Foundation
import CoreMedia
@testable import RaumTap

/// Tests for timeline logic per spec section 12 (unit tests).
/// Covers: continuous PTS, pause, flush, reset, discarding old frames.
struct TimelineTests {

    // MARK: - Continuous PTS

    @Test func continuousPTSAcrossBuffers() {
        let factory = SampleBufferFactory(sampleRate: 48000)
        #expect(factory != nil)
        guard let factory else { return }

        // First buffer: 480 frames (10 ms at 48 kHz).
        let pcm1 = [Float](repeating: 0.5, count: 480 * 2)
        let sb1 = pcm1.withUnsafeBufferPointer { ptr in
            factory.makeSampleBuffer(pcmData: ptr.baseAddress!, frameCount: 480)
        }
        #expect(sb1 != nil)

        // Second buffer: 480 frames.
        let pcm2 = [Float](repeating: 0.5, count: 480 * 2)
        let sb2 = pcm2.withUnsafeBufferPointer { ptr in
            factory.makeSampleBuffer(pcmData: ptr.baseAddress!, frameCount: 480)
        }
        #expect(sb2 != nil)

        // PTS of the second buffer must directly follow the first.
        if let sb1, let sb2 {
            let pts1 = CMSampleBufferGetPresentationTimeStamp(sb1)
            let pts2 = CMSampleBufferGetPresentationTimeStamp(sb2)
            let duration1 = CMSampleBufferGetDuration(sb1)

            let expectedPTS2 = CMTimeAdd(pts1, duration1)
            #expect(CMTimeCompare(pts2, expectedPTS2) == 0)
        }
    }

    @Test func ptsStartsAtZero() {
        let factory = SampleBufferFactory(sampleRate: 48000)
        guard let factory else {
            Issue.record("Factory could not be created")
            return
        }

        #expect(factory.currentPTSFrameIndex == 0)

        let pcm = [Float](repeating: 0, count: 192)
        _ = pcm.withUnsafeBufferPointer { ptr in
            factory.makeSampleBuffer(pcmData: ptr.baseAddress!, frameCount: 96)
        }

        #expect(factory.currentPTSFrameIndex == 96)
    }

    @Test func ptsAccumulatesCorrectly() {
        let factory = SampleBufferFactory(sampleRate: 48000)
        guard let factory else {
            Issue.record("Factory could not be created")
            return
        }

        let blockSizes = [192, 192, 96, 480, 128]
        var expectedFrameIndex: Int64 = 0

        for blockSize in blockSizes {
            let pcm = [Float](repeating: 0, count: blockSize * 2)
            _ = pcm.withUnsafeBufferPointer { ptr in
                factory.makeSampleBuffer(pcmData: ptr.baseAddress!, frameCount: blockSize)
            }
            expectedFrameIndex += Int64(blockSize)
            #expect(factory.currentPTSFrameIndex == expectedFrameIndex)
        }
    }

    // MARK: - Timeline Reset (step 7)

    @Test func resetTimelineClearsPTS() {
        let factory = SampleBufferFactory(sampleRate: 48000)
        guard let factory else {
            Issue.record("Factory could not be created")
            return
        }

        let pcm = [Float](repeating: 0, count: 480 * 2)
        _ = pcm.withUnsafeBufferPointer { ptr in
            factory.makeSampleBuffer(pcmData: ptr.baseAddress!, frameCount: 480)
        }
        #expect(factory.currentPTSFrameIndex == 480)

        factory.resetTimeline()
        #expect(factory.currentPTSFrameIndex == 0)
    }

    @Test func resetTimelineWithPlayhead() {
        let factory = SampleBufferFactory(sampleRate: 48000)
        guard let factory else {
            Issue.record("Factory could not be created")
            return
        }

        // Playhead at 1 second (48000 frames at 48 kHz).
        let playhead = CMTime(value: 48000, timescale: 48000)
        factory.resetTimeline(playheadTime: playhead)

        #expect(factory.currentPTSFrameIndex == 48000)
    }

    @Test func resetTimelineWithInvalidPlayheadResetsToZero() {
        let factory = SampleBufferFactory(sampleRate: 48000)
        guard let factory else {
            Issue.record("Factory could not be created")
            return
        }

        let pcm = [Float](repeating: 0, count: 480 * 2)
        _ = pcm.withUnsafeBufferPointer { ptr in
            factory.makeSampleBuffer(pcmData: ptr.baseAddress!, frameCount: 480)
        }

        factory.resetTimeline(playheadTime: .invalid)
        #expect(factory.currentPTSFrameIndex == 0)
    }

    // MARK: - Format Validation

    @Test func factoryRejectsInvalidSampleRate() {
        #expect(SampleBufferFactory(sampleRate: 0) == nil)
        #expect(SampleBufferFactory(sampleRate: -1) == nil)
        #expect(SampleBufferFactory(sampleRate: 7999) == nil)
        #expect(SampleBufferFactory(sampleRate: 192001) == nil)
    }

    @Test func factoryAcceptsValidSampleRates() {
        #expect(SampleBufferFactory(sampleRate: 44100) != nil)
        #expect(SampleBufferFactory(sampleRate: 48000) != nil)
        #expect(SampleBufferFactory(sampleRate: 96000) != nil)
    }

    @Test func emptyBufferReturnsNil() {
        let factory = SampleBufferFactory(sampleRate: 48000)
        guard let factory else {
            Issue.record("Factory could not be created")
            return
        }

        let pcm = [Float](repeating: 0, count: 2)
        let result = pcm.withUnsafeBufferPointer { ptr in
            factory.makeSampleBuffer(pcmData: ptr.baseAddress!, frameCount: 0)
        }
        #expect(result == nil)
    }

    // MARK: - Format Description

    @Test func formatDescriptionIsStereoFloat32() {
        let factory = SampleBufferFactory(sampleRate: 48000)
        guard let factory else {
            Issue.record("Factory could not be created")
            return
        }

        guard let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(
            factory.formatDescription
        ) else {
            Issue.record("ASBD could not be read")
            return
        }

        #expect(asbd.pointee.mFormatID == kAudioFormatLinearPCM)
        #expect(asbd.pointee.mChannelsPerFrame == 2)
        #expect(asbd.pointee.mBitsPerChannel == 32)
        #expect((asbd.pointee.mFormatFlags & kAudioFormatFlagIsFloat) != 0)
        #expect((asbd.pointee.mFormatFlags & kAudioFormatFlagIsPacked) != 0)
        #expect(asbd.pointee.mSampleRate == 48000)
    }

    // MARK: - Sample-Level Timing & Size (regression tests for review findings 2+3)

    /// Verifies that each audio frame within a CMSampleBuffer has the correct
    /// per-sample duration (1 frame) and size (8 bytes for stereo Float32).
    ///
    /// Before the fix, duration was set to the total buffer duration and
    /// sampleSize to the total byte count, which — combined with
    /// numSampleTimingEntries=1 / numSampleSizeEntries=1 — caused Core Media
    /// to interpret each sample as having the full buffer's duration and size.
    @Test func perSampleDurationIsOneFrame() {
        let factory = SampleBufferFactory(sampleRate: 48000)
        guard let factory else {
            Issue.record("Factory could not be created")
            return
        }

        let frameCount = 480 // 10 ms at 48 kHz
        let pcm = [Float](repeating: 0.5, count: frameCount * 2)
        guard let sb = pcm.withUnsafeBufferPointer({ ptr in
            factory.makeSampleBuffer(pcmData: ptr.baseAddress!, frameCount: frameCount)
        }) else {
            Issue.record("Sample buffer could not be created")
            return
        }

        // Total buffer duration must be frameCount frames (not frameCount²).
        let totalDuration = CMSampleBufferGetDuration(sb)
        let expectedDuration = CMTime(value: CMTimeValue(frameCount), timescale: 48000)
        #expect(CMTimeCompare(totalDuration, expectedDuration) == 0)

        // Number of samples must equal frameCount.
        #expect(CMSampleBufferGetNumSamples(sb) == frameCount)

        // Total data length must be frameCount * 8 bytes (not frameCount * byteCount).
        if let dataBuffer = CMSampleBufferGetDataBuffer(sb) {
            #expect(CMBlockBufferGetDataLength(dataBuffer) == frameCount * 8)
        } else {
            Issue.record("Data buffer is nil")
        }
    }

    /// Verifies that the PCM data survives after the caller's buffer is freed.
    ///
    /// Before the fix, CMBlockBuffer referenced caller-owned memory with
    /// kCFAllocatorNull. When the caller freed its buffer, the sample buffer
    /// pointed to freed memory (use-after-free, review finding 1).
    @Test func sampleBufferOwnsItsData() {
        let factory = SampleBufferFactory(sampleRate: 48000)
        guard let factory else {
            Issue.record("Factory could not be created")
            return
        }

        let frameCount = 192
        var sampleBuffer: CMSampleBuffer?

        // Create the sample buffer inside a scope where the PCM data
        // is allocated and then freed.
        do {
            let pcm = UnsafeMutablePointer<Float>.allocate(capacity: frameCount * 2)
            for i in 0..<(frameCount * 2) {
                pcm[i] = Float(i) / Float(frameCount * 2)
            }
            sampleBuffer = factory.makeSampleBuffer(
                pcmData: UnsafePointer(pcm),
                frameCount: frameCount
            )
            pcm.deallocate() // Free caller's buffer immediately
        }

        guard let sb = sampleBuffer else {
            Issue.record("Sample buffer could not be created")
            return
        }

        // The data buffer must still be valid and readable after the
        // caller's memory was freed. Verify the data length is intact.
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sb) else {
            Issue.record("Data buffer is nil")
            return
        }
        #expect(CMBlockBufferGetDataLength(dataBuffer) == frameCount * 8)

        // Read back the data and verify it matches what we wrote.
        var readBack = [Float](repeating: 0, count: frameCount * 2)
        let status = CMBlockBufferCopyDataBytes(
            dataBuffer,
            atOffset: 0,
            dataLength: frameCount * 8,
            destination: &readBack
        )
        #expect(status == kCMBlockBufferNoErr)
        #expect(readBack[0] == 0.0)
        #expect(abs(readBack[1] - 1.0 / Float(frameCount * 2)) < 0.0001)
    }
}
