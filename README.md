# RaumTap

Make spatial audio available for all apps on macOS.

RaumTap intercepts the audio output of selected apps via a private Core Audio Process Tap, controllably mutes their direct playback, and re-outputs the stereo signal through `AVSampleBufferAudioRenderer` with native macOS spatialization. On compatible AirPods or Beats, the modes **Off**, **Fixed**, and **Head Tracked** appear in the macOS Sound menu.

> **Status:** M0/M1 — vertical prototype in implementation. Not yet verified on physical hardware.

---

## How It Works

RaumTap sits between a source app (e.g. Spotify) and the system audio output. Instead of letting the app play directly to the speakers or headphones, RaumTap:

1. **Captures** the app's audio output using a private Core Audio Process Tap
2. **Mutes** the app's direct playback (`.mutedWhenTapped`) to prevent double audio
3. **Buffers** the captured PCM samples in a lock-free ring buffer
4. **Wraps** the samples into `CMSampleBuffer`s with continuous presentation timestamps
5. **Re-plays** them through `AVSampleBufferAudioRenderer`, which hands the stream to macOS Spatial Audio

macOS then treats the relayed stream like any other spatial-audio-capable playback and offers the native **Off / Fixed / Head Tracked** modes in the Sound menu or Control Center.

The app itself does **no** audio processing — no EQ, no gain, no custom HRTF. It only transports samples from capture to renderer. All spatialization is performed by macOS.

---

## Signal Path

```mermaid
flowchart LR
  App["Source App<br/>(e.g. Spotify)"] --> Tap["Core Audio Process Tap<br/>private, mutedWhenTapped"]
  Tap --> Aggregate["Private Aggregate Device<br/>IOProc (C callback)"]
  Aggregate --> Ring["SPSC Ring Buffer<br/>Stereo Float32, lock-free"]
  Ring --> Buffers["CMSampleBuffer<br/>continuous PTS"]
  Buffers --> Renderer["AVSampleBufferAudioRenderer<br/>allowedAudioSpatializationFormats<br/>= .monoAndStereo"]
  Renderer --> Sync["AVSampleBufferRenderSynchronizer"]
  Sync --> Spatial["macOS Spatial Audio<br/>Off / Fixed / Head Tracked"]
  Spatial --> Output["AirPods or Beats"]
  App -. "Direct output<br/>on stop or error" .-> Output
```

---

## Component Call Sequence

### Startup

```mermaid
sequenceDiagram
    autonumber
    participant UI as MenuBarViewModel
    participant RC as RelayCoordinator
    participant TC as TapController
    participant CA as Core Audio
    participant CB as CaptureBridge (C)
    participant RB as Ring Buffer
    participant SBF as SampleBufferFactory
    participant SR as SpatialRenderer
    participant SA as macOS Spatial Audio

    UI->>RC: start(process, outputDevice)
    RC->>RC: assign generation UUID

    rect rgb(230, 245, 255)
        Note over RC,CA: Capture chain setup
        RC->>TC: buildCaptureChain(process, deviceUID)
        TC->>CA: CATapDescription(processes:deviceUID:stream:)
        TC->>CA: isPrivate = true, muteBehavior = .mutedWhenTapped
        TC->>CA: AudioHardwareCreateProcessTap()
        CA-->>TC: tapObjectID
        TC->>CA: read tap UID + format
        TC->>TC: validateFormat() — stereo Float32?
        TC->>CA: AudioHardwareCreateAggregateDevice(tapList)
        CA-->>TC: aggregateDeviceID
        TC-->>RC: TapInfo
    end

    rect rgb(230, 255, 230)
        Note over RC,CB: Real-time capture bridge
        RC->>CB: capture_bridge_create(aggregateDevice, format)
        CB->>CB: pre-allocate conversion + ring buffer
        CB->>CA: AudioDeviceCreateIOProcID()
        RC->>CB: capture_bridge_start()
        CB->>CA: AudioDeviceStart()
    end

    rect rgb(255, 245, 230)
        Note over RC,SR: Renderer setup
        RC->>SBF: SampleBufferFactory(sampleRate:)
        RC->>SR: SpatialRenderer()
        SR->>SR: synchronizer.addRenderer(renderer)
        RC->>SR: configure(deviceUID: .monoAndStereo, volume: 1)
        RC->>SR: sampleBufferProvider = { ... }
    end

    RC->>RC: prebuffer() — wait ~40 ms of audio
    RC->>SR: start() → synchronizer.rate = 1.0

    loop Every ~4 ms (renderer pump)
        SR->>RC: sampleBufferProvider()
        RC->>CB: capture_bridge_read()
        CB->>RB: rt_ring_read()
        RB-->>RC: PCM frames
        RC->>SBF: makeSampleBuffer(pcm, frameCount)
        SBF-->>RC: CMSampleBuffer (continuous PTS)
        RC-->>SR: CMSampleBuffer
        SR->>SR: renderer.enqueue()
    end

    loop Real-time (Core Audio thread)
        CA->>CB: IOProc(inputData)
        CB->>RB: rt_ring_write(frames)
    end

    SR->>SA: spatialized audio stream
    SA-->>UI: Off / Fixed / Head Tracked in Sound menu
```

### Shutdown

