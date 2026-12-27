import Foundation
import CoreAudio
import CoreGraphics
import CoreMedia
import AVFoundation

/// Central coordination instance for the relay pipeline (step 6).
///
/// A serial control queue owns the tap, aggregate device, capture bridge,
/// and renderer. Each pipeline start receives a generation UUID;
/// late callbacks from older generations are discarded.
///
/// Thread safety: `captureBridge` and `sampleBufferFactory` are accessed
/// from both the control queue (start/stop) and the renderer pump queue
/// (dequeueSampleBuffer). A dedicated `pipelineLock` protects these
/// references to prevent use-after-free races (review finding 4).
///
/// Start order:  Tap -> format validation -> aggregate device
///               -> audio capture -> ring buffer pre-roll -> renderer
/// Stop order:   Renderer stop+flush -> audio capture stop
///               -> IOProc destroy -> aggregate device destroy
///               -> tap destroy
final class RelayCoordinator: @unchecked Sendable {

    // MARK: - Dependencies

    private let hardware: AudioHardwareClient
    private let discovery: ProcessDiscovery
    private let tapController: TapController

    // MARK: - Serial Control Queue (owns all pipeline components)

    private let controlQueue = DispatchQueue(
        label: "com.juliandevelops.RaumTap.control",
        qos: .userInteractive
    )

    // MARK: - Pipeline Components
    //
    // Accessed from controlQueue (start/stop) AND the renderer pump queue
    // (dequeueSampleBuffer). Protected by `pipelineLock` to prevent
    // use-after-free when the pump reads while control destroys.

    private let pipelineLock = NSLock()
    private var _captureBridge: OpaquePointer?
    private var _sampleBufferFactory: SampleBufferFactory?

    /// Thread-safe accessor for pipeline components.
    /// Returns nil for either component if the pipeline is not running.
    private func pipelineComponents() -> (bridge: OpaquePointer?, factory: SampleBufferFactory?) {
        pipelineLock.lock()
        defer { pipelineLock.unlock() }
        return (_captureBridge, _sampleBufferFactory)
    }

    /// Thread-safe setter for pipeline components.
    private func setPipelineComponents(
        bridge: OpaquePointer?,
        factory: SampleBufferFactory?
    ) {
        pipelineLock.lock()
        _captureBridge = bridge
        _sampleBufferFactory = factory
        pipelineLock.unlock()
    }

    private var spatialRenderer: SpatialRenderer?

    /// Generation UUID of the current pipeline run.
    private var generationID: UUID?

    // MARK: - Configuration

    /// Target buffer level in milliseconds (NFR-02: starting parameter 40 ms).
    private let targetBufferMS: Double = 40.0
    /// Pump interval in milliseconds (NFR-02: approx. 4 ms).
    private let pumpIntervalMS: Double = 4.0

    // MARK: - State (for UI, thread-safe via lock)

    private let stateLock = NSLock()
    private var _state: RelayState = .idle
    private var _snapshot: RelaySnapshot = .empty

    /// Current snapshot for menu display (FR-09).
    var snapshot: RelaySnapshot {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _snapshot
    }

    var state: RelayState {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _state
    }

    // MARK: - Callbacks

    /// Called on state changes (for UI updates).
    var onSnapshotChange: ((RelaySnapshot) -> Void)?

    // MARK: - Property Listeners (FR-08)

    /// Whether the route change listener is currently registered.
    private var isRouteListenerRegistered = false
    /// Whether the sample rate listener is currently registered.
    private var isSampleRateListenerRegistered = false
    /// The device ID currently being monitored for sample rate changes.
    private var monitoredDeviceID: AudioObjectID?

