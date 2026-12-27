import Foundation
import CoreMedia
import CoreAudio
import AVFoundation

/// Creates CMSampleBuffers from PCM data with continuous presentation timestamps
/// per implementation step 5.
///
/// The timeline is based on a continuously increasing frame index.
/// On mode switches or reconfiguration, the timeline must be reset (step 7) —
/// old PTS values must never be reused without validation.
final class SampleBufferFactory: Sendable {

    let formatDescription: CMAudioFormatDescription
    let sampleRate: Double

    /// Continuously increasing frame index for PTS calculation.
    /// Access only on the serial pump queue.
    private var nextPTSFrameIndex: Int64 = 0

    /// Creates a factory for packed stereo Float32 PCM.
    ///
    /// - Parameter sampleRate: The sample rate of the tap format.
    init?(sampleRate: Double) {
        guard sampleRate >= 8000, sampleRate <= 192000 else { return nil }
        self.sampleRate = sampleRate

        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,   // 2 channels * 4 bytes
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )

        var desc: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &desc
        )
        guard status == noErr, let formatDescription = desc else { return nil }
        self.formatDescription = formatDescription
    }

    // MARK: - Sample Buffer Creation

    /// Bytes per audio frame (stereo Float32: 2 channels * 4 bytes).
    private var bytesPerFrame: Int {
        2 * MemoryLayout<Float>.size
    }

    /// Creates a CMSampleBuffer from interleaved stereo Float32 PCM data.
    ///
    /// The PCM data is copied into a newly allocated buffer owned by the
    /// CMBlockBuffer. The caller's buffer can be freed immediately after
    /// this function returns — no use-after-free.
    ///
    /// - Parameters:
    ///   - pcmData: Pointer to interleaved Float32 samples (L, R, L, R, ...).
    ///   - frameCount: Number of frames (stereo pairs).
    /// - Returns: A CMSampleBuffer with continuous PTS, or nil on error.
    func makeSampleBuffer(
        pcmData: UnsafePointer<Float>,
        frameCount: Int
    ) -> CMSampleBuffer? {
        guard frameCount > 0 else { return nil }

        let byteCount = frameCount * bytesPerFrame
        let timescale = CMTimeScale(Int64(sampleRate.rounded()))

        // 1. Copy PCM data into a malloc'd buffer. Core Media takes ownership
        //    and frees it via kCFAllocatorDefault when the block buffer is
        //    released. This avoids use-after-free from caller-owned memory.
        //    flags: 0 — kCMBlockBufferAssureMemoryBlockExistsFlag is not
        //    exported to Swift; the malloc'd memory is stable for the
        //    block buffer's lifetime, so no assurance flag is needed.
        guard let memoryBlock = malloc(byteCount) else { return nil }
        memcpy(memoryBlock, pcmData, byteCount)

        var blockBuffer: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: memoryBlock,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == kCMBlockBufferNoErr, let buffer = blockBuffer else {
            free(memoryBlock)
            return nil
        }

        // 2. Timing info: continuous PTS based on frame index.
        //    With numSampleTimingEntries=1, Core Media derives each sample's
        //    PTS as: entry.pts + sampleIndex * entry.duration.
        //    Duration MUST be one frame (1/sampleRate), not the total buffer
        //    duration — otherwise the timeline is inflated by frameCount.
        let pts = CMTime(
            value: CMTimeValue(nextPTSFrameIndex),
            timescale: timescale
        )
        let duration = CMTime(value: 1, timescale: timescale) // one frame
        var timing = CMSampleTimingInfo(
            duration: duration,
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )

        // 3. Sample size: bytes per frame (NOT total byte count).
        //    With numSampleSizeEntries=1, this size applies to EACH sample.
        //    frameCount samples * bytesPerFrame = byteCount = block buffer size.
        var sampleSize = bytesPerFrame

        // 4. Create the CMSampleBuffer.
        var sampleBuffer: CMSampleBuffer?
        status = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: buffer,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDescription,
            sampleCount: frameCount,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard status == noErr, let result = sampleBuffer else {
            return nil
        }

        // 5. Advance the frame index for the next buffer.
        nextPTSFrameIndex += Int64(frameCount)

        return result
    }

    // MARK: - Timeline Management (step 7)

    /// Resets the timeline based on the synchronizer playhead.
    ///
    /// Called on mode switches or renderer reconfiguration.
    /// Stale samples must be discarded to prevent ever-growing latency.
    ///
    /// - Parameter playheadTime: The current playback position of the synchronizer.
    func resetTimeline(playheadTime: CMTime) {
        guard playheadTime.isValid, !playheadTime.isIndefinite else {
            nextPTSFrameIndex = 0
            return
        }
        let seconds = CMTimeGetSeconds(playheadTime)
        nextPTSFrameIndex = Int64(seconds * sampleRate)
    }

    /// Fully resets the timeline (e.g. after a flush).
    func resetTimeline() {
        nextPTSFrameIndex = 0
    }

    /// The next PTS as a frame index (for diagnostics and tests).
    var currentPTSFrameIndex: Int64 {
        nextPTSFrameIndex
    }
}
