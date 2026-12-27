# Setup & Build

## Prerequisites

| Requirement | Minimum | Notes |
|---|---|---|
| Mac | Apple silicon | Intel Macs are not supported (MVP non-goal) |
| macOS | 14.2 | Required for Core Audio Process Taps |
| Xcode | 27.2+ | Required for the JSON-based `.xcproj` format (`last-upgrade: 27.3`) |
| Headphones | AirPods or Beats with Spatial Audio | Required for native mode display |
| Apple Developer Account | only for signed/distributed builds | Team ID is set locally, not committed — see "Code Signing" below |

## Building

```bash
# Open in Xcode
open RaumTap/RaumTap.xcodeproj

# Or build from the command line
xcodebuild -project RaumTap/RaumTap.xcodeproj \
           -scheme RaumTap \
           -configuration Debug \
           -destination 'platform=macOS'
```

## Running

```bash
# Build and run
xcodebuild -project RaumTap/RaumTap.xcodeproj \
           -scheme RaumTap \
           -configuration Debug \
           -destination 'platform=macOS' \
           build

# The app appears as a menu bar extra (LSUIElement — no Dock icon).
# Look for the waveform icon in the menu bar.
```

### Running from Xcode (Cmd+R) vs. the built app

For development you can use Cmd+R in Xcode, but **permission testing requires
the built app from a stable path** — see "Permissions" below.

```bash
# Build, install to ~/Applications and launch (stable path for TCC):
scripts/run-built-app.sh

# Release build or another install location:
CONFIGURATION=Release scripts/run-built-app.sh
DEST_DIR=/Applications scripts/run-built-app.sh
```

## Code Signing

The project is configured with:
- **Bundle ID:** `com.juliandevelops.RaumTap` (use your own reverse-DNS prefix when forking)
- **Signing style:** Automatic
- **Development Team:** *not committed* — set it locally (see below)
- **Hardened Runtime:** Enabled
- **App Sandbox:** **Disabled** (required for Process Taps)

### Setting your Development Team locally

The repo intentionally does not contain a Team ID (it is tied to a personal
Apple Developer account). After cloning, either:

1. Open the project in Xcode and select your team once under
   **Signing & Capabilities** (Xcode writes `DEVELOPMENT_TEAM` into your local
   project file — do not commit that change), or
2. Pass it on the command line:

```bash
xcodebuild -project RaumTap/RaumTap.xcodeproj \
           -scheme RaumTap \
           -configuration Debug \
           -destination 'platform=macOS' \
           DEVELOPMENT_TEAM=YOUR_TEAM_ID \
           build
```

Without a team, Xcode signs with "Sign to Run Locally" (ad-hoc). That is fine
for UI development, but **TCC permissions require a real development
signature**, so use one of the two options above before testing Process Taps.

To keep your local Team ID out of future commits, mark the project file as
skip-worktree after selecting your team in Xcode (the local file keeps your
Team ID, but git ignores changes to it):

```bash
git update-index --skip-worktree RaumTap/RaumTap.xcodeproj/project.xcproj
```

(`git update-index --no-skip-worktree ...` undoes this.)

### Workflow: sign locally, never commit the Team ID

Two guards are set up in this repo:

1. **Pre-commit hook** (`hooks/pre-commit`, enabled via
   `git config core.hooksPath hooks` — local config, set once per clone):
   blocks any commit whose staged project/config files contain a real
   `DEVELOPMENT_TEAM` value or a re-added `sbxenv.yaml`.
2. **skip-worktree** (above) for the local project file.

So the daily loop is: select your team once in Xcode (or use the
`DEVELOPMENT_TEAM=YOUR_TEAM_ID` CLI override), build/run signed as usual —
and commits stay clean automatically. The hook is the safety net if you
ever forget the skip-worktree step.

Alternative pattern (also fine): a gitignored `Config/Team.xcconfig`
containing `DEVELOPMENT_TEAM = ...`, referenced as the base configuration of
each Xcode configuration. In CI, pass the team as a secret:
`xcodebuild ... DEVELOPMENT_TEAM="$TEAM_ID"`.

### Checking other repos for a leaked Team ID in history

The working tree alone is not enough — check history:

```bash
git log --all -S'YOUR_TEAM_ID' --oneline      # was it ever committed?
git grep 'YOUR_TEAM_ID' $(git rev-list --all)    # in which commits?
```

The Team ID alone is not a credential (signing needs the private key from
your Keychain), so finding it in old history is low risk; if you want it gone
anyway, purge it with `git filter-repo --replace-text` (or BFG). Real
secrets (keys, tokens) must additionally be **rotated** after a leak.

### Why is App Sandbox disabled?