    /// C-convention property listener callback. Core Audio calls this on
    /// an arbitrary thread; we dispatch to the control queue for teardown.
    ///
    /// Uses the C-function-pointer API (`AudioObjectAddPropertyListener`)
    /// instead of the block-based API, whose Swift-imported signature
    /// differs from the C declaration.
    private static let propertyListenerProc: @convention(c) (
        AudioObjectID,
        UInt32,
        UnsafePointer<AudioObjectPropertyAddress>,
        UnsafeMutableRawPointer?
    ) -> OSStatus = { objectID, _, addresses, clientData in
        guard let clientData else { return noErr }
        let coordinator = Unmanaged<RelayCoordinator>
            .fromOpaque(clientData)
            .takeUnretainedValue()

        // Determine which property changed by inspecting the address.
        let selector = addresses.pointee.mSelector
        let reason: RelayError = selector == kAudioHardwarePropertyDefaultOutputDevice
            ? .routeChanged
            : .sampleRateChanged

        coordinator.controlQueue.async {
            coordinator.performStop(reason: reason)
        }
        return noErr
    }

    // MARK: - Initialization

    init(
        hardware: AudioHardwareClient? = nil,
        discovery: ProcessDiscovery? = nil,
        tapController: TapController? = nil
    ) {
        // Construct in the init body (see MenuBarViewModel.init for why
        // default-argument expressions are avoided here).
        self.hardware = hardware ?? .shared
        self.discovery = discovery ?? ProcessDiscovery(hardware: self.hardware)
        self.tapController = tapController ?? TapController(hardware: self.hardware)
    }

    // MARK: - Public API

    /// Starts the relay for the given source app.
    ///
    /// - Parameters:
    ///   - process: The audio process to capture.
    ///   - outputDevice: The target output device for relay playback.
    func start(process: AudioProcessInfo, outputDevice: AudioOutputDevice) {
        controlQueue.async { [weak self] in
            self?.performStart(process: process, outputDevice: outputDevice)
        }
    }

    /// Stops the relay in a controlled manner and restores direct playback.
    ///
    /// - Parameter completion: Called on the control queue after teardown
    ///   completes. Use this to sequence actions that depend on direct
    ///   playback being restored (e.g. app termination).
    func stop(completion: (() -> Void)? = nil) {
        controlQueue.async { [weak self] in
            self?.performStop(reason: nil)
            completion?()
        }
    }

    /// Refreshes the diagnostic display.
    func refreshSnapshot() {
        controlQueue.async { [weak self] in
            self?.updateSnapshot()
        }
    }

    // MARK: - Start (internal, on controlQueue)

