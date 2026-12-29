import Foundation
import CoreAudio

/// Manages the lifecycle of the process tap and private aggregate device
/// per implementation steps 3 and 6.
///
/// Start order:  Tap -> format validation -> aggregate device -> IOProc
/// Stop order:   IOProc stop -> release aggregate device -> destroy tap
/// On cleanup errors: set muteBehavior = .unmuted (ensure direct playback).
final class TapController: @unchecked Sendable {

    private let hardware: AudioHardwareClient

    /// The currently active tap (access only on the serial control queue).
    private(set) var currentTapID: AudioObjectID?
    /// The currently active aggregate device.
    private(set) var currentAggregateDeviceID: AudioObjectID?

    init(hardware: AudioHardwareClient? = nil) {
        self.hardware = hardware ?? .shared
    }

    // MARK: - Tap Creation (step 3, items 1-5)

    /// Creates a private process tap for the given process.
    ///
    /// - Parameters:
    ///   - processObjectID: The Core Audio object ID of the target process.
    ///   - deviceUID: The UID of the output device to tap.
    ///   - streamID: Optional stream ID for a device/stream-specific tap.
    /// - Returns: The tap object ID and the validated format.
    func createTap(
        for processObjectID: AudioObjectID,
        deviceUID: String,
        streamID: AudioObjectID?
    ) throws -> (tapID: AudioObjectID, format: AudioStreamBasicDescription) {

        // 1. Create CATapDescription.
        //    The `stream` parameter is required (non-optional UInt).
        //    When no specific stream is requested, pass kAudioObjectUnknown
        //    (0) as the Core Audio sentinel for "any/default stream".
        let description = CATapDescription(
            processes: [processObjectID],
            deviceUID: deviceUID,
            stream: UInt(streamID ?? kAudioObjectUnknown)
        )

        // 2. Private with controlled muting.
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped

        // 3. Create the process tap.
        var tapID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr, tapID != kAudioObjectUnknown else {
            throw mapTapCreationError(status)
        }

        // 4. Read tap properties.
        guard let format = hardware.tapFormat(tapID) else {
            AudioHardwareDestroyProcessTap(tapID)
            throw RelayError.tapPropertyFailed(kAudioHardwareUnspecifiedError)
        }

        // 5. Validate format: stereo Float32, native byte order (FR-04).
        try validateFormat(format)

        return (tapID, format)
    }

    /// Maps Core Audio OSStatus codes from `AudioHardwareCreateProcessTap`
    /// to user-friendly RelayError cases. Permission-related errors are
    /// surfaced as `.permissionDenied` with actionable instructions instead
    /// of a raw OSStatus code (review finding 8).
    ///
    /// Internal (not private) so it can be unit-tested.
    func mapTapCreationError(_ status: OSStatus) -> RelayError {
        if isPermissionError(status) {
            return .permissionDenied
        }
        return .tapCreationFailed(status)
    }

    /// Maps errors returned when recording starts on the aggregate device.
    func mapCaptureStartError(_ status: OSStatus) -> RelayError {
        if isPermissionError(status) {
            return .permissionDenied
        }
        return .ioProcFailed(status)
    }

    private func isPermissionError(_ status: OSStatus) -> Bool {
        // kAudioDevicePermissionsError = '!hog'
        // kAudioHardwareIllegalOperationError = 'nope' (also returned when TCC denies)
        // 'perm' = generic permission denied
        let permissionErrors: Set<OSStatus> = [
            OSStatus(kAudioDevicePermissionsError),
            OSStatus(kAudioHardwareIllegalOperationError),
            0x7065726D, // 'perm'
        ]
        return permissionErrors.contains(status)
    }

