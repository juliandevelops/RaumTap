import Foundation
import AVFoundation
import CoreMedia
import CoreAudio

/// Wraps the `AVSampleBufferAudioRenderer` and
/// `AVSampleBufferRenderSynchronizer` for native stereo spatialization
/// per FR-05, FR-06, and implementation step 5.
///
/// The renderer receives:
/// - `allowedAudioSpatializationFormats = .monoAndStereo`
/// - `volume = 1`
/// - `audioOutputDeviceUniqueID` = UID of the selected output device
///
/// The native modes "Off", "Fixed", and "Head Tracked" are controlled
/// exclusively by macOS in the Sound menu (FR-06).
final class SpatialRenderer: @unchecked Sendable {

    let renderer: AVSampleBufferAudioRenderer
    let synchronizer: AVSampleBufferRenderSynchronizer

    /// Serial queue for `requestMediaDataWhenReady` callbacks.
    private let pumpQueue = DispatchQueue(label: "com.juliandevelops.RaumTap.renderer-pump")

    /// Called when the renderer needs more data.
    /// Should return a CMSampleBuffer or nil when no data is available.
    var sampleBufferProvider: (() -> CMSampleBuffer?)?

    /// Called when a renderer error occurs.
    var onError: ((Error) -> Void)?

    private var isStarted = false
    private let stateLock = NSLock()

    // Diagnostic counters (written from the pump queue, read from the
    // control queue — protected by a dedicated lock to avoid recursion
    // with stateLock, which start()/recover() already hold).
    private let diagLock = NSLock()
    private var _enqueuedCount: UInt64 = 0
    private var failureDelivered = false

    // Clock-start state (prebuffer before starting the synchronizer clock,
    // reference pattern: start rate only once ~40 ms of media is enqueued,
    // or after an 80 ms fallback so a silent source still starts the clock).
    private var _clockStarted = false
    private var _segmentStartTime: CMTime = .zero
    private var _enqueuedMediaSeconds: Double = 0
    private var _clockStartDeadline: DispatchTime?

    /// 4 ms timer pump — drives the renderer even if
    /// `requestMediaDataWhenReady` stops firing (pattern from the
    /// reference implementation).
    private var pumpTimer: DispatchSourceTimer?

    /// Diagnostic snapshot: enqueued buffer count, synchronizer playhead,
    /// and the renderer's own status/error (a `.failed` renderer accepts
    /// enqueues but outputs silence — this is how we detect it).
    var diagnostics: (enqueued: UInt64, playheadSeconds: Double, status: String, error: String?) {
        diagLock.lock()
        let enqueued = _enqueuedCount
        diagLock.unlock()
        let status: String
        switch renderer.status {
        case .unknown: status = "unknown"
        case .rendering: status = "rendering"
        case .failed: status = "failed"
        @unknown default: status = "unknown"
        }
        return (enqueued, CMTimeGetSeconds(synchronizer.currentTime()), status, renderer.error?.localizedDescription)
    }

    init() {
        self.renderer = AVSampleBufferAudioRenderer()
        self.synchronizer = AVSampleBufferRenderSynchronizer()

        // IMPORTANT: The renderer MUST be added to the synchronizer
        // before the first sample buffer is enqueued (Apple documentation, step 5.5).
        synchronizer.addRenderer(renderer)
        // We manage the rate start ourselves (after prebuffering), so do not
        // let the synchronizer delay it further.
        synchronizer.delaysRateChangeUntilHasSufficientMediaData = false
    }

    // MARK: - Configuration (FR-05)

    /// Configures the renderer for native stereo spatialization.
    ///
    /// - Parameter deviceUID: The UID of the output device (AirPods, Beats, …).
    func configure(deviceUID: String) {
        renderer.allowedAudioSpatializationFormats = .monoAndStereo
        renderer.volume = 1.0
        renderer.audioOutputDeviceUniqueID = deviceUID
        // Live PCM at rate 1 — no time-stretch needed (reference pattern).
        renderer.audioTimePitchAlgorithm = .varispeed
    }

    // MARK: - Playback Control

    /// Starts playback at rate 1 after pre-buffering what is available.
    ///
    /// The pump runs once synchronously BEFORE the synchronizer clock starts,
    /// and the clock is anchored via `setRate(_:time:atHostTime:)` so that
    /// media time zero coincides with "now". Without the anchor the
    /// synchronizer's timebase defaults to the host clock (large values),
    /// our 0-based PTS would be entirely "in the past", and the renderer
    /// would drop every buffer — silence despite a running stream.
    func start() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isStarted else { return }