    private func performStart(
        process: AudioProcessInfo,
        outputDevice: AudioOutputDevice
    ) {
        // New generation for this start.
        let generation = UUID()
        generationID = generation

        updateState(.starting, process: process, device: outputDevice)

        // Stop any already-running pipeline first.
        let (existingBridge, _) = pipelineComponents()
        if tapController.isActive || existingBridge != nil {
            performStop(reason: nil)
        }

        do {
            // Step 1: Check permission.
            try checkPermission()

            // Step 2: Pre-start is allowed: if the source app is not playing
            // yet, the tap is still created and audio flows once playback
            // starts (spec error table allows "wait" here). Tap creation
            // failures still surface as RelayError.tapCreationFailed.

            // Steps 3-5: Create tap, validate format.
            let tapInfo = try tapController.buildCaptureChain(
                for: process.id,
                deviceUID: outputDevice.uid,
                streamID: nil
            )

            // Generation may have become invalid in the meantime.
            guard generationID == generation else { return }

            // Step 6: Create capture bridge on the aggregate device.
            let ringCapacity = nextPowerOfTwo(
                Int(tapInfo.format.mSampleRate * 2.0) // 2 seconds of buffer
            )
            let maxFrames: UInt32 = 4096

            var bridge: OpaquePointer?
            let status = capture_bridge_create(
                tapInfo.aggregateDeviceID,
                tapInfo.format,
                maxFrames,
                ringCapacity,
                &bridge
            )
            guard status == noErr, let bridge else {
                tapController.teardownCaptureChain()
                throw RelayError.ioProcFailed(status)
            }

            // Step 7: SampleBufferFactory for the tap format.
            guard let factory = SampleBufferFactory(
                sampleRate: tapInfo.format.mSampleRate
            ) else {
                capture_bridge_destroy(bridge)
                tapController.teardownCaptureChain()
                throw RelayError.unsupportedFormat("SampleBufferFactory")
            }

            // Publish pipeline components under lock.
            setPipelineComponents(bridge: bridge, factory: factory)

            // Step 8: Configure spatial renderer.
            let renderer = SpatialRenderer()
            renderer.configure(deviceUID: outputDevice.uid)
            spatialRenderer = renderer

            // Wire up the sample provider for the renderer pump.
            // The provider reads pipeline components under pipelineLock,
            // so it is safe to call from the renderer's pump queue.
            renderer.sampleBufferProvider = { [weak self] in
                self?.dequeueSampleBuffer()
            }
            renderer.onError = { [weak self] error in
                self?.controlQueue.async {
                    self?.performStop(reason: .rendererFailed(error.localizedDescription))
                }
            }

            // Step 9: Start capture.
            let startStatus = capture_bridge_start(bridge)
            guard startStatus == noErr else {
                performStop(reason: .ioProcFailed(startStatus))
                return
            }

            // Step 10: Start route/format change monitoring (FR-08).
            startPropertyListeners(deviceID: outputDevice.id, generation: generation)

            // Step 11: Start the renderer.
            // No blocking prebuffer — the renderer's requestMediaDataWhenReady
            // handles initial buffering. A blocking prebuffer on the control
            // queue would stall stop() requests for up to 1 second (review
            // finding 5).
            renderer.start()

            guard generationID == generation else { return }
            updateState(.running, process: process, device: outputDevice)

            // Start diagnostics pump.
            startDiagnosisPump(generation: generation)

        } catch let error as RelayError {
            performStop(reason: error)
        } catch {
            performStop(reason: .internalError(error.localizedDescription))
        }
    }

    // MARK: - Stop (internal, on controlQueue)

    private func performStop(reason: RelayError?) {
        generationID = nil

        // Stop property listeners first (FR-08).
        stopPropertyListeners()

        if case .running = state, reason == nil {
            updateState(.stopping, process: nil, device: nil)
        }

        // 1. Stop and flush the renderer.
        //    This prevents new pump callbacks from being scheduled.
        spatialRenderer?.stop()
        spatialRenderer = nil

        // 2. Stop audio capture and destroy the IOProc.
        //    Hold pipelineLock to ensure the pump queue is not mid-read.
        pipelineLock.lock()
        let bridge = _captureBridge
        _captureBridge = nil
        _sampleBufferFactory = nil
        pipelineLock.unlock()

        if let bridge {
            capture_bridge_stop(bridge)
            capture_bridge_destroy(bridge)
        }

        // 3. Destroy aggregate device, 4. destroy tap.
        tapController.teardownCaptureChain()

        // Set final state.
        if let reason {
            updateState(.failed(reason), process: nil, device: nil)
        } else {
            updateState(.idle, process: nil, device: nil)
        }
    }

    // MARK: - Ring Buffer -> CMSampleBuffer (Pump)

    /// Reads PCM data from the ring buffer and creates a CMSampleBuffer.
    /// Called on the renderer's pump queue.
    ///
    /// Thread safety: reads pipeline components under `pipelineLock`.
    /// The lock is held for the entire read + sample buffer creation to
    /// prevent the control queue from destroying the bridge mid-operation
    /// (review finding 4).
    private func dequeueSampleBuffer() -> CMSampleBuffer? {
        pipelineLock.lock()
        defer { pipelineLock.unlock() }

        guard let bridge = _captureBridge,
              let factory = _sampleBufferFactory else {
            return nil
        }

        // Block size: approx. 4 ms at 48 kHz = 192 frames.
        let blockFrames = max(64, Int(factory.sampleRate * pumpIntervalMS / 1000.0))
        let buffer = UnsafeMutablePointer<Float>.allocate(
            capacity: blockFrames * 2
        )
        defer { buffer.deallocate() }

        let framesRead = capture_bridge_read(bridge, buffer, UInt32(blockFrames))
        guard framesRead > 0 else { return nil }

        // makeSampleBuffer copies the PCM data into its own malloc'd buffer,
        // so `buffer` can be safely deallocated when this function returns.
        return factory.makeSampleBuffer(
            pcmData: UnsafePointer(buffer),
            frameCount: Int(framesRead)
        )
    }

