import AudioToolbox
import CoreAudio
import Foundation

struct AudioInputDevice: Identifiable, Hashable, Sendable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

private final class AudioDeviceHALCache: @unchecked Sendable {
    static let shared = AudioDeviceHALCache()

    private let lock = NSLock()
    private let listenerQueue = DispatchQueue(label: "Douvo.AudioDeviceHALCache", qos: .utility)
    private var listenersInstalled = false
    private var generation: UInt64 = 1
    private var cachedDevices: [AudioInputDevice]?
    private var cachedIDByUID: [String: AudioDeviceID]?
    private var hasCachedDefaultDevice = false
    private var cachedDefaultDevice: (id: AudioDeviceID, name: String)?

    var cacheGeneration: UInt64 {
        ensureListenersInstalled()
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    func invalidate() {
        lock.lock()
        generation &+= 1
        cachedDevices = nil
        cachedIDByUID = nil
        hasCachedDefaultDevice = false
        cachedDefaultDevice = nil
        lock.unlock()
    }

    func inputDevices(loader: () -> [AudioInputDevice]) -> [AudioInputDevice] {
        ensureListenersInstalled()
        lock.lock()
        if let cachedDevices {
            lock.unlock()
            return cachedDevices
        }
        let observedGeneration = generation
        lock.unlock()

        let loaded = loader()
        let idMap = Dictionary(uniqueKeysWithValues: loaded.map { ($0.uid, $0.id) })

        lock.lock()
        if generation == observedGeneration {
            cachedDevices = loaded
            cachedIDByUID = idMap
        }
        lock.unlock()
        return loaded
    }

    func deviceID(forUID uid: String, loader: () -> [AudioInputDevice]) -> AudioDeviceID? {
        ensureListenersInstalled()
        lock.lock()
        if let cachedIDByUID {
            let result = cachedIDByUID[uid]
            lock.unlock()
            return result
        }
        lock.unlock()

        let devices = inputDevices(loader: loader)
        return devices.first { $0.uid == uid }?.id
    }

    func defaultInputDevice(loader: () -> (id: AudioDeviceID, name: String)?) -> (id: AudioDeviceID, name: String)? {
        ensureListenersInstalled()
        lock.lock()
        if hasCachedDefaultDevice {
            let result = cachedDefaultDevice
            lock.unlock()
            return result
        }
        let observedGeneration = generation
        lock.unlock()

        let loaded = loader()

        lock.lock()
        if generation == observedGeneration {
            cachedDefaultDevice = loaded
            hasCachedDefaultDevice = true
        }
        lock.unlock()
        return loaded
    }

    private func ensureListenersInstalled() {
        lock.lock()
        if listenersInstalled {
            lock.unlock()
            return
        }
        listenersInstalled = true
        lock.unlock()

        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultInputDevice
        ]
        for selector in selectors {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let status = AudioObjectAddPropertyListenerBlock(
                systemObject,
                &address,
                listenerQueue
            ) { [weak self] _, _ in
                self?.invalidate()
            }
            if status != noErr {
                AppLog.error("AudioDeviceManager failed to install HAL listener selector=\(selector) status=\(status)")
            }
        }
    }
}

enum AudioDeviceManager {
    static var cacheGeneration: UInt64 {
        AudioDeviceHALCache.shared.cacheGeneration
    }

    static func invalidateCache() {
        AudioDeviceHALCache.shared.invalidate()
    }

    /// All audio devices that expose at least one input channel.
    static func inputDevices() -> [AudioInputDevice] {
        AudioDeviceHALCache.shared.inputDevices(loader: enumerateInputDevices)
    }

    static func deviceID(forUID uid: String) -> AudioDeviceID? {
        AudioDeviceHALCache.shared.deviceID(forUID: uid, loader: enumerateInputDevices)
    }

    static func defaultInputDevice() -> (id: AudioDeviceID, name: String)? {
        AudioDeviceHALCache.shared.defaultInputDevice(loader: queryDefaultInputDevice)
    }

    private static func enumerateInputDevices() -> [AudioInputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(systemObject, &address, 0, nil, &dataSize) == noErr else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        guard count > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(systemObject, &address, 0, nil, &dataSize, &ids) == noErr else {
            return []
        }

        return ids.compactMap { id in
            guard hasInputChannels(id),
                  let uid = stringProperty(id, kAudioDevicePropertyDeviceUID),
                  let name = deviceName(id) else { return nil }
            return AudioInputDevice(id: id, uid: uid, name: name)
        }
    }

    private static func queryDefaultInputDevice() -> (id: AudioDeviceID, name: String)? {
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr,
              deviceID != 0 else {
            return nil
        }
        let name = deviceName(deviceID) ?? "device_\(deviceID)"
        return (deviceID, name)
    }

    private static func hasInputChannels(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &dataSize) == noErr, dataSize > 0 else {
            return false
        }

        let buffer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { buffer.deallocate() }

        guard AudioObjectGetPropertyData(id, &address, 0, nil, &dataSize, buffer) == noErr else {
            return false
        }

        let list = UnsafeMutableAudioBufferListPointer(buffer.assumingMemoryBound(to: AudioBufferList.self))
        for audioBuffer in list where audioBuffer.mNumberChannels > 0 {
            return true
        }
        return false
    }

    private static func deviceName(_ id: AudioDeviceID) -> String? {
        stringProperty(id, kAudioDevicePropertyDeviceNameCFString)
            ?? stringProperty(id, kAudioObjectPropertyName)
    }

    private static func stringProperty(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize = UInt32(MemoryLayout<CFString?>.size)
        var value: CFString?
        let status = withUnsafeMutablePointer(to: &value) { pointer -> OSStatus in
            AudioObjectGetPropertyData(id, &address, 0, nil, &dataSize, pointer)
        }

        guard status == noErr, let result = value else { return nil }
        return result as String
    }
}

enum AudioDeviceStore {
    private static let key = "selectedInputDeviceUID"

    /// nil means "follow the system default input device".
    static func selectedUID() -> String? {
        UserDefaults.standard.string(forKey: key)
    }

    static func setSelectedUID(_ uid: String?) {
        if let uid {
            UserDefaults.standard.set(uid, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
        AppLog.info("Selected input device uid=\(uid ?? "<system default>")")
    }
}