        failureDelivered = false
        scheduleDataPump()
        startPumpTimer()
        // Do NOT start the clock yet — pump first and let maybeStartClock()
        // start it once enough media is enqueued (otherwise every buffer
        // would be enqueued "late" relative to the running playhead and get
        // dropped, producing silence).
        beginClockSegment(atMediaTime: .zero)
        pumpQueue.sync { pumpAvailableData() }
        isStarted = true
    }

    /// Stops playback and flushes the renderer.
    func stop() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard isStarted else { return }

        stopPumpTimer()
        synchronizer.setRate(0, time: .invalid)
        renderer.flush()
        diagLock.lock()
        _clockStarted = false
        diagLock.unlock()
        isStarted = false
    }

    /// Flushes the renderer and resets the timeline.
    /// Called on mode switches (step 7).
    func flush() {
        synchronizer.rate = 0.0
        renderer.flush()
    }

    /// Resumes playback after a flush: re-prebuffer, then restart the clock
    /// at the current playhead.
    func resume() {
        scheduleDataPump()
        startPumpTimer()
        let playhead = synchronizer.currentTime()
        beginClockSegment(atMediaTime: playhead.isValid ? playhead : .zero)
    }

    /// Recovers from a stalled renderer (e.g. after a spatial audio mode
    /// switch). Flushes all pending samples, reschedules the data pump,
    /// and resumes at rate 1. The caller is responsible for resetting the
    /// sample buffer timeline and ring buffer before calling this
    /// (spec step 7, review finding 7).
    func recover() {
        stateLock.lock()
        defer { stateLock.unlock() }

        failureDelivered = false
        let playhead = synchronizer.currentTime()
        let restartTime = playhead.isValid ? playhead : .zero
        synchronizer.setRate(0, time: restartTime)
        renderer.flush()
        scheduleDataPump()
        startPumpTimer()
        // The caller rebased the sample-buffer timeline to the playhead;
        // re-prebuffer, then restart the clock at the segment start.
        beginClockSegment(atMediaTime: restartTime)
        pumpQueue.sync { pumpAvailableData() }
        isStarted = true
    }

    /// Marks a new clock segment: the clock is (re)started by
    /// `maybeStartClock()` once enough media is enqueued.
    private func beginClockSegment(atMediaTime time: CMTime) {
        diagLock.lock()
        _clockStarted = false
        _segmentStartTime = time
        _enqueuedMediaSeconds = 0
        _clockStartDeadline = .now() + .milliseconds(80)
        diagLock.unlock()
    }

    /// Starts the synchronizer clock at the segment start once ~40 ms of media
    /// is enqueued (or after the 80 ms fallback deadline).
    private func maybeStartClock() {
        diagLock.lock()
        let alreadyStarted = _clockStarted
        let media = _enqueuedMediaSeconds
        let deadline = _clockStartDeadline
        let segment = _segmentStartTime
        var shouldStart = false
        if !alreadyStarted {
            let expired = deadline.map {
                DispatchTime.now().uptimeNanoseconds > $0.uptimeNanoseconds
            } ?? true
            if media >= 0.040 || expired {
                _clockStarted = true
                shouldStart = true
            }
        }
        diagLock.unlock()
        if shouldStart {
            synchronizer.setRate(1.0, time: segment)
        }
    }

    /// Underrun handling: freeze the clock at the current playhead and mark a
    /// new clock segment there, so resumed audio is enqueued with PTS at the
    /// frozen playhead instead of "late" values. The pump restarts the clock
    /// via maybeStartClock() once enough media is buffered again.
    func suspendTimeline() {
        let playhead = synchronizer.currentTime()
        let time = playhead.isValid ? playhead : .zero
        synchronizer.setRate(0, time: time)
        beginClockSegment(atMediaTime: time)
    }

    // MARK: - Data Pump

    /// Starts the 4 ms timer that drives `pumpAvailableData`.
    private func startPumpTimer() {
        stopPumpTimer()
        let timer = DispatchSource.makeTimerSource(queue: pumpQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(4), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.pumpAvailableData() }
        pumpTimer = timer
        timer.resume()
    }

    private func stopPumpTimer() {
        pumpTimer?.cancel()
        pumpTimer = nil
    }

    /// Registers the `requestMediaDataWhenReady` callback.
    private func scheduleDataPump() {
        renderer.requestMediaDataWhenReady(on: pumpQueue) { [weak self] in
            guard let self else { return }
            self.pumpAvailableData()
        }
    }

    /// Fills the renderer with available sample buffers.
    private func pumpAvailableData() {
        // A failed renderer still accepts enqueues but outputs silence —
        // surface it once instead of draining the ring buffer into the void.
        if renderer.status == .failed {
            if !failureDelivered {
                failureDelivered = true
                onError?(renderer.error ?? RelayError.rendererFailed("renderer status: failed"))
            }
            return
        }
        while renderer.isReadyForMoreMediaData {
            guard let provider = sampleBufferProvider,
                  let sampleBuffer = provider() else {
                // No data available — the callback will be invoked again
                // once the renderer is ready for more.
                break
            }
            // Statement form: compiles whether the SDK declares enqueue as
            // returning Bool (@discardableResult) or Void.
            renderer.enqueue(sampleBuffer)
            diagLock.lock()
            _enqueuedCount += 1
            _enqueuedMediaSeconds += CMTimeGetSeconds(CMSampleBufferGetDuration(sampleBuffer))
            diagLock.unlock()
        }
        maybeStartClock()
    }

    // MARK: - Diagnostics

    /// Resets the enqueued-buffer counter to zero. Clock and timeline
    /// state are not touched; safe to call while the pump is running.
    func resetDiagnostics() {
        diagLock.lock()
        _enqueuedCount = 0
        diagLock.unlock()
    }

    /// The current playback position of the synchronizer.
    var playheadTime: CMTime {
        synchronizer.currentTime()
    }

    /// Whether the renderer is currently playing.
    var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isStarted
    }
}