    // MARK: - Property Listeners (FR-08)

    /// Starts monitoring for output device and sample rate changes.
    /// On change, the pipeline is stopped in a controlled manner (FR-08:
    /// "For the MVP, a controlled stop with direct playback restoration
    /// is acceptable").
    ///
    /// Uses `AudioObjectAddPropertyListener` (C function pointer API)
    /// with `Unmanaged.passUnretained(self)` as client data.
    private func startPropertyListeners(
        deviceID: AudioObjectID,
        generation: UUID
    ) {
        stopPropertyListeners()

        let clientData = Unmanaged.passUnretained(self).toOpaque()

        // Listen for default output device changes (route change).
        var routeAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let routeStatus = AudioObjectAddPropertyListener(
            AudioObjectID(kAudioObjectSystemObject),
            &routeAddress,
            RelayCoordinator.propertyListenerProc,
            clientData
        )
        if routeStatus == noErr {
            isRouteListenerRegistered = true
        }

        // Listen for sample rate changes on the output device.
        var rateAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let rateStatus = AudioObjectAddPropertyListener(
            deviceID,
            &rateAddress,
            RelayCoordinator.propertyListenerProc,
            clientData
        )
        if rateStatus == noErr {
            isSampleRateListenerRegistered = true
            monitoredDeviceID = deviceID
        }
    }

    /// Removes all registered property listeners.
    private func stopPropertyListeners() {
        let clientData = Unmanaged.passUnretained(self).toOpaque()

        if isRouteListenerRegistered {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListener(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                RelayCoordinator.propertyListenerProc,
                clientData
            )
            isRouteListenerRegistered = false
        }

        if isSampleRateListenerRegistered, let deviceID = monitoredDeviceID {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListener(
                deviceID,
                &address,
                RelayCoordinator.propertyListenerProc,
                clientData
            )
            isSampleRateListenerRegistered = false
            monitoredDeviceID = nil
        }
    }

    // MARK: - Diagnostics Pump

    private var diagnosisTimer: DispatchSourceTimer?

    /// Consecutive diagnosis ticks where the ring buffer was above the
    /// stall threshold. Used to detect a stalled renderer (e.g. after a
    /// spatial audio mode switch) and trigger recovery (spec step 7,
    /// review finding 7).
    private var stallCounter = 0
    /// Ring buffer level above which the renderer is considered stalled.
    /// Must be well above the renderer's legitimate look-ahead buffering
    /// (the synchronizer buffers ~1 s ahead, so a healthy pipeline can sit
    /// above 500 ms) and below the ring capacity (~2.7 s at 48 kHz).
    private let stallThresholdMS = 2000.0
    /// Number of consecutive stall ticks before recovery is triggered.
    /// 3 ticks × 500 ms = 1.5 s of sustained stall.
    private let stallRecoveryThreshold = 3

    private func startDiagnosisPump(generation: UUID) {
        diagnosisTimer?.cancel()
        stallCounter = 0

        let timer = DispatchSource.makeTimerSource(queue: controlQueue)
        timer.schedule(
            deadline: .now() + .milliseconds(500),
            repeating: .milliseconds(500)
        )
        timer.setEventHandler { [weak self] in
            guard let self, self.generationID == generation else {
                timer.cancel()
                return
            }
            self.updateSnapshot()
            self.checkForStall(generation: generation)
        }
        diagnosisTimer = timer
        timer.resume()
    }

