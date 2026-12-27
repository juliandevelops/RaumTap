import Foundation
import AppKit
import CoreAudio

/// Discovers running audio processes and matches helper processes
/// to their parent apps (FR-01).
final class ProcessDiscovery: Sendable {

    private let hardware: AudioHardwareClient

    init(hardware: AudioHardwareClient? = nil) {
        self.hardware = hardware ?? .shared
    }

    // MARK: - Public API

    /// All running audio processes, excluding this app's own process,
    /// with helpers matched to their parent apps.
    func discoverProcesses() -> [AudioProcessInfo] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let objectIDs = hardware.runningProcessObjectIDs()

        var processes: [AudioProcessInfo] = []

        for objectID in objectIDs {
            guard let pid = hardware.processPID(objectID) else { continue }
            let bundleID = hardware.processBundleID(objectID)
            let isRunning = hardware.processIsRunningOutput(objectID)
            let deviceIDs = hardware.processDeviceIDs(objectID)
            let isOwn = pid == ownPID

            let name = displayName(for: pid, bundleID: bundleID)

            processes.append(AudioProcessInfo(
                id: objectID,
                pid: pid,
                bundleID: bundleID,
                displayName: name,
                isRunningOutput: isRunning,
                deviceIDs: deviceIDs,
                isOwnProcess: isOwn
            ))
        }

        // Exclude own process (FR-01).
        processes.removeAll { $0.isOwnProcess }

        // Match helper processes to parent apps.
        return mergeHelpers(into: processes)
    }

    /// Only processes currently outputting audio.
    func playingProcesses() -> [AudioProcessInfo] {
        discoverProcesses().filter { $0.isRunningOutput }
    }

    /// Finds the process for a given bundle ID.
    func process(matching bundleID: String) -> AudioProcessInfo? {
        discoverProcesses().first { $0.bundleID == bundleID }
    }

    /// Finds the audio process belonging to an app bundle ID.
    ///
    /// An exact bundle ID match wins; otherwise the base bundle ID is
    /// compared, so a frontmost app (e.g. "com.google.Chrome") also matches
    /// a playing helper process ("com.google.Chrome.helper").
    /// Processes without a bundle ID never match.
    func matchingProcess(
        forAppBundleID bundleID: String,
        in processes: [AudioProcessInfo]
    ) -> AudioProcessInfo? {
        if let exact = processes.first(where: { $0.bundleID == bundleID }) {
            return exact
        }
        let base = baseBundleID(for: bundleID)
        return processes.first { baseBundleID(for: $0.bundleID) == base }
    }

    // MARK: - Helper Matching

    /// Matches helper processes (e.g. Chrome Helper, Spotify Helper) to their parent app.
    ///
    /// Browsers and Electron apps often spawn multiple processes with derived
    /// bundle IDs like "com.google.Chrome.helper" or "com.spotify.client.helper".
    /// These are grouped under the parent bundle ID here.
    func mergeHelpers(into processes: [AudioProcessInfo]) -> [AudioProcessInfo] {
        // Group by base bundle ID (without helper suffix).
        var groups: [String: [AudioProcessInfo]] = [:]

        for process in processes {
            let baseID = baseBundleID(for: process.bundleID)
            groups[baseID, default: []].append(process)
        }

        var merged: [AudioProcessInfo] = []

        for (baseID, group) in groups {
            if group.count == 1 {
                merged.append(group[0])
                continue
            }

            // Select the primary process: prefer the one outputting audio,
            // then the one with the shortest bundle ID (without helper suffix).
            let sorted = group.sorted { a, b in
                if a.isRunningOutput != b.isRunningOutput {
                    return a.isRunningOutput
                }
                let aLen = a.bundleID?.count ?? Int.max
                let bLen = b.bundleID?.count ?? Int.max
                return aLen < bLen
            }

            guard let primary = sorted.first else { continue }

            // If multiple processes are outputting audio, keep them separate
            // but associated via the base bundle ID.
            let allPlaying = group.filter { $0.isRunningOutput }
            if allPlaying.count > 1 {
                merged.append(contentsOf: allPlaying)
            } else {
                merged.append(normalizedEntry(primary: primary, baseID: baseID, group: group))
            }
        }

        return merged.sorted { $0.displayName < $1.displayName }
    }

    /// Builds the app-level entry for a helper group.
    ///
    /// When the audio output moves to a helper process (e.g. Spotify's
    /// "com.spotify.client.helper" while playing), the tap must target the
    /// helper's process object, but the entry must keep the app's identity
    /// (base bundle ID and main-app display name). Otherwise the app would
    /// "disappear" from selection as soon as it starts playing, and
    /// bundle-ID-based restore/allowlist matching would break.
    private func normalizedEntry(
        primary: AudioProcessInfo,
        baseID: String,
        group: [AudioProcessInfo]
    ) -> AudioProcessInfo {
        guard primary.bundleID != baseID else { return primary }
        let main = group.min {
            ($0.bundleID?.count ?? Int.max) < ($1.bundleID?.count ?? Int.max)
        }
        return AudioProcessInfo(
            id: primary.id,
            pid: primary.pid,
            bundleID: baseID,
            displayName: main?.displayName ?? primary.displayName,
            isRunningOutput: primary.isRunningOutput,
            deviceIDs: primary.deviceIDs,
            isOwnProcess: primary.isOwnProcess
        )
    }

    /// Extracts the base bundle ID without common helper suffixes.
    func baseBundleID(for bundleID: String?) -> String {
        guard let bundleID else { return UUID().uuidString }

        let helperSuffixes = [
            ".helper", ".Helper", ".renderer", ".Renderer",
            ".gpu", ".GPU", ".plugin", ".Plugin",
            ".crashpad", ".Crashes", ".watchdog"
        ]

        for suffix in helperSuffixes {
            if bundleID.hasSuffix(suffix) {
                return String(bundleID.dropLast(suffix.count))
            }
        }
        return bundleID
    }

    // MARK: - Display Name

    private func displayName(for pid: pid_t, bundleID: String?) -> String {
        // Try to resolve the name via NSRunningApplication.
        if let app = NSRunningApplication(processIdentifier: pid) {
            if let name = app.localizedName, !name.isEmpty {
                return name
            }
            if let bundleID, let bundle = Bundle(identifier: bundleID) {
                if let name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String {
                    return name
                }
            }
        }

        // Fallback: bundle ID or PID.
        if let bundleID {
            // Last component of the bundle ID as a readable name.
            let components = bundleID.split(separator: ".")
            if let last = components.last {
                return last.capitalized
            }
            return bundleID
        }
        return "PID \(pid)"
    }
}
