import Foundation

/// A stable app identity shown in Settings, whether or not the app is running.
struct AppCatalogEntry: Identifiable, Hashable, Sendable {
    let bundleID: String
    let displayName: String
    let symbolName: String
    let isBrowser: Bool
    let isEnabledByDefault: Bool

    var id: String { bundleID }

    init(
        bundleID: String,
        displayName: String,
        symbolName: String,
        isBrowser: Bool,
        isEnabledByDefault: Bool = true
    ) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.symbolName = symbolName
        self.isBrowser = isBrowser
        self.isEnabledByDefault = isEnabledByDefault
    }
}

/// Curated apps for the first-install allowlist and the Settings app list.
enum AppCatalog {
    static let entries: [AppCatalogEntry] = [
        AppCatalogEntry(
            bundleID: "com.spotify.client",
            displayName: "Spotify",
            symbolName: "music.note",
            isBrowser: false
        ),
        AppCatalogEntry(
            // Public macOS listings use this ID. Verify the installed app's
            // bundle ID on the target Mac before distribution.
            bundleID: "com.amazon.aiv.AIVApp",
            displayName: "Prime Video",
            symbolName: "play.tv",
            isBrowser: false
        ),
        AppCatalogEntry(
            bundleID: "com.apple.Safari",
            displayName: "Safari",
            symbolName: "globe",
            isBrowser: true
        ),
        AppCatalogEntry(
            bundleID: "com.google.Chrome",
            displayName: "Chrome",
            symbolName: "globe",
            isBrowser: true
        ),
        AppCatalogEntry(
            bundleID: "org.mozilla.firefox",
            displayName: "Firefox",
            symbolName: "globe",
            isBrowser: true
        ),
        AppCatalogEntry(
            bundleID: "com.brave.Browser",
            displayName: "Brave",
            symbolName: "globe",
            isBrowser: true
        ),
    ]

    static var defaultEnabledBundleIDs: [String] {
        entries.filter { $0.isEnabledByDefault }.map { $0.bundleID }
    }
}
