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
            Image("MenuBarIcon")
                .foregroundStyle(viewModel.statusColor)
                .accessibilityLabel("RaumTap")
                .accessibilityValue(viewModel.snapshot.state.displayName)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(viewModel: viewModel)
        }
    }
}