    /// Detects a stalled renderer by monitoring the ring buffer level.
    ///
    /// When the spatial audio mode is switched in macOS (Off/Fixed/Head
    /// Tracked), the renderer may stop consuming samples while the IOProc
    /// keeps producing them. The ring buffer fills up. If the buffer stays
    /// above `stallThresholdMS` for `stallRecoveryThreshold` consecutive
    /// ticks, we flush the renderer, reset the timeline and ring buffer,
    /// and resume playback (spec step 7).
    private func checkForStall(generation: UUID) {
        let (bridge, factory) = pipelineComponents()
        guard let bridge, let factory, factory.sampleRate > 0 else {
            stallCounter = 0
            return
        }

        let snap = capture_bridge_snapshot(bridge)
        let bufferedMS = Double(snap.ring_frames_available) / factory.sampleRate * 1000.0

        if bufferedMS > stallThresholdMS {
            stallCounter += 1
            if stallCounter >= stallRecoveryThreshold {
                stallCounter = 0
                recoverPipeline(generation: generation)
            }
        } else {
            stallCounter = 0
        }

        // Underrun rebase: if the ring ran dry while running and the playhead
        // has reached the enqueued media end, rebase the PTS timeline to the
        // playhead and freeze the clock there (renderer.suspendTimeline), so
        // resumed audio is not enqueued with "late" PTS. The pump restarts
        // the clock once enough media is buffered again.
        if snap.ring_frames_available == 0,
           let renderer = spatialRenderer,
           renderer.isRunning,
           renderer.playheadTime.isValid {
            let playhead = renderer.playheadTime
            let playheadFrames = CMTimeGetSeconds(playhead) * factory.sampleRate
            if playheadFrames >= Double(factory.currentPTSFrameIndex) - 1.0 {
                pipelineLock.lock()
                factory.resetTimeline(playheadTime: playhead)
                pipelineLock.unlock()
                renderer.suspendTimeline()
            }
        }
    }

    /// Recovers the pipeline from a stalled renderer (spec step 7).
    ///
    /// Order:
    /// 1. Pause the renderer (rate = 0)
    /// 2. Reset the ring buffer (discard captured-but-unplayed frames)
    /// 3. Reset the sample buffer timeline to the synchronizer playhead
    /// 4. Flush and resume the renderer at rate 1
    ///
    /// Must be called on the control queue.
    private func recoverPipeline(generation: UUID) {
        guard generationID == generation else { return }
        guard let renderer = spatialRenderer else { return }

        let (bridge, factory) = pipelineComponents()
        guard let bridge, let factory else { return }

        // 1. Pause the renderer so the pump stops consuming.
        renderer.flush()

        // 2. Reset the ring buffer. The pipelineLock ensures the pump
        //    is not mid-read on the pump queue.
        pipelineLock.lock()
        capture_bridge_reset(bridge)

        // 3. Reset the timeline based on the synchronizer playhead.
        //    Never reuse old PTS values (spec step 7).
        let playhead = renderer.playheadTime
        factory.resetTimeline(playheadTime: playhead)
        pipelineLock.unlock()

        // 4. Resume the renderer — it will request fresh data via
        //    requestMediaDataWhenReady.
        renderer.recover()
    }

    // MARK: - State Management

    private func updateState(
        _ newState: RelayState,
        process: AudioProcessInfo?,
        device: AudioOutputDevice?
    ) {
        stateLock.lock()
        _state = newState
        stateLock.unlock()

        updateSnapshot(
            process: process,
            device: device,
            error: {
                if case .failed(let error) = newState { return error }
                return nil
            }()
        )
    }