```mermaid
sequenceDiagram
    autonumber
    participant UI as MenuBarViewModel
    participant RC as RelayCoordinator
    participant SR as SpatialRenderer
    participant CB as CaptureBridge (C)
    participant TC as TapController
    participant CA as Core Audio
    participant App as Source App

    UI->>RC: stop()
    RC->>RC: invalidate generation UUID

    RC->>SR: stop()
    SR->>SR: synchronizer.rate = 0.0, renderer.flush()

    RC->>CB: capture_bridge_stop()
    CB->>CA: AudioDeviceStop()
    RC->>CB: capture_bridge_destroy()
    CB->>CA: AudioDeviceDestroyIOProcID()

    RC->>TC: teardownCaptureChain()
    TC->>CA: AudioHardwareDestroyAggregateDevice()
    TC->>CA: AudioHardwareDestroyProcessTap()

    Note over CA,App: Tap destroyed → direct playback resumes
    CA-->>App: original audio output restored
    RC-->>UI: state = .idle
```

---

## Project Structure

```
RaumTap/
├── AGENTS.md                  # Full specification for implementing agents
├── README.md                  # This file
├── docs/
│   ├── architecture.md        # Signal flow, thread model, module boundaries
│   ├── setup.md               # Build, signing, permissions, troubleshooting
│   ├── testing.md             # Unit tests, hardware test plan, acceptance criteria
│   └── decisions.md           # Architecture decision records (ADRs)
└── RaumTap/
    ├── RaumTap.xcodeproj/
    └── RaumTap/
        ├── App/
        │   ├── RaumTapApp.swift        # LSUIElement menu bar app (@main)
        │   ├── MenuBarContentView.swift # Compact native menu bar popover
        │   ├── MenuBarViewModel.swift  # Shared observable state for both scenes
        │   ├── AppCatalog.swift        # Curated app identities and defaults
        │   ├── SettingsView.swift      # Native Settings tabs
        │   └── SettingsStore.swift     # Local settings persistence
        ├── Audio/
        │   ├── AudioTypes.swift         # Process, device, relay state types
        │   ├── AudioHardwareClient.swift # Core Audio property access
        │   ├── ProcessDiscovery.swift   # Process list + helper matching
        │   ├── TapController.swift      # Process tap + aggregate device lifecycle
        │   ├── CaptureBridge.h/.c       # Real-time IOProc → ring buffer (C)
        │   ├── RTStereoRingBuffer.h/.c  # Lock-free SPSC ring buffer (C)
        │   ├── SampleBufferFactory.swift # PCM → CMSampleBuffer with PTS
        │   ├── SpatialRenderer.swift    # AVSampleBufferAudioRenderer wrapper
        │   ├── RelayCoordinator.swift   # Serial state machine, generation IDs
        │   └── RelayError.swift         # Error types with readable messages
        └── RaumTap-Bridging-Header.h   # Exposes C API to Swift
    ├── RaumTapTests/
    │   ├── RingBufferTests.swift
    │   ├── TimelineTests.swift
    │   ├── ProcessMatchingTests.swift
    │   └── LifecycleTests.swift
    └── RaumTapUITests/
        └── RaumTapUITests.swift
```

---

## Quick Start

### Prerequisites

- Apple silicon Mac with macOS 14.2 or later
- Xcode 27.2+ (project uses the JSON-based `.xcproj` format, `last-upgrade: 27.3`)
- AirPods or Beats with Spatial Audio support
- Apple Developer account for signing

### Build & Run

```bash
open RaumTap/RaumTap.xcodeproj
# Press Cmd+R in Xcode, or:
xcodebuild -project RaumTap/RaumTap.xcodeproj -scheme RaumTap -configuration Debug
```

The app appears as a menu bar extra (no Dock icon). On first launch, macOS will ask for **Screen & System Audio Recording** permission.

### Run Tests

```bash
xcodebuild test -project RaumTap/RaumTap.xcodeproj -scheme RaumTap
```

---

## Documentation

| Document | Contents |
|---|---|
| [`AGENTS.md`](AGENTS.md) | Full specification: requirements, architecture, milestones, risks |
| [`docs/architecture.md`](docs/architecture.md) | Signal flow, thread model, module boundaries, sequence diagrams |
| [`docs/setup.md`](docs/setup.md) | Build instructions, signing, permissions, troubleshooting |
| [`docs/testing.md`](docs/testing.md) | Unit tests, hardware test plan, acceptance criteria |
| [`docs/decisions.md`](docs/decisions.md) | Architecture decision records (ADRs) |

---

## Privacy

- Audio data is processed exclusively in a bounded ring buffer in memory
- No PCM logs, no audio files, no telemetry, no network transmission
- The microphone is never opened
- App Sandbox is disabled (required for Process Taps) — see [`docs/decisions.md`](docs/decisions.md#adr-004-no-app-sandbox)

---

## Reference Projects

- [Spatial Relay](https://github.com/shevlfs/spatial-relay) — MIT-licensed reference implementation for Spotify
- [Spatial Anywhere](https://github.com/asher0913/spatial-anywhere) — MIT-licensed, multi-app support

---

## License

TBD. Reference projects are MIT-licensed; code adoption requires license and copyright notices.
