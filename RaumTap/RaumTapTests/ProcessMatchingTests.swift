import Testing
import Foundation
import CoreAudio
@testable import RaumTap

/// Tests for process matching per spec section 12 (unit tests).
/// Covers: main app, helpers, missing bundle ID, own process.
struct ProcessMatchingTests {

    let discovery = ProcessDiscovery()

    // MARK: - Base Bundle ID Extraction

    @Test func baseBundleIDWithoutHelper() {
        #expect(discovery.baseBundleID(for: "com.spotify.client") == "com.spotify.client")
        #expect(discovery.baseBundleID(for: "com.google.Chrome") == "com.google.Chrome")
        #expect(discovery.baseBundleID(for: "org.videolan.vlc") == "org.videolan.vlc")
    }

    @Test func baseBundleIDStripsHelperSuffix() {
        #expect(
            discovery.baseBundleID(for: "com.google.Chrome.helper") == "com.google.Chrome"
        )
        #expect(
            discovery.baseBundleID(for: "com.google.Chrome.Helper") == "com.google.Chrome"
        )
        #expect(
            discovery.baseBundleID(for: "com.spotify.client.helper") == "com.spotify.client"
        )
        #expect(
            discovery.baseBundleID(for: "com.apple.Safari.renderer") == "com.apple.Safari"
        )
        #expect(
            discovery.baseBundleID(for: "com.github.Electron.gpu") == "com.github.Electron"
        )
        #expect(
            discovery.baseBundleID(for: "com.example.app.plugin") == "com.example.app"
        )
    }

    @Test func baseBundleIDWithNilReturnsUniqueID() {
        let id1 = discovery.baseBundleID(for: nil)
        let id2 = discovery.baseBundleID(for: nil)
        // Nil bundle IDs each get a unique ID
        // so they are not incorrectly grouped.
        #expect(id1 != id2)
    }

    // MARK: - Helper Merging

    @Test func singleProcessIsNotMerged() {
        let process = makeProcess(
            bundleID: "com.spotify.client",
            pid: 100,
            isRunning: true
        )
        let result = discovery.mergeHelpers(into: [process])
        #expect(result.count == 1)
        #expect(result[0].bundleID == "com.spotify.client")
    }

    @Test func helperIsMergedIntoMainApp() {
        let main = makeProcess(
            bundleID: "com.google.Chrome",
            pid: 100,
            isRunning: true
        )
        let helper = makeProcess(
            bundleID: "com.google.Chrome.helper",
            pid: 101,
            isRunning: false
        )

        let result = discovery.mergeHelpers(into: [main, helper])

        // Only the main process (with audio) remains.
        #expect(result.count == 1)
        #expect(result[0].bundleID == "com.google.Chrome")
        #expect(result[0].isRunningOutput == true)
    }

    @Test func playingHelperIsKeptSeparate() {
        let main = makeProcess(
            bundleID: "com.google.Chrome",
            pid: 100,
            isRunning: true
        )
        let playingHelper = makeProcess(
            bundleID: "com.google.Chrome.helper",
            pid: 101,
            isRunning: true
        )

        let result = discovery.mergeHelpers(into: [main, playingHelper])

        // Both are outputting audio — both remain separately visible.
        #expect(result.count == 2)
    }

    @Test func nonPlayingHelperIsDropped() {
        let main = makeProcess(
            bundleID: "com.spotify.client",
            pid: 200,
            isRunning: true
        )
        let helper1 = makeProcess(
            bundleID: "com.spotify.client.helper",
            pid: 201,
            isRunning: false
        )
        let helper2 = makeProcess(
            bundleID: "com.spotify.client.helper",
            pid: 202,
            isRunning: false
        )

        let result = discovery.mergeHelpers(into: [main, helper1, helper2])

        #expect(result.count == 1)
        #expect(result[0].pid == 200)
    }

    @Test func processesWithoutBundleIDAreNotMerged() {
        let p1 = makeProcess(bundleID: nil, pid: 300, isRunning: true)
        let p2 = makeProcess(bundleID: nil, pid: 301, isRunning: true)

        let result = discovery.mergeHelpers(into: [p1, p2])

        // Processes without bundle ID are not merged.
        #expect(result.count == 2)
    }

    @Test func differentAppsAreNotMerged() {
        let spotify = makeProcess(
            bundleID: "com.spotify.client",
            pid: 400,
            isRunning: true
        )
        let chrome = makeProcess(
            bundleID: "com.google.Chrome",
            pid: 401,
            isRunning: true
        )

        let result = discovery.mergeHelpers(into: [spotify, chrome])

        #expect(result.count == 2)
    }

    @Test func mergedListIsSortedByName() {
        let vlc = makeProcess(
            bundleID: "org.videolan.vlc",
            pid: 500,
            isRunning: true,
            name: "VLC"
        )
        let chrome = makeProcess(
            bundleID: "com.google.Chrome",
            pid: 501,
            isRunning: true,
            name: "Chrome"
        )
        let spotify = makeProcess(
            bundleID: "com.spotify.client",
            pid: 502,
            isRunning: true,
            name: "Spotify"
        )

        let result = discovery.mergeHelpers(into: [vlc, spotify, chrome])

        #expect(result.count == 3)
        #expect(result[0].displayName == "Chrome")
        #expect(result[1].displayName == "Spotify")
        #expect(result[2].displayName == "VLC")
    }

    // MARK: - Frontmost App Matching

    @Test func matchingProcessExactBundleID() {
        let spotify = makeProcess(bundleID: "com.spotify.client", pid: 600, isRunning: true)
        let chrome = makeProcess(bundleID: "com.google.Chrome", pid: 601, isRunning: true)

        let result = discovery.matchingProcess(
            forAppBundleID: "com.spotify.client",
            in: [spotify, chrome]
        )
        #expect(result?.pid == 600)
    }

    @Test func matchingProcessMatchesHelperByBaseBundleID() {
        // Frontmost app is the main process, but only a helper outputs audio.
        let helper = makeProcess(
            bundleID: "com.google.Chrome.helper",
            pid: 610,
            isRunning: true
        )

        let result = discovery.matchingProcess(
            forAppBundleID: "com.google.Chrome",
            in: [helper]
        )
        #expect(result?.pid == 610)
    }

    @Test func matchingProcessPrefersExactOverHelper() {
        let main = makeProcess(bundleID: "com.google.Chrome", pid: 620, isRunning: false)
        let helper = makeProcess(
            bundleID: "com.google.Chrome.helper",
            pid: 621,
            isRunning: true
        )

        let result = discovery.matchingProcess(
            forAppBundleID: "com.google.Chrome",
            in: [helper, main]
        )
        #expect(result?.pid == 620)
    }

    @Test func matchingProcessReturnsNilWhenNoMatch() {
        let spotify = makeProcess(bundleID: "com.spotify.client", pid: 630, isRunning: true)

        let result = discovery.matchingProcess(
            forAppBundleID: "org.videolan.vlc",
            in: [spotify]
        )
        #expect(result == nil)
    }

    @Test func matchingProcessIgnoresProcessesWithoutBundleID() {
        let noBundle = makeProcess(bundleID: nil, pid: 640, isRunning: true)

        let result = discovery.matchingProcess(
            forAppBundleID: "com.spotify.client",
            in: [noBundle]
        )
        #expect(result == nil)
    }

    // MARK: - App Identity Across Helper Switch

    @Test func playingHelperKeepsAppIdentity() {
        // Main app idle, helper playing (typical for Spotify while playing):
        // the merged entry must keep the app's bundle ID and name, but the
        // tap must target the playing helper's process object.
        let main = makeProcess(
            bundleID: "com.spotify.client",
            pid: 700,
            isRunning: false,
            name: "Spotify"
        )
        let helper = makeProcess(
            bundleID: "com.spotify.client.helper",
            pid: 701,
            isRunning: true,
            name: "Helper"
        )

        let result = discovery.mergeHelpers(into: [main, helper])

        #expect(result.count == 1)
        #expect(result[0].bundleID == "com.spotify.client")
        #expect(result[0].displayName == "Spotify")
        #expect(result[0].id == AudioObjectID(701))
        #expect(result[0].isRunningOutput == true)
    }

    @Test func idleAppKeepsOwnIdentity() {
        // Main app idle, helper not in the audio process list: unchanged.
        let main = makeProcess(
            bundleID: "com.spotify.client",
            pid: 710,
            isRunning: false,
            name: "Spotify"
        )

        let result = discovery.mergeHelpers(into: [main])

        #expect(result.count == 1)
        #expect(result[0].bundleID == "com.spotify.client")
        #expect(result[0].displayName == "Spotify")
    }

    // MARK: - Helper

    private func makeProcess(
        bundleID: String?,
        pid: pid_t,
        isRunning: Bool,
        name: String? = nil
    ) -> AudioProcessInfo {
        AudioProcessInfo(
            id: AudioObjectID(pid),
            pid: pid,
            bundleID: bundleID,
            displayName: name ?? bundleID ?? "PID \(pid)",
            isRunningOutput: isRunning,
            deviceIDs: [],
            isOwnProcess: false
        )
    }
}
