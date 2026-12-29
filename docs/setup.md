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
# Look for the RaumTap resonance icon in the menu bar.
# Open Settings from the menu bar or with Cmd+,.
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

macOS gates Core Audio Process Taps behind **Screen & System Audio
Recording**. System Audio Recording (`AudioCapture` on macOS versions with a
separate service) is distinct from Screen Recording (`ScreenCapture`). Three
things matter for development:

1. **The prompt belongs to capture start.** Apple documents that the system
   prompts the first time an app starts recording from an aggregate device
   containing a tap. RaumTap validates `NSAudioCaptureUsageDescription` and
   then starts the aggregate device with `AudioDeviceStart`; it does not call
   `CGPreflightScreenCaptureAccess()` or `CGRequestScreenCaptureAccess()`.
   There is no public API to query or request this specific audio permission.
   A denied tap can deliver silence, so the **Tap signal** diagnostic matters.
2. **TCC identifies apps by code signature and bundle path.** An app launched
   via Cmd+R from Xcode's DerivedData can get a different identity from the
   installed app. Run the built app from a stable path and use a **stable
   signature** (real development team, see "Code Signing"). Ad-hoc rebuilds
   can invalidate a previous grant even when the bundle ID is unchanged.
3. **Check the specific audio entry.** If the prompt repeats or audio remains
   silent, verify the **System Audio Recording** entry for the exact signed
   build, not only the Screen Recording toggle. Quit and relaunch after a
   permission change if macOS has cached the old status.

### Recommended workflow for permission testing

```bash
# Build, install to ~/Applications (stable path) and launch:
scripts/run-built-app.sh
```

Then press **Start** in the RaumTap menu. If macOS requires consent, its
System Audio Recording prompt appears when capture starts. If no prompt appears
but the Tap signal remains absent, check **System Settings** → **Privacy &
Security** → **Screen & System Audio Recording** for the specific System Audio
Recording entry and confirm that you are running the same signed app build.

The required usage string lives in **`RaumTap/Info.plist`** (wired via
`INFOPLIST_FILE`; the `INFOPLIST_KEY_*` build setting remains as fallback):

- `NSAudioCaptureUsageDescription` — required for process taps / system audio capture

`NSScreenCaptureUsageDescription` is not a substitute for this key and is not
used by RaumTap's process-tap implementation.

> "RaumTap captures the audio output of selected apps to re-play it through macOS Spatial Audio (e.g. with AirPods). Audio data remains local in memory only and is never recorded, transmitted, or stored."

### Resetting a stale permission entry

First verify the app's signature and path; resetting TCC does not fix a build
that receives a new identity on every rebuild. Only reset the entry
intentionally, then relaunch the same signed build. On macOS versions with a
separate System Audio Recording service:

```bash
tccutil reset AudioCapture com.juliandevelops.RaumTap
scripts/run-built-app.sh
```

Older macOS versions may use `ScreenCapture` instead:

```bash
tccutil reset ScreenCapture com.juliandevelops.RaumTap
```

The app must be signed with a real development team (see "Code Signing"
above); ad-hoc builds ("Sign to Run Locally") do not get a stable TCC entry.

### Debugging TCC decisions

Watch TCC log while pressing Start:

```bash
log stream --predicate 'subsystem == "com.apple.TCC"' --info
```

Depending on the macOS version, a denied tap appears as an `AudioCapture` or
`ScreenCapture` decision for your app's code signature. Also verify that the
required usage description landed in the built app (this is what
`scripts/run-built-app.sh` checks, too):

```bash
plutil -p ~/Applications/RaumTap.app/Contents/Info.plist | grep "NSAudioCaptureUsageDescription"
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
