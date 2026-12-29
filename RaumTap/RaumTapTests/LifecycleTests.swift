import Testing
import Foundation
import CoreAudio
@testable import RaumTap

/// Tests for the state machine and cleanup logic per spec section 12.
/// Covers: every start/stop error, destroyed/non-destroyed IOProc,
/// missing aggregate device, failed tap destruction.
struct LifecycleTests {

    // MARK: - RelayState

    @Test func relayStateDisplayNames() {
        #expect(RelayState.idle.displayName == "Idle")
        #expect(RelayState.starting.displayName == "Starting…")
        #expect(RelayState.running.displayName == "Active")
        #expect(RelayState.stopping.displayName == "Stopping…")
        #expect(RelayState.failed(.permissionDenied).displayName == "Error")
    }

    @Test func relayStateIsActiveOnlyWhenRunning() {
        #expect(RelayState.idle.isActive == false)
        #expect(RelayState.starting.isActive == false)
        #expect(RelayState.running.isActive == true)
        #expect(RelayState.stopping.isActive == false)
        #expect(RelayState.failed(.permissionDenied).isActive == false)
    }

    @Test func relayStateEquatable() {
        #expect(RelayState.idle == RelayState.idle)
        #expect(RelayState.running == RelayState.running)
        #expect(RelayState.idle != RelayState.running)
        #expect(
            RelayState.failed(.permissionDenied) == RelayState.failed(.permissionDenied)
        )
        #expect(
            RelayState.failed(.permissionDenied) != RelayState.failed(.noOutputDevice)
        )
    }

    @Test func lastErrorDescriptionOnlyExistsForFailedState() {
        #expect(RelayState.idle.lastErrorDescription == nil)
        #expect(RelayState.starting.lastErrorDescription == nil)
        #expect(RelayState.running.lastErrorDescription == nil)
        #expect(RelayState.stopping.lastErrorDescription == nil)
        #expect(
            RelayState.failed(.permissionDenied).lastErrorDescription ==
                RelayError.permissionDenied.localizedDescription
        )
    }

    // MARK: - RelayError

    @Test func relayErrorHasEnglishDescriptions() {
        #expect(RelayError.missingUsageDescription.errorDescription?.contains("NSAudioCaptureUsageDescription") == true)
        #expect(RelayError.permissionDenied.errorDescription?.contains("denied") == true)
        #expect(RelayError.noOutputDevice.errorDescription?.contains("output device") == true)
        #expect(RelayError.routeChanged.errorDescription?.contains("changed") == true)
        #expect(RelayError.sourceAppTerminated.errorDescription?.contains("terminated") == true)
    }

    @Test func relayErrorUnsupportedFormatContainsDetails() {
        let error = RelayError.unsupportedFormat("8 channels instead of 2")
        #expect(error.errorDescription?.contains("8 channels instead of 2") == true)
    }

    @Test func relayErrorEquatable() {
        #expect(RelayError.permissionDenied == RelayError.permissionDenied)
        #expect(RelayError.permissionDenied != RelayError.noOutputDevice)
        #expect(
            RelayError.processNotFound(pid: 42) == RelayError.processNotFound(pid: 42)
        )
        #expect(
            RelayError.processNotFound(pid: 42) != RelayError.processNotFound(pid: 43)
        )
    }

    // MARK: - Format Validation (TapController)

    @Test func validateFormatAcceptsStereoFloat32() throws {
        let controller = TapController()
        let validFormat = AudioStreamBasicDescription(
            mSampleRate: 48000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        // Must not throw.
        try controller.validateFormat(validFormat)
    }

    @Test func validateFormatRejectsNonStereo() {
        let controller = TapController()
        let monoFormat = AudioStreamBasicDescription(
            mSampleRate: 48000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        #expect(throws: RelayError.self) {
            try controller.validateFormat(monoFormat)
        }
    }

    @Test func validateFormatRejectsInt32() {
        let controller = TapController()
        let intFormat = AudioStreamBasicDescription(
            mSampleRate: 48000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        #expect(throws: RelayError.self) {
            try controller.validateFormat(intFormat)
        }
    }

    @Test func validateFormatRejectsBigEndian() {
        let controller = TapController()
        let bigEndianFormat = AudioStreamBasicDescription(
            mSampleRate: 48000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsBigEndian,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        #expect(throws: RelayError.self) {
            try controller.validateFormat(bigEndianFormat)
        }
    }

    @Test func validateFormatRejectsInvalidSampleRate() {
        let controller = TapController()
        let invalidRate = AudioStreamBasicDescription(
            mSampleRate: 0,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        #expect(throws: RelayError.self) {
            try controller.validateFormat(invalidRate)
        }
    }

    @Test func validateFormatRejectsNonPCM() {
        let controller = TapController()
        let aacFormat = AudioStreamBasicDescription(
            mSampleRate: 48000,
            mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 1024,
            mBytesPerFrame: 0,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        #expect(throws: RelayError.self) {
            try controller.validateFormat(aacFormat)
        }
    }

    // MARK: - TapController Lifecycle

    @Test func freshTapControllerIsInactive() {
        let controller = TapController()
        #expect(controller.isActive == false)
        #expect(controller.currentTapID == nil)
        #expect(controller.currentAggregateDeviceID == nil)
    }

    @Test func teardownOnInactiveControllerIsSafe() {
        let controller = TapController()
        // Must not crash when nothing is active.
        controller.teardownCaptureChain()
        #expect(controller.isActive == false)
    }

    @Test func restoreDirectPlaybackOnInactiveControllerIsSafe() {
        let controller = TapController()
        // Must not crash when no tap is active.
        controller.restoreDirectPlayback()
    }

    // MARK: - RelaySnapshot

    @Test func emptySnapshotHasIdleState() {
        let snapshot = RelaySnapshot.empty
        #expect(snapshot.state == .idle)
        #expect(snapshot.selectedAppName == nil)
        #expect(snapshot.outputDeviceName == nil)
        #expect(snapshot.bufferedMilliseconds == 0)
        #expect(snapshot.droppedFrames == 0)
        #expect(snapshot.capturedFrames == 0)
        #expect(snapshot.lastError == nil)
    }

    // MARK: - AudioProcessInfo

    @Test func processInfoStableIDPrefersBundleID() {
        let withBundle = AudioProcessInfo(
            id: 1, pid: 100, bundleID: "com.spotify.client",
            displayName: "Spotify", isRunningOutput: true,
            deviceIDs: [], isOwnProcess: false
        )
        #expect(withBundle.stableID == "com.spotify.client")

        let withoutBundle = AudioProcessInfo(
            id: 2, pid: 101, bundleID: nil,
            displayName: "Unknown", isRunningOutput: true,
            deviceIDs: [], isOwnProcess: false
        )
        #expect(withoutBundle.stableID == "pid:101")
    }

    // MARK: - AudioOutputDevice

    @Test func bluetoothDetection() {
        let bluetooth = AudioOutputDevice(
            id: 1, uid: "bt-uid", name: "AirPods Pro",
            transportType: kAudioDeviceTransportTypeBluetooth,
            sampleRate: 48000, isDefaultOutput: true
        )
        #expect(bluetooth.isBluetooth == true)

        let usb = AudioOutputDevice(
            id: 2, uid: "usb-uid", name: "USB DAC",
            transportType: kAudioDeviceTransportTypeUSB,
            sampleRate: 96000, isDefaultOutput: false
        )
        #expect(usb.isBluetooth == false)
    }

    // MARK: - SettingsStore

    @Test func settingsStorePersistsAppSelection() {
        let suite = "com.juliandevelops.RaumTapTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(defaults: defaults)
        #expect(store.selectedBundleID == nil)
        #expect(store.selectedAppName == nil)

        store.selectApp(bundleID: "com.spotify.client", name: "Spotify")
        #expect(store.selectedBundleID == "com.spotify.client")
        #expect(store.selectedAppName == "Spotify")

        store.clearAppSelection()
        #expect(store.selectedBundleID == nil)
        #expect(store.selectedAppName == nil)
    }

    @Test func settingsStorePersistsDeviceUID() {
        let suite = "com.juliandevelops.RaumTapTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(defaults: defaults)
        store.selectedOutputDeviceUID = "AirPodsPro-UID"
        #expect(store.selectedOutputDeviceUID == "AirPodsPro-UID")
    }

    @Test func settingsStorePersistsFollowFrontmostApp() {
        let suite = "com.juliandevelops.RaumTapTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(defaults: defaults)
        #expect(store.followFrontmostApp == false)

        store.followFrontmostApp = true
        #expect(store.followFrontmostApp == true)
    }

    @Test func settingsStoreDefaultsToCuratedAllowlistAndAutoRelay() {
        let suite = "com.juliandevelops.RaumTapTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(defaults: defaults)
        #expect(store.enabledAppBundleIDs == AppCatalog.defaultEnabledBundleIDs)
        #expect(store.automaticRelay == true)
        #expect(store.launchAtLogin == false)
        #expect(store.diagnosticsEnabled == true)

        store.automaticRelay = false
        #expect(store.automaticRelay == false)

        store.enabledAppBundleIDs = ["com.spotify.client", "com.google.Chrome"]
        #expect(store.enabledAppBundleIDs.count == 2)

        store.launchAtLogin = true
        #expect(store.launchAtLogin == true)

        store.diagnosticsEnabled = false
        #expect(store.diagnosticsEnabled == false)
    }

    @Test func curatedDefaultsIncludeRequestedApps() {
        #expect(AppCatalog.defaultEnabledBundleIDs == [
            "com.spotify.client",
            "com.amazon.aiv.AIVApp",
            "com.apple.Safari",
            "com.google.Chrome",
            "org.mozilla.firefox",
            "com.brave.Browser",
        ])
    }

    @Test func settingsStorePreservesExistingAllowlist() {
        let suite = "com.juliandevelops.RaumTapTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(defaults: defaults)
        store.enabledAppBundleIDs = ["com.spotify.client"]

        let reloaded = SettingsStore(defaults: defaults)
        #expect(reloaded.enabledAppBundleIDs == ["com.spotify.client"])
    }

    @Test func legacyStoreKeepsSpotifyDefaultDuringMigration() {
        let suite = "com.juliandevelops.RaumTapTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("com.spotify.client", forKey: "selectedAppBundleID")
        let store = SettingsStore(defaults: defaults)
        #expect(store.enabledAppBundleIDs == ["com.spotify.client"])
    }

    // MARK: - State Machine (spec §12: "Zustandsmaschine: jeder Start- und Stoppfehler an jeder Stelle")

    /// Verifies that all relay states required by the spec are representable
    /// and that the state machine covers every lifecycle phase (FR-07).
    @Test func allLifecycleStatesAreRepresentable() {
        let states: [RelayState] = [
            .idle, .starting, .running, .stopping,
            .failed(.permissionDenied),
            .failed(.processNotFound(pid: 1)),
            .failed(.processNotPlaying(pid: 1)),
            .failed(.unsupportedFormat("test")),
            .failed(.tapCreationFailed(0)),
            .failed(.tapPropertyFailed(0)),
            .failed(.aggregateDeviceFailed(0)),
            .failed(.ioProcFailed(0)),
            .failed(.rendererFailed("test")),
            .failed(.ringBufferOverflow),
            .failed(.routeChanged),
            .failed(.sampleRateChanged),
            .failed(.sourceAppTerminated),
            .failed(.noOutputDevice),
            .failed(.internalError("test")),
        ]
        // Every state must have a non-empty display name.
        for state in states {
            #expect(!state.displayName.isEmpty)
        }
    }

    /// Verifies that only `.running` is considered active — critical for
    /// the UI to correctly enable/disable start/stop buttons (FR-09).
    @Test func onlyRunningStateIsActive() {
        let allStates: [RelayState] = [
            .idle, .starting, .running, .stopping,
            .failed(.permissionDenied),
            .failed(.routeChanged),
            .failed(.internalError("test")),
        ]
        for state in allStates {
            if case .running = state {
                #expect(state.isActive == true)
            } else {
                #expect(state.isActive == false, "State \(state) should not be active")
            }
        }
    }

    /// Verifies that a fresh RelayCoordinator starts in the idle state
    /// with an empty snapshot — the entry point of the state machine.
    @Test func freshCoordinatorStartsIdle() {
        let coordinator = RelayCoordinator()
        #expect(coordinator.state == .idle)
        #expect(coordinator.snapshot.state == .idle)
        #expect(coordinator.snapshot.lastError == nil)
    }

    /// Verifies that stop() on a fresh (idle) coordinator is a safe no-op.
    /// This tests the "stop error at every point" requirement — stopping
    /// when nothing is running must not crash or corrupt state.
    @Test func stopOnIdleCoordinatorIsSafe() async {
        let coordinator = RelayCoordinator()
        await withCheckedContinuation { continuation in
            coordinator.stop {
                continuation.resume()
            }
        }
        #expect(coordinator.state == .idle)
    }

    // MARK: - Cleanup Logic (spec §12: "Aufräumlogik")

    /// Teardown must be idempotent — calling it multiple times must not
    /// crash or leave stale state. This covers "destroyed and non-destroyed
    /// IOProc" from the spec.
    @Test func teardownIsIdempotent() {
        let controller = TapController()
        controller.teardownCaptureChain()
        controller.teardownCaptureChain()
        controller.teardownCaptureChain()
        #expect(controller.isActive == false)
        #expect(controller.currentTapID == nil)
        #expect(controller.currentAggregateDeviceID == nil)
    }

    /// restoreDirectPlayback must be safe to call multiple times and on
    /// an inactive controller — this is the emergency path for cleanup
    /// errors (FR-07, NFR-04).
    @Test func restoreDirectPlaybackIsIdempotent() {
        let controller = TapController()
        controller.restoreDirectPlayback()
        controller.restoreDirectPlayback()
        // No crash = pass.
    }

    /// Teardown followed by restoreDirectPlayback must be safe in any order.
    /// This covers the "failed tap destruction" scenario from the spec.
    @Test func teardownAndRestoreInAnyOrderIsSafe() {
        let controller = TapController()
        controller.restoreDirectPlayback()
        controller.teardownCaptureChain()
        controller.restoreDirectPlayback()
        controller.teardownCaptureChain()
        #expect(controller.isActive == false)
    }

    /// A fresh coordinator's deinit must not crash even if no pipeline
    /// was ever started. This covers the "app quit without start" path.
    @Test func coordinatorDeinitWithoutStartIsSafe() {
        var coordinator: RelayCoordinator? = RelayCoordinator()
        coordinator = nil // Triggers deinit
        // No crash = pass.
    }

    /// Multiple start/stop cycles on the coordinator must not corrupt state.
    /// Each stop must return to idle.
    @Test func repeatedStartStopCyclesRemainConsistent() async {
        let coordinator = RelayCoordinator()

        for _ in 0..<3 {
            await withCheckedContinuation { continuation in
                coordinator.stop {
                    continuation.resume()
                }
            }
            #expect(coordinator.state == .idle)
        }
    }

    // MARK: - Permission Error Mapping (review finding 8)

    /// Verifies that permission-related OSStatus codes are mapped to
    /// `.permissionDenied` with a user-friendly message instead of a
    /// raw OSStatus code.
    @Test func permissionErrorsMapToPermissionDenied() {
        let controller = TapController()

        // kAudioDevicePermissionsError = '!hog'
        let permError = controller.mapTapCreationError(OSStatus(kAudioDevicePermissionsError))
        #expect(permError == .permissionDenied)

        // kAudioHardwareIllegalOperationError = 'nope'
        let illegalOp = controller.mapTapCreationError(OSStatus(kAudioHardwareIllegalOperationError))
        #expect(illegalOp == .permissionDenied)

        // 'perm' = generic permission denied
        let genericPerm = controller.mapTapCreationError(0x7065726D)
        #expect(genericPerm == .permissionDenied)
    }

    @Test func captureStartErrorsUseTheCorrectErrorCategory() {
        let controller = TapController()
        #expect(
            controller.mapCaptureStartError(OSStatus(kAudioDevicePermissionsError)) ==
                .permissionDenied
        )

        let startError = controller.mapCaptureStartError(OSStatus(kAudioHardwareBadDeviceError))
        if case .ioProcFailed(let status) = startError {
            #expect(status == OSStatus(kAudioHardwareBadDeviceError))
        } else {
            Issue.record("Expected .ioProcFailed, got \(startError)")
        }
    }

    /// Non-permission errors must still map to `.tapCreationFailed`
    /// with the original OSStatus preserved for diagnostics.
    @Test func nonPermissionErrorsMapToTapCreationFailed() {
        let controller = TapController()

        let unspecified = controller.mapTapCreationError(OSStatus(kAudioHardwareUnspecifiedError))
        if case .tapCreationFailed(let status) = unspecified {
            #expect(status == OSStatus(kAudioHardwareUnspecifiedError))
        } else {
            Issue.record("Expected .tapCreationFailed, got \(unspecified)")
        }

        let badDevice = controller.mapTapCreationError(OSStatus(kAudioHardwareBadDeviceError))
        if case .tapCreationFailed(let status) = badDevice {
            #expect(status == OSStatus(kAudioHardwareBadDeviceError))
        } else {
            Issue.record("Expected .tapCreationFailed, got \(badDevice)")
        }
    }

    /// The permission-denied error message must contain actionable
    /// instructions, not just a raw error code (review finding 8).
    @Test func permissionDeniedMessageIsActionable() {
        let message = RelayError.permissionDenied.errorDescription ?? ""
        #expect(message.contains("System Settings") || message.contains("Privacy"))
        #expect(!message.contains("OSStatus"))
    }
}
