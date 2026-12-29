# Architecture

This document describes the system architecture, signal flow, thread model, and module boundaries of RaumTap.

## Signal Path

```
Source App → Core Audio Process Tap → Private Aggregate Device → SPSC Ring Buffer
          → CMSampleBuffer → AVSampleBufferAudioRenderer → macOS Spatial Audio
          → AirPods or Beats
```

```mermaid
flowchart LR
  App["Source App"] --> Tap["Core Audio Process Tap<br/>private, mutedWhenTapped"]
  Tap --> Aggregate["Private Aggregate Device<br/>IOProc"]
  Aggregate --> Ring["SPSC Ring Buffer<br/>Stereo Float32"]
  Ring --> Buffers["CMSampleBuffer<br/>continuous PTS"]
  Buffers --> Renderer["AVSampleBufferAudioRenderer<br/>monoAndStereo"]
  Renderer --> Sync["AVSampleBufferRenderSynchronizer"]
  Sync --> Spatial["macOS Spatial Audio<br/>Off / Fixed / Head Tracked"]
  Spatial --> Output["AirPods or Beats"]
  App -. "Direct output on stop or error" .-> Output
  UI["Menu Bar Control"] --> Tap
  UI --> Renderer
```

## Component Interaction (Startup Sequence)

```mermaid
sequenceDiagram
    participant UI as MenuBarViewModel
    participant RC as RelayCoordinator
    participant TC as TapController
    participant CA as Core Audio
    participant CB as CaptureBridge (C)
    participant RB as RingBuffer
    participant SBF as SampleBufferFactory
    participant SR as SpatialRenderer
    participant macOS as macOS Spatial Audio

    UI->>RC: start(process, outputDevice)
    RC->>RC: assign generation UUID
    RC->>TC: buildCaptureChain(process, deviceUID)
    TC->>CA: CATapDescription(processes:deviceUID:stream:)
    TC->>CA: isPrivate = true, muteBehavior = .mutedWhenTapped
    TC->>CA: AudioHardwareCreateProcessTap()
    CA-->>TC: tapObjectID
    TC->>CA: read kAudioTapPropertyUID, kAudioTapPropertyFormat
    TC->>TC: validateFormat() — stereo Float32?
    TC->>CA: AudioHardwareCreateAggregateDevice(tapList: [tapUID])
    CA-->>TC: aggregateDeviceID
    TC-->>RC: TapInfo(tapID, tapUID, format, aggregateDeviceID)

    RC->>CB: capture_bridge_create(aggregateDevice, format, ...)
    CB->>CB: allocate conversion buffer + ring buffer
    CB->>CA: AudioDeviceCreateIOProcID(aggregateDevice)
    CB-->>RC: CaptureBridge handle

    RC->>SBF: SampleBufferFactory(sampleRate:)
    RC->>SR: SpatialRenderer()
    SR->>SR: synchronizer.addRenderer(renderer)
    RC->>SR: configure(deviceUID) — .monoAndStereo, volume=1
    RC->>SR: sampleBufferProvider = { dequeueSampleBuffer() }

    RC->>CB: capture_bridge_start()
    CB->>CA: AudioDeviceStart(aggregateDevice, ioProc)

    loop Real-time audio callback (Core Audio thread)
        CA->>CB: IOProc(inputData)
        CB->>CB: convert to Float32 stereo
        CB->>RB: rt_ring_write(frames)
    end

    RC->>RC: prebuffer() — wait for ~40ms of data
    RC->>SR: start()
    SR->>SR: synchronizer.rate = 1.0
    SR->>SR: requestMediaDataWhenReady(pumpQueue)

    loop Renderer data pump
        SR->>RC: sampleBufferProvider()
        RC->>CB: capture_bridge_read(buffer, blockFrames)
        CB->>RB: rt_ring_read()
        RB-->>CB: PCM frames
        CB-->>RC: frames read
        RC->>SBF: makeSampleBuffer(pcmData, frameCount)
        SBF->>SBF: assign continuous PTS from frame index
        SBF-->>RC: CMSampleBuffer
        RC-->>SR: CMSampleBuffer
        SR->>SR: renderer.enqueue(sampleBuffer)
    end

    SR->>macOS: spatialized audio output
    macOS->>macOS: Off / Fixed / Head Tracked (user-controlled)
```

## Component Interaction (Shutdown Sequence)

