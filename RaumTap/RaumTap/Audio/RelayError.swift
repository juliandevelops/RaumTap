import Foundation
import CoreAudio

/// Error cases for the relay pipeline per spec section 11.
enum RelayError: Error, Equatable, Sendable, LocalizedError {
    case permissionDenied
    case permissionRequested
    case processNotFound(pid: pid_t)
    case processNotPlaying(pid: pid_t)
    case unsupportedFormat(String)
    case tapCreationFailed(OSStatus)
    case tapPropertyFailed(OSStatus)
    case aggregateDeviceFailed(OSStatus)
    case ioProcFailed(OSStatus)
    case rendererFailed(String)
    case ringBufferOverflow
    case routeChanged
    case sampleRateChanged
    case sourceAppTerminated
    case noOutputDevice
    case internalError(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "NSAudioCaptureUsageDescription is missing from the app bundle. " +
                   "The app was not built correctly — check Info.plist / " +
                   "INFOPLIST_KEY_NSAudioCaptureUsageDescription in the build settings."
        case .permissionRequested:
            return "macOS was asked for Screen & System Audio Recording access. " +
                   "If a dialog appeared, grant it; otherwise enable RaumTap in " +
                   "System Settings > Privacy & Security > Screen & System Audio Recording. " +
                   "Then quit and relaunch RaumTap (the permission is cached per running " +
                   "process) and press Start again."
        case .processNotFound(let pid):
            return "The selected process (PID \(pid)) was not found."
        case .processNotPlaying(let pid):
            return "The selected process (PID \(pid)) is not currently playing audio."
        case .unsupportedFormat(let description):
            return "Unsupported audio format: \(description). " +
                   "Expected packed stereo Float32 PCM."
        case .tapCreationFailed(let status):
            return "Failed to create process tap (OSStatus \(status)). " +
                   "If access was denied, grant Screen & System Audio Recording " +
                   "in System Settings > Privacy & Security and restart RaumTap."
        case .tapPropertyFailed(let status):
            return "Failed to read tap property (OSStatus \(status))."
        case .aggregateDeviceFailed(let status):
            return "Failed to create aggregate device (OSStatus \(status))."
        case .ioProcFailed(let status):
            return "Failed to start IOProc (OSStatus \(status))."
        case .rendererFailed(let message):
            return "Renderer error: \(message)"
        case .ringBufferOverflow:
            return "Ring buffer overflow: too many frames dropped."
        case .routeChanged:
            return "Output device changed. Relay was stopped in a controlled manner."
        case .sampleRateChanged:
            return "Sample rate changed. Relay was stopped in a controlled manner."
        case .sourceAppTerminated:
            return "The source app was terminated. Relay was stopped."
        case .noOutputDevice:
            return "No output device found."
        case .internalError(let message):
            return "Internal error: \(message)"
        }
    }
}
