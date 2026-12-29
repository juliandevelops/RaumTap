import Foundation
import SwiftUI
import Combine
import AppKit
import CoreAudio
import ServiceManagement

/// Shared view model for the menu bar extra and the Settings window (FR-09).
///
/// Owns the single relay coordinator and exposes relay status, selections,
/// allowlist state, output devices, and diagnostics to both SwiftUI scenes.
@MainActor
@Observable
final class MenuBarViewModel {

    // MARK: - Observable State

    var snapshot: RelaySnapshot = .empty
    var availableProcesses: [AudioProcessInfo] = []
    var availableDevices: [AudioOutputDevice] = []
    var selectedProcess: AudioProcessInfo?
    var selectedDevice: AudioOutputDevice?
    var isRefreshing = false

    // Observable backing values keep Settings and the menu bar in sync.
    // SettingsStore remains the persistence layer.
    private var _followFrontmostApp = false
    private var _automaticRelay = true
    private var _diagnosticsEnabled = true
    private var _launchAtLogin = false
    private var _enabledAppBundleIDs: [String] = []

    /// When enabled, the relay targets the currently frontmost app
    /// automatically (opt-in; manual selection per FR-02 stays the default).
    var followFrontmostApp: Bool {
        get { _followFrontmostApp }
        set {
            _followFrontmostApp = newValue
            settings.followFrontmostApp = newValue
            if newValue { updateFrontmostTarget() }
        }
    }

    private var frontmostObserver: NSObjectProtocol?
    private var autoTimer: DispatchSourceTimer?

    /// Master switch for the automatic relay: when on, the relay starts by
    /// itself as soon as an allowlisted app (e.g. Spotify) plays.
    var automaticRelay: Bool {
        get { _automaticRelay }
        set {
            _automaticRelay = newValue
            settings.automaticRelay = newValue
        }
    }

    /// Shows detailed diagnostics in Settings when enabled. Relay state and
    /// errors remain available independently of this preference.
    var diagnosticsEnabled: Bool {
        get { _diagnosticsEnabled }
        set {
            _diagnosticsEnabled = newValue
            settings.diagnosticsEnabled = newValue
        }
    }

