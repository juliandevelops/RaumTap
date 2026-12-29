import Foundation
import CoreAudio

// MARK: - Process Information (FR-01)

/// Information about a running Core Audio process.
struct AudioProcessInfo: Identifiable, Hashable, Sendable {
    let id: AudioObjectID
    let pid: pid_t
    let bundleID: String?
    let displayName: String
    let isRunningOutput: Bool
    let deviceIDs: [AudioObjectID]
    let isOwnProcess: Bool

    /// Stable identity for UI purposes: bundle ID if available, otherwise PID.
    var stableID: String {
        bundleID ?? "pid:\(pid)"
    }
}

// MARK: - Output Devices

/// Information about an audio output device.
struct AudioOutputDevice: Identifiable, Hashable, Sendable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let transportType: UInt32
    let sampleRate: Double
    let isDefaultOutput: Bool

    var isBluetooth: Bool {
        transportType == kAudioDeviceTransportTypeBluetooth
    }
}

// MARK: - Relay State (FR-07)

/// States of the relay pipeline.
enum RelayState: Equatable, Sendable {
    case idle
    case starting
    case running
    case stopping
    case failed(RelayError)

    var displayName: String {
        switch self {
        case .idle: return "Idle"
        case .starting: return "Starting…"
        case .running: return "Active"
        case .stopping: return "Stopping…"
        case .failed: return "Error"
        }
    }

    /// The error associated with the current state, if any. Non-failed states
    /// deliberately clear stale errors when a new snapshot is published.
    var lastErrorDescription: String? {
        if case .failed(let error) = self {
            return error.localizedDescription
        }
        return nil
    }

    var isActive: Bool {
        if case .running = self { return true }
        return false
    }
}

// MARK: - Tap Information

/// Information about a created process tap.
struct TapInfo: Sendable {
    let tapObjectID: AudioObjectID
    let tapUID: String
    let format: AudioStreamBasicDescription
    let aggregateDeviceID: AudioObjectID
}

// MARK: - Diagnostic Snapshot (FR-09)

/// Point-in-time snapshot of relay diagnostics for menu display.
struct RelaySnapshot: Equatable, Sendable {
    let state: RelayState
    let selectedAppName: String?
    let outputDeviceName: String?
    let bufferedMilliseconds: Double
    let droppedFrames: UInt64
    let capturedFrames: UInt64
    let lastError: String?
    /// Whether the tap has delivered non-silent audio since start.
    /// Distinguishes "tap delivers silence" from "renderer not playing".
    let tapHasSignal: Bool
    /// Number of sample buffers enqueued into the renderer.
    let enqueuedBuffers: UInt64
    /// Current synchronizer playhead in seconds.
    let playheadSeconds: Double
    /// AVSampleBufferAudioRenderer status ("unknown"/"rendering"/"failed").
    let rendererStatus: String
    /// Renderer error description, if the renderer failed.
    let rendererError: String?
    /// Peak absolute sample value of the most recent tap callback.
    let tapPeak: Float
    /// Media time end (seconds) of all enqueued buffers (next PTS).
    let mediaEndSeconds: Double

    static let empty = RelaySnapshot(
        state: .idle,
        selectedAppName: nil,
        outputDeviceName: nil,
        bufferedMilliseconds: 0,
        droppedFrames: 0,
        capturedFrames: 0,
        lastError: nil,
        tapHasSignal: false,
        enqueuedBuffers: 0,
        playheadSeconds: 0,
        rendererStatus: "unknown",
        rendererError: nil,
        tapPeak: 0,
        mediaEndSeconds: 0
    )
}