    private func updateSnapshot(
        process: AudioProcessInfo? = nil,
        device: AudioOutputDevice? = nil,
        error: RelayError? = nil
    ) {
        var bufferedMS: Double = 0
        var dropped: UInt64 = 0
        var captured: UInt64 = 0
        var tapHasSignal = false
        var enqueued: UInt64 = 0
        var playheadSeconds = 0.0
        var rendererStatus = "unknown"
        var rendererError: String?
        var tapPeak: Float = 0
        var mediaEndSeconds = 0.0

        // Read pipeline components under lock (called from controlQueue
        // and potentially from the diagnosis timer on controlQueue).
        let (bridge, factory) = pipelineComponents()
        if let bridge {
            let snap = capture_bridge_snapshot(bridge)
            dropped = snap.dropped_frames
            captured = snap.captured_frames
            tapHasSignal = snap.tap_has_signal != 0
            tapPeak = snap.tap_peak
            if let factory, factory.sampleRate > 0 {
                bufferedMS = Double(snap.ring_frames_available) /
                    factory.sampleRate * 1000.0
                mediaEndSeconds = Double(factory.currentPTSFrameIndex) / factory.sampleRate
            }
        }
        if let renderer = spatialRenderer {
            let diag = renderer.diagnostics
            enqueued = diag.enqueued
            playheadSeconds = diag.playheadSeconds
            rendererStatus = diag.status
            rendererError = diag.error
        }

        let newSnapshot = RelaySnapshot(
            state: state,
            selectedAppName: process?.displayName ?? _snapshot.selectedAppName,
            outputDeviceName: device?.name ?? _snapshot.outputDeviceName,
            bufferedMilliseconds: bufferedMS,
            droppedFrames: dropped,
            capturedFrames: captured,
            lastError: error?.localizedDescription ?? _snapshot.lastError,
            tapHasSignal: tapHasSignal,
            enqueuedBuffers: enqueued,
            playheadSeconds: playheadSeconds,
            rendererStatus: rendererStatus,
            rendererError: rendererError,
            tapPeak: tapPeak,
            mediaEndSeconds: mediaEndSeconds
        )

        stateLock.lock()
        _snapshot = newSnapshot
        stateLock.unlock()

        onSnapshotChange?(newSnapshot)
    }

    // MARK: - Permission (step 1)

    /// Checks the TCC "Screen & System Audio Recording" permission that
    /// Core Audio Process Taps require.
    ///
    /// `AudioHardwareCreateProcessTap` does NOT reliably trigger the TCC
    /// dialog by itself — so we query TCC explicitly with
    /// `CGPreflightScreenCaptureAccess` and, when access is missing, call
    /// `CGRequestScreenCaptureAccess` to make macOS show the dialog.
    ///
    /// Note: `CGRequestScreenCaptureAccess` only shows the dialog the first
    /// time; if the user denied it before, the dialog will not reappear and
    /// the permission must be granted manually in System Settings. Also,
    /// macOS caches the TCC status per running process — after granting,
    /// the app must be quit and relaunched.
    private func checkPermission() throws {
        // The usage description must be in the built Info.plist; without it
        // macOS never shows a dialog and denies the tap outright.
        // (Declared both in Info.plist and via INFOPLIST_KEY_*; accept either.)
        let hasUsageDescription =
            Bundle.main.object(forInfoDictionaryKey: "NSAudioCaptureUsageDescription") != nil ||
            Bundle.main.object(forInfoDictionaryKey: "NSScreenCaptureUsageDescription") != nil
        guard hasUsageDescription else {
            throw RelayError.permissionDenied
        }

        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            throw RelayError.permissionRequested
        }
    }

    // MARK: - Helpers

    private func nextPowerOfTwo(_ value: Int) -> Int {
        guard value > 1 else { return 2 }
        var power = 1
        while power < value {
            power <<= 1
        }
        return power
    }

    // MARK: - Deinit

    deinit {
        diagnosisTimer?.cancel()
        stopPropertyListeners()
        // Ensure direct playback is restored on deallocation (NFR-04).
        // teardownCaptureChain() destroys the aggregate device before the
        // tap (correct order per spec step 6) and calls
        // restoreDirectPlayback() internally on cleanup errors.
        tapController.teardownCaptureChain()
        let (bridge, _) = pipelineComponents()
        if let bridge {
            capture_bridge_destroy(bridge)
        }
    }
}
