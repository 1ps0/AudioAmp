import CoreAudio
import Foundation

struct AudioError: LocalizedError {
    let operation: String
    let status: OSStatus
    var errorDescription: String? { "\(operation) failed (\(status))" }
}

func check(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else { throw AudioError(operation: operation, status: status) }
}

struct AudioObject: Hashable {
    let id: AudioObjectID

    static let system = AudioObject(id: AudioObjectID(kAudioObjectSystemObject))

    static func address(
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    func has(_ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        return AudioObjectHasProperty(id, &address)
    }

    func isSettable(_ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        var settable: DarwinBoolean = false
        return has(address) && AudioObjectIsPropertySettable(id, &address, &settable) == noErr && settable.boolValue
    }

    func read<T: BitwiseCopyable>(_ address: AudioObjectPropertyAddress, initial: T) -> T? {
        var address = address
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    func readString(_ address: AudioObjectPropertyAddress) -> String? {
        var address = address
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    func readObjects(_ address: AudioObjectPropertyAddress) -> [AudioObject] {
        var address = address
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size).map(AudioObject.init)
    }

    @discardableResult
    func write<T: BitwiseCopyable>(_ address: AudioObjectPropertyAddress, _ value: T) -> Bool {
        var address = address
        var value = value
        return AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value) == noErr
    }

    func channelCounts(_ scope: AudioObjectPropertyScope) -> [Int] {
        var address = Self.address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return [] }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.map { Int($0.mNumberChannels) }
    }
}

final class PropertyListener {
    private let object: AudioObject
    private var address: AudioObjectPropertyAddress
    private let block: AudioObjectPropertyListenerBlock

    init(_ object: AudioObject, _ address: AudioObjectPropertyAddress, _ action: @escaping @MainActor () -> Void) {
        self.object = object
        self.address = address
        block = { _, _ in MainActor.assumeIsolated { action() } }
        AudioObjectAddPropertyListenerBlock(object.id, &self.address, .main, block)
    }

    deinit {
        AudioObjectRemovePropertyListenerBlock(object.id, &address, .main, block)
    }
}
