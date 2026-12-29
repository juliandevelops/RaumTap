import Foundation
import SwiftUI

/// Native macOS Settings scene shared with the menu bar extra.
struct SettingsView: View {
    @Bindable var viewModel: MenuBarViewModel

    var body: some View {
        TabView {
            GeneralSettingsView(viewModel: viewModel)
                .tabItem { Label("General", systemImage: "gear") }
            AppsSettingsView(viewModel: viewModel)
                .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
            OutputSettingsView(viewModel: viewModel)
                .tabItem { Label("Output", systemImage: "speaker.wave.2") }
            DiagnosticsSettingsView(viewModel: viewModel)
                .tabItem { Label("Diagnostics", systemImage: "waveform.path.ecg") }
        }
        .frame(minWidth: 640, minHeight: 440)
        .onAppear {
            viewModel.refresh()
        }
    }
}

// MARK: - General

struct GeneralSettingsView: View {
    @Bindable var viewModel: MenuBarViewModel

    var body: some View {
        Form {
            Section {
                Toggle("Automatically relay enabled apps", isOn: $viewModel.automaticRelay)
                Toggle("Follow active app", isOn: $viewModel.followFrontmostApp)
                Text(
                    "Follow active app is an opt-in advanced mode and can target any " +
                    "frontmost audio app. Leave it off to limit automatic capture to the allowlist."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                Text("Stopping the relay restores the source app's direct playback.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Relay")
            }

            Section {
                Toggle("Launch at login", isOn: $viewModel.launchAtLogin)
            } header: {
                Text("Startup")
            }

            Section {
                Text(
                    "When the relay is active and compatible AirPods or Beats are connected, " +
                    "macOS provides Off, Fixed, and Head Tracked in the Sound menu or Control Center."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } header: {
                Text("Spatial Audio")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Apps

struct AppsSettingsView: View {
    @Bindable var viewModel: MenuBarViewModel

    var body: some View {
        Form {
            Section {
                ForEach(AppCatalog.entries) { app in
                    AppToggleRow(
                        title: app.displayName,
                        subtitle: statusText(for: app),
                        symbolName: app.symbolName,
                        isOn: Binding(
                            get: { viewModel.isAppEnabled(bundleID: app.bundleID) },
                            set: { viewModel.setAppEnabled(bundleID: app.bundleID, $0) }
                        )
                    )
                }
            } header: {
                Text("Allowed apps")
            } footer: {
                Text(
                    "Enabled apps are relayed automatically when they play. Browser capture " +
                    "can include video calls and other browser audio; disable a browser if you " +
                    "do not want that behavior. Only one source is active at a time."
                )
            }

            Section {
                if viewModel.uncataloguedProcesses.isEmpty {
                    Text("No additional audio apps found")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.uncataloguedProcesses) { process in
                        if let bundleID = process.bundleID {
                            AppToggleRow(
                                title: process.displayName,
                                subtitle: process.isRunningOutput ? "Playing now" : "Running",
                                symbolName: "app.dashed",
                                isOn: Binding(
                                    get: { viewModel.isAppEnabled(bundleID: bundleID) },
                                    set: { viewModel.setAppEnabled(bundleID: bundleID, $0) }
                                )
                            )
                        }
                    }
                }
            } header: {
                Text("Other running audio apps")
            }
        }
        .formStyle(.grouped)
    }

    private func statusText(for app: AppCatalogEntry) -> String {
        if viewModel.isAppPlaying(bundleID: app.bundleID) {
            return "Playing now"
        }
        if viewModel.isAppRunning(bundleID: app.bundleID) {
            return "Running"
        }
        return app.isBrowser ? "Browser" : "Not running"
    }
}

struct AppToggleRow: View {
    let title: String
    let subtitle: String
    let symbolName: String
    let isOn: Binding<Bool>

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbolName)
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .accessibilityLabel(title)
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Output

struct OutputSettingsView: View {
    @Bindable var viewModel: MenuBarViewModel

    var body: some View {
        Form {
            Section {
                if viewModel.availableDevices.isEmpty {
                    Text("No output devices found")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.availableDevices) { device in
                        Button(action: { viewModel.selectDevice(device) }) {
                            HStack(spacing: 12) {
                                Image(systemName: device.isBluetooth ? "airpods" : "speaker.wave.2")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.name)
                                    Text(deviceDetail(for: device))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if device.id == viewModel.selectedDevice?.id {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            } header: {
                Text("Output device")
            } footer: {
                Text("The selection is saved locally and applies to the next relay start.")
            }

            Section {
                Button("Refresh devices", action: { viewModel.refresh() })
            }
        }
        .formStyle(.grouped)
    }

    private func deviceDetail(for device: AudioOutputDevice) -> String {
        let rate = String(format: "%.0f Hz", device.sampleRate)
        return device.isDefaultOutput ? "\(rate) · Default" : rate
    }
}

// MARK: - Diagnostics

struct DiagnosticsSettingsView: View {
    @Bindable var viewModel: MenuBarViewModel

    var body: some View {
        Form {
            Section {
                Toggle("Show detailed diagnostics", isOn: $viewModel.diagnosticsEnabled)
            } footer: {
                Text(
                    "When off, detailed counters are hidden. Relay state and errors remain " +
                    "visible. No audio samples are included in diagnostics."
                )
            }

            if viewModel.diagnosticsEnabled {
                Section {
                    DiagnosticsRow(
                        label: "Buffered",
                        value: String(format: "%.0f ms", viewModel.snapshot.bufferedMilliseconds)
                    )
                    DiagnosticsRow(
                        label: "Tap signal",
                        value: viewModel.snapshot.tapHasSignal ? "yes" : "no",
                        warning: viewModel.snapshot.state == .running && !viewModel.snapshot.tapHasSignal
                    )
                    DiagnosticsRow(
                        label: "Tap peak",
                        value: String(format: "%.3f", viewModel.snapshot.tapPeak),
                        warning: viewModel.snapshot.state == .running && viewModel.snapshot.tapPeak < 0.001
                    )
                    DiagnosticsRow(
                        label: "Media end",
                        value: String(format: "%.2f s", viewModel.snapshot.mediaEndSeconds)
                    )
                    DiagnosticsRow(
                        label: "Captured",
                        value: "\(CompactCountFormatter.string(for: viewModel.snapshot.capturedFrames)) frames",
                        exactValue: "\(viewModel.snapshot.capturedFrames) frames"
                    )
                    DiagnosticsRow(
                        label: "Enqueued",
                        value: "\(CompactCountFormatter.string(for: viewModel.snapshot.enqueuedBuffers)) buffers",
                        exactValue: "\(viewModel.snapshot.enqueuedBuffers) buffers"
                    )
                    DiagnosticsRow(
                        label: "Playhead",
                        value: String(format: "%.2f s", viewModel.snapshot.playheadSeconds)
                    )
                    DiagnosticsRow(
                        label: "Renderer",
                        value: viewModel.snapshot.rendererStatus,
                        warning: viewModel.snapshot.rendererStatus == "failed"
                    )
                    DiagnosticsRow(
                        label: "Dropped",
                        value: "\(CompactCountFormatter.string(for: viewModel.snapshot.droppedFrames)) frames",
                        warning: viewModel.snapshot.droppedFrames > 0,
                        exactValue: "\(viewModel.snapshot.droppedFrames) frames"
                    )
                } header: {
                    Text("Relay diagnostics")
                }

                Section {
                    HStack {
                        Button("Copy diagnostics", action: { viewModel.copyDiagnostics() })
                        Button("Reset counters", action: { viewModel.resetDiagnostics() })
                    }
                }
            }

            if let error = viewModel.snapshot.lastError {
                Section {
                    Text(error)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                } header: {
                    Text("Last error")
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct DiagnosticsRow: View {
    let label: String
    let value: String
    let warning: Bool
    /// Exact value shown as a hover tooltip when the display value is
    /// compacted (e.g. "10.6k" -> "10568 frames").
    let exactValue: String?

    init(
        label: String,
        value: String,
        warning: Bool = false,
        exactValue: String? = nil
    ) {
        self.label = label
        self.value = value
        self.warning = warning
        self.exactValue = exactValue
    }

    var body: some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            valueText
        }
        .font(.caption)
    }

    @ViewBuilder
    private var valueText: some View {
        let text = Text(value)
            .foregroundStyle(warning ? .orange : .primary)
            .monospacedDigit()
        if let exactValue {
            text.help(exactValue)
        } else {
            text
        }
    }
}
