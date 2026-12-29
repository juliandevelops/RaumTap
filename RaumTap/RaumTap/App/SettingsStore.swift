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
        static let diagnosticsEnabled = "diagnosticsEnabled"
        static let allowlistDefaultsVersion = "allowlistDefaultsVersion"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        migrateAllowlistDefaultsIfNeeded()
    }

    /// Distinguishes a new installation from a v0.1 store that predates the
    /// curated defaults. Existing explicit allowlists always win.
    private func migrateAllowlistDefaultsIfNeeded() {
        guard defaults.object(forKey: Keys.allowlistDefaultsVersion) == nil else { return }

        let legacyKeys = [
            Keys.selectedBundleID,
            Keys.selectedAppName,
            Keys.selectedOutputDeviceUID,
            Keys.followFrontmostApp,
            Keys.automaticRelay,
            Keys.launchAtLogin,
        ]
        let hasLegacySettings = legacyKeys.contains {
            defaults.object(forKey: $0) != nil
        }
        if hasLegacySettings && defaults.object(forKey: Keys.enabledAppBundleIDs) == nil {
            defaults.set(["com.spotify.client"], forKey: Keys.enabledAppBundleIDs)
        }
        defaults.set(1, forKey: Keys.allowlistDefaultsVersion)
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
    /// New installations use the curated catalog defaults. An existing stored
    /// allowlist is preserved so an update never enables apps behind the user's
    /// back. Matching is by bundle ID, not PID (PIDs change on every launch).
    var enabledAppBundleIDs: [String] {
        get {
            defaults.stringArray(forKey: Keys.enabledAppBundleIDs)
                ?? AppCatalog.defaultEnabledBundleIDs
        }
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

    // MARK: - Diagnostics

    /// Controls visibility of detailed diagnostics, not relay state or errors.
    /// The default preserves the diagnostic behavior of the vertical prototype.
    var diagnosticsEnabled: Bool {
        get {
            defaults.object(forKey: Keys.diagnosticsEnabled) == nil
                ? true
                : defaults.bool(forKey: Keys.diagnosticsEnabled)
        }
        set { defaults.set(newValue, forKey: Keys.diagnosticsEnabled) }
    }

    // MARK: - Output Device

    var selectedOutputDeviceUID: String? {
        get { defaults.string(forKey: Keys.selectedOutputDeviceUID) }
        set { defaults.set(newValue, forKey: Keys.selectedOutputDeviceUID) }
    }
}