```mermaid
sequenceDiagram
    participant UI as MenuBarViewModel
    participant RC as RelayCoordinator
    participant SR as SpatialRenderer
    participant CB as CaptureBridge (C)
    participant TC as TapController
    participant CA as Core Audio

    UI->>RC: stop()
    RC->>RC: invalidate generation UUID
    RC->>SR: stop()
    SR->>SR: synchronizer.rate = 0.0
    SR->>SR: renderer.flush()
    RC->>CB: capture_bridge_stop()
    CB->>CA: AudioDeviceStop(aggregateDevice, ioProc)
    RC->>CB: capture_bridge_destroy()
    CB->>CA: AudioDeviceDestroyIOProcID()
    CB->>CB: free conversion buffer + ring buffer
    RC->>TC: teardownCaptureChain()
    TC->>CA: AudioHardwareDestroyAggregateDevice()
    TC->>CA: AudioHardwareDestroyProcessTap()
    Note over CA: Direct playback of source app resumes
    RC->>UI: state = .idle
```

## Thread Model

| Thread / Queue | Role | Real-Time Safe? |
|---|---|---|
| Core Audio IOProc thread | Runs `rt_capture_io_proc` in `CaptureBridge.c`. Reads input, converts to Float32, writes to ring buffer. | **Yes** — no allocation, no locks, no Swift/ObjC runtime |
| `controlQueue` (serial) | Owns all pipeline components. Executes start/stop state transitions. | No — may allocate, may call Swift runtime |
| `pumpQueue` (serial, in `SpatialRenderer`) | Runs `requestMediaDataWhenReady` callback. Reads from ring buffer, creates CMSampleBuffers, enqueues to renderer. | No — allocates CMSampleBuffers |
| Main thread / `@MainActor` | SwiftUI menu bar and Settings updates via the shared `MenuBarViewModel`. | No |

### Real-Time Safety Rules (NFR-01)

The IOProc callback in `CaptureBridge.c` must never:
- Allocate memory (`malloc`, `calloc`, `new`)
- Acquire locks (mutexes, `os_unfair_lock`, etc.)
- Perform file I/O
- Call Objective-C or Swift runtime functions
- Call `copy`, `retain`, `release` on Objective-C objects

The ring buffer uses `atomic_uint_fast64_t` cursors with Acquire/Release semantics to ensure lock-free single-producer-single-consumer operation.

## Module Boundaries

```mermaid
flowchart TB
    subgraph AppLayer["App Layer (SwiftUI)"]
        APP["RaumTapApp<br/>LSUIElement MenuBarExtra + Settings"]
        MENU["MenuBarContentView<br/>Compact status and controls"]
        SETTINGS["SettingsView<br/>Native Settings tabs"]
        VM["MenuBarViewModel<br/>@Observable @MainActor"]
        SS["SettingsStore<br/>UserDefaults"]
    end

    subgraph Coordination["Coordination Layer (Swift)"]
        RC["RelayCoordinator<br/>serial controlQueue"]
        PD["ProcessDiscovery<br/>helper matching"]
        TC["TapController<br/>tap + aggregate device"]
    end

    subgraph AudioLayer["Audio Layer"]
        AHC["AudioHardwareClient<br/>Core Audio properties"]
        CB["CaptureBridge.c<br/>real-time IOProc"]
        RB["RTStereoRingBuffer.c<br/>SPSC lock-free"]
        SBF["SampleBufferFactory<br/>CMSampleBuffer + PTS"]
        SR["SpatialRenderer<br/>AVSampleBufferAudioRenderer"]
    end

    subgraph System["macOS System"]
        CA["Core Audio<br/>Process Taps"]
        AV["AVFoundation<br/>Renderer + Synchronizer"]
        SA["Spatial Audio<br/>Off / Fixed / Head Tracked"]
    end

    APP --> MENU
    APP --> SETTINGS
    MENU --> VM
    SETTINGS --> VM
    VM --> RC
    VM --> SS
    VM --> PD
    RC --> TC
    RC --> CB
    RC --> SBF
    RC --> SR
    TC --> AHC
    TC --> CA
    PD --> AHC
    CB --> RB
    CB --> CA
    SBF --> AV
    SR --> AV
    AV --> SA
```

## Key Design Decisions

See [`decisions.md`](decisions.md) for the full list of architecture decision records.

| Decision | Rationale |
|---|---|
| C for real-time callback | Avoids Swift/ObjC runtime in the audio callback (NFR-01) |
| SPSC ring buffer | Lock-free, wait-free producer/consumer pattern |
| `AVSampleBufferAudioRenderer` for playback | Enables native macOS spatialization; no custom DSP needed |
| Private aggregate device | Isolates the tap from the system audio graph |
| `.mutedWhenTapped` | Controlled muting of source app during relay |
| Serial control queue | Prevents race conditions in pipeline lifecycle |
| Generation UUIDs | Discards late callbacks from stale pipeline runs |
| No App Sandbox | Process Taps require cross-process audio access |