Core Audio Process Taps require access to cross-process audio data. The App Sandbox restricts this access by design. Spatial Relay, Spatial Anywhere, and similar apps are also distributed without sandbox. See [`decisions.md`](decisions.md#adr-004-no-app-sandbox) for the full rationale.

## Permissions

macOS gates Core Audio Process Taps behind the **Screen & System Audio
Recording** permission (TCC, service `ScreenCapture`). Three things matter
for development:

1. **The app triggers the dialog itself.** `AudioHardwareCreateProcessTap`
   does not reliably show the TCC prompt, so on every Start the app checks
   `CGPreflightScreenCaptureAccess()` and, when access is missing, calls
   `CGRequestScreenCaptureAccess()` — that is what makes the system dialog
   appear (its text comes from `NSAudioCaptureUsageDescription`). Note: the
   dialog is only shown the *first* time; if it was denied before, it will
   not reappear and the permission must be granted manually.
2. **TCC identifies apps by code signature and bundle path.** An app launched
   via Cmd+R from Xcode's DerivedData gets no stable entry in System Settings
   and the prompt may be attributed to Xcode. Run the built app from a stable
   path instead (see below). Also: the build must have a **stable signature**
   (real development team, see "Code Signing") — ad-hoc builds get a new TCC
   identity on every rebuild, so manually granted permissions do not carry over.
3. **macOS caches the TCC status per running process.** After granting the
   permission (dialog or System Settings), **quit and relaunch RaumTap** before
   pressing Start again — otherwise the app still reports the old status.

### Recommended workflow for permission testing

```bash
# Build, install to ~/Applications (stable path) and launch:
scripts/run-built-app.sh
```

Then press **Start** in the RaumTap menu — the TCC dialog should appear.
Grant it. If the dialog does not appear (e.g. previously denied), grant
manually: **System Settings** → **Privacy & Security** →
**Screen & System Audio Recording** → toggle **RaumTap** (or add it with "+").
Then **quit RaumTap and relaunch it** and press Start again.

The permission strings live in the real **`RaumTap/Info.plist`** (wired via
`INFOPLIST_FILE`; the `INFOPLIST_KEY_*` build settings remain as fallback).
Without a usage description in the built app, macOS denies the tap **without
showing any dialog**. Both keys are declared, because the ScreenCapture TCC
service and system-audio capture read different keys:

- `NSAudioCaptureUsageDescription` — process taps / system audio capture
- `NSScreenCaptureUsageDescription` — screen recording permission

> "RaumTap captures the audio output of selected apps to re-play it through macOS Spatial Audio (e.g. with AirPods). Audio data remains local in memory only and is never recorded, transmitted, or stored."

### Resetting a stale permission entry

If the toggle is missing or the dialog never appears, reset TCC for the
current user and relaunch the built app:

```bash
tccutil reset ScreenCapture
scripts/run-built-app.sh
```

Note: the app must be signed with a real development team (see "Code
Signing" above); ad-hoc builds ("Sign to Run Locally") do not get a stable
TCC entry.

### Debugging TCC decisions

Watch TCC log while pressing Start:

```bash
log stream --predicate 'subsystem == "com.apple.TCC"' --info
```

A denied tap shows up there as a `ScreenCapture` decision for your app's
code signature. Also verify the usage descriptions landed in the built app
(this is what `scripts/run-built-app.sh` checks, too):

```bash
plutil -p ~/Applications/RaumTap.app/Contents/Info.plist | grep -E "NSAudioCapture|NSScreenCapture"
```

## Project Configuration

Key build settings in `RaumTap/RaumTap.xcodeproj/project.xcproj`:

| Setting | Value | Purpose |
|---|---|---|
| `MACOSX_DEPLOYMENT_TARGET` | `14.2` | Minimum for Process Taps |
| `ENABLE_APP_SANDBOX` | `NO` | Required for Process Taps |
| `ENABLE_HARDENED_RUNTIME` | `YES` | Required for notarization |
| `INFOPLIST_FILE` | `Info.plist` | Real plist with usage descriptions (see "Permissions") |
| `INFOPLIST_KEY_LSUIElement` | `YES` | Menu bar only, no Dock icon |
| `INFOPLIST_KEY_NSAudioCaptureUsageDescription` | See above | Fallback for the permission prompt text |
| `SWIFT_OBJC_BRIDGING_HEADER` | `RaumTap/RaumTap-Bridging-Header.h` | Exposes C API to Swift |
| `SWIFT_DEFAULT_ACTOR_ISOLATION` | `MainActor` | Default actor isolation |

## Running Tests

```bash
xcodebuild test \
    -project RaumTap/RaumTap.xcodeproj \
    -scheme RaumTap \
    -destination 'platform=macOS'
```

Test suites:
- `RingBufferTests` — SPSC ring buffer (empty, full, wrap-around, overflow, concurrent)
- `TimelineTests` — PTS continuity, timeline reset, format validation
- `ProcessMatchingTests` — helper-to-app matching, base bundle ID extraction
- `LifecycleTests` — state machine, format validation, settings persistence

See [`testing.md`](testing.md) for the full test plan including hardware tests.

## Troubleshooting

### "Process Tap could not be created"
- Verify macOS 14.2 or later
- Check that Screen & System Audio Recording permission is granted — when running from Xcode (Cmd+R), TCC has no stable entry for the app; use `scripts/run-built-app.sh` instead (see "Permissions")
- After granting the permission, **quit and relaunch RaumTap** (TCC status is cached per running process), then press Start again
- Ensure the app was signed with a real development team, not ad-hoc (ad-hoc builds get a new TCC identity per rebuild)
- Ensure the source app is actually playing audio
- Try restarting the source app

### "No spatialization option in Sound menu"
- Verify AirPods/Beats are connected and support Spatial Audio
- Check that the output device is selected as the system default
- Ensure the relay is in the "Active" state
- Try toggling Spatial Audio off and on in System Settings → Sound

### Audio sounds doubled (echo)
- The tap may not be muting correctly — stop and restart the relay
- Check that `muteBehavior = .mutedWhenTapped` is set on the tap
- Verify no other audio capture apps are running simultaneously

### High latency
- The 40 ms software buffer is a starting point, not the total latency
- Bluetooth adds significant latency (typically 100–300 ms)
- Spatial processing adds additional latency
- See NFR-02 in [AGENTS.md](../AGENTS.md) for latency targets
