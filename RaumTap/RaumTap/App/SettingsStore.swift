import Foundation

/// Persists user settings locally (FR-02).
/// App selection is stored in UserDefaults — no cloud, no telemetry.
final class SettingsStore: @unchecked Sendable {

    private let defaults: UserDefaults

    private enum Keys {
        static let selectedBundleID = "selectedAppBundleID"
        static let selectedAppName = "selectedAppName"
        static let selectedOutputDeviceUID = "selectedOutputDeviceUID"
        static let followFrontmostApp = "followFrontmostApp"
        static let enabledAppBundleIDs = "enabledAppBundleIDs"
        static let automaticRelay = "automaticRelay"
        static let launchAtLogin = "launchAtLogin"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: - App Selection (FR-02)

    var selectedBundleID: String? {
        get { defaults.string(forKey: Keys.selectedBundleID) }
        set { defaults.set(newValue, forKey: Keys.selectedBundleID) }
    }

    var selectedAppName: String? {
        get { defaults.string(forKey: Keys.selectedAppName) }
        set { defaults.set(newValue, forKey: Keys.selectedAppName) }
    }

    func selectApp(bundleID: String, name: String) {
        selectedBundleID = bundleID
        selectedAppName = name
    }

    func clearAppSelection() {
        selectedBundleID = nil
        selectedAppName = nil
    }

    // MARK: - Follow Frontmost App

    /// When enabled, the relay targets the currently frontmost app
    /// automatically instead of a manually picked app (opt-in; the manual
    /// selection per FR-02 remains the default).
    var followFrontmostApp: Bool {
        get { defaults.bool(forKey: Keys.followFrontmostApp) }
        set { defaults.set(newValue, forKey: Keys.followFrontmostApp) }
    }

    // MARK: - Automatic Relay Allowlist

    /// Base bundle IDs of apps that are relayed automatically when they play.
    /// Defaults to Spotify only — call apps etc. are never intercepted unless
    /// explicitly added here. Matching is by bundle ID, not PID (PIDs change
    /// on every launch; bundle IDs are stable).
    var enabledAppBundleIDs: [String] {
        get { defaults.stringArray(forKey: Keys.enabledAppBundleIDs) ?? ["com.spotify.client"] }
        set { defaults.set(newValue, forKey: Keys.enabledAppBundleIDs) }
    }

    /// When enabled, the relay starts automatically as soon as an
    /// allowlisted app plays, and stops when its process disappears.
    /// Manual Start/Stop remains available for debugging.
    var automaticRelay: Bool {
        get {
            defaults.object(forKey: Keys.automaticRelay) == nil
                ? true
                : defaults.bool(forKey: Keys.automaticRelay)
        }
        set { defaults.set(newValue, forKey: Keys.automaticRelay) }
    }

    // MARK: - Launch at Login

    var launchAtLogin: Bool {
        get { defaults.bool(forKey: Keys.launchAtLogin) }
        set { defaults.set(newValue, forKey: Keys.launchAtLogin) }
    }

    // MARK: - Output Device

    var selectedOutputDeviceUID: String? {
        get { defaults.string(forKey: Keys.selectedOutputDeviceUID) }
        set { defaults.set(newValue, forKey: Keys.selectedOutputDeviceUID) }
    }
}
