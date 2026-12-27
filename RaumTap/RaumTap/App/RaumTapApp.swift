import SwiftUI
import AppKit

/// RaumTap — menu bar app (LSUIElement, no Dock icon) per FR-09.
///
/// Captures selected apps via a private Core Audio Process Tap,
/// controllably mutes their direct playback, and re-outputs the stereo
/// signal through AVSampleBufferAudioRenderer with native macOS spatialization.
@main
struct RaumTapApp: App {

    @State private var viewModel = MenuBarViewModel()

    var body: some Scene {
        // Menu bar extra (LSUIElement — no Dock icon, no main window).
        MenuBarExtra {
            MenuBarContentView(viewModel: viewModel)
        } label: {
            Label("RaumTap", systemImage: viewModel.statusIcon)
                .foregroundStyle(viewModel.statusColor)
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: - Menu Content

struct MenuBarContentView: View {
    @Bindable var viewModel: MenuBarViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection
            Divider()
            statusSection
            Divider()
            appSelectionSection
            outputDeviceSection
            Divider()
            controlSection
            Divider()
            diagnosisSection
            Divider()
            soundMenuHint
            Divider()
            launchAtLoginSection
            Divider()
            quitButton
        }
        .padding()
        .frame(width: 320)
        .onAppear {
            viewModel.refresh()
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack {
            Image(systemName: "waveform.circle.fill")
                .font(.title2)
                .foregroundStyle(.tint)
            VStack(alignment: .leading) {
                Text("RaumTap")
                    .font(.headline)
                Text("Spatial Audio Relay")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: { viewModel.refresh() }) {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(viewModel.isRefreshing)
        }
    }

    // MARK: - Status

    private var statusSection: some View {
        HStack {
            Image(systemName: viewModel.statusIcon)
                .foregroundStyle(viewModel.statusColor)
            Text("Status:")
                .foregroundStyle(.secondary)
            Text(viewModel.snapshot.state.displayName)
                .fontWeight(.medium)
            Spacer()
        }
    }

    // MARK: - App Selection (FR-02)

    private var appSelectionSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Source App")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle(isOn: $viewModel.followFrontmostApp) {
                Text("Follow active app")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .toggleStyle(.checkbox)

            Toggle(isOn: $viewModel.automaticRelay) {
                Text("Auto-start for enabled apps")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .toggleStyle(.checkbox)

            if viewModel.automaticRelay {
                let selectable = viewModel.availableProcesses.filter { $0.bundleID != nil }
                VStack(alignment: .leading, spacing: 2) {
                    if selectable.isEmpty {
                        Text("No apps found")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(selectable) { process in
                        Toggle(isOn: Binding(
                            get: { viewModel.isAppEnabled(process) },
                            set: { viewModel.setAppEnabled(process, $0) }
                        )) {
                            HStack(spacing: 4) {
                                Text(process.displayName)
                                if process.isRunningOutput {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .foregroundStyle(.green)
                                }
                            }
                            .font(.caption)
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                .padding(.leading, 12)
            }

            if viewModel.followFrontmostApp {
                Text(
                    viewModel.selectedProcess != nil
                        ? "Relay targets the frontmost app: \(viewModel.selectedProcess?.displayName ?? "")"
                        : "Frontmost app has no audio output — relay is idle"
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Menu {
                if viewModel.availableProcesses.isEmpty {
                    Text("No audio apps found")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.availableProcesses) { process in
                        Button(action: { viewModel.selectProcess(process) }) {
                            HStack {
                                Text(process.displayName)
                                if process.isRunningOutput {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .foregroundStyle(.green)
                                }
                                if process.id == viewModel.selectedProcess?.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            } label: {
                HStack {
                    Text(viewModel.selectedProcess?.displayName
                        ?? "Select app…")
                        .foregroundStyle(
                            viewModel.selectedProcess == nil ? .secondary : .primary
                        )
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption)
                }
                .padding(.vertical, 4)
            }
            .disabled(viewModel.followFrontmostApp)
        }
    }

    // MARK: - Output Device

    private var outputDeviceSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Output Device")
                .font(.caption)
                .foregroundStyle(.secondary)

            Menu {
                ForEach(viewModel.availableDevices) { device in
                    Button(action: { viewModel.selectDevice(device) }) {
                        HStack {
                            Text(device.name)
                            if device.isBluetooth {
                                Image(systemName: "airpods")
                            }
                            if device.id == viewModel.selectedDevice?.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack {
                    Text(viewModel.selectedDevice?.name
                        ?? "Select device…")
                        .foregroundStyle(
                            viewModel.selectedDevice == nil ? .secondary : .primary
                        )
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption)
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Controls

    private var controlSection: some View {
        HStack(spacing: 8) {
            Button(action: { viewModel.startRelay() }) {
                Label("Start", systemImage: "play.fill")
            }
            .disabled(!viewModel.canStart)
            .keyboardShortcut(.return)

            Button(action: { viewModel.stopRelay() }) {
                Label("Stop", systemImage: "stop.fill")
            }
            .disabled(!viewModel.canStop)
        }
        .buttonStyle(.bordered)
    }

    // MARK: - Diagnostics (FR-09)

    private var diagnosisSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Diagnostics")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: { viewModel.copyDiagnostics() }) {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }

            diagnosisRow(
                label: "Buffered",
                value: String(format: "%.0f ms", viewModel.snapshot.bufferedMilliseconds)
            )
            diagnosisRow(
                label: "Tap signal",
                value: viewModel.snapshot.tapHasSignal ? "yes" : "no",
                warning: viewModel.snapshot.state == .running && !viewModel.snapshot.tapHasSignal
            )
            diagnosisRow(
                label: "Tap peak",
                value: String(format: "%.3f", viewModel.snapshot.tapPeak),
                warning: viewModel.snapshot.state == .running && viewModel.snapshot.tapPeak < 0.001
            )
            diagnosisRow(
                label: "Media end",
                value: String(format: "%.2f s", viewModel.snapshot.mediaEndSeconds)
            )
            diagnosisRow(
                label: "Captured",
                value: "\(viewModel.snapshot.capturedFrames) frames"
            )
            diagnosisRow(
                label: "Enqueued",
                value: "\(viewModel.snapshot.enqueuedBuffers) buffers"
            )
            diagnosisRow(
                label: "Playhead",
                value: String(format: "%.2f s", viewModel.snapshot.playheadSeconds)
            )
            diagnosisRow(
                label: "Renderer",
                value: viewModel.snapshot.rendererStatus,
                warning: viewModel.snapshot.rendererStatus == "failed"
            )
            diagnosisRow(
                label: "Dropped",
                value: "\(viewModel.snapshot.droppedFrames) frames",
                warning: viewModel.snapshot.droppedFrames > 0
            )

            if let error = viewModel.snapshot.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
    }

    private func diagnosisRow(
        label: String,
        value: String,
        warning: Bool = false
    ) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .foregroundStyle(warning ? .orange : .primary)
                .monospacedDigit()
        }
        .font(.caption)
    }

    // MARK: - Sound Menu Hint

    private var soundMenuHint: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(
                "Control Spatial Audio in the macOS Sound menu",
                systemImage: "info.circle"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(
                "The modes “Off”, “Fixed”, and “Head Tracked” appear " +
                "in System Settings under Sound or in Control Center " +
                "once the relay is active and compatible AirPods or Beats " +
                "are connected."
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Launch at Login

    private var launchAtLoginSection: some View {
        Toggle(isOn: $viewModel.launchAtLogin) {
            Label("Launch at login", systemImage: "arrow.up.right.square")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .toggleStyle(.checkbox)
    }

    // MARK: - Quit

    private var quitButton: some View {
        Button(action: {
            // Stop the relay and wait for teardown to complete before
            // terminating. This ensures direct playback is restored
            // (NFR-04) — no fixed-delay race (review finding 5).
            viewModel.stopRelay {
                NSApplication.shared.terminate(nil)
            }
        }) {
            Label("Quit RaumTap", systemImage: "power")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
    }
}