    /// Validates the tap format per FR-04.
    func validateFormat(_ format: AudioStreamBasicDescription) throws {
        guard format.mFormatID == kAudioFormatLinearPCM else {
            throw RelayError.unsupportedFormat("Not LinearPCM (format ID: \(format.mFormatID))")
        }
        guard format.mChannelsPerFrame == 2 else {
            throw RelayError.unsupportedFormat(
                "Expected stereo (2 channels), got: \(format.mChannelsPerFrame)"
            )
        }
        guard (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0,
              format.mBitsPerChannel == 32 else {
            throw RelayError.unsupportedFormat(
                "Expected Float32, got: \(format.mBitsPerChannel) bit, flags: \(format.mFormatFlags)"
            )
        }
        guard (format.mFormatFlags & kAudioFormatFlagIsBigEndian) == 0 else {
            throw RelayError.unsupportedFormat("Big-endian is not supported.")
        }
        guard (format.mFormatFlags & kAudioFormatFlagIsPacked) != 0 else {
            throw RelayError.unsupportedFormat("Packed format expected.")
        }
        guard format.mSampleRate >= 8000, format.mSampleRate <= 192000 else {
            throw RelayError.unsupportedFormat(
                "Invalid sample rate: \(format.mSampleRate)"
            )
        }
    }

    // MARK: - Aggregate Device (step 3, items 6-7)

    /// Creates a private aggregate device containing the tap.
    func createAggregateDevice(tapUID: String) throws -> AudioObjectID {
        let aggregateUID = "com.juliandevelops.RaumTap.aggregate.\(UUID().uuidString)"

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "RaumTap Capture",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey: NSNumber(value: 1),
            kAudioAggregateDeviceIsStackedKey: NSNumber(value: 0),
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: NSNumber(value: 1),
                ]
            ],
        ]

        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(
            description as CFDictionary,
            &aggregateID
        )
        guard status == noErr, aggregateID != kAudioObjectUnknown else {
            throw RelayError.aggregateDeviceFailed(status)
        }

        return aggregateID
    }

    // MARK: - Full Setup

    /// Builds the complete capture chain: tap -> format validation -> aggregate device.
    ///
    /// - Returns: TapInfo with all relevant IDs and the format.
    func buildCaptureChain(
        for processObjectID: AudioObjectID,
        deviceUID: String,
        streamID: AudioObjectID?
    ) throws -> TapInfo {
        // Steps 1-5: Create tap and validate format.
        let (tapID, format) = try createTap(
            for: processObjectID,
            deviceUID: deviceUID,
            streamID: streamID
        )

        // Read tap UID for the aggregate device.
        guard let tapUID = hardware.tapUID(tapID) else {
            AudioHardwareDestroyProcessTap(tapID)
            throw RelayError.tapPropertyFailed(kAudioHardwareUnspecifiedError)
        }

        // Steps 6-7: Create aggregate device.
        do {
            let aggregateID = try createAggregateDevice(tapUID: tapUID)
            currentTapID = tapID
            currentAggregateDeviceID = aggregateID

            return TapInfo(
                tapObjectID: tapID,
                tapUID: tapUID,
                format: format,
                aggregateDeviceID: aggregateID
            )
        } catch {
            // On error: clean up the tap.
            AudioHardwareDestroyProcessTap(tapID)
            throw error
        }
    }

    // MARK: - Teardown (step 6, stop order)

    /// Tears down the capture chain in a controlled manner.
    ///
    /// Order: destroy aggregate device -> destroy tap.
    /// On errors, calls `restoreDirectPlayback()` which destroys the tap
    /// to lift the muting (FR-07, NFR-04).
    func teardownCaptureChain() {
        // Release aggregate device first (before tap destruction).
        if let aggregateID = currentAggregateDeviceID {
            let status = AudioHardwareDestroyAggregateDevice(aggregateID)
            if status != noErr {
                // Cleanup error: destroy the tap to lift the muting.
                restoreDirectPlayback()
            }
            currentAggregateDeviceID = nil
        }

        // Then destroy the tap (if not already destroyed by
        // restoreDirectPlayback above).
        if let tapID = currentTapID {
            AudioHardwareDestroyProcessTap(tapID)
            currentTapID = nil
        }
    }

    /// Ensures the source app's direct playback is restored (emergency
    /// path per FR-07, NFR-04).
    ///
    /// There is no `kAudioTapPropertyMuteBehavior` property — the mute
    /// behavior is fixed at tap creation time via `CATapDescription`.
    /// The only way to lift `.mutedWhenTapped` after creation is to
    /// destroy the tap. When the tap is destroyed, macOS automatically
    /// restores the source app's direct playback.
    func restoreDirectPlayback() {
        guard let tapID = currentTapID else { return }
        AudioHardwareDestroyProcessTap(tapID)
        currentTapID = nil
    }

    /// Whether a capture chain is currently active.
    var isActive: Bool {
        currentTapID != nil || currentAggregateDeviceID != nil
    }
}