    /// Launch RaumTap at login via SMAppService (macOS 13+).
    var launchAtLogin: Bool {
        get { _launchAtLogin }
        set {
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
                settings.launchAtLogin = newValue
                _launchAtLogin = newValue
            } catch {
                // Revert the toggle if (un)registration failed.
                settings.launchAtLogin = !newValue
                _launchAtLogin = settings.launchAtLogin
            }
        }
    }

    // MARK: - Dependencies

    private let coordinator: RelayCoordinator
    private let discovery: ProcessDiscovery
    private let hardware: AudioHardwareClient
    let settings: SettingsStore

    // MARK: - Initialization

    init(
        coordinator: RelayCoordinator? = nil,
        discovery: ProcessDiscovery? = nil,
        hardware: AudioHardwareClient? = nil,
        settings: SettingsStore? = nil
    ) {
        // Construct dependencies in the (MainActor-isolated) init body.
        // Default-argument expressions would be evaluated in a nonisolated
        // context and produce #ActorIsolatedCall warnings.
        self.coordinator = coordinator ?? RelayCoordinator()
        self.discovery = discovery ?? ProcessDiscovery()
        self.hardware = hardware ?? .shared
        self.settings = settings ?? SettingsStore()
        self._followFrontmostApp = self.settings.followFrontmostApp
        self._automaticRelay = self.settings.automaticRelay
        self._diagnosticsEnabled = self.settings.diagnosticsEnabled
        self._launchAtLogin = self.settings.launchAtLogin
        self._enabledAppBundleIDs = self.settings.enabledAppBundleIDs

        // Subscribe to snapshot updates from the coordinator.
        self.coordinator.onSnapshotChange = { [weak self] newSnapshot in
            Task { @MainActor in
                self?.snapshot = newSnapshot
            }
        }

        restoreSelection()
        refresh()

        // Track app activations so follow mode can retarget the relay.
        frontmostObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleFrontmostAppChange() }
        }

        // Sync the login-item toggle with the actual SMAppService status.
        if SMAppService.mainApp.status == .enabled {
            self.settings.launchAtLogin = true
            self._launchAtLogin = true
        }

        // Poll once per second for automatic start/stop of the relay.
        autoTimer = DispatchSource.makeTimerSource(queue: .main)
        autoTimer?.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1))
        autoTimer?.setEventHandler { [weak self] in
            Task { @MainActor in self?.autoTick() }
        }
        autoTimer?.resume()
    }

    // No deinit: with SWIFT_DEFAULT_ACTOR_ISOLATION=MainActor the class is
    // main actor-isolated and deinit (nonisolated) may not touch
    // `frontmostObserver`. The view model lives for the whole app lifetime
    // and the observer closure captures self weakly, so no cleanup is needed.

    // MARK: - Actions

    /// Falls back to an explicitly enabled playing app when no manual
    /// selection exists. This keeps Start usable after the menu selection UI
    /// moved into the Settings allowlist.
    private var fallbackProcess: AudioProcessInfo? {
        availableProcesses.first { $0.isRunningOutput && isAppEnabled($0) }
    }

    /// Starts the relay with the current selection.
    func startRelay() {
        if selectedProcess == nil {
            selectedProcess = fallbackProcess
        }

        guard let process = selectedProcess,
              let device = selectedDevice else {
            snapshot = RelaySnapshot(
                state: .failed(.internalError("No enabled playing app or output device is available.")),
                selectedAppName: nil,
                outputDeviceName: nil,
                bufferedMilliseconds: 0,
                droppedFrames: 0,
                capturedFrames: 0,
                lastError: "No enabled playing app or output device is available.",
                tapHasSignal: false,
                enqueuedBuffers: 0,
                playheadSeconds: 0,
                rendererStatus: "unknown",
                rendererError: nil,
                tapPeak: 0,
                mediaEndSeconds: 0
            )
            return
        }

        // Persist selection (FR-02).
        if let bundleID = process.bundleID {
            settings.selectApp(bundleID: bundleID, name: process.displayName)
        }
        settings.selectedOutputDeviceUID = device.uid

        coordinator.start(process: process, outputDevice: device)
    }

    /// Stops the relay.
    ///
    /// - Parameter completion: Called on the main actor after teardown
    ///   completes and direct playback has been restored.
    func stopRelay(completion: (() -> Void)? = nil) {
        coordinator.stop {
            Task { @MainActor in
                completion?()
            }
        }
    }

    /// Refreshes the process and device lists.
    func refresh() {
        isRefreshing = true
        defer { isRefreshing = false }

        availableProcesses = discovery.discoverProcesses()
        availableDevices = hardware.outputDevices()

        // Restore selection if the app is still running.
        if let bundleID = settings.selectedBundleID {
            selectedProcess = availableProcesses.first {
                $0.bundleID == bundleID
            }
        }
        // In follow mode the frontmost app wins over the stored selection.
        if followFrontmostApp {
            selectedProcess = frontmostAppProcess(in: availableProcesses)
        }
        if let uid = settings.selectedOutputDeviceUID {
            selectedDevice = availableDevices.first { $0.uid == uid }
        } else {
            selectedDevice = availableDevices.first { $0.isDefaultOutput }
        }

        coordinator.refreshSnapshot()
    }

    /// Selects an app for the relay.
    func selectProcess(_ process: AudioProcessInfo) {
        selectedProcess = process
    }

    /// Selects and persists an output device.
    func selectDevice(_ device: AudioOutputDevice) {
        selectedDevice = device
        settings.selectedOutputDeviceUID = device.uid
    }

    // MARK: - Follow Frontmost App

    /// Reacts to app activations while follow mode is enabled.
    ///
    /// If the relay is running and the frontmost app changed, the relay is
    /// retargeted (start() tears down the old pipeline first). If the
    /// frontmost app has no audio process, the relay is stopped in a
    /// controlled manner so direct playback is restored (FR-07).
    private func handleFrontmostAppChange() {
        guard followFrontmostApp else { return }
        // Opening our own menu bar popover must not change the target.
        if isOwnAppFrontmost { return }

        let processes = discovery.discoverProcesses()
        availableProcesses = processes
        let target = frontmostAppProcess(in: processes)
        let previous = selectedProcess
        selectedProcess = target

        switch snapshot.state {
        case .running, .starting:
            if let target, target.stableID != previous?.stableID {
                startRelay()
            } else if target == nil {
                stopRelay()
            }
        default:
            break
        }
    }

    /// Updates the selection to the current frontmost app (follow mode).
    func updateFrontmostTarget() {
        let processes = discovery.discoverProcesses()
        availableProcesses = processes
        selectedProcess = frontmostAppProcess(in: processes)
    }

    private var isOwnAppFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            == Bundle.main.bundleIdentifier
    }

    /// The audio process of the current frontmost app, if it has one.
    private func frontmostAppProcess(
        in processes: [AudioProcessInfo]
    ) -> AudioProcessInfo? {
        guard !isOwnAppFrontmost,
              let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        else { return nil }
        return discovery.matchingProcess(forAppBundleID: bundleID, in: processes)
    }

    // MARK: - Automatic Relay (allowlist)

    /// Whether the app is on the auto-relay allowlist (matched by base
    /// bundle ID, so helpers are covered too).
    func isAppEnabled(_ process: AudioProcessInfo) -> Bool {
        guard let bundleID = process.bundleID else { return false }
        return isAppEnabled(bundleID: bundleID)
    }

    /// Allows Settings to toggle curated apps that are not currently running.
    func isAppEnabled(bundleID: String) -> Bool {
        let base = discovery.baseBundleID(for: bundleID)
        return _enabledAppBundleIDs.contains(base)
    }

    /// Adds/removes the app from the auto-relay allowlist (stores base bundle ID).
    func setAppEnabled(_ process: AudioProcessInfo, _ enabled: Bool) {
        guard let bundleID = process.bundleID else { return }
        setAppEnabled(bundleID: bundleID, enabled)
    }

    /// Adds/removes a curated or running app by its stable bundle ID.
    func setAppEnabled(bundleID: String, _ enabled: Bool) {
        let base = discovery.baseBundleID(for: bundleID)
        var list = _enabledAppBundleIDs
        if enabled {
            if !list.contains(base) { list.append(base) }
        } else {
            list.removeAll { $0 == base }
        }
        _enabledAppBundleIDs = list
        settings.enabledAppBundleIDs = list
    }

    func isAppRunning(bundleID: String) -> Bool {
        !matchingProcesses(bundleID: bundleID).isEmpty
    }

    func isAppPlaying(bundleID: String) -> Bool {
        matchingProcesses(bundleID: bundleID).contains { $0.isRunningOutput }
    }

    /// Running audio processes that are not already represented by the catalog.
    var uncataloguedProcesses: [AudioProcessInfo] {
        let catalogIDs = Set(AppCatalog.entries.map { $0.bundleID })
        return availableProcesses.filter { process in
            guard let bundleID = process.bundleID else { return false }
            return !catalogIDs.contains(discovery.baseBundleID(for: bundleID))
        }
    }

    private func matchingProcesses(bundleID: String) -> [AudioProcessInfo] {
        let base = discovery.baseBundleID(for: bundleID)
        return availableProcesses.filter { process in
            guard let processBundleID = process.bundleID else { return false }
            return discovery.baseBundleID(for: processBundleID) == base
        }
    }

    /// Periodic check (1 s): refresh process visibility for Settings and
    /// auto-start the relay when an allowlisted app starts playing. Stop when
    /// the source process disappears (app quit). Follow-frontmost mode handles
    /// retargeting itself.
    private func autoTick() {
        let processes = discovery.discoverProcesses()
        availableProcesses = processes

        guard automaticRelay, !followFrontmostApp else { return }

        let enabledPlaying = processes.filter { process in
            process.isRunningOutput && isAppEnabled(process)
        }

        switch snapshot.state {
        case .idle:
            // Auto-start as soon as an enabled app plays (e.g. Spotify).
            if let target = enabledPlaying.first {
                selectedProcess = target
                startRelay()
            }
        case .running, .starting:
            // Stop when the source process is gone (app terminated).
            // Pausing keeps the relay alive — the tap simply delivers no
            // data while paused.
            if let current = selectedProcess,
               !processes.contains(where: { $0.id == current.id }) {
                stopRelay()
            }
        default:
            break
        }
    }

    // MARK: - Diagnostics Export

    /// Resets the diagnostic counters to zero (display only; the running
    /// pipeline is not affected).
    func resetDiagnostics() {
        coordinator.resetDiagnostics()
    }

    /// Copies a formatted, plain-text snapshot of the current diagnostics
    /// to the pasteboard (for bug reports).
    func copyDiagnostics() {
        let s = snapshot
        let text = """
        RaumTap diagnostics
        State: \(s.state.displayName)
        Source: \(s.selectedAppName ?? "-")
        Output: \(s.outputDeviceName ?? "-")
        Buffered: \(String(format: "%.0f", s.bufferedMilliseconds)) ms
        Tap signal: \(s.tapHasSignal ? "yes" : "no")
        Captured: \(s.capturedFrames) frames
        Enqueued: \(s.enqueuedBuffers) buffers
        Playhead: \(String(format: "%.2f", s.playheadSeconds)) s
        Renderer: \(s.rendererStatus)\(s.rendererError.map { " (\($0))" } ?? "")
        Tap peak: \(String(format: "%.3f", s.tapPeak))
        Media end: \(String(format: "%.2f", s.mediaEndSeconds)) s
        Dropped: \(s.droppedFrames) frames
        Error: \(s.lastError ?? "none")
        """
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: - Restoration

    private func restoreSelection() {
        if let bundleID = settings.selectedBundleID {
            selectedProcess = discovery.process(matching: bundleID)
        }
        let devices = hardware.outputDevices()
        if let uid = settings.selectedOutputDeviceUID {
            selectedDevice = devices.first { $0.uid == uid }
        } else {
            selectedDevice = devices.first { $0.isDefaultOutput }
        }
    }

    // MARK: - Display Helpers

    var statusIcon: String {
        switch snapshot.state {
        case .idle: return "circle"
        case .starting: return "hourglass"
        case .running: return "waveform.circle.fill"
        case .stopping: return "stop.circle"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    var statusColor: Color {
        switch snapshot.state {
        case .idle: return .secondary
        case .starting: return .orange
        case .running: return .green
        case .stopping: return .orange
        case .failed: return .red
        }
    }

    var canStart: Bool {
        (selectedProcess != nil || fallbackProcess != nil) && selectedDevice != nil &&
            !snapshot.state.isActive && !isTransitioning
    }

    var canStop: Bool {
        switch snapshot.state {
        case .starting, .running:
            return true
        case .idle, .stopping, .failed:
            return false
        }
    }

    private var isTransitioning: Bool {
        switch snapshot.state {
        case .starting, .stopping:
            return true
        case .idle, .running, .failed:
            return false
        }
    }
}
