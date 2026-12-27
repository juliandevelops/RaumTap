import Foundation
import CoreAudio

/// Encapsulates all Core Audio property access (implementation step 2).
/// Size queries and list reads retry when the list changes between calls (FR-01, step 2).
final class AudioHardwareClient: Sendable {

    static let shared = AudioHardwareClient()

    private init() {}

    // MARK: - Property Access Helpers

    private func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: element
        )
    }

    /// Reads a property with a known type (e.g. UInt32, Float64, AudioObjectID).
    ///
    /// Uses `UnsafeMutablePointer.allocate` instead of `T()` because `T` is
    /// an unconstrained generic — not all types have a zero-argument
    /// initializer. The pointer allocates raw uninitialized memory, Core Audio
    /// writes the property value into it, and `move()` extracts the result.
    private func getProperty<T>(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        type: T.Type
    ) -> T? {
        var addr = address(selector, scope: scope, element: element)
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { pointer.deallocate() }

        var size = UInt32(MemoryLayout<T>.size)
        let status = AudioObjectGetPropertyData(
            objectID, &addr, 0, nil, &size, pointer
        )
        guard status == noErr else { return nil }
        return pointer.move()
    }

    /// Reads a CFString property.
    private func getCFString(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> String? {
        var addr = address(selector, scope: scope, element: element)
        var cfString: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &cfString)
        guard status == noErr, let unmanaged = cfString else { return nil }
        return unmanaged.takeRetainedValue() as String
    }

    /// Reads an AudioObjectID list with retry on size change.
    private func getObjectIDList(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> [AudioObjectID] {
        var addr = address(selector, scope: scope)

        for _ in 0..<4 {
            var size: UInt32 = 0
            var status = AudioObjectGetPropertyDataSize(objectID, &addr, 0, nil, &size)
            guard status == noErr, size > 0 else { return [] }

            let count = Int(size) / MemoryLayout<AudioObjectID>.size
            var ids = [AudioObjectID](repeating: kAudioObjectUnknown, count: count)
            status = AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &ids)

            if status == noErr {
                let actualCount = Int(size) / MemoryLayout<AudioObjectID>.size
                return Array(ids.prefix(actualCount))
            }
            // List changed between size query and read — retry.
        }
        return []
    }

    // MARK: - Process Properties (FR-01, step 2)

    /// All running Core Audio processes.
    func runningProcessObjectIDs() -> [AudioObjectID] {
        getObjectIDList(
            AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyProcessObjectList
        )
    }

    /// Bundle ID of a process (e.g. "com.spotify.client").
    func processBundleID(_ objectID: AudioObjectID) -> String? {
        getCFString(objectID, selector: kAudioProcessPropertyBundleID)
    }

    /// PID of a process.
    func processPID(_ objectID: AudioObjectID) -> pid_t? {
        getProperty(objectID, selector: kAudioProcessPropertyPID, type: pid_t.self)
    }

    /// Whether the process is currently outputting audio.
    func processIsRunningOutput(_ objectID: AudioObjectID) -> Bool {
        getProperty(objectID, selector: kAudioProcessPropertyIsRunningOutput, type: UInt32.self) == 1
    }

    /// Output devices on which the process is active.
    func processDeviceIDs(_ objectID: AudioObjectID) -> [AudioObjectID] {
        getObjectIDList(objectID, selector: kAudioProcessPropertyDevices)
    }

    // MARK: - Device Properties

    /// The current default output device.
    func defaultOutputDeviceID() -> AudioObjectID? {
        let id = getProperty(
            AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDefaultOutputDevice,
            type: AudioObjectID.self
        )
        return id == kAudioObjectUnknown ? nil : id
    }

    /// All output devices.
    func outputDeviceIDs() -> [AudioObjectID] {
        getObjectIDList(
            AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDevices
        )
    }

    /// UID of a device (for `audioOutputDeviceUniqueID` and tap description).
    func deviceUID(_ objectID: AudioObjectID) -> String? {
        getCFString(objectID, selector: kAudioDevicePropertyDeviceUID)
    }

    /// Display name of a device.
    func deviceName(_ objectID: AudioObjectID) -> String? {
        getCFString(objectID, selector: kAudioDevicePropertyDeviceNameCFString)
    }

    /// Nominal sample rate of a device.
    func deviceSampleRate(_ objectID: AudioObjectID) -> Double? {
        var addr = address(
            kAudioDevicePropertyNominalSampleRate,
            scope: kAudioObjectPropertyScopeGlobal
        )
        var rate = 0.0
        var size = UInt32(MemoryLayout<Double>.size)
        let status = AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &rate)
        guard status == noErr else { return nil }
        return rate
    }

    /// Transport type of a device (e.g. Bluetooth, USB, Built-in).
    func deviceTransportType(_ objectID: AudioObjectID) -> UInt32? {
        getProperty(objectID, selector: kAudioDevicePropertyTransportType, type: UInt32.self)
    }

    /// All streams of a device (input or output scope).
    func deviceStreams(
        _ objectID: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) -> [AudioObjectID] {
        getObjectIDList(objectID, selector: kAudioDevicePropertyStreams, scope: scope)
    }

    /// Format of a stream.
    func streamFormat(
        _ streamID: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) -> AudioStreamBasicDescription? {
        var addr = address(kAudioStreamPropertyPhysicalFormat, scope: scope)
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(streamID, &addr, 0, nil, &size, &asbd)
        guard status == noErr else { return nil }
        return asbd
    }

    // MARK: - Tap Properties (step 3)

    /// UID of a process tap.
    func tapUID(_ tapObjectID: AudioObjectID) -> String? {
        getCFString(tapObjectID, selector: kAudioTapPropertyUID)
    }

    /// Format of a process tap.
    func tapFormat(_ tapObjectID: AudioObjectID) -> AudioStreamBasicDescription? {
        var addr = address(kAudioTapPropertyFormat)
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(tapObjectID, &addr, 0, nil, &size, &asbd)
        guard status == noErr else { return nil }
        return asbd
    }

    // MARK: - Composite Queries

    /// List of all output devices with full information.
    func outputDevices() -> [AudioOutputDevice] {
        let defaultID = defaultOutputDeviceID()
        return outputDeviceIDs().compactMap { id in
            guard let uid = deviceUID(id),
                  let name = deviceName(id) else { return nil }
            return AudioOutputDevice(
                id: id,
                uid: uid,
                name: name,
                transportType: deviceTransportType(id) ?? 0,
                sampleRate: deviceSampleRate(id) ?? 0,
                isDefaultOutput: id == defaultID
            )
        }
    }
}
