import AppKit
import VolumeLogic

/// Intercepts hardware volume keys. Requires Accessibility permission.
@MainActor
final class VolumeKeys {
    typealias Handler = @MainActor (VolumeKey, _ fine: Bool) -> Bool

    private static let systemDefined = CGEventType(rawValue: UInt32(NSEvent.EventType.systemDefined.rawValue))!
    private static let auxiliaryButtons: Int16 = 8

    private let handler: Handler
    private var consumed: Set<Int> = []
    private nonisolated(unsafe) var tap: CFMachPort?
    private nonisolated(unsafe) var source: CFRunLoopSource?

    init?(prompt: Bool, handler: @escaping Handler) {
        self.handler = handler
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else { return nil }

        let callback: CGEventTapCallBack = { _, type, event, context in
            let keys = Unmanaged<VolumeKeys>.fromOpaque(context!).takeUnretainedValue()
            let consumed = MainActor.assumeIsolated { keys.receive(type, event) }
            return consumed ? nil : Unmanaged.passUnretained(event)
        }
        tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(1) << Self.systemDefined.rawValue, callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { return nil }
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    deinit {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard type == Self.systemDefined, let event = NSEvent(cgEvent: event),
              event.subtype.rawValue == Self.auxiliaryButtons else { return false }
        let code = (event.data1 & 0xFFFF_0000) >> 16
        let key: VolumeKey
        switch Int32(code) {
        case NX_KEYTYPE_SOUND_UP: key = .up
        case NX_KEYTYPE_SOUND_DOWN: key = .down
        case NX_KEYTYPE_MUTE: key = .mute
        default: return false
        }
        let isDown = (event.data1 & 0xFF00) >> 8 == 0x0A
        guard isDown else { return consumed.remove(code) != nil }
        let isRepeat = event.data1 & 1 != 0
        if key == .mute, isRepeat { return consumed.contains(code) }
        let handled = handler(key, event.modifierFlags.isSuperset(of: [.option, .shift]))
        if handled { consumed.insert(code) } else { consumed.remove(code) }
        return handled
    }
}
