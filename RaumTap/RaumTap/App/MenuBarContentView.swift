import SwiftUI
import AppKit

/// Compact native status and control surface for the menu bar extra.
struct MenuBarContentView: View {
    @Environment(\.openSettings) private var openSettings
    @Bindable var viewModel: MenuBarViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection
            Divider()
            detailsSection
            if let error = viewModel.snapshot.lastError, !error.isEmpty {
                errorSection(error)
            }
            primaryButton
            Divider()
            footerSection
        }
        .padding(16)
        .frame(width: 300)
        .onAppear {
            viewModel.refresh()
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 10) {
            Image("MenuBarIcon")
                .resizable()
                .scaledToFit()
                .frame(width: 32, height: 32)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("RaumTap")
                    .font(.headline)
                Text(viewModel.snapshot.state.displayName)
                    .font(.caption)
                    .foregroundStyle(viewModel.statusColor)
            }
            Spacer()
            Image(systemName: viewModel.statusIcon)
                .font(.title3)
                .foregroundStyle(viewModel.statusColor)
        }
    }

    // MARK: - Details

    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            detailRow(
                icon: "app.dashed",
                label: "Source",
                value: sourceName
            )
            detailRow(
                icon: "speaker.wave.2",
                label: "Output",
                value: outputName
            )
        }
    }

    private func detailRow(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.subheadline)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer()
        }
    }

    private func errorSection(_ error: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Primary action

    private var primaryButton: some View {
        Button(action: performPrimaryAction) {
            Label(primaryTitle, systemImage: primaryIcon)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .frame(maxWidth: .infinity)
        .disabled(primaryDisabled)
        .keyboardShortcut(.return)
    }

    private func performPrimaryAction() {
        if viewModel.canStop {
            viewModel.stopRelay()
        } else if viewModel.canStart {
            viewModel.startRelay()
        }
    }

    private var showsStopAction: Bool {
        switch viewModel.snapshot.state {
        case .starting, .running, .stopping:
            return true
        case .idle, .failed:
            return false
        }
    }

    private var isStopping: Bool {
        if case .stopping = viewModel.snapshot.state {
            return true
        }
        return false
    }

    private var primaryTitle: String {
        if isStopping {
            return "Stopping…"
        }
        return showsStopAction ? "Stop Relay" : "Start Relay"
    }

    private var primaryIcon: String {
        if isStopping {
            return "stop.circle"
        }
        return showsStopAction ? "stop.fill" : "play.fill"
    }

    private var primaryDisabled: Bool {
        if isStopping {
            return true
        }
        return showsStopAction ? !viewModel.canStop : !viewModel.canStart
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack {
            Button(action: openSettingsFromMenu) {
                Label("Settings", systemImage: "gear")
            }
            .keyboardShortcut(",", modifiers: .command)
            Spacer()
            Button(action: quit) {
                Label("Quit", systemImage: "power")
            }
        }
        .buttonStyle(.borderless)
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func openSettingsFromMenu() {
        NSApplication.shared.activate()
        openSettings()
    }

    private func quit() {
        // Wait for teardown so direct playback is restored before termination
        // (NFR-04), rather than racing cleanup with a fixed delay.
        viewModel.stopRelay {
            NSApplication.shared.terminate(nil)
        }
    }

    // MARK: - Display values

    private var sourceName: String {
        if viewModel.snapshot.state.isActive,
           let activeName = viewModel.snapshot.selectedAppName {
            return activeName
        }
        return viewModel.selectedProcess?.displayName
            ?? viewModel.snapshot.selectedAppName
            ?? "No app selected"
    }

    private var outputName: String {
        if viewModel.snapshot.state.isActive,
           let activeName = viewModel.snapshot.outputDeviceName {
            return activeName
        }
        return viewModel.selectedDevice?.name
            ?? viewModel.snapshot.outputDeviceName
            ?? "No output selected"
    }
}
